import AVFoundation
import Observation
import UIKit

/// Owns camera containment and maps each ceremony step to the sheet it needs.
final class QRPairingController: UIViewController {
    enum Route: Equatable {
        case scanner(CameraAccess, missing: Bool)
        case ceremony(QRPairingModel.Step)
    }

    let model: QRPairingModel
    #if DEBUG
    private var hasFixtureCamera = false
    private var fixturePreview = false
    private var fixtureCapture: ((Bool) -> Void)?
    #endif
    private var camera: CameraAccess
    /// A code that the person has scanned or copied already. The page starts with it and needs the camera only for another one.
    var given: String?
    private var cameraMissing = false
    private var phoneFingerprint: String?
    private var scanner: QRCodeScannerController?
    private var cameraTask: Task<Void, Never>?
    private var scanToken: Int?
    private var visible = false
    private var sceneActive = false
    private var pasteGeneration = 0
    private var previous: RenderState?
    private var tracking = false
    private var sheet: UIView?
    private var chrome: UIView?
    private let scroll = UIScrollView()
    private(set) var viewsConfigured = 0
    private(set) var route: Route?

    private struct RenderState: Equatable {
        let route: Route
        let safe: CGRect
        let size: UIContentSizeCategory
        let fingerprint: String?
    }

    init(model: QRPairingModel) {
        self.model = model
        camera = CameraAccess.current
        super.init(nibName: nil, bundle: nil)
    }

