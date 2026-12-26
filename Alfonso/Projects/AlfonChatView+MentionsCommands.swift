import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

extension AlfonChatViewController {
    /// The command suggestions and cards stand in the stack just above the
    /// bar, under the jump control. Their height is set from the palette's
    /// state (`CommandOverlayLayout`) before they draw.
    private func buildCommandOverlay() {
        let commandOverlay = CommandOverlayView()
        self.commandOverlay = commandOverlay
        commandOverlay.onPick = { [weak self] command in self?.pickCommand(command) }
        commandOverlay.onOpen = { [weak self] target in self?.openCommandTarget(target) }
        commandOverlay.onDismiss = { [weak self] in self?.commandPalette.dismissResult() }
        commandOverlay.onToggleTable = { [weak self] in self?.commandPalette.tableExpanded.toggle() }
        commandOverlay.onArgumentEdit = { [weak self] key, input in self?.commandPalette.setArgument(input, for: key) }
        commandOverlay.isHidden = true
        let index = composerStack.arrangedSubviews.firstIndex(of: mentionList) ?? composerStack.arrangedSubviews.count
        composerStack.insertArrangedSubview(commandOverlay, at: index)
        let height = commandOverlay.heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true
        commandOverlayHeight = height
    }

    /// Draws what the command palette holds: the overlay's card and height,
    /// and the command row in the bar.
    func updateCommandUI() {
        guard !isReadOnly else { return }
        let content = CommandOverlayLayout.content(of: commandPalette)
        let width = view.bounds.width
        let height = CommandOverlayLayout.height(of: content, width: width)
        if height > 0, commandOverlay == nil { buildCommandOverlay() }
        if let commandOverlay {
            if commandOverlayHeight?.constant != height {
                commandOverlayHeight?.constant = height
            }
            commandOverlay.show(content, width: width)
            commandOverlay.isHidden = height == 0
        }
        if commandPalette.picked?.id != lastPickedCommandID {
            // The bar widens for a command and settles back without one.
            lastPickedCommandID = commandPalette.picked?.id
            updateComposer()
        }
        if let command = commandPalette.picked {
            commandRow.configure(
                command: command, snapshot: commandPalette.runSnapshot,
                running: commandPalette.phase != .idle, hidesRun: commandPalette.showsSummarizer)
            composerContainer.setCommandRow(commandRow)
        } else {
            composerContainer.setCommandRow(nil)
        }
        updateMentions()
        updateSummarizerVisibility()
        updateSummarizerLine()
    }

    /// The names to mention stand in the stack just above the bar, beside
    /// the command overlay. Their height is set from the names offered
    /// (`MentionSuggestionListView.height(of:)`) before they draw.
    func buildMentionList() {
        mentionList.onPick = { [weak self] target in self?.pickMention(target) }
        mentionList.isHidden = true
        composerStack.addArrangedSubview(mentionList)
        let height = mentionList.heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true
        mentionListHeight = height
    }

    /// Offers names while the caret follows an "@" and the start of a name
    /// in the bar. Never while the command overlay shows something, so only
    /// one list is open at a time, and never while a command holds the bar.
    func updateMentions() {
        guard !isReadOnly else { return }
        // While a voice message is recorded or turned into text, the strip
        // holds the bar and the names close; they come back with the field.
        // Checked first, so no mention work runs while the names can't show.
        let offers = (madeVoiceSession?.phase ?? .idle) == .idle && composer.isEditing && availability.canSend
            && commandPalette.picked == nil && CommandOverlayLayout.content(of: commandPalette) == .none
        let query = offers ? MentionDraft.query(in: composerField) : nil
        // The caret isn't after an "@" and the list is already closed:
        // nothing to offer and nothing to take down, as on most keystrokes.
        if query == nil, mentionQuery == nil, mentionList.isHidden { return }
        mentionListUpdates += 1
        var items: [MentionSuggestionItem] = []
        if let query { items = mentionSource(query.prefix) }
        mentionQuery = items.isEmpty ? nil : query
        let height = MentionSuggestionListView.height(of: items)
        if mentionListHeight?.constant != height { mentionListHeight?.constant = height }
        mentionList.show(items, typed: query?.prefix ?? "")
        mentionList.isHidden = items.isEmpty
    }
}

extension AlfonChatViewController {
    /// Puts a chip for the picked name in place of the "@" and the letters
    /// typed after it. The edit then runs through `textViewDidChange` as
    /// typing does, which saves the draft and closes the list.
    func pickMention(_ target: MentionTarget) {
        guard let query = mentionQuery else { return }
        Haptics.play(.selection)
        // The chip replaces the typed "@" and letters without passing through
        // `shouldChangeTextIn`, so the transcribed spans hear of the edit here,
        // from the field's length before and after it.
        let before = composerField.textStorage.length
        isPickingMention = true
        MentionDraft.insert(target, replacing: query, in: composerField)
        isPickingMention = false
        let replacement = query.range.length + composerField.textStorage.length - before
        voiceSpans.edited(range: query.range, replacementLength: replacement)
        voiceTextChanged()
    }
}

extension AlfonChatViewController {
    /// The names the bar offers now, in order, for tests.
    var mentionNamesForTesting: [String] {
        mentionList.isHidden ? [] : mentionList.items.compactMap(\.target?.name)
    }

    /// Taps the offered name `name`, for tests.
    func pickMentionForTesting(_ name: String) { mentionList.pickForTesting(name) }

    /// Puts a suggested command in the bar in place of the slash draft.
    func pickCommand(_ command: UserCommand) {
        draft = ""
        composerField.text = ""
        voiceTextChanged()
        compositions.setDraft("", for: session, on: client.computerID)
        compositions.setQuoteDocument(nil, for: session, on: client.computerID)
        commandPalette.pick(command)
        commandPalette.draftChanged("")
        updateComposer()
        if !command.args.isEmpty, commandOverlay?.focusFirstArgumentField() != true {
            composerField.resignFirstResponder()
        }
    }

    /// Opens what a run pointed at, by the chat's own routes: an ask's page,
    /// or an artifact in the reader.
    private func openCommandTarget(_ target: UserCommandRunReply.Open) {
        switch target.kind {
        case "ask":
            ChatLinks.shared.openAsk?(target.id)
        case "artifact":
            guard let commandOverlay else { return }
            Task { _ = await linkScope.confirmAndOpen(.artifact(id: target.id), from: commandOverlay) }
        default:
            break
        }
    }
}
