import Foundation

// The time windows follow a clock nobody on this Mac can set. A blocker that
// reads the system clock ends early on `sudo date`; here that changes nothing,
// because "now" is a time read from HTTPS servers plus the nanoseconds counted
// since, on a counter that runs through sleep and ignores every clock setting.

/// mach_continuous_time in nanoseconds: counts through sleep, restarts at boot.
func continuousNanos() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }

/// Changes at every boot, unlike kern.boottime, which a clock setting moves.
func bootSession() -> String {
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "" }
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname("kern.bootsessionuuid", &buf, &size, nil, 0) == 0 else { return "" }
    return String(cString: buf)
}

struct Anchor: Codable {
    var utc: Double      // seconds since 1970, from the servers
    var nanos: UInt64    // continuousNanos() at that moment
    var boot: String
}

final class Clock {
    static let servers = ["https://www.apple.com/", "https://www.google.com/", "https://www.cloudflare.com/"]
    static let refreshEvery: Double = 6 * 3600

    private(set) var anchor: Anchor?
    private var busy = false
    private var nextTry: UInt64 = 0
    private var backoff: Double = 10

    init() {
        // A daemon restart within the same boot keeps its trusted time.
        if let d = try? Data(contentsOf: Paths.anchor), let a = try? JSONDecoder().decode(Anchor.self, from: d),
           a.boot == bootSession(), a.nanos <= continuousNanos() {
            anchor = a
            nextTry = a.nanos + UInt64(Clock.refreshEvery * 1e9)
        }
    }

    /// Trusted now, or nil until the servers have answered once in this boot.
    func now() -> Date? {
        guard let a = anchor else { return nil }
        return Date(timeIntervalSince1970: a.utc + Double(continuousNanos() - a.nanos) / 1e9)
    }

    func refreshIfDue() {
        guard !busy, continuousNanos() >= nextTry else { return }
        busy = true
        fetch { result in
            DispatchQueue.main.async {
                self.busy = false
                if let a = result {
                    let first = self.anchor == nil
                    self.anchor = a
                    try? JSONEncoder().encode(a).write(to: Paths.anchor)
                    self.backoff = 10
                    self.nextTry = a.nanos + UInt64(Clock.refreshEvery * 1e9)
                    if first { log("trusted time: \(Date(timeIntervalSince1970: a.utc))") }
                } else {
                    self.nextTry = continuousNanos() + UInt64(self.backoff * 1e9)
                    self.backoff = min(self.backoff * 2, 120)
                }
            }
        }
    }

    /// HEAD to every server, each Date header moved to one common moment. At
    /// least two must agree within 5 minutes; their median wins. No proxy, so
    /// a proxy setting cannot feed a fake time.
    private func fetch(_ done: @escaping (Anchor?) -> Void) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 10
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: cfg)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let group = DispatchGroup()
        let lock = NSLock()
        var samples: [(utc: Double, nanos: UInt64)] = []
        for s in Clock.servers {
            var req = URLRequest(url: URL(string: s)!)
            req.httpMethod = "HEAD"
            group.enter()
            session.dataTask(with: req) { _, resp, _ in
                let at = continuousNanos()
                if let h = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Date"), let d = fmt.date(from: h) {
                    lock.lock(); samples.append((d.timeIntervalSince1970 + 0.5, at)); lock.unlock()
                }
                group.leave()
            }.resume()
        }
        group.notify(queue: .global()) {
            session.finishTasksAndInvalidate()
            let ref = continuousNanos()
            let at = samples.map { $0.utc + Double(ref - $0.nanos) / 1e9 }.sorted()
            guard !at.isEmpty else { return done(nil) }
            let mid = at[at.count / 2]
            let agree = at.filter { abs($0 - mid) <= 300 }
            guard agree.count >= 2 else { return done(nil) }
            done(Anchor(utc: agree[agree.count / 2], nanos: ref, boot: bootSession()))
        }
    }
}
