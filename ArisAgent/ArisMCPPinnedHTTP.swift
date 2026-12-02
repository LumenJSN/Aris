//
//  ArisMCPPinnedHTTP.swift
//  aris-agent
//
//  One HTTP/1.1 exchange over a connection made to one exact address, for the MCP sign-in (fix134, part 2: DNS
//  rebinding). The sign-in used to judge a host by resolving it (ArisMCPHostCheck) and then let URLSession resolve it
//  again to connect, so a name that answered a public address first and a private one next sent a code, a refresh token
//  or a client secret to this Mac or the LAN. Now ArisMCPLiveFetch resolves the name once, checks every address it
//  gives, and connects to one of those exact addresses here; the name stays the Host header, TLS's server name and the
//  name the certificate is checked against. The request is written and the answer read by hand (Content-Length,
//  chunked, or to the close; at most `maxBytes`; nothing compressed, cached or kept). Pure apart from `live` (tested).
//

import Foundation
import Network
import Security

/// How one exchange ended: the answer; nothing sent (the connection didn't come up: another checked address may be
/// tried); or a failure after the request went.
enum ArisMCPPinnedOutcome: Equatable {
    case reply(ArisMCPWebReply)
    case unreachable(String)
    case failed(String)
}

/// One request to send to one checked address.
struct ArisMCPPinnedExchange {
    /// The numeric address connected to (one the host's check passed).
    let address: String
    let port: UInt16
    /// The name: Host header, TLS server name, certificate name.
    let host: String
    let tls: Bool
    /// The whole request as written (ArisMCPPinnedHTTP.requestBytes).
    let request: Data
    let maxBytes: Int
    let timeout: TimeInterval
}

enum ArisMCPPinnedHTTP {
    static let maxHead = 64 * 1_024
    /// The most informational (1xx) heads passed over before an answer.
    static let maxInformational = 4

    // MARK: - The request

