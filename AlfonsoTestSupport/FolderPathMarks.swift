import SignedKit

/// The steps of a folder's path as the shared rules mark them, for a page that a test opens without the app.
@MainActor
enum FolderPathMarks {
    static func steps(_ path: String) -> [FolderRules.PathStep] {
        (try? FolderRules(start: .init(languages: ["en"])).path(path)) ?? []
    }
}
