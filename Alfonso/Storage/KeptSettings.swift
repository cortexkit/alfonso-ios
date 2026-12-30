import Foundation

/// The settings that stay when this phone leaves its account. Everything else
/// the app has written goes, so a setting that a later version adds goes too
/// until it is listed here.
enum KeptSettings {
    /// Each key with the reason why it stays.
    static let reasons: [String: String] = [
        "appAppearance": "Light or dark is the person's taste.",
        "hapticsEnabled": "Whether the phone vibrates is the person's taste.",
        "avatar.robotsOnAgentPages": "Whether Fonsos move on their pages is the person's taste.",
        "chat.sendEffect.isOn": "How a sent message moves is the person's taste.",
        "chat.sendEffect.colour": "How a sent message moves is the person's taste.",
        "chat.sendEffect.landingTime": "How a sent message moves is the person's taste.",
        "chatLevels.workNotesInPlace": "That changed chat levels have once taken over a new default. It holds nothing else.",
        "chatLevels.workerTranscriptDetail": "How much worker chats show. It holds a level, not whose chats they were.",
        "attention.tab": "The bell's open tab is one of a few fixed words.",
        "attention.order": "The bell's order is one of a few fixed words.",
        "agentDetails.tab": "The details page's open tab is one of a few fixed words.",
        "agentDetails.workFilter": "A kind of work, such as Masons. It names no work and no Fonso.",
        "agentPage.tab": "The Fonso page's open tab is one of a few fixed words.",
        "rich-ui-treats-unstamped-as-rich": "A developer's switch for drawing replies.",
        "tapKeyDeletionOwed": "Says that a key still has to be deleted. Forgetting it would keep the key.",
        "account.cortexkit-key-list": "CortexKit's public keys, the same for every account. An older list could bring back a key that was taken away.",
        "account-deletion.terminal": "Holds the app back until it has left the account.",
        "account-deletion.deleted-ids": "Accounts that no longer exist are never accepted again. The one left now isn't added.",
        "account-deletion.last-latched-at": "What was shared before this moment isn't sent under the next account.",
        "account-removal.reason": "What the sign-in page says. It names nobody.",
        "account-removal.losses": "What the sign-in page says was lost, in numbers only.",
    ]

    /// The account's pins and the paired computers. The keys of each computer
    /// are deleted with its entry in that list, so the lists go only after them.
    static let pins: Set<String> = [
        PairedComputerList.defaultsKey, PairedComputerList.unreadableBackupKey,
        FedSettings.defaultsKey, FedSettings.unreadableBackupKey,
    ]

    /// iOS and its frameworks keep settings of their own beside the app's.
    private static let systemPrefixes = ["Apple", "NS", "UI", "WebKit", "com.apple."]

    static func stays(_ key: String) -> Bool {
        reasons[key] != nil || systemPrefixes.contains { key.hasPrefix($0) }
    }

    /// Removes every setting of the account. What `defaults` answers for iOS
    /// itself is among the keys too, but removing one of those changes nothing.
    static func forgetTheRest(in defaults: UserDefaults, sparing spared: Set<String> = []) {
        for key in defaults.dictionaryRepresentation().keys where !stays(key) && !spared.contains(key) {
            defaults.removeObject(forKey: key)
        }
    }
}
