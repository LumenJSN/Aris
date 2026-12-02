//
//  ArisMCPOAuthCore.swift
//  aris-agent
//
//  The pure parts of signing in to a remote MCP server with OAuth (the MCP authorization spec, 2025-06-18): the PKCE
//  pair (S256 only), the state, which addresses may be used (an authorization server only over https; the browser comes
//  back only to http://127.0.0.1:<port>/callback), the server's 401 challenge, the protected-resource and
//  authorization-server metadata, dynamic client registration, the authorization address and the token answers. Nothing
//  here touches the network, the Keychain or a clock of its own, so the tests run all of it; only `isPrivateHost` resolves
//  a name, through `resolve` (ArisMCPHostCheck), which the tests replace.
//

import CryptoKit
import Foundation
import Security

enum ArisMCPOAuthCore {
    /// The port the browser comes back to when the user brings their own client: its redirect has to be registered with the
    /// service beforehand, so it can't change.
    static let userClientPort: UInt16 = 33418
    static let callbackPath = "/callback"
    static let maxToken = 8_192
    static let maxClientID = 256

    static func redirectURI(port: UInt16) -> String { "http://127.0.0.1:\(port)\(callbackPath)" }

    // MARK: - PKCE and state

    /// `count` random bytes, or nil when the system can't make them (never a weaker fallback).
    static func randomBytes(_ count: Int) -> Data? {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// RFC 7636: a 43-character verifier from 32 random bytes and its S256 challenge.
    static func pkcePair() -> (verifier: String, challenge: String)? {
        guard let bytes = randomBytes(32) else { return nil }
        let verifier = base64URL(bytes)
        return (verifier, challenge(for: verifier))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// A state no one can guess (32 random bytes).
    static func newState() -> String? { randomBytes(32).map(base64URL) }

    // MARK: - Addresses

    /// An address an authorization server may use: https, a host, no user or password, no fragment.
    static func isSecureEndpoint(_ text: String?) -> Bool {
        guard let text, text.count <= 2_048, let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil, parts.fragment == nil else { return false }
        return true
    }

    /// A host on this Mac or a private network: `localhost`, `.local`, `.internal`, `.lan`, `.home.arpa`, a name with no
    /// dot, an IP address in a private range or written in a way that isn't canonical, or a name that resolves to any
    /// such address or to none (ArisMCPHostCheck).
    static func isPrivateHost(_ raw: String) -> Bool {
        let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if host.isEmpty || host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".internal")
            || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa") { return true }
        if let literal = isPrivateAddress(host) { return literal }
        if !host.contains(".") { return true }
        guard let addresses = resolve(host), !addresses.isEmpty else { return true }
        return addresses.contains { isPrivateAddress($0) ?? true }
    }

    /// An endpoint Aris may reach for this MCP server: https, and on the public internet unless it is the server's own
    /// host (a server on this Mac or the LAN may keep its sign-in there too; review M1).
    static func isReachable(_ endpoint: String?, server: String) -> Bool {
        guard isSecureEndpoint(endpoint), let host = endpoint.flatMap({ URLComponents(string: $0)?.host?.lowercased() }) else { return false }
        return !isPrivateHost(host) || host == URLComponents(string: server)?.host?.lowercased()
    }

    /// The page the browser is sent to: only an https authorization endpoint (nothing that runs on this Mac).
    static func isSafeSignInPage(_ url: URL) -> Bool { isSecureEndpoint(url.absoluteString) }

    /// "scheme://host[:port]" of an address, lowercased; nil when it has none.
    static func origin(_ text: String) -> String? {
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        let port = parts.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }

    /// The MCP server's address as a resource indicator (RFC 8707): no fragment, no query.
    static func resource(of server: String) -> String? {
        guard var parts = URLComponents(string: server), origin(server) != nil else { return nil }
        parts.fragment = nil
        parts.query = nil
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        return parts.string
    }

    /// Where a server's protected-resource metadata may be (RFC 9728 §3.1): the path-aware well-known address, then the
    /// origin's own.
    static func resourceMetadataCandidates(server: String) -> [String] {
        guard let origin = origin(server), let parts = URLComponents(string: server) else { return [] }
        let path = parts.path == "/" ? "" : parts.path
        let root = origin + "/.well-known/oauth-protected-resource"
        return path.isEmpty ? [root] : [root + path, root]
    }

    /// Where an authorization server's metadata may be (RFC 8414 §3 and OpenID Connect discovery), in the spec's order.
    static func serverMetadataCandidates(issuer: String) -> [String] {
        guard isSecureEndpoint(issuer), let origin = origin(issuer), let parts = URLComponents(string: issuer) else { return [] }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.isEmpty {
            return [origin + "/.well-known/oauth-authorization-server", origin + "/.well-known/openid-configuration"]
        }
        return [origin + "/.well-known/oauth-authorization-server" + path, origin + "/.well-known/openid-configuration" + path,
                origin + path + "/.well-known/openid-configuration"]
    }

    static func sameIssuer(_ a: String, _ b: String) -> Bool {
        func trimmed(_ text: String) -> String { text.hasSuffix("/") ? String(text.dropLast()) : text }
        return trimmed(a) == trimmed(b)
    }

    // MARK: - The 401 challenge

    /// A `WWW-Authenticate: Bearer …` header's parameters (resource_metadata, scope, error), names lowercased. Nil when
    /// it isn't a Bearer challenge.
    static func bearerChallenge(_ header: String?) -> [String: String]? {
        guard let header else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bearer") else { return nil }
        var parameters: [String: String] = [:]
        let pattern = #"([A-Za-z_][A-Za-z0-9_-]*)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^\s,]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return parameters }
        let text = String(trimmed.dropFirst(6))
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let name = Range(match.range(at: 1), in: text) else { continue }
            let quoted = Range(match.range(at: 2), in: text).map { String(text[$0]).replacingOccurrences(of: "\\\"", with: "\"") }
            let bare = Range(match.range(at: 3), in: text).map { String(text[$0]) }
            parameters[text[name].lowercased()] = quoted ?? bare ?? ""
        }
        return parameters
    }

