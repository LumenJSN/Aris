//
//  ArisRecipient.swift
//  Shared/Core (Aris, aris-agent, tests)
//
//  Who a send goes to, checked against Contacts before the card (jv-recipient; the owner's mockup 2, C with the
//  candidates stacked one per row). The AI's recipient ("민지", an address, a number) is looked up on demand in the
//  people the app read for it: one clear match from Contacts is shown as found and binds its exact handle; several
//  wait for a pick (at most four shown); a name or an address not in Contacts, or Contacts that can't be read, wait for
//  "맞아요" first. Nothing is guessed. Pure: the app reads Contacts (ArisRecipientContacts) and draws the choice.
//

import Foundation

/// One way to reach a person, as Contacts labels it.
struct ArisRecipientHandle: Equatable, Sendable {
    enum Label: String, Sendable { case mobile, work, home, other }
    let value: String
    var label: Label = .other
}

/// One person in Contacts, as the check reads them: the name shown, the other names they go by (given name, nickname,
/// the other name order), their numbers and addresses, and their organization or job for the context line.
struct ArisRecipientPerson: Equatable, Sendable {
    let name: String
    var aliases: [String] = []
    var handles: [ArisRecipientHandle] = []
    var organization: String? = nil
    var jobTitle: String? = nil
}

/// What the send goes through: it decides which of a person's handles is used and what the card names as the source.
enum ArisRecipientChannel: Equatable, Sendable {
    case message, mail, phone
    /// A connected service, by the name its card gives it ("Slack").
    case service(String)
}

/// One person the card offers.
struct ArisRecipientCandidate: Equatable, Sendable {
    let name: String
    /// Exactly what goes out when this one is chosen.
    let handle: String
    /// "회사 · Lumen": the handle's label and the organization, when Contacts has them.
    var context: String?
    let inContacts: Bool
    /// The avatar's letter.
    var initial: String
    /// The handle as the card shows it: a Contacts phone with its middle hidden (the mockup's "010-••••-2741"), anything
    /// from outside Contacts whole, so a look-alike number can't hide behind the dots.
    var shownHandle: String
}

/// The card field a check is for: its key, the AI's value and the channel.
struct ArisRecipientTarget: Equatable, Sendable {
    let key: String
    let query: String
    let channel: ArisRecipientChannel

    /// A card field as the check sees it (the app's ArisCardField, without its UI parts).
    struct Field: Equatable, Sendable {
        let key: String
        let recipient: Bool
        let fixed: Bool
        let value: String
    }

    /// Keys that name a person a send goes to (a channel, a user id, a thread or a URL is no person in Contacts).
    static let personKeys: Set<String> = ["to", "cc", "bcc", "recipient", "recipients", "email", "emails", "recipient_email",
                                          "to_email", "phone", "phone_number", "to_number"]
    static let longestQuery = 80

    /// The first recipient field of a card whose value is a person: a name, one address or one number. Nil for a card
    /// with none (a channel, an id, a link, a list of several are left as the card has them).
    static func find(_ fields: [Field], title: String) -> ArisRecipientTarget? {
        for field in fields where field.recipient && !field.fixed && personKeys.contains(field.key.lowercased()) {
            let value = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isPerson(value) else { continue }
            return ArisRecipientTarget(key: field.key, query: value, channel: channel(key: field.key, value: value, title: title))
        }
        return nil
    }

    /// A name, an address or a number: one of them, short, no list, link, channel or service id.
    static func isPerson(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= longestQuery, !value.hasPrefix("-"), !value.hasPrefix("#") else { return false }
        if value.rangeOfCharacter(from: CharacterSet(charactersIn: ",;/\\<>{}[]|\n\r\t")) != nil || value.contains("://") { return false }
        if ArisRecipientResolver.isHandle(value) { return true }
        guard !value.contains("@"), !value.contains(":"), value.contains(where: \.isLetter) else { return false }
        // A service's id ("U02ABCDEF", "C0123ABCD9"): capitals and digits only, with a digit in it.
        let plain = value.unicodeScalars.allSatisfy { CharacterSet.uppercaseLetters.contains($0) || CharacterSet.decimalDigits.contains($0) || $0 == "_" }
        return !(plain && value.count >= 8 && value.contains(where: \.isNumber))
    }

