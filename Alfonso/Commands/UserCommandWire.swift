import Foundation
import SubcFed

/// The session a person's command acts on, exactly as Occipital named it in
/// the chat's `session.details` reply (`commandSubject: true`).
///
/// The app never assembles this itself: the runner name it carries is the id
/// of the runner module hosting the session, which differs from anything the
/// chat knows (a Pi chat's runner is not its harness). A chat whose details
/// carry no subject has no commands.
struct UserCommandSubject: Equatable, Sendable {
    /// The details reply's `subject` object, member for member.
    let members: [String: String]

    var runner: String { members["runner"] ?? "" }
    var harness: String { members["harness"] ?? "" }
    var session: String { members["session"] ?? "" }

    /// Reads `subject` from a details reply, or nil when the reply has none or
    /// its subject isn't the `{runner, harness, session}` triple of strings,
    /// each 1–256 characters, that the commands contract requires.
    static func fromDetails(_ data: Data) -> UserCommandSubject? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let subject = object["subject"] as? [String: Any]
        else { return nil }
        return UserCommandSubject(json: subject)
    }

    init?(json: [String: Any]) {
        var members: [String: String] = [:]
        for (key, value) in json {
            guard let text = value as? String else { return nil }
            members[key] = text
        }
        for key in ["runner", "harness", "session"] {
            guard let value = members[key], (1...256).contains(value.unicodeScalars.count) else { return nil }
        }
        self.members = members
    }

    /// The request's `subject`: `{kind: "session", session: <details subject>}`.
    var requestParams: [String: any Sendable] {
        ["kind": "session", "session": members]
    }
}

/// One command a module offers on the chat's session, from `commands.list`.
struct UserCommand: Equatable, Sendable, Identifiable {
    struct Arg: Equatable, Sendable {
        struct Option: Equatable, Sendable {
            let value: String
            let label: String
        }

        let key: String
        let kind: String
        let label: String
        let defaultValue: CommandArgumentValue?
        let options: [Option]

        var isEditable: Bool { ["text", "number", "choice", "toggle", "agent"].contains(kind) }

        func accepts(_ value: CommandArgumentValue) -> Bool {
            switch (kind, value) {
            case ("text", .string(let text)): return text.unicodeScalars.count <= 2_000
            case ("agent", .string(let name)): return (1...128).contains(name.unicodeScalars.count)
            case ("choice", .string(let value)): return options.contains { $0.value.utf8.elementsEqual(value.utf8) }
            case ("number", .number(let value)): return value.isFinite
            case ("toggle", .toggle): return true
            default: return false
            }
        }
    }

    /// The module that declared it, such as `magic-context`.
    let module: String
    let commandID: String
    let title: String
    let summary: String
    /// The declaration's subject kind: `session`, `agent` or `computer`.
    let subjectKind: String
    let args: [Arg]
    let effects: [String]
    /// Whether the declaration carries `run: {}`.
    let declaresRun: Bool

    /// Ids are unique per module, not across modules.
    var id: String { module + "/" + commandID }

    /// What the phone does once the preview is shown (`CommandConfirmation`).
    var confirmation: CommandConfirmation {
        CommandConfirmation(effects: effects, declaresRun: declaresRun)
    }

}

enum CommandArgumentValue: Equatable, Sendable {
    case string(String)
    case number(Double)
    case toggle(Bool)
    /// The app keeps the JSON default but never supplies a value for this kind.
    case uneditable(Data)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.string(a), .string(b)): return a.utf8.elementsEqual(b.utf8)
        case let (.number(a), .number(b)): return a == b
        case let (.toggle(a), .toggle(b)): return a == b
        case let (.uneditable(a), .uneditable(b)): return a == b
        default: return false
        }
    }

    var requestValue: (any Sendable)? {
        switch self {
        case .string(let value): return value
        case .number(let value): return value
        case .toggle(let value): return value
        case .uneditable: return nil
        }
    }
}

