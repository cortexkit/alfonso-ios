import Foundation
import Testing
@testable import Alfonso

extension EngineTests {
    @Suite("Occipital boundary and models")
    struct EngineBoundaryTests {
        @Test @MainActor func startupDescriptorIsRetained() throws {
            let descriptor = try #require(PushAppDelegate.richUIVersion)
            #expect(descriptor.executionDialect == "1.0")
            #expect(descriptor.catalog.digest == "a6ea6f5d65a8e71f9794c1a19da76730fe3c83eb22387d3d2aeaa0d9fc440963")
            #expect(descriptor.catalog.layout == "1")
            let encoded = try JSONEncoder().encode(descriptor)
            #expect(try JSONDecoder().decode(OccipitalVersionDescriptor.self, from: encoded) == descriptor)
        }

        @Test @MainActor func toolCatalogAcceptsOnlyThePinnedWireDigest() throws {
            let digest = "91c70fc8da7937f8c1acfa4d7b41c0ac4a716fde3a224d14124b65bcaaedc0e1"
            let retired = "f144092fdccf4813f84f84f034356532bc6770e7ae63dce3bf0fc2f7600f20d3"
            let descriptor = try #require(PushAppDelegate.richUIVersion)
            let catalog = try #require(descriptor.toolCatalog)
            #expect(catalog.aliases.isEmpty)
            #expect(descriptor.acceptsToolDigest("sha256:\(digest)"))
            #expect(!descriptor.acceptsToolDigest("sha256:\(retired)"))
            #expect(!descriptor.acceptsToolDigest(digest))
            #expect(!descriptor.acceptsToolDigest(""))

            let withAlias = OccipitalVersionDescriptor(executionDialect: descriptor.executionDialect,
                catalog: descriptor.catalog, toolCatalog: .init(version: catalog.version, digest: catalog.digest,
                    layout: catalog.layout, aliases: [retired]))
            #expect(withAlias.acceptsToolDigest("sha256:\(digest)"))
            #expect(!withAlias.acceptsToolDigest("sha256:\(retired)"))
            let missingToolCatalog = OccipitalVersionDescriptor(executionDialect: descriptor.executionDialect,
                catalog: descriptor.catalog, toolCatalog: nil)
            #expect(!missingToolCatalog.acceptsToolDigest("sha256:\(digest)"))
        }

