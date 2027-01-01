import AvatarKit
import UIKit
import SignedKit
import SubcChatAskSupport

/// A place on the computer that carries out the hire.
@MainActor
struct HiringSeat {
    let place: HiringPlace
    let computerName: String
    let connection: HiringConnection
}

/// The places that a form offers, and who is still being asked.
@MainActor
struct HiringOffer {
    let choices: HiringChoices
    var notes: [String] = []
    /// The computer that answers for the form until a place is picked. Nil until the first one has answered.
    let first: (name: String, connection: HiringConnection)?
    let seat: (HiringPlaceList.Offer) -> HiringSeat
}

@MainActor
final class HiringForm: HiringSheet, UITextViewDelegate, GuardedPageDismissal {
    private(set) var seat: HiringSeat?
    /// Nil when the place is settled, as in a proposal.
    private var offer: HiringOffer?
    /// Goes on as long as the form is there.
    var reading: HiringPlacesReading?
    private var spot: HiringChoices.Spot?
    private var workspaceID: String?
    /// The computer that the person picked, for a place that several have.
    private var pickedComputer: Int?
    private let knownNames: [String]
    /// The name that the form put there, which another place may replace.
    private var suggestion: String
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
    private var modelNames: ModelNamesStore?
    private var previewRead: Task<Void, Never>?
    private var personaRead: Task<Void, Never>?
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
    private let nameHint = UILabel()
    private var voice: VoiceInputButton?
    /// The list that is open over the form. It follows what the form learns.
    private weak var picker: HiringPickerSheet?
    private let purposeSlot = UIView()
    private let nameSlot = UIView()
    private let voiceSlot = UIView()
    private var personas: [HiringWire.Personas.Choice] = []
    private var persona: JSONValue
    private var harness: String
    private var models: [HeadModelChoice] = []
    private var model: HiringWire.Model?
    private var reportsTo: String?
    private(set) var draftAvatar: ResolvedAgentAvatar
    private(set) var avatarImage: UIImage?

    /// A form for one place.
    convenience init(place: HiringPlace, computerName: String, connection: HiringConnection, knownNames: [String], reportsTo: String? = nil,
         proposal: HiringProposalPrefill? = nil, avatarSeed: String = UUID().uuidString,
         focusesPurpose: Bool = true, refreshFleet: @escaping @MainActor () -> Void) {
        self.init(seat: .init(place: place, computerName: computerName, connection: connection), offer: nil, knownNames: knownNames,
                  reportsTo: reportsTo, proposal: proposal, avatarSeed: avatarSeed, focusesPurpose: focusesPurpose, refreshFleet: refreshFleet)
    }

    /// A form in which the person picks the place.
    convenience init(offer: HiringOffer, knownNames: [String], avatarSeed: String = UUID().uuidString,
                     refreshFleet: @escaping @MainActor () -> Void) {
        self.init(seat: nil, offer: offer, knownNames: knownNames, reportsTo: nil, proposal: nil, avatarSeed: avatarSeed,
                  focusesPurpose: false, refreshFleet: refreshFleet)
    }

    private init(seat: HiringSeat?, offer: HiringOffer?, knownNames: [String], reportsTo: String?, proposal: HiringProposalPrefill?,
                 avatarSeed: String, focusesPurpose: Bool, refreshFleet: @escaping @MainActor () -> Void) {
        self.seat = seat
        self.offer = offer
        self.knownNames = knownNames
        self.proposal = proposal
        self.focusesPurpose = focusesPurpose
        self.refreshFleet = refreshFleet
        self.reportsTo = proposal?.decision.placement?.reportsTo ?? reportsTo
        persona = proposal?.decision.rawPersona ?? .string(HiringWire.StandardPersona.olderID)
        harness = proposal?.decision.harness ?? HarnessMoveWords.Harness.modelRunner.rawValue
        model = proposal?.decision.model.map { .init(provider: $0.provider, model: $0.model) }
        draftAvatar = HiringLookSheet.creature(seed: avatarSeed, type: wildAvatarType)
        suggestion = seat.map { Self.suggestedName(for: $0.place, knownNames: knownNames) } ?? ""
        super.init(title: Self.title(isWorkspaceHead: seat?.place.isWorkspace == true), closes: true)
        PaperSheetStyle.apply(to: self)
        purposeEditor.text = proposal?.decision.purpose ?? ""
        nameEditor.text = proposal?.decision.name ?? suggestion
        openedWith = (purposeEditor.text, nameEditor.text)
        connectionID = connection.map { ObjectIdentifier($0.client as AnyObject) }
    }

