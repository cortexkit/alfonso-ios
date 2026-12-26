import Foundation

enum ChatToolKinds {
    // These are transcript items, not tool rules. In particular, a peer_send
    // promoted to a sent message is classified by the fold, not by its tool name.
    enum NonTool: String, Sendable {
        case thinking, commentary, sent, arrivals, rides
    }

    struct Tally: Equatable, Sendable {
        struct Noun: Equatable, Sendable {
            let singular: String
            let plural: String
        }

        let verb: String
        var noun: Noun? = nil
        var once = false
        /// The things the call acted on, so a stretch counts each once.
        /// Empty counts the call once.
        var things: [String] = []

        /// Calls with the same verb and thing count as one kind, whichever
        /// tool made them, as the shared library counts them.
        var key: String { [verb, noun?.singular ?? "", noun?.plural ?? ""].joined(separator: "\u{1F}") }
    }

    /// What a call's row says, shared by the working line and call rows,
    /// independent of layout. The desktop's table (`src/chat/tools.rs`,
    /// `row`), word for word; `symbol` is the SF Symbol nearest the
    /// desktop's Lucide icon.
    struct RowText: Equatable, Sendable {
        enum Note: Equatable, Sendable { case muted(String) }

        var title: String
        var subtitle = ""
        var monospaced = false
        var cutsMiddle = false
        var note: Note? = nil
        var symbol = "wrench.adjustable"
        /// Words under the row's line: a room post's text.
        var body: String? = nil
        /// What the Alfonso is doing while the call runs, where the title is a
        /// sentence rather than a name: the verb of the call's count and a
        /// sentence title read wrongly together (\"Starting Start a worker\").
        var doing: String? = nil
    }

    static func kind(of call: AgentToolCall, using rules: ChatLevelsTable.ToolKinds) -> String {
        rules.kind(for: call.name, input: input(for: call))
    }

    static func input(for call: AgentToolCall) -> [String: Any] {
        func object(_ text: String?) -> [String: Any] {
            guard let text, let decoded = try? JSONSerialization.jsonObject(with: Data(text.utf8))
            else { return [:] }
            return decoded as? [String: Any] ?? [:]
        }

        var projected = object(call.input)
        // A projected field may end in an elision, so don't count its text as a
        // distinct path or match it against a rule. The complete arguments win.
        for field in call.inputTruncatedFields where field.hasPrefix("/") {
            let topLevel = field.dropFirst().prefix(while: { $0 != "/" })
            let key = topLevel.replacingOccurrences(of: "~1", with: "/")
                .replacingOccurrences(of: "~0", with: "~")
            projected.removeValue(forKey: key)
        }
        if !call.argumentsTruncated {
            projected.merge(object(call.argumentsJSON), uniquingKeysWith: { _, exact in exact })
        }
        return projected
    }

    static func tally(tool: String, input: [String: Any]) -> Tally {
        func named(_ verb: String, _ one: String, _ many: String, _ thing: String = "") -> Tally {
            Tally(verb: verb, noun: .init(singular: one, plural: many), things: thing.isEmpty ? [] : [thing])
        }
        func action(_ verb: String, once: Bool = false) -> Tally {
            Tally(verb: verb, once: once)
        }
        let verb = word(input, "action")
        switch tool {
        case "read", "outline", "aft_outline", "zoom", "aft_zoom":
            return named("Read", "file", "files", path(input))
        case "edit", "patch", "apply_patch": return named("Edited", "file", "files", path(input))
        case "write": return named("Wrote", "file", "files", path(input))
        case "bash": return named("Ran", "command", "commands")
        case "grep", "glob", "search", "aft_search", "github_code_search", "code_search", "ctx_search":
            return named("Searched", "time", "times")
        case "web_search": return action("Searched the web")
        case "computer_use": return action("Used the computer")
        case "browser_use": return action("Used the browser")
        case "board" where word(input, "verb") == "show": return action("Read the board")
        case "board": return action("Updated the board")
        case "room" where verb == "post": return named("Wrote to", "channel", "channels", word(input, "room_id"))
        case "room": return action("Managed rooms", once: true)
        case "room_wait": return named("Read", "channel", "channels", word(input, "room_id"))
        case "ask" where verb.isEmpty || verb == "create": return named("Asked", "question", "questions")
        case "ask": return named("Updated", "ask", "asks", word(input, "id"))
        case "work" where verb == "run": return named("Started", "worker", "workers")
        case "work": return action("Managed workers", once: true)
        case "sidekick": return action("Asked sidekick")
        case "ctx_reduce": return action("Stamped old outputs", once: true)
        // Only `write` saves a memory, and each action counts on its own, so
        // the one line that sums up a run of calls never says it saved what it
        // archived or left unchanged. A merge or a look-up can take several
        // memories in one call, so those aren't counted.
        case "ctx_memory" where verb == "write": return named("Saved", "memory", "memories")
        case "ctx_memory" where verb == "update": return named("Updated", "memory", "memories")
        case "ctx_memory" where verb == "archive": return named("Archived", "memory", "memories")
        case "ctx_memory" where verb == "accept":
            return named("Accepted", "memory change", "memory changes")
        case "ctx_memory" where verb == "keep":
            return named("Kept", "memory unchanged", "memories unchanged")
        case "ctx_memory" where verb == "merge": return action("Merged memories", once: true)
        case "ctx_memory" where verb == "get": return action("Looked up memories", once: true)
        case "ctx_memory": return action("Managed memories", once: true)
        case "bash_watch", "bash_status": return named("Waited on", "command", "commands", word(input, "taskId"))
        case "bash_kill": return named("Stopped", "command", "commands", word(input, "taskId"))
        case "codemode": return named("Ran", "program", "programs")
        case "flow": return named("Set", "timer", "timers")
        case "notify": return named("Sent", "notice", "notices")
        default: return action("Called \(tool)")
        }
    }

