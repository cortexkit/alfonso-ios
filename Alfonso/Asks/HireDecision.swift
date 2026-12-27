import Foundation
import SubcChatAskSupport
import SubcFed

/// The proposal travels inside the ask, but its placement and persona retain
/// the field names of the hire request they came from. Ask reads are verbatim.
struct HireDecision: Decodable, Equatable, Sendable {
    static let purpose = "hire_decision"

    /// Whether an ask is a hire or retire proposal (`purpose == "hire_decision"`).
    /// The check lives here because the ask page must never name its ask's
    /// `purpose` field, and `AskStakesTests` scans that page's source for it.
    static func isProposal(_ ask: AskRequest) -> Bool { ask.purpose == purpose }

    struct Placement: Decodable, Equatable, Sendable {
        var role: String? = nil
        var projectId: String? = nil
        var workspaceId: String? = nil
        var reportsTo: String? = nil
        var hire: Bool? = nil

        private enum CodingKeys: String, CodingKey {
            case role, hire, projectId = "project_id", workspaceId = "workspace_id", reportsTo = "reports_to"
        }
    }

    struct Model: Decodable, Equatable, Sendable {
        let provider: String
        let model: String

        var id: String { "\(provider)/\(model)" }
    }

    struct Persona: Decodable, Equatable, Sendable {
        struct Composed: Decodable, Equatable, Sendable {
            let name: String
            let title: String
            let summary: String?
            let prompt: String
            let capabilities: [FedJSONValue]?
            let extends: String?
        }

        struct Package: Decodable, Equatable, Sendable {
            let package: String
            let version: String?
        }

        let raw: JSONValue
        var reference: String? = nil
        var compose: Composed? = nil
        var package: Package? = nil

        private enum CodingKeys: String, CodingKey { case compose, package }

        init(from decoder: Decoder) throws {
            raw = try JSONValue(from: decoder)
            if let value = try? decoder.singleValueContainer().decode(String.self) {
                reference = value
            } else if let fields = try? decoder.container(keyedBy: CodingKeys.self) {
                compose = try fields.decodeIfPresent(Composed.self, forKey: .compose)
                if fields.contains(.package) { package = try Package(from: decoder) }
            }
        }
    }

    struct Change: Equatable, Sendable {
        let kind: String
        let id: String?
        let checked: Bool?
        /// The computer's name for what changes. Older proposals carry none.
        var title: String? = nil
        /// How the Fonso gets a tool or a skill: `direct`, `pinned` or `search`.
        var delivery: String? = nil
        var hasUnknownFields = false

        private static let kinds: Set<String> = ["capability", "flow", "skill"]
        private static let names = ["code.read/v1": String(localized: .Asks.capabilityCodeReading)]

        /// The change in words, or nil when a part of it can't be shown. One
        /// without a name shows its id: the person can still see what it is,
        /// and the computer checks the change again when it hires.
        var words: String? {
            guard !hasUnknownFields, Self.kinds.contains(kind), let id, let name = Self.readable(id) else { return nil }
            let way: String? = switch delivery {
            case nil: nil
            case "direct"?: String(localized: .Asks.makeupWayDirect)
            case "pinned"?: String(localized: .Asks.makeupWayPinned)
            case "search"?: String(localized: .Asks.hireChangeDeliverySearch)
            default: ""
            }
            guard way != "", checked != nil || way != nil else { return nil }
            let shown = title.flatMap(Self.readable) ?? Self.names[id] ?? name
            let setting = checked == false ? String(localized: .Asks.hireChangeOff) : way ?? String(localized: .Asks.hireChangeOn)
            return "\(shown): \(setting)"
        }

        /// Nil for a text with characters that nobody sees.
        private static func readable(_ text: String) -> String? {
            let text = text.trimmingCharacters(in: .whitespaces)
            return text.isEmpty || text.unicodeScalars.contains(where: VisibleCodes.isShownAsCode) ? nil : text
        }

