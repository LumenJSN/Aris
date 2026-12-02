// Tests for jv-fix133a: three low findings of the eighteenth real-screen VM check of 1.3.2 (205957a5), for the next
// version. E1u/E1pu: after "이 문서 글 전부 지워 줘" the undo card said "Text erased: TextEdit" and the reply said "TextEdit에 바꿔
// 넣은 글을 원래 글로 되돌렸어요" (a replace's words). R1s/R1s3: "make its whole text 'value eighteen'" as a set-value was
// refused with "the words didn't ask for all of it". R2e: "replace banana with cherry" went to the quick brain with no
// look, which said nothing about a banana was open. The desktop calls run on desktop-v2-tests' rig (fake Peekaboo,
// recorded fixtures) with TextEdit's shape; the funnel on funnel-tests' stub host. Nothing touches a real app, the
// screen or ~/.config/aris. Called from main.swift; uses its check().
import CoreGraphics
import Foundation

func runFix133aTests() {
    fix133aEraseUndoWordsTests()
    fix133aEraseUndoLogTests()
    fix133aWholeTextWordsTests()
    fix133aWholeTextSetValueTests()
    fix133aPartStillRefusedTests()
    fix133aReplaceWordsTests()
    fix133aReplaceRoutesTests()
    fix133aReplaceLookSourceTests()
}

private let f133aEdit = ArisDesktopTarget(name: "TextEdit", bundle: "com.apple.TextEdit", pid: 4242, known: true, never: false, browser: false, sending: false,
                                          appleSigned: true)
private let f133aWindow = ArisDesktopWindow(id: 9189, frame: CGRect(x: 80, y: 329, width: 1040, height: 720), title: "Untitled")
private let f133aDoc = "apple banana grape\nsecond line of text."

private func f133aRig() -> V2Rig {
    let rig = V2Rig()
    rig.apps.apps["textedit"] = f133aEdit
    rig.apps.apps["com.apple.textedit"] = f133aEdit
    rig.windows.byPid[4242] = [f133aWindow]
    return rig
}

/// see-chat as TextEdit's Untitled: its text view (elem_59, a text area as TextEdit's is) holds `value`, the caret at the end.
private func f133aLook(_ value: String) -> Data {
    guard var object = (try? JSONSerialization.jsonObject(with: v2pb("see-chat"))) as? [String: Any], var data = object["data"] as? [String: Any] else { return Data() }
    data["application_name"] = "TextEdit"
    data["window_title"] = "Untitled"
    data["focused_element"] = ["frame": [[461, 1015], [586, 24]], "processIdentifier": 4242, "role": "AXTextArea", "windowID": 9189]
    var list = data["ui_elements"] as? [[String: Any]] ?? []
    for index in list.indices where list[index]["id"] as? String == "elem_59" {
        list[index]["value"] = value
        list[index]["role"] = "textArea"
        list[index]["role_description"] = "text entry area"
        list[index]["label"] = "Untitled text"
        list[index]["description"] = "Untitled text"
        list[index]["selected_text_range"] = ["location": value.utf16.count, "length": 0]
    }
    data["ui_elements"] = list
    object["data"] = data
    return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
}

/// A live screen turn (as the VM's), every card answered yes.
private final class F133aTurn: ArisDesktopTurn {
    let brain: ArisBrain = .api
    let ledger = ArisComputerUseLedger()
    var brainName: String { "api" }
    var handsFree = false
    var isTask = false
    var screen = true
    var relayed = false
    var request = ""
    var critical: Bool { true }
    var live: Bool { true }
    private let lock = NSLock()
    private var _cards: [ArisMCPCard] = []
    private var steps = 0
    var cards: [ArisMCPCard] { lock.withLock { _cards } }
    var taint: ArisTaint { .none }
    func taint(forApp app: String) -> ArisTaint { .none }
    func markAppRead(_ app: String) {}
    func takeOutsideText() {}
    func ask(_ card: ArisMCPCard, answer done: @escaping (ArisMCPAnswer) -> Void) {
        lock.withLock { _cards.append(card) }
        done(.yes([:]))
    }
    func judgeRead(_ call: ArisReadCall, done: @escaping (ArisReadVerdict) -> Void) { done(.ok) }
    func quiet(_ status: String) {}
    func audit(_ fields: [String: String]) {}
    func operating(_ target: ArisOperatingTarget) {}
    func desktopStep() -> Int { lock.withLock { steps += 1; return steps } }
    func noteDesktopAction(_ note: Result<ArisSavedStep, ArisSavedStepsRefusal>) {}
}

