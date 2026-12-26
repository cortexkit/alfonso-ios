import Foundation

/// Routing's answer to `route.head_choices`: the models an agent's head may
/// switch to on its runner, already narrowed to what the person's accounts
/// can use.
///
/// Decoded as routing serves it (`route-head-choices-vectors-v1.4`): snake
/// case members, `catalog_version` as a string, arrays in bytewise order. The
/// list carries ids only; display names come from the model catalog through
/// `display.model_names` (`ModelNames`).
struct HeadChoicesReply: Codable, Equatable, Sendable {
    let catalogVersion: String
    let runnerModule: String
    let models: [HeadModelChoice]
    /// Beside an empty list, why it's empty.
    var empty: Empty? = nil

    struct Empty: Codable, Equatable, Sendable {
        let reason: String
    }

    private enum CodingKeys: String, CodingKey {
        case catalogVersion = "catalog_version", runnerModule = "runner_module", models, empty
    }

    /// Decodes the reply's `result` member, as the transport hands it over.
    static func decode(_ data: Data) throws -> HeadChoicesReply {
        try JSONDecoder().decode(HeadChoicesReply.self, from: data)
    }
}

/// One model the head may run.
struct HeadModelChoice: Codable, Equatable, Sendable, Hashable {
    /// The provider's id, such as `anthropic`. The same id names the
    /// provider's logo (`ProviderLogo`).
    let provider: String
    let model: String
    /// Offered only when the person picks it, never chosen automatically.
    let pinOnly: Bool
    /// `subscription` or `per_token`. Open.
    let billing: String
    /// The reasoning levels the model takes, such as `high` or `xhigh`.
    let variants: [String]
    /// The level used when none is picked; absent when routing names none.
    let defaultVariant: String?
    /// The speeds the person's accounts can use for this model, already
    /// filtered: the picker offers exactly these.
    let serviceTiers: [String]

    private enum CodingKeys: String, CodingKey {
        case provider, model, pinOnly = "pin_only", billing, variants
        case defaultVariant = "default_variant", serviceTiers = "service_tiers"
    }

    init(provider: String, model: String, pinOnly: Bool = false, billing: String = "subscription",
         variants: [String] = [], defaultVariant: String? = nil, serviceTiers: [String] = ["standard"]) {
        self.provider = provider
        self.model = model
        self.pinOnly = pinOnly
        self.billing = billing
        self.variants = variants
        self.defaultVariant = defaultVariant
        self.serviceTiers = serviceTiers
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decode(String.self, forKey: .provider)
        model = try container.decode(String.self, forKey: .model)
        pinOnly = try container.decodeIfPresent(Bool.self, forKey: .pinOnly) ?? false
        billing = try container.decode(String.self, forKey: .billing)
        variants = try container.decodeIfPresent([String].self, forKey: .variants) ?? []
        defaultVariant = try container.decodeIfPresent(String.self, forKey: .defaultVariant)
        serviceTiers = try container.decodeIfPresent([String].self, forKey: .serviceTiers) ?? []
    }

    /// The id the model catalog names it by, `provider/model`.
    var modelID: String { ModelNames.id(model: model, provider: provider) }
}

/// What prefrontal's `agent.details` says about the head's model: the model it
/// runs now and whether a change is waiting to apply.
///
/// Read from the same reply as `AgentDetailsPage`, as prefrontal serves it
/// (`runner-head-set-model-vectors-v1.4`): camel case at the top, and the
/// model's own members in snake case. A head on prefrontal's OpenCode plugin has
/// no `runnerHeadModel`, and can't switch models from the phone.
struct RunnerHeadDetails: Decodable, Equatable, Sendable {
    let runnerHeadModel: RunnerHeadModel?
    /// The runner the head runs on, which `route.head_choices` is asked about.
    let runnerModule: String?
    /// The harness on that runner, which narrows the choices.
    let runnerHarness: String?
    /// How many plan changes wait to apply. A model pick applies at the next
    /// message; other kinds, such as tools or system text, wait for the head's
    /// next cache rebuild.
    let pendingPlanChanges: Int?
    /// How long the oldest change has waited, in milliseconds.
    let pendingPlanChangesSince: Int64?
    /// The model the head actually runs while a change waits, in
    /// `runnerHeadModel`'s shape. Prefrontal sends it only while
    /// `pendingPlanChanges` is above zero and the applied plan names a model,
    /// and never as null; an older prefrontal never sends it.
    var appliedRunnerHeadModel: RunnerHeadModel? = nil

    /// Whether the head's model can be switched from the phone.
    var canSwitchModel: Bool { runnerHeadModel != nil }

    /// Whether any plan change waits to apply. Prefrontal counts every kind,
    /// such as its own workspace guidance updates, not just models.
    var hasPendingChange: Bool { (pendingPlanChanges ?? 0) > 0 }

    /// Whether a different model waits for the next message: the head runs
    /// `appliedRunnerHeadModel` and has been set to `runnerHeadModel`, and
    /// they differ in provider, model, level or speed. Without the applied
    /// model, as from an older prefrontal or for a change that names no model, no
    /// model change is known to wait. A pick from any device counts.
    var modelChangeWaits: Bool {
        guard let applied = appliedRunnerHeadModel, let picked = runnerHeadModel else { return false }
        return applied != picked
    }

    static func decode(_ data: Data) throws -> RunnerHeadDetails {
        try JSONDecoder().decode(RunnerHeadDetails.self, from: data)
    }
}

/// The head's model as prefrontal reports it.
struct RunnerHeadModel: Codable, Equatable, Sendable {
    let provider: String
    let model: String
    let variant: String?
    let serviceTier: String?

    private enum CodingKeys: String, CodingKey {
        case provider, model, variant, serviceTier = "service_tier"
    }

    init(provider: String, model: String, variant: String?, serviceTier: String?) {
        self.provider = provider
        self.model = model
        self.variant = variant
        self.serviceTier = serviceTier
    }
}

/// A speed a model can run at. The wire names are open strings; these are
/// the ones this build words.
enum HeadServiceTier: Equatable, Hashable, Sendable {
    case standard
    case fast
    case ultrafast
    case other(String)

    init(_ wire: String) {
        switch wire {
        case "standard": self = .standard
        case "fast": self = .fast
        case "ultrafast": self = .ultrafast
        default: self = .other(wire)
        }
    }

    var wire: String {
        switch self {
        case .standard: "standard"
        case .fast: "fast"
        case .ultrafast: "ultrafast"
        case let .other(wire): wire
        }
    }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .fast: "Fast"
        case .ultrafast: "Ultrafast"
        case let .other(wire): wire.prefix(1).uppercased() + wire.dropFirst()
        }
    }

    /// Where the speed sorts among the chips: slowest first, and speeds this
    /// build doesn't know after the ones it does.
    var order: Int {
        switch self {
        case .standard: 0
        case .fast: 1
        case .ultrafast: 2
        case .other: 3
        }
    }
}
