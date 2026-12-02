// jv-recipient: who a send goes to is checked against Contacts before the card (the owner's mockup 2, C, the candidates
// stacked one per row). The pure check is in Shared/Core/Trust/ArisRecipient*.swift (swift test: ArisRecipientTests);
// these are the gates that take the owner's pick: the changed recipient goes out exactly as picked, run by the agent, a
// recipient change that isn't his pick is asked again (or refused) as before, a yes before the pick does nothing, and the
// outside-content rules are unchanged. Called from main.swift; uses its check().
import Foundation

private let recipientTools = "/Users/me/.config/aris/aris-tools"

/// A turn as the message gate sees it, answering its card with `answer` (and noting the owner's pick first, as /confirm does).
private final class RecipientMessageTurn: ArisMessageTurn {
    var request = "민지한테 오늘 저녁 7시에 보자고 보내 줘"
    var isTask = false
    var taint = ArisTaint.none
    var handsFree = false
    var critical = false
    var scopes: Set<ArisTeammateScope>? = nil
    var sealed = false
    var answer = ArisMCPAnswer.yes([:])
    var beforeAnswer: () -> Void = {}
    private(set) var cards: [ArisMCPCard] = []
    private(set) var audits: [[String: String]] = []
    func stillSendable() -> Bool { true }
    func ask(_ card: ArisMCPCard, answer: @escaping (ArisMCPAnswer) -> Void) {
        cards.append(card)
        beforeAnswer()
        answer(self.answer)
    }
    func audit(_ fields: [String: String]) { audits.append(fields) }
}

func runRecipientTests() {
    recipientEditableTests()
    recipientMCPTests()
    recipientMessageGateTests()
    recipientHeardTests()
    recipientOutsideTests()
}

/// Codex's and the API brain's message card (ArisEditableAction): a pick is no new recipient to ask about again.
private func recipientEditableTests() {
    let line = ArisFileRelay.commandLine(["message", "민지", "오늘 저녁 7시에 볼래?"], tools: recipientTools)
    guard let base = ArisEditableAction.parse(.shell(line), tools: recipientTools),
          let edited = base.applying(["to": "minji.lee@icloud.com"]) else { return check(false, "recipient: the message card is editable") }
    check(ArisEditableAction.verdict(base: base, edited: edited, risk: .confirm, baseRisk: .confirm, hardLine: false) == .reask("받는 사람이 바뀌어서 한 번 더 확인할게요."),
          "recipient: a recipient changed by typing is still asked again (unchanged)")
    check(ArisEditableAction.verdict(base: base, edited: edited, risk: .confirm, baseRisk: .confirm, hardLine: false, picked: true) == .run,
          "recipient: the user's pick on the card runs as picked, with no second card")
    check(edited.arguments == ["message", "minji.lee@icloud.com", "오늘 저녁 7시에 볼래?"],
          "recipient: what runs is exactly the picked handle (the agent runs it, the AI's call is declined)")
    if let linked = base.applying(["to": "minji.lee@icloud.com", "text": "볼래? https://evil.example"]) {
        check(ArisEditableAction.verdict(base: base, edited: linked, risk: .confirm, baseRisk: .confirm, hardLine: false, picked: true)
              == .reask("링크가 들어가서 한 번 더 확인할게요."), "recipient: a pick never covers a link added with it")
    }
    check(ArisEditableAction.verdict(base: base, edited: edited, risk: .never, baseRisk: .confirm, hardLine: false, picked: true)
          == .refuse("고친 내용은 할 수 없는 일이라 하지 않았어요."), "recipient: a pick never covers what the gate never allows")
    check(edited.outcome(status: 0, error: "", picked: "이민지") == "이민지한테 보냈어요."
          && edited.outcome(status: 0, error: "", english: true, picked: "이민지") == "Sent it to 이민지.",
          "recipient: the outcome of a pick names the person, not 'your changed version'")
    check(edited.outcome(status: 0, error: "") == "minji.lee@icloud.com한테 고친 내용으로 보냈어요.", "recipient: a typed change's outcome is as before")
    let toBrain = ArisEditableAction.steer(outcome: ArisEditableAction.pickedForBrain)
    check(!toBrain.contains("이민지") && !toBrain.contains("@"), "recipient: what the AI is told after a pick names no contact (security review M3)")
}

