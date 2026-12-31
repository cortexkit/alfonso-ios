import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

enum FlowAuthorTextFixture {
    static let explanation = """
        Reads open pull requests every morning and posts a digest for the team.

        Keeps **drafts** and [links] as plain text; it does not merge or edit any pull request.
        """
    static let changes = """
        Runs once each morning instead of every hour, so the team receives fewer notifications.

        Draft pull requests are now included so work in progress is visible.
        """

    static func details(manifest: Any) throws -> FlowDetails {
        let body: [String: Any] = [
            "flow_id": "morning-digest", "title": "Morning pull request digest",
            "state": "enabled", "version": 2, "trigger": "every morning",
            "manifest": manifest,
        ]
        let envelope = try JSONSerialization.data(withJSONObject: ["result": body])
        let reply = try FedManagementClient.decodeReply(body: envelope, method: FedOperation.flowDetails.rawValue)
        return try FlowDetails(reply: reply)
    }
}

/// Hosts the shipped flow page at phone width, including its asynchronous details read.
@MainActor @Suite(.serialized)
struct FlowAuthorTextRenderTests {
    @Test(arguments: [true, false])
    func pageAt393Points(withAuthorText: Bool) async throws {
        let manifest: [String: Any] = withAuthorText
            ? ["explanation": FlowAuthorTextFixture.explanation, "changes": FlowAuthorTextFixture.changes]
            : ["id": "morning-digest"]
        let details = try FlowAuthorTextFixture.details(manifest: manifest)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            var loaded = false
            let page = FlowSheet(
                flow: details.flow, audience: "Everyone", computerName: "Studio",
                loadDetails: { loaded = true; return details }, uninstall: nil)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 1_400)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = page
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            page.view.frame = window.bounds
            for _ in 0..<100 where !loaded {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(loaded, "the flow page never read its details")
            func button(_ label: String, in view: UIView) -> UIButton? {
                view.subviews.lazy.compactMap { ($0 as? UIButton)?.accessibilityLabel == label ? $0 as? UIButton : button(label, in: $0) }.first
            }
            // The author's two texts stand on the page behind "Details".
            try #require(button("Details", in: page.view)).sendActions(for: .touchUpInside)
            try await readTestProgress("the details didn't open") {
                window.layoutIfNeeded()
                guard let details = page.presentedViewController, details.transitionCoordinator == nil else { return false }
                return button("Manifest", in: details.view) != nil
            }
            let labels = try UIKitComparison.capture(window).accessibility.compactMap(\.label)
            #expect(labels.contains(FlowAuthorTextFixture.explanation) == withAuthorText)
            #expect(labels.contains(FlowAuthorTextFixture.changes) == withAuthorText)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            #expect(image.count > 10_000)
            if let path = ProcessInfo.processInfo.environment["FLOW_PAGE_RENDER_DIR"], !path.isEmpty {
                let directory = URL(fileURLWithPath: path, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let state = withAuthorText ? "with-author-text" : "without-author-text"
                let file = directory.appendingPathComponent("flow-page-\(state)-\(style == .dark ? "dark" : "light").png")
                try image.write(to: file, options: .atomic)
                print("Flow page render: \(file.path)")
            }
        }
    }
}

struct FlowAuthorTextTests {
    @Test func bothTextsArriveAsPlainStringsWithoutChangingTheManifest() throws {
        let details = try FlowAuthorTextFixture.details(manifest: [
            "explanation": FlowAuthorTextFixture.explanation,
            "changes": FlowAuthorTextFixture.changes,
            "another_key": ["leave_me": true],
        ])
        #expect(details.explanation == FlowAuthorTextFixture.explanation)
        #expect(details.changes == FlowAuthorTextFixture.changes)
        let raw = try #require(details.manifest)
        let manifest = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        #expect(manifest["explanation"] as? String == FlowAuthorTextFixture.explanation)
        #expect(manifest["changes"] as? String == FlowAuthorTextFixture.changes)
        #expect((manifest["another_key"] as? [String: Bool]) == ["leave_me": true])
    }

    @Test func olderManifestsNeedNeitherText() throws {
        let details = try FlowAuthorTextFixture.details(manifest: ["id": "morning-digest"])
        #expect(details.explanation == nil)
        #expect(details.changes == nil)
        #expect(details.manifestText?.contains("morning-digest") == true)
    }

    @Test func emptyAndNonStringValuesAreIgnoredIndependently() throws {
        let invalid: [Any] = ["", " \n\t", 12, false, NSNull(), ["text": "not a plain string"], ["text"]]
        for value in invalid {
            let noExplanation = try FlowAuthorTextFixture.details(manifest: [
                "explanation": value, "changes": FlowAuthorTextFixture.changes,
            ])
            #expect(noExplanation.explanation == nil)
            #expect(noExplanation.changes == FlowAuthorTextFixture.changes)
            let noChanges = try FlowAuthorTextFixture.details(manifest: [
                "explanation": FlowAuthorTextFixture.explanation, "changes": value,
            ])
            #expect(noChanges.explanation == FlowAuthorTextFixture.explanation)
            #expect(noChanges.changes == nil)
        }
    }

    @Test func absentOrNonObjectManifestsHaveNoAuthorText() throws {
        let manifests: [Any] = [NSNull(), "opaque manifest", ["a", "b"], 12]
        for manifest in manifests {
            let details = try FlowAuthorTextFixture.details(manifest: manifest)
            #expect(details.explanation == nil)
            #expect(details.changes == nil)
        }
        let flow = FlowSummary(flowId: "no-manifest")
        #expect(FlowDetails(flow: flow).explanation == nil)
        #expect(FlowDetails(flow: flow).changes == nil)
    }

    @Test func fullAuthorTextKeepsWhitespaceAndHasNoLengthLimit() throws {
        let prose = "\n café\n" + String(repeating: "long plain text\n", count: 1_000)
        let details = try FlowAuthorTextFixture.details(manifest: ["explanation": prose, "changes": prose])
        #expect(details.explanation == prose)
        #expect(details.changes == prose)
    }

    @Test func pageReusesThePlainSelectableBlocksAfterFactsAndBeforeHistory() throws {
        let root = TestFolders.repository
        let source = try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(at: root.appendingPathComponent("Alfonso/Flows/FlowViews.swift"))
        let markers = ["[detailFacts(layout), layout.identifier(summary.flowId)]",
                       "if let changes = details?.changes", "authorText(\"WHAT CHANGED\", changes, layout)",
                       "if let explanation = details?.explanation", "authorText(\"WHAT IT DOES\", explanation, layout)",
                       "installs.map", "sections.append(manifest(text, layout))"]
        var end = source.startIndex
        for marker in markers {
            end = try #require(source.range(of: marker, range: end..<source.endIndex), "\(marker) is missing or out of order").upperBound
        }
        #expect(source.contains("MenuBox.text(text, PaperText.font(15), PaperPalette.ink, width: width - 28, selectable: true)"))
    }
}
