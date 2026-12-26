import Foundation
import OccipitalKit

/// A fact's shared wording, with the library's tone mapped to the phone palette.
struct RichFact: Decodable, Equatable, Sendable {
    let label: String
    let text: String
    let tone: RichTone

    private enum CodingKeys: String, CodingKey { case label, text, tone }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        label = try values.decode(String.self, forKey: .label)
        text = try values.decode(String.self, forKey: .text)
        tone = RichTone(rawValue: try values.decode(String.self, forKey: .tone)) ?? .neutral
    }
}

/// Keeps fact wording in the shared library; callers decide how to draw refusals.
enum FactFormatting {
    enum Result: Equatable, Sendable {
        case formatted(RichFact)
        case refused(label: String?, code: String)
    }

    static func format(_ json: String) throws -> Result {
        let bytes = Data(try response(for: json).utf8)
        let decoder = JSONDecoder()
        if let refusal = try? decoder.decode(Refusal.self, from: bytes) {
            // Refusal responses omit the label. Retain the supplied label so a
            // caller can pair it with a neutral placeholder instead of a value.
            let label = try? decoder.decode(Label.self, from: Data(json.utf8))
            return .refused(label: label?.label, code: refusal.error)
        }
        return .formatted(try decoder.decode(RichFact.self, from: bytes))
    }

    /// Preserves the library's response bytes for replaying its recorded calls.
    static func response(for json: String) throws -> String {
        try Occipital.formatFact(json)
    }

    /// Page facts accept text and lists as well as numbers. The shared formatter
    /// also decides whether the title already tells the reader the same thing.
    static func pageText(_ fields: RichJSON, title: String?) throws -> String? {
        // The label belongs to the view, not to the value formatter. The
        // library rejects the entire fact on an unexpected member.
        let valueFields = (fields.members ?? []).filter { ["value", "unit", "detail"].contains($0.key) }
        var request: [(key: String, value: RichJSON)] = [("fact", .object(valueFields))]
        if let title { request.append(("title", .string(title))) }
        let response = try pageResponse(for: ToolRowPreparer.json(.object(request)))
        return RichJSON.parse(response)?["text"]?.string
    }

    static func pageResponse(for json: String) throws -> String {
        try Occipital.formatPageFact(json)
    }

    #if DEBUG
    static func scheduleResponse(for json: String, shiftMinutes: Int32) throws -> String {
        try Occipital.formatSchedule(json, shiftMinutes: shiftMinutes)
    }
    #endif

    private struct Refusal: Decodable { let error: String }
    private struct Label: Decodable { let label: String? }
}
