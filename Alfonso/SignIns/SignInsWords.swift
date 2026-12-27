import Foundation

/// The Sign-ins & keys pages' words. They are Desktop's (its `words.md` and
/// approved frames) wherever the state is the same, and the phone design's
/// own lines for its own states and refusals. The vault's `message` and a
/// row's provider text are never shown.
enum SignInsWords {
    static let title = String(localized: .SignIns.signInsTitle)
    static let signedInAs = String(localized: .SignIns.signInAs)
    static let plan = String(localized: .SignIns.signInPlan)
    static let cost = String(localized: .SignIns.signInCost)
    static let accessYouGave = String(localized: .SignIns.signInAccess)
    static let signIn = String(localized: .SignIns.signInLabel)
    static let keptOn = String(localized: .SignIns.signInKeptOn)
    static let signOut = String(localized: .SignIns.signInSignOut)
    static let turnBackOn = String(localized: .SignIns.signInTurnOn)
    static let removeAccess = String(localized: .SignIns.signInRemoveAccess)
    static let listUnreadable = String(localized: .SignIns.signInsListUnreadable)
    static let empty = String(localized: .SignIns.signInsEmpty)
    static let linkedServices = String(localized: .SignIns.signInServices)
    static let noSignInServices = String(localized: .SignIns.signInsServicesNoSignIn)
    static let otherServices = String(localized: .SignIns.signInsOtherServices)
    static let searchPrompt = String(localized: .SignIns.signInsSearch)
    static let unifiedEmpty = String(localized: .SignIns.signInsNothingYet)
    static let noLongerAvailable = String(localized: .SignIns.signInGone)
    static let savedChange = String(localized: .SignIns.signInSaved)
    static let unconfirmedChange = String(localized: .SignIns.signInUnconfirmed)
    static let refresh = String(localized: .SignIns.quotasRefresh)

