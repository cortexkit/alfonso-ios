import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

/// Opens a request through ApprovalDesk and sends taps tied to the page and choices that it showed.
@MainActor
final class OpenApprovalForTest {
    let desk: ApprovalDesk
    let request: ApprovalDesk.Request
    let entry = SealedTextEntry()
    private var firstVisibleAt: ContinuousClock.Instant?

    init(_ card: ElicitationRecord, in store: ElicitationStore) {
        if store.fixtureComputerNames.isEmpty {
            store.fixtureComputerNames = (0...card.computer).map { "Test computer \($0 + 1)" }
        }
        desk = store.desk
        request = store.deskRequest(for: card)
        desk.isInFront = { true }
        desk.show(request, card: card.served, entry: entry)
    }

    func close() { desk.close(entry) }

    func ready(_ option: String? = nil) async throws -> ApprovalMachine.Page {
        try #require(await WatchTestSupport.eventually {
            guard self.desk.open == self.request, let page = self.desk.showing.page, case .open = page.state else { return false }
            let now = ContinuousClock.now
            if self.firstVisibleAt == nil { self.firstVisibleAt = now }
            // The rules give the reader time with the page before taking a tap.
            guard now - (self.firstVisibleAt ?? now) >= .milliseconds(700) else { return false }
            guard let option else { return true }
            return page.options.contains { $0.id == option && $0.isReady }
        })
        return try #require(desk.showing.page)
    }

    func tap(_ id: String, on page: ApprovalMachine.Page) {
        desk.tell(.tap(.init(version: page.version, choices: page.choices, option: id)))
    }
}

@MainActor
func expectSharedApprovalScreen(_ card: ElicitationRecord, in store: ElicitationStore) {
    store.apply(page: .init(records: [card], unreadable: []))
    let screen = ElicitationScreen(elicitationID: card.id, store: store)
    screen.loadViewIfNeeded()
    #expect(screen.view.subviews.contains { $0 is ApprovalPageView })
    #expect(!screen.view.subviews.contains { $0 is RecoveryPasskeyPhoneCardView })
    #expect(store.desk.open == nil)
}

extension ApprovalPageView {
    /// How high the whole page is at a width, for a window that shows all of it.
    func sizeThatFitsWidth(_ width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        traitOverrides.preferredContentSizeCategory = category
        frame = CGRect(x: 0, y: 0, width: width, height: 874)
        layoutIfNeeded()
        defer { traitOverrides.remove(UITraitPreferredContentSizeCategory.self) }
        return contentSize.height
    }
}
