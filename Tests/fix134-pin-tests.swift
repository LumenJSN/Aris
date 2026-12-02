// fix134 part 2, item 2: the MCP sign-in's requests are pinned against DNS rebinding. Each request's host is resolved
// once (ArisMCPOAuthCore.pinnedAddresses), every address checked (public, unless it is the MCP server's own host), and
// the connection made to one of exactly those addresses (ArisMCPLiveFetch, ArisMCPPinnedHTTP), the name kept for Host,
// TLS's server name and the certificate. The full sign-in with a rebinding token endpoint is in mcpauth-tests.swift
// (maRebindTests); here the pieces: the request written, the answer read, the rules, redirects, and one real exchange
// over this Mac's loopback. Nothing outside this Mac is reached.
import Foundation
import Network

func runFix134PinTests() {
    let previous = ArisMCPOAuthCore.resolve
    defer { ArisMCPOAuthCore.resolve = previous }
    fix134PinRequest()
    fix134PinParse()
    fix134PinRules()
    fix134PinRedirects()
    fix134PinLoopback()
}

/// A fetcher whose connection is a fake: each exchange is kept and answered by `answer`.
private final class PinRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var exchanges: [ArisMCPPinnedExchange] = []
    var answer: (ArisMCPPinnedExchange) -> ArisMCPPinnedOutcome = { _ in .reply(ArisMCPWebReply(status: 200, headers: [:], body: Data("{}".utf8))) }
    lazy var fetcher = ArisMCPLiveFetch { [unowned self] exchange in
        self.lock.withLock { self.exchanges.append(exchange) }
        return self.answer(exchange)
    }
    func fetch(_ address: String, method: String = "GET", body: String? = nil, own: String? = nil) -> Result<ArisMCPWebReply, ArisMCPWhy> {
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = method
        if let body { request.httpBody = Data(body.utf8); request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type") }
        return fetcher.fetch(request, maxBytes: 4_096, ownHost: own)
    }
}

private func fix134PinRequest() {
    var request = URLRequest(url: URL(string: "https://auth.example.test:8443/token?x=1&y=%20z")!)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Basic abc", forHTTPHeaderField: "Authorization")
    request.httpBody = Data("grant_type=refresh_token".utf8)
    let text = ArisMCPPinnedHTTP.requestBytes(request, host: "auth.example.test", port: 8443, tls: true).map { String(decoding: $0, as: UTF8.self) } ?? ""
    check(text.hasPrefix("POST /token?x=1&y=%20z HTTP/1.1\r\nHost: auth.example.test:8443\r\n") && text.contains("\r\nAccept: application/json\r\n")
          && text.contains("\r\nAuthorization: Basic abc\r\n") && text.contains("\r\nUser-Agent: Aris\r\n") && text.contains("\r\nAccept-Encoding: identity\r\n")
          && text.contains("\r\nConnection: close\r\n") && text.hasSuffix("Content-Length: 24\r\n\r\ngrant_type=refresh_token"),
          "fix134 pin request: method, target, Host with its port, headers, no compression, close, and the body with its length")
    var plain = URLRequest(url: URL(string: "https://auth.example.test/.well-known/x")!)
    plain.setValue("application/json", forHTTPHeaderField: "Accept")
    let get = ArisMCPPinnedHTTP.requestBytes(plain, host: "auth.example.test", port: 443, tls: true).map { String(decoding: $0, as: UTF8.self) } ?? ""
    check(get.hasPrefix("GET /.well-known/x HTTP/1.1\r\nHost: auth.example.test\r\n") && !get.contains("Content-Length") && get.hasSuffix("\r\n\r\n"),
          "fix134 pin request: a GET on the scheme's own port has a bare Host and no body")
    var injected = URLRequest(url: URL(string: "https://auth.example.test/token")!)
    injected.setValue("x\r\nX-Evil: 1", forHTTPHeaderField: "Accept")
    var host = URLRequest(url: URL(string: "https://auth.example.test/token")!)
    host.setValue("evil.example", forHTTPHeaderField: "Host")
    let hostText = ArisMCPPinnedHTTP.requestBytes(host, host: "auth.example.test", port: 443, tls: true).map { String(decoding: $0, as: UTF8.self) } ?? ""
    // Foundation may drop such a header itself; either way no injected line is ever written.
    let injectedText = ArisMCPPinnedHTTP.requestBytes(injected, host: "auth.example.test", port: 443, tls: true).map { String(decoding: $0, as: UTF8.self) }
    check((injectedText == nil || !injectedText!.contains("X-Evil")) && hostText.contains("Host: auth.example.test\r\n") && !hostText.contains("evil.example"),
          "fix134 pin request: a header with a line break isn't written; a Host header of the caller's never replaces the checked name")
}

