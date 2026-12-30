import Foundation
import Synchronization
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The person agrees before their words can reach an AI provider: once before
/// the phone connects to a computer, and once before its first call.
@MainActor @Suite
struct ProviderConsentTests {
    private func consent() throws -> ProviderConsent {
        ProviderConsent(settings: try #require(UserDefaults(suiteName: "provider-consent-\(UUID())")))
    }

    private func setup(_ consent: ProviderConsent?) async -> PairingFlowModel {
        let model = PairingFlowModel(enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                                     localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                                     stateStore: InMemoryPairingStateStore(), consent: consent, deviceName: "Test iPhone")
        model.continueFromWelcome()
        await model.signInContinue()
        return model
    }

    @Test func setupAsksBeforeTheFirstComputerAndOnlyUntilTheYes() async throws {
        let consent = try consent()
        let model = await setup(consent)
        #expect(model.state == .whereWordsGo)

        // "Not now" goes back, and going on from there asks again.
        model.declineWhereWordsGo()
        #expect(model.state == .signIn && !consent.isGiven(.words))
        await model.signInContinue()
        #expect(model.state == .whereWordsGo)

        model.agreeWhereWordsGo()
        #expect(model.state == .pairComputer && consent.isGiven(.words))
        #expect(!consent.hasVoiceProvider, "a call has its own question")
        #expect(await setup(consent).state == .pairComputer)
    }

    /// Every other test makes the app's first controller without it, so only this one sees whether the app itself asks.
    @Test func theAppAsksWithItsOwnSettings() throws {
        let file = TestFolders.repository.appendingPathComponent("Alfonso/Navigation/AlfonsoSceneDelegate.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        #expect(source.components(separatedBy: "RootViewController(\n").count == 2 && source.contains("consent: .current)"))
    }

    /// The demo and the fixtures hand nothing to a provider.
    @Test func setupWithoutConsentToAskForGoesOn() async {
        #expect(await setup(nil).state == .pairComputer)
    }

    @Test func theAnswerGoesWithTheAccount() throws {
        let consent = try consent()
        let questions: [ProviderConsent.Question] = [.words, .call(to: .init(route: "google"))]
        questions.forEach { consent.give($0) }
        #expect(questions.allSatisfy(consent.isGiven))
        KeptSettings.forgetTheRest(in: consent.settings)
        #expect(!questions.contains(where: consent.isGiven) && !consent.hasVoiceProvider)
    }

    /// Both answers can be reached at every text size, and nothing is cut.
    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge], [UIUserInterfaceStyle.light, .dark])
    func thePageShowsBothAnswers(category: UIContentSizeCategory, style: UIUserInterfaceStyle) throws {
        var answers: [String] = []
        let page = WhereWordsGoPage(agree: { answers.append("yes") }, notNow: { answers.append("no") })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.traitOverrides.preferredContentSizeCategory = category
        window.overrideUserInterfaceStyle = style
        window.rootViewController = page
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        #expect(page.scroll.contentSize.height <= page.scroll.bounds.height + 0.5 || category.isAccessibilityCategory)
        for title in ["Agree and continue", "Not now"] {
            let button = try #require(control(title, in: page.view), "\(title)")
            #expect(button.convert(button.bounds, to: page.scroll).maxY <= page.scroll.contentSize.height + 0.5)
            button.sendActions(for: .touchUpInside)
        }
        #expect(answers == ["yes", "no"])
        try save(window, "where-your-words-go-\(category.isAccessibilityCategory ? "largest" : "default")-\(style == .dark ? "dark" : "light")")
    }

