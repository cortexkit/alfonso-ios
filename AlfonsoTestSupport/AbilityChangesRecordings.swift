import Foundation
import Testing

enum AbilityChangesRecordings {
    static let folder = TestFolders.fixtures.appendingPathComponent("ability-changes-v1")
    static let manifestSHA256 = "07a0a0dc275447083dfeccc00db80b3441011fa0f5fb2639b9f37292d6d9e180"

    static func sample(_ name: String, in file: String) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("\(file).json"))
        let samples = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return try #require(samples.first { $0["case"] as? String == name })
    }

    static func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
