import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Reasons from a part of CortexKit, for the tests of the views that show them.
enum TroubleSamples {
    static let signInEnded = #"{"code":"sign_in_ended","group":"sign_in","values":{"provider":{"id":"claude"}}}"#
    static let providerFault = #"{"code":"provider_has_a_fault","group":"provider","values":{"provider":{"id":"claude"}}}"#
    /// A code of a later version, so only the words of its group are there.
    static let unknown = #"{"code":"plan_on_hold","group":"provider","values":{"provider":{"id":"claude"}}}"#
    static let vaultCommand = #"{"module":"claustrum","code":"grant_revocations_pending","group":"internal"}"#
    static let quoted = #"{"code":"reset_refused","group":"provider","started":"unknown","values":{"provider":{"id":"claude"},"said":{"text":"Card expired","from":"Anthropic"}}}"#

    static func causes(_ list: String...) -> Trouble.Causes {
        Trouble.Causes(object: Data(#"{"causes":[\#(list.joined(separator: ","))]}"#.utf8))
    }

    static func trouble(_ list: String..., on computer: String? = "studio", changes: Bool = false, languages: [String] = ["en"]) throws -> Trouble {
        let causes = Trouble.Causes(object: Data(#"{"causes":[\#(list.joined(separator: ","))]}"#.utf8))
        return try #require(Trouble(causes, module: "insula", on: computer, changes: changes, languages: languages))
    }
}

/// The page's own sentence, so that a test can write down what a page says without a reason.
extension TroubleNote: @retroactive ExpressibleByStringLiteral {
    public init(stringLiteral text: String) { self.init(text) }
}

struct TroubleTests {
    private let text = CauseText()

    /// A step that is missing here is a new one: somebody has to decide whether this app has a place for it.
    @Test func everyStepHasAPlaceOrNoButton() {
        let places: [CauseWords.Step: TroublePlace?] = [
            .signInAgain: .signIns, .openSignIns: .signIns, .replaceKey: .signIns, .removeOneKey: .signIns,
            .openPermissions: .permissions, .openApprovals: .approvals,
            .unlockVault: nil, .openSettings: nil, .openUpdates: nil, .restartModule: nil, .installProgram: nil, .chooseModel: nil,
            .raiseLimit: nil, .openProvider: nil, .signInToCortexKit: nil, .updateApp: nil, .downloadModel: nil, .openFonsos: nil, .repairRoom: nil,
            .openAutomations: nil,
        ]
        for step in CauseWords.Step.allCases {
            guard let place = places[step] else { Issue.record("nobody has decided about \(step.rawValue)"); continue }
            #expect(step.place == place, "\(step.rawValue)")
        }
        #expect(places.count == CauseWords.Step.allCases.count)
    }

    @Test func aKnownCauseSaysWhatHappenedAndWhatToDo() throws {
        let trouble = try TroubleSamples.trouble(TroubleSamples.signInEnded)
        #expect(text.string(trouble.first.says) == "The sign-in for Claude has ended.")
        #expect(trouble.first.help.map(text.string) == "Sign in again.")
        #expect(trouble.first.step?.place == .signIns)
        #expect(trouble.unknownCode == nil)
    }

    @Test func anUnknownCodeGetsTheGeneralSentenceAndTheCode() throws {
        let trouble = try TroubleSamples.trouble(TroubleSamples.unknown)
        #expect(text.string(trouble.first.says) == "An outside service didn’t do what Usage Limits asked for.")
        #expect(trouble.unknownCode == "plan_on_hold")
        for part in ["insula", "plan_on_hold", "claude", "Computer: studio", "App: Alfonso"] {
            #expect(trouble.details.contains(part), "the details don't have \(part): \(trouble.details)")
        }
    }

    @Test(arguments: [#"{}"#, #"{"causes":"no list"}"#, #"{"causes":[]}"#, #"{"causes":[{"group":"provider"}]}"#, "null", "no JSON"])
    func withoutReadableCausesThereIsNothingToSay(_ object: String) {
        #expect(Trouble(Trouble.Causes(object: Data(object.utf8)), module: "insula", on: "studio") == nil)
    }

    @Test func onlyAKnownSecondCauseStandsBelowTheFirst() throws {
        let two = try TroubleSamples.trouble(TroubleSamples.signInEnded, TroubleSamples.providerFault, TroubleSamples.vaultCommand)
        #expect(two.reason.map { text.string($0.says) } == "Claude has a problem at the moment.")
        #expect(try TroubleSamples.trouble(TroubleSamples.signInEnded, TroubleSamples.unknown, TroubleSamples.providerFault).reason == nil)
    }

    /// The page keeps the causes, so an open page can say them again for another language or under another name of the computer.
    @Test func theSameCausesFollowTheLanguageAndTheComputersName() throws {
        let ended = #"{"code":"local_login_ended","group":"sign_in","values":{"program":{"id":"claude-code"},"provider":{"id":"claude"}}}"#
        func help(_ computer: String, _ languages: [String]) throws -> CauseWords.Sentence {
            try #require(try TroubleSamples.trouble(ended, on: computer, languages: languages).first.help)
        }
        #expect(try text.string(help("studio", ["en"])) == "Sign in again in Claude Code on studio.")
        #expect(try text.string(help("attic", ["en"])) == "Sign in again in Claude Code on attic.")
        let german = try help("studio", ["de"])
        #expect(german.language == "de")
        #expect(try text.string(german) != text.string(help("studio", ["en"])))
    }

    @Test func theNumbersInTheCausesDoNotChangeOnTheWay() throws {
        struct Entry: Decodable { let causes: Trouble.Causes }
        let sent = #"[{"code":"spent","group":"limit","values":{"amount":{"currency":"USD","nanos":9007199254740993},"count":18446744073709551615,"share":0.25,"until":-5}}]"#
        let entry = try JSONDecoder().decode(Entry.self, from: Data(#"{"causes":\#(sent),"provider":"x"}"#.utf8))
        #expect(String(decoding: entry.causes.object, as: UTF8.self) == #"{"causes":\#(sent)}"#)
    }

    private func sentence(_ language: String, _ pieces: String) throws -> CauseWords.Sentence {
        try JSONDecoder().decode(CauseWords.Sentence.self, from: Data(#"{"language":"\#(language)","pieces":[\#(pieces)]}"#.utf8))
    }

    @Test func numbersAreWrittenInTheSentencesLanguageWithThePhonesRegion() throws {
        var text = CauseText(now: Date(timeIntervalSince1970: 1_750_000_000), region: Locale(identifier: "en_DE"))
        text.calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let count = #"{"count":{"count":1234567}}"#
        #expect(try text.string(sentence("en", count)) == "1,234,567")
        #expect(try text.string(sentence("de", count)) == "1.234.567")
        #expect(try text.string(sentence("de", #"{"money":{"nanos":1500000000,"currency":"USD"}}"#)).contains("1,50"))
        #expect(try text.string(sentence("en", #"{"money":{"nanos":4000000,"currency":"USD"}}"#)) == "$0.004")
        #expect(try text.string(sentence("en", #"{"duration":{"milliseconds":4800000}}"#)) == "1 h 20 min")
        #expect(try text.string(sentence("en", #"{"time":{"at":1750000300000,"form":"left"}}"#)) == "5 min")
        // The words come from German, and the region stays the phone's.
        #expect(text.locale(for: "de").region?.identifier == "DE")
        #expect(try text.string(sentence("de", #"{"time":{"at":1767225600000,"form":"day"}}"#)).contains("Januar"))
    }

    @Test func voiceOverLearnsTheLanguageOfASentence() throws {
        let line = TroubleLine(try TroubleSamples.trouble(TroubleSamples.signInEnded, languages: ["de"]), after: "Last reading 3 h ago")
        #expect(line.text.hasPrefix("Last reading 3 h ago · "))
        #expect(line.spoken.string == line.text)
        #expect(line.spoken.attribute(.accessibilitySpeechLanguage, at: 0, effectiveRange: nil) == nil)
        #expect(line.spoken.attribute(.accessibilitySpeechLanguage, at: line.spoken.length - 1, effectiveRange: nil) as? String == "de")
    }

    /// What stands beside a button that allows something comes only from facts that the app has checked. A reason is what the other
    /// side says, so those pages must not show one.
    @Test func noPageThatAsksForAYesShowsAReason() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Alfonso")
        let names = try Regex(#"\b(Trouble[A-Z]?\w*|CauseWords|CauseText)\b"#)
        for folder in ["Approvals", "Elicitations"] {
            let walker = try #require(FileManager.default.enumerator(at: app.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            let files = walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            #expect(files.count > 5, "the scan didn't reach \(folder)")
            for file in files {
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(source.firstMatch(of: names) == nil, "\(folder)/\(file.lastPathComponent) shows a reason beside a request for a yes")
            }
        }
        let view = try String(contentsOf: app.appendingPathComponent("Shared/Trouble/TroubleView.swift"), encoding: .utf8)
        #expect(view.firstMatch(of: names) != nil, "the scan doesn't find the names any more")
    }
}

@MainActor
struct TroubleViewTests {
    private func view(_ trouble: Trouble, look: TroubleView.Look = .card, after lead: String? = nil,
                      open: ((TroublePlace) -> Void)? = nil,
                      openPage: @escaping (URL) -> Void = { _ in }, tryAgain: (() -> Void)? = nil,
                      copy: TextCopyDestination? = nil) throws -> UIView {
        let box = TroubleView.box(trouble, look: look, after: lead, width: 361, category: .large, open: open, openPage: openPage,
                                  tryAgain: tryAgain, copyDestination: copy)
        let view = box.make()
        view.frame = CGRect(origin: .zero, size: box.size)
        view.layoutIfNeeded()
        return try #require(all(TroubleView.self, in: view).first)
    }

    private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func buttons(_ view: UIView) -> [UIButton] { all(UIButton.self, in: view) }

    @Test func voiceOverReadsTheSentencesAsOneElementAndEachButtonByItself() throws {
        let trouble = try TroubleSamples.trouble(TroubleSamples.signInEnded, TroubleSamples.providerFault)
        let elements = try #require(try view(trouble, open: { _ in }, tryAgain: {}).accessibilityElements)
        #expect(elements.count == 3)
        let sentences = try #require(elements.first as? UIAccessibilityElement)
        #expect(sentences.accessibilityAttributedLabel?.string
            == "The sign-in for Claude has ended.\nSign in again.\nClaude has a problem at the moment.")
        #expect(sentences.accessibilityAttributedLabel?.attribute(.accessibilitySpeechLanguage, at: 0, effectiveRange: nil) as? String == "en")
        #expect(elements.dropFirst().compactMap { ($0 as? UIView)?.accessibilityLabel } == ["Open sign-ins", "Try again"])
    }

    @Test func aButtonNeedsAPlaceAndAPageThatOpensIt() throws {
        var opened: [TroublePlace] = []
        let shown = try view(TroubleSamples.trouble(TroubleSamples.signInEnded), open: { opened.append($0) })
        try #require(buttons(shown).first).sendActions(for: .touchUpInside)
        #expect(opened == [.signIns])
        #expect(try buttons(view(TroubleSamples.trouble(TroubleSamples.signInEnded))).isEmpty)
        #expect(try buttons(view(TroubleSamples.trouble(TroubleSamples.providerFault), open: { _ in })).isEmpty)
    }

    /// The part of CortexKit doesn't say whether it has begun, so sending the same request again could do it twice.
    @Test func tryAgainOnlyShowsWhereItDoesNoHarm() throws {
        #expect(try buttons(view(TroubleSamples.trouble(TroubleSamples.providerFault), tryAgain: {})).count == 1)
        #expect(try buttons(view(TroubleSamples.trouble(TroubleSamples.providerFault, changes: true), tryAgain: {})).isEmpty)
    }

    @Test func anUnknownCodeCanBeCopiedWithItsDetails() throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let trouble = try TroubleSamples.trouble(TroubleSamples.unknown)
        let shown = try view(trouble, copy: TextCopyDestination(pasteboard: board))
        #expect(all(UILabel.self, in: shown).contains { $0.text == "plan_on_hold" })
        let button = try #require(buttons(shown).first)
        #expect(button.accessibilityLabel == "Copy details")
        button.sendActions(for: .touchUpInside)
        #expect(board.string == trouble.details)
        #expect(button.accessibilityLabel == "Copied")
    }

    @Test func aCommandStandsBelowItsTitleAndIsCopied() throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let shown = try view(TroubleSamples.trouble(TroubleSamples.vaultCommand), copy: TextCopyDestination(pasteboard: board))
        let texts = all(UILabel.self, in: shown).compactMap { $0.attributedText?.string ?? $0.text }
        let title = try #require(texts.firstIndex(of: "In a terminal on studio:"))
        #expect(texts.dropFirst(title + 1).first == "ck doctor")
        // The text of the command lies above the box with the button, and the tap still arrives there.
        let button = try #require(buttons(shown).first), center = button.convert(CGPoint(x: 22, y: 22), to: shown)
        #expect(shown.hitTest(center, with: nil)?.isDescendant(of: button) == true)
        button.sendActions(for: .touchUpInside)
        #expect(board.string == "ck doctor")
    }

    @Test func aPageThatHelpsIsAButtonAndNeverAnAddressThatCameWithTheCause() throws {
        let driver = #"{"module":"synapse","code":"gpu_driver_old","group":"update","values":{"needed":"580.65"},"link":"https://example.com"}"#
        var opened: [URL] = []
        let shown = try view(TroubleSamples.trouble(driver), openPage: { opened.append($0) })
        let button = try #require(buttons(shown).first)
        #expect(buttons(shown).count == 1 && button.accessibilityLabel == "Open the page")
        button.sendActions(for: .touchUpInside)
        #expect(opened.count == 1 && opened.first?.scheme == "https" && opened.first?.host() != "example.com")
    }

    @Test func aUsedUpCreditLeadsToTheProvidersPageAndNeverToAnAddressThatCameWithTheCause() throws {
        func cause(_ provider: String) -> String {
            #"{"module":"colliculus","code":"provider_credit_used_up","group":"limit","values":{"provider":{"id":"\#(provider)"}},"page":"https://example.com"}"#
        }
        var opened: [URL] = []
        let shown = try view(TroubleSamples.trouble(cause("elevenlabs")), openPage: { opened.append($0) })
        let button = try #require(buttons(shown).first)
        #expect(buttons(shown).count == 1 && button.accessibilityLabel == "Open the provider’s page")
        button.sendActions(for: .touchUpInside)
        #expect(opened.map(\.absoluteString) == ["https://elevenlabs.io/app/subscription"])
        #expect(buttons(try view(TroubleSamples.trouble(cause("nobody-knows-it")))).isEmpty)
    }

    /// In the place of a quiet sentence of a page the reason has that sentence's look: its font, its color and no sign.
    @Test func aReasonTakesTheLookOfTheLineItStandsFor() throws {
        let trouble = try TroubleSamples.trouble(TroubleSamples.signInEnded, TroubleSamples.providerFault)
        var opened: [TroublePlace] = []
        let shown = try view(trouble, look: .line(.caption1, PaperPalette.inkSoft), after: "Not deleted. ", open: { opened.append($0) })
        // The title of the button comes before the sentences.
        let labels = all(UILabel.self, in: shown).suffix(3)
        #expect(labels.compactMap(\.text)
            == ["Not deleted. The sign-in for Claude has ended.", "Sign in again.", "Claude has a problem at the moment."])
        for label in labels {
            #expect(label.font == PaperText.font(.caption1, category: .large))
            #expect(label.textColor == PaperPalette.inkSoft)
        }
        #expect(all(UIImageView.self, in: shown).isEmpty)
        let sentences = try #require(shown.accessibilityElements?.first as? UIAccessibilityElement)
        #expect(sentences.accessibilityAttributedLabel?.string.hasPrefix("Not deleted. The sign-in for Claude has ended.\n") == true)
        try #require(buttons(shown).first).sendActions(for: .touchUpInside)
        #expect(opened == [.signIns])
    }

    /// A page whose own sentence stands in the middle keeps everything about the reason there.
    @Test func aCenteredReasonStandsInTheMiddleWithItsButtons() throws {
        for trouble in [try TroubleSamples.trouble(TroubleSamples.signInEnded, TroubleSamples.providerFault),
                        try TroubleSamples.trouble(TroubleSamples.unknown)] {
            let shown = try view(trouble, look: .line(.subheadline, PaperPalette.inkSoft, isCentered: true), open: { _ in })
            let labels = all(UILabel.self, in: shown).filter { label in !buttons(shown).contains { label.isDescendant(of: $0) } }
            #expect(labels.count >= 2)
            for view in labels as [UIView] + buttons(shown) {
                let middle = view.convert(CGPoint(x: view.bounds.midX, y: 0), to: shown).x
                #expect(abs(middle - shown.bounds.midX) <= 1, "\(view.accessibilityLabel ?? "") stands at \(middle)")
            }
            #expect(labels.allSatisfy { $0.textAlignment == .center })
        }
    }

    @Test func aNoteSaysThePagesOwnSentenceWithoutAReadableReason() throws {
        func texts(_ causes: Trouble.Causes?, places: [TroublePlace: () -> Void] = [:]) -> [String] {
            let note = TroubleNote("It didn't work.", causes.map { .init(causes: $0, module: "insula", computer: "studio", lead: "studio · ") })
            let box = note.box(.footnote, PaperPalette.inkSoft, width: 361, category: .large, places: places) {
                .text($0, PaperText.font(.footnote, category: .large), PaperPalette.inkSoft, width: 361)
            }
            return all(UILabel.self, in: box.make()).compactMap(\.text)
        }
        #expect(texts(nil) == ["It didn't work."])
        #expect(texts(Trouble.Causes(object: Data(#"{"causes":"no list"}"#.utf8))) == ["It didn't work."])
        #expect(texts(TroubleSamples.causes(TroubleSamples.signInEnded)) == ["studio · The sign-in for Claude has ended.", "Sign in again."])
        #expect(texts(TroubleSamples.causes(TroubleSamples.signInEnded), places: [.permissions: {}]).count == 2, "no button for another place")
        #expect(texts(TroubleSamples.causes(TroubleSamples.signInEnded), places: [.signIns: {}]).contains("Open sign-ins"))
    }

    @Test func theReasonsOfARefusalComeOutOfItsDetail() throws {
        let detail = FedJSONValue.object(["causes": .array([.object(["code": .string("key_gone"), "group": .string("not_found")])]), "field": .string("x")])
        let refused = FedFailure.moduleError(code: "unknown_credential", message: "gone", detail: detail)
        let causes = try #require(Trouble.Causes(refusal: refused))
        #expect(causes.message == "gone")
        #expect(Trouble(causes, module: "plexus", on: "studio", languages: ["en"])?.first.code == "key_gone")
        #expect(Trouble.Causes(refusal: FedFailure.moduleError(code: "x", message: "", detail: nil)) == nil)
        #expect(Trouble.Causes(refusal: URLError(.timedOut)) == nil)
        #expect(Trouble.Causes(in: ["causes": NSNull()]) != nil && Trouble.Causes(in: [:]) == nil && Trouble.Causes(in: nil) == nil)
    }

    @Test func aQuoteNamesItsSpeakerAndTheDoubtStandsWithTheSentence() throws {
        let shown = try view(TroubleSamples.trouble(TroubleSamples.quoted, changes: true), look: .plain, tryAgain: {})
        let spoken = try #require((shown.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityAttributedLabel?.string)
        let lines = spoken.split(separator: "\n").map(String.init)
        try #require(lines.count == 4, "\(lines)")
        #expect(lines[0] == "Anthropic refused to use the reset.")
        #expect(lines[1].contains("Card expired") && lines[1] != "Card expired")
        #expect(lines[2] == "Anthropic")
        #expect(lines[3] == "It may have gone through. Look before you try again.")
        #expect(buttons(shown).isEmpty, "a request that may have gone through must not be sent again from here")
    }
}
