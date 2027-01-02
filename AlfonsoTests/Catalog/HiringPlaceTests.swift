import AvatarKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The form that the plus opens: where the new Fonso works is picked in it, from lists that can be searched.
@MainActor @Suite(.serialized)
struct HiringPlaceTests {
    private static let maple = HiringPerson(id: "maple", name: "Maple"), cedar = HiringPerson(id: "cedar", name: "Cedar")

    private static func project(_ id: String, _ name: String, in workspace: String?, head: HiringPerson? = nil, enabled: Bool = true,
                                folders: [String] = ["/work"]) -> HiringPlace {
        .init(kind: .project(id: id, head: head), name: name, folders: folders, enabled: enabled, workspaceID: workspace)
    }

    private static func workspace(_ id: String, _ name: String, takesHead: Bool = true) -> HiringPlace {
        .init(kind: .workspace(id: id, heads: [cedar]), name: name, folders: takesHead ? ["/home"] : [], enabled: takesHead)
    }

    @MainActor private struct Stage {
        let base: HiringRenderStage
        let form: HiringForm
        var view: UIView { form.view }

        func value(_ row: String) -> String? { base.control(row, in: form.view)?.accessibilityValue }

        /// Opens a row's list, types, and gives its rows from top to bottom.
        func open(_ row: String, typing typed: String = "") async throws -> HiringPickerSheet {
            try base.press(row, in: form.view)
            try await base.waitForPresentation(from: form)
            let sheet = try #require(form.presentedViewController as? HiringPickerSheet)
            if !typed.isEmpty { type(typed, in: sheet) }
            sheet.view.layoutIfNeeded()
            return sheet
        }

        func type(_ typed: String, in sheet: HiringPickerSheet) {
            guard let field = Self.first(UITextField.self, in: sheet.view) else { return }
            field.text = typed
            field.sendActions(for: .editingChanged)
            sheet.view.layoutIfNeeded()
        }

        func rows(_ sheet: HiringPickerSheet) -> [String] {
            Self.all(UIButton.self, in: sheet.bodyView).sorted { $0.convert(CGPoint.zero, to: nil).y < $1.convert(CGPoint.zero, to: nil).y }
                .compactMap(\.accessibilityLabel)
        }

        func pick(_ title: String, in sheet: HiringPickerSheet) async throws {
            try base.press(title, in: sheet.view)
            try #require(await WatchTestSupport.eventually { form.presentedViewController == nil && form.transitionCoordinator == nil })
            form.view.layoutIfNeeded()
        }

        static func first<View: UIView>(_ type: View.Type, in view: UIView) -> View? { all(type, in: view).first }
        static func all<View: UIView>(_ type: View.Type, in view: UIView) -> [View] {
            ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
        }
    }

    private static func offer(_ offers: [HiringPlaceList.Offer], notes: [String] = [], computers: [HiringRenderComputer]) -> HiringOffer {
        let names = ["Studio", "Attic"], connections = computers.map { HiringConnection(client: Box($0)) }
        return .init(choices: .init(offers, holders: ["maple": 0, "cedar": 0]) { names[$0] }, notes: notes,
                     first: connections.first.map { (names[0], $0) }) {
            .init(place: $0.place, computerName: names[$0.computer], connection: connections[$0.computer])
        }
    }

    /// Two computers must be told apart, which two equal values can't be.
    private final class Box: ManagementClient {
        let inner: HiringRenderComputer
        init(_ inner: HiringRenderComputer) { self.inner = inner }
        func isOperationAvailable(_ method: String) async -> Bool { await inner.isOperationAvailable(method) }
        func call(method: String, params: [String: any Sendable]) async throws -> Data { try await inner.call(method: method, params: params) }
    }

