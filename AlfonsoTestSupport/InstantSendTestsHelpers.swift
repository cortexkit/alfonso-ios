import Foundation
@testable import Alfonso

@MainActor
enum InstantSendTestsHelpers {
    /// A computer whose chat holds `rows` replies and nothing else.
    struct Client: ManagementClient {
        let chat: ChatListComputer

        init(rows: Int) {
            chat = ChatListComputer((0..<rows).map {
                .passage("Transcript row \($0) with some readable words.", message: $0 + 1)
            } + [.chat(isWorking: false)], atOnce: max(30, rows))
        }

        func isOperationAvailable(_ method: String) async -> Bool { true }
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try await chat.call(method: method, params: params)
        }
        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
            try await chat.watch(method: method, params: params)
        }
    }
}
