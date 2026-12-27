import UIKit

@MainActor
final class ExperimentsPage: DiagnosticsMenuPage {
    private let navigator: ScreenNavigator
    private let sendEffect: SendEffectSettings

    init(navigator: ScreenNavigator, sendEffect: SendEffectSettings = .shared) {
        self.navigator = navigator
        self.sendEffect = sendEffect
        super.init(title: String(localized: .Settings.experimentsTitle), onBack: navigator.close)
    }

    required init?(coder: NSCoder) { nil }

    private var sendSection: SendEffectDiagnosticsSection {
        SendEffectDiagnosticsSection(settings: sendEffect) { [weak self] in self?.refresh() }
    }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(sendSection.renderKey)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        let layout = Controls(width: width, category: category)
        let send = sendSection.boxes(.init(
            section: { title in
                MenuBox.section(title, width: layout.inner, category: category, scales: true, header: true)
                    .inset(x: SettingsRows.inset, bottom: 8, width: width)
            },
            card: { menu.card($0).inset(bottom: 12, width: width) },
            row: layout.row,
            label: { SettingsRows.text($0, font: SettingsRows.detailFont(category), color: PaperPalette.inkSoft,
                                       width: layout.inner) },
            toggle: layout.toggle,
            action: { title, symbol, enabled, perform in
                menu.action(title, symbol: symbol, enabled: enabled, onTap: perform)
            },
            duration: layout.duration))
        let measurement = menu.link(String(localized: .Settings.robotsMoving), symbol: "cube") { [weak self] in self?.openMeasurement() }
        return send + [menu.gap, menu.card([measurement])]
    }

    private func openMeasurement() {
        AgentPageRobotHost.afterReleasingPageStage { [weak self] in
            guard let self, viewIfLoaded?.window != nil, navigationController?.topViewController === self else { return }
            navigator.open(.settings(.experimentMeasurement))
        }
    }

    @MainActor
    private struct Controls {
        let width: CGFloat
        let category: UIContentSizeCategory
        var inner: CGFloat { max(1, width - 2 * SettingsRows.inset) }

        func row(_ box: MenuBox) -> MenuBox {
            box.inset(x: SettingsRows.inset, top: 12, bottom: 12, width: width)
        }

        func toggle(_ title: String, _ isOn: Bool, _ onChange: @escaping (Bool) -> Void) -> MenuBox {
            let titleBox = SettingsRows.text(title, font: SettingsRows.valueFont(category), color: PaperPalette.ink,
                                             width: inner - 64)
            let size = CGSize(width: inner, height: max(32, titleBox.size.height))
            return MenuBox(size: size) {
                DiagnosticsSwitch(title: title, titleBox: titleBox, isOn: isOn, size: size, onChange: onChange)
            }
        }

        func duration(_ title: String, _ seconds: TimeInterval, _ enabled: Bool,
                      _ onChange: @escaping (TimeInterval) -> Void) -> MenuBox {
            let stepper = UIStepper().intrinsicContentSize
            let textWidth = max(1, inner - stepper.width - 12)
            let valueFont = SettingsRows.detailFont(category)
            let titleBox = SettingsRows.text(title, font: SettingsRows.valueFont(category), color: PaperPalette.ink,
                                             width: textWidth)
            let valueBox = SettingsRows.text(String(localized: .Settings.secondsShort(number: "2.0")), font: valueFont, color: PaperPalette.inkSoft, width: textWidth)
            let textHeight = titleBox.size.height + 4 + valueBox.size.height
            let size = CGSize(width: inner, height: max(44, stepper.height, textHeight))
            let top = (size.height - textHeight) / 2
            let stepperFrame = CGRect(x: inner - stepper.width, y: (size.height - stepper.height) / 2,
                                      width: stepper.width, height: stepper.height)
            return MenuBox(size: size) {
                let label = titleBox.make()
                label.frame = CGRect(origin: CGPoint(x: 0, y: top), size: titleBox.size)
                let value = PaperText.label("", color: PaperPalette.inkSoft)
                value.font = valueFont
                value.frame = CGRect(x: 0, y: top + titleBox.size.height + 4,
                                     width: textWidth, height: valueBox.size.height)
                return DiagnosticsDurationControl(title: title, titleView: label, valueLabel: value, seconds: seconds,
                                                  enabled: enabled, stepperFrame: stepperFrame, onChange: onChange)
            }
        }
    }
}

