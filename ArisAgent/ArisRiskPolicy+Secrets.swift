//
//  ArisRiskPolicy+Secrets.swift
//  aris-agent
//
//  Whether a shell line reaches a key, token, password or private store at all, by any program (security review
//  2026-11-29, finding 2). The gate's own rating (`shell`) asks before such a read by the commands it knows; Codex,
//  though, runs the commands it calls read-only (cat, sed -n, grep, find…) without asking anyone, so those reads never
//  reached that rating.
//
//  This is defence in depth, after the fact: it sees a command only as Codex starts it, and no reading of a shell line
//  can be complete. The real gate is Codex's approval policy (ArisCodexDriver: "untrusted", every other command asks
//  Aris first). So it fails closed: the line is read the way the shell will (quotes and escapes taken off, $HOME and ~
//  expanded, the working folder followed through cd and pushd), and a line it can't read that way, a variable in a word,
//  or a relative word after a cd it can't follow is a possible secret read (`SecretRead.possible`), which stops a
//  self-run command just like a certain one. It looks at the disk only to follow a path's links and to tell a folder
//  from a file (tested).
//

import Foundation

extension ArisRiskPolicy {
    /// What a command reaches.
    enum SecretRead: Int, Comparable {
        /// Nothing secret.
        case none
        /// It couldn't be told (a line not read the way the shell will, a variable, a working folder not followed).
        case possible
        /// A key, token, password or private store.
        case secret
        static func < (lhs: SecretRead, rhs: SecretRead) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// File names that are keys whatever folder they are read from (a bare word, e.g. after `cd ~/.ssh`).
    static func bareKeyFile(_ word: String) -> Bool {
        let file = word.lowercased()
        if ["id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"].contains(where: file.hasPrefix) { return true }
        if [".netrc", ".git-credentials", ".npmrc", ".pypirc", "credentials", "known_hosts", "authorized_keys"].contains(file) { return true }
        return (file == ".env" || file.hasPrefix(".env.")) && namesSecret(file)
    }

    /// Where Codex and other agents keep skills (instructions, read as a matter of course).
    static func skillFolders(home: String) -> [String] { [home + "/.codex/skills", home + "/.agents/skills", home + "/.claude/skills"] }

    /// The skill folders as written, and where each really is when it is a link that still ends in a skill folder (one
    /// kept in a dotfiles repository). A skill folder that leads anywhere else is no skill folder.
    static func skillPlaces(home: String) -> [String] {
        let folders = skillFolders(home: home)
        let ends = folders.map { String($0.dropFirst(home.count)) }
        let followed = folders.map(followLinks).filter { path in ends.contains(where: path.hasSuffix) }
        return Array(Set(folders + followed)).sorted()
    }

    /// The folder Codex's commands start in: the helper starts Codex in Aris's folder (ArisAgentRunner.directory).
    static func codexFolder(home: String) -> String { home + "/.config/aris/aris" }

    /// Secret places by their names, matched on whole path components once a path is resolved and standardised (as
    /// well as `isSecret`'s own matching).
    static let secretComponents: Set<String> = [".ssh", ".gnupg", "keychains", ".codex", ".claude", ".aws", ".netrc", ".docker", ".kube",
                                                ".npmrc", ".pypirc", ".git-credentials", ".peekaboo", "computer-runtime"]

    /// The home folder's own secret places, for a glob in a folder that holds one.
    private static let homeSecretPlaces = [".ssh", ".gnupg", "Library/Keychains", ".codex", ".claude", ".aws", ".config", ".docker", ".kube",
                                           ".netrc", ".npmrc", ".pypirc", ".git-credentials", ".peekaboo", ".config/aris"]

    /// Whether `command` reads, or could read, a secret (a possible one counts: fail closed).
    static func readsSecret(_ command: String, tools: String = "", home: String, cwd: String? = nil) -> Bool {
        secretRead(command, tools: tools, home: home, cwd: cwd) != .none
    }

    /// What `command`, started in `cwd` (Codex's own folder when nil), reaches.
    static func secretRead(_ command: String, tools: String = "", home: String, cwd: String? = nil) -> SecretRead {
        if namesArisSecret(command, tools: tools) { return .secret }
        guard let commands = shellCommands(command, home: home) else {
            // Not read the way the shell will: a secret when a word plainly shows one, else a possible one.
            return rawWordsReachSecret(command, home: home) ? .secret : .possible
        }
        if namesArisSecret(commands.joined().map(\.text).joined(separator: " "), tools: tools) { return .secret }
        return judge(commands, home: home, cwds: [standardized(cwd ?? codexFolder(home: home))], depth: 0)
    }

