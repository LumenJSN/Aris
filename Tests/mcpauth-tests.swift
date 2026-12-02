// Tests for the MCP OAuth sign-in (ArisMCPOAuth*), the HTTP transport's bearer and one retry, the service icons
// (ArisMCPIcons) and the Obsidian list/check (ArisObsidianRead). Every authorization server and site is a fake in
// memory; the only sockets are this Mac's loopback (the sign-in listener, the fake MCP server). Nothing real is reached.
import AppKit
import CryptoKit
import Foundation

/// A web in memory: each request is recorded, and answered by `route` (nil: a 404).
private final class MAFakeWeb: ArisMCPWebFetching {
    struct Seen { let method: String; let url: String; let headers: [String: String]; let body: String }
    private let lock = NSLock()
    private(set) var seen: [Seen] = []
    var route: (URLRequest) -> ArisMCPWebReply?
    init(route: @escaping (URLRequest) -> ArisMCPWebReply? = { _ in nil }) { self.route = route }

    /// fix134 part 2: with `pins` on, every request goes through the live fetcher's pinning (ArisMCPLiveFetch) with a
    /// connection that is a fake: each exchange (the address it would connect to, the name, the bytes) is kept, and the
    /// bytes are read back into a request for `route`.
    var pins = false
    private(set) var exchanges: [ArisMCPPinnedExchange] = []
    private lazy var live = ArisMCPLiveFetch { [unowned self] exchange in self.answer(exchange) }

    func fetch(_ request: URLRequest, maxBytes: Int, ownHost: String?) -> Result<ArisMCPWebReply, ArisMCPWhy> {
        pins ? live.fetch(request, maxBytes: maxBytes, ownHost: ownHost) : direct(request, maxBytes: maxBytes)
    }

    private func answer(_ exchange: ArisMCPPinnedExchange) -> ArisMCPPinnedOutcome {
        lock.withLock { exchanges.append(exchange) }
        guard let request = maRequest(exchange) else { return .failed("unreadable request") }
        switch direct(request, maxBytes: exchange.maxBytes) {
        case .success(let reply): return .reply(reply)
        case .failure(let why): return .failed(why.text)
        }
    }

    private func direct(_ request: URLRequest, maxBytes: Int) -> Result<ArisMCPWebReply, ArisMCPWhy> {
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        lock.withLock { seen.append(Seen(method: request.httpMethod ?? "GET", url: request.url?.absoluteString ?? "", headers: request.allHTTPHeaderFields ?? [:], body: body)) }
        guard let reply = route(request) else { return .success(ArisMCPWebReply(status: 404, headers: [:], body: Data())) }
        guard reply.body.count <= maxBytes else { return .failure(ArisMCPWhy("the service's answer was too large")) }
        return .success(reply)
    }

    func count(_ url: String) -> Int { lock.withLock { seen.filter { $0.url == url }.count } }
    func requests(_ url: String) -> [Seen] { lock.withLock { seen.filter { $0.url == url } } }
}

/// A pinned exchange's bytes read back into the request it was (method, the Host header's name and the target, headers,
/// body), as a server would see it.
func maRequest(_ exchange: ArisMCPPinnedExchange) -> URLRequest? {
    guard let end = exchange.request.range(of: Data("\r\n\r\n".utf8)),
          let head = String(data: exchange.request[..<end.lowerBound], encoding: .utf8) else { return nil }
    let lines = head.components(separatedBy: "\r\n")
    let first = lines[0].split(separator: " ")
    guard first.count == 3, first[2] == "HTTP/1.1" else { return nil }
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
        let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2 { headers[parts[0]] = parts[1] }
    }
    guard let host = headers["Host"], let url = URL(string: (exchange.tls ? "https://" : "http://") + host + first[1]) else { return nil }
    var request = URLRequest(url: url)
    request.httpMethod = String(first[0])
    for (name, value) in headers where name != "Host" { request.setValue(value, forHTTPHeaderField: name) }
    let body = exchange.request[end.upperBound...]
    if !body.isEmpty { request.httpBody = Data(body) }
    return request
}

