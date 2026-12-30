import Foundation

// The shared library's table has its names in English. The ones it has today
// are in the app's own languages here. A name that came with a newer library
// stands as the library writes it.

extension ChatLevelsTable.Level {
    /// The level's name.
    var title: String {
        switch id {
        case "conversation": String(localized: .ChatLevels.levelConversation)
        case "activity": String(localized: .ChatLevels.levelActivity)
        case "work": String(localized: .ChatLevels.levelWork)
        case "everything": String(localized: .ChatLevels.levelEverything)
        default: name
        }
    }

    /// What the level shows of the work of `agent`.
    func about(_ agent: String) -> String {
        switch id {
        case "conversation": String(localized: .ChatLevels.levelConversationAbout(agent: agent))
        case "activity": String(localized: .ChatLevels.levelActivityAbout)
        case "work": String(localized: .ChatLevels.levelWorkAbout)
        case "everything": String(localized: .ChatLevels.levelEverythingAbout)
        default: sentence.replacingOccurrences(of: "{agent}", with: agent)
        }
    }
}

extension ChatLevelsTable.Kind {
    /// What the kind of work is called.
    var title: String {
        switch id {
        case "thinking": String(localized: .ChatLevels.kindThinking)
        case "commentary": String(localized: .ChatLevels.kindCommentary)
        case "commands": String(localized: .ChatLevels.kindCommands)
        case "edits": String(localized: .ChatLevels.kindEdits)
        case "reads": String(localized: .ChatLevels.kindReads)
        case "workers": String(localized: .ChatLevels.kindWorkers)
        case "sent": String(localized: .ChatLevels.kindSent)
        case "arrivals": String(localized: .ChatLevels.kindArrivals)
        case "rides": String(localized: .ChatLevels.kindRides)
        case "housekeeping": String(localized: .ChatLevels.kindHousekeeping)
        case "other": String(localized: .ChatLevels.kindOther)
        default: label
        }
    }

    /// What is left of it when it's collapsed.
    var shortTitle: String? {
        switch (shortForm, id) {
        case (nil, _): nil
        case (_, "thinking"): String(localized: .ChatLevels.shortThinking)
        case (_, "commentary"): String(localized: .ChatLevels.shortLine)
        case (_, "commands"): String(localized: .ChatLevels.shortCommands)
        case (_, "sent"), (_, "arrivals"): String(localized: .ChatLevels.shortLineEach)
        case (_, "rides"): String(localized: .ChatLevels.shortRides)
        default: shortForm
        }
    }
}

extension ChatLevelsTable.Stretch {
    /// How the stretches of work are shown.
    var title: String {
        switch id {
        case "hidden": String(localized: .ChatLevels.stretchHidden)
        case "collapsed": String(localized: .ChatLevels.shortLineEach)
        case "older": String(localized: .ChatLevels.stretchOlder)
        case "open": String(localized: .ChatLevels.stretchOpen)
        default: label
        }
    }
}

extension ChatLevelsTable.Width {
    /// How wide the chat's column is.
    var title: String {
        switch id {
        case "focused": String(localized: .ChatLevels.widthFocused)
        case "comfortable": String(localized: .ChatLevels.widthComfortable)
        case "wide": String(localized: .ChatLevels.widthWide)
        default: label
        }
    }
}
