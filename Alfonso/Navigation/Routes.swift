import Foundation
import Observation
import SignedKit

/// Typed destinations for every navigation stack in the app.
///
/// Every push carries its OWN type rather than a bare `String`. SwiftUI resolves
/// `navigationDestination` by type, so two screens in one stack that both
/// register `String` collide silently: the outer registration wins and swallows
/// the inner one's values, which then arrive at a lookup that was never meant to
/// receive them. The symptom is not a crash but a wrong destination — a screen
/// reporting that the thing you tapped does not exist.
///
/// A distinct type per destination makes that mistake impossible to express: two
/// routes can no longer be confused because they are no longer the same type.

/// One room, keyed by its room id. A tapped room-mention notification also
/// carries which post named the reader, so the screen opens scrolled to that
/// post with it visible; a room opened from the list carries none and opens
/// at its newest post.
struct RoomRoute: Hashable, Sendable {
    let roomID: String
    /// Which post to show, by its sequence number. Nil opens at the newest.
    let postSeq: UInt64?

    init(roomID: String, postSeq: UInt64? = nil) {
        self.roomID = roomID
        self.postSeq = postSeq
    }
}

/// Opens the named agent's chat, aiming for one spoken message in it.
struct AgentMessageRoute: Hashable, Sendable {
    let agentID: String
    /// Names the message in the chat. Without one the chat opens at its end,
    /// where the person's own unsent messages stand.
    let callKey: String?
    let sessionID: String
    var verifiedComputerID: String? = nil
}

/// One ask, keyed by its request id.
///
/// Carries the id rather than the record because a board block holds only the
/// id, and because the record changes underfoot: answering prunes it from the
/// pending list, so a push carrying a stale copy would render against a value
/// the server has already moved past.
struct AskRoute: Hashable {
    let requestID: String
    /// A room citation or closed history row names the computer that served it.
    /// Links without a known source use the fleet-wide lookup.
    var computerID: String? = nil
}

/// One consent request, keyed by its id. Carries the id rather than the record
/// for the same reason an ask route does: the record settles underfoot, and the
/// card re-reads it by id.
struct ElicitationRoute: Hashable {
    /// The phone's key for the card (`ElicitationRecord.id`) when opened from
    /// a note, or the card's id as its computer served it when opened from a
    /// notification. `ElicitationStore.loadRecord(id:)` accepts either.
    let elicitationID: String
    /// With a verified sender, `elicitationID` is only a remote id, never the
    /// phone's composite key. The destination resolves the sender's key anew.
    var verifiedComputerID: String? = nil
}

/// The fleet's read-only spending limits, opened from the home menu or Quotas.
struct BudgetsRoute: Hashable {}

/// The read-only media check, opened from Budgets' Generated media section.
/// It shares the Budgets page's model, so it asks the computer whose snapshot
/// that page shows.
struct BudgetMediaCheckRoute: Hashable {}

enum ConnectionsRoute: Hashable {
    case overview
    case connection(ConnectionKey)
    case listedConnection(ConnectionListing)
    case history(ConnectionPresentation)
    case entry(ConnectionPresentation, ConnectionWire.AuditEntry)
}

extension ConnectionWire.AuditEntry: Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A page about one paired computer, pushed onto the home screen's stack
/// from the Computers page. `computerKey` is the key the Computers page lists
/// the computer by (`ComputerStatus.key`).
enum ComputerRoute: Hashable {
    /// The computer's own page.
    case computer(computerKey: String)

    /// The client of the paired computer with `computerKey`, from
    /// `computers` (each paired computer's key with its client). A key no
    /// paired computer has, such as one the Computers page made up for a
    /// client with no key on fixtures, gets `fallback`.
    static func client(
        forComputerKey computerKey: String, among computers: [(id: String, client: any ManagementClient)],
        fallback: any ManagementClient
    ) -> any ManagementClient {
        computers.first { $0.id == computerKey }?.client ?? fallback
    }
}

struct FolderApprovalsRoute: Hashable {
    let computerKey: String
}

/// A fleet view and the source-specific pages it opens. Every source page
/// reads and changes only the paired computer named by `computerKey`.
struct RemovedComputerKeysRoute: Hashable {
    let computerKey: String
}

