import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

extension StoredFedSettingsTests {
    /// A device cannot be relocated to another account by signing in again.
    ///
    /// Registry storage is partitioned by account. A device enrolled into a second one
    /// keeps a perfectly valid credential and simply stops sharing a world with its
    /// peers: both accounts hold a valid record of it, neither can observe the other,
    /// and nothing errors. The device then reports that its peers publish nothing,
    /// indefinitely, which is indistinguishable from the peers being absent.
    struct AccountPinTests {

        /// The account is read from the token's own claims.
        ///
        /// The token is the authority on where this device now belongs — stored
        /// configuration can disagree with it, and only the token routes.
        @Test func theaccountComesFromTheTokenClaims() {
            let token = AccountPinTestsHelpers.token(account: "01KXJJHK4V6DB42W1YAN2XD9QN")
            #expect(AccountClient.accountULID(fromDeviceToken: token) == "01KXJJHK4V6DB42W1YAN2XD9QN")
        }

        /// A malformed token yields no account rather than a wrong one.
        ///
        /// The claims reader does not invent an account when it cannot read one.
        @Test func amalformedTokenYieldsNoAccount() {
            for token in ["", "not-a-token", "...", "a.b", String(repeating: "x", count: 40)] {
                #expect(AccountClient.accountULID(fromDeviceToken: token) == nil,
                        "'\(token.prefix(12))' produced an account")
            }
        }

