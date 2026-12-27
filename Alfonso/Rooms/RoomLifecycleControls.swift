import UIKit

@MainActor
final class RoomLifecycleControls {
    typealias Kind = RoomLifecycleActions.Action.Kind
    static let confirmationForm = PaperConfirmationController.RegularForm(width: 580, bottomBelowWindowCenter: 320)
    struct State: Equatable {
        let canLeave: Bool
        let canAdjourn: Bool
        let leaving: Bool
        let adjourning: Bool
        let result: String?

        var running: Bool { leaving || adjourning }
    }

    private let model: RoomsViewModel
    private let changed: () -> Void
    private var failure: String?
    private var notice: String?

    init(model: RoomsViewModel, changed: @escaping () -> Void) {
        self.model = model
        self.changed = changed
    }

    private var canLeave: Bool {
        guard model.canLeave, let roomId = model.activeRoomId, !model.leftRooms.contains(roomId) else { return false }
        if let caller = model.snapshot?.callerMember, let entered = model.snapshot?.enteredMembers {
            return entered.contains(caller.identity)
        }
        return true
    }

    var state: State {
        let left = model.activeRoomId.map { model.leftRooms.contains($0) } == true
        return State(canLeave: canLeave, canAdjourn: model.offersAdjourn,
                     leaving: model.isFinishingRoom(.leave), adjourning: model.isFinishingRoom(.adjourn),
                      result: failure ?? notice ?? (left ? String(localized: .Rooms.memberYouLeft) : nil))
    }

    func complete(_ kind: Kind) {
        Task {
            let roomId = model.activeRoomId
            let computer = model.activeLifecycleComputerName
            do {
                let result = try await model.finishRoom(kind)
                failure = nil
                let left = roomId.map { model.leftRooms.contains($0) } == true
                notice = kind == .adjourn || left ? result : nil
            } catch let error as RoomWriteRejected {
                notice = nil
                failure = kind == .leave ? nil : model.adjournRefusal(error)
            } catch { failure = RoomLifecycleWording.failure(error, computer: computer) }
            changed()
        }
    }

    static func confirmation(kind: Kind, title: String?, confirm: @escaping () -> Void = {}) -> PaperConfirmationController {
        PaperConfirmationController(.init(title: String(localized: kind == .adjourn ? .Rooms.memberAdjournTitle(title: title) : .Rooms.memberLeaveTitle(title: title)),
            message: kind == .adjourn ? String(localized: .Rooms.memberAdjournText)
                : String(localized: .Rooms.memberLeaveText),
            confirmTitle: kind == .adjourn ? String(localized: .Rooms.memberAdjourn) : String(localized: .Rooms.memberLeave), multilineTextSpacing: 2.2),
            regularForm: confirmationForm, onConfirm: confirm)
    }
}