    #if DEBUG
    convenience init(model: QRPairingModel, fixtureCamera: CameraAccess?, fixturePreview: Bool = false,
                     fixtureCapture: ((Bool) -> Void)? = nil) {
        self.init(model: model)
        self.fixturePreview = fixturePreview
        self.fixtureCapture = fixtureCapture
        if let fixtureCamera {
            hasFixtureCamera = true
            camera = fixtureCamera
            phoneFingerprint = "aa:bb:cc:dd"
        }
    }
    #endif

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.18, alpha: 1)
        view.addSubview(scroll)
        scroll.contentInsetAdjustmentBehavior = .never
        pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneActivationChanged(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneActivationChanged(_:)), name: UIScene.willDeactivateNotification, object: nil)
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: UIView, _) in view.setNeedsLayout() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        updateSceneActivity()
        #if DEBUG
        guard !hasFixtureCamera else { return }
        #endif
        cameraTask = Task { [weak self] in
            let fingerprint = await QRPairingModel.phoneFingerprint()
            guard let self, !Task.isCancelled else { return }
            phoneFingerprint = fingerprint
            await askForCamera()
        }
    }

    private func askForCamera() async {
        if camera == .notAsked, given == nil, model.step == .scanning { camera = await CameraAccess.request() }
        if !Task.isCancelled { view.setNeedsLayout() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateSceneActivity()
        if let code = given {
            given = nil
            model.startScan(code)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        pasteGeneration += 1
        updateCapture()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        cameraTask?.cancel()
        cameraTask = nil
        model.cancel()
    }

    @objc private func sceneActivationChanged(_ notification: Notification) {
        guard let scene = viewIfLoaded?.window?.windowScene, notification.object as? UIScene === scene else { return }
        sceneActive = notification.name == UIScene.didActivateNotification
        if !sceneActive { pasteGeneration += 1 }
        updateCapture()
    }

    private func updateSceneActivity() {
        sceneActive = view.window?.windowScene?.activationState == .foregroundActive
        updateCapture()
    }

    private func updateCapture() {
        scanner?.setRunning(visible && sceneActive && model.step == .scanning && given == nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        refresh()
    }

    func refresh() {
        let route: Route
        if tracking {
            route = currentRoute()
        } else {
            tracking = true
            route = withObservationTracking {
                currentRoute()
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    tracking = false
                    view.setNeedsLayout()
                }
            }
        }
        self.route = route
        if isModalInPresentation != model.isSaving { isModalInPresentation = model.isSaving }
        updateScanner(route)
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let size = traitCollection.preferredContentSizeCategory
        let state = RenderState(route: route, safe: safe, size: size, fingerprint: phoneFingerprint)
        guard safe.width > 64, previous != state else { return }
        previous = state
        viewsConfigured += 1
        if route == .ceremony(.cancelled) {
            chrome?.removeFromSuperview()
            chrome = nil
            sheet?.removeFromSuperview()
            sheet = nil
            view.backgroundColor = .systemBackground
            view.accessibilityElements = []
            return
        }
        let barHeight = PaperPageTopBar.height(category: size)
        let top = safe.minY + barHeight
        let outer = safe.insetBy(dx: 16, dy: 0)
        let sheetBox = content(route, width: outer.width, category: size)
        let height = min(sheetBox.size.height, max(1, safe.maxY - 16 - top - 8))
        scroll.setFrameKeepingBounce(CGRect(x: outer.minX, y: safe.maxY - 16 - height, width: outer.width, height: height))
        scroll.contentSize = sheetBox.size
        scroll.isScrollEnabled = sheetBox.size.height > height
        sheet?.removeFromSuperview()
        let surface = sheetBox.make()
        surface.frame = CGRect(origin: .zero, size: sheetBox.size)
        if route == .scanner(.denied, missing: false), let card = surface as? PaperSurface,
           let rows = card.content.accessibilityElements?.first as? UIView {
            orderPairingAccessibility(in: rows) { firstPairingLabel(in: $0) == String(localized: .Pairing.cameraOpenSettings) ? 1 : 0 }
        }
        scroll.addSubview(surface)
        sheet = surface

        chrome?.removeFromSuperview()
        let container = UIView(frame: CGRect(x: 0, y: 0, width: view.bounds.width, height: top))
        container.backgroundColor = PaperPalette.paper
        let bar = PaperPageTopBar(title: proofTitle ? String(localized: .Pairing.proveThisApp) : String(localized: .Pairing.addComputer)) {}
        bar.frame = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: barHeight)
        bar.backIsHidden = true
        bar.subviews.compactMap { $0 as? UILabel }.first?.accessibilityTraits = .header
        container.addSubview(bar)
        let line = MenuFurnitureLayout.rule(view.bounds.width)
        let edge = line.make()
        edge.frame = CGRect(x: 0, y: top - line.size.height, width: view.bounds.width, height: line.size.height)
        container.addSubview(edge)
        let title = finished ? String(localized: .Pairing.doneCommand) : String(localized: .Pairing.cancel)
        let style = PaperButton.Style(kind: .quiet, compact: true)
        let buttonCategory = size.isAccessibilityCategory ? UIContentSizeCategory.extraExtraExtraLarge : size
        let buttonSize = PaperButton.size(for: title, width: safe.width / 3, category: buttonCategory, style: style)
        let close = PaperButton(title, style: style) { [weak self] in self?.close() }
        close.traitOverrides.preferredContentSizeCategory = buttonCategory
        close.largeContentTitle = title
        close.showsLargeContentViewer = size.isAccessibilityCategory
        close.isEnabled = !model.isSaving
        close.frame = CGRect(x: outer.minX, y: safe.minY + 4 + (44 - buttonSize.height) / 2,
                             width: buttonSize.width, height: buttonSize.height)
        container.addSubview(close)
        container.addInteraction(UILargeContentViewerInteraction())
        container.accessibilityElements = [close, bar]
        view.addSubview(container)
        chrome = container
        view.accessibilityElements = [scroll, container]
    }

    private func currentRoute() -> Route {
        _ = model.scanToken
        guard given == nil else { return .ceremony(.checking) }
        return model.step == .scanning ? .scanner(camera, missing: cameraMissing) : .ceremony(model.step)
    }

    private func updateScanner(_ route: Route) {
        #if DEBUG
        if fixturePreview {
            view.backgroundColor = UIColor(white: 0.18, alpha: 1)
            return
        }
        #endif
        let showPreview = route == .scanner(.allowed, missing: false)
        if showPreview {
            if scanner == nil {
                let camera = QRCodeScannerController()
                #if DEBUG
                camera.fixtureCapture = fixtureCapture
                #endif
                camera.onCode = { [weak model] text in model?.startScan(text) }
                camera.onUnavailable = { [weak self] in
                    self?.cameraMissing = true
                    self?.view.setNeedsLayout()
                }
                scanner = camera
                addChild(camera)
                let preview = camera.view!
                preview.accessibilityElementsHidden = true
                preview.frame = view.bounds
                preview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                if visible { camera.beginAppearanceTransition(true, animated: false) }
                view.insertSubview(preview, at: 0)
                if visible { camera.endAppearanceTransition() }
                camera.didMove(toParent: self)
            }
            if scanToken != model.scanToken { scanner?.resume(); scanToken = model.scanToken }
            updateCapture()
        } else if let scanner {
            scanner.setRunning(false)
            scanner.willMove(toParent: nil)
            if visible { scanner.beginAppearanceTransition(false, animated: false) }
            scanner.view.removeFromSuperview()
            if visible { scanner.endAppearanceTransition() }
            scanner.removeFromParent()
            self.scanner = nil
        }
    }

    private var finished: Bool {
        switch model.step { case .paired, .proved, .cannotProve: true; default: false }
    }

    private var proofTitle: Bool {
        switch model.step {
        case .prove, .cannotProve, .proved, .proofDeclined: true
        case let .dialing(computer), let .words(computer, _): computer.proving
        default: false
        }
    }

    private func close() {
        guard !model.isSaving else { return }
        model.cancel()
        dismiss(animated: true)
    }

    private func accept(_ token: UUID) {
        model.confirmAccepted(token: token)
        isModalInPresentation = model.isSaving
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard visible, sceneActive, model.step == .scanning,
              let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
        let token = model.scanToken
        let generation = pasteGeneration
        _ = provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
            guard let text = object as? String else { return }
            Task { @MainActor [weak self] in
                guard let self, visible, sceneActive, pasteGeneration == generation, model.scanToken == token else { return }
                await model.scanned(text)
            }
        }
    }

    private func pasteButton(_ menu: PairingPaperMenu) -> MenuBox {
        let title = String(localized: .Pairing.pasteCode)
        let style = PaperButton.Style(kind: .quiet)
        let height = PaperButton.height(for: title, width: menu.width, category: menu.category, style: style)
        let size = CGSize(width: menu.width, height: height)
        return MenuBox(size: size) { [weak self] in
            let config = UIPasteControl.Configuration()
            config.baseForegroundColor = PaperPalette.ink
            config.baseBackgroundColor = PaperPalette.card
            config.cornerStyle = .capsule
            config.displayMode = .labelOnly
            let paste = UIPasteControl(configuration: config)
            paste.target = self
            paste.accessibilityLabel = title
            guard let border = style.border else { return paste }
            // Inset the system control so the capsule border never covers its drawing or touch target.
            let width = border.width
            let insets = UIEdgeInsets(top: width, left: width, bottom: width, right: width)
            return PaperSurface(style: .init(radius: min(size.width, size.height) / 2,
                fill: .clear, border: border, shadow: nil), content: paste, insets: insets)
        }
    }
}

