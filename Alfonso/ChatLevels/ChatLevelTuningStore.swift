import Foundation
import Observation
import OSLog

/// Each level may have a whole set of values shared by every chat on this device.
@MainActor
@Observable
final class ChatLevelTuningStore {
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "ChatLevelTuning")
    static var defaultURL: URL { AppStores.current.places.chatLevelTuning }

    private let file: URL
    private let defaults: [String: ChatLevelsTable.Values]
    private let stretchIDs: Set<String>
    private let canWriteFile: Bool
    private var overrides: [String: ChatLevelsTable.Values]

    static let notesInPlaceKey = "chatLevels.workNotesInPlace"

    /// `settings` remembers that `keepNotesInPlace` has run.
    init(table: ChatLevelsTable, file: URL = ChatLevelTuningStore.defaultURL, settings: UserDefaults? = nil) {
        let defaults = Dictionary(uniqueKeysWithValues: table.levels.map { ($0.id, $0.values) })
        let stretchIDs = Set(table.stretches.map(\.id))
        self.file = file
        self.defaults = defaults
        self.stretchIDs = stretchIDs
        do {
            let data = try Data(contentsOf: file)
            overrides = try Self.decode(data, defaults: defaults, stretchIDs: stretchIDs)
            canWriteFile = true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            overrides = [:]
            canWriteFile = true
        } catch {
            // A newer build may understand the file. Leave it intact even if the person tunes a level now.
            Self.log.error("Could not read chat-levels.json: \(error.localizedDescription)")
            overrides = [:]
            canWriteFile = false
        }
        if let settings, canWriteFile { keepNotesInPlace(settings) }
    }

    /// Work notes were grouped with the work around them by default and now stay where they were written. A changed level is stored
    /// whole, so without this a person who once changed anything on it would never get the new default. It runs once,
    /// so a person who groups the notes afterwards keeps that choice.
    private func keepNotesInPlace(_ settings: UserDefaults) {
        let notes = ChatToolKinds.NonTool.commentary.rawValue
        guard !settings.bool(forKey: Self.notesInPlaceKey), defaults.values.allSatisfy({ $0.kinds[notes]?.group == false }) else { return }
        for (level, stored) in overrides where stored.kinds[notes]?.group == true {
            var values = stored
            values.kinds[notes]?.group = false
            // A file that couldn't be written is tried again at the next start.
            guard set(values, for: level) else { return }
        }
        settings.set(true, forKey: Self.notesInPlaceKey)
    }

    func values(for level: String) -> ChatLevelsTable.Values? {
        overrides[level] ?? defaults[level]
    }

    func changed(_ level: String) -> Bool {
        overrides[level] != nil
    }

    @discardableResult
    func set(_ values: ChatLevelsTable.Values, for level: String) -> Bool {
        guard let baseline = defaults[level],
              Set(values.kinds.keys) == Set(baseline.kinds.keys),
              stretchIDs.contains(values.stretches) else { return false }
        return replace(level, with: values == baseline ? nil : values)
    }

    @discardableResult
    func reset(_ level: String) -> Bool {
        replace(level, with: nil)
    }

    private func replace(_ level: String, with values: ChatLevelsTable.Values?) -> Bool {
        guard overrides[level] != values else { return false }
        var next = overrides
        next[level] = values
        if canWriteFile {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                let data = try encoder.encode(next.mapValues(SavedValues.init))
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            } catch {
                Self.log.error("Could not save chat-levels.json: \(error.localizedDescription)")
                return false
            }
        }
        overrides = next
        return true
    }

    private static func decode(
        _ data: Data, defaults: [String: ChatLevelsTable.Values], stretchIDs: Set<String>
    ) throws -> [String: ChatLevelsTable.Values] {
        let disk = try JSONDecoder().decode([String: SavedValues?].self, from: data)
        var result: [String: ChatLevelsTable.Values] = [:]
        for (level, saved) in disk {
            guard let baseline = defaults[level] else { throw FileError.unknownLevel(level) }
            guard let saved else { continue }
            guard Set(saved.kinds.keys) == Set(SavedValues(baseline).kinds.keys),
                  stretchIDs.contains(saved.stretches) else { throw FileError.invalidValues(level) }
            let values = saved.values(baseline: baseline)
            if values != baseline { result[level] = values }
        }
        return result
    }

    private enum FileError: Error {
        case unknownLevel(String)
        case invalidValues(String)
    }
}

