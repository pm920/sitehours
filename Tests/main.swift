// Which sites are open when, from a real config, without root or network.
//   ./Tests/run.sh [config.json [added.json]]
// Checks the day in config.example.json: Instagram and Reddit always shut,
// YouTube 12:00-12:30 and 20:00-06:00 plus Sundays from 16:00, X daily
// 20:00-20:30, a pause opening the game sites. A config of your own passes if
// it keeps that day. SITEHOURS_DUMP=1 prints what is enforced at each moment.
import Foundation

let argv = CommandLine.arguments
let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let configURL = argv.count > 1 ? URL(fileURLWithPath: argv[1]) : here.appendingPathComponent("config.example.json")
let config = try Config.load(configURL)
let added: [String] = argv.count > 2
    ? (try JSONDecoder().decode(Added.self, from: Data(contentsOf: URL(fileURLWithPath: argv[2])))).sites : []
let tz = TimeZone(identifier: config.timezone)!
var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
var bad = 0
var dump: [String: [String: [String]]] = [:]

func at(_ d: Int, _ h: Int, _ mi: Int) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: mi))!
}
func fail(_ s: String) { print("  FAIL \(s)"); bad += 1 }

/// x/youtube: should X and YouTube be open at this moment?
func check(_ name: String, _ now: Date?, x: Bool, youtube: Bool, pausedUntil: Date? = nil) {
    let e = enforcement(config, added: added, open: openSites(config, at: now, pausedUntil: pausedUntil))
    let shut = Set(e.hosts)
    dump[name] = ["hosts": e.hosts.sorted(), "chrome": e.chrome.sorted()]
    for (h, want) in [("x.com", x), ("www.x.com", x), ("twitter.com", x), ("www.youtube.com", youtube), ("youtu.be", youtube)] {
        if shut.contains(h) == want { fail("\(name): \(h) should be \(want ? "open" : "shut")") }
    }
    for h in ["www.instagram.com", "instagram.com", "www.reddit.com", "old.reddit.com", "tiktok.com", "mask.icloud.com"] where !shut.contains(h) {
        fail("\(name): \(h) open")
    }
    for r in ["instagram.com", "reddit.com", "tiktok.com"] where !e.chrome.contains(r) { fail("\(name): \(r) missing in Chrome") }
    for r in ["x.com", "youtube.com", "old.reddit.com", "m.tiktok.com"] where e.chrome.contains(r) { fail("\(name): \(r) in Chrome") }
    let window = now.map { isOpen(config.scheduled?.open ?? [], at: $0, timezone: tz) } ?? false
    if e.chrome.contains("www.google.com/fbx") == window { fail("\(name): www.google.com/fbx in Chrome should follow the scheduled hours") }
    let pause = keys(config.pause?.sites)
    let paused = pausedUntil.map { now != nil && now! < $0 } ?? false
    for k in pause {
        let inChrome = e.chrome.contains { k == $0 || k.hasSuffix("." + $0) }
        if inChrome == paused { fail("\(name): pause site \(k) in Chrome while \(paused ? "paused" : "not paused")") }
        if shut.contains(k) == paused { fail("\(name): pause site \(k) \(paused ? "shut in" : "open outside") a pause") }
    }
}

// Wednesday 2 December 2026, Sunday 6 December 2026
check("Wed 19:59", at(2, 19, 59), x: false, youtube: false)
check("Wed 20:00", at(2, 20, 0), x: true, youtube: true)
check("Wed 20:29", at(2, 20, 29), x: true, youtube: true)
check("Wed 20:30", at(2, 20, 30), x: false, youtube: true)
check("Wed 12:10", at(2, 12, 10), x: false, youtube: true)
check("Wed 12:30", at(2, 12, 30), x: false, youtube: false)
check("Thu 00:30", at(3, 0, 30), x: false, youtube: true)
check("Thu 06:00", at(3, 6, 0), x: false, youtube: false)
check("Sun 15:59", at(6, 15, 59), x: false, youtube: false)
check("Sun 17:00", at(6, 17, 0), x: false, youtube: true)
check("Sun 20:15", at(6, 20, 15), x: true, youtube: true)
check("Mon 07:00", at(7, 7, 0), x: false, youtube: false)
check("Mon 07:00 paused", at(7, 7, 0), x: false, youtube: false, pausedUntil: at(7, 8, 0))
check("Mon 08:00 pause over", at(7, 8, 0), x: false, youtube: false, pausedUntil: at(7, 8, 0))
check("no trusted time", nil, x: false, youtube: false)
check("no trusted time, paused", nil, x: false, youtube: false, pausedUntil: at(7, 8, 0))

for p in problems(config, added: added) { fail("config: \(p)") }
if ProcessInfo.processInfo.environment["SITEHOURS_DUMP"] != nil {
    let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
    print(String(decoding: try enc.encode(dump), as: UTF8.self))
}
print(bad == 0 ? "all green (\(configURL.lastPathComponent))" : "\(bad) FAILED")
exit(bad == 0 ? 0 : 1)
