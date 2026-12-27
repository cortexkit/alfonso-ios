import Foundation

extension CatalogReview.FlowUpdateAccess.Growth {
    private struct Claim: Decodable {
        let agent: String
        let source_kind: String
    }

    /// Whom the access reaches, by name or by what stands for a name.
    private enum Recipient {
        case named(String)
        case runningFonso, audience

        var wake: String {
            switch self {
            case .named(let name): String(localized: .Catalog.pkgMoreBreak(recipient: name))
            case .runningFonso: String(localized: .Catalog.pkgMoreBreakTheRunningFonso)
            case .audience: String(localized: .Catalog.pkgMoreBreakTheAudience)
            }
        }

        var facts: String {
            switch self {
            case .named(let name): String(localized: .Catalog.pkgMoreFactsTarget(recipient: name))
            case .runningFonso: String(localized: .Catalog.pkgMoreFactsTargetTheRunningFonso)
            case .audience: String(localized: .Catalog.pkgMoreFactsTargetTheAudience)
            }
        }

        func claims(_ kind: String) -> String {
            switch self {
            case .named(let name): String(localized: .Catalog.pkgGrowsClaims(kind: kind, recipient: name))
            case .runningFonso: String(localized: .Catalog.pkgGrowsClaimsTheRunningFonso(kind: kind))
            case .audience: String(localized: .Catalog.pkgGrowsClaimsTheAudience(kind: kind))
            }
        }
    }

