import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The card of a worker with its buttons, and the question before a stop.
@MainActor @Suite(.serialized)
struct WorkerCardTests {
    private static let names = WorkerControlWords.Names(fonso: "Juniper", computer: "Studio")

    /// The four approved pictures.
    enum Picture: String, CaseIterable {
        case running, paused, question, stepOfPlan = "step-of-plan"

        var status: String { self == .paused ? "paused" : "running" }

        var states: [WorkerComputer.Answer] {
            switch self {
            case .running: [.state("running", ["pause", "cancel"])]
            case .paused: [.state("paused", ["resume", "cancel"], by: "person")]
            case .question: Array(repeating: .state("running", ["pause", "cancel"], loses: (1, true)), count: 2)
            case .stepOfPlan: [.state("running", [], refusal: "campaign_worker")]
            }
        }
    }

    @MainActor
    private final class Shown {
        let card: AgentWorkCard
        let window: UIWindow
        let computer: WorkerComputer
        let clock = WorkerTestClock()
        var spoken: [String] = []
        var transcripts = 0

        init(_ computer: WorkerComputer, hasTranscript: Bool = true, style: UIUserInterfaceStyle = .light,
             category: UIContentSizeCategory = .large) async throws {
            let model = AgentDetailsModel(agentID: "juniper", client: computer)
            await model.refresh()
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = scene.effectiveGeometry.coordinateSpace.bounds
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            weak var weakSelf: Shown?
            card = AgentWorkCard(
                entryID: "wi_one", entryKind: "mason", model: model, tint: .neutral,
                openTranscript: { _ in
                    guard hasTranscript else { return nil }
                    return { weakSelf?.transcripts += 1 }
                },
                names: WorkerCardTests.names, timing: clock.timing, announce: { weakSelf?.spoken.append($0) })
            self.computer = computer
            self.window = window
            weakSelf = self
            let root = UIViewController()
            root.view.backgroundColor = AgentPagePalette.UIColors.paper
            window.rootViewController = root
            window.makeKeyAndVisible()
            root.present(card, animated: false)
            try #require(await WatchTestSupport.eventually { self.card.viewIfLoaded?.window != nil })
        }

        func close() {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
        }

        /// Waits until the computer's answer is drawn.
        func answered() async throws {
            try #require(await WatchTestSupport.eventually { self.card.control?.reading == .answered })
            await WatchTestSupport.settle()
            window.layoutIfNeeded()
        }

        var question: WorkerStopQuestion? { card.presentedViewController as? WorkerStopQuestion }

        private static func controls(in view: UIView) -> [UIControl] {
            guard !view.isHidden else { return [] }
            if let control = view as? UIControl { return [control] }
            return view.subviews.flatMap { controls(in: $0) }
        }

        /// The buttons for the worker and for the transcript, as VoiceOver names them.
        func button(_ label: String, in view: UIView? = nil) -> UIControl? {
            let root: UIView = view ?? card.view
            root.layoutIfNeeded()
            return Self.controls(in: root).first { $0.accessibilityLabel == label }
        }

        /// Where it stands on the card, whatever is scrolled.
        func place(_ label: String) throws -> CGRect {
            let button = try #require(self.button(label), "no button “\(label)”")
            return button.convert(button.bounds, to: card.view)
        }

        func isReady(_ label: String) -> Bool? { button(label).map { !$0.accessibilityTraits.contains(.notEnabled) } }

        func press(_ label: String, in view: UIView? = nil) throws {
            let button = try #require(self.button(label, in: view), "no button “\(label)”")
            if !button.accessibilityTraits.contains(.notEnabled) { button.sendActions(for: .touchUpInside) }
        }

        var texts: [String] { UIKitComparison.visibleTexts(in: card.view) }

        private func find<Found: UIView>(_ type: Found.Type, in view: UIView) -> Found? {
            (view as? Found) ?? view.subviews.lazy.compactMap { self.find(type, in: $0) }.first
        }

        var row: WorkerSmallButtonRow? { find(WorkerSmallButtonRow.self, in: card.view).flatMap { $0.isHidden ? nil : $0 } }
    }

    private static let transcript = "Open live transcript"
    private static let pause = "Pause this mason", resume = "Resume this mason", stop = "Stop this mason"

