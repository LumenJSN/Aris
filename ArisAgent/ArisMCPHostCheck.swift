//
//  ArisMCPHostCheck.swift
//  aris-agent
//
//  Whether an MCP sign-in endpoint's host is on this Mac or a private network, by number (security review of the MCP
//  sign-in): an IP literal is parsed with inet_pton and judged by its range; an IPv4 address counts only as a canonical
//  dotted quad, and any other way to write one that the system still takes (2130706433, 0x7f.1, 0177.0.0.1, 127.1) is
//  refused outright; a name is resolved with getaddrinfo and refused when any address it gives is private, or when it
//  gives none. Every request of the sign-in is made this way once more as it connects (`pinnedAddresses`, fix134 part
//  2): the name is resolved once, every address checked, and the connection goes to one of those exact addresses
//  (ArisMCPLiveFetch, ArisMCPPinnedHTTP), so a name that rebinds between the check and the connection can't reach
//  this Mac or the LAN.
//

import Darwin
import Foundation

extension ArisMCPOAuthCore {
    /// How a host name is resolved to its addresses (getaddrinfo); nil when it can't be. The tests put their own in.
    nonisolated(unsafe) static var resolve: (String) -> [String]? = resolveLive

    /// The addresses a request to `raw` may connect to, from one lookup: every one public, unless the host is the MCP
    /// server's own (`mayBePrivate`: it may be on this Mac or the LAN). An IP address written as one is its own only
    /// address. The connection is then made to one of exactly these (ArisMCPLiveFetch).
    static func pinnedAddresses(_ raw: String, mayBePrivate: Bool) -> Result<[String], ArisMCPWhy> {
        let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        let refused = ArisMCPWhy("the service's address is on this Mac or a private network")
        guard !host.isEmpty else { return .failure(refused) }
        if let literal = isPrivateAddress(host) { return literal && !mayBePrivate ? .failure(refused) : .success([host]) }
        if !mayBePrivate, isLocalName(host) { return .failure(refused) }
        guard let addresses = resolve(host), !addresses.isEmpty else { return .failure(ArisMCPWhy("the service's name didn't resolve")) }
        if !mayBePrivate, addresses.contains(where: { isPrivateAddress($0) ?? true }) { return .failure(refused) }
        return .success(addresses)
    }

    /// A name that is never on the public internet: `localhost`, `.local`, `.internal`, `.lan`, `.home.arpa`, or a name
    /// with no dot (lowercased, brackets and dots at its ends taken off).
    static func isLocalName(_ host: String) -> Bool {
        host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".internal") || host.hasSuffix(".lan")
            || host.hasSuffix(".home.arpa") || !host.contains(".")
    }

    static func resolveLive(_ host: String) -> [String]? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return nil }
        defer { freeaddrinfo(first) }
        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if let address = entry.pointee.ai_addr,
               getnameinfo(address, entry.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(cString: name))
            }
            cursor = entry.pointee.ai_next
        }
        return addresses
    }

    /// Whether an IP address, written as one, is on this Mac or a private network, by its number; nil when `text` is no
    /// IP address at all. An IPv4 address counts only as a canonical dotted quad: any other way to write one that the
    /// system would still take is refused (true).
    static func isPrivateAddress(_ text: String) -> Bool? {
        let bare = String(text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        if bare.contains(":") {
            var address = in6_addr()
            guard inet_pton(AF_INET6, bare, &address) == 1 else { return nil }
            return isPrivateV6(withUnsafeBytes(of: &address) { Array($0) })
        }
        var address = in_addr()
        if inet_pton(AF_INET, bare, &address) == 1 {
            let bytes = withUnsafeBytes(of: &address) { Array($0) }
            // What inet_ntop would write back: no leading zeros, four parts.
            guard bytes.map(String.init).joined(separator: ".") == bare else { return true }
            return isPrivateV4(bytes)
        }
        // One number, hex, octal or fewer parts: still an IPv4 address to the system, so refused.
        var loose = in_addr()
        return inet_aton(bare, &loose) != 0 ? true : nil
    }

    /// 0/8, 10/8, 127/8, 169.254/16, 172.16/12, 192.168/16, CGNAT 100.64/10, 192.0.0/24, 198.18/15, and 224 up.
    static func isPrivateV4(_ bytes: [UInt8]) -> Bool {
        let a = bytes[0], b = bytes[1]
        return a == 0 || a == 10 || a == 127 || (a == 169 && b == 254) || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
            || (a == 100 && (64...127).contains(b)) || (a == 192 && b == 0 && bytes[2] == 0) || (a == 198 && (18...19).contains(b)) || a >= 224
    }

    /// ::, ::1, fc00::/7, fe80::/10, fec0::/10, multicast, and an IPv4 address carried inside one (v4-mapped ::ffff:,
    /// v4-compatible ::a.b.c.d, NAT64 64:ff9b::, 6to4 2002::) judged as that IPv4 address.
    static func isPrivateV6(_ bytes: [UInt8]) -> Bool {
        func zeros(_ range: Range<Int>) -> Bool { bytes[range].allSatisfy { $0 == 0 } }
        if zeros(0..<15) && (bytes[15] == 0 || bytes[15] == 1) { return true }
        if bytes[0] & 0xfe == 0xfc || bytes[0] == 0xff { return true }
        if bytes[0] == 0xfe && bytes[1] & 0x80 == 0x80 { return true }
        if zeros(0..<10) && bytes[10] == 0xff && bytes[11] == 0xff { return isPrivateV4(Array(bytes[12..<16])) }
        if zeros(0..<12) { return isPrivateV4(Array(bytes[12..<16])) }
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b && zeros(4..<12) { return isPrivateV4(Array(bytes[12..<16])) }
        if bytes[0] == 0x20 && bytes[1] == 0x02 { return isPrivateV4(Array(bytes[2..<6])) }
        return false
    }
}
