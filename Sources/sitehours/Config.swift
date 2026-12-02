import Foundation

/// Fixed places. Everything under `home` belongs to root; the mailbox is the
/// only path the user can write to, and it can only add. SITEHOURS_ROOT moves
/// all of them under a scratch folder for tests; launchd starts the daemon
/// without it.
enum Paths {
    static let root = ProcessInfo.processInfo.environment["SITEHOURS_ROOT"] ?? ""
    static var isTest: Bool { !root.isEmpty }
    static func at(_ p: String) -> URL { URL(fileURLWithPath: root + p) }
    static let home = at("/Library/Application Support/SiteHours")
    static let config = home.appendingPathComponent("config.json")
    static let user = home.appendingPathComponent("user")
    static let added = home.appendingPathComponent("added.json")
    static let status = home.appendingPathComponent("status.json")
    static let anchor = home.appendingPathComponent("anchor.json")
    static let pauseRequest = home.appendingPathComponent("pause-request")
    static let hosts = at("/private/etc/hosts")

    /// The account whose Chrome and mailbox SiteHours looks after, set at install.
    static var userName: String? {
        let s = (try? String(contentsOf: user, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return s?.isEmpty == false ? s : nil
    }
    static var chromePolicy: URL? {
        userName.map { at("/Library/Managed Preferences/\($0)/com.google.Chrome.plist") }
    }
    static var mailbox: URL? {
        guard let u = userName, let pw = getpwnam(u) else { return nil }
        return at(String(cString: pw.pointee.pw_dir) + "/Library/Application Support/SiteHours/add.txt")
    }
}

func log(_ s: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    print("\(f.string(from: Date())) \(s)")
    fflush(stdout)
}

/// Runs a system tool and returns its output; failures are logged, not fatal.
@discardableResult
func run(_ path: String, _ args: [String], input: String? = nil) -> String {
    if Paths.isTest { return "" }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe(), inp = Pipe()
    p.standardOutput = out
    p.standardError = out
    if input != nil { p.standardInput = inp }
    do { try p.run() } catch { log("\(path) does not start: \(error)"); return "" }
    if let input { inp.fileHandleForWriting.write(Data(input.utf8)); try? inp.fileHandleForWriting.close() }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

func unique(_ a: [String]) -> [String] {
    var seen = Set<String>()
    return a.filter { seen.insert($0).inserted }
}

// MARK: - config.json

struct Scheduled: Codable {
    var open: [[String]]    // [["12:00", "12:30"], ["20:00", "06:00"]]
    var sites: [String]
}

/// More open time for single sites. A scheduled site gets it on top of its
/// usual hours; a blocked one opens in it only.
struct Extra: Codable {
    var days: [String]?     // "sun", "mon", ...; missing means every day
    var open: [String]      // ["16:00", "24:00"]
    var sites: [String]
}

/// Sites `sudo sitehours pause` may open for a while.
struct Pause: Codable {
    var sites: [String]
    var maxMinutes: Int?
}

struct Config: Codable {
    var timezone: String
    var blocked: [String]
    var scheduled: Scheduled?
    var extra: [Extra]?
    var pause: Pause?

    static let defaultMaxPause = 120

    /// A missing or broken config.json is an error, never an empty list.
    static func load(_ url: URL = Paths.config) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
    }
}

/// Sites that came in through the mailbox, kept in added.json (root only).
struct Added: Codable {
    var sites: [String]
    static func load() -> [String] {
        (try? Data(contentsOf: Paths.added)).flatMap { try? JSONDecoder().decode(Added.self, from: $0) }?.sites ?? []
    }
}

// MARK: - Sites

/// One list entry as written: "instagram.com", "m.tiktok.com",
/// "www.google.com/fbx" or "chrome://extensions".
struct Site {
    let key: String       // the entry, normalised; also Chrome's rule for it
    let hosts: [String]   // names for /etc/hosts, none for paths
    let isDomain: Bool    // a whole site: Chrome's rule then covers every subdomain

    init?(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if s.hasPrefix("chrome://") { key = s; hosts = []; isDomain = false; return }
        for p in ["https://", "http://"] where s.hasPrefix(p) { s.removeFirst(p.count) }
        while s.hasSuffix("/") { s.removeLast() }
        let host = String(s.split(separator: "/", maxSplits: 1).first ?? "")
        guard host.range(of: #"^([a-z0-9-]+\.)+[a-z]{2,}$"#, options: .regularExpression) != nil else { return nil }
        if s.count > host.count { key = s; hosts = []; isDomain = false; return }
        // example.com and www.example.com go together; deeper names stand alone.
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if bare.split(separator: ".").count == 2 {
            key = bare; hosts = [bare, "www." + bare]
        } else {
            key = host; hosts = [host]
        }
        isDomain = true
    }
}

func sites(_ list: [String]?) -> [Site] { (list ?? []).compactMap(Site.init) }
func keys(_ list: [String]?) -> Set<String> { Set(sites(list).map(\.key)) }

/// Turning these off would take search, sign-in, reCAPTCHA or the time check
/// (Clock.servers) with them. The mailbox refuses them, `sitehours check` too.
let neverBlock: Set<String> = [
    "google.com", "accounts.google.com", "apple.com", "cloudflare.com", "microsoft.com", "localhost",
]

/// Safari sends names past the hosts file while iCloud Private Relay is on.
/// Blocking its two entry names turns Private Relay off on this Mac.
let privateRelayHosts = ["mask.icloud.com", "mask-h2.icloud.com"]

// MARK: - Time windows

/// Minutes since midnight from "HH:MM"; "24:00" is the end of the day.
func minutes(_ hhmm: String) -> Int {
    let p = hhmm.split(separator: ":").compactMap { Int($0) }
    guard p.count == 2, (0...24).contains(p[0]), (0...59).contains(p[1]), p[0] * 60 + p[1] <= 1440 else { return -1 }
    return p[0] * 60 + p[1]
}

/// [from, to), may wrap past midnight.
func isOpen(_ windows: [[String]], at date: Date, timezone: TimeZone) -> Bool {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timezone
    let c = cal.dateComponents([.hour, .minute], from: date)
    let t = (c.hour ?? 0) * 60 + (c.minute ?? 0)
    return windows.contains { w in
        guard w.count == 2 else { return false }
        let a = minutes(w[0]), b = minutes(w[1])
        guard a >= 0, b >= 0 else { return false }
        return a <= b ? (t >= a && t < b) : (t >= a || t < b)
    }
}

let weekdays = ["sun": 1, "mon": 2, "tue": 3, "wed": 4, "thu": 5, "fri": 6, "sat": 7]

/// isOpen() for one window on the given weekdays only. A window past midnight
/// belongs to the day it starts on.
func isOpen(_ w: [String], days: [String]?, at date: Date, timezone: TimeZone) -> Bool {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timezone
    let c = cal.dateComponents([.weekday, .hour, .minute], from: date)
    guard w.count == 2, let today = c.weekday else { return false }
    let a = minutes(w[0]), b = minutes(w[1])
    guard a >= 0, b >= 0 else { return false }
    let t = (c.hour ?? 0) * 60 + (c.minute ?? 0)
    let on = days.map { Set($0.compactMap { weekdays[$0.lowercased()] }) } ?? Set(1...7)
    let yesterday = today == 1 ? 7 : today - 1
    return a <= b ? (on.contains(today) && t >= a && t < b)
                  : (on.contains(today) && t >= a) || (on.contains(yesterday) && t < b)
}

/// Keys of the sites open at `now`: scheduled ones in their hours, any site
/// in its extra time, the pause sites during a pause. Without a trusted time
/// nothing is open.
func openSites(_ c: Config, at now: Date?, pausedUntil: Date? = nil) -> Set<String> {
    guard let now, let tz = TimeZone(identifier: c.timezone) else { return [] }
    var open = Set<String>()
    if let s = c.scheduled, isOpen(s.open, at: now, timezone: tz) { open.formUnion(keys(s.sites)) }
    for e in c.extra ?? [] where isOpen(e.open, days: e.days, at: now, timezone: tz) { open.formUnion(keys(e.sites)) }
    if let until = pausedUntil, now < until { open.formUnion(keys(c.pause?.sites)) }
    return open
}

// MARK: - What to enforce

struct Enforcement {
    var hosts: [String]        // names pointed at 0.0.0.0 and ::
    var chrome: [String]       // Chrome's URLBlocklist
    var openHosts: Set<String> // names of sites open right now
}

/// The hosts file and Chrome's policy for the given open sites. Chrome reads
/// its policy only when it starts, so a site that opens by the clock stays out
/// of it and the hosts file alone opens and shuts it. Chrome keeps the rest:
/// paths the hosts file cannot see, every subdomain of a blocked site, and
/// the pause sites, which is why a pause asks for a Chrome restart.
func enforcement(_ c: Config, added: [String], open: Set<String>) -> Enforcement {
    let blocked = sites(c.blocked + added)
    var seen = Set<String>()
    let all = (blocked + sites(c.scheduled?.sites)).filter { seen.insert($0.key).inserted }
    let blockedKeys = Set(blocked.map(\.key))
    let extraKeys = Set((c.extra ?? []).flatMap { keys($0.sites) })

    let openHosts = Set(all.filter { open.contains($0.key) }.flatMap(\.hosts))
    let shut = all.filter { !open.contains($0.key) }
    let hosts = unique(shut.flatMap(\.hosts).filter { !openHosts.contains($0) } + privateRelayHosts)

    let rules = shut.filter { !$0.isDomain || (blockedKeys.contains($0.key) && !extraKeys.contains($0.key)) }
    let domains = Set(rules.filter(\.isDomain).map(\.key))
    let chrome = rules.filter { r in
        !(r.isDomain && domains.contains { r.key.hasSuffix("." + $0) })
    }.map(\.key)
    return Enforcement(hosts: hosts, chrome: chrome, openHosts: openHosts)
}

// MARK: - sitehours check

/// Everything wrong with a config, as sentences. Empty means fine. `added`
/// counts as blocked, so pause and extra may name mailbox sites.
func problems(_ c: Config, added: [String] = []) -> [String] {
    var out: [String] = []
    if TimeZone(identifier: c.timezone) == nil {
        out.append("timezone \"\(c.timezone)\" is unknown; this Mac uses \"\(TimeZone.current.identifier)\"")
    }
    func window(_ w: [String], _ where_: String) {
        if w.count != 2 || w.contains(where: { minutes($0) < 0 }) {
            out.append("\(where_): \(w) is not a window like [\"20:00\", \"06:00\"]")
        }
    }
    c.scheduled?.open.forEach { window($0, "scheduled.open") }
    for e in c.extra ?? [] {
        window(e.open, "extra.open")
        for d in e.days ?? [] where weekdays[d.lowercased()] == nil { out.append("extra.days: \"\(d)\" is not sun, mon, tue, wed, thu, fri or sat") }
    }
    let lists: [(String, [String]?)] = [("blocked", c.blocked), ("scheduled.sites", c.scheduled?.sites),
                                        ("extra.sites", c.extra?.flatMap(\.sites)), ("pause.sites", c.pause?.sites)]
    for (name, list) in lists {
        for raw in list ?? [] {
            guard let s = Site(raw) else { out.append("\(name): \"\(raw)\" is not a site"); continue }
            if s.isDomain && neverBlock.contains(s.key) {
                out.append("\(name): \(s.key) would break sign-in, search or the time check")
            }
        }
    }
    let known = keys(c.blocked + added).union(keys(c.scheduled?.sites))
    for e in c.extra ?? [] { for k in keys(e.sites) where !known.contains(k) { out.append("extra.sites: \(k) is in no other list, so it is never blocked") } }
    for k in keys(c.pause?.sites) where !known.contains(k) { out.append("pause.sites: \(k) is in no other list, so a pause has nothing to open") }
    return out
}