    /// `request` as HTTP/1.1 bytes for `host` (its port written when it isn't the scheme's own), closing after the
    /// answer, asking for no compression. Nil when it can't be written safely: a method, header or target holding a
    /// line break, a space or a control character.
    static func requestBytes(_ request: URLRequest, host: String, port: UInt16, tls: Bool) -> Data? {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let method = request.httpMethod ?? "GET"
        guard !method.isEmpty, method.allSatisfy({ $0.isASCII && $0.isUppercase }) else { return nil }
        var target = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        if let query = parts.percentEncodedQuery { target += "?" + query }
        guard target.hasPrefix("/"), target.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7f }) else { return nil }
        let named = host.contains(":") ? "[\(host)]" : host
        let hostHeader = port == (tls ? 443 : 80) ? named : "\(named):\(port)"
        var lines = ["\(method) \(target) HTTP/1.1", "Host: \(hostHeader)"]
        let reserved: Set<String> = ["host", "content-length", "connection", "accept-encoding", "transfer-encoding", "te", "upgrade", "keep-alive"]
        var userAgent = false
        for (name, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard isToken(name), value.unicodeScalars.allSatisfy({ $0 == "\t" || ($0.value >= 0x20 && $0.value != 0x7f) }) else { return nil }
            if reserved.contains(name.lowercased()) { continue }
            if name.lowercased() == "user-agent" { userAgent = true }
            lines.append("\(name): \(value)")
        }
        if !userAgent { lines.append("User-Agent: Aris") }
        lines.append("Accept-Encoding: identity")
        lines.append("Connection: close")
        let body = request.httpBody ?? Data()
        if !body.isEmpty || ["POST", "PUT", "PATCH"].contains(method) { lines.append("Content-Length: \(body.count)") }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
    }

    /// An HTTP token (a header's name): letters, digits and a few marks.
    private static func isToken(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "!#$%&'*+-.^_`|~".unicodeScalars.contains($0)) }
    }

    // MARK: - The answer

    enum Parsed: Equatable {
        case incomplete
        case invalid
        case tooLarge
        case complete(ArisMCPWebReply)
    }

    /// The answer in `data` so far (`closed`: the server closed the connection, nothing more comes). Informational
    /// heads (1xx) are passed over; the body is read by its Content-Length, in chunks, or to the close.
    static func parse(_ data: Data, closed: Bool, maxBytes: Int) -> Parsed {
        var start = data.startIndex
        var informational = 0
        while true {
            let window = data[start..<min(data.endIndex, start + maxHead + 4)]
            guard let end = window.range(of: Data("\r\n\r\n".utf8)) else {
                return data.endIndex - start > maxHead || closed ? .invalid : .incomplete
            }
            guard let head = String(data: data[start..<end.lowerBound], encoding: .utf8) else { return .invalid }
            let lines = head.components(separatedBy: "\r\n")
            let status = lines[0].split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard status.count >= 2, status[0].hasPrefix("HTTP/1."), status[1].count == 3, let code = Int(status[1]), (100...599).contains(code) else { return .invalid }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { return .invalid }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return .invalid }
                headers[name] = headers[name].map { $0 + ", " + value } ?? value
            }
            let bodyStart = end.upperBound
            // 100 Continue, 103 Early Hints: another head follows. No upgrade is ever asked for.
            if code < 200 {
                informational += 1
                guard code != 101, informational <= maxInformational else { return .invalid }
                start = bodyStart
                continue
            }
            let rest = data[bodyStart...]
            func reply(_ body: Data) -> Parsed { .complete(ArisMCPWebReply(status: code, headers: headers, body: body)) }
            if code == 204 || code == 304 { return reply(Data()) }
            if let coding = headers["transfer-encoding"] {
                guard coding.lowercased().split(separator: ",").last?.trimmingCharacters(in: .whitespaces) == "chunked" else { return .invalid }
                return chunked(rest, closed: closed, maxBytes: maxBytes, reply: reply)
            }
            if let declared = headers["content-length"] {
                let values = Set(declared.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
                guard values.count == 1, let text = values.first, !text.isEmpty, text.allSatisfy(\.isNumber), let length = Int(text) else { return .invalid }
                if length > maxBytes { return .tooLarge }
                // More than the body after it: a server that won't stop.
                if rest.count > length + maxHead { return .invalid }
                if rest.count >= length { return reply(Data(rest.prefix(length))) }
                return closed ? .invalid : .incomplete
            }
            if rest.count > maxBytes { return .tooLarge }
            return closed ? reply(Data(rest)) : .incomplete
        }
    }

    /// A chunked body (RFC 9112 §7.1): its chunks joined once the last chunk and the trailers are in.
    private static func chunked(_ data: Data, closed: Bool, maxBytes: Int, reply: (Data) -> Parsed) -> Parsed {
        var body = Data()
        var index = data.startIndex
        let lineEnd = Data("\r\n".utf8)
        let short: Parsed = closed ? .invalid : .incomplete
        while true {
            // A size line is a few hex digits and maybe an extension: one that runs on is refused.
            guard let sizeEnd = data[index...].prefix(1_024).range(of: lineEnd) else { return data.endIndex - index > 1_024 ? .invalid : short }
            guard let line = String(data: data[index..<sizeEnd.lowerBound], encoding: .ascii) else { return .invalid }
            let digits = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard !digits.isEmpty, digits.count <= 8, digits.allSatisfy(\.isHexDigit), let size = Int(digits, radix: 16) else { return .invalid }
            index = sizeEnd.upperBound
            if size == 0 {
                // Trailers (if any, within a head's size), then an empty line.
                if data[index...].starts(with: lineEnd) { return reply(body) }
                if data[index...].prefix(maxHead + 4).range(of: Data("\r\n\r\n".utf8)) != nil { return reply(body) }
                return data.endIndex - index > maxHead ? .invalid : short
            }
            guard body.count + size <= maxBytes else { return .tooLarge }
            guard data.endIndex - index >= size + 2 else { return short }
            body.append(data[index..<(index + size)])
            guard data[(index + size)...].starts(with: lineEnd) else { return .invalid }
            index += size + 2
        }
    }

    // MARK: - The connection

    /// Connects to exactly `exchange.address`, checks the connection's far end is that address, sends the request and
    /// reads the answer. With TLS the certificate must be valid for `exchange.host`, which is also the server name sent.
    static func live(_ exchange: ArisMCPPinnedExchange) -> ArisMCPPinnedOutcome {
        let bare = exchange.address.split(separator: "%", maxSplits: 1).first.map(String.init) ?? exchange.address
        let host: NWEndpoint.Host
        if !exchange.address.contains(":"), let v4 = IPv4Address(bare) { host = .ipv4(v4) }
        else if let v6 = IPv6Address(exchange.address) ?? IPv6Address(bare) { host = .ipv6(v6) }
        else { return .unreachable("the service's address couldn't be used") }
        guard let port = NWEndpoint.Port(rawValue: exchange.port) else { return .unreachable("the service's address couldn't be used") }
        let queue = DispatchQueue(label: "com.lumenjsn.aris.agent.mcp-pinned")
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = max(1, Int(exchange.timeout))
        var tls: NWProtocolTLS.Options?
        if exchange.tls {
            let options = NWProtocolTLS.Options()
            let security = options.securityProtocolOptions
            // An address written as a number is no server name to send.
            if ArisMCPOAuthCore.isPrivateAddress(exchange.host) == nil { sec_protocol_options_set_tls_server_name(security, exchange.host) }
            sec_protocol_options_add_tls_application_protocol(security, "http/1.1")
            let name = exchange.host
            sec_protocol_options_set_verify_block(security, { _, trust, complete in
                let checked = sec_trust_copy_ref(trust).takeRetainedValue()
                SecTrustSetPolicies(checked, SecPolicyCreateSSL(true, name as CFString))
                complete(SecTrustEvaluateWithError(checked, nil))
            }, queue)
            tls = options
        }
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.preferNoProxies = true
        let connection = NWConnection(host: host, port: port, using: parameters)
        let run = PinnedRun(exchange: exchange, connection: connection, expected: host)
        connection.stateUpdateHandler = { state in run.changed(state) }
        connection.start(queue: queue)
        if run.done.wait(timeout: .now() + exchange.timeout * 2 + 1) == .timedOut {
            connection.cancel()
            return .failed("the service didn't answer in time")
        }
        connection.cancel()
        return run.result ?? .failed("the service sent no answer")
    }

    /// The same numeric address (a connection's far end against the one asked for).
    static func sameAddress(_ a: NWEndpoint.Host, _ b: NWEndpoint.Host) -> Bool {
        switch (a, b) {
        case (.ipv4(let x), .ipv4(let y)): return x.rawValue == y.rawValue
        case (.ipv6(let x), .ipv6(let y)): return x.rawValue == y.rawValue
        default: return false
        }
    }

    /// One live exchange's state, on its connection's queue.
    private final class PinnedRun: @unchecked Sendable {
        let exchange: ArisMCPPinnedExchange
        let connection: NWConnection
        let expected: NWEndpoint.Host
        let done = DispatchSemaphore(value: 0)
        private(set) var result: ArisMCPPinnedOutcome?
        private var received = Data()
        private var sent = false

        init(exchange: ArisMCPPinnedExchange, connection: NWConnection, expected: NWEndpoint.Host) {
            self.exchange = exchange
            self.connection = connection
            self.expected = expected
        }

        func finish(_ outcome: ArisMCPPinnedOutcome) {
            guard result == nil else { return }
            result = outcome
            connection.cancel()
            done.signal()
        }

        func changed(_ state: NWConnection.State) {
            switch state {
            case .ready:
                guard !sent else { return }
                // The far end must be the address checked, nothing the system chose instead.
                guard case .hostPort(let far, _)? = connection.currentPath?.remoteEndpoint, ArisMCPPinnedHTTP.sameAddress(far, expected) else {
                    return finish(.unreachable("the connection didn't go to the address that was checked"))
                }
                sent = true
                connection.send(content: exchange.request, completion: .contentProcessed { [self] error in
                    if let error { return finish(.failed("couldn't reach the service: \(error.localizedDescription)")) }
                    receive()
                })
            case .failed(let error), .waiting(let error):
                let why = "couldn't reach the service: \(error.localizedDescription)"
                finish(sent ? .failed(why) : .unreachable(why))
            case .cancelled:
                finish(sent ? .failed("the service sent no answer") : .unreachable("the service sent no answer"))
            default:
                break
            }
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, complete, error in
                if let data { received.append(data) }
                // Never more than an answer can be: the heads, the body, a chunked body's framing.
                if received.count > exchange.maxBytes + ArisMCPPinnedHTTP.maxHead * (ArisMCPPinnedHTTP.maxInformational + 2) + exchange.maxBytes / 8 {
                    return finish(.failed("the service's answer was too large"))
                }
                let closed = complete || error != nil
                switch ArisMCPPinnedHTTP.parse(received, closed: closed, maxBytes: exchange.maxBytes) {
                case .complete(let reply): return finish(.reply(reply))
                case .tooLarge: return finish(.failed("the service's answer was too large"))
                case .invalid: return finish(.failed(error.map { "couldn't reach the service: \($0.localizedDescription)" } ?? "the service's answer couldn't be read"))
                case .incomplete:
                    if closed { return finish(.failed("the service's answer couldn't be read")) }
                    receive()
                }
            }
        }
    }
}
