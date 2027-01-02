/// Every management operation this app sends to a daemon over fed.
///
/// Keeping the wire names in one vocabulary makes the app's daemon surface
/// enumerable. Callers use the cases rather than repeating string literals, so
/// an availability probe and the call it protects cannot drift apart.
package enum FedOperation: String, CaseIterable, Sendable {
    case githubBot = "github.bot"
    case chatBotsList = "chat_bots.list"
    case chatBotsWatch = "chat_bots.watch"
    case chatBotsConnect = "chat_bots.connect"
    case chatBotsSetAgent = "chat_bots.set_agent"
    case chatBotsRemove = "chat_bots.remove"
    case chatBotsSwitchOn = "chat_bots.switch_on"
    case chatPeopleLinkMe = "chat_people.link_me"
    case chatPeopleAllow = "chat_people.allow"
    case chatPeopleIgnore = "chat_people.ignore"
    case chatPeopleRemove = "chat_people.remove"
    case keyTakeBack = "key.take_back"
    case mailAssignmentsRead = "mail.assignments_read"
    case mailAssignmentsWatch = "mail.assignments_watch"
    case mailPrepare = "mail.prepare"
    case mailCommit = "mail.commit"
    case mailResult = "mail.result"
    case mailSourceAddresses = "mail.source_addresses"
    case mailSourceState = "mail.source_state"
    case mailSourceStateWatch = "mail.source_state_watch"
    case mailGapSeen = "mail.gap_seen"

    case noticeList = "notice.list"
    case noticeRead = "notice.read"
    case noticeDismiss = "notice.dismiss"
    case noticeMute = "notice.mute"
    case noticeUnmute = "notice.unmute"
    case noticeWatch = "notice.watch"
    case presenceReport = "presence.report"
    case askListPendingForUser = "ask.list_pending_for_user"
    case askGet = "ask.get"
    case askPersistAnswer = "ask.persist_answer"
    case askAttachmentContent = "ask.attachment_content"
    case askRequestClarification = "ask.request_clarification"
    /// Dismisses a question only at the revision the phone showed
    /// (`expectedRevision`), and refuses with `ask_revised` and the current
    /// question when the agent changed it since. The phone never dismisses
    /// with the unchecked `ask.resolve_user_ask`, which can't refuse a
    /// question that changed.
    case askResolveUserAskChecked = "ask.resolve_user_ask_checked"
    case askKeepForLater = "ask.keep_for_later"
    case askReopen = "ask.reopen"
    /// The watch that stands in for `ask.list_pending_for_user` on a computer
    /// that offers it.
    case askWatchPendingForUser = "ask.watch_pending_for_user"

    case consentListPending = "consent.list_pending"
    case consentGet = "consent.get"
    case consentAnswer = "consent.answer"
    /// The watch that stands in for `consent.list_pending` on a computer that
    /// offers it.
    case consentWatchPending = "consent.watch_pending"
    /// Fetches a pending card's temporary preview text and a one-off
    /// challenge for this device. Classed with the reads: it changes no card,
    /// although each call replaces the challenge this device was given before.
    case consentPreviewOpen = "consent.preview_open"
    /// The permissions behind the ticked options of an ordinary card, which
    /// this phone signs with its yes. Changes nothing on the computer.
    case consentPickedGrants = "consent.picked_grants"
    /// The answers a computer's Approvals keeps, newest first, a page at a
    /// time, and deleting them all. An older Approvals offers neither.
    case consentHistory = "consent.history"
    case consentHistoryDelete = "consent.history_delete"

    /// Callosum's phone consent key, which signs this phone's approval of a
    /// settings change on the computer (`config_plan` cards): the status read
    /// (`{}`) and the registration (`{public_key}`). Callosum offers both only
    /// to a phone whose session passed App Attest.
    case consentKeyStatus = "callosum.consent_key_status"
    case consentKeyRegister = "callosum.consent_key_register"
    case approvalKeyStanding = "callosum.approval_key_standing"
    /// The phone's tap key on a computer (`TapKeyRegistry`): the status read
    /// (`{}`) and the registration (`{statement, signature}`), offered to the
    /// same sessions as the consent key's. An older Callosum has neither.
    case tapKeyStatus = "callosum.tap_key_status"
    case tapKeyRegister = "callosum.tap_key_register"
    case presenceWatch = "callosum.presence_watch"
    case presenceAnswer = "callosum.presence_answer"
    case presenceRequestStatus = "callosum.presence_request_status"
    case ownDeclaredOperationsRead = "callosum.own_declared_operations_read"
    case ownDeclaredOperationsWatch = "callosum.own_declared_operations_watch"
    /// Whether this computer has recorded proof that this phone runs the
    /// official app, and from newer Callosum whether this session proved its key.
    case ownProofRead = "callosum.own_proof_read"
    /// How far a computer is with taking over from a lost one, and what is left for the person to do afterwards: one reading, the
    /// watch that stands in for it, and a tick on one of the tasks.
    case restoreRead = "callosum.restore_read"
    case restoreWatch = "callosum.restore_watch"
    case restoreTodoSet = "callosum.restore_todo_set"
    case computerPageRead = "callosum.computer_page_read"
    case computerRead = "callosum.computer_read"
    case computerNotes = "callosum.computer_notes"
    /// The two steps of an update that the person starts from another device (`computer-update/v1`).
    case computerUpdateAccept = "callosum.computer_update_accept"
    case computerUpdateStart = "callosum.computer_update_start"
    case computerPageWatch = "callosum.computer_page_watch"
    case phoneRename = "callosum.phone_rename"
    case phoneUnpair = "callosum.phone_unpair"
    // The computer waits for “Verify it’s you” on an approval device. Keep the
    // transport's full five-minute deadline; this is not a short UI request.
    case phoneIntroduce = "callosum.phone_introduce"
    case phoneLeave = "callosum.phone_leave"
    /// Whether the computer takes this phone's signed statement about a new one, and that statement itself.
    case computerApprovalReady = "callosum.computer_approval_ready"
    case computerApprovalDeliver = "callosum.computer_approval_deliver"

    case permissionsListAll = "permissions.list_all"
    case permissionsRevoke = "permissions.revoke"
    /// Ends, on every device, the note that a computer's permissions come from an older day.
    case permissionsWentBackSeen = "permissions.went_back_seen"
    /// What this phone has to sign so that a permission counts on a stricter
    /// computer, or so that a refusal of several computers goes away. It
    /// stores nothing. The second call brings the signed records there. An
    /// older Approvals has neither.
    case permissionsPrepare = "permissions.prepare"
    case fleetRecordPublish = "fleet.record_publish"

    case userGet = "user.get"
    case userSet = "user.set"
    case userScopeInventory = "enumerate"
    case projectRegister = "register"
    case projectComputers = "project.computers"

    case sessionEnqueueUserMessage = "session.enqueue_user_message"
    case sessionStop = "session.stop"
    case sessionMedia = "session.media"
    case sessionTranscriptPage = "session.transcript_page"
    /// A chat as one list of finished entries (`ChatListFeed`).
    case sessionChatWatch = "session.chat_watch"
    case sessionChatRead = "session.chat_read"
    case sessionChatTakeBack = "session.chat_take_back"
    case sessionRetryUnsent = "session.retry_unsent"
    case sessionDetails = "session.details"

    /// The commands a person can run on a chat's session, which Occipital
    /// relays from the modules that declare them (user-commands/v1): the
    /// list for one session, one command's preview, and a run.
    case commandsList = "commands.list"
    case commandsPreview = "commands.preview"
    case commandsRun = "commands.run"

    case sessionToolDetail = "session.tool_detail"
    case sessionViewRead = "session.view_read"
    case sessionRequestContext = "session.request_context"
    case displayViews = "display.views"
    case displayTemplate = "display.template"
    /// The model catalog's own name for each model id, so this phone and the
    /// desktop name a model the same way (see `ModelNamesStore`).
    case displayModelNames = "display.model_names"

    case agentSessions = "agent.sessions"
    case agentSessionForHarness = "agent.session_for_harness"
    case agentFleetIdentity = "agent.fleet_identity"
    case fleetStatus = "fleet.status"
    case fleetStatusWatch = "fleet.status_watch"
    case dndSet = "dnd.set"
    case dndClear = "dnd.clear"
    case agentAvatarRead = "agent.avatar_read"
    case agentWhereMany = "agent.where_many"
    /// Watches that stand in for `agent.fleet_identity` and `agent.where_many`
    /// on a computer that offers them.
    case agentFleetIdentityWatch = "agent.fleet_identity_watch"
    case agentWhereWatch = "agent.where_watch"
    /// One agent's delegated work, closed asks and status history, for its
    /// details page. Prefrontal serves it only to a paired phone.
    case agentDetails = "agent.details"
    case agentHire = "agent.hire"
    case agentPersonaChoices = "agent.persona_choices"
    case agentConfiguration = "agent.configuration"
    case agentConfigurationWatch = "agent.configuration_watch"
    case agentConfigure = "agent.configure"
    case workerRoles = "worker.roles"
    /// Pauses, resumes or stops one execution of a Fonso's worker, and what of that can be done now. Only a computer whose Agent
    /// Coordination provides `worker-control/v1` has them (`WorkerControl`).
    case workerControl = "worker.control"
    case workerControlState = "worker.control_state"
    case projectGetPack = "project.get_pack"
    case projectKinds = "project.kinds"
    case projectGetDomain = "project.get_domain"
    case projectSetDomain = "project.set_domain"
    case projectApproveRootConfirmed = "approve_root_confirmed"
    case workspaceApproveRootConfirmed = "approve_workspace_root_confirmed"
    case projectSetPack = "project.set_pack"
    case projectClearPack = "project.clear_pack"
    case projectPackChangePreview = "project.pack_change_preview"
    case catalogInstalled = "catalog.installed"
    case catalogInstalledWatch = "catalog.installed_watch"
    case catalogReviewPrepare = "catalog.review_prepare"
    case catalogReviewGet = "catalog.review_get"
    case catalogReviewSource = "catalog.review_source"
    case catalogReviewCompare = "catalog.review_compare"
    /// The permissions behind the ticks of a review, for this phone to sign. Nothing is stored on the computer.
    case catalogReviewPickedGrants = "catalog.review_picked_grants"
    case catalogReviewApplyChecked = "catalog.review_apply_checked"
    case catalogReviewStatus = "catalog.review_status"
    /// Changes automatic package updates only for the registry and log position
    /// the phone displayed. The computer requests confirmation on this device
    /// before it applies the tracked change.
    case catalogAutoUpdatesSet = "catalog.auto_updates_set"
    case pluginAccessList = "plugin_access.list"
    /// What this phone has to sign so that a Fonso may use a plugin on all of the person's computers. It stores nothing. An older Service
    /// Connections doesn't have it.
    case pluginAccessPrepare = "plugin_access.prepare"
    case pluginAccessGrant = "plugin_access.grant"
    case abilityAccessList = "ability_access.list"
    case abilityAccessChoices = "ability_access.choices"
    case abilityAccessGrant = "ability_access.grant"
    case abilityAccessRevoke = "ability_access.revoke"
    case agentSwitchHarness = "agent.switch_harness"
    case agentSwitchHarnessCancel = "agent.switch_harness_cancel"
    case agentSwitchStatus = "agent.switch_status"
    case agentSwitchStatusWatch = "agent.switch_status_watch"
    /// Which harnesses a Fonso can move to now, one entry per harness
    /// `agent.switch_harness` knows, each with the code that move would be
    /// refused with. Prefrontal serves it only to a paired device.
    case agentSwitchTargets = "agent.switch_targets"
    /// A Fonso's move to another of the person's computers, served by the computer it leaves (`ComputerMoveWire`).
    case agentMove = "agent.move"
    case agentMoveAbort = "agent.move_abort"
    case agentMoveStatus = "agent.move_status"
    case agentMoves = "agent.moves"
    /// Every computer of the person, each with whether it can read the Fonso's data.
    case agentArchiveTargets = "agent.archive_targets"
    case peerThread = "peer.thread"
    /// How one consult or spec campaign ran: its steps and how they follow
    /// from each other. Read-only and polled (no watch); prefrontal serves it only
    /// to a paired phone's attested route.
    case workGraph = "work.graph"
    case awaitedApprovals = "awaited_work.approvals"
    case awaitedApprovalsWatch = "awaited_work.approvals_watch"
    /// Every quota reading the computer holds, from insula.
    case usageGet = "usage.get"
    /// insula's watch that stands in for `usage.get`.
    case usageWatch = "usage.watch"

    /// Spending Tracker's fleet-wide readings, recent events, and change notices.
    case spendLimitsStatus = "spend.limits.status"
    case spendLimitsEvents = "spend.limits.events"
    case spendLimitsSubscribe = "spend.limits.subscribe"
    /// Which media rule decides each kind of generated media for one Alfonso,
    /// optionally in one project. Read-only: it runs no job and saves nothing.
    case spendLimitsMediaCheck = "spend.limits.media_check"

    /// The prompt-cache steps of one session, as astrocyte, the usage feed
    /// provider, serves them: a paged read of the live feed, a subscription
    /// that says a step was committed, and the per-session history that
    /// reaches further back than the feed holds.
    case usageStepsRead = "usage.steps.read"
    case usageStepsSubscribe = "usage.steps.subscribe"
    case usageCacheSteps = "usage.cache.steps"
    case usageStepsContext = "usage.steps.context"
    /// Magic Context's read of one session's stored data, one section at a
    /// time. The session details page reads its `token_breakdown` section:
    /// what fills the session's context, part by part.
    case sessionDataRead = "session_data.read"
    /// Magic Context's account of why it changed a session's prompt: its
    /// decision, cause and what changed, for the model steps the caller names.
    case contextCacheWhy = "context.cache_why"
    case contextStates = "context.states"
    case contextWatch = "context.watch"
    case contextSearch = "context.search"
    /// Uses one of a Codex account's saved resets. insula serves it only to a
    /// paired phone's route.
    case usageUseSavedReset = "usage.use_saved_reset"
    /// basal's flows, the small automations it runs on the person's computer:
    /// the flows that reach an agent or workspace, one flow's manifest,
    /// installs and recent runs, and pausing, resuming and uninstalling one.
    /// basal serves them only to a paired phone's route.
    case flowOverview = "flow.overview"
    /// The watch that stands in for `flow.overview` on a computer that offers
    /// it. It sends what changed, and the phone applies it.
    case flowOverviewWatch = "flow.overview_watch"
    case flowDetails = "flow.details"
    /// Pauses a flow, and stops a run that is under way.
    case flowDisable = "flow.disable"
    /// Resumes a paused flow.
    case flowEnable = "flow.enable"
    case flowUninstall = "flow.uninstall"
    /// The approved flow templates and their maker rules, served by basal.
    case flowTemplates = "flow.templates"
    /// After a computer was brought back, its flows stay off until the person has chosen once. This reads what waits for that choice,
    /// the reminders from before, and which choice was recorded.
    case flowRestoreStatus = "flow.restore_status"
    /// Makes that choice: switches the flows back on, or keeps all of them off.
    case flowRestoreResume = "flow.restore_resume"

    case roomsListForUser = "rooms.list_for_user"
    case roomsWatchForUser = "rooms.watch_for_user"
    case roomsReadForUser = "rooms.read_for_user"
    case roomsPostsWatch = "rooms.posts_watch"
    case roomsPost = "rooms.post"
    case roomsSignal = "rooms.signal"
    case roomsAck = "rooms.ack"
    /// The reader's read position in a room, separate from the delivery
    /// cursor `rooms.ack` keeps. The phone sends the newest post it showed.
    case roomsMarkRead = "rooms.mark_read"
    case roomsInvite = "rooms.invite"
    case roomsRemove = "rooms.remove"
    case roomsCreate = "rooms.create"
    case roomsLeave = "rooms.leave"
    case roomsAdjourn = "rooms.adjourn"
    case roomsRepair = "rooms.repair"
    case roomsDismissRejected = "rooms.dismiss_rejected"

    case attachmentBegin = "attachment.begin"
    case attachmentAppend = "attachment.append"
    case attachmentStatus = "attachment.status"
    case attachmentCommit = "attachment.commit"

    case uploadBegin = "upload.begin"
    case uploadChunk = "upload.chunk"
    case uploadStatus = "upload.status"
    case uploadFinish = "upload.finish"
    case uploadAbort = "upload.abort"
    case uploadPlace = "upload.place"

    case boardState = "board.state"
    case boardVersions = "board.versions"
    case boardVersionsWatch = "board.versions_watch"

    case artifactGet = "artifact.get"
    case artifactRead = "artifact.read"
    case artifactStat = "artifact.stat"
    case artifactReadRange = "artifact.read_range"
    /// The artifacts the person's agents made, newest first, a page at a time,
    /// served only to the person's own apps. Each published file and ask
    /// attachment is one row: the copies made for page bundles and review
    /// rounds are left out, and copies of the same bytes are collapsed into
    /// one row that names them all (`copies`). The Artifacts tab filters it to
    /// one agent (`agentId`).
    case artifactListForUser = "artifact.list_for_user"

    /// AFT's live shells (shells/v1), served only on the operator route: the
    /// shells one or more agents run, a watch of that list, and one shell's
    /// output as it prints.
    case shellsList = "shells.list"
    case shellsStop = "shells.stop"
    case shellsWatch = "shells.watch"
    case shellsOutput = "shells.output"

    case operatorFileStatus = "operator.file_status"
    case operatorFileRead = "operator.file_read"
    case operatorFileReadRange = "operator.file_read_range"

    case reviewCreate = "review.create"
    case reviewRound = "review.round"
    case reviewGet = "review.get"
    case reviewList = "review.list"
    /// A unary cursor query, not a Fed subscription.
    case reviewWatch = "review.watch"
    case reviewDiff = "review.diff"
    case reviewSetState = "review.set_state"
    case reviewRespond = "review.respond"

    /// The keys this computer's prefrontal may seal pushes with, and the phone's
    /// acknowledgement of the set it holds (see `PushSenderKeySync`).
    case pushSenderKeys = "push.sender_keys"
    case pushSenderKeyAck = "push.sender_key_ack"
    /// The secrets that the computer's vault shares with this phone alone, one
    /// for each sender key. Asked only over a quantum-safe connection.
    case pushSecretsRead = "push.secrets_read"

    /// Seals an agent's HTML page, and the files it references, into a
    /// manifest artifact the phone renders from (see `PageBundleClient`).
    case pageBundle = "page.bundle"

    /// The agent-secrets phone channel, served by the computer's vault
    /// (claustrum) to a paired phone's attested route. Every request carries
    /// exactly the keys its shape names, never this app's identity fields.
    case secretPhoneKeysRegister = "secret.phone_keys_register"
    case secretDepositKeys = "secret.deposit_keys"
    case secretDeposit = "secret.deposit"
    case keyDeposit = "key.deposit"
    case secretApprove = "secret.approve"
    case secretList = "secret.list"
    case secretDelete = "secret.delete"
    case secretRevokeGrant = "secret.revoke_grant"
    /// Where this account's agent secrets live. The phone asks paired computers
    /// whose live operation list offers it, to find the one that holds them.
    case secretHome = "secret.home"
    case secretCopiesCheck = "secret.copies_check"
    case secretCopies = "secret.copies"
    case connectDescribe = "connect.describe"

    /// The vault's Sign-ins & keys list and its eight changes on the paired
    /// phone's route (see `SignInsWire`). The list is a plain read; each
    /// change is sent to the computer whose list the person is looking at.
    case connectorsList = "connectors.list"
    case connectorsWatch = "connectors.watch"
    case manageLogout = "manage.logout"
    case manageRemove = "manage.remove"
    case manageReactivate = "manage.reactivate"
    case manageSetPlan = "manage.set_plan"
    case manageSetChargeBasis = "manage.set_charge_basis"
    case manageClearCondition = "manage.clear_condition"
    case manageRevokeGrant = "manage.revoke_grant"
    case manageSyncResolve = "manage.sync_resolve"
    /// Keeps a saved key, or a Fonso's secret, on the computer that gets the
    /// request, or shares it with the person's other computers again.
    case manageSetThisComputerOnly = "manage.set_this_computer_only"
    case manageSecretSetThisComputerOnly = "manage.secret_set_this_computer_only"
    case manageSecretEdit = "manage.secret_edit"
    /// Model Catalog's plans and their list prices, for one provider. The
    /// Sign-ins & keys plan sheet offers the named, current plans it lists.
    case planPrices = "plan.prices"

    /// The programs some sign-ins work only through, such as Claude Code, and
    /// installing one on the computer (see `HarnessInstallWire`). The computer
    /// may ask the person to verify it's them before it starts.
    case harnessStatus = "harness.status"
    case harnessInstall = "harness.install"

    /// A signed vault access approval on the computer that filed the card.
    case accessApprove = "access.approve"
    case recoveryPasskeySealPhone = "recovery.passkey_seal_phone"

    /// Voice messages. colliculus serves the agent's word list and the media
    /// calls that turn a recording into text: an upload in framed pieces, a
    /// transcription job, its status and its result.
    case contextForAgent = "context.for_agent"
    case mediaUploadBegin = "media.upload_begin"
    case mediaUploadAppend = "media.upload_append"
    case mediaUploadStatus = "media.upload_status"
    case mediaUploadCommit = "media.upload_commit"
    /// A recording has begun, so its engine on the computer can get ready.
    case mediaPrepare = "media.prepare"
    case mediaSubmit = "media.submit"
    case mediaStatus = "media.status"
    case mediaResult = "media.result"
    case mediaCancel = "media.cancel"
    /// The routing module's choice of engine for a voice message: the phone's
    /// own recognizer, or an engine colliculus runs.
    case routeSelect = "route.select"
    /// The models an agent's head may switch to on its runner, already
    /// narrowed to what the person's accounts can use. Served by the routing
    /// module, like `route.select`.
    case routeHeadChoices = "route.head_choices"
    /// Changes the model a runner head runs: prefrontal records it and the runner
    /// applies it from the next message. A tracked mutation.
    case runnerHeadSetModel = "runner_head.set_model"
    /// How far an import of chats from another program is, and why one of them stopped. Read only.
    case importStatus = "import.status"
    /// Goes on with one chat of an import that stopped, with another model if it's named. A tracked mutation.
    case importRetry = "import.retry"
    /// What `runner_head.set_model` would cost in the middle of a turn, for the moments from which it can count. Read only.
    case runnerHeadModelChangeCosts = "runner_head.model_change_costs"
    /// What a runner head's waiting plan changes, and when it will apply:
    /// the tools, instructions and model that differ from the plan it runs.
    /// Served by prefrontal to the operator's paired phone; read only.
    case runnerHeadPendingChanges = "runner_head.pending_changes"
    /// Asks prefrontal to apply a runner head's waiting plan now, or at its
    /// next context reduction (`when`). A tracked mutation.
    case runnerHeadFlush = "runner_head.flush"

    /// Voice calls. colliculus mints a short-lived key for the speech
    /// service (a query), records the call the phone opened with it and its
    /// end (both mutations), and watches the call so the phone hears when
    /// colliculus closes it.
    case realtimeToken = "realtime.token"
    case realtimeCallStarted = "realtime.call_started"
    case realtimeToolCall = "realtime.tool_call"
    case realtimeCallReport = "realtime.call_report"
    case realtimeCallEnded = "realtime.call_ended"
    case realtimeWatch = "realtime.watch"
    /// Prefrontal's call-scoped voice-front permission lease.
    case headReaderGrant = "head_reader.grant"
    case headReaderEnd = "head_reader.end"
    case headReaderList = "head_reader.list"

    case connectionsOverview = "connections.overview"
    /// Takes the `digest` of an overview that was read, and sends the new one each time it changes.
    case connectionsWatch = "connections.watch"
    case policiesList = "policies.list"
    case auditList = "audit.list"
    case policiesSet = "policies.set"
    case rulesPrepare = "rules.prepare"
    case rulesAdd = "rules.add"
    /// The tools one connection's server lists, and the person's yes to those
    /// that wait for it.
    case connectionsTools = "connections.tools"
    case connectionsToolsApprove = "connections.tools.approve"
    /// Whether Fonsos may ask the person for more access at a plugin's service.
    case connectionsAskForAccessSet = "connections.ask_for_access.set"

    private enum Dispatch { case queuedRead, unqueuedRead, writeFlowRead, mutation }

    package var schedulesAsRead: Bool { dispatch == .queuedRead }
    package var isMutation: Bool { dispatch == .mutation }
    // Neither exception is worth the wait for the relay to be tried again: the page for hiring a Fonso shows its folders without knowing
    // which other computers have them, and `mediaPrepare` is of no use once the recording is over.
    package var waitsForRelayRetry: Bool {
        !isMutation && dispatch != .writeFlowRead && self != .projectComputers && self != .mediaPrepare
    }

    /// Not every read can use the plain-call queue. Conversely, an operation
    /// the catalog calls a query can act like a mutation: `realtime.token` mints a key.
    private var dispatch: Dispatch {
        switch self {
        case .githubBot, .chatBotsList:
            return .queuedRead
        case .chatBotsWatch:
            return .unqueuedRead
        case .chatBotsConnect, .chatBotsSetAgent, .chatBotsRemove, .chatBotsSwitchOn,
             .chatPeopleLinkMe, .chatPeopleAllow, .chatPeopleIgnore, .chatPeopleRemove, .keyTakeBack:
            return .mutation

        case .mailCommit, .mailGapSeen:
            return .mutation

        case .mailAssignmentsRead, .mailSourceAddresses, .mailSourceState, .mailResult:
            return .queuedRead

        case .mailAssignmentsWatch, .mailSourceStateWatch, .mailPrepare:
            return .unqueuedRead

        case .connectionsOverview, .connectionsTools, .policiesList, .auditList:
            return .queuedRead

        case .policiesSet, .rulesAdd, .connectionsToolsApprove, .connectionsAskForAccessSet, .shellsStop:
            return .mutation

        case .catalogReviewPrepare, .catalogReviewGet, .catalogReviewSource, .catalogReviewCompare,
             .catalogReviewPickedGrants, .catalogReviewStatus:
            return .queuedRead

        case .catalogReviewApplyChecked, .catalogAutoUpdatesSet:
            return .mutation

        case .projectPackChangePreview:
            return .queuedRead

        case .projectSetDomain, .projectSetPack, .projectClearPack:
            return .mutation

        case .projectApproveRootConfirmed, .workspaceApproveRootConfirmed:
            return .mutation

        case .noticeList, .askListPendingForUser, .askGet, .askAttachmentContent,
             .consentListPending, .consentGet, .consentPreviewOpen, .consentPickedGrants, .consentHistory, .consentKeyStatus, .approvalKeyStanding, .tapKeyStatus, .permissionsListAll, .permissionsPrepare,
             .ownDeclaredOperationsRead, .ownProofRead, .restoreRead, .presenceRequestStatus, .computerApprovalReady,
             .computerPageRead, .computerRead, .computerNotes,
             .sessionMedia, .sessionTranscriptPage, .sessionChatRead, .sessionDetails,
             .commandsList, .commandsPreview, .sessionToolDetail,
             .sessionRequestContext, .sessionViewRead,
             .displayViews, .displayTemplate, .displayModelNames,
             .agentSessions, .agentSessionForHarness, .agentFleetIdentity, .fleetStatus,
             .agentAvatarRead, .agentWhereMany, .agentDetails, .agentPersonaChoices, .peerThread, .workGraph,
             .awaitedApprovals,
             .agentSwitchStatus, .agentSwitchTargets, .agentMoveStatus, .agentMoves, .agentArchiveTargets, .agentConfiguration, .workerRoles, .workerControlState, .projectGetPack, .pluginAccessList, .pluginAccessPrepare, .abilityAccessList,
             .projectKinds, .projectGetDomain, .catalogInstalled,
             .usageGet, .usageStepsRead, .usageCacheSteps, .usageStepsContext, .sessionDataRead, .spendLimitsStatus, .spendLimitsEvents,
             .spendLimitsMediaCheck,
             .contextCacheWhy, .contextStates, .contextSearch, .flowOverview, .flowDetails, .flowTemplates, .flowRestoreStatus,
             .roomsListForUser, .roomsReadForUser, .boardState, .boardVersions,
             .artifactGet, .artifactRead, .artifactStat, .artifactReadRange, .artifactListForUser,
             .shellsList, .shellsOutput, .operatorFileStatus, .operatorFileRead, .operatorFileReadRange,
             .reviewGet, .reviewList, .reviewWatch, .reviewDiff,
             .pushSenderKeys, .pushSecretsRead, .secretList, .secretHome, .secretCopiesCheck, .secretCopies,
             .connectDescribe, .connectorsList, .planPrices, .harnessStatus,
             .contextForAgent,
             .mediaPrepare, .mediaStatus, .mediaResult, .routeHeadChoices, .importStatus, .runnerHeadModelChangeCosts, .runnerHeadPendingChanges,
             .userGet, .userScopeInventory, .projectComputers:
            return .queuedRead

        case .noticeWatch, .askWatchPendingForUser, .consentWatchPending,
             .ownDeclaredOperationsWatch, .restoreWatch, .presenceWatch, .contextWatch,
             .computerPageWatch,
             .sessionChatWatch,
             .fleetStatusWatch, .agentFleetIdentityWatch, .agentWhereWatch, .usageWatch, .connectionsWatch, .usageStepsSubscribe,
             .spendLimitsSubscribe,
             .agentSwitchStatusWatch, .agentConfigurationWatch, .awaitedApprovalsWatch,
             .catalogInstalledWatch, .flowOverviewWatch,
             .connectorsWatch,
             .roomsWatchForUser, .roomsPostsWatch, .boardVersionsWatch, .shellsWatch, .realtimeWatch:
            return .unqueuedRead

        case .noticeRead, .noticeDismiss, .noticeMute, .noticeUnmute, .presenceReport,
             .askPersistAnswer, .askRequestClarification, .askResolveUserAskChecked, .askKeepForLater, .askReopen,
             .consentAnswer, .consentHistoryDelete, .consentKeyRegister, .tapKeyRegister, .presenceAnswer, .permissionsRevoke, .permissionsWentBackSeen, .fleetRecordPublish,
             .sessionEnqueueUserMessage, .sessionStop, .sessionChatTakeBack, .sessionRetryUnsent, .commandsRun, .usageUseSavedReset, .flowDisable, .flowEnable, .flowUninstall,
             .restoreTodoSet, .flowRestoreResume,
             .phoneRename, .phoneUnpair, .phoneIntroduce, .phoneLeave, .computerApprovalDeliver,
             .computerUpdateAccept, .computerUpdateStart,
             .projectRegister, .agentHire, .agentSwitchHarness, .agentSwitchHarnessCancel, .agentMove, .agentMoveAbort, .agentConfigure, .workerControl,
             .pluginAccessGrant, .abilityAccessGrant, .abilityAccessRevoke,
             .dndSet, .dndClear,
             .roomsPost, .roomsSignal, .roomsAck, .roomsMarkRead, .roomsInvite,
             .roomsRemove, .roomsCreate, .roomsLeave, .roomsAdjourn, .roomsRepair, .roomsDismissRejected,
             .reviewCreate, .reviewRound, .reviewSetState, .reviewRespond, .pushSenderKeyAck, .pageBundle,
             .secretPhoneKeysRegister, .secretDeposit, .keyDeposit, .secretApprove, .secretDelete, .secretRevokeGrant,
             .accessApprove, .mediaSubmit, .mediaCancel, .routeSelect, .runnerHeadSetModel, .importRetry,
             .manageLogout, .manageRemove, .manageReactivate, .manageSetPlan, .manageSetChargeBasis,
             .manageClearCondition, .manageRevokeGrant, .manageSyncResolve,
             .manageSetThisComputerOnly, .manageSecretSetThisComputerOnly, .manageSecretEdit, .harnessInstall,
             .runnerHeadFlush,
             .recoveryPasskeySealPhone,
             .realtimeToken, .realtimeCallStarted, .realtimeToolCall, .realtimeCallReport, .realtimeCallEnded,
             .headReaderGrant, .headReaderEnd,
             .attachmentBegin, .attachmentAppend, .attachmentCommit,
             .uploadBegin, .uploadChunk, .uploadFinish, .uploadAbort, .uploadPlace,
             .mediaUploadBegin, .mediaUploadAppend, .mediaUploadCommit, .userSet:
            return .mutation

        // These queries prepare or resume an active write. They must fail as
        // promptly as the write itself if the computer cannot be reached.
        case .secretDepositKeys, .attachmentStatus, .uploadStatus, .mediaUploadStatus, .abilityAccessChoices, .rulesPrepare:
            return .writeFlowRead

        case .headReaderList:
            return .unqueuedRead
        }
    }
}
