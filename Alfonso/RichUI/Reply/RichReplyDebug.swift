import Foundation

/// The debug-only switch that draws unstamped assistant replies as rich
/// rows on a simulator, standing in for the runner stamps that arrive
/// later with the Occipital read path.
///
/// Compiled out of Release: there the flag is a constant false, so no
/// Release build can ever treat an unstamped reply as rich. The settings
/// toggle that flips it lives inside `#if DEBUG` for the same reason.
enum RichReplyDebug {
#if DEBUG
    private static let key = "rich-ui-treats-unstamped-as-rich"

    /// Whether unstamped assistant replies draw as dialect 1.0 with an
    /// unknown network. Stored in defaults so it survives a relaunch
    /// while a reply's tags are being tried out.
    static var treatsUnstampedAsRich: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
#else
    static let treatsUnstampedAsRich = false
#endif
}
