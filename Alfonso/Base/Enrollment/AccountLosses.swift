import Foundation

/// How much of the person's own writing goes when this phone leaves its
/// account. Numbers only: they outlive the deletion, and nobody who holds the
/// phone afterwards should learn a word or a name from them.
package struct AccountLossCounts: Codable, Equatable, Sendable {
    /// Messages and room posts that waited to be sent.
    package var messages = 0
    package var drafts = 0
    package var answers = 0
    package var notes = 0
    package var voiceMessages = 0
    /// Things that left the phone and whose outcome it doesn't know.
    package var onTheWay = 0

    package init(messages: Int = 0, drafts: Int = 0, answers: Int = 0, notes: Int = 0, voiceMessages: Int = 0, onTheWay: Int = 0) {
        self.messages = messages
        self.drafts = drafts
        self.answers = answers
        self.notes = notes
        self.voiceMessages = voiceMessages
        self.onTheWay = onTheWay
    }
}

/// What the phone holds that no computer has, and what it sent without hearing
/// what became of it.
package struct AccountLosses: Equatable, Sendable {
    /// Something that exists only on this phone, so it is lost with the account.
    package enum Lost: Equatable, Sendable {
        case post(text: String)
        /// `to` is the Fonso's name, or nil when the phone doesn't know it.
        case message(to: String?, text: String, files: Int)
        case draft(to: String?, text: String, files: Int)
        case roomDraft(text: String, files: Int)
        case notes(to: String?, count: Int)
        case answer
        case voiceMessages(Int)
    }

    package var lost: [Lost] = []
    package var onTheWay: [ThingOnTheWay] = []

    package var counts: AccountLossCounts {
        var counts = AccountLossCounts(onTheWay: onTheWay.count)
        for item in lost {
            switch item {
            case .post, .message: counts.messages += 1
            case .draft, .roomDraft: counts.drafts += 1
            case .notes(_, let count): counts.notes += count
            case .answer: counts.answers += 1
            case .voiceMessages(let count): counts.voiceMessages += count
            }
        }
        return counts
    }

    package init(lost: [Lost] = [], onTheWay: [ThingOnTheWay] = []) {
        self.lost = lost
        self.onTheWay = onTheWay
    }
}

/// Something the person asked for that left the phone and has no answer yet.
package enum ThingOnTheWay: Hashable, Sendable {
    case approval
    case message(to: String?)
    case post
    case answer, question, parking, openingAgain, dismissal
    case notes(to: String?, count: Int)
    case stoppingReply
    case doNotDisturb(on: Bool)
    case creatingRoom, invitingToRoom, removingFromRoom, leavingRoom, endingRoom, agreeingToPost
    case unmutingNotices, command, permission, savedReset, plan
    case harnessMove, stoppingHarnessMove
    case somethingElse

    /// What a call to a computer does for the person, or nil for one that the
    /// app sends by itself or that only reads.
    package init?(_ operation: FedOperation) {
        guard operation.isMutation else { return nil }
        switch operation {
        case .consentAnswer, .presenceAnswer, .recoveryPasskeySealPhone,
             .projectApproveRootConfirmed, .workspaceApproveRootConfirmed: self = .approval
        case .askPersistAnswer: self = .answer
        case .askRequestClarification: self = .question
        case .askKeepForLater: self = .parking
        case .askReopen: self = .openingAgain
        case .askResolveUserAskChecked: self = .dismissal
        case .sessionStop: self = .stoppingReply
        case .dndSet: self = .doNotDisturb(on: true)
        case .dndClear: self = .doNotDisturb(on: false)
        case .roomsRemove: self = .removingFromRoom
        case .roomsSignal: self = .agreeingToPost
        case .noticeUnmute: self = .unmutingNotices
        case .commandsRun: self = .command
        case .permissionsRevoke, .abilityAccessGrant, .abilityAccessRevoke, .pluginAccessGrant, .policiesSet, .rulesAdd,
             .connectionsToolsApprove, .connectionsAskForAccessSet: self = .permission
        case .runnerHeadFlush: self = .plan
        case .agentSwitchHarness: self = .harnessMove
        case .agentSwitchHarnessCancel: self = .stoppingHarnessMove

        // The stores of messages, posts, notes, room actions, moves, saved
        // resets and vault answers know their own, also after a restart of the app.
        case .sessionEnqueueUserMessage, .roomsPost, .reviewCreate, .reviewRound,
             .roomsCreate, .roomsInvite, .roomsLeave, .roomsAdjourn, .agentMove, .usageUseSavedReset,
             .secretApprove, .accessApprove: return nil

        // The app sends these by itself, or as one step of something that is
        // already counted.
        case .noticeRead, .permissionsWentBackSeen, .presenceReport, .consentKeyRegister, .tapKeyRegister, .fleetRecordPublish, .roomsAck,
             .roomsMarkRead, .roomsDismissRejected, .pushSenderKeyAck, .pageBundle, .secretPhoneKeysRegister, .routeSelect,
             .realtimeToken, .realtimeCallStarted, .realtimeToolCall, .realtimeCallReport, .realtimeCallEnded,
             .headReaderGrant, .headReaderEnd, .attachmentBegin, .attachmentAppend, .attachmentCommit,
             .uploadBegin, .uploadChunk, .uploadFinish, .uploadAbort, .uploadPlace,
             .mediaSubmit, .mediaCancel, .mediaUploadBegin, .mediaUploadAppend, .mediaUploadCommit: return nil

        default: self = .somethingElse
        }
    }

    /// The order on the page.
    package var rank: Int {
        switch self {
        case .approval: 0
        case .message: 1
        case .post: 2
        case .answer: 3
        case .question: 4
        case .parking: 5
        case .openingAgain: 6
        case .dismissal: 7
        case .notes: 8
        case .stoppingReply: 9
        case .doNotDisturb(let on): on ? 10 : 11
        case .creatingRoom: 12
        case .invitingToRoom: 13
        case .removingFromRoom: 14
        case .leavingRoom: 15
        case .endingRoom: 16
        case .agreeingToPost: 17
        case .unmutingNotices: 18
        case .command: 19
        case .permission: 20
        case .savedReset: 21
        case .plan: 22
        case .harnessMove: 23
        case .stoppingHarnessMove: 24
        case .somethingElse: 25
        }
    }
}
