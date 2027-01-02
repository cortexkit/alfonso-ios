import Foundation
import Intents
import SubcFed
import UserNotifications

/// A store that lives with a screen or with the app's environment instead of in
/// the container, but holds something of the account all the same.
@MainActor
protocol ForgetsAccount: AnyObject {
    func forgetAccount()
}

extension RoomLifecycleActions: ForgetsAccount {}
extension AttentionModel: ForgetsAccount {}
extension UserProfileStore: ForgetsAccount {}

extension AppStores {
    /// Forgets everything of the account that this phone was removed from: in
    /// memory first, since the same stores go on being used, then on disk and in
    /// the settings. Whatever was still being written is waited for.
    ///
    /// Repeating it does no harm. It throws when a file can't be deleted, and
    /// then the app must not go on to the sign-in page.
    ///
    /// Only for a removal. After an account was deleted the phone keeps its data.
    @MainActor func forgetAccount(alsoPins: Bool = false) async throws {
        // What waits to be sent.
        await outbox.stop()
        await compositions.forgetEverything()
        askDrafts.forgetAll()
        voiceRecordings.forgetAll()
        try reviews.forgetAccount()
        for store in storesElsewhere.allObjects { (store as? any ForgetsAccount)?.forgetAccount() }

        // Records of what was sent, approved or refused.
        await sentMessages.forgetAll()
        await sentPhotos.clear()
        vaultAnswers.forgetAll()
        catalogRequests.forgetAll()
        removedComputerKeyLists?.forgetInMemory()
        recoveryKeys.forgetAll()
        accountDeletion.forgetDeletedAccount()
        addedComputers.forget()
        AddComputerStore(folder: places.addingComputers).forget()
        updateRounds.clear()
        await attachmentRefusals.forgetAll()
        await pushWakes.forgetAll()
        await avatarFailures.forgetAll()
        callsUnderWay.forgetAll()

        // Copies of what the computers hold.
        await chatCopies.clear()
        toolDesigns.clear()
        await thumbnails.clear()
        await boards.clear()
        await rooms.clear()
        permissions.clear()
        catalogLists.clear()
        mailLists.clear()
        computerReadings.clear()
        avatarGenomes.clear()
        await catalogLogos.clear()
        catalogPluginFaces.clear()
        siteIcons.clear()
        sessionRoutes.forgetAll()
        agentFleet.clear()
        joinedLists.clear()
        for choices in headModelChoices.values { await choices.forgetAll() }
        for names in modelNames.values { await names.forgetAll() }
        headModelChoices = [:]
        modelNames = [:]
        computerPrograms = [:]

        // What is only in memory, or in settings that a store has read already.
        shareTargets.forgetAll { [weak self] in self.map { FedManagementClient.shareCaller(of: $0) } }
        seenInApp.forgetAll()
        configConsentKeys.forgetAll()
        agentCreatures.update([])
        chatLinks.setWaitingAsks([])
        await voiceWordLists.forget()
        thinkingLatency.forgetAll()
        pageGreetings.forgetAll()
        spentPairingCodes.forgetAll()
        chatLevels.picks?.forgetAgents()

        try await forgetFiles()
        let spared = alsoPins ? [] : KeptSettings.pins
        KeptSettings.forgetTheRest(in: settings, sparing: spared)
        if let groupSettings { KeptSettings.forgetTheRest(in: groupSettings, sparing: spared) }
        if self === Self.installed { Self.forgetTracesInSystem() }
    }

    @MainActor private func forgetFiles() async throws {
        let kept = Set(places.ofThePhone.map(\.lastPathComponent))
        let own = places.own, caches = places.caches.appendingPathComponent("Alfonso", isDirectory: true)
        try await written.erase()
        outbox.mayStartAgain()
        let writtenPlaces = [places.written, places.unsentDrafts]
        try Self.delete(places.ofTheAccount.filter { !writtenPlaces.contains($0) })
        // Beside the places that have a name, a few logs, and what earlier builds left.
        let managed = kept.union(writtenPlaces.map(\.lastPathComponent))
        try Self.delete(Self.contents(of: own).filter {
            !managed.contains($0.lastPathComponent) && !WrittenStore.isRecovered($0, for: places.written)
        } + [caches])

        guard let group = places.group() else { return }
        await connectionLog.forgetAll()
        try PushFailureHistory(fileURL: group.appendingPathComponent("push-failures.json")).forgetAll()
        try PushReplayMarks(fileURL: group.appendingPathComponent("push-replay-marks.json")).forgetAll()
        try Self.delete([group.appendingPathComponent("NotificationPictures", isDirectory: true)])
        guard let share = ShareFolder.folder(in: group) else { return }
        // The share sheet can be at work in its own process. Its ledger and its
        // list of computers are deleted by the library that locks them; the
        // locks themselves are empty files, and stay for whoever holds them.
        try await FedIdentityReset.eraseShareState(
            directory: FedShareDirectory(directoryURL: share), ledger: FedShareLedger(directoryURL: share))
        try Self.delete(Self.contents(of: share).filter { $0.pathExtension != "lock" })
    }

    private static func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    private static func delete(_ files: [URL]) throws {
        for file in files {
            do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
        }
    }

    /// What iOS keeps for the app outside its own folders: alerts, the people it
    /// suggests for sharing, and files opened or exported a moment ago.
    @MainActor private static func forgetTracesInSystem() {
        let notifications = UNUserNotificationCenter.current()
        notifications.removeAllDeliveredNotifications()
        notifications.removeAllPendingNotificationRequests()
        AgentInteractions().deleteAll()
        for file in contents(of: FileManager.default.temporaryDirectory) { try? FileManager.default.removeItem(at: file) }
    }

    /// Deletes the connection state kept under any other name than `namespace`.
    /// Earlier builds named the folder after a computer.
    ///
    /// SQLite must never lose a file under an open connection, so each folder's
    /// store is opened first: that fails while anybody else holds it, and then
    /// the phone hasn't left its account yet. The state under `namespace` itself
    /// is replaced by the library's own reset.
    func forgetConnectionState(exceptFor namespace: String) async throws {
        for folder in Self.contents(of: places.connectionState) where folder.lastPathComponent != namespace {
            let store = FedSQLiteStateStore(directoryURL: folder)
            do {
                _ = try await store.open(localPublicKey: Data(repeating: 0, count: 32))
            } catch let inUse as FedStateStoreInUse {
                throw inUse
            } catch {
                // It belongs to a key this phone no longer uses, and the failed
                // opening has let go of the files.
            }
            try await store.close()
            try Self.delete([folder])
        }
    }
}
