import AvatarKit
import UIKit
import AvatarStage
import SubcChatAskSupport

@MainActor
final class HiringForm: HiringSheet, UITextViewDelegate, GuardedPageDismissal {
    let place: HiringPlace
    private let computerName: String
    private let destinationLine: String
    private let connection: HiringConnection
    private let proposal: HiringProposalPrefill?
    private let refreshFleet: @MainActor () -> Void
    private let focusesPurpose: Bool
    private var hasAppeared = false
    private var didRequestChoices = false
    private var sending = false
    private var modelRead: Task<Void, Never>?
    /// Why there's no model to pick, if the computer says so.
    private var noModels: String?
    /// The chosen runner's program, if it isn't ready on this computer: its line, and following an installation.
    private var missingProgram: ProgramLine?
    private var programWatch: ProgramWatch?
    private var programChanges: Task<Void, Never>?
    private lazy var modelNames = ModelNamesStore.shared(client: connection.client)
    private var previewRead: Task<Void, Never>?
    private var configurationPreview: ConfigurationWire.Snapshot?
    private var lastRequest: HiringWire.Request?
    /// The words it opened with, and whether the person has chosen anything since.
    private var openedWith: (purpose: String, name: String) = ("", "")
    private var hasChosen = false
    private lazy var unsaved = UnsavedForm(self) { [weak self] in
        guard let self else { return false }
        return hasChosen || purposeEditor.text != openedWith.purpose || nameEditor.text != openedWith.name
    }

    let purposeEditor = UITextView()
    let nameEditor = UITextView()
    private lazy var voice = VoiceInputButton(field: purposeEditor, transport: connection.client.voiceTransport)
    private let purposeSlot = UIView()
    private let nameSlot = UIView()
    private let voiceSlot = UIView()
    private var personas: [HiringWire.Personas.Choice] = []
    private var persona: JSONValue
    private var harness: String
    private var models: [HeadModelChoice] = []
    private var model: HiringWire.Model?
    private var reportsTo: String?
    private var draftAvatar: ResolvedAgentAvatar
    private var avatarImage: UIImage?

