import Foundation
import Testing
@testable import AlfonsoTestSupport
@testable import SignedKit

struct OneListTests {
    private struct Fixture: Decodable {
        let before: OneList.News
        let noChange: OneList.News
        let during: OneList.News
        let afterRestart: OneList.News
        let after: OneList.News
        let dock: OneList.Dock
    }

    private let paired = ["a", "b"]

    private func said(_ computer: String, _ part: OneList.Said.Part) -> OneList.Said {
        .init(computer: computer, part: part)
    }

    private func question(revision: Int64) -> OneList.Question {
        .init(id: "q", revision: revision, asker: "f", head: nil, stops: true, readable: true, counts: true, askedAt: 10)
    }

    private func place(_ status: OneList.PlaceStatus, epoch: Int64, holderBox: String? = nil) -> OneList.Place {
        .init(fonso: "f", status: status, known: true, stale: false, epoch: epoch, holderBox: holderBox, holderName: nil)
    }

    @Test func rustMoveStoryPlaysThroughSwiftAndTheLinkedLibrary() throws {
        let url = TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/one-list/replies.json")
        let fixture = try Bridge.decoder().decode(Fixture.self, from: Data(contentsOf: url))
        let list = OneList(saved: nil, order: ["f"], chosen: "f")
        #expect(!list.savedWasRead)
        let before = list.hears(paired: paired, said: [
            said("a", .box("box-a")),
            said("b", .box("box-b")),
            said("a", .names(logPosition: 1, fonsos: ["f"])),
            said("b", .names(logPosition: 2, fonsos: ["f"])),
            said("a", .running([.init(fonso: "f", running: true, board: .blocked, questions: 1, active: 9)])),
            said("a", .places([place(.heldHere, epoch: 1)])),
            said("a", .questions(reading: nil, rows: [question(revision: 1)])),
            said("a", .approvals([.init(id: "card", round: 4, fonso: "f", stops: false, readable: true, counts: true)])),
            said("a", .rooms([.init(id: "room", headSeq: 3, active: 5)])),
            said("b", .rooms([.init(id: "room", headSeq: 2, active: 5)])),
        ])
        #expect(before == fixture.before)
        #expect(list.hears(paired: paired, said: []) == fixture.noChange)

        let during = list.hears(paired: paired, said: [
            said("a", .questions(reading: nil, rows: [])),
            said("a", .places([place(.heldElsewhere, epoch: 2, holderBox: "box-b")])),
            said("b", .places([place(.heldHere, epoch: 2)])),
        ])
        #expect(during == fixture.during)
        #expect(during.questions?.first?.listed == false)
        let saved = try #require(during.saved)
        let resumed = OneList(saved: saved, order: ["f"], chosen: "f")
        #expect(resumed.savedWasRead)
        let afterRestart = resumed.hears(paired: paired, said: [
            said("b", .names(logPosition: 2, fonsos: ["f"])),
            said("b", .places([.init(fonso: "f", status: .unclaimed, known: false, stale: true, epoch: 0,
                                    holderBox: nil, holderName: nil)])),
        ])
        #expect(afterRestart == fixture.afterRestart)
        #expect(afterRestart.fonsos?.first?.at == .on("b"))

        let reading = list.begins(computer: "b")
        #expect(reading > 0)
        let after = list.hears(paired: paired, said: [said("b", .questions(reading: reading, rows: [question(revision: 2)]))])
        #expect(after == fixture.after)
        #expect(after.questions?.first?.computer == "b")
        #expect(list.dock(.answered(all: false), shown: nil, now: 500) == fixture.dock)
        #expect(!list.hasEnded)
    }

    @Test func refusalIsNotNoChangeAndDoesNotAdvanceTheList() {
        let list = OneList(saved: "unreadable", order: [], chosen: nil)
        #expect(!list.savedWasRead)
        let first = list.hears(paired: ["a"], said: [said("a", .names(logPosition: 1, fonsos: ["f"]))])
        #expect(first.fonsos?.map(\.fonso) == ["f"])
        let refused = list.hears(paired: ["b"], said: [said("b", .box(nil)), said("b", .box("box-b"))])
        #expect(refused.wasRefused)
        let noChange = list.hears(paired: ["a"], said: [])
        #expect(noChange.changed.isEmpty)
        #expect(!noChange.wasRefused)
        #expect(!list.hasEnded)
    }
}
