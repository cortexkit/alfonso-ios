import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One plain HTTP answer as the icon fetcher sees it. A redirect arrives as
/// its own reply, never followed, so the fetcher checks every hop itself.
package struct SiteIconReply: Sendable, Equatable {
    package let status: Int
    package let location: String?
    package let body: Data

    package init(status: Int, location: String? = nil, body: Data = Data()) {
        self.status = status
        self.location = location
        self.body = body
    }
}

/// What the icon fetcher needs from the network: name resolution and single
/// GET requests. The tests stand in for both, so every rule in
/// `SiteIconFetcher` runs without touching a real server.
package protocol SiteIconNetwork: Sendable {
    /// Every address `host` resolves to, or nil when it doesn't resolve.
    func resolve(_ host: String) async -> [SiteIconPolicy.Address]?
    /// One GET of `url` that never follows a redirect and stops reading
    /// after `byteLimit + 1` bytes, so an oversized body shows as too long.
    /// Nil on any transport failure.
    func get(_ url: URL, byteLimit: Int) async -> SiteIconReply?
}

/// Finds one website's icon in Desktop's order: the home page's icon links,
/// then `/favicon.ico`, then the same two on the registrable domain. Every
/// request goes to https on the website's own registrable domain, and only
/// after its host has resolved to public addresses alone.
package struct SiteIconFetcher: Sendable {
    package let network: any SiteIconNetwork

    /// The icon as small PNG bytes, or nil when the website has none this
    /// app can use, or may not be asked at all.
    package func fetch(site raw: String) async -> Data? {
        guard let site = SiteIconPolicy.acceptableName(raw) else { return nil }
        if let icon = await fetchFrom(site) { return icon }
        guard let parent = SiteIconPolicy.parentDomain(site) else { return nil }
        return await fetchFrom(parent)
    }

    private func fetchFrom(_ host: String) async -> Data? {
        guard let home = URL(string: "https://\(host)/") else { return nil }
        if let (page, reply) = await follow(home, site: host, byteLimit: SiteIconPolicy.pageByteLimit) {
            for link in SiteIconLinks.candidates(in: reply.body, pageURL: page) {
                if let icon = await icon(at: link, site: host) { return icon }
            }
        }
        guard let favicon = URL(string: "https://\(host)/favicon.ico") else { return nil }
        return await icon(at: favicon, site: host)
    }

    private func icon(at url: URL, site: String) async -> Data? {
        guard let (_, reply) = await follow(url, site: site, byteLimit: SiteIconPolicy.iconByteLimit) else { return nil }
        return SiteIconImage.normalized(reply.body)
    }

    /// GETs `url`, following at most three redirects, each of which must stay
    /// on https and the same registrable domain. Nil for a refused hop, an
    /// error status or a body over `byteLimit`.
    private func follow(_ start: URL, site: String, byteLimit: Int) async -> (URL, SiteIconReply)? {
        var url = start
        var hops = 0
        while true {
            guard SiteIconPolicy.allows(url, for: site), let host = url.host(percentEncoded: false),
                  await resolvesPublicly(host)
            else { return nil }
            guard let reply = await network.get(url, byteLimit: byteLimit) else { return nil }
            if [301, 302, 303, 307, 308].contains(reply.status) {
                guard hops < SiteIconPolicy.redirectLimit, let location = reply.location,
                      let next = URL(string: location, relativeTo: url)?.absoluteURL
                else { return nil }
                hops += 1
                url = next
                continue
            }
            guard (200..<300).contains(reply.status), reply.body.count <= byteLimit else { return nil }
            return (url, reply)
        }
    }

    /// A host that resolves to even one private address is refused whole: a
    /// name pointing into the person's own network must never be asked.
    private func resolvesPublicly(_ host: String) async -> Bool {
        guard let addresses = await network.resolve(host), !addresses.isEmpty else { return false }
        return !addresses.contains(where: \.isPrivate)
    }

    package init(network: any SiteIconNetwork) {
        self.network = network
    }
}

// MARK: - Icon links in a page

