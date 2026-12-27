import Synchronization
import UIKit

@MainActor
struct DiagnosticsConnectionLogAccess {
    let build: () async -> ConnectionReport
    let prepareShare: (ConnectionReport) async throws -> ConnectionReport.ShareFile?
    /// Makes the system's share sheet for a file. The sheet calls the closure
    /// once, with whether sharing failed. A sheet that is dismissed without
    /// that call releases the closure, and the file is deleted then. Tests put
    /// a plain page in its place, because making a real one asks a service of
    /// iOS that can keep a busy simulator waiting for good.
    var makeSheet: (URL, @escaping @Sendable (Bool) -> Void) -> UIViewController = { url, finish in
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, error in finish(error != nil) }
        return sheet
    }
    var present: (UIViewController, UIViewController) -> Void = { $0.present($1, animated: true) }

    static let live = Self(build: { await ConnectionReport.build() }, prepareShare: { try await $0.prepareShare() })
}

struct DiagnosticsConnectionLogSnapshot {
    let report: ConnectionReport
    let id = UUID()
}

final class DiagnosticsConnectionLogPage: DiagnosticsLocalSnapshotPage<DiagnosticsConnectionLogSnapshot> {
    private let access: DiagnosticsConnectionLogAccess
    private let onPreview: (Data) -> Void
    private var preparation: Task<Void, Never>?
    private var shareID: UUID?
    private var shareFailed = false
    private var isVisible = false
    private weak var visibleNavigation: UINavigationController?
    private var appearedInNavigation = false

