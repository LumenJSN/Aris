//
//  ArisRiskPolicy+SecretPrograms.swift
//  aris-agent
//
//  What each word is to the programs the secret check knows (ArisRiskPolicy+SecretCommands): a shell and its -c line,
//  another language's -c or -e text, xargs and find -exec's commands, grep's pattern, sed's and awk's program, git's
//  message and the options that make it run something, ssh's remote command. Pure.
//

import Foundation

extension ArisRiskPolicy {
    static func readProgram(_ name: String, _ words: [ShellWord], at program: Int, plan: inout SecretPlan) {
        if secretShells.contains(name) { return readShell(words, at: program, plan: &plan) }
        if let language = interpreterLanguage(name) { return readInterpreter(language, words, at: program, plan: &plan) }
        switch name {
        case "eval":
            let rest = Array((program + 1)..<words.count)
            guard !rest.isEmpty else { return }
            for index in rest { plan.roles[index] = .run }
            plan.lines.append((rest.map { words[$0].text }.joined(separator: " "), rest.contains { words[$0].expands }))
        case "xargs":
            readXargs(words, at: program, plan: &plan)
        case "find":
            readFind(words, at: program, plan: &plan)
        case "grep", "egrep", "fgrep", "ack", "rg", "ag":
            readSearch(name, words, at: program, plan: &plan)
        case "sed", "gsed":
            readSed(words, at: program, plan: &plan)
        case "awk", "gawk", "nawk", "mawk":
            readAwk(words, at: program, plan: &plan)
        case "git":
            readGit(words, at: program, plan: &plan)
        case "jq", "gojq", "jaq", "yq":
            readJq(words, at: program, plan: &plan)
        case "ssh":
            readSsh(words, at: program, plan: &plan)
        default:
            guard let unsafe = dataPrograms[name] else { return scanForShells(words, after: program, plan: &plan) }
            plan.dataArguments = true
            for word in words[(program + 1)...] where word.text.hasPrefix("-") {
                let text = word.text
                if unsafe.contains(where: { text == $0 || text.hasPrefix($0 + "=") }) { plan.unsure = true }
                // A short option letter in a cluster (tar -cIf).
                if name == "tar", !text.hasPrefix("--"), unsafe.contains(where: { $0.count == 2 && text.dropFirst().contains($0.last!) }) { plan.unsure = true }
            }
            if name == "xcodebuild", words[(program + 1)...].contains(where: { isAssignment($0) && valueAfterEquals($0.text).unicodeScalars.contains(where: lineScalars.contains) }) {
                plan.unsure = true
            }
        }
    }