        /// An enrollment into a DIFFERENT account is refused, and the credential is
        /// never committed.
        ///
        /// Asserts the effect did not happen rather than that an error came back: a
        /// check that persists first and throws afterwards would satisfy any
        /// error-only assertion while leaving the device relocated.
        @Test func adifferentAccountIsRefusedBeforeTheTokenIsStored() throws {
            let preferences = try #require(SharedPreferences.injected)
            var settings = FedSettings.load(preferences: preferences)
            let account = "01KXJJHK4V6DB42W1YAN2XD9QN"
            settings.accountULID = account
            settings.save(preferences: preferences)

            var persisted: [String] = []
            let outcome = Self.outcome(token: AccountPinTestsHelpers.token(account: "01K00000000000000000000E05"))

            #expect(throws: (any Error).self) {
                _ = try AccountClient.complete(outcome, identity: .required(account), preferences: preferences,
                                               protectedDataAvailable: true, persistToken: { persisted.append($0) })
            }
            #expect(persisted.isEmpty, """
                the device token from a foreign account was written to the keychain, so \
                the device is already relocated regardless of the error
                """)
        }

        /// The SAME account is accepted.
        ///
        /// Re-enrolling into one's own account is a legitimate repair — it is how a
        /// device recovers a lost credential — and refusing it would break that.
        @Test func thesameAccountIsAccepted() throws {
            let preferences = try #require(SharedPreferences.injected)
            var settings = FedSettings.load(preferences: preferences)

            let account = "01KXJJHK4V6DB42W1YAN2XD9QN"
            settings.accountULID = account
            settings.save(preferences: preferences)

            var persisted: [String] = []
            let outcome = Self.outcome(token: AccountPinTestsHelpers.token(account: account))
            _ = try AccountClient.complete(outcome, identity: .required(account), preferences: preferences,
                                           protectedDataAvailable: true, persistToken: { persisted.append($0) })
            #expect(persisted.count == 1, "re-enrolling into the same account was refused")
        }

        /// A FIRST enrollment is allowed, because nothing is pinned yet.
        ///
        /// There is no prior account to compare against, and refusing here would make
        /// the device unenrollable.
        @Test func afirstEnrollmentIsAllowed() throws {
            let preferences = try #require(SharedPreferences.injected)
            let account = "01K00000000000000000000E06"

            var persisted: [String] = []
            let outcome = Self.outcome(token: AccountPinTestsHelpers.token(account: account))
            _ = try AccountClient.complete(outcome, identity: .required(account), preferences: preferences,
                                           protectedDataAvailable: true, persistToken: { persisted.append($0) })
            #expect(persisted.count == 1, "a first enrollment was refused")
        }

        static func token(account: String) -> String {
            let claims = #"{"account_id":"\#(account)","token_id":"t","token_version":"1"}"#
            let encoded = Data(claims.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return "\(encoded).signature"
        }

        static func outcome(token: String) -> AccountClient.EnrollmentOutcome {
            AccountClient.EnrollmentOutcome(
                deviceToken: token, tokenExpiresAtMs: nil,
                accountSigningKey: nil, registrySnapshot: nil)
        }
    }

    /// Settings preserve the namespace that locates pending transport state,
    /// even when the stored settings predate the explicit computer list.
    ///
    /// Every test here replaces the shared settings and computer-list entries,
    /// which is why this suite sits under `StoredFedSettingsTests`.
    struct FedSettingsToleranceTests {

        private static let peerKey = String(repeating: "ab", count: 32)

        /// Runs a body against a given stored settings blob and no saved
        /// computer list, then puts the real entries back.
        private func withStoredSettings(_ blob: Data, _ body: () throws -> Void) rethrows {
            let defaults = SharedPreferences.current.legacy
            let keys = [FedSettings.defaultsKey, FedSettings.unreadableBackupKey,
                        PairedComputerList.defaultsKey, PairedComputerList.unreadableBackupKey,
                        ComputerMachineIDs.defaultsKey]
            let originals = keys.map { defaults.object(forKey: $0) }
            defer {
                for (key, original) in zip(keys, originals) { defaults.set(original, forKey: key) }
            }
            for key in keys { defaults.removeObject(forKey: key) }
            defaults.set(blob, forKey: FedSettings.defaultsKey)
            try body()
        }

        /// A pin update must not move the folder that holds pending transport state.
        @Test func anOlderBlobsNamespaceSurvivesAPinUpdate() throws {
            let older = Data("""
                {"peerPublicKeyHex":"\(Self.peerKey)","port":"7443","peerIdentity":"studio",
                 "accountSigningPubkeyHex":""}
                """.utf8)
            try withStoredSettings(older) {
                let loaded = FedSettings.load()
                #expect(loaded.stateStoreNamespace == "studio", """
                    the store folder lost the name it had, which strands the stored \
                    connection state
                    """)
                AccountClient.persistAccountPin(
                    fromDeviceToken: AccountPinTestsHelpers.token(account: "01KXJJHK4V6DB42W1YAN2XD9QN"))

                let after = FedSettings.load()
                #expect(after.accountULID == "01KXJJHK4V6DB42W1YAN2XD9QN")
                #expect(after.stateStoreNamespace == "studio")
            }
        }

        /// The namespace survives the exact bytes a pre-list build stored.
        ///
        /// Captured on 2026-10-16 from the preferences of a simulator paired with
        /// a real computer; only the computer's key is replaced. The phone's own
        /// settings were written by the same builds, so they hold these seven
        /// fields, with the account pins filled in.
        @Test func aCapturedPreListBlobKeepsItsNamespace() throws {
            let captured = Data(#"{"port":"7841","useLiveLogin":false,"peerPublicKeyHex":"5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e","accountSigningPubkeyHex":"","peerIdentity":"home-mac","accountULID":"","accountKeyId":""}"#.utf8)
            try withStoredSettings(captured) {
                let settings = FedSettings.load()
                #expect(settings.stateStoreNamespace == "home-mac")

                settings.save()
                let saved = try #require(SharedPreferences.current.legacy.data(forKey: FedSettings.defaultsKey))
                let fields = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
                #expect(fields["useLiveLogin"] == nil)
                #expect(fields["stateStoreNamespace"] as? String == "home-mac")
                #expect(FedSettings.load() == settings, "a save changed the settings it was given")
            }
        }

        /// A blob that never named its computer keeps the default folder name.
        @Test func anUnnamedComputerKeepsTheDefaultFolderName() throws {
            let older = Data(#"{"peerPublicKeyHex":"\#(Self.peerKey)","port":"7443"}"#.utf8)
            try withStoredSettings(older) {
                #expect(FedSettings.load().stateStoreNamespace == FedSettings.legacyPeerLabel)
            }
        }

        /// Settings that cannot be read at all are not replaced by a pin update.
        ///
        /// The update would save defaults over bytes a later build, or a person,
        /// might still recover the pins and the store folder's name from.
        @Test func unreadableSettingsAreNotOverwrittenByAPinUpdate() throws {
            let unreadable = Data(#"{"accountULID":42,"stateStoreNamespace":"studio"}"#.utf8)
            try withStoredSettings(unreadable) {
                AccountClient.persistAccountPin(
                    fromDeviceToken: AccountPinTestsHelpers.token(account: "01KXJJHK4V6DB42W1YAN2XD9QN"))
                AccountClient.forgetAccountPin()

                #expect(SharedPreferences.current.legacy.data(forKey: FedSettings.defaultsKey) == unreadable, """
                    a pin update saved over settings it could not read
                    """)
            }
        }

        /// Settings loaded from unreadable bytes equal any other value holding the
        /// same fields.
        ///
        /// Whether a value came from an unreadable store is bookkeeping for `save`,
        /// not a setting, so it must not make identical settings compare unequal.
        @Test func settingsFromUnreadableBytesEqualTheSameFields() throws {
            let unreadable = Data(#"{"accountULID":42}"#.utf8)
            try withStoredSettings(unreadable) {
                var loaded = FedSettings.load()
                loaded.accountULID = "01KXJJHK4V6DB42W1YAN2XD9QN"
                loaded.accountKeyId = "k1"
                var other = FedSettings()
                other.accountULID = "01KXJJHK4V6DB42W1YAN2XD9QN"
                other.accountKeyId = "k1"

                // Proves the loaded value still carries the unreadable marker.
                loaded.save()
                try #require(SharedPreferences.current.legacy.data(forKey: FedSettings.defaultsKey)
                             == unreadable, "the loaded value no longer carries the marker")

                #expect(loaded == other, """
                    two values with identical settings compared unequal because one \
                    was loaded from unreadable bytes
                    """)
            }
        }

        /// A save from the settings screen goes ahead over unreadable settings, and
        /// keeps the unreadable bytes aside rather than discarding them.
        @Test func aSaveFromTheSettingsScreenReplacesUnreadableSettingsButKeepsThem() throws {
            let unreadable = Data(#"{"accountULID":42}"#.utf8)
            try withStoredSettings(unreadable) {
                var settings = FedSettings.load()
                settings.accountKeyId = "k1"
                settings.save(replacingUnreadable: true)

                #expect(FedSettings.load().accountKeyId == "k1",
                        "settings entered by hand could never be saved")
                #expect(SharedPreferences.current.legacy.data(forKey: FedSettings.unreadableBackupKey)
                        == unreadable, "the unreadable settings were discarded")
            }
        }

        /// A computer list this build can't read is kept aside when a new list is
        /// saved over it.
        @Test func anUnreadableComputerListIsKeptAsideBySave() throws {
            try withStoredSettings(Data("{}".utf8)) {
                let unreadable = Data(#"[{"peerPublicKeyHex":42}]"#.utf8)
                SharedPreferences.current.legacy.set(unreadable, forKey: PairedComputerList.defaultsKey)
                #expect(PairedComputerList.load().isEmpty)

                PairedComputerList.save([PairedComputer(peerPublicKeyHex: Self.peerKey, name: "studio")])
                #expect(SharedPreferences.current.legacy.data(forKey: PairedComputerList.unreadableBackupKey)
                        == unreadable, "the unreadable computer list was discarded")
                #expect(PairedComputerList.load().map(\.name) == ["studio"])
            }
        }

        /// A computer's machine ID is remembered by its key, the same ID again
        /// changes nothing, and saving a list without the computer forgets its
        /// ID while a computer still paired keeps its own.
        @Test func machineIDsFollowTheComputersInTheList() throws {
            try withStoredSettings(Data("{}".utf8)) {
                let other = String(repeating: "cd", count: 32)
                let studioID = "0123456789abcdef0123456789abcdef"
                let vmID = "fedcba9876543210fedcba9876543210"
                // The test's own sender key store, bound for every test in
                // this suite, so recording never writes the shared item.
                let senderKeys = PushSenderKeyStore.current
                try #require(senderKeys.serviceForTesting != PushSenderKeyStore.service,
                             "no test store is bound, so this test would write the shared item")
                // What an earlier pairing of a computer left behind goes when it's paired, so both are paired first.
                PairedComputerList.save([PairedComputer(peerPublicKeyHex: Self.peerKey, name: "studio"),
                                         PairedComputer(peerPublicKeyHex: other, name: "vm")])
                #expect(ComputerMachineIDs.record(studioID, forComputer: Self.peerKey, senderKeys: senderKeys))
                #expect(!ComputerMachineIDs.record(studioID, forComputer: Self.peerKey, senderKeys: senderKeys),
                        "the same ID counted as a change")
                ComputerMachineIDs.record(vmID, forComputer: other, senderKeys: senderKeys)
                #expect(ComputerMachineIDs.load() == [Self.peerKey: studioID, other: vmID])

                PairedComputerList.save([PairedComputer(peerPublicKeyHex: other, name: "vm")])
                #expect(ComputerMachineIDs.load() == [other: vmID],
                        "a removed computer's ID was kept, or a paired one's was dropped")
                let kept = try senderKeys.computers().map(\.computerID)
                #expect(kept == [other], "saving the list didn't prune the bound store")
            }
        }

        /// The primary computer, whose client is the fallback where nothing
        /// names a computer, is the first with a whole key, and two spellings
        /// of one key are one computer.
        @Test func theAppReadsTheFirstWholeComputer() {
            let partial = PairedComputer(peerPublicKeyHex: "abab", name: "typing")
            let whole = PairedComputer(peerPublicKeyHex: Self.peerKey, name: "studio")
            #expect(PairedComputerList.primary(of: [partial, whole]) == whole)
            #expect(PairedComputerList.primary(of: [partial]) == nil)
            #expect(PairedComputer(peerPublicKeyHex: " " + Self.peerKey.uppercased(), name: "x").id
                    == Self.peerKey)
        }
    }

    /// A device carrying no pin can still be repaired.
    ///
    /// Before its first account enrollment a device has no pin. Refusing that state
    /// would make both initial enrollment and operator repair unreachable.
    struct AccountPinRepairTests {

        /// An unpinned device may enroll into any account, and the account it lands in
        /// becomes the pin.
        @Test func anunpinnedDeviceCanEnrollAndIsThenPinned() throws {
            let preferences = try #require(SharedPreferences.injected)

            let account = "01KXJJHK4V6DB42W1YAN2XD9QN"
            var persisted: [String] = []
            _ = try AccountClient.complete(
                AccountPinTests.outcome(token: AccountPinTestsHelpers.token(account: account)),
                identity: .required(account), preferences: preferences,
                protectedDataAvailable: true, persistToken: { persisted.append($0) })

            #expect(persisted.count == 1, "an unpinned device was refused, so no repair is possible")
            #expect(FedSettings.load(preferences: preferences).accountULID == account, """
                the account was not recorded after enrollment, so the device remains \
                movable by the next sign-in
                """)
        }

        /// The pin is written once and not overwritten by a later enrollment.
        ///
        /// If a later enrollment could rewrite it, the refusal would be decorative: a
        /// device would move accounts and then adopt the new one as its pin.
        @Test func thepinIsNotOverwrittenByALaterEnrollment() throws {
            let preferences = try #require(SharedPreferences.injected)
            var settings = FedSettings.load(preferences: preferences)

            let original = "01KXJJHK4V6DB42W1YAN2XD9QN"
            settings.accountULID = original
            settings.save(preferences: preferences)

            AccountClient.persistAccountPin(
                fromDeviceToken: AccountPinTestsHelpers.token(account: "01K00000000000000000000E05"), preferences: preferences)
            #expect(FedSettings.load(preferences: preferences).accountULID == original, """
                a second enrollment rewrote the account pin, so the device adopts whichever \
                account it last signed into and the refusal can never fire
                """)
        }
    }

    /// The account refusal can be escaped by the operator.
    ///
    /// The pin records whichever account the FIRST enrollment reached, which is not
    /// necessarily the correct one. A device that first enrolled into the wrong account
    /// records that account as authoritative, and the refusal then blocks the very
    /// enrollment that would repair it — a guard that can lock in the state it exists to
    /// prevent.
    struct AccountPinEscapeTests {

        /// Forgetting clears the pin, so a later enrollment may land anywhere.
        @Test func forgettingClearsThePin() throws {
            let preferences = try #require(SharedPreferences.injected)
            var settings = FedSettings.load(preferences: preferences)

            settings.accountULID = "01K00000000000000000000E07"
            settings.save(preferences: preferences)

            AccountClient.forgetAccountPin(preferences: preferences)
            #expect(FedSettings.load(preferences: preferences).accountULID.isEmpty, """
                the account survived a forget, so a device pinned to the wrong account \
                cannot be repaired from the app
                """)
        }

        /// After forgetting, an enrollment into a different account succeeds.
        ///
        /// The point of the escape is not the empty field, it is that the blocked path
        /// opens again — asserted through the same entry point the refusal guards.
        @Test func adifferentAccountIsAcceptedAfterForgetting() throws {
            let preferences = try #require(SharedPreferences.injected)
            var settings = FedSettings.load(preferences: preferences)

            settings.accountULID = "01K00000000000000000000E07"
            settings.save(preferences: preferences)
            AccountClient.forgetAccountPin(preferences: preferences)

            var persisted: [String] = []
            _ = try AccountClient.complete(
                AccountPinTests.outcome(token: AccountPinTestsHelpers.token(account: "01KXJJHK4V6DB42W1YAN2XD9QN")),
                identity: .required("01KXJJHK4V6DB42W1YAN2XD9QN"), preferences: preferences,
                protectedDataAvailable: true, persistToken: { persisted.append($0) })
            #expect(persisted.count == 1, "the repair enrollment was still refused after forgetting")
        }

        /// A separate explanation and confirmation protect the action.
        ///
        /// The hosted navigation test drives that boundary with an injected action.
        /// This scan checks the live action is connected to the existing repair.
        @Test func thecontrolIsReachableAndConfirmed() throws {
            let source = try Self.read("Alfonso/Diagnostics/DiagnosticsRepairPages.swift")
            #expect(source.contains("allowDifferentAccount: { AccountClient.forgetAccountPin() }"), """
                nothing on the connection screen can clear a wrong account, so the refusal \
                is inescapable from the app
                """)
            #expect(source.contains("add(.allowDifferentAccount, .allowDifferentAccount)"))
            #expect(source.contains("onNavigate(.repairExplanation(action))"))
            #expect(source.contains("menu.action(prompt.confirm) { [weak self] in self?.confirm() }"))
            #expect(source.contains("case .allowDifferentAccount:\n            allowedDifferentAccount = access.allowDifferentAccount?()"))
        }

        private static func read(_ path: String) throws -> String {
            let url = TestFolders.repository
                .appendingPathComponent(path)
            let source = try String(contentsOf: url, encoding: .utf8)
            try #require(!source.isEmpty, "scanned nothing at \(path)")
            return source
        }
    }
}
