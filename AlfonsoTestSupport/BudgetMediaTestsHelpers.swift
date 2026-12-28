import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum BudgetMediaTestsHelpers {
    static let set = "budget-media-v1.6"

    // MARK: Helpers

    /// The media check of the sample Fonso and project, answered by the recorded reply.
    static func checkPage(creature: UIImage?) throws -> BudgetMediaCheckPage {
        try checkPage(creature: creature, client: Client(reply: BudgetsTestsHelpers.sample(set, "media-check.reply")))
    }

    static func checkPage(creature: UIImage?, client: Client) throws -> BudgetMediaCheckPage {
        let model = BudgetMediaCheckModel(budgets: try budgets(client), agentID: "example-agent", projectID: "example-project")
        return BudgetMediaCheckPage(model: model, names: names(creature: creature))
    }

    static func names(creature: UIImage? = nil) -> BudgetNames {
        let names = BudgetNames()
        names.agents["example-agent"] = .init(name: "CMO", creature: creature)
        names.staffedProjects["example-project"] = .init(name: "spring-launch", workspace: "Launch team")
        return names
    }

    static func payload() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: BudgetsTestsHelpers.sample(set, "status.reply")) as? [String: Any])
    }

    static func status(media: Any? = nil, dropping key: String? = nil) throws -> BudgetStatus {
        var object = try payload()
        if let media { object["media"] = media }
        if let key { object.removeValue(forKey: key) }
        return try BudgetWire.decode(BudgetStatus.self, from: JSONSerialization.data(withJSONObject: object))
    }

    static func budgets(_ client: any ManagementClient) throws -> BudgetsModel {
        let home = BudgetsModel.Computer(key: "home", name: "home-mac", client: client)
        return BudgetsModel(computers: [home], reading: .init(computer: home, status: try status(), events: [], readAt: Date()))
    }

    actor Client: ManagementClient {
        struct Sent: Sendable {
            let method: String
            let params: [String: String]
        }

        var sent: [Sent] = []
        let reply: Data?
        let errorCode: String?

        init(reply: Data? = nil, errorCode: String? = nil) {
            self.reply = reply
            self.errorCode = errorCode
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            sent.append(Sent(method: method, params: params.compactMapValues { $0 as? String }))
            guard method == FedOperation.spendLimitsMediaCheck.rawValue, let reply else {
                throw ManagementCallError(message: "Not scripted", code: errorCode)
            }
            return reply
        }
    }
}
