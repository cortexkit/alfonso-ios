import Darwin
import Foundation
import SubcClient

/// A stand-in for the installed service and its vault, on a loopback port of
/// this computer. It performs the real handshake with an invented key, opens
/// any route, and answers each request with `answer`.
final class FakeVault: @unchecked Sendable {
    typealias Object = [String: Any]
    enum Answer { case response(Object), error(Object), silence }
    struct Request { let module: String; let method: String; let params: Object }
    private enum Failure: Error { case io }

    let connectionFile: String
    private let folder: URL
    private let listener: Int32
    private let answer: @Sendable (Request) -> Answer
    private let guardLock = NSLock()
    private var _requests: [Request] = []
    private var _connections = 0
    private static let key = Data(repeating: 7, count: MIN_KEY_LEN)
    private static let daemonID = Data(repeating: 9, count: DAEMON_ID_LEN)

    var requests: [Request] { guardLock.withLock { _requests } }
    var connections: Int { guardLock.withLock { _connections } }

    init(answer: @escaping @Sendable (Request) -> Answer) throws {
        self.answer = answer
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("fake-vault-\(UUID().uuidString)")
        connectionFile = folder.appendingPathComponent("connection.json").path
        listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw Failure.io }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 16) == 0 && getsockname(listener, $0, &length) == 0
            }
        }
        guard bound else { throw Failure.io }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let body: Object = [
            "schema": SCHEMA_VERSION, "wire_version": Int(PROTOCOL_VERSION),
            "endpoints": [["host": "127.0.0.1", "port": Int(UInt16(bigEndian: address.sin_port))]],
            "key": Self.key.map(Int.init), "daemon_id": Self.daemonID.map(Int.init), "pid": 1, "daemon_ver": "test",
        ]
        try JSONSerialization.data(withJSONObject: body).write(to: URL(fileURLWithPath: connectionFile))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: connectionFile)
        Thread.detachNewThread { [self] in
            while true {
                let peer = accept(listener, nil, nil)
                guard peer >= 0 else { return }
                guardLock.withLock { _connections += 1 }
                Thread.detachNewThread { [self] in
                    var one: Int32 = 1
                    setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                    try? serve(peer)
                    close(peer)
                }
            }
        }
    }

    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
        try? FileManager.default.removeItem(at: folder)
    }

    private func read(_ peer: Int32, _ count: Int) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: max(count, 1))
        while data.count < count {
            let got = recv(peer, &buffer, count - data.count, 0)
            guard got > 0 else { throw Failure.io }
            data.append(contentsOf: buffer[..<got])
        }
        return data
    }

    private func write(_ peer: Int32, _ data: Data) throws {
        guard data.withUnsafeBytes({ send(peer, $0.baseAddress, $0.count, 0) }) == data.count else { throw Failure.io }
    }

    private func object(_ data: Data) throws -> Object {
        guard let object = try JSONSerialization.jsonObject(with: data) as? Object else { throw Failure.io }
        return object
    }

    private func readHandshake(_ peer: Int32) throws -> Object {
        let length = try read(peer, 4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        return try object(read(peer, length))
    }

    private func serve(_ peer: Int32) throws {
        let hello = try readHandshake(peer)
        guard let nonce = hello["client_nonce"] as? [Int] else { throw Failure.io }
        let serverNonce = Data(repeating: 0x22, count: NONCE_LEN)
        let proof = computeProof(key: Self.key, domain: SERVER_PROOF_DOMAIN, clientNonce: Data(nonce.map { UInt8($0) }),
                                 serverNonce: serverNonce, daemonId: Self.daemonID)
        let body = try JSONSerialization.data(withJSONObject: [
            "daemon_id": Self.daemonID.map(Int.init), "server_nonce": serverNonce.map(Int.init),
            "server_proof": proof.map(Int.init),
        ])
        try write(peer, Data((0..<4).map { UInt8(truncatingIfNeeded: body.count >> (8 * $0)) }) + body)
        _ = try readHandshake(peer)

        var module = ""
        while true {
            let header = try decodeHeader(read(peer, HEADER_LEN))
            let request = header.len > 0 ? try object(read(peer, Int(header.len))) : [:]
            guard header.ty == .request else { continue }
            func reply(_ type: FrameType, _ body: Object) throws {
                try write(peer, encodeFrame(ty: type, flags: 0, channel: header.channel, epoch: header.epoch,
                                            corr: header.corr, body: JSONSerialization.data(withJSONObject: body)))
            }
            if header.channel == 0 {
                guard request["op"] as? String == "route.open" else {
                    try reply(.response, ["capabilities": [String]()])
                    continue
                }
                // The real service opens a route only for a folder that exists.
                let folder = (request["identity"] as? Object)?["project_root"] as? String ?? ""
                guard folder.hasPrefix("/"), FileManager.default.fileExists(atPath: folder) else {
                    try reply(.error, ["code": "invalid_project_root", "message": "project root does not exist"])
                    continue
                }
                module = (request["target"] as? Object)?["module_id"] as? String ?? ""
                try reply(.response, ["route_channel": 7, "route_epoch": 1])
                continue
            }
            let received = Request(module: module, method: request["method"] as? String ?? "",
                                   params: request["params"] as? Object ?? [:])
            guardLock.withLock { _requests.append(received) }
            switch answer(received) {
            case .response(let body): try reply(.response, body)
            case .error(let body): try reply(.error, body)
            case .silence: continue
            }
        }
    }
}
