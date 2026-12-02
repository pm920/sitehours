import Foundation

// SiteHours: opening hours for websites, in every browser on this Mac. Runs
// as a root LaunchDaemon with no off switch; it goes away only by deleting it.
//
//   sitehours status            what it is doing now
//   sitehours add <site>...     block more sites, no password needed
//   sudo sitehours pause [min]  open the pause sites for a while
//   sitehours check [file]      check a config.json
//   sitehours setup <out> <page> the setup page in the browser (install.sh)
//   sitehours run               the daemon itself (launchd starts it)
//
// Every 2 seconds it works out what should be blocked and puts the hosts file
// and Chrome's policy back into that state. Blocked is the default: without a
// trusted time (fresh boot, no network) the scheduled sites stay shut too.

struct Status: Codable {
    var updated: String
    var trustedTime: String?
    var systemClockOffset: Int?
    var openSites: [String]
    var blockedHosts: Int
    var chromeRules: Int
    var pausedUntil: String?
    var selfTest: String
    var pid: Int32
}

final class Daemon {
    let clock = Clock()
    var lastOpen: Set<String>?
    var lastOpenHosts: Set<String>?
    var lastHosts: [String]?
    var lastSelfTest: UInt64 = 0
    var selfTestResult = "not yet"
    var configBroken = false
    var lastOffset = 0
    /// In memory only: a restart of the daemon or the Mac ends a pause.
    var pausedUntil: Date?

    func tick() {
        let config: Config
        do { config = try Config.load(); configBroken = false } catch {
            // Without a config nothing can be decided; leave every block as it stands.
            if !configBroken { log("config.json unreadable, blocks stay as they are: \(error)") }
            configBroken = true
            return
        }
        if readMailbox() > 0 { return tick() }
        clock.refreshIfDue()
        let now = clock.now()

        takePauseRequest(config, now: now)
        var pauseEnded = false
        if let until = pausedUntil, let now, now >= until {
            pausedUntil = nil
            pauseEnded = true
            log("pause over")
        }

        let open = openSites(config, at: now, pausedUntil: pausedUntil)
        let e = enforcement(config, added: Added.load(), open: open)
        let current = readHosts()
        let want = hostsContent(current: current, blocked: e.hosts)
        if current != want {
            writeHosts(want)
            flushDNS()
            if lastHosts == e.hosts { log("hosts file repaired") }
            lastSelfTest = 0
        }
        if let was = lastOpen, was != open {
            log(open.isEmpty ? "all shut" : "open now: \(open.sorted().joined(separator: ", "))")
        }
        if let was = lastOpenHosts {
            let closed = e.hosts.filter { was.contains($0) }
            if !closed.isEmpty { cut(closed) }
        }
        lastOpen = open
        lastOpenHosts = e.openHosts
        lastHosts = e.hosts
        let chromeChanged = writeChromePolicy(urls: e.chrome)
        if pauseEnded && chromeChanged { quitChrome() }

        if continuousNanos() - lastSelfTest > 60_000_000_000 || lastSelfTest == 0 {
            lastSelfTest = continuousNanos()
            let r = selfTest(blocked: e.hosts.first ?? privateRelayHosts[0], control: "www.apple.com")
            if r != selfTestResult { log("self test: \(r)") }
            selfTestResult = r
        }

        let offset = now.map { Int(Date().timeIntervalSince($0)) }
        if let o = offset, abs(o - lastOffset) > 60 {
            log("system clock is \(o) s off the trusted time")
            lastOffset = o
        }
        let iso = ISO8601DateFormatter()
        let s = Status(updated: iso.string(from: Date()), trustedTime: now.map { iso.string(from: $0) },
                       systemClockOffset: offset, openSites: open.sorted(), blockedHosts: e.hosts.count,
                       chromeRules: e.chrome.count, pausedUntil: pausedUntil.map { iso.string(from: $0) },
                       selfTest: selfTestResult, pid: getpid())
        if let data = try? JSONEncoder().encode(s) { try? data.write(to: Paths.status) }
    }

