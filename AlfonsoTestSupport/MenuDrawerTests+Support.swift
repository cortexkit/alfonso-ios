import Testing
import UIKit
@testable import Alfonso

/// A screen whose content sits in one card, as the home screen's does.
final class CardHost: UIViewController, HomeDrawerHost {
    var drawerCard = UIView()

    override func viewDidLoad() {
        super.viewDidLoad()
        drawerCard.frame = view.bounds
        drawerCard.backgroundColor = .systemBackground
        view.addSubview(drawerCard)
    }
}
