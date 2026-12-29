import UIKit

/// The app's one window. It carries the notice that this version of the app
/// is too old, because only the window's own subviews can stay above the
/// sheets and full-screen pages UIKit adds to it.
///
/// It also carries the demo's line. That one belongs to the pages, so it has
/// its room above each one that fills the window, and sheets lie over it.
final class AppWindow: UIWindow {
    enum TooOldNotice { case bar, screen }

    /// The detents a sheet asked for, and the shortened ones it has instead.
    private final class SheetRoom {
        let asked: [UISheetPresentationController.Detent]
        let given: [UISheetPresentationController.Detent]
        /// The strip's height when UIKit last worked the detents out.
        var stripHeight: CGFloat = 0

        init(asked: [UISheetPresentationController.Detent], given: [UISheetPresentationController.Detent]) {
            self.asked = asked
            self.given = given
        }
    }

    var onUpdate: () -> Void = { Task { await AppUpdateLink.open() } }
    /// Tests listen here instead of to VoiceOver.
    var postAccessibility: (UIAccessibility.Notification, Any?) -> Void = { UIAccessibility.post(notification: $0, argument: $1) }
    private var bar: AppTooOldBar?
    private var noticeScreen: AppTooOldScreen?
    private var wasAnnounced = false
    private let sheetRooms = NSMapTable<UISheetPresentationController, SheetRoom>.weakToStrongObjects()
    /// The room each page has given up so far.
    private let reserved = NSMapTable<UIViewController, NSNumber>.weakToStrongObjects()
    private var demoBar: DemoBar?
    /// How far the strips reach below the status bar, and so how much room
    /// the page gives up at its top.
    private(set) var stripHeight: CGFloat = 0
    /// The same for a sheet. Only the notice covers that, so without one it
    /// gives up nothing.
    private var heightOverSheets: CGFloat { bar == nil ? 0 : stripHeight }

    /// How the person leaves the demo. While there is a way, its line is there.
    var onLeaveDemo: (() -> Void)? {
        didSet {
            demoBar?.removeFromSuperview()
            demoBar = nil
            if onLeaveDemo != nil {
                let made = DemoBar { [weak self] in self?.onLeaveDemo?() }
                demoBar = made
                addSubview(made)
            }
            placeNotice()
            makeRoom()
        }
    }

    var tooOldNotice: TooOldNotice? {
        didSet {
            guard tooOldNotice != oldValue else { return }
            showNotice()
        }
    }

