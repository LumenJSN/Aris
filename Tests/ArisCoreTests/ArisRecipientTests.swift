import XCTest
@testable import ArisCore

/// The recipient check before a send card (jv-recipient): the AI's recipient is looked up in Contacts, one clear
/// match is shown as found, several are picked from, and anyone not in Contacts (or Contacts not readable) is confirmed
/// first. Picking and sending are separate words; the pick that goes out is bound by the app's attestation.
final class ArisRecipientTests: XCTestCase {
    private let mom = ArisRecipientPerson(name: "엄마", handles: [.init(value: "010-1234-5512", label: .mobile)])
    private let minjiKim = ArisRecipientPerson(name: "김민지", aliases: ["민지"], handles: [.init(value: "010-9876-2741", label: .mobile)])
    private let minjiLee = ArisRecipientPerson(name: "이민지", aliases: ["민지"], handles: [.init(value: "minji.lee@icloud.com", label: .work)], organization: "Lumen")
    private let minjiPark = ArisRecipientPerson(name: "박민지", handles: [.init(value: "010-5555-0918", label: .mobile)])

    private func target(_ query: String, _ channel: ArisRecipientChannel = .message) -> ArisRecipientTarget {
        ArisRecipientTarget(key: "to", query: query, channel: channel)
    }

    private var three: ArisRecipientChoice {
        ArisRecipientResolver.resolve(target("민지"), people: [mom, minjiKim, minjiLee, minjiPark], readable: true)
    }

    // MARK: Resolution

    func testOneClearMatchFromContactsIsSettledAndBindsTheHandle() {
        let one = ArisRecipientResolver.resolve(target("엄마"), people: [mom, minjiKim], readable: true)
        XCTAssertEqual(one.kind, .one)
        XCTAssertTrue(one.settled)
        XCTAssertEqual(one.sendsTo, "010-1234-5512")
        XCTAssertEqual(one.attest?.how, .one)
        XCTAssertEqual(one.attest?.query, "엄마")
        XCTAssertEqual(one.candidates.first?.inContacts, true)
        XCTAssertEqual(one.candidates.first?.initial, "엄")
        // A phone from Contacts is shown with its middle hidden, as the mockup has it.
        XCTAssertEqual(one.candidates.first?.shownHandle, "010-••••-5512")
    }

    func testSeveralMatchesWaitForAPick() {
        let many = three
        XCTAssertEqual(many.kind, .many)
        XCTAssertEqual(many.candidates.map(\.name), ["김민지", "이민지", "박민지"])
        XCTAssertFalse(many.settled)
        XCTAssertNil(many.attest)
        XCTAssertEqual(many.sendsTo, "민지")
        XCTAssertEqual(many.candidates[1].context, "회사 · Lumen")
        let picked = many.picking(1)
        XCTAssertEqual(picked?.settled, true)
        XCTAssertEqual(picked?.sendsTo, "minji.lee@icloud.com")
        XCTAssertEqual(picked?.attest, ArisRecipientAttest(key: "to", query: "민지", handle: "minji.lee@icloud.com", name: "이민지", how: .picked))
        XCTAssertNil(many.picking(3))
        XCTAssertNil(many.picking(-1))
        // Reopened: back to the choice, nothing bound.
        XCTAssertEqual(picked?.reopened().settled, false)
        XCTAssertEqual(picked?.reopened().sendsTo, "민지")
    }

    func testANameNotInContactsMustBeConfirmed() {
        let none = ArisRecipientResolver.resolve(target("정우 선배", .mail), people: [mom, minjiLee], readable: true)
        XCTAssertEqual(none.kind, .notFound)
        XCTAssertTrue(none.needsConfirm)
        XCTAssertFalse(none.settled)
        XCTAssertNil(none.picking(0))
        let sure = none.confirming()
        XCTAssertEqual(sure?.settled, true)
        XCTAssertEqual(sure?.sendsTo, "정우 선배")
        XCTAssertEqual(sure?.attest?.how, .confirmed)
    }