/// The reply to `commands.list`: `{commands: [{module, command}]}`.
enum UserCommandList {
    /// Commands for a session page the phone can offer. A malformed entry is
    /// left out rather than failing the list, so one module's mistake can't
    /// hide another module's commands.
    static func decode(_ data: Data) throws -> [UserCommand] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object["commands"] as? [Any]
        else { throw ManagementCallError(message: "commands.list: the reply has no commands") }
        return entries.compactMap { entry in
            guard let entry = entry as? [String: Any],
                  let module = entry["module"] as? String, !module.isEmpty,
                  let command = entry["command"] as? [String: Any]
            else { return nil }
            return decodeCommand(command, module: module)
        }
        .filter { $0.subjectKind == "session" }
    }

    static func decodeCommand(_ json: [String: Any], module: String) -> UserCommand? {
        guard let id = json["id"] as? String, !id.isEmpty,
              let title = json["title"] as? String, !title.isEmpty,
              let summary = json["summary"] as? String,
              let subject = json["subject"] as? String,
              let effects = json["effects"] as? [String], !effects.isEmpty,
              let rawArgs = json["args"] as? [[String: Any]]
        else { return nil }
        let args = rawArgs.compactMap(decodeArg)
        guard args.count == rawArgs.count, Set(args.map(\.key)).count == args.count else { return nil }
        return UserCommand(
            module: module, commandID: id, title: title, summary: summary, subjectKind: subject,
            args: args, effects: effects, declaresRun: json["run"] is [String: Any])
    }

    private static func decodeArg(_ json: [String: Any]) -> UserCommand.Arg? {
        guard let key = json["key"] as? String, !key.isEmpty,
              let kind = json["kind"] as? String, !kind.isEmpty,
              let label = json["label"] as? String
        else { return nil }
        var options: [UserCommand.Arg.Option] = []
        if kind == "choice" {
            guard let raw = json["options"] as? [[String: Any]], !raw.isEmpty else { return nil }
            var seen = Set<Data>()
            for option in raw {
                guard let value = option["value"] as? String,
                      seen.insert(Data(value.utf8)).inserted,
                      let label = option["label"] as? String
                else { return nil }
                options.append(.init(value: value, label: label))
            }
        }

        let value: CommandArgumentValue?
        if let raw = json["default"] {
            switch kind {
            case "text", "agent", "choice": value = (raw as? String).map(CommandArgumentValue.string)
            case "number": value = UserCommandPreview.number(raw).map(CommandArgumentValue.number)
            case "toggle":
                guard let bool = raw as? NSNumber, CFGetTypeID(bool) == CFBooleanGetTypeID() else { return nil }
                value = .toggle(bool.boolValue)
            default:
                if kind == "session" {
                    guard let session = raw as? [String: Any], Set(session.keys) == ["runner", "harness", "session"],
                          UserCommandSubject(json: session) != nil else { return nil }
                }
                value = (try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys, .fragmentsAllowed]))
                    .map(CommandArgumentValue.uneditable)
            }
            guard value != nil else { return nil }
        } else {
            value = nil
        }
        let arg = UserCommand.Arg(key: key, kind: kind, label: label, defaultValue: value, options: options)
        let isReadable = value.map { !arg.isEditable || arg.accepts($0) } ?? arg.isEditable
        return isReadable ? arg : nil
    }
}

/// One fact as the module sent it, kept as JSON so the shared library
/// (`FactFormatting`) words it and judges it, rather than this app.
struct CommandFact: Equatable, Sendable {
    let json: String

    init(json: String) { self.json = json }

    init?(object: Any) {
        guard JSONSerialization.isValidJSONObject([object]),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed]),
              let text = String(data: data, encoding: .utf8)
        else { return nil }
        json = text
    }
}

/// `Preview`: `{version, available, reason?, effect?, facts?, figure?, table?}`.
struct UserCommandPreview: Equatable, Sendable {
    struct Figure: Equatable, Sendable {
        let label: String
        let value: Double
        let unit: String
        let was: Double?
    }

    struct Table: Equatable, Sendable {
        struct Row: Equatable, Sendable {
            let label: String
            /// Each cell is a fact without its label.
            let cells: [CommandFact]
        }
        let columns: [String]
        let rows: [Row]
    }

