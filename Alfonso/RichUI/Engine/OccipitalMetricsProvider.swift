import Foundation

enum OccipitalTextStyle: Int32, Sendable, CaseIterable {
    case body, subheadline, footnote, caption1, headline, title2, title3, mono, monoFootnote
    case serif, serifTitle3
}

/// Implementations own only worker-local text layout state. They must not call
/// the engine or library from a synchronous measurement callback.
protocol OccipitalMetricsProvider {
    func lineHeight(style: OccipitalTextStyle) -> Double
    func height(text: String, style: OccipitalTextStyle, width: Double, maxLines: Int?) -> Double
    func width(text: String, style: OccipitalTextStyle) -> Double
}

struct OccipitalMetricsFactory: Sendable {
    let id = UUID()
    let make: @Sendable () -> any OccipitalMetricsProvider
}
