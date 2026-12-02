//
//  ArisMCPOAuthLoopback.swift
//  aris-agent
//
//  Where the browser comes back after the user signs in: a listener on 127.0.0.1 only, open only while one sign-in waits
//  (at most its time limit), that takes exactly one answer: GET /callback carrying the state this sign-in made. A wrong
//  state ends the sign-in (a page from an earlier attempt, or someone else's); any other path is a 404 and the wait goes
//  on. After the answer, or the time limit, or a cancel, the listener and every connection close. No timer outlives it.
//

import Foundation
import Network

final class ArisMCPOAuthLoopback {
    enum Outcome: Equatable {
        case code(String, issuer: String?)
        /// The service said no (its error code, a plain word).
        case denied(String)
        case stateMismatch
        case timedOut
        case cancelled
        case failed(String)
    }

    static let maxRequest = 16 * 1_024
    /// How long one connection may take to send its request.
    static let readTimeout: TimeInterval = 10

    private let state: String
    private let wantedPort: UInt16?
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "com.lumenjsn.aris.mcp.oauth.loopback")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var outcome: Outcome?
    private var deadline: DispatchWorkItem?
    /// Each connection's read limit, cancelled when the sign-in ends (no timer outlives it).
    private var slowItems: [ObjectIdentifier: DispatchWorkItem] = [:]
    /// Answers with a wrong state so far: each gets a 400 and the wait goes on (any web page could send one, and
    /// must not be able to end the user's sign-in), until `maxStrikes` of them end it.
    private var strikes = 0
    static let maxStrikes = 10
    private let finished = DispatchSemaphore(value: 0)
    private(set) var port: UInt16?

    /// `port`: a fixed one (the user's own client), else any free one.
    init(state: String, port: UInt16?, timeout: TimeInterval) {
        self.state = state
        wantedPort = port
        self.timeout = timeout
    }

    /// Starts listening; the port, or why not. Blocks until the listener is ready (a few seconds at most).
    func start() -> Result<UInt16, ArisMCPWhy> {
        let parameters = NWParameters.tcp
        let port = wantedPort.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.allowLocalEndpointReuse = false
        let listener: NWListener
        do { listener = try NWListener(using: parameters) } catch {
            return .failure(ArisMCPWhy(wantedPort.map { "포트 \($0)을 열지 못했어요. 다른 프로그램이 쓰고 있을 수 있어요." } ?? "로그인을 받을 포트를 열지 못했어요."))
        }
        let ready = DispatchSemaphore(value: 0)
        var failed = false
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: ready.signal()
            case .failed:
                failed = true
                ready.signal()
                self?.finish(.failed("the listener stopped"))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        self.listener = listener
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, !failed, let bound = listener.port?.rawValue else {
            queue.sync { finish(.failed("the listener didn't start")) }
            return .failure(ArisMCPWhy(wantedPort.map { "포트 \($0)을 열지 못했어요. 다른 프로그램이 쓰고 있을 수 있어요." } ?? "로그인을 받을 포트를 열지 못했어요."))
        }
        queue.sync {
            self.port = bound
            guard outcome == nil else { return }
            let item = DispatchWorkItem { [weak self] in self?.finish(.timedOut) }
            deadline = item
            queue.asyncAfter(deadline: .now() + timeout, execute: item)
        }
        return .success(bound)
    }

    /// Waits for the one answer (or the time limit, or a cancel).
    func wait() -> Outcome {
        finished.wait()
        finished.signal()
        return queue.sync { outcome ?? .cancelled }
    }

    func cancel() { queue.async { self.finish(.cancelled) } }

    /// Whether it still listens (the tests check it closes).
    var isListening: Bool { queue.sync { listener != nil } }

    // MARK: - On `queue`

    /// `answering`: the connection whose page is still being sent (it closes itself when sent).
    private func finish(_ result: Outcome, answering: NWConnection? = nil) {
        guard outcome == nil else { return }
        outcome = result
        deadline?.cancel()
        deadline = nil
        listener?.cancel()
        listener = nil
        slowItems.values.forEach { $0.cancel() }
        slowItems = [:]
        for connection in connections.values where connection !== answering { connection.cancel() }
        finished.signal()
    }

    private func accept(_ connection: NWConnection) {
        guard outcome == nil, connections.count < 8 else { return connection.cancel() }
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.connections[key] = nil
                self?.slowItems.removeValue(forKey: key)?.cancel()
            default: break
            }
        }
        connection.start(queue: queue)
        let slow = DispatchWorkItem { connection.cancel() }
        slowItems[key] = slow
        queue.asyncAfter(deadline: .now() + Self.readTimeout, execute: slow)
        read(connection, buffer: Data(), slow: slow)
    }

    private func read(_ connection: NWConnection, buffer: Data, slow: DispatchWorkItem) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxRequest) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch HTTPRequestParser.head(buffer) {
            case .complete(let head):
                slow.cancel()
                self.answer(head, on: connection)
            case .invalid:
                slow.cancel()
                self.reply(connection, status: "400 Bad Request", page: nil)
            case .incomplete:
                if complete || error != nil || buffer.count > Self.maxRequest {
                    slow.cancel()
                    connection.cancel()
                } else {
                    self.read(connection, buffer: buffer, slow: slow)
                }
            }
        }
    }

    /// What one request gets, and whether it ends the sign-in.
    static func judge(method: String, target: String, host: String?, port: UInt16, state expected: String) -> (status: String, outcome: Outcome?) {
        // Only this listener's own address (a page on another name, a DNS rebinding, gets nothing).
        let host = (host ?? "").lowercased()
        guard host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else { return ("400 Bad Request", nil) }
        guard method == "GET", let parts = URLComponents(string: "http://127.0.0.1" + target), parts.path == ArisMCPOAuthCore.callbackPath else {
            return ("404 Not Found", nil)
        }
        let items = parts.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        guard let state = value("state"), ArisMCPTurnCredential.same(state, expected) else { return ("400 Bad Request", .stateMismatch) }
        if let error = value("error") {
            let word = error.range(of: #"^[a-z_]{1,40}$"#, options: .regularExpression) != nil ? error : "error"
            return ("200 OK", .denied(word))
        }
        guard let code = value("code"), !code.isEmpty, code.count <= 4_096 else { return ("400 Bad Request", .failed("no code came back")) }
        return ("200 OK", .code(code, issuer: value("iss")))
    }

    private func answer(_ head: HTTPHead, on connection: NWConnection) {
        guard outcome == nil, let port else { return connection.cancel() }
        let (status, result) = Self.judge(method: head.method, target: head.path, host: head.headers["host"], port: port, state: state)
        reply(connection, status: status, page: result)
        if result == .stateMismatch {
            strikes += 1
            if strikes < Self.maxStrikes { return }
        }
        if let result { finish(result, answering: connection) }
    }

    /// The page the browser shows: Korean first, English under it. Never anything that came in the request.
    static func page(_ result: Outcome?) -> String {
        let (korean, english): (String, String)
        switch result {
        case .code?: (korean, english) = ("로그인됐어요. 이 탭은 닫아도 돼요.", "Signed in. You can close this tab.")
        case .denied?: (korean, english) = ("로그인이 취소됐어요. Aris로 돌아가세요.", "Sign-in was cancelled. Return to Aris.")
        case .stateMismatch?: (korean, english) = ("이전 로그인 시도의 페이지예요. Aris에서 다시 로그인해 주세요.", "That sign-in page was from an earlier attempt. Sign in again from Aris.")
        default: (korean, english) = ("이 주소에는 아무것도 없어요.", "Nothing here.")
        }
        return "<!doctype html><meta charset=\"utf-8\"><title>Aris</title><body style=\"font:15px -apple-system;margin:48px\"><p>\(korean)</p><p>\(english)</p></body>"
    }

    private func reply(_ connection: NWConnection, status: String, page result: Outcome?) {
        let body = Data(Self.page(result).utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n"
            + "Referrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
