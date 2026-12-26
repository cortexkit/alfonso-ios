import Foundation
import UIKit

/// Draws the rich reply whose words are still coming in the open chat.
///
/// The library evaluates the reply up to its last whole component. The prose
/// behind that grows on the main thread, in the views it already has: to have
/// all of a reply evaluated again for each word takes hundreds of milliseconds
/// for a few kilobytes. A reply whose components this app doesn't have is
/// drawn as the readable text that the library makes from it, piece by piece.
@MainActor
final class RichReplyStream {
    var projectInformation: ProjectInformation? {
        didSet {
            guard projectInformation?.repository != oldValue?.repository else { return }
            drawn = nil
            evaluated = nil
            prose = nil
            readable = nil
            failedIDs.removeAll()
            builder.projectInformation = projectInformation
        }
    }

    /// The words drawn last. They have no `value` when they are drawn as
    /// Markdown.
    private var drawn: (words: TranscriptInFlightDisplay, width: CGFloat, value: RichReplyPrepared?)?
    /// The reply up to its last whole component.
    private var evaluated: (messageID: String, components: Int, value: RichReplyPrepared)?
    /// Makes the prose behind `evaluated`.
    private var prose: (messageID: String, width: CGFloat, components: Int, recipe: RichReplyLiveProse)?
    /// How many whole components the text has that was looked at last.
    private var counted: (text: String, components: Int)?
    /// The session that makes a reply readable, the text it has so far, and what
    /// it last made of it.
    private var readable: (messageID: String, width: CGFloat, session: UUID, text: String, value: RichReplyPrepared?)?
    /// The library lets one chat use only so much computing, and counts it
    /// here. It never refills an account, so each reply gets its own: with one for the whole
    /// chat, a chat open long enough would stop drawing live replies richly.
    private var account: (messageID: String, scope: OccipitalChatScope)?
    /// The replies that are drawn as Markdown, because a part of them couldn't
    /// be drawn.
    private var failedIDs: Set<String> = []
    private let builder = RichReplyStore()
    #if DEBUG
    /// Set by a test whose checks need every preparation of this stream to
    /// succeed. Its preparations then run with no deadline, so a busy machine
    /// can't push one past its budget and turn the reply into the plain-text
    /// fallback partway through. Other streams keep the budget.
    var preparesWithoutDeadlineForTesting = false
    private(set) var evaluationsForTesting = 0
    /// Lets a test exhaust a reply's account before preparing a different reply.
    var scopeForTesting: OccipitalChatScope? { account?.scope }
    #endif

    isolated deinit {
        let session = readable?.session, scope = account?.scope
        Task {
            if let session { await OccipitalEngine.shared.closeReplyStream(session) }
            if let scope { await OccipitalEngine.shared.closeChat(scope) }
        }
    }

    /// Whether these words have to be prepared before their row is drawn.
    func needsPreparation(_ display: TranscriptInFlightDisplay, width rowWidth: CGFloat) -> Bool {
        needsPreparation(linked(display), at: Self.width(of: display, rowWidth: rowWidth))
    }

    private func needsPreparation(_ words: TranscriptInFlightDisplay, at width: CGFloat) -> Bool {
        guard !words.text.isEmpty, width > TranscriptRowView.horizontalPadding * 2,
              stamp(words) != nil, !failedIDs.contains(words.messageID) else { return false }
        return drawn?.words != words || drawn?.width != width
    }

    /// What the row draws: nil for words that are drawn as Markdown.
    func prepared(for display: TranscriptInFlightDisplay, width rowWidth: CGFloat) -> RichReplyPrepared? {
        let words = linked(display)
        guard stamp(words) != nil, let drawn, drawn.words == words,
              drawn.width == Self.width(of: display, rowWidth: rowWidth) else { return nil }
        return drawn.value
    }

