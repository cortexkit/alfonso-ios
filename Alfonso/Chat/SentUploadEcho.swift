import Foundation

/// The words this phone typed for a message and the upload paths it appended
/// to them, one `Uploaded file:` line each.
///
/// The computer stores such a message as that combined text alone: the files
/// went to the project folder, so the stored copy carries no file descriptor.
/// Keeping both halves lets the landed row recognise exactly the text this
/// phone sent and hide only the lines the phone added.
struct SentUploadText: Equatable, Sendable {
    let typedText: String
    let paths: [String]

    /// The text as it went to the computer.
    var sentText: String { ShareUploadText.messageText(typedText, uploadedPaths: paths) }
}

extension SentMessage {
    /// The files this record carried that the landed row names as pills.
    ///
    /// Photos travel as previews and library videos as videos, so both are
    /// left to those paths.
    var carriedFiles: [AgentMessageFile] {
        attachments.filter { !$0.mime.hasPrefix("image/") && $0.libraryVideo == nil }.map {
            AgentMessageFile(mime: $0.mime, filename: $0.filename,
                             byteCount: $0.encodedByteCount > 0 ? $0.encodedByteCount : nil)
        }
    }

    /// What this record appended to its words, when it is known.
    var uploadText: SentUploadText? {
        guard let uploadedPaths, !uploadedPaths.isEmpty else { return nil }
        return SentUploadText(typedText: text, paths: uploadedPaths)
    }
}

extension AgentTranscriptMessage {
    /// Takes over the files a local record carried, for the stored turn that
    /// echoes its `clientMessageId`.
    ///
    /// A file the turn already describes keeps its served descriptor rather
    /// than being named twice. The sent text is kept only when the record knows
    /// its paths; a record that doesn't leaves any text already known in place.
    mutating func carrySentFiles(from record: SentMessage) {
        let served = Set(files.compactMap(\.filename))
        localFiles = record.carriedFiles.filter { file in file.filename.map { !served.contains($0) } ?? true }
        if let upload = record.uploadText { sentUploadText = upload }
    }

    /// The turn as drawn: the typed words without the `Uploaded file:` lines
    /// this phone appended.
    ///
    /// Only when the stored text is exactly what the phone sent. A host that
    /// wrapped or otherwise changed it gets its text shown as stored, since
    /// telling the phone's lines from the host's would be a guess.
    func showingTypedWords() -> AgentTranscriptMessage {
        guard let upload = sentUploadText, isOwnMessage else { return self }
        let sent = upload.sentText
        guard text == sent, hostFrames.isEmpty else { return self }
        var shown = self
        shown.text = upload.typedText
        if let userParts {
            guard userParts.count == 1, let part = userParts.first, !part.isInjected, part.text == sent else { return self }
            shown.userParts = [TranscriptUserPart(partKey: part.partKey, text: upload.typedText,
                                                  isInjected: false, notice: nil)]
        }
        return shown
    }
}
