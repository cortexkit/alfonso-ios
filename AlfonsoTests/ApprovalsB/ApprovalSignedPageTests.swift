import CryptoKit
import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The page of a request whose yes is a signature. What such a card means is tested in `alfonso-rules`; here it's whether everything that a
/// yes would allow stands on the page, and whether a tap says the right thing back.
@MainActor @Suite(.serialized)
struct ApprovalSignedPageTests {
    private static let cards = Result { try RecordedApprovalCards.cards(isSigned: true) }

@Test(arguments: [DeviceOwnerCheck.faceID, .touchID, .passcode], ["settings", "saved item"])
    func theYesSaysOnceHowThePersonIsChecked(_ check: DeviceOwnerCheck, kind: String) async throws {
        let card = if kind == "settings" {
            try #require(try RecordedApprovalCards.cards(in: "config-plan-authors-v1/two-changes.json", isSigned: true).first).data
        } else {
            ConsentFixture.data(try SecretUseSamples.singleObject())
        }
        let phone = try ApprovalSignedPageTestsHelpers.open(card, ownerCheck: check, vault: SignedSample.home(try JSONSerialization.jsonObject(with: card)))
        try await onScreen(phone) { _ in
            phone.advance(1_000)
            var signing: UInt64?
            for attempt in 0..<2 where signing == nil {
                let words = try #require(phone.words?.signed?.yes, "\(kind) has no yes")
                let title = ApprovalText(now: phone.now).plain(words)
                let button = try #require(all(AskPageButton.self, in: phone.view).first { $0.accessibilityLabel == title }, "\(kind), tap \(attempt + 1): \(title)")
                #expect(!title.localizedCaseInsensitiveContains("verify it’s you"), "\(title)")
                if attempt == 0, check != .passcode { #expect(title.hasSuffix("with \(check.name)"), "\(title)") }
                #expect(button.accessibilityActivate())
                if case let .sign(id, _, _)? = phone.asked.last(where: { if case .sign = $0 { true } else { false } }) { signing = id }
                phone.advance(1_000)
            }
            let id = try #require(signing, "\(kind) did not ask for a signature")
            phone.tell(.signed(id: id, end: .cancelled, at: phone.now.steady))
            #expect(drawn(phone).contains("Nothing was approved. Verifying it’s you didn’t complete."))
            #expect(!phone.asked.contains {
                switch $0 { case .answer, .toTheVault: true; default: false }
            })
        }
    }

private func onScreen(_ phone: ApprovalSignedPageTestsHelpers.Phone, category: UIContentSizeCategory = .large, _ body: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let height = phone.view.sizeThatFitsWidth(402, category: category)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: max(874, min(height + 200, 9_000)))
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = category
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(ApprovalCardTestHost(phone.view), in: window)
        window.layoutIfNeeded()
        try await body(window)
    }

private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

private func drawn(_ phone: ApprovalSignedPageTestsHelpers.Phone) -> String {
        (all(UILabel.self, in: phone.view).compactMap { $0.attributedText?.string ?? $0.text } + all(UITextView.self, in: phone.view).map(\.text)).joined(separator: "\n")
    }

    /// Everything that is signed and that somebody has to see before a yes.
    private func allowed(by facts: SignedCard.Facts, _ signed: ApprovalSignedPageTestsHelpers.Rules.Signed, _ said: ApprovalWords.Signed?) -> [String] {
        func places(_ destination: SignedCard.Destination?) -> [String] {
            switch destination {
            case let .key(rules, _): rules.map(\.text)
            case let .login(origins): origins
            case let .sudo(users, _): users
            case nil: []
            }
        }
        func rows(_ permission: SignedCard.Permission) -> [String] {
            permission.rows.flatMap { row -> [String?] in
                [row.subject.name.name ?? row.subject.name.id, row.subject.kind == .package ? row.subject.name.id : nil, row.resource?.label, row.resource?.key]
                    + row.abilities.map(\.label) + places(row.subject.destination)
            }.compactMap { $0 }
        }
        switch facts {
        case let .permission(permission): return rows(permission)
        case let .permissions(permissions): return permissions.flatMap(rows)
        case let .settings(settings):
            let unsaid = signed.changes.filter { $0.words == nil }.map { settings.changes[Int($0.change)].path }
            return unsaid + settings.files.map { "\($0.folder)/\($0.file)" } + settings.policies.flatMap { policy -> [String] in
                switch policy {
                case let .declaration(_, entries, _, _, _): entries.map { $0.path.joined(separator: ".") }
                case let .ownSettings(entries, _): (entries ?? []).map { $0.path.joined(separator: ".") }
                case .reviewedProgram, .layerFile: []
                }
            } + settings.notShown
        case let .secretUse(use):
            return use.requests.compactMap(\.says).flatMap { says -> [String] in
                switch says.wants {
                case let .secret(name, _, goesTo): [name] + places(goesTo)
                // The sentences of the question name the user of a single command.
                case let .sudo(name, _, _, command, folder, purpose, expects, _): [name, command, folder, purpose, expects]
                case let .ssh(_, _, fingerprint, user, host, port, command, folder): ["\(user)@\(host):\(port)", fingerprint, command, folder]
                }
            }
        case let .install(install):
            return [install.automation.flowID] + install.permissions.flatMap { rows($0.permission) } + install.requests.flatMap { request -> [String] in
                let name: [String] = switch request.wants {
                case let .secret(name, _): [name]
                case let .savedKey(name, id, _): [name, id]
                case let .connection(name, provider, _): [name, provider]
                }
                return name + request.methods + places(request.goesTo)
            }
        case let .vaultAccess(access):
            let name = switch access.who { case let .plugin(name), let .module(name): name }
            return [name] + (said?.vault?.grants ?? []).map { ApprovalText(now: .init(steady: 0, real: 0)).plain($0) }
        }
    }

@Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func everythingThatIsSignedStandsOnThePage(category: UIContentSizeCategory) async throws {
        let folder = try TestRenders.folder("approval-signed")
        var kinds: [String: Int] = [:]
        for card in try Self.cards.get() {
            let phone = try ApprovalSignedPageTestsHelpers.open(card.data)
            guard let page = phone.page, case .open = page.state, let signed = page.signed, let facts = signed.facts else { continue }
            switch facts {
            case .permission, .permissions: kinds["permission", default: 0] += 1
            case .settings: kinds["settings", default: 0] += 1
            case .secretUse: kinds["use", default: 0] += 1
            case .install: kinds["install", default: 0] += 1
            case .vaultAccess: kinds["access", default: 0] += 1
            }
            try await onScreen(phone, category: category) { window in
                let text = drawn(phone).replacingOccurrences(of: "\u{200B}", with: "")
                for one in allowed(by: facts, signed, phone.words?.signed) where !one.isEmpty {
                    #expect(text.contains(VisibleCodes.display(one)), "\(card.name): “\(one.prefix(60))” isn't on the page")
                }
                let buttons = all(AskPageButton.self, in: phone.view).compactMap(\.accessibilityLabel)
                let said = try #require(phone.words?.signed)
                if signed.yes != nil {
                    let yes = ApprovalText(now: phone.now).plain(try #require(said.yes))
                    #expect(buttons.contains { $0.hasPrefix(yes) }, "\(card.name): no yes in \(buttons)")
                } else { #expect(!said.noYes.isEmpty, "\(card.name): neither a yes nor why not") }
                #expect(page.options.isEmpty || !buttons.isEmpty, "\(card.name): no way to say no")
                let cut = UIKitComparison.truncations(in: window)
                #expect(cut.isEmpty, "\(card.name): \(cut.map(\.text))")
                // The system can't draw a window as high as the page of 64 permissions.
                if let folder, category == .large, window.bounds.height <= 7_000 {
                    let name = card.name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "#", with: "").replacingOccurrences(of: ".json", with: "")
                    try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: name)
                }
            }
        }
        #expect(["permission", "settings", "use", "install", "access"].allSatisfy { kinds[$0, default: 0] >= 5 }, "\(kinds)")
    }

    // MARK: Who changed a setting

    @Test func aChangedSettingSaysWhoChangedIt() async throws {
        let card = try #require(try RecordedApprovalCards.cards(in: "config-plan-authors-v1/two-changes.json", isSigned: true).first).data
        let phone = try ApprovalSignedPageTestsHelpers.open(card)
        let words = try #require(phone.words?.signed?.settings), page = try #require(phone.page?.signed)
        try await onScreen(phone) { _ in
            let text = drawn(phone)
            for change in words.changes {
                for author in try #require(change.changedBy).authors {
                    #expect(text.contains(ApprovalText(now: phone.now).plain(author.line)))
                    if let wrote = author.wrote { #expect(text.contains(ApprovalText(now: phone.now).plain(wrote))) }
                }
                if let others = change.changedBy?.others { #expect(text.contains(ApprovalText(now: phone.now).plain(others)), "the names alone say too much") }
            }
        }
        #expect(page.changes.contains { $0.changedBy?.others == true } && page.changes.contains { $0.changedBy?.authors.first?.byCommand == true })
    }

    // MARK: What a tap says

    /// A yes that needs a second tap says so on its button, and only the second one asks for the signature.
    @Test func theYesNamesItsLengthAndAsksForASignature() async throws {
        for file in ["grant-card-batch-v2/two-records.json", "config-plan-authors-v1/two-changes.json"] {
            let phone = try ApprovalSignedPageTestsHelpers.open(try #require(try RecordedApprovalCards.cards(in: file, isSigned: true).first).data)
            phone.advance(1_000)
            let why = phone.words?.signed?.noYes.map { ApprovalText(now: phone.now).plain($0) } ?? []
            let yes = try #require(phone.page?.signed?.yes, "\(file): \(why)")
            func signs() -> Bool { phone.asked.contains { if case .sign = $0 { true } else { false } } }
            try await onScreen(phone) { _ in
                for tap in 1...2 where !signs() {
                    let page = try #require(phone.page), title = ApprovalText(now: phone.now).plain(try #require(phone.words?.signed?.yes))
                    #expect((title == "Tap again to allow") == (tap == 2), "\(file): \(title)")
                    let button = try #require(all(AskPageButton.self, in: phone.view).first { $0.accessibilityLabel?.hasPrefix(title) == true })
                    _ = button.accessibilityActivate()
                    guard case let .allow(version, length, things)? = phone.told.last(where: { if case .allow = $0 { true } else { false } }) else {
                        Issue.record("\(file): the yes said nothing")
                        return
                    }
                    #expect(version == page.version && length == yes.choice.id && things == yes.things)
                    phone.advance(1_000)
                }
                #expect(signs(), "\(file): the rules didn't ask for a signature")
            }
        }
    }

    /// The keepers of the bots' keys take only a signature over exactly the permissions of the card, however many rows it has.
    @Test(arguments: [("7-groups-1-repos", 1, 7), ("7-groups-42-repos", 42, 7), ("1-groups-3-repos", 3, 1)])
    func aBotCardWithLabelsIsSignedAndSent(_ name: String, rows: Int, abilities: Int) async throws {
        let file = SignedSample.fixtures.appendingPathComponent("bot-grants-served-v1/issue-label-cards.json")
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let sample = try #require((root["cases"] as? [[String: Any]])?.first { $0["case"] as? String == name })
        let reply = try #require((sample["get"] as? [String: Any])?["reply"] as? [String: Any])
        let key = P256.Signing.PrivateKey()
        let phone = try ApprovalSignedPageTestsHelpers.open(try JSONSerialization.data(withJSONObject: try #require(reply["result"])), signingKey: key)
        phone.advance(1_000)
        let listed: [SignedCard.Row] = switch phone.page?.signed?.facts {
        case let .permission(permission): permission.rows
        case let .permissions(permissions): permissions.flatMap(\.rows)
        default: []
        }
        #expect(listed.count == rows && listed.allSatisfy { $0.abilities.count == abilities })
        #expect(listed.allSatisfy { $0.abilities.contains { $0.label == "Set labels on other people's issues" } })
        let (sent, bytes) = try yes(on: phone, with: key)
        #expect(sent["choiceId"] as? String == "approve" && sent["elicitationId"] as? String == "el_1", "\(sent)")
        print("LABELS \(name) rows \(listed.count) abilities \(abilities) signed \(bytes.count) bytes, answer \(sent.keys.sorted())")
    }

    /// Taps the yes until the rules ask for a signature, gives it, and returns the answer that goes out and the signed bytes.
    private func yes(on phone: ApprovalSignedPageTestsHelpers.Phone, with key: P256.Signing.PrivateKey) throws -> (sent: [String: Any], signed: Data) {
        func signature() -> (UInt64, Data)? { phone.asked.compactMap { if case let .sign(id, _, bytes) = $0 { (id, bytes) } else { nil } }.last }
        for _ in 1...2 where signature() == nil {
            let page = try #require(phone.page), yes = try #require(page.signed?.yes, "no yes")
            phone.tell(.allow(version: page.version, length: yes.choice.id, things: yes.things))
            phone.advance(1_000)
        }
        let (id, bytes) = try #require(signature(), "nobody asked for a signature")
        phone.tell(.signed(id: id, end: .signature(bytes: try key.signature(for: bytes).derRepresentation), at: phone.now.steady))
        let calls = phone.asked.compactMap { if case let .answer(_, call, _, _, _) = $0 { call } else { nil } }
        let call = try #require(calls.last, "nothing was sent")
        #expect(call.operation == "consent.answer", "\(call)")
        return (try #require(try JSONSerialization.jsonObject(with: Data(call.params.utf8)) as? [String: Any]), bytes)
    }

    /// The settings cards that the service for connected devices files, as Approvals serves them. The yes is the one that the recording has,
    /// apart from who signs it and when.
    @Test(arguments: ["own-file", "service-settings", "project-file"])
    func aFiledSettingsCardIsShownAndSigned(_ name: String) async throws {
        let file = SignedSample.fixtures.appendingPathComponent("config-plan-filed-v1/\(name).json")
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let reads = try #require(root["operator_reads"] as? [[String: Any]])
        let read = try #require(reads.first { $0["route"] as? String == "phone" && $0["method"] as? String == "consent.get" })
        let card = try #require((read["reply"] as? [String: Any])?["result"]), key = P256.Signing.PrivateKey()
        let phone = try ApprovalSignedPageTestsHelpers.open(JSONSerialization.data(withJSONObject: card), signingKey: key)
        phone.advance(1_000)
        try await onScreen(phone) { _ in
            let text = drawn(phone)
            for shown in [name == "service-settings" ? "Ask before restarting or stopping modules" : "Lines"] + (name == "project-file" ? [".cortexkit/a.jsonc"] : []) {
                #expect(text.contains(shown), "\(name): \(shown) isn't in \(text)")
            }
        }
        let recorded = try #require((root["answers"] as? [[String: Any]])?.compactMap { ($0["answer"] as? [String: Any])?["params"] as? [String: Any] }
            .first { $0["choiceId"] as? String == "approve" })
        let (sent, bytes) = try yes(on: phone, with: key)
        #expect(Set(sent.keys) == Set(recorded.keys))
        #expect(sent["choiceId"] as? String == "approve" && sent["elicitationId"] as? String == "el_1")
        func statement(_ data: Data?) throws -> [String: String] {
            let data = try #require(data)
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
        }
        let mine = try statement(bytes), theirs = try statement((recorded["statement"] as? String).flatMap(Base64URL.decode))
        #expect(Set(mine.keys) == Set(theirs.keys))
        for member in ["v", "decision", "elicitation_id", "round", "plan_digest", "base_revision"] { #expect(mine[member] == theirs[member], "\(member)") }
    }

    /// Two Fonsos can have one name, and a computer can call one of its own like one of yours. Only the id says who it is.
    @Test func aFonsoThatThisPhoneDoesntKnowShowsItsID() async throws {
        let card = try #require(try RecordedApprovalCards.cards(in: "phone-ordinary-cards-v1/consent.json").first).data
        let phone = try ApprovalSignedPageTestsHelpers.Phone(card)
        guard case let .fonso(fonso)? = phone.page?.who else {
            Issue.record("another one asks: \(String(describing: phone.page?.who))")
            return
        }
        #expect(fonso.needsID)
        try await onScreen(phone) { _ in #expect(drawn(phone).contains(fonso.id)) }
        let known = try ApprovalSignedPageTestsHelpers.Phone(card, fonsos: [fonso.id: fonso.name ?? "Cedar"])
        try await onScreen(known) { _ in #expect(!drawn(known).contains(fonso.id)) }
    }

    /// Of several requests, one can be left out, and a yes then allows only the others.
    @Test func aRequestIsLeftOutByItsBox() async throws {
        for card in try Self.cards.get() {
            let phone = try ApprovalSignedPageTestsHelpers.open(card.data, vault: SignedSample.home(try JSONSerialization.jsonObject(with: card.data)))
            guard case let .secretUse(use)? = phone.page?.signed?.facts, use.requests.count > 1, let first = phone.page?.signed?.things.first(where: { $0.staysOff == nil && $0.isOn }),
                  let id = first.id, let index = phone.page?.signed?.things.firstIndex(where: { $0.id == id }) else { continue }
            try await onScreen(phone) { _ in
                let boxes = all(AskPageButton.self, in: phone.view).filter { $0.accessibilityTraits.contains(.selected) }
                let box = try #require(boxes.first, "\(card.name): no box is ticked")
                // A touch in the first moment of a page counts for nothing.
                phone.advance(1_000)
                _ = box.accessibilityActivate()
                guard case let .switch(version, thing, on)? = phone.told.last else {
                    Issue.record("\(card.name): the box said nothing")
                    return
                }
                #expect(version > 0 && thing == id && !on && phone.page?.signed?.things[index].isOn == false, "\(card.name)")
            }
            return
        }
        Issue.record("no recorded card has several requests")
    }
}
