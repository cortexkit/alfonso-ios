import UIKit

/// Local reads belong to the visible page, not to its layout or text measurement.
class DiagnosticsLocalSnapshotPage<Snapshot>: DiagnosticsMenuPage {
    private let read: () async -> Snapshot
    private var readTask: Task<Void, Never>?
    private(set) var snapshot: Snapshot?
    var isReading: Bool { readTask != nil }

    init(title: String, read: @escaping () async -> Snapshot, onBack: @escaping () -> Void) {
        self.read = read
        super.init(title: title, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if snapshot == nil && readTask == nil { readSnapshot() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        readTask?.cancel()
        readTask = nil
    }

    func readSnapshot() {
        readTask?.cancel()
        readTask = Task { [weak self, read] in
            guard !Task.isCancelled else { return }
            let result = await read()
            guard !Task.isCancelled, let self else { return }
            readTask = nil
            snapshot = result
            refresh()
        }
        refresh()
    }

    deinit { readTask?.cancel() }
}
