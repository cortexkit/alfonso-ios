import Foundation

enum AttentionTab: String, CaseIterable, Identifiable {
    case all, approvals, asks, notices
    var id: Self { self }
    var title: String {
        switch self { case .all: String(localized: .Notices.attentionTabAll); case .approvals: String(localized: .Notices.attentionTabApprovals); case .asks: String(localized: .Notices.attentionTabAsks); case .notices: String(localized: .Notices.noticesTitle) }
    }
}
