import Foundation
import OSLog
import UIKit

/// The first reason a turn fell back to Markdown, for the debug log.
/// Only the first is kept: one line per fallback. Never carries reply
/// text, only the entry id and a reason code. A plain locked box (rather
/// than actor state) because the prose serializer that fills it is
/// synchronous and nonisolated, while every actual use stays on the main
/// actor.
final class RichRefusal: @unchecked Sendable {
    private let lock = NSLock()
    private var _code: String?
    func note(_ code: String) {
        lock.lock()
        if _code == nil { _code = code }
        lock.unlock()
    }
    var code: String? {
        lock.lock()
        defer { lock.unlock() }
        return _code
    }
}

/// One component block of a rich reply: the model with the box the library
/// measured, the row's network, and for a callout with Markdown children
/// the prose section drawn inside it.
struct RichReplyBlock {
    var component: RichComponent
    var box: RichMeasuredBox
    var network: RichNetwork
    /// A callout's Markdown children as a prose section at the callout's
    /// content width, or nil for every other component.
    var prose: RichProseSection?
    /// Those children's plain words, for the text form.
    var proseText: String?
    /// The measurement's layout key from the block's measuring call.
    /// Stored beside the block because only the measuring call sees it;
    /// the model above keeps what the view draws.
    var cacheKey: String
}

/// One segment of a rich reply row: a prose section through the Markdown
/// path, or a component block through its component view.
enum RichReplySegment {
    case prose(RichProseSection)
    case markdown(text: String, height: CGFloat)
    case block(RichReplyBlock)
}

/// A rich reply row, prepared before its snapshot applies: the segments it
/// draws with the height it draws at. Immutable, so a laid-out row can be
/// checked against exactly what was promised.
struct RichReplyPrepared {
    var diagrams: ChatDiagrams? = nil
    var plainTextOnly = false
    /// VoiceOver text when the readable export has to be drawn literally.
    var plainText: String? = nil
    /// Identifies the revision, independently of the layout-input cache key.
    var revisionID = UUID()
    /// The entry this was prepared for.
    var entryID: String
    /// The text it was prepared from. A turn served again with different
    /// words is a different preparation, even under the same identity.
    var sourceText: String
    /// The row width it was prepared at.
    var width: CGFloat
    /// The measurement's layout key: the catalog key the row was measured
    /// under (catalog digest, layout version, network and placement with
    /// the width). Two preparations share it only when every one of those
    /// matches.
    var cacheKey: String
    var segments: [RichReplySegment]
    /// Evaluated content, citation numbering and the measurement environment.
    var segmentKeys: [String] = []
    var liveProseIndex: Int? = nil
    /// Made while the reply's words were still coming (`RichReplyStream`). The
    /// finished reply is prepared anew: its links open, and its diagrams are
    /// drawn.
    var isLive = false
    var height: CGFloat
}

/// Prepares stamped assistant turns through the engine and remembers the
/// result for the row's height and drawing. One store per open chat: the
/// chat account it prepares under is freed with it, and a turn that falls
/// back to Markdown stays Markdown for the rest of that chat session.
/// One preparation's answer, shared between the refresh that started it
/// and the refreshes that join it. Written once, when its task finishes,
/// and afterwards only read; the lock covers the handover, and every use
/// stays on the main actor.
final class InFlightResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: RichReplyPrepared??

    func set(_ value: RichReplyPrepared?) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func get() -> RichReplyPrepared? {
        lock.lock()
        defer { lock.unlock() }
        return value ?? nil
    }
}