    init(access: DiagnosticsConnectionLogAccess, onPreview: @escaping (Data) -> Void, onBack: @escaping () -> Void) {
        self.access = access
        self.onPreview = onPreview
        super.init(title: String(localized: .Diagnostics.diagLog), read: {
            DiagnosticsConnectionLogSnapshot(report: await access.build())
        }, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisible = true
        visibleNavigation = navigationController
        appearedInNavigation = visibleNavigation != nil
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if let preparation {
            // A file that arrives after Back cannot be presented by the old page.
            preparation.cancel()
            self.preparation = nil
            shareID = nil
        }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        let heading = menu.card([menu.status(String(localized: .Diagnostics.diagLast),
            detail: String(localized: .Diagnostics.diagNothingSent),
            symbol: "doc.text")])
        var sections = [heading, menu.gap]
        let displayed = snapshot
        switch displayed?.report {
        case let .report(bytes, omittedCount):
            sections += menu.section(String(localized: .Diagnostics.diagIncluded), [
                menu.value(String(localized: .Diagnostics.diagAttempts)),
                menu.value(String(localized: .Diagnostics.diagComputers), String(localized: .Diagnostics.diagNamesHidden)),
                menu.value(String(localized: .Diagnostics.diagNetworks)),
                menu.value(String(localized: .Diagnostics.diagRequests)),
            ])
            sections += [menu.note(String(localized: .Diagnostics.diagNotIncluded))]
            if omittedCount > 0 { sections += [menu.note(omissions(omittedCount))] }
            sections += [menu.gap, menu.card([
                menu.link(String(localized: .Diagnostics.diagPreview), symbol: "doc.plaintext", enabled: !isReading && shareID == nil) { [weak self] in
                    guard let self, let displayed, canUse(displayed) else { return }
                    onPreview(bytes)
                },
                menu.anchoredAction(String(localized: .Diagnostics.diagShare), symbol: "square.and.arrow.up",
                                     enabled: !isReading && shareID == nil) { [weak self] source in
                    guard let displayed else { return }
                    self?.share(displayed, from: source)
                },
            ])]
            if shareFailed { sections += [menu.note(String(localized: .Diagnostics.diagShareFailed))] }
        case .empty:
            sections += [menu.card([menu.value(String(localized: .Diagnostics.diagEmpty))])]
        case let .nothingRecognizable(omittedCount):
            sections += [menu.card([menu.value(String(localized: .Diagnostics.logUnrecognizable), omissions(omittedCount))])]
        case .failed:
            sections += [menu.card([menu.value(String(localized: .Diagnostics.diagFailed))])]
        case nil:
            sections += [menu.card([menu.value(DiagnosticsStatus.notChecked.title)])]
        }
        return sections + [menu.gap, menu.card([menu.action(String(localized: .Diagnostics.refreshLog), enabled: !isReading && shareID == nil) { [weak self] in
            guard let self, acceptsActions, !isReading, shareID == nil else { return }
            shareFailed = false
            readSnapshot()
        }])]
    }

    private func omissions(_ count: Int) -> String {
        String(localized: .Diagnostics.logOmitted(count: count))
    }

    private var acceptsActions: Bool {
        guard isVisible, viewIfLoaded?.window != nil, presentedViewController == nil,
              !isMovingFromParent, !isBeingDismissed else { return false }
        // After a pop, the controller can still have a window even though its navigationController is nil.
        return !appearedInNavigation || (visibleNavigation?.topViewController === self && visibleNavigation?.isBeingDismissed == false)
    }

    private func canUse(_ displayed: DiagnosticsConnectionLogSnapshot) -> Bool {
        acceptsActions && !isReading && shareID == nil && snapshot?.id == displayed.id
    }

    private func share(_ displayed: DiagnosticsConnectionLogSnapshot, from source: UIView) {
        guard canUse(displayed) else { return }
        let id = UUID()
        shareID = id
        shareFailed = false
        // The menu can recycle its button during the write; anchor to its position in the page.
        let anchor = source.convert(source.bounds, to: view)
        refresh()
        preparation = Task { [weak self, access] in
            let file = try? await access.prepareShare(displayed.report)
            guard let self, !Task.isCancelled, shareID == id else {
                await file?.finish()
                return
            }
            preparation = nil
            guard let file else {
                finishShare(id: id, failed: true)
                return
            }
            guard acceptsActions, snapshot?.id == displayed.id else {
                await file.finish()
                finishShare(id: id, failed: false)
                return
            }
            let lease = DiagnosticsConnectionLogShareLease(file: file) { [weak self] failed in
                self?.finishShare(id: id, failed: failed)
            }
            let sheet = access.makeSheet(file.url) { [lease] failed in lease.finish(failed: failed) }
            if traitCollection.userInterfaceIdiom == .pad {
                sheet.modalPresentationStyle = .popover
                if let popover = sheet.popoverPresentationController {
                    popover.sourceView = view
                    let visibleAnchor = anchor.intersection(view.bounds)
                    popover.sourceRect = visibleAnchor.isEmpty
                        ? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1) : visibleAnchor
                }
            }
            access.present(self, sheet)
        }
    }

    private func finishShare(id: UUID, failed: Bool) {
        guard shareID == id else { return }
        shareID = nil
        shareFailed = failed
        refresh()
    }

    deinit { preparation?.cancel() }
}

/// If the sheet is torn down without a completion callback, deletion belongs to
/// the sheet's last owner, not to whichever page or scene closes first.
private final class DiagnosticsConnectionLogShareLease: Sendable {
    private let file: ConnectionReport.ShareFile
    private let onFinish: @MainActor @Sendable (Bool) -> Void
    private let finished = Mutex(false)

    init(file: ConnectionReport.ShareFile, onFinish: @escaping @MainActor @Sendable (Bool) -> Void) {
        self.file = file
        self.onFinish = onFinish
    }

    func finish(failed: Bool) {
        // Record completion before scheduling deletion so teardown cannot replace its outcome.
        let first = finished.withLock { flag in
            guard !flag else { return false }
            flag = true
            return true
        }
        guard first else { return }
        Task { @MainActor [file, onFinish] in
            await file.finish()
            onFinish(failed)
        }
    }

    deinit { finish(failed: false) }
}
