import Foundation
import os
import SubcFed
import UIKit

/// What pressing an account's saved reset came to.
///
/// insula's `usage.use_saved_reset` answers with an outcome or refuses with a
/// code. Only a lost or unreadable reply leaves it unknown whether a reset was
/// used.
enum SavedResetOutcome: Equatable, Sendable {
    /// The account's usage starts over, or an older reply has no decision time.
    case reset
    /// The request repeats an earlier reset; no saved reset was used by this hold.
    case replayedReset(redeemedAt: Date)
    /// The account had no saved reset left.
    case noCredit
    /// No limit was reached, so no saved reset was used.
    case nothingToReset
    /// An outcome this build doesn't know. The computer did answer, so the
    /// request is settled.
    case unknownOutcome(String)
    /// The computer refused, with insula's code.
    case refused(code: String)
    /// The account was reset less than 30 minutes ago, at `lastResetAt` when
    /// insula's refusal says (`recently_reset`).
    case recentlyReset(lastResetAt: Date?, cooldownUntil: Date? = nil)
    /// The provider turned the reset down. Codex keeps its existing excerpt;
    /// Claude uses only the result and reason codes to choose local wording.
    case providerRefused(said: String?, result: String? = nil, reason: String? = nil)
    /// The request never reached the computer, so nothing was used.
    case notSent
    /// The reply was lost or couldn't be read: the reset may have been used.
    case unconfirmed

    init(outcome: String) {
        switch outcome {
        case "reset", "already_redeemed": self = .reset
        case "no_credit": self = .noCredit
        case "nothing_to_reset": self = .nothingToReset
        default:
            QuotasModel.log.info("Unknown saved reset outcome: \(outcome, privacy: .private)")
            self = .unknownOutcome(outcome)
        }
    }

