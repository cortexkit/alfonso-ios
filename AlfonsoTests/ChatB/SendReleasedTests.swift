import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct SendReleasedTests {
    @Test(arguments: [("01-send-released", Int64(1_795_394_242_735)), ("02-send-released-no-time", nil)] as [(String, Int64?)])
    func rendersReleasedChatAt402PointsInLightAndDark(sample: String, deletedAt: Int64?) async throws {
        let rig = SendingRig(), operation = "session.enqueue_user_message"
        let url = TestFolders.fixtures.appendingPathComponent("phone-reader-send-released-v1/\(sample).json")
        rig.studio.answers(operation, try RecordedSendAnswer.decode(Data(contentsOf: url)))
        rig.studio.comes()
        let letter = SendingRig.letter("Is the release ready?")
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually { rig.driver.message(letter.id)?.hasStopped == true })
        let stopped = try #require(rig.driver.message(letter.id))
        guard case .stopped(why: .released(let receivedTime), _, _) = stopped.state else {
            Issue.record("The recording did not reach the released-chat card")
            return
        }
        #expect(receivedTime == deletedAt)
        let trouble = try #require(stopped.trouble())
        var record = SentMessage(id: letter.id, text: letter.text)
        record.standing = .init(trouble: trouble)
        let chat = AlfonChatViewController(agentLabel: "Ada", session: "ses_1", client: rig.studio, harness: "opencode2",
                                          levelWiring: .fixture(), store: SentMessageStore(directory: rig.folder.appendingPathComponent("looks")),
                                          outbox: rig.driver)
        let entry = AlfonChatEntry.sent(record)
        let folder = try TestRenders.folder("send-released")
        let width: CGFloat = 402
        let height = TranscriptRowView.height(entry: entry, width: width)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let card = SendProblemCard(trouble: trouble, actions: chat.cardActions(for: record, trouble))
            let host = SendProblemCardHost(card: card)
            host.overrideUserInterfaceStyle = style
            let size = card.measuredSize(category: .large)
            let canvas = UIView(frame: CGRect(x: 0, y: 0, width: width, height: height + size.height + 32))
            canvas.backgroundColor = AgentPagePalette.UIColors.paper
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 12, width: width, height: height))
            row.render(entry: entry) { _ in }
            canvas.addSubview(row)
            host.view.frame = CGRect(origin: CGPoint(x: (width - size.width) / 2, y: height + 20), size: size)
            host.view.backgroundColor = .secondarySystemBackground
            host.view.layer.cornerRadius = 16
            host.view.clipsToBounds = true
            canvas.addSubview(host.view)
            let image = ComponentSnapshots.render(canvas, style: style, margin: 0, scale: 3)
            #expect(image.size.width == width)
            #expect(UIKitComparison.visibleTexts(in: card).contains(trouble.text))
            let file = "\(sample)-\(style == .light ? "light" : "dark").png"
            let data = try #require(image.pngData())
            if let folder { try data.write(to: folder.appendingPathComponent(file)) }
        }
    }
}