    static func nothingMatches(_ query: String) -> String {
        String(localized: .SignIns.signInsNoMatch(query: query.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
    static func manageOn(_ computer: String) -> String { String(localized: .SignIns.signInManageOn(computer: computer)) }
    static func onlyOn(_ computer: String) -> String { String(localized: .SignIns.signInOnlyOn(computer: computer)) }
    static func sourceOffline(_ computer: String) -> String { String(localized: .SignIns.setupComputerAway(computer: computer)) }
    static func sourceIncomplete(_ computer: String) -> String { String(localized: .SignIns.signInsSomeUnreadOn(computer: computer)) }

    static func phoneAccessOff(_ computer: String) -> String { String(localized: .SignIns.signInsPhoneAccessOff(computer: computer)) }

    static func delete(_ name: String) -> String { String(localized: .SignIns.signInDelete(name: name)) }

    static func readOnly(computer: String) -> String { String(localized: .SignIns.signInReadOnly(computer: computer)) }

    static func heading(_ group: SignInGroup) -> String {
        switch group {
        case .aiModels: String(localized: .SignIns.signInsModels)
        case .search: String(localized: .SignIns.signInsSearching)
        case .cloud: String(localized: .SignIns.signInsCloud)
        case .communication: String(localized: .SignIns.signInsCommunication)
        case .other: String(localized: .SignIns.signInsOther)
        }
    }

    static func problem(_ problem: SignInReadProblem) -> String {
        switch problem {
        case .notRunning: String(localized: .SignIns.signInVaultNotRunning)
        case .noAnswer: String(localized: .SignIns.signInVaultNoAnswer)
        case .unreachable: String(localized: .SignIns.signInVaultUnreachable)
        }
    }

    // MARK: Rows

    /// The line under a key's name: "API key · work · added 2 Sep".
    static func keyLine(label: String?, added: Date?) -> String {
        var parts = [String(localized: .SignIns.signInApiKey)]
        if let label, !label.isEmpty { parts.append(label) }
        if let added { parts.append(String(localized: .SignIns.signInAdded(date: SignInsDates.day(added)))) }
        return parts.joined(separator: " · ")
    }

    static func copyLine(computer: String?) -> String {
        String(localized: .SignIns.signInCopy(computer: computer))
    }

    /// A row's state line in the list, or nil for a working row.
    static func stateLine(_ state: SignInState) -> String? {
        switch state {
        case .ok: nil
        case .needsSignIn: String(localized: .SignIns.signInNeeds)
        case .keyRefused: String(localized: .SignIns.signInRefused)
        case .signedOut: String(localized: .SignIns.signInSignedOut)
        case .damaged: String(localized: .SignIns.signInDamaged)
        case .other: String(localized: .SignIns.signInNotWorking)
        }
    }

    /// A state's note on the sign-in's own page.
    static func stateNote(_ state: SignInState) -> String? {
        switch state {
        case .ok: nil
        case .needsSignIn: String(localized: .SignIns.signInNeedsNote)
        case .keyRefused: String(localized: .SignIns.signInRefusedNote)
        case .signedOut: String(localized: .SignIns.signInSignedOutNote)
        case .damaged: String(localized: .SignIns.signInDamagedNote)
        case .other: String(localized: .SignIns.signInOtherNote)
        }
    }

    /// What the phone can't do for a state, and where it is done instead.
    static func elsewhere(_ state: SignInState, computer: String) -> String? {
        switch state {
        case .needsSignIn: String(localized: .SignIns.signInAgainOn(computer: computer))
        case .keyRefused: String(localized: .SignIns.signInReplaceOn(computer: computer))
        default: nil
        }
    }

    static func conditionLine(_ reason: SignInConditionReason, provider: String, name: String) -> String {
        switch reason {
        case .verificationRequired: String(localized: .SignIns.signInConfirm(provider: provider))
        case .ineligible: String(localized: .SignIns.signInIneligible(provider: provider, name: name))
        case .other: String(localized: .SignIns.signInProblem)
        }
    }

    static func conditionNote(_ reason: SignInConditionReason, provider: String) -> String {
        switch reason {
        case .verificationRequired: String(localized: .SignIns.signInConfirmNote(provider: provider))
        case .ineligible: String(localized: .SignIns.signInIneligibleNote(provider: provider))
        case .other: String(localized: .SignIns.signInProblemNote)
        }
    }

    static func conditionLink(_ reason: SignInConditionReason, provider: String) -> String {
        switch reason {
        case .verificationRequired, .ineligible: String(localized: .SignIns.signInOpenProvider(provider: provider))
        case .other: String(localized: .SignIns.signInOpenPage)
        }
    }

    static func conditionFix(_ reason: SignInConditionReason) -> String {
        switch reason {
        case .verificationRequired: String(localized: .SignIns.signInConfirmedIt)
        case .ineligible, .other: String(localized: .SignIns.signInTryIt)
        }
    }

    // MARK: Plan and cost

    /// The plan's value: its name as written, and "found by the vault" when
    /// the vault found it rather than the person setting it.
    static func plan(_ plan: SignInRow.Plan) -> String? {
        guard let name = plan.name ?? plan.tier, !name.isEmpty else { return nil }
        return plan.source == "operator" ? name : String(localized: .SignIns.signInPlanFound(name: name))
    }

    static func cost(_ basis: SignInChargeBasis?, chosen: Bool) -> String {
        let value: String
        switch basis {
        case .coveredByPlan?: value = coveredByPlan
        case .payPerUse?: value = payPerUse
        case .other?, nil: return String(localized: .SignIns.signInCostUnknown)
        }
        return chosen ? value : String(localized: .SignIns.signInCostDefault(value: value))
    }

    static func costTitle(_ name: String) -> String { String(localized: .SignIns.signInCostTitle(name: name)) }
    static let useTheDefault = String(localized: .SignIns.signInDefault)
    static let useTheDefaultDetail = String(localized: .SignIns.signInDefaultText)
    static let payPerUse = String(localized: .SignIns.signInPerUse)
    static let payPerUseDetail = String(localized: .SignIns.signInPerUseText)
    static let coveredByPlan = String(localized: .SignIns.signInByPlan)
    static let coveredByPlanDetail = String(localized: .SignIns.signInByPlanText)
    static let save = String(localized: .SignIns.signInSave)
    static let cancel = String(localized: .SignIns.cancel)
    static let costNote = String(localized: .SignIns.signInCostNote)

    /// The warning when a save drops the person's monthly allowance, in
    /// Desktop's words: "Saving removes the $5.00 monthly allowance." in US
    /// dollars, otherwise "Saving removes the monthly allowance of 1,000
    /// requests."
    static func removesAllowance(_ allowance: SignInAllowance) -> String {
        if let dollars = self.allowance(allowance) { return String(localized: .SignIns.signInLosesDollars(amount: dollars)) }
        let value = decimal(allowance.amount)
        let amount = value.map { grouped($0, fractionDigits: 0...fractionDigits(allowance.amount), fallback: allowance.amount) }
            ?? allowance.amount
        let count = value.map(formCount) ?? 2
        return switch allowance.unit {
        case "token": String(localized: .SignIns.signInLosesTokens(amount: amount, count: count))
        case "second": String(localized: .SignIns.signInLosesSeconds(amount: amount, count: count))
        case "character": String(localized: .SignIns.signInLosesCharacters(amount: amount, count: count))
        case "image": String(localized: .SignIns.signInLosesImages(amount: amount, count: count))
        case "request": String(localized: .SignIns.signInLosesRequests(amount: amount, count: count))
        case "result": String(localized: .SignIns.signInLosesResults(amount: amount, count: count))
        case "video": String(localized: .SignIns.signInLosesVideos(amount: amount, count: count))
        case "utf8_byte": String(localized: .SignIns.signInLosesBytes(amount: amount, count: count))
        case "utf16_unit": String(localized: .SignIns.signInLosesTextUnits(amount: amount, count: count))
        // A unit this build doesn't name is shown as the vault wrote it, with no plural.
        default: String(localized: .SignIns.signInLosesOtherUnit(amount: amount, unit: allowance.unit))
        }
    }

    /// An allowance in US dollars, "$1,250.00" (whole cents, digits grouped),
    /// or nil for one that counts something else.
    static func allowance(_ allowance: SignInAllowance) -> String? {
        guard allowance.unit == "usd", let value = decimal(allowance.amount) else { return nil }
        return "$" + grouped(value, fractionDigits: 2...2, fallback: allowance.amount)
    }

    /// The number that picks the form of a unit's name. A catalog takes only
    /// whole numbers, so a fraction such as 1.5 picks the form for two: the
    /// singular belongs to exactly one.
    private static func formCount(_ value: Decimal) -> Int {
        let whole = NSDecimalNumber(decimal: value).intValue
        return Decimal(whole) == value ? whole : 2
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
    static let plansWithdrawn = String(localized: .SignIns.signInPlansWithdrawn)
    static let costWithdrawn = String(localized: .SignIns.signInCostWithdrawn)
    static let pricesUnchecked = String(localized: .SignIns.signInWhyPrices)
    static let pricesChanged = String(localized: .SignIns.signInWhyPricesChanged)
    /// Shown before the person drops their own cost setting while the model
    /// list is withdrawn: the vault then has no list to work a default from.
    static let removesCostWhileWithdrawn =
        String(localized: .SignIns.signInLeavesUnknown)

    static func planTitle(_ name: String) -> String { String(localized: .SignIns.signInPlanTitle(name: name)) }
    static func planFound(_ plan: String) -> String { String(localized: .SignIns.signInVaultFound(plan: plan)) }
    static let foundByTheVault = String(localized: .SignIns.signInFoundBadge)
    static let setThisPlan = String(localized: .SignIns.signInSetPlan)
    static let letTheVaultFindIt = String(localized: .SignIns.signInLetFind)

    // MARK: Copies

    static func keptOn(_ computer: String?) -> String { computer ?? anotherComputer }

    static func homeCheck(_ state: String?) -> String {
        switch state {
        case "done": String(localized: .SignIns.signInHomeChecked)
        case "needed": String(localized: .SignIns.signInHomeProblem)
        default: String(localized: .SignIns.signInHomeNotYet)
        }
    }

    static func changesHappen(on computer: String?) -> String {
        computer.map { String(localized: .SignIns.signInChangesOn(computer: $0)) } ?? String(localized: .SignIns.signInChangesElsewhere)
    }

    // MARK: Versions

    static func versions(_ count: Int) -> String { String(localized: .SignIns.signInVersions(count: count)) }
    static func chooseTitle(_ name: String) -> String { String(localized: .SignIns.signInVersionTitle(name: name)) }
    static let chooseIntro = String(localized: .SignIns.signInVersionsIntro)
    static let chooseOutcome = String(localized: .SignIns.signInVersionsOutcome)
    static let chooseOffline = String(localized: .SignIns.signInVersionsOffline)
    static let inUseHere = String(localized: .SignIns.signInInUse)
    static let keepSelected = String(localized: .SignIns.signInVersionsKeep)
    static let anotherComputer = String(localized: .SignIns.signInAnotherComputer)
    static func created(_ date: Date) -> String { String(localized: .SignIns.signInCreated(date: SignInsDates.moment(date))) }

    // MARK: Refusals

    /// The one plain sentence shown under the card whose change was refused.
    /// `name` is nil when no single row is known, so the sentence speaks of the whole list.
    /// `reviewedSet` says whether the refused request named versions of a
    /// synced key: the vault answers a stale set of versions with `not_found`,
    /// which then means the key changed, not that it is gone.
    static func refusal(_ refusal: SignInRefusal, name: String?, computer: String, home: String?,
                        reviewedSet: Bool) -> String {
        let changed = String(localized: .SignIns.signInWhyChanged(name: name))
        return switch refusal.code {
        case .approvalDeclined: String(localized: .SignIns.signInWhyDeclined)
        case .approvalUnavailable: String(localized: .SignIns.signInWhyTimedOut)
        case .homeElsewhere: home.map { String(localized: .SignIns.signInWhyElsewhere(computer: $0)) } ?? String(localized: .SignIns.signInWhyElsewhereUnknown)
        case .rowChanged: changed
        case .notFound: reviewedSet ? changed : String(localized: .SignIns.signInWhyGone)
        case .syncConflictUnresolved: String(localized: .SignIns.signInWhyConflict)
        case .syncNotReady(.savedKeys): String(localized: .SignIns.signInWhySavedKeysOff(computer: computer))
        case .syncNotReady(.signIns): String(localized: .SignIns.signInWhySignInsOff(computer: computer))
        case .syncNotReady(nil): String(localized: .SignIns.signInWhySync(computer: computer))
        case .pairingUnavailable: String(localized: .SignIns.signInWhyPairing(computer: computer))
        case .phoneNotRegistered: String(localized: .SignIns.signInWhyNotListed(computer: computer))
        case .phoneAccessOff: phoneAccessOff(computer)
        case .phoneNotAttested: String(localized: .SignIns.signInWhyAppUnproven)
        case .invalidParams: String(localized: .SignIns.signInWhyInvalid)
        case .storeError: String(localized: .SignIns.signInWhyStore)
        case .needsReauth: String(localized: .SignIns.signInWhySignIn)
        case .other: String(localized: .SignIns.signInWhyOther)
        }
    }

    // MARK: Keeping something on one computer

    static func keepOnlyOn(_ computer: String) -> String { String(localized: .SignIns.signInKeepOnlyOn(computer: computer)) }
    static let keepOnOneComputer = String(localized: .SignIns.signInKeepOnOne)
    static let keepOnOneComputerMenu = String(localized: .SignIns.signInKeepOnOneMenu)
    static let shareWithAll = String(localized: .SignIns.signInShareWithAll)
    static func whichComputerKeeps(_ name: String) -> String { String(localized: .SignIns.signInWhichKeeps(name: name)) }
    static let othersDeleteIt = String(localized: .SignIns.signInOthersDelete)
    static let notConnected = String(localized: .SignIns.journeyAway)
    static let changedMeanwhile = String(localized: .SignIns.signInChangedMeanwhile)

    /// The sentence for a refused "Keep only on …" or "Share with all your
    /// computers", for a key and for a Fonso's secret alike. A code that means
    /// the same as for the other changes says the same as there.
    static func oneComputerRefusal(_ refusal: SignInRefusal, name: String?, computer: String, home: String? = nil) -> String {
        switch refusal.code {
        case .syncNotReady: String(localized: .SignIns.signInSharingOff(computer: computer))
        // `computer` is the one that refused, and the refusal means that its own software is too old.
        case .other("sync_update_needed"): String(localized: .SignIns.signInUpdateComputer(computer: computer))
        case .rowChanged, .notFound, .other("statement_outdated"): changedMeanwhile
        case .phoneNotRegistered: String(localized: .SignIns.signInPhoneUnknown(computer: computer))
        default: Self.refusal(refusal, name: name, computer: computer, home: home, reviewedSet: false)
        }
    }

    static func openOn(_ computer: String) -> String { String(localized: .SignIns.signInOpenOn(computer: computer)) }
    static let chooseVersion = String(localized: .SignIns.signInChooseVersion)
}

extension SignInRefusal {
    /// A page's sentence about this refusal, or the vault's reason in its place. For a change, that nothing was changed stays before
    /// the reason.
    func note(_ text: String, isChange: Bool, on computer: String) -> TroubleNote {
        TroubleNote(text, reason(isChange: isChange, on: computer))
    }

    func reason(isChange: Bool, on computer: String) -> TroubleNote.Reason? {
        guard takesReason else { return nil }
        let lead = isChange ? String(localized: .SignIns.signInNotChanged) + " " : nil
        return causes.map { .init(causes: $0, module: SignInsWire.moduleID, computer: computer, changes: isChange, lead: lead) }
    }

    /// False where the app's own sentence knows more than a reason: what became of the change, which sign-in or computer it's about,
    /// or where the person can put it right.
    private var takesReason: Bool {
        switch code {
        case .approvalDeclined, .approvalUnavailable, .homeElsewhere, .rowChanged, .notFound, .syncConflictUnresolved, .syncNotReady,
             .phoneNotRegistered, .phoneNotAttested, .phoneAccessOff: false
        case .pairingUnavailable, .invalidParams, .storeError, .needsReauth, .other: true
        }
    }
}

extension PlanPrices {
    /// The name of a priced plan Model Catalog keeps no vendor name for, such
    /// as OpenAI's `pro_100`, in Desktop's words: "OpenAI, $100 a month".
    /// A row whose price doesn't read as an amount for a period is named by
    /// its tier id; no vendor name is guessed from the tier.
    static func unnamedPlan(_ plan: Plan) -> String {
        guard let price = plan.price, let period = price.period, !period.isEmpty else { return plan.tier }
        let provider = plan.providerName ?? plan.providerID
        return switch period {
        case "month": String(localized: .SignIns.signInPlanByMonth(provider: provider, price: amount(price)))
        case "year": String(localized: .SignIns.signInPlanByYear(provider: provider, price: amount(price)))
        default: String(localized: .SignIns.signInPlanByPeriod(provider: provider, price: amount(price), period: period))
        }
    }
}

/// The dates the pages show, in the person's time zone and language: "2 Sep"
/// for when a key was added and "14 Dec 2026 at 10:42" for when a version was saved.
enum SignInsDates {
    /// Its no-break spaces keep the day on one line.
    static func day(_ date: Date, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        SentenceValues(locale: locale, timeZone: timeZone).day(date, month: .abbreviated, year: .never)
            .replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    static func moment(_ date: Date, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        SentenceValues(locale: locale, timeZone: timeZone).dayAndTime(date, year: .always)
    }

    static func date(ms: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(ms) / 1_000) }
}