@MainActor
final class RichReplyStore {
    var projectInformation: ProjectInformation? {
        didSet {
            guard projectInformation?.repository != oldValue?.repository else { return }
            preparedByID.removeAll()
            legacyIDs.removeAll()
            settled.removeAll()
        }
    }
    /// The chat's linked turns, kept between redraws so a redraw links only
    /// the turns whose words changed.
    private let links = TranscriptReferenceMemo()
    /// Turns last found prepared, by entry id: the words they were found
    /// with, the width asked about, and the preparation that answered.
    /// While those still hold, a redraw skips the turn without linking it
    /// or looking through its preparations again.
    private struct SettledTurn {
        let text: String
        let width: CGFloat
        let preparedWidth: CGFloat
        let sourceText: String
    }
    private var settled: [String: SettledTurn] = [:]
    /// How many turns `unpreparedTurns` checked against their preparations
    /// instead of skipping as settled. Tests read it.
    private(set) var preparedTurnChecks = 0
    /// How many turns this store linked anew. Tests read it.
    var referenceLinkCount: Int { links.linkedCount }
    /// The preparations by entry id and row width. A width change
    /// re-prepares rather than reusing another width's boxes, and the old
    /// width's answer stays until then as the interim height.
    private var preparedByID: [String: [CGFloat: RichReplyPrepared]] = [:] { didSet { preparationRevision &+= 1 } }
    private(set) var preparationRevision = 0
    private var legacyIDs: Set<String> = []
    /// Entry ids a preparation settled since the last snapshot, so the
    /// next one renders them again. Drained by each snapshot, whether or
    /// not it reconfigures them.
    private var unreported: Set<String> = []
    /// Preparations running now, by turn, words and width. An overlapping
    /// refresh joins the running task instead of queueing the same engine
    /// calls a second time. The task itself carries no value (the prepared
    /// model is not Sendable); it records its answer in its result box,
    /// which the joiners read after it completes.
    private var inFlight: [String: (task: Task<Void, Never>, result: InFlightResult)] = [:]
    private(set) var scope: OccipitalChatScope?
    private var expectedDigest: String?
    /// How many engine preparations started (as opposed to joined). The
    /// tests read it to prove overlapping refreshes share one preparation.
    private(set) var startedTaskCount = 0
    /// The scope opening in flight, if any. Overlapping refreshes join it
    /// instead of opening a second chat account, only one of which the
    /// store would ever free.
    private var openingScope: Task<OccipitalChatScope?, Never>?

    deinit {
        // The chat account is freed when its chat closes. The close waits
        // for no caller: the accounts keep a turn's in-flight calls alive
        // until their own worker returns.
        let scope = scope
        if scope != nil {
            Task { await OccipitalEngine.shared.closeChat(scope!) }
        }
    }

    /// The prepared row for an entry, when it was prepared from these
    /// exact words at this width. A changed turn or a new width prepares
    /// again rather than drawing stale geometry.
    func prepared(
        for message: AgentTranscriptMessage, entryID: String, width: CGFloat
    ) -> RichReplyPrepared? {
        preparedEntry(for: message, entryID: entryID, width: width)?.value
    }

    /// The prepared row with the width it is filed under.
    private func preparedEntry(
        for message: AgentTranscriptMessage, entryID: String, width: CGFloat
    ) -> (key: CGFloat, value: RichReplyPrepared)? {
        // A turn with no preparation at this width has nothing to compare
        // its words against, so it is not linked at all.
        guard let prepared = preparedByID[entryID]?.first(where: { abs($0.key - width) <= 0.5 })
        else { return nil }
        let message = links.linked(message, id: entryID, project: projectInformation)
        guard !prepared.value.isLive, prepared.value.sourceText == message.text else { return nil }
        return prepared
    }

    /// The preparation a row draws at a collection width: a live display
    /// row's own words, or the turn prepared at the width its text lays out
    /// in (a reply bubble's text is narrower than the row). The row is built
    /// from it and its height is answered from it, so a row is never measured
    /// from one layout and drawn from another.
    func preparedForRow(_ entry: AlfonChatEntry, width: CGFloat) -> RichReplyPrepared? {
        if case let .display(_, display) = entry {
            return prepared(text: display.text, entryID: entry.id, width: RichReplyStream.width(of: display, rowWidth: width))
        }
        guard let message = entry.replyTurn else { return nil }
        return prepared(for: message, entryID: entry.id, width: Self.preparationWidth(for: entry, rowWidth: width))
    }

    /// The width a turn's preparation is filed under for a row of this width.
    static func preparationWidth(for entry: AlfonChatEntry, rowWidth: CGFloat) -> CGFloat {
        entry.drawsReplyBubble ? ChatReplyBubble.preparationWidth(rowWidth) : rowWidth
    }

