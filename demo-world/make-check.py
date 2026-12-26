#!/usr/bin/env python3
"""Writes demo-world/check: a small world, and what a player must make of it.

The world and the expected values are written down apart from each other. What is expected isn't worked
out from the world and never copied from a player: whoever changes one of them has to change the other by hand.
"""

import json
import pathlib
import shutil

CHECK = pathlib.Path(__file__).parent / "check"

# The story begins on 15 January 2027 at 08:00:00 UTC. It's played on 16 January at 11:46:40.500, so each
# moment moves by 27 hours, 46 minutes, 40 seconds and a half.
STARTS_AT = 1_800_000_000_000
NOW = 1_800_100_000_500

OAK = "session.enqueue_user_message oak"
OAK_PAGE = "session.transcript_page oak"
OAK_CHANGES = "session.transcript_watch oak"
OAK_LIVE = "session.display_watch oak"

FILES = {
    # The chat with the oak. Its list has two messages at the start.
    "oak/hello.json": {"messageId": "m-hello", "ordinal": "@n", "createdAtMs": STARTS_AT - 60_000, "text": "Good morning!"},
    "oak/ready.json": {"messageId": "@id", "ordinal": "@n", "createdAtMs": "@now", "text": "I'm ready.", "tag": "@id"},
    "oak/you.json": {"messageId": "@id", "ordinal": "@n", "createdAtMs": "@now", "text": "@text",
                     "clientMessageId": "@clientMessageId", "where": "@extra.place"},
    "oak/first-answer.json": {"messageId": "@id", "ordinal": "@n", "createdAtMs": "@now", "text": "The hay is dry.",
                              "answers": "@clientMessageId", "changes": "@count"},
    "oak/second-answer.json": {"messageId": "@id", "ordinal": "@n", "createdAtMs": "@now", "text": "The barn is full.",
                               "answers": "@clientMessageId", "changes": "@count"},
    "oak/accepted.json": {"result": {"accepted": "@clientMessageId", "acceptedAtMs": "@now"}},
    "oak/page.json": {"result": {"version": "@count", "messages": "@list.oak"}},
    "oak/changed.json": {"version": "@count", "messages": "@list.oak"},
    "oak/live-1.json": {"seq": "@count", "words": "The hay"},
    "oak/live-2.json": {"seq": "@count", "words": "The hay is", "answers": "@clientMessageId"},
    "elm/page.json": {"result": {"version": "@count", "messages": []}},
    # Moments in an object, in a list of objects and in a list directly, and what only looks like one.
    "status/0.json": {"result": {"seq": "@count", "agent": {"asOf": STARTS_AT - 60_000, "budget": STARTS_AT + 1},
                                 "history": [{"seenAt": "2027-01-15T07:00:00Z"}, {"seenAt": "2027-01-15T09:30:00.250+02:00"},
                                             {"seenAt": "2027-01-15T07:30:00.999999Z"}, {"seenAt": None}],
                                 "asOf": [STARTS_AT, STARTS_AT + 1_000],
                                 "said": ["@oak, look here", "On 2027-01-15T07:00:00Z", "a \"@count\" of \\ sheaves"]}},
    "status/4.json": {"result": {"seq": "@count", "agent": {"asOf": STARTS_AT + 4_000}}},
    "status/watch-0.json": {"seq": "@count", "asOf": STARTS_AT},
    "status/watch-4.json": {"seq": "@count", "asOf": STARTS_AT + 4_000},
    # A question that can be answered and kept for later.
    "gate/open.json": {"result": {"requestID": "ask_gate", "question": "Shall the gate stay open?"}},
    "gate/answered.json": {"result": {"requestID": "ask_gate", "question": "Shall the gate stay open?", "answer": "@answer",
                                      "state": "answered"}},
    "gate/accepted.json": {"result": {"ok": True, "answer": "@answer"}},
    "gate/kept.json": {"result": {"id": "@id", "kept": True, "at": "@now"}},
    "gate/too-late.json": {"result": {"id": "@id", "kept": False, "answer": "@answer"}},
    "gate/not-kept.json": {"result": {"kept": False, "id": "@id"}},
    "hay.json": {"result": {"places": ["loft"]}},
}

