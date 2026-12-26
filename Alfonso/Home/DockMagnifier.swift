import Foundation

/// The dock's lens: how much each avatar grows by its distance from the
/// focus point, in item widths.
///
/// Pure arithmetic so layout can ask for any avatar's scale during a scroll
/// frame without the lens owning any state. The curve is a raised cosine —
/// full magnification at the focus falling smoothly to rest over `reach`
/// item widths — because a linear falloff reads as a cone and pops at its
/// edge, while the cosine's zero slope at both ends lets avatars enter and
/// leave the lens without a visible kink.
enum DockMagnifier {
    /// Magnification at the focus, chosen visually against the avatar strip.
    /// The focused creature drawn at this size must fit inside the dock's
    /// round lens.
    static let peakScale: CGFloat = 1.45
    /// How many item widths from the focus the lens reaches. The zoom stays
    /// inside the dock's round lens: a creature grows only once its centre is
    /// within 0.6 of an item width of the lens centre (31 points at the
    /// dock's 52-point items, inside the lens's 40-point radius), so the
    /// creatures in the thin band beside the lens keep their resting size.
    static let reach: CGFloat = 0.6

    static func scale(atDistance distance: CGFloat) -> CGFloat {
        let d = min(abs(distance), reach)
        let normalized = d / reach
        let lift = (peakScale - 1) * (0.5 + 0.5 * cos(normalized * .pi))
        return 1 + lift
    }

    /// Extra horizontal room the lens needs at a given scroll position so
    /// magnified neighbours do not overlap: each avatar is displaced outward
    /// by the accumulated growth of everything between it and the focus.
    ///
    /// The accumulation is the closed-form integral of the growth curve, not a
    /// per-neighbour sum: a sum's term count changes discretely as an avatar's
    /// distance crosses each neighbour boundary, which teleported avatars
    /// sideways by a whole term mid-scroll (measured at ~40px per frame on a
    /// slow drag). The integral is continuous in the distance, so displacement
    /// moves exactly as smoothly as the finger does.
    static func displacement(atDistance distance: CGFloat, itemWidth: CGFloat) -> CGFloat {
        guard distance != 0 else { return 0 }
        let d = min(abs(distance), reach)
        let growth = peakScale - 1
        // Integral of growth * (0.5 + 0.5*cos(pi*t/reach)) dt from 0 to d.
        let accumulated = growth * (0.5 * d + reach / (2 * .pi) * sin(d * .pi / reach))
        return (distance > 0 ? accumulated : -accumulated) * itemWidth
    }
}