    /// A prepared row from another width, for the interim while a width
    /// change re-prepares: the row keeps drawing that preparation until the
    /// new one lands, so it keeps that height too. Serving the nearest
    /// committed height keeps the row stable instead of collapsing it to a
    /// Markdown estimate it never had; the re-preparation replaces it right
    /// after. A turn this store won't prepare (not stamped, or its
    /// preparation failed) draws as Markdown, so it gets none: a preparation
    /// left under its id while its words streamed in live would measure it
    /// from a layout it never draws.
    func stalePrepared(for entry: AlfonChatEntry, message: AgentTranscriptMessage, width: CGFloat) -> RichReplyPrepared? {
        guard !legacyIDs.contains(entry.id),
              RichReplyEligibility.preparationStamp(for: message, expectedDigest: digest()) != nil
                || (message.role == "assistant" && ChatDiagrams.mayContainDiagram(message.text)) else { return nil }
        let key = Self.preparationWidth(for: entry, rowWidth: width)
        return preparedByID[entry.id]?.min(by: { abs($0.key - key) < abs($1.key - key) })?.value
    }

    func isLegacy(_ entry: AlfonChatEntry) -> Bool { isLegacy(id: entry.id) }
    func isLegacy(id: String) -> Bool { legacyIDs.contains(id) }

    func prepared(text: String, entryID: String, width: CGFloat) -> RichReplyPrepared? {
        let text = TextReferenceLinks.markdown(text, project: projectInformation, transient: true, tableLinks: false)
        guard let answer = preparedByID[entryID]?[width], answer.sourceText == text else { return nil }
        return answer
    }

    /// Drops preparations whose words changed out from under them. Rows
    /// outside the drawn window keep theirs: they are still the same words.
    func noteApplied(_ entries: [AlfonChatEntry]) {
        links.prune(keeping: entries)
        guard !preparedByID.isEmpty else { return }
        // Only turns with a preparation are linked, and through the memo, so
        // an unchanged turn costs a lookup rather than a pass over its text.
        var texts: [String: String] = [:]
        for entry in entries {
            guard let message = entry.replyTurn else { continue }
            let id = entry.id
            guard preparedByID[id] != nil else { continue }
            texts[id] = links.linked(message, id: id, project: projectInformation).text
        }
        for (id, current) in texts {
            guard let widths = preparedByID[id] else { continue }
            let kept = widths.filter { $0.value.sourceText == current }
            guard kept.count != widths.count else { continue }
            preparedByID[id] = kept.isEmpty ? nil : kept
        }
    }

    /// The entry ids a preparation settled since the last snapshot, so the
    /// next one renders them again. Drained by each snapshot, whether or
    /// not it reconfigures them.
    func takeUnreported() -> Set<String> {
        defer { unreported = [] }
        return unreported
    }
    /// Stamped turns and possible diagram fences without a layout at this
    /// width, excluding turns already resting on a fallback.
    ///
    /// Runs on every redraw over every drawn row, so each check is ordered
    /// cheapest first: the stamp reads only the turn's fields, never its
    /// words, and a turn still prepared from the same words is skipped
    /// without linking it again.
    func unpreparedTurns(in entries: [AlfonChatEntry], width: CGFloat) -> [AlfonChatEntry] {
        guard width > 0 else { return [] }
        let expectedDigest = digest()
        var turns: [AlfonChatEntry] = []
        for entry in entries {
            guard let message = entry.replyTurn else { continue }
            // Linking changes only the words, so the stamp is the same on
            // the stored turn and on its linked copy.
            guard RichReplyEligibility.preparationStamp(for: message, expectedDigest: expectedDigest) != nil
                || (message.role == "assistant" && ChatDiagrams.mayContainDiagram(message.text))
            else { continue }
            let id = entry.id
            guard !legacyIDs.contains(id) else { continue }
            if let mark = settled[id], mark.width == width, mark.text == message.text,
               preparedByID[id]?[mark.preparedWidth]?.sourceText == mark.sourceText {
                continue
            }
            preparedTurnChecks += 1
            if let prepared = preparedEntry(for: message, entryID: id, width: width) {
                settled[id] = SettledTurn(
                    text: message.text, width: width,
                    preparedWidth: prepared.key, sourceText: prepared.value.sourceText)
                continue
            }
            let linked = links.linked(message, id: id, project: projectInformation)
            if case .message(let turn, var part) = entry {
                part.text = linked.text
                turns.append(.message(turn, part))
            } else {
                turns.append(.turn(linked))
            }
        }
        return turns
    }

