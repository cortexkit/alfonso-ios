import Foundation

// What a card says. Every type here is the type of the same or nearly the same name in the Rust crate phone-signed, with the
// same members, and its comments there say more. Nothing here is worked out: it's read from the library's reply.
//
// A variant that can carry something comes as an object with one member, which is the form that Swift itself gives an
// enum. So the compiler writes the reading.

extension SignedCard {
    public struct Contents: Decodable, Sendable, Equatable {
        public let id: String
        /// Nil if it can't be read. Then the page says so and offers the no. If `onlyNo` isn't empty, something may be
        /// missing in it.
        public let facts: Facts?
        /// Why no yes is offered. Empty if the card can be allowed.
        public let onlyNo: [OnlyNo]
        /// The ways to say yes, in the order of the contract and not of the card.
        public let choices: [Choice]
        /// The ids of the requests that `choices` is about.
        public let on: [String]
        public let nothingOn: NothingOn?
        public let endsAtMs: Int64?
        public let vaultFirst: VaultFirst?
        public let needs: Needs
        /// A yes is one signature for several things, and its computer has to take that.
        public let signsAList: Bool
        /// The computer says that it does.
        public let takesAList: Bool
    }

    public enum Facts: Decodable, Sendable, Equatable {
        case permission(permission: Permission)
        /// Several that one yes allows together. None may be left out on the page.
        case permissions(permissions: [Permission])
        case settings(settings: Settings)
        case install(install: Install)
        case secretUse(secretUse: SecretUse)
        case vaultAccess(vaultAccess: VaultAccess)
        /// A computer's recovery key for another of the person's computers. All that the page shows of it comes in sentences.
        case recoveryTransfer
    }

    public enum OnlyNo: Decodable, Sendable, Equatable {
        case unreadable(part: String)
        case contradiction(part: String)
        case hiddenCharacters
        case hiddenValue
        case unknownWord(part: String)
        case newerVersion
        case moreThanShown
        /// The card's own choices don't fit what would be signed.
        case choices
        /// A yes needs something besides a signature.
        case needsMore
        case tooManyThings(count: Int)
        case otherComputer
        /// A yes would go to another vault than the one of the computer that has sent the card.
        case otherVault
        case noFonso
    }

    /// Why there's no length to choose although the card can be allowed.
    public enum NothingOn: String, Decodable, Sendable {
        case noneOn = "none_on"
        case noLengthInCommon = "no_length_in_common"
        case notUsable = "not_usable"
    }

    /// What a signature on this card names beside the approval key.
    public enum Needs: String, Decodable, Sendable {
        case onlyTheKey = "only_the_key"
        case pairing, session
    }

    /// The yes has to be at this vault before the card may hear of it.
    public struct VaultFirst: Decodable, Sendable, Equatable {
        /// `fed-computer:` and 32 digits, or nil for the vault of the card's own computer.
        public let vault: String?
    }

    public enum TimeState: String, Decodable, Sendable {
        case open
        /// It was made in the future, so this clock is wrong.
        case checkClock = "check_clock"
        case permissionOver = "permission_over"
        /// No computer would take the permission in any more.
        case deliveryOver = "delivery_over"
        case requestOver = "request_over"
    }

    /// One way to say yes.
    public struct Choice: Decodable, Sendable, Equatable {
        /// What `prepare` takes.
        public let id: String
        /// Nil where no length is signed for the whole.
        public let lasts: Lasts?
        /// On a card with a choice of how long: whether the Fonso's workers may, too.
        public let workers: Bool?
        public let reach: Reach
        /// It reaches further than what the person sees in front of them, so the page asks for a second tap.
        public let reachesFar: Bool
        public let grantID: String?
    }

    public enum Lasts: Decodable, Sendable, Equatable {
        case once, day
        /// An hour from the request on.
        case hour(endsAtMs: Int64)
        case until(endsAtMs: Int64)
        /// An hour from the signature on.
        case hourFromNow
        case untilRevoked, whileInstalled
    }

    public enum Reach: Decodable, Sendable, Equatable {
        /// Every computer of `Permission.computers`.
        case listedComputers
        /// Only at this vault. The list of computers says nothing about the choice.
        case onlyVault(vault: String)
        case thisComputer
        /// An automation's permissions on their computers, its requests only at `Install.vault`.
        case eachPart
    }
}

// MARK: Permissions

