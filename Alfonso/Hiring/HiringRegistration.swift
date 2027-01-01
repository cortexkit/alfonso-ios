import Foundation

/// A form remembers every set of words it has sent, even after a refusal or a change back to an earlier name.
struct HiringRegistrationKeys {
    private struct Words: Hashable {
        let computer: Int
        let name: String
        let workspace: HiringWire.Register.Workspace
    }

    private var sent: [Words: HiringWire.Register] = [:]

    mutating func request(computer: Int, project: HiringChoices.NewProject, fonso: String,
                          workspace: HiringWire.Register.Workspace) -> HiringWire.Register {
        let name = project.name(fonso: fonso)
        let words = Words(computer: computer, name: name, workspace: workspace)
        // Swift takes two spellings of a letter for the same, such as "é" in one piece or as "e" with an accent. The computer compares what it
        // gets, so the same key goes out with the text that went out first.
        let first = sent[words] ?? .init(requestKey: UUID().uuidString.lowercased(), name: name, workspace: workspace, followsFonsoName: false)
        sent[words] = first
        return .init(requestKey: first.requestKey, name: first.name, workspace: first.workspace, followsFonsoName: project == .likeTheFonso)
    }
}

/// One press that makes a place and can then hire a Fonso into it while the steps still show.
@MainActor
final class HiringRegistration {
    final class Gate: Sendable {
        private let open = LockedValue(true)
        var isOpen: Bool { open.withLock { $0 } }
        fileprivate func close() { open.withLock { $0 = false } }
    }

    let request: HiringWire.Register
    private let gate = Gate()
    private let send: @MainActor (HiringWire.Register, Gate) async -> HiringWire.Register.End
    private let didMake: @MainActor (HiringWire.Register.Made, Gate) -> HiringProgress?
    private let settled: @MainActor (HiringWire.Register.End, _ sheetOpen: Bool) -> Void
    private(set) var end: HiringWire.Register.End?
    private(set) var isMaking = false
    /// An earlier try has no answer, so the project may be there.
    private var mayBeMade = false
    private(set) var hire: HiringProgress?
    var onChange: (() -> Void)?

    init(request: HiringWire.Register, send: @escaping @MainActor (HiringWire.Register, Gate) async -> HiringWire.Register.End,
         didMake: @escaping @MainActor (HiringWire.Register.Made, Gate) -> HiringProgress?,
         settled: @escaping @MainActor (HiringWire.Register.End, Bool) -> Void = { _, _ in }) {
        self.request = request
        self.send = send
        self.didMake = didMake
        self.settled = settled
    }

    func close() { gate.close() }

    func attempt() {
        guard gate.isOpen, !isMaking else { return }
        if case .made = end {
            if hire?.state != .started { hire?.attempt() }
            return
        }
        guard end == nil || end == .unsure || end == .notSent else { return }
        isMaking = true
        end = nil
        onChange?()
        // The reply can outlive the sheet. Keep receiving it, but let the write check stop a hire that hasn't left yet.
        Task {
            var reply = await send(request, gate)
            if reply == .unsure { mayBeMade = true }
            if reply == .notSent, mayBeMade { reply = .unsure }
            end = reply
            if case .made(let made) = reply {
                hire = didMake(made, gate)
                hire?.onChange = { [weak self] in self?.onChange?() }
            }
            isMaking = false
            onChange?()
            settled(reply, gate.isOpen)
            if gate.isOpen, case .made = reply { hire?.attempt() }
        }
    }
}
