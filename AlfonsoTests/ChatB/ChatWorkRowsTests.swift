import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Work and Everything draw a block of calls as the desktop does: one box,
/// one line per call with how it ended at its end, and what came with a
/// result under its call (`src/chat/draw.rs`, `block` and `call_row`).
@MainActor
struct ChatWorkRowsTests {
    private typealias Sample = ChatListSample

    private func lines(_ entries: [Sample], level: String) async throws -> [ChatFoldLine] {
        let values = try ChatFoldFixtures.values(level, in: ChatFoldFixtures.table())
        return await Sample.drawing(entries, values: values).rows.compactMap { entry in
            if case .fold(let line) = entry, line.style != .now, line.style != .stretch { line } else { nil }
        }
    }

    @Test(arguments: ["work", "everything"])
    func aBlockOfCallsStandsInOneBox(level: String) async throws {
        let drawn = try await lines([.call("read", message: 1, part: 0, input: ["path": "/w/app/a.swift"]),
                                     .call("bash", message: 1, part: 1, input: ["command": "ls"])], level: level)
        #expect(drawn.map(\.style) == [.boxTop, .call, .call, .boxEnd])
        #expect(drawn.filter { $0.style == .call }.allSatisfy { $0.boxed })
        #expect(!drawn[0].boxed && !drawn[3].boxed)
    }

