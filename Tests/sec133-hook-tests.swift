// sec133, finding 4 (security review 2026-11-29): the hooks posted Aris's token to 127.0.0.1:23350, where anyone may
// listen while Aris isn't running. Now every hook script speaks only to ~/.config/aris/hook.sock (aris-agent's,
// passed on only to the signed Aris app), after checking that the home, ~/.config and ~/.config/aris are this account's
// with no one else allowed to write in them, and that the socket is this account's own; aris-tools and the agent hand
// the token only to a port whose listener is Aris's own program. Everything runs in a throwaway home: the user's
// ~/.config/aris, his hooks and the running Aris are never touched (the relay is never pointed at the real app).
import Foundation

func runSec133HookTests() {
    sec133HookRules()
    sec133HookScripts()
    sec133HookMigration()
    sec133HookSources()
}

private let sec133Root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("..").standardized

private func sec133HookRules() {
    let me = getuid()
    check(ArisHookRelay.trusted(owner: me, mode: 0o700, uid: me) && ArisHookRelay.trusted(owner: me, mode: 0o755, uid: me),
          "sec133 4: a folder of this account's that only it can write to is trusted")
    check(!ArisHookRelay.trusted(owner: me, mode: 0o775, uid: me) && !ArisHookRelay.trusted(owner: me, mode: 0o777, uid: me)
          && !ArisHookRelay.trusted(owner: me &+ 1, mode: 0o700, uid: me),
          "sec133 4: a group- or world-writable folder, or another account's, is not")
    check(ArisHookRelay.stale(exists: false, isSocket: false, owner: 0, uid: me) == .none
          && ArisHookRelay.stale(exists: true, isSocket: true, owner: me, uid: me) == .replace
          && ArisHookRelay.stale(exists: true, isSocket: true, owner: me &+ 1, uid: me) == .refuse
          && ArisHookRelay.stale(exists: true, isSocket: false, owner: me, uid: me) == .refuse,
          "sec133 4: the helper replaces only an old socket of its own account's at the path; anything else stays and it doesn't listen")
    check(ArisOrigin.listenerIdentifiers(for: URL(string: "http://127.0.0.1:23350/aris/events")!) == [ArisXPCTrust.appId]
          && ArisOrigin.listenerIdentifiers(for: URL(string: "http://127.0.0.1:23351/mcp-tool")!) == [ArisOrigin.agentSigningId]
          && ArisOrigin.listenerIdentifiers(for: URL(string: "http://127.0.0.1:8080/x")!) == nil
          && ArisOrigin.listenerIdentifiers(for: URL(string: "http://localhost:23350/hook")!) == nil,
          "sec133 4: the token goes to 23350 only when the app listens there, to 23351 only when aris-agent does, nowhere else")
    check(!ArisOrigin.tokenMayGo(to: URL(string: "http://127.0.0.1:8080/x")!), "sec133 4: a port of no Aris program never gets the token")

    // The helper's own socket, in a throwaway home: 0600 in a folder it makes 0700; a file in its place stops it.
    let home = sec133Home()
    let folder = home + "/.config/aris"
    chmod(folder, 0o755)
    if let fd = ArisHookRelay.listen(home: home) {
        var info = stat()
        stat(ArisHookRelay.socketPath(home: home), &info)
        var dir = stat()
        stat(folder, &dir)
        check(info.st_mode & S_IFMT == S_IFSOCK && info.st_mode & 0o777 == 0o600 && info.st_uid == getuid() && dir.st_mode & 0o777 == 0o700,
              "sec133 4: the helper's socket is 0600 and its own, its folder made 0700")
        Darwin.close(fd)
        check(ArisHookRelay.listen(home: home).map { Darwin.close($0); return true } == true, "sec133 4: an old socket of its own is replaced at the next start")
    } else {
        check(false, "sec133 4: the helper listens on ~/.config/aris/hook.sock")
    }
    unlink(ArisHookRelay.socketPath(home: home))
    FileManager.default.createFile(atPath: ArisHookRelay.socketPath(home: home), contents: Data("x".utf8))
    check(ArisHookRelay.listen(home: home) == nil, "sec133 4: something that isn't its socket at the path: it doesn't listen")
    try? FileManager.default.removeItem(atPath: home)
}

