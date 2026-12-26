import Foundation
import Observation

/// The "Add a secret" screen: an API key or a site login, checked by the
/// vault's own rules on this phone, sealed here and sent to one computer.
///
/// The secret itself (the key, the password and the one-time code link) lives
/// only in this model's fields while the person types. Once it is sealed those
/// fields are emptied, and only the sealed body is kept, so a lost answer can be
/// sent again without asking for the secret again.
@MainActor
@Observable
final class SecretEntryModel {
    enum Kind: String, CaseIterable, Identifiable {
        case apiKey
        case siteLogin
        case sudoPassword
        var id: Self { self }
        var label: String {
            switch self {
            case .apiKey: "API key"
            case .siteLogin: "Site login"
            case .sudoPassword: "Password for sudo"
            }
        }
    }

    /// Where the computer puts an API key. Bearer is the usual place, so it is
    /// chosen first, and it is still sent by name: the vault has no default.
    enum LocationChoice: String, CaseIterable, Identifiable {
        case bearer
        case basic
        case header
        case query
        case jsonPointer
        var id: Self { self }
        var label: String {
            switch self {
            case .bearer: "Authorization: Bearer"
            case .basic: "Sign in with this token"
            case .header: "A named header"
            case .query: "A query parameter"
            case .jsonPointer: "A field in a JSON body"
            }
        }
        /// The user, name or pointer placeholder; nil for Bearer.
        var valuePrompt: String? {
            switch self {
            case .bearer: nil
            case .basic: "User, such as git"
            case .header: "Header name, such as X-Api-Key"
            case .query: "Parameter name, such as api_key"
            case .jsonPointer: "Pointer, such as /auth/token"
            }
        }
    }

    enum Field: Hashable {
        case name, host, pathPrefix, location, key, origin, username, password, otpauth
    }

    enum Phase: Equatable {
        case editing
        case storing
        /// Stored; the screen closes.
        case stored
        /// Not stored. `canRetry` means the sealed secret is kept and can be
        /// sent again without typing it again.
        case failed(String, canRetry: Bool)
    }

    var kind: Kind = .apiKey
    var name = ""
    var host = ""
    var pathPrefix = ""
    struct HostEntry: Identifiable {
        let id = UUID()
        var host = ""
        var pathPrefix = ""
    }
    struct SiteEntry: Identifiable {
        let id = UUID()
        var origin = ""
    }
    var additionalHosts: [HostEntry] = []
    var additionalSites: [SiteEntry] = []
    var locationChoice: LocationChoice = .bearer
    var locationValue = ""
    var apiKey = ""
    var origin = ""
    var username = ""
    var password = ""
    var otpauth = ""

    private(set) var errors: [Field: String] = [:]
    private(set) var phase: Phase = .editing
    private(set) var vaultHold: RemotePairingVaultHold?
    /// The sealed deposit whose answer was lost, kept to send again with the
    /// same bytes under the same id. While it is kept the fields are frozen:
    /// an edit would not change what Try again sends.
    private(set) var pending: SecretPendingDeposit?

    let session: SecretVaultSession
    let computerName: String?
    /// The names the computer already lists, so a taken name is caught here
    /// before the secret is sealed.
    let existingNames: Set<String>
    /// Whether the computer would save a key for a port or an IP address
    /// (`SecretInventory.takesRulePorts`).
    let takesRulePorts: Bool
    /// The key of a sealed deposit for a port or an IP address, until the
    /// computer answers. It may refuse such an address only because Approvals
    /// there needs an update, and then the person needn't type the key again.
    private var sealedKey: String?

    init(session: SecretVaultSession, computerName: String?, existingNames: Set<String> = [], takesRulePorts: Bool = false) {
        self.session = session
        self.computerName = computerName
        self.existingNames = existingNames
        self.takesRulePorts = takesRulePorts
    }

    var computerLabel: String { computerName ?? HiringWords.unnamedComputer }

    var isBusy: Bool { phase == .storing }
    /// Whether the person typed something that closing the form would lose, or
    /// a secret waits to be sent again.
    var holdsInput: Bool {
        pending != nil || ([name, host, pathPrefix, locationValue, apiKey, origin, username, password, otpauth]
            + additionalHosts.flatMap { [$0.host, $0.pathPrefix] } + additionalSites.map(\.origin))
            .contains { !$0.isEmpty }
    }

    /// Whether the fields can't be edited: while storing, and while a sealed
    /// deposit waits to be sent again.
    var areFieldsFrozen: Bool { isBusy || pending != nil }

    /// Drops the sealed deposit that is waiting to be sent again, so the
    /// fields can be edited and the next Store seals afresh under a new id.
    /// The secret itself was cleared when it was sealed, so it is typed
    /// again.
    func startOver() {
        guard !isBusy, pending != nil else { return }
        pending = nil
        sealedKey = nil
        phase = .editing
    }