    func testAnAddressNotInContactsIsOutsideAndConfirmedFirst() {
        let outside = ArisRecipientResolver.resolve(target("jungwoo.h@gmail.com", .mail), people: [mom, minjiLee], readable: true)
        XCTAssertEqual(outside.kind, .outside)
        XCTAssertTrue(outside.needsConfirm)
        XCTAssertEqual(outside.candidates.first?.inContacts, false)
        XCTAssertEqual(outside.candidates.first?.shownHandle, "jungwoo.h@gmail.com")
        let phone = ArisRecipientResolver.resolve(target("010-4444-3333"), people: [mom], readable: true)
        XCTAssertEqual(phone.kind, .outside)
        // A number from outside is shown whole: a look-alike must not hide behind the dots.
        XCTAssertEqual(phone.candidates.first?.shownHandle, "010-4444-3333")
        XCTAssertEqual(outside.confirming()?.sendsTo, "jungwoo.h@gmail.com")
    }

    func testAnAddressInContactsBindsTheStoredHandleOnExactMatchOnly() {
        // Exactly the contact's number (in full, with the Mac's country code): one, bound to the stored handle as shown.
        let one = ArisRecipientResolver.resolve(target("+82 10-1234-5512"), people: [mom], readable: true, callingCode: "82")
        XCTAssertEqual(one.kind, .one)
        XCTAssertEqual(one.candidates.first?.name, "엄마")
        XCTAssertEqual(one.sendsTo, "010-1234-5512")
        XCTAssertEqual(one.candidates.first?.handle, "010-1234-5512")
        XCTAssertEqual(one.candidates.first?.shownHandle, ArisRecipientResolver.masked("010-1234-5512"))
        XCTAssertEqual(one.attest?.handle, "010-1234-5512")
        let same = ArisRecipientResolver.resolve(target("01012345512"), people: [mom], readable: true)
        XCTAssertEqual(same.kind, .one)
        XCTAssertEqual(same.sendsTo, "010-1234-5512")
        // An address case aside: the stored spelling is bound.
        let mail = ArisRecipientResolver.resolve(target("MINJI.LEE@icloud.com", .mail), people: [minjiLee], readable: true)
        XCTAssertEqual(mail.kind, .one)
        XCTAssertEqual(mail.sendsTo, "minji.lee@icloud.com")
    }

    func testANumberThatOnlyEndsLikeAContactIsOutside() {
        // Another country code, same last nine digits: never that contact.
        for spoofed in ["+44 10-1234-5512", "+1 010 1234 5512", "+821012345512 9", "9010-1234-5512"] {
            let choice = ArisRecipientResolver.resolve(target(spoofed), people: [mom], readable: true, callingCode: "82")
            XCTAssertNotEqual(choice.kind, .one, spoofed)
            XCTAssertFalse(choice.settled, spoofed)
            XCTAssertEqual(choice.candidates.first?.inContacts, false, spoofed)
            // Shown whole, as given: no masked handle that didn't come from Contacts.
            XCTAssertEqual(choice.candidates.first?.shownHandle, spoofed, spoofed)
        }
        // Without the Mac's country code a national and an international spelling aren't taken as the same.
        XCTAssertEqual(ArisRecipientResolver.resolve(target("+82 10-1234-5512"), people: [mom], readable: true).kind, .outside)
        // A number two contacts share is no clear match.
        let twin = ArisRecipientPerson(name: "엄마 회사", handles: [.init(value: "010-1234-5512")])
        XCTAssertEqual(ArisRecipientResolver.resolve(target("010-1234-5512"), people: [mom, twin], readable: true).kind, .outside)
        XCTAssertFalse(ArisRecipientResolver.sameHandle("a@b.com", "+1 555 123 4567"))
    }

    func testUnreadableContactsNeverGuess() {
        let blind = ArisRecipientResolver.resolve(target("엄마"), people: [mom], readable: false)
        XCTAssertEqual(blind.kind, .unreadable)
        XCTAssertTrue(blind.needsConfirm)
        XCTAssertFalse(blind.settled)
        XCTAssertEqual(blind.candidates.count, 1)
        XCTAssertEqual(blind.confirming()?.sendsTo, "엄마")
        let looking = ArisRecipientResolver.looking(target("엄마"))
        XCTAssertEqual(looking.kind, .looking)
        XCTAssertFalse(looking.settled)
        XCTAssertNil(looking.confirming())
    }

    func testAtMostFourAreShownAndTheCountIsKept() {
        let people = (1...6).map { ArisRecipientPerson(name: "민지\($0)", aliases: ["민지"], handles: [.init(value: "010-0000-000\($0)")]) }
        let many = ArisRecipientResolver.resolve(target("민지"), people: people, readable: true)
        XCTAssertEqual(many.candidates.count, ArisRecipientResolver.most)
        XCTAssertEqual(many.total, 6)
    }

