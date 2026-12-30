# Chat

Accepting a send is not the same as the Fonso receiving it. A message on its way is an entry of the chat like any other (see [One list](#one-list)), joined to this device's copy by `clientMessageId`. When a message goes, waits, goes again or stops, and what the chat says about it, is decided by rules that all Alfonso apps share (see [Sending](#sending)). Lines below a message use the same measurement of a row's height before insertion as their drawing.

The conversation screen shows one Fonso's chat, newest at the bottom, and lets the reader write to it. `AlfonChatViewController` (`Alfonso/Projects/AlfonChatView.swift`) owns the transcript and composer. The home shell embeds it directly. Pushed transcripts, including read-only work transcripts, embed it in `ConversationScreenController`, which supplies UIKit navigation items and a conversation-contents menu.

The controller measures before inserting rows, holds the reader's scroll position while rows arrive at both ends, and moves the message bar with UIKit's keyboard layout guide.

Every live chat runs on a runner (Broca, Thalamus or Thalamus Pi). The phone reads and writes it only through Occipital, using the harness and chat binding proved by the Fonso directory. Prefrontal still serves asks, boards, rooms, notices, fleet, Fonso details and work; it never serves a chat. `ConversationHarness.chat` (`"opencode"`) is used only by DEBUG fixture screens. A chat that is kept on the phone is drawn meanwhile. A lookup in progress or a failed lookup says “Looking for this chat. Retrying…”. A resolved binding with no readable route says “Conversation unavailable” and “This chat can't be read from the phone.” The message field stays locked with “Can't send from this phone”. Waiting messages remain in the outbox and send if the once-a-minute recheck later proves a route.

## Waiting for first words

A Send that starts a turn plays a leftward ink shot from the send disc into the creature, then grows a glass bud. `ThinkingMotion` owns the halo, bridge, capsule bulge, two dots and five upright cloud lobes in the message bar's own glass container. Every piece's geometry is sampled once into keyframes that the render server plays, with repeating breathing and a traveling 1.8-second pulse; transcript measurement cannot stall a display-tick geometry loop because there is no such loop. A glass piece changes size through UIKit keyframes, never through tracks on its outer layer alone, because the glass is drawn by views inside the effect view, which would jump straight to the final size. A glass piece is never faded either: an effect view resting at alpha 0 draws no glass while it animates, so a piece hides by shrinking to nothing. The glass container extends 130 points above the bar without enlarging the bar's hit area. Once the shot lands at 0.41 seconds, 62 points of room open above the bar. Only a reader following the newest message moves with that change: the list takes its new position at once and only its drawing slides there (`TranscriptCollectionView.slideDrawing`), so a later pin to the newest message, such as the sent message's stored copy landing, can't cut the slide short. Programmatic room changes never summon the jump-to-newest control.

The word that the computer has the message (`SendingRules.Message.State.taken`) pinches off the bud and forms the cloud. The first row of the reply that shows at the chat's level of detail (Conversation, Work or Everything) folds the thought bubble back into the creature (`AlfonChatViewController.foldCloudForReply`): the cloud gathers into the second dot, that dot into the first, and the first into the creature, over `ThinkingMotion.foldDuration` (0.3 seconds). The reply's rows wait until the cloud is gone (`rowsUnderTheCloud`), and so does the pace of its words, while the room stays open. The drawing that then shows them takes the room over (`takeRoomOfTheCloud`): the content keeps at least its old height plus the room (`TranscriptExactFlowLayout.replyFloorHeight`), so the reply's first lines fill the space the bubble used, and only text beyond it pushes the conversation up, as streamed text always does. The floor is established for every room handover, including a reader just above newest who has stopped following incoming messages, so reducing the inset cannot clamp the conversation down. Reduce Motion has no fold wait. When the reply is withdrawn before it could show, the room closes by itself. The outbox's waiting, refused and uncertain failures fold the thought bubble too, as does a local preparation refusal. If no words arrive within 120 seconds of acceptance, it folds quietly. A send while the Fonso works is steering an existing turn and gets neither the arrow's dash from the send button into the creature nor the thought bubble. `ThinkingState` tests these transitions and fences stale events by message identity. `ThinkingSendTracker` follows the real outbox and retains a wait across screen replacement; leaving the screen or backgrounding stops its visual tracks, and returning shows the finished bubble without replaying Send. Reduce Motion replaces the whole sequence and room expansion with a gentle halo glow that fades when the wait ends.

Work that the level leaves out doesn't start the fold, and neither does what reaches the Fonso from others, such as a room post below the message. Showing the work folds the cloud at once when some is there already. A run that ends without anything to show folds it as well. Because an idle Fonso alone doesn't say that this message's run is over, that takes one of three signs: the run was seen working, it left entries below the message, or the chat's last run is another one than at the moment of the send. Words that came together with the run's end are shown first.

When you send a message, a thinking cloud appears above the message bar until the first visible words arrive. This works at every detail level. While the cloud is visible, the chat reserves an empty line at the bottom (`ChatFoldApplier.Inputs.waitsForFirstWords`). Once the cloud disappears, that line shows a spinner and a description of the work (`ChatFoldApplier.nowLine`). Its space stays reserved after the reply ends, so the chat doesn't jump.

At levels that show stretches of work, the line says “Working”. At Conversation, it describes the call that runs or ran last, or says “Thinking” (`ChatFold.Now`). That level leaves the work out of the list, so the call's name comes with the state of the chat (`ChatListState.running`). A turn that starts elsewhere, such as a wake, shows the line without the cloud.

The bud is paced by the median of the last 20 tap-to-receipt times for each phone-to-computer connection kind, defaulting to 0.6 seconds and clamped to 0.25–3 seconds (`ThinkingLatencyHistory`, `ThinkingLatencyStore`). History lives in the app's standard defaults, not the App Group. The phone reads `FedManagementClient.connectedVia` through service wrappers to distinguish local network, direct internet and relay. Prediction uses the last observed connection route without delaying the tap; receipt samples use the route read immediately after the receipt. An unavailable route has a separate unknown bucket. Waiting attempts that later succeed retain their original tap time. Hosted tests mount the real bar and real transcript rows, hold a real outbox send for its receipt, and check opening, failure, steering, visibility, Reduce Motion, and both live and stored reply handovers without a jump-button flash.

## One list

A chat is one list of entries, and everything in it comes from there: what the person wrote, words that are still being written, thinking, calls, sent messages, notices, wakes and the state of the reply. The computer puts the list together (`session.chat_read` and `session.chat_watch` of Occipital, both granted to the phone). The phone never joins a stored copy with a live one, matches texts or guesses which reply a word belongs to.

Each entry has an id that stays the same for good, a place in the list, a kind and a revision (`ChatListEntry`). When words come in, the entry's revision rises and its text grows; when the reply is stored, the same entry says so. So nothing on the screen is replaced at the end of a reply.

The rules of the list are written once for all apps, in Rust (`occipital-chat-list` in the Occipital repository, reached through OccipitalKit): what to ask for, how an answer changes the held chat, what to do when a watch ends or an answer is lost, how long to wait before the next try, and which entry is the first that looks different. While a computer still takes in a chat's older messages, for example after the Fonso changed its harness, the list keeps the page it has, and the spinner for older messages stands at its top (`ChatListState.takesInHistory`). The phone's part is around it:

| Type | What it does |
|---|---|
| `ChatListFollower` | The shared rules. Something happened goes in; what to ask, when to come back and what changed come out. It holds the chat. |
| `ChatListFeed` | Has the connection. It hands the rules every notice, answer and failure, and does what they say. |
| `ChatListPace` | How far the screen shows the list while somebody watches it grow. |
| `ChatListDrawer` | Makes the rows, off the main thread. |
| `ChatListReader` | The chat of one screen. Its one loop takes what is new, has it drawn and hands it over before it looks at the next thing. |
| `ChatListCopies` | The chats kept on the phone. |

A watch stays open while the chat is on the screen or beside it, and brings each change as it happens. A chat the person scrolls up in reads the stretch around the place they look at. At the end of a chat, too, the screen names the entries it has in sight: the list keeps enough entries above them, but a hundred calls can stand in one line and leave the screen nearly empty. With the names, a gap that is in sight closes before anybody scrolls. After a jump, for example to a search hit, the list can hold several stretches with something missing between them; the screen stands in one of them and draws only that one (`ChatListDrawer.stretch`). When a read or the watch fails, what is held stays on the screen, and a banner says why nothing new comes (`ChatLoadProblem`). When the computer says that this chat may not be read, nothing of it stays on the phone.

**The level decides what the computer sends.** Conversation asks for the list without the work (`view: "simple"`), Work and Everything for all of it (`view: "full"`). An entry's facts, such as whether a text is the answer or a work note, come from the computer; the phone doesn't work them out from the words or the persona.

### Words that are being written

New words come at a reading pace, whole words at a time. One entry is the front: everything before it is shown whole, nothing behind it is shown yet. So a call never stands above words that haven't come. The speed is the number of waiting characters divided by the usual time between two arrivals, at least 30 characters a second; once the reply has ended, the rest shows within 0.15 seconds. A link shows when it is complete, and so does a component of a rich reply. Open bold, italic, strikethrough and code marks are closed for drawing only (`LiveRevealMarkdown`).

Only what comes while somebody watches is paced. A chat that opens shows all it has, and so does one that isn't on the screen, and every chat with Reduce Motion. Scrolling pauses the pace, and a screen that is still busy with the last words gets no more.

A step redraws one row. It measures the row before drawing and moves the rows below only when its height changes. It reads only the end of the reply that can still change: finding links, splitting into segments, closing open marks and building the text each keep what the finished part reads as (`GrowingText`, `LiveReplyReading`, `LiveProse`) and give the same answer as reading the whole reply. Each cuts its text only at an empty line that more text follows, and only where nothing before it is open: no code fence, list, link or code block of tildes. Link definitions (`[label]: address`) count for the whole reply, so a reply that has one is linked whole at every step. `LiveReplyReadingTests` compares every step with a whole read and counts what a step reads (`MarkdownReadMeter`).

A rich reply that grows keeps one session of the library open and adds only its new bytes (`RichReplyStream`). While the finished reply is being prepared, its last growing form stays.

### What is asked for separately

The list never holds a call's output. An open call's page reads the call whole (`session.transcript_page` with its message's number), and once more when the chat says that the call ended. When the call's record says that there is a detail, the page reads it once (`session.tool_detail`). What a running command prints comes from its shell (`ToolPageShellFollower`), not from the chat.

Every picture that a call returned shows on its page, whether or not the page of the tool's module names it (`ToolRowPreparer.addingPictures`). Those it doesn't name stand above the first text output, or at the end. A page shows at most eight. A tap opens the whole picture over the full screen, read by its digest with `session.media`. The desktop and Android follow the same rule.

A tool's module can send a page for its calls. For a call without one, `OccipitalKit`'s `callView` says what the page holds: a title and a list of parts such as a caption, a table of facts or a file's lines. The desktop and Android use the same library, so its words and its choice of facts are the same everywhere, and each app only draws the parts. `CallViewInput` hands it the call with the names of the Fonsos that the app knows, and `CallViewBlocks` draws the answer with the blocks of a module's page. A part of a newer kind shows as its plain text. A tool that the library doesn't know, such as one from a server the person added, shows its fields and its output as they are. While a call runs, the page is described from what the chat holds. A call whose input is still cut says so and keeps the plain page.

How a call is drawn comes from its tool's maker (`display.views`). A tool that is called for the first time may have no view yet. The phone asks for a missing view again when one of the tool's calls begins or changes, and for newer views when a chat opens (`ToolDisplayStore`).

The page of a search hit reads its own stretches of the list around the message that was found (`ChatSearchAnchorReader`). They never become part of the open chat.

### The end of a reply

What a step says of itself, such as an error, the model that answered instead of the requested one, or that it never finished, stands once below the step's last entry (`ChatListRows.stepNote`). How the run ended is a line below the messages, above the ones that still wait.

A recorded reply `error` draws one quiet note and replaces the unfinished note. Both wrap without a line limit, keeping the icon beside the first line; height is measured with the same note view, font, icon spacing and available width used for drawing. With no error, an old incomplete reply still draws “This reply never finished.” when `isAbandoned()` is true. The phone chooses its sentence from the error's open-ended `name` and optional `statusCode`, never from provider text. A nonempty provider `message` makes the line a button: its sheet repeats the phone's sentence as the title, shows the status when present, and quotes the full selectable provider text in the body font, with only a leading stripe on the page background. Authentication names the paired computer, not the Fonso. Empty provider messages have no tap.

An active or paused `lastRun.awaits` supplies a waiting note and any future retry time, with messages from a plugin, runner, provider or host quoted only in the existing sheet, opened from a trailing quote glyph that is included in the note's pre-insertion height measurement. A countdown takes how long the wait has lasted from the computer's clock alone, because the phone's can differ.

### Kept chats

A chat opens with its messages before the computer has answered. `ChatListCopies` (`Alfonso/ChatList/ChatListCopies.swift`) keeps the newest 200 entries of a chat, at most 512 KB, in Application Support, outside of backups. All chats together get 32 MB, and those opened longest ago go first. The shared rules write a copy and read it; the phone never looks inside. The computer is told what the copy holds and answers with what changed since. A copy whose form is unknown, or that is damaged, is thrown away and the chat is read anew.

The designs that tools have for their calls and notices are kept once for all chats (`ToolDesignCopies`), so a kept chat has the words of its calls at once.

Whether a Fonso takes files, and which, comes with the state of the chat (`ChatListState`). When the answer is “unknown” (a new chat that hasn't used a model yet, for example), tapping the Fonso's creature at the leading edge of the message bar says the computer can't tell yet, rather than that the chat takes nothing.

Tests: `ChatListTests` and `ChatListFeedTests` run the computer's recorded answers through the shared rules, `ChatListPaceTests` plays random chats, and `ChatListScreenTests` drives the real screen against `ChatListComputer`, a computer that serves the list.

## Messages the person did not write

Installed modules can change what the person has written before the Fonso gets it. The bubble shows the changed words, because the typed ones are kept nowhere, and a small line below it names the modules in their order: "Changed by Hide phones" (`ChangedByLineView`, from the entry's `changedBy`).

Occipital serves attribution beside each module-sent row. `origin: {module}` draws a left-sided card headed “Relayed by the chat gateway” for wernicke, or “Relayed by <module>” for another module. `speaksFor: {agentId}` draws another Fonso's words with “From <name>” and its creature from the phone's fleet directory, the same directory approval cards use. A Fonso missing from that directory is “another Fonso” on screen and is identified by id in VoiceOver. `sentBy: {module}` draws a visible “From <module name>” card. These cards use the user-message Markdown renderer, including quotes, but never the person's bubble or sent-message matching.

`notice: {sender, deliveredAs?}` draws a quiet, one-line “Notice from <module name>” row. Only the reader's tap opens its plain, selectable text; arriving text cannot open it or change its folded height. The collection keeps expansion by row identity and measures the new height before applying that tap's update. Every marked row has a side-effect-free measurement, and all marks survive in the kept chat. Malformed marks are absent; unknown members are ignored. No attribution is inferred from words, so a person who types a relay header keeps that whole text in their ordinary bubble.

The module-name table is shared with notices riding a tool result. A riding notice with `speaksFor` uses the Fonso's fleet name instead of the carrying module's name in the tool details sheet. Marked text keeps Copy and Quote, but never offers to edit the message as the person's own send or restore the whole message to the message bar as a draft.

## Row identity

A row is named by its entry's id, or by the first entry of a stretch of work that it stands for. The height cache, the opened stretches and the place the reader stands at use the same name. It survives a restart of the computer and of the app.

## Layout: heights before insertion

The transcript is a `TranscriptCollectionView` with `TranscriptExactFlowLayout`. Self-sizing is off: `estimatedItemSize = .zero`. Before a snapshot is applied, each row's height is computed by `TranscriptRowView.height(entry:width:)` from the row components' own measurements. The results are cached in `TranscriptRowHeightCache` by entry identity and width. The drawn row uses the same components at the same width, so it renders at that height. A rich reply's cache key also carries the measurement's layout key (catalog digest, layout version, network and placement with the width), and a width change keeps the last committed height until the re-preparation lands.

An assistant turn carrying a reply stamp (`richUi` with dialect `1.0` and the embedded catalog's digest, served on the transcript row beside the row's own `network` field) draws as a rich row: the transcript prepares it through the engine — one reply session fed the full stored text and finished, then measured at the row's width — before the snapshot that adds or changes it applies. The prepared segments give the drawing tree and its height; `TranscriptRowView.height` answers from the prepared result. A preparation that misses the time budget or fails falls back to today's Markdown row for that turn for the rest of the chat session, and a rich row's height never changes after insertion (a debug tripwire fires on a laid-out height that differs from the committed one). With no stamp, and in Release builds, every turn draws exactly as before. A debug-only developer setting treats unstamped replies as dialect 1.0 for trying tags on a simulator.

Anything that draws inside a row must answer its height with nothing on screen. Examples are `AgentTurnBodyView.height`, `UserMessageBubbleView.height` and `ToolChipFlowView.height`. An image with declared pixel dimensions reserves its exact placeholder, so the row does not grow when the thumbnail arrives (`AlfonsoTests/ChatA/ImagePlaceholderTests.swift`).

Measuring is the expensive part of opening a chat: a conversation held on the phone can run to hundreds of rows, and measuring them all took about 400 ms on the main thread. So a chat draws only its newest 40 rows at first (`TranscriptRenderWindow`, `Alfonso/Chat/TranscriptRenderWindow.swift`). Each time the reader reaches the top of what is drawn, 40 more of the rows the phone holds are added above, keeping the visible row in place. Only when every held row is drawn does reaching the top ask the computer for older turns. The window is pinned by the time of its oldest row, so rows arriving at the bottom never push a drawn row off the top. A message the phone is still sending is always drawn, wherever it sits. A chat the home screen builds off screen, beside the board, measures those rows six at a time with a short pause between steps before its first paint (`prepareHeightsGradually`), so the build never holds a frame the dock is moving in. Replies with display tags get their layout before that (`prepareRichRows`), because their row has its height. One whose layout is ready only later is measured again with the next snapshot (`takeSettledReplies`). `AgentProseCache` keeps up to 4,096 measured sizes, dropping the older half at the limit, so reopening a chat measures little (`AlfonsoTests/ChatB/TranscriptRenderWindowTests.swift`).

## Scroll position

The view follows the newest content only while `TranscriptCollectionView.sticksToBottom` is set. It is set when the chat opens, by the jump to the newest, and when the reader's own drag or fling ends at the bottom. It is cleared when the reader starts to drag. Where the view happens to sit doesn't count: content getting shorter can leave a reader who scrolled up at its end without their doing, and that is not a choice to follow. While the reader is scrolled up, every change keeps the first row they can see where it is: rows inserted, removed or measured again above it, a prepended page, a filter change, live text replaced by its saved turn. The row is held by identity and put back after the snapshot applies (`TranscriptCollectionView.preserve`), because UIKit moves the offset itself while it applies a snapshot that inserts or removes rows above the visible ones. Adding up the height changes above the row can't see that move.

Live text can shrink a long way at once: a reply's reasoning, which can run to several screens, restarts as one line of prose, and a saved turn can be shorter than the live text it replaces. Below a reader scrolled up, that would leave their position past the new end, and the scroll view would pull their rows down to fit. So before each change, `holdVisibleBottom()` keeps the content at least as tall as the bottom of the reader's screen (`TranscriptExactFlowLayout.minimumContentHeight`), and a shrink leaves blank space below the end instead. The space is released as soon as the view follows the newest again; `positionAtNewest` releases it before aiming, so a jump lands at the content's real end. Preparing that position suspends only automatic layout pinning, not whether the chat follows the newest message, so a keyboard layout pass in the middle sees the same intent. Tests: `AlfonsoTests/ChatB/TranscriptScrolledUpTests.swift`.

## Message times

Dragging the conversation left shows when each message was written (`TranscriptTimeReveal`, `Alfonso/Chat/TranscriptTimeReveal.swift`). Every row on screen slides left with the finger, up to 76 points and a third as far as the finger goes beyond that, and each message's time comes in from the right edge beside it; letting go springs everything back. A message from today shows its time, an earlier day's adds the date on a line above, and an earlier year's writes that date in numbers (`TranscriptTimeStamp`), all in the phone's own formats. A stored turn shows its recorded time, a tool run its first turn's, and a message this phone sent its send time; a row that is no message slides without a time. The time sits past its row's trailing edge, outside the stack the row measures, so no row's height changes, and a row coming on screen mid-drag is slid to where the others stand. Only a drag that starts leftward and more sideways than up or down takes it. The transcript's own scrolling and the home screen's pager around it wait for it to fail, so a vertical drag scrolls and a drag to the right still pages to the board, and a drag that starts on a code block or table wider than its row scrolls that instead. Tests: `AlfonsoTests/ChatB/TranscriptTimeRevealTests.swift`.

Pulled farther, past the times, the same drag opens the details page. A capsule at the top reads "Pull for details", then "Release for details" once letting go would open it (at 180 points), and the phone taps each time the pull crosses that point. Only a finger lifted past it opens the page; a drag the system cancels never does.

## Details

`DetailsScreen` keeps the Fonso's name and model above Team, Setup and Context. The context bar in the creature panel opens Context directly. A pull past the message times or a tap on the chat's name opens the last tab shown for that Fonso, or Team on the first visit.

Team reads purpose and reporting links from `agent.details`, joins the named Fonsos to the fleet, and reads each project hire's purpose on the computer that serves it. Setup shows what the Fonso runs on and lets the user move it to a different harness. The Fonso's page keeps its history tabs.

The Context tab shows how the Fonso's chat uses its model's context and prompt cache. Its text never says "session": a Fonso keeps one conversation for its whole life, so the app doesn't show the computer's session ids or call the chat a session. Its steps come from Astrocyte's cache-step feed (`SessionCacheSteps`): one row per model step, newest first, with its cache reads and writes, new input and output, and its verdict, which Astrocyte judges by comparing what the step read from the cache with what the cache should have held after the previous step: cold start for the chat's first step, full bust when nothing was read from the cache, bust below 80% of the expected amount, warning from 80% up to 95%, stable at 95% or more, and unknown when the step reported no cache read. The page takes live updates from the computer when the computer offers them, and otherwise reads again every few seconds. The context card and the reasons for busts come from Magic Context (`SessionContextReads`):

- The breakdown splits the session's tokens by part, such as system prompt, tool definitions, memory and history, with what no part accounts for shown as unattributed, so the parts never pretend to add up to the provider's total. Estimates are marked with ≈. The model's window shows only when one is reported, with a note on where it came from only when it isn't the model's own window. The header names the model in words, such as "Claude Opus 5.5 · Anthropic".
- The breakdown is read when the page opens and again only when a newer step arrives, at most once every 5 seconds. A transient failure keeps what is shown.
- Each bust or full bust is explained once, in batches of up to 100 steps: what Magic Context decided, why, what changed and what it dropped. A step Magic Context has no decision for keeps only its own verdict.
- A session Magic Context doesn't manage shows the provider's total and says so. A session whose breakdown Magic Context can't serve shows a quiet line, and its steps stay.

Model names in Details and rich tool rows come from the computer's model catalog through Occipital's `display.model_names` read, with local formatting until an answer arrives.

Both reads run only while the page is on screen and the app is active. Tests: `AlfonsoTests/Transport/SessionCacheStepsTests.swift`, `AlfonsoTests/HomeA/SessionContextReadsTests.swift`, `AlfonsoTests/HomeA/MagicContextReadVectorTests.swift`.

When the computer offers `usage.steps.context` to this phone, the tab opens the newest 200 steps as a single joined page. The live feed reads after that page's `through`; scrolling near the end loads up to 500 earlier steps at a time using `next` as `before`. An older page never changes the live position. If either position expires, the tab opens a fresh newest page for the same chat and resumes from that page's positions. A step keeps its identity across updates and the list keeps a visible step in place if it is still held.

Computers without the joined read still use `usage.cache.steps`, then read the live feed from its retained beginning. On either path the cache figures cover the held steps and say so while there are earlier ones. For chats Magic Context doesn't manage, the newest held positive prompt supplies the context size, unless the joined opening page supplied a newer `latest_prompt` outside the window. That size is not a displayed step and is not counted in the cache figures. The joined read's wire and paging tests are in `AlfonsoTests/HomeB/UsageStepsContextTests.swift`.

## Rendering

**Another model in the middle of a turn.** A change can cost something then: the new model may not be able to read the Fonso's thoughts, and the conversation is read once more. So a pick in the creature panel goes through the rules that all Alfonso apps share (the crate `model-change` in alfonso-rules, `ModelChoosing` in Swift). They read what it costs (`runner_head.model_change_costs`), send a change that costs nothing at once, and otherwise open `ModelChangeSheet`, which asks from when it counts: from the next request to the model, or at the end of the turn. `ModelChange` carries the events and the rules' orders; no view decides anything. The sheet opens only when the costs are there or after 0.7 seconds, so that most picks show none. A change that waits, or that didn't happen, comes with the chat's own state (`modelChange`): the panel names the model that still answers, and below it the change, which opens the same sheet. A computer that doesn't offer the reading takes the change from the next message, as before.

An assistant reply carrying `modelFallback` shows “Answered by <answered> instead of <requested>.” below it, using the computer's model names when known and raw ids otherwise, in a fixed-height single line whose full sentence is available to VoiceOver.

What the chat draws of its list depends on the detail that the reader picked for this Fonso (`ChatLevelStore`, `ChatFold` in `Alfonso/ChatLevels/`): reasoning, tool calls and injected machine blocks stand there, fold into a line, or stay out. `TranscriptInjectedBlockFilter` strips only balanced, closed tags, so a reader discussing a tag name keeps their text. A user turn that was nothing but injected text, such as a wake digest, has no row while injected blocks are hidden. A turn that arrived with no text is a captionless file and keeps its row. The pick follows the Fonso between computers, and all worker transcripts share one. The home screen offers it from the chat page's trailing button (see [Home screen](home-shell.md#drawers)).

A turn whose role is `system` is the session's system prompt, which a worker's transcript holds as its first turn. It draws as one folded card, "System prompt" with its length in words, at a fixed height (`SystemPromptRowView` in `Alfonso/Chat/SystemPromptRow.swift`), and a tap opens the whole prompt as a sheet (`SystemPromptReader`). The content selection doesn't hide it. Tests: `AlfonsoTests/ChatA/SystemPromptRowTests.swift`.

Fonso replies are split at code and table boundaries by `AgentTurnBodyView` (`Alfonso/Chat/AgentTurnBodyView.swift`). Prose is one selectable `SelectableMarkdownTextView`, built from `MarkdownAttributedText` (`Alfonso/Chat/SelectableMarkdownText.swift`). Fenced code goes into `AgentCodeBlockScrollView` and tables into `AgentTableBlockScrollView`. Both scroll sideways without wrapping, so columns survive, and both have a copy action. `AgentProseCache` parses and measures prose once per input. A stamped reply instead draws its prepared tree (`Alfonso/RichUI/Reply/`): prose through the same Markdown prose path (not selectable, so its links draw but a tap has nothing to act on), and display tags — badges, callouts, tables, link cards — through the reply component views at their measured boxes. With network `no` a link card and its links draw as text. User turns are `UserMessageBubbleView`, filled a shade off the paper (`AgentPagePalette.bubble`) with their words in ink, like the Fonso's. The chat draws on the app's paper, its send button is an ink disc, and a web link keeps its text's colour and is underlined: nothing in the chat takes the system's blue. Tool activity is `ToolChipFlowView`, and reasoning is `ReasoningBodyView`.

### Written mentions

Sent user bubbles, Fonso replies (including rich-reply prose), room posts, ask questions and clarification threads draw recognized `@NAME` spans as the same creature chips the inputs use. Stored and sent text remains plain `@NAME`. The production Occipital resolver supplies UTF-8 spans under `cortexkit-occipital-refs` rules version 2; `TextReferenceLinks` shares its bounded cache between issue links and mentions. The app names the Fonsos whose names have several words to the resolver, so that `@Tax Help` is one mention. Code, existing links and table cells never receive mention chips. Unknown names remain plain text.

Fonso names match the fleet's registry names without regard to case. Room posts recognize only member Fonsos, a person member's one-word display name, and `@all`; a nonmember stays words because a chip means a mention wakes that member. A person's chip has no creature, and `@all` has the group treatment. The phone learns the reader's name only from a room snapshot seen during the current launch, keeps it in memory only, and never guesses it. Before such a snapshot names the person, their mention remains plain in chat and asks.

Each attachment is exactly one font line tall. The registry snapshot joins the prose measurement's cache key, and a transcript retains that snapshot with its pre-insertion height. Drawing, cell reuse and appearance changes use the same targets and attachment widths. A fleet poll cannot change a measured row in place; a new width or a reloaded conversation can measure from the newer registry. Room and ask prose likewise keeps its measured targets until its text or width changes. Fonso chips open the Fonso's page through the same home/dock `openAgentBoard` route. Person and group chips do nothing.

`project.yml` pins OccipitalKit and the checksum-verified examples for text references and library calls. A rich reply carries the digest of the component catalog it was written against. The app draws it with components only when the library holds that catalog. Replies written against a retired catalog use the unknown-catalog path below.

A single line break in a reply stays a line break, in stored and in growing replies (`RichReplyMarkdown`, `RichReplyLiveProse`), although Markdown would allow a space there: a Fonso who writes numbers or an address on lines of their own means them so. Documents that open in the reader still join wrapped lines (`MarkdownBlock.LineBreaks.joined`).

A reply in known dialect `1.0` with an unknown catalog, including that retired digest, is parsed by `OccipitalEngine`, which already parses catalog-matching rich replies. Its `readable_text` export is measured and drawn literally, never reparsed as Markdown. Badges draw their labels; callouts keep their titles and bodies; code stays literal. Finished tables show their header first, then tab-separated cells, capped at 200 rows. The readable export omits component attribute syntax such as tone and layout settings. The separate `plain_text` export remains the whole-reply Copy payload and VoiceOver label; a partial selection still copies only its selected visible words. An unknown dialect keeps the ordinary Markdown fallback.

Provisional chunks draw the `readable_text` words streamed so far. If an initial chunk has no readable words yet, thinking stays visible; an empty later export keeps the last nonempty measured text. Each chunk appends only its new bytes to the open session; the phone does not reopen the session and resend the earlier prefix.

Tests: `MentionDisplayTests`, `TextReferenceLinksTests` (all 28 recorded span cases through the production call), and the filtered engine/vector and reply suites. Light/dark chat and room renders are exported to `/private/tmp/mention-draw-renders/`.

### Links

Issue and pull-request mentions are resolved by OccipitalKit against the drawing Fonso's optional `ProjectInformation`, without changing stored text; qualified `owner/repo#N` references also work without a project. UIKit chat table cells remain non-interactive labels, so reference-link syntax is not injected into their source and their measurements stay unchanged.

Fonsos write references as markdown links with a human label: `[the question](ask_00000001)` for an ask, `[report](art_12ab34cd)` for an artifact, `[File.swift](/abs/path/File.swift:12)` for a file. Prose keeps each link's target as the text's `.link`; a table cell, drawn by a label that can't open one, keeps only the words. `ChatLinkTarget` (`Alfonso/Chat/ChatLinks.swift`) sorts a target into a web page (`http` or `https`), an ask (`ask_` and at least eight hex digits), an artifact (`art_` and at least eight hex digits), a file (an absolute path, with an optional `:line` or `:line:column`), or anything else.

A link opens only where it leads somewhere the phone can show, so a tap never ends at nothing. `ChatLinks.shown` decides it for each text the view shows: a web link takes the link colour and opens in Safari; an ask link opens only while the ask waits on the reader, and is drawn on an amber chip, the app's colour for things waiting on the reader; a file or artifact link opens only once the conversation's computer has confirmed it, and is drawn on a card chip in the page's card colours; every other link, including an ask already answered, loses its link and reads as plain text. Only colours change, never fonts, so the text lays out exactly as the cached copy its row was measured from. The home screen's coordinator sets `ChatLinks.shared`: how an ask opens (its page, pushed like the Fonso page's notes) and, on every poll, which asks are waiting. Each text view that shows a link registers there and styles its links again when that set changes. Chips are `CAShapeLayer`s behind the text, shaped from the text view's own selection rectangles so a chip follows its words across a line break, with implicit animations off so a chip never slides or fades. Tests: `AlfonsoTests/ChatB/ChatLinkTests.swift`.

Files and artifacts are checked per conversation. Each chat screen holds a `ChatLinkScope` (`Alfonso/Chat/ChatLinkScope.swift`) with its computer's client and hands it to every row, and each prose segment of a Fonso's reply asks it about the links it shows. Paths shown together go in one `operator.file_status` call of up to 32, and only a regular file that exists opens; each artifact is described by `artifact.get`, and opens when it has bytes or is a link to a web page, which then opens in Safari. A link the computer said no to, or whose check it refused with a code (as a computer whose running version doesn't serve the check yet does), stays plain for five minutes before it is checked again, since a Fonso may write the file later. A link whose check failed to reach the computer also stays plain, and is checked again after 30 seconds. A computer that doesn't offer the operation to this phone isn't asked at all. These reads are the phone user's, not a Fonso's: the computer admits only the paired phone's route and refuses simulators, and it refuses keys and credentials however they are reached. Streaming replies don't check their links; the stored turn that replaces one does.

A room post is checked on the computer its Fonso was on when it wrote, which the post names by its machine ID (`author.computer.id`). `RoomTranscriptController` holds one scope for each such computer. Without an ID, or when no paired computer or more than one has it, the files a post names stay plain text.

A tap opens the document in the full-screen reader (`ChatDocumentReaderController`, `Alfonso/Chat/ChatDocumentReader.swift`), which grows out of the tapped link. The keyboard goes as the reader opens, as it does for a photo, since the keyboard is drawn above every screen; the message bar is part of the page the reader covers. Inside it is the shared UIKit `DocumentReaderPage` (`Alfonso/Pages/DocumentPageChrome.swift`), also used for ask HTML attachments. A text file reads as source, monospaced and unwrapped with line numbers, scrolled to the line its link names, which is marked in amber; a file of more than 4,000 lines shows 4,000 around that line (`SourceWindow`). Markdown linked without a line is rendered, and an image is fitted and zooms. A PDF, linked by a `.pdf` path or stored as a PDF artifact, opens read-only in PDFKit as an ask's PDF attachment does (see [Asks and boards](asks-and-boards.md), `PDFReaderSurface`), even when the link names a line. Pages of `operator.file_read` and `artifact.read` are joined until the end (`DocumentRead`, `Alfonso/Chat/DocumentReads.swift`); a file whose pages stop sharing one digest changed mid-read and is read again once. A document larger than 8 MiB isn't downloaded. A file opened again in the same conversation sends the digest it had, and the computer answers `unchanged` without its bytes when it hasn't changed. Tests: `AlfonsoTests/ChatA/ChatDocumentLinkTests.swift`, and `AlfonsoTests/ChatA/DocumentReadVectorTests.swift` against prefrontal's served samples, pinned from the tags `operator-file-read-v1` and `artifact-reader-v1.1`.

An HTML file linked from a Fonso's chat or board opens as its page, with a Page and Source switch above it (`PageContentController`, `Alfonso/Pages/`); a link that names a line opens on the source. The page is drawn from a bundle the computer seals for that Fonso's session (`page.bundle`): the phone reads the bundle's manifest and serves the page its own files only from the artifacts it names, by exact path (`PageResourceLoader`, `PagePath`). Each page gets a fresh web view with no stored data or bridge into the app; it starts in Lockdown Mode unless the reader chose to run that bundle fully (`PageWebView`). Scripts run, and the page may also load from the web, when the session is allowed network, including when prefrontal reports its network as unknown; without network the page is static and blocked from everything outside its bundle. The page never goes to another address; only a jump to a part of itself, as from a table of contents, is allowed (`PageNavigationPolicy`). It lies on the white ground a browser gives it, also in dark mode, unless it brings its own. Lockdown Mode turns off WebGL, WebAssembly and the faster script compiler. A page whose scripts run shows a line under it while it is locked down: it offers **Run fully**, or, when the phone itself is in Lockdown Mode, says why it can't. After a confirmation the page reloads without Lockdown Mode, and the choice is remembered for that bundle on that computer (`PageRunFullyStore`); the computer gives a changed page a new bundle, so a changed page asks again. Running fully leaves Lockdown Mode at the phone's own setting instead of turning it off: WebKit lets only an app allowed to be the default browser turn it off, so a phone in Lockdown Mode keeps every page locked down. The page can't navigate: a tapped web link opens a sheet with the full address, and only Open hands it to the browser (`PageNavigationPolicy`, `PageConfirmationController`). A line under the page names the files the computer left out that the page can't otherwise load, and why; a web address left out of the bundle isn't named on a page that may load from the web. Tests: `AlfonsoTests/Pages/PageReaderTests.swift`, and `AlfonsoTests/Pages/PageBundleVectorTests.swift` against prefrontal's samples, pinned from the tag `page-bundle-vectors-v1`.

The reader's source map (`MarkdownCharacterMap`, `Alfonso/Base/Chat/MarkdownSourceMap.swift`) connects rendered UTF-16 character ranges to the original Markdown's UTF-8 byte spans, including joined lines, so passage notes can quote findable source rather than rendered text. `MarkdownAnchor` stores that source quote, byte offsets and inclusive line numbers, and on each side as much context as fits in 32 whole grapheme clusters and 256 UTF-8 bytes, nearest the quote first. A quote over 4,096 bytes is refused, never cut; context only helps find the quote again, so it is shortened instead of refused. On a new version, exactly one exact-quote occurrence matching both contexts wins; otherwise a globally unique exact quote wins. Zero or ambiguous matches are outdated, never resolved by proximity.

### Notes on a file or an attachment

An HTML attachment opened as a question's attachment also takes notes on **Source**, including when opened from its review on the Artifacts tab or a review-reply notification. Its **Page** uses the same sealed-bundle reader as a chat HTML file, selected by the question and attachment rather than by a file path. Source shows literal HTML and maps a selected passage directly to its UTF-8 bytes; it does not parse markdown or run the HTML. A note's number stands beside its first line there too and opens the note. Source lines run past the screen, so the numbers stay at the screen's left edge while the text moves sideways under them. The same confirmed-checksum, stored-artifact, question and review-target requirements apply as for markdown attachments. This does not enable notes on arbitrary HTML file paths or on inline attachments.

A markdown file opened from a Fonso's chat or board takes notes for that Fonso (`ReviewReaderSurface`, `Alfonso/Reviews/`). The scope names the Fonso (`ChatLinkScope.reviewTarget`); a file opened anywhere else, or through a client that names no paired computer, reads as before. A markdown attachment opened from a question takes notes the same way, for the Fonso that asked (see [Asks](asks-and-boards.md#evidence-attachments)); so does one opened from a review of it on the Fonso's Artifacts tab or from a review-reply notification, which open it as that question's attachment (`ChatLinkTarget.attachment`, `ArtifactSummary.ask`). An attachment takes notes only on a checksum its read confirmed: the ranged read, which compares the bytes with `artifact.stat`'s SHA-256. Read through the older paged operation, which checks nothing, it takes none. Plain text and other kinds take no notes, as with files. Prose, headings and list items are text views the reader can select in, each drawing exactly the source map's rendered characters, so a selection's offsets are the map's: the edit menu over a selection offers Comment, Ask and Suggest change, and the note quotes exactly the selected source. Code, tables and rules offer the same three on the whole block from a long press. A passage with a note is underlined in amber, and the note's number stands in the margin beside the line on which its passage begins (`ReviewNoteMargin`). Numbers for one line stand below each other, and one that reaches past its paragraph still takes a tap (`ChatSideOverhang`). A passage in a table or a quote, which have no selectable lines, counts as beginning on the first. A note whose passage is no longer found exactly once has no number in the margin and stands at the end of the notes list, in its own group "Not in this version".

This reader draws a Mermaid fence as the chat does (`ChatDiagrams`), before it measures its first rows, so no row changes its height later. A note on a diagram, from its long-press menu, is about the whole fence, and its number stands beside the diagram's top. A fence that can't be drawn keeps its code.

Before any note can be written, `review.list` asks the computer for the Fonso's newest review of the file, so a new note never starts a second review beside one that exists; until it answers, or if it fails, notes are off. For an attachment it lists the artifact's reviews (`subject: {kind: "artifact", artifact}`), which come from every question the artifact is attached to, and follows the one whose `subject.ask` is the question it was opened from, reading on through later pages with the opaque cursor. Each question keeps its own drafts of the same attachment (`ReviewDraftKey.Subject.artifact`). Its first round creates the review with `subject: {kind: "artifact", artifact, sha256, ask}` and no Fonso, since prefrontal sends it to the Fonso of that question; a request without the question is never built, so prefrontal never picks one (`ambiguous_attachment_ask`, which the reader reports in a plain sentence and never sends again). An `invalid_subject` refusal on an attachment, prefrontal's answer for a document that isn't text, turns notes off for it, also when it opens again. Notes are drafts, saved as they're typed (`ReviewDraftStore`), until Send hands them to the round sender, which sends them once under one send id: the first round creates the review on the version shown, a later one is a round on that review naming the version shown. When a Fonso moves to another computer, its reviews go along, and the old computer then refuses a round with `review_not_found` or `agent_move_released`. The round sender looks up which paired computer holds the Fonso now, gives it everything saved for that review in one write (the round with its send id, other drafts, replies and marks), and sends the same round there. An open reader goes on with the same notes on that computer. While the phone doesn't know the holder, the round waits and is looked up again every five seconds; it is refused only when the holder doesn't know the review either. A round whose reply was lost is only ever asked again on the same computer. A suggested change asks for the new wording first and the reason after it, optionally. The review each round's reply carries is kept with the phone's review reads (`ReviewReadStore`), so the file shows its sent notes the moment it opens again; while the reader is on screen and the app is in use, it reads the review's changes when it opens and every 15 seconds. `ReviewReaderSurface` reads `UIApplication` activity and stops its refresh when it is hidden or the app is inactive. The bar at the foot of the file names what waits to be sent, one count per kind (notes, replies, marks: "1 note, 2 replies and 1 mark not sent · 4 open"), then the open notes and, separately, open notes whose passage is no longer in the file ("· 1 on changed text"), since those get no number in the margin. A sent note opens as a thread with the Fonso's replies, an answer box and Mark done or Reopen. Its state stands once, between the quoted passage and the note's first words: "Open · 1 answer", or the waiting mark with Undo. The line under the answer box says how answers and marks leave: with the next "Send to" the Fonso, or, in a document opened from an open question, also with the question's answer. A reply and a done or open mark wait with the note drafts ("You · Not sent", "Done · not sent" with Undo) until Send, which carries every new note, reply and mark in one `review.round` under one send id, so the Fonso is woken once; on a question's document they also go ahead of its answer (see [Asks](asks-and-boards.md#notes-that-go-with-an-answer)); a send with only replies or marks names no version and makes no new round. A refusal that names one item (`detail.part` and `detail.index`) marks that draft and keeps every draft; a note a refresh no longer lists stays in the notes list while it has drafts, so they can be removed. Samples: prefrontal's `reviews-round-send-v1` (`AlfonsoTests/Fixtures/reviews-round-send-v1/`). A tapped review-reply notification opens the file or attachment its review is on (`ReviewOpening`), read from the computer that sent it, or, when that one no longer has the review, from the computer known to hold its Fonso now; an attachment is described with `artifact.get` and opens as the question's the review is from. Tests: `AlfonsoTests/ApprovalsA/ReviewReaderTests.swift`, `AlfonsoTests/ApprovalsB/ReviewNumbersTests.swift`, `AlfonsoTests/ApprovalsB/ReviewRoundSendTests.swift`, `AlfonsoTests/ApprovalsB/ReviewMoveTests.swift`, `AlfonsoTests/ApprovalsA/ReviewAttachmentTests.swift`.

A review's history is the versions its rounds were sent on, and no others (`ReviewHistory`, `ReviewReaderModel.history`): rounds in number order, with consecutive rounds on one version as one entry, each listing its round numbers, its first round's time, the copy prefrontal kept and the notes first written on it; the newest round's version is the current one. Each round's `snapshot` says whether prefrontal kept a copy: `stored` names the artifact holding the whole file (for a file or attachment round, its SHA-256 is the round's version; an unchanged round reuses the earlier copy, and an attachment's rounds name the attachment itself). A diff review's version is its head commit, and the app shows no diff's copy; `too_large` and `unavailable` (the file couldn't be read, is on another computer, had changed, or predates copies) keep none. An unknown state reads as no copy and an unknown reason as unavailable. A version's text (`ReviewVersionTexts`) is read with `artifact.stat` and `artifact.read_range` and shown only when its size and SHA-256 match the copy's record and the round's version and it is valid UTF-8, kept byte for byte with any NUL or CRLF; anything else, and each reason for no copy, is said in its own plain sentence. Texts stay in memory per computer and artifact while the reader is open, and only for the checksum they were read at, since an attachment that grew keeps its artifact id. A note on its own version is placed by its anchor's stored offsets, which must hold its quote; offsets that don't are reported as a fault, never moved. A note whose quote and context don't find exactly one passage in the version shown, because its text changed or now appears twice, points at the version it was written on and the place its anchor recorded there (`whereThisWas`). Changes between two versions are a minimal line diff (`ReviewLineDiff`, Myers), with CRLF compared as LF, refused as too large to compare above 20,000 lines a side. Tests: `AlfonsoTests/ApprovalsB/ReviewSnapshotVectorTests.swift`, `AlfonsoTests/ApprovalsB/ReviewHistoryTests.swift`, `AlfonsoTests/ApprovalsA/ReviewLineDiffTests.swift`.

When a review has more than one version, the reader shows a strip of them above the file (`ReviewVersionStrip`): "Now", then each earlier version by when its notes were sent. A version with no stored copy is drawn faded with a dashed edge. Tapping an earlier one opens it (`ReviewVersionPage`) as numbered source lines, with the lines its notes cover washed amber and each note's number in the margin, and the notes written on it listed below. A switch shows what changed from it to now, line by line, with long unchanged stretches folded. When the text can't be shown, the page says why in one sentence and still lists the notes written on that version (`ReviewHistory.notesAsRecorded`): a note with a passage shows its quote and the lines its anchor recorded, one with no passage reads "Whole file", and one whose recorded lines make no sense reads "Not placed". It offers Try again only when the computer didn't answer, or the read failed, stopped partway or found a copy not yet finished, since those can come out differently next time; no usable copy, bytes that aren't the version's text and a refusal by code describe the copy or the computer's decision, so they don't offer it. A note whose passage changed offers "Show where this was" in its thread, which opens the version it was written on at its lines. The rows and names come from `ReviewHistoryPresentation`.

The review the reader shows first is the saved copy, so it draws at once. A saved copy can lack fields a newer build reads, such as each round's snapshot, and reads by cursor carry only new events, so they'd never fill those in. So the first read after the reader opens takes the whole review with `review.get`. Later reads take only what's new by cursor, falling back to the whole review when prefrontal refuses the cursor or sends an event the phone can't merge (`ReviewScreenModel`).

## Composer

The message bar stands in the screen's own page, on the keyboard. `ComposerPagePlacement` (`Alfonso/Chat/KeyboardAttachedComposer.swift`) adds it as an ordinary subview with its bottom held to the page's keyboard layout guide: the keyboard's top while one is up, the top of the home indicator's inset while none is. iOS animates the guide with the keyboard and moves it with the finger while a drag takes the keyboard down, so nothing in the app moves the bar up or down. Being part of the page, the bar slides with the page in the home screen's pager and sits under whatever covers the page. The guide's dismiss padding is the bar's height, so a drag in the transcript starts taking the keyboard down as the finger crosses the bar's top edge.

- `ScreenComposerContainer` is the bar: glass capsule, attach control, send control and attachment tray. `ComposerTextField` is a `UITextView` that grows to eight lines. A draft of several lines keeps the vertical room a single line has (`ComposerMetrics.textRowPadding`); the send control stays at the capsule's bottom.
- The bar is wide while the field is being edited and narrow at rest. Which one follows the field's begin- and end-editing callbacks, not whether it reports first responder, so every way of closing the keyboard ends in the same resting width.
- `ComposerMetrics` is the only source of the bar's geometry. Every piece is placed from this arithmetic, never from another piece's laid-out frame.
- The transcript's clearance takes where the bar stands from the guide (`ComposerPagePlacement.bottomInset`) in the page's own layout pass, the pass that places the bar, so it moves with the keyboard frame for frame.

A draft that gains or loses a line changes three things: the capsule's height, the bar's height and the transcript's clearance. They must reach the screen on the same frame. The screen gives the bar its new height, and moves the drag's starting edge with it, in the same turn as the text change, and lays the page out in that turn (`ComposerPagePlacement.setHeight`). The transcript's clearance is a content inset, which takes effect without a layout pass, so a bar left for the next pass was drawn one frame at its old height. The bar has no intrinsic size, so its height constraint is the only one; with an intrinsic height as well, the two disagreed for a layout pass. `ComposerLineChangeFrameTests` measures the capsule, the bar and the clearance at every Core Animation commit, each frame the app hands to the screen, while a draft goes 3 → 4 → 3 lines and back.

A screen or card that covers the conversation, such as a photo, a file or a tool call, lets the keyboard go before it opens, since the keyboard is drawn above every screen; the bar is covered with the page. A chat page that is out of view in the home screen (`HomeChatPage.isInView`: waiting beside the board, or under a drawer or another section) lets its keyboard go the same way. After the photo grid or a system picker, the field takes focus back only if it had it before (`restoreComposerFocusAfterAttachmentFlow`). Tests: `AlfonsoTests/ChatB/ComposerPageBarTests.swift`.

`ConversationScreenController` pins the chat to the bottom of its view, not the bottom safe-area edge. The chat uses scroll insets for clearance and places the composer with the keyboard layout guide. `ComposerRestingStateTests` checks resting geometry after the keyboard closes. `PassthroughStackView` and `ControlOnlyHitTestView` hold the banner and jump control above the bar and pass other touches through. Drafts and staged files survive screen rebuilds in `ChatCompositionCache`, which is held in memory only. `UnsentDraftStore` (`Alfonso/Chat/UnsentDraftStore.swift`) also saves the words of a chat or room message, and the photos and files of a chat message, so an unsent message is back in its field after iOS closes the app. It keeps one record per draft in `WrittenStore`, under the computer's key and the chat's session or the room's id, protected until the first unlock and left out of backups, and writes them off the main thread after typing pauses and at once when the app leaves the foreground. A room's Urgent choice, quote cards, a photo still being prepared and the original pixels for markup aren't saved; quotes come back as the `> ` lines Send writes. A draft's files lie in the store's `files` folder, as hard links where the file is already on disk. They are written before the record that names them and deleted after it stops naming them, and the next launch deletes what no record names. Opening a chat reads only the record and each file's size; thumbnails follow off the main thread, and the upload checks the digest. A restored attachment gets a link of its own in `.drafts`, so sending or removing it doesn't depend on the draft. If a file is missing or has another size, the others come back and the bar says so once. `DraftFileSweep` empties both `.drafts` folders once per launch, before the first new file goes in. A sent message's words and files stay in the draft until the message is stored, and the same write takes them out, so closing the app while a photo prepares puts the words and the ready files back in the field; the running app never shows them twice. A Fonso's new session on the same computer takes over the draft, even when the switch happened while the app was closed. Removing a computer deletes its drafts and deleting the account deletes all of them. A store that can't be read is moved aside with all its files, and a new one begins. Tests: `AlfonsoTests/ChatB/UnsentDraftStoreTests.swift`, `AlfonsoTests/ChatB/UnsentAttachmentTests.swift`.

The transcript uses `keyboardDismissMode = .interactive`. On iOS 27 the keyboard is drawn out of process, so the app has no keyboard view it could move itself; the keyboard layout guide is how the bar follows it.

### Quoting selected words

Select words in reply prose, visible reasoning or a sent bubble and choose **Quote**
after Copy. The selection is appended at the end of the field, after existing text,
and the cursor moves to an empty comment line below it with the keyboard up. Exact
duplicate selections are ignored. Each atomic block shows at most two lines in
softer ink beside a slim rule; its × removes only that quote. Comments can be typed
between blocks, including additional blank lines. Return before a block opens a
comment line before it. Typing cannot replace the block, and backspace at its
paragraph boundary does nothing rather than merging a comment into the quote.

The field's TextKit 2 view attachments have content-derived bounds, so blocks are
measured like text: they count toward the same eight-line limit before the field
scrolls, and a change in the field's height moves the bar through
`ComposerPagePlacement`, the one path that sets the bar's height, exactly as typing
a new line does. There is no separate quote stack or height cap. The conversation's
in-memory draft retains the ordered text and quote parts when leaving and reopening
it. Read-only transcripts and non-transcript text offer no Quote action. VoiceOver
names each block and its remove button using the passage's first words.

Send serializes the parts in document order, with a blank line between parts and
the whole message trimmed. Comments retain their typed text and blank lines.
Each quote becomes a Markdown block quote. Blank quoted lines are `>`;
other lines start with `> `. Each selection is trimmed and capped at 2,000 Swift
characters, with `…` appended when cut. Quotes alone can be sent. The blocks clear
with the submitted draft, and the outbox receives one plain text message. It gets
its own `clientMessageId` and is retried like any other message, so a quote adds
nothing to the send path. Both speakers' block quotes use the same
softer ink and slim rule as the inline blocks.

### Reporting words

Select words that a Fonso wrote and choose **Report…**, the last entry of the
same menu, or hold a Fonso's post in a room. `WordsReportSheet`
(`Alfonso/Reports/`) shows the marked words exactly as they leave, asks for one
of six reasons and offers a comment. Send posts them to CortexKit's service
(`POST v1/device/report`) signed in with the phone's device token and not through a
computer, where the Fonso could read the report. A report has at most 2,000
characters of the words and 1,000 of the comment, a name of its own, the app's
version and build, and nothing else: no Fonso, no chat, no name of a model.

Nothing waits in the background. A report that couldn't be sent stays open with
everything in it, and the next try has the same name, so that the service takes
it once. After too many reports in a day the sheet says when the next one can
go. The demo opens the sheet and sends nothing. Tests: `WordsReportTests` in
`AlfonsoTests/Secrets/ProviderConsentTests.swift`.

### Mentions

Typing `@` with no letter, digit or `_` just before it (`MentionQuery`, the rule
the desktop app and prefrontal use) opens the names to mention just above the bar
(`MentionSuggestionListView`, in `Alfonso/Mentions/`). The list stands in the
same stack as the command palette's `/` list, with the same card
(`CommandCardView`), hairlines and row layout. Only one of the two lists is open
at a time: names are offered only while the command overlay shows nothing and no
command holds the bar. The list's height comes from its rows before it draws, and
it scrolls past four and a half rows. The names narrow by prefix as you type,
ignoring case. In a chat each row is a Fonso's creature, its registry name and
the computer it runs on (`AgentCreatureDirectory.mentionTargets`, filled by the
home screen with each Fonso's computer name).

Picking a name replaces `@` and the typed letters with a chip and a space, with
the caret after them (`MentionDraft.insert`). The chip is one attachment character
(`MentionChipAttachment`) drawn as a capsule exactly one line tall: the small
creature and the name, tinted by the creature's hue. Being one character, a
single Backspace removes it whole and the caret can't land inside it. A chip
changes the field's height only as a word would, so the bar still grows through
`ComposerPagePlacement`. Closing the list without a pick leaves the typed text
as it was.

What is sent is plain text: each chip becomes `@NAME`, the registry name exactly
as the fleet lists it (`MentionDraft.plainText`). The saved draft holds the same
text, so a draft restored later shows its mentions as plain text. Quote parts
read chips the same way.

The room's bar uses the same list and chips. Its members come first ("Member of
this room"), then `@all` ("Everyone in this room"), then the fleet's other Fonsos,
greyed under "Not in this room" with "Not woken by this post" (see
[Rooms](rooms.md)). Ask answer and clarification fields and review note
editors use `MentionTextBoxView`, a UIKit view built around a `UITextView`.
The text view holds the chips as attachments while preserving the field's font,
placeholder and line limits. The same suggestion list opens above the
field. Tests: `AlfonsoTests/ChatA/MentionTests.swift`; renders:
`AlfonsoTests/ChatA/MentionRenderTests.swift`.
### Voice messages

Hold the creature button at the bar's left (the round button the thinking bubbles grow from) to record a message instead of typing it. There is no microphone in the field. The hold is recognised after a quarter of a second (`ScreenComposerContainer.voiceHoldDelay`), so a tap still reaches the button's own action or menu; the menu waits for the hold to fail. The rules of the hold live in `VoiceHoldMachine` (`Alfonso/Voice/VoiceHoldGesture.swift`):

- While held, the field becomes a recording strip (`VoiceComposerStrip`): a dot in the palette's brick red (`AgentPagePalette.UIColors.brick`, the overdue badges' colour), live level bars and a timer. The bars (`VoiceLevelBarsView`) are 3-point capsules 2 points apart in the secondary ink, one per reading of the recorder's average power ten times a second, the newest at the right. `VoiceRecorder.level(fromDecibels:)` draws -50 dB and quieter at the floor and -10 dB at full height, on a curve that spreads louder and softer syllables apart, so the bars rise and fall with the voice. The field stays where it is, invisible, so a keyboard that was up stays up and recording carries on. The button gives a haptic at the start and at the stop.
- Releasing on or near the button keeps the recording. Dragging the finger more than 44 points away from the button arms a cancel and the strip shows a trash glyph and "Release to cancel" in brick red; releasing there throws the recording away. Coming back disarms it.
- Holding to record closes the names to mention if the `@` list is open; they can open again once the field is back.
- A recording under half a second is dropped without a word. A recording stops by itself at ten minutes.
- When the system ends the hold (a phone call, for example) or the person leaves the page, the strip says "The recording stopped." with Use it, which turns it into text, and Discard. Nobody chose to throw it away, so it's kept, and no new recording starts until one of the two is tapped.
- If the microphone is refused, the hold shows "Microphone access is off for Alfonso. You can turn it on in Settings." with Settings and OK. The usage descriptions are in `project.yml` (`NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription`).

The recording is 16 kHz, 16-bit mono WAV (`audio/wav`), the format of colliculus's `phone-voice-message-v2` samples, and is kept under 25 MiB, the smallest engine input limit (`submit_input_too_large`).

**The word list.** When the chat opens, the phone asks colliculus for the Fonso's word list (`context.for_agent`, purpose `bias`) and keeps it by version (`VoiceWordListCache`): the next fetch names the version held and an `unchanged` reply keeps it. Recording never waits on it. The list also carries the Fonso's privacy setting for transcription (`remote_allowed` or `local_only`); with no list the phone treats it as `local_only`. Routing receives `requirements.bias: true` only when the pack has terms, never the terms themselves. The phone's caller-local offer always advertises `bias_limit: {unit: "phrases", max: 100}`, matching its heaviest-first, top-100 `contextualStrings`. A remote job receives every pack term with its original text, weight and order in `input.bias.terms`, with no input language; colliculus applies the pack's remote-bias privacy policy.

**Choosing the engine** (`VoiceTranscriber`). The phone asks routing (`route.select` on the `striatum` module, consumer `colliculus.voice_message`, kind `transcribe`) as a tracked call. A tracked call leaves a record on the computer of that one call and its answer. If the reply is lost on the way back, the phone reads that record instead of asking routing again, so a lost reply never turns into a second, different choice. It offers its own recognizer as a caller-local engine when the phone can recognize speech on the device. Caller-local engines have known zero cost, so the phone's recognizer wins whenever it meets the configured quality level. The request names the recording's format and duration, but no language: the phone knows the language it's set to, not the one that somebody speaks. The offer of its own recognizer names the languages that recognizer has.

- **On the phone**, when routing picks the phone's engine (`caller_local: true`), or when routing isn't exposed to this phone at all (the catalog has no such operation, or the call is refused `unknown_module`, `target_unavailable`, `unauthorized` or `forbidden`, as on the simulator or a computer without routing): `SFSpeechRecognizer` with `requiresOnDeviceRecognition` and the word list as `contextualStrings`. Any speculative upload is abandoned without a commit.
- **On the computer**, otherwise: `media.upload_begin`, framed `media.upload_append` pieces through the same raw-payload call path photo uploads use, `media.upload_commit`, `media.submit` with the routing decision, `media.status` every second until done, then `media.result`. Each piece is at most 2 MiB and at most the catalog's live `payload.max_bytes`, read again before every piece so a reconnect that changed it is honoured. A piece whose answer is lost is not re-sent blindly: `media.upload_status` says how much arrived. Uploads and submits are exactly-once on the computer, so a retry repeats the same upload id, offsets and `client_job_id`.
- When the Fonso's setting allows it, the upload starts while routing chooses; if the phone's engine is chosen, the upload is abandoned before it is committed.
- **Offline before submitting.** A call proved never sent, or a connection failure during selection or upload, falls back to the phone recognizer. Routing refusals still fail normally. Once `media.submit` has been attempted, a transport failure never starts a second transcription on the phone.
- **An expired decision.** A decision past its `expires_at_ms` is chosen again before submitting. If colliculus refuses the submit as `routing_refused` with `routing_code: unknown_decision` (routing's answer once a decision has expired), nothing was stored for that job, so the phone chooses again and submits the same `client_job_id` with the new decision, once.
- Cancel while a job runs sends `media.cancel`.

**Speech models on the person's computers.** Voice and Media lists a model that runs on its computer as an engine with `local: true`. A recording may go to such an engine whatever the Fonso's privacy setting says, because it stays on a device of the person. If the Fonso's computer says that computers come first (`privacy.transcribe.order: "local_first"` in the word list's reply) and its own routing chooses the phone, an online engine or nothing, the phone asks the other paired computers that are connected (`VoiceComputers`). They get no offer of the phone's recognizer, only an engine on that computer counts, and after three seconds nobody is waited for. When such an engine fails, for example with `language_not_supported`, the Fonso's computer chooses once more with that engine in `exclude`. If nothing else helps, the person reads the first reason ("Not turned into text: the speech model doesn't know Turkish."). An online engine that failed is never tried again without the person, because it can cost money. Tests: `AlfonsoTests/Calls/VoiceOtherComputerTests.swift`, against Voice and Media's `local-speech-v1` samples.

While it runs, the strip says "Turning it into text…" with a quiet Cancel, which throws the recording away. When the text is ready it goes into the field at the caret, keeping an existing draft with a space between (`VoiceDraftSpans.insertion`); nothing is sent until the person taps Send. A failure shows "Couldn't turn the recording into text." in secondary ink with Try again, a small filled capsule in the send button's ink, which reuses the kept recording, and a quiet Discard. A refused microphone shows its sentence the same way, with Settings filled and OK quiet. The sentence is chosen from the failure's code and routing reason (`VoiceFailureWording`), never from the server's message. Selection refusals keep the generic sentence, except `no_route` with reason `missing_capability`, which says "No transcription engine can handle this recording." The shared `no_available_model` reason and any unknown reason use the generic sentence. When the refusal or the failed job carries `detail.causes`, the strip keeps its sentence and the card above the message bar (`ComposerBannerView`) says the reason in the shared words, with what to do. It goes with the strip. A message that wasn't sent keeps its place on that card, and VoiceOver then reads the reason with the strip, as it does in forms, which have no such card.

**Asking for a model.** A recording and a call ask routing which model to use (`route.select`), and the model list which ones there are (`route.head_choices`). Right after a computer woke up, or while the vault that keeps its AI keys starts, routing answers `routing_not_ready` with the time to wait. The app asks again after that time, at most three times, before the person reads that it failed (`RoutingRetry`).

**The audio** (`VoiceRecordingStore`, Application Support, excluded from backup) is deleted once the message holding its text is accepted into the outbox, once that text leaves the field unsent (deleted by hand or the draft cleared), or 24 hours after it was recorded. The start time is part of the file name, so its age doesn't depend on file dates.

**The sent bubble.** The field follows which of its text came from recordings through every edit (`VoiceDraftSpans`). Positions count the field's own characters, where a mention chip is one, not the `@NAME` text the draft is saved and sent as; a picked chip replaces the typed `@` and letters outside the usual edit callback, so `pickMention` tells the spans of that edit itself. If some of it is still there when Send is tapped, the sent record says so (`SentMessage.fromRecording`, stored in `SentMessageStore`), and the turn the message becomes inherits it by its `clientMessageId`. Its bubble draws a small microphone mark, naming no engine or place. Like a messenger's time stamp, the mark sits at the end of the last line of text when it fits there, widening the bubble past a single line's words if needed, and takes a line of its own only when the last line is too full. If the person deleted all of the transcribed text before sending, there is no mark. `UserMessageBubbleView.spokenMarkPlacement` makes that choice for both the measurement (`height(for:width:spoken:)`) and the drawn layout, so the row is measured before insertion at the height it draws.

Samples: colliculus `phone-voice-message-v2` and striatum `route-select-media-v1.5` (plus the original `v1.4` pairs used by calls and locale/refusal checks), held in `AlfonsoTests/Fixtures` and pinned in `project.yml`. Tests: `VoiceSampleTests`, `VoiceTranscriberTests`, `VoiceMessageSessionTests` (with `VoiceHoldMachineTests`, `VoiceDraftSpansTests` and `VoiceRecordingStoreTests`) and `VoiceBubbleTests`, which writes light and dark renders to `/private/tmp/voice-renders`.

### The send button's place

The control in the send button's place follows one rule (`ComposerSlot.rule`), first match wins: with something to send, the send arrow; with the field empty and the reply stoppable, the hold-to-stop button; otherwise nothing, and the text takes the room. Whether the field is focused makes no difference. Tests: `ComposerSlotTests` and `ComposerSlotChatTests`.

## Checking a draft photo

Tap a photo in the composer's tray to open a full-screen local preview, with the same app-owned `TranscriptImageTransition` and interruptible drag dismissal as the sent-photo viewer, growing from and collapsing into its live tray thumbnail, pinch and double-tap zoom, and shaded glass Markup and Remove controls. Remove uses the tray's same UUID-based removal. Markup opens PaperKit's iOS 26 canvas with the `.version1` feature set minus loupes, PencilKit's system drawing/colour picker and PaperKit's system insertion menu. Add Sticker, Add Text and Add Shape are available. Add Loupe is deliberately excluded from both the canvas and insertion menu: on the supported iOS 26 runtime, PaperKit's public bitmap renderer drops loupes, so offering one would silently send a different photo from the edited preview. The app supplies only Cancel, Undo and a Done check; the system palette is not a reproduction of ChatGPT's toolbar (the public shape set has no heart). Cancel discards the working markup. Done composites the photo and markup at the oriented source image's pixel dimensions, then sends those local bytes through `AttachmentPreparer`, which can resize or re-encode them under the usual send limits. The tray and transcript thumbnail are regenerated from the edited image. `StagedComposerAttachment.sourceImageData` retains the source before send-size preparation; `isEdited` marks a committed edit so it must never resolve to an unedited Photos-library reference. None of previewing, editing or removing uploads anything. Edit and Resize are not offered: they need separate crop/rotation/filter and output-size workflows with the same commit/cancel and preparation rules. Tests: `ComposerPhotoPreviewTests` in `AlfonsoTests/ChatA/PhotoGridTests.swift`.

The markup editor keeps Cancel at the top left and Undo and the prominent Done check at the top right; only PencilKit's palette is interactive at the bottom. The insertion menu stays a compact popover on iPhone instead of adapting to a sheet. It points down at the palette's actual plus button, using the bar item when it shares the editor's window or the button's converted bounds when PencilKit hosts it in another window. A floating picker may return no obscured frame, so the app does not use that frame to position Done.

Opening and closing use the live thumbnail's aspect, corner radius and corner curve. The tray and grouped transcript thumbnails are centered aspect-fill crops; a lone transcript thumbnail keeps its image aspect (with aspect-fit padding for pixel-rounded sizing). The flying card's mask matches that crop or padding, rather than showing the whole portrait image at a square thumbnail's width. The shared collapse retains its small spring settle. Its completion reveals the transcript thumbnail and removes the viewer view before completing UIKit's transition; the composer tray already remains visible underneath.

## Sending

When a message goes, waits, goes again or stops is decided by rules that all Alfonso apps share, so that no app sends something twice that another one wouldn't. They are Rust crates in [alfonso-rules](https://github.com/cortexkit/alfonso-rules), and what they decide and why stands there:

- `chat-outbox`: each message and each room post, from the tap until its Fonso or room has it.
- `chat-files`: the photos and files that go with it, piece by piece.
- `chat-own`: the person's own messages in an open chat, compared with the chat's list.
- `outbox-words`: every sentence and button about them, in six languages.

`SendingRules` in `Packages/SignedKit` is their Swift side. The app adds no rule of its own. It carries out what they want and tells them what has happened:

| Part | What it does |
|---|---|
| `OutboxDriver` | The one outbox of the app. It passes on events and does what comes back, in its order: store, send, look for a Fonso, read a piece of a file, wake up again at a time. |
| `WrittenStore` | One SQLite file with all drafts, messages and their files. A message is stored in the same transaction that takes its words out of the draft, so they are always in one of the two and never in both. Nothing leaves before that. |
| `SendingCalls` | Sends one request to its computer, once, and says how it ended (`CallEnd`). |
| `SendingComputers` | Says which paired computers can be reached and what each can do. |
| `ChatOwnMessages` | Joins, for an open chat, what the outbox has, what the list says and how the messages looked when they were sent. |
| `OutboxFollower` | Keeps the look of a message once it has left, and tells the person when one has stopped (`StoppedMessageAlerts`). |
| `OutboxFromBefore` | Takes over the unsent messages and drafts of app builds up to 566, which kept them in other files. |

What to keep in mind when you change something there:

- **No answer is no refusal.** The connection alone knows whether a request ran. `CallEnd` passes its verdict on: answered, refused, surely not run, or unknown. When it's unknown, the rules send the same message again under the same `clientMessageId`, by which the computer recognises it. An error that is wrongly called "not run" can make a message arrive twice.
- **The tap comes first.** `SentMessage` draws the bubble and the field empties in the tap's own frame, before files are prepared or anything is stored. When storing fails, the words are back in the field.
- **Locked storage isn't empty storage.** iOS can start the app before the phone was unlocked for the first time, and then the file can't be read. The outbox starts only once it can, and until then takes no message.
- **A computer that is missing counts as removed only when the list of paired computers could be read** (`SendingComputers.follow`). What waits for a removed one stops, and its words can be edited.
- **A row says that a message waits only after a few seconds.** The rules count them, so a short interruption never shows.

What the person can do with a message (`SendProblemCard`, the menu of a held row) comes with it as buttons. **Edit** puts the words and files back into the field, before what stands there by then: an open field takes them itself (`UnsentDraftStore.open`), a closed one finds them in its draft.

**The computer's own reason.** A computer can say why it couldn't take a message, in typed `causes` ("The saved key for OpenAI no longer works"). The rules keep them with the message until the next answer, and `outbox-words` joins them to the sentence about what happens next, with a button when the app can open the right page. The app doesn't choose between the two sentences. A reason that the rules' words don't know stands below, small, as the computer wrote it. Tests: `AlfonsoTests/ChatB/ReasonOnChatTests.swift`.

`SentMessageStore` keeps how the newest 200 messages of a chat looked on this phone: small pictures, a library video, that the words were spoken. Losing it costs nothing but that look.

Every message to a Fonso has `mode: "steer"`, so it joins a working Fonso's turn at its next step, or starts the next turn if the Fonso is idle. The recorded requests in `AlfonsoTests/Fixtures/phone-reader-send-modes-v1` pin its shape.

The outbox sends to a Fonso, not to a chat: when the Fonso moves, a message that surely never left follows it. Home answers where a Fonso is from its fleet, as soon as this launch knows it (`HomeShellLiveHost.sendingPlace`), and looks again when a computer says that its Fonso isn't there.

Occipital can refuse to read or watch a chat with `session_unknown` and name the runner that has the chat now. Then the app looks the chat's route up in the directory at once, instead of waiting for the next minute's look. The saved conversation stays on the screen, and no watch is opened on the old route meanwhile.

A message that the chat's list doesn't have yet stands at the chat's end, above the working line, in the order in which the messages were written (`AlfonChatViewController.unsentRows`). That is where the computer puts it as well: a message without a place in the chat waits behind everything the Fonso has written, until the run takes it. The row keeps its id from the message field to its place in the chat, so nothing blinks when the list has the message.

In a chat read through Occipital, one sentence below the stored messages explains the latest reply's ending, even when no message was produced. State, reason and error class choose the sentence; provider error text is never displayed. Cancellations, runner restarts, step and context limits, and classified errors each say only what the computer reported. Unknown states still surface as "The reply ended before it finished." Completed, idle and plain active or paused replies stay quiet. Known waits explain context preparation, authentication or a runner restart without claiming the reply stopped. Authentication lines name the computer when known, otherwise "the computer"; provider reset times use the person's local time, with "tomorrow" or a date outside today. Every chat shows each reply's recorded error as described above; old incomplete replies without a recorded error retain the unfinished note.

CortexKit asks before each request to a model whether the person's spending limits still allow it. While there is no answer, a reply or a message that isn't on its way yet says what it waits for, and when none came in time, it says that the check failed (`SpendingCheck` in `Alfonso/Chat/SpendLimitWords.swift`). Neither is a reached limit. The wait lasts a minute at most, so the line names no time. Only a message whose reply never began offers Send again: one that is in the chat already has a reply that stopped.

An account-limited pause shows a quiet waiting line with the local resume time when known, without offering Stop.

An exhausted billing balance ends the reply with "No answer: the Fonso's account is out of credit."

Some calls are words for the person, and the list marks them (`ask: true`). A filed ask is a card (`TranscriptAskCard`). What the Fonso writes into the thread of an ask stays there: in the chat it's an ordinary call, and Conversation doesn't show it. A question can go to another Fonso instead of the person: the call's record names it (`recipientAgent`), and the card says who was asked, who answers and who answered. Nothing tells the phone when that Fonso answers, so each new card reads its open question once more.

Tool chips show `tool · key argument`, using the same leading argument as the tool details. Long arguments truncate on one line; chip measurement and drawing share the width limit. An `unanswered` call shows a neutral grey "didn't run" mark even when `isError` is true. VoiceOver explains a step limit for `not_executed`, or an unavailable tool for `denied`; unknown reasons say only "didn't run". An explicit `isError: true` without `unanswered` keeps the red error icon and ", failed" accessibility suffix. Recorded and synthetic samples in `AlfonsoTests/Fixtures/phone-reader-run-endings-v1/` cover every ending and the two unrun calls; `phone-reader-tool-error-v1/` keeps coverage of actual failed calls.

When a message stops for good while the person looks at something else, the phone shows one silent alert, "Your message to Mila couldn't be sent" (`StoppedMessageAlerts`). A message that only waits gets none, and neither does one that may have arrived. A chat has one alert, however many of its messages stop. A tap opens the chat at its end, and seeing the chat takes the alert away.

A message that has waited here for a while says so in `ageMs`, so that one from before a Fonso's Sleep doesn't end that Sleep; it goes out when the Fonso wakes. As long as a computer's programs don't do this themselves (`SendingSession.wakesSleeping`), the phone ends the Sleep before it sends (`AgentPageSource.wakeBeforeSending`), except for a waited message that is older than a Sleep whose beginning this phone has seen.

A reply that stopped between two steps with `lastRun.error.providerCode` `catalog_withdrawn` names the problem in its outcome line from `cause`. A missing cause means that CortexKit withdrew the list, `model_list_replaced` that the list changed during the reply, and an unknown one gets the general sentence.

Only a `store_busy` from the destination computer's Prefrontal module proves that the request committed no writes. The phone identifies the module from the call's route and reads the error code and `detail.retry_after_ms`, never the message. It clamps the hint to 1–30 seconds and never retries sooner than the operation's normal cadence; repeated busy replies double the wait up to 30 seconds (or the normal cadence if longer). Ask answers and dismissals, room actions and posts (including shares to rooms), notices, reviews, and ask-photo attachment staging keep their request identity when they retry. A submission stops after about a minute of waiting and returns the last refusal as not sent.

If an ask answer or dismissal loses its reply, a later `store_busy` from the original Prefrontal route counts as not sent. The person can submit again; the app does not silently replay a decision after its context may have changed. A `store_busy` from another or unknown module remains a refusal, as does `store_error`. Chat sends, shares to Fonsos, and chat uploads go to Occipital; consent card answers and permission revokes go to Cingulate, saved resets to Insula, and flow uninstalls to Basal. None of those paths retries on `store_busy`. For [approvals that go to the vault](asks-and-boards.md#consent-cards), `VaultAnswerStore` keeps the exact signed bytes so the shared rules can resolve a lost reply. That is not a retry of a `store_busy` refusal.

A marked message's row draws `SendProblemMarkButton` to the left of the bubble, outside the row's stack, so the row's measured height doesn't change. Tapping it opens `SendProblemCard` (`Alfonso/Chat/SendProblemCard.swift`) in a popover: a short title, a plain explanation, the actions, and the transport's own wording folded under Details. The popover has no arrow and keeps its bottom edge just above the mark as it grows (`SendProblemCardHost`): the mark sits near the screen's left edge, where an arrow met the card in its bottom-left corner and squared that corner. When a message waits for a program that its computer lacks or can't start, the open card follows that program (`MissingProgramWatch`) and offers **Install…** where the computer installs programs for a phone.

## Sharing from another app

The share sheet keeps its limit of four photos because its short connection has a fixed budget; it does not use the chat model's attachment allowance.

The share sheet reads the app's `Share/targets.json` and SubcFed dial directory. Only a live, confirmed `SessionRouteRegistry` binding publishes a runner route, including the module selected by `ModuleRoutedClient` and the target harness. Text shares follow that route. Shares to a Fonso without a confirmed route use the existing App Group handoff into the app's route-waiting outbox. Rooms keep their prefrontal calls and caller identity fields; routed enqueue calls are built exactly as the app builds them, including the `harness`, `sessionId`, `session` and `callerDirectory` parameters the connection adds to identify the app.

For a Fonso reachable directly through its runner, photos leave from the sheet through SubcFed's share-v2 upload ledger. Each photo has an ordered begin, raw chunks of at most 1 MiB (also bounded by the authenticated catalog's `upload.chunk` payload declaration), and finish. The final, visible enqueue uses the original share id as `clientMessageId` and the same `ShareUploadText.messageText` function as the app. The sheet reads one chunk at a time from `Share/Photos/`; once SubcFed records a member for dispatch, a retry replays its checksum-named payload file instead of rebuilding bytes.

The sheet waits about 20 seconds. What isn't finished by then stays in the App Group, and `ShareInboxImporter` hands it to the app's outbox on launch, on activation and on the inbox signal. Every share keeps the id it got in the sheet, so nothing of it arrives twice, and it leaves the App Group only once the outbox has stored it. The share ledger says which of them never left the phone: those go like any other message. One that may have arrived is handed over as such, with the very bytes that the sheet has sent, and the outbox finds out. An upload that the sheet has begun is abandoned first, which ends its retries for good. Fonsos without a proven route and relay-only computers hand photos to the outbox as well.

The sheet shows photo send progress, then its existing confirmation for 3.5 seconds once the final message is sent: its reply came back, or it was dispatched and may already be visible to the Fonso. A hand-off keeps the confirmation saying the app will send it when opened; a final refusal stays on the results page. The seven unchanged `share-v2-vectors-v1.1` files, published by the computer side of the share connection, are pinned by annotated tag object, producer commit and manifest digest, alongside the existing `phone-uploads-v1` samples.

## Attachments

Whether a session accepts files, and which types, comes with the chat's state as an `AttachmentCapability`. `AttachmentPreparer` (`Alfonso/Chat/AttachmentPreparer.swift`) shrinks images to at most 4096 px on the long edge before encoding, so phone screenshots pass through untouched. Every photo is drawn anew there, also a small one, so the place where it was taken and the time never leave the phone. The privacy policy relies on that. Videos and files are sent as they are.

Chat files use Occipital's upload lane, driven by the shared rules for files (`OutboxDriver`); no chat calls prefrontal's attachment staging operations. `AttachmentUploader` and `AttachmentStagingClient` remain for ask answers, not chats. `AttachmentTrayView` shows staged photos and file chips, with geometry measured by `ComposerMetrics` before insertion.

Photos opens `PhotoGridViewController` (`Alfonso/Chat/PhotoGridPicker.swift`), a card over the lower part of the screen showing the library in three columns through `PHCachingImageManager`. Each picture chosen gets a number badge in the order it was chosen, up to the number of attachments the message still has room for; Add stages the pictures with the images the cells already drew, so each thumbnail is in the composer on the first frame after the grid closes, and the full image is read and prepared afterwards. Access is asked for once, the first time; a refusal opens the system picker directly, as "All Photos" does. Limited access shows only the photos the reader shared, under a row with a Choose photos button that opens the system's sheet for changing that set (`PhotoGridViewController.onChoosePhotos`); the grid then reads the library again, and a chosen photo no longer shared stops being chosen. iOS's own prompt to share more photos, which otherwise came up the first time the grid opened after every launch, is turned off with `PHPhotoLibraryPreventAutomaticLimitedAccessAlert` in `project.yml`. A system-picker photo is drawn from `AttachmentPreparer.quickThumbnail`, read out of its file before preparation. The grid takes focus from the field and the screen while it is up, so nothing offers the bar over it. Every way out, including All Photos and the system picker it opens, ends in `restoreComposerFocusAfterAttachmentFlow()`: the screen takes focus first, which puts the bar back on screen, and then the field takes it for a caption. A field whose bar is offered by no responder is in no window and can't take focus, so without the first step the bar's space stayed blank after a photo was chosen from All Photos.

## Images in the transcript

Thumbnails come from Occipital's `session.media` by SHA-256 through the screen-scoped `TranscriptAttachmentThumbnailCache`. In-flight reads are deduplicated; coded refusals are remembered for the screen, while transient failures remain retryable.

A picture a Fonso sent is drawn from Occipital's small version of it, at most 1,024 pixels on the longer side and kept on disk with the other thumbnails, and its whole file is loaded only when the viewer opens it, when there is no small version, or when the file is under 150 KB (`TranscriptSpokenPictureCache`, `AlfonsoTests/ChatB/ChatSayPictureTests.swift`).

A photo this phone sent opens from a local original before asking the computer. For a photo chosen in the app's Photos grid, `SentPhotoStore` (`Alfonso/Chat/SentPhotoStore.swift`) keeps only its `PHAsset.localIdentifier` and modification date, not another full-size copy. `SentPhotoLibraryLoader` rechecks access and the asset version before and after requesting its current full bytes from Photos with network access enabled, including iCloud originals. Deleted, inaccessible or subsequently edited assets fall back to Occipital's chunked `session.media` full-image read. Other sources (such as paste or the system picker's opaque file provider) keep the prepared bytes, up to `AttachmentPreparer.maximumPixelEdge` (4096 px), in Application Support, excluded from backup. The 300 MiB cap bounds durable storage to roughly a hundred prepared photos; the oldest copies are evicted first, regardless of reads. Existing cache copies migrate to that directory. Registering a library reference removes any matching retained byte blob. The outbox still keeps the exact prepared payload until delivery so retries cannot send a different edited version; small transcript previews remain too.

Both kinds of original are found by the sent message and attachment position, and by the stored media digest. Registration finishes before dispatch can expose a landed message. A viewer opened on an optimistic row waits for preparation and registration instead of treating an unfinished write as a missing original. A row can use a 512 px thumbnail of a byte-backed copy, but never downloads an iCloud original just to draw a transcript row. Even before a served thumbnail arrives, a held preview retains the descriptor's stable original-image identity. If neither Photos, a retained copy nor the computer can provide an original, the viewer quietly says “Showing a preview. The full photo isn't available.” Coded full-image refusals remain remembered for the conversation screen; missing local originals do not bypass that refusal by repeatedly fetching.

The search in a chat (`ChatHistorySearch`) asks Magic Context with `context.search`. When a stored part of the chat is damaged, the answer is `complete: false` with a cause. Its sentence then stands below the results, or below "No results", since searching again finds no more.

Tapping an image opens `TranscriptImageViewerViewController` (`Alfonso/Chat/TranscriptImageViewer.swift`) immediately from the thumbnail, then upgrades in place. It supports pinch and double-tap zoom, with `magnificationFloor` (4×) guaranteeing zoom past native density. `ConversationNavigationChromeGeometry` lines its buttons up with the navigation bar underneath. A noninteractive, appearance-independent 140 pt top scrim fades from 40% black to clear behind the close and share buttons and fades with them; there are no bottom controls or bottom scrim. Share is dimmed while an original loads, then hands over its unchanged bytes; beside the notice that the full photo isn't available, it hands over the preview.

`TranscriptImageTransition` owns the rounded-card zoom rather than UIKit's stock zoom, whose modal completion can lag the visible landing and block early input. Opening position leads scale, without overshoot. A fitted-scale drag can grab the opening card at its current presentation position; a zoomed image keeps the drag for panning. Dragging down shrinks the whole page, crops its bottom toward the thumbnail aspect and exposes a constantly dimmed transcript with a soft card shadow. A short or cancelled drag springs back without revealing the hidden transcript thumbnail. A committed release fades chrome and black surround, then springs into the live thumbnail while lifting the dim. The animator restores `hiddenImageIdentity` before completing/removing the flying image, so the landing frame already contains the thumbnail. `TranscriptImageSelection.sourceView` resolves the identity after layout when closing starts; moved thumbnails stay the target without scrolling the transcript back. An off-screen thumbnail produces a fade in place. Rebuilt rows inherit the hidden identity throughout. Tests: `AlfonsoTests/ChatB/TranscriptImageViewerTests.swift`, `SentPhotoStoreTests.swift`, and `PhotoGridTests.swift`.

## When the Fonso takes no messages

`fleet.status` and `agent.details` have a `status` when a Fonso's chat hasn't started, or when the Fonso takes no messages: after a restore, or after another computer took the place of its own. Both use the same form, and some of their codes are the same. So the app tells them apart by the cause: `fonso_admission_wait` means that the Fonso takes no messages (`AgentChatStartStatus.admissionReason`).

- `ChatStartWords` makes the sentence, the help and the button of either from the shared words, for the reason in the cause. The folder that isn't approved leads to the folder approvals of the Fonso's computer, and the computer that was replaced to the list of computers. Of a reason that the shared words don't know only the state is said, as Home says it, without a button. The computer's own `text`, which is English, is never shown for any of them.
- In a chat it's a card below the last message, above the composer (`ChatApprovalSection`). An empty chat has the card, too, in the place of the words that it's empty. A Fonso without a chat has the words in the middle of its page (`ChatStartNoticeView`).
- Under the Fonso's name, Home says "Can't take messages yet" while the computer goes on by itself or waits for the person (`waiting`), and "Can't take messages" when nothing comes by itself (`failed`).

Tests: `AlfonsoTests/HomeB/ChatTakesNoMessagesTests.swift`, and `AlfonsoTests/HomeA/FleetStatusTests.swift` for the computer's recordings.

## Stopping a reply

For a chat read through Occipital, the phone reads `session.details.sender.interrupt`
when the chat opens and again when a new turn becomes active. Only that grant
plus an active run, or one in a pause the phone knows, offers Stop. With an
empty message field and no staged attachments, the existing send control shows
a filled square labelled “Stop”. Typing restores Send so a message can steer the
running turn. Both controls use the same `ComposerMetrics` geometry.
A paused run keeps the model and account it began with, and the chat takes no other
work meanwhile. So a run paused for a held tool call, a restart, a sign-in, a spending
limit or an account's limit can be stopped like an active one (`SessionStop.stoppablePauses`);
a pause for a reason that the phone doesn't know keeps Stop hidden.

Hold Stop for 1.5 seconds (`HoldToConfirm.stopDuration`, the desktop's Stop
hold too) to fill the ring around its circle. Touch-down gives
light haptic feedback; releasing or moving off the button before recognition
cancels without sending. Recognition gives firm feedback and calls
`session.stop` on `occipital`
with only `session`, `harness`, the named `runId`, and one `clientRequestId`.
The duration, allowed movement and haptics share the Quotas saved-reset rules in
`HoldToConfirm`; UIKit owns the composer's recognition timing. A quick tap shows
“Hold to stop” for about 1.5 seconds in the existing quiet notice pill.
VoiceOver's “Stop the reply” action asks for confirmation with Stop and Cancel,
and cannot confirm a different run if the active run changes while the alert is open.
The control spins and rejects another stop while awaiting the answer. A lost
answer gets at most two retries with that same id. `stopped` and `not_active`
leave outcome rendering to the normal transcript reads, but hide Stop for that
run id until a read identifies another run or ends the run. A structured
`unsupported` or `enqueue_not_authorized` refusal hides Stop until the next
details read and shows “This Fonso can't be stopped from the phone.” in the
banner's quiet secondary text rather than the orange used for send problems. A
`not_found` refusal with a runner hint forces the usual route lookup, never a
blind retry against another runner.

## Commands

A module can declare commands a person runs on a chat's session without asking
the Fonso, such as Magic Context's “Flush context” and “Context status”
(user-commands/v1 in commons, `crates/cortexkit-role-user-commands/CONTRACT.md`).
Occipital relays them. The chat's `session.details` request adds
`commandSubject: true`, and the reply's `subject` (`{runner, harness, session}`)
names the session for every command request, as `{kind: "session", session:
<subject>}`. The phone never builds that triple itself. A chat whose details
carry no subject shows no
commands; neither does an empty `commands.list`.

`commands.list`, `commands.preview` and `commands.run` go to `occipital`
(`ModuleRoutedClient.commandOperations`) with exactly their contract members:
they are identity-free, since Occipital refuses unknown fields, and their
replies stay verbatim so each fact reaches the shared fact library
(`FactFormatting`) as the module sent it.

Typing `/` as the first character of an empty field lists the commands just
above the bar (`CommandPalette`, `CommandOverlayView`), filtered as the
person types. Picking one puts a chip in the bar, and Send becomes “Run” with the
command's title; a backspace or the chip's × makes it a message bar again. Typed
text never becomes a command: `/foo` with nothing picked is an ordinary message.
The phone offers only commands it can send without arguments (none, or a
default for each).

While a command is picked, a card above the bar shows its preview: the effect
line, every fact, the figure as “61% (was 78%)”, and the table behind
“Show details”. A preview that isn't available gets the app's sentence for its
reason, never the raw code, and Run is disabled. The preview is asked again on
a transcript or live-text notice, at most twice a second, only while the card
shows and the app is in front; the preview already drawn stays until the next
one arrives. Each card state has a fixed height (`CommandOverlayLayout`).

AFT's “AFT status” is a read-only answer: all five facts, including running
shells, and the expanded index table use the shared fact wording. If AFT has no
record of the chat, the card says “AFT isn't working in this chat yet.” Magic
Context's “Summarize history” uses its default of keeping the newest 20 messages
raw and requires holding Run. Its full effect sentence wraps. Card
content is measured before drawing and scrolls above 406 points rather than
growing past the message bar.

Confirmation follows the strictest effect (`CommandConfirmation`): `read`, no
`run`, or any effect the app doesn't know offers no Run (the preview is the
answer); `reversible` is a tap; `context_change`, `narrow`, `ends` and
`writes_files` take the hold (`HoldToConfirm`, a second and a half); `spend` and `destroys`
take the hold and then Face ID; `widen` takes Face ID.

Each press makes one `request_id` and sends the shown preview's `version`
(`CommandRunner`). A lost reply is read back from the connection's record; a
run the connection can't settle, `unavailable`, `command_unavailable` and
`command_outcome_unknown` are repeated quietly a few times with backoff, always
under the same id. A run that stays unavailable says “Couldn't reach Magic
Context on home-mac. Try again.”; a run this phone isn't granted gets its own
sentence. `preview_stale` voids the press: the fresh preview replaces the old
one and the person presses again. A run that hasn't answered after two seconds
shows “Waiting for approval”, since a module may hold the call for up to five
minutes. The answer turns the card into a result card with the outcome's
sentence, its facts, an Open button for an ask or an artifact, and a dismiss ×.
A run adds nothing to the transcript. Tests: `UserCommandWireTests`,
`UserCommandRunTests`, `CommandPaletteRenderTests`; samples in
`AlfonsoTests/Fixtures/phone-commands-v4` (Occipital's recorded replies, pinned to its tag) and `AlfonsoTests/Fixtures/user-commands-v1`
(the contract's own samples, pinned to commons' `user-commands-v1`).
The recordings cover a flush confirmed while the Fonso was working (its preview
version follows the confirmed edits, not token estimates), the OpenCode 2 and Broca Fonsos'
command lists and AFT status replies, the wrapup preview, and the `not_bound` and `not_managed` refusals.

## Notices on tool calls

A notice that rode a tool result is an entry of the list. It stands behind the last call of its step and names the call it came with (`ChatListEntry.rodeCall`), which can be another one when several calls ran at once. At levels that show the work, `ChatListRows` puts it on that call.

A chip gains `· 1 notice` or `· 2 notices` on its existing line. Its original footprint remains fixed; the argument truncates to make room for the count, so a late delivery never changes the row breaks or the row's promised height. VoiceOver includes the count. Tapping the call opens the existing details sheet, whose Notices section shows senders and selectable plain text in delivery order, without Markdown or detected links. Known senders are Magic Context, Prefrontal and Occipital; unknown module ids stay as sent.

The byte-for-byte `phone-reader-notices-v1` samples are pinned in `project.yml` and CI. `SessionNoticesTests` replays their decoders, compares the new requests with the production wire bytes, exercises watch rereads and row-height preservation, and exports light/dark chip and sheet renders under `MOCK_RENDER_DIR/notice-renders/` when requested; see [Testing](testing.md) for the command.
