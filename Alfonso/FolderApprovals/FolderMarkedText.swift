import SignedKit
import UIKit

/// A path is laid out in the steps the rules give us. The special marks use the same type and colors as the approval page.
@MainActor
enum FolderMarkedText {
    static func plain(_ parts: [RuleTextPart]) -> String {
        parts.map { part in
            switch part {
            case let .words(text), let .code(text), let .lookalike(text): text
            case .other: ""
            }
        }.joined()
    }

    static func same(_ name: [RuleTextPart], _ path: [FolderRules.PathStep]) -> Bool {
        // A space mark and a literal that looks like it have different parts, even when their strings match.
        name == path.flatMap(\.parts)
    }

    static func name(_ parts: [RuleTextPart], font: UIFont, color: UIColor, width: CGFloat) -> MenuBox {
        let pieces = parts.flatMap { part -> [NSAttributedString] in
            guard case let .words(text) = part else { return [ink([part], font: font, color: color)] }
            // A long word in a name can break at a character; a code mark stays whole.
            var groups: [String] = []
            var word = ""
            for character in text {
                if character.isWhitespace {
                    if !word.isEmpty { groups.append(word); word = "" }
                    groups.append(String(character))
                } else { word.append(character) }
            }
            if !word.isEmpty { groups.append(word) }
            return groups.flatMap { group -> [NSAttributedString] in
                let run = ink([.words(text: group)], font: font, color: color)
                if run.size().width <= width { return [run] }
                return group.map { ink([.words(text: String($0))], font: font, color: color) }
            }
        }
        return lines(pieces, spoken: plain(parts), font: font, width: width)
    }

    static func path(_ steps: [FolderRules.PathStep], font: UIFont, color: UIColor, width: CGFloat) -> MenuBox {
        // A step stays together when it fits. A longer one goes on in the next line, because two folders can differ only at the
        // end of their names.
        let runs = steps.flatMap { step -> [NSAttributedString] in
            let run = ink(step.parts, font: font, color: color)
            guard run.size().width > width else { return [run] }
            return step.parts.flatMap { part in
                guard case let .words(text) = part else { return [ink([part], font: font, color: color)] }
                return text.map { ink([.words(text: String($0))], font: font, color: color) }
            }
        }
        return lines(runs, spoken: spoken(steps), font: font, width: width)
    }

    static func spoken(_ steps: [FolderRules.PathStep]) -> String {
        steps.flatMap(\.parts).map { part in
            if case let .code(text) = part, text == String(VisibleCodes.spaceMark) { return " \(VisibleCodes.spokenSpaceMark) " }
            return plain([part])
        }.joined().trimmingCharacters(in: .whitespaces)
    }

    private static func ink(_ parts: [RuleTextPart], font: UIFont, color: UIColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for part in parts {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            switch part {
            case .code:
                attributes[.font] = UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
                attributes[.foregroundColor] = AgentPagePalette.UIColors.brick
                attributes[.ligature] = 0
            case .lookalike:
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = AgentPagePalette.UIColors.amber
            case .words, .other: break
            }
            result.append(NSAttributedString(string: plain([part]), attributes: attributes))
        }
        return result
    }

    private static func lines(_ pieces: [NSAttributedString], spoken: String, font: UIFont, width: CGFloat) -> MenuBox {
        var lines: [NSAttributedString] = []
        var line = NSMutableAttributedString()
        for piece in pieces where piece.length > 0 {
            if line.length > 0 {
                let next = NSMutableAttributedString(attributedString: line)
                next.append(piece)
                if ceil(next.size().width) <= width {
                    line = next
                    continue
                }
                lines.append(line)
            }
            line = NSMutableAttributedString(attributedString: piece)
        }
        if line.length > 0 { lines.append(line) }
        let boxes = lines.map { line -> MenuBox in
            let size = line.size()
            let lineWidth = ceil(size.width)
            let height = ceil(max(size.height, font.lineHeight))
            return MenuBox(size: CGSize(width: min(lineWidth, width), height: height)) {
                let label = UILabel(frame: CGRect(x: 0, y: 0, width: lineWidth, height: height))
                label.attributedText = line
                label.lineBreakMode = .byClipping
                label.isAccessibilityElement = false
                guard lineWidth > width else { return label }
                // A mark for a code stays in one piece. One that's wider than the screen can be scrolled, rather than shrunk or cut.
                let scroll = UIScrollView()
                scroll.isDirectionalLockEnabled = true
                scroll.contentInsetAdjustmentBehavior = .never
                scroll.alwaysBounceVertical = false
                scroll.contentSize = label.frame.size
                scroll.addSubview(label)
                return scroll
            }
        }
        return MenuBox.column(boxes, gap: 0, width: width).combined(spoken)
    }
}
