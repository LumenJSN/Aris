//
//  ArisRecipientDesk.swift
//  Aris
//
//  The send card's recipient check while the card is up (jv-recipient): started with the card (cardWait), it
//  reads Contacts for that one recipient (ArisRecipientContacts, bounded), then holds the choice the card draws
//  (ArisRecipientRows) and the owner's pick or confirm: a click on a row, keys 1–4 with the pointer on the card, or their
//  words (ArisRecipientHeard). The settled handle is what the card's recipient field sends (ArisCardEditor), and the
//  yes carries how it was settled (ArisRecipientLedger → POST /confirm's "recipient"). A yes before the pick or the
//  confirm is not taken: the card says to pick first. One card at a time.
//

import Foundation
import os

private let log = Logger(subsystem: "com.lumenjsn.aris", category: "turn")

@MainActor
final class ArisRecipientDesk: ObservableObject {
    static let shared = ArisRecipientDesk()
    /// The most cards whose checks are kept at once (a turn's card, a job's, the inbox's).
    static let kept = 8

    /// Each card's check, by card id.
    @Published private(set) var choices: [String: ArisRecipientChoice] = [:]
    /// When each card's candidates came (their one sweep, never again).
    @Published private(set) var arrivals: [String: Date] = [:]
    private var order: [String] = []
    private var readings: [String: Task<Void, Never>] = [:]

    /// The card that waits now: its recipient field, when it names a person, is checked afresh.
    func start(_ ask: ArisConfirmation) {
        forget(ask.id)
        guard let target = Self.checked(ask) else { return }
        check(target, card: ask.id)
    }

    /// A card drawn with no check yet (a path that didn't start one): it starts now, so its send waits for it.
    func ensure(_ ask: ArisConfirmation) {
        guard choices[ask.id] == nil, Self.checked(ask) != nil else { return }
        start(ask)
    }

    /// The recipient field a card's check is about; nil for a card with none (a countdown, the automatic check's card,
    /// a field that is no person).
    static func checked(_ ask: ArisConfirmation) -> ArisRecipientTarget? {
        guard !ask.countdown, !ask.stopped else { return nil }
        return target(of: ask)
    }

    /// The card's recipient field as the pure check reads it.
    static func target(of ask: ArisConfirmation) -> ArisRecipientTarget? {
        ArisRecipientTarget.find(ask.fields.map { .init(key: $0.key, recipient: $0.role == .recipient, fixed: $0.fixed, value: $0.value) }, title: ask.title)
    }

    private func forget(_ id: String) {
        readings.removeValue(forKey: id)?.cancel()
        choices[id] = nil
        arrivals[id] = nil
        order.removeAll { $0 == id }
    }

    private func keep(_ choice: ArisRecipientChoice, card id: String) {
        if choices[id] == nil { order.append(id) }
        choices[id] = choice
        while order.count > Self.kept { forget(order[0]) }
        bind(id)
    }

    private func check(_ target: ArisRecipientTarget, card id: String) {
        keep(ArisRecipientResolver.looking(target), card: id)
        let code = ArisRecipientContacts.callingCode
        readings[id]?.cancel()
        readings[id] = Task { [weak self] in
            let found = await Self.read(target)
            guard !Task.isCancelled, let self, self.choices[id]?.target == target, self.choices[id]?.kind == .looking else { return }
            let resolved = found.map { ArisRecipientResolver.resolve(target, people: $0.people, readable: $0.readable, callingCode: code) }
                ?? ArisRecipientResolver.resolve(target, people: [], readable: false)
            log.notice("recipient check: \(String(describing: resolved.kind), privacy: .public), \(resolved.total, privacy: .public) found")
            // A yes that came while Contacts was read still says to pick first.
            let nudged = self.choices[id]?.nudged == true && !resolved.settled
            self.keep(nudged ? resolved.nudging() : resolved, card: id)
            self.arrivals[id] = Date()
            self.readings[id] = nil
        }
    }

