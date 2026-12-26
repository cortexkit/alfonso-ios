import Foundation
import SubcFed

struct AccountDeletionRequestReply {
    enum Status: String, Decodable { case pending, erasing }
    enum AppleRevocation: String, Decodable { case offered, ready, none }

    struct Refusal: Error, Equatable {
        let status: Int
        let code: String
    }

    let status: Status
    let appleRevocation: AppleRevocation
    let deletion: FedAccountDeletionView
    let raw: Data

    init(_ body: Data) throws {
        struct Envelope: Decodable {
            let status: Status
            let appleRevocation: AppleRevocation
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let envelope = try decoder.decode(Envelope.self, from: body)
        let object = try RdvJSONValue.parseObject(body)
        guard case let .object(payload)? = object["deletion"] else { throw Refusal(status: 200, code: "malformed_reply") }
        let deletion = try FedAccountDeletionView(json: RdvCanonicalJSON.canonicalize(.object(payload)))
        guard envelope.status.rawValue == deletion.state.rawValue,
              envelope.status == .pending || envelope.appleRevocation == .none
        else { throw Refusal(status: 200, code: "malformed_reply") }
        status = envelope.status
        appleRevocation = envelope.appleRevocation
        self.deletion = deletion
        raw = body
    }
}
