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

        /// The verb and the noun are the English names by which the shared library
        /// and this app know the same kind of call. What a chat shows for them
        /// is in `Counted.words`.
        let verb: String
        var noun: Noun? = nil
        var once = false
        /// The tool's own name, for a call of a tool that has no words here.
        var tool: String? = nil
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
        func counted(_ counted: Counted, _ thing: String = "") -> Tally {
            var tally = counted.tally
            if !thing.isEmpty { tally.things = [thing] }
            return tally
        }
        let verb = word(input, "action")
        switch tool {
        case "read", "outline", "aft_outline", "zoom", "aft_zoom": return counted(.readFiles, path(input))
        case "edit", "patch", "apply_patch": return counted(.editedFiles, path(input))
        case "write": return counted(.wroteFiles, path(input))
        case "bash": return counted(.ranCommands)
        case "grep", "glob", "search", "aft_search", "github_code_search", "code_search", "ctx_search":
            return counted(.searched)
        case "web_search": return counted(.searchedWeb)
        case "computer_use": return counted(.usedComputer)
        case "browser_use": return counted(.usedBrowser)
        case "board" where word(input, "verb") == "show": return counted(.readBoard)
        case "board": return counted(.updatedBoard)
        case "room" where verb == "post": return counted(.wroteToChannels, word(input, "room_id"))
        case "room": return counted(.managedRooms)
        case "room_wait": return counted(.readChannels, word(input, "room_id"))
        case "ask" where verb.isEmpty || verb == "create": return counted(.askedQuestions)
        case "ask": return counted(.updatedAsks, word(input, "id"))
        case "work" where verb == "run": return counted(.startedWorkers)
        case "work": return counted(.managedWorkers)
        case "sidekick": return counted(.askedSidekick)
        case "ctx_reduce": return counted(.stampedOutputs)
        // Only `write` saves a memory, and each action counts on its own, so
        // the one line that sums up a run of calls never says it saved what it
        // archived or left unchanged. A merge or a look-up can take several
        // memories in one call, so those aren't counted.
        case "ctx_memory" where verb == "write": return counted(.savedMemories)
        case "ctx_memory" where verb == "update": return counted(.updatedMemories)
        case "ctx_memory" where verb == "archive": return counted(.archivedMemories)
        case "ctx_memory" where verb == "accept": return counted(.acceptedMemoryChanges)
        case "ctx_memory" where verb == "keep": return counted(.keptMemories)
        case "ctx_memory" where verb == "merge": return counted(.mergedMemories)
        case "ctx_memory" where verb == "get": return counted(.lookedUpMemories)
        case "ctx_memory": return counted(.managedMemories)
        case "bash_watch", "bash_status": return counted(.waitedOnCommands, word(input, "taskId"))
        case "bash_kill": return counted(.stoppedCommands, word(input, "taskId"))
        case "codemode": return counted(.ranPrograms)
        case "flow": return counted(.setTimers)
        case "notify": return counted(.sentNotices)
        default: return Tally(verb: "Called \(tool)", tool: tool)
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

    /// What a call does while it runs, as the line under a working chat says it.
    static func doing(tool: String, input: [String: Any]) -> String {
        let action = word(input, "action")
        var title: String { rowText(tool: tool, input: input).title }
        func searching() -> String { String(localized: .ChatLevels.doingSearch(what: title)) }
        let words: LocalizedStringResource
        switch tool {
        // A command, or a program that describes itself, says what it does.
        case "bash": return title
        case "codemode":
            let described = word(input, "description")
            guard described.isEmpty else { return described }
            words = .ChatLevels.doingRunProgram
        case "read", "outline", "aft_outline": words = .ChatLevels.doingRead(file: title)
        case "zoom", "aft_zoom": words = .ChatLevels.doingReadSymbol
        case "edit": words = .ChatLevels.doingEdit(file: title)
        case "patch", "apply_patch":
            let files = patchedFiles(input)
            words = switch files.count {
            case 0: .ChatLevels.doingEditPatch
            case 1: .ChatLevels.doingEdit(file: title)
            default: .ChatLevels.doingEditFiles(count: files.count)
            }
        case "write": words = .ChatLevels.doingWrite(file: title)
        case "grep", "glob", "search", "aft_search", "github_code_search", "code_search", "ctx_search": return searching()
        case "web_search": words = .ChatLevels.doingSearchWeb
        case "computer_use":
            words = action == "read_state" ? .ChatLevels.doingReadApp : .ChatLevels.doingUseComputer
        case "browser_use": words = .ChatLevels.doingUseBrowser
        case "sidekick": words = .ChatLevels.doingAskSidekick
        case "work":
            words = switch action {
            case "run": .ChatLevels.doingWorkRun
            case "settle": .ChatLevels.doingWorkAccept
            case "reject": .ChatLevels.doingWorkReject
            case "show": .ChatLevels.doingWorkRead
            case "prompt": .ChatLevels.doingWorkAnswer
            case "wait": .ChatLevels.doingWorkWait
            case "cancel": .ChatLevels.doingWorkStop
            case "list": .ChatLevels.doingWorkList
            default: .ChatLevels.doingWorkManage
            }
        case "board":
            words = word(input, "verb") == "show" ? .ChatLevels.doingReadBoard : .ChatLevels.doingUpdateBoard
        case "ctx_reduce": words = .ChatLevels.doingStampOutputs
        case "ctx_memory":
            words = switch action {
            case "write": .ChatLevels.doingMemorySave
            case "update": .ChatLevels.doingMemoryUpdate
            case "archive": .ChatLevels.doingMemoryArchive
            case "merge": .ChatLevels.doingMemoryMerge
            case "get": .ChatLevels.doingMemoryLookUp
            case "accept": .ChatLevels.doingMemoryAccept
            case "keep": .ChatLevels.doingMemoryKeep
            default: .ChatLevels.doingMemoryManage
            }
        case "ctx_expand": words = .ChatLevels.doingReadHistory
        case "ctx_note":
            words = switch action {
            case "read": .ChatLevels.doingNotesRead
            case "update": .ChatLevels.doingNoteUpdate
            case "dismiss": .ChatLevels.doingNotesDismiss
            default: .ChatLevels.doingNoteWrite
            }
        case "bash_status": words = .ChatLevels.doingCommandCheck
        case "bash_watch": words = .ChatLevels.doingCommandWait
        case "bash_kill": words = .ChatLevels.doingCommandStop
        case "room":
            words = switch action {
            case "post": .ChatLevels.doingRoomPost
            case "create": .ChatLevels.doingRoomOpen
            case "invite": .ChatLevels.doingRoomInvite
            case "join": .ChatLevels.doingRoomJoin
            case "leave": .ChatLevels.doingRoomsManage
            case "adjourn": .ChatLevels.doingRoomClose
            case "mute": .ChatLevels.doingRoomMute
            case "unmute": .ChatLevels.doingRoomUnmute
            default: .ChatLevels.doingRoomsList
            }
        case "room_wait": words = .ChatLevels.doingRoomRead
        case "ask":
            words = switch action {
            case "update": .ChatLevels.doingAskUpdate
            case "append": .ChatLevels.doingAskWrite
            case "dismiss": .ChatLevels.doingAskClose
            case "list": .ChatLevels.doingAsksList
            case "read": .ChatLevels.doingAskRead
            default: .ChatLevels.doingAskYou
            }
        case "flow":
            words = word(input, "template") == "remind-at" ? .ChatLevels.doingSetReminder : .ChatLevels.doingFlowsManage
        case "notify": words = .ChatLevels.doingSendNotice
        case "knowhow": words = .ChatLevels.doingLookUpHowTo
        case "peer_inbox":
            words = action == "discard" ? .ChatLevels.doingMessageDiscard : .ChatLevels.doingMessagesRead
        case "peer_list": words = .ChatLevels.doingListFonsos
        case "athena":
            words = switch action {
            case "list": .ChatLevels.doingConsultsList
            case "show": .ChatLevels.doingConsultRead
            case "pause": .ChatLevels.doingConsultPause
            case "resume": .ChatLevels.doingConsultResume
            case "cancel": .ChatLevels.doingConsultStop
            default: .ChatLevels.doingAskPanel
            }
        default: words = .ChatLevels.doingCall(tool: tool)
        }
        return String(localized: words)
    }
}