    /// Compares the computer's decision time with this hold, allowing two minutes of clock skew.
    init(reply: Data, sentAt: Date? = nil, expectedPersonId: String? = nil) {
        struct Reply: Decodable {
            let outcome: String
            let redeemedAt: String?
            let personId: String?

            enum CodingKeys: String, CodingKey {
                case outcome, redeemedAt, personId
            }

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                outcome = try container.decode(String.self, forKey: .outcome)
                redeemedAt = try? container.decode(String.self, forKey: .redeemedAt)
                personId = try? container.decode(String.self, forKey: .personId)
            }
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: reply) else {
            self = .unconfirmed
            return
        }
        if let expectedPersonId, reply.personId?.utf8.elementsEqual(expectedPersonId.utf8) != true {
            self = .unconfirmed
            return
        }
        self.init(outcome: reply.outcome)
        if reply.outcome == "reset", let sentAt, let text = reply.redeemedAt,
           let redeemedAt = Self.decisionDate(text),
           sentAt.timeIntervalSince(redeemedAt) > 120 {
            self = .replayedReset(redeemedAt: redeemedAt)
        }
    }

    /// Sorts a failed call by its error's type and code, never its wording.
    /// Two refusals carry facts in their detail, which the sentence uses.
    init(failure error: Error) {
        if let code = error.managementCode {
            QuotasModel.log.info("Saved reset refused: \(code, privacy: .private)")
            let detail = error.managementDetail.flatMap { value -> FedJSONObject? in
                if case let .object(object) = value { return object }
                return nil
            }
            switch code {
            case "recently_reset":
                self = .recentlyReset(lastResetAt: Self.text(detail?["last_reset_at"]).flatMap(Self.date(rfc3339:)),
                                      cooldownUntil: Self.text(detail?["cooldown_until"]).flatMap(Self.date(rfc3339:)))
            case "provider_refused":
                self = .providerRefused(said: Self.text(detail?["excerpt"]),
                                        result: Self.text(detail?["result"]), reason: Self.text(detail?["reason"]))
            default:
                self = .refused(code: code)
            }
        } else if SendFailureDisposition(error) == .notEnqueued {
            self = .notSent
        } else {
            self = .unconfirmed
        }
    }

    /// Whether the computer settled the request, so a later press is a new
    /// request with a new id. A lost reply and a request that never left keep
    /// it open, and so does `provider_unavailable`, which insula's contract
    /// says to repeat under the same request id.
    var settlesRequest: Bool {
        switch self {
        case .reset, .replayedReset, .noCredit, .nothingToReset, .unknownOutcome, .recentlyReset, .providerRefused: true
        case let .refused(code): code != "provider_unavailable"
        case .notSent, .unconfirmed: false
        }
    }

    /// Whether the account sheet still offers the button afterwards. A used
    /// reset, an account with none left, or a refusal another press can't
    /// change takes it away until the sheet opens again.
    var allowsAnotherPress: Bool {
        switch self {
        case .reset, .noCredit: false
        case let .refused(code): !["forbidden", "unknown_account", "unsupported_provider", "person_required"].contains(code)
        default: true
        }
    }

    /// The sentence the account sheet shows for the outcome.
    var message: String { message(locale: .current, timeZone: .current) }

    /// The sentence, with times written for `locale` and `timeZone`.
    func message(locale: Locale, timeZone: TimeZone, computerName: String? = nil, provider: String = "codex") -> String {
        let company = provider == "claude" ? "Anthropic" : "OpenAI"
        let login = provider == "claude" ? "Claude" : "Codex"
        let values = SentenceValues(locale: locale, timeZone: timeZone)
        return switch self {
        case .reset:
            String(localized: .Quotas.quotaResetDone)
        case let .replayedReset(redeemedAt):
            String(localized: .Quotas.quotaResetEarlier(time: values.day(redeemedAt, month: .abbreviated, year: .never)))
        case .noCredit:
            String(localized: .Quotas.quotaResetNoneLeft)
        case .nothingToReset:
            String(localized: .Quotas.quotaResetNothing)
        case .unknownOutcome:
            String(localized: .Quotas.quotaResetNotUnderstood(computer: computerName))
        case let .recentlyReset(_, until?):
            String(localized: .Quotas.quotaResetCooldown(time: values.time(until)))
        case let .recentlyReset(at?, nil):
            String(localized: .Quotas.quotaResetRecentlyAt(time: values.time(at),
                again: values.time(at.addingTimeInterval(30 * 60))))
        case .recentlyReset(nil, nil), .refused(code: "recently_reset"):
            String(localized: .Quotas.quotaResetRecently)
        case let .providerRefused(_, result, reason) where provider == "claude":
            result == "ineligible"
                ? (reason == "tier" ? String(localized: .Quotas.quotaResetNotForPlan) : String(localized: .Quotas.quotaResetAnthropicNo))
                : String(localized: .Quotas.quotaResetAnthropicRefused)
        case let .providerRefused(said?, _, _):
            String(localized: .Quotas.quotaResetOpenaiSaid(reason: said))
        case .providerRefused(nil, _, _), .refused(code: "provider_refused"):
            String(localized: .Quotas.quotaResetRefused(company: company))
        case .refused(code: "provider_unavailable"):
            String(localized: .Quotas.quotaResetSilent(company: company))
        case .refused(code: "forbidden"):
            String(localized: .Quotas.quotaResetForbidden)
        case .refused(code: "unknown_account"):
            String(localized: .Quotas.quotaResetGone(computer: computerName, login: login))
        case .refused(code: "unsupported_provider"):
            provider == "claude" ? String(localized: .Quotas.quotaResetNotHere) : String(localized: .Quotas.quotaResetCodexOnly)
        case .refused:
            String(localized: .Quotas.quotaResetRefused(company: computerName))
        case .notSent:
            String(localized: .Quotas.quotaResetNotReached(computer: computerName))
        case .unconfirmed:
            String(localized: .Quotas.quotaResetUnsure)
        }
    }

    /// A detail member's text, on one line and trimmed; nil when it's absent,
    /// empty or not text.
    private static func text(_ value: FedJSONValue?) -> String? {
        guard case let .string(text)? = value else { return nil }
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : line
    }

    /// The whole timestamp must be readable, not just a valid prefix before trailing text.
    private static func decisionDate(_ text: String) -> Date? {
        guard text.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{1,9}(?:Z|[+-][0-9]{2}:[0-9]{2})\z"#,
                         options: .regularExpression) != nil else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    /// An RFC 3339 time, such as insula's `2026-07-14T11:48:00.000000000+00:00`.
    /// Its fraction of a second is dropped, which the sentence doesn't show.
    static func date(rfc3339 text: String) -> Date? {
        let whole = text.replacingOccurrences(of: #"\.[0-9]+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: whole)
    }
}

/// What a hold came to, with the reason that the computer gives for it. The outcome alone decides whether a reset counts as used, refused
/// or unknown and whether the request stays open. The causes are only words about it.
struct SavedResetAnswer: Sendable {
    let outcome: SavedResetOutcome
    /// Nil when the app's own sentence says it better, and when the answer wasn't accepted as one about this request: then nobody
    /// knows what happened.
    private(set) var causes: Trouble.Causes?

