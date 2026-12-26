import Foundation
import Observation
import SignedKit

/// What the Permissions page needs for a signature: the key that asks the person. The key that asks nobody never signs here.
@MainActor
struct PermissionSigningKeys {
    let registry: ConfigConsentKeyRegistry
    var hasPasscode: () -> Bool = DeviceOwnerCheck.passcodeIsSet
    /// This phone's own names for all Fonsos that it knows, by their ids. Any other one gets its id on the sheet.
    var ownFonsos: () -> [String: String] = { AgentCreatureDirectory.shared.namesByAgentID }

    /// The same names for the reader. Every other name gets its id.
    var knownFonsos: SignedCard.Place.Fonsos {
        .known(ownFonsos().map { .init(agentID: $0, name: $1) }.sorted { $0.agentID < $1.agentID })
    }

    /// False on a simulator, which has no such key and never asks for rows that need one.
    var canSign: Bool { registry.isEnabled }
}

/// One press on "Confirm…", "Confirm all 4" or "Allow again…", from the question to the computer up to what became of it.
///
/// 1. The computer prepares what has to be signed. SignedKit reads it, and only if it's exactly what was pressed on there's
///    something to show.
/// 2. The person reads all of it and verifies it's them. The bytes were made before that, from what they've read.
/// 3. The list is read again. If anything about these rows has changed, nothing goes out.
/// 4. The records go to that computer once, and it passes them on. A lost answer is settled by what the transport knows, by the
///    list, and by sending the same records again. They're never signed a second time.
///
/// "Taken in" isn't "in force". What counts on which computer, only the lists say.
@MainActor
@Observable
final class PermissionSigning: RecordSigning {
    let action: PreparedRecords.Action
    /// Services that didn't answer, so their rows aren't part of it.
    private var omitted: [String] = []
    /// Rows that have changed since the page showed them.
    private(set) var changed = 0

    private let list: PermissionsViewModel
    private let reloadPage: () async -> Void
    /// Says that these records are with the computer, by the digests of the old ones.
    private let wasTaken: (Set<String>) -> Void
    /// The rows as the person saw them when they pressed.
    private let seen: [PermissionGrantKey: PermissionGrant]
    /// All rows that wait on this computer, if the press was for as many as possible.
    private let waiting: [PermissionGrantKey]
    private var rows: [PermissionGrantKey]
    private var pressed: PressedRecords?

    init(_ action: PreparedRecords.Action, rows: [LocatedPermissionGrant], among waiting: [LocatedPermissionGrant] = [],
         on computer: PermissionsComputer, list: PermissionsViewModel, keys: PermissionSigningKeys,
         reloadPage: @escaping () async -> Void, wasTaken: @escaping (Set<String>) -> Void) {
        precondition(!rows.isEmpty)
        self.action = action
        self.rows = rows.map(\.grant.key)
        self.waiting = waiting.map(\.grant.key)
        seen = Dictionary(rows.map { ($0.grant.key, $0.grant.terms) }, uniquingKeysWith: { first, _ in first })
        self.list = list
        self.reloadPage = reloadPage
        self.wasTaken = wasTaken
        super.init(.init(action), on: computer, keys: keys)
    }

    var rowCount: Int { rows.count }
    /// The number of sentences if they're there, else of the pressed rows.
    override var title: String {
        switch action {
        case .confirm: PermissionSigningWords.confirmTitle(content?.count ?? rowCount)
        // From what is signed, never from the list's row.
        case .lift: content.map { PermissionSigningWords.liftTitle($0.who) } ?? PermissionSigningWords.liftTitle
        }
    }
    override var notices: [String] { omitted + super.notices }
    /// How many rows still wait on this computer after this. A record counts with all its rows.
    var left: Int {
        let taken = pressed?.digests ?? digests(of: rows), listed = list.modules ?? []
        return waiting.count { row in
            guard let record = PressedRecords.read(action, [row], in: listed)?.digests.first else { return false }
            return !taken.contains(record)
        }
    }
    /// It has to stay, because it's being signed or sent, or because it isn't known what became of it.
    var isOpen: Bool { isUnsettled || isBusy }
    func isAbout(_ row: PermissionGrant) -> Bool {
        guard let digest = row.shared?.record?.digest else { return false }
        return pressed?.digests.contains(digest) == true
    }

    override var now: Date { list.currentDate() }

    // MARK: What has to be signed

