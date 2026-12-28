import Foundation
import SwiftUI
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite(.serialized) @MainActor struct AskRevisedTests {
    private static func legacyReply() throws -> Data {
        try AskFormVectors.served(
            AskFormVectors.object("persist-answer-revised-legacy-conflict.json"), by: .askPersistAnswer)
    }

    private static func oneQuestion() throws -> AskRequest {
        try AskFormVectors.record("get", file: "legacy-records.json").withRevisionSampleID()
    }

    @Test func legacyConflictKeepsOneQuestionAskOpen() async throws {
        let ask = try Self.oneQuestion()
        let client = FormTestClient(record: try JSONEncoder().encode(ask), replies: [.json(try Self.legacyReply())])
        let model = AskListViewModel(client: client)
        await model.refresh()

        let result = await model.submitConfirmedAnswer("Keep the typed draft", requestID: ask.requestID)

        #expect(result == nil, "An open revision must not tell the page to clear its typed draft")
        #expect(model.canAnswer(ask))
        #expect(!model.isLocallyCompleted(ask.requestID))
        #expect(model.asks.contains { $0.requestID == ask.requestID })
        #expect(model.currentRecord(opened: ask, detail: nil).revision == 2)
    }

    private static func replies() throws -> [Data] {
        [try AskFormVectors.served(AskFormVectors.reply("persist_answer_revised"), by: .askPersistAnswer),
         try legacyReply()]
    }

    @Test func bothProductionParsersReadTheRevisionCodeAndOpenRecord() throws {
        for data in try Self.replies() {
            for parse in [AskReplies.answerOutcome, AskReplies.formOutcome] {
                do {
                    _ = try parse(data)
                    Issue.record("An open revision was parsed as a settled answer")
                } catch let revised as AskRevised {
                    let ask = try JSONDecoder().decode(AskRequest.self, from: revised.requestData)
                    #expect(ask.isPending)
                    #expect(ask.revision == 2)
                    #expect(AskForm.currentRound(of: ask)?.questions.map(\.id) == ["launch_day", "beta_seats"])
                }
            }
        }
    }

    @Test func oneQuestionRepliesKeepPhotosAndRerenderWithoutClearingTheDraft() async throws {
        for reply in try Self.replies() {
            let ask = try Self.oneQuestion()
            let client = RevisedPhotoClient(record: try JSONEncoder().encode(ask), reply: reply)
            let model = AskListViewModel(client: client)
            let photos = [MessageAttachment(mime: "image/png", filename: "draft.png", data: Data([1, 2, 3]))]
            model.setPhotos(photos, requestID: ask.requestID)
            await model.refresh()

            let result = await model.submitConfirmedAnswer("Keep the typed draft", requestID: ask.requestID)

            #expect(result == nil, "Only a recorded answer may clear the page's typed draft")
            #expect(model.answerPhotos[ask.requestID] == photos)
            #expect(model.currentRecord(opened: ask, detail: nil).revision == 2)
            #expect(model.currentRecord(opened: ask, detail: nil).question == "Schedule the launch")
            #expect(model.canAnswer(model.currentRecord(opened: ask, detail: nil)))
            #expect(!model.isLocallyCompleted(ask.requestID))
            #expect(model.asks.contains { $0.requestID == ask.requestID })
            #expect(model.status == .live)
            #expect(AskDetailView.noticeText(for: ask.requestID, notice: model.actionNotice)
                    == "This question was updated. Please look at it again.")
            #expect(await client.base.getCalls == 0)
        }
    }

    @Test func formRepliesCarryTypedAnswersAndPhotosOntoTheCurrentQuestions() async throws {
        for reply in try Self.replies() {
            let raw = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            var before = try #require(raw["request"] as? [String: Any])
            before["revision"] = 1
            before["question"] = "The earlier question"
            let ask = try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: before))
            let client = RevisedPhotoClient(record: try JSONEncoder().encode(ask), reply: reply)
            let model = AskListViewModel(client: client)
            await model.refresh()
            model.syncFormDraft(with: ask)
            model.setFormValue(.number("73"), question: "beta_seats", requestID: ask.requestID)
            model.setFormValue(.choice("friday"), question: "launch_day", requestID: ask.requestID)
            let photos = [MessageAttachment(mime: "image/png", filename: "draft.png", data: Data([1, 2, 3]))]
            model.setPhotos(photos, requestID: ask.requestID)
            _ = await model.submitForm(ask)
            let current = try #require(await model.submitForm(ask))

            #expect(current.question == "Schedule the launch")
            #expect(current.revision == 2)
            #expect(AskForm.currentRound(of: current)?.questions.map(\.id) == ["launch_day", "beta_seats"])
            #expect(model.formDrafts[ask.requestID]?.revision == 2)
            #expect(model.formDrafts[ask.requestID]?.values["beta_seats"] == .number("73"))
            #expect(model.formDrafts[ask.requestID]?.values["launch_day"] == .choice("friday"))
            #expect(model.answerPhotos[ask.requestID] == photos)
            #expect(model.canAnswer(current))
            #expect(!model.isLocallyCompleted(ask.requestID))
            #expect(model.asks.contains { $0.requestID == ask.requestID })
            #expect(model.status == .live)
            #expect(model.actionNotice?.text == "This question was updated. Please look at it again.")
            #expect(await client.base.getCalls == 0)
        }
    }

    @Test func revisedErrorSentenceCannotTurnASettledConflictIntoARevision() throws {
        let error = try #require(AskFormVectors.reply("persist_answer_revised")["error"] as? String)
        for key in ["answered_get", "silence_resolved_get"] {
            let record = try #require(AskFormVectors.object("records.json")[key])
            let body = try AskFormVectors.served([
                "ok": false, "code": "conflict", "request": record,
                "error": error,
            ], by: .askPersistAnswer)
            for parse in [AskReplies.answerOutcome, AskReplies.formOutcome] {
                guard case let .answeredElsewhereOrAutoProceeded(ask) = try parse(body) else {
                    Issue.record("A settled conflict did not keep its answered-elsewhere outcome")
                    continue
                }
                #expect(!ask.isPending)
            }
        }
    }

    @Test func revisionCodesDoNotNeedAnErrorSentence() throws {
        for sample in try Self.replies() {
            var raw = try #require(JSONSerialization.jsonObject(with: sample) as? [String: Any])
            raw["error"] = nil
            let body = try JSONSerialization.data(withJSONObject: raw)
            for parse in [AskReplies.answerOutcome, AskReplies.formOutcome] {
                do {
                    _ = try parse(body)
                    Issue.record("An open revision required core's error sentence")
                } catch is AskRevised { }
            }
        }
    }

    @Test func revisedRepliesRenderTheQuietLineAndKeepTheTypedText() async throws {
        for sample in try Self.replies() {
            for form in [false, true] {
                var raw = try #require(JSONSerialization.jsonObject(with: sample) as? [String: Any])
                var current = try #require(raw["request"] as? [String: Any])
                if !form {
                    // The tagged replies carry a form. Keep their code and error,
                    // but give the page a one-question record to exercise its text box.
                    current = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.oneQuestion())) as? [String: Any])
                    current["revision"] = 2
                    current["question"] = "The updated question"
                    raw["request"] = current
                }
                var before = current
                before["revision"] = 1
                before["question"] = "The earlier question"
                let ask = try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: before))
                let client = FormTestClient(record: try JSONEncoder().encode(ask), replies: [
                    .json(try JSONSerialization.data(withJSONObject: raw)),
                ])
                let model = AskListViewModel(client: client)
                await model.refresh()
                let environment = AppEnvironment(
                    managementClient: client, transportDescription: "fixtures",
                    enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                    localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                    pairingStateStore: InMemoryPairingStateStore(paired: true))
                let window = try MentionRenderTestsHelpers.window(style: .light)
                let host = LayoutNotifyingHostingController(rootView: AskScreenFixture(
                    AskDetailView(model: model, ask: ask, environment: environment, activity: UserActivityMonitor())))
                window.rootViewController = host
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil }
                host.view.layoutIfNeeded()

                if form {
                    model.syncFormDraft(with: ask)
                    model.setFormValue(.number("73"), question: "beta_seats", requestID: ask.requestID)
                    _ = await model.submitForm(ask)
                    _ = await model.submitForm(ask)
                } else {
                    try await host.waitForRenderedContent {
                        Self.answerBox(in: host.view) != nil
                    }
                    let box = try #require(Self.answerBox(in: host.view))
                    box.insertText("The person's typed draft")
                    box.delegate?.textViewDidChange?(box)
                    #expect(await model.submitConfirmedAnswer("The person's typed draft", requestID: ask.requestID) == nil)
                }

                try await host.waitForRenderedContent {
                    Self.accessibleText(in: host.view).contains("This question was updated. Please look at it again.")
                }
                let text = Self.accessibleText(in: host.view)
                #expect(text.contains(form ? "Schedule the launch" : "The updated question"))
                #expect(!text.contains("changed while you were answering; inspect"))
                #expect(model.asks.contains { $0.requestID == ask.requestID })
                if form {
                    #expect(model.formDrafts[ask.requestID]?.values["beta_seats"] == .number("73"))
                } else {
                    #expect(Self.answerBox(in: host.view)?.text == "The person's typed draft")
                }
            }
        }
    }

    private static func answerBox(in view: UIView) -> UITextView? {
        MentionRenderTestsHelpers.descendants(view).compactMap { $0 as? UITextView }
            .first { $0.accessibilityIdentifier == "ask-free-answer-field" }
    }

    private static func accessibleText(in view: UIView) -> String {
        view.layoutIfNeeded()
        var seen = Set<ObjectIdentifier>()
        func labels(_ element: NSObject) -> [String] {
            guard seen.insert(ObjectIdentifier(element)).inserted else { return [] }
            if let view = element as? UIView, view.isHidden || view.alpha < 0.01 { return [] }
            var result = element.accessibilityLabel.map { [$0] } ?? []
            if let view = element as? UIView { result += view.subviews.flatMap(labels) }
            let count = element.accessibilityElementCount()
            if count > 0 && count < 1_000 {
                for index in 0..<count {
                    if let child = element.accessibilityElement(at: index) as? NSObject { result += labels(child) }
                }
            }
            return result
        }
        return labels(view).joined(separator: "\n")
    }
}

private extension AskRequest {
    func withRevisionSampleID() throws -> AskRequest {
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any])
        raw["requestID"] = "ask_form_v1_two_round"
        raw["revision"] = 1
        return try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: raw))
    }
}

private actor RevisedPhotoClient: ManagementClient {
    let base: FormTestClient

    init(record: Data, reply: Data) {
        base = FormTestClient(record: record, replies: [.json(reply)])
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let result: [String: Any]
        switch method {
        case FedOperation.attachmentBegin.rawValue:
            result = ["attachmentId": "photo-draft", "chunkBytes": 1024, "maxBytes": 1_000_000,
                      "expiresAt": 4_000_000_000_000]
        case FedOperation.attachmentAppend.rawValue:
            result = ["landedOffset": try #require(params["offset"] as? Int)]
        case FedOperation.attachmentStatus.rawValue:
            result = ["landedOffsets": [0]]
        case FedOperation.attachmentCommit.rawValue:
            result = ["committed": true]
        default:
            return try await base.call(method: method, params: params)
        }
        return try JSONSerialization.data(withJSONObject: result)
    }
}
