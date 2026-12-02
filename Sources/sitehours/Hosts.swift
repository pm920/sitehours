import Foundation

// The block every browser honours: Chrome asks /etc/hosts before any DNS,
// secure DNS included, Safari goes through mDNSResponder. 0.0.0.0 and :: per
// name, because an IPv4 line alone may leave the IPv6 answer open.

let blockBegin = "# >>> SiteHours: managed by io.github.pm920.sitehours, edits come back"
let blockEnd = "# <<< SiteHours"

/// What macOS ships; used when the file is missing or empty.
let stockHosts = """
##
# Host Database
#
# localhost is used to configure the loopback interface
# when the system is booting.  Do not change this entry.
##
127.0.0.1\tlocalhost
255.255.255.255\tbroadcasthost
::1             localhost
"""

/// The file with our block on top. Lines of the user's own that name a
/// blocked host are dropped, since a line pointing it elsewhere would win.
func hostsContent(current: String, blocked: [String]) -> String {
    let names = Set(blocked)
    var rest: [String] = []
    var inside = false
    let base = current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? stockHosts : current
    for line in base.components(separatedBy: "\n") {
        if line == blockBegin { inside = true; continue }
        if line == blockEnd { inside = false; continue }
        if inside { continue }
        let code = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let tokens = code.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if tokens.count >= 2, tokens.dropFirst().contains(where: { names.contains($0.lowercased()) }) { continue }
        rest.append(line)
    }
    while rest.last == "" { rest.removeLast() }
    var block = [blockBegin]
    for h in blocked { block += ["0.0.0.0 \(h)", ":: \(h)"] }
    block.append(blockEnd)
    return (block + rest).joined(separator: "\n") + "\n"
}

func readHosts() -> String { (try? String(contentsOf: Paths.hosts, encoding: .utf8)) ?? "" }

/// Atomic replace, so no reader ever sees half a file.
func writeHosts(_ s: String) {
    let tmp = Paths.hosts.deletingLastPathComponent().appendingPathComponent("hosts.sitehours")
    do {
        try Data(s.utf8).write(to: tmp)
        chmod(tmp.path, 0o644)
        guard rename(tmp.path, Paths.hosts.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    } catch {
        log("writing the hosts file failed: \(error)")
    }
}

func flushDNS() {
    run("/usr/bin/dscacheutil", ["-flushcache"])
    run("/usr/bin/killall", ["-HUP", "mDNSResponder"])
}

/// Addresses the system resolver returns for a name, hosts file included.
func resolve(_ host: String) -> [String] {
    var hints = addrinfo()
    hints.ai_socktype = SOCK_STREAM
    var res: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, "443", &hints, &res) == 0 else { return [] }
    defer { freeaddrinfo(res) }
    var out: [String] = []
    var p = res
    while let a = p {
        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(a.pointee.ai_addr, a.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
            out.append(String(cString: buf))
        }
        p = a.pointee.ai_next
    }
    return out
}

/// The real test of the block, not the file: does a blocked name resolve to
/// the sink, and does an open one still resolve elsewhere?
func selfTest(blocked: String, control: String) -> String {
    if Paths.isTest { return "test" }
    let b = resolve(blocked)
    let c = resolve(control)
    let sink: Set<String> = ["0.0.0.0", "::"]
    if b.isEmpty || !b.allSatisfy(sink.contains) { return "FAILED: \(blocked) -> \(b)" }
    if c.isEmpty || c.contains(where: sink.contains) { return "FAILED: \(control) -> \(c)" }
    return "ok"
}