private func fix134PinParse() {
    func parse(_ text: String, closed: Bool = false, max: Int = 1_000) -> ArisMCPPinnedHTTP.Parsed {
        ArisMCPPinnedHTTP.parse(Data(text.utf8), closed: closed, maxBytes: max)
    }
    func body(_ parsed: ArisMCPPinnedHTTP.Parsed) -> String? {
        if case .complete(let reply) = parsed { return String(decoding: reply.body, as: UTF8.self) }
        return nil
    }
    check(body(parse("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Type: application/json\r\n\r\nhello")) == "hello"
          && parse("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel") == .incomplete && parse("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel", closed: true) == .invalid,
          "fix134 pin parse: a Content-Length body, whole; cut short it waits, closed short it is refused")
    if case .complete(let reply) = parse("HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Bearer x=1\r\nContent-Length: 0\r\n\r\n") {
        check(reply.status == 401 && reply.headers["www-authenticate"] == "Bearer x=1", "fix134 pin parse: status and headers (names lowercased)")
    } else { check(false, "fix134 pin parse: status and headers (names lowercased)") }
    check(body(parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5;ext=1\r\nhello\r\n6\r\n world\r\n0\r\n\r\n")) == "hello world"
          && body(parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nok\r\n0\r\nX-Trailer: 1\r\n\r\n")) == "ok"
          && parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhel") == .incomplete
          && parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\nhello\r\n0\r\n\r\n") == .invalid,
          "fix134 pin parse: chunked bodies (extensions, trailers), waiting for the rest, refusing a bad size")
    check(body(parse("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")) == "ok"
          && body(parse("HTTP/1.1 200 OK\r\n\r\nto the end", closed: true)) == "to the end" && parse("HTTP/1.1 200 OK\r\n\r\nto the end") == .incomplete
          && body(parse("HTTP/1.1 204 No Content\r\n\r\n")) == "",
          "fix134 pin parse: an informational head passed over, a body read to the close, a 204 with none")
    check(parse("HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\n", max: 10) == .tooLarge
          && parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n10\r\n0123456789abcdef\r\n0\r\n\r\n", max: 10) == .tooLarge
          && parse("HTTP/1.1 200 OK\r\n\r\n0123456789abcdef", max: 10) == .tooLarge,
          "fix134 pin parse: an answer past the limit, however it is sent")
    check(parse("HTTP/1.1 200 OK\r\nContent-Length: 5, 6\r\n\r\nhello") == .invalid && parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\n\r\nx") == .invalid
          && parse("HTTP/1.1 101 Switching Protocols\r\n\r\n") == .invalid && parse("SSH-2.0-x\r\n\r\n") == .invalid
          && parse(String(repeating: "x", count: ArisMCPPinnedHTTP.maxHead + 10)) == .invalid,
          "fix134 pin parse: two lengths, a coding not asked for, an upgrade, no HTTP, an endless head: refused")
    // Review of part 2: what a server could send forever is bounded.
    check(parse(String(repeating: "HTTP/1.1 103 Early Hints\r\n\r\n", count: 5) + "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n") == .invalid
          && parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + String(repeating: "0", count: 2_000)) == .invalid
          && parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n" + String(repeating: "X-T: 1\r\n", count: 9_000)) == .invalid
          && parse("HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n") == .invalid,
          "fix134 pin parse: endless 1xx heads, size line or trailers, and a length below zero: refused")
}

private func fix134PinRules() {
    let lock = NSLock()
    nonisolated(unsafe) var lookups: [String] = []
    nonisolated(unsafe) var answers: [String: [String]] = [:]
    ArisMCPOAuthCore.resolve = { host in
        lock.withLock { lookups.append(host) }
        return lock.withLock { answers[host] } ?? ["93.184.215.14"]
    }
    // The task's case: a first lookup public, a second private. The check passes on the first; the request, which looks
    // the name up again for itself and connects to what that lookup gave, is refused.
    nonisolated(unsafe) var rebinding = 0
    ArisMCPOAuthCore.resolve = { host in
        lock.withLock { lookups.append(host); rebinding += 1 }
        return rebinding == 1 ? ["93.184.215.14"] : ["127.0.0.1"]
    }
    let recorder = PinRecorder()
    check(ArisMCPOAuthCore.isReachable("https://rebind.example.test/token", server: "https://mcp.example.test/mcp"),
          "fix134 pin rules: the rebinding name passes the discovery check (its first lookup is public)")
    if case .failure = recorder.fetch("https://rebind.example.test/token", method: "POST", body: "code=SECRET") {
        check(recorder.exchanges.isEmpty, "fix134 pin rules: its second lookup is private: the request is refused, nothing connects, the code stays")
    } else { check(false, "fix134 pin rules: its second lookup is private: the request is refused, nothing connects, the code stays") }
    ArisMCPOAuthCore.resolve = { host in
        lock.withLock { lookups.append(host) }
        return lock.withLock { answers[host] } ?? ["93.184.215.14"]
    }

    // A public name: one lookup, the connection to exactly that address, the name for Host and TLS.
    lookups = []
    let steady = PinRecorder()
    let fine = steady.fetch("https://auth.example.test/token", method: "POST", body: "code=x")
    let sent = steady.exchanges.first
    check((try? fine.get())?.status == 200 && lookups == ["auth.example.test"] && steady.exchanges.count == 1 && sent?.address == "93.184.215.14"
          && sent?.host == "auth.example.test" && sent?.port == 443 && sent?.tls == true,
          "fix134 pin rules: a public name is looked up once and connected to at that address over TLS, by its name")
    // Every address must be public; any private one refuses the request.
    answers["mixed.example.test"] = ["93.184.215.14", "10.0.0.5"]
    answers["v6.example.test"] = ["2606:2800:220:1::1", "fd00::1"]
    answers["none.example.test"] = []
    for host in ["mixed.example.test", "v6.example.test", "none.example.test", "localhost", "printer.local", "intranet", "127.0.0.1", "10.1.2.3",
                 "[::1]", "2130706433", "0x7f.1", "169.254.169.254"] {
        let recorder = PinRecorder()
        if case .failure = recorder.fetch("https://\(host)/token") {
            check(recorder.exchanges.isEmpty, "fix134 pin rules: `\(host)` is refused before anything connects")
        } else { check(false, "fix134 pin rules: `\(host)` is refused before anything connects") }
    }
    // A public address written as one: no lookup, connected to as it is.
    lookups = []
    let literal = PinRecorder()
    _ = literal.fetch("https://93.184.215.14/token")
    check(lookups.isEmpty && literal.exchanges.first?.address == "93.184.215.14", "fix134 pin rules: a public address written as one is its own only address")
    // The MCP server's own host may be on the LAN (and over plain http); no other host may.
    answers["mcp.lan.test"] = ["192.168.1.20"]
    let own = PinRecorder()
    _ = own.fetch("https://mcp.lan.test/.well-known/oauth-protected-resource", own: "mcp.lan.test")
    _ = own.fetch("http://mcp.lan.test:8080/mcp", own: "mcp.lan.test")
    let notOwn = PinRecorder()
    let refusedLAN = notOwn.fetch("https://mcp.lan.test/token", own: "mcp.example.test")
    let refusedHTTP = notOwn.fetch("http://auth.example.test/token", own: "mcp.example.test")
    check(own.exchanges.map(\.address) == ["192.168.1.20", "192.168.1.20"] && own.exchanges.map(\.tls) == [true, false] && own.exchanges.last?.port == 8080
          && (try? refusedLAN.get()) == nil && (try? refusedHTTP.get()) == nil && notOwn.exchanges.isEmpty,
          "fix134 pin rules: the server's own host may be private and http; another host neither")
    // A connection that doesn't come up tries the next checked address; a failure after sending is final.
    answers["two.example.test"] = ["93.184.215.14", "93.184.215.15"]
    let retry = PinRecorder()
    retry.answer = { $0.address == "93.184.215.14" ? .unreachable("down") : .reply(ArisMCPWebReply(status: 200, headers: [:], body: Data())) }
    let retried = retry.fetch("https://two.example.test/x")
    let final = PinRecorder()
    final.answer = { _ in .failed("reset") }
    let failed = final.fetch("https://two.example.test/x")
    check((try? retried.get())?.status == 200 && retry.exchanges.map(\.address) == ["93.184.215.14", "93.184.215.15"]
          && (try? failed.get()) == nil && final.exchanges.count == 1,
          "fix134 pin rules: an address that doesn't connect gives way to the next checked one; a failure after the request went is final")
    // A user or password in the address is refused (nothing ever carries one).
    let userinfo = PinRecorder()
    check((try? userinfo.fetch("https://user:pass@auth.example.test/x").get()) == nil && userinfo.exchanges.isEmpty,
          "fix134 pin rules: an address with a user or password is refused")
}

private func fix134PinRedirects() {
    let lock = NSLock()
    nonisolated(unsafe) var lookups = 0
    nonisolated(unsafe) var flip = false
    ArisMCPOAuthCore.resolve = { _ in
        lock.withLock { lookups += 1 }
        return lock.withLock { flip } ? ["127.0.0.1"] : ["93.184.215.14"]
    }
    func moved(_ status: Int, _ location: String) -> ArisMCPWebReply { ArisMCPWebReply(status: status, headers: ["location": location], body: Data()) }
    // Same host: followed, its name looked up again for the new request.
    let same = PinRecorder()
    same.answer = { exchange in
        String(decoding: exchange.request, as: UTF8.self).hasPrefix("GET /next ") ? .reply(ArisMCPWebReply(status: 200, headers: [:], body: Data("done".utf8)))
            : .reply(moved(302, "/next"))
    }
    let followed = same.fetch("https://auth.example.test/start")
    check((try? followed.get()).map { String(decoding: $0.body, as: UTF8.self) } == "done" && same.exchanges.count == 2 && lookups == 2,
          "fix134 pin redirects: a redirect to the same host is followed, and the host looked up again for it")
    // Pinned again: a name that turns private for the redirect's request is refused there.
    lookups = 0
    let turning = PinRecorder()
    turning.answer = { _ in
        lock.withLock { flip = true }
        return .reply(moved(307, "https://auth.example.test/again"))
    }
    let turned = turning.fetch("https://auth.example.test/start", method: "POST", body: "code=x")
    lock.withLock { flip = false }
    check((try? turned.get()) == nil && turning.exchanges.count == 1, "fix134 pin redirects: the redirect's own lookup is checked; private there, refused")
    // Another host, or plain http: not followed (the 3xx is the answer).
    let away = PinRecorder()
    away.answer = { _ in .reply(moved(302, "https://evil.example.test/steal")) }
    let down = PinRecorder()
    down.answer = { _ in .reply(moved(301, "http://auth.example.test/plain")) }
    check((try? away.fetch("https://auth.example.test/token", method: "POST", body: "code=x").get())?.status == 302 && away.exchanges.count == 1
          && (try? down.fetch("https://auth.example.test/token").get())?.status == 301 && down.exchanges.count == 1,
          "fix134 pin redirects: to another host or to http, never followed")
    // A 303 after a POST becomes a GET without its body; a 307 keeps both.
    let seeOther = PinRecorder()
    seeOther.answer = { exchange in exchange.request.count > 0 && String(decoding: exchange.request, as: UTF8.self).hasPrefix("POST") ? .reply(moved(303, "/result"))
        : .reply(ArisMCPWebReply(status: 200, headers: [:], body: Data())) }
    _ = seeOther.fetch("https://auth.example.test/form", method: "POST", body: "secret=1")
    let second = seeOther.exchanges.dropFirst().first.map { String(decoding: $0.request, as: UTF8.self) } ?? ""
    check(second.hasPrefix("GET /result HTTP/1.1") && !second.contains("secret=1") && !second.contains("Content-Type"),
          "fix134 pin redirects: a 303 after a POST is a GET without the body")
    // At most a few hops.
    let loop = PinRecorder()
    loop.answer = { _ in .reply(moved(302, "/again")) }
    check((try? loop.fetch("https://auth.example.test/x").get()) == nil && loop.exchanges.count == ArisMCPLiveFetch.maxRedirects + 1,
          "fix134 pin redirects: a redirect loop ends after \(ArisMCPLiveFetch.maxRedirects) hops")
}

/// One real exchange (plain http, as to a server's own LAN host) over this Mac's loopback: the connection goes to the
/// address given, the name rides in Host, a chunked answer is read whole.
private func fix134PinLoopback() {
    let queue = DispatchQueue(label: "fix134-pin-loopback")
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    guard let listener = try? NWListener(using: parameters) else { return check(false, "fix134 pin loopback: a listener") }
    let lock = NSLock()
    nonisolated(unsafe) var seen = Data()
    listener.newConnectionHandler = { connection in
        connection.start(queue: queue)
        func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, _ in
                if let data { lock.withLock { seen.append(data) } }
                let head = lock.withLock { seen }
                guard head.range(of: Data("\r\n\r\nhi".utf8)) != nil || complete else { return read() }
                let answer = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Type: application/json\r\n\r\n4\r\n{\"a\"\r\n3\r\n:1}\r\n0\r\n\r\n"
                connection.send(content: Data(answer.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        read()
    }
    let ready = DispatchSemaphore(value: 0)
    listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
    listener.start(queue: queue)
    defer { listener.cancel() }
    guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else { return check(false, "fix134 pin loopback: listening") }
    var request = URLRequest(url: URL(string: "http://mcp.lan.test:\(port)/mcp")!)
    request.httpMethod = "POST"
    request.httpBody = Data("hi".utf8)
    guard let bytes = ArisMCPPinnedHTTP.requestBytes(request, host: "mcp.lan.test", port: port, tls: false) else { return check(false, "fix134 pin loopback: written") }
    let outcome = ArisMCPPinnedHTTP.live(ArisMCPPinnedExchange(address: "127.0.0.1", port: port, host: "mcp.lan.test", tls: false, request: bytes,
                                                               maxBytes: 1_000, timeout: 5))
    let received = String(decoding: lock.withLock { seen }, as: UTF8.self)
    check(outcome == .reply(ArisMCPWebReply(status: 200, headers: ["transfer-encoding": "chunked", "content-type": "application/json"], body: Data("{\"a\":1}".utf8)))
          && received.hasPrefix("POST /mcp HTTP/1.1\r\nHost: mcp.lan.test:\(port)\r\n") && received.hasSuffix("\r\n\r\nhi"),
          "fix134 pin loopback: a real exchange with the address given, the name as Host, a chunked answer read whole (\(outcome))")
    // Nothing listens: nothing was sent, so another address may be tried.
    let closed = ArisMCPPinnedHTTP.live(ArisMCPPinnedExchange(address: "127.0.0.1", port: 9, host: "mcp.lan.test", tls: false, request: bytes,
                                                              maxBytes: 1_000, timeout: 3))
    if case .unreachable = closed { check(true, "fix134 pin loopback: a port nobody listens on is unreachable (nothing sent)") }
    else { check(false, "fix134 pin loopback: a port nobody listens on is unreachable (nothing sent): \(closed)") }
}
