import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct NoticeAttachmentTests: AsyncPredicateTestWaits {
    @Test func untypedDockWebPArtifactOpensAsAnImage() async throws {
        // A lossless 4×3 WebP, not a PNG disguised by the title.
        let bytes = try #require(Data(base64Encoded: "UklGRhwAAABXRUJQVlA4TBAAAAAvA4AAAAfQ0v5H/wMR0f8A"))
        let checksum = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        for mime in ["application/octet-stream", "", "application/pdf"] {
            let stat = try NoticeTestData.bytes(["size": bytes.count, "sealed": true, "sha256": checksum,
                                                 "mime": mime, "title": "dock.webp"])
            let client = ReviewTestClient([.data(stat), .data(bytes)])
            let scope = ChatLinkScope(client: client)
            let summary = ArtifactSummary(id: "art_dock", title: "dock.webp", kind: "file", mime: mime,
                                          byteCount: bytes.count, url: nil)
            let reader = ChatDocumentReaderModel(document: .artifact(summary), scope: scope)
            await reader.load()
            if mime == "application/pdf" {
                #expect(reader.reading == .unknown(digest: reader.digest))
            } else {
                #expect(reader.reading == .image(bytes))
            }
        }
    }

    @Test func artifactPresentationHidesRawIDAndOffersADocumentTarget() throws {
        let attachment = try JSONDecoder().decode(UserNotice.Attachment.self,
                                                  from: Data(#"{"artifact_id":"art_review"}"#.utf8))
        let presentation = NoticeAttachmentPresentation(attachment: attachment)
        #expect(presentation.title == "Attachment")
        #expect(!presentation.title.contains("art_review"))
        #expect(presentation.target != nil)
    }

    @Test func shownArtifactUsesServingComputersDescriptionAndOpensInScope() async throws {
        let row = try NoticeTestData.row()
        let home = NoticeTestClient(page: try NoticeTestData.page([]))
        let serving = NoticeTestClient(page: try NoticeTestData.page([row]))
        let store = NoticeStore(computers: [.init(id: "home", client: home), .init(id: "serving", client: serving)])
        await store.refresh()
        let openedNotice = try #require(store.notices.first)
        let scope = try #require(store.attachmentScope(for: openedNotice.id))
        let attachment = try JSONDecoder().decode(UserNotice.Attachment.self,
                                                  from: Data(#"{"artifact_id":"art_test_image"}"#.utf8))
        let presentation = NoticeAttachmentPresentation(attachment: attachment, scope: scope)
        let target = try #require(presentation.target)
        var opened: ChatDocument?
        scope.openDocument = { document, _ in opened = document }
        #expect(presentation.title == "Attachment")
        await serving.enqueue(.artifactGet, .body(try NoticeAttachmentTestData.artifactDescription(
            id: "art_test_image", title: "dock.webp")))
        scope.check([target])
        try #require(await eventually { presentation.title == "dock.webp" })
        #expect(presentation.accessibilityTitle == "dock.webp")
        let titled = try JSONDecoder().decode(UserNotice.Attachment.self,
                                             from: Data(#"{"artifact_id":"art_test_image","title":"Dock preview"}"#.utf8))
        #expect(NoticeAttachmentPresentation(attachment: titled, scope: scope).title == "Dock preview")
        #expect(opened == nil)

        #expect(await presentation.confirmAndOpen(in: scope))
        #expect(opened == .artifact(.init(id: "art_test_image", title: "dock.webp", kind: "file",
                                          mime: "application/octet-stream", byteCount: 42, url: nil)))
        #expect(await home.count(.artifactGet) == 0)
        let requests = await serving.calls.filter { $0.0 == FedOperation.artifactGet.rawValue }
        #expect(requests.compactMap { $0.1["artifact_id"] as? String } == ["art_test_image"])
    }

    @Test func refusalDoesNotOpenOrDiscloseAnArtifactID() async throws {
        let attachment = try JSONDecoder().decode(UserNotice.Attachment.self,
                                                  from: Data(#"{"artifact_id":"art_unknown"}"#.utf8))
        let client = NoticeTestClient(page: Data())
        let scope = ChatLinkScope(client: client)
        let presentation = NoticeAttachmentPresentation(attachment: attachment, scope: scope)
        scope.openDocument = { _, _ in Issue.record("A refused artifact reached the reader") }
        await client.enqueue(.artifactGet, .error(.moduleError(code: "artifact.not_found")))
        #expect(await !presentation.confirmAndOpen(in: scope))
        #expect(await client.count(.artifactGet) == 1)
        #expect(presentation.title == "Attachment")
        #expect(presentation.accessibilityTitle == "Attachment")
        #expect(presentation.openFailure == "The attachment couldn't be opened. It may have moved, or the computer isn't answering.")
    }

    @Test func descriptionWithoutATitleNeverLabelsTheChipWithTheArtifactID() async throws {
        let attachment = try JSONDecoder().decode(UserNotice.Attachment.self,
                                                  from: Data(#"{"artifact_id":"art_untitled","title":"art_untitled"}"#.utf8))
        let client = NoticeTestClient(page: try NoticeAttachmentTestData.artifactDescription(id: "art_untitled", title: nil))
        let scope = ChatLinkScope(client: client)
        let presentation = NoticeAttachmentPresentation(attachment: attachment, scope: scope)
        #expect(await presentation.confirmAndOpen(in: scope))
        #expect(presentation.title == "Attachment")
        #expect(presentation.accessibilityTitle == "Attachment")
    }

    @Test func fileOnServingComputerUsesTheNoticesAgentAndOpensOnlyAfterConfirmation() async throws {
        let client = NoticeTestClient(page: Data())
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "notice-file-scope.\(UUID())")))
        model.notices = NoticeStore(computers: [.init(id: "serving", name: "Studio", client: client)])
        let note = LocatedNotice(id: .init(computer: "serving", noticeID: 1), notice: try NoticeTestData.row())
        let plain = try #require(model.noticeFileScope(for: note))
        #expect(plain.reviewTarget == nil)
        #expect(plain.pageSession == nil)
        let agent = try JSONDecoder().decode(AgentFleetRow.self, from: Data(
            #"{"agentId":"ada","displayName":"Ada","residence":{"harness":"claude","state":"running","session":"here"}}"#.utf8))
        model.noticeAttachmentAgent = { $0.id == note.id ? agent : nil }
        let scope = try #require(model.noticeFileScope(for: note))
        #expect(scope.reviewTarget == ReviewTarget(agentID: "ada", agentName: "Ada"))
        #expect(scope.pageSession == PageSession(harness: "claude", session: "here"))
        #expect(scope.computerName == "Studio")
        let attachment = try JSONDecoder().decode(UserNotice.Attachment.self,
                                                  from: Data(#"{"path":"/workspace/reports/review.html"}"#.utf8))
        let presentation = NoticeAttachmentPresentation(attachment: attachment)
        #expect(presentation.accessibilityTitle == "review.html")
        await client.enqueue(.operatorFileStatus, .body(Data(#"{"entries":[{"status":"exists","size":42}]}"#.utf8)))
        var opened: ChatDocument?
        scope.openDocument = { document, _ in opened = document }
        #expect(await presentation.confirmAndOpen(in: scope))
        #expect(opened == .file(path: "/workspace/reports/review.html", line: nil, size: 42))
        #expect(await client.count(.operatorFileStatus) == 1)
    }

    @Test func notice32BareURLReplaysThroughProductionDecoder() throws {
        let page = try JSONDecoder().decode(NoticePage.self, from: NoticeAttachmentTestData.page32())
        #expect(page.notices.map(\.id) == [32])
        #expect(page.notices.first?.attachments?.count == 1)
        #expect(page.notices.first?.attachments?.first?.kind == .url)
        #expect(page.notices.first?.attachments?.first?.value
                == "https://github.com/example/harbor/actions/runs/10000000002")
    }

    @Test func everyAttachmentFormKeepsItsDestinationTitleAndMime() throws {
        let forms: [(Any, UserNotice.Attachment.Kind, String, String?, String?)] = [
            ("https://example.test/run", .url, "https://example.test/run", nil, nil),
            ("HTTP://example.test/run", .url, "HTTP://example.test/run", nil, nil),
            ("art_bare", .artifactID, "art_bare", nil, nil),
            ("/workspace/result.txt", .path, "/workspace/result.txt", nil, nil),
            ("relative/result.txt", .path, "relative/result.txt", nil, nil),
            (["url": "https://example.test/object", "title": "Run", "mime": "text/html"],
             .url, "https://example.test/object", "Run", "text/html"),
            (["path": "/workspace/report.md", "title": "Report", "mime": "text/markdown"],
             .path, "/workspace/report.md", "Report", "text/markdown"),
            (["artifact_id": "art_object", "title": "Screenshot", "mime": "image/png"],
             .artifactID, "art_object", "Screenshot", "image/png")
        ]
        let base = try #require(JSONSerialization.jsonObject(with: Data(NoticeAttachmentTestData.notice32.utf8)) as? [String: Any])
        let rows = forms.enumerated().map { index, form in
            var row = base
            row["id"] = index + 1
            row["attachments"] = [form.0]
            return row
        }
        let page = try JSONDecoder().decode(NoticePage.self, from: NoticeTestData.bytes(
            ["notices": rows, "mutes": [], "nextCursor": NSNull()]))
        #expect(page.notices.count == forms.count)
        for (row, expected) in zip(page.notices, forms) {
            let attachment = try #require(row.attachments?.first)
            #expect(attachment.kind == expected.1)
            #expect(attachment.value == expected.2)
            #expect(attachment.title == expected.3)
            #expect(attachment.mime == expected.4)
        }
        let roundTrip = try JSONDecoder().decode(NoticePage.self, from: JSONEncoder().encode(page))
        #expect(roundTrip == page)
        let envelope = try NoticeTestData.bytes(["result": ["notices": rows, "mutes": [], "nextCursor": NSNull()]])
        let normalized = try FedManagementClient.decodeReply(body: envelope, method: "notice.list")
        #expect(try JSONDecoder().decode(NoticePage.self, from: normalized) == page)
    }

    @Test func unknownAttachmentEntriesDoNotHideTheNoticeOrOtherAttachments() throws {
        let invalid: [Any] = [42, true, NSNull(), [], [:], ["mime": "image/png"],
                              ["url": "https://example.test", "path": "/file"],
                              ["url": "https://example.test", "artifact_id": "art_x"],
                              ["path": "/file", "artifact_id": "art_x"],
                              ["url": 4], ["path": NSNull()], ["artifact_id": false],
                              ["url": "https://example.test", "title": 3], "", " \n\t ",
                              ["url": ""], ["path": ""], ["artifact_id": ""],
                              ["url": " \n "], ["path": " \t "], ["artifact_id": " \n "]]
        for entry in invalid {
            var raw = try #require(JSONSerialization.jsonObject(with: Data(NoticeAttachmentTestData.notice32.utf8)) as? [String: Any])
            raw["attachments"] = ["https://example.test/kept", entry, ["path": "/kept.txt"]]
            let page = try JSONDecoder().decode(NoticePage.self, from: NoticeTestData.bytes(
                ["notices": [raw], "mutes": [], "nextCursor": NSNull()]))
            #expect(page.notices.map(\.id) == [32])
            #expect(page.notices.first?.attachments?.map(\.value) == ["https://example.test/kept", "/kept.txt"])
        }
    }

    @Test func undecodableRowsKeepGoodRowsMutesAndCursor() throws {
        let first = try NoticeTestData.row(id: 31), last = try NoticeTestData.row(id: 33)
        let mute = NoticeMute(muteId: 7, senderKind: "agent", senderId: "ada", senderName: "Ada", prefix: nil, until: nil)
        var raw = try #require(JSONSerialization.jsonObject(with: NoticeTestData.page([first, last], cursor: "next-good-page", mutes: [mute])) as? [String: Any])
        let rows = try #require(raw["notices"] as? [[String: Any]])
        var bad = rows[0]
        bad["id"] = 32
        bad["title"] = false
        raw["notices"] = [rows[0], bad, NSNull(), "not a row", rows[1]]
        let page = try JSONDecoder().decode(NoticePage.self, from: NoticeTestData.bytes(raw))
        #expect(page.notices == [first, last])
        #expect(page.mutes == [mute])
        #expect(page.nextCursor == "next-good-page")
    }

    @Test func taggedServedAndLegacyStoredFormsReplayThroughProductionDecoder() throws {
        let sample = try NoticeTestData.object("notice-attachments")
        let reply = try NoticeTestData.bytes(#require(sample["reply"]))
        let body = try FedManagementClient.decodeReply(body: reply, method: "notice.list")
        let served = try JSONDecoder().decode(NoticePage.self, from: body)
        #expect(served.notices.count == 1)
        let attachments = try #require(served.notices.first?.attachments)
        #expect(attachments.map(\.kind) == [.url, .artifactID, .path, .url, .path, .artifactID])
        #expect(attachments.map(\.value) == ["https://example.com/ci-fixture/actions/runs/1", "art_0000006789abcdef",
                                            "/Users/example/Work/report.md", "https://example.com/page",
                                            "/Users/example/Work/notes.md", "art_0000009876543210"])
        #expect(attachments.map(\.title) == [nil, nil, nil, "Page", "Notes", nil])
        #expect(attachments.map(\.mime) == [nil, nil, nil, "text/html", nil, nil])

        var legacy = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        var rows = try #require(legacy["notices"] as? [[String: Any]])
        rows[0]["attachments"] = try #require(sample["stored_attachments"])
        legacy["notices"] = rows
        let stored = try JSONDecoder().decode(NoticePage.self, from: NoticeTestData.bytes(legacy))
        #expect(stored == served)
    }

    @Test func malformedPageShapesStillFailTheRead() {
        for json in ["[]", "{}", #"{"notices":{},"mutes":[]}"#,
                     #"{"notices":[],"mutes":null}"#, #"{"notices":[],"mutes":[],"nextCursor":4}"#] {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(NoticePage.self, from: Data(json.utf8)) }
        }
    }

    @Test func failedReadsUseDisplayNamesKeepLastRowsAndClearIndependently() async throws {
        let mute = NoticeMute(muteId: 7, senderKind: "agent", senderId: "ada", senderName: "Ada", prefix: nil, until: nil)
        let row = try NoticeTestData.row()
        let good = try NoticeTestData.page([row], cursor: "held-cursor", mutes: [mute])
        let home = NoticeTestClient(page: good), away = NoticeTestClient(page: try NoticeTestData.page([]))
        let store = NoticeStore(computers: [.init(id: "key-home", name: "home-mac", client: home),
                                          .init(id: "key-away", name: "Studio", client: away)])
        await store.refresh()
        await home.enqueue(.noticeList, .error(.moduleError(code: "internal.secret_error")))
        await away.enqueue(.noticeList, .body(Data("[]".utf8)))
        await store.refresh()
        #expect(store.notices.map(\.notice) == [row])
        #expect(store.mutes.map(\.mute) == [mute])
        #expect(store.hasMore)
        #expect(store.failedReads == ["key-home", "key-away"])
        #expect(store.readFailureSentences == ["Couldn't read notices from home-mac. Trying again.",
                                               "Couldn't read notices from Studio. Trying again."])
        #expect(!store.showsEmptyNotices)
        await away.enqueue(.noticeList, .error(.moduleError(code: "still_failed")))
        await store.refresh()
        #expect(store.failedReads == ["key-away"])
        #expect(store.readFailureSentences == ["Couldn't read notices from Studio. Trying again."])
        await store.refresh()
        #expect(store.failedReads.isEmpty)
        #expect(store.readFailureSentences.isEmpty)
    }

    /// The bell already says that the pairing ended. "Trying again" beside it would be wrong.
    @Test func aComputerThatEndedItsPairingIsNotCalledUnread() async throws {
        let home = NoticeTestClient(page: try NoticeTestData.page([])), away = NoticeTestClient(page: try NoticeTestData.page([]))
        var ended: Set<String> = []
        let store = NoticeStore(computers: [.init(id: "key-home", name: "home-mac", client: home),
                                          .init(id: "key-away", name: "Studio", client: away)], hasEndedPairing: { ended.contains($0) })
        await away.enqueue(.noticeList, .error(.moduleError(code: "revoked")))
        await store.refresh()
        #expect(store.readFailureSentences == ["Couldn't read notices from Studio. Trying again."] && !store.showsEmptyNotices)
        ended = ["key-away"]
        #expect(store.readFailureSentences.isEmpty && store.showsEmptyNotices)
    }

    /// The card of a computer that doesn't answer says enough. The line would only repeat it, and bring back what the person put away.
    @Test func aSilentComputersCardSpeaksForItsNoticesToo() async throws {
        let client = NoticeTestClient(page: try NoticeTestData.page([]))
        let store = NoticeStore(computers: [.init(id: "key-home", name: "home-mac", client: client)])
        await client.enqueue(.noticeList, .error(.moduleError(code: "decode_failed")))
        await store.refresh()
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "notice-card.\(UUID())")))
        model.notices = store
        func problem(_ kind: ComputerProblem.Kind) -> ComputerProblem {
            ComputerProblem(computerKey: "key-home", computerName: "home-mac", kind: kind, since: Date(timeIntervalSince1970: 0))
        }
        #expect(model.noticeReadFailures == ["Couldn't read notices from home-mac. Trying again."])
        // It answers, but its questions can't be read. That says nothing of its notices.
        model.update(problems: [problem(.asksUnread)])
        #expect(!model.noticeReadFailures.isEmpty)
        model.update(problems: [problem(.notAnswering)])
        #expect(model.noticeReadFailures.isEmpty && model.hasAnything)
        model.hideUntilBack("key-home")
        #expect(model.noticeReadFailures.isEmpty && !model.hasAnything)
    }

    @Test func firstFailedReadIsNotAnEmptyListAndDoesNotChangeTheFleetCount() async throws {
        let client = NoticeTestClient(page: try NoticeTestData.page([]))
        let store = NoticeStore(computers: [.init(id: "key-home", name: "home-mac", client: client)])
        await client.enqueue(.noticeList, .error(.moduleError(code: "decode_failed")))
        await store.refresh()
        #expect(store.notices.isEmpty)
        #expect(!store.showsEmptyNotices)
        #expect(store.readFailureSentences == ["Couldn't read notices from home-mac. Trying again."])
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "notice-read-failure.\(UUID())")))
        model.notices = store
        #expect(model.hasAnything)
        model.unreadNoticeCount = 1
        #expect(model.count(for: .notices) == 1)
        #expect(model.badgeCount == 1)
        await store.refresh()
        #expect(store.showsEmptyNotices)
        #expect(store.readFailureSentences.isEmpty)
        #expect(model.count(for: .notices) == 1)
    }

    @Test func cursorRestartIsQuietButFailedRestartAndAppendKeepRows() async throws {
        let page = try NoticeTestData.page([NoticeTestData.row()], cursor: "next")
        let client = NoticeTestClient(page: page)
        let store = NoticeStore(computers: [.init(id: "key-home", name: "home-mac", client: client)])
        await store.refresh()
        await client.enqueue(.noticeList, .error(.moduleError(code: "notice.cursor_invalid")))
        await store.loadMore()
        #expect(store.failedReads.isEmpty)
        await client.enqueue(.noticeList, .error(.moduleError(code: "failed_append")))
        await store.loadMore()
        #expect(store.notices.count == 1)
        #expect(store.hasMore)
        #expect(store.failedReads == ["key-home"])
        await client.enqueue(.noticeList, .error(.moduleError(code: "notice.cursor_invalid")))
        await client.enqueue(.noticeList, .error(.moduleError(code: "notice.cursor_invalid")))
        await store.loadMore()
        #expect(store.notices.count == 1)
        #expect(store.failedReads == ["key-home"])
        #expect(await client.count(.noticeList) == 6)
    }

    @Test func attachmentPresentationUsesReadableLabelsAndKeepsURLBehavior() throws {
        for (json, title, opens) in [
            (#"{"url":"https://example.test/run","title":"Build run"}"#, "Build run", true),
            (#"{"url":"https://example.test/run"}"#, "example.test", true),
            (#"{"url":"ftp://example.test/run"}"#, "example.test", false),
            (#"{"path":"/workspace/file.md","title":"Report"}"#, "Report", true),
            (#"{"artifact_id":"art_image","title":"Screenshot"}"#, "Screenshot", true),
            (#"{"path":"relative/file.md"}"#, "file.md", true),
            (#"{"path":"/workspace/file.md","title":"/workspace/file.md"}"#, "file.md", true),
            (#"{"artifact_id":"art_image"}"#, "Attachment", true)
        ] {
            let attachment = try JSONDecoder().decode(UserNotice.Attachment.self, from: Data(json.utf8))
            let presentation = NoticeAttachmentPresentation(attachment: attachment)
            #expect(presentation.title == title)
            if attachment.kind != .url { #expect(presentation.accessibilityTitle == title) }
            #expect((presentation.target != nil) == opens)
        }
    }
}
