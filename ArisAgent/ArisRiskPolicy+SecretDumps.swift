//
//  ArisRiskPolicy+SecretDumps.swift
//  aris-agent
//
//  Commands that print the environment (where keys and tokens often sit: OPENAI_API_KEY, AWS_SECRET_ACCESS_KEY…) or read
//  the keychain, for the secret check (ArisRiskPolicy+Secrets) and the gate (fix134, part 2). Each is a secret read: Codex
//  running one on its own stops the turn, and one a brain asks about goes to the user's card every time, never on a
//  remembered yes (`asksEveryTime`). What counts:
//    · printenv; env with no command; export and readonly with -p or nothing; declare, typeset and local printing
//      (-p, nothing, or a name without a value: zsh prints a set one); set with no words.
//    · jq's (gojq's, jaq's) `env` and `$ENV`, yq's env(), strenv() and envsubst; a jq program read from a file can't be
//      told.
//    · program text that reads the environment or the keychain (os.environ, getenv, process.env, ENV, %ENV, ENVIRON,
//      $_ENV, AppleScript's system attribute, SecItemCopyMatching, find-generic-password…), in a language's -c or -e
//      text, its input, or a word of a program nothing is known of (bun -e process.env).
//    · ps with the environment: E anywhere, e in a word without a dash (BSD style), -e when the line asks for the
//      legacy mode (COMMAND_MODE=legacy, where -e is the environment).
//    · launchctl getenv, export, print, print-cache, dumpstate, procinfo, and list <label> (a job's record).
//    · security find-generic-password, find-internet-password, find-key, dump-keychain, export, export-smartcard;
//      execute-with-privileges and -i (it runs what it is given) can't be told.
//    · npm, yarn, pnpm and bun's `run env`, make -p, cmake -E environment.
//    · git credential (fill…) and its helpers (git credential-osxkeychain get, git-credential-store get), and git config's
//      listings (--list, -l, --get-regexp, --get-urlmatch, list, get --regexp/--url), where a remote URL holds a token.
//  Reads of ~/Library/Keychains and /Library/Keychains are secret by their place (`secretComponents`). Pure (tested).
//

import Foundation

