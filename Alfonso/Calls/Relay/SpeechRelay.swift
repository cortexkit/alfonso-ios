import Foundation
import SubcFed

/// Speaks the computer's `say` answers into the vendor call, each exactly
/// once.
///
/// A say is identified by its exact say_id for the whole call, across watch
/// reopens and channel replacements: the first accepted text wins and any
/// repeat, changed or not, is ignored. Before a say is queued its ledger
/// entry, its outbound bytes and its room in a later report are reserved in
/// the call's budget, so nothing irreversible happens to a say that would not
/// fit. Only a successful enqueue on the vendor channel makes it said: the id
/// is then recorded here and handed to the call's reports.
@MainActor
final class SpeechRelay {
    /// A reservation failed. The call ends locally incomplete; nothing is
    /// evicted to make room.
    var onLocallyIncomplete: (() -> Void)?

    /// Say ids enqueued on the vendor channel, in that order.
    private(set) var saidIDs: [String] = []

    private let budget: CallPayloadBudget
    private let outbound: GeminiOutboundQueue
    private let reports: CallReportQueue
    /// Exact UTF-8 bytes of every say_id accepted in this call. Never evicted.
    private var ledger: Set<Data> = []
    private var ledgerReservations: [CallPayloadReservation] = []
    private var closed = false

    init(budget: CallPayloadBudget, outbound: GeminiOutboundQueue, reports: CallReportQueue) {
        self.budget = budget
        self.outbound = outbound
        self.reports = reports
    }

    /// Takes one event from the production watch reader. Returns true when a
    /// new say was queued; every other event is ignored.
    @discardableResult
    func receive(_ event: GeminiCallWire.WatchEvent) -> Bool {
        guard case let .say(id, text) = event else { return false }
        return say(id: id, text: text)
    }

    @discardableResult
    func say(id: String, text: String) -> Bool {
        guard !closed, Self.isValidSayID(id), text.utf8.count <= GeminiCallWire.textByteLimit else { return false }
        let key = Data(id.utf8)
        guard !ledger.contains(key) else { return false }
        guard let event = try? GeminiOutboundEvent.input(text: text).jsonData(),
              let reportBytes = try? FedJSONValue.string(id).jsonData().count else { return false }

        let entry: CallPayloadReservation
        do {
            entry = try budget.reserve(CallPayloadAmount(bytes: key.count, ledgerEntries: 1), for: .speechLedger)
        } catch {
            fail()
            return false
        }
        ledger.insert(key)
        ledgerReservations.append(entry)

        let input: CallPayloadReservation
        let reportSpace: CallPayloadReservation
        do {
            input = try budget.reserve(.bytes(event.count), for: .detachedSpeech)
            do {
                // The id's element in a report's said array, with its comma.
                reportSpace = try budget.reserve(.bytes(reportBytes + 1), for: .detachedSpeech)
            } catch {
                budget.release(input)
                throw error
            }
        } catch {
            fail()
            return false
        }

        outbound.enqueue(event, reservation: input) { [weak self] disposition in
            guard let self, disposition == .enqueued else {
                self?.budget.release(reportSpace)
                return
            }
            saidIDs.append(id)
            reports.admitSaid(id, reservation: reportSpace)
        }
        return true
    }

    /// End or cancellation: no further say is accepted. Queued speech is
    /// discarded by the outbound queue's own shutdown.
    func close() {
        closed = true
    }

    private func fail() {
        guard !closed else { return }
        closed = true
        onLocallyIncomplete?()
    }

    /// 1 to 128 visible ASCII bytes, as the computer's say reader requires.
    nonisolated static func isValidSayID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy { (0x21...0x7e).contains($0) }
    }
}
