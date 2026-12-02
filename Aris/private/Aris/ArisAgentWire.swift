//
//  ArisAgentWire.swift
//  Aris
//
//  How the app reaches aris-agent on 127.0.0.1:23351 (fix134, part 2): a URLProtocol behind sessions of its own
//  (`session`, `taskSession`), so every request the app makes there keeps its URLSession call (data, bytes, a task fired
//  and forgotten) and goes over a connection of its own on which the helper has first proved it holds the token
//  (ArisAgentHandshake). Before that proof checks out nothing but the hello's random nonce is sent; the token never goes
//  on the wire, and no request the app builds carries it (one that went out some other way would be refused, never
//  answered). A caller sees what URLSession gave it before: the status and headers, the body as it comes, and URLError
//  codes: .cannotConnectToHost when nothing listens or the listener can't prove itself, .networkConnectionLost when the
//  connection drops early, .timedOut after the request's timeout of silence.
//

import CryptoKit
import Foundation
import Network
import os

final class ArisAgentWire: URLProtocol, @unchecked Sendable {
    /// The helper's port (ArisAgentInstall.port); the tests point it at a listener of their own.
    nonisolated(unsafe) static var port: UInt16 = 23351
    /// The token the handshake's key comes from (the token file); the tests give their own.
    nonisolated(unsafe) static var token: () -> String? = { ClaudeHookToken.load() }
    static let maxHead = 64 * 1_024
    private static let log = Logger(subsystem: "com.lumenjsn.aris", category: "agent-wire")

    /// ArisNoStore's configuration with this protocol in front: what goes to the helper's port goes this way only.
    static func configuration() -> URLSessionConfiguration {
        let configuration = ArisNoStore.configuration()
        configuration.protocolClasses = [ArisAgentWire.self] + (configuration.protocolClasses ?? [])
        return configuration
    }

    /// The session for every request to aris-agent.
    static let session = URLSession(configuration: configuration())

    /// Whether `url` is the helper's: http://127.0.0.1:<port>.
    static func isAgent(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "http" && url?.host == "127.0.0.1" && url?.port == Int(port)
    }

    override class func canInit(with request: URLRequest) -> Bool { isAgent(request.url) }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    // MARK: - One request

    private enum Stage { case connecting, hello, answer, finished }

    private let queue = DispatchQueue(label: "com.lumenjsn.aris.agent-wire")
    private var connection: NWConnection?
    private var clientThread: Thread?
    private var stage = Stage.connecting
    private var received = Data()
    private var key: SymmetricKey?
    private var appNonce = Data()
    private var body = Data()
    /// The answer's head was passed on: how much of its body is still to come (nil: to the close).
    private var headDelivered = false
    private var remaining: Int?
    private var idle: DispatchWorkItem?

