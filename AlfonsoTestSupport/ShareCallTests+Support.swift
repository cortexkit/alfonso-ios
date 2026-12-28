import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Held share-v1 sample files for the exact bytes a share session carries.
enum ShareV1Vectors {
    typealias Row = [String: Any]

    static var directory: URL {
        TestFolders.fixtures
            .appendingPathComponent("fed-share-v1", isDirectory: true)
    }

    /// The SHA-256 of each file these tests read, as the release's own
    /// SHA256SUMS lists them, so a changed sample can't pass unnoticed.
    static let digests = [
        "frames.json": "91b614d6104dee01cb086f226684e3e950f29dd98c3d6485d7fbde73c1a9349e",
        "dispositions.json": "c277ea17757c1b7400616318deeb915f905c29511a38060f3529071fcb7dd9a5",
        "hellos.json": "ae65abaa152074f7fad17a6b81e423d49c0d13110279062a624c8962fa1ec7d1",
    ]

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func rows(_ name: String, _ key: String) throws -> [Row] {
        let object = try JSONSerialization.jsonObject(with: data(name)) as? Row
        return object?[key] as? [Row] ?? []
    }

    static func hex(_ value: Any?) -> Data {
        let text = value as? String ?? ""
        var bytes = Data(capacity: text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            bytes.append(UInt8(text[index..<next], radix: 16) ?? 0)
            index = next
        }
        return bytes
    }

    static func decode(_ frame: Data) throws -> FedFrame {
        try FedFrameCodec.decode(
            frame, negotiationComplete: true, negotiatedFeatures: [FedShareCodec.feature])
    }
}
