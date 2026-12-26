#if DEBUG
import OSLog
import UIKit

/// Opt-in simulator fixture; it never uses a paired computer or stored rooms.
@MainActor
enum RoomProfileFixture {
    static let launchArgument = "-room-profile-fixture"

    static func makeController() -> UINavigationController {
        UINavigationController(rootViewController: RoomProfileDriver())
    }

}

@MainActor
final class RoomProfileDriver: UIViewController {
    private let client = RoomProfileClient()
    private lazy var model = RoomsViewModel(client: client, creatures: Self.creatures())
    private let meter = RoomProfileMeter()
    private weak var screen: RoomScreenController?
    private weak var scroll: UIScrollView?
    private var drawProbe: CADisplayLink?
    private var drawDeadline: CFTimeInterval = 0
    private var probeStarted: CFTimeInterval = 0
    private var lastDrawnHeight: CGFloat = 0
    private var expectedHead = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let ready = UILabel()
        ready.text = "Preparing the profile room…"
        ready.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(ready)
        NSLayoutConstraint.activate([
            ready.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            ready.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        Task {
            await model.openRoom(RoomProfileClient.roomID)
            let postCount = model.events.filter { $0.beat == .post }.count
            guard postCount >= 200 else {
                ready.text = "Fixture read returned only \(postCount) posts."
                return
            }
            ready.text = "Profiling \(postCount) fixture posts"
            try? await Task.sleep(for: .seconds(12))
            open()
            await waitForDraw()
            if ProcessInfo.processInfo.arguments.contains("-room-profile-render") { return }
            try? await Task.sleep(for: .seconds(3))
            await scrollThroughHeldPosts()
            try? await Task.sleep(for: .seconds(3))
            await jumpToNewest()
            try? await Task.sleep(for: .seconds(3))
            await arrive()
            try? await Task.sleep(for: .seconds(3))
            await reopen()
        }
    }

    private static func creatures() -> AgentCreatureDirectory {
        let directory = AgentCreatureDirectory()
        func face(_ color: UIColor) -> UIImage {
            let size = CGSize(width: 30, height: 30)
            return UIGraphicsImageRenderer(size: size).image { context in
                color.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                UIColor.white.withAlphaComponent(0.85).setFill()
                UIBezierPath(ovalIn: CGRect(x: 8, y: 8, width: 14, height: 14)).fill()
            }
        }
        directory.update([
            .init(agentID: "profile-saffron", name: "Saffron", harness: "sample", session: "saffron", creature: face(.systemOrange)),
            .init(agentID: "profile-birch", name: "Birch", harness: "sample", session: "birch", creature: face(.systemTeal)),
        ])
        return directory
    }

    private func open(phase: String = "open") {
        guard let navigationController else { return }
        let next = RoomScreenController(model: model, roomId: RoomProfileClient.roomID)
        next.title = "Profile room"
        screen = next
        scroll = nil
        lastDrawnHeight = 0
        expectedHead = Int(model.events.last?.seq ?? 0)
        meter.start(phase)
        probeForDraw()
        let started = CACurrentMediaTime()
        navigationController.pushViewController(next, animated: true)
        meter.recordPush(milliseconds: (CACurrentMediaTime() - started) * 1_000)
    }

    private func reopen() async {
        guard let navigationController else { return }
        navigationController.popViewController(animated: true)
        try? await Task.sleep(for: .seconds(2))
        guard navigationController.topViewController === self else { return }
        await client.reset()
        await model.openRoom(RoomProfileClient.roomID)
        open(phase: "warm open")
        await waitForDraw()
    }

    private func waitForDraw() async {
        while drawProbe != nil { try? await Task.sleep(for: .milliseconds(32)) }
    }

    private func scrollThroughHeldPosts() async {
        guard let scroll else { return }
        meter.start("scroll")
        // Tell the transcript a reader is scrolling during each step. When
        // the older boundary comes into view, it waits for the step to end
        // before adding held posts, as it would during a drag.
        var lastHeight = scroll.contentSize.height
        var idleAtTop = 0
        for _ in 0..<125 {
            meter.beginScrollStep()
            let top = -scroll.adjustedContentInset.top
            let step = max(1, scroll.bounds.height - scroll.adjustedContentInset.bottom - 70)
            scroll.delegate?.scrollViewWillBeginDragging?(scroll)
            scroll.setContentOffset(CGPoint(x: 0, y: max(top, scroll.contentOffset.y - step)), animated: false)
            try? await Task.sleep(for: .milliseconds(90))
            scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
            try? await Task.sleep(for: .milliseconds(90))
            let height = scroll.contentSize.height
            meter.finishedScrollStep(grew: height > lastHeight + 1)
            if height > lastHeight + 1 {
                meter.event("Older held posts drawn")
                idleAtTop = 0
            } else if scroll.contentOffset.y <= top + 1 {
                idleAtTop += 1
                if idleAtTop == 8 { break }
            } else {
                idleAtTop = 0
            }
            lastHeight = height
        }
        meter.finish()
    }

    private func jumpToNewest() async {
        guard let view = screen?.viewIfLoaded,
              let button = Self.jumpButton(in: view) else { return }
        meter.event("Jump to newest")
        button.sendActions(for: .touchUpInside)
    }

    private static func jumpButton(in view: UIView) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityLabel == "Jump to newest post" {
            return button
        }
        return view.subviews.lazy.compactMap(jumpButton).first
    }

