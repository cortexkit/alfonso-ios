import CryptoKit
import Foundation
import Testing
import SwiftUI
import UIKit
@testable import Alfonso

@MainActor
enum InstantSendTestsHelpers {
    actor Sender: AlfonChatSender {
        private var continuation: CheckedContinuation<EnqueueMessageOutcome, Never>?
        private(set) var calls = 0
        private(set) var persistedBeforeSend = false
        private(set) var attachments: [MessageAttachment] = []
        let directory: URL?
        let session: String?
        let error: ManagementCallError?
        init(directory: URL? = nil, session: String? = nil, error: ManagementCallError? = nil) {
            self.directory = directory; self.session = session; self.error = error
        }
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ message: String, _ attachments: [MessageAttachment],
                  clientMessageID _: String) async throws -> EnqueueMessageOutcome {
            if let directory, let session {
                // A fresh actor observes disk, not the sending actor's cache.
                persistedBeforeSend = await SentMessageStore(directory: directory)
                    .messages(forSession: session).contains { $0.text == message }
            }
            self.attachments = attachments
            calls += 1
            let outcome = await withCheckedContinuation { continuation = $0 }
            if let error { throw error }
            return outcome
        }
        func finish(_ outcome: EnqueueMessageOutcome = .notAuthorized) {
            continuation?.resume(returning: outcome); continuation = nil
        }
    }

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