private func f133aTurn(_ request: String) -> F133aTurn {
    let turn = F133aTurn()
    turn.request = request
    turn.ledger.startTurn()
    return turn
}

/// One desktop call, with the ledger kept as ArisDesktopRoutes keeps it for an action.
private func f133aRun(_ rig: V2Rig, _ words: [String], text: String? = nil, turn: F133aTurn) -> ArisMCPOutcome {
    let action = ArisDesktopHonesty.isAction(words)
    if action { turn.ledger.noteActionStarted() }
    let box = V2Box()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { rig.engine.handle(words, text: text, turn: turn) { box.set($0); done.signal() } }
    _ = done.wait(timeout: .now() + 60)
    let outcome = box.value ?? .failed("no answer")
    if action { turn.ledger.noteActionEnded(ok: outcome.status == 0) }
    return outcome
}

/// `desktop see --app TextEdit` then `desktop set-value <its text view> --stdin` with `text`, the field reading `after`.
private func f133aSetValue(_ rig: V2Rig, _ text: String, after: String, turn: F133aTurn) -> ArisMCPOutcome {
    rig.queueData([("see", f133aLook(f133aDoc))])
    let seen = f133aRun(rig, ["see", "--app", "TextEdit"], turn: turn)
    let ref = rig.ref("Untitled text", in: seen.output) ?? "@none:e1"
    rig.queueData([("see", f133aLook(f133aDoc)), ("set-value", v2pb("setvalue")), ("see", f133aLook(after))])
    return f133aRun(rig, ["set-value", ref, "--stdin"], text: text, turn: turn)
}

private func f133aCard(_ card: ArisMCPCard) -> String { card.title + "\n" + (card.full ?? card.detail) }

/// The undo folder for one test, put back after; `perform` stands in for the live text undo.
private func f133aWithUndo(_ body: () -> Void) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aris-fix133a-undo-\(UUID().uuidString)")
    let before = ArisDesktopUndoLog.folder, performer = ArisDesktopUndoLog.perform
    ArisDesktopUndoLog.folder = folder
    ArisDesktopUndoLog.perform = { _, _, _ in }
    defer {
        ArisDesktopUndoLog.folder = before
        ArisDesktopUndoLog.perform = performer
        try? FileManager.default.removeItem(at: folder)
    }
    body()
}

// MARK: - 1. The undo of an erase says the erased text is back, never a replace's words (E1u, E1pu)

private func fix133aEraseUndoWordsTests() {
    let erased = ArisUndoWords.note(reply: ["summary": "글 지움: TextEdit", "undid": "erased\tTextEdit"]) ?? ""
    check(ArisUndoWords.parse(erased)?.undid == [ArisUndoWords.Undid(kind: "erased", app: "TextEdit")],
          "fix133a erase: the erase's kind is read from the undo's note (\(String(describing: ArisUndoWords.parse(erased))))")
    let korean = ArisUndoWords.doneReply(erased, summary: "글 지움: TextEdit", korean: true)
    let english = ArisUndoWords.doneReply(erased, summary: "글 지움: TextEdit", korean: false)
    check(korean == "TextEdit에서 지운 글을 되돌려 놓았어요." && english == "Put back the text I erased in TextEdit.",
          "fix133a erase: the reply says the erased text is back (E1u: \(korean) / \(english))")
    check(!korean.contains("바꿔 넣은") && !english.contains("replaced"), "fix133a erase: never a replace's words for an erase")
    // A replace and a typing are said as before.
    let replaced = ArisUndoWords.note(reply: ["undid": "restored\tTextEdit"]) ?? ""
    check(ArisUndoWords.doneReply(replaced, summary: "글 바꿈: TextEdit", korean: true) == "TextEdit에 바꿔 넣은 글을 원래 글로 되돌렸어요."
          && ArisUndoWords.doneReply(replaced, summary: "글 바꿈: TextEdit", korean: false) == "Put back the text I replaced in TextEdit.",
          "fix133a erase: a replace's undo keeps its own words")
    let typed = ArisUndoWords.note(reply: ["undid": "typed\tTextEdit"]) ?? ""
    check(ArisUndoWords.doneReply(typed, summary: "입력: TextEdit", korean: true) == "TextEdit에 입력한 글을 지웠어요.",
          "fix133a erase: a typing's undo keeps its own words")
    // What stays after a taught run's partial undo still follows the erase's line.
    let kept = ArisUndoWords.note(reply: ["undid": "erased\tTextEdit", "kept": "other"]) ?? ""
    check(ArisUndoWords.doneReply(kept, summary: "글 지움: TextEdit", korean: true) == "TextEdit에서 지운 글을 되돌려 놓았어요. 나머지 단계는 그대로 있어요.",
          "fix133a erase: what stays is said after it (\(ArisUndoWords.doneReply(kept, summary: "글 지움: TextEdit", korean: true)))")
}