    private func arrive() async {
        await client.appendPost()
        lastDrawnHeight = scroll?.contentSize.height ?? 0
        expectedHead = Int(model.events.last?.seq ?? 0) + 1
        meter.start("arrival")
        probeForDraw()
        await model.refreshOpenRoom()
        await waitForDraw()
    }

    private func probeForDraw() {
        drawProbe?.invalidate()
        probeStarted = CACurrentMediaTime()
        drawDeadline = probeStarted + 5
        let link = CADisplayLink(target: self, selector: #selector(checkDraw))
        link.preferredFrameRateRange = AppFrameRate.standard
        drawProbe = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func checkDraw() {
        let now = CACurrentMediaTime()
        if scroll == nil, let view = screen?.viewIfLoaded { scroll = Self.transcript(in: view) }
        let geometryReady = if let scroll {
            scroll.contentSize.height > 0 && scroll.contentSize.height != lastDrawnHeight
                && scroll.contentOffset.y + scroll.bounds.height - scroll.adjustedContentInset.bottom
                    >= scroll.contentSize.height - 11
        } else { false }
        let drawn = geometryReady && model.events.last?.seq == UInt64(expectedHead)
            && (scroll.map(Self.hasVisibleChip(in:)) ?? false)
        guard drawn || now >= drawDeadline else { return }
        drawProbe?.invalidate()
        drawProbe = nil
        precondition(drawn, "The room profile fixture never displayed a rasterized mention chip at the newest end")
        meter.finish(drawnMilliseconds: drawn ? (now - probeStarted) * 1_000 : nil)
    }

    private static func transcript(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, !(scroll is UITextView), scroll.contentSize.height > 1_000 {
            return scroll
        }
        return view.subviews.lazy.compactMap(transcript).first
    }

    private static func hasVisibleChip(in scroll: UIScrollView) -> Bool {
        let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
        func containsChip(_ view: UIView) -> Bool {
            if let prose = view as? UITextView, let text = prose.attributedText,
               prose.convert(prose.bounds, to: scroll).intersects(viewport) {
                var hasChip = false
                text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, stop in
                    if (value as? NSTextAttachment)?.image != nil,
                       (text.attribute(.link, at: range.location, effectiveRange: nil) as? URL)?.scheme == "cortexkit-mention-agent" {
                        hasChip = true
                        stop.pointee = true
                    }
                }
                return hasChip
            }
            return view.subviews.contains(where: containsChip)
        }
        return containsChip(scroll)
    }
}

/// Measures time the main run loop spends awake. It does not treat input idle
/// time or fixture I/O as a stall; Time Profiler identifies the work inside a turn.
@MainActor
final class RoomProfileMeter {
    private let log = Logger(subsystem: "io.cortexkit.alfonso", category: "RoomProfile")
    private let signpost = OSLog(subsystem: "io.cortexkit.alfonso", category: .pointsOfInterest)
    private var observer: CFRunLoopObserver?
    private var phase: String?
    private var turnStart: CFTimeInterval?
    private var worst: CFTimeInterval = 0
    private var turns = 0
    private var stepWorst: CFTimeInterval = 0
    private var ordinaryScrollWorst: CFTimeInterval = 0
    private var growthWorst: CFTimeInterval = 0
    private var growthCount = 0

    func event(_ name: String) {
        os_signpost(.event, log: signpost, name: "Room profile step", "%{public}s", name)
    }

