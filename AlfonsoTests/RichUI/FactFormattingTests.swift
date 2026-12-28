import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite("Shared fact formatting")
struct FactFormattingTests {
    @Test func aPageLabelDoesNotPreventTheLibraryFromFormattingTheValue() throws {
        let fields = try #require(RichJSON.parse(
            #"{"label":"Size","value":{"number":"2048"},"unit":"bytes","detail":"On disk"}"#))
        #expect(try FactFormatting.pageText(fields, title: "2 KiB") == "2 KiB")
        let repeated = try #require(RichJSON.parse(#"{"label":"Branch","value":"main"}"#))
        #expect(try FactFormatting.pageText(repeated, title: "main") == nil)
    }

    @Test func approximateNumberUsesSharedWording() throws {
        let result = try FactFormatting.format(
            #"{"label":"Removes","value":18200,"unit":"tokens","approx":true}"#)
        guard case .formatted(let fact) = result else {
            Issue.record("Number fact was refused")
            return
        }
        #expect(fact.label == "Removes")
        #expect(fact.text == "about 18k tokens")
        #expect(fact.tone == .neutral)
    }

    @Test func stateProgressUsesSharedWordingAndTone() throws {
        let result = try FactFormatting.format(
            #"{"label":"Code map","state":"building","progress":0.4}"#)
        guard case .formatted(let fact) = result else {
            Issue.record("State fact was refused")
            return
        }
        #expect(fact.label == "Code map")
        #expect(fact.text == "Building, 40%")
        #expect(fact.tone == .info)
    }

    @Test func refusalRetainsLabelAndErrorCode() throws {
        #expect(try FactFormatting.format(
            #"{"label":"Code map","state":"ready","tone":"danger"}"#)
            == .refused(label: "Code map", code: "fact_conflict"))
    }

    @Test func otherRefusalsPreserveCodesAndOptionalLabels() throws {
        #expect(try FactFormatting.format(#"{"label":"Code map","state":"building","progress":2}"#)
            == .refused(label: "Code map", code: "fact_range"))
        #expect(try FactFormatting.format(#"{}"#)
            == .refused(label: nil, code: "fact_malformed"))
    }

    @Test func unknownResponseToneIsNeutral() throws {
        let fact = try JSONDecoder().decode(RichFact.self, from: Data(
            #"{"label":"Size","text":"18,200 tokens","tone":"future-tone"}"#.utf8))
        #expect(fact.label == "Size")
        #expect(fact.text == "18,200 tokens")
        #expect(fact.tone == .neutral)
    }
}
