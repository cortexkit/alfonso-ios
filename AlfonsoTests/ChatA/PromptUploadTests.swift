import Foundation
import ImageIO
import SubcFed
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Alfonso
@testable import AlfonsoTestSupport

private enum PromptSamples {
    static let root = TestFolders.fixtures.appendingPathComponent("phone-uploads-prompt-v1")
    static func data(_ name: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(name + ".json")) }
    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
    }
    static func params(_ name: String) throws -> [String: Any] { try #require(object(name + ".request")["params"] as? [String: Any]) }
    static func sendable(_ value: Any) throws -> any Sendable {
        if let fields = value as? [String: Any] { return try fields.mapValues(sendable) }
        if let values = value as? [Any] { return try values.map(sendable) }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number }
        throw CocoaError(.coderInvalidValue)
    }
    static func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    static func assertWire(_ data: Data, sample: String, id: String? = nil, text: String? = nil) throws {
        var expected = try params(sample)
        // Upload and enqueue samples omit the target harness. The phone must
        // address that harness, never substitute its ambient ck-app identity.
        if ["upload.begin", "session.enqueue_user_message"].contains(try object(sample + ".request")["method"] as? String ?? "") {
            expected["harness"] = "broca"
        }
        if try object(sample + ".request")["method"] as? String == "session.enqueue_user_message" {
            // The upload recordings predate the phone's explicit steer mode.
            expected["mode"] = "steer"
            expected["sessionId"] = "ambient"
            expected["callerDirectory"] = "/ambient"
        }
        if let id { expected["clientMessageId"] = id }
        if let text { expected["text"] = text }
        let actual = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(NSDictionary(dictionary: actual) == NSDictionary(dictionary: expected))
    }
}

@Suite struct PromptUploadTests {
    @Test func promptImageEncoderReusesOnlyFittingUprightLocationFreeJPEGsAndPNGs() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 160, height: 80)
        let raster = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(origin: .zero, size: size))
            UIColor.systemOrange.setFill(); context.fill(CGRect(x: 13, y: 7, width: 91, height: 41))
        }
        let image = try #require(raster.cgImage)

        func imageData(_ type: UTType, properties: [CFString: Any] = [:]) throws -> Data {
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            try #require(CGImageDestinationFinalize(destination))
            return data as Data
        }

        func properties(of bytes: Data, type: UTType) throws -> [CFString: Any] {
            let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
            #expect(CGImageSourceGetType(source) as String? == type.identifier)
            return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        }

        func expectReencoded(_ input: Data, maxBytes: Int = 1_000_000, maxDimension: Int = 160,
                             dimensions: CGSize? = nil) throws {
            let output = try PromptImageEncoder.encode(input, maxBytes: maxBytes, maxDimension: maxDimension)
            #expect(output != input)
            #expect(output.count <= maxBytes)
            let info = try properties(of: output, type: .jpeg)
            let width = try #require(info[kCGImagePropertyPixelWidth] as? Int)
            let height = try #require(info[kCGImagePropertyPixelHeight] as? Int)
            #expect(max(width, height) <= maxDimension)
            #expect(info[kCGImagePropertyOrientation] == nil || info[kCGImagePropertyOrientation] as? Int == 1)
            #expect(info[kCGImagePropertyGPSDictionary] == nil)
            if let dimensions { #expect(CGSize(width: width, height: height) == dimensions) }
        }

        let jpeg = try imageData(.jpeg, properties: [kCGImagePropertyOrientation: 1, kCGImageDestinationLossyCompressionQuality: 0.4])
        let png = try imageData(.png)
        for input in [jpeg, png] {
            #expect(try PromptImageEncoder.encode(input, maxBytes: input.count, maxDimension: 160) == input)
        }

        try expectReencoded(jpeg, maxDimension: 80, dimensions: CGSize(width: 80, height: 40))
        try expectReencoded(jpeg, maxBytes: jpeg.count - 1)

        let rotated = try imageData(.jpeg, properties: [kCGImagePropertyOrientation: 6])
        #expect(try properties(of: rotated, type: .jpeg)[kCGImagePropertyOrientation] as? Int == 6)
        try expectReencoded(rotated, dimensions: CGSize(width: 80, height: 160))

        let gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 34.5, kCGImagePropertyGPSLongitudeRef: "E",
        ]
        let located = try imageData(.jpeg, properties: [kCGImagePropertyGPSDictionary: gps])
        #expect(try properties(of: located, type: .jpeg)[kCGImagePropertyGPSDictionary] != nil)
        try expectReencoded(located)

        let heic = try imageData(.heic)
        _ = try properties(of: heic, type: .heic)
        try expectReencoded(heic)
    }

    @Test func promptPhotosRespectDefaultAndNegotiatedLimitsWithoutChangingFolderBytes() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2800, height: 2400)).image { context in
            UIColor.systemOrange.setFill(); context.fill(CGRect(x: 0, y: 0, width: 2800, height: 2400))
        }
        let attachment = MessageAttachment(mime: "image/png", filename: "large.png", data: try #require(image.pngData()))
        for (bytes, edge) in [(3_750_000, 2048), (24_000, 320)] {
            let encoded = try PromptImageEncoder.encode(attachment.data, maxBytes: bytes, maxDimension: edge)
            #expect(encoded.starts(with: [0xFF, 0xD8]))
            #expect(encoded.count < bytes)
            let decoded = try #require(UIImage(data: encoded)?.cgImage)
            #expect(max(decoded.width, decoded.height) <= edge)
        }
    }
}
