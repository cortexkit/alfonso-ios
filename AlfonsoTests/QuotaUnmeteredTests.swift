import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// insula's samples for accounts whose provider measures no quota, such as an
/// enterprise Antigravity sign-in, copied byte for byte from its tag
/// quota-wire-v5. `usage-get-unmetered.json` holds
/// one unmetered account beside one metered account of the same provider;
/// `usage-get-unknown-charge.json` holds one pool with a charge the phone
/// doesn't know yet.
private enum UnmeteredSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/quota-wire-v5")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Reads a sample the way the Quotas page does: the live client lifts the
    /// reply's `result`, then the production `quotaReading()` decodes it.
    static func reading(_ name: String) async throws -> QuotaReading {
        let client = UnmeteredSampleComputer(reply: try QuotaPersonSamples.served(data(name)))
        return try await client.quotaReading()
    }

    /// When the samples were read, so countdowns read the same on every run.
    static let fetchedAt = QuotaTime.parse("2026-01-15T12:00:00Z") ?? Date()
}

struct QuotaUnmeteredDecodeTests {
    @Test func theSamplesMatchTheirPinnedDigests() throws {
        let sums = try UnmeteredSamples.data("SHA256SUMS")
        #expect(UnmeteredSamples.sha256(sums) == "2e551d61499dfa0d398678b86c51b1aa500d8c1aa8efbf8751ba439d506ed4f0",
                "quota-wire-v5's SHA256SUMS changed")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 3, "SHA256SUMS no longer lists the three files")
        for line in lines {
            let parts = line.split(separator: " ")
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            #expect(UnmeteredSamples.sha256(try UnmeteredSamples.data(String(parts[1]))) == String(parts[0]),
                    "\(parts[1]) differs from SHA256SUMS")
        }
    }

    /// The unmetered account is a serving row: connected, no error, no
    /// windows, and both pools as sent. The metered account beside it keeps
    /// its 42% window and has no unmetered pool.
    @Test func theUnmeteredReplyDecodesBothAccounts() async throws {
        let reading = try await UnmeteredSamples.reading("usage-get-unmetered.json")
        #expect(reading.skipped.isEmpty)
        try #require(reading.entries.count == 2)
        let unmetered = reading.entries[0]
        #expect(unmetered.provider == "antigravity" && unmetered.account == "member@example.com")
        #expect(unmetered.connected && unmetered.errorClass == nil && unmetered.windows.isEmpty && unmetered.pools.isEmpty)
        #expect(unmetered.fetchedAt == UnmeteredSamples.fetchedAt)
        #expect(unmetered.unmeteredPools == [
            QuotaUnmeteredPool(id: "gemini", title: "Gemini Models", charge: "included", modelScope: "subset"),
            QuotaUnmeteredPool(id: "3p", title: "Third-Party Models", charge: "pay_as_you_go", modelScope: "subset"),
        ])
        let metered = reading.entries[1]
        #expect(metered.account == "personal@example.com")
        #expect(metered.windows.map(\.usedPercent) == [42])
        #expect(metered.windows.map(\.id) == ["extra:gemini-weekly"])
        #expect(metered.unmeteredPools.isEmpty)
    }

    /// A charge the phone doesn't know decodes intact and reads as pay as you
    /// go, the cautious side.
    @Test func anUnknownChargeIsKeptAndReadsAsPayAsYouGo() async throws {
        let reading = try await UnmeteredSamples.reading("usage-get-unknown-charge.json")
        #expect(reading.skipped.isEmpty)
        let pool = try #require(reading.entries.first?.unmeteredPools.first)
        #expect(reading.entries.count == 1 && reading.entries[0].unmeteredPools.count == 1)
        #expect(pool == QuotaUnmeteredPool(id: "gemini", title: "Gemini Models", charge: "future_kind", modelScope: "subset"))
        #expect(!pool.isIncluded)
        #expect(QuotasPresentation.charge(pool) == "Pay as you go")
    }
}

/// Unmetered pools never count toward a provider's summaries: not its
/// headline, its shared limits or an account's tone.
struct QuotaUnmeteredPresentationTests {
    @Test func unmeteredPoolsStayOutOfEverySummary() async throws {
        let reading = try await UnmeteredSamples.reading("usage-get-unmetered.json")
        let groups = QuotasPresentation.groups(reading.entries)
        try #require(groups.count == 1)
        let group = groups[0]
        #expect(group.entries.count == 2, "the unmetered account was left out of its provider")
        #expect(QuotasPresentation.pooled(group).isEmpty, "an unmetered pool counted as a shared limit")
        let headline = try #require(QuotasPresentation.headline(group))
        #expect(headline.name == "Gemini Models weekly")
        #expect(headline.accounts == 1, "the unmetered account counted toward the headline")
        #expect(abs(headline.leftFraction - 0.58) < 1e-9)
        #expect(QuotasPresentation.unmeteredHeadline(group) == nil, "a provider with a limit read as unmetered")
        #expect(QuotasPresentation.tone(of: group.entries[0]) == .unknown, "an unmetered account had a tone")
        #expect(QuotasPresentation.tone(of: group.entries[1]) == .plenty)
    }

