import Foundation

/// The head's model as the panel shows it and the picker changes it: a
/// model, its reasoning level and its speed.
struct HeadModelPick: Equatable, Sendable {
    let provider: String
    let model: String
    var variant: String?
    var serviceTier: String?

    init(provider: String, model: String, variant: String? = nil, serviceTier: String? = nil) {
        self.provider = provider
        self.model = model
        self.variant = variant
        self.serviceTier = serviceTier
    }

    init(_ model: RunnerHeadModel) {
        self.init(provider: model.provider, model: model.model, variant: model.variant,
                  serviceTier: model.serviceTier)
    }

    var modelID: String { ModelNames.id(model: model, provider: provider) }

    func isModel(of choice: HeadModelChoice) -> Bool {
        provider == choice.provider && model == choice.model
    }
}

/// A speed's name on its chip. One that this build doesn't know shows as the computer names it.
extension HeadServiceTier {
    var title: String {
        switch self {
        case .standard: String(localized: .Composer.speedStandard)
        case .fast: String(localized: .Composer.panelFast)
        case .ultrafast: String(localized: .Composer.speedUltrafast)
        case let .other(wire): wire.prefix(1).uppercased() + wire.dropFirst()
        }
    }
}

/// The words and choices the creature panel and its model picker show,
/// kept apart from the views so they can be tested without drawing.
enum HeadModelPresentation {
    /// The separator between the parts of the panel's model line.
    static let separator = " · "

    /// Shown under the model line while a picked model waits for the next
    /// message.
    static let pendingLine = String(localized: .Composer.panelFromNext)

    /// The model's display name: the model catalog's name when `display.model_names`
    /// answered with one, the exact id when the catalog answered but can't name
    /// it, else this phone's own words formed from the id, so the line never
    /// waits empty. A made-up name would be a guess the desktop doesn't make.
    static func modelName(provider: String, model: String, answer: ModelNameAnswer?) -> String {
        if let answer { return answer.name ?? ModelNames.id(model: model, provider: provider) }
        return AgentHistoryPresentation.modelName(id: ModelNames.id(model: model, provider: provider)).model
    }

    /// The provider's display name, from the catalog or this phone's words.
    static func providerName(provider: String, model: String, answer: ModelNameAnswer?) -> String {
        if let name = answer?.provider { return name }
        // Searching "openai" finds OpenAI's models through the id itself, and
        // models.dev's name finds them by the name the caption shows.
        if let name = ProviderNames.byID[provider] { return name }
        return AgentHistoryPresentation.modelName(id: ModelNames.id(model: model, provider: provider)).provider ?? provider
    }

    /// The panel's model line after the logo: the name, then the reasoning
    /// level, then the speed when it isn't standard, as
    /// "Claude Opus 5.5 · medium · Fast". With no level chosen, the default
    /// level is shown just as plainly as a chosen one.
    static func modelLine(_ pick: HeadModelPick, answer: ModelNameAnswer?, defaultVariant: String? = nil) -> String {
        var parts = [modelName(provider: pick.provider, model: pick.model, answer: answer)]
        if let variant = pick.variant, !variant.isEmpty { parts.append(variant) }
        if pick.variant == nil, let defaultVariant { parts.append(defaultVariant) }
        if let tier = pick.serviceTier.map(HeadServiceTier.init), tier != .standard {
            parts.append(tier.title)
        }
        return parts.joined(separator: separator)
    }

