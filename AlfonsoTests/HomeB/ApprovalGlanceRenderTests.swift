import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ApprovalGlanceRenderTests {
    @Test func rendersRecordedKindsInTheBell() async throws {
        guard let folder = try TestRenders.folder("approval-glance") else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let all = try RecordedApprovalCards.cards() + RecordedApprovalCards.cards(isSigned: true)
        var kinds = Set<String>(), selected: [(record: ElicitationRecord, vault: String?)] = []
        // Put the cases with their own short form first, then take one example of every other recorded kind.
        let special = ["secret-program-input-v1/", "consent-requester-astrocyte-media-v1.3/rule-ask-phone-get-reply.json"]
        let samples = special.compactMap { prefix in all.first { $0.name.hasPrefix(prefix) } } + all
        for sample in samples {
            let object = try sample.object()
            let kind = object["kind"] as? String ?? ""
            let vault = SignedSample.home(object)
            if let record = try? ElicitationRecord(wire: object, vault: vault) {
                let key = sample.name.contains("astrocyte-media") ? "media" : kind
                if kinds.insert(key).inserted { selected.append((record, vault)) }
            }
        }
        try #require(kinds.contains("media") && kinds.contains("secret_use") && selected.count >= 12)
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "agent-A", name: "Cedar", harness: "claude", session: "s", creature: UIImage(systemName: "hare.fill"))])
        let environment = ProcessInfo.processInfo.environment
        let phase = (environment["APPROVAL_GLANCE_RENDER_PHASE"] ?? environment["TEST_RUNNER_APPROVAL_GLANCE_RENDER_PHASE"]) == "before"
            ? "before" : "after"
        let domain = "approval-glance-render.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        for (name, style, text) in [
            ("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large),
            ("dark", .dark, .large),
            ("largest", .light, .accessibilityExtraExtraExtraLarge),
        ] {
            var pages: [UIImage] = []
            for start in stride(from: 0, to: selected.count, by: 2) {
                let batch = selected[start..<min(start + 2, selected.count)]
                let records = batch.enumerated().map { index, sample in
                    var record = sample.record
                    record.computer = index
                    return record
                }
                let model = AttentionModel(defaults: defaults)
                model.tab = .approvals
                model.approvals = AgentPagePresentation.attentionApprovals(consents: records, unreadable: [], directory: directory,
                    members: .init(memberIDs: batch.map(\.vault)), computerNames: ["Studio", "Workshop"])
                let bell = AttentionListController(model: model, clock: .init(now: { now }, sleep: { try await Task.sleep(for: $0) }),
                                                   open: { _ in }, openAgent: { _ in })
                try await AppearanceProbe.withWindow(in: scene, style: style, category: text, make: { bell }) { window, _ in
                    let capture = try UIKitComparison.capture(window)
                    pages.append(try #require(UIImage(data: capture.png)))
                }
            }
            let column = mosaic(pages.map { [$0] })
            try #require(column.pngData()).write(to: folder.appendingPathComponent("\(phase)-\(name).png"))
            let before = folder.appendingPathComponent("before-\(name).png")
            if phase == "after", let reference = UIImage(contentsOfFile: before.path) {
                try #require(mosaic([[reference, column]]).pngData()).write(to: folder.appendingPathComponent("comparison-\(name).png"))
            }
        }
    }

    private func mosaic(_ rows: [[UIImage]]) -> UIImage {
        let width = rows.map { $0.reduce(0) { $0 + $1.size.width } }.max() ?? 1
        let heights = rows.map { $0.map(\.size.height).max() ?? 0 }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: .init(width: width, height: heights.reduce(0, +)), format: format).image { _ in
            var y: CGFloat = 0
            for (row, height) in zip(rows, heights) {
                var x: CGFloat = 0
                for image in row {
                    image.draw(at: .init(x: x, y: y))
                    x += image.size.width
                }
                y += height
            }
        }
    }
}
