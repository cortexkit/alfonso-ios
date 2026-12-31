import Foundation
import SignedKit
import SubcFed

enum ConfigurationWords {
    static let notAPermission = String(localized: .Configuration.makeupHelpNote)
    static func unavailableHere(_ computer: String) -> String { String(localized: .Configuration.makeupNotHere(computer: computer)) }
    static let toolListUnavailable = String(localized: .Configuration.makeupNotListable)
    static let changed = String(localized: .Configuration.makeupChanged)
    static let moving = String(localized: .Configuration.makeupIsMoving)
    static let runsElsewhere = String(localized: .Configuration.makeupRunsElsewhere)
    static let checking = String(localized: .Configuration.makeupCheckingSave)
    static let checkAgain = String(localized: .Configuration.makeupCheckAgain)
    static let leaveTitle = String(localized: .Configuration.makeupLeaveTitle)
    static let leave = String(localized: .Configuration.makeupLeave)
    static let stay = String(localized: .Configuration.makeupStay)
    static func leaveMessage(_ computer: String, dropsChanges: Bool) -> String {
        let unconfirmed = String(localized: .Configuration.makeupLeaveText(computer: computer))
        return dropsChanges ? unconfirmed + " " + String(localized: .Configuration.makeupLeaveDrops) : unconfirmed
    }
    static let notSaved = String(localized: .Configuration.makeupNotSaved)
    static func tooOld(_ computer: String) -> String { String(localized: .Configuration.makeupTooOld(computer: computer)) }
    /// For a change that was possible when it was made and isn't any more.
    static func notOffered(_ title: String) -> String { String(localized: .Configuration.makeupNotOffered(title: title)) }
    static func busy(_ computer: String) -> String { String(localized: .Configuration.makeupBusy(computer: computer)) }
    static let flowUnconfirmed = String(localized: .Configuration.makeupSetUpLater)
    static let abilityWithdrawalUnconfirmed = String(localized: .Configuration.makeupMayFinish)
    static let abilityChangesStayedOff = String(localized: .Configuration.makeupChangesStayedOff)
    /// A refused check covers every ability in the request, so it is said once and names none of them.
    static let checkIncomplete = String(localized: .Configuration.makeupNotVerified)

    static func abilityGrantLimit(_ limit: Int) -> String { String(localized: .Configuration.makeupAtMost(count: limit)) }
    static let skillsChanged = String(localized: .Configuration.makeupSkillsChanged)
    static let skillsUnavailable = String(localized: .Configuration.makeupNoSkillsNow)
    static let noSkills = String(localized: .Configuration.makeupNoSkills)
    /// What the three choices do. Each sentence says its choice's name.
    static func skillsHelp(_ name: String?) -> [(choice: ConfigurationWire.SkillDelivery, meaning: String)] {
        [(.off, String(localized: .Configuration.makeupOffMeans)),
         (.search, String(localized: .Configuration.makeupSkillSearchMeans(name: name))),
         (.pinned, String(localized: .Configuration.makeupSkillPinnedMeans))]
    }

    static let sourceUnavailable = String(localized: .Configuration.makeupWhySource)

    /// `otherwise` is what to say when the computer names no reason, or one this build doesn't know.
    static func skillReason(_ code: String?, otherwise: String = String(localized: .Configuration.makeupWhyOther)) -> String {
        switch code {
        case "persona_required": String(localized: .Configuration.makeupWhyRequired)
        case "pin_limit": String(localized: .Configuration.makeupWhyLimit)
        case "conflicting_choices": String(localized: .Configuration.makeupWhyDisagree)
        case "source_unavailable": sourceUnavailable
        case "not_installed": String(localized: .Configuration.makeupWhyNotInstalled)
        case "permission_required": String(localized: .Configuration.makeupWhyPermission)
        default: otherwise
        }
    }

    static func skillSource(_ kind: String) -> String {
        switch kind {
        case "shared": String(localized: .Configuration.makeupSourceShared)
        case "project": String(localized: .Configuration.makeupSourceProject)
        case "package": String(localized: .Configuration.makeupSourcePackage)
        case "plugin_package": String(localized: .Configuration.makeupSourcePlugin)
        default: String(localized: .Configuration.makeupSourceOther)
        }
    }

