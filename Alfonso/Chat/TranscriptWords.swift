import Foundation

extension AgentMessageFile {
    /// A short label for a file whose name is missing, so the reader still sees
    /// what kind of thing arrived rather than a blank row.
    ///
    /// A file attached from a desktop arrives named by its ABSOLUTE PATH on that
    /// machine, so the row would otherwise read
    /// "/Users/someone/Downloads/Screenshot 2026-08-22 at 18.04.11.png" — mostly
    /// somebody's home directory, truncated before the part that identifies the
    /// file. The last component is the whole informational content of the name;
    /// the rest is a machine layout the reader did not ask about and cannot act
    /// on. A slash cannot occur inside a filename on any platform serving these.
    /// A backslash can, except on Windows, so `ComputerPath` splits on it only in
    /// a Windows path and never divides a name that was whole.
    var displayName: String {
        if let filename, filename.isEmpty == false {
            let leaf = ComputerPath(filename).parts.last.map(String.init)
            if let leaf, leaf.isEmpty == false { return leaf }
            return filename
        }
        guard let mime, let kind = mime.split(separator: "/").first else { return String(localized: .Chat.fileUnnamed) }
        return kind.prefix(1).uppercased() + kind.dropFirst()
    }
}

extension AgentTranscriptMessage {
    var callHandOffNote: String? {
        guard handOff, endedCall == nil else { return nil }
        guard let words = wakeResolution?.handOffWords else { return String(localized: .Chat.callNote) }
        return String(localized: .Chat.callNoteSaid(words: words))
    }

    var hostNotes: [String] {
        guard isFromUser else { return [] }
        return hostCodes.compactMap { code in
            switch code {
            case "interrupted": String(localized: .Chat.noteStoppedReply)
            case "interrupted_for_tool_use": String(localized: .Chat.noteStoppedTool)
            case "continued_after_interruption": String(localized: .Chat.noteReplyCut)
            case "continued_after_restart": String(localized: .Chat.noteHostRestarted)
            case "continued_after_output_limit": String(localized: .Chat.noteLengthLimit)
            case "answer_check": String(localized: .Chat.noteAnswerCheck)
            default: nil
            }
        }
    }
}

extension TranscriptLastRun.Awaits.Message {
    var label: String? {
        switch from {
        case "plugin": return String(localized: .Chat.saidPlugin)
        case "runner": return String(localized: .Chat.saidRunner)
        case "provider": return String(localized: .Chat.saidProvider)
        case "host": return String(localized: .Chat.saidHost)
        default: return nil
        }
    }
}

extension AgentTranscriptDecoder {
    /// A tool's output that the computer kept back, and how much it was.
    static func withheldOutput(bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return String(localized: .Chat.outputWithheld) }
        return String(localized: .Chat.outputWithheldSize(size: byteLabel(bytes)))
    }

    /// Byte counts as a reader reads them: withholding 12 KB and withholding
    /// 4 MB are different facts, and raw digits make that comparison work.
    static func byteLabel(_ bytes: Int64) -> String {
        if bytes < 1_024 { return String(localized: .Chat.sizeB(count: String(bytes))) }
        if bytes < 1_024 * 1_024 { return String(localized: .Chat.sizeKb(count: String(bytes / 1_024))) }
        return String(localized: .Chat.sizeMb(count: String(format: "%.1f", Double(bytes) / (1_024 * 1_024))))
    }
}

extension SessionNotice {
    static func countLabel(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return String(localized: .Chat.stepNoticeCount(count: count))
    }
}

extension PeerThreadMessage {
    var urgencyLabel: String? {
        switch urgency {
        case "urgent", "high": String(localized: .Chat.threadUrgent)
        case "normal": String(localized: .Chat.threadNormal)
        case "low": String(localized: .Chat.threadLow)
        default: nil
        }
    }
}

extension PeerThreadModel.Problem {
    var explanation: String {
        switch self {
        case .refused: String(localized: .Chat.threadRefused)
        case .unavailable: String(localized: .Chat.threadFailed)
        }
    }
}

extension SessionRoutePending: LocalizedError {
    var errorDescription: String? { String(localized: .Chat.chatRetrying) }
}

extension ChatApproval {
    var title: String { String(localized: kind == "transcription" ? .Chat.approvalTranscribe(output: output) : .Chat.approvalMake(output: output)) }

    var detail: String {
        let who = row.from.kind == "worker" ? String(localized: .Chat.approvalWorker(name: name)) : name
        let opened = Date(timeIntervalSince1970: Double(row.openedAtMs) / 1000)
        return "\(who) · \(SentenceValues().time(opened))"
    }
}

extension WakeAskAnswer {
    var headline: String {
        switch (by, answer) {
        case let (.person, .option(option)): String(localized: .Chat.wakeYouAnswered(answer: option))
        case let (.person, .text(text)): String(localized: .Chat.wakeYouWrote(text: text))
        case let (.person, .form(answered, total, false)): String(localized: .Chat.wakeAnsweredForm(
            answered: String(answered), total: Int(clamping: total)))
        case let (.person, .form(answered, total, true)): String(localized: .Chat.wakeAnsweredFollowUps(
            answered: String(answered), total: Int(clamping: total)))
        case let (.default, .option(option)): String(localized: .Chat.wakeDefaultOption(answer: option))
        case (.default, .form): String(localized: .Chat.wakeDefaultForm)
        case (.default, .text): String(localized: .Chat.wakeDefaultText)
        }
    }
}
