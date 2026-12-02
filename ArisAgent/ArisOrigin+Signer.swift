//
//  ArisOrigin+Signer.swift
//  aris-agent and aris-tools
//
//  "Signed as the Aris app by whoever signed this program", for the checks that must hold now, before the rollout's
//  switch (security review 2026-11-29, finding 3). With a team (the user's own builds) that is ArisOrigin's rule: the app's
//  identifier under this team. A public build has no team (its own self-signed certificate, release/signing-identity.sh),
//  and the identifier alone is something any program can be signed with on this Mac (`codesign -s - -i …`): so the
//  certificate this program was signed with is pinned too, by its hash. An ad-hoc build (no certificate at all, tests
//  only) keeps the identifier alone; it says so in the log.
//
//  The requirement text is pure (tested); reading this program's own certificate asks the Security framework.
//

import CryptoKit
import Foundation
import Security

extension ArisOrigin {
    /// The SHA-1 of the leaf certificate this program is signed with (as the requirement language's H"…" takes it);
    /// nil for an ad-hoc or unsigned build. Read once.
    static let ownLeafCertificate: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any], let chain = dict[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = chain.first else { return nil }
        return certificateHash(SecCertificateCopyData(leaf) as Data)
    }()

    /// A certificate's hash as the requirement language writes it: 40 lowercase hex digits.
    static func certificateHash(_ der: Data) -> String {
        Insecure.SHA1.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// The requirement for "one of `identifiers`, signed by this program's signer": ArisOrigin's rule with the team;
    /// without a team, that rule and the leaf certificate's hash (`leaf`, only a plain 40-digit hash is spliced in);
    /// with neither, the identifiers alone.
    static func signerRequirement(identifiers: [String], team: String?, leaf: String?) -> String {
        let base = requirement(identifiers: identifiers, team: team)
        guard base != "never", base.contains("anchor apple generic") == false,
              let leaf, leaf.count == 40, leaf.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return base }
        return "(\(base)) and certificate leaf = H\"\(leaf)\""
    }

    private static let signerLock = NSLock()
    nonisolated(unsafe) private static var signerVerified: Set<Data> = []

    /// Whether the running process `pid` is signed as one of `identifiers` by this program's own signer (its team, or
    /// without one its very certificate). Verified once per process (its audit token), as `isSigned`.
    static func isSignedBySigner(_ pid: pid_t, as identifiers: [String], team: String? = ownTeam, leaf: String? = ownLeafCertificate) -> Bool {
        guard let token = auditToken(of: pid) else { return false }
        let wanted = signerRequirement(identifiers: identifiers, team: team, leaf: leaf)
        let key = token + Data("|\(wanted)".utf8)
        if keepsVerdict(known: signerLock.withLock({ signerVerified.contains(key) }), kernelValid: kernelValid(token: token)) { return true }
        let holds = validity(token: token, requirement: wanted) == errSecSuccess
        signerLock.withLock { if holds { signerVerified.insert(key) } else { signerVerified.remove(key) } }
        return holds
    }

    /// What checking the running process behind `token` against the requirement text `wanted` gives.
    static func validity(token: Data, requirement wanted: String) -> OSStatus {
        var code: SecCode?
        let found = SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: token] as CFDictionary, [], &code)
        guard found == errSecSuccess, let code else { return found == errSecSuccess ? errSecCSNoSuchCode : found }
        var compiled: SecRequirement?
        guard SecRequirementCreateWithString(wanted as CFString, [], &compiled) == errSecSuccess, let compiled else { return errSecCSReqInvalid }
        return SecCodeCheckValidity(code, .noNetworkAccess, compiled)
    }
}
