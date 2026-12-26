import Foundation

struct PairingBatchReceipt: Equatable, Codable, Hashable, Identifiable {
    let key: Data
    let name: String
    let fingerprint: String
    let confirmer: String
    var batchID: String? = nil
    var id: Data { key }

    func belongs(to batch: String, confirmer: String) -> Bool {
        // Labels saved before they recorded a batch id only have the confirmer.
        batchID.map { $0 == batch && self.confirmer == confirmer } ?? (self.confirmer == confirmer)
    }

    func matches(_ other: Self) -> Bool {
        key == other.key && confirmer == other.confirmer && batchID == other.batchID
    }

    struct Store {
        let read: (String) -> [PairingBatchReceipt]
        let write: (String, [PairingBatchReceipt]) -> Void

        static func local(defaults: UserDefaults = AppStores.current.settings) -> Self {
            func key(_ account: String) -> String { "fed.batch-pairing.labels.\(account)" }
            return Self(read: { account in
                guard !account.isEmpty, let data = defaults.data(forKey: key(account)) else { return [] }
                return (try? JSONDecoder().decode([PairingBatchReceipt].self, from: data)) ?? []
            }, write: { account, receipts in
                guard !account.isEmpty else { return }
                let key = key(account)
                if receipts.isEmpty { defaults.removeObject(forKey: key) }
                else if let data = try? JSONEncoder().encode(receipts) { defaults.set(data, forKey: key) }
            })
        }
    }
}