private extension QRPairingController {
    func content(_ route: Route, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let menu = PairingPaperMenu(width: width - 32, category: category)
        let boxes: [MenuBox]
        switch route {
        case let .scanner(camera, missing): boxes = scanContent(camera, missing: missing, menu: menu)
        case let .ceremony(step): boxes = ceremonyContent(step, menu: menu)
        }
        guard !boxes.isEmpty else { return .empty(0) }
        return .column(boxes, gap: PairingPaperMenu.gap, width: menu.width)
            .inset(x: 16, top: 16, bottom: 16, width: width).card(.warm(radius: 20))
    }

    func scanContent(_ camera: CameraAccess, missing: Bool, menu: PairingPaperMenu) -> [MenuBox] {
        let instructions = menu.command(PairingCommand.instructions, width: menu.width)
        let paste = pasteButton(menu)
        if camera == .denied {
            let settings = menu.button(String(localized: .Pairing.cameraOpenSettings), .primary) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }.inset(top: 10)
            return [menu.body(String(localized: .Pairing.scanCameraDenied), width: menu.width),
                    instructions, settings, paste]
        } else if missing {
            return [menu.body(String(localized: .Pairing.scanNoCameraHere), width: menu.width), instructions, paste]
        } else if camera == .allowed {
            return [instructions, paste]
        }
        return [menu.working(String(localized: .Pairing.scanAsking), width: menu.width), instructions, paste]
    }

    func ceremonyContent(_ step: QRPairingModel.Step, menu: PairingPaperMenu) -> [MenuBox] {
        func text(_ copy: String) -> MenuBox { menu.body(copy, width: menu.width) }
        func heading(_ copy: String) -> MenuBox {
            .text(copy, menu.scaled(MenuFurnitureLayout.rounded(20, .semibold), .title3), PaperPalette.ink, width: menu.width)
        }
        func scanAgain(_ kind: PaperButton.Kind = .primary, _ title: String = String(localized: .Pairing.scanAgain)) -> MenuBox {
            menu.button(title, kind) { [weak self] in
                self?.model.scanAgain()
                Task { await self?.askForCamera() }
            }.inset(top: kind == .primary ? 10 : 0)
        }
        switch step {
        case .scanning, .cancelled:
            return []
        case .checking:
            return [menu.working(String(localized: .Pairing.scanChecking), width: menu.width)]
        case let .dialing(code):
            return [menu.working(String(localized: .Pairing.pairingConnectingTo(computer: code.computerName)), width: menu.width)]
        case .saving:
            return [menu.working(String(localized: .Pairing.savingComputer), width: menu.width)]
        case let .refused(copy), let .failed(copy):
            return [menu.card([menu.status(copy, symbol: "exclamationmark.triangle", color: PaperPalette.brick)]), scanAgain()]
        case let .sameName(code):
            return [text(String(localized: .Pairing.sameNameText(computer: code.computerName))),
                    menu.button(String(localized: .Pairing.pairItToo), .primary) { [weak model] in Task { await model?.pairAnyway() } }.inset(top: 10), scanAgain(.quiet)]
        case let .words(code, words):
            return wordContent(code, words: words, waiting: true, menu: menu)
        case let .confirming(code, words):
            return wordContent(code, words: words, waiting: false, menu: menu)
        case let .paired(code):
            return [text(String(localized: .Pairing.scanPaired(computer: code.computerName)))]
        case let .prove(code):
            return [heading(QRPairingModel.proveTitle(code.computerName)), text(QRPairingModel.proveExplanation(code.computerName)),
                    menu.button(String(localized: .Pairing.continueProving), .primary) { [weak model] in Task { await model?.proveApp() } }.inset(top: 10), scanAgain(.quiet)]
        case let .cannotProve(code):
            return [heading(QRPairingModel.cannotProveTitle), proofCopy(QRPairingModel.cannotProveExplanation(code.computerName), menu: menu)]
        case let .proved(code):
            return [heading(QRPairingModel.provedTitle(code.computerName)), text(QRPairingModel.provedExplanation)]
        case let .proofDeclined(code):
            return [heading(QRPairingModel.notRecordedTitle(code.computerName)),
                    proofCopy(QRPairingModel.notRecordedHint(code.computerName, fingerprint: phoneFingerprint), menu: menu), scanAgain(.primary, String(localized: .Pairing.tryAgain))]
        }
    }

    func proofCopy(_ text: String, menu: PairingPaperMenu) -> MenuBox {
        let pieces = text.components(separatedBy: "`")
        let commands = pieces.enumerated().compactMap { $0.offset.isMultiple(of: 2) ? nil : $0.element }
        return legacyTrustText(pieces.joined(), font: menu.bodyFont, color: PaperPalette.ink, width: menu.width,
                               commands: commands, codeFont: PaperText.font(.subheadline, category: menu.category, design: .monospaced),
                               selectable: true)
    }

    func wordContent(_ code: QRPairingModel.Computer, words: [String], waiting: Bool, menu: PairingPaperMenu) -> [MenuBox] {
        let width = (menu.inner - PairingPaperMenu.gap) / 2
        let font = menu.scaled(MenuFurnitureLayout.rounded(20, .semibold), .title3)
        func cell(_ index: Int) -> MenuBox {
            let word = words[index]
            return .column([menu.meta("\(index + 1)", width: width), .text(word, font, PaperPalette.ink, width: width)],
                           gap: PairingPaperMenu.detailGap, width: width)
        }
        let rows = stride(from: 0, to: words.count, by: 2).map { start in
            menu.row(.line((start..<min(start + 2, words.count)).map(cell), gap: PairingPaperMenu.gap))
        }
        var boxes = [menu.body(String(localized: .Pairing.typeWords(computer: code.computerName)), width: menu.width),
                     menu.card(rows).combined(String(localized: .Pairing.wordsSpoken(words: words.joined(separator: ", "))))]
        if waiting {
            var status = [menu.row(menu.working(String(localized: .Pairing.pairingWaiting(computer: code.computerName))))]
            if !code.proving {
                status.append(menu.status(String(localized: .Pairing.wrongComputerWarning(computer: code.computerName)),
                                          symbol: "exclamationmark.triangle", color: PaperPalette.warning))
            }
            boxes.append(menu.card(status))
        } else {
            boxes += [menu.body(String(localized: .Pairing.didItAccept(computer: code.computerName)), width: menu.width),
                       menu.button(String(localized: .Pairing.itAccepted), .primary) { [weak self] in self?.accept(code.token) }.inset(top: 10),
                      menu.button(String(localized: .Pairing.itDidNotAccept), .danger) { [weak model] in model?.confirmNotAccepted(token: code.token) }]
        }
        return boxes
    }
}

/// Whether the app may use the camera.
enum CameraAccess: Equatable {
    case notAsked, allowed, denied

    static var current: CameraAccess {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    static func request() async -> CameraAccess {
        #if DEBUG
        // iOS's question covers the app until somebody answers it. In a test
        // run nobody does, and every later test finds an inactive app.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return current }
        #endif
        return await AVCaptureDevice.requestAccess(for: .video) ? .allowed : .denied
    }
}