    private func show(_ picture: Picture, style: UIUserInterfaceStyle = .light) async throws -> Shown {
        let computer = try WorkerComputer(details: WorkerWork.details(status: picture.status), states: picture.states)
        let shown = try await Shown(computer, style: style)
        try await shown.answered()
        if picture == .question {
            try shown.press(Self.stop)
            try #require(await WatchTestSupport.eventually { shown.question?.shown.ready == true })
            try #require(await WatchTestSupport.eventually { shown.question?.isBeingPresented == false })
            shown.question?.view.layoutIfNeeded()
        }
        return shown
    }

    // MARK: The four pictures

    @Test func aRunningWorkerCanBePausedAndStopped() async throws {
        let shown = try await show(.running)
        defer { shown.close() }
        #expect(shown.texts.contains("Running"))
        #expect(shown.isReady(Self.transcript) == true && shown.isReady(Self.pause) == true && shown.isReady(Self.stop) == true)
        let (large, pause, stop) = try (shown.place(Self.transcript), shown.place(Self.pause), shown.place(Self.stop))
        #expect(pause.minY >= large.maxY && pause.minY == stop.minY)
        #expect(abs(pause.width - stop.width) < 0.5 && abs(large.width - (stop.maxX - pause.minX)) < 0.5)
        #expect(abs(pause.height - large.height) < 0.5 && abs(stop.height - large.height) < 0.5, "one height for all")
    }

    @Test func aPausedWorkerCanGoOn() async throws {
        let shown = try await show(.paused)
        defer { shown.close() }
        #expect(shown.texts.contains("Paused by you"))
        #expect(shown.isReady(Self.resume) == true && shown.isReady(Self.stop) == true && shown.button(Self.pause) == nil)
        #expect(shown.texts.contains("Transcript"))
        let (resume, transcript) = try (shown.place(Self.resume), shown.place(Self.transcript))
        #expect(transcript.minY >= resume.maxY)
        try shown.press(Self.transcript)
        #expect(shown.transcripts == 1)
    }

    @Test func theQuestionSaysWhatIsLost() async throws {
        let shown = try await show(.question)
        defer { shown.close() }
        let sheet = try #require(shown.question)
        let texts = UIKitComparison.visibleTexts(in: sheet.view)
        #expect(texts.contains("Stop this mason?"))
        #expect(texts.contains("This is lost: 1 commit that is only in its own copy of the project, and files that aren't committed yet."))
        #expect(texts.contains("Juniper sees that you stopped it, and won't start it again unless you ask."))
        #expect(shown.button("Stop and lose it", in: sheet.view)?.isEnabled == true)
        #expect(await shown.computer.sent.isEmpty)
        try shown.press("Don't stop", in: sheet.view)
        #expect(await WatchTestSupport.eventually { shown.card.presentedViewController == nil })
        #expect(shown.card.control?.view.question == nil)
        #expect(await shown.computer.sent.isEmpty)
    }

    @Test func aStepOfAPlanSaysWhyThereIsNothingToPress() async throws {
        let shown = try await show(.stepOfPlan)
        defer { shown.close() }
        #expect(shown.texts.contains("This is one step of a larger plan. Its Fonso can pause or stop the whole plan."))
        #expect(shown.isReady(Self.transcript) == true)
        for label in [Self.pause, Self.resume, Self.stop] { #expect(shown.button(label) == nil) }
    }

    /// Draws the four pictures for whoever reviews them. Set `TEST_RUNNER_MOCK_RENDER_DIR` to a folder to get them.
    @Test func thePicturesForReview() async throws {
        let folder = try TestRenders.folder("worker-control")
        for picture in Picture.allCases {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let shown = try await show(picture, style: style)
                defer { shown.close() }
                try? await Task.sleep(for: .milliseconds(300))
                let capture = try UIKitComparison.capture(shown.window)
                #expect(capture.accessibility.contains { $0.label == (picture == .question ? "Stop this mason?" : Self.transcript) })
                if let folder {
                    try capture.png.write(to: folder.appendingPathComponent("\(picture.rawValue)-\(style == .dark ? "dark" : "light").png"))
                }
            }
        }
    }

    // MARK: Nothing moves under a finger

