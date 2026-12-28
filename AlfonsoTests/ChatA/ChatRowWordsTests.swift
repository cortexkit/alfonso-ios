import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ChatRowWordsTests {
    private typealias F = ChatFoldFixtures

    @Test func stretchWordsCountDistinctNamesElseCallsThenArrivals() throws {
        let items: [ChatFold.Item] = [
            F.call("worker", "work", #"{"action":"pause"}"#),
            F.call("bash1", "bash"),
            F.call("read1", "read", #"{"filePath":"src/a.rs"}"#),
            F.call("bash2", "bash"),
            F.call("read2", "read", #"{"filePath":"src/a.rs"}"#),
            F.call("read3", "read", #"{"filePath":"src/b.rs"}"#),
            F.call("bash3", "bash"),
            F.call("read4", "read", #"{"filePath":"src/c.rs"}"#),
            F.call("bash4", "bash"),
            .arrivals(id: "arrivals", items: (1...4).map {
                .init(message: F.transcript("arrival-\($0)", role: "user", text: "A reply"))
            }),
        ]
        #expect(try line(items) == "Managed workers, Ran 4 commands, Read 3 files, 4 arrived")
        #expect(try line(items + [F.call("edit", "edit"), F.call("search", "grep")])
                == "Managed workers, Ran 4 commands, Read 3 files, Edited 1 file, and 2 more")
    }


    @Test func askStubGainsOnlyTheAnswerNote() {
        let question = "Which design should we use?"
        let stub = ChatRowWords.askStub(question: question, answeredFurtherDown: false)
        #expect(stub.title == "Asked you: Which design should we use?")
        #expect(stub.note == nil)
        let answered = ChatRowWords.askStub(question: question, answeredFurtherDown: true)
        #expect(answered.title == stub.title)
        #expect(answered.note == "answered further down")
    }

    @Test func commandStandingKeepsTheExitCodeAndRecordedTime() {
        #expect(ChatRowWords.commandStanding(exitCode: 0, durationMs: 236) == "Exit 0 · took 236 ms")
        #expect(ChatRowWords.commandStanding(exitCode: 1, durationMs: 5_800) == "Exit 1 · took 5 s")
        #expect(ChatRowWords.commandStanding(exitCode: 2, durationMs: 3_900_000) == "Exit 2 · took 1 h 05 m")
        #expect(ChatRowWords.commandStanding(exitCode: 1, durationMs: nil) == "Exit 1")
    }

    @Test func fileReadNamesTheFileAndFolderWithAnOpenOrClosedLineRange() throws {
        let bounded = F.source("read", #"{"filePath":"Alfonso/ChatLevels/ChatRowWords.swift","startLine":40,"endLine":90}"#)
        let row = try #require(ChatRowWords.fileRead(bounded))
        #expect(row.title == "ChatRowWords.swift")
        #expect(row.subtitle == "Alfonso/ChatLevels")
        #expect(row.note == .muted("lines 40–90"))
        let open = F.source("read", #"{"filePath":"README.md","startLine":40}"#)
        let openRow = try #require(ChatRowWords.fileRead(open))
        #expect(openRow.title == "README.md")
        #expect(openRow.subtitle.isEmpty)
        #expect(openRow.note == .muted("lines 40–"))
        #expect(ChatRowWords.fileRead(F.source("edit")) == nil)
    }

    private func line(_ items: [ChatFold.Item]) throws -> String {
        let table = try F.table()
        let fold = ChatFold(items, values: try F.values("activity", in: table), table: table)
        let summary = try #require(fold.rows.compactMap { row -> ChatFold.Summary? in
            guard case .stretch(let stretch) = row else { return nil }
            return stretch.summary
        }.first)
        return ChatRowWords.stretchLine(summary)
    }
}
