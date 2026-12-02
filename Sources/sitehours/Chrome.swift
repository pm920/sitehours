import Foundation

// Chrome's managed policy for the installing user. Measured with Chrome 157:
// Chrome reads it at start only; a running Chrome keeps the old state even
// after cfprefsd restarts. So it carries what can wait for the next start:
// paths the hosts file cannot see (Google's games on www.google.com/fbx),
// every subdomain of a blocked site, guest mode and proxies off. Incognito
// stays allowed, since the hosts file and this list apply there too.

func chromePolicy(urls: [String]) -> Data {
    let dict: [String: Any] = [
        "URLBlocklist": urls,
        "IncognitoModeAvailability": 0,
        "BrowserGuestModeEnabled": false,
        "BrowserAddPersonEnabled": false,
        // A proxy resolves names on its side and never asks the hosts file.
        "ProxySettings": ["ProxyMode": "direct"],
    ]
    return (try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)) ?? Data()
}

/// Writes only on change and says whether it did. macOS serves the old file
/// until cfprefsd restarts, and a Chrome starting meanwhile would read that,
/// so restart it and write once more.
@discardableResult
func writeChromePolicy(urls: [String]) -> Bool {
    guard let path = Paths.chromePolicy else { return false }
    let want = chromePolicy(urls: urls)
    if (try? Data(contentsOf: path)) == want { return false }
    let write = {
        do {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try want.write(to: path)
            chmod(path.path, 0o644)
        } catch {
            log("writing Chrome's policy failed: \(error)")
        }
    }
    write()
    run("/usr/bin/killall", ["cfprefsd"])
    if !Paths.isTest { Thread.sleep(forTimeInterval: 2) }
    write()
    log("Chrome policy written: \(urls.count) rules")
    return true
}

/// After a pause the user's Chrome still runs with the pause sites unblocked.
/// Quit it, so the next start reads every rule again. Headless instances
/// belong to scripts and stay.
func quitChrome() {
    var n = 0
    for pid in run("/usr/bin/pgrep", ["-x", "Google Chrome"]).split(separator: "\n").compactMap({ Int32($0) }) {
        if run("/bin/ps", ["-o", "args=", "-p", String(pid)]).contains("--headless") { continue }
        kill(pid, SIGTERM)
        n += 1
    }
    if n > 0 { log("pause over, Chrome quit so it starts with every rule") }
}