    /// Prepares every unprepared stamped turn. Turns already being
    /// prepared by an overlapping refresh join that work instead of
    /// starting it again: the engine calls run once per (turn, words,
    /// width) however many refreshes overlap. The snapshot that follows
    /// renders the settled ids again through `takeUnreported`, so it
    /// measures the new answers. Returns the settled entry ids.
    func prepare(_ entries: [AlfonChatEntry], width: CGFloat) async -> Set<String> {
        let turns = unpreparedTurns(in: entries, width: width)
        guard !turns.isEmpty else { return [] }
        for entry in turns {
            guard let message = entry.replyTurn else { continue }
            let key = entry.id + "\n" + String(describing: width) + "\n" + message.text
            if let running = inFlight[key] {
                await running.task.value
                if running.result.get() == nil, !keepsLive(entry.id, text: message.text, width: width) {
                    legacyIDs.insert(entry.id)
                }
            } else {
                let turn = message
                let turnID = entry.id
                let result = InFlightResult()
                let task = Task {
                    result.set(await self.prepareTurn(turn, entryID: turnID, width: width))
                }
                inFlight[key] = (task, result)
                startedTaskCount += 1
                await task.value
                inFlight.removeValue(forKey: key)
                if result.get() == nil, !keepsLive(entry.id, text: message.text, width: width) {
                    legacyIDs.insert(entry.id)
                }
            }
            unreported.insert(entry.id)
        }
        return unreported
    }

    /// A reply that couldn't be prepared when all of it was there stays as it
    /// was drawn while its last words came. False when it wasn't drawn then.
    private func keepsLive(_ id: String, text: String, width: CGFloat) -> Bool {
        guard let live = preparedByID[id]?[width], live.isLive, live.sourceText == text else { return false }
        preparedByID[id]?[width]?.isLive = false
        return true
    }

    /// The embedded catalog's digest the stamps are checked against. Read
    /// once from the startup handshake, never by calling into the library
    /// again: the library's version call runs exactly once, at startup
    /// (`PushAppDelegate.richUIVersion`), and a source-scan test counts it.
    private func digest() -> String? {
        if let expectedDigest { return expectedDigest }
        expectedDigest = PushAppDelegate.richUIVersion?.catalog.digest
        return expectedDigest
    }

    private func openScope() async -> Bool {
        if scope != nil { return true }
        if let openingScope {
            guard let opened = await openingScope.value else { return false }
            scope = opened
            return true
        }
        let task = Task { () -> OccipitalChatScope? in
            if case .ready(let opened) = await OccipitalEngine.shared.openChat() { return opened }
            return nil
        }
        openingScope = task
        guard let opened = await task.value else {
            openingScope = nil
            return false
        }
        openingScope = nil
        scope = opened
        return true
    }

    func close() async {
        if let scope {
            self.scope = nil
            await OccipitalEngine.shared.closeChat(scope)
        }
    }

    /// Whether an engine execution authorises a rich row: every call
    /// answered ok and nothing expired. Any budget miss, refusal,
    /// rejection or library error falls back to the Markdown row, which is
    /// the bounded text the reader would have seen before rich rows.
    static func isRichExecution(_ execution: OccipitalExecution) -> Bool {
        execution.legacyReason == nil
            && !execution.calls.isEmpty
            && execution.calls.allSatisfy { $0.status == .ok }
    }

    private static let logger = Logger(subsystem: "io.cortexkit.alfonso", category: "rich-reply")

