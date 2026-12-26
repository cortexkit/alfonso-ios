import AvatarKit
import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite(.serialized)
struct ShareSheetRenderTests {
    private func model(photo: Bool = false, count: Int = 2) throws -> (ShareSheetModel, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try ShareTargets(agents: (1...count).map {
            .init(agentId: "a\($0)", name: ["CKIOS", "Alfonso", "Clover", "Fern"][$0 - 1], computer: "c",
                  computerName: "Studio", session: "s\($0)", harness: nil)
        }, rooms: [], namesComputers: false).save(to: root)
        let content: SharedContent
        if photo {
            let photo = SharePhoto(file: "draft.jpg")
            try ShareFolder.writeDurably(Data([1, 2, 3]), to: photo.url(in: root))
            content = SharedContent(photos: [photo])
        } else {
            content = SharedContent(link: nil, title: nil, text: "A little inspiration for the next chapter.")
        }
        let model = ShareSheetModel(content: content, root: root)
        for index in 1...count { model.toggle("a\(index)") }
        return (model, root)
    }

    private func host(_ content: UIViewController, style: UIUserInterfaceStyle,
                      category: UIContentSizeCategory = .large) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = content
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func snapshot(_ window: UIWindow, name: String, folder: String? = nil) throws -> UIImage {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let data = try #require(image.pngData())
        #expect(data.count > 5_000, "the hosted view must render visible content")
        let environment = ProcessInfo.processInfo.environment
        let path = environment["SHARE_RENDER_DIR"] ?? environment["TEST_RUNNER_SHARE_RENDER_DIR"]
        let root = path.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("share-sheet-renders")
        let directory = folder.map { root.appendingPathComponent($0, isDirectory: true) } ?? root
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(name).png")
        try data.write(to: file)
        print("share sheet render: \(file.path)")
        return image
    }

    private func page(_ model: ShareSheetModel, picture: @escaping (String) -> UIImage?,
                      reduceMotion: Bool = false, onSend: @escaping () -> Void = {}) -> UIViewController {
        SharePickerController(model: model, picture: picture, onCancel: {}, onSend: onSend,
                              reduceMotion: { reduceMotion }).inNavigationController()
    }

