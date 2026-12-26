import Foundation

/// The steps of the Project page's one change sheet. Each value was checked
/// against the computer, client and project the page is reading.
enum CatalogProjectAction {
    typealias Package = CatalogProjectWire.Package

    struct KindChoice: Equatable {
        /// Nil is the explicit choice of no kind, sent as a null domain.
        let domain: String?
        let title: String
        let isCurrent: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            sameDomain(lhs.domain, rhs.domain) && lhs.title == rhs.title && lhs.isCurrent == rhs.isCurrent
        }
    }

    enum PackTarget: Equatable {
        /// Remove the explicit choice so the project follows its kind's default.
        case followDefault
        case pack(Package)
    }

    struct PackChoice: Equatable {
        /// Nil for the current assignment, which choosing again leaves alone.
        let target: PackTarget?
        /// The installed title, or the package name when there is none.
        let title: String
        let name: String?
        let version: String?
        let scope: String?
        let isCertified: Bool
        let isCurrent: Bool
    }

    /// What a change of kind does to the project's memories.
    enum KindEffect: Equatable {
        /// The project keeps its explicit pack, whose current status stays visible.
        case keepsPack(CatalogProjectModel.Pack)
        /// The proposed kind's default, checked on this computer.
        case uses(Package, affected: Int)
        case stopsSaving
        case unknown
    }

    enum Subject: Equatable {
        case kind(domain: String?, title: String)
        case pack(Package, title: String, scope: String?, isCertified: Bool)
        case followDefault(CatalogProjectWire.Preview.ChosenDefault)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.kind(a, x), .kind(b, y)): sameDomain(a, b) && x == y
            case let (.pack(a, x, s, c), .pack(b, y, t, d)): a == b && x == y && s == t && c == d
            case let (.followDefault(a), .followDefault(b)): a == b
            default: false
            }
        }
    }

    enum Effect: Equatable {
        case kind(KindEffect)
        case count(CatalogProjectWire.Preview.Count)
    }

    /// The assignment a confirmed pack change replaced. Only this open page
    /// remembers it, and returning to it opens a new review.
    enum Former: Equatable {
        case followDefault
        case pack(Package)
    }

    struct Review: Equatable {
        let subject: Subject
        let change: CatalogProjectWire.Change
        let effect: Effect
        /// One key for this decision. Checking a lost reply reuses it; nothing resends it.
        let requestKey: String
        let former: Former?

        var operation: FedOperation {
            switch change {
            case .setDomain: .projectSetDomain
            case .setPack: .projectSetPack
            case .clearPack: .projectClearPack
            }
        }
    }

    enum Finish: Equatable {
        /// The person declined the computer's check. The former choice stays.
        case declined
        /// The computer's facts changed. The page read them again; nothing was written.
        case stale
        case refused(code: String)
        case notSent
        /// The reply was lost and the computer's record doesn't say yet whether it saved.
        case unknown(canCheck: Bool)
        /// The reply didn't identify the change that was asked for.
        case unconfirmed
        /// The preview was refused or lost. A fresh check sends no change.
        case notChecked(PackTarget)
        /// The computer can't name the pack the project would follow instead.
        case noReplacement
    }

    enum Step: Equatable {
        case kinds([KindChoice])
        case packs([PackChoice])
        /// The subject is nil while the computer names the default to follow.
        case checking(Subject?)
        case review(Review)
        /// Waiting for the computer, which asks for the one device check.
        case sending(Review, checkingLostReply: Bool)
        case finished(Finish, subject: Subject?)
    }

    /// Kinds and project IDs compare by their exact bytes, as the computer does.
    static func sameDomain(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (a?, b?): a.utf8.elementsEqual(b.utf8)
        default: false
        }
    }
}