    /// Logs one line per fallback at debug level: the entry id and a
    /// reason code, never reply text — so a future fallback can be
    /// diagnosed from the log alone, with no temporary code.
    private func fallback(_ reason: String, entryID: String) -> RichReplyPrepared? {
        Self.logger.debug("fallback \(entryID, privacy: .public) \(reason, privacy: .public)")
        return nil
    }

    private func prepareTurn(
        _ message: AgentTranscriptMessage, entryID: String, width: CGFloat
    ) async -> RichReplyPrepared? {
        let text = message.text
        guard !text.isEmpty else { return fallback("empty-text", entryID: entryID) }
        let contentWidth = width - 2 * TranscriptRowView.horizontalPadding
        guard contentWidth > 0 else { return fallback("no-width", entryID: entryID) }
        // The first diagram can need a cold font lookup. Do it off the main
        // actor and before starting the rich engine's own time budget.
        let diagrams = ChatDiagrams.mayContainDiagram(text)
            ? await ChatDiagrams.Layout.shared.prepare(text, width: contentWidth) : nil
        guard let expectedDigest = digest(),
              let stamp = RichReplyEligibility.preparationStamp(for: message, expectedDigest: expectedDigest) else {
            // A Markdown fence is not permission to evaluate rich components.
            let height = AgentTurnBodyView.height(for: text, width: contentWidth, diagrams: diagrams)
            let prepared = RichReplyPrepared(diagrams: diagrams, entryID: entryID, sourceText: text, width: width,
                cacheKey: "markdown:\(contentWidth)", segments: [.markdown(text: text, height: height)], height: ceil(height))
            preparedByID[entryID, default: [:]][width] = prepared
            return prepared
        }
        let network = RichReplyEligibility.network(for: message)
        guard await openScope(), let scope else { return fallback("no-scope", entryID: entryID) }
        var started = ContinuousClock.now

        let stampJSON = #"{"dialect":"\#(stamp.dialect)"}"#
        let layout = RichComponentMeasure.layoutJSON(width: contentWidth, network: network)
        let request = OccipitalRequest.reply(
            stamp: stampJSON, layout: layout,
            steps: [.finish(tail: Data(message.text.utf8), records: RichReplyStrings.emptyRecords)])
        var execution = await OccipitalEngine.shared.prepare(request, in: scope)
        // The library never refills a chat's account, so a chat read for long
        // enough uses it up and every further reply is refused. A new account
        // starts empty. An overlapping preparation may have replaced this one
        // already; its close then ends work that was still waiting here.
        if execution.calls.first?.status == .refused || execution.legacyReason == .closedChat {
            if self.scope == scope { await close() }
            guard await openScope(), let renewed = self.scope else { return fallback("no-scope", entryID: entryID) }
            started = .now
            execution = await OccipitalEngine.shared.prepare(request, in: renewed)
        }
        if let legacy = execution.legacyReason {
            let reason: String
            switch legacy {
            case .timeout: reason = "engine-timeout"
            case .closedChat: reason = "engine-closed"
            case .library(let status): reason = "engine-\(status)"
            }
            return fallback(reason, entryID: entryID)
        }
        if let failed = execution.calls.first(where: { $0.status != .ok }) {
            return fallback("engine-\(failed.status)", entryID: entryID)
        }
        guard !OccipitalEngine.hasPassed(started + OccipitalEngine.preparationBudget) else {
            return fallback("budget", entryID: entryID)
        }
        return await prepareRevision(
            execution, text: message.text, entryID: entryID, width: width,
            network: network, expectedDigest: expectedDigest, started: started,
            plainTextOnly: RichReplyEligibility.validated(stamp, expectedDigest: expectedDigest) == nil,
            diagrams: diagrams)
    }

