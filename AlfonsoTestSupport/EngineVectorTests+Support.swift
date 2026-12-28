import CryptoKit
import Foundation
import Testing
@testable import Alfonso

enum EngineFixtures {
    static let root = TestFolders.fixtures
        .appendingPathComponent("occipital-ffi-vectors")
    static let repository = TestFolders.repository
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
