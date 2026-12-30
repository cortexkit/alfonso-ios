import AvatarKit
import Observation
import SubcChatAskSupport
import UIKit

struct AvatarRasterKey: Hashable, Sendable {
    let fingerprint: String
    let type: String
    let version: UInt32
    let mood: String
    let width: Double
    let height: Double
    let scale: Double
    /// Whether the creature was drawn without its ground shadow. The chat
    /// composer shows the agent's creature beside its text field, where a
    /// shadow would have no ground to fall on.
    let withoutGroundShadow: Bool

    init(
        fingerprint: String, type: String, version: UInt32, mood: Mood,
        size: CGSize, scale: CGFloat, withoutGroundShadow: Bool = false
    ) {
        self.fingerprint = fingerprint
        self.type = type
        self.version = version
        self.mood = mood.rawValue
        width = Double(size.width)
        height = Double(size.height)
        self.scale = Double(scale)
        self.withoutGroundShadow = withoutGroundShadow
    }
}

/// A byte-bounded least-recently-used cache of rendered pixels.
@MainActor
final class AvatarRasterCache {
    // Includes both the dock's pixels and the capped page-sized drawings.
    static let defaultByteLimit = 16 * 1_024 * 1_024

    private struct Entry {
        let image: UIImage
        let cost: Int
        var lastAccess: UInt64
    }

    private let byteLimit: Int
    // Page-sized drawings can use at most a quarter of the existing budget,
    // leaving at least three quarters available for the dock's small ones.
    private let largeByteLimit: Int
    private var entries: [AvatarRasterKey: Entry] = [:]
    private var totalCost = 0
    private var largeCost = 0
    private var accessClock: UInt64 = 0

    init(byteLimit: Int = defaultByteLimit) {
        precondition(byteLimit >= 0, "avatar raster cache byte limit must not be negative")
        self.byteLimit = byteLimit
        self.largeByteLimit = byteLimit / 4
    }

    func image(
        for key: AvatarRasterKey,
        render: () throws -> UIImage?
    ) rethrows -> UIImage? {
        if var entry = entries[key] {
            entry.lastAccess = nextAccess()
            entries[key] = entry
            return entry.image
        }

        guard let image = try render() else { return nil }
        let cost = Self.cost(of: image)
        guard byteLimit > 0, cost <= byteLimit else { return image }

        let large = isLarge(key)
        if large, cost > largeByteLimit { return image }

        while large && largeCost + cost > largeByteLimit {
            guard let leastRecent = entries.filter({ isLarge($0.key) }).min(by: {
                $0.value.lastAccess < $1.value.lastAccess
            })?.key else { return image }
            remove(leastRecent)
        }
        while totalCost + cost > byteLimit {
            guard let leastRecent = entries.min(by: {
                $0.value.lastAccess < $1.value.lastAccess
            })?.key else { return image }
            remove(leastRecent)
        }
        entries[key] = Entry(image: image, cost: cost, lastAccess: nextAccess())
        totalCost += cost
        if large { largeCost += cost }
        return image
    }

    func removeAll() {
        entries.removeAll(keepingCapacity: false)
        totalCost = 0
        largeCost = 0
    }

    /// The pixels kept for `key`, without drawing any.
    func cached(_ key: AvatarRasterKey) -> UIImage? {
        guard var entry = entries[key] else { return nil }
        entry.lastAccess = nextAccess()
        entries[key] = entry
        return entry.image
    }

    var count: Int { entries.count }

    static func cost(of image: UIImage) -> Int {
        if let pixels = image.cgImage {
            return pixels.bytesPerRow * pixels.height
        }
        let width = Int(ceil(image.size.width * image.scale))
        let height = Int(ceil(image.size.height * image.scale))
        return width * height * 4
    }

    private func remove(_ key: AvatarRasterKey) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        totalCost -= entry.cost
        if isLarge(key) { largeCost -= entry.cost }
    }

    private func isLarge(_ key: AvatarRasterKey) -> Bool {
        key.width > AlfonsoDockView.restingDiameter || key.height > AlfonsoDockView.restingDiameter
    }

    private func nextAccess() -> UInt64 {
        accessClock &+= 1
        return accessClock
    }
}

/// Clears the shared avatar pixels under memory pressure.
@MainActor
final class AvatarRenderResources: NSObject {
    static let shared = AvatarRenderResources()

    let rasterCache: AvatarRasterCache
    private let notificationCenter: NotificationCenter

    init(
        rasterCache: AvatarRasterCache = AvatarRasterCache(),
        notificationCenter: NotificationCenter = .default,
        memoryWarningName: Notification.Name = UIApplication.didReceiveMemoryWarningNotification
    ) {
        self.rasterCache = rasterCache
        self.notificationCenter = notificationCenter
        super.init()
        notificationCenter.addObserver(
            self,
            selector: #selector(removeAllForMemoryWarning),
            name: memoryWarningName,
            object: nil)
    }

