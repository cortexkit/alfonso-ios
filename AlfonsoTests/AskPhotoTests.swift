import Foundation
import SwiftUI
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

private enum PhotoSamples {
    static func object(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ask-attachments-v1/\(name).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    static func result(_ name: String) throws -> Data {
        let reply = try #require(object(name)["reply"] as? [String: Any])
        return try JSONSerialization.data(withJSONObject: #require(reply["result"]))
    }

    static func pending(review: String? = nil, answerPhotos: Bool? = true) throws -> AskRequest {
        var fields: [String: Any] = ["requestID": "<ask>", "question": "Which part needs changing?", "askedAt": 1000]
        if let review { fields["review"] = review }
        if let answerPhotos { fields["answerPhotos"] = answerPhotos }
        return try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: fields))
    }
}

@MainActor
struct AskPhotoTests {
    private func photo(_ filename: String = "first.png", mime: String = "image/png") -> MessageAttachment {
        MessageAttachment(mime: mime, filename: filename, data: Data([1, 2, 3, 4]))
    }

    @Test func answerRequestMatchesTaggedSampleInPickedOrder() async throws {
        let client = try AskPhotoClient()
        _ = try await client.persistAnswer(
            requestID: "<ask>", expectedRevision: 1, answer: "Here are the photos.",
            photos: [photo(), photo("second.jpg", mime: "image/jpeg")], answeredAt: 2000)
        let request = try #require(await client.requests().first)
        let normalized = request.replacingOccurrences(of: "upload-1", with: "<photo-1>")
            .replacingOccurrences(of: "upload-2", with: "<photo-2>")
        var sample = try #require(PhotoSamples.object("answer-two-photos")["request"] as? [String: Any])
        var params = try #require(sample["params"] as? [String: Any])
        #expect(params["expectedRevision"] == nil)
        params["expectedRevision"] = 1
        sample["params"] = params
        let expected = try JSONSerialization.data(withJSONObject: sample, options: .sortedKeys)
        #expect(normalized == String(decoding: expected, as: UTF8.self))
        #expect(await client.commitsBeforeMutation() == 2)
    }

    /// The same answer with an explicit `expectedRevision: 1`, recorded beside
    /// the checked dismissal samples (`Fixtures/ask-dismiss-checked-v1`).
    @Test func answerRequestMatchesTheExplicitRevisionSample() async throws {
        let client = try AskPhotoClient()
        _ = try await client.persistAnswer(
            requestID: "ask-photos", expectedRevision: 1, answer: "Here are the photos.",
            photos: [photo(), photo("second.jpg", mime: "image/jpeg")], answeredAt: 2000)
        let request = try #require(await client.requests().first)
        let normalized = request.replacingOccurrences(of: "upload-1", with: "<photo-1>")
            .replacingOccurrences(of: "upload-2", with: "<photo-2>")
        let sample = try #require(DismissCheckedSamples.object("answer-two-photos-expected-revision")["request"])
        let expected = try JSONSerialization.data(withJSONObject: sample, options: .sortedKeys)
        #expect(normalized == String(decoding: expected, as: UTF8.self))
    }

