import UIKit

final class DiagnosticsMessagesPage: DiagnosticsLocalSnapshotPage<DiagnosticsMessageFacts> {
    init(read: @escaping () async -> DiagnosticsMessageFacts, onBack: @escaping () -> Void) {
        super.init(title: String(localized: .Diagnostics.messagesAndFiles), read: read, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        let message = menu.section(String(localized: .Diagnostics.lastMessage), [
            menu.value(String(localized: .Diagnostics.timeToAppear), reading(snapshot?.timeToAppearMilliseconds) {
                String(localized: .Diagnostics.millisecondsShort(value: SentenceValues().number($0, decimals: 0...1)))
            }),
            menu.value(String(localized: .Diagnostics.sendHistorySize), reading(snapshot?.sendHistoryBytes) {
                ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
            }),
        ])
        let attachments = snapshot?.attachmentRefusals.map {
            menu.value($0.diagnosticsTitle, SentenceValues().count($0.count))
        } ?? []
        let attachmentRows = attachments.isEmpty
            ? [menu.value(snapshot == nil ? DiagnosticsStatus.notChecked.title : String(localized: .Diagnostics.noFailures))]
            : attachments
        let updates = menu.section(String(localized: .Diagnostics.updatesHeading), [menu.value(String(localized: .Diagnostics.refreshInterval), reading(snapshot?.refreshInterval) {
            $0.formatted(.units(allowed: [.seconds], width: .wide))
        })])
        return message + [menu.note(String(localized: .Diagnostics.appearNote)), menu.gap]
            + menu.section(String(localized: .Diagnostics.askAttachments), attachmentRows)
            + [menu.note(String(localized: .Diagnostics.attachmentsNote)), menu.gap] + updates
    }

    private func reading<Value>(_ measurement: DiagnosticsMeasurement<Value>?, format: (Value) -> String) -> String {
        guard case let .recorded(value)? = measurement else { return DiagnosticsStatus.notRecorded.title }
        return format(value)
    }
}

private extension DiagnosticsAttachmentTally {
    var diagnosticsTitle: String {
        switch (reason, kind) {
        case (.tooLarge, .photo): String(localized: .Diagnostics.unsentPhotoTooLarge)
        case (.tooLarge, .video): String(localized: .Diagnostics.unsentVideoTooLarge)
        case (.tooLarge, .audio): String(localized: .Diagnostics.unsentAudioTooLarge)
        case (.tooLarge, .file): String(localized: .Diagnostics.unsentFileTooLarge)
        case (.wrongType, .photo): String(localized: .Diagnostics.photoTypeUnsupported)
        case (.wrongType, .video): String(localized: .Diagnostics.videoTypeUnsupported)
        case (.wrongType, .audio): String(localized: .Diagnostics.audioTypeUnsupported)
        case (.wrongType, .file): String(localized: .Diagnostics.fileTypeUnsupported)
        case (.notSupported, .photo): String(localized: .Diagnostics.photoNotSupported)
        case (.notSupported, .video): String(localized: .Diagnostics.videoNotSupported)
        case (.notSupported, .audio): String(localized: .Diagnostics.audioNotSupported)
        case (.notSupported, .file): String(localized: .Diagnostics.fileNotSupported)
        case (.tooMany, .photo): String(localized: .Diagnostics.photoLimit)
        case (.tooMany, .video): String(localized: .Diagnostics.videoLimit)
        case (.tooMany, .audio): String(localized: .Diagnostics.audioLimit)
        case (.tooMany, .file): String(localized: .Diagnostics.fileLimit)
        case (.other, .photo): String(localized: .Diagnostics.photoOtherFailure)
        case (.other, .video): String(localized: .Diagnostics.videoOtherFailure)
        case (.other, .audio): String(localized: .Diagnostics.audioOtherFailure)
        case (.other, .file): String(localized: .Diagnostics.fileOtherFailure)
        }
    }
}
