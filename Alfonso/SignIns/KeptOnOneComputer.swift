import Foundation
import Observation

/// What this phone has just asked one computer to keep for itself, while the
/// person's other computers haven't heard of it yet.
///
/// Such a computer goes on listing its copy for a while. "Keep only on …"
/// there would leave the key on two computers, and "Delete" would act on
/// something that is about to go, so neither is offered while the row is
/// unchanged. Nothing of this is saved: after a new start of the app the
/// lists alone decide.
@MainActor @Observable
final class KeptOnOneComputer {
    static let shared = KeptOnOneComputer()

    enum Item: Hashable {
        /// A saved key, by the id of its row.
        case key(String)
        /// A Fonso's secret, by its name.
        case secret(String)
    }

    /// The parts of a row that change when its computer hears of the change.
    struct Copy: Equatable {
        let incarnation: String
        let versions: [SignInVersion]?

        static func == (lhs: Copy, rhs: Copy) -> Bool {
            lhs.incarnation == rhs.incarnation && Set(lhs.versions ?? []) == Set(rhs.versions ?? [])
        }
    }

    private struct Record {
        let keeper: String
        let versions: Set<SignInVersion>
        /// The copy each other computer listed first since then, or nil once
        /// its list showed something else.
        var copies: [String: Copy?] = [:]

        /// Whether a row still has one of the versions that are kept elsewhere now.
        func holds(_ copy: Copy) -> Bool { !versions.isDisjoint(with: copy.versions ?? []) }
    }

    private var records: [Item: Record] = [:]

    /// Remembers that `computerKey` keeps `item` alone now. `versions` are the
    /// ones the request named; without any no other computer had it.
    func kept(_ item: Item, on computerKey: String, versions: [SignInVersion]?) {
        records[item] = versions.map { Record(keeper: computerKey, versions: Set($0)) }
    }

    /// Remembers that `item` is shared again.
    func shared(_ item: Item) { records[item] = nil }

    /// Takes note of what one computer's new list says about an item: its row,
    /// or nil when the list doesn't have it.
    func read(_ item: Item, on computerKey: String, copy: Copy?) {
        guard var record = records[item], record.keeper != computerKey else { return }
        let old: Copy? = switch record.copies[computerKey] {
        case let .some(known): known == copy ? known : nil
        case .none: copy.flatMap { record.holds($0) ? $0 : nil }
        }
        if let known = record.copies[computerKey], known == old { return }
        record.copies[computerKey] = .some(old)
        records[item] = record
    }

    /// Whether `computerKey` still lists the copy from before the change.
    func isOldCopy(_ item: Item, on computerKey: String, copy: Copy) -> Bool {
        guard let record = records[item], record.keeper != computerKey else { return false }
        if let known = record.copies[computerKey] { return known == copy }
        return record.holds(copy)
    }

    /// Every item that is remembered, so that a new list can be checked for it.
    var items: [Item] { Array(records.keys) }
}