    /// Where a skill's shortcut in the running prompt stands, while that isn't settled.
    static func shortcut(_ state: ConfigurationWire.Skill.PinState) -> String? {
        switch state {
        case .absent, .present: nil
        case .pending_add: String(localized: .Configuration.makeupShortcutAdded)
        case .pending_remove: String(localized: .Configuration.makeupShortcutRemoved)
        case .unknown: String(localized: .Configuration.makeupShortcutUnknown)
        }
    }

    static func changes(_ n: Int) -> String { String(localized: .Configuration.makeupChanges(count: n)) }

    /// What each way of giving an Alfonso its tools means, for the Tools tab's explanation.
    static func deliveryMeaning(_ delivery: ConfigurationWire.Delivery, name: String?) -> String {
        switch delivery {
        case .direct: sentence(String(localized: .Configuration.makeupDirectMeans(name: name)))
        case .pinned: String(localized: .Configuration.makeupPinnedMeans(name: name))
        case .search: sentence(String(localized: .Configuration.makeupSearchMeans(name: name)))
        }
    }

    static func plugins(_ name: String?) -> String {
        String(localized: .Configuration.makeupPluginsHint(name: name))
    }

    /// Below a plugin whose permission counts on more than this computer.
    static let onAllComputers = String(localized: .Configuration.makeupEverywhere)
    /// In its place while the person is turning it off.
    static let turnsOffEverywhere = String(localized: .Configuration.makeupOffEverywhere)
    /// Above Save, because the plugin's own row may be on another tab.
    static func alsoTurnsOffElsewhere(_ count: Int) -> String {
        String(localized: .Configuration.makeupEndsElsewhere(count: count))
    }
    static let tooManyPlugins = String(localized: .Configuration.makeupTooManyPlugins)
    /// What was signed for a plugin doesn't count on its computer any more, for example because the plugin was updated.
    static let pluginAccessChanged = String(localized: .Configuration.makeupPluginAccessChanged)
    /// For a plugin that the person has read about as counting on all computers.
    static func pluginOnlyHereNow(_ title: String, computer: String) -> String {
        String(localized: .Configuration.makeupPluginHereOnlyNow(title: title, computer: computer))
    }
    static func pluginOnlyHereSoFar(_ title: String, computer: String) -> String { String(localized: .Configuration.makeupPluginOnlySoFar(title: title, computer: computer)) }
    /// On the sheet, before the person signs for the others.
    static func pluginLeftOut(_ title: String, why: String) -> String { String(localized: .Configuration.makeupPluginLeftOut(title: title, reason: why)) }
    /// Above the lines of a sheet that comes after the rest of a Save.
    static let restIsSaved = String(localized: .Configuration.makeupRestSaved)
    static func pluginNotAllowed(_ title: String) -> String { String(localized: .Configuration.makeupPluginNotAllowed(title: title)) }
    /// The person has signed, and the computer doesn't have it yet.
    static let pluginOnlyToSend = String(localized: .Configuration.makeupPluginToSend)

    /// A Turn off was dropped because a fresh plugin list shows its row differently from the one reviewed.
    static let pluginChanged = String(localized: .Configuration.makeupPluginChanged)

    /// A fresh plugin list and Approvals' own row show the grant still standing after a revoke stopped waiting.
    static func pluginStillOn(_ title: String) -> String { String(localized: .Configuration.makeupPluginNotYetOff(title: title)) }

    /// The computer names one thing in English, such as "mailbox".
    static func plural(_ noun: String) -> String {
        ["s", "x", "z", "ch", "sh"].contains(where: noun.hasSuffix) ? "\(noun)es" : "\(noun)s"
    }