    /// Both a provisional streaming revision and a finished stored reply use
    /// exactly the same segment builder and measurements.
    func prepareRevision(
        _ execution: OccipitalExecution, text: String, entryID: String, width: CGFloat,
        network: RichNetwork, expectedDigest: String, started: ContinuousClock.Instant,
        plainTextOnly: Bool = false, diagrams: ChatDiagrams? = nil
    ) async -> RichReplyPrepared? {
        let refusal = RichRefusal()
        let contentWidth = width - 2 * TranscriptRowView.horizontalPadding
        guard Self.isRichExecution(execution), contentWidth > 0 else { return nil }
        guard let finish = execution.calls.last?.response,
              let revision = RichJSON.parse(finish)
        else { return fallback("bad-revision", entryID: entryID) }
        if plainTextOnly {
            guard let readable = revision["readable_text"]?.string else { return fallback("no-text-export", entryID: entryID) }
            // The ordinary Markdown body keeps the export's line breaks and
            // doesn't treat tab-indented table rows as code.
            if !readable.isEmpty {
                let height = AgentTurnBodyView.height(for: readable, width: contentWidth, diagrams: diagrams)
                if height > 0, !OccipitalEngine.hasPassed(started + OccipitalEngine.preparationBudget) {
                    // Draw the Markdown segment at its pixel height, but reserve
                    // whole points for the prepared body, like the rich path.
                    let prepared = RichReplyPrepared(
                        diagrams: diagrams, plainTextOnly: true, entryID: entryID, sourceText: text, width: width,
                        cacheKey: Self.syntheticKey(width: contentWidth, network: network, digest: expectedDigest),
                        segments: [.markdown(text: readable, height: height)], height: ceil(height))
                    preparedByID[entryID, default: [:]][width] = prepared
                    return prepared
                }
            }
            return preparePlainText(readable, text: text, entryID: entryID, width: width,
                network: network, expectedDigest: expectedDigest)
        }
        guard let kids = revision["tree"]?["k"]?.array else { return fallback("bad-tree", entryID: entryID) }

        var segments: [RichReplySegment] = []
        var segmentKeys: [String] = []
        // Closing the fence can change the layout without changing the
        // engine's code node. Match those nodes afresh in document order.
        let reader = diagrams.map(ChatDiagrams.RichReader.init)
        let previous = preparedByID[entryID]?[width]
        let layout = RichComponentMeasure.layoutJSON(width: contentWidth, network: network)
        func reusable(_ key: String) -> RichReplySegment? {
            let index = segments.count
            guard let previous, previous.diagrams === diagrams,
                  previous.segmentKeys.indices.contains(index),
                  previous.segmentKeys[index] == key else { return nil }
            return previous.segments[index]
        }
        func key(_ nodes: [RichJSON], citation: Int) -> String {
            "\(expectedDigest)\n\(layout)\n\(citation)\n" + nodes.map(Self.json).joined(separator: "\n")
        }
        var prose: [RichJSON] = []
        var citationIndex = 1

        func flushProse() async -> Bool {
            guard !prose.isEmpty else { return true }
            let run = prose
            prose = []
            let base = citationIndex
            citationIndex += RichReplyMarkdown.citationCount(run)
            let key = key(run, citation: base)
            segmentKeys.append(key)
            if let cached = reusable(key) {
                segments.append(cached)
                return true
            }
            guard let section = await RichProseBuilder.section(
                nodes: run, width: contentWidth, citationBase: base,
                refusal: refusal, diagrams: reader,
                measure: { [weak self] node in
                    await self?.measureInlineAsync(node, width: contentWidth, network: network)
                })
            else { return false }
            segments.append(.prose(section))
            return true
        }

        for kid in kids {
            if kid["c"]?.string == "Styled" || kid["m"] != nil || kid["t"] != nil {
                prose.append(kid)
                continue
            }
            guard kid["c"] != nil || kid["r"] != nil else {
                refusal.note("node:" + RichReplyMarkdown.describe(kid))
                return fallback(refusal.code ?? "node", entryID: entryID)
            }
            guard await flushProse() else {
                return fallback(refusal.code ?? "prose", entryID: entryID)
            }
            guard !OccipitalEngine.hasPassed(started + OccipitalEngine.preparationBudget) else {
                return fallback("budget", entryID: entryID)
            }
            let index = citationIndex
            citationIndex += RichReplyMarkdown.citationCount([kid])
            let key = key([kid], citation: index)
            segmentKeys.append(key)
            if let cached = reusable(key) {
                segments.append(cached)
                continue
            }
            guard let block = await measureBlock(
                kid, width: contentWidth, network: network, citationIndex: index,
                refusal: refusal)
            else {
                return fallback(refusal.code ?? "block", entryID: entryID)
            }
            segments.append(.block(block))
        }
        guard await flushProse() else {
            return fallback(refusal.code ?? "prose", entryID: entryID)
        }
        guard !OccipitalEngine.hasPassed(started + OccipitalEngine.preparationBudget) else {
            return fallback("budget", entryID: entryID)
        }
        guard !segments.isEmpty else {
            return fallback("empty", entryID: entryID)
        }

        let height = RichReplyLayout.frames(segments: segments, width: contentWidth).height
        let cacheKey = segments.first.flatMap { first -> String? in
            if case let .block(block) = first { return block.cacheKey } else { return nil }
        } ?? Self.syntheticKey(width: contentWidth, network: network, digest: expectedDigest)
        let prepared = RichReplyPrepared(
            diagrams: diagrams, entryID: entryID, sourceText: text, width: width,
            cacheKey: cacheKey, segments: segments, segmentKeys: segmentKeys, height: ceil(height))
        var widths = preparedByID[entryID] ?? [:]
        widths[width] = prepared
        preparedByID[entryID] = widths
        return prepared
    }

