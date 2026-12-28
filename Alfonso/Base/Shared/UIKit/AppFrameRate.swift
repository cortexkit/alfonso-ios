import QuartzCore

package enum AppFrameRate {
    // CADisableMinimumFrameDurationOnPhone lifts the 60 Hz ceiling iPhone puts on an
    // app's own animations, so a short animation can follow a 120 Hz screen. Animations
    // that repeat without end, and display links that drive work every frame, pin
    // 60 Hz with this range to save power.
    package static let standard = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
}
