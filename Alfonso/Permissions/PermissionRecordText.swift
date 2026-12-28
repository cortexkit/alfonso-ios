import SignedKit
import UIKit

/// A display string and the language to speak it in, when the app knows it.
struct PermissionText: Equatable {
    let text: String
    var language: String? = nil

    init(_ text: String, language: String? = nil) {
        self.text = text
        self.language = language
    }

    static func spoken(_ parts: [Self], separator: String = ", ") -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, part) in parts.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: separator)) }
            let attributes: [NSAttributedString.Key: Any] = part.language.map { [.accessibilitySpeechLanguage: $0] } ?? [:]
            result.append(NSAttributedString(string: part.text, attributes: attributes))
        }
        return result
    }
}

struct PermissionRecordText {
    let words: PermissionWords

    func hasWords(at path: String) -> Bool { words.texts.index(forKey: path) != nil }

    func text(at path: String, filed: String?) -> PermissionText? {
        switch words.texts[path] {
        case let .some(.some(paragraphs)):
            let formatter = CauseText()
            let text = paragraphs.map { $0.map(formatter.string).joined(separator: "\n") }.joined(separator: "\n\n")
            return PermissionText(text, language: words.language)
        case .some(.none): return filed.map { PermissionText($0) }
        case .none: return filed.map { PermissionText($0, language: "en") }
        }
    }
}

extension MenuBox {
    /// Set the speech language on the existing view, after its size was measured.
    func speaking(_ language: String?) -> Self {
        guard let language else { return self }
        return Self(size: size) {
            let view = make()
            view.accessibilityLanguage = language
            return view
        }
    }

    func speaking(label: [PermissionText], value: [PermissionText] = [], separator: String = ", ") -> Self {
        guard label.contains(where: { $0.language != nil }) || value.contains(where: { $0.language != nil }) else { return self }
        return Self(size: size) {
            let view = make()
            view.accessibilityAttributedLabel = PermissionText.spoken(label, separator: separator)
            if !value.isEmpty { view.accessibilityAttributedValue = PermissionText.spoken(value) }
            return view
        }
    }
}
