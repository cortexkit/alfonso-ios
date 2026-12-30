import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite("Occipital engine", .serialized)
struct EngineTests {}

extension EngineTests {
@Suite("Occipital FFI vectors")
struct EngineVectorTests {
    @Test func committedBytesAreIntact() throws {
        let manifest = try Data(contentsOf: EngineFixtures.root.appendingPathComponent("SHA256SUMS"))
        #expect(hex(SHA256.hash(data: manifest)) == "a7c5f1512699a598b8deafee1d7bfec62d14808792d9d51c67eee161dda19859")
        var listed = Set<String>()
        for line in String(decoding: manifest, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            let name = String(try #require(parts.count == 2 ? parts[1] : nil)).trimmingCharacters(in: .whitespaces)
            let bytes = try Data(contentsOf: EngineFixtures.root.appendingPathComponent(name))
            #expect(hex(SHA256.hash(data: bytes)) == String(parts[0]), "\(name)")
            #expect(listed.insert(name).inserted)
        }
        #expect(EngineFixtures.names.count == 120)
        #expect(listed == Set(EngineFixtures.names + ["README.md"]))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: EngineFixtures.root.path)) == listed.union(["SHA256SUMS"]))
    }

    @Test(arguments: EngineFixtures.names)
    func replayEveryEntry(_ name: String) async throws {
        let vector = try EngineFixtures.vector(name)
        if vector.entry.hasPrefix("occ_chat_") {
            #expect(vector.status == 0)
            guard case .text(let expected?) = vector.response else { throw EngineFixtures.Failure.invalidVector(name) }
            let actual: String
            switch vector.entry {
            case "occ_chat_levels":
                #expect(vector.request.isEmpty)
                actual = try OccipitalChatRules.levels()
            case "occ_chat_call_words":
                actual = try OccipitalChatRules.words(vector.string("request_json"))
            case "occ_chat_moving_line":
                actual = try OccipitalChatRules.movingLine(vector.string("words_json"))
            default: throw EngineFixtures.Failure.invalidVector(vector.entry)
            }
            #expect(Data(actual.utf8) == Data(expected.utf8), "\(name)")
            return
        }
        if vector.entry == "occ_call_view" {
            #expect(vector.status == 0)
            guard case .text(let expected?) = vector.response else { throw EngineFixtures.Failure.invalidVector(name) }
            let actual = try #require(await CallViewReader.shared.shown(vector.string("call_json")))
            #expect(Data(actual.utf8) == Data(expected.utf8), "\(name)")
            return
        }
        if vector.entry == "occ_format_page_fact" {
            #expect(vector.status == 0)
            guard case .text(let expected?) = vector.response else { throw EngineFixtures.Failure.invalidVector(name) }
            let actual = try FactFormatting.pageResponse(for: vector.string("request_json"))
            #expect(Data(actual.utf8) == Data(expected.utf8), "\(name)")
            return
        }
        if vector.entry == "occ_format_fact" {
            #expect(vector.status == 0)
            guard case .text(let expected) = vector.response else { throw EngineFixtures.Failure.invalidVector(name) }
            let actual = try FactFormatting.response(for: vector.string("fact_json"))
            #expect(Data(actual.utf8) == expected.map { Data($0.utf8) })
            return
        }
        if vector.entry == "occ_format_schedule" {
            #expect(vector.status == 0)
            guard case .text(let expected) = vector.response,
                  case .integer(let shift) = vector.request["shift_minutes"],
                  let minutes = Int32(exactly: shift) else { throw EngineFixtures.Failure.invalidVector(name) }
            let actual = try FactFormatting.scheduleResponse(for: vector.string("schedule_json"), shiftMinutes: minutes)
            #expect(Data(actual.utf8) == expected.map { Data($0.utf8) })
            return
        }
        if vector.entry == "occ_text_references" {
            #expect(vector.status == 0)
            guard case .text(let expected) = vector.response else { throw EngineFixtures.Failure.invalidVector(name) }
            let actual = try OccipitalReferenceResolver.references(
                in: String(decoding: vector.bytes("text"), as: UTF8.self), project: vector.string("project_json"))
            #expect(Data(actual.utf8) == expected.map { Data($0.utf8) })
            return
        }
        // The app calls the library's version once, at startup, outside the
        // engine; compare that call's own text with the recording.
        if vector.entry == "occ_version" {
            #expect(vector.request.isEmpty)
            #expect(vector.status == 0)
            guard case .text(let expected) = vector.response else { throw EngineFixtures.Failure.invalidVector(name) }
            let version = try #require(expected)
            let bytes = Data(version.utf8)
            let descriptor = try JSONDecoder().decode(OccipitalVersionDescriptor.self, from: bytes)
            #expect(descriptor.executionDialect == "1.0")
            let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let toolCatalog = try #require(object["toolCatalog"] as? [String: Any])
            #expect(toolCatalog["aliases"] == nil)
            let catalog = try #require(descriptor.toolCatalog)
            #expect(catalog.aliases.isEmpty)
            let actual = await MainActor.run { PushAppDelegate.richUIVersionText }
            #expect(actual.map { Data($0.utf8) } == expected.map { Data($0.utf8) })
            return
        }
        if vector.entry == "occ_measure_blocks" {
            #expect(try vector.string("metrics") == "fixed")
            guard case .text(let expected) = vector.response else { throw EngineFixtures.Failure.invalidVector(name) }
            let actual = try OccipitalWorker.replayBatchMeasurement(
                tree: vector.string("tree_json"), paths: vector.string("paths_json"), layout: vector.string("layout_json"))
            #expect(actual.status.rawValue == vector.status)
            #expect(actual.response.map { Data($0.utf8) } == expected.map { Data($0.utf8) })
            return
        }
        let request = try vector.operation()
        // The recordings use line height and text height 20, with text width
        // equal to the UTF-8 byte count. App startup installs TextKit on the
        // shared engine; other suites restore fixed metrics afterwards.
        // An owned engine avoids relying on that order and
        // leaves the shared metrics unchanged.
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.setMetricsProvider { OccipitalFixedMetrics() }
        let result: OccipitalExecution
        var expected: [OccipitalCall]
        if case .steps(let steps) = vector.response {
            guard case .ready(let scope) = await engine.openChat() else {
                Issue.record("Could not open chat for \(name)")
                return
            }
            result = await engine.prepare(request, in: scope)
            await engine.closeChat(scope)
            expected = [OccipitalCall(status: try #require(OccipitalStatus(rawValue: vector.status)), response: nil)]
            for step in steps {
                guard case .text(let response) = step.response else { throw EngineFixtures.Failure.invalidVector(step.entry) }
                expected.append(OccipitalCall(status: try #require(OccipitalStatus(rawValue: step.status)), response: response))
            }
        } else {
            result = await engine.prepare(request)
            guard case .text(let response) = vector.response else { throw EngineFixtures.Failure.invalidVector(name) }
            expected = [OccipitalCall(status: try #require(OccipitalStatus(rawValue: vector.status)), response: response)]
        }
        #expect(result.calls.count == expected.count, "\(name): \(String(describing: result.legacyReason))")
        for (index, pair) in zip(result.calls, expected).enumerated() {
            #expect(pair.0.status == pair.1.status, "\(name) call \(index)")
            #expect(pair.0.response.map { Data($0.utf8) } == pair.1.response.map { Data($0.utf8) },
                    "\(name) call \(index)\nactual: \(pair.0.response ?? "nil")\nexpected: \(pair.1.response ?? "nil")")
        }
    }

    private func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
}
