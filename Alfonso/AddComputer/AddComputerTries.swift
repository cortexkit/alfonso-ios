import Foundation
import Synchronization

/// How often somebody has tried a new computer's code on this phone. Eight digits are easy to guess for a program, so the phone stops after
/// ten tries in an hour, or thirty in a day, that didn't lead to a computer. It counts before a try can be used, and across restarts.
struct AddComputerTries: Sendable {
    static let defaultsKey = "add-computer.tries"
    private static let hour: Int64 = 3_600_000, day: Int64 = 86_400_000
    private static let writes = Synchronization.Mutex<Void>(())

    private struct Try: Codable, Equatable {
        /// The exchange's own id, which the new computer makes for each code.
        let run: Data
        let atMs: Int64
        var worked = false
    }

    enum Answer: Equatable, Sendable {
        case counted
        /// The code has been tried here before. One try uses it up, whatever came of it.
        case usedUp
        /// Too many tries. The next one is possible at this moment.
        case wait(untilMs: Int64)
    }

    private nonisolated(unsafe) let settings: UserDefaults

    init(settings: UserDefaults = StoresInUse.settings) { self.settings = settings }

    /// When the next try is possible, or nil at once. The page asks before it opens the scanner.
    func waits(nowMs: Int64) -> Int64? { Self.waits(load(nowMs: nowMs), nowMs: nowMs) }

    func count(run: Data, nowMs: Int64) -> Answer {
        Self.writes.withLock { _ in
            var tries = load(nowMs: nowMs)
            guard !tries.contains(where: { $0.run == run }) else { return .usedUp }
            if let until = Self.waits(tries, nowMs: nowMs) { return .wait(untilMs: until) }
            tries.append(Try(run: run, atMs: nowMs))
            save(tries)
            return .counted
        }
    }

    /// The new computer has proven that it knows the code, so this try wasn't a guess.
    func worked(run: Data, nowMs: Int64) {
        Self.writes.withLock { _ in
            var tries = load(nowMs: nowMs)
            guard let index = tries.firstIndex(where: { $0.run == run }) else { return }
            tries[index].worked = true
            save(tries)
        }
    }

    private static func waits(_ tries: [Try], nowMs: Int64) -> Int64? {
        let guesses = tries.filter { !$0.worked }.map(\.atMs).sorted(by: >)
        // The tenth-newest and the thirtieth-newest guess each block until they are old enough.
        let ends = [(10, hour), (30, day)].compactMap { count, lasts in guesses.count >= count ? guesses[count - 1] + lasts : nil }
        return ends.filter { $0 > nowMs }.max()
    }

    /// A clock that was set back would otherwise hold a try for longer than a day.
    private func load(nowMs: Int64) -> [Try] {
        let kept = settings.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode([Try].self, from: $0) } ?? []
        return kept.compactMap { one in
            let at = min(one.atMs, nowMs)
            return at + Self.day > nowMs ? Try(run: one.run, atMs: at, worked: one.worked) : nil
        }
    }

    private func save(_ tries: [Try]) { settings.set(try? JSONEncoder().encode(tries), forKey: Self.defaultsKey) }
}