/// A resumed search is a distinct call. Its argument points back to an
/// approval, not to an earlier transcript row. Only its own record can say
/// what ran, including any substitutions the provider made for display.
struct ResumedSearch: Equatable, Sendable {
    static let fallback = String(localized: .ChatLevels.toolWebSearch)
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
        func named(files count: Int) -> String { String(localized: .ChatLevels.toolFiles(count: count)) }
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
                made = row("pencil", String(localized: .ChatLevels.toolPatch))
            } else if files.count == 1 {
                made = fileRow("pencil", files[0])
            } else if case let paths = files.map({ ComputerPath($0, beside: files) }), paths.contains(where: \.isWindows) {
                made = row("pencil", named(files: files.count),
                           subtitle: ComputerPath.sharedWindowsFolder(of: paths) ?? "")
                made.cutsMiddle = true
            } else {
                var shared = fileRow("", files[0]).subtitle.components(separatedBy: "/")
                for file in files.dropFirst() {
                    shared = zip(shared, fileRow("", file).subtitle.components(separatedBy: "/"))
                        .prefix(while: { $0 == $1 }).map(\.0)
                }
                made = row("pencil", named(files: files.count), subtitle: shared.joined(separator: "/"))
                made.cutsMiddle = true
            }
        case "read":
            made = fileRow("doc.text", path(input))
            if let start = input["startLine"] as? UInt64 {
                made.note = .muted((input["endLine"] as? UInt64).map {
                    String(localized: .ChatLevels.toolLines(first: String(start), last: String($0)))
                } ?? String(localized: .ChatLevels.toolLinesFrom(first: String(start))))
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
        case "zoom", "aft_zoom": made = row("list.bullet.indent", String(localized: .ChatLevels.toolReadSymbol))
        case "github_code_search", "code_search":
            made = row("magnifyingglass", word(input, "query"), subtitle: word(input, "repo"), monospaced: true)
        case "web_search":
            made = row("globe", ResumedSearch.matches(input) ? ResumedSearch.fallback : word(input, "query"))
        case "sidekick":
            let title = word(input, "title")
            made = row("binoculars", title.isEmpty ? String(localized: .ChatLevels.toolResearch) : title,
                       note: String(localized: .ChatLevels.toolTasks(count: (input["tasks"] as? [Any])?.count ?? 0)))
        case "work":
            let title: LocalizedStringResource = switch action {
            case "run": .ChatLevels.toolWorkRun
            case "settle": .ChatLevels.toolWorkAccept
            case "reject": .ChatLevels.toolWorkReject
            case "show": .ChatLevels.toolWorkRead
            case "prompt": .ChatLevels.toolWorkAnswer
            case "wait": .ChatLevels.toolWorkWait
            case "cancel": .ChatLevels.toolWorkStop
            case "list": .ChatLevels.toolWorkList
            default: .ChatLevels.toolWorkOther(action: action)
            }
            let named = word(input, "title")
            made = row("hammer", String(localized: title), subtitle: named.isEmpty ? word(input, "id") : named)
        case "board":
            let changes = (input["ops"] as? [Any]).map { String(localized: .ChatLevels.toolChanges(count: $0.count)) } ?? ""
            made = row("rectangle.split.3x1", word(input, "verb") == "show"
                       ? String(localized: .ChatLevels.toolReadBoard) : String(localized: .ChatLevels.toolUpdateBoard),
                       note: changes)
        case "ctx_reduce":
            let n = namedOutputCount(word(input, "drop"))
            made = row("seal", String(localized: .ChatLevels.toolStampOutputs),
                       note: String(localized: .ChatLevels.toolOutputs(number: String(n), count: Int(clamping: n))))
        case "ctx_memory":
            // `accept` and `keep` answer a proposed change to one memory:
            // `accept` applies the proposed text, `keep` declines it and leaves
            // the memory as it is.
            let title: LocalizedStringResource = switch action {
            case "write": .ChatLevels.toolMemorySave
            case "update": .ChatLevels.toolMemoryUpdate
            case "archive": .ChatLevels.toolMemoryArchive
            case "merge": .ChatLevels.toolMemoryMerge
            case "get": .ChatLevels.toolMemoryLookUp
            case "accept": .ChatLevels.toolMemoryAccept
            case "keep": .ChatLevels.toolMemoryKeep
            default: .ChatLevels.toolMemoryManage
            }
            made = row("bookmark", String(localized: title), subtitle: firstLine(word(input, "content")))
        case "ctx_search": made = row("doc.text.magnifyingglass", word(input, "query"))
        case "ctx_expand": made = row("doc.text.magnifyingglass", String(localized: .ChatLevels.toolReadHistory))
        case "ctx_note":
            // One tool reads, writes, changes and dismisses notes.
            let title: LocalizedStringResource = switch action {
            case "read": .ChatLevels.toolNotesRead
            case "update": .ChatLevels.toolNoteUpdate
            case "dismiss": .ChatLevels.toolNotesDismiss
            default: .ChatLevels.toolNote
            }
            made = row("bookmark", String(localized: title), subtitle: firstLine(word(input, "content")))
        case "bash_status":
            made = row("terminal", String(localized: .ChatLevels.toolCommandCheck), subtitle: word(input, "taskId"))
        case "bash_watch":
            made = row("terminal", String(localized: .ChatLevels.toolCommandWait), subtitle: word(input, "taskId"))
        case "bash_kill":
            made = row("terminal", String(localized: .ChatLevels.toolCommandStop), subtitle: word(input, "taskId"))
        case "room":
            let title: LocalizedStringResource = switch action {
            case "post" where input["urgent"] as? Bool == true: .ChatLevels.toolRoomPostUrgent
            case "post": .ChatLevels.toolRoomPost
            case "create": .ChatLevels.toolRoomOpened
            case "invite": .ChatLevels.toolRoomInvited
            case "join": .ChatLevels.toolRoomJoined
            case "leave": .ChatLevels.toolRoomLeft
            case "adjourn": .ChatLevels.toolRoomClosed
            case "mute": .ChatLevels.toolRoomMuted
            case "unmute": .ChatLevels.toolRoomUnmuted
            default: .ChatLevels.toolRoomsListed
            }
            made = row("bubble.left.and.bubble.right", String(localized: title), subtitle: action == "create" ? word(input, "title") : "")
            if action == "post" { made.body = word(input, "text") }
        case "room_wait": made = row("bubble.left.and.bubble.right", String(localized: .ChatLevels.toolRoomRead))
        case "ask":
            let title: LocalizedStringResource = switch action {
            case "update": .ChatLevels.toolAskUpdated
            case "append": .ChatLevels.toolAskWrote
            case "dismiss": .ChatLevels.toolAskClosed
            case "list": .ChatLevels.toolAsksListed
            case "read": .ChatLevels.toolAskRead
            default: .ChatLevels.toolAskedYou
            }
            made = row("questionmark.circle", String(localized: title))
        case "computer_use":
            let (symbol, title): (String, String) = switch action {
            case "read_state": ("app", String(localized: .ChatLevels.toolAppRead))
            case "press_element", "press_point": ("cursorarrow.click", String(localized: .ChatLevels.toolAppPress))
            case "write_text", "type": ("keyboard", String(localized: .ChatLevels.toolAppType))
            case "keys": ("keyboard", String(localized: .ChatLevels.toolAppKeys))
            case "takeover_move": ("cursorarrow.click", String(localized: .ChatLevels.toolAppPointer))
            case "takeover_drag": ("cursorarrow.click", String(localized: .ChatLevels.toolAppDrag))
            case "takeover_scroll": ("cursorarrow.click", String(localized: .ChatLevels.toolAppScroll))
            case "wait": ("timer", String(localized: .ChatLevels.toolAppWait))
            case "list_apps": ("app", String(localized: .ChatLevels.toolAppsList))
            case "open_app": ("app", String(localized: .ChatLevels.toolAppOpen))
            default: ("display", action.replacingOccurrences(of: "_", with: " "))
            }
            let target = word(input, "target").isEmpty ? word(input, "app") : word(input, "target")
            // An app named by its identifier shows the identifier's last word.
            let app = !target.contains(" ") && target.contains(".")
                ? String(target.split(separator: ".").last ?? "") : target
            made = row(symbol, title, subtitle: app)
        case "codemode":
            let described = word(input, "description")
            made = row("curlybraces", described.isEmpty ? String(localized: .ChatLevels.toolRunProgram) : described)
        case "flow":
            let at = (input["params"] as? [String: Any])?["at"] as? String
            let about = [at ?? "", word(input, "flow_id"), word(input, "template")].first { !$0.isEmpty } ?? ""
            made = row("timer", word(input, "template") == "remind-at"
                       ? String(localized: .ChatLevels.toolSetReminder) : String(localized: .ChatLevels.toolFlow(action: action)),
                       subtitle: about)
        case "notify":
            made = row("bell", String(localized: .ChatLevels.toolNotify), subtitle: word(input, "title"))
        case "knowhow":
            let query = word(input, "query")
            made = row("book", String(localized: .ChatLevels.toolLookUpHowTo), subtitle: query.isEmpty ? word(input, "id") : query)
        case "peer_inbox":
            made = row("bubble.left.and.bubble.right", action == "discard"
                       ? String(localized: .ChatLevels.toolMessageDiscard) : String(localized: .ChatLevels.toolMessagesRead))
        case "peer_list":
            made = row("person.2", String(localized: .ChatLevels.toolListFonsos))
        case "athena":
            // It starts a consult and also manages the running ones.
            let title: LocalizedStringResource = switch action {
            case "list": .ChatLevels.toolConsultsList
            case "show": .ChatLevels.toolConsultRead
            case "pause": .ChatLevels.toolConsultPause
            case "resume": .ChatLevels.toolConsultResume
            case "cancel": .ChatLevels.toolConsultStop
            default: .ChatLevels.toolAskPanel
            }
            made = row("person.2", String(localized: title), subtitle: firstLine(word(input, "prompt")))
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
