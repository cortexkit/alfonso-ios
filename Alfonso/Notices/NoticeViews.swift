import UIKit

@MainActor
struct NoticeCard {
    let row: LocatedNotice
    let model: AttentionModel
    let now: Date
    var expanded = false
    var unread = false

    var referenceDirectory: AgentCreatureDirectory = .shared
    var referenceProject: ProjectInformation? {
        notice.attributedAgentID.flatMap { referenceDirectory.projectsByAgentID[$0] }
    }

    var face: UIImage? { notice.attributedAgentID.flatMap { model.noticeFaces[$0] } }

    var neutralSenderIcon: String? {
        switch notice.senderKind {
        case "agent", "flow": nil
        default: "sparkle"
        }
    }

    var notice: UserNotice { row.notice }
    var name: String {
        if notice.senderKind == "system" { return "Alfonso" }
        return notice.senderKind == "agent" ? model.noticeNames[notice.senderId] ?? notice.senderName : notice.senderName
    }
    var quiet: Bool { !expanded && !unread }
    func age(_ milliseconds: Int64) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince1970) - Int(milliseconds / 1_000))
        if elapsed < 60 { return String(localized: .Notices.ageMoment) }
        if elapsed < 3600 { return String(localized: .Notices.ageMinAgo(minutes: elapsed / 60)) }
        if elapsed < 86400 { return String(localized: .Notices.ageHrAgo(n: elapsed / 3600)) }
        return String(localized: .Notices.ageDaysAgo(n: elapsed / 86400))
    }
    static func excerpt(_ body: String) -> String {
        body.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}

@MainActor
struct NoticeAttachmentPresentation {
    let attachment: UserNotice.Attachment
    var scope: ChatLinkScope? = nil

    var title: String { knownTitle ?? String(localized: .Notices.noticeAttachment) }

    /// Nil for a file without a name anyone can read.
    private var knownTitle: String? {
        switch attachment.kind {
        case .url:
            if let title = attachment.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return title }
            return URL(string: attachment.value)?.host ?? attachment.value
        case .artifactID:
            return readableTitle(attachment.title)
                ?? target.flatMap { readableTitle(scope?.artifactTitle(for: $0)) }
        case .path:
            if let title = readableTitle(attachment.title) { return title }
            let path = ComputerPath(attachment.value)
            return path.parts.isEmpty || [".", ".."].contains(path.name) ? nil : path.name
        }
    }

    var accessibilityTitle: String {
        guard attachment.kind == .url, title != attachment.value else { return title }
        return "\(title), \(attachment.value)"
    }

    var target: ChatLinkTarget? {
        switch attachment.kind {
        case .artifactID: return .artifact(id: attachment.value)
        case .path: return .file(path: attachment.value, line: nil)
        case .url:
            guard let url = URL(string: attachment.value) else { return nil }
            let target = ChatLinkTarget(url)
            return ChatLinks.shared.opens(target) ? target : nil
        }
    }

    var symbol: String {
        if attachment.kind == .url, target != nil { return "arrow.up.right" }
        return attachment.kind == .artifactID ? "paperclip" : "doc.text"
    }

    var openFailure: String { String(localized: .Notices.noticeFileNotOpened(title: knownTitle)) }

    /// The start of a failure whose reason follows as another sentence.
    var refusal: String { String(localized: .Notices.noticeFileRefused(title: knownTitle)) }

    func confirmAndOpen(in scope: ChatLinkScope) async -> Bool {
        guard attachment.kind != .url, let target else { return false }
        return await scope.confirmAndOpen(target, from: nil)
    }

    private func readableTitle(_ candidate: String?) -> String? {
        guard let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              text != attachment.value.trimmingCharacters(in: .whitespacesAndNewlines),
              text.wholeMatch(of: #/art_[A-Za-z0-9_-]+/#) == nil,
              !text.hasPrefix("/"), !text.hasPrefix("./"), !text.hasPrefix("../"),
              !ComputerPath(text).isWindows else { return nil }
        return text
    }
}

enum NoticeMuteCopy {
    static func opened(_ notice: UserNotice, senderName: String) -> String {
        guard notice.prefix != nil else { return String(localized: .Notices.noticesAllFrom(sender: senderName)) }
        guard let label = readable(notice.prefixLabel) else { return String(localized: .Notices.noticesSomeFrom(sender: senderName)) }
        return String(localized: .Notices.noticesLikeAbout(sender: senderName, label: label))
    }

    static func scope(_ scope: NoticeMuteScope, notice: UserNotice, senderName: String) -> String {
        category(prefix: scope == .prefix ? notice.prefix : nil,
                 label: notice.prefixLabel, senderName: senderName)
    }

    static func muted(_ row: LocatedNoticeMute, notices: [LocatedNotice]) -> String {
        let mute = row.mute
        // Older mute records may omit the label. Borrow one only from the
        // same sender, prefix and computer, without exposing an internal key.
        let label = readable(mute.prefixLabel) ?? notices.first {
            $0.id.computer == row.computer && $0.notice.senderKind == mute.senderKind
                && $0.notice.senderId == mute.senderId && $0.notice.prefix == mute.prefix
                && readable($0.notice.prefixLabel) != nil
        }?.notice.prefixLabel
        return category(prefix: mute.prefix, label: label,
                        senderName: mute.senderKind == "system" ? "Alfonso" : mute.senderName)
    }

    private static func category(prefix: String?, label: String?, senderName: String) -> String {
        guard prefix != nil else { return String(localized: .Notices.noticesAllFrom(sender: senderName)) }
        guard let label = readable(label) else { return String(localized: .Notices.noticesSomeFrom(sender: senderName)) }
        return String(localized: .Notices.noticesAbout(label: label, sender: senderName))
    }

    private static func readable(_ label: String?) -> String? {
        label.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
}
