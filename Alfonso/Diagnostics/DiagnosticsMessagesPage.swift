import UIKit

final class DiagnosticsMessagesPage: DiagnosticsLocalSnapshotPage<DiagnosticsMessageFacts> {
    init(read: @escaping () async -> DiagnosticsMessageFacts, onBack: @escaping () -> Void) {
        super.init(title: "Messages and files", read: read, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        let message = menu.section("Last message", [
            menu.value("Time to appear", reading(snapshot?.timeToAppearMilliseconds) {
                "\($0.formatted(.number.precision(.fractionLength(0...1)))) ms"
            }),
            menu.value("Send history size", reading(snapshot?.sendHistoryBytes) {
                ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
            }),
        ])
        let attachments = snapshot?.attachmentRefusals.map {
            menu.value($0.diagnosticsTitle, $0.count.formatted())
        } ?? []
        let attachmentRows = attachments.isEmpty
            ? [menu.value(snapshot == nil ? DiagnosticsStatus.notChecked.title : "No failures recorded")]
            : attachments
        let updates = menu.section("Updates", [menu.value("Refresh interval", reading(snapshot?.refreshInterval) {
            $0.formatted(.units(allowed: [.seconds], width: .wide))
        })])
        return message + [menu.note("This measures how soon the message appeared on this phone, not when it arrived on the computer."), menu.gap]
            + menu.section("Attachments", attachmentRows)
            + [menu.note("Only the reasons and file types are shown. File names and contents stay private."), menu.gap] + updates
    }

    private func reading<Value>(_ measurement: DiagnosticsMeasurement<Value>?, format: (Value) -> String) -> String {
        guard case let .recorded(value)? = measurement else { return DiagnosticsStatus.notRecorded.title }
        return format(value)
    }
}

private extension DiagnosticsAttachmentTally {
    var diagnosticsTitle: String {
        let type = switch kind {
        case .photo: "Photo"
        case .video: "Video"
        case .audio: "Audio"
        case .file: "File"
        }
        return switch reason {
        case .tooLarge: "\(type) too large"
        case .wrongType where kind == .file: "Unsupported file type"
        case .wrongType: "Unsupported \(type.lowercased()) type"
        case .notSupported: "\(type) not supported"
        case .tooMany: "\(type) limit exceeded"
        case .other: "Other \(type.lowercased()) failure"
        }
    }
}