    // MARK: - Metadata

    struct ResourceMetadata: Equatable {
        let resource: String?
        let authorizationServers: [String]
        let scopes: [String]
    }

    /// RFC 9728 metadata: its authorization servers (https only, at most 5) and scopes. Nil when unusable.
    static func resourceMetadata(_ data: Data) -> ResourceMetadata? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let servers = (object["authorization_servers"] as? [Any] ?? []).compactMap { $0 as? String }.filter(isSecureEndpoint)
        guard !servers.isEmpty else { return nil }
        let scopes = (object["scopes_supported"] as? [Any] ?? []).compactMap { $0 as? String }.filter(isScopeToken)
        return ResourceMetadata(resource: object["resource"] as? String, authorizationServers: Array(servers.prefix(5)), scopes: Array(scopes.prefix(20)))
    }

    /// The metadata's `resource` names this server: the same origin, and the server's path within it.
    static func resourceMatches(_ resource: String?, server: String) -> Bool {
        // RFC 9728 makes `resource` required: metadata that names no resource isn't this server's (review M3).
        guard let resource else { return false }
        guard let mine = self.resource(of: server), let theirs = self.resource(of: resource), origin(mine) == origin(theirs) else { return false }
        let path = { (text: String) -> String in URLComponents(string: text)?.path ?? "" }
        let theirPath = path(theirs).hasSuffix("/") ? String(path(theirs).dropLast()) : path(theirs)
        let myPath = path(mine)
        return theirPath.isEmpty || myPath == theirPath || myPath.hasPrefix(theirPath + "/")
    }

    struct ServerMetadata: Equatable {
        let issuer: String
        let authorizationEndpoint: String
        let tokenEndpoint: String
        let registrationEndpoint: String?
        let revocationEndpoint: String?
        let authMethods: [String]
    }

    enum MetadataProblem: Error, Equatable { case unreadable, wrongIssuer, notSecure, noS256 }

    /// RFC 8414 metadata for `issuer`: its issuer must be the one asked about, every endpoint https, and S256 offered
    /// when it lists its PKCE methods (a server that lists only `plain` is refused).
    static func serverMetadata(_ data: Data, issuer: String) -> Result<ServerMetadata, MetadataProblem> {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let said = object["issuer"] as? String,
              let authorization = object["authorization_endpoint"] as? String, let token = object["token_endpoint"] as? String else { return .failure(.unreadable) }
        guard sameIssuer(said, issuer) else { return .failure(.wrongIssuer) }
        let registration = object["registration_endpoint"] as? String
        let revocation = object["revocation_endpoint"] as? String
        guard isSecureEndpoint(authorization), isSecureEndpoint(token), registration == nil || isSecureEndpoint(registration),
              revocation == nil || isSecureEndpoint(revocation) else { return .failure(.notSecure) }
        if let methods = object["code_challenge_methods_supported"] as? [Any], !methods.contains(where: { ($0 as? String) == "S256" }) {
            return .failure(.noS256)
        }
        let auth = (object["token_endpoint_auth_methods_supported"] as? [Any] ?? []).compactMap { $0 as? String }
        return .success(ServerMetadata(issuer: said, authorizationEndpoint: authorization, tokenEndpoint: token,
                                       registrationEndpoint: registration, revocationEndpoint: revocation, authMethods: auth))
    }

    /// The fallback of the 2025-03-26 spec when a server publishes no resource metadata: its own origin is the
    /// authorization server, with the usual paths.
    static func fallbackMetadata(origin: String) -> ServerMetadata? {
        guard isSecureEndpoint(origin) else { return nil }
        return ServerMetadata(issuer: origin, authorizationEndpoint: origin + "/authorize", tokenEndpoint: origin + "/token",
                              registrationEndpoint: origin + "/register", revocationEndpoint: nil, authMethods: [])
    }

    // MARK: - Client

    /// The user's own client: an id (and a secret when the service gave one).
    struct Client: Equatable, Codable {
        let id: String
        let secret: String?
        /// "none", "client_secret_basic" or "client_secret_post".
        let auth: String
    }

    /// A client id as typed or registered: printable ASCII, no spaces, at most 256.
    static func isClientID(_ text: String) -> Bool {
        !text.isEmpty && text.count <= maxClientID && text.range(of: #"^[A-Za-z0-9._~:/@+-]+$"#, options: .regularExpression) != nil
    }

    /// A token or secret that can go in a header or form as it is: printable ASCII, no spaces, at most 8 KB.
    static func isHeaderSafe(_ text: String) -> Bool {
        !text.isEmpty && text.count <= maxToken && text.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7f }
    }

    static func isScopeToken(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 200 && text.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7f && $0 != "\"" && $0 != "\\" }
    }

    /// How a client with a secret proves itself to the token endpoint: Basic unless the server lists only `post`.
    static func clientAuth(secret: String?, supported: [String]) -> String {
        guard secret != nil else { return "none" }
        if !supported.isEmpty, !supported.contains("client_secret_basic"), supported.contains("client_secret_post") { return "client_secret_post" }
        return "client_secret_basic"
    }

    /// The dynamic registration request (RFC 7591): a public client with PKCE.
    static func registrationBody(redirect: String) -> Data {
        let body: [String: Any] = ["client_name": "Aris", "redirect_uris": [redirect], "grant_types": ["authorization_code", "refresh_token"],
                                   "response_types": ["code"], "token_endpoint_auth_method": "none"]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// What registration gave: the client, or nil when it can't be used.
    static func registeredClient(_ data: Data, supported: [String]) -> Client? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = object["client_id"] as? String,
              isClientID(id) else { return nil }
        let secret = (object["client_secret"] as? String).flatMap { isHeaderSafe($0) ? $0 : nil }
        let said = object["token_endpoint_auth_method"] as? String
        let auth = secret == nil ? "none" : (said == "client_secret_post" ? "client_secret_post" : clientAuth(secret: secret, supported: supported))
        return Client(id: id, secret: secret, auth: auth)
    }

    // MARK: - Authorization and tokens

    /// The page the user signs in on: the code flow with PKCE S256, the state and the resource. Nil when not https.
    static func authorizationURL(endpoint: String, clientID: String, redirect: String, challenge: String, state: String,
                                 resource: String, scope: String?) -> URL? {
        guard isSecureEndpoint(endpoint), var parts = URLComponents(string: endpoint) else { return nil }
        let ours = ["response_type", "client_id", "redirect_uri", "code_challenge", "code_challenge_method", "state", "resource", "scope"]
        // The endpoint's own query stays as it was written; only what Aris adds is encoded here, every value fully
        // escaped (a `+` or `&` in a value can't become a space or a new parameter: review L4, L8).
        let kept = (parts.percentEncodedQuery ?? "").split(separator: "&").filter { pair in
            !ours.contains(String(pair.split(separator: "=", maxSplits: 1).first ?? "").removingPercentEncoding ?? "")
        }.map(String.init)
        var fields = [("response_type", "code"), ("client_id", clientID), ("redirect_uri", redirect), ("code_challenge", challenge),
                      ("code_challenge_method", "S256"), ("state", state), ("resource", resource)]
        if let scope, !scope.isEmpty { fields.append(("scope", scope)) }
        let added = String(decoding: form(fields), as: UTF8.self)
        parts.percentEncodedQuery = (kept + [added]).joined(separator: "&")
        guard let url = parts.url, isSafeSignInPage(url) else { return nil }
        return url
    }

    /// application/x-www-form-urlencoded, every value fully escaped.
    static func form(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let text = fields.map { name, value in
            (name.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
        return Data(text.utf8)
    }

    struct Tokens: Equatable {
        let access: String
        let refresh: String?
        let expiresIn: TimeInterval?
        let scope: String?
    }

    enum TokenProblem: Error, Equatable {
        /// The grant (a code or a refresh token) is no longer good: sign in again.
        case invalidGrant
        /// The server said something else went wrong (its error code, checked to be a plain word).
        case refused(String)
        case unreadable
    }

    /// A token endpoint's answer (RFC 6749 §5): a Bearer access token that can go in a header, or why not.
    static func tokens(status: Int, body: Data) -> Result<Tokens, TokenProblem> {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let code = object?["error"] as? String ?? ""
            if code == "invalid_grant" { return .failure(.invalidGrant) }
            let word = code.range(of: #"^[a-z_]{1,40}$"#, options: .regularExpression) != nil ? code : "HTTP \(status)"
            return .failure(.refused(word))
        }
        guard let object, let access = object["access_token"] as? String, isHeaderSafe(access),
              (object["token_type"] as? String)?.lowercased() == "bearer" else { return .failure(.unreadable) }
        let refresh = (object["refresh_token"] as? String).flatMap { isHeaderSafe($0) ? $0 : nil }
        let seconds = (object["expires_in"] as? NSNumber)?.doubleValue ?? (object["expires_in"] as? String).flatMap(Double.init)
        let expires = seconds.flatMap { $0 > 0 && $0 < 10 * 365 * 86_400 ? $0 : nil }
        let scope = (object["scope"] as? String).map { String($0.prefix(1_000)) }
        return .success(Tokens(access: access, refresh: refresh, expiresIn: expires, scope: scope))
    }

    /// The scope asked for: the challenge's, else every scope the resource lists, else none.
    static func scope(challenge: String?, listed: [String]) -> String? {
        if let challenge, !challenge.isEmpty, challenge.split(separator: " ").allSatisfy({ isScopeToken(String($0)) }) { return challenge }
        return listed.isEmpty ? nil : listed.joined(separator: " ")
    }
}
