import OccipitalKit
import OSLog
import SubcFed
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

#if canImport(UIKit)
/// Runs the app until the system ends it. Only `AlfonsoApp/main.swift` calls it.
@MainActor public func startAlfonso() -> Never {
    exit(UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(PushAppDelegate.self)))
}

/// Owns process-wide dependencies and receives push callbacks from UIKit.
final class PushAppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let environment: AppEnvironment
    let activity: UserActivityMonitor

    private static let processEnvironment = makeEnvironment(arguments: ProcessInfo.processInfo.arguments)
    private static let processActivity = UserActivityMonitor()

    override init() {
        Self.runLiveLaunchWork(arguments: ProcessInfo.processInfo.arguments) { DeviceOwnerCheck.refresh() }
        _ = Self.richUIVersion
        environment = Self.processEnvironment
        activity = Self.processActivity
        super.init()
    }

    #if DEBUG
    init(environment: AppEnvironment) {
        _ = Self.richUIVersion
        self.environment = environment
        activity = UserActivityMonitor()
        super.init()
    }
    #endif

    static func makeEnvironment(arguments: [String]) -> AppEnvironment {
        #if DEBUG
        if usesIsolatedLaunch(arguments: arguments) {
            return RouteWalkComputer.makeEnvironment()
        }
        #endif
        _ = ConnectionLog.app
        #if DEBUG
        if arguments.contains("-live-update-demo") {
            return .fixtureLiveDemo()
        }
        #endif
        return .bootstrap()
    }

    #if DEBUG
    private static func usesIsolatedLaunch(arguments: [String]) -> Bool {
        [RouteWalkLaunchFixture.argument, SettingsLaunchFixture.argument, SettingsLaunchFixture.staticArgument]
            .contains(where: arguments.contains)
    }
    #endif

    static func runLiveLaunchWork(arguments: [String], perform: () -> Void) {
        #if DEBUG
        guard !usesIsolatedLaunch(arguments: arguments) else { return }
        #endif
        perform()
    }

    // Keep the library's original text so the engine tests can compare it
    // byte for byte with the recorded version call.
    static let richUIVersionText: String? = {
        do {
            return try Occipital.version()
        } catch {
            Logger(subsystem: "io.cortexkit.alfonso", category: "RichUI")
                .error("Occipital version unavailable: \(String(describing: error), privacy: .public)")
            return nil
        }
    }()

    static let richUIVersion: OccipitalVersionDescriptor? = {
        let logger = Logger(subsystem: "io.cortexkit.alfonso", category: "RichUI")
        guard let json = richUIVersionText else { return nil }
        do {
            let descriptor = try JSONDecoder().decode(OccipitalVersionDescriptor.self, from: Data(json.utf8))
            logger.info("Occipital dialect=\(descriptor.executionDialect, privacy: .public) catalog=\(descriptor.catalog.digest, privacy: .public) layout=\(descriptor.catalog.layout, privacy: .public)")
            return descriptor
        } catch {
            logger.error("Occipital version unreadable: \(String(describing: error), privacy: .public)")
            return nil
        }
    }()

    override var keyCommands: [UIKeyCommand]? {
        [HomeKeyboardEscape.command(target: self, action: #selector(escapePressed))]
    }

    @objc private func escapePressed() {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        HomeKeyboardEscape.close(in: window)
    }

    private typealias RoutePublisher = @MainActor (String) async -> String
    private struct RouteRequest {
        let generation: UUID
        let accountGeneration: UUID
        let token: String
        let publish: RoutePublisher
        let report: @MainActor (String) -> Void
    }
    private var desiredRoute: RouteRequest?
    private var routeGeneration: UUID?
    private var deferredRouteToken: String?
    private var publishingRoute: Task<Void, Never>?

    /// Registers as the notification centre's delegate.
    ///
    /// Without this, a tapped notification opens the app and nothing else
    /// happens — iOS delivers the tap to a delegate, and an unset delegate is
    /// not an error. So the ask id the extension decrypted would arrive with
    /// nobody listening, and the notification would open to whatever screen the
    /// app was last on.
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        DemoFolder.removeThoseLeftBehind()
        Self.runLiveLaunchWork(arguments: ProcessInfo.processInfo.arguments) {
            RecoveryPasskeyExportPicker.TempFile.removeAbandonedExports()
            PairedComputerList.retrySenderKeyPrune()
            // Re-publish the delivery address if permission already exists, without prompting.
            Task { await Self.registerIfAlreadyPermitted() }
        }
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    /// Handles a silent push that withdraws a notification or signals a live update.
    ///
    /// A silent push does NOT reach the notification extension — the system invokes
    /// that only for a push carrying visible alert text — so this arrives sealed and
    /// is opened here. The app can do that because it reads the same keychain group
    /// the extension does.
    ///
    /// Runs on a woken app with no fleet snapshot and possibly no network, which is
    /// why the withdrawal names its own question rather than relying on a poll.
    ///
    /// Reports `.newData` only after a withdrawal matches or a live refetch finishes.
    /// The system uses that answer to decide how willingly it wakes this app again,
    /// so claiming new data for a wake that did no work spends future deliveries.
    ///
    /// Every path is recorded before returning. A silent wake leaves nothing on
    /// screen and nothing in a log, so without this a withdrawal that failed is
    /// indistinguishable from one that was never sent — and on a device there is no
    /// debugger to tell them apart.
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        guard AppStores.current.reachesOutside else { return .noData }
        let blob = PushPayloadReader.sealedBlob(in: userInfo)
        let plaintext: Data
        let verifiedComputerID: String?
        switch await Self.admitAppPush(blob) {
        case let .opened(opened, computerID):
            plaintext = opened
            verifiedComputerID = computerID
        case let .refused(stage):
            // A version 2 push from no stored computer, naming another
            // computer's machine ID, or delivered again. Acting on it would let
            // a replayed retraction clear a notification that is still current.
            await PushWakeLog.shared.record(.refused, stage: stage)
            return .noData
        case .unopenable:
            // Indistinguishable causes: a payload for a newer build, a blob sealed
            // to a key this phone no longer has, or corruption. None is actionable here, and none is
            // grounds for removing a notification — a question that cannot be read
            // is not a question that resolved.
            if blob == nil {
                await PushWakeLog.shared.record(.noPayload)
            } else {
                await PushWakeLog.shared.record(.unopenable)
            }
            return .noData
        }
        // The decision is `SilentPushRoute`, kept pure so the host's real
        // payloads can be tested through it; this handler only acts on it.
        switch SilentPushRoute(plaintext: plaintext) {
        case let .liveEvent(event):
            return await Self.handleLiveEvent(event) { askID in
                await NotificationReconcileRunner.remove(askID: askID, computerID: verifiedComputerID)
            }
        case .notActionable, .consentAppeared:
            // A new consent request arrives as a visible notification whose tap
            // opens the card; a wake for one has nothing to remove or refetch.
            await PushWakeLog.shared.record(.notActionable)
            return .noData
        case let .retraction(retraction):
            // The record type comes from the id key, so an ask withdrawal can
            // never clear a consent notification or the reverse.
            let removed: Int
            let removedID: String?
            switch retraction {
            case let .ask(askID):
                removed = await NotificationReconcileRunner.remove(askID: askID, computerID: verifiedComputerID)
                removedID = askID
            case let .elicitation(elicitationID):
                removed = await NotificationReconcileRunner.remove(
                    elicitationID: elicitationID, round: PushPayloadReader.cardRound(inPlaintext: plaintext) ?? 0,
                    computerID: verifiedComputerID,
                    notificationID: PushPayloadReader.notificationIDField(inPlaintext: plaintext) as? String)
                removedID = elicitationID
            case let .agentMessage(id, agentID, stamp):
                removed = await NotificationReconcileRunner.remove(
                    agentMessageID: id, agentID: agentID, eventAtMs: stamp, computerID: verifiedComputerID)
                removedID = nil
            case let .confirmation(reference, notificationID):
                // Removed even after the request's expiry. The presenter also
                // drops a tap still waiting on this reference.
                removed = await NotificationReconcileRunner.remove(
                    confirmationRef: reference, notificationID: notificationID, computerID: verifiedComputerID)
                removedID = nil
                if let verifiedComputerID {
                    await MainActor.run {
                        ConfirmationWithdrawals.shared.withdraw(computerID: verifiedComputerID, requestRef: reference)
                    }
                }
            }
            await PushWakeLog.shared.record(
                removed > 0 ? .removed : .noMatch, askID: removedID, removed: removed)
            return removed > 0 ? .newData : .noData
        }
    }

    /// Handles an admitted live event from a silent push.
    ///
    /// A settled ask's notification goes at once, before the read and also
    /// without a connection. The computer sends a retraction right before it,
    /// but Apple can deliver the two the other way round, and then the
    /// retraction is refused because it is the older one.
    static func handleLiveEvent(
        _ event: LiveEvent, bridge: LiveUpdateBridge = .shared, log: PushWakeLog = .shared,
        withdraw: (_ askID: String) async -> Int
    ) async -> UIBackgroundFetchResult {
        var withdrew = false
        if case let .askResolved(askID, _) = event {
            let removed = await withdraw(askID)
            withdrew = removed > 0
            if withdrew { await log.record(.removed, askID: askID, removed: removed) }
        }
        // Returning before the read finishes lets iOS suspend the app before
        // it can apply the update. The bridge bounds the wait within the wake budget.
        let outcome: PushWakeLog.Outcome
        let result: UIBackgroundFetchResult
        switch await bridge.deliverAndWait(event) {
        case .fetched: (outcome, result) = (.liveEventFetched, .newData)
        case .unavailable: (outcome, result) = (.liveEventUnavailable, .noData)
        case .alreadyKnown: (outcome, result) = (.liveEventAlreadyKnown, .noData)
        case .failed: (outcome, result) = (.liveEventReadFailed, .failed)
        case .timedOut: (outcome, result) = (.liveEventTimedOut, .failed)
        }
        await log.record(outcome, askID: event.requestID)
        return withdrew ? .newData : result
    }

    /// Handles a tapped notification.
    ///
    /// Publishes the ask id the extension left in the payload; the routing is
    /// the app's, because resolving an ask id to a screen needs live fleet state
    /// the extension cannot reach.
    ///
    /// The id is only present when the extension decrypted a sealed payload, so
    /// its absence here means the notification carried nothing to open — a
    /// notification tapped with no id opens the app and stays put, which is
    /// correct rather than a failure to report.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        // Read here rather than inside the hop to the main actor: the response
        // is not Sendable, so only the extracted string may cross.
        let request = response.notification.request
        handleNotificationTap(request)
        // Called unconditionally and synchronously. iOS holds resources for the
        // response until this handler runs, and calling it inside the hop to the
        // main actor would tie that release to main-thread availability — so an
        // unrelated stall would look like a notification that never finished.
        completionHandler()
    }

    nonisolated func handleNotificationTap(
        _ request: UNNotificationRequest,
        enqueue: @escaping @MainActor @Sendable (NotificationTapRouting) -> Void = { routing in
            PushRegistrationReport.shared.enqueueTap(routing)
        }
    ) {
        let userInfo = request.content.userInfo
        let askID = userInfo[PushPayloadKeys.askID] as? String
        let routing = NotificationTapRouting(identifier: request.identifier, userInfo: userInfo,
            pairedComputerIDs: PairedComputerList.load().filter(\.isComplete).map(\.id))
        let claim = routing.claim
        // Recorded before anything is done with it, because this is the only
        // moment the evidence exists. The extension writes its stage into the
        // notification's own data, and a tapped notification leaves the delivered
        // list — so the report that reads that list can never answer a question
        // about a notification someone actually opened.
        let stage = userInfo[PushPayloadKeys.extensionStage] as? String
        let loggedID: String?
        switch claim {
        case let .ask(id), let .elicitation(id), let .review(id): loggedID = id
        case let .room(route): loggedID = "\(route.roomID):\(route.postSeq.map(String.init) ?? "-")"
        case let .securityNotice(push): loggedID = push.noticeID
        case .notice, .agentMessage, .confirmation: loggedID = nil
        case .nothing: loggedID = askID
        }
        Task {
            await PushWakeLog.shared.record(
                claim == .nothing ? .tapWithoutAsk : .tapOpened, askID: loggedID, stage: stage)
        }
        if claim != .nothing { Task { @MainActor in enqueue(routing) } }
    }

    /// Shows a notification that arrives while the app is in the foreground.
    ///
    /// iOS suppresses these by default, which would mean an ask raised while the
    /// reader is looking at another screen never appears at all.
    ///
    /// Also the arrival path for the VISIBLE live-update kinds — a delivery or
    /// a thread update — while the app is open. The banner is shown either
    /// way; additionally the sealed payload is opened and handed to the event
    /// pipeline, because the banner informs but cannot navigate, and the
    /// screen the reader is on would otherwise not learn of the change until
    /// its next poll.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        guard AppStores.current.reachesOutside else { return completionHandler([]) }
        // Read here rather than inside the hop: the notification is not
        // Sendable, so only the extracted blob may cross. The banner is not
        // held hostage to the decrypt — it completes at once, and the
        // pipeline delivery runs alongside.
        let blob = PushPayloadReader.sealedBlob(in: notification.request.content.userInfo)
        let identifier = notification.request.identifier
        if identifier.hasPrefix(StoppedMessageAlerts.identifierPrefix) {
            // The person is in the app, and the chat shows the message's mark.
            completionHandler([.list])
            return
        }
        guard let blob else {
            completionHandler([.banner, .sound])
            return
        }
        // Carried across the hop by hand. UIKit hands this closure over without a
        // Sendable guarantee, and the decision it settles cannot be made until a
        // local decrypt has run, so it has to travel. Calling it exactly once is
        // what makes that safe, and every path below does.
        let complete = PresentationDecision(completionHandler)
        Task {
            // The notification extension has normally accepted this push already
            // and raised its replay mark to the push's stamp, leaving a one-time
            // hand-off for it, so an equal stamp is accepted here only by
            // consuming that hand-off. A push the extension never ran for is
            // still above the mark and is judged by the strict rule.
            let outcome = await Self.admitAppPush(blob, requestIdentifier: identifier, rule: .consumingHandOff)
            // The room or the chat showed this before its alert arrived.
            if case let .opened(plaintext, _) = outcome, await SeenInApp.shared.seen.covers(plaintext: plaintext) {
                return complete([])
            }
            guard case let .opened(plaintext, _) = outcome,
                  let event = LiveEvent.fromSealedPlaintext(plaintext) else {
                if outcome == .refused(PushExtensionStage.notificationIDMismatch) {
                    complete([])
                } else {
                    // Other pushes keep their banner when there's no in-app notice.
                    complete([.banner, .sound])
                }
                return
            }
            await PushWakeLog.shared.record(.liveEvent, askID: event.requestID)
            let accepted = await MainActor.run { LiveUpdateBridge.shared.deliver(event) }
            complete(Self.foregroundPresentation(pipelineAccepted: accepted))
        }
    }

    /// Keep the app eligible to run until the synchronous replay transaction
    /// has released its shared-container lock. No network work uses this time.
    private nonisolated static func admitAppPush(
        _ blob: Data?, requestIdentifier: String? = nil, rule: PushReplayMarks.Rule = .strictlyNewer
    ) async -> AppPushOpening.Outcome {
        let task = await MainActor.run {
            UIApplication.shared.beginBackgroundTask(withName: "Check notification replay")
        }
        guard task != .invalid else {
            let stage = PushExtensionStage.replayBackgroundUnavailable
            // Failure history uses a shared-container lock too. Drop that
            // diagnostic when no background task was started.
            return .refused(stage)
        }
        let failure = PushFailureRecord()
        let result: AppPushOpening.Outcome
        let failureStage: String?
        if let blob {
            result = AppPushOpening.open(blob,
                sealingKeys: { try PushSealingKey.shared.privateKeys() },
                senderComputers: { try PairedComputerList.pushSenderRows() },
                marks: PushReplayMarks.shared(), requestIdentifier: requestIdentifier,
                rule: rule, failureRecord: failure)
            switch result {
            case .opened: failureStage = nil
            case let .refused(stage): failureStage = stage
            case .unopenable: failureStage = PushExtensionStage.decryptFailed
            }
        } else {
            result = .unopenable
            failureStage = PushExtensionStage.noSealedBlob
        }
        if let failureStage {
            failure.reached(failureStage)
            if case let .deliver(entry?) = failure.complete() { PushFailureHistory.shared()?.append(entry) }
        }
        await MainActor.run { UIApplication.shared.endBackgroundTask(task) }
        return result
    }

    @MainActor
    static func clearFailureHistory() {
        let task = UIApplication.shared.beginBackgroundTask(withName: "Clear notification history")
        guard task != .invalid else { return }
        defer { UIApplication.shared.endBackgroundTask(task) }
        PushFailureHistory.shared()?.clear()
    }

    /// How a decrypted foreground arrival is presented.
    ///
    /// NO BANNER once the pipeline has it. The reader is looking at the app,
    /// and the app has just been told the same thing the banner would say —
    /// it raises its own notice, on the screen being read, with somewhere to
    /// go. A system banner over that is the same news twice, one copy of
    /// which covers the screen it is about.
    ///
    /// Waiting for the delivery before deciding costs a Keychain read and an
    /// HPKE open, both local. Deciding first and suppressing unconditionally
    /// would silence a payload nothing could open.
    ///
    /// The banner stays when the pipeline did not take the event: before any
    /// surface has created it (during pairing, say), or while it has no store,
    /// nothing in the app will say anything, and suppressing the banner then
    /// means a new ask arrives with no sign at all.
    nonisolated static func foregroundPresentation(pipelineAccepted: Bool) -> UNNotificationPresentationOptions {
        pipelineAccepted ? [] : [.banner, .sound]
    }

    /// Carries a presentation completion handler across a concurrency hop.
    ///
    /// UIKit vends the handler without a Sendable guarantee, but whether to show a
    /// banner cannot be decided until a local decrypt has told us whether the app
    /// itself is about to say the same thing. Unchecked is honest here rather than
    /// convenient: the guarantee the compiler wants is one this type cannot prove
    /// and the callers do keep — the handler is invoked exactly once on every path.
    private struct PresentationDecision: @unchecked Sendable {
        private let handler: (UNNotificationPresentationOptions) -> Void

        init(_ handler: @escaping (UNNotificationPresentationOptions) -> Void) {
            self.handler = handler
        }

        func callAsFunction(_ options: UNNotificationPresentationOptions) {
            handler(options)
        }
    }

    /// Re-registers with APNs at every launch, once permission already exists.
    ///
    /// Apple issues a device token to a REGISTERED app, and reissues it after a
    /// restore, a reinstall and some upgrades. An app that registers only when a
    /// person taps something therefore holds a token that is correct until the
    /// day it silently is not, and the account plane keeps addressing pushes to
    /// an address Apple has retired.
    ///
    /// Registering when already authorised shows NO prompt — the permission
    /// question and the registration are separate acts, and only the first one
    /// interrupts anybody. So the prompt stays where it was, asked deliberately
    /// rather than at launch, and this covers every launch after it was granted.
    ///
    /// Refused when permission has not been granted, because registering there
    /// is what would raise the prompt this app deliberately does not raise at
    /// startup.
    @MainActor
    static func registerIfAlreadyPermitted() async {
        guard AppStores.current.reachesOutside else { return }
        let status = await UNUserNotificationCenter.current()
            .notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return }
        guard AppStores.current.reachesOutside else { return }
        #if canImport(UIKit)
        UIApplication.shared.registerForRemoteNotifications()
        #endif
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let hex = Self.hexToken(deviceToken)
        Task { @MainActor in
            PushRegistrationReport.shared.outcome = PushRegistrationProbe.describe(token: deviceToken)
            // Kept whole alongside the summary. The summary is what the screen
            // shows by default; this is what a push has to be addressed to, and
            // it exists nowhere else on the device.
            PushRegistrationReport.shared.deviceTokenHex = hex
        }
        // Published to the account plane, which is the only way a sender can
        // learn where to address this device.
        //
        // Done HERE rather than at enrollment because this is the only moment the
        // token is known: Apple issues it after registration and reissues it on
        // restore, reinstall and some upgrades, so a value captured during a
        // one-time ceremony would be silently wrong on a restored device.
        // The service keeps the last write, so publication follows callback
        // order and drops intermediate tokens that have not started writing.
        if AppStores.current.reachesOutside {
            _ = startPushRoutePublication(tokenHex: hex)
        } else {
            deferredRouteToken = hex
        }
    }

    /// An address assigned while the app couldn't publish it still belongs to the installed app.
    func publishDeferredRoute() {
        guard let token = deferredRouteToken else { return }
        deferredRouteToken = nil
        startPushRoutePublication(tokenHex: token)
    }

    /// Schedules publication. Callbacks inside enrollment must not wait for
    /// the task: the route may be deferred until enrollment finishes.
    @MainActor
    @discardableResult
    func startPushRoutePublication(
        tokenHex: String,
        publicationExclusion: PushRoutePublicationExclusion = .shared,
        keys: PushSealingKey = .shared,
        client: AccountClient = AccountClient(),
        readDeviceToken: @escaping @MainActor () -> String? = { [tokens = DeviceTokenStore()] in tokens.load() },
        publish: (@MainActor (String) async -> String)? = nil,
        report: @escaping @MainActor (String) -> Void = { PushRegistrationReport.shared.routeOutcome = $0 }
    ) -> Task<Void, Never> {
        let environment = environment
        let deletionGate = environment.deletionGate
        guard let accountGeneration = try? deletionGate.activeGeneration() else { return Task {} }
        let generation = UUID()
        routeGeneration = generation
        desiredRoute = RouteRequest(generation: generation, accountGeneration: accountGeneration, token: tokenHex,
                                    publish: publish ?? { token in
            await Self.publishPushRoute(tokenHex: token, keys: keys, client: client, readDeviceToken: readDeviceToken,
                                        deletionGate: deletionGate, accountGeneration: accountGeneration,
                                        sealingKeyReplaced: { [weak environment] in environment?.sealingKeyWasReplaced() })
        }, report: report)
        if let publishingRoute { return publishingRoute }
        let flight = Task { @MainActor in
            defer { publishingRoute = nil }
            while desiredRoute != nil {
                guard let lease = await publicationExclusion.acquire() else { return }
                defer { publicationExclusion.release(lease) }
                // Take the request only now: a newer APNs token may have
                // arrived while enrollment held the keys.
                guard let request = desiredRoute else { return }
                desiredRoute = nil
                guard !Task.isCancelled, (try? deletionGate.check(request.accountGeneration)) != nil else { continue }
                let outcome = await request.publish(request.token)
                if routeGeneration == request.generation,
                   (try? deletionGate.check(request.accountGeneration)) != nil, !Task.isCancelled {
                    request.report(outcome)
                }
            }
        }
        publishingRoute = flight
        return flight
    }

    /// The APNs token as the account plane expects it: lowercase hex.
    ///
    /// Named and tested rather than inlined, because nothing downstream can
    /// currently catch it being wrong. A base64 token would be accepted by
    /// registration, reach Apple percent-escaped, and come back 400
    /// BadDeviceToken — which is ALSO what a healthy token returns from the wrong
    /// gateway, so the fault would present as an environment misconfiguration and
    /// send a diagnostician to audit settings that were correct.
    static func hexToken(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }

    /// Registers this device's delivery route, or leaves the previous one intact.
    ///
    /// Silent about its failures on purpose. Nothing a person can do about a
    /// failed registration differs from what they would do about no notifications
    /// at all, and the account plane keeps the last route it was given — so a
    /// failed attempt costs a stale route rather than none. The outcome is
    /// readable on the connection screen for anyone diagnosing it.
    @MainActor
    private static func publishPushRoute(
        tokenHex: String, keys: PushSealingKey, client: AccountClient, readDeviceToken: () -> String?,
        deletionGate: AccountDeletionGate, accountGeneration: UUID, sealingKeyReplaced: @MainActor () -> Void
    ) async -> String {
        guard let bearer = readDeviceToken() else { return "not enrolled" }
        var client = client
        client.deletionGate = deletionGate
        do {
            let replaced = try await PushRoutePublisher.publish(
                deviceTokenHex: tokenHex, bearer: bearer, keys: keys, client: client) {
                try deletionGate.check(accountGeneration)
                try Task.checkCancellation()
            }
            if replaced { sealingKeyReplaced() }
            return "registered"
        } catch {
            return Self.routeFailure(error)
        }
    }

    /// Turns a registration refusal into something a person can act on.
    ///
    /// Registration ADJUDICATES rather than merely recording: the account plane
    /// compares the fingerprint against the sealing key held on this device's
    /// enrollment record, and refuses when they differ or when the record holds
    /// no key at all. That makes a failed registration the definitive answer to
    /// "can this device receive notifications" — but only if the answer is
    /// legible, and the raw code is not.
    ///
    /// A record missing its sealing key is incomplete and is repaired by
    /// enrolling again rather than by changing notification settings.
    nonisolated static func routeFailure(_ error: Error) -> String {
        let text = error.localizedDescription
        // The typed code first: the sentence carrying the refusal is the service's
        // to reword, and may not contain the code at all.
        let code = (error as? EnrollmentError)?.refusalCode
        if code == "key_mismatch" || text.contains("key_mismatch") {
            return "refused: this device's push key is not the one on its account "
                + "record. Re-enroll to repair it."
        }
        if code == "bad_environment" || text.contains("bad_environment") {
            return "refused: this build registered an APNs environment the server "
                + "does not recognise."
        }
        return "failed: \(text)"
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        Task { @MainActor in
            // The system's own text, unedited. It distinguishes a missing
            // entitlement from an unreachable APNs, and rewording it would
            // collapse causes that need different responses.
            PushRegistrationReport.shared.outcome = .failed(error.localizedDescription)
        }
    }
}
#endif
