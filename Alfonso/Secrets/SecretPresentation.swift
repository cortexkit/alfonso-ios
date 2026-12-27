import Foundation

/// A wildcard explanation belongs to its destination; key locations and HTTP methods are separate details.
enum SecretScopeDetail: Equatable {
    case destination(String, explanation: String?)
    case location(String)
    case methods(String)
    case program(String)
    case unreadable(String)

    var systemImage: String? {
        switch self {
        case .program: "terminal"
        case .destination, .methods: "network"
        case .location, .unreadable: nil
        }
    }
}

/// The words the Secrets page shows for one secret and its grants.
///
/// Pure functions of a listed secret and the time, so a test reads exactly what
/// a person would.
enum SecretPresentation {
    static func unreadableSSHKeysLine(_ count: Int) -> String {
        String(localized: .Secrets.secretSshKeysUnread(count: count))
    }

    /// The page's opening paragraph. A vault that keeps secrets on every
    /// computer (fleet mode) has no single computer to name, so its intro says
    /// so; a vault that keeps them on one home computer names that computer.
    /// Approval covers a Fonso's first use, not each one. The phone doesn't
    /// read whether a home vault copies keys to the other computers, so it
    /// says they may be copied, as Desktop does before it knows.
    static func introduction(computer: String, onEveryComputer: Bool = false) -> String {
        if onEveryComputer { return String(localized: .Secrets.secretsAbout) }
        let computer = computer.replacingOccurrences(of: "-", with: "\u{2011}")
        return String(localized: .Secrets.secretsAboutOne(computer: computer))
    }