    private actor RegistrationComputer: ManagementClient {
        let releaseRegistration = ConnectionLatch()
        private let form = HiringRenderComputer(workspace: false)
        private let losesHire: Bool
        private(set) var registrations: [String] = []
        private(set) var hires: [String] = []

        init(losesHire: Bool = false) { self.losesHire = losesHire }

        func isOperationAvailable(_ method: String) async -> Bool { await form.isOperationAvailable(method) }
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch FedOperation(rawValue: method) {
            case .projectRegister:
                registrations.append(params["name"] as? String ?? "")
                await releaseRegistration.wait()
                return Data(#"{"projectId":"pj-made","name":"Juniper","workspaceId":"home"}"#.utf8)
            case .agentHire:
                let placement = params["placement"] as? [String: any Sendable]
                #expect(placement?["hire"] == nil)
                hires.append(placement?["project_id"] as? String ?? "")
                if losesHire { throw URLError(.networkConnectionLost) }
                return Data(#"{"state":"refused","code":"caller_not_admitted"}"#.utf8)
            default: return try await form.call(method: method, params: params)
            }
        }
    }

    private static func stage(_ offers: [HiringPlaceList.Offer], notes: [String] = []) async throws -> Stage {
        let base = try HiringRenderStage()
        let form = HiringForm(offer: offer(offers, notes: notes, computers: [.init(workspace: false), .init(workspace: false)]), knownNames: ["Maple-2"],
                              avatarSeed: "Juniper", refreshFleet: {})
        let backing = base.projectBackdrop()
        base.show(backing)
        await base.present(form, from: backing)
        try #require(await WatchTestSupport.eventually { form.view.layoutIfNeeded(); return base.control("Model", in: form.view)?.accessibilityValue == "Claude Opus 5.5" })
        return Stage(base: base, form: form)
    }

    private static let places: [HiringPlaceList.Offer] = [
        .init(place: project("garden", "Community garden", in: "home", head: maple), computer: 0),
        .init(place: project("photos", "Garden photos", in: "home"), computer: 0),
        .init(place: project("photos", "Garden photos", in: "home"), computer: 1),
        .init(place: project("bread", "Bakery website", in: "bakery"), computer: 0),
        .init(place: project("cards", "Library cards", in: nil, enabled: false), computer: 0),
        .init(place: workspace("home", "Home"), computer: 0), .init(place: workspace("bakery", "Bakery", takesHead: false), computer: 0),
    ]

    /// The first computer can answer while the page still slides in. The page then asks it for its models at once, and needs a creature all the same.
    @Test func theCreatureIsThereAlsoWhenAComputerAnswersWhileThePageSlidesIn() async throws {
        let base = try HiringRenderStage()
        defer { base.close() }
        let connection = HiringConnection(client: Box(.init(workspace: false)))
        func offer(_ places: [HiringPlaceList.Offer], first: HiringConnection?) -> HiringOffer {
            .init(choices: .init(places), first: first.map { ("Studio", $0) }) { .init(place: $0.place, computerName: "Studio", connection: connection) }
        }
        let form = HiringForm(offer: offer([], first: nil), knownNames: [], refreshFleet: {})
        let backing = base.projectBackdrop()
        base.show(backing)
        backing.present(form, animated: true)
        try #require(await WatchTestSupport.eventually { form.viewIfLoaded?.window != nil })
        try #require(form.isBeingPresented, "the computer has to answer before the page stands")
        form.show(offer([.init(place: Self.workspace("home", "Home"), computer: 0)], first: connection))
        #expect(await WatchTestSupport.eventually { form.avatarImage != nil })
    }

    @Test(arguments: [false, true], [false, true])
    func theOnlyWorkspaceIsNotPickedWhileAnotherComputerIsStillAsked(aSecondArrives: Bool, personPicked: Bool) async throws {
        let base = try HiringRenderStage()
        defer { base.close() }
        let studio = HiringConnection(client: Box(.init(workspace: false)))
        let home = HiringPlaceList.Offer(place: Self.workspace("home", "Home"), computer: 0)
        let attic = HiringPlaceList.Offer(place: Self.workspace("attic", "Attic"), computer: 1)
        func offer(reading: Bool, places: [HiringPlaceList.Offer]) -> HiringOffer {
            .init(choices: .init(places), first: ("Studio", studio), canMakePlaces: true, isReadingPlaces: reading,
                  registrationComputers: { _, _ in [] }) { .init(place: $0.place, computerName: "Studio", connection: studio) }
        }
        let form = HiringForm(offer: offer(reading: true, places: [home]), knownNames: [], refreshFleet: {})
        let backing = base.projectBackdrop()
        base.show(backing)
        await base.present(form, from: backing)
        let stage = Stage(base: base, form: form)
        #expect(stage.value("Project") == "No project")
        #expect(stage.value("Workspace") == "Pick a workspace")
        #expect(base.control(VerificationWords.after("Hire"), in: form.view)?.isEnabled == false)
        let first = try #require(base.control("Workspace", in: form.view))
        let frame = first.convert(first.bounds, to: form.bodyView)
        if personPicked { try await stage.pick("Home", in: stage.open("Workspace")) }
        form.show(offer(reading: false, places: aSecondArrives ? [home, attic] : [home]))
        form.view.layoutIfNeeded()
        #expect(stage.value("Workspace") == (aSecondArrives && !personPicked ? "Pick a workspace" : "Home"))
        let last = try #require(base.control("Workspace", in: form.view))
        #expect(last.convert(last.bounds, to: form.bodyView) == frame)
    }

    @Test func aNewWorkspaceHasNoProjectOrWorkspaceHeadOfItsOwn() async throws {
        let base = try HiringRenderStage()
        defer { base.close() }
        let studio = HiringConnection(client: Box(.init(workspace: false)))
        let offered = HiringOffer(choices: .init(Self.places, holders: ["maple": 0]), first: ("Studio", studio), canMakePlaces: true,
                                  registrationComputers: { _, _ in [0] }) {
            .init(place: $0.place, computerName: "Studio", connection: studio, computer: $0.computer)
        }
        let form = HiringForm(offer: offered, knownNames: [], refreshFleet: {})
        let backing = base.projectBackdrop()
        base.show(backing)
        await base.present(form, from: backing)
        let stage = Stage(base: base, form: form)
        try await stage.pick("Community garden", in: stage.open("Project"))
        try await stage.pick("Create workspace “Sunroom”", in: stage.open("Workspace", typing: "Sunroom"))
        #expect(stage.value("Workspace") == "Sunroom (new)" && stage.value("Project") == "No project")
        let spaces = try await stage.open("Workspace")
        #expect(stage.rows(spaces).allSatisfy { !$0.hasPrefix("Head of") })
        try await stage.pick("Home", in: spaces)
        try await stage.pick("Create project “Travel”", in: stage.open("Project", typing: "Travel"))
        #expect(stage.value("Workspace") == "Home" && stage.value("Project") == "Travel (new)")
    }

    /// Somebody may have been hired then, and a form with other choices would hire a second Fonso.
    @Test func afterALostHireClosingTheStepsClosesTheForm() async throws {
        let base = try HiringRenderStage()
        defer { base.close() }
        let computer = RegistrationComputer(losesHire: true)
        await computer.releaseRegistration.release()
        let (form, backing) = try await pressHire(on: computer, base: base)
        let steps = try #require(form.presentedViewController as? HiringProgressSheet)
        try #require(await WatchTestSupport.eventually {
            steps.view.layoutIfNeeded()
            return base.control("Try again", in: steps.view) != nil
        })
        #expect(base.control("Back", in: steps.view) == nil)
        try base.press("Close", in: steps.view)
        try #require(await WatchTestSupport.eventually { backing.presentedViewController == nil })
        #expect(await computer.hires == ["pj-made"])
    }

    /// A form with only a name in it, with its button pressed.
    private func pressHire(on computer: RegistrationComputer, base: HiringRenderStage) async throws -> (form: HiringForm, backing: UIViewController) {
        let connection = HiringConnection(client: computer)
        let places = [HiringPlaceList.Offer(place: Self.workspace("home", "Home"), computer: 0)]
        let offer = HiringOffer(choices: .init(places), first: ("Studio", connection), firstComputer: 0, canMakePlaces: true,
                                registrationComputers: { _, _ in [0] }) {
            .init(place: $0.place, computerName: "Studio", connection: connection, computer: $0.computer)
        }
        let form = HiringForm(offer: offer, knownNames: [], refreshFleet: {})
        let backing = base.projectBackdrop()
        base.show(backing)
        await base.present(form, from: backing)
        form.nameEditor.text = "Juniper"
        let title = VerificationWords.after("Hire Juniper")
        try #require(await WatchTestSupport.eventually {
            form.redraw()
            form.view.layoutIfNeeded()
            return base.control(title, in: form.view)?.isEnabled == true
        })
        try base.press(title, in: form.view)
        try await base.waitForPresentation(from: form)
        return (form, backing)
    }

    @Test(arguments: [false, true])
    func aFormNeverShowsAMadeProjectAsNew(closeBeforeAnswer: Bool) async throws {
        let base = try HiringRenderStage()
        defer { base.close() }
        let computer = RegistrationComputer()
        let connection = HiringConnection(client: computer)
        let places = [HiringPlaceList.Offer(place: Self.workspace("home", "Home"), computer: 0)]
        let offer = HiringOffer(choices: .init(places), first: ("Studio", connection), firstComputer: 0, canMakePlaces: true,
                                registrationComputers: { _, _ in [0] }) {
            .init(place: $0.place, computerName: "Studio", connection: connection, computer: $0.computer)
        }
        let form = HiringForm(offer: offer, knownNames: [], refreshFleet: {})
        let backing = base.projectBackdrop()
        base.show(backing)
        await base.present(form, from: backing)
        let stage = Stage(base: base, form: form)
        #expect(stage.value("Project") == "No project")
        form.nameEditor.text = "Juniper"
        let verifiedHire = VerificationWords.after("Hire Juniper")
        try #require(await WatchTestSupport.eventually {
            form.redraw()
            form.view.layoutIfNeeded()
            return base.control(verifiedHire, in: form.view)?.isEnabled == true
        })
        try base.press(verifiedHire, in: form.view)
        try await base.waitForPresentation(from: form)
        let steps = try #require(form.presentedViewController as? HiringProgressSheet)
        try #require(await WatchTestSupport.eventually { await computer.registrations == ["Juniper"] })
        if closeBeforeAnswer {
            try base.press("Close", in: steps.view)
        }
        await computer.releaseRegistration.release()
        if !closeBeforeAnswer {
            try #require(await WatchTestSupport.eventually {
                steps.view.layoutIfNeeded()
                return base.control("Back", in: steps.view) != nil
            })
            #expect(base.texts(in: steps.view).contains { $0.contains("nobody has been hired yet") })
            try base.press("Back", in: steps.view)
        }
        try #require(await WatchTestSupport.eventually {
            form.view.layoutIfNeeded()
            return form.presentedViewController == nil && stage.value("Project") == "Juniper"
        })
        form.show(offer)
        form.view.layoutIfNeeded()
        #expect(stage.value("Project") == "Juniper" && stage.value("Workspace") == "Home")
        #expect(await computer.registrations == ["Juniper"])
        #expect(await computer.hires == (closeBeforeAnswer ? [] : ["pj-made"]))
    }

    @Test func theProjectBringsItsWorkspaceAndAnotherWorkspaceTakesTheProjectBack() async throws {
        let stage = try await Self.stage(Self.places)
        defer { stage.base.close() }
        #expect(stage.value("Project") == "Choose…" && stage.value("Workspace") == "Choose…")
        #expect(stage.base.control("Hire", in: stage.view)?.isEnabled == false)

        var list = try await stage.open("Project")
        #expect(stage.rows(list) == ["Bakery website", "Community garden", "Garden photos", "Library cards"])
        stage.type("garden", in: list)
        #expect(stage.rows(list) == ["Community garden", "Garden photos"], "a word of each begins like that, and nothing can be made")
        try await stage.pick("Community garden", in: list)
        #expect(stage.value("Project") == "Community garden" && stage.value("Workspace") == "Home")
        #expect(stage.base.texts(in: stage.view).contains("Maple"), "it joins under the Fonso that leads the project")
        #expect(stage.form.nameEditor.text == "Maple-3")

        list = try await stage.open("Workspace")
        #expect(stage.rows(list) == ["Bakery", "Home", "No workspace", "Head of Home"])
        try await stage.pick("Bakery", in: list)
        #expect(stage.value("Workspace") == "Bakery" && stage.value("Project") == "Choose…")
        #expect(stage.form.nameEditor.text == "", "the name was only a suggestion for the other project")
    }

    /// Two computers that were set up on their own can each have made a workspace "Personal".
    @Test func workspacesWithOneNameAreToldApartByWhoWorksThere() async throws {
        func personal(_ id: String) -> HiringPlace { .init(kind: .workspace(id: id, heads: []), name: "Personal", folders: ["/home"]) }
        let stage = try await Self.stage([
            .init(place: Self.project("garden", "Community garden", in: "one", head: Self.maple), computer: 0), .init(place: personal("one"), computer: 0),
            .init(place: Self.project("bread", "Bakery website", in: "two"), computer: 1), .init(place: personal("two"), computer: 1),
            .init(place: Self.workspace("home", "Home"), computer: 0),
        ])
        defer { stage.base.close() }
        let list = try await stage.open("Workspace")
        let details = Dictionary(grouping: Stage.all(UIButton.self, in: list.bodyView)) { $0.accessibilityLabel ?? "" }
            .mapValues { $0.compactMap(\.accessibilityValue).sorted() }
        #expect(details["Personal"] == ["Bakery website · 1 project", "Maple · 1 project"], "\(details)")
        #expect(details["Home"]?.contains { $0.contains("Cedar") } == false, "no other has its name")
    }

    @Test func whatThePersonWroteStaysInAnotherPlace() async throws {
        let stage = try await Self.stage(Self.places)
        defer { stage.base.close() }
        stage.form.nameEditor.text = "Juniper"
        stage.form.purposeEditor.text = "Plans our trips."
        try await stage.pick("Community garden", in: stage.open("Project"))
        try await stage.pick("Garden photos", in: stage.open("Project"))
        #expect(stage.form.nameEditor.text == "Juniper" && stage.form.purposeEditor.text == "Plans our trips.")
        #expect(stage.form.seat?.place.placement(reportsTo: nil) == .init(projectID: "photos"))
    }

    /// Somebody who leads a project has all of it, so the person may leave out what it's in charge of.
    @Test func aProjectOnTwoComputersLetsThePersonPickOne() async throws {
        let stage = try await Self.stage(Self.places)
        defer { stage.base.close() }
        #expect(stage.base.control("Computer", in: stage.view) == nil)
        try await stage.pick("Garden photos", in: stage.open("Project"))
        #expect(stage.value("Computer") == "Attic")
        try await stage.pick("Studio", in: stage.open("Computer"))
        #expect(stage.value("Computer") == "Studio" && stage.value("Project") == "Garden photos")
        stage.form.nameEditor.text = "Juniper"
        try #require(await WatchTestSupport.eventually { stage.form.redraw(); stage.view.layoutIfNeeded(); return stage.base.control("Hire Juniper", in: stage.view)?.isEnabled == true })
    }

    @Test func aWorkspacesHeadIsPickedWithTheWorkspace() async throws {
        let stage = try await Self.stage(Self.places)
        defer { stage.base.close() }
        #expect(try await stage.rows(stage.open("Workspace")).contains { $0.hasPrefix("Head of") } == false, "no workspace is picked yet")
        try await stage.pick("Home", in: #require(stage.form.presentedViewController as? HiringPickerSheet))
        try await stage.pick("Head of Home", in: stage.open("Workspace"))
        #expect(stage.base.control("Project", in: stage.view) == nil && stage.value("Workspace") == "Home")
        #expect(stage.form.seat?.place.placement(reportsTo: "cedar") == .init(role: "workspace_head", workspaceID: "home", reportsTo: "cedar"))
        try await stage.pick("Cedar", in: stage.open("Reports to"))
        #expect(stage.value("Reports to") == "Cedar")
        try await stage.pick("Home", in: stage.open("Workspace"))
        #expect(stage.value("Project") == "Choose…", "picking the workspace again leads back to its projects")
    }

    @Test func aPlaceThatCantBeTakenSaysWhy() async throws {
        let stage = try await Self.stage(Self.places, notes: ["Asking Attic…"])
        defer { stage.base.close() }
        #expect(stage.base.texts(in: stage.view).contains("Asking Attic…"))
        let list = try await stage.open("Project")
        #expect(stage.base.texts(in: list.view).contains("Asking Attic…"))
        try await stage.pick("Library cards", in: list)
        #expect(stage.base.texts(in: stage.view).contains("The project's folder isn't approved yet. Approve it in Projects first."))
        #expect(stage.base.control("Hire", in: stage.view)?.isEnabled == false)
    }

    /// Both stand there from the start, however long a computer takes.
    @Test func theFormStandsBeforeAnyComputerHasAnswered() async throws {
        let base = try HiringRenderStage()
        defer { base.close() }
        let form = HiringForm(offer: .init(choices: .init(), notes: ["Asking Studio…"], first: nil) { _ in preconditionFailure("there's no place") },
                              knownNames: [], refreshFleet: {})
        let backing = base.projectBackdrop()
        base.show(backing)
        await base.present(form, from: backing)
        #expect(base.texts(in: form.view).contains("Asking Studio…") && base.control("Model", in: form.view) == nil)
        form.show(Self.offer(Self.places, computers: [.init(workspace: false), .init(workspace: false)]))
        try #require(await WatchTestSupport.eventually { form.view.layoutIfNeeded(); return base.control("Model", in: form.view)?.accessibilityValue == "Claude Opus 5.5" })
        #expect(!base.texts(in: form.view).contains("Asking Studio…"))
    }

    /// The tiles show one creature in every type, so picking a type changes nothing else about it.
    @Test func theTypeOfTheCreatureIsPickedFromItsPicture() async throws {
        let stage = try await Self.stage(Self.places)
        defer { stage.base.close() }
        let first = stage.form.draftAvatar
        #expect(first.type == "creature.wild")
        try stage.base.press("Change the look", in: stage.form.view)
        try await stage.base.waitForPresentation(from: stage.form)
        let sheet = try #require(stage.form.presentedViewController as? HiringLookSheet)
        sheet.view.layoutIfNeeded()
        for type in avatarTypes() {
            let tile = try #require(stage.base.control(HiringLookSheet.name(ofType: type.wire), in: sheet.view), "\(type.wire)")
            #expect(tile.accessibilityTraits.contains(.selected) == (type.wire == first.type))
        }

        try stage.base.press("Knitted toys", in: sheet.view)
        let knitted = stage.form.draftAvatar
        #expect(knitted.type == "creature.knitted-toys" && knitted.genome == first.genome)
        #expect(knitted.version == avatarTypes().first { $0.wire == knitted.type }.map { Int($0.currentVersion) })
        #expect(await WatchTestSupport.eventually { stage.form.avatarImage != nil })
        stage.form.view.layoutIfNeeded()
        #expect(stage.value("Change the look") == "Knitted toys")

        sheet.view.layoutIfNeeded()
        try stage.base.press("Another look", in: sheet.view)
        #expect(stage.form.draftAvatar.type == knitted.type && stage.form.draftAvatar.genome != knitted.genome)
        await stage.base.dismiss(sheet)
        let last = stage.form.draftAvatar
        try stage.base.press("Another look", in: stage.form.view)
        #expect(stage.form.draftAvatar.type == last.type && stage.form.draftAvatar.genome != last.genome)
    }

    @Test(.enabled(if: TestRenders.isEnabled), arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge], [UIUserInterfaceStyle.light, .dark])
    func pictures(_ size: UIContentSizeCategory, _ style: UIUserInterfaceStyle) async throws {
        let output = try #require(try TestRenders.folder("new-fonso"))
        let names = ["Address book", "Apartment repairs", "Bakery website", "Balcony plants", "Bike trips", "Birthday list", "Book club", "Cake orders",
                     "Car papers", "Community garden", "Concert tickets", "Family photos", "Garden photos", "Heating bills", "Holiday flats", "Insurance"]
        let offers = names.enumerated().map { index, name in
            HiringPlaceList.Offer(place: Self.project("p\(index)", name, in: index.isMultiple(of: 3) ? "bakery" : "home",
                                                      head: index == 9 ? Self.maple : nil), computer: 0)
        } + [.init(place: Self.workspace("home", "Home"), computer: 0), .init(place: Self.workspace("bakery", "Bakery"), computer: 0)]
        let stage = try await Self.stage(offers)
        defer { stage.base.close() }
        stage.base.window.overrideUserInterfaceStyle = style
        stage.base.window.traitOverrides.preferredContentSizeCategory = size
        let suffix = (style == .dark ? "-dark" : "") + (size == .large ? "" : "-largest")
        func take(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(400))
            try stage.base.capture(name + suffix, in: output)
        }
        try await take("1-form-empty")
        stage.form.nameEditor.text = "Juniper"
        stage.form.purposeEditor.text = "Plan our trips: trains, places to stay, and what to pack."
        let projects = try await stage.open("Project")
        try await take("2-projects")
        stage.type("garden", in: projects)
        try await take("3-projects-search")
        #expect(UIKitComparison.truncations(in: stage.base.window).isEmpty)
        try await stage.pick("Community garden", in: projects)
        try await take("4-form-filled")
        #expect(UIKitComparison.truncations(in: stage.base.window).isEmpty)
        let workspaces = try await stage.open("Workspace")
        try await take("5-workspaces")
        try await stage.pick("Home", in: workspaces)
        let models = try await stage.open("Model")
        try await take("6-models")
        await stage.base.dismiss(models)
        try stage.base.press("Change the look", in: stage.form.view)
        try await stage.base.waitForPresentation(from: stage.form)
        try await take("7-look")
        #expect(UIKitComparison.truncations(in: stage.base.window).isEmpty)
    }
}
