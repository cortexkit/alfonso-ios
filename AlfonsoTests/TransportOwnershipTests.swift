import Foundation
import Testing
@testable import Alfonso

/// The app consumes the SubcFed transport from the SDK package and never
/// carries its own copy of it.
///
/// Evidence about the transport is gathered in the SDK's own suite: which
/// hello fields negotiate, how frames are validated, what the Noise layer
/// refuses. That evidence travels to every build of this app only while the
/// app has no transport source of its own. A vendored or forked codec would
/// silently leave the SDK's pins behind, so the absence of transport
/// definitions in this repository is asserted here rather than assumed.
struct TransportOwnershipTests {
    /// Type names that define the wire transport. Any one of them appearing
    /// as a declaration in this repository means the transport has been copied.
    private static let transportDeclarations = [
        "FedHelloCodec", "FedFrameCodec", "FedFrame", "NoiseRecordSession",
        "SubcFedClient", "FedRelayCarrier", "FedRendezvousClient",
    ]

    private static let declarationMatchers = transportDeclarations.map { name in
        (name, try! NSRegularExpression(
            pattern: #"\b(actor|class|struct|enum|protocol)\s+"# + name + #"\b"#))
    }

    @Test func theAppDeclaresNoTransportTypes() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        var offenders: [String] = []
        for directory in ["Alfonso", "AlfonsoNotificationService"] {
            let files = try Self.swiftFiles(under: root.appendingPathComponent(directory))
            #expect(!files.isEmpty, "the scan reached no sources under \(directory)")
            for file in files {
                let source = try String(contentsOf: file, encoding: .utf8)
                for name in Self.declaredTransportTypes(in: source) {
                    offenders.append("\(file.lastPathComponent) declares \(name)")
                }
            }
        }
        #expect(offenders.isEmpty, "transport copied into the app: \(offenders)")
    }

    /// The matcher the scan above uses still catches a declaration. Without
    /// this, a pattern that drifted until it matched nothing would leave the
    /// scan green over a copied transport.
    @Test func theMatcherCatchesAPlantedTransportDeclaration() {
        for keyword in ["actor", "class", "struct", "enum", "protocol"] {
            #expect(Self.declaredTransportTypes(in: "\(keyword) FedFrame {") == ["FedFrame"],
                "a planted `\(keyword) FedFrame` was not caught")
        }
        #expect(Self.declaredTransportTypes(in: "final class  SubcFedClient: Sendable {")
            == ["SubcFedClient"])
        // Uses and longer names are not declarations of a transport type.
        #expect(Self.declaredTransportTypes(in: "let frame = FedFrame(bytes: data)").isEmpty)
        #expect(Self.declaredTransportTypes(in: "struct FedFrameView: View {").isEmpty)
    }

    /// The transport type names `source` declares.
    private static func declaredTransportTypes(in source: String) -> [String] {
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        return declarationMatchers.compactMap { name, matcher in
            matcher.firstMatch(in: source, range: range) == nil ? nil : name
        }
    }

    /// The SDK arrives as a path dependency on the sibling checkout; the shipped
    /// revision is therefore recorded only by the release ledger, never by a
    /// Package.resolved in this repository.
    @Test func theTransportIsAPathDependencyOnTheSDK() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let project = try String(
            contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8)
        #expect(project.contains("path: ../subconscious/clients/subc-client-swift"))
    }

    private static func swiftFiles(under directory: URL) throws -> [URL] {
        guard let walker = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        var files: [URL] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            files.append(url)
        }
        return files
    }
}
