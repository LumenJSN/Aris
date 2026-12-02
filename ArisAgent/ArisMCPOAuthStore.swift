//
//  ArisMCPOAuthStore.swift
//  aris-agent
//
//  What signing in to a remote MCP server leaves behind, kept only in the Keychain (generic passwords, service
//  com.lumenjsn.aris.mcp.oauth, one account per server id; the user's own client id and secret under "<id>.client"), never
//  in a file, a log, the defaults or a turn record. A record is bound to the address it was signed in for: when the
//  server's URL changes, its token is never sent to the new one.
//

import Foundation

/// One server's sign-in: where its tokens come from, the client, and the tokens.
struct ArisMCPOAuthRecord: Codable, Equatable {
    /// The MCP server's address (its resource indicator) the tokens are for.
    var resource: String
    var issuer: String
    var tokenEndpoint: String
    var revocationEndpoint: String?
    var client: ArisMCPOAuthCore.Client
    var accessToken: String?
    var refreshToken: String?
    var expiresAt: Date?
    var scope: String?
    /// The service no longer takes the grant: the user has to sign in again.
    var expired: Bool
    /// When the tokens last changed (a refresh within a few seconds of another is never repeated).
    var changedAt: Date

    /// Every secret in it, to replace in anything shown.
    var secrets: [String] { [accessToken, refreshToken, client.secret].compactMap { $0 } }
}

final class ArisMCPOAuthStore {
    static let service = "com.lumenjsn.aris.mcp.oauth"
    private let vault: ArisMCPSecretStore

    init(vault: ArisMCPSecretStore) {
        self.vault = vault
    }

    private static func clientAccount(_ id: String) -> String { id + ".client" }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    /// The record, nil when none is saved; `.unreadable` when the Keychain couldn't be read (nothing is assumed then).
    func record(_ id: String) -> Result<ArisMCPOAuthRecord?, ArisMCPWhy> {
        switch vault.lookup(id) {
        case .missing: return .success(nil)
        case .unreadable: return .failure(ArisMCPWhy("키체인을 읽지 못했어요."))
        case .found(let text):
            // A record that doesn't read back is as good as none (it can't be used), never a crash.
            return .success(try? Self.decoder.decode(ArisMCPOAuthRecord.self, from: Data(text.utf8)))
        }
    }

    /// Nil when saved, else what to tell the user.
    func save(_ record: ArisMCPOAuthRecord, for id: String) -> String? {
        guard let data = try? Self.encoder.encode(record) else { return "로그인 정보를 저장하지 못했어요." }
        return vault.save(String(decoding: data, as: UTF8.self), for: id)
    }

    @discardableResult
    func delete(_ id: String) -> Bool { vault.delete(id) }

    /// The user's own client for a server (kept across sign-outs, so they types it once).
    func userClient(_ id: String) -> ArisMCPOAuthCore.Client? {
        guard case .found(let text) = vault.lookup(Self.clientAccount(id)) else { return nil }
        return try? Self.decoder.decode(ArisMCPOAuthCore.Client.self, from: Data(text.utf8))
    }

    func saveUserClient(_ client: ArisMCPOAuthCore.Client, for id: String) -> String? {
        guard let data = try? Self.encoder.encode(client) else { return "클라이언트 정보를 저장하지 못했어요." }
        return vault.save(String(decoding: data, as: UTF8.self), for: Self.clientAccount(id))
    }

    /// The server is gone: its sign-in and its client go too.
    func forget(_ id: String) {
        vault.delete(id)
        vault.delete(Self.clientAccount(id))
    }
}
