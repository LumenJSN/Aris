//
//  ArisHookRelay.swift
//  aris-agent
//
//  Where the coding agents' hooks reach the notch (security review 2026-11-29, finding 4). They used to post Aris's
//  token to 127.0.0.1:23350, and whoever listened there got it, with every tool call's input, and could answer a
//  permission card itself: another account on this Mac, or a sandboxed app, can take that port whenever Aris isn't
//  running. Now they speak only to a Unix socket in Aris's own folder (~/.config/aris/hook.sock), which nobody else
//  can reach or put there: the folder is the account's own and no one else may write in it (the hook script checks
//  that, and the socket's owner and mode, before it connects; this side keeps the folder 0700 and the socket 0600,
//  and takes a connection only from this account). The sandboxed app can't make a socket outside its container, so
//  this helper holds it and passes each connection on to the app's hook server, unchanged, and only when the process
//  listening on 127.0.0.1:23350 is the Aris app, signed by this helper's own signer (ArisOrigin+Signer). Anyone else
//  on that port gets nothing: the hook then has no answer, and Claude Code asks in its own terminal.
//
//  The folder and socket rules are pure (tested); the socket work is plain BSD sockets, a thread per connection.
//

import Darwin
import Foundation

enum ArisHookRelay {
    /// The socket's name in Aris's folder.
    static let socketName = "hook.sock"
    /// The app's hook server (ClaudeHookServer).
    static let appPort: UInt16 = 23350
    /// The most connections passed on at once (each permission card holds one up to 130 s); more are closed at once.
    static let mostOpen = 48
    /// How long one connection may stay, in seconds: past a card's hold (120 s) and the hook's own limit (130 s).
    static let patience = 150