    /// `sudo sitehours pause` leaves the minutes in a file only root can write.
    /// A running pause cannot be stretched, and without a trusted time there
    /// is no end to count to, so no pause either.
    func takePauseRequest(_ config: Config, now: Date?) {
        guard let s = try? String(contentsOf: Paths.pauseRequest, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: Paths.pauseRequest)
        let max = config.pause?.maxMinutes ?? Config.defaultMaxPause
        guard let min = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)), (1...max).contains(min),
              config.pause?.sites.isEmpty == false else { log("pause refused: \(s)"); return }
        guard let now else { log("pause refused: no trusted time yet"); return }
        if let until = pausedUntil, until > now { log("pause refused: one runs until \(until)"); return }
        pausedUntil = now.addingTimeInterval(Double(min * 60))
        log("pause for \(min) min")
    }

    /// launchd sends SIGTERM on bootout, shutdown and when the background
    /// switch in System Settings turns the daemon off. Leave everything shut.
    func lockAndExit() {
        if let config = try? Config.load() {
            let e = enforcement(config, added: Added.load(), open: [])
            writeHosts(hostsContent(current: readHosts(), blocked: e.hosts))
            flushDNS()
            writeChromePolicy(urls: e.chrome)
        }
        log("stopped, everything shut")
        exit(0)
    }
}

// MARK: - Commands

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(Data((s + "\n").utf8))
    exit(1)
}

func readStatus() -> Status? {
    (try? Data(contentsOf: Paths.status)).flatMap { try? JSONDecoder().decode(Status.self, from: $0) }
}

/// "21:15" in the config's time zone.
func clockTime(_ iso: String?, _ tz: TimeZone) -> String {
    guard let iso, let d = ISO8601DateFormatter().date(from: iso) else { return "?" }
    let f = DateFormatter()
    f.timeZone = tz
    f.dateFormat = "HH:mm"
    return f.string(from: d)
}

func printStatus() {
    guard let s = readStatus() else { fail("SiteHours is not installed, or has not started yet.") }
    let config = try? Config.load()
    let tz = config.flatMap { TimeZone(identifier: $0.timezone) } ?? .current
    let age = ISO8601DateFormatter().date(from: s.updated).map { -$0.timeIntervalSinceNow } ?? .infinity
    if age > 30 { print("SiteHours is not running. Last sign of life: \(s.updated)") }
    else { print("SiteHours is running (pid \(s.pid)).") }
    if s.trustedTime != nil {
        let off = s.systemClockOffset ?? 0
        print("Trusted time:  \(clockTime(s.trustedTime, tz)) \(tz.identifier)" +
              (abs(off) > 60 ? ", system clock is \(off) s off and ignored" : ""))
    } else {
        print("Trusted time:  not yet, so every site stays shut")
    }
    print("Open now:      \(s.openSites.isEmpty ? "nothing" : s.openSites.joined(separator: ", "))")
    print("Blocked:       \(s.blockedHosts) names in /etc/hosts, \(s.chromeRules) rules in Chrome")
    if let p = s.pausedUntil { print("Pause:         until \(clockTime(p, tz))") }
    print("Self test:     \(s.selfTest)")
}

