import Foundation

/// What a plugin is for, as the Catalog's service sorts it. No publisher's signature covers this word, so it only helps to find a
/// plugin and never says what the plugin may do.
enum CatalogCategory: String, CaseIterable, Hashable {
    case aiModels = "ai_models"
    case browser = "browser_and_desktop"
    case calendar, code, communication, data, design, documents, finance, infrastructure, lifestyle, media, meetings, observability
    case sales = "sales_and_marketing"
    case search, tasks, other

    /// A plugin without a word, or with one that this version doesn't know, is `other`.
    init(word: String?) { self = word.flatMap(Self.init(rawValue:)) ?? .other }

    var title: String {
        switch self {
        case .aiModels: String(localized: .Catalog.catTopicAiModels)
        case .browser: String(localized: .Catalog.catTopicBrowser)
        case .calendar: String(localized: .Catalog.catTopicCalendar)
        case .code: String(localized: .Catalog.catTopicCode)
        case .communication: String(localized: .Catalog.catTopicCommunication)
        case .data: String(localized: .Catalog.catTopicData)
        case .design: String(localized: .Catalog.catTopicDesign)
        case .documents: String(localized: .Catalog.catTopicDocuments)
        case .finance: String(localized: .Catalog.catTopicFinance)
        case .infrastructure: String(localized: .Catalog.catTopicInfrastructure)
        case .lifestyle: String(localized: .Catalog.catTopicLifestyle)
        case .media: String(localized: .Catalog.catTopicMedia)
        case .meetings: String(localized: .Catalog.catTopicMeetings)
        case .observability: String(localized: .Catalog.catTopicObservability)
        case .sales: String(localized: .Catalog.catTopicSales)
        case .search: String(localized: .Catalog.catTopicSearch)
        case .tasks: String(localized: .Catalog.catTopicTasks)
        case .other: String(localized: .Catalog.catTopicOther)
        }
    }

    var symbol: String {
        switch self {
        case .aiModels: "sparkles"
        case .browser: "macwindow"
        case .calendar: "calendar"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .communication: "envelope"
        case .data: "cylinder.split.1x2"
        case .design: "pencil.and.ruler"
        case .documents: "doc.text"
        case .finance: "creditcard"
        case .infrastructure: "server.rack"
        case .lifestyle: "house"
        case .media: "play.rectangle"
        case .meetings: "person.2"
        case .observability: "waveform.path.ecg"
        case .sales: "megaphone"
        case .search: "text.magnifyingglass"
        case .tasks: "checklist"
        case .other: "puzzlepiece.extension"
        }
    }
}

/// The Catalog's plugins, sorted for the page that shows only plugins.
struct CatalogPluginShelves {
    struct Shelf {
        let category: CatalogCategory
        /// From A to Z.
        let plugins: [CatalogPackageRow]

        /// Two names that show what is in it. Those with a logo come first, because more people know them.
        var examples: String {
            (plugins.filter { $0.logoHash != nil } + plugins.filter { $0.logoHash == nil }).prefix(2)
                .map(\.displayTitle).joined(separator: ", ")
        }
    }

    /// Those that a Fonso, a project or a computer uses.
    let inUse: [CatalogPackageRow]
    /// Every plugin stands in one of them, also one in use. By name, and `other` last.
    let shelves: [Shelf]

    init(_ packages: [CatalogPackageRow]) {
        let sorted = packages.filter { $0.id.kind == CatalogFilter.plugins.wireKind }.map { ($0.displayTitle, $0) }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }.map(\.1)
        inUse = sorted.filter(\.uses.isUsed)
        shelves = Dictionary(grouping: sorted, by: \.category).map { Shelf(category: $0, plugins: $1) }
            .sorted { one, two in
                if (one.category == .other) != (two.category == .other) { return two.category == .other }
                return one.category.title.localizedStandardCompare(two.category.title) == .orderedAscending
            }
    }
}

extension CatalogPackageRow {
    var category: CatalogCategory { CatalogCategory(word: listing?.category) }
}

extension CatalogUses {
    var isUsed: Bool { !agents.isEmpty || !projects.isEmpty || !computers.isEmpty }
}