    /// Matches a secret's name, website, path and the ids of flows that may
    /// use it. Never the secret itself, nor the agents allowed to use it.
    static func filter(_ entries: [SecretListEntry], query: String) -> [SecretListEntry] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter { entry in
            var fields: [String]
            switch entry.scope {
            case let .apiKey(host, pathPrefix, _):
                fields = [entry.name, SecretHostRule(host: host, pathPrefix: pathPrefix ?? "").display]
            case let .siteLogin(origin):
                fields = [entry.name, origin]
            case let .extended(scope):
                fields = [entry.name] + scope.useLines
            case let .localProgram(scope):
                fields = [entry.name] + scope.useLines
            case .unreadable:
                fields = [entry.name]
            }
            fields += entry.flowGrants.map(\.flowID)
            fields += entry.fleetGrants.compactMap(\.flowSummary?.flowID)
            return fields.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    /// "API key", "Site login", or a plain fallback for a kind this build
    /// doesn't know.
    static func kindLabel(_ kind: String) -> String {
        switch kind {
        case SecretModule.Kind.agentAPIKey.rawValue: String(localized: .Secrets.secretKindKey)
        case SecretModule.Kind.siteLogin.rawValue: String(localized: .Secrets.secretKindLogin)
        case "local_program": String(localized: .Secrets.secretKindSudo)
        default: String(localized: .Secrets.secretKindOther)
        }
    }

    /// Where the secret may be used, as one or two short lines.
    static func useLines(_ entry: SecretListEntry) -> [String] {
        useLines(entry.scope)
    }

    /// Approvals spell out how the token signs in before naming its whole allowed scope.
    static func useLines(_ scope: SecretListEntry.Scope, forApproval: Bool = false) -> [String] {
        let signIn = basicSignInLines(scope)
        if !forApproval, !signIn.isEmpty { return signIn }
        switch scope {
        case let .apiKey(host, pathPrefix, location):
            let place: String
            let host = SecretHostRule(host: host).address
            if let pathPrefix, !pathPrefix.isEmpty {
                place = String(localized: .Secrets.secretUsedUnder(host: host, path: pathPrefix))
            } else {
                place = String(localized: .Secrets.secretUsedEverywhere(host: host))
            }
            return basicUser(location) == nil ? [place, locationLine(location)] : [locationLine(location), place]
        case let .siteLogin(origin):
            return [String(localized: .Secrets.secretLoginAt(origin: origin))]
        case let .extended(scope):
            if case let .apiKey(rules, location) = scope, basicUser(location) != nil {
                return [locationLine(location)] + rules.flatMap { [$0.display] + ($0.wildcardExplanation.map { [$0] } ?? []) }
            }
            return scope.useLines
        case let .localProgram(scope):
            return scope.useLines
        case .unreadable:
            return [String(localized: .Secrets.secretUsedUnknown)]
        }
    }

    static func useDetails(_ scope: SecretListEntry.Scope, forApproval: Bool = false) -> [SecretScopeDetail] {
        switch scope {
        case let .localProgram(scope):
            return scope.useLines.map { .program($0) }
        case .apiKey:
            let lines = useLines(scope, forApproval: forApproval)
            if !basicSignInLines(scope).isEmpty {
                return forApproval ? [.location(lines[0]), .destination(lines[1], explanation: nil)]
                    : [.destination(lines[0], explanation: nil)]
            }
            return [.destination(lines[0], explanation: nil), .location(lines[1])]
        case .siteLogin:
            return useLines(scope).map { .destination($0, explanation: nil) }
        case let .extended(extended):
            switch extended {
            case let .apiKey(rules, location):
                if let user = basicUser(location) {
                    return forApproval ? [.location(locationLine(location))] + rules.map {
                        .destination($0.display, explanation: $0.wildcardExplanation)
                    } : rules.map {
                        .destination(String(localized: .Secrets.secretSignInOn(user: user, address: $0.display)), explanation: $0.wildcardExplanation)
                    }
                }
                return rules.map { .destination($0.display, explanation: $0.wildcardExplanation) }
                    + [.location(locationLine(location))]
            case let .siteLogin(origins):
                return origins.map { .destination($0, explanation: nil) }
            }
        case .unreadable:
            return useLines(scope).map { .unreadable($0) }
        }
    }

    /// The website each `.destination` line of `useDetails` names, in the
    /// same order, for drawing that website's icon beside it: an API key's
    /// host and a site login's https origin. Nil where the line names no
    /// website the app may ask, such as a wildcard host, a private name or
    /// another port: icons are only fetched from 443.
    static func siteHosts(_ scope: SecretListEntry.Scope) -> [String?] {
        switch scope {
        case let .apiKey(host, _, _): [SiteIconPolicy.host(apiKeyHost: host)]
        case let .siteLogin(origin): [SiteIconPolicy.host(origin: origin)]
        case let .extended(.apiKey(rules, _)): rules.map { $0.port == nil ? SiteIconPolicy.host(apiKeyHost: $0.host) : nil }
        case let .extended(.siteLogin(origins)): origins.map { SiteIconPolicy.host(origin: $0) }
        case .localProgram, .unreadable: []
        }
    }

    static func basicUser(_ wire: String) -> String? {
        guard case let .authorizationBasic(user) = try? SecretLocation(wire: wire) else { return nil }
        return user
    }

    static func basicSignInLines(_ scope: SecretListEntry.Scope) -> [String] {
        switch scope {
        case let .apiKey(host, pathPrefix, location):
            guard let user = basicUser(location) else { return [] }
            return [String(localized: .Secrets.secretSignInOn(user: user, address: SecretHostRule(host: host, pathPrefix: pathPrefix ?? "").display))]
        case let .extended(.apiKey(rules, location)):
            guard let user = basicUser(location) else { return [] }
            return rules.map { String(localized: .Secrets.secretSignInOn(user: user, address: $0.display)) }
        default: return []
        }
    }

    /// Where the computer puts an API key, from the location's wire spelling.
    static func locationLine(_ wire: String) -> String {
        guard let location = try? SecretLocation(wire: wire) else {
            return String(localized: .Secrets.keyPlaceUnknown)
        }
        switch location {
        case .authorizationBearer: return String(localized: .Secrets.keyBearer)
        case let .authorizationBasic(user): return String(localized: .Secrets.keyBasic(user: user))
        case let .header(name): return String(localized: .Secrets.keyHeader(name: name))
        case let .query(name): return String(localized: .Secrets.keyQuery(name: name))
        case let .jsonPointer(pointer): return String(localized: .Secrets.keyJson(place: pointer))
        }
    }

    /// The line for a secret the computer holds but can't read.
    static let corruptLine = String(localized: .Secrets.secretCorrupt)

    /// The line for a key whose IP address the vault no longer sends anything to.
    static let addressRefusedLine =
        String(localized: .Secrets.secretAddressGone)

    /// Why a listed secret can't be used, or nil when it can.
    static func unusableLine(_ entry: SecretListEntry) -> String? {
        if entry.unusableReason == "address_refused" { return addressRefusedLine }
        return entry.isActive ? nil : corruptLine
    }

    /// The line under a secret that no agent may use yet.
    static let noGrantsLine = String(localized: .Secrets.secretNobody)

    /// For a vault that shares permissions with other computers'. It may not
    /// know one that was given on a computer it has never been paired with.
    static func noGrantsLine(on computer: String) -> String {
        String(localized: .Secrets.secretNobodyOn(computer: computer))
    }

    /// A missing agent id comes from an older vault, whose scope ref cannot
    /// name an agent. Explicit null and unknown ids use the approval card's words.
    static func agent(
        _ grant: SecretGrantSummary, lookup: (String) -> AgentCreatureDirectory.Entry?
    ) -> SecretUseAgent? {
        switch grant.agentID {
        case .missing: return nil
        case .unnamed: return SecretUseCard.agent(agentID: nil, lookup: lookup)
        case let .named(id):
            return SecretUseCard.agent(
                agentID: id, isWorker: grant.scope.kind == "worker" && grant.coverage != "agent_and_workers",
                lookup: lookup)
        }
    }

    static func holder(_ grant: SecretGrantSummary, agent: SecretUseAgent? = nil) -> String {
        let withWorkers = grant.coverage == "agent_and_workers"
        if let agent {
            if case .unnamed = agent.identity { return agent.title }
            return withWorkers ? String(localized: .Secrets.holderWithWorkers(name: agent.title)) : agent.title
        }
        return switch grant.scope.kind {
        case "head": String(localized: withWorkers ? .Secrets.aFonsoWithWorkers : .Secrets.aFonsoFirst)
        case "worker": String(localized: withWorkers ? .Secrets.secretAWorkerWithWorkers : .Secrets.secretAWorker)
        default: String(localized: withWorkers ? .Secrets.secretSomethingWithWorkers : .Secrets.secretSomething)
        }
    }

    /// What revoking `grant` means for its holder, the one that `holder` names.
    static func mustAskAgain(_ grant: SecretGrantSummary, agent: SecretUseAgent? = nil) -> String {
        let withWorkers = grant.coverage == "agent_and_workers"
        switch agent?.identity {
        case .unnamed?:
            return String(localized: .Secrets.secretAskAgainUnnamed)
        case let .known(name)? where agent?.isWorker == true:
            return String(localized: .Secrets.secretAskAgainWorkerOf(name: name))
        case .unknown? where agent?.isWorker == true:
            return String(localized: .Secrets.secretAskAgainWorkerOfUnknown)
        case let .known(name)?, let .unknown(name)?:
            return String(localized: withWorkers ? .Secrets.secretAskAgainWithWorkers(name: name) : .Secrets.secretAskAgain(name: name))
        case .workerWithoutAgent?, nil:
            break
        }
        let kind = agent == nil ? grant.scope.kind : "worker"
        return switch kind {
        case "head": String(localized: withWorkers ? .Secrets.secretAskAgainAFonsoWithWorkers : .Secrets.secretAskAgainAFonso)
        case "worker": String(localized: withWorkers ? .Secrets.secretAskAgainAWorkerWithWorkers : .Secrets.secretAskAgainAWorker)
        default: String(localized: withWorkers ? .Secrets.secretAskAgainSomethingWithWorkers : .Secrets.secretAskAgainSomething)
        }
    }

    /// How long a grant lasts, as the person chose it.
    static func durationLabel(_ duration: String) -> String {
        switch duration {
        case "once": String(localized: .Secrets.secretOnce)
        case "hour": String(localized: .Secrets.secretForHour)
        case "session": String(localized: .Secrets.secretForDay)
        case "permanent": String(localized: .Secrets.secretUntilRevoked)
        default: duration
        }
    }

    /// When the grant ends, or nil for one that lasts until revoked.
    static func expiryLine(_ grant: SecretGrantSummary, now: Date) -> String? {
        guard let expires = grant.expiresAtMillis else { return nil }
        let seconds = Double(expires) / 1000 - now.timeIntervalSince1970
        guard seconds > 0 else { return String(localized: .Secrets.secretEnded) }
        return String(localized: .Secrets.secretEndsIn(span: span(seconds)))
    }

    /// When the grant last served a call.
    static func lastUseLine(_ grant: SecretGrantSummary, now: Date) -> String {
        lastUseLine(grant.lastUsedMillis, now: now)
    }

    private static func lastUseLine(_ lastUsedMillis: Int64?, now: Date) -> String {
        guard let used = lastUsedMillis else { return String(localized: .Secrets.secretNotUsed) }
        let seconds = now.timeIntervalSince1970 - Double(used) / 1000
        guard seconds >= 60 else { return String(localized: .Secrets.secretLastUsedNow) }
        return String(localized: .Secrets.secretLastUsed(span: span(seconds)))
    }

    static func flowHolder(_ grant: SecretFlowGrantSummary) -> String {
        String(localized: .Secrets.secretFlowMay(flow: grant.flowID))
    }

    static func flowGrantDetails(_ grant: SecretFlowGrantSummary, now: Date) -> String {
        var parts = [String(localized: .Secrets.flowVersion(version: String(grant.version)))]
        if !grant.methods.isEmpty { parts.append(String(localized: .Secrets.secretMethods(methods: grant.methods.joined(separator: ", ")))) }
        if grant.lastUsedMillis != nil { parts.append(lastUseLine(grant.lastUsedMillis, now: now)) }
        return parts.joined(separator: " · ")
    }

    /// The grant's details on one line: duration, end and last use.
    static func grantDetails(_ grant: SecretGrantSummary, now: Date) -> String {
        [durationLabel(grant.duration), expiryLine(grant, now: now), lastUseLine(grant, now: now)]
            .compactMap(\.self).joined(separator: " · ")
    }

    /// A short span: minutes under an hour, hours under two days, else days.
    static func span(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.down)))
        if minutes < 60 { return String(localized: .Secrets.countdownMinutes(count: minutes)) }
        let hours = minutes / 60
        if hours < 48 { return String(localized: .Secrets.quotaHours(hours: hours)) }
        let days = hours / 24
        return String(localized: .Secrets.quotaDays(days: days))
    }
}
