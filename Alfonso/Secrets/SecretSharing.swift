import Foundation

/// What a row of `secret.list` says about the computers the secret is on.
struct SecretSharing: Equatable, Sendable {
    /// Kept on the computer that lists it. The vault marks only such rows, so
    /// a missing mark means that the secret is shared.
    var isKeptOnOneComputer = false
    /// The versions sync keeps of the secret, or nil while sync has none.
    var versions: [SignInVersion]?
    /// Two computers saved different values, and none has been chosen yet.
    var hasConflict = false
    /// False when these members came in a form this app doesn't know. The
    /// secret is listed all the same, but it can't be kept or shared.
    var isUnderstood = true

    init(isKeptOnOneComputer: Bool = false, versions: [SignInVersion]? = nil, hasConflict: Bool = false) {
        self.isKeptOnOneComputer = isKeptOnOneComputer
        self.versions = versions
        self.hasConflict = hasConflict
    }

    init(row: [String: Any]) {
        if let value = row["this_computer_only"] {
            if let mark = value as? Bool { isKeptOnOneComputer = mark } else { isUnderstood = false }
        }
        if let value = row["sync"] {
            versions = Self.versions(value)
            if versions == nil { isUnderstood = false }
        }
        hasConflict = row["sync_conflict"] != nil
    }

    private static func versions(_ value: Any) -> [SignInVersion]? {
        guard let items = (value as? [String: Any])?["items"] as? [[String: Any]], !items.isEmpty else { return nil }
        var versions: [SignInVersion] = []
        for item in items {
            guard let id = item["item_id"] as? String, !id.isEmpty,
                  let version = try? SecretStatementReader.integer(item, "version") else { return nil }
            versions.append(SignInVersion(itemID: id, version: Int(version)))
        }
        return Set(versions.map(\.itemID)).count == versions.count ? versions : nil
    }
}

/// `manage.secret_set_this_computer_only`: keeps a Fonso's secret on the
/// computer that gets the request, or shares it with the others again.
struct SecretSharingChange: Equatable, Sendable {
    let name: String
    let incarnation: String
    let only: Bool
    /// The versions of a synced secret that is kept. Sharing names none.
    let items: [SignInVersion]?

    var params: [String: any Sendable] {
        var params: [String: any Sendable] = ["name": name, "incarnation": incarnation, "this_computer_only": only]
        if let items { params["items"] = SignInVersion.params(items) }
        return params
    }
}

extension SecretListEntry {
    /// Keeps the secret on the one computer that listed this row, or shares it
    /// again when it's kept there already; nil when neither may be offered.
    ///
    /// Sync never shares a secret for a program on the computer. With different
    /// values the person chooses one first. A row that the computer can't read
    /// is left alone: to keep it there would delete the good copies elsewhere.
    var changeComputers: SecretSharingChange? {
        guard isActive, sharing.isUnderstood, !sharing.hasConflict,
              [SecretModule.Kind.agentAPIKey, .siteLogin].contains(where: { $0.rawValue == kind }) else { return nil }
        let only = !sharing.isKeptOnOneComputer
        return SecretSharingChange(name: name, incarnation: incarnation, only: only, items: only ? sharing.versions : nil)
    }

    var keptCopy: KeptOnOneComputer.Copy { .init(incarnation: incarnation, versions: sharing.versions) }

    /// Whether a row of the same name on another computer is this secret, in
    /// this version or another: they share something that was saved once.
    /// Without sync no other computer has this one.
    func isSameSecret(as other: SecretListEntry) -> Bool {
        guard name == other.name, kind == other.kind, let mine = sharing.versions, let theirs = other.sharing.versions else { return false }
        return !Set(mine.map(\.itemID)).isDisjoint(with: theirs.map(\.itemID))
    }
}