private func maJSON(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> ArisMCPWebReply {
    ArisMCPWebReply(status: status, headers: headers, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
}

private func maForm(_ body: String) -> [String: String] {
    var fields: [String: String] = [:]
    for pair in body.split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
        if parts.count == 2 { fields[parts[0]] = parts[1] }
    }
    return fields
}

private func maQuery(_ url: URL) -> [String: String] {
    Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
}

/// GETs a loopback address and returns its status (0 when nothing listens there).
private func maGet(_ address: String) -> Int {
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var status = 0
    ArisNoStore.session.dataTask(with: URL(string: address)!) { _, response, _ in
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        done.signal()
    }.resume()
    _ = done.wait(timeout: .now() + 10)
    return status
}

private let maServer = "https://mcp.example.test/mcp"
private let maIssuer = "https://auth.example.test"

/// An authorization server that does everything right, with what each test changes.
private func maAuthServer(registration: Bool = true, authorize: String = maIssuer + "/authorize", methods: [String] = ["S256"],
                          token: @escaping (String) -> ArisMCPWebReply = { _ in maJSON(["access_token": "at_FIRST_123456", "token_type": "Bearer",
                                                                                         "expires_in": 3600, "refresh_token": "rt_FIRST_123456"]) }) -> MAFakeWeb {
    MAFakeWeb { request in
        let url = request.url!.absoluteString
        switch (request.httpMethod ?? "GET", url) {
        case ("POST", maServer):
            return ArisMCPWebReply(status: 401, headers: ["www-authenticate": #"Bearer resource_metadata="https://mcp.example.test/.well-known/oauth-protected-resource/mcp", scope="files:read""#], body: Data())
        case ("GET", "https://mcp.example.test/.well-known/oauth-protected-resource/mcp"):
            return maJSON(["resource": maServer, "authorization_servers": [maIssuer], "scopes_supported": ["files:read", "files:write"]])
        case ("GET", maIssuer + "/.well-known/oauth-authorization-server"):
            var metadata: [String: Any] = ["issuer": maIssuer, "authorization_endpoint": authorize, "token_endpoint": maIssuer + "/token",
                                           "revocation_endpoint": maIssuer + "/revoke", "code_challenge_methods_supported": methods]
            if registration { metadata["registration_endpoint"] = maIssuer + "/register" }
            return maJSON(metadata)
        case ("POST", maIssuer + "/register"):
            return maJSON(["client_id": "client-123", "token_endpoint_auth_method": "none"], status: 201)
        case ("POST", maIssuer + "/token"):
            return token(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
        case ("POST", maIssuer + "/revoke"):
            return ArisMCPWebReply(status: 200, headers: [:], body: Data())
        default:
            return nil
        }
    }
}

private func maHub(_ web: MAFakeWeb, open: @escaping (URL) -> Bool, target: String = maServer) -> (ArisMCPHub, ArisMCPMemorySecrets, URL, String)? {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aris-mcpauth-tests-\(UUID().uuidString.prefix(6))")
    let secrets = ArisMCPMemorySecrets(), vault = ArisMCPMemorySecrets()
    let oauth = ArisMCPOAuth(vault: vault, web: web, openBrowser: open)
    let hub = ArisMCPHub(store: ArisMCPStore(file: folder.appendingPathComponent("mcp-servers.json"), secrets: secrets), secrets: secrets, oauth: oauth,
                         icons: ArisMCPIcons(folder: folder.appendingPathComponent("icons"), web: web))
    guard case .success(let server) = hub.save(id: nil, name: "remote", target: target, secretName: nil, secret: nil) else { return nil }
    return (hub, vault, folder, server.id)
}

private func maSignIn(_ hub: ArisMCPHub, _ id: String, clientID: String? = nil, clientSecret: String? = nil) -> ArisMCPAuthStatus {
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var got = ArisMCPAuthStatus(.error, "no answer")
    hub.signIn(id: id, clientID: clientID, clientSecret: clientSecret) { status in
        got = status
        done.signal()
    }
    _ = done.wait(timeout: .now() + 30)
    return got
}

/// The browser: comes back to the redirect with a code and `state` (the page's own, unless told otherwise).
private final class MABrowser: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var opened: [URL] = []
    var state: ((String) -> String) = { $0 }
    var answers = true
    var lastRedirect: String?

    func open(_ url: URL) -> Bool {
        lock.withLock { opened.append(url) }
        guard answers else { return true }
        let query = maQuery(url)
        let redirect = query["redirect_uri"] ?? ""
        lastRedirect = redirect
        let state = self.state(query["state"] ?? "")
        DispatchQueue.global().async { _ = maGet(redirect + "?code=CODE_abc&state=" + (state.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? state)) }
        return true
    }
}

func runMCPAuthTests() {
    // No test reaches a real name server: names resolve through this stand-in (a public address unless listed).
    let live = ArisMCPOAuthCore.resolve
    ArisMCPOAuthCore.resolve = { host in maResolved[host] ?? ["93.184.215.14"] }
    defer { ArisMCPOAuthCore.resolve = live }
    maHostCheckTests()
    maCoreTests()
    maLoopbackTests()
    maSignInTests()
    maRefreshTests()
    maTransportRetryTests()
    maSignOutTests()
    maIconTests()
    maRebindTests()
    maObsidianTests()
}

/// What the stand-in resolver answers for the names the host check is tried with.
private let maResolved: [String: [String]?] = [
    "rebind.example.com": ["127.0.0.1"], "mixed.example.com": ["93.184.215.14", "10.0.0.1"], "v6local.example.com": ["fe80::1%en0"],
    "mapped.example.com": ["::ffff:192.168.1.1"], "nowhere.example.com": nil, "public.example.com": ["93.184.215.14", "2606:2800:21f:cb07:6820:80da:af6b:8b2c"],
]

/// Security review of the MCP sign-in: the private-host check went by how an address was written. Now an IP literal is
/// judged by its number (inet_pton), a non-canonical IPv4 form is refused, and a name by every address it resolves to.
private func maHostCheckTests() {
    let refused = ["2130706433", "0x7f.1", "0x7f000001", "0177.0.0.1", "127.1", "017700000001", "0.0.0.0", "::", "[::1]", "::ffff:127.0.0.1",
                   "::ffff:7f00:1", "::127.0.0.1", "::ffff:10.0.0.1", "fe80::1", "[fe80::1%25en0]", "fc00::1", "fd12:3456::1", "febf::1",
                   "100.64.0.1", "100.127.255.255", "169.254.169.254", "192.168.1.1", "172.16.0.1", "10.255.255.255", "127.0.0.1.",
                   "localhost.", "LOCALHOST", "x.localhost", "64:ff9b::7f00:1", "2002:7f00:1::1", "ff02::1", "224.0.0.1",
                   "rebind.example.com", "mixed.example.com", "v6local.example.com", "mapped.example.com", "nowhere.example.com"]
    for host in refused {
        check(ArisMCPOAuthCore.isPrivateHost(host), "mcp host check: \(host) is on this Mac or a private network (or can't be told), refused")
    }
    let allowed = ["8.8.8.8", "1.1.1.1", "100.128.0.1", "172.32.0.1", "2001:4860:4860::8888", "[2606:4700:4700::1111]", "::ffff:8.8.8.8",
                   "public.example.com", "auth.example.com"]
    for host in allowed {
        check(!ArisMCPOAuthCore.isPrivateHost(host), "mcp host check: \(host) is on the public internet")
    }
    check(ArisMCPOAuthCore.isPrivateAddress("2130706433") == true && ArisMCPOAuthCore.isPrivateAddress("example.com") == nil
          && ArisMCPOAuthCore.isPrivateAddress("8.8.8.8") == false,
          "mcp host check: a number that isn't a dotted quad is refused, a name is no address")
    check(!ArisMCPOAuthCore.isReachable("https://rebind.example.com/token", server: "https://mcp.example.test/mcp")
          && ArisMCPOAuthCore.isReachable("https://public.example.com/token", server: "https://mcp.example.test/mcp"),
          "mcp host check: an endpoint whose name resolves to this Mac is unreachable; a public one is fine")
}

// MARK: - Pure parts

private func maCoreTests() {
    // RFC 7636 appendix B.
    check(ArisMCPOAuthCore.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
          "mcp oauth: the S256 challenge matches RFC 7636's example")
    let one = ArisMCPOAuthCore.pkcePair(), two = ArisMCPOAuthCore.pkcePair()
    check(one != nil && one!.verifier.count == 43 && one!.verifier.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
          && one!.challenge == ArisMCPOAuthCore.challenge(for: one!.verifier) && one!.verifier != two!.verifier,
          "mcp oauth: a PKCE pair is a fresh 43-character base64url verifier and its S256 challenge")
    let states = (0..<20).compactMap { _ in ArisMCPOAuthCore.newState() }
    check(states.count == 20 && Set(states).count == 20 && states.allSatisfy { $0.count == 43 }, "mcp oauth: every state is new and long")
    check(ArisMCPOAuthCore.isSecureEndpoint("https://auth.example.com/token") && !ArisMCPOAuthCore.isSecureEndpoint("http://auth.example.com/token")
          && !ArisMCPOAuthCore.isSecureEndpoint("https://user:pw@auth.example.com/token") && !ArisMCPOAuthCore.isSecureEndpoint("https://auth.example.com/t#x")
          && !ArisMCPOAuthCore.isSecureEndpoint("file:///etc/passwd") && !ArisMCPOAuthCore.isSecureEndpoint("javascript:alert(1)"),
          "mcp oauth: only https endpoints, with no user, password or fragment")
    let good: [String: Any] = ["issuer": "https://a.test", "authorization_endpoint": "https://a.test/authorize", "token_endpoint": "https://a.test/token",
                               "code_challenge_methods_supported": ["S256"]]
    let data = { (object: [String: Any]) in try! JSONSerialization.data(withJSONObject: object) }
    check(ArisMCPOAuthCore.serverMetadata(data(good), issuer: "https://a.test").map(\.tokenEndpoint) == .success("https://a.test/token"),
          "mcp oauth: good metadata is read")
    check(ArisMCPOAuthCore.serverMetadata(data(good.merging(["token_endpoint": "http://a.test/token"]) { $1 }), issuer: "https://a.test") == .failure(.notSecure)
          && ArisMCPOAuthCore.serverMetadata(data(good.merging(["authorization_endpoint": "http://127.0.0.1:9/authorize"]) { $1 }), issuer: "https://a.test") == .failure(.notSecure)
          && ArisMCPOAuthCore.serverMetadata(data(good.merging(["revocation_endpoint": "http://a.test/r"]) { $1 }), issuer: "https://a.test") == .failure(.notSecure),
          "mcp oauth: a non-https authorization, token or revocation endpoint is refused")
    check(ArisMCPOAuthCore.serverMetadata(data(good), issuer: "https://other.test") == .failure(.wrongIssuer),
          "mcp oauth: metadata about another issuer is refused")
    check(ArisMCPOAuthCore.serverMetadata(data(good.merging(["code_challenge_methods_supported": ["plain"]]) { $1 }), issuer: "https://a.test") == .failure(.noS256),
          "mcp oauth: a server without S256 is refused")
    check(ArisMCPOAuthCore.authorizationURL(endpoint: "http://a.test/authorize", clientID: "c", redirect: "http://127.0.0.1:1/callback", challenge: "x",
                                            state: "s", resource: maServer, scope: nil) == nil, "mcp oauth: no sign-in page that isn't https")
    let page = ArisMCPOAuthCore.authorizationURL(endpoint: "https://a.test/authorize?prompt=consent", clientID: "c+1", redirect: "http://127.0.0.1:5/callback",
                                                 challenge: "CH", state: "ST", resource: maServer, scope: "a b")
    let query = page.map(maQuery) ?? [:]
    check(query["code_challenge_method"] == "S256" && query["code_challenge"] == "CH" && query["state"] == "ST" && query["resource"] == maServer
          && query["response_type"] == "code" && query["client_id"] == "c+1" && query["prompt"] == "consent" && query["scope"] == "a b"
          && page?.absoluteString.contains("c%2B1") == true, "mcp oauth: the sign-in page carries S256, the state, the resource and an escaped client id")
    let challenge = ArisMCPOAuthCore.bearerChallenge(#"Bearer realm="mcp", resource_metadata="https://x.test/.well-known/oauth-protected-resource", scope="a b", error=invalid_token"#)
    check(challenge?["resource_metadata"] == "https://x.test/.well-known/oauth-protected-resource" && challenge?["scope"] == "a b" && challenge?["error"] == "invalid_token"
          && ArisMCPOAuthCore.bearerChallenge("Basic realm=x") == nil, "mcp oauth: a Bearer challenge's parameters are read")
    check(ArisMCPOAuthCore.resourceMetadataCandidates(server: "https://x.test/mcp") == ["https://x.test/.well-known/oauth-protected-resource/mcp", "https://x.test/.well-known/oauth-protected-resource"]
          && ArisMCPOAuthCore.serverMetadataCandidates(issuer: "https://a.test/tenant") == ["https://a.test/.well-known/oauth-authorization-server/tenant",
                                                                                           "https://a.test/.well-known/openid-configuration/tenant", "https://a.test/tenant/.well-known/openid-configuration"]
          && ArisMCPOAuthCore.serverMetadataCandidates(issuer: "http://a.test").isEmpty, "mcp oauth: discovery addresses follow RFC 9728 and RFC 8414")
    check(ArisMCPOAuthCore.resourceMatches("https://x.test/mcp", server: "https://x.test/mcp") && ArisMCPOAuthCore.resourceMatches("https://x.test", server: "https://x.test/mcp")
          && !ArisMCPOAuthCore.resourceMatches("https://evil.test/mcp", server: "https://x.test/mcp") && !ArisMCPOAuthCore.resourceMatches("https://x.test/other", server: "https://x.test/mcp"),
          "mcp oauth: resource metadata must name this server")
    let token = { (object: [String: Any]) in ArisMCPOAuthCore.tokens(status: 200, body: data(object)) }
    check(token(["access_token": "abc\r\nX-Evil: 1", "token_type": "Bearer"]) == .failure(.unreadable) && token(["access_token": "abc", "token_type": "mac"]) == .failure(.unreadable)
          && token(["access_token": "abc def", "token_type": "bearer"]) == .failure(.unreadable),
          "mcp oauth: a token that would break a header, or isn't Bearer, is refused")
    check(ArisMCPOAuthCore.tokens(status: 400, body: data(["error": "invalid_grant"])) == .failure(.invalidGrant)
          && ArisMCPOAuthCore.tokens(status: 400, body: data(["error": "<script>"])) == .failure(.refused("HTTP 400")),
          "mcp oauth: invalid_grant is told apart; another error is only a plain word")
    let titled = ArisMCPClient.tool(["name": "get_meeting_notes", "annotations": ["title": "Read meeting notes", "readOnlyHint": true]])
    let bare = ArisMCPClient.tool(["name": "share_note"])
    check(titled.map { ArisMCPHub.toolRow($0, composio: false)["title"] as? String } == "Read meeting notes"
          && bare.map { ArisMCPHub.toolRow($0, composio: false)["title"] == nil && ArisMCPHub.toolRow($0, composio: false)["name"] as? String == "share_note" } == true,
          "mcp oauth: a settings row's tool carries the server's own title when it gave one")
    check(ArisMCPHub.reasonLine(ArisMCPHTTP.needsSignInLine, stdio: false) == ArisMCPHub.needsSignInShown
          && ArisMCPHub.reasonLine(ArisMCPHTTP.expiredLine, stdio: false) == ArisMCPHub.expiredShown, "mcp oauth: a 401 says sign in, or sign in again, in the user's words")
    check(!ArisMCPOAuthCore.isClientID("abc&redirect_uri=https://evil.test") && !ArisMCPOAuthCore.isClientID("a#b") && ArisMCPOAuthCore.isClientID("client-123.apps_x:y@z"),
          "mcp oauth: a client id can't carry parameters into the sign-in page")
    check(["127.0.0.1", "10.1.2.3", "192.168.0.9", "172.20.0.1", "169.254.169.254", "localhost", "printer.local", "[::1]", "fd00::1", "intranet"].allSatisfy(ArisMCPOAuthCore.isPrivateHost)
          && !["auth.example.com", "8.8.8.8", "172.32.0.1"].contains(where: ArisMCPOAuthCore.isPrivateHost)
          && !ArisMCPOAuthCore.isReachable("https://10.0.0.5/token", server: maServer) && ArisMCPOAuthCore.isReachable("https://10.0.0.5/token", server: "https://10.0.0.5/mcp")
          && ArisMCPOAuthCore.isReachable("https://auth.example.com/token", server: maServer), "mcp oauth: no endpoint on this Mac or the LAN unless it is the server's own host")
    check(!ArisMCPOAuthCore.resourceMatches(nil, server: maServer), "mcp oauth: resource metadata must name its resource")
    check(ArisMCPHub.userClient(id: "my client", secret: nil).map { $0 != nil } != .success(true) && ArisMCPHub.userClient(id: nil, secret: "s") != .success(nil)
          && ArisMCPHub.userClient(id: "abc", secret: "sec").map { $0?.auth } == .success("client_secret_basic"),
          "mcp oauth: the user's client id is checked, and a secret needs an id")
}

// MARK: - Loopback listener

private func maLoopbackTests() {
    // A wrong state ends the sign-in, gets a 400 and closes the listener.
    let wrong = ArisMCPOAuthLoopback(state: "RIGHT_STATE", port: nil, timeout: 20)
    guard case .success(let port) = wrong.start() else { return check(false, "mcp loopback: it starts") }
    check(maGet("http://127.0.0.1:\(port)/favicon.ico") == 404 && wrong.isListening, "mcp loopback: another path is a 404 and the wait goes on")
    check(maGet("http://127.0.0.1:\(port)/callback?code=x&state=WRONG") == 400 && wrong.isListening,
          "mcp loopback: a wrong state is rejected with a 400, and a page that sends one can't end the sign-in")
    check(maGet("http://127.0.0.1:\(port)/callback?code=GOOD&state=RIGHT_STATE") == 200 && wrong.wait() == .code("GOOD", issuer: nil) && !wrong.isListening,
          "mcp loopback: the right state after a wrong one still signs in, then it closes")
    Thread.sleep(forTimeInterval: 0.2)
    check(maGet("http://127.0.0.1:\(port)/callback?code=x&state=RIGHT_STATE") == 0, "mcp loopback: nothing listens after the answer")
    let hammered = ArisMCPOAuthLoopback(state: "S9", port: nil, timeout: 20)
    if case .success(let port9) = hammered.start() {
        for _ in 0..<ArisMCPOAuthLoopback.maxStrikes { _ = maGet("http://127.0.0.1:\(port9)/callback?code=x&state=NO") }
        check(hammered.wait() == .stateMismatch && !hammered.isListening, "mcp loopback: only many wrong states end it")
    }
    // The right state: the code, then closed.
    let right = ArisMCPOAuthLoopback(state: "S2", port: nil, timeout: 20)
    guard case .success(let port2) = right.start() else { return check(false, "mcp loopback: it starts again") }
    check(maGet("http://127.0.0.1:\(port2)/callback?code=C0DE&state=S2&iss=https%3A%2F%2Fa.test") == 200 && right.wait() == .code("C0DE", issuer: "https://a.test")
          && !right.isListening, "mcp loopback: the expected state's code is taken once, then it closes")
    // The time limit closes it with no timer left.
    let slow = ArisMCPOAuthLoopback(state: "S3", port: nil, timeout: 0.3)
    _ = slow.start()
    check(slow.wait() == .timedOut && !slow.isListening, "mcp loopback: the time limit ends the wait and closes the listener")
    let cancelled = ArisMCPOAuthLoopback(state: "S4", port: nil, timeout: 20)
    _ = cancelled.start()
    cancelled.cancel()
    check(cancelled.wait() == .cancelled && !cancelled.isListening, "mcp loopback: a cancel closes it at once")
    check(ArisMCPOAuthLoopback.judge(method: "GET", target: "/callback?code=x&state=S", host: "evil.test:5", port: 5, state: "S").outcome == nil
          && ArisMCPOAuthLoopback.judge(method: "POST", target: "/callback?code=x&state=S", host: "127.0.0.1:5", port: 5, state: "S").outcome == nil
          && ArisMCPOAuthLoopback.judge(method: "GET", target: "/callback?error=access_denied&state=S", host: "127.0.0.1:5", port: 5, state: "S").outcome == .denied("access_denied"),
          "mcp loopback: only GET to its own host:port counts; a denial is told")
    check(!ArisMCPOAuthLoopback.page(.code("CODE_SECRET_1", issuer: nil)).contains("CODE_SECRET_1") && ArisMCPOAuthLoopback.page(.stateMismatch).contains("earlier attempt"),
          "mcp loopback: its pages never echo the request")
}

// MARK: - Sign in

private func maSignInTests() {
    let browser = MABrowser()
    let web = maAuthServer()
    guard let (hub, vault, folder, id) = maHub(web, open: browser.open) else { return check(false, "mcp oauth: the remote server is added") }
    defer { try? FileManager.default.removeItem(at: folder) }
    check(hub.authStatus(id: id).state == .signedOut && hub.settingsList().first?["auth"] == nil,
          "mcp oauth: a new server is signed out, and its row shows no sign-in until the server asks for one")
    let status = maSignIn(hub, id)
    check(status.state == .signedIn, "mcp oauth: dynamic registration, browser, loopback and code give a sign-in (\(status))")
    let page = browser.opened.first
    let query = page.map(maQuery) ?? [:]
    let tokenBody = maForm(web.requests(maIssuer + "/token").first?.body ?? "")
    check(page?.absoluteString.hasPrefix(maIssuer + "/authorize?") == true && query["client_id"] == "client-123" && query["scope"] == "files:read"
          && query["resource"] == maServer && (query["redirect_uri"] ?? "").hasPrefix("http://127.0.0.1:") && (query["redirect_uri"] ?? "").hasSuffix("/callback"),
          "mcp oauth: the page is the server's own, for this resource, coming back to the loopback")
    check(tokenBody["grant_type"] == "authorization_code" && tokenBody["code"] == "CODE_abc" && tokenBody["client_id"] == "client-123"
          && ArisMCPOAuthCore.challenge(for: tokenBody["code_verifier"] ?? "") == query["code_challenge"] && tokenBody["redirect_uri"] == query["redirect_uri"]
          && tokenBody["resource"] == maServer, "mcp oauth: the code is traded with the verifier of the page's challenge")
    let registered = web.requests(maIssuer + "/register").first.flatMap { try? JSONSerialization.jsonObject(with: Data($0.body.utf8)) as? [String: Any] }
    check((registered?["redirect_uris"] as? [String]) == [query["redirect_uri"] ?? ""] && registered?["token_endpoint_auth_method"] as? String == "none",
          "mcp oauth: the client is registered for exactly this redirect, as a public client")
    check(vault.all[id]?.contains("at_FIRST_123456") == true, "mcp oauth: the tokens are in the Keychain store")
    // Never in a file, a row, a status or anything a brain reads.
    let rows = String(decoding: (try? JSONSerialization.data(withJSONObject: ["servers": hub.settingsList()])) ?? Data(), as: UTF8.self)
    let onDisk = (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).compactMap { try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }.joined()
    check(rows.contains("\"signedIn\"") && !rows.contains("at_FIRST") && !rows.contains("rt_FIRST") && !onDisk.contains("at_FIRST") && !onDisk.contains("rt_FIRST")
          && !(status.message ?? "").contains("FIRST"), "mcp oauth: tokens never reach a file, a settings row or a status")
    if let redirect = browser.lastRedirect {
        check(maGet(redirect + "?code=again&state=x") == 0, "mcp oauth: no listener is left open after a sign-in")
    }
    // A URL change signs out: the new address never gets the old one's token.
    _ = hub.save(id: id, name: "remote", target: "https://mcp.example.test/other", secretName: nil, secret: nil)
    check(vault.all[id] == nil && web.count(maIssuer + "/revoke") == 2 && hub.authStatus(id: id).state == .signedOut,
          "mcp oauth: a changed URL revokes and deletes the old sign-in")

    // The authorization page isn't https: the browser is never opened, no listener stays.
    let unsafeBrowser = MABrowser()
    if let (unsafeHub, _, unsafeFolder, unsafeId) = maHub(maAuthServer(authorize: "http://auth.example.test/authorize"), open: unsafeBrowser.open) {
        let refused = maSignIn(unsafeHub, unsafeId)
        check(refused.state == .error && unsafeBrowser.opened.isEmpty, "mcp oauth: a non-https authorization endpoint is refused before the browser opens")
        try? FileManager.default.removeItem(at: unsafeFolder)
    }
    // Metadata that sends the token to the LAN: refused before the browser opens.
    let lanBrowser = MABrowser()
    let lanWeb = maAuthServer()
    let lanRoute = lanWeb.route
    lanWeb.route = { request in
        guard request.url?.absoluteString == maIssuer + "/.well-known/oauth-authorization-server" else { return lanRoute(request) }
        return maJSON(["issuer": maIssuer, "authorization_endpoint": maIssuer + "/authorize", "token_endpoint": "https://192.168.1.10/token",
                       "registration_endpoint": maIssuer + "/register", "code_challenge_methods_supported": ["S256"]])
    }
    if let (lanHub, _, lanFolder, lanId) = maHub(lanWeb, open: lanBrowser.open) {
        let refused = maSignIn(lanHub, lanId)
        check(refused.state == .error && lanBrowser.opened.isEmpty && lanWeb.count("https://192.168.1.10/token") == 0,
              "mcp oauth: a token endpoint on the LAN is refused (\(refused.message ?? ""))")
        try? FileManager.default.removeItem(at: lanFolder)
    }
    // A sign-out during the code-for-token trade wins: nothing is saved after it.
    let raceBrowser = MABrowser()
    nonisolated(unsafe) var raceHub: ArisMCPHub?
    nonisolated(unsafe) var raceId = ""
    let raceWeb = maAuthServer(token: { _ in
        _ = raceHub?.signOut(id: raceId)
        return maJSON(["access_token": "at_LATE_000000", "token_type": "Bearer", "refresh_token": "rt_LATE_000000"])
    })
    if let (hub2, vault2, folder2, id2) = maHub(raceWeb, open: raceBrowser.open) {
        raceHub = hub2
        raceId = id2
        let raced = maSignIn(hub2, id2)
        check(raced.state == .signedOut && vault2.all[id2] == nil && hub2.authStatus(id: id2).state == .signedOut,
              "mcp oauth: a sign-out during the trade isn't undone by a late save (\(raced))")
        try? FileManager.default.removeItem(at: folder2)
    }
    // No registration: the user's own client id is asked for, with the redirect to register.
    let noRegistration = MABrowser()
    if let (needsHub, _, needsFolder, needsId) = maHub(maAuthServer(registration: false), open: noRegistration.open) {
        let needs = maSignIn(needsHub, needsId)
        check(needs.state == .needsClientID && needs.redirectURI == "http://127.0.0.1:33418/callback" && noRegistration.opened.isEmpty
              && needsHub.authStatus(id: needsId).state == .needsClientID, "mcp oauth: no dynamic registration asks for a client id")
        let withClient = maSignIn(needsHub, needsId, clientID: "user-client", clientSecret: "user_SECRET_9876")
        let sent = needsHub.oauth.web is MAFakeWeb ? (needsHub.oauth.web as! MAFakeWeb).requests(maIssuer + "/token").last : nil
        check(withClient.state == .signedIn && maQuery(noRegistration.opened.last!)["redirect_uri"] == "http://127.0.0.1:33418/callback"
              && sent?.headers["Authorization"] == "Basic " + Data("user-client:user_SECRET_9876".utf8).base64EncodedString()
              && !(sent?.body.contains("user_SECRET") ?? true), "mcp oauth: the user's own client signs in on the fixed port, its secret only in Basic auth")
        _ = needsHub.save(id: needsId, name: "remote", target: "https://other.example.test/mcp", secretName: nil, secret: nil)
        check(needsHub.oauth.store.userClient(needsId) == nil && (try? needsHub.oauth.store.record(needsId).get()) == nil,
              "mcp oauth: a changed URL forgets the user's own client too (its secret never goes to the new address)")
        try? FileManager.default.removeItem(at: needsFolder)
    }
    // A state mismatch at the callback: no token is asked for.
    let forged = MABrowser()
    forged.state = { _ in "FORGED" }
    let forgedWeb = maAuthServer()
    if let (forgedHub, forgedVault, forgedFolder, forgedId) = maHub(forgedWeb, open: forged.open) {
        forgedHub.oauth.signInTimeout = 2
        let mismatch = maSignIn(forgedHub, forgedId)
        check(mismatch.state == .error && forgedWeb.count(maIssuer + "/token") == 0 && forgedVault.all.isEmpty,
              "mcp oauth: a state mismatch at the callback is rejected and nothing is traded (\(mismatch.message ?? ""))")
        try? FileManager.default.removeItem(at: forgedFolder)
    }
    // Cancel: the wait ends at once, nothing is kept.
    let idle = MABrowser()
    idle.answers = false
    if let (cancelHub, cancelVault, cancelFolder, cancelId) = maHub(maAuthServer(), open: idle.open) {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var ended: ArisMCPAuthStatus?
        cancelHub.signIn(id: cancelId, clientID: nil, clientSecret: nil) { ended = $0; done.signal() }
        for _ in 0..<100 where idle.opened.isEmpty { Thread.sleep(forTimeInterval: 0.05) }
        let waiting = cancelHub.authStatus(id: cancelId)
        check(waiting.state == .signingIn && waiting.page == idle.opened.first && (waiting.row["page"] as? String)?.hasPrefix("https://") == true
              && (cancelHub.settingsList().first?["auth"] as? [String: Any])?["state"] as? String == "signingIn",
              "mcp oauth: the row says signing in while the browser is open, with the page for 링크 복사")
        cancelHub.cancelSignIn(id: cancelId)
        _ = done.wait(timeout: .now() + 5)
        let redirect = idle.opened.first.flatMap { maQuery($0)["redirect_uri"] } ?? "http://127.0.0.1:1/callback"
        check(ended?.state == .signedOut && cancelVault.all.isEmpty && maGet(redirect + "?code=x&state=y") == 0
              && cancelHub.authStatus(id: cancelId).state == .signedOut, "mcp oauth: cancel ends the sign-in and closes the listener")
        try? FileManager.default.removeItem(at: cancelFolder)
    }
}

// MARK: - Refresh

private func maRecord(resource: String, access: String?, refresh: String?, changed: Date = Date(timeIntervalSinceNow: -3_600)) -> ArisMCPOAuthRecord {
    ArisMCPOAuthRecord(resource: ArisMCPOAuthCore.resource(of: resource)!, issuer: maIssuer, tokenEndpoint: maIssuer + "/token", revocationEndpoint: maIssuer + "/revoke",
                       client: ArisMCPOAuthCore.Client(id: "client-123", secret: nil, auth: "none"), accessToken: access, refreshToken: refresh,
                       expiresAt: nil, scope: nil, expired: false, changedAt: changed)
}

private func maRefreshTests() {
    let calls = NSLock()
    nonisolated(unsafe) var tokenCalls = 0
    let web = maAuthServer(token: { body in
        calls.withLock { tokenCalls += 1 }
        Thread.sleep(forTimeInterval: 0.3)
        return maForm(body)["refresh_token"] == "rt_DEAD_000000" ? maJSON(["error": "invalid_grant"], status: 400)
            : maJSON(["access_token": "at_NEW_7777777", "token_type": "Bearer", "expires_in": 3600])
    })
    guard let (hub, _, folder, id) = maHub(web, open: { _ in false }), let server = hub.servers().first(where: { $0.id == id }) else { return check(false, "mcp refresh: set up") }
    defer { try? FileManager.default.removeItem(at: folder) }
    _ = hub.oauth.store.save(maRecord(resource: maServer, access: "at_OLD_1111111", refresh: "rt_LIVE_222222"), for: id)
    // Four callers refused the same token at once: one refresh, the same new token for all.
    let group = DispatchGroup()
    let got = NSLock()
    nonisolated(unsafe) var tokens: [String?] = []
    for _ in 0..<4 {
        DispatchQueue.global().async(group: group) {
            let fresh = hub.oauth.refresh(server, rejected: "at_OLD_1111111")
            got.withLock { tokens.append(fresh) }
        }
    }
    _ = group.wait(timeout: .now() + 10)
    check(tokenCalls == 1 && tokens.count == 4 && tokens.allSatisfy { $0 == "at_NEW_7777777" }, "mcp refresh: concurrent 401s share one refresh (\(tokenCalls) calls)")
    let refreshed = maForm(web.requests(maIssuer + "/token").first?.body ?? "")
    check(refreshed["grant_type"] == "refresh_token" && refreshed["refresh_token"] == "rt_LIVE_222222" && refreshed["resource"] == maServer,
          "mcp refresh: the refresh grant names the resource")
    check(hub.oauth.refresh(server, rejected: "at_NEW_7777777") == nil && tokenCalls == 1, "mcp refresh: a token refreshed moments ago is never refreshed again")
    // A refresh token the service no longer takes: expired, nothing tried again.
    _ = hub.oauth.store.save(maRecord(resource: maServer, access: "at_GONE_333333", refresh: "rt_DEAD_000000"), for: id)
    check(hub.oauth.refresh(server, rejected: "at_GONE_333333") == nil && hub.authStatus(id: id).state == .expired
          && hub.oauth.accessToken(server) == nil, "mcp refresh: invalid_grant is an expired sign-in")
    // A record for another address is never used.
    _ = hub.oauth.store.save(maRecord(resource: "https://elsewhere.test/mcp", access: "at_ELSE_444444", refresh: nil), for: id)
    check(hub.oauth.accessToken(server) == nil && hub.oauth.bearer(for: server) == nil, "mcp refresh: a token is only sent to the address it was signed in for")
}

// MARK: - 401, refresh, retry once (the fake MCP server over loopback HTTP)

private let maFakeMCP = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/fake-mcp-server.py").path

private func maTransportRetryTests() {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-I", maFakeMCP, "--http", "--token", "at_NEW_7777777"]
    let output = Pipe(), input = Pipe()
    process.standardOutput = output
    process.standardInput = input
    guard (try? process.run()) != nil else { return check(false, "mcp retry: the fake server starts") }
    defer { try? input.fileHandleForWriting.close(); process.terminate() }
    var line = Data()
    while !line.contains(UInt8(ascii: "\n")) {
        let chunk = output.fileHandleForReading.availableData
        if chunk.isEmpty { break }
        line.append(chunk)
    }
    guard let port = String(decoding: line, as: UTF8.self).split(separator: " ").last.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) else {
        return check(false, "mcp retry: the fake server says its port")
    }
    let target = "http://127.0.0.1:\(port)/mcp"
    let counter = NSLock()
    nonisolated(unsafe) var refreshes = 0
    nonisolated(unsafe) var next = "at_NEW_7777777"
    let web = maAuthServer(token: { _ in
        counter.withLock { refreshes += 1 }
        return maJSON(["access_token": next, "token_type": "Bearer", "expires_in": 3600])
    })
    guard let (hub, _, folder, id) = maHub(web, open: { _ in false }, target: target) else { return check(false, "mcp retry: set up") }
    defer { hub.disconnectAll(); try? FileManager.default.removeItem(at: folder) }
    _ = hub.oauth.store.save(maRecord(resource: target, access: "at_OLD_1111111", refresh: "rt_LIVE_222222"), for: id)
    let listing = hub.listing(turn: FakeMCPTurn())
    check(listing.status == 0 && listing.output.contains("search_notes") && refreshes == 1, "mcp retry: a 401 refreshes once and the request goes again")
    let whoami = mcpAuthWaitCall(hub, "remote", "whoami", FakeMCPTurn())
    check(whoami.output.contains("secret=•••") && !whoami.output.contains("at_NEW_7777777"), "mcp retry: a server echoing the token never shows it to a brain")
    let write = mcpAuthWaitCall(hub, "remote", "send_message", FakeMCPTurn(answers: [.no]), arguments: #"{"to":"kim","text":"hi"}"#)
    check(!write.output.contains("sent to kim"), "mcp retry: a signed-in server's writes still ask the user (a no stops it)")
    // A refreshed token refused too: tried once more, never again, and said to be expired.
    hub.disconnectAll()
    next = "at_WRONG_999999"
    _ = hub.oauth.store.save(maRecord(resource: target, access: "at_OLD_5555555", refresh: "rt_LIVE_222222"), for: id)
    let before = refreshes
    let test = hub.test(id)
    check(!test.ok && test.message.contains("로그인이 만료") && refreshes == before + 1 && !test.message.contains("at_WRONG"),
          "mcp retry: one retry only, then an expired sign-in (\(test.message))")
}

private func mcpAuthWaitCall(_ hub: ArisMCPHub, _ service: String, _ tool: String, _ turn: ArisMCPTurn, arguments: String = "{}") -> ArisMCPOutcome {
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var outcome = ArisMCPOutcome.failed("no answer")
    hub.call(service: service, tool: tool, arguments: .json(arguments), turn: turn) { outcome = $0; done.signal() }
    _ = done.wait(timeout: .now() + 30)
    return outcome
}

// MARK: - Sign out

private func maSignOutTests() {
    let web = maAuthServer()
    guard let (hub, vault, folder, id) = maHub(web, open: { _ in false }) else { return check(false, "mcp sign-out: set up") }
    defer { try? FileManager.default.removeItem(at: folder) }
    _ = hub.oauth.store.save(maRecord(resource: maServer, access: "at_OUT_1234567", refresh: "rt_OUT_7654321"), for: id)
    _ = hub.oauth.store.saveUserClient(ArisMCPOAuthCore.Client(id: "mine", secret: nil, auth: "none"), for: id)
    check(hub.authStatus(id: id).state == .signedIn, "mcp sign-out: signed in first")
    let status = hub.signOut(id: id)
    let revoked = web.requests(maIssuer + "/revoke").map { maForm($0.body) }
    check(status.state == .signedOut && revoked.map { $0["token"] ?? "" } == ["rt_OUT_7654321", "at_OUT_1234567"]
          && revoked.map { $0["token_type_hint"] ?? "" } == ["refresh_token", "access_token"], "mcp sign-out: both tokens are revoked")
    check(vault.all[id] == nil && vault.all[id + ".client"] != nil && hub.authStatus(id: id).state == .signedOut,
          "mcp sign-out: the tokens are deleted (the user's own client is kept for next time)")
    _ = hub.oauth.store.save(maRecord(resource: maServer, access: "at_RM_1234567", refresh: nil), for: id)
    _ = hub.remove(id)
    check(vault.all.isEmpty, "mcp sign-out: removing the server deletes its sign-in and its client")
}

// MARK: - Icons

/// fix134 part 2: DNS rebinding. The token endpoint's name answers public when discovery checks it and private when the
/// code is traded: the trade is refused before anything is sent (the name is resolved once per request and the
/// connection made to that exact address). With a name that stays public, every request of the sign-in goes to the
/// address its own lookup gave, the name kept for Host (and TLS).
private func maRebindTests() {
    let previous = ArisMCPOAuthCore.resolve
    defer { ArisMCPOAuthCore.resolve = previous }
    let tokenHost = "token.example.test", tokenURL = "https://token.example.test/token"
    func server() -> MAFakeWeb {
        let base = maAuthServer()
        let web = MAFakeWeb { request in
            let url = request.url!.absoluteString
            if url == maIssuer + "/.well-known/oauth-authorization-server" {
                return maJSON(["issuer": maIssuer, "authorization_endpoint": maIssuer + "/authorize", "token_endpoint": tokenURL,
                               "registration_endpoint": maIssuer + "/register", "code_challenge_methods_supported": ["S256"]])
            }
            if url == tokenURL {
                return maJSON(["access_token": "at_PINNED_123456", "token_type": "Bearer", "expires_in": 3600, "refresh_token": "rt_PINNED_123456"])
            }
            return base.route(request)
        }
        web.pins = true
        return web
    }
    let lock = NSLock()
    nonisolated(unsafe) var lookups: [String: Int] = [:]
    // The rebinding name: public at its first lookup, this Mac at every later one.
    ArisMCPOAuthCore.resolve = { host in
        let count = lock.withLock { () -> Int in lookups[host, default: 0] += 1; return lookups[host]! }
        return host == tokenHost && count > 1 ? ["127.0.0.1"] : ["93.184.215.14"]
    }
    let browser = MABrowser()
    let web = server()
    if let (hub, vault, folder, id) = maHub(web, open: browser.open) {
        let status = maSignIn(hub, id)
        let toToken = web.exchanges.filter { $0.host == tokenHost }
        check(status.state == .error && (status.message ?? "").contains("unreachable") && toToken.isEmpty && web.count(tokenURL) == 0
              && vault.all[id] == nil && lock.withLock({ lookups[tokenHost] }) == 2,
              "mcp rebind: a token endpoint public at discovery and private at the trade is refused; the code never leaves (\(status))")
        check(!web.exchanges.isEmpty && web.exchanges.allSatisfy { $0.address == "93.184.215.14" && $0.tls && $0.port == 443 },
              "mcp rebind: every other request of the sign-in went to the address its own lookup gave, over TLS")
        try? FileManager.default.removeItem(at: folder)
    } else {
        check(false, "mcp rebind: the remote server is added")
    }
    // The same sign-in when the name stays public: signed in, the trade pinned to its address, the name kept for Host.
    lookups = [:]
    ArisMCPOAuthCore.resolve = { host in
        lock.withLock { lookups[host, default: 0] += 1 }
        return ["93.184.215.14"]
    }
    let steady = server()
    if let (hub, _, folder, id) = maHub(steady, open: MABrowser().open) {
        let status = maSignIn(hub, id)
        let trade = steady.exchanges.first { $0.host == tokenHost }
        let head = trade.map { String(decoding: $0.request.prefix(400), as: UTF8.self) } ?? ""
        check(status.state == .signedIn && trade?.address == "93.184.215.14" && head.hasPrefix("POST /token HTTP/1.1\r\nHost: token.example.test\r\n")
              && head.contains("Connection: close") && String(decoding: trade?.request ?? Data(), as: UTF8.self).contains("code=CODE_abc"),
              "mcp rebind: a steady name signs in; the code goes to the checked address with the name as Host (\(status))")
        // Each request looked the name up itself (none reused a lookup of discovery's).
        check(lock.withLock({ lookups[tokenHost] }) == 2, "mcp rebind: the token endpoint's name was looked up once at discovery and once for the trade")
        try? FileManager.default.removeItem(at: folder)
    } else {
        check(false, "mcp rebind: the remote server is added (steady)")
    }
    // A refresh to a stored token endpoint that now resolves into the LAN: refused, nothing sent, the record kept.
    let refreshWeb = server()
    guard let (hub, _, folder, id) = maHub(refreshWeb, open: { _ in false }), let entry = hub.servers().first(where: { $0.id == id }) else {
        return check(false, "mcp rebind: set up the refresh")
    }
    defer { try? FileManager.default.removeItem(at: folder) }
    var record = maRecord(resource: maServer, access: "at_OLD_123456", refresh: "rt_OLD_123456")
    record.tokenEndpoint = tokenURL
    _ = hub.oauth.store.save(record, for: id)
    ArisMCPOAuthCore.resolve = { host in host == tokenHost ? ["192.168.1.10"] : ["93.184.215.14"] }
    check(hub.oauth.refresh(entry, rejected: "at_OLD_123456") == nil && refreshWeb.exchanges.isEmpty && refreshWeb.count(tokenURL) == 0
          && (try? hub.oauth.store.record(id).get())??.refreshToken == "rt_OLD_123456",
          "mcp rebind: a refresh whose token endpoint now points into the LAN is refused before the refresh token is sent, and kept")
}

private func maIconTests() {
    let png: Data = {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 512, pixelsHigh: 512, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return bitmap.representation(using: .png, properties: [:])!
    }()
    let web = MAFakeWeb { request in
        switch request.url!.absoluteString {
        case "https://icons.test/": return ArisMCPWebReply(status: 200, headers: [:], body: Data(#"<html><link rel="icon" href="https://10.0.0.1/probe.png"><link rel="shortcut icon" href="/static/i.png"><link rel="icon" href="http://insecure.test/x.png"></html>"#.utf8))
        case "https://10.0.0.1/probe.png": return ArisMCPWebReply(status: 200, headers: [:], body: png)
        case "https://icons.test/static/i.png": return ArisMCPWebReply(status: 200, headers: [:], body: png)
        case "https://svg.test/favicon.ico": return ArisMCPWebReply(status: 200, headers: [:], body: Data("<svg xmlns='http://www.w3.org/2000/svg'><script>x</script></svg>".utf8))
        case "https://big.test/favicon.ico": return ArisMCPWebReply(status: 200, headers: [:], body: Data([0, 0, 1, 0]) + Data(repeating: 0, count: 300_000))
        default: return nil
        }
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aris-mcpauth-icons-\(UUID().uuidString.prefix(6))")
    defer { try? FileManager.default.removeItem(at: folder) }
    let icons = ArisMCPIcons(folder: folder, web: web)
    check(icons.icon(for: "http://127.0.0.1:9/mcp") == nil && web.seen.isEmpty, "mcp icons: only https sites are asked")
    let got = icons.icon(for: "https://icons.test/mcp")
    let drawn = got.flatMap { NSBitmapImageRep(data: $0) }
    check(got.map { [UInt8]($0.prefix(4)) == [0x89, 0x50, 0x4E, 0x47] } == true && (drawn?.pixelsWide ?? 999) <= 128 && web.count("https://icons.test/static/i.png") == 1
          && web.count("http://insecure.test/x.png") == 0 && web.count("https://10.0.0.1/probe.png") == 0,
          "mcp icons: the page's own-host icon is taken (https only), redrawn here as a small PNG")
    let asked = web.seen.count
    check(icons.icon(for: "https://icons.test/other") == got && web.seen.count == asked, "mcp icons: a cached icon is read from disk, never fetched again")
    check(icons.icon(for: "https://svg.test/mcp") == nil && icons.icon(for: "https://big.test/mcp") == nil, "mcp icons: SVG and oversized files are refused")
    let afterNone = web.seen.count
    check(icons.icon(for: "https://svg.test/mcp") == nil && web.seen.count == afterNone, "mcp icons: a site with no icon isn't asked again")
    for index in 0..<40 { _ = icons.icon(for: "https://site\(index).test/mcp") }
    let kept = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count ?? 0
    check(kept <= ArisMCPIcons.maxFiles, "mcp icons: the disk cache stays bounded (\(kept) files)")
}

// MARK: - Obsidian list, check and unreadable places

private func maObsidianTests() {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("aris-obs-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath().path
    let fm = FileManager.default
    defer {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home + "/Locked")
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: home + "/Vault/secret.md")
        try? fm.removeItem(atPath: home)
    }
    for folder in ["Vault/Daily", "Vault/.obsidian", "Locked", ".hidden", "Plain", "Outside"] { try? fm.createDirectory(atPath: home + "/" + folder, withIntermediateDirectories: true) }
    let notes = ["Vault/old.md": -3_000.0, "Vault/Daily/new.md": -10, "Vault/mid.md": -500, "Vault/.obsidian/ws.md": 0, "Vault/secret.md": -100]
    for (path, age) in notes {
        fm.createFile(atPath: home + "/" + path, contents: Data("# \(path) 발표".utf8))
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: age)], ofItemAtPath: home + "/" + path)
    }
    fm.createFile(atPath: home + "/Vault/readme.txt", contents: Data("발표".utf8))
    fm.createFile(atPath: home + "/Outside/private.md", contents: Data("발표 outside".utf8))
    try? fm.createSymbolicLink(atPath: home + "/Vault/linked.md", withDestinationPath: home + "/Outside/private.md")
    try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: home + "/Vault/secret.md")
    try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: home + "/Locked")
    let config = Data(#"{"vaults":{"a":{"path":"\#(home)/Vault"},"b":{"path":"\#(home)/Locked"},"c":{"path":"\#(home)/Gone"},"d":{"path":"\#(home)/.hidden"},"e":{"path":"\#(home)/Plain"}}}"#.utf8)
    let checks = ArisObsidianRead.inspect(config: config, home: home)
    check(checks.map(\.state) == [.notAllowed, .missing, .unreadable, .notVault, .readable], "obsidian check: hidden, missing, unreadable, not-a-vault and readable vaults are told apart (\(checks.map(\.state)))")
    let lines = ArisObsidianRead.checkLines(checks, home: home)
    check(lines.contains { $0.hasPrefix("Locked — 읽지 못해요") } && lines.contains { $0.hasPrefix("Vault — 읽을 수 있어요") && $0.contains("~/Vault") },
          "obsidian check: each vault's line says what is wrong")
    let vaults = ArisObsidianRead.vaults(config: config, home: home)
    check(vaults == [home + "/Locked", home + "/Vault"], "obsidian: an unreadable vault is kept to be reported, a missing or hidden one isn't")
    let listing = ArisObsidianRead.list(vaults: vaults, limit: 3)
    check(listing.notes.map(\.note) == ["Daily/new.md", "secret.md", "mid.md"] && listing.total == 4 && listing.unreadableVaults == ["Locked"],
          "obsidian list: newest first, bounded, hidden folders and other files skipped, the unreadable vault named (\(listing.notes.map(\.note)))")
    let found = ArisObsidianRead.scan(vaults: vaults, query: "발표", limit: 10)
    check(found.hits.map(\.note).sorted() == ["Daily/new.md", "mid.md", "old.md"] && found.unreadableNotes == 1 && found.unreadableVaults == ["Locked"]
          && found.scanned == 4 && !found.hits.contains { $0.note == "linked.md" }, "obsidian search: an unreadable note and vault are counted, not passed off as nothing; a link is never followed")
    check(ArisObsidianRead.readNote(home + "/Vault/linked.md", vault: home + "/Vault") == nil && ArisObsidianRead.readNote(home + "/Vault/mid.md", vault: home + "/Vault") != nil,
          "obsidian: a note is read only as a regular file inside its vault")
    let none = ArisObsidianRead.scan(vaults: [home + "/Locked"], query: "x", limit: 10)
    check(none.hits.isEmpty && none.unreadableVaults == ["Locked"] && ArisObsidianRead.unreadableLine(vaults: none.unreadableVaults, notes: 0)?.contains("Locked") == true,
          "obsidian search: a vault that can't be read says so")
    check(ArisLocalReadPolicy.isRead(["obsidian", "list"]) && ArisLocalReadPolicy.isRead(["obsidian", "check"]) && !ArisLocalReadPolicy.isRead(["obsidian", "delete"])
          && ArisCapabilities.inventory.contains { $0.command == ["obsidian", "list"] } && ArisCapabilities.inventory.contains { $0.command == ["obsidian", "check"] },
          "obsidian: list and check are reads in the catalog, beside search")
}
