//
//  ArisShellLexer.swift
//  aris-agent
//
//  A shell line read the way the shell reads it, for ArisRiskPolicy+Secrets: quotes and backslash escapes taken off,
//  $HOME and ~ expanded, words split into simple commands at ; && || | & and line breaks, redirections marked. What it
//  doesn't read the way the shell will ($(…), `…`, heredocs, subshells…) makes it give up (nil), and the caller fails
//  closed. Pure (tested).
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
    }

    /// A line as simple commands in order, each its words; nil when it holds what this doesn't read the way the shell
    /// will: an unbalanced quote, a heredoc or here-string, $(…), $((…)), `…`, <(…) or >(…), a subshell, $'…', $"…", or a
    /// line that ends in a backslash.
    static func shellCommands(_ line: String, home: String) -> [[ShellWord]]? {
        var lexer = ShellLexer(scalars: Array(line.unicodeScalars), home: home)
        return lexer.lex()
    }
}

/// The lexer behind `ArisRiskPolicy.shellCommands`.
private struct ShellLexer {
    let scalars: [Unicode.Scalar]
    let home: String
    var index = 0
    var commands: [[ArisRiskPolicy.ShellWord]] = [[]]
    var word = ArisRiskPolicy.ShellWord()
    var inWord = false
    var redirectNext = false
    var unquotedBrace = false

    init(scalars: [Unicode.Scalar], home: String) {
        self.scalars = scalars
        self.home = home
    }

    private func at(_ offset: Int) -> Unicode.Scalar? {
        index + offset < scalars.count ? scalars[index + offset] : nil
    }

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
            word.brace = unquotedBrace && word.text != "{}"
            commands[commands.count - 1].append(word)
            redirectNext = false
        }
        word = ArisRiskPolicy.ShellWord()
        inWord = false
        unquotedBrace = false
    }

    private mutating func endCommand() {
        endWord()
        if !(commands.last?.isEmpty ?? true) { commands.append([]) }
    }

    mutating func lex() -> [[ArisRiskPolicy.ShellWord]]? {
        while let scalar = at(0) {
            switch scalar {
            case " ", "\t":
                endWord(); index += 1
            case _ where ArisCommandPolicy.isLineBreak(scalar):
                endCommand(); index += 1
            case "#" where !inWord:
                while let next = at(0), !ArisCommandPolicy.isLineBreak(next) { index += 1 }
            case ";":
                endCommand(); index += 1
            case "&":
                if at(1) == ">" {
                    endWord(); index += 2
                    if at(0) == ">" { index += 1 }
                    redirectNext = true
                } else {
                    endCommand(); index += at(1) == "&" ? 2 : 1
                }
            case "|":
                endCommand(); index += (at(1) == "|" || at(1) == "&") ? 2 : 1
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
                if ArisCommandPolicy.isLineBreak(next) { index += 2; continue }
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
        return commands.filter { !$0.isEmpty }
    }

    /// <, >, >>, >|, <>, n>, >&n, <&n, >&- (a duplicated descriptor is no file); a heredoc, here-string or process
    /// substitution is not read here.
    private mutating func redirect(_ scalar: Unicode.Scalar) -> Bool {
        if inWord, !word.quoted, !word.text.isEmpty, word.text.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) {
            word = ArisRiskPolicy.ShellWord(); inWord = false; unquotedBrace = false
        } else {
            endWord()
        }
        if scalar == "<", at(1) == "<" { return false }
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
                else if ArisCommandPolicy.isLineBreak(next) { index += 2 }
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
        if next == nil || next == "/" || next == " " || next == "\t" || next.map(ArisCommandPolicy.isLineBreak) == true
            || [";", "&", "|", "<", ">"].contains(next!) {
            add(home)
        } else {
            word.expands = true; add("~")
        }
        index += 1
    }
}