    /// The task that a call is about: it waits for that background command,
    /// looks at it, writes to it or stops it.
    static func backgroundTask(tool: String, input: [String: Any]) -> String? {
        guard ["bash_status", "bash_watch", "bash_kill", "bash_write"].contains(tool) else { return nil }
        let task = word(input, "taskId")
        return task.isEmpty ? nil : task
    }

    /// The task and the description of a command that `call` left running in
    /// the background, once its reply (`record`) has given the task's id. To a
    /// person the id says nothing, so later calls about it take the description.
    static func startedTask(by call: AgentToolCall, record: String?) -> (task: String, name: String)? {
        guard call.name == "bash", let record, record.contains("\"taskId\""),
              let task = (ToolCallJSON.decode(record) as? [String: Any])?["taskId"] as? String, !task.isEmpty else { return nil }
        let name = word(input(for: call), "description").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : (task, name)
    }

    static func doing(tool: String, row: RowText, tally: Tally) -> String {
        if tool == "bash" { return row.title }
        if let doing = row.doing { return doing }
        // A row titled with a sentence that starts with what was done (an
        // ask's "Asked you", "Read a room") reads in the present by itself:
        // "Asking you", never "Asking Asked you".
        let titleWords = row.title.split(separator: " ", maxSplits: 1)
        if titleWords.count == 2, let now = present(String(titleWords[0])) {
            return "\(now) \(titleWords[1])"
        }
        let words = tally.verb.split(separator: " ", maxSplits: 1)
        let first = words.first.map(String.init) ?? ""
        return ([present(first) ?? first] + words.dropFirst().map(String.init)
                + (tally.noun == nil || row.title.isEmpty ? [] : [row.title]))
            .joined(separator: " ")
    }

    /// A verb that says what was done, in the present: "Ran" is "Running",
    /// "Closed" is "Closing". Nothing for a word that isn't one, such as a
    /// file's name.
    private static func present(_ done: String) -> String? {
        switch done {
        case "Ran": return "Running"
        case "Read": return "Reading"
        case "Wrote": return "Writing"
        case "Sent": return "Sending"
        case "Set": return "Setting"
        default: break
        }
        guard done.hasSuffix("ed"), done.first?.isUppercase == true else { return nil }
        let stem = done.dropLast(2)
        return stem.allSatisfy(\.isLetter) ? stem + "ing" : nil
    }
}

/// A resumed search is a distinct call. Its argument points back to an
/// approval, not to an earlier transcript row. Only its own record can say
/// what ran, including any substitutions the provider made for display.
struct ResumedSearch: Equatable, Sendable {
    static let fallback = "Web search"
    let terms: String?
    var title: String { terms ?? Self.fallback }

    static func matches(_ input: [String: Any]) -> Bool {
        input["resume_id"] != nil && input["query"] == nil
    }

    static func matches(_ call: AgentToolCall) -> Bool {
        call.name == "web_search" && matches(ChatToolKinds.input(for: call))
    }

    init?(call: AgentToolCall, input: [String: Any]? = nil,
          records: [String: String] = [:], starts: [String: String] = [:]) {
        guard call.name == "web_search", Self.matches(input ?? ChatToolKinds.input(for: call)) else { return nil }
        self.init(key: call.callKey, records: records, starts: starts)
    }

