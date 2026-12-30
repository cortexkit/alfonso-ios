import Foundation

extension FedManagementClient {
    static func moduleSource(for method: String, module: String? = nil,
                             prefrontalModule: String = moduleID) -> ManagementModuleSource {
        ManagementModuleSource(moduleID: module ?? moduleOverrides[method] ?? prefrontalModule,
                               prefrontalModuleID: prefrontalModule)
    }

    /// Callosum and Plexus's Connections operations reply with the module body itself.
    /// The local MCP adapter also replies bare; the vault's list of the same name does not.
    /// Other operations use a `result` envelope. The transport throws on error frames before decoding a reply body.
    static func repliesBare(_ method: String, module: String? = nil) -> Bool {
        // Unlike the writes on the connection page, the preparation returns a result envelope.
        if method == FedOperation.rulesPrepare.rawValue { return false }
        return moduleOverrides[method] == "callosum" || ConnectionsWire.operationNames.contains(method)
            || (module == LocalMCPSandboxWire.moduleID && method == LocalMCPSandboxWire.list)
    }
}
