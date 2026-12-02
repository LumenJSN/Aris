// Tests for the bugs the VM soak of jv-ultra found (aris-vmcheck/notes-ultra-final, 2026-11-27), ported to the
// 1.3.3 line (jv-fix133b, from jarvis b6923cf8). Ultra's fixes 2 (panels in Core 2's prompt) and 5 (4b) are
// ultra-only and not here; the numbering is kept so the checks read the same on both lines.
// 1. Settings kept drawing after it closed (8 % CPU native, 21 % under Rosetta): the rim's TimelineView ran at opacity 0
//    in a window that is kept when closed. Every moving part of the window now runs only while it shows.
// 3. No space between rounds ("…드릴게요.검색이 …"): ArisAnswerJoin at the seam (core tests, and the API wire test in
//    api-brain-tests.swift).
// 4. The Canvas look ran every 5 minutes with Canvas never set up.
// Called from main.swift; uses its check().
import Foundation

private let soakfixRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
private func soakfixSource(_ path: String) -> String { (try? String(contentsOf: soakfixRoot.appendingPathComponent(path), encoding: .utf8)) ?? "" }

func runSoakFixTests() {
    soakfixClockRules()
    soakfixSettingsClocks()
    soakfixAppClocks()
    soakfixRoundJoin()
    soakfixCanvasLook()
    soakfixCanvasSetUp()
}

// MARK: - 1. Settings' clocks

private func soakfixClockRules() {
    typealias C = ArisSettingsClocks
    check(C.run(shown: true, still: false, reduced: false), "soakfix 1: on screen, a moving part runs")
    check(!C.run(shown: false, still: false, reduced: false), "soakfix 1: closed, minimised or covered, nothing runs")
    check(!C.run(shown: true, still: true, reduced: false) && !C.run(shown: true, still: false, reduced: true),
          "soakfix 1: offscreen renders and Reduce Motion stay still, as before")
    check(C.rimTurns(hovering: true, fading: false, shown: true), "soakfix 1 rim: the ring turns under the pointer")
    check(C.rimTurns(hovering: false, fading: true, shown: true), "soakfix 1 rim: and through its fade-out after the pointer leaves")
    check(!C.rimTurns(hovering: false, fading: false, shown: true), "soakfix 1 rim: at rest (opacity 0) its clock stops")
    check(!C.rimTurns(hovering: true, fading: true, shown: false), "soakfix 1 rim: in a closed window it stops, even with the pointer left on it")
    check(C.rimFade == 0.2 && C.rimLinger > C.rimFade, "soakfix 1 rim: the fade is still 0.2 s, and the ring outlasts it")
}

