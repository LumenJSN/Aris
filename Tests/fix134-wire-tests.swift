// fix134 part 2, item 3: the helper proves itself on 127.0.0.1:23351 before the app sends anything secret
// (ArisAgentHandshake). The sandboxed app can't see who listens there, and used to send its token, and API keys with
// some requests, to whoever did. Now each connection starts with the app's random nonce; the helper answers with an
// HMAC of it under a key derived from the token, and its own nonce; only then does the app send its one request, with
// its own HMAC of both nonces in place of the token (ArisAgentWire, a URLProtocol behind the app's agent sessions).
// Here: the proofs themselves; a squatter without the token gets nothing but the nonce (no token, no key, no route);
// a listener replaying a real helper's answer gets nothing either; a helper built from the same pieces as aris-agent's
// server (HTTPRequestParser, ArisAgentHello) completes the handshake and serves a request and a stream; and the
// sources: aris-agent answers the hello and takes the proof, and no app request carries the token.
import Foundation
import Network

private let wireToken = "f1x134-wire-test-token-0123456789abcdef0123456789abcdef"
private let wireKey = "sk-TEST-WIRE-SECRET-KEY-77777777"

func runFix134WireTests() {
    ArisAgentWire.token = { wireToken }
    defer { ArisAgentWire.token = { nil } }
    fix134WireProofs()
    fix134WireSquatters()
    fix134WireAgent()
    fix134WireSources()
}

