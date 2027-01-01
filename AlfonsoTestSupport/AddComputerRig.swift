import CryptoKit
import Foundation
import os
import LocalAuthentication
import SignedKit
@testable import SubcFed
import SubcFedTestSupport
import Synchronization
import Testing
@testable import Alfonso
@testable import AlfonsoBase

/// The account service and a new computer for tests of adding one. The requests are built and the answers read by the connection library, and
/// the shared rules are the real ones; only the network, the exchange's cryptography and the person's check are made up.
final class AddComputerService: AddComputerCalls {
    /// Its JSON is made once and never changed.
    enum Reply: @unchecked Sendable { case json(Int, [String: Any]), empty, notSent, unknown }

    static let request = "01ARZ3NDEKTSV4RRFFQ69G5FB0", account = "01ARZ3NDEKTSV4RRFFQ69G5FAV"
    /// This phone and the key that the account has for it.
    static let phone = String(repeating: "5a", count: 32), phoneKey = "01ARZ3NDEKTSV4RRFFQ69G5FAW"
    static let now: Int64 = 1_798_740_000_000
    static let keys = ["agreement": hex(Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation),
                       "signing": hex(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation),
                       "machine": hex(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)]
    static let first = Data(#"{"v":1,"run":"AA"}"#.utf8)

    private struct State: Sendable {
        var asked: [String] = []
        var bodies: [String: [Data]] = [:]
        /// Answers that take the place of the usual one, once each.
        var instead: [String: [Reply]] = [:]
        /// What the phone asks and never gets through with.
        var unreachable: Set<String> = []
        var network = ["kind": "same"]
        var addState = "ready"
        var declined: [String] = []
        /// Whose signature it asks for.
        var signer = (device: AddComputerService.phone, key: AddComputerService.phoneKey)
    }

    private let state = Synchronization.Mutex(State())

    /// What was asked, in its order: `take`, `messages/1`, `read/1`, `challenge` and so on.
    var asked: [String] { state.withLock { $0.asked } }
    func bodies(_ name: String) -> [Data] { state.withLock { $0.bodies[name] ?? [] } }
    func answer(_ name: String, with replies: Reply...) { state.withLock { $0.instead[name, default: []] += replies } }
    func isElsewhere(_ city: String, _ country: String) { state.withLock { $0.network = ["kind": "other", "city": city, "country": country] } }
    func isNeverReached(with name: String) { state.withLock { _ = $0.unreachable.insert(name) } }
    func setAddState(_ new: String) { state.withLock { $0.addState = new } }
    func asksFor(device: String = phone, key: String = phoneKey) { state.withLock { $0.signer = (device, key) } }
    /// The requests that the phone has declined at the service.
    var declined: [String] { state.withLock { $0.declined } }
    /// Called before each answer, so that something can happen while the phone waits for it.
    private let before = Synchronization.Mutex<(@Sendable (String) async -> Void)?>(nil)
    func beforeEachAnswer(_ happens: (@Sendable (String) async -> Void)?) { before.withLock { $0 = happens } }

    func serviceNow() -> Int64 { Self.now }

    func send<Value>(_ call: DeviceAddCall<Value>) async -> AddComputerAnswer<Value> {
        await Task.yield()
        let name = Self.name(call.path, call.body)
        if let before = before.withLock({ $0 }) { await before(name) }
        let reply = state.withLock { state -> Reply in
            state.asked.append(name)
            if name == "decline", let id = call.path.firstMatch(of: /[0-9A-Z]{26}/) { state.declined.append(String(id.output)) }
            if let body = call.body { state.bodies[name, default: []].append(body) }
            if state.unreachable.contains(name) { return .notSent }
            if var waiting = state.instead[name], !waiting.isEmpty {
                let next = waiting.removeFirst()
                state.instead[name] = waiting
                return next
            }
            return Self.usual(name, call.body, state)
        }
        let answer: (Data, Int)
        switch reply {
        case let .json(status, object): answer = ((try? JSONSerialization.data(withJSONObject: object)) ?? Data(), status)
        case .empty: answer = (Data(), 204)
        case .notSent: return .notSent
        case .unknown: return .unknown
        }
        guard let read = try? call.decodeReply(answer.0, statusCode: answer.1) else { return .unknown }
        return switch read {
        case let .success(value): .done(value)
        case let .refused(no): .refused(no)
        }
    }

    private static func name(_ path: String, _ body: Data?) -> String {
        let rest = path.replacingOccurrences(of: "/v1/device/adds", with: "").replacing(/\/[0-9A-Z]{26}/, with: "")
        if rest.hasPrefix("?after=") { return "read/" + rest.dropFirst(7).prefix(1) }
        let object = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        return switch rest {
        case "": "list"
        case "/messages": "messages/\(object?["n"] ?? 0)"
        case "/challenge": "challenge/\(object?["action"] ?? "")"
        default: String(rest.dropFirst())
        }
    }

    private static func usual(_ name: String, _ body: Data?, _ state: State) -> Reply {
        func message(_ number: Int, _ text: String) -> Reply {
            .json(200, ["request_id": request, "state": "taken", "expires_at_ms": "\(now + 600_000)", "network": state.network,
                        "messages": [["n": number, "body": FedAppAttestCodec.base64URLEncode(Data(text.utf8))]]])
        }
        switch name {
        case "take": return taken(request)
        case "messages/1", "messages/3": return .json(200, ["n": 1])
        case "read/1": return message(2, "second")
        case "read/3": return message(4, "fourth")
        case "challenge/approve", "challenge/cancel":
            let asked = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            return (try? .json(200, challenge(name == "challenge/approve" ? "approve" : "cancel", network: asked?["network"] as? String ?? "same",
                                              signer: state.signer))) ?? .unknown
        case "approve": return .json(200, ["add": add(state.addState, network: state.network["kind"] as? String ?? "")])
        case "cancel": return .json(200, ["add": add("cancelled", network: "same")])
        case "list": return .json(200, ["adds": [add(state.addState, network: "same")]])
        default: return .empty
        }
    }

    static func taken(_ request: String) -> Reply {
        .json(200, ["request_id": request, "m0": FedAppAttestCodec.base64URLEncode(first), "expires_at_ms": "\(now + 600_000)"])
    }

    private static func add(_ state: String, network: String) -> [String: Any] {
        ["request_id": request, "account": account, "device_id": keys["agreement"]!, "name": "Juniper studio", "platform": "macos", "network": network,
         "state": state, "approved_at_ms": "\(now)", "works_at_ms": "\(network == "other" ? now + 600_000 : now)",
         "approved_by": ["device_id": String(repeating: "5a", count: 32), "name": "iPhone"]]
    }

    private static func challenge(_ action: String, network: String, signer: (device: String, key: String)) throws -> [String: Any] {
        let wait = network == "other" ? "600000" : "0", hash = hex(Data(SHA256.hash(data: first)))
        let fingerprint = try DeviceApprovalFingerprint(roster: .pair, ed25519Hex: keys["signing"]!, x25519Hex: keys["agreement"]!,
                                                        machineEd25519Hex: keys["machine"]!).hex
        let metadata = hex(Data(SHA256.hash(data: Data(#"{"name":"Juniper studio","platform":"macos"}"#.utf8))))
        let tag = action == "approve" ? "ck-phone-device-add-v1" : "ck-phone-device-add-cancel-v1", (phone, key) = signer
        let id = "01ARZ3NDEKTSV4RRFFQ69G5FAX", nonce = String(repeating: "A", count: 43), ends = "\(now + 300_000)"
        return ["challenge_id": id, "nonce": nonce, "expires_at_ms": ends, "account": account, "lifecycle_generation": "3", "request_id": request,
                "action": action, "name": "Juniper studio", "platform": "macos", "network": network, "wait_ms": wait, "m0_sha256": hash,
                "target_approval_fingerprint": fingerprint, "approver_device_id": phone, "approver_generation": "2", "actor_key_id": key,
                "transcript": [tag, "account.cortexkit.io", account, "3", request, hash, fingerprint, metadata, network, wait, phone, "2", key, id,
                               nonce, ends].joined(separator: "|")]
    }

    static func hex(_ bytes: Data) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
}

/// Says what the exchange was told, in place of its sealed messages.
final class FakeAddExchange: AddComputerExchanging {
    var decisions: [AddExchange.Decision] = []
    var receipt = AddExchange.Receipt.stored
    var readFailure: AddExchange.Failure?
    private(set) var saidNo = false
    /// Another one for each code of the new computer.
    var runs = "run"
    /// The computer says that it's in this account already.
    var enrollment: (account: String, id: String)?

    func run(of first: Data) throws(AddExchange.Failure) -> Data { Data(runs.utf8) }
    func begin(request: String, first: Data) throws(AddExchange.Failure) -> Data { Data("m1".utf8) }
    func read(_ second: Data) throws(AddExchange.Failure) -> (about: AddExchange.About, challenge: Data) {
        if let readFailure { throw readFailure }
        let keys = AddComputerService.keys
        let member = enrollment.map { #","member":{"account":"\#($0.account)","enrollmentID":"\#($0.id)"}"# } ?? ""
        let about = Data("""
        {"deviceKey":"\(keys["agreement"]!)","ed25519":"\(keys["signing"]!)","machineID":"\(String(repeating: "7", count: 32))",\
        "machineKey":"\(keys["machine"]!)","name":"Juniper studio","platform":"macos"\(member)}
        """.utf8)
        return (try! JSONDecoder().decode(AddExchange.About.self, from: about), Data("prove".utf8))
    }
    func prepare(_ decision: AddExchange.Decision) throws(AddExchange.Failure) -> Data? {
        decisions.append(decision)
        return decision.computers.isEmpty ? nil : Data("statement".utf8)
    }
    func approve() throws(AddExchange.Failure) -> Data { Data("yes".utf8) }
    func decline() throws(AddExchange.Failure) -> Data {
        saidNo = true
        return Data("no".utf8)
    }
    func receipt(_ fourth: Data) throws(AddExchange.Failure) -> AddExchange.Receipt { receipt }
    func statements(signature: Data) throws(AddExchange.Failure) -> Data { Data("statements".utf8) }
}

/// Counts how often the person is asked. All signatures of one yes have to come under one look.
final class LooksAtThePerson: ContextualApprovalSigner, @unchecked Sendable {
    private let key = P256.Signing.PrivateKey(), lock = NSLock()
    private var contexts: [ObjectIdentifier] = []
    var looks: Int { lock.withLock { Set(contexts).count } }
    func used(_ context: LAContext) { lock.withLock { contexts.append(ObjectIdentifier(context)) } }

    func publicKeyX963() throws(SecretFault) -> Data { key.publicKey.x963Representation }
    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data { throw .signingKeyUnavailable(.authenticationRefused) }
    func sign(_ bytes: Data, context: ApprovalAuthenticationContext) async throws(SecretFault) -> Data {
        used(context.value)
        return (try? key.signature(for: bytes).derRepresentation) ?? Data()
    }
}

@MainActor final class AddComputerRig {
    /// What a driver has begun can still ask its rig after the test, so none goes away.
    private static var all: [AddComputerRig] = []
    let service = AddComputerService(), exchange = FakeAddExchange(), look = LooksAtThePerson()
    let folder: URL
    let settings = UserDefaults(suiteName: "adding-\(UUID().uuidString)")!
    var personSaysYes = true
    /// The signing step asks away from the main thread.
    private let passcode = OSAllocatedUnfairLock(initialState: true)
    var hasPasscode: Bool {
        get { passcode.withLock { $0 } }
        set { passcode.withLock { $0 = newValue } }
    }
    var key: (known: Bool, other: Bool) = (true, false)
    var registered = 0
    var peers = [AddComputerPeer(id: String(repeating: "8", count: 64), name: "Den", statement: .init(machineID: String(repeating: "9", count: 32), pairingID: "pair:1"))]
    /// What each connected computer says before the question and to the signed word, by its key. Without an entry it says nothing.
    var ready: [String: Bool] = [:], answers: [String: [AddComputerTold]] = [:]
    /// Whether the new computer connects with the phone.
    var newOneConnects = false
    /// Who got the signed word from the phone itself, and whether the account had been given the yes by then.
    private(set) var toldDirectly: [(computer: String, statements: String, isApproved: Bool)] = []
    private(set) var takenIn: [String] = [], takenInIDs: [String] = [], takenOut: [String] = [], putAway: [String] = []
    /// The computer stands in the phone's list, and the page doesn't know it yet.
    var whileTakingIn: () async -> Void = {}
    /// The notices in the bell, where a test has them.
    var notices: AddedComputers?
    /// The enrollments in the account's signed list. Nil when it can't be read.
    var enrolled: [String]? = []
    var isInFront = true, timesAway = 0
    /// What the check does before the person has passed it, and how many of the checks the app had given up by then.
    var whileChecking: () async -> Void = {}
    private(set) var checksGivenUp = 0
    private(set) var exits: [AddComputerDriver.Exit] = []
    private var steady: UInt64 = 0
    private let software = SubcFedTestSupport.SoftwareDeviceApprovalSigner()

    /// `sharing`: after the app was ended, with what an earlier one has stored.
    init(sharing earlier: AddComputerRig? = nil) {
        folder = earlier?.folder ?? FileManager.default.temporaryDirectory.appending(path: "adding-\(UUID().uuidString)", directoryHint: .isDirectory)
        Self.all.append(self)
    }

    var store: AddComputerStore { AddComputerStore(folder: folder) }

    func session(_ record: AddComputerRecord? = nil, _ notice: AddedComputer? = nil) -> AddComputerSession {
        let look = look, software = software
        let signing = AddComputerSigning(
            hasPasscode: { [passcode] in passcode.withLock { $0 } },
            accountKey: { [weak self] _ in await self?.accountKey() ?? .ended(.noAnswer) },
            computersKey: { look },
            isForThisPhone: { $0.signerDeviceID.rawValue == AddComputerService.phone && $0.signerKeyID.rawValue == AddComputerService.phoneKey },
            signs: { challenge, _, check in
                look.used(check.context)
                return try software.sign(challenge)
            })
        let parts = AddComputerSession.Parts(
            phone: .init(account: .init(id: AddComputerService.account, keyID: "k1", publicKey: String(repeating: "c", count: 64)),
                         device: .init(deviceKey: String(repeating: "5a", count: 32), ed25519: String(repeating: "d", count: 64), name: "iPhone")),
            signing: signing, accountKey: { [unowned self] in key }, peers: { [unowned self] in peers },
            isInAccount: { [unowned self] id, device in enrolled.map { $0.contains(id) && device.deviceKey == AddComputerService.keys["agreement"] } },
            isOnNow: { _ in true },
            isReady: { [unowned self] in ready[$0] },
            tell: { [unowned self] in
                toldDirectly.append(($0, $1, service.asked.contains("approve")))
                guard var next = answers[$0], !next.isEmpty else { return nil }
                defer { answers[$0] = next }
                return next.removeFirst()
            },
            connected: { [unowned self] _ in
                while !newOneConnects { await Task.yield() }
                return true
            },
            isInFront: { [unowned self] in isInFront }, timesAway: { [unowned self] in timesAway },
            exchange: { [unowned self] _ in exchange },
            prover: { PhoneAppAttestProvider(computerKey: $0, service: FakePhoneAppAttestService(isSupported: false), keys: MemoryAttestKeys()) },
            takeIn: { [unowned self] computer, machineID in
                takenIn.append(computer.name)
                takenInIDs.append(machineID)
                await whileTakingIn()
                return true
            }, takeOut: { [unowned self] in
                takenOut.append($0)
                return true
            }, putAway: { [unowned self] in putAway.append($0) },
            setWanted: { [unowned self] in notices?.setWanted($0, $1) },
            reasons: ("Add the new computer", "Take it out again"), pause: { _ in await Task.yield() })
        return AddComputerSession(calls: service, store: store, tries: AddComputerTries(settings: settings), parts: parts, record: record, notice: notice)
    }

    private func accountKey() async -> AddComputerSigning.AccountKey {
        await whileChecking()
        if Task.isCancelled { checksGivenUp += 1 }
        guard personSaysYes else { return .ended(.cancelled) }
        if !key.known { (registered, key.known) = (registered + 1, true) }
        return .key(Data("key".utf8))
    }

    var time: AddComputerDriver.Time {
        AddComputerDriver.Time(steady: { [unowned self] in
            // A press right after a new page isn't meant for it, so two seconds go by between any two events.
            steady += 2_000
            return steady
        }, now: { Date(timeIntervalSince1970: Double(AddComputerService.now) / 1_000) }, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
    }

    func driver(_ what: AddPage.What = .fresh, record: AddComputerRecord? = nil, notice: AddedComputer? = nil) throws -> AddComputerDriver {
        let driver = try AddComputerDriver(what, hands: session(record, notice), camera: true, tablet: false, languages: ["en"], time: time)
        driver.onExit = { [unowned self] in exits.append($0) }
        return driver
    }

    /// Up to the question.
    func asked() async throws -> AddComputerDriver { try await asked(driver()) }

    @discardableResult
    func asked(_ driver: AddComputerDriver) async throws -> AddComputerDriver {
        if driver.page.field != .digits { driver.press(driver.page.main) }
        driver.hear(.typed(text: "4711 8302 5519"))
        _ = await WatchTestSupport.eventually { driver.page.main?.checks == true || driver.page.main?.works == true && driver.page.field == nil }
        return driver
    }
}

extension AddComputerDriver {
    func press(_ button: AddPage.Page.Button?) { if let button { hear(.pressed(button: button.number)) } }
    var title: String { page.title.plain }
}

extension SharedSentence {
    /// The sentence as one text, without the look of times and numbers.
    var plain: String {
        pieces.map { piece in
            switch piece {
            case let .words(text), let .name(text, _, _), let .quote(text, _): text
            default: "…"
            }
        }.joined()
    }
}

private struct MemoryAttestKeys: PhoneAppAttestKeyStoring {
    func load(computerKey: Data) throws -> String? { nil }
    func save(_ keyID: String, computerKey: Data) throws {}
    func delete(computerKey: Data) throws {}
}

/// Holds whoever passes until it's opened.
actor AddComputerGate {
    private var isOpen = false, held: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { held.count }
    func pass() async { if !isOpen { await withCheckedContinuation { held.append($0) } } }
    func open() {
        isOpen = true
        held.forEach { $0.resume() }
        held = []
    }
}
