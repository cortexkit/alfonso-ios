import Foundation

/// The Sign-ins & keys pages' words. They are Desktop's (its `words.md` and
/// approved frames) wherever the state is the same, and the phone design's
/// own lines for its own states and refusals. The vault's `message` and a
/// row's provider text are never shown.
enum SignInsWords {
    static let title = "Sign-ins & keys"
    static let signedInAs = "Signed in as"
    static let plan = "Plan"
    static let cost = "Cost"
    static let accessYouGave = "Access you gave"
    static let signIn = "Sign-in"
    static let keptOn = "Kept on"
    static let signOut = "Sign out"
    static let turnBackOn = "Turn back on"
    static let removeAccess = "Remove access"
    static let listUnreadable = "The vault’s list couldn’t be read."
    static let empty = "No sign-ins or keys yet. Add one so your Fonsos can use a model."
    static let linkedServices = "Linked services"
    static let noSignInServices = "Services that don’t need a sign-in"
    static let otherServices = "Other services"
    static let searchPrompt = "Search sign-ins and keys"
    static let unifiedEmpty = "No sign-ins, keys or services yet."
    static let noLongerAvailable = "This sign-in or key is no longer available."
    static let savedChange = "The change was saved."
    static let unconfirmedChange = "Couldn’t confirm the change."
    static let refresh = "Refresh"

    static func nothingMatches(_ query: String) -> String {
        "Nothing matches “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”."
    }
    static func manageOn(_ computer: String) -> String { "Manage on \(computer)" }
    static func onlyOn(_ computer: String) -> String { "Only on \(computer)" }
    static func sourceOffline(_ computer: String) -> String { "\(computer) isn’t answering." }
    static func sourceIncomplete(_ computer: String) -> String { "Some sign-ins, keys or services couldn’t be read on \(computer)." }

    static func phoneAccessOff(_ computer: String) -> String { "Phone access is off for the vault on \(computer)." }

    static func delete(_ name: String) -> String { "Delete \(name)…" }

    static func readOnly(computer: String) -> String { "Changes to these are made on \(computer) for now." }

    static func heading(_ group: SignInGroup) -> String {
        switch group {
        case .aiModels: "AI models"
        case .search: "Search"
        case .cloud: "Cloud services"
        case .communication: "Communication"
        case .other: "Other"
        }
    }

    static func problem(_ problem: SignInReadProblem) -> String {
        switch problem {
        case .notRunning: "The vault isn’t running right now"
        case .noAnswer: "The vault didn’t answer in time"
        case .unreachable: "The vault can’t be reached right now"
        }
    }

    // MARK: Rows

    /// The line under a key's name: "API key · work · added 2 Sep".
    static func keyLine(label: String?, added: Date?) -> String {
        var parts = ["API key"]
        if let label, !label.isEmpty { parts.append(label) }
        if let added { parts.append("added \(SignInsDates.day(added))") }
        return parts.joined(separator: " · ")
    }

    static func copyLine(computer: String?) -> String {
        computer.map { "A copy kept on \($0)" } ?? "A copy kept on another computer"
    }

    /// A row's state line in the list, or nil for a working row.
    static func stateLine(_ state: SignInState) -> String? {
        switch state {
        case .ok: nil
        case .needsSignIn: "Needs a new sign-in"
        case .keyRefused: "The provider refused this key"
        case .signedOut: "Signed out"
        case .damaged: "The vault can’t read this"
        case .other: "Not working"
        }
    }

    /// A state's note on the sign-in's own page.
    static func stateNote(_ state: SignInState) -> String? {
        switch state {
        case .ok: nil
        case .needsSignIn: "This sign-in stopped working. Nothing can use it until you sign in again."
        case .keyRefused: "The provider refused this key. Nothing can use it until you replace it."
        case .signedOut: "Signed out here. Nothing can use it until you turn it back on."
        case .damaged: "The vault can’t read this. Remove it, then sign in or add the key again."
        case .other: "The vault reports a state this app doesn’t know."
        }
    }

