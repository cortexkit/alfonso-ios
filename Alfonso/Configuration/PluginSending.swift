import Foundation
import Observation
import SignedKit

/// Brings signed permissions for plugins to Approvals, once the rest of a Save is with the computer. Nobody is asked and nothing is signed.
///
/// The list is read again before that, and each plugin that isn't as the person saw it stays behind. The others still go: each container
/// counts by itself. Only what Approvals' answer proves is turned on after this. A change whose answer is lost is never sent a second time.
@MainActor
@Observable
final class PluginSending: RecordSigning {
    enum Result: Equatable {
        /// Approvals has it. It can keep an earlier container of the same permission, and then that one counts.
        case taken(container: String)
        /// The list shows that it counts on all computers.
        case alreadyOn
        /// It hasn't gone out and never will. The person has to sign again, for this reason.
        case outdated(String)
        /// It hasn't gone out, and can still go later.
        case held(String)
        /// It was refused, or nobody knows what became of it.
        case failed(String)
    }

    private let signature: PluginSigning.Signature
    private let fonso: String
    private let phone: PluginSigning.Phone
    private let page: PluginSigning.Page
    /// What still goes out, by the order of the signature.
    private var going: [String]
    private var results: [String: Result] = [:]

    /// `asked` are the plugins to send. Others of the same signature stay behind.
    init(_ signature: PluginSigning.Signature, only asked: [String], for fonso: String, on computer: PermissionsComputer,
         phone: PluginSigning.Phone, page: PluginSigning.Page) {
        (self.signature, self.fonso, self.phone, self.page) = (signature, fonso, phone, page)
        going = signature.packages.filter(asked.contains)
        super.init(.turnOn, on: computer, keys: phone.keys, prepared: signature.prepared, signed: signature.signed)
    }

    /// What became of each of them.
    func run() async -> [String: Result] {
        await sendAgain()
        // Nothing else is ever said of those that the answer or the list has proven.
        if case let .stopped(line, _) = stage {
            let canStillGo = signed.map { !$0.mayHaveArrived } ?? false
            for package in going where results[package] == nil { results[package] = canStillGo ? .held(line) : .failed(line) }
        }
        return results
    }

    override var now: Date { phone.now() }
    override var sendsLostRecordsAgain: Bool { false }
    override var tooManyLine: String { ConfigurationWords.tooManyPlugins }

    // MARK: What goes out

    override func readAgain() async -> Bool {
        guard await page.readAgain() else { return false }
        // Later the list only says what has arrived.
        guard signed?.mayHaveArrived != true else { return true }
        for package in going where !page.isWanted(package) {
            results[package] = isOnEverywhere(package) ? .alreadyOn : .outdated(PermissionSigningWords.changed)
        }
        going.removeAll { results[$0] != nil }
        return true
    }

    override func standing() -> Standing { going.isEmpty ? .changed : .same }
    override func watch() -> @Sendable () -> Bool { page.watch(going) }
    override func isOvertaken(_ line: String) async {
        for package in going { results[package] = .outdated(line) }
    }

    /// The library's own parameters. If something of the signature stays behind, they're made without it.
    override func params(of publish: RecordsToPublish) -> String? {
        guard publish.containers.count == signature.packages.count else { return nil }
        if going == signature.packages { return publish.params }
        guard var params = try? JSONSerialization.jsonObject(with: Data(publish.params.utf8)) as? [String: Any] else { return nil }
        params["containers_b64url"] = zip(signature.packages, publish.containers).filter { going.contains($0.0) }.map(\.1)
        if let names = params["subject_names"] as? [String: Any] { params["subject_names"] = names.filter { going.contains($0.key) } }
        return (try? JSONSerialization.data(withJSONObject: params)).map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: What has arrived

    override var wanted: Set<String> { Set(going) }

    override func wanted(for places: Set<Int>, in body: Data) -> Set<String> {
        guard let publish = signed?.publish, publish.containers.count == signature.packages.count,
              publish.ids.count == signature.packages.count else { return [] }
        var found: Set<String> = []
        for place in places where signature.packages.indices.contains(place) && going.contains(signature.packages[place]) {
            let package = signature.packages[place], sent = publish.containers[place]
            guard isPermission(sent, for: package) else { continue }
            let stays = PermissionsPrepare.stays(for: publish.ids[place], body)
            // The computer may keep the same permission that somebody has signed before, but no other one.
            if let stays, Self.payload(of: stays) != Self.payload(of: sent) { continue }
            results[package] = .taken(container: stays ?? sent)
            found.insert(package)
        }
        return found
    }

    override func wantedProvenByList(ids: [String]) -> Set<String> { Set(going.filter(isOnEverywhere)) }

    override func areTaken(_ wanted: Set<String>) {
        // The others have the container that the answer has named.
        for package in wanted where results[package] == nil { results[package] = .alreadyOn }
    }

    private func isOnEverywhere(_ package: String) -> Bool {
        guard let row = page.listed(package) else { return false }
        return row.shared && row.problem == nil && row.state == ConfigurationWire.AccessState.granted.rawValue
    }

    /// What a container allows, as text that is covered by its signature.
    private static func payload(of container: String) -> String? {
        guard let data = Base64URL.decode(container),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["payload"] as? String
    }

    /// Whether a container is for exactly this plugin and this Fonso.
    private func isPermission(_ container: String, for package: String) -> Bool {
        guard let data = Self.payload(of: container).flatMap(Base64URL.decode),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = payload["rows"] as? [[String: Any]], rows.count == 1,
              let subject = rows[0]["subject"] as? [String: Any], let holder = rows[0]["holder"] as? [String: Any] else { return false }
        return subject["id"] as? String == package && holder["agent_id"] as? String == fonso
    }
}
