import Foundation
import Testing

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
        for file in try Self.sourceFiles(includingShareExtension: true) {
            for literal in try Self.copyLiterals(in: file) where outdated(literal.text) {
                offenders.append("\(file.lastPathComponent):\(literal.line) \(literal.text)")
            }
        }
        for target in ["Alfonso", "AlfonsoShare", "AlfonsoNotificationService"] {
            let file = Self.repositoryRoot.appendingPathComponent("\(target)/Info.plist")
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
        for file in try Self.sourceFiles() {
            for literal in try Self.copyLiterals(in: file) where Self.saysMac(literal.text) {
                // A device's declared platform is a fact, not a name for every computer.
                if file == Self.repositoryRoot.appendingPathComponent("Alfonso/DeviceApproval/DeviceApprovalCards.swift"),
                   literal.text == "macOS" { continue }
                // A catalog package's declared platforms are a fact about that
                // package, not a name for the person's computer.
                if file == Self.repositoryRoot.appendingPathComponent("Alfonso/Catalog/CatalogPackageContent.swift"),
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
        for file in try Self.sourceFiles(includingShareExtension: true) {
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
            for literal in try Self.copyLiterals(in: Self.repositoryRoot.appendingPathComponent(path))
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
        for file in try Self.sourceFiles() where file.lastPathComponent != "SentenceValues.swift" {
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
            let file = Self.repositoryRoot.appendingPathComponent(path)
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
        #expect(Self.stringLiterals(in: planted).filter { Self.namesDetailsControl($0.text) }.count == 2)
        let comment = "// The Details row was removed.\nlet title = \"Retry\""
        #expect(!Self.stringLiterals(in: comment).contains { Self.namesDetailsControl($0.text) })
    }

    /// A paired computer may be shared, hosted in the cloud, or one of several.
    /// Name it when possible; otherwise call it "the computer".
    @Test func noAppStringSaysYourComputer() throws {
        var offenders: [String] = []
        var exemptionsFound: Set<Int> = []
        let root = Self.repositoryRoot.path + "/"
        for file in try Self.sourceFiles() {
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
            contentsOf: Self.repositoryRoot.appendingPathComponent("Alfonso/Info.plist"), encoding: .utf8)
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
        let flagged = Self.stringLiterals(in: planted).filter { Self.saysYourComputer($0.text) }
        #expect(flagged.map(\.line) == [3, 4, 5, 6])
        #expect(!Self.saysYourComputer("your computerized assistant"))
    }

    /// The permission prompts iOS shows on the app's behalf, such as the Local
    /// Network and camera prompts, do not say Mac either. Both the spec they are
    /// generated from and the generated Info.plist are read, so a regeneration
    /// cannot bring the old wording back.
    @Test func noPermissionPromptCallsTheComputerAMac() throws {
        let plistData = try Data(contentsOf: Self.repositoryRoot.appendingPathComponent("Alfonso/Info.plist"))
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        let descriptions = plist.filter { $0.key.hasSuffix("UsageDescription") }
        #expect(descriptions.count >= 2, "expected the camera and Local Network usage descriptions")
        for (key, value) in descriptions {
            let text = try #require(value as? String, "\(key) is not a string")
            #expect(!Self.saysMac(text), "Info.plist \(key) says Mac: \(text)")
        }

        let spec = try String(
            contentsOf: Self.repositoryRoot.appendingPathComponent("project.yml"), encoding: .utf8)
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
        let plistData = try Data(contentsOf: Self.repositoryRoot.appendingPathComponent("Alfonso/Info.plist"))
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        let descriptions = plist.filter { $0.key.hasSuffix("UsageDescription") }
        #expect(descriptions.count >= 2, "expected the camera and Local Network usage descriptions")
        for (key, value) in descriptions {
            let text = try #require(value as? String, "\(key) is not a string")
            #expect(!Self.saysIPhone(text), "Info.plist \(key) says iPhone: \(text)")
        }

        let spec = try String(
            contentsOf: Self.repositoryRoot.appendingPathComponent("project.yml"), encoding: .utf8)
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

        let literals = Self.stringLiterals(in: planted)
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

        let flagged = Self.stringLiterals(in: planted).filter { Self.saysIPhone($0.text) }
        #expect(flagged.map(\.line) == [4, 5, 6])
        #expect(!Self.saysIPhone("this phone"))
    }

    /// The scan must actually read the app's notices. A path that resolves to
    /// nothing, or a scanner that drops literals, would let the check above pass
    /// forever without looking at a single sentence.
    @Test func theScanReachesTheAppsNotices() throws {
        let files = try Self.sourceFiles()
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
            .contains("Approved. Update the app to see what happened next."))
        #expect(try literals(in: "ConnectionWording.swift")
            .contains("%(computer)@ is still starting up."))
    }

    // MARK: - Scanner

    struct Literal: Equatable {
        /// The line the literal opens on, counting from 1.
        let line: Int
        /// The literal's contents between its delimiters. Escapes are kept as
        /// written; an interpolation is replaced by `\(…)` and its own literals
        /// are reported separately.
        let text: String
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

    /// Every string literal in `source`, skipping comments.
    static func stringLiterals(in source: String) -> [Literal] {
        var scanner = LiteralScanner(source)
        scanner.scanCode(insideInterpolation: false)
        return scanner.literals
    }

    /// Read English from the catalog symbols that the file uses, not from all
    /// the area’s keys. Words from another screen must not satisfy this file’s copy checks.
    static func copyLiterals(in file: URL) throws -> [Literal] {
        try stringLiterals(in: String(contentsOf: file, encoding: .utf8)) + catalogLiterals(in: file)
    }

    /// Only what the file takes from the catalogs.
    static func catalogLiterals(in file: URL) throws -> [Literal] {
        let source = try String(contentsOf: file, encoding: .utf8)
        return try catalogCopy(for: file).flatMap { entry -> [Literal] in
            let references = entry.references.map { "\(NSRegularExpression.escapedPattern(for: $0))\\b" }
            guard let use = source.range(of: references.joined(separator: "|"), options: .regularExpression) else { return [] }
            let line = source[..<use.lowerBound].reduce(1) { $1.isNewline ? $0 + 1 : $0 }
            return entry.values.map { Literal(line: line, text: $0) }
        }
    }

    /// A test that checks a specific call site sometimes needs the literal there.
    /// Resolve plain catalog properties there without changing the Swift around them.
    static func sourceWithCatalogCopy(at file: URL) throws -> String {
        var source = try String(contentsOf: file, encoding: .utf8)
        for entry in try catalogCopy(for: file) where entry.values.count == 1 {
            let text = entry.values[0]
            let literal = try JSONEncoder().encode(text)
            source = source.replacingOccurrences(of: "String(localized: \(entry.symbol))",
                with: String(decoding: literal, as: UTF8.self))
        }
        return source
    }

    private struct CatalogCopy: Decodable {
        struct Unit: Decodable { let value: String }
        struct Form: Decodable { let stringUnit: Unit }
        struct Variations: Decodable { let plural: [String: Form] }
        struct Substitution: Decodable { let variations: Variations }
        struct Language: Decodable {
            let stringUnit: Unit?
            let variations: Variations?
            let substitutions: [String: Substitution]?

            var texts: [String] {
                if let stringUnit, let substitutions {
                    return substitutions.flatMap { name, substitution in
                        substitution.variations.plural.values.map {
                            stringUnit.value.replacingOccurrences(of: "%#@\(name)@", with: $0.stringUnit.value)
                        }
                    }
                }
                if let stringUnit { return [stringUnit.value] }
                return variations?.plural.values.map(\.stringUnit.value) ?? []
            }
        }
        struct Entry: Decodable { let localizations: [String: Language] }
        let strings: [String: Entry]
    }

    /// The catalogs that the file names, as in `.Shared.cancel`. Most files name only the one of their area.
    private static func catalogCopy(for file: URL) throws -> [(symbol: String, references: [String], values: [String])] {
        let source = try String(contentsOf: file, encoding: .utf8)
        let names = try NSRegularExpression(pattern: #"\.\s*([A-Z]\w*)\s*\.\s*[a-z]"#)
        let tables = Set(names.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
            Range(match.range(at: 1), in: source).map { String(source[$0]) }
        })
        return try tables.sorted().flatMap { table -> [(symbol: String, references: [String], values: [String])] in
            let folders = ["Alfonso/\(table)", table].map { repositoryRoot.appendingPathComponent($0) }
            guard let folder = folders.first(where: {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent("\(table).xcstrings").path)
            }) else { return [] }
            return try catalogCopy(in: folder)
        }
    }

    private static func catalogCopy(in directory: URL) throws -> [(symbol: String, references: [String], values: [String])] {
        let table = directory.lastPathComponent
        let catalog = directory.appendingPathComponent("\(table).xcstrings")
        let decoded = try JSONDecoder().decode(CatalogCopy.self, from: Data(contentsOf: catalog))
        let sistersURL = directory.appendingPathComponent("\(table)+Sisters.swift")
        let sisters = FileManager.default.fileExists(atPath: sistersURL.path) ? try String(contentsOf: sistersURL, encoding: .utf8) : ""
        func swiftName(_ key: String) -> String {
            let pieces = key.split(separator: "_")
            return pieces.prefix(1).joined() + pieces.dropFirst().map { $0.prefix(1).uppercased() + String($0.dropFirst()) }.joined()
        }
        return decoded.strings.compactMap { key, entry in
            guard let values = entry.localizations["en"]?.texts else { return nil }
            let name = swiftName(key)
            let symbol = ".\(table).\(name)"
            var references = [symbol]
            if let suffix = key.range(of: "__"), sisters.contains("return \(name)") {
                references.append(".\(table).\(swiftName(String(key[..<suffix.lowerBound])))")
            }
            return (symbol, references, values)
        }
    }

    /// Swift sources under the app and notification extension, plus the share
    /// extension when requested, located relative to this test file so the scan
    /// does not depend on a working directory or a bundled resource.
    static func sourceFiles(includingShareExtension: Bool = false) throws -> [URL] {
        var directories = ["Alfonso", "AlfonsoNotificationService"]
        if includingShareExtension { directories.append("AlfonsoShare") }
        return directories.flatMap { directory -> [URL] in
            guard let walker = FileManager.default.enumerator(
                at: repositoryRoot.appendingPathComponent(directory),
                includingPropertiesForKeys: nil) else { return [] }
            return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        }
    }

    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // AlfonsoTests
            .deletingLastPathComponent()   // repository root
    }
}