    deinit {
        notificationCenter.removeObserver(self)
    }

    func removeAll() {
        rasterCache.removeAll()
    }

    @objc private func removeAllForMemoryWarning() {
        removeAll()
    }
}

enum AgentCreatureMood {
    /// Only a board the phone has read can contribute lane state.
    struct BoardFacts: Equatable, Sendable {
        let isBlocked: Bool

        init(lanes: [BoardLaneEntry]) {
            var hasExternalWait = false
            for entry in lanes {
                guard case let .lane(lane) = entry else { continue }
                for item in lane.items {
                    let state = BoardLanePresentation.state(of: item)
                    if state == .active {
                        isBlocked = false
                        return
                    }
                    if state == .blocked, let wait = item.wait,
                       !BoardLanePresentation.waitsOnReader(item), !BoardLanePresentation.waitHasEnded(wait) {
                        hasExternalWait = true
                    }
                }
            }
            isBlocked = hasExternalWait
        }
    }

    static func sleepBoundary(activityAtMs: Int64) -> Date {
        Date(timeIntervalSince1970: Double(activityAtMs) / 1_000 + 86_400)
    }

    /// `computerAnswers` is false while the agent's computer is silent. What it said last still counts, except that
    /// the agent is busy: the turn may have ended long ago.
    static func resolve(activity: String?, activityAtMs: Int64?, needsYou: Bool,
                        board: BoardFacts?, now: Date, computerAnswers: Bool = true) -> Mood {
        if activity == "busy", computerAnswers { return .working }
        if needsYou { return .waiting }
        // A turn that stands still until its account may be used again.
        if activity == "paused", computerAnswers { return .sleepy }
        if let activityAtMs, now > sleepBoundary(activityAtMs: activityAtMs) { return .sleepy }
        if board?.isBlocked == true { return .blocked }
        return .neutral
    }
}

/// Keeps an already mounted creature tile current without rebuilding its row.
@MainActor
enum AgentCreatureImages {
    static func follow<View: UIView>(
        _ view: View, agentID: String, in directory: AgentCreatureDirectory = .shared,
        update: @escaping @MainActor (View, UIImage) -> Void
    ) {
        let image = withObservationTracking {
            directory.entry(agentID: agentID)?.creature
        } onChange: { [weak view, weak directory] in
            Task { @MainActor in
                guard let view, let directory else { return }
                follow(view, agentID: agentID, in: directory, update: update)
            }
        }
        if let image { update(view, image) }
    }
}

/// Prepares the core's finished creature images off the main thread, then
/// keeps their pixels so lookups never delay the UI with rendering.
@MainActor
final class AvatarRenderer {
    typealias DiagnosticReporter = @MainActor (String) -> Void
    typealias Generator = @Sendable (String, String, UInt32, Mood, UInt32, AvatarImageOptions) throws -> AvatarImage

    static let shared = AvatarRenderer()

    private let resources: AvatarRenderResources
    private let reportDiagnostic: DiagnosticReporter
    private let generate: Generator
    private let backgroundTints = CreatureBackgroundTintCache()
    private final class PictureTint {
        let value: CreatureTint
        init(_ value: CreatureTint) { self.value = value }
    }
    private let pictureTints = NSMapTable<UIImage, PictureTint>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    // A different size cannot fix a malformed genome or unsupported drawing.
    // A size error, on the other hand, must not suppress a later valid size.
    private var failedDrawings: Set<DrawingKey> = []
    private var failedSizes: Set<AvatarRasterKey> = []

    init(
        resources: AvatarRenderResources = .shared,
        reportDiagnostic: @escaping DiagnosticReporter = { detail in
            Task.detached { AvatarRenderDiagnosticLog.shared.record(detail) }
        },
        generate: @escaping Generator = AvatarRenderer.builtInGenerator
    ) {
        self.resources = resources
        self.reportDiagnostic = reportDiagnostic
        self.generate = generate
    }

    nonisolated static let builtInGenerator: Generator = { genome, type, version, mood, sizePx, options in
        guard let bytes = genomeBytes(fromHex: genome) else { throw GenomeTextError() }
        return try renderImageViaCore(
            genomeBytes: bytes, type: type, version: version, mood: mood,
            sizePx: sizePx, options: options)
    }

    /// One creature image a caller will ask for.
    struct Request: Equatable, Sendable {
        let avatar: ResolvedAgentAvatar
        let size: CGSize
        let scale: CGFloat
        let mood: Mood
        let withoutGroundShadow: Bool

        init(
            avatar: ResolvedAgentAvatar, size: CGSize, scale: CGFloat,
            mood: Mood = .neutral, withoutGroundShadow: Bool = false
        ) {
            self.avatar = avatar
            self.size = size
            self.scale = scale
            self.mood = mood
            self.withoutGroundShadow = withoutGroundShadow
        }
    }

