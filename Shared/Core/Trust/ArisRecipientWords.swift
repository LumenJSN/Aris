//
//  ArisRecipientWords.swift
//  Shared/Core (Aris, aris-agent, tests)
//
//  The recipient check's words on the card (the owner's mockup 2, C), Korean first with the English the card uses for a
//  request in English. Pure.
//

import Foundation

enum ArisRecipientWords {
    /// The line beside "받는 사람" while the card asks (many, outside Contacts, not found, Contacts not readable, looking).
    static func ask(_ choice: ArisRecipientChoice, english: Bool) -> String {
        let query = choice.target.query
        switch choice.kind {
        case .many where choice.total > ArisRecipientResolver.most:
            return english ? "There are \(choice.total) “\(query)”s; here are four. Say more of the name to narrow it."
                : "“\(query)” \(choice.total)명 중 네 명이에요. 이름을 더 말해도 돼요"
        case .many:
            return english ? "There are \(englishCount(choice.total)) “\(query)”s. Who should get it?" : "“\(query)” \(koreanCount(choice.total)) 명 중에서 골라 주세요"
        case .outside, .notFound:
            return english ? "“\(query)” isn’t in Contacts" : "“\(query)”\(topic(query)) 연락처에 없어요"
        case .unreadable:
            return english ? "Can’t see Contacts, so check who this is" : "연락처를 볼 수 없어서 확인 전이에요"
        case .looking:
            return english ? "Looking in Contacts…" : "연락처에서 찾는 중…"
        case .one:
            return sure(choice, english: english)
        }
    }

    /// The check mark's line once it is settled (or for one clear match).
    static func sure(_ choice: ArisRecipientChoice, english: Bool) -> String {
        switch choice.kind {
        case .one: return english ? "Found in Contacts" : "연락처에서 찾은 한 명"
        case .many:
            guard let index = choice.picked else { return ask(choice, english: english) }
            return english ? "Picked “\(englishOrdinal(index))”" : "“\(koreanOrdinal(index))”로 골랐어요"
        default: return english ? "Confirmed" : "맞다고 확인했어요"
        }
    }

    /// The button that opens the choice again: "다른 민지 2명", "바꾸기".
    static func change(_ choice: ArisRecipientChoice, english: Bool) -> String {
        if english { return "Change" }
        guard choice.kind == .many, choice.total > 1 else { return "바꾸기" }
        return "다른 \(choice.target.query) \(choice.total - 1)명"
    }

    /// The tile's line for someone not in Contacts.
    static func notInContacts(english: Bool) -> String { english ? "Not in Contacts" : "연락처에 없어요" }

    static func confirmButton(english: Bool) -> String { english ? "That’s them" : "맞아요" }

    /// Beside the buttons while the card listens and asks.
    static func hearing(_ choice: ArisRecipientChoice, english: Bool) -> String {
        if choice.needsPick { return english ? "Listening · say “the first one” or a name" : "듣는 중 · “첫 번째”나 이름을 말해 주세요" }
        return english ? "Listening · say “that’s right” if it is" : "듣는 중 · 맞으면 “맞아”"
    }

    /// A yes came before the pick or the confirm.
    static func nudge(_ choice: ArisRecipientChoice, english: Bool) -> String {
        if choice.needsPick || choice.kind == .looking { return english ? "Pick who it goes to first" : "먼저 받는 사람을 골라 주세요" }
        return english ? "Check who it is first" : "누구인지 먼저 확인해 주세요"
    }

    /// The source app under a candidate: what the send goes through.
    static func source(_ channel: ArisRecipientChannel, english: Bool) -> String {
        switch channel {
        case .message: return english ? "Messages" : "메시지"
        case .mail: return english ? "Mail" : "메일"
        case .phone: return english ? "Phone" : "전화"
        case .service(let name): return name
        }
    }

    /// The context line as the card says it ("회사 · Lumen", "Work · Lumen").
    static func context(_ line: String?, english: Bool) -> String? {
        guard let line, english else { return line }
        return line.replacingOccurrences(of: "회사", with: "Work").replacingOccurrences(of: "집", with: "Home")
    }

    static func koreanOrdinal(_ index: Int) -> String {
        ["첫 번째", "두 번째", "세 번째", "네 번째"].indices.contains(index) ? ["첫 번째", "두 번째", "세 번째", "네 번째"][index] : "\(index + 1)번째"
    }

    static func englishOrdinal(_ index: Int) -> String {
        ["the first one", "the second one", "the third one", "the fourth one"].indices.contains(index)
            ? ["the first one", "the second one", "the third one", "the fourth one"][index] : "number \(index + 1)"
    }

    static func koreanCount(_ count: Int) -> String { [2: "두", 3: "세", 4: "네"][count] ?? "\(count)" }

    static func englishCount(_ count: Int) -> String { [2: "two", 3: "three", 4: "four"][count] ?? "\(count)" }

    /// 은 or 는 after `word`: by its last syllable's final consonant, or for a Latin letter or digit by how it is read.
    static func topic(_ word: String) -> String {
        guard let last = word.trimmingCharacters(in: .whitespaces).unicodeScalars.last else { return "는" }
        if (0xAC00...0xD7A3).contains(last.value) { return (last.value - 0xAC00) % 28 == 0 ? "는" : "은" }
        let closed: Set<Character> = ["l", "m", "n", "r", "0", "1", "3", "6", "7", "8"]
        return closed.contains(Character(String(last).lowercased())) ? "은" : "는"
    }
}