    func testHonorificsAndKoreanGivenNames() {
        let people = [ArisRecipientPerson(name: "한정우", handles: [.init(value: "jw@example.com")]), minjiKim]
        XCTAssertEqual(ArisRecipientResolver.resolve(target("정우 선배", .mail), people: people, readable: true).kind, .one)
        XCTAssertEqual(ArisRecipientResolver.resolve(target("민지씨"), people: [minjiKim], readable: true).kind, .one)
        // An exact full name is one person even when given names are shared.
        XCTAssertEqual(ArisRecipientResolver.resolve(target("이민지"), people: [minjiKim, minjiLee, minjiPark], readable: true).candidates.map(\.name), ["이민지"])
        // A contact named exactly "민지" never hides the others who go by 민지 (security review L5): they're picked from.
        let nick = ArisRecipientPerson(name: "민지", handles: [.init(value: "010-1111-2222", label: .mobile)])
        let both = ArisRecipientResolver.resolve(target("민지"), people: [minjiKim, nick], readable: true)
        XCTAssertEqual(both.kind, .many)
        XCTAssertEqual(both.candidates.map(\.name), ["민지", "김민지"])
    }

    func testTheChannelDecidesWhichHandleAndWho() {
        // Mail goes to an address: a person with only a phone is no candidate.
        let mail = ArisRecipientResolver.resolve(target("민지", .mail), people: [minjiKim, minjiLee, minjiPark], readable: true)
        XCTAssertEqual(mail.kind, .one)
        XCTAssertEqual(mail.sendsTo, "minji.lee@icloud.com")
        // A message prefers a mobile number.
        let both = ArisRecipientPerson(name: "아빠", handles: [.init(value: "dad@example.com", label: .home), .init(value: "010-2222-1111", label: .mobile)])
        XCTAssertEqual(ArisRecipientResolver.resolve(target("아빠"), people: [both], readable: true).sendsTo, "010-2222-1111")
    }

    // MARK: Which fields are checked

    func testOnlyPersonFieldsAreChecked() {
        func find(_ key: String, _ value: String, title: String = "메시지 보내기") -> ArisRecipientTarget? {
            ArisRecipientTarget.find([.init(key: key, recipient: true, fixed: false, value: value)], title: title)
        }
        XCTAssertEqual(find("to", "민지"), ArisRecipientTarget(key: "to", query: "민지", channel: .message))
        XCTAssertEqual(find("to", "a@b.com", title: "Gmail · send_email")?.channel, .mail)
        XCTAssertEqual(find("recipient_email", "a@b.com", title: "Work · send")?.channel, .mail)
        XCTAssertNil(find("channel", "#general", title: "Slack · send_message"))
        XCTAssertNil(find("user_id", "U02ABCDEF", title: "Slack · send_message"))
        XCTAssertNil(find("to", "U02ABCDEF9", title: "Slack · send_message"))
        XCTAssertNil(find("to", "a@b.com, c@d.com", title: "Gmail · send_email"))
        XCTAssertNil(find("to", "https://example.com/hook", title: "Hook · post"))
        XCTAssertNil(ArisRecipientTarget.find([.init(key: "to", recipient: true, fixed: true, value: "민지")], title: "메시지 보내기"))
        XCTAssertNil(ArisRecipientTarget.find([.init(key: "text", recipient: false, fixed: false, value: "민지")], title: "메시지 보내기"))
    }

    // MARK: Picking and sending are separate

    func testAYesBeforeThePickOnlyNudges() {
        let many = three
        let (after, takes) = many.yes()
        XCTAssertFalse(takes)
        XCTAssertTrue(after.nudged)
        XCTAssertFalse(after.settled)
        // The pick itself never sends, and it clears the nudge.
        let picked = after.picking(0)
        XCTAssertEqual(picked?.nudged, false)
        XCTAssertEqual(picked?.yes().takes, true)
        let blind = ArisRecipientResolver.resolve(target("엄마"), people: [], readable: false)
        XCTAssertFalse(blind.yes().takes)
        XCTAssertTrue(blind.confirming()!.yes().takes)
        XCTAssertTrue(ArisRecipientResolver.resolve(target("엄마"), people: [mom], readable: true).yes().takes)
    }

