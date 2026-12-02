//
//  ArisRecipientHeard.swift
//  Aris
//
//  What a listening card hears for its recipient check (jv-recipient): once the words since the last change held
//  still, a pick ("두 번째", "the second one", "회사 민지") or a confirm ("맞아요") is taken and the words are used up, so a
//  send word in the same breath ("두 번째로 보내 줘") is never a yes, and a yes after it waits out ArisCardListening's
//  hold like any change. A yes before the pick or the confirm only nudges ("먼저 받는 사람을 골라 주세요") and is
//  dropped. A no stays the card's no. Pure.
//

import Foundation

enum ArisRecipientHeard {
    enum Step: Equatable {
        case none
        case pick(Int)
        case confirm
        /// A yes came before the pick or the confirm: nothing is answered.
        case nudge
    }

    static func step(_ heard: ArisCardListening, choice: ArisRecipientChoice?, at now: Double, voiceYes: Bool) -> (heard: ArisCardListening, step: Step) {
        guard let choice, !choice.settled else { return (heard, .none) }
        if heard.heldStill(at: now), let reading = ArisRecipientSaid.read(heard.rest, choice: choice) {
            switch reading {
            case .pick(let index): return (heard.consumed(at: now), .pick(index))
            case .confirm: return (heard.consumed(at: now), .confirm)
            }
        }
        if heard.answer(at: now, voiceYes: voiceYes) == true { return (heard.passed(), .nudge) }
        return (heard, .none)
    }

    /// A spoken change of the checked recipient ("아빠한테 보내"): the new name, which is checked afresh (never set
    /// unchecked); nil when the change is about another field or the card has no check.
    static func rechecks(_ change: [String: String], choice: ArisRecipientChoice?) -> String? {
        guard let choice, let value = change[choice.target.key] else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
