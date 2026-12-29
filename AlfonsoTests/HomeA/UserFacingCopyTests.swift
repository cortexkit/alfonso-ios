import Foundation
import Testing
@testable import AlfonsoTestSupport

/// The computer this app pairs with may run Linux or Windows as well as macOS,
/// so nothing the app shows may call it a Mac.
/// The app also runs on iPad and has an Android counterpart, so nothing it
/// shows may call the user's phone an iPhone.
///
/// What a reader sees is assembled from string literals spread across the app:
/// notices, refusal sentences, the error humanizers, screen copy. No single
/// function returns all of them, so this reads the source instead, the way
/// `NavigationRegistrationTests` does. Only the contents of string literals are
/// checked; comments and code are skipped, so a type, property or comment that
/// says Mac does not trip it.
struct UserFacingCopyTests {
    /// Alfonso is the app. Check phrases that name a partner rather than bare
    /// words: resource paths, wire keys and third-party products keep their names.
    @Test func theAppAndItsPartnersHaveDistinctNames() throws {
        let partner = try NSRegularExpression(
            pattern: #"\b(?:Alfonsos|ALFONSOS|(?i:(?:an|any|another|your|every|this|no) (?:Alfonso(?! app\b)|agents?)|an Fonso|(?:off|allowed) for Fonso))\b"#)
        func outdated(_ text: String) -> Bool {
            partner.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        #expect(outdated("Hire an Alfonso"))
        #expect(outdated("All Alfonsos"))
        #expect(outdated("Your agents"))
        #expect(outdated("Microphone access is off for Fonso."))
        #expect(!outdated("Microphone access is off for Alfonso."))
        #expect(!outdated("Open Alfonso and choose a Fonso."))
        #expect(outdated("No Alfonso is free.") && !outdated("No Alfonso app on Studio?"))
        #expect(!outdated("agent.configuration"))
        var offenders: [String] = []
        for file in try UserFacingCopyTestsHelpers.sourceFiles(includingShareExtension: true) {
            for literal in try Self.copyLiterals(in: file) where outdated(literal.text) {
                offenders.append("\(file.lastPathComponent):\(literal.line) \(literal.text)")
            }
        }
        for target in ["Alfonso", "AlfonsoShare", "AlfonsoNotificationService"] {
            let file = UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent("\(target)/Info.plist")
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
            let values = try #require(plist as? [String: Any])
            for (key, text) in values where key.hasSuffix("UsageDescription") && outdated(text as? String ?? "") {
                offenders.append("\(target): \(key)")
            }
        }
        #expect(offenders.isEmpty, "Use Fonso for a partner and Alfonso for the app: \(offenders)")
    }

    /// No string literal in the app or its notification extension says Mac or
    /// macOS, except an explicitly declared device platform. Product names
    /// such as "MacBook" are not matched.
    @Test func noAppStringCallsTheComputerAMac() throws {
        var offenders: [String] = []
        for file in try UserFacingCopyTestsHelpers.sourceFiles() {
            for literal in try Self.copyLiterals(in: file) where Self.saysMac(literal.text) {
                // A device's declared platform is a fact, not a name for every computer.
                if file == UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent("Alfonso/DeviceApproval/DeviceApprovalCards.swift"),
                   literal.text == "macOS" { continue }
                // A catalog package's declared platforms are a fact about that
                // package, not a name for the person's computer.
                if file == UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent("Alfonso/Catalog/CatalogPackageContent.swift"),
                   literal.text == "macOS" { continue }
                offenders.append("\(file.lastPathComponent):\(literal.line) \"\(literal.text)\"")
            }
        }

        #expect(offenders.isEmpty, """
            these strings call the user's computer a Mac, but it may run Linux or \
            Windows; use its name or "the computer" instead: \(offenders.joined(separator: "; "))
            """)
    }

    /// No string literal in the app, share extension or notification extension
    /// assumes that the user's phone is an iPhone.
    @Test func noAppStringCallsThePhoneAnIPhone() throws {
        var offenders: [String] = []
        for file in try UserFacingCopyTestsHelpers.sourceFiles(includingShareExtension: true) {
            for literal in try Self.copyLiterals(in: file) where Self.saysIPhone(literal.text) {
                offenders.append("\(file.lastPathComponent):\(literal.line) \"\(literal.text)\"")
            }
        }

        #expect(offenders.isEmpty, """
            these strings assume the user's phone is an iPhone, but the app also runs on iPad \
            and has an Android counterpart; say "the phone" or "this phone" instead: \
            \(offenders.joined(separator: "; "))
            """)
    }

    /// An agent keeps one conversation for its whole life, wherever it runs,
    /// so the details page and the pull that opens it never call it a
    /// session. Their text is scanned rather than the whole app, because
    /// "session" is also the name of a field the app sends to computers, and
    /// of parameters elsewhere in the code.
    @Test func theChatDetailsPageNeverSaysSession() throws {
        let files = [
            "Alfonso/SessionDiagnostics/DetailsScreen.swift",
            "Alfonso/Chat/TranscriptTimeReveal.swift",
        ]
        var offenders: [String] = []
        for path in files {
            for literal in try Self.copyLiterals(in: UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent(path))
            where literal.text.localizedCaseInsensitiveContains("session") {
                offenders.append("\(path):\(literal.line) \"\(literal.text)\"")
            }
        }
        #expect(offenders.isEmpty, "Call it the chat, not a session: \(offenders.joined(separator: "; "))")
    }

    /// A number written with the region's rules, as Foundation does without being told otherwise, reads "1,8 of 3 left" in an English
    /// sentence on an iPhone set to Germany. `SentenceValues` writes the numbers of a sentence.
    @Test func numbersInSentencesFollowTheSentencesLanguage() throws {
        let plain = /\.formatted\(\)|\.formatted\(\.(number|percent|currency|byteCount)/
        var offenders: [String] = []
        for file in try UserFacingCopyTestsHelpers.sourceFiles() where file.lastPathComponent != "SentenceValues.swift" {
            for (line, text) in try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where text.contains(plain) && !text.contains(".numbers") && !text.contains("en_US") {
                offenders.append("\(file.lastPathComponent):\(line + 1)")
            }
        }
        #expect(offenders.isEmpty, "Write it with SentenceValues: \(offenders.joined(separator: ", "))")
    }

    /// Screens whose failure line once had a Details control that revealed the
    /// wire code, each with a sentence the scan must find to prove it read the
    /// file. The sentence above the old control already says what happened and
    /// what to do, and support reads codes in the Diagnostics log instead.
    static let screensWithoutCodeDetails: [(path: String, anchor: String)] = [
        ("Alfonso/Connections/Pages/ConnectionPageCopy.swift", "Refresh"),
        ("Alfonso/Connections/Pages/ConnectionRuleSheet.swift", "Choose who this rule is for."),
        ("Alfonso/Configuration/ConfigurationPage.swift", "Saving…"),
        ("Alfonso/SessionDiagnostics/DetailsTabRows.swift", "Try again"),
        ("Alfonso/Pairing/PairingSignInView.swift", "Retry notification setup"),
        ("Alfonso/Enrollment/JoiningApprovalScreen.swift", "Waiting for approval"),
        ("Alfonso/Asks/AskDetailContent.swift", "If you don't answer"),
        ("Alfonso/Asks/AskAttachmentChrome.swift", "Try again"),
        ("Alfonso/Presence/OperatorPresenceSheet.swift", "Close without answering"),
        ("Alfonso/Elicitations/RecoveryPasskeyPhoneCardView.swift", "Couldn't make the file"),
        ("Alfonso/Catalog/CatalogProjectSheet.swift", "The computer refused this change."),
    ]

    /// A string literal that titles or identifies a Details control.
    static func namesDetailsControl(_ text: String) -> Bool {
        text == "Details" || text.hasSuffix("-details")
    }

    /// No phone screen shows a raw wire code, not even folded under Details.
    /// In these files a Details control only ever revealed a code, so any
    /// Details title or identifier in them brings one back.
    @Test func failureScreensOfferNoDetailsControl() throws {
        var offenders: [String] = []
        for (path, anchor) in Self.screensWithoutCodeDetails {
            let file = UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent(path)
            #expect(FileManager.default.fileExists(atPath: file.path), "\(path) is missing, so it was not scanned")
            let literals = try Self.copyLiterals(in: file)
            #expect(literals.contains { $0.text == anchor }, "the scan did not read \(path): \"\(anchor)\" not found")
            for literal in literals where Self.namesDetailsControl(literal.text) {
                offenders.append("\(path):\(literal.line) \"\(literal.text)\"")
            }
        }
        #expect(offenders.isEmpty, """
            these screens offer a Details control again, which shows the reader a raw code; \
            the sentence above it is enough: \(offenders.joined(separator: "; "))
            """)
    }

@Test func theScanCatchesAPlantedDetailsControl() {
        let planted = #"if let code { boxes.append(link("Details", id: "\(id)-details") { show(code) }) }"#
        #expect(UserFacingCopyTestsHelpers.stringLiterals(in: planted).filter { Self.namesDetailsControl($0.text) }.count == 2)
        let comment = "// The Details row was removed.\nlet title = \"Retry\""
        #expect(!UserFacingCopyTestsHelpers.stringLiterals(in: comment).contains { Self.namesDetailsControl($0.text) })
    }

    /// A paired computer may be shared, hosted in the cloud, or one of several.
    /// Name it when possible; otherwise call it "the computer".
    @Test func noAppStringSaysYourComputer() throws {
        var offenders: [String] = []
        var exemptionsFound: Set<Int> = []
        let root = UserFacingCopyTestsHelpers.repositoryRoot.path + "/"
        for file in try UserFacingCopyTestsHelpers.sourceFiles() {
            let path = String(file.path.dropFirst(root.count))
            for literal in try Self.copyLiterals(in: file) where Self.saysYourComputer(literal.text) {
                if let index = Self.everyComputerCopy.firstIndex(where: { $0.path == path && $0.text == literal.text }) {
                    exemptionsFound.insert(index)
                    continue
                }
                offenders.append("\(path):\(literal.line) \"\(literal.text)\"")
            }
        }
        // Each exemption must still be where it was approved, word for word,
        // so it can never cover a different literal.
        for (index, exemption) in Self.everyComputerCopy.enumerated() {
            #expect(exemptionsFound.contains(index), "The approved words for every computer moved or changed: \(exemption)")
        }
        let plist = try String(
            contentsOf: UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent("Alfonso/Info.plist"), encoding: .utf8)
        for (index, line) in plist.split(separator: "\n").enumerated()
        where Self.saysYourComputer(String(line)) {
            offenders.append("Alfonso/Info.plist:\(index + 1) \(line)")
        }
        #expect(offenders.isEmpty, "Name the paired computer or say 'the computer': \(offenders.joined(separator: "; "))")
    }

    /// The only literals allowed to say "your computers": the confirmation
    /// title for deleting a secret synced to every computer, the notice for a
    /// synced name whose computers hold different values, the Secrets intro
    /// for a vault that keeps secrets on every computer, permissions that
    /// count on every computer without naming one, sharing a key or a secret
    /// that one computer has kept for itself, and moving a Fonso from one of
    /// them to another. The desktop app words these the same way. The plural names every computer at once, so no single
    /// computer is being called "yours", which is what the scan exists to stop.
    static let everyComputerCopy: [(path: String, text: String)] = [
        // Where words and voices go, asked before the first computer is paired and before the first call.
        (path: "Alfonso/Consent/ProviderConsent.swift",
         text: "CortexKit doesn’t hear the call. What is said comes back to your computer as text."),
        (path: "Alfonso/Consent/ProviderConsent.swift",
         text: "While a call lasts, this phone sends your voice straight to the provider of the voice that you’ve set on your computer. With the camera on, its picture goes there, too."),
        (path: "Alfonso/Consent/WhereWordsGoPage.swift",
         text: "To your computers"),
        (path: "Alfonso/Consent/WhereWordsGoPage.swift",
         text: "To answer you, a Fonso, an AI agent on your computer, sends what it needs to its provider, for example Anthropic, OpenAI or Google: what you write, and what it reads on your computer for the task."),
        (path: "Alfonso/Secrets/SecretsScreen.swift", text: "Delete %(name)@ on all your computers?"),
        (path: "Alfonso/Secrets/SecretsViewModel.swift",
         text: "Your computers hold different versions of %(name)@, so nothing was deleted. Choose the one to keep on a computer first."),
        (path: "Alfonso/Secrets/SecretPresentation.swift",
         text: "Secrets are API keys, website logins and sudo passwords your Fonsos can use without ever seeing them. They're on all your computers, and a Fonso needs your approval before it can use one."),
        (path: "Alfonso/Configuration/ConfigurationWords.swift", text: "On all your computers"),
        (path: "Alfonso/Configuration/ConfigurationWords.swift", text: "Turns off on all your computers"),
        (path: "Alfonso/Permissions/Signing/PermissionSigningSheet.swift", text: "On all your computers"),
        (path: "Alfonso/Permissions/Signing/PermissionSigningWords.swift", text: "This “no” goes away on all your computers."),
        (path: "Alfonso/Home/ComputerMoveWords.swift", text: "Reading your computers…"),
        (path: "Alfonso/Home/ComputerMoveWords.swift", text: "%(computer)@ isn’t one of your computers any more."),
        (path: "Alfonso/Home/ComputerMoveWords.swift", text: "The other computer isn’t one of your computers any more."),
        (path: "Alfonso/Home/ComputerMoveWords.swift",
         text: "Your computers aren’t connected to each other yet. Try again in a moment."),
        (path: "Alfonso/Home/ComputerMoveWords.swift", text: "Sharing between your computers is off, so %(name)@ can’t move."),
        (path: "Alfonso/SignIns/SignInsWords.swift", text: "Share with all your computers"),
        (path: "Alfonso/SignIns/SignInsWords.swift",
         text: "Sharing between your computers is off on %(computer)@, so this stays there."),
    ]

@Test func theScanCatchesPossessiveComputerCopy() {
        let planted = #"""
            // your computer is only a comment.
            let yourComputer = computer
            let plain = "Your computer is offline."
            let plural = #"Choose YOUR COMPUTERS"#
            let interpolated = "Sent to \(label("your computer"))"
            let multi = """
                Reconnect to your computers.
                """
            let named = "Connect to home-server."
            let generic = "Connect to the computer."
            """#
        let flagged = UserFacingCopyTestsHelpers.stringLiterals(in: planted).filter { Self.saysYourComputer($0.text) }
        #expect(flagged.map(\.line) == [3, 4, 5, 6])
        #expect(!Self.saysYourComputer("your computerized assistant"))
    }

    /// The permission prompts iOS shows on the app's behalf, such as the Local
    /// Network and camera prompts, do not say Mac either. Both the spec they are
    /// generated from and the generated Info.plist are read, so a regeneration
    /// cannot bring the old wording back.
    @Test func noPermissionPromptCallsTheComputerAMac() throws {
        let plistData = try Data(contentsOf: UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent("Alfonso/Info.plist"))
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        let descriptions = plist.filter { $0.key.hasSuffix("UsageDescription") }
        #expect(descriptions.count >= 2, "expected the camera and Local Network usage descriptions")
        for (key, value) in descriptions {
            let text = try #require(value as? String, "\(key) is not a string")
            #expect(!Self.saysMac(text), "Info.plist \(key) says Mac: \(text)")
        }

        let spec = try String(
            contentsOf: UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        let specDescriptions = spec.split(separator: "\n").filter { $0.contains("UsageDescription:") }
        #expect(specDescriptions.count >= 2, "expected the usage descriptions in project.yml")
        for line in specDescriptions {
            #expect(!Self.saysMac(String(line)), "project.yml says Mac: \(line)")
            #expect(!Self.saysYourComputer(String(line)), "project.yml must name the computer or say 'the computer': \(line)")
        }
    }

    /// The system permission prompts come from the same usage descriptions on
    /// every phone and tablet, so they must not name only one phone model.
    @Test func noPermissionPromptCallsThePhoneAnIPhone() throws {
        let plistData = try Data(contentsOf: UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent("Alfonso/Info.plist"))
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        let descriptions = plist.filter { $0.key.hasSuffix("UsageDescription") }
        #expect(descriptions.count >= 2, "expected the camera and Local Network usage descriptions")
        for (key, value) in descriptions {
            let text = try #require(value as? String, "\(key) is not a string")
            #expect(!Self.saysIPhone(text), "Info.plist \(key) says iPhone: \(text)")
        }

        let spec = try String(
            contentsOf: UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        let specDescriptions = spec.split(separator: "\n").filter { $0.contains("UsageDescription:") }
        #expect(specDescriptions.count >= 2, "expected the usage descriptions in project.yml")
        for line in specDescriptions {
            #expect(!Self.saysIPhone(String(line)), "project.yml says iPhone: \(line)")
        }
    }

    /// The scanner finds a planted Mac string in every literal form Swift has,
    /// including one inside an interpolation, and ignores comments, identifiers
    /// and product names.
    @Test func theScanCatchesAPlantedMacStringAndIgnoresCodeAndComments() {
        let planted = #"""
            // The Mac answers here.
            /* A comment about the Mac, /* nested */ still a comment. */
            /// Doc comment naming the Mac.
            let macKey = MacAddress.shared
            let fine = "Could not reach the computer."
            let plain = "Could not reach your Mac."
            let interpolated = "Sent to \(label("Mac")) just now"
            let escaped = "She said \"Mac\" twice"
            let raw = #"Your "Mac" is asleep"#
            let multi = """
                Pair with your Mac
                """
            let product = "MacBook"
            let url = "https://example.com" // trailing comment about the Mac
            """#

        let literals = UserFacingCopyTestsHelpers.stringLiterals(in: planted)
        let flagged = literals.filter { Self.saysMac($0.text) }

        #expect(flagged.map(\.line) == [6, 7, 8, 9, 10])
        #expect(flagged.contains { $0.text == "Could not reach your Mac." })
        #expect(flagged.contains { $0.text == "Mac" }, "the literal inside an interpolation was missed")
        #expect(flagged.contains { $0.text == #"Your "Mac" is asleep"# })
        #expect(flagged.contains { $0.text.contains("Pair with your Mac") })
        // The outer literal of the interpolation keeps only its own words.
        #expect(literals.contains { $0.text == #"Sent to \(…) just now"# })
        #expect(literals.contains { $0.text == "Could not reach the computer." })
        #expect(literals.contains { $0.text == "MacBook" })
        #expect(literals.contains { $0.text == "https://example.com" })
        #expect(literals.count == 9)
    }

@Test func theScanCatchesAPlantedIPhoneStringAndIgnoresCodeAndComments() {
        let planted = #"""
            // A comment about the iPhone.
            let iPhoneModel = phone
            let fine = "Unlock this phone."
            let plain = "Unlock the iPhone."
            let plural = #"Unlock the iPhones"#
            let interpolated = "Sent to \(label("iPhone"))"
            """#

        let flagged = UserFacingCopyTestsHelpers.stringLiterals(in: planted).filter { Self.saysIPhone($0.text) }
        #expect(flagged.map(\.line) == [4, 5, 6])
        #expect(!Self.saysIPhone("this phone"))
    }

    /// The scan must actually read the app's notices. A path that resolves to
    /// nothing, or a scanner that drops literals, would let the check above pass
    /// forever without looking at a single sentence.
    @Test func theScanReachesTheAppsNotices() throws {
        let files = try UserFacingCopyTestsHelpers.sourceFiles()
        #expect(files.count > 20, "expected the app's sources, found \(files.count) files")

        let names = Set(files.map(\.lastPathComponent))
        #expect(names.contains("NotificationService.swift"), "the notification extension is not scanned")

        func literals(in name: String) throws -> [String] {
            let file = try #require(files.first { $0.lastPathComponent == name }, "\(name) is not scanned")
            return try Self.copyLiterals(in: file).map(\.text)
        }
        #expect(try literals(in: "SendProblem.swift")
            .contains("Your phone is offline. The message sends when you're back online."))
        #expect(try literals(in: "ElicitationCardPresentation.swift")
            .contains("This request is unavailable."))
        #expect(try literals(in: "ConnectionWording.swift")
            .contains("%(computer)@ is still starting up."))
    }

    static func saysMac(_ text: String) -> Bool {
        text.range(of: #"\b(Macs?|macOS)\b"#, options: .regularExpression) != nil
    }

    static func saysIPhone(_ text: String) -> Bool {
        text.range(of: #"\biPhones?\b"#, options: .regularExpression) != nil
    }

    static func saysYourComputer(_ text: String) -> Bool {
        text.range(of: #"\byour\s+computers?\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Read English from the catalog symbols that the file uses, not from all
    /// the area’s keys. Words from another screen must not satisfy this file’s copy checks.
    static func copyLiterals(in file: URL) throws -> [UserFacingCopyTestsHelpers.Literal] {
        try UserFacingCopyTestsHelpers.stringLiterals(in: String(contentsOf: file, encoding: .utf8)) + UserFacingCopyTestsHelpers.catalogLiterals(in: file)
    }
}
