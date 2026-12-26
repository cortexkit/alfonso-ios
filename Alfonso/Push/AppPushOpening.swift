import CryptoKit
import Foundation

/// Opens a sealed push in the app's own handlers: a silent push, which never
/// reaches the notification extension, and an alert arriving while the app is
/// in the foreground.
///
/// Kept apart from the UIKit callbacks so the decision can be tested with the
/// producer's envelopes; the callbacks only act on the outcome.
enum AppPushOpening {
    enum Outcome: Equatable, Sendable {
        /// The payload opened and passed every check that applies to it.
        case opened(Data, verifiedComputerID: String?)
        /// A push that was refused, with the extension stage naming
        /// why (`PushExtensionStage`).
        case refused(String)
        /// Nothing could open it: no key, a damaged blob, an unknown version.
        case unopenable
    }

    /// Refuses unsigned version 1 payloads. A version 2 push opens only with a
    /// stored computer's sender key and is then checked
    /// by `AuthenticatedPushGate`: its machine ID, its stamp, and, when
    /// `requestIdentifier` is given, its collapse id.
    static func open(
        _ blob: Data,
        sealingKeys: () throws -> [Curve25519.KeyAgreement.PrivateKey],
        senderComputers: () throws -> [PushSenderComputer],
        marks: PushReplayMarks?,
        requestIdentifier: String? = nil,
        rule: PushReplayMarks.Rule = .strictlyNewer,
        failureRecord: PushFailureRecord? = nil
    ) -> Outcome {
        failureRecord?.readEnvelope(blob)
        switch blob.first {
        case SealedPushPayload.baseModeVersion:
            return .refused(PushExtensionStage.unsignedRefused)
        case let version? where SealedPushPayload.signedVersions.contains(version):
            break
        default:
            return .unopenable
        }
        guard let keys = try? sealingKeys() else { return .unopenable }
        let opened: AuthenticatedPushOpener.Opened
        do {
            guard let computers = try? senderComputers() else { return .unopenable }
            opened = try AuthenticatedPushOpener.open(blob, trying: keys, senders: computers)
        } catch let refusal as AuthenticatedPushRefusal {
            return .refused(refusal.stage)
        } catch {
            return .unopenable
        }
        failureRecord?.readKind(inPlaintext: opened.plaintext)
        do {
            _ = try AuthenticatedPushGate.check(
                opened, requestIdentifier: requestIdentifier, marks: marks, rule: rule)
        } catch {
            return .refused(error.stage)
        }
        return .opened(opened.plaintext, verifiedComputerID: opened.sender.routeComputerID)
    }
}
