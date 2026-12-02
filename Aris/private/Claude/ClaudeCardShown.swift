//
//  ClaudeCardShown.swift
//  Aris
//
//  What a Claude Code tool card shows of the request its Allow approves, and whether that is all of it (security
//  review 2026-11-29, finding 1). Allow answers `behavior: allow` for the request's whole input, so the card must show
//  the whole input: the command or address whole, every line of an edit, every edit of a MultiEdit. The card used to
//  show the first 240 characters, the first 8 lines and the first edit, and Allow approved the rest unseen.
//
//  The card shows what it showed before, now whole: the summary field (command, file, address…) or the edit's diff. A
//  request with anything else in it that matters (a field the card doesn't show, a file in a place its name doesn't
//  say, text that can't be read as it is, more than the card can hold) is not complete: the card then offers no Allow
//  and no Y, only Deny and Terminal, where Claude Code shows all of it, and it says why.
//  Built from the very input the decision answers, never from a copy cut for display. Foundation only (tested).
//

import Foundation

struct ClaudeCardShown: Equatable {
    /// One line of an edit's diff: "-" removed, "+" added; `edit` is which of a MultiEdit's edits it belongs to.
    struct Row: Equatable {
        let sign: String
        let text: String
        var edit = 0
    }

    enum Body: Equatable {
        case none
        /// The summary field, whole.
        case text(String)
        /// Every line of every edit, the file by its name.
        case diff(file: String, rows: [Row])
    }

    /// Why the card can't show all of the request.
    enum Hidden: Equatable {
        /// More than a card holds (`Limits`): the start is shown, cut, and the card says so.
        case tooLong
        /// A control or hidden format character (a lone carriage return, a direction override, a zero width…).
        case illegible
        /// An argument the card doesn't show, by its name.
        case unshownField(String)
        /// A file whose place the card's file name doesn't say: outside the session's folder, in a hidden folder
        /// (.git, .claude…), or not a plain absolute path.
        case placeNotShown
    }

    let body: Body
    let hidden: Hidden?

    /// The card shows every part of what Allow would approve.
    var complete: Bool { hidden == nil }

    /// The most a card holds: past this the body is cut and the card can't offer Allow.
    enum Limits {
        static let characters = 60_000
        static let rows = 1_000
    }

    /// The fields the card has always shown, in the order it picks the first that is there (the summary).
    static let summaryKeys = ["command", "file_path", "path", "url", "pattern", "description", "prompt"]

    /// Fields a tool's card may leave out because they change nothing about what is run, read, written or sent:
    /// Claude's own description of a command, a time limit, running in the background, the part of a file that is
    /// read, a page's question to the reader model. A sandbox switched off is never one of them.
    static func ignorable(tool: String, key: String, value: Any) -> Bool {
        switch (tool, key) {
        case ("Bash", "description"): return value is String
        case ("Bash", "timeout"), ("Read", "offset"), ("Read", "limit"): return isNumber(value)
        case ("Bash", "run_in_background"): return isBool(value)
        case ("Bash", "dangerouslyDisableSandbox"): return isBool(value) && (value as? Bool) == false
        case ("Read", "pages"): return value is String
        case ("WebFetch", "prompt"): return value is String
        default: return false
        }
    }

    // MARK: - Making it

    /// What the card for `tool` with `input` shows; `cwd` is the session's folder (the card's header names it).
    static func make(tool: String, input: [String: Any], cwd: String) -> ClaudeCardShown {
        if ["Edit", "MultiEdit", "Write"].contains(tool), let path = input["file_path"] as? String {
            return edit(tool: tool, path: path, input: input, cwd: cwd)
        }
        guard !input.isEmpty else { return ClaudeCardShown(body: .none, hidden: nil) }
        guard let key = summaryKeys.first(where: { (input[$0] as? String).map { !$0.isEmpty } ?? false }),
              let summary = input[key] as? String else {
            return ClaudeCardShown(body: .none, hidden: .unshownField(input.keys.sorted().first ?? ""))
        }
        let (shown, cut) = capped(summary, limit: Limits.characters)
        if cut { return ClaudeCardShown(body: .text(shown), hidden: .tooLong) }
        if !legible(summary) { return ClaudeCardShown(body: .text(summary), hidden: .illegible) }
        let unshown = input.keys.sorted().first { $0 != key && !ignorable(tool: tool, key: $0, value: input[$0] as Any) }
        return ClaudeCardShown(body: .text(summary), hidden: unshown.map { .unshownField($0) })
    }

