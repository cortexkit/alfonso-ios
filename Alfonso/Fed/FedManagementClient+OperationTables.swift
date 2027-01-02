import Foundation

/// How each operation is addressed and carried: the module that serves it,
/// whether its reply keeps the producer's key spelling, and whether its body
/// goes out exactly as the caller built it. Kept apart from the transport
/// itself, which reads these tables when it sends a call and reads its reply.
extension FedManagementClient {
    static let devicePageMutations: Set<String> = Set([
        FedOperation.phoneRename, .phoneUnpair, .phoneIntroduce, .phoneLeave,
    ].map(\.rawValue))

    /// Operations this peer serves from a module OTHER than the executive one,
    /// mapped to the module that serves them.
    ///
    /// A peer's exposure is per (module, operation), so a grant can name any
    /// module the host runs — the executive module is merely where almost every
    /// operation lives. Sending one of these to the executive module means the
    /// catalog lookup fails LOCALLY: no call reaches the daemon, so the host's
    /// audit log records nothing and the surface reports the operation as
    /// unavailable while the grant is present and correct.
    ///
    /// Kept as an explicit map rather than probing every module, because a probe
    /// that searches for a home makes a typo indistinguishable from a missing
    /// grant. A name that belongs here and is absent fails against the executive
    /// module and says so.
    /// Cingulate owns the approval-card operations.
    /// Cingulate also serves the permissions page: it gathers the standing
    /// grants from every module that holds them and forwards revokes.
    static let moduleOverrides: [String: String] = [
        FedOperation.sessionChatWatch.rawValue: "occipital",
        FedOperation.sessionChatRead.rawValue: "occipital",
        FedOperation.sessionChatTakeBack.rawValue: "occipital",
        FedOperation.sessionRetryUnsent.rawValue: "occipital",
        FedOperation.displayViews.rawValue: "occipital",
        FedOperation.displayTemplate.rawValue: "occipital",
        FedOperation.displayModelNames.rawValue: "occipital",
        FedOperation.sessionToolDetail.rawValue: "occipital",
        FedOperation.sessionViewRead.rawValue: "occipital",
        FedOperation.presenceReport.rawValue: "cingulate",
        FedOperation.agentSessions.rawValue: "entorhinal",
        FedOperation.agentSessionForHarness.rawValue: "entorhinal",
        FedOperation.agentFleetIdentity.rawValue: "entorhinal",
        FedOperation.agentAvatarRead.rawValue: "entorhinal",
        FedOperation.agentWhereMany.rawValue: "entorhinal",
        FedOperation.agentFleetIdentityWatch.rawValue: "entorhinal",
        FedOperation.agentWhereWatch.rawValue: "entorhinal",
        FedOperation.userGet.rawValue: "entorhinal",
        FedOperation.userSet.rawValue: "entorhinal",
        FedOperation.userScopeInventory.rawValue: "entorhinal",
        FedOperation.projectRegister.rawValue: "entorhinal",
        FedOperation.projectComputers.rawValue: "entorhinal",
        FedOperation.permissionsListAll.rawValue: "cingulate",
        FedOperation.permissionsRevoke.rawValue: "cingulate",
        FedOperation.permissionsWentBackSeen.rawValue: "cingulate",
        // Callosum keeps the phone's consent key for settings-change approvals.
        FedOperation.consentKeyStatus.rawValue: "callosum",
        FedOperation.approvalKeyStanding.rawValue: "callosum",
        FedOperation.consentKeyRegister.rawValue: "callosum",
        FedOperation.tapKeyStatus.rawValue: "callosum",
        FedOperation.tapKeyRegister.rawValue: "callosum",
        FedOperation.presenceWatch.rawValue: "callosum",
        FedOperation.presenceAnswer.rawValue: "callosum",
        FedOperation.presenceRequestStatus.rawValue: "callosum",
        FedOperation.ownDeclaredOperationsRead.rawValue: "callosum",
        FedOperation.ownProofRead.rawValue: "callosum",
        FedOperation.ownDeclaredOperationsWatch.rawValue: "callosum",
        FedOperation.restoreRead.rawValue: "callosum",
        FedOperation.restoreWatch.rawValue: "callosum",
        FedOperation.restoreTodoSet.rawValue: "callosum",
        FedOperation.computerPageRead.rawValue: "callosum",
        FedOperation.computerPageWatch.rawValue: "callosum",
        FedOperation.computerRead.rawValue: "callosum",
        FedOperation.computerNotes.rawValue: "callosum",
        FedOperation.computerUpdateAccept.rawValue: "callosum",
        FedOperation.computerUpdateStart.rawValue: "callosum",
        FedOperation.phoneRename.rawValue: "callosum",
        FedOperation.phoneUnpair.rawValue: "callosum",
        FedOperation.phoneIntroduce.rawValue: "callosum",
        FedOperation.phoneLeave.rawValue: "callosum",
        FedOperation.computerApprovalReady.rawValue: "callosum",
        FedOperation.computerApprovalDeliver.rawValue: "callosum",
        // insula holds the quota readings `ck quota` shows.
        FedOperation.usageGet.rawValue: "insula",
        FedOperation.usageWatch.rawValue: "insula",
        FedOperation.usageUseSavedReset.rawValue: "insula",
        // astrocyte is the usage feed provider: it stores each harness's steps
        // and serves the live feed, its subscription and the per-session
        // history that reaches further back than the feed holds.
        FedOperation.usageStepsRead.rawValue: "astrocyte",
        FedOperation.usageStepsSubscribe.rawValue: "astrocyte",
        FedOperation.usageCacheSteps.rawValue: "astrocyte",
        FedOperation.usageStepsContext.rawValue: "astrocyte",
        // Magic Context (module `magic-context`, executable `ck-mc`) serves
        // the app reads of what fills a session's context and why its cache
        // was rebuilt.
        FedOperation.sessionDataRead.rawValue: MagicContextReads.moduleID,
        FedOperation.contextCacheWhy.rawValue: MagicContextReads.moduleID,
        FedOperation.contextStates.rawValue: MagicContextReads.moduleID,
        FedOperation.contextWatch.rawValue: MagicContextReads.moduleID,
        FedOperation.contextSearch.rawValue: MagicContextReads.moduleID,
        // basal runs the flows and keeps their history.
        FedOperation.flowOverview.rawValue: "basal",
        FedOperation.flowOverviewWatch.rawValue: "basal",
        FedOperation.flowDetails.rawValue: "basal",
        FedOperation.flowDisable.rawValue: "basal",
        FedOperation.flowEnable.rawValue: "basal",
        FedOperation.flowUninstall.rawValue: "basal",
        FedOperation.flowTemplates.rawValue: "basal",
        FedOperation.flowRestoreStatus.rawValue: "basal",
        FedOperation.flowRestoreResume.rawValue: "basal",
        // The vault (claustrum) holds the person's agent secrets and serves
        // the whole phone channel; no other module answers these.
        FedOperation.secretPhoneKeysRegister.rawValue: SecretModule.moduleID,
        FedOperation.secretDepositKeys.rawValue: SecretModule.moduleID,
        FedOperation.secretDeposit.rawValue: SecretModule.moduleID,
        FedOperation.keyDeposit.rawValue: SecretModule.moduleID,
        FedOperation.secretApprove.rawValue: SecretModule.moduleID,
        FedOperation.accessApprove.rawValue: SecretModule.moduleID,
        FedOperation.recoveryPasskeySealPhone.rawValue: SecretModule.moduleID,
        FedOperation.secretList.rawValue: SecretModule.moduleID,
        FedOperation.secretCopiesCheck.rawValue: SecretModule.moduleID,
        FedOperation.secretCopies.rawValue: SecretModule.moduleID,
        FedOperation.pushSecretsRead.rawValue: SecretModule.moduleID,
        FedOperation.secretDelete.rawValue: SecretModule.moduleID,
        FedOperation.secretRevokeGrant.rawValue: SecretModule.moduleID,
        // The vault serves the home query too. The phone asks paired computers
        // whose live operation list offers it to find the one keeping secrets.
        FedOperation.secretHome.rawValue: SecretModule.moduleID,
        FedOperation.connectDescribe.rawValue: SecretModule.moduleID,
        // AFT (module `aft`) runs the agents' shell commands and serves them
        // live to the person's operator route.
        FedOperation.shellsList.rawValue: "aft",
        FedOperation.shellsStop.rawValue: "aft",
        FedOperation.shellsWatch.rawValue: "aft",
        FedOperation.shellsOutput.rawValue: "aft",
        // colliculus serves a voice message's word list and media calls.
        FedOperation.contextForAgent.rawValue: VoiceWire.mediaModule,
        FedOperation.mediaUploadBegin.rawValue: VoiceWire.mediaModule,
        FedOperation.mediaUploadAppend.rawValue: VoiceWire.mediaModule,
        FedOperation.mediaUploadStatus.rawValue: VoiceWire.mediaModule,
        FedOperation.mediaUploadCommit.rawValue: VoiceWire.mediaModule,
        FedOperation.mediaPrepare.rawValue: VoiceWire.mediaModule,
        FedOperation.mediaSubmit.rawValue: VoiceWire.mediaModule,
        FedOperation.mediaStatus.rawValue: VoiceWire.mediaModule,
        FedOperation.mediaResult.rawValue: VoiceWire.mediaModule,
        FedOperation.mediaCancel.rawValue: VoiceWire.mediaModule,
        // The routing module chooses the engine for a voice message.
        FedOperation.routeSelect.rawValue: VoiceWire.routingModule,
        // It also lists the models an agent's head may switch to.
        FedOperation.routeHeadChoices.rawValue: VoiceWire.routingModule,
        // colliculus serves a call's key, its call reports and watch.
        FedOperation.realtimeToken.rawValue: VoiceWire.mediaModule,
        FedOperation.realtimeCallStarted.rawValue: VoiceWire.mediaModule,
        FedOperation.realtimeToolCall.rawValue: VoiceWire.mediaModule,
        FedOperation.realtimeCallReport.rawValue: VoiceWire.mediaModule,
        FedOperation.realtimeCallEnded.rawValue: VoiceWire.mediaModule,
        FedOperation.realtimeWatch.rawValue: VoiceWire.mediaModule,
    ].merging(BudgetWire.moduleOverrides) { original, _ in original }
        .merging(CingulateWire.moduleOverrides) { original, _ in original }
        .merging(ConfigurationWire.moduleOverrides) { original, _ in original }
        .merging(CatalogComputerWire.moduleOverrides) { original, _ in original }
        .merging(ConnectionsWire.moduleOverrides) { original, _ in original }
        .merging(SignInsWire.moduleOverrides) { original, _ in original }
        .merging(HarnessInstallWire.moduleOverrides) { original, _ in original }
        .merging(ComputerMoveWire.moduleOverrides) { original, _ in original }
        .merging(MailWire.registryModules) { original, _ in original }
        .merging(BotLinksWire.modules) { original, _ in original }

