//
//  ArisRiskPolicy+SecretCommands.swift
//  aris-agent
//
//  How the secret check (ArisRiskPolicy+Secrets) reads one command's words: past assignments, shell keywords and
//  wrappers (with the options of each that take a value) to the program itself, then what each word is to that
//  program: a file, a pattern or message, a line it runs (sh -c, eval, env -S, git -c, ssh), program text in another
//  language (ArisRiskPolicy+SecretCode), or a command it runs on items (xargs, find -exec). What can't be read with
//  confidence (an unknown option of a wrapper, items of unknown origin) is `unsure`: a possible secret read. Pure.
//

import Foundation

extension ArisRiskPolicy {
    /// What a word is to its command, when it is more than a plain word of its program.
    enum SecretRole: Equatable {
        /// An option's value or a wrapper's: placed as a plain word, never a line.
        case value
        /// NAME=value before the program (or env's and sudo's).
        case assignment
        /// A pattern, program text or message: never a file, never judged by a name.
        case text
        /// A file the program opens, judged by its name too.
        case file
        /// An option word whose attached value is a file (--file=x, -fx): that value.
        case attachedFile(String)
        /// Judged on its own: a line run, program text, or a word of a command run on items.
        case run
    }

    /// Languages whose program text a command can carry (python -c, awk's program…). Only sed's and awk's can be
    /// clean (ArisRiskPolicy+SecretCode); the others are told apart only to find their text and their input.
    enum SecretLanguage: Equatable {
        case python, perl, ruby, javascript, applescript, swift, php, lua, sed, awk
    }

    /// What a program does with its input.
    enum SecretInput: Equatable {
        case data
        /// Runs it as a shell line (sh with no script).
        case shell
        /// Runs it as program text (python -).
        case code(SecretLanguage)
    }

    /// Items a command runs on: anything below these folders, with these names when its finder gave them.
    struct SecretItems {
        var roots: [ShellWord]
        var names: [ShellWord] = []
    }

    enum SecretItemSource {
        /// find's own: its start folders and -name values.
        case found(SecretItems)
        /// xargs: what its input names.
        case input
    }

    /// A command run on items (xargs's, find -exec's).
    struct SecretRun {
        var words: [ShellWord]
        /// The word items replace ({} for find, -I's for xargs); nil: items follow the words.
        var replace: String?
        /// find -execdir: run in each found file's own folder.
        var inFoundFolder = false
        var source: SecretItemSource
    }

    /// How one command's words are read.
    struct SecretPlan {
        /// The program's own word, past assignments, keywords and wrappers.
        var program: Int?
        var roles: [Int: SecretRole] = [:]
        /// Something couldn't be read with confidence: a possible secret read.
        var unsure = false
        /// Its program reads its words as data only (never runs one): whitespace or a shell character in them is fine.
        var dataArguments = false
        /// The word naming the folder it runs in (env -C, sudo -D, git -C).
        var folder: Int?
        /// Shell lines it runs.
        var lines: [(text: String, expands: Bool)] = []
        /// Program text in another language it runs.
        var codes: [(text: String, expands: Bool, language: SecretLanguage)] = []
        var input = SecretInput.data
        var runs: [SecretRun] = []
        /// env -S: the words the command really is (judged instead).
        var rewritten: [ShellWord]?
        /// Files it changes in place (sed -i): each must be in Aris's work folder, or it can't be told.
        var workFolderOnly: [Int] = []
        /// env with no command: it prints the environment (fix134, part 2).
        var printsEnvironment = false
        /// git's subcommand word, past git's own options (credential and config's listings are secret reads).
        var gitCommand: Int?
    }