    /// What a tap in a list means beyond the ticks that it left, or why it changed nothing.
    static func pickNote(_ state: TickList.State, section: ConfigurationWire.Choices.Section) -> String? {
        if state.needs != nil {
            return String(localized: section.max == 1 ? .Configuration.makeupPickOne : .Configuration.makeupPickLimit(count: section.max))
        }
        guard let id = state.noLongerFollows, let whole = section.options.first(where: { $0.id == id }) else { return nil }
        let noun = plural(section.item_noun), name = whole.name ?? whole.label
        let note: LocalizedStringResource = switch whole.more {
        case nil: .Configuration.makeupPickNotFollowed(noun: noun, name: name)
        case 1?: .Configuration.makeupPickNotFollowedOne(noun: noun, name: name)
        case let more?: .Configuration.makeupPickNotFollowedMore(noun: noun, name: name, count: more)
        }
        return String(localized: note)
    }

    static func abilities(_ name: String?) -> String {
        String(localized: .Configuration.makeupAbilitiesHint(name: name))
    }

    static func abilityReach(_ ability: ConfigurationWire.Ability) -> String {
        String(localized: (ability.changes ?? ability.acts) ? .Configuration.makeupCanAct : .Configuration.makeupCanRead)
    }

    static func abilityChangesHint(kind: String?, fonso: String?) -> String {
        let name = fonso ?? String(localized: .Configuration.makeupChangesFonso)
        let words: LocalizedStringResource = switch kind {
        case "calendar": .Configuration.makeupChangesCalendars(name: name)
        case "group": .Configuration.makeupChangesGroups(name: name)
        case "list": .Configuration.makeupChangesLists(name: name)
        case "note_folder": .Configuration.makeupChangesNoteFolders(name: name)
        default: .Configuration.makeupChangesOther(name: name)
        }
        return String(localized: words)
    }

    static func automaticFlows(_ name: String?) -> String { String(localized: .Configuration.makeupAutomaticHint(name: name)) }
    static func onDemandFlows(_ name: String?) -> String { sentence(String(localized: .Configuration.makeupOnDemandHint(name: name))) }
    /// How many copies of a flow are running for the Alfonso, beside the flow's setting.
    static func active(_ count: Int) -> String { String(localized: .Configuration.makeupActive(count: count)) }

    /// The lock's reason for an automation that comes with an ability and is switched there.
    static func comesWith(_ item: ConfigurationWire.Flow, abilities: [ConfigurationWire.Ability]?) -> String? {
        item.fromAbility.map { id in String(localized: .Configuration.makeupWithAbility(ability: abilities?.first { $0.ability == id }?.title ?? id)) }
    }

    /// Starts a sentence with a capital, also when a name written in small letters comes first.
    static func sentence(_ text: String) -> String { text.asSentenceStart }

    static func counts(_ snapshot: ConfigurationWire.Snapshot) -> String {
        var counts = [String(localized: .Configuration.makeupCapabilities(count: snapshot.capabilities.count)),
                      String(localized: .Configuration.makeupFlowCount(count: snapshot.flows.count))]
        if let inventory = snapshot.skillInventory, inventory.unavailableSources.isEmpty {
            let skills = inventory.items.count
            counts.append(String(localized: .Configuration.makeupSkillCount(count: String(skills), skills: skills)))
        }
        return counts.joined(separator: ", ")
    }

    static func need(_ raw: String?) -> String {
        switch raw {
        case "mandatory": String(localized: .Configuration.makeupMandatory)
        case "recommended": String(localized: .Configuration.makeupRecommended)
        case "optional": String(localized: .Configuration.makeupOptional)
        case nil: String(localized: .Configuration.makeupOutside)
        case let value?: plain(value)
        }
    }

    static func plain(_ value: String) -> String {
        ModuleNames.name(for: value)
    }

    static func pluginState(_ value: String) -> String {
        ModuleNames.knownName(for: value) ?? String(localized: .Configuration.makeupStateUnknown)
    }