    func recordPush(milliseconds: Double) {
        log.notice("room profile navigation push: \(milliseconds) ms on the main thread")
    }

    func start(_ phase: String) {
        if self.phase != nil { finish() }
        self.phase = phase
        worst = 0
        turns = 0
        ordinaryScrollWorst = 0
        growthWorst = 0
        growthCount = 0
        turnStart = CACurrentMediaTime()
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                if activity == .afterWaiting {
                    self.turnStart = CACurrentMediaTime()
                } else {
                    self.stopTurn()
                }
            }
        }
        self.observer = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        event("Start \(phase)")
        log.notice("room profile started: \(phase, privacy: .public)")
    }

    private func stopTurn() {
        guard let turnStart else { return }
        let elapsed = CACurrentMediaTime() - turnStart
        worst = max(worst, elapsed)
        stepWorst = max(stepWorst, elapsed)
        turns += 1
        self.turnStart = nil
    }

    func beginScrollStep() { stepWorst = 0 }

    func finishedScrollStep(grew: Bool) {
        if grew {
            growthWorst = max(growthWorst, stepWorst)
            growthCount += 1
        } else {
            ordinaryScrollWorst = max(ordinaryScrollWorst, stepWorst)
        }
    }

    func finish(drawnMilliseconds: Double? = nil) {
        guard let phase else { return }
        stopTurn()
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
        self.phase = nil
        let drawn = drawnMilliseconds.map { String(format: "%.2f", $0) } ?? "not recorded"
        event("Finish \(phase)")
        log.notice("room profile \(phase, privacy: .public): max main turn \(self.worst * 1_000) ms over \(self.turns) turns; newest visible \(drawn, privacy: .public) ms")
        if phase == "scroll" {
            log.notice("room profile scroll split: ordinary \(self.ordinaryScrollWorst * 1_000) ms; older posts \(self.growthWorst * 1_000) ms across \(self.growthCount) growth steps")
        }
    }
}

actor RoomProfileClient: ManagementClient {
    static let roomID = "room_profile_sample"
    static let firstPageSize = 240
    private let firstAuthor = ["kind": "member", "harness": "sample", "sessionId": "saffron"]
    private let secondAuthor = ["kind": "member", "harness": "sample", "sessionId": "birch"]
    private var head = RoomProfileClient.firstPageSize

    func appendPost() { head += 1 }

    func reset() { head = Self.firstPageSize }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "rooms.read_for_user":
            let since = (params["sinceSeq"] as? NSNumber)?.intValue ?? 0
            let sample = since < head ? (since + 1...head).map(event) : []
            return try JSONSerialization.data(withJSONObject: [
                "snapshot": [
                    "room": ["roomId": Self.roomID, "title": "Profile room", "mode": "channel", "state": "active"],
                    "members": [
                        ["identity": ["harness": "sample", "sessionId": "saffron"], "displayName": "Saffron", "role": "agent"],
                        ["identity": ["harness": "sample", "sessionId": "birch"], "displayName": "Birch", "role": "agent"],
                    ],
                    "headSeq": head,
                ],
                "events": sample, "servedSeq": head, "canPost": true, "canAck": false,
            ])
        case "rooms.mark_read_for_user":
            return Data("{}".utf8)
        default:
            throw ManagementCallError(message: "Not served by the room profile fixture")
        }
    }

    private func event(_ seq: Int) -> [String: Any] {
        let timestamp = 1_795_610_000_000 + seq * 43_000
        if seq.isMultiple(of: 12) {
            return ["seq": seq, "kind": "signal", "author": secondAuthor, "createdAt": timestamp,
                    "body": ["beatSeq": seq - 1, "kind": "ACK", "note": "Checked the sample."]]
        }
        let paragraph = "@Saffron and @Birch compared the measurements from the sample. The first row stays with its note, even when the next group moves."
        let text = seq % 4 == 1 ? Array(repeating: paragraph, count: 7).joined(separator: "\n\n")
            : "**Sample \(seq)** — \(paragraph)"
        var body: [String: Any] = ["text": text]
        if seq >= 7 && seq % 6 == 5 { body["replyToSeq"] = seq - 4 }
        return ["seq": seq, "kind": "post", "author": seq % 7 < 3 ? firstAuthor : secondAuthor,
                "createdAt": timestamp, "body": body]
    }
}
#endif
