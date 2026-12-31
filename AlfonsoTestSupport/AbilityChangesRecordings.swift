import Foundation
import Testing

enum AbilityChangesRecordings {
    static let folder = TestFolders.fixtures.appendingPathComponent("ability-changes-v1-pretag")
    static let manifestSHA256 = "e80df1d2c7ca8423a78954ead7a7b71bd99ea4c64cad45246f700b1c33c8f17d"

    static func sample(_ name: String, in file: String) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("\(file).json"))
        let samples = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return try #require(samples.first { $0["case"] as? String == name })
    }

    static func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
