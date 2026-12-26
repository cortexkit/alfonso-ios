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
        count == 1 ? "This app can't read one ssh key." : "This app can't read \(count) ssh keys."
    }

    /// The page's opening paragraph. A vault that keeps secrets on every
    /// computer (fleet mode) has no single computer to name, so its intro says
    /// so; a vault that keeps them on one home computer names that computer.
    /// Approval covers a Fonso's first use, not each one. The phone doesn't
    /// read whether a home vault copies keys to the other computers, so it
    /// says they may be copied, as Desktop does before it knows.
    static func introduction(computer: String, onEveryComputer: Bool = false) -> String {
        let start = "Secrets are API keys, website logins and sudo passwords your Fonsos can use without ever seeing them."
        if onEveryComputer { return start + " They're on all your computers, and a Fonso needs your approval before it can use one." }
        let computer = computer.replacingOccurrences(of: "-", with: "\u{2011}")
        return start + " They're kept on \(computer) and may be copied to your other computers. A Fonso needs your approval before it can use one."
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
        case SecretModule.Kind.agentAPIKey.rawValue: "API key"
        case SecretModule.Kind.siteLogin.rawValue: "Site login"
        case "local_program": "Password for sudo"
        default: "Unknown kind"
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
                place = "Used on \(host), under \(pathPrefix)"
            } else {
                place = "Used on \(host), every path"
            }
            return basicUser(location) == nil ? [place, locationLine(location)] : [locationLine(location), place]
        case let .siteLogin(origin):
            return ["Signs in at \(origin)"]
        case let .extended(scope):
            if case let .apiKey(rules, location) = scope, basicUser(location) != nil {
                return [locationLine(location)] + rules.flatMap { [$0.display] + ($0.wildcardExplanation.map { [$0] } ?? []) }
            }
            return scope.useLines
        case let .localProgram(scope):
            return scope.useLines
        case .unreadable:
            return ["This app can't show where it's used."]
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
                        .destination("Sign in as \(user) on \($0.display)", explanation: $0.wildcardExplanation)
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
            return ["Sign in as \(user) on \(SecretHostRule(host: host, pathPrefix: pathPrefix ?? "").display)"]
        case let .extended(.apiKey(rules, location)):
            guard let user = basicUser(location) else { return [] }
            return rules.map { "Sign in as \(user) on \($0.display)" }
        default: return []
        }
    }

    /// Where the computer puts an API key, from the location's wire spelling.
    static func locationLine(_ wire: String) -> String {
        guard let location = try? SecretLocation(wire: wire) else {
            return "Key goes in a place this app doesn't know."
        }
        switch location {
        case .authorizationBearer: return "Key goes in the Authorization header, as a bearer token"
        case let .authorizationBasic(user): return "Sign in as \(user) with this token"
        case let .header(name): return "Key goes in the \(name) header"
        case let .query(name): return "Key goes in the \(name) query parameter"
        case let .jsonPointer(pointer): return "Key goes in the JSON body at \(pointer)"
        }
    }

    /// The line for a secret the computer holds but can't read.
    static let corruptLine = "The computer can't read this secret. Delete it and store it again."

    /// The line for a key whose IP address the vault no longer sends anything to.
    static let addressRefusedLine =
        "This key can't be used: its address isn't allowed any more. Delete it, or save it again with another address."

    /// Why a listed secret can't be used, or nil when it can.
    static func unusableLine(_ entry: SecretListEntry) -> String? {
        if entry.unusableReason == "address_refused" { return addressRefusedLine }
        return entry.isActive ? nil : corruptLine
    }

    /// The line under a secret that no agent may use yet.
    static let noGrantsLine = "No Fonso may use it yet. A Fonso asks first, and you approve here."

    /// For a vault that shares permissions with other computers'. It may not
    /// know one that was given on a computer it has never been paired with.
    static func noGrantsLine(on computer: String) -> String {
        "No Fonso on \(computer) may use it yet. A Fonso asks first, and you approve here."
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
        if let agent {
            if case .unnamed = agent.identity { return agent.title }
            return grant.coverage == "agent_and_workers" ? "\(agent.title) and its workers" : agent.title
        }
        let who: String
        switch grant.scope.kind {
        case "head": who = "A Fonso"
        case "worker": who = "A worker"
        default: who = "Something on the computer"
        }
        return grant.coverage == "agent_and_workers" ? "\(who) and its workers" : who
    }

    /// How long a grant lasts, as the person chose it.
    static func durationLabel(_ duration: String) -> String {
        switch duration {
        case "once": "Once"
        case "hour": "For an hour"
        case "session": "For a day"
        case "permanent": "Until revoked"
        default: duration
        }
    }

    /// When the grant ends, or nil for one that lasts until revoked.
    static func expiryLine(_ grant: SecretGrantSummary, now: Date) -> String? {
        guard let expires = grant.expiresAtMillis else { return nil }
        let seconds = Double(expires) / 1000 - now.timeIntervalSince1970
        guard seconds > 0 else { return "Ended" }
        return "Ends in \(span(seconds))"
    }

    /// When the grant last served a call.
    static func lastUseLine(_ grant: SecretGrantSummary, now: Date) -> String {
        lastUseLine(grant.lastUsedMillis, now: now)
    }

    private static func lastUseLine(_ lastUsedMillis: Int64?, now: Date) -> String {
        guard let used = lastUsedMillis else { return "Not used yet" }
        let seconds = now.timeIntervalSince1970 - Double(used) / 1000
        guard seconds >= 60 else { return "Last used just now" }
        return "Last used \(span(seconds)) ago"
    }

    static func flowHolder(_ grant: SecretFlowGrantSummary) -> String {
        "The flow \(grant.flowID) may use it"
    }

    static func flowGrantDetails(_ grant: SecretFlowGrantSummary, now: Date) -> String {
        var parts = ["Version \(grant.version)"]
        if !grant.methods.isEmpty { parts.append(grant.methods.joined(separator: ", ") + " only") }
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
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 48 { return hours == 1 ? "1 hour" : "\(hours) hours" }
        let days = hours / 24
        return "\(days) days"
    }
}
