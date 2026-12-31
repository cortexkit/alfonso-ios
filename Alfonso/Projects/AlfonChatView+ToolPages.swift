import UIKit

extension AlfonChatViewController {
    func selectNoticeCard(_ source: NoticeCardSource, from presenter: UIViewController? = nil) {
        guard toolPageOpenTask == nil, let template = source.page,
              let input = source.record.templateInput(page: true) else { return }
        let openedFromSheet = presenter != nil
        toolPageOpenTask = Task { @MainActor [weak self, weak presenter] in
            guard let self else { return }
            defer { self.toolPageOpenTask = nil }
            let width = presenter.map { max(1, $0.view.bounds.width - 40) } ?? viewBoundsWidthForToolPage()
            let prepare = toolPagePrepare
            var context = toolPageContext()
            context.pageTitle = ModuleNames.name(for: source.record.sender)
            let category = (presenter ?? self).traitCollection.preferredContentSizeCategory
            let layout = context.pageLayout(category: category)
            guard let prepared = await prepare(template, input, width, RichTextStyleTable.contentSizeCategory, layout),
                  !Task.isCancelled else { return }
            if openedFromSheet, presenter?.viewIfLoaded?.window == nil { return }
            switch prepared {
            case .appPage(let id):
                if let target = AppPageTarget(id: id), let action = toolAppPageAction(for: target) {
                    if let presenter { presenter.dismiss(animated: true, completion: action) }
                    else { action() }
                }
            case .content(let measurement):
                let page = ToolPageViewController(notice: source, measurement: measurement,
                    context: context, contentWidth: width,
                    shells: toolShellsModel) { nextWidth in
                        await prepare(template, input, nextWidth, RichTextStyleTable.contentSizeCategory, layout)
                    }
                if let presenter {
                    guard presenter.presentedViewController == nil else { return }
                    page.dismissBeforeOpening = { [weak presenter] end in presenter?.dismiss(animated: true, completion: end) }
                    presenter.present(UINavigationController(rootViewController: page), animated: true)
                } else {
                    toolPagePresent(.page(page))
                }
            }
        }
    }

