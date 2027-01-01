import Observation
import UIKit

/// The same paper sections and fact rows as the source pages. This page only
/// opens destinations; it never sends a change on behalf of a group.
@MainActor
final class UnifiedSignInsPage: MenuScrollPage, UIScrollViewDelegate {
    let model: UnifiedSignInsModel
    private let entryID: UnifiedSignInsModel.EntryID?
    private let navigator: ScreenNavigator
    private let keyLists: RemovedComputerKeyLists?
    private var scopeTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private let faces: CatalogPluginFaces
    private var inView = false
    private var foreground: Bool
    private let search = PaperSearchRow(prompt: SignInsWords.searchPrompt)
    private var query = ""
    /// The programs of each computer whose sign-ins are listed (`ComputerPrograms`), read while the list shows.
    private(set) var programWatches: [UnifiedSignInsModel.SourceIdentity: ProgramWatch] = [:]
    /// The lines of running installations that are drawn, to know which of them can be seen.
    private let installingLabels = NSMapTable<ProgramInstallingLabel, ProgramWatch>.weakToWeakObjects()

    init(model: UnifiedSignInsModel, entryID: UnifiedSignInsModel.EntryID? = nil, foreground: Bool = true,
         faces: CatalogPluginFaces = .shared, keyLists: RemovedComputerKeyLists? = nil, navigator: ScreenNavigator) {
        self.model = model
        self.entryID = entryID
        self.navigator = navigator
        self.foreground = foreground
        self.faces = faces
        self.keyLists = keyLists
        super.init()
        close = navigator.close
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }
    override var sides: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 0
        scroll.keyboardDismissMode = .interactive
        search.onQuery = { [weak self] in
            self?.query = $0
            self?.refresh()
        }
        scroll.delegate = self
        // The list stands under `SignInsHome`'s bar; one sign-in's page has its own.
        if entryID != nil { setBar("") }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        faces.refresh()
        inView = true
        readWhileVisible()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        inView = false
        readWhileVisible()
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        foreground = state == .foregroundActive
        readWhileVisible()
    }

    deinit {
        scopeTask?.cancel()
        readTask?.cancel()
    }

    private func readWhileVisible() {
        if !inView || !foreground {
            scopeTask?.cancel()
            scopeTask = nil
            readTask?.cancel()
            readTask = nil
            programWatches.values.forEach { $0.stop() }
            return
        }
        guard scopeTask == nil else { return }
        programWatches.values.forEach { $0.start() }
        scopeTask = Task { [weak self, model] in
            for await _ in Observations({ @MainActor in model.scope.identity }) {
                guard !Task.isCancelled else { return }
                self?.reload()
            }
        }
    }

    private func reload() {
        updateProgramWatches()
        readTask?.cancel()
        readTask = Task { [model] in
            await model.reload()
            await model.follow()
        }
    }

    /// One watch for each computer whose sign-ins are listed. The page of one sign-in has no lines about programs.
    private func updateProgramWatches() {
        guard entryID == nil else { return }
        let sources = model.scope.sources
        let current = Set(sources.map(\.identity))
        for (identity, watch) in programWatches where !current.contains(identity) {
            watch.stop()
            programWatches[identity] = nil
        }
        for source in sources where programWatches[source.identity] == nil {
            let watch = ProgramWatch(.shared(by: source.client), watching: [])
            programWatches[source.identity] = watch
            watch.start()
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { watchVisibleInstallations() }

    override func refresh() {
        super.refresh()
        watchVisibleInstallations()
    }

    /// The status is read every second only for an installation whose line can be seen, not for one the
    /// person has scrolled away from.
    private func watchVisibleInstallations() {
        guard !programWatches.isEmpty else { return }
        var seen: [ObjectIdentifier: Set<HarnessProgram>] = [:]
        for label in installingLabels.keyEnumerator().allObjects.compactMap({ $0 as? ProgramInstallingLabel }) where label.isSeen(in: scroll) {
            guard let watch = installingLabels.object(forKey: label) else { continue }
            seen[ObjectIdentifier(watch), default: []].insert(label.program)
        }
        for watch in programWatches.values { watch.watched = seen[ObjectIdentifier(watch)] ?? [] }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        if let entryID { return detail(entryID, width: width, category: category) }
        let revision = model.revision
        let scope = model.scope
        var boxes: [MenuBox] = []
        let services = model.projection.standaloneServices
        let lists = keyLists?.cards(languages: Bundle.main.preferredLocalizations) ?? []
        let hasServices = !scope.sources.isEmpty && model.isCurrent && (!model.projection.entries.isEmpty || !services.isEmpty)
        if hasServices || !lists.isEmpty {
            search.configure(query: query, category: category)
            boxes.append(MenuBox(size: CGSize(width: width, height: PaperSearchRow.height(category))) { [search] in search }
                .retainingView(for: "sign-ins-search"))
        }
        if query.isEmpty {
            let drawing = RemovedComputerKeyDrawing(category: category)
            boxes += lists.map { card in
                drawing.overviewCard(card, width: width) { [navigator] in
                    navigator.open(.removedComputerKeys(.init(computerKey: card.id)))
                }.inset(top: 10)
            }
        }
        guard !scope.sources.isEmpty else {
            return boxes + [SignInsLayout.note(String(localized: .SignIns.connNoComputers), width: width, category: category)]
        }
        if hasServices {
            let paired = model.projection.snapshots.map(\.computer)
            var sections: [(heading: String, rows: [ListRow])] = SignInGroup.allCases.map { group in
                (SignInsWords.heading(group), model.projection.entries.filter { Self.group($0) == group }.map {
                    listRow($0, paired: paired, revision: revision, category: category)
                })
            }
            sections.append((SignInsWords.noSignInServices, services.filter { $0.signIn == .notNeeded }.map {
                listRow($0.source, revision: revision, category: category)
            }))
            sections.append((SignInsWords.otherServices, services.filter { $0.signIn != .notNeeded }.map {
                listRow($0.source, revision: revision, category: category)
            }))
            let beforeSections = boxes.count
            for section in sections {
                let rows = Self.matching(query, heading: section.heading, rows: section.rows)
                guard !rows.isEmpty else { continue }
                boxes.append(SignInsLayout.section(section.heading, width: width, category: category)
                    .inset(top: SignInsLayout.cardGap, bottom: 8))
                boxes.append(MenuBox.column(rows.enumerated().flatMap { index, row in
                    let divider = index < rows.count - 1
                    return [SignInsLayout.tileRow(row.row, width: width, category: category, divider: divider && row.programs.isEmpty)]
                        + row.programs.enumerated().map { place, program in
                            programRow(program, beside: row.row.tile.size.width, width: width, category: category,
                                       divider: divider && place == row.programs.count - 1)
                        }
                }, gap: 0, width: width).card(SignInsLayout.card))
            }
            if boxes.count == beforeSections {
                boxes.append(PaperSearchRow.emptyResult(SignInsWords.nothingMatches(query), width: width, category: category)
                    .inset(top: 16))
            }
        }
        if model.isEmpty {
            boxes.append(SignInsLayout.note(SignInsWords.unifiedEmpty, width: width, category: category, mark: false))
        }
        return boxes + availability(width: width, category: category)
    }

    private struct ListRow {
        let row: SignInsLayout.TileRow
        /// Everything the search looks through.
        let words: [String]
        /// The programs this sign-in needs and a computer doesn't have ready.
        var programs: [ProgramNotice] = []
    }

    private struct ProgramNotice {
        let line: ProgramLine
        let watch: ProgramWatch
        let computer: String
        /// The computer's name where the words say it: a sign-in on several computers has a line for each.
        let namedComputer: String?
    }

    private func programNotices(_ entry: SignInsProjection.Entry) -> [ProgramNotice] {
        let identities = Dictionary(model.scope.sources.map { ($0.computer.key, $0.identity) }, uniquingKeysWith: { first, _ in first })
        let isShared = entry.sources.count > 1
        return entry.sources.compactMap { source in
            guard let watch = identities[source.computer.key].flatMap({ programWatches[$0] }),
                  let row = watch.programs.program(forSignIn: source.row.id) else { return nil }
            let name = source.computer.name
            return ProgramLine(row, isSending: watch.programs.isSending(row.program), on: name, namesComputer: isShared).map {
                ProgramNotice(line: $0, watch: watch, computer: name, namedComputer: isShared ? name : nil)
            }
        }
    }

    /// A quiet line under a sign-in, in line with its name, with the button that opens the sheet.
    private func programRow(_ notice: ProgramNotice, beside tileWidth: CGFloat, width: CGFloat, category: UIContentSizeCategory,
                            divider: Bool) -> MenuBox {
        let inset = SignInsLayout.inset
        let leading = category.isAccessibilityCategory ? inset : inset + tileWidth + 12
        let inner = max(1, width - leading - inset)
        let font = SignInsLayout.detailFont(category)
        let line = notice.line
        let words: MenuBox = if line.isInstalling {
            ProgramInstallingLabel.box(line.program, of: notice.watch.programs, on: notice.namedComputer, font: font, width: inner) {
                [installingLabels] in installingLabels.setObject(notice.watch, forKey: $0)
            }
        } else {
            MenuBox.text(line.words, font, PaperPalette.inkSoft, width: inner, bodyLeading: true)
        }
        var y: CGFloat = 0
        var pieces = [(words, CGPoint(x: leading, y: y))]
        y += words.size.height
        if let title = line.button {
            let style = PaperButton.Style(compact: true)
            let size = PaperButton.size(for: title, width: inner, category: category, style: style)
            // The capsule stays small, and the area around it that takes the tap is as tall as a finger needs.
            let height = max(44, size.height)
            let button = MenuBox(size: size) { PaperButton(title, style: style, action: {}) }
                .inset(top: (height - size.height) / 2, bottom: (height - size.height) / 2)
                .action(title, value: line.words) { [weak self] in self?.openSheet(notice) }
            pieces.append((button, CGPoint(x: leading, y: y)))
            y += height
        }
        let height = y + (line.button == nil ? 14 : 8)
        if divider { pieces.append((SignInsLayout.rule(width: width - 2 * inset), CGPoint(x: inset, y: height - 0.5))) }
        return .positioned(pieces, width: width, height: height)
    }

    private func openSheet(_ notice: ProgramNotice) {
        guard inView, foreground else { return }
        ProgramInstallSheet.present(notice.line.program, of: notice.watch.programs, on: notice.computer, from: self)
    }

    /// Desktop's rule: a section whose heading matches keeps all its rows, otherwise each row's own words decide.
    private static func matching(_ query: String, heading: String, rows: [ListRow]) -> [ListRow] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !heading.localizedCaseInsensitiveContains(query) else { return rows }
        return rows.filter { $0.words.contains { $0.localizedCaseInsensitiveContains(query) } }
    }

    private func listRow(_ entry: SignInsProjection.Entry, paired: [SignInsComputer], revision: UUID,
                         category: UIContentSizeCategory) -> ListRow {
        let open: (() -> Void)? = model.entryID(entry).map { id in
            { [weak self] in
                guard let self, inView, foreground, let route = model.openEntry(id, revision: revision) else { return }
                navigator.open(.signIns(route))
            }
        }
        let title = title(entry)
        let sources = entry.sources.map { Self.copy($0, paired: paired) }
        let plan = sources.count == 1 ? sources[0].plan : nil
        // One tile stands for the sign-in on all its computers, so a problem on any of them shows.
        let shown = (entry.sources.first { SignInsLayout.needsAttention($0.row) } ?? entry.sources[0]).row
        var lines = sources.flatMap { source in
            [SignInsLayout.TileRow.Line(text: Self.unbroken(plan == nil ? source.facts + [source.plan].compactMap { $0 } : source.facts))]
                + (source.state.isEmpty ? [] : [.init(text: Self.unbroken(source.state),
                                                      color: source.isProblem ? PaperPalette.warning : PaperPalette.inkSoft)])
        }
        // A sign-in can work while a service behind it doesn't, and that
        // service has no row of its own in this list.
        let troubles = sources.contains(where: \.isProblem) ? [] : entry.services.compactMap { service -> String? in
            let connection = service.source.connection
            guard connection.state == .authRequired || connection.state == .degraded else { return nil }
            return connection.overviewStateLine(computer: nil).map { "\(serviceLabel(connection)): \($0)" }
        }
        lines += troubles.map { .init(text: $0, color: PaperPalette.warning) }
        let spoken = (sources.map(\.line) + troubles).joined(separator: "\n")
        let row = SignInsLayout.TileRow(tile: SignInsLayout.tile(shown, name: title, logo: onlyPlugin(of: entry)?.logoHash, side: 40),
                                        name: title, lines: lines,
                                        lineFont: SignInsLayout.detailFont(category), trailing: plan,
                                        spoken: (title, spoken), open: open)
        let programs = programNotices(entry)
        return ListRow(row: row, words: [title, spoken] + entry.sources.compactMap(\.row.providerID)
            + entry.services.flatMap { [$0.source.connection.displayTitle, serviceName($0.source.connection)] }
            + programs.map(\.line.words), programs: programs)
    }

    private func listRow(_ source: SignInsProjection.ServiceSource, revision: UUID, category: UIContentSizeCategory) -> ListRow {
        let fact = serviceRow(source, revision: revision)
        let detail = fact.detail ?? ""
        let connection = source.connection
        let mark = SignInsLayout.Mark(logo: faces[connection.plugin]?.logoHash, site: connection.addedSite)
        let row = SignInsLayout.TileRow(tile: SignInsLayout.tile(mark, name: fact.label, dot: nil, side: 40), name: fact.label,
                                        lines: [.init(text: detail)], lineFont: SignInsLayout.detailFont(category),
                                        spoken: (fact.label, detail), open: fact.open)
        return ListRow(row: row, words: [fact.label, detail])
    }

    /// Keeps short facts such as "added 12 Oct" whole, so a long line breaks between facts.
    private static func unbroken(_ facts: [String]) -> String {
        facts.map { $0.count <= 16 ? $0.replacingOccurrences(of: " ", with: "\u{A0}") : $0 }.joined(separator: " · ")
    }

    private func detail(_ id: UnifiedSignInsModel.EntryID, width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard let entry = model.entry(id) else {
            if model.scope.identity.includes(id.scope), model.isLoading || model.isRefreshing {
                return [.spinner(category: category).inset(top: 24, width: width, centered: true)]
            }
            return [SignInsLayout.note(SignInsWords.noLongerAvailable, width: width, category: category)]
                + availability(width: width, category: category)
        }
        let revision = model.revision
        let paired = model.projection.snapshots.map(\.computer)
        var boxes = [MenuBox.text(title(entry), PaperText.font(.title2, category: category, weight: .semibold),
                                  PaperPalette.ink, width: width, header: true, alignment: .center).inset(top: 12, bottom: 24)]
        appendSection(SignInsWords.linkedServices, entry.services.map { serviceRow($0.source, revision: revision) },
                      to: &boxes, width: width, category: category)
        let sources = entry.sources.map { source in
            let name = source.computer.name
            let title = source.row.isCopy ? SignInsWords.openOn(name) : SignInsWords.manageOn(name)
            let open: (() -> Void)? = if model.canManage(source) {
                { [weak self] in
                    guard let self, inView, foreground, model.entry(id) != nil,
                          let route = model.manage(source, revision: revision) else { return }
                    navigator.open(.signIns(route))
                }
            } else { nil }
            return SignInsLayout.Fact(label: title, detail: Self.sourceLine(source, paired: paired),
                                      trailing: open == nil ? .none : .chevron, open: open)
        }
        boxes.append(SignInsLayout.factCard(sources, width: width, category: category).inset(top: SignInsLayout.cardGap))
        return boxes + availability(width: width, category: category)
    }

    private func serviceRow(_ source: SignInsProjection.ServiceSource, revision: UUID) -> SignInsLayout.Fact {
        let name = source.computer.name
        let connection = source.connection
        let status = connection.overviewStateLine(computer: name) ?? String(localized: .SignIns.signInsServiceConnected)
        let open: (() -> Void)? = if model.canOpenService(source) {
            { [weak self] in
                guard let self, inView, foreground, let route = model.openService(source, revision: revision) else { return }
                navigator.open(.connections(route))
            }
        } else { nil }
        let detail = [name, connection.personalAccount, status].compactMap { $0 }.joined(separator: " · ")
        return .init(label: serviceLabel(connection), detail: detail, trailing: open == nil ? .none : .chevron, open: open)
    }

    private func appendSection(_ title: String, _ rows: [SignInsLayout.Fact], to boxes: inout [MenuBox],
                               width: CGFloat, category: UIContentSizeCategory) {
        guard !rows.isEmpty else { return }
        boxes.append(SignInsLayout.section(title, width: width, category: category)
            .inset(top: boxes.isEmpty ? 0 : SignInsLayout.cardGap, bottom: 8))
        boxes.append(SignInsLayout.factCard(rows, width: width, category: category))
    }

    private func availability(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let issues = model.issues
        var boxes = issues.map { SignInsLayout.note($0, width: width, category: category).inset(top: 12) }
        if model.isLoading || model.isRefreshing {
            boxes.append(.spinner(category: category).inset(top: 24, width: width, centered: true))
        } else if model.canRetry {
            boxes.append(MenuBox.text(String(localized: .SignIns.tryAgain), SignInsLayout.labelFont(category), PaperPalette.info, width: width)
                .action(String(localized: .SignIns.tryAgain)) { [weak self] in
                    guard let self, inView, foreground else { return }
                    reload()
                }.inset(top: 12))
        }
        return boxes
    }

    /// The plugin's title in the Catalog, or the connection's own name.
    private func serviceName(_ connection: ConnectionsWire.Connection) -> String {
        faces[connection.plugin]?.title ?? connection.name
    }

    /// The service with what it's for, when several connections share its name.
    private func serviceLabel(_ connection: ConnectionsWire.Connection) -> String {
        [serviceName(connection), connection.purpose].compactMap { $0 }.joined(separator: " · ")
    }

    /// The vault's name of the sign-in or key. For a plugin's own sign-in the
    /// vault knows only that it's an "MCP server", so the plugin's name stands
    /// there when a single plugin uses it.
    private func title(_ entry: SignInsProjection.Entry) -> String {
        let names = Set(entry.services.map { serviceName($0.source.connection) })
        if names.count == 1, let name = names.first, entry.sources.allSatisfy({ $0.row.id.hasPrefix("oauth:mcp:") }) {
            return name
        }
        var seen: Set<String> = []
        return entry.sources.map(\.row.name).filter { seen.insert($0).inserted }.joined(separator: " · ")
    }

    /// The plugin whose logo can stand for a sign-in or key: the only one that uses it.
    private func onlyPlugin(of entry: SignInsProjection.Entry) -> CatalogPluginFaces.Face? {
        let plugins = Set(entry.services.map(\.source.connection.plugin))
        guard plugins.count == 1, let plugin = plugins.first else { return nil }
        return faces[plugin]
    }

    private static func group(_ entry: SignInsProjection.Entry) -> SignInGroup {
        guard let group = entry.sources.first?.row.group, entry.sources.allSatisfy({ $0.row.group == group }) else { return .other }
        return group
    }

    private struct SourceCopy {
        /// The computer, the account or key, and where a copy is kept.
        let facts: [String]
        let plan: String?
        /// What's wrong and where it's fixed; empty for a working sign-in.
        let state: [String]
        let isProblem: Bool

        var line: String { (facts + [plan].compactMap { $0 } + state).joined(separator: " · ") }
    }

    private static func copy(_ source: SignInsProjection.SignInSource, paired: [SignInsComputer]) -> SourceCopy {
        let row = source.row
        let name = source.computer.name
        let home = row.homeComputer.flatMap { member in paired.first { $0.memberID == member }?.name }
        let copy = SignInsPresentation.row(row, computer: name, home: home)
        return SourceCopy(facts: [row.thisComputerOnly == true ? SignInsWords.onlyOn(name) : name, copy.identity,
                                  row.isCopy ? SignInsWords.homeCheck(row.homeCheck) : nil].compactMap { $0 },
                          plan: copy.trailing, state: [copy.state, copy.elsewhere].compactMap { $0 }, isProblem: copy.stateIsProblem)
    }

    private static func sourceLine(_ source: SignInsProjection.SignInSource, paired: [SignInsComputer]) -> String {
        copy(source, paired: paired).line
    }
}
