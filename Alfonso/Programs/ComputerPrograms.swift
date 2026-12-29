import Foundation
import Observation
import SubcFed
import UIKit

/// The programs of one paired computer that some sign-ins and chats work only through (`HarnessProgram`):
/// how each stands, and installing one from the phone.
///
/// ## What a screen needs
///
/// ```swift
/// let programs = ComputerPrograms.shared(by: client)          // the computer's own client
/// let watch = ProgramWatch(programs, .claudeCode)             // keep it as long as the view
///
/// watch.start(in: view.window?.windowScene)                   // viewDidAppear
/// watch.stop()                                                // viewWillDisappear
///
/// watch.state                                                 // nil until read since `start`, then e.g. `.ready`
/// programs.isSending(.claudeCode)                             // pressed, and the computer hasn't answered yet
/// programs.offersInstalling                                   // nil until known, false for a computer that doesn't
/// ProgramInstallSheet.present(.claudeCode, of: programs, on: "studio", from: viewController)
/// ```
///
/// All of it is observable. `HarnessProgram(chatHarness:)` turns the name a chat's refusal carries into the
/// program.
///
/// ## The rules it keeps
///
/// - Nothing is installed without a press, one press sends one request, and nothing is sent again by itself.
///   When the answer is lost, one status read says whether the installation runs.
/// - The status is read only for a place on the screen: when it comes into sight, after an answer, and once a
///   second while a program it shows is being installed (`ProgramWatch`).
/// - It's one object for each computer, so every place shows the same installation, and a sheet that is
///   closed and opened again finds it.
@MainActor
@Observable
final class ComputerPrograms {
    /// Why a press on Install started nothing, as far as the phone knows.
    enum Trouble: Equatable {
        /// The computer refused, by its code and its own words.
        case refused(code: String, message: String?, causes: FedJSONValue? = nil)
        /// The person said no when they were asked to verify it's them, or nobody could be asked. That isn't a
        /// failure: the question stands as before.
        case notVerified
        /// The computer waits for the person's answer to an earlier question.
        case asksAlready
        /// The request never left the phone.
        case notSent
        /// The answer was lost, and the computer has since said that nothing runs.
        case nothingStarted
        /// The answer was lost, and nothing says what became of the request.
        case unknown
    }

    /// The last answer about each program, without the bytes received: those change every second, and what
    /// reads only the rows isn't drawn again for them.
    private(set) var rows: [HarnessProgram: ProgramRow] = [:]
    /// How much of a running installation has arrived.
    private(set) var receivedBytes: [HarnessProgram: UInt64] = [:] {
        didSet { receivedBytesUnobserved = receivedBytes }
    }
    /// The same for a view that is made while its page is being drawn. The page observes everything that is
    /// read meanwhile, so with `receivedBytes` it would be drawn again every second.
    @ObservationIgnored private(set) var receivedBytesUnobserved: [HarnessProgram: UInt64] = [:]
    /// Whether the computer lets this phone install programs: true once it answered, false when it has no such
    /// operations or doesn't admit this phone, nil while nobody knows.
    private(set) var offersInstalling: Bool?
    /// The last read got no answer. `rows` are then those of the read before it.
    private(set) var isUnanswered = false
    /// The programs whose Install was pressed and not answered yet.
    private(set) var sending: Set<HarnessProgram> = []
    private(set) var troubles: [HarnessProgram: Trouble] = [:]

    /// When a program that wasn't ready became so, as this phone saw it.
    @ObservationIgnored private var readySince: [HarnessProgram: Date] = [:]
    /// Counts the answers to presses. A read that was under way while one arrived is out of date.
    fileprivate private(set) var answers = 0
    @ObservationIgnored private var startedReads = 0
    @ObservationIgnored private var newestAnswer = 0
    /// The places on the screen, the oldest first.
    @ObservationIgnored private var places: [ProgramWatch.Place] = []
    @ObservationIgnored private let client: any ManagementClient
    @ObservationIgnored private let pairing: UUID?
    @ObservationIgnored fileprivate let sleep: @Sendable (Duration) async throws -> Void

    init(client: any ManagementClient,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.client = client
        self.sleep = sleep
        pairing = (client as? any PairedComputerClient)?.pushPairingGeneration
    }

