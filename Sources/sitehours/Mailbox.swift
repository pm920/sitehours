import Foundation

// New blocks without a password: one site per line in the user's mailbox
// file (`sitehours add` writes it), picked up within seconds and kept for good
// in added.json, which only root can write. Nothing here can remove or loosen
// a block.

/// Returns how many sites came in.
func readMailbox() -> Int {
    guard let box = Paths.mailbox, let text = try? String(contentsOf: box, encoding: .utf8) else { return 0 }
    try? FileManager.default.removeItem(at: box)
    var added = Added.load()
    var count = 0
    for raw in text.split(whereSeparator: \.isNewline) {
        guard let s = Site(String(raw)) else { log("mailbox: \(raw) is not a site"); continue }
        if s.isDomain && neverBlock.contains(s.key) { log("mailbox: \(s.key) is never blocked"); continue }
        if added.contains(where: { Site($0)?.key == s.key }) { continue }
        added.append(s.key)
        count += 1
        log("mailbox: \(s.key) blocked")
    }
    if count > 0, let data = try? JSONEncoder().encode(Added(sites: added)) { try? data.write(to: Paths.added) }
    return count
}