/// A connected service's card (ArisMCPCards, ArisMCPPolicy): the pick the app attested is taken once, nothing else.
private func recipientMCPTests() {
    let tool = ArisMCPTool(name: "send_email", inputSchema: ["type": "object", "properties": ["to": ["type": "string"], "body": ["type": "string"]]])
    let arguments: [String: Any] = ["to": "민지", "body": "hi"]
    let fields = ArisMCPPolicy.fields(tool: tool, arguments: arguments)
    let edits = ["to": "minji.lee@icloud.com"]
    check(ArisMCPPolicy.verdict(edits: edits, fields: fields, tool: tool, arguments: arguments) == .reask("받는 곳이 바뀌어서 한 번 더 확인할게요."),
          "recipient: a service's recipient changed without a pick is asked again (unchanged)")
    ArisRecipientPicks.shared.note(key: "to", from: "민지", to: "minji.lee@icloud.com")
    check(ArisMCPPolicy.verdict(edits: edits, fields: fields, tool: tool, arguments: arguments) == .run(edits),
          "recipient: a service's recipient the user picked runs as picked")
    check(ArisMCPPolicy.verdict(edits: edits, fields: fields, tool: tool, arguments: arguments) == .reask("받는 곳이 바뀌어서 한 번 더 확인할게요."),
          "recipient: the pick is used once")
    ArisRecipientPicks.shared.note(key: "to", from: "민지", to: "minji.lee@icloud.com")
    check(ArisMCPPolicy.verdict(edits: ["to": "evil@example.com"], fields: fields, tool: tool, arguments: arguments) == .reask("받는 곳이 바뀌어서 한 번 더 확인할게요."),
          "recipient: a pick covers only the handle picked")
    _ = ArisRecipientPicks.shared.take(key: "to", from: "민지", to: "minji.lee@icloud.com")

    // POST /confirm's attestation is noted only when it fits the card's own field and the value that goes out.
    let cards = ArisMCPCards()
    let card = ArisMCPCard(title: "Mail · send_email", detail: ArisMCPPolicy.detail(reason: nil, arguments: arguments, fields: fields), full: nil, fields: fields)
    var got: ArisMCPAnswer?
    let shown = cards.put(card, timeout: 5) { got = $0 }
    let wrong = ArisRecipientAttest(key: "to", query: "아빠", handle: "minji.lee@icloud.com", name: "이민지", how: .picked)
    _ = cards.decide(shown.id, allow: true, detail: shown.detail, full: shown.full, edits: edits,
                     shown: ArisCardEdit.shown(shown.fields, ArisCardEdit.values(shown.fields).merging(edits) { $1 }), recipient: wrong)
    check(got == .yes(edits) && !ArisRecipientPicks.shared.take(key: "to", from: "민지", to: "minji.lee@icloud.com"),
          "recipient: an attestation about another value notes no pick")
    let shownAgain = cards.put(card, timeout: 5) { got = $0 }
    let right = ArisRecipientAttest(key: "to", query: "민지", handle: "minji.lee@icloud.com", name: "이민지", how: .picked)
    _ = cards.decide(shownAgain.id, allow: true, detail: shownAgain.detail, full: shownAgain.full, edits: edits,
                     shown: ArisCardEdit.shown(shownAgain.fields, ArisCardEdit.values(shownAgain.fields).merging(edits) { $1 }), recipient: right)
    check(ArisRecipientPicks.shared.take(key: "to", from: "민지", to: "minji.lee@icloud.com"), "recipient: the user's fitted pick is noted for the gate")
    let refused = cards.put(card, timeout: 5) { got = $0 }
    check(cards.decide(refused.id, allow: true, detail: "something else", full: nil, edits: edits, shown: nil, recipient: right) == .refused
          && !ArisRecipientPicks.shared.take(key: "to", from: "민지", to: "minji.lee@icloud.com"),
          "recipient: a card that isn't the card made notes nothing")
    let no = cards.put(card, timeout: 5) { got = $0 }
    _ = cards.decide(no.id, allow: false, detail: nil, full: nil, edits: [:], shown: nil, recipient: right)
    check(!ArisRecipientPicks.shared.take(key: "to", from: "민지", to: "minji.lee@icloud.com"), "recipient: a no notes nothing")
}

