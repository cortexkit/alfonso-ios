import UIKit

/// Why Home has no Fonso to show, with the words for it.
enum HomeEmptyState: Equatable {
    case filterMatchesNone
    /// No paired computer has answered since the app started.
    case connecting(computers: [String?])
    /// `silent` computers don't answer; `total` are paired. A Fonso may live
    /// on one of them, so this comes before `noFonsos`.
    case notAnswering(silent: [String?], total: Int)
    /// Nobody has pressed “Continue” yet on this computer, which the phone has just added.
    case awaitsContinue(computer: String?)
    /// These computers answer, but haven't confirmed that this phone runs the
    /// genuine Alfonso app, so they don't say which Fonsos they run.
    case unconfirmed(computers: [String?])
    /// These computers have ended the pairing with this phone, so their Fonsos
    /// can't show here until they are paired again.
    case unpaired(computers: [String?])
    /// Every paired computer answered, and none has a Fonso.
    case noFonsos(computers: [String?])

    /// Nil without a paired computer, which Home isn't shown for.
    init?(computers: [ComputerStatus]) {
        guard !computers.isEmpty else { return nil }
        let silent = computers.filter { if case .notAnswering = $0.state { !$0.awaitsContinue } else { false } }
        let new = computers.first(where: \.awaitsContinue)
        let unconfirmed = computers.filter { $0.state == .unconfirmed }
        let unpaired = computers.filter { $0.state == .unpaired }
        if computers.contains(where: { $0.state == .checking }) {
            self = .connecting(computers: computers.map(\.name))
        } else if !silent.isEmpty {
            self = .notAnswering(silent: silent.map(\.name), total: computers.count)
        } else if let new {
            self = .awaitsContinue(computer: new.name)
        } else if !unconfirmed.isEmpty {
            self = .unconfirmed(computers: unconfirmed.map(\.name))
        } else if !unpaired.isEmpty {
            self = .unpaired(computers: unpaired.map(\.name))
        } else {
            self = .noFonsos(computers: computers.map(\.name))
        }
    }

    enum Action: Equatable { case showAll, openComputers }

    var message: String {
        switch self {
        case .filterMatchesNone: String(localized: .Home.filterNoneHome)
        case let .connecting(computers):
            if computers.count == 1, let name = computers[0] { String(localized: .Home.homeConnectingTo(computer: name)) } else { String(localized: .Home.homeConnecting) }
        case let .notAnswering(silent, total):
            if silent.count == 1 {
                String(localized: .Home.homeSilent(computer: silent[0]))
            } else if silent.count == total {
                String(localized: .Home.homeSilentAll)
            } else {
                String(localized: .Home.homeSilentSome(count: silent.count))
            }
        case let .awaitsContinue(computer):
            String(localized: .Home.homePressContinue(computer: computer ?? String(localized: .Home.hireUnnamedComputer)))
        case let .unconfirmed(computers): UnconfirmedAppWords.title(computers) + "."
        case let .unpaired(computers): EndedPairingWords.title(computers) + "."
        case .noFonsos: String(localized: .Home.homeNoFonsos)
        }
    }

    var detail: String? {
        switch self {
        case .filterMatchesNone, .connecting, .awaitsContinue: nil
        case let .notAnswering(silent, _):
            String(localized: .Home.homeSilentDetail(count: silent.count))
        case let .unconfirmed(computers): UnconfirmedAppWords.fonsosComeLater(from: computers)
        case let .unpaired(computers): String(localized: .Home.homeUnpairedDetail(count: computers.count))
        case let .noFonsos(computers):
            if computers.count == 1 {
                computers[0].map { String(localized: .Home.homeCreateFirst(computer: $0)) } ?? String(localized: .Home.homeCreateFirstTheComputer)
            } else {
                String(localized: .Home.homeCreateFirstOneOfTheComputers)
            }
        }
    }

    var action: Action? {
        switch self {
        case .filterMatchesNone: .showAll
        case .notAnswering, .unconfirmed, .unpaired: .openComputers
        case .connecting, .noFonsos, .awaitsContinue: nil
        }
    }
}

@MainActor
final class HomeEmptyView: UIView {
    let messageLabel = UILabel()
    let detailLabel = UILabel()
    let actionButton = UIButton(configuration: .glass())

    var state: HomeEmptyState = .filterMatchesNone {
        didSet { if state != oldValue { showState() } }
    }

    init(onAction: @escaping (HomeEmptyState.Action) -> Void) {
        super.init(frame: .zero)

        for (label, style, color) in [(messageLabel, UIFont.TextStyle.body, AgentPagePalette.UIColors.inkSoft),
                                      (detailLabel, .subheadline, AgentPagePalette.UIColors.inkFaint)] {
            label.font = .preferredFont(forTextStyle: style)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = color
            label.textAlignment = .center
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.setContentCompressionResistancePriority(.required, for: .vertical)
        }

        actionButton.setContentCompressionResistancePriority(.required, for: .vertical)
        actionButton.addAction(UIAction { [weak self] _ in
            guard let action = self?.state.action else { return }
            onAction(action)
        }, for: .touchUpInside)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.updateButtonConfiguration()
        }

        let column = UIStackView(arrangedSubviews: [messageLabel, detailLabel, actionButton])
        column.axis = .vertical
        column.alignment = .center
        column.spacing = 16
        column.setCustomSpacing(6, after: messageLabel)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        let preferredWidth = column.widthAnchor.constraint(equalToConstant: 300)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: centerXAnchor),
            column.centerYAnchor.constraint(equalTo: centerYAnchor),
            column.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -64),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 300),
            preferredWidth,
            messageLabel.widthAnchor.constraint(equalTo: column.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: column.widthAnchor),
            actionButton.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
        ])
        showState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func showState() {
        messageLabel.text = state.message
        detailLabel.text = state.detail
        detailLabel.isHidden = state.detail == nil
        actionButton.isHidden = state.action == nil
        // VoiceOver reads what stands in this list, hidden or not.
        accessibilityElements = [messageLabel, detailLabel, actionButton].filter { !$0.isHidden }
        if let column = messageLabel.superview as? UIStackView {
            column.setCustomSpacing(detailLabel.isHidden ? 16 : 6, after: messageLabel)
        }
        updateButtonConfiguration()
    }

    private func updateButtonConfiguration() {
        var configuration = UIButton.Configuration.glass()
        configuration.title = state.action == .openComputers ? String(localized: .Home.openComputers) : String(localized: .Home.homeShowAll)
        configuration.titleAlignment = .center
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .init(top: 10, leading: 18, bottom: 10, trailing: 18)
        configuration.baseForegroundColor = AgentPagePalette.UIColors.ink
        let size = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).pointSize
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.systemFont(ofSize: size, weight: .semibold)
            return attributes
        }
        actionButton.configuration = configuration
    }
}