    /// Takes what the row of a growing reply draws.
    func adopt(_ prepared: RichReplyPrepared, for entry: AlfonChatEntry) {
        var prepared = prepared
        prepared.entryID = entry.id
        preparedByID[entry.id, default: [:]][prepared.width] = prepared
        unreported.insert(entry.id)
    }

    /// Draw, copy and read the export literally if Markdown preparation fails.
    /// A provisional revision without readable text keeps the last export
    /// or an empty body, rather than exposing component source.
    func preparePlainText(_ readable: String, text: String, entryID: String, width: CGFloat,
                          network: RichNetwork, expectedDigest: String) -> RichReplyPrepared {
        var widths = preparedByID[entryID] ?? [:]
        if readable.isEmpty, var retained = widths[width], retained.plainTextOnly {
            retained.sourceText = text
            widths[width] = retained
            preparedByID[entryID] = widths
            return retained
        }
        let contentWidth = width - 2 * TranscriptRowView.horizontalPadding
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = RichProseBuilder.lineSpacing
        let string = NSAttributedString(string: readable, attributes: [
            .font: UIFont.systemFont(ofSize: RichProseBuilder.pointSize),
            .foregroundColor: UIColor.label, .paragraphStyle: paragraph,
        ])
        let height = ceil(RichProseScratch.measure(string, width: contentWidth))
        let prose = RichProseSection.RichProseText(
            blocks: [], attachments: [], tones: [], string: string, height: height,
            literalText: true, copyPlainText: readable)
        let prepared = RichReplyPrepared(
            plainTextOnly: true, plainText: readable, entryID: entryID, sourceText: text, width: width,
            cacheKey: "plain-text:" + Self.syntheticKey(width: contentWidth, network: network, digest: expectedDigest),
            segments: [.prose(RichProseSection(parts: [.text(prose)], height: height))], height: height)
        widths[width] = prepared
        preparedByID[entryID] = widths
        return prepared
    }