    /// An Edit, MultiEdit or Write: every line of every edit, as the diff shows it.
    private static func edit(tool: String, path: String, input: [String: Any], cwd: String) -> ClaudeCardShown {
        let file = (path as NSString).lastPathComponent
        var pieces: [(old: Any?, new: Any?)] = []
        var allowed: Set<String> = ["file_path"]
        switch tool {
        case "Edit":
            pieces = [(input["old_string"], input["new_string"])]
            allowed.formUnion(["old_string", "new_string"])
            if let all = input["replace_all"], !isBool(all) { return ClaudeCardShown(body: .none, hidden: .unshownField("replace_all")) }
            allowed.insert("replace_all")
        case "MultiEdit":
            guard let edits = input["edits"] as? [[String: Any]], !edits.isEmpty else {
                return ClaudeCardShown(body: .none, hidden: .unshownField("edits"))
            }
            for one in edits {
                if let extra = one.keys.sorted().first(where: { !["old_string", "new_string", "replace_all"].contains($0) }) {
                    return ClaudeCardShown(body: .none, hidden: .unshownField("edits.\(extra)"))
                }
                if let all = one["replace_all"], !isBool(all) { return ClaudeCardShown(body: .none, hidden: .unshownField("edits.replace_all")) }
                pieces.append((one["old_string"], one["new_string"]))
            }
            allowed.insert("edits")
        default:
            pieces = [(nil, input["content"])]
            allowed.insert("content")
        }
        var rows: [Row] = []
        var characters = 0
        var hidden: Hidden?
        for (index, piece) in pieces.enumerated() {
            for (sign, value) in [("-", piece.old), ("+", piece.new)] {
                guard let value else {
                    // A Write has no old text; an edit's missing side is a field the card can't show.
                    if tool == "Write", sign == "-" { continue }
                    return ClaudeCardShown(body: .none, hidden: .unshownField(sign == "-" ? "old_string" : "new_string"))
                }
                guard let text = value as? String else {
                    return ClaudeCardShown(body: .none, hidden: .unshownField(sign == "-" ? "old_string" : "new_string"))
                }
                if hidden == nil, !legible(text) { hidden = .illegible }
                for line in lines(text) {
                    guard rows.count < Limits.rows, characters + line.count <= Limits.characters else {
                        return ClaudeCardShown(body: .diff(file: file, rows: rows), hidden: .tooLong)
                    }
                    characters += line.count
                    rows.append(Row(sign: sign, text: line, edit: index))
                }
            }
        }
        if hidden == nil, !legible(file) { hidden = .illegible }
        if hidden == nil, let extra = input.keys.sorted().first(where: { !allowed.contains($0) }) { hidden = .unshownField(extra) }
        if hidden == nil, !placeShown(path, cwd: cwd) { hidden = .placeNotShown }
        return ClaudeCardShown(body: .diff(file: file, rows: rows), hidden: hidden)
    }

    /// A text's lines as the diff shows them ("" has none; a line's CR before its LF is the line break's).
    static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    }

    /// Whether a file's name on the card, under the session's folder in its header, says where it is: an absolute
    /// path inside the session's folder, with no ".." and no hidden folder (.git/hooks, .claude…) on the way.
    static func placeShown(_ path: String, cwd: String) -> Bool {
        guard path.hasPrefix("/"), !cwd.isEmpty, cwd.hasPrefix("/") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.contains(".."), !parts.contains(".") else { return false }
        let folder = cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd
        guard path.hasPrefix(folder + "/") else { return false }
        let inside = path.dropFirst(folder.count + 1).split(separator: "/", omittingEmptySubsequences: true)
        return !inside.dropLast().contains { $0.hasPrefix(".") }
    }

    /// No control character but line breaks (a CR only as part of CRLF) and tabs, no hidden format character (a
    /// direction override, a zero width), no line or paragraph separator, nothing unassigned or private.
    static func legible(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        for (index, scalar) in scalars.enumerated() {
            if scalar == "\n" || scalar == "\t" { continue }
            if scalar == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" { continue }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: return false
            default: continue
            }
        }
        return true
    }

    /// The text up to `limit` characters, and whether it was cut.
    static func capped(_ text: String, limit: Int) -> (String, Bool) {
        text.count > limit ? (String(text.prefix(limit)), true) : (text, false)
    }

    private static func isBool(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func isNumber(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) != CFBooleanGetTypeID()
    }
}
