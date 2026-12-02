//
//  ArisMCPWebFetch.swift
//  aris-agent
//
//  The one way the MCP sign-in and the service icons reach the web: nothing cached, no cookies, no credentials kept, at
//  most `maxBytes` back, a time limit, and no redirect except to the same https host (a redirect elsewhere would carry a
//  code, a token or a client secret to someone else). Every request is pinned (fix134, part 2): its host is resolved
//  once, every address checked (public only, unless it is the MCP server's own host, which may be on this Mac or the
//  LAN), and the connection made to one of exactly those addresses (ArisMCPPinnedHTTP), the name kept for the Host
//  header, TLS's server name and the certificate. Plain http only to the server's own host. A redirect is pinned again.
//  Blocks its caller (the settings route's own queue, never the agent's server queue). The tests swap in a fake.
//

import Foundation

struct ArisMCPWebReply: Equatable {
    let status: Int
    /// Header names lowercased.
    let headers: [String: String]
    let body: Data
}

protocol ArisMCPWebFetching: AnyObject {
    /// `ownHost`: the MCP server's own host (ArisMCPOAuthCore.ownHost), the one host that may be on this Mac or the LAN
    /// and reached over plain http; any other must resolve to public addresses only, and is connected to at one of them.
    func fetch(_ request: URLRequest, maxBytes: Int, ownHost: String?) -> Result<ArisMCPWebReply, ArisMCPWhy>
}

final class ArisMCPLiveFetch: ArisMCPWebFetching {
    static let timeout: TimeInterval = 30
    static let maxRedirects = 5
    /// At most this many of a host's checked addresses are tried, one after another, while none connects.
    static let maxAddresses = 3

    /// One exchange with one checked address (ArisMCPPinnedHTTP.live); the tests put a fake in.
    private let exchange: (ArisMCPPinnedExchange) -> ArisMCPPinnedOutcome

    init(exchange: @escaping (ArisMCPPinnedExchange) -> ArisMCPPinnedOutcome = ArisMCPPinnedHTTP.live) {
        self.exchange = exchange
    }

    func fetch(_ request: URLRequest, maxBytes: Int, ownHost: String?) -> Result<ArisMCPWebReply, ArisMCPWhy> {
        var request = request
        request.timeoutInterval = min(request.timeoutInterval, Self.timeout)
        for _ in 0...Self.maxRedirects {
            guard let url = request.url, let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty,
                  url.user == nil, url.password == nil else { return .failure(ArisMCPWhy("the service's address couldn't be used")) }
            let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let own = ownHost.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) == bare } ?? false
            // https everywhere; plain http only to the MCP server's own host (on this Mac or the LAN).
            guard scheme == "https" || (scheme == "http" && own) else { return .failure(ArisMCPWhy("the service's address isn't https")) }
            let tls = scheme == "https"
            guard let port = UInt16(exactly: url.port ?? (tls ? 443 : 80)), port > 0 else { return .failure(ArisMCPWhy("the service's address couldn't be used")) }
            let addresses: [String]
            switch ArisMCPOAuthCore.pinnedAddresses(bare, mayBePrivate: own) {
            case .failure(let why): return .failure(why)
            case .success(let found): addresses = found
            }
            guard let bytes = ArisMCPPinnedHTTP.requestBytes(request, host: bare, port: port, tls: tls) else {
                return .failure(ArisMCPWhy("the request couldn't be written"))
            }
            var outcome = ArisMCPPinnedOutcome.unreachable("couldn't reach the service")
            for address in addresses.prefix(Self.maxAddresses) {
                outcome = exchange(ArisMCPPinnedExchange(address: address, port: port, host: bare, tls: tls, request: bytes, maxBytes: maxBytes,
                                                         timeout: request.timeoutInterval))
                guard case .unreachable = outcome else { break }
            }
            switch outcome {
            case .unreachable(let why), .failed(let why):
                return .failure(ArisMCPWhy(why))
            case .reply(let reply):
                guard let next = Self.redirect(reply, from: request) else { return .success(reply) }
                request = next
            }
        }
        return .failure(ArisMCPWhy("the service sent too many redirects"))
    }

    /// A redirect to the same https host and port: the request again there (after a 303, and a 301 or 302 to a POST, as
    /// a GET without its body); nil for anything else, whose 3xx is then the answer.
    static func redirect(_ reply: ArisMCPWebReply, from request: URLRequest) -> URLRequest? {
        guard [301, 302, 303, 307, 308].contains(reply.status), let location = reply.headers["location"], let from = request.url,
              let to = URL(string: location, relativeTo: from)?.absoluteURL, to.scheme?.lowercased() == "https",
              from.host?.lowercased() == to.host?.lowercased(), from.port == to.port else { return nil }
        var next = request
        next.url = to
        if reply.status == 303 || ([301, 302].contains(reply.status) && request.httpMethod == "POST") {
            next.httpMethod = "GET"
            next.httpBody = nil
            next.setValue(nil, forHTTPHeaderField: "Content-Type")
        }
        return next
    }
}