private func fix133aEraseUndoLogTests() {
    // The helper's undo of each kind it keeps answers with that kind, so the reply matches the card (E1u).
    f133aWithUndo {
        guard let store = ArisDesktopUndoLog.store, let copy = store.keep(data: Data(f133aDoc.utf8)) else {
            return check(false, "fix133a log: an undo store")
        }
        let erase = ArisApps.TextUndo.replaced(app: "TextEdit", bundle: "com.apple.TextEdit", role: "textArea", label: "Untitled text",
                                               before: f133aDoc, after: "", copy: copy)
        let replace = ArisApps.TextUndo.replaced(app: "TextEdit", bundle: "com.apple.TextEdit", role: "textArea", label: "Untitled text",
                                                 before: f133aDoc, after: "value eighteen", copy: copy)
        let typing = ArisApps.TextUndo.recipe(app: "TextEdit", bundle: "com.apple.TextEdit", role: "textArea", label: "Untitled text",
                                              before: f133aDoc, after: f133aDoc + " more")
        var said: [String] = []
        for (recipe, replaced, typed) in [(erase, true, false), (replace, true, true), (typing, false, true)] {
            guard let recipe, let id = ArisDesktopUndoLog.add(app: "TextEdit", summary: ArisDesktopUndoLog.summary(app: "TextEdit", replaced: replaced, typed: typed),
                                                               recipe: recipe) else { return check(false, "fix133a log: an entry kept") }
            guard let answer = ArisDesktopUndoLog.undo(id: id, store: store), answer.status == 200,
                  let reply = (try? JSONSerialization.jsonObject(with: Data(answer.body.utf8))) as? [String: Any] else {
                return check(false, "fix133a log: the undo answered")
            }
            said.append(reply["undid"] as? String ?? "")
            let summary = reply["summary"] as? String ?? ""
            let line = ArisUndoWords.doneReply(ArisUndoWords.note(reply: reply) ?? "", summary: summary, korean: true)
            if !replaced {
                check(line == "TextEdit에 입력한 글을 지웠어요.", "fix133a log: a typing's undo (\(line))")
            } else if typed {
                check(line == "TextEdit에 바꿔 넣은 글을 원래 글로 되돌렸어요.", "fix133a log: a replace's undo (\(line))")
            } else {
                check(summary == "글 지움: TextEdit" && line == "TextEdit에서 지운 글을 되돌려 놓았어요.",
                      "fix133a log: an erase's undo is said as the erased text put back, as its card names it (\(summary), \(line))")
            }
        }
        check(said == ["erased\tTextEdit", "restored\tTextEdit", "typed\tTextEdit"], "fix133a log: the kinds an undo names (\(said))")
    }
}

// MARK: - 2. A set-value whose words name all of the text goes on the replace card (R1s, R1s3)

private let f133aWhole = [
    "Use set-value on this TextEdit document's text area to make its whole text 'value eighteen'",
    "Use aris-tools set-value on this TextEdit document's text area to make its whole text 'value eighteen'",
    "make the entire text 'value eighteen'", "set all the text to 'value eighteen'", "set all of the text to 'value eighteen'",
    "make everything in it say 'value eighteen'", "make the whole document 'value eighteen'",
    "전부 '값 십팔'로 해 줘", "이 문서 내용을 전부 '값 십팔'로 만들어 줘", "전체를 '값 십팔'로 설정해 줘", "모두 '값 십팔'로 채워 줘", "다 지우고 '값 십팔' 넣어 줘",
]

private let f133aPart = [
    "이거 '체리'로 바꿔 줘", "replace banana with cherry", "change this word", "Replace banana with cherry", "banana를 cherry로 바꿔 줘",
    "제목을 '새 제목'으로 바꿔 줘", "이 문서에 '안녕'이라고 써 줘", "replace all occurrences of cat with dog", "delete the last word and type hi",
    "이 단어 지우고 '사과'라고 써 줘", "change the first word to cherry", "fix the typo in the second line",
]