    @Test func aProviderWithOnlyUnmeteredAccountsHasNoHeadline() async throws {
        let mixed = try await UnmeteredSamples.reading("usage-get-unmetered.json")
        let unmetered = try #require(QuotasPresentation.groups(mixed.entries.filter(\.windows.isEmpty)).first)
        #expect(QuotasPresentation.headline(unmetered) == nil)
        #expect(QuotasPresentation.unmeteredHeadline(unmetered) == "Quota unknown")

        let unknown = try await UnmeteredSamples.reading("usage-get-unknown-charge.json")
        let payAsYouGo = try #require(QuotasPresentation.groups(unknown.entries).first)
        #expect(QuotasPresentation.headline(payAsYouGo) == nil)
        #expect(QuotasPresentation.unmeteredHeadline(payAsYouGo) == "Pay as you go")
    }

    @Test func eachChargeHasItsOwnWords() {
        #expect(QuotasPresentation.charge(QuotaUnmeteredPool(id: "a", charge: "included")) == "Quota unknown")
        #expect(QuotasPresentation.charge(QuotaUnmeteredPool(id: "a", charge: "pay_as_you_go")) == "Pay as you go")
        #expect(QuotasPresentation.poolTitle(QuotaUnmeteredPool(id: "a", title: "  ", charge: "included")) == nil)
        #expect(QuotasPresentation.poolTitle(QuotaUnmeteredPool(id: "a", charge: "included")) == nil,
                "a pool without a title was named by its id")
    }
}

