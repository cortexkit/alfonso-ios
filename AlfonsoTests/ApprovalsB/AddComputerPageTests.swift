import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// The page for adding a computer, drawn with the real shared rules.
@MainActor @Suite(.serialized) struct AddComputerPageTests {
    @Test(arguments: [("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("dark", .dark, .large),
                      ("largest", .light, .accessibilityExtraExtraExtraLarge)])
    func everyStateFitsAndSaysWhatTheRulesSay(_ looks: String, _ style: UIUserInterfaceStyle, _ category: UIContentSizeCategory) async throws {
        let folder = try TestRenders.folder("add-computer")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func look(at name: String, _ rig: AddComputerRig, _ driver: AddComputerDriver) throws {
            let page = AddComputerPage(driver: driver, makesCamera: false) { _ in }
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 812)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            window.rootViewController = page
            window.isHidden = false
            defer { window.isHidden = true }
            window.layoutIfNeeded()
            if let folder { try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: "\(name)-\(looks)") }
            let texts = UIKitComparison.visibleTexts(in: window)
            #expect(texts.contains(driver.title), "\(name): \(texts)")
            let cut = UIKitComparison.truncations(in: window)
            #expect(cut.isEmpty, "\(name): \(cut.map(\.text))")
        }

        let first = AddComputerRig(), start = try first.driver()
        try look(at: "1-scan", first, start)
        start.press(start.page.main)
        try look(at: "2-digits", first, start)

        let near = AddComputerRig(), question = try await near.asked()
        try look(at: "3-question", near, question)
        question.press(question.page.main)
        try #require(await WatchTestSupport.eventually { near.service.asked.contains("statement") })
        try look(at: "4-added", near, question)

        let away = AddComputerRig()
        away.service.isElsewhere("Frankfurt am Main", "DE")
        try look(at: "5-another-network", away, try await away.asked())

        let locked = AddComputerRig(), noPasscode = try await locked.asked()
        locked.hasPasscode = false
        noPasscode.press(noPasscode.page.main)
        try #require(await WatchTestSupport.eventually { noPasscode.page.note != nil })
        try look(at: "6-no-passcode", locked, noPasscode)
    }

    /// Somebody who has copied a pairing code puts it into the only field there is.
    @Test func aPastedPairingCodeGoesToItsOwnScanner() throws {
        let code = QRSample.text()
        let driver = try AddComputerRig().driver()
        var exits: [AddComputerDriver.Exit] = []
        let page = AddComputerPage(driver: driver, makesCamera: false) { exits.append($0) }
        page.loadViewIfNeeded()
        if driver.page.field != .digits { driver.press(driver.page.main) }
        page.refresh()
        let digits = try #require(Self.field(in: page.view))
        let pasted = " \(code)\n"
        for (text, goesOn) in [("4711", false), (pasted, true)] {
            digits.text = text
            digits.sendActions(for: .editingChanged)
            #expect(driver.typed(text)?.canContinue == goesOn)
        }
        // The field has one line, so it keeps a space for the line break.
        #expect(digits.text?.trimmingCharacters(in: .whitespacesAndNewlines) == code && exits.isEmpty)
        driver.hear(.typed(text: pasted))
        #expect(exits == [.olderCode(code)])
    }

    private static func field(in view: UIView) -> UITextField? { view as? UITextField ?? view.subviews.lazy.compactMap(field).first }

    /// The keyboard comes with the page, before anything else changes on it.
    @Test func theButtonsStandAboveTheKeyboardFromTheStart() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let rig = AddComputerRig(), driver = try rig.driver(), page = AddComputerPage(driver: driver, makesCamera: false) { _ in }
        if driver.page.field != .digits { driver.press(driver.page.main) }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let digits = try #require(Self.field(in: page.view))
        // A test machine may have a hardware keyboard, and then iOS shows only an input view of the field's own.
        digits.resignFirstResponder()
        digits.inputView = UIInputView(frame: CGRect(x: 0, y: 0, width: 0, height: 300), inputViewStyle: .keyboard)
        try #require(digits.becomeFirstResponder())
        try #require(await WatchTestSupport.eventually { page.view.keyboardLayoutGuide.layoutFrame.height >= 300 })
        let top = page.view.convert(page.view.keyboardLayoutGuide.layoutFrame, to: nil).minY
        try #require(await WatchTestSupport.eventually {
            let buttons = UIKitComparison.accessibility(in: window).filter { ["Continue", "Cancel"].contains($0.label) }.compactMap(\.frame)
            return buttons.count == 2 && buttons.allSatisfy { $0.maxY <= top }
        })
        // Another test's page would stand above this keyboard as long as it's on its way down.
        var isGone = false
        let gone = NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { isGone = true }
        }
        defer { NotificationCenter.default.removeObserver(gone) }
        digits.resignFirstResponder()
        try #require(await WatchTestSupport.eventually { isGone })
    }

    /// The person's finger is on its way to a button when the words change.
    @Test func nothingMovesFromTheQuestionToTheEnd() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let rig = AddComputerRig(), driver = try await rig.asked(), page = AddComputerPage(driver: driver, makesCamera: false) { _ in }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 812)
        window.rootViewController = page
        window.isHidden = false
        defer { window.isHidden = true }
        func places() -> [CGFloat] {
            window.layoutIfNeeded()
            let found = UIKitComparison.accessibility(in: window)
            let row = found.first { $0.label?.hasPrefix("Den") == true }?.frame?.minY
            let buttons = found.filter { $0.traits & UIAccessibilityTraits.button.rawValue != 0 }.compactMap { $0.frame?.minY }
            return [row].compactMap { $0 } + buttons
        }
        let question = places()
        #expect(question.count == 3)
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.title == "“Juniper studio” is added" })
        #expect(places() == question)
    }
}
