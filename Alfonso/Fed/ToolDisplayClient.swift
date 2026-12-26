import Foundation
import SubcFed

enum ToolDisplayRequest {
    static func views(_ pins: [String], held: [String: Int64] = [:]) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["pins": pins]
        if !held.isEmpty { params["held"] = held }
        return params
    }

    static func session(harness: String, session: String) -> [String: any Sendable] {
        ["harness": harness, "session": session]
    }

    static func detail(_ key: String, harness: String, session: String) -> [String: any Sendable] {
        var params = Self.session(harness: harness, session: session)
        params["callKey"] = key
        return params
    }
}

extension ManagementClient {
    func toolDisplayViews(_ pins: [String], held: [String: Int64] = [:]) async throws -> Data {
        try await call(method: FedOperation.displayViews.rawValue, params: ToolDisplayRequest.views(pins, held: held))
    }

    func toolDisplayTemplate(_ digest: String) async throws -> Data {
        try await call(method: FedOperation.displayTemplate.rawValue, params: ["digest": digest])
    }

    func toolDetail(_ key: String, harness: String, session: String) async throws -> ToolCallDetailReply {
        let data = try await call(method: FedOperation.sessionToolDetail.rawValue,
                                  params: ToolDisplayRequest.detail(key, harness: harness, session: session))
        return ToolCallDetailReply.decode(try ToolDisplayWire.object(data), callKey: key)
    }

    /// Only Chat Views resolves the provider, operation and arguments from
    /// the stored call. The provider may return any JSON value.
    func toolViewRead(_ name: String, messageID: String, callKey: String, harness: String, session: String) async throws -> Data {
        var params = ToolDisplayRequest.detail(callKey, harness: harness, session: session)
        params["messageId"] = messageID
        params["read"] = name
        return try await call(method: FedOperation.sessionViewRead.rawValue, params: params)
    }
}

enum ToolDisplayWire {
    static func canRetryViewRead(_ error: Error) -> Bool {
        guard error.managementCode == "read_unavailable", case let .object(detail) = error.managementDetail,
              case .bool(true) = detail["retryable"] else { return false }
        return true
    }

    static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ManagementCallError(message: "Invalid tool display response")
        }
        return object
    }

    static func unavailable(_ error: Error) -> Bool {
        if ManagementCallError.isPermanentRefusal(error) { return true }
        return ["not_granted", "unknown_operation", "unknown_method", "method_not_found", "not_exposed", "revoked"]
            .contains(error.managementCode ?? "")
    }
}
