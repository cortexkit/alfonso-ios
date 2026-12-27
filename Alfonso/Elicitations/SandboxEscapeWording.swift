import Foundation

extension SandboxEscapeCard {
    static let title = String(localized: .Elicitations.escapeTitle)
    static let commandLabel = String(localized: .Elicitations.escapeCommand)
    static let folderLabel = String(localized: .Elicitations.escapeFolder)
    static let shellLabel = String(localized: .Elicitations.escapeShell)

    /// `name` is the Fonso's name as this phone shows it. Without one, the
    /// card's own label stands there.
    static func agentLine(_ subject: ElicitationRecord.Subject, name: String? = nil) -> String {
        subject.viaWorker ? String(localized: .Elicitations.workerOf(name: name ?? subject.label)) : name ?? subject.label
    }

    static func headerAgentLine(_ subject: ElicitationRecord.Subject, name: String? = nil) -> String {
        ElicitationCardPresentation.workerLine(subject) == nil ? name ?? subject.label : String(localized: .Elicitations.whoAsks(name: name ?? subject.label))
    }
}