    static func moduleState(_ state: String, module: String?, computer: String) -> String? {
        switch ConfigurationWire.ItemState(rawValue: state) {
        case .provider_missing: module.map { String(localized: .Configuration.makeupNeedsPart(part: ModuleNames.name(for: $0), computer: computer)) }
        case .provider_down: String(localized: .Configuration.makeupNotRunning(part: module.map { ModuleNames.name(for: $0) }))
        case .refused, nil: plain(state)
        default: nil
        }
    }

    static func configurationRefusal(_ code: String?, computer: String) -> String {
        switch code {
        case "configuration_changed": changed
        case "skill_inventory_stale": skillsChanged
        case "skill_source_unavailable": String(localized: .Configuration.makeupNoSource)
        case "agent_moving": moving
        case "agent_held_elsewhere": runsElsewhere
        case "delivery_not_allowed", "invalid": String(localized: .Configuration.makeupNoWay)
        case "item_locked", "hire_in_progress": String(localized: .Configuration.makeupNoItem)
        case "served_by_unknown": String(localized: .Configuration.makeupNoModule(computer: computer))
        case "tool_name_clash": String(localized: .Configuration.makeupNoClash)
        case "operator_carrier_required": String(localized: .Configuration.makeupNoRight)
        case "flow_change_pending": String(localized: .Configuration.makeupNoPending)
        case "flow_change_must_be_alone": String(localized: .Configuration.makeupNoAlone)
        case "flow_not_installed": String(localized: .Configuration.makeupNoFlowThere)
        case "flow_unavailable": String(localized: .Configuration.makeupNoFlowNow)
        case "flow_change_refused": String(localized: .Configuration.makeupNoFlowRefused)
        default: String(localized: .Configuration.makeupNoChange(computer: computer))
        }
    }

    static func pluginRefusal(_ error: Error, title: String, on: Bool, computer: String) -> String {
        if error.storeBusyRetryDelay != nil { return busy(computer) }
        // A refused change leaves the switch as it was, so turning on ends with "stays off".
        let words: LocalizedStringResource = switch error.managementCode {
        case "operator_confirmation_unavailable" where on && reason(error) == "route_closed":
            // A Turn off leaves the draft as it is sent, so Save alone wouldn't try again.
            .Configuration.makeupStaysOffVerifyAgain(title: title)
        case "operator_confirmation_declined", "operator_confirmation_unavailable":
            on ? .Configuration.makeupStaysOffVerify(title: title) : .Configuration.makeupStaysOnVerify(title: title)
        case "plugin_not_installed":
            on ? .Configuration.makeupStaysOffNotInstalled(title: title, computer: computer) : .Configuration.makeupStaysOnNotInstalled(title: title, computer: computer)
        case "plugin_install_changed":
            on ? .Configuration.makeupStaysOffInstallChanged(title: title) : .Configuration.makeupStaysOnInstallChanged(title: title)
        case "unknown_agent":
            on ? .Configuration.makeupStaysOffFonsoUnknown(title: title) : .Configuration.makeupStaysOnFonsoUnknown(title: title)
        case "fleet_unavailable":
            on ? .Configuration.makeupStaysOffFonsosNotRead(title: title) : .Configuration.makeupStaysOnFonsosNotRead(title: title)
        case "store_failure":
            on ? .Configuration.makeupStaysOffNotStored(title: title) : .Configuration.makeupStaysOnNotStored(title: title)
        case "operator_authority_required", "plugin_access_service_required", "not_exposed":
            on ? .Configuration.makeupStaysOffNoRight(computer: computer, title: title) : .Configuration.makeupStaysOnNoRight(computer: computer, title: title)
        default:
            on ? .Configuration.makeupStaysOffRefused(title: title) : .Configuration.makeupStaysOnRefused(title: title)
        }
        return String(localized: words)
    }

    /// A refusal of the email address that the person has typed.
    static func addressRefusal(_ error: Error, computer: String?, others: [String: String]) -> String? {
        switch (error.managementCode, reason(error)) {
        case ("invalid_request", "address_invalid"): return String(localized: .Configuration.makeupAddressInvalid)
        case ("address_taken", _):
            guard case let .object(detail) = error.managementDetail, case let .string(id) = detail["agent_id"], let name = others[id] else {
                return String(localized: .Configuration.makeupAddressTakenBySomeone(computer: computer ?? HiringWords.unnamedComputer))
            }
            return String(localized: .Configuration.makeupAddressTaken(name: name))
        default: return nil
        }
    }

