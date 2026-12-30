import Foundation

extension SentMessage {
    /// The files that the row in the chat names. Photos and videos have rows of their own.
    var carriedFiles: [AgentMessageFile] {
        attachments.filter { !$0.mime.hasPrefix("image/") && $0.libraryVideo == nil }.map {
            AgentMessageFile(mime: $0.mime, filename: $0.filename, byteCount: $0.encodedByteCount > 0 ? $0.encodedByteCount : nil)
        }
    }
}

extension AgentTranscriptMessage {
    /// Takes over the files and the words that this phone has sent with the message. A file that the computer describes itself keeps that
    /// description.
    mutating func carrySentFiles(from record: SentMessage) {
        let served = Set(files.compactMap(\.filename))
        localFiles = record.carriedFiles.filter { file in file.filename.map { !served.contains($0) } ?? true }
        if !record.attachments.isEmpty { typedText = record.text }
    }

    /// The message with the words that the person typed.
    ///
    /// A file that goes into the project's folder stands in the text only, as a line `Uploaded file: <path>` below the words. The row shows
    /// the file instead. Any other difference stays: then the text isn't only this phone's.
    func showingTypedWords() -> AgentTranscriptMessage {
        guard let typedText, isOwnMessage, hostFrames.isEmpty, text != typedText, Self.adds(only: "Uploaded file: ", to: typedText, in: text)
        else { return self }
        var shown = self
        shown.text = typedText
        if let userParts {
            guard userParts.count == 1, let part = userParts.first, !part.isInjected, part.text == text else { return self }
            shown.userParts = [TranscriptUserPart(partKey: part.partKey, text: typedText, isInjected: false, notice: nil)]
        }
        return shown
    }

    private static func adds(only line: String, to typed: String, in text: String) -> Bool {
        let start = typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : typed + "\n\n"
        guard text.hasPrefix(start) else { return false }
        let lines = text.dropFirst(start.count).split(separator: "\n", omittingEmptySubsequences: false)
        return !lines.isEmpty && lines.allSatisfy { $0.hasPrefix(line) }
    }
}