    // MARK: - Judging the words

    /// One word of a command where it was found: the text judged, the paths it can name (nil: a relative word after a
    /// working folder that couldn't be followed), and how it is read.
    private struct PlacedWord {
        let word: ShellWord
        let text: String
        let paths: [String]?
        /// No "/" in it: a file name in the working folder, or no file at all ("password" in `grep password`).
        let bare: Bool
        /// Judged by its name as well as its place: a path, a redirection's file, or what a reading program reads as a
        /// file (not a pattern: grep's first word, find's -name value).
        let byName: Bool
        /// Its program reads whole folders (grep -r, rg, find, tar…).
        let recursive: Bool
    }

    /// Programs that only run the command after them: skipped to find the command itself.
    private static let wrappers: Set<String> = ["env", "nohup", "timeout", "nice", "xargs", "exec", "sudo", "time", "command", "builtin"]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]
    /// Programs that read the files they are given (their other words are patterns or scripts: `patternPositions`).
    private static let fileReaders: Set<String> = [
        "cat", "bat", "head", "tail", "less", "more", "nl", "wc", "sed", "awk", "gawk", "grep", "egrep", "fgrep", "rg", "ag", "ack",
        "cut", "sort", "uniq", "od", "xxd", "hexdump", "strings", "file", "stat", "cp", "mv", "base64", "diff", "cmp", "comm", "paste",
        "join", "tac", "rev", "fold", "fmt", "pr", "column", "jq", "yq", "plutil", "openssl", "gpg", "ssh-keygen", "source", ".",
        "python", "python3", "ruby", "perl", "node", "php", "tar", "zip", "unzip", "gzip", "gunzip", "bzip2", "xz", "rsync", "scp",
        "curl", "md5", "shasum", "sha256sum", "md5sum", "cksum", "iconv", "textutil", "open", "tee", "dd", "split", "look",
    ]
    private static let grepLike: Set<String> = ["grep", "egrep", "fgrep", "rg", "ag", "ack"]
    /// Options of grep-like programs, head and tail that take the next word as their value.
    private static let valueOptions: Set<String> = ["-A", "-B", "-C", "-m", "-d", "-D", "-t", "-g", "-T", "-M", "-j", "-n", "-c",
                                                    "--max-count", "--context", "--after-context", "--before-context", "--type",
                                                    "--glob", "--type-not", "--max-columns", "--threads", "--lines", "--bytes"]
    /// find's tests whose value is a pattern, not a file.
    private static let findPatterns: Set<String> = ["-name", "-iname", "-path", "-ipath", "-regex", "-iregex", "-wholename",
                                                    "-iwholename", "-lname", "-ilname"]
    /// Characters that make a word a line for some program to run.
    private static let lineScalars = CharacterSet(charactersIn: " \t\n;&|<>$`")

