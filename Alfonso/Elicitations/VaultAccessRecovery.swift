/// The transport may give a retry a different effect id. A non-send verdict
/// for that retry says nothing about an earlier effect for the same envelope.
struct VaultAccessRecovery {
    struct Effect: Equatable {
        let id: String
        let replay: Bool
    }

    let signed: VaultAccessApproval.Signed
    var effects: [Effect] = []
    var possiblyDeliveredWithoutEffect = false
    var lastRefusal: VaultAccessRefusal?

    mutating func rememberUnknown(effect: String?, replay: Bool) {
        if let effect {
            let tracked = Effect(id: effect, replay: replay)
            if !effects.contains(tracked) { effects.append(tracked) }
        } else {
            possiblyDeliveredWithoutEffect = true
        }
    }

    var hasUnresolvedDelivery: Bool { possiblyDeliveredWithoutEffect || !effects.isEmpty }
}
