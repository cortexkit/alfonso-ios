import CryptoKit
import Foundation

extension AppStores {
    var tokenRenewal: DeviceTokenRenewal {
        store {
            let tokens = DeviceTokenStore(in: self)
            return DeviceTokenRenewal(
                client: DeviceTokenRenewalClient(deletionGate: accountDeletionGate), load: { tokens.load() },
                replace: { try tokens.replace(expected: $0, with: $1) },
                sign: { [keychain] in try await DeviceKeys.ed25519PrivateKey(in: keychain).signature(for: $0) },
                stateStore: RenewalStateStore(defaults: settings),
                leaveAccount: { [accountDeletionGate] in accountDeletionGate.reportRemoved($0, generation: $1) })
        }
    }

    /// Whether this phone may keep copies of what the computers hold. After it
    /// was removed from the account the computers can go on answering until
    /// they have heard of it, and nothing of that may reach the disk again.
    var mayKeepCopies: @Sendable () -> Bool {
        let tokens = DeviceTokenStore(in: self), renewals = RenewalStateStore(defaults: settings)
        return { [accountDeletionGate] in
            accountDeletionGate.reason?.isRemoval != true && !renewals.isRemoved { tokens.load() }
        }
    }

    /// Closes the latch for a phone that an earlier build found removed and left
    /// as it was. Which device removed it was never kept, so the page only says
    /// that it was.
    func leaveAccountIfRemovedEarlier() {
        let token = DeviceTokenStore(in: self).load()
        guard RenewalStateStore(defaults: settings).recordsRemoval(of: token) else { return }
        accountDeletionGate.reportRemoved(.removedHere)
    }

    /// Starts over on a phone that got this app's settings in another phone's
    /// backup. iOS leaves the keys on the phone that made them, so none of the
    /// computers in the list knows this one, and each would seem to be away for
    /// good. Call it before anything has made this phone a key of its own.
    func startOverOnAnotherPhone() {
        guard !accountDeletionGate.isDeleted, !PairedComputerList.load(preferences: sharedPreferences).isEmpty,
              DeviceKeys.areMissing(in: keychain.calls) else { return }
        accountDeletionGate.reportRemoved(.newPhone)
    }

    /// The account service as this container's own stores call it.
    private var accountClient: AccountClient {
        let tokens = DeviceTokenStore(in: self), preferences = sharedPreferences
        return AccountClient(
            deletionGate: accountDeletionGate, installedDeviceBearer: { tokens.load() },
            pinnedAccountID: { FedSettings.load(preferences: preferences).accountULID },
            existingDeviceKey: { [keychain] in try await keychain.phoneKeys().existingNoisePublicKey() },
            preferences: preferences, keychain: keychain)
    }

    @MainActor var accountDeletion: AccountDeletionCenter {
        mainStore {
            AccountDeletionCenter(
                calls: AccountDeletionCalls(transport: accountClient, bearer: { [tokens = DeviceTokenStore(in: self)] in tokens.load() }),
                marker: places.accountDeletionNotice, retained: places.accountDeletionView,
                accountID: { DeviceTokenStore(in: self).load().flatMap(AccountClient.accountULID(fromDeviceToken:)) })
        }
    }
}