    /// What the phone can't do for a state, and where it is done instead.
    static func elsewhere(_ state: SignInState, computer: String) -> String? {
        switch state {
        case .needsSignIn: "Sign in again on \(computer)"
        case .keyRefused: "Replace the key on \(computer)"
        default: nil
        }
    }

    static func conditionLine(_ reason: SignInConditionReason, provider: String, name: String) -> String {
        switch reason {
        case .verificationRequired: "\(provider) wants you to confirm this account"
        case .ineligible: "\(provider) says this account can’t use \(name)"
        case .other: "There’s a problem with this sign-in"
        }
    }

    static func conditionNote(_ reason: SignInConditionReason, provider: String) -> String {
        switch reason {
        case .verificationRequired: "Nothing uses this sign-in until you confirm the account on \(provider)’s page."
        case .ineligible: "Nothing uses this sign-in. \(provider) gives no page to fix this from here."
        case .other: "Nothing uses this sign-in until the problem is fixed."
        }
    }

    static func conditionLink(_ reason: SignInConditionReason, provider: String) -> String {
        switch reason {
        case .verificationRequired, .ineligible: "Open \(provider)’s page"
        case .other: "Open the page"
        }
    }

    static func conditionFix(_ reason: SignInConditionReason) -> String {
        switch reason {
        case .verificationRequired: "I’ve confirmed it"
        case .ineligible, .other: "Try it again"
        }
    }

    // MARK: Plan and cost

    /// The plan's value: its name as written, and "found by the vault" when
    /// the vault found it rather than the person setting it.
    static func plan(_ plan: SignInRow.Plan) -> String? {
        guard let name = plan.name ?? plan.tier, !name.isEmpty else { return nil }
        return plan.source == "operator" ? name : "\(name), found by the vault"
    }

    static func cost(_ basis: SignInChargeBasis?, chosen: Bool) -> String {
        let value = switch basis {
        case .coveredByPlan?: "Covered by a plan"
        case .payPerUse?: "Pay per use"
        case .other?, nil: "Unknown"
        }
        guard basis != nil, value != "Unknown", !chosen else { return value }
        return "\(value) · Default"
    }

    static func costTitle(_ name: String) -> String { "Cost of \(name)" }
    static let useTheDefault = "Use the default"
    static let useTheDefaultDetail = "Let the vault use the plan or the type of key."
    static let payPerUse = "Pay per use"
    static let payPerUseDetail = "Spending limits apply to usage beyond any free allowance."
    static let coveredByPlan = "Covered by a plan"
    static let coveredByPlanDetail = "Use this for a subscription or an always-free key. Spending limits won’t apply to this key."
    static let save = "Save"
    static let cancel = "Cancel"
    static let costNote = "It doesn’t change your plan with the provider."

    /// The warning when a save drops the person's monthly allowance, in
    /// Desktop's words: "Saving removes the $5.00 monthly allowance." in US
    /// dollars, otherwise "Saving removes the monthly allowance of 1,000
    /// requests."
    static func removesAllowance(_ allowance: SignInAllowance) -> String {
        if let dollars = dollars(allowance) { return "Saving removes the \(dollars) monthly allowance." }
        return "Saving removes the monthly allowance of \(allowanceQuantity(allowance))."
    }

    /// An allowance's amount: "$1,250.00" in US dollars (whole cents, digits
    /// grouped), otherwise the grouped amount and the unit's name ("1,000
    /// requests").
    static func allowance(_ allowance: SignInAllowance) -> String {
        dollars(allowance) ?? allowanceQuantity(allowance)
    }

    /// The names of the units the vault's allowance can count, by wire token.
    /// The plural adds "s".
    private static let allowanceUnitNames = [
        "token": "token", "second": "second", "character": "character", "image": "image",
        "request": "request", "result": "result", "video": "video",
        "utf8_byte": "UTF-8 byte", "utf16_unit": "UTF-16 unit",
    ]

