import Foundation
import Testing
@testable import Alfonso

/// Keeps the app's fed operation vocabulary useful as a source artifact.
///
/// These checks deliberately read the app sources instead of exercising a fixture:
/// a fixture can prove that a chosen string is accepted, but it cannot prove that
/// every production call uses the vocabulary or that a new literal did not bypass it.
struct FedOperationVocabularyTests {
    @Test func everyFedOperationIsReferencedByACallOrAvailabilityGuard() throws {
        let references = try Self.references(in: appSourceFiles().filter { $0.lastPathComponent != "FedOperations.swift" })
        for operation in FedOperation.allCases {
            #expect(
                references[String(describing: operation), default: 0] > 0,
                "\(operation.rawValue) has no call or availability-guard reference")
        }
    }

    /// How often the files write `FedOperation.<case>.rawValue`, by case. One
    /// pass over the sources: a search of all of them for each of the
    /// operations took half a minute.
    static func references(in files: [URL]) throws -> [String: Int] {
        let pattern = try NSRegularExpression(pattern: #"FedOperation\.(\w+)\.rawValue"#)
        var found: [String: Int] = [:]
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("FedOperation.") else { continue }
            let text = source as NSString
            for match in pattern.matches(in: source, range: NSRange(location: 0, length: text.length)) {
                found[text.substring(with: match.range(at: 1)), default: 0] += 1
            }
        }
        return found
    }

    @Test func noFedCallOrAvailabilityGuardPassesAStringLiteral() throws {
        var offenders: [String] = []
        for file in try appSourceFiles() {
            let source = try String(contentsOf: file, encoding: .utf8)
            for literal in try Self.literalOperationCalls(in: source) {
                offenders.append("\(file.lastPathComponent): \(literal)")
            }
        }

        #expect(
            offenders.isEmpty,
            "fed operation literals bypass the vocabulary: \(offenders.joined(separator: "; "))")
    }

    /// The matcher the literal scan uses still catches a literal. Without this,
    /// a pattern that drifted until it matched nothing would leave the scan
    /// green over calls that bypass the vocabulary.
    @Test func theMatcherCatchesAPlantedLiteral() throws {
        #expect(try Self.literalOperationCalls(in: #"client.call(method: "ask.get", params: [:])"#).count == 1)
        #expect(try Self.literalOperationCalls(in: #"try await callValue( method:"board.state" )"#).count == 1)
        #expect(try Self.literalOperationCalls(in: #"await client.isOperationAvailable("rooms.ack")"#).count == 1)
        #expect(try Self.literalOperationCalls(in: #"try await client.watch(method: "agent.where_watch", params: [:])"#).count == 1)
        // The vocabulary's own spelling is not a literal.
        #expect(try Self.literalOperationCalls(
            in: "client.call(method: FedOperation.askGet.rawValue, params: [:])").isEmpty)
        #expect(try Self.literalOperationCalls(
            in: "client.isOperationAvailable(FedOperation.roomsAck.rawValue)").isEmpty)
    }

    /// Fed calls and availability checks in `source` that name their operation
    /// with a string literal.
    private static func literalOperationCalls(in source: String) throws -> [String] {
        let callPattern = #"\b(?:call|callValue|callJSON|observeCallValue|roomsCallValue|boardCallValue|watch)\s*\(\s*method\s*:\s*"[^"]*""#
        let availabilityPattern = #"\bisOperationAvailable\s*\(\s*"[^"]*""#
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        return try [callPattern, availabilityPattern].flatMap { pattern in
            try NSRegularExpression(pattern: pattern).matches(in: source, range: range)
                .compactMap { Range($0.range, in: source).map { String(source[$0]) } }
        }
    }

    /// A source scan that resolves to an empty directory would make every absence
    /// assertion pass without inspecting a production file.
    @Test func theScanReachesTheAppFedSources() throws {
        let files = try appSourceFiles()
        #expect(files.count > 20, "expected the app's sources, found \(files.count) files")

        let names = Set(files.map(\.lastPathComponent))
        #expect(names.contains("FedOperations.swift"))
        #expect(names.contains("FedManagementClient.swift"))

        let source = try files.map { try String(contentsOf: $0, encoding: .utf8) }
            .joined(separator: "\n")
        #expect(source.contains("actor FedManagementClient"))
        #expect(source.contains("enum FedOperation"))
    }

    /// Swift sources under the app target, located relative to this test file so
    /// the scan does not depend on a working directory or a bundled resource.
    private func appSourceFiles() throws -> [URL] {
        let testFile = URL(fileURLWithPath: #filePath)
        let appDirectory = testFile
            .deletingLastPathComponent()   // AlfonsoTests
            .deletingLastPathComponent()   // repository root
            .appendingPathComponent("Alfonso")

        guard let walker = FileManager.default.enumerator(
            at: appDirectory, includingPropertiesForKeys: nil) else { return [] }

        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }
}