private func fix133aWholeTextWordsTests() {
    check(f133aWhole.allSatisfy(ArisDesktopBatch.namesAllText),
          "fix133a whole: words that name all of the text are told (\(f133aWhole.filter { !ArisDesktopBatch.namesAllText($0) }))")
    check(!f133aPart.contains(where: ArisDesktopBatch.namesAllText),
          "fix133a whole: words that change a part are not (\(f133aPart.filter(ArisDesktopBatch.namesAllText)))")
    // Every erase-all the guard took before still counts.
    let before = ["이 문서 글 전부 지우고 '교체된 내용'이라고 써 줘", "다 지우고 '새 글' 입력해 줘", "싹 지우고 안녕이라고 써 줘", "내용을 전부 '새 글'로 바꿔 줘",
                  "Delete all the text in this document and write 'replaced content'", "replace everything with hello", "clear the whole document and type hi",
                  "TextEdit에서 command+A로 전체 선택한 다음 '새 글 15'라고 입력해 줘", "select all and type hello"]
    check(before.allSatisfy(ArisDesktopBatch.namesAllText), "fix133a whole: what asksToReplaceAll took still counts (\(before.filter { !ArisDesktopBatch.namesAllText($0) }))")
    // The caret path's own test is unchanged: a type on a bare caret widens to everything only for replace-all words.
    check(!ArisDesktopBatch.asksToReplaceAll("이거 '체리'로 바꿔 줘") && !ArisDesktopBatch.asksToReplaceAll("Replace banana with cherry"),
          "fix133a whole: the caret path's narrowing stays (fix132b)")
}

private func fix133aWholeTextSetValueTests() {
    for (request, value) in [(f133aWhole[0], "value eighteen"), (f133aWhole[1], "value eighteen"), ("set all the text to 'value eighteen'", "value eighteen"),
                             ("이 문서 내용을 전부 '값 십팔'로 만들어 줘", "값 십팔"), ("다 지우고 '값 십팔' 넣어 줘", "값 십팔")] {
        f133aWithUndo {
            let rig = f133aRig()
            let turn = f133aTurn(request)
            let set = f133aSetValue(rig, value, after: value, turn: turn)
            let shown = turn.cards.map(f133aCard)
            let korean = request.range(of: "[가-힣]", options: .regularExpression) != nil
            let erased = (korean ? "지워지는 글:\n" : "Text that is erased:\n") + f133aDoc
            check(set.status == 0 && rig.calls.contains { $0.hasPrefix("set-value") },
                  "fix133a whole: “\(request)” sets the value on its yes (R1s: \(set.output.prefix(200)), \(rig.calls))")
            check(turn.cards.count == 1 && shown.first?.contains(erased) == true && shown.first?.contains(value) == true && shown.first?.contains("⚠️") == true,
                  "fix133a whole: on the replace card that shows the text it erases (\(shown))")
            let rows = ArisDesktopUndoLog.rows(today: false)
            check(rows.count == 1 && rows.first?["summary"] as? String == "글 바꿈: TextEdit" && rows.first?["undoable"] as? Bool == true,
                  "fix133a whole: and it is kept for Aris's undo (\(rows))")
        }
    }
}

private func fix133aPartStillRefusedTests() {
    // fix132c's narrowing stays: a part to change, done as a set-value that drops most of the text, is refused with no card.
    for (request, value) in [("이거 '체리'로 바꿔 줘", "체리"), ("replace banana with cherry", "cherry"), ("change this word", "cherry"),
                             ("이 문서에 '안녕'이라고 써 줘", "안녕")] {
        let rig = f133aRig()
        let turn = f133aTurn(request)
        let refused = f133aSetValue(rig, value, after: value, turn: turn)
        check(refused.status != 0 && refused.output.contains(ArisDesktopErase.partialSetValueLine) && turn.cards.isEmpty
              && !rig.calls.contains { $0.hasPrefix("set-value") },
              "fix133a part: “\(request)” as a set-value that drops most of the text is still refused, no card (\(refused.output.prefix(160)), \(turn.cards.map(f133aCard)))")
    }
    // An edit of one word that keeps the rest is the replace card, as before.
    f133aWithUndo {
        let rig = f133aRig()
        let turn = f133aTurn("replace banana with cherry")
        let edited = "apple cherry grape\nsecond line of text."
        let set = f133aSetValue(rig, edited, after: edited, turn: turn)
        check(set.status == 0 && turn.cards.count == 1 && ArisDesktopUndoLog.rows(today: false).count == 1,
              "fix133a part: a set-value that keeps most of the text is the replace card, kept for undo (\(set.output.prefix(160)))")
    }
}

// MARK: - 3. "replace X with Y" with a field in front looks at the window first (R2e)

