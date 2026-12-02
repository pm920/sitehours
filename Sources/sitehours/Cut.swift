import Foundation

// When a window closes, a browser keeps its open connection to youtube.com and
// a reload goes through it, hosts file or not. pf cuts it: block rules for the
// sites' current addresses in an anchor of our own under com.apple/* (pf.conf
// stays untouched), then the existing states killed so the next packet meets
// the rules and gets a reset. Google serves search and sign-in from the same
// addresses, so the rules stand for 15 seconds only; browsers reconnect.

let anchorName = "com.apple/sitehours"
let cutSeconds = 15.0

func isIP(_ s: String) -> Bool {
    var v4 = in_addr(), v6 = in6_addr()
    return inet_pton(AF_INET, s, &v4) == 1 || inet_pton(AF_INET6, s, &v6) == 1
}

/// Current addresses from DNS itself; dig skips the hosts file, which already
/// points these names at 0.0.0.0. Asked three times to catch the rotation.
func liveAddresses(_ hosts: [String]) -> [String] {
    var ips = Set<String>()
    for h in hosts {
        for _ in 0..<3 {
            for type in ["A", "AAAA"] {
                run("/usr/bin/dig", ["+short", "+time=2", "+tries=1", h, type])
                    .split(separator: "\n").map(String.init).filter(isIP).forEach { ips.insert($0) }
            }
        }
    }
    return ips.sorted()
}

/// Leftovers from a run that died inside the 15 seconds.
func clearCut() {
    run("/sbin/pfctl", ["-a", anchorName, "-F", "rules"])
    let tokenFile = Paths.home.appendingPathComponent("pf-token")
    if let t = try? String(contentsOf: tokenFile, encoding: .utf8) {
        run("/sbin/pfctl", ["-X", t.trimmingCharacters(in: .whitespacesAndNewlines)])
        try? FileManager.default.removeItem(at: tokenFile)
    }
}

func cut(_ hosts: [String]) {
    let ips = liveAddresses(hosts)
    guard !ips.isEmpty else { log("cut: no addresses found"); return }
    // pfctl -E counts references, so pf goes off again only if we were the one to turn it on.
    let enabled = run("/sbin/pfctl", ["-E"])
    let token = enabled.range(of: #"Token : (\d+)"#, options: .regularExpression)
        .map { String(enabled[$0]).components(separatedBy: " : ").last ?? "" }
    if let token { try? token.write(to: Paths.home.appendingPathComponent("pf-token"), atomically: true, encoding: .utf8) }
    let rules = "block return out quick proto { tcp udp } from any to { \(ips.joined(separator: ", ")) }\n"
    run("/sbin/pfctl", ["-a", anchorName, "-f", "-"], input: rules)
    for ip in ips { run("/sbin/pfctl", ["-k", ip.contains(":") ? "::/0" : "0.0.0.0/0", "-k", ip]) }
    log("connections cut: \(ips.count) addresses, \(Int(cutSeconds)) s")
    DispatchQueue.main.asyncAfter(deadline: .now() + cutSeconds) { clearCut() }
}
