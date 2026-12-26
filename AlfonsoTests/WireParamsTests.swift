import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// What the app puts on the wire, and what it refuses to.
///
/// These behaviours were previously pinned by the desktop app's adapter, which
/// this client reimplements. That app is gone, so its tests went with it — and a
/// reimplementation whose original held the specification is exactly the code
/// that quietly loses one.
struct WireParamsTests {

    @Test func fleetIdentitySendsOnlyItsProcessLocalValidator() throws {
        let requests: [[String: any Sendable]] = [[:], ["token": "opaque"]]
        for request in requests {
            let converted = try FedManagementClient.wireParams(request, harness: "ck-app",
                sessionID: "ses_test", callerDirectory: "/tmp/project",
                method: FedOperation.agentFleetIdentity.rawValue)
            #expect(converted["harness"] == nil)
            #expect(converted["sessionId"] == nil)
            #expect(converted["session"] == nil)
            #expect(converted["callerDirectory"] == nil)
            #expect(converted["token"] == (request.isEmpty ? nil : .string("opaque")))
        }
    }

    @Test func avatarReadSendsOnlyAgentIDsWithoutCallerContext() throws {
        let converted = try FedManagementClient.wireParams(
            ["agentIds": ["agent-one", "agent-two"]], harness: "ck-app",
            sessionID: "ses_test", callerDirectory: "/tmp/project",
            method: FedOperation.agentAvatarRead.rawValue)
        #expect(try converted == FedJSONObject.snapshot(["agentIds": ["agent-one", "agent-two"]]))
        #expect(converted["harness"] == nil)
        #expect(converted["sessionId"] == nil)
        #expect(converted["session"] == nil)
        #expect(converted["callerDirectory"] == nil)
    }

    /// The chat's watch refuses unknown fields, so its body is exactly what was
    /// asked, with none of this device's identity added.
    @Test func theChatsWatchSendsExactlyItsSessionAndHarness() throws {
        let converted = try FedManagementClient.wireParams(
            ["session": "ses_agent", "harness": "opencode"], harness: "ck-app",
            sessionID: "ckios-test", callerDirectory: "/tmp/project",
            method: FedOperation.sessionChatWatch.rawValue)
        #expect(try converted == FedJSONObject.snapshot(["session": "ses_agent", "harness": "opencode"]))
    }

    private func params(_ params: [String: any Sendable]) throws -> FedJSONObject {
        try FedManagementClient.wireParams(
            params,
            harness: "ck-app",
            sessionID: "ses_test",
            callerDirectory: "/tmp/project")
    }

    /// This device's identity is added when the caller does not supply it.
    @Test func identityFieldsAreAddedWhenAbsent() throws {
        let converted = try params(["requestID": "ask_1"])

        #expect(converted["harness"] == .string("ck-app"))
        #expect(converted["sessionId"] == .string("ses_test"))
        #expect(converted["session"] == .string("ses_test"))
        #expect(converted["callerDirectory"] == .string("/tmp/project"))
        #expect(converted["requestID"] == .string("ask_1"))
    }

    /// A caller's own value for an identity field survives.
    ///
    /// Operations can use these fields to name a target session. Overwriting
    /// them would silently redirect those reads to the phone's session.
    @Test func aCallerSuppliedIdentityFieldIsNotOverwritten() throws {
        let converted = try params(["session": "ses_other_agent", "harness": "opencode"])

        #expect(converted["session"] == .string("ses_other_agent"),
                "the caller's target session must reach the wire unchanged")
        #expect(converted["harness"] == .string("opencode"))
        // The ones the caller did not name are still filled in.
        #expect(converted["sessionId"] == .string("ses_test"))
    }

    /// A negative integer is refused rather than emitted.
    ///
    /// The fed wire format carries unsigned integers, so a negative value has no
    /// representation. Sending one would be refused at the far end, where the
    /// error describes a wire fault rather than the parameter that caused it.
    @Test func aNegativeIntegerIsRefused() {
        #expect(throws: FedJSONError.negativeInteger) {
            try params(["sinceSeq": -1])
        }
    }

    /// Non-finite numbers are refused: JSON has no spelling for them, so they
    /// cannot survive the trip in any form.
    @Test func nonFiniteNumbersAreRefused() {
        #expect(throws: FedJSONError.nonFiniteNumber) {
            try params(["ratio": Double.infinity])
        }
        #expect(throws: FedJSONError.nonFiniteNumber) {
            try params(["ratio": Double.nan])
        }
    }

    /// Nesting deeper than the wire format allows is refused locally.
    ///
    /// The transport caps nesting at `FedJSONValue.maximumNestingDepth`, which
    /// is 128 levels, so a deeper value can never be encoded — refusing it here
    /// costs nothing and reports the real reason instead of a transport error.
    ///
    /// Built as nested dictionaries of a Sendable element type so the graph is
    /// deep without needing a cast: what is under test is the depth, not how the
    /// value was assembled.
    @Test func excessiveNestingIsRefused() {
        var deep: [String: any Sendable] = ["leaf": "end"]
        for _ in 0..<128 { deep = ["next": deep] }

        #expect(throws: (any Error).self) {
            try params(["graph": deep])
        }
    }

    /// An ordinary graph converts intact, so the checks above are refusing
    /// specific invalid values rather than everything.
    @Test func aValidGraphConvertsIntact() throws {
        let nested: [String: any Sendable] = ["flag": true, "items": ["a", "b"]]
        let converted = try params([
            "roomId": "rm_1",
            "sinceSeq": 42,
            "limit": 500,
            "nested": nested,
        ])

        #expect(converted["roomId"] == .string("rm_1"))
        #expect(converted["sinceSeq"] == .integer(42))
        #expect(converted["limit"] == .integer(500))
        #expect(converted["nested"] != nil)
    }
}