    func selectToolCall(_ call: AgentToolCall) {
        guard toolPageOpenTask == nil else { return }
        toolPageOpenTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.toolPageOpenTask = nil }
            await self.openToolCall(call)
        }
    }

    /// Only a row tap may follow a template's app-page target. Stepping inside
    /// the sheet keeps the reader there, even when the next call has a target.
    func openToolCall(_ call: AgentToolCall) async {
        guard presentedViewController == nil else { return }
        let isPeerSend = call.name == "peer_send"
        let sender = isPeerSend && pushPeerThread != nil ? levelWiring.agentID : nil
        if let sender, let recipient = PeerSendRecipient.recorded(for: call, in: toolDisplay.cache.records,
            name: { toolPageDirectory.entry(agentID: $0)?.name }),
           presentPeerSend(from: sender, to: recipient) { return }
        let readForRecipient = sender != nil && call.argumentsTruncated
        let exact = readForRecipient ? await toolPageWholeCall(call) : nil
        guard !Task.isCancelled, presentedViewController == nil else { return }
        if let sender, let recipient = PeerSendRecipient.of(
            call.argumentsTruncated ? exact : call, directory: toolPageDirectory, replySender: { [weak self] pmid in
                guard let self else { return nil }
                return PeerSendRecipient.sender(ofPeerMessage: pmid, in: self.heldMessages)
            }),
           presentPeerSend(from: sender, to: recipient) { return }

        let content: ToolCallPageContent?
        if callPageTemplate(for: call, in: toolDisplay) != nil {
            let held = isPeerSend ? nil : heldRunningPageCall(for: call)
            let wholeCall: AgentToolCall? = if let held { held }
                else { readForRecipient ? exact : await toolPageWholeCall(call) }
            content = await prepareCallPage(call, wholeCall: wholeCall, width: viewBoundsWidthForToolPage(),
                category: traitCollection.preferredContentSizeCategory, allowsAppPage: held == nil)
        } else if exact == nil, call.phase == .running {
            // Nothing more can be read of it yet, so its page is what the chat holds.
            content = await describedPage(call, wholeCall: nil, records: toolDisplay.cache.recordsReply(for: call.callKey),
                width: viewBoundsWidthForToolPage(), category: traitCollection.preferredContentSizeCategory)
        } else {
            content = exact.map { .init(exact: $0) }
        }
        guard !Task.isCancelled, presentedViewController == nil else { return }
        if isPeerSend {
            if let sender, let recipient = PeerSendRecipient.fromPage(content?.target, directory: toolPageDirectory),
               presentPeerSend(from: sender, to: recipient) { return }
        } else if let target = content?.target, let action = toolAppPageAction(for: target) {
            toolPagePresent(.route(target, action: action))
            return
        }
        let page = ToolCallDetailViewController(call: call, notices: toolDisplay.notices,
            content: content, author: agentLabel, contextDetails: toolContextDetails,
            display: toolDisplay, computerName: computerName,
            readContext: { [client, harness, session] in
                try await RequestContextReply.read(using: client, harness: harness, session: session)
            },
            messages: { [weak self] in self?.heldCallMessages ?? [] }, prepare: { [weak self] call, width, category in
                guard let self else { return .init() }
                let wholeCall = await self.toolPageWholeCall(call)
                let content = await self.prepareCallPage(call, wholeCall: wholeCall, width: width, category: category)
                guard content.target != nil else { return content }
                // Its own page is a screen of the app, such as an ask. Stepping
                // from call to call stays in the sheet and shows the call itself.
                return await self.describedPage(call, wholeCall: wholeCall, records: self.toolDisplay.cache.recordsReply(for: call.callKey),
                                                width: width, category: category)
            })
        toolPagePresent(.sheet(page))
    }

    private func presentPeerSend(from sender: String, to recipient: PeerSendRecipient) -> Bool {
        guard let push = pushPeerThread else { return false }
        let route = PeerThreadRoute(computerKey: client.computerID, agentID: sender, otherAgentID: recipient.agentID,
                                    agentName: agentLabel, otherName: recipient.knownName)
        toolPagePresent(.route(.peer(agentID: recipient.agentID), action: { push(route) }))
        return true
    }

    func toolCallTranscriptChanged() {
        let navigation = presentedViewController as? UINavigationController
        (navigation?.topViewController as? ToolCallDetailViewController)?.toolBody.transcriptChanged()
    }

    private func callPageTemplate(for call: AgentToolCall, in display: ToolDisplayStore) -> ToolRowTemplate? {
        guard let pin = call.schemaPin, let digest = display.view(for: pin)?.page else { return nil }
        return display.admittedTemplate(for: digest, profile: .page)
    }

    /// The whole call for a running call's page, taken from the chat.
    ///
    /// A call that runs may not be stored yet, so it can't be read whole. When
    /// the chat has every input field uncut, that input is the whole input, and
    /// the page can draw its template (and a running command's output) at once.
    /// A call without a key keeps the plain page, because the template input
    /// matches the call by its key.
    private func heldRunningPageCall(for call: AgentToolCall) -> AgentToolCall? {
        // The tapped row may have been drawn just before the call ended.
        guard call.phase == .running, toolDisplay.isRunning(call), call.callKey?.isEmpty == false,
              call.inputTruncatedFields.isEmpty, let input = call.input,
              ToolCallJSON.decode(input) is [String: Any] else { return nil }
        var whole = call
        whole.argumentsJSON = input
        whole.argumentsTruncated = false
        return whole
    }

    /// A whole call can be read without a phase while it still runs. Its page
    /// then gets the phase from the chat, so a running template (a command's live output) keeps drawing.
    private func withLivePhase(_ whole: AgentToolCall, for row: AgentToolCall) -> AgentToolCall {
        guard row.messageOrdinal != nil, row.phase == nil || row.phase == .running,
              row.hasNoRecordedOutcome, whole.phase == nil, whole.hasNoRecordedOutcome else { return whole }
        // The chat's own entry says whether the call still runs.
        let held = heldMessages.lazy.flatMap(\.toolCalls).last { $0.names.isSameCall(as: row.names) }
        guard held?.phase == .running, held?.finishedAtMs == nil else { return whole }
        var resolved = whole
        resolved.phase = .running
        return resolved
    }

    private func callPageInput(for call: AgentToolCall, wholeCall: AgentToolCall, records: ToolCallRecordsReply,
                               detail: ToolCallDetailReply? = nil, reads: [String: ToolPageReads.Value] = [:]) -> ToolCallTemplateInput? {
        var exact = wholeCall
        if call.name == "bash" {
            exact.phase = ToolPageCommandState(row: call, exact: wholeCall, records: records).phase
        }
        return ToolCallTemplateInput.page(for: call, wholeCall: exact, records: records, detail: detail, reads: reads)
    }

    private func prepareCallPage(_ call: AgentToolCall, wholeCall: AgentToolCall?, width: CGFloat,
                                 category: UIContentSizeCategory, allowsAppPage: Bool = true) async -> ToolCallPageContent {
        let display = toolDisplay
        let wholeCall = wholeCall.map { withLivePhase($0, for: call) }
        // A watch can update the cache while the page is being measured. Give
        // the page the snapshot it drew so its observer sees that change.
        let records = display.cache.recordsReply(for: call.callKey)
        guard let template = callPageTemplate(for: call, in: display), let wholeCall,
              let input = callPageInput(for: call, wholeCall: wholeCall, records: records)
        else { return await describedPage(call, wholeCall: wholeCall, records: records, width: width, category: category) }

        let reads = display.pageReads(for: call, template: template)
        var context = toolPageContext()
        context.pageTitle = call.pageFileTitle?.name ?? call.name
        var layout = context.pageLayout(category: category)
        layout.shellOutputs = [:]
        layout.resultFiles = wholeCall.files(for: call)
        layout.fileScope = context.fileScope(for: call, records: records, detail: nil)
        guard let prepared = await toolPagePrepare(
            template, input, width, RichTextStyleTable.contentSizeCategory, layout)
        else { return await describedPage(call, wholeCall: wholeCall, records: records, width: width, category: category) }
        switch prepared {
        case .appPage(let id):
            if allowsAppPage { return .init(exact: wholeCall, target: AppPageTarget(id: id)) }
            return await describedPage(call, wholeCall: wholeCall, records: records, width: width, category: category)
        case .content(let measurement):
            let page = ToolPageViewController(
                call: call, wholeCall: wholeCall,
                records: records, measurement: measurement,
                context: context, contentWidth: width,
                display: display,
                loadWholeCall: { [weak self] in
                    guard let self, let whole = await self.toolPageWholeCall(call) else { return nil }
                    return self.withLivePhase(whole, for: call)
                },
                loadDetail: { [weak self] in await self?.toolDisplay.detail(for: call) },
                prepare: { [weak self] original, whole, records, detail, nextWidth in
                    guard let self, let input = self.callPageInput(
                        for: original, wholeCall: whole, records: records, detail: detail, reads: reads?.values ?? [:])
                    else { return nil }
                    var layout = layout
                    layout.resultFiles = whole.files(for: original)
                    layout.fileScope = context.fileScope(for: original, records: records, detail: detail)
                    return await self.toolPagePrepare(
                        template, input, nextWidth, RichTextStyleTable.contentSizeCategory, layout)
                },
                openShells: call.name == "bash" && toolShellsModel != nil ? toolShellsAction : nil,
                shells: toolShellsModel, session: session, embedded: true)
            page.follow(reads)
            return .init(exact: wholeCall, template: page)
        }
    }

    /// The page of a call whose module sent none: the library that the three
    /// apps share describes it.
    private func describedPage(_ call: AgentToolCall, wholeCall: AgentToolCall?, records: ToolCallRecordsReply,
                               width: CGFloat, category: UIContentSizeCategory) async -> ToolCallPageContent {
        let plain = ToolCallPageContent(exact: wholeCall)
        // The plain page says when a call couldn't be read whole. One that
        // still runs has nothing more to read than what the chat holds.
        guard wholeCall != nil || toolDisplay.isRunning(call), let view = await callView(call, wholeCall: wholeCall, records: records, detail: nil) else { return plain }
        var context = toolPageContext()
        context.pageTitle = view.title
        var layout = context.pageLayout(category: category)
        layout.resultFiles = wholeCall?.files(for: call) ?? []
        layout.fileScope = context.fileScope(for: call, records: records, detail: nil)
        let measurement = await ToolRowPreparer.shared.prepare(view, width: width, page: layout)
        let page = ToolPageViewController(
            call: call, wholeCall: wholeCall ?? call, records: records, measurement: measurement,
            context: context, contentWidth: width, display: toolDisplay,
            loadWholeCall: { [weak self] in
                guard let self, let whole = await self.toolPageWholeCall(call) else { return nil }
                return self.withLivePhase(whole, for: call)
            },
            loadDetail: { [weak self] in await self?.toolDisplay.detail(for: call) },
            prepare: { [weak self] original, whole, records, detail, nextWidth in
                guard let self, let view = await self.callView(original, wholeCall: whole, records: records, detail: detail) else { return nil }
                var layout = layout
                layout.resultFiles = whole.files(for: original)
                layout.fileScope = context.fileScope(for: original, records: records, detail: detail)
                return .content(await ToolRowPreparer.shared.prepare(view, width: nextWidth, page: layout))
            },
            openShells: call.name == "bash" && toolShellsModel != nil ? toolShellsAction : nil,
            shells: toolShellsModel, session: session, embedded: true)
        return .init(exact: wholeCall, template: page, title: view.title)
    }

    private func callView(_ call: AgentToolCall, wholeCall: AgentToolCall?, records: ToolCallRecordsReply,
                          detail: ToolCallDetailReply?) async -> CallView? {
        let author = linkScope.reviewTarget.map { (id: $0.agentID, name: $0.agentName) }
        guard let input = CallViewInput(call: call, whole: wholeCall, records: records, detail: detail,
                                        isRunning: toolDisplay.isRunning(call), author: author,
                                        names: toolPageDirectory.namesByAgentID),
              !input.isShortened, let shown = await callViewShown(input) else { return nil }
        return RichJSON.parse(shown).flatMap(CallView.init(shown:))
    }

    private func toolPageContext() -> ToolComponentContext {
        var context = ToolComponentContext(client: client)
        context.pictureThumbnail = { [client, harness, session, toolPageThumbnailStore] digest in
            try await OccipitalMedia.thumbnail(client: client, harness: harness, session: session,
                                               sha256: digest, cache: toolPageThumbnailStore)
        }
        context.pictureWhole = { [client, harness, session] digest in
            guard case .available(let picture)? = try? await OccipitalMedia.full(
                client: client, harness: harness, session: session, sha256: digest) else { return nil }
            return picture.bytes
        }
        context.profile = .page
        context.directory = toolPageDirectory
        context.links = toolPageLinks
        context.linkScope = linkScope
        context.workItemAction = { [weak scope = linkScope] id in
            scope?.openWakeWorkItem.map { open in { open(id) } }
        }
        context.shellAction = { [weak self] taskID in
            guard let self, let shells = self.toolShellsModel, shells.offer == .offered,
                  shells.state.rows[taskID] != nil,
                  let open = self.toolShellTaskAction else { return nil }
            return { open(taskID) }
        }
        context.peerAction = { [weak self] id in self?.toolAppPageAction(for: .peer(agentID: id)) }
        return context
    }

    private func viewBoundsWidthForToolPage() -> CGFloat {
        view.bounds.width > 40 ? view.bounds.width - 40 : 320
    }

    /// Nil means the target cannot open here; the caller then uses the sheet.
    func toolAppPageAction(for target: AppPageTarget) -> (() -> Void)? {
        switch target {
        case .ask(let requestID):
            return toolLinkAction(.ask(requestID: requestID))
        case .artifact(let id):
            return toolLinkAction(.artifact(id: id))
        case .workItem(let id):
            guard let open = linkScope.openWakeWorkItem else { return nil }
            return { open(id) }
        case .peer(let otherID):
            guard let own = linkScope.reviewTarget,
                  let other = toolPageDirectory.entry(agentID: otherID),
                  let push = pushPeerThread else { return nil }
            let route = PeerThreadRoute(
                computerKey: client.computerID, agentID: own.agentID, otherAgentID: otherID,
                agentName: own.agentName ?? String(localized: .Reviews.theFonso), otherName: other.name)
            return { push(route) }
        }
    }

    private func toolLinkAction(_ target: ChatLinkTarget) -> (() -> Void)? {
        let links = toolPageLinks
        let scope = linkScope
        guard links.opens(target, scope: scope) else { return nil }
        return { links.open(target, words: "", scope: scope, source: nil) }
    }
}
