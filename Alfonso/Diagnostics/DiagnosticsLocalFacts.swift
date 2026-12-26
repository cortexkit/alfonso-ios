import Foundation
import UserNotifications

enum DiagnosticsApprovalReadiness: Equatable, Sendable {
    case status(DiagnosticsStatus), setupNeeded, ready, successorRequired

    init(_ status: DeviceApprovalActionKeyStatus) {
        self = switch status {
        case .unknown: .status(.notChecked)
        case .setupNeeded: .setupNeeded
        case .ready: .ready
        case .successorRequired: .successorRequired
        }
    }
}

struct DiagnosticsMessageFacts: Equatable, Sendable {
    let timeToAppearMilliseconds: DiagnosticsMeasurement<Double>
    let sendHistoryBytes: DiagnosticsMeasurement<Int>
    let refreshInterval: DiagnosticsMeasurement<Duration>
    let attachmentRefusals: [DiagnosticsAttachmentTally]
}

struct DiagnosticsAttachmentTally: Equatable, Sendable {
    enum Kind: String, Sendable {
        case photo, video, audio, file

        init(mime: String) {
            if mime.hasPrefix("image/") { self = .photo }
            else if mime.hasPrefix("video/") { self = .video }
            else if mime.hasPrefix("audio/") { self = .audio }
            else { self = .file }
        }
    }

    enum Reason: String, Sendable {
        case notSupported = "not-supported"
        case wrongType = "wrong-type"
        case tooLarge = "too-large"
        case tooMany = "too-many"
        case other
    }

    private struct Bucket: Hashable {
        let kind: Kind
        let reason: Reason
    }

    let kind: Kind
    let reason: Reason
    let count: Int

    static func counting(_ entries: [AttachmentRefusalLog.Entry]) -> [Self] {
        var counts: [Bucket: Int] = [:]
        for entry in entries {
            let bucket = Bucket(kind: Kind(mime: entry.mime), reason: Reason(rawValue: entry.reason) ?? .other)
            counts[bucket, default: 0] += 1
        }
        return counts.map { Self(kind: $0.key.kind, reason: $0.key.reason, count: $0.value) }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.reason.rawValue < $1.reason.rawValue
        }
    }
}

struct DiagnosticsNotificationFacts: Equatable {
    enum Registration: Equatable {
        case registered
        case status(DiagnosticsStatus)

        init(_ value: PushRegistrationProbe.Outcome?) {
            self = switch value {
            case .registered?: .registered
            case .failed?: .status(.couldntCheck)
            case .denied?, .notDetermined?, nil: .status(.notChecked)
            }
        }
    }

    struct Withdrawal: Hashable, Sendable {
        let time: Date
        let count: Int
    }

    struct Unreadable: Hashable, Sendable {
        let time: Date
        /// Why the phone couldn't show what the notification said, in a sentence.
        let reason: String
    }

    let permission: AppPermissionStatus?
    let registration: Registration
    let registrationTime: DiagnosticsMeasurement<Date> = .notRecorded
    /// Only the entries still listed in Notification Center, not all deliveries.
    let currentlyListed: [Date]
    let unreadable: DiagnosticsHistory<Unreadable>
    let withdrawn: [Withdrawal]

    var listedCount: Int { currentlyListed.count }
    var unreadableCount: Int? {
        if case let .entries(entries) = unreadable { return entries.count }
        return nil
    }
    var withdrawnCount: Int { withdrawn.reduce(0) { $0 + $1.count } }
}

/// Page-owned reads of existing local facts. No closure requests permission,
/// opens a connection, checks membership, or loads or creates an identity.
@MainActor
struct DiagnosticsLocalFacts {
    let approval: () -> DiagnosticsApprovalReadiness
    let messages: () async -> DiagnosticsMessageFacts
    let avatarFailures: () async -> [Date]
    let notifications: () async -> DiagnosticsNotificationFacts

    static func live(activity: UserActivityMonitor?) -> Self {
        Self(approval: { DiagnosticsApprovalReadiness(DeviceApprovalModel.shared.actionKey) }, messages: {
            let send = SendBubbleDiagnostics.shared.latest
            let interval = activity.flatMap { $0.isObserving ? PollCadence.interval(idleSeconds: $0.idleSeconds) : nil }
            let refusals = await AttachmentRefusalLog.shared.all()
            return messageSnapshot(send: send, interval: interval, refusals: refusals)
        }, avatarFailures: {
            await AvatarRenderDiagnosticLog.shared.all().map(\.at).sorted(by: >)
        }, notifications: {
            let center = UNUserNotificationCenter.current()
            let authorization = await center.notificationSettings().authorizationStatus
            let listed = await center.deliveredNotifications().map(\.date)
            let withdrawn = await PushWakeLog.shared.all()
            return notificationSnapshot(permission: AppPermissionStatus(notifications: authorization),
                registration: PushRegistrationReport.shared.outcome, currentlyListed: listed,
                unreadable: PushFailureHistory.shared()?.entries(), wakes: withdrawn)
        })
    }

    static func messageSnapshot(send: SendBubbleDiagnostics.Sample?, interval: Duration?,
                                refusals: [AttachmentRefusalLog.Entry]) -> DiagnosticsMessageFacts {
        DiagnosticsMessageFacts(timeToAppearMilliseconds: .init(send?.milliseconds),
            sendHistoryBytes: .init(send?.storeBytes), refreshInterval: .init(interval),
            attachmentRefusals: DiagnosticsAttachmentTally.counting(refusals))
    }

    static func notificationSnapshot(permission: AppPermissionStatus?, registration: PushRegistrationProbe.Outcome?,
                                     currentlyListed: [Date], unreadable: [PushFailureHistory.Entry]?,
                                     wakes: [PushWakeLog.Entry]) -> DiagnosticsNotificationFacts {
        DiagnosticsNotificationFacts(permission: permission, registration: .init(registration),
            currentlyListed: currentlyListed.sorted(by: >),
            unreadable: unreadable.map { .entries($0.map { .init(time: $0.time, reason: $0.reason) }.sorted { $0.time > $1.time }) } ?? .unavailable,
            withdrawn: wakes.filter { $0.outcome == .removed && $0.removed > 0 }
                .map { .init(time: $0.at, count: $0.removed) }.sorted { $0.time > $1.time })
    }
}
