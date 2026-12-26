import Foundation
import Darwin

/// A program run on the computer (sudo, or an ssh login) that needs a vault secret, as the
/// agent's tool layer (AFT) described it to the vault. The agent's own claims (purpose,
/// expected prompt, whether it can be undone) stay separate from the program facts.
struct SecretLocalUse: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case sudo(user: String)
        case ssh(user: String, host: String, port: Int64)

        init(object value: Any?, program: String, use: String) throws(SecretReplyFault) {
            guard let object = value as? [String: Any], let user = object["user"] as? String,
                  !user.isEmpty, user.utf8.count <= 64, !user.hasPrefix("-"),
                  user.utf8.allSatisfy({ Self.userBytes.contains($0) })
            else { throw .malformed("target") }
            switch (program, use) {
            case ("sudo", "sudo_password"):
                try SecretStatementReader.requireKeys(object, ["user"], field: "target")
                self = .sudo(user: user)
            case ("ssh", "ssh_sign"):
                try SecretStatementReader.requireKeys(object, ["user", "host", "port"], field: "target")
                guard let host = object["host"] as? String, Self.isHost(host) else { throw .malformed("target") }
                let port = try SecretStatementReader.integer(object, "port")
                guard (1...65535).contains(port) else { throw .malformed("port") }
                self = .ssh(user: user, host: host, port: port)
            default: throw .malformed("use")
            }
        }

        private static let userBytes = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-".utf8)

        private static func isHost(_ host: String) -> Bool {
            guard !host.isEmpty, host.utf8.count <= 253 else { return false }
            if host.contains(":") {
                var address = in6_addr()
                guard host.withCString({ inet_pton(AF_INET6, $0, &address) }) == 1 else { return false }
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                guard inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count)) != nil else { return false }
                return String(cString: buffer) == host
            }
            if host.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }) {
                let parts = host.split(separator: ".", omittingEmptySubsequences: false)
                return parts.count == 4 && parts.allSatisfy { part in
                    guard let number = UInt8(part) else { return false }
                    return String(number) == part
                }
            }
            return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
                !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                    && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            }
        }

        var display: String {
            switch self {
            case let .sudo(user): user
            case let .ssh(user, host, port): "\(user)@\(host.contains(":") ? "[\(host)]" : host)" + (port == 22 ? "" : ":\(port)")
            }
        }

        var object: [String: any Sendable] {
            switch self {
            case let .sudo(user): ["user": user]
            case let .ssh(user, host, port): ["user": user, "host": host, "port": port]
            }
        }
    }

    struct Key: Equatable, Sendable {
        let credentialID: String
        let incarnation: String
        let fingerprint: String

        static func isFingerprint(_ text: String) -> Bool {
            guard text.hasPrefix("SHA256:"), text.utf8.count == 50,
                  let bytes = Data(base64Encoded: String(text.dropFirst(7)) + "="), bytes.count == 32
            else { return false }
            return "SHA256:" + bytes.base64EncodedString().dropLast() == text
        }
    }

    let program: String
    let use: String
    let command: String
    let target: Target
    let workdir: String
    let purpose: String?
    let expects: String?
    let undoable: String?
    let key: Key?

    /// Recognizes the shell-quoted remote command token, not a substring of a path or argument.
    var isGitOverSSH: Bool {
        guard program == "ssh", Self.isSingleLineText(command),
              let words = Self.shellWords(command), words.count > 2,
              Self.isSSH(ComputerPath(words[0]))
        else { return false }
        var index = 1
        while index < words.count, words[index].hasPrefix("-") {
            let option = words[index]
            index += 1
            switch option {
            case "-T", "-q": break
            case "-p":
                guard index < words.count, words[index].utf8.allSatisfy({ (48...57).contains($0) }),
                      let port = UInt16(words[index]), port > 0 else { return false }
                index += 1
            default: return false
            }
        }
        guard index + 1 < words.count else { return false }
        let tail = Array(words[(index + 1)...])
        let metacharacters = Set(";&|`$()<>\\\n\r")
        guard tail.allSatisfy({ !$0.contains(where: metacharacters.contains) }) else { return false }
        let remote = tail.count == 1 ? Self.shellWords(tail[0]) : tail
        guard let remote, remote.count == 2, !remote[1].isEmpty,
              !remote[1].contains(where: metacharacters.contains)
        else { return false }
        return remote[0] == "git-receive-pack" || remote[0] == "git-upload-pack"
    }

    /// Windows ends a program's file name in `.exe` and ignores its case.
    private static func isSSH(_ program: ComputerPath) -> Bool {
        guard let name = program.parts.last else { return false }
        return name == "ssh" || program.isWindows && name.lowercased() == "ssh.exe"
    }

    private static func shellWords(_ text: String) -> [String]? {
        var words: [String] = [], word = ""
        var quote: Character?, escaped = false, started = false
        for character in text {
            if escaped {
                // Accept only the apostrophe escape used between single-quoted argv fragments.
                guard character == "'", quote == nil else { return nil }
                word.append(character); escaped = false; started = true; continue
            }
            if character == "\\", quote != "'" { escaped = true; started = true; continue }
            if let delimiter = quote {
                if character == delimiter { quote = nil } else { word.append(character) }
                started = true
            } else if character == "'" || character == "\"" {
                quote = character; started = true
            } else if character == " " {
                if started { words.append(word); word = ""; started = false }
            } else { word.append(character); started = true }
        }
        guard quote == nil, !escaped else { return nil }
        if started { words.append(word) }
        return words
    }

    var factLines: [String] {
        var lines = ["Program: \(program)", "Command: \(command)", "Target: \(target.display)", "Folder: \(workdir)"]
        if let key { lines += ["Key: \(key.credentialID)", key.fingerprint] }
        if isGitOverSSH { lines.append("git over ssh") }
        if case let .sudo(user) = target { lines.append("Runs as \(user), outside AFT's sandbox.") }
        return lines
    }

    var agentLines: [String] {
        var lines: [String] = []
        if let purpose { lines.append("The Fonso says: \(purpose)") }
        if let expects { lines.append("The Fonso expects: \(expects)") }
        switch undoable {
        case "yes": lines.append("The Fonso says this can be undone.")
        case "no": lines.append("The Fonso says this can't be undone.")
        case "unknown": lines.append("The Fonso says it doesn't know whether this can be undone.")
        default: break
        }
        return lines
    }

    func title(computer: String) -> String {
        program == "sudo" ? "Use the sudo password on \(computer)?"
            : "Log in to \(target.display) with the ssh key?"
    }

    static func text(_ object: [String: Any], _ field: String, cap: Int) throws(SecretReplyFault) -> String {
        guard let text = object[field] as? String, !text.isEmpty, text.utf8.count <= cap,
              isSingleLineText(text)
        else { throw .malformed(field) }
        return text
    }

    static func isCredentialID(_ id: String) -> Bool {
        id.hasPrefix("signing:") && (9...256).contains(id.utf8.count) && isSingleLineText(id)
    }

    static func isSingleLineText(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }
    }
}

