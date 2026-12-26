import Foundation
import SignedKit

/// Reads a card with SignedKit, once for the same card however often its computer serves it.
///
/// Records are read away from the main actor, and a poll that brings the same card again gets the reading of the first
/// time. The store then sees at once that nothing has changed. Everything is in memory only.
enum SignedCardReader {
    /// The computer's own time and the caller's wait, which differ in every reply. The library reads none of them.
    private static let passing = [ElicitationWireKeys.servedAtMs, ElicitationWireKeys.blockUntilMs, "expiresInMs"]

    /// The card as the library gets it, written anew from what Foundation has read, so that the library's reading and the
    /// rest of the record are of the same values.
    static func served(_ card: [String: Any]) -> Data? {
        var card = card
        for name in passing { card[name] = nil }
        return try? JSONSerialization.data(withJSONObject: card, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Nil if the library can't say anything about the card. Whatever the reason is, there's no yes to it then.
    ///
    /// `vault` is the one of the computer that has sent the card (`ManagementClient.vaultMemberID`). Without it a card that
    /// names any vault can only be declined.
    static func read(_ card: [String: Any], vault: String?) -> SignedCard? {
        guard let data = served(card) else { return nil }
        let key = data + Data("\n\(vault ?? "")".utf8) as NSData
        if let known = kept.object(forKey: key) { return known }
        // The page gives a computer this phone's own name for it, so the library isn't told those. An automation's card is
        // compared with the computer that has sent it when it's shown.
        guard let read = try? SignedCard(data, place: .init(thisComputer: nil, thisVault: vault, fonsos: .judgedByApp)) else { return nil }
        kept.setObject(read, forKey: key, cost: data.count)
        return read
    }

    // NSCache may be used from any thread.
    private nonisolated(unsafe) static let kept: NSCache<NSData, SignedCard> = {
        let cache = NSCache<NSData, SignedCard>()
        cache.countLimit = 128
        cache.totalCostLimit = 4 * 1_024 * 1_024
        return cache
    }()
}