    init(key: String?, records: [String: String], starts: [String: String]) {
        // Choose the record before reading its fields. A final refusal with
        // no query must remove the provisional words, not bring them back.
        guard let key, !key.isEmpty, let source = records[key] ?? starts[key],
              let fields = ToolCallJSON.decode(source) as? [String: Any], let query = fields["query"] as? String else {
            terms = nil
            return
        }
        let line = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        terms = line.isEmpty ? nil : line
    }
}

extension ChatToolKinds {
    static func rowText(tool: String, input: [String: Any]) -> RowText {
        func row(_ symbol: String, _ title: String, subtitle: String = "", monospaced: Bool = false,
                 note: String = "") -> RowText {
            RowText(title: title, subtitle: subtitle, monospaced: monospaced,
                    note: note.isEmpty ? nil : .muted(note), symbol: symbol)
        }
        func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        let action = word(input, "action")
        var made: RowText
        switch tool {
        case "bash":
            let description = word(input, "description")
            made = row("terminal", description.isEmpty ? firstLine(word(input, "command")) : description,
                       monospaced: description.isEmpty)
        case "edit", "write": made = fileRow("pencil", path(input))
        case "patch", "apply_patch":
            let files = patchedFiles(input)
            if files.isEmpty {
                made = row("pencil", "Patch")
            } else if files.count == 1 {
                made = fileRow("pencil", files[0])
            } else if case let paths = files.map({ ComputerPath($0, beside: files) }), paths.contains(where: \.isWindows) {
                made = row("pencil", count(files.count, "file", "files"),
                           subtitle: ComputerPath.sharedWindowsFolder(of: paths) ?? "")
                made.cutsMiddle = true
            } else {
                var shared = fileRow("", files[0]).subtitle.components(separatedBy: "/")
                for file in files.dropFirst() {
                    shared = zip(shared, fileRow("", file).subtitle.components(separatedBy: "/"))
                        .prefix(while: { $0 == $1 }).map(\.0)
                }
                made = row("pencil", count(files.count, "file", "files"), subtitle: shared.joined(separator: "/"))
                made.cutsMiddle = true
            }
        case "read":
            made = fileRow("doc.text", path(input))
            if let start = input["startLine"] as? UInt64 {
                let end = (input["endLine"] as? UInt64).map(String.init) ?? ""
                made.note = .muted("lines \(start)–\(end)")
            }
        case "grep":
            let include = word(input, "include")
            made = row("magnifyingglass", word(input, "pattern"),
                       subtitle: include.isEmpty ? fileRow("", word(input, "path")).title : include, monospaced: true)
        case "glob": made = row("folder", word(input, "pattern"), monospaced: true)
        case "search", "aft_search":
            let query = word(input, "query")
            made = query.isEmpty ? row("magnifyingglass", word(input, "pattern"), monospaced: true)
                : row("magnifyingglass", query)
        case "outline", "aft_outline":
            made = fileRow("list.bullet.indent", (input["target"] as? [Any])?.first as? String ?? word(input, "target"))
        case "zoom", "aft_zoom": made = row("list.bullet.indent", "Read a symbol")
        case "github_code_search", "code_search":
            made = row("magnifyingglass", word(input, "query"), subtitle: word(input, "repo"), monospaced: true)
        case "web_search":
            made = row("globe", ResumedSearch.matches(input) ? ResumedSearch.fallback : word(input, "query"))
        case "sidekick":
            let title = word(input, "title")
            made = row("binoculars", title.isEmpty ? "Research" : title,
                       note: count((input["tasks"] as? [Any])?.count ?? 0, "task", "tasks"))
        case "work":
            let title: String = switch action {
            case "run": "Start a worker"
            case "settle": "Accept a worker's delivery"
            case "reject": "Reject a worker's delivery"
            case "show": "Read a worker's delivery"
            case "prompt": "Answer a worker"
            case "wait": "Wait for a worker"
            case "cancel": "Stop a worker"
            case "list": "List delegated work"
            default: "Work: \(action)"
            }
            let named = word(input, "title")
            made = row("hammer", title, subtitle: named.isEmpty ? word(input, "id") : named)
            made.doing = switch action {
            case "run": "Starting a worker"
            case "settle": "Accepting a worker's delivery"
            case "reject": "Rejecting a worker's delivery"
            case "show": "Reading a worker's delivery"
            case "prompt": "Answering a worker"
            case "wait": "Waiting for a worker"
            case "cancel": "Stopping a worker"
            case "list": "Listing delegated work"
            default: "Managing workers"
            }
        case "board":
            let changes = (input["ops"] as? [Any]).map { count($0.count, "change", "changes") } ?? ""
            made = row("rectangle.split.3x1", word(input, "verb") == "show" ? "Read the board" : "Update the board",
                       note: changes)
        case "ctx_reduce":
            let n = namedOutputCount(word(input, "drop"))
            made = row("seal", "Stamp old outputs", note: "\(n) \(n == 1 ? "output" : "outputs")")
        case "ctx_memory":
            // `accept` and `keep` answer a proposed change to one memory:
            // `accept` applies the proposed text, `keep` declines it and leaves
            // the memory as it is.
            let (title, doing): (String, String) = switch action {
            case "write": ("Save a memory", "Saving a memory")
            case "update": ("Update a memory", "Updating a memory")
            case "archive": ("Archive a memory", "Archiving a memory")
            case "merge": ("Merge memories", "Merging memories")
            case "get": ("Look up memories", "Looking up memories")
            case "accept": ("Accept a proposed memory change", "Accepting a proposed memory change")
            case "keep": ("Keep a memory unchanged", "Keeping a memory unchanged")
            default: ("Manage memories", "Managing memories")
            }
            made = row("bookmark", title, subtitle: firstLine(word(input, "content")))
            made.doing = doing
        case "ctx_search": made = row("doc.text.magnifyingglass", word(input, "query"))
        case "ctx_expand": made = row("doc.text.magnifyingglass", "Read older history")
        case "ctx_note":
            // One tool reads, writes, changes and dismisses notes.
            let (title, doing): (String, String) = switch action {
            case "read": ("Read notes", "Reading notes")
            case "update": ("Update a note", "Updating a note")
            case "dismiss": ("Dismiss notes", "Dismissing notes")
            default: ("Note", "Writing a note")
            }
            made = row("bookmark", title, subtitle: firstLine(word(input, "content")))
            made.doing = doing
        case "bash_status":
            made = row("terminal", "Check a background command", subtitle: word(input, "taskId"))
            made.doing = "Checking a background command"
        case "bash_watch":
            made = row("terminal", "Wait for a background command", subtitle: word(input, "taskId"))
            made.doing = "Waiting for a background command"
        case "bash_kill":
            made = row("terminal", "Stop a background command", subtitle: word(input, "taskId"))
            made.doing = "Stopping a background command"
        case "room":
            let title: String = switch action {
            case "post" where input["urgent"] as? Bool == true: "Room post · urgent"
            case "post": "Room post"
            case "create": "Opened a room"
            case "invite": "Invited to a room"
            case "join": "Joined a room"
            case "leave": "Left a room"
            case "adjourn": "Closed a room"
            case "mute": "Muted a room"
            case "unmute": "Unmuted a room"
            default: "Listed rooms"
            }
            made = row("bubble.left.and.bubble.right", title, subtitle: action == "create" ? word(input, "title") : "")
            if action == "post" {
                made.body = word(input, "text")
                made.doing = "Posting in a room"
            }
        case "room_wait": made = row("bubble.left.and.bubble.right", "Read a room")
        case "ask":
            let title: String = switch action {
            case "update": "Updated the ask"
            case "append": "Wrote on an ask"
            case "dismiss": "Closed the ask"
            case "list": "Listed asks"
            case "read": "Read an ask"
            default: "Asked you"
            }
            made = row("questionmark.circle", title)
        case "computer_use":
            let (symbol, title): (String, String) = switch action {
            case "read_state": ("app", "Read app")
            case "press_element", "press_point": ("cursorarrow.click", "Press")
            case "write_text", "type": ("keyboard", "Type")
            case "keys": ("keyboard", "Press keys")
            case "takeover_move": ("cursorarrow.click", "Move pointer")
            case "takeover_drag": ("cursorarrow.click", "Drag")
            case "takeover_scroll": ("cursorarrow.click", "Scroll")
            case "wait": ("timer", "Wait")
            case "list_apps": ("app", "List apps")
            case "open_app": ("app", "Open app")
            default: ("display", action.replacingOccurrences(of: "_", with: " "))
            }
            let target = word(input, "target").isEmpty ? word(input, "app") : word(input, "target")
            // An app named by its identifier shows the identifier's last word.
            let app = !target.contains(" ") && target.contains(".")
                ? String(target.split(separator: ".").last ?? "") : target
            made = row(symbol, title, subtitle: app)
        case "codemode":
            let described = word(input, "description")
            made = row("curlybraces", described.isEmpty ? "Run a program" : described)
            // Like a command, a described program says what it does itself.
            made.doing = described.isEmpty ? "Running a program" : described
        case "flow":
            let at = (input["params"] as? [String: Any])?["at"] as? String
            let about = [at ?? "", word(input, "flow_id"), word(input, "template")].first { !$0.isEmpty } ?? ""
            made = row("timer", word(input, "template") == "remind-at" ? "Set a reminder" : "Flow: \(action)",
                       subtitle: about)
            made.doing = word(input, "template") == "remind-at" ? "Setting a reminder" : "Managing flows"
        case "notify":
            made = row("bell", "Notify", subtitle: word(input, "title"))
            made.doing = "Sending a notice"
        case "knowhow":
            let query = word(input, "query")
            made = row("book", "Look up a how-to", subtitle: query.isEmpty ? word(input, "id") : query)
            made.doing = "Looking up a how-to"
        case "peer_inbox":
            made = row("bubble.left.and.bubble.right", action == "discard" ? "Discard a message" : "Read messages")
            if action == "discard" { made.doing = "Discarding a message" }
        case "peer_list":
            made = row("person.2", "List Fonsos")
            made.doing = "Listing Fonsos"
        case "athena":
            // It starts a consult and also manages the running ones.
            let (title, doing): (String, String) = switch action {
            case "list": ("List consults", "Listing consults")
            case "show": ("Read a consult", "Reading a consult")
            case "pause": ("Pause a consult", "Pausing a consult")
            case "resume": ("Resume a consult", "Resuming a consult")
            case "cancel": ("Stop a consult", "Stopping a consult")
            default: ("Ask the panel", "Asking the panel")
            }
            made = row("person.2", title, subtitle: firstLine(word(input, "prompt")))
            made.doing = doing
        default:
            // A tool with no words here: its name, and the first thing it was
            // given that is words.
            let about = input.keys.sorted().lazy.compactMap { input[$0] as? String }.first ?? ""
            made = row("wrench.adjustable", tool, subtitle: firstLine(about))
        }
        if made.title.isEmpty { made.title = tool }
        return made
    }

