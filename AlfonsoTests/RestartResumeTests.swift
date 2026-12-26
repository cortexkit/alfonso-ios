import CryptoKit
import Foundation
import Testing
import SubcFed
import UIKit
@testable import Alfonso

/// If the program producing a reply restarts, the reply pauses. Repeated
/// restarts can end it. The fixtures record both outcomes from session details.
@MainActor @Suite(.serialized)
struct RestartResumeTests {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-restart-resume-v1")

    private static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    private static func chatState(_ name: String) throws -> ChatListState {
        let body = try FedManagementClient.decodeReply(body: data(name + ".json"), method: "session.details")
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return ChatListState(["content": object])
    }

    @Test func producerFilesArePinned() throws {
        let sums = try Self.data("SHA256SUMS")
        #expect(Self.digest(sums) == "e0c3c24991e68e993ede7e2085adfa5c5e7642cf351b2992ab944c8688713f02")
        #expect(Self.digest(try Self.data("README.md")) == "02b640d9a018fc06f45a33ba0a352c8f48000c43a4316acb3b4f9f0de169bf2c")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 8)
        for line in lines {
            let parts = line.split(separator: " ")
            #expect(Self.digest(try Self.data(String(parts[1]))) == String(parts[0]))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: Self.folder.path).count == 10)
    }

    @Test func aPausedRunShowsTheRestartLineWithoutACountdown() throws {
        let run = try #require(Self.chatState("01-details-paused").lastRun)
        #expect(run.runID == "r1")
        #expect(run.state == "paused" && run.reason == "restart")
        #expect(run.awaits?.party == "runner" && run.awaits?.reason == "restart")
        #expect(run.awaits?.sinceMs == 1_796_146_292_872)
        #expect(run.awaits?.nextMs == nil)
        #expect(run.error == nil)
        #expect(run.retryWait == nil)
        #expect(run.isWorthReporting)
        let line = "Waiting for the Fonso's runner to restart."
        #expect(run.reportingText == line)
        #expect(run.reportingText(now: Date(timeIntervalSince1970: 1_796_146_292)) == line)
        #expect(run.reportingText(now: Date(timeIntervalSince1970: 1_796_146_292 + 3_600)) == line)
    }

    @Test func restartPauseOffersStop() async throws {
        let body = try FedManagementClient.decodeReply(
            body: Self.data("01-details-paused.json"), method: "session.details")
        let client = RestartResumeDetailsClient(details: body)
        let stop = SessionStop(client: client, route: .occipital, session: "alfonso:s1", harness: "broca")
        stop.open()
        for _ in 0..<300 {
            if stop.lastRun?.runID != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let run = try #require(stop.lastRun)
        #expect(run.state == "paused" && run.reason == "restart")
        #expect(stop.offered)
        stop.stop()
        for _ in 0..<300 {
            if await client.stops > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await client.stops == 1)
        stop.cancel()
    }

    @Test func restartLoopEndsTheReplyWithTheRecordedReason() throws {
        let run = try #require(Self.chatState("03-details-restart-loop").lastRun)
        #expect(run.runID == "r1")
        #expect(run.state == "interrupted" && run.reason == "restart_loop")
        #expect(run.error == nil)
        #expect(run.awaits == nil)
        #expect(run.isWorthReporting)
        #expect(run.reportingText == "The reply was interrupted before it finished.")
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private actor RestartResumeDetailsClient: ManagementClient {
    let details: Data
    var stops = 0

    init(details: Data) { self.details = details }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.sessionDetails.rawValue { return details }
        stops += 1
        return Data("{\"state\":\"stopped\"}".utf8)
    }
}
