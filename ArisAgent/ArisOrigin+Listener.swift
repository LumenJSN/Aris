//
//  ArisOrigin+Listener.swift
//  aris-agent and aris-tools
//
//  Who listens on a loopback port before Aris's token is handed to it (security review 2026-11-29, finding 4; the
//  vouch question has asked this since security review 6, L4). Any account on the Mac, or a sandboxed app, may take
//  127.0.0.1:23350 while the Aris app isn't running, or 23351 while the helper isn't: a request with the token goes
//  only to a port whose listener is Aris's own program, signed by this program's signer (ArisOrigin+Signer). Another
//  account can't share a port a process of this account's has bound (the kernel refuses that bind), and another
//  account's process can't be read from here at all, so it is never taken for Aris's.
//
//  Which program each port must be is pure (tested); the listener is read through libproc, as lsof does.
//

import Darwin
import Foundation

extension ArisOrigin {
    /// The app's hook server and the helper's own port.
    static let appHookPort: UInt16 = 23350
    static let helperPort: UInt16 = 23351

    /// The signing identifiers the listener on `port` must have, for a URL on 127.0.0.1; nil for anything else (no
    /// token goes there).
    static func listenerIdentifiers(for url: URL) -> [String]? {
        guard url.scheme == "http", url.host == "127.0.0.1", let port = url.port else { return nil }
        switch UInt16(exactly: port) {
        case appHookPort?: return [ArisXPCTrust.appId]
        case helperPort?: return [agentSigningId]
        default: return nil
        }
    }

    /// Whether Aris's token may go to `url`: the process listening there is the Aris program that port belongs to.
    static func tokenMayGo(to url: URL) -> Bool {
        guard let identifiers = listenerIdentifiers(for: url), let port = url.port.flatMap({ UInt16(exactly: $0) }),
              let holder = listener(of: port) else { return false }
        guard isSignedBySigner(holder, as: identifiers) else { return false }
        // The app's port: the app itself, never one of the programs beside it.
        if identifiers == [ArisXPCTrust.appId] {
            guard let file = program(of: holder) else { return false }
            return !["aris-agent", "aris-tools", "ArisXPCHelper"].contains((file as NSString).lastPathComponent)
        }
        return true
    }

    /// The process holding the listening TCP socket on `port` (this process included), or nil when none of this
    /// account's does.
    static func listener(of port: UInt16) -> pid_t? {
        if holdsSocket(pid: getpid(), localPort: port, remotePort: 0) { return getpid() }
        let count = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard count > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(count) / MemoryLayout<pid_t>.stride + 16)
        let used = pids.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0.baseAddress, Int32($0.count)) }
        let mine = getuid()
        for pid in pids.prefix(Int(used) / MemoryLayout<pid_t>.stride) where pid > 0 && pid != getpid() {
            // Another account's process can't be read; it is skipped before its sockets are asked for.
            guard isSameUser(pid) == true || mine == 0 else { continue }
            if holdsSocket(pid: pid, localPort: port, remotePort: 0) { return pid }
        }
        return nil
    }
}
