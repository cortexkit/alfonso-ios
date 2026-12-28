import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The history's words for who asked, what was answered, from where and when.
struct AnswerHistoryWordsTests {
    private typealias Words = AnswerHistoryWords
    private static let own = "0123456789abcdef0123456789abcdef"
    private static let names = AnswerHistoryNames(computers: ["studio": "Studio"], agents: ["cedar": "Cedar"], ownFingerprint: own, ownKind: "iPhone")

    private static func answer(_ choice: AnswerHistoryEntry.Choice? = nil, subject: AnswerHistoryEntry.Subject? = nil,
                               by answerer: AnswerHistoryEntry.Answerer = .init()) -> LocatedAnswer {
        LocatedAnswer(computerID: "studio", entry: AnswerHistoryEntry(id: "1", answeredAtMs: 0, kind: "x", summary: "s", title: "t",
                                                                       subject: subject, choice: choice, answeredBy: answerer))
    }

    /// The computer makes the word. The app shows it as it comes, also one it has never seen.
    @Test func theAnswerIsTheComputersWord() {
        for word in ["Allowed once", "Allowed for an hour", "Always allowed", "Allowed in part", "Not allowed", "Removed", "Deleted", "Something new"] {
            let entry = Self.answer(.init(id: "x", label: "Pressed", answer: word, effect: "grant")).entry
            #expect(Words.answer(entry) == word && !Words.isRefusal(entry))
        }
        #expect(Words.answer(Self.answer(.init(id: "x", label: "Allow once", effect: "grant")).entry) == "“Allow once”")
        #expect(Words.answer(Self.answer().entry) == nil)
        // Only the effect makes a refusal, never the word.
        #expect(Words.isRefusal(Self.answer(.init(id: "x", label: "x", answer: "Fine", effect: "decline")).entry))
        #expect(!Words.isRefusal(Self.answer(.init(id: "x", label: "x", answer: "Not allowed", effect: nil)).entry))
    }

    /// Grants, refusals and neutral effects (removals, deletions, unknown words) stay apart in colour.
    @Test func toneFollowsTheEffect() {
        #expect(Words.tone(Self.answer(.init(id: "x", label: "Allow", answer: "Allowed once", effect: "grant")).entry) == .grant)
        #expect(Words.tone(Self.answer(.init(id: "x", label: "Don't allow", answer: "Not allowed", effect: "decline")).entry) == .refusal)
        for effect in ["remove", "delete", "something_new", nil] {
            let entry = Self.answer(.init(id: "x", label: "Done", answer: "Removed", effect: effect)).entry
            #expect(Words.tone(entry) == .neutral && !Words.isRefusal(entry), "\(effect ?? "nil")")
        }
        #expect(Words.tone(Self.answer(nil).entry) == .neutral)
    }

    @Test func thePlaceNamesTheDeviceOrTheFonso() {
        let cases: [(AnswerHistoryEntry.Answerer, String?)] = [
            (.init(kind: .person, surface: "phone", device: Self.own, deviceName: "Ada's phone"), "This iPhone"),
            (.init(kind: .person, device: "ffff", deviceName: "Ada's iPad"), "Ada's iPad"),
            (.init(kind: .person, device: "ffff", deviceName: "Ada's iPad", deviceRemoved: true), "Ada's iPad (removed)"),
            (.init(kind: .person, device: "ffff"), "Another device"),
            (.init(kind: .person, surface: "operator_app"), "Alfonso on Studio"),
            (.init(kind: .person), nil),
            (.init(kind: .fonso, agentID: "cedar"), "by Cedar"),
            (.init(kind: .fonso, agentID: "gone"), "by a Fonso"),
        ]
        for (answerer, words) in cases {
            #expect(Words.place(Self.answer(by: answerer), names: Self.names) == words, "\(answerer)")
        }
        #expect(Words.device(Self.answer(by: .init(kind: .fonso, agentID: "cedar")), names: Self.names) == nil)
        var unknown = Self.names
        unknown.ownFingerprint = nil
        #expect(Words.place(Self.answer(by: .init(kind: .person)), names: unknown) == nil, "no device isn't this phone")
    }

    @Test func theAskerIsTheFonsoItsWorkerOrTheServedLabel() {
        let cases: [(AnswerHistoryEntry.Subject?, String?)] = [
            (.init(agentID: "cedar", headAgentID: "cedar", label: "Old name"), "Cedar"),
            (.init(headAgentID: "gone", label: "Marble"), "Marble"),
            (.init(headAgentID: "cedar", viaWorker: true, workerTitle: "Repair the import"), "Cedar’s worker “Repair the import”"),
            (.init(headAgentID: "cedar", viaWorker: true), "Cedar’s worker"),
            (.init(label: "Quick session"), "Quick session"),
            (nil, nil),
        ]
        for (subject, words) in cases {
            #expect(Words.asker(Self.answer(subject: subject).entry, names: Self.names) == words)
        }
    }

    @Test func daysAreTodayYesterdayThenTheWeekday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let locale = Locale(identifier: "en_GB")
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
        }
        let now = try date(2026, 12, 24, 0)
        for (day, words) in [(try date(2026, 12, 24, 0), "Today"), (try date(2026, 12, 23, 23), "Yesterday"),
                             (try date(2026, 12, 21, 12), "Monday, 21 December"), (try date(2025, 12, 21, 12), "Sunday, 21 December 2025")] {
            #expect(Words.day(day, now: now, calendar: calendar, locale: locale) == words)
        }
    }

    /// One unreadable entry costs itself, and an unknown kind stands there with its own words.
    @Test func thePageIsReadEntryByEntry() throws {
        let reply = #"""
        {"entries": [{"id": "1", "answeredAtMs": 5, "kind": "brand_new", "summary": "Something new", "answeredBy": {"kind": "person"}},
                     {"id": "2", "kind": "tool_permission", "summary": "No time"}, 7,
                     {"id": "3", "answeredAtMs": 3, "summary": "History deleted", "future": {"a": 1}}],
         "names": {"agent_one": "Ada", "agent_two": 4}, "servedAtMs": 9, "next_before": "c"}
        """#
        let page = try AnswerHistoryReader.page(from: Data(reply.utf8))
        #expect(page.entries.map(\.id) == ["1", "3"] && page.entries.map(\.title) == ["Something new", "History deleted"])
        #expect(page.nextBefore == "c" && page.names == ["agent_one": "Ada"])
        #expect(throws: ManagementCallError.self) { try AnswerHistoryReader.page(from: Data("[]".utf8)) }
    }

    /// The names are keyed by Fonso id, so no key of the reply may be respelled.
    @Test func bothOperationsGoToApprovalsAsBuilt() throws {
        #expect(FedOperation.consentHistory.schedulesAsRead && FedOperation.consentHistoryDelete.isMutation)
        for operation in [FedOperation.consentHistory, .consentHistoryDelete] {
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == "cingulate")
            #expect(FedManagementClient.verbatimReplyOperations.contains(operation.rawValue))
            #expect(FedManagementClient.identityFreeOperations.contains(operation.rawValue))
        }
    }
}
