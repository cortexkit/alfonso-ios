import Foundation
import SubcClient
import UploaderEnrollment

/// Supplies one short-lived Apple token for an approved enrollment.
protocol AppleTokenSource: Sendable {
    func appleToken(enrollmentToken: EnrollmentToken) async throws -> [UInt8]
}

/// The vault behind this user's installed service. The path is looked up only
/// when a command connects.
struct InstalledVault: EnrollmentTransport, AppleTokenSource {
    private func vault() throws -> DirectVault {
        DirectVault(connectionFile: try InstalledService.connectionFile())
    }

    func connect() async throws -> any EnrollmentConnection {
        try await vault().connect()
    }

    func appleToken(enrollmentToken: EnrollmentToken) async throws -> [UInt8] {
        try await vault().appleToken(enrollmentToken: enrollmentToken)
    }
}

struct DirectVault: EnrollmentTransport, AppleTokenSource {
    let connectionFile: String
    /// How long the vault may take to accept a connection, to open the route
    /// and to answer the request, each counted on its own.
    var timeout: Duration = .seconds(15)

    func connect() async throws -> any EnrollmentConnection {
        try await open()
    }

    func appleToken(enrollmentToken: EnrollmentToken) async throws -> [UInt8] {
        let connection = try await open()
        do {
            let token = try await connection.appleToken(enrollmentToken: enrollmentToken)
            await connection.close()
            return token
        } catch {
            await connection.close()
            throw error
        }
    }

    private func open() async throws -> DirectEnrollmentConnection {
        let connection = DirectEnrollmentConnection()
        // The reply can carry a vault token, so the vault must be on this
        // computer, whatever address the connection file names.
        try await connection.open(connectionFile, options: .init(requireLocalEndpoint: true, timeout: timeout))
        return connection
    }
}

/// Each invocation opens one local management route and sends one request on
/// it. A lost enrollment response must not trigger a second request.
private actor DirectEnrollmentConnection: EnrollmentConnection {
    private typealias SendRequest = (String, VaultWire.Object) throws -> VaultWire.Object
    private var send: SendRequest?
    private var disconnect: (() -> Void)?

    func open(_ file: String, options: SubcClient.ConnectOptions) throws {
        let client = try SubcClient.connect(connectionFilePath: file, options: options)
        do {
            // The service opens a route only for a folder that exists, and an
            // enrollment belongs to no project.
            let route = try client.routeOpenManagementSurface(moduleId: "claustrum", projectRoot: "/",
                harness: UploaderEnrollmentIdentity.consumer, session: UUID().uuidString)
            disconnect = {
                try? client.closeRoute(route)
                client.close()
            }
            send = { method, params in try client.callManagement(route: route, method: method, params: params) }
        } catch {
            client.close()
            throw error
        }
    }

    private func consume() throws -> SendRequest {
        guard let send else { throw VaultWire.Failure.invalidReply }
        self.send = nil
        return send
    }

    func propose(_ proposal: EnrollmentProposal) throws -> String {
        try VaultWire.requestID(consume()("auth.enroll_propose", VaultWire.proposal(proposal)))
    }

    func poll(_ poll: EnrollmentPoll) throws -> EnrollmentPollReply {
        try VaultWire.outcome(consume()("auth.enroll_poll", VaultWire.collection(poll)))
    }

    func appleToken(enrollmentToken: EnrollmentToken) throws -> [UInt8] {
        let reply = try consume()("credential.get_scoped", VaultWire.tokenRead(enrollmentToken))
        return try VaultWire.appleToken(reply, now: Date())
    }

    func close() {
        send = nil
        disconnect?()
        disconnect = nil
    }
}
