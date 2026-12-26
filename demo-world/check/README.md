# Does a player play right?

This folder is for whoever writes a player for the format in `../README.md`, in any language. It has a small invented world, one computer called Barn, and `expected.json`: what the app asks for, and what must come back. No app carries this folder.

## How to run it

1. Load `index.json` with a clock that says `now` of `expected.json` is the present moment, in Unix milliseconds. That's the start of the world, and all `at` count from there in milliseconds.
2. Go through `plays` in their order. Set the clock to `at`, then make the call or open the watch. Two plays with the same `at` come one after the other.
3. After the last play, let the time go on by a minute. Then compare what each watch has got.

| Member of a play | Meaning |
|---|---|
| `at` | The moment, in milliseconds from the start. |
| `call`, `params` | Make this call with these parameters. |
| `watch`, `params` | Open a watch, and keep it open to the end. |
| `gives` | For a call the body that comes back. For a watch the list of all its notices, in their order, from the first to the last. |
| `fails` | In the place of `gives`: `"not offered"` or `"not ready"`. |

`gives` is the body as it comes over the wire, before the app unwraps `result` or changes the names of members. Compare it as JSON: the order of members and the spaces don't matter, but `1` and `true` are different, and nothing may be missing or too much.

A play has only what's needed. A real app sends more parameters, and they change nothing.

## What it shows

| Plays | What a player gets wrong if they fail |
|---|---|
| both `session.transcript_page oak` at 0 | It must answer in full, with a `claim` and without one. |
| `fleet.status` at 0 | Moments in an object, in objects of a list and in a list directly; how a text is written after moving; a number (`budget`) and texts that only look like moments; texts that only look like marks. |
| `agent.where_many` | A list names one thing only if it has one entry. |
| `session.enqueue_user_message oak` at 1000 and 2000 | Quotation marks, an emoji and a backslash; words that look like a mark; `nth`. |
| the pages of the oak at 6199, 6200, 7199, 7300 | The second `then` waits for the first, which stands in another line. The second answer has the moment 7200, whenever somebody looks. |
| the page of the oak at 8000 | The line without `nth` counts for all later calls. A parameter that isn't there is null. |
| `ask.keep_for_later` at 9000 | A line whose `when` doesn't fit, and `answers` has the word; `@id` as a parameter. |
| `ask.get` and `ask.keep_for_later` at 9500 | Facts and stand-ins, for a reply too. |
| the watches | The first notice, and all later ones in their order. |

## Changing it

`../make-check.py` writes everything but this page. The world and the expected values stand there apart from each other. The expected ones are written by hand from the format's page: never copy them from what a player says.
