import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// SwiftUI resolves `navigationDestination` BY TYPE, and a registration is not
/// reachable from a unit test: it exists only inside a view body, evaluated by
/// SwiftUI. So the defect this guards — two destinations in one stack claiming
/// the same type, the outer one silently swallowing the inner one's values —
/// cannot be caught by testing any value or model.
///
/// It reads the source instead. That is unusual, and justified by the fact that
/// this bug shipped: tapping a campaign pushed a consult id into an agent
/// lookup, which reported the alfonso did not exist. A wrong destination is not
/// a crash, so nothing else catches it either.
struct NavigationRegistrationTests {

    /// No view may register a destination for a bare `String`.
    ///
    /// String is what a push reaches for when it carries only an id, which makes
    /// it the type several destinations claim at once. Every id-carrying route
    /// in this app has its own type in Navigation/Routes.swift.
    @Test func noViewRegistersABareStringDestination() throws {
        let offenders = try appSourceFiles()
            .filter { Self.registersBareString(try String(contentsOf: $0, encoding: .utf8)) }
            .map(\.lastPathComponent)

        #expect(offenders.isEmpty, """
            these register a destination for a bare String, which collides with \
            any other String registration in the same stack: \(offenders.joined(separator: ", "))
            """)
    }

    /// The matcher the scan above uses still catches a bare String
    /// registration, however it is spaced. A literal match missed
    /// `navigationDestination(for:String.self)`; this pins that it no longer
    /// can, and that a typed route is never mistaken for one.
    @Test func theMatcherCatchesAPlantedBareStringRegistration() {
        #expect(Self.registersBareString(".navigationDestination(for: String.self) { id in"))
        #expect(Self.registersBareString(".navigationDestination(for:String.self) { id in"))
        #expect(Self.registersBareString(".navigationDestination( for : String.self ) { id in"))
        #expect(!Self.registersBareString(".navigationDestination(for: AskRoute.self) { route in"))
        #expect(!Self.registersBareString(".navigationDestination(for: Substring.self) { s in"))
    }

    /// Whether `source` registers a destination for a bare `String`.
    private static func registersBareString(_ source: String) -> Bool {
        source.range(
            of: #"navigationDestination\s*\(\s*for\s*:\s*String\.self"#,
            options: .regularExpression) != nil
    }

    /// The scan must actually be looking at the app. A path that silently
    /// resolves to nothing would make the check above pass forever without
    /// reading a single line — the failure mode this whole file exists to avoid.
    @Test func theScanReachesTheAppSources() throws {
        let files = try appSourceFiles()
        #expect(files.count > 20, "expected the app's sources, found \(files.count) files")

        let names = Set(files.map(\.lastPathComponent))
        #expect(names.contains("RoomsListView.swift"))
        #expect(names.contains("RootViewController.swift"))

        // The pairing views open typed routes instead of registering SwiftUI destinations.
        // Read both native route uses to prove the scan still reaches the destination sources.
        for (filename, route) in [("PairComputerView.swift", "PairingRoute"), ("ComputersPage.swift", "AddComputerRoute")] {
            let file = try #require(files.first { $0.lastPathComponent == filename })
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(source.contains("open(_ route: \(route))"))
        }
    }

    /// Swift sources under the app target, located relative to this test file so
    /// the scan does not depend on a working directory or a bundled resource.
    private func appSourceFiles() throws -> [URL] {
        let testFile = TestFolders.tests.appendingPathComponent("NavigationRegistrationTests.swift")
        let appDirectory = testFile
            .deletingLastPathComponent()   // AlfonsoTests
            .deletingLastPathComponent()   // repository root
            .appendingPathComponent("Alfonso")

        guard let walker = FileManager.default.enumerator(
            at: appDirectory, includingPropertiesForKeys: nil) else { return [] }

        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }
}