    static func namedOutputCount(_ list: String) -> UInt64 {
        func adding(_ a: UInt64, _ b: UInt64) -> UInt64 {
            let (total, overflow) = a.addingReportingOverflow(b)
            return overflow ? .max : total
        }
        return list.split(separator: ",").reduce(0) { total, part in
            let ends = part.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            guard ends.count == 2, let from = UInt64(ends[0].trimmingCharacters(in: .whitespacesAndNewlines)),
                  let to = UInt64(ends[1].trimmingCharacters(in: .whitespacesAndNewlines)), to >= from
            else { return adding(total, 1) }
            return adding(total, adding(to - from, 1))
        }
    }

    private static func word(_ input: [String: Any], _ field: String) -> String {
        input[field] as? String ?? ""
    }

    private static func path(_ input: [String: Any]) -> String {
        ["filePath", "path", "target"].lazy.map { word(input, $0) }.first { !$0.isEmpty } ?? ""
    }

    private static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
    }

    /// A file's row: its name, then its folder, with `symbol` before them. The
    /// home folder is written as `~`, but a Windows folder is written in full,
    /// because `~` isn't how paths are written there.
    private static func fileRow(_ symbol: String, _ path: String) -> RowText {
        let computerPath = ComputerPath(path)
        if computerPath.isWindows {
            return RowText(title: computerPath.name, subtitle: computerPath.parts.isEmpty ? "" : computerPath.folder,
                           cutsMiddle: true, symbol: symbol)
        }
        var shortened = path
        for root in ["/Users/", "/home/"] where path.hasPrefix(root) {
            let rest = path.dropFirst(root.count)
            if let slash = rest.firstIndex(of: "/") { shortened = "~" + rest[slash...] }
        }
        let slash = shortened.lastIndex(of: "/")
        let name = slash.map { shortened[shortened.index(after: $0)...] } ?? shortened[...]
        let folder = slash.map { String(shortened[..<$0]) } ?? ""
        return RowText(title: String(name), subtitle: folder, cutsMiddle: true, symbol: symbol)
    }

    private static func patchedFiles(_ input: [String: Any]) -> [String] {
        let text = ["patchText", "patch", "input"].lazy.map { word(input, $0) }.first { !$0.isEmpty } ?? ""
        var seen: Set<String> = []
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            for prefix in ["*** Update File:", "*** Add File:", "*** Delete File:"] where line.hasPrefix(prefix) {
                let path = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                if !path.isEmpty, seen.insert(path).inserted { return path }
            }
            return nil
        }
    }
}
