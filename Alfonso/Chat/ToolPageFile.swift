import Foundation

/// A tool gets to offer a file only on the computer that produced the result.
struct ToolPageFileScope: Equatable, Sendable {
    let machineID: String
    let root: String?
    let comparesHits: Bool

    init?(callKey: String?, tool: String, records: ToolCallRecordsReply, detail: ToolCallDetailReply?, machineID: String?) {
        guard let callKey, let machineID, !machineID.isEmpty else { return nil }
        let recorded = records.calls[callKey]?.record.flatMap(RichJSON.parse)
        let detailed = detail?.callKey == callKey ? detail?.detail.flatMap(RichJSON.parse) : nil
        guard (detailed?["root_computer"] ?? recorded?["root_computer"])?.string == machineID else { return nil }
        self.machineID = machineID
        root = (detailed?["root"] ?? recorded?["root"])?.string
        // Search can show a snippet or a name, not necessarily a source line.
        comparesHits = tool != "search"
    }

    func file(id: String?, line: Int? = nil) -> ToolPageFile? {
        guard let id, Self.isFileID(id) else { return nil }
        return file(path: String(decoding: id.utf8.dropFirst("file:".utf8.count), as: UTF8.self), line: line)
    }

    static func isFileID(_ id: String) -> Bool { id.utf8.starts(with: "file:".utf8) }

    func file(path: String, line: Int? = nil) -> ToolPageFile? {
        guard let path = ComputerPath.readableFile(path, below: root) else { return nil }
        return ToolPageFile(path: path, machineID: machineID, line: line.flatMap { $0 > 0 ? $0 : nil })
    }
}

struct ToolPageFile: Equatable, Sendable {
    let path: String
    let machineID: String
    var line: Int?
    var foundText: String?

    func at(_ line: Int, text: String?) -> Self {
        var file = self
        file.line = line
        file.foundText = text
        return file
    }
}
