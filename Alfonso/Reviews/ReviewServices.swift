import Foundation
import SubcChatAskSupport

/// The agent notes on a document go to: the agent whose chat or board linked
/// the file, by its registry id, and the name the reader shows for it, which
/// is nil when it isn't known.
struct ReviewTarget: Equatable, Sendable {
    let agentID: String
    let agentName: String?
}

extension ReviewTarget {
    /// The agent that asked `ask`, which notes on its attachment go to. Prefrontal
    /// picks the same one: a worker's ask goes to the lead agent it names,
    /// any other to the agent whose session asked. Nil when the phone can't
    /// tell which agent asked, since the reader would then name no one to
    /// send to.
    @MainActor
    static func asker(of ask: AskRequest, in directory: AgentCreatureDirectory) -> ReviewTarget? {
        if let head = ask.headAgentId, !head.isEmpty {
            return ReviewTarget(agentID: head, agentName: directory.entry(agentID: head)?.name)
        }
        guard let agent = directory.entry(session: ask.askerSessionID) else { return nil }
        return ReviewTarget(agentID: agent.agentID, agentName: agent.name)
    }
}

/// The app's review stores and the sender of rounds, shared by every reader.
///
/// One instance for the app, because a round outlives the reader that sent it:
/// leaving the file must not abandon notes that haven't reached the computer.
/// The sender runs from launch (`start(resolve:)`) and resends any round a
/// previous run left uncertain, under its original send id. When a round
/// follows its Fonso to another computer, the open readers go along.
@MainActor
final class ReviewServices {
    static var shared: ReviewServices { AppStores.current.reviews }

    /// Nil when the saved drafts couldn't be read. The reader then offers no
    /// notes rather than starting an empty store that would overwrite them.
    let drafts: ReviewDraftStore?
    let reads: ReviewReadStore?
    /// When each review was last open in a reader here.
    let viewed: ReviewViewedStore
    /// What is new on the documents of the questions that wait.
    let news: AskReviewNews
    let outbox: ReviewRoundOutbox?
    private let resolver: Resolver
    private var runner: Task<Void, Never>?
    private let readers = NSHashTable<ReviewReaderModel>.weakObjects()

    /// Holds the lookups the app supplies once its computers are known: a
    /// computer's client and name by its id, and the computer holding a Fonso.
    @MainActor
    private final class Resolver {
        var resolve: ReviewRoundOutbox.Resolve = { _ in nil }
        var name: @MainActor (String) -> String? = { _ in nil }
        var findHolder: ReviewRoundOutbox.FindHolder = { _, _ in nil }
    }

    init(drafts: ReviewDraftStore?, reads: ReviewReadStore?, viewed: ReviewViewedStore = .standard,
         settings: UserDefaults = AppStores.current.settings) {
        news = AskReviewNews(viewed: viewed, settings: settings)
        self.drafts = drafts
        self.reads = reads
        self.viewed = viewed
        let resolver = Resolver()
        self.resolver = resolver
        outbox = drafts.map {
            ReviewRoundOutbox(store: $0, reads: reads, viewed: viewed, resolve: { resolver.resolve($0) },
                              findHolder: { await resolver.findHolder($0, $1) })
        }
        outbox?.onMove = { [weak self] key, computer in
            self?.readers.allObjects.forEach { $0.follow(key, to: computer) }
        }
    }

    /// Starts resending rounds left unsent, through `resolve`, which finds the
    /// client of the paired computer a round is for, with `name`, which gives
    /// that computer's name. A later call only replaces the lookups, as when
    /// the paired computers change.
    func start(resolve: @escaping ReviewRoundOutbox.Resolve,
               name: @escaping @MainActor (String) -> String? = { _ in nil }) {
        resolver.resolve = resolve
        resolver.name = name
        guard runner == nil, let outbox else { return }
        runner = Task { await outbox.run() }
    }

    func stop() {
        runner?.cancel()
        runner = nil
        resolver.resolve = { _ in nil }
        resolver.name = { _ in nil }
        resolver.findHolder = { _, _ in nil }
    }

    func forgetAccount() throws {
        outbox?.forgetAccount()
        try drafts?.forgetAll()
        reads?.forgetAll()
    }

    /// The client of a paired computer, as the app last supplied it.
    func client(for computer: String) -> (any ManagementClient)? {
        resolver.resolve(computer)
    }

    /// The name of a paired computer, as the app last supplied it.
    func name(of computer: String) -> String? { resolver.name(computer) }

    /// Supplies the lookup of the computer that holds a Fonso. The home screen
    /// owns that knowledge, and until it exists no holder is known.
    func findHolders(with findHolder: @escaping ReviewRoundOutbox.FindHolder) {
        resolver.findHolder = findHolder
    }

    /// The paired computer that holds the Fonso of `review`, after `computer`
    /// said that it doesn't have the review. Nil when nothing on the phone names
    /// the review's Fonso, or no other computer is known to hold it.
    func newHolder(ofReview review: String, refusedBy computer: String) async -> (id: String, client: any ManagementClient)? {
        guard let agent = reads?.agent(ofReview: review, on: computer) ?? drafts?.agent(ofReview: review, on: computer),
              let holder = await resolver.findHolder(agent, computer), holder != computer,
              let client = client(for: holder) else { return nil }
        return (holder, client)
    }

    /// Tells `reader` when its notes go to another computer, for as long as it exists.
    func add(_ reader: ReviewReaderModel) { readers.add(reader) }
}