enum SignInsRoute: Hashable {
    /// All computers' sign-ins and keys, or the secrets beside them.
    case overview(SignInsHome.Tab = .signIns)
    case entry(UnifiedSignInsModel, UnifiedSignInsModel.EntryID)
    case editKey(KeyEditRoute)
    /// The list of the sign-ins and keys its vault holds.
    case list(computerKey: String)
    /// One sign-in's or key's own page, by the vault's row id.
    case signIn(computerKey: String, rowID: String, binding: UnifiedSignInsModel.RowBinding? = nil)
    /// The same page, asking at once how the key is paid.
    case cost(computerKey: String, rowID: String)
    /// One access the person gave on that sign-in, by its grant id.
    case access(computerKey: String, rowID: String, grantID: String, binding: UnifiedSignInsModel.RowBinding? = nil)

    var computerKey: String? {
        switch self {
        case .overview, .entry, .editKey: nil
        case let .list(key), let .signIn(key, _, _), let .cost(key, _), let .access(key, _, _, _): key
        }
    }

    var binding: UnifiedSignInsModel.RowBinding? {
        switch self {
        case let .signIn(_, _, binding), let .access(_, _, _, binding): binding
        case .overview, .entry, .editKey, .list, .cost: nil
        }
    }
}

struct KeyEditRoute: Hashable {
    let visit: KeyEditVisit

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.visit === rhs.visit }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(visit)) }
}

struct PhoneOperationsRoute: Hashable {
    let visit: PhoneOperationsVisit
}

struct PhoneOperationModuleRoute: Hashable {
    let visit: PhoneOperationsVisit
    let moduleID: String
    let title: String
}

struct PhoneOperationGroupRoute: Hashable {
    let visit: PhoneOperationsVisit
    let moduleID: String
    let groupID: String
    let title: String
}

enum PermissionsRoute: Hashable {
    case holders
    case holder(PermissionRules.HolderKey)
    /// The holder's page, scrolled to the row with this key.
    case row(PermissionRules.HolderKey, String)
}

/// A row in the open history. Its answer stays with the rules, not on the navigation stack.
struct AnsweredRequestRoute: Hashable {
    let key: String
}

struct CatalogProjectRoute: Hashable {
    let computerKey: String?
    let agentID: String?
    let projectID: String
    let name: String?
    let roots: [String]
    let members: [DetailsTeam.Member]
}

enum CatalogRoute: Hashable {
    case list(CatalogVisit)
    case shelf(CatalogVisit, String)
    case package(CatalogVisit, CatalogRules.PackageKey)
    case directory(CatalogVisit, Int)
}

/// The transcript of one piece of an agent's delegated work, opened from the
/// agent's details page. It reads only, and only from the paired computer
/// whose key it carries; if no paired computer has that key, the screen says
/// the transcript can't be opened.
struct WorkTranscriptRoute: Hashable {
    /// The computer running the agent that handed the work out, by the key
    /// its client reports (`ManagementClient.computerID`).
    let computerKey: String?
    let harness: String
    let session: String
    /// The work's title, shown as the screen's title.
    let title: String

    static func opens(_ entry: AgentWorkEntry) -> Bool {
        // An execution can have a local id before the chat is registered.
        opens(session: entry.session)
    }

    static func opens(session: AgentWorkEntry.Session?) -> Bool {
        guard let session, !session.session.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return opens(runner: session.runner, harness: session.harness)
    }

    static func opens(runner: String, harness: String? = nil) -> Bool {
        // Only Broca's name also identifies its harness on older rows.
        guard let harness else { return runner == ChatRouting.Runner.broca }
        switch runner {
        case ChatRouting.Runner.broca: return harness == "broca"
        case ChatRouting.Runner.thalamus:
            return ["opencode2", "pi", "claude-code", "antigravity"].contains(harness)
        case ChatRouting.Runner.pi: return harness == "pi"
        case "agent-runner": return harness == "broca" || harness == "opencode"
        case "opencode": return harness == "opencode"
        default: return false
        }
    }

    static func workerSession(_ session: AgentWorkEntry.Session, computerKey: String?, title: String) -> Self {
        Self(computerKey: computerKey, harness: session.readHarness, session: session.session, title: title)
    }
}

/// How an Athena consult or a spec campaign ran, as a chart of its steps,
/// opened from the agent's details page. It reads only, from the paired
/// computer whose key it carries.
struct WorkGraphRoute: Hashable {
    /// The computer running the agent that started the run, by the key its
    /// client reports (`ManagementClient.computerID`).
    let computerKey: String?
    /// The consult's or campaign's id, which prefrontal's `work.graph` read takes.
    let workID: String
    /// The work's short title, as its card showed it, used as the chart's
    /// navigation title.
    let title: String
    /// The agent's colour, for running steps.
    let tint: CreatureTint

