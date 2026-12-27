import SignedKit
import Testing
import UIKit
@testable import Alfonso

@MainActor struct GrantReviewViewTests {
    private let issuedAtMs: Int64 = 1_799_999_999_000
    private let requestCreatedAtMs: Int64 = 1_800_000_000_000
    private let deliveryDeadlineMs: Int64 = 1_800_000_600_000
    private let permissionExpiryMs: Int64 = 1_800_000_120_000
    private let approve = "Verify it’s you to approve"
    private let decline = "Decline"

    @Test func savedSecretHeadingsUseTheSignedWorkerChoice() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/grant-card-secrets-v1/cases.json")
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
        let cases = try #require(root["cases"] as? [Object])
        let expected = ["agent-secret-head-only": "agent-A only · Secret github-token",
                        "agent-secret-with-workers": "agent-A and its workers · Secret github-token",
                        "flow-api-key": "daily-fetch · Secret github-token"]
        for (name, title) in expected {
            let item = try #require(cases.first { $0["case"] as? String == name && $0["approver"] as? String == "paired-phone" })
            let get = try #require(item["get"] as? Object)
            let reply = try #require(get["reply"] as? Object)
            let record = try #require(reply["result"] as? Object)
            let review = try #require(PermissionCard(wire: record, vault: nil))
            let created = try #require(record["createdAtMs"] as? Int64)
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                let host = Host(nowMs: created, category: category)
                host.show(review)
                host.layout()
                let row = try host.permissionRow("1/1")
                let headers = host.labelsIn(row).filter { $0.accessibilityTraits.contains(.header) }
                #expect(headers.compactMap(\.text) == [title])
                #expect(host.approved.isEmpty && host.declined.isEmpty)
            }
        }
    }

    @Test(arguments: [false, true])
    func eachAutomationShowsItsOwnInstallationAndMethodsBeforeOpeningDetails(largest: Bool) throws {
        let records = try recordedPermissions()
        let computers: [String?] = [nil, nil, "10000000", "20000000", "10000000"]
        let methods: [String?] = [nil, nil, "GET · POST", nil, "GET"]
        for (index, record) in records.enumerated() {
            let host = Host(nowMs: record.issuedAtMs, size: CGSize(width: 350, height: 812),
                            category: largest ? .accessibilityExtraExtraExtraLarge : .large)
            host.show(record)
            host.layout()
            let row = try host.permissionRow("1/1")
            let words = host.text(in: row)
            // The installation ID shares the Version field instead of having its own.
            #expect(!words.contains("Installation ID") && !words.contains("install-A") && !words.contains("7"))
            if let computer = computers[index] {
                for value in ["Version", "7 · install-A", "Runs on"] {
                    #expect(words.filter { $0 == value }.count == 1, "Missing or repeated \(value) in row \(index)")
                }
                let runsOn = try #require(words.firstIndex(of: "Runs on"))
                #expect(words[runsOn + 1] == "Unknown computer ‹\(computer)›", "Row \(index)")
            } else {
                #expect(!words.contains("Version") && !words.contains("Runs on"))
            }
            if let expected = methods[index] {
                #expect(words.contains("Methods") && words.contains(expected))
            } else {
                #expect(!words.contains("Methods"))
            }
            for label in host.labelsIn(row) where label.text == "7 · install-A" || label.text == "Version" {
                let size = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                #expect(label.bounds.width > 0 && label.bounds.height + 1 >= size.height)
            }
            #expect(host.approved.isEmpty && host.declined.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func eachSignedDestinationFollowsTheMethodsAndPrecedesAppliesOn(largest: Bool) throws {
        let records = try recordedPermissions()
        // Two agent-held secrets, two automation secrets and the automation's saved key.
        let destinations = ["api.github.com/repos", "api.github.com/repos", "api.github.com/repos",
                            "https://accounts.example.com", "api.appstoreconnect.apple.com/v1"]
        for (index, record) in records.enumerated() {
            let host = Host(nowMs: record.issuedAtMs, size: CGSize(width: 350, height: 812),
                            category: largest ? .accessibilityExtraExtraExtraLarge : .large)
            host.show(record)
            host.layout()
            let row = try host.permissionRow("1/1")
            let words = host.text(in: row)
            #expect(words.filter { $0 == "Send only to" }.count == 1, "Row \(index)")
            #expect(words.filter { $0 == destinations[index] }.count == 1, "Row \(index)")
            #expect(!words.contains { $0.hasPrefix("Sent only to") }, "Row \(index)")
            let caption = try top("Send only to", in: row, host)
            #expect(try top(destinations[index], in: row, host) >= caption - 1, "Row \(index)")
            #expect(try top("Applies on", in: row, host) > caption, "Row \(index)")
            // A grant for the whole subject has no scope line.
            #expect(!words.contains("Scope") && !words.contains("Whole subject"), "Row \(index)")
            if words.contains("Methods") {
                #expect(try top("Methods", in: row, host) < caption, "Row \(index)")
            }
            #expect(host.approved.isEmpty && host.declined.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aLocalProgramShowsItsProgramAndComputerInsteadOfAnAddress(largest: Bool) throws {
        let review = try secretsReview("local-program", mode: "known")
        let host = Host(nowMs: review.issuedAtMs, size: CGSize(width: 350, height: 812),
                        category: largest ? .accessibilityExtraExtraExtraLarge : .large)
        host.show(review)
        host.layout()
        let row = try host.permissionRow("1/1")
        let words = host.text(in: row)
        for value in ["Use with", "sudo as root", "Used on"] {
            #expect(words.filter { $0 == value }.count == 1, "Missing or repeated \(value)")
        }
        // The program's computer is named under Used on, and again under
        // Applies on, the last field of every permission row.
        #expect(words.filter { $0 == "Dev box ‹10000000›" }.count == 2)
        #expect(!words.contains("Send only to"))
        let use = try top("Use with", in: row, host)
        #expect(try top("Used on", in: row, host) > use)
        #expect(try top("Applies on", in: row, host) > use)
        #expect(!words.contains("Scope") && !words.contains("Whole subject"))
    }

    @Test(arguments: [false, true])
    func eachBatchRowEndsWithTheComputersItsGrantAppliesOn(largest: Bool) throws {
        let records = try recordedPermissions()
        // Each recorded grant names one recipient; the fourth goes to the second computer.
        let appliesOn = ["10000000", "10000000", "10000000", "20000000", "10000000"]
        let automation = [false, false, true, true, true]
        for (index, record) in records.enumerated() {
            let host = Host(nowMs: record.issuedAtMs, size: CGSize(width: 350, height: 812),
                            category: largest ? .accessibilityExtraExtraExtraLarge : .large)
            host.show(record)
            host.layout()
            let words = host.text(in: try host.permissionRow("1/1"))
            #expect(Array(words.suffix(2)) == ["Applies on", "Unknown computer ‹\(appliesOn[index])›"], "Row \(index)")
            #expect(words.filter { $0 == "Applies on" }.count == 1, "Row \(index)")
            if automation[index] {
                let version = try #require(words.firstIndex(of: "Version"), "Row \(index)")
                #expect(words[version + 1] == "7 · install-A", "Row \(index)")
                #expect(words[version + 2] == "Runs on", "Row \(index)")
            } else {
                #expect(!words.contains("Version"), "Row \(index)")
            }
        }
    }

    /// The records of a batch can apply on different computers. Each says so
    /// itself, and one answer covers the whole list.
    @Test(arguments: [false, true])
    func aBatchIsOneNumberedListWithOneAnswer(largest: Bool) throws {
        let batch = try recordedBatch()
        let host = Host(nowMs: batch.issuedAtMs, size: CGSize(width: 350, height: 812),
                        category: largest ? .accessibilityExtraExtraExtraLarge : .large)
        host.show(batch)
        host.layout()
        let words = host.text(in: host.view)
        #expect(words.contains("Keep these permissions?"))
        #expect(words.contains("Review all five before you approve."))
        #expect(words.contains { $0.hasPrefix("5 permissions") } && words.contains("Until revoked"), "\(words)")
        #expect(!words.contains { $0.hasPrefix("On ") }, "one list of computers would say too much")
        #expect(words.contains { $0.hasPrefix("Each computer must receive this approval by") })
        #expect(!words.contains("Lasts until"))
        let appliesOn = ["10000000", "10000000", "10000000", "20000000", "10000000"]
        #expect(host.permissionRows.count == 5)
        for (index, computer) in appliesOn.enumerated() {
            let row = host.text(in: try host.permissionRow("\(index + 1)/5"))
            #expect(Array(row.suffix(2)) == ["Applies on", "Unknown computer ‹\(computer)›"], "Row \(index)")
        }
        try host.openDetails()
        for permission in batch.permissions {
            #expect(host.selectableText.contains { $0.text == permission.record.grantID }, "the details leave out a record")
        }
        let keep = "Keep all 5 permissions, then verify it’s you"
        #expect(host.labels == [keep, "Decline"])
        try host.tap(keep)
        try host.tap("Decline")
        #expect(host.approved == [batch] && host.declined == [batch])
    }

    @Test func permissionsOfABatchThatEndAtDifferentTimesEachShowTheirEnd() throws {
        let f = try BatchFixtures()
        let end: Int64 = 1_800_000_500_000
        let same = try f.read([f.entry(1) { $0["expires_at_ms"] = end }, f.entry(2) { $0["expires_at_ms"] = end }])
        let mixed = try f.read([f.entry(1) { $0["expires_at_ms"] = end }, f.entry(2)])
        let date = Date(timeIntervalSince1970: Double(end) / 1_000).formatted(date: .long, time: .shortened)
        let host = Host(nowMs: 1_800_000_001_000)
        host.show(same)
        host.layout()
        #expect(host.text(in: host.view).contains("Permission expires \(date)"))
        #expect(!host.text(in: host.view).contains("Lasts until"))
        host.show(mixed)
        host.layout()
        let words = host.text(in: host.view)
        #expect(words.contains("2 permissions") && !words.contains("Until revoked"))
        for (row, expected) in [("1/2", date), ("2/2", "You revoke it")] {
            let facts = host.text(in: try host.permissionRow(row))
            let position = try #require(facts.firstIndex(of: "Lasts until"))
            #expect(facts[position + 1] == expected)
        }
    }

    @Test func theFirstRecordToRunOutEndsTheApprovalOfTheWholeBatch() throws {
        let f = try BatchFixtures()
        let start: Int64 = 1_800_000_001_000
        let cutoff = start + 60_000
        let late = try f.read([f.entry(1), f.entry(2, deliverUntilMs: cutoff)])
        let ending = try f.read([f.entry(1), f.entry(2) { $0["expires_at_ms"] = cutoff }])
        // The delivery deadline is inclusive; a permission's own end isn't.
        for (batch, last) in [(late, cutoff), (ending, cutoff - 1)] {
            let host = Host(nowMs: start)
            host.show(batch)
            host.layout()
            #expect(host.labels.count == 2)
            host.clock.nowMs = last
            host.view.refreshTime()
            #expect(host.labels.count == 2)
            host.clock.nowMs = last + 1
            host.view.refreshTime()
            #expect(host.labels == ["Decline"])
        }
    }

    @Test(arguments: [false, true])
    func appliesOnListsEveryGrantComputerInRecordOrderAsTheLastField(largest: Bool) throws {
        let review = try secretsReview("same-flow-two-computers", mode: "known")
        try #require(review.computerIDs == ["10000000000000000000000000000000", "20000000000000000000000000000000"])
        let host = Host(nowMs: review.issuedAtMs, size: CGSize(width: 350, height: 812),
                        category: largest ? .accessibilityExtraExtraExtraLarge : .large)
        host.show(review)
        host.layout()
        // Each row runs on its own computer but applies on both recipients.
        for (position, runsOn) in [("1/2", "Dev box ‹10000000›"), ("2/2", "Build box ‹20000000›")] {
            let row = try host.permissionRow(position)
            let words = host.text(in: row)
            #expect(Array(words.suffix(3)) == ["Applies on", "Dev box ‹10000000›", "Build box ‹20000000›"], "Row \(position)")
            let version = try #require(words.firstIndex(of: "Version"))
            #expect(Array(words[version...].prefix(4)) == ["Version", "7 · install-A", "Runs on", runsOn], "Row \(position)")
            // Applies on is drawn below every other field, one computer per line.
            let applies = try top("Applies on", in: row, host)
            let tail: Set<String> = ["Applies on", "Dev box ‹10000000›", "Build box ‹20000000›"]
            for label in host.labelsIn(row) where !tail.contains(label.text ?? "") {
                #expect(label.convert(label.bounds, to: row).minY < applies, "\(label.text ?? "") in row \(position)")
            }
            let first = try #require(host.labelsIn(row).last { $0.text == "Dev box ‹10000000›" })
            let second = try #require(host.labelsIn(row).last { $0.text == "Build box ‹20000000›" })
            #expect(first.convert(first.bounds, to: row).maxY <= second.convert(second.bounds, to: row).minY + 0.5)
        }
    }

    @Test func appliesOnTellsApartComputersThatShareANameAndShortPrefix() throws {
        let fixtures = try BatchFixtures()
        // The first eight digits match; the ninth tells the two apart.
        let twin = "10000000100000000000000000000000"
        let all = [fixtures.firstComputer, twin, fixtures.secondComputer]
        let names = DrawnPermission.Names(computers: Dictionary(uniqueKeysWithValues: all.map { ($0, ("Studio", "paired")) }))
        let review = try fixtures.card(fixtures.entry(1, using: "same-flow-two-computers", computers: [fixtures.firstComputer, twin],
                                                      names: names))
        try #require(review.computerIDs == [fixtures.firstComputer, twin])
        let host = Host(nowMs: review.issuedAtMs)
        host.show(review)
        host.layout()
        let expected = ["Applies on", "Studio ‹100000000›", "Studio ‹100000001›"]
        for position in ["1/2", "2/2"] {
            let words = host.text(in: try host.permissionRow(position))
            #expect(Array(words.suffix(3)) == expected, "Row \(position)")
            #expect(!words.contains("Studio") && !words.contains("Studio ‹10000000›"), "Row \(position)")
        }
        // The automation's second computer shares the name but not the prefix.
        #expect(host.text(in: try host.permissionRow("2/2")).contains("Studio ‹20000000›"))
        #expect(host.approved.isEmpty && host.declined.isEmpty)
    }

    @Test(arguments: [false, true])
    func voiceOverReadsEachPermissionRowInItsVisualOrder(largest: Bool) throws {
        let host = Host(nowMs: 0, size: CGSize(width: 350, height: 812),
                        category: largest ? .accessibilityExtraExtraExtraLarge : .large)
        let reviews = try [secretsReview("same-flow-two-computers", mode: "known"), secretsReview("local-program", mode: "known"),
                           verified("use-mixed")]
        for review in reviews {
            host.show(review)
            host.layout()
            for row in host.permissionRows {
                let spoken = spokenLabels(row)
                let visual = host.labelsIn(row).filter { $0.isAccessibilityElement && !$0.isHidden }.sorted {
                    let a = $0.convert($0.bounds, to: row)
                    let b = $1.convert($1.bounds, to: row)
                    return abs(a.minY - b.minY) > 0.5 ? a.minY < b.minY : a.minX < b.minX
                }
                try #require(!spoken.isEmpty)
                #expect(spoken.map(\.text) == visual.map(\.text), "\(row.accessibilityIdentifier ?? "")")
                #expect(spoken.map { ObjectIdentifier($0) } == visual.map { ObjectIdentifier($0) })
                #expect(spoken.first?.accessibilityTraits.contains(.header) == true)
                #expect(spoken.suffix(review.computerIDs.count + 1).first?.text == "Applies on")
            }
        }
    }

    @Test(arguments: [false, true])
    func aResourceScopedGrantStillShowsItsScopeBeforeItsAccess(largest: Bool) throws {
        let review = try verified("use-one-repository")
        try #require(review.rows.first?.resource != nil)
        let host = Host(nowMs: requestCreatedAtMs, size: CGSize(width: 350, height: 812),
                        category: largest ? .accessibilityExtraExtraExtraLarge : .large)
        host.show(review)
        host.layout()
        let row = try host.permissionRow("1/1")
        let words = host.text(in: row)
        #expect(Array(words.prefix(4)) == ["agent-example · github_app:20418", "1/1", "Repository", "example-org/repo-00"])
        #expect(!words.contains("Scope") && !words.contains("Whole subject"))
        let scope = try top("Repository", in: row, host)
        #expect(try top("Action groups", in: row, host) > scope)
        #expect(try top("Applies on", in: row, host) > top("Action groups", in: row, host))
        #expect(Array(words.suffix(2)) == ["Applies on", "Unknown computer ‹10000000›"])
    }

    @Test func automationHostAndRecipientUseDistinctNamesEvenWhenTheirPrefixesMatch() throws {
        let fixtures = try BatchFixtures()
        let recipient = "10000000100000000000000000000000"
        let machine = fixtures.firstComputer
        let names = DrawnPermission.Names(computers: [machine: ("Studio", "directory"), recipient: ("Studio", "directory")])
        let review = try fixtures.card(fixtures.entry(1, using: "flow-api-key", computers: [recipient], names: names))
        try #require(review.rows.first?.holder.automation?.computer?.machineID == machine)
        try #require(review.computerIDs == [recipient])
        let host = Host(nowMs: review.issuedAtMs)
        host.show(review)
        host.layout()
        let row = try host.permissionRow("1/1")
        let inRow = host.text(in: row)
        let all = host.text(in: host.view.bodyScrollView)
        // The automation runs on a computer that isn't a recipient; the row
        // applies on the recipient, and the two labels must differ.
        let runsOn = try #require(inRow.firstIndex(of: "Runs on"))
        #expect(inRow[runsOn + 1] == "Studio ‹100000000›")
        #expect(Array(inRow.suffix(2)) == ["Applies on", "Studio ‹100000001›"])
        #expect(inRow.filter { $0 == "Studio ‹100000000›" }.count == 1)
        // Once in the row's Applies on, once in the card's computer list.
        #expect(all.filter { $0 == "Studio ‹100000001›" }.count == 2)
        #expect(!all.contains("Studio") && !all.contains("Studio ‹10000000›"))
        #expect(host.approved.isEmpty && host.declined.isEmpty)
    }

    @Test func pendingChoicesForwardTheExactDisplayedReview() throws {
        let review = try verified("keep-existing-37-rows")
        let host = Host(nowMs: requestCreatedAtMs)
        host.show(review, expiresAtMs: deliveryDeadlineMs)

        let label = "Keep all 37 permissions, then verify it’s you"
        #expect(host.labels == [label, decline])
        try host.tap(label)
        try host.tap(decline)
        expectExact(host.approved, review)
        expectExact(host.declined, review)
        #expect(host.text(in: host.view.headingView).contains(review.title))
        #expect(host.text(in: host.view.headingView).contains("Request expires in 10 min"))
        #expect(host.text(in: host.view.permissionExpiryView) == ["Until revoked"])
        #expect(host.text(in: host.view.deliveryDeadlineView).first?.hasPrefix("Each computer must receive this approval by ") == true)
    }

    @Test func replacingCardBytesInvalidatesBothControlsEvenWithTheSameID() throws {
        let grant = try recording("use-mixed")
        let first = try review(of: grant)
        var changed = grant
        var card = try #require(grant["card"] as? Object)
        var computers = try #require(card["computers"] as? [Object])
        computers[0]["name"] = "Orchard"
        computers[0]["name_source"] = "paired"
        card["computers"] = computers
        changed["card"] = card
        let replacement = try review(of: changed)
        #expect(first.asksTheSame(as: replacement))
        #expect(first != replacement)

        let host = Host(nowMs: requestCreatedAtMs)
        host.show(first)
        let stale = host.buttons
        try #require(host.labels == [approve, decline])
        host.show(replacement)
        stale.forEach { $0.sendActions(for: .touchUpInside) }
        #expect(host.approved.isEmpty && host.declined.isEmpty)
        try host.tap(approve)
        try host.tap(decline)
        expectExact(host.approved, replacement)
        expectExact(host.declined, replacement)
    }

    @Test func busyDisabledAndSettledControlsStayStaleAfterReopening() throws {
        let review = try verified("use-mixed")
        let host = Host(nowMs: requestCreatedAtMs)
        host.show(review)

        let inactive: [GrantReviewView.DisplayState] = [
            .busy, .disabled("Not ready"), .outcome("Approved"), .error("Answer unavailable")
        ]
        for state in inactive {
            let stale = host.buttons
            try #require(stale.count == 2)
            host.view.setDisplayState(state)
            #expect(host.labels.isEmpty)
            stale.forEach { _ = $0.accessibilityActivate() }
            host.view.setDisplayState(.pending)
            stale.forEach { $0.sendActions(for: .touchUpInside) }
            #expect(host.approved.isEmpty && host.declined.isEmpty)
        }

        let stale = host.buttons
        try #require(stale.count == 2)
        host.view.invalidate()
        #expect(host.labels.isEmpty)
        stale.forEach { $0.sendActions(for: .touchUpInside) }
        #expect(host.approved.isEmpty && host.declined.isEmpty)
    }

    @Test func unregisteredReviewIsDeclineOnlyAndForwardsItsValue() throws {
        let review = try verified("use-mixed")
        let host = Host(nowMs: requestCreatedAtMs)
        host.show(review)
        let stale = try host.button(approve)
        host.view.setDisplayState(.declineOnly("Approval unavailable"))

        #expect(host.labels == [decline])
        stale.sendActions(for: .touchUpInside)
        try host.tap(decline)
        expectExact(host.declined, review)
        #expect(host.approved.isEmpty)
    }

    @Test func unreadableDeclineDoesNotUseAnOldReviewAndStopsAtReviewExpiry() throws {
        let review = try verified("use-mixed")
        let host = Host(nowMs: requestCreatedAtMs)
        host.show(review)
        let stale = host.buttons
        try #require(stale.count == 2)
        var unreadableDeclines = 0
        host.view.showUnreadable(reviewExpiresAtMs: requestCreatedAtMs + 1, state: .pending) { unreadableDeclines += 1 }

        #expect(host.labels == [decline])
        #expect(host.text(in: host.view.headingView).contains("The phone can't read this request."))
        #expect(host.text(in: host.view.permissionExpiryView).isEmpty)
        #expect(host.text(in: host.view.deliveryDeadlineView).isEmpty)
        stale.forEach { $0.sendActions(for: .touchUpInside) }
        #expect(host.approved.isEmpty && host.declined.isEmpty && unreadableDeclines == 0)
        let liveDecline = try host.button(decline)
        try host.tap(decline)
        #expect(unreadableDeclines == 1)

        host.clock.nowMs += 1
        liveDecline.sendActions(for: .touchUpInside)
        #expect(unreadableDeclines == 1)
        #expect(host.labels.isEmpty)
    }

    @Test func noReviewExpiryMeansNoCountdownAndNoReviewCutoff() throws {
        let review = try verified("use-mixed")
        let host = Host(nowMs: deliveryDeadlineMs)
        host.show(review)
        #expect(host.text(in: host.view.headingView) == [review.title])
        #expect(host.labels == [approve, decline])
        try host.tap(approve)
        expectExact(host.approved, review)

        host.view.setDisplayState(.deadlinePassed("Delivery deadline passed"))
        #expect(host.labels == [decline])
        #expect(host.text(in: host.view.statusView) == ["Delivery deadline passed"])
    }

    enum Cutoff: CaseIterable, Sendable { case review, delivery, permission, futureIssue }

    @Test(arguments: Cutoff.allCases)
    func appliesEachCutoffAtItsExactMillisecondOnRenderAndTap(_ cutoff: Cutoff) throws {
        let review = try verified("use-mixed", withPermissionExpiry: cutoff == .permission)
        #expect(review.issuedAtMs == issuedAtMs)
        #expect(review.permissions[0].record.deliverUntilMs == deliveryDeadlineMs)
        #expect(review.permissions[0].record.endsAtMs == (cutoff == .permission ? permissionExpiryMs : nil))
        let reviewExpiry = cutoff == .review ? requestCreatedAtMs + 60_000 : nil
        let instant: Int64 = switch cutoff {
        case .review: requestCreatedAtMs + 60_000
        case .delivery: deliveryDeadlineMs
        case .permission: permissionExpiryMs
        case .futureIssue: issuedAtMs - 300_000
        }
        let canApprove: [Bool] = switch cutoff {
        case .review, .permission: [true, false, false]
        case .delivery: [true, true, false]
        case .futureIssue: [false, true, true]
        }

        let host = Host(nowMs: instant)
        for (index, nowMs) in [instant - 1, instant, instant + 1].enumerated() {
            host.clock.nowMs = nowMs
            host.show(review, expiresAtMs: reviewExpiry)
            var expected = canApprove[index] ? [approve] : []
            if cutoff != .review || index == 0 { expected.append(decline) }
            #expect(host.labels == expected)
        }

        let (lastValid, invalid): (Int64, Int64) = switch cutoff {
        case .review, .permission: (instant - 1, instant)
        case .delivery: (instant, instant + 1)
        case .futureIssue: (instant, instant - 1)
        }
        host.clock.nowMs = lastValid
        host.show(review, expiresAtMs: reviewExpiry)
        try host.tap(approve)
        expectExact(host.approved, review)
        let shownApprove = try host.button(approve)

        // The injected time crosses the boundary before the caller refreshes the screen.
        host.clock.nowMs = invalid
        #expect(host.labels == [approve, decline])
        if cutoff == .review {
            for time in [invalid, invalid + 1] {
                for label in [approve, decline] {
                    host.clock.nowMs = lastValid
                    host.show(review, expiresAtMs: reviewExpiry)
                    let retained = try host.button(label)
                    host.clock.nowMs = time
                    retained.sendActions(for: .touchUpInside)
                    #expect(host.labels.isEmpty)
                }
            }
            #expect(host.declined.isEmpty)
        } else {
            shownApprove.sendActions(for: .touchUpInside)
            #expect(host.labels == [decline])
            try host.tap(decline)
            expectExact(host.declined, review)
        }
        expectExact(host.approved, review)
    }

    @Test func refreshingTheCountdownDoesNotReplaceLiveControls() throws {
        let review = try verified("use-mixed")
        let host = Host(nowMs: requestCreatedAtMs)
        host.show(review, expiresAtMs: deliveryDeadlineMs)
        let primary = try host.button(approve)
        host.clock.nowMs += 60_000
        host.view.refreshTime()
        #expect(host.text(in: host.view.headingView).contains("Request expires in 9 min"))
        #expect(try host.button(approve) === primary)
        // A review can stay open for days; its line then counts hours.
        host.show(review, expiresAtMs: host.clock.nowMs + 86_400_000)
        #expect(host.text(in: host.view.headingView).contains("Request expires in 24 h"))
        try host.tap(approve)
        expectExact(host.approved, review)
    }

    @Test(arguments: [false, true])
    func countdownKeepsTheBounceAtBothEndsOfALongReview(mounted: Bool) async throws {
        let host = Host(nowMs: requestCreatedAtMs)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = mounted ? UIWindow(windowScene: scene) : nil
        defer {
            // Let UIKit finish hiding the window with its root still attached.
            if let window {
                window.isHidden = true
                previous?.makeKey()
            }
        }
        if let window {
            window.frame = scene.screen.bounds
            window.rootViewController = host.controller
            window.makeKeyAndVisible()
            try await readTestProgress("The review window did not finish appearing") { host.controller.hasAppeared }
            window.layoutIfNeeded()
            try #require(host.view.window === window)
        }
        host.show(try verified("keep-existing-37-rows"), expiresAtMs: deliveryDeadlineMs)
        host.layout()
        let scroll = host.view.bodyScrollView
        let end = scroll.contentSize.height - scroll.bounds.height
        try #require(end > 0)
        for offset in [-60, end + 60] {
            scroll.contentOffset.y = offset
            try #require(abs(scroll.contentOffset.y - offset) < 1)
            host.clock.nowMs += 60_000
            host.view.refreshTime()
            host.layout()
            #expect(abs(scroll.contentOffset.y - offset) < 1)
        }
        #expect(host.text(in: host.view.headingView).contains("Request expires in 8 min"))
    }

    /// A list that goes on under the question or the buttons fades there, and
    /// its first and last rows are clear once they are in full view.
    @Test func aLongListFadesOnlyWhereItGoesOn() throws {
        let host = Host(nowMs: requestCreatedAtMs)
        host.show(try verified("keep-existing-37-rows"), expiresAtMs: deliveryDeadlineMs)
        host.layout()
        let scroll = host.view.bodyScrollView
        let (top, bottom) = (host.view.topFade, host.view.bottomFade)
        #expect(top.alpha == 0 && bottom.alpha == 1)
        // UIKit rounds frames and offsets to pixels.
        #expect(abs(top.frame.minY - scroll.frame.minY) < 0.5 && abs(bottom.frame.maxY - scroll.frame.maxY) < 0.5)
        #expect(top.frame.minY >= host.view.headingView.frame.maxY)
        scroll.contentOffset.y = 300
        #expect(top.alpha == 1 && bottom.alpha == 1)
        host.scrollToEnd()
        #expect(top.alpha == 1 && bottom.alpha < 0.05)

        // With little room the question and the buttons scroll with the list.
        let small = Host(nowMs: requestCreatedAtMs, size: CGSize(width: 402, height: 280))
        small.show(try verified("keep-existing-37-rows"), expiresAtMs: deliveryDeadlineMs)
        small.layout()
        small.view.bodyScrollView.contentOffset.y = 300
        #expect(small.view.topFade.alpha == 0 && small.view.bottomFade.alpha == 0)
    }

    @Test func renamingAComputerPreservesTheOpenDetailsAndVisiblePermission() throws {
        var wire = try recording("keep-existing-37-rows")
        let host = Host(nowMs: requestCreatedAtMs)
        host.show(try review(of: wire))
        try host.openDetails()
        host.scrollTo(try host.permissionRow("19/37"), topInset: 8)
        let scroll = host.view.bodyScrollView
        let offset = scroll.contentOffset.y
        try #require(offset > 0 && !host.selectableText.isEmpty)
        let stale = host.buttons
        var card = try #require(wire["card"] as? Object)
        var computers = try #require(card["computers"] as? [Object])
        computers[0]["name"] = "Workshop"
        computers[0]["name_source"] = "paired"
        card["computers"] = computers
        wire["card"] = card
        host.show(try review(of: wire))
        host.layout()
        #expect(host.text(in: scroll).contains("Workshop ‹10000000›"))
        #expect(!host.selectableText.isEmpty)
        #expect(abs(scroll.contentOffset.y - offset) < 1)
        stale.forEach { $0.sendActions(for: .touchUpInside) }
        #expect(host.approved.isEmpty && host.declined.isEmpty)
    }

    @Test func theResultIsVisibleAboveTheListEvenWhenTheButtonsWereNotPinned() throws {
        let host = Host(nowMs: requestCreatedAtMs, size: CGSize(width: 402, height: 280))
        host.show(try verified("keep-existing-37-rows"), expiresAtMs: deliveryDeadlineMs)
        host.scrollToEnd()
        try #require(host.view.bodyScrollView.contentOffset.y > 0)
        host.view.setDisplayState(.outcome("Declined."))
        host.layout()
        let result = try #require(host.labelsIn(host.view).first { $0.text == "Declined." })
        let frame = result.convert(result.bounds, to: host.view)
        #expect(!frame.isEmpty && host.view.bounds.contains(frame))
        let first = try host.permissionRow("1/37")
        #expect(frame.maxY <= first.convert(first.bounds, to: host.view).minY)
        #expect(host.buttons.isEmpty)
    }

    @Test func largestTextLeavesTheWholeWordPermissionsRoomToFit() async throws {
        let host = Host(nowMs: requestCreatedAtMs, category: .accessibilityExtraExtraExtraLarge)
        let review = try verified("keep-existing-37-rows")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, category: .accessibilityExtraExtraExtraLarge,
                                             make: { host.controller }) { _, _ in
            host.controller.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            host.show(review, expiresAtMs: deliveryDeadlineMs)
            host.layout()
            let button = try host.button("Keep all 37 permissions, then verify it’s you")
            let label = try #require(host.labelsIn(button).first { $0.text == button.accessibilityLabel })
            try #require(label.traitCollection.preferredContentSizeCategory == .accessibilityExtraExtraExtraLarge)
            let word = ("permissions" as NSString).size(withAttributes: [.font: try #require(label.font)]).width
            #expect(label.bounds.width >= word)
        }
    }

    @Test(arguments: [false, true])
    func matchingNamesIdentifyOnlyDistinctHoldersAndAppsBeforeApproval(largest: Bool) throws {
        let otherAgent = "agent-second-" + String(repeating: "z", count: 48)
        let names = DrawnPermission.Names(
            holders: ["agent-example": ("Scout", "directory"), otherAgent: ("Scout", "directory")],
            subjects: ["github_app:20418": ("Helper", "directory"), "github_app:20419": ("Helper", "directory"),
                       "github_app:20420": ("Editor", "directory")])
        let review = try rebuilt("use-mixed", names: names) { payload in
            var rows = try #require(payload["rows"] as? [Object])
            // Same repository, first with a different app, then a different Fonso.
            rows[1]["resource"] = rows[0]["resource"]
            rows[1]["subject"] = ["kind": "bot", "id": "github_app:20419"]
            var third = rows[1]
            third["holder"] = ["kind": "agent", "agent_id": otherAgent]
            third["subject"] = ["kind": "bot", "id": "github_app:20420"]
            payload["rows"] = rows + [third]
        }
        let host = Host(nowMs: requestCreatedAtMs, size: CGSize(width: 320, height: 700),
                        category: largest ? .accessibilityExtraExtraExtraLarge : .large)
        host.show(review)
        host.layout()
        let expected = [["agent-example", "github_app:20418"], ["agent-example", "github_app:20419"], [otherAgent]]
        for (index, ids) in expected.enumerated() {
            let row = try host.permissionRow("\(index + 1)/3")
            let labels = host.text(in: row)
            #expect(labels.first == (index == 2 ? "Scout · Editor" : "Scout · Helper"))
            #expect(labels.contains("Fonso ID"))
            #expect(labels.contains("App ID") == (index < 2))
            let displayed = host.selectableText.filter { $0.isDescendant(of: row) }
            #expect(displayed.compactMap(\.text) == ids)
            for value in displayed {
                #expect(value.isSelectable && !value.isEditable && !value.isScrollEnabled)
                #expect(value.bounds.width > 0 && value.bounds.height > 0)
                #expect(value.convert(value.bounds, to: row).maxY <= row.bounds.height + 1)
                #expect(value.sizeThatFits(CGSize(width: value.bounds.width, height: .greatestFiniteMagnitude)).height <= value.bounds.height + 1)
            }
        }
        try host.tap(approve)
        expectExact(host.approved, review)
    }

    @Test func repeatedIdentitiesStayCompactAndDetailsPairEachLabelWithItsIdentifierInReadingOrder() throws {
        let review = try verified("use-mixed")
        let host = Host(nowMs: requestCreatedAtMs)
        host.show(review)
        #expect(host.permissionRows.count == 2)
        #expect(host.selectableText.isEmpty)
        try host.openDetails()
        let ids = ["github.group.read", "github.group.change", "github.group.send", "github.commit.check_runs", "github.commit.check_runs"]
        let titles = ["Group · Read", "Group · Change", "Group · Send", "Action · List checks on a commit", "Action · List checks on a commit"]
        let entries = host.selectableText.filter { ids.contains($0.text) }
        #expect(entries.compactMap(\.text) == ids)
        for (entry, title) in zip(entries, titles) {
            let parent = try #require(entry.superview)
            #expect(host.text(in: parent).contains(title))
        }
    }

    @Test func groupHeadingsFollowEffectsAndExtraActionsKeepTheirOwnLabels() throws {
        let review = try rebuilt("use-mixed") { payload in
            var rows = try #require(payload["rows"] as? [Object])
            var groups = try #require(rows[0]["groups"] as? [Object])
            let send = try #require(groups.firstIndex { $0["effect"] as? String == "send" })
            groups[send]["label"] = "Read"
            groups.append(["id": "github.group.read.more", "digest": String(repeating: "3", count: 64),
                           "label": "Read more", "effect": "read"])
            rows[0]["groups"] = groups.sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
            var actions = try #require(rows[0]["actions"] as? [Object])
            actions[0]["label"] = "Read"
            rows[0]["actions"] = actions
            payload["rows"] = rows
        }
        let host = Host(nowMs: requestCreatedAtMs)
        host.show(review)

        let first = try host.permissionRow("1/2")
        let second = try host.permissionRow("2/2")
        #expect(host.text(in: first) == ["agent-example · github_app:20418", "1/2", "Repository", "example-org/repo-00",
                                        "Read", "Read", "Read more", "Change", "Change", "Send", "Read", "Can read", "Read",
                                        "Applies on", "Unknown computer ‹10000000›", "Unknown computer ‹20000000›"])
        #expect(host.text(in: second) == ["agent-example · github_app:20418", "2/2", "Repository", "example-org/repo-01",
                                         "Can read", "List checks on a commit",
                                         "Applies on", "Unknown computer ‹10000000›", "Unknown computer ‹20000000›"])
    }

    @Test func repeatedStandardEffectStillHasAHeadingAndKeepsBothGroups() throws {
        let review = try rebuilt("use-one-repository") { payload in
            var rows = try #require(payload["rows"] as? [Object])
            var groups = try #require(rows[0]["groups"] as? [Object])
            groups.append(["id": "github.group.read.more", "digest": String(repeating: "4", count: 64),
                           "label": "Read", "effect": "read"])
            rows[0]["groups"] = groups.sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
            payload["rows"] = rows
        }
        let host = Host(nowMs: requestCreatedAtMs)
        host.show(review)
        let row = try host.permissionRow("1/1")
        // The group words come just before the row's last field, Applies on.
        #expect(host.text(in: row).suffix(9) == ["Read", "Read", "Read", "Change", "Change", "Send", "Send",
                                                "Applies on", "Unknown computer ‹10000000›"])
    }

    @Test func detailsKeepFullEscapedIdentifiersAndDigestsSelectable() throws {
        let root = "/work/" + String(repeating: "long", count: 40) + "/50% off|*"
        let escaped = "/work/" + String(repeating: "long", count: 40) + "/50%25 off%7C%2A"
        let replaces = String(repeating: "a", count: 32)
        let review = try rebuilt("use-one-repository") { payload in
            var rows = try #require(payload["rows"] as? [Object])
            rows[0]["holder"] = ["kind": "project", "project_root": root]
            rows[0].removeValue(forKey: "resource")
            payload["rows"] = rows
            payload["replaces"] = [replaces]
            payload["expires_at_ms"] = permissionExpiryMs
        }
        let host = Host(nowMs: requestCreatedAtMs, size: CGSize(width: 320, height: 700))
        host.show(review, expiresAtMs: deliveryDeadlineMs)
        let row = try host.permissionRow("1/1")
        #expect(host.text(in: row).contains(root + " · github_app:20418"))
        #expect(!host.text(in: row).contains("Whole subject") && !host.text(in: row).contains("Scope"))
        #expect(host.text(in: host.view.permissionExpiryView).first?.hasPrefix("Permission expires ") == true)
        #expect(review.rows[0].holder.id == root)
        #expect(review.permissions[0].says.replaces == [replaces])
        #expect(host.selectableText.isEmpty)

        try host.openDetails()
        #expect(host.text(in: host.view).contains("Permission issuer"))
        #expect(host.text(in: host.view).contains("Record issuer"))
        let identifiers = host.selectableText.map(\.text)
        #expect(identifiers.filter { $0 == review.permissions[0].says.issuer }.count == 2)
        #expect(identifiers.contains(replaces) && identifiers.contains(review.permissions[0].record.grantID)
                && identifiers.contains(review.permissions[0].served.payloadDigest))
        #expect(identifiers.contains("project:\(escaped)|bot:github_app:20418|*"))
        #expect(identifiers.contains("10000000000000000000000000000000"))
        let entry = try #require(review.rows[0].sets.first)
        #expect(identifiers.contains(entry.id) && identifiers.contains(entry.digest))
        let literal = try #require(host.selectableText.first { $0.text == root })
        #expect(literal.isSelectable && !literal.isEditable && !literal.isScrollEnabled)
        #expect(literal.bounds.height > (literal.font?.lineHeight ?? 0) * 2)

        // One with a character that nobody can see is never drawn. It can only be declined.
        let wire = try wire("use-one-repository") { payload in
            var rows = try #require(payload["rows"] as? [Object])
            rows[0]["holder"] = ["kind": "project", "project_root": "/work/\u{202E}"]
            payload["rows"] = rows
        }
        try BatchFixtures().expectUnreadable(served(wire))
    }

    @Test func v1ActionsAndComputerNamesAreVisibleWithoutOpeningDetails() throws {
        let v1Grant = try firstVersion()
        let review = try review(of: v1Grant)
        let host = Host(nowMs: requestCreatedAtMs)
        host.show(review)
        let texts = host.text(in: host.view.bodyScrollView)
        #expect(texts.contains("Can read") && texts.contains("List notes"))
        #expect(texts.contains("Study computer ‹10000000›"))
        #expect(!texts.contains("Action groups"))

        var wire = try recording("use-mixed")
        var card = try #require(wire["card"] as? Object)
        var computers = try #require(card["computers"] as? [Object])
        for index in computers.indices {
            computers[index]["name"] = "Orchard"
            computers[index]["name_source"] = "paired"
            computers[index]["clash"] = true
        }
        card["computers"] = computers
        wire["card"] = card
        host.show(try self.review(of: wire))
        // Each row's Applies on and the card's computer list keep the names apart.
        let pair = ["Orchard ‹10000000›", "Orchard ‹20000000›"]
        #expect(host.text(in: host.view.bodyScrollView).filter { $0.hasPrefix("Orchard") } == pair + pair + pair)
    }

    enum Viewport: CaseIterable, Sendable {
        case portrait, landscape, largestText

        var size: CGSize {
            switch self {
            case .portrait, .largestText: CGSize(width: 402, height: 874)
            case .landscape: CGSize(width: 874, height: 340)
            }
        }

        var category: UIContentSizeCategory { self == .largestText ? .accessibilityExtraExtraExtraLarge : .large }
    }

    @Test(arguments: Viewport.allCases)
    func oneScrollReachesTheLastRowComputersAndChoicesWithoutMovingOnTick(_ viewport: Viewport) async throws {
        let review = try verified("keep-existing-37-rows")
        let host = Host(nowMs: requestCreatedAtMs, size: viewport.size, category: viewport.category)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        // Let UIKit finish hiding the window with its root still attached.
        defer { window.isHidden = true; previous?.makeKey() }
        window.frame = CGRect(origin: .zero, size: viewport.size)
        window.traitOverrides.preferredContentSizeCategory = viewport.category
        window.rootViewController = host.controller
        window.makeKeyAndVisible()
        try await readTestProgress("The review window did not finish appearing") { host.controller.hasAppeared }
        window.layoutIfNeeded()
        try #require(host.view.traitCollection.preferredContentSizeCategory == viewport.category)
        host.show(review, expiresAtMs: deliveryDeadlineMs)
        host.layout()
        let scroll = host.view.bodyScrollView
        let choices = host.view.choicesView
        let heading = host.view.headingView
        let pinned = viewport == .portrait
        #expect(choices.isDescendant(of: scroll) == !pinned)
        #expect(heading.isDescendant(of: scroll) == !pinned)
        if pinned { #expect(scroll.bounds.height >= host.view.safeAreaLayoutGuide.layoutFrame.height / 2) }
        #expect(host.scrollViews.filter(\.isScrollEnabled) == [scroll])
        #expect(host.permissionRows.compactMap(\.accessibilityIdentifier) == (1...37).map { "grantReview.permission.\($0)/37" })

        let middle = try host.permissionRow("19/37")
        host.scrollTo(middle, topInset: 12)
        let offset = scroll.contentOffset
        let middleFrame = middle.convert(middle.bounds, to: host.view)
        #expect(offset.y > 0)
        host.clock.nowMs += 60_000
        host.view.refreshTime()
        host.layout()
        #expect(host.text(in: heading).contains("Request expires in 9 min"))
        #expect(try host.permissionRow("19/37") === middle)
        #expect(middle.convert(middle.bounds, to: host.view) == middleFrame)
        #expect(scroll.contentOffset == offset)

        let last = try host.permissionRow("37/37")
        let resource = try #require(host.labelsIn(last).first { $0.text == "example-org/repo-00" })
        host.scrollTo(resource, topInset: 8)
        #expect(scroll.bounds.contains(resource.convert(resource.bounds, to: scroll)))
        for id in ["10000000", "20000000"] {
            // The card's computer list follows every row, so take the last match.
            let computer = try #require(host.labelsIn(scroll).last { $0.text == "Unknown computer ‹\(id)›" })
            host.scrollTo(computer, topInset: 8)
            #expect(scroll.bounds.contains(computer.convert(computer.bounds, to: scroll)))
        }
        let allow = try host.button("Keep all 37 permissions, then verify it’s you")
        let decline = try host.button(self.decline)
        if pinned {
            #expect(scroll.frame.minY >= heading.frame.maxY)
            #expect(scroll.frame.maxY <= choices.convert(choices.bounds, to: host.view).minY)
        } else {
            let bottom = last.convert(last.bounds, to: scroll).maxY
            #expect(allow.convert(allow.bounds, to: scroll).minY > bottom)
            host.scrollTo(allow, topInset: 8)
            #expect(scroll.bounds.contains(allow.convert(allow.bounds, to: scroll)))
            host.scrollTo(decline, topInset: 8)
            #expect(scroll.bounds.contains(decline.convert(decline.bounds, to: scroll)))
        }
    }

    @Test func renderRecordedReviewsForComparison() throws {
        let idiom = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "phone"
        guard let output = try TestRenders.folder("grant-review/\(idiom)") else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        let keep = try verified("keep-existing-37-rows")
        let mixed = try verified("use-mixed")
        let one = try verified("use-one-repository")
        let v1Grant = try firstVersion()
        let v1 = try review(of: v1Grant)
        for (size, category) in [("large", UIContentSizeCategory.large), ("ax5", .accessibilityExtraExtraExtraLarge)] {
            for (name, review) in [("first", keep), ("mixed", mixed), ("one", one), ("v1", v1), ("mixed-dark", mixed)] {
                window.overrideUserInterfaceStyle = name.hasSuffix("dark") ? .dark : .light
                let requester = name == "first" || name == "one" ? "Credential Vault asks" : "Service Connections asks"
                let asker = AskAsker(title: requester, creature: nil, tint: .neutral)
                let host = Host(nowMs: requestCreatedAtMs, size: window.bounds.size, category: category, asker: asker)
                window.rootViewController = host.controller
                window.makeKeyAndVisible()
                host.show(review, expiresAtMs: name == "v1" ? requestCreatedAtMs + 60_000 : deliveryDeadlineMs)
                window.layoutIfNeeded()
                try saveCapture(window, at: output, name: "\(size)-\(name)")
                if name == "first" {
                    if category.isAccessibilityCategory {
                        host.scrollTo(try host.permissionRow("37/37"), topInset: 12)
                        try saveCapture(window, at: output, name: "\(size)-last-row")
                    }
                    host.view.bodyScrollView.contentOffset.y = 1_050
                    try saveCapture(window, at: output, name: "\(size)-scrolled")
                    window.overrideUserInterfaceStyle = .dark
                    window.layoutIfNeeded()
                    try saveCapture(window, at: output, name: "\(size)-scrolled-dark")
                    window.overrideUserInterfaceStyle = .light
                    host.scrollToEnd()
                    try saveCapture(window, at: output, name: "\(size)-last")
                } else if name == "mixed" {
                    let details = try host.openDetails()
                    host.scrollTo(details, topInset: 52)
                    try saveCapture(window, at: output, name: "\(size)-details")
                }
            }
            let batch = try recordedBatch()
            for name in ["batch", "batch-dark"] {
                window.overrideUserInterfaceStyle = name.hasSuffix("dark") ? .dark : .light
                let asker = AskAsker(title: "Credential Vault asks", creature: nil, tint: .neutral)
                let issued = batch.issuedAtMs
                let host = Host(nowMs: issued, size: window.bounds.size, category: category, asker: asker)
                window.rootViewController = host.controller
                window.makeKeyAndVisible()
                host.show(batch, expiresAtMs: issued + 120_000)
                window.layoutIfNeeded()
                try saveCapture(window, at: output, name: "\(size)-\(name)")
                host.scrollToEnd()
                try saveCapture(window, at: output, name: "\(size)-\(name)-last")
            }
        }
    }
}