    /// A recognized kind may still carry an item this phone cannot explain.
    func line(agentName: (String) -> String = { $0 }) -> String? {
        func recipient(_ id: String) -> Recipient {
            switch id {
            case "$self": .runningFonso
            case "$audience": .audience
            default: .named(agentName(id))
            }
        }

        guard CatalogJSON.isNotBlank(item) else { return nil }
        if let text {
            switch kind {
            // The service's name, a colon and what it says of the operation.
            case "op_added": return text.contains(": ") ? String(localized: .Catalog.pkgGrowsOperationOf(operation: text.hasSuffix(".") ? String(text.dropLast()) : text))
                : String(localized: .Catalog.pkgGrowsOperation(operation: text))
            case "op_mutate": return String(localized: .Catalog.pkgGrowsChangeData(operation: text))
            case "op_model_spend": return String(localized: .Catalog.pkgGrowsSpendWith(operation: text))
            case "delegate_added": return String(localized: .Catalog.pkgGrowsOnBehalf(operation: text))
            default: return nil
            }
        }
        switch (kind, item) {
        case ("op_added", _):
            let parts = item.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, !parts[1].isEmpty, let module = ModuleNames.knownName(for: parts[0]) else {
                return String(localized: .Catalog.pkgGrowsOperation(operation: item))
            }
            return String(localized: .Catalog.pkgGrowsModuleOperation(module: module, operation: parts[1].replacing("_", with: " ")))
        case ("op_mutate", _): return String(localized: .Catalog.pkgGrowsChangeData(operation: item))
        case ("op_model_spend", "model_cost_usd"): return String(localized: .Catalog.pkgMoreSpendMoney)
        case ("op_model_spend", _): return String(localized: .Catalog.pkgGrowsSpendWith(operation: item))
        case ("delegate_added", _): return String(localized: .Catalog.pkgGrowsUseOnBehalf(operation: item))
        case ("target_added", "board"): return String(localized: .Catalog.pkgMoreTargetBoard)
        case ("target_added", "board_read"): return String(localized: .Catalog.pkgMoreTargetBoardRead)
        case ("target_added", "status"): return String(localized: .Catalog.pkgMoreTargetStatus)
        case ("max_targets_higher", _) where item.utf8.allSatisfy({ (48...57).contains($0) }):
            return String(localized: .Catalog.pkgMoreMaxTargets(count: item))
        case ("audience_wider", "agent"): return String(localized: .Catalog.pkgMoreAudAgent)
        case ("audience_wider", "workspace"): return String(localized: .Catalog.pkgMoreAudWs)
        case ("audience_wider", "global"): return String(localized: .Catalog.pkgMoreAudGlobal)
        case ("sink_added", "digest"): return String(localized: .Catalog.pkgMoreSinkDigest)
        case ("sink_added", "room"): return String(localized: .Catalog.pkgMoreSinkRoom)
        case ("sink_added", "wait"): return String(localized: .Catalog.pkgMoreSinkWait)
        case ("digest_louder", "wake"): return String(localized: .Catalog.pkgMoreDigestWake)
        case ("digest_louder", "piggyback"): return String(localized: .Catalog.pkgMoreDigestPiggy)
        case ("digest_louder", "silent"): return String(localized: .Catalog.pkgMoreDigestSilent)
        case ("notice_sink_added", _): return String(localized: .Catalog.pkgMoreNoticeSink)
        case ("notice_louder", _): return String(localized: .Catalog.pkgMoreNoticeLouder)
        case ("break_through", _): return recipient(item).wake
        case ("room_mentions_added", _): return String(localized: .Catalog.pkgGrowsMentions(room: item))
        case ("facts_added", _): return String(localized: .Catalog.pkgMoreFacts)
        case ("facts_target_added", _): return recipient(item).facts
        case ("facts_text", _): return String(localized: .Catalog.pkgMoreFactsText)
        case ("claims_added", _):
            guard let claim = try? JSONDecoder().decode(Claim.self, from: Data(item.utf8)),
                  CatalogJSON.isNotBlank(claim.agent), CatalogJSON.isNotBlank(claim.source_kind) else { return nil }
            return recipient(claim.agent).claims(claim.source_kind)
        case ("root_added", _): return String(localized: .Catalog.pkgGrowsFolder(folder: item))
        case ("root_wider", _): return String(localized: .Catalog.pkgGrowsFolderWider(folder: item))
        case ("root_write", _): return String(localized: .Catalog.pkgGrowsFolderWrite(folder: item))
        case ("web_host_added", _): return String(localized: .Catalog.pkgGrowsSite(site: item))
        case ("web_method_added", _):
            let parts = item.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
                  parts[0].allSatisfy({ !$0.isWhitespace }), parts[1].allSatisfy({ !$0.isWhitespace }) else { return nil }
            return String(localized: .Catalog.pkgGrowsSiteMethod(method: String(parts[1]), site: String(parts[0])))
        case ("secret_added", _): return String(localized: .Catalog.pkgMoreSecretAdded)
        case ("secret_changed", _): return String(localized: .Catalog.pkgMoreSecretChanged)
        case ("private_provider_added", _): return String(localized: .Catalog.pkgGrowsPrivateProvider(provider: item))
        case ("spend_cap_higher", "removed"): return String(localized: .Catalog.pkgMoreCapRemoved)
        case ("spend_cap_higher", "per_run"): return String(localized: .Catalog.pkgMoreCapRun)
        case ("spend_cap_higher", "usd"): return String(localized: .Catalog.pkgMoreCapUsd)
        case ("spend_cap_higher", "window"): return String(localized: .Catalog.pkgMoreCapWindow)
        case ("event_trigger_added", _): return String(localized: .Catalog.pkgGrowsEvent(source: item))
        case ("template_changed", "params"): return String(localized: .Catalog.pkgMoreTemplateParams)
        case ("template_changed", "template"): return String(localized: .Catalog.pkgMoreTemplateBody)
        default: return nil
        }
    }
}

extension CatalogReview.PluginFact.Mark {
    var title: String {
        switch self {
        case .new: String(localized: .Catalog.pkgMarkNew)
        case .removed: String(localized: .Catalog.pkgMarkRemoved)
        case .kept: String(localized: .Catalog.pkgMarkKept)
        }
    }
}