/// A small Swift tokenizer that knows just enough to tell string literals from
/// comments and code: line and nested block comments, single-line, multi-line
/// and raw (`#"..."#`) strings, escapes, and interpolations, whose own literals
/// are reported too.
private struct LiteralScanner {
    private let chars: [Character]
    private var index = 0
    private var line = 1
    private(set) var literals: [UserFacingCopyTests.Literal] = []

    init(_ source: String) {
        chars = Array(source)
    }

    private func peek(_ offset: Int = 0) -> Character? {
        index + offset < chars.count ? chars[index + offset] : nil
    }

    /// Moves past one character, counting lines.
    private mutating func advance() {
        if chars[index].isNewline { line += 1 }
        index += 1
    }

    /// Reads code to the end of the input or, inside an interpolation, up to
    /// and including the `)` that closes it.
    mutating func scanCode(insideInterpolation: Bool) {
        var depth = 0
        while index < chars.count {
            let c = chars[index]
            if c == "/" && peek(1) == "/" { skipLineComment(); continue }
            if c == "/" && peek(1) == "*" { skipBlockComment(); continue }
            if c == "#" || c == "\"" {
                var hashes = 0
                while peek(hashes) == "#" { hashes += 1 }
                if peek(hashes) == "\"" {
                    index += hashes
                    scanString(hashes: hashes)
                    continue
                }
            }
            if insideInterpolation {
                if c == "(" { depth += 1 }
                if c == ")" {
                    if depth == 0 { advance(); return }
                    depth -= 1
                }
            }
            advance()
        }
    }

