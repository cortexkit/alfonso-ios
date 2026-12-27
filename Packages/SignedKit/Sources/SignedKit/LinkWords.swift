import Foundation
import SignedCore

/// Whether the words of a link name another site than the one it leads to. A Fonso's answer is Markdown, so `github.com` in it can lead
/// anywhere, and text from a web page or a mail can bring a Fonso to write such a link. All Alfonso apps ask before they open one.
public struct LinkWords: Decodable, Equatable, Sendable {
    /// The site that the words name, as it may be shown.
    public let says: String
    /// The site that the address leads to, shown the same way.
    public let leads: String
    /// The whole address as it may be shown. The link itself still opens with the original one.
    public let address: String

    private struct Link: Encodable { let words: String, address: String }
    private struct Answer: Decodable { let misled: LinkWords? }

    /// Nil for a link that leads where its words say, whose words name no site, or that is no web page's. `words` is what a person sees
    /// of the link, without Markdown's marks. A link that can't be read says where it leads, so that it's asked about, too.
    public static func misled(_ words: String, address: URL) -> LinkWords? {
        let text = address.absoluteString
        guard let request = try? Bridge.encode(Link(words: words, address: text)) else { return unread(words, address) }
        let answer: Result<Answer, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_link_misled($0, $1, reply) }
        }.1
        switch answer {
        case .success(let answer): return answer.misled
        case .failure: return unread(words, address)
        }
    }

    private static func unread(_ words: String, _ address: URL) -> LinkWords {
        LinkWords(says: words, leads: address.host() ?? address.absoluteString, address: address.absoluteString)
    }
}
