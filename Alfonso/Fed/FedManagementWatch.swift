import Foundation
import SubcChatAskSupport
import SubcFed

/// Older computers advertise the same presence watch but refuse requests
/// to include prompts for other devices. Only the opening refusal tells us.
actor PresenceWatchOpener {
    private var targetedOnlySession: UInt64?

    /// `peerFeatures` is what the computer listed in its hello on `session`.
    func open(session: UInt64, peerFeatures: Set<String>, current: @Sendable () -> UInt64?,
              subscribe: @Sendable ([String: Bool]) async throws -> any ManagementWatch)
        async throws -> OperatorPresenceSubscription {
        let lost = ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
        guard !Task.isCancelled, current() == session else { throw lost }
        var shared = targetedOnlySession != session
        let watch: any ManagementWatch
        do {
            do {
                watch = try await subscribe(
                    shared ? OperatorPresenceSubscription.openingParameters(peerAdvertisedFeatures: peerFeatures) : [:])
            } catch let refusal as FedSubscriptionFailure where shared && refusal.source == .peer
                && refusal.reason.rawValue == "fed_bad_request" {
                guard !Task.isCancelled, current() == session else { throw lost }
                targetedOnlySession = session
                shared = false
                watch = try await subscribe([:])
            }
        } catch let failure as FedSubscriptionFailure {
            throw ManagementWatchEnd(reason: failure.reason.rawValue)
        }
        guard !Task.isCancelled, current() == session else {
            await watch.cancel()
            throw lost
        }
        return OperatorPresenceSubscription(watch: watch, session: session, includesShared: shared)
    }
}

/// A SubcFed subscription behind the app's `ManagementWatch` seam.
///
/// SubcFed hands each notice over as the module's exact bytes. This wrapper
/// spells their keys as `FedManagementClient.decodeReply` spells the reply of
/// the read the watch stands in for, so one decoder reads both. It also turns
/// every way a subscription finishes (an end from the computer, a local
/// cancel, a lost session) into one `ManagementWatchEnd`.
final class FedManagementWatch: ManagementWatch {
    let events: AsyncStream<ManagementWatchEvent>
    private let subscription: FedSubscription

    /// `verbatim` keeps notice keys exactly as served, for the operations
    /// whose replies `FedManagementClient.verbatimReplyOperations` keeps.
    init(subscription: FedSubscription, verbatim: Bool, moduleSource: ManagementModuleSource? = nil) {
        self.subscription = subscription
        let (events, continuation) = AsyncStream.makeStream(of: ManagementWatchEvent.self)
        self.events = events
        // SubcFed lets one iterator consume a subscription. It lives in this
        // task, so it never crosses into the isolation of whoever reads
        // `events`.
        let drain = Task {
            let end = await Self.drain(subscription, verbatim: verbatim, moduleSource: moduleSource, into: continuation)
            continuation.yield(.ended(end))
            continuation.finish()
        }
        // A reader that stops iterating, or whose task is cancelled, cancels
        // the watch; SubcFed's iterator cancels the subscription when its task
        // is cancelled.
        continuation.onTermination = { _ in drain.cancel() }
    }

    func cancel() async { await subscription.cancel() }

    /// Yields every notice, then returns why the subscription finished.
    private static func drain(
        _ subscription: FedSubscription, verbatim: Bool, moduleSource: ManagementModuleSource?,
        into continuation: AsyncStream<ManagementWatchEvent>.Continuation
    ) async -> ManagementWatchEnd {
        do {
            for try await notice in subscription {
                continuation.yield(.notice(normalised(notice.body, verbatim: verbatim)))
            }
            guard let end = try? await subscription.end() else {
                return ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
            }
            return normalised(end, moduleSource: moduleSource)
        } catch is CancellationError {
            return ManagementWatchEnd(reason: ManagementWatchEnd.unsubscribed)
        } catch let failure as FedSubscriptionFailure {
            return ManagementWatchEnd(reason: failure.reason.rawValue)
        } catch {
            return ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
        }
    }

    static func normalised(_ end: FedSubscriptionEnd, moduleSource: ManagementModuleSource? = nil) -> ManagementWatchEnd {
        let hint: ManagementRouteHint?
        if case .object(let detail)? = end.moduleError?.detail {
            switch detail["runner"] {
            case .null?: hint = .runner(nil)
            case .string(let runner)?: hint = .runner(runner)
            default: hint = nil
            }
        } else {
            hint = nil
        }
        return ManagementWatchEnd(
            reason: end.reason.rawValue, moduleErrorCode: end.moduleError?.code,
            moduleErrorMessage: end.moduleError?.message, moduleErrorDetail: end.moduleError?.detail, routeHint: hint,
            moduleSource: end.moduleError == nil ? nil : moduleSource)
    }

    /// A notice body normalized like its read reply, unless `verbatim`.
    /// A body that isn't JSON passes on unchanged so its decoder refuses it
    /// and the watch closes.
    static func normalised(_ body: Data, verbatim: Bool) -> Data {
        guard !verbatim,
              let object = try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed),
              let data = try? JSONSerialization.data(withJSONObject: JSONKeyNormalizer.camelize(object), options: .fragmentsAllowed)
        else { return body }
        return data
    }
}