    /// Why the computer can't save a key for what is typed as the host, or nil.
    /// Nothing can be stored until it's gone.
    var unsupportedAddress: String? {
        guard kind == .apiKey, !takesRulePorts else { return nil }
        let addresses = ([host] + additionalHosts.map(\.host)).compactMap { SecretTypedAddress($0) }
        let computer = SecretsViewModel.capitalized(computerLabel)
        if addresses.contains(where: { $0.port != nil }) { return "\(computer) can't keep a key for a port yet." }
        if addresses.contains(where: { SecretAddress($0.host) != nil }) {
            return "\(computer) can't keep a key for an IP address yet."
        }
        return nil
    }

    /// The line under a field: what the computer can't save goes first.
    func error(for field: Field) -> String? {
        (field == .host ? unsupportedAddress : nil) ?? errors[field]
    }

    /// Turns a pasted address into the host and the path it names, where the
    /// person can see them. A path that was typed already isn't replaced by
    /// another one.
    func tidyAddress(of id: HostEntry.ID? = nil) {
        guard !areFieldsFrozen else { return }
        func tidied(_ host: String, _ path: String) -> (host: String, path: String)? {
            guard let address = SecretTypedAddress(host), address.path.isEmpty || path.isEmpty || path == address.path else { return nil }
            let tidy = (host: SecretHostRule(host: address.host, port: address.port).address,
                        path: address.path.isEmpty ? path : address.path)
            return tidy == (host, path) ? nil : tidy
        }
        guard let id else {
            if let tidy = tidied(host, pathPrefix) { (host, pathPrefix) = tidy }
            return
        }
        guard let index = additionalHosts.firstIndex(where: { $0.id == id }) else { return }
        var entry = additionalHosts[index]
        guard let tidy = tidied(entry.host, entry.pathPrefix) else { return }
        (entry.host, entry.pathPrefix) = tidy
        additionalHosts[index] = entry
    }

    /// The rule one pair of fields names. A host that can't be read stays as it
    /// was typed, for the checks of one or of several hosts. A bad port or IP
    /// address is refused here, where it can still be told from a bad name.
    private func rule(host: String, pathPrefix: String) throws(SecretFault) -> SecretHostRule {
        do throws(SecretFault) {
            let address = try SecretTypedAddress(reading: host)
            if address.path.isEmpty {
                return SecretHostRule(host: address.host, pathPrefix: pathPrefix, port: address.port)
            }
        } catch {
            switch error {
            case .portNotUnderstood, .hostAddressUnclear, .hostAddressRefused: throw error
            default: break
            }
        }
        return SecretHostRule(host: host, pathPrefix: pathPrefix)
    }

    /// The draft, or nil with `errors` filled in, field by field.
    func validate() -> SecretDraft? {
        tidyAddress()
        additionalHosts.map(\.id).forEach { tidyAddress(of: $0) }
        var errors: [Field: String] = [:]
        func check(_ field: Field, _ rule: () throws(SecretFault) -> Void) {
            do { try rule() } catch { errors[field] = error.sentence }
        }
        check(.name) { () throws(SecretFault) in try SecretRules.validateName(name) }
        if errors[.name] == nil, existingNames.contains(name) {
            errors[.name] = "\(SecretsViewModel.capitalized(computerLabel)) already has a secret called \(name). Choose another name."
        }

        let draft: SecretDraft?
        switch kind {
        case .sudoPassword:
            let material = SecretMaterial.sudoPassword(password)
            check(.password) { () throws(SecretFault) in try material.validate() }
            draft = SecretDraft(name: name, scope: .localProgram(SecretLocalProgramScope.root), material: material)
        case .apiKey:
            let prefix = pathPrefix.isEmpty ? nil : pathPrefix
            var rules: [SecretHostRule] = []
            check(.host) { () throws(SecretFault) in
                rules.append(try rule(host: host, pathPrefix: pathPrefix))
                for entry in additionalHosts { rules.append(try rule(host: entry.host, pathPrefix: entry.pathPrefix)) }
            }
            let scope = SecretScope.apiKey(rules: rules, location: location)
            if let unsupportedAddress {
                errors[.host] = unsupportedAddress
            } else if !additionalHosts.isEmpty || host.utf8.contains(0x2A) {
                if errors[.host] == nil {
                    check(.host) { () throws(SecretFault) in try scope.extended?.validateInput() }
                }
            } else {
                if errors[.host] == nil {
                    check(.host) { () throws(SecretFault) in try SecretRules.validateHost(rules[0].host) }
                }
                if let prefix {
                    check(.pathPrefix) { () throws(SecretFault) in try SecretRules.validatePathPrefix(prefix) }
                }
            }
            let location = self.location
            check(.location) { () throws(SecretFault) in try location.validate() }
            let material = SecretMaterial.apiKey(apiKey)
            check(.key) { () throws(SecretFault) in try material.validate() }
            // The computer hides a key in what commands print, and it can't do
            // that for a short one. A sign-in token has no such limit.
            if errors[.key] == nil, locationChoice != .basic, apiKey.utf8.count < SecretModule.minimumAPIKeyBytes {
                errors[.key] = SecretCode.secretKeyUnusable.sentence(reason: "too_short")
            }
            draft = SecretDraft(
                name: name, scope: scope,
                material: material)
        case .siteLogin:
            var canonical = origin
            let origins = [origin] + additionalSites.map(\.origin)
            if additionalSites.isEmpty {
                check(.origin) { () throws(SecretFault) in canonical = try SecretRules.canonicalOrigin(origin) }
            } else {
                check(.origin) { () throws(SecretFault) in
                    try SecretExtendedScope.siteLogin(origins: origins).validateInput()
                }
            }
            let link = otpauth.isEmpty ? nil : otpauth
            let material = SecretMaterial.siteLogin(username: username, password: password, otpauth: link)
            do {
                try material.validate()
            } catch {
                switch error {
                case .usernameTooLong: errors[.username] = error.sentence
                case .passwordTooLong: errors[.password] = error.sentence
                default: errors[.otpauth] = error.sentence
                }
            }
            draft = SecretDraft(name: name, scope: additionalSites.isEmpty ? .siteLogin(origin: canonical) :
                .extended(.siteLogin(origins: origins)), material: material)
        }
        self.errors = errors
        return errors.isEmpty ? draft : nil
    }

