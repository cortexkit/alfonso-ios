import Foundation
import SubcFed

/// Shows a device that waits for the person's yes while this phone has no computer yet.
///
/// The bell comes only with the first computer. Until then this phone can be the only device of the account, and so the only one that can
/// let that first computer in. A request therefore opens by itself over the pairing page. Someone who closes it finds it again the next
/// time they open the app.
@MainActor
final class ApprovalsBeforePairing {
    struct Work {
        /// Reads the account's waiting requests.
        var refresh: @MainActor () async -> Void
        var waiting: @MainActor () -> [DeviceApprovalSubject]
        /// Takes the alerts that were tapped since the last look.
        var takeTaps: @MainActor () -> [NotificationTapRouting]
        /// Whether the pairing page is in front, with nothing over it.
        var canShow: @MainActor () -> Bool
        var show: @MainActor (DeviceApprovalPushOpening) -> Void
        var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    }

    static let pause = Duration.seconds(15)

    private let work: Work
    private var shown: Set<String> = []
    private var task: Task<Void, Never>?

    init(work: Work) { self.work = work }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self, work] in
            while !Task.isCancelled {
                await self?.look()
                do { try await work.sleep(Self.pause) } catch { return }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// The person left the app. What they closed before may open again.
    func enteredBackground() { shown.removeAll() }

    func look() async {
        guard work.canShow() else { return }
        // A tapped alert only says that there is something to see. The request itself comes from the account's own list.
        let tapped = work.takeTaps().compactMap { tap -> DeviceApprovalPush? in
            // An added computer waits for nothing, so its alert opens no request.
            if case let .securityNotice(push) = tap.claim, push.kind != FedComputerAddedNotice.capability { push } else { nil }
        }.last
        await work.refresh()
        guard !Task.isCancelled, work.canShow() else { return }
        let waiting = work.waiting()
        let next = waiting.first { tapped != nil && $0.noticeID == tapped?.noticeID } ?? waiting.first { !shown.contains($0.id) }
        guard let next else { return }
        shown.insert(next.id)
        work.show(.init(kind: tapped?.kind ?? "device-approval-v1", noticeID: next.noticeID ?? next.id,
                        phase: .verified(cardID: .init(family: next.kind, operationID: next.operationID))))
    }
}
