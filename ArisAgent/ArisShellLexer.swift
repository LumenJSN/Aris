//
//  ArisShellLexer.swift
//  aris-agent
//
//  A shell line read the way the shell reads it, for ArisRiskPolicy+Secrets: quotes and backslash escapes taken off,
//  $HOME and ~ expanded, words split into simple commands at ; && || | & and line breaks, redirections marked, a
//  command fed by a pipe marked, and a here-document's text kept with its command. What it doesn't read the way the
//  shell will ($(…), `…`, here-strings, subshells…) makes it give up (nil), and the caller fails closed. Pure (tested).
//

import Foundation

extension ArisRiskPolicy {
    /// One word of a shell line, its quotes and escapes taken off as the shell does them.
    struct ShellWord {
        var text = ""
        /// A variable other than $HOME, or ~user: what the shell makes of it can't be told here.
        var expands = false
        /// An unquoted *, ? or [.
        var glob = false
        /// An unquoted brace that can expand ({a,b}, {1..3}); `{}` alone (find -exec) is no brace.
        var brace = false
        /// Some of it was quoted or escaped.
        var quoted = false
        /// Written after a redirection (<, >, >>…): a file the shell opens.
        var redirected = false
        /// Written after < (or <>): the file is the command's input.
        var input = false
    }

    /// A here-document: the text a command reads as its input.
    struct ShellHeredoc {
        var text: String
        /// Its delimiter was unquoted and the text holds $ or `: the shell expands (and may run) parts of it.
        var expands: Bool
    }

    /// One simple command of a line.
    struct ShellCommand {
        var words: [ShellWord] = []
        /// Its input is the output of the command before it (`|`).
        var piped = false
        /// Its here-documents, in order (the last is its input).
        var heredocs: [ShellHeredoc] = []
    }

    /// A line as simple commands in order, each its words; nil when it holds what this doesn't read the way the shell
    /// will: an unbalanced quote, an unclosed here-document or a here-string, $(…), $((…)), `…`, <(…) or >(…), a
    /// subshell, $'…', $"…", or a line that ends in a backslash.
    static func shellCommands(_ line: String, home: String) -> [[ShellWord]]? {
        shellLine(line, home: home)?.map(\.words)
    }

    /// `shellCommands` with each command's pipe mark and here-documents.
    static func shellLine(_ line: String, home: String) -> [ShellCommand]? {
        var lexer = ShellLexer(scalars: Array(line.unicodeScalars), home: home)
        return lexer.lex()
    }
}

/// The lexer behind `ArisRiskPolicy.shellLine`.
private struct ShellLexer {
    /// A here-document whose text starts after the current line.
    struct Pending {
        let command: Int
        let delimiter: String
        let stripTabs: Bool
        let quoted: Bool
    }

    let scalars: [Unicode.Scalar]
    let home: String
    var index = 0
    var commands: [ArisRiskPolicy.ShellCommand] = [ArisRiskPolicy.ShellCommand()]
    var word = ArisRiskPolicy.ShellWord()
    var inWord = false
    var redirectNext = false
    var inputNext = false
    var unquotedBrace = false
    var pending: [Pending] = []

    init(scalars: [Unicode.Scalar], home: String) {
        self.scalars = scalars
        self.home = home
    }

    private func at(_ offset: Int) -> Unicode.Scalar? {
        index + offset < scalars.count ? scalars[index + offset] : nil
    }

    private static func isBreak(_ scalar: Unicode.Scalar) -> Bool { ArisCommandPolicy.isLineBreak(scalar) }

    private mutating func add(_ scalar: Unicode.Scalar) {
        inWord = true
        word.text.unicodeScalars.append(scalar)
    }

    private mutating func add(_ text: String) {
        inWord = true
        word.text += text
    }

    private mutating func endWord() {
        if inWord {
            word.redirected = redirectNext
            word.input = redirectNext && inputNext
            word.brace = unquotedBrace && word.text != "{}"
            commands[commands.count - 1].words.append(word)
            redirectNext = false
            inputNext = false
        }
        word = ArisRiskPolicy.ShellWord()
        inWord = false
        unquotedBrace = false
    }