    /// The programs of the computer `client` reaches, the same object for every screen. A computer that was
    /// paired again, or got another client, starts anew.
    static func shared(by client: any ManagementClient) -> ComputerPrograms {
        // A chat's client sends some operations to another module of the same computer. These aren't among them.
        let client = (client as? ModuleRoutedClient)?.base ?? client
        guard let computer = client.computerID else { return ComputerPrograms(client: client) }
        let stores = AppStores.current
        if let known = stores.computerPrograms[computer], known.isMade(for: client) { return known }
        let programs = ComputerPrograms(client: client)
        stores.computerPrograms[computer] = programs
        return programs
    }

    private func isMade(for other: any ManagementClient) -> Bool {
        type(of: other) is AnyClass && client as AnyObject === other as AnyObject
            && pairing == (other as? any PairedComputerClient)?.pushPairingGeneration
    }

    // MARK: What stands

    func isSending(_ program: HarnessProgram) -> Bool { sending.contains(program) }

    /// Whether the computer's routing may not know yet that the program is there: it asks for each program's models every five
    /// minutes, and until then says that no sign-in fits.
    func hasJustBecomeReady(_ program: HarnessProgram) -> Bool {
        rows[program]?.state == .ready && readySince[program].map { Date().timeIntervalSince($0) < 330 } ?? false
    }

    /// Whether installing it adds to the person's own copy, which is there already.
    func setsUp(_ program: HarnessProgram) -> Bool { rows[program].map { $0.isOwnUnused || $0.isSettingUp } ?? false }

    /// The program the sign-in kept in the vault as `id` works only through, as the computer names it.
    func program(forSignIn id: String) -> ProgramRow? {
        HarnessProgram.allCases.lazy.compactMap { self.rows[$0] }.first { $0.serves(signIn: id) }
    }

    fileprivate func isInstalling(_ programs: Set<HarnessProgram>) -> Bool {
        programs.contains { rows[$0]?.state == .installing }
    }

    // MARK: Reading

    enum Read: Equatable { case answered, notOffered, unanswered }

    /// Asks while nobody knows yet, so a chat whose program is missing can offer to install it without waiting.
    func prefetch() async {
        guard offersInstalling == nil else { return }
        await ManagementReadPriority.withBackground { _ = await read() }
    }

    /// Asks the computer how its programs stand. An answer that is older than what is known changes nothing.
    @discardableResult
    func read() async -> Read {
        startedReads += 1
        let read = startedReads
        let answersBefore = answers
        func isNews() -> Bool { read > newestAnswer && answers == answersBefore && !Task.isCancelled }

        guard await client.mayOfferInstallingPrograms() else {
            if isNews() { withdraw(read) }
            return .notOffered
        }
        do {
            let rows = try await client.harnessStatus()
            guard isNews() else { return .answered }
            newestAnswer = read
            if isUnanswered { isUnanswered = false }
            if offersInstalling != true { offersInstalling = true }
            for program in HarnessProgram.allCases { take(rows[program], for: program) }
            return .answered
        } catch {
            let isRefused = Self.refusesThisPhone(error)
            guard isNews(), !error.isCancellation else { return isRefused ? .notOffered : .unanswered }
            if isRefused {
                withdraw(read)
                return .notOffered
            }
            if !isUnanswered { isUnanswered = true }
            return .unanswered
        }
    }

    private static func refusesThisPhone(_ error: any Error) -> Bool {
        if error.managementCode == forbiddenCode { return true }
        if case .catalogTargetUnavailable? = error.unwrappingUndispatched.managementFedFailure { return true }
        return false
    }

    private static let forbiddenCode = "caller_forbidden"

    /// The computer offers this phone nothing, so nothing is shown of its programs either.
    private func withdraw(_ read: Int) {
        newestAnswer = read
        if isUnanswered { isUnanswered = false }
        if offersInstalling != false { offersInstalling = false }
        for program in HarnessProgram.allCases { take(nil, for: program) }
    }

    /// Keeps `row`, telling its observers only about what changed.
    private func take(_ row: ProgramRow?, for program: HarnessProgram) {
        let received = row?.state == .installing ? row?.receivedBytes : nil
        if receivedBytes[program] != received { receivedBytes[program] = received }
        let standing = row?.withoutReceivedBytes
        if let before = rows[program]?.state, before != .ready, row?.state == .ready { readySince[program] = Date() }
        if rows[program] != standing { rows[program] = standing }
        // What another device has started or finished since answers an earlier press as well.
        if let state = row?.state, state == .installing || state == .ready, troubles[program] != nil { troubles[program] = nil }
    }

