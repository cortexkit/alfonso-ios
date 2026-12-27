import UIKit

/// How one skill stands on the Skills tab: the choice shown as picked, what the person may do with it, and the
/// lines under its title. A choice that waits for Save is shown as picked, and the lines still say what is saved.
struct ConfigurationSkillRow: Equatable {
    typealias Wire = ConfigurationWire
    typealias W = ConfigurationWords

    let selected: Wire.SkillDelivery?
    let offered: [Wire.SkillDelivery]
    let locked: Bool
    /// The default a Reset goes back to; none while the row offers no Reset.
    let resetTo: Wire.SkillDelivery?
    let confirm: Confirm?
    let lines: [String]

    /// A button that saves the choice already in effect.
    struct Confirm: Equatable {
        let delivery: Wire.SkillDelivery
        let title: String
    }

    /// Whether the choice to confirm was limited by how many skills can be pinned.
    let overLimit: Bool

    /// `persona` is its title, or nil when it isn't known.
    init(_ item: Wire.Skill, pending: String?, persona: String?) {
        let resetting = pending == "default"
        offered = item.offered
        locked = item.locked
        if resetting { selected = offered.contains(item.default) ? item.default : nil }
        else { selected = pending.flatMap(Wire.SkillDelivery.init(rawValue:)) ?? item.effective }
        resetTo = item.canReset && !resetting ? item.default : nil
        confirm = item.toConfirm.flatMap {
            $0.rawValue == pending ? nil : .init(delivery: $0, title: item.pinOverLimit
                ? String(localized: .Configuration.makeupUse(choice: $0.title)) : String(localized: .Configuration.makeupKeep(choice: $0.title)))
        }
        overLimit = item.pinOverLimit

        let need: String? = switch item.personaNeed {
        case "mandatory": persona.map { String(localized: .Configuration.makeupRequiredByPersona(persona: $0)) }
            ?? String(localized: .Configuration.makeupRequired)
        case "recommended": persona.map { String(localized: .Configuration.makeupRecommendedByPersona(persona: $0)) }
            ?? String(localized: .Configuration.makeupRecommendedPersona)
        default: nil
        }
        // The computer sends a sentence beside the reason's code. It can say more, such as how many skills can be pinned.
        var reason = item.reason?.line
        if reason == nil, item.reasonCode != nil || (item.locked && item.effective != nil), item.personaNeed != "mandatory" {
            reason = W.skillReason(item.reasonCode)
        }
        let stands: String? = item.effective == nil ? String(localized: .Configuration.makeupUnavailable) : item.pinOverLimit ? String(localized: .Configuration.makeupSavedAsPinned) : nil
        let explained = [stands, reason].compactMap { $0 }.joined(separator: " ")
        // A skill that can't be used has no shortcut to report on.
        let shortcut = item.effective == nil ? nil : W.shortcut(item.runningPin)
        lines = [item.source.label, need, explained.isEmpty ? nil : explained,
                 resetting && selected == nil ? String(localized: .Configuration.makeupResets(choice: item.default.title)) : nil, shortcut].compactMap { $0 }
    }
}

extension ConfigurationPage {
    func skills() -> UIView {
        guard let inventory = model.skillInventory else {
            return V.group(String(localized: .Configuration.makeupTabSkills), rows: [V.paragraph(W.skillsUnavailable)])
        }
        var notes: [UIView] = inventory.unavailableSources.map {
            V.label($0.reason?.line ?? "\(W.skillSource($0.kind)): \(W.skillReason($0.reasonCode, otherwise: W.sourceUnavailable))", style: .footnote, color: PaperPalette.amber)
        }
        if !inventory.items.isEmpty { notes.append(skillsHelp()) }
        var rows = inventory.items.map { skill($0, inventoryRevision: inventory.revision) }
        if rows.isEmpty, notes.isEmpty { rows = [V.paragraph(W.noSkills)] }
        return V.group(String(localized: .Configuration.makeupTabSkills), count: "\(inventory.items.count)", below: notes, rows: rows)
    }

