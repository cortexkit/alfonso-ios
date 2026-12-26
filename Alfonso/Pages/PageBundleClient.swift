import Foundation

/// Prefrontal's reply to `page.bundle`: the manifest artifact it sealed for an
/// HTML file or question attachment, and a summary of what went in.
struct PageBundleReply: Equatable, Sendable {
    /// The manifest artifact's id. The page is rendered only from that
    /// manifest (`PageManifest.load`).
    let bundle: String
    /// The manifest key of the page itself.
    let entry: String
    /// How many files the bundle holds.
    let files: Int
    /// How many bytes those files hold in all.
    let bytes: Int
    let omitted: [PageOmission]
    /// Whether prefrontal handed back a bundle it had already sealed for this page,
    /// because the page and its files were unchanged since then.
    let reused: Bool

    /// The request body: exactly `{harness, session, path}`. `harness` and
    /// `session` name the agent whose page it is, whose own file access reads
    /// it, and `path` is the page as the agent wrote it. The body goes out as
    /// built (`FedManagementClient.identityFreeOperations`), with nothing of
    /// this device's added.
    static func requestParams(harness: String, session: String, path: String) -> [String: any Sendable] {
        ["harness": harness, "session": session, "path": path]
    }

    /// Both inline and stored attachments belong to the question's single
    /// attachment list. Prefrontal checks that membership before sealing the page.
    static func requestParams(ask: String, attachment: AskAttachmentRef) -> [String: any Sendable] {
        let artifact: String
        switch attachment {
        case let .inline(index): artifact = String(index)
        case let .artifact(id): artifact = id
        }
        return ["ask": ask, "artifact": artifact]
    }

    /// An HTML artifact from the person's Artifacts list is named by its id
    /// alone: exactly `{artifact}`. Prefrontal admits this form only from the
    /// person's own apps, by the route the request arrives on.
    static func requestParams(listedArtifact id: String) -> [String: any Sendable] {
        ["artifact": id]
    }

    /// Decodes `{bundle, entry, files, bytes, omitted: [{path, reason}],
    /// reused}`, the `result` of prefrontal's reply. Unknown fields are ignored; a
    /// missing field or one of the wrong type refuses the reply.
    ///
    /// A body with a top-level `code` is prefrontal's refusal rather than a bundle,
    /// and is thrown as the `PageBundleRefusal` that code names. The live
    /// client normally throws refusals before any body is returned, but a
    /// refusal handed back as a body must not read as a broken reply.
    static func decode(_ data: Data) throws -> PageBundleReply {
        let method = FedOperation.pageBundle.rawValue
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ManagementCallError(message: "\(method): reply is incomplete")
        }
        if let code = root["code"] as? String { throw PageBundleRefusal(code: code) }
        guard let bundle = root["bundle"] as? String, PageManifest.isArtifactID(bundle),
              let entry = root["entry"] as? String,
              let files = integer(root["files"]), files >= 0,
              let bytes = integer(root["bytes"]), bytes >= 0,
              let rawOmitted = root["omitted"] as? [Any],
              let reused = boolean(root["reused"])
        else { throw ManagementCallError(message: "\(method): reply is incomplete") }
        var omitted: [PageOmission] = []
        for value in rawOmitted {
            guard let omission = PageOmission(json: value) else {
                throw ManagementCallError(message: "\(method): an omitted file is incomplete")
            }
            omitted.append(omission)
        }
        return PageBundleReply(
            bundle: bundle, entry: entry, files: files, bytes: bytes, omitted: omitted, reused: reused)
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number.doubleValue)
    }

    /// A JSON `true` or `false`. JSONSerialization hands back NSNumber for
    /// both booleans and numbers, so a plain `as? Bool` would also accept 0
    /// and 1.
    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

/// Why prefrontal wouldn't bundle a page, keyed by its refusal code. Each has a
/// plain sentence for the reader; a code this build doesn't know reads as a
/// generic refusal.
enum PageBundleRefusal: Error, Equatable, Sendable, LocalizedError {
    case sessionUnknown
    case noPageProvider
    case entryUnreadable
    case entryTooLarge
    case entryNotHTML
    /// The agent's session has no live route for its file tools.
    case sessionNotBound
    case sessionRouteAmbiguous
    /// The computer is already making several pages. Never retried on its
    /// own: the reader is told to try again in a moment.
    case busy
    /// A file's bytes didn't match what the agent's file reader reported
    /// when it listed the page, or reading one of them failed part way.
    case collectMismatch
    /// The agent's file reader couldn't keep a copy of the page to read from.
    case snapshotUnavailable
    /// The request didn't have the shape prefrontal or the agent's file reader
    /// expects.
    case invalidRequest
    /// The agent's file reader refused the computer itself as a caller.
    case pageCallerRefused
    /// Prefrontal makes pages only for the phone paired with it, over its
    /// attested route, and didn't see this request arrive that way.
    case operatorCarrierRequired
    /// Prefrontal opens a listed artifact as a page only for the person's own
    /// apps, and didn't see this request come from one.
    case operatorRequired
    case askNotFound
    /// The listed artifact isn't on the computer anymore.
    case artifactNotFound
    case artifactNotByteBacked
    case artifactNotOnAsk
    case other(code: String)