    /// The account's real home (never the environment's HOME).
    static var home: String? {
        getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) }.flatMap { $0.hasPrefix("/") ? $0 : nil }
    }

    static func folder(home: String) -> String { home + "/.config/aris" }
    static func socketPath(home: String) -> String { folder(home: home) + "/" + socketName }

    // MARK: - The rules (pure)

    /// A folder or socket the hook may trust: this account's, and nobody else may write to it.
    static func trusted(owner: uid_t, mode: mode_t, uid: uid_t) -> Bool { owner == uid && mode & 0o022 == 0 }

    /// What is done with whatever is at the socket's path before listening: an old socket of this account's is
    /// replaced; anything else (a file, a link, another account's socket) stays and nothing listens.
    enum Stale: Equatable { case none, replace, refuse }

    static func stale(exists: Bool, isSocket: Bool, owner: uid_t, uid: uid_t) -> Stale {
        guard exists else { return .none }
        return isSocket && owner == uid ? .replace : .refuse
    }

    // MARK: - Listening

    nonisolated(unsafe) private static var open = 0
    private static let lock = NSLock()

    /// Starts the socket and its thread; false (said in the log) when the folder or the path isn't safe to use.
    @discardableResult
    static func start() -> Bool {
        guard let home, let listener = listen(home: home) else { return false }
        let thread = Thread {
            while true {
                let fd = accept(listener, nil, nil)
                if fd < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    say("hook socket stopped taking connections (\(String(cString: strerror(errno))))")
                    return
                }
                _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
                var on: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.stride))
                var peer: uid_t = 0, group: gid_t = 0
                guard getpeereid(fd, &peer, &group) == 0, peer == getuid(), take() else { close(fd); continue }
                let worker = Thread {
                    relay(fd)
                    close(fd)
                    lock.withLock { open -= 1 }
                }
                worker.name = "aris-hook-relay"
                worker.start()
            }
        }
        thread.name = "aris-hook-socket"
        thread.start()
        return true
    }

    private static func take() -> Bool {
        lock.withLock {
            guard open < mostOpen else { return false }
            open += 1
            return true
        }
    }

    /// The listening socket at ~/.config/aris/hook.sock, 0600 in a 0700 folder of this account's; nil when that can't be.
    static func listen(home: String) -> Int32? {
        let dir = folder(home: home), path = socketPath(home: home)
        var folderInfo = stat()
        guard lstat(dir, &folderInfo) == 0, folderInfo.st_mode & S_IFMT == S_IFDIR, folderInfo.st_uid == getuid() else {
            say("no hook socket: \(dir) isn't a folder of this account's")
            return nil
        }
        // The folder is this account's alone (it always should have been: the token is in it).
        if folderInfo.st_mode & 0o077 != 0, chmod(dir, 0o700) != 0 {
            say("no hook socket: \(dir) can't be made 0700")
            return nil
        }
        var pathInfo = stat()
        let exists = lstat(path, &pathInfo) == 0
        switch stale(exists: exists, isSocket: pathInfo.st_mode & S_IFMT == S_IFSOCK, owner: pathInfo.st_uid, uid: getuid()) {
        case .refuse:
            say("no hook socket: something else is at \(path)")
            return nil
        case .replace: unlink(path)
        case .none: break
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { say("no hook socket: its path is too long"); return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in raw.copyBytes(from: bytes + [0]) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // Made 0600 from the start: no moment in which another account could connect.
        let before = umask(0o177)
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.stride)) } }
        umask(before)
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, 64) == 0 else {
            say("no hook socket: can't listen at \(path) (\(String(cString: strerror(errno))))")
            close(fd)
            return nil
        }
        return fd
    }

    // MARK: - Passing a connection on

    /// One hook's connection, passed to the app's hook server when the Aris app is the one listening there.
    private static func relay(_ client: Int32) {
        guard let app = connectToApp() else { return }
        defer { close(app) }
        pump(client, app)
    }

    /// A connection to 127.0.0.1:23350, made only when the process listening there is the Aris app (by its signature,
    /// by this helper's signer); nil otherwise, with nothing sent.
    static func connectToApp() -> Int32? {
        guard appListens() else { return nil }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.stride))
        var address = ArisOrigin.loopback(port: appPort)
        let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.stride)) } }
        guard connected == 0 else { close(fd); return nil }
        return fd
    }

    nonisolated(unsafe) private static var lastApp: pid_t = 0

    /// Whether the Aris app holds the listening socket on 127.0.0.1:23350. (Another account can't share a port this
    /// account's process has bound: the kernel refuses such a bind.)
    static func appListens() -> Bool {
        let known = lock.withLock { lastApp }
        if known > 0, ArisOrigin.holdsSocket(pid: known, localPort: appPort, remotePort: 0) { return isApp(known) }
        guard let holder = ArisOrigin.listener(of: appPort), isApp(holder) else { return false }
        lock.withLock { lastApp = holder }
        return true
    }

    private static func isApp(_ pid: pid_t) -> Bool {
        ArisOrigin.isSignedBySigner(pid, as: [ArisPeer.appBundleId])
            && ArisPeer.countedBundleId(reported: ArisPeer.appBundleId, program: ArisOrigin.program(of: pid)) != nil
    }

    /// Bytes both ways until the app's side ends (the hook's end finishing its request closes only that direction).
    private static func pump(_ client: Int32, _ app: Int32) {
        var fds = [pollfd(fd: client, events: Int16(POLLIN), revents: 0), pollfd(fd: app, events: Int16(POLLIN), revents: 0)]
        var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        var clientOpen = true
        let deadline = Date().addingTimeInterval(TimeInterval(patience))
        while Date() < deadline {
            fds[0].events = clientOpen ? Int16(POLLIN) : 0
            let ready = poll(&fds, nfds_t(fds.count), 1_000)
            if ready < 0 { if errno == EINTR { continue } else { return } }
            if ready == 0 { continue }
            if clientOpen, fds[0].revents & Int16(POLLIN | POLLHUP | POLLERR) != 0 {
                let count = Darwin.read(client, &buffer, buffer.count)
                if count <= 0 {
                    clientOpen = false
                    shutdown(app, SHUT_WR)
                } else if !writeAll(app, buffer, count) { return }
            }
            if fds[1].revents & Int16(POLLIN | POLLHUP | POLLERR) != 0 {
                let count = Darwin.read(app, &buffer, buffer.count)
                if count <= 0 { return }
                if !writeAll(client, buffer, count) { return }
            }
        }
    }

    private static func writeAll(_ fd: Int32, _ buffer: [UInt8], _ count: Int) -> Bool {
        var sent = 0
        while sent < count {
            let wrote = buffer.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + sent, count - sent) }
            if wrote < 0, errno == EINTR { continue }
            guard wrote > 0 else { return false }
            sent += wrote
        }
        return true
    }

    private static func say(_ line: String) {
        try? FileHandle.standardError.write(contentsOf: Data("aris-agent: \(line)\n".utf8))
    }
}
