//
//  ArisRiskPolicy+SecretCode.swift
//  aris-agent
//
//  Program text a command runs (python -c, perl -e, ruby -e, node -e, osascript -e, php -r, lua -e, swift's input;
//  sed's and awk's programs), for the secret check (ArisRiskPolicy+Secrets). Text that plainly names a secret is a
//  secret read; any other is a possible one. No reading of a language can tell what it reaches (the fix134 reviews hid
//  code from tokenizers in comments, computed names and bracket expressions), so none is tried. The one exception is a
//  few whole sed and awk programs, matched as whole strings, that only print or edit the lines they are given
//  (sedAllowed, awkAllowed: lead's rule after review round 3). Pure (tested).
//

import Foundation

extension ArisRiskPolicy {
    /// What program text that isn't one of the allowed whole forms reaches: a secret when it plainly names one, or reads
    /// the environment or the keychain (os.environ, process.env, %ENV…: ArisRiskPolicy+SecretDumps).
    static func codeRead(_ text: String, expands: Bool, language: SecretLanguage, home: String) -> SecretRead {
        rawWordsReachSecret(text, home: home) || codeDumps(text) ? .secret : .possible
    }

    /// Whether `pattern` matches the whole of `text` (no line break left over at its end either).
    private static func wholeMatch(_ text: String, _ pattern: String) -> Bool {
        text.range(of: "^(?:" + pattern + ")$", options: .regularExpression) == text.startIndex..<text.endIndex
    }

    /// A sed program that only prints or edits lines, as a whole: with -n, `N[,M|,$]p` or `$p`; `N[,M]d`; or one
    /// `s` command whose pattern and replacement hold no backslash, bracket, line break or second delimiter, with
    /// flags g, i, p or a number only (never e or w).
    static func sedAllowed(_ script: String, quiet: Bool) -> Bool {
        if quiet, wholeMatch(script, #"[0-9]+(,[0-9]+|,\$)?p|\$p"#) { return true }
        if wholeMatch(script, #"[0-9]+(,[0-9]+)?d"#) { return true }
        let scalars = Array(script.unicodeScalars)
        guard scalars.count >= 4, scalars[0] == "s" else { return false }
        let delimiter = scalars[1]
        guard delimiter != "\\", !ArisCommandPolicy.isLineBreak(delimiter) else { return false }
        let parts = scalars.dropFirst(2).split(separator: delimiter, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        let plain = parts[0...1].allSatisfy { part in !part.contains { $0 == "\\" || $0 == "[" || ArisCommandPolicy.isLineBreak($0) } }
        return plain && parts[2].allSatisfy { "gip0123456789".unicodeScalars.contains($0) }
    }

    /// An awk program that only prints fields of the lines it is given, as a whole: `{print}` or `{print $1, $3}`.
    static func awkAllowed(_ program: String) -> Bool {
        wholeMatch(program, #"\{[ \t]*print([ \t]+\$[0-9]+([ \t]*,[ \t]*\$[0-9]+)*)?[ \t]*;?[ \t]*\}"#)
    }
}
