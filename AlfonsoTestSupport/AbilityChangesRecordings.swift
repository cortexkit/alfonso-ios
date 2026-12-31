import Foundation
import Testing

enum AbilityChangesRecordings {
    static let folder = TestFolders.fixtures.appendingPathComponent("ability-changes-v1-pretag")
    static let manifestSHA256 = "902304f5b276bb19ee7000468b7ccaf1642031b9c4a60d470640f8efc33a573e"

    static func sample(_ name: String, in file: String) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("\(file).json"))
        let samples = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return try #require(samples.first { $0["case"] as? String == name })
    }

    static func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