private extension GrantReviewViewTests {
    typealias Object = [String: Any]

    /// The card with the five saved permissions that Approvals recorded.
    func recordedWire() throws -> Object {
        let root = try ConfigurationSamples.dictionary("grant-card-batch-v1/cases.json")
        let walk = try #require(root["approved"] as? Object)
        let get = try #require(walk["get"] as? Object)
        let reply = try #require(get["reply"] as? Object)
        return try #require(reply["result"] as? Object)
    }

    func recordedBatch() throws -> PermissionCard {
        let wire = try recordedWire()
        let batch = try #require(PermissionCard(wire: wire, vault: nil))
        try #require(batch.permissions.count == 5)
        return batch
    }

    /// Each of the five on a card of its own.
    func recordedPermissions() throws -> [PermissionCard] {
        let grant = try #require(recordedWire()["grant"] as? Object)
        let entries = try #require(grant["records"] as? [Object])
        try #require(entries.count == 5)
        return try entries.map(review(of:))
    }

    /// A served card around this body, from the service that has made the permission.
    func served(_ grant: Object) throws -> Object {
        let bytes = try #require((grant["payload_b64url"] as? String).flatMap(Base64URL.decode))
        let issuer = try #require(object(bytes)["issuer"] as? String)
        var wire = try BatchFixtures().wire(grant, issuer: issuer)
        // The card has no end of its own, so that each test sees only the end it's about.
        wire["expiresAtMs"] = nil
        return wire
    }