    func testKeysOneToFourPickOnlyWhileAPickIsAsked() {
        XCTAssertEqual(ArisRecipientSaid.key(2, choice: three), 1)
        XCTAssertNil(ArisRecipientSaid.key(4, choice: three))
        XCTAssertNil(ArisRecipientSaid.key(0, choice: three))
        XCTAssertNil(ArisRecipientSaid.key(1, choice: three.picking(0)!))
        XCTAssertNil(ArisRecipientSaid.key(1, choice: ArisRecipientResolver.resolve(target("엄마"), people: [mom], readable: true)))
    }

    func testSpokenPicksInKoreanAndEnglish() {
        let many = three
        let picks: [(String, Int)] = [("두 번째", 1), ("두번째", 1), ("첫 번째로 보내 줘", 0), ("세 번째 사람", 2), ("2번", 1), ("둘째", 1),
                                      ("the second one", 1), ("Second.", 1), ("number three", 2), ("the first one please", 0), ("마지막", 2), ("the last one", 2),
                                      ("회사 민지", 1), ("이민지", 1), ("박민지한테", 2), ("lumen", 1), ("김민지로 보내", 0)]
        for (said, index) in picks {
            XCTAssertEqual(ArisRecipientSaid.read(said, choice: many), .pick(index), said)
        }
        // A negation is never a pick (security review M1): "not Kim" must not pick Kim.
        for said in ["민지", "응", "네", "보내", "맞아요", "네 번째", "fourth", "오늘 저녁에 두 번째 회의가 있는데 거기서 보자고 해", "아니 두 번째",
                     "김민지 말고", "안 김민지", "not 김민지", "두 번째 말고", "이민지 말고 박민지"] {
            XCTAssertNil(ArisRecipientSaid.read(said, choice: many), said)
        }
    }

    func testSpokenConfirmOnlyWhereAConfirmIsAsked() {
        let outside = ArisRecipientResolver.resolve(target("jungwoo.h@gmail.com", .mail), people: [], readable: true)
        for said in ["맞아", "맞아요", "응 맞아", "맞습니다", "that's right", "That’s them", "correct", "맞아 보내 줘"] {
            XCTAssertEqual(ArisRecipientSaid.read(said, choice: outside), .confirm, said)
        }
        for said in ["응", "yes", "보내", "아니 맞아", "그게 맞는지 모르겠어", "첫 번째", "that's not right", "안 맞아"] {
            XCTAssertNil(ArisRecipientSaid.read(said, choice: outside), said)
        }
        XCTAssertNil(ArisRecipientSaid.read("맞아", choice: outside.confirming()!))
    }

    // MARK: The attestation the yes carries

    func testAttestationRoundTripsAndIsChecked() {
        let attest = ArisRecipientAttest(key: "to", query: "민지", handle: "minji.lee@icloud.com", name: "이민지", how: .picked)
        XCTAssertEqual(ArisRecipientAttest.parse(attest.json), attest)
        XCTAssertNil(ArisRecipientAttest.parse(["key": "to", "query": "민지", "handle": "a\u{0007}b", "name": "x", "how": "picked"]))
        XCTAssertNil(ArisRecipientAttest.parse(["key": "to", "query": "민지", "handle": "-rf", "name": "x", "how": "picked"]))
        XCTAssertNil(ArisRecipientAttest.parse(["key": "to", "query": "민지", "handle": String(repeating: "a", count: 300), "name": "x", "how": "picked"]))
        XCTAssertNil(ArisRecipientAttest.parse(["key": "to", "query": "민지", "handle": "a@b.com", "name": "x", "how": "guessed"]))
        XCTAssertNil(ArisRecipientAttest.parse("nope"))
        // It fits only the card's own recipient value and the value that goes out.
        XCTAssertTrue(attest.fits(value: "민지", edit: "minji.lee@icloud.com"))
        XCTAssertFalse(attest.fits(value: "아빠", edit: "minji.lee@icloud.com"))
        XCTAssertFalse(attest.fits(value: "민지", edit: "evil@example.com"))
        XCTAssertFalse(attest.fits(value: nil, edit: "minji.lee@icloud.com"))
        let same = ArisRecipientAttest(key: "to", query: "엄마", handle: "엄마", name: "엄마", how: .confirmed)
        XCTAssertTrue(same.fits(value: "엄마", edit: nil))
        XCTAssertFalse(attest.fits(value: "민지", edit: nil))
    }