        @Test func pathBuiltInsEvaluateThroughTheEngineAfterATemplateError() async throws {
            let engine = OccipitalEngine.isolatedForTesting()
            let rejected = await engine.prepare(.toolTemplate(.init(
                source: Data("<NotACatalogComponent />".utf8), profile: .row, nowMs: 0, zone: "UTC")))
            #expect(rejected.calls.first?.status == .rejected)
            #expect(rejected.legacyReason == .library(.rejected))

            let source = """
            <ToolHeader icon="edit" title={FileName(input.path)} subtitle={Folder(input.path, 1)} />
            """
            let evaluated = await engine.prepare(.toolTemplate(.init(
                source: Data(source.utf8), profile: .row,
                input: #"{"path":"/workspace/Alfonso/RichUI/Engine.swift"}"#, nowMs: 0, zone: "UTC")))
            #expect(evaluated.legacyReason == nil)
            let json = try #require(evaluated.calls.first?.response.flatMap(RichJSON.parse))
            let header = try #require(json["tree"]?["k"]?.array?.first)
            #expect(header["c"]?.string == "ToolHeader")
            #expect(header["p"]?["title"]?.string == "Engine.swift")
            #expect(header["p"]?["subtitle"]?.string == "RichUI")
        }

        @Test func everyVectorTreeDecodesAndRoundTrips() throws {
            var trees = 0
            var revisions = 0
            func inspect(_ vector: EngineFixtures.Vector) throws {
                if case .string(let json) = vector.request["tree_json"] {
                    let tree = try JSONDecoder().decode(OccipitalTreeNode.self, from: Data(json.utf8))
                    #expect(tree.m == "root")
                    #expect(try JSONDecoder().decode(OccipitalTreeNode.self, from: JSONEncoder().encode(tree)) == tree)
                    trees += 1
                }
                switch vector.response {
                case .steps(let steps): try steps.forEach(inspect)
                case .text(let json):
                    if let json, vector.entry == "occ_reply_finish" || vector.entry == "occ_reply_event" || vector.entry == "occ_reply_chunk", json != "null" {
                        let revision = try JSONDecoder().decode(OccipitalRevision.self, from: Data(json.utf8))
                        #expect(try JSONDecoder().decode(OccipitalRevision.self, from: JSONEncoder().encode(revision)) == revision)
                        revisions += 1
                    }
                }
            }
            for name in EngineFixtures.names { try inspect(EngineFixtures.vector(name)) }
            #expect(trees == 26)
            #expect(revisions > 20)
        }

        @Test func libraryImportsAndStartupStayInsideTheFence() throws {
            let files = try swiftFiles(in: ["Alfonso", "AlfonsoNotificationService", "AlfonsoShare", "AlfonsoTests"])
            #expect(files.count > 100)
            let importPattern = #"(?m)^\s*(?:(?:@\w+|internal|public|private|fileprivate|package)\s+)*import\s+(?:(?:class|enum|struct|func|var|let|typealias|protocol)\s+)?Occipital(?:Kit|Core)\b"#
            #expect("@preconcurrency import OccipitalKit".range(of: importPattern, options: .regularExpression) != nil)
            #expect("import struct OccipitalKit.TextStyle".range(of: importPattern, options: .regularExpression) != nil)
            #expect("import Foundation".range(of: importPattern, options: .regularExpression) == nil)
            var imports = Set<String>()
            var versionCalls = 0
            for (file, text) in files {
                // The ground floor of the app keeps the same folders under one of its own.
                let path = file.replacingOccurrences(of: "Alfonso/Base/", with: "Alfonso/")
                if text.range(of: importPattern, options: .regularExpression) != nil {
                    imports.insert(path)
                    #expect(path.hasPrefix("Alfonso/RichUI/Engine/") || ["Alfonso/Push/PushAppDelegate.swift", "Alfonso/ChatList/ChatListFollower.swift"].contains(path), "\(path)")
                }
                if path.hasPrefix("Alfonso/") {
                    versionCalls += text.components(separatedBy: "Occipital.version()").count - 1
                }
            }
            #expect(imports.contains("Alfonso/RichUI/Engine/OccipitalWorker.swift"))
            #expect(imports.contains("Alfonso/Push/PushAppDelegate.swift"))
            #expect(versionCalls == 1)
            let startup = try String(contentsOf: EngineFixtures.repository.appendingPathComponent("Alfonso/Push/PushAppDelegate.swift"), encoding: .utf8)
            #expect(startup.contains("static let richUIVersion:"))
            #expect(startup.contains("_ = Self.richUIVersion"))
        }

        @Test func richUIHasNoNetworkClientsOrBundledVectors() throws {
            let files = try swiftFiles(in: ["Alfonso/RichUI"])
            #expect(!files.isEmpty)
            for (path, text) in files {
                for forbidden in ["URLSession", "WKWebView", "AsyncImage", "sd_setImage", "kf.setImage", "UIImage(contentsOfURL:"] {
                    #expect(!text.contains(forbidden), "\(path): \(forbidden)")
                }
            }
            let project = try String(contentsOf: EngineFixtures.repository.appendingPathComponent("project.yml"), encoding: .utf8)
            #expect(project.contains("- Fixtures/\(EngineFixtures.root.lastPathComponent)/**"))
            let targets = project.components(separatedBy: "\n  AlfonsoNotificationService:")
            #expect(targets.count == 2)
            #expect(targets[0].contains("- package: OccipitalKit"))
            #expect(!targets[1].contains("- package: OccipitalKit"))
        }

        private func swiftFiles(in folders: [String]) throws -> [(String, String)] {
            var files: [(String, String)] = []
            for folder in folders {
                let root = EngineFixtures.repository.appendingPathComponent(folder)
                let enumerator = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
                for case let url as URL in enumerator where url.pathExtension == "swift" {
                    let path = String(url.path.dropFirst(EngineFixtures.repository.path.count + 1))
                    files.append((path, try String(contentsOf: url, encoding: .utf8)))
                }
            }
            return files
        }
    }
}
