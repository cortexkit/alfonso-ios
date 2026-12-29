import Foundation

extension CatalogReview.Package {
    /// What the publisher writes about the versions that an update brings, or about the version that is installed.
    ///
    /// Nobody has checked or signed these words, and they decide nothing. So a changelog that can't be read is left out, and the
    /// review stays as it is: nobody should have to go without an update because of its description.
    struct Changelog: Equatable, Sendable {
        struct Entry: Equatable, Sendable {
            let version: String
            let changes: [String]
        }

        /// The newest version first.
        let entries: [Entry]
        /// Versions before these ones may have changed something, too.
        let earlierMissing: Bool

        init?(_ raw: Any?) {
            // Another source than the publisher would need words of its own, which this version of the app doesn't have.
            guard let values = raw as? [String: Any], values["source"] as? String == "publisher",
                  let rows = values["entries"] as? [[String: Any]], !rows.isEmpty else { return nil }
            var entries: [Entry] = []
            for row in rows {
                guard let version = row["version"] as? String, CatalogJSON.isNotBlank(version),
                      let changes = row["changes"] as? [String], !changes.isEmpty, changes.allSatisfy(CatalogJSON.isNotBlank) else { return nil }
                entries.append(Entry(version: version, changes: changes))
            }
            self.entries = entries
            // What can't be read is no promise that nothing is missing.
            earlierMissing = CatalogJSON.bool(values["earlier_missing"]) ?? true
        }
    }
}
