import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// From the code to the new computer in the phone's list, with the real shared rules.
@MainActor @Suite(.serialized) struct AddComputerDriverTests {
    private typealias Service = AddComputerService

    @Test func oneYesAddsTheComputerAndTellsTheOthers() async throws {
        let rig = AddComputerRig(), driver = try await rig.asked()
        #expect(driver.title == "Add “Juniper studio” to your computers?")
        #expect(driver.page.rows.map { $0.name.plain } == ["Den", "This phone"])
        #expect(rig.look.looks == 0, "nobody is asked before the press")
        #expect(rig.service.asked == ["take", "messages/1", "read/1", "challenge/approve"])

        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.title == "“Juniper studio” is added" && rig.service.asked.contains("statement") })
        #expect(rig.look.looks == 1)
        let after = Array(rig.service.asked.dropFirst(4))
        // The phone asks for the receipt while its yes is still on the way, and this service gives it at once. So only the end has a fixed place.
        #expect(Set(after) == ["messages/3", "read/3", "statement", "approve"] && after.count == 4 && after.last == "approve", "\(after)")
        let said = try #require(rig.exchange.decisions.last)
        #expect(said.computers.count == 1 && said.near && said.replaces == nil && said.nowMs == Service.now)
        await driver.settleOwn()
        #expect(rig.takenIn == ["Juniper studio"] && rig.takenOut.isEmpty)
        #expect(!rig.exchange.saidNo)

        // Nothing is left to do, but the page is still open.
        var isGone = false
        driver.onEnd = { isGone = true }
        #expect(driver.isOver)
        driver.press(driver.page.main)
        #expect(rig.exits == [.close] && !isGone)
        driver.hear(.closed)
        #expect(isGone)
    }

    /// The other computers fetch the statements when the account tells them of the approval. Two requests that leave together can change places.
    @Test func theApprovalWaitsForTheStatements() async throws {
        let rig = AddComputerRig(), driver = try await rig.asked(), gate = AddComputerGate()
        rig.service.beforeEachAnswer { if $0 == "statement" { await gate.pass() } }
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { await gate.waiting == 1 })
        await WatchTestSupport.settle()
        #expect(!rig.service.asked.contains("approve"))
        await gate.open()
        try #require(await WatchTestSupport.eventually { driver.title == "“Juniper studio” is added" })
        #expect(rig.service.asked.suffix(2) == ["statement", "approve"])
    }

    /// The connected computers hear it from the phone, too, and say how they take it.
    @Test func eachConnectedComputerSaysHowItTakesTheNewOne() async throws {
        let rig = AddComputerRig(), den = try #require(rig.peers.first?.id)
        rig.answers[den] = try [#"{"state":"waiting","reason":"person"}"#, #"{"state":"refused","reason":"removed"}"#].map {
            try JSONDecoder().decode(AddComputerTold.self, from: Data($0.utf8))
        }
        let driver = try await rig.asked()
        #expect(rig.toldDirectly.isEmpty)
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.page.rows.first?.says?.plain == "didn’t take it" },
                     "\(driver.title ?? ""), \(driver.page.rows.map { $0.says?.plain }), told \(rig.toldDirectly), over \(driver.isOver)")
        #expect(rig.toldDirectly.map(\.computer) == [den, den], "asked again while somebody there has to say it, and not after a no")
        #expect(rig.toldDirectly.allSatisfy { $0.statements == "statements" && $0.isApproved }, "nobody holds it before the service has taken the yes")
        #expect(driver.page.texts.contains { $0.plain.contains("press Continue") })
        rig.newOneConnects = true
        #expect(await WatchTestSupport.eventually { !driver.page.texts.contains { $0.plain.contains("press Continue") } })
    }

    @Test func aComputerThatCantTakeTheWordStandsApart() async throws {
        let rig = AddComputerRig(), den = try #require(rig.peers.first?.id)
        rig.ready[den] = false
        let driver = try await rig.asked()
        #expect(driver.page.rows.isEmpty && driver.page.below.contains { $0.plain.hasPrefix("Not connected with Den") }, "\(driver.page.below.map(\.plain))")
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.title == "“Juniper studio” is added" })
        #expect(rig.exchange.decisions.last?.computers.isEmpty == true && rig.toldDirectly.isEmpty)
    }

    /// Every reply that Connected Devices has recorded for these two calls.
    @Test func theRecordedRepliesOfAComputerAreRead() throws {
        let folder = AppStoresPlacesTestsHelpers.root.appending(path: "AlfonsoTests/Fixtures/computer-approval-v1/ops.json")
        let calls = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: folder)) as? [[String: Any]])
        var told: [String: AddComputerTold] = [:]
        for call in calls {
            let request = try #require(call["request"] as? [String: Any]), reply = try JSONSerialization.data(withJSONObject: try #require(call["reply"]))
            guard request["method"] as? String == FedOperation.computerApprovalDeliver.rawValue else { continue }
            #expect((request["params"] as? [String: Any])?["statements"] is String)
            told[try #require(call["name"] as? String)] = try JSONDecoder().decode(AddComputerTold.self, from: reply)
        }
        #expect(told.count == 9)
        #expect(Set(told.filter(\.value.isOpen).keys) == ["waiting for account", "waiting for a person"])
        #expect(told["waiting for the time"]?.worksAt == 1_798_744_014_085)
        #expect(told["granted"] == AddComputerTold(state: "granted", reason: nil, worksAt: nil))
    }

    @Test func withoutAReceiptNothingIsApproved() async throws {
        let rig = AddComputerRig(), driver = try await rig.asked()
        rig.exchange.receipt = .notStored(.storage)
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { rig.service.asked.contains("decline") })
        #expect(!rig.service.asked.contains("approve") && !rig.service.asked.contains("statement"))
        #expect(driver.page.texts.first?.plain == "“Juniper studio” couldn’t save it. See whether its disk is full.")
        await driver.settleOwn()
        #expect(rig.takenIn.isEmpty && rig.store.load().isEmpty)
        #expect(driver.page.main?.label.plain == "Type again" && driver.page.field == nil)
        driver.press(driver.page.main)
        #expect(driver.page.field == .digits)
    }

    @Test func aPhoneThatHasNeverApprovedMakesItsKeyUnderTheSameLook() async throws {
        let rig = AddComputerRig()
        rig.key = (false, false)
        let driver = try await rig.asked()
        #expect(!rig.service.asked.contains("challenge/approve"), "the service has nothing to prepare for a phone without a key")
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { rig.service.asked.contains("approve") })
        #expect(rig.registered == 1 && rig.look.looks == 1)
        #expect(rig.service.asked.filter { $0 == "challenge/approve" }.count == 1)
    }

    @Test func aNoAndAClosedPageEndTheRequest() async throws {
        for closes in [false, true] {
            let rig = AddComputerRig(), driver = try await rig.asked()
            if closes { driver.hear(.closed) } else { driver.press(driver.page.second) }
            try #require(await WatchTestSupport.eventually { rig.service.asked.last == "decline" })
            #expect(rig.exchange.saidNo && rig.look.looks == 0)
            #expect(!rig.service.asked.contains("approve"))
        }
    }

    @Test func aCheckThatThePersonStopsLeavesTheQuestion() async throws {
        let rig = AddComputerRig(), driver = try await rig.asked()
        rig.personSaysYes = false
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.page.main?.works == true && rig.exchange.decisions.count == 1 })
        #expect(driver.title == "Add “Juniper studio” to your computers?")
        #expect(!rig.service.asked.contains("messages/3"))

        rig.hasPasscode = false
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.page.note != nil })
        #expect(driver.page.note?.plain.hasPrefix("This phone has no passcode") == true)
    }

    /// The service names the device and the key that it wants a signature from.
    @Test(arguments: [(String(repeating: "5b", count: 32), AddComputerService.phoneKey), (AddComputerService.phone, "01ARZ3NDEKTSV4RRFFQ69G5FC0")])
    func nobodyIsAskedForTheSignatureOfAnotherDevice(_ device: String, _ key: String) async throws {
        let rig = AddComputerRig()
        rig.service.asksFor(device: device, key: key)
        let driver = try await rig.asked()
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { rig.exchange.decisions.count == 1 && driver.page.main?.works != false })
        await WatchTestSupport.settle()
        #expect(rig.look.looks == 0)
        #expect(rig.exchange.saidNo, "the new computer hears that nothing comes of it")
        #expect(!rig.service.asked.contains("approve") && !rig.service.asked.contains("statement") && rig.takenIn.isEmpty)
    }

    @Test func aComputerFromAnotherNetworkWarnsAndIsSaidToBeFar() async throws {
        let rig = AddComputerRig()
        rig.service.isElsewhere("Frankfurt am Main", "DE")
        let driver = try await rig.asked()
        #expect(driver.page.ground == .warning)
        #expect(driver.page.texts.first?.plain.contains("Frankfurt am Main") == true)
        driver.press(driver.page.main)
        #expect(rig.look.looks == 0, "the first press only leads to the second one")
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { rig.service.asked.contains("approve") })
        #expect(rig.exchange.decisions.last?.near == false)
    }

    /// The app can end at any moment. Before the receipt nothing may be approved any more; after it the very same bytes go out again.
    @Test func anInterruptedYesIsBroughtToItsEndOrDropped() async throws {
        let rig = AddComputerRig(), driver = try await rig.asked()
        rig.service.answer("approve", with: .unknown)
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { rig.service.asked.contains("approve") })
        let record = try #require(rig.store.load().first), sent = rig.service.bodies("approve")
        #expect(record.statements != nil && record.approval == sent.first && record.name == "Juniper studio")

        let again = try rig.driver(.kept(text: #require(record.text)), record: record)
        again.hear(.woke)
        try #require(await WatchTestSupport.eventually { rig.service.bodies("approve").count == 2 && rig.service.asked.contains("statement") })
        #expect(Set(rig.service.bodies("approve")) == Set(sent))
        // The computer is taken in once the answer is back, which is later than the request that has just been seen.
        try #require(await WatchTestSupport.eventually { !rig.takenIn.isEmpty })
        await again.settleOwn()
        #expect(rig.takenIn == ["Juniper studio"])
        #expect(rig.takenInIDs == [String(repeating: "7", count: 32)], "its alerts are known before its first connection")
        #expect(rig.look.looks == 1, "nobody is asked again")
    }

    @Test func aCodeCountsOnceAndAWrongOneAsksForTheNext() async throws {
        let rig = AddComputerRig()
        rig.exchange.readFailure = .wrongCode
        let driver = try rig.driver()
        driver.press(driver.page.main)
        driver.hear(.typed(text: "471183025519"))
        try #require(await WatchTestSupport.eventually { driver.page.texts.first?.plain.hasPrefix("That code didn’t match") == true })
        #expect(driver.page.field == .digits)
        // The same request can't be tried a second time, whatever is typed.
        rig.exchange.readFailure = nil
        driver.hear(.typed(text: "471183025510"))
        try #require(await WatchTestSupport.eventually { rig.service.asked.filter { $0 == "take" }.count == 2 && driver.page.field == .digits })
        #expect(rig.service.asked.filter { $0 == "messages/1" }.count == 1)
    }

    /// The new computer says nothing about wrong digits. It ends its request, which the service may have forgotten by the time it's asked.
    @Test func aRequestThatEndsAfterTheFirstMessageHadAWrongCodeOrAnOldOne() async throws {
        let ended: [String: Any] = ["request_id": Service.request, "state": "ended", "expires_at_ms": "\(Service.now)", "messages": [Any]()]
        for reply in [Service.Reply.json(200, ended), .json(404, ["error": "add_not_found"])] {
            let rig = AddComputerRig(), driver = try rig.driver()
            rig.service.answer("read/1", with: reply)
            driver.press(driver.page.main)
            driver.hear(.typed(text: "471183025519"))
            try #require(await WatchTestSupport.eventually { driver.page.texts.first?.plain.hasPrefix("That code didn’t match") == true })
            #expect(driver.page.field == .digits)
        }

        // The camera can't misread a code, so there the code is over.
        for reply in [Service.Reply.json(200, ended), .json(404, ["error": "add_not_found"])] {
            let rig = AddComputerRig(), driver = try rig.driver()
            rig.service.answer("read/1", with: reply)
            driver.hear(.scanned(text: "https://cortexkit.io/add#4711.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"))
            try #require(await WatchTestSupport.eventually { driver.page.texts.first?.plain.hasPrefix("That code is no longer good") == true })
            #expect(driver.page.field == .scanner)
        }
    }

    /// One page can take up several codes. What the service prepared for the first one must never be signed for the second.
    @Test func theNextCodeUsesNothingOfTheOneBefore() async throws {
        let rig = AddComputerRig(), driver = try await rig.asked()
        rig.exchange.receipt = .notStored(.storage)
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.page.main?.label.plain == "Type again" })
        rig.exchange.receipt = .stored
        rig.exchange.runs = "another"
        driver.press(driver.page.main)
        try await rig.asked(driver)
        #expect(rig.service.asked.filter { $0 == "challenge/approve" }.count == 2)
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { rig.service.asked.contains("approve") })
        #expect(rig.exchange.decisions.count == 2 && rig.look.looks == 2)
    }

    /// “I'm in your account already” is the new computer's own word, and then the service approves nothing. So the account's list has to have it.
    @Test func aComputerThatSaysItIsInTheAccountHasToBeInItsList() async throws {
        for (enrolled, isBelieved) in [(["E1"], true), (["E2"], false), (nil, false)] as [([String]?, Bool)] {
            let rig = AddComputerRig(), driver = try rig.driver()
            rig.exchange.enrollment = (Service.account, "E1")
            rig.enrolled = enrolled
            driver.press(driver.page.main)
            driver.hear(.typed(text: "471183025519"))
            if isBelieved {
                try #require(await WatchTestSupport.eventually { driver.page.main?.label.plain == "Connect" })
                #expect(!rig.service.asked.contains("challenge/approve"))
            } else {
                try #require(await WatchTestSupport.eventually { rig.service.asked.contains("decline") })
                #expect(driver.page.main?.checks != true && rig.exchange.decisions.isEmpty)
            }
        }
    }

    /// When it has lost its other connections, the phone can still have it. It's neither its own earlier entry nor one that hears of it, and the
    /// connection from before isn't a press on “Continue”.
    @Test func aComputerThatThePhoneHasAlreadyIsOnlyTheNewOne() async throws {
        let rig = AddComputerRig(), key = Service.keys["agreement"]!, machine = String(repeating: "7", count: 32)
        rig.exchange.enrollment = (Service.account, "E1")
        (rig.enrolled, rig.newOneConnects) = (["E1"], true)
        rig.peers.append(AddComputerPeer(id: key, name: "Juniper studio", statement: .init(machineID: machine, pairingID: "pair:2")))
        ComputerMachineIDs.record(machine, forComputer: key)
        let driver = try await rig.asked()
        #expect(driver.page.rows.map { $0.name.plain } == ["Den", "This phone"])
        #expect(!driver.page.below.contains { $0.plain.contains("replaces") || $0.plain.hasPrefix("Not connected with") }, "\(driver.page.below.map(\.plain))")
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.title == "“Juniper studio” can connect" || driver.isOver })
        await driver.settleOwn()
        await WatchTestSupport.settle()
        #expect(rig.exchange.decisions.last?.replaces == nil && rig.exchange.decisions.last?.computers.count == 1)
        #expect(driver.page.texts.contains { $0.plain.contains("press Continue") }, "\(driver.page.texts.map(\.plain))")
        #expect(!rig.store.load().contains { $0.approval != nil }, "nobody can take back what the account never approved")
    }

    /// The question can have stood there for a while, and nobody but this phone looks at a yes that only connects.
    @Test func aComputerThatLeftTheAccountMeanwhileIsNotConnected() async throws {
        let rig = AddComputerRig()
        (rig.exchange.enrollment, rig.enrolled) = ((Service.account, "E1"), ["E1"])
        let driver = try await rig.asked()
        #expect(driver.page.main?.press == .connect)
        rig.enrolled = []
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { rig.service.asked.contains("decline") || !rig.takenIn.isEmpty })
        await driver.settleOwn()
        #expect(rig.takenIn.isEmpty && rig.exchange.decisions.isEmpty && rig.look.looks == 0)
    }

    /// The service can answer a look-up after the person has typed the next code. What the phone gives up then is the first one.
    @Test func aCodeThatWasGivenUpDoesntEndTheNextOne() async throws {
        let rig = AddComputerRig(), session = rig.session(), next = "01ARZ3NDEKTSV4RRFFQ69G5FB9", gate = AddComputerGate()
        rig.service.answer("take", with: Service.taken(next), Service.taken(Service.request))
        rig.service.beforeEachAnswer { if $0 == "take" { await gate.pass() } }
        let first = Task { await session.takeUp(digits: "4711") }
        try #require(await WatchTestSupport.eventually { await gate.waiting == 1 })
        let givenUp = Task { await session.decline(request: nil) }
        await WatchTestSupport.settle()
        rig.service.beforeEachAnswer(nil)
        #expect(await session.takeUp(digits: "4712") == .taken(request: next, endsIn: 600_000))
        // The rules ask again, because nobody has answered them yet.
        let again = Task { await session.decline(request: nil) }
        await WatchTestSupport.settle()
        await gate.open()
        _ = await (first.value, givenUp.value, again.value)
        #expect(!rig.service.declined.isEmpty && Set(rig.service.declined) == [Service.request])
    }

    /// Two checks for two questions can overlap, because a computer can go while the first stands there.
    @Test func theCheckForAnOlderQuestionDoesntHideTheNext() async throws {
        let rig = AddComputerRig(), gates = [AddComputerGate(), AddComputerGate()]
        rig.peers.append(AddComputerPeer(id: String(repeating: "7", count: 64), name: "Attic",
                                         statement: .init(machineID: String(repeating: "6", count: 32), pairingID: "pair:3")))
        let driver = try await rig.asked()
        var begun = 0
        rig.whileChecking = {
            begun += 1
            await gates[min(begun, 2) - 1].pass()
        }
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { begun == 1 })
        rig.peers.removeLast()
        driver.computersChanged()
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { begun == 2 })
        await gates[0].open()
        try #require(await WatchTestSupport.eventually { rig.checksGivenUp == 1 })
        await WatchTestSupport.settle()
        rig.peers.removeAll()
        driver.computersChanged()
        await gates[1].open()
        await WatchTestSupport.settle()
        #expect(rig.checksGivenUp == 2 && rig.takenIn.isEmpty && !rig.service.asked.contains("messages/3"))
    }

    /// The service's answer can come after the page was closed, and then nobody knows what a check would be for.
    @Test func noCheckComesUpOnceThePageIsClosed() async throws {
        let rig = AddComputerRig(), driver = try await rig.asked()
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.title == "“Juniper studio” is added" || driver.isOver })
        let looks = rig.look.looks
        let notice = AddedComputer(id: Service.request, account: Service.account, device: "ab", name: "Test Mac", allowedOn: "")
        let card = try rig.driver(.added(request: Service.request, name: "Test Mac", by: nil, worksAt: nil), notice: notice)
        rig.service.beforeEachAnswer { name in
            if name == "challenge/cancel" { await MainActor.run { card.hear(.closed) } }
        }
        card.press(card.page.main)
        try #require(await WatchTestSupport.eventually { card.waitsForThePerson })
        #expect(rig.look.looks == looks && !rig.service.asked.contains("cancel"))
        rig.service.beforeEachAnswer(nil)
        card.opens()
        try #require(await WatchTestSupport.eventually { card.title == "“Test Mac” was removed" })
        #expect(rig.look.looks == looks + 1 && !card.waitsForThePerson)
    }

    @Test func anotherDevicesComputerIsTakenBackAfterALook() async throws {
        let rig = AddComputerRig(), notice = AddedComputer(id: Service.request, account: Service.account, device: "ab", name: "Test Mac", allowedOn: "")
        let driver = try rig.driver(.added(request: Service.request, name: "Test Mac", by: "Juniper’s iPhone", worksAt: nil), notice: notice)
        #expect(driver.page.texts.first?.plain == "“Test Mac” is in your account, allowed on Juniper’s iPhone.")
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.title == "“Test Mac” was removed" })
        #expect(rig.service.asked == ["list", "list", "challenge/cancel", "cancel"])
        await driver.settleOwn()
        #expect(rig.putAway == [Service.request] && rig.takenOut == ["ab"], "the bell and this phone's own list let go of it")

        let offline = AddComputerRig()
        offline.service.answer("list", with: .notSent)
        let card = try offline.driver(.added(request: Service.request, name: "Test Mac", by: nil, worksAt: nil))
        card.press(card.page.main)
        try #require(await WatchTestSupport.eventually { card.page.note != nil })
        #expect(card.page.note?.plain == "This phone can’t reach CortexKit.")
    }
}
