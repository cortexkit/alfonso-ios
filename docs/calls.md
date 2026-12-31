# Live calls

On a physical iPhone, a call button stands beside the Fonso’s name on its
details, board and chat pages if the Fonso’s computer offers `realtime.token`
and the Fonso writes with the `say` tool. The computer says both only after the
chat has opened. Until then the button goes by its last answer
(`CallableFonsos`), and a tap waits for the new one before the call begins.
`CallAvailability.productionEnabled` is the
single emergency-off switch and is enabled. Setting it to false hides all call
buttons; enabling it still requires the normal device and capability checks.
Simulator builds never offer the button or request a lease.

The sound of a call goes straight from the phone to the provider of the voice,
not through a computer. So the person agrees to each provider once, by its name.
Which one it is gets set on the computer, so the phone asks there
(`CallSelection.preview`) before its first call, and before iOS asks for the
microphone. `ProviderConsent` (`Alfonso/Consent/`) keeps the yes. The voice can
be changed later. Therefore `CallSession` looks at the provider of every call
once more, before it asks the computer for a `realtime.token`: without a yes to
that one the call ends, and the phone asks (`selectionToAskFor`). The question
names everything that a call shares. When it comes to name more than before, its
number (`Question.text`) goes up, and everybody is asked again.

`CallCoordinator` retains the full-screen `CallScreen` and `CallSession` across
backgrounding. CallKit owns outgoing-call activation and interruption. WebRTC
uses manual audio: CallKit activation alone does not enable it; the computer
must also confirm the call. Returning to the foreground re-presents the call
screen if needed. The speaker control changes the audio route; mute goes
through CallKit and disables the microphone track.

`CallSession` grants prefrontal's `head_reader.grant` voice-front lease with the new
call ID before selecting an engine or minting a token. It renews the same lease
every 60 seconds, including while starting. The grant lasts 120 seconds.
After a lost or failed renewal it retries every 10 seconds. A separate deadline
closes audio 110 seconds after the last successful grant, even when a renewal
has not returned. A definite refusal ends the call immediately.
Selection uses `route.select`, consumer `colliculus.voice_front_token`, kind
`realtime` and privacy `remote_allowed`.

Routing's answer decides which kind of call starts. `GeminiRouteReader` takes
three models, by their exact names, on their exact provider and module:

- `gemini-live-1` and `gemini-live-duplex-1` from `google` speak the
  `gemini_live` protocol and run in `GeminiCallCompanion`.
- `gpt-live-1.2` from `openai-platform` speaks the `openai_live` protocol and
  runs in `GPTLiveCallCompanion`.

Every other route, an ordinary OpenAI realtime model included, ends the call as
unsupported (`CallSelectionError.unsupported`) before a token is asked for.

The token request also says in which language the voice begins (`languages`,
`RealtimeWire.saying`): the first one that the phone is set to, without its
region, and nothing more about the person's settings. It goes only to a computer
whose Voice and Media provides `realtime-languages/v1`, because an earlier one
refuses the member. The voice follows the person into any other language.

`realtime.token` is a query whose reply is not recorded in the computer's
mutation ledger, keeping the call's pass out of durable storage. Both companions
wait for the computer's catalog to offer the call's operations before they send
it. The answer must name the protocol and the model that were asked for.

A Gemini call gets a pass and an HTTPS `connect_url`, posts its WebRTC offer
there once, and reports the opened interaction with one `realtime.call_started`.
A later token query with the same decision and model renews the pass. Google's
function calls go to the computer as `realtime.tool_call`, and each result goes
back to Google unchanged. Google sometimes puts `thinker:` in front of a
function's name and closes a call whose result repeats it, so the phone takes
that prefix off when it reads the event. A tool call whose reply was lost is
asked again under the same `tool_call_id`: the computer runs an id once and
repeats its answer. Google's usage is passed on in the call's reports exactly as
it came.

The two Gemini models differ in how the agent's answers arrive. On Live 1 the
computer's watch sends a `say` event and the phone adds its text to the call. On
Duplex no `say` comes: the voice asks for the answers itself with the
`check_replies` tool, which the phone forwards like any other. When that fails or
takes longer than 15 seconds, the phone tells the voice to check again in a
moment, so it doesn't take the tool for gone. The computer gives an answer out
only once, so the phone goes on asking for the old id's result, also after the 15
seconds and on the next connection. What comes then goes unchanged to the voice's
next `check_replies`, which isn't sent to the computer; an error ends it without a
word. Nothing in the phone waits for a `say`.

A GPT-Live call sends its WebRTC offer inside `realtime.token`; the computer
takes it to the vendor and has attached the session by the time it answers, so
there is no key on the phone and no `realtime.call_started`.

Passes and offers live in memory only. The ephemeral URL session does not cache
or store credentials, and no pass is written to storage, the ledger, the watch
or logs.

Each companion ends its call with `realtime.call_ended`; a Gemini call's last
unacknowledged reports travel with it. If audio never started, the phone also
surrenders the lease after pending grants finish. Otherwise colliculus owns
lease end, after delivering the transcript. A retry waits for the old attempt's
cleanup so a phone's lease-end request cannot surrender the next call's lease:
prefrontal treats the phone as the operator and ends its current lease even if
the request names an older call ID.

The watch carries only typed call events. Known tools update the status; an
unknown tool changes nothing. Captions come from the vendor's own events. A
watch that fails to open or closes unexpectedly does not close audio: it reopens
after 1, 2 and 5 seconds, then every 10 seconds, preserving its last status. A
typed call-ended event, hang-up, the lease deadline or refusal, 60 seconds
without audio activity, or 60 minutes total end the call. The transcript
message's chat card is intentionally not implemented.

The computer can say why it refused a start or ended a running call: `causes` in
the refusal's detail, and beside `failure` in the call-ended event. The screen
shows them below "Couldn't start the call" or "Call ended", in the words of the
shared rules (`CallScreenState.shownTrouble`). They never decide what the app
does. An ended call's screen closes after two seconds, but with a reason on it
it stays until the person closes it (`closesByItself`).

Denied microphone permission shows the microphone notice and Close,
without Try again. No lease, selection or token request is sent.

Samples are pinned in `project.yml` and CI: colliculus
`phone-gemini-live-v1.4`, `phone-gpt-live-v1`, `phone-voice-front-v1` and
`phone-dictation-v1.1`, and prefrontal `head-reader-vectors-v3`.
`GeminiCallWireTests` and `GPTLiveCallWireTests` replay their own sets, and
`GeminiDuplexCallTests` runs the recorded Duplex exchanges through a whole call.
`CallSampleTests` replays every held voice-front and lease exchange through
production decoders, plus striatum's `route-select-media-v1.4` voice-front
selection. The voice-front and dictation sets were recorded for the
`openai_realtime` protocol, which this phone doesn't speak: their keys must be
refused, while their refusals, watch events and endings have the shapes every
call gets.
The routing fixture directory is named `route-select-media-v1.3`;
the project pin identifies its producer tag and commit.
`CallSessionTests` exercises the lease, the route and the screen's state with
stand-ins. `CallScreenTests`
writes light and dark appearances of the
five screen states under `MOCK_RENDER_DIR/calls/` when requested; see [Testing](testing.md) for the command.

Simulator checks cannot verify a real vendor connection, microphone capture,
CallKit lock-screen and Dynamic Island behaviour, background audio, AirPods
routing or end-to-end transcript delivery. Those require a real iPhone call
after the rollout switch is enabled.
