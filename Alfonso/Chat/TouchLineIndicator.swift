#if DEBUG
import UIKit

/// Draws a thin magenta line across the screen at the height of the current
/// touch, so a screen recording shows where the finger is in every frame.
///
/// Measuring a drag from a recording needs the finger's position next to the
/// bar's and the keyboard's, and the simulator's recording does not show
/// touches. Debug builds only, and only with the `-show-touches` launch
/// argument; nothing about normal use changes.
@MainActor
final class TouchLineIndicator: NSObject, UIGestureRecognizerDelegate {
    static let launchArgument = "-show-touches"
    private static var installed: [ObjectIdentifier: TouchLineIndicator] = [:]

    private let overlay: UIWindow
    private let line = UIView()

    /// Installs one indicator per window when the launch argument asks for it.
    static func installIfRequested(in window: UIWindow) {
        guard ProcessInfo.processInfo.arguments.contains(launchArgument),
              let scene = window.windowScene,
              installed[ObjectIdentifier(window)] == nil
        else { return }
        let indicator = TouchLineIndicator(scene: scene)
        let recognizer = UILongPressGestureRecognizer(
            target: indicator, action: #selector(touchMoved(_:)))
        recognizer.minimumPressDuration = 0
        recognizer.allowableMovement = .greatestFiniteMagnitude
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = indicator
        window.addGestureRecognizer(recognizer)
        installed[ObjectIdentifier(window)] = indicator
    }

    private init(scene: UIWindowScene) {
        overlay = UIWindow(windowScene: scene)
        super.init()
        // Above the keyboard's own window, so the line stays visible when the
        // finger is over the bar or the keys.
        overlay.windowLevel = UIWindow.Level(rawValue: 20_000_000)
        overlay.isUserInteractionEnabled = false
        overlay.backgroundColor = .clear
        overlay.rootViewController = UIViewController()
        overlay.rootViewController?.view.backgroundColor = .clear
        overlay.isHidden = false
        line.backgroundColor = UIColor(red: 1, green: 0, blue: 1, alpha: 1)
        line.isHidden = true
        overlay.addSubview(line)
    }

    @objc private func touchMoved(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            let point = recognizer.location(in: overlay)
            line.frame = CGRect(x: 0, y: point.y - 1, width: overlay.bounds.width, height: 2)
            line.isHidden = false
        default:
            line.isHidden = true
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }
}
#endif