    init(_ outcome: SavedResetOutcome) { self.outcome = outcome }

    init(reply: Data, sentAt: Date?, expectedPersonId: String?) {
        outcome = SavedResetOutcome(reply: reply, sentAt: sentAt, expectedPersonId: expectedPersonId)
        if outcome.takesReason { causes = Trouble.Causes(object: reply) }
    }

    init(failure error: any Error) {
        outcome = SavedResetOutcome(failure: error)
        guard outcome.takesReason, let detail = try? error.managementDetail?.jsonData() else { return }
        let refusal = error.unwrappingUndispatched
        let message: String?
        if case let .moduleError(_, said, _, _) = refusal.managementFedFailure {
            message = said
        } else {
            message = (refusal as? ManagementCallError)?.message
        }
        causes = Trouble.Causes(object: detail, message: message)
    }
}

extension SavedResetOutcome {
    /// Whether the computer's reason stands in the place of ``message(locale:timeZone:computerName:provider:)``.
    fileprivate var takesReason: Bool {
        switch self {
        // The app's own sentence names the account's plan, and the reason only says that the provider refused.
        case .providerRefused(_, "ineligible"?, "tier"?): false
        // While the request is open, the next hold repeats the same request, which can't use a second reset. The app's own sentence
        // promises that, and it's truer here than the general doubt of a reason, which says to look before trying again.
        case .noCredit, .nothingToReset, .unknownOutcome, .refused, .recentlyReset, .providerRefused: settlesRequest
        case .reset, .replayedReset, .notSent, .unconfirmed: false
        }
    }
}

/// A reset request ID is only safe to repeat on the computer it was sent to.
enum SavedResetRouting {
    struct ComputerState {
        let id: String
        let hasOpenRequest: Bool
        let inFlight: Bool
    }

    /// States are in pairing order. Leftover open requests take their turns in that order:
    /// the request's send time can change on each retry and can't give a stable order.
    static func computerID(reading: String, states: [ComputerState]) -> String {
        states.first(where: \.inFlight)?.id ?? states.first(where: \.hasOpenRequest)?.id ?? reading
    }
}

/// The request id of each saved-reset press its computer hasn't settled,
/// kept across launches.
///
/// The computer's quota service records each request ID's outcome and answers a fresh repeat with it,
/// so another hold can recover a lost reply instead of spending a new reset.
/// The ID and time are written before sending, so a relaunch mid-hold can't lose them.
/// The record is dropped when settled or after a day, when a restored computer may no longer know it.
struct SavedResetRequests {
    static let defaultsKey = "quotas.savedResetOpenRequests"
    static let effectsKey = "quotas.savedResetOpenEffects"
    let defaults: UserDefaults
    var now: () -> Date = Date.init

    struct Request: Equatable {
        let id: String
        let kind: String?
        let sentAt: Date

        func params(provider: String, account: String, personId: String? = nil) -> [String: any Sendable] {
            var params: [String: any Sendable] = ["provider": provider, "account": account, "request_id": id]
            if let personId { params["person_id"] = personId }
            if provider == "claude", let kind { params["kind"] = kind }
            return params
        }
    }

    func openRequest(for account: String, at date: Date? = nil, exactKey: Bool = false) -> Request? {
        let open = defaults.dictionary(forKey: Self.defaultsKey)
        let value = exactKey ? open?.first(where: { $0.key.utf8.elementsEqual(account.utf8) })?.value : open?[account]
        guard let value else { return nil }
        let time = date ?? now()
        // A restored computer might have forgotten the ID. Don't offer to replay a day-old request.
        guard let record = value as? [String: Any], let id = record["id"] as? String,
              let text = record["sentAt"] as? String, let seconds = Double(text), seconds.isFinite,
              time.timeIntervalSince1970 - seconds < 24 * 60 * 60 else {
            settle(account)
            return nil
        }
        return Request(id: id, kind: record["kind"] as? String, sentAt: Date(timeIntervalSince1970: seconds))
    }

    /// The accounts whose reset was sent and never answered.
    var openAccounts: [String] {
        (defaults.dictionary(forKey: Self.defaultsKey) ?? [:]).keys.sorted().filter { openRequest(for: $0) != nil }
    }

