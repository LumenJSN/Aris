// sec133, finding 3 (security review 2026-11-29): the app identity check wasn't enforced. With ArisRollout's switch
// off, ArisPeer took the bundle id macOS's list of running apps reports when the signature didn't say "Aris", so a
// same-user process that read the token and ran a bundle calling itself com.lumenjsn.aris passed as the app. Now the
// routes that answer or loosen a card or gate know the app by its signature alone, by the helper's own signer (its
// team, or without one its very certificate), whatever the switch; the rest keep the rollout's rule and its line.
import Foundation

func runSec133PeerTests() {
    // Which routes are strict.
    for route in ["/mcp", "/confirm", "/permissions", "/trust", "/undo", "/skills", "/teammates", "/ask", "/warm", "/health", "/routine-step",
                  "/insert", "/paste", "/look", "mcp", "permissions"] {
        check(ArisPeer.isStrict(route), "sec133 3: \(route) knows the app by its signature alone")
    }
    for route in ["/weather", "/stock", "/brief", "/activity-log", "/models"] {
        check(!ArisPeer.isStrict(route), "sec133 3: \(route) keeps the rollout's rule (and its would-refuse line)")
    }
    let main = sec133PeerSource("ArisAgent/main.swift")
    check(main.contains("strict: ArisPeer.isStrict(question)) else { return true }"), "sec133 3: every app-only route asks whether it is strict")
    for route in ["/ask", "/confirm", "/undo", "/teammates", "/health"] {
        check(main.contains("strict: ArisPeer.isStrict(\"\(route)\")"), "sec133 3: \(route)'s own app check is strict")
    }
    // /warm and /teammate refuse anyone else now (sec133 part 2, finding 3), through the strict app-only check.
    check(main.contains("guard isAppItself(object, on: connection, question: \"warm\") else { return }"), "sec133 3: /warm's own app check is strict")
    check(sec133PeerSource("ArisAgent/ArisTeammateDesk.swift").contains("strict: ArisPeer.isStrict(\"/confirm\")"),
          "sec133 3: a teammate card's answer is a /confirm, strict")
    check(sec133PeerSource("Shared/ArisRollout.swift").contains("static let enforcing = false"),
          "sec133 3: the rollout's switch itself is untouched (its other checks still wait on soak data)")

    // The strict rule never takes the list of running apps' word.
    check(ArisPeer.appId(isSignedAsApp: false, listed: ArisPeer.appBundleId, enforcing: true) == nil
          && ArisPeer.appId(isSignedAsApp: true, listed: nil, enforcing: true) == ArisPeer.appBundleId,
          "sec133 3: strict: the app's id only from its signature, never from what it calls itself")

    // The requirement: the team with one; without, the certificate pinned; ad-hoc, the identifier alone.
    let leaf = String(repeating: "ab", count: 20)
    let teamed = ArisOrigin.signerRequirement(identifiers: [ArisPeer.appBundleId], team: "ABCDE12345", leaf: leaf)
    check(teamed.contains("anchor apple generic") && teamed.contains("ABCDE12345") && !teamed.contains("certificate leaf ="),
          "sec133 3: with a team, the app's identifier signed by that team")
    let pinned = ArisOrigin.signerRequirement(identifiers: [ArisPeer.appBundleId], team: nil, leaf: leaf)
    check(pinned == "(identifier \"com.lumenjsn.aris\") and certificate leaf = H\"\(leaf)\"",
          "sec133 3: without a team (the public build's own certificate), the certificate is pinned too: \(pinned)")
    check(ArisOrigin.signerRequirement(identifiers: [ArisPeer.appBundleId], team: nil, leaf: "\"or true") == "identifier \"com.lumenjsn.aris\""
          && ArisOrigin.signerRequirement(identifiers: [ArisPeer.appBundleId], team: nil, leaf: nil) == "identifier \"com.lumenjsn.aris\"",
          "sec133 3: only a plain certificate hash is spliced in; an ad-hoc build keeps the identifier alone")
    check(ArisOrigin.certificateHash(Data("x".utf8)) == "11f6ad8ec52a2984abaafd7c3b516503785c2072", "sec133 3: a certificate's hash is its SHA-1, as H\"…\" takes it")

    // A live impostor: a bundle that says com.lumenjsn.aris in its Info.plist and in its signature, signed ad-hoc on
    // this Mac (anyone can), and one that only says so in its Info.plist.
    guard let impostor = Sec133Impostor.start(signAs: ArisPeer.appBundleId), let plain = Sec133Impostor.start(signAs: nil) else {
        check(false, "sec133 3: the impostor fixtures start (cc and codesign)")
        return
    }
    defer { impostor.stop(); plain.stop() }
    check(!ArisOrigin.isSignedBySigner(plain.pid, as: [ArisPeer.appBundleId], team: nil, leaf: nil),
          "sec133 3: a bundle that only calls itself com.lumenjsn.aris (its signature says otherwise) is not the app, even for an ad-hoc helper")
    check(ArisPeer.bundleId(pid: plain.pid, strict: true) == nil && ArisPeer.strictBundleId(pid: plain.pid) == nil, "sec133 3: …so a strict route refuses it (no bundle id counted)")
    check(ArisTeammateGate.appCheck(alive: true, bundleId: ArisPeer.bundleId(pid: plain.pid, strict: true), ownsSocket: true, sameConnection: false) == .bundle,
          "sec133 3: …with the 'not the Aris app' failure, whatever its socket")
    check(!ArisOrigin.isSignedBySigner(impostor.pid, as: [ArisPeer.appBundleId], team: "ABCDE12345", leaf: nil),
          "sec133 3: an ad-hoc bundle signed as com.lumenjsn.aris fails a helper with a team (the user's builds)")
    check(!ArisOrigin.isSignedBySigner(impostor.pid, as: [ArisPeer.appBundleId], team: nil, leaf: leaf),
          "sec133 3: …and a helper with the public build's certificate (pinned)")
    check(ArisOrigin.isSignedBySigner(impostor.pid, as: [ArisPeer.appBundleId], team: nil, leaf: nil),
          "sec133 3: the rule takes a process signed as the app by the helper's signer (here: an ad-hoc helper, identifier alone)")
}

