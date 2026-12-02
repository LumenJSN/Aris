// Tests for the helper's abort on a look (jv-ultra, found by the overlay branch's VM run 2026-11-27): `desktop see`
// of System Settings › Appearance aborted aris-agent (SIGABRT). An element there reports an infinite number, and
// ArisNativeReply.json() wrote the reply with `try? JSONSerialization.data`, which can't catch the Objective-C exception
// ("Invalid number value (infinite) in JSON write") JSONSerialization raises for it. Fixed at the source (the readers
// of an element's frame and value keep infinite and NaN numbers out) and in json() itself (a reply that still holds
// one becomes a clear refusal instead of a crash). Released 1.3.2 (jarvis) has the same code path: 1.3.3 list.
// Called from main.swift; uses its check().
import AppKit
import Foundation

private let nonfiniteRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
private func nonfiniteSource(_ path: String) -> String { (try? String(contentsOf: nonfiniteRoot.appendingPathComponent(path), encoding: .utf8)) ?? "" }

func runNonFiniteTests() {
    nonfiniteFrameTests()
    nonfiniteValueTests()
    nonfiniteReplyTests()
    nonfiniteSourceTests()
}

/// An element's frame: any of its four numbers infinite or NaN, and it has none (no "bounds" in its entry).
private func nonfiniteFrameTests() {
    check(ArisAX.finite(CGPoint(x: 10, y: 20), CGSize(width: 30, height: 40)) == CGRect(x: 10, y: 20, width: 30, height: 40),
          "nonfinite: a finite frame reads as it is")
    check(ArisAX.finite(CGPoint(x: -1_200, y: 0), CGSize(width: 0, height: 0)) == CGRect(x: -1_200, y: 0, width: 0, height: 0),
          "nonfinite: a frame on a display to the left, or an empty one, still reads")
    check(ArisAX.finite(CGPoint(x: 10, y: 20), CGSize(width: CGFloat.infinity, height: 40)) == nil, "nonfinite: an infinite width is no frame")
    check(ArisAX.finite(CGPoint(x: 10, y: 20), CGSize(width: 30, height: -CGFloat.infinity)) == nil, "nonfinite: a minus-infinite height is no frame")
    check(ArisAX.finite(CGPoint(x: CGFloat.infinity, y: 20), CGSize(width: 30, height: 40)) == nil, "nonfinite: an infinite x is no frame")
    check(ArisAX.finite(CGPoint(x: 10, y: CGFloat.nan), CGSize(width: 30, height: 40)) == nil, "nonfinite: a NaN y is no frame")
    check(ArisAX.finite(CGPoint(x: 10, y: 20), CGSize(width: CGFloat.nan, height: CGFloat.nan)) == nil, "nonfinite: a NaN size is no frame")
    check(ArisAX.finite(CGPoint(x: CGFloat.greatestFiniteMagnitude, y: 0), CGSize(width: 1, height: 1)) != nil,
          "nonfinite: a huge but finite number is still a number")
}

/// An element's value: words as they are, a finite number as its digits, an infinite or NaN one as no value.
private func nonfiniteValueTests() {
    check(ArisAX.valueText("Dark" as NSString) == "Dark", "nonfinite: a value's words read as they are")
    check(ArisAX.valueText("" as NSString) == "", "nonfinite: an empty value stays empty")
    check(ArisAX.valueText(NSNumber(value: 0.5)) == "0.5", "nonfinite: a slider's value reads as its digits")
    check(ArisAX.valueText(NSNumber(value: 3)) == "3", "nonfinite: a whole number reads as its digits")
    check(ArisAX.valueText(kCFBooleanTrue) == "1", "nonfinite: a checkbox's value reads as before")
    check(ArisAX.valueText(NSNumber(value: Double.infinity)) == nil, "nonfinite: an infinite value is no value")
    check(ArisAX.valueText(NSNumber(value: -Double.infinity)) == nil, "nonfinite: a minus-infinite value is no value")
    check(ArisAX.valueText(NSNumber(value: Double.nan)) == nil, "nonfinite: a NaN value is no value")
    check(ArisAX.valueText(NSNumber(value: Float.infinity)) == nil, "nonfinite: an infinite Float value is no value")
    check(ArisAX.valueText(nil) == nil, "nonfinite: no value is no value")
    check(ArisAX.valueText(NSArray()) == nil, "nonfinite: a value of another kind is no value, as before")
}