/// Local-use statements name an agent or explicitly carry null, and contain either a sudo secret or an ssh key.
///
/// `v2` (`fleetTag`) is drawn up by a vault in fleet mode: the v1 object plus
/// `mode: "fleet"`, never with `asking_member_id`, and offering exactly
/// `once`, for sudo and ssh alike.
struct SecretLocalStatement {
    static let tag = "ck-secret-local-use-statement/v1"
    static let fleetTag = "ck-secret-local-use-statement/v2"
    let requestID: String
    let memberID: String
    let askingMemberID: String?
    let scope: SecretUseStatement.Scope
    let agentID: String?
    let coverage: String
    let identity: SecretStatementSecret
    let use: SecretLocalUse
    let durations: [SecretModule.Duration]
    let requestExpiresAtMillis: Int64
    let isFleet: Bool

    init(root: [String: Any]) throws(SecretReplyFault) {
        let sudo = root["use"] as? String == "sudo_password"
        let fleet = root["v"] as? String == Self.fleetTag
        var keys: Set<String> = ["v", "request_id", "member_id", "scope", "agent_id", "coverage", "program", "use",
                                 "command", "target", "workdir", "durations", "request_expires_at_ms"]
        keys.formUnion(sudo ? ["secret", "purpose", "expects", "undoable"] : ["key"])
        if fleet { keys.insert("mode") }
        // A fleet statement is never forwarded, so its key set leaves
        // `asking_member_id` out and refuses one that carries it.
        let forwarded = !fleet && root.keys.contains("asking_member_id")
        try SecretStatementReader.requireKeys(root, SecretStatementReader.keys(keys, forwarded: forwarded))
        guard root["v"] as? String == Self.tag || fleet,
              let program = root["program"] as? String, let use = root["use"] as? String,
              let scope = root["scope"] as? [String: Any]
        else { throw .malformed("statement") }
        if fleet { try SecretStatementReader.requireFleetMode(root) }
        isFleet = fleet
        requestID = try SecretStatementReader.ulid(root, "request_id")
        memberID = try SecretStatementReader.memberID(root)
        askingMemberID = try SecretStatementReader.askingMemberID(root, forwarded: forwarded, memberID: memberID)
        try SecretStatementReader.requireKeys(scope, ["owner", "kind", "ref", "epoch"], field: "scope")
        guard let owner = scope["owner"] as? String, !owner.isEmpty,
              let kind = scope["kind"] as? String, ["head", "worker"].contains(kind),
              let ref = scope["ref"] as? String, !ref.isEmpty,
              root["coverage"] as? String == "scope"
        else { throw .malformed("scope") }
        self.scope = .init(owner: owner, kind: kind, ref: ref, epoch: try SecretStatementReader.integer(scope, "epoch"))
        coverage = "scope"
        if root["agent_id"] is NSNull {
            agentID = nil
        } else {
            agentID = try SecretLocalUse.text(root, "agent_id", cap: 256)
        }
        let key: SecretLocalUse.Key?
        if sudo {
            identity = try SecretStatementReader.secret(root)
            guard identity.kind == "local_program", (try? SecretRules.validateName(identity.name)) != nil,
                  let undoable = root["undoable"] as? String, ["yes", "no", "unknown"].contains(undoable)
            else { throw .malformed("secret") }
            key = nil
        } else {
            guard let object = root["key"] as? [String: Any] else { throw .malformed("key") }
            try SecretStatementReader.requireKeys(object, ["credential_id", "incarnation", "fingerprint"], field: "key")
            guard let id = object["credential_id"] as? String, SecretLocalUse.isCredentialID(id),
                  let incarnation = object["incarnation"] as? String, incarnation.utf8.count == 32,
                  incarnation.utf8.allSatisfy(SecretRules.isLowercaseHex),
                  let fingerprint = object["fingerprint"] as? String, SecretLocalUse.Key.isFingerprint(fingerprint)
            else { throw .malformed("key") }
            key = .init(credentialID: id, incarnation: incarnation, fingerprint: fingerprint)
            identity = .init(name: id, kind: "ssh_key", incarnation: incarnation)
        }
        let command = try SecretLocalUse.text(root, "command", cap: 2048)
        let workdir = try SecretLocalUse.text(root, "workdir", cap: 1024)
        guard ComputerPath(workdir).isAbsolute else { throw .malformed("workdir") }
        self.use = try SecretLocalUse(
            program: program, use: use, command: command,
            target: .init(object: root["target"], program: program, use: use), workdir: workdir,
            purpose: sudo ? SecretLocalUse.text(root, "purpose", cap: 512) : nil,
            expects: sudo ? SecretLocalUse.text(root, "expects", cap: 512) : nil,
            undoable: root["undoable"] as? String, key: key)
        // A fleet vault offers a local program only once: it refuses a
        // session for one when answered, and its filing refuses `hour`.
        let allowed = fleet || sudo ? ["once"] : ["once", "hour", "session"]
        guard let offered = root["durations"] as? [String], offered == allowed
        else { throw .malformed("durations") }
        durations = offered.compactMap(SecretModule.Duration.init(rawValue:))
        requestExpiresAtMillis = try SecretStatementReader.integer(root, "request_expires_at_ms")
    }
}

extension SecretUseStatement {
    var localUse: SecretLocalUse? {
        if case let .localProgram(use) = use { use } else { nil }
    }
}
