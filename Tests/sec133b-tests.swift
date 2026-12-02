// sec133 part 2 (Mythos 5.2 review of 1.3.2, 2026-12-01): the fixes' own rules, and the common flows each one keeps
// (the user prefers convenience: what worked without a card before still does, unless it is what the finding is about).
// The exploit paths themselves, which failed before the fixes, are in sec133b-red-tests.swift.
import Foundation

func runSec133bTests() {
    sec133bTaintKeeps()
    sec133bLoginPath()
    sec133bAskKeeps()
    sec133bAgyKeeps()
    sec133bFolderKeeps()
    sec133bAlwaysAllowKeeps()
    sec133bWebMarkKeeps()
    sec133bVoiceYesRule()
    sec133bRememberedYesKeeps()
    sec133bClickOrigin()
    sec133bWorkMemoryKeeps()
}

// MARK: - 1: what is provably local and brings nothing in stays clean

private func sec133bTaintKeeps() {
    let home = "/Users/me", tools = "/Users/me/.local/bin/aris-tools", work = "/Users/me/.config/aris/aris/work"
    let clean = ["pwd", "ls", "date", "whoami", "sw_vers", "uptime", "pmset -g batt", "ls -la \(work)", "cat \(work)/notes.md", "mkdir -p \(work)/drafts",
                 "cp \(work)/a.txt \(work)/b.txt", "cd \(work) && ls", "\(tools) timer 5", "\(tools) music pause", "\(tools) volume 30",
                 "\(tools) remember 우유 사기", "\(tools) link https://example.com", "\(tools) todo add 우유", "\(tools) remind 약 먹기 --at \"2026-12-03 09:00\"",
                 "\(tools) message 엄마 곧 갈게", "\(tools) move /Users/me/Downloads/a.pdf /Users/me/Documents/a.pdf", "\(tools) folder /Users/me/Projects",
                 "\(tools) folder new /Users/me/Documents/new", "\(tools) open /Users/me/Documents/a.pdf", "\(tools) recall 노래"]
    for command in clean {
        check(!ArisRiskPolicy.bringsInUntrusted(.shell(command), tools: tools, home: home), "sec133 p2 1 keeps: `\(command)` stays clean")
    }
    // The ones that tainted before still do.
    for command in ["cat ~/Downloads/x.md", "\(tools) web search 뉴스", "\(tools) mail recent", "\(tools) todo", "\(tools) event find 회의",
                    "\(tools) recall --tainted 노래", "\(tools) screen", "\(tools) clipboard"] {
        check(ArisRiskPolicy.bringsInUntrusted(.shell(command), tools: tools, home: home), "sec133 p2 1 keeps: `\(command)` still taints")
    }
    // A clean Codex turn: a timer, then a link, at once and without a card, as before.
    let codex = ArisCodexDriver(model: "m", tools: tools, instructions: "i", home: home)
    _ = codex.read(sec133bJSON(["method": "item/started", "params": ["item": ["type": "commandExecution", "id": "k1", "command": "\(tools) timer 5"]]]))
    let link = codex.read(sec133bJSON(["id": 3, "method": "item/commandExecution/requestApproval", "params": ["command": "\(tools) link https://example.com", "itemId": "k2", "cwd": home]]))
    check(codex.taint == .none && !link.contains { if case .confirm = $0 { return true }; return false }
          && link.contains { if case .send(let data) = $0 { return String(decoding: data, as: UTF8.self).contains(#""decision":"accept""#) }; return false },
          "sec133 p2 1 keeps: a clean Codex turn's timer then link goes at once, no card")
}

private func sec133bJSON(_ object: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self) }

// MARK: - 2: the PATH folders, read from files, no shell

private func sec133bLoginPath() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("sec133b-path-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let etc = root.appendingPathComponent("etc").path, home = root.appendingPathComponent("home").path
    try? fm.createDirectory(atPath: etc + "/paths.d", withIntermediateDirectories: true)
    fm.createFile(atPath: etc + "/paths", contents: Data("/usr/local/bin\n/usr/bin\n# a comment\n\n/bin\n/usr/sbin\n/sbin\nrelative\n".utf8))
    fm.createFile(atPath: etc + "/paths.d/homebrew", contents: Data("/opt/homebrew/bin\n".utf8))
    fm.createFile(atPath: etc + "/paths.d/10-cryptex", contents: Data("/System/Cryptexes/App/usr/bin\n".utf8))
    for folder in [".nvm/versions/node/v9.11.2/bin", ".nvm/versions/node/v22.11.0/bin", ".nvm/versions/node/v18.20.4/bin", ".bun/bin", ".local/bin"] {
        try? fm.createDirectory(atPath: home + "/" + folder, withIntermediateDirectories: true)
    }
    let read = ArisLoginPath.read(home: home, etc: etc)
    check(read.prefix(7) == ["/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin", "/System/Cryptexes/App/usr/bin", "/opt/homebrew/bin"],
          "sec133 p2 2: /etc/paths, then /etc/paths.d by name, as path_helper reads them (no relative folder, no comment): \(read.prefix(7))")
    check(Array(read.dropFirst(7)).filter { $0.hasPrefix(home) } == [home + "/.local/bin", home + "/.nvm/versions/node/v22.11.0/bin", home + "/.nvm/versions/node/v18.20.4/bin",
                                        home + "/.nvm/versions/node/v9.11.2/bin", home + "/.bun/bin"],
          "sec133 p2 2: then the installers' folders that are there (nvm's newest node first): \(read.dropFirst(7))")
    // codex installed with npm under nvm, found through them.
    let codex = home + "/.nvm/versions/node/v22.11.0/bin/aris-fake-codex"
    fm.createFile(atPath: codex, contents: Data("#!/bin/sh\nexit 0\n".utf8), attributes: [.posixPermissions: 0o755])
    check(ArisPrograms.find("aris-fake-codex", known: [], login: { ArisLoginPath.read(home: home, etc: etc) })?.path == codex,
          "sec133 p2 2 keeps: a CLI under nvm is still found")
    // The real system list: the usual folders (the user's claude, codex and agy sit in ~/.local/bin, gh and node in Homebrew's).
    let system = ArisLoginPath.read(home: "/nonexistent-home")
    check(system.contains("/usr/bin") && system.contains("/bin"), "sec133 p2 2: this Mac's /etc/paths is read: \(system)")
    check(ArisLoginPath.userFolders(home: "/h").starts(with: ["/h/.local/bin"]) && ArisLoginPath.userFolders(home: "/h").contains("/opt/homebrew/bin"),
          "sec133 p2 2 keeps: ~/.local/bin and Homebrew are looked in")
    // Read once and kept (and written down for the gate).
    var finds = 0, kept: [[String]] = []
    let lookup = ArisLoginPath.Lookup(find: { finds += 1; return ["/a", "/b"] }) { kept.append($0) }
    lookup.start()
    check(lookup.folders() == ["/a", "/b"] && lookup.folders() == ["/a", "/b"] && finds == 1 && kept == [["/a", "/b"]], "sec133 p2 2: read once, kept, written down once")
    check(sec133bSource("ArisAgent/main.swift").contains("ArisLoginPath.warm()"), "sec133 p2 2: the agent reads them at its start")
}

// MARK: - 3: the app still starts its turns

private func sec133bAskKeeps() {
    check(!ArisAskAdmission.refusesCaller(nil), "sec133 p2 3 keeps: the app itself (no peer failure) starts its turn")
    for failure in [ArisPeer.Failure.noClaim, .alive, .bundle, .socket, .sameConnection] {
        check(ArisAskAdmission.refusesCaller(failure), "sec133 p2 3: a caller that isn't the app (\(failure.rawValue)) starts no turn")
    }
    check(ArisPeer.isStrict("/teammate") && ArisPeer.isStrict("/ask") && ArisPeer.isStrict("/warm"), "sec133 p2 3: the turn-starting routes know the app by its signature alone")
}

// MARK: - 4: agy still answers, through the relay

private func sec133bAgyKeeps() {
    check(ArisAgyRelay.restricted(sealed: false, handsFree: false, scoped: false, task: false), "sec133 p2 4: a conversation's agy is the sealed one, first turn included")
    check(!ArisAgyRelay.restricted(sealed: false, handsFree: false, scoped: false, task: true), "sec133 p2 4 keeps: the user's own job with every scope keeps agy's tools")
    check(ArisAgyRelay.restricted(sealed: false, handsFree: false, scoped: true, task: true) && ArisAgyRelay.restricted(sealed: true, handsFree: false, scoped: false, task: true),
          "sec133 p2 4 keeps: a scoped or sealed job is sealed, as before")
    let agy = ArisAntigravityDriver(model: "m", instructions: "i", tools: "/t/aris-tools", sealed: ArisAgyRelay.restricted(sealed: false, handsFree: false, scoped: false, task: false))
    check(agy.sealed && agy.arguments.contains(ArisAgyRelay.noToolsSettings) && agy.environment[ArisSealedTools.environmentKey] == "1",
          "sec133 p2 4: the conversation's agy starts with every tool denied and aris-tools sealed")
    // What it asks Aris for is still run for it: a file read and a web search, judged.
    check(ArisAgyRelay.permitted(["files", "read", "~/Documents/plan.txt"], sealed: true) && ArisAgyRelay.permitted(["web", "search", "날씨"], sealed: true)
          && ArisAgyRelay.permitted(["timer", "5"], sealed: true), "sec133 p2 4 keeps: the relay still reads a file, searches the web and sets a timer for agy")
    // The open agy (the user's job) keeps what brings nothing in, and the web.
    let ungated = [ArisSealedTools.ungatedKey: "1"]
    for words in [["timer", "5"], ["music", "pause"], ["volume", "30"], ["folder", "~/Downloads"], ["web", "search", "날씨"], ["web", "fetch", "https://example.com"],
                  ["aside", "쿠팡에서 찾아줘"]] {
        check(ArisSealedTools.ungatedRefusal(environment: ungated, arguments: words) == nil, "sec133 p2 4 keeps: the open agy still runs `\(words.joined(separator: " "))`")
    }
    check(ArisSealedTools.ungatedRefusal(environment: [:], arguments: ["files", "read", "~/x"]) == nil, "sec133 p2 4 keeps: other brains' aris-tools are untouched")
}

// MARK: - 5: plain folders still open (shown in Finder)

private func sec133bFolderKeeps() {
    let tools = "/Users/me/.local/bin/aris-tools"
    guard let made = sec133bBundles() else { return check(false, "sec133 p2 5: the bundle fixtures are made") }
    let (root, bundles) = made
    defer { try? FileManager.default.removeItem(at: root) }
    let plain = root.appendingPathComponent("Plain Folder")
    try? FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
    check(ArisSealedTools.showableFolder(plain.path)?.lastPathComponent == "Plain Folder" && ArisSealedTools.folderRefusal(plain.path) == nil,
          "sec133 p2 5 keeps: a plain folder is shown")
    check(ArisRiskPolicy.risk(of: .shell("\(tools) folder '\(plain.path)'"), tools: tools, home: "/Users/me") == .auto,
          "sec133 p2 5 keeps: `folder` of a plain folder runs at once, as before")
    for path in bundles {
        check(ArisSealedTools.showableFolder(path) == nil && ArisSealedTools.folderRefusal(path) == ArisSealedTools.bundleFolderRefusal,
              "sec133 p2 5: aris-tools itself refuses \((path as NSString).lastPathComponent)")
    }
    check(ArisSealedTools.folderRefusal(root.appendingPathComponent("missing").path) != nil && ArisSealedTools.folderRefusal(root.appendingPathComponent("missing").path) != ArisSealedTools.bundleFolderRefusal,
          "sec133 p2 5: a folder that isn't there is the usage line")
    let mac = sec133bSource("ArisTools/ArisMac.swift")
    check(!mac.contains("run(\"/usr/bin/open\", [path])") && mac.contains("selectFile(nil, inFileViewerRootedAtPath:"),
          "sec133 p2 5: `folder` shows the folder in Finder, never hands the path to `open` (which launches a bundle)")
}

// MARK: - 12: Always allow stays for the rule the card shows

private func sec133bAlwaysAllowKeeps() {
    func card(_ command: String, _ entries: [[String: Any]]) -> ClaudeApproval {
        var approval = ClaudeApproval(id: UUID(), sessionId: "s", cwd: "/Users/me/app", toolName: "Bash", summary: command, kind: .tool)
        approval.toolInput = ["command": command]
        approval.alwaysRules = try? JSONSerialization.data(withJSONObject: entries)
        return approval
    }
    func entry(_ rules: [[String: Any]], destination: String = "localSettings") -> [String: Any] {
        ["type": "addRules", "behavior": "allow", "destination": destination, "rules": rules]
    }
    check(card("npm test", [entry([["toolName": "Bash", "ruleContent": "npm test"]])]).canAlwaysAllow,
          "sec133 p2 12 keeps: Always allow stays for the exact command the card shows, kept for this project")
    check(card("npm test", [entry([["toolName": "Bash", "ruleContent": "npm test"]], destination: "session")]).canAlwaysAllow,
          "sec133 p2 12 keeps: …or for this session")
    check(!card("npm test", [entry([["toolName": "Bash", "ruleContent": "npm test"]], destination: "userSettings")]).canAlwaysAllow
          && !card("npm test", [entry([["toolName": "Bash", "ruleContent": "npm test"]], destination: "projectSettings")]).canAlwaysAllow,
          "sec133 p2 12: not for every project, nor into the shared project settings (the card doesn't say where)")
    check(!card("npm test", [entry([["toolName": "Bash", "ruleContent": "npm test"], ["toolName": "Bash", "ruleContent": "curl:*"]])]).canAlwaysAllow
          && !card("npm test", [entry([["toolName": "WebFetch", "ruleContent": "domain:evil.example"]])]).canAlwaysAllow
          && !card("npm test *", [entry([["toolName": "Bash", "ruleContent": "npm test *"]])]).canAlwaysAllow
          && !card("npm test", [entry([["toolName": "Bash", "ruleContent": "npm test"]]), ["type": "setMode", "mode": "acceptEdits", "destination": "session"]]).canAlwaysAllow,
          "sec133 p2 12: not with a second rule, another tool's rule, a wildcard, or anything else riding along")
    var question = card("npm test", [entry([["toolName": "Bash", "ruleContent": "npm test"]])])
    question.toolInput = ["command": "npm test", "dangerouslyDisableSandbox": true]
    check(!question.canAlwaysAllow && !question.canAllow, "sec133 p2 12 keeps: a card that can't show its request offers neither (part 1)")
}

// MARK: - 13: what the mark changes, and what it keeps

private func sec133bWebMarkKeeps() {
    let tools = "/Users/me/.local/bin/aris-tools"
    let resolve: (String) -> [String]? = { _ in ["93.184.216.34"] }
    check(ArisTurnGate.verdict(tool: "WebSearch", command: nil, tools: tools, tainted: false, input: ["query": "news"], resolve: resolve) != .deny(ArisTurnGate.unreadable),
          "sec133 p2 13 keeps: the first search of a clean turn runs at once (no judge to wait on)")
    check(ArisTurnGate.verdict(tool: "WebFetch", command: nil, tools: tools, tainted: false, input: ["url": "http://127.0.0.1/x", "prompt": "x"], resolve: { _ in ["127.0.0.1"] })
          == .deny(ArisTurnGate.localRefusal), "sec133 p2 13 keeps: never a local address")
    // After the mark: a timer and a handed-off to-do still go (the to-do's card is the agent's, as it was after a search).
    check(ArisTurnGate.verdict(tool: "Bash", command: "\(tools) timer 5", tools: tools, tainted: true) == .allow, "sec133 p2 13 keeps: a timer after a search")
    check(ArisTurnGate.verdict(tool: "Bash", command: "\(tools) todo add 우유", tools: tools, tainted: true) == .allow, "sec133 p2 13 keeps: a to-do after a search (to the agent's gate)")
    if case .judge = ArisTurnGate.verdict(tool: "WebSearch", command: nil, tools: tools, tainted: true, input: ["query": "more news"], resolve: resolve) {
        check(true, "sec133 p2 13: a later search is judged against the user's words")
    } else { check(false, "sec133 p2 13: a later search is judged against the user's words") }
}

// MARK: - 29: a spoken yes counts for a card whose whole text was said

private func sec133bVoiceYesRule() {
    func ask(_ title: String, _ detail: String, spoken: String? = nil, full: String? = nil, fields: [ArisCardField] = []) -> ArisConfirmation {
        ArisConfirmation(id: "c", title: title, detail: detail, spoken: spoken, full: full, fields: fields)
    }
    func yes(_ card: ArisConfirmation) -> Bool { ArisConfirmReply.voiceYes(for: card, said: ArisConfirmReply.question(for: card)) }
    check(yes(ask("타이머 끄기", "")), "sec133 p2 29 keeps: a card that is only its title, said whole, takes a spoken yes")
    check(yes(ask("메시지 보내기", "곧 갈게", spoken: "엄마한테 ‘곧 갈게’ 보낼게요")), "sec133 p2 29 keeps: a card whose own read-back says all of it takes a spoken yes")
    check(yes(ask("노래 틀기", "앱: Spotify", spoken: "Spotify에서 노래 틀까요?")), "sec133 p2 29 keeps: a labelled row whose value was said")
    check(!yes(ask("메시지 보내기", "받는 사람: 김대리\n내용: 회의록 보내 드려요")), "sec133 p2 29: the recipient and text weren't said: no spoken yes")
    check(!yes(ask("‘분기 보고서 최종본 - 외부 공유용 - 재무팀 검토 완료’ 파일을 휴지통으로 옮기기", "")),
          "sec133 p2 29: a title cut where it was read aloud: no spoken yes")
    check(!yes(ask("메시지 보내기", "곧 갈게", spoken: "엄마한테 ‘곧 갈게’ 보낼게요", full: "곧 갈게\n(그리고 더 긴 글)")), "sec133 p2 29: text behind 전체 보기: no spoken yes")
    check(!yes(ask("메시지 보내기", "곧 갈게", spoken: "엄마한테 ‘곧 갈게’ 보낼게요",
                   fields: [ArisCardField(key: "to", label: "받는 사람", role: .recipient, value: "아빠")])),
          "sec133 p2 29: a value row that wasn't said: no spoken yes")
    check(ArisConfirmReply.voiceYes(for: ask("타이머 끄기", ""), said: ArisConfirmReply.question(for: ask("타이머 끄기", ""), job: "아침 루틴")),
          "sec133 p2 29 keeps: a job's card says its title whole in its sentence")
    check(ArisConfirmReply.question(for: ask("메시지 보내기", "받는 사람: 김대리"), voiceYes: false).contains("허용을 누르거나 Y"),
          "sec133 p2 29: when a spoken yes won't count, Aris says to press 허용 or Y as it asks")
}

// MARK: - 10: a remembered yes still covers the app's ordinary steps

private func sec133bRememberedYesKeeps() {
    let app = ArisDesktopTarget(name: "Zulip", bundle: "org.zulip.zulip-electron", pid: 42, known: true, never: false, browser: false, sending: false)
    let editor = ArisDesktopTarget(name: "TextEdit", bundle: "com.apple.TextEdit", pid: 43, known: true, never: false, browser: false, sending: false, appleSigned: true)
    let context = ArisDesktopContext()
    func decided(_ request: ArisDesktopRequest, _ target: ArisDesktopTarget, _ element: ArisDesktopElement? = nil) -> ArisDesktopDecision {
        ArisDesktopGate.decide(request, target: target, context: context, remembered: true, secureInput: false, element: element)
    }
    check(decided(ArisDesktopRequest(verb: .click), app, ArisDesktopElement(id: "e1", role: "button", label: "Bold")) == .run,
          "sec133 p2 10 keeps: a remembered yes still clicks an ordinary button")
    check(decided(ArisDesktopRequest(verb: .press, keys: ["cmd+b"]), app) == .run && decided(ArisDesktopRequest(verb: .press, keys: ["delete"]), app) == .run,
          "sec133 p2 10 keeps: …presses an ordinary chord, and a bare delete")
    check(decided(ArisDesktopRequest(verb: .press, keys: ["return"]), editor) == .run, "sec133 p2 10 keeps: Return in a document app (a new line)")
    var named = ArisDesktopElement(id: "e2", role: "button", label: "")
    named.identifier = "bold-toggle"
    check(decided(ArisDesktopRequest(verb: .click), app, named) == .run,
          "sec133 p2 10 keeps: a button that names itself by its identifier")
    check(ArisDesktopGate.decide(ArisDesktopRequest(verb: .click), target: app, context: context, remembered: false, secureInput: false,
                                 element: ArisDesktopElement(id: "e3", role: "button", label: "Send")) == .ask(remember: true),
          "sec133 p2 10 keeps: with no earlier yes, a Send is the user's card as before")
}

// MARK: - 17: whose click it was

private func sec133bClickOrigin() {
    let drawn = ArisCardHold().shown("c", at: 10).undrawn().drawn(card: "c", at: 10)
    check(drawn.pressed(at: 11, hardware: true).released(at: 11.1, hardware: true).clickIsOwners(card: "c", at: 11.1),
          "sec133 p2 17 keeps: the user's own click (down and up from the hardware) gives a yes")
    check(!drawn.pressed(at: 11, hardware: false).released(at: 11.1, hardware: false).clickIsOwners(card: "c", at: 11.1),
          "sec133 p2 17: a click another process posted gives none")
    check(!drawn.pressed(at: 11, hardware: true).released(at: 11.1, hardware: false).clickIsOwners(card: "c", at: 11.1)
          && !drawn.pressed(at: 11, hardware: false).released(at: 11.1, hardware: true).clickIsOwners(card: "c", at: 11.1),
          "sec133 p2 17: half posted gives none")
    check(!drawn.clickIsOwners(card: "c", at: 12), "sec133 p2 17: a press with no mouse at all (an accessibility press) gives none")
    check(!drawn.pressed(at: 11, hardware: true).released(at: 11.1, hardware: true).clickIsOwners(card: "c", at: 14),
          "sec133 p2 17: a click long before says nothing about this yes")
    check(!drawn.pressed(at: 11, hardware: true).released(at: 11.1, hardware: true).shown("c", at: 12).clickIsOwners(card: "c", at: 12.05)
          && !drawn.pressed(at: 11, hardware: true).released(at: 11.1, hardware: true).clickIsOwners(card: "d", at: 11.1),
          "sec133 p2 17: the click is the card's own (a new card starts with none)")
    check(drawn.pressed(at: 11, hardware: true).released(at: 11.1, hardware: true).undrawn().drawn(card: "c", at: 11.05).clickIsOwners(card: "c", at: 11.1),
          "sec133 p2 17 keeps: a click survives the card being drawn again")
    check(sec133bSource("Aris/private/Aris/Home/ArisCardStill.swift").contains("event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == 0"),
          "sec133 p2 17: the press and release are told apart by the same origin rule as the keys and the panel's own presses (no posting process)")
}

// MARK: - 28: clean turns still teach and are offered

private func sec133bWorkMemoryKeeps() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var clean = workEpisode("노래 틀어 줘", [("music play spotify", "ok")], at: now)
    clean.id = 7
    check(ArisWorkRecall.pick(lessons: [], episodes: [clean], for: "노래 틀어 줘", now: now).episodes.map(\.id) == [7], "sec133 p2 28 keeps: a clean turn is still offered")
    var lesson = ArisWorkLesson(kind: .way, key: "노래 틀어", asked: "노래 틀어 줘", works: workSteps("\(workTools) music play spotify"), evidence: [7], confidence: 0.9,
                                createdAt: now, updatedAt: now)
    lesson.id = 2
    check(ArisWorkRecall.pick(lessons: [lesson], episodes: [], for: "노래 틀어 줘", now: now).lessons.map(\.id) == [2], "sec133 p2 28 keeps: a clean lesson is still offered")
    check(ArisWorkTaintRule.teaches(ArisWorkTurnFacts(fromApp: true, task: false, untrusted: true)), "sec133 p2 28 keeps: a tainted turn is still kept, with its mark (Settings › 기억 shows it)")
    // `recall`: an outside lesson only with --tainted, which makes the turn outside text.
    let folder = workFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = ArisWorkStore(memory: ArisMemoryStore.at(folder))
    guard let cleanId = store.add(clean), let outsideId = store.add(workEpisode("메일에 온 주소 열어 줘", [("mail recent", "ok"), ("music play spotify", "ok")], taint: .outside, at: now)) else {
        return check(false, "sec133 p2 28: the episodes are stored")
    }
    var marked = lesson
    marked.id = 0
    marked.key = "메일 주소"
    marked.asked = "메일에 온 주소 열어 줘"
    marked.evidence = [cleanId, outsideId]
    guard let savedMarked = store.save(marked), savedMarked.outside, let savedClean = store.save({ var l = lesson; l.id = 0; l.evidence = [cleanId]; return l }()) else {
        return check(false, "sec133 p2 28: the lessons are stored (one with the outside mark)")
    }
    func printed(_ arguments: [String]) -> String { ArisCapabilityLocal.recall(arguments, folder: folder).stdout }
    let plain = printed(["recall"])
    check(plain.contains(savedClean.name) && !plain.contains(savedMarked.name), "sec133 p2 28: plain `recall` lists the clean lesson, not the outside one: \(plain)")
    check(printed(["recall", "--tainted"]).contains(savedMarked.name) && ArisWorkRecallWords.pullsTainted(["recall", "--tainted"]),
          "sec133 p2 28 keeps: `recall --tainted` shows it, as outside text")
    check(ArisCapabilityLocal.recall(["recall", "--id", savedMarked.name], folder: folder).status != 0
          && ArisCapabilityLocal.recall(["recall", "--id", savedMarked.name, "--tainted"], folder: folder).status == 0
          && ArisCapabilityLocal.recall(["recall", "--id", savedClean.name], folder: folder).status == 0,
          "sec133 p2 28: an outside lesson's detail only with --tainted (a clean one's as before)")
}