    static func channel(key: String, value: String, title: String) -> ArisRecipientChannel {
        let key = key.lowercased(), title = title.lowercased()
        if ["메시지 보내기", "send message", "send a message"].contains(where: { title.hasPrefix($0) }) { return .message }
        if key.contains("email") || title.contains("mail") || title.contains("메일") { return .mail }
        if key.contains("phone") || key.contains("number") { return .phone }
        let server = title.components(separatedBy: " · ").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return server.isEmpty ? .service(title) : .service(String(server.prefix(40)))
    }
}

/// The card's recipient as checked, and the user's answer to it so far. Every change makes a new value.
struct ArisRecipientChoice: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Contacts is being read for it: nothing can be sent yet.
        case looking
        /// One person in Contacts.
        case one
        /// Several: one must be picked.
        case many
        /// An address or number not in Contacts.
        case outside
        /// A name not in Contacts.
        case notFound
        /// Contacts can't be read (not allowed, or too slow): never guessed, confirmed first.
        case unreadable
    }

    let target: ArisRecipientTarget
    let kind: Kind
    let candidates: [ArisRecipientCandidate]
    /// How many matched, of which `candidates` are the first `ArisRecipientResolver.most`.
    let total: Int
    private(set) var picked: Int? = nil
    private(set) var confirmed = false
    /// A yes came before the pick or the confirm: the card says so.
    private(set) var nudged = false

    var needsPick: Bool { kind == .many }
    var needsConfirm: Bool { [.outside, .notFound, .unreadable].contains(kind) }

    /// The yes may send: one clear match, a pick made, or a confirm given.
    var settled: Bool {
        switch kind {
        case .one: return true
        case .many: return picked != nil
        case .outside, .notFound, .unreadable: return confirmed
        case .looking: return false
        }
    }

    /// Who it goes to once settled.
    var chosen: ArisRecipientCandidate? {
        guard settled else { return nil }
        let index = picked ?? 0
        return candidates.indices.contains(index) ? candidates[index] : nil
    }

    /// The field's value as the card sends it: the chosen handle, else the AI's own value.
    var sendsTo: String { chosen?.handle ?? target.query }

    /// What the yes carries to the agent: who was chosen and how.
    var attest: ArisRecipientAttest? {
        guard let chosen else { return nil }
        let how: ArisRecipientAttest.How = kind == .one ? .one : kind == .many ? .picked : .confirmed
        return ArisRecipientAttest(key: target.key, query: target.query, handle: chosen.handle, name: chosen.name, how: how)
    }

    func picking(_ index: Int) -> ArisRecipientChoice? {
        guard needsPick, candidates.indices.contains(index) else { return nil }
        var next = self
        next.picked = index
        next.nudged = false
        return next
    }

    func confirming() -> ArisRecipientChoice? {
        guard needsConfirm, !confirmed else { return nil }
        var next = self
        next.confirmed = true
        next.nudged = false
        return next
    }

    /// "다른 민지 2명" / "바꾸기": back to the choice, nothing bound.
    func reopened() -> ArisRecipientChoice {
        var next = self
        next.picked = nil
        next.confirmed = false
        next.nudged = false
        return next
    }

    func nudging() -> ArisRecipientChoice {
        var next = self
        next.nudged = true
        return next
    }

    /// A yes (a click, Y, "응"): taken only once settled; before, the card only says to pick or confirm first.
    func yes() -> (choice: ArisRecipientChoice, takes: Bool) {
        settled ? (self, true) : (nudging(), false)
    }
}

enum ArisRecipientResolver {
    /// The most candidates a card offers.
    static let most = 4

    static func looking(_ target: ArisRecipientTarget) -> ArisRecipientChoice {
        ArisRecipientChoice(target: target, kind: .looking, candidates: [], total: 0)
    }

