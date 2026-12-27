import CryptoKit
import Foundation
import Testing
@testable import Alfonso

enum EngineFixtures {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/occipital-ffi-vectors")
    static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path))?
        .filter { $0.hasSuffix(".json") }.sorted() ?? []

    enum Failure: Error { case invalidVector(String) }

    struct Vector: Decodable {
        let entry: String
        let request: [String: OccipitalValue]
        let status: Int32
        let response: Response

        enum Response: Decodable {
            case text(String?)
            case steps([Vector])

            init(from decoder: any Decoder) throws {
                let value = try decoder.singleValueContainer()
                if value.decodeNil() { self = .text(nil) }
                else if let text = try? value.decode(String.self) { self = .text(text) }
                else { self = .steps(try value.decode([Vector].self)) }
            }
        }

        func string(_ key: String) throws -> String {
            guard case .string(let value) = request[key] else { throw Failure.invalidVector(key) }
            return value
        }

        func bytes(_ key: String) throws -> Data {
            guard let bytes = Data(base64Encoded: try string(key)) else { throw Failure.invalidVector(key) }
            return bytes
        }

        func step() throws -> OccipitalReplyStep {
            switch entry {
            case "occ_reply_chunk": return .chunk(try bytes("bytes"))
            case "occ_reply_finish": return .finish(tail: try bytes("tail"), records: try string("records_json"))
            case "occ_reply_event": return .event(try string("event_json"))
            case "occ_reply_measure":
                #expect(try string("metrics") == "fixed")
                return .measure(layout: try string("layout_json"))
            default: throw Failure.invalidVector(entry)
            }
        }

        func toolTemplate() throws -> OccipitalToolTemplateRequest {
            let context = try EngineFixtures.toolTemplateContext(try string("ctx_json"))
            let tool = try #require(context["tool"] as? [String: Any])
            let input = try #require(tool["input"] as? [String: Any])
            let view = try #require(tool["view"] as? [String: Any])
            let fields = try #require(tool["truncated_fields"] as? [String])
            #expect(context["catalog"] as? String == "1.1")
            #expect(try EngineFixtures.json(context["registry"] ?? NSNull()) == "{}")
            #expect(try EngineFixtures.json(context["references"] ?? NSNull()) == "{}")
            #expect(try EngineFixtures.json(context["handles"] ?? NSNull()) == "[]")
            #expect(try EngineFixtures.json(context["show_ui"] ?? NSNull())
                == #"{"data_columns":{},"data_format":null,"summary":"","title":""}"#)
            #expect(try EngineFixtures.json(input["schema"] ?? NSNull()) == "{}")
            #expect(try EngineFixtures.json(view["schema"] ?? NSNull()) == "{}")
            #expect(tool["truncated"] as? Bool == !fields.isEmpty)
            let profile: OccipitalToolTemplateProfile
            switch context["profile"] as? String {
            case "tool_row": profile = .row
            case "tool_page": profile = .page
            default: throw Failure.invalidVector("profile")
            }
            return OccipitalToolTemplateRequest(
                source: try bytes("src"), profile: profile,
                executionDialect: try #require(context["execution_dialect"] as? String),
                input: try EngineFixtures.json(input["value"] ?? NSNull()), truncatedFields: fields,
                view: try EngineFixtures.json(view["value"] ?? NSNull()),
                nowMs: 0, zone: "UTC", notice: context["notice"] as? Bool ?? false)
        }

        func operation() throws -> OccipitalRequest {
            switch entry {
            case "occ_template_evaluate": return .toolTemplate(try toolTemplate())
            case "occ_program_check": return .checkProgram(source: try bytes("src"), context: try string("ctx_json"))
            case "occ_measure_tree":
                #expect(try string("metrics") == "fixed")
                return .measureTree(tree: try string("tree_json"), layout: try string("layout_json"))
            case "occ_measure_block":
                #expect(try string("metrics") == "fixed")
                return .measureBlock(tree: try string("tree_json"), path: try string("path_json"), layout: try string("layout_json"))
            case "occ_reply_new":
                #expect(request["chat"] == .integer(0))
                #expect(request["app"] == .integer(1))
                guard case .steps(let steps) = response else { throw Failure.invalidVector(entry) }
                return .reply(stamp: try string("stamp_json"), layout: try string("layout_json"), steps: try steps.map { try $0.step() })
            default: throw Failure.invalidVector(entry)
            }
        }
    }

    /// The vectors record the raw context the library received. The app
    /// passes typed values to OccipitalKit, which builds that context itself,
    /// so the replay reads the values back out and requires every part the
    /// wrapper fixes to hold exactly the wrapper's value. The response bytes
    /// then prove that the app's request reproduces the recorded call.
    ///
    /// The recorded contexts carry no `host` block, and the wrapper always adds
    /// one with the time and time zone. A recording with a host block would
    /// fail here rather than be replayed with made-up values; the Bash row
    /// recordings draw nothing from the clock, so any time works for them.
    static func toolTemplateContext(_ text: String) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              Set(root.keys) == ["context"],
              let context = root["context"] as? [String: Any] else { throw Failure.invalidVector("ctx_json") }
        return context
    }

    static func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]), as: UTF8.self)
    }

    static func vector(_ name: String) throws -> Vector {
        try JSONDecoder().decode(Vector.self, from: Data(contentsOf: root.appendingPathComponent(name)))
    }
}

@Suite("Occipital engine", .serialized)
struct EngineTests {}

extension EngineTests {
@Suite("Occipital FFI vectors")
struct EngineVectorTests {
    @Test func committedBytesAreIntact() throws {
        let manifest = try Data(contentsOf: EngineFixtures.root.appendingPathComponent("SHA256SUMS"))
        #expect(hex(SHA256.hash(data: manifest)) == "cd1d518be1721a2bbe90481b15d67067820ac55ee6bc3a707882fed474f15398")
        var listed = Set<String>()
        for line in String(decoding: manifest, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            let name = String(try #require(parts.count == 2 ? parts[1] : nil)).trimmingCharacters(in: .whitespaces)
            let bytes = try Data(contentsOf: EngineFixtures.root.appendingPathComponent(name))
            #expect(hex(SHA256.hash(data: bytes)) == String(parts[0]), "\(name)")
            #expect(listed.insert(name).inserted)
        }
        #expect(EngineFixtures.names.count == 116)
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
