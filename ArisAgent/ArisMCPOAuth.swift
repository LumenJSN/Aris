//
//  ArisMCPOAuth.swift
//  aris-agent
//
//  Signing in to a remote MCP server (the MCP authorization spec): find its authorization server (the 401 challenge's
//  resource metadata, else the well-known addresses), get a client (dynamic registration, else the one the user brings),
//  send him to the sign-in page in his own browser with PKCE S256 and a state, take the code at a one-shot loopback
//  listener, trade it for tokens, and keep them in the Keychain (ArisMCPOAuthStore). Then refresh when the server says
//  401 (once, one refresh at a time per server, never twice within a few seconds) and revoke on sign-out.
//  It changes only how Aris proves who it is to the server: what the server's tools may do still goes through the gate
//  and the user's cards exactly as before (ArisMCPHub, ArisMCPPolicy).
//

import Foundation

/// What the settings row says about a server's sign-in.
struct ArisMCPAuthStatus: Error, Equatable {
    enum State: String { case signedOut, signingIn, signedIn, expired, needsClientID, error }
    let state: State
    /// In the user's words (Korean), for the row; never a token.
    let message: String?
    /// What to register with the service when it needs the user's own client.
    let redirectURI: String?
    /// While the user signs in: the page their browser was sent to (https; the settings sheet's 링크 복사 and 다시 열기). It
    /// holds the state and the PKCE challenge, never the verifier or a token.
    let page: URL?

    init(_ state: State, _ message: String? = nil, redirectURI: String? = nil, page: URL? = nil) {
        self.state = state
        self.message = message
        self.redirectURI = redirectURI
        self.page = page
    }

    var row: [String: Any] {
        var row: [String: Any] = ["state": state.rawValue]
        if let message { row["message"] = message }
        if let redirectURI { row["redirectURI"] = redirectURI }
        if let page, ArisMCPOAuthCore.isSafeSignInPage(page) { row["page"] = page.absoluteString }
        return row
    }
}

/// Where an HTTP transport gets the bearer token, and a new one when the server refuses it.
protocol ArisMCPBearerSource: AnyObject {
    func current() -> String?
    /// A token to try once more after the server refused `rejected`; nil when there is none (sign in again).
    func refreshed(after rejected: String) -> String?
}

final class ArisMCPOAuth {
    /// How long the user has to sign in, and how long revoking may take on sign-out.
    static let signInTimeout: TimeInterval = 300
    static let revokeTimeout: TimeInterval = 5
    /// A token refreshed this recently is never refreshed again because of the same 401.
    static let refreshReuse: TimeInterval = 30
    /// A token this close to its end is refreshed before it is used.
    static let expirySkew: TimeInterval = 60
    static let maxMetadata = 256 * 1_024

    let store: ArisMCPOAuthStore
    let web: ArisMCPWebFetching
    /// Opens the sign-in page in the user's default browser (the tests catch it). True when it opened.
    var openBrowser: (URL) -> Bool
    var signInTimeout = ArisMCPOAuth.signInTimeout
    var now: () -> Date = Date.init

    let lock = NSLock()
    /// The one sign-in under way (a new one cancels it): its server, its own id and, once open, its listener.
    var active: (id: String, attempt: UUID, loopback: ArisMCPOAuthLoopback?, page: URL?)?
    /// What the last attempt found, for the row (memory only).
    var lastStatus: [String: ArisMCPAuthStatus] = [:]
    /// One writer at a time per server's record: a refresh, a sign-in's save, a sign-out. A late writer can't bring a
    /// signed-out record back or overwrite a newer one (security review H1).
    private var writers: [String: NSLock] = [:]

    func writeGate(_ id: String) -> NSLock {
        lock.withLock {
            if let existing = writers[id] { return existing }
            let made = NSLock()
            writers[id] = made
            return made
        }
    }

    init(vault: ArisMCPSecretStore, web: ArisMCPWebFetching = ArisMCPLiveFetch(), openBrowser: @escaping (URL) -> Bool = ArisMCPOAuth.liveOpen) {
        store = ArisMCPOAuthStore(vault: vault)
        self.web = web
        self.openBrowser = openBrowser
    }

    static func liveOpen(_ url: URL) -> Bool {
        guard ArisMCPOAuthCore.isSafeSignInPage(url) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["--", url.absoluteString]
        return (try? ArisChildren.run(process)) != nil
    }

    // MARK: - Status

    func status(_ server: ArisMCPServer) -> ArisMCPAuthStatus {
        if let running = lock.withLock({ active }), running.id == server.id { return ArisMCPAuthStatus(.signingIn, page: running.page) }
        switch store.record(server.id) {
        case .failure(let why): return ArisMCPAuthStatus(.error, why.text)
        case .success(let record?) where record.resource == ArisMCPOAuthCore.resource(of: server.url ?? ""):
            if record.expired || (record.accessToken == nil) { return ArisMCPAuthStatus(.expired, Self.expiredLine) }
            if let ends = record.expiresAt, ends <= now(), record.refreshToken == nil { return ArisMCPAuthStatus(.expired, Self.expiredLine) }
            return ArisMCPAuthStatus(.signedIn)
        case .success:
            return lock.withLock { lastStatus[server.id] } ?? ArisMCPAuthStatus(.signedOut)
        }
    }

    static let expiredLine = "로그인이 만료됐어요. 다시 로그인해 주세요."

    /// The tokens and client secret saved for these servers, to replace in anything a brain or a log could see.
    func secrets(for ids: [String]) -> [String] {
        ids.flatMap { id -> [String] in
            let record = (try? store.record(id).get()) ?? nil
            return (record?.secrets ?? []) + (store.userClient(id)?.secret.map { [$0] } ?? [])
        }
    }

