import Foundation

package enum OccipitalTextStyle: Int32, Sendable, CaseIterable {
    case body, subheadline, footnote, caption1, headline, title2, title3, mono, monoFootnote
    case serif, serifTitle3
}

/// Implementations own only worker-local text layout state. They must not call
/// the engine or library from a synchronous measurement callback.
package protocol OccipitalMetricsProvider {
    func lineHeight(style: OccipitalTextStyle) -> Double
    func height(text: String, style: OccipitalTextStyle, width: Double, maxLines: Int?) -> Double
    func width(text: String, style: OccipitalTextStyle) -> Double
}

package struct OccipitalMetricsFactory: Sendable {
    package let id = UUID()
    package let make: @Sendable () -> any OccipitalMetricsProvider

    package init(make: @escaping @Sendable () -> any OccipitalMetricsProvider) {
        self.make = make
    }
}
