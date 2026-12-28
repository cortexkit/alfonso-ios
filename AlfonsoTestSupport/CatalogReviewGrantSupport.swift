import Foundation
import SignedKit
import Testing
@testable import Alfonso

/// Agents and Projects' recordings of a review whose ticks need a signature (`catalog-option-grants-v1`).
///
/// They were made with a stand-in for Service Connections, which describes a plugin with a mere text and asks twice about the same
/// one, the second time about "assistants". No real one does, and the app refuses both. So the test's computer serves the
/// recorded review with the plugin's connection in place of the text, and with the second question about a plugin of its own and in
/// the key that Service Connections gives to a second question. The key is replaced in all requests and replies alike. Everything
/// else is as recorded, and so is every signed byte.
enum ReviewSamples {
    typealias Object = [String: Any]

    static let ada = "agent_000000000000000a", grace = "agent_000000000000000b", sam = "agent_000000000000000c"
    static let names = [ada: "Ada", grace: "Grace", sam: "Sam"]
    static let first = "alfonsos", second = "alfonsos-2"
    static let plugin = "@cortexkit/plugin-mail", other = "@cortexkit/plugin-more-mail"

    struct Recorded {
        let request: Object
        let reply: Data

        var params: Object { request["params"] as? Object ?? [:] }
        func result() throws -> Object { try #require(BatchFixtures.object(reply)["result"] as? Object) }
    }

    static func recorded(_ file: String, _ name: String) throws -> Recorded {
        let bytes = try Data(contentsOf: SignedSample.fixtures.appendingPathComponent("catalog-option-grants-v1/\(file).json"))
        let cases = try #require(JSONSerialization.jsonObject(with: bytes) as? [Object])
        let one = try #require(cases.first { $0["case"] as? String == name }, "\(name)")
        func text(_ member: String) throws -> Data {
            Data(try #require(one[member] as? String).replacingOccurrences(of: #""assistants""#, with: #""\#(second)""#).utf8)
        }
        return Recorded(request: try BatchFixtures.object(text("request_bytes")), reply: try text("reply_bytes"))
    }

    /// The recorded review as a real Service Connections would have it.
    static func review(_ change: (inout Object) throws -> Void = { _ in }) throws -> Object {
        try real(recorded("review", "two-sections-with-grants").result(), change)
    }

    static func real(_ recorded: Object, _ change: (inout Object) throws -> Void = { _ in }) throws -> Object {
        var review = recorded
        let packages = try #require(review["packages"] as? [Object])
        try #require(packages.count == 1)
        review["packages"] = packages + [packages[0].merging(["name": other, "parents": [plugin]]) { $1 }]
        review["sections"] = [["module_id": "plexus", "label": "Plugins", "facts": [plugin, other].map { name in
            ["package": name, "version": "1.0.0", "choices": [Any](), "needs": [Any](), "update": NSNull(), "warnings": [Any](),
             "connector": ["name": name == plugin ? "Mail" : "More mail", "url": "https://mail.example.com/mcp", "tools": "from_server"]] as Object
        }] as Object]
        try changePicks(of: &review) { sections in
            try #require(sections.count == 2)
            sections[1]["kind"] = "alfonso"
            sections[1]["package"] = other
        }
        try change(&review)
        return review
    }

    static func changePicks(of review: inout Object, _ change: (inout [Object]) throws -> Void) throws {
        var sections = try #require((review["picks"] as? Object)?["sections"] as? [Object])
        try change(&sections)
        review["picks"] = ["sections": sections]
    }

    static func bytes(_ review: Object) throws -> Data { try JSONSerialization.data(withJSONObject: review) }

    static func framed(_ result: Object) throws -> ConfigConsentClient.Reply { try ChoiceSamples.framed(result) }

    /// The recorded answer for these ticks. It's made from the one for all three.
    static func picked(_ selections: [String: [String]], signatureList: Bool = true, reviewID: String? = nil) throws -> Object {
        var reply = try recorded("picked-grants", "ticked-fonsos").result()
        let holders = [first: selections[first] ?? [], second: selections[second] ?? []]
        reply["grants"] = try #require(reply["grants"] as? [Object]).filter { grant in
            let row = ((grant["card"] as? Object)?["rows"] as? [Object])?.first
            guard let id = (row?["holder"] as? Object)?["id"] as? String, let section = grant["section"] as? String else { return false }
            return holders[section]?.contains(id) == true
        }
        reply["selections"] = selections
        reply["signatureList"] = signatureList
        if let reviewID { reply["review_id"] = reviewID }
        return reply
    }