    func testPicksAreOneShotAndExpire() {
        let picks = ArisRecipientPicks()
        let now = Date(timeIntervalSince1970: 1_000)
        picks.note(key: "to", from: "민지", to: "minji.lee@icloud.com", now: now)
        XCTAssertFalse(picks.take(key: "to", from: "민지", to: "evil@example.com", now: now))
        XCTAssertFalse(picks.take(key: "cc", from: "민지", to: "minji.lee@icloud.com", now: now))
        XCTAssertTrue(picks.take(key: "to", from: "민지", to: "minji.lee@icloud.com", now: now))
        XCTAssertFalse(picks.take(key: "to", from: "민지", to: "minji.lee@icloud.com", now: now))
        picks.note(key: "to", from: "민지", to: "minji.lee@icloud.com", now: now)
        XCTAssertFalse(picks.take(key: "to", from: "민지", to: "minji.lee@icloud.com", now: now.addingTimeInterval(ArisRecipientPicks.lifetime + 1)))
    }

    // MARK: Copy

    func testCopyInKoreanAndEnglish() {
        let many = three
        XCTAssertEqual(ArisRecipientWords.ask(many, english: false), "“민지” 세 명 중에서 골라 주세요")
        XCTAssertEqual(ArisRecipientWords.ask(many, english: true), "There are three “민지”s. Who should get it?")
        XCTAssertEqual(ArisRecipientWords.nudge(many, english: false), "먼저 받는 사람을 골라 주세요")
        XCTAssertEqual(ArisRecipientWords.nudge(many, english: true), "Pick who it goes to first")
        XCTAssertEqual(ArisRecipientWords.hearing(many, english: false), "듣는 중 · “첫 번째”나 이름을 말해 주세요")
        XCTAssertEqual(ArisRecipientWords.hearing(many, english: true), "Listening · say “the first one” or a name")
        let picked = many.picking(1)!
        XCTAssertEqual(ArisRecipientWords.sure(picked, english: false), "“두 번째”로 골랐어요")
        XCTAssertEqual(ArisRecipientWords.sure(picked, english: true), "Picked “the second one”")
        XCTAssertEqual(ArisRecipientWords.change(picked, english: false), "다른 민지 2명")
        XCTAssertEqual(ArisRecipientWords.change(picked, english: true), "Change")
        let one = ArisRecipientResolver.resolve(target("엄마"), people: [mom], readable: true)
        XCTAssertEqual(ArisRecipientWords.sure(one, english: false), "연락처에서 찾은 한 명")
        XCTAssertEqual(ArisRecipientWords.sure(one, english: true), "Found in Contacts")
        let outside = ArisRecipientResolver.resolve(target("jw@example.com", .mail), people: [], readable: true)
        XCTAssertEqual(ArisRecipientWords.ask(outside, english: false), "“jw@example.com”은 연락처에 없어요")
        XCTAssertEqual(ArisRecipientWords.ask(outside, english: true), "“jw@example.com” isn’t in Contacts")
        XCTAssertEqual(ArisRecipientWords.confirmButton(english: false), "맞아요")
        XCTAssertEqual(ArisRecipientWords.confirmButton(english: true), "That’s them")
        XCTAssertEqual(ArisRecipientWords.nudge(outside, english: true), "Check who it is first")
        XCTAssertEqual(ArisRecipientWords.hearing(outside, english: false), "듣는 중 · 맞으면 “맞아”")
        XCTAssertEqual(ArisRecipientWords.sure(outside.confirming()!, english: false), "맞다고 확인했어요")
        XCTAssertEqual(ArisRecipientWords.source(.message, english: false), "메시지")
        XCTAssertEqual(ArisRecipientWords.source(.mail, english: true), "Mail")
        let blind = ArisRecipientResolver.resolve(target("엄마"), people: [], readable: false)
        XCTAssertEqual(ArisRecipientWords.ask(blind, english: false), "연락처를 볼 수 없어서 확인 전이에요")
        XCTAssertEqual(ArisRecipientWords.ask(blind, english: true), "Can’t see Contacts, so check who this is")
    }
}