        static func read(_ raw: FedJSONValue) -> Self? {
            guard case let .object(object) = raw, case let .string(kind)? = object["kind"] else { return nil }
            let id: String? = if case let .string(id)? = object["id"] { id } else { nil }
            let checked: Bool? = if case let .boolean(checked)? = object["checked"] { checked } else { nil }
            let title: String? = if case let .string(title)? = object["title"] { title } else { nil }
            let delivery: String? = if case let .string(delivery)? = object["delivery"] { delivery } else { nil }
            return Self(kind: kind, id: id, checked: checked, title: title, delivery: delivery,
                        hasUnknownFields: !Set(object.dictionary.keys).isSubset(of: ["kind", "id", "checked", "title", "delivery"])
                            || object["checked"] != nil && checked == nil || object["delivery"] != nil && delivery == nil)
        }
    }

    /// Keep a present but unreadable value distinct from an omitted field, so
    /// the page can still explain why approval isn't offered.
    private struct ProposalValue: Decodable, Equatable, Sendable {
        let value: FedJSONValue?

        init(from decoder: Decoder) throws { value = try? FedJSONValue(from: decoder) }
    }

    private struct Configuration: Decodable, Equatable, Sendable {
        let raw: JSONValue
        let rows: [ProposalValue]?

        init(from decoder: Decoder) throws {
            raw = try JSONValue(from: decoder)
            rows = try? decoder.singleValueContainer().decode([ProposalValue].self)
        }
    }

    let action: String
    let name: String
    var tag: String? = nil
    var placement: Placement? = nil
    var persona: Persona? = nil
    let rawPersona: JSONValue?
    var personaDigest: String? = nil
    private var configurationValue: Configuration? = nil
    var purpose: String? = nil
    var harness: String? = nil
    var model: Model? = nil
    private var startFolderValue: ProposalValue? = nil
    var agentId: String? = nil
    var resultAgentId: String? = nil
    var reply: String? = nil
    var picks: FedJSONValue? = nil

    private enum CodingKeys: String, CodingKey {
        case action, name, tag, placement, persona, purpose, harness, model, agentId, resultAgentId, reply, picks
        case configurationValue = "configuration", personaDigest = "persona_digest", startFolderValue = "start_folder"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        action = try fields.decode(String.self, forKey: .action)
        name = try fields.decode(String.self, forKey: .name)
        tag = try fields.decodeIfPresent(String.self, forKey: .tag)
        placement = try fields.decodeIfPresent(Placement.self, forKey: .placement)
        // A missing value and an explicit null are different in the request.
        let proposalPersona = try fields.contains(.persona) ? fields.decode(Persona.self, forKey: .persona) : nil
        rawPersona = proposalPersona?.raw
        persona = rawPersona == .null ? nil : proposalPersona
        personaDigest = try fields.decodeIfPresent(String.self, forKey: .personaDigest)
        configurationValue = try fields.contains(.configurationValue) ? fields.decode(Configuration.self, forKey: .configurationValue) : nil
        purpose = try fields.decodeIfPresent(String.self, forKey: .purpose)
        harness = try fields.decodeIfPresent(String.self, forKey: .harness)
        model = try fields.decodeIfPresent(Model.self, forKey: .model)
        startFolderValue = try fields.decodeIfPresent(ProposalValue.self, forKey: .startFolderValue)
        agentId = try fields.decodeIfPresent(String.self, forKey: .agentId)
        resultAgentId = try fields.decodeIfPresent(String.self, forKey: .resultAgentId)
        reply = try fields.decodeIfPresent(String.self, forKey: .reply)
        picks = try fields.decodeIfPresent(FedJSONValue.self, forKey: .picks)
    }

    var rawConfiguration: JSONValue? { configurationValue?.raw }
    var configuration: [Change]? { configurationValue?.rows?.compactMap { $0.value.flatMap(Change.read) } }
    var namedChanges: [String] { (configuration ?? []).compactMap(\.words) }

    var startFolder: String? {
        // A path is displayed verbatim, but a relative path or control character
        // could hide where the Alfonso would actually start.
        guard case let .string(path)? = startFolderValue?.value, ComputerPath(path).isAbsolute,
              path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        return path
    }

    var undisplayedChangeCount: Int {
        let changeCount = configurationValue?.rows?.count ?? (rawConfiguration == nil || rawConfiguration == .null ? 0 : 1)
        return changeCount - namedChanges.count + (startFolderValue != nil && startFolder == nil ? 1 : 0)
    }

