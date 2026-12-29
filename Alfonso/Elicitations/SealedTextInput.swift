import CryptoKit
import Foundation
import Observation
import UIKit

/// A single field read verbatim from an ordinary consent card.
struct SealedTextInput: Equatable, Sendable {
    static let suite = "X25519-HKDF-SHA256/HKDF-SHA256/ChaCha20-Poly1305"
    let id: String
    let label: String
    let maxBytes: Int
    let publicKey: Data

    init(wire: Any) throws {
        guard let object = wire as? [String: Any],
              Set(object.keys) == ["kind", "id", "label", "max_bytes", "hpke"],
              object["kind"] as? String == "sealed_text",
              let id = object["id"] as? String, !id.isEmpty,
              let label = object["label"] as? String, !label.isEmpty,
              let limit = object["max_bytes"] as? NSNumber,
              CFGetTypeID(limit) == CFNumberGetTypeID(), !CFNumberIsFloatType(limit),
              (1...4096).contains(limit.int64Value),
              let hpke = object["hpke"] as? [String: Any],
              Set(hpke.keys) == ["suite", "public_key"], hpke["suite"] as? String == Self.suite,
              let encoded = hpke["public_key"] as? String,
              let key = Base64URL.decode(encoded), key.count == 32,
              (try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)) != nil
        else { throw SealedTextError.invalidInput }
        self.id = id
        self.label = label
        maxBytes = limit.intValue
        publicKey = key
    }
}

enum SealedTextError: Error { case invalidInput }

/// NotificationCenter permits removing its observer token from any thread.
private final class SealedTextForegroundObserver: @unchecked Sendable {
    let token: NSObjectProtocol
    init(_ token: NSObjectProtocol) { self.token = token }
    deinit { NotificationCenter.default.removeObserver(token) }
}

/// Owned by the field's view, never by a draft, journal or restoration store.
@MainActor @Observable final class SealedTextEntry {
    @ObservationIgnored var text = ""
    @ObservationIgnored weak var field: UITextField?
    @ObservationIgnored private var foregroundObserver: SealedTextForegroundObserver?

    init() {
        foregroundObserver = SealedTextForegroundObserver(NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.wipe() } })
    }

    func wipe() {
        text = ""
        field?.text = ""
    }
}

/// UIKit makes every text-assistance setting explicit, including the absence
/// of a password-saving content type. There is no reveal control.
final class SealedTextSecureField: UITextField {
    private let coordinator: Coordinator
    var valueDidChange: (() -> Void)?

    override var text: String? {
        didSet { valueDidChange?() }
    }

    init(title: String, entry: SealedTextEntry) {
        coordinator = Coordinator(entry: entry)
        super.init(frame: .zero)
        let field = self
        field.isSecureTextEntry = true
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.autocapitalizationType = .none
        field.textContentType = nil
        field.returnKeyType = .done
        field.delegate = coordinator
        field.backgroundColor = .clear
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = AgentPagePalette.UIColors.ink
        field.tintColor = AgentPagePalette.UIColors.ink
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.accessibilityLabel = title
        field.addTarget(coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        entry.field = field
        field.text = entry.text
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        // Long values scroll inside the field instead of widening the card.
        CGSize(width: size.width, height: font?.lineHeight ?? 0)
    }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        let entry: SealedTextEntry
        init(entry: SealedTextEntry) { self.entry = entry }
        /// Done only puts the keyboard away. Sending stays a button of its own.
        func textFieldShouldReturn(_ textField: UITextField) -> Bool { textField.resignFirstResponder() }
        @objc func changed(_ field: UITextField) {
            entry.text = field.text ?? ""
            (field as? SealedTextSecureField)?.valueDidChange?()
        }
    }
}
