import UIKit

final class RecoveryPasskeyPhoneCardView: ApprovalCardBody {
    private typealias Copy = RecoveryPasskeyPhoneCard
    private typealias Palette = ApprovalUI.Palette
    typealias Exporter = (RecoveryPasskeyExport, UIViewController, @escaping (Bool) -> Void) throws -> RecoveryPasskeyExportPicker?

    private enum Stage: Equatable {
        case ready, passkey, approval, sealing, file, notSaved, saved, noPRF, expired, failed, again, declining
    }

    private enum ReadyFailure { case seal, decline, passkeyLeft }

    private let computerName: (ElicitationRecord) -> String?
    private var computer: String? { computerName(record) }
    private let ownerCheck: DeviceOwnerCheck
    private let attempts: RecoveryPasskeyPhoneAttempts
    private let clock: () -> Date
    private let authorize: (ElicitationRecord) -> Bool
    private let canDecline: (ElicitationRecord) -> Bool
    private let flow: (ElicitationRecord) -> RecoveryPasskeyPhoneFlow
    private let presenter: () -> UIViewController?
    private let close: () -> Void
    private let exporter: Exporter
    private var stage: Stage = .ready
    private var operation: Task<Void, Never>?
    private var export: RecoveryPasskeyExport?
    private var picker: RecoveryPasskeyExportPicker?
    private var exporting = false
    private var readyFailure: ReadyFailure?
    private var countdown: String?

