import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum SignedApprovalTestPage {
    static func phone(_ wire: [String: Any], at now: Int64? = nil, registered: Bool = true) throws -> ApprovalPageTestsHelpers.Phone {
        let phone = try ApprovalPageTestsHelpers.Phone(JSONSerialization.data(withJSONObject: wire), at: now)
        let pairing = SignedPhone.pairing
        let signer = ApprovalMachine.Signer(key: SignedPhone.publicKey, pairing: pairing,
            session: .init(computer: String(repeating: "a", count: 64), pairing: pairing, pairingID: "pairing-1"))
        let here: ApprovalMachine.SigningHere = registered ? .ready(signer: signer) : .not(why: .notAccepted)
        for _ in 0..<2 {
            guard let about = phone.signsFor else { break }
            phone.tell(.signing(.init(about: about, here: here, clock: nil, second: .not)))
        }
        return phone
    }

    static func host(_ phone: ApprovalPageTestsHelpers.Phone, style: UIUserInterfaceStyle = .light,
                     size: CGSize = .init(width: 402, height: 874), category: UIContentSizeCategory = .large,
                     _ body: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(ApprovalCardTestHost(phone.view), in: window)
        window.layoutIfNeeded()
        try await body(window)
    }

    static func buttons(in view: UIView) -> [AskPageButton] {
        guard !view.isHidden else { return [] }
        return ((view as? AskPageButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
    }
}
