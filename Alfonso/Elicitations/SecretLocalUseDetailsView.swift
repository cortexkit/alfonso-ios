import UIKit

/// Program facts and the agent's claims use separate blocks so neither lends authority to the other.
@MainActor enum SecretLocalUseDetailsView {
    static func view(use: SecretLocalUse, computer: String?, includesAgentClaims: Bool) -> UIView {
        var facts: [UIView] = [ApprovalUI.text(String(localized: .Elicitations.localUseComputer(computer: computer)))]
        facts += use.factLines.enumerated().map { index, line in
            if index == 1 { SecretLocalCommandText(command: use.command) }
            else { ApprovalUI.selectable(line) }
        }
        var blocks: [UIView] = [ApprovalUI.column(facts)]
        if includesAgentClaims, !use.agentLines.isEmpty {
            blocks.append(ApprovalUI.column(use.agentLines.map { ApprovalUI.text($0, AskPageFonts.body, ApprovalUI.Palette.inkSoft) }))
        }
        return ApprovalUI.column(blocks, gap: 14)
    }
}

/// Character wrapping preserves the complete command without inserting copyable break characters.
final class SecretLocalCommandText: UITextView {
    init(command: String) {
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        textContainer.lineBreakMode = .byCharWrapping
        attributedText = Self.attributed(command: command)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: ceil(super.sizeThatFits(size).height))
    }

    static func attributed(command: String) -> NSAttributedString {
        let body = AskPageFonts.body
        let sentence = SentenceAround { .Elicitations.localUseCommand(command: $0) }
        let text = NSMutableAttributedString(string: sentence.before, attributes: [.font: body])
        text.append(NSAttributedString(string: command, attributes: [
            .font: UIFont.monospacedSystemFont(ofSize: body.pointSize, weight: .regular),
        ]))
        text.append(NSAttributedString(string: sentence.after, attributes: [.font: body]))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        text.addAttributes([.paragraphStyle: paragraph, .foregroundColor: ApprovalUI.Palette.ink],
                           range: NSRange(location: 0, length: text.length))
        return text
    }
}
