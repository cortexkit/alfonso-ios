import Foundation

/// Records, for each paired computer, conversation and route, whether the service's
/// last receipt for a delivered message had a `duplicate` field. Only a
/// computer that keeps message ids, and so recognises a repeated message,
/// sends one.
///
/// The computer is the paired machine that runs the agents. Each message the phone
/// sends carries an id the phone made (`clientMessageId` on
/// `session.enqueue_user_message`). A computer that keeps these ids answers a
/// repeated message with its first receipt instead of delivering it again,
/// and its receipts always have a `duplicate` field. A computer on an older
/// version ignores the id, and its receipts have no `duplicate` field.
///
/// The outbox resends by itself a message whose connection dropped while it
/// was sending only for a conversation whose last receipt from that message's
/// computer had the field.
///
/// Kept per computer and conversation: paired computers can run different
/// versions, and a conversation can move to another computer with its agent.
/// Kept on disk, so the first message after a launch is covered too. A receipt
/// without the field removes its entry, so a computer moved back to an older
/// version is noticed at its next receipt.
actor MessageDedupeEvidence {
    static var shared: MessageDedupeEvidence { AppStores.current.dedupeEvidence }

    /// How many conversations are remembered. The oldest confirmations go first.
    static let limit = 200
    private static let key = "messageDedupeEvidenceByComputer"
    /// Where entries were kept before they named their computer. Removed at
    /// start: those entries can't say which computer they vouched for.
    private static let unnamedKey = "messageDedupeEvidence"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        defaults.removeObject(forKey: Self.unnamedKey)
        if let saved = defaults.dictionary(forKey: Self.key) as? [String: Double] {
            defaults.set(Self.occipitalEntries(saved), forKey: Self.key)
        }
    }

    /// Whether a receipt for a delivered message carries `duplicate`, which
    /// only a computer that keeps message ids sends.
    nonisolated static func showsRepeats(_ receipt: Any) -> Bool {
        (receipt as? [String: Any])?["duplicate"] is Bool
    }

    /// Records what the receipt for a message delivered to `session` on
    /// `computer` showed (`showsRepeats`). `computer` is the client's
    /// `ManagementClient.computerID`.
    func note(receiptShowsRepeats: Bool, session: String, computer: String?, route: SessionRoute = .occipital, at now: Date = Date()) {
        var confirmed = stored()
        let entry = Self.entry(session: session, computer: computer, route: route)
        if receiptShowsRepeats {
            confirmed[entry] = now.timeIntervalSince1970
            if confirmed.count > Self.limit {
                let kept = confirmed.sorted { $0.value > $1.value }.prefix(Self.limit)
                confirmed = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
            }
        } else {
            guard confirmed.removeValue(forKey: entry) != nil else { return }
        }
        defaults.set(confirmed, forKey: Self.key)
    }

    /// Whether the last receipt for `session` from `computer` showed that the
    /// computer recognises a repeated message.
    func confirms(session: String, computer: String?, route: SessionRoute? = .occipital) -> Bool {
        guard let route else { return false }
        return stored()[Self.entry(session: session, computer: computer, route: route)] != nil
    }

    /// One computer's conversation, as stored. U+0001 appears in neither a
    /// computer's key nor a session id, so two pairs never share an entry.
    private static func entry(session: String, computer: String?, route: SessionRoute) -> String {
        // Preserve the saved Occipital namespace across app updates.
        return "\(computer ?? "")\u{1}\(session)\u{1}\(ModuleRoutedClient.sessionReaderModule)"
    }

    private func stored() -> [String: Double] {
        let saved = defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:]
        let kept = Self.occipitalEntries(saved)
        if kept.count != saved.count { defaults.set(kept, forKey: Self.key) }
        return kept
    }

    private static func occipitalEntries(_ saved: [String: Double]) -> [String: Double] {
        saved.filter { $0.key.split(separator: "\u{1}", omittingEmptySubsequences: false).count == 3
            && $0.key.hasSuffix("\u{1}\(ModuleRoutedClient.sessionReaderModule)") }
    }
}
