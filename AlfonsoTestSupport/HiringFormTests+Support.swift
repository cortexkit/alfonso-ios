import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

func hiringData(_ folder: String, _ file: String) throws -> Data {
    let path = TestFolders.fixtures.appendingPathComponent("\(folder)/\(file)")
    return try Data(contentsOf: path)
}

func hiringSamples(_ folder: String = "hire-app-v1") throws -> [String: [String: Any]] {
    try #require(JSONSerialization.jsonObject(with: hiringData(folder, "samples.json")) as? [String: [String: Any]])
}

func hiringResult(_ reply: Any, method: FedOperation) throws -> Data {
    try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply), method: method.rawValue)
}
