import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite struct ConfigurationAutonomyTests {
    private typealias Samples = ConfigurationSamples
    private typealias Wire = ConfigurationWire
    private static let folder = "agent-configuration-v1.13"
    private static let readLevels: [String: Double] = [
        "autonomy_zero": 0, "autonomy_04": 0.4, "autonomy_0372": 0.372, "autonomy_09": 0.9, "autonomy_one": 1,
    ]
    private static let previews: Set<String> = [
        "catalog_persona_catalog_unavailable", "catalog_persona_checked_served", "catalog_persona_optional_served",
        "persona_defaults", "private_persona_configuration",
    ]
    private static let writeLevels: [String: Double] = [
        "autonomy_set_zero": 0, "autonomy_set_04": 0.4, "autonomy_set_0372": 0.372, "autonomy_set_09": 0.9,
        "autonomy_set_one": 1, "autonomy_replay": 0, "autonomy_stale": 0.9,
    ]

    @Test func theTaggedSamplesMatchTheirSums() throws {
        let manifest = try Samples.data("\(Self.folder)/SHA256SUMS")
        #expect(Self.digest(manifest) == "a46c119181f5569f69d00c814a83b8b9752d90ca99752af7f363745c4ab4d9d3")
        #expect(Self.digest(try Samples.data("\(Self.folder)/README.md"))
                == "97dce0091e437bea12968bcb1caf82d547648a9d584b32284fdf43d0e6666820")
        let samples = try Samples.data("\(Self.folder)/samples.json")
        #expect(String(decoding: manifest, as: UTF8.self) == "\(Self.digest(samples))  samples.json\n")
    }

    @Test func replayEveryRecordedConfigurationCase() throws {
        let samples = try Samples.dictionary("\(Self.folder)/samples.json")
        var counts: [FedOperation: Int] = [:]
        for (name, value) in samples.sorted(by: { $0.key < $1.key }) {
            let entry = try #require(value as? [String: Any], "\(name)")
            let request = try #require(entry["request"] as? [String: Any], "\(name)")
            let method = try #require(request["method"] as? String, "\(name)")
            let op = try #require(FedOperation(rawValue: method), "\(name)")
            let reply = try #require(entry["reply"] as? [String: Any], "\(name)")
            counts[op, default: 0] += 1
            if op == .agentConfigure {
                try replayAutonomyChange(name, request: request)
            }
            if let code = reply["code"] as? String {
                do {
                    _ = try Samples.reply(reply, op)
                    Issue.record("Decoded refusal \(name) as success")
                } catch {
                    #expect(error.managementCode == code, "\(name)")
                }
                continue
            }
            switch op {
            case .agentConfiguration:
                let snapshot: Wire.Snapshot = try ConfigurationClient.decode(Samples.reply(reply, op))
                #expect(!snapshot.persona.id.isEmpty, "\(name)")
                #expect(snapshot.autonomyLevel == Self.readLevels[name], "\(name)")
                #expect(snapshot.supportsAutonomyLevel == (Self.previews.contains(name) ? nil : true), "\(name)")
            case .agentConfigure:
                let revision: Wire.Revision = try ConfigurationClient.decode(Samples.reply(reply, op))
                let result = try #require(reply["result"] as? [String: Any], "\(name)")
                #expect(revision.revision == result["revision"] as? Int, "\(name)")
            case .agentHire:
                let hire: HiringWire.Reply = try ConfigurationClient.decode(Samples.reply(reply, op))
                if name == "hire_refused_before_relay" {
                    #expect(hire.state == "refused" && hire.code == "item_locked", "\(name)")
                } else {
                    #expect(hire.state == "started" && hire.agentId == "agent_00000003", "\(name)")
                }
            case .agentConfigurationWatch:
                #expect(Set(reply.keys) == ["initial", "changed"])
                for hint in reply.values {
                    let decoded: Wire.WatchHint = try ConfigurationClient.decode(JSONSerialization.data(withJSONObject: hint))
                    #expect(decoded.agentId == "agent_00000002")
                }
            default:
                Issue.record("No decoder for \(name) (\(method))")
            }
        }
        #expect(counts == [.agentConfiguration: 35, .agentConfigure: 36, .agentHire: 3, .agentConfigurationWatch: 1])
    }

    @Test(arguments: ["-0.01", "1.01", "1e400", "\"NaN\"", "\"Infinity\"", "\"0.4\"", "true", "null"])
    func invalidAutonomyDoesNotDiscardTheSnapshot(_ literal: String) throws {
        let body = Data("""
        {"revision":17,"persona":{"id":"persona"},"capabilities":[],"flows":[],"skills":[],
         "autonomyLevel":\(literal),"supportsAutonomyLevel":true}
        """.utf8)
        let snapshot: Wire.Snapshot = try ConfigurationClient.decode(body)
        #expect(snapshot.revision == 17 && snapshot.persona.id == "persona")
        #expect(snapshot.supportsAutonomyLevel == true)
        #expect(snapshot.autonomyLevel == nil)
    }

    @Test(arguments: [Bool?.none, false])
    func aLevelDoesNotImplySupport(_ support: Bool?) throws {
        var result: [String: Any] = ["revision": 17, "persona": ["id": "persona"], "capabilities": [],
                                     "flows": [], "skills": [], "autonomyLevel": 0.4]
        if let support { result["supportsAutonomyLevel"] = support }
        let snapshot: Wire.Snapshot = try ConfigurationClient.decode(Samples.reply(["result": result], .agentConfiguration))
        #expect(snapshot.autonomyLevel == 0.4)
        #expect(snapshot.supportsAutonomyLevel == support)
    }

    @Test func fractionalLevelsStayExactInTheWireJSON() throws {
        let cases: [(Double, String)] = [(0.4, "0.4"), (0.372, "0.372")]
        for (level, decimal) in cases {
            let encoded = try FedJSONObject.snapshot(Wire.Change.autonomyParams(level: level)).jsonData()
            let json = String(decoding: encoded, as: UTF8.self)
            let token = NSRegularExpression.escapedPattern(for: decimal)
            #expect(json.range(of: #""level"\s*:\s*"# + token + #"(?=\s*[,}])"#, options: .regularExpression) != nil,
                    "\(json)")
        }
    }

    private func replayAutonomyChange(_ name: String, request: [String: Any]) throws {
        let params = try #require(request["params"] as? [String: Any], "\(name)")
        let changes = try #require(params["changes"] as? [[String: Any]], "\(name)")
        let autonomy = changes.filter { $0["kind"] as? String == "autonomy" }
        let level = Self.writeLevels[name]
        guard name == "autonomy_clear" || level != nil else {
            #expect(autonomy.isEmpty, "\(name)")
            return
        }
        try #require(autonomy.count == 1, "\(name)")
        let encoded = try FedJSONObject.snapshot(Wire.Change.autonomyParams(level: level)).jsonData()
        let change = try #require(JSONSerialization.jsonObject(with: encoded) as? NSDictionary, "\(name)")
        #expect(change == NSDictionary(dictionary: autonomy[0]), "\(name)")
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