    /// Why what an ability reads isn't there now. Nil for a reason that the app doesn't know.
    static func sourceState(_ state: ConfigurationWire.Choices.SourceState?, computer: String) -> String? {
        switch state?.reason {
        case "not_running": String(localized: .Configuration.makeupMailClosed(computer: computer))
        case "not_permitted": String(localized: .Configuration.makeupMailNotPermitted(computer: computer))
        default: nil
        }
    }

    static func abilityRefusal(_ error: Error, title: String, computer: String?, on: Bool, noun: String?,
                               currentAbility: ConfigurationWire.Ability?) -> String {
        let here = computer ?? HiringWords.unnamedComputer
        if error.storeBusyRetryDelay != nil { return busy(here) }
        if let reader = readerRefusal(error, title: title, computer: here,
                                      currentAbility: currentAbility) { return reader }
        // A refused change leaves the switch as it was, so turning on ends with "stays off".
        let words: LocalizedStringResource = switch (error.managementCode, reason(error)) {
        case ("operator_confirmation_declined", _):
            on ? .Configuration.makeupStaysOffVerify(title: title) : .Configuration.makeupStaysOnVerify(title: title)
        case ("operator_confirmation_unavailable", _):
            on ? .Configuration.makeupStaysOffVerifyRetry(title: title) : .Configuration.makeupStaysOnVerifyRetry(title: title)
        case ("ability_changed", _): .Configuration.makeupAbilityChoicesChanged(title: title, computer: here)
        case ("ability_store_unavailable", "setup_needed"): .Configuration.makeupAbilityNeedsAccess(title: title, computer: here)
        case ("ability_store_unavailable", _):
            on ? .Configuration.makeupStaysOffAbilityNoSource(title: title, computer: here) : .Configuration.makeupStaysOnAbilityNoSource(title: title, computer: here)
        case ("ability_setup_declined", _): .Configuration.makeupAbilityAccessDeclined(title: title, computer: here)
        case ("ability_nothing_to_pick", _):
            nothingToPick(noun, title: title, computer: here, on: on)
        case ("ability_not_installed", _), ("ability_unknown", _):
            on ? .Configuration.makeupStaysOffNotInstalled(title: title, computer: here) : .Configuration.makeupStaysOnNotInstalled(title: title, computer: here)
        case ("ability_grants_unavailable", _):
            on ? .Configuration.makeupStaysOffAbilityNotStored(title: title) : .Configuration.makeupStaysOnAbilityNotStored(title: title)
        case ("operator_authority_required", _), ("not_exposed", _):
            on ? .Configuration.makeupStaysOffAbilityNoRight(title: title, computer: here) : .Configuration.makeupStaysOnAbilityNoRight(title: title, computer: here)
        case ("invalid_request", "not_offered"), ("invalid_request", "too_many_picks"), ("invalid_request", "no_picks"):
            on ? .Configuration.makeupStaysOffAbilityOffer(title: title) : .Configuration.makeupStaysOnAbilityOffer(title: title)
        case ("invalid_request", _):
            on ? .Configuration.makeupStaysOffAbilityNotTaken(title: title) : .Configuration.makeupStaysOnAbilityNotTaken(title: title)
        case ("cancelled", _):
            on ? .Configuration.makeupStaysOffAbilityCancelled(title: title) : .Configuration.makeupStaysOnAbilityCancelled(title: title)
        case ("unknown_method", _):
            on ? .Configuration.makeupStaysOffAbilityTooOld(title: title, computer: here) : .Configuration.makeupStaysOnAbilityTooOld(title: title, computer: here)
        default:
            on ? .Configuration.makeupStaysOffAbilityRefused(title: title) : .Configuration.makeupStaysOnAbilityRefused(title: title)
        }
        return String(localized: words)
    }

