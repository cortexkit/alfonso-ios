import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ShareConfirmationTests {
    private func model(count: Int = 2) throws -> (ShareSheetModel, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try ShareTargets(agents: (1...count).map {
            .init(agentId: "a\($0)", name: $0 == 1 ? "CORAL" : "Agent \($0)", computer: "c",
                  computerName: "Studio", session: "s\($0)", harness: nil)
        }, rooms: [], namesComputers: false).save(to: root)
        let model = ShareSheetModel(content: SharedContent(link: nil, title: nil, text: "Hello"), root: root)
        for id in (1...count).map({ "a\($0)" }) { model.toggle(id) }
        return (model, root)
    }

    @Test func onlyFullySettledGoodResultsCompleteAfterConfirmation() async throws {
        let cases: [[ShareSendResult]] = [[.sent, .sent], [.willSend, .willSend], [.sent, .willSend]]
        for results in cases {
            let (model, root) = try model()
            defer { try? FileManager.default.removeItem(at: root) }
            let shares = model.plannedShares()
            model.sendingStarted()
            #expect(!model.showsSuccess)
            model.finish(shares, results: Dictionary(uniqueKeysWithValues: zip(shares.map(\.item.id), results)))
            #expect(model.showsSuccess)
            var events: [String] = []
            await model.completeAfterConfirmation(delay: { duration in
                #expect(duration == .milliseconds(3_500))
                #expect(events.isEmpty, "completion must wait for the confirmation")
                events.append("confirmation displayed")
            }, completion: { events.append("complete request") })
            #expect(events == ["confirmation displayed", "complete request"])
            await model.completeAfterConfirmation(delay: { _ in Issue.record("confirmation repeated") },
                                                  completion: { Issue.record("completion repeated") })
        }
    }

    @Test func mixedUncertainMissingOrUnrecordedResultsStayOpen() async throws {
        let cases: [[ShareSendResult]] = [[.sent, .mayHaveArrived], [.mayHaveArrived, .mayHaveArrived], [.sent], []]
        for results in cases {
            let (model, root) = try model()
            defer { try? FileManager.default.removeItem(at: root) }
            let shares = model.plannedShares()
            if !results.isEmpty {
                model.finish(shares, results: Dictionary(uniqueKeysWithValues: zip(shares.map(\.item.id), results)))
            }
            #expect(!model.showsSuccess)
            await model.completeAfterConfirmation(delay: { _ in Issue.record("an unsafe result started confirmation") },
                                                  completion: { Issue.record("an unsafe result closed the sheet") })
        }
    }

    @Test func confirmationFeedbackIsDeliveredOnlyForAllSentShares() throws {
        let cases: [([ShareSendResult], Bool)] = [
            ([.sent, .sent], true), ([.willSend, .willSend], false),
            ([.sent, .willSend], false), ([.sent, .mayHaveArrived], false), ([], false)
        ]
        for (results, delivered) in cases {
            let (model, root) = try model()
            defer { try? FileManager.default.removeItem(at: root) }
            let shares = model.plannedShares()
            model.finish(shares, results: Dictionary(uniqueKeysWithValues: zip(shares.map(\.item.id), results)))
            #expect(model.confirmationDelivered == delivered)
        }
    }

    @Test func doneDuringTheHoldClosesOnceAndTheHoldThenDoesNothing() async throws {
        let (model, root) = try model(count: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let shares = model.plannedShares()
        model.finish(shares, results: [shares[0].item.id: .sent])
        var completions = 0
        await model.completeAfterConfirmation(delay: { _ in
            // Done is tapped while the confirmation is still showing.
            model.completeNow(completion: { completions += 1 })
        }, completion: { completions += 1 })
        model.completeNow(completion: { completions += 1 })
        #expect(completions == 1)
    }

    @Test func cancellationDuringConfirmationDoesNotComplete() async throws {
        let (model, root) = try model(count: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let shares = model.plannedShares()
        model.finish(shares, results: [shares[0].item.id: .sent])
        await model.completeAfterConfirmation(delay: { _ in throw CancellationError() },
                                              completion: { Issue.record("a cancelled confirmation completed") })
    }

    @Test func confirmationCopyDistinguishesArrivedAndSafelySaved() throws {
        let (model, root) = try model(count: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let shares = model.plannedShares()
        model.finish(shares, results: [shares[0].item.id: .sent])
        #expect(model.successLine == "Sent to CORAL")
        model.finish(shares, results: [shares[0].item.id: .willSend])
        #expect(model.successLine == "Alfonso will send it to CORAL when you open it")
        #expect(model.resultLine(for: "a1") == "Sends when you open Alfonso")
    }

    /// A share to several says how many there are, and calls them Fonsos only when no room is among them.
    @Test func linesForSeveralNameTheirNumber() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let targets = ShareTargets(agents: ["CORAL", "WHEAT"].map {
            .init(agentId: $0, name: $0, computer: "c", computerName: "Studio", session: $0, harness: nil)
        }, rooms: [.init(roomId: "r", title: "Planning", computer: "c", computerName: "Studio")], namesComputers: false)
        try targets.save(to: root)
        let fonsos = targets.agents.map(\.id)
        for (picks, who) in [(fonsos, "2 Fonsos"), ([fonsos[0], targets.rooms[0].id], "2 destinations")] {
            let model = ShareSheetModel(content: SharedContent(text: "Hello"), root: root)
            for id in picks { model.toggle(id) }
            #expect(model.sendingLine == "Sending to 2 destinations…")
            let shares = model.plannedShares()
            func finish(_ first: ShareSendResult, _ second: ShareSendResult) {
                model.finish(shares, results: Dictionary(uniqueKeysWithValues: zip(shares.map(\.item.id), [first, second])))
            }
            finish(.sent, .sent)
            #expect(model.successLine == "Sent to \(who)")
            finish(.sent, .willSend)
            #expect(model.successLine == "Sent or saved for \(who)")
            finish(.willSend, .willSend)
            #expect(model.successLine == "Alfonso will send it to \(who) when you open it")
        }
        let photos = ShareSheetModel(content: SharedContent(photos: [SharePhoto(file: "draft.jpg")]), root: root)
        for id in fonsos { photos.toggle(id) }
        #expect(photos.sendingLine == "Sending 1 photo to 2 destinations…")
    }
}