INDEX = {
    "mark": "alfonso-demo-world-v1",
    "format": 3,
    "starts_at": STARTS_AT,
    "still_at": 5_000,
    "delay": 0,
    "clock": "now",
    "moments": ["createdAtMs", "asOf", "seenAt"],
    "names": {
        "session.transcript_page": "session", "session.transcript_watch": "session", "session.display_watch": "session",
        "session.enqueue_user_message": "session", "ask.get": "requestID", "ask.persist_answer": "requestID",
        "ask.keep_for_later": "id", "agent.where_many": "agentIds",
    },
    "computers": [{"id": "barn", "key": "ba" * 32, "name": "Barn", "box": "0" * 32}],
    "lists": {"barn": {"oak": ["oak/hello.json", "oak/ready.json"]}},
    "steps": [
        {"at": 0, "computer": "barn", "reachable": True,
         "answers": {OAK_PAGE: "oak/page.json", "session.transcript_page elm": "elm/page.json", "fleet.status": "status/0.json",
                     "ask.get ask_gate": "gate/open.json", "ask.keep_for_later ask_gate": "gate/not-kept.json",
                     "agent.where_many agent_hay": "hay.json"},
         "opens": {OAK_CHANGES: ["oak/changed.json"], OAK_LIVE: [], "fleet.status_watch": ["status/watch-0.json"]}},
        {"at": 4_000, "computer": "barn", "answers": {"fleet.status": "status/4.json"},
         "opens": {"fleet.status_watch": ["status/watch-4.json"]}, "notices": {"fleet.status_watch": ["status/watch-4.json"]}},
    ],
    "changes": [
        {"computer": "barn", "call": OAK, "nth": 1, "reply": "oak/accepted.json", "adds": {"oak": ["oak/you.json"]},
         "tells": [OAK_CHANGES],
         "then": [{"after": 600, "notices": {OAK_LIVE: ["oak/live-1.json"]}},
                  {"after": 900, "notices": {OAK_LIVE: ["oak/live-2.json"]}},
                  {"after": 5_200, "adds": {"oak": ["oak/first-answer.json"]}, "tells": [OAK_CHANGES]}]},
        {"computer": "barn", "call": OAK, "nth": 2, "reply": "oak/accepted.json", "adds": {"oak": ["oak/you.json"]},
         "then": [{"after": 1_000, "adds": {"oak": ["oak/second-answer.json"]}, "tells": [OAK_CHANGES]}]},
        {"computer": "barn", "call": OAK, "reply": "oak/accepted.json", "adds": {"oak": ["oak/you.json"]}},
        {"computer": "barn", "call": "session.enqueue_user_message elm", "reply": None},
        {"computer": "barn", "call": "ask.persist_answer ask_gate", "reply": "gate/accepted.json", "makes": ["gate answered"]},
        {"computer": "barn", "call": "ask.keep_for_later ask_gate", "when": {"note": "Tonight"}, "reply": "gate/kept.json"},
    ],
    "instead": {"gate/open.json": {"gate answered": "gate/answered.json"},
                "gate/kept.json": {"gate answered": "gate/too-late.json"}},
    "posts": [],
}

# What the person writes: quotation marks, a sheaf of rice, a backslash, and words that look like a mark.
FIRST = "Is the \"dry\" hay in? \U0001f33e Look in C:\\loft"
SECOND = "@now"

# The messages of the chat with the oak, as they stand in the list once they have come.
HELLO = {"messageId": "m-hello", "ordinal": 1, "createdAtMs": 1_800_099_940_500, "text": "Good morning!"}
READY = {"messageId": "demo-1", "ordinal": 2, "createdAtMs": 1_800_100_000_500, "text": "I'm ready.", "tag": "demo-1"}
YOU_1 = {"messageId": "demo-2", "ordinal": 3, "createdAtMs": 1_800_100_001_500, "text": FIRST, "clientMessageId": "c-1",
         "where": ["loft", 2, True]}
YOU_2 = {"messageId": "demo-3", "ordinal": 4, "createdAtMs": 1_800_100_002_500, "text": SECOND, "clientMessageId": "c-2",
         "where": None}
ANSWER_1 = {"messageId": "demo-4", "ordinal": 5, "createdAtMs": 1_800_100_006_700, "text": "The hay is dry.", "answers": "c-1",
            "changes": 7}
ANSWER_2 = {"messageId": "demo-5", "ordinal": 6, "createdAtMs": 1_800_100_007_700, "text": "The barn is full.", "answers": "c-2",
            "changes": 8}
YOU_3 = {"messageId": "demo-6", "ordinal": 7, "createdAtMs": 1_800_100_008_500, "text": "Good.", "clientMessageId": None, "where": None}
YOU_4 = {"messageId": "demo-7", "ordinal": 8, "createdAtMs": 1_800_100_008_500, "text": "Good.", "clientMessageId": None, "where": None}


def call(at, operation, params, gives):
    return {"at": at, "call": operation, "params": params, "gives": gives}


def fails(at, operation, params, why):
    return {"at": at, "call": operation, "params": params, "fails": why}


def watch(at, operation, params, gives):
    return {"at": at, "watch": operation, "params": params, "gives": gives}


def page(at, version, *messages, **more):
    return call(at, "session.transcript_page", {"session": "oak", **more},
                {"result": {"version": version, "messages": list(messages)}})


def writes(at, text, message=None, **more):
    params = {"session": "oak", "text": text, **more}
    if message is not None:
        params["clientMessageId"] = message
    return call(at, "session.enqueue_user_message", params, {"result": {"accepted": message, "acceptedAtMs": NOW + at}})


KEEP = {"id": "ask_gate", "note": "Tonight"}

