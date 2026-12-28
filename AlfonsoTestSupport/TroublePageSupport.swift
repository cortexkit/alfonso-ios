import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

/// A computer that gives the same answer to each call of an operation. The app reads it as it reads a real one.
actor ReasonsComputer: ManagementClient {
    private var answers: [String: Data]
    private(set) var calls: [String] = []

    init(_ answers: [FedOperation: Data]) {
        self.answers = Dictionary(uniqueKeysWithValues: answers.map { ($0.key.rawValue, $0.value) })
    }

    func answer(_ operation: FedOperation, _ body: Data) { answers[operation.rawValue] = body }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(method)
        guard let body = answers[method] else { throw ManagementCallError(message: "\(method): no answer in this test") }
        return try FedManagementClient.decodeReply(body: body, method: method)
    }

    func isOperationAvailable(_ method: String) async -> Bool { answers[method] != nil }

    nonisolated static func result(_ value: Any) throws -> Data { try CausesBesideTestsHelpers.data(["result": value]) }
    nonisolated static func refusal(_ value: Any) throws -> Data { try CausesBesideTestsHelpers.data(["error": value]) }
}

/// Reasons as a refusal carries them.
enum RefusedReasons {
    /// A code of a later version, so only the words of its group are there.
    static let unknown = #"{"code":"moon_too_close","group":"disk"}"#

    static func detail(_ causes: String...) throws -> [String: Any] {
        ["causes": try JSONSerialization.jsonObject(with: Data("[\(causes.joined(separator: ","))]".utf8))]
    }
}

extension TroubleNote {
    /// The first sentence of the reason, or nil where the page's own sentence stands.
    var reasonSaid: String? { trouble(languages: ["en"]).map { CauseText().string($0.first.says) } }
}

/// Draws a page with a reason on it and checks that no text is cut. A run with `TEST_RUNNER_MOCK_RENDER_DIR` keeps the pictures.
@MainActor
enum TroubleDrawing {
    nonisolated static let sizes: [UIContentSizeCategory] = [.large, .accessibilityExtraExtraExtraLarge]

    static func check(_ name: String, _ category: UIContentSizeCategory, shows sentences: [String],
                      page: @MainActor () async throws -> UIViewController) async throws {
        let folder = try TestRenders.folder("page-reasons")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: category == .large ? 874 : 2_400)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(page(), in: window)
            try await readTestProgress("\(name) doesn't show \(sentences)") {
                window.layoutIfNeeded()
                let drawn = UIKitComparison.visibleTexts(in: window)
                return sentences.allSatisfy { sentence in drawn.contains { $0.contains(sentence) } }
            }
            // The example in an empty field may end in "…" at the largest size. The reason may not.
            let cut = UIKitComparison.truncations(in: window).map(\.text).filter { text in sentences.contains { text.contains($0) } }
            #expect(cut.isEmpty, "\(name): \(cut)")
            if let folder {
                let file = "\(name)-\(style == .dark ? "dark" : "light")-\(category == .large ? "normal" : "largest")"
                if let picture = try? UIKitComparison.capture(window) {
                    try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(picture.png, named: file)
                }
            }
        }
    }
}