    private func showNotice() {
        let leaving: UIView?
        let arriving: UIView?
        switch tooOldNotice {
        case .bar:
            leaving = noticeScreen
            noticeScreen = nil
            let made = AppTooOldBar { [weak self] in self?.onUpdate() }
            bar = made
            arriving = made
        case .screen:
            // The keyboard has a window of its own, above this one.
            endEditing(true)
            leaving = bar
            bar = nil
            let made = AppTooOldScreen { [weak self] in self?.onUpdate() }
            noticeScreen = made
            arriving = made
        case nil:
            leaving = bar ?? noticeScreen
            bar = nil
            noticeScreen = nil
            arriving = nil
        }
        if let arriving {
            arriving.alpha = 0
            addSubview(arriving)
        }
        // Also when the notice goes: this measures what is left at the top, and the pages move up only by that.
        placeNotice()
        arriving?.layoutIfNeeded()
        // Pages give up their room together with the strip's arrival, so
        // the page's top moves once and slowly.
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.3) {
            arriving?.alpha = 1
            leaving?.alpha = 0
            self.makeRoom()
            self.rootViewController?.viewIfLoaded?.layoutIfNeeded()
        } completion: { _ in leaving?.removeFromSuperview() }
        announce()
    }

    private func announce() {
        if let noticeScreen {
            // Also takes VoiceOver's focus away from the page that is covered now.
            postAccessibility(.screenChanged, noticeScreen.heading)
        } else if bar != nil, !wasAnnounced {
            postAccessibility(.announcement, AppTooOld.sentence)
        } else {
            postAccessibility(.layoutChanged, nil)
        }
        wasAnnounced = true
    }

    /// UIKit adds each presentation as a new subview on top.
    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        guard let notice = bar ?? noticeScreen, subview !== notice else { return }
        bringSubviewToFront(notice)
        makeRoom()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        keepDemoBarOnThePage()
        placeNotice()
        makeRoom()
    }

    private func placeNotice() {
        noticeScreen?.frame = bounds
        let demoHeight = demoBar?.contentHeight(width: bounds.width) ?? 0
        let noticeHeight = bar?.contentHeight(width: bounds.width) ?? 0
        stripHeight = demoHeight + noticeHeight
        demoBar?.frame = CGRect(x: 0, y: 0, width: bounds.width, height: safeAreaInsets.top + demoHeight)
        // The notice reaches behind the status bar itself, or stands below the demo's line.
        let top = demoBar?.frame.maxY ?? 0
        bar?.frame = CGRect(x: 0, y: top, width: bounds.width, height: safeAreaInsets.top + stripHeight - top)
    }

    /// The line stands right above the last page that fills the window. That
    /// page can come after the line, which it would then cover. A sheet that
    /// was presented later may lie over the line.
    private func keepDemoBarOnThePage() {
        guard let demoBar else { return }
        let others = subviews.filter { $0 !== demoBar }
        var page: UIView?
        var next = rootViewController
        while let controller = next {
            next = controller.presentedViewController
            guard controller === rootViewController || fillsTheWindow(controller), let view = controller.viewIfLoaded else { continue }
            page = others.last { view.isDescendant(of: $0) } ?? page
        }
        guard let page, let place = subviews.firstIndex(of: page), subviews.firstIndex(of: demoBar) != place + 1 else { return }
        insertSubview(demoBar, aboveSubview: page)
    }

    private func fillsTheWindow(_ page: UIViewController) -> Bool {
        guard let presentation = page.presentationController, let container = presentation.containerView, let view = page.viewIfLoaded,
              !(presentation is UISheetPresentationController), !(presentation is UIPopoverPresentationController) else { return false }
        return view.bounds.height >= container.bounds.height
    }

    // MARK: Room for the strips

    /// The strips can't be dismissed, so they may cover no page's back button:
    /// every page starts below them.
    private func makeRoom() {
        guard bar != nil || demoBar != nil || reserved.count > 0 || sheetRooms.count > 0 else { return }
        reserve(stripHeight, in: rootViewController)
        var next = rootViewController?.presentedViewController
        while let page = next {
            next = page.presentedViewController
            if let sheet = page.presentationController as? UISheetPresentationController { shorten(sheet) }
            if page.presentationController is UIPopoverPresentationController { continue }
            reserve(overlap(with: page), in: page)
        }
    }

    private func reserve(_ height: CGFloat, in page: UIViewController?) {
        guard let page else { return }
        // A page may have insets of its own, so only the difference changes.
        let before = reserved.object(forKey: page).map { CGFloat($0.doubleValue) } ?? 0
        guard before != height else { return }
        page.additionalSafeAreaInsets.top += height - before
        if height == 0 { reserved.removeObject(forKey: page) }
        else { reserved.setObject(NSNumber(value: Double(height)), forKey: page) }
    }

    /// How much of the page the strip still covers. A sheet on a phone starts
    /// below the strip already, because its detents were shortened.
    private func overlap(with page: UIViewController) -> CGFloat {
        if page.presentationController is UISheetPresentationController {
            guard let bar, page.traitCollection.horizontalSizeClass == .regular, let container = page.presentationController?.containerView,
                  let presented = page.presentationController?.presentedView, presented.superview != nil else { return 0 }
            // The resting place, not one of the frames on the way to it.
            let top = presented.superview?.convert(CGPoint(x: 0, y: presented.center.y - presented.bounds.height / 2), to: container).y ?? 0
            return max(0, bar.frame.maxY - top)
        }
        return fillsTheWindow(page) ? stripHeight : 0
    }

    private func shorten(_ sheet: UISheetPresentationController) {
        let room = sheetRooms.object(forKey: sheet)
        guard bar != nil else {
            // Hand the sheet's own detents back, unless its page has set others since.
            if let room, sheet.detents.elementsEqual(room.given, by: ===) { sheet.detents = room.asked }
            sheetRooms.removeObject(forKey: sheet)
            return
        }
        if let room, sheet.detents.elementsEqual(room.given, by: ===) {
            // A turned phone or another text size makes the strip higher or lower.
            if room.stripHeight != heightOverSheets {
                room.stripHeight = heightOverSheets
                sheet.invalidateDetents()
            }
            return
        }
        let asked = sheet.detents
        let given = asked.map { detent in
            // The same identifier, so a page that selects a detent by name still finds it.
            UISheetPresentationController.Detent.custom(identifier: detent.identifier) { [weak self] context in
                detent.resolvedValue(in: context).map { min($0, context.maximumDetentValue - (self?.heightOverSheets ?? 0)) }
            }
        }
        let made = SheetRoom(asked: asked, given: given)
        made.stripHeight = heightOverSheets
        sheetRooms.setObject(made, forKey: sheet)
        sheet.detents = given
    }
}