    /// Whether the answers and the notices of this operation reach their reader with the keys that the computer gives them. All others are
    /// camelized.
    static func keepsServedKeys(_ method: String) -> Bool {
        verbatimReplyOperations.contains(method) || ConfigurationWire.verbatim.contains(method) || CatalogComputerWire.verbatim.contains(method)
            || MailWire.contains(method)
            || BotLinksWire.operations.contains(method)
    }

    /// Operations whose result is returned exactly as served, without turning
    /// snake_case keys into camelCase.
    ///
    /// Cingulate's consent cards already use camelCase field names and carry
    /// opaque nested payloads (package manifests, continuation tokens) whose
    /// keys must survive byte for byte, and its card watch's notices carry the
    /// same cards. The permissions list also keeps wire keys so its parser can
    /// validate the closed email scope before normalizing the rest of each row.
    ///
    /// Prefrontal's ask records are camelCase already, and a form ask keys its
    /// recorded answers by question id: converting `retry_window` to
    /// `retryWindow` would detach each answer from its question. So the ask
    /// reads and the answer reply, which carry those records, pass through
    /// unchanged as well, and so do the asks watch's notices, which carry the
    /// same records.
    ///
    /// basal's flow operations reply in snake_case with `*_at_ms`
    /// times, which the flow models decode as served. A flow's details also
    /// carry its manifest, the flow's own JSON, which the phone shows as
    /// written: camelizing it would rename the manifest's keys.
    ///
    /// The vault's seven agent-secret operations reply in snake_case, and the
    /// secret decoders read those keys as the contract spells them
    /// (`member_id`, `statement_b64url`, `grant_id`): camelized, every reply
    /// would read as missing its fields.
    ///
    /// Prefrontal's agent details are camelCase already, and their `workCounts`
    /// are keyed by kind of work: camelizing would turn `spec_campaign` into
    /// `specCampaign`, which matches no entry's kind and which prefrontal refuses
    /// as a filter.
    ///
    /// astrocyte's step rows, replies and notices are snake_case on the wire
    /// (`step_ref`, `occurred_at_ms`, `cache_read`), and the phone decodes them
    /// as served: camelizing would rename the members of a shape this app does
    /// not own, and every key the contract publishes would have to be spelled
    /// twice.
    ///
    /// Magic Context's app reads are snake_case too (`as_of`, `context_window`,
    /// `producer_ref`), and the phone decodes them as its published samples
    /// spell them.
    static let verbatimReplyOperations = Set<String>([
        FedOperation.computerRead.rawValue, FedOperation.computerNotes.rawValue,
        FedOperation.computerUpdateAccept.rawValue, FedOperation.computerUpdateStart.rawValue,
        // The library all of CortexKit's apps share reads these itself.
        FedOperation.sessionChatWatch.rawValue,
        FedOperation.sessionChatRead.rawValue,
        FedOperation.peerThread.rawValue,
        FedOperation.headReaderGrant.rawValue,
        FedOperation.headReaderEnd.rawValue,
        FedOperation.headReaderList.rawValue,
        FedOperation.permissionsListAll.rawValue,
        FedOperation.rulesPrepare.rawValue,
        // Tool display replies carry opaque call keys, schema pins and provider
        // data. Camelizing would detach records or rename template inputs.
        FedOperation.sessionToolDetail.rawValue,
        FedOperation.sessionViewRead.rawValue,
        FedOperation.sessionRequestContext.rawValue, // Preserve property names in tool schemas.
        FedOperation.displayViews.rawValue,
        FedOperation.displayTemplate.rawValue,
        FedOperation.presenceReport.rawValue,
        // Model ids are opaque map keys, not snake-case field names.
        FedOperation.displayModelNames.rawValue,
        FedOperation.fleetStatus.rawValue, FedOperation.fleetStatusWatch.rawValue,
        FedOperation.dndSet.rawValue, FedOperation.dndClear.rawValue,
        FedOperation.agentDetails.rawValue,
        // The rules that all Alfonso apps share read these answers themselves.
        FedOperation.workerControl.rawValue, FedOperation.workerControlState.rawValue,
        FedOperation.agentSwitchHarness.rawValue,
        FedOperation.agentSwitchHarnessCancel.rawValue,
        FedOperation.agentSwitchStatus.rawValue,
        FedOperation.agentSwitchStatusWatch.rawValue,
        // The switch target list is camelCase already (`runnerModule`), and a
        // refusal's `detail` must reach the phone as the refusal itself spells it.
        FedOperation.agentSwitchTargets.rawValue,
        // Review anchors and clientNoteIds are opaque, user-keyed JSON. Renaming
        // their keys would break re-anchoring and detach drafts from their notes.
        FedOperation.reviewCreate.rawValue,
        FedOperation.reviewRound.rawValue,
        FedOperation.reviewGet.rawValue,
        FedOperation.reviewList.rawValue,
        FedOperation.reviewWatch.rawValue,
        FedOperation.reviewDiff.rawValue,
        FedOperation.reviewSetState.rawValue,
        FedOperation.reviewRespond.rawValue,
        // Callosum's consent key replies are snake_case (`device_fingerprint`,
        // `pairing_id`), read as its `config-consent-v3` samples spell them.
        FedOperation.consentKeyStatus.rawValue,
        FedOperation.approvalKeyStanding.rawValue,
        FedOperation.consentKeyRegister.rawValue,
        // The tap key's replies have the same members.
        FedOperation.tapKeyStatus.rawValue,
        FedOperation.tapKeyRegister.rawValue,
        // The presence watch and answer keep Callosum's wire spelling.
        FedOperation.presenceWatch.rawValue,
        FedOperation.presenceAnswer.rawValue,
        FedOperation.presenceRequestStatus.rawValue,
        FedOperation.ownDeclaredOperationsRead.rawValue,
        FedOperation.ownDeclaredOperationsWatch.rawValue,
        // Callosum's proof reply keeps `session_proven` in its wire spelling.
        FedOperation.ownProofRead.rawValue,
        // The shared rules read a computer's return as Callosum has written it.
        FedOperation.restoreRead.rawValue, FedOperation.restoreWatch.rawValue, FedOperation.restoreTodoSet.rawValue,
        FedOperation.computerPageRead.rawValue, FedOperation.computerPageWatch.rawValue,
        FedOperation.phoneRename.rawValue, FedOperation.phoneUnpair.rawValue,
        FedOperation.phoneIntroduce.rawValue, FedOperation.phoneLeave.rawValue,
        FedOperation.computerApprovalReady.rawValue, FedOperation.computerApprovalDeliver.rawValue,
        FedOperation.askListPendingForUser.rawValue,
        FedOperation.askGet.rawValue,
        FedOperation.askPersistAnswer.rawValue,
        FedOperation.askKeepForLater.rawValue, FedOperation.askReopen.rawValue,
        FedOperation.askWatchPendingForUser.rawValue,
        FedOperation.flowOverview.rawValue, FedOperation.flowOverviewWatch.rawValue,
        FedOperation.flowDetails.rawValue,
        FedOperation.flowDisable.rawValue, FedOperation.flowEnable.rawValue, FedOperation.flowUninstall.rawValue,
        FedOperation.flowTemplates.rawValue,
        FedOperation.flowRestoreStatus.rawValue, FedOperation.flowRestoreResume.rawValue,
        FedOperation.secretPhoneKeysRegister.rawValue,
        FedOperation.secretDepositKeys.rawValue,
        FedOperation.secretDeposit.rawValue,
        FedOperation.keyDeposit.rawValue,
        FedOperation.secretApprove.rawValue,
        FedOperation.accessApprove.rawValue,
        FedOperation.recoveryPasskeySealPhone.rawValue,
        FedOperation.secretList.rawValue,
        FedOperation.manageSecretEdit.rawValue,
        FedOperation.secretCopiesCheck.rawValue,
        FedOperation.secretCopies.rawValue,
        FedOperation.secretDelete.rawValue,
        FedOperation.secretRevokeGrant.rawValue,
        FedOperation.secretHome.rawValue,
        FedOperation.connectDescribe.rawValue,
        FedOperation.usageStepsRead.rawValue,
        FedOperation.usageStepsSubscribe.rawValue,
        FedOperation.usageCacheSteps.rawValue,
        FedOperation.usageStepsContext.rawValue,
        FedOperation.sessionDataRead.rawValue,
        FedOperation.contextCacheWhy.rawValue,
        FedOperation.contextStates.rawValue,
        FedOperation.contextWatch.rawValue,
        FedOperation.contextSearch.rawValue,
        // A command's facts go to the shared fact library exactly as the
        // module sent them, so it judges the module's own members.
        FedOperation.commandsList.rawValue,
        FedOperation.commandsPreview.rawValue,
        FedOperation.commandsRun.rawValue,
        // AFT's shell rows and output entries are decoded with the snake_case
        // keys its samples use, and output text must reach the screen as sent.
        FedOperation.shellsList.rawValue,
        FedOperation.shellsStop.rawValue,
        FedOperation.shellsWatch.rawValue,
        FedOperation.shellsOutput.rawValue,
        // colliculus and the routing module reply in snake_case, and the
        // voice decoders read them as their published samples spell them.
        FedOperation.contextForAgent.rawValue,
        FedOperation.mediaUploadBegin.rawValue,
        FedOperation.mediaUploadAppend.rawValue,
        FedOperation.mediaUploadStatus.rawValue,
        FedOperation.mediaUploadCommit.rawValue,
        FedOperation.mediaPrepare.rawValue,
        FedOperation.mediaSubmit.rawValue,
        FedOperation.mediaStatus.rawValue,
        FedOperation.mediaResult.rawValue,
        FedOperation.mediaCancel.rawValue,
        FedOperation.routeSelect.rawValue,
        // The head's model choices, model change, waiting plan and its flush reply in
        // snake_case (`service_tiers`, `applies_from_next_run`); the plan's tool names
        // (`tool_modules` keys) and schema properties must reach the screen as sent.
        FedOperation.routeHeadChoices.rawValue,
        FedOperation.runnerHeadSetModel.rawValue, FedOperation.runnerHeadModelChangeCosts.rawValue,
        FedOperation.runnerHeadPendingChanges.rawValue, FedOperation.runnerHeadFlush.rawValue,
        // A call's replies and watch events are snake_case too, read as
        // colliculus's samples spell them.
        FedOperation.realtimeToken.rawValue,
        FedOperation.realtimeCallStarted.rawValue,
        FedOperation.realtimeToolCall.rawValue,
        FedOperation.realtimeCallReport.rawValue,
        FedOperation.realtimeCallEnded.rawValue,
        FedOperation.realtimeWatch.rawValue,
    ]).union(BudgetWire.operations).union(CingulateWire.operations)
        .union(SignInsWire.operations).union(HarnessInstallWire.operations).union(ComputerMoveWire.operations)