/// A small program in a bundle that says it is the Aris app (CFBundleIdentifier), run straight from its file (no window,
/// no LaunchServices), signed ad-hoc as `signAs` or left with the linker's own signature.
private struct Sec133Impostor {
    let process: Process
    var pid: pid_t { process.processIdentifier }

    static func start(signAs identifier: String?) -> Sec133Impostor? {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sec133-impostor-\(UUID().uuidString)/Aris.app/Contents")
        let macOS = folder.appendingPathComponent("MacOS")
        try? FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": ArisPeer.appBundleId, "CFBundleExecutable": "Aris", "CFBundlePackageType": "APPL"]
        guard let info = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
              (try? info.write(to: folder.appendingPathComponent("Info.plist"))) != nil,
              (try? Data("#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n".utf8).write(to: macOS.appendingPathComponent("main.c"))) != nil,
              run("/usr/bin/cc", ["-o", macOS.appendingPathComponent("Aris").path, macOS.appendingPathComponent("main.c").path]) else { return nil }
        try? FileManager.default.removeItem(at: macOS.appendingPathComponent("main.c"))
        if let identifier, !run("/usr/bin/codesign", ["-f", "-s", "-", "-i", identifier, folder.deletingLastPathComponent().path]) { return nil }
        let process = Process()
        process.executableURL = macOS.appendingPathComponent("Aris")
        guard (try? process.run()) != nil else { return nil }
        Thread.sleep(forTimeInterval: 0.2)
        return Sec133Impostor(process: process)
    }

    func stop() {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
        try? FileManager.default.removeItem(at: process.executableURL!.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
    }

    private static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

private func sec133PeerSource(_ path: String) -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("..").standardized
    return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
}
