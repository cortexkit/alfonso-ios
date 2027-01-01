import SignedKit
import UIKit

extension AddComputers.Card {
    /// The buttons of its page that do something from the bell. One that only closes the page has nothing to close here, unless the card
    /// itself goes then.
    var buttons: [AddPage.Page.Button] {
        [page.main, page.second].compactMap { $0 }.filter { button in
            switch button.press {
            // Also while it's being taken back: that can wait for the person's check, which comes up only over its page.
            case .remove, .notMe: true
            case .openComputers: button.works
            default: button.works && canBePutAway
            }
        }
    }

    @MainActor func box(width: CGFloat, press: @escaping (AddPage.Page.Button) -> Void) -> MenuBox {
        typealias Draw = DeviceApprovalDrawing
        let w = max(1, width - 36), says = PermissionSays(now: Date())
        func text(_ sentence: SharedSentence, _ font: UIFont = Draw.body, _ color: UIColor = PaperPalette.ink, header: Bool = false) -> MenuBox {
            let words = says(sentence)
            return Draw.text(words.text, font, color, width: w, header: header).speaking(words.language)
        }
        var rows = [text(page.title, Draw.lane, header: true)] + page.texts.map { text($0) }
        if let note = page.note { rows.append(text(note, Draw.body, PaperPalette.brick)) }
        // A long label goes below the other one, because this one says what it removes.
        let drawn = buttons.map { button in
            Draw.button(says(button.label).text, width: w, destructive: button.look == .red) { press(button) }.speaking(says(button.label).language)
        }
        let isLine = drawn.reduce(CGFloat(10 * max(0, drawn.count - 1))) { $0 + $1.size.width } <= w
        if !drawn.isEmpty { rows.append((isLine ? MenuBox.line(drawn, gap: 10) : .column(drawn, gap: 10)).inset(top: 2)) }
        return Draw.frame(rows, waiting: !canBePutAway || isNotice, symbol: "desktopcomputer", width: width)
    }
}

extension AddComputers {
    /// A button of a card. What needs the page opens it first, because it may ask for the person's check. `opens` says whether the page stands
    /// there now.
    func press(_ button: AddPage.Page.Button, on card: Card, openComputers: () -> Void, opens: (AddComputerDriver) -> Bool) async {
        switch button.press {
        case .done, .close, .cancel, .notNow, .dontAdd: putAway(card)
        case .openComputers:
            putAway(card)
            openComputers()
        default:
            guard let driver = await open(card.id) else { return }
            guard opens(driver) else {
                // The page of a notice was only made for this.
                if card.isNotice { driver.hear(.closed) }
                return
            }
            // If something else stands there by now, the press wasn't meant for that, and the page says how things are.
            let stands = [driver.page.main, driver.page.second].contains { $0?.number == button.number && $0?.press == button.press && $0?.works == true }
            if stands { driver.hear(.pressed(button: button.number)) }
        }
    }
}