    /// Operations whose request body goes out exactly as the caller built it,
    /// without this device's identity fields.
    ///
    /// The identity reads have no caller context: `agent.fleet_identity`
    /// refuses unknown fields, `agent.avatar_read` needs only `agentIds`, and
    /// `agent.where_many` accepts exactly `{agentIds}`. Their two watches take
    /// only their resume point (and `agentIds` for `agent.where_watch`). A chat's
    /// watch and reads (`session.chat_watch`, `session.chat_read`) go out as the
    /// library that follows the chat built them.
    ///
    /// Prefrontal's two push sender key operations must go out exactly as built,
    /// too: both refuse any field they don't know (`invalid_params`), so
    /// `push.sender_keys` accepts exactly `{}` and `push.sender_key_ack`
    /// exactly `{keyIds}`. Prefrontal identifies the phone by the session's attested
    /// route, never by a field in the body, so identity fields would carry
    /// nothing it reads and would get both calls refused.
    ///
    /// Prefrontal's `agent.details` takes exactly `{agentId, workCursor?,
    /// asksCursor?, limit?}` and admits only the paired phone's attested
    /// route, so it goes out as built too: identity fields carry nothing it
    /// reads. insula's `usage.get` and `usage.watch` take no parameters at
    /// all and serve the same readings to every caller, and its
    /// `usage.use_saved_reset` takes exactly `{provider, account, request_id}`:
    /// insula tells a phone from other callers by the route Callosum stamps on
    /// each call after checking which paired device sent it, not by a field in
    /// the body.
    ///
    /// basal's `flow.overview {agent_id?, workspace_id?, include_removed?,
    /// only_removed?}`, `flow.overview_watch` with the same keys and `changes?`,
    /// `flow.details {flow_id, runs?}`, `flow.disable {flow_id}`,
    /// `flow.enable {flow_id}` and `flow.uninstall {flow_id}` refuse any other
    /// key (`invalid_params`), and basal admits only the route the computer
    /// attests as the paired phone's, so identity fields would get all of
    /// them refused.
    ///
    /// Prefrontal's `page.bundle` takes exactly `{harness, session, path}`, and its
    /// `harness` and `session` name the agent whose page is read, not this
    /// device, so no device identity rides with them.
    ///
    /// The vault's agent-secrets phone operations are all like that:
    /// claustrum matches each request's keys exactly (an extra key is as much
    /// a refusal as a missing one) and names every one of its refusals
    /// content-free, because it reads the phone from the attested route rather
    /// than from the body.
    ///
    /// astrocyte's three step operations take closed request objects: the
    /// reads and the subscription refuse any member outside `harness`,
    /// `session`, `after` and `limit` with `malformed`. A row's `harness` and
    /// `session` are another session's, so this device's identity fields would
    /// also make the call read as one for a different session. astrocyte
    /// admits the phone by the route the computer attests, never by a field in
    /// the body.
    ///
    /// Magic Context's app reads, `session_data.read` and
    /// `context.cache_why`, refuse any key they don't know at every depth
    /// (`invalid_params`, reason `unknown`), the nested `session` object
    /// included, which takes exactly `{runner, harness, session}`. Their
    /// `harness` and `session` name the session read, not this device, so
    /// identity fields would both get the call refused and name the wrong
    /// session.
    static let identityFreeOperations = Set<String>([
        FedOperation.computerRead.rawValue, FedOperation.computerNotes.rawValue,
        FedOperation.computerUpdateAccept.rawValue, FedOperation.computerUpdateStart.rawValue,
        FedOperation.askKeepForLater.rawValue, FedOperation.askReopen.rawValue,
        // The paired route identifies the person whose profile is being read or edited.
        FedOperation.userGet.rawValue,
        FedOperation.userSet.rawValue,
        FedOperation.userScopeInventory.rawValue,
        FedOperation.projectComputers.rawValue,
        FedOperation.projectRegister.rawValue,
        FedOperation.agentHire.rawValue,
        FedOperation.agentPersonaChoices.rawValue,
        FedOperation.peerThread.rawValue,
        FedOperation.headReaderGrant.rawValue,
        FedOperation.headReaderEnd.rawValue,
        FedOperation.headReaderList.rawValue,
        // Notice bodies name records, not the phone's ambient session. Keep
        // the same request bytes on reconnect and through mutation settlement.
        FedOperation.noticeList.rawValue,
        FedOperation.noticeRead.rawValue,
        FedOperation.noticeDismiss.rawValue,
        FedOperation.noticeMute.rawValue,
        FedOperation.noticeUnmute.rawValue,
        FedOperation.noticeWatch.rawValue,
        FedOperation.connectorsWatch.rawValue,
        // Approvals takes exactly the notice's own time.
        FedOperation.permissionsWentBackSeen.rawValue,
        // The attested operator route seats the person. Ambient identities
        // must not become creator fields or change a retried request.
        FedOperation.roomsCreate.rawValue,
        FedOperation.roomsInvite.rawValue,
        FedOperation.roomsLeave.rawValue,
        FedOperation.roomsAdjourn.rawValue,
        FedOperation.roomsRepair.rawValue,
        FedOperation.roomsDismissRejected.rawValue,
        // The posts watch resumes from the room and its last seen sequence.
        // The paired route already identifies the reader.
        FedOperation.roomsPostsWatch.rawValue,
        FedOperation.uploadBegin.rawValue,
        FedOperation.uploadChunk.rawValue,
        FedOperation.uploadStatus.rawValue,
        FedOperation.uploadFinish.rawValue,
        FedOperation.uploadAbort.rawValue,
        FedOperation.uploadPlace.rawValue,
        // Occipital's display reads have closed bodies. The session pair names
        // the chat being read; the attested route identifies the phone.
        FedOperation.displayViews.rawValue,
        FedOperation.displayTemplate.rawValue,
        // The model catalog read takes exactly {ids}, and the attested route
        // already identifies the phone.
        FedOperation.displayModelNames.rawValue,
        // Presence identifies the phone by its route, never by ambient session fields.
        FedOperation.presenceReport.rawValue,
        FedOperation.fleetStatus.rawValue, FedOperation.fleetStatusWatch.rawValue,
        FedOperation.dndSet.rawValue, FedOperation.dndClear.rawValue,
        FedOperation.agentSwitchHarness.rawValue,
        FedOperation.agentSwitchHarnessCancel.rawValue,
        FedOperation.agentSwitchStatus.rawValue,
        FedOperation.agentSwitchStatusWatch.rawValue,
        // The target list takes exactly `{agentId}`; the paired route
        // identifies the phone.
        FedOperation.agentSwitchTargets.rawValue,
        FedOperation.sessionStop.rawValue,
        FedOperation.sessionChatTakeBack.rawValue,
        FedOperation.sessionRetryUnsent.rawValue,
        FedOperation.agentSessions.rawValue,
        FedOperation.agentSessionForHarness.rawValue,
        // Artifact range requests have a closed parameter schema. The route
        // identifies the phone; send only the address and range keys.
        FedOperation.artifactStat.rawValue,
        FedOperation.artifactReadRange.rawValue,
        // Prefrontal admits reviews by the attested operator route. Extra fields are
        // accepted but enter the send-id fingerprint: ambient session identity
        // would change a retry after reconnect into a send_id_conflict.
        FedOperation.reviewCreate.rawValue,
        FedOperation.reviewRound.rawValue,
        FedOperation.reviewGet.rawValue,
        FedOperation.reviewList.rawValue,
        FedOperation.reviewWatch.rawValue,
        FedOperation.reviewDiff.rawValue,
        FedOperation.reviewSetState.rawValue,
        FedOperation.reviewRespond.rawValue,
        FedOperation.agentFleetIdentity.rawValue,
        FedOperation.agentAvatarRead.rawValue,
        FedOperation.agentWhereMany.rawValue,
        FedOperation.agentFleetIdentityWatch.rawValue,
        FedOperation.agentWhereWatch.rawValue,
        FedOperation.pushSenderKeys.rawValue,
        FedOperation.pushSenderKeyAck.rawValue,
        FedOperation.pushSecretsRead.rawValue,
        FedOperation.agentDetails.rawValue,
        // They take exactly {worker, action} and {worker}, and refuse any other member.
        FedOperation.workerControl.rawValue, FedOperation.workerControlState.rawValue,
        // Board reads select by agent ID alone. Injecting the phone's session
        // would give prefrontal a second, conflicting selector.
        FedOperation.boardState.rawValue,
        FedOperation.boardVersions.rawValue,
        // The waiting jobs are a computer-wide list. Both requests take {}.
        FedOperation.awaitedApprovals.rawValue,
        FedOperation.awaitedApprovalsWatch.rawValue,
        // Prefrontal's work.graph takes exactly {id} and refuses any other field.
        FedOperation.workGraph.rawValue,
        // The Artifacts list takes only its filters, limit, cursor and include,
        // and refuses any other key (`invalid_request`); the attested route
        // identifies the phone.
        FedOperation.artifactListForUser.rawValue,
        FedOperation.usageGet.rawValue,
        FedOperation.usageWatch.rawValue,
        FedOperation.usageUseSavedReset.rawValue,
        FedOperation.usageStepsRead.rawValue,
        FedOperation.usageStepsSubscribe.rawValue,
        FedOperation.usageCacheSteps.rawValue,
        FedOperation.usageStepsContext.rawValue,
        FedOperation.sessionDataRead.rawValue,
        FedOperation.contextCacheWhy.rawValue,
        FedOperation.contextStates.rawValue,
        FedOperation.contextWatch.rawValue,
        FedOperation.contextSearch.rawValue,
        FedOperation.flowOverview.rawValue, FedOperation.flowOverviewWatch.rawValue,
        FedOperation.flowDetails.rawValue,
        FedOperation.flowDisable.rawValue, FedOperation.flowEnable.rawValue, FedOperation.flowUninstall.rawValue,
        FedOperation.flowTemplates.rawValue,
        FedOperation.flowRestoreStatus.rawValue, FedOperation.flowRestoreResume.rawValue,
        FedOperation.pageBundle.rawValue,
        FedOperation.secretPhoneKeysRegister.rawValue,
        FedOperation.secretDepositKeys.rawValue,
        FedOperation.secretDeposit.rawValue,
        FedOperation.keyDeposit.rawValue,
        FedOperation.secretApprove.rawValue,
        FedOperation.accessApprove.rawValue,
        FedOperation.recoveryPasskeySealPhone.rawValue,
        FedOperation.secretList.rawValue,
        FedOperation.secretCopiesCheck.rawValue,
        FedOperation.secretCopies.rawValue,
        FedOperation.secretDelete.rawValue,
        FedOperation.secretRevokeGrant.rawValue,
        FedOperation.secretHome.rawValue,
        FedOperation.connectDescribe.rawValue,
        // Callosum's consent key operations take exactly `{}` and
        // `{public_key}` and refuse anything else; Callosum knows the phone
        // from the session it checked with App Attest, not from the body.
        FedOperation.consentKeyStatus.rawValue,
        FedOperation.approvalKeyStanding.rawValue,
        FedOperation.consentKeyRegister.rawValue,
        // The tap key's take exactly `{}` and `{statement, signature}`.
        FedOperation.tapKeyStatus.rawValue,
        FedOperation.tapKeyRegister.rawValue,
        FedOperation.presenceWatch.rawValue,
        FedOperation.presenceAnswer.rawValue,
        FedOperation.presenceRequestStatus.rawValue,
        FedOperation.ownDeclaredOperationsRead.rawValue,
        FedOperation.ownDeclaredOperationsWatch.rawValue,
        FedOperation.ownProofRead.rawValue,
        // These take exactly `{}` and `{id, done}`.
        FedOperation.restoreRead.rawValue, FedOperation.restoreWatch.rawValue, FedOperation.restoreTodoSet.rawValue,
        FedOperation.computerPageRead.rawValue, FedOperation.computerPageWatch.rawValue,
        FedOperation.phoneRename.rawValue, FedOperation.phoneUnpair.rawValue,
        FedOperation.phoneIntroduce.rawValue, FedOperation.phoneLeave.rawValue,
        // Occipital's command relay takes exactly the members user-commands/v1
        // names and refuses any other field. The session a command acts on is
        // the request's `subject`; the attested route identifies the phone.
        FedOperation.commandsList.rawValue,
        FedOperation.commandsPreview.rawValue,
        FedOperation.commandsRun.rawValue,
        // AFT's shells operations refuse any key they don't know
        // (`invalid_params`) and admit the phone by its operator route.
        FedOperation.shellsList.rawValue,
        FedOperation.shellsStop.rawValue,
        FedOperation.shellsWatch.rawValue,
        FedOperation.shellsOutput.rawValue,
        // The voice-message calls have closed bodies: colliculus and routing
        // identify the phone by its attested route, and an extra member would
        // change a retried mutation's body (`client_job_id_reuse`) or be
        // refused (`route.select` refuses unknown members).
        FedOperation.contextForAgent.rawValue,
        FedOperation.mediaUploadBegin.rawValue,
        FedOperation.mediaUploadAppend.rawValue,
        FedOperation.mediaUploadStatus.rawValue,
        FedOperation.mediaUploadCommit.rawValue,
        FedOperation.mediaPrepare.rawValue,
        FedOperation.mediaSubmit.rawValue,
        FedOperation.mediaStatus.rawValue,
        FedOperation.mediaResult.rawValue,
        FedOperation.mediaCancel.rawValue,
        FedOperation.routeSelect.rawValue,
        // The head's model choices, model change, waiting plan and flush have closed bodies:
        // routing takes exactly {runner_module, harness?}; prefrontal {agent_id, model}, {agent_id}
        // and {agent_id, when, pending_generation}. Model change and flush refuse other members.
        FedOperation.routeHeadChoices.rawValue,
        FedOperation.runnerHeadSetModel.rawValue, FedOperation.runnerHeadModelChangeCosts.rawValue,
        FedOperation.runnerHeadPendingChanges.rawValue, FedOperation.runnerHeadFlush.rawValue,
        // An import is named by its own id, and its requests take nothing else.
        FedOperation.importStatus.rawValue, FedOperation.importRetry.rawValue,
        // A call's requests have closed bodies too, and colliculus binds a
        // key and a call report to their exact `call_id`.
        FedOperation.realtimeToken.rawValue,
        FedOperation.realtimeCallStarted.rawValue,
        FedOperation.realtimeToolCall.rawValue,
        FedOperation.realtimeCallReport.rawValue,
        FedOperation.realtimeCallEnded.rawValue,
        FedOperation.realtimeWatch.rawValue,
    ]).union(BudgetWire.operations).union(CingulateWire.operations).union(ConnectionsWire.operationNames)
        .union(SignInsWire.operations).union(HarnessInstallWire.operations).union(ComputerMoveWire.operations)
        // Every chat read names its target explicitly. The paired route identifies
        // the phone, so its own directory and chat ID have no place in the request.
        .union(ModuleRoutedClient.sessionReadOperations)
        .union(BotLinksWire.operations)
}
