//
//  ArisAnswerJoin.swift
//  Shared/Core (aris-agent, tests)
//
//  Where one round of an answer meets the next. A brain that calls a tool answers in rounds: "검색해 드릴게요." before
//  the call, "검색이 지금 되지 않네요." after it. Each round streams to the app as it comes and the app joins the pieces,
//  so the two sentences met with nothing between them (VM soak 2026-11-27: "…검색해 드릴게요.검색이 지금 되지 않네요.").
//  Only the seam between rounds is looked at: inside a round the pieces are the model's own text, cut anywhere, mid-word
//  too, and are never changed. Pure.
//

import Foundation

enum ArisAnswerJoin {
    /// What goes between the answer streamed so far (`before`) and a later round's first text (`next`):
    /// - nothing when either side already has whitespace there, inside an open code block, or when no sentence ended
    ///   (a word or a number is never split);
    /// - a line break when the next round opens a block of its own (code, a heading, a list, a quote, a table), so it
    ///   starts on its own line;
    /// - a space when a sentence ended (. ! ? … and their full-width forms, maybe inside a closing quote or bracket).
    static func separator(before: String, next: String) -> String {
        guard let last = before.last, let first = next.first, !last.isWhitespace, !first.isWhitespace else { return "" }
        if openFences(before) { return "" }
        guard endsSentence(before) else { return "" }
        // 3.5 cut after its point: the number goes on as it was.
        if last == ".", first.isNumber, before.dropLast().last?.isNumber == true { return "" }
        if blockMarks.contains(first) { return "\n" }
        return closingMarks.contains(first) ? "" : " "
    }

    /// The text ends a sentence: its last mark (past closing quotes and brackets) ends one.
    static func endsSentence(_ text: String) -> Bool {
        guard let end = text.reversed().first(where: { !closers.contains($0) }) else { return false }
        return enders.contains(end)
    }

    /// An odd number of ``` fences so far: the text is inside a code block.
    static func openFences(_ text: String) -> Bool {
        text.components(separatedBy: "```").count % 2 == 0
    }

    private static let enders: Set<Character> = [".", "!", "?", "…", "。", "！", "？", "．"]
    private static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "」", "』", "）", "》", "〉"]
    /// What a block of its own begins with.
    private static let blockMarks: Set<Character> = ["`", "#", "-", "*", "+", ">", "|"]
    /// What never starts after a space.
    private static let closingMarks: Set<Character> = [".", ",", "!", "?", ":", ";", ")", "]", "…", "。", "，", "、"]
}
