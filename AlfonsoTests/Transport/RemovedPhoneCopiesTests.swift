import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The computers can go on answering a phone for a while after it was removed
/// from the account, and an open page reads on. Nothing of that may reach the
/// disk again.
@MainActor struct RemovedPhoneCopiesTests {
    @Test func aRemovedPhoneKeepsNoCopiesUntilItSignsInAgain() async throws {
        try await withTemporaryFolder { folder in
            let stores = AppStores(temporaryFolder: folder)
            try DeviceTokenStore(in: stores).store(Self.token(id: "first"))
            try await keepSomethingOfEachKind(in: stores)
            for row in StorageRow.copies { #expect(await stores.storage.bytes(for: row) > 0, "\(row)") }
            #expect(await WatchTestSupport.eventually { FileManager.default.fileExists(atPath: stores.places.toolDesigns.path) })

            await stores.tokenRenewal.phoneWasRemoved()
            #expect(stores.accountDeletionGate.reason == .removedHere)
            try await stores.forgetAccount()
            for row in StorageRow.copies { #expect(await stores.storage.bytes(for: row) == 0, "\(row)") }

            try await keepSomethingOfEachKind(in: stores)
            for row in StorageRow.copies { #expect(await stores.storage.bytes(for: row) == 0, "\(row)") }
            #expect(!FileManager.default.fileExists(atPath: stores.places.toolDesigns.path))

            stores.accountDeletionGate.finishSigningOut()
            try DeviceTokenStore(in: stores).store(Self.token(id: "second"))
            try await keepSomethingOfEachKind(in: stores)
            for row in StorageRow.copies { #expect(await stores.storage.bytes(for: row) > 0, "\(row)") }
        }
    }

    private func keepSomethingOfEachKind(in stores: AppStores) async throws {
        await stores.chatCopies.write(Data("a chat".utf8), for: .init(computer: "studio", harness: "broca", session: "one"))
        stores.toolDesigns.keep(try ToolRowSamples.cache())
        await stores.sentPhotos.keep(Data("a photo".utf8), message: "message", index: 0)
        let picture = TranscriptAttachmentThumbnail(
            bytes: try ReaderMediaSamples.originalPNG(), mime: "image/png", width: 2, height: 2)
        await stores.thumbnails.keep(picture, sha256: String(repeating: "a", count: 64))
        stores.rooms.saveList(.init(rows: []))
        stores.boards.save(Data(#"{"board":{"title":"Today"}}"#.utf8), agentID: "agent")
        // The tool designs are written a second later.
        try await Task.sleep(for: .milliseconds(1_300))
    }

    private static func token(id: String) throws -> String {
        let claims = try JSONSerialization.data(withJSONObject: [
            "account_id": "01ARZ3NDEKTSV4RRFFQ69G5FAV", "token_id": id, "token_version": "1",
            "x25519_pubkey_hex": String(repeating: "ab", count: 32), "expires_at_ms": "1900000000000",
        ])
        let body = claims.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return body + ".bWFj"
    }
}