    init(record: ElicitationRecord, computerName: @escaping (ElicitationRecord) -> String?, ownerCheck: DeviceOwnerCheck = .current(),
         attempts: RecoveryPasskeyPhoneAttempts, clock: (() -> Date)?, authorize: @escaping (ElicitationRecord) -> Bool,
         canDecline: @escaping (ElicitationRecord) -> Bool, flow: @escaping (ElicitationRecord) -> RecoveryPasskeyPhoneFlow,
         presenter: @escaping () -> UIViewController?, close: @escaping () -> Void,
         exporter: @escaping Exporter = { file, page, finish in
             let picker = try RecoveryPasskeyExportPicker(file, onFinish: finish)
             picker.present(from: page)
             return picker
         }) {
        self.computerName = computerName
        self.ownerCheck = ownerCheck
        self.attempts = attempts
        self.clock = clock ?? Date.init
        self.authorize = authorize
        self.canDecline = canDecline
        self.flow = flow
        self.presenter = presenter
        self.close = close
        self.exporter = exporter
        super.init(record: record)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    private var statement: RecoveryPasskeyPhoneStatement? { record.recoveryPasskeyPhone }
    private var nowMillis: Int64 { Int64(clock().timeIntervalSince1970 * 1_000) }
    private var expired: Bool {
        record.state == ElicitationWireKeys.stateExpired || statement.map { $0.expiresAtMillis <= nowMillis } == true
    }

    var hasUnsavedFile: Bool { export != nil }
    var preservesOutcome: Bool { stage != .ready }
    private var retryAvailable: Bool { statement.map { attempts.retryAvailable($0, now: nowMillis) } == true }

    override func appeared() {
        if stage == .ready, retryAvailable { show(.again) }
    }

    override func secondDidChange() {
        if stage == .ready, countdown != statement.map({ Copy.expiry($0.expiresAtMillis, now: clock()) }) { refreshContent() }
        if stage == .again, !retryAvailable { show(.failed) }
    }

    override func disappeared() {
        guard window == nil, !exporting, stage != .sealing else { return }
        operation?.cancel()
    }

    func requestClose() {
        guard stage != .sealing else { return }
        guard hasUnsavedFile || retryAvailable else {
            operation?.cancel()
            close()
            return
        }
        guard !exporting, let page = presenter(), page.presentedViewController == nil else { return }
        let confirm = UIAlertController(title: String(localized: .Elicitations.recoveryLeaveTitle), message: String(localized: .Elicitations.recoveryLeaveText(computer: computer)), preferredStyle: .alert)
        confirm.addAction(UIAlertAction(title: String(localized: .Elicitations.recoveryLeave), style: .destructive) { [weak self] _ in
            guard let self else { return }
            if let statement = self.statement { self.attempts.abandonRetry(statement) }
            self.removeExport()
            self.close()
        })
        confirm.addAction(UIAlertAction(title: String(localized: .Elicitations.recoveryStay), style: .cancel))
        page.present(confirm, animated: true)
    }

    override func rows() -> [UIView] {
        let visibleStage = stage == .ready ? (retryAvailable ? .again : (expired ? .expired : .ready)) : stage
        let heading = ApprovalUI.title(Copy.title, traits: traitCollection)
        heading.accessibilityTraits.insert(.header)
        let sender = AskPageUI.caption(Copy.sender(computer), symbol: Copy.symbol, font: font(.caption1, weight: .semibold),
                                       color: Palette.ink)
        var header: [UIView] = [sender, heading]
        if visibleStage == .ready, let statement, record.isPending {
            let expiry = Copy.expiry(statement.expiresAtMillis, now: clock())
            countdown = expiry
            let expires = AskPageUI.caption(expiry, symbol: "clock", font: font(.caption1), color: Palette.amber)
            header[0] = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
                ? ApprovalUI.column([sender, expires], gap: 6) : AskPageLine(body: sender, trailing: expires, gap: 8)
            header.append(ApprovalUI.text(String(localized: .Elicitations.recoveryExplained(computer: computer)), font(.body), Palette.inkSoft))
        } else {
            countdown = statement.map { Copy.expiry($0.expiresAtMillis, now: clock()) }
        }
        return [ApprovalUI.header(header)] + content(visibleStage)
    }

    /// The file alone can't bring a lost vault back, so the saved screen says
    /// what else is needed. The desktop shows the same sentence when it saves one.
    static let fileNotVault = String(localized: .Elicitations.recoveryFileNotVault)

    /// Shown after the approval is cancelled. It stays above Approve, because
    /// approving again makes another passkey. The desktop says the same.
    static let passkeyLeft = String(localized: .Elicitations.recoveryPasskeyLeftNoname)

    private func content(_ stage: Stage) -> [UIView] {
        switch stage {
        case .ready: return requestRows()
        case .passkey, .approval, .sealing, .file, .notSaved:
            var result: [UIView] = [ApprovalUI.block(nil, steps(stage), gap: 14)]
            if stage == .file || stage == .notSaved {
                var controls: [UIView] = [button(String(localized: .Elicitations.recoverySaveFile), symbol: "square.and.arrow.down") { $0.save() }]
                if stage == .notSaved {
                    controls.append(ApprovalUI.padded(ApprovalUI.text(String(localized: .Elicitations.recoveryNotSavedYet),
                                                                    font(.footnote), Palette.inkSoft), horizontally: 4))
                }
                result.append(ApprovalUI.column(controls))
            }
            return result
        case .saved:
            return [ApprovalUI.block(nil, [
                AskPageUI.caption(String(localized: .Elicitations.recoverySavedTitle), symbol: "checkmark.circle.fill",
                                  font: font(.body, weight: .semibold), color: Palette.ink),
                ApprovalUI.text(String(localized: .Elicitations.recoverySavedShown(computer: computer)), font(.body), Palette.inkSoft),
                ApprovalUI.text(Self.fileNotVault, font(.body), Palette.ink),
            ]), done()]
        case .noPRF:
            return [warning(String(localized: .Elicitations.recoveryNoLock(computer: computer))), done()]
        case .expired:
            return [warning(String(localized: .Elicitations.recoveryExpired(computer: computer))), done()]
        case .failed: return failure() + [done()]
        case .again:
            return failure() + [retryAvailable ? button(String(localized: .Elicitations.tryAgain)) { $0.retry() } : done()]
        case .declining: return [ApprovalUI.progress(String(localized: .Elicitations.approvalChecking))]
        }
    }

    private func requestRows() -> [UIView] {
        var rows: [UIView] = []
        if let statement, record.isPending {
            let facts = [String(localized: .Elicitations.recoveryFactComputer(computer: computer)), String(localized: .Elicitations.recoveryFactKey(key: Copy.recoveryKey(statement.recoveryKeyID))),
                         String(localized: .Elicitations.recoveryFactAsked(time: Copy.asked(statement.issuedAtMillis)))]
            rows.append(ApprovalUI.block(nil, facts.map { ApprovalUI.text($0, font(.body)) }))
        }
        let approval = statement.map { authorize(record) && attempts.available($0, now: nowMillis) } ?? false
        let decline = canDecline(record)
        var controls: [UIView] = []
        if approval {
            controls.append(button(String(localized: .Elicitations.actApprove), check: ownerCheck) { $0.approve() })
        }
        switch readyFailure {
        case .seal: rows += failure()
        case .decline: rows.append(warning(String(localized: .Elicitations.lineNotAnswered)))
        case .passkeyLeft: rows.append(warning(Self.passkeyLeft))
        case nil:
            if !approval { rows += failure() }
        }
        if decline { controls.append(button(String(localized: .Elicitations.actDecline), symbol: "xmark.circle", primary: false) { $0.decline() }) }
        if approval {
            controls.append(ApprovalUI.padded(ApprovalUI.text(String(localized: .Elicitations.recoveryTwice),
                                                             font(.footnote), Palette.inkSoft), horizontally: 4))
        }
        rows.append(controls.isEmpty ? done() : ApprovalUI.column(controls))
        return rows
    }

    private func steps(_ stage: Stage) -> [UIView] {
        func step(_ text: String, pending: Bool) -> UIView {
            let font = font(.body)
            if pending {
                return AskPageUI.caption(text, symbol: "checkmark.circle.fill", font: font, color: Palette.inkSoft, sending: true)
            }
            let icon = AskPageUI.symbol("checkmark.circle.fill", font: font, color: PaperPalette.moss)
            let mark = AskPageFixedView(icon, width: icon.image?.size.width ?? font.lineHeight, height: font.lineHeight)
            let label = ApprovalUI.text(text, font)
            label.accessibilityValue = String(localized: .Elicitations.recoveryStepDone)
            return AskPageLine(leading: mark, body: label)
        }
        var result = [step(String(localized: .Elicitations.recoveryStepPasskey), pending: stage == .passkey)]
        if stage != .passkey { result.append(step(String(localized: .Elicitations.recoveryStepApproval), pending: stage == .approval)) }
        if stage != .passkey && stage != .approval {
            result.append(step(String(localized: .Elicitations.recoverySealing(computer: computer)), pending: stage == .sealing))
        }
        return result
    }

    private func failure() -> [UIView] {
        [warning(String(localized: .Elicitations.recoveryFailed))]
    }

    private func warning(_ text: String) -> UIView {
        ApprovalUI.block(nil, [AskPageUI.caption(text, symbol: "exclamationmark.triangle", font: font(.body), color: Palette.brick)])
    }

    private func button(_ title: String, symbol: String? = nil, primary: Bool = true, check: DeviceOwnerCheck? = nil,
                        action: @escaping (RecoveryPasskeyPhoneCardView) -> Void) -> UIView {
        ApprovalUI.capsule(title, symbol: symbol, ownerCheck: check,
            traits: traitCollection, kind: primary ? .primary : .secondary) { [weak self] in
            if let self { action(self) }
        }
    }

    private func done() -> UIView { button(String(localized: .Elicitations.actDone)) { $0.requestClose() } }

    private func font(_ style: UIFont.TextStyle, weight: UIFont.Weight = .regular) -> UIFont {
        if style == .body {
            return UIFontMetrics(forTextStyle: .body).scaledFont(
                for: .systemFont(ofSize: AskPageFonts.body.pointSize, weight: weight), compatibleWith: traitCollection)
        }
        return ApprovalUI.scaledFont(style, traitCollection, weight: weight)
    }

    @discardableResult
    func approve() -> Task<Void, Never>? {
        guard operation == nil, stage == .ready, let anchor = window, let statement, authorize(record),
              let attempt = attempts.begin(statement, record: record, now: nowMillis) else { return nil }
        readyFailure = nil
        return start(attempt, anchor: anchor, retrying: false)
    }

    @discardableResult
    func retry() -> Task<Void, Never>? {
        guard operation == nil, stage == .again || stage == .ready, let anchor = window, let statement,
              let attempt = attempts.beginRetry(statement, now: nowMillis) else { return nil }
        return start(attempt, anchor: anchor, retrying: true)
    }

    private func start(_ attempt: RecoveryPasskeyPhoneAttempts.Attempt, anchor: UIWindow, retrying: Bool) -> Task<Void, Never> {
        let flow = flow(attempt.record)
        let attempts = attempts
        let task = Task { [weak self] in
            guard let self else { attempts.finish(attempt); return }
            defer { operation = nil }
            func progress(_ step: RecoveryPasskeyPhoneFlow.Step) {
                let stage: Stage = switch step {
                case .passkey: .passkey
                case .approval: .approval
                case .sealing: .sealing
                }
                self.show(stage)
            }
            let outcome: RecoveryPasskeyPhoneFlow.Outcome
            if retrying {
                outcome = await flow.replay(attempt, anchor: anchor, now: { self.nowMillis }, progress: progress)
            } else {
                outcome = await flow.run(attempt, anchor: anchor, now: { self.nowMillis }, canContinue: {
                    self.statement?.bytes == attempt.statement.bytes && self.authorize(self.record)
                }, progress: progress)
            }
            if case .again = outcome { attempt.canRetry = true } else { attempt.canRetry = false }
            switch outcome {
            case .notSent, .refusedBeforeClaim: attempts.finish(attempt, release: true)
            default: attempts.finish(attempt)
            }
            guard !Task.isCancelled || stage == .sealing else { return }
            switch outcome {
            case .ready: show(.ready)
            case .passkeyLeft:
                readyFailure = .passkeyLeft
                show(.ready)
            case .notSent, .refusedBeforeClaim:
                readyFailure = .seal
                show(.ready)
            case .again: show(.again)
            case .expired: show(.expired)
            case .noPRF: show(.noPRF)
            case .cannotMakeFile, .refused: show(.failed)
            case .file(let exported):
                export = exported
                show(.file)
            }
        }
        operation = task
        return task
    }

    @discardableResult
    func decline() -> Task<Void, Never>? {
        guard operation == nil, stage == .ready, canDecline(record) else { return nil }
        let send = flow(record).decline
        show(.declining)
        let task = Task { [weak self] in
            let answer = await send()
            self?.operation = nil
            guard !Task.isCancelled else { return }
            switch answer {
            case .expired: self?.show(.expired)
            case .settled: self?.close()
            case .unconfirmed:
                self?.readyFailure = .decline
                self?.show(.ready)
            }
        }
        operation = task
        return task
    }

    func save() {
        guard !exporting, let export, let page = presenter(), page.presentedViewController == nil else { return }
        exporting = true
        do {
            picker = try exporter(export, page) { [weak self] saved in self?.exportFinished(saved: saved) }
        } catch {
            exportFinished(saved: false)
        }
    }

    private func exportFinished(saved: Bool) {
        guard exporting else { return }
        exporting = false
        picker = nil
        if saved { removeExport() }
        show(saved ? .saved : .notSaved)
    }

    private func removeExport() {
        export = nil
        lockPage(false)
    }

    private func lockPage(_ locked: Bool) {
        let page = presenter()
        page?.isModalInPresentation = locked
        page?.navigationController?.isModalInPresentation = locked
    }

    private func show(_ stage: Stage) {
        let wasLocked = self.stage == .sealing || self.stage == .again
        self.stage = stage
        if wasLocked || stage == .sealing || stage == .again {
            lockPage(stage == .sealing || (stage == .again && retryAvailable) || hasUnsavedFile)
        }
        refreshContent()
    }
}
