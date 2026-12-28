import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ModuleNamesTests {
    @Test func moduleNamesMatchTheCatalog() {
        let expected = [
            "aft": "Agent Foundational Toolkit",
            "astrocyte": "Spending Tracker",
            "basal": "Automations",
            "broca": "Model Runner",
            "callosum": "Connected Devices",
            "cerebellum": "Browser and Computer Use",
            "cingulate": "Approvals",
            "ckbus": "Message Bus",
            "claustrum": "Credential Vault",
            "colliculus": "Voice and Media",
            "engram": "Backup and Restore",
            "entorhinal": "Fonsos and Projects",
            "fusiform": "Model Catalog",
            "inspect": "Process Inspector",
            "insula": "Usage Limits",
            "magic-context": "Context and Memory Manager",
            "motor": "Remote Builds",
            "nats-hub": "Message Bus Hub",
            "nats-server": "Message Bus Server",
            "occipital": "Chat Views",
            "plexus": "Service Connections",
            "prefrontal": "Agent Coordination",
            "prefrontal-core": "Agent Coordination",
            "reserved:prefrontal-core": "Agent Coordination",
            "striatum": "AI Model Routing",
            "subc-mcp": "MCP Gateway",
            "synapse": "Local AI Engine",
            "thalamus-harness": "Third-Party Harnesses",
            "thalamus": "Thalamus",
            "wernicke": "Chat Bots",
            "unknown-module_id": "Unknown module id",
        ]
        for (id, name) in expected {
            #expect(ModuleNames.name(for: id) == name, "Module ID: \(id)")
        }
    }
}

@MainActor
@Suite(.serialized)
struct ModuleNameRenderTests {
    @Test func commandHeaderFitsAtBothTextSizes() throws {
        let command = UserCommand(module: "magic-context", commandID: "flush", title: "Flush context",
                                  summary: "", subjectKind: "session", args: [], effects: [], declaresRun: true)
        #expect(CommandPalette.suggestions(for: "/memory", in: [command]) == [command])
        let content = CommandOverlayContent.preview(.init(command: command,
            body: .unavailable(CommandWording.unavailable("not_managed", module: command.module)),
            waitingForApproval: false, notice: nil, tableExpanded: false))
        try ModuleNameRender.check("01-command", label: { $0 == "Flush context  Context and Memory Manager" }) {
            let overlay = CommandOverlayView()
            overlay.show(content, width: $0)
            return (overlay, CommandOverlayLayout.height(of: content, width: $0))
        }
    }

    @Test func markAndFoldedNoticeFitAtBothTextSizes() throws {
        let body: [String: Any] = ["ordinal": 1, "role": "user", "text": "The history has been refreshed."]
        for (key, mark, name, label) in [
            ("origin", ["module": "magic-context"], "02-relay", "Relayed by Context and Memory Manager"),
            ("notice", ["sender": "magic-context"], "03-notice", "Notice from Context and Memory Manager"),
        ] {
            var raw = body
            raw[key] = mark
            let message = try #require(AgentTranscriptDecoder.decode(["messages": [raw]]).messages.first)
            let entry = AlfonChatEntry.turn(message)
            try ModuleNameRender.check(name, label: { $0 == label }) { width in
                let row = TranscriptRowView()
                row.render(entry: entry) { _ in }
                return (row, TranscriptRowView.height(entry: entry, width: width))
            }
        }
    }

    @Test func settingsCardHeadingFitsAtBothTextSizes() async throws {
        let now = Date()
        let wire = try ConfigConsentSamples.typedCard { card in
            card["expiresAtMs"] = Int64(now.timeIntervalSince1970 * 1_000) + 600_000
            var plan = card["configPlan"] as! [String: Any]
            var changes = plan["changes"] as! [[String: Any]]
            changes[0]["module_id"] = "magic-context"
            plan["changes"] = changes
            card["configPlan"] = plan
        }
        let store = ElicitationStore(clients: [ConfigConsentClient()])
        let record = try ElicitationRecord(wire: wire)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        // It's the heading over the changes, which is drawn in capitals.
        try await ModuleNameRender.checkScreen("04-settings", label: { $0.caseInsensitiveCompare("Context and Memory Manager") == .orderedSame }) {
            ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], clock: { now })
        }
    }
}
