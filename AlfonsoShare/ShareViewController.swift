import Intents
import SubcFed
import UIKit

/// The share extension's entry point: iOS creates it when the person picks
/// Alfonso in another app's share sheet.
///
/// It reads what was shared and shows the Send to page. Send records each
/// picked target's share, sends each computer's shares over one short-lived
/// share session of its own (`ShareSender`), and shows under each target
/// what became of its share. A share that provably never ran is handed to
/// the app's inbox, and the app is signalled to send it.
final class ShareViewController: UIViewController {
    private var started = false

    override func loadView() {
        view = ShareAppearanceView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        _ = ConnectionLog.share
        view.backgroundColor = PaperPalette.paper
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        AppearancePreference.shared.reload()
        guard !started else { return }
        started = true
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        Task { @MainActor in
            let content = await SharedContent.load(from: items)
            show(content)
        }
    }

    private func show(_ content: SharedContent) {
        let root = ShareFolder.root()
        let model = ShareSheetModel(content: content, root: root,
                                    intent: extensionContext?.intent as? INSendMessageIntent)
        let pictures = NotificationPicture.folder()
        let page = SharePickerController(
            model: model,
            picture: { agentID in
                guard let pictures else { return nil }
                return UIImage(contentsOfFile: pictures
                    .appendingPathComponent(NotificationPicture.fileName(agentID: agentID)).path)
            },
            onCancel: { [weak self] in self?.cancel(model) },
            onSend: { [weak self] in self?.send(model, root: root) },
            onDone: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) })
        let navigation = page.inNavigationController()
        addChild(navigation)
        navigation.view.frame = view.bounds
        navigation.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(navigation.view)
        navigation.didMove(toParent: self)
    }

    /// Records every picked target's share, then sends them and shows each
    /// one's result. When any share can't be recorded the sheet stays open
    /// and says so, with nothing sent: sending a share that isn't recorded
    /// could lose it without a word.
    private func send(_ model: ShareSheetModel, root: URL?) {
        guard model.canSend else { return }
        model.sendingStarted()
        Task { @MainActor in
            let shares = await model.plannedSharesOffMain()
            guard model.isSending else { return }
            await sendRecorded(shares, model: model, root: root)
        }
    }

    private func sendRecorded(_ shares: [(target: String, item: ShareInboxItem)], model: ShareSheetModel, root: URL?) async {
        let caller = model.caller
        guard !shares.isEmpty, let root,
              let sender = Self.sender(root: root, targets: model.targets),
              let pending = try? await ShareStoreWork.runThrowing({ try sender.record(shares.map(\.item), caller: caller) })
        else {
            model.discardStagingAttachments()
            model.sendingFailed()
            let alert = UIAlertController(
                title: String(localized: .AlfonsoShare.shareNotSavedTitle),
                message: String(localized: .AlfonsoShare.shareNotSaved),
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: .AlfonsoShare.shareNotSavedOk), style: .default))
            present(alert, animated: true)
            return
        }
        model.donateRecordedShares(shares)
        model.rememberPicked()
        let results = await sender.send(pending)
        model.finish(shares, results: results)
        // The app resumes uploads, sends inbox hand-offs and lists shares
        // whose ordinary share-session outcome could not be confirmed.
        if results.values.contains(where: { $0 == .willSend || $0 == .mayHaveArrived }) { ShareInboxSignal.post() }
        ConnectionLog.share.flush()
    }

    /// The share sender for the App Group folder, sending through SubcFed's
    /// share client with the phone's own key, which the app's keychain group
    /// holds. The extension opens no transport state store of its own.
    private static func sender(root: URL, targets: ShareTargets?) -> ShareSender? {
        let names = (targets?.agents.map { ($0.computer, $0.computerName) } ?? [])
            + (targets?.rooms.map { ($0.computer, $0.computerName) } ?? [])
        return ShareSender.live(root: root, connectionLog: .share,
                                computerNames: Dictionary(names, uniquingKeysWith: { first, _ in first }))
    }

    private func cancel(_ model: ShareSheetModel) {
        if model.isSending { model.sendingFailed() }
        else { model.discardStagingAttachments() }
        ConnectionLog.share.flush()
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }
}

private final class ShareAppearanceView: UIView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window else { return }
        let appearance = AppearancePreference.shared
        appearance.reload()
        appearance.followWindows { [weak scene = window.windowScene] in scene?.windows ?? [] }
        appearance.track(window)
    }
}