    @Test func theRowKeepsItsHeightWithAndWithoutButtons() async throws {
        let computer = try WorkerComputer(details: WorkerWork.details(), states: [.held], changes: [.held])
        let shown = try await Shown(computer)
        defer { shown.close() }
        try #require(await WatchTestSupport.eventually { await computer.holding == 1 && shown.row != nil })
        shown.window.layoutIfNeeded()
        let empty = try #require(shown.row).frame
        let transcript = try shown.place(Self.transcript)
        #expect(empty.height >= 42 && shown.row?.subviews.isEmpty == true)

        await computer.release(.state("running", ["pause", "cancel"]))
        try await shown.answered()
        #expect(shown.row?.frame == empty)
        #expect(try shown.place(Self.transcript) == transcript)
        let pause = try shown.place(Self.pause)

        try shown.press(Self.pause)
        try #require(await WatchTestSupport.eventually { shown.texts.contains("Pausing…") })
        #expect(try shown.place("Pausing…") == pause, "the pressed button keeps its size")
        #expect(shown.button("Pausing…")?.alpha == 1 && shown.isReady("Pausing…") == false)
        #expect(shown.isReady(Self.stop) == false)
        #expect((shown.button(Self.stop)?.alpha ?? 1) < 0.5, "the other one is pale")
        #expect(shown.row?.frame == empty)
        await computer.release(.lost())
    }

    @Test func pausedWorkHasResumeInItsPlaceFromTheBeginning() async throws {
        let computer = try WorkerComputer(details: WorkerWork.details(status: "paused"), states: [.held], changes: [.held])
        let shown = try await Shown(computer)
        defer { shown.close() }
        try #require(await WatchTestSupport.eventually { shown.button(Self.resume) != nil })
        let (resume, transcript) = try (shown.place(Self.resume), shown.place(Self.transcript))
        #expect(shown.isReady(Self.resume) == false && shown.isReady(Self.transcript) == true)
        #expect(transcript.minY >= resume.maxY)
        await shown.clock.advance(by: 1_000)

        await computer.release(.state("paused", ["resume", "cancel"], by: "fonso"))
        try await shown.answered()
        #expect(shown.isReady(Self.resume) == true)
        #expect(try shown.place(Self.resume) == resume)
        #expect(try shown.place(Self.transcript) == transcript)
        #expect(shown.texts.contains("Paused by Juniper"))
        try shown.press(Self.resume)
        #expect(await WatchTestSupport.eventually { shown.texts.contains("Resuming…") })
        #expect(try shown.place("Resuming…") == resume)
        #expect(await WatchTestSupport.eventually { await computer.sent == [["worker": "bg_one", "action": "resume"]] })
        await computer.release(.lost())
    }

    @Test func theTranscriptTakesThePlaceWhenThereIsNothingToResume() async throws {
        let computer = try WorkerComputer(details: WorkerWork.details(status: "paused"), states: [.held])
        let shown = try await Shown(computer)
        defer { shown.close() }
        try #require(await WatchTestSupport.eventually { shown.button(Self.resume) != nil })
        let place = try shown.place(Self.resume)
        await computer.release(.state("paused", [], refusal: "campaign_worker"))
        try await shown.answered()
        #expect(shown.button(Self.resume) == nil)
        let transcript = try shown.place(Self.transcript)
        // Two layouts can differ by a rounding error far below a pixel.
        #expect(abs(transcript.minY - place.minY) < 0.01 && abs(transcript.minX - place.minX) < 0.01 && transcript.size == place.size)
        #expect(shown.texts.contains("This is one step of a larger plan, and the plan is paused. It goes on when Juniper resumes the plan."))
    }

    @Test func aTapDoesNothingJustAfterResumeHasTakenTheTranscriptsPlace() async throws {
        let computer = try WorkerComputer(details: WorkerWork.details(), states: [
            .state("running", ["pause", "cancel"]), .state("paused", ["resume", "cancel"], by: "person"),
        ], changes: [.state("paused"), .held])
        let shown = try await Shown(computer)
        defer { shown.close() }
        try await shown.answered()
        await shown.clock.advance(by: 1_000)
        try shown.press(Self.pause)
        try #require(await WatchTestSupport.eventually { shown.isReady(Self.resume) == true })
        await shown.clock.advance(by: 499)
        try shown.press(Self.resume)
        await WatchTestSupport.settle()
        #expect(await computer.sent.count == 1)
        await shown.clock.advance(by: 1)
        try shown.press(Self.resume)
        #expect(await WatchTestSupport.eventually { await computer.sent.count == 2 })
        await computer.release(.lost())
    }

    @Test func aComputerWithoutTheControlsHasTodaysCard() async throws {
        for status in ["running", "paused"] {
            let shown = try await Shown(WorkerComputer(provides: false, details: WorkerWork.details(status: status)))
            defer { shown.close() }
            await WatchTestSupport.settle()
            #expect(shown.row == nil && shown.button(Self.transcript) != nil && shown.button(Self.resume) == nil)
        }
    }

