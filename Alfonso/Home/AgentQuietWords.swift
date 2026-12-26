import Foundation

enum AgentQuietWords {
    enum Choice: Equatable, Sendable {
        case hour, morning, indefinite, end

        func title(for kind: AgentQuiet.Kind, name: String) -> String {
            switch self {
            case .hour: "For 1 hour"
            case .morning: "Until 08:00"
            case .indefinite: kind == .sleep ? "Until I wake it" : "Until I turn it off"
            case .end: kind == .sleep ? "Wake \(name)" : "Turn off Do not disturb"
            }
        }

        func change(for kind: AgentQuiet.Kind, now: Date, calendar: Calendar = .current) -> AgentQuietChange? {
            switch self {
            case .hour: .set(kind, untilMs: Self.milliseconds(now.addingTimeInterval(3600)))
            case .morning:
                calendar.nextDate(after: now, matching: DateComponents(hour: 8, minute: 0, second: 0),
                                  matchingPolicy: .nextTime).map { .set(kind, untilMs: Self.milliseconds($0)) }
            case .indefinite: .set(kind, untilMs: nil)
            case .end: .end(kind)
            }
        }

        private static func milliseconds(_ date: Date) -> Int64 {
            Int64(date.timeIntervalSince1970 * 1000)
        }
    }

    static func choices(state: AgentQuiet.State?) -> [Choice] {
        [.hour, .morning, .indefinite] + (state?.canEnd == true ? [.end] : [])
    }

    static func detail(_ kind: AgentQuiet.Kind, state: AgentQuiet.State?, name: String,
                       onPage: Bool = false, calendar: Calendar = .current) -> String? {
        switch state {
        case nil: return nil
        case .person(let end):
            if kind == .sleep {
                return end.map { "Asleep until \(clock($0, calendar: calendar))" } ?? "Asleep until you wake it"
            } else {
                let prefix = onPage ? "Do not disturb" : "On"
                return end.map { "\(prefix) until \(clock($0, calendar: calendar))" } ?? "\(prefix) until you turn it off"
            }
        case .agentSelf(let end): return "\(name) quieted itself until \(clock(end, calendar: calendar))."
        case .fleet(let end):
            return end.map { "All Fonsos are quiet until \(clock($0, calendar: calendar))." }
                ?? "All Fonsos are quiet until Do not disturb is turned off."
        case .restart: return "Asleep until the computer restarts"
        }
    }

    static func refusal(_ error: any Error, kind: AgentQuiet.Kind, name: String) -> String {
        switch error.managementCode {
        case "until_not_in_future": "Choose a time that hasn't passed yet."
        case "person_route_required" where kind == .sleep: "Only a person's controls can change Sleep."
        case "person_route_required", "operator_required": "This phone doesn't have permission to change this."
        case "unknown_head": "The computer couldn't find \(name)."
        case "invalid_request": "The computer couldn't use this choice."
        case "agent_move_frozen": FonsoMoveWords.moving(name)
        case "agent_move_released": FonsoMoveWords.moved(name)
        case "storage_error": "The computer couldn't save the change for \(name)."
        default:
            if case let .appNotConfirmed(computer)? = error as? AgentQuietWriteProblem { UnconfirmedAppWords.sentence(computer) }
            else if (error as? AgentQuietWriteProblem) == .noHolder { "The phone couldn't reach the computer that runs \(name)." }
            else { "The phone couldn't confirm the change for \(name)." }
        }
    }

    private static func clock(_ epochMs: Int64, calendar: Calendar) -> String {
        let time = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: Double(epochMs) / 1000))
        return String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
    }
}