private func soakfixSettingsClocks() {
    let settings = "Aris/components/Settings/"
    let sidebar = soakfixSource(settings + "ArisSettingsSidebar.swift")
    let glass = sidebar.components(separatedBy: "struct ArisGlassHighlight").last?.components(separatedBy: "/// A search result").first ?? ""
    check(glass.contains("TimelineView(.animation(paused: !turning))") && !glass.contains("TimelineView(.animation)"),
          "soakfix 1 rim: the ring's TimelineView runs only while it turns")
    check(glass.contains("turning: ArisSettingsClocks.rimTurns(hovering: hovering, fading: fading, shown: shown)")
          && glass.contains("@Environment(\\.arisSettingsShown) private var shown"),
          "soakfix 1 rim: it turns under the pointer or while fading, in a window on screen")
    check(glass.contains(".task(id: hovering)") && glass.contains("guard !hovering else { fading = true; return }")
          && glass.contains("Task.sleep(for: .seconds(ArisSettingsClocks.rimLinger))"),
          "soakfix 1 rim: the fade-out keeps the ring turning until it is gone (no change under the pointer)")
    check(glass.contains(".opacity(hovering ? 1 : 0)") && glass.contains(".animation(.easeOut(duration: ArisSettingsClocks.rimFade), value: hovering)")
          && glass.contains("if still || ArisSettingsMotion.reduced {\n                    conic(90)"),
          "soakfix 1 rim: the look is as before: the same fade, the same still ring under Reduce Motion")
    let live = soakfixSource(settings + "ArisLiveSettings.swift")
    check(live.contains(".environment(\\.arisSettingsShown, window.visible)"), "soakfix 1: the window's own visible flag reaches every view in it")
    let theme = soakfixSource(settings + "ArisSettingsTheme.swift")
    check(theme.contains("private struct ShownKey: EnvironmentKey { static let defaultValue = true }"),
          "soakfix 1: outside the window (the renders) everything moves as before")
    let window = soakfixSource(settings + "ArisSettingsWindow.swift")
    check(window.contains("func windowWillClose(_ notification: Notification) {\n        ArisShortcutRecorder.active?.stop()\n        visible = false")
          && window.contains("func windowDidMiniaturize(_ notification: Notification) { visible = false }")
          && window.contains("visible = window.isVisible && window.occlusionState.contains(.visible)"),
          "soakfix 1: the window is not shown when closed, minimised or covered")
    let scenes = soakfixSource(settings + "ArisFeatureScenes.swift")
    check(scenes.contains("TimelineView(.animation(paused: !shown))") && scenes.contains("@Environment(\\.arisSettingsShown) private var shown"),
          "soakfix 1: the detail sheet's demo loop stops with the window")
    let stage = soakfixSource(settings + "ArisFaceStageView.swift")
    check(stage.contains(".task(id: \"\\(pin.rawValue)|\\(shown)\") { await cycle() }") && stage.contains("private func cycle() async {\n        guard shown else { return }"),
          "soakfix 1: 팀원's 자동 holds while the window is away, and starts again when it shows")
    check(stage.contains("ArisFaceStageBars(on: listening && ArisSettingsClocks.run(shown: shown, still: still, reduced: reduced))"),
          "soakfix 1: 팀원's bars (a 58 ms clock) stop with the window")
    let pill = stage.components(separatedBy: "private struct ArisFaceStagePill").last ?? ""
    check(pill.contains("TimelineView(.animation(paused: !shown))") && pill.contains("@Environment(\\.arisSettingsShown) private var shown"),
          "soakfix 1: 팀원's shimmering line stops with the window")
    // The shimmering words moved to their own file (jv-mcpauth) so the sign-in sheet's render can use them alone.
    let shimmer = soakfixSource(settings + "ArisShimmerText.swift").components(separatedBy: "struct ArisShimmerText").last ?? ""
    check(shimmer.contains("ArisSettingsClocks.run(shown: shown, still: still, reduced: ArisSettingsMotion.reduced)") && shimmer.contains("if moving {")
          && shimmer.contains(".onChange(of: shown) { _, _ in startSweep() }") && shimmer.contains("repeatForever(autoreverses: false)"),
          "soakfix 1: the shimmering words go still with the window, and sweep from the start when it shows")
    check(!soakfixSource(settings + "ArisSettingsPageView.swift").contains("struct ArisShimmerText"),
          "soakfix 1: one shimmering-words view, in its own file")
    let arc = soakfixSource(settings + "ArisMCPSignInSheet.swift").components(separatedBy: "struct ArisMCPWaitArc").last ?? ""
    check(arc.contains("@Environment(\\.arisSettingsShown) private var shown")
          && arc.contains("ArisSettingsClocks.run(shown: shown, still: still, reduced: ArisSettingsMotion.reduced)")
          && arc.contains(".onChange(of: shown) { _, _ in startTurning() }") && arc.contains("guard moving else { return }"),
          "soakfix 1: the MCP sign-in sheet's waiting arc stops with the window, and turns from the start when it shows")
    // Every repeating thing in the settings folder is one of these, each gated.
    let folder = soakfixRoot.appendingPathComponent(settings)
    let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.filter { $0.hasSuffix(".swift") } ?? []
    var repeating: [String] = []
    for file in files.sorted() {
        let text = soakfixSource(settings + file)
        for mark in ["TimelineView(", "repeatForever", "Timer.", "while !Task.isCancelled"] where text.contains(mark) { repeating.append(file + " " + mark) }
    }
    check(repeating == ["ArisFaceStageView.swift TimelineView(", "ArisFaceStageView.swift while !Task.isCancelled", "ArisFeatureScenes.swift TimelineView(",
                        "ArisLiveSettings.swift while !Task.isCancelled", "ArisMCPSignInSheet.swift repeatForever", "ArisSettingsSidebar.swift TimelineView(",
                        "ArisShimmerText.swift repeatForever"],
          "soakfix 1: every clock in Settings is one of the gated ones (\(repeating))")
    check(live.contains(".task(id: nav.page == .app && window.visible) {\n            guard nav.page == .app && window.visible else { return }"),
          "soakfix 1: the permission reads (the one other loop) already run only while the window shows")
    check(files.allSatisfy { !soakfixSource(settings + $0).contains("TimelineView(.animation)") },
          "soakfix 1: no settings view has an animation clock without a pause")
}

