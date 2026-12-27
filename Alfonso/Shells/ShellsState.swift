import Foundation

/// The Shells tab's list, kept from `shells.list` reads and `shells.watch`
/// notices by the rules of AFT's samples README.
struct ShellListState: Equatable, Sendable {
    /// The shells held, by task id.
    private(set) var rows: [String: ShellRow] = [:]
    /// Where a new watch resumes. Opaque: only AFT reads it.
    private(set) var cursor: String?
    /// Whether the list has been read or resynced at least once.
    private(set) var hasList = false
    /// The rows of a resync whose final part hasn't arrived yet, and the
    /// part expected next.
    private var resyncRows: [String: ShellRow]?
    private var nextPart = 0

    enum ApplyError: Error, Equatable {
        /// A resync part arrived out of order, so the list it builds can't be
        /// trusted. The watch closes and the tab reads the list instead.
        case resyncPartOutOfOrder(expected: Int, got: Int)
    }

    /// The rows in the order the tab draws them: shells still running or
    /// queued first, newest started first, then ended ones, latest ended first.
    var ordered: [ShellRow] {
        rows.values.sorted { lhs, rhs in
            if lhs.hasEnded != rhs.hasEnded { return !lhs.hasEnded }
            let left = lhs.hasEnded ? (lhs.endedAtMs ?? lhs.startedAtMs) : lhs.startedAtMs
            let right = rhs.hasEnded ? (rhs.endedAtMs ?? rhs.startedAtMs) : rhs.startedAtMs
            if left != right { return left > right }
            return lhs.taskId < rhs.taskId
        }
    }

    /// Replaces the list with a full read. A read is not a watch position, so
    /// the cursor is left as it was.
    mutating func replace(with rows: [ShellRow]) {
        self.rows = Self.keyed(rows)
        hasList = true
        resyncRows = nil
        nextPart = 0
    }

    /// Applies one watch notice. A notice's rows replace held rows of an
    /// older revision; a resync replaces the whole list once its final part
    /// arrives, and a `lagged` one the same way.
    mutating func apply(_ notice: ShellWatchNotice) throws {
        switch notice {
        case let .resync(_, part, final, rows, cursor):
            if part == 0 {
                resyncRows = [:]
                nextPart = 0
            }
            guard var building = resyncRows, part == nextPart else {
                resyncRows = nil
                nextPart = 0
                throw ApplyError.resyncPartOutOfOrder(expected: nextPart, got: part)
            }
            for row in rows { Self.insert(row, into: &building) }
            if final {
                self.rows = building
                hasList = true
                resyncRows = nil
                nextPart = 0
                if let cursor { self.cursor = cursor }
            } else {
                resyncRows = building
                nextPart = part + 1
            }
        case let .upsert(row, cursor):
            // A change during a split resync belongs to the list it builds.
            if resyncRows != nil {
                Self.insert(row, into: &resyncRows!)
            } else {
                Self.insert(row, into: &rows)
            }
            if let cursor { self.cursor = cursor }
        case let .remove(taskID, cursor):
            rows[taskID] = nil
            resyncRows?[taskID] = nil
            if let cursor { self.cursor = cursor }
        case let .status(cursor), let .unknown(_, cursor):
            if let cursor { self.cursor = cursor }
        }
    }

    /// Forgets everything, for a new filter: a cursor names a position in one
    /// filter's list only.
    mutating func reset() {
        self = ShellListState()
    }

    /// Updates a displayed copy of the list without changing a watch cursor.
    mutating func record(_ row: ShellRow) {
        Self.insert(row, into: &rows)
    }

    private static func keyed(_ rows: [ShellRow]) -> [String: ShellRow] {
        var keyed: [String: ShellRow] = [:]
        for row in rows { insert(row, into: &keyed) }
        return keyed
    }

    /// Holds `row` unless it has no agent, which the phone never shows, or a
    /// newer revision of it is already held.
    private static func insert(_ row: ShellRow, into rows: inout [String: ShellRow]) {
        guard row.agentID != nil else { return }
        if let held = rows[row.taskId], held.revision > row.revision { return }
        rows[row.taskId] = row
    }
}

