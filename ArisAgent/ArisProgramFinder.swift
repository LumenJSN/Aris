//
//  ArisProgramFinder.swift
//  aris-agent
//
//  Where the programs Aris starts live: the brain CLIs (codex, claude, agy), a connected service's own program (npx,
//  uvx, bunx), and what those need to run (node). launchd starts the agent with a bare PATH, so a CLI installed under
//  nvm, fnm, volta, asdf, bun or an npm prefix read as "not installed" although it works in the user's terminal, and a
//  launcher that begins `#!/usr/bin/env node` died at once (audit cli-paths-8, mcp-4).
//
//  The user's own PATH folders are worked out without starting any shell (security review 2026-12-01, finding 2: a
//  login, interactive shell was asked for its PATH, so the user's start-up files ran at every start of the agent as its
//  own child, with Aris's permissions, and anything that could write ~/.zshrc got them). What macOS's path_helper gives
//  every login shell (/etc/paths, then each file in /etc/paths.d in name order), read as files, then the folders the
//  usual installers put programs in under the home folder (nvm's newest node, volta, bun, fnm, asdf, mise, pnpm, an npm
//  prefix, cargo, deno, go) and Homebrew's, each only when it is there. Nothing is run and no start-up file is read.
//  The folders Aris always knew are looked in first and stay first on a child's PATH, so nothing that was found
//  before is found anywhere else now; these folders only add what was missing.
//

import Foundation

/// The folders on the user's own PATH, as a terminal window would have them, read from files alone.
enum ArisLoginPath {
    /// No PATH has more folders than this.
    static let maxFolders = 64

    /// The tests' folders (nothing is read); nil for the user's own.
    nonisolated(unsafe) static var override: [String]?
    /// The user's own: read once and kept; what was found is kept on disk too (aris-tools and the gate treat these
    /// folders as protected places, security review M4).
    static let shared = Lookup(find: { ArisLoginPath.read(home: FileManager.default.homeDirectoryForCurrentUser.path) }) { answer in
        ArisProtectedPlaces.keepLoginFolders(answer, home: FileManager.default.homeDirectoryForCurrentUser.path)
    }

    /// The folders as they are known now (read at the first ask: a few small files and folders, no process).
    static var folders: [String] {
        if let override { return override }
        return shared.folders()
    }

    /// Reads them now: called at the agent's start, so they are there by the first question.
    static func warm() {
        if override == nil { shared.start() }
    }

    /// One user's PATH folders: read once, kept.
    final class Lookup: @unchecked Sendable {
        private let find: () -> [String]
        private let keep: ([String]) -> Void
        private let lock = NSLock()
        private var kept: [String]?

        init(find: @escaping () -> [String], keep: @escaping ([String]) -> Void = { _ in }) {
            self.find = find
            self.keep = keep
        }

        /// What was found (read now, the first time).
        func folders() -> [String] {
            lock.withLock {
                if let kept { return kept }
                let found = find()
                // On disk before anyone is given the folders.
                keep(found)
                kept = found
                return found
            }
        }

        /// Reads them unless they already were.
        func start() { _ = folders() }
    }

    /// The folders, in order: /etc/paths, each file in /etc/paths.d in name order (as path_helper reads them), then
    /// `userFolders` that are there. Absolute paths only, each once, at most `maxFolders`. `etc`: the tests' folder.
    static func read(home: String, etc: String = "/etc", exists: (String) -> Bool = { ArisLoginPath.isFolder($0) }) -> [String] {
        var listed = lines(ofFile: etc + "/paths")
        let more = ((try? FileManager.default.contentsOfDirectory(atPath: etc + "/paths.d")) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        for name in more { listed += lines(ofFile: etc + "/paths.d/" + name) }
        var seen: Set<String> = []
        let found = (listed + userFolders(home: home).filter(exists))
            .filter { $0.hasPrefix("/") && !$0.contains(":") && seen.insert($0).inserted }
        return Array(found.prefix(maxFolders))
    }

    /// Where the usual installers put programs, in the order a terminal set up by them usually has them.
    static func userFolders(home: String) -> [String] {
        [home + "/.local/bin", home + "/bin"] + nvm(home: home) + [
            home + "/.volta/bin", home + "/.bun/bin", home + "/.local/share/fnm/aliases/default/bin",
            home + "/Library/Application Support/fnm/aliases/default/bin", home + "/.asdf/shims", home + "/.local/share/mise/shims",
            home + "/Library/pnpm", home + "/.npm-global/bin", home + "/.yarn/bin", home + "/.cargo/bin", home + "/.deno/bin", home + "/go/bin",
            "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin",
        ]
    }

    /// nvm's node folders, the newest version first (nvm's own default is chosen in a start-up file, never read here).
    static func nvm(home: String) -> [String] {
        let root = home + "/.nvm/versions/node"
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { $0.hasPrefix("v") }
        return versions.sorted { version($0).lexicographicallyPrecedes(version($1)) }.reversed().map { root + "/" + $0 + "/bin" }
    }

    /// "v22.11.0" as numbers, for ordering.
    private static func version(_ name: String) -> [Int] { name.dropFirst().split(separator: ".").map { Int($0) ?? 0 } }

    /// A file's lines, trimmed, without blanks or comments; none when it can't be read.
    private static func lines(ofFile path: String) -> [String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    static func isFolder(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }
}

enum ArisPrograms {
    /// The folders Aris has always looked in, in order.
    static func knownFolders(home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> [String] {
        [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
    }

    /// The program named `name`: the first of `known` (whole paths, `~` for the home folder) that is there, else the
    /// first folder of the user's own PATH that has it.
    static func find(_ name: String, known: [String], login: () -> [String] = { ArisLoginPath.folders }) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let listed = known.map { $0.hasPrefix("~") ? home + $0.dropFirst() : $0 }
        if let path = listed.first(where: isProgram) { return URL(fileURLWithPath: path) }
        guard !name.isEmpty, !name.contains("/") else { return nil }
        // A program on the user's own PATH is taken only from a place nobody else can write (security review M4).
        return login().map { ($0 as NSString).appendingPathComponent(name) }.first { isProgram($0) && isOwnersOnly($0) }.map(URL.init(fileURLWithPath:))
    }

    /// Whether only the user (or root) can change what runs at `path`: the folder it is found in, the file itself once
    /// its links are followed, and that file's own folder are each owned by the user or root and writable by neither
    /// their group nor everyone. A program in a shared or world-writable folder could be swapped by anyone, and it
    /// would run as the agent.
    static func isOwnersOnly(_ path: String) -> Bool {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let checked = [(path as NSString).deletingLastPathComponent, real, (real as NSString).deletingLastPathComponent]
        return checked.allSatisfy { item in
            var info = stat()
            return stat(item, &info) == 0 && (info.st_uid == getuid() || info.st_uid == 0) && info.st_mode & 0o022 == 0
        }
    }

    /// `name` in the folders Aris always looked in, then on the user's own PATH.
    static func find(_ name: String) -> URL? {
        find(name, known: knownFolders().map { $0 + "/" + name })
    }

    /// An executable file (links followed), never a folder.
    static func isProgram(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    /// The PATH a child gets: `first` (Aris's own folders, as before), then what the agent itself was started with,
    /// then the folders of the user's own PATH that aren't in it yet. Nothing found before moves; node under nvm, a
    /// bun or volta folder and an npm prefix are added at the end.
    static func childPath(first: [String], inherited: String?, login: [String] = ArisLoginPath.folders) -> String {
        var seen: Set<String> = []
        return (first + (inherited ?? "").split(separator: ":").map(String.init) + login)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: ":")
    }
}
