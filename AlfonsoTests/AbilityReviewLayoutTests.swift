import Foundation
import Testing
import UIKit
@testable import Alfonso

private struct AbilityReviewExample: Decodable {
    struct Entry: Decodable, Equatable {
        let label: String
        let detail: String?

        var texts: [String] { [label] + [detail].compactMap { $0 } }
        var spoken: String { texts.joined(separator: ", ") }
    }

    struct Selection: Decodable {
        let ability: String
        let options: [Entry]
    }

    struct Request: Decodable {
        struct Review: Decodable {
            struct Section: Decodable {
                let heading: String
                let entries: [Entry]
            }
            let sections: [Section]
        }
        let review: Review
    }

    let name: String
    let selected: [Selection]
    let request: Request
    let canonical: String
    let canonicalBytes: Int
    let reviewDigest: String
    let checkCode: String

    var entries: [Entry] { request.review.sections.flatMap(\.entries) }
    var mail: [Entry] { selected.first { $0.ability == "@cortexkit/ability-mail" }?.options ?? [] }
    var chats: [Entry] { selected.first { $0.ability == "@cortexkit/ability-messages" }?.options ?? [] }

    static func load() throws -> [Self] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/cerebellum-ability-review-layout-a18a12884/examples.json")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let examples = try decoder.decode([Self].self, from: Data(contentsOf: url))
        try #require(examples.map(\.name) == ["unique", "multiple", "long"])
        try #require(examples.map { $0.mail.count } == [1, 4, 64])
        try #require(examples.map { $0.chats.map(\.label) } == [[], ["All chats"], ["All chats"]])
        return examples
    }

    func phoneNotice() throws -> (frame: PresenceReviewFixture.Object, byteCount: Int, expiry: Date) {
        let base64 = canonical.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let bytes = try #require(Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)))
        let header = try #require(JSONSerialization.jsonObject(with: bytes) as? PresenceReviewFixture.Object)
        let expiryMs = try #require(header["expires_at_ms"] as? UInt64)
        // The rehearsal records the daemon body, not the paired phone's outer notice.
        // Keep the canonical bytes and repeated header fields exactly as supplied.
        var frame = try PresenceReviewFixture.object("any_approve", "notice")
        for key in ["request_id", "expires_at_ms", "summary", "computer_name", "opened_by", "asked_by"] {
            frame[key] = try #require(header[key])
        }
        frame["review"] = canonical
        frame["review_digest"] = reviewDigest
        return (frame, bytes.count, Date(timeIntervalSince1970: Double(expiryMs) / 1_000))
    }
}

@MainActor @Suite(.serialized)
struct AbilityReviewLayoutTests {
    private static let cap = 65_536
    private static let hint = "Scroll to the end to approve."