    /// Prepares the words at once when only prose has come since the last
    /// evaluation, and leaves everything above that prose untouched. False
    /// when it takes `prepare`. `textView` gives the view that shows a part of
    /// the prose already.
    @discardableResult
    func grow(_ display: TranscriptInFlightDisplay, width rowWidth: CGFloat,
              textView: ((Int, Int) -> SelectableMarkdownTextView?)? = nil) -> Bool {
        let words = linked(display), width = Self.width(of: display, rowWidth: rowWidth)
        guard needsPreparation(words, at: width), hasComponents(for: words) else { return false }
        let start = evaluated.flatMap {
            $0.messageID == words.messageID && $0.value.width == width && words.text.hasPrefix($0.value.sourceText) ? $0 : nil
        }
        let components = components(in: words.text)
        guard components == start?.components ?? 0 else { return false }
        if prose?.messageID != words.messageID || prose?.width != width || prose?.components != components {
            prose = RichReplyLiveProse(anchor: start?.value, width: width, messageID: words.messageID)
                .map { (words.messageID, width, components, $0) }
        }
        let value = prose?.recipe.grow(text: words.text, textView: textView)
        if value == nil { failedIDs.insert(words.messageID) }
        drawn = (words, width, value.map(Self.live))
        return true
    }

    /// Prepares words that hold a new component.
    func prepare(_ display: TranscriptInFlightDisplay, width rowWidth: CGFloat) async {
        #if DEBUG
        if preparesWithoutDeadlineForTesting, !OccipitalEngine.deadlinesOffForTesting {
            // Everything below inherits the setting along with the engine calls it makes.
            await OccipitalEngine.$deadlinesOffForTesting.withValue(true) { await prepare(display, width: rowWidth) }
            return
        }
        #endif
        let words = linked(display), width = Self.width(of: display, rowWidth: rowWidth)
        guard needsPreparation(words, at: width), let stamp = stamp(words),
              let digest = PushAppDelegate.richUIVersion?.catalog.digest else { return }
        let started = ContinuousClock.now
        let deadline = started + OccipitalEngine.preparationBudget
        let isRich = hasComponents(for: words)
        let value = isRich
            ? await evaluate(words, stamp: stamp, width: width, digest: digest, started: started, deadline: deadline)
            : await read(words, stamp: stamp, width: width, digest: digest, started: started, deadline: deadline)
        if let value, isRich { evaluated = (words.messageID, components(in: words.text), value) }
        if value == nil { failedIDs.insert(words.messageID) }
        drawn = (words, width, value.map(Self.live))
    }

    private func evaluate(_ words: TranscriptInFlightDisplay, stamp: RichReplyStamp, width: CGFloat, digest: String,
                          started: ContinuousClock.Instant, deadline: ContinuousClock.Instant) async -> RichReplyPrepared? {
        #if DEBUG
        evaluationsForTesting += 1
        #endif
        guard let session = await openSession(for: words, stamp: stamp, width: width, deadline: deadline) else { return nil }
        // Ending the session sends the text itself. As a chunk, the library
        // would first draw it provisionally, byte by byte.
        let execution = await OccipitalEngine.shared.finishReplyStream(session, tail: Data(words.text.utf8), deadline: deadline)
        let value = await OccipitalEngine.$preparationDeadline.withValue(deadline) {
            await builder.prepareRevision(
                execution, text: words.text, entryID: Self.entryID(words), width: width,
                network: .unknown, expectedDigest: digest, started: started, plainTextOnly: false)
        }
        return OccipitalEngine.hasPassed(deadline) ? nil : value
    }