    /// The computer says whose voice a call would use. The last one is a provider that this app has no name for.
    @Test(arguments: [("google", "Google", CallSelection.Route.gemini), ("openai-platform", "OpenAI", .gptLive), ("acme", "Acme", .gemini)])
    func theQuestionBeforeACallNamesTheOneWhoHearsIt(id: String, name: String, route: CallSelection.Route) throws {
        let call = CallSelection(decisionID: "d", model: "m", route: route, provider: .init(route: id))
        let question = ProviderConsent.callQuestion(for: call)
        #expect(question.title == "Your voice goes to \(name)")
        let parts = question.message.components(separatedBy: "\n\n")
        try #require(parts.count == 3)
        #expect(parts[0].hasPrefix("Your phone sends your voice to \(name), the provider you chose"))
        #expect(parts[1].contains("recent chat messages, work summaries, open board items and answers"))
        #expect(parts[1].hasSuffix("\(name) can receive chat and board updates during the call.") == (route == .gptLive))
        #expect(question.confirmTitle == "Agree and call" && question.cancelTitle == "Not now")
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge], [UIUserInterfaceStyle.light, .dark])
    func theWholeQuestionBeforeACallCanBeRead(category: UIContentSizeCategory, style: UIUserInterfaceStyle) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let call = CallSelection(decisionID: "d", model: "m", route: .gptLive, provider: .init(route: "openai-platform"))
        try await AppearanceProbe.withWindow(in: scene, style: style, make: { UIViewController() }) { window, page in
            window.traitOverrides.preferredContentSizeCategory = category
            page.view.backgroundColor = PaperPalette.paper
            PaperConfirmationController(ProviderConsent.callQuestion(for: call)) {}.present(from: page)
            try await readTestProgress("the question didn't come up") {
                page.presentedViewController?.viewIfLoaded?.window != nil && page.transitionCoordinator == nil
            }
            window.layoutIfNeeded()
            let cuts = UIKitComparison.truncations(in: window)
            #expect(cuts.isEmpty, "\(cuts.map(\.description))")
            try save(window, "call-goes-\(category.isAccessibilityCategory ? "largest" : "default")-\(style == .dark ? "dark" : "light")")
        }
    }

    @Test func aYesToOneProviderIsNoneToAnother() throws {
        let consent = try consent()
        #expect(!consent.hasVoiceProvider)
        consent.give(.call(to: .init(route: "openai-platform")))
        #expect(consent.hasVoiceProvider && consent.isGiven(.call(to: .init(route: "openai"))), "two kinds of account at one company")
        #expect(!consent.isGiven(.call(to: .init(route: "google"))) && !consent.isGiven(.words))
    }

    private func control(_ label: String, in view: UIView) -> UIControl? {
        if let control = view as? UIControl, control.accessibilityLabel == label { return control }
        return view.subviews.lazy.compactMap { control(label, in: $0) }.first
    }
}

@MainActor
private func save(_ window: UIWindow, _ name: String) throws {
    guard let folder = try TestRenders.folder("store-pages") else { return }
    let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
    try image.pngData()?.write(to: folder.appendingPathComponent("\(name).png"))
}