/// The account rows, the glance tiles and the account sheet for the
/// recorded unmetered replies, by their text and VoiceOver labels.
@MainActor
struct QuotaUnmeteredRowTests {
    @Test func theAccountRowsShowEachPoolAndTheMeteredAccountKeepsItsPercentage() async throws {
        let reading = try await UnmeteredSamples.reading("usage-get-unmetered.json")
        let group = try #require(QuotasPresentation.groups(reading.entries).first)
        let card = QuotaProviderCard.box(group, now: UnmeteredSamples.fetchedAt, width: 340) { _ in }.make()
        let rows = subviews(in: card).compactMap { $0 as? UIButton }
        try #require(rows.count == 2)
        #expect(rows[0].accessibilityLabel
                == "member@example.com, Gemini Models, Quota unknown, Third-Party Models, Pay as you go")
        #expect(rows[1].accessibilityLabel == "personal@example.com, Gemini Models weekly, 42% used · in 4d")
        let unmeteredText = texts(in: rows[0])
        for text in ["Gemini Models", "Quota unknown", "Third-Party Models", "Pay as you go"] {
            #expect(unmeteredText.contains(text), "the row didn't draw \(text): \(unmeteredText)")
        }
        #expect(!unmeteredText.contains { $0.hasSuffix("%") }, "an unmetered pool drew a percentage")
        #expect(texts(in: rows[1]).contains("42% used"))
    }

    @Test func anUnknownChargeRowReadsPayAsYouGo() async throws {
        let reading = try await UnmeteredSamples.reading("usage-get-unknown-charge.json")
        let group = try #require(QuotasPresentation.groups(reading.entries).first)
        let card = QuotaProviderCard.box(group, now: UnmeteredSamples.fetchedAt, width: 340) { _ in }.make()
        let rows = subviews(in: card).compactMap { $0 as? UIButton }
        try #require(rows.count == 1)
        #expect(rows[0].accessibilityLabel == "member@example.com, Gemini Models, Pay as you go")
    }

    @Test func aPoolWithoutATitleShowsOnlyItsCharge() {
        let row = QuotaUnmeteredRow.row(QuotaUnmeteredPool(id: "gemini", charge: "included"), width: 300)
        #expect(row.label == "Quota unknown")
        #expect(texts(in: row.box.make()) == ["Quota unknown"])
    }

    /// The mixed provider's tile shows the metered account's limit; a
    /// provider whose accounts are all unmetered reads "Quota unknown" or
    /// "Pay as you go" with the page's gauge, never "Credit" with a card.
    @Test func theGlanceTilesNeverReadCreditForUnmeteredProviders() async throws {
        let mixed = try await UnmeteredSamples.reading("usage-get-unmetered.json")
        let mixedTile = try tile(QuotasPresentation.groups(mixed.entries))
        #expect(mixedTile.accessibilityLabel == "Antigravity, 58 percent, “Gemini Models weekly” left")
        #expect(texts(in: mixedTile).contains("58%"))

        let unmetered = try tile(QuotasPresentation.groups(mixed.entries.filter(\.windows.isEmpty)))
        #expect(unmetered.accessibilityLabel == "Antigravity, quota unknown")
        #expect(texts(in: unmetered) == ["Antigravity", "Quota unknown"])
        try expectGauge(in: unmetered)

        let unknown = try await UnmeteredSamples.reading("usage-get-unknown-charge.json")
        let payAsYouGo = try tile(QuotasPresentation.groups(unknown.entries))
        #expect(payAsYouGo.accessibilityLabel == "Antigravity, pay as you go")
        #expect(texts(in: payAsYouGo) == ["Antigravity", "Pay as you go"])
        try expectGauge(in: payAsYouGo)
    }

    @Test func theSheetListsThePoolsInTheirOwnSection() async throws {
        let reading = try await UnmeteredSamples.reading("usage-get-unmetered.json")
        try #require(reading.entries.count == 2)
        let unmetered = sheet(reading.entries[0])
        #expect(unmetered.labels.contains("Gemini Models, Quota unknown"))
        #expect(unmetered.labels.contains("Third-Party Models, Pay as you go"))
        #expect(!unmetered.texts.contains("LIMITS"))
        let order = ["POOLS", "Gemini Models", "Quota unknown", "Third-Party Models", "Pay as you go", "READING"]
            .compactMap { unmetered.texts.firstIndex(of: $0) }
        #expect(order.count == 6 && order == order.sorted(), "the POOLS section is out of place: \(unmetered.texts)")

        let metered = sheet(reading.entries[1])
        #expect(metered.texts.contains("LIMITS") && !metered.texts.contains("POOLS"))
        #expect(metered.labels.contains { $0.hasPrefix("Gemini Models weekly, 42%") })
    }

    private func tile(_ groups: [QuotasPresentation.ProviderGroup]) throws -> UIButton {
        try #require(groups.count == 1)
        let strip = QuotaGlanceStrip.box(groups, width: 340) { _ in }.make()
        let tiles = subviews(in: strip).compactMap { $0 as? UIButton }
        try #require(tiles.count == 1)
        return tiles[0]
    }

    /// The tile draws the page's gauge symbol, not the credit card. Symbols
    /// are compared by their drawn pixels, since a symbol image doesn't say
    /// its name.
    private func expectGauge(in tile: UIView) throws {
        let images = subviews(in: tile).compactMap { ($0 as? UIImageView)?.image }
        try #require(images.count == 1)
        func pixels(_ image: UIImage?) -> Data? {
            guard let image else { return nil }
            return UIGraphicsImageRenderer(size: image.size).pngData { _ in image.draw(at: .zero) }
        }
        func symbol(_ name: String) -> UIImage? {
            UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        }
        let drawn = try #require(pixels(images[0]))
        #expect(drawn == pixels(symbol("gauge.with.dots.needle.33percent")))
        #expect(drawn != pixels(symbol("creditcard")))
    }

    private func sheet(_ entry: QuotaEntry) -> (labels: [String], texts: [String]) {
        let views = QuotaAccountSheet(entry: entry, computer: "Studio").render(width: 360, category: .large)
            .map { $0.make() }
        return (views.flatMap { labels(in: $0) }, views.flatMap { texts(in: $0) })
    }

    private func labels(in view: UIView) -> [String] {
        if view.isAccessibilityElement, let label = view.accessibilityLabel { return [label] }
        return view.subviews.flatMap { labels(in: $0) }
    }

    private func texts(in view: UIView) -> [String] {
        subviews(in: view).compactMap { ($0 as? UILabel)?.text }.filter { !$0.isEmpty }
    }

    private func subviews(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { subviews(in: $0) }
    }
}

/// Serves one recorded `usage.get` reply.
private actor UnmeteredSampleComputer: ManagementClient {
    private let reply: Data
    init(reply: Data) { self.reply = reply }

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.usageGet.rawValue else { throw ManagementCallError(message: "not served") }
        return reply
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        throw ManagementCallError(message: "not served")
    }
}
