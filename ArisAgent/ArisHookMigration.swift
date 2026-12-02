//
//  ArisHookMigration.swift
//  aris-agent
//
//  Hooks installed before the hook socket (ArisHookRelay, finding 4) post Aris's token to 127.0.0.1:23350, where
//  anyone may listen while Aris isn't running. At each start the helper takes them off that path, in Aris's own folder:
//
//   · the header file the old Codex/Gemini hook script read its token from (agent-hook-headers) is removed, so an old
//     copy of that script finds no token and sends nothing (the new one reads the token file itself);
//   · an old copy of a script in the folder (statusline.sh, agent-hook.sh: written there by the install scripts) that
//     still posts to the port is replaced with the app's own copy of today's script (Contents/Resources), which
//     speaks only to the socket. Anyone else's file, and a copy that is already today's, is left alone.
//
//  Claude Code's own http hooks (an older install-claude-hooks.py put the token in ~/.claude/settings.json) are turned
//  into today's command hooks by that script and by the app's Settings › Claude Code 연결 (ClaudeHookSettings).
//  Which file is replaced is pure (tested).
//

import Foundation

enum ArisHookMigration {
    /// The folder's old files: the token header file, and each script copy with the app's script that replaces it.
    static let headerFile = "agent-hook-headers"
    static let scripts = ["statusline.sh": "aris-claude-statusline.sh", "agent-hook.sh": "aris-agent-hook.sh"]
    /// What an old copy has in it: the app's hook port, on loopback.
    static let oldMark = "127.0.0.1:23350"

    /// Whether a script copy in Aris's folder is an old one to replace: it posts to the port and isn't on the socket.
    static func isOld(_ text: String) -> Bool { text.contains(oldMark) && !text.contains("--unix-socket") }

    /// Runs once at the helper's start; the lines it says go to the helper's log.
    static func run(home: String, resources: String?) -> [String] {
        let folder = ArisHookRelay.folder(home: home)
        var said: [String] = []
        let header = folder + "/" + headerFile
        if FileManager.default.fileExists(atPath: header), (try? FileManager.default.removeItem(atPath: header)) != nil {
            said.append("removed \(headerFile): an older agent-hook.sh now sends nothing (install-agent-hooks.py puts today's in place)")
        }
        for (copy, own) in scripts.sorted(by: { $0.key < $1.key }) {
            let path = folder + "/" + copy
            guard let text = try? String(contentsOfFile: path, encoding: .utf8), isOld(text) else { continue }
            guard let resources, let fresh = try? Data(contentsOf: URL(fileURLWithPath: resources + "/" + own)),
                  String(data: fresh, encoding: .utf8).map({ !isOld($0) }) == true else {
                // No copy of today's to put there: the old one is taken out of use rather than left posting the token.
                if (try? FileManager.default.moveItem(atPath: path, toPath: path + ".old-tcp")) != nil {
                    said.append("moved an old \(copy) aside (it posted to the port); its hook does nothing until set up again")
                }
                continue
            }
            if (try? fresh.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil {
                _ = chmod(path, 0o700)
                said.append("replaced an old \(copy) (it posted to the port) with today's, which uses the hook socket")
            }
        }
        return said
    }

    /// Contents/Resources of the app this helper runs from (it is at Contents/MacOS/aris-agent), when there is one.
    static func appResources(program: String = CommandLine.arguments.first ?? "") -> String? {
        let contents = ((program as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let resources = contents + "/Resources"
        return contents.hasSuffix(".app/Contents") && FileManager.default.fileExists(atPath: resources) ? resources : nil
    }
}