private extension ChatLevelTuningStore {
    /// Keep the desktop's whole-set format: its `shell` and `collapse` fields
    /// are named `commands` and `short` in the bundled table.
    struct SavedValues: Codable {
        let kinds: [String: SavedKind]
        let stretches: String
        let bubbles: Bool
        let time: Bool
        let tokens: Bool
        let seal: Bool
        let lines: Bool

        enum CodingKeys: String, CodingKey, CaseIterable {
            case kinds, stretches, bubbles, time, tokens, seal, lines
        }

        init(_ values: ChatLevelsTable.Values) {
            var storedKinds = values.kinds.mapValues(SavedKind.init)
            if Self.usesShellAlias(for: values) {
                let commands = storedKinds.removeValue(forKey: "commands")
                storedKinds["shell"] = commands
            }
            kinds = storedKinds
            stretches = values.stretches
            bubbles = values.bubbles
            time = values.time
            tokens = values.tokens
            seal = values.seal
            lines = values.lines
        }

        init(from decoder: Decoder) throws {
            let fields = try StrictFields.read(CodingKeys.self, from: decoder)
            kinds = try fields.decode([String: SavedKind].self, forKey: .kinds)
            stretches = try fields.decode(String.self, forKey: .stretches)
            bubbles = try fields.decode(Bool.self, forKey: .bubbles)
            time = try fields.decode(Bool.self, forKey: .time)
            tokens = try fields.decode(Bool.self, forKey: .tokens)
            seal = try fields.decode(Bool.self, forKey: .seal)
            lines = try fields.decode(Bool.self, forKey: .lines)
        }

        func values(baseline: ChatLevelsTable.Values) -> ChatLevelsTable.Values {
            var mappedKinds = kinds.mapValues(\.values)
            if Self.usesShellAlias(for: baseline) {
                let shell = mappedKinds.removeValue(forKey: "shell")
                mappedKinds["commands"] = shell
            }
            return ChatLevelsTable.Values(kinds: mappedKinds, stretches: stretches, bubbles: bubbles,
                                          time: time, tokens: tokens, seal: seal, lines: lines)
        }

        private static func usesShellAlias(for values: ChatLevelsTable.Values) -> Bool {
            values.kinds["commands"] != nil && values.kinds["shell"] == nil
        }
    }

    struct SavedKind: Codable {
        let show: Bool
        let group: Bool
        let collapse: Bool

        enum CodingKeys: String, CodingKey, CaseIterable { case show, group, collapse }

        init(_ kind: ChatLevelsTable.KindValues) {
            show = kind.show
            group = kind.group
            collapse = kind.short
        }

        init(from decoder: Decoder) throws {
            let fields = try StrictFields.read(CodingKeys.self, from: decoder)
            show = try fields.decode(Bool.self, forKey: .show)
            group = try fields.decode(Bool.self, forKey: .group)
            collapse = try fields.decode(Bool.self, forKey: .collapse)
        }

        var values: ChatLevelsTable.KindValues {
            ChatLevelsTable.KindValues(show: show, group: group, short: collapse)
        }
    }

    private struct StrictFields {
        struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        static func read<Keys: CodingKey & CaseIterable>(
            _ type: Keys.Type, from decoder: Decoder
        ) throws -> KeyedDecodingContainer<Keys> {
            // A container keyed by an enum only reports the keys it already knows about.
            let raw = try decoder.container(keyedBy: Key.self)
            let allowed = Set(Keys.allCases.map(\.stringValue))
            if let unknown = raw.allKeys.first(where: { !allowed.contains($0.stringValue) }) {
                throw DecodingError.dataCorruptedError(forKey: unknown, in: raw, debugDescription: "Unknown setting")
            }
            return try decoder.container(keyedBy: type)
        }
    }
}