func checkConfig(_ path: String?) {
    let url = path.map { URL(fileURLWithPath: $0) } ?? Paths.config
    let c: Config
    do { c = try Config.load(url) } catch { fail("\(url.path) does not read: \(error)") }
    let p = problems(c, added: Added.load())
    if !p.isEmpty { fail("\(url.lastPathComponent) has problems:\n" + p.map { "  - " + $0 }.joined(separator: "\n")) }
    let windows = { (w: [[String]]) in w.map { "\($0[0])-\($0[1])" }.joined(separator: ", ") }
    let n = { (k: Set<String>) in k.count == 1 ? "1 site" : "\(k.count) sites" }
    print("\(url.lastPathComponent) is fine (\(c.timezone)):")
    let blockedWithExtra = !keys(c.blocked).isDisjoint(with: (c.extra ?? []).flatMap { keys($0.sites) })
    print("  blocked    \(n(keys(c.blocked)))" + (blockedWithExtra ? ", some with extra hours" : ""))
    if let s = c.scheduled { print("  scheduled  \(n(keys(s.sites))), open \(windows(s.open))") }
    for e in c.extra ?? [] { print("  extra      \(n(keys(e.sites))), open \(windows([e.open])) \((e.days ?? ["every day"]).joined(separator: " "))") }
    if let p = c.pause { print("  pause      \(n(keys(p.sites))), up to \(p.maxMinutes ?? Config.defaultMaxPause) minutes") }
}

func pause(_ arg: String?) {
    guard getuid() == 0 || Paths.isTest else { fail("A pause needs your password: sudo sitehours pause [minutes]") }
    guard let c = try? Config.load(), let p = c.pause, !p.sites.isEmpty else { fail("config.json has no pause sites.") }
    let max = p.maxMinutes ?? Config.defaultMaxPause
    guard let min = Int(arg ?? "60"), (1...max).contains(min) else { fail("Minutes: 1 to \(max).") }
    if let until = readStatus()?.pausedUntil { fail("A pause already runs until \(clockTime(until, TimeZone(identifier: c.timezone) ?? .current)).") }
    do { try String(min).write(to: Paths.pauseRequest, atomically: true, encoding: .utf8) } catch { fail("\(error)") }
    for _ in 0..<20 {
        Thread.sleep(forTimeInterval: 0.5)
        if let until = readStatus()?.pausedUntil {
            let tz = TimeZone(identifier: c.timezone) ?? .current
            print("Open until \(clockTime(until, tz)): \(keys(p.sites).sorted().joined(separator: ", "))")
            print("Chrome only lets go of them after a restart: quit it (Cmd+Q) and open it again.")
            print("When the pause ends, SiteHours quits Chrome once, so it starts with every block.")
            return
        }
    }
    fail("SiteHours did not take the pause. See /Library/Application Support/SiteHours/log.txt")
}

func add(_ args: [String]) {
    guard !args.isEmpty else { fail("sitehours add <site> [<site>...]") }
    guard let box = Paths.mailbox else { fail("SiteHours is not installed.") }
    for a in args where Site(a) == nil { fail("\(a) is not a site.") }
    try? FileManager.default.createDirectory(at: box.deletingLastPathComponent(), withIntermediateDirectories: true)
    let line = args.joined(separator: "\n") + "\n"
    if let h = try? FileHandle(forWritingTo: box) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
    else { do { try line.write(to: box, atomically: true, encoding: .utf8) } catch { fail("\(error)") } }
    print("Blocked within 2 seconds, for good. Only an uninstall takes it back.")
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "run":
    guard getuid() == 0 || Paths.isTest else { fail("The daemon runs as root; install.sh sets it up.") }
    let d = Daemon()
    log("started, pid \(getpid())")
    clearCut()
    signal(SIGTERM, SIG_IGN)
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    term.setEventHandler { d.lockAndExit() }
    term.resume()
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now(), repeating: 2)
    timer.setEventHandler { d.tick() }
    timer.resume()
    dispatchMain()
case "status", nil:
    printStatus()
case "check":
    checkConfig(args.dropFirst().first)
case "pause":
    pause(args.dropFirst().first)
case "add":
    add(Array(args.dropFirst()))
case "setup":
    guard args.count == 3 else { fail("sitehours setup <config.json to write> <setup/index.html>") }
    setup(out: args[1], page: args[2])
default:
    print("sitehours status | add <site>... | sudo sitehours pause [minutes] | check [config.json]")
    exit(2)
}
