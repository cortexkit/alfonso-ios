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
    case removedComputerKeys(RemovedComputerKeysRoute)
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

extension ScreenNavigator {
    /// The places that a button below a reason can lead to from a page of this stack, except `own`, the page itself. The list
    /// behind the bell isn't on the stack.
    func places(besides own: TroublePlace? = nil) -> [TroublePlace: () -> Void] {
        var places: [TroublePlace: () -> Void] = [
            .signIns: { [open] in open(.signIns(.overview())) }, .permissions: { [open] in open(.permissions(.holders)) },
        ]
        if let own { places[own] = nil }
        return places
    }
}
