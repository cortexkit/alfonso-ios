import Foundation

extension ChatToolKinds {
    /// The kinds of calls that this app counts in a stretch of work. The shared
    /// library counts some calls itself and names them in English; the same
    /// names here join both counts, and one place says what a chat shows.
    enum Counted: CaseIterable, Sendable {
        case readFiles, editedFiles, wroteFiles, ranCommands
        case searched, searchedWeb, usedComputer, usedBrowser
        case readBoard, updatedBoard, wroteToChannels, managedRooms
        case readChannels, askedQuestions, updatedAsks, startedWorkers
        case managedWorkers, askedSidekick, stampedOutputs, savedMemories
        case updatedMemories, archivedMemories, acceptedMemoryChanges, keptMemories
        case mergedMemories, lookedUpMemories, managedMemories, waitedOnCommands
        case stoppedCommands, ranPrograms, setTimers, sentNotices
        case sentMessages, madeCalls

        /// The library's English names for this kind. They are compared, never shown.
        var tally: Tally {
            switch self {
            case .readFiles: Tally(verb: "Read", noun: .init(singular: "file", plural: "files"))
            case .editedFiles: Tally(verb: "Edited", noun: .init(singular: "file", plural: "files"))
            case .wroteFiles: Tally(verb: "Wrote", noun: .init(singular: "file", plural: "files"))
            case .ranCommands: Tally(verb: "Ran", noun: .init(singular: "command", plural: "commands"))
            case .searched: Tally(verb: "Searched", noun: .init(singular: "time", plural: "times"))
            case .searchedWeb: Tally(verb: "Searched the web")
            case .usedComputer: Tally(verb: "Used the computer")
            case .usedBrowser: Tally(verb: "Used the browser")
            case .readBoard: Tally(verb: "Read the board")
            case .updatedBoard: Tally(verb: "Updated the board")
            case .wroteToChannels: Tally(verb: "Wrote to", noun: .init(singular: "channel", plural: "channels"))
            case .managedRooms: Tally(verb: "Managed rooms", once: true)
            case .readChannels: Tally(verb: "Read", noun: .init(singular: "channel", plural: "channels"))
            case .askedQuestions: Tally(verb: "Asked", noun: .init(singular: "question", plural: "questions"))
            case .updatedAsks: Tally(verb: "Updated", noun: .init(singular: "ask", plural: "asks"))
            case .startedWorkers: Tally(verb: "Started", noun: .init(singular: "worker", plural: "workers"))
            case .managedWorkers: Tally(verb: "Managed workers", once: true)
            case .askedSidekick: Tally(verb: "Asked sidekick")
            case .stampedOutputs: Tally(verb: "Stamped old outputs", once: true)
            case .savedMemories: Tally(verb: "Saved", noun: .init(singular: "memory", plural: "memories"))
            case .updatedMemories: Tally(verb: "Updated", noun: .init(singular: "memory", plural: "memories"))
            case .archivedMemories: Tally(verb: "Archived", noun: .init(singular: "memory", plural: "memories"))
            case .acceptedMemoryChanges: Tally(verb: "Accepted", noun: .init(singular: "memory change", plural: "memory changes"))
            case .keptMemories: Tally(verb: "Kept", noun: .init(singular: "memory unchanged", plural: "memories unchanged"))
            case .mergedMemories: Tally(verb: "Merged memories", once: true)
            case .lookedUpMemories: Tally(verb: "Looked up memories", once: true)
            case .managedMemories: Tally(verb: "Managed memories", once: true)
            case .waitedOnCommands: Tally(verb: "Waited on", noun: .init(singular: "command", plural: "commands"))
            case .stoppedCommands: Tally(verb: "Stopped", noun: .init(singular: "command", plural: "commands"))
            case .ranPrograms: Tally(verb: "Ran", noun: .init(singular: "program", plural: "programs"))
            case .setTimers: Tally(verb: "Set", noun: .init(singular: "timer", plural: "timers"))
            case .sentNotices: Tally(verb: "Sent", noun: .init(singular: "notice", plural: "notices"))
            case .sentMessages: Tally(verb: "Sent", noun: .init(singular: "PM", plural: "PMs"))
            case .madeCalls: Tally(verb: "Made", noun: .init(singular: "call", plural: "calls"))
            }
        }

