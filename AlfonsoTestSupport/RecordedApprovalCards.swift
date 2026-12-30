import Foundation

enum RecordedApprovalCards {
    private typealias Object = [String: Any]

    /// Every open card without a signature that stands anywhere in the fixtures, each once, or those of one recording. With `isSigned` it's
    /// those whose yes is a signature.
    static func cards(in file: String? = nil, isSigned: Bool = false) throws -> [SignedSample] {
        let root = SignedSample.fixtures
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.path } ?? []
        // This one is shown and not signed yet.
        let signed = SignedSample.kinds.union(["vault_recovery_transfer"])
        var seen = Set<Data>(), found: [SignedSample] = []
        func collect(_ value: Any, at name: String) throws {
            if let object = value as? Object {
                if object["elicitationId"] is String, object["options"] is [Any], (object["state"] as? String ?? "pending") == "pending",
                   signed.contains(object["kind"] as? String ?? "") == isSigned {
                    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
                    if seen.insert(data).inserted { found.append(SignedSample(name: name, data: data)) }
                }
                for key in object.keys.sorted() { if let value = object[key] { try collect(value, at: "\(name)/\(key)") } }
            } else if let list = value as? [Any] {
                for (index, value) in list.enumerated() { try collect(value, at: "\(name)/\(index)") }
            }
        }
        for path in files.filter({ $0.hasSuffix(file ?? ".json") }).sorted() {
            guard let value = try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) else { continue }
            try collect(value, at: String(path.dropFirst(root.path.count + 1)) + "#")
        }
        return found
    }
}