    var ownerName: String? = nil
    /// The agent `ownerName` names, for its creature.
    var ownerID: String? = nil

    /// Consults and spec campaigns open as a chart; they are many sessions,
    /// not one transcript.
    static func opens(_ entry: AgentWorkEntry) -> Bool {
        entry.kind == "consult" || entry.kind == "spec_campaign"
    }
}

/// An Alfonso's team, setup, and the context of its chat.
struct DetailsRoute: Hashable {
    /// The computer running the agent, by the key its client reports
    /// (`ManagementClient.computerID`).
    let computerKey: String?
    /// The harness that runs the session, such as `opencode`, as the agent's
    /// residence names it.
    let harness: String
    /// The harness's own id for the session.
    let session: String
    /// Nil until SessionRouteResolver confirms the runner, or the harness for a prefrontal chat.
    var runner: String? = nil
    let agentName: String
    /// The agent's colour, for the page's accents.
    let tint: CreatureTint
    var agentID: String? = nil
    /// The context bar bypasses the agent's remembered tab.
    var requestedTab: DetailsTab? = nil
}

/// The words of a voice call, opened from its card in a chat. The page asks
/// the computer nothing: the route carries all it shows.
struct VoiceCallRoute: Hashable {
    /// A message that the call passed on to the Fonso.
    struct PassedOn: Hashable {
        /// Its name in the chat's list.
        let name: String
        /// What the person said; nil when the chat doesn't hold it.
        let words: String?
    }

    /// The chat that the call belongs to. A route has to be comparable, so it
    /// names the screen by its identity.
    struct Chat: Hashable {
        private(set) weak var screen: AlfonChatViewController?
        private let id: ObjectIdentifier

        init(_ screen: AlfonChatViewController) {
            self.screen = screen
            id = ObjectIdentifier(screen)
        }

        static func == (one: Chat, other: Chat) -> Bool { one.id == other.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    let call: VoiceCallRecord
    let agentName: String
    let agentID: String?
    let passedOn: [PassedOn]
    let chat: Chat?
}

/// A received message opens the conversation between the two agents.
struct PeerThreadRoute: Hashable {
    let computerKey: String?
    let agentID: String
    let otherAgentID: String
    let agentName: String
    /// Nil if the computer didn't name the other Fonso; the page then says so in its own words.
    let otherName: String?
    let messageID: String

    init(message: ReceivedPeerMessage, computerKey: String?, agentName: String) {
        self.computerKey = computerKey
        agentID = message.recipient.id
        otherAgentID = message.sender.id
        self.agentName = message.recipient.displayName ?? agentName
        otherName = message.sender.displayName
        messageID = message.id
    }

    init(
        computerKey: String?, agentID: String, otherAgentID: String,
        agentName: String, otherName: String?, messageID: String = ""
    ) {
        self.computerKey = computerKey
        self.agentID = agentID
        self.otherAgentID = otherAgentID
        self.agentName = agentName
        self.otherName = otherName
        self.messageID = messageID
    }
}

/// A page pushed inside the Add a computer sheet.
enum AddComputerRoute: Hashable {
    /// Instructions for confirming an account computer on another computer.
    case account(AccountComputer)
    case scan, unfinished
    case batchReceipt(PairingBatchReceipt)
}

/// A page pushed inside the first-run flow's stack.
enum PairingRoute: Hashable {
    /// Instructions for confirming the first computer on another computer.
    case remote(AccountComputer)
    case scan, unfinished
}

/// A request to open a screen, made from outside the stack that opens it and
/// held until that stack does: a tapped ask or a tapped consent request.
///
/// An observable object rather than a plain value passed down as a binding, so
/// the screen that opens it can watch it with `Observations` instead of
/// `onChange`. SwiftUI can lose an `onChange`: a value that changes in the
/// first frames after a navigation push is recorded as seen while the action
/// never runs, and nothing fires for it again. A request lost that way never
/// opens. Observation reports every change.
@MainActor
@Observable
final class PendingLink<Value: Sendable> {
    /// What to open, or nil when nothing is waiting. Cleared by whichever
    /// screen opens it.
    var value: Value?
}
