enum AttentionTab: String, CaseIterable, Identifiable {
    case all, approvals, asks, notices
    var id: Self { self }
    var title: String {
        switch self { case .all: "All"; case .approvals: "Approvals"; case .asks: "Asks"; case .notices: "Notices" }
    }
}