    init(code: String) {
        switch code {
        case "session_unknown": self = .sessionUnknown
        case "no_page_provider": self = .noPageProvider
        case "entry_unreadable": self = .entryUnreadable
        case "entry_too_large": self = .entryTooLarge
        case "entry_not_html": self = .entryNotHTML
        case "session_not_bound": self = .sessionNotBound
        case "session_route_ambiguous": self = .sessionRouteAmbiguous
        case "busy": self = .busy
        case "collect_mismatch": self = .collectMismatch
        case "snapshot_unavailable": self = .snapshotUnavailable
        case "invalid_request": self = .invalidRequest
        case "page_caller_refused": self = .pageCallerRefused
        case "operator_carrier_required": self = .operatorCarrierRequired
        case "ask_not_found": self = .askNotFound
        case "artifact_not_found": self = .artifactNotFound
        case "operator_required": self = .operatorRequired
        case "artifact_not_byte_backed", "entry_not_byte_backed": self = .artifactNotByteBacked
        case "artifact_not_on_ask", "foreign_artifact", "index_out_of_range": self = .artifactNotOnAsk
        case "non_operator": self = .operatorCarrierRequired
        default: self = .other(code: code)
        }
    }

    var errorDescription: String? { sentence(computer: nil) }

    /// Whether asking again later can succeed: the computer was busy, or a
    /// file couldn't be read or kept while the page was being prepared. These
    /// show a Try again button; the phone never retries them by itself.
    var isTemporary: Bool {
        switch self {
        case .busy, .collectMismatch, .snapshotUnavailable: true
        default: false
        }
    }

    /// The refusal in the reader's words, never prefrontal's code, naming the
    /// computer that refused when its name is known.
    func sentence(computer name: String?) -> String {
        let computer = name ?? "the computer"
        let Computer = name ?? "The computer"
        return switch self {
        case .sessionUnknown:
            "\(Computer) doesn't know this Fonso's session anymore."
        case .noPageProvider:
            "This Fonso can't share its pages with the phone."
        case .entryUnreadable:
            "The Fonso can't read this page."
        case .entryTooLarge:
            "This page is too large to open on the phone."
        case .entryNotHTML:
            "This file isn't a web page."
        case .sessionNotBound:
            "This Fonso isn't connected right now, so its page can't be read."
        case .sessionRouteAmbiguous:
            "\(Computer) couldn't tell which of this Fonso's sessions should read the page."
        case .busy:
            "\(Computer) is busy preparing other pages."
        case .collectMismatch:
            "Some of the page's files couldn't be read while it was being prepared."
        case .snapshotUnavailable:
            "\(Computer) couldn't keep a copy of this page to prepare it."
        case .invalidRequest:
            "\(Computer) didn't understand the phone's request for this page."
        case .pageCallerRefused:
            "The Fonso's file reader refused \(computer)'s request for this page."
        case .operatorCarrierRequired, .operatorRequired:
            "\(Computer) only prepares pages for the phone paired with it."
        case .askNotFound:
            "This question isn't available anymore."
        case .artifactNotFound:
            "\(Computer) doesn't have this file anymore."
        case .artifactNotByteBacked:
            "This attachment is a link, with no page to show."
        case .artifactNotOnAsk:
            "This attachment isn't part of this question."
        case .other:
            "\(Computer) couldn't prepare this page."
        }
    }

    /// The refusal in the reader's words when the page is an artifact opened
    /// from the Artifacts list (`page.bundle {artifact}`). Only the line that
    /// speaks of a question's attachment changes; every other refusal reads as
    /// `sentence(computer:)` writes it, and a code this build doesn't know
    /// reads as the generic refusal.
    func listedSentence(computer name: String?) -> String {
        switch self {
        case .artifactNotByteBacked:
            "This is a link, with no page to show."
        default:
            sentence(computer: name)
        }
    }
}

extension ManagementClient {
    /// Asks prefrontal to seal one of an agent's HTML pages, read under that agent's
    /// own file access, into a manifest artifact.
    ///
    /// Called once per request: a refusal, including `busy`, is thrown as a
    /// `PageBundleRefusal` and never retried here. The refusal is chosen by
    /// its code alone, whether it arrives as a thrown error or as a reply
    /// body with a top-level `code`; the message is never read. A failure
    /// that carries no refusal code, such as a lost connection, is thrown as
    /// it came.
    func pageBundle(harness: String, session: String, path: String) async throws -> PageBundleReply {
        try await pageBundle(.file(path: path, session: PageSession(harness: harness, session: session)))
    }

    /// Selects a page without adding the phone's identity to any request
    /// form. Refusals use only their code, never the server's message. A file
    /// the phone may not ask about (`ComputerPath.mayBeRead`) is refused without
    /// a call.
    func pageBundle(_ request: PageBundleRequest) async throws -> PageBundleReply {
        if case let .file(path, _) = request, !ComputerPath(path).mayBeRead { throw PageBundleRefusal.entryUnreadable }
        let data: Data
        do {
            data = try await call(
                method: FedOperation.pageBundle.rawValue,
                params: request.params)
        } catch {
            if error.storeBusyRetryDelay != nil { throw error }
            if let code = error.managementCode { throw PageBundleRefusal(code: code) }
            throw error
        }
        return try PageBundleReply.decode(data)
    }
}
