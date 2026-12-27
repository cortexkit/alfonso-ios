import Foundation

extension RoomVerifiedWords {
    var askID: String? {
        let id: String
        switch self {
        case let .ask(ask): id = ask.askID
        case let .clarification(clarification): id = clarification.askID
        case .userMessage: return nil
        }
        return id.isEmpty ? nil : id
    }

    /// `personName` is nil for a reader whose name isn't known, whom the line calls "You".
    func attribution(personName: String?) -> String {
        switch self {
        case let .ask(ask):
            switch ask.channel {
            case "phone": return String(localized: .Rooms.verifiedAnsweredPhone(person: personName))
            case "desktop_app": return String(localized: .Rooms.verifiedAnsweredDesktop(person: personName))
            case "apps": return String(localized: .Rooms.verifiedAnsweredApp(person: personName))
            default: return String(localized: .Rooms.verifiedAnswered(person: personName))
            }
        case let .clarification(clarification):
            switch clarification.channel {
            case "phone": return String(localized: .Rooms.verifiedClarifiedPhone(person: personName))
            case "desktop_app": return String(localized: .Rooms.verifiedClarifiedDesktop(person: personName))
            case "apps": return String(localized: .Rooms.verifiedClarifiedApp(person: personName))
            default: return String(localized: .Rooms.verifiedClarified(person: personName))
            }
        case .userMessage:
            return String(localized: .Rooms.verifiedWrote(person: personName))
        }
    }

    func accessibilityLabel(personName: String?) -> String {
        let heading = attribution(personName: personName)
        switch self {
        case let .ask(ask):
            let separator = ask.answer.last.map { ".!?".contains($0) } == true ? " " : ". "
            return "\(heading): \(ask.answer)\(separator)" + String(localized: .Rooms.verifiedQuestion(question: ask.question))
        case let .clarification(clarification):
            let separator = clarification.text.last.map { ".!?".contains($0) } == true ? " " : ". "
            return "\(heading): \(clarification.text)\(separator)" + String(localized: .Rooms.verifiedQuestion(question: clarification.question))
        case let .userMessage(message): return "\(heading): \(message.text)"
        }
    }
}