    private mutating func endCommand(piped: Bool = false) {
        endWord()
        if let last = commands.last, !last.words.isEmpty || !last.heredocs.isEmpty { commands.append(ArisRiskPolicy.ShellCommand()) }
        if piped { commands[commands.count - 1].piped = true }
    }

    mutating func lex() -> [ArisRiskPolicy.ShellCommand]? {
        while let scalar = at(0) {
            switch scalar {
            case " ", "\t":
                endWord(); index += 1
            case _ where Self.isBreak(scalar):
                endCommand(); index += 1
                guard readHeredocs() else { return nil }
            case "#" where !inWord:
                while let next = at(0), !Self.isBreak(next) { index += 1 }
            case ";":
                endCommand(); index += 1
            case "&":
                if at(1) == ">" {
                    endWord(); index += 2
                    if at(0) == ">" { index += 1 }
                    redirectNext = true
                    inputNext = false
                } else {
                    endCommand(); index += at(1) == "&" ? 2 : 1
                }
            case "|":
                let logical = at(1) == "|"
                endCommand(piped: !logical); index += (logical || at(1) == "&") ? 2 : 1
            case "(", ")":
                return nil
            case "<", ">":
                guard redirect(scalar) else { return nil }
            case "'":
                guard singleQuoted() else { return nil }
            case "\"":
                guard doubleQuoted() else { return nil }
            case "\\":
                guard let next = at(1) else { return nil }
                if Self.isBreak(next) { index += 2; continue }
                word.quoted = true; add(next); index += 2
            case "`":
                return nil
            case "$":
                guard dollar(quoted: false) else { return nil }
            case "~" where !inWord:
                tilde()
            case "*", "?", "[":
                word.glob = true; add(scalar); index += 1
            case "{":
                unquotedBrace = true; add(scalar); index += 1
            default:
                add(scalar); index += 1
            }
        }
        endWord()
        // A here-document whose text never came (no line after it) is not read here.
        guard pending.isEmpty else { return nil }
        return commands.filter { !$0.words.isEmpty }
    }