    /// Stops at the newline so it is still counted.
    private mutating func skipLineComment() {
        while index < chars.count, !chars[index].isNewline { index += 1 }
    }

    private mutating func skipBlockComment() {
        var depth = 0
        while index < chars.count {
            if chars[index] == "/" && peek(1) == "*" { depth += 1; index += 2; continue }
            if chars[index] == "*" && peek(1) == "/" {
                depth -= 1
                index += 2
                if depth == 0 { return }
                continue
            }
            advance()
        }
    }

    /// Whether the `count` characters starting at `start` are all `#`.
    private func hashesFollow(at start: Int, count: Int) -> Bool {
        (0..<count).allSatisfy { start + $0 < chars.count && chars[start + $0] == "#" }
    }

    /// Whether the quote at the current position closes a literal opened with
    /// `quotes` quote marks and `hashes` hash marks.
    private func closes(quotes: Int, hashes: Int) -> Bool {
        (0..<quotes).allSatisfy { peek($0) == "\"" } && hashesFollow(at: index + quotes, count: hashes)
    }

    /// Reads one literal from its opening quote and records it. Literals inside
    /// its interpolations are recorded as they are met, before it.
    private mutating func scanString(hashes: Int) {
        let startLine = line
        let quotes = peek(0) == "\"" && peek(1) == "\"" && peek(2) == "\"" ? 3 : 1
        index += quotes
        var text = ""
        while index < chars.count {
            let c = chars[index]
            if c == "\"" && closes(quotes: quotes, hashes: hashes) {
                index += quotes + hashes
                break
            }
            // In a raw string an escape is a backslash followed by its hashes.
            if c == "\\" && hashesFollow(at: index + 1, count: hashes) {
                let afterHashes = index + 1 + hashes
                if afterHashes < chars.count && chars[afterHashes] == "(" {
                    index = afterHashes + 1
                    text += "\\(…)"
                    scanCode(insideInterpolation: true)
                    continue
                }
                // Kept with the character it escapes, so an escaped quote does
                // not close the literal.
                text.append(c)
                index = afterHashes
                if index < chars.count { text.append(chars[index]); advance() }
                continue
            }
            // A single-line literal cannot cross a line; stop rather than read
            // the rest of the file as one string.
            if quotes == 1 && c.isNewline { break }
            text.append(c)
            advance()
        }
        literals.append(UserFacingCopyTests.Literal(line: startLine, text: text))
    }
}
