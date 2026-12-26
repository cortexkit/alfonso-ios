import Foundation

/// What the page's web view is asking to navigate to, read from WebKit's
/// navigation action by the web view's delegate
/// (`PageNavigationRequest(action:)`), so the decisions below stay plain
/// values that tests can drive.
struct PageNavigationRequest: Sendable {
    let url: URL?
    let isMainFrame: Bool
    /// Whether the reader activated a link, as opposed to a script, a form,
    /// a reload or a redirect.
    let isLinkActivation: Bool
    /// Whether it can only move within the page when it names the page's own
    /// address: a tapped link or a script, not a reload or a form.
    let canJumpWithinPage: Bool
    /// Whether WebKit would download the target instead of showing it.
    let shouldPerformDownload: Bool
}

enum PageNavigationDecision: Equatable, Sendable {
    case allow
    /// Refused without telling the reader.
    case refuse
    /// Refused here, but the reader tapped a web link: offer to open it from
    /// the address sheet, which shows `target` exactly.
    case offerAddressSheet(PageAddressTarget)
}

/// The navigation rules for one open page.
///
/// The page is loaded once, from its own entry URL, and never goes anywhere
/// else: every later navigation in any frame is refused, including ones to its
/// own host, `about:blank`, `data:`, `javascript:`, `blob:`, `file:` and app
/// schemes. Only a jump to a part of the page itself (`#part`) is allowed: it
/// loads nothing, and a table of contents needs it. A link the reader taps to an http or https address is offered to
/// the reader through the address sheet instead; anything else is refused
/// silently. No new window, download or media capture is ever allowed.
struct PageNavigationPolicy: Sendable {
    let entryURL: URL
    private(set) var hasLoadedEntry = false

    init(entryURL: URL) {
        self.entryURL = entryURL
    }

    /// Decides a navigation in any frame of the page.
    mutating func decide(_ request: PageNavigationRequest) -> PageNavigationDecision {
        if !hasLoadedEntry, request.isMainFrame, !request.shouldPerformDownload,
           let url = request.url, isEntry(url) {
            hasLoadedEntry = true
            return .allow
        }
        if hasLoadedEntry, request.isMainFrame, request.canJumpWithinPage, !request.shouldPerformDownload,
           let url = request.url, isPartOfEntry(url) {
            return .allow
        }
        return Self.offerOrRefuse(request)
    }

    /// Decides a request for a new window. A window is never opened; a tapped
    /// web link that asked for one is offered through the address sheet like
    /// any other tapped link.
    func decideNewWindow(_ request: PageNavigationRequest) -> PageNavigationDecision {
        Self.offerOrRefuse(request)
    }

    /// Decides a response to an allowed navigation. Only the entry itself, in
    /// the main frame, shown rather than downloaded, is allowed.
    func decideResponse(url: URL?, isMainFrame: Bool, canShowMIMEType: Bool) -> PageNavigationDecision {
        guard isMainFrame, canShowMIMEType, let url, isEntry(url) else {
            return .refuse
        }
        return .allow
    }

    /// Whether `url` is exactly the entry URL, compared byte for byte rather
    /// than by Swift's canonical string equivalence.
    private func isEntry(_ url: URL) -> Bool {
        Array(url.absoluteString.utf8) == Array(entryURL.absoluteString.utf8)
    }

    /// Whether `url` is the entry URL with a fragment and nothing else added.
    private func isPartOfEntry(_ url: URL) -> Bool {
        Array(url.absoluteString.utf8).starts(with: Array((entryURL.absoluteString + "#").utf8))
    }

    /// The page may never use the camera or microphone.
    static let mediaCaptureDecision = PageNavigationDecision.refuse

    private static func offerOrRefuse(_ request: PageNavigationRequest) -> PageNavigationDecision {
        guard request.isLinkActivation, !request.shouldPerformDownload,
              let url = request.url, let target = PageAddressTarget(url: url)
        else { return .refuse }
        return .offerAddressSheet(target)
    }
}

/// A web address the reader tapped in a page, as the address sheet shows it.
///
/// Only http and https addresses with a host and no userinfo qualify. The URL
/// is kept exactly as the page wrote it, with nothing stripped; the host is
/// shown in its ASCII (punycode) form so a look-alike Unicode host can't pass
/// for a familiar one.
struct PageAddressTarget: Equatable, Sendable {
    let url: URL
    let displayHost: String

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              components.percentEncodedUser == nil, components.percentEncodedPassword == nil,
              let host = url.host(percentEncoded: false), !host.isEmpty,
              let ascii = PageIDNA.toASCII(host)
        else { return nil }
        self.url = url
        displayHost = ascii
    }
}

/// Shows a host in ASCII: each label is lowercased, and a label with anything
/// outside ASCII becomes `xn--` and its RFC 3492 punycode. This is the
/// encoding step of IDNA (the standard for writing non-ASCII domain names in
/// ASCII), without its full mapping and validation tables;
/// enough that a look-alike host is shown as visibly foreign.
enum PageIDNA {
    /// The host's ASCII form, or nil when it holds characters no host may.
    static func toASCII(_ host: String) -> String? {
        for scalar in host.unicodeScalars {
            if scalar.properties.generalCategory == .control || scalar.properties.isWhitespace { return nil }
            if "/\\@?#%".unicodeScalars.contains(scalar) { return nil }
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map { label -> String? in
            let lower = label.lowercased()
            if lower.unicodeScalars.allSatisfy(\.isASCII) { return lower }
            return punycode(lower).map { "xn--" + $0 }
        }
        guard labels.allSatisfy({ $0 != nil }) else { return nil }
        return labels.compactMap(\.self).joined(separator: ".")
    }

    /// RFC 3492's encoding of one label.
    static func punycode(_ input: String) -> String? {
        let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700
        let scalars = input.unicodeScalars.map { Int($0.value) }
        var output = ""
        output.unicodeScalars.append(contentsOf: input.unicodeScalars.filter(\.isASCII))
        let basicCount = output.unicodeScalars.count
        var handled = basicCount
        if basicCount > 0 { output.append("-") }

        func digit(_ value: Int) -> Character {
            Character(Unicode.Scalar(UInt8(value < 26 ? 97 + value : 22 + value)))
        }
        func adapt(_ delta: Int, _ points: Int, _ first: Bool) -> Int {
            var delta = first ? delta / damp : delta / 2
            delta += delta / points
            var k = 0
            while delta > ((base - tMin) * tMax) / 2 {
                delta /= base - tMin
                k += base
            }
            return k + (base - tMin + 1) * delta / (delta + skew)
        }

        var n = 128, delta = 0, bias = 72
        while handled < scalars.count {
            guard let next = scalars.filter({ $0 >= n }).min() else { return nil }
            let (step, overflow) = (next - n).multipliedReportingOverflow(by: handled + 1)
            guard !overflow else { return nil }
            delta += step
            n = next
            for scalar in scalars {
                if scalar < n { delta += 1 }
                guard scalar == n else { continue }
                var q = delta
                var k = base
                while true {
                    let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                    if q < t { break }
                    output.append(digit(t + (q - t) % (base - t)))
                    q = (q - t) / (base - t)
                    k += base
                }
                output.append(digit(q))
                bias = adapt(delta, handled + 1, handled == basicCount)
                delta = 0
                handled += 1
            }
            delta += 1
            n += 1
        }
        return output
    }
}
