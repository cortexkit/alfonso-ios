import Foundation

/// A browser sign-in belongs to one exact server address, not every
/// service on its host. The lookup never opens the address on the phone.
struct SignInStatuses: Equatable, Sendable {
    enum Status: Equatable, Sendable { case connected, notSignedIn, needsKey, unknown }

    struct Provider: Equatable, Sendable {
        let name: String
        let status: Status
        let keyForm: KeyForm?
        /// The provider's own page where a person makes the key, when the
        /// computer knows one.
        var keyPage: URL? = nil
        /// What the person should know before giving this key, in the
        /// computer's own words, such as what the vendor does with the data.
        var keyNote: String? = nil
        /// Whether voice and media would use this key, and the computer waits
        /// for the person before they may. The phone's save can't allow it.
        var waitsForMediaChoice = false
    }

    enum KeyForm: Equatable, Sendable {
        case apiKey, appStoreConnect

        struct Field: Sendable {
            enum Kind: String, Sendable { case text, file }

            let name: String
            let kind: Kind
            let label: String
            let maxBytes: Int

            fileprivate func matches(_ raw: Any) -> Bool {
                guard let object = raw as? [String: Any],
                      object.count == 4,
                      let name = object["name"] as? String, name.utf8.elementsEqual(self.name.utf8),
                      let kind = object["kind"] as? String, kind.utf8.elementsEqual(self.kind.rawValue.utf8),
                      let label = object["label"] as? String, label.utf8.elementsEqual(self.label.utf8)
                else { return false }
                return CatalogJSON.nonNegativeInt(object["max_bytes"]) == maxBytes
            }
        }

        static let issuerID = Field(name: "issuer_id", kind: .text, label: "Issuer ID", maxBytes: 36)
        static let keyID = Field(name: "key_id", kind: .text, label: "Key ID", maxBytes: 10)
        static let privateKey = Field(name: "private_key", kind: .file, label: "Private key (.p8)", maxBytes: 4096)
        static let appStoreConnectFields = [issuerID, keyID, privateKey]

        fileprivate static func validated(for provider: String, fields: Any?) -> Self? {
            guard SignInStatuses.isProviderID(provider) else { return nil }
            if provider != "appstoreconnect" { return fields == nil ? .apiKey : nil }
            guard let fields = fields as? [Any], fields.count == appStoreConnectFields.count,
                  zip(appStoreConnectFields, fields).allSatisfy({ $0.0.matches($0.1) })
            else { return nil }
            return .appStoreConnect
        }
    }

    private var statuses: [Data: Status] = [:]
    private(set) var providers: [String: Provider] = [:]

    func status(at address: String) -> Status { statuses[Data(address.utf8)] ?? .unknown }

    func keyForm(for provider: String, resource: String?, operationAvailable: Bool) -> KeyForm? {
        guard resource == nil, operationAvailable else { return nil }
        return providers[provider]?.keyForm
    }