    /// Bearer carries no value; other locations preserve the entered user, name or pointer.
    var location: SecretLocation {
        switch locationChoice {
        case .bearer: .authorizationBearer
        case .basic: .authorizationBasic(locationValue)
        case .header: .header(locationValue)
        case .query: .query(locationValue)
        case .jsonPointer: .jsonPointer(locationValue)
        }
    }

    /// Checks, seals and sends. Returns true once the computer has stored it.
    @discardableResult
    func store() async -> Bool {
        guard !isBusy else { return false }
        if pending != nil { return await sendPending() }
        guard let draft = validate() else { return false }
        vaultHold = nil
        phase = .storing
        do {
            pending = try await session.seal(draft)
        } catch {
            // Nothing was sealed; the fields stay so the person can fix them.
            if case let .refused(refusal) = error { vaultHold = session.remotePairingHold(for: refusal) }
            phase = .failed(vaultHold?.text ?? Self.failureLine(error, computer: computerLabel), canRetry: false)
            return false
        }
        // Sealed: the secret is no longer needed here, except where the
        // computer's answer may ask for the same key again.
        let key = apiKey
        wipeSecret()
        if draft.scope.namesPortOrAddress { sealedKey = key }
        return await sendPending()
    }

    private func sendPending() async -> Bool {
        guard let pending else { return false }
        vaultHold = nil
        phase = .storing
        switch await session.send(pending) {
        case .stored:
            self.pending = nil
            sealedKey = nil
            phase = .stored
            Haptics.play(.success)
            return true
        case let .refused(refusal):
            // A refusal means the sealed copy is of no further use: it names
            // this name and this computer's current key.
            self.pending = nil
            defer { sealedKey = nil }
            if refusal.known == .secretPortUnsupported, let sealedKey {
                apiKey = sealedKey
                phase = .failed(refusal.sentence(computer: computerName), canRetry: false)
                return false
            }
            if let hold = session.remotePairingHold(for: refusal) {
                vaultHold = hold
                phase = .failed(hold.text, canRetry: false)
                return false
            }
            let line = refusal.known == .nameExists
                ? "\(SecretsViewModel.capitalized(computerLabel)) already has a secret called \(pending.name). Choose another name."
                : Self.depositRefusalLine(refusal, kind: kind, computer: computerName)
            if refusal.known == .nameExists { errors[.name] = line }
            phase = .failed(
                line + " The secret was cleared from this screen, so type it again to store it.",
                canRetry: false)
            return false
        case let .unanswered(failure, _):
            phase = .failed(Self.failureLine(failure, computer: computerLabel), canRetry: true)
            return false
        }
    }

    /// Empties every field that holds the secret itself.
    func wipeSecret() {
        apiKey = ""
        sealedKey = nil
        password = ""
        otpauth = ""
    }

    static func failureLine(_ failure: SecretCallFailure, computer: String) -> String {
        switch failure {
        case .transport, .unreadable:
            "\(SecretsViewModel.capitalized(computer)) didn't answer. Try again."
        case .refused, .local:
            failure.sentence(computer: computer)
        }
    }

    static func depositRefusalLine(_ refusal: SecretRefusal, kind: Kind, computer: String? = nil) -> String {
        switch refusal.known {
        case .invalidParams:
            "The vault didn't accept one of these hosts or fields. A wildcard can't cover a public domain such as *.github.io."
        case .limitExceeded:
            "Too many hosts or sites, or a field is too long."
        case .secretMultiHostDisabled:
            kind == .apiKey ? "The vault can't save a key for several hosts yet." :
                "The vault can't save a login for several sites yet."
        default: refusal.sentence(computer: computer)
        }
    }
}
