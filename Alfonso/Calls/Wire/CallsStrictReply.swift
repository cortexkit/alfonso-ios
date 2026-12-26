import Foundation
import SubcFed

enum CallsStrictReply {
    // The routing method shared with voice messages, and the realtime methods,
    // keep the transport's own decoder outside a Calls request.
    @TaskLocal static var inCalls = false

    static func decode(_ body: Data, method: String) throws -> Data? {
        let operation = FedOperation(rawValue: method)
        switch operation {
        case .routeSelect where inCalls:
            _ = try object(body)
            return nil
        case .realtimeToolCall, .realtimeCallReport:
            break
        case .realtimeToken, .realtimeCallStarted, .realtimeCallEnded:
            guard inCalls else { return nil }
        default:
            return nil
        }

        let envelope = try object(body)
        guard envelope.keys.count == 1, case let .object(result)? = envelope["result"] else { throw malformed }
        switch operation {
        case .realtimeCallReport:
            guard case .integer(let seq)? = result["acked_seq"], seq > 0 else { throw malformed }
        case .realtimeToken:
            if let expiry = result["expires_at_ms"] {
                guard case .integer = expiry else { throw malformed }
            }
        default:
            break
        }

        // Keep the strict value through unwrapping: Foundation need not
        // reinterpret the numbers, and no member of a rejected reply escapes.
        do { return try result.jsonData() }
        catch { throw malformed }
    }

    static func object(_ data: Data) throws -> FedJSONObject {
        do { return try FedJSONObject(jsonData: data) }
        catch { throw malformed }
    }

    static var malformed: ManagementCallError {
        ManagementCallError(message: "Unreadable call reply", malformedReply: true)
    }

    static func connectURL(_ value: FedJSONValue?) throws -> URL? {
        guard let value else { return nil }
        guard case let .string(address) = value, address.utf8.count <= 2048,
              let url = URL(string: address, encodingInvalidCharacters: false),
              url.absoluteString.utf8.elementsEqual(address.utf8),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil else { throw malformed }
        return url
    }
}
