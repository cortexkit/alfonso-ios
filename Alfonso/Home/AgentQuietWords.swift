import Foundation

enum AgentQuietWords {
    enum Choice: Equatable, Sendable {
        case hour, morning, indefinite, end

        private static let morningHour = 8

        func title(for kind: AgentQuiet.Kind, name: String, locale: Locale = .current) -> String {
            switch self {
            case .hour: String(localized: .Home.setupUntilHour)
            case .morning: String(localized: .Home.setupUntilMorning(time: SentenceValues(locale: locale).time(hour: Self.morningHour, minute: 0)))
            case .indefinite: kind == .sleep ? String(localized: .Home.setupUntilWake) : String(localized: .Home.setupUntilOff)
            case .end: kind == .sleep ? String(localized: .Home.setupQuietWake(name: name)) : String(localized: .Home.setupQuietEndDnd)
            }
        }

        func change(for kind: AgentQuiet.Kind, now: Date, calendar: Calendar = .current) -> AgentQuietChange? {
            switch self {
            case .hour: .set(kind, untilMs: Self.milliseconds(now.addingTimeInterval(3600)))
            case .morning:
                calendar.nextDate(after: now, matching: DateComponents(hour: Self.morningHour, minute: 0, second: 0),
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

    static func detail(_ kind: AgentQuiet.Kind, state: AgentQuiet.State?, name: String?,
                       onPage: Bool = false, calendar: Calendar = .current, locale: Locale = .current) -> String? {
        func clock(_ epochMs: Int64) -> String {
            SentenceValues(locale: locale, calendar: calendar).time(Date(timeIntervalSince1970: Double(epochMs) / 1000))
        }
        switch state {
        case nil: return nil
        case .person(let end):
            if kind == .sleep {
                return end.map { String(localized: .Home.setupQuietAsleepUntil(time: clock($0))) } ?? String(localized: .Home.setupQuietAsleepWake)
            } else if onPage {
                return end.map { String(localized: .Home.quietBelowNameUntil(time: clock($0))) } ?? String(localized: .Home.quietBelowNameTurnOff)
            } else {
                return end.map { String(localized: .Home.setupQuietOnUntil(time: clock($0))) } ?? String(localized: .Home.setupQuietOnTurnOff)
            }
        case .agentSelf(let end): return String(localized: .Home.setupQuietByItself(name: name, time: clock(end)))
        case .fleet(let end):
            return end.map { String(localized: .Home.setupQuietAllUntil(time: clock($0))) }
                ?? String(localized: .Home.setupQuietAllOff)
        case .restart: return String(localized: .Home.quietRestart)
        }
    }

    static func refusal(_ error: any Error, kind: AgentQuiet.Kind, name: String?) -> String {
        switch error.managementCode {
        case "until_not_in_future": String(localized: .Home.setupQuietRefuseTime)
        case "person_route_required" where kind == .sleep: String(localized: .Home.setupQuietRefuseSleepPerson)
        case "person_route_required", "operator_required": String(localized: .Home.setupQuietRefusePerson)
        case "unknown_head": String(localized: .Home.setupQuietRefuseUnknown(name: name))
        case "invalid_request": String(localized: .Home.setupQuietRefuseChoice)
        case "agent_move_frozen": name.map { FonsoMoveWords.moving($0) } ?? String(localized: .Home.quietThisFonsoMoving)
        case "agent_move_released": name.map { FonsoMoveWords.moved($0) } ?? String(localized: .Home.quietThisFonsoMoved)
        case "storage_error": String(localized: .Home.setupQuietRefuseSave(name: name))
        default:
            if case let .appNotConfirmed(computer)? = error as? AgentQuietWriteProblem { UnconfirmedAppWords.sentence(computer) }
            else if (error as? AgentQuietWriteProblem) == .noHolder { String(localized: .Home.quietNotReached(name: name)) }
            else { String(localized: .Home.setupQuietRefuseOther(name: name)) }
        }
    }
}
