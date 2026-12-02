import Foundation

// `sitehours setup <config.json> <page.html>`: a one-off page on 127.0.0.1
// for picking sites and hours, opened in the default browser. It starts from
// the installed config if there is one, writes the new config.json once it
// passes the same check as `sitehours check`, and exits. install.sh runs it
// as the user before it installs anything.
//
// Only this Mac can reach it, and only with the random token in the URL; the
// Host header must name the listener, so a web page cannot reach it through
// a DNS trick either.

struct Request {
    var method = "", path = "", query = [String: String](), headers = [String: String](), body = Data()
}

/// Reads one HTTP/1.1 request; nil on anything malformed or over 1 MB.
func readRequest(_ fd: Int32) -> Request? {
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 65536)
    let sep = Data("\r\n\r\n".utf8)
    var headEnd: Range<Data.Index>?
    while headEnd == nil {
        let n = read(fd, &buf, buf.count)
        guard n > 0, data.count < 1 << 20 else { return nil }
        data.append(contentsOf: buf[0..<n])
        headEnd = data.range(of: sep)
    }
    let head = String(decoding: data[..<headEnd!.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
    let first = head[0].split(separator: " ")
    guard first.count == 3 else { return nil }
    var r = Request()
    r.method = String(first[0])
    let target = first[1].split(separator: "?", maxSplits: 1)
    r.path = String(target[0])
    if target.count == 2 {
        for pair in target[1].split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { r.query[String(kv[0])] = String(kv[1]) }
        }
    }
    for line in head.dropFirst() {
        guard let i = line.firstIndex(of: ":") else { continue }
        r.headers[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
    }
    let length = Int(r.headers["content-length"] ?? "0") ?? 0
    guard length >= 0, length < 1 << 20 else { return nil }
    r.body = data[headEnd!.upperBound...]
    while r.body.count < length {
        let n = read(fd, &buf, buf.count)
        guard n > 0 else { return nil }
        r.body.append(contentsOf: buf[0..<n])
    }
    return r
}

func respond(_ fd: Int32, _ status: String, _ type: String, _ body: Data) {
    let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n" +
               "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
    var out = Data(head.utf8)
    out.append(body)
    out.withUnsafeBytes { p in
        var sent = 0
        while sent < p.count {
            let n = write(fd, p.baseAddress! + sent, p.count - sent)
            if n <= 0 { break }
            sent += n
        }
    }
}

func json(_ o: Any) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }

func setup(out: String, page: String) {
    guard let html = try? Data(contentsOf: URL(fileURLWithPath: page)) else { fail("No setup page at \(page).") }
    // Start from what is installed, else from an earlier run of the setup.
    let start = [Paths.config, URL(fileURLWithPath: out)].lazy
        .compactMap { try? Data(contentsOf: $0) }.first { (try? JSONDecoder().decode(Config.self, from: $0)) != nil }
        ?? Data("null".utf8)
    let token = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()

    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { fail("No socket for the setup page.") }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    addr.sin_port = 0
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, len) == 0 && listen(fd, 8) == 0 && getsockname(fd, $0, &len) == 0
        }
    }
    guard bound else { fail("The setup page could not start.") }
    let port = Int(UInt16(bigEndian: addr.sin_port))
    let host = "127.0.0.1:\(port)"
    let url = "http://\(host)/?t=\(token)"
    print("The setup opens in your browser. If it does not, open this address:\n  \(url)\n")
    fflush(stdout)
    if ProcessInfo.processInfo.environment["SITEHOURS_NO_OPEN"] == nil { run("/usr/bin/open", [url]) }

    let deadline = Date().addingTimeInterval(30 * 60)
    while true {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let left = Int32(max(0, deadline.timeIntervalSinceNow) * 1000)
        if left == 0 || poll(&p, 1, left) == 0 { fail("The setup was not finished within 30 minutes. Nothing installed.") }
        let c = accept(fd, nil, nil)
        guard c >= 0 else { continue }
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        defer { close(c) }
        guard let r = readRequest(c) else { continue }
        guard r.headers["host"] == host else { respond(c, "403 Forbidden", "text/plain", Data()); continue }
        let tokenOK = r.query["t"] == token || r.headers["x-token"] == token

        switch (r.method, r.path) {
        case ("GET", "/") where tokenOK:
            respond(c, "200 OK", "text/html; charset=utf-8", html)
        case ("GET", "/config") where tokenOK:
            respond(c, "200 OK", "application/json", start)
        case ("POST", "/save") where tokenOK:
            let config: Config
            do { config = try JSONDecoder().decode(Config.self, from: r.body) } catch {
                respond(c, "422 Unprocessable Content", "application/json", json(["problems": ["The page sent something unreadable: \(error)"]]))
                continue
            }
            let p = problems(config, added: Added.load())
            if !p.isEmpty { respond(c, "422 Unprocessable Content", "application/json", json(["problems": p])); continue }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            do { try enc.encode(config).write(to: URL(fileURLWithPath: out)) } catch {
                respond(c, "500 Internal Server Error", "application/json", json(["problems": ["\(error)"]]))
                continue
            }
            respond(c, "200 OK", "application/json", json(["ok": true]))
            print("Setup saved to \(out).")
            fflush(stdout)
            return
        case (_, "/favicon.ico"):
            respond(c, "404 Not Found", "text/plain", Data())
        default:
            respond(c, "403 Forbidden", "text/plain", Data())
        }
    }
}