    /// <, >, >>, >|, <>, n>, >&n, <&n, >&- (a duplicated descriptor is no file), and a here-document's start (<<, <<-);
    /// a here-string, process substitution, or a here-document for another descriptor (3<<EOF: not the program's
    /// input, fix134 review) is not read here.
    private mutating func redirect(_ scalar: Unicode.Scalar) -> Bool {
        var descriptor = false
        if inWord, !word.quoted, !word.text.isEmpty, word.text.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) {
            word = ArisRiskPolicy.ShellWord(); inWord = false; unquotedBrace = false
            descriptor = true
        } else {
            endWord()
        }
        if scalar == "<", at(1) == "<" { return at(2) == "<" || descriptor ? false : heredocStart() }
        if at(1) == "(" { return false }
        index += 1
        if scalar == ">", at(0) == ">" || at(0) == "|" { index += 1 } else if scalar == "<", at(0) == ">" { index += 1 }
        if at(0) == "&" {
            var end = index + 1
            while end < scalars.count, ("0"..."9").contains(scalars[end]) { end += 1 }
            if end < scalars.count, scalars[end] == "-" { end += 1 }
            if end > index + 1 { index = end; return true }
            index += 1
        }
        redirectNext = true
        inputNext = scalar == "<"
        return true
    }

    /// << or <<- and its delimiter (quoted in whole or part: the text is taken as it is); a delimiter with $ or ` in
    /// it, or none, is not read here. The text is read after the line ends (`readHeredocs`).
    private mutating func heredocStart() -> Bool {
        index += 2
        var stripTabs = false
        if at(0) == "-" { stripTabs = true; index += 1 }
        while at(0) == " " || at(0) == "\t" { index += 1 }
        var delimiter = "", quoted = false
        while let scalar = at(0), scalar != " ", scalar != "\t", !Self.isBreak(scalar), !";&|<>()".unicodeScalars.contains(scalar) {
            switch scalar {
            case "'", "\"":
                quoted = true; index += 1
                while let next = at(0), next != scalar {
                    if scalar == "\"", next == "$" || next == "`" || next == "\\" { return false }
                    delimiter.unicodeScalars.append(next); index += 1
                }
                guard at(0) == scalar else { return false }
                index += 1
            case "\\":
                guard let next = at(1), !Self.isBreak(next) else { return false }
                quoted = true; delimiter.unicodeScalars.append(next); index += 2
            case "$", "`":
                return false
            default:
                delimiter.unicodeScalars.append(scalar); index += 1
            }
        }
        guard !delimiter.isEmpty, !delimiter.unicodeScalars.contains(where: Self.isBreak) else { return false }
        pending.append(Pending(command: commands.count - 1, delimiter: delimiter, stripTabs: stripTabs, quoted: quoted))
        return true
    }

    /// The text of each here-document started on the line just ended, up to its delimiter's own line.
    private mutating func readHeredocs() -> Bool {
        for document in pending {
            var text = "", closed = false
            while index < scalars.count {
                var end = index
                while end < scalars.count, !Self.isBreak(scalars[end]) { end += 1 }
                var line = String(String.UnicodeScalarView(scalars[index..<end]))
                if document.stripTabs { line = String(line.drop { $0 == "\t" }) }
                index = min(end + 1, scalars.count)
                if line == document.delimiter { closed = true; break }
                text += line + "\n"
            }
            guard closed else { return false }
            let expands = !document.quoted && text.unicodeScalars.contains { $0 == "$" || $0 == "`" }
            commands[document.command].heredocs.append(ArisRiskPolicy.ShellHeredoc(text: text, expands: expands))
        }
        pending = []
        return true
    }

    private mutating func singleQuoted() -> Bool {
        word.quoted = true; inWord = true; index += 1
        while let scalar = at(0) {
            index += 1
            if scalar == "'" { return true }
            add(scalar)
        }
        return false
    }

    private mutating func doubleQuoted() -> Bool {
        word.quoted = true; inWord = true; index += 1
        while let scalar = at(0) {
            switch scalar {
            case "\"":
                index += 1; return true
            case "\\":
                guard let next = at(1) else { return false }
                if ["$", "`", "\"", "\\"].contains(next) { add(next); index += 2 }
                else if Self.isBreak(next) { index += 2 }
                else { add(scalar); index += 1 }
            case "`":
                return false
            case "$":
                guard dollar(quoted: true) else { return false }
            default:
                add(scalar); index += 1
            }
        }
        return false
    }

    /// $HOME and ${HOME} become the home folder; any other variable marks the word; $(…), $((…)), $'…' and $"…" are not
    /// read here; a lone $ is itself.
    private mutating func dollar(quoted: Bool) -> Bool {
        inWord = true
        guard let next = at(1) else { add("$"); index += 1; return true }
        switch next {
        case "(":
            return false
        case "'", "\"":
            if quoted { add("$"); index += 1; return true }
            return false
        case "{":
            var end = index + 2
            while end < scalars.count, scalars[end] != "}" { end += 1 }
            guard end < scalars.count else { return false }
            let name = String(String.UnicodeScalarView(scalars[(index + 2)..<end]))
            if name == "HOME" { add(home) } else { word.expands = true; add("${" + name + "}") }
            index = end + 1
        case _ where next == "_" || next.properties.isAlphabetic && next.isASCII:
            var end = index + 1
            while end < scalars.count, scalars[end] == "_" || scalars[end].isASCII && (scalars[end].properties.isAlphabetic || ("0"..."9").contains(scalars[end])) { end += 1 }
            let name = String(String.UnicodeScalarView(scalars[(index + 1)..<end]))
            if name == "HOME" { add(home) } else { word.expands = true; add("$" + name) }
            index = end
        case _ where ("0"..."9").contains(next) || "?#@*!-$".unicodeScalars.contains(next):
            word.expands = true; add("$"); add(next); index += 2
        default:
            add("$"); index += 1
        }
        return true
    }

    /// ~ and ~/… at a word's start are the home folder; ~user, ~+ and ~- can't be told here.
    private mutating func tilde() {
        let next = at(1)
        if next == nil || next == "/" || next == " " || next == "\t" || next.map(Self.isBreak) == true
            || [";", "&", "|", "<", ">"].contains(next!) {
            add(home)
        } else {
            word.expands = true; add("~")
        }
        index += 1
    }
}