/// Every animation clock in the app (TimelineView(.animation …)) and what stops it: a pause, or the branch it is built
/// in. None runs at opacity 0 or in a closed window: the settings window is the only one kept with its views when it
/// closes (the side panels drop their content 260 ms after closing, the onboarding's windows are released).
private func soakfixAppClocks() {
    let gates: [String: [String]] = [
        "Aris/components/Settings/ArisSettingsSidebar.swift": ["TimelineView(.animation(paused: !turning))"],
        "Aris/components/Settings/ArisFaceStageView.swift": ["if reduced || !working {", "TimelineView(.animation(paused: !shown))"],
        "Aris/components/Settings/ArisFeatureScenes.swift": ["TimelineView(.animation(paused: !shown))"],
        "Aris/private/Aris/Design/ArisBand.swift": ["TimelineView(.animation(paused: reduceMotion || calm))"],
        "Aris/private/Aris/Home/ArisBandFace.swift": ["TimelineView(.animation(paused: !listening))"],
        "Aris/private/Aris/Home/ArisConfirmCard+Countdown.swift": ["if let started, clock == nil {"],
        "Aris/private/Aris/Home/ArisVoiceGlyph.swift": ["TimelineView(.animation(paused: mode == .orb))"],
        "Aris/private/Aris/Side/ArisProcessing.swift": ["if on {"],
        "Aris/private/Aris/Dictation/ArisDictationPillParts.swift": ["TimelineView(.animation(paused: preset != nil || mode == .still))",
                                                                     "TimelineView(.animation(paused: preset != nil || reduceMotion))"],
        "Aris/private/Aris/Team/ArisBubbleView.swift": ["paused: Date().timeIntervalSince(revealFrom) > Self.revealTime(text)"],
        "Aris/private/Aris/Onboarding/ArisOnboardingTokens.swift": ["if turning {"],
        "Aris/private/Aris/Onboarding/ArisStarCardView.swift": ["if sweeping {"],
        "Aris/private/Aris/Onboarding/ArisOnboardingPreview.swift": ["TimelineView(.animation(paused: reduced || held || frozen != nil))"],
        "Aris/private/Aris/DuskLook/ArisDuskLookControls.swift": ["TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion))"],
        "Aris/private/Aris/Onboarding/ArisOnboardingOverlay.swift": ["TimelineView(.animation(paused: !running))"],
        "Aris/private/Aris/Onboarding/ArisOnboardingNotch.swift": ["TimelineView(.animation(paused: still))"],
    ]
    var found: [String] = []
    let app = soakfixRoot.appendingPathComponent("Aris")
    let walker = FileManager.default.enumerator(atPath: app.path)
    while let path = walker?.nextObject() as? String {
        guard path.hasSuffix(".swift"), soakfixSource("Aris/" + path).contains("TimelineView(.animation") else { continue }
        found.append("Aris/" + path)
    }
    check(Set(found) == Set(gates.keys), "soakfix 1 audit: every animation clock in the app is one whose gate is known (new or gone: \(Set(found).symmetricDifference(Set(gates.keys)).sorted()))")
    for (file, marks) in gates.sorted(by: { $0.key < $1.key }) {
        let text = soakfixSource(file)
        check(marks.allSatisfy(text.contains), "soakfix 1 audit: \((file as NSString).lastPathComponent)'s clock runs only while what it draws shows")
    }
    let side = soakfixSource("Aris/private/Aris/Side/ArisSidePanelView.swift")
    check(side.contains("Group { if contentShown { panel } else { Color.clear } }") && side.contains("if !Task.isCancelled && !isOpen { contentShown = false }"),
          "soakfix 1 audit: a closed side panel drops its content, clocks and all")
    let guide = soakfixSource("Aris/private/Aris/Onboarding/ArisOnboardingGuide.swift")
    check(guide.contains("window?.orderOut(nil)\n        window?.close()\n        window = nil"), "soakfix 1 audit: the onboarding's window is released when it ends")
}

// MARK: - 3. The seam between rounds