/// The conversion must happen BEFORE the wire call.
///
/// Every test above passes against a client that converts after sending: the
/// conversion would still reject the same graphs, and still throw, having
/// already emitted the call it was meant to prevent. Ordering is the whole
/// behaviour, and it lives inside an actor method needing a live session, so no
/// unit test can drive it. This reads the source, and asserts it found the real
/// file so it cannot pass by examining nothing.
struct WireParamsOrderingTests {

    /// Two paths reach the wire. The management call converts in `call` and
    /// sends from `callPrepared`, which takes only converted params. The upload
    /// call converts with `wireParams` too, before its own send in the same
    /// function; upload operations carry no caller identity, so for them
    /// `wireParams` only converts.
    @Test func paramsAreConvertedBeforeTheCallIsMade() throws {
        let source = try clientSource()
        let conversion = try #require(source.range(of: "fedParams = try Self.wireParams("))
        let prepared = try #require(source.range(of: "private func callPrepared("))
        let call = try #require(source.range(of: "try await client.callManagement(", range: prepared.upperBound..<source.endIndex))
        #expect(conversion.lowerBound < call.lowerBound, """
            the params are converted after the call is made, so an invalid graph \
            would be emitted and only then refused
            """)

        let upload = try #require(source.range(of: "func uploadCall(method: String, params: [String: any Sendable], payload: Data?, module: String"))
        let uploadConversion = try #require(source.range(of: "let fields = try Self.wireParams(params,", range: upload.upperBound..<source.endIndex))
        let uploadSend = try #require(source.range(of: "try await Self.callUploadWrite(", range: upload.upperBound..<source.endIndex))
        #expect(uploadConversion.lowerBound < uploadSend.lowerBound,
                "the upload call sends before converting its params")
    }

    /// The call site must use the checked conversion rather than bypassing it.
    @Test func theCallUsesTheConvertedParams() throws {
        let source = try clientSource()
        #expect(source.contains("params: fedParams"),
                "callManagement must be handed the converted params")
    }

    @Test func theScanReachesTheClientSource() throws {
        let source = try clientSource()
        #expect(source.count > 5_000, "expected the client source, read \(source.count) characters")
        #expect(source.contains("actor FedManagementClient"))
        #expect(source.contains("static func wireParams("))
    }

    private func clientSource() throws -> String {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift")
        return try String(contentsOf: path, encoding: .utf8)
    }
}


/// What the numbers this app sends look like on the wire.
///
/// These pin an SDK behaviour rather than app logic, which is unusual and
/// deliberate. The encoder once turned every numeric 0 and 1 into a JSON
/// boolean, because its "is this a Bool" test ran before its "is this a number"
/// test and Foundation bridges NSNumber(0) to Bool. The daemon then refused the
/// call as malformed, and four further layers converted that refusal into a
/// blank screen — so the app was the place the damage showed and nowhere in the
/// app could see it.
///
/// The app cannot prevent that defect. It can refuse to ship without noticing
/// it: these assert the encoding the app depends on, so a regression surfaces
/// here rather than as a room that will not open.
struct WireNumberEncodingTests {

    private func params(_ params: [String: any Sendable]) throws -> FedJSONObject {
        try FedManagementClient.wireParams(
            params,
            harness: "ck-app",
            sessionID: "ses_test",
            callerDirectory: "/tmp/project")
    }

    /// Zero and one survive as integers, in every width the app might use.
    ///
    /// Zero and one are the whole bug: 2 and above were never affected, so a
    /// test using ordinary values passes against the defect.
    @Test func zeroAndOneStayIntegers() throws {
        let converted = try params([
            "uint64Zero": UInt64(0), "uint64One": UInt64(1),
            "intZero": Int(0), "intOne": Int(1),
            "int64Zero": Int64(0), "uintZero": UInt(0),
        ])

        #expect(converted["uint64Zero"] == .integer(0), """
            0 reached the wire as \(String(describing: converted["uint64Zero"])); \
            a daemon expecting an integer refuses the call as malformed
            """)
        #expect(converted["uint64One"] == .integer(1))
        #expect(converted["intZero"] == .integer(0))
        #expect(converted["intOne"] == .integer(1))
        #expect(converted["int64Zero"] == .integer(0))
        #expect(converted["uintZero"] == .integer(0))
    }

    /// Real booleans still encode as booleans.
    ///
    /// This half is what makes the half above safe. The naive repair — drop the
    /// Bool handling so numbers cannot be captured by it — sends every flag as
    /// 1 or 0 and breaks the opposite direction just as quietly.
    @Test func actualBooleansAreStillBooleans() throws {
        let converted = try params(["yes": true, "no": false])

        #expect(converted["yes"] == .boolean(true))
        #expect(converted["no"] == .boolean(false))
    }

    /// The room read's first call is the one that carries a zero.
    ///
    /// `sinceSeq` is 0 only when opening a room; every later poll sends a real
    /// sequence. That is why the defect read as "opening a room never works"
    /// rather than "numbers are broken", and why this case is worth pinning by
    /// name rather than trusting the general check above.
    @Test func theFirstRoomReadSendsAnIntegerCursor() throws {
        let converted = try params(["roomId": "rm_1", "sinceSeq": UInt64(0), "limit": 500])

        #expect(converted["sinceSeq"] == .integer(0), """
            the opening read's cursor reached the wire as \
            \(String(describing: converted["sinceSeq"])) rather than 0
            """)
        #expect(converted["limit"] == .integer(500))
    }
}