    // MARK: The question

    @Test func theQuestionSaysEveryKindOfLoss() {
        func words(_ commits: Int, _ uncommitted: Bool) -> String? { WorkerControlWords.lost(.init(commits: commits, uncommitted: uncommitted)) }
        #expect(words(1, true) == "This is lost: **1 commit** that is only in its own copy of the project, and **files that aren't committed yet**.")
        #expect(words(3, true) == "This is lost: **3 commits** that are only in its own copy of the project, and **files that aren't committed yet**.")
        #expect(words(1, false) == "This is lost: **1 commit** that is only in its own copy of the project.")
        #expect(words(2, false) == "This is lost: **2 commits** that are only in its own copy of the project.")
        #expect(words(0, true) == "This is lost: **files that aren't committed yet**.")
        #expect(words(0, false) == nil)
        #expect(WorkerControlWords.lost(nil) == "What it hasn't handed over yet may be lost.")
        #expect(WorkerControlWords.stopButton(.init(commits: 0, uncommitted: false)) == "Stop")
        #expect(WorkerControlWords.stopButton(.init(commits: 0, uncommitted: true)) == "Stop and lose it")
        #expect(WorkerControlWords.stopButton(nil) == "Stop and lose it")

        let bold = UIFont.boldSystemFont(ofSize: 15)
        let drawn = WorkerControlWords.emphasized("Lost: **1 commit** here.", font: .systemFont(ofSize: 15), bold: bold, color: .black)
        #expect(drawn.string == "Lost: 1 commit here.")
        var strong: [String] = []
        drawn.enumerateAttribute(.font, in: NSRange(location: 0, length: drawn.length)) { font, range, _ in
            if font as? UIFont == bold { strong.append((drawn.string as NSString).substring(with: range)) }
        }
        #expect(strong == ["1 commit"])
    }

    @Test func theRedButtonWaitsAndStopsOnlyForTheLossThatIsShown() async throws {
        let computer = try WorkerComputer(details: WorkerWork.details(), states: [.state("running", ["cancel"], loses: (0, false)), .held],
                                          changes: [.state("cancelled")])
        let shown = try await Shown(computer)
        defer { shown.close() }
        try await shown.answered()
        try shown.press(Self.stop)
        try #require(await WatchTestSupport.eventually { shown.question?.isBeingPresented == false })
        let sheet = try #require(shown.question)
        let stop = try #require(shown.button("Stop", in: sheet.view))
        let size = stop.bounds.size
        #expect(!stop.isEnabled && stop.accessibilityActivate() == false)

        await computer.release(.state("running", ["cancel"], loses: (2, false)))
        try #require(await WatchTestSupport.eventually { shown.button("Stop and lose it", in: sheet.view)?.isEnabled == true })
        #expect(stop.bounds.size == size)
        #expect(UIKitComparison.visibleTexts(in: sheet.view).contains("This is lost: 2 commits that are only in its own copy of the project."))

        // More would be lost by now, and the sheet hasn't drawn it yet when the press comes.
        let old = sheet.shown
        await computer.addStates(.state("running", ["cancel"], loses: (2, true)))
        await computer.connect(2)
        try #require(await WatchTestSupport.eventually { shown.card.control?.view.question?.loss?.uncommitted == true })
        shown.card.control?.confirm(old)
        await WatchTestSupport.settle()
        #expect(await computer.sent.isEmpty)
        #expect(shown.question === sheet && sheet.shown.loss == .init(commits: 2, uncommitted: true))

        sheet.view.layoutIfNeeded()
        try shown.press("Stop and lose it", in: sheet.view)
        #expect(await WatchTestSupport.eventually { await computer.sent == [["worker": "bg_one", "action": "cancel"]] })
        #expect(await WatchTestSupport.eventually { shown.card.presentedViewController == nil })
    }

    @Test func aWorkerThatEndsTakesItsQuestionAway() async throws {
        let computer = try WorkerComputer(details: WorkerWork.details(), states: [.state("running", ["cancel"], loses: (0, false)), .held])
        let shown = try await Shown(computer)
        defer { shown.close() }
        try await shown.answered()
        try shown.press(Self.stop)
        try #require(await WatchTestSupport.eventually { shown.question?.isBeingPresented == false })
        try await computer.setDetails(WorkerWork.details(status: "delivered"))
        await computer.release(.refused(code: "worker_finished"))
        #expect(await WatchTestSupport.eventually { shown.card.presentedViewController == nil && shown.texts.contains("Delivered") })
        #expect(shown.button(Self.stop) == nil && shown.row == nil)
    }

