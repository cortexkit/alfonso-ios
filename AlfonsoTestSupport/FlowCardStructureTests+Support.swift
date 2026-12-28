import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import Alfonso

enum FlowCardStructureSamples {
    static let directory = TestFolders.fixtures
        .appendingPathComponent("flow-card-structure-v1")

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }

    static func object(_ variant: String = "update") throws -> [String: Any] {
        let data = try FedManagementClient.decodeReply(body: bytes("\(variant)-phone-get"), method: "consent.get")
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static let comparison = ElicitationComparison(
        against: "version 2, which you approved",
        note: "This version runs when the module reports changed findings, instead of every 15 minutes, with a six-hour timer as a backup.",
        rows: [
            .init(label: "Runs", change: "changed", before: "Every 15 minutes",
                  after: "When the chosen module reports new findings, and every 6 hours"),
            .init(label: "Can read", change: "removed",
                  before: "Health findings of prefrontal, striatum, basal, synapse, broca and aft", after: nil),
            .init(label: "Can read", change: "added", before: nil,
                  after: "Health findings and events of the chosen module"),
            .init(label: "Can be set up for", change: "changed",
                  before: "prefrontal, striatum, basal, synapse, broca, aft", after: "synapse"),
            .init(label: "Script", change: "changed", before: nil, after: "New version. Source shows it.")
        ])
    static let capabilities = ElicitationCapabilities(rows: [
        .init(label: "Runs", value: "When the chosen module reports new findings, and every 6 hours as a backup"),
        .init(label: "Can read", value: "Health findings and events of the chosen module"),
        .init(label: "Can change", value: "No module data. It only reads findings and events."),
        .init(label: "Wakes", value: "This agent for new, worse or growing findings, at most once per four hours for the same finding"),
        .init(label: "Can be set up for", value: "synapse")
    ])
    static let warnings = ["synapse doesn't announce findings changes yet, so for now this flow runs only on its 6-hour timer."]

    static func expectContent(_ record: ElicitationRecord, variant: String) {
        #expect(record.hasStructuredSections)
        #expect(record.comparison == (variant == "update" ? comparison : nil))
        #expect(record.capabilities == (variant == "install" ? capabilities : nil))
        #expect(record.warnings == (variant == "update" ? warnings : nil))
    }
}

actor FlowCardStructureReplayClient: ManagementClient {
    let envelope: Data
    init(_ envelope: Data) { self.envelope = envelope }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try FedManagementClient.decodeReply(body: envelope, method: method)
    }
}
