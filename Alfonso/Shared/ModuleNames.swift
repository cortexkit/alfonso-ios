enum ModuleNames {
    // Match the module names in the CortexKit command-line tool (ck).
    private static let names = [
        "aft": "Agent Foundational Toolkit",
        "astrocyte": "Spending Tracker",
        "basal": "Automations",
        "broca": "Model Runner",
        "callosum": "Connected Devices",
        "cerebellum": "Browser and Computer Use",
        "cingulate": "Approvals",
        "ckbus": "Message Bus",
        "claustrum": "Credential Vault",
        "colliculus": "Voice and Media",
        // The service that runs the modules, by its two ids.
        "daemon": coreService,
        "subc": coreService,
        "engram": "Backup and Restore",
        "entorhinal": "Fonsos and Projects",
        "fusiform": "Model Catalog",
        "inspect": "Process Inspector",
        "insula": "Usage Limits",
        "magic-context": "Context and Memory Manager",
        "motor": "Remote Builds",
        "nats-hub": "Message Bus Hub",
        "nats-server": "Message Bus Server",
        "occipital": "Chat Views",
        "plexus": "Service Connections",
        "prefrontal": "Agent Coordination",
        // Stored messages still carry these earlier prefrontal IDs, so keep the same name.
        "prefrontal-core": "Agent Coordination",
        "reserved:prefrontal-core": "Agent Coordination",
        "striatum": "AI Model Routing",
        "subc-mcp": "MCP Gateway",
        "synapse": "Local AI Engine",
        // Thalamus's module id, which also names it as a chat's runner.
        ChatRouting.Runner.thalamus: "Third-Party Harnesses",
        "wernicke": "Chat Bots",
    ]

    static let coreService = "CortexKit"

    static func knownName(for id: String) -> String? { names[id] }

    /// An ID absent from the table reads as words, not as a raw ID.
    static func name(for id: String) -> String {
        if let name = names[id] { return name }
        let words = id.split { $0 == "-" || $0 == "_" }.joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