extension SignedCard {
    /// Everything but names is taken from the bytes that are signed.
    public struct Permission: Decodable, Sendable, Equatable {
        public let issuer: String
        public let decision: Decision
        public let rows: [Row]
        public let computers: [Computer]
        /// The ids of earlier permissions that end with this one.
        public let replaces: [String]
        /// One, or one for each lasting choice.
        public let records: [Record]
        /// What "once" and "for a day" are about.
        public let request: VaultRequest?
    }

    public enum Decision: String, Decodable, Sendable {
        case install, use
        case installAndUse = "install_and_use"
        case keepExisting = "keep_existing"
    }

    public struct Record: Decodable, Sendable, Equatable {
        public let grantID: String
        public let fleet: String
        public let issuedAtMs: Int64
        public let deliverUntilMs: Int64
        /// Nil: when somebody revokes it.
        public let endsAtMs: Int64?
    }

    public struct Row: Decodable, Sendable, Equatable {
        public let holder: Holder
        public let subject: Subject
        /// Nil: all of the subject.
        public let resource: Resource?
        /// Sets of actions first.
        public let abilities: [Ability]
        /// A yes also lets the computer press the website's sign-in button after it has typed the saved login.
        public let signsIn: Bool
        public let methods: [String]
    }

    public enum Holder: Decodable, Sendable, Equatable {
        case fonso(name: Named, workers: Bool?)
        case project(name: Named)
        case package(name: Named)
        /// Each computer of `Permission.computers`, not only the one that asks.
        case computer
        case automation(automation: Automation)
    }

    public struct Automation: Decodable, Sendable, Equatable {
        public let flowID: String
        public let installID: String
        public let version: Int64
        public let codeHash: String
        public let computer: Computer?
    }

    public struct Subject: Decodable, Sendable, Equatable {
        public enum Kind: String, Decodable, Sendable {
            case bot, connection, package, ability, credential, secret
        }

        public let kind: Kind
        public let name: Named
        public let destination: Destination?
    }

    /// Where a secret may go.
    public enum Destination: Decodable, Sendable, Equatable {
        case key(rules: [Rule], location: String)
        case login(origins: [String])
        case sudo(users: [String], computer: Computer)
    }

    public struct Rule: Decodable, Sendable, Equatable {
        public let host: String
        /// Nil: 443.
        public let port: UInt16?
        /// Empty: every path.
        public let pathPrefix: String
        /// All of it as one text. The page shows this one, because the port is part of what is allowed.
        public let text: String
    }

    public struct Resource: Decodable, Sendable, Equatable {
        public enum Kind: String, Decodable, Sendable {
            case repository, account
            case mailDomain = "mail_domain"
            case host, folder, target, email, website
        }

        public let kind: Kind
        public let key: String
        public let label: String
    }

    public struct Ability: Decodable, Sendable, Equatable {
        public enum Effect: String, Decodable, Sendable { case read, change, send }

        public let effect: Effect
        public let label: String
        public let id: String
        public let digest: String
        /// It stands for several actions at once.
        public let isSet: Bool
    }

    public struct Named: Decodable, Sendable, Equatable {
        /// The signed id.
        public let id: String
        /// What the card calls it, or this phone. It isn't signed.
        public let name: String?
        /// Who says so, in the computer's word or as `this phone`. Empty without a name.
        public let namedBy: String
        /// The page has to show the id. It isn't known here whether this phone knows a Fonso if the app judges that by itself
        /// (`Place.Fonsos.judgedByApp`).
        public let needsID: Bool
    }

    public struct Computer: Decodable, Sendable, Equatable {
        public let machineID: String
        /// As many digits of it as tell it from the others on this card.
        public let shortID: String
        public let name: String?
        public let namedBy: String
        /// The page has to show the short id.
        public let needsID: Bool
    }

    /// The vault's request behind "once" and "for a day".
    public struct VaultRequest: Decodable, Sendable, Equatable {
        public let requestID: String
        /// `fed-computer:` and 32 digits, which isn't a machine id.
        public let vault: String
        public let secretVersion: String
        public let chatOwner: String
        public let chat: String
        public let chatEpoch: UInt64
        public let durations: [String]
        public let endsAtMs: Int64
    }
}

// MARK: What a Fonso, an automation or a program wants from a vault

extension SignedCard {
    public struct SecretUse: Decodable, Sendable, Equatable {
        public let requests: [Request]
    }

