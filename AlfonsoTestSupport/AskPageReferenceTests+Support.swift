import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// Wraps a native ask component for tests that render it alongside other views.
@MainActor struct AskSubviewFixture: UIViewRepresentable {
    let content: UIView
    var owner: UIViewController? = nil

    init(_ content: UIView, owner: UIViewController? = nil) {
        self.content = content
        self.owner = owner
    }

    func makeUIView(context: Context) -> UIView { content }
    func updateUIView(_ view: UIView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        uiView.sizeThatFits(CGSize(width: proposal.width ?? 366, height: .greatestFiniteMagnitude))
    }
}

@MainActor struct AskScreenFixture: UIViewControllerRepresentable {
    let controller: UIViewController
    init(_ controller: UIViewController) { self.controller = controller }
    func makeUIViewController(context: Context) -> UIViewController { controller }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

@MainActor func renderAskSubview(_ view: UIView, width: CGFloat, style: UIUserInterfaceStyle = .light,
                                background: UIColor = AgentPagePalette.UIColors.paper) throws -> UIImage {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let prior = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    let controller = UIViewController()
    let size = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    window.overrideUserInterfaceStyle = style
    window.frame = CGRect(origin: .zero, size: size)
    window.rootViewController = controller
    controller.view.backgroundColor = background
    controller.view.addSubview(view)
    view.frame = CGRect(origin: .zero, size: size)
    window.makeKeyAndVisible()
    defer { window.isHidden = true; window.rootViewController = nil; prior?.makeKey() }
    controller.view.layoutIfNeeded()
    view.layoutIfNeeded()
    let format = UIGraphicsImageRendererFormat()
    format.scale = 2
    return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
}
