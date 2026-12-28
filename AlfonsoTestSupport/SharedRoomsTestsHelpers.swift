import Foundation
import Testing
import SubcFed
@testable import Alfonso

@MainActor
enum SharedRoomsTestsHelpers {
    static func candidate(_ name: String) -> RoomsViewModel.InviteCandidate {
        .init(agentID: name, name: name, author: .init(name: name, creature: nil, tint: RoomStyle.tint(for: name), isSelf: false))
    }
}
