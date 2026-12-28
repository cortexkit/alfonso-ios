import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ShareProfileFixtureTests {
    @Test func replayingUnchangedInputDoesNotApplyOrInstallAgain() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try ShareProfileLaunchFixture.targets.save(to: root)
        let fixture = ShareProfileLaunchFixture()
        let input = ShareProfileLaunchFixture.Input(text: "A share", root: root)
        fixture.apply(input)

        let model = try #require(fixture.model)
        let screen = try #require(fixture.children.first)
        #expect((screen as? UINavigationController)?.topViewController is SharePickerController)
        #expect(model.agents.count + model.rooms.count == 20)
        let before = fixture.counters
        #expect(before.inputApplications == 1)
        #expect(before.screenInstallations == 1)

        fixture.apply(input)
        #expect(fixture.counters.inputApplications - before.inputApplications == 0)
        #expect(fixture.counters.screenInstallations - before.screenInstallations == 0)
        #expect(fixture.model === model)
        #expect(fixture.children.first === screen)

        fixture.apply(.init(text: "A different share", root: root))
        #expect(fixture.counters.inputApplications - before.inputApplications == 1)
        #expect(fixture.counters.screenInstallations - before.screenInstallations == 1)
        #expect(fixture.model?.messageText == "A different share")
        #expect(fixture.children.count == 1)
        #expect(fixture.children.first !== screen)
    }

    @Test func footprintRiseUsesTheLargestSampleAndTheShareStart() {
        var footprint = ShareFootprintProbe.Measurement(start: 100)
        footprint.record(80, atIterationEnd: true)
        #expect(footprint.rise == 0)
        footprint.record(175, atIterationEnd: true)
        footprint.record(110, atIterationEnd: false)
        #expect(footprint.maximum == 175)
        #expect(footprint.rise == 75)
        #expect(footprint.iterations == 2)
    }
}