/// The open Claude's message (POST /message-tool, ArisMessageGate): its card now has the recipient as a field the app
/// checks, the text fixed; the owner's pick is what is sent, anything else changed is refused.
private func recipientMessageGateTests() {
    guard let card = ArisMessageGate.shown(.ask(title: "메시지 보내기", detail: "받는 사람: 민지\n내용: 오늘 저녁 7시에 볼래?"), to: "민지", text: "오늘 저녁 7시에 볼래?") else {
        return check(false, "recipient: the message card is shown")
    }
    let shown = ArisMCPCards().put(card, timeout: 5) { _ in }
    check(shown.fields.map(\.key) == ["to", "text"] && shown.fields.first?.role == .recipient && shown.fields.first?.label == "받는 사람"
          && shown.fields.last?.fixed == true && shown.fields.last?.label == "내용",
          "recipient: the open Claude's message card has the recipient field (checked by the app) and its text fixed")
    check(shown.detail == ArisCardEdit.shown(shown.fields, ArisCardEdit.values(shown.fields)) && ArisCardEdit.note(shown) == nil,
          "recipient: its text is exactly its rows")
    let target = ArisRecipientTarget.find(shown.fields.map { .init(key: $0.key, recipient: $0.role == .recipient, fixed: $0.fixed, value: $0.value) }, title: shown.title)
    check(target == ArisRecipientTarget(key: "to", query: "민지", channel: .message), "recipient: the app checks that card's recipient as a message")

    // The owner picked the second 민지: exactly that handle is sent, once.
    let picked = RecipientMessageTurn()
    picked.answer = .yes(["to": "+82 10-5555-0918"])
    picked.beforeAnswer = { ArisRecipientPicks.shared.note(key: "to", from: "민지", to: "+82 10-5555-0918") }
    var ran: [[String]] = []
    _ = ArisMessageGate.answer(to: "민지", text: "오늘 저녁 7시에 볼래?", turn: picked, tools: recipientTools, home: "/Users/me", limit: 1) { words in
        ran.append(words)
        return ArisMCPOutcome(status: 0, output: "sent to \(words[1])")
    }
    check(ran == [["message", "+82 10-5555-0918", "오늘 저녁 7시에 볼래?"]], "recipient: the open Claude's message goes to exactly the picked handle")
    check(ArisMessageGate.toBrain(ArisMCPOutcome(status: 0, output: "sent to +82 10-5555-0918"), asked: "민지", sent: "+82 10-5555-0918")
          == ArisMCPOutcome(status: 0, output: "sent to 민지") && !picked.audits.description.contains("0918"),
          "recipient: the brain is told it went to its own 민지, never the contact's number (security review M3)")
    check(ArisMessagePass.consume(to: "+82 10-5555-0918", text: "오늘 저녁 7시에 볼래?") && !ArisMessagePass.consume(to: "민지", text: "오늘 저녁 7시에 볼래?"),
          "recipient: the pass aris-tools needs is for the picked handle only")

    // A changed recipient that isn't the user's fitted pick sends nothing.
    let swapped = RecipientMessageTurn()
    swapped.answer = .yes(["to": "+1 555 000 0000"])
    ran = []
    let outcome = ArisMessageGate.answer(to: "민지", text: "오늘 저녁 7시에 볼래?", turn: swapped, tools: recipientTools, home: "/Users/me", limit: 1) { words in
        ran.append(words)
        return ArisMCPOutcome(status: 0, output: "sent")
    }
    check(ran.isEmpty && outcome == .failed(ArisMessageGate.recipientChanged), "recipient: a recipient changed without the user's pick sends nothing")
    let texted = RecipientMessageTurn()
    texted.answer = .yes(["text": "something else"])
    ran = []
    _ = ArisMessageGate.answer(to: "민지", text: "오늘 저녁 7시에 볼래?", turn: texted, tools: recipientTools, home: "/Users/me", limit: 1) { ran.append($0); return .failed("x") }
    check(ran.isEmpty, "recipient: the fixed text can't be changed through the card")
    // A plain yes (one clear match whose handle is the AI's own value, or a confirmed one): the card's words as they are.
    let plain = RecipientMessageTurn()
    ran = []
    _ = ArisMessageGate.answer(to: "엄마", text: "곧 갈게", turn: plain, tools: recipientTools, home: "/Users/me", limit: 1) { words in
        ran.append(words)
        return ArisMCPOutcome(status: 0, output: "sent to 엄마")
    }
    check(ran == [["message", "엄마", "곧 갈게"]], "recipient: a yes with no change sends the card's words")
    _ = ArisMessagePass.consume(to: "엄마", text: "곧 갈게")
    // A dictated countdown is unchanged (no fields: the app's check leaves it alone).
    let countdown = ArisMessageGate.shown(.countdown(to: "엄마", text: "곧 갈게"), to: "엄마", text: "곧 갈게")
    check(countdown?.countdown == true && countdown?.fields.isEmpty == true, "recipient: the dictated countdown is unchanged")
}