    private func measureBlock(
        _ node: RichJSON, width: CGFloat, network: RichNetwork, citationIndex: Int,
        refusal: RichRefusal?
    ) async -> RichReplyBlock? {
        let tree = #"{"m":"root","k":[\#(Self.json(node))]}"#
        guard let component = RichComponent(node: node, citationIndex: citationIndex) else {
            refusal?.note("block:" + RichReplyMarkdown.describe(node))
            return nil
        }
        if let box = await OccipitalEngine.shared.measureComponent(
            tree: tree, width: width, network: network) {
            return RichReplyBlock(
                component: component, box: box, network: network,
                prose: nil, proseText: nil,
                cacheKey: await Self.key(tree: tree, width: width, network: network))
        }
        // A callout with Markdown children is deferred to the prose
        // measurer: measure its chrome without the children, then add the
        // children's prose height at the callout's content width.
        guard case .callout = component,
              let stripped = Self.withoutChildren(node),
              let chrome = await OccipitalEngine.shared.measureComponent(
                  tree: #"{"m":"root","k":[\#(stripped)]}"#, width: width, network: network),
              let children = node["k"]?.array, !children.isEmpty
        else {
            refusal?.note("block:callout-chrome")
            return nil
        }
        guard let prose = await RichProseBuilder.section(
            nodes: children, width: RichCalloutView.contentWidth(width), citationBase: citationIndex,
            refusal: refusal,
            measure: { [weak self] inline in
                await self?.measureInlineAsync(inline, width: width, network: network)
            })
        else {
            refusal?.note("block:callout-prose")
            return nil
        }
        var box = chrome
        box.size.height = RichCalloutView.measuredHeight(
            withoutChildren: chrome.size.height, proseHeight: prose.height)
        return RichReplyBlock(
            component: component, box: box, network: network,
            prose: prose, proseText: RichReplyMarkdown.plainText(children),
            cacheKey: await Self.key(
                tree: #"{"m":"root","k":[\#(stripped)]}"#, width: width, network: network))
    }

    private func measureInlineAsync(
        _ node: RichJSON, width: CGFloat, network: RichNetwork
    ) async -> RichMeasuredBox? {
        let tree = #"{"m":"root","k":[\#(Self.json(node))]}"#
        return await OccipitalEngine.shared.measureComponent(
            tree: tree, width: width, network: network)
    }

    /// The measurement's layout key, which names everything a box depends
    /// on: the catalog digest and layout version with the width, network
    /// and placement. Re-encoded with sorted keys so the same layout always
    /// spells the same cache key.
    static func key(tree: String, width: CGFloat, network: RichNetwork) async -> String {
        let layout = RichComponentMeasure.layoutJSON(width: width, network: network)
        let execution = await OccipitalEngine.shared.prepare(
            .measureTree(tree: tree, layout: layout))
        if let response = execution.calls.first?.response,
           let object = try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any],
           let key = object["key"],
           let data = try? JSONSerialization.data(
               withJSONObject: key, options: [.sortedKeys, .withoutEscapingSlashes]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return syntheticKey(width: width, network: network, digest: PushAppDelegate.richUIVersion?.catalog.digest ?? "")
    }

    /// The cache key when no block was measured (a prose-only turn): the
    /// layout inputs and the catalog digest, which are everything such a
    /// row's geometry depends on.
    static func syntheticKey(width: CGFloat, network: RichNetwork, digest: String) -> String {
        "rich-prose:\(RichComponentMeasure.decimal(width)):\(network.rawValue):\(digest)"
    }

    /// The tree node as JSON text, for the single-block trees measurement
    /// takes. The node's member order is the library's own, which the
    /// ordered reader preserves.
    static func json(_ node: RichJSON) -> String {
        switch node {
        case .null: return "null"
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let text): return text
        case .string(let text):
            var output = "\""
            for scalar in text.unicodeScalars {
                switch scalar.value {
                case 0x22: output += "\\\""
                case 0x5C: output += "\\\\"
                case 0x0A: output += "\\n"
                case 0x0D: output += "\\r"
                case 0x09: output += "\\t"
                default:
                    if scalar.value < 0x20 {
                        output += String(format: "\\u%04x", scalar.value)
                    } else {
                        output.append(Character(scalar))
                    }
                }
            }
            return output + "\""
        case .array(let items): return "[\(items.map(json).joined(separator: ","))]"
        case .object(let members):
            return "{\(members.map { "\(json(.string($0.key))):\(json($0.value))" }.joined(separator: ","))}"
        }
    }

    /// The node with its children removed, for measuring a callout's
    /// chrome without the prose the library defers.
    static func withoutChildren(_ node: RichJSON) -> String? {
        guard case .object(let members) = node else { return nil }
        let stripped = members.map { key, value in
            key == "k" ? (key, RichJSON.array([])) : (key, value)
        }
        return json(.object(stripped))
    }
}