    private static func dollars(_ allowance: SignInAllowance) -> String? {
        guard allowance.unit == "usd", let value = decimal(allowance.amount) else { return nil }
        return "$" + grouped(value, fractionDigits: 2...2, fallback: allowance.amount)
    }

    /// "1,000 requests" or "1 request": the unit's name is singular only when
    /// the amount is exactly one. A unit this build doesn't name is shown as
    /// the vault wrote it, with no plural.
    private static func allowanceQuantity(_ allowance: SignInAllowance) -> String {
        let value = decimal(allowance.amount)
        let amount = value.map { grouped($0, fractionDigits: 0...fractionDigits(allowance.amount), fallback: allowance.amount) }
            ?? allowance.amount
        guard let name = allowanceUnitNames[allowance.unit] else { return "\(amount) \(allowance.unit)" }
        return "\(amount) \(value == 1 ? name : name + "s")"
    }

    private static func decimal(_ amount: String) -> Decimal? {
        Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// The digits the vault wrote after the decimal point, so grouping never
    /// rounds an amount away.
    private static func fractionDigits(_ amount: String) -> Int {
        amount.split(separator: ".", maxSplits: 1).dropFirst().first?.count ?? 0
    }

    private static func grouped(_ value: Decimal, fractionDigits: ClosedRange<Int>, fallback: String) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.minimumFractionDigits = fractionDigits.lowerBound
        formatter.maximumFractionDigits = fractionDigits.upperBound
        return formatter.string(from: NSDecimalNumber(decimal: value)) ?? fallback
    }

    // Desktop shows the same sentences. The phone's cost sheet can't change an
    // allowance, so its sentence leaves that part out.
    static let plansWithdrawn = "CortexKit no longer trusts its list of AI models and prices. "
        + "You can choose a plan when it has a verified list again."
    static let costWithdrawn = "CortexKit no longer trusts its list of AI models and prices. You can still set the cost."
    static let pricesUnchecked = "Couldn’t check the plan prices. Nothing changed. Try again."
    static let pricesChanged = "The plan list changed. Review the current prices before saving."
    /// Shown before the person drops their own cost setting while the model
    /// list is withdrawn: the vault then has no list to work a default from.
    static let removesCostWhileWithdrawn =
        "If you remove this setting, the cost will be unknown until CortexKit has a verified model list."

    static func planTitle(_ name: String) -> String { "\(name)’s plan" }
    static func planFound(_ plan: String) -> String { "The vault found \(plan). Set it yourself only if that is wrong." }
    static let foundByTheVault = "Found by the vault"
    static let setThisPlan = "Set this plan"
    static let letTheVaultFindIt = "Let the vault find it"

    // MARK: Copies

    static func keptOn(_ computer: String?) -> String { computer ?? anotherComputer }

    static func homeCheck(_ state: String?) -> String {
        switch state {
        case "done": "Checked with that computer"
        case "needed": "That computer reports a problem with it"
        default: "Not checked with that computer yet"
        }
    }

    static func changesHappen(on computer: String?) -> String {
        computer.map { "Changes happen on \($0)." } ?? "Changes happen on the computer that keeps it."
    }

    // MARK: Versions

    static func versions(_ count: Int) -> String { "\(count) versions" }
    static func chooseTitle(_ name: String) -> String { "Choose a version of \(name)" }
    static let chooseIntro = "These keys have the same name but different values."
    static let chooseOutcome = "Every computer will keep the selected version and remove the others."
    static let chooseOffline = "Offline computers will switch when they next sync."
    static let inUseHere = "In use here"
    static let keepSelected = "Keep selected version"
    static let anotherComputer = "Another computer"
    static func created(_ date: Date) -> String { "Created \(SignInsDates.moment(date))" }

    // MARK: Refusals