/// A throwaway home: the folders this account's and 0700, a token file 0600.
private func sec133Home() -> String {
    let home = (NSTemporaryDirectory() as NSString).appendingPathComponent("sec133-home-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(atPath: home + "/.config/aris", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    for path in [home, home + "/.config", home + "/.config/aris"] { chmod(path, 0o700) }
    FileManager.default.createFile(atPath: home + "/.config/aris/claude-hook-token", contents: Data((String(repeating: "ab", count: 32) + "\n").utf8),
                                   attributes: [.posixPermissions: 0o600])
    return home
}

/// A stand-in for the helper's socket: takes one request, keeps it, answers `reply`.
private final class Sec133Socket: @unchecked Sendable {
    let path: String
    private let fd: Int32
    private let lock = NSLock()
    private var heard = Data()
    var request: String { lock.withLock { String(decoding: heard, as: UTF8.self) } }

    init?(path: String, reply: String) {
        self.path = path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes + [0]) }
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.stride)) } }
        guard fd >= 0, bound == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, 8) == 0 else { return nil }
        let listener = fd
        Thread {
            while true {
                let client = Darwin.accept(listener, nil, nil)
                guard client >= 0 else { return }
                var buffer = [UInt8](repeating: 0, count: 65_536)
                var got = Data()
                var timeout = timeval(tv_sec: 2, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.stride))
                while true {
                    let count = Darwin.read(client, &buffer, buffer.count)
                    if count <= 0 { break }
                    got.append(contentsOf: buffer.prefix(count))
                    if case .complete = HTTPRequestParser.parse(got) { break }
                }
                self.lock.withLock { self.heard = got }
                let answer = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(reply.utf8.count)\r\nConnection: close\r\n\r\n\(reply)"
                _ = answer.withCString { Darwin.write(client, $0, strlen($0)) }
                Darwin.close(client)
            }
        }.start()
    }

    func stop() { Darwin.close(fd); unlink(path) }
}

/// Runs `script` with `HOME` set, `stdin` on its input and a curl that writes its arguments to a log and then runs the
/// real one (so what it was asked to connect to is known). Returns what it printed and curl's arguments.
private func sec133Run(_ script: String, home: String, arguments: [String], stdin: String, shell: String = "/bin/sh") -> (out: String, curl: [String]) {
    let bin = home + "/bin"
    try? FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
    let log = home + "/curl.log"
    try? FileManager.default.removeItem(atPath: log)
    let shim = "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\" >> \"\(log)\"; done\nexec /usr/bin/curl \"$@\"\n"
    FileManager.default.createFile(atPath: bin + "/curl", contents: Data(shim.utf8), attributes: [.posixPermissions: 0o700])
    let process = Process()
    process.executableURL = URL(fileURLWithPath: shell)
    process.arguments = [script] + arguments
    process.environment = ["HOME": home, "PATH": bin + ":/usr/bin:/bin:/usr/sbin:/sbin", "TERM_PROGRAM": "test"]
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return ("", []) }
    input.fileHandleForWriting.write(Data(stdin.utf8))
    try? input.fileHandleForWriting.close()
    let out = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    // The status line sends in the background: give it a moment to finish.
    Thread.sleep(forTimeInterval: 0.3)
    let curl = ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    return (String(decoding: out, as: UTF8.self), curl)
}