package enum SiteIconLinks {
    /// Icon links attempted per page, so a page listing dozens of sizes
    /// costs a bounded number of requests before `/favicon.ico` is tried.
    package static let attemptLimit = 4

    /// The page's `icon`, `shortcut icon` and `apple-touch-icon` links in
    /// document order, resolved against the page URL. SVG links are left
    /// out: the app has no safe SVG rasterizer and never draws SVG in a web
    /// view.
    package static func candidates(in page: Data, pageURL: URL) -> [URL] {
        let html = String(decoding: page, as: UTF8.self)
        var found: [URL] = []
        for tag in tags(named: "link", in: html) {
            let attributes = self.attributes(in: tag)
            guard let rel = attributes["rel"]?.lowercased(), let href = attributes["href"] else { continue }
            let tokens = rel.split(whereSeparator: \.isWhitespace)
            guard tokens.contains("icon") || tokens.contains("apple-touch-icon") else { continue }
            if attributes["type"]?.lowercased().contains("svg") == true { continue }
            let decoded = href.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "&amp;", with: "&")
            guard let url = URL(string: decoded, relativeTo: pageURL)?.absoluteURL,
                  !url.path.lowercased().hasSuffix(".svg"), !found.contains(url)
            else { continue }
            found.append(url)
            if found.count == attemptLimit { break }
        }
        return found
    }

    /// The text of every `<name …>` start tag, without the angle brackets.
    private static func tags(named name: String, in html: String) -> [Substring] {
        var tags: [Substring] = []
        var rest = html[...]
        while let open = rest.range(of: "<\(name)", options: .caseInsensitive) {
            let after = rest[open.upperBound...]
            guard let first = after.first, first.isWhitespace || first == "/" || first == ">" else {
                rest = after
                continue
            }
            guard let close = after.firstIndex(of: ">") else { break }
            tags.append(after[..<close])
            rest = after[after.index(after: close)...]
        }
        return tags
    }

    /// Attribute names, lowercased, to their values, quoted or bare.
    private static func attributes(in tag: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var index = tag.startIndex
        func skipSpace() { while index < tag.endIndex, tag[index].isWhitespace || tag[index] == "/" { index = tag.index(after: index) } }
        while index < tag.endIndex {
            skipSpace()
            let nameStart = index
            while index < tag.endIndex, !tag[index].isWhitespace, tag[index] != "=", tag[index] != "/" { index = tag.index(after: index) }
            let name = tag[nameStart..<index].lowercased()
            while index < tag.endIndex, tag[index].isWhitespace { index = tag.index(after: index) }
            guard index < tag.endIndex, tag[index] == "=" else {
                if !name.isEmpty { result[name] = result[name] ?? "" }
                if nameStart == index, index < tag.endIndex { index = tag.index(after: index) }
                continue
            }
            index = tag.index(after: index)
            while index < tag.endIndex, tag[index].isWhitespace { index = tag.index(after: index) }
            guard index < tag.endIndex else { break }
            let value: Substring
            if tag[index] == "\"" || tag[index] == "'" {
                let quote = tag[index]
                let start = tag.index(after: index)
                let end = tag[start...].firstIndex(of: quote) ?? tag.endIndex
                value = tag[start..<end]
                index = end < tag.endIndex ? tag.index(after: end) : end
            } else {
                let start = index
                while index < tag.endIndex, !tag[index].isWhitespace { index = tag.index(after: index) }
                value = tag[start..<index]
            }
            // The first spelling of an attribute wins, as in a browser.
            if !name.isEmpty, result[name] == nil { result[name] = String(value) }
        }
        return result
    }
}

// MARK: - Decoding

package enum SiteIconImage {
    /// The longest edge, in pixels, the stored icon keeps: enough for a
    /// row's small mark at the phone's sharpest scale.
    package static let storedEdge = 96

    /// The image types an icon may be. SVG would be the fourth, but the app
    /// has no safe SVG rasterizer, so an SVG icon counts as no icon.
    private static let acceptedTypes: Set<String> = [
        UTType.png.identifier, UTType.jpeg.identifier, UTType.ico.identifier,
    ]

    /// The icon redrawn as a small PNG, or nil for anything that isn't a
    /// PNG, ICO or JPEG ImageIO can read. An ICO's largest frame is used.
    /// The redraw is a thumbnail, so a large JPEG never decodes at full size.
    package static func normalized(_ data: Data) -> Data? {
        guard data.count <= SiteIconPolicy.iconByteLimit,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, acceptedTypes.contains(type)
        else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        var best = 0
        var bestArea = -1
        for index in 0..<count {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int
            else { continue }
            if width * height > bestArea {
                best = index
                bestArea = width * height
            }
        }
        guard bestArea > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: storedEdge,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, best, options as CFDictionary) else { return nil }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? bytes as Data : nil
    }
}

// MARK: - The live network

/// The real network: an ephemeral session with no cookies, no cache and no
/// stored credentials, a ten-second limit, and every redirect handed back
/// to `SiteIconFetcher` instead of being followed.
package struct SiteIconURLSessionNetwork: SiteIconNetwork {
    private let session: URLSession

    package init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = SiteIconPolicy.timeout
        configuration.timeoutIntervalForResource = SiteIconPolicy.timeout
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: SiteIconSessionDelegate(), delegateQueue: nil)
    }

    package func resolve(_ host: String) async -> [SiteIconPolicy.Address]? {
        await SiteIconPolicy.resolve(host)
    }

    package func get(_ url: URL, byteLimit: Int) async -> SiteIconReply? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: SiteIconPolicy.timeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                bytes.task.cancel()
                return nil
            }
            if (300..<400).contains(http.statusCode) {
                bytes.task.cancel()
                return SiteIconReply(status: http.statusCode, location: http.value(forHTTPHeaderField: "Location"))
            }
            // A declared length over the cap ends the request before any
            // body is read; an undeclared one is cut off one byte past it.
            if http.expectedContentLength > Int64(byteLimit) {
                bytes.task.cancel()
                return SiteIconReply(status: http.statusCode, body: Data(count: byteLimit + 1))
            }
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count > byteLimit {
                    bytes.task.cancel()
                    break
                }
            }
            return SiteIconReply(status: http.statusCode, body: body)
        } catch {
            return nil
        }
    }
}

private final class SiteIconSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Returning no request hands the 3xx back to SiteIconFetcher, which
        // checks the target against the https and same-domain rules before
        // it asks for it.
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        // The server's certificate is checked as usual; any request for a
        // password or client certificate is refused, since an icon never
        // needs one.
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
