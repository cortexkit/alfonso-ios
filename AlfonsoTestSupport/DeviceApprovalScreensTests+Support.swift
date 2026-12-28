import Foundation
import Testing
@testable import Alfonso
import SubcFed

/// Cards built from the published device-approval samples, decoded by
/// SubcFed's own view decoders the way the lists and notices are.
enum DeviceApprovalScreenSamples {
    /// Midnight UTC on 1 January 1970 plus an hour: the samples are created
    /// one second after the epoch and fall due two days later.
    static let now = Date(timeIntervalSince1970: 3_600)

    static var clock: DeviceApprovalClock {
        DeviceApprovalClock(
            now: now, calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "UTC")!)
    }

    static func enrollmentView(_ line: Int = 0, _ change: (inout [String: Any]) -> Void = { _ in }) throws
        -> DeviceApprovalEnrollmentView
    {
        var view = try DeviceApprovalVectors.noticePayload(line)["enrollment"] as? [String: Any] ?? [:]
        change(&view)
        return try DeviceApprovalEnrollmentView(json: DeviceApprovalVectors.json(view))
    }

    static func enrollment(_ line: Int = 0, thisPhone: Bool = false, _ change: (inout [String: Any]) -> Void = { _ in })
        throws -> DeviceApprovalSubject
    {
        .enrollment(DeviceApprovalEnrollmentCard(
            view: try enrollmentView(line, change), noticeID: "01ARZ3NDEKTSV4RRFFQ69G5FAX", isThisPhone: thisPhone))
    }

    static func removal(_ line: Int = 2, thisPhone: Bool = false, _ change: (inout [String: Any]) -> Void = { _ in })
        throws -> DeviceApprovalSubject
    {
        var view = try DeviceApprovalVectors.noticePayload(line)["removal"] as? [String: Any] ?? [:]
        change(&view)
        return .removal(DeviceApprovalRemovalCard(
            view: try DeviceApprovalRemovalView(json: DeviceApprovalVectors.json(view)),
            noticeID: "01ARZ3NDEKTSV4RRFFQ69G5FAZ", isThisPhone: thisPhone))
    }

    static func merge(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> DeviceApprovalSubject {
        var view = try DeviceApprovalVectors.noticePayload(4)["merge"] as? [String: Any] ?? [:]
        change(&view)
        return .merge(DeviceApprovalMergeCard(
            view: try DeviceApprovalMergeView(json: DeviceApprovalVectors.json(view)), noticeID: "01ARZ3NDEKTSV4RRFFQ69G5FB0"))
    }

    static func present(
        _ subject: DeviceApprovalSubject, outcome: DeviceApprovalActionOutcome? = nil,
        resolution: DeviceApprovalResolution? = nil, key: DeviceApprovalActionKeyStatus = .ready(phoneKeyID: "k"),
        predecessorName: String? = nil, isAlsoJoining: Bool = false
    ) -> DeviceApprovalCardPresentation {
        DeviceApprovalCardPresentation.make(
            subject, outcome: outcome, resolution: resolution, keyStatus: key,
            predecessorName: predecessorName, isAlsoJoining: isAlsoJoining, clock: clock)
    }
}
