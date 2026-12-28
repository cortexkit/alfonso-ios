import Foundation

extension AppStores {
    var boards: BoardSnapshotStore { store { BoardSnapshotStore(directory: places.boards, mayKeep: mayKeepCopies) } }
}
