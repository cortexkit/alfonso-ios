import Foundation

// What a secret may be used for, said for a person, apart from the types that read it from the vault.

extension SecretHostRule {
    var wildcardExplanation: String? {
        guard host.hasPrefix("*.") else { return nil }
        return String(localized: .Secrets.secretAnyBelow(name: String(host.dropFirst(2))))
    }
}

extension SecretExtendedScope {
    var useLines: [String] {
        let signIn = SecretPresentation.basicSignInLines(.extended(self))
        if !signIn.isEmpty { return signIn }
        switch self {
        case let .apiKey(rules, location):
            return rules.flatMap { rule in
                [rule.display] + (rule.wildcardExplanation.map { [$0] } ?? [])
            } + [SecretPresentation.locationLine(location)]
        case let .siteLogin(origins): return origins
        }
    }
}

extension SecretLocalProgramScope {
    var useLines: [String] { users.map { String(localized: .Secrets.secretForSudo(user: $0)) } }
}

extension SecretLocalGrant {
    var line: String {
        String(localized: program == "sudo" ? .Secrets.secretRunsSudo(user: target.display)
            : .Secrets.secretLogsIn(target: target.display))
    }
}

extension SecretLocalUse {
    var factLines: [String] {
        var lines = [String(localized: .Secrets.localUseProgram(program: program)),
                     String(localized: .Secrets.localUseCommand(command: command)),
                     String(localized: .Secrets.localUseTarget(target: target.display)),
                     String(localized: .Secrets.localUseFolder(folder: workdir))]
        if let key { lines += [String(localized: .Secrets.localUseKey(name: key.credentialID)), key.fingerprint] }
        if isGitOverSSH { lines.append(String(localized: .Secrets.localUseGit)) }
        if case let .sudo(user) = target { lines.append(String(localized: .Secrets.localUseRunsAs(user: user))) }
        return lines
    }

    var agentLines: [String] {
        var lines: [String] = []
        if let purpose { lines.append(String(localized: .Secrets.localUseSays(purpose: purpose))) }
        if let expects { lines.append(String(localized: .Secrets.localUseExpects(expects: expects))) }
        switch undoable {
        case "yes": lines.append(String(localized: .Secrets.localUseUndoYes))
        case "no": lines.append(String(localized: .Secrets.localUseUndoNo))
        case "unknown": lines.append(String(localized: .Secrets.localUseUndoUnknown))
        default: break
        }
        return lines
    }

    func title(computer: String?) -> String {
        String(localized: program == "sudo" ? .Secrets.localUseSudoAsk(computer: computer)
            : .Secrets.localUseSshAsk(target: target.display))
    }
}
