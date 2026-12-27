import UIKit

@MainActor
final class ProfileChoiceButton: UIButton {
    let value: ProfileValue
    private let name: String
    private let label = ProfileStyle.label()
    private let check = UIImageView(image: UIImage(systemName: "checkmark", withConfiguration:
        UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)))

    init(title: String, value: ProfileValue, action: @escaping () -> Void) {
        self.value = value
        name = title
        super.init(frame: .zero)
        accessibilityLabel = title
        check.tintColor = PaperPalette.moss
        for item in [label, check] {
            item.isAccessibilityElement = false
            item.isUserInteractionEnabled = false
            addSubview(item)
        }
        check.isHidden = true
        check.contentMode = .center
        addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isSelected: Bool {
        didSet { check.isHidden = !isSelected }
    }

    func arrange(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let stacked = category.isAccessibilityCategory
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let offered = max(1, width - (stacked ? 30 : 56))
        let font = PaperText.font(.body, category: category)
        let top: CGFloat = stacked && isSelected ? 33 : 12
        let height = max(47, top + ProfileStyle.place(label, text: name, font: font,
                                                     x: rtl ? width - offered - 15 : 15, y: top, width: offered) + 12)
        let checkX: CGFloat = stacked ? 15 : width - 32
        check.frame = CGRect(x: rtl ? width - 18 - checkX : checkX, y: stacked ? 10 : (height - 18) / 2, width: 18, height: 18)
        return height
    }
}

@MainActor
final class ProfileZonePicker: UIView, UISearchBarDelegate, UITableViewDelegate, UITableViewDataSource {
    private let allZones: [String]
    private var zones: [String]
    private var selected: ProfileValue?
    private var selectedPhone = false
    private let change: (ProfileValue) -> Void
    private let search = UISearchBar()
    private let list = UITableView(frame: .zero, style: .plain)
    private let surface = ProfileStyle.surface(radius: 18)
    private var phone: ProfileChoiceButton?
    private let phoneZone = TimeZone.autoupdatingCurrent.identifier

    init(initial: ProfileValue?, change: @escaping (ProfileValue) -> Void) {
        var known = Set(TimeZone.knownTimeZoneIdentifiers)
        if case let .text(zone) = initial { known.insert(zone) }
        allZones = known.sorted()
        zones = allZones
        selected = initial
        self.change = change
        super.init(frame: .zero)
        search.searchBarStyle = .minimal
        search.autocapitalizationType = .none
        search.autocorrectionType = .no
        search.delegate = self
        addSubview(search)
        addSubview(surface)
        surface.clipsToBounds = true
        let phone = ProfileChoiceButton(title: String(localized: .Personalization.profileThisZone), value: .text(phoneZone)) { [weak self] in
            guard let self else { return }
            select(.text(phoneZone), phone: true)
        }
        self.phone = phone
        surface.addSubview(phone)
        list.dataSource = self
        list.delegate = self
        list.keyboardDismissMode = .onDrag
        list.backgroundColor = PaperPalette.card
        list.separatorColor = PaperPalette.hairline
        list.estimatedRowHeight = 46
        list.register(ProfileZoneCell.self, forCellReuseIdentifier: "zone")
        surface.addSubview(list)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let searchPadding: CGFloat = category.isAccessibilityCategory ? 40 : 16
        let searchHeight = max(44, ceil(PaperText.font(.body, category: category).lineHeight) + searchPadding)
        search.frame = CGRect(x: -8, y: 0, width: bounds.width + 16, height: searchHeight)
        let body = CGRect(x: 0, y: searchHeight + 8, width: bounds.width, height: max(1, bounds.height - searchHeight - 8))
        surface.frame = body
        let phoneHeight = phone?.arrange(width: body.width, category: category) ?? 44
        phone?.frame = CGRect(x: 0, y: 0, width: body.width, height: phoneHeight)
        list.setFrameKeepingBounce(CGRect(x: 0, y: phoneHeight, width: body.width, height: max(0, body.height - phoneHeight)))
    }

    private func select(_ value: ProfileValue, phone isPhone: Bool) {
        selected = value
        selectedPhone = isPhone
        phone?.isSelected = isPhone
        search.resignFirstResponder()
        setNeedsLayout()
        list.reloadData()
        change(value)
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        zones = term.isEmpty ? allZones : allZones.filter {
            $0.localizedCaseInsensitiveContains(term) || $0.replacingOccurrences(of: "_", with: " ").localizedCaseInsensitiveContains(term)
        }
        list.reloadData()
        list.setContentOffset(.zero, animated: false)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { zones.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let zone = zones[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "zone", for: indexPath) as! ProfileZoneCell
        cell.configure(zone: zone, checked: !selectedPhone && selected == .text(zone))
        return cell
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        let category = traitCollection.preferredContentSizeCategory
        let font = PaperText.font(.body, category: category)
        let checked = !selectedPhone && selected == .text(zones[indexPath.row])
        return max(44, ceil(font.lineHeight) + (checked && category.isAccessibilityCategory ? 45 : 24))
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        select(.text(zones[indexPath.row]), phone: false)
    }
}

@MainActor
private final class ProfileZoneCell: UITableViewCell {
    private let zoneLabel = ProfileStyle.label()
    private let check = UIImageView(image: UIImage(systemName: "checkmark"))
    private var zone = ""
    private var checked = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = PaperPalette.card
        check.tintColor = PaperPalette.moss
        check.contentMode = .center
        contentView.addSubview(zoneLabel)
        contentView.addSubview(check)
        zoneLabel.isAccessibilityElement = false
        check.isAccessibilityElement = false
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func configure(zone: String, checked: Bool) {
        self.zone = zone
        self.checked = checked
        accessibilityLabel = zone
        accessibilityTraits = checked ? [.button, .selected] : .button
        check.isHidden = !checked
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let stacked = category.isAccessibilityCategory
        let width = contentView.bounds.width
        check.frame = CGRect(x: stacked ? 15 : width - 32, y: stacked ? 10 : (contentView.bounds.height - 18) / 2,
                             width: 18, height: 18)
        ProfileStyle.place(zoneLabel, text: zone, font: PaperText.font(.body, category: category),
                           x: 15, y: checked && stacked ? 33 : 12, width: width - (stacked ? 30 : 56))
    }
}
