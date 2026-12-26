import Foundation

/// Records every silent push this device was woken for, and what came of it.
///
/// A silent push leaves no trace by design: the app wakes, acts, and is suspended
/// again, with nothing on screen and no one watching. So a withdrawal that fails
/// is indistinguishable from one that was never sent — and both look exactly like
/// a notification that simply stayed put.
///
/// The distinction matters to two parties. The reader sees a stale question on the
/// lock screen and cannot know whether their phone ignored it or nothing was sent.
/// The sender is told only that the notification service accepted the push, which
/// says nothing about whether a device acted on it. Neither end can answer this
/// alone, and this is the only end that observes the outcome.
///
/// Deliberately LOCAL and read on demand, following the attachment refusal record:
/// the population is one device, and a wire call whose purpose is to report a
/// background non-event would cost more than the answer is worth.
///
/// Written to disk, because a woken app is suspended moments later and iOS
/// terminates backgrounded processes freely. An in-memory record would be empty by
/// the time anyone looked, and an empty record reads as "this never happened" —
/// which is the exact ambiguity this exists to remove.
actor PushWakeLog {
    static var shared: PushWakeLog { AppStores.current.pushWakes }

    private let fileURL: URL
    private var loaded = false
    private var entries: [Entry] = []

    /// Keeps the newest wakes only.
    ///
    /// Sized for reading a recent episode rather than for history: at the measured
    /// rate of withdrawals this is several days, and a bound stops an unnoticed
    /// delivery loop growing the file without limit.
    private static let limit = 100

    init(directory: URL? = nil) {
        let base = directory ?? AppStores.current.places.own
        self.fileURL = base.appendingPathComponent("push-wakes.json")
    }

    /// What a wake amounted to.
    ///
    /// Each case is a different party's problem, which is the reason they are not
    /// collapsed into succeeded/failed: `unopenable` is a key or version mismatch,
    /// `noMatch` means the sender withdrew something this device never displayed,
    /// and `removed` is the working path. A single "processed" verdict spanning all
    /// three would recreate the ambiguity that made a report necessary.
    enum Outcome: String, Codable, Sendable {
        /// A notification was withdrawn.
        case removed
        /// The withdrawal named a question this device is not displaying. Ordinary
        /// on its own — the notification may have been cleared already — and a
        /// symptom only if it becomes the common case.
        case noMatch
        /// The payload would not decrypt. A key mismatch, a superseded key, or a
        /// version this build does not know; the payload cannot say which.
        case unopenable
        /// A version 2 push was refused, with the reason recorded as its stage
        /// (`AuthenticatedPushRefusal.stage`): for example a sender key no
        /// stored computer holds, or a stamp already seen. Nothing was removed
        /// or refetched for it.
        case refused
        /// The payload opened and asked for something this build does not act on.
        /// Expected when the sender adds an instruction ahead of the app.
        case notActionable
        /// A foreground live event, or a wake recorded before refetch outcomes
        /// were tracked. Says only that the payload opened, not that a read finished.
        case liveEvent
        /// The live event's refetch completed and the result was applied.
        case liveEventFetched
        /// There was no pipeline or store for the live event.
        case liveEventUnavailable
        /// The pipeline was already handling this change or knew newer state.
        case liveEventAlreadyKnown
        /// The live event's refetch could not read the ask.
        case liveEventReadFailed
        /// The wake's wait expired before the refetch finished.
        case liveEventTimedOut
        /// The push carried no sealed payload at all.
        case noPayload
        /// A notification was TAPPED and named a question to open.
        ///
        /// Recorded because the evidence for a tap is otherwise unreadable: the
        /// stage marker lives in the notification's own data, and tapping removes
        /// it from the delivered list — so by the time anyone looks, the one
        /// notification they want to inspect is the one that can no longer be
        /// read.
        case tapOpened
        /// A notification was tapped and carried NO question to open.
        ///
        /// Distinct from `tapOpened` because it indicts a different leg: the id is
        /// attached by the extension after it opens the payload, so its absence
        /// means the extension did not run or did not get that far — while the tap
        /// itself plainly worked.
        case tapWithoutAsk
    }

    struct Entry: Codable, Equatable, Sendable {
        let at: Date
        let outcome: Outcome
        /// The question named by the withdrawal, when it named one.
        ///
        /// Recorded because "removed 1" is not answerable without it: reconciling a
        /// specific withdrawal against a specific notification is the whole question
        /// being asked. It is this device's own identifier, already present in the
        /// notification it refers to, and never leaves the device.
        let askID: String?
        /// How many notifications were removed, which is not always one: a question
        /// asked, withdrawn, and asked again leaves several.
        let removed: Int
        /// How far the notification extension got, as it recorded on the
        /// notification itself.
        ///
        /// Optional because the silent-withdrawal path has no extension stage to carry.
        var stage: String?
    }

    func record(
        _ outcome: Outcome, askID: String? = nil, removed: Int = 0, stage: String? = nil
    ) {
        load()
        entries.append(
            Entry(at: Date(), outcome: outcome, askID: askID, removed: removed, stage: stage))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        save()
    }

    func forgetAll() {
        loaded = true
        entries = []
        try? FileManager.default.removeItem(at: fileURL)
    }

    func all() -> [Entry] {
        load()
        return entries
    }

    /// Reads the record once per process. A read failure leaves it empty rather
    /// than throwing: refusing to show a diagnostic because its history is
    /// unreadable is worse than showing an incomplete one.
    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        entries = (try? decoder.decode([Entry].self, from: data)) ?? []
    }

    /// A write failure is swallowed: this runs inside a background wake with a
    /// short budget, and failing here would abandon the removal that is the actual
    /// work in order to report on it.
    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    /// A reading for the connection screen.
    ///
    /// Empty states that no silent push has ever woken this device, which is the
    /// answer worth being able to give plainly. It separates "the mechanism is not
    /// reaching this phone" from "it arrives and does not work" — and those belong
    /// to different people.
    func summary() -> String {
        load()
        guard let newest = entries.last else {
            return "No notification has reached this device."
        }
        var counts: [Outcome: Int] = [:]
        for entry in entries { counts[entry.outcome, default: 0] += 1 }

        let tally = counts
            .sorted { $0.value == $1.value ? $0.key.rawValue < $1.key.rawValue : $0.value > $1.value }
            .map { "\($0.value)× \($0.key.rawValue)" }
            .joined(separator: ", ")

        let stamp = DateFormatter()
        stamp.dateFormat = "d MMM HH:mm"
        // The newest entry's stage is named rather than left to the tally, because
        // it is the whole diagnostic for a tapped notification: the tally says a
        // tap carried no question, and the stage says which leg failed to attach
        // one. Only the newest, since that is the notification someone just opened
        // and came here to ask about.
        let leg = newest.stage.map { " · \($0)" } ?? ""
        let named = newest.askID.map { " · \($0)" } ?? ""
        return """
            \(entries.count) wake(s): \(tally)
            latest \(stamp.string(from: newest.at)) · \(newest.outcome.rawValue)\(leg)\(named)
            """
    }
}