    // MARK: Installing

    /// Sends one installation for one press. A press while one is on its way or runs sends nothing.
    ///
    /// The request is followed to its end also after the screen is gone, and is never sent again by itself.
    @discardableResult
    func install(_ program: HarnessProgram) -> Task<Void, Never>? {
        guard !sending.contains(program), rows[program]?.isInstallable == true, offersInstalling != false else { return nil }
        sending.insert(program)
        troubles[program] = nil
        let before = rows[program]
        return Task { await send(program, from: before) }
    }

    /// Forgets why the last press started nothing, once the person has closed the page that said so.
    func forgetTrouble(_ program: HarnessProgram) {
        if troubles[program] != nil { troubles[program] = nil }
    }

    private enum Outcome {
        case row(ProgramRow)
        case stopped(Trouble)
        /// The answer was lost. `isFinal` says that the transport has no more to say about it.
        case lost(isFinal: Bool)
    }

    private func send(_ program: HarnessProgram, from before: ProgramRow?) async {
        defer { sending.remove(program) }
        switch await outcome(of: program) {
        case .row(let row):
            answers += 1
            if isUnanswered { isUnanswered = false }
            take(row, for: program)
        case .stopped(let trouble):
            answers += 1
            troubles[program] = trouble
            if case .refused(Self.forbiddenCode, _, _) = trouble { withdraw(startedReads) }
        case .lost(let isFinal):
            await settleLostAnswer(program, from: before, isFinal: isFinal)
        }
    }

    private func outcome(of program: HarnessProgram) async -> Outcome {
        let pairing = (client as? FedManagementClient)?.pairingLifetime
        do {
            let reply = try await client.installHarness(program) { pairing?.isCurrent ?? true }
            return Self.outcome(reply.body, of: program)
        } catch {
            let tracked = error as? ManagementTrackedCallError
            let cause = tracked?.underlying ?? error
            guard !cause.provedNotSent, let effect = tracked?.lostReplyEffect else { return Self.outcome(cause) }
            switch await client.settledMutation(effect: effect, method: FedOperation.harnessInstall.rawValue) {
            case .reply(let body): return Self.outcome(body, of: program)
            case .refused(let error), .notSent(let error): return Self.outcome(error)
            case .indeterminate: return .lost(isFinal: true)
            case .unknown: return .lost(isFinal: false)
            }
        }
    }

    private static func outcome(_ body: Data, of program: HarnessProgram) -> Outcome {
        guard let row = try? HarnessInstallReplies.install(body, of: program) else { return .lost(isFinal: true) }
        return .row(row)
    }

    private static func outcome(_ error: any Error) -> Outcome {
        if error.provedNotSent { return .stopped(.notSent) }
        switch error.managementCode {
        case nil: return .lost(isFinal: true)
        case "operator_declined"?, "operator_presence_unavailable"?, "operator_confirmation_busy"?: return .stopped(.notVerified)
        // The computer still shows an earlier question, about this install or about others.
        case "busy"? where ["already_asking", "too_many_questions"].contains(error.managementRefusalReason ?? ""): return .stopped(.asksAlready)
        case let code?: return .stopped(.refused(code: code, message: error.managementRefusalMessage, causes: error.managementRefusalCauses))
        }
    }

    /// Asks once whether the installation runs. The request itself isn't repeated. `before` is the row the
    /// person pressed Install on.
    private func settleLostAnswer(_ program: HarnessProgram, from before: ProgramRow?, isFinal: Bool) async {
        let read = await read()
        guard offersInstalling != false else { return }
        switch rows[program]?.state {
        case .installing?, .ready?: return
        // An installation that failed since the press. The row says why.
        case .failed? where rows[program] != before: return
        default: troubles[program] = read == .answered && isFinal ? .nothingStarted : .unknown
        }
    }

    // MARK: Places on the screen

    /// Reads for one place until its task is cancelled.
    fileprivate func follow(_ place: ProgramWatch.Place) async {
        places.append(place)
        defer { places.removeAll { $0 === place } }
        await read()
        guard !Task.isCancelled else { return }
        place.isChecked = true
        var seenAnswers = answers
        let changes = Observations { @MainActor [weak self] in
            (answers: self?.answers ?? 0, installing: self?.isInstalling(place.watched) ?? false)
        }
        for await change in changes {
            guard !Task.isCancelled else { return }
            if change.answers != seenAnswers {
                seenAnswers = change.answers
                // The answer to a press that started something is a fresh row. The next second reads it.
                if !isInstalling(place.watched) { await read() }
            }
            while isInstalling(place.watched) {
                do { try await sleep(.seconds(1)) } catch { return }
                guard !Task.isCancelled else { return }
                // Several places may show one installation, as a sheet over the page that opened it. One reads.
                guard places.first(where: { isInstalling($0.watched) }) === place else { continue }
                _ = await ManagementReadPriority.withBackground { await read() }
                guard !Task.isCancelled else { return }
            }
        }
    }
}