    /// The one plain sentence shown under the card whose change was refused.
    /// `reviewedSet` says whether the refused request named versions of a
    /// synced key: the vault answers a stale set of versions with `not_found`,
    /// which then means the key changed, not that it is gone.
    static func refusal(_ refusal: SignInRefusal, name: String, computer: String, home: String?,
                        reviewedSet: Bool) -> String {
        let changed = "\(name) changed somewhere else before your change arrived, so nothing was changed. "
            + "This page now shows the latest. Try again."
        return switch refusal.code {
        case .approvalDeclined: "You declined. Nothing was changed."
        case .approvalUnavailable: "The confirmation timed out. Nothing was changed. Try again."
        case .homeElsewhere: home.map { "This is managed on \($0)." } ?? "This is managed on the computer that keeps it."
        case .rowChanged: changed
        case .notFound: reviewedSet ? changed : "This is no longer in the vault."
        case .syncConflictUnresolved: "Two computers saved different keys under this name. Choose one first."
        case .syncNotReady(.savedKeys): "Sharing saved keys is turned off on \(computer). Turn it on there, then try again."
        case .syncNotReady(.signIns): "Sharing sign-ins is turned off on \(computer). Turn it on there, then try again."
        case .syncNotReady(nil): "\(computer) isn’t sharing keys with your other computers yet."
        case .pairingUnavailable: "\(computer) couldn’t check this phone in time. Try again."
        case .phoneNotRegistered: "\(computer) doesn’t list this phone. Pair it again from its page."
        case .phoneAccessOff: phoneAccessOff(computer)
        case .phoneNotAttested: "Only Alfonso from TestFlight or the App Store can make this change."
        case .invalidParams: "The vault didn’t accept this request."
        case .storeError: "The vault couldn’t do this. Try again."
        case .needsReauth: "Sign in again first."
        case .other: "The vault refused this."
        }
    }

    // MARK: Keeping something on one computer

    static func keepOnlyOn(_ computer: String) -> String { "Keep only on \(computer)" }
    static let keepOnOneComputer = "Keep on one computer"
    static let keepOnOneComputerMenu = "Keep on one computer…"
    static let shareWithAll = "Share with all your computers"
    static func whichComputerKeeps(_ name: String) -> String { "Which computer keeps \(name)?" }
    static let othersDeleteIt = "Your other computers delete it."
    static let notConnected = "Not connected"
    static let changedMeanwhile = "This has changed in the meantime. Look at it again."

    /// The sentence for a refused "Keep only on …" or "Share with all your
    /// computers", for a key and for a Fonso's secret alike. A code that means
    /// the same as for the other changes says the same as there.
    static func oneComputerRefusal(_ refusal: SignInRefusal, name: String, computer: String, home: String? = nil) -> String {
        switch refusal.code {
        case .syncNotReady: "Sharing between your computers is off on \(computer), so this stays there."
        // `computer` is the one that refused, and the refusal means that its own software is too old.
        case .other("sync_update_needed"): "Update CortexKit on \(computer) first."
        case .rowChanged, .notFound, .other("statement_outdated"): changedMeanwhile
        case .phoneNotRegistered: "\(computer) doesn’t know this phone any more. Pair it again under Computers."
        default: Self.refusal(refusal, name: name, computer: computer, home: home, reviewedSet: false)
        }
    }

    static func openOn(_ computer: String) -> String { "Open on \(computer)" }
    static let chooseVersion = "Choose a version…"
}

/// The dates the pages show, in the person's time zone: "2 Sep" for when a
/// key was added and "14 Dec 2026 at 10:42" for when a version was saved.
enum SignInsDates {
    static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter("d\u{00A0}MMM", timeZone: timeZone).string(from: date)
    }

    static func moment(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter("d MMM yyyy 'at' HH:mm", timeZone: timeZone).string(from: date)
    }

    static func date(ms: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(ms) / 1_000) }

    private static func formatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }
}
