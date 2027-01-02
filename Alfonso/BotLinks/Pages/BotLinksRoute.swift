import Foundation
import SignedKit

struct BotLinksRoute: Hashable {
    enum Step: Hashable {
        case list, github, chat(String), connect(BotLinks.Service)

        var drawing: BotLinks.Drawing {
            switch self {
            case .list: .page
            case .github: .github
            case .chat(let id): .chat(id: id)
            case .connect(let service): .setup(service: service)
            }
        }
    }

    let fonso: String
    let step: Step
}

@MainActor
final class BotLinksVisit {
    let driver: BotLinksDriver
    let token = UUID()
    private let visits: BotLinkVisits
    private var ended = false

    init?(_ visits: BotLinkVisits, fonso: String, name: String, computer: String) {
        guard let driver = visits.visit(fonso: fonso, name: name, computer: computer, token: token) else { return nil }
        self.visits = visits
        self.driver = driver
    }

    func end() {
        guard !ended else { return }
        ended = true
        visits.leave(driver, token: token)
    }

    isolated deinit { end() }
}