    @Test func clarificationRequestMatchesTaggedSample() async throws {
        let client = try AskPhotoClient(clarification: true)
        _ = try await client.requestAskClarification(
            requestID: "<ask>", requestText: "Which part of this photo?", atMs: 1500,
            photos: [photo("detail.png", mime: "image/png")])
        let request = try #require(await client.requests().first)
        let normalized = request.replacingOccurrences(of: "upload-1", with: "<clarification-photo>")
        let expected = try JSONSerialization.data(withJSONObject: #require(PhotoSamples.object("clarification-one-photo")["request"]), options: .sortedKeys)
        #expect(normalized == String(decoding: expected, as: UTF8.self))
        #expect(await client.commitsBeforeMutation() == 1)
    }

    @Test func formKeepsRevisionAndAnswersAlongsideOrderedPhotos() async throws {
        let client = try AskPhotoClient()
        _ = try await client.persistFormAnswers(
            requestID: "<ask>", expectedRevision: 7, answers: ["colour": .own("Blue")],
            photos: [photo(), photo("second.jpg", mime: "image/jpeg")])
        let request = try #require(await client.requests().first)
        let raw = try #require(JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any])
        let params = try #require(raw["params"] as? [String: Any])
        #expect(params["expectedRevision"] as? Int == 7)
        #expect(params["answer"] == nil)
        let answers = try #require(params["answers"] as? [String: [String: String]])
        #expect(answers["colour"] == ["own": "Blue"])
        let refs = try #require(params["attachments"] as? [[String: String]])
        #expect(refs.map { $0["attachment_id"] } == ["upload-1", "upload-2"])
    }

    @Test func everyRefusalUsesItsCodeAndKeepsThePhotos() async throws {
        let cases = [
            ("refused-unknown", "The photos didn't finish sending. Nothing was answered. Try again."),
            ("refused-incomplete", "The photos didn't finish sending. Nothing was answered. Try again."),
            ("refused-expired", "The photos didn't finish sending. Nothing was answered. Try again."),
            ("refused-too-many", "Couldn't send the photos with this answer."),
            ("refused-pdf", "Only photos can go with an answer."),
            ("refused-other-mime", "Only photos can go with an answer."),
            ("refused-policy", "Photos can't go with this kind of answer."),
        ]
        for (name, sentence) in cases {
            let reply = try #require(PhotoSamples.object(name)["reply"] as? [String: Any])
            let code = try #require(reply["code"] as? String)
            let client = try AskPhotoClient(refusal: code)
            let model = AskListViewModel(client: client)
            let photos = [photo()]
            model.setPhotos(photos, requestID: "<ask>")
            model.armAnswer("Keep this draft", requestID: "<ask>", expectedRevision: 1)
            #expect(await model.submitAnswer("Keep this draft", requestID: "<ask>", expectedRevision: 1) == nil)
            #expect(model.status == .failed(sentence), "\(name)")
            #expect(model.answerPhotos["<ask>"] == photos)
            #expect(model.photoPreviews.isEmpty) // The synthetic bytes are not an image.
        }
        #expect(AskPhotos.failureText(code: "future_refusal") == "Couldn't send the photos with this answer.")
    }

    @Test func uploadFailureSendsNoAnswerAndRetryStartsFresh() async throws {
        let client = try AskPhotoClient(failUploadOnce: true)
        let model = AskListViewModel(client: client)
        let photos = [photo()]
        model.setPhotos(photos, requestID: "<ask>")
        model.armAnswer("Keep this draft", requestID: "<ask>", expectedRevision: 1)
        _ = await model.submitAnswer("Keep this draft", requestID: "<ask>", expectedRevision: 1)
        #expect(model.status.message == "The photos didn't finish sending. Nothing was answered. Try again.")
        #expect(model.answerPhotos["<ask>"] == photos)
        #expect(await client.requests().isEmpty)
        model.armAnswer("Keep this draft", requestID: "<ask>", expectedRevision: 1)
        _ = await model.submitAnswer("Keep this draft", requestID: "<ask>", expectedRevision: 1)
        #expect(await client.uploadCount() == 2)
        #expect(await client.requests().count == 1)
        #expect(try #require(await client.requests().first).contains("upload-2"))
    }

    @Test func refusedRetryReuploadsAndGetsANewTrackedRequest() async throws {
        let client = try AskPhotoClient(refusal: "attachment_expired")
        let model = AskListViewModel(client: client)
        let photos = [photo()]
        model.setPhotos(photos, requestID: "<ask>")
        for _ in 0..<2 {
            model.armAnswer("Keep this draft", requestID: "<ask>", expectedRevision: 1)
            _ = await model.submitAnswer("Keep this draft", requestID: "<ask>", expectedRevision: 1)
            #expect(model.answerPhotos["<ask>"] == photos)
        }
        let requests = await client.requests()
        #expect(requests.count == 2)
        #expect(requests[0].contains("upload-1"))
        #expect(requests[1].contains("upload-2"))
        let ids = await client.effects()
        #expect(ids.count == 2 && ids[0] != ids[1])
    }

    @Test func lostAnswerReplyIsReadBackWithoutAnotherUploadOrAnswer() async throws {
        let client = try AskPhotoClient(loseReply: true)
        let model = AskListViewModel(client: client)
        model.setPhotos([photo()], requestID: "<ask>")
        model.armAnswer("Here are the photos.", requestID: "<ask>", expectedRevision: 1)
        _ = await model.submitAnswer("Here are the photos.", requestID: "<ask>", expectedRevision: 1)
        #expect(model.isAwaitingOutcome("<ask>"))
        _ = await model.submitAnswer("Here are the photos.", requestID: "<ask>", expectedRevision: 1)
        #expect(await client.requests().count == 1)
        _ = await model.resolveAwaitedOutcome(requestID: "<ask>")
        #expect(!model.isAwaitingOutcome("<ask>"))
        #expect(await client.uploadCount() == 1)
        #expect(await client.requests().count == 1)
        #expect(await client.lookups().count == 2)
        #expect(model.answerPhotos["<ask>"] == nil)
    }

    @Test func lostClarificationReplyIsReadBackWithoutResending() async throws {
        let client = try AskPhotoClient(clarification: true, loseReply: true)
        let model = AskListViewModel(client: client)
        await model.refreshClarificationAvailability(requestID: "<ask>")
        model.setPhotos([photo()], requestID: "<ask>", clarification: true)
        _ = await model.requestClarification(requestID: "<ask>", requestText: "Which part of this photo?", atMs: 1500)
        #expect(model.isAwaitingOutcome("<ask>"))
        #expect(model.status == .clarificationUnsettled)
        #expect(model.status.message == "This clarification request is still settling. The connection ended before the computer confirmed it, so it may already be recorded — reconnecting resolves it.")
        #expect(!model.status.isFailure)
        #expect(model.clarificationPhotos["<ask>"]?.count == 1)
        _ = await model.requestClarification(requestID: "<ask>", requestText: "Which part of this photo?", atMs: 1500)
        _ = await model.resolveAwaitedOutcome(requestID: "<ask>")
        #expect(!model.isAwaitingOutcome("<ask>"))
        #expect(model.sentClarificationThreads["<ask>"]?.last?.text == "Which part of this photo?")
        #expect(model.clarificationPhotos["<ask>"] == nil)
        #expect(await client.uploadCount() == 1)
        #expect(await client.requests().count == 1)
        #expect(await client.lookups().count == 2)
    }

    @Test func clarificationFailureKeepsPhotosAndUsesQuestionWording() async throws {
        let client = try AskPhotoClient(clarification: true, refusal: "attachment_unknown")
        let model = AskListViewModel(client: client)
        await model.refreshClarificationAvailability(requestID: "<ask>")
        let photos = [photo()]
        model.setPhotos(photos, requestID: "<ask>", clarification: true)
        #expect(await model.requestClarification(requestID: "<ask>", requestText: "Keep this question") == nil)
        #expect(model.status.message == "The photos didn't finish sending. Nothing was asked. Try again.")
        #expect(model.clarificationPhotos["<ask>"] == photos)
    }

    @Test func fifthPhotoIsRefusedAndChangingPhotosDisarmsTheAnswer() throws {
        let model = AskListViewModel(client: try AskPhotoClient())
        let four = (0..<4).map { photo("\($0).jpg") }
        model.setPhotos(four, requestID: "<ask>")
        model.armAnswer("Yes", requestID: "<ask>", expectedRevision: 1)
        model.setPhotos(four + [photo()], requestID: "<ask>")
        #expect(model.answerPhotos["<ask>"] == four)
        #expect(model.status.message == "Only four photos can go with one answer.")
        model.setPhotos(Array(four.dropLast()), requestID: "<ask>")
        #expect(!model.isArmed("Yes", requestID: "<ask>", expectedRevision: 1))
        #expect(AskPhotos.remainingCapacity(for: 0) == 4)
        #expect(AskPhotos.remainingCapacity(for: 3) == 1)
        #expect(AskPhotos.remainingCapacity(for: 4) == 0)
        #expect(AskPhotos.remainingCapacity(for: 5) == 0)
        var grid = PhotoGridSelection(capacity: AskPhotos.remainingCapacity(for: 0))
        for n in 0..<4 { _ = grid.toggle("photo-\(n)") }
        #expect(grid.toggle("fifth") == .refused)
    }

    @Test func onlyAnExplicitAnswerPhotoCapabilityOffersAnswerPicking() throws {
        let allowed = try PhotoSamples.pending()
        let review = try PhotoSamples.pending(review: "review-1", answerPhotos: false)
        let refused = try PhotoSamples.pending(answerPhotos: false)
        let unknown = try PhotoSamples.pending(answerPhotos: nil)
        #expect(AskPhotos.permitsPicking(allowed))
        #expect(!AskPhotos.permitsPicking(review))
        #expect(!AskPhotos.permitsPicking(refused))
        #expect(!AskPhotos.permitsPicking(unknown))
        #expect(AskPhotos.permitsPicking(try PhotoSamples.pending(review: "review-1")))
        for ask in [allowed, review, refused, unknown] {
            #expect(AskPhotos.permitsPicking(ask, clarification: true))
        }
    }

    @Test func pickedPhotosUseChatJPEGLimitsAndSmallThumbnails() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4200, height: 100), format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4200, height: 100))
        }
        let prepared = try #require(AttachmentPreparer.prepare(
            image, filename: "screenshot.heic",
            capability: AttachmentCapability(acceptsAttachments: true, acceptedMimeTypes: ["image/jpeg"])))
        #expect(prepared.mime == "image/jpeg")
        #expect(prepared.filename == "screenshot.jpg")
        #expect(prepared.data.prefix(2) == Data([0xff, 0xd8]))
        #expect(prepared.data.count <= AttachmentPolicy.maximumBytes)
        let decoded = try #require(UIImage(data: prepared.data)?.cgImage)
        #expect(decoded.width == 4096)
        let thumbnail = try #require(AttachmentPreparer.thumbnail(for: prepared.data, mime: prepared.mime))
        let small = try #require(UIImage(data: thumbnail)?.cgImage)
        #expect(max(small.width, small.height) <= 480)
    }
}