    // MARK: What it says

    @Test func theStateIsTheControlsWhereItKnowsMore() throws {
        func word(_ state: WorkerRules.State?, _ entry: AgentWorkEntry) -> String {
            WorkerControlWords.state(of: entry, control: state, names: Self.names).word
        }
        let running = try WorkerWork.entry(), paused = try WorkerWork.entry(status: "paused")
        #expect(word(nil, running) == "Running" && word(.ended, paused) == "Paused" && word(.unknown, running) == "Running")
        #expect(word(.paused, running) == "Paused" && word(.running, paused) == "Running")
        #expect(word(.pausedByYou, running) == "Paused by you" && word(.pausedByFonso, running) == "Paused by Juniper")
        #expect(word(.waitsForAccount, running) == "Waits until an account can be used again" && word(.resuming, paused) == "Resuming…")
        #expect(WorkerControlWords.state(of: running, control: .pausedByFonso, names: .init()).word == "Paused by the Fonso")
        // A pause at a spending limit keeps its own words and its reason.
        let limited = try WorkerWork.entry(extra: ["runState": ["state": "paused", "sinceMs": 1, "waitingOn": "spend_limit"] as [String: Any]])
        #expect(word(.running, limited) == "Paused")
        #expect(WorkerControlWords.pausedReason(limited, control: .running) == AgentHistoryPresentation.pausedReason(limited))
        #expect(WorkerControlWords.pausedReason(limited, control: .running) != nil)
        #expect(word(.pausedByYou, limited) == "Paused by you")
    }

    @Test func everyNoticeIsTheAppsOwnSentence() {
        func words(_ notice: WorkerRules.Notice) -> String { WorkerControlWords.notice(notice, names: Self.names) }
        #expect(words(.busy) == "The computer is busy with this worker. Try again in a moment.")
        #expect(words(.onlyFonso) == "Only Juniper can start it again.")
        #expect(words(.pauseUnsupported) == "This kind of work can't be paused.")
        #expect(words(.notFound) == "This worker isn't on Studio any more.")
        #expect(words(.onlyLooks) == "This phone may only look at workers on Studio. What each device may do is set on the computer.")
        #expect(words(.refused(code: "invalid_params")) == "Studio refused it.")
        #expect(words(.noAnswer) == "Studio hasn't answered. Look at the worker's state before you try again.")
        #expect(WorkerControlWords.notice(.noAnswer, names: .init()) == "The computer hasn't answered. Look at the worker's state before you try again.")
    }

    @Test func aNewStateIsSpokenOnce() async throws {
        let computer = try WorkerComputer(details: WorkerWork.details(), states: [
            .state("running", ["pause", "cancel"]), .state("paused", ["resume", "cancel"], by: "person"),
        ], changes: [.state("paused")])
        let shown = try await Shown(computer)
        defer { shown.close() }
        try await shown.answered()
        #expect(shown.spoken.isEmpty)
        try shown.press(Self.pause)
        try #require(await WatchTestSupport.eventually { shown.isReady(Self.resume) == true })
        await WatchTestSupport.settle()
        #expect(shown.spoken == ["Paused by you"])
    }

    @Test func atTheLargestTextSizesTheButtonsStandBelowOneAnother() async throws {
        let computer = try WorkerComputer(details: WorkerWork.details(), states: [.held])
        let shown = try await Shown(computer, category: .accessibilityExtraExtraExtraLarge)
        defer { shown.close() }
        try #require(await WatchTestSupport.eventually { shown.row != nil })
        shown.window.layoutIfNeeded()
        let height = try #require(shown.row).frame.height
        await computer.release(.state("running", ["pause", "cancel"]))
        try await shown.answered()
        #expect(try shown.place(Self.stop).minY >= shown.place(Self.pause).maxY)
        #expect(try #require(shown.row).frame.height == height)
        let pause = try #require(shown.button(Self.pause) as? PaperButton)
        #expect(pause.measuredSize(width: pause.bounds.width, category: .accessibilityExtraExtraExtraLarge).height <= pause.bounds.height + 0.5)
    }
}