    /// A different kind must wait for the account's open request to settle.
    func request(for account: String, kind: String?, sendingAt: Date? = nil) -> Request? {
        let time = sendingAt ?? now()
        let existing = openRequest(for: account, at: time)
        if let existing {
            guard existing.kind == kind else { return nil }
            if sendingAt == nil { return existing }
        } else {
            forgetEffect(for: account)
        }
        var open = defaults.dictionary(forKey: Self.defaultsKey) ?? [:]
        // insula takes 8 to 128 ASCII letters, digits or hyphens.
        let id = existing?.id ?? "ckios-" + UUID().uuidString.lowercased()
        // Write the ID and hold time together; a record without the time is expired.
        var record = ["id": id, "sentAt": String(time.timeIntervalSince1970)]
        record["kind"] = kind
        open[account] = record
        defaults.set(open, forKey: Self.defaultsKey)
        // The time as a later launch reads it: the seconds that were written, not the ones that were rounded.
        return Request(id: id, kind: kind, sentAt: Date(timeIntervalSince1970: time.timeIntervalSince1970))
    }

    func requestID(for account: String) -> String {
        request(for: account, kind: nil)!.id
    }

    func effect(for account: String, at date: Date? = nil) -> String? {
        guard openRequest(for: account, at: date) != nil else { return nil }
        return (defaults.dictionary(forKey: Self.effectsKey) as? [String: String])?[account]
    }

    func rememberEffect(_ effect: String, for account: String) {
        var effects = defaults.dictionary(forKey: Self.effectsKey) as? [String: String] ?? [:]
        effects[account] = effect
        defaults.set(effects, forKey: Self.effectsKey)
    }

    func settle(_ account: String) {
        var open = defaults.dictionary(forKey: Self.defaultsKey) ?? [:]
        open.removeValue(forKey: account)
        defaults.set(open, forKey: Self.defaultsKey)
        forgetEffect(for: account)
    }

    private func forgetEffect(for account: String) {
        var effects = defaults.dictionary(forKey: Self.effectsKey) as? [String: String] ?? [:]
        if effects.removeValue(forKey: account) != nil { defaults.set(effects, forKey: Self.effectsKey) }
    }
}

/// Builds the account's press-and-hold using the same tracking and haptics as other paper controls.
@MainActor
enum SavedResetControl {
    static let holdSeconds = HoldToConfirm.duration

    static func rows(remaining: Int, provider: String = "codex", kind: String? = nil,
                     computerName: String? = nil, enabled: Bool, checking: Bool = false, working: Bool = false,
                     blocked: Bool = false, showsFootnote: Bool = true, outcome: SavedResetOutcome?, trouble: Trouble? = nil,
                     width: CGFloat, category: UIContentSizeCategory = .large, open: ((TroublePlace) -> Void)? = nil,
                     action: @escaping () -> Void) -> [MenuBox] {
        var rows: [MenuBox] = []
        if enabled && (outcome?.allowsAnotherPress ?? true) {
            rows.append(button(width: width, provider: provider, kind: kind,
                               checking: checking, working: working, blocked: blocked, action: action))
            if showsFootnote {
                rows.append(.text(footnote(remaining: remaining), MenuFurnitureLayout.meta, PaperPalette.inkSoft, width: width))
            }
        }
        if let trouble {
            rows.append(TroubleView.box(trouble, look: .plain, width: width, category: category, open: open))
        } else if let outcome {
            let success = outcome == .reset
            let color = success ? PaperPalette.moss : PaperPalette.ink
            let message = outcome.message(locale: .current, timeZone: .current, computerName: computerName, provider: provider)
            let symbol = MenuBox.icon(success ? "checkmark.circle.fill" : "info.circle", size: 14, color: color)
            let inset = MenuFurnitureLayout.align(1.25)
            let text = MenuBox.text(message, .systemFont(ofSize: 14), color, width: width - symbol.size.width - 6 - inset)
            rows.append(MenuBox.line([symbol, text], gap: 6).combined(message).inset(x: inset, width: width))
        }
        return rows
    }