private func fix133aReplaceWordsTests() {
    let replaces = ["replace banana with cherry", "Replace 'banana' with 'cherry'", "please replace the word banana with cherry", "swap banana for cherry",
                    "바나나를 체리로 바꿔 줘", "banana를 cherry로 바꿔 줘", "'바나나'를 '체리'로 바꿔줘", "첫 줄의 바나나를 체리로 고쳐 줘", "사과를 배로 교체해 줘"]
    // "change X to Y" is as often talk: never taken for a replace (fewer cards in an ordinary conversation).
    let others = ["오늘 날씨 어때", "모델 오퍼스로 바꿔", "지금 몇 시야?", "what's the capital of france", "replace", "바꿔 줘", "다음 곡으로 바꿔 줘",
                  "how do I change my password", "체리 맛있어?", "change jobs to something else", "change banana to cherry",
                  "I want to change my diet to something healthier"]
    check(replaces.allSatisfy(ArisDeixis.replacesNamedText), "fix133a words: a replace of named text is told (\(replaces.filter { !ArisDeixis.replacesNamedText($0) }))")
    check(!others.contains(where: ArisDeixis.replacesNamedText), "fix133a words: other words are not (\(others.filter(ArisDeixis.replacesNamedText)))")
    // The look goes along for these words only when a field in front takes text; words that point at the screen always.
    check(ArisDeixis.keepsLook("replace banana with cherry", fieldInFront: true) && !ArisDeixis.keepsLook("replace banana with cherry", fieldInFront: false)
          && ArisDeixis.keepsLook("바나나를 체리로 바꿔 줘", fieldInFront: true) && !ArisDeixis.keepsLook("바나나를 체리로 바꿔 줘", fieldInFront: false),
          "fix133a words: a replace's look goes along only with a field in front that takes text")
    check(ArisDeixis.keepsLook("이 화면 뭐야", fieldInFront: false) && ArisDeixis.keepsLook("이거 '체리'로 바꿔 줘", fieldInFront: false)
          && !ArisDeixis.keepsLook("오늘 날씨 어때", fieldInFront: true) && !ArisDeixis.keepsLook("change jobs to something else", fieldInFront: true),
          "fix133a words: words that point at the screen keep their look as before; other words have none")
}

private final class F133aFlag: @unchecked Sendable { var done = false }

private func fix133aReplaceRoutesTests() {
    let flag = F133aFlag()
    Task { @MainActor in
        for said in ["replace banana with cherry", "바나나를 체리로 바꿔 줘", "Replace 'banana' with 'cherry'"] {
            let found = await funnelBranch(said, .plain)
            check(found.branch == "screen", "fix133a route: “\(said)” goes to the screen's turn, which looks first (R2e: \(found.branch))")
        }
        // Everything else as before.
        // "change X to Y" talk stays the brain's: no look, no screen text, no extra cards.
        for said in ["change jobs to something else", "change banana to cherry"] {
            let found = await funnelBranch(said, .plain)
            check(found.branch == "brain", "fix133a route: “\(said)” is not taken to the screen (got \(found.branch))")
        }
        for (said, branch) in [("오늘 날씨 어때", "brain"), ("모델 오퍼스로 바꿔", "modelChange"), ("이 화면 뭐야", "screen"), ("지금 몇 시야", "onMac")] {
            let found = await funnelBranch(said, .plain)
            check(found.branch == branch, "fix133a route: “\(said)” -> \(branch) as before (got \(found.branch))")
        }
        flag.done = true
    }
    while !flag.done { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
}

private func f133aSource(_ path: String) -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("..")
    return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
}

private func fix133aReplaceLookSourceTests() {
    let look = f133aSource("Aris/private/Aris/ArisController+Look.swift")
    check(look.contains("ArisDeixis.replacesNamedText(text)") && look.contains("ArisDeixis.keepsLook(text, fieldInFront:"),
          "fix133a look: the screen's turn looks for a replace too, and keeps the look only by keepsLook")
    let funnel = f133aSource("Aris/private/Aris/Routing/ArisTurnFunnel.swift")
    check(funnel.contains("ArisDeixis.replacesNamedText(heard.unmarked)"), "fix133a look: the screen's handler takes a replace of named text")
    let early = f133aSource("Aris/private/Aris/ArisController+Endpoint.swift")
    check(early.contains("!ArisDeixis.replacesNamedText(text)"), "fix133a look: a replace is never sent early as a plain question")
    // No background polling for it: the look is the turn's own, asked once.
    check(!look.contains("Timer.scheduledTimer") && !look.contains("while true"), "fix133a look: nothing polls")
}
