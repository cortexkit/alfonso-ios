import Foundation

package enum ModuleNames {
    // Match the module names in the CortexKit command-line tool (ck).
    package static let names = [
        "aft": String(localized: .Shared.partOfAft),
        "astrocyte": String(localized: .Shared.partOfAstrocyte),
        "basal": String(localized: .Shared.partOfBasal),
        "broca": String(localized: .Shared.partOfBroca),
        "callosum": String(localized: .Shared.partOfCallosum),
        "cerebellum": String(localized: .Shared.partOfCerebellum),
        "cingulate": String(localized: .Shared.partOfCingulate),
        "ckbus": String(localized: .Shared.partOfCkbus),
        "claustrum": String(localized: .Shared.partOfClaustrum),
        "colliculus": String(localized: .Shared.partOfColliculus),
        // The service that runs the modules, by its two ids.
        "daemon": coreService,
        "subc": coreService,
        "engram": String(localized: .Shared.partOfEngram),
        "entorhinal": String(localized: .Shared.partOfEntorhinal),
        "fusiform": String(localized: .Shared.partOfFusiform),
        "inspect": String(localized: .Shared.partOfInspect),
        "insula": String(localized: .Shared.partOfInsula),
        "magic-context": String(localized: .Shared.partOfMagicContext),
        "motor": String(localized: .Shared.partOfMotor),
        "nats-hub": String(localized: .Shared.partOfNatsHub),
        "nats-server": String(localized: .Shared.partOfNatsServer),
        "occipital": String(localized: .Shared.partOfOccipital),
        "plexus": String(localized: .Shared.partOfPlexus),
        "prefrontal": String(localized: .Shared.partOfPrefrontal),
        // Stored messages still carry these earlier prefrontal IDs, so keep the same name.
        "prefrontal-core": String(localized: .Shared.partOfPrefrontal),
        "reserved:prefrontal-core": String(localized: .Shared.partOfPrefrontal),
        "striatum": String(localized: .Shared.partOfStriatum),
        "subc-mcp": String(localized: .Shared.partOfMcp),
        "synapse": String(localized: .Shared.partOfSynapse),
        // Thalamus's module id, which also names it as a chat's runner.
        ChatRouting.Runner.thalamus: String(localized: .Shared.partOfThalamus),
        "wernicke": String(localized: .Shared.partOfWernicke),
    ]

    package static let coreService = "CortexKit"

    package static func knownName(for id: String) -> String? { names[id] }

    /// An ID absent from the table reads as words, not as a raw ID.
    package static func name(for id: String) -> String {
        if let name = names[id] { return name }
        let words = id.split { $0 == "-" || $0 == "_" }.joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