    static func button(width: CGFloat, provider: String = "codex", kind: String? = nil,
                       checking: Bool = false, working: Bool = false, blocked: Bool = false,
                       action: @escaping () -> Void) -> MenuBox {
        let busy = checking || working
        let title = checking ? String(localized: .Quotas.quotaChecking) : working ? String(localized: .Quotas.quotaWorking) : String(localized: .Quotas.quotaHold)
        let label = provider == "claude" ? claudeLabel(kind) : String(localized: .Quotas.quotaUseCodex)
        let hint = String(localized: .Quotas.quotaHoldHint)
        return MenuBox(size: CGSize(width: width, height: PaperHoldButton.height(width: width, category: .large))) {
            if busy || blocked {
                return SavedResetDisabledButton(title: title, label: label, hint: hint, busy: busy, blocked: blocked)
            }
            return PaperHoldButton(title, symbol: "arrow.counterclockwise", accessibilityLabel: label, hint: hint, action: action)
        }
    }

    /// What the button does to a Claude account, by the kind of the saved reset.
    private static func claudeLabel(_ kind: String?) -> String {
        switch kind {
        case "session": String(localized: .Quotas.quotaUseSession)
        case "weekly": String(localized: .Quotas.quotaUseWeekly)
        case "full": String(localized: .Quotas.quotaUseFull)
        case "model_weekly": String(localized: .Quotas.quotaUseModel)
        case nil: String(localized: .Quotas.quotaUseAny)
        default: String(localized: .Quotas.quotaUseOther)
        }
    }

    static func playFeedback(_ outcome: SavedResetOutcome) {
        Haptics.play(outcome == .reset ? .success : .warning)
    }

    static func footnote(remaining: Int) -> String {
        String(localized: .Quotas.quotaUsesCodex(count: remaining))
    }
}

private final class SavedResetDisabledButton: UIView {
    private let title: String
    private let text: UILabel
    private let mark: UIView
    private let font = MenuFurnitureLayout.rounded(15, .semibold)

    init(title: String, label: String, hint: String, busy: Bool, blocked: Bool) {
        self.title = title
        text = PaperText.label(title)
        if busy {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            mark = spinner
        } else {
            let image = UIImageView(image: UIImage(systemName: "arrow.counterclockwise", withConfiguration: UIImage.SymbolConfiguration(font: font)))
            image.tintColor = PaperPalette.ink
            mark = image
        }
        super.init(frame: .zero)
        text.font = font
        text.numberOfLines = 1
        backgroundColor = PaperPalette.amberWash
        addSubview(mark)
        addSubview(text)
        alpha = blocked ? 0.45 : 1
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = label
        accessibilityHint = hint
        accessibilityTraits = .button
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: SavedResetDisabledButton, _) in
            PaperHoldButton.border.apply(to: view.layer, traits: view.traitCollection)
        }
        PaperHoldButton.border.apply(to: layer, traits: traitCollection)
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        let markSize = mark.intrinsicContentSize
        let width = max(1, bounds.width - markSize.width - 24)
        let size = PaperText.size(title, font: font, width: width, wraps: false)
        let drawnWidth = PaperText.drawingWidth(size.width)
        let x = (bounds.width - markSize.width - 8 - drawnWidth) / 2
        mark.frame = CGRect(x: x, y: (bounds.height - markSize.height) / 2, width: markSize.width, height: markSize.height)
        text.frame = CGRect(x: x + markSize.width + 8, y: (bounds.height - size.height) / 2, width: drawnWidth, height: size.height)
    }
}

/// Only the active kind shows progress; another kind cannot be spent while its request is unsettled.
@MainActor
enum ClaudeSavedResetRows {
    static let footnote = String(localized: .Quotas.quotaUsesKind)

    struct ControlState: Equatable {
        let checking: Bool
        let blocked: Bool
    }

    static func controlState(kind: String, checkingKind: String?, workingKind: String?, canUse: Bool) -> ControlState {
        let active = checkingKind == kind || workingKind == kind
        return ControlState(checking: checkingKind == kind,
                            blocked: !active && (checkingKind != nil || workingKind != nil || !canUse))
    }

    static func kinds(saved: QuotaSavedResets, outcomes: [String: SavedResetOutcome]) -> [QuotaSavedResets.Kind] {
        var rows = saved.availableKinds
        // A refresh can remove the spent kind; leave its outcome beside that kind in Saved Resets.
        for kind in outcomes.keys where !rows.contains(where: { $0.kind == kind }) {
            rows.append(.init(kind: kind, availableCount: 0))
        }
        return rows.sorted {
            let left = QuotaSavedResets.Kind.order.firstIndex(of: $0.kind) ?? QuotaSavedResets.Kind.order.count
            let right = QuotaSavedResets.Kind.order.firstIndex(of: $1.kind) ?? QuotaSavedResets.Kind.order.count
            return left == right ? $0.kind < $1.kind : left < right
        }
    }
}