    /// What came with a result and has a record of its own is an arrival:
    /// it closes the box, and the calls after it open another.
    @Test func aRecordedArrivalClosesTheBoxAndTheNextCallsOpenAnother() async throws {
        let folder = TestFolders.fixtures
        let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(
            "phone-reader-wake-notice-record-v2/04-notices-riding.json"))) as? [String: Any])
        let calls = try #require((raw["result"] as? [String: Any])?["calls"] as? [String: [[String: Any]]])
        let recorded = try #require(calls["ck_one"])
        try #require(recorded.allSatisfy { $0["noticeRecord"] != nil })
        let drawn = try await lines([.call("bash_watch", message: 1, part: 0)]
            + recorded.enumerated().map { .rode($1, message: 1, part: 0, number: $0) }
            + [.call("read", message: 1, part: 1, input: ["path": "/w/b.swift"])], level: "work")
        // Kept short (Work), a box of one arrival has no line over it.
        let arrivals = (recorded.count > 1 ? [ChatFoldLine.Style.caption] : [])
            + Array(repeating: ChatFoldLine.Style.arrival, count: recorded.count)
        #expect(drawn.map(\.style) == [.boxTop, .call, .boxEnd] + [.boxTop] + arrivals + [.boxEnd] + [.boxTop, .call, .boxEnd])
        #expect(Set(drawn.filter { $0.style == .boxTop }.map(\.id)).count == 3)
        #expect(drawn.filter { $0.style == .arrival }.allSatisfy { $0.arrival != nil && $0.short })
    }

    /// A module's own line that came with a result and asks nothing: kept
    /// short, a sign on its call's row; otherwise one quiet line under the
    /// call. The reminder marks it reached the Alfonso in are never shown.
    @Test func aPlainNoticeIsASignWhenShortAndAQuietLineOtherwise() async throws {
        let entries: [Sample] = [
            .call("read", message: 1, input: ["path": "/w/a.swift"]),
            .rode(["sender": "magic-context", "deliveredAs": "tool_result",
                   "text": "<system-reminder>\nContext is at 41%.\nRead on.\n</system-reminder>"], message: 1),
        ]
        let sender = ModuleNames.name(for: "magic-context")
        let work = try await lines(entries, level: "work")
        let signed = try #require(work.first { $0.style == .call })
        #expect(signed.rides == ["\(sender): Context is at 41%."])
        #expect(!work.contains { $0.style == .ride || $0.style == .arrival })
        let everything = try await lines(entries, level: "everything")
        #expect(everything.map(\.style) == [.boxTop, .call, .ride, .boxEnd])
        let ride = everything[2]
        #expect(ride.title == sender)
        #expect(ride.details == ["Context is at 41%."])
        #expect(ride.whole == "Context is at 41%.\nRead on.")
        #expect(ride.boxed)
        #expect(everything[1].rides.isEmpty)
    }

    @Test func aCallEndsWithWhatTheDesktopSaysOfIt() async throws {
        let drawn = try await lines([
            .call("bash", message: 1, part: 0, input: ["command": "make"], state: "failed", ["isError": true]),
            .call("bash", message: 1, part: 1, input: ["command": "watch"], state: "unanswered", ["unanswered": "not_executed"]),
            .call("read", message: 1, part: 2, input: ["path": "/w/a.swift", "startLine": 3, "endLine": 9]),
        ], level: "everything").filter { $0.style == .call }
        try #require(drawn.count == 3)
        #expect(drawn[0].trailing == .note("Failed", failed: true) && drawn[0].failed)
        #expect(drawn[1].trailing == .note("Not executed", failed: false) && !drawn[1].failed)
        #expect(drawn[2].trailing == .note("lines 3\u{2013}9", failed: false))
        #expect(drawn[2].subtitle == "/w" && drawn[2].cutsMiddle)
    }

    /// A call that still runs has a spinner, and loses it in the same row when
    /// it is done.
    @Test func aCallHasASpinnerWhileItRuns() async throws {
        func line(_ state: String?) async throws -> ChatFoldLine {
            let entries: [Sample] = [.call("bash", message: 1, input: ["command": "sleep 9"], state: state),
                .chat(isWorking: true)]
            return try #require(await lines(entries, level: "everything").first { $0.style == .call })
        }
        let running = try await line("running"), done = try await line(nil)
        #expect(running.trailing == .running && !running.failed)
        #expect(done.trailing == nil && done.id == running.id)
    }

    /// A command's exit code says nothing of failing: grep exits 1 when it
    /// finds nothing. Only the call's own error state marks it failed.
    @Test func anExitCodeAloneDoesNotMarkACallFailed() async throws {
        let drawn = try await lines([.call("bash", message: 1, input: ["command": "grep -r nothing ."],
                                           ["completion": ["exitCode": 1, "durationMs": 40]])], level: "everything")
        let line = try #require(drawn.first { $0.style == .call })
        #expect(!line.failed && line.trailing == nil)
        #expect(line.facts?.duration == "40 ms")
    }

    @Test func rowsSayWhatTheDesktopsTableSays() {
        func row(_ tool: String, _ json: String) -> ChatToolKinds.RowText {
            ChatToolKinds.rowText(tool: tool, input: ChatToolKinds.input(for: ChatFoldFixtures.source(tool, json)))
        }
        let worker = row("work", #"{"action": "run", "title": "Fix the tests"}"#)
        #expect(worker.title == "Start a worker" && worker.subtitle == "Fix the tests" && worker.symbol == "hammer")
        let post = row("room", #"{"action": "post", "text": "Done.\nShip it?", "urgent": true}"#)
        #expect(post.title == "Room post \u{b7} urgent" && post.body == "Done.\nShip it?")
        #expect(row("ask", #"{"question": "Ship?"}"#).title == "Asked you")
        let app = row("computer_use", #"{"action": "read_state", "target": "com.apple.Safari"}"#)
        #expect(app.title == "Read app" && app.subtitle == "Safari")
        let grep = row("grep", #"{"pattern": "TODO", "path": "/w/app/src/main.swift"}"#)
        #expect(grep.title == "TODO" && grep.monospaced && grep.subtitle == "main.swift")
        #expect(row("sidekick", #"{"tasks": [{}, {}]}"#).note == .muted("2 tasks"))
        #expect(row("board", #"{"verb": "update", "ops": [{}, {}]}"#).note == .muted("2 changes"))
        #expect(row("board", #"{"verb": "show"}"#).note == nil)
        #expect(row("flow", #"{"action": "install", "template": "remind-at", "params": {"at": "14:00"}}"#).title == "Set a reminder")
        // Answers to a proposed memory change, with the arguments Magic
        // Context records for them (`keeper-accept.json` and `keeper-keep.json`
        // in its `mc-user-commands-samples-v10` set).
        #expect(row("ctx_memory", #"{"action": "accept", "category": "", "content": "", "ids": [1, 1]}"#).title
            == "Accept a proposed memory change")
        #expect(row("ctx_memory", #"{"action": "keep", "category": "", "content": "", "ids": [1, 1]}"#).title
            == "Keep a memory unchanged")
        #expect(row("ctx_memory", #"{"action": "write", "content": "Use 17 pt."}"#).title == "Save a memory")
        #expect(row("ctx_memory", #"{"action": "forget"}"#).title == "Manage memories")
        #expect(row("ctx_note", #"{"action": "read"}"#).title == "Read notes" && row("ctx_note", "{}").title == "Note")
        #expect(row("athena", #"{"action": "show"}"#).title == "Read a consult" && row("athena", "{}").title == "Ask the panel")
        #expect(row("peer_inbox", #"{"action": "discard"}"#).title == "Discard a message")
    }

    /// A row titled with what was done reads in the present by itself, never
    /// \"Asking Asked you\"; a sentence title says its own doing words, never
    /// \"Starting Start a worker\".
    @Test func aTitleThatSaysWhatWasDoneReadsInThePresent() {
        for (tool, json, doing) in [("ask", "{}", "Asking you"), ("room_wait", "{}", "Reading a room"),
                                    ("aft_zoom", "{}", "Reading a symbol"), ("ctx_expand", "{}", "Reading older history"),
                                    ("work", #"{"action": "run"}"#, "Starting a worker"),
                                    ("bash_status", #"{"taskId": "b1"}"#, "Checking a background command"),
                                    ("room", #"{"action": "post", "text": "Hi"}"#, "Posting in a room"),
                                    ("read", #"{"path": "/w/a.swift"}"#, "Reading a.swift"),
                                    ("ctx_memory", #"{"action": "accept"}"#, "Accepting a proposed memory change"),
                                    ("ctx_memory", #"{"action": "keep"}"#, "Keeping a memory unchanged"),
                                    ("ctx_note", #"{"action": "dismiss"}"#, "Dismissing notes"),
                                    ("athena", #"{"action": "cancel"}"#, "Stopping a consult")] {
            let input = ChatToolKinds.input(for: ChatFoldFixtures.source(tool, json))
            #expect(ChatToolKinds.doing(tool: tool, input: input) == doing)
        }
    }

    @Test func everyRowSymbolIsOneThisSystemHas() {
        let calls: [(String, String)] = [
            ("bash", "{}"), ("edit", "{}"), ("patch", "{}"), ("read", "{}"), ("grep", "{}"), ("glob", "{}"),
            ("aft_search", "{}"), ("aft_outline", "{}"), ("aft_zoom", "{}"), ("code_search", "{}"), ("web_search", "{}"),
            ("sidekick", "{}"), ("work", "{}"), ("board", "{}"), ("ctx_reduce", "{}"), ("ctx_memory", "{}"),
            ("ctx_search", "{}"), ("ctx_expand", "{}"), ("ctx_note", "{}"), ("bash_status", "{}"), ("room", "{}"),
            ("room_wait", "{}"), ("ask", "{}"), ("codemode", "{}"), ("flow", "{}"), ("notify", "{}"), ("knowhow", "{}"),
            ("peer_inbox", "{}"), ("peer_list", "{}"), ("athena", "{}"), ("a_new_tool", "{}"),
        ] + ["read_state", "press_point", "type", "keys", "takeover_drag", "wait", "list_apps", "zoom"].map {
            ("computer_use", #"{"action": "\#($0)"}"#)
        }
        for (tool, json) in calls {
            let row = ChatToolKinds.rowText(tool: tool, input: ChatToolKinds.input(for: ChatFoldFixtures.source(tool, json)))
            #expect(UIImage(systemName: row.symbol) != nil, "\(tool) shows \(row.symbol)")
        }
        #expect(UIImage(systemName: "brain") != nil && UIImage(systemName: "info.circle") != nil)
    }

    private func arrived(_ kind: String, _ refs: [String: Any], _ excerpt: String) throws -> ChatArrival {
        let data = try JSONSerialization.data(withJSONObject: [
            "kind": kind, "refs": refs, "at": 1000, "excerpt": excerpt,
        ] as [String: Any])
        let item = try JSONDecoder().decode(SessionWakeRecord.Item.self, from: data)
        return try #require(ChatArrival.arrived(item, id: "notice", addressee: "Head"))
    }

    /// The excerpt of new mail goes on with a line for the Fonso.
    @Test func newMailSaysHowManyCameAndToWhichAddress() throws {
        func row(_ count: Any, _ address: Any) throws -> ChatArrival {
            try arrived("notice", ["family": "mail_notice", "title": "New mail", "about": ["kind": "mail", "count": count, "address": address,
                                                                                          "reference": "ref-1"]], "3 new mails to a@b.example. List them with await tools")
        }
        #expect(try row(1, "billing@example.com").text == "1 new mail to \u{2066}billing@example.com\u{2069}")
        #expect(try row(3, "billing@example.com").text == "3 new mails to \u{2066}billing@example.com\u{2069}")
        for (count, address) in [(0, "a@b.example"), (10_000, "a@b.example"), ("2", "a@b.example"), (1, ""), (1, "a b"), (1, "a\u{202e}b"),
                                 (1, String(repeating: "a", count: 101))] as [(Any, String)] {
            let row = try row(count, address)
            #expect(row.text == "New mail" && row.from == .mark(.mail) && row.subject == nil && row.opens == nil, "\(count) \(address)")
        }
    }

    @Test(arguments: [true, false])
    func aSavedRoomSubjectSurvivesFreshRoomNames(short: Bool) throws {
        let row = try arrived("room_post", ["room": "rm_1", "first_seq": 8, "last_seq": 8,
                                            "subject": "Release planning"], "MIA: Ready.")
        let entries = ChatFoldApplier.arrivalBox([row], id: "wake", short: short, caption: nil)
        let entry = try #require(entries.first { $0.wakeRoomIDs == ["rm_1"] })
        #expect(entry.missingWakeRoomIDs.isEmpty)
        let named = entry.withWakeRoomTitles(["rm_1": "Renamed today"])
        guard case let .fold(line) = named else { Issue.record("Missing arrival"); return }
        #expect(line.arrival?.subject == "Release planning")
        #expect(line.arrival?.opens == .room(.init(roomID: "rm_1", postSeq: 8)))
        let view = ChatArrivalLineView(line) {}
        #expect(view.accessibilityLabel?.contains("Release planning") == true)
        #expect(view.accessibilityLabel?.contains("Renamed today") == false)
    }

    @Test func bothDirectionsKeepAnArrowBeforeAColonInTheMessageBody() async throws {
        for text in [#"ABC → DEF {"state":"ready"}"#, "ABC → DEF: ABC → DEF: Ready.", "A → B: **literal**"] {
            let body = "  \(text)\n\nNext. "
            let incoming = try arrived("peer_message", [:], body)
            #expect(incoming.text == text + " Next.")
            let rows = try await lines([.call("peer_send", message: 1,
                input: ["agent": "OTHER", "message": body])], level: "everything")
            let outgoing = try #require(rows.compactMap(\.arrival).first)
            #expect(outgoing.text == text + " Next.")
            #expect(outgoing.to?.name == "OTHER")
        }
    }

    @Test func frozenSubjectsGiveContextButNeverChangeDestinationsOrDiscardDifferentText() throws {
        let question = try arrived("worker_question", ["ask": "ask_item", "subject": "Ship the changes"], "Proceed?")
        #expect(question.title == "Ship the changes")
        #expect(question.opens == .ask("ask_item"))
        let work = try arrived("work_result", ["item":"wi_example", "subject":"Actual title"], "Other words — done")
        #expect(work.title == "Actual title" && work.text == "Other words — done")
        #expect(work.opens == .workItem("wi_example"))
        let answer = try arrived("sidekick_answer", ["subject":"Review layouts"], "Passed")
        #expect(answer.title == "Review layouts" && answer.text == "Passed")
        let digest = try arrived("notice", ["family":"flow_digest", "subject":"weekly"], "weekly v1: All good")
        #expect(digest.subject == "weekly" && digest.text == "All good")
        let named = try arrived("notice", ["family":"flow_digest", "subject":"Board reminders"], "2 board items are past their ETA: v2 build")
        #expect(named.subject == "Board reminders" && named.text == "2 board items are past their ETA: v2 build")
        let update = try arrived("notice", ["subject":"wi_not_a_target", "title":"Notice"], "Ready")
        #expect(update.subject == "wi_not_a_target" && update.opens == nil)
        let blank = try arrived("notice", ["subject":" \n ", "title":"Worker notice"], "Done")
        #expect(blank.subject == "Worker notice")
        // The mark says "Notice" already, so the head doesn't say it twice.
        let unnamed = try arrived("notice", ["subject":"Notice"], "The person moved you to another harness.")
        #expect(unnamed.subject == nil && unnamed.from.name == "Notice")
        let old = try arrived("work_result", ["item":"wi_example"], "Prior title — finished")
        #expect(old.subject == "Prior title" && old.text == "Finished")
    }

    @Test func aNoticeFromABackgroundCommandSaysWhatHappenedToIt() {
        let ended = ChatRowWords.ride("<system-reminder>\n[BACKGROUND BASH COMPLETED]\n- task bash-1a2b (exit 0)\n    cargo test\n</system-reminder>")
        #expect(ended.line == "A background command ended (exit 0)")
        let plain = ChatRowWords.ride("  <system-reminder>Tag 12 holds the plan.</system-reminder> ")
        #expect(plain.line == "Tag 12 holds the plan." && plain.whole == "Tag 12 holds the plan.")
    }

    /// An Alfonso's own message names its recipient by the desktop's rule,
    /// never a made-up name: the name written, the name for the id written,
    /// the sender of the message it answers, the name its words open with,
    /// another session, or no one known.
    @Test func aSentMessageNamesItsRecipientAsTheDesktopDoes() throws {
        let item = try JSONDecoder().decode(SessionWakeRecord.Item.self, from: Data(#"""
            {"kind": "peer_message", "refs": {"id": "pm_1"}, "from": {"agent_id": "ag_ale", "display_name": "ALE"},
             "to": {"agent_id": "ag_me"}, "at": 1764000000000, "excerpt": "Can you check?"}
            """#.utf8))
        let wake = AgentTranscriptMessage(ordinal: 1, role: "user", messageID: "w1",
            notice: .init(sender: "prefrontal", deliveredAs: "idle_start"),
            wakeResolution: .init(record: .init(items: [item], omittedItems: 0)), text: "", blockSummaries: [])
        var input = ChatFoldApplier.Inputs(arrivals: [wake])
        input.agentNames = ["ag_mossy": "MOSSY"]
        func to(_ args: [String: Any]) -> String {
            guard case .alfonso(let name, _) = ChatFoldApplier.recipient(of: args, input: input) else { return "" }
            return name
        }
        #expect(to(["agent": "BIRCH", "agent_id": "ag_mossy", "message": "hi"]) == "BIRCH")
        #expect(to(["agent_id": "ag_mossy", "message": "hi"]) == "MOSSY")
        #expect(to(["agent_id": "ag_new", "message": "hi"]) == "ag_new")
        #expect(to(["reply_to_pmid": "pm_1", "message": "Done."]) == "ALE")
        #expect(to(["reply_to_pmid": "pm_gone", "message": "CORAL \u{2192} @SUKI-2: thanks"]) == "SUKI-2")
        #expect(to(["external": ["session_id": "s"], "message": "hi"]) == "Another chat")
        #expect(to(["reply_to_pmid": "pm_gone", "message": "thanks"]) == "Unknown")
    }

    /// Magic Context's word on a call or a piece of thinking marks its row:
    /// the seal on a result to be dropped, stripes and "dropped" on one
    /// already dropped, with what a dropped piece of thinking took. The
    /// rows keep the heights they promised before the word came.
    @Test func magicContextsMarksDrawWithoutMovingRows() throws {
        let store = ToolContextDetailsStore()
        let reply = try JSONDecoder().decode(ToolContextStatesReply.self, from: Data(#"""
            {"state": "ready", "version": "v1", "messages": [{"message_id": "m1", "items": [
              {"kind": "tool", "part_ref": {"part_key": "read"}, "state": "live", "tokens": 340, "source": "runner"},
              {"kind": "tool", "part_ref": {"part_key": "stamped"}, "state": "stamped", "tokens": 1200, "source": "runner"},
              {"kind": "tool", "part_ref": {"part_key": "dropped"}, "state": "dropped", "tokens": 0, "source": "runner"},
              {"kind": "reasoning", "part_ref": {"part_key": "thought"}, "state": "dropped", "tokens": 0, "source": "runner"}],
              "dropped_parts": [{"part_ref": {"part_key": "thought"}, "size": {"tokens": 462, "bytes": 1900}}]}]}
            """#.utf8))
        store.apply(reply, requested: ["m1"])
        let facts = ChatFoldLine.Facts(messageID: "m1", showsTime: true, duration: "1.2 s", showsTokens: true, showsSeal: true)
        func call(_ key: String, _ title: String) -> ChatFoldLine {
            var source = ChatFoldFixtures.source("read")
            source.partKey = key
            var line = ChatFoldLine(id: key, style: .call, title: title, symbol: "doc.text", call: source, facts: facts)
            line.boxed = true
            return line
        }
        var thought = ChatFoldApplier.reasoningLine(id: "thought", text: "Checking which rows the box holds.", short: true,
                                                    whole: false)
        thought.partKey = "thought"
        thought.facts = facts
        thought.boxed = true
        let width: CGFloat = 370
        // On request, the rows in their box, for a person to look at.
        let picture = UIView(frame: CGRect(x: 0, y: 0, width: width + 32, height: 0))
        picture.backgroundColor = PaperPalette.paper
        let box = WorkBoxShape()
        picture.addSubview(box)
        var y = TranscriptWorkBoxView.cap + 16
        for line in [call("read", "layout.rs"), call("stamped", "tokens.swift"), call("dropped", "old.log")] {
            let view = ChatCallLineView(line, toolDetails: store) {}
            let height = ChatCallLineView.height(for: line, width: width, size: view.traitCollection.preferredContentSizeCategory)
            view.frame = CGRect(x: 16, y: y, width: width, height: height)
            picture.addSubview(view)
            y += height
            view.layoutIfNeeded()
            let shown = view.subviews.filter { !$0.isHidden }
            let seal = shown.contains { ($0 as? UIImageView)?.image === ChatWorkMarks.seal }
            let striped = shown.contains { $0.backgroundColor === ChatWorkMarks.stripes }
            #expect(seal == (line.id == "stamped"), "\(line.id): seal \(seal)")
            #expect(striped == (line.id == "dropped"), "\(line.id): stripes \(striped)")
            #expect(view.accessibilityLabel?.contains(line.id == "dropped" ? "dropped" : line.id == "read" ? "340 tok" : "1,200 tok") == true)
        }
        let thinking = ChatFoldLineView(thought, toolDetails: store) {}
        let promised = ChatFoldLineView.height(for: thought, width: width, size: thinking.traitCollection.preferredContentSizeCategory)
        thinking.frame = CGRect(x: 16, y: y, width: width, height: promised)
        picture.addSubview(thinking)
        y += promised
        thinking.layoutIfNeeded()
        if let folder = try TestRenders.folder("work-marks") {
            box.frame = CGRect(x: 16, y: 16, width: width, height: y + TranscriptWorkBoxView.cap - 16)
            picture.frame.size.height = y + TranscriptWorkBoxView.cap + 16
            picture.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: picture.bounds).image { picture.layer.render(in: $0.cgContext) }
            try image.pngData()?.write(to: folder.appendingPathComponent("marks.png"))
        }
        #expect(thinking.accessibilityLabel?.hasPrefix("Thinking, dropped \u{b7} 462 tok") == true)
        // The mark goes over the end of the faded words, at the row's right,
        // so the words keep the width they had before the drop was known.
        let labels = thinking.subviews.compactMap { $0 as? UILabel }.filter { !$0.isHidden }
        let mark = try #require(labels.first { $0.text?.hasPrefix("dropped") == true })
        #expect(mark.frame.maxX == width - ChatCallLineView.inset)
        #expect(mark.frame.minY >= 0 && mark.frame.maxY <= thinking.bounds.height)
        #expect(ChatFoldLineView.height(for: thought, width: width, size: thinking.traitCollection.preferredContentSizeCategory) == promised)
    }

    /// A call line makes a part most rows don't show (the seal, the body, the
    /// preview, the rides sign, the rule, the touch band) the first time a row
    /// shows it, and hides it for the next row that doesn't.
    @Test func aCallLineMakesItsRarePartsWhenARowShowsThem() throws {
        let store = ToolContextDetailsStore()
        let reply = try JSONDecoder().decode(ToolContextStatesReply.self, from: Data(#"""
            {"state": "ready", "version": "v1", "messages": [{"message_id": "m1", "items": [
              {"kind": "tool", "part_ref": {"part_key": "read"}, "state": "live", "tokens": 340, "source": "runner"},
              {"kind": "tool", "part_ref": {"part_key": "stamped"}, "state": "stamped", "tokens": 1200, "source": "runner"}]}]}
            """#.utf8))
        store.apply(reply, requested: ["m1"])
        let facts = ChatFoldLine.Facts(messageID: "m1", showsTime: true, duration: "1.2 s", showsTokens: true, showsSeal: true)
        func call(_ key: String) -> ChatFoldLine {
            var source = ChatFoldFixtures.source("read")
            source.partKey = key
            return ChatFoldLine(id: key, style: .call, title: "Read", symbol: "doc.text", call: source, facts: facts)
        }
        let view = ChatCallLineView(call("read"), toolDetails: store) {}
        func show(_ line: ChatFoldLine) -> [UIView] {
            view.configure(line, toolDetails: store) {}
            view.frame = CGRect(x: 0, y: 0, width: 370, height: ChatCallLineView.height(
                for: line, width: 370, size: view.traitCollection.preferredContentSizeCategory))
            view.layoutIfNeeded()
            return view.subviews.filter { !$0.isHidden }
        }
        func sealed(_ views: [UIView]) -> Bool { views.contains { ($0 as? UIImageView)?.image === ChatWorkMarks.seal } }

        #expect(view.subviews.count == 6, "a plain call holds its symbol and five labels")
        let plain = show(call("read"))
        #expect(sealed(show(call("stamped"))))
        #expect(!sealed(show(call("read"))))
        #expect(view.subviews.count == 7, "the seal stays, hidden, for the next stamped row")

        var full = call("read")
        full.body = "The first lines of what it read."
        full.preview = ["let a = 1", "let b = 2"]
        full.rides = ["A notice came with the result."]
        full.separator = true
        let shown = show(full)
        #expect(shown.contains { ($0 as? UILabel)?.text == full.body })
        #expect(shown.contains { $0.subviews.compactMap { ($0 as? UILabel)?.text } == full.preview })
        let sign = ChatLineSymbols.image("info.circle", pointSize: 11)
        #expect(shown.contains { ($0 as? UIImageView)?.image === sign })
        #expect(shown.contains { $0.backgroundColor == PaperPalette.hairline && $0.frame.height == 1 })
        for part in shown where !plain.contains(where: { $0 === part }) {
            #expect(part.frame.height > 0 && view.bounds.contains(part.center), "\(part) placed in the row")
        }
        #expect(show(call("read")).count == plain.count)

        view.isHighlighted = true
        let band = try #require(view.subviews.first)
        #expect(band.backgroundColor == PaperPalette.hover && band.alpha == 1, "the band sits under every part")
        view.isHighlighted = false
        #expect(band.alpha == 0)
    }

    /// An arrival line makes a part most arrivals don't show (the other
    /// Alfonso's arrow, picture and name, the word above the time, the rule,
    /// the touch band) the first time one shows it.
    @Test func anArrivalLineMakesItsRarePartsWhenAnArrivalShowsThem() {
        func line(_ arrival: ChatArrival, separator: Bool = false) -> ChatFoldLine {
            var line = ChatFoldLine(id: arrival.id, style: .arrival, title: "")
            line.arrival = arrival
            line.separator = separator
            return line
        }
        let plain = ChatArrival(id: "a1", from: .mark(.notice), text: "A notice.", time: "10:02")
        let view = ChatArrivalLineView(line(plain)) {}
        func show(_ row: ChatFoldLine) -> [UIView] {
            view.configure(row) {}
            view.frame = CGRect(x: 0, y: 0, width: 370, height: ChatArrivalLineView.height(
                for: row, width: 370, size: view.traitCollection.preferredContentSizeCategory))
            view.layoutIfNeeded()
            return view.subviews.filter { !$0.isHidden }
        }
        #expect(view.subviews.count == 7, "a plain arrival holds its sign, picture and five labels")
        let plainShown = show(line(plain))

        var between = ChatArrival(id: "a2", from: .alfonso(name: "Harbour", id: nil),
                                  to: .alfonso(name: "Tide", id: nil), text: "Check the tide.", time: "10:03")
        between.urgent = true
        let shown = show(line(between, separator: true))
        #expect(shown.contains { ($0 as? UILabel)?.text == "Tide" })
        #expect(shown.contains { ($0 as? UILabel)?.text == "Urgent" })
        let arrow = ChatLineSymbols.image("arrow.right", pointSize: 10, weight: .unspecified)
        #expect(shown.contains { ($0 as? UIImageView)?.image === arrow })
        #expect(shown.contains { $0.backgroundColor == PaperPalette.hairline && $0.frame.height == 1 })
        for part in shown where !plainShown.contains(where: { $0 === part }) {
            #expect(part.frame.width > 0 && view.bounds.contains(part.center), "\(part) placed in the row")
        }
        #expect(show(line(plain)).count == plainShown.count)

        view.isHighlighted = true
        let band = view.subviews.first
        #expect(band?.backgroundColor == PaperPalette.hover && band?.alpha == 1, "the band sits under every part")
    }

    /// A piece of thinking's words take the row's whole width, as on the
    /// desktop: no column is kept at its right for a mark it may never get.
    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraLarge])
    func aPieceOfThinkingTakesTheRowsWholeWidth(size: UIContentSizeCategory) throws {
        var thought = ChatFoldApplier.reasoningLine(
            id: "thought", text: String(repeating: "Checking which rows the box holds. ", count: 6),
            short: false, whole: true)
        thought.partKey = "thought"
        thought.facts = ChatFoldLine.Facts(messageID: "m1", showsTime: true, duration: nil, showsTokens: true, showsSeal: true)
        thought.boxed = true
        let width: CGFloat = 370
        let view = ChatFoldLineView(thought, toolDetails: nil) {}
        view.traitOverrides.preferredContentSizeCategory = size
        view.frame = CGRect(x: 0, y: 0, width: width, height: ChatFoldLineView.height(
            for: thought, width: width, size: view.traitCollection.preferredContentSizeCategory))
        view.layoutIfNeeded()
        let words = try #require(view.subviews.compactMap { $0 as? UILabel }.first { !$0.isHidden && $0.text?.isEmpty == false })
        #expect(words.frame.minX == ChatCallLineView.wordsX)
        #expect(words.frame.maxX == width - ChatCallLineView.inset)
    }

    /// While a title is being written, its closing marks are still to come.
    @Test(arguments: [
        ("**Checking duplicate", "**Checking duplicate**"), ("**Checking ", "**Checking**"), ("**Checking*", "**Checking**"),
        ("**Done**\n\nFirst the page.\n\n**Next", "**Done**\n\nFirst the page.\n\n**Next**"), ("**", "…"), ("*", "…"),
        ("**Done**", "**Done**"), ("**Done** and more", "**Done** and more"), ("* one\n* two", "* one\n* two"), ("*soft*", "*soft*"), ("2**3", "2**3"),
    ])
    func aTitleBeingWrittenShowsNoMarks(written: String, shown: String) {
        #expect(ChatFoldApplier.reasoningLine(id: "thought", text: written, short: false, whole: false).title == shown)
    }

    /// A model titles its thinking `**like this**`. Kept short, the row reads
    /// as plain words; whole, it draws the title bold. Never with the marks,
    /// always inside the height it promised, and VoiceOver reads it without
    /// the marks too.
    @Test(arguments: [true, false])
    func aThinkingTitleReadsWithoutItsMarksAndBoldWhenWhole(short: Bool) throws {
        let thought = ChatFoldApplier.reasoningLine(
            id: "thought", text: "**Planning HTML prototype**\n\nI'll draw the page first.", short: short, whole: false)
        let width: CGFloat = 370
        let view = ChatFoldLineView(thought, toolDetails: nil) {}
        let promised = ChatFoldLineView.height(for: thought, width: width, size: view.traitCollection.preferredContentSizeCategory)
        view.frame = CGRect(x: 0, y: 0, width: width, height: promised)
        view.layoutIfNeeded()
        let words = try #require(view.subviews.compactMap { $0 as? UILabel }.first { !$0.isHidden && $0.text?.isEmpty == false })
        let drawn = try #require(words.attributedText)
        #expect(drawn.string.hasPrefix("Planning HTML prototype"))
        #expect(!drawn.string.contains("**"))
        let font = try #require(drawn.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        #expect(font.fontDescriptor.symbolicTraits.contains(.traitBold) == !short)
        #expect(words.frame.maxY <= promised)
        #expect(view.accessibilityLabel?.contains("**") == false)
    }

    /// A running call's spinner stands at the row's right edge, where the
    /// call's time shows once it ends, not beside its title.
    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraLarge])
    func aRunningCallsSpinnerStandsWhereItsTimeWillShow(size: UIContentSizeCategory) throws {
        func line(duration: String?) -> ChatFoldLine {
            ChatFoldLine(id: "c", style: .call, title: "Read a symbol", symbol: "doc.text",
                         call: ChatFoldFixtures.source("read"),
                         facts: .init(messageID: "m1", showsTime: true, duration: duration, showsTokens: true, showsSeal: true))
        }
        var running = line(duration: nil)
        running.trailing = .running
        for width in [CGFloat(288), 370] {
            let spinner = try #require(ChatCallLineView.plan(for: running, width: width, size: size).trailing)
            let time = try #require(ChatCallLineView.plan(for: line(duration: "9 ms"), width: width, size: size).time)
            #expect(spinner.maxX == time.maxX)
        }
    }

    /// A running call's spinner never lands on the cost shown under the time,
    /// such as an estimate of "~0 tok" while the call runs, and a row that
    /// shows only the cost keeps the spinner beside its column.
    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraLarge])
    func aRunningCallsSpinnerNeverCoversItsCost(size: UIContentSizeCategory) throws {
        for showsTime in [true, false] {
            var running = ChatFoldLine(id: "c", style: .call, title: "Smoke OpenCode v2 with fireworks provider",
                                       symbol: "terminal", call: ChatFoldFixtures.source("read"),
                                       facts: .init(messageID: "m1", showsTime: showsTime, duration: nil,
                                                    showsTokens: true, showsSeal: false))
            running.trailing = .running
            for width in [CGFloat(288), 370] {
                let plan = ChatCallLineView.plan(for: running, width: width, size: size)
                let spinner = try #require(plan.trailing)
                let tokens = try #require(plan.tokens)
                #expect(!spinner.intersects(tokens), "showsTime \(showsTime), width \(width)")
                #expect(spinner.minX >= plan.title.maxX)
            }
        }
    }

    /// A call's row draws at exactly the height it promised, everything inside
    /// it, and its title never runs under how it ended or its facts.
    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraLarge])
    func aCallRowDrawsInsideTheHeightItPromised(size: UIContentSizeCategory) throws {
        var line = ChatFoldLine(id: "c", style: .call, title: "AlfonChatView+Collection.swift", symbol: "pencil",
                                call: ChatFoldFixtures.source("edit"), separator: true,
                                facts: .init(messageID: "m1", showsTime: true, duration: "1.2 s", showsTokens: true, showsSeal: true))
        line.subtitle = "~/Work/Projects/CortexKit/alfonso-ios/Alfonso/Projects"
        line.cutsMiddle = true
        line.trailing = .note("Failed", failed: true)
        line.failed = true
        line.rides = ["Magic Context: Context is at 41%."]
        line.body = Array(repeating: "Words a room post said.", count: 12).joined(separator: " ")
        line.preview = ["Compiling", "Linking", "Done"]
        for width in [CGFloat(288), 370] {
            let plan = ChatCallLineView.plan(for: line, width: width, size: size)
            #expect(plan.height == ChatCallLineView.height(for: line, width: width, size: size))
            let frames = [plan.symbol, plan.title, plan.subtitle, plan.ridesSign, plan.trailing, plan.time, plan.tokens,
                          plan.body, plan.preview].compactMap { $0 }
            #expect(frames.allSatisfy { $0.minY >= 0 && $0.maxY <= plan.height && $0.minX >= 0 && $0.maxX <= width })
            let end = [plan.trailing, plan.time].compactMap { $0?.minX }.min() ?? width
            #expect([plan.title, plan.subtitle, plan.ridesSign].compactMap { $0?.maxX }.allSatisfy { $0 <= end })
            let body = try #require(plan.body)
            let bodyFont = ChatCallLineView.fonts(at: size, row: line).body
            #expect(body.height <= ceil(bodyFont.lineHeight * 3), "the words under the line stop at three lines")

            let view = ChatCallLineView(line, toolDetails: nil) {}
            view.traitOverrides.preferredContentSizeCategory = size
            view.frame = CGRect(x: 0, y: 0, width: width, height: plan.height)
            view.layoutIfNeeded()
            let title = try #require(view.subviews.compactMap { $0 as? UILabel }.first { $0.text == line.title })
            let drawn = ChatCallLineView.plan(for: line, width: width, size: view.traitCollection.preferredContentSizeCategory)
            #expect(title.frame == drawn.title)
        }
    }
}