/// One line of a shell's output as the screen draws it.
struct ShellOutputLine: Equatable, Identifiable, Sendable {
    let id: Int
    var text: String
    /// A range AFT withheld because it couldn't safely mask it. Drawn as a
    /// quiet "Output withheld" line, never as the marker AFT sent.
    var withheld = false
}

/// A shell's output held on the phone: the lines drawn, where each stream's
/// output ends, a PTY's latest screen, and how the shell ended.
struct ShellOutputBuffer: Equatable, Sendable {
    /// About 2 MB of text is held; the oldest lines go first.
    static let byteCap = 2 * 1024 * 1024

    /// Why the first lines held aren't the shell's first output.
    enum OlderOutput: Equatable, Sendable {
        case none
        /// The computer sent only its latest output.
        case notSent
        /// The phone dropped its oldest lines to stay under `byteCap`.
        case dropped
    }

    private(set) var lines: [ShellOutputLine] = []
    /// Raw byte offsets up to which each stream has been received.
    private(set) var received = ShellOffsets.zero
    private(set) var olderOutput: OlderOutput = .none
    private(set) var screen: ShellScreen?
    private(set) var ended: ShellRow?
    /// Whether anything has arrived, so a new subscription can resume from
    /// `received` rather than asking for the backfill again.
    private(set) var hasStarted = false
    private(set) var heldBytes = 0
    private let cap: Int
    private var nextID = 0
    /// Whether the last line is still being written, so the next text
    /// continues it.
    private var lastLineOpen = false
    /// A carriage return at the end of a chunk, waiting to see whether the
    /// next chunk starts with the line feed that pairs with it.
    private var pendingReturn = false

    init(cap: Int = ShellOutputBuffer.byteCap) {
        self.cap = cap
    }

    /// Where a new subscription resumes: nil before anything arrived, which
    /// asks for the default backfill.
    var resumePoint: ShellOffsets? { hasStarted ? received : nil }

    /// The output as one string, for tests and accessibility.
    var text: String { lines.map { $0.withheld ? String(localized: .Shells.textWithheld) : $0.text }.joined(separator: "\n") }

    mutating func apply(_ entry: ShellOutputEntry) {
        switch entry {
        case let .start(start):
            hasStarted = true
            if let before = start.truncatedBefore, before.stdout > 0 || before.stderr > 0,
               lines.isEmpty, olderOutput == .none {
                olderOutput = .notSent
            }
            if let before = start.truncatedBefore {
                received.stdout = max(received.stdout, before.stdout)
                received.stderr = max(received.stderr, before.stderr)
            }
        case let .chunk(chunk):
            hasStarted = true
            append(chunk)
        case let .screen(screen):
            hasStarted = true
            self.screen = screen
        case let .end(row):
            ended = row
        case .unknown:
            break
        }
    }

    private mutating func append(_ chunk: ShellOutputChunk) {
        guard let held = received[chunk.stream] else { return }
        // A chunk already received, as a resubscribe or a repeated read can
        // send again, is skipped. Offsets are raw bytes and the text may be
        // stripped of escapes, so a chunk that only partly overlaps can't be
        // cut to its new part; resuming always asks from `received`, so AFT
        // starts exactly there.
        guard chunk.endOffset > held, chunk.offset >= held else { return }
        if chunk.offset > held, olderOutput == .none { olderOutput = .notSent }
        if chunk.stream == "stdout" { received.stdout = chunk.endOffset } else { received.stderr = chunk.endOffset }
        if chunk.isWithheld {
            pendingReturn = false
            add(ShellOutputLine(id: takeID(), text: "", withheld: true))
            lastLineOpen = false
        } else {
            write(Self.plain(chunk.text))
        }
        trim()
    }