private func sec133HookScripts() {
    let claude = sec133Root.appendingPathComponent("Aris/private/Claude")
    let scripts: [(name: String, path: String, args: [String], shell: String, answers: Bool)] = [
        ("aris-claude-hook.sh", claude.appendingPathComponent("aris-claude-hook.sh").path, ["2"], "/bin/sh", true),
        ("agent-hook.sh", sec133Root.appendingPathComponent("Scripts/agent-hook.sh").path, ["codex"], "/bin/sh", false),
        ("aris-claude-statusline.sh", claude.appendingPathComponent("aris-claude-statusline.sh").path, [], "/bin/bash", false),
        ("claude-statusline.sh", sec133Root.appendingPathComponent("Scripts/claude-statusline.sh").path, [], "/bin/bash", false),
    ]
    check((try? String(contentsOf: claude.appendingPathComponent("aris-agent-hook.sh"), encoding: .utf8))
          == (try? String(contentsOf: sec133Root.appendingPathComponent("Scripts/agent-hook.sh"), encoding: .utf8)),
          "sec133 4: the app's own copy of agent-hook.sh is today's (the helper puts it over an old one)")
    let payload = #"{"hook_event_name":"PermissionRequest","session_id":"s","tool_name":"Bash"}"#
    for script in scripts {
        let text = (try? String(contentsOfFile: script.path, encoding: .utf8)) ?? ""
        // Every curl in it goes to the socket.
        let curls = text.components(separatedBy: "| curl ").dropFirst()
        check(!curls.isEmpty && curls.allSatisfy { $0.hasPrefix("-s") && $0.prefix(80).contains("--unix-socket \"$sock\"") },
              "sec133 4: \(script.name): its every curl goes to the socket")

        // A good home: the request arrives on the socket, with the token, and never on a TCP port.
        let home = sec133Home()
        guard let server = Sec133Socket(path: home + "/.config/aris/hook.sock", reply: #"{"hookSpecificOutput":{"decision":{"behavior":"deny"}}}"#) else {
            check(false, "sec133 4: \(script.name): the stand-in socket starts"); continue
        }
        let good = sec133Run(script.path, home: home, arguments: script.args, stdin: payload, shell: script.shell)
        let request = server.request
        check(good.curl.contains("--unix-socket") && good.curl.contains(home + "/.config/aris/hook.sock"),
              "sec133 4: \(script.name): curl is told to use the socket in Aris's folder")
        check(request.contains("X-Aris-Token: " + String(repeating: "ab", count: 32)) && request.contains("Host: 127.0.0.1:23350")
              && (script.name.contains("statusline") || request.contains(payload)),
              "sec133 4: \(script.name): the request, with the token, reached the socket (and the app's Host, as before)")
        if script.answers { check(good.out.contains(#""behavior":"deny""#), "sec133 4: \(script.name): the notch's answer comes back to Claude Code") }

        // Each unsafe place: nothing sent at all (curl never run).
        let cases: [(String, () -> Void, () -> Void)] = [
            ("a group-writable ~/.config/aris", { chmod(home + "/.config/aris", 0o770) }, { chmod(home + "/.config/aris", 0o700) }),
            ("a world-writable ~/.config/aris", { chmod(home + "/.config/aris", 0o777) }, { chmod(home + "/.config/aris", 0o700) }),
            ("a world-writable ~/.config", { chmod(home + "/.config", 0o757) }, { chmod(home + "/.config", 0o700) }),
            ("a group-writable home", { chmod(home, 0o770) }, { chmod(home, 0o700) }),
            ("a socket others may use", { chmod(home + "/.config/aris/hook.sock", 0o666) }, { chmod(home + "/.config/aris/hook.sock", 0o600) }),
        ]
        for (name, spoil, mend) in cases {
            spoil()
            let run = sec133Run(script.path, home: home, arguments: script.args, stdin: payload, shell: script.shell)
            mend()
            check(run.curl.isEmpty && run.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (script.name.contains("statusline") && run.curl.isEmpty),
                  "sec133 4: \(script.name): \(name): nothing is sent")
        }
        server.stop()
        // No socket (Aris's helper not running): nothing is sent, and no port is tried instead.
        let none = sec133Run(script.path, home: home, arguments: script.args, stdin: payload, shell: script.shell)
        check(none.curl.isEmpty, "sec133 4: \(script.name): no socket: nothing is sent, no port tried")
        // A link where the socket should be: refused.
        symlink("/var/run/mDNSResponder", home + "/.config/aris/hook.sock")
        check(sec133Run(script.path, home: home, arguments: script.args, stdin: payload, shell: script.shell).curl.isEmpty,
              "sec133 4: \(script.name): a link in the socket's place is refused")
        unlink(home + "/.config/aris/hook.sock")
        // A socket owned by another account (root's, hard-linked into the folder where the system allows it): refused.
        if link("/var/run/mDNSResponder", home + "/.config/aris/hook.sock") == 0 {
            check(sec133Run(script.path, home: home, arguments: script.args, stdin: payload, shell: script.shell).curl.isEmpty,
                  "sec133 4: \(script.name): a socket owned by another account is refused")
            unlink(home + "/.config/aris/hook.sock")
        } else {
            // The system won't link another account's socket here: the owner check is read from the script instead.
            check(text.contains(#"[ "${info%% *}" = "$me" ] || return 1"#), "sec133 4: \(script.name): a socket owned by another account is refused (its owner is checked)")
        }
        try? FileManager.default.removeItem(atPath: home)
    }
}

private func sec133HookMigration() {
    let home = sec133Home()
    let folder = home + "/.config/aris"
    let resources = home + "/Resources"
    try? FileManager.default.createDirectory(atPath: resources, withIntermediateDirectories: true)
    let claude = sec133Root.appendingPathComponent("Aris/private/Claude")
    for name in ["aris-claude-statusline.sh", "aris-agent-hook.sh"] {
        try? FileManager.default.copyItem(atPath: claude.appendingPathComponent(name).path, toPath: resources + "/" + name)
    }
    let oldStatus = "#!/bin/bash\ncurl -s http://127.0.0.1:23350/status\n"
    FileManager.default.createFile(atPath: folder + "/statusline.sh", contents: Data(oldStatus.utf8))
    FileManager.default.createFile(atPath: folder + "/agent-hook.sh", contents: Data("curl -H @\"$dir/agent-hook-headers\" http://127.0.0.1:23350/hook\n".utf8))
    FileManager.default.createFile(atPath: folder + "/agent-hook-headers", contents: Data("X-Aris-Token: x\n".utf8))
    FileManager.default.createFile(atPath: folder + "/mine.sh", contents: Data("curl http://127.0.0.1:23350/hook\n".utf8))
    let said = ArisHookMigration.run(home: home, resources: resources)
    let status = (try? String(contentsOfFile: folder + "/statusline.sh", encoding: .utf8)) ?? ""
    let agent = (try? String(contentsOfFile: folder + "/agent-hook.sh", encoding: .utf8)) ?? ""
    check(!FileManager.default.fileExists(atPath: folder + "/agent-hook-headers"), "sec133 4: the old token header file is removed (an old agent-hook.sh then sends nothing)")
    check(status.contains("--unix-socket") && agent.contains("--unix-socket") && !ArisHookMigration.isOld(status) && !ArisHookMigration.isOld(agent),
          "sec133 4: old copies of statusline.sh and agent-hook.sh that posted to the port are replaced with today's")
    check((try? String(contentsOfFile: folder + "/mine.sh", encoding: .utf8)) == "curl http://127.0.0.1:23350/hook\n" && said.count == 3,
          "sec133 4: any other file in the folder is left alone; each change is said in the log")
    check(ArisHookMigration.run(home: home, resources: resources).isEmpty, "sec133 4: a second start changes nothing")
    // Without the app's copies: an old one is moved aside rather than left posting the token.
    FileManager.default.createFile(atPath: folder + "/statusline.sh", contents: Data(oldStatus.utf8))
    _ = ArisHookMigration.run(home: home, resources: nil)
    check(!FileManager.default.fileExists(atPath: folder + "/statusline.sh") && FileManager.default.fileExists(atPath: folder + "/statusline.sh.old-tcp"),
          "sec133 4: with no copy of today's at hand, an old script is moved aside")
    try? FileManager.default.removeItem(atPath: home)
}

private func sec133HookSources() {
    // Each path is spelled out in appendingPathComponent, so the public export's scrub maps it to the public layout.
    func source(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    // Claude Code's http hooks become command hooks (the app at launch, and its Settings; the install script).
    let http: [String: Any] = ["hooks": ["Stop": [["matcher": "", "hooks": [["type": "http", "url": "http://127.0.0.1:23350/hook", "headers": ["X-Aris-Token": "t"]],
                                                                         ["type": "command", "command": "mine"]]]]],
                               "model": "opus"]
    check(ClaudeHookSettings.hasHTTPHooks(http), "sec133 4: an old http hook (the token in settings.json) is found")
    let migrated = ClaudeHookSettings.migratingHTTPHooks(http, script: "/Applications/Aris.app/Contents/Resources/aris-claude-hook.sh")
    let hooks = (((migrated["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]]) ?? []
    check(!ClaudeHookSettings.hasHTTPHooks(migrated) && hooks.count == 2 && hooks[0]["type"] as? String == "command"
          && (hooks[0]["command"] as? String)?.contains("aris-claude-hook.sh") == true && hooks[1]["command"] as? String == "mine"
          && migrated["model"] as? String == "opus" && !String(describing: migrated).contains("X-Aris-Token"),
          "sec133 4: it becomes the command hook in its place; everyone else's hook and setting stay; no token left in the file")
    let connected = ClaudeHookSettings.connecting(http, script: "/A/aris-claude-hook.sh", statusScript: "/A/s.sh", replaceTheirs: false)
    check(!ClaudeHookSettings.hasHTTPHooks(connected), "sec133 4: connecting in Settings turns old http hooks too")
    check(source(sec133Root.appendingPathComponent("Aris/private/App/ArisEntry.swift")).contains("ClaudeConnect.migrateQuietly()"), "sec133 4: the app turns them at each launch (folder granted)")
    let installer = source(sec133Root.appendingPathComponent("Scripts/install-claude-hooks.py"))
    check(installer.contains(#"{"type": "command", "command": command(event), "timeout": timeout(event)}"#) && !installer.contains("\"headers\"")
          && installer.contains("HOOK = TOKEN_FILE.parent / \"aris-claude-hook.sh\""),
          "sec133 4: install-claude-hooks.py installs command hooks (no token in settings.json) and replaces its old http ones")
    let agentInstaller = source(sec133Root.appendingPathComponent("Scripts/install-agent-hooks.py"))
    check(agentInstaller.contains("HEADERS.unlink(missing_ok=True)") && !agentInstaller.contains("HEADERS.write_text"), "sec133 4: install-agent-hooks.py no longer writes the token header file")
    // The agent starts its socket after the token; every token client of aris-tools and the agent checks the listener.
    let main = source(sec133Root.appendingPathComponent("ArisAgent/main.swift"))
    check(main.contains("ArisHookRelay.start()") && main.contains("ArisHookMigration.run(home: home"), "sec133 4: the helper takes the old hooks off the port and opens the socket at its start")
    for file in ["ArisTools/ArisDesktopHold.swift", "ArisTools/ArisAppRoute.swift", "ArisTools/ArisAutomationGate.swift", "ArisTools/ArisRoutineCommand.swift",
                 "ArisTools/ArisEngineKeys.swift", "ArisTools/ArisSkillCommand.swift", "ArisTools/ArisMCPCommand.swift", "ArisTools/ArisAsideCommand.swift",
                 "ArisTools/ArisDesktopCommand.swift", "ArisTools/ArisTaskCommand.swift", "ArisTools/ArisSessionCommand.swift", "ArisTools/ArisJudgeCommand.swift",
                 "ArisTools/ArisMac.swift", "ArisAgent/ArisHandsShim.swift", "ArisAgent/Mind/ArisMindRoute.swift", "ArisAgent/ArisSessionLive.swift"] {
        let text = source(sec133Root.appendingPathComponent("" + file))
        let sends = text.components(separatedBy: "ClaudeHookToken.load()").count - 1
        check(sends >= 1 && text.components(separatedBy: "ArisOrigin.tokenMayGo(to:").count - 1 == sends,
              "sec133 4: \(file) hands the token only to Aris's own listener")
    }
}
