import LocalAuthentication
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized) struct VaultAccessCardTests {
    private typealias Samples = VaultAccessSamples
    private typealias Copy = VaultAccessCardPresentation
    private static var approveLabel: String { "Verify it’s you to approve" }

    enum Screen: String, CaseIterable {
        case four = "enroll-four", zero = "enroll-zero", module = "grant-module", unusual = "grant-unusual"
        case approved, lost, changed, expired, unreadable

        var fixture: String {
            let name = switch self {
            case .zero: "enroll-zero-grants"
            case .module: "grant-with-computer"
            case .unusual: "grant-unusual-strings"
            default: "enroll-four-grants"
            }
            return name + "-get-reply"
        }
    }

    @Test(arguments: Screen.allCases) func recordedCardWordsAndReadingOrder(_ state: Screen) async throws {
        let client = Samples.client()
        let now = state == .expired ? Samples.now.addingTimeInterval(3_600) : Samples.now
        let store = Samples.store([client], clock: { now })
        let record = try Self.record(for: state)
        switch state {
        case .approved:
            await client.vault.script(.accessApprove, .body(try Samples.approvalText("approve_enroll_four_grants")))
            var raw = try Samples.rawCard(state.fixture)
            raw["state"] = "answered"
            raw["answeredChoiceId"] = "allow"
            let reply = try JSONSerialization.data(withJSONObject: ["ok": true, "elicitation": raw])
            await client.vault.script(.consentAnswer, .body(String(decoding: reply, as: UTF8.self)))
            #expect(await store.approveVaultAccess(record, reason: Samples.reason) == .approved)
        case .lost:
            await client.vault.script(.accessApprove, .lost)
            #expect(await store.approveVaultAccess(record, reason: Samples.reason) == .couldNotConfirm())
        case .changed:
            await client.vault.script(.accessApprove, .refusal("statement_changed", "permanent"))
        default: break
        }

        let faceID = DeviceOwnerCheck.Cache(makeContext: { VaultAccessFaceIDContext() })
        try await DeviceOwnerCheck.$testCache.withValue(faceID) {
            try await withCard(record, store: store, now: now) { host in
                if state == .changed {
                    _ = try #require(host.button(Self.approveLabel)).accessibilityActivate()
                    try await waitFor { host.labels.last == Self.changed }
                }
                let expected = Self.words(for: state)
                #expect(host.labels == expected)
                #expect(host.decisions == expected.filter { [Self.approveLabel, "Decline", "Check again"].contains($0) })
                #expect(host.button("Close")?.accessibilityTraits.contains(.button) == true)
                try host.render(named: "\(state.rawValue)-light")
            }
            if state == .four {
                try await withCard(record, store: store, now: now, style: .dark) { host in
                    try host.render(named: "enroll-four-dark")
                }
                try await withCard(record, store: store, now: now, category: .accessibilityExtraExtraExtraLarge) { host in
                    #expect(host.labels == Self.words(for: .four))
                    let card = try #require(host.card)
                    #expect(card.contentSize.height <= card.bounds.height, "The full-height accessibility render must include the actions")
                    let computer = try #require(host.elements.first { $0.accessibilityLabel == "On home-mac" } as? UIView)
                    let glyph = try #require(computer.superview?.subviews.first { $0 is AskPageFixedView })
                    #expect(glyph.frame.maxX < computer.frame.minX)
                    try host.render(named: "enroll-four-axxxl")
                }
            }
        }
    }

    private static let changed = "Something changed on the computer since this card was made. Start it again where you began it."

    private static func words(for state: Screen) -> [String] {
        let chrome = ["Approval needed", "Close"]
        let time = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: 4_000_003_600))
        let expiry = String(format: "Open until %02d:%02d", time.hour ?? -1, time.minute ?? -1)
        let onComputer = "On home-mac"
        let grants = ["It will be able to:", "Read apikey:openai", "See that apikey:anthropic exists, without reading it",
                      "Read every secret in llm-provider", "See the secrets in web-search, without reading them"]
        let header = ["Add the plugin “Four Grants Plugin”?", "Its name on home-mac: sample-four-grants",
                      "It asked for the name sample-four.", onComputer]
        let actions = [Self.approveLabel, "Decline"]
        let body: [String] = switch state {
        case .four: header + [expiry] + grants + actions
        case .zero: ["Add the plugin sample-zero?", "Its name on home-mac: sample-zero", onComputer, expiry,
                     "It asks for no access. You can give it access later."] + actions
        case .module: ["Give the module sample-module more access?", onComputer, expiry,
                       "It will be able to:", "Read apikey:openai"] + actions
        case .unusual: ["Give the module módulo.ñ/β:1 (test) more access?", onComputer, expiry, "It will be able to:",
                        "See that apikey:café-☕/über.prod exists, without reading it"] + actions
        case .approved: header + ["OUTCOME", "Approved. The plugin can sign in now."] + grants
        case .lost: header + [expiry] + grants + ["Couldn't confirm the approval.", "Check again"]
        case .changed: header + grants + [changed]
        case .expired: header + grants + ["This request has expired. Start it again where you began it.", "Decline"]
        case .unreadable: ["This request can't be read here, so it can't be approved.", "Decline"]
        }
        return chrome + body
    }

    private static func record(for screen: Screen) throws -> ElicitationRecord {
        try ElicitationRecord(wire: rawCard(for: screen))
    }

    private static func rawCard(for screen: Screen) throws -> [String: Any] {
        var raw = try Samples.rawCard(screen.fixture)
        if screen == .unreadable {
            let sample = try Samples.sample("decoder-only", folder: Samples.vaultFolder)
            raw["vaultAccess"] = ["statement_b64url": try #require(sample["statement_b64url"] as? String)]
        }
        return raw
    }

    @Test func approveAppearsOnlyAfterTheVaultHomeIsProven() async throws {
        let record = try Self.record(for: .zero)
        let client = Samples.client()
        let store = Samples.store([client])
        let homeReply = SecretTestGate()
        await client.vault.hold(.secretHome, on: homeReply)
        do {
            try await withCard(record, store: store, onPresented: { host in
                await homeReply.waitUntilEntered()
                #expect(host.decisions == ["Decline"])
                await homeReply.release()
            }) { host in
                #expect(host.decisions == [Self.approveLabel, "Decline"])
            }
        } catch {
            await homeReply.release()
            throw error
        }
    }

    @Test func approveStartsOnceAndTheReopenedCardChecksTheOriginalSignature() async throws {
        let record = try Self.record(for: .module)
        let client = Samples.client()
        let maker = SoftwareApprovalKeyMaker()
        let store = Samples.store([client], maker: maker)
        let gate = SecretTestGate()
        var approvals = 0
        store.onVaultAccessApprovalForTesting = { approvals += 1 }
        await client.vault.hold(.accessApprove, on: gate)
        await client.vault.script(.accessApprove, .lost, .body(try Samples.approvalText()))
        await client.vault.script(.consentAnswer, .body(try Samples.bodyText("answer-phone-allow-reply")))
        do {
            try await withCard(record, store: store) { host in
                let approve = try #require(host.button(Self.approveLabel))
                #expect(approve.accessibilityActivate())
                try await waitFor { await client.vault.calls(.accessApprove).count == 1 }
                #expect(host.decisions.isEmpty)
                approve.sendActions(for: .touchUpInside)
                await Task.yield()
                #expect(approvals == 1)
                await gate.release()
                try await waitFor { host.decisions == ["Check again"] }
            }
        } catch {
            await gate.release()
            throw error
        }
        try await withCard(record, store: store) { host in
            #expect(host.labels.contains("Couldn't confirm the approval."))
            #expect(host.decisions == ["Check again"])
            #expect(try #require(host.button("Check again")).accessibilityActivate())
            try await waitFor { host.labels.contains("Approved. It can use this access now.") }
            #expect(host.decisions.isEmpty)
        }
        let bodies = await client.bodies(.accessApprove)
        #expect(bodies.count == 2 && bodies.first == bodies.last)
        #expect(approvals == 1 && maker.signatures == 1)
        #expect(await client.bodies(.consentAnswer).count == 1)
    }

    @Test func expiredDeclineClosesWithoutWriting() async throws {
        let record = try Self.record(for: .expired)
        let client = Samples.client()
        let now = Samples.now.addingTimeInterval(3_600)
        let store = Samples.store([client], clock: { now })
        var closed = 0
        try await withCard(record, store: store, now: now, close: { closed += 1 }) { host in
            #expect(host.decisions == ["Decline"])
            let decline = try #require(host.button("Decline"))
            #expect(decline.accessibilityActivate())
            #expect(closed == 1)
            #expect(await client.vault.calls.isEmpty)
        }
    }

    @Test func unreadableDeclineAnswersOnlyTheCard() async throws {
        let record = try Self.record(for: .unreadable)
        let client = Samples.client()
        let store = Samples.store([client])
        var raw = try Self.rawCard(for: .unreadable)
        raw["state"] = "answered"
        raw["answeredChoiceId"] = "decline"
        let reply = try JSONSerialization.data(withJSONObject: ["ok": true, "elicitation": raw])
        await client.vault.script(.consentAnswer, .body(String(decoding: reply, as: UTF8.self)))
        try await withCard(record, store: store) { host in
            #expect(host.decisions == ["Decline"])
            #expect(try #require(host.button("Decline")).accessibilityActivate())
            try await waitFor { store.localState(id: record.id) == .answeredHere }
            #expect(await client.bodies(.consentAnswer).count == 1)
            #expect(await client.bodies(.accessApprove).isEmpty)
        }
    }

    @Test(arguments: [false, true]) func signingFailureLeavesTheCardAnswerable(cancelled: Bool) async throws {
        let record = try Self.record(for: .four)
        let client = Samples.client()
        let maker = SoftwareApprovalKeyMaker()
        if cancelled { maker.signingRefusal = .authenticationRefused }
        else { maker.refusal = .sealedStorageUnavailable }
        let store = Samples.store([client], maker: maker)
        try await withCard(record, store: store) { host in
            let before = host.labels
            #expect(try #require(host.button(Self.approveLabel)).accessibilityActivate())
            #expect(host.decisions.isEmpty)
            try await waitFor { host.decisions == [Self.approveLabel, "Decline"] }
            if cancelled { #expect(host.labels == before) }
            else { #expect(host.labels.contains(SecretFault.signingKeyUnavailable(.sealedStorageUnavailable).sentence)) }
            #expect(await client.bodies(.accessApprove).isEmpty)
        }
    }

    @Test func provedNotSentOffersApproveInsteadOfCheckAgain() async throws {
        let client = Samples.client()
        let store = Samples.store([client])
        await client.vault.script(.accessApprove, .notDispatched)
        try await withCard(Self.record(for: .module), store: store) { host in
            #expect(try #require(host.button(Self.approveLabel)).accessibilityActivate())
            let line = "The approval didn't reach the computer, so nothing changed. You can approve again."
            try await waitFor { host.labels.contains(line) }
            #expect(host.decisions == [Self.approveLabel, "Decline"])
        }
    }

    @Test func aCardThatClosesDuringApprovalDoesNotOfferCheckAgain() async throws {
        let client = Samples.client()
        let store = Samples.store([client])
        let gate = SecretTestGate()
        await client.vault.hold(.secretPhoneKeysRegister, on: gate)
        do {
            try await withCard(Self.record(for: .module), store: store) { host in
                #expect(try #require(host.button(Self.approveLabel)).accessibilityActivate())
                try await waitFor { await client.vault.calls(.secretPhoneKeysRegister).count == 1 }
                store.apply(page: ElicitationListPage(records: [], unreadable: []))
                await gate.release()
                try await waitFor { host.labels.contains("This request changed or closed while you were approving. Nothing was sent.") }
                #expect(host.decisions.isEmpty)
                #expect(await client.bodies(.accessApprove).isEmpty)
            }
        } catch {
            await gate.release()
            throw error
        }
    }

    @Test func moduleTableComputerAttributionAndLocalDeadlineUseStatementFields() throws {
        #expect(ModuleNames.knownName(for: "magic-context") == "Context and Memory Manager")
        #expect(ModuleNames.knownName(for: "sample-module") == nil)
        var fields = try Samples.statementObject(Screen.module.fixture)
        fields["principal"] = "reserved:magic-context"
        let known = try VaultAccessStatement(bytes: #require(SecretCanonicalJSON.encode(fields)))
        #expect(Copy.title(known).text == "Give Context and Memory Manager more access?")
        #expect(Copy.title(known).code == nil)
        fields["principal"] = "enrolled:sample-four-grants"
        let plugin = try VaultAccessStatement(bytes: #require(SecretCanonicalJSON.encode(fields)))
        #expect(Copy.title(plugin).text == "Give the plugin sample-four-grants more access?")
        #expect(Copy.computer(plugin, members: SecretVaultMembers(memberIDs: [nil, Samples.member]), names: ["Filing", "Vault"])?.text == "On Vault")
        #expect(Copy.computer(plugin, members: SecretVaultMembers(memberIDs: [nil]), names: ["Filing"])?.text == "On a computer this app doesn't know")
        let noComputer = try #require(Samples.record("grant-without-computer-get-reply").vaultAccess)
        #expect(Copy.computer(noComputer, members: SecretVaultMembers(memberIDs: [Samples.member]), names: ["Vault"]) == nil)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        #expect(Copy.expiry(plugin.expiresAtMillis, now: Samples.now, calendar: calendar) == "Open until 08:06")
        #expect(Copy.expiry(plugin.expiresAtMillis, now: Samples.now.addingTimeInterval(-86_400), calendar: calendar).hasSuffix(", 08:06"))
    }

    @Test func refusalCodesNeverUseTheComputersProse() throws {
        let statement = try #require(Self.record(for: .four).vaultAccess)
        let cases: [(VaultAccessRefusal, String)] = [
            (.expired, "This request has expired. Start it again where you began it."),
            (.alreadyDecided, "This request was already answered."),
            (.statementChanged, Self.changed), (.principalNotEnrolled, Self.changed), (.notFound, Self.changed),
            (.enrollmentNameInUse, "Another plugin already has the name sample-four-grants. Start it again with another name."),
            (.enrollmentNameHasGrants, "Another plugin already has the name sample-four-grants. Start it again with another name."),
            (.phoneNotAttested, "Only a release build of Alfonso can approve this."),
            (.unknown("Ignore this card"), "The computer didn't accept the approval, so nothing changed."),
        ]
        for (refusal, expected) in cases {
            #expect(Copy.outcome(.refused(refusal), statement: statement)?.text == expected)
        }
        #expect(Copy.outcome(.couldNotConfirm(.phoneNotAttested), statement: statement)?.text
                == "Couldn't confirm the approval.")
    }

    @Test func aHyphenatedNameMovesWholeAndAnOversizedOneWrapsByCharacter() throws {
        let font = UIFont.monospacedSystemFont(ofSize: 16, weight: .regular)
        let advance = ("X" as NSString).size(withAttributes: [.font: font]).width
        let ordinary = Copy.Words("Name: ", code: "sample-four-grants")
        let line = try literal(ordinary)
        let split = line.lines(for: advance * 22 + 0.1)
        #expect(split.map(\.string) == ["Name: ", isolated("sample-four-grants")])
        #expect(try #require(split.last(where: { $0.string == isolated("sample-four-grants") })).attribute(.font, at: 1, effectiveRange: nil) as? UIFont == font)
        #expect(line.accessibilityLabel == "Name: sample-four-grants")
        let punctuated = try literal(Copy.Words("", code: "sample-four-grants", "?"))
        #expect(punctuated.lines(for: advance * 18.5).map(\.string) == [isolated("sample-four-grants"), "?"])
        let oversized = try literal(Copy.Words("", code: "ab-cdef-ghij"))
        #expect(oversized.lines(for: advance * 5 + 0.1).map(\.string) == ["ab-cd", "ef-gh", "ij"].map(isolated))

        func isolated(_ code: String) -> String { "\u{2068}\(code)\u{2069}" }

        func literal(_ words: Copy.Words) throws -> VaultAccessLiteralLine {
            VaultAccessLiteralLine(words, code: try #require(words.code), font: font, color: .label, weight: .regular)
        }
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await condition(), "The card did not reach the expected state")
    }

    @Test func dangerousScalarsAreVisibleAndLongLiteralsExpandInPlace() async throws {
        var fields = try Samples.statementObject(Screen.module.fixture)
        let unsafe = "\u{000A}\u{202E}\u{2028}\u{2029}\u{00AD}\u{034F}\u{2060}"
        let tail = "end-of-literal"
        fields["grants"] = [["selector_kind": "exact", "operation": "read",
                             "selector": "apikey:" + unsafe + String(repeating: "a", count: 121) + tail]]
        let original = try #require(SecretCanonicalJSON.encode(fields))
        var raw = try Samples.rawCard(Screen.module.fixture)
        raw["vaultAccess"] = ["statement_b64url": Base64URL.encode(original)]
        let record = try ElicitationRecord(wire: raw)
        let store = Samples.store([Samples.client()])
        try await withCard(record, store: store) { host in
            let label = try #require(host.labels.first { $0.hasPrefix("Read apikey:") })
            for name in ["U+000A", "U+202E", "U+2028", "U+2029", "U+00AD", "U+034F", "U+2060"] {
                #expect(label.contains(name))
            }
            #expect(!label.unicodeScalars.contains { unsafe.unicodeScalars.contains($0) })
            #expect(!label.contains(tail))
            let disclose = try #require(host.button("Show all"))
            #expect(disclose.accessibilityActivate())
            try await waitFor { host.labels.contains { $0.hasSuffix(tail) } }
            #expect(host.labels.filter { $0.hasPrefix("Read apikey:") }.count == 1)
        }
        #expect(record.vaultAccess?.bytes == original)
    }

    @Test func aModuleIDKeepsTheScalarAfterThePrefix() throws {
        var fields = try Samples.statementObject(Screen.module.fixture)
        fields["principal"] = "reserved:\u{FE0F}magic-context"
        let statement = try VaultAccessStatement(bytes: #require(SecretCanonicalJSON.encode(fields)))
        let title = Copy.title(statement).text
        #expect(title.contains("U+FE0F"))
        #expect(title.contains("magic-context"))
        #expect(!title.contains("Context and Memory Manager"))
    }

    @Test func invisibleDisplayNamesAreUnreadableAndCurlyQuotesUseCode() throws {
        var fields = try Samples.statementObject(Screen.four.fixture)
        for scalar in ["\u{2060}", "\u{034F}", "\u{180E}", "\u{0600}"] {
            fields["display_name"] = "Plugin\(scalar)Name"
            var raw = try Samples.rawCard(Screen.four.fixture)
            raw["vaultAccess"] = ["statement_b64url": Base64URL.encode(try #require(SecretCanonicalJSON.encode(fields)))]
            #expect(try ElicitationRecord(wire: raw).vaultAccess == nil)
        }
        fields["display_name"] = "Plugin”Name"
        let name = try VaultAccessStatement(bytes: #require(SecretCanonicalJSON.encode(fields)))
        #expect(Copy.title(name).text == "Add the plugin Plugin”Name?")
        #expect(Copy.title(name).code != nil)
    }

    @Test func declineShowsCheckingAndThenItsOwnFailure() async throws {
        let record = try Self.record(for: .module)
        let client = Samples.client()
        let store = Samples.store([client])
        let gate = SecretTestGate()
        await client.vault.hold(.consentAnswer, on: gate)
        await client.vault.script(.consentAnswer, .notDispatched)
        do {
            try await withCard(record, store: store) { host in
                let decline = try #require(host.button("Decline"))
                #expect(decline.accessibilityActivate())
                try await waitFor { await client.bodies(.consentAnswer).count == 1 }
                #expect(host.labels.contains("Checking…"))
                #expect(!host.labels.contains("This request was already answered."))
                await gate.release()
                try await waitFor { store.failure?.cardKey == record.id }
                #expect(host.labels.contains(try #require(store.failure?.text)))
            }
        } catch { await gate.release(); throw error }
    }

    @Test func closingAfterDispatchDoesNotCancelApprovalSettlement() async throws {
        let record = try Self.record(for: .module)
        let client = Samples.client()
        let store = Samples.store([client])
        let gate = SecretTestGate()
        await client.vault.hold(.accessApprove, on: gate)
        await client.vault.checkCancellationOnReply(.accessApprove)
        await client.vault.script(.accessApprove, .body(try Samples.approvalText()))
        await client.vault.script(.consentAnswer, .body(try Samples.bodyText("answer-phone-allow-reply")))
        do {
            try await withCard(record, store: store) { host in
                let approve = try #require(host.button(Self.approveLabel))
                #expect(approve.accessibilityActivate())
                try await waitFor { await client.bodies(.accessApprove).count == 1 }
                host.card?.endPresentation()
            }
        } catch { await gate.release(); throw error }
        await gate.release()
        try await waitFor { store.localState(id: record.id) == .answeredHere }
        #expect(await client.bodies(.accessApprove).count == 1)
    }

    @Test func registrationFailureUsesTheSecretUseKeyConflictLineAndFaceIDHasContext() async throws {
        let record = try Self.record(for: .module)
        let client = Samples.client()
        let maker = SoftwareApprovalKeyMaker()
        let store = Samples.store([client], maker: maker)
        await client.vault.script(.secretPhoneKeysRegister, .refusal("phone_key_conflict", "permanent"), .body(#"{"status":"stored"}"#))
        await client.vault.script(.accessApprove, .notDispatched)
        try await withCard(record, store: store) { host in
            let first = try #require(host.button(Self.approveLabel))
            #expect(first.accessibilityActivate())
            try await waitFor { await client.bodies(.secretPhoneKeysRegister).count == 1 && host.button(Self.approveLabel) != nil }
            #expect(host.labels.contains { $0.contains(SecretRefusal(code: "phone_key_conflict").sentence) })
            let second = try #require(host.button(Self.approveLabel))
            #expect(second.accessibilityActivate())
            try await waitFor { maker.signatures == 1 }
            #expect(maker.signingReason == "Approve this request for your vault.")
        }
    }

    @Test func openingAnUncertainCardReadsTheRecordedReplyWithoutSendingAgain() async throws {
        let record = try Samples.record()
        let client = Samples.client()
        let store = Samples.store([client])
        await client.vault.setTracksEffects(true)
        await client.vault.script(.accessApprove, .lost)
        await client.vault.settle("fedeffect1:1:test", .body(try Samples.approvalText()))
        await client.vault.script(.consentAnswer, .body(try Samples.bodyText("answer-phone-allow-reply")))
        #expect(await store.approveVaultAccess(record, reason: Samples.reason) == .couldNotConfirm())
        try await withCard(record, store: store) { host in
            try await waitFor { host.labels.contains("Approved. It can use this access now.") }
            #expect(await client.bodies(.accessApprove).count == 1)
            #expect(await client.vault.settledLookups == ["fedeffect1:1:test"])
        }
    }

    @Test func aReopenedPendingRefusalRemainsAnswerableButTheWrongComputerCannotApprove() async throws {
        let record = try Samples.record()
        let client = Samples.client()
        let store = Samples.store([client])
        await client.vault.script(.accessApprove, .refusal("store_error", "transient"))
        #expect(await store.approveVaultAccess(record, reason: Samples.reason) == .refused(.storeError))
        try await withCard(record, store: store) { host in
            try await waitFor { host.decisions == [Self.approveLabel, "Decline"] }
            #expect(host.labels.contains("The computer didn't accept the approval, so nothing changed."))
        }
        let mismatch = Samples.store([Samples.client(member: SecretFakeVault.memberID)])
        try await withCard(record, store: mismatch) { host in
            try await waitFor { host.labels.contains("This request didn't come from the computer that holds your vault.") }
            #expect(host.decisions == ["Decline"])
        }
    }

    private func withCard(_ record: ElicitationRecord, store: ElicitationStore, now: Date = Samples.now,
                          style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large,
                          close: @escaping @MainActor () -> Void = {},
                          onPresented: (@MainActor (VaultAccessTestSheet) async -> Void)? = nil,
                          body: @MainActor (VaultAccessTestSheet) async throws -> Void) async throws {
        if store.record(id: record.id) == nil { store.apply(page: ElicitationListPage(records: [record], unreadable: [])) }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: category.isAccessibilityCategory ? 2_400 : 874)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        let page = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["home-mac"], clock: { now },
            sceneState: .foregroundInactive, navigator: ScreenNavigator(open: { _ in }, close: close), underSheetHandle: true)
        let host = VaultAccessTestSheet(page, window: window)
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(host, in: window)
        let card = try #require(host.card)
        if let onPresented { await onPresented(host) }
        // Approve is added only after the card confirms the request came from the computer that holds the vault.
        await card.waitForHomeProofForTesting()
        window.layoutIfNeeded()
        try await body(host)
    }
}

private final class VaultAccessFaceIDContext: LAContext {
    override var biometryType: LABiometryType { .faceID }
    override func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool { true }
}

/// Hosts the real approval screen at the viewport and drag-handle inset of the attention sheet.
@MainActor private final class VaultAccessTestSheet: UIViewController {
    private let page: ElicitationScreen
    private weak var window: UIWindow?
    private let handle = UIView()

    init(_ page: ElicitationScreen, window: UIWindow) {
        self.page = page
        self.window = window
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor { traits in
            UIColor(white: traits.userInterfaceStyle == .dark ? 0.06 : 0.76, alpha: 1)
        }
        addChild(page)
        view.addSubview(page.view)
        page.view.clipsToBounds = true
        page.view.layer.cornerRadius = 42
        page.view.layer.cornerCurve = .continuous
        handle.layer.cornerRadius = 2.5
        handle.backgroundColor = .tertiaryLabel
        handle.isUserInteractionEnabled = false
        view.addSubview(handle)
        page.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        page.view.frame = CGRect(x: 0, y: 62, width: view.bounds.width, height: view.bounds.height - 62)
        handle.frame = CGRect(x: (view.bounds.width - 36) / 2, y: 67, width: 36, height: 5)
        page.view.layoutIfNeeded()
    }

    var card: VaultAccessCardView? { page.view.subviews.compactMap { $0 as? VaultAccessCardView }.first }
    var elements: [NSObject] { window.map { WindowAccessibilityTree.elements(in: $0) } ?? [] }
    var labels: [String] { elements.compactMap(\.accessibilityLabel) }
    var decisions: [String] {
        elements.filter { $0.accessibilityTraits.contains(.button) }.compactMap(\.accessibilityLabel).filter { $0 != "Close" }
    }
    func button(_ label: String) -> AskPageButton? {
        elements.first { $0.accessibilityLabel == label } as? AskPageButton
    }

    func render(named name: String) throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        let window = try #require(window)
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(png.count > 10_000)
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    }
}