    private static func creatureLookup() async throws -> (String) -> UIImage? {
        let renderer = AvatarRenderer()
        let requests = (1...4).map { index in
            let id = "a\(index)"
            let avatar = ResolvedAgentAvatar(agentId: id, fingerprint: "share-render-\(index)",
                genome: String(repeating: ["9874ac90a64ce488cbf0ac1a21a3ce95", "abcdef01234567899876543210fedcba",
                                           "123456789abcdef00fedcba987654321", "fedcba98765432100123456789abcdef"][index - 1], count: 64),
                type: classicAvatarType, version: 2)
            return AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 48, height: 48), scale: 2)
        }
        await renderer.prepare(requests)
        let creatures = try Dictionary(uniqueKeysWithValues: requests.map { request in
            (request.avatar.agentId, try #require(renderer.cachedImage(request)))
        })
        return { creatures[$0] }
    }

    @Test func pickedAndResultRowsKeepTheirColourInLightAndDark() async throws {
        let creature = try await Self.creatureLookup()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let appearance = style == .light ? "light" : "dark"
            for photo in [true, false] {
                let (model, root) = try model(photo: photo)
                defer { try? FileManager.default.removeItem(at: root) }
                let window = try host(page(model, picture: creature), style: style)
                defer { window.isHidden = true; window.rootViewController = nil }
                try await Task.sleep(for: .milliseconds(150))
                let kind = photo ? "photo" : "text"
                let before = try snapshot(window, name: "row-\(kind)-picked-\(appearance)")
                let shares = model.plannedShares()
                model.sendingStarted()
                // An uncertain second target keeps the result rows on screen.
                model.finish(shares, results: [shares[0].item.id: photo ? .willSend : .sent,
                                               shares[1].item.id: .mayHaveArrived])
                #expect(!model.showsSuccess)
                try await Task.sleep(for: .milliseconds(200))
                let after = try snapshot(window, name: "row-\(kind)-result-\(appearance)")
                #expect(colourPixelCount(before) > 1_000, "the creature must actually draw in colour")
                #expect(colourPixelCount(after) >= colourPixelCount(before) * 9 / 10,
                        "the picked creature faded after Send")
            }
        }
    }

    private func colourPixelCount(_ image: UIImage) -> Int {
        guard let cg = image.cgImage, let data = cg.dataProvider?.data else { return 0 }
        let bytes = data as Data
        let stride = cg.bitsPerPixel / 8
        var count = 0
        for y in 0..<cg.height {
            // Only the leading creature column, away from status symbols.
            for x in 30..<min(72, cg.width) {
                let offset = y * cg.bytesPerRow + x * stride
                // Paper and ink are neutral. Measure the creatures' chroma,
                // which drops when a disabled control fades into its background.
                let a = Int(bytes[offset]), g = Int(bytes[offset + 1]), b = Int(bytes[offset + 2])
                let chroma = max(a, g, b) - min(a, g, b)
                if chroma > 50 { count += chroma }
            }
        }
        return count
    }

    @Test func exportsQuietSuccessConfirmations() async throws {
        let creature = try await Self.creatureLookup()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let appearance = style == .light ? "light" : "dark"
            for (name, count, handedOver) in [("one-sent", 1, false), ("three-sent", 3, false),
                                               ("handed-over", 1, true), ("overflow", 4, false)] {
                let (model, root) = try model(count: count)
                defer { try? FileManager.default.removeItem(at: root) }
                let shares = model.plannedShares()
                model.finish(shares, results: Dictionary(uniqueKeysWithValues: shares.map {
                    ($0.item.id, handedOver ? ShareSendResult.willSend : .sent)
                }))
                let window = try host(page(model, picture: creature), style: style)
                defer { window.isHidden = true; window.rootViewController = nil }
                try await Task.sleep(for: .milliseconds(300))
                _ = try snapshot(window, name: "success-\(name)-\(appearance)")
            }
            let (model, root) = try model(count: 3)
            defer { try? FileManager.default.removeItem(at: root) }
            let shares = model.plannedShares()
            model.finish(shares, results: Dictionary(uniqueKeysWithValues: shares.map { ($0.item.id, ShareSendResult.sent) }))
            let window = try host(page(model, picture: creature, reduceMotion: true), style: style)
            defer { window.isHidden = true; window.rootViewController = nil }
            _ = try snapshot(window, name: "success-reduce-motion-\(appearance)")
        }
    }

    @Test func sendAndDoneHaveEqualFrameWidthsEvenWhileDisabled() {
        for size in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
            let widths = [(false, true, false), (false, false, false), (true, false, false), (false, false, true)]
                .map { finished, canSend, sending in
                let control = ShareSendControl()
                control.apply(finished: finished, sending: sending, canSend: canSend, category: size)
                return control.intrinsicContentSize.width
            }
            #expect(widths[0] > 0)
            #expect(abs(widths[0] - widths[1]) < 0.5)
            #expect(abs(widths[0] - widths[2]) < 0.5)
            #expect(abs(widths[0] - widths[3]) < 0.5)
        }
    }

    @Test func sendResignsBothNoteAndSearchKeyboards() async throws {
        let creature = try await Self.creatureLookup()
        for search in [false, true] {
            let (model, root) = try model(count: 1)
            defer { try? FileManager.default.removeItem(at: root) }
            var didSend = false
            let window = try host(page(model, picture: creature, onSend: { didSend = true }), style: .light)
            defer { window.isHidden = true; window.rootViewController = nil }
            try await Task.sleep(for: .milliseconds(150))
            let inputs = descendants(window).filter { $0 is UITextField || $0 is UITextView }
            let field = try #require(inputs.first { input in
                input.accessibilityIdentifier == (search ? "share-search" : "share-note")
            })
            #expect(field.becomeFirstResponder())
            try await Task.sleep(for: .milliseconds(100))
            #expect(field.isFirstResponder)
            let send = try #require(descendants(window).compactMap { $0 as? ShareSendControl }.first)
            let point = send.convert(CGPoint(x: send.bounds.midX, y: send.bounds.midY), to: window)
            let hit = try #require(window.hitTest(point, with: nil))
            #expect(hit === send || hit.isDescendant(of: send))
            send.sendActions(for: .touchUpInside)
            try await Task.sleep(for: .milliseconds(150))
            #expect(didSend)
            #expect(!field.isFirstResponder, "Send must release focus before showing results")
        }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }
}

extension ShareSheetRenderTests {
    private static let referenceRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
    private static let references = referenceRoot.appendingPathComponent("AlfonsoTests/Fixtures/uikit-port/share")
    private static let reviewRoot = referenceRoot.appendingPathComponent(".cortexkit/internal-docs/uikit-port/share")

    private enum ReferenceState: String, CaseIterable {
        case unlisted, empty, blank, picked, link, untitledLink, longText, noMatches, sending
        case fullList, bottom, limit, photo, photos, file, mixedAttachments, refusedAttachment
        case uncertain, refusedDraft, sent, handedOver, mixedSuccess, overflow, reduceMotion