    /// The parameters of an apply without what differs with another key.
    static func unsigned(_ params: Object) throws -> Object {
        var params = params
        params["grant_containers"] = try #require(params["grant_containers"] as? [Object]).map { one in
            var one = one
            var container = try BatchFixtures.object(#require((one["container_b64url"] as? String).flatMap(Base64URL.decode)))
            try #require(container["signature"] as? String != nil && container["signer"] is Object)
            (container["signature"], container["signer"]) = (nil, nil)
            one["container_b64url"] = container
            return one
        }
        return params
    }

    /// A review that asks about this many Fonsos in its two sections, each with a permission of their own. One section alone can't promise
    /// more than one signature can be over.
    static func review(fonsos count: Int) throws -> Object {
        try review { review in
            try changePicks(of: &review) { sections in
                let numbers = Array(1...count), half = count / 2
                for (index, own) in [numbers.prefix(half), numbers.dropFirst(half)].enumerated() {
                    let ids = own.map { String(format: "agent_%016x", $0) }
                    sections[index]["options"] = ids.map { ["id": $0, "label": "Fonso \($0.suffix(3))"] }
                    sections[index]["max"] = ids.count
                    var grant = try #require(sections[index]["grant"] as? Object)
                    grant["records"] = zip(own, ids).map { number, id in
                        ["grant_id": String(format: "%032x", number), "holders": [id: ["holder": ["agent_id": id, "kind": "agent"]]]] as Object
                    }
                    sections[index]["grant"] = grant
                }
            }
        }
    }
}

/// The review of an installation on a phone with one paired computer, "Studio": the app's own store, model, keys and library, and a
/// clock that moves.
@MainActor
final class ReviewPhone {
    let phone = ChoicePhone()
    /// The moment at which the review was recorded.
    let clock = MovableClock(Date(timeIntervalSince1970: 0.1))
    let store: CatalogReviewStore
    let model: CatalogReviewDecisionModel
    let package: CatalogPackageID
    private let offer: CatalogReviewOffer
    static let account = "test"
    static let studio = ConfigConsentClient.sampleComputer

    var client: ConfigConsentClient { phone.client }

