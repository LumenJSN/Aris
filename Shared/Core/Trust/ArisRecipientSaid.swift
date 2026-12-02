//
//  ArisRecipientSaid.swift
//  Shared/Core (Aris, aris-agent, tests)
//
//  Picking who a send goes to by voice or key, apart from sending it (jv-recipient). While the card asks for a
//  pick: "첫 번째" / "두 번째로 보내 줘" / "2번" / "the second one" / "number three" / "마지막", a candidate's own name
//  ("이민지", "박민지한테"), or a word only one of them has ("회사 민지", "lumen"); while it asks for a confirm: "맞아",
//  "맞아요", "that's right". Keys 1–4 pick too. None of these is a yes: the send stays the card's yes words and Y, and
//  words that pick never send ("두 번째로 보내 줘" only picks). A no or any negation anywhere ("김민지 말고", "not
//  Kim": security review M1), a long sentence, a word several candidates share or an ordinal past the list is no pick. Pure.
//

import Foundation

enum ArisRecipientSaid {
    enum Reading: Equatable {
        case pick(Int)
        case confirm
    }

    /// Longer than this is a sentence, not a pick.
    static let longest = 40
    static let mostWords = 5

    static func read(_ words: String, choice: ArisRecipientChoice) -> Reading? {
        guard !choice.settled else { return nil }
        let text = clean(words)
        guard !text.isEmpty, text.count <= longest, text.split(separator: " ").count <= mostWords,
              !ArisAnswerWords.matches(text, ArisAnswerWords.no), !ArisAnswerWords.matches(text, ArisAnswerWords.negation) else { return nil }
        if choice.needsConfirm { return confirms(text) ? .confirm : nil }
        guard choice.needsPick else { return nil }
        if let index = ordinal(text, count: choice.candidates.count) {
            return choice.candidates.indices.contains(index) ? .pick(index) : nil
        }
        return named(text, choice: choice).map(Reading.pick)
    }

    /// Key 1–4 while a pick is asked: that candidate, when there is one.
    static func key(_ digit: Int, choice: ArisRecipientChoice) -> Int? {
        guard choice.needsPick, !choice.settled, (1...ArisRecipientResolver.most).contains(digit), digit <= choice.candidates.count else { return nil }
        return digit - 1
    }

    /// Lowercased, curly apostrophes straight, end marks and commas off, spaces single.
    static func clean(_ words: String) -> String {
        let straight = words.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
        let marks = CharacterSet(charactersIn: ".!?~,。…\"“”")
        let spaced = String(straight.unicodeScalars.map { marks.contains($0) ? " " : Character($0) })
        return spaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: Confirm

    private static let confirmWords = #"^((응|어|네|예)\s*)?(맞아\s*맞아|맞아요?|맞습니다|맞네요?|그\s*사람\s*맞아요?|that'?s\s+(right|them|him|her|correct|the one|it)|correct|right)(\s*(보내\s*(줘|주세요)?|send it|send))?$"#

    static func confirms(_ text: String) -> Bool { ArisAnswerWords.matches(text, confirmWords) }

    // MARK: Ordinals

    /// What may follow an ordinal: "사람", "거", a particle, a send word.
    private static let tail = #"(\s*(사람|분|거|것|꺼))?(\s*(으로|로|한테|에게))?(\s*(보내|보내\s*줘|보내\s*주세요|해\s*줘|줘|요))?\s*$"#
    private static let korean = ["첫", "두", "세", "네"]
    private static let ordinals = ["first": 0, "second": 1, "third": 2, "fourth": 3]
    private static let numbers = ["one": 0, "two": 1, "three": 2, "four": 3, "1": 0, "2": 1, "3": 2, "4": 3]

    /// The index an ordinal names, the last one included; nil when the words are no ordinal.
    static func ordinal(_ text: String, count: Int) -> Int? {
        for (index, word) in korean.enumerated() where ArisAnswerWords.matches(text, "^" + word + #"\s*번\s*째"# + tail) { return index }
        for (index, word) in ["첫", "둘", "셋", "넷"].enumerated() where ArisAnswerWords.matches(text, "^" + word + #"\s*째"# + tail) { return index }
        if let found = text.range(of: #"^([1-4])\s*번(\s*째)?"# + tail, options: .regularExpression) {
            return text[found].first.flatMap { Int(String($0)) }.map { $0 - 1 }
        }
        if ArisAnswerWords.matches(text, #"^(맨\s*)?마지막"# + tail) || ArisAnswerWords.matches(text, #"^(the\s+)?last(\s+one)?(\s+please)?$"#) {
            return count - 1
        }
        let words = text.split(separator: " ").map(String.init)
        if ArisAnswerWords.matches(text, #"^(send it to\s+)?(the\s+)?(first|second|third|fourth)(\s+one)?(\s+please)?$"#) {
            return words.compactMap { ordinals[$0] }.first
        }
        if ArisAnswerWords.matches(text, #"^(number\s+)?(one|two|three|four|[1-4])(\s+please)?$"#) {
            return words.compactMap { numbers[$0] }.first
        }
        return nil
    }

    // MARK: Names and distinguishing words

    private static let particles = ["한테", "에게", "께", "으로", "이랑", "랑", "이가", "로", "가", "을", "를", "은", "는", "요"]
    private static let fillers: Set<String> = ["보내", "보내줘", "보내주세요", "줘", "사람", "분", "send", "to", "it", "please", "the", "one", "that", "this"]

    /// The candidate the words name by a word that only they have; nil when none does, or the words point at several.
    static func named(_ text: String, choice: ArisRecipientChoice) -> Int? {
        let asked = Set([choice.target.query, ArisRecipientResolver.withoutTitle(choice.target.query)].map(ArisRecipientResolver.plain))
        let tokens = text.split(separator: " ").map(String.init).flatMap(forms).filter { !$0.isEmpty && !fillers.contains($0) && !asked.contains($0) }
        let hays = choice.candidates.map(hay)
        var pointed: Set<Int> = []
        for token in tokens {
            let exact = choice.candidates.indices.filter { ArisRecipientResolver.plain(choice.candidates[$0].name) == token }
            let found = exact.isEmpty ? hays.indices.filter { token.count >= 2 && hays[$0].contains(token) } : exact
            if found.count == 1 { pointed.insert(found[0]) }
        }
        return pointed.count == 1 ? pointed.first : nil
    }

    /// A word and the word without a particle after it ("박민지한테": "박민지한테", "박민지"), compared plainly.
    private static func forms(_ word: String) -> [String] {
        let plain = ArisRecipientResolver.plain(word)
        guard let particle = particles.first(where: { plain.hasSuffix($0) && plain.count > $0.count + 1 }) else { return [plain] }
        return [plain, String(plain.dropLast(particle.count))]
    }

    /// The words a candidate can be told apart by: their name, the context line's words, the address's parts, the
    /// number's last four digits.
    private static func hay(_ candidate: ArisRecipientCandidate) -> Set<String> {
        var words: Set<String> = [ArisRecipientResolver.plain(candidate.name)]
        for part in (candidate.context ?? "").split(whereSeparator: { $0 == " " || $0 == "·" }) { words.insert(ArisRecipientResolver.plain(String(part))) }
        if ArisRecipientResolver.isEmail(candidate.handle) {
            for part in candidate.handle.lowercased().split(whereSeparator: { "@._-+".contains($0) }) where part.count >= 2 { words.insert(String(part)) }
        } else if ArisRecipientResolver.isPhone(candidate.handle) {
            words.insert(String(candidate.handle.filter(\.isNumber).suffix(4)))
        }
        return words.subtracting([""])
    }
}
