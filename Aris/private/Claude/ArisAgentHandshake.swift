//
//  ArisAgentHandshake.swift
//  Aris and aris-agent
//
//  The helper proves itself on 127.0.0.1:23351 before the app sends it anything secret (fix134, part 2; Mythos review
//  #14). The sandboxed app can't see who listens on the helper's port (aris-tools can: ArisOrigin+Listener), and any
//  process, another account's or a sandboxed app's, may take the port while the helper isn't running: the app used to
//  send it the token on every request, and API keys with some. Now every connection the app opens there starts so:
//    1. app → helper: POST /hello {"nonce": A}                               (A: 32 new random bytes, nothing else)
//    2. helper → app: {"proof": HMAC(K, "aris-agent" ‖ A ‖ S), "nonce": S}   (S: the helper's own 32 new bytes)
//    3. the app checks the proof, and only then sends its one request on that same connection, carrying
//       x-aris-proof: HMAC(K, "aris-app" ‖ A ‖ S) in place of the token.
//  K is derived from the token with HKDF, so the token itself never goes on the wire. A listener without the token can't
//  make the helper's proof, and the app sends it nothing more; a proof seen once is no use again, as each side's nonce
//  is new on every connection, and each side's proof is labelled so one can't stand for the other. Pure (tested).
//

import CryptoKit
import Foundation
import Security

enum ArisAgentHandshake {
    static let path = "/hello"
    /// The app's proof on its one request after the hello (instead of the token header).
    static let proofHeader = "x-aris-proof"
    static let nonceBytes = 32

    /// The handshake's key: HKDF-SHA256 of the token, its own salt and label (never the token itself).
    static func key(token: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(token.utf8)), salt: Data("aris-agent-23351".utf8),
                               info: Data("aris agent handshake v1".utf8), outputByteCount: 32)
    }

    /// 32 new random bytes, or nil when the system can't make them (never a weaker fallback).
    static func newNonce() -> Data? {
        var bytes = [UInt8](repeating: 0, count: nonceBytes)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes)
    }

    /// The helper's proof that it holds the token, for the app's nonce `app` and its own `agent`.
    static func agentProof(key: SymmetricKey, app: Data, agent: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("aris-agent".utf8) + app + agent, using: key))
    }

    /// The app's proof, for the same two nonces.
    static func appProof(key: SymmetricKey, app: Data, agent: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("aris-app".utf8) + app + agent, using: key))
    }

    /// Whether `given` is the helper's proof (constant time).
    static func isAgentProof(_ given: Data, key: SymmetricKey, app: Data, agent: Data) -> Bool {
        app.count == nonceBytes && agent.count == nonceBytes
            && HMAC<SHA256>.isValidAuthenticationCode(given, authenticating: Data("aris-agent".utf8) + app + agent, using: key)
    }

    /// Whether `given` is the app's proof (constant time).
    static func isAppProof(_ given: Data, key: SymmetricKey, app: Data, agent: Data) -> Bool {
        app.count == nonceBytes && agent.count == nonceBytes
            && HMAC<SHA256>.isValidAuthenticationCode(given, authenticating: Data("aris-app".utf8) + app + agent, using: key)
    }

    // MARK: - The words on the wire

    static func helloBody(nonce: Data) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["nonce": nonce.base64EncodedString()])) ?? Data()
    }

    /// The app's nonce from a hello's body: exactly 32 bytes, else nil.
    static func helloNonce(_ body: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any], object.count == 1,
              let text = object["nonce"] as? String, let nonce = Data(base64Encoded: text), nonce.count == nonceBytes else { return nil }
        return nonce
    }

    static func answerBody(proof: Data, nonce: Data) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["proof": proof.base64EncodedString(), "nonce": nonce.base64EncodedString()],
                                     options: [.sortedKeys])) ?? Data()
    }

    /// The helper's answer: its proof and its nonce (32 bytes), else nil.
    static func answer(_ body: Data) -> (proof: Data, nonce: Data)? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let proof = (object["proof"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let nonce = (object["nonce"] as? String).flatMap({ Data(base64Encoded: $0) }), nonce.count == nonceBytes else { return nil }
        return (proof, nonce)
    }
}

/// One connection's hello as the helper keeps it: both nonces, until the one request that follows it.
struct ArisAgentHello: Equatable {
    let app: Data
    let agent: Data

    /// The helper's answer to a hello (`body`) and what it keeps for the connection; nil when the body isn't one.
    static func answer(_ body: Data, token: String) -> (reply: Data, hello: ArisAgentHello)? {
        guard let app = ArisAgentHandshake.helloNonce(body), let agent = ArisAgentHandshake.newNonce() else { return nil }
        let proof = ArisAgentHandshake.agentProof(key: ArisAgentHandshake.key(token: token), app: app, agent: agent)
        return (ArisAgentHandshake.answerBody(proof: proof, nonce: agent), ArisAgentHello(app: app, agent: agent))
    }

    /// aris-agent's body limit for a connection (`hello`: the handshake it began with): /ask's 24 MiB only for a head that
    /// carries the token or the app's proof for this hello (HTTPRequestParser.agentLimit).
    static func limit(token: String?, hello: ArisAgentHello?) -> (String, String, [String: String]) -> Int {
        HTTPRequestParser.agentLimit(token: token) { headers in
            guard let token, let hello else { return false }
            return hello.accepts(headers, token: token)
        }
    }

    /// Whether a request's head (header names lowercased) carries the app's proof for this hello.
    func accepts(_ headers: [String: String], token: String) -> Bool {
        guard let text = headers[ArisAgentHandshake.proofHeader], let given = Data(base64Encoded: text) else { return false }
        return ArisAgentHandshake.isAppProof(given, key: ArisAgentHandshake.key(token: token), app: app, agent: agent)
    }
}
