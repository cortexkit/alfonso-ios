import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Chat Views' `phone-reader-steer-stored-v1`: a message the person steered
/// into a running turn and one they queued behind it, as stored by Model
/// Runner on a real head's path. The phone drops its pending copy of a sent
/// message when its own stored row with the same `clientMessageId` arrives,
/// and a steer is stored inside the turn, not at the end of the chat.
struct SteerStoredSampleTests {
    private static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-reader-steer-stored-v1")

    private static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    private static func digest(_ name: String) throws -> String {
        SHA256.hash(data: try data(name)).map { String(format: "%02x", $0) }.joined()
    }

    /// The page's messages, through the same decoders a real read uses.
    private static func messages(_ name: String) throws -> [AgentTranscriptMessage] {
        let body = try FedManagementClient.decodeReply(body: data("\(name).json"),
                                                       method: FedOperation.sessionTranscriptPage.rawValue)
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return AgentTranscriptDecoder.decode(object).messages
    }

    @Test func theSamplesAreTheTaggedOnes() throws {
        #expect(try Self.digest("SHA256SUMS") == "98a70dace62756bef0bae83cfb950e3d694de536751d0bda7fd4944f27ac2431")
        #expect(try Self.digest("README.md") == "700d524637dfcfc6ea22b36d92487351aec38dea07e775361441c46dc68c211a")
        let sums = try String(contentsOf: Self.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let lines = sums.split(separator: "\n").map { $0.split(separator: " ", omittingEmptySubsequences: true) }
        #expect(lines.count == 4)
        for line in lines {
            try #require(line.count == 2)
            #expect(try Self.digest(String(line[1])) == String(line[0]), "\(line[1])")
        }
    }

    /// The steer sits at ordinal 5, inside the turn and before its answer,
    /// and the queued message at 7. Both are the person's own rows with their
    /// ids, so the pending copies can be matched wherever they landed. The
    /// rows Agent Coordination wrote carry its mark and are not the person's.
    @Test func theSteerAndTheQueuedMessageAreOwnRowsWithTheirIDs() throws {
        let rows = try Self.messages("01-page")
        let own = rows.filter(\.isOwnMessage)
        #expect(own.map(\.ordinal) == [5, 7])
        #expect(own.map(\.clientMessageID) == ["client-steer-1", "client-queue-1"])
        let marked = rows.filter { $0.ordinal == 1 || $0.ordinal == 2 }
        #expect(marked.count == 2)
        #expect(marked.allSatisfy { !$0.isOwnMessage })
        // The steer is not the newest row: a match must look past the tail.
        #expect(rows.last.map(\.ordinal) == 8)
    }

    @Test func theSimpleViewKeepsTheSameIDsAndOrdinals() throws {
        let own = try Self.messages("02-page-simple").filter(\.isOwnMessage)
        #expect(own.map(\.ordinal) == [5, 7])
        #expect(own.map(\.clientMessageID) == ["client-steer-1", "client-queue-1"])
    }

    /// A pending copy waiting in `queuedSends` stops drawing once its stored
    /// row is held, wherever in the chat that row is.
    @MainActor @Test func aStoredSteerEndsItsPendingCopy() async throws {
        let id = "client-steer-1"
        let entries = ChatListSample.entries(try Self.messages("01-page"))
        let computer = ChatListComputer([.waiting("Steer while it works", id: id), .chat(isWorking: true)])
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.controller.invalidateSessionRoute(); screen.window.isHidden = true }
        let chat = screen.controller
        let row = AlfonChatEntry.sentID(id)
        try #require(await ChatScreenSupport.eventually { chat.waitingEntries[id] != nil && chat.drawnRows.contains { $0.id == row } })
        computer.put(entries)
        #expect(await ChatScreenSupport.eventually {
            chat.waitingEntries[id] == nil && chat.drawnRows.filter { $0.id == row }.count == 1
        })
    }
}