    static let secretShells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]
    /// Programs whose input (a pipe, a here-document, a < file) is only ever data, never run: any other program fed one
    /// can't be told (security review of fix134: a program that runs its input, python or swift among them). git's input
    /// is data only to its data subcommands (commit -F -, apply); fed to any other (credential fill), it can't be told.
    static let stdinData: Set<String> = [
        "cat", "grep", "egrep", "fgrep", "rg", "ag", "ack", "jq", "wc", "sort", "uniq", "head", "tail", "cut", "tr", "less", "more",
        "sed", "gsed", "awk", "gawk", "nawk", "mawk", "tee", "xxd", "od", "hexdump", "base64", "shasum", "sha256sum", "md5sum", "md5",
        "cksum", "nl", "column", "fold", "rev", "tac", "paste", "fmt", "strings", "pbcopy", "git",
    ]
    /// Words that start a command but are none (if x; then cat y; fi).
    private static let shellKeywords: Set<String> = ["if", "then", "else", "elif", "do", "while", "until", "!", "{", "}"]
    /// Programs that read the files they are given (their other words are patterns or scripts).
    static let fileReaders: Set<String> = [
        "cat", "bat", "head", "tail", "less", "more", "nl", "wc", "sed", "gsed", "awk", "gawk", "nawk", "mawk", "grep", "egrep", "fgrep",
        "rg", "ag", "ack", "cut", "sort", "uniq", "od", "xxd", "hexdump", "strings", "file", "stat", "cp", "mv", "base64", "diff", "cmp",
        "comm", "paste", "join", "tac", "rev", "fold", "fmt", "pr", "column", "jq", "yq", "plutil", "openssl", "gpg", "ssh-keygen",
        "source", ".", "python", "python3", "ruby", "perl", "node", "php", "tar", "zip", "unzip", "gzip", "gunzip", "bzip2", "xz",
        "rsync", "scp", "curl", "md5", "shasum", "sha256sum", "md5sum", "cksum", "iconv", "textutil", "open", "tee", "dd", "split", "look",
    ]
    /// Programs that only ever read their words as data (files, patterns, text), never as a command to run; each with
    /// the options that would make it run one (then it can't be told).
    static let dataPrograms: [String: [String]] = [
        "cat": [], "bat": [], "head": [], "tail": [], "nl": [], "wc": [], "cut": [], "uniq": [], "od": [], "xxd": [], "hexdump": [],
        "strings": [], "file": [], "stat": [], "cp": [], "mv": [], "rm": [], "mkdir": [], "rmdir": [], "touch": [], "ln": [], "chmod": [],
        "base64": [], "diff": [], "cmp": [], "comm": [], "paste": [], "join": [], "tac": [], "rev": [], "fold": [], "fmt": [], "pr": [],
        "column": [], "jq": [], "plutil": [], "md5": [], "shasum": [], "sha256sum": [], "md5sum": [], "cksum": [], "iconv": [], "tee": [],
        "echo": [], "printf": [], "ls": [], "pwd": [], "date": [], "cal": [], "uname": [], "sw_vers": [], "whoami": [], "id": [],
        "hostname": [], "which": [], "type": [], "du": [], "df": [], "tr": [], "basename": [], "dirname": [], "realpath": [], "readlink": [],
        "true": [], "false": [], "sleep": [], "test": [], "[": [], "seq": [], "expr": [], "ps": [], "pgrep": [], "pkill": [], "kill": [],
        "lsof": [], "sysctl": [], "otool": [], "nm": [], "lipo": [], "codesign": [], "defaults": [], "mdls": [], "mdfind": [],
        "pbcopy": [], "pbpaste": [], "say": [], "open": [], "curl": [], "unzip": [], "gzip": [], "gunzip": [], "bzip2": [], "xz": [],
        "ditto": [], "cd": [], "pushd": [], "popd": [], "set": [], "shopt": [], "wait": [], "pytest": [],
        "sort": ["--compress-program"],
        "tar": ["--to-command", "--use-compress-program", "-I", "--checkpoint-action", "-F", "--info-script", "--new-volume-script",
                "--rsh-command", "--rmt-command"],
        "zip": ["-TT", "--unzip-command"],
        // Its NAME=value words set build settings (a compiler among them): one with a shell character can't be told.
        "xcodebuild": [],
    ]

    /// How `words` (redirections taken out) are read.
    static func secretPlan(_ words: [ShellWord], home: String) -> SecretPlan {
        var plan = SecretPlan()
        var index = 0
        while index < words.count, isAssignment(words[index]) { plan.roles[index] = .assignment; index += 1 }
        // Past keywords and the programs that only run the command after them (env, sudo, timeout…).
        while index < words.count, !words[index].expands {
            if shellKeywords.contains(words[index].text) { index += 1; continue }
            let name = (words[index].text as NSString).lastPathComponent
            guard let grammar = wrapperGrammars[name] else { break }
            switch skipWrapper(name, grammar, words, at: index, home: home, plan: &plan) {
            case .command(let next):
                index = next
            case .itself:
                plan.program = index
                plan.dataArguments = true
                return plan
            case .unsure:
                plan.unsure = true
                return plan
            case .rewritten:
                return plan
            }
        }
        guard index < words.count else { return plan }
        plan.program = index
        readProgram((words[index].text as NSString).lastPathComponent, words, at: index, plan: &plan)
        return plan
    }

    // MARK: - Wrappers

    /// A wrapper's options: letters and long names, with or without a value.
    private struct WrapperGrammar {
        var flags: Set<Character> = []
        var values: Set<Character> = []
        var longFlags: Set<String> = []
        var longValues: Set<String> = []
        /// Value options that mean more than a value.
        var meanings: [String: ValueMeaning] = [:]
    }

    private enum ValueMeaning { case folder, split, file, unknowable }

    private enum WrapperEnd {
        /// The command starts at this word.
        case command(Int)
        /// No command: the wrapper itself is the program (command -v x, sudo -e files).
        case itself
        case unsure
        /// env -S: the plan's `rewritten` words are the command.
        case rewritten
    }

    private static let wrapperGrammars: [String: WrapperGrammar] = [
        "sudo": WrapperGrammar(flags: Set("ABbEeHiKklNnPSsVv"), values: Set("CDghpRrTtUu"),
                               longFlags: ["--askpass", "--background", "--bell", "--preserve-env", "--edit", "--set-home", "--help", "--login",
                                           "--remove-timestamp", "--reset-timestamp", "--list", "--non-interactive", "--preserve-groups",
                                           "--stdin", "--shell", "--version", "--validate"],
                               longValues: ["--close-from", "--chdir", "--group", "--host", "--prompt", "--chroot", "--role", "--type",
                                            "--command-timeout", "--other-user", "--user"],
                               meanings: ["-D": .folder, "--chdir": .folder, "-R": .unknowable, "--chroot": .unknowable]),
        "timeout": WrapperGrammar(flags: ["v"], values: ["s", "k"], longFlags: ["--foreground", "--preserve-status", "--verbose"],
                                  longValues: ["--signal", "--kill-after"]),
        "env": WrapperGrammar(flags: ["0", "i", "v"], values: Set("CPSua"),
                              longFlags: ["--ignore-environment", "--null", "--debug", "--list-signal-handling", "--block-signal",
                                          "--default-signal", "--ignore-signal"],
                              longValues: ["--unset", "--chdir", "--split-string", "--argv0"],
                              meanings: ["-C": .folder, "--chdir": .folder, "-S": .split, "--split-string": .split, "-P": .unknowable]),
        "nice": WrapperGrammar(values: ["n"], longValues: ["--adjustment"]),
        "nohup": WrapperGrammar(longFlags: ["--help", "--version"]),
        "time": WrapperGrammar(flags: Set("ahlpqv"), values: ["f", "o"], longFlags: ["--append", "--verbose", "--portability", "--quiet"],
                               longValues: ["--format", "--output"], meanings: ["-o": .file, "--output": .file]),
        "command": WrapperGrammar(flags: ["p", "v", "V"]),
        "builtin": WrapperGrammar(),
        "exec": WrapperGrammar(flags: ["c", "l"], values: ["a"]),
        "stdbuf": WrapperGrammar(values: ["i", "o", "e"], longValues: ["--input", "--output", "--error"]),
        "ionice": WrapperGrammar(flags: ["t"], values: Set("cnpPu"), longFlags: ["--ignore"],
                                 longValues: ["--class", "--classdata", "--pid", "--pgid", "--uid"]),
        "chrt": WrapperGrammar(flags: Set("abdefimoprRv"), values: ["T", "P", "D"],
                               longFlags: ["--all-tasks", "--batch", "--deadline", "--ext", "--fifo", "--idle", "--max", "--other", "--pid",
                                           "--rr", "--reset-on-fork", "--verbose"],
                               longValues: ["--sched-runtime", "--sched-period", "--sched-deadline"]),
    ]

    /// A wrapper's options, each value read as what it is; then what that wrapper needs before its command (timeout's
    /// duration, env's and sudo's NAME=value words, chrt's priority).
    private static func skipWrapper(_ name: String, _ grammar: WrapperGrammar, _ words: [ShellWord], at start: Int, home: String,
                                    plan: inout SecretPlan) -> WrapperEnd {
        var index = start + 1
        var seen: Set<Character> = []
        var split: (text: String, expands: Bool)?
        /// A value option's value, in its word (`at`) or attached to the option.
        func take(_ option: String, at position: Int?, attached: String?) -> Bool {
            switch grammar.meanings[option] {
            case .folder?:
                guard let position else { return false }
                plan.folder = position
                plan.roles[position] = .value
            case .split?:
                if let position { plan.roles[position] = .run; split = (words[position].text, words[position].expands) }
                else if let attached { split = (attached, false) }
            case .file?:
                if let position { plan.roles[position] = .file } else if let attached { plan.roles[index] = .attachedFile(attached) }
            case .unknowable?:
                return false
            case nil:
                if let position { plan.roles[position] = .value }
            }
            return true
        }
        while index < words.count {
            let word = words[index], text = word.text
            if text == "--" { index += 1; break }
            if name == "env", text == "-" { index += 1; continue }
            guard text.hasPrefix("-"), text.count > 1 else { break }
            if word.expands { return .unsure }
            if name == "nice", text.dropFirst().allSatisfy({ $0.isNumber }) { index += 1; continue }
            if text.hasPrefix("--") {
                let parts = text.split(separator: "=", maxSplits: 1).map(String.init)
                let option = parts[0]
                if grammar.longValues.contains(option) {
                    if parts.count == 2 {
                        guard take(option, at: nil, attached: parts[1]) else { return .unsure }
                    } else {
                        guard index + 1 < words.count, take(option, at: index + 1, attached: nil) else { return .unsure }
                        index += 1
                    }
                } else if !grammar.longFlags.contains(option) {
                    return .unsure
                }
                index += 1
                continue
            }
            let letters = Array(text.dropFirst())
            var consumed = false
            for (position, letter) in letters.enumerated() {
                seen.insert(letter)
                if grammar.flags.contains(letter) { continue }
                guard grammar.values.contains(letter) else { return .unsure }
                if position + 1 < letters.count {
                    guard take("-" + String(letter), at: nil, attached: String(letters[(position + 1)...])) else { return .unsure }
                } else {
                    guard index + 1 < words.count, take("-" + String(letter), at: index + 1, attached: nil) else { return .unsure }
                    consumed = true
                }
                break
            }
            index += consumed ? 2 : 1
        }
        switch name {
        case "env", "sudo":
            if name == "sudo", seen.contains("e") {
                for position in index..<words.count { plan.roles[position] = .file }
                return .itself
            }
            while index < words.count, isAssignment(words[index]) { plan.roles[index] = .assignment; index += 1 }
            // env with nothing to run prints the environment (its NAME=value words added).
            if name == "env", index >= words.count, split == nil { plan.printsEnvironment = true }
            if name == "sudo", index >= words.count, seen.contains("s") || seen.contains("i") {
                // A shell with no command reads its commands from its input.
                plan.input = .shell
                return .itself
            }
            if let split {
                guard !split.expands, let made = shellLine(split.text, home: home), made.count == 1, made[0].heredocs.isEmpty else {
                    plan.lines.append(split)
                    return .unsure
                }
                plan.rewritten = Array(words[..<start]) + made[0].words + Array(words[index...])
                return .rewritten
            }
        case "timeout":
            guard index < words.count, words[index].text.range(of: #"^[0-9]*\.?[0-9]+[smhd]?$"#, options: .regularExpression) != nil else { return .unsure }
            plan.roles[index] = .value
            index += 1
        case "chrt":
            if seen.contains("p") || seen.contains("m") { return .itself }
            if index < words.count, words[index].text.allSatisfy(\.isNumber) { plan.roles[index] = .value; index += 1 }
        case "ionice":
            if seen.contains("p") || seen.contains("P") || seen.contains("u") { return .itself }
        case "command":
            if seen.contains("v") || seen.contains("V") { return .itself }
        default:
            break
        }
        return .command(index)
    }

    // MARK: - What xargs's input names

    /// The items a command fed by a pipe gets, when the command before it (past filters that only pick lines: sort,
    /// uniq, head, tail, grep without -o, tee) only lists files below folders it names: find printing paths, rg --files
    /// or -l, grep -l, git ls-files or diff --name-only. Anything else (ls, cat of a list, echo, a file, a
    /// here-document) names what it likes: nil.
    static func inputItems(_ line: [ShellCommand], before position: Int, home: String) -> SecretItems? {
        var index = position
        while index > 0, line[index].piped {
            index -= 1
            let command = line[index]
            guard command.heredocs.isEmpty, !command.words.contains(where: { $0.redirected && $0.input }) else { return nil }
            let words = command.words.filter { !$0.redirected }
            let plan = secretPlan(words, home: home)
            guard !plan.unsure, plan.rewritten == nil, plan.folder == nil, let program = plan.program else { return nil }
            let name = (words[program].text as NSString).lastPathComponent
            let arguments = words[(program + 1)...].map(\.text)
            if picksLines(name, arguments) { continue }
            return listedItems(name, words, at: program, plan: plan)
        }
        return nil
    }

    /// A filter that passes on some of its input's lines as they are, reading no file.
    private static func picksLines(_ name: String, _ arguments: [String]) -> Bool {
        guard ["sort", "head", "tail", "uniq", "grep", "egrep", "fgrep", "rg", "tee"].contains(name) else { return false }
        var index = 0, plain = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch name {
            case "sort":
                if argument == "-k" || argument == "-t" { index += 2; continue }
                guard argument.hasPrefix("-"), argument != "-", !argument.hasPrefix("-o"), !argument.hasPrefix("--output"),
                      !argument.hasPrefix("--compress"), !argument.hasPrefix("--files0") else { return false }
            case "head", "tail":
                if argument == "-n" || argument == "-c" { index += 2; continue }
                guard argument.hasPrefix("-"), argument != "-" else { return false }
            case "uniq":
                guard argument.hasPrefix("-"), argument != "-", argument.dropFirst().allSatisfy({ "cdiuDz".contains($0) }) else { return false }
            case "grep", "egrep", "fgrep", "rg":
                if argument == "-e" { plain += 1; index += 2; continue }
                if argument.hasPrefix("-"), argument != "-" {
                    let known = ["--invert-match", "--ignore-case", "--fixed-strings", "--extended-regexp", "--word-regexp", "--line-regexp"]
                    guard argument.hasPrefix("--") ? known.contains(argument) : argument.dropFirst().allSatisfy({ "viEFwxPGsS".contains($0) }) else { return false }
                } else {
                    plain += 1
                }
            case "tee":
                guard !argument.hasPrefix("-") || argument == "-a" else { return false }
            default:
                return false
            }
            index += 1
        }
        return ["grep", "egrep", "fgrep", "rg"].contains(name) ? plain == 1 : true
    }

    /// A command that only prints the names of files below some folders: those folders (and find's -name values).
    private static func listedItems(_ name: String, _ words: [ShellWord], at program: Int, plan: SecretPlan) -> SecretItems? {
        let arguments = Array(words[(program + 1)...])
        let options = arguments.map(\.text).filter { $0.hasPrefix("-") }
        let here = [ShellWord(text: ".")]
        func shortHas(_ letters: String) -> Bool { options.contains { !$0.hasPrefix("--") && $0.contains(where: letters.contains) } }
        switch name {
        case "find":
            let printsOther = ["-printf", "-fprintf", "-ls", "-fls", "-fprint", "-fprint0", "-exec", "-execdir", "-ok", "-okdir"]
            guard plan.runs.isEmpty, !options.contains(where: printsOther.contains) else { return nil }
            var index = program + 1, roots: [ShellWord] = [], names: [ShellWord] = []
            while index < words.count, ["-H", "-L", "-P", "-E", "-X", "-d", "-s", "-x"].contains(words[index].text) { index += 1 }
            while index < words.count, !(words[index].text.hasPrefix("-") || ["(", ")", "!", ","].contains(words[index].text)) {
                roots.append(words[index]); index += 1
            }
            for position in words.indices.dropLast() where findPatterns.contains(words[position].text) { names.append(words[position + 1]) }
            return SecretItems(roots: roots.isEmpty ? here : roots, names: names)
        case "rg", "grep", "egrep", "fgrep":
            let lists = options.contains { ["--files", "--files-with-matches", "--files-without-match"].contains($0) } || shortHas("lL")
            guard lists, !(name == "rg" && shortHas("L")) || shortHas("l") else { return nil }
            // Every plain word but the pattern (rg --files has none) is a folder searched.
            let folders = arguments.indices.filter { position in
                !arguments[position].text.hasPrefix("-") && (plan.roles[program + 1 + position] == nil || options.contains("--files"))
                    && plan.roles[program + 1 + position] != .value
            }.map { arguments[$0] }
            return SecretItems(roots: folders.isEmpty ? here : folders)
        case "git":
            let listing = ["ls-files", "ls-tree", "diff", "grep", "show"]
            guard let command = arguments.first(where: { !$0.text.hasPrefix("-") }), listing.contains(command.text) else { return nil }
            if command.text == "ls-files" || options.contains("--name-only") || (command.text == "grep" && shortHas("l")) { return SecretItems(roots: here) }
            return nil
        default:
            return nil
        }
    }
}