private func fix134WireProofs() {
    let key = ArisAgentHandshake.key(token: wireToken), other = ArisAgentHandshake.key(token: wireToken + "x")
    guard let app = ArisAgentHandshake.newNonce(), let agent = ArisAgentHandshake.newNonce(), let app2 = ArisAgentHandshake.newNonce(),
          let agent2 = ArisAgentHandshake.newNonce() else { return check(false, "fix134 wire proofs: nonces") }
    let proof = ArisAgentHandshake.agentProof(key: key, app: app, agent: agent)
    check(ArisAgentHandshake.isAgentProof(proof, key: key, app: app, agent: agent) && !ArisAgentHandshake.isAgentProof(proof, key: other, app: app, agent: agent),
          "fix134 wire proofs: the helper's proof checks out under the token's key, not another's")
    check(!ArisAgentHandshake.isAgentProof(proof, key: key, app: app2, agent: agent) && !ArisAgentHandshake.isAgentProof(proof, key: key, app: app, agent: agent2),
          "fix134 wire proofs: a replayed helper's answer fails for the app's next nonce")
    let appProof = ArisAgentHandshake.appProof(key: key, app: app, agent: agent)
    check(!ArisAgentHandshake.isAppProof(proof, key: key, app: app, agent: agent) && !ArisAgentHandshake.isAgentProof(appProof, key: key, app: app, agent: agent)
          && ArisAgentHandshake.isAppProof(appProof, key: key, app: app, agent: agent),
          "fix134 wire proofs: each side's proof is its own (one never stands for the other)")
    check(ArisAgentHandshake.key(token: wireToken) == key && !ArisAgentHandshake.helloBody(nonce: app).contains(Data(wireToken.utf8))
          && ArisAgentHandshake.helloNonce(ArisAgentHandshake.helloBody(nonce: app)) == app
          && ArisAgentHandshake.helloNonce(Data(#"{"nonce":"AAAA"}"#.utf8)) == nil && ArisAgentHandshake.helloNonce(Data(#"{"nonce":"x","more":1}"#.utf8)) == nil,
          "fix134 wire proofs: the hello carries only a 32-byte nonce (never the token); anything else isn't one")
    // The helper's side: its answer proves it, and it takes the app's proof for that hello only.
    guard let (reply, hello) = ArisAgentHello.answer(ArisAgentHandshake.helloBody(nonce: app), token: wireToken),
          let answered = ArisAgentHandshake.answer(reply) else { return check(false, "fix134 wire proofs: the helper answers a hello") }
    check(ArisAgentHandshake.isAgentProof(answered.proof, key: key, app: app, agent: answered.nonce) && hello.app == app && hello.agent == answered.nonce,
          "fix134 wire proofs: the helper's answer proves it for the app's nonce, with a nonce of its own")
    let good = ArisAgentHandshake.appProof(key: key, app: app, agent: answered.nonce).base64EncodedString()
    let stale = ArisAgentHandshake.appProof(key: key, app: app, agent: agent).base64EncodedString()
    check(hello.accepts([ArisAgentHandshake.proofHeader: good], token: wireToken) && !hello.accepts([ArisAgentHandshake.proofHeader: stale], token: wireToken)
          && !hello.accepts([:], token: wireToken) && !hello.accepts([ArisAgentHandshake.proofHeader: good], token: wireToken + "x")
          && !hello.accepts([ArisAgentHandshake.proofHeader: answered.proof.base64EncodedString()], token: wireToken),
          "fix134 wire proofs: the helper takes the app's proof for this hello, never one made for another (a replay), none, or its own")
    check(ArisAgentHello.answer(Data("{}".utf8), token: wireToken) == nil, "fix134 wire proofs: a hello without a nonce gets no answer")
    // Only a proven request may be the 24 MiB /ask, like one with the token.
    let limit = ArisAgentHello.limit(token: wireToken, hello: hello)
    check(limit("POST", "/ask", [ArisAgentHandshake.proofHeader: good]) == HTTPRequestParser.askBytes && limit("POST", "/ask", [:]) == HTTPRequestParser.maxBytes
          && limit("POST", "/ask", [ArisAgentHandshake.proofHeader: stale]) == HTTPRequestParser.maxBytes
          && HTTPRequestParser.agentLimit(token: wireToken)("POST", "/ask", [ClaudeHookToken.header: wireToken]) == HTTPRequestParser.askBytes,
          "fix134 wire proofs: /ask's 24 MiB only with the proof for this hello or the token")
}

// MARK: - Listeners on this Mac's loopback

/// A listener on 127.0.0.1 that keeps every byte each connection sent and answers with `serve`.
private final class WireListener: @unchecked Sendable {
    let queue = DispatchQueue(label: "fix134-wire-listener")
    private let lock = NSLock()
    private var bytes: [Data] = []
    private var listener: NWListener?
    var port: UInt16 = 0
    /// Called with each connection and what it has sent so far (all of it, on every new piece).
    var serve: (NWConnection, Int, Data) -> Void = { _, _, _ in }

    init?() {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        self.listener = listener
        listener.newConnectionHandler = { [self] connection in
            let index = lock.withLock { bytes.append(Data()); return bytes.count - 1 }
            connection.start(queue: queue)
            func read() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576) { [self] data, _, complete, error in
                    if let data { lock.withLock { bytes[index].append(data) } }
                    serve(connection, index, lock.withLock { bytes[index] })
                    if !complete, error == nil { read() }
                }
            }
            read()
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else { return nil }
        self.port = port
    }

    var received: [Data] { lock.withLock { bytes } }
    var all: String { received.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n----\n") }
    func stop() { listener?.cancel() }

    /// As aris-agent sends (main.swift's respond and stream): each piece a complete message, the last one final.
    static func send(_ connection: NWConnection, _ text: String, body: Data = Data(), close: Bool) {
        connection.send(content: Data(text.utf8) + body, contentContext: close ? .finalMessage : .defaultMessage, isComplete: true,
                        completion: .contentProcessed { _ in if close { connection.cancel() } })
    }
}

/// One request through the app's wire: (status, body) or the URLError code.
private func wireCall(_ path: String, body: [String: Any], port: UInt16, timeout: TimeInterval = 5) -> (Int?, Data?, URLError.Code?) {
    ArisAgentWire.port = port
    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!, timeoutInterval: timeout)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: (Int?, Data?, URLError.Code?) = (nil, nil, nil)
    Task {
        do {
            let (data, response) = try await ArisAgentWire.session.data(for: request)
            result = ((response as? HTTPURLResponse)?.statusCode, data, nil)
        } catch let error as URLError {
            result = (nil, nil, error.code)
        } catch {
            result = (nil, nil, .unknown)
        }
        done.signal()
    }
    _ = done.wait(timeout: .now() + timeout + 10)
    return result
}

private func fix134WireSquatters() {
    let secretBody: [String: Any] = ["op": "save", "id": "openai", "key": wireKey, "pid": 1]
    func leaked(_ text: String) -> Bool {
        text.contains(wireToken) || text.contains(wireKey) || text.contains("/api-brains") || text.lowercased().contains(ClaudeHookToken.header)
            || text.lowercased().contains(ArisAgentHandshake.proofHeader) || text.contains("openai")
    }
    // A squatter that answers the hello as a helper would, but without the token: a made-up proof.
    if let squatter = WireListener() {
        squatter.serve = { connection, _, sent in
            guard String(decoding: sent, as: UTF8.self).contains("\r\n\r\n{") else { return }
            let fake = ArisAgentHandshake.answerBody(proof: Data(repeating: 7, count: 32), nonce: ArisAgentHandshake.newNonce() ?? Data())
            WireListener.send(connection, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(fake.count)\r\n\r\n", body: fake, close: false)
        }
        let (status, _, code) = wireCall("/api-brains", body: secretBody, port: squatter.port)
        let text = squatter.all
        check(status == nil && code == .cannotConnectToHost && text.hasPrefix("POST /hello HTTP/1.1\r\n") && !leaked(text) && squatter.received.count == 1,
              "fix134 wire squatter: a listener without the token gets the hello's nonce and nothing else: no token, no key, no route (\(String(describing: code)))")
        squatter.stop()
    } else { check(false, "fix134 wire squatter: a listener") }
    // Squatters that answer otherwise: a 404 as any web server would, a 401, a close, silence.
    let answers: [(String, String?)] = [("404", "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n"), ("401", "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n"),
                                        ("close", ""), ("silence", nil),
                                        // Review of part 2: a length below zero once crashed the app before any proof.
                                        ("negative length", "HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n"),
                                        ("huge length", "HTTP/1.1 200 OK\r\nContent-Length: 99999999999999999999\r\n\r\n")]
    for (name, answer) in answers {
        guard let squatter = WireListener() else { check(false, "fix134 wire squatter (\(name)): a listener"); continue }
        squatter.serve = { connection, _, sent in
            guard String(decoding: sent, as: UTF8.self).contains("\r\n\r\n{"), let answer else { return }
            WireListener.send(connection, answer, close: answer.isEmpty)
        }
        let (status, _, code) = wireCall("/api-brains", body: secretBody, port: squatter.port, timeout: 2)
        check(status == nil && (code == .cannotConnectToHost || (name == "silence" && code == .timedOut)) && !leaked(squatter.all),
              "fix134 wire squatter (\(name)): nothing secret is sent (\(String(describing: code)))")
        squatter.stop()
    }
    // Nothing listens: the call fails as before (the monitor reads it as a helper that isn't running).
    if let gone = WireListener() {
        let port = gone.port
        gone.stop()
        Thread.sleep(forTimeInterval: 0.2)
        check(wireCall("/health", body: [:], port: port, timeout: 2).2 == .cannotConnectToHost, "fix134 wire: nothing listening is cannotConnectToHost, as before")
    }
}

/// A helper built from the pieces aris-agent's server uses (main.swift: read, answerHello, handle): HTTPRequestParser
/// with ArisAgentHello.limit, ArisAgentHello.answer for the hello, and the token or the hello's proof for the request.
private final class WireAgent {
    let listener: WireListener
    private let lock = NSLock()
    private var hellos: [Int: ArisAgentHello] = [:]
    private var answered: Set<Int> = []
    private(set) var helloAnswers: [Data] = []
    private(set) var requests: [HTTPRequest] = []
    var stream: [String]?

    init?() {
        guard let listener = WireListener() else { return nil }
        self.listener = listener
        listener.serve = { [weak self] connection, index, sent in self?.serve(connection, index, sent) }
    }

    private func serve(_ connection: NWConnection, _ index: Int, _ sent: Data) {
        let hello = lock.withLock { hellos[index] }
        var buffer = sent
        if hello != nil, let end = sent.range(of: Data("\r\n\r\n".utf8)), case .complete(let first) = HTTPRequestParser.parse(sent) {
            // The bytes after the hello: the one request.
            buffer = sent.subdata(in: (end.upperBound + first.body.count)..<sent.count)
        }
        guard case .complete(let request) = HTTPRequestParser.parse(buffer, limit: ArisAgentHello.limit(token: wireToken, hello: hello)) else { return }
        guard lock.withLock({ answered.insert(index * 2 + (hello == nil ? 0 : 1)).inserted }) else { return }
        if hello == nil, request.method == "POST", request.path == ArisAgentHandshake.path {
            guard request.isLocalClient(port: Int(listener.port)), let (reply, made) = ArisAgentHello.answer(request.body, token: wireToken) else {
                return WireListener.send(connection, "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n", close: true)
            }
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(reply.count)\r\n\r\n"
            lock.withLock { hellos[index] = made; helloAnswers.append(Data(head.utf8) + reply) }
            return WireListener.send(connection, head, body: reply, close: false)
        }
        lock.withLock { requests.append(request) }
        guard request.hasToken(wireToken) || hello?.accepts(request.headers, token: wireToken) == true else {
            return WireListener.send(connection, "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", close: true)
        }
        if let lines = stream {
            WireListener.send(connection, "HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nConnection: close\r\n\r\n", close: false)
            for (position, line) in lines.enumerated() {
                listener.queue.asyncAfter(deadline: .now() + 0.05 * Double(position + 1)) {
                    WireListener.send(connection, line + "\n", close: position == lines.count - 1)
                }
            }
            return
        }
        let body = Data(#"{"ok":true,"got":\#(request.body.count)}"#.utf8)
        WireListener.send(connection, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n", body: body, close: true)
    }

    var seen: [HTTPRequest] { lock.withLock { requests } }
    var answers: [Data] { lock.withLock { helloAnswers } }
}

private func fix134WireAgent() {
    guard let agent = WireAgent() else { return check(false, "fix134 wire agent: a listener") }
    defer { agent.listener.stop() }
    let (status, data, code) = wireCall("/api-brains", body: ["op": "save", "key": wireKey], port: agent.listener.port)
    let request = agent.seen.first
    check(status == 200 && code == nil && data.map { String(decoding: $0, as: UTF8.self).hasPrefix(#"{"ok":true"#) } == true && agent.seen.count == 1
          && request?.path == "/api-brains" && request?.headers[ArisAgentHandshake.proofHeader] != nil && request?.headers[ClaudeHookToken.header] == nil
          && request?.headers["host"] == "127.0.0.1:\(agent.listener.port)" && request?.isLocalClient(port: Int(agent.listener.port)) == true
          && String(decoding: request?.body ?? Data(), as: UTF8.self).contains(wireKey) && !agent.listener.all.contains(wireToken),
          "fix134 wire agent: the real helper's handshake completes; the request goes after it with the proof, never the token (\(String(describing: code)))")
    // A stream (the answer of /ask): lines as they come, to the close.
    agent.stream = [#"{"type":"status","text":"a"}"#, #"{"type":"delta","text":"b"}"#, #"{"type":"answer","text":"c"}"#]
    ArisAgentWire.port = agent.listener.port
    var streamRequest = URLRequest(url: URL(string: "http://127.0.0.1:\(agent.listener.port)/ask")!, timeoutInterval: 5)
    streamRequest.httpMethod = "POST"
    streamRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    streamRequest.httpBody = Data(#"{"text":"hi"}"#.utf8)
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var lines: [String] = []
    nonisolated(unsafe) var streamStatus: Int?
    Task {
        if let (bytes, response) = try? await URLSession(configuration: ArisAgentWire.configuration()).bytes(for: streamRequest) {
            streamStatus = (response as? HTTPURLResponse)?.statusCode
            do { for try await line in bytes.lines { lines.append(line) } } catch {}
        }
        done.signal()
    }
    _ = done.wait(timeout: .now() + 10)
    check(streamStatus == 200 && lines == agent.stream!, "fix134 wire agent: a stream's lines arrive one by one to the close (\(lines))")
    // A listener that replays the real helper's answer from before: the app's new nonce makes it fail; nothing more goes.
    guard let recorded = agent.answers.first, let replayer = WireListener() else { return check(false, "fix134 wire replay: a recorded answer") }
    replayer.serve = { connection, _, sent in
        guard String(decoding: sent, as: UTF8.self).contains("\r\n\r\n{") else { return }
        connection.send(content: recorded, completion: .contentProcessed { _ in })
    }
    let (replayed, _, replayCode) = wireCall("/api-brains", body: ["op": "save", "key": wireKey], port: replayer.port)
    check(replayed == nil && replayCode == .cannotConnectToHost && replayer.received.count == 1 && !replayer.all.contains(wireKey)
          && !replayer.all.lowercased().contains(ArisAgentHandshake.proofHeader) && !replayer.all.contains(wireToken),
          "fix134 wire replay: a real helper's answer replayed is refused; the listener gets no proof, token or key")
    replayer.stop()
    // The other way round: an app's proof replayed on a new connection to the helper (after a new hello) is refused.
    guard let proof = request?.headers[ArisAgentHandshake.proofHeader] else { return check(false, "fix134 wire replay: a recorded proof") }
    let raw = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: agent.listener.port)!, using: .tcp)
    let queue = DispatchQueue(label: "fix134-wire-raw")
    let rawDone = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var rawAnswer = Data()
    nonisolated(unsafe) var sentAgain = false
    raw.start(queue: queue)
    let hello = ArisAgentHandshake.helloBody(nonce: ArisAgentHandshake.newNonce() ?? Data())
    let body = Data(#"{"op":"list"}"#.utf8)
    let host = "127.0.0.1:\(agent.listener.port)"
    let bytes = Data("POST /hello HTTP/1.1\r\nHost: \(host)\r\nContent-Type: application/json\r\nContent-Length: \(hello.count)\r\n\r\n".utf8) + hello
    raw.send(content: bytes, completion: .contentProcessed { _ in })
    func readAll() {
        raw.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
            if let data { rawAnswer.append(data) }
            let text = String(decoding: rawAnswer, as: UTF8.self)
            if !sentAgain, text.components(separatedBy: "HTTP/1.1 ").count == 2, text.contains("}") {
                sentAgain = true
                let again = Data("POST /api-brains HTTP/1.1\r\nHost: \(host)\r\nContent-Type: application/json\r\n\(ArisAgentHandshake.proofHeader): \(proof)\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body
                raw.send(content: again, completion: .contentProcessed { _ in })
            }
            if complete || error != nil || text.components(separatedBy: "HTTP/1.1 ").count == 3 { rawDone.signal(); return }
            readAll()
        }
    }
    readAll()
    _ = rawDone.wait(timeout: .now() + 5)
    raw.cancel()
    check(String(decoding: rawAnswer, as: UTF8.self).contains("HTTP/1.1 401 Unauthorized"),
          "fix134 wire replay: an app's proof replayed on a new connection is refused (401)")
}

private func fix134WireSources() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("..").standardized
    let read = { (path: String) in (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let main = read("ArisAgent/main.swift")
    check(main.contains("if buffer.hello == nil, request.method == \"POST\", request.path == ArisAgentHandshake.path { return answerHello(request, on: connection) }")
          && main.contains("request.hasToken(token) || hello?.accepts(request.headers, token: token) == true")
          && main.contains("guard let (reply, hello) = ArisAgentHello.answer(request.body, token: token)")
          && main.contains("queue.async { read(connection, buffer: RequestBuffer(hello: hello)) }")
          && main.contains("ArisAgentHello.limit(token: ClaudeHookToken.load(), hello: hello)"),
          "fix134 wire sources: aris-agent answers the hello first, then takes the proof (or the token) for the one request after it")
    // No app request carries the token, and every request to the helper's port goes through the wire.
    let enumerator = FileManager.default.enumerator(at: root.appendingPathComponent("Aris"), includingPropertiesForKeys: nil)
    var setsToken: [String] = [], bypasses: [String] = []
    while let url = enumerator?.nextObject() as? URL {
        guard url.pathExtension == "swift", let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
        let name = url.lastPathComponent
        if text.contains("forHTTPHeaderField: ClaudeHookToken.header") || text.contains("forHTTPHeaderField: ClaudeHookToken.legacyHeader") { setsToken.append(name) }
        if text.contains("http://127.0.0.1:23351"), text.contains("ArisNoStore.session") { bypasses.append(name) }
    }
    let client = read("Aris/private/Aris/ArisAgentClient.swift")
    check(setsToken.isEmpty && bypasses.isEmpty && client.contains("let configuration = ArisAgentWire.configuration()")
          && client.contains("(task == nil ? ArisAgentWire.session : taskSession).bytes(for: request)"),
          "fix134 wire sources: no app request sets the token (\(setsToken)), none to the helper bypasses the wire (\(bypasses))")
}
