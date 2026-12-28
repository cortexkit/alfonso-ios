import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The published device-approval vectors, pinned byte for byte, and what the
/// phone builds from them: comparison codes, cards and the notice families.
@MainActor
struct DeviceApprovalVectorTests {
    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Provenance

    /// Each copy matches the digest of the file at its tag (see the folder's
    /// README for the tags), so a copy edited or refreshed from the wrong
    /// place fails here.
    @Test(arguments: [
        ("phone.json", "05a33e06f4a4d27fc49ea6d5389d6be5ed7346767fd1b74d47932446b861feb2"),
        ("rendezvous.json", "931da5aefc104993d21d66f674caf1b41fa62c0c97c6f7a49bf783c942e2ddf0"),
        ("device-approval-notices.jsonl", "b42af5617e6f3fdd0db4d1d5a7bb2e1544265be418a5af6e1119cd153dc30ecb"),
    ])
    func everyVectorFileMatchesItsPinnedDigest(name: String, digest: String) throws {
        #expect(Self.sha256(try DeviceApprovalVectors.data(name)) == digest)
    }

    // MARK: Comparison codes

    /// The code a card shows is SubcFed's, computed from the target's keys,
    /// and agrees with every published fingerprint case.
    @Test func cardCodesMatchThePublishedFingerprintCases() throws {
        let object = try JSONSerialization.jsonObject(with: DeviceApprovalVectors.data("rendezvous.json")) as? [String: Any]
        let cases = (object?["cases"] as? [[String: Any]] ?? []).filter { $0["family"] as? String == "F" }
        #expect(cases.count == 3)
        for vector in cases {
            let fields = try #require(vector["fields"] as? [String: String])
            let fingerprint = try DeviceApprovalFingerprint(
                roster: .rendezvous, ed25519Hex: fields["ed25519_hex"]!, x25519Hex: fields["x25519_hex"])
            #expect(fingerprint.comparisonCode == vector["code"] as? String)
            #expect(fingerprint.hex == vector["fingerprint_hex"] as? String)
        }
        // The low-order X25519 keys are refused, so no card can show a code
        // for one.
        let refusals = (object?["refusals"] as? [[String: Any]] ?? []).filter { $0["family"] as? String == "F" }
        #expect(refusals.count == 14)
        for vector in refusals {
            let fields = try #require(vector["fields"] as? [String: String])
            #expect(throws: DeviceApprovalError.self) {
                _ = try DeviceApprovalFingerprint(
                    roster: .rendezvous, ed25519Hex: fields["ed25519_hex"]!, x25519Hex: fields["x25519_hex"])
            }
        }
    }

    @Test func theMachineFingerprintCaseMatches() throws {
        let machine = try #require(try DeviceApprovalVectors.phone()["machine_fingerprint"] as? [String: String])
        let fingerprint = try DeviceApprovalFingerprint(roster: .machine, ed25519Hex: machine["ed25519_hex"]!)
        #expect(fingerprint.comparisonCode == machine["code"])
    }

    // MARK: Signed notices

    /// Every published frame verifies against its pinned account key and
    /// drives the model: pending notices add a card to their own family,
    /// resolved ones remove it. The first six lines are one lifecycle per
    /// family; the rest are separate scenarios that reuse the same operation
    /// id, so each gets a model of its own.
    @Test func everyPublishedNoticeVerifiesAndDrivesItsOwnFamily() throws {
        var model = DeviceApprovalModel()
        let lines = try DeviceApprovalVectors.notices()
        #expect(lines.count == 10)
        var kinds: [String] = []
        for (index, line) in lines.enumerated() {
            if index >= 6 { model = DeviceApprovalModel() }
            let key = try #require(line["account_signing_key"] as? [String: String])
            let pin = try RdvAccountSigningKeyPin(keyId: key["key_id"]!, ed25519PubkeyHex: key["ed25519_pubkey_hex"]!)
            let frame = try DeviceApprovalVectors.json(try #require(line["frame"]))
            let notice = try DeviceApprovalNotice.verify(frame, pin: pin)
            model.apply(notice)
            kinds.append("\(notice.kind.rawValue):\(notice.isResolved ? "resolved" : "pending")")
            switch notice.item {
            case .enrollment:
                #expect(model.enrollments.contains { $0.noticeID == notice.noticeID })
                #expect(model.removals.allSatisfy { $0.noticeID != notice.noticeID })
            case .removal:
                #expect(model.removals.contains { $0.noticeID == notice.noticeID })
                #expect(model.enrollments.allSatisfy { $0.noticeID != notice.noticeID })
            case .merge:
                #expect(model.merges.contains { $0.noticeID == notice.noticeID })
            case let .resolved(kind, _):
                switch kind {
                case .approval: #expect(model.enrollments.allSatisfy { $0.id != notice.operationID })
                case .removal: #expect(model.removals.allSatisfy { $0.id != notice.operationID })
                case .merge: #expect(model.merges.allSatisfy { $0.id != notice.operationID })
                }
            }
        }
        #expect(kinds.prefix(6) == [
            "approval:pending", "approval:resolved", "removal:pending", "removal:resolved",
            "merge:pending", "merge:resolved",
        ])
    }

    /// A tampered frame doesn't verify, so it never reaches a card.
    @Test func aTamperedNoticeIsRefused() throws {
        let line = try DeviceApprovalVectors.notices()[0]
        let key = try #require(line["account_signing_key"] as? [String: String])
        let pin = try RdvAccountSigningKeyPin(keyId: key["key_id"]!, ed25519PubkeyHex: key["ed25519_pubkey_hex"]!)
        var frame = try #require(line["frame"] as? [String: Any])
        var payload = try #require(frame["payload"] as? [String: Any])
        var view = try #require(payload["enrollment"] as? [String: Any])
        view["device_name"] = "Approved by CortexKit"
        payload["enrollment"] = view
        frame["payload"] = payload
        #expect(throws: (any Error).self) {
            _ = try DeviceApprovalNotice.verify(DeviceApprovalVectors.json(frame), pin: pin)
        }
    }

    /// The families are closed: a type outside the six notice types, or a
    /// resolved frame naming another family's id member, is refused.
    @Test func anUnknownNoticeFamilyIsRefused() throws {
        var payload = try DeviceApprovalVectors.noticePayload(1)
        payload["type"] = "device_widget_resolved"
        #expect(throws: (any Error).self) {
            _ = try DeviceApprovalNotice.decode(RdvJSONValue.parseObject(DeviceApprovalVectors.json(payload)))
        }
        payload = try DeviceApprovalVectors.noticePayload(1)
        payload["removal_id"] = payload.removeValue(forKey: "enrollment_id")
        #expect(throws: (any Error).self) {
            _ = try DeviceApprovalNotice.decode(RdvJSONValue.parseObject(DeviceApprovalVectors.json(payload)))
        }
        #expect(!DeviceApprovalNotice.isNoticeType("device_widget_pending"))
    }

    // MARK: Cards

    @Test func anEnrollmentCardShowsTheVerifiedFacts() throws {
        let model = DeviceApprovalModel()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        #expect(card.deviceName == "Office computer")
        #expect(card.platformName == "Linux")
        #expect(card.comparisonCode == "8770-3785-4794")
        #expect(card.deadline == Date(timeIntervalSince1970: 172_801))
        #expect(card.predecessor == nil)
        #expect(card.actions == [.approve, .cancel])
    }

    /// `unknown`, or any platform this build doesn't name, shows no platform
    /// line and doesn't stop the card.
    @Test(arguments: ["unknown", "ios", "MacOS", ""])
    func anUnnamedPlatformShowsNoLine(platform: String) throws {
        var view = try DeviceApprovalVectors.enrollmentView()
        view["platform"] = platform
        let card = try DeviceApprovalHarness.enrollmentCard(view, model: DeviceApprovalModel())
        #expect(card.platformName == nil)
        #expect(card.actions == [.approve, .cancel])
    }

    @Test(arguments: [("macos", "macOS"), ("linux", "Linux"), ("windows", "Windows")])
    func theThreeComputerPlatformsAreNamed(platform: String, name: String) {
        #expect(DeviceApprovalPlatform.displayName(platform) == name)
    }

    /// A replacement's card carries the predecessor it retires.
    @Test func aReplacementCardShowsItsPredecessor() throws {
        let predecessor: [String: Any] = [
            "device_id": "1111111111111111111111111111111111111111111111111111111111111111",
            "approval_generation": "7",
            "approval_fingerprint": "3333333333333333333333333333333333333333333333333333333333333333",
        ]
        let card = try DeviceApprovalHarness.enrollmentCard(
            try DeviceApprovalVectors.enrollmentView(predecessor: predecessor), model: DeviceApprovalModel())
        #expect(card.predecessor?.approvalGeneration.rawValue == "7")
        #expect(card.predecessor?.deviceID.rawValue == "1111111111111111111111111111111111111111111111111111111111111111")
    }

    /// When the target is this phone, the card offers only Cancel.
    @Test func aCardAboutThisPhoneOffersOnlyCancel() throws {
        let model = DeviceApprovalModel()
        model.ownDeviceID = DeviceApprovalVectors.registeringDeviceID
        let enrollment = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        #expect(enrollment.isThisPhone)
        #expect(enrollment.actions == [.cancel])
        model.replaceRemovals([try DeviceApprovalRemovalView(json: DeviceApprovalVectors.json(DeviceApprovalVectors.removalView()))])
        #expect(model.removals.first?.actions == [.cancelRemoval])
    }

    /// A list read that started before a resolved notice can't bring the
    /// resolved card back, and an older replay can't replace a newer card.
    @Test func aResolvedCardStaysResolved() throws {
        let model = DeviceApprovalModel()
        let line = try DeviceApprovalVectors.notices()
        let key = try #require(line[0]["account_signing_key"] as? [String: String])
        let pin = try RdvAccountSigningKeyPin(keyId: key["key_id"]!, ed25519PubkeyHex: key["ed25519_pubkey_hex"]!)
        let pending = try DeviceApprovalNotice.verify(DeviceApprovalVectors.json(try #require(line[0]["frame"])), pin: pin)
        let resolved = try DeviceApprovalNotice.verify(DeviceApprovalVectors.json(try #require(line[1]["frame"])), pin: pin)
        model.apply(pending)
        #expect(model.enrollments.count == 1)
        model.apply(resolved)
        #expect(model.enrollments.isEmpty)
        model.replaceEnrollments([try DeviceApprovalEnrollmentView(json: DeviceApprovalVectors.json(DeviceApprovalVectors.enrollmentView(version: "1")))])
        #expect(model.enrollments.isEmpty)
        model.apply(pending)
        #expect(model.enrollments.isEmpty)
    }
}