private actor AskPhotoClient: ManagementClient {
    private let mutationReply: Data
    private let pending: Data
    private let answered: Data
    private let clarification: Bool
    private let refusal: String?
    private let loseReply: Bool
    private var failUploadOnce: Bool
    private var recorded = false
    private var begins = 0
    private var offsets: [String: Set<Int>] = [:]
    private var committed = Set<String>()
    private var capturedRequests: [String] = []
    private var trackedEffects: [String] = []
    private var settledEffects: [String] = []
    private var committedAtSend = 0

    init(clarification: Bool = false, refusal: String? = nil, loseReply: Bool = false, failUploadOnce: Bool = false) throws {
        self.clarification = clarification
        self.refusal = refusal
        self.loseReply = loseReply
        self.failUploadOnce = failUploadOnce
        mutationReply = try PhotoSamples.result(clarification ? "clarification-one-photo" : "answer-two-photos")
        pending = try JSONEncoder().encode(PhotoSamples.pending())
        answered = try PhotoSamples.result("ask-read-both")
    }

    func requests() -> [String] { capturedRequests }
    func effects() -> [String] { trackedEffects }
    func lookups() -> [String] { settledEffects }
    func commitsBeforeMutation() -> Int { committedAtSend }
    func uploadCount() -> Int { begins }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.attachmentBegin.rawValue:
            begins += 1
            let id = "upload-\(begins)"
            offsets[id] = []
            return try json(["attachmentId": id, "chunkBytes": 1024, "maxBytes": 1_000_000, "expiresAt": 4_000_000_000_000])
        case FedOperation.attachmentAppend.rawValue:
            if failUploadOnce {
                failUploadOnce = false
                throw ManagementCallError(message: "synthetic append failure")
            }
            let id = try #require(params["attachment_id"] as? String)
            let offset = try #require(params["offset"] as? Int)
            offsets[id, default: []].insert(offset)
            return try json(["landedOffset": offset])
        case FedOperation.attachmentStatus.rawValue:
            let id = try #require(params["attachment_id"] as? String)
            return try json(["landedOffsets": Array(offsets[id] ?? []).sorted()])
        case FedOperation.attachmentCommit.rawValue:
            committed.insert(try #require(params["attachment_id"] as? String))
            return try json(["committed": true])
        case FedOperation.askGet.rawValue:
            return recorded ? answered : pending
        case FedOperation.askListPendingForUser.rawValue:
            let ask = try JSONSerialization.jsonObject(with: pending)
            return try json(["asks": recorded ? [] : [ask]])
        default:
            throw ManagementCallError(message: "Unexpected operation in photo test")
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        let expected = clarification ? FedOperation.askRequestClarification : .askPersistAnswer
        #expect(method == expected.rawValue)
        let references = try #require(params["attachments"] as? [[String: String]])
        #expect(references.allSatisfy { committed.contains($0["attachment_id"] ?? "") })
        committedAtSend = committed.count
        let request = try JSONSerialization.data(withJSONObject: ["method": method, "params": params], options: .sortedKeys)
        capturedRequests.append(String(decoding: request, as: UTF8.self))
        let effect = UUID().uuidString
        trackedEffects.append(effect)
        if let refusal {
            throw ManagementTrackedCallError(
                effect: effect, underlying: ManagementCallError(message: "Intentionally unrelated wording", code: refusal))
        }
        if loseReply {
            throw ManagementTrackedCallError(effect: effect, underlying: URLError(.networkConnectionLost))
        }
        recorded = !clarification
        return ManagementTrackedReply(body: mutationReply, effect: effect)
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        #expect(trackedEffects.contains(effect))
        settledEffects.append(effect)
        if settledEffects.count == 1 { throw URLError(.timedOut) }
        recorded = !clarification
        return mutationReply
    }

    private func json(_ raw: Any) throws -> Data { try JSONSerialization.data(withJSONObject: raw) }
}

