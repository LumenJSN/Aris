//
//  ArisAskAdmission.swift
//  aris-agent
//
//  Whether a POST /ask may still start its turn once its images are decoded off the server queue: only while the
//  connection is still ready and the app hasn't closed it meanwhile. A turn that isn't admitted touches nothing (no
//  conversation flags, no fresh start, no brain).
//

import Foundation
import Network

enum ArisAskAdmission {
    /// Whether POST /ask refuses its caller (security review 2026-12-01, finding 3): anyone but the Aris app itself, known
    /// by its signature (ArisPeer, strict), starts no turn. A token holder's text ran on the user's own conversation, was
    /// judged as their words by the read judge, and had the answers streamed back to it.
    static func refusesCaller(_ peerFailure: ArisPeer.Failure?) -> Bool { peerFailure != nil }

    static func proceeds(state: NWConnection.State, cancelled: Bool) -> Bool {
        guard !cancelled, case .ready = state else { return false }
        return true
    }
}

/// A flag set from one queue and read from another (the close handler sets it; handleAsk reads it).
final class ArisCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