@MainActor
final class DiagnosticsSwitch: UIControl {
    private let toggle = UISwitch()
    private let onChange: (Bool) -> Void

    init(title: String, titleBox: MenuBox, isOn: Bool, size: CGSize, onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        accessibilityLabel = title
        accessibilityTraits = [.toggleButton, .button]
        accessibilityValue = isOn ? "1" : "0"
        isAccessibilityElement = true
        let label = titleBox.make()
        label.isAccessibilityElement = false
        label.frame = CGRect(x: 0, y: (size.height - titleBox.size.height) / 2,
                             width: titleBox.size.width, height: titleBox.size.height)
        toggle.onTintColor = PaperPalette.ink
        toggle.isOn = isOn
        toggle.accessibilityElementsHidden = true
        let toggleSize = toggle.intrinsicContentSize
        toggle.frame = CGRect(x: size.width - toggleSize.width, y: (size.height - toggleSize.height) / 2,
                              width: toggleSize.width, height: toggleSize.height)
        toggle.addAction(UIAction { [weak self] _ in self?.changed() }, for: .valueChanged)
        addSubview(label)
        addSubview(toggle)
        addAction(UIAction { [weak self] _ in _ = self?.accessibilityActivate() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityActivate() -> Bool {
        toggle.setOn(!toggle.isOn, animated: true)
        changed()
        return true
    }

    private func changed() {
        accessibilityValue = toggle.isOn ? "1" : "0"
        onChange(toggle.isOn)
    }
}

@MainActor
final class DiagnosticsDurationControl: UIControl {
    private let stepper = UIStepper()
    private let valueLabel: UILabel
    private let onChange: (TimeInterval) -> Void

    init(title: String, titleView: UIView, valueLabel: UILabel, seconds: TimeInterval, enabled: Bool,
         stepperFrame: CGRect, onChange: @escaping (TimeInterval) -> Void) {
        self.valueLabel = valueLabel
        self.onChange = onChange
        super.init(frame: .zero)
        accessibilityLabel = title
        accessibilityTraits = enabled ? .adjustable : [.adjustable, .notEnabled]
        isAccessibilityElement = true
        isEnabled = enabled
        titleView.isAccessibilityElement = false
        valueLabel.isAccessibilityElement = false
        titleView.alpha = enabled ? 1 : 0.35
        valueLabel.alpha = titleView.alpha
        stepper.frame = stepperFrame
        stepper.minimumValue = SendEffectSettings.landingTimeRange.lowerBound
        stepper.maximumValue = SendEffectSettings.landingTimeRange.upperBound
        stepper.stepValue = SendEffectSettings.landingTimeStep
        stepper.value = seconds
        stepper.isEnabled = enabled
        stepper.accessibilityElementsHidden = true
        stepper.addAction(UIAction { [weak self] _ in
            guard let self, isEnabled else { return }
            update(to: stepper.value)
        }, for: .valueChanged)
        addSubview(titleView)
        addSubview(valueLabel)
        addSubview(stepper)
        show(seconds)
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityIncrement() { adjust(by: SendEffectSettings.landingTimeStep) }
    override func accessibilityDecrement() { adjust(by: -SendEffectSettings.landingTimeStep) }

    private func adjust(by delta: TimeInterval) {
        guard isEnabled else { return }
        update(to: stepper.value + delta)
    }

    private func update(to value: TimeInterval) {
        let seconds = SendEffectSettings.roundedLandingTime(value)
        stepper.value = seconds
        show(seconds)
        onChange(seconds)
    }

    private func show(_ seconds: TimeInterval) {
        let number = String(format: "%.1f", seconds)
        valueLabel.text = String(localized: .Settings.secondsShort(number: number))
        accessibilityValue = String(localized: .Settings.secondsSpoken(number: number))
    }
}
