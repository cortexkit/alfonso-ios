import UIKit

@MainActor
class ConnectionsPaperPage: MenuScrollPage {
    let model: ConnectionsModel
    private let computerID: String?
    private var lastComputerName: String?

    init(model: ConnectionsModel, computerID: String? = nil, close: @escaping () -> Void) {
        self.model = model
        self.computerID = computerID
        lastComputerName = computerID.flatMap { model.computerNames[$0] }
        super.init()
        self.close = { [weak self] in
            self?.leave()
            close()
        }
    }

    required init?(coder: NSCoder) { nil }

    var unpairedMessage: String { ConnectionPageCopy.unpaired(lastComputerName) }

    func pairedComputerName() -> String? {
        guard let computerID, let name = model.computerNames[computerID] else { return nil }
        if !name.isEmpty { lastComputerName = name }
        return name
    }

    override var sides: CGFloat { 20 }
    override var topPadding: CGFloat { 4 }
    override var bottomPadding: CGFloat { 24 }

    override func scrollFrame(in content: CGRect) -> CGRect {
        let width = min(content.width, 640)
        return CGRect(x: content.midX - width / 2, y: content.minY, width: width, height: content.height)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if hasLeftNavigation { leave() }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { leave() }
    }

    func leave() {}
}

final class ConnectionsPage: ConnectionsPaperPage {
    private let openConnection: (ConnectionKey) -> Void

    init(model: ConnectionsModel, open: @escaping (ConnectionKey) -> Void, close: @escaping () -> Void) {
        openConnection = open
        super.init(model: model, close: close)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(String(localized: .Connections.connTitleAll))
    }

    override func viewWillAppear(_ animated: Bool) {
        model.open()
        super.viewWillAppear(animated)
    }

    override func leave() { model.close() }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = ConnectionPageLayout(width: width, category: category)
        guard !model.computerIDs.isEmpty else { return [layout.note(String(localized: .Connections.connNoComputers))] }
        let multiple = model.computerIDs.count > 1
        let rows = model.rows
        var boxes: [MenuBox] = []
        if !rows.isEmpty {
            boxes.append(layout.group(rows.enumerated().map { index, row in
                let computer = model.computerNames[row.id.computerID]
                let state = row.connection.overviewStateLine(computer: computer) ?? row.connection.missingPermissionLine
                let tools = row.connection.waitingTools
                let warnings = [state, tools > 0 ? ConnectionPageCopy.waitingTools(tools) : nil].compactMap { $0 }
                let lines = [multiple ? computer : nil].compactMap { $0 } + warnings
                return layout.row(row.connection.displayTitle, lines: lines,
                                  icon: layout.connector(row.connection.appKey),
                                  lastLineColor: warnings.isEmpty ? PaperPalette.inkSoft : PaperPalette.warning,
                                  coloredLines: max(1, warnings.count),
                                  divider: index < rows.count - 1,
                                  id: "connection-overview-\(index)") { [weak self] in
                    guard let self, self.model.rows.contains(row) else { return }
                    self.openConnection(row.id)
                }
            }))
        }
        if model.isEmpty {
            boxes.append(layout.note(String(localized: .Connections.connNone)))
        }
        var reading = false
        var retry = false
        for id in model.computerIDs {
            guard let computer = model.computerNames[id] else { continue }
            switch model.overviews[id] ?? .loading {
            case .loading: reading = true
            case .offline:
                retry = true
                boxes.append(layout.note(ConnectionPageCopy.overviewOffline(computer),
                                         color: PaperPalette.warning).inset(top: boxes.isEmpty ? 0 : 12))
            case .answered(_, partial: false): break
            case let overview:
                retry = true
                let lead = model.computerIDs.count > 1 ? "\(computer) · " : nil
                boxes.append(layout.note(ConnectionPageCopy.unread(overview.causes, computer, ConnectionPageCopy.overviewUnreadable(computer), lead: lead),
                                         color: PaperPalette.warning).inset(top: boxes.isEmpty ? 0 : 12))
            }
        }
        if reading { boxes.append(layout.spinner().inset(top: boxes.isEmpty ? 0 : 12)) }
        if retry {
            boxes.append(layout.link(String(localized: .Connections.tryAgain), id: "connections-retry") { [weak self] in self?.model.refresh() }.inset(top: 10))
        }
        return boxes
    }
}

extension ConnectionPageCopy {
    static func overviewOffline(_ computer: String) -> String {
        String(localized: .Connections.connNoteOffline(computer: computer))
    }

    static func overviewUnreadable(_ computer: String) -> String {
        String(localized: .Connections.connNoteCantRead(computer: computer))
    }

    /// Why a computer has refused to list its connections, or `text` when it gives no reason.
    static func unread(_ causes: Trouble.Causes?, _ computer: String, _ text: String, lead: String? = nil) -> TroubleNote {
        TroubleNote(text, causes.map { .init(causes: $0, module: ConnectionWire.moduleID, computer: computer, lead: lead) })
    }
}

extension ConnectionsWire.Connection {
    var displayTitle: String {
        [name, purpose, personalAccount].compactMap { $0 }.joined(separator: " · ")
    }

    /// The website of a server the person added by its address, for its icon.
    var addedSite: String? {
        guard origin == "added", let url, let host = SiteIconPolicy.host(origin: url) else { return nil }
        // Servers often sit beside the website people know: mcp.example.com.
        for prefix in ["mcp.", "api."] where host.hasPrefix(prefix) {
            if let site = SiteIconPolicy.acceptableName(String(host.dropFirst(prefix.count))) { return site }
        }
        return host
    }

    /// The account when it says whose it is. Service Connections up to
    /// December 2026 sends the vault's own id of a plugin's sign-in when it
    /// doesn't know the account: the server's host, "-" and eight hex digits.
    var personalAccount: String? {
        guard let account, !account.isEmpty,
              account.wholeMatch(of: /[a-z0-9-]+(\.[a-z0-9-]+)+-[0-9a-f]{8}/) == nil else { return nil }
        return account
    }

    func overviewStateLine(computer: String?) -> String? {
        switch state {
        case .authRequired: computer.map { String(localized: .Connections.connNeedsSigninOn(computer: $0)) } ?? String(localized: .Connections.connNeedsSignin)
        case .disabled: String(localized: .Connections.connStateOff)
        case .unknown: String(localized: .Connections.connStatusUnknown)
        case .degraded, .pending, .active: stateLine(computer: computer)
        }
    }

    func stateLine(computer: String?) -> String? {
        switch state {
        case .authRequired: computer.map { String(localized: .Connections.connPageNeedsSignin(computer: $0)) }
        case .degraded: String(localized: .Connections.connStateNotWorking)
        case .pending: String(localized: .Connections.connStateSettingUp)
        case .disabled: String(localized: .Connections.connPageOff)
        case .active, .unknown: nil
        }
    }
}
