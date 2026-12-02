//
//  ArisRecipientContacts.swift
//  Aris
//
//  Contacts, read for one send card's recipient (jv-recipient): on demand, only the people that name, number or
//  address can be (CNContact's own predicates, at most `most` of them), off the main thread, through Aris's own Contacts
//  permission (the app's row, as ArisWorldContacts reads it). Never asks macOS: with any answer but "granted" nothing is
//  read and the card confirms first. No polling and nothing kept: each card reads afresh.
//

import Contacts
import Foundation

enum ArisRecipientContacts {
    /// The most people one lookup reads.
    static let most = 50
    /// How long a card waits for Contacts before it confirms first instead.
    static let budget: Duration = .milliseconds(1500)

    /// The people `target` may be, and whether Contacts could be read at all.
    static func lookup(_ target: ArisRecipientTarget) -> (people: [ArisRecipientPerson], readable: Bool) {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return ([], false) }
        let store = CNContactStore()
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey, CNContactJobTitleKey,
                    CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        var found: [String: CNContact] = [:]
        do {
            for predicate in predicates(for: target.query) {
                for contact in try store.unifiedContacts(matching: predicate, keysToFetch: keys).prefix(most) where found.count < most {
                    found[contact.identifier] = contact
                }
            }
        } catch {
            return ([], false)
        }
        return (found.values.sorted { $0.identifier < $1.identifier }.compactMap(person), true)
    }

    private static func predicates(for query: String) -> [NSPredicate] {
        if ArisRecipientResolver.isEmail(query) { return [CNContact.predicateForContacts(matchingEmailAddress: query.trimmingCharacters(in: .whitespaces))] }
        if ArisRecipientResolver.isPhone(query) { return [CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: query))] }
        let names = [query, ArisRecipientResolver.withoutTitle(query)].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return Array(Set(names)).sorted().map { CNContact.predicateForContacts(matchingName: $0) }
    }

    static func person(_ contact: CNContact) -> ArisRecipientPerson? {
        let korean = (contact.familyName + contact.givenName).unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
        let full = korean ? contact.familyName + contact.givenName : [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
        let name = [contact.nickname, full, contact.organizationName].first { !$0.isEmpty } ?? ""
        guard !name.isEmpty else { return nil }
        let western = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
        let aliases = Array(Set([full, western, contact.givenName, contact.nickname].filter { !$0.isEmpty && $0 != name })).sorted()
        let handles = contact.phoneNumbers.map { ArisRecipientHandle(value: $0.value.stringValue, label: label($0.label)) }
            + contact.emailAddresses.map { ArisRecipientHandle(value: String($0.value), label: label($0.label)) }
        guard !handles.isEmpty else { return nil }
        return ArisRecipientPerson(name: name, aliases: aliases, handles: handles,
                                   organization: contact.organizationName.isEmpty || contact.organizationName == name ? nil : contact.organizationName,
                                   jobTitle: contact.jobTitle.isEmpty ? nil : contact.jobTitle)
    }

    private static func label(_ raw: String?) -> ArisRecipientHandle.Label {
        switch raw {
        case CNLabelPhoneNumberMobile, CNLabelPhoneNumberiPhone: return .mobile
        case CNLabelWork: return .work
        case CNLabelHome: return .home
        default: return .other
        }
    }

    /// This Mac's country calling code, so "010-…" and "+82 10-…" are known as one number; nil when unknown.
    static var callingCode: String? {
        Locale.current.region.flatMap { codes[$0.identifier] }
    }

    private static let codes = ["KR": "82", "US": "1", "CA": "1", "JP": "81", "CN": "86", "TW": "886", "HK": "852", "SG": "65", "GB": "44",
                                "DE": "49", "FR": "33", "AU": "61", "NZ": "64", "IN": "91", "VN": "84", "TH": "66", "PH": "63", "ES": "34",
                                "IT": "39", "NL": "31", "SE": "46", "CH": "41", "BR": "55", "MX": "52"]
}
