import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ChatLevelStoreTests {
    @Test func startingLevelUsesOnlyTheCurrentProfileValue() throws {
        try ChatLevelTestSupport.withDefaults { defaults in
            let table = try ChatLevelTestSupport.table()
            let store = ChatLevelStore(defaults: defaults, table: table)
            let cases: [(Int?, String)] = [
                (nil, "conversation"), (1, "conversation"), (2, "activity"), (3, "everything"),
                (Int.min, "conversation"), (0, "conversation"), (4, "conversation"), (Int.max, "conversation")
            ]
            for (savviness, expected) in cases {
                #expect(store.level(for: "agent", computerSavviness: savviness) == expected)
                #expect(store.level(for: nil, computerSavviness: savviness) == expected)
            }
            #expect(store.level(for: "agent", computerSavviness: 3) == "everything")
            let reopened = ChatLevelStore(defaults: defaults, table: table)
            #expect(reopened.level(for: "agent", computerSavviness: nil) == "conversation")
        }
    }

    @Test func pickingTheShownLevelStopsFollowingOnlyForThatAgent() throws {
        try ChatLevelTestSupport.withDefaults { defaults in
            let table = try ChatLevelTestSupport.table()
            let store = ChatLevelStore(defaults: defaults, table: table)
            #expect(store.level(for: "A", computerSavviness: nil) == "conversation")
            store.pick("conversation", for: "A")

            #expect(store.level(for: "A", computerSavviness: 2) == "conversation")
            #expect(store.level(for: "B", computerSavviness: 2) == "activity")
            #expect(store.level(for: "A", computerSavviness: 3) == "conversation")
            #expect(store.level(for: "B", computerSavviness: 3) == "everything")
            store.pick("work", for: "C")

            let reopened = ChatLevelStore(defaults: defaults, table: table)
            #expect(reopened.level(for: "A", computerSavviness: 3) == "conversation")
            #expect(reopened.level(for: "B", computerSavviness: 1) == "conversation")
            #expect(reopened.level(for: "B", computerSavviness: 3) == "everything")
            #expect(reopened.level(for: "C", computerSavviness: nil) == "work")
        }
    }

    @Test func widthIsPerAgentAndDoesNotPickALevel() throws {
        try ChatLevelTestSupport.withDefaults { defaults in
            let table = try ChatLevelTestSupport.table()
            let store = ChatLevelStore(defaults: defaults, table: table)
            store.setWidth("wide", for: "A")
            #expect(store.level(for: "A", computerSavviness: 3) == "everything")
            #expect(store.level(for: "A", computerSavviness: 2) == "activity")
            store.pick("work", for: "A")

            let reopened = ChatLevelStore(defaults: defaults, table: table)
            #expect(reopened.width(for: "A") == "wide")
            #expect(reopened.width(for: "B") == "comfortable")
            #expect(reopened.width(for: nil) == "comfortable")
            reopened.setWidth("comfortable", for: "A")

            let afterDefaultWidth = ChatLevelStore(defaults: defaults, table: table)
            #expect(afterDefaultWidth.width(for: "A") == "comfortable")
            #expect(afterDefaultWidth.level(for: "A", computerSavviness: 3) == "work")
        }
    }
}
