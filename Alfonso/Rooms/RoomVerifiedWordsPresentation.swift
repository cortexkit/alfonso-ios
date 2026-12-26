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

    func attribution(personName: String) -> String {
        switch self {
        case let .ask(ask):
            return "\(personName) answered\(Self.channelSuffix(ask.channel))"
        case let .clarification(clarification):
            return "\(personName) clarified\(Self.channelSuffix(clarification.channel))"
        case .userMessage:
            return "\(personName) wrote"
        }
    }

    private static func channelSuffix(_ channel: String?) -> String {
        switch channel {
        case "phone": return " on the phone"
        case "desktop_app": return " on the desktop app"
        case "apps": return " in the app"
        default: return ""
        }
    }

    func accessibilityLabel(personName: String) -> String {
        let heading = attribution(personName: personName)
        switch self {
        case let .ask(ask):
            let separator = ask.answer.last.map { ".!?".contains($0) } == true ? " " : ". "
            return "\(heading): \(ask.answer)\(separator)Question: \(ask.question)"
        case let .clarification(clarification):
            let separator = clarification.text.last.map { ".!?".contains($0) } == true ? " " : ". "
            return "\(heading): \(clarification.text)\(separator)Question: \(clarification.question)"
        case let .userMessage(message): return "\(heading): \(message.text)"
        }
    }
}
