import Foundation

/// A standing sending or reply-only email rule for one account on one computer.
struct PermissionEmailScope: Equatable, Sendable {
    enum Method: String, Sendable {
        case gmail
        case appleMail = "apple_mail"
    }

    enum Account: Hashable, Sendable {
        case gmail(address: String, credentialID: String, accountID: String)
        case appleMail(address: String, mailAccountID: String)

        var address: String {
            switch self {
            case let .gmail(address, _, _), let .appleMail(address, _): return address
            }
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.gmail(lAddress, lCredential, lAccount), .gmail(rAddress, rCredential, rAccount)):
                return sameBytes(lAddress, rAddress) && sameBytes(lCredential, rCredential) && sameBytes(lAccount, rAccount)
            case let (.appleMail(lAddress, lAccount), .appleMail(rAddress, rAccount)):
                return sameBytes(lAddress, rAddress) && sameBytes(lAccount, rAccount)
            default: return false
            }
        }

        func hash(into hasher: inout Hasher) {
            let fields = switch self {
            case let .gmail(address, credentialID, accountID): ["gmail", address, credentialID, accountID]
            case let .appleMail(address, mailAccountID): ["apple_mail", address, mailAccountID]
            }
            for field in fields { hasher.combine(Data(field.utf8)) }
        }
    }

    enum Recipients: Equatable, Sendable {
        case exact(String)
        case domain(String)
        case anyone

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.exact(lValue), .exact(rValue)), let (.domain(lValue), .domain(rValue)):
                return sameBytes(lValue, rValue)
            case (.anyone, .anyone): return true
            default: return false
            }
        }
    }

    let computerID: String
    let method: Method
    let account: Account
    let connectionID: String?
    let from: [String]
    /// Sending destinations; a reply-only rule has none and uses its single `from` address instead.
    let recipients: Recipients?
    let isReply: Bool

    init?(_ value: Any?, module: String, scope: String, effect: String? = nil) {
        let isReply = scope == "email_reply"
        guard scope == "email_send" || isReply,
              let fields = value as? [String: Any],
              let name = fields["method"] as? String, let method = Method(rawValue: name),
              let computer = fields["computer"] as? String, computer.utf8.count == 32,
              computer.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let accountFields = fields["account"] as? [String: Any],
              let address = accountFields["address"] as? String, Self.isAddress(address),
              let from = fields["from"] as? [String], (1...64).contains(from.count),
              from.allSatisfy(Self.isAddress)
        else { return nil }

        let recipients: Recipients?
        if isReply {
            // A reply rule is an allow for exactly the address that received the original mail.
            guard effect == nil, from.count == 1,
                  let recipientFields = fields["recipients"] as? [String: Any],
                  Set(recipientFields.keys) == ["kind"], recipientFields["kind"] as? String == "replies"
            else { return nil }
            recipients = nil
        } else {
            guard let parsed = Self.parseRecipients(fields["recipients"]) else { return nil }
            recipients = parsed
        }

        // Swift String equality folds canonically equivalent spellings; the wire rule compares UTF-8 bytes.
        let fromBytes = Set(from.map { Data($0.utf8) })
        guard fromBytes.count == from.count, isReply || fromBytes.contains(Data(address.utf8)) else { return nil }

        let account: Account
        let commonKeys: Set<String> = ["method", "computer", "account", "from", "recipients"]
        switch (module, method) {
        case ("plexus", .gmail):
            guard Set(fields.keys) == commonKeys.union(["connection_id"]),
                  let connection = Self.accountID(fields["connection_id"]),
                  Set(accountFields.keys) == ["address", "credential_id", "account_id"],
                  let credentialID = Self.accountID(accountFields["credential_id"]),
                  let accountID = Self.accountID(accountFields["account_id"]) else { return nil }
            connectionID = connection
            account = .gmail(address: address, credentialID: credentialID, accountID: accountID)
        case ("cerebellum", .appleMail):
            connectionID = nil
            guard Set(fields.keys) == commonKeys, Set(accountFields.keys) == ["address", "mail_account_id"],
                  let mailAccountID = Self.accountID(accountFields["mail_account_id"]) else { return nil }
            account = .appleMail(address: address, mailAccountID: mailAccountID)
        default: return nil
        }

        self.computerID = computer
        self.method = method
        self.account = account
        self.from = from
        self.recipients = recipients
        self.isReply = isReply
    }

    static func accountID(_ value: Any?) -> String? {
        guard let id = value as? String, (1...256).contains(id.utf8.count),
              id.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control }) else { return nil }
        return id
    }

    static func isAddress(_ value: String) -> Bool {
        guard (3...254).contains(value.utf8.count), value.unicodeScalars.allSatisfy({
            !$0.properties.isWhitespace && $0.properties.generalCategory != .control
        }) else { return false }
        let parts = value.utf8.split(separator: 0x40, omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty }
    }

    private static func parseRecipients(_ value: Any?) -> Recipients? {
        guard let fields = value as? [String: Any], let kind = fields["kind"] as? String else { return nil }
        if kind == "anyone", Set(fields.keys) == ["kind"] { return .anyone }
        guard Set(fields.keys) == ["kind", "value"], let target = fields["value"] as? String else { return nil }
        switch kind {
        case "exact" where isAddress(target): return .exact(target)
        case "domain" where isDomain(target): return .domain(target)
        default: return nil
        }
    }

    static func isDomain(_ value: String) -> Bool {
        guard (1...253).contains(value.utf8.count) else { return false }
        return value.utf8.split(separator: 0x2e, omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.count) && label.first != 0x2d && label.last != 0x2d
                && label.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 0x2d }
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.computerID == rhs.computerID && lhs.method == rhs.method && lhs.account == rhs.account
            && lhs.isReply == rhs.isReply
            && lhs.connectionID.map { Data($0.utf8) } == rhs.connectionID.map { Data($0.utf8) }
            && lhs.from.count == rhs.from.count && zip(lhs.from, rhs.from).allSatisfy { sameBytes($0.0, $0.1) }
            && lhs.recipients == rhs.recipients
    }

    private static func sameBytes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }
}