    private func skillsHelp() -> UILabel {
        let label = V.label("", style: .footnote, color: PaperPalette.inkSoft)
        let strong = PaperText.font(.footnote, category: UITraitCollection.current.preferredContentSizeCategory, weight: .semibold)
        let text = NSMutableAttributedString()
        for (choice, meaning) in W.skillsHelp(model.agent?.name) {
            if text.length > 0 { text.append(.init(string: " ")) }
            let sentence = NSMutableAttributedString(string: meaning)
            // The choice's name stands somewhere in its sentence, in English at the start.
            let title = (meaning as NSString).range(of: choice.title)
            if title.location != NSNotFound {
                sentence.addAttributes([.font: strong, .foregroundColor: PaperPalette.ink], range: title)
            }
            text.append(sentence)
        }
        label.attributedText = text
        return label
    }

    private func skill(_ item: Wire.Skill, inventoryRevision: String) -> UIView {
        let row = ConfigurationSkillRow(item, pending: model.draft.items[item.key]?.delivery,
                                        persona: model.previewTitle ?? model.agent?.persona)
        let canEdit = !model.readOnly && !model.unreachable && model.takesEdits && model.snapshot?.revision != nil
        // Two skills may share a title, so controls are called by the source as well.
        let name = "\(item.title), \(item.source.label)"
        let pick: (String) -> Void = { [weak model] in model?.changeSkill(item.key, to: $0, reviewedRevision: inventoryRevision) }

        let title = V.row(item.title, lines: row.lines, open: item.source.reference.map { _ in { [weak self] in self?.showSkillSource(item.key) } })
        // Nothing tells which choice is in effect, so there is none to show or to change.
        guard item.effective != nil else { return title }

        var controls: [UIView] = []
        if let confirm = row.confirm {
            let button = V.button(confirm.title, primary: false, enabled: canEdit) { pick(confirm.delivery.rawValue) }
            button.configuration?.background.strokeColor = PaperPalette.inkFaint
            button.configuration?.background.strokeWidth = 1
            button.accessibilityLabel = String(localized: row.overLimit
                ? .Configuration.makeupUseFor(choice: confirm.delivery.title, skill: name)
                : .Configuration.makeupKeepFor(choice: confirm.delivery.title, skill: name))
            let line = V.stack([button, UIView()], axis: .horizontal)
            controls.append(line)
        }
        let choices = Wire.SkillDelivery.allCases
        let control = UISegmentedControl(items: choices.map(\.title))
        control.selectedSegmentIndex = row.selected.flatMap(choices.firstIndex(of:)) ?? UISegmentedControl.noSegment
        control.backgroundColor = PaperPalette.card
        control.selectedSegmentTintColor = PaperPalette.amberWash
        control.accessibilityLabel = name
        control.isEnabled = canEdit && !row.locked
        for (index, choice) in choices.enumerated() {
            // Disabling the selected segment clears the selection, so a locked skill would show no choice at all.
            control.setEnabled(choice == row.selected || row.offered.contains(choice), forSegmentAt: index)
        }
        control.addAction(UIAction { [weak control] _ in
            guard let index = control?.selectedSegmentIndex, choices.indices.contains(index) else { return }
            pick(choices[index].rawValue)
        }, for: .valueChanged)
        let line = V.stack([control, skillEnd(row, name: name, canEdit: canEdit) { pick("default") }], axis: .horizontal)
        line.alignment = .center
        controls.append(line)
        return V.stack([title, V.inset(V.stack(controls, gap: 6), .init(top: 0, left: 14, bottom: 8, right: 4))])
    }

    /// The place after a skill's choices: the reset arrow, a lock, or nothing. Every row keeps it, so the choices
    /// of all rows are equally wide.
    private func skillEnd(_ row: ConfigurationSkillRow, name: String, canEdit: Bool, reset: @escaping () -> Void) -> UIView {
        let end: UIView
        if let resetTo = row.resetTo {
            let button = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "arrow.counterclockwise")) { _ in reset() })
            button.tintColor = PaperPalette.inkSoft
            button.isEnabled = canEdit
            button.accessibilityLabel = String(localized: .Configuration.makeupResetTo(skill: name, choice: resetTo.title))
            end = button
        } else if row.locked {
            let lock = UIImageView(image: UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13)))
            lock.contentMode = .center
            lock.tintColor = PaperPalette.inkFaint
            lock.isAccessibilityElement = true
            lock.accessibilityLabel = String(localized: .Configuration.makeupSkillLocked(skill: name))
            end = lock
        } else {
            end = UIView()
        }
        end.widthAnchor.constraint(equalToConstant: 44).isActive = true
        end.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return end
    }
}
