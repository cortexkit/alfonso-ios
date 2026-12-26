import UIKit

/// Keeps each agent's notification picture current in the folder the app
/// shares with the notification extension (see `NotificationPicture`).
///
/// A picture is the creature as the home screen draws it for the chat's
/// message bar, without its ground shadow, centred on the agent's own pale
/// colour, as on its page. iOS crops it to a circle.
///
/// A picture is written only when its creature changes. The folder keeps an
/// index of the drawing each file was made from, so a launch doesn't write
/// every picture again. At most `perPoll` pictures are written per call, on
/// the main thread, so the first launch spreads its writes over several polls
/// rather than stalling the dock while it scrolls.
@MainActor
final class NotificationPictureWriter {
    /// An agent whose avatar, the creature drawn for it on the home screen,
    /// can be made into a notification picture.
    struct Agent: Equatable {
        let agentID: String
        /// Names the drawing: the avatar's fingerprint, type and version, and
        /// the picture's own style. A different key means a new picture.
        let drawingKey: String
        let tint: CreatureTint

        init(agentID: String, avatar: ResolvedAgentAvatar, tint: CreatureTint = .neutral) {
            self.agentID = agentID
            self.tint = tint
            drawingKey = [
                avatar.fingerprint, avatar.type, avatar.version.map(String.init) ?? "-",
                "style\(NotificationPictureWriter.style)",
            ].joined(separator: "|")
        }
    }

    /// Raise it to redraw every picture after a change to how they are drawn.
    nonisolated static let style = 3
    static let perPoll = 2
    /// The picture's side in points, at three pixels per point. iOS shows a
    /// sender's picture about 40 points across.
    static let side: CGFloat = 60

    private let folder: URL?
    struct FileSystem {
        var fileURL: (URL, String) -> URL = { $0.appendingPathComponent($1, isDirectory: false) }
        var read: (URL) throws -> Data = { try Data(contentsOf: $0) }
        var exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
        var createDirectory: (URL) throws -> Void = { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
        var write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    }
    private let fileSystem: FileSystem
    private let indexURL: URL?
    // Files deleted while the app runs are restored at the next launch.
    // No other writer removes pictures, so known files need no per-poll stat.
    private var knownFiles = Set<String>()
    private var directoryReady = false
    private var index: [String: String] = [:]
    private static let indexName = "index.json"

    init(folder: URL? = NotificationPicture.folder(), fileSystem: FileSystem = FileSystem()) {
        self.folder = folder
        self.fileSystem = fileSystem
        indexURL = folder.map { fileSystem.fileURL($0, Self.indexName) }
        if let folder, let indexURL,
           let data = try? fileSystem.read(indexURL),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            index = saved
            knownFiles = Set(saved.keys.filter {
                fileSystem.exists(fileSystem.fileURL(folder, NotificationPicture.fileName(agentID: $0)))
            })
        }
    }

    /// Writes the pictures of agents whose creature changed since their
    /// picture was made, or whose file is missing. `creature` gives the home
    /// screen's drawing of an agent's creature without its ground shadow, or
    /// nil while it isn't drawn yet; such an agent is tried again next time.
    func update(_ agents: [Agent], creature: (String) -> UIImage?) {
        guard let folder else { return }
        var written = 0
        for agent in agents where written < Self.perPoll {
            guard index[agent.agentID] != agent.drawingKey
                    || !knownFiles.contains(agent.agentID),
                   let image = creature(agent.agentID),
                   let png = Self.picture(creature: image, tint: agent.tint)
            else { continue }
            do {
                if !directoryReady {
                    try fileSystem.createDirectory(folder)
                    directoryReady = true
                }
                let file = fileSystem.fileURL(folder, NotificationPicture.fileName(agentID: agent.agentID))
                try fileSystem.write(png, file)
                index[agent.agentID] = agent.drawingKey
                knownFiles.insert(agent.agentID)
                written += 1
            } catch {
                continue
            }
        }
        guard written > 0, let indexURL, let data = try? JSONEncoder().encode(index) else { return }
        try? fileSystem.write(data, indexURL)
    }

    /// The picture for a creature: the creature inset on its own pale colour,
    /// far enough in to stay inside the circle iOS crops the picture to.
    static func picture(creature: UIImage, tint: CreatureTint = .neutral) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        // Always the light wash. The picture is written once and shown on light
        // and dark lock screens alike, where a pale circle reads like a contact
        // photo; resolving it by the app's appearance at the moment of writing
        // would leave some agents pale and others dark.
        let background = tint.washColor
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        return renderer.pngData { context in
            background.setFill()
            context.fill(bounds)
            creature.draw(in: bounds.insetBy(dx: side * 0.16, dy: side * 0.16))
        }
    }
}