    init(requestKeys: [String] = [], passcode: Bool = true,
         ticksPause: @escaping @Sendable (Duration) async throws -> Void = { _ in }) throws {
        let clock = clock, client = phone.client
        package = CatalogPackageID(kind: "plugin", name: ReviewSamples.plugin)
        var keys = requestKeys
        store = CatalogReviewStore(nowMilliseconds: { Int((clock.now.timeIntervalSince1970 * 1_000).rounded()) },
                                   makeRequestKey: { keys.isEmpty ? UUID().uuidString : keys.removeFirst() })
        let computer = CatalogInstalledStore.Computer(publicKey: Self.studio, client: client)
        store.setLiveBindings(accountID: Self.account, computers: [computer])
        let listed = try JSONSerialization.data(withJSONObject: ["schema": "ck-catalog-browse/v1", "packages": [
            ["kind": package.kind, "name": package.name, "latest_version": "1.0.0"],
        ]])
        let browse = try CatalogBrowseResult(packages: CatalogBrowseDecoder.decode(listed).packages, state: .complete, isStale: false)
        let nothing = try CatalogInstalledAnswer.decode(JSONSerialization.data(withJSONObject: [
            "packages": [Any](), "updates": ["complete": true, "checkedAtMs": 700],
        ]))
        let installed = CatalogInstalledSnapshot(answer: nothing, freshness: .current)
        let support = CatalogReviewOffer.Support(canReview: true, canReadSource: true, canCompare: true)
        offer = try #require(CatalogReviewOffer.select(package: package, browse: browse, readers: [
            .init(binding: computer.installedBinding(accountID: Self.account), snapshot: installed, support: support),
        ]))
        var signingKeys = PermissionSigningKeys(registry: phone.registry)
        signingKeys.hasPasscode = { passcode }
        model = CatalogReviewDecisionModel(
            accountID: Self.account, link: .init(package: package, title: "Mail"), store: store, browse: { browse },
            computerNames: { [Self.studio: "Studio"] },
            reader: { binding, support in .init(binding: binding.installed, snapshot: installed, support: support) },
            signingKeys: signingKeys, ticksPause: ticksPause)
    }

    /// This phone's names for both computers of the recordings.
    let names = CatalogUseNames(computers: [studio: "studio", "laptop": "home-pc"],
                                machineIDs: [studio: "1" + String(repeating: "0", count: 31), "laptop": "2" + String(repeating: "0", count: 31)])

    /// The computer knows this phone's key, and the review is on the page.
    func open(_ review: ReviewSamples.Object? = nil, registers: Bool = true) async throws {
        if registers { try await phone.register() }
        await client.script(.catalogReviewPrepare, try ReviewSamples.framed(review ?? ReviewSamples.review()))
        await (try #require(model.open(offer))).value
        try #require(ready != nil, "\(model.state)")
    }

    var ready: CatalogReviewDecisionModel.Ready? {
        if case let .ready(ready) = model.state { return ready }
        return nil
    }

    /// Ticks these, and waits for what the computer says about them. It answers as recorded.
    func tick(_ selections: [String: [String]], signatureList: Bool = true) async throws {
        let all = [ReviewSamples.first: [String](), ReviewSamples.second: []].merging(selections) { $1 }
        await client.script(.catalogReviewPickedGrants, try ReviewSamples.framed(ReviewSamples.picked(all, signatureList: signatureList)))
        model.setSelections(selections, displayed: model.displayID)
        try await answered()
    }

    func answered() async throws {
        try await readTestProgress("The question about the ticks wasn't answered: \(model.signing.review.ticks)") {
            model.signing.review.ticks != .reading
        }
    }

    /// The press on the button that signs, as the page makes it from what it shows.
    func press(isInFront: @escaping @MainActor () -> Bool = { true }) async throws {
        let shown = try #require(model.toSign)
        await (try #require(model.approve(signing: shown, reason: "Install", isInFront: isInFront), "\(String(describing: model.signingBlocker))")).value
    }

    /// Runs this while the system asks the person who they are, on the main actor, and then lets them go on.
    func whileAsked(_ action: @escaping @MainActor @Sendable () -> Void) {
        phone.approvalMaker.onSignature = {
            if Thread.isMainThread { MainActor.assumeIsolated(action) } else { DispatchQueue.main.sync { MainActor.assumeIsolated(action) } }
        }
    }

    /// The person takes this long until they've verified that it's them.
    func takes(_ seconds: TimeInterval) { phone.approvalMaker.onSignature = { [clock] in clock.advance(seconds) } }

    var signatures: Int { phone.approvalMaker.signatures }
    func calls(_ operation: FedOperation) async -> [ReviewSamples.Object] {
        await client.calls(operation).map { $0.mapValues { $0 as Any } }
    }
    func applied() async -> [ReviewSamples.Object] { await calls(.catalogReviewApplyChecked) }
    var pending: CatalogReviewStore.Pending? { store.pending(for: package, accountID: Self.account) }
}
