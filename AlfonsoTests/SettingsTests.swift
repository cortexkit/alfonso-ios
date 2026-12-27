import Foundation
import Photos
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

@MainActor
struct SettingsTests {
    @Test func everyReadyPathHasOneName() {
        for note in [false, true] {
            #expect(ComputerConnectionPresentation.line(.init(
                isReady: true, connectedVia: .lanDirect, lanPathUnavailable: note)) == "Local network")
            #expect(ComputerConnectionPresentation.line(.init(
                isReady: true, connectedVia: .wanDirect, lanPathUnavailable: note)) == "Direct over the internet")
        }
        #expect(ComputerConnectionPresentation.line(.init(isReady: true, connectedVia: .relay)) == "Through the relay")
        #expect(ComputerConnectionPresentation.line(.init(
            isReady: true, connectedVia: .relay, lanPathUnavailable: true))
            == "Through the relay · local network didn't answer")
        #expect(ComputerConnectionPresentation.line(.init(isReady: true)) == nil)
    }

    @Test func noSessionNeverShowsThePreviousPath() {
        let paths: [FedManagementClient.ConnectionPath?] = [nil, .lanDirect, .wanDirect, .relay]
        for path in paths {
            for note in [false, true] {
                let snapshot = ComputerConnectionSnapshot(isReady: false, connectedVia: path, lanPathUnavailable: note)
                #expect(snapshot == .disconnected)
                #expect(ComputerConnectionPresentation.line(snapshot) == nil)
            }
        }
    }

    @Test func permissionAuthorizationMapsToTheApprovedLabelsAndActions() {
        #expect(AppPermissionStatus(notifications: .authorized) == .allowed)
        #expect(AppPermissionStatus(notifications: .ephemeral) == .allowed)
        #expect(AppPermissionStatus(notifications: .provisional) == .quiet)
        #expect(AppPermissionStatus(notifications: .denied) == .notAllowed)
        #expect(AppPermissionStatus(notifications: .notDetermined) == .notAsked)
        #expect(AppPermissionStatus(photos: .limited) == .limited)
        #expect(AppPermissionStatus(photos: .restricted) == .notAllowed)
        #expect(AppPermissionStatus(camera: .notAsked) == .notAsked)
        #expect(AppPermissionStatus(voice: .undetermined) == .notAsked)
        for permission in AppPermission.allCases where permission != .localNetwork {
            #expect(permission.action(for: .notAllowed) == .openSettings)
            #expect(permission.action(for: .notAsked) == .allow)
            #expect(permission.action(for: .allowed) == nil)
            #expect(permission.action(for: .quiet) == nil)
            #expect(permission.action(for: .limited) == nil)
            #expect(permission.action(for: nil) == nil)
        }
        #expect(AppPermission.localNetwork.action(for: nil) == .openSettings)
    }

    @Test func theGearOpensTheNewSettingsPage() throws {
        let menu = MenuDrawerViewController(current: .alfonsos, account: "reader@example.com")
        menu.loadViewIfNeeded()
        var picked: MenuDrawerViewController.Destination?
        menu.onSelect = { picked = $0 }
        menu.settingsButton.sendActions(for: .touchUpInside)
        #expect(picked == .settings)
        let root = try source("Alfonso/Navigation/RootRouter.swift")
        let settings = try source("Alfonso/Settings/SettingsPage.swift")
        #expect(root.contains("if destination == .settings { self?.open(.settings(.settings)) }"))
        #expect(root.contains("case let .settings(route)"))
        #expect(root.contains("SettingsPage("))
        #expect(root.contains("diagnosticsPages.makeOverview("))
        #expect(settings.contains("RemoveThisPhoneRow(screen: environment.deviceApprovalScreen, style: .settingsCard)"))
        #expect(!root.contains("UIHostingController"))
    }

    @Test func readerPagesHaveNoStockListsOrDialogs() throws {
        let forbidden = #"\b(List|Form|Picker)\s*[({]|\.(confirmationDialog|alert)\s*\("#
        #expect("List {".range(of: forbidden, options: .regularExpression) != nil)
        #expect(".confirmationDialog(\"Remove\")".range(of: forbidden, options: .regularExpression) != nil)
        for path in ["Alfonso/Settings/SettingsPage.swift", "Alfonso/Computers/ComputerScreen.swift"] {
            let text = try source(path)
            #expect(text.contains("MenuScrollPage") || text.contains("class SettingsPage: SettingsPermissionsReaderPage"),
                    "the scan did not read the page at \(path)")
            #expect(text.range(of: forbidden, options: .regularExpression) == nil, "stock control in \(path)")
            #expect(!text.contains("design: .serif"))
        }
        let diagnostics = try source("Alfonso/Fed/ConnectionSettingsView.swift")
        #expect(diagnostics.contains("setBar(\"Diagnostics\")"))
        #expect(!diagnostics.contains("RemoveThisPhoneRow("))
        #expect(!((try source("Alfonso/Computers/ComputerScreen.swift")).contains("LabeledContent(\"Key\"")))
    }

    @Test func settingsDoesNotPollTheComputers() throws {
        let settings = try source("Alfonso/Settings/SettingsPage.swift")
        #expect(!settings.contains("ComputerConnectionSnapshot"))
        #expect(!settings.contains("environment.computerConnectionSnapshots()"))
        let transport = try source("Alfonso/Fed/FedManagementClient.swift")
        let start = try #require(transport.range(of: "func connectionSnapshot()"))
        let end = try #require(transport.range(of: "/// What the dial is doing", range: start.upperBound..<transport.endIndex))
        let read = String(transport[start.lowerBound..<end.lowerBound])
        #expect(read.contains("await client.state"))
        #expect(read.contains("self.client === client"))
        #expect(read.contains("generation == dialGeneration"))
        #expect(read.contains("Self.isReusable(state)"))
        #expect(!read.contains("ensureConnected("))
        #expect(!read.contains("reusableClient("))
        #expect(!read.contains("connect("))
    }

    private func source(_ path: String) throws -> String {
        try UserFacingCopyTests.sourceWithCatalogCopy(at: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(path))
    }
}
