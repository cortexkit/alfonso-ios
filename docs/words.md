# Words the app shows

Each migrated area owns a string catalog. For example, put new Asks copy in
`Alfonso/Asks/Asks.xcstrings` and use `String(localized: .Asks.askOpening)` in
Swift. Leave computer-supplied text, wire values, accessibility identifiers,
symbol names, logs and untranslated product names where they are. Accessibility
**labels** are copy; accessibility **identifiers** are not.

## Adding a sentence

- Reuse an Android key when `alfonso-android/words/from-the-iphone.json` has the
  same English in the same role (`same: true`). Otherwise choose a short snake
  case key that names the job. A button and a state can both say “Open”; they
  need separate keys because another language may use different words for each.
- Enter English explicitly (`localizations.en`) and mark the entry manual
  (`extractionState: "manual"`). Add a translator comment for the context and
  the role of each input. A place such as `%(computer)@` takes a `String`, and
  `%(count)lld` takes an `Int`. Choose names a translator can understand. The
  catalog generates the typed Swift symbol and its argument labels. Name each
  place once: a name that comes twice in a sentence is `computer` and `again`.
  For example: “VoiceOver label for the row that retries a failed download; title: a file name, such as Plan.pdf.”
- For a count, use English `variations.plural` entries for `one` and `other`.
  If the number isn't printed at all, use a named plural substitution instead:
  see `photos_left_behind` for `%#@count@` with a `count` substitution and the
  two plural forms. Names may stand beside such a count: the substitution's
  `argNum` is then one more than the number of names, and its two forms have no
  places. See `perm_sign_confirm_reason`.
- An integer place prints separators: 1234 becomes “1,234”. Where a screen
  shows the bare digits and the number can pass 999, make it a text place and
  pass `String(total)`. Keep preformatted dates, times and lists intact when moving
  an existing screen; don't switch formatters as part of moving the words.

## Times, days and amounts

`SentenceValues` (`Alfonso/Shared/SentenceValues.swift`) writes every time and day that a page shows: `time` reads like the clock at the
top of the iPhone, “13:33” or “1:33 PM”, `day` is in the app's language, and `dayAndTime` joins both as that language does. A sentence has
the places `time` and `day` for them, never a time written out. Don't use `dateFormat`, and not `time: .shortened` either: it writes
“1:05” where the iPhone's clock says “01:05”. A template such as `EEEjmm` is fine. `FixedTimePatternScanTests` fails on a new pattern and lists the exceptions, such as logs and durations.

`dollars` writes “$5.00” with a plain “$” in every language. `numbers` is the locale for another number in a sentence.

## Names and stand-ins

Never interpolate text like “the computer” into a place meant for a name. The
translator needs the entire sentence to give the stand-in the right grammar.
Separate sentences, text after a colon, and metadata separated by middle dots
can stand on their own.

- For one optional name and one fallback, give the named form a sister with a
  `__` suffix. `cant_reach` takes `%(computer)@`; `cant_reach__the_computer`
  has no place. Run `python3 scripts/words.py sisters`. The generated
  `cantReach(computer: String?)` overload selects the fallback for `nil`.
