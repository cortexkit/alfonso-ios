import UIKit

/// A repository approval drawn only from the phone's verified statement decode.
final class ManifestBindingCardView: ApprovalCardBody {
    private let store: ElicitationStore
    private let directory: AgentCreatureDirectory
    private let computerNames: [String]
    private let clock: (() -> Date)?
    private var statement: ManifestBindingStatement? { record.manifestBinding }
    private var model: ManifestBindingCardModel { store.manifestBindingModel(for: record) }
    private var agent: AgentCreatureDirectory.Entry? { ManifestBindingCard.agent(statement?.agentID, directory: directory) }
    private var resolution: Task<Void, Never>?
    private var time: Timing?

    init(store: ElicitationStore, record: ElicitationRecord, directory: AgentCreatureDirectory = .shared,
         computerNames: [String] = [], clock: (() -> Date)? = nil) {
        self.store = store
        self.directory = directory
        self.computerNames = computerNames
        self.clock = clock
        super.init(record: record)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func appeared() { resolveIfNeeded() }

    override func recordDidChange(from previous: ElicitationRecord) {
        if taskKey(previous) != taskKey(record) { resolveIfNeeded() }
    }

    override func disappeared() {
        resolution?.cancel()
        resolution = nil
    }

    private func taskKey(_ record: ElicitationRecord) -> String {
        record.id + String(record.round) + record.state + (record.answeredChoiceID ?? "")
            + (record.manifestBinding?.statementSHA256 ?? "unreadable") + (record.atConsole ?? "")
    }

    private func resolveIfNeeded() {
        resolution?.cancel()
        let model = model
        model.computerNames = computerNames
        resolution = Task { [model, record, store] in
            if model.stage == .unconfirmed { await model.resolve(record, store: store) }
        }
    }

    private struct Timing: Equatable { let expiry: String?; let expired: Bool }

    private func timing() -> Timing {
        let now = Int64((clock?() ?? Date()).timeIntervalSince1970 * 1_000)
        let end = statement?.expiresAtMillis ?? record.expiresAtMs
        return Timing(expiry: record.isPending ? ElicitationCardPresentation.expiryLine(expiresAtMs: end, nowMs: now) : nil,
                      expired: now >= (end ?? 0))
    }

    override func secondDidChange() {
        if record.isPending, time != timing() { refreshContent() }
    }

    override func rows() -> [UIView] {
        let model = model
        let time = timing()
        self.time = time
        var heading: [UIView] = [ApprovalUI.title(ManifestBindingCard.heading(statement: statement, agentName: agent?.name), traits: traitCollection)]
        if let expiry = time.expiry { heading.append(ApprovalUI.expiry(expiry)) }
        var rows: [UIView] = [ApprovalUI.header(heading)]
        if let unverified = ElicitationUnverifiedLine.view(record) { rows.append(unverified) }
        if let statement {
            let name = agent?.name ?? statement.agentID
            let person = ApprovalUI.text(name, AskPageFonts.option)
            let author: UIView = if let creature = agent?.creature {
                ApprovalSideBySide(image: creature, label: person, size: 38)
            } else { person }
            rows.append(ApprovalUI.block(nil, [author, ApprovalUI.selectable(statement.repo, AskPageFonts.option),
                ApprovalUI.text("Bot: \(statement.appSlug)")], gap: 12))
            rows.append(ApprovalUI.block("What the bot can do", statement.installationPermissions.keys.sorted().compactMap { key in
                statement.installationPermissions[key].map { ApprovalUI.text("\(ManifestBindingCard.permissionLabel(key)): \($0.rawValue)") }
            }))
        } else {
            rows.append(ApprovalUI.block(nil, [ApprovalUI.warning(ManifestBindingCard.unreadable)]))
        }
        if let text = model.status(record, store: store) { rows.append(ApprovalUI.text(text)) }
        switch model.stage {
        case .approving: rows.append(ApprovalUI.progress(VerificationWords.waiting))
        case .answeringCard: rows.append(ApprovalUI.progress("Answering the request…"))
        case .unconfirmed, .choosing, .finished: break
        }
        if let notice = model.displayedNotice(record, store: store) {
            rows.append(ApprovalUI.text(notice, AskPageFonts.body, model.offersAllow ? ApprovalUI.Palette.brick : ApprovalUI.Palette.inkSoft))
        }
        if let failure = store.failure, failure.cardKey == record.id {
            rows.append(ApprovalUI.text(failure.text, AskPageFonts.body, ApprovalUI.Palette.brick))
        }
        if record.isPending, store.canAnswer(record), model.stage == .choosing {
            var actions: [UIView] = []
            if model.offersAllow {
                actions.append(ApprovalUI.capsule("Allow", ownerCheck: model.ownerCheck,
                                                  traits: traitCollection, kind: .primary, enabled: statement != nil && !time.expired) { [model, store, record] in
                    Task { await model.allow(record, store: store) }
                })
            }
            actions.append(ApprovalUI.capsule("Decline", symbol: "xmark.circle", traits: traitCollection,
                                              kind: model.offersAllow ? .secondary : .primary, enabled: !time.expired) { [store, record] in
                Task { await store.declineManifestBinding(record) }
            })
            rows.append(ApprovalUI.column(actions))
        }
        return rows
    }
}
