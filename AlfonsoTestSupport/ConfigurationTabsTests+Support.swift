import Testing
import UIKit
@testable import Alfonso

/// A page shown in a test window, phone-sized by default. Lookups built on `visible` skip hidden tabs.
@MainActor
struct Hosted {
    let page: ConfigurationPage
    let navigation: UINavigationController
    let window: UIWindow
    private weak var previous: UIWindow?

    init(page: ConfigurationPage, size: CGSize = CGSize(width: 393, height: 852),
         category: UIContentSizeCategory = .large, style: UIUserInterfaceStyle = .light) async throws {
        self.page = page
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        navigation = UINavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        do { try await AppearanceProbe().show(navigation, in: window) }
        catch { close(); throw error }
    }

    func close() {
        window.isHidden = true
        previous?.makeKey()
    }

    func waitForPushedPage() async throws {
        try #require(await WatchTestSupport.eventually {
            guard let child = navigation.topViewController, child !== page else { return false }
            return child.viewIfLoaded?.window === window && navigation.transitionCoordinator == nil
        }, "The capability page did not finish appearing")
    }

    var all: [UIView] { ConfigurationModelTestsHelpers.descendants(page.view) }
    var strip: ConfigurationTabStrip? { all.compactMap { $0 as? ConfigurationTabStrip }.first }
    var labels: [String] { all.compactMap { ($0 as? UILabel)?.text } }

    /// Views outside hidden views, so a hidden tab's rows are left out.
    var visible: [UIView] {
        func walk(_ view: UIView) -> [UIView] { view.isHidden ? [] : [view] + view.subviews.flatMap(walk) }
        return walk(page.view)
    }

    var visibleLabels: [String] { visible.compactMap { ($0 as? UILabel)?.text } }
    func visibleLabel(_ text: String) -> UILabel? { visible.compactMap { $0 as? UILabel }.first { $0.text == text } }

    var tabTitles: [String] {
        guard let strip else { return [] }
        return ConfigurationModelTestsHelpers.descendants(strip).compactMap { $0 as? UIButton }.compactMap(\.accessibilityLabel)
    }

    func tab(_ title: String) -> UIButton? {
        strip.flatMap { ConfigurationModelTestsHelpers.descendants($0).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == title } }
    }

    func tap(_ title: String) throws {
        try ConfigurationModelTestsHelpers.tapTab(title, in: page)
        window.layoutIfNeeded()
    }

    func scroll(_ tab: String) -> UIScrollView? {
        all.compactMap { $0 as? UIScrollView }.first { $0.accessibilityIdentifier == "configuration-\(tab)" }
    }

    func inTabScroll(_ view: UIView) -> Bool {
        var next = view.superview
        while let current = next {
            if current.accessibilityIdentifier?.hasPrefix("configuration-") == true { return true }
            next = current.superview
        }
        return false
    }

    var headings: [String] {
        visible.compactMap { $0 as? UILabel }.filter { $0.accessibilityTraits.contains(.header) && inTabScroll($0) }
            .compactMap(\.accessibilityLabel)
    }

    func heading(_ label: String) -> UILabel? {
        visible.compactMap { $0 as? UILabel }.first { $0.accessibilityTraits.contains(.header) && $0.accessibilityLabel == label }
    }

    /// The titles of the rows on the shown tab, top to bottom, read from their check boxes.
    var rowTitles: [String] {
        visible.compactMap { $0 as? UIButton }.filter { ["On", "Off", "Locked"].contains($0.accessibilityValue ?? "") && inTabScroll($0) }
            .compactMap(\.accessibilityLabel)
    }

    func check(_ title: String) -> UIButton? {
        visible.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == title && ["On", "Off", "Locked"].contains($0.accessibilityValue ?? "") }
    }

    func openControl(_ title: String) -> UIControl? {
        visible.compactMap { $0 as? UIControl }.first { !($0 is UIButton) && $0.accessibilityLabel?.hasPrefix(title + ",") == true }
    }

    func frame(_ view: UIView) -> CGRect { view.convert(view.bounds, to: window) }
    func y(_ view: UIView) -> CGFloat { frame(view).minY }

    /// The label's text fits its frame: nothing is cut off or shortened.
    func expectWhole(_ label: UILabel, sourceLocation: SourceLocation = #_sourceLocation) {
        let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
        #expect(needed.height <= label.bounds.height + 0.5, "\(label.text ?? "") is cut off", sourceLocation: sourceLocation)
        if label.numberOfLines == 1 {
            #expect(label.intrinsicContentSize.width <= label.bounds.width + 0.5, "\(label.text ?? "") is shortened",
                    sourceLocation: sourceLocation)
        }
    }

    /// Every tab title is drawn in full and is either wholly inside the capsule or wholly outside it.
    func expectWholeTitles(sourceLocation: SourceLocation = #_sourceLocation) {
        guard let strip else { Issue.record("No tab item", sourceLocation: sourceLocation); return }
        let titles = ConfigurationModelTestsHelpers.descendants(strip).compactMap { $0 as? UILabel }
            .filter { ConfigurationTabsTestsHelpers.all.contains($0.text ?? "") }
        #expect(!titles.isEmpty, sourceLocation: sourceLocation)
        for title in titles {
            expectWhole(title, sourceLocation: sourceLocation)
            let box = title.convert(title.bounds, to: strip)
            let inside = strip.bounds.insetBy(dx: -0.5, dy: -0.5).contains(box)
            #expect(inside || !strip.bounds.intersects(box), "\(title.text ?? "") is cut by the capsule's edge",
                    sourceLocation: sourceLocation)
        }
    }
}
