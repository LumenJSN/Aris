// fix133b: a desktop look that stopped early wasn't flagged as cut. ArisDesktopEnvelope.elementsTruncated only counted
// more than ArisComputerUseLedger.maxElements (4,000) elements, but Aris's own look (ArisNativeTree) stops at 1,500, or
// when its time runs out, and says so itself (`"truncated": true` in its reply). Now that flag makes the look
// incomplete too: the observation is `truncated` (the checks that refuse on a cut look see it), and the brain's text
// says first that the look is incomplete. Stricter: approved by the user for 1.3.3.
// Called from main.swift; uses its check().
import Foundation

private func lookTruncSource(_ path: String) -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("..").standardized
    return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
}

func runLookTruncTests() {
    let target = ArisDesktopTarget(name: "System Settings", bundle: "com.apple.systempreferences", pid: 512, known: true, never: false,
                                   browser: false, sending: false)
    let identity = ArisDesktopIdentity(userName: "someone", fullName: "Some One", home: "/nonexistent-home")
    let element: [String: Any] = ["id": "elem_1", "role": "button", "label": "Appearance", "is_actionable": true,
                                  "bounds": ["x": 10.0, "y": 20.0, "width": 30.0, "height": 40.0]]
    func look(_ elements: [[String: Any]], truncated: Bool?) -> ArisDesktopEnvelope? {
        var data: [String: Any] = ["snapshot_id": "ps1_" + String(repeating: "e", count: 32), "application_name": "System Settings",
                                   "window_title": "Appearance", "ui_elements": elements, "engine": "aris"]
        if let truncated { data["truncated"] = truncated }
        // Through the native reply's own JSON, as the controller reads it.
        return ArisDesktopEnvelope.parse(ArisNativeReply(success: true, data: data, window: 41, pid: 512).json())
    }

    // The flag Aris's own look sets is read, whatever the count.
    let cut = look([element], truncated: true)
    check(cut?.elementsTruncated == true, "look trunc: a look that says it stopped early is incomplete (1 element)")
    check(look([element], truncated: nil)?.elementsTruncated == false && look([element], truncated: false)?.elementsTruncated == false,
          "look trunc: a whole look is not")
    let many = Array(repeating: element, count: ArisNativeTree.maxElements)
    check(look(many, truncated: true)?.elementsTruncated == true, "look trunc: the native look's 1,500 with its flag is incomplete (it was read as whole: 1,500 < 4,000)")
    check(look(many, truncated: nil)?.elementsTruncated == false, "look trunc: 1,500 elements without the flag are a whole look")
    let over = Array(repeating: element, count: ArisComputerUseLedger.maxElements + 1)
    check(look(over, truncated: nil)?.elementsTruncated == true, "look trunc: more than Aris keeps is still incomplete (Peekaboo's looks)")

    // The observation carries it, and the brain is told first.
    guard let cut, let whole = look([element], truncated: nil),
          let cutLook = ArisDesktopObservation.make(cut, target: target, window: 41, identity: identity, id: "strunc"),
          let wholeLook = ArisDesktopObservation.make(whole, target: target, window: 41, identity: identity, id: "swhole") else {
        check(false, "look trunc: both looks make an observation")
        return
    }
    check(cutLook.truncated && !wholeLook.truncated, "look trunc: the observation is truncated only for the cut look")
    let lines = cutLook.render().components(separatedBy: "\n")
    check(lines.count > 1 && lines[1] == ArisDesktopObservation.truncatedLine, "look trunc: the brain's text says it is incomplete, right under its header")
    check(cutLook.render(limit: 80).contains("incomplete"), "look trunc: a listing cut short still says it")
    check(!wholeLook.render().contains(ArisDesktopObservation.truncatedLine), "look trunc: a whole look says nothing more")
    check(cutLook.render(find: "Appearance").contains(ArisDesktopObservation.truncatedLine), "look trunc: a `see --find` of a cut look says it too")
    check(ArisDesktopObservation.truncatedLine.contains("may still be there"), "look trunc: it says a control not listed may still be there")

    // The native look sets the flag when it stops at its cap or its time runs out.
    let runner = lookTruncSource("ArisAgent/ArisNativeRunner.swift")
    check(runner.contains("if tree.truncated || budget.exhausted { data[\"truncated\"] = true }"), "look trunc: the native look says when it stopped early")
    let ax = lookTruncSource("ArisAgent/ArisNativeAX.swift")
    check(ax.contains("if tree.elements.count >= maxElements {\n                    tree.truncated = true"), "look trunc: …at its 1,500 cap")
    let envelope = lookTruncSource("ArisAgent/ArisDesktopEnvelope.swift")
    check(envelope.contains("|| data[\"truncated\"] as? Bool == true"), "look trunc: the envelope reads that flag")
}