    @Test func thePhoneReadsTheRecordedBytesButCannotAnswerAfterExpiry() throws {
        for example in try AbilityReviewExample.load() {
            let (frame, byteCount, expiry) = try example.phoneNotice()
            try #require(byteCount == example.canonicalBytes, "\(example.name): canonical byte count")
            let receipt = OperatorPresenceMoment(monotonic: .now, wall: expiry.addingTimeInterval(1))
            let notice = try OperatorPresenceNotice.decode(PresenceReviewFixture.bytes(frame), receivedAt: receipt)
            if byteCount > Self.cap {
                try #require(PresenceReviewFixture.isUnavailable(notice, id: frame["request_id"] as? String,
                                                               reason: .invalidEncoding), "\(example.name): exceeded byte cap")
                print("Ability review \(example.name): \(byteCount) canonical bytes; refused (over cap)")
                continue
            }
            guard case .review(let request) = notice else {
                Issue.record("\(example.name): the phone could not read \(byteCount) canonical bytes: \(notice)")
                return
            }
            #expect(request.checkCode == example.checkCode)
            let end = OperatorPresenceMoment(monotonic: receipt.monotonic + .milliseconds(request.remainingMs), wall: receipt.wall)
            #expect(!request.deadline.isOpen(at: end))
            #expect(request.statement(for: .approve, at: end) == nil)
            #expect(request.statement(for: .decline, at: end) == nil)
            #expect(request.unsignedDeclineParameters(matching: request.facts, at: end) == nil)
            print("Ability review \(example.name): \(byteCount) canonical bytes; expired envelope not answerable")
        }
    }

    @Test func everyProjectedEntryFitsAndTheAnswersFollowTheLastEntryRule() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = try TestRenders.folder("ability-review-layout")
        let computer = PresenceTestComputer().computer(name: "Example Computer")

        for example in try AbilityReviewExample.load() {
            let (frame, byteCount, expiry) = try example.phoneNotice()
            guard byteCount <= Self.cap else { continue }
            // Move only the test clock, so the layout has a live review without changing the recorded expiry.
            let preview = OperatorPresenceMoment(monotonic: .now, wall: expiry.addingTimeInterval(-290))
            let request = try PresenceReviewFixture.review(frame, receivedAt: preview)
            try checkSelections(example, in: request)
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                try await AppearanceProbe.withWindow(in: scene, style: .light, category: category,
                                                     make: { UIViewController() }) { window, _ in
                    let root = try #require(window.rootViewController)
                    root.view.backgroundColor = PaperPalette.paper
                    let prompt = OperatorPresencePrompt(.review(request), deadline: request.deadline, computer: computer,
                                                        session: 1, now: { preview })
                    prompt.setup = .ready
                    prompt.reviewDeclineAvailable = true
                    // This window has no service or signer. Never dispatch an answer from a layout check.
                    let page = OperatorPresenceSheet(prompt: prompt, category: category, window: window) { _ in
                        Issue.record("The layout rehearsal tried to perform an action")
                    }
                    let device = scene.traitCollection.userInterfaceIdiom == .pad ? "ipad" : "iphone"
                    let size = category.isAccessibilityCategory ? "largest-text" : "default-text"
                    let name = "\(device)-\(size)-\(example.name)"
                    root.present(page, animated: false)
                    do {
                        try await readTestProgress("\(name): the review sheet did not finish appearing") {
                            window.layoutIfNeeded()
                            return page.viewIfLoaded?.window === window && page.transitionCoordinator == nil
                                && page.scroll.contentSize.height > 0
                        }
                        try #require(page.traitCollection.preferredContentSizeCategory == category)
                        let width = page.view.bounds.width
                        try #require(device == "ipad" ? width == 620 : width < 620, "\(name): unexpected sheet width \(width)")
                        try await checkLayout(example, on: page, in: window, name: name, folder: folder)
                    } catch {
                        do { try capture("\(name)-failure", in: window, folder: folder) }
                        catch { Issue.record("\(name): could not save the failure capture: \(error)") }
                        throw error
                    }
                }
            }
        }
    }

    private func checkSelections(_ example: AbilityReviewExample, in request: OperatorPresenceReviewRequest) throws {
        let sections = request.review.sections
        let projected = sections.flatMap(\.entries).map { AbilityReviewExample.Entry(label: $0.label, detail: $0.detail) }
        try #require(projected == example.entries, "\(example.name): the reader changed the projected entries")
        // The first row in each ability section identifies the package, not an option.
        let mail = try #require(sections.first { $0.heading == "Read Mail" })
        try #require(mail.entries.dropFirst().map { AbilityReviewExample.Entry(label: $0.label, detail: $0.detail) }
                     == example.mail, "\(example.name): the review must include every selected account and full address")
        let messages = sections.first { $0.heading == "Read Messages" }
        try #require((messages?.entries.dropFirst().map { AbilityReviewExample.Entry(label: $0.label, detail: $0.detail) } ?? [])
                     == example.chats, "\(example.name): expected All chats as a standalone selection")
    }

    private func checkLayout(_ example: AbilityReviewExample, on page: OperatorPresenceSheet, in window: UIWindow,
                             name: String, folder: URL?) async throws {
        let scroll = page.scroll
        let entries = example.entries
        let last = try #require(entries.last)
        let pinned = !page.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let start = viewport(on: page)
        try #require(start.height > 0)
        let lastAtStart = row(last, in: descendants(scroll))
        let fits = lastAtStart.map { start.contains($0.convert($0.bounds, to: scroll)) } ?? false
        let initialOffset = scroll.contentOffset.y

        try #require((footer(on: page) != nil) == pinned, "\(name): unexpected footer placement")
        if fits && pinned {
            try await readTestProgress("\(name): a list that fits should enable approval without scrolling") {
                window.layoutIfNeeded()
                return button(VerificationWords.approve, on: page)?.isEnabled == true
            }
            try #require(scroll.contentOffset.y == initialOffset)
        }
        if example.name == "long" { try capture("\(name)-top", in: window, folder: folder) }

        var seen: [String: CGRect] = [:]
        var reachedLast = false
        let step = max(1, floor(start.height / 8))
        while true {
            let views = descendants(scroll)
            let visible = viewport(on: page)
            for entry in entries where seen[entry.spoken] == nil {
                guard let row = row(entry, in: views) else { continue }
                let frame = row.convert(row.bounds, to: scroll)
                // Long reviews mount rows outside the viewport. Only count a row once the reader can see it all.
                guard visible.contains(frame), !frame.isEmpty else { continue }
                try checkText(of: entry, in: row, name: name)
                seen[entry.spoken] = frame
                if example.name == "long", entry == example.mail.first {
                    try capture("\(name)-long-address", in: window, folder: folder)
                }
            }

            if seen[last.spoken] != nil { reachedLast = true }
            if !reachedLast {
                try #require(!page.prompt.reviewEndSeen, "\(name): the last entry was counted before it was shown")
                if pinned {
                    let approve = try #require(button(VerificationWords.approve, on: page))
                    try #require(!approve.isEnabled && approve.alpha < 1 && approve.accessibilityTraits.contains(.notEnabled),
                                 "\(name): the pinned button was not dimmed before the last entry")
                    try #require(hasHint(on: page), "\(name): the pinned button had no scroll hint")
                } else if let approve = button(VerificationWords.approve, on: page) {
                    try #require(!visible.intersects(approve.convert(approve.bounds, to: scroll)),
                                 "\(name): the inline button appeared before the last entry was shown")
                }
            }
            if !pinned { try #require(!hasHint(on: page), "\(name): inline buttons should not show a scroll hint") }

            let end = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
            let offset = scroll.contentOffset.y
            guard offset + 0.5 < end else { break }
            scroll.contentOffset.y = min(end, offset + step)
            window.layoutIfNeeded()
            scroll.layoutIfNeeded()
            try #require(scroll.contentOffset.y > offset, "\(name): could not scroll through the measured list")
        }

        let missing = entries.filter { seen[$0.spoken] == nil }
        try #require(missing.isEmpty, "\(name): never fully visible: \(missing.map(\.spoken))")
        let ordered = entries.compactMap { seen[$0.spoken] }
        try #require(zip(ordered, ordered.dropFirst()).allSatisfy { $0.maxY <= $1.minY },
                     "\(name): review entries overlapped or appeared out of order")
        try #require(page.prompt.reviewEndSeen, "\(name): scrolling to the end did not register the last entry")
        try await readTestProgress("\(name): approval did not become available at the end") {
            window.layoutIfNeeded()
            return button(VerificationWords.approve, on: page)?.isEnabled == true && !hasHint(on: page)
        }
        let approve = try #require(button(VerificationWords.approve, on: page))
        if pinned {
            let footer = try #require(footer(on: page))
            try #require(approve.isDescendant(of: footer))
        } else {
            let decline = try #require(button("Decline", on: page))
            let close = try #require(button("Close without answering", on: page))
            try #require([approve, decline, close].allSatisfy { $0.isDescendant(of: scroll) })
            let buttons = [approve, decline, close].map { $0.convert($0.bounds, to: scroll) }
            try #require(ordered.allSatisfy { $0.maxY <= buttons[0].minY }, "\(name): an entry was below inline approval")
            try #require(buttons[0].maxY <= buttons[1].minY && buttons[1].maxY <= buttons[2].minY,
                         "\(name): inline buttons overlapped or appeared out of order")
            try #require(viewport(on: page).contains(buttons[0]), "\(name): inline approval was not fully visible at the end")
        }
        if example.name == "long" { try capture("\(name)-end", in: window, folder: folder) }
        let outcome = pinned ? (fits ? "enabled immediately" : "dimmed until last entry") : "enabled inline after list"
        print("Ability layout \(name): \(Int(page.view.bounds.width)) pt, \(example.mail.count) full mail accounts, "
              + "\(example.chats.count) All chats, \(seen.count) review rows fit; \(outcome)")
    }

    private func checkText(of entry: AbilityReviewExample.Entry, in row: UIView, name: String) throws {
        let labels = descendants(row).compactMap { $0 as? UILabel }
        try #require(labels.map(\.text) == entry.texts.map(Optional.some), "\(name): wrong text in \(entry.spoken)")
        for (index, label) in labels.enumerated() {
            let expectedFont = UIFont.preferredFont(forTextStyle: index == 0 ? .body : .subheadline,
                                                    compatibleWith: row.traitCollection)
            let frame = label.convert(label.bounds, to: row)
            let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
            let context = "\(name): \(entry.texts[index]); needs \(needed), has \(label.bounds.size)"
            try #require(!label.isHidden && label.alpha > 0 && !frame.isEmpty && row.bounds.contains(frame), "\(context)")
            try #require(label.font.pointSize == expectedFont.pointSize && label.numberOfLines == 0
                         && label.lineBreakMode == .byWordWrapping && !label.adjustsFontSizeToFitWidth, "\(context)")
            try #require(needed.width <= label.bounds.width + 0.5 && needed.height <= label.bounds.height + 0.5,
                         "\(context)")
        }
    }

    private func row(_ entry: AbilityReviewExample.Entry, in views: [UIView]) -> UIView? {
        views.first { $0.isAccessibilityElement && $0.accessibilityLabel == entry.spoken }
    }

    private func viewport(on page: OperatorPresenceSheet) -> CGRect {
        let scroll = page.scroll
        return scroll.bounds.intersection(scroll.convert(page.view.safeAreaLayoutGuide.layoutFrame, from: page.view))
    }

    private func footer(on page: OperatorPresenceSheet) -> UIView? {
        page.view.subviews.first { $0.accessibilityIdentifier == "presence.review.footer" }
    }

    private func button(_ title: String, on page: OperatorPresenceSheet) -> PaperButton? {
        descendants(page.view).compactMap { $0 as? PaperButton }.first { $0.title == title }
    }

    private func hasHint(on page: OperatorPresenceSheet) -> Bool {
        descendants(page.view).contains { ($0 as? UILabel)?.text == Self.hint }
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private func capture(_ name: String, in window: UIWindow, folder: URL?) throws {
        guard let folder else { return }
        let image = try UIKitComparison.capture(window)
        try image.png.write(to: folder.appendingPathComponent("\(name).png"))
    }
}
