import UIKit

/// Draws a marked row for each spender, project or sign-in named on an approval.
enum SpendingCardScope {
    struct Line {
        enum Mark { case creature(UIImage?), folder, provider(String) }
        let title: String
        let mark: Mark
    }

    @MainActor
    static func view(_ lines: [Line]) -> UIView? {
        guard !lines.isEmpty else { return nil }
        let views = lines.map { line in
            let mark: UIView
            switch line.mark {
            case .creature(let image):
                mark = MenuFurnitureLayout.face(image, size: 26).make()
            case .folder:
                let folder = MenuBox.icon("folder", size: 16, color: ApprovalUI.Palette.inkSoft).make()
                let slot = UIView()
                folder.frame = CGRect(x: 5, y: 5, width: 16, height: 16)
                slot.addSubview(folder)
                mark = slot
            case .provider(let id):
                let logo = ProviderLogoView(side: 16)
                logo.tintColor = ApprovalUI.Palette.inkSoft
                logo.show(provider: id)
                let slot = UIView()
                logo.frame = CGRect(x: 5, y: 5, width: 16, height: 16)
                slot.addSubview(logo)
                mark = slot
            }
            mark.accessibilityElementsHidden = true
            let label = ApprovalUI.text(line.title, AskPageFonts.meta, ApprovalUI.Palette.inkSoft)
            return AskPageLine(leading: AskPageFixedView(mark, width: 26, height: 26), body: label)
        }
        return ApprovalUI.padded(ApprovalUI.column(views, gap: 6), horizontally: 2)
    }
}