@MainActor @Suite(.serialized)
struct AskPhotoRenderTests {
    private func picture(_ title: String, colour: UIColor) throws -> MessageAttachment {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 360, height: 640))
        let image = renderer.image { context in
            colour.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 360, height: 640))
            let paper = CGRect(x: 24, y: 80, width: 312, height: 460)
            UIColor.white.setFill()
            UIBezierPath(roundedRect: paper, cornerRadius: 18).fill()
            (title as NSString).draw(at: CGPoint(x: 44, y: 110), withAttributes: [
                .font: UIFont.systemFont(ofSize: 24, weight: .semibold), .foregroundColor: UIColor.black,
            ])
            for n in 0..<6 {
                UIColor.systemGray4.setFill()
                context.fill(CGRect(x: 44, y: 170 + n * 44, width: n == 4 ? 160 : 260, height: 12))
            }
            UIColor.systemOrange.setFill()
            UIBezierPath(roundedRect: CGRect(x: 44, y: 452, width: 260, height: 48), cornerRadius: 12).fill()
        }
        return try #require(AttachmentPreparer.prepare(
            image, filename: "\(title).jpg",
            capability: AttachmentCapability(acceptsAttachments: true, acceptedMimeTypes: ["image/jpeg"])))
    }

    /// How many pixels of a picture have the strong blue and green of the test's photo.
    private static func photoPixels(in image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        var pixels = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(
                data: bytes.baseAddress, width: cgImage.width, height: cgImage.height,
                bitsPerComponent: 8, bytesPerRow: cgImage.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            context?.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        }
        return stride(from: 0, to: pixels.count, by: 4).filter { offset in
            let red = Int(pixels[offset]), green = Int(pixels[offset + 1]), blue = Int(pixels[offset + 2])
            return red > 30 && red < 190 && green > 50 && blue > 120
                && max(red, green, blue) - min(red, green, blue) > 80
        }.count
    }

    private func export<V: View>(_ view: V, ask: AskRequest, name: String, scheme: ColorScheme) async throws {
        let tint = AskAsker.resolve(ask, in: .shared).tint
        let paper = AskPagePaper()
        paper.tint = tint
        let content = view
            .padding(18)
            .frame(width: 393)
            .background { AskSubviewFixture(paper) }
            .environment(\.colorScheme, scheme)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        let size = host.sizeThatFits(in: CGSize(width: 393, height: 1600))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: ceil(size.height))
        window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        func draw() -> UIImage {
            UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        }
        // The photo comes a moment after the page, on a busy computer much later.
        var image = draw(), photoPixels = 0
        _ = await WatchTestSupport.eventually {
            try? await Task.sleep(for: .milliseconds(200))
            image = draw()
            photoPixels = Self.photoPixels(in: image)
            return photoPixels > 5_000
        }
        #expect(image.size.width == 393)
        #expect(image.cgImage?.width == 1179)
        #expect(photoPixels > 5_000, "The render must contain the coloured photo, not just a picker button.")
        let data = try #require(image.pngData())
        let name = "\(name)-\(scheme == .dark ? "dark" : "light").png"
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("ask-photo-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        try data.write(to: sandbox.appendingPathComponent(name))
        print("ask photo render: \(sandbox.appendingPathComponent(name).path)")
        let destination = URL(fileURLWithPath: "/private/tmp/ask-photo-renders", isDirectory: true)
        if (try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)) != nil {
            try data.write(to: destination.appendingPathComponent(name))
            print("ask photo render: \(destination.appendingPathComponent(name).path)")
        }
    }

    @Test func exportAnswerClarificationAndRefusal() async throws {
        let ask = try PhotoSamples.pending()
        let photos = try [picture("Layout", colour: .systemTeal), picture("Details", colour: .systemIndigo)]
        let model = AskListViewModel(client: try AskPhotoClient(refusal: "attachment_expired"))
        model.setPhotos(photos, requestID: ask.requestID)
        model.setPhotos([photos[1]], requestID: ask.requestID, clarification: true)
        await model.refreshClarificationAvailability(requestID: ask.requestID)
        let page = AskDetailView(
            model: model, ask: ask, answerDraft: "The spacing looks wrong in these two screens.",
            clarificationDraft: "Do you mean the highlighted area?")
        for scheme in [ColorScheme.light, .dark] {
            try await export(AskSubviewFixture(page.freeTextSection(ask)), ask: ask, name: "answer-box", scheme: scheme)
            try await export(AskSubviewFixture(page.clarificationComposerSection(ask)), ask: ask, name: "clarification-box", scheme: scheme)
        }
        model.armAnswer("The spacing looks wrong in these two screens.", requestID: ask.requestID, expectedRevision: ask.revision ?? 1)
        _ = await model.submitAnswer("The spacing looks wrong in these two screens.", requestID: ask.requestID, expectedRevision: ask.revision ?? 1)
        for scheme in [ColorScheme.light, .dark] {
            try await export(VStack(alignment: .leading, spacing: 18) {
                AskSubviewFixture(AskPageUI.column(page.outcomeSections(ask)))
                AskSubviewFixture(page.freeTextSection(ask))
            }, ask: ask, name: "refusal", scheme: scheme)
        }
        #expect(model.answerPhotos[ask.requestID] == photos)
    }

    @Test func exportAnsweredPage() async throws {
        let photos = try [picture("Layout", colour: .systemTeal), picture("Details", colour: .systemIndigo)]
        let client = try AskPhotoReadClient(images: [
            "<artifact-1>": photos[1].data, "<artifact-2>": photos[0].data, "<artifact-3>": photos[1].data,
        ])
        var ask = try #require(await client.ask(requestID: "<ask>"))
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        ask.askedAt = now - 300_000
        ask.answeredAt = now - 60_000
        let model = AskListViewModel(client: client)
        for file in AskPhotos.readerFiles(in: ask) {
            await model.fetchAttachment(requestID: ask.requestID, ref: file.ref)
        }
        let page = AskDetailView(model: model, ask: ask)
        for scheme in [ColorScheme.light, .dark] {
            try await export(VStack(alignment: .leading, spacing: 22) {
                AskSubviewFixture(AskOpeningSections(ask: ask, model: model))
                AskSubviewFixture(page.clarificationThreadSection(ask), owner: page)
            }, ask: ask, name: "answered-page", scheme: scheme)
        }
        #expect(await client.artifacts().count == 3)
    }
}

