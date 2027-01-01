import Foundation
@testable import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The computers that another device added, as the bell keeps them.
@MainActor
struct AddedComputersTests {
    private static let account = "01K00000000000000000000013"
    private static let ownDevice = String(repeating: "c", count: 64)

    private let folder = FileManager.default.temporaryDirectory.appending(path: "added-computers-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var file: URL { folder.appending(path: "added.json") }

    private func computer(_ id: String, name: String = "Juniper studio", account: String = account) -> AddedComputer {
        .init(id: id, account: account, device: String(repeating: "b", count: 64), name: name, allowedOn: "Test approver")
    }

    private func write(_ computers: [AddedComputer]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(computers).write(to: file)
    }

    @Test func theBellHasThoseOfThisAccountUntilTheyArePutAway() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write([computer("2"), computer("1", name: "Den"), computer("0", account: "01K00000000000000000000099")])
        let added = AddedComputers(file: file, account: { Self.account })
        #expect(added.all.map(\.id) == ["2", "1"])
        added.putAway("2")
        #expect(added.all.map(\.name) == ["Den"])
        // After a restart, too.
        #expect(AddedComputers(file: file, account: { Self.account }).all.map(\.id) == ["1"])
        added.forget()
        #expect(added.all.isEmpty && !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    /// Before the phone's first unlock nothing can be read. A notice must then fail, so that the account sends it again, and must not
    /// replace what is there.
    @Test func aFileThatCantBeOpenedIsNotReplaced() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // A folder in its place can't be read as a file.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let inbox = AddedComputerInbox(file: file, changed: {})
        #expect(throws: (any Error).self) { try inbox.accept(Self.notice(state: "ready"), ownDevice: Self.ownDevice) }
    }

    @Test func aNoticeIsWrittenBeforeItCounts() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let inbox = AddedComputerInbox(file: file, changed: {})
        try inbox.accept(Self.notice(state: "ready"), ownDevice: Self.ownDevice)
        #expect(inbox.load().map(\.name) == ["Juniper studio"] && inbox.load().map(\.allowedOn) == ["Test approver"])
        // The same computer again, and then it's taken back.
        try inbox.accept(Self.notice(state: "waiting"), ownDevice: Self.ownDevice)
        #expect(inbox.load().count == 1)
        inbox.setWanted(true, try #require(inbox.load().first).id)
        try inbox.accept(Self.notice(state: "ready"), ownDevice: Self.ownDevice)
        #expect(inbox.load().map(\.isWantedBack) == [true], "a repeated notice doesn't take the person's press away")
        try inbox.accept(Self.notice(state: "cancelled"), ownDevice: Self.ownDevice)
        #expect(inbox.load().isEmpty)
        // What was allowed on this phone is no news here.
        try inbox.accept(Self.notice(state: "ready"), ownDevice: Self.approver)
        #expect(inbox.load().isEmpty)
    }

    private static let approver = "85f53b974e61002e7c09272192d91f085c507c42c8b180ec140067382178a773"

    /// As the account service sends it (its recording `add-computer-v1/notices.json`), with another state.
    private static func notice(state: String) throws -> FedComputerAddedNotice {
        try FedComputerAddedNotice(RdvJSONValue.parseObject(Data(#"""
            {"type":"computer_added","notice_id":"01MB6NA8FZG4V3F84K2QT4VSHJ","add":{"account":"\#(account)","approved_at_ms":"1798741238270","approved_by":{"device_id":"\#(approver)","name":"Test approver"},"device_id":"b1d15b513029951e811115ffe62a614706554fb610b8295e889bc3bebdf4370e","name":"Juniper studio","network":"same","platform":"macos","request_id":"01MB6NA8F0JGDWG8GGF6YQTHJ5","state":"\#(state)","works_at_ms":"1798741238270"},"server_seq":"1"}
            """#.utf8)))
    }
}