    /// The choice for `target` among `people` (what Contacts gave for it). `readable`: Contacts could be read.
    /// `callingCode`: the Mac's own country calling code ("82"), so a number written nationally ("010-…") and
    /// internationally ("+82 10-…") are the same number; without it only numbers written alike are.
    /// An address or number the AI gave counts as a contact's only when it is exactly that contact's (normalized: an
    /// address case aside, a number in full with its country code), and the contact's own stored handle is what is bound
    /// and shown, never the AI's spelling of it. Anything else is outside Contacts and is confirmed first (security
    /// review: a number sharing only its last digits with a contact must not pass as that contact).
    static func resolve(_ target: ArisRecipientTarget, people: [ArisRecipientPerson], readable: Bool, callingCode: String? = nil) -> ArisRecipientChoice {
        let query = target.query
        guard readable else { return single(target, kind: .unreadable) }
        if isHandle(query) {
            let owners = people.compactMap { person in
                person.handles.first { sameHandle($0.value, query, callingCode: callingCode) }.map { (person, $0) }
            }
            // Exactly one person has it (one number shared by two contacts is no clear match either).
            guard owners.count == 1, let (person, handle) = owners.first else { return single(target, kind: .outside) }
            return ArisRecipientChoice(target: target, kind: .one, candidates: [candidate(person, handle: handle.value, label: handle.label)], total: 1)
        }
        let found = matches(query, in: people).compactMap { person -> ArisRecipientCandidate? in
            guard let handle = best(person.handles, for: target.channel) else { return nil }
            return candidate(person, handle: handle.value, label: handle.label)
        }
        switch found.count {
        case 0: return single(target, kind: .notFound)
        case 1: return ArisRecipientChoice(target: target, kind: .one, candidates: found, total: 1)
        default: return ArisRecipientChoice(target: target, kind: .many, candidates: Array(found.prefix(most)), total: found.count)
        }
    }

    /// The AI's own value as the one candidate, not from Contacts.
    private static func single(_ target: ArisRecipientTarget, kind: ArisRecipientChoice.Kind) -> ArisRecipientChoice {
        let query = target.query
        let shown = ArisRecipientCandidate(name: query, handle: query, context: nil, inContacts: false, initial: initial(query), shownHandle: query)
        return ArisRecipientChoice(target: target, kind: kind, candidates: [shown], total: 1)
    }

    private static func candidate(_ person: ArisRecipientPerson, handle: String, label: ArisRecipientHandle.Label) -> ArisRecipientCandidate {
        ArisRecipientCandidate(name: person.name, handle: handle, context: context(person, label: label), inContacts: true,
                               initial: initial(person.name), shownHandle: masked(handle))
    }

    /// The people `query` names: exactly by a name they go by; else with a title after it ("정우 선배", "민지씨") taken off.
    /// Someone whose shown name is exactly the query comes first, but everyone else who goes by it is offered too (a
    /// contact named "민지" never hides 김민지: security review L5).
    static func matches(_ query: String, in people: [ArisRecipientPerson]) -> [ArisRecipientPerson] {
        for wanted in [plain(query), plain(withoutTitle(query))] where !wanted.isEmpty {
            let exact = people.filter { plain($0.name) == wanted }
            let found = people.filter { names(of: $0).contains(wanted) }
            if !found.isEmpty { return exact + found.filter { plain($0.name) != wanted } }
        }
        return []
    }

    /// Every name a person goes by, compared plainly; a Korean three-syllable name also by its given name ("김민지": "민지").
    static func names(of person: ArisRecipientPerson) -> Set<String> {
        var all = Set(([person.name] + person.aliases).map(plain).filter { !$0.isEmpty })
        for name in [person.name] + person.aliases where isKoreanFullName(name) { all.insert(plain(String(name.dropFirst()))) }
        return all
    }

