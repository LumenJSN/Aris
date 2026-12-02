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
//  self-run command just like a certain one. It looks at the disk only to follow a path's links, to tell a folder
//  from a file and to count a file's hard links (tested).
//
//  A quoted word is one word after the shell has read it: whitespace or a shell character in it makes it a line to
//  run only where something runs it (sh -c, eval, xargs, find -exec, env -S, git -c, ssh, another language's -c or -e).
//  Each such line is read again the same way (ArisRiskPolicy+SecretCommands). Program text in another language is a
//  possible secret read (a certain one when it plainly names a secret); only sed's and awk's programs can be clean
//  (ArisRiskPolicy+SecretCode). A program not known to read its words as data keeps the older rule: such a word is a
//  possible secret read, and so is any input fed to a program that may run it.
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
        guard let line = shellLine(command, home: home) else {
            // Not read the way the shell will: a secret when a word plainly shows one, else a possible one.
            return rawWordsReachSecret(command, home: home) ? .secret : .possible
        }
        if namesArisSecret(line.flatMap(\.words).map(\.text).joined(separator: " "), tools: tools) { return .secret }
        return judge(line, home: home, cwds: [standardized(cwd ?? codexFolder(home: home))], depth: 0)
    }

    // MARK: - Judging the words

    /// One word of a command where it was found: the text judged, the paths it can name (nil: a relative word after a
    /// working folder that couldn't be followed), and how it is read.
    struct PlacedWord {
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
        /// A pattern, program text or message: never a file, so never judged by a name (a key file's name included).
        let pattern: Bool
    }

    /// What judging a line gathers: the words placed, the verdict so far, and whether a command of it prints the
    /// environment or reads the keychain (ArisRiskPolicy+SecretDumps).
    struct SecretFindings {
        var verdict = SecretRead.none
        var placed: [PlacedWord] = []
        var dumps = false
        mutating func note(_ read: SecretRead) { verdict = max(verdict, read) }
        /// A dump: a secret read, and marked as one.
        mutating func noteDump(_ read: SecretRead) {
            note(read)
            if read == .secret { dumps = true }
        }
        /// What a line run inside this one found.
        mutating func absorb(_ inner: SecretFindings) {
            note(inner.verdict)
            dumps = dumps || inner.dumps
        }
    }

    /// Characters that make a word a line for some program to run, when a program runs it.
    static let lineScalars = CharacterSet(charactersIn: " \t\n;&|<>$`")

    static func judge(_ line: [ShellCommand], home: String, cwds start: Set<String>?, depth: Int) -> SecretRead {
        findings(line, home: home, cwds: start, depth: depth).verdict
    }

    /// `judge`'s findings: the verdict, and whether a command of the line prints the environment or reads the keychain.
    static func findings(_ line: [ShellCommand], home: String, cwds start: Set<String>?, depth: Int) -> SecretFindings {
        var cwds = start
        var found = SecretFindings()
        for position in line.indices {
            judgeCommand(line[position], line: line, position: position, home: home, cwds: &cwds, depth: depth, found: &found)
        }
        found.note(judgePlaced(found.placed, home: home))
        return found
    }

    /// A shell line some command runs (sh -c, eval, git -c core.pager=…, ssh's remote command), in the same folders:
    /// possible unless it reads fully and is clean.
    static func judgeLine(_ text: String, expands: Bool, home: String, cwds: Set<String>?, depth: Int) -> SecretFindings {
        guard depth < 4, !expands, let inner = shellLine(text, home: home), let cwds else {
            var found = SecretFindings()
            found.note(rawWordsReachSecret(text, home: home) ? .secret : .possible)
            return found
        }
        return findings(inner, home: home, cwds: cwds, depth: depth + 1)
    }

    private static func judgeCommand(_ command: ShellCommand, line: [ShellCommand], position: Int, home: String,
                                     cwds: inout Set<String>?, depth: Int, found: inout SecretFindings) {
        let words = command.words.filter { !$0.redirected }
        // A redirection's file is opened wherever it stands (< .netrc cat): a file, judged by its name too.
        for word in command.words where word.redirected {
            found.placed += place(word, text: word.text, cwds: cwds, home: home, byName: true, recursive: false)
        }
        // A here-document the shell expands can run anything ($(…) in it).
        if command.heredocs.contains(where: \.expands) { found.note(.possible) }
        let plan = secretPlan(words, home: home)
        if let rewritten = plan.rewritten {
            // env -S: the command its split string makes, with the words after it, judged instead.
            guard depth < 4 else { found.note(.possible); return }
            var again = command
            again.words = rewritten + command.words.filter(\.redirected)
            judgeCommand(again, line: line, position: position, home: home, cwds: &cwds, depth: depth + 1, found: &found)
            return
        }
        if plan.unsure { found.note(.possible) }
        let program = plan.program.map { (words[$0].text as NSString).lastPathComponent } ?? ""
        // The environment printed or the keychain read (env with no command, printenv, ps -E, security find-…).
        if plan.printsEnvironment { found.noteDump(.secret) }
        if let index = plan.program { found.noteDump(dumpRead(program, words, at: index, plan: plan)) }
        let start = plan.program ?? words.count
        let arguments = plan.program.map { Array(words[($0 + 1)...]) } ?? []
        let reads = fileReaders.contains(program)
        let recursive = readsRecursively(program: program, arguments: arguments)
        // The folder it runs in: its own (env -C, sudo -D, git -C) or the shell's.
        let here = plan.folder.map { folder(of: words[$0], in: cwds) } ?? cwds
        // The folder itself, for a program that searches it whole without being given one (rg, find).
        if recursive, let folders = here, folders.contains(where: { holdsSecrets($0, home: home) }) { found.note(.possible) }
        func add(_ word: ShellWord, _ text: String, byName: Bool, pattern: Bool = false, in folders: Set<String>?) {
            found.placed += place(word, text: text, cwds: folders, home: home, byName: byName, recursive: recursive, pattern: pattern)
        }
        for (index, word) in words.enumerated() {
            let folders = index > start ? here : cwds
            switch plan.roles[index] {
            case .run?:
                continue
            case .assignment?:
                // NAME=value: a program may run its value (GIT_PAGER, LESSOPEN, BASH_ENV): whitespace or a shell
                // character in it can't be told.
                let value = valueAfterEquals(word.text)
                add(word, value, byName: false, in: cwds)
                if value.unicodeScalars.contains(where: lineScalars.contains) || word.expands { found.note(.possible) }
                continue
            case .text?:
                add(word, word.text, byName: false, pattern: true, in: folders)
                continue
            case .file?:
                add(word, word.text, byName: true, in: folders)
                continue
            case .attachedFile(let text)?:
                add(word, text, byName: true, in: folders)
                if word.expands { found.note(.possible) }
                continue
            case .value?:
                if word.text.hasPrefix("-") { break }
                add(word, word.text, byName: false, in: cwds)
                continue
            case nil:
                break
            }
            if word.text.hasPrefix("-") {
                // An option: what follows its "=", and the option itself only when it holds a path (-I/x).
                if word.text.contains("=") { add(word, valueAfterEquals(word.text), byName: false, in: folders) }
                if word.text.contains("/") && (isSecret(word.text, work: workFolder(home: home)) || inSecretPlace(word.text, home: home)) { found.note(.secret) }
                if word.expands { found.note(.possible) }
                continue
            }
            // Whitespace or a shell character in a word its program may run as a line: it can't be told. A program
            // known to read its words as data only (grep's pattern, git's message, cat's file) keeps them as words.
            if index > start, !plan.dataArguments, word.text.unicodeScalars.contains(where: lineScalars.contains) { found.note(.possible) }
            add(word, word.text, byName: reads && index > start, in: folders)
            if word.text.contains("=") { add(word, valueAfterEquals(word.text), byName: false, in: folders) }
        }
        // Files it changes in place (sed -i) outside Aris's work folder, or where it can't be told.
        for index in plan.workFolderOnly {
            let paths = place(words[index], text: words[index].text, cwds: here, home: home, byName: false, recursive: false).first?.paths
            let work = workFolder(home: home)
            if words[index].expands || !(paths.map { !$0.isEmpty && $0.allSatisfy { isInside(followLinks($0), work) } } ?? false) { found.note(.possible) }
        }
        // Each line it runs, in its folder: possible unless it reads fully and is clean.
        for script in plan.lines {
            found.absorb(judgeLine(script.text, expands: script.expands, home: home, cwds: here, depth: depth))
        }
        for code in plan.codes {
            found.noteDump(codeRead(code.text, expands: code.expands, language: code.language, home: home))
        }
        // What it runs from its input: a here-document's text, or (from a pipe or the terminal) anything. A program fed
        // an input (a pipe, a here-document, a < file) is told only when its input is data to it (stdinData), or it is a
        // shell or a language judged above, or xargs (its items, below). A shell or a language with more than one input
        // redirection (a later < or << takes the place of the first) can't be told which it runs (fix134 review).
        let inputs = command.heredocs.count + command.words.filter { $0.redirected && $0.input }.count
        if plan.input != .data, inputs > 1 { found.note(.possible) }
        switch plan.input {
        case .data:
            let fed = command.piped || !command.heredocs.isEmpty || command.words.contains { $0.redirected && $0.input }
            // git's input is data only to its data subcommands (readGit sets dataArguments for exactly those).
            let dataInput = stdinData.contains(program) && (program != "git" || plan.dataArguments)
            if fed, plan.program != nil, plan.runs.isEmpty, !dataInput { found.note(.possible) }
        case .shell:
            if let document = command.heredocs.last {
                found.absorb(judgeLine(document.text, expands: document.expands, home: home, cwds: here, depth: depth))
            } else {
                found.note(.possible)
            }
        case .code(let language):
            if let document = command.heredocs.last {
                found.noteDump(codeRead(document.text, expands: document.expands, language: language, home: home))
            } else {
                found.note(.possible)
            }
        }
        // Commands run on items: xargs on what its input names, find -exec on what it finds.
        for run in plan.runs {
            judgeRun(run, command: command, line: line, position: position, home: home, cwds: here, depth: depth, found: &found)
        }
        if plan.program != nil { cwds = changedFolder(name: program, arguments: arguments, cwds: cwds, home: home) }
    }

    /// A command xargs or find -exec runs on items: judged with each item standing for what it can be (anything below
    /// the folders the items come from, read whole), and with the items' names when it reads files. Items of unknown
    /// origin (xargs fed by anything but a command that lists files), or spliced into a larger word, can't be told.
    private static func judgeRun(_ run: SecretRun, command: ShellCommand, line: [ShellCommand], position: Int, home: String,
                                 cwds: Set<String>?, depth: Int, found: inout SecretFindings) {
        var items: SecretItems?
        switch run.source {
        case .found(let listed):
            items = listed
        case .input:
            let ownInput = command.words.contains { $0.redirected && $0.input } || !command.heredocs.isEmpty
            items = ownInput ? nil : inputItems(line, before: position, home: home)
        }
        if items == nil { found.note(.possible) }
        let roots = (items?.roots ?? []).flatMap { absolute($0, in: cwds) }
        var inner: [ShellWord] = []
        for word in run.words {
            if let replace = run.replace, word.text.contains(replace) {
                if word.text == replace { inner += roots.isEmpty ? [ShellWord(text: ".")] : roots; continue }
                // An item spliced into a larger word (a script's text included): what it makes can't be told.
                found.note(.possible)
                var spliced = word
                spliced.text = word.text.replacingOccurrences(of: replace, with: ".")
                inner.append(spliced)
                continue
            }
            inner.append(word)
        }
        if run.replace == nil { inner += roots }
        guard depth < 4, !inner.isEmpty else { found.note(.possible); return }
        // find -execdir runs in each found file's folder: relative words there can't be told.
        var runFolders: Set<String>? = run.inFoundFolder ? nil : cwds
        let ran = ShellCommand(words: inner)
        judgeCommand(ran, line: [ran], position: 0, home: home, cwds: &runFolders, depth: depth + 1, found: &found)
        guard let items else { return }
        let innerPlan = secretPlan(inner, home: home)
        let reads = innerPlan.program.map { fileReaders.contains((inner[$0].text as NSString).lastPathComponent) } ?? false
        for root in items.roots {
            found.placed += place(root, text: root.text, cwds: cwds, home: home, byName: false, recursive: true)
        }
        for name in items.names {
            let file = (name.text as NSString).lastPathComponent
            found.placed += place(name, text: file, cwds: cwds, home: home, byName: reads, recursive: false, pattern: !reads)
        }
    }

    /// A word for each folder it can name, made absolute (find -execdir's {} is read away from the shell's folder).
    private static func absolute(_ word: ShellWord, in cwds: Set<String>?) -> [ShellWord] {
        guard !word.text.hasPrefix("/"), let cwds else { return [word] }
        return cwds.sorted().map { folder in
            var made = word
            made.text = standardized(folder + "/" + word.text)
            return made
        }
    }

    /// The folders a command's own folder word (env -C, sudo -D, git -C) names, from the shell's; nil when it can't be told.
    private static func folder(of word: ShellWord, in cwds: Set<String>?) -> Set<String>? {
        if word.expands || word.glob || word.brace { return nil }
        if word.text.hasPrefix("/") { return [standardized(word.text)] }
        return cwds.map { Set($0.map { standardized($0 + "/" + word.text) }) }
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
    static func place(_ word: ShellWord, text: String, cwds: Set<String>?, home: String, byName: Bool, recursive: Bool,
                      pattern: Bool = false) -> [PlacedWord] {
        guard !text.isEmpty else { return [] }
        let bare = !text.contains("/")
        // A path is judged by its name too, wherever it stands; a pattern never is.
        let named = !pattern && (byName || !bare)
        func placed(_ paths: [String]?) -> PlacedWord {
            PlacedWord(word: word, text: text, paths: paths, bare: bare, byName: named, recursive: recursive, pattern: pattern)
        }
        if text.hasPrefix("/") { return [placed([standardized(text)])] }
        // A "~" the shell left alone (quoted) is a folder named "~"; judged as home too, to be safe.
        let tilde = text == "~" || text.hasPrefix("~/") ? [expand(text, home: home)] : []
        guard let cwds else { return [placed(tilde.isEmpty ? nil : tilde)] }
        return [placed(cwds.sorted().map { standardized($0 + "/" + text) } + tilde)]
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
            if word.bare, !word.pattern, bareKeyFile(word.text) { return .secret }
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
    /// - it has one name only: a hard link there (st_nlink > 1) may be ~/.ssh/id_rsa under another name (1.3.4);
    /// - neither name is a secret's (id_rsa, .env…).
    private static func isSkillFile(_ word: PlacedWord, path: String, followed: String, skills: [String]) -> Bool {
        guard !word.word.expands, !word.word.glob, !word.word.brace, !word.text.contains("..") else { return false }
        guard inSkills(path, skills), inSkills(followed, skills), !isFolder(followed), !hasOtherNames(followed) else { return false }
        return ![path, followed].contains { namesSecret(($0 as NSString).lastPathComponent.lowercased()) }
    }

    /// A file there now with more than one name (a hard link: its other name may be anywhere).
    static func hasOtherNames(_ path: String) -> Bool {
        var info = stat()
        return path.hasPrefix("/") && stat(path, &info) == 0 && info.st_nlink > 1
    }

    private static func inSkills(_ path: String, _ skills: [String]) -> Bool { skills.contains { isInside(path, $0) } }

    /// The system's password files (read with sudo: `sudo cat /etc/master.passwd`).
    static let systemSecretFiles = ["/etc/master.passwd", "/private/etc/master.passwd", "/etc/shadow", "/etc/gshadow"]

    /// On a path's components (resolved, standardised): a secret place by its name, or ~/.config/gh, or one of the
    /// system's password files. Aris's own work folder holds none.
    static func inSecretPlace(_ path: String, home: String) -> Bool {
        guard !isInside(path, workFolder(home: home)) else { return false }
        if systemSecretFiles.contains(where: { isInside(path, $0) }) { return true }
        let parts = path.lowercased().split(separator: "/").map(String.init)
        return parts.contains(where: secretComponents.contains) || zip(parts, parts.dropFirst()).contains { $0 == ".config" && $1 == "gh" }
    }

    /// A folder that is, or holds, a secret place (the home folder, ~/.config, ~/Library…), for a glob or a program
    /// that reads it whole: `coversSecrets` without its other half (a folder inside ~/.config, Aris's own among them,
    /// holds no key by being there).
    static func holdsSecrets(_ folder: String, home: String) -> Bool {
        folder == "/" || inSecretPlace(folder, home: home) || homeSecretPlaces.contains { isInside(home + "/" + $0, folder) }
            || systemSecretFiles.contains { isInside($0, folder) }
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

    static func standardized(_ path: String) -> String { (path as NSString).standardizingPath }

    static func isAssignment(_ word: ShellWord) -> Bool {
        word.text.range(of: #"^[A-Za-z_][A-Za-z0-9_]*="#, options: .regularExpression) != nil
    }

    /// What follows a word's first "=", a leading ~/ as the home folder.
    static func valueAfterEquals(_ text: String) -> String {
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
