//
//  ArisRecipientAttest.swift
//  Shared/Core (Aris, aris-agent, tests)
//
//  What a yes on a send card says about its recipient (jv-recipient): which field, the AI's value it was asked
//  about, the exact handle the user's card sends to, and how it was settled (one clear match, their pick, their confirm). Only
//  the Aris app sends it (POST /confirm, ArisPeer), with the card's own edits. The agent takes a changed recipient
//  without asking again only when this fits the card's field and the value that goes out, and then runs exactly that
//  value itself: the AI can't swap it after the pick. Anything else about a changed recipient is asked again, as before.
//  Plus the agent's one-shot note of a fitted pick (ArisRecipientPicks), read where the change is judged. Pure.
//

import Foundation

struct ArisRecipientAttest: Equatable, Sendable {
    enum How: String, Sendable { case one, picked, confirmed }

    let key: String
    /// The AI's value the card asked about.
    let query: String
    /// Exactly what goes out.
    let handle: String
    /// The chosen person's name, for the spoken outcome ("이민지한테 보냈어요").
    let name: String
    let how: How

    static let longestKey = 32
    static let longestValue = 200
    static let longestName = 80

    var json: [String: String] { ["key": key, "query": query, "handle": handle, "name": name, "how": how.rawValue] }

    /// The /confirm body's "recipient"; nil when anything is missing, too long, an option or not one plain line.
    static func parse(_ raw: Any?) -> ArisRecipientAttest? {
        guard let object = raw as? [String: Any], let key = object["key"] as? String, let query = object["query"] as? String,
              let handle = object["handle"] as? String, let name = object["name"] as? String,
              let how = (object["how"] as? String).flatMap(How.init(rawValue:)),
              !key.isEmpty, key.count <= longestKey, query.count <= longestValue, handle.count <= longestValue, name.count <= longestName,
              [query, handle].allSatisfy(plainLine), name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              key.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" })
        else { return nil }
        return ArisRecipientAttest(key: key, query: query, handle: handle, name: name, how: how)
    }

    /// Not empty, no option, no control, line or paragraph separator, no format character.
    static func plainLine(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            let category = scalar.properties.generalCategory
            return !CharacterSet.controlCharacters.contains(scalar) && category != .lineSeparator && category != .paragraphSeparator && category != .format
        }
    }

    /// It is about this card: `value` is the card's own value of the recipient field `key` (nil: the card has no such
    /// field), and what goes out is the handle: the yes's edit of it, or the card's value when there is no edit.
    func fits(value: String?, edit: String?) -> Bool {
        guard let value, value == query else { return false }
        return (edit ?? value) == handle
    }
}

/// The agent's note of a recipient the owner picked on a card, between their yes (POST /confirm, checked against the card) and
/// the gate that judges the changed value: one use, and only for a minute.
final class ArisRecipientPicks: @unchecked Sendable {
    static let shared = ArisRecipientPicks()
    static let lifetime: TimeInterval = 60

    private struct Note {
        let key: String
        let from: String
        let to: String
        let name: String
        let at: Date
    }

    private let lock = NSLock()
    private var notes: [Note] = []

    /// `name`: who was picked, for the spoken outcome.
    func note(key: String, from: String, to: String, name: String = "", now: Date = Date()) {
        lock.withLock {
            notes = Array(notes.filter { now.timeIntervalSince($0.at) <= Self.lifetime }.suffix(32)) + [Note(key: key, from: from, to: to, name: name, at: now)]
        }
    }

    /// Whether the owner picked `to` for the field `key` whose value was `from`; the note is used up.
    func take(key: String, from: String, to: String, now: Date = Date()) -> Bool {
        taken(key: key, from: from, to: to, now: now) != nil
    }

    /// The picked person's name when the owner picked `to` for the field `key` whose value was `from` (the note is used up);
    /// nil when he didn't.
    func taken(key: String, from: String, to: String, now: Date = Date()) -> String? {
        lock.withLock {
            guard let index = notes.lastIndex(where: { $0.key == key && $0.from == from && $0.to == to && now.timeIntervalSince($0.at) <= Self.lifetime }) else {
                return nil
            }
            return notes.remove(at: index).name
        }
    }

    /// Notes the user's yes on a card about its recipient, when the attestation fits the card's own field (`value`: the
    /// card's value of that recipient field, nil when it has none) and the value that goes out (`edit`), and that value
    /// changed. A recipient that didn't change needs no note: the card's own value goes out.
    func noteIfFits(_ attest: ArisRecipientAttest?, value: String?, edit: String?, now: Date = Date()) {
        guard let attest, attest.fits(value: value, edit: edit), let edit, edit != value else { return }
        note(key: attest.key, from: attest.query, to: edit, name: attest.name, now: now)
    }
}
