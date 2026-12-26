import Foundation
import SubcFed

enum LocalMCPSandboxWire {
    static let moduleID = "mcp-stdio-adapter"
    // The vault has a different connectors.list. Both calls take {}, but only
    // the adapter's reply is bare, so the reply decoder also checks the route.
    static let list = FedOperation.connectorsList.rawValue
    static let watch = FedOperation.connectorsWatch.rawValue

    struct List: Decodable, Equatable, Sendable {
        let version: String
        let rows: [Row]
        let hasUnreadableRows: Bool
        let accessChoices: [AccessChoice]?

        private enum CodingKeys: String, CodingKey {
            case version, rows, accessChoices = "access_choices"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            version = try fields.decode(String.self, forKey: .version)
            accessChoices = try fields.decodeIfPresent([AccessChoice].self, forKey: .accessChoices)
            let decoded = try fields.decode(ConnectionRows<Row>.self, forKey: .rows)
            rows = decoded.values
            hasUnreadableRows = decoded.hasUnreadableRows
        }
    }

    struct Row: Decodable, Equatable, Sendable {
        let id: String
        let status: Status
        let access: Access?
        let can: Can?

        private enum CodingKeys: String, CodingKey { case id, status, access, can }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            guard id.hasPrefix("mcp:"), id.utf8.count > 4 else {
                throw DecodingError.dataCorruptedError(forKey: .id, in: fields, debugDescription: "Expected a local MCP id")
            }
            status = try fields.decode(Status.self, forKey: .status)
            access = try fields.decodeIfPresent(Access.self, forKey: .access)
            can = try fields.decodeIfPresent(Can.self, forKey: .can)
        }
    }

    struct Status: Decodable, Equatable, Sendable {
        let state: String
        let reason: String?
    }

    struct Access: Decodable, Equatable, Sendable {
        let effective: String
        let folders: [String]
        let workingFolder: String?

        private enum CodingKeys: String, CodingKey {
            case effective, folders, workingFolder = "working_folder"
        }
    }

    struct Can: Decodable, Equatable, Sendable {
        let reads: UInt64
        let writes: UInt64
        let highestRisk: String?
    }

    struct AccessChoice: Decodable, Equatable, Sendable {
        let access: String
        let available: Bool
        let reason: String?
    }

    struct Notice: Decodable {
        let epoch: String
        let kind: String
        let seq: UInt64
        let version: String

        struct UnknownKind: Error {}

        static func check(_ body: Data) throws {
            let notice = try JSONDecoder().decode(Self.self, from: body)
            guard notice.kind == "changed" else { throw UnknownKind() }
        }
    }
}

struct LocalMCPSandboxClient: Sendable {
    let routed: ModuleRoutedClient

    init?(client: any ManagementClient) {
        guard let routing = client as? any ModuleRoutingClient else { return nil }
        routed = ModuleRoutedClient(base: routing, module: LocalMCPSandboxWire.moduleID,
                                    operations: [LocalMCPSandboxWire.list, LocalMCPSandboxWire.watch])
    }

    /// Nil means the adapter doesn't serve the list to this phone.
    func list() async throws -> LocalMCPSandboxWire.List? {
        let method = LocalMCPSandboxWire.list
        guard await routed.isOperationAvailable(method) else { return nil }
        try Task.checkCancellation()
        do {
            let body = try await routed.call(method: method, params: [:])
            return try JSONDecoder().decode(LocalMCPSandboxWire.List.self, from: body)
        } catch where error.managementCode == "not admitted" {
            return nil
        } catch {
            if case .catalogTargetUnavailable? = error.unwrappingUndispatched.managementFedFailure { return nil }
            throw error
        }
    }
}