/// Telling CortexKit about words that a Fonso wrote.
@MainActor @Suite
struct WordsReportTests {
    /// Exactly the members that the service takes. It refuses any other.
    @Test func aReportHasTheServicesMembersAndNamesNobody() throws {
        let report = WordsReport(id: String(repeating: "a", count: 32), reason: .deceptive, words: "words", note: "",
                                 app: .init(version: "1.1", build: "572"))
        let sent = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? NSDictionary)
        #expect(sent == ["id": String(repeating: "a", count: 32), "reason": "deceptive", "words": "words", "note": "",
                         "model": "own model", "app": ["version": "1.1", "build": "572"]] as NSDictionary)
        #expect(WordsReport.Reason.allCases.map(\.rawValue) == ["sexual", "hate", "violence", "illegal", "deceptive", "other"])
        #expect(WordsReport.newID().wholeMatch(of: /[0-9a-f]{32}/) != nil)
    }

    @Test func longWordsAreCutBetweenLettersAtTheServicesLimit() throws {
        let family = "👩‍👩‍👧‍👦"
        let words = try #require(WordsReport.words(from: "  " + String(repeating: "a", count: 1_996) + family + "  "))
        #expect(words == String(repeating: "a", count: 1_996), "seven scalars don't fit into the last four")
        #expect(WordsReport.words(from: " \n ") == nil)
    }

    private func sheet(_ send: WordsReportSheet.Send?) throws -> WordsReportSheet {
        let sheet = try #require(WordsReportSheet(marked: "It’s level apart from one short ramp.", send: send))
        sheet.loadViewIfNeeded()
        return sheet
    }

    private func field(_ sheet: WordsReportSheet) throws -> ReviewPlainField {
        func find(_ view: UIView) -> ReviewPlainField? { view as? ReviewPlainField ?? view.subviews.lazy.compactMap(find).first }
        sheet.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        sheet.view.layoutIfNeeded()
        return try #require(find(sheet.view))
    }

    @Test func charactersThatNobodySeesStayBehind() {
        #expect(WordsReport.words(from: "\u{1B}[31mRed\u{1B}[0m\r\nnext\tline\u{0}\u{7F}") == "[31mRed[0m\nnext\tline")
        #expect(WordsReport.words(from: "\u{0} \r\n") == nil)
    }

    /// The service's own record of what it takes and what it answers.
    @Test func theRecordedAnswersReadAsTheServiceMeansThem() async throws {
        struct Recorded: Decodable {
            struct Request: Decodable { let path: String, body: String }
            struct Reply: Decodable {
                let status: Int, retryAfter: String?
                enum CodingKeys: String, CodingKey { case status, retryAfter = "retry_after" }
            }
            let name: String, request: Request, reply: Reply
        }
        let url = TestFolders.fixtures.appendingPathComponent("device-report-v1/vectors.json")
        let records = try JSONDecoder().decode([Recorded].self, from: Data(contentsOf: url))
        #expect(Set(records.map(\.reply.status)) == [204, 400, 401, 429, 503])
        func shape(_ body: Data) throws -> Set<String> {
            let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            return Set(object.keys).union(try #require(object["app"] as? [String: Any]).keys)
        }
        let whole = try #require(records.first { $0.name == "emoji-line-break-quotes" })
        let ours = WordsReport(reason: .hate, words: "words", note: "note")
        #expect(try shape(JSONEncoder().encode(ours)) == shape(Data(whole.request.body.utf8)))
        for record in records {
            let expected: String? = switch record.reply.status {
            case 204: nil
            case 429: "That’s many reports for one day. Try again tomorrow."
            default: "Couldn’t send it. Try again."
            }
            let page = try await sent(answer: record.reply.status, wait: record.reply.retryAfter).page
            #expect(page.problem == expected && page.isSent == (expected == nil), "\(record.name)")
        }
    }

    @Test func nothingIsSentWithoutAChoiceAndNothingInTheDemo() async throws {
        let sent = Box<[WordsReport]>([])
        let page = try sheet { report in await sent.change { $0.append(report) } }
        await page.sendReport()
        #expect(page.problem == "Choose what’s wrong with it first.")
        page.choose(.other)
        #expect(page.problem == nil)
        #expect(await sent.value.isEmpty)

        let demo = try sheet(nil)
        demo.choose(.other)
        await demo.sendReport()
        #expect(demo.problem == "This is a demo, so nothing is sent." && !demo.isSent)
    }

    /// The service takes one name as one report, so the same report keeps its
    /// name when it's sent again, and a changed one gets a new name.
    @Test func aSecondTryIsTheSameReportUntilItChanges() async throws {
        let sent = Box<[WordsReport]>([])
        let page = try sheet { report in
            await sent.change { $0.append(report) }
            if await sent.value.count < 4 { throw WordsReportProblem.notSent }
        }
        page.choose(.hate)
        await page.sendReport()
        #expect(page.problem == "Couldn’t send it. Try again." && !page.isSent)
        await page.sendReport()
        page.choose(.violence)
        await page.sendReport()
        try field(page).text = "More."
        await page.sendReport()
        #expect(page.isSent && page.problem == nil)
        let reports = await sent.value
        #expect(reports[0] == reports[1])
        #expect(Set(reports.map(\.id)).count == 3)
        #expect(reports[3].note == "More." && reports[3].reason == .violence)
        // Pressed once more, it's done.
        await page.sendReport()
        #expect(await sent.value.count == 4)
    }

    @Test(arguments: [(429, "40000", "That’s many reports for one day. Try again tomorrow."), (429, "600", "That’s many reports for one day. Try again later."),
                      (503, "60", "Couldn’t send it. Try again."), (401, nil, "Couldn’t send it. Try again."), (204, nil, nil)] as [(Int, String?, String?)])
    func theServicesAnswersBecomeSentences(status: Int, wait: String?, sentence: String?) async throws {
        let (page, request) = try await sent(answer: status, wait: wait)
        #expect(page.problem == sentence && page.isSent == (sentence == nil))
        #expect(request.url?.path() == "/v1/device/report" && request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer device")
    }

    /// Presses Send once, and lets the service answer like this.
    private func sent(answer status: Int, wait: String?) async throws -> (page: WordsReportSheet, request: URLRequest) {
        let host = "report-\(UUID().uuidString.lowercased()).invalid"
        ReportService.answers.withLock { $0[host] = (status, wait) }
        var client = AccountClient()
        client.rendezvousBaseURL = try #require(URL(string: "https://\(host)"))
        client.session = ReportService.session()
        client.installedDeviceBearer = { "device" }
        client.deletionGate = AccountDeletionGate(defaults: try #require(UserDefaults(suiteName: "report-\(UUID())")))
        let page = try sheet { [client] in try await client.report($0) }
        page.choose(.sexual)
        await page.sendReport()
        return (page, try #require(ReportService.requests.withLock { $0[host] }))
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func theSheetIsDrawn(style: UIUserInterfaceStyle) async throws {
        let page = try sheet { _ in }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.overrideUserInterfaceStyle = style
        window.rootViewController = page
        window.isHidden = false
        defer { window.isHidden = true }
        page.choose(.deceptive)
        window.layoutIfNeeded()
        let name = style == .dark ? "dark" : "light"
        try save(window, "report-\(name)")
        await page.sendReport()
        window.layoutIfNeeded()
        try save(window, "report-thanks-\(name)")
    }
}

private actor Box<Value: Sendable> {
    private(set) var value: Value
    init(_ value: Value) { self.value = value }
    func change(_ body: @Sendable (inout Value) -> Void) { body(&value) }
}

private final class ReportService: URLProtocol, @unchecked Sendable {
    static let answers = Mutex<[String: (status: Int, wait: String?)]>([:])
    static let requests = Mutex<[String: URLRequest]>([:])

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReportService.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let host = url.host(), let answer = Self.answers.withLock({ $0[host] }),
              let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil,
                                             headerFields: answer.wait.map { ["Retry-After": $0] }) else { return }
        Self.requests.withLock { $0[host] = request }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