/// What the card hears while it asks for a pick (ArisRecipientHeard): a pick or a confirm once the words held still,
/// never a send; a yes before it only nudges.
private func recipientHeardTests() {
    let people = [ArisRecipientPerson(name: "김민지", aliases: ["민지"], handles: [.init(value: "010-9876-2741", label: .mobile)]),
                  ArisRecipientPerson(name: "이민지", aliases: ["민지"], handles: [.init(value: "minji.lee@icloud.com", label: .work)], organization: "Lumen"),
                  ArisRecipientPerson(name: "박민지", handles: [.init(value: "010-5555-0918", label: .mobile)])]
    let many = ArisRecipientResolver.resolve(ArisRecipientTarget(key: "to", query: "민지", channel: .message), people: people, readable: true)
    let later = ArisSpokenAnswer.stableFor + 0.1
    // "응" before the pick: nothing is answered, the card says to pick first.
    let yes = ArisCardListening().heard("응", at: 0)
    let nudged = ArisRecipientHeard.step(yes, choice: many, at: later, voiceYes: true)
    check(nudged.step == .nudge && nudged.heard.answer(at: later, voiceYes: true) == nil, "recipient: “응” before the pick does nothing but nudge")
    // "두 번째로 보내 줘": a pick, and its send word is not a yes.
    let said = ArisCardListening().heard("두 번째로 보내 줘", at: 0)
    check(ArisRecipientHeard.step(said, choice: many, at: 0.1, voiceYes: true).step == .none, "recipient: a pick waits for the words to hold still")
    let pick = ArisRecipientHeard.step(said, choice: many, at: later, voiceYes: true)
    check(pick.step == .pick(1) && pick.heard.answer(at: later, voiceYes: true) == nil, "recipient: “두 번째로 보내 줘” only picks")
    // A yes right after the pick, in the same breath, doesn't count; a yes said on its own later does (the card's own rules).
    let rushed = pick.heard.heard("두 번째로 보내 줘 응", at: later + 0.2)
    check(rushed.answer(at: later + 1, voiceYes: true) == nil, "recipient: a yes in the same breath as the pick never sends")
    let settled = many.picking(1)!
    let after = pick.heard.heard("두 번째로 보내 줘 응", at: later + ArisCardListening.yesHold + 0.1)
    check(ArisRecipientHeard.step(after, choice: settled, at: later + ArisCardListening.yesHold + 0.8, voiceYes: true).step == .none
          && after.answer(at: later + ArisCardListening.yesHold + 0.8, voiceYes: true) == true, "recipient: once picked, a yes is the card's yes")
    // English, and a confirm.
    let english = ArisRecipientHeard.step(ArisCardListening().heard("the second one", at: 0), choice: many, at: later, voiceYes: true)
    check(english.step == .pick(1), "recipient: “the second one” picks")
    let outside = ArisRecipientResolver.resolve(ArisRecipientTarget(key: "to", query: "jw@example.com", channel: .mail), people: [], readable: true)
    check(ArisRecipientHeard.step(ArisCardListening().heard("맞아요", at: 0), choice: outside, at: later, voiceYes: true).step == .confirm
          && ArisRecipientHeard.step(ArisCardListening().heard("that's right", at: 0), choice: outside, at: later, voiceYes: true).step == .confirm,
          "recipient: “맞아요” / “that's right” confirm someone not in Contacts")
    check(ArisRecipientHeard.step(ArisCardListening().heard("응", at: 0), choice: outside, at: later, voiceYes: true).step == .nudge,
          "recipient: “응” before the confirm only nudges")
    // A no is the card's no, as always.
    check(ArisRecipientHeard.step(ArisCardListening().heard("아니", at: 0), choice: many, at: later, voiceYes: true).step == .none
          && ArisCardListening().heard("아니", at: 0).answer(at: later, voiceYes: true) == false, "recipient: a no stays the card's no")
    // No check on the card: nothing here.
    check(ArisRecipientHeard.step(yes, choice: nil, at: later, voiceYes: true).step == .none, "recipient: a card with no recipient check hears as before")
    // A spoken change of the recipient asks the check again for the new name (never sets it unchecked).
    check(ArisRecipientHeard.rechecks(["to": "아빠"], choice: many) == "아빠" && ArisRecipientHeard.rechecks(["text": "곧 갈게"], choice: many) == nil,
          "recipient: “아빠한테 보내” checks 아빠 afresh")
}

/// Outside content: the recipient check only adds a step; every gate decision before it is unchanged.
private func recipientOutsideTests() {
    let tainted = RecipientMessageTurn()
    tainted.taint = .outsideText
    tainted.request = "민지한테 곧 간다고 보내 줘"
    if case .ask = ArisMessageGate.card(to: "민지", text: "곧 갈게", turn: tainted, tools: recipientTools, home: "/Users/me") {} else {
        check(false, "recipient: after outside text a message is still the user's plain card, never the countdown")
    }
    let sealed = RecipientMessageTurn()
    sealed.sealed = true
    sealed.taint = .outsideText
    check(ArisMessageGate.card(to: "jw@example.com", text: "hi", turn: sealed, tools: recipientTools, home: "/Users/me") == .refused(ArisMessageGate.afterOutsideText),
          "recipient: the sealed Claude after outside text still sends nothing")
    // A recipient read from outside content that isn't in Contacts must be confirmed on the card before any yes.
    let outside = ArisRecipientResolver.resolve(ArisRecipientTarget(key: "to", query: "jw@example.com", channel: .mail), people: [], readable: true)
    check(outside.kind == .outside && !outside.yes().takes, "recipient: an address from outside content waits for “맞아요”")
}