    /// The speeds a choice lists: exactly the tiers routing listed for it,
    /// slowest first. Routing has already left out what the person's
    /// accounts can't use, so nothing is added or taken away here.
    static func listedTiers(_ choice: HeadModelChoice) -> [HeadServiceTier] {
        var seen = Set<String>()
        return choice.serviceTiers
            .filter { seen.insert($0).inserted }
            .map(HeadServiceTier.init)
            .enumerated()
            .sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }
            .map(\.element)
    }

    /// The speed chips a row shows: the listed tiers, or none when standard
    /// is the only one, since there is nothing to choose between.
    static func tierChips(_ choice: HeadModelChoice) -> [HeadServiceTier] {
        let listed = listedTiers(choice)
        return listed == [.standard] ? [] : listed
    }

    /// The reasoning-level chips, in the order the levels rise. Levels this
    /// build doesn't know follow the known ones, in routing's order.
    static func variantChips(_ choice: HeadModelChoice) -> [String] {
        let known = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
        return choice.variants.enumerated().sorted { lhs, rhs in
            let left = known.firstIndex(of: lhs.element) ?? known.count
            let right = known.firstIndex(of: rhs.element) ?? known.count
            return (left, lhs.offset) < (right, rhs.offset)
        }.map(\.element)
    }

    /// The choices whose provider or model name holds `query`, in routing's
    /// order. An empty query keeps them all. Names are matched as shown:
    /// the catalog's words when it has answered, else this phone's own, and
    /// the provider's id too, so "openai" finds OpenAI's models either way.
    static func filter(
        _ choices: [HeadModelChoice], query: String, answers: [String: ModelNameAnswer] = [:]
    ) -> [HeadModelChoice] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return choices }
        return choices.filter { choice in
            let answer = answers[choice.modelID]
            let haystacks = [
                choice.provider,
                providerName(provider: choice.provider, model: choice.model, answer: answer),
                modelName(provider: choice.provider, model: choice.model, answer: answer),
            ]
            return haystacks.contains {
                $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    /// The pick a tap in the picker makes: `choice`'s model with the level
    /// and speed the tap named. What the tap leaves unnamed keeps the current
    /// pick's value when this is the current model and the choice offers it,
    /// and otherwise falls to the model's default level and to the standard
    /// speed, or the first speed listed when standard isn't.
    static func pick(
        _ choice: HeadModelChoice, variant: String? = nil, tier: String? = nil, current: HeadModelPick?
    ) -> HeadModelPick {
        let same = current.map { $0.isModel(of: choice) } ?? false
        let variant = variant
            ?? (same ? current?.variant.flatMap { choice.variants.contains($0) ? $0 : nil } : nil)
            ?? choice.defaultVariant
        let tiers = listedTiers(choice).map(\.wire)
        let tier = tier
            ?? (same ? current?.serviceTier.flatMap { tiers.contains($0) ? $0 : nil } : nil)
            ?? (tiers.contains("standard") ? "standard" : tiers.first)
        return HeadModelPick(provider: choice.provider, model: choice.model, variant: variant, serviceTier: tier)
    }

    /// The quiet line under a model's name that tells it apart: the
    /// provider, when another choice in the list shows the same name, and
    /// "Pay per token" for a choice billed by the token, joined with " · ".
    /// Nil when the name alone is enough and the choice isn't billed by the
    /// token. `choices` is the whole list routing gave, whatever the search.
    static func caption(
        for choice: HeadModelChoice, among choices: [HeadModelChoice], answers: [String: ModelNameAnswer]
    ) -> String? {
        let name = modelName(provider: choice.provider, model: choice.model, answer: answers[choice.modelID])
        let sharing = choices.filter {
            modelName(provider: $0.provider, model: $0.model, answer: answers[$0.modelID]) == name
        }
        var parts: [String] = []
        if sharing.count > 1 { parts.append(captionProviderName(choice.provider, answer: answers[choice.modelID])) }
        if choice.billing == "per_token" { parts.append(payPerToken) }
        return parts.isEmpty ? nil : parts.joined(separator: separator)
    }

    static let payPerToken = String(localized: .Composer.panelPerToken)

    /// A provider as a caption names it: the model catalog's name for it
    /// when `display.model_names` gave one, else models.dev's name bundled
    /// with the logos (`ProviderNames`), else its id with the first letter
    /// capitalised.
    static func captionProviderName(_ provider: String, answer: ModelNameAnswer?) -> String {
        if let name = answer?.provider, !name.isEmpty { return name }
        if let name = ProviderNames.byID[provider] { return name }
        return provider.prefix(1).uppercased() + provider.dropFirst()
    }

    /// The caption line under the panel's model line.
    enum TopCaption: Equatable {
        /// The current model needs none.
        case none
        case text(String)
        /// Routing's list isn't known yet, so the line's room is kept and
        /// nothing moves when the list arrives with a caption.
        case pending
    }

    /// The caption under the panel's model line for `pick`, by the same rule
    /// as the picker's rows. `choices` is nil while routing's list is unknown.
    static func topCaption(
        for pick: HeadModelPick, choices: [HeadModelChoice]?, answers: [String: ModelNameAnswer]
    ) -> TopCaption {
        guard let choices else { return .pending }
        guard let choice = choices.first(where: { pick.isModel(of: $0) }),
              let text = caption(for: choice, among: choices, answers: answers) else { return .none }
        return .text(text)
    }

    /// What the panel's top row offers for this head.
    enum TopRow: Equatable {
        /// The model can be switched: the row opens the picker.
        case switchable(HeadModelPick)
        /// A head on prefrontal's OpenCode plugin: the model is shown, and nothing
        /// opens.
        case readOnly(HeadModelPick?)
    }

    /// The top row for a head, from prefrontal's details. A head without
    /// `runnerHeadModel` can't switch, and shows `fallback`, the model the
    /// chat last ran, read-only.
    static func topRow(_ details: RunnerHeadDetails, fallback: HeadModelPick?) -> TopRow {
        guard let model = details.runnerHeadModel else { return .readOnly(fallback) }
        return .switchable(HeadModelPick(model))
    }
}
