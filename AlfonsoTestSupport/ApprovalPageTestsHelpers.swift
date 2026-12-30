import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ApprovalPageTestsHelpers {
    typealias Rules = ApprovalMachine

    /// The rules and the page of one card on a computer called Studio, one second after the card was made. Every tap goes through the rules, as
    /// in the app.
    @MainActor final class Phone {
        let machine: Rules, id: String, card: Data
        private(set) var steady: Int64 = 5_000_000
        private let openedAt: Int64
        private var showing = ApprovalDriver.Showing()
        private(set) var told: [Rules.Event] = []
        private(set) var asked: [Rules.Action] = []
        private(set) var signsFor: Rules.SignsFor?
        private(set) var needsStanding: String?
        private let openText: (Rules.Call) -> Rules.TextEnd?
        var readCard: ((Rules.Call) -> Rules.Reading)?
        var respondsToReadActions = true
        var isInSight = true
        private(set) var view: ApprovalPageView!

        init(_ card: Data, computer: String = "Studio", at nowMs: Int64? = nil, factsExpanded: Bool = false,
             fonsos: [String: String] = [:], projects: [String: String] = [:],
             languages: [String] = ["en"], ownerCheck: DeviceOwnerCheck = .faceID, directory: AgentCreatureDirectory = .shared, ownDevice: String? = nil, vault: String? = nil,
             openText: @escaping (Rules.Call) -> Rules.TextEnd? = { _ in .failed }) throws {
            let wire = try #require(try JSONSerialization.jsonObject(with: card) as? [String: Any])
            (self.card, id) = (card, wire["elicitationId"] as? String ?? "")
            openedAt = nowMs ?? ((wire["createdAtMs"] as? NSNumber)?.int64Value ?? 0) + 1_000
            self.openText = openText
            machine = try Rules(now: .init(steady: steady, real: openedAt), transfers: [])
            _ = try machine.know(.init(languages: languages, device: .iphone, check: ownerCheck.inWords, computers: ["studio": computer], fonsos: fonsos,
                                       projects: projects))
            view = ApprovalPageView(actions: .init(tell: { [weak self] in self?.tell($0) }), now: { [weak self, instant = now] in self?.now ?? instant }, directory: directory,
                                    ownerCheck: ownerCheck, factsExpanded: factsExpanded)
            view.isInSight = { [weak self] in self?.isInSight == true }
            let names = Rules.Names(computer: computer, vaults: vault.map { [.init(id: $0, name: computer)] } ?? [],
                                    computers: .init(thisComputer: .notKnown, thisVault: vault, ownNames: [],
                ownFonsos: fonsos.map { .init(agentID: $0.key, name: $0.value) }))
            tell(.appProof(computer: "studio", proof: .proven))
            tell(.open(.init(computer: "studio", id: id, card: .init(computer: "studio", card: card, age: age), names: names, ownDevice: ownDevice)))
            told = []
        }

        convenience init(_ record: ElicitationRecord, computer: String = "Studio", at nowMs: Int64? = nil,
                         factsExpanded: Bool = false, ownerCheck: DeviceOwnerCheck = .faceID, ownDevice: String? = nil) throws {
            try self.init(#require(record.served?.json), computer: computer, at: nowMs, factsExpanded: factsExpanded, ownerCheck: ownerCheck, ownDevice: ownDevice)
        }

        var now: Rules.Now { .init(steady: steady, real: openedAt + steady - 5_000_000) }
        var age: Rules.Age { .init(asked: steady, clockAhead: 0) }
        var page: Rules.Page? { showing.page }
        var words: ApprovalWords.Page? { showing.words }
        var readableText: ApprovalDriver.ReadableText? { showing.text }

        func tap(_ option: String) throws {
            let shown = try #require(page)
            tell(.tap(.init(version: shown.version, choices: shown.choices, option: option)))
        }

        /// Read the current page before pressing, then read the confirmation if there is one.
        func press(_ option: String) throws {
            advance(1_000)
            try tap(option)
            if page?.options.contains(where: { $0.id == option && $0.isArmed }) == true {
                advance(1_000)
                try tap(option)
            }
        }

        /// Type into the field, then press the offered button after reading the page.
        /// A choice that needs confirmation first gets a tap with no field value.
        func requestSeal(for option: String = "allow_once", bytes: Int) throws
            -> (version: UInt64, key: Data, info: Data, maxBytes: Int) {
            let field = try #require(page?.what?.field)
            tell(.fieldChanged(version: field.version, bytes: UInt(bytes)))
            advance(1_000)
            if try #require(page?.options.first { $0.id == option }).takesTwoTaps {
                try tap(option)
                advance(1_000)
                try #require(page?.options.first { $0.id == option }?.isArmed == true)
            }
            let shown = try #require(page)
            let before = asked.count
            tell(.send(.init(version: shown.version, choices: shown.choices, option: option)))
            guard asked.count > before, case let .seal(version, key, info, maxBytes)? = asked.last else {
                Issue.record("Pressing the field's answer did not request sealing")
                throw CocoaError(.coderInvalidValue)
            }
            return (version, key, info, Int(clamping: maxBytes))
        }

        func receive(_ card: Data) {
            tell(.came(.init(computer: "studio", card: card, age: age)))
        }

        func mayLeave(_ answer: UInt64) -> Bool {
            (try? machine.mayLeave(answer: answer, at: steady)) == true
        }

        func advance(_ milliseconds: Int64) {
            steady += milliseconds
            tell(.tick)
        }

        /// Some negative tests submit a previous page's token on purpose. The bridge may decline
        /// that token before the rules see it; the test still has to check that no answer leaves.
        func tellObsolete(_ event: Rules.Event) {
            deliver(event, allowingObsoleteToken: true)
        }

        func tell(_ event: Rules.Event) {
            deliver(event, allowingObsoleteToken: false)
        }

        private func deliver(_ event: Rules.Event, allowingObsoleteToken: Bool) {
            told.append(event)
            do {
                let reply = try machine.handle(event, now: now)
                signsFor = reply.signsFor
                needsStanding = reply.needsStanding
                if !reply.isSamePage { (showing.page, showing.words) = (reply.page, reply.words) }
                asked += reply.actions
                for case let .showText(number, paragraphs) in reply.actions { showing.text = .init(number: number, paragraphs: paragraphs) }
                if case let .here(number, _)? = showing.page?.text?.is, number == showing.text?.number {} else { showing.text = nil }
                view.show(showing)
                if respondsToReadActions {
                    for case let .read(number, call) in reply.actions { tell(.read(number: number, end: readCard?(call) ?? .answered(body: card, age: age))) }
                }
                for case let .openText(number, call) in reply.actions {
                    if let end = openText(call) { tell(.textCame(number: number, end: end)) }
                }
            } catch {
                if allowingObsoleteToken, case .badRequest(let part) = error,
                   ["version", "choices", "number"].contains(part) { return }
                // The bridge reports schema names, never any of the approval's contents.
                let failure = switch error {
                case .badRequest(let part): "bad request: \(part)"
                case .notStarted: "not started"
                case .panicked: "panicked"
                case .ended: "ended"
                case .unreadableReply: "unreadable reply"
                }
                Issue.record("the rules failed on \(id): \(failure)")
            }
        }
    }
}