    /// Contacts for `target`, off the main thread; nil when it took longer than the budget (then never guessed).
    private nonisolated static func read(_ target: ArisRecipientTarget) async -> (people: [ArisRecipientPerson], readable: Bool)? {
        await withTaskGroup(of: (people: [ArisRecipientPerson], readable: Bool)?.self) { group in
            group.addTask { await Task.detached(priority: .userInitiated) { ArisRecipientContacts.lookup(target) }.value }
            group.addTask { try? await Task.sleep(for: ArisRecipientContacts.budget); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    func choice(for id: String) -> ArisRecipientChoice? { choices[id] }

    func arrived(_ id: String) -> Date? { arrivals[id] }

    /// A check already resolved, put on card `id` as is (the render harness; nothing is read).
    func show(_ resolved: ArisRecipientChoice, card id: String) {
        forget(id)
        keep(resolved, card: id)
    }

    /// The card's yes may send: it has no person to check, or its check is settled. A card that has one but no check yet
    /// can't send (security review M2: never open by default).
    func settles(_ ask: ArisConfirmation) -> Bool {
        if let choice = choices[ask.id] { return choice.settled }
        return Self.checked(ask) == nil
    }

    /// A yes on `ask` (a click, Y, typed or spoken): false when its check isn't settled; the card then says so (and a
    /// card with no check yet starts one).
    func yes(_ ask: ArisConfirmation) -> Bool {
        if choices[ask.id] == nil {
            guard Self.checked(ask) != nil else { return true }
            start(ask)
        }
        return yes(card: ask.id)
    }

    private func yes(card id: String) -> Bool {
        guard let current = choices[id] else { return false }
        let (next, takes) = current.yes()
        if !takes {
            log.notice("a yes came before the recipient was picked or confirmed: not taken")
            choices[id] = next
        }
        return takes
    }

    func pick(_ index: Int, card id: String) {
        guard let next = choices[id]?.picking(index) else { return }
        keep(next, card: id)
    }

    func confirm(card id: String) {
        guard let next = choices[id]?.confirming() else { return }
        keep(next, card: id)
    }

    func reopen(card id: String) {
        guard let current = choices[id], current.settled, current.kind != .one else { return }
        keep(current.reopened(), card: id)
    }

    /// Key 1–4 with the pointer on the card: a pick when one is asked. True when the key was taken.
    func key(_ digit: Int, card id: String) -> Bool {
        guard let current = choices[id], let index = ArisRecipientSaid.key(digit, choice: current) else { return false }
        pick(index, card: id)
        return true
    }

    /// What the card heard: a pick, a confirm or a nudge (ArisRecipientHeard).
    func heard(_ step: ArisRecipientHeard.Step, card id: String) {
        switch step {
        case .pick(let index): pick(index, card: id)
        case .confirm: confirm(card: id)
        case .nudge: _ = yes(card: id)
        case .none: break
        }
    }

    /// A spoken change of the card's fields: the recipient's is checked afresh as a new name, the rest go to the editor.
    func revise(_ change: [String: String], card id: String, editor: ArisCardEditor) {
        guard let current = choices[id], let name = ArisRecipientHeard.rechecks(change, choice: current) else { return editor.revise(change) }
        let rest = change.filter { $0.key != current.target.key }
        if !rest.isEmpty { editor.revise(rest) }
        check(ArisRecipientTarget(key: current.target.key, query: name, channel: current.target.channel), card: id)
    }

    /// The recipient field sends what the check settled, else the name it was asked about (nothing changed).
    private func bind(_ id: String) {
        guard let choice = choices[id] else { return }
        let editor = ArisCardEditor.shared
        guard editor.id == id else { return }
        editor.preset(choice.target.key, choice.sendsTo)
    }
}

/// How each card's recipient was settled, kept from the answer until POST /confirm sends it (ArisAgentClient.confirm),
/// beside ArisCardEditLedger.
enum ArisRecipientLedger {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var entries: [String: ArisRecipientAttest] = [:]

    static func record(id: String, attest: ArisRecipientAttest?) {
        lock.withLock {
            if entries.count > 50 { entries = [:] }
            entries[id] = attest
        }
    }

    static func take(_ id: String) -> ArisRecipientAttest? {
        lock.withLock { entries.removeValue(forKey: id) }
    }
}