        private static let byKey = Dictionary(uniqueKeysWithValues: allCases.map { ($0.tally.key, $0) })

        /// The kind that the library's names mean, if this app has words for it.
        init?(_ tally: Tally) {
            guard let known = Self.byKey[tally.key] else { return nil }
            self = known
        }

        func words(_ count: Int) -> LocalizedStringResource {
            switch self {
            case .readFiles: .ChatLevels.tallyReadFiles(count: count)
            case .editedFiles: .ChatLevels.tallyEditedFiles(count: count)
            case .wroteFiles: .ChatLevels.tallyWroteFiles(count: count)
            case .ranCommands: .ChatLevels.tallyRanCommands(count: count)
            case .searched: .ChatLevels.tallySearched(count: count)
            case .searchedWeb: .ChatLevels.tallySearchedWeb(count: count)
            case .usedComputer: .ChatLevels.tallyUsedComputer(count: count)
            case .usedBrowser: .ChatLevels.tallyUsedBrowser(count: count)
            case .readBoard: .ChatLevels.tallyReadBoard(count: count)
            case .updatedBoard: .ChatLevels.tallyUpdatedBoard(count: count)
            case .wroteToChannels: .ChatLevels.tallyWroteToChannels(count: count)
            case .managedRooms: .ChatLevels.tallyManagedRooms
            case .readChannels: .ChatLevels.tallyReadChannels(count: count)
            case .askedQuestions: .ChatLevels.tallyAskedQuestions(count: count)
            case .updatedAsks: .ChatLevels.tallyUpdatedAsks(count: count)
            case .startedWorkers: .ChatLevels.tallyStartedWorkers(count: count)
            case .managedWorkers: .ChatLevels.tallyManagedWorkers
            case .askedSidekick: .ChatLevels.tallyAskedSidekick(count: count)
            case .stampedOutputs: .ChatLevels.tallyStampedOutputs
            case .savedMemories: .ChatLevels.tallySavedMemories(count: count)
            case .updatedMemories: .ChatLevels.tallyUpdatedMemories(count: count)
            case .archivedMemories: .ChatLevels.tallyArchivedMemories(count: count)
            case .acceptedMemoryChanges: .ChatLevels.tallyAcceptedMemoryChanges(count: count)
            case .keptMemories: .ChatLevels.tallyKeptMemories(count: count)
            case .mergedMemories: .ChatLevels.tallyMergedMemories
            case .lookedUpMemories: .ChatLevels.tallyLookedUpMemories
            case .managedMemories: .ChatLevels.tallyManagedMemories
            case .waitedOnCommands: .ChatLevels.tallyWaitedOnCommands(count: count)
            case .stoppedCommands: .ChatLevels.tallyStoppedCommands(count: count)
            case .ranPrograms: .ChatLevels.tallyRanPrograms(count: count)
            case .setTimers: .ChatLevels.tallySetTimers(count: count)
            case .sentNotices: .ChatLevels.tallySentNotices(count: count)
            case .sentMessages: .ChatLevels.tallySentMessages(count: count)
            case .madeCalls: .ChatLevels.tallyMadeCalls(count: count)
            }
        }
    }
}

extension ChatToolKinds.Tally {
    /// What a chat shows for `count` calls of this kind. Names of the library
    /// that this app doesn't know are joined as they come.
    func phrase(_ count: Int) -> String {
        if let tool { return String(localized: .ChatLevels.tallyCalled(tool: tool, count: count)) }
        if let known = ChatToolKinds.Counted(self), once || !known.tally.once || count < 2 {
            return String(localized: known.words(count))
        }
        if let noun { return "\(verb) \(count) \(count == 1 ? noun.singular : noun.plural)" }
        return once ? verb : String(localized: .ChatLevels.tallyOther(verb: verb, count: count))
    }
}
