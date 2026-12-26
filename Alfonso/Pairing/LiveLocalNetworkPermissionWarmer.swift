import Foundation
import Network

/// Real Local Network permission warmer. A short-lived Bonjour browse is
/// Apple's documented trigger for the local-network prompt: browsing raises it
/// without needing a reachable peer, unlike a dial to a concrete address
/// (which would fail into the modal mid-ceremony — the exact failure mode the
/// pairing design forbids). The browse is abandoned after a few seconds; only
/// the prompt matters, not the results.
final class LiveLocalNetworkPermissionWarmer: LocalNetworkPermissionWarmer {
    /// An empty file, written once a warm-up has run to its end.
    private let marker: URL
    private let browse: @Sendable () async -> Void

    init(marker: URL = LiveLocalNetworkPermissionWarmer.installMarker,
         browse: @escaping @Sendable () async -> Void = LiveLocalNetworkPermissionWarmer.browseBriefly) {
        self.marker = marker
        self.browse = browse
    }

    func warm() async {
        await browse()
        // A cancelled browse may have ended before iOS raised the prompt.
        guard !Task.isCancelled else { return }
        recordFinished()
    }

    func hasFinishedBefore() async -> Bool {
        FileManager.default.fileExists(atPath: marker.path)
    }

    /// Kept out of backups, because a backup can be restored to a phone that
    /// has never shown the prompt.
    private func recordFinished() {
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        try? FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? Data().write(to: marker, options: .atomic)) != nil else { return }
        var file = marker
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    static var installMarker: URL { AppStores.current.places.localNetworkWarmed }

    @Sendable static func browseBriefly() async {
        let browser = NWBrowser(
            for: .bonjour(type: "_cortexkit._tcp", domain: nil),
            using: NWParameters())
        browser.start(queue: DispatchQueue(label: "local-network-warmer"))
        // Long enough for the system to register interest and raise the
        // prompt; the user answers the modal on their own time — iOS keeps it
        // up independently of this browse.
        try? await Task.sleep(for: .seconds(2))
        browser.cancel()
    }
}