    private static func judge(_ commands: [[ShellWord]], home: String, cwds start: Set<String>, depth: Int) -> SecretRead {
        var cwds: Set<String>? = start
        var placed: [PlacedWord] = []
        var verdict = SecretRead.none
        for all in commands {
            let words = all.filter { !$0.redirected }
            var index = 0
            while index < words.count, isAssignment(words[index]) { index += 1 }
            // The program, past those that only run the next one (env, nohup, timeout, xargs, sudo…) and their options.
            var nameIndex: Int?
            var probe = index, wrapped = false
            while probe < words.count {
                let word = words[probe]
                if !word.expands, wrappers.contains(word.text) { wrapped = true; probe += 1; continue }
                if wrapped, word.text.hasPrefix("-") || isAssignment(word)
                    || word.text.range(of: #"^[0-9][0-9.]*[smhd]?$"#, options: .regularExpression) != nil { probe += 1; continue }
                nameIndex = probe
                break
            }
            let program = nameIndex.map { (words[$0].text as NSString).lastPathComponent } ?? ""
            if program == "eval" { return .possible }
            // xargs runs a command on whatever its input names, find -exec on every file found: neither can be told.
            if program == "xargs" || words[index..<(nameIndex ?? words.count)].contains(where: { $0.text == "xargs" })
                || words.contains(where: { ["-exec", "-execdir", "-ok", "-okdir"].contains($0.text) }) {
                verdict = max(verdict, .possible)
            }
            // A shell with a -c flag anywhere after it: its script is a line of its own (read below); the shell that is
            // the program with no script and no file runs whatever comes in on its input.
            var scripts: [Int] = []
            for position in words.indices where position >= index && shells.contains((words[position].text as NSString).lastPathComponent) {
                let later = words.indices.filter { $0 > position }
                if let flag = later.first(where: { words[$0].text.range(of: #"^-[a-zA-Z]*c[a-zA-Z]*$"#, options: .regularExpression) != nil }) {
                    if flag + 1 < words.count { scripts.append(flag + 1) } else { verdict = max(verdict, .possible) }
                } else if position == nameIndex, !later.contains(where: { !words[$0].text.hasPrefix("-") }) {
                    verdict = max(verdict, .possible)
                }
            }
            let arguments = nameIndex.map { Array(words[($0 + 1)...]) } ?? []
            let patterns = patternPositions(program: program, words: words, after: nameIndex)
            let reads = fileReaders.contains(program)
            let recursive = readsRecursively(program: program, arguments: arguments)
            // The folder itself, for a program that searches it whole without being given one (rg, find).
            if recursive, let folders = cwds, folders.contains(where: { holdsSecrets($0, home: home) }) { verdict = max(verdict, .possible) }
            func add(_ word: ShellWord, _ text: String, byName: Bool) {
                placed += place(word, text: text, cwds: cwds, home: home, byName: byName, recursive: recursive)
            }
            // A redirection's file is opened wherever it stands (< .netrc cat): a file, judged by its name too.
            for word in all where word.redirected { add(word, word.text, byName: true) }
            for (position, word) in words.enumerated() where !scripts.contains(position) {
                if position < index {
                    add(word, valueAfterEquals(word.text), byName: false)
                    continue
                }
                if word.text.hasPrefix("-") {
                    // An option: what follows its "=", and the option itself only when it holds a path (-I/x).
                    if word.text.contains("=") { add(word, valueAfterEquals(word.text), byName: false) }
                    if word.text.contains("/") && (isSecret(word.text, work: workFolder(home: home)) || inSecretPlace(word.text, home: home)) { return .secret }
                    if word.expands { verdict = max(verdict, .possible) }
                    continue
                }
                // A word holding whitespace or a shell character is a line for some program to run: it can't be told.
                if position != nameIndex, word.text.unicodeScalars.contains(where: lineScalars.contains) { verdict = max(verdict, .possible) }
                add(word, word.text, byName: reads && position > (nameIndex ?? words.count) && !patterns.contains(position))
                if word.text.contains("=") { add(word, valueAfterEquals(word.text), byName: false) }
            }
            // Each shell script, in the same folder: possible unless it reads fully and is clean.
            for script in scripts {
                let line = words[script]
                guard depth < 4, !line.expands, let inner = shellCommands(line.text, home: home), let folders = cwds else {
                    if rawWordsReachSecret(line.text, home: home) { return .secret }
                    verdict = max(verdict, .possible)
                    continue
                }
                let nested = judge(inner, home: home, cwds: folders, depth: depth + 1)
                if nested == .secret { return .secret }
                verdict = max(verdict, nested)
            }
            if nameIndex != nil { cwds = changedFolder(name: program, arguments: arguments, cwds: cwds, home: home) }
        }
        return max(verdict, judgePlaced(placed, home: home))
    }

    /// The positions of a command's words that are patterns or scripts, not files: grep's (rg's…) first word unless -e or
    /// -f gives it, sed's and awk's script unless -e or -f does, the word after -e, find's -name (-path…) values.
    private static func patternPositions(program: String, words: [ShellWord], after nameIndex: Int?) -> Set<Int> {
        guard let nameIndex else { return [] }
        let start = nameIndex + 1
        var patterns: Set<Int> = []
        if program == "find" {
            for position in start..<max(start, words.count - 1) where findPatterns.contains(words[position].text) { patterns.insert(position + 1) }
            return patterns
        }
        let awk = ["awk", "gawk"].contains(program)
        guard grepLike.contains(program) || program == "sed" || awk else { return [] }
        let takesValue: Set<String> = program == "sed" ? ["-i", "-l"] : awk ? ["-F", "-v"] : valueOptions
        let givesScript: Set<String> = awk ? ["-f"] : ["-e", "--regexp", "--expression", "-f", "--file"]
        var given = false, positional: Int?, position = start
        while position < words.count {
            let text = words[position].text
            if givesScript.contains(text) {
                given = true
                if ["-e", "--regexp", "--expression"].contains(text), position + 1 < words.count { patterns.insert(position + 1) }
                position += 2
                continue
            }
            if text.hasPrefix("--regexp=") || text.hasPrefix("--file=") || text.hasPrefix("--expression=") { given = true }
            if text.hasPrefix("-") && text != "-" { position += takesValue.contains(text) ? 2 : 1; continue }
            if positional == nil { positional = position }
            position += 1
        }
        if !given, let positional { patterns.insert(positional) }
        return patterns
    }

    /// Whether a program reads whole folders: grep with -r/-R/--recursive, rg, ag and ack always, cp -r/-R/-a, find, du -a,
    /// tar, zip -r, rsync, ls -R.
    private static func readsRecursively(program: String, arguments: [ShellWord]) -> Bool {
        let flags = arguments.map(\.text).filter { $0.hasPrefix("-") }
        func short(_ letters: String) -> Bool {
            flags.contains { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains(where: { letters.contains($0) }) }
        }
        switch program {
        case "grep", "egrep", "fgrep": return short("rR") || flags.contains { $0 == "--recursive" || $0 == "--dereference-recursive" }
        case "rg", "ag", "ack", "find", "tar", "rsync": return true
        case "cp": return short("rRa") || flags.contains("--recursive")
        case "du": return short("a")
        case "zip": return short("r")
        case "ls": return short("R")
        default: return false
        }
    }

    /// The working folders a command can leave the shell in: cd and pushd add their folder to the ones it may be in (a
    /// cd that fails leaves the old one); nil once it can't be told (cd -, a variable, popd, more than one argument).
    private static func changedFolder(name: String, arguments: [ShellWord], cwds: Set<String>?, home: String) -> Set<String>? {
        guard ["cd", "pushd", "popd", "chdir"].contains(name) else { return cwds }
        guard name != "popd", var folders = cwds else { return nil }
        let targets = arguments.filter { !(["-L", "-P", "-e", "-q", "-s"].contains($0.text)) }
        guard targets.count <= 1 else { return nil }
        guard let target = targets.first else {
            if name == "pushd" { return nil }
            folders.insert(home)
            return folders
        }
        let text = target.text
        if target.expands || target.glob || target.brace || text == "-" || text.hasPrefix("+") || text.hasPrefix("-") { return nil }
        if text.hasPrefix("/") {
            folders.insert(standardized(text))
        } else {
            for folder in folders { folders.insert(standardized(folder + "/" + text)) }
        }
        return folders
    }

    /// The paths a word can name, from each working folder it may be read in.
    private static func place(_ word: ShellWord, text: String, cwds: Set<String>?, home: String, byName: Bool, recursive: Bool) -> [PlacedWord] {
        guard !text.isEmpty else { return [] }
        let bare = !text.contains("/")
        // A path is judged by its name too, wherever it stands.
        let named = byName || !bare
        if text.hasPrefix("/") { return [PlacedWord(word: word, text: text, paths: [standardized(text)], bare: false, byName: true, recursive: recursive)] }
        // A "~" the shell left alone (quoted) is a folder named "~"; judged as home too, to be safe.
        let tilde = text == "~" || text.hasPrefix("~/") ? [expand(text, home: home)] : []
        guard let cwds else { return [PlacedWord(word: word, text: text, paths: tilde.isEmpty ? nil : tilde, bare: bare, byName: named, recursive: recursive)] }
        return [PlacedWord(word: word, text: text, paths: cwds.sorted().map { standardized($0 + "/" + text) } + tilde, bare: bare, byName: named, recursive: recursive)]
    }

    private static func judgePlaced(_ placed: [PlacedWord], home: String) -> SecretRead {
        let work = workFolder(home: home), skills = skillPlaces(home: home)
        // A whole folder in a skill folder read at once (the folder named: grep -r, find, ls, cd; or a glob: cat dir/*)
        // can reach any entry there, a link leading anywhere included, and none is looked into: then no word of the
        // command has the skill folders' exception.
        let folderRead = placed.contains { word in
            (word.paths ?? []).contains { path in
                (inSkills(path, skills) || inSkills(followLinks(path), skills)) && (word.word.glob || isFolder(followLinks(path)))
            }
        }
        var verdict = SecretRead.none
        for word in placed {
            if word.word.expands || word.word.brace { verdict = max(verdict, .possible); continue }
            if word.bare, bareKeyFile(word.text) { return .secret }
            guard let paths = word.paths else { verdict = max(verdict, .possible); continue }
            for path in paths {
                let followed = followLinks(path)
                // The path as written and the path followed, both, always, before the skill folders' exception.
                let secret = [path, followed].contains { isSecret($0, work: work, byName: word.byName) || inSecretPlace($0, home: home) }
                if secret, folderRead || !isSkillFile(word, path: path, followed: followed, skills: skills) { return .secret }
                // A folder that holds a secret place, read whole (grep -r ~, find ~): it can't be told what comes back.
                if word.recursive, [path, followed].contains(where: { holdsSecrets($0, home: home) }) { verdict = max(verdict, .possible) }
                // A glob: the folder it matches in (up to the last "/" before its first wildcard).
                if word.word.glob, let wild = path.firstIndex(where: { "*?[".contains($0) }) {
                    let prefix = path[..<wild]
                    let folder = prefix.lastIndex(of: "/").map { String(prefix[..<$0]) } ?? ""
                    let reaches = word.bare ? holdsSecrets(folder.isEmpty ? "/" : folder, home: home)
                                            : coversSecrets(folder.isEmpty ? "/" : folder, home: home)
                    if reaches { return .secret }
                }
            }
        }
        return verdict
    }

    /// The skill folders' exception: skills hold instructions Codex reads on its own (SKILL.md), never keys, so a skill
    /// file is no secret by its place (~/.claude, ~/.codex). It holds only when all of this does (security review of
    /// sec133, part 1: the exception was taken before the link was followed, so ~/.claude/skills/x/link ->
    /// ~/.ssh/id_ed25519 was read through):
    /// - the word is plain: nothing the shell expands, no "..", no glob;
    /// - the path as written and the path with its links followed are both in a skill folder (a link that leads out of
    ///   the skill folders is untrusted, wherever it leads);
    /// - it is a file, not a folder (a folder's entries are never looked into);
    /// - neither name is a secret's (id_rsa, .env…).
    private static func isSkillFile(_ word: PlacedWord, path: String, followed: String, skills: [String]) -> Bool {
        guard !word.word.expands, !word.word.glob, !word.word.brace, !word.text.contains("..") else { return false }
        guard inSkills(path, skills), inSkills(followed, skills), !isFolder(followed) else { return false }
        return ![path, followed].contains { namesSecret(($0 as NSString).lastPathComponent.lowercased()) }
    }

    private static func inSkills(_ path: String, _ skills: [String]) -> Bool { skills.contains { isInside(path, $0) } }

    /// On a path's components (resolved, standardised): a secret place by its name, or ~/.config/gh. Aris's own work
    /// folder holds none.
    static func inSecretPlace(_ path: String, home: String) -> Bool {
        guard !isInside(path, workFolder(home: home)) else { return false }
        let parts = path.lowercased().split(separator: "/").map(String.init)
        return parts.contains(where: secretComponents.contains) || zip(parts, parts.dropFirst()).contains { $0 == ".config" && $1 == "gh" }
    }

    /// A folder that is, or holds, a secret place (the home folder, ~/.config, ~/Library…), for a glob or a program
    /// that reads it whole: `coversSecrets` without its other half (a folder inside ~/.config, Aris's own among them,
    /// holds no key by being there).
    static func holdsSecrets(_ folder: String, home: String) -> Bool {
        folder == "/" || inSecretPlace(folder, home: home) || homeSecretPlaces.contains { isInside(home + "/" + $0, folder) }
    }

    /// A folder there now (links followed).
    static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }

    /// The path with its links followed, standardised; a relative one as it is.
    static func followLinks(_ path: String) -> String {
        path.hasPrefix("/") ? URL(fileURLWithPath: path).resolvingSymlinksInPath().standardized.path : path
    }

    private static func standardized(_ path: String) -> String { (path as NSString).standardizingPath }

    private static func isAssignment(_ word: ShellWord) -> Bool {
        word.text.range(of: #"^[A-Za-z_][A-Za-z0-9_]*="#, options: .regularExpression) != nil
    }

    /// What follows a word's first "=", a leading ~/ as the home folder.
    private static func valueAfterEquals(_ text: String) -> String {
        guard let equals = text.firstIndex(of: "=") else { return text }
        let value = String(text[text.index(after: equals)...])
        return value.hasPrefix("~/") ? "~" + value.dropFirst() : value
    }

    /// For a line that couldn't be read the way the shell will: whether a word of its raw text (split at the shell's
    /// operators and quotes) plainly shows a secret: a path in a secret place, or a key file's name.
    static func rawWordsReachSecret(_ command: String, home: String) -> Bool {
        let work = workFolder(home: home)
        let raw = command.components(separatedBy: CharacterSet(charactersIn: " \t\n;|&()<>'\"`=,{}$")).filter { !$0.isEmpty }
        for word in raw {
            guard word.contains("/") || word.hasPrefix("~") else {
                if bareKeyFile(word) { return true }
                continue
            }
            let full = expand(word, home: home)
            if [full, followLinks(full)].contains(where: { isSecret($0, work: work) || inSecretPlace($0, home: home) }) { return true }
        }
        return false
    }
}
