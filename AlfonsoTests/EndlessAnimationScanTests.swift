import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Endless motion runs in Core Animation, never as a SwiftUI animation.
///
/// A SwiftUI `repeatForever` animation is driven from the app's main thread:
/// on every frame SwiftUI re-renders the hosting view it sits in. The pulsing
/// "working" dot on an agent's page did that for the whole page, about a fifth
/// of the main thread while an agent worked, even behind the chat, and
/// scrolling the chat stuttered. `PulseHalo` plays the same pulse as a Core
/// Animation animation, which the render server runs without the app.
@Suite struct EndlessAnimationScanTests {
    private static let constructors = [
        "CADisplayLink", "CABasicAnimation", "CAKeyframeAnimation", "CASpringAnimation", "CAAnimationGroup",
    ]
    private static let constructor = try! NSRegularExpression(
        pattern: #"\b(?:\#(constructors.joined(separator: "|")))\s*\("#)
    private static let binding = try! NSRegularExpression(
        pattern: #"\b(?:let|var)\s+(\w+)\s*(?::\s*[\w.]+)?\s*=\s*(?:QuartzCore\s*\.\s*)?\z"#)
    private static let commentsAndStrings = try! NSRegularExpression(
        pattern: #"/\*[\s\S]*?\*/|//[^\n]*|"""[\s\S]*?"""|"(?:\\.|[^"\\])*""#)

    @Test func noSwiftUIAnimationRepeatsForever() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains(".repeatForever(") { offenders.append(url.lastPathComponent) }
        }
        #expect(offenders.isEmpty, "Endless SwiftUI animations redraw their host every frame; use PulseHalo or a Core Animation animation: \(offenders)")
    }

    @Test func everyExplicitAnimationAndDisplayLinkOutsideTheStageUsesTheSharedCap() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso")
        let stage = root.appendingPathComponent("Avatar/AvatarStageRenderThread.swift")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        for case let url as URL in files where url.pathExtension == "swift" && url.path != stage.path {
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in Self.uncappedConstructors(in: text) {
                offenders.append("\(url.path.dropFirst(root.path.count + 1)):\(line)")
            }
        }
        #expect(offenders.isEmpty, "Set the new animation or display link's preferredFrameRateRange to AppFrameRate.standard: \(offenders.sorted())")
        let range = AppFrameRate.standard
        #expect(range.minimum == 60 && range.maximum == 60 && range.preferred == 60)
    }

    @Test func theCapScanRejectsAnUncappedConstructorAlongsideACappedOne() {
        for name in Self.constructors {
            let good = """
                let capped = \(name)(
                    target: handler, selector: #selector(handler.tick(_:)))
                capped.preferredFrameRateRange = AppFrameRate.standard
                """
            #expect(Self.uncappedConstructors(in: good).isEmpty)
            #expect(Self.uncappedConstructors(in: good + "\nlet uncapped = \(name)()") == [4])
            #expect(Self.uncappedConstructors(in: good.replacingOccurrences(of: "capped.preferred", with: "other.preferred")) == [1])
            #expect(Self.uncappedConstructors(in: good.replacingOccurrences(of: "AppFrameRate.standard", with: ".default")) == [1])
        }
        #expect(Self.uncappedConstructors(in: "// CADisplayLink(...)\nlet label = \"CAAnimationGroup()\"").isEmpty)
    }

    /// Require the cap immediately after construction so the scan can match it
    /// to the right object even when a file has several animations or reuses names.
    private static func uncappedConstructors(in source: String) -> [Int] {
        let fullRange = NSRange(source.startIndex..., in: source)
        guard constructor.firstMatch(in: source, range: fullRange) != nil else { return [] }
        var codeUnits = Array(source.utf16)
        for ignored in commentsAndStrings.matches(in: source, range: fullRange) {
            for index in ignored.range.location..<NSMaxRange(ignored.range) where codeUnits[index] != 10 {
                codeUnits[index] = 32
            }
        }
        let code = String(decoding: codeUnits, as: UTF16.self)
        let utf16Code = code as NSString
        return constructor.matches(in: code, range: fullRange).compactMap { call in
            let start = call.range.location
            let line = codeUnits[..<start].count(where: { $0 == 10 }) + 1
            guard let declaration = binding.firstMatch(in: code, range: NSRange(location: 0, length: start)) else {
                return line
            }
            let name = utf16Code.substring(with: declaration.range(at: 1))
            var end = NSMaxRange(call.range)
            var depth = 1
            while end < codeUnits.count && depth > 0 {
                if codeUnits[end] == 0x28 { depth += 1 }
                if codeUnits[end] == 0x29 { depth -= 1 }
                end += 1
            }
            let nextLine = utf16Code.substring(from: end).drop(while: \.isWhitespace).prefix { !$0.isNewline }
            let expected = "\(name).preferredFrameRateRange = AppFrameRate.standard"
            return depth == 0 && nextLine.trimmingCharacters(in: .whitespaces) == expected ? nil : line
        }
    }

    /// The halo pulses while it is in a window and motion is allowed, and
    /// shows nothing under Reduce Motion.
    @MainActor @Test func theHaloPulsesOnlyInAWindowAndWithMotion() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let halo = PulseHaloView(frame: CGRect(x: 0, y: 0, width: 8, height: 8))
        halo.configure(color: .systemOrange, alpha: 0.25, scale: 1.9, animates: true)
        #expect(halo.ring.animation(forKey: PulseHaloView.animationKey) == nil, "Nothing runs outside a window.")

        window.addSubview(halo)
        let pulse = try #require(halo.ring.animation(forKey: PulseHaloView.animationKey))
        #expect(pulse.repeatCount == .infinity)

        halo.configure(color: .systemOrange, alpha: 0.25, scale: 1.9, animates: false)
        #expect(halo.ring.animation(forKey: PulseHaloView.animationKey) == nil, "Reduce Motion stops the pulse.")
        halo.removeFromSuperview()
    }
}
