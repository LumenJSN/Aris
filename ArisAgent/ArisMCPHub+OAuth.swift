//
//  ArisMCPHub+OAuth.swift
//  aris-agent
//
//  What the settings page calls for a remote server's sign-in (through POST /mcp, the app only): sign in, sign out,
//  cancel, the status, and the server's icon. Signing in changes only the token the server's requests carry; its tools
//  are listed, judged and asked about exactly as before.
//

import Foundation

extension ArisMCPHub {
    /// The user's own client, as typed in the sheet: nil when they typed none, `.failure` when it can't be used.
    static func userClient(id: String?, secret: String?) -> Result<ArisMCPOAuthCore.Client?, ArisMCPConfigError> {
        let id = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let secret = secret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !id.isEmpty else {
            return secret.isEmpty ? .success(nil) : .failure(.secret("클라이언트 시크릿에는 클라이언트 ID가 함께 있어야 해요."))
        }
        guard ArisMCPOAuthCore.isClientID(id) else { return .failure(.secret("클라이언트 ID에 띄어쓰기나 쓸 수 없는 글자가 있어요.")) }
        guard secret.isEmpty || ArisMCPOAuthCore.isHeaderSafe(secret) else { return .failure(.secret("클라이언트 시크릿에 띄어쓰기나 쓸 수 없는 글자가 있어요.")) }
        return .success(ArisMCPOAuthCore.Client(id: id, secret: secret.isEmpty ? nil : secret, auth: secret.isEmpty ? "none" : "client_secret_basic"))
    }

    private func remoteServer(_ id: String) -> ArisMCPServer? {
        servers().first { $0.id == id && $0.transport == .http && $0.id != ArisMCPServer.composioId }
    }

    /// Signs in to a remote server in the user's browser; `done` once, with how it ended (up to the sign-in's time limit).
    func signIn(id: String, clientID: String?, clientSecret: String?, done: @escaping (ArisMCPAuthStatus) -> Void) {
        guard let server = remoteServer(id) else { return done(ArisMCPAuthStatus(.error, "로그인은 URL로 연결하는 서비스만 돼요.")) }
        let client: ArisMCPOAuthCore.Client?
        switch Self.userClient(id: clientID, secret: clientSecret) {
        case .failure(let error): return done(ArisMCPAuthStatus(.error, error.message))
        case .success(let made): client = made
        }
        oauth.signIn(server, client: client) { [weak self] status in
            // The next use connects afresh, with the token.
            if status.state == .signedIn { self?.disconnect(id) }
            done(status)
        }
    }

    /// Revokes and deletes the server's tokens (its own client, when the user typed one, is kept for next time).
    func signOut(id: String) -> ArisMCPAuthStatus {
        guard let server = remoteServer(id) else { return ArisMCPAuthStatus(.signedOut) }
        let status = oauth.signOut(server)
        disconnect(id)
        return status
    }

    func cancelSignIn(id: String) { oauth.cancelSignIn(id) }

    func authStatus(id: String) -> ArisMCPAuthStatus {
        guard let server = remoteServer(id) else { return ArisMCPAuthStatus(.signedOut) }
        return oauth.status(server)
    }

    /// The server's icon (fetched from its site once, then from the disk), nil when there is none.
    func icon(id: String) -> Data? {
        guard let server = servers().first(where: { $0.id == id }), server.transport == .http, let url = server.url else { return nil }
        return icons.icon(for: url)
    }
}