/// The reply: an element whose frame or value is infinite or NaN never aborts the helper. Read through the readers it
/// has no bounds and no value and the look goes through; put in as it came, the reply is a clear refusal, not a crash.
private func nonfiniteReplyTests() {
    // What System Settings › Appearance's element said, as the look now writes it: no bounds, no value.
    let frame = ArisAX.finite(CGPoint(x: 820, y: 312), CGSize(width: CGFloat.infinity, height: 22))
    let value = ArisAX.valueText(NSNumber(value: Double.nan))
    var element: [String: Any] = ["id": "elem_7", "role": "slider", "label": "Sidebar icon size", "ax_role": "AXSlider", "is_enabled": true, "is_actionable": false]
    if let frame { element["bounds"] = ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height] }
    if let value { element["value"] = value }
    let look = ArisNativeReply(success: true, data: ["snapshot_id": "ps1_" + String(repeating: "c", count: 32), "application_name": "System Settings",
                                                     "window_title": "Appearance", "ui_elements": [element], "engine": "aris"], window: 41, pid: 512)
    let read = ArisDesktopEnvelope.parse(look.json())
    check(read?.success == true && read?.elements.count == 1 && read?.elements.first?.label == "Sidebar icon size",
          "nonfinite: a look with an infinite frame and a NaN value goes through, that element without them")
    check(element["bounds"] == nil && element["value"] == nil, "nonfinite: the element carries neither number")

    // The same element as it came before the fix: json() refuses it with its reason (and doesn't abort the helper).
    for (name, bad) in [("an infinite width", CGFloat.infinity), ("a NaN width", CGFloat.nan), ("a minus-infinite width", -CGFloat.infinity)] {
        let raw: [String: Any] = ["id": "elem_7", "role": "slider", "label": "Sidebar icon size", "bounds": ["x": 820.0, "y": 312.0, "width": bad, "height": 22.0]]
        let reply = ArisNativeReply(success: true, data: ["snapshot_id": "ps1_" + String(repeating: "d", count: 32), "ui_elements": [raw], "engine": "aris"],
                                    window: 41, pid: 512)
        let json = reply.json()
        let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
        let error = object?["error"] as? [String: Any]
        let receipt = object?["target_receipt"] as? [String: Any]
        check(object?["success"] as? Bool == false && error?["code"] as? String == ArisNativeReply.notJSONCode,
              "nonfinite: a reply holding \(name) is refused as \(ArisNativeReply.notJSONCode)")
        check((error?["message"] as? String ?? "").contains("infinite or NaN"), "nonfinite: the refusal says why (\(name))")
        check(receipt?["window_id"] as? Int == 41 && receipt?["pid"] as? Int == 512, "nonfinite: the refusal keeps the window and process it was for (\(name))")
        check(ArisDesktopEnvelope.parse(json)?.success == false, "nonfinite: the controller reads it as a failure (\(name))")
    }
    // A value put in as a number (a slider's NaN) is refused the same way.
    let slider = ArisNativeReply(success: true, data: ["ui_elements": [["id": "elem_1", "value": Double.nan]]], window: 3, pid: 9)
    check(((try? JSONSerialization.jsonObject(with: slider.json())) as? [String: Any])?["success"] as? Bool == false, "nonfinite: a NaN value put in as a number is refused")

    // An action that already went out keeps saying so: never retried as if nothing happened.
    let acted = ArisNativeReply.done(window: 41, pid: 512, extra: ["delivery": "ax-press", "at": [Double.infinity, 12.0]])
    let actedObject = (try? JSONSerialization.jsonObject(with: acted.json())) as? [String: Any]
    let outcome = actedObject?["outcome"] as? [String: Any]
    let actedError = actedObject?["error"] as? [String: Any]
    check(actedObject?["success"] as? Bool == false && outcome?["mutation_dispatched"] as? Bool == true && outcome?["retry_safe"] as? Bool == false
          && actedError?["mutation_dispatched"] as? Bool == true && actedError?["retry_safe"] as? Bool == false,
          "nonfinite: a done action whose reply can't be written still says it went out, and isn't safe to retry")
    check(outcome?["state"] as? String == "dispatched_unverified", "nonfinite: …and that it went out unverified")

    // A refusal that holds none stays exactly as it was.
    let plain = ArisNativeReply.failure("WINDOW_NOT_FOUND", "no such window")
    let plainObject = (try? JSONSerialization.jsonObject(with: plain.json())) as? [String: Any]
    check((plainObject?["error"] as? [String: Any])?["code"] as? String == "WINDOW_NOT_FOUND", "nonfinite: an ordinary refusal is unchanged")
    let fine = ArisNativeReply(success: true, data: ["ui_elements": [["id": "elem_1", "bounds": ["x": 1.5, "y": 2.0, "width": 3.0, "height": 4.0]]]], window: 3, pid: 9)
    let fineObject = (try? JSONSerialization.jsonObject(with: fine.json())) as? [String: Any]
    check(fineObject?["success"] as? Bool == true && fineObject?["error"] == nil, "nonfinite: a look with finite numbers is unchanged")
}

/// The readers are the ones a look uses: the frame through `finite`, the value through `valueText`, and json() checks
/// before it writes (JSONSerialization.isValidJSONObject: it is false for an infinite or NaN number).
private func nonfiniteSourceTests() {
    let ax = nonfiniteSource("ArisAgent/ArisNativeAX.swift")
    check(ax.contains("return finite(origin, dimensions)"), "nonfinite: ArisAX.frame reads through finite()")
    check(ax.contains("let value = ArisAX.valueText(ArisAX.value(element, kAXValueAttribute as String))"), "nonfinite: an element's value reads through valueText()")
    check(!ax.contains("(raw as? NSNumber)?.stringValue"), "nonfinite: no value is read past valueText()")
    let runner = nonfiniteSource("ArisAgent/ArisNativeRunner.swift")
    check(runner.contains("JSONSerialization.isValidJSONObject(object)"), "nonfinite: json() checks the reply before it writes it")
    check(JSONSerialization.isValidJSONObject(["a": [1.0, 2.0]]) && !JSONSerialization.isValidJSONObject(["a": [Double.infinity]])
          && !JSONSerialization.isValidJSONObject(["a": ["b": CGFloat.nan]]), "nonfinite: isValidJSONObject finds an infinite or NaN number, however deep")
    let apps = nonfiniteSource("ArisAgent/ArisNativeApps.swift")
    check(apps.contains("now.isFinite"), "nonfinite: a scroll bar's value that isn't finite isn't stepped from")
}
