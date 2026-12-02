//
//  ArisMCPIcons.swift
//  aris-agent
//
//  A remote MCP server's icon for its settings row, from its own site: the page's <link rel="icon"> (the first 512 KB
//  of the home page read), then /apple-touch-icon.png, then /favicon.ico. Only https, at most 200 KB, and only bytes
//  that are a PNG, JPEG, GIF, WebP or ICO (never SVG: it can carry script). Kept on disk (a few dozen files at most,
//  the oldest dropped), with a "none found" mark too, so a site is asked once a week at most and never while nobody
//  looks at the row. Nothing runs in the background.
//

import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

final class ArisMCPIcons {
    static let maxIcon = 200 * 1_024
    static let maxPage = 512 * 1_024
    static let maxFiles = 32
    /// How long "this site has no icon" is believed before it is asked again.
    static let retryAfter: TimeInterval = 7 * 86_400

    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.lumenjsn.aris.agent/mcp-icons", isDirectory: true)
    }

    private let folder: URL
    private let web: ArisMCPWebFetching
    private let lock = NSLock()
    /// Sites being fetched right now: a second ask waits for nothing and gets nothing (asked again later).
    private var fetching: Set<String> = []
    var now: () -> Date = Date.init

    init(folder: URL = ArisMCPIcons.defaultFolder, web: ArisMCPWebFetching) {
        self.folder = folder
        self.web = web
    }

    /// The site's icon bytes, from the disk when known, else fetched once. Nil when it has none (or isn't https).
    func icon(for server: String) -> Data? {
        guard ArisMCPOAuthCore.isSecureEndpoint(server), let origin = ArisMCPOAuthCore.origin(server) else { return nil }
        let key = Self.key(origin)
        let file = folder.appendingPathComponent(key + ".icon"), none = folder.appendingPathComponent(key + ".none")
        if let data = try? Data(contentsOf: file), Self.isImage(data) { return data }
        if let marked = (try? FileManager.default.attributesOfItem(atPath: none.path))?[.modificationDate] as? Date,
           now().timeIntervalSince(marked) < Self.retryAfter { return nil }
        guard lock.withLock({ fetching.insert(origin).inserted }) else { return nil }
        defer { lock.withLock { _ = fetching.remove(origin) } }
        let found = fetch(origin: origin)
        keep(found, file: found == nil ? none : file)
        return found
    }

    static func key(_ origin: String) -> String {
        SHA256.hash(data: Data(origin.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func fetch(origin: String) -> Data? {
        var candidates: [String] = []
        // Only the site's own host: a page can't send Aris to fetch from somewhere else (review M1). It may be on this Mac
        // or the LAN, like the server itself; nothing else may (ArisMCPLiveFetch).
        let host = URLComponents(string: origin)?.host?.lowercased()
        if let page = get(origin + "/", maxBytes: Self.maxPage, accept: "text/html", ownHost: host),
           let html = String(data: page, encoding: .utf8) ?? String(data: page, encoding: .isoLatin1) {
            candidates += Self.linkedIcons(html, base: origin + "/").filter { URLComponents(string: $0)?.host?.lowercased() == host }
        }
        candidates += [origin + "/apple-touch-icon.png", origin + "/favicon.ico"]
        var seen: Set<String> = []
        for candidate in candidates.prefix(6) where seen.insert(candidate).inserted && ArisMCPOAuthCore.isSecureEndpoint(candidate) {
            if let data = get(candidate, maxBytes: Self.maxIcon, accept: "image/*", ownHost: host), Self.isImage(data), let clean = Self.redrawn(data) { return clean }
        }
        return nil
    }

    private func get(_ address: String, maxBytes: Int, accept: String, ownHost: String?) -> Data? {
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(accept, forHTTPHeaderField: "Accept")
        guard let reply = try? web.fetch(request, maxBytes: maxBytes, ownHost: ownHost).get(), reply.status == 200, !reply.body.isEmpty else { return nil }
        return reply.body
    }

    /// The icons a page names (`<link rel="… icon …" href="…">`), resolved against `base`, https only.
    static func linkedIcons(_ html: String, base: String) -> [String] {
        guard let tag = try? NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: [.caseInsensitive]),
              let rel = try? NSRegularExpression(pattern: #"\brel\s*=\s*["']?([^"'>]*)"#, options: [.caseInsensitive]),
              let href = try? NSRegularExpression(pattern: #"\bhref\s*=\s*["']?([^"'\s>]+)"#, options: [.caseInsensitive]),
              let root = URL(string: base) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        return tag.matches(in: html, range: range).prefix(200).compactMap { match -> String? in
            guard let found = Range(match.range, in: html) else { return nil }
            let element = String(html[found])
            let whole = NSRange(element.startIndex..., in: element)
            guard let relMatch = rel.firstMatch(in: element, range: whole), let relRange = Range(relMatch.range(at: 1), in: element),
                  element[relRange].lowercased().split(separator: " ").contains(where: { $0 == "icon" || $0 == "apple-touch-icon" }),
                  let hrefMatch = href.firstMatch(in: element, range: whole), let hrefRange = Range(hrefMatch.range(at: 1), in: element),
                  let resolved = URL(string: String(element[hrefRange]).replacingOccurrences(of: "&amp;", with: "&"), relativeTo: root)?.absoluteURL.absoluteString,
                  ArisMCPOAuthCore.isSecureEndpoint(resolved) else { return nil }
            return resolved
        }
    }

    /// The site's bytes drawn again here as a small PNG (at most 128 px): the app only ever decodes Aris's own picture,
    /// never what the site sent (review L6).
    static func redrawn(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                          kCGImageSourceThumbnailMaxPixelSize: 128,
                                                                          kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target), out.length > 0, out.length <= maxIcon else { return nil }
        return out as Data
    }

    /// PNG, JPEG, GIF, WebP or ICO, by their first bytes.
    static func isImage(_ data: Data) -> Bool {
        guard data.count >= 12, data.count <= maxIcon else { return false }
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return true }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return true }
        if bytes.starts(with: Array("GIF8".utf8)) { return true }
        if bytes.starts(with: Array("RIFF".utf8)) && Array(bytes[8..<12]) == Array("WEBP".utf8) { return true }
        if bytes.starts(with: [0x00, 0x00, 0x01, 0x00]) { return true }
        return false
    }

    /// Writes the icon (or the "none" mark), then drops the oldest files past the bound.
    private func keep(_ data: Data?, file: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? (data ?? Data()).write(to: file, options: [.atomic])
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys),
              items.count > Self.maxFiles else { return }
        let dated = items.map { ($0, (try? $0.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast) }
        for (item, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(items.count - Self.maxFiles) { try? FileManager.default.removeItem(at: item) }
    }
}