    public struct Request: Decodable, Sendable, Equatable {
        public let id: String?
        /// Nil if it can't be read.
        public let says: Use?
        /// Why this one can't be allowed. The others still can.
        public let onlyNo: OnlyNo?
    }

    public struct Use: Decodable, Sendable, Equatable {
        public let wants: Wants
        /// As for a permission's row.
        public let signsIn: Bool
        public let asks: Asker
        /// A yes also covers every worker of the Fonso.
        public let workers: Bool
        public let vault: Vault
        /// `fed-computer:` and 32 digits, if it isn't the vault's own computer.
        public let askedFrom: String?
        public let lengths: [Lasts]
        public let endsAtMs: Int64
    }

    public struct Vault: Decodable, Sendable, Equatable {
        /// `fed-computer:` and 32 digits.
        public let id: String
        public let name: String?
    }

    public struct Asker: Decodable, Sendable, Equatable {
        public let fonso: Named?
        public let part: Part
        public let chatOwner: String
        public let chat: String
        public let chatEpoch: UInt64
    }

    public enum Part: Decodable, Sendable, Equatable {
        case itself, worker
        case other(word: String)
    }

    public enum Wants: Decodable, Sendable, Equatable {
        case secret(name: String, secretVersion: String, goesTo: Destination)
        case sudo(name: String, secretVersion: String, user: String, command: String, folder: String, purpose: String,
                  expects: String, undoable: Undoable)
        /// A program reads the saved password itself. The argument lines are for reading and are no command line.
        case program(name: String, secretVersion: String, program: String, path: String, file: String?, argumentLines: [String],
                     folder: String, purpose: String, expects: String, undoable: Undoable)
        case ssh(key: String, keyVersion: String, fingerprint: String, user: String, host: String, port: UInt16,
                 command: String, folder: String)
    }

    public enum Undoable: String, Decodable, Sendable { case yes, no, unknown }

    public struct Install: Decodable, Sendable, Equatable {
        public let automation: Automation
        public let runsOn: RunsOn
        public let permissions: [InstallPermission]
        public let requests: [InstallRequest]
        /// The vault that the requests are from.
        public let vault: String?
    }

    public enum RunsOn: Decodable, Sendable, Equatable {
        case thisComputer, otherComputer, notKnown
        /// `fed-computer:` and 32 digits.
        case member(id: String)
    }

    public struct InstallPermission: Decodable, Sendable, Equatable {
        public let requestID: String
        public let permission: Permission
    }

    public struct InstallRequest: Decodable, Sendable, Equatable {
        public let id: String
        public let wants: InstallWants
        public let goesTo: Destination
        public let methods: [String]
        public let lasts: Lasts
        public let endsAtMs: Int64
    }

    public enum InstallWants: Decodable, Sendable, Equatable {
        case secret(name: String, secretVersion: String)
        case savedKey(name: String, id: String, keyVersion: String)
        case connection(name: String, provider: String, reference: String)
    }

    public struct VaultAccess: Decodable, Sendable, Equatable {
        public let requestID: String
        public let vault: String?
        public let who: Who
        public let change: VaultChange
        public let changeDigest: String
        public let madeAtMs: Int64
        public let endsAtMs: Int64
    }

    public enum Who: Decodable, Sendable, Equatable {
        /// Anybody can write one.
        case plugin(name: String)
        /// A part of the computer's own software.
        case module(name: String)
    }

    public enum VaultChange: Decodable, Sendable, Equatable {
        case takesIn(askedName: String, label: String?, gets: [VaultGrant])
        case gives(grant: VaultGrant)
    }

    public struct VaultGrant: Decodable, Sendable, Equatable {
        public enum Right: String, Decodable, Sendable { case read, list }

        public let entries: VaultEntries
        public let right: Right
    }

    public enum VaultEntries: Decodable, Sendable, Equatable {
        case one(id: String)
        /// Every entry of it, those of tomorrow included.
        case category(name: String)
    }
}

// MARK: Settings

extension SignedCard {
    public struct Settings: Decodable, Sendable, Equatable {
        public let round: UInt64
        public let unverified: String?
        public let planDigest: String
        public let baseRevision: String
        public let changes: [Change]
        public let effect: TakesEffect?
        public let projects: [String]
        public let policies: [Policy]
        public let starts: [ModuleStart]
        public let files: [File]
        public let safetyLevel: SafetyLevelChange?
        public let replaces: ReplacesUnreadable?
        /// If there's one, the card can only be declined.
        public let notShown: [String]
    }

