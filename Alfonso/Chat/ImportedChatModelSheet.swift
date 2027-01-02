import UIKit

/// The list of models for a chat that was brought over from another program and can't start with its own one. A tap on a model, or
/// on one of its levels, starts the chat with it.
@MainActor final class ImportedChatModelSheet: UIViewController {
    let picker = HeadModelPickerView(frame: .zero)
    /// Below the list: that the chat starts, or why it didn't.
    let line = UILabel()
    private let chat: ImportedChat
    private let client: any ManagementClient
    private let computer: String?
    private let onStarted: () -> Void
    private var reading: Task<Void, Never>?
    private var standing: ImportedChat.Standing?
    private var isStarting = false

    init(_ chat: ImportedChat, client: any ManagementClient, computer: String?, onStarted: @escaping () -> Void) {
        self.chat = chat
        self.client = client
        self.computer = computer
        self.onStarted = onStarted
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.detents = [.medium(), .large()]
        sheetPresentationController?.prefersGrabberVisible = true
        sheetPresentationController?.preferredCornerRadius = 34
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        view.accessibilityIdentifier = "imported-chat-models"
        picker.placeholder = String(localized: .Home.setupModelsReading)
        picker.onBack = { [weak self] in self?.close() }
        picker.onPick = { [weak self] pick, _ in self?.start(with: pick) }
        line.font = .preferredFont(forTextStyle: .footnote)
        line.adjustsFontForContentSizeCategory = true
        line.numberOfLines = 0
        line.textAlignment = .center
        for part in [picker, line] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            picker.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            line.topAnchor.constraint(equalTo: picker.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            line.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
        ])
        read()
    }

    private func read() {
        reading?.cancel()
        reading = Task { [weak self, chat, client] in
            do {
                let standing = try await chat.standing(over: client)
                guard let self, !Task.isCancelled else { return }
                // It started meanwhile, or stopped for a reason that another model doesn't change: the card in the chat says which.
                guard let standing, standing.takesAnotherModel, let harness = HarnessMoveWords.Harness(rawValue: standing.harness) else { return leave() }
                self.standing = standing
                await showModels(of: harness, standing: standing)
            } catch {
                guard let self, !Task.isCancelled else { return }
                picker.placeholder = String(localized: .Home.setupModelsFailed)
                picker.refused = RefusedModelList(error, computer: computer)
            }
        }
    }

    private func showModels(of harness: HarnessMoveWords.Harness, standing: ImportedChat.Standing) async {
        let lists = HeadModelChoicesStore.shared(client: client), names = ModelNamesStore.shared(client: client)
        let key = HeadModelChoicesStore.Key(runnerModule: harness.runner, harness: harness.rawValue)
        func show(_ choices: [HeadModelChoice]) {
            // An import takes a model and its level, but no speed.
            let choices = choices.map {
                HeadModelChoice(provider: $0.provider, model: $0.model, pinOnly: $0.pinOnly, billing: $0.billing,
                                variants: $0.variants, defaultVariant: $0.defaultVariant)
            }
            picker.configure(choices: choices, current: standing.model, names: Dictionary(choices.compactMap { choice in
                names.answer(for: choice.modelID).map { (choice.modelID, $0) }
            }, uniquingKeysWith: { first, _ in first }))
        }
        if let known = lists.choices(for: key) { show(known) }
        do {
            repeat {
                let choices = try await lists.refresh(key)
                guard !Task.isCancelled else { return }
                picker.refused = nil
                picker.placeholder = lists.emptySentence(for: key, computer: computer)
                show(choices)
                await names.load(choices.map(\.modelID))
                guard !Task.isCancelled else { return }
                show(choices)
            } while await lists.waitsForStart(key, while: { [weak self] in self?.viewIfLoaded?.window != nil })
        } catch {
            guard !Task.isCancelled, picker.choices.isEmpty else { return }
            picker.placeholder = String(localized: .Home.setupModelsFailed)
            picker.refused = RefusedModelList(error, computer: computer)
        }
    }

    private func start(with pick: HeadModelPick) {
        guard !isStarting, let standing else { return }
        setStarting(true)
        say(String(localized: .Projects.chatStarting), failed: false)
        // The same model goes without its name, as it may work again with a key that is back.
        let isTheSame = standing.model.map { $0.provider == pick.provider && $0.model == pick.model && $0.variant == pick.variant } ?? false
        Task {
            switch await chat.start(with: isTheSame ? nil : pick, over: client) {
            case .started:
                leave()
            case .notSent:
                fail(HeadModelFailure.notSent)
            case let .refused(error):
                // Somebody may have started it elsewhere, and then there's nothing to choose any more.
                if let now = try? await chat.standing(over: client), !now.takesAnotherModel { return leave() }
                fail(HeadModelFailure.sentence(for: error, computer: computer))
            case .unknown:
                if let now = try? await chat.standing(over: client), !now.takesAnotherModel { return leave() }
                fail(String(localized: .Composer.modelUnknownDropped))
            }
        }
    }

    private func fail(_ sentence: String) {
        setStarting(false)
        say(sentence, failed: true)
    }

    private func setStarting(_ starting: Bool) {
        isStarting = starting
        // What left the phone is waited for, so the sheet stays until the computer has answered.
        isModalInPresentation = starting
        picker.isUserInteractionEnabled = !starting
        picker.alpha = starting ? 0.5 : 1
        if starting { view.endEditing(true) }
    }

    private func say(_ sentence: String, failed: Bool) {
        line.text = sentence
        line.textColor = failed ? AgentPagePalette.UIColors.brick : AgentPagePalette.UIColors.inkSoft
        UIAccessibility.post(notification: .announcement, argument: sentence)
    }

    private func leave() {
        onStarted()
        reading?.cancel()
        dismiss(animated: true)
    }

    private func close() {
        guard !isStarting else { return }
        reading?.cancel()
        dismiss(animated: true)
    }
}