    var canApprove: Bool {
        switch action {
        case "hire":
            let knownPersona = persona?.reference != nil || persona?.compose != nil || persona?.package != nil
            let knownPlacement = placement?.role == "workspace_head" && placement?.workspaceId != nil
                || placement?.role == nil && placement?.projectId != nil
            return knownPersona && knownPlacement && picks == nil && harness != nil && model != nil && undisplayedChangeCount == 0
        case "retire": return agentId?.isEmpty == false
        default: return false
        }
    }
}

/// Decode the extra fields from the same ask.get result as the SDK's record.
/// An unreadable proposal must not drop the ask or turn into ordinary answer controls.
struct HireDecisionRead: Decodable {
    let ask: AskRequest
    let decision: HireDecision?
    let refusal: HireRetireRefusal?
    /// The Fonso the question lies with; nil for a question to the person.
    let recipient: AskRecipient?
    /// The id of the Fonso that answered.
    let answeredBy: String?

    private enum CodingKeys: String, CodingKey { case hireDecision, detail, recipient, answeredBy }

    init(from decoder: Decoder) throws {
        ask = try AskRequest(from: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        recipient = try fields.decodeIfPresent(AskRecipient.self, forKey: .recipient)
        answeredBy = (try? fields.decodeIfPresent(String.self, forKey: .answeredBy)) ?? nil
        decision = ask.purpose == HireDecision.purpose ? try? fields.decode(HireDecision.self, forKey: .hireDecision) : nil
        if ask.resolution == "has_reports" {
            refusal = HireRetireRefusal(detail: try? fields.decode(FedJSONValue.self, forKey: .detail))
        } else {
            refusal = nil
        }
    }
}

struct HireRetireRefusal: Equatable, Sendable {
    let reports: [String]

    init(detail: FedJSONValue?) {
        guard case let .object(fields)? = detail, case let .array(reports)? = fields.dictionary["reports"] else {
            self.reports = []
            return
        }
        self.reports = reports.compactMap { report in
            if case let .string(name) = report, !name.isEmpty { return name }
            guard case let .object(row) = report,
                  case let .string(name)? = row.dictionary["name"], !name.isEmpty else { return nil }
            return name
        }
    }

    func sentence(name: String) -> String {
        if reports.isEmpty { return String(localized: .Asks.retireReports(name: name)) }
        return String(localized: .Asks.retireReportsNamed(name: name, reports: reports.joined(separator: ", ")))
    }
}

struct HireProposalPlace: Equatable {
    var project: String? = nil
    var workspace: String? = nil
    var supervisor: String? = nil
}

struct RetireProposalFacts: Equatable {
    var purpose: String? = nil
    var place: String? = nil
    var supervisor: String? = nil
}

enum HireDecisionOutcome: Equatable {
    case hired, declined, retired, retireTargetMerged, notRetired
    case hireStopped(code: String?, resultAgentId: String?)
    case retireRefused(HireRetireRefusal)
    case closed, waiting

    init(ask: AskRequest, proposal: HireDecision, refusal: HireRetireRefusal?) {
        if proposal.action == "retire", let refusal { self = .retireRefused(refusal); return }
        if ask.answer == "Decline" { self = .declined; return }
        if ask.isPending || ask.answer == "Approve" && ask.resolution == nil { self = .waiting; return }
        switch (proposal.action, ask.resolution) {
        case ("hire", "started"), ("hire", "approved_with_changes"): self = .hired
        case ("retire", "retired"): self = .retired
        case ("retire", "retire_target_merged"): self = .retireTargetMerged
        case ("retire", "has_reports"): self = .retireRefused(.init(detail: nil))
        case ("retire", _): self = .notRetired
        case ("hire", let code?) where ask.answer == "Approve":
            self = .hireStopped(code: code, resultAgentId: proposal.resultAgentId)
        default: self = .closed
        }
    }

    func sentence(name: String, hireFailure: (String?) -> String) -> String? {
        switch self {
        case .hired: String(localized: .Asks.hireDone(name: name))
        case .declined: String(localized: .Asks.hireDeclined)
        case .retired: String(localized: .Asks.retireDone(name: name))
        case .retireTargetMerged: String(localized: .Asks.retireMerged(name: name))
        case .notRetired: String(localized: .Asks.retireNot(name: name))
        case let .hireStopped(code, _): String(localized: .Asks.hireStopped(why: hireFailure(code)))
        case let .retireRefused(refusal): refusal.sentence(name: name)
        case .closed: String(localized: .Asks.cantNotOpen)
        case .waiting: nil
        }
    }
}