    private static func title(isWorkspaceHead: Bool) -> String {
        isWorkspaceHead ? String(localized: .Hiring.hireWorkspaceHeadTitle) : String(localized: .Hiring.hireNewFonso)
    }

    var place: HiringPlace? { seat?.place }
    private var connection: HiringConnection? { seat?.connection ?? offer?.first?.connection }
    private var computerName: String { seat?.computerName ?? offer?.first?.name ?? HiringWords.unnamedComputer }
    private var connectionID: ObjectIdentifier?

    // MARK: Picking the place

    /// Another computer has answered, or said more. What the person picked stays.
    func show(_ offer: HiringOffer) {
        self.offer = offer
        settle()
    }

    func pick(_ spot: HiringChoices.Spot) {
        guard spot != self.spot else { return }
        hasChosen = true
        self.spot = spot
        pickedComputer = nil
        reportsTo = nil
        switch spot {
        case .project(let id): workspaceID = offer?.choices.project(id)?.workspaceID
        case .head(let id): workspaceID = id
        }
        settle()
        suggestName()
        redraw(heading: Self.title(isWorkspaceHead: place?.isWorkspace == true))
    }

    /// A name that the person wrote stays.
    private func suggestName() {
        let next = place.map { Self.suggestedName(for: $0, knownNames: knownNames) } ?? ""
        if nameEditor.text == suggestion { nameEditor.text = next }
        suggestion = next
    }

    func pick(workspace id: String?) {
        hasChosen = true
        workspaceID = id
        // A project belongs to one workspace, so the picked one goes with the old workspace.
        if case .project(let project)? = spot, offer?.choices.project(project)?.workspaceID == id { return redraw() }
        spot = nil
        settle()
        suggestName()
        redraw(heading: Self.title(isWorkspaceHead: false))
    }

    private func settle() {
        guard let offer else { return }
        let seats = offer.choices.seats(for: spot)
        let picked = seats.first { $0.computer == pickedComputer } ?? seats.first(where: \.place.enabled) ?? seats.first
        seat = picked.map(offer.seat)
        let id = connection.map { ObjectIdentifier($0.client as AnyObject) }
        if id != connectionID {
            connectionID = id
            connectionChanged()
        }
        redraw()
    }

    /// Kinds, programs and models are the computer's own. What the person picked stays if this one has it, too.
    private func connectionChanged() {
        guard isViewLoaded else { return }
        personas = []
        makeVoice()
        guard didRequestChoices || viewIfLoaded?.window != nil else { return }
        requestChoices()
    }

    private func makeVoice() {
        guard voice?.isHolding != true else { return }
        voice?.removeFromSuperview()
        voice = nil
        guard let connection else { return }
        let button = VoiceInputButton(field: purposeEditor, transport: connection.client.voiceTransport)
        button.onVisibilityChange = { [weak self] in self?.redraw() }
        bodyView.addSubview(button)
        button.setCanSend(true)
        voice = button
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
        nameHint.text = String(localized: .Hiring.hireName)
        nameHint.textColor = PaperPalette.inkFaint
        nameHint.isAccessibilityElement = false
        bodyView.addSubview(nameHint)
        makeVoice()
        prepareAvatar()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        unsaved.update(busy: sending)
        if !hasAppeared {
            hasAppeared = true
            if focusesPurpose && place?.isWorkspace == false { purposeEditor.becomeFirstResponder() }
        }
        programWatch?.start(in: view.window?.windowScene)
        guard !didRequestChoices else { return }
        requestChoices()
    }

