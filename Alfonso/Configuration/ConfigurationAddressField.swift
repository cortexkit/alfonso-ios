import AlfonsoBase
import UIKit

/// The one email address that an ability is about. The page keeps this view while it redraws the rows around it, so that the keyboard stays.
@MainActor
final class ConfigurationAddressField: UIView, UITextFieldDelegate {
    private typealias V = ConfigurationViews

    let field = SecretTextField(prompt: String(localized: .Configuration.makeupAddressExample), secure: false, form: false, contentType: .emailAddress)
    private let box = UIView()
    private let problem = V.label("", style: .footnote, color: PaperPalette.brick)
    private var typed: ((String) -> Void)?

    init(title: String, hint: String?) {
        super.init(frame: .zero)
        field.keyboardType = .emailAddress
        field.returnKeyType = .done
        field.clearButtonMode = .whileEditing
        field.adjustsFontForContentSizeCategory = true
        field.font = PaperText.font(.subheadline, category: UITraitCollection.current.preferredContentSizeCategory)
        field.delegate = self
        field.accessibilityHint = title
        field.addTarget(self, action: #selector(edited), for: .editingChanged)

        box.backgroundColor = PaperPalette.sunken
        box.layer.cornerRadius = 12
        box.layer.borderWidth = 1
        let inside = V.inset(field, .init(top: 0, left: 12, bottom: 0, right: 8))
        inside.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inside)
        NSLayoutConstraint.activate([
            inside.topAnchor.constraint(equalTo: box.topAnchor), inside.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            inside.leadingAnchor.constraint(equalTo: box.leadingAnchor), inside.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])

        var rows = [V.label(title, weight: .semibold)]
        if let hint { rows.append(V.label(hint, style: .footnote, color: PaperPalette.inkSoft)) }
        let content = V.stack(rows + [box, problem], gap: 7)
        rows.last.map { content.setCustomSpacing(9, after: $0) }
        let wrap = V.inset(content, .init(top: 12, left: 14, bottom: 12, right: 14))
        wrap.translatesAutoresizingMaskIntoConstraints = false
        addSubview(wrap)
        NSLayoutConstraint.activate([
            wrap.topAnchor.constraint(equalTo: topAnchor), wrap.bottomAnchor.constraint(equalTo: bottomAnchor),
            wrap.leadingAnchor.constraint(equalTo: leadingAnchor), wrap.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.drawBorder() }
        drawBorder()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// `address` is what will be saved. The field keeps the spaces that the person is just typing around it.
    func configure(address: String, problem text: String?, enabled: Bool, typed: @escaping (String) -> Void) {
        self.typed = typed
        if (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) != address { field.text = address }
        field.isEnabled = enabled
        field.textColor = enabled ? PaperPalette.ink : PaperPalette.inkSoft
        if problem.text != text, let text { UIAccessibility.post(notification: .announcement, argument: text) }
        problem.text = text
        problem.isHidden = text == nil
        drawBorder()
    }

    private func drawBorder() {
        let color = problem.isHidden ? field.isEditing ? PaperPalette.ink : PaperPalette.hairline : PaperPalette.brick
        box.layer.borderColor = color.resolvedColor(with: traitCollection).cgColor
    }

    @objc private func edited() { typed?(field.text ?? "") }

    func textFieldDidBeginEditing(_ textField: UITextField) { drawBorder() }
    func textFieldDidEndEditing(_ textField: UITextField) { drawBorder() }

    /// The address is saved with the rest of the page, by its own button.
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return false
    }
}