extension ProgramRow {
    fileprivate var withoutReceivedBytes: ProgramRow {
        ProgramRow(program: program, state: state, canInstall: canInstall, signIns: signIns, version: version, source: source, label: label,
                   reason: reason, causes: causes, failure: failure, connection: connection, isSwitchedOff: isSwitchedOff, downloadBytes: downloadBytes, receivedBytes: nil, totalBytes: totalBytes)
    }
}

extension Error {
    /// Which case of its code a refusal is, where the computer says so.
    fileprivate var managementRefusalReason: String? {
        guard case let .object(fields)? = managementDetail, case let .string(reason)? = fields["reason"] else { return nil }
        return reason
    }

    /// Why the computer refused, as causes beside its own words.
    fileprivate var managementRefusalCauses: FedJSONValue? {
        guard case let .object(fields)? = managementDetail else { return nil }
        return fields["causes"]
    }

    /// The computer's own words for a refusal, for quiet type under the app's sentence.
    fileprivate var managementRefusalMessage: String? {
        if let call = unwrappingUndispatched as? ManagementCallError { return call.message }
        if case let .moduleError(_, message, _, _) = unwrappingUndispatched.managementFedFailure { return message }
        return nil
    }
}

/// One place on the screen that shows programs of a computer. Between `start` and `stop` the status is read at
/// once, after an answer, and once a second while a program in `watched` is being installed. It isn't read
/// while the app is in the background, nor after the last place has stopped.
@MainActor
final class ProgramWatch: NSObject {
    @MainActor
    @Observable
    fileprivate final class Place {
        var watched: Set<HarnessProgram>
        var isChecked = false
        init(_ watched: Set<HarnessProgram>) { self.watched = watched }
    }

    let programs: ComputerPrograms
    private let place: Place
    private var task: Task<Void, Never>?
    private var isInView = false
    private var isForeground = true

    init(_ programs: ComputerPrograms, watching watched: Set<HarnessProgram>) {
        self.programs = programs
        place = Place(watched)
        super.init()
    }

    convenience init(_ programs: ComputerPrograms, _ program: HarnessProgram) { self.init(programs, watching: [program]) }

    deinit { task?.cancel() }

    /// The programs whose installation this place shows right now.
    var watched: Set<HarnessProgram> {
        get { place.watched }
        set { if place.watched != newValue { place.watched = newValue } }
    }

    /// Whether the computer was asked since the place came into sight. What was known before may be out of
    /// date: a program can be removed on the computer.
    var isChecked: Bool { place.isChecked }

    /// How the one program this place watches stands, or nil until the computer was asked since `start`.
    var state: ProgramRow.State? {
        guard isChecked, !programs.isUnanswered, watched.count == 1, let program = watched.first else { return nil }
        return programs.rows[program]?.state
    }

    /// Starts reading. With a scene, reading also pauses while that scene isn't in the foreground.
    func start(in scene: UIWindowScene? = nil) {
        stop()
        isInView = true
        isForeground = scene.map { $0.activationState == .foregroundActive } ?? true
        if let scene {
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(sceneActivated), name: UIScene.didActivateNotification, object: scene)
            center.addObserver(self, selector: #selector(sceneDeactivated), name: UIScene.willDeactivateNotification, object: scene)
        }
        update()
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        isInView = false
        place.isChecked = false
        update()
    }

    @objc private func sceneActivated() { setForeground(true) }
    @objc private func sceneDeactivated() { setForeground(false) }

    func setForeground(_ value: Bool) {
        guard value != isForeground else { return }
        isForeground = value
        update()
    }

    private func update() {
        guard isInView, isForeground else {
            task?.cancel()
            task = nil
            return
        }
        guard task == nil else { return }
        // The task holds the place and not this object, so a watch that is let go ends by itself.
        task = Task { [programs, place] in await programs.follow(place) }
    }
}
