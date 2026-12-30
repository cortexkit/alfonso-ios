import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct PromptUploadV3SampleTests {
    private static let root = TestFolders.fixtures.appendingPathComponent("phone-uploads-prompt-v4")

    @Test(arguments: ["01-begin-photo", "10-begin-photo-alone"])
    func taggedPromptBeginFieldsReachTheComputer(_ sample: String) async throws {
        let bytes = Data((sample == "01-begin-photo" ? "a screenshot, as a phone would send its bytes\n" : "a second photo\n").utf8)
        let request = Self.root.appendingPathComponent(sample + ".request.json")
        let wire = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: request)) as? [String: Any])
        var expected = try #require(wire["params"] as? [String: Any])
        let filename = try #require(expected["name"] as? String)
        let mime = try #require(expected["mime"] as? String)
        let files = await MessageAttachment.toStore([MessageAttachment(mime: mime, filename: filename, data: bytes)])
        let rig = SendingRig()
        let end = try FedManagementClient.decodeReply(body: Data(contentsOf: Self.root.appendingPathComponent(sample + ".json")), method: "upload.begin")
        rig.studio.answers("upload.begin", .held(then: String(decoding: end, as: UTF8.self)))
        rig.studio.comes(.init(serial: 1, pieceBytes: 1_048_576))
        let session = try #require(expected["session"] as? String)
        rig.fonsos["mila"] = .at(chat: .init(computer: "studio", harness: "broca", session: session))
        let letter = SendingRig.letter("Keep this photo in the message", files: files.map(\.rules))
        #expect(await rig.driver.send(letter, from: .init(files: files.map(\.new))) == .done(id: letter.id))
        try #require(await rig.eventually { rig.studio.asked("upload.begin").count == 1 })
        defer { rig.studio.letGo() }
        let requestSeen = try #require(rig.studio.asked("upload.begin").first)
        let fields = try #require(JSONSerialization.jsonObject(with: requestSeen.params) as? [String: Any])
        expected["harness"] = "broca"
        #expect(requestSeen.service == "occipital")
        #expect(fields as NSDictionary == expected as NSDictionary)
    }

    @Test func uploadedJpegRespectsTheReportedImageEdge() async throws {
        let rig = SendingRig()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 100), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }()).pngData { canvas in
            UIColor.systemBlue.setFill()
            canvas.fill(CGRect(x: 0, y: 0, width: 180, height: 100))
        }
        let files = await MessageAttachment.toStore([MessageAttachment(mime: "image/png", filename: "wide.png", data: image)])
        let begin = #"{"chunk_bytes":1048576,"destination":"prompt","expires_at":1900000000000,"max_image_bytes":5242880,"max_image_dimension":80,"media_only":true,"upload_id":"00000000000000000000000000000001"}"#
        rig.studio.answers("upload.begin", .body(begin))
        rig.studio.comes(.init(serial: 1, pieceBytes: 1_048_576))
        let letter = SendingRig.letter("A wide image", files: files.map(\.rules))
        #expect(await rig.driver.send(letter, from: .init(files: files.map(\.new))) == .done(id: letter.id))
        try #require(await rig.eventually { !rig.studio.asked("upload.chunk").isEmpty })
        let chunk = try #require(rig.studio.asked("upload.chunk").first?.piece)
        let resized = try #require(UIImage(data: chunk)?.cgImage)
        #expect(chunk.starts(with: [0xFF, 0xD8]))
        #expect(max(resized.width, resized.height) == 80)
        let last = try #require(rig.studio.asked("upload.begin").last)
        #expect(last["mime"] as? String == "image/jpeg")
        #expect(last["size"] as? Int == chunk.count)
    }
}
