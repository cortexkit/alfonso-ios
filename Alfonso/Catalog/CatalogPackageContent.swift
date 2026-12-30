import Foundation

struct CatalogFact: Equatable {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    static func platforms(_ identifiers: [String]) -> String {
        identifiers.map {
            switch $0 {
            case "macos": "macOS"
            case "windows": "Windows"
            case "linux": "Linux"
            default: String(localized: .Catalog.catPlatformOther)
            }
        }.joined(separator: ", ")
    }
}

extension CatalogDirectoryEntry {
    static let reviewWarning = String(localized: .Catalog.catDirectoryWarning)

    var signIn: String {
        switch authMethod {
        case "oauth": String(localized: .Catalog.catSignInBrowser)
        case "none": String(localized: .Catalog.answerNone)
        default: String(localized: .Catalog.catSignInUnknown)
        }
    }

    var facts: [CatalogFact] {
        (category.map { [CatalogFact(String(localized: .Catalog.catCategory), $0)] } ?? []) + factsBesideCategory
    }

    /// Without the category, for a line that begins with it.
    var factsBesideCategory: [CatalogFact] {
        var result: [CatalogFact] = []
        if let platforms, !platforms.isEmpty { result.append(.init(String(localized: .Catalog.catWorksOn), CatalogFact.platforms(platforms))) }
        result.append(.init(String(localized: .Catalog.catSignIn), signIn))
        return result
    }
}