@MainActor
struct AskPhotoReadTests {
    @Test func taggedOrdinaryReviewAndParkedPolicyRowsGateAnswerPicking() throws {
        for (name, permitsPicking) in [
            ("ask-read-both", true), ("read-review-ask", true), ("read-parked-policy-ask", false),
        ] {
            let sample = try PhotoSamples.object(name)
            let reply = try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
            let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.askGet.rawValue)
            let ask = try JSONDecoder().decode(AskRequest.self, from: body)
            #expect(ask.answerPhotos == permitsPicking, "\(name)")
            #expect(AskPhotos.permitsPicking(ask) == permitsPicking, "\(name)")
        }
    }

    @Test func taggedReadDecodesBothPhotoSetsAndFetchesTheirArtifacts() async throws {
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 90)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 90))
        }
        let client = try AskPhotoReadClient(images: ["<artifact-1>": bytes, "<artifact-2>": bytes, "<artifact-3>": bytes])
        let ask = try #require(await client.ask(requestID: "<ask>"))
        #expect(ask.answerArtifactIds == ["<artifact-2>", "<artifact-3>"])
        let answer = AskPhotos.imageFiles(in: ask.answerAttachments)
        #expect(answer.map(\.ref) == [.artifact("<artifact-2>"), .artifact("<artifact-3>")])
        #expect(answer.map(\.title) == ["first.png", "second.jpg"])
        #expect(ask.answerAttachments?.map(\.mime) == ["image/png", "image/jpeg"])
        #expect(ask.answerAttachments?.map(\.byteCount) == [130, 666])
        let thread = try #require(ask.thread?.first)
        #expect(thread.artifactIds == ["<artifact-1>"])
        let clarification = AskPhotos.imageFiles(in: thread.attachments)
        #expect(clarification.map(\.ref) == [.artifact("<artifact-1>")])
        #expect(clarification.map(\.title) == ["detail.png"])
        #expect(thread.attachments?.first?.mime == "image/png")
        #expect(thread.attachments?.first?.byteCount == 131)
        #expect(await client.artifacts().isEmpty)
        let model = AskListViewModel(client: client)
        for file in answer + clarification {
            await model.fetchAttachment(requestID: ask.requestID, ref: file.ref)
            guard case let .loaded(payload) = model.attachmentFetchState(requestID: ask.requestID, ref: file.ref) else {
                Issue.record("The production artifact path did not load a photo")
                continue
            }
            #expect(file.ref == .artifact(try #require(payload.artifactID)))
            #expect(payload.data == bytes)
            #expect(model.attachmentPhotoPreviews[ask.requestID]?[file.ref] != nil)
        }
        #expect(await client.artifacts() == ["<artifact-2>", "<artifact-3>", "<artifact-1>"])
        await model.fetchAttachment(requestID: ask.requestID, ref: answer[0].ref)
        #expect(await client.artifacts().count == 3)
        #expect(AskPhotos.readerFiles(in: ask).count == 3)
        var noTopLevelPointers = ask
        noTopLevelPointers.attachments = nil
        #expect(AskPhotos.readerFiles(in: noTopLevelPointers).map(\.ref) == (answer + clarification).map(\.ref))
    }

    @Test func olderReadsDoNotInventPhotoPointersOrAnswerCapability() throws {
        let ask = try PhotoSamples.pending(answerPhotos: nil)
        #expect(ask.answerArtifactIds == nil)
        #expect(ask.answerAttachments == nil)
        #expect(ask.answerPhotos == nil)
        #expect(AskPhotos.imageFiles(in: ask.answerAttachments).isEmpty)
        #expect(!AskPhotos.permitsPicking(ask))
        #expect(AskPhotos.permitsPicking(ask, clarification: true))
    }
}

private actor AskPhotoReadClient: ManagementClient {
    private let read: Data
    private let images: [String: Data]
    private var requested: [String] = []

    init(images: [String: Data]) throws {
        read = try PhotoSamples.result("ask-read-both")
        self.images = images
    }

    func artifacts() -> [String] { requested }
    func isOperationAvailable(_ method: String) async -> Bool { false }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.askGet.rawValue { return read }
        #expect(method == FedOperation.askAttachmentContent.rawValue)
        #expect(params["index"] == nil)
        let id = try #require(params["artifactID"] as? String)
        let bytes = try #require(images[id])
        requested.append(id)
        return try JSONSerialization.data(withJSONObject: [
            "requestID": "<ask>", "artifactId": id, "title": "Photo.jpg", "mime": "image/jpeg",
            "byteCount": bytes.count, "contentB64": bytes.base64EncodedString(),
        ])
    }
}