    private func requestChoices() {
        guard let connection else { return }
        didRequestChoices = true
        refreshModels()
        personaRead?.cancel()
        personaRead = Task { [weak self] in
            let personas = await connection.personas()
            guard let self, !Task.isCancelled else { return }
            self.personas = personas
            if proposal == nil, !personas.contains(where: { $0.selectable && persona == .string($0.id) }) || persona == .string(HiringWire.StandardPersona.olderID),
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

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Another sheet can cover the form without closing it.
        guard isBeingDismissed || presentingViewController?.isBeingDismissed != false else { return }
        reading?.stop()
        reading = nil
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
        guard case let .string(id) = persona, let connection else { return }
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
        switch place?.kind {
        case .workspace(_, let heads)?: heads.first { $0.id == reportsTo }
        case .project(_, let head)?: head
        case nil: nil
        }
    }

    private var canHire: Bool {
        guard let place else { return false }
        return Self.valid(name: trimmedName, purpose: trimmedPurpose, needsPurpose: place.needsPurpose)
            && model != nil && avatarImage != nil && !sending && place.enabled
    }

    static func valid(name: String, purpose: String, needsPurpose: Bool) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let purpose = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...24).contains(name.count) && (!needsPurpose || !purpose.isEmpty) && purpose.unicodeScalars.count <= 500
    }

    static func suggestedName(for place: HiringPlace, knownNames: [String]) -> String {
        guard let head = place.head else { return "" }
        let used = Set(knownNames.map { $0.lowercased() })
        for number in 2...(used.count + 2) {
            let suffix = "-\(number)"
            let candidate = String(head.name.prefix(max(0, 24 - suffix.count))) + suffix
            if !used.contains(candidate.lowercased()) { return candidate }
        }
        return ""
    }

    private func prepareAvatar() {
        let avatar = draftAvatar, request = HiringLookSheet.picture(of: avatar, side: Self.creatureSide)
        Task { [weak self] in
            await AvatarRenderer.shared.prepare([request])
            guard let self, draftAvatar == avatar else { return }
            avatarImage = AvatarRenderer.shared.cachedImage(request)
            redraw()
        }
    }

    override func redraw() {
        super.redraw()
        picker?.redraw()
        unsaved.update(busy: sending)
    }

    func attemptedGuardedDismissal() { unsaved.close() }

    private func anotherAvatar() {
        take(HiringLookSheet.creature(seed: UUID().uuidString, type: draftAvatar.type))
    }

    private func pickLook() {
        guard !sending else { return }
        view.endEditing(true)
        present(HiringLookSheet(avatar: draftAvatar) { [weak self] in self?.take($0) }, animated: true)
    }

    private func take(_ avatar: ResolvedAgentAvatar) {
        guard !sending else { return }
        hasChosen = true
        draftAvatar = avatar
        avatarImage = nil
        redraw()
        prepareAvatar()
    }

    private func refreshModels() {
        modelRead?.cancel()
        guard let connection, let runner = HarnessMoveWords.Harness(rawValue: harness) else { return }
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
                if model.map({ model in proposal == nil && !models.contains { $0.provider == model.provider && $0.model == model.model } }) ?? true,
                   let first = models.first(where: { !$0.pinOnly }) {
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
        guard let connection else { return }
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
        guard let program = missingProgram?.program, let connection else { return }
        ProgramInstallSheet.present(program, of: .shared(by: connection.client), on: computerName, from: self)
    }

    private func modelTitle(_ model: HiringWire.Model?) -> String {
        guard let model else { return "—" }
        let id = ModelNames.id(model: model.model, provider: model.provider)
        let answer = modelNames?.answer(for: id)
        return HeadModelPresentation.modelName(provider: model.provider, model: model.model, answer: answer)
    }

    private var modelAnswers: [String: ModelNameAnswer] {
        Dictionary(models.compactMap { choice in
            modelNames?.answer(for: choice.modelID).map { (choice.modelID, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    private var selectedModelCaption: String? {
        guard let model,
              let choice = models.first(where: { $0.provider == model.provider && $0.model == model.model }) else { return nil }
        return HeadModelPresentation.caption(for: choice, among: models, answers: modelAnswers)
    }

    override func positionEditors() {
        let fields: [(UIView?, UIView)] = [(purposeEditor, purposeSlot), (nameEditor, nameSlot), (nameHint, nameSlot), (voice, voiceSlot)]
        for (editor, slot) in fields where slot.isDescendant(of: bodyView) {
            editor?.frame = slot.convert(slot.bounds, to: bodyView)
        }
        nameHint.isHidden = !nameEditor.text.isEmpty
        nameHint.font = nameEditor.font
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

    // MARK: Lists to pick from

    private func open(_ sheet: HiringPickerSheet) {
        view.endEditing(true)
        guard presentedViewController == nil else { return }
        picker = sheet
        present(sheet, animated: true)
    }

    /// A list of the form's own. A word finds it in the title and the line below.
    private func open(_ title: String, _ rows: @escaping () -> [HiringPickerSheet.Row]) {
        open(HiringPickerSheet(title: title, prompt: String(localized: .Hiring.hireSearch)) { typed in
            let search = PermissionSearch(typed)
            let found = rows().filter { search.matches($0.title + " " + ($0.detail ?? "")) }
            return .init(sections: found.isEmpty ? [] : [.init(rows: found)])
        })
    }

    private func places(_ step: NewFonsoPlaces.Step, typed: String) -> NewFonsoPlaces.List? {
        guard let choices = offer?.choices else { return nil }
        var workspaces = choices.workspaces.map { NewFonsoPlaces.Workspace(id: $0.id, name: $0.name, projects: $0.projects, knownBy: $0.knownBy) }
        let alone = choices.projects.count { $0.workspaceID == nil }
        if alone > 0 { workspaces.append(.init(id: nil, name: "", projects: alone)) }
        return NewFonsoPlaces.list(.init(languages: Bundle.main.preferredLocalizations, workspaces: workspaces, projects: choices.projects.map {
            .init(id: $0.id, name: $0.name, workspace: $0.workspaceID, head: $0.head.map { .by($0.name) } ?? .nobody)
        }, workspaceHead: choices.workspace(workspaceID)?.takesHead == true, canMakeProject: false, canMakeWorkspace: false, step: step, typed: typed))
    }

    private var chosen: NewFonsoPlaces.Space? {
        if let workspace = offer?.choices.workspace(workspaceID) { return .listed(id: workspace.id, name: workspace.name) }
        return shownProject == nil ? nil : .unassigned
    }

    private func pickProject() { open(String(localized: .Hiring.hireProject)) { .project(chosen: $0) } }
    private func pickWorkspace() { open(String(localized: .Hiring.hireWorkspace)) { .workspace(chosen: $0) } }

    private func open(_ title: String, step: @escaping (NewFonsoPlaces.Space?) -> NewFonsoPlaces.Step) {
        let words = CauseText(now: .now)
        let prompt = places(step(chosen), typed: "").map { words.string($0.search) } ?? ""
        open(HiringPickerSheet(title: title, prompt: prompt) { [weak self] typed in
            guard let self, let list = places(step(chosen), typed: typed) else { return .init(sections: []) }
            return content(list, typed: typed, words)
        })
    }

    private func content(_ list: NewFonsoPlaces.List, typed: String, _ words: CauseText) -> HiringPickerSheet.Content {
        // Something new may stand on top only while no words could fit a row that's there.
        let ordered = typed.isEmpty ? list.sections.filter { $0.kind == .new } + list.sections.filter { $0.kind != .new } : list.sections
        return .init(sections: ordered.map { section in
            .init(title: section.title.map { words.string($0) }, rows: section.rows.map { row($0, words) })
        }, notes: (list.line.map { [words.string($0)] } ?? []) + (offer?.notes ?? []))
    }

    private func row(_ row: NewFonsoPlaces.Row, _ words: CauseText) -> HiringPickerSheet.Row {
        var symbol = switch row.lead {
        case .workspace: "square.3.layers.3d"
        case .project: "folder"
        case .new: "plus"
        }
        var picture: UIImage?
        var isSelected = false
        let act: (HiringForm) -> Bool
        switch row.pick {
        case .project(let id):
            picture = offer?.choices.project(id)?.head?.image
            isSelected = spot == .project(id)
            act = { $0.pick(.project(id)); return true }
        case .space(.listed(let id, _)):
            isSelected = workspaceID == id && place?.isWorkspace != true
            act = { $0.pick(workspace: id); return true }
        case .space(.unassigned):
            symbol = "circle.slash"
            act = { $0.pick(workspace: nil); return true }
        case .workspaceHead:
            symbol = "person.crop.circle.badge.plus"
            isSelected = place?.isWorkspace == true
            act = { form in form.workspaceID.map { form.pick(.head(workspace: $0)) }; return true }
        case .nameWorkspace, .nameProject:
            act = { $0.picker?.askForName(); return false }
        // Not offered: this phone can't make a project or a workspace yet.
        case .space(.new), .newProject, .noProject, .other: act = { _ in false }
        }
        return .init(title: words.string(row.title), detail: row.detail.map { words.string($0) }, symbol: symbol, picture: picture,
                     isSelected: isSelected, isAction: row.lead == .new) { [weak self] in self.map(act) ?? true }
    }

    private func pickComputer() {
        guard offer != nil else { return }
        // A computer can answer, or say its name, while the list is open.
        open(String(localized: .Hiring.hireComputer)) { [weak self] in
            guard let self, let offer else { return [] }
            return offer.choices.seats(for: spot).filter(\.place.enabled).map { seat in
                .init(title: offer.seat(seat).computerName, symbol: "desktopcomputer",
                      isSelected: self.seat?.connection.client as AnyObject === offer.seat(seat).connection.client as AnyObject) { [weak self] in
                    self?.hasChosen = true
                    self?.pickedComputer = seat.computer
                    self?.settle()
                    return true
                }
            }
        }
    }

    private func pickPersona() {
        open(String(localized: .Hiring.hireKind)) { [weak self] in
            (self?.personas ?? []).map { choice in
                .init(title: choice.title, detail: self?.detail(of: choice),
                      isSelected: self?.persona == .string(choice.id), isEnabled: choice.selectable) {
                    self?.hasChosen = true
                    self?.persona = .string(choice.id)
                    self?.readConfigurationPreview()
                    self?.redraw()
                    return true
                }
            }
        }
    }

    private func detail(of choice: HiringWire.Personas.Choice) -> String? {
        let lines = [choice.description, choice.sourceLine].compactMap(\.self)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private func pickSupervisor() {
        guard case .workspace(_, let heads)? = place?.kind else { return }
        open(String(localized: .Hiring.hireReportsToLabel)) { [weak self] in
            [.init(title: String(localized: .Hiring.hireReportsToYou), symbol: "person.crop.circle", isSelected: self?.reportsTo == nil) { self?.report(to: nil) ?? true }]
                + heads.map { head in
                    .init(title: head.name, symbol: "person.crop.circle", picture: head.image, isSelected: self?.reportsTo == head.id) { self?.report(to: head.id) ?? true }
                }
        }
    }

    private func report(to id: String?) -> Bool {
        if reportsTo != id { hasChosen = true }
        reportsTo = id
        redraw()
        return true
    }

    /// The models of the program that runs the Fonso, with the program above them, since each has its own.
    private func pickModel() {
        open(HiringPickerSheet(title: String(localized: .Hiring.hireModel), prompt: String(localized: .Hiring.hireSearch)) { [weak self] typed in
            guard let self else { return .init(sections: []) }
            let search = PermissionSearch(typed), answers = modelAnswers
            let programs: [HarnessMoveWords.Harness] = [.modelRunner, .openCode, .claudeCode]
            var sections: [HiringPickerSheet.Section] = search.isEmpty ? [.init(title: String(localized: .Hiring.hireRunsOn), rows: programs.map { program in
                .init(title: program.title, isSelected: self.harness == program.rawValue) { [weak self] in
                    self?.run(on: program)
                    return false
                }
            })] : []
            let rows: [HiringPickerSheet.Row] = models.compactMap { offer in
                let choice = HiringWire.Model(provider: offer.provider, model: offer.model)
                let title = modelTitle(choice), caption = HeadModelPresentation.caption(for: offer, among: models, answers: answers)
                guard search.matches(title + " " + (caption ?? "")) else { return nil }
                return .init(title: title, detail: caption, isSelected: choice == model) { [weak self] in
                    self?.hasChosen = true
                    self?.model = choice
                    self?.redraw()
                    return true
                }
            }
            if !rows.isEmpty { sections.append(.init(title: String(localized: .Hiring.hireModel), rows: rows)) }
            let note = models.isEmpty ? noModels : HarnessMoveWords.Harness(rawValue: harness).map { String(localized: .Hiring.hireModelsListed(runner: $0.title)) }
            return .init(sections: sections, notes: [note].compactMap(\.self))
        })
    }

    private func run(on program: HarnessMoveWords.Harness) {
        guard harness != program.rawValue else { return }
        hasChosen = true
        harness = program.rawValue
        model = nil
        refreshModels()
    }

    private var shownProject: HiringChoices.Project? {
        guard case .project(let id)? = spot else { return nil }
        return offer?.choices.project(id)
    }

    /// Where it works: its project, workspace and computer.
    private func placeRows(_ layout: HiringLayout) -> [MenuBox] {
        func row(_ title: String, _ value: String?, picks: (() -> Void)?) -> MenuBox {
            let shown = value ?? (picks == nil ? "—" : String(localized: .Hiring.hireChoose))
            let box = layout.touchRow(layout.fact(title, shown, opens: picks != nil, color: value == nil && picks != nil ? PaperPalette.info : PaperPalette.ink))
            return picks.map { box.action(title, value: shown, perform: $0) } ?? box.combined("\(title), \(shown)")
        }
        guard let offer else {
            let name = place?.name
            return (place?.isWorkspace == true ? [row(String(localized: .Hiring.hireWorkspace), name, picks: nil)]
                    : [row(String(localized: .Hiring.hireProject), name, picks: nil)])
                + [row(String(localized: .Hiring.hireComputer), computerName, picks: nil)]
        }
        let workspace = offer.choices.workspace(workspaceID)?.name
        let seats = offer.choices.seats(for: spot).filter(\.place.enabled)
        var rows = [row(String(localized: .Hiring.hireWorkspace), workspace, picks: { [weak self] in self?.pickWorkspace() })]
        if place?.isWorkspace != true {
            rows.insert(row(String(localized: .Hiring.hireProject), shownProject?.name, picks: { [weak self] in self?.pickProject() }), at: 0)
        }
        rows.append(row(String(localized: .Hiring.hireComputer), seat?.computerName, picks: seats.count > 1 ? { [weak self] in self?.pickComputer() } : nil))
        return rows
    }

    /// Below the place: its folders, or why it can't be taken.
    private var placeNote: String? {
        guard let place else { return offer?.notes.isEmpty == false ? offer?.notes.joined(separator: "\n") : nil }
        guard place.enabled else { return place.isWorkspace ? HiringWords.folderSetup : String(localized: .Hiring.hireWhyFolderNotApproved) }
        let folders = proposal?.decision.startFolder.map { [$0] } ?? place.folders
        if folders.isEmpty { return String(localized: .Hiring.hireOwnFolder(computer: computerName)) }
        return String(localized: .Hiring.hireWorksIn(folders: folders.joined(separator: ", ")))
    }

    private static let creatureSide: CGFloat = 64

    /// The pencil says that a tap opens the page with the other types.
    private func creature(_ layout: HiringLayout) -> MenuBox {
        let side = Self.creatureSide, badge: CGFloat = 24
        let pencil = MenuBox.icon("pencil", size: 11, weight: .bold, color: PaperPalette.paper)
        let mark = MenuBox.positioned([(pencil, CGPoint(x: (badge - pencil.size.width) / 2, y: (badge - pencil.size.height) / 2))], width: badge, height: badge)
            .card(.init(radius: badge / 2, fill: PaperPalette.ink, border: .init(width: 2, color: PaperPalette.card)))
        return MenuBox.positioned([(layout.creature(avatarImage, side: side), .zero), (mark, CGPoint(x: side - badge + 2, y: side - badge))],
                                  width: side + 2, height: side)
            .action(String(localized: .Hiring.hireChangeLook), value: HiringLookSheet.name(ofType: draftAvatar.type)) { [weak self] in self?.pickLook() }
    }

    override func boxes(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox) {
        func editor(_ input: UITextView, slot: UIView, width: CGFloat, style: UIFont.TextStyle = .subheadline, strong: Bool = false) -> MenuBox {
            let font = PaperText.font(style, category: layout.category, weight: strong ? .semibold : .regular)
            if input.font != font { input.font = font }
            let fit = input.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            return layout.box(slot, width: width, height: max(ceil(font.lineHeight), ceil(fit.height)))
        }
        func setting(_ title: String, _ value: String, picture: MenuBox? = nil, caption: String? = nil, opens: (() -> Void)?) -> MenuBox {
            let row = layout.touchRow(layout.fact(title, value, picture: picture, caption: caption, opens: opens != nil))
            let spoken = caption.map { value + HeadModelPresentation.separator + $0 } ?? value
            return opens.map { row.action(title, value: spoken, perform: $0) } ?? row.combined("\(title), \(spoken)")
        }
        let another = layout.words(String(localized: .Hiring.hireAnotherLook), width: layout.inside / 3, weight: .semibold, color: PaperPalette.info)
            .action(String(localized: .Hiring.hireAnotherLook)) { [weak self] in self?.anotherAvatar() }
        let looks = layout.row(leading: creature(layout), trailing: layout.category.isAccessibilityCategory ? nil : another) { width in
            .column([layout.note(String(localized: .Hiring.hireName), width: width),
                     editor(nameEditor, slot: nameSlot, width: width, style: .headline, strong: true)]
                + (layout.category.isAccessibilityCategory ? [another] : []), gap: 2)
        }
        let voiceBox = voice.flatMap { $0.isHidden ? nil : layout.box(voiceSlot, width: VoiceInputButton.size, height: VoiceInputButton.size) }
        let purpose = layout.row(trailing: voiceBox) { width in
            .column([layout.note(String(localized: .Hiring.hireWhatInCharge), width: width),
                     editor(purposeEditor, slot: purposeSlot, width: width)], gap: 4)
        }

        var settings = [setting(String(localized: .Hiring.hireKind), personaTitle, caption: personaNote,
                                opens: personas.contains(where: \.selectable) ? { [weak self] in self?.pickPersona() } : nil)]
        settings.append(setting(String(localized: .Hiring.hireModel), modelTitle(model), caption: selectedModelCaption ?? noModels ?? otherProgram,
                                opens: connection == nil ? nil : { [weak self] in self?.pickModel() }))
        let reports = supervisor?.name ?? (reportsTo == nil ? String(localized: .Hiring.hireReportsToYou) : "—")
        settings.append(setting(String(localized: .Hiring.hireReportsToLabel), reports, picture: supervisor.map { layout.creature($0.image, side: 24) },
                                opens: place?.isWorkspace == true ? { [weak self] in self?.pickSupervisor() } : nil))

        var sections = [
            layout.group([looks]),
            MenuBox.column([layout.group(placeRows(layout), ruleStart: layout.cardInset, padded: false)]
                + (placeNote.map { [layout.note($0, width: layout.width - 8).inset(x: 4)] } ?? []), gap: 8, width: layout.width),
            layout.group([purpose]),
            layout.group(settings, ruleStart: layout.cardInset, padded: false),
        ]
        if let install = missingProgram?.button {
            sections.append(layout.button(install) { [weak self] in self?.installProgram() })
        }
        if let snapshot = configurationPreview {
            let title = String(localized: .Hiring.hireMadeOf), summary = ConfigurationWords.counts(snapshot)
            sections.append(layout.group([layout.touchRow(layout.fact(title, summary, opens: true))
                .action(title, value: summary) { [weak self] in self?.showConfigurationPreview() }], padded: false))
        }
        return (.column(sections, gap: 14, width: layout.width), layout.button(
            .init(title: trimmedName.isEmpty ? String(localized: .Hiring.hireButtonAlone) : String(localized: .Hiring.hireButton(name: trimmedName)),
                  kind: .primary, enabled: canHire) { [weak self] in self?.hire() }))
    }

    /// The program that runs its chats, when it isn't the usual one.
    private var otherProgram: String? {
        harness == HarnessMoveWords.Harness.modelRunner.rawValue ? nil : harnessTitle
    }

    override func closePressed() { unsaved.close() }

    private func hire() {
        guard canHire, let place, let connection, let model, let version = draftAvatar.version else { return }
        var placement = proposal?.decision.placement.map(HiringWire.Placement.init) ?? place.placement(reportsTo: reportsTo)
        if place.isWorkspace { placement.reportsTo = reportsTo }
        var request = HiringWire.Request(requestKey: UUID().uuidString.lowercased(), name: trimmedName,
            tag: proposal?.decision.tag ?? trimmedName, placement: placement, persona: persona, harness: harness,
            model: model, purpose: trimmedPurpose.isEmpty ? nil : trimmedPurpose,
            avatar: .init(type: draftAvatar.type, version: version, genome: draftAvatar.genome),
            configuration: proposal?.decision.rawConfiguration, proposal: proposal?.askID, startFolder: proposal?.decision.startFolder)
        if let lastRequest, request.hasSameChoices(as: lastRequest) { request = lastRequest }
        lastRequest = request
        let progress = HiringProgress(request: request, send: { await connection.hire($0) }, refreshFleet: refreshFleet)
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