    init(place: HiringPlace, computerName: String, connection: HiringConnection, knownNames: [String], reportsTo: String? = nil,
         proposal: HiringProposalPrefill? = nil, avatarSeed: String = UUID().uuidString,
         focusesPurpose: Bool = true, refreshFleet: @escaping @MainActor () -> Void) {
        self.place = place
        self.computerName = computerName
        let destinationLine = String(localized: .Hiring.connOnComputer(computer: computerName))
        self.destinationLine = destinationLine
        self.connection = connection
        self.proposal = proposal
        self.focusesPurpose = focusesPurpose
        self.refreshFleet = refreshFleet
        self.reportsTo = proposal?.decision.placement?.reportsTo ?? reportsTo
        persona = proposal?.decision.rawPersona ?? .string(HiringWire.StandardPersona.olderID)
        harness = proposal?.decision.harness ?? HarnessMoveWords.Harness.modelRunner.rawValue
        model = proposal?.decision.model.map { .init(provider: $0.provider, model: $0.model) }
        draftAvatar = Self.wildAvatar(seed: avatarSeed)
        super.init(title: place.isWorkspace ? String(localized: .Hiring.hireWorkspaceHeadTitle) : String(localized: .Hiring.hireAFonsoTitle), subtitle: "\(place.subtitle)\n\(destinationLine)")
        purposeEditor.text = proposal?.decision.purpose ?? ""
        nameEditor.text = proposal?.decision.name ?? Self.suggestedName(for: place, knownNames: knownNames)
        openedWith = (purposeEditor.text, nameEditor.text)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        for (field, label) in [(purposeEditor, String(localized: .Hiring.hireInCharge)), (nameEditor, String(localized: .Hiring.hireName))] {
            field.accessibilityLabel = label
            field.delegate = self
            field.textColor = PaperPalette.ink
            field.tintColor = PaperPalette.info
            field.backgroundColor = .clear
            field.textContainer.lineFragmentPadding = 0
            field.textContainerInset = .zero
            field.isScrollEnabled = false
            field.autocorrectionType = .no
            bodyView.addSubview(field)
        }
        nameEditor.returnKeyType = .done
        bodyView.addSubview(voice)
        voice.onVisibilityChange = { [weak self] in self?.redraw() }
        voice.setCanSend(true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        unsaved.update(busy: sending)
        if !hasAppeared {
            hasAppeared = true
            if focusesPurpose && !place.isWorkspace { purposeEditor.becomeFirstResponder() }
        }
        programWatch?.start(in: view.window?.windowScene)
        guard !didRequestChoices else { return }
        didRequestChoices = true
        refreshModels()
        prepareAvatar()
        Task { [weak self, connection] in
            let personas = await connection.personas()
            guard let self else { return }
            self.personas = personas
            if proposal == nil, case .string(HiringWire.StandardPersona.olderID) = persona,
               let choice = personas.first(where: { $0.selectable && $0.isDefault == true }) ?? personas.first(where: \.selectable) {
                persona = .string(choice.id)
            }
            readConfigurationPreview()
            redraw()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        programWatch?.stop()
    }

    private var trimmedName: String { nameEditor.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedPurpose: String { purposeEditor.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var harnessTitle: String { HarnessMoveWords.Harness(rawValue: harness)?.title ?? "—" }
    private var selectedPersona: HiringWire.Personas.Choice? {
        guard case .string(let id) = persona else { return nil }
        return personas.first { $0.id == id }
    }
    private var personaTitle: String {
        if let selectedPersona { return selectedPersona.title }
        if case .string(let id) = persona, HiringWire.StandardPersona.matches(id) { return "Fonso" }
        if persona == proposal?.decision.rawPersona, let proposed = proposal?.decision.persona {
            if let title = proposed.compose?.title { return title }
            if let package = proposed.package { return package.package }
        }
        return "—"
    }

    private var personaNote: String? { selectedPersona?.sourceLine }

    private func readConfigurationPreview() {
        previewRead?.cancel()
        configurationPreview = nil
        guard case let .string(id) = persona else { return }
        let client = ConfigurationClient(management: connection.client)
        previewRead = Task { [weak self] in
            guard await client.management.isOperationAvailable(FedOperation.agentConfiguration.rawValue),
                  let snapshot = try? await client.configuration(.persona(id)), !Task.isCancelled else { return }
            self?.configurationPreview = snapshot
            self?.redraw()
        }
    }

    private func showConfigurationPreview() {
        guard let configurationPreview else { return }
        let title = selectedPersona?.title ?? (HiringWire.StandardPersona.matches(configurationPreview.persona.id) ? "SWE head" : personaTitle)
        ConfigurationPage.open(.init(preview: configurationPreview, personaTitle: title,
                                    name: trimmedName.isEmpty ? nil : trimmedName), from: self)
    }

    private var supervisor: HiringPerson? {
        switch place.kind {
        case .workspace(_, let heads): heads.first { $0.id == reportsTo }
        case .project(_, let head): head
        }
    }

    private var canHire: Bool {
        Self.valid(name: trimmedName, purpose: trimmedPurpose, workspace: place.isWorkspace)
            && model != nil && avatarImage != nil && !sending && place.enabled
    }

    static func valid(name: String, purpose: String, workspace: Bool) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let purpose = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...24).contains(name.count) && (workspace || !purpose.isEmpty) && purpose.unicodeScalars.count <= 500
    }

    static func suggestedName(for place: HiringPlace, knownNames: [String]) -> String {
        guard case .project(_, let head) = place.kind else { return "" }
        let used = Set(knownNames.map { $0.lowercased() })
        for number in 2...(used.count + 2) {
            let suffix = "-\(number)"
            let candidate = String(head.name.prefix(max(0, 24 - suffix.count))) + suffix
            if !used.contains(candidate.lowercased()) { return candidate }
        }
        return ""
    }

    /// A new creature, drawn and saved at the version the library gives new
    /// avatars.
    static func wildAvatar(seed: String) -> ResolvedAgentAvatar {
        let kind = AvatarStageCast.Kind.wildV4
        let specimen = AvatarStageCast.Seed(id: seed, kind: kind).creature()
        let genome = Data(specimen.genome).map { String(format: "%02x", $0) }.joined()
        let version = avatarTypes().first { $0.wire == kind.type }?.currentVersion ?? kind.version
        return ResolvedAgentAvatar(agentId: seed, fingerprint: seed, genome: genome,
                                  type: kind.type, version: Int(version))
    }

    private func prepareAvatar() {
        let request = AvatarRenderer.Request(avatar: draftAvatar, size: CGSize(width: 96, height: 96), scale: 3)
        let fingerprint = draftAvatar.fingerprint
        Task { [weak self] in
            await AvatarRenderer.shared.prepare([request])
            guard let self, draftAvatar.fingerprint == fingerprint else { return }
            avatarImage = AvatarRenderer.shared.cachedImage(request)
            redraw()
        }
    }

    override func redraw() {
        super.redraw()
        unsaved.update(busy: sending)
    }

    func attemptedGuardedDismissal() { unsaved.close() }

    private func anotherAvatar() {
        hasChosen = true
        draftAvatar = Self.wildAvatar(seed: UUID().uuidString)
        avatarImage = nil
        redraw()
        prepareAvatar()
    }

    private func refreshModels() {
        modelRead?.cancel()
        guard let runner = HarnessMoveWords.Harness(rawValue: harness) else { return }
        let store = HeadModelChoicesStore.shared(client: connection.client)
        let key = HeadModelChoicesStore.Key(runnerModule: runner.runner, harness: runner.rawValue)
        let names = ModelNamesStore.shared(client: connection.client)
        modelNames = names
        models = store.choices(for: key) ?? []
        noModels = nil
        missingProgram = nil
        followProgram(of: key, in: store)
        redraw()
        modelRead = Task { [weak self] in
            repeat {
                let refreshed = try? await store.refresh(key)
                guard let self, !Task.isCancelled, harness == runner.rawValue else { return }
                if let refreshed { models = refreshed }
                noModels = store.emptySentence(for: key, computer: computerName)
                missingProgram = store.missingProgram(for: key, on: computerName)
                if model == nil, let first = models.first(where: { !$0.pinOnly }) {
                    model = .init(provider: first.provider, model: first.model)
                }
                redraw()
                await names.load(models.map(\.modelID) + (model.map { [ModelNames.id(model: $0.model, provider: $0.provider)] } ?? []))
                guard !Task.isCancelled else { return }
                redraw()
            } while await store.waitsForStart(key, while: { self != nil })
        }
    }

    /// While the runner's program is missing, its line follows the computer. Once it's ready, its models are read.
    private func followProgram(of key: HeadModelChoicesStore.Key, in store: HeadModelChoicesStore) {
        programWatch?.stop()
        programWatch = nil
        programChanges?.cancel()
        guard let program = key.harness.flatMap(HarnessProgram.init(chatHarness:)) else { return }
        let programs = ComputerPrograms.shared(by: connection.client)
        let watch = ProgramWatch(programs, program)
        programWatch = watch
        if viewIfLoaded?.window != nil { watch.start(in: view.window?.windowScene) }
        programChanges = Task { [weak self] in
            let lines = Observations { @MainActor in
                (row: programs.rows[program], isSending: programs.isSending(program))
            }
            for await _ in lines {
                guard let self, !Task.isCancelled else { return }
                let line = store.missingProgram(for: key, on: computerName)
                guard line != missingProgram, models.isEmpty else { continue }
                guard missingProgram == nil || line != nil else { return refreshModels() }
                missingProgram = line
                noModels = store.emptySentence(for: key, computer: computerName)
                redraw()
            }
        }
    }

    private func installProgram() {
        guard let program = missingProgram?.program else { return }
        ProgramInstallSheet.present(program, of: .shared(by: connection.client), on: computerName, from: self)
    }

    private func modelTitle(_ model: HiringWire.Model?) -> String {
        guard let model else { return "—" }
        let id = ModelNames.id(model: model.model, provider: model.provider)
        let answer = modelNames.answer(for: id)
        return HeadModelPresentation.modelName(provider: model.provider, model: model.model, answer: answer)
    }

    private var modelAnswers: [String: ModelNameAnswer] {
        Dictionary(models.compactMap { choice in
            modelNames.answer(for: choice.modelID).map { (choice.modelID, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    private var selectedModelCaption: String? {
        guard let model,
              let choice = models.first(where: { $0.provider == model.provider && $0.model == model.model }) else { return nil }
        return HeadModelPresentation.caption(for: choice, among: models, answers: modelAnswers)
    }

    override func positionEditors() {
        let fields: [(UIView, UIView)] = [(purposeEditor, purposeSlot), (nameEditor, nameSlot), (voice, voiceSlot)]
        for (editor, slot) in fields where slot.isDescendant(of: bodyView) {
            editor.frame = slot.convert(slot.bounds, to: bodyView)
        }
    }

    func textViewDidChange(_ textView: UITextView) { redraw() }
    func textViewDidBeginEditing(_ textView: UITextView) { reveal(textView) }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if textView === nameEditor, text == "\n" { textView.resignFirstResponder(); return false }
        guard let range = Range(range, in: textView.text) else { return false }
        let next = textView.text.replacingCharacters(in: range, with: text).trimmingCharacters(in: .whitespacesAndNewlines)
        if textView === purposeEditor {
            return next.unicodeScalars.count <= 500 || next.unicodeScalars.count < textView.text.unicodeScalars.count
        }
        return !next.contains(where: \.isNewline)
    }

    private func openChoice(title: String, choices: [HiringChoiceSheet.Choice], people: Bool = false) {
        view.endEditing(true)
        let noted = choices.map { choice in
            HiringChoiceSheet.Choice(title: choice.title, summary: choice.summary, note: choice.note, image: choice.image,
                                     isPerson: choice.isPerson, isYou: choice.isYou, selected: choice.selected,
                                     selectable: choice.selectable) { [weak self] in
                if !choice.selected { self?.hasChosen = true }
                choice.choose()
            }
        }
        present(HiringChoiceSheet(title: title, choices: noted, personRows: people), animated: true)
    }

    private func pickPersona() {
        openChoice(title: String(localized: .Hiring.hirePersona), choices: personas.map { choice in
            .init(title: choice.title, summary: choice.description, note: choice.sourceLine,
                  selected: persona == .string(choice.id), selectable: choice.selectable) { [weak self] in
                self?.persona = .string(choice.id)
                self?.readConfigurationPreview()
                self?.redraw()
            }
        })
    }

    private func pickSupervisor() {
        guard case .workspace(_, let heads) = place.kind else { return }
        let you = HiringChoiceSheet.Choice(title: String(localized: .Hiring.hireReportsToYou), isYou: true, selected: reportsTo == nil) { [weak self] in
            self?.reportsTo = nil
            self?.redraw()
        }
        openChoice(title: String(localized: .Hiring.hireReportsToLabel), choices: [you] + heads.map { head in
            .init(title: head.name, image: head.image, isPerson: true, selected: reportsTo == head.id) { [weak self] in
                self?.reportsTo = head.id
                self?.redraw()
            }
        }, people: true)
    }

    private func pickRunner() {
        let runners: [HarnessMoveWords.Harness] = [.modelRunner, .openCode, .claudeCode]
        openChoice(title: String(localized: .Hiring.hireRunner), choices: runners.map { runner in
            .init(title: runner.title, selected: harness == runner.rawValue) { [weak self] in
                guard let self, harness != runner.rawValue else { return }
                harness = runner.rawValue
                model = nil
                refreshModels()
            }
        })
    }

    private func pickModel() {
        let answers = modelAnswers
        openChoice(title: String(localized: .Hiring.hireModel), choices: models.map { offer in
            let choice = HiringWire.Model(provider: offer.provider, model: offer.model)
            let caption = HeadModelPresentation.caption(for: offer, among: models, answers: answers)
            return .init(title: modelTitle(choice), note: caption, selected: choice == model) { [weak self] in
                self?.model = choice
                self?.redraw()
            }
        })
    }

    override func boxes(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox) {
        func editor(_ input: UITextView, slot: UIView, width: CGFloat, strong: Bool = false) -> MenuBox {
            let font = PaperText.font(.subheadline, category: layout.category, weight: strong ? .semibold : .regular)
            if input.font != font { input.font = font }
            let fit = input.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            return layout.box(slot, width: width, height: max(ceil(font.lineHeight), ceil(fit.height)))
        }
        let voiceBox = voice.isHidden ? nil : layout.box(voiceSlot, width: VoiceInputButton.size, height: VoiceInputButton.size)
        let canPickPersona = personas.contains(where: \.selectable)
        let personaRow = layout.row(personaTitle, detail: personaNote, trailing: canPickPersona ? layout.chevron() : nil)
        let previewRows: [MenuBox] = configurationPreview.map { snapshot in
            let summary = ConfigurationWords.counts(snapshot)
            return [layout.row(String(localized: .Hiring.hireMadeOf), detail: summary, trailing: layout.chevron())
                .action(String(localized: .Hiring.hireMadeOf), value: summary) { [weak self] in self?.showConfigurationPreview() }]
        } ?? []
        var sections = [
            layout.section(String(localized: .Hiring.hireInCharge), [layout.row(trailing: voiceBox) { editor(purposeEditor, slot: purposeSlot, width: $0) }]),
            layout.section(String(localized: .Hiring.hireName), [editor(nameEditor, slot: nameSlot, width: layout.inside, strong: true)]),
            layout.section(String(localized: .Hiring.hirePersona), [canPickPersona ? personaRow.action(personaTitle, value: personaNote) { [weak self] in
                self?.pickPersona()
            } : personaRow] + previewRows),
        ]
        if place.isWorkspace {
            let title = supervisor?.name ?? (reportsTo == nil ? String(localized: .Hiring.hireReportsToYou) : "—")
            let row = layout.row(title, leading: supervisor.map { layout.creature($0.image, side: 28) }, trailing: layout.chevron())
            sections.append(layout.section(String(localized: .Hiring.hireReportsToLabel), [row.action(String(localized: .Hiring.hireReportsToLabel), value: title) { [weak self] in self?.pickSupervisor() }]))
        }
        func picker(_ title: String, _ value: String, caption: String? = nil, opens: Bool = true, button: String? = nil,
                    action: @escaping () -> Void) -> MenuBox {
            let words = button.map { layout.words($0, width: layout.inside / 2, weight: .semibold, color: PaperPalette.info) }
            let row = layout.row(trailing: words ?? (opens ? layout.chevron("chevron.up.chevron.down") : nil)) { width in
                .column([layout.note(title, width: width), layout.words(value, width: width, weight: .semibold)]
                        + (caption.map { [layout.note($0, width: width)] } ?? []), gap: 3)
            }
            let spoken = caption.map { value + HeadModelPresentation.separator + $0 } ?? value
            return opens || button != nil ? row.action(button.map { "\(title), \($0)" } ?? title, value: spoken, perform: action) : row
        }
        let another = layout.words(String(localized: .Hiring.hireAvatarAnother), width: layout.inside / 2, weight: .semibold, color: PaperPalette.info)
            .action(String(localized: .Hiring.hireAvatarAnother)) { [weak self] in self?.anotherAvatar() }
        let folders = proposal?.decision.startFolder.map { [$0] } ?? place.folders
        let folderGroup = MenuBox.column([layout.note(destinationLine, width: layout.inside)]
            + (folders.isEmpty ? ["—"] : folders).map { layout.words($0, width: layout.inside) }, gap: 6)
        let runnerNote = HarnessMoveWords.Harness(rawValue: harness).map { String(localized: .Hiring.hireModelsListed(runner: $0.title)) }
        sections += [
            layout.section(String(localized: .Hiring.hireRunsOn), [picker(String(localized: .Hiring.hireRunner), harnessTitle) { [weak self] in self?.pickRunner() },
                picker(String(localized: .Hiring.hireModel), modelTitle(model), caption: selectedModelCaption ?? noModels, opens: !models.isEmpty,
                       button: missingProgram?.button) { [weak self] in
                    guard let self else { return }
                    if missingProgram == nil { pickModel() } else { installProgram() }
                }], footnote: runnerNote),
            layout.section(String(localized: .Hiring.hireAvatar), [layout.row(String(localized: .Hiring.hireAvatarWild), leading: layout.creature(avatarImage, side: 42), trailing: another)]),
            layout.section(String(localized: .Hiring.hireFoldersLabel), [folderGroup], footnote: place.folderNote),
        ]
        return (.column(sections, gap: 22, width: layout.width), layout.actions(
            .init(title: String(localized: .Hiring.cancel)) { [weak self] in self?.unsaved.close() },
            .init(title: trimmedName.isEmpty ? String(localized: .Hiring.hireButtonAlone) : String(localized: .Hiring.hireButton(name: trimmedName)), kind: .primary, enabled: canHire) { [weak self] in self?.hire() }))
    }

    private func hire() {
        guard canHire, let model, let version = draftAvatar.version else { return }
        var placement = proposal?.decision.placement.map(HiringWire.Placement.init) ?? place.placement(reportsTo: reportsTo)
        if place.isWorkspace { placement.reportsTo = reportsTo }
        var request = HiringWire.Request(requestKey: UUID().uuidString.lowercased(), name: trimmedName,
            tag: proposal?.decision.tag ?? trimmedName, placement: placement, persona: persona, harness: harness,
            model: model, purpose: trimmedPurpose.isEmpty ? nil : trimmedPurpose,
            avatar: .init(type: draftAvatar.type, version: version, genome: draftAvatar.genome),
            configuration: proposal?.decision.rawConfiguration, proposal: proposal?.askID, startFolder: proposal?.decision.startFolder)
        if let lastRequest, request.hasSameChoices(as: lastRequest) { request = lastRequest }
        lastRequest = request
        let progress = HiringProgress(request: request, send: { [connection] in await connection.hire($0) }, refreshFleet: refreshFleet)
        let words = HiringWords.Context(name: request.name, harness: harnessTitle, model: modelTitle(model),
                                        head: supervisor?.name, computerName: computerName)
        sending = true
        view.endEditing(true)
        redraw()
        let sheet = HiringProgressSheet(progress: progress, words: words, close: { [weak self] in
            self?.presentingViewController?.dismiss(animated: true)
        }, back: { [weak self, weak progress] in
            if progress?.needsNewKey == true { self?.lastRequest = nil }
            self?.sending = false
            if case .refused(code: "model_not_offered", _, _)? = progress?.state { self?.refreshModels() } else { self?.redraw() }
        })
        sheet.isModalInPresentation = true
        present(sheet, animated: true)
        progress.attempt()
    }
}
