import Foundation
import Observation
import SignedKit

/// The plugins that one Save turns on for a Fonso, from the question to the computer up to the person's signature. Nothing goes out here.
///
/// 1. The computer says for each plugin what has to be signed so that it counts on all of the person's computers. A plugin for which it
///    says that there's nothing to sign goes as before, for that computer alone. **One that can't be read or gets no answer isn't
///    turned on at all**, because the person would believe that it counts on the others. The same goes for one that the person has already
///    seen as counting on all of them.
/// 2. The person reads all of it on one sheet and verifies it's them, once.
/// 3. The plugins are read again. If anything has changed, the new lines need a new press.
///
/// The sheet closes then, and `outcome` returns. The Save goes on with `signature`, which `PluginSending` sends once the rest is saved.
@MainActor
@Observable
final class PluginSigning: RecordSigning {
    /// What this phone signs with, and how it knows the computer and the time.
    @MainActor struct Phone {
        var keys = PermissionSigningKeys(registry: .shared)
        var machineIDs: () -> [String: String] = { ComputerMachineIDs.load() }
        /// Asked on any thread, right before a signed permission goes out.
        var now: @Sendable () -> Date = { .now }
        /// How long the computer has to say what has to be signed.
        var limit: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(10)) }

        var nowMs: Int64 { Int64(now().timeIntervalSince1970 * 1_000) }
    }

    /// The page behind the sheet, asked at the moment when it counts.
    struct Page {
        /// The plugin as the computer's list has it now.
        let listed: (String) -> ConfigurationWire.Plugin?
        /// Whether the person still wants this plugin turned on, with its row as they saw it.
        let isWanted: (String) -> Bool
        /// Reads the computer's list anew. False if that didn't work.
        let readAgain: () async -> Bool
        /// Whether these rows are still as they are now, to be asked on any thread.
        let watch: ([String]) -> @Sendable () -> Bool
    }

    /// One check of the person, and the plugins that it's for. Each of them can go out without the others, because each container names
    /// everything that the signature is over.
    struct Signature {
        /// In the order of the records.
        let packages: [String]
        let prepared: PreparedRecords
        let signed: Signed

        /// It's too late to send any of it after this.
        var untilMs: Int64 { signed.publish.deliverUntilMs }
    }

    enum Outcome {
        /// The Save goes on.
        case goesOn
        /// The person doesn't want it, so nothing of the Save goes out.
        case cancelled
    }

    private enum Reply: Sendable {
        case prepared(Data)
        /// The computer doesn't have this operation.
        case notOffered
        case refused(any Error)
    }

    /// The most bytes that a call can have.
    private static let mostBytes = 1_048_576

    /// What the person has signed.
    private(set) var signature: Signature?
    /// Plugins with nothing to sign. They count on this computer alone.
    private(set) var onlyHere: Set<String> = []
    /// Plugins that the person has seen as counting on all computers. They're never turned on for this computer alone after that.
    private(set) var shared: Set<String>
    /// Why plugins aren't turned on, for their rows and for the sheet.
    private(set) var problems: [String: String] = [:]
    /// More than one signature can be over, or than fits into one call. Nothing was signed.
    private(set) var isTooMuch = false
    private var question = ""
    private var change: String?
    private var settled: Outcome?
    /// What is on the sheet, in the order of its records.
    private(set) var packages: [String] = []
    private let isRestSaved: Bool

    private let client: ConfigurationClient
    private let fonso: String
    private let phone: Phone
    private let page: Page
    private let turnedOn: [ConfigurationWire.Plugin]
    @ObservationIgnored private var waiting: [CheckedContinuation<Outcome, Never>] = []
    @ObservationIgnored private var isGone = false

    /// `shared` are plugins that the person has seen before as counting on all computers. `change` is why those need a new signature, and
    /// `isRestSaved` says that everything else of this Save is with the computer.
    init(_ turnedOn: [ConfigurationWire.Plugin], for fonso: String, on computer: PermissionsComputer, phone: Phone, page: Page,
         shared: Set<String> = [], change: String? = nil, isRestSaved: Bool = false) {
        self.turnedOn = turnedOn
        self.fonso = fonso
        client = ConfigurationClient(management: computer.client)
        self.phone = phone
        self.page = page
        self.shared = shared
        self.change = change
        self.isRestSaved = isRestSaved
        super.init(.turnOn, on: computer, keys: phone.keys)
    }

    override var now: Date { phone.now() }
    /// It names whoever is signed, and stays while the lines are read anew.
    override var title: String { question }
    override var changeLine: String? { change }
    override var savedLine: String? { isRestSaved ? ConfigurationWords.restIsSaved : nil }
    /// The person has to know before they sign which plugins their yes isn't for.
    override var notices: [String] {
        turnedOn.compactMap { row in problems[row.package].map { ConfigurationWords.pluginLeftOut(title(of: row.package), why: $0) } } + super.notices
    }
    override var isOver: Bool { settled != nil }
    override var canSign: Bool { settled == nil && super.canSign }

    private func title(of package: String) -> String {
        turnedOn.first { $0.package == package }?.title ?? ConfigurationModel.pluginTitle(package)
    }

    // MARK: What has to be signed

    override func prepare() async {
        guard signed == nil, begin() else { return }
        defer { finish() }
        await ask(about: turnedOn.map(\.package))
    }

    private func ask(about asked: [String]) async {
        startReading()
        packages = []
        for package in asked { problems[package] = nil }
        onlyHere.subtract(asked)
        let replies = await replies(about: asked)
        var prepared: [PluginAccess.Prepared] = []
        for package in asked {
            switch replies[package] {
            case let .prepared(reply): prepared.append(.init(package: package, reply: reply))
            case .notOffered: countsOnlyHere(package)
            case let .refused(error):
                problems[package] = ConfigurationWords.pluginRefusal(error, title: title(of: package), on: true, computer: computer.name)
            case nil: problems[package] = PermissionSigningWords.notReached(computer.name)
            }
        }
        guard !prepared.isEmpty else { return }
        let machineID = computer.client.computerID.flatMap { phone.machineIDs()[$0] }
        guard let access = try? PluginAccess(prepared, for: fonso, place: .init(thisComputer: machineID, fonsos: keys.knownFonsos)),
              access.all.map(\.package) == prepared.map(\.package) else {
            for one in prepared { problems[one.package] = PermissionSigningWords.unreadable }
            return
        }
        for one in access.all {
            switch one.access {
            case .onlyHere: countsOnlyHere(one.package)
            case .shared: packages.append(one.package)
            case .onlyNo: problems[one.package] = PermissionSigningWords.unreadable
            }
        }
        guard !packages.isEmpty else { return }
        let parts = access.all.compactMap(\.grant).compactMap(Content.Part.init)
        guard let records = access.records, parts.count == packages.count else {
            for package in packages { problems[package] = PermissionSigningWords.unreadable }
            packages = []
            return
        }
        guard packages.count <= ChoiceGrants.mostPicked, access.containersSize <= Self.mostBytes else {
            isTooMuch = true
            return
        }
        let content = Content(parts: parts, belongsTogether: false)
        question = PermissionSigningWords.turnOnTitle(content.who, plugins: parts.count)
        shared.formUnion(packages)
        show(content, from: records)
    }

    private func countsOnlyHere(_ package: String) {
        if shared.contains(package) {
            problems[package] = ConfigurationWords.pluginOnlyHereNow(title(of: package), computer: computer.name)
        } else {
            onlyHere.insert(package)
        }
    }

    /// All of them at once. One that has no entry got no answer in time.
    private func replies(about packages: [String]) async -> [String: Reply] {
        let (client, fonso, limit) = (client, fonso, phone.limit)
        let asked = packages.map { package in
            (package, Task { await Self.within(limit) { await Self.ask(about: package, for: fonso, client) } })
        }
        var replies: [String: Reply] = [:]
        for (package, reply) in asked { replies[package] = await reply.value }
        return replies
    }

    private static func ask(about package: String, for fonso: String, _ client: ConfigurationClient) async -> Reply? {
        guard await client.management.isOperationAvailable(FedOperation.pluginAccessPrepare.rawValue) else { return .notOffered }
        do { return .prepared(try await client.preparePlugin(package, agentID: fonso)) } catch {
            // No bytes at all can't be read either, and SignedKit says so.
            if (error as? ManagementCallError)?.malformedReply == true { return .prepared(Data()) }
            switch error.managementCode {
            case "unknown_method", "fed_unknown_operation": return .notOffered
            case nil where error.storeBusyRetryDelay == nil: return nil
            default: return .refused(error)
            }
        }
    }

    /// Nil when the time is over, also if the call doesn't end then.
    private static func within(_ limit: @escaping @Sendable () async throws -> Void, _ load: @escaping @MainActor () async -> Reply?) async -> Reply? {
        let (stream, result) = AsyncStream<Reply?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let request = Task { result.yield(await load()); result.finish() }
        let deadline = Task {
            do { try await limit() } catch { return }
            result.finish()
        }
        defer { request.cancel(); deadline.cancel() }
        var iterator = stream.makeAsyncIterator()
        return await iterator.next() ?? nil
    }

    // MARK: After the check

    override func readAgain() async -> Bool { await page.readAgain() }
    override func standing() -> Standing { packages.allSatisfy(page.isWanted) ? .same : .changed }

    /// Compares once more while the person is still there to read new lines. If the list can't be read now, that's no reason to keep them
    /// here: it's compared again right before anything goes out.
    override func isVerified() async {
        showProgress()
        _ = await readAgain()
        guard await stillCounts(), let prepared, let signed else { return }
        signature = Signature(packages: packages, prepared: prepared, signed: signed)
        settle(.goesOn)
    }

    /// The person reads what has to be signed now, and says yes again. `line` says why.
    override func isOvertaken(_ line: String) async {
        change = nil
        let before = packages, still = before.filter(page.isWanted)
        // One that somebody else has turned on meanwhile isn't left out of anything.
        for package in before where !still.contains(package) && page.listed(package)?.state != ConfigurationWire.AccessState.granted.rawValue {
            problems[package] = PermissionSigningWords.changed
        }
        await ask(about: still)
        if stage == .ready { change = line } else { stop(line) }
    }

    // MARK: How it ends

    /// Waits until the person has answered, everything that this leads to is done, and the sheet has gone. Another sheet can follow then.
    func outcome() async -> Outcome {
        if isGone, let settled { return settled }
        return await withCheckedContinuation { waiting.append($0) }
    }

    /// The sheet closes by itself after this.
    private func settle(_ outcome: Outcome) {
        if settled == nil { settled = outcome }
        goOn()
    }

    private func goOn() {
        guard isGone, let settled else { return }
        waiting.forEach { $0.resume(returning: settled) }
        waiting = []
    }

    override func hasEnded(isOutdated: Bool) async {
        if isGone, settled == nil { settle(.cancelled) }
    }

    override func sheetIsGone() {
        isGone = true
        // While it's being signed or compared, `hasEnded` follows.
        if !isBusy, settled == nil { settle(.cancelled) } else { goOn() }
    }
}