- If a place has more than two forms, keep a value that describes the recipient
  rather than holding a prewritten phrase. `AskClarificationRecipient` lets the
  parking copy choose between the named Fonso, `park_explained__worker_of`
  (a named Fonso's worker), `park_explained__the_worker`, and
  `park_explained__the_fonso`. A Swift `switch` selects the whole entry.
- If two places are independently optional, select each meaningful combination
  in Swift. The four `hire_persona_new` forms switch on `(head, workspace)`,
  with `__a_fonso__its_workspace` for neither name. Order suffixes by place
  order, and describe each missing name in the translator comment. Where a
  name needs styling, carry its mark in the place value; the code rendering
  `AgentNameLine` removes that mark and styles the name at the resulting offset.
- `SentenceAround` cuts a sentence at the place of one value and gives the text
  on both sides, for a value that a page draws in letters of its own, such as a
  command. Don't write the text before and after it as two entries.

## The lowest part of the app

The app will be cut into parts. The lowest part of the app, whose files import no
page, has one catalog, `Alfonso/Shared/Shared.xcstrings`, for all its files in
every folder. Only those files may name `.Shared.…`: a page takes such a word from
what the lowest part declares, as `PaperPageTopBar.backLabel`, or has an entry of
its own. Words that a page can hand in stay out of it: types and wire code of the
lowest part hold no sentences, and an extension in a wording file beside the page
has them, as in `Alfonso/Push/PushWording.swift`.

A file that an extension compiles, too, needs its catalog in that target. Add both
to the target's `sources` in `project.yml`. Without the catalog the target doesn't
compile, because Xcode makes the symbols for each target that lists the catalog, and
they read the bundle of the process they run in. The share sheet has a catalog of its
own, `AlfonsoShare/AlfonsoShare.xcstrings`, and the app lists it, too, because the
tests run the sheet's pages inside the app.

## Texts that iOS shows itself

iOS shows the reasons for a permission (`NS…UsageDescription`) and the app's name
(`CFBundleDisplayName`) itself. Their English stands in `project.yml`, where Apple's
review reads it, and once more in a catalog of the target, where the translations go:
`Alfonso/Resources/InfoPlist.xcstrings` and `AlfonsoShare/InfoPlist.xcstrings`. Its
keys are those of the Info.plist. If you change such a text or add one, change both
places. `check` finds a missing entry and different English. The notification
extension's name appears on no page, so that target has no such catalog.

## Moving an area

```sh
python3 scripts/words.py propose Alfonso/Asks --android ../alfonso-android/words/from-the-iphone.json > proposals.json
python3 scripts/words.py apply Alfonso/Asks proposals.json
python3 scripts/words.py sisters
python3 scripts/words.py check <base-commit>
```

Review the proposal before applying it. Set `apply` to `true` for the entries
to move, choose the key and translator comment, and set each `places` item's
`name` and `format` (`@` or `lld`). The script skips stale or ambiguous source
locations and complex interpolations; finish those by hand. If `apply` reports
skips, regenerate the proposal before using it again because line numbers can
change. Regenerate the project with `xcodegen generate` if you added a catalog
or a generated sister file. Every target that uses its symbols must also
include that catalog and enable symbol generation.

`scripts/prepush.sh --fast` checks catalog keys, generated sisters, and copy
left in Swift. Add exact entries to `scripts/words-kept.json` only for text that
belongs in Swift, and give the reason and occurrence count. A file named
`….generated.swift` can have one entry without a `literal` for all of it.

`check` reads every folder of the app and of both extensions. In a folder without a
catalog, such as `Alfonso/Fed`, each literal that looks like copy needs its entry in
`words-kept.json`, and the script names the folder if one is missing. A sentence that
left such a folder must stand in one of the other catalogs. `unchecked` in the same
file lists the folders that the check leaves out for now; it prints them each time.

To verify a hand rewrite against a base commit, add a `composed` record in the same
file. Its `file` and `literal` identify the exact old Swift spelling. Its `forms` map
lists the new catalog keys and, for each key, what replaced the old interpolations in
order. The `#one` and `#other` suffixes name plural forms in that record, not catalog
keys. Set `fragment` to `true` when an old literal was only part of the new sentence.
Set `prefix` or `suffix` to a separator that Swift still adds before or after the
sentence, such as a space or a line break. If Swift joins several values into one place,
`fills` maps that place to the joined text. Words that an old literal had written out
where the entry has a place go into `filled`, as in `{"count": "1"}`. If Swift joins two
sentences with a space, name both keys in one form, as in `perm_revoke_on
perm_will_ask_again`. Compare all hand-written branches against their old output, and
keep the screen tests' English expectations unchanged.

## Other languages

Turkish is in the catalogs. German, Spanish, French and Simplified Chinese follow. Somebody who speaks a language reads at least the sentences
that protect a person (approvals, signing in, deleting an account) before it comes into the catalogs, because iOS offers every language that a
catalog has.

- `scripts/translations.py export <folder>` writes the English of each catalog for translators, with the comments as notes. A place is written
  `{computer}` there, and a sentence whose number isn't shown has a whole sentence for each form.
- `scripts/translations.py import <folder> <language>` takes the translations back. It takes only those whose English is still the same, says
  how many are missing, and removes the ones that are gone. A missing one shows in English.
- The folder is shared with the Android app, which has many of the same sentences under the same keys. They're translated once.
- The folder's `check.py` says whether a translation keeps its values, has all forms of the language and uses the words that are always the same.
