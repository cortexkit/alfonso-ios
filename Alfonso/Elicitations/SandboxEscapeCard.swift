import Foundation

enum SandboxEscapeCard {
    static let kind = "sandbox_escape"
    static let feature = "sandbox-escape-approval"
    static let alwaysProgramsFeature = "sandbox-escape-always"
    /// The computer may say in clearer words what that answer allows. Older apps compared the old words.
    static let alwaysLabelFeature = "sandbox-escape-always-label"
    /// One displayed line of command or path. The approval check and renderer
    /// use the same token types so an unsafe scalar cannot be drawn as plain text.
    struct CodeText {
        enum Style { case plain, underline, marker, space, tab, visibleWhitespace, padding }

        struct Token {
            var text: String
            var style: Style
        }

        let tokens: [Token]
        var string: String { tokens.map(\.text).joined() }

        init(tokens: [Token]) { self.tokens = tokens }

    }
}