PLAYS = [
    watch(0, "session.transcript_watch", {"session": "oak"}, [
        {"version": 1, "messages": [HELLO, READY]},
        {"version": 2, "messages": [HELLO, READY, YOU_1]},
        {"version": 7, "messages": [HELLO, READY, YOU_1, YOU_2, ANSWER_1]},
        {"version": 8, "messages": [HELLO, READY, YOU_1, YOU_2, ANSWER_1, ANSWER_2]},
    ]),
    watch(0, "session.display_watch", {"session": "oak"}, [
        {"seq": 3, "words": "The hay"},
        {"seq": 4, "words": "The hay is", "answers": "c-1"},
    ]),
    watch(0, "fleet.status_watch", {}, [
        {"seq": 1, "asOf": 1_800_100_000_500},
        {"seq": 6, "asOf": 1_800_100_004_500},
    ]),
    call(0, "fleet.status", {}, {"result": {
        "seq": 1, "agent": {"asOf": 1_800_099_940_500, "budget": 1_800_000_000_001},
        "history": [{"seenAt": "2027-01-16T10:46:40Z"}, {"seenAt": "2027-01-16T11:16:40.750Z"},
                    {"seenAt": "2027-01-16T11:16:41.499999Z"}, {"seenAt": None}],
        "asOf": [1_800_100_000_500, 1_800_100_001_500],
        "said": ["@oak, look here", "On 2027-01-15T07:00:00Z", "a \"@count\" of \\ sheaves"]}}),
    # Whoever says what he has already gets the whole page all the same.
    page(0, 1, HELLO, READY),
    page(0, 1, HELLO, READY, claim={"sinceMessageId": "demo-1", "heldFloorMessageId": "m-hello", "heldVersion": "1"}),
    call(0, "session.transcript_page", {"session": "elm"}, {"result": {"version": 1, "messages": []}}),
    fails(0, "rooms.list_for_user", {}, "not offered"),
    fails(0, "session.transcript_page", {"session": "ash"}, "not offered"),
    fails(0, "session.enqueue_user_message", {"session": "elm", "text": "Hello?"}, "not ready"),
    # A list names one thing only when it has one entry.
    call(0, "agent.where_many", {"agentIds": ["agent_hay"]}, {"result": {"places": ["loft"]}}),
    fails(0, "agent.where_many", {"agentIds": ["agent_hay", "agent_straw"]}, "not offered"),
    writes(1_000, FIRST, "c-1", extra={"place": ["loft", 2, True]}),
    page(1_000, 2, HELLO, READY, YOU_1),
    # The second answer waits until the first has come, although its line is another one.
    writes(2_000, SECOND, "c-2"),
    page(2_000, 5, HELLO, READY, YOU_1, YOU_2),
    call(4_000, "fleet.status", {}, {"result": {"seq": 6, "agent": {"asOf": 1_800_100_004_500}}}),
    page(6_199, 6, HELLO, READY, YOU_1, YOU_2),
    page(6_200, 7, HELLO, READY, YOU_1, YOU_2, ANSWER_1),
    page(7_199, 7, HELLO, READY, YOU_1, YOU_2, ANSWER_1),
    page(7_300, 8, HELLO, READY, YOU_1, YOU_2, ANSWER_1, ANSWER_2),
    writes(8_000, "Good."),
    writes(8_000, "Good."),
    page(8_000, 10, HELLO, READY, YOU_1, YOU_2, ANSWER_1, ANSWER_2, YOU_3, YOU_4),
    # The operation has a line in `changes`, but its `when` doesn't fit, so `answers` has the word.
    call(9_000, "ask.keep_for_later", {"id": "ask_gate", "note": "Tomorrow"}, {"result": {"kept": False, "id": None}}),
    call(9_000, "ask.keep_for_later", KEEP, {"result": {"id": "ask_gate", "kept": True, "at": 1_800_100_009_500}}),
    call(9_000, "ask.get", {"requestID": "ask_gate"}, {"result": {"requestID": "ask_gate", "question": "Shall the gate stay open?"}}),
    call(9_500, "ask.persist_answer", {"requestID": "ask_gate", "answer": "Only by day"}, {"result": {"ok": True, "answer": "Only by day"}}),
    call(9_500, "ask.get", {"requestID": "ask_gate"}, {"result": {
        "requestID": "ask_gate", "question": "Shall the gate stay open?", "answer": "Only by day", "state": "answered"}}),
    # A reply can have a stand-in, too.
    call(9_500, "ask.keep_for_later", KEEP, {"result": {"id": "ask_gate", "kept": False, "answer": "Only by day"}}),
]


def write(name, value):
    path = CHECK / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")


def main():
    readme = (CHECK / "README.md").read_text(encoding="utf-8")
    shutil.rmtree(CHECK)
    CHECK.mkdir()
    (CHECK / "README.md").write_text(readme, encoding="utf-8")
    write("index.json", INDEX)
    for name, body in FILES.items():
        write(name, body)
    write("expected.json", {"now": NOW, "plays": PLAYS})
    print(f"{len(FILES)} files and {len(PLAYS)} plays in {CHECK}")


if __name__ == "__main__":
    main()
