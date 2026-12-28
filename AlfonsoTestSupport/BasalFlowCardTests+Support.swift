import CryptoKit
import Foundation
import Testing
@testable import Alfonso

enum BasalFlowCardSamples {
    enum Card: String, CaseIterable {
        case agentNew = "agent-new"
        case agentUpdate = "agent-update-v2"
        case flowSecrets = "flow-secrets"
        case maxExplanation = "max-explanation"
        case operatorInstall = "operator-install"
        case packageRegister = "package-register"
        case switchRefile = "switch-refile-agent"

        var id: String {
            switch self {
            case .agentNew: "el_1"
            case .agentUpdate: "el_2"
            case .flowSecrets: "el_3"
            case .maxExplanation: "el_4"
            case .operatorInstall: "el_5"
            case .packageRegister: "el_6"
            case .switchRefile: "el_7"
            }
        }

        var kind: String { self == .packageRegister ? "package" : "flow_install" }

        func envelope() throws -> Data { try bytes(rawValue + "-phone-get.json") }

        func record(envelope: Data? = nil) async throws -> ElicitationRecord {
            let client = FlowCardStructureReplayClient(try envelope ?? self.envelope())
            return try #require(try await client.elicitation(id: id))
        }
    }

    static let directory = TestFolders.fixtures
        .appendingPathComponent("basal-flow-install-cards-served-v1.2")
    static let deadline: Int64 = 1_777_593_660_000
    static let explanation = String(repeating: "🧪", count: 1_499) + "🔚"

    static func bytes(_ file: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(file))
    }

    static func list() async throws -> ElicitationListPage {
        let client = FlowCardStructureReplayClient(try bytes("phone-list-pending.json"))
        return try #require(try await client.pendingConsents().page)
    }
}