    private func read(_ words: TranscriptInFlightDisplay, stamp: RichReplyStamp, width: CGFloat, digest: String,
                      started: ContinuousClock.Instant, deadline: ContinuousClock.Instant) async -> RichReplyPrepared? {
        let engine = OccipitalEngine.shared
        if let open = readable, open.messageID != words.messageID || open.width != width || !words.text.hasPrefix(open.text) {
            readable = nil
            Task { await engine.closeReplyStream(open.session) }
        }
        if readable == nil, let session = await openSession(for: words, stamp: stamp, width: width, deadline: deadline) {
            readable = (words.messageID, width, session, "", nil)
        }
        guard let open = readable, !OccipitalEngine.hasPassed(deadline) else { return nil }
        let execution = await engine.appendReplyStream(
            open.session, bytes: Data(words.text.utf8.dropFirst(open.text.utf8.count)), deadline: deadline)
        readable?.text = words.text
        guard RichReplyStore.isRichExecution(execution), !OccipitalEngine.hasPassed(deadline) else {
            readable = nil
            Task { await engine.closeReplyStream(open.session) }
            return nil
        }
        // The library answers null while a piece has nothing to show yet, such
        // as a tag that is held until its paragraph closes. The text that
        // stands already stays then.
        let revision = execution.calls.last?.response.flatMap(RichJSON.parse)
        if revision == .null || revision?["tree"]?["k"]?.array?.isEmpty == true {
            return readable?.value ?? builder.preparePlainText(
                "", text: words.text, entryID: Self.entryID(words), width: width, network: .unknown, expectedDigest: digest)
        }
        let value = await OccipitalEngine.$preparationDeadline.withValue(deadline) {
            await builder.prepareRevision(
                execution, text: words.text, entryID: Self.entryID(words), width: width,
                network: .unknown, expectedDigest: digest, started: started, plainTextOnly: true)
        }
        readable?.value = value
        return value
    }

    private func openSession(for words: TranscriptInFlightDisplay, stamp: RichReplyStamp, width: CGFloat,
                             deadline: ContinuousClock.Instant) async -> UUID? {
        let engine = OccipitalEngine.shared
        if let old = account, old.messageID != words.messageID {
            account = nil
            Task { await engine.closeChat(old.scope) }
        }
        if account == nil, case let .ready(scope) = await engine.openChat(deadline: deadline) {
            account = (words.messageID, scope)
        }
        guard let scope = account?.scope, !OccipitalEngine.hasPassed(deadline),
              case let .ready(session) = await engine.openReplyStream(
                  stamp: #"{"dialect":"\#(stamp.dialect)"}"#,
                  layout: RichComponentMeasure.layoutJSON(
                      width: width - 2 * TranscriptRowView.horizontalPadding, network: .unknown),
                  in: scope, deadline: deadline) else { return nil }
        return session
    }

    /// The text's whole components. Only a tag's end can add one, so most
    /// words don't need another look at the text.
    private func components(in text: String) -> Int {
        if let counted, text.hasPrefix(counted.text),
           !text.utf8.dropFirst(counted.text.utf8.count).contains(UInt8(ascii: ">")) { return counted.components }
        let found = LiveRevealMarkdown.componentSpans(in: text).count { $0.complete }
        counted = (text, found)
        return found
    }

    private func stamp(_ words: TranscriptInFlightDisplay) -> RichReplyStamp? {
        RichReplyEligibility.knownDialect(words.richUi)
    }

    /// Whether this app has the components that the reply is written with.
    private func hasComponents(for words: TranscriptInFlightDisplay) -> Bool {
        RichReplyEligibility.validated(words.richUi, expectedDigest: PushAppDelegate.richUIVersion?.catalog.digest) != nil
    }

    /// Only the words are prepared. How the level draws their row doesn't
    /// change their layout.
    private func linked(_ display: TranscriptInFlightDisplay) -> TranscriptInFlightDisplay {
        TranscriptInFlightDisplay(text: display.text, messageID: display.messageID, richUi: display.richUi)
            .referenceLinked(project: projectInformation)
    }

    /// The width the words are laid out at, as their row's will be when all of
    /// them are there (`RichReplyStore.preparationWidth(for:rowWidth:)`).
    static func width(of display: TranscriptInFlightDisplay, rowWidth: CGFloat) -> CGFloat {
        display.bubbled ? ChatReplyBubble.preparationWidth(rowWidth) : rowWidth
    }

    private static func entryID(_ words: TranscriptInFlightDisplay) -> String { "live:\(words.messageID)" }

    private static func live(_ value: RichReplyPrepared) -> RichReplyPrepared {
        var value = value
        value.isLive = true
        return value
    }
}