    func review(of grant: Object) throws -> PermissionCard {
        let wire = try served(grant)
        return try #require(PermissionCard(wire: wire, vault: nil))
    }

    func fixture(_ set: String) throws -> Object {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try object(Data(contentsOf: fixtures.appendingPathComponent("Fixtures/\(set)/cases.json")))
    }

    /// One recorded secret or saved-key render, verified by the production reader.
    func secretsReview(_ name: String, mode: String) throws -> PermissionCard {
        let samples = try SignedSample.rendered()
        let sample = try #require(samples.first { $0.name == "grant-secrets-v1/valid.json \(name) \(mode)" }).object()
        return try #require(PermissionCard(wire: sample, vault: nil))
    }

    /// Where a label's text starts inside a permission row, to compare reading order.
    func top(_ text: String, in row: UIView, _ host: Host) throws -> CGFloat {
        let label = try #require(host.labelsIn(row).first { $0.text == text }, "Missing \(text)")
        return label.convert(label.bounds, to: row).minY
    }

    /// Labels in the order VoiceOver visits them: a container's
    /// `accessibilityElements` when it lists them, otherwise its subviews in order.
    func spokenLabels(_ view: UIView) -> [UILabel] {
        guard !view.isHidden else { return [] }
        if let label = view as? UILabel { return label.isAccessibilityElement ? [label] : [] }
        let children = view.accessibilityElements?.compactMap { $0 as? UIView } ?? view.subviews
        return children.flatMap { spokenLabels($0) }
    }