    // MARK: - Bearer

    /// The token for this server, when its sign-in is for the address it has now.
    func accessToken(_ server: ArisMCPServer) -> String? {
        guard case .success(let record?) = store.record(server.id), !record.expired,
              record.resource == ArisMCPOAuthCore.resource(of: server.url ?? "") else { return nil }
        return record.accessToken
    }

    /// Before connecting: a token at (or near) its end is refreshed first. Blocks.
    func prepare(_ server: ArisMCPServer) {
        guard case .success(let record?) = store.record(server.id), let token = record.accessToken, let ends = record.expiresAt,
              ends.timeIntervalSince(now()) < Self.expirySkew, record.refreshToken != nil else { return }
        _ = refresh(server, rejected: token)
    }

    /// A new access token after `rejected` was refused: the one another caller already got (one refresh at a time; a
    /// token refreshed within `refreshReuse` is never refreshed again), else a refresh now. Nil: sign in again.
    func refresh(_ server: ArisMCPServer, rejected: String) -> String? {
        let gate = writeGate(server.id)
        gate.lock()
        defer { gate.unlock() }
        guard case .success(var record?) = store.record(server.id), !record.expired,
              record.resource == ArisMCPOAuthCore.resource(of: server.url ?? "") else { return nil }
        if let current = record.accessToken, current != rejected { return current }
        // The token refused was made moments ago: refreshing again would only go round.
        if now().timeIntervalSince(record.changedAt) < Self.refreshReuse { return nil }
        guard let refreshToken = record.refreshToken, ArisMCPOAuthCore.isSecureEndpoint(record.tokenEndpoint) else {
            record.expired = true
            record.accessToken = nil
            _ = store.save(record, for: server.id)
            return nil
        }
        var fields = [("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("resource", record.resource)]
        switch exchange(&fields, client: record.client, endpoint: record.tokenEndpoint, server: record.resource) {
        case .success(let tokens):
            record.accessToken = tokens.access
            if let rotated = tokens.refresh { record.refreshToken = rotated }
            record.expiresAt = tokens.expiresIn.map { now().addingTimeInterval($0) }
            if let scope = tokens.scope { record.scope = scope }
            record.changedAt = now()
            // A Keychain that won't take it still leaves this call its token (the next use asks again).
            _ = store.save(record, for: server.id)
            return tokens.access
        case .failure(.invalidGrant):
            record.expired = true
            record.accessToken = nil
            record.refreshToken = nil
            _ = store.save(record, for: server.id)
            return nil
        case .failure:
            // The service couldn't be reached or said something else: nothing is thrown away, the next use tries again.
            return nil
        }
    }

    /// A bearer source for one server's transport.
    func bearer(for server: ArisMCPServer) -> ArisMCPBearerSource? {
        guard accessToken(server) != nil else { return nil }
        return ServerBearer(oauth: self, server: server)
    }

    private final class ServerBearer: ArisMCPBearerSource {
        weak var oauth: ArisMCPOAuth?
        let server: ArisMCPServer
        init(oauth: ArisMCPOAuth, server: ArisMCPServer) {
            self.oauth = oauth
            self.server = server
        }
        func current() -> String? { oauth?.accessToken(server) }
        func refreshed(after rejected: String) -> String? { oauth?.refresh(server, rejected: rejected) }
    }

    // MARK: - Token endpoint

    /// POSTs a grant to the token endpoint with the client's proof; the tokens, or why not. `server`: the MCP server the
    /// grant is for (its own host may be private; any other host is pinned to public addresses: ArisMCPLiveFetch).
    func exchange(_ fields: inout [(String, String)], client: ArisMCPOAuthCore.Client, endpoint: String, server: String,
                  timeout: TimeInterval? = nil) -> Result<ArisMCPOAuthCore.Tokens, ArisMCPOAuthCore.TokenProblem> {
        guard let request = tokenRequest(&fields, client: client, endpoint: endpoint, timeout: timeout) else { return .failure(.unreadable) }
        switch web.fetch(request, maxBytes: Self.maxMetadata, ownHost: ArisMCPOAuthCore.ownHost(server)) {
        case .failure: return .failure(.refused("unreachable"))
        case .success(let reply): return ArisMCPOAuthCore.tokens(status: reply.status, body: reply.body)
        }
    }

    /// A form POST to an https endpoint of the authorization server, the client proving itself as it registered.
    func tokenRequest(_ fields: inout [(String, String)], client: ArisMCPOAuthCore.Client, endpoint: String, timeout: TimeInterval?) -> URLRequest? {
        guard ArisMCPOAuthCore.isSecureEndpoint(endpoint), let url = URL(string: endpoint) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        switch (client.auth, client.secret) {
        case ("client_secret_basic", let secret?):
            // RFC 6749 §2.3.1: each form-encoded before they are joined.
            var unreserved = CharacterSet.alphanumerics
            unreserved.insert(charactersIn: "-._~")
            let escape = { (text: String) in text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text }
            let pair = Data((escape(client.id) + ":" + escape(secret)).utf8).base64EncodedString()
            request.setValue("Basic " + pair, forHTTPHeaderField: "Authorization")
        case ("client_secret_post", let secret?):
            fields += [("client_id", client.id), ("client_secret", secret)]
        default:
            fields.append(("client_id", client.id))
        }
        request.httpBody = ArisMCPOAuthCore.form(fields)
        return request
    }
}