    /// Writes text, splitting it into lines. A lone carriage return ends a
    /// line like a line feed, so progress that redraws one line reads as
    /// successive lines rather than vanishing.
    private mutating func write(_ text: String) {
        var text = Substring(text)
        if pendingReturn {
            pendingReturn = false
            if text.first == "\n" { text = text.dropFirst() }
            lastLineOpen = false
        }
        if text.last == "\r" {
            pendingReturn = true
            text = text.dropLast()
        }
        let normalised = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let pieces = normalised.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, piece) in pieces.enumerated() {
            if index == 0, lastLineOpen, !lines.isEmpty {
                lines[lines.count - 1].text += piece
                heldBytes += piece.utf8.count
            } else if index == pieces.count - 1, piece.isEmpty {
                // Nothing follows the last line feed (or the text was empty):
                // no line starts yet.
                continue
            } else {
                add(ShellOutputLine(id: takeID(), text: String(piece)))
            }
            lastLineOpen = true
        }
        // Text that ends with a line feed, or a carriage return held back above,
        // ends its last line, so the next text starts a new one. Text that ends
        // partway through a line leaves that line open for the next chunk.
        if pendingReturn || (pieces.count > 1 && pieces.last?.isEmpty == true) { lastLineOpen = false }
    }

    private mutating func add(_ line: ShellOutputLine) {
        lines.append(line)
        heldBytes += line.text.utf8.count
    }

    private mutating func takeID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    /// Drops the oldest lines until the held text fits under the cap.
    private mutating func trim() {
        guard heldBytes > cap else { return }
        var drop = 0
        var bytes = heldBytes
        while bytes > cap, drop < lines.count - 1 {
            bytes -= lines[drop].text.utf8.count
            drop += 1
        }
        if drop > 0 {
            lines.removeFirst(drop)
            heldBytes = bytes
            olderOutput = .dropped
        }
        // One line longer than the cap keeps only its end.
        if heldBytes > cap, var only = lines.first {
            let excess = heldBytes - cap
            let utf8 = Array(only.text.utf8)
            var cut = min(excess, utf8.count)
            // Cut on a character boundary: never inside a multi-byte one.
            while cut < utf8.count, utf8[cut] & 0xC0 == 0x80 { cut += 1 }
            only.text = String(decoding: utf8[cut...], as: UTF8.self)
            lines[0] = only
            heldBytes = lines.reduce(0) { $0 + $1.text.utf8.count }
            olderOutput = .dropped
        }
    }

    /// Text without terminal escape sequences. AFT strips colour escapes
    /// when asked (`ansi: "strip"`); this removes any that remain, so the
    /// screen never shows raw escape bytes.
    static func plain(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        var result = text
        for pattern in [
            "\u{1B}\\[[0-?]*[ -/]*[@-~]",            // CSI: colours, cursor moves
            "\u{1B}\\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\\\)",  // OSC: titles, links
            "\u{1B}[@-Z\\\\-_]",                      // two-byte escapes
            "\u{1B}",                                  // a lone escape
        ] {
            result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return result
    }
}

/// Paces how often new output redraws the shell screen: at most four times
/// a second, so a fast build doesn't redraw the phone on every chunk. Output
/// that arrives inside the quarter second after a redraw is drawn together
/// when that quarter second ends.
struct ShellRedrawPacer: Equatable, Sendable {
    static let minimumInterval: TimeInterval = 0.25

    enum Decision: Equatable, Sendable {
        /// Draw at once.
        case drawNow
        /// Draw at this time; nothing else needs scheduling until then.
        case drawAt(Date)
        /// A draw is already scheduled and will include this output.
        case alreadyScheduled
    }

    private(set) var lastDraw: Date?
    private(set) var scheduled: Date?

    /// New output arrived at `now`.
    mutating func outputArrived(at now: Date) -> Decision {
        if scheduled != nil { return .alreadyScheduled }
        guard let lastDraw, now.timeIntervalSince(lastDraw) < Self.minimumInterval else {
            return .drawNow
        }
        let at = lastDraw.addingTimeInterval(Self.minimumInterval)
        scheduled = at
        return .drawAt(at)
    }

    /// A redraw happened at `now`.
    mutating func drew(at now: Date) {
        lastDraw = now
        scheduled = nil
    }
}
