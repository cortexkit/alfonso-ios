import UIKit

/// The app's one window. It carries the notice that this version of the app
/// is too old, because only the window's own subviews can stay above the
/// sheets and full-screen pages UIKit adds to it.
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
    /// How far the strip reaches below the status bar, and so how much room
    /// each page gives up at its top.
    private(set) var stripHeight: CGFloat = 0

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
            placeNotice()
            arriving.layoutIfNeeded()
        }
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
        placeNotice()
        makeRoom()
    }

    private func placeNotice() {
        noticeScreen?.frame = bounds
        guard let bar else { stripHeight = 0; return }
        stripHeight = bar.contentHeight(width: bounds.width)
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: safeAreaInsets.top + stripHeight)
    }

    // MARK: Room for the strip

    /// The strip can't be dismissed, so it may cover no page's back button:
    /// every page starts below it.
    private func makeRoom() {
        guard bar != nil || reserved.count > 0 || sheetRooms.count > 0 else { return }
        if bar == nil { stripHeight = 0 }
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
        guard let bar, let view = page.viewIfLoaded, let container = page.presentationController?.containerView else { return 0 }
        if page.presentationController is UISheetPresentationController {
            guard page.traitCollection.horizontalSizeClass == .regular, let presented = page.presentationController?.presentedView,
                  presented.superview != nil else { return 0 }
            // The resting place, not one of the frames on the way to it.
            let top = presented.superview?.convert(CGPoint(x: 0, y: presented.center.y - presented.bounds.height / 2), to: container).y ?? 0
            return max(0, bar.frame.maxY - top)
        }
        return view.bounds.height >= container.bounds.height ? stripHeight : 0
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
            if room.stripHeight != stripHeight {
                room.stripHeight = stripHeight
                sheet.invalidateDetents()
            }
            return
        }
        let asked = sheet.detents
        let given = asked.map { detent in
            // The same identifier, so a page that selects a detent by name still finds it.
            UISheetPresentationController.Detent.custom(identifier: detent.identifier) { [weak self] context in
                detent.resolvedValue(in: context).map { min($0, context.maximumDetentValue - (self?.stripHeight ?? 0)) }
            }
        }
        let made = SheetRoom(asked: asked, given: given)
        made.stripHeight = stripHeight
        sheetRooms.setObject(made, forKey: sheet)
        sheet.detents = given
    }
}