    /// `noun` is the computer's own word for what an ability lets the person choose, such as "calendar".
    private static func nothingToPick(_ noun: String?, title: String, computer: String, on: Bool) -> LocalizedStringResource {
        guard let noun else {
            return on ? .Configuration.makeupStaysOffAbilityNothing(title: title, computer: computer) : .Configuration.makeupStaysOnAbilityNothing(title: title, computer: computer)
        }
        return on ? .Configuration.makeupStaysOffAbilityNoItems(title: title, computer: computer, noun: noun) : .Configuration.makeupStaysOnAbilityNoItems(title: title, computer: computer, noun: noun)
    }

    private static func readerRefusal(_ error: Error, title: String, computer: String,
                                      currentAbility: ConfigurationWire.Ability?) -> String? {
        guard error.managementCode == "ability_store_unavailable", case let .object(detail) = error.managementDetail,
              case let .string(reason) = detail["reason"] else { return nil }
        let reader: (id: String, name: String)?
        switch detail["token"] {
        case .string("cap/calendar.read@1"): reader = ("@cortexkit/ability-calendar", String(localized: .Configuration.makeupReaderCalendar))
        case .string("cap/contacts.read@1"): reader = ("@cortexkit/ability-contacts", String(localized: .Configuration.makeupReaderContacts))
        case .string("cap/reminders.read@1"): reader = ("@cortexkit/ability-reminders", String(localized: .Configuration.makeupReaderReminders))
        case .string("cap/notes.read@1"): reader = ("@cortexkit/ability-notes", String(localized: .Configuration.makeupReaderNotes))
        case .string("cap/mail.read@1"): reader = ("@cortexkit/ability-mail", String(localized: .Configuration.makeupReaderMail))
        case .string("cap/messages.read@1"): reader = ("@cortexkit/ability-messages", String(localized: .Configuration.makeupReaderMessages))
        default: reader = nil
        }
        let matching = reader.flatMap { reader in
            currentAbility?.ability.utf8.elementsEqual(reader.id.utf8) == true ? currentAbility : nil
        }
        let feature = matching?.title ?? reader?.name ?? title
        let message: String
        switch reason {
        case "helper_unverified":
            message = String(localized: .Configuration.makeupReaderNotVerified(feature: feature, computer: computer))
        case "helper_revision_mismatch":
            message = String(localized: .Configuration.makeupReaderOtherVersion(feature: feature, computer: computer))
        default: return nil
        }
        // The refusal doesn't say whether access was already on before the request.
        guard let matching, let state = ConfigurationWire.AccessState(rawValue: matching.state) else { return message }
        return String(localized: state == .granted ? .Configuration.makeupStaysOnReader(feature: feature, reason: message)
            : .Configuration.makeupStaysOffReader(feature: feature, reason: message))
    }

    private static func reason(_ error: Error) -> String? {
        guard case let .object(detail) = error.managementDetail, case let .string(value) = detail["reason"] else { return nil }
        return value
    }
}

extension ConfigurationPersona {
    var sourceLine: String? {
        if source?.kind == "builtin" { return String(localized: .Configuration.makeupBuiltIn) }
        let values = [source?.package, source?.version].compactMap { $0 }
        return values.isEmpty ? nil : values.joined(separator: " ")
    }
}

extension ConfigurationWire.Delivery {
    var title: String {
        switch self {
        case .direct: String(localized: .Configuration.makeupWayDirect)
        case .pinned: String(localized: .Configuration.makeupWayPinned)
        case .search: String(localized: .Configuration.makeupWaySearch)
        }
    }
}

extension ConfigurationWire.SkillDelivery {
    var title: String {
        switch self {
        case .off: String(localized: .Configuration.makeupSkillOff)
        case .search: String(localized: .Configuration.makeupSkillSearch)
        case .pinned: String(localized: .Configuration.makeupSkillPinned)
        }
    }
}

extension ConfigurationWire.MemoryPack {
    var title: String { name == "@cortexkit/memory-swe" ? String(localized: .Configuration.makeupPackSoftware) : name }
}
