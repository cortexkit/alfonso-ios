import Foundation
import Testing
import UIKit
@testable import Alfonso

/// A test stand-in for the computer whose links are checked, the one running
/// a conversation or an agent's board: it serves file statuses, artifact
/// descriptions and file pages from fixed data, and records each request.
actor LinkComputer: ManagementClient {
    private var files: [String: ComputerFileStatus]
    private let artifacts: [String: ArtifactSummary]
    private let contents: [String: Data]
    private let refusals: [String: String]
    private let available: Set<String>
    private var failsNextCheck = false
    private var refusesNextCheck: String?
    private(set) var statusCalls: [[String]] = []
    private(set) var artifactCalls: [String] = []
    private(set) var readRequests: [[String: any Sendable]] = []
    private(set) var bytesServed = 0

    init(
        files: [String: ComputerFileStatus] = [:], artifacts: [String: ArtifactSummary] = [:],
        contents: [String: Data] = [:], refusals: [String: String] = [:],
        available: Set<String> = Set(FedOperation.allCases.map(\.rawValue))
    ) {
        self.files = files
        self.artifacts = artifacts
        self.contents = contents
        self.refusals = refusals
        self.available = available
    }

    func set(_ path: String, _ status: ComputerFileStatus) { files[path] = status }
    func failNextCheck() { failsNextCheck = true }
    func refuseNextCheck(code: String) { refusesNextCheck = code }

    func isOperationAvailable(_ method: String) async -> Bool { available.contains(method) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.operatorFileStatus.rawValue:
            let paths = params["paths"] as? [String] ?? []
            statusCalls.append(paths)
            if failsNextCheck {
                failsNextCheck = false
                throw URLError(.networkConnectionLost)
            }
            if let code = refusesNextCheck {
                refusesNextCheck = nil
                throw ManagementCallError(message: "operator.file_status: \(code)", code: code)
            }
            var entries: [[String: Any]] = []
            for path in paths {
                switch files[path] ?? .missing {
                case let .exists(size, modifiedAtMs):
                    entries.append(["status": "exists", "size": size, "mtimeMs": modifiedAtMs])
                case .missing:
                    entries.append(["status": "missing"])
                case .notARegularFile:
                    entries.append(["status": "not_a_regular_file"])
                case let .refused(code):
                    entries.append(["error": ["code": code, "message": code]])
                case let .unrecognised(status):
                    entries.append(["status": status])
                }
            }
            return try JSONSerialization.data(withJSONObject: ["entries": entries])
        case FedOperation.artifactGet.rawValue:
            let id = params["artifact_id"] as? String ?? ""
            artifactCalls.append(id)
            guard let summary = artifacts[id] else {
                throw ManagementCallError(message: "artifact.get: artifact_unknown", code: "artifact_unknown")
            }
            var reply: [String: Any] = [
                "artifactId": summary.id, "title": summary.title, "kind": summary.kind, "mime": summary.mime,
            ]
            reply["byteCount"] = summary.byteCount
            reply["sealed"] = summary.isSealed
            reply["url"] = summary.url?.absoluteString
            return try JSONSerialization.data(withJSONObject: reply)
        case FedOperation.operatorFileRead.rawValue:
            readRequests.append(params)
            let path = params["path"] as? String ?? ""
            if let code = refusals[path] {
                throw ManagementCallError(message: "operator.file_read: \(code)", code: code)
            }
            let data = contents[path] ?? Data()
            let sha = data.base64EncodedString()
            if params["ifUnchangedSha256"] as? String == sha {
                return try JSONSerialization.data(withJSONObject: ["unchanged": true, "size": data.count, "sha256": sha])
            }
            bytesServed += data.count
            return try JSONSerialization.data(withJSONObject: [
                "bytesB64": data.base64EncodedString(), "offset": 0, "nextOffset": data.count,
                "eof": true, "size": data.count, "sha256": sha,
            ])
        default:
            throw ManagementCallError(message: "\(method) isn't served here")
        }
    }
}
