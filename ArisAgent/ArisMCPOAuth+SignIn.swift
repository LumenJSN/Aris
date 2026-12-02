//
//  ArisMCPOAuth+SignIn.swift
//  aris-agent
//
//  The sign-in itself (discovery, client, browser, loopback, code for tokens), sign-out with revocation, and cancel.
//  Each step stops at the first thing that isn't as the spec says: an address that isn't https, metadata about another
//  issuer, no S256, a state that isn't this attempt's, an `iss` that isn't the issuer's.
//

import Foundation

extension ArisMCPOAuth {
    private struct Discovered {
        let metadata: ArisMCPOAuthCore.ServerMetadata
        let scope: String?
    }

    private typealias Step<T> = Result<T, ArisMCPAuthStatus>

    static func failed(_ message: String) -> ArisMCPAuthStatus { ArisMCPAuthStatus(.error, message) }

    static let needsClientLine = "이 서비스는 자동 등록을 받지 않아요. 서비스에서 만든 클라이언트 ID(와 시크릿)를 넣어 주세요."

    // MARK: - Sign in

    /// Signs in to `server` (the user's own client when given, else the one they saved, else dynamic registration). Calls
    /// `done` once with how it ended; blocks its own queue, never the caller's.
    func signIn(_ server: ArisMCPServer, client given: ArisMCPOAuthCore.Client?, done: @escaping (ArisMCPAuthStatus) -> Void) {
        let attempt = UUID()
        let previous = lock.withLock { () -> ArisMCPOAuthLoopback? in
            let old = active?.loopback
            active = (server.id, attempt, nil, nil)
            return old
        }
        previous?.cancel()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let status = run(server, client: given, attempt: attempt)
            lock.withLock {
                if active?.attempt == attempt { active = nil }
                lastStatus[server.id] = status.state == .signedIn ? nil : status
            }
            done(status)
        }
    }

    /// Stops the sign-in under way for this server (its listener closes at once).
    func cancelSignIn(_ id: String) {
        let loopback = lock.withLock { () -> ArisMCPOAuthLoopback? in
            guard let running = active, running.id == id else { return nil }
            active = nil
            return running.loopback
        }
        loopback?.cancel()
    }

    private func current(_ attempt: UUID) -> Bool { lock.withLock { active?.attempt == attempt } }

    private func run(_ server: ArisMCPServer, client given: ArisMCPOAuthCore.Client?, attempt: UUID) -> ArisMCPAuthStatus {
        guard server.transport == .http, let url = server.url, let resource = ArisMCPOAuthCore.resource(of: url) else {
            return Self.failed("로그인은 URL로 연결하는 서비스만 돼요.")
        }
        let started = now()
        let discovered: Discovered
        switch discover(server: url) {
        case .failure(let status): return status
        case .success(let found): discovered = found
        }
        guard current(attempt) else { return ArisMCPAuthStatus(.signedOut, "로그인을 취소했어요.") }
        if let given, let problem = store.saveUserClient(given, for: server.id) { return Self.failed(problem) }
        let userClient = given ?? store.userClient(server.id)
        guard userClient != nil || discovered.metadata.registrationEndpoint != nil else {
            return ArisMCPAuthStatus(.needsClientID, Self.needsClientLine, redirectURI: ArisMCPOAuthCore.redirectURI(port: ArisMCPOAuthCore.userClientPort))
        }
        guard let pkce = ArisMCPOAuthCore.pkcePair(), let state = ArisMCPOAuthCore.newState() else { return Self.failed("보안 값을 만들지 못했어요.") }
        let loopback = ArisMCPOAuthLoopback(state: state, port: userClient == nil ? nil : ArisMCPOAuthCore.userClientPort, timeout: signInTimeout)
        let port: UInt16
        switch loopback.start() {
        case .failure(let why): return Self.failed(why.text)
        case .success(let bound): port = bound
        }
        defer { loopback.cancel() }
        let kept = lock.withLock { () -> Bool in
            guard active?.attempt == attempt else { return false }
            active = (server.id, attempt, loopback, nil)
            return true
        }
        guard kept else { return ArisMCPAuthStatus(.signedOut, "로그인을 취소했어요.") }
        let redirect = ArisMCPOAuthCore.redirectURI(port: port)
        let client: ArisMCPOAuthCore.Client
        if let userClient {
            client = userClient
        } else {
            switch register(discovered.metadata, redirect: redirect, server: url) {
            case .failure(let status): return status
            case .success(let made): client = made
            }
        }
        guard let page = ArisMCPOAuthCore.authorizationURL(endpoint: discovered.metadata.authorizationEndpoint, clientID: client.id, redirect: redirect,
                                                           challenge: pkce.challenge, state: state, resource: resource, scope: discovered.scope) else {
            return Self.failed("이 서비스의 로그인 주소가 https가 아니라서 멈췄어요.")
        }
        let shown = lock.withLock { () -> Bool in
            guard active?.attempt == attempt else { return false }
            active?.page = page
            return true
        }
        guard shown else { return ArisMCPAuthStatus(.signedOut, "로그인을 취소했어요.") }
        guard now().timeIntervalSince(started) < Self.discoveryBudget else { return Self.failed("서비스가 너무 늦게 답해서 멈췄어요. 다시 해 주세요.") }
        guard openBrowser(page) else { return Self.failed("브라우저를 열지 못했어요.") }
        let code: String
        switch loopback.wait() {
        case .code(let got, let issuer):
            // RFC 9207: when the service names itself, it must be the issuer this sign-in started with.
            if let issuer, !ArisMCPOAuthCore.sameIssuer(issuer, discovered.metadata.issuer) { return Self.failed("다른 곳에서 온 로그인 답이라서 받지 않았어요.") }
            code = got
        case .denied(let word): return Self.failed("로그인이 거절됐어요 (\(word)).")
        case .stateMismatch: return Self.failed("이전 로그인 시도의 페이지였어요. 다시 로그인해 주세요.")
        case .timedOut: return Self.failed("로그인 시간이 지났어요. 다시 해 주세요.")
        case .cancelled: return ArisMCPAuthStatus(.signedOut, "로그인을 취소했어요.")
        case .failed: return Self.failed("로그인을 받지 못했어요. 다시 해 주세요.")
        }
        var fields = [("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirect), ("code_verifier", pkce.verifier),
                      ("resource", resource)]
        switch exchange(&fields, client: client, endpoint: discovered.metadata.tokenEndpoint, server: url) {
        case .failure(.invalidGrant): return Self.failed("로그인 코드가 받아들여지지 않았어요. 다시 해 주세요.")
        case .failure(.refused(let word)): return Self.failed("토큰을 받지 못했어요 (\(word)).")
        case .failure(.unreadable): return Self.failed("서비스의 토큰 답을 읽지 못했어요.")
        case .success(let tokens):
            let record = ArisMCPOAuthRecord(resource: resource, issuer: discovered.metadata.issuer, tokenEndpoint: discovered.metadata.tokenEndpoint,
                                            revocationEndpoint: discovered.metadata.revocationEndpoint, client: client, accessToken: tokens.access,
                                            refreshToken: tokens.refresh, expiresAt: tokens.expiresIn.map { now().addingTimeInterval($0) },
                                            scope: tokens.scope ?? discovered.scope, expired: false, changedAt: now())
            // Saved only while this attempt is still the one under way (a sign-out or a cancel during the trade wins).
            let gate = writeGate(server.id)
            gate.lock()
            defer { gate.unlock() }
            guard current(attempt) else { return ArisMCPAuthStatus(.signedOut, "로그인을 취소했어요.") }
            if let problem = store.save(record, for: server.id) { return Self.failed(problem) }
            return ArisMCPAuthStatus(.signedIn)
        }
    }

    // MARK: - Discovery

    /// Every request of the sign-in goes out pinned: the MCP server's own host may be private, any other must resolve to
    /// public addresses only and is connected to at one of them (ArisMCPLiveFetch, fix134 part 2).
    private func get(_ address: String, accept: String = "application/json", server: String) -> ArisMCPWebReply? {
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        return try? web.fetch(request, maxBytes: Self.maxMetadata, ownHost: ArisMCPOAuthCore.ownHost(server)).get()
    }

    /// The server's 401 challenge, from an unauthenticated initialize (the spec's first step).
    private func challenge(server: String) -> [String: String]? {
        guard let url = URL(string: server) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        let hello: [String: Any] = ["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                    "params": ["protocolVersion": ArisMCPClient.protocolVersion, "capabilities": [String: Any](),
                                               "clientInfo": ["name": "Aris", "version": "1.0"]]]
        request.httpBody = try? JSONSerialization.data(withJSONObject: hello)
        guard let reply = try? web.fetch(request, maxBytes: 64 * 1_024, ownHost: ArisMCPOAuthCore.ownHost(server)).get(), reply.status == 401 else { return nil }
        return ArisMCPOAuthCore.bearerChallenge(reply.headers["www-authenticate"])
    }

    private func discover(server: String) -> Step<Discovered> {
        let challenge = challenge(server: server)
        var candidates = ArisMCPOAuthCore.resourceMetadataCandidates(server: server)
        // The challenge's own address first, when it is https or on the server's own origin.
        if let named = challenge?["resource_metadata"],
           ArisMCPOAuthCore.isReachable(named, server: server) || ArisMCPOAuthCore.origin(named) == ArisMCPOAuthCore.origin(server) {
            candidates.insert(named, at: 0)
        }
        var resource: ArisMCPOAuthCore.ResourceMetadata?
        for candidate in candidates {
            guard let reply = get(candidate, server: server), reply.status == 200, let found = ArisMCPOAuthCore.resourceMetadata(reply.body) else { continue }
            guard ArisMCPOAuthCore.resourceMatches(found.resource, server: server) else {
                return .failure(Self.failed("이 서비스의 로그인 정보가 다른 주소의 것이라서 멈췄어요."))
            }
            resource = found
            break
        }
        let scope = ArisMCPOAuthCore.scope(challenge: challenge?["scope"], listed: resource?.scopes ?? [])
        guard let resource else {
            // The 2025-03-26 fallback: the server's own origin is its authorization server.
            guard let origin = ArisMCPOAuthCore.origin(server), ArisMCPOAuthCore.isSecureEndpoint(origin) else {
                return .failure(Self.failed("이 서비스의 로그인 정보를 찾지 못했어요."))
            }
            switch metadata(issuer: origin, server: server) {
            case .success(let found): return .success(Discovered(metadata: found, scope: scope))
            case .failure(let status) where status.message != Self.noMetadataLine: return .failure(status)
            case .failure:
                guard let fallback = ArisMCPOAuthCore.fallbackMetadata(origin: origin) else { return .failure(Self.failed(Self.noMetadataLine)) }
                return .success(Discovered(metadata: fallback, scope: scope))
            }
        }
        var last = Self.failed(Self.noMetadataLine)
        // At most three, each on the public internet unless it is the server's own host (review M1, M5).
        for issuer in resource.authorizationServers.filter({ ArisMCPOAuthCore.isReachable($0, server: server) }).prefix(3) {
            switch metadata(issuer: issuer, server: server) {
            case .success(let found): return .success(Discovered(metadata: found, scope: scope))
            case .failure(let status): last = status
            }
        }
        return .failure(last)
    }

    static let noMetadataLine = "이 서비스의 로그인 정보를 찾지 못했어요."
    static let privateLine = "이 서비스의 로그인 주소가 이 Mac이나 내부 네트워크를 가리켜서 멈췄어요."
    /// Discovery and registration together (every fetch has its own 30 s limit too): past this the browser is never
    /// opened (review M5).
    static let discoveryBudget: TimeInterval = 90

    private func metadata(issuer: String, server: String) -> Step<ArisMCPOAuthCore.ServerMetadata> {
        for candidate in ArisMCPOAuthCore.serverMetadataCandidates(issuer: issuer) {
            guard let reply = get(candidate, server: server), reply.status == 200 else { continue }
            switch ArisMCPOAuthCore.serverMetadata(reply.body, issuer: issuer) {
            case .success(let found):
                let endpoints = [found.authorizationEndpoint, found.tokenEndpoint, found.registrationEndpoint, found.revocationEndpoint].compactMap { $0 }
                guard endpoints.allSatisfy({ ArisMCPOAuthCore.isReachable($0, server: server) }) else { return .failure(Self.failed(Self.privateLine)) }
                return .success(found)
            case .failure(.unreadable): continue
            case .failure(.wrongIssuer): return .failure(Self.failed("이 서비스의 로그인 정보가 서로 맞지 않아서 멈췄어요."))
            case .failure(.notSecure): return .failure(Self.failed("이 서비스의 로그인 주소가 https가 아니라서 멈췄어요."))
            case .failure(.noS256): return .failure(Self.failed("이 서비스는 안전한 로그인 방식(PKCE S256)을 지원하지 않아요."))
            }
        }
        return .failure(Self.failed(Self.noMetadataLine))
    }

    /// Dynamic client registration (RFC 7591) for this redirect.
    private func register(_ metadata: ArisMCPOAuthCore.ServerMetadata, redirect: String, server: String) -> Step<ArisMCPOAuthCore.Client> {
        let needsClient = ArisMCPAuthStatus(.needsClientID, Self.needsClientLine, redirectURI: ArisMCPOAuthCore.redirectURI(port: ArisMCPOAuthCore.userClientPort))
        guard let endpoint = metadata.registrationEndpoint, ArisMCPOAuthCore.isSecureEndpoint(endpoint), let url = URL(string: endpoint) else {
            return .failure(needsClient)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = ArisMCPOAuthCore.registrationBody(redirect: redirect)
        guard let reply = try? web.fetch(request, maxBytes: Self.maxMetadata, ownHost: ArisMCPOAuthCore.ownHost(server)).get() else {
            return .failure(Self.failed("서비스에 연결하지 못했어요."))
        }
        guard (200..<300).contains(reply.status), let client = ArisMCPOAuthCore.registeredClient(reply.body, supported: metadata.authMethods) else {
            return .failure(needsClient)
        }
        return .success(client)
    }

    // MARK: - Sign out

    /// Revokes what the service gave (best effort, a few seconds at most) and deletes it from the Keychain. Blocks.
    func signOut(_ server: ArisMCPServer) -> ArisMCPAuthStatus {
        cancelSignIn(server.id)
        // The whole sign-out holds the record (a refresh under way finishes first, so what it rotated is revoked too).
        let gate = writeGate(server.id)
        gate.lock()
        defer { gate.unlock() }
        if case .success(let record?) = store.record(server.id), let endpoint = record.revocationEndpoint, ArisMCPOAuthCore.isSecureEndpoint(endpoint) {
            let tokens = [(record.refreshToken, "refresh_token"), (record.accessToken, "access_token")]
            for case let (token?, hint) in tokens {
                var fields = [("token", token), ("token_type_hint", hint)]
                if let request = tokenRequest(&fields, client: record.client, endpoint: endpoint, timeout: Self.revokeTimeout) {
                    _ = web.fetch(request, maxBytes: 16 * 1_024, ownHost: ArisMCPOAuthCore.ownHost(record.resource))
                }
            }
        }
        store.delete(server.id)
        lock.withLock { lastStatus[server.id] = nil }
        return ArisMCPAuthStatus(.signedOut)
    }

    /// The server was removed: revoked and forgotten, its saved client too.
    func forget(_ server: ArisMCPServer) {
        _ = signOut(server)
        store.forget(server.id)
    }
}