    private struct DrawingKey: Hashable {
        let fingerprint: String
        let avatarType: String
        let version: UInt32
        let mood: String

        init(_ key: AvatarRasterKey) {
            fingerprint = key.fingerprint
            avatarType = key.type
            version = key.version
            mood = key.mood
        }
    }

    /// Draws the missing pixel variants concurrently. Only cache updates and
    /// diagnostics come back to the main actor.
    func prepare(_ requests: [Request]) async {
        async let preparedTints: Void = backgroundTints.prepare(requests.map(\.avatar))
        var missing: [AvatarRasterKey: Request] = [:]
        for request in requests {
            guard let key = Self.rasterKey(request), resources.rasterCache.cached(key) == nil,
                  !hasFailed(key) else { continue }
            missing[key] = request
        }
        let generate = self.generate
        await withTaskGroup(of: (AvatarRasterKey, Result<UIImage, Error>).self) { group in
            for (key, request) in missing {
                group.addTask {
                    (key, Result { try Self.makeImage(request, version: key.version, using: generate) })
                }
            }
            for await (key, result) in group {
                guard !Task.isCancelled else { return }
                if let image = accept(result, for: key) {
                    _ = resources.rasterCache.image(for: key) { image }
                }
            }
        }
        await preparedTints
    }

    /// The call screen needs its own large image without taking space from
    /// the cache used by the dock and pages.
    func render(_ request: Request) async -> UIImage? {
        async let preparedTint: Void = backgroundTints.prepare([request.avatar])
        guard let key = Self.rasterKey(request), !hasFailed(key) else {
            await preparedTint
            return nil
        }
        let generate = self.generate
        let result = await Task.detached {
            Result { try Self.makeImage(request, version: key.version, using: generate) }
        }.value
        await preparedTint
        guard !Task.isCancelled else { return nil }
        return accept(result, for: key)
    }

    func tint(for avatar: ResolvedAgentAvatar?, creature: UIImage? = nil) -> CreatureTint {
        guard let avatar else { return .neutral }
        if avatar.type == classicAvatarType {
            guard let creature else { return .neutral }
            if let cached = pictureTints.object(forKey: creature) { return cached.value }
            let tint = CreatureTint(picture: creature)
            pictureTints.setObject(PictureTint(tint), forKey: creature)
            return tint
        }
        return backgroundTints.tint(for: avatar) ?? .neutral
    }

    struct PreparedFace {
        let image: UIImage?
        let tint: CreatureTint
    }

    /// Keep a face and its tint together while a new genome or drawing arrives.
    func preparedFace(_ request: Request?) -> PreparedFace? {
        guard let request, let key = Self.rasterKey(request), !hasFailed(key) else {
            return PreparedFace(image: nil, tint: .neutral)
        }
        guard let image = resources.rasterCache.cached(key) else { return nil }
        if request.avatar.type == classicAvatarType {
            return PreparedFace(image: image, tint: tint(for: request.avatar, creature: image))
        }
        guard let tint = backgroundTints.tint(for: request.avatar) else { return nil }
        return PreparedFace(image: image, tint: tint)
    }

    private func hasFailed(_ key: AvatarRasterKey) -> Bool {
        failedDrawings.contains(DrawingKey(key)) || failedSizes.contains(key)
    }

    private func accept(_ result: Result<UIImage, Error>, for key: AvatarRasterKey) -> UIImage? {
        switch result {
        case .success(let image):
            return image
        case .failure(let error):
            let isNew = (error as? CoreRenderError) == .invalidArgument
                ? failedSizes.insert(key).inserted
                : failedDrawings.insert(DrawingKey(key)).inserted
            if isNew { report(error, type: key.type, version: key.version) }
            return nil
        }
    }