    static func isProviderID(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 || $0 == 95
        }
    }

    struct Request: Sendable {
        let addresses: [String]
        let providers: [String]
        var params: [String: any Sendable] {
            var params: [String: any Sendable] = ["providers": providers]
            if !addresses.isEmpty { params["resources"] = addresses }
            return params
        }

        /// A single invalid address refuses the entire read. Validate the
        /// syntax without using the parsed URL as a replacement for the input.
        private static func valid(_ value: String) -> Bool {
            guard !value.contains("#"), !value.contains("\\"),
                  value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
                  let split = value.range(of: "://"),
                  let url = URLComponents(string: value, encodingInvalidCharacters: false),
                  let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
                  (url.port ?? 0) <= 65_535 else { return false }
            let authority = value[split.upperBound...].prefix { $0 != "/" && $0 != "?" }
            guard !authority.isEmpty, !authority.contains("@") else { return false }
            switch url.scheme?.lowercased() {
            case "https": return true
            case "http": return ["localhost", "127.0.0.1", "[::1]"].contains(host.lowercased())
            default: return false
            }
        }

        static func batches(_ addresses: [String], providers: [String] = []) -> [Self] {
            var seen: Set<Data> = []
            let valid = addresses.filter { seen.insert(Data($0.utf8)).inserted && Self.valid($0) }
            var unique: Set<String> = []
            let named = providers.filter { $0 != "mcp" && unique.insert($0).inserted }
            var requests: [Self] = []
            var remaining = named[...]
            for offset in stride(from: 0, to: valid.count, by: 32) {
                let batch = remaining.prefix(31)
                requests.append(Self(addresses: Array(valid[offset...].prefix(32)), providers: ["mcp"] + batch))
                remaining = remaining.dropFirst(batch.count)
            }
            while !remaining.isEmpty {
                requests.append(Self(addresses: [], providers: Array(remaining.prefix(32))))
                remaining = remaining.dropFirst(32)
            }
            return requests
        }
    }

    private enum ReplyFault: Error { case malformed }

    private static func known(_ item: [String: Any]) -> Bool {
        guard let unknown = item["unknown"], !(unknown is NSNull) else { return true }
        return CatalogJSON.bool(unknown) == false
    }

    private static func resourceStatuses(_ raw: Any?) throws -> [String: Bool] {
        guard let raw, !(raw is NSNull) else { return [:] }
        guard let resources = raw as? [String: Any] else { throw ReplyFault.malformed }
        return try resources.mapValues { item in
            guard let item = item as? [String: Any], let connected = CatalogJSON.bool(item["connected"]) else {
                throw ReplyFault.malformed
            }
            return connected
        }
    }

    /// Only a plain https address opens. Without one, or with anything else in
    /// its place, the key's form simply has no link.
    static func keyPage(_ raw: Any?) -> URL? {
        guard let text = raw as? String, text.utf8.count <= 2_048,
              text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let parts = URLComponents(string: text, encodingInvalidCharacters: false),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }

    mutating func receive(_ data: Data, for request: Request, forFlowNeed: Bool = false) throws {
        guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let described = reply["providers"] as? [String: Any] else { throw ReplyFault.malformed }
        let resources = try Self.resourceStatuses(reply["resources"])
        for provider in request.providers where provider != "mcp" {
            providers[provider] = nil
            guard let item = described.first(where: { $0.key.utf8.elementsEqual(provider.utf8) })?.value as? [String: Any],
                  Self.known(item), let name = CatalogJSON.requiredString(item["display_name"]),
                  let connected = CatalogJSON.bool(item["connected"]) else { continue }
            let missing: Status
            switch item["mode"] as? String {
            case "key": missing = .needsKey
            case "browser", "device": missing = .notSignedIn
            default: continue
            }
            // Only a missing fields member can mean a single key. An explicit
            // null or unsupported fields still leave connection status usable.
            // A flow names its own unbound connection. Another connection to the same provider may already have a key.
            let form = (!connected || forFlowNeed) && missing == .needsKey
                ? KeyForm.validated(for: provider, fields: item["fields"]) : nil
            providers[provider] = Provider(name: name, status: connected ? .connected : missing, keyForm: form,
                                           keyPage: form == .apiKey ? Self.keyPage(item["key_url"]) : nil,
                                           keyNote: form == nil ? nil : (item["note"] as? String).flatMap {
                                               PushPayloadReader.displayText($0, limit: 500)
                                           }, waitsForMediaChoice: form != nil && CatalogJSON.bool(item["media_choice"]) == true)
        }
        guard !request.addresses.isEmpty, let mcp = described["mcp"] as? [String: Any],
              mcp["mode"] as? String == "browser", Self.known(mcp) else { return }
        let asked = Set(request.addresses.map { Data($0.utf8) })
        for (address, connected) in resources {
            let key = Data(address.utf8)
            guard asked.contains(key) else { continue }
            statuses[key] = connected ? .connected : .notSignedIn
        }
    }
}
