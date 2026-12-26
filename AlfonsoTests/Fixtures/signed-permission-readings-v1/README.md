# What a phone reads on every recorded permission card

`readings.json` says for each recorded permission card whether a person can allow it on a phone, what the phone shows of it, the bytes it signs and the answer it sends. Both phones read these cards with the library `phone-signed`, and each tests its own copy of the library against this table.

The samples themselves aren't changed for it. They lie in the other folders of this directory.

## Form

- `samples`: the SHA-256 of each sample file that the table was made from. With another file the table says nothing.
- `cards`: one reading for each card, by the card's name.

A card has one of two names:

- `folder/file.json#/member/0/member`: a served card, at the first place where it stands. Files are taken in the order of their paths and members in the order of their names. A card that stands somewhere once more has no second entry.
- `folder/valid.json <case> <mode>`: a payload from an owner's list, with the card that the owner draws of it in that mode. `valid.json` has only the payload, a few facts of the record and the drawn card, so the test puts them into the frame of a served card. That frame is `SignedSample.permissionCard` in `SignedReadings.swift`.

A reading has:

| Member | Meaning |
| --- | --- |
| `can_be_allowed` | Whether the library offers a yes. If not, the reading has nothing else. |
| `now_ms` | The moment for which the answers were made: a minute before the first thing on the card ends, or when the card was made if that's later. |
| `signs_a_list` | One signature over a list of several records. |
| `permissions` | The facts, in the card's order. A member without a value is `null`. A name that no computer has given is `null` with an empty `name_source`. `goes_to` is where a secret may be sent, each place as one text with its port. An ability is its kind (`group` or `action`), effect, id, digest and label. |
| `choices` | Each yes with its `id`, the text it `signs`, and the `answer` without `clientFeatures`, which are the app's. |

The key is P-256 with the private key `07` repeated 32 times. An ECDSA signature is another one each time, so an answer has `<signature>` in its place. A test signs the text and checks the signature.

A card with a choice of how long has one permission with several `records`, one for each length and for the workers. Exactly one record is signed, or the vault's statement for "Once" and "For a day".

## Where it comes from

The iPhone app had a reader of its own, in Swift. Before it was removed, the app at commit `de11b767a3` and the library (alfonso-android `c30b8e76`) read all 167 cards.

- 151 were equal in every member: 118 that can be allowed and 33 that can't.
- 16 are cards with a choice of how long, all from `grant-card-alternatives-v1`. The Swift reader had no page for them and could only decline them. The library reads them, and the table has its result.

There's no other difference. Two earlier ones had been repaired in the library before the table was made: a name that holds the start of another computer's id now needs its own id beside it, and a permission from a service that may not ask for one can't be allowed.

Five cards came later, those of `secret-rule-port-v1`. The library reads a place with a port since alfonso-android `663112c4`; before that it refused the whole card. `hosts` in `goes_to` are the library's own texts, such as `[2001:db8::1]:8443/v1`. For a place without a port that's the host and the path, as before.

With the tag `grant-card-batch-v2.3` came the seven cards of `plugins.json` and `rsa-answer.json`, and the one of `both-forms.json` went. No other reading changed.

Since alfonso-android `96308113` a computer needs its short id beside its name (`needs_id`) whenever the phone hasn't told the library that it's paired with it. The table is made without such names, so that's every computer. All else in it stayed as it was: whether a card can be allowed, its facts, the signed texts and the answers.

## Another version

If a sample changes or a new one is added, `SignedKitParityTests` fails. A run of it with `TEST_RUNNER_MOCK_RENDER_DIR` set writes the whole table as the library reads the samples now, to `signed-readings/readings.json` in that folder. Put it into the table only after you know why it's different.