private func soakfixRoundJoin() {
    check(ArisAnswerJoin.separator(before: "검색해 드릴게요.", next: "검색이 지금 되지 않네요.") == " ", "soakfix 3: the soak's two sentences get their space")
    check(ArisAnswerJoin.separator(before: "검색", next: "해 드릴게요") == "", "soakfix 3: never inside a word")
    let loop = soakfixSource("Shared/Core/Mind/ArisMindLoop.swift")
    check(loop.contains("streamed.roundBegins()") && loop.contains("if isLive { output(.delta(streamed.out(piece))) }") && loop.contains("said.add(piece)"),
          "soakfix 3: the Mind joins only a round's first text; what it keeps in the conversation is the model's own")
    let helper = soakfixSource("ArisAgent/ArisAPIHelper.swift")
    check(helper.components(separatedBy: "\"type\": \"delta\"").count == 2 && helper.contains("joining = !streamed.isEmpty") && helper.contains("streamed = \"\""),
          "soakfix 3: the API helper sends every word of the answer through the one join, reset each turn")
}

// MARK: - 4. Canvas

private func soakfixCanvasLook() {
    typealias S = ArisCanvasSetup
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    check(S.look(setUp: false, lastLook: nil, now: now, every: 600) == .none, "soakfix 4: Canvas not set up: no look at all")
    check(S.look(setUp: false, lastLook: now.addingTimeInterval(-60), now: now, every: 600) == .none, "soakfix 4: Canvas removed: no look, and no list kept")
    check(S.look(setUp: true, lastLook: nil, now: now, every: 600) == .look, "soakfix 4: set up and never looked at: look now")
    check(S.look(setUp: true, lastLook: now.addingTimeInterval(-599), now: now, every: 600) == .kept, "soakfix 4: looked at in the last 10 minutes: the list is kept")
    check(S.look(setUp: true, lastLook: now.addingTimeInterval(-600), now: now, every: 600) == .look, "soakfix 4: 10 minutes on: look again")
    let store = soakfixSource("ArisAgent/ArisTodoStore.swift")
    check(store.contains("ArisCanvasSetup.current(folder: ArisAgentRunner.directory.deletingLastPathComponent())")
          && store.contains("switch ArisCanvasSetup.look(setUp: setUp, lastLook: canvas?.at, now: now, every: canvasEvery)")
          && store.contains("case .none:\n            canvas = nil\n            return []"),
          "soakfix 4: the to-do read asks before it starts aris-tools canvas, and forgets the list once Canvas is gone")
    check(store.contains("canvas = (now, kept)"), "soakfix 4: a look that failed waits as long as one that worked (at most every 10 minutes)")
    let before = store.components(separatedBy: "ArisLook.dataOutput(").first ?? ""
    check(before.contains("case .kept:") && before.contains("case .none:"), "soakfix 4: nothing is started before that answer")
}

private func soakfixCanvasSetUp() {
    typealias S = ArisCanvasSetup
    let folder = URL(fileURLWithPath: "/nonexistent-soakfix")
    var reads = 0
    let read: (URL) -> Bool = { _ in reads += 1; return reads > 2 }
    // Without the folder's watch (a loose copy, the tests): read each time.
    check(!S.current(folder: folder, read: read) && !S.current(folder: folder, read: read) && reads == 2, "soakfix 4: without a watch, read each time")
    // With it: read once, held until the folder changes, read again then.
    S.watching()
    reads = 0
    let first = S.current(folder: folder, read: { _ in reads += 1; return false })
    let held = S.current(folder: folder, read: { _ in reads += 1; return true })
    check(!first && !held && reads == 1, "soakfix 4: with the watch, the answer holds and nothing is read again (no timer)")
    S.folderChanged()
    let after = S.current(folder: folder, read: { _ in reads += 1; return true })
    check(after && reads == 2, "soakfix 4: a key saved in Aris's folder counts from the next read")
    S.folderChanged()
    let removed = S.current(folder: folder, read: { _ in reads += 1; return false })
    check(!removed && reads == 3, "soakfix 4: and one removed too")
    let link = soakfixSource("ArisAgent/ArisToolsLink.swift")
    check(link.contains("source.setEventHandler {\n            ensure()\n            ArisCanvasSetup.folderChanged()\n        }") && link.contains("watch = source\n        ArisCanvasSetup.watching()"),
          "soakfix 4: the folder's existing watch (made, renamed or removed) is what tells it")
}