    private static func isKoreanFullName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        return scalars.count == 3 && scalars.allSatisfy { (0xAC00...0xD7A3).contains($0.value) }
    }

    /// Lowercased, without spaces or punctuation.
    static func plain(_ text: String) -> String {
        String(text.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars.filter {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
        }.map(Character.init))
    }

    static let titles = ["선배님", "선생님", "선배", "님", "씨", "쌤", "형", "누나", "언니", "오빠"]

    static func withoutTitle(_ query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        for title in titles where trimmed.hasSuffix(title) && trimmed.count > title.count + 1 {
            return String(trimmed.dropLast(title.count)).trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }

    /// The handle a send through `channel` uses: a message a mobile number first, then any number, then an address;
    /// mail an address only; a phone service a number only; another service an address, then a number.
    static func best(_ handles: [ArisRecipientHandle], for channel: ArisRecipientChannel) -> ArisRecipientHandle? {
        let mails = handles.filter { isEmail($0.value) }, phones = handles.filter { isPhone($0.value) }
        switch channel {
        case .message: return phones.first { $0.label == .mobile } ?? phones.first ?? mails.first
        case .mail: return mails.first { $0.label == .work } ?? mails.first
        case .phone: return phones.first { $0.label == .mobile } ?? phones.first
        case .service: return mails.first ?? phones.first
        }
    }

    static func context(_ person: ArisRecipientPerson, label: ArisRecipientHandle.Label) -> String? {
        let place = label == .work ? "회사" : label == .home ? "집" : nil
        let org = [person.organization, person.jobTitle].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        let parts = [place, org.map { String($0.prefix(40)) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func initial(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespaces).first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "?"
    }

    /// A phone with its middle hidden ("010-••••-5512"); anything else as it is.
    static func masked(_ handle: String) -> String {
        guard isPhone(handle) else { return handle }
        let digits = handle.filter(\.isNumber)
        guard digits.count >= 8 else { return handle }
        return (handle.hasPrefix("+") ? "+" : "") + digits.prefix(3) + "-••••-" + digits.suffix(4)
    }

    // MARK: Handles

    static func isHandle(_ value: String) -> Bool { isEmail(value) || isPhone(value) }

    static func isEmail(_ value: String) -> Bool {
        value.range(of: #"^[^\s@,;]+@[^\s@,;]+\.[^\s@,;]+$"#, options: .regularExpression) != nil
    }

    static func isPhone(_ value: String) -> Bool {
        value.range(of: #"^\+?[\d\s\-().]{7,24}$"#, options: .regularExpression) != nil && value.filter(\.isNumber).count >= 7
    }

    /// The same address (case aside) or exactly the same number in full (normalized(_:callingCode:)); never a number
    /// that only ends alike.
    static func sameHandle(_ a: String, _ b: String, callingCode: String? = nil) -> Bool {
        if isEmail(a) || isEmail(b) {
            guard isEmail(a), isEmail(b) else { return false }
            return a.trimmingCharacters(in: .whitespaces).lowercased() == b.trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard isPhone(a), isPhone(b) else { return false }
        return normalized(a, callingCode: callingCode) == normalized(b, callingCode: callingCode)
    }

    /// A number in full: "+<country><number>" when it is written with "+" or "00", or nationally with a leading 0 and
    /// the Mac's `callingCode` known ("010-1234-5512" in Korea is "+821012345512"); else its digits as written.
    static func normalized(_ phone: String, callingCode: String?) -> String {
        let trimmed = phone.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.filter(\.isNumber)
        if trimmed.hasPrefix("+") { return "+" + digits }
        if digits.hasPrefix("00") { return "+" + digits.dropFirst(2) }
        guard let code = callingCode?.filter(\.isNumber), !code.isEmpty else { return digits }
        if digits.hasPrefix("0") { return "+" + code + digits.dropFirst() }
        // North America writes its ten digits with no trunk 0.
        if code == "1", digits.count == 10 { return "+1" + digits }
        if code == "1", digits.count == 11, digits.hasPrefix("1") { return "+" + digits }
        return digits
    }
}
