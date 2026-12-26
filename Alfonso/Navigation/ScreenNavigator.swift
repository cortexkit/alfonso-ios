enum ScreenRoute: Hashable {
    case lookAndFeel
    case appPermissions
    case settings(SettingsRoute)
    case computer(ComputerRoute)
    case folderApprovals(FolderApprovalsRoute)
    case phoneOperations(PhoneOperationsRoute)
    case phoneOperationModule(PhoneOperationModuleRoute)
    case phoneOperationGroup(PhoneOperationGroupRoute)
    case storage
    case vaultRecovery
    case personalization
    case permissions(PermissionsRoute)
    case answeredRequest(AnsweredRequestRoute)
    case connections(ConnectionsRoute)
    case elicitation(ElicitationRoute)
    case signIns(SignInsRoute)
}

@MainActor
struct ScreenNavigator {
    let open: @MainActor (ScreenRoute) -> Void
    let close: @MainActor () -> Void

    nonisolated init(open: @escaping @MainActor (ScreenRoute) -> Void, close: @escaping @MainActor () -> Void) {
        self.open = open
        self.close = close
    }

    func openDiagnosticsPage(_ route: DiagnosticsRoute) {
        open(.settings(.diagnosticsPage(route)))
    }

    static func performClose(_ navigator: ScreenNavigator?, dismiss: () -> Void) {
        if let navigator { navigator.close() } else { dismiss() }
    }
}