    /// A program nothing is known of: a shell named after it with a -c flag later runs the word after the flag (caffeinate
    /// bash -c '…'); its other words keep the older rule.
    private static func scanForShells(_ words: [ShellWord], after program: Int, plan: inout SecretPlan) {
        for position in words.indices where position > program && secretShells.contains((words[position].text as NSString).lastPathComponent) {
            guard let flag = words.indices.first(where: { $0 > position && words[$0].text.range(of: #"^-[a-zA-Z]*c[a-zA-Z]*$"#, options: .regularExpression) != nil }) else { continue }
            guard flag + 1 < words.count else { plan.unsure = true; continue }
            plan.roles[flag + 1] = .run
            plan.lines.append((words[flag + 1].text, words[flag + 1].expands))
        }
    }

    // MARK: - Shells and other languages

    /// sh, bash, zsh…: -c's line (the first word after the options), else a script file, else its input.
    private static func readShell(_ words: [ShellWord], at program: Int, plan: inout SecretPlan) {
        var index = program + 1, line = false, input = false
        while index < words.count {
            let text = words[index].text
            if text == "--" || text == "-" { input = input || text == "-"; index += 1; break }
            if ["--rcfile", "--init-file"].contains(text) { if index + 1 < words.count { plan.roles[index + 1] = .file }; index += 2; continue }
            if text.hasPrefix("--") { index += 1; continue }
            guard (text.hasPrefix("-") || text.hasPrefix("+")) && text.count > 1 else { break }
            let letters = text.dropFirst()
            if letters.contains("c") { line = true }
            if letters.contains("s") { input = true }
            // -o pipefail, +O extglob: the next word is the option's name.
            if letters.last == "o" || letters.last == "O" { if index + 1 < words.count { plan.roles[index + 1] = .value }; index += 1 }
            index += 1
        }
        if line {
            guard index < words.count else { plan.unsure = true; return }
            plan.roles[index] = .run
            plan.lines.append((words[index].text, words[index].expands))
            // The words after it are $0, $1…: the line's data.
            plan.dataArguments = true
        } else if input || index >= words.count {
            plan.input = .shell
        }
    }

    private static func interpreterLanguage(_ name: String) -> SecretLanguage? {
        if name.range(of: #"^python[0-9.]*$"#, options: .regularExpression) != nil { return .python }
        if name.range(of: #"^perl[0-9.]*$"#, options: .regularExpression) != nil { return .perl }
        switch name {
        case "ruby": return .ruby
        case "node", "nodejs": return .javascript
        case "osascript": return .applescript
        case "swift": return .swift
        case "php": return .php
        case "lua", "luajit": return .lua
        default: return nil
        }
    }

    /// One language's options: letters whose value is program text, letters with a value (attached or the next word),
    /// letters with an attached value only, plain letters, and letters that load code from elsewhere (unsure).
    private struct InterpreterGrammar {
        var code: Set<Character>
        var values: Set<Character> = []
        var attached: Set<Character> = []
        var flags: Set<Character>
        var unsafe: Set<Character> = []
        /// A letter after which the rest of the words belong to a module it runs (python -m).
        var module: Set<Character> = []
        /// A letter that reads more program text from the input after the rest (python -i).
        var interactive: Set<Character> = []
        var longCode: Set<String> = []
        var longFlags: Set<String> = []
        var longValues: Set<String> = []
    }

    private static func interpreterGrammar(_ language: SecretLanguage) -> InterpreterGrammar {
        switch language {
        case .python:
            return InterpreterGrammar(code: ["c"], values: ["W", "X"], flags: Set("bBdEhiIOPqsSuvVx3R"), module: ["m"], interactive: ["i"],
                                      longFlags: ["--version", "--help"], longValues: ["--check-hash-based-pycs"])
        case .perl:
            // -l and -0 take only digits (perlSwitches reads them off), so `-le` is -l and -e.
            return InterpreterGrammar(code: ["e", "E"], attached: Set("FiC"), flags: Set("acnpsSTtUuwWXvhVl0"), unsafe: Set("MmIdDx"),
                                      longFlags: ["--version", "--help"])
        case .ruby:
            return InterpreterGrammar(code: ["e"], values: ["E", "F"], attached: Set("0iWTK"), flags: Set("acdhlnpsvwyU"), unsafe: Set("rICx"),
                                      longFlags: ["--version", "--verbose", "--help"])
        case .javascript:
            return InterpreterGrammar(code: ["e", "p"], flags: ["c", "v", "h"], unsafe: ["r"], interactive: ["i"], longCode: ["--eval", "--print"],
                                      longFlags: ["--check", "--interactive", "--no-warnings", "--enable-source-maps", "--version", "--help",
                                                  "--abort-on-uncaught-exception", "--no-deprecation"],
                                      longValues: ["--input-type", "--max-old-space-size", "--stack-size"])
        case .applescript:
            return InterpreterGrammar(code: ["e"], values: ["l", "s"], flags: [], interactive: ["i"])
        case .swift:
            // swift build, swift test…: a subcommand is no text; swift alone or swift - reads its program from its input.
            return InterpreterGrammar(code: ["e"], flags: [], longFlags: ["--version", "--help"])
        case .php:
            return InterpreterGrammar(code: Set("rBRE"), values: ["f"], flags: ["n", "v", "h", "q", "l"], unsafe: ["d", "c", "z"], interactive: ["a"],
                                      longFlags: ["--version", "--help"])
        case .lua:
            return InterpreterGrammar(code: ["e"], flags: ["v", "E", "W"], unsafe: ["l"], interactive: ["i"], longFlags: ["--version"])
        case .sed, .awk:
            return InterpreterGrammar(code: [], flags: [])
        }
    }

    /// perl's switch letters with the digits -l and -0 take read off (-l0, -0777, -0x1FF), so `-le` is -l then -e
    /// (fix134 part 2: `perl -le 'print $ENV{X}'` was read as -l with a value).
    private static func perlSwitches(_ letters: [Character]) -> [Character] {
        var kept: [Character] = [], index = 0
        while index < letters.count {
            let letter = letters[index]
            kept.append(letter)
            index += 1
            guard letter == "l" || letter == "0" else { continue }
            if letter == "0", index < letters.count, letters[index] == "x" {
                index += 1
                while index < letters.count, letters[index].isHexDigit { index += 1 }
            } else {
                while index < letters.count, ("0"..."7").contains(letters[index]) { index += 1 }
            }
        }
        return kept
    }

    /// python -c, perl -e, ruby -e, node -e, osascript -e: the text is judged as program text (codeRead); with none and
    /// no script file, the program text comes on the input. Options that load code from elsewhere can't be told.
    private static func readInterpreter(_ language: SecretLanguage, _ words: [ShellWord], at program: Int, plan: inout SecretPlan) {
        let grammar = interpreterGrammar(language)
        var language = language, index = program + 1, code = false, input = false, module = false
        func text(at position: Int) {
            plan.roles[position] = .run
            plan.codes.append((words[position].text, words[position].expands, language))
            code = true
        }
        options: while index < words.count {
            let word = words[index], option = word.text
            if option == "-" { input = true; index += 1; break }
            if option == "--" { index += 1; break }
            guard option.hasPrefix("-"), option.count > 1 else { break }
            if word.expands { plan.unsure = true }
            if option.hasPrefix("--") {
                let name = String(option.split(separator: "=", maxSplits: 1)[0])
                let attached = option.contains("=")
                if grammar.longCode.contains(name) {
                    if attached { plan.unsure = true } else if index + 1 < words.count { text(at: index + 1); index += 1 }
                } else if grammar.longValues.contains(name) {
                    if !attached { index += 1 }
                } else if !grammar.longFlags.contains(name) && !option.hasPrefix("--no-") && !option.hasPrefix("--experimental-") && !option.hasPrefix("--trace-") {
                    plan.unsure = true
                }
                index += 1
                continue
            }
            let letters = language == .perl ? perlSwitches(Array(option.dropFirst())) : Array(option.dropFirst())
            var consumed = false
            for (position, letter) in letters.enumerated() {
                let rest = position + 1 < letters.count ? String(letters[(position + 1)...]) : ""
                if grammar.code.contains(letter) {
                    if !rest.isEmpty {
                        plan.roles[index] = .run
                        plan.codes.append((rest, word.expands, language))
                        code = true
                    } else if index + 1 < words.count {
                        text(at: index + 1); consumed = true
                    } else {
                        plan.unsure = true
                    }
                    break
                }
                if grammar.module.contains(letter) { module = true; index += 1; break options }
                if grammar.interactive.contains(letter) { input = true }
                if grammar.attached.contains(letter) { break }
                if grammar.values.contains(letter) {
                    let value = rest.isEmpty ? (index + 1 < words.count ? words[index + 1].text : "") : rest
                    if rest.isEmpty { plan.roles[index + 1] = .value; consumed = true }
                    // osascript -l JavaScript: its text is JavaScript.
                    if language == .applescript, letter == "l" {
                        switch value.lowercased() {
                        case "javascript": language = .javascript
                        case "applescript": break
                        default: plan.unsure = true
                        }
                    }
                    break
                }
                if grammar.unsafe.contains(letter) || !grammar.flags.contains(letter) { plan.unsure = true; break }
            }
            index += consumed ? 2 : 1
        }
        if language == .javascript {
            plan.codes = plan.codes.map { (text: $0.text, expands: $0.expands, language: $0.language == .applescript ? SecretLanguage.javascript : $0.language) }
        }
        if module { return }
        if code {
            // The words after the text are its arguments: data.
            plan.dataArguments = true
            if input { plan.input = .code(language) }
        } else if input || index >= words.count {
            plan.input = .code(language)
        }
    }

    /// jq (and yq): its words are data; its filter (the first plain word, unless -f gave a file of it) is program text, never a
    /// file (`jq '.env' package.json` reads package.json); --arg's name and value are text; the files it reads are
    /// judged as files. Whether the filter reads the environment: ArisRiskPolicy+SecretDumps (fix134 part 2).
    private static func readJq(_ words: [ShellWord], at program: Int, plan: inout SecretPlan) {
        plan.dataArguments = true
        var index = program + 1, fromFile = false, filter: Int?
        // yq (mikefarah's) may name its subcommand first.
        if (words[program].text as NSString).lastPathComponent == "yq", index < words.count, ["e", "eval", "ea", "eval-all"].contains(words[index].text) {
            index += 1
        }
        while index < words.count {
            let text = words[index].text
            if ["--arg", "--argjson"].contains(text) {
                for position in (index + 1)..<min(index + 3, words.count) { plan.roles[position] = .text }
                index += 3; continue
            }
            if ["--slurpfile", "--rawfile"].contains(text) {
                if index + 1 < words.count { plan.roles[index + 1] = .text }
                if index + 2 < words.count { plan.roles[index + 2] = .file }
                index += 3; continue
            }
            if ["--indent", "-L", "--library-path"].contains(text) { if index + 1 < words.count { plan.roles[index + 1] = .value }; index += 2; continue }
            if text == "-f" || text == "--from-file" { fromFile = true; if index + 1 < words.count { plan.roles[index + 1] = .file }; index += 2; continue }
            if text == "--args" || text == "--jsonargs" { index += 1; continue }
            if text.hasPrefix("-"), text.count > 1 {
                if !text.hasPrefix("--"), !text.hasPrefix("-L"), text.contains("f") { fromFile = true }
                index += 1
                continue
            }
            if filter == nil, !fromFile { filter = index }
            index += 1
        }
        if let filter { plan.roles[filter] = .text }
    }

    // MARK: - xargs and find

    /// xargs: its options, then the command it runs on what its input names (echo when none).
    private static func readXargs(_ words: [ShellWord], at program: Int, plan: inout SecretPlan) {
        let flags = Set("0oprtx"), values = Set("IJLnPRSsEda")
        let longFlags: Set<String> = ["--null", "--no-run-if-empty", "--verbose", "--interactive", "--exit", "--open-tty", "--show-limits"]
        let longValues: Set<String> = ["--max-args", "--max-lines", "--max-procs", "--max-chars", "--delimiter", "--arg-file", "--process-slot-var"]
        var index = program + 1
        var replace: String?
        options: while index < words.count {
            let option = words[index].text
            if option == "--" { index += 1; break }
            guard option.hasPrefix("-"), option.count > 1 else { break }
            if words[index].expands { plan.unsure = true }
            if option.hasPrefix("--") {
                let parts = option.split(separator: "=", maxSplits: 1).map(String.init)
                if parts[0] == "--replace" { replace = parts.count == 2 ? parts[1] : "{}" }
                else if parts[0] == "--eof" { }
                else if longValues.contains(parts[0]) {
                    if parts[0] == "--arg-file" { plan.unsure = true }
                    if parts.count == 1 { plan.roles[index + 1] = parts[0] == "--arg-file" ? .file : .value; index += 1 }
                } else if !longFlags.contains(parts[0]) {
                    plan.unsure = true
                }
                index += 1
                continue
            }
            let letters = Array(option.dropFirst())
            var consumed = false
            for (position, letter) in letters.enumerated() {
                let rest = position + 1 < letters.count ? String(letters[(position + 1)...]) : nil
                if flags.contains(letter) { continue }
                // GNU's -i[R], -e[E], -l[N]: a value only when attached.
                if letter == "i" { replace = rest ?? "{}"; break }
                if letter == "e" || letter == "l" { break }
                guard values.contains(letter) else { plan.unsure = true; break }
                let value = rest ?? (index + 1 < words.count ? words[index + 1].text : nil)
                guard let value else { plan.unsure = true; break }
                if rest == nil { plan.roles[index + 1] = letter == "a" ? .file : .value; consumed = true }
                if letter == "I" || letter == "J" { replace = value }
                // -a: the items come from a file, not from what the line shows.
                if letter == "a" { plan.unsure = true }
                break
            }
            index += consumed ? 2 : 1
        }
        let command = index < words.count ? Array(words[index...]) : [ShellWord(text: "echo")]
        for position in index..<words.count { plan.roles[position] = .run }
        plan.runs.append(SecretRun(words: command, replace: replace, source: .input))
    }

    /// find's tests whose value is a pattern, not a file.
    static let findPatterns: Set<String> = ["-name", "-iname", "-path", "-ipath", "-regex", "-iregex", "-wholename",
                                            "-iwholename", "-lname", "-ilname"]
    /// find's tests and options that take a value that is no pattern.
    private static let findValues: Set<String> = ["-type", "-xtype", "-maxdepth", "-mindepth", "-mtime", "-mmin", "-atime", "-amin", "-ctime",
                                                  "-cmin", "-Btime", "-Bmin", "-size", "-perm", "-user", "-group", "-uid", "-gid", "-links",
                                                  "-inum", "-newer", "-anewer", "-cnewer", "-Bnewer", "-samefile", "-fstype", "-regextype",
                                                  "-used", "-context", "-flags"]

    /// find: its start folders, its tests (a pattern's value is text, -fprint's a file), and each -exec's command run on
    /// what it finds.
    private static func readFind(_ words: [ShellWord], at program: Int, plan: inout SecretPlan) {
        plan.dataArguments = true
        var index = program + 1
        var roots: [ShellWord] = [], names: [ShellWord] = []
        var runs: [(words: [ShellWord], inFolder: Bool)] = []
        while index < words.count {
            let option = words[index].text
            if ["-H", "-L", "-P", "-E", "-X", "-d", "-s", "-x"].contains(option) || option.hasPrefix("-O") { index += 1; continue }
            if option == "-D" { plan.roles[index + 1] = .value; index += 2; continue }
            // BSD find -f path: a start folder.
            if option == "-f", index + 1 < words.count { roots.append(words[index + 1]); index += 2; continue }
            break
        }
        func expression(_ text: String) -> Bool { (text.hasPrefix("-") && text.count > 1) || ["(", ")", "!", ","].contains(text) }
        while index < words.count, !expression(words[index].text) { roots.append(words[index]); index += 1 }
        while index < words.count {
            let test = words[index].text
            let next = index + 1 < words.count ? index + 1 : nil
            if findPatterns.contains(test), let next {
                plan.roles[next] = .text; names.append(words[next]); index += 2; continue
            }
            if findValues.contains(test) || (test.hasPrefix("-newer") && test.count == 8), let next { plan.roles[next] = .value; index += 2; continue }
            if test == "-printf", let next { plan.roles[next] = .text; index += 2; continue }
            if ["-fprint", "-fprint0", "-fls"].contains(test), let next { plan.roles[next] = .file; index += 2; continue }
            if test == "-fprintf", let next {
                plan.roles[next] = .file
                if next + 1 < words.count { plan.roles[next + 1] = .text }
                index += 3
                continue
            }
            // Start folders read from a file: can't be told.
            if test == "-files0-from" { plan.unsure = true; if let next { plan.roles[next] = .file }; index += 2; continue }
            if ["-exec", "-execdir", "-ok", "-okdir"].contains(test) {
                var end = index + 1
                while end < words.count, words[end].text != ";", !(words[end].text == "+" && end > index + 1 && words[end - 1].text == "{}") { end += 1 }
                for position in index..<min(end + 1, words.count) { plan.roles[position] = .run }
                guard end < words.count, end > index + 1 else { plan.unsure = true; break }
                runs.append((Array(words[(index + 1)..<end]), test.hasSuffix("dir")))
                index = end + 1
                continue
            }
            index += 1
        }
        let items = SecretItems(roots: roots.isEmpty ? [ShellWord(text: ".")] : roots, names: names)
        for run in runs { plan.runs.append(SecretRun(words: run.words, replace: "{}", inFoundFolder: run.inFolder, source: .found(items))) }
    }

    // MARK: - Searching, sed and awk

    /// One search program's options: letters and long names taking a value, those whose value is the pattern or a file
    /// of them, and those that make it run another program.
    private struct SearchGrammar {
        var values: Set<Character>
        var longValues: Set<String>
        var pattern: Set<Character> = ["e"]
        var longPattern: Set<String> = ["--regexp"]
        var file: Set<Character> = ["f"]
        var longFile: Set<String> = ["--file"]
        var unsafe: Set<Character> = []
        var longUnsafe: Set<String> = []
    }

    private static func searchGrammar(_ name: String) -> SearchGrammar {
        switch name {
        case "rg":
            return SearchGrammar(values: Set("ABCEefgjMmrTtd"),
                                 longValues: ["--after-context", "--before-context", "--context", "--colors", "--color", "--context-separator",
                                              "--dfa-size-limit", "--encoding", "--engine", "--field-context-separator", "--field-match-separator",
                                              "--file", "--glob", "--iglob", "--ignore-file", "--max-columns", "--max-count", "--max-depth",
                                              "--max-filesize", "--path-separator", "--pre", "--pre-glob", "--regex-size-limit", "--regexp",
                                              "--replace", "--sort", "--sortr", "--threads", "--type", "--type-add", "--type-clear", "--type-not",
                                              "--hostname-bin", "--hyperlink-format", "--generate"],
                                 longFile: ["--file", "--ignore-file"], unsafe: ["z"], longUnsafe: ["--pre", "--hostname-bin", "--search-zip"])
        case "ag":
            return SearchGrammar(values: Set("ABCGgmpW"),
                                 longValues: ["--after", "--before", "--context", "--depth", "--file-search-regex", "--ignore", "--ignore-dir",
                                              "--max-count", "--path-to-ignore", "--pager", "--workers", "--width"],
                                 pattern: [], longPattern: [], file: ["p"], longFile: ["--path-to-ignore"], longUnsafe: ["--pager"])
        default:
            return SearchGrammar(values: Set("ABCDdefm"),
                                 longValues: ["--after-context", "--before-context", "--context", "--devices", "--directories", "--regexp",
                                              "--file", "--max-count", "--include", "--exclude", "--exclude-dir", "--exclude-from", "--label",
                                              "--binary-files", "--group-separator", "--pager", "--type-set", "--ignore-dir", "--match"],
                                 longFile: ["--file", "--exclude-from"], longUnsafe: ["--pager"])
        }
    }

    /// grep, rg, ag, ack: the pattern (its first plain word unless -e or -f gives it) is text; -f's value is a file;
    /// the other plain words are files.
    private static func readSearch(_ name: String, _ words: [ShellWord], at program: Int, plan: inout SecretPlan) {
        plan.dataArguments = true
        let grammar = searchGrammar(name)
        var index = program + 1, given = false, ended = false
        var plain: [Int] = []
        while index < words.count {
            let option = words[index].text
            if ended || !option.hasPrefix("-") || option == "-" { plain.append(index); index += 1; continue }
            if option == "--" { ended = true; index += 1; continue }
            if option.hasPrefix("--") {
                let parts = option.split(separator: "=", maxSplits: 1).map(String.init)
                if grammar.longUnsafe.contains(parts[0]) { plan.unsure = true }
                if grammar.longPattern.contains(parts[0]) { given = true }
                if parts[0] == "--file" || (name == "rg" && parts[0] == "--files") { given = true }
                if parts.count == 2, grammar.longFile.contains(parts[0]) { plan.roles[index] = .attachedFile(parts[1]) }
                if parts.count == 1, grammar.longValues.contains(parts[0]), index + 1 < words.count {
                    plan.roles[index + 1] = grammar.longPattern.contains(parts[0]) ? .text : grammar.longFile.contains(parts[0]) ? .file : .value
                    index += 1
                }
                index += 1
                continue
            }
            let letters = Array(option.dropFirst())
            var consumed = false
            for (position, letter) in letters.enumerated() {
                if grammar.unsafe.contains(letter) { plan.unsure = true }
                guard grammar.values.contains(letter) else { continue }
                let rest = position + 1 < letters.count ? String(letters[(position + 1)...]) : nil
                if grammar.pattern.contains(letter) || (grammar.file.contains(letter) && name != "ag") { given = true }
                if let rest {
                    if grammar.file.contains(letter) { plan.roles[index] = .attachedFile(rest) }
                } else if index + 1 < words.count {
                    plan.roles[index + 1] = grammar.pattern.contains(letter) ? .text : grammar.file.contains(letter) ? .file : .value
                    consumed = true
                }
                break
            }
            index += consumed ? 2 : 1
        }
        if !given, let first = plain.first { plan.roles[first] = .text }
    }

    /// sed: clean only as a whole allowed form (sedAllowed) given by its first plain word or one -e, with options -n,
    /// -E or -r only; -i only when every file it edits is in Aris's work folder. Anything else (another option, -f,
    /// more than one script) can't be told. Its program is text, never a file; the files it reads are judged by path.
    private static func readSed(_ words: [ShellWord], at program: Int, plan: inout SecretPlan) {
        plan.dataArguments = true
        var index = program + 1, quiet = false, odd = false, inPlace = false, ended = false
        var scripts: [Int] = [], files: [Int] = []
        while index < words.count {
            let option = words[index].text
            if ended || !option.hasPrefix("-") || option == "-" { files.append(index); index += 1; continue }
            switch option {
            case "--":
                ended = true
            case "-e":
                guard index + 1 < words.count else { odd = true; break }
                scripts.append(index + 1)
                index += 1
            case "-i", "-I":
                // BSD's -i takes the next word as the backup's ending (-i '' or -i .bak).
                inPlace = true
                if index + 1 < words.count {
                    let next = words[index + 1].text
                    if next.isEmpty || (next.hasPrefix(".") && !next.contains("/") && !next.unicodeScalars.contains(where: lineScalars.contains)) {
                        plan.roles[index + 1] = .value
                        index += 1
                    }
                }
            case _ where option.hasPrefix("-i") && !option.hasPrefix("--"):
                inPlace = true
            case _ where !option.hasPrefix("--") && option.dropFirst().allSatisfy({ "nEr".contains($0) }):
                if option.contains("n") { quiet = true }
            default:
                odd = true
            }
            index += 1
        }
        if scripts.isEmpty, !files.isEmpty { scripts = [files.removeFirst()] }
        for script in scripts { plan.roles[script] = .text }
        let clean = !odd && scripts.count == 1 && !words[scripts[0]].expands && sedAllowed(words[scripts[0]].text, quiet: quiet)
        if !clean {
            plan.unsure = true
            for script in scripts { plan.codes.append((words[script].text, words[script].expands, .sed)) }
        }
        if inPlace { plan.workFolderOnly += files }
    }

    /// awk: clean only as a whole allowed program (awkAllowed), with no option but a one-character -F. Its program is
    /// text; var=value words are text; the other plain words are files, judged by path.
    private static func readAwk(_ words: [ShellWord], at program: Int, plan: inout SecretPlan) {
        plan.dataArguments = true
        var index = program + 1, odd = false, ended = false
        var plain: [Int] = []
        while index < words.count {
            let option = words[index].text
            if ended || !option.hasPrefix("-") || option == "-" { plain.append(index); index += 1; continue }
            if option == "--" {
                ended = true
            } else if option == "-F", index + 1 < words.count, words[index + 1].text.count == 1 {
                plan.roles[index + 1] = .text
                index += 1
            } else if !(option.hasPrefix("-F") && option.count == 3) {
                odd = true
            }
            index += 1
        }
        guard let first = plain.first else { plan.unsure = true; return }
        plan.roles[first] = .text
        if odd || words[first].expands || !awkAllowed(words[first].text) {
            plan.unsure = true
            plan.codes.append((words[first].text, words[first].expands, .awk))
        }
        for position in plain.dropFirst() where isAssignment(words[position]) { plan.roles[position] = .text }
    }

    // MARK: - git and ssh

    /// git commands whose words are only data: files, revisions, patterns, messages.
    private static let gitDataCommands: Set<String> = [
        "status", "log", "show", "diff", "commit", "add", "branch", "checkout", "switch", "restore", "rev-parse", "ls-files", "blame",
        "stash", "tag", "reset", "rm", "mv", "init", "describe", "shortlog", "reflog", "rev-list", "cat-file", "ls-tree", "show-ref",
        "for-each-ref", "merge-base", "grep", "remote", "fetch", "pull", "push", "clone", "merge", "rebase", "cherry-pick", "revert",
        "worktree", "notes", "apply", "am", "format-patch", "whatchanged", "range-diff", "name-rev", "count-objects", "fsck", "gc", "clean",
        "ls-remote",
    ]
    /// Options whose value is a command git runs (fetch --upload-pack, push --receive-pack, rebase --exec, grep -O), or
    /// a folder of hooks it runs (--template): can't be told (the value is still read as a line for a secret it names).
    private static let gitRunningOptions: Set<String> = ["--exec", "--upload-pack", "--receive-pack", "--open-files-in-pager", "-O",
                                                         "--extcmd", "--template", "--config-env"]
    /// Options whose value is a message or pattern.
    private static let gitTextOptions: Set<String> = ["-m", "--message", "--grep", "--author", "--committer", "-S", "-G", "--format", "--pretty"]
    /// Long options known to only shape output, pick revisions or files, or change the work tree, by their full
    /// spelling. Git takes any unambiguous prefix of a long option (`--upload-pa=…` is --upload-pack), so a long option
    /// after the subcommand that is not one of these, a text option or --file can't be told (fix134 review, HIGH).
    /// None runs a program, carries config, or points git at another repository (no --ext-diff, --textconv,
    /// --recurse-submodules, --gpg-sign, --interactive, --edit, --tool), and none is a prefix of one that does.
    private static let gitSafeLongOptions: Set<String> = [
        // output
        "--oneline", "--stat", "--shortstat", "--numstat", "--dirstat", "--summary", "--name-only", "--name-status", "--patch",
        "--no-patch", "--raw", "--porcelain", "--short", "--long", "--branch", "--graph", "--decorate", "--no-decorate", "--color",
        "--no-color", "--abbrev-commit", "--no-abbrev-commit", "--abbrev", "--no-abbrev", "--abbrev-ref", "--symbolic-full-name",
        "--show-toplevel", "--show-prefix", "--show-cdup", "--git-dir", "--git-common-dir", "--is-inside-work-tree",
        "--is-bare-repository", "--verify", "--quiet", "--verbose", "--null", "--date", "--relative-date", "--line-porcelain",
        "--show-email", "--full-name", "--word-diff", "--color-words", "--unified", "--minimal", "--histogram", "--patience",
        "--ignore-all-space", "--ignore-space-change", "--ignore-blank-lines", "--find-renames", "--no-renames", "--relative",
        "--exit-code", "--check", "--full-index", "--binary", "--no-prefix", "--stdout", "--human-readable",
        // revisions, refs and files
        "--all", "--branches", "--tags", "--remotes", "--since", "--until", "--after", "--before", "--max-count", "--skip",
        "--reverse", "--first-parent", "--merges", "--no-merges", "--follow", "--left-right", "--topo-order", "--date-order",
        "--ancestry-path", "--count", "--diff-filter", "--cached", "--staged", "--merge-base", "--merged", "--no-merged",
        "--contains", "--no-contains", "--points-at", "--sort", "--list", "--show-current", "--others", "--exclude-standard",
        "--modified", "--deleted", "--ignored", "--untracked-files", "--error-unmatch", "--stage", "--unmerged", "--directory",
        "--full-tree", "--heads", "--refs", "--always", "--dirty", "--exact-match", "--numbered", "--email", "--batch",
        "--batch-check",
        // git grep
        "--line-number", "--ignore-case", "--word-regexp", "--files-with-matches", "--files-without-match", "--extended-regexp",
        "--fixed-strings", "--basic-regexp", "--invert-match", "--heading", "--break", "--untracked", "--all-match", "--and", "--or",
        "--not", "--max-depth",
        // changes to the work tree, the index and refs
        "--amend", "--no-edit", "--allow-empty", "--allow-empty-message", "--signoff", "--no-verify", "--dry-run", "--update",
        "--intent-to-add", "--force", "--force-with-lease", "--hard", "--soft", "--mixed", "--keep", "--merge", "--source",
        "--worktree", "--create", "--detach", "--theirs", "--ours", "--track", "--no-track", "--orphan", "--include-untracked",
        "--keep-index", "--index", "--delete", "--annotate", "--set-upstream", "--prune", "--rebase", "--no-rebase", "--ff-only",
        "--no-ff", "--ff", "--squash", "--abort", "--continue", "--no-commit", "--onto", "--autosquash", "--depth",
        "--single-branch", "--no-checkout", "--no-tags", "--follow-tags", "--mainline", "--3way", "--aggressive", "--auto", "--full",
    ]

    /// A short option after git's subcommand that may run a program: -x (rebase's and difftool's command) or -O (grep's
    /// pager), alone, with the value attached (-x'make test', -Oless) or anywhere in a cluster (-ix, -eO…, -mO…). Fail
    /// closed: any cluster holding x or O counts, even where that letter is another option's value (`git grep -ex`
    /// stops once more; fix134 review).
    private static func gitShortRuns(_ option: String) -> Bool {
        guard option.hasPrefix("-"), !option.hasPrefix("--"), option.count > 1 else { return false }
        return option.dropFirst().contains { $0 == "x" || $0 == "O" }
    }

    /// A long option after git's subcommand that can't be told: not spelled in full from gitSafeLongOptions, the text
    /// options or --file (`--` itself ends the options and is none).
    private static func gitUnsure(_ option: String) -> Bool {
        guard option.hasPrefix("--"), option != "--" else { return false }
        let name = String(option.split(separator: "=", maxSplits: 1).first ?? "")
        return !gitSafeLongOptions.contains(name) && !gitTextOptions.contains(name) && name != "--file"
    }
    /// Config keys that only change how output looks or who commits. Any other key may name a program git runs
    /// (core.pager, core.sshCommand, core.fsmonitor, diff.external, alias.*, a filter's or driver's command…).
    private static let gitPlainKeys: Set<String> = [
        "core.quotepath", "core.abbrev", "core.autocrlf", "core.safecrlf", "core.filemode", "core.ignorecase", "core.longpaths",
        "diff.noprefix", "diff.renames", "diff.algorithm", "diff.colormoved", "log.date", "log.decorate", "log.showsignature", "pull.rebase",
        "push.default", "merge.conflictstyle", "safe.directory", "commit.gpgsign", "tag.gpgsign", "status.showuntrackedfiles", "column.ui",
        "gc.auto", "maintenance.auto", "init.defaultbranch", "user.name", "user.email",
    ]

    /// A -c or --config value (key=value): a value holding a shell character, or one starting with ! (an alias), runs
    /// as a line; otherwise a key that may name a program can't be told.
    private static func gitConfig(_ text: String, expands: Bool, plan: inout SecretPlan) -> SecretRole {
        let parts = text.split(separator: "=", maxSplits: 1).map(String.init)
        let key = (parts.first ?? "").lowercased(), value = parts.count == 2 ? parts[1] : ""
        let line = value.hasPrefix("!") ? String(value.dropFirst()) : value
        if expands { plan.unsure = true }
        if value.hasPrefix("!") || line.unicodeScalars.contains(where: lineScalars.contains) {
            plan.lines.append((line, expands))
            return .run
        }
        if !gitPlainKeys.contains(key), !["color.", "advice.", "i18n."].contains(where: key.hasPrefix) { plan.unsure = true }
        return .assignment
    }

    /// git: -c's values (gitConfig); -C is its folder; --git-dir, --work-tree and --exec-path point it at config or
    /// programs elsewhere (unsure). The data commands' words are data and a message is text; -c and --config on them are
    /// config values too, and the options that run a command can't be told. Any other command keeps the older rule
    /// (and after -C, a command not known may be the other repository's alias: unsure). On every subcommand, a long
    /// option not spelled in full from gitSafeLongOptions can't be told (git reads unambiguous prefixes).
    private static func readGit(_ words: [ShellWord], at program: Int, plan: inout SecretPlan) {
        var index = program + 1
        while index < words.count {
            let option = words[index].text
            guard option.hasPrefix("-") else { break }
            switch option {
            case "-C":
                guard index + 1 < words.count else { plan.unsure = true; return }
                plan.folder = index + 1; plan.roles[index + 1] = .value; index += 2
            case "-c":
                guard index + 1 < words.count else { plan.unsure = true; return }
                plan.roles[index + 1] = gitConfig(words[index + 1].text, expands: words[index + 1].expands, plan: &plan)
                index += 2
            case "--namespace", "--super-prefix", "--list-cmds":
                plan.roles[index + 1] = .value; index += 2
            case _ where ["--git-dir", "--work-tree", "--exec-path", "--config-env"].contains(where: { option == $0 || option.hasPrefix($0 + "=") }):
                plan.unsure = true
                index += option.contains("=") || option == "--exec-path" ? 1 : 2
            case "-p", "-P", "--paginate", "--no-pager", "--bare", "--no-replace-objects", "--literal-pathspecs", "--glob-pathspecs",
                 "--noglob-pathspecs", "--icase-pathspecs", "--no-optional-locks", "--no-advice", "--version", "--help":
                index += 1
            default:
                plan.unsure = true; index += 1
            }
        }
        guard index < words.count else { return }
        plan.gitCommand = index
        let command = words[index].text
        guard gitDataCommands.contains(command) else {
            if plan.folder != nil { plan.unsure = true }
            // A long option git may read as an abbreviation of one that runs something (difftool --extc=…), and a short
            // one that runs a program (difftool -x, rebase -x'…').
            for word in words[(index + 1)...] {
                if word.text == "--" { break }
                if gitUnsure(word.text) || gitShortRuns(word.text) { plan.unsure = true }
            }
            return
        }
        plan.dataArguments = true
        index += 1
        while index < words.count {
            let option = words[index].text
            // After `--` every word is a path.
            if option == "--" { break }
            // -x / -O in any form may run a program (the separate-value forms are read as lines below too).
            if gitShortRuns(option) { plan.unsure = true }
            let name = String(option.split(separator: "=", maxSplits: 1).first ?? "")
            let next = index + 1 < words.count ? index + 1 : nil
            if name == "-c" || name == "--config" {
                // clone -c key=value (log's -c alone is a flag: no "=" after it).
                if option.contains("=") {
                    plan.roles[index] = .run
                    _ = gitConfig(String(option.dropFirst(name.count + 1)), expands: words[index].expands, plan: &plan)
                } else if let next, words[next].text.contains("=") {
                    plan.roles[next] = gitConfig(words[next].text, expands: words[next].expands, plan: &plan)
                    index += 1
                } else if name == "--config" {
                    plan.unsure = true
                }
            } else if gitRunningOptions.contains(name) || (name == "-u" && ["fetch", "clone", "ls-remote", "pull"].contains(command))
                        || (["-x"].contains(name) && command == "rebase") {
                plan.unsure = true
                if option.contains("=") {
                    plan.roles[index] = .run
                    plan.lines.append((valueAfterEquals(option), words[index].expands))
                } else if let next, name != "-O" {
                    plan.roles[next] = .run
                    plan.lines.append((words[next].text, words[next].expands))
                    index += 1
                }
            } else if gitTextOptions.contains(option) || (option.hasPrefix("-") && !option.hasPrefix("--") && option.hasSuffix("m")) {
                if let next { plan.roles[next] = .text; index += 1 }
            } else if option == "-F" || option == "--file" {
                if let next { plan.roles[next] = .file; index += 1 }
            } else if gitUnsure(option) {
                // Any other long option not spelled in full from the safe list (`--upload-pa=…`, `--conf=…`, `--exe …`).
                plan.unsure = true
            }
            index += 1
        }
    }

    /// ssh: its options, its host, then the remote command (its words joined, as the remote shell reads them) as a
    /// line; -o ProxyCommand and the like run locally as lines.
    private static func readSsh(_ words: [ShellWord], at program: Int, plan: inout SecretPlan) {
        let flags = Set("46AaCfGgKkMNnqsTtVvXxYy"), values = Set("BbcDEeFIiJLlmOopQRSWw")
        var index = program + 1
        while index < words.count {
            let option = words[index].text
            if option == "--" { index += 1; break }
            guard option.hasPrefix("-"), option.count > 1 else { break }
            let letters = Array(option.dropFirst())
            var consumed = false
            for (position, letter) in letters.enumerated() {
                if flags.contains(letter) { continue }
                guard values.contains(letter) else { plan.unsure = true; break }
                let rest = position + 1 < letters.count ? String(letters[(position + 1)...]) : nil
                let value = rest ?? (index + 1 < words.count ? words[index + 1].text : nil)
                if rest == nil { if index + 1 < words.count { plan.roles[index + 1] = .value; consumed = true } else { plan.unsure = true } }
                if letter == "o", let value { sshOption(value, plan: &plan) }
                break
            }
            index += consumed ? 2 : 1
        }
        guard index < words.count else { return }
        plan.roles[index] = .value
        let remote = Array((index + 1)..<words.count)
        guard !remote.isEmpty else { return }
        for position in remote { plan.roles[position] = .run }
        plan.lines.append((remote.map { words[$0].text }.joined(separator: " "), remote.contains { words[$0].expands }))
    }

    /// An -o option of ssh: the ones that run a command locally run it as a line; any other value with a shell
    /// character in it can't be told.
    private static func sshOption(_ value: String, plan: inout SecretPlan) {
        let split = value.firstIndex { $0 == "=" || $0 == " " || $0 == "\t" }
        let key = split.map { String(value[..<$0]) } ?? value
        let setting = split.map { String(value[value.index(after: $0)...]).trimmingCharacters(in: .whitespaces) } ?? ""
        if ["proxycommand", "localcommand", "knownhostscommand", "remotecommand"].contains(key.lowercased()) {
            plan.lines.append((setting, false))
        } else if setting.unicodeScalars.contains(where: lineScalars.contains) {
            plan.unsure = true
        }
    }
}
