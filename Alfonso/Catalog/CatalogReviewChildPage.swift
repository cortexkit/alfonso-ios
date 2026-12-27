import UIKit

final class CatalogReviewChildPage: MenuScrollPage {
    private enum Body {
        case loading, failure
        case code(String)
        case comparison(CatalogReviewCompareReader.Comparison)
    }

    private let route: CatalogReviewContent.Child
    private let review: CatalogReview
    private let binding: CatalogReviewChildBinding?
    let displayID: UUID
    private let names: () -> CatalogUseNames
    private let creature: (String) -> UIImage?
    private let canUse: () -> Bool
    private var isOpen = true
    private var isReading = false
    private var body = Body.loading
    private var showsAllUsers = false

    init(route: CatalogReviewContent.Child, review: CatalogReview, binding: CatalogReviewChildBinding?,
         displayed: UUID, names: @escaping () -> CatalogUseNames,
         creature: @escaping (String) -> UIImage?, canUse: @escaping () -> Bool) {
        self.route = route
        self.review = review
        self.binding = binding
        displayID = displayed
        self.names = names
        self.creature = creature
        self.canUse = canUse
        super.init()
        close = { [weak self] in
            guard let self, self.canUse() else { return }
            (self.navigationController as? CatalogReviewSheet)?.back(from: self, animated: true)
        }
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 20 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 20 }

    override func viewDidLoad() {
        super.viewDidLoad()
        let heading = switch route {
        case .details, .skill: String(localized: .Catalog.pkgDetails)
        case .source: String(localized: .Catalog.pkgSourceTitle)
        case .compare: String(localized: .Catalog.pkgCompareTitle)
        }
        setBar(heading)
        scroll.rowGap = 12
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { hide() }
    }

    func hide() { isOpen = false }

    override func accessibilityPerformEscape() -> Bool {
        guard canUse() else { return false }
        close?()
        return true
    }

    private var allowsContent: Bool { isOpen && canUse() }

    func load() {
        guard !isReading, let binding, allowsContent else { return }
        isReading = true
        body = .loading
        refresh()
        let route = self.route
        // The binding, not the page, must outlive a read. Even after Back, a
        // mismatch in a response already in flight can revoke the review.
        Task { [weak self, binding, route] in
            let pageIsOpen = { [weak self] in self?.allowsContent == true }
            let result: Body?
            do {
                switch route {
                case .details, .skill: result = nil
                case .source(let flow):
                    result = try await Self.source(flow.source.ref, binding: binding, pageIsOpen: pageIsOpen)
                case .compare(let row):
                    let reader = try binding.compare(row.package)
                    switch await binding.read(reader, pageIsOpen: pageIsOpen) {
                    case .value(let comparison): result = .comparison(comparison)
                    case .failure: result = .failure
                    case .discarded: result = nil
                    }
                }
            } catch {
                result = .failure
            }
            guard let self else { return }
            isReading = false
            guard allowsContent, let result else { return }
            body = result
            refresh()
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        }
    }

    private static func source(_ ref: String, binding: CatalogReviewChildBinding,
                               pageIsOpen: () -> Bool) async throws -> Body? {
        var reader = try binding.source(ref)
        var request = reader.firstRequest
        while true {
            let (nextReader, outcome) = await binding.read(request, using: reader, pageIsOpen: pageIsOpen)
            switch outcome {
            case .value(.next(let next)):
                reader = nextReader
                request = next
            case .value(.finished(let text)): return .code(text)
            case .failure: return .failure
            case .discarded: return nil
            }
        }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard allowsContent else { return [] }
        let content = CatalogReviewContent(layout: .init(width: width, category: category,
                                                        scale: max(1, traitCollection.displayScale)), names: names(),
                                           creature: creature)
        let layout = content.layout
        switch route {
        case .details(let flow):
            return [layout.words(flow.fields.title, width: width, style: .headline),
                    layout.group(content.details(flow), ruleStart: layout.cardInset)]
        case .skill(let row):
            return [layout.words(row.gitHubSkill?.name.skill ?? row.package.name, width: width, style: .headline),
                    layout.group(content.details(row), ruleStart: layout.cardInset)]
        case .source(let flow):
            let heading = header(flow.fields.title, package: flow.package.name, content: content)
            switch body {
            case .code(let text):
                return [heading, content.section(flow.source.language, [content.listing(text)])]
            case .failure:
                return [heading, content.warning(String(localized: .Catalog.pkgFailSource)), retry(content)]
            default: return [heading, layout.note(String(localized: .Catalog.pkgLoadingSource))]
            }
        case .compare(let row):
            let title = row.package == review.subject.package.name
                ? CatalogPackageLabel.title(review.subject.title, for: row.package) : row.package
            let heading = header(title, package: row.package, content: content)
            switch body {
            case .comparison(let comparison):
                return [heading] + content.comparison(comparison, showAllUsers: showsAllUsers ? nil : { [weak self] in
                    self?.showsAllUsers = true
                    self?.refresh()
                })
            case .failure: return [heading, content.warning(String(localized: .Catalog.pkgFailCompare)), retry(content)]
            default: return [heading, layout.note(String(localized: .Catalog.pkgLoadingCompare))]
            }
        }
    }

    private func header(_ title: String, package: String, content: CatalogReviewContent) -> MenuBox {
        let width = content.layout.width
        var rows = [content.layout.words(title, width: width, style: .headline)]
        if let row = review.packages.first(where: { $0.package.name == package }) {
            rows.append(content.publisher(row, width: width))
        }
        return .column(rows, gap: 4, width: width)
    }

    private func retry(_ content: CatalogReviewContent) -> MenuBox {
        let displayed = displayID
        return content.capsule(String(localized: .Catalog.tryAgain), primary: true) { [weak self] in
            guard let self, displayID == displayed, allowsContent, case .failure = body else { return }
            load()
        }
    }
}