    /// Asks the computer what has to be signed, and reads it. Rows that it can't prepare are left out, and the others go on.
    override func prepare() async {
        guard signed == nil, begin() else { return }
        defer { finish() }
        startReading()
        pressed = nil
        if !list.isLive, !(await list.readAgain()) { return stop(PermissionSigningWords.notReached(computer.name), again: .prepare) }
        while !Task.isCancelled {
            let listed = list.modules ?? []
            let off = rows.filter { row in listed.contains { $0.module == row.module && $0.isOff } }
            if !off.isEmpty {
                guard leaveOut(off, unanswered: "module_unreachable") else { return }
                continue
            }
            // Whatever is different from what the person saw isn't what they pressed on.
            leaveOutChanged(rows.filter { row in PressedRecords.rows(row, in: listed).map(\.terms) != [seen[row]].compactMap(\.self) })
            guard !rows.isEmpty else { return stop(PermissionSigningWords.changed) }
            guard let asked = PressedRecords.read(action, rows, in: listed) else {
                // These rows are as they were, so another row of their record isn't.
                let gone = rows.filter { PressedRecords.read(action, [$0], in: listed) == nil }
                guard !gone.isEmpty else { return stop(PermissionSigningWords.unreadable) }
                leaveOutChanged(gone)
                continue
            }
            let isBatch = asked.records.count > 1
            let reply: PermissionsPrepare.Reply
            do { reply = try await computer.client.preparePermissions(action, asked.targets) } catch {
                switch error.managementCode {
                case nil: return stop(PermissionSigningWords.notReached(computer.name), again: .prepare)
                case PermissionsPrepare.tooLarge? where isBatch: return stop(PermissionSigningWords.oneByOne)
                default: return stop(PermissionSigningWords.refused(computer.name))
                }
            }
            guard !Task.isCancelled else { return }
            switch reply {
            case let .refused(code, named):
                let gone = rows.filter(Set(named).contains)
                guard !gone.isEmpty else { return stop(PermissionSigningWords.refused(computer.name)) }
                switch code {
                case "row_changed":
                    let isRead = await list.readAgain()
                    leaveOutChanged(gone)
                    guard !rows.isEmpty else { return stop(PermissionSigningWords.changed) }
                    guard isRead else { return stop(PermissionSigningWords.notReached(computer.name), again: .prepare) }
                case "module_unreachable", "not_a_provider":
                    guard leaveOut(gone, unanswered: code) else { return }
                default: return stop(PermissionSigningWords.refused(computer.name))
                }
            case let .prepared(data):
                guard let read = try? PreparedRecords(data, action: action, pressed: asked.records,
                                                      place: .init(thisComputer: nil, fonsos: keys.knownFonsos)),
                      let content = Self.content(of: read, asked) else {
                    return stop(isBatch ? PermissionSigningWords.oneByOne : PermissionSigningWords.unreadable)
                }
                pressed = asked
                show(content, from: read)
                return
            }
        }
    }

    private func digests(of rows: [PermissionGrantKey]) -> Set<String> {
        Set(rows.compactMap { seen[$0]?.shared?.record?.digest })
    }

    /// A record is signed as a whole. So with one of its rows all go.
    private func leaveOutChanged(_ gone: [PermissionGrantKey]) {
        let before = rows.count
        remove(gone)
        changed += before - rows.count
    }

    private func remove(_ gone: [PermissionGrantKey]) {
        let records = digests(of: gone)
        rows.removeAll { gone.contains($0) || !digests(of: [$0]).isDisjoint(with: records) }
    }

    /// False if nothing would be left. The rows then stay, for another try.
    private func leaveOut(_ gone: [PermissionGrantKey], unanswered code: String) -> Bool {
        let lines = Set(gone.map(\.module)).sorted().map {
            code == "not_a_provider" ? PermissionSigningWords.notAProvider($0, on: computer.name)
                : PermissionSigningWords.unreachable($0, on: computer.name)
        }
        let before = rows
        remove(gone)
        guard rows.isEmpty else {
            omitted += lines
            return true
        }
        rows = before
        stop(lines.joined(separator: " "), again: code == "module_unreachable" ? .prepare : nil)
        return false
    }

    /// Nil if it isn't what was pressed on. SignedKit has compared the rest.
    private static func content(of prepared: PreparedRecords, _ asked: PressedRecords) -> Content? {
        switch prepared.contents {
        case let .confirms(grants):
            guard asked.action == .confirm, grants.count == asked.records.count else { return nil }
            let parts = grants.compactMap(Content.Part.init)
            guard parts.count == grants.count else { return nil }
            return Content(parts: parts, belongsTogether: parts.map(\.sentences.count).reduce(0, +) > asked.rowCount)
        case let .lifts(lines, rows, computers, refusals):
            // Another refusal could be lifted along with the one that was pressed on. Nobody has seen that one on the page.
            guard asked.action == .lift, !lines.isEmpty, Set(refusals) == Set(asked.records.map(\.id)),
                  rows.count == lines.count else { return nil }
            let sentences = zip(lines, rows).map { Content.Sentence(line: $0, holder: $1.holder, subject: $1.subject) }
            return Content(parts: [.init(sentences: sentences, computers: computers, lasts: nil, replaces: 0)],
                           belongsTogether: lines.count > asked.rowCount)
        }
    }

    // MARK: On its way

    override var wanted: Set<String> { pressed?.digests ?? [] }

    override func wanted(for places: Set<Int>, in body: Data) -> Set<String> {
        guard let pressed else { return [] }
        // A lift has one record for everything that it takes back.
        if action == .lift { return places == [0] ? pressed.digests : [] }
        return Set(pressed.records.indices.filter(places.contains).map { pressed.records[$0].digest })
    }

    override func readAgain() async -> Bool { await list.readAgain() }

    override func wantedProvenByList(ids: [String]) -> Set<String> { pressed?.proven(by: list.modules ?? [], ids: ids) ?? [] }

    override func standing() -> Standing {
        guard let pressed else { return .changed }
        let listed = list.modules ?? []
        if PressedRecords.read(action, pressed.rows, in: listed) == pressed { return .same }
        let off = Set(pressed.rows.map(\.module)).sorted().filter { module in listed.contains { $0.module == module && $0.isOff } }
        if off.isEmpty { return .changed }
        return .unknown(off.map { PermissionSigningWords.unreachable($0, on: computer.name) }.joined(separator: " "))
    }

    override func watch() -> @Sendable () -> Bool {
        guard let pressed else { return { false } }
        return list.watchSigning { PressedRecords.read(pressed.action, pressed.rows, in: $0) == pressed }
    }

    override func endWatch() { list.endSigningWatch() }
    override func isChange(isStillSame: Bool) -> Bool { !isStillSame && !list.isShowingStaleList }
    override func areTaken(_ wanted: Set<String>) { wasTaken(wanted) }

    /// The stage says already what has become of it. The other computers are read after that, and nothing waits for them.
    override func hasEnded(isOutdated: Bool) async {
        if isOutdated { await reloadPage() }
    }
}