    private nonisolated static func makeImage(
        _ request: Request, version: UInt32, using generate: Generator
    ) throws -> UIImage {
        // The core produces a square image; fit it inside the requested box.
        let side = min(request.size.width, request.size.height)
        guard let sizePx = UInt32(exactly: (side * request.scale).rounded()) else {
            throw CoreRenderError.invalidArgument
        }
        let output = try generate(
            request.avatar.genome, request.avatar.type, version, request.mood, sizePx,
            AvatarImageOptions(groundShadow: request.withoutGroundShadow ? .drop : .keep))
        let sidePx = Int(output.sizePx)
        // The provider owns the core's top-first RGBA bytes for as long as
        // the image is alive. No drawing or byte-order conversion is needed.
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(output.pixels) as CFData),
              let pixels = CGImage(
                width: sidePx, height: sidePx, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: 4 * sidePx, space: space,
                bitmapInfo: [.byteOrder32Big, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)],
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw CoreRenderError.invalidResponse }
        return UIImage(cgImage: pixels, scale: request.scale, orientation: .up)
    }

    /// The raster cache key for a request, or nil when it can't be drawn: no
    /// stored version, or no area to draw in.
    private static func rasterKey(_ request: Request) -> AvatarRasterKey? {
        guard let storedVersion = request.avatar.version,
              let version = UInt32(exactly: storedVersion),
              request.size.width > 0,
              request.size.height > 0,
              request.scale > 0
        else { return nil }
        return AvatarRasterKey(
            fingerprint: request.avatar.fingerprint,
            type: request.avatar.type,
            version: version,
            mood: request.mood,
            size: request.size,
            scale: request.scale,
            withoutGroundShadow: request.withoutGroundShadow)
    }

    func image(_ request: Request) -> UIImage? {
        cachedImage(request)
    }

    /// Looks up prepared pixels without synchronously drawing a cache miss.
    func cachedImage(_ request: Request) -> UIImage? {
        guard let key = Self.rasterKey(request) else { return nil }
        return resources.rasterCache.cached(key)
    }

    /// Returns prepared pixels, including the shadow variant used by the composer.
    func image(
        avatar: ResolvedAgentAvatar?, size: CGSize, scale: CGFloat,
        mood: Mood = .neutral, withoutGroundShadow: Bool = false
    ) -> UIImage? {
        guard let avatar else { return nil }
        let request = Request(
            avatar: avatar, size: size, scale: scale, mood: mood,
            withoutGroundShadow: withoutGroundShadow)
        return cachedImage(request)
    }

    /// Reports why a creature couldn't be drawn. A type or version this build
    /// doesn't know is one it can't depict: it draws blank, and nothing is
    /// wrong with the row, so it isn't reported. A genome of the wrong length
    /// or that isn't hexadecimal is a malformed row.
    private func report(_ error: any Error, type: String, version: UInt32) {
        if error is GenomeTextError {
            reportDiagnostic("Malformed avatar genome: not hexadecimal text.")
        } else if let error = error as? CoreRenderError {
            switch error {
            case .unsupportedType, .unsupportedVersion:
                return
            case .genomeLength:
                reportDiagnostic("Malformed avatar genome: wrong length for \(type) version \(version).")
            default:
                reportDiagnostic("Avatar render failed in the built-in generator: \(error)")
            }
        } else {
            reportDiagnostic("Avatar render failed unexpectedly: \(error)")
        }
    }

    /// Thrown when a genome's text spells no bytes: it has a character that
    /// isn't hexadecimal, or an odd number of characters.
    fileprivate struct GenomeTextError: Error {}

    /// The bytes a genome's hexadecimal text spells, at any length: a classic
    /// genome is 1,024 bytes and a wild one 16,384, and the package's core
    /// checks the length for the type. Nil when the text isn't hexadecimal.
    nonisolated static func genomeBytes(fromHex hex: String) -> [UInt8]? {
        let text = Array(hex.utf8)
        guard text.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.count / 2)
        var index = 0
        while index < text.count {
            guard let high = nibble(text[index]), let low = nibble(text[index + 1]) else { return nil }
            bytes.append(high << 4 | low)
            index += 2
        }
        return bytes
    }

    private nonisolated static func nibble(_ character: UInt8) -> UInt8? {
        switch character {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return character - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return character - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return character - UInt8(ascii: "A") + 10
        default: return nil
        }
    }
}

@MainActor
final class AgentAvatarImageView: CreatureImageView {
    private struct Request: Equatable {
        let avatar: ResolvedAgentAvatar?
        let width: Double
        let height: Double
        let scale: Double
        let mood: String
    }

    private var request: Request?
    private var imageTask: Task<Void, Never>?
    private var reservedSize = CGSize.zero

    deinit { imageTask?.cancel() }

    override var intrinsicContentSize: CGSize { reservedSize }

    func configure(
        avatar: ResolvedAgentAvatar?, size: CGSize, scale: CGFloat, mood: Mood,
        renderer: AvatarRenderer
    ) {
        let next = Request(
            avatar: avatar,
            width: Double(size.width),
            height: Double(size.height),
            scale: Double(scale),
            mood: mood.rawValue)
        guard next != request else { return }
        request = next
        reservedSize = size
        imageTask?.cancel()
        image = renderer.image(avatar: avatar, size: size, scale: scale, mood: mood)
        if image == nil, let avatar {
            let renderRequest = AvatarRenderer.Request(avatar: avatar, size: size, scale: scale, mood: mood)
            imageTask = Task { [weak self] in
                await renderer.prepare([renderRequest])
                guard !Task.isCancelled else { return }
                self?.image = renderer.cachedImage(renderRequest)
            }
        }
        contentMode = .scaleAspectFit
        isOpaque = false
        invalidateIntrinsicContentSize()
    }
}