    public struct Change: Decodable, Sendable, Equatable {
        public let moduleID: String
        public let projectID: String?
        public let path: String
        public let old: Value
        public let new: Value
        public let compared: Compared
        public let oldSource: Source
        public let newSource: Source
        public let applies: Applies
        /// It could take effect at once, but its module holds it back until this happens.
        public let heldUntil: Transition?
    }

    public enum Value: Decodable, Sendable, Equatable {
        case null
        case bool(value: Bool)
        /// In the card's own digits.
        case number(digits: String)
        case text(text: String)
        case list(entries: [Value])
        case object(members: [Member])
        /// Two digests say whether it changes. Nil: nobody can tell.
        case hidden(digest: String?)

        public struct Member: Decodable, Sendable, Equatable {
            public let name: String
            public let value: Value
        }
    }

    public enum Compared: String, Decodable, Sendable {
        case changed, same
        case notKnown = "not_known"
    }

    public enum Source: Decodable, Sendable, Equatable {
        case `default`, user, workspace, project
        case other(word: String)
    }

    public enum Applies: Decodable, Sendable, Equatable {
        case live, moduleRestart, daemonRestart, nextStart, routeRebind, newSessions
        case other(word: String)
    }

    public enum Transition: String, Decodable, Sendable {
        case live
        case moduleRestart = "module_restart"
        case routeRebind = "route_rebind"
        case nextStart = "next_start"
        case daemonRestart = "daemon_restart"
    }

    public struct TakesEffect: Decodable, Sendable, Equatable {
        public let rollsBackTo: String?
        public let modules: [ModuleEffect]
        public let reconciles: Bool
        public let programs: [RollbackProgram]
    }

    public struct ModuleEffect: Decodable, Sendable, Equatable {
        public let moduleID: String
        public let transition: Transition
        public let allTogether: Bool
        public let waitsForStart: Bool
        public let waitsForDaemon: Bool
        public let held: [String]
        public let explanation: String
    }

    public struct RollbackProgram: Decodable, Sendable, Equatable {
        public let moduleID: String
        public let input: String
        public let approvedThen: ProgramFile
        public let onDiskNow: ProgramFile
    }

    public enum ProgramFile: Decodable, Sendable, Equatable {
        case absent
        case file(program: String, sha256: String)
        case other(value: Value)
    }

    public enum Policy: Decodable, Sendable, Equatable {
        case declaration(moduleID: String, entries: [Entry], isNew: Bool, isGone: Bool, reason: String?)
        case ownSettings(entries: [Entry]?, reason: String?)
        case reviewedProgram(moduleID: String, old: String?, new: String?, reason: String?)
        case layerFile(moduleID: String, layer: String, old: FileState, new: FileState)
    }

    public struct Entry: Decodable, Sendable, Equatable {
        public let path: [String]
        public let old: Value?
        public let new: Value?
        public let compared: Compared
    }

    public enum FileState: Decodable, Sendable, Equatable {
        case absent
        case there(sha256: String, bytes: UInt64)
    }

    public struct ModuleStart: Decodable, Sendable, Equatable {
        public let moduleID: String
        public let origin: Source?
        public let programs: [ProgramChange]
        public let changedSinceTarget: Bool
        public let changedSinceActive: Bool
    }

    public struct ProgramChange: Decodable, Sendable, Equatable {
        public let input: String
        public let old: Launch
        public let new: Launch
    }

    public enum Launch: Decodable, Sendable, Equatable {
        case absent
        /// An argument can hold spaces, so the page mustn't join them.
        case program(program: String, arguments: [String])
        case other(value: Value)
    }

    public struct File: Decodable, Sendable, Equatable {
        public enum Operation: String, Decodable, Sendable { case write, adopt, removed }
        public enum Scope: String, Decodable, Sendable { case project, workspace }

        public let moduleID: String
        public let operation: Operation
        public let scope: Scope
        public let scopeID: String
        public let folder: String
        public let file: String
    }

    public struct SafetyLevelChange: Decodable, Sendable, Equatable {
        public let old: SafetyLevel?
        public let new: SafetyLevel
    }

    public enum SafetyLevel: String, Decodable, Sendable { case open, balanced, careful, locked, custom }

    public struct ReplacesUnreadable: Decodable, Sendable, Equatable {
        public let moduleID: String
        public let message: String
        public let path: String?
    }
}