    let version: String
    let available: Bool
    let reason: String?
    let effect: String?
    let facts: [CommandFact]
    let figure: Figure?
    let table: Table?

    static func decode(_ data: Data) throws -> UserCommandPreview {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String, !version.isEmpty,
              let available = object["available"] as? Bool
        else { throw ManagementCallError(message: "commands.preview: the reply isn't a preview") }
        let figure = (object["figure"] as? [String: Any]).flatMap { figure -> Figure? in
            guard let label = figure["label"] as? String,
                  let value = number(figure["value"])
            else { return nil }
            return Figure(label: label, value: value, unit: figure["unit"] as? String ?? "count",
                          was: number(figure["was"]))
        }
        // A null table counts as none.
        let table = (object["table"] as? [String: Any]).flatMap { table -> Table? in
            guard let columns = table["columns"] as? [String],
                  let rows = table["rows"] as? [Any]
            else { return nil }
            return Table(columns: columns, rows: rows.compactMap { raw in
                guard let row = raw as? [String: Any],
                      let label = row["label"] as? String,
                      let cells = row["cells"] as? [Any]
                else { return nil }
                return Table.Row(label: label, cells: cells.compactMap(CommandFact.init(object:)))
            })
        }
        return UserCommandPreview(
            version: version, available: available,
            reason: object["reason"] as? String,
            effect: object["effect"] as? String,
            facts: (object["facts"] as? [Any] ?? []).compactMap(CommandFact.init(object:)),
            figure: figure, table: table)
    }

    /// A finite JSON number, never a boolean.
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite
        else { return nil }
        return number.doubleValue
    }
}

/// `RunReply`: `{outcome, facts?, open?}`.
struct UserCommandRunReply: Equatable, Sendable {
    struct Open: Equatable, Sendable {
        /// `ask`, `artifact` or `work_item`.
        let kind: String
        let id: String
    }

    let outcome: String
    let facts: [CommandFact]
    let open: Open?

    static func decode(_ data: Data) throws -> UserCommandRunReply {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let outcome = object["outcome"] as? String, !outcome.isEmpty
        else { throw ManagementCallError(message: "commands.run: the reply has no outcome") }
        let open = (object["open"] as? [String: Any]).flatMap { open -> Open? in
            guard let kind = open["kind"] as? String, let id = open["id"] as? String, !id.isEmpty else { return nil }
            return Open(kind: kind, id: id)
        }
        return UserCommandRunReply(
            outcome: outcome,
            facts: (object["facts"] as? [Any] ?? []).compactMap(CommandFact.init(object:)),
            open: open)
    }
}

/// The request bodies of the three relay operations Occipital serves to the
/// app. Each carries exactly its contract members: Occipital refuses unknown
/// fields, which is why these operations are identity-free
/// (`FedManagementClient.identityFreeOperations`).
enum UserCommandRequests {
    static func list(subject: UserCommandSubject) -> [String: any Sendable] {
        ["subject": subject.requestParams]
    }

    static func preview(
        _ command: UserCommand, subject: UserCommandSubject, args: [String: CommandArgumentValue] = [:]
    ) -> [String: any Sendable] {
        ["module": command.module, "id": command.commandID, "subject": subject.requestParams,
         "args": args.compactMapValues(\.requestValue)]
    }

    static func run(
        _ command: UserCommand, subject: UserCommandSubject, args: [String: CommandArgumentValue] = [:],
        previewVersion: String, requestID: String
    ) -> [String: any Sendable] {
        ["module": command.module, "id": command.commandID, "subject": subject.requestParams,
         "args": args.compactMapValues(\.requestValue), "preview_version": previewVersion, "request_id": requestID]
    }

    /// A fresh run id: 1–64 characters of `[A-Za-z0-9_-]`.
    static func makeRequestID() -> String {
        "ios-" + UUID().uuidString.lowercased()
    }
}

enum CommandArgumentRefusal {
    static func field(in error: any Error) -> String? {
        guard error.managementCode == "invalid_params",
              case .object(let detail)? = error.managementDetail,
              case .string(let field)? = detail["field"] else { return nil }
        return field
    }
}
