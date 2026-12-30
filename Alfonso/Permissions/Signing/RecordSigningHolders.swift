import SignedKit

extension RecordSigning.Content {
    /// Who all of it is for, by the holders that are signed. For a lift that's whose "no" it takes back. What the list says about the
    /// pressed row isn't asked: it could name one Fonso for a refusal of all. SignedKit has put this phone's own names in, and says where
    /// one needs its id.
    var who: PermissionSigningWords.Who {
        let holders = parts.flatMap(\.sentences).map(\.holder)
        guard !holders.isEmpty, !holders.contains(nil) else { return .everybody }
        func called(_ name: SignedCard.Named) -> String { name.needsIDBesideName ? "\(name.shown) ‹\(name.id)›" : name.shown }
        var fonsos: [String: String] = [:]
        var others: Set<PermissionSigningWords.Who> = []
        for case let holder? in holders {
            switch holder {
            // A refusal for a Fonso always covers its workers, too, so that isn't said.
            case let .fonso(name, _): fonsos[name.id] = called(name)
            case let .project(name): others.insert(.project(called(name)))
            case let .package(name): others.insert(.package(called(name)))
            case .computer, .automation: others.insert(.whoever)
            }
        }
        if others.isEmpty, fonsos.count > 1 { return .fonsos(fonsos.count) }
        if others.isEmpty, let name = fonsos.values.first { return .fonso(name) }
        if fonsos.isEmpty, others.count == 1, let one = others.first { return one }
        return .several
    }
}