    override func startLoading() {
        clientThread = Thread.current
        guard let token = Self.token(), let nonce = ArisAgentHandshake.newNonce(), let port = NWEndpoint.Port(rawValue: Self.port) else {
            return queue.async { self.fail(.cannotConnectToHost) }
        }
        key = ArisAgentHandshake.key(token: token)
        appNonce = nonce
        body = request.httpBody ?? Self.read(request.httpBodyStream) ?? Data()
        let connection = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [self] state in changed(state) }
        queue.async { [self] in
            armIdle()
            connection.start(queue: queue)
        }
    }

    override func stopLoading() {
        queue.async { [self] in
            stage = .finished
            close()
        }
    }

    private func changed(_ state: NWConnection.State) {
        guard stage != .finished else { return }
        switch state {
        case .ready:
            guard stage == .connecting, let connection else { return }
            stage = .hello
            let hello = ArisAgentHandshake.helloBody(nonce: appNonce)
            let head = "POST \(ArisAgentHandshake.path) HTTP/1.1\r\nHost: 127.0.0.1:\(Self.port)\r\nContent-Type: application/json\r\nContent-Length: \(hello.count)\r\n\r\n"
            connection.send(content: Data(head.utf8) + hello, completion: .contentProcessed { [self] error in
                if error != nil { fail(.cannotConnectToHost) }
            })
            receive()
        case .failed, .waiting:
            fail(stage == .answer ? .networkConnectionLost : .cannotConnectToHost)
        default:
            break
        }
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576) { [self] data, _, complete, error in
            guard stage != .finished else { return }
            if let data, !data.isEmpty {
                received.append(data)
                armIdle()
            }
            process(closed: complete || error != nil, broken: error != nil)
            if stage != .finished { receive() }
        }
    }

    /// What has come so far: the hello's answer (checked before anything else is sent), then the request's. `broken`:
    /// the connection failed rather than closed (a reset), so an answer read to the close is cut, not whole.
    private func process(closed: Bool, broken: Bool = false) {
        switch stage {
        case .hello:
            guard let (status, headers, start) = Self.head(received) else {
                if received.count > Self.maxHead || closed { refuse("no answer to the hello") }
                return
            }
            guard status == 200, let length = Self.length(headers), (0...4_096).contains(length) else { return refuse("hello answered \(status)") }
            guard received.count - start >= length else {
                if closed { refuse("the hello's answer was cut short") }
                return
            }
            let answer = received.subdata(in: start..<(start + length))
            received = received.subdata(in: (start + length)..<received.count)
            guard let key, let (proof, agentNonce) = ArisAgentHandshake.answer(answer),
                  ArisAgentHandshake.isAgentProof(proof, key: key, app: appNonce, agent: agentNonce) else {
                return refuse("the listener couldn't prove it is Aris's helper")
            }
            guard let outgoing = Self.requestBytes(request, body: body, port: Self.port,
                                                   proof: ArisAgentHandshake.appProof(key: key, app: appNonce, agent: agentNonce)) else {
                return fail(.badURL)
            }
            stage = .answer
            body = Data()
            connection?.send(content: outgoing, completion: .contentProcessed { [self] error in
                if error != nil { fail(.networkConnectionLost) }
            })
            if !received.isEmpty || closed { process(closed: closed, broken: broken) }
        case .answer:
            if !headDelivered {
                guard let (status, headers, start) = Self.head(received) else {
                    if received.count > Self.maxHead || closed { fail(.networkConnectionLost) }
                    return
                }
                guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
                    return fail(.badServerResponse)
                }
                // A length that isn't a plain number (or is below zero) can't be read: the answer is refused.
                if headers["content-length"] != nil, Self.length(headers) == nil { return fail(.badServerResponse) }
                headDelivered = true
                remaining = Self.length(headers)
                received = received.subdata(in: start..<received.count)
                onClient { $0.client?.urlProtocol($0, didReceive: response, cacheStoragePolicy: .notAllowed) }
            }
            if !received.isEmpty {
                let take = remaining.map { min($0, received.count) } ?? received.count
                let piece = received.prefix(take)
                received = received.subdata(in: (received.startIndex + take)..<received.endIndex)
                if let left = remaining { remaining = left - take }
                if !piece.isEmpty { onClient { $0.client?.urlProtocol($0, didLoad: Data(piece)) } }
            }
            if remaining == 0 || (closed && !broken && remaining == nil) {
                stage = .finished
                close()
                onClient { $0.client?.urlProtocolDidFinishLoading($0) }
            } else if closed {
                fail(.networkConnectionLost)
            }
        case .connecting, .finished:
            break
        }
    }

    /// The listener didn't prove it holds the token (or didn't answer as the helper does): nothing more goes to it.
    private func refuse(_ why: String) {
        Self.log.error("helper port refused: \(why, privacy: .public); nothing was sent to it")
        fail(.cannotConnectToHost)
    }

    private func fail(_ code: URLError.Code) {
        guard stage != .finished else { return }
        stage = .finished
        close()
        onClient { $0.client?.urlProtocol($0, didFailWithError: URLError(code)) }
    }

    private func close() {
        idle?.cancel()
        idle = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
    }

    /// The request's own timeout counts silence: each piece that arrives starts it again.
    private func armIdle() {
        idle?.cancel()
        let limit = request.timeoutInterval > 0 ? request.timeoutInterval : 60
        let item = DispatchWorkItem { [weak self] in self?.fail(.timedOut) }
        idle = item
        queue.asyncAfter(deadline: .now() + limit, execute: item)
    }

    /// URLProtocol's client is told on the thread that started the load.
    private func onClient(_ work: @escaping (ArisAgentWire) -> Void) {
        let call = ClientCall { work(self) }
        guard let thread = clientThread else { return call.run() }
        call.perform(#selector(ClientCall.run), on: thread, with: nil, waitUntilDone: false, modes: [RunLoop.Mode.common.rawValue])
    }

    private final class ClientCall: NSObject {
        let work: () -> Void
        init(_ work: @escaping () -> Void) { self.work = work }
        @objc func run() { work() }
    }

    // MARK: - The words on the wire

    /// The request as HTTP/1.1 bytes to the helper's port, with the app's proof and never a token: method and target,
    /// Host, the request's own headers (no token, no length or connection of its own), the proof, the length, close.
    static func requestBytes(_ request: URLRequest, body: Data, port: UInt16, proof: Data) -> Data? {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let method = request.httpMethod ?? "GET"
        var target = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        if let query = parts.percentEncodedQuery { target += "?" + query }
        guard method.allSatisfy({ $0.isASCII && $0.isUppercase }), target.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7f }) else { return nil }
        let dropped: Set<String> = [ClaudeHookToken.header, ClaudeHookToken.legacyHeader, ArisAgentHandshake.proofHeader, "host", "content-length",
                                    "connection", "transfer-encoding", "origin"]
        var lines = ["\(method) \(target) HTTP/1.1", "Host: 127.0.0.1:\(port)"]
        for (name, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) where !dropped.contains(name.lowercased()) {
            guard !name.isEmpty, (name + value).unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7f }), !name.contains(":") else { return nil }
            lines.append("\(name): \(value)")
        }
        lines.append("\(ArisAgentHandshake.proofHeader): \(proof.base64EncodedString())")
        lines.append("Content-Length: \(body.count)")
        lines.append("Connection: close")
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
    }

    /// A Content-Length that is a plain number (digits only, so never below zero); nil otherwise or when there is none.
    static func length(_ headers: [String: String]) -> Int? {
        guard let text = headers["content-length"], !text.isEmpty, text.count <= 12, text.allSatisfy(\.isASCII), text.allSatisfy(\.isNumber) else { return nil }
        return Int(text)
    }

    /// An answer's status line and headers (names lowercased) and where its body starts; nil until they are all there.
    static func head(_ data: Data) -> (status: Int, headers: [String: String], bodyStart: Data.Index)? {
        guard let end = data.prefix(maxHead + 4).range(of: Data("\r\n\r\n".utf8)),
              let text = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ")
        guard status.count >= 2, status[0].hasPrefix("HTTP/1."), let code = Int(status[1]) else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 { headers[parts[0].trimmingCharacters(in: .whitespaces).lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
        }
        return (code, headers, end.upperBound)
    }

    /// A body URLSession handed over as a stream, read whole.
    private static func read(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = stream.read(&chunk, maxLength: chunk.count)
            if count < 0 { return nil }
            if count == 0 { break }
            data.append(chunk, count: count)
        }
        return data
    }
}