    func recording(_ name: String) throws -> Object {
        let sample = try fixture("grant-card-v2.3")
        let cases = try #require(sample["cases"] as? [Object])
        let entry = try #require(cases.first { $0["case"] as? String == name })
        return try grant(from: entry)
    }

    /// A permission in the first version of its form.
    func firstVersion() throws -> Object {
        let cases = try #require(fixture("grant-card-v2.3")["cases"] as? [Object])
        return try grant(from: #require(cases.first { $0["case"] as? String == "v1-main-paired-desktop-approve" }), "operator_get_pending")
    }

    func grant(from entry: Object, _ read: String = "get") throws -> Object {
        let get = try #require(entry[read] as? Object)
        let reply = try #require(get["reply"] as? Object)
        let result = try #require(reply["result"] as? Object)
        return try #require(result["grant"] as? Object)
    }

    /// The body of a recorded card with its payload edited, signed and drawn again.
    func wire(_ name: String, names: DrawnPermission.Names = .init(), edit: (inout Object) throws -> Void) throws -> Object {
        let grant = try recording(name)
        let bytes = try #require((grant["payload_b64url"] as? String).flatMap(Base64URL.decode))
        var payload = try object(bytes)
        try edit(&payload)
        return try BatchFixtures.signed(payload, issuedAtMs: issuedAtMs, deliverUntilMs: deliveryDeadlineMs, names: names)
    }

    func rebuilt(_ name: String, names: DrawnPermission.Names = .init(),
                 edit: (inout Object) throws -> Void) throws -> PermissionCard {
        try review(of: wire(name, names: names, edit: edit))
    }

    func saveCapture(_ window: UIWindow, at folder: URL, name: String) throws {
        let capture = try UIKitComparison.capture(window)
        try capture.png.write(to: folder.appendingPathComponent("\(name).png"))
    }

    /// `withPermissionExpiry` gives it an end of its own that is earlier than the delivery deadline.
    func verified(_ name: String, withPermissionExpiry: Bool = false) throws -> PermissionCard {
        guard withPermissionExpiry else { return try review(of: recording(name)) }
        return try rebuilt(name) { $0["expires_at_ms"] = permissionExpiryMs }
    }

    func object(_ bytes: Data) throws -> Object {
        try #require(try JSONSerialization.jsonObject(with: bytes) as? Object)
    }

    func expectExact(_ values: [PermissionCard], _ review: PermissionCard) { #expect(values == [review]) }

    @MainActor final class Clock {
        var nowMs: Int64
        init(_ nowMs: Int64) { self.nowMs = nowMs }
    }

    @MainActor final class Host {
        let clock: Clock
        let view: GrantReviewView
        let controller: ApprovalCardTestHost
        var approved: [PermissionCard] = []
        var declined: [PermissionCard] = []

        init(nowMs: Int64, size: CGSize = CGSize(width: 402, height: 874), category: UIContentSizeCategory = .large,
             asker: AskAsker? = nil) {
            let clock = Clock(nowMs)
            self.clock = clock
            view = GrantReviewView(clock: { clock.nowMs }, ownerCheck: .faceID)
            view.traitOverrides.preferredContentSizeCategory = category
            controller = ApprovalCardTestHost(view, asker: asker)
            controller.view.frame = CGRect(origin: .zero, size: size)
            layout()
        }

        func show(_ card: PermissionCard, expiresAtMs: Int64? = nil) {
            view.show(card, reviewExpiresAtMs: expiresAtMs, state: .pending,
                      onApprove: { [weak self] in self?.approved.append(card) },
                      onDecline: { [weak self] in self?.declined.append(card) })
        }

        var buttons: [AskPageButton] { descendants(of: view.choicesView, type: AskPageButton.self) }
        var labels: [String] { buttons.compactMap(\.accessibilityLabel) }
        var selectableText: [ApprovalLiteralText] { descendants(of: view, type: ApprovalLiteralText.self) }
        var scrollViews: [UIScrollView] { descendants(of: view, type: UIScrollView.self) }
        var permissionRows: [UIView] {
            descendants(of: view.bodyScrollView, type: AskPageColumn.self).filter {
                $0.accessibilityIdentifier?.hasPrefix("grantReview.permission.") == true
            }
        }

        func labelsIn(_ section: UIView) -> [UILabel] { descendants(of: section, type: UILabel.self) }
        func text(in section: UIView) -> [String] { labelsIn(section).compactMap(\.text) }

        func permissionRow(_ index: String) throws -> UIView {
            try #require(permissionRows.first { $0.accessibilityIdentifier == "grantReview.permission.\(index)" })
        }

        func layout() {
            controller.view.layoutIfNeeded()
            view.layoutIfNeeded()
        }

        func scrollTo(_ target: UIView, topInset: CGFloat) {
            layout()
            let scroll = view.bodyScrollView
            let top = target.convert(target.bounds, to: scroll).minY - topInset
            let maximum = max(0, scroll.contentSize.height - scroll.bounds.height)
            scroll.setContentOffset(CGPoint(x: 0, y: min(max(0, top), maximum)), animated: false)
            layout()
        }

        func scrollToEnd() {
            layout()
            let scroll = view.bodyScrollView
            scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)), animated: false)
            layout()
        }

        @discardableResult
        func openDetails() throws -> AskPageButton {
            layout()
            let button = try #require(descendants(of: view.bodyScrollView, type: AskPageButton.self)
                .first { $0.accessibilityLabel == "Details" })
            UIView.performWithoutAnimation { button.sendActions(for: .touchUpInside) }
            layout()
            return button
        }

        func button(_ label: String) throws -> AskPageButton {
            try #require(buttons.first { $0.accessibilityLabel == label })
        }

        func tap(_ label: String) throws {
            view.layoutIfNeeded()
            let control = try button(label)
            #expect(control.isEnabled && !control.bounds.isEmpty)
            control.sendActions(for: .touchUpInside)
        }

        private func descendants<T: UIView>(of root: UIView, type: T.Type) -> [T] {
            ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { descendants(of: $0, type: type) }
        }
    }
}

private extension PermissionCard {
    var issuedAtMs: Int64 { permissions[0].record.issuedAtMs }
    var computerIDs: [String] { says[0].computers.map(\.machineID) }
}