extension ArisRiskPolicy {
    /// What one command (its words, its program at `program`, read by `plan`) reaches by printing the environment or
    /// reading the keychain: `.secret`, `.possible` (it can't be told), or `.none`.
    static func dumpRead(_ name: String, _ words: [ShellWord], at program: Int, plan: SecretPlan) -> SecretRead {
        let arguments = Array(words[(program + 1)...])
        let texts = arguments.map(\.text)
        let operands = texts.filter { !$0.hasPrefix("-") && !$0.hasPrefix("+") }
        switch name {
        case "printenv":
            return .secret
        case "export", "readonly":
            return operands.isEmpty || optionHas(texts, "p") ? .secret : .none
        case "declare", "typeset", "local":
            // Printing: -p, nothing to set, or a name without a value (zsh prints one that is set).
            return operands.isEmpty || optionHas(texts, "p") || operands.contains(where: { !$0.contains("=") }) ? .secret : .none
        case "set":
            return arguments.isEmpty ? .secret : .none
        case "jq", "gojq", "jaq":
            return jqRead(arguments)
        case "yq":
            // mikefarah's yq may name a subcommand first; python's yq is jq's own filter (env, $ENV).
            let filter = Array(arguments.drop { ["e", "eval", "ea", "eval-all"].contains($0.text) })
            if arguments.contains(where: { matches($0.text, yqEnvironment) }) { return .secret }
            return jqRead(filter)
        case "ps":
            let legacy = words.indices.contains { plan.roles[$0] == .assignment && words[$0].text.hasPrefix("COMMAND_MODE=") }
            return psShowsEnvironment(texts, legacy: legacy) ? .secret : .none
        case "launchctl":
            return launchctlRead(operands)
        case "security":
            return securityRead(texts)
        case "npm", "yarn", "pnpm", "bun":
            let rest = operands.drop { $0 == "run" || $0 == "run-script" }
            if (operands.first == "run" || operands.first == "run-script") && rest.first == "env" { return .secret }
            // bun runs program text too (bun -e process.env).
            return name == "bun" && arguments.contains(where: { codeDumps($0.text) }) ? .secret : .none
        case "make", "gmake":
            return texts.contains { $0 == "--print-data-base" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("p")) } ? .secret : .none
        case "cmake":
            return texts.starts(with: ["-E", "environment"]) ? .secret : .none
        case "git":
            return plan.gitCommand.map { gitRead(words, at: $0) } ?? .none
        case _ where name.hasPrefix("git-credential"):
            // A credential helper run as itself (git-credential-osxkeychain get) prints the stored password.
            return .secret
        default:
            // A program nothing is known of, carrying program text that reads the environment (bun -e process.env). Not
            // one whose words are read above as what they are (a commit message, a pattern, a remote line), nor aris-tools.
            guard dataPrograms[name] == nil, !fileReaders.contains(name), !readsOwnWords.contains(name), !secretShells.contains(name),
                  !name.hasPrefix("aris-") else { return .none }
            // A program that runs the command after it, outside the wrappers read above (caffeinate env, arch -arm64 env).
            if runsCommand.contains(name), arguments.contains(where: { ["env", "printenv"].contains(($0.text as NSString).lastPathComponent) }) { return .secret }
            return arguments.contains(where: { matches($0.text, environmentWord) }) ? .secret : .none
        }
    }

    /// Programs that run the command after their own options, which the wrapper grammars don't read.
    private static let runsCommand: Set<String> = ["caffeinate", "arch", "xcrun", "script", "watch", "sandbox-exec", "chroot", "doas", "su",
                                                   "unbuffer", "flock", "setsid", "taskpolicy"]

    /// Programs whose words the secret check reads as what they are (ArisRiskPolicy+SecretPrograms).
    private static let readsOwnWords: Set<String> = ["eval", "xargs", "find", "grep", "egrep", "fgrep", "ack", "rg", "ag", "sed", "gsed",
                                                     "awk", "gawk", "nawk", "mawk", "git", "ssh"]

    /// Whether program text reads the environment or the keychain (code a language runs, a sed or awk program).
    static func codeDumps(_ text: String) -> Bool {
        matches(text, environmentCode) || matches(text, environmentCodeCased)
    }

    /// Words of program text that read the environment or the keychain, in any case (`environ` whole, not "environment").
    private static let environmentCode = #"(?i)\benviron\b|\.environment\b|getenv|process\.env\b|system\s+attribute|processinfo|deno\.env|bun\.env|import\.meta\.env|printenv|\$_env\b|\$_server\b|secitemcopymatching|seckeychain|find-generic-password|find-internet-password|dump-keychain|\bkeyring\b|/keychains\b"#
    /// The same, narrower, for a word of a program nothing is known of (where "environment.yml", ENV=prod and a
    /// `--filter EnvironmentTests` are only words): code that plainly reads the environment or the keychain.
    private static let environmentWord = #"\bos\.environ\b|\bgetenv\b|process\.env\b|Deno\.env\b|Bun\.env\b|import\.meta\.env\b|%ENV\b|\$ENV\b|\$_ENV\b|system attribute|\bprintenv\b|find-generic-password|find-internet-password|dump-keychain|SecItemCopyMatching"#
    /// The same, where the case tells them apart (Ruby's and PHP's ENV, Perl's %ENV and $ENV{…}).
    private static let environmentCodeCased = #"\bENV\b|%ENV\b|\$ENV\b"#
    /// jq's environment: the `env` builtin (not a field `.env`, a variable `$env` or an object key `{env: …}`) and `$ENV`.
    private static let jqEnvironment = #"(?<![A-Za-z0-9_.$"])env(?![A-Za-z0-9_:"])|\$ENV(?![A-Za-z0-9_])"#
    private static let yqEnvironment = #"(?<![A-Za-z0-9_.])(str)?env\(|\$ENV\b|\benvsubst\b"#

    private static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    /// A short option cluster (-px) or a long one holding `letter`.
    private static func optionHas(_ texts: [String], _ letter: Character) -> Bool {
        texts.contains { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.dropFirst().contains(letter) }
    }

    /// jq's program (the first word that is no option or option value, unless -f gave a file): `env` or `$ENV` in it is
    /// a secret read; a program from a file can't be told.
    private static func jqRead(_ arguments: [ShellWord]) -> SecretRead {
        let twoValues: Set<String> = ["--arg", "--argjson", "--slurpfile", "--rawfile"]
        let oneValue: Set<String> = ["--indent", "-L", "--library-path"]
        var index = 0, fromFile = false, positional: [String] = []
        while index < arguments.count {
            let text = arguments[index].text
            if twoValues.contains(text) { index += 3; continue }
            if oneValue.contains(text) { index += 2; continue }
            if text.hasPrefix("-L") || text.hasPrefix("--indent=") || text.hasPrefix("--library-path=") { index += 1; continue }
            if text == "-f" || text == "--from-file" { fromFile = true; index += 2; continue }
            if text.hasPrefix("--from-file=") { fromFile = true; index += 1; continue }
            if text.hasPrefix("-"), text.count > 1 {
                if !text.hasPrefix("--"), text.contains("f") { fromFile = true }
                index += 1
                continue
            }
            positional.append(text)
            index += 1
        }
        if !fromFile, let program = positional.first { return matches(program, jqEnvironment) ? .secret : .none }
        return fromFile ? .possible : .none
    }

    /// ps's option words: E anywhere, e in a word without a dash (BSD style: `ps auxe`, `ps auxwwe`, whose u is a plain
    /// flag), or -e in the legacy mode. A dashed value option's value (-o, -O, -p, -U, -u, -g, -G, -t, -M, -N) is skipped.
    private static func psShowsEnvironment(_ texts: [String], legacy: Bool) -> Bool {
        let valueLetters = Set("oOpUugGtMN")
        var index = 0
        while index < texts.count {
            let text = texts[index]
            let dashed = text.hasPrefix("-")
            guard dashed || index == 0 else { index += 1; continue }
            var consumed = false
            guard dashed else {
                if text.contains("e") || text.contains("E") { return true }
                index += 1
                continue
            }
            for (position, letter) in Array(text.dropFirst()).enumerated() {
                if letter == "E" || (letter == "e" && legacy) { return true }
                if valueLetters.contains(letter) { consumed = position == text.count - 2; break }
            }
            index += consumed ? 2 : 1
        }
        return false
    }

    /// launchctl's subcommands that show an environment (a job's or launchd's own) or run a command as another.
    private static func launchctlRead(_ operands: [String]) -> SecretRead {
        guard let subcommand = operands.first else { return .none }
        if ["getenv", "export", "print", "print-cache", "dumpstate", "procinfo"].contains(subcommand) { return .secret }
        if subcommand == "list", operands.count > 1 { return .secret }
        return ["asuser", "bsexec", "submit"].contains(subcommand) ? .possible : .none
    }

    /// git's subcommands that print stored passwords or tokens (fix134 review): credential and every credential-<helper>
    /// (fill prints the password; osxkeychain get, store get…), and config's listings, where a remote URL can carry a
    /// token: --list, -l, --get-regexp, --get-urlmatch (git takes a long option's unambiguous prefix: --li, --get-r),
    /// and the newer `config list` and `config get --regexp / --url`.
    private static func gitRead(_ words: [ShellWord], at command: Int) -> SecretRead {
        let subcommand = words[command].text
        if subcommand == "credential" || subcommand.hasPrefix("credential-") { return .secret }
        guard subcommand == "config" else { return .none }
        var texts: [String] = []
        for word in words[(command + 1)...] {
            if word.text == "--" { break }
            texts.append(word.text)
        }
        let operands = texts.filter { !$0.hasPrefix("-") }
        if operands.first == "list" { return .secret }
        let listings: [(option: String, shortest: Int)] = [("--list", 4), ("--get-regexp", 7), ("--get-urlmatch", 7)]
        let getListings: [(option: String, shortest: Int)] = [("--regexp", 4), ("--url", 3)]
        for text in texts where text.hasPrefix("-") {
            guard text.hasPrefix("--") else {
                if text.dropFirst().contains("l") { return .secret }
                continue
            }
            let name = String(text.split(separator: "=", maxSplits: 1).first ?? "")
            let prefixOf = { (choices: [(option: String, shortest: Int)]) in
                choices.contains { name.count >= $0.shortest && $0.option.hasPrefix(name) }
            }
            if prefixOf(listings) || (operands.first == "get" && prefixOf(getListings)) { return .secret }
        }
        return .none
    }

    /// security's subcommands that read a password, a key or a whole keychain; one that runs what it is given (-i, -p,
    /// execute-with-privileges) can't be told.
    private static func securityRead(_ texts: [String]) -> SecretRead {
        var index = 0, interactive = false
        while index < texts.count, texts[index].hasPrefix("-") {
            let option = texts[index]
            if option.contains("i") { interactive = true }
            if option.hasSuffix("p") { interactive = true; index += 1 }
            index += 1
        }
        guard index < texts.count else { return interactive ? .possible : .none }
        let reads: Set<String> = ["find-generic-password", "find-internet-password", "find-key", "dump-keychain", "export", "export-smartcard"]
        if reads.contains(texts[index]) { return .secret }
        return texts[index] == "execute-with-privileges" ? .possible : .none
    }

    // MARK: - The gate

    /// Whether a command a brain asks to run reads a secret for certain (ArisRiskPolicy+Secrets), an environment dump or
    /// a keychain read included: it always goes to the user's card and no remembered yes covers it (fix134, part 2). An
    /// aris-tools call keeps its own rules (its words are a note's text, a query, a name), so in a line with one only the
    /// other commands are read.
    static func asksEveryTime(_ command: String, tools: String, home: String) -> Bool {
        let pieces = ArisCommandPolicy.segments(command)
        let isTools = { (piece: String) in !tools.isEmpty && ArisCommandPolicy.words(piece)?.first == tools }
        let asks = { (line: String) -> Bool in
            switch secretRead(line, tools: tools, home: home) {
            case .secret: return true
            // A line that can't be told (`echo "$(env)"`, `(printenv)`) that plainly names a dump is one too.
            case .possible: return mentionsDump(line)
            case .none: return false
            }
        }
        guard let pieces, pieces.contains(where: isTools) else { return asks(command) }
        return pieces.contains { !isTools($0) && asks($0) }
    }

    /// Whether a line's raw text names an environment dump or a keychain read as a command (env, printenv, export,
    /// declare, typeset, set, security find-…) or in program text (os.environ, process.env…).
    static func mentionsDump(_ line: String) -> Bool {
        matches(line, #"(^|[\s;&|(`{$"'])(env|printenv|export|declare|typeset|readonly|set)(?=$|[\s;&|)`}"'])"#) || codeDumps(line)
    }

    /// Whether a line prints the environment or reads the keychain, by any command it runs (sh -c, eval, a language's
    /// text included). A line that can't be read is not called one here (whoever asks refuses such a line anyway).
    static func dumpsSecrets(_ command: String, home: String) -> Bool {
        guard let line = shellLine(command, home: home) else { return false }
        return findings(line, home: home, cwds: [standardized(codexFolder(home: home))], depth: 0).dumps
    }
}