        var includesAccessibilitySize: Bool {
            [.picked, .longText, .sending, .refusedDraft, .file, .handedOver, .overflow].contains(self)
        }
    }

    @Test func shareReferenceMatrix() async throws {
        let states = ProcessInfo.processInfo.environment["ALFONSO_SHARE_REFERENCE_STATES"]?.split(separator: ",")
        let selected = ReferenceState.allCases.filter { state in states?.contains(Substring(state.rawValue)) ?? true }
        try #require(!selected.isEmpty)
        let reviewing = ProcessInfo.processInfo.environment["ALFONSO_REVIEW_SHARE_REFERENCES"] == "1"
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = try #require(scene.keyWindow)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        try #require([CGSize(width: 402, height: 874), CGSize(width: 820, height: 1180),
                      CGSize(width: 1180, height: 820)].contains(size), "Unsupported reference size: \(size)")
        let picture = try await Self.creatureLookup()
        let review = UIKitComparison.ReviewArtifacts(folder: Self.reviewRoot.appendingPathComponent("diff"),
            referencePNGFolder: reviewing ? Self.reviewRoot.appendingPathComponent("before") : nil)
        for state in selected {
            for style in [UIUserInterfaceStyle.light, .dark] {
                for category in state.includesAccessibilitySize ? [UIContentSizeCategory.large, .accessibilityExtraLarge] : [.large] {
                    let name = "\(state.rawValue)-\(Int(size.width))x\(Int(size.height))-\(style == .light ? "light" : "dark")"
                        + (category == .large ? "" : "-axxl")
                    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: root) }
                    let model = try referenceModel(state, root: root)
                    let window = UIWindow(windowScene: scene)
                    window.frame = CGRect(origin: .zero, size: size)
                    window.overrideUserInterfaceStyle = style
                    window.traitOverrides.preferredContentSizeCategory = category
                    window.rootViewController = page(model, picture: picture, reduceMotion: state == .reduceMotion)
                    window.makeKeyAndVisible()
                    defer { window.isHidden = true; window.rootViewController = nil; previous.makeKey() }
                    try await Task.sleep(for: .milliseconds(state == .bottom ? 150 : 260))
                    window.layoutIfNeeded()
                    if state == .bottom {
                        let scroll = try #require(descendants(window).compactMap { $0 as? UIScrollView }
                            .first { $0.contentSize.height > $0.bounds.height })
                        scroll.contentOffset.y = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                        try await Task.sleep(for: .milliseconds(150))
                    }
                    let capture = try reviewing ? UIKitComparison.capture(window) : nil
                    if let capture {
                        let directory = Self.reviewRoot.appendingPathComponent("after")
                        try capture.writeAccessibility(to: directory, named: name)
                        try UIKitComparison.ReviewArtifacts(folder: directory).writeReferencePNG(capture.png, named: name)
                    }
                    let originalTruncation: Set<String> = switch state {
                    case .longText: [model.content.text ?? ""]
                    case .untitledLink where size.width == 402: [model.content.link?.absoluteString ?? ""]
                    default: []
                    }
                    let differences = try UIKitComparison.compare(window, referenceIn: Self.references, named: name,
                        review: review, capture: capture, allowTruncationOf: originalTruncation)
                    #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; ").prefix(1_200))")
                }
            }
        }
    }

    private func referenceModel(_ state: ReferenceState, root: URL) throws -> ShareSheetModel {
        let names = ["CKIOS", "Alfonso", "Clover", "Fern"]
        let many = [.fullList, .bottom, .limit].contains(state)
        let count = state == .empty ? 0 : (many ? 12 : names.count)
        let agents: [ShareTargets.Agent] = (0..<count).map { index in
            .init(agentId: "a\(index + 1)", name: index < names.count ? names[index] : "Agent \(index + 1)",
                  computer: "c", computerName: "Studio", session: "s\(index + 1)", harness: nil)
        }
        let roomCount = state == .empty ? 0 : (many ? 8 : 1)
        let rooms: [ShareTargets.Room] = (0..<roomCount).map {
            .init(roomId: "r\($0 + 1)", title: $0 == 0 ? "Notes" : "Room \($0 + 1)", computer: "c", computerName: "Studio")
        }
        if state != .unlisted {
            try ShareTargets(agents: agents, rooms: rooms, namesComputers: many || state == .picked).save(to: root)
        }
        let photo = SharePhoto(file: "draft.jpg")
        let url = URL(string: "https://example.com/a-chapter-with-a-long-address")!
        let content: SharedContent = switch state {
        case .blank: SharedContent()
        case .link: SharedContent(link: url, title: "A chapter in the making")
        case .untitledLink: SharedContent(link: url)
        case .longText: SharedContent(text: String(repeating: "A long passage to share. ", count: 1_500))
        case .photo: SharedContent(photos: [photo])
        case .photos: SharedContent(photos: [photo, .init(file: "second.jpg")])
        case .file: SharedContent(files: [try renderFile("Delivery notes and appendices.pdf", bytes: 8_192, root: root)])
        case .mixedAttachments: SharedContent(photos: [photo], files: [try renderFile("connection-log.txt", bytes: 8_192, root: root)])
        case .refusedAttachment: SharedContent(files: [.init(name: "Studio archive.zip", byteCount: ChatAttachmentFile.maximumBytes + 1, source: nil)])
        default: SharedContent(text: "A little inspiration for the next chapter.")
        }
        let model = ShareSheetModel(content: content, root: root)
        switch state {
        case .picked, .sending, .uncertain, .mixedSuccess, .reduceMotion:
            model.toggle("a1")
            if let room = rooms.first { model.toggle(room.id) }
            model.note = "For the next update."
        case .sent, .handedOver, .refusedDraft, .photo, .photos, .file, .mixedAttachments, .refusedAttachment:
            model.toggle("a1")
        case .overflow, .limit:
            for index in 1...(state == .overflow ? 4 : 8) { model.toggle("a\(index)") }
        case .noMatches: model.query = "unknown"
        default: break
        }
        switch state {
        case .sending: model.sendingStarted()
        case .sent, .handedOver, .mixedSuccess, .overflow, .reduceMotion, .uncertain, .refusedDraft:
            let shares = model.plannedShares()
            model.sendingStarted()
            model.finish(shares, results: Dictionary(uniqueKeysWithValues: shares.enumerated().map { index, share in
                let result: ShareSendResult = switch state {
                case .handedOver: .willSend
                case .mixedSuccess where index > 0: .willSend
                case .uncertain where index > 0: .mayHaveArrived
                case .refusedDraft: .moduleRefused(code: "not_found")
                default: .sent
                }
                return (share.item.id, result)
            }))
        default: break
        }
        return model
    }

    @Test func exportsFilePreviewsAndTheSizeRefusal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try ShareTargets(agents: [.init(agentId: "a1", name: "Alfonso", computer: "c", computerName: "Studio",
                                       session: "s", harness: nil)],
                         rooms: [.init(roomId: "r", title: "Notes", computer: "c", computerName: "Studio")],
                         namesComputers: false).save(to: root)
        let log = try renderFile("connection-log.txt", bytes: 8_192, root: root)
        let report = try renderFile("Delivery notes and appendices.pdf", bytes: 274_000, root: root)
        let oversized = SharedContent.File(name: "Studio archive.zip", byteCount: ChatAttachmentFile.maximumBytes + 1, source: nil)
        let cases: [(String, SharedContent)] = [
            ("one-file", SharedContent(files: [log])),
            ("two-files", SharedContent(files: [log, report])),
            ("photo-and-file", SharedContent(photos: [SharePhoto(file: "draft.jpg")], files: [log])),
            ("oversized-file", SharedContent(files: [oversized])),
        ]
        let picture = try await Self.creatureLookup()
        for (kind, content) in cases {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let appearance = style == .light ? "light" : "dark"
                for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                    let sizeName = size == .large ? "large" : "accessibility5"
                    // Without file support the page received only the photo, if any.
                    let baseline = SharedContent(photos: content.photos)
                    for (folder, input) in [("before", baseline), ("after", content)] {
                        let model = ShareSheetModel(content: input, root: root)
                        model.note = "Log"
                        model.toggle("a1")
                        let window = try host(page(model, picture: picture), style: style, category: size)
                        defer { window.isHidden = true; window.rootViewController = nil }
                        try await Task.sleep(for: .milliseconds(150))
                        _ = try snapshot(window, name: "send-to-\(kind)-402x874-\(appearance)-\(sizeName)", folder: folder)
                    }
                }
            }
        }
    }

    private func renderFile(_ name: String, bytes: Int, root: URL) throws -> SharedContent.File {
        let url = root.appendingPathComponent(name)
        try Data(repeating: 0x31, count: bytes).write(to: url)
        let source = try ShareFile.stage(from: url, name: name, mime: "application/octet-stream", in: root)
        return .init(name: name, byteCount: bytes, source: source)
    }
}
