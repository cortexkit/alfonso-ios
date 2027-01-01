#!/usr/bin/env python3
"""Writes demo-world/alfonso: the invented computer that the apps show to somebody who has none.

    demo-world/make-world.py            writes demo-world/alfonso
    demo-world/make-world.py FOLDER     writes FOLDER instead, to compare the two

What people read stands first, in TEXTS and the tables below it: a changed sentence is one changed line. Nearly every reply
begins as a copy of one that the services themselves have recorded (AlfonsoTests/Fixtures), and only names, words, moments and
numbers are put into it. So a reply also has the JSON members that this script never names.

demo-world/README.md describes the format, and demo-world/alfonso/README.md what is unusual about this world.
"""

import copy
import hashlib
import itertools
import json
import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
SAMPLES = HERE.parent / "AlfonsoTests/Fixtures"

SECOND = 1_000
MINUTE = 60 * SECOND
HOUR = 60 * MINUTE
DAY = 24 * HOUR

# When the story begins. The players move every moment to the present, so only the distances matter.
START = 1_806_305_400_000

# ---------------------------------------------------------------------------------------------------------------------------
# What people read
# ---------------------------------------------------------------------------------------------------------------------------

COMPUTER = "studio"
COMPUTER_NAME = "Studio"

# Name, word beside the name, project, the kind of picture and the version it's drawn in
FONSOS = {
    "juniper": ("Juniper", "travel", "Weekend trips", "creature.sprouts", 3),
    "cedar": ("Cedar", "website", "Corner bakery", "creature.small-robots", 3),
    "maple": ("Maple", "mail", "Letters", "creature.knitted-toys", 3),
}

# What stands on a Fonso's page, by how far its story is.
STATUS = {
    "juniper": {
        "open": "Two hotels fit. One question about the train is open.",
        "answered": "The plan is ready to print.",
        "left": "Two hotels fit. The train back is still open.",
    },
    "cedar": {
        "puts": "Putting today's breads at the top of the front page.",
        "tries": "Putting today's breads at the top of the front page.",
        "done": "Today's breads are on the front page. The order form for cakes is next.",
    },
    "maple": {
        "open": "The email to Rosa is ready to go.",
        "sent": "The email to Rosa is on its way.",
        "kept": "The email to Rosa stays here as a draft.",
    },
}

# Lane, then its items: what it says, and its state in each part of the story. "question" and "approval" wait for the person.
BOARDS = {
    "juniper": [
        ("A weekend in Porto", [
            ("The trains are compared.", "done"),
            ("Two hotels near the river fit the budget.", "done"),
            ("The train back on Sunday is chosen.", {"open": "question", "answered": "done", "left": "pending"}),
            ("A page with the whole plan is ready to print.", {"open": "pending", "answered": "done", "left": "pending"}),
        ]),
    ],
    "cedar": [
        ("The bakery's new website", [
            ("The opening hours are on every page.", "done"),
            ("The photos load fast on a phone.", "done"),
            ("The phone number is large and can be tapped.", "done"),
            ("The front page shows today's breads first.", {"puts": "active", "tries": "active", "done": "done"}),
            ("The order form for cakes works.", "pending"),
        ]),
    ],
    "maple": [
        ("Letters", [
            ("The thank-you note to the painter is written.", "done"),
            ("The email to Rosa is sent.", {"open": "approval", "sent": "done", "kept": "pending"}),
        ]),
        ("Reminders", [
            ("The bins go out on Tuesday evening: reminder set.", "done"),
            ("Two birthdays in the next month have a card.", "pending"),
        ]),
    ],
}

# What stands below a lane's title. An app can't read a lane without it.
LANE_STATUS = {
    "A weekend in Porto": {"open": "Waiting for your answer about the train.", "answered": "The plan is ready to print.",
                           "left": "The train back is still open."},
    "The bakery's new website": {"puts": "The front page comes first.", "tries": "The front page comes first.",
                                 "done": "The order form for cakes is next."},
    "Letters": {"open": "The email to Rosa waits for your yes.", "sent": "Every letter is on its way.",
                "kept": "The email to Rosa stays a draft."},
    "Reminders": "One thing is still to do.",
}

# Each step that a chat shows: the tool, what its line says ("Reading" while it runs, "Read" afterwards, and what), what the
# tool was given, and what it gave back.
STEPS = {
    "trains": ("web_search", "Searching the web", "Searched the web", "evening trains Lisbon to Porto",
               {"query": "evening trains Lisbon to Porto"},
               "1. Lisbon to Porto by train\n   Trains leave until the late evening and take a little over three hours.\n\n"
               "2. Porto to Lisbon on Sundays\n   The last comfortable train back leaves shortly before eight."),
    "breakfast": ("web_search", "Searching the web", "Searched the web", "late breakfast near the market in Porto",
                  {"query": "late breakfast near the market in Porto"},
                  "1. Breakfast until noon\n   Three places next to the market serve breakfast until twelve.\n\n"
                  "2. The market on Saturdays\n   Open from eight. The quiet hour is after eleven."),
    "river": ("webfetch", "Reading", "Read", "Boats on the river",
              {"url": "https://example.com/boats-on-the-river", "format": "text"},
              "Boats on the river\n\nIn the afternoon a boat leaves every half hour. The trip takes fifty minutes and goes past "
              "all the bridges."),
    "hotels": ("web_search", "Searching the web", "Searched the web", "hotels near the river in Porto up to 140 a night",
               {"query": "hotels near the river in Porto up to 140 a night"},
               "1. The one by the bridge\n   128 a night, breakfast included. A free room for both nights.\n\n"
               "2. The one in the old street\n   112 a night. A free room for both nights."),
    "front": ("read", "Looking at", "Looked at", "the front page", {"path": "The front page"},
              "Welcome, a photo of the shop, the opening hours, the breads, the phone number."),
    "hours": ("read", "Looking at", "Looked at", "the opening hours", {"path": "The opening hours"},
              "Tuesday to Saturday from seven to six, Sunday from eight to noon."),
    "contact": ("read", "Looking at", "Looked at", "the contact page", {"path": "The contact page"},
                "The address, a small map, the phone number."),
    "phone": ("edit", "Changing", "Changed", "the front page",
              {"path": "The front page", "change": "The phone number is large, and a tap on it calls the bakery."},
              "The front page is changed."),
    "small": ("preview", "Trying", "Tried", "the page on a small screen",
              {"page": "The front page", "screen": "small"}, "Everything fits. The phone number can be tapped with a thumb."),
    "puts": ("edit", "Putting", "Put", "today's breads at the top",
             {"path": "The front page", "description": "Putting today's breads at the top"},
             "Today's breads stand first. If the list is empty, yesterday's stand there with a note."),
    "tries": ("preview", "Trying", "Tried", "the page on a small screen",
              {"page": "The front page", "description": "Trying the page on a small screen"},
              "The breads stand first and fit without scrolling."),
}

# The chats as they stand when somebody comes: how long ago, who, and the words or the step.
CHATS = {
    "juniper": [
        (5 * HOUR, "you", "Can you plan a weekend in Porto for two? The weekend after next, by train from Lisbon, and nothing too "
                          "early on Saturday."),
        (5 * HOUR - 20 * SECOND, "step", "trains"),
        (5 * HOUR - 32 * SECOND, "step", "breakfast"),
        (5 * HOUR - 45 * SECOND, "step", "river"),
        (5 * HOUR - 70 * SECOND, "says",
         "Here's a plan that leaves Saturday morning free.\n\n"
         "| | Leaves | Arrives |\n"
         "|---|---|---|\n"
         "| Friday, there | 17:39 | 20:50 |\n"
         "| Sunday, back | 16:52 | 20:05 |\n"
         "| Sunday, back (later) | 19:52 | 23:05 |\n\n"
         "**Saturday:** a late breakfast near the market, then down to the river on foot. In the afternoon the boats go every "
         "half hour.\n\n"
         "**Sunday:** the gardens above the river are best before noon.\n\n"
         "Shall I look for a hotel, too?"),
        (4 * HOUR, "you", "Yes, please. Near the river, up to 140 a night."),
        (4 * HOUR - 25 * SECOND, "step", "hotels"),
        (4 * HOUR - 50 * SECOND, "says",
         "Two fit, and both have a free room for those nights:\n\n"
         "- **The one by the bridge:** 128 a night, breakfast included, small rooms, a view of the water.\n"
         "- **The one in the old street:** 112 a night, larger rooms, ten minutes on foot to the river.\n\n"
         "I'd take the first one for a short stay. Nothing is booked yet. One thing I need to know first, so I've asked you a "
         "question about the train back."),
    ],
    "cedar": [
        (HOUR, "you", "The front page should show today's breads first. And please keep the phone number large, half of our "
                      "customers only call."),
        (HOUR - 15 * SECOND, "step", "front"),
        (HOUR - 20 * SECOND, "step", "hours"),
        (HOUR - 25 * SECOND, "step", "contact"),
        (HOUR - 90 * SECOND, "step", "phone"),
        (HOUR - 120 * SECOND, "step", "small"),
        (HOUR - 150 * SECOND, "says",
         "The phone number is large now, and a tap on it calls the bakery. Here's how the front page looks: "
         "[the new front page](PAGE)"),
        (20 * MINUTE, "you", "Lovely! Can the breads change by themselves every morning?"),
        (20 * MINUTE - 20 * SECOND, "says",
         "Yes. You write them on a list the evening before, and the page takes them from there at six. I'm building that now."),
    ],
    "maple": [
        (2 * HOUR, "you", "Rosa needs to know where the key for Saturday is. It's with the neighbour on the second floor, from ten "
                          "o'clock. Can you write to her?"),
        (2 * HOUR - 30 * SECOND, "says",
         "Of course. I've kept it short and friendly, and it waits for your yes. You can read the whole email before it goes."),
    ],
}

CEDAR_IS_DONE = ("Done: the page shows today's breads first. If the list is empty, it shows yesterday's with a note, so nobody sees "
                 "an empty page. Next is the order form for cakes.")

# What the first, the second and every later message gets.
LATER = "This is as far as the demo goes. \"Leave\" at the top takes you to the start, where you can add your own computer."
REPLIES = {
    "juniper": (
        "I'd love to, but this is a demo: I'm not really here. On your own computer I'd start looking now, and you'd see every "
        "step in this chat.",
        "Still a demo, I'm afraid. But tap my name: my board shows how far the plan is."),
    "cedar": (
        "This is only a demo, so I can't build it. With a computer of your own I'd start right away. You'd see each step here, "
        "and I'd show you the page before it goes online.",
        "I'm only a picture of myself here. Have a look at my board: that's where you'd see how far the site is."),
    "maple": (
        "That's a letter I'd gladly write, but this is a demo. On your own computer I'd write it now and ask you before anything "
        "is sent.",
        "In the demo I only know a few sentences, and this is one of them. The email to Rosa shows what I do."),
}

QUESTION = {
    "question": "Shall I keep the later train on Sunday?",
    "whyItMatters": "It decides whether you have Sunday afternoon in Porto.",
    "context": "The later train gets you home at 23:05. With the earlier one you leave Porto at 16:52 and are home by eight.",
}
LATER_TRAIN, EARLIER_TRAIN = "Keep the later train", "Take the earlier one"
# What Juniper says to each answer, to one in the person's own words, and when the question is dismissed.
ANSWERED = {
    "later": "The later train it is. That gives you the whole Sunday afternoon, so I've moved the gardens to after lunch. The plan "
             "is ready when you want to print it.",
    "earlier": "The earlier train, then. You're home by eight. I've put the gardens on Sunday morning, before you leave.",
    "own": "Got it. I'll put that into the plan.",
    "left": "All right, the train back stays open for now. Tell me when you know.",
}
# What Juniper says when somebody asks back on the question's page.
ASKED_BACK = "I can't look anything up in a demo. Both trains are in the plan in our chat."

APPROVAL = {
    "title": "Send this email?",
    "facts": [("To", "rosa@example.com"), ("Subject", "The key for Saturday")],
    "text": "Dear Rosa,\n\nthe key for Saturday is with our neighbour on the second floor. You can pick it up from ten o'clock. If "
            "nobody answers, ring twice: the bell is quiet.\n\nSee you soon!",
    "allow": "Send",
    "deny": "Don't send",
}
DECIDED = {
    "sent": "It's on its way. I'll remind you on Friday evening to tell the neighbour, too.",
    "kept": "Not sent. The text stays here in case you want to change something.",
}

ROOM = "Opening weekend"
# How long ago, who, what
POSTS = [
    (55 * MINUTE, "cedar", "The front page is nearly done. Could somebody read the welcome text? It's two sentences."),
    (51 * MINUTE, "maple", "Read it. I'd leave out \"warmly\", and then it fits on one line on a phone."),
    (44 * MINUTE, "you", "Agreed, take it out."),
    (43 * MINUTE, "cedar", "It's out."),
    (27 * MINUTE, "juniper", "Two guests come by train on Saturday. They're at the door at eleven at the earliest."),
    (12 * MINUTE, "maple", "Then I'll ask the neighbour to keep the key until noon."),
]
# Who answers the first post of the person, and who every later one.
ROOM_ANSWERS = [
    ("maple", "Noted. This is a demo, so I only pretend, but on your own computer all three of us would have read it now."),
    ("cedar", "Read. In the demo we can't do more than nod."),
]

NOTICE = ("cedar", "The photos load twice as fast now.", 35 * MINUTE)

AUTOMATION = {
    "title": "Morning note",
    "purpose": "Writes what's on today and which letters wait.",
    "explanation": "Every day at 07:30 Maple writes a short note: what's on today, and which letters wait.",
}

# Name, account
SERVICES = [("calendar", "Calendar", "you@example.com"), ("mail", "Mail", "you@example.com")]
CALENDAR_ACCESS = ("Calendar", "Read the calendar")

# What the computer lets this phone do: name, what for
PHONE_MAY = [
    ("Fonsos", "Read chats, send messages and answer questions."),
    ("Rooms", "Read the rooms and write in them."),
    ("Approvals", "Read approvals and answer them."),
]

ARTIFACT = "The new front page"
# Written as one page without scripts, so it opens without anything beside it. The apps let a page neither call nor leave itself, so
# a tap on the phone number shows a sentence instead.
FRONT_PAGE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>The corner bakery</title>
<style>
  :root { color-scheme: light; }
  * { box-sizing: border-box; }
  body { margin: 0; background: #fbf5ea; color: #3b2a1c; font: 17px/1.5 Georgia, serif; }
  main { max-width: 640px; margin: 0 auto; padding: 0 20px 40px; }
  header { background: #e9c98f; text-align: center; padding: 28px 20px 22px; }
  h1 { margin: 10px 0 2px; font-size: 32px; line-height: 1.15; }
  h2 { margin: 32px 0 10px; font-size: 22px; }
  p { margin: 0 0 10px; }
  ul { list-style: none; margin: 0; padding: 0; }
  li { display: flex; align-items: center; gap: 14px; padding: 12px 0; border-top: 1px solid #e6d6bb; }
  li svg { flex: none; width: 64px; height: 44px; }
  li b { display: block; font-size: 18px; }
  li small { color: #7a6046; font-size: 15px; }
  li span:last-child { margin-left: auto; font-weight: bold; }
  .phone { display: block; margin: 24px 0 0; padding: 16px; border-radius: 16px; background: #8a4b22; color: #fff;
           text-align: center; text-decoration: none; }
  .phone strong { display: block; font-size: 34px; letter-spacing: 1px; }
  #call { display: none; margin-top: 12px; text-align: center; }
  #call:target { display: block; }
  table { width: 100%; border-collapse: collapse; }
  td { padding: 6px 0; border-top: 1px solid #e6d6bb; }
  td:last-child { text-align: right; }
</style>
</head>
<body>
<header>
  <svg width="120" height="72" viewBox="0 0 120 72" role="img" aria-label="A loaf of bread">
    <ellipse cx="60" cy="40" rx="54" ry="27" fill="#b8722f"/>
    <ellipse cx="60" cy="35" rx="50" ry="23" fill="#d9964a"/>
    <path d="M30 22l10 24M52 14l10 30M74 14l10 30" stroke="#f3d5a4" stroke-width="5" stroke-linecap="round"/>
  </svg>
  <h1>The corner bakery</h1>
  <p>Good morning! Come in while it's warm.</p>
</header>
<main>
  <h2>Today's breads</h2>
  <ul>
    <li>
      <svg viewBox="0 0 64 44" aria-hidden="true"><ellipse cx="32" cy="24" rx="28" ry="16" fill="#8f5a2b"/><path d="M14 18l36 12" stroke="#d8b07a" stroke-width="4"/></svg>
      <span><b>Dark rye</b><small>With sourdough, keeps for a week</small></span><span>4.80</span>
    </li>
    <li>
      <svg viewBox="0 0 64 44" aria-hidden="true"><rect x="6" y="14" width="52" height="18" rx="9" fill="#d79a4f"/><path d="M18 14l6 18M32 14l6 18" stroke="#f4dcb0" stroke-width="3"/></svg>
      <span><b>Long white loaf</b><small>Crisp outside, soft inside</small></span><span>2.40</span>
    </li>
    <li>
      <svg viewBox="0 0 64 44" aria-hidden="true"><circle cx="32" cy="22" r="18" fill="#c98a45"/><g fill="#5b3a1e"><circle cx="25" cy="17" r="2"/><circle cx="36" cy="14" r="2"/><circle cx="40" cy="25" r="2"/><circle cx="29" cy="28" r="2"/></g></svg>
      <span><b>Walnut bread</b><small>Good with cheese</small></span><span>5.20</span>
    </li>
    <li>
      <svg viewBox="0 0 64 44" aria-hidden="true"><path d="M8 32c4-18 14-24 24-24s20 6 24 24c-10-8-16-10-24-10s-14 2-24 10z" fill="#e0a755"/></svg>
      <span><b>Butter croissant</b><small>Until ten o'clock, or until they're gone</small></span><span>1.60</span>
    </li>
  </ul>
  <a class="phone" href="#call">Call us, we'll put it aside<strong>555 0142</strong></a>
  <p id="call">This is a demo, so nobody picks up. On the real page the call begins now.</p>
  <h2>Open</h2>
  <table>
    <tr><td>Tuesday to Saturday</td><td>7 to 18</td></tr>
    <tr><td>Sunday</td><td>8 to 12</td></tr>
    <tr><td>Monday</td><td>closed</td></tr>
  </table>
</main>
</body>
</html>
"""

# ---------------------------------------------------------------------------------------------------------------------------
# When it happens, in milliseconds
# ---------------------------------------------------------------------------------------------------------------------------

# Cedar works from the moment at which an app first asks for the Fonsos.
CEDAR_TRIES, CEDAR_DONE = 12 * SECOND, 42 * SECOND
THINKS = 1 * SECOND
# A growing reply gets so many words more, so often.
PIECE_WORDS, PIECE = 3, 300
ANSWERS_AFTER = 2 * SECOND
ROOM_ANSWERS_AFTER = 3 * SECOND
STILL = 6 * SECOND
DELAY = 40


# ---------------------------------------------------------------------------------------------------------------------------
# Samples, names and pictures
# ---------------------------------------------------------------------------------------------------------------------------


def sample(name, *path):
    """A part of a recorded reply, to be changed freely."""
    value = json.loads((SAMPLES / name).read_text())
    for step in path:
        value = value[step]
    return copy.deepcopy(value)


def digest(*words):
    return hashlib.sha256("/".join(map(str, words)).encode()).hexdigest()


def moment(at):
    """A moment as RFC 3339."""
    return datetime.fromtimestamp(at / 1_000, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


IV = (0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A, 0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19)
ORDER = (2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8)
CHUNK_START, CHUNK_END, PARENT, ROOT = 1, 2, 4, 8
MASK = 0xFFFFFFFF


def compress(chaining, block, counter, length, flags):
    words = [int.from_bytes(block[at:at + 4], "little") for at in range(0, 64, 4)]
    state = [*chaining, *IV[:4], counter & MASK, counter >> 32, length, flags]

    def mix(a, b, c, d, x, y):
        for more, first, second in ((x, 16, 12), (y, 8, 7)):
            state[a] = (state[a] + state[b] + more) & MASK
            state[d] ^= state[a]
            state[d] = (state[d] >> first | state[d] << (32 - first)) & MASK
            state[c] = (state[c] + state[d]) & MASK
            state[b] ^= state[c]
            state[b] = (state[b] >> second | state[b] << (32 - second)) & MASK

    for _ in range(7):
        for at in range(4):
            mix(at, at + 4, at + 8, at + 12, words[2 * at], words[2 * at + 1])
        for at in range(4):
            mix(at, (at + 1) % 4 + 4, (at + 2) % 4 + 8, (at + 3) % 4 + 12, words[8 + 2 * at], words[9 + 2 * at])
        words = [words[at] for at in ORDER]
    return tuple(state[at] ^ state[at + 8] for at in range(8))


def blake3(data):
    """The 32 bytes of BLAKE3, as hexadecimal digits. Python doesn't have it."""

    def chunk(at, end, top):
        chaining, blocks = IV, max(1, -(-(end - at) // 64))
        for number in range(blocks):
            block = data[at + 64 * number:min(end, at + 64 * number + 64)]
            flags = (CHUNK_START if number == 0 else 0) | (CHUNK_END | top if number == blocks - 1 else 0)
            chaining = compress(chaining, block.ljust(64, b"\0"), at // 1024, len(block), flags)
        return chaining

    def tree(at, end, top):
        chunks = -(-(end - at) // 1024)
        if chunks <= 1:
            return chunk(at, end, top)
        # The left side is the largest full tree that leaves something for the right one.
        middle = at + 1024 * (1 << (chunks - 1).bit_length() - 1)
        both = b"".join(word.to_bytes(4, "little") for word in tree(at, middle, 0) + tree(middle, end, 0))
        return compress(IV, both, 0, 64, PARENT | top)

    return b"".join(word.to_bytes(4, "little") for word in tree(0, len(data), ROOT)).hex()


def fingerprint(genome, kind, version):
    """How the computers name a picture. An app compares it with the picture that it gets."""
    return blake3(f"{genome}\n{kind}\n{version}".encode())[:32]


# Two that the service itself has recorded, so that a mistake above is noticed.
for recorded in sample("agent-identity-reads-v1/avatar-read.json")[1]["reply"]["result"]["avatars"]:
    if "version" in recorded:
        assert fingerprint(recorded["genome"], recorded["type"], recorded["version"]) == recorded["fingerprint"]


class Fonso:
    def __init__(self, key, name, tag, project, kind, version):
        self.key, self.name, self.tag = key, name, tag
        self.id = "agent_" + digest("fonso", name)[:16]
        self.session = "ses_" + digest("session", name)[:20]
        self.project = {"id": "pj-" + digest("project", project)[:8], "name": project}
        # Any 16,384 bytes are a picture.
        self.genome = "".join(digest("genome", name, part) for part in range(512))
        self.avatar = {"fingerprint": fingerprint(self.genome, kind, version), "type": kind, "version": version}


FONSO = {key: Fonso(key, *row) for key, row in FONSOS.items()}
HARNESS = "broca"
KEY = digest("key", COMPUTER)
BOX = digest("box", COMPUTER)[:32]
RUN = digest("run", COMPUTER)[:32]
SCOPE = digest("scope", COMPUTER)
ASK = "ask_" + digest("question")[:16]
CARD = "el_" + digest("approval")[:16]
ROOM_ID = "rm_" + digest("room")[:16]
PAGE_ID = "art_" + digest("page")[:16]
BUNDLE_ID = "art_" + digest("bundle")[:16]
BUNDLED_ID = "art_" + digest("bundled")[:16]
FLOW_ID = "morning-note"

# ---------------------------------------------------------------------------------------------------------------------------
# The folder and its index
# ---------------------------------------------------------------------------------------------------------------------------

files = {}
instead = {}
names = {}
steps = []
changes = []
lists = {}


def write(name, body):
    """Keeps a file. Bytes are passed on as they are, anything else becomes JSON."""
    data = body if isinstance(body, bytes) else (json.dumps(body, ensure_ascii=False, separators=(",", ":")) + "\n").encode()
    assert files.setdefault(name, data) == data, f"two different files with the name {name}"
    return name


def states(name, axes, build):
    """One file for each state that several things can be in together, and the first of them, which stands in the index. The facts
    of the person then lead from one file to the next (`instead`).

    `axes` has for each thing its values: the first holds at the start, and every other one names the facts that lead to it."""
    values = [list(axis) for axis in axes]

    def file(state):
        return f"{name}/{'-'.join(state)}.json"

    for state in itertools.product(*values):
        write(file(state), build(*state))
        for at, axis in enumerate(axes):
            if state[at] != values[at][0]:
                continue
            for value, facts in axis.items():
                for fact in facts:
                    other = file(state[:at] + (value,) + state[at + 1:])
                    instead.setdefault(file(state), {})[fact] = other
    return file(tuple(axis[0] for axis in values))


def begin(**what):
    steps.append({"at": 0, "computer": COMPUTER, **what})


def change(call, reply, **what):
    changes.append({"computer": COMPUTER, "call": call, "reply": reply, **{key: value for key, value in what.items() if value}})


# What has happened in each story, by the facts that say so.
JUNIPER = {"open": [], "answered": ["juniper earlier", "juniper later", "juniper own"], "left": ["juniper left"]}
CEDAR = {"puts": [], "tries": ["cedar tries"], "done": ["cedar done"]}
MAPLE = {"open": [], "sent": ["maple sent"], "kept": ["maple kept"]}
STORIES = {"juniper": JUNIPER, "cedar": CEDAR, "maple": MAPLE}
NOTICE_STATES = {"unread": [], "read": ["notice read"], "gone": ["notice gone"]}


def replies(key):
    return {"rests": [], "replies": [f"{key} replies"]}


def quiet(key):
    return {"heard": [], "quiet": [f"{key} quiet"], "asleep": [f"{key} asleep"]}


# The watches that hear of a change, in the form of an opening.
FLEET_WATCH = "fleet.status_watch"
BOARD_WATCH = "board.versions_watch"
ASK_WATCH = "ask.watch_pending_for_user"
CARD_WATCH = "consent.watch_pending"
NOTICE_WATCH = "notice.watch"
ROOM_WATCH = f"rooms.posts_watch {ROOM_ID}"


def chat_watch(key):
    return f"session.chat_watch {FONSO[key].session}"


def resync(**more):
    return {"kind": "resync", "cursor": {"incarnation": RUN, "scope": SCOPE, "seq": "@count"},
            "asOf": {"incarnation": RUN, "seq": "@count"}, **more}


# ---------------------------------------------------------------------------------------------------------------------------
# The Fonsos
# ---------------------------------------------------------------------------------------------------------------------------

# Since when each of them does what it does.
SINCE = {"juniper": START - 4 * HOUR + 50 * SECOND, "cedar": START - 2 * MINUTE, "maple": START - 2 * HOUR + 30 * SECOND}


def board_items(key, story):
    """Each lane with its items and their state now."""
    return [(title, [(text, state if isinstance(state, str) else state[story]) for text, state in items])
            for title, items in BOARDS[key]]


def is_waiting(state):
    return state in ("question", "approval")


def fleet_row(key, story, does="rests", hears="heard"):
    fonso = FONSO[key]
    row = sample("fleet-two-call-v3/core-served.json", "full", "result", "agents", 1)
    lane = row["board"]["lanes"][0]
    works = does == "replies" or (key == "cedar" and story != "done")
    waits = {"juniper": story == "open"}.get(key, False)
    row.update(agentId=fonso.id, activity="busy" if works else "idle", activityAtMs=SINCE[key], latestActivityMs=SINCE[key],
               pendingAskCount=int(waits), project={"id": fonso.project["id"]},
               residence={"harness": HARNESS, "session": fonso.session, "state": "active"},
               work={"campaigns": 0, "consults": 0, "masons": 0, "sidekicks": 0})
    lanes = []
    for title, items in board_items(key, story):
        count = lambda *wanted: sum(state in wanted for _, state in items)
        lanes.append({**lane, "laneId": lane_id(key, title), "title": title, "done": count("done"), "active": count("active"),
                      "pending": count("pending"), "blocked": count("question", "approval"), "onUser": count("question", "approval")})
    row["board"].update(lanes=lanes, statusText=STATUS[key][story], updatedAtMs=SINCE[key],
                        statusState="working" if key == "cedar" and story != "done" else "idle")
    if hears == "quiet":
        row["dnd_layers"] = [{"layer": "user_agent", "until_ms": "@until_ms"}]
    elif hears == "asleep":
        row["dnd_layers"] = [{"layer": "move_hold", "until_ms": "@until_ms", "held_by": [{"claim": "person", "until_ms": "@until_ms"}]}]
    return row


def lane_id(key, title):
    return "ln_" + digest("lane", key, title)[:16]


def fonsos():
    identity = sample("agent-identity-reads-v1/fleet-identity.json", 0, "reply")
    like = identity["result"]["agents"][0]
    like.pop("workspace")
    identity["result"]["agents"] = [
        {**like, "agentId": fonso.id, "displayName": fonso.name, "tag": fonso.tag, "avatar": fonso.avatar, "project": fonso.project}
        for fonso in FONSO.values()]
    identity["result"].update(incarnation=RUN[:16], token=f"{RUN[:16]}:6")

    pictures = sample("agent-identity-reads-v1/avatar-read.json", 0, "reply")
    pictures["result"].update(incarnation=RUN[:16], avatars=[
        {"agentId": fonso.id, "genome": fonso.genome, **fonso.avatar} for fonso in FONSO.values()])

    places = sample("agent-sessions-v1/where-many-hub-startup.json", 1, "reply")
    here = places["result"]["agents"][0]
    places["result"]["agents"] = [
        {**here, "agent_id": fonso.id, "holder": BOX, "holder_box": BOX, "holder_name": COMPUTER_NAME, "stale": False}
        for fonso in FONSO.values()]

    def fleet(juniper, cedar, maple, notice):
        reply = {"result": sample("fleet-two-call-v3/core-served.json", "full", "result")}
        reply["result"].update(agents=[fleet_row("juniper", juniper), fleet_row("cedar", cedar), fleet_row("maple", maple)],
                               token=f"{RUN[:16]}:1", unreadNoticeCount=int(notice == "unread"))
        return reply

    fleet_file = states("fonsos/fleet", [JUNIPER, CEDAR, MAPLE, NOTICE_STATES], fleet)

    # The watch begins with the whole list, cut into one notice for each Fonso. So each notice needs only the states of its own
    # Fonso, and the apps take them in together with the last one.
    def one(key):
        return lambda *state: {"kind": "resync", "cursor": f"{RUN}:1", "final": False, "agents": [fleet_row(key, *state)]}

    watch = [states(f"fonsos/watch-{key}", [STORIES[key], replies(key), quiet(key)], one(key)) for key in FONSO]
    watch.append(states("fonsos/watch-end", [NOTICE_STATES], lambda notice: {
        "kind": "resync", "cursor": f"{RUN}:1", "final": True, "agents": [], "unreadNoticeCount": int(notice == "unread")}))

    names["agent.sessions"] = "agent_id"
    names["agent.session_for_harness"] = "session"
    answers = {}
    for key, fonso in FONSO.items():
        listed = sample("agent-sessions-v1/sessions-open.json", 0, "reply")
        row = listed["result"]["sessions"][0]
        row.update(harness=HARNESS, runner="broca", session=fonso.session, ref=digest("ref", key)[:32],
                   project_root=fonso.project["name"], registered_at_ms=START - 3 * DAY, network="unknown")
        listed["result"].update(incarnation=RUN[:16], next_cursor=None)
        answers[f"agent.sessions {fonso.id}"] = write(f"fonsos/sessions-{key}.json", listed)
        route = sample("agent-session-for-harness-v1/session-for-harness.json", 0, "reply")
        route["result"].update(agent_id=fonso.id, harness=HARNESS, incarnation=RUN[:16], network="unknown", network_history=[],
                               project_root=fonso.project["name"], ref=digest("ref", key)[:32], session=fonso.session)
        answers[f"agent.session_for_harness {fonso.session}"] = write(f"fonsos/route-{key}.json", route)

    begin(reachable=True, answers={
        "agent.fleet_identity": write("fonsos/names.json", identity),
        "agent.avatar_read": write("fonsos/pictures.json", pictures),
        "agent.where_many": write("fonsos/places.json", places),
        "fleet.status": fleet_file,
        **answers,
    }, opens={
        "agent.fleet_identity_watch": [write("fonsos/names-changed.json", {"kind": "resync", "token": f"{RUN[:16]}:6"})],
        "agent.where_watch": [write("fonsos/places-changed.json", {"kind": "resync", "cursor": {"incarnation": RUN[:16], "seq": 0}})],
        FLEET_WATCH: watch,
    })

    # Steps can neither add to a chat nor make a fact, so Cedar's work follows from the first reading of the Fonsos' names, which
    # each app needs when it opens. Their state can come from a watch alone, without a call.
    change("agent.fleet_identity", "fonsos/names.json", nth=1, then=[
        {"after": CEDAR_TRIES, "makes": ["cedar tries"], "adds": {"cedar": [step_done("cedar", "puts", START - 2 * MINUTE)]},
         "tells": [chat_watch("cedar"), FLEET_WATCH]},
        {"after": CEDAR_DONE, "ends": ["cedar tries"], "makes": ["cedar done"],
         "adds": {"cedar": [step_done("cedar", "tries", START + CEDAR_TRIES), says("cedar", "cedar-done", CEDAR_IS_DONE)]},
         "tells": [chat_watch("cedar"), FLEET_WATCH, BOARD_WATCH]},
    ])

    # Do not disturb, and sleep. In the demo one ends the other.
    for key, fonso in FONSO.items():
        for scope, fact, other, set_reply, clear_reply in (
                ("agent", "quiet", "asleep", "set-agent", "clear-agent"),
                ("agent_move", "asleep", "quiet", "person-hold", "person-clear")):
            asked = {"scope": {"kind": scope, "agent_id": fonso.id}}
            done = sample(f"agent-dnd-v1/{set_reply}.json", "result")
            if "held_by" in done:
                done["held_by"][0]["until_ms"] = "@until_ms"
            change("dnd.set", write(f"fonsos/{fact}.json", {"result": done}), when=asked, ends=[f"{key} {other}"],
                   makes=[f"{key} {fact}"], tells=[FLEET_WATCH])
            change("dnd.clear", write(f"fonsos/not-{fact}.json", {"result": sample(f"agent-dnd-v1/{clear_reply}.json", "result")}),
                   when=asked, ends=[f"{key} {fact}"], tells=[FLEET_WATCH])


# ---------------------------------------------------------------------------------------------------------------------------
# Boards and the pages of the Fonsos
# ---------------------------------------------------------------------------------------------------------------------------


def board_version(key, story):
    return "bv2-" + digest("board", key, story)[:32]


def board(key, story):
    fonso = FONSO[key]
    reply = sample("board-versions-v3.1/state.json")
    lanes = []
    for title, items in board_items(key, story):
        blocks = []
        for text, state in items:
            block = {"id": "it_" + digest("item", key, text)[:16], "text": text, "state": "blocked" if is_waiting(state) else state,
                     "changed_at_ms": SINCE[key], "content_changed_at_ms": SINCE[key]}
            if is_waiting(state):
                block["wait"] = {"on": "user", "ref_state": "pending", "since_ms": SINCE[key]}
                if state == "question":
                    block["wait"]["ref"] = f"ask:{ASK}"
            blocks.append(block)
        now = LANE_STATUS[title]
        lanes.append({"id": lane_id(key, title), "title": title, "status": now if isinstance(now, str) else now[story],
                      "items": blocks, "updated_at_ms": SINCE[key]})
    text = STATUS[key][story]
    works = key == "cedar" and story != "done"
    status = {"blockId": "status.main", "lane": "status", "kind": "status", "rev": 1,
              "props": {"text": text, "state": "working" if works else "idle"},
              "digest": {"title": text, "badge": "working" if works else "idle"}}
    reply.update(agentId=fonso.id, sessionId=fonso.session, version=board_version(key, story), blocks=[status], lanes=["status"],
                 laneBlocks=lanes, servedBlocks=1, totalBlocks=1, servedSeq=1)
    return {"result": reply}


# An invented one: the example names no company. With a single model there's nothing to change, which this computer couldn't do.
MODEL = {"provider": "example", "model": "example-large"}


def details(key, *answer):
    fonso = FONSO[key]
    reply = sample("agent-details-v1/no-session-work.json", "reply")
    closed = []
    if answer and answer[0] != "open":
        closed = [{"askId": ASK, "question": QUESTION["question"], "closedAtMs": "@now",
                   "outcome": "dismissed" if answer[0] == "left" else "answered"}]
        if answer[0] != "left":
            closed[0]["answer"] = {"later": LATER_TRAIN, "earlier": EARLIER_TRAIN, "own": "@answer"}[answer[0]]
    reply["result"].update(activeCounts={}, closedAsks=closed, project=fonso.project, running=[], runningCounts={}, work=[],
                           workCounts={}, statusHistory=[], timeline={"events": []}, runnerHeadModel=MODEL)
    return reply


ANSWERS = {"open": [], "later": ["juniper later"], "earlier": ["juniper earlier"], "own": ["juniper own"], "left": ["juniper left"]}


def pages():
    names["board.state"] = "agentId"
    names["agent.details"] = "agentId"
    names["artifact.list_for_user"] = "agentId"
    answers = {}
    for key, fonso in FONSO.items():
        answers[f"board.state {fonso.id}"] = states(f"boards/{key}", [STORIES[key]], lambda story, key=key: board(key, story))
        answers[f"agent.details {fonso.id}"] = (
            states("boards/details-juniper", [ANSWERS], lambda answer: details("juniper", answer)) if key == "juniper"
            else write(f"boards/details-{key}.json", details(key)))

    def versions(juniper, cedar, maple):
        now = {"juniper": juniper, "cedar": cedar, "maple": maple}
        return {"result": {"boards": [{"agentId": FONSO[key].id, "session": FONSO[key].session, "version": board_version(key, story)}
                                      for key, story in now.items()]}}

    def artifacts(rows):
        reply = sample("artifacts-list-v1/list-default.json", "reply")
        like = reply["result"]["items"][1]
        reply["result"]["items"] = [{**like, **row} for row in rows]
        return reply

    cedar = FONSO["cedar"]
    page = {"agentId": cedar.id, "agentName": cedar.name, "artifact_id": PAGE_ID, "byte_count": len(FRONT_PAGE.encode()),
            "copies": [{"artifactId": PAGE_ID}], "created_at": START - HOUR + 150 * SECOND,
            "digest": hashlib.sha256(FRONT_PAGE.encode()).hexdigest(), "owner_agent_id": cedar.id, "title": ARTIFACT,
            "projectId": cedar.project["id"], "project_id": cedar.project["id"]}
    none = write("boards/no-artifacts.json", artifacts([]))
    answers.update({f"artifact.list_for_user {fonso.id}": none for fonso in FONSO.values()})
    answers["artifact.list_for_user"] = write("boards/artifacts.json", artifacts([page]))
    answers[f"artifact.list_for_user {cedar.id}"] = answers["artifact.list_for_user"]
    begin(answers={
        **answers,
        # The panel behind the creature in a chat shows the model.
        "route.head_choices": write("fonsos/models.json", {"result": {
            "catalog_version": "example", "runner_module": "broca", "models": [{**MODEL, "billing": "subscription"}]}}),
        "display.model_names": write("fonsos/model-names.json", {"result": {
            "models": {"example/example-large": {"name": "Example Large", "provider": "Example"}}}}),
        "board.versions": states("boards/versions", [JUNIPER, CEDAR, MAPLE], versions),
        # The Artifacts tab is only there when a computer has this list, too.
        "review.list": write("boards/reviews.json", {"result": {"nextCursor": None, "reviews": []}}),
    }, opens={BOARD_WATCH: [write("boards/changed.json", resync())]})


def front_page():
    """Cedar's page. An app that shows it as a page asks the computer for a list of the page's files, and reads that list and the
    files in the same way as the page itself."""
    data = FRONT_PAGE.encode()
    entry = "front-page.html"
    cedar = FONSO["cedar"]
    manifest = json.dumps({
        "version": 1, "agent": cedar.id, "created_at_ms": START - HOUR + 150 * SECOND, "entry": entry, "network": "no", "omitted": [],
        "session": {"harness": HARNESS, "session": cedar.session},
        "files": {entry: {"artifact": BUNDLED_ID, "mime": "text/html", "sha256": hashlib.sha256(data).hexdigest(), "size": len(data)}},
    }, separators=(",", ":")).encode()
    names.update({"artifact.stat": "artifactId", "artifact.read_range": "artifactId", "artifact.get": "artifact_id",
                  "page.bundle": "artifact"})
    answers = {}
    for id, name, content, mime, title in (
            (PAGE_ID, "page", data, "text/html", ARTIFACT), (BUNDLED_ID, "page", data, "text/html", entry),
            (BUNDLE_ID, "files", manifest, "application/vnd.alfonso.page-bundle+json", entry)):
        stat = sample("artifact-range-v1/stat-sealed.json", "reply")
        stat["result"].update(mime=mime, sha256=hashlib.sha256(content).hexdigest(), size=len(content), title=title)
        answers[f"artifact.stat {id}"] = write(f"page/stat-{name}{'-alone' if id == BUNDLED_ID else ''}.json", stat)
        # Its name doesn't end in .json, so that a player passes it on byte for byte: the reply above has its digest.
        answers[f"artifact.read_range {id}"] = write(f"page/{'front-page.html' if name == 'page' else 'files.txt'}", content)
    about = json.loads(sample("artifact-reader-v1.1/get-agent-project-phone.json", "reply"))
    about["result"].update(artifact_id=PAGE_ID, byte_count=len(data), created_at=START - HOUR + 150 * SECOND,
                           digest=hashlib.sha256(data).hexdigest(), mime="text/html", owner_agent_id=cedar.id,
                           project_id=cedar.project["id"], title=ARTIFACT)
    answers[f"artifact.get {PAGE_ID}"] = write("page/about.json", about)
    bundle = sample("page-bundle-ask-v1.1/artifact-entry.json", "reply")
    bundle["result"].update(bundle=BUNDLE_ID, bytes=len(data), entry=entry, files=1, omitted=[], reused=True)
    answers[f"page.bundle {PAGE_ID}"] = write("page/bundle.json", bundle)
    begin(answers=answers)


# ---------------------------------------------------------------------------------------------------------------------------
# The chats, each as one list
# ---------------------------------------------------------------------------------------------------------------------------

NUMBERS = "0-numbers"
# Where something stands that isn't in the list yet: below everything that is, the running step above the growing words.
RUNS_AT, GROWS_AT = "y", "z"


def notice(entries, **more):
    """What a watch says. Only the versions of the entries count: demo-world/alfonso/README.md says why `asOf` and `after` are 0."""
    return {"log": "demo", "asOf": 0, "after": 0, "atMs": "@now", "view": "full", "entries": entries, **more}


EVERY_KIND = {entry["id"]: entry for entry in sample("chat-list-draft-11/every-kind.json", "entries")}
WITH_WORDS = {entry["id"]: entry for entry in sample("chat-list-draft-11/plain-text.json", "entries")}


def entry(like, id, at, place="@id", **more):
    new = copy.deepcopy(like)
    new.update(id=id, message=id, atMs=at, ordinal="@n", place=place, rev="@count", **more)
    return new


def you(id, at, text, **more):
    new = entry(EVERY_KIND["m1"], id, at, **more)
    new["content"]["text"] = text
    new["content"]["parts"][0]["text"] = text
    if more.get("turn", "") is None:
        new.pop("turn")
    return new


def words(id, at, text, **more):
    new = entry(WITH_WORDS["m8#k0"], id, at, **more)
    new["content"].update(text=text)
    new["content"]["step"]["completedAtMs"] = at
    return new


def view_pin(tool):
    """The name of the view that words a tool's lines."""
    if tool == "web_search":
        return next(pin for pin in sample("phone-reader-search-views-v3/01-views.json", "result", "views")
                    if pin.startswith("tp1:web_search:"))
    return f"tp1:{tool}:{digest('view', tool)}:1"


def call_key(key, step):
    return f"{FONSO[key].session}:{step}"


def call_content(key, step, at, ends=None):
    tool, _, _, what, given, result = STEPS[step]
    content = copy.deepcopy(WITH_WORDS["m2#ccall_run"]["content"])
    for member in ("rode", "resultMessage"):
        content.pop(member)
    record = {"query": what, "results": 2, "provider": "web"} if tool == "web_search" else {"action": step, "title": what}
    content.update(arguments=json.dumps(given, ensure_ascii=False), callId=f"call_{step}", callKey=call_key(key, step), input=given,
                   partIndex=0, schemaPin=view_pin(tool), startedAtMs=at, tool=tool)
    if ends is None:
        for member in ("finishedAtMs", "outputBytes", "step"):
            content.pop(member)
        content["start"] = record
    else:
        content.update(finishedAtMs=ends, outputBytes=len(result.encode()), detail=False,
                       record={**record, "durationMs": ends - at, "outcome": "success"})
        content["step"]["completedAtMs"] = at
    return content


def call(key, step, at, ends=None, **more):
    id = f"{key}-{step}"
    new = entry(WITH_WORDS["m2#ccall_run"], id, at, **more)
    new.update(part="0", content=call_content(key, step, at, ends))
    if ends is None:
        new["state"] = "running"
        new.pop("ordinal")
    return new


def turn(key, name):
    return f"run-{key}-{name}"


def step_done(key, step, at):
    """The step Cedar did last, as it stands in the list."""
    ends = {"puts": START + CEDAR_TRIES, "tries": START + CEDAR_DONE}[step]
    return write(f"chats/{key}/{step}.json", call(key, step, at, ends, turn=turn(key, "2")))


def says(key, name, text, id="@id", turn_name=None):
    return write(f"chats/{key}/{name}.json", words(id, "@now", text, turn=turn(key, turn_name or name)))


def chat_state(key, works, running=None):
    """The chat's own state. It changes, so it can't stand in the list."""
    content = sample("chat-list-draft-11/chat-states.json", "working" if works else "done")
    content.pop("running", None)
    content.pop("messageTool")
    content.pop("attachments")
    content.update(acceptedModalities=[], acceptsAttachments=False, incarnation=RUN[:16], harness=HARNESS,
                   activity={"atMs": "@now" if works and running is None else SINCE[key], "state": "busy" if works else "idle"},
                   lastRun={"runId": turn(key, "now"), "state": "active" if works else "completed"},
                   sender={"interrupt": False, "modes": ["steer", "idle_start"]})
    if running:
        content["running"] = {**running["content"], "id": running["id"]}
    return {**EVERY_KIND["chat"], "content": content, "rev": "@count"}


def chat_now(key):
    """The second notice of a chat's opening: what isn't in the list."""

    def build(does, story=None):
        running = None
        if key == "cedar" and story != "done":
            at = START - 2 * MINUTE if story == "puts" else START + CEDAR_TRIES
            running = call(key, story, at, place=RUNS_AT, turn=turn(key, "2"))
        entries = [chat_state(key, does == "replies" or running is not None, running)]
        return notice(([running] if running else []) + entries)

    axes = [replies(key)] + ([CEDAR] if key == "cedar" else [])
    return states(f"chats/{key}/now", axes, build)


def whole_calls(key, wanted):
    """What a step's page reads: each step with everything it was given and gave back."""
    reply = sample("phone-reader-tool-output-v1/01-text.json")
    like = reply["result"]["messages"][0]
    messages = []
    for number, (step, at) in enumerate(wanted, 1):
        tool, _, _, _, given, result = STEPS[step]
        message = copy.deepcopy(like)
        message.update(messageId=f"{key}-{step}", ordinal=number, blockSummaries=[tool], createdAtMs=at, completedAtMs=at)
        message["parts"][0].update(arguments=given, callId=f"call_{step}", callKey=call_key(key, step), content=result, tool=tool,
                                   outputBytes=len(result.encode()), startedAtMs=at, finishedAtMs=at + 4 * SECOND)
        message["toolCalls"][0].update(arguments=json.dumps(given, ensure_ascii=False), callId=f"call_{step}", name=tool,
                                       callKey=call_key(key, step), outputBytes=len(result.encode()))
        messages.append(message)
    reply["result"].update(acceptedModalities=[], acceptsAttachments=False, messages=messages)
    return reply


def growing(key, number, text, then):
    """A reply that comes in pieces. Until it's finished it stands below everything, and then it gets its place in the list."""
    id = f"{key}-reply-{number}"
    pieces = text.split(" ")
    ends = [*range(PIECE_WORDS, len(pieces), PIECE_WORDS), len(pieces)]
    for piece, end in enumerate(ends[:-1]):
        written = words(id, "@now", " ".join(pieces[:end]), place=GROWS_AT, turn=turn(key, f"reply-{number}"))
        written["state"] = "writing"
        written.pop("ordinal")
        written["content"].pop("step")
        file = write(f"chats/{key}/reply-{number}-{piece + 1:02}.json", notice([written]))
        then.append({"after": THINKS + piece * PIECE, "notices": {chat_watch(key): [file]}})
    final = says(key, f"reply-{number}", text, id=id)
    then.append(rests(key, THINKS + len(ends[:-1]) * PIECE, final))


def works(key, after=0):
    return {"after": after, "makes": [f"{key} replies"], "tells": [chat_watch(key), FLEET_WATCH]}


def rests(key, after, *added):
    return {"after": after, "ends": [f"{key} replies"], "adds": {key: list(added)}, "tells": [chat_watch(key), FLEET_WATCH]}


def chats():
    names.update({"session.chat_watch": "session", "session.chat_read": "session", "session.enqueue_user_message": "session",
                  "session.details": "session", "session.transcript_page": "session"})
    # Every message gets its place from the number of its id. This list only uses up the first hundred numbers, because places are
    # compared letter by letter: 99 would stand behind 100. An app that plays the world fills the lists in the order of their names, so this one has
    # to be the first.
    lists[NUMBERS] = [write("chats/number.json", "@id")] * 100
    accepted = sample("phone-reader-broca-sends-v1/04-send-receipt.json")
    accepted["result"].update(clientMessageId="@clientMessageId", effectId="app-" + digest("effect"))
    accepted = write("chats/accepted.json", accepted)
    message = write("chats/you.json", you("@clientMessageId", "@now", "@text", turn=None))
    later = {}
    answers, opens = {}, {}
    for key, fonso in FONSO.items():
        lists[key] = []
        calls = []
        number = 0
        for at, (ago, who, what) in enumerate(CHATS[key], 1):
            number += who == "you"
            when, id, its = START - ago, f"{key}-{at:02}", {"turn": turn(key, number)}
            if who == "you":
                body = you(id, when, what, **its)
            elif who == "says":
                body = words(id, when, what.replace("(PAGE)", f"({PAGE_ID})"), **its)
            else:
                body = call(key, what, when, when + 4 * SECOND, **its)
                calls.append((what, when))
            lists[key].append(write(f"chats/{key}/{at:02}.json", body))

        whole = write(f"chats/{key}/list.json", notice(f"@list.{key}", stretches=[{}]))
        opens[chat_watch(key)] = [whole, chat_now(key)]
        answers[f"session.chat_read {fonso.session}"] = write(
            f"chats/{key}/read.json", {"result": notice(f"@list.{key}", stretches=[{}])})
        about = sample("phone-reader-broca-sends-v1/06-session-details-after-send.json")
        about["result"] = {"incarnation": RUN[:16], "sender": {"interrupt": False, "modes": ["steer", "idle_start"]}}
        answers[f"session.details {fonso.session}"] = write(f"chats/{key}/about.json", about)
        if key == "cedar":
            more = {"puts": [], "tries": [("puts", START - 2 * MINUTE)],
                    "done": [("puts", START - 2 * MINUTE), ("tries", START + CEDAR_TRIES)]}
            answers[f"session.transcript_page {fonso.session}"] = states(
                "chats/cedar/steps", [CEDAR], lambda story, calls=calls: whole_calls("cedar", calls + more[story]))
        else:
            answers[f"session.transcript_page {fonso.session}"] = write(f"chats/{key}/steps.json", whole_calls(key, calls))

        for number, text in enumerate(REPLIES[key], 1):
            then = [works(key)]
            growing(key, number, text, then)
            change(f"session.enqueue_user_message {fonso.session}", accepted, nth=number, adds={key: [message]},
                   tells=[chat_watch(key)], then=then)
        later[key] = says(key, "reply-later", LATER)
        change(f"session.enqueue_user_message {fonso.session}", accepted, adds={key: [message]}, tells=[chat_watch(key)],
               then=[works(key), rests(key, 2 * THINKS, later[key])])

    views = {view_pin("web_search"): sample("phone-reader-search-views-v3/01-views.json", "result", "views", view_pin("web_search"))}
    for tool in dict.fromkeys(step[0] for step in STEPS.values() if step[0] != "web_search"):
        cases = [{"kind": "edit" if tool == "edit" else "read", "now": now, "verb": verb, "what": {"field": "title"},
                  "when": {"field": "action", "is": [step]}}
                 for step, (its, now, verb, *_) in STEPS.items() if its == tool]
        # How a folded list counts these steps: "Read 1 page", "Put 1 list on the page".
        for case in cases:
            one, many = ("list on the page", "lists on the page") if case["when"]["is"] == ["puts"] else ("page", "pages")
            case.update(one=one, many=many, same="title")
        views[view_pin(tool)] = {"provider": "demo", "reads": [], "templateRevision": 1, "summary": cases,
                                 "recordSchema": {"name": f"demo.{tool}", "revision": 1,
                                                  "fields": {"action": "code", "title": "label"}}}
    plan = sample("phone-reader-request-context-v2/01-opencode2-in-force.json")
    like = plan["result"]["tools"][0]
    plan["result"].update(newestStep={"atMs": START - HOUR}, system={"text": "You help the person in this demo."}, tools=[
        {**like, "name": tool, "description": says_, "provider": "demo", "tokens": {"count": 40, "exact": False}} for tool, says_ in (
            ("web_search", "Searches the web."), ("webfetch", "Reads a page on the web."), ("read", "Looks at a page of the site."),
            ("edit", "Changes a page of the site."), ("preview", "Shows a page on a screen of any size."))])
    begin(answers={
        **answers,
        "display.views": write("chats/views.json", {"result": {"views": views}}),
        "session.request_context": write("chats/tools.json", plan),
    }, opens=opens)


# ---------------------------------------------------------------------------------------------------------------------------
# The question and the approval
# ---------------------------------------------------------------------------------------------------------------------------


def question(answer="open", thread="silent", kept="here"):
    fonso = FONSO["juniper"]
    row = sample("desktop-operator-v1/ask-list-pending-for-user.json", "reply", "result", 0)
    row.pop("asOf")
    row.update(QUESTION, requestID=ASK, askerAgentID=fonso.id, askerSessionID=fonso.session, askedAt=SINCE["juniper"], revision=1,
               answerPhotos=False, blocking=True, deliver="phone", options=[{"label": LATER_TRAIN}, {"label": EARLIER_TRAIN}],
               defaultDecision=LATER_TRAIN)
    if thread == "asked":
        row["thread"] = "@list.thread"
    if kept == "kept" and answer == "open":
        row["kept_for_later"] = {"at_ms": "@now", "note": "@note"}
    if answer == "left":
        row.update(canceledAt="@now", resolution="dismissed", resolutionAtMs="@now")
    elif answer != "open":
        row.update(answer={"later": LATER_TRAIN, "earlier": EARLIER_TRAIN, "own": "@answer"}[answer], answeredAt="@now",
                   answeredAtMs="@now", answeredBy="operator:phone")
    return row


def the_question():
    names.update({"ask.get": "requestID", "ask.persist_answer": "requestID", "ask.keep_for_later": "id",
                  "ask.request_clarification": "requestID", "ask.resolve_user_ask_checked": "requestID"})
    lists["thread"] = []
    asked, kept = {"silent": [], "asked": ["question asked back"]}, {"here": [], "kept": ["question kept"]}
    gone = {"open": [], "gone": [fact for facts in ANSWERS.values() for fact in facts]}

    def pending(answer, thread, kept):
        rows = [{**question("open", thread, kept), "asOf": {"incarnation": RUN, "seq": "@count"}}] if answer == "open" else []
        return {"result": rows}

    begin(answers={
        "ask.list_pending_for_user": states("question/list", [gone, asked, kept], pending),
        f"ask.get {ASK}": states("question/page", [ANSWERS, asked, kept], lambda *state: {"result": question(*state)}),
    }, opens={ASK_WATCH: [write("question/changed.json", resync())]})

    everybody = [ASK_WATCH, FLEET_WATCH, BOARD_WATCH]
    again = sample("desktop-operator-v1/ask-persist-answer-single-choice.json", "reply")
    again["result"].update(alreadyAnswered=True, request={**again["result"]["request"], **question("own")})
    for answer in ("later", "earlier", "own"):
        reply = copy.deepcopy(again)
        reply["result"].update(alreadyAnswered=False, request={**reply["result"]["request"], **question(answer)})
        change(f"ask.persist_answer {ASK}", write(f"question/answered-{answer}.json", reply), nth=1,
               when={"later": {"answer": LATER_TRAIN}, "earlier": {"answer": EARLIER_TRAIN}}.get(answer), makes=[f"juniper {answer}"],
               tells=everybody, then=[works("juniper", 700), rests("juniper", ANSWERS_AFTER, says("juniper", answer, ANSWERED[answer]))])
    change(f"ask.persist_answer {ASK}", write("question/answered-again.json", again))

    left = sample("ask-dismiss-checked-v1/dismiss-never-edited-at-1.json", "reply")
    left["result"]["request"] = question("left")
    left = write("question/left.json", left)
    change(f"ask.resolve_user_ask_checked {ASK}", left, nth=1, makes=["juniper left"], tells=everybody,
           then=[works("juniper", 700), rests("juniper", ANSWERS_AFTER, says("juniper", "left", ANSWERED["left"]))])
    change(f"ask.resolve_user_ask_checked {ASK}", left)

    change(f"ask.keep_for_later {ASK}", write("question/not-kept.json", {"result": {"id": ASK, "kept_for_later": None}}),
           when={"note": None}, ends=["question kept"], tells=[ASK_WATCH])
    change(f"ask.keep_for_later {ASK}",
           write("question/kept.json", {"result": {"id": ASK, "kept_for_later": {"at_ms": "@now", "note": "@note"}}}),
           makes=["question kept"], tells=[ASK_WATCH])

    # Asking back doesn't answer the question.
    asks = write("question/asked.json", {"who": "user", "text": "@requestText", "atMs": "@now"})
    says_back = write("question/said.json", {"who": "agent", "text": ASKED_BACK, "atMs": "@now"})
    change(f"ask.request_clarification {ASK}", write("question/thread.json", {"result": {"requestID": ASK, "thread": "@list.thread"}}),
           makes=["question asked back"], adds={"thread": [asks]}, tells=[ASK_WATCH],
           then=[{"after": ANSWERS_AFTER, "adds": {"thread": [says_back]}, "tells": [ASK_WATCH]}])


def card(decided="open"):
    fonso = FONSO["maple"]
    record = sample("consent-no-expiry-v1/no-deadline-phone-get-reply.json", "result")
    record.update(elicitationId=CARD, createdAtMs=SINCE["maple"], title=APPROVAL["title"], prompt=STATUS["maple"]["open"],
                  facts=[{"label": label, "value": value} for label, value in APPROVAL["facts"]], materialDamage=False,
                  # An app may fold the facts away, and nobody should send a letter without seeing where it goes.
                  preview={"label": "Text", "text": "\n".join(f"{label}: {value}" for label, value in APPROVAL["facts"])
                           + "\n\n" + APPROVAL["text"]}, requesterName="Mail", scope={},
                  subject={"agentId": fonso.id, "headAgentId": fonso.id, "label": fonso.name},
                  target={"kind": "service", "label": "Mail"},
                  options=[{"effect": "grant", "id": "approve", "label": APPROVAL["allow"]},
                           {"effect": "decline", "id": "deny", "label": APPROVAL["deny"]}])
    if decided != "open":
        record.update(state="answered", answeredAtMs="@now", answeredChoiceId="approve" if decided == "sent" else "deny")
    return record


def the_approval():
    names.update({"consent.get": "elicitationId", "consent.answer": "elicitationId"})
    gone = {"open": [], "gone": ["maple sent", "maple kept"]}

    def pending(state):
        return {"result": {"records": [card()] if state == "open" else [], "revision": f"pending-v1:{1 if state == 'open' else 2}:{RUN}"}}

    begin(answers={
        "consent.list_pending": states("approval/list", [gone], pending),
        f"consent.get {CARD}": states("approval/card", [MAPLE], lambda state: {"result": card(state)}),
    }, opens={CARD_WATCH: [write("approval/changed.json", sample("consent-watch-pending-v1/live-01-reread.json"))]})
    for decided, choice in (("sent", "approve"), ("kept", "deny")):
        reply = sample("gmail-send-card-served-v2/phone-answer.json", "reply")
        reply["result"].update(alreadyAnswered=False, elicitation=card(decided), ok=True)
        change(f"consent.answer {CARD}", write(f"approval/{decided}.json", reply), nth=1, when={"choiceId": choice},
               makes=[f"maple {decided}"], tells=[CARD_WATCH, FLEET_WATCH, BOARD_WATCH],
               then=[works("maple", 700), rests("maple", ANSWERS_AFTER, says("maple", decided, DECIDED[decided]))])
        again = copy.deepcopy(reply)
        again["result"]["alreadyAnswered"] = True
        change(f"consent.answer {CARD}", write(f"approval/{decided}-again.json", again), when={"choiceId": choice})


# ---------------------------------------------------------------------------------------------------------------------------
# The room, the notice and the pages of the menu
# ---------------------------------------------------------------------------------------------------------------------------


def member(key):
    if key == "you":
        return {"harness": "ck-operator", "sessionId": "operator"}
    return {"harness": HARNESS, "sessionId": FONSO[key].session}


def post(key, seq, text, at, id):
    event = sample("desktop-operator-v1/rooms-read-shared-committed-a.json", "reply", "result", "events", 1 if key == "you" else 0)
    author = {**member(key), "kind": "member"}
    if key != "you":
        author["agentId"] = FONSO[key].id
    event.update(author=author, createdAt=at, eventId=id, roomId=ROOM_ID, seq=seq)
    event["body"].update(text=text, sendId=id if key == "you" else None)
    for member_ in ("requestFingerprint", "operatorDevice"):
        event["body"].pop(member_, None)
    return event


def the_room():
    names.update({"rooms.read_for_user": "roomId", "rooms.posts_watch": "roomId", "rooms.post": "roomId", "rooms.mark_read": "roomId",
                  "rooms.signal": "roomId"})
    lists["room"] = [write(f"room/{number:02}.json", post(key, number, text, START - ago, f"ev-{number}"))
                     for number, (ago, key, text) in enumerate(POSTS, 1)]
    last = START - POSTS[-1][0]
    row = sample("desktop-operator-v1/rooms-list-for-user.json", "reply", "result", "rooms", 0)
    room = row["room"]
    room.update(roomId=ROOM_ID, title=ROOM, createdAt=START - 2 * DAY, stateChangedAt=START - 2 * DAY, updatedAt=last,
                startDeadlineAt=START - 2 * DAY + 30 * MINUTE, createdBy=member("cedar"))
    row.update(headSeq="@count", memberCount=4, unreadCount=0, mentionCount=0, lastActivityAt=last)

    read = sample("desktop-operator-v1/rooms-read-shared-committed-a.json", "reply")
    snapshot = read["result"]["snapshot"]
    like = snapshot["members"][0]
    snapshot.update(room=room, headSeq="@count", enteredMembers=[member(key) for key in (*FONSO, "you")], members=[
        {**like, "identity": member(key), "displayName": FONSO[key].name if key in FONSO else "You",
         "role": "chair" if key == "cedar" else "human" if key == "you" else "member", "roomId": ROOM_ID,
         "createdAt": START - 2 * DAY, "updatedAt": START - 2 * DAY, **({"agentId": FONSO[key].id} if key in FONSO else {})}
        for key in ("cedar", "juniper", "maple", "you")])
    read["result"].update(events="@list.room", servedSeq="@count")
    changed = sample("desktop-operator-v1/rooms-posts-watch-pending.json", "notice")
    changed.update(events="@list.room", pending=[], servedSeq="@count")
    marked = {"result": {**sample("rooms-operator-read-v1/mark-read.json", "reply"), "roomId": ROOM_ID, "readSeq": "@count",
                         "lastSeq": "@count", "unreadCount": 0, "mentionCount": 0}}
    begin(answers={
        "rooms.list_for_user": write("room/list.json", {"result": {"rooms": [row]}}),
        f"rooms.read_for_user {ROOM_ID}": write("room/read.json", read),
        f"rooms.mark_read {ROOM_ID}": write("room/marked.json", marked),
    }, opens={
        "rooms.watch_for_user": [write("room/list-changed.json", resync())],
        ROOM_WATCH: [write("room/changed.json", changed)],
    })
    accepted = write("room/accepted.json", {"result": {"eventId": "@sendId", "roomId": ROOM_ID, "state": "committed"}})
    mine = write("room/you.json", post("you", "@count", "@text", "@now", "@sendId"))
    for number, (key, text) in enumerate(ROOM_ANSWERS, 1):
        answer = write(f"room/answer-{number}.json", post(key, "@count", text, "@now", "@id"))
        change(f"rooms.post {ROOM_ID}", accepted, nth=1 if number == 1 else None, adds={"room": [mine]},
               tells=[ROOM_WATCH, "rooms.watch_for_user"],
               then=[{"after": ROOM_ANSWERS_AFTER, "adds": {"room": [answer]}, "tells": [ROOM_WATCH, "rooms.watch_for_user"]}])
    event = next(event for event in sample("rooms-operator-v1/lifecycle/committed-signal-agree-timeline.json", "reply", "events")
                 if event["kind"] == "signal")
    event.update(author={**member("you"), "kind": "member"}, createdAt="@now", eventId="@sendId", roomId=ROOM_ID, seq="@count",
                 targetSeq="@seq", body={"beatSeq": "@seq", "kind": "@kind", "note": None, "sendId": "@sendId", "targetSeq": "@seq"})
    change(f"rooms.signal {ROOM_ID}", accepted, adds={"room": [write("room/signal.json", event)]}, tells=[ROOM_WATCH])


def the_notice():
    key, title, ago = NOTICE
    fonso = FONSO[key]
    listed = sample("notice-app-v1/notice-app.json", "samples", 0, "reply")
    row = listed["result"]["notices"][0]
    until = {"day": START + DAY, "week": START + 7 * DAY, "always": None}

    def build(state, mute):
        reply = copy.deepcopy(listed)
        new = {**row, "id": 1, "createdAt": START - ago, "updatedAt": START - ago, "key": None, "muted": mute != "heard",
               "senderId": fonso.id, "senderName": fonso.name, "title": title, "state": state,
               "readAt": START if state == "read" else None}
        reply["result"]["notices"] = [] if state == "gone" else [new]
        reply["result"]["mutes"] = [] if mute == "heard" else [muted(mute)]
        return reply

    def muted(how):
        return {**sample("notice-app-v1/notice-app.json", "samples", 3, "reply", "result"), "senderId": fonso.id,
                "senderName": fonso.name, "prefix": None, "until": until[how]}

    mutes = {"heard": [], **{how: [f"notice muted {how}"] for how in until}}
    begin(answers={"notice.list": states("notices/list", [NOTICE_STATES, mutes], build)},
          opens={NOTICE_WATCH: [write("notices/changed.json", resync())]})
    here = {"noticeId": 1}
    change("notice.read", write("notices/read.json", {"result": {"id": 1, "state": "read"}}), when=here, makes=["notice read"],
           tells=[NOTICE_WATCH, FLEET_WATCH])
    # `instead` is read from the start, and its first name that is true now decides. A dismissed notice was read before, so
    # "gone" stands before "read".
    change("notice.dismiss", write("notices/gone.json", {"result": {"id": 1, "state": "dismissed"}}), when=here,
           ends=["notice read"], makes=["notice gone"], tells=[NOTICE_WATCH, FLEET_WATCH])
    for how, duration in (("day", "1d"), ("week", "7d"), ("always", "forever")):
        change("notice.mute", write(f"notices/muted-{how}.json", {"result": muted(how)}), when={**here, "duration": duration},
               ends=[f"notice muted {other}" for other in until if other != how], makes=[f"notice muted {how}"], tells=[NOTICE_WATCH])
    change("notice.unmute", write("notices/heard.json", {"result": {"muteId": 1}}), ends=[f"notice muted {how}" for how in until],
           tells=[NOTICE_WATCH])


def the_menu():
    maple = FONSO["maple"]

    # The computer: this app is known there, and what it may do.
    proof = next(case["reply"] for case in sample("android-proof-vectors-v1.1/own-proof-read.json", "cases") if case["id"] == "accepted")
    may = sample("device-access-v1/own-release-phone.json", "cases", 0, "body")
    like = may["modules"][0]
    may["modules"] = [{**like, "module": name.lower(), "display_name": name, "groups": [],
                       "operations": [{**like["operations"][0], "name": name.lower(), "title": name, "description": what}]}
                      for name, what in PHONE_MAY]

    # The automation. It ran two hours ago, whatever time it is: a world can't know when the person's morning was.
    ran = START - 2 * HOUR
    overview = sample("flows-phone-v1/overview-own-cron.json")
    flow = overview["flows"][0]
    schedule = {"repeats": True, "schedule": {"cron": "30 7 * * *", "tz": "Europe/Lisbon"}}
    flow.update(flow_id=FLOW_ID, title=AUTOMATION["title"], purpose=AUTOMATION["purpose"], owner=maple.id, trigger="every day at 07:30",
                when=schedule, last_run={"at_ms": ran, "outcome": "succeeded"},
                # The example has no answer for a pause or a removal, so its page offers neither.
                allowed_actions=[])
    overview.update(as_of_ms=START, flows=[flow])
    page = sample("flows-phone-v1/details.json")
    page.update(flow)
    page["installs"][0].update(decided_at_ms=START - 20 * DAY, requested_at_ms=START - 20 * DAY, requested_by=maple.id)
    page["manifest"] = {"id": FLOW_ID, "title": AUTOMATION["title"], "purpose": AUTOMATION["purpose"], "version": 1,
                        "explanation": AUTOMATION["explanation"], "ops": [], "sinks": [], "trigger": {"schedule": schedule["schedule"]}}
    page["runs"] = [{"run_id": f"run-{number + 1}", "trigger": "schedule", "admitted_at_ms": ran - number * DAY,
                     "ended_at_ms": ran - number * DAY + 9 * SECOND, "outcome": "succeeded", "error": None, "error_kind": None}
                    for number in range(5)]

    # Quotas: one account.
    quotas = sample("quota-wire-v4/usage-get-merged.json")
    account = quotas["result"][0]
    account.pop("savedResets")
    account.update(account="you@example.com", accountInfo={"email": "you@example.com"}, credentialRef="sign-in", fetchedAt=moment(START - MINUTE),
                   usage={"primary": {"usedPercent": 10.0, "windowMinutes": 300, "resetsAt": moment(START + 3 * HOUR)},
                          "secondary": {"usedPercent": 33.0, "windowMinutes": 10_080, "resetsAt": moment(START + 4 * DAY)}})

    # Spending: no limits, nothing spent.
    spending = sample("budget-fleet-v1.4/status-same.reply.json")
    period = {"estimated_nanos": 0, "held_nanos": 0, "priced_nanos": 0, "reached": False}
    spending["result"].update(alfonso={}, alfonso_default={}, project={}, sign_in={}, media=[], time_zone="Europe/Lisbon",
                              overall={"day": {**period, "resets_at_ms": START + 9 * HOUR},
                                       "month": {**period, "resets_at_ms": START + 12 * DAY}},
                              status_revision=1)
    # One computer has no others to share its spending with.
    for shared in ("computers", "mirror_lag_ms", "synced_at_ms", "when_unreachable"):
        spending["result"].pop(shared)

    # Two services and their sign-ins, both used by Maple.
    signed_in = sample("manage-phone-v1/cases.json", "connectors_list", "reply", "body")
    like = next(row for row in signed_in["result"]["rows"] if row["id"] == "antigravity:google:manage-condition")
    for member_ in ("condition", "fusiform_provider_id", "category", "label"):
        like.pop(member_)
    services = sample("connections-app-v1/phone-overview.json", "reply", "body")
    link = next(row for row in services["connections"] if row["connection_id"] == "brave")
    rows, links, answers = [], [], {}
    names.update({"policies.list": "connection_id", "audit.list": "connection_id"})
    for id, name, email in SERVICES:
        credential, access = f"account:{id}", f"access-{id}"
        rows.append({**like, "id": credential, "incarnation": digest("incarnation", id)[:32], "name": name, "label": email,
                     "category": "communication" if id == "mail" else "other", "added_at_ms": START - 40 * DAY, "groups": [],
                     "permissions": [access], "permission_labels": [{"id": access, "label": maple.name}]})
        links.append({**link, "connection_id": id, "app_key": id, "name": name, "account": email, "credential": credential})
        policy = {"calendar": {"action": "read", "action_label": "read", "title": "Read the calendar", "default": "ask_first",
                               "in_force": "ask_first", "label": "Fonsos ask before they read the calendar", "setting": None,
                               "targets": []},
                  "mail": {"action": "send", "action_label": "send", "title": "Send mail", "default": "ask_first",
                           "in_force": "ask_first", "label": "Fonsos ask before they send mail", "setting": None,
                           "targets": []}}[id]
        rules = [] if id == "mail" else [{
            "action": "read", "action_label": "read", "title": "Read the calendar", "effect": "allow", "id": "rule-calendar",
            "holder": {"kind": "agent", "agent_id": maple.id}, "scope_label": f"{maple.name} may read the calendar"}]
        answers[f"policies.list {id}"] = write(f"menu/rules-{id}.json", {"policies": [policy], "rules": rules})
        answers[f"audit.list {id}"] = write(f"menu/history-{id}.json", {"entries": [], "next_cursor": None})
    signed_in["result"].update(rows=rows, computer=f"fed-computer:{BOX}", version="1", watch=False)
    services.update(bots=[], connections=links, search=[], digest="sha256:" + digest("services"))

    # One standing permission. It can be taken back.
    permissions = sample("permissions-v1/served-list-two-providers.json", "reply")
    grants = permissions["modules"][0]
    subject, scope = CALENDAR_ACCESS
    grants["grants"][0].update(id="calendar", agent_id=maple.id, holder={"kind": "agent", "agent_id": maple.id},
                               granted_at_ms=START - 12 * DAY, module="calendar", scope="read", scope_label=scope, subject_label=subject)
    grants.update(module="calendar")

    def allowed(state):
        if state == "ended":
            return {"result": {"modules": [{**grants, "grants": []}], "version": digest("permissions", 2)}}
        return {"result": {"modules": [grants], "version": digest("permissions", 1)}}

    # The computer itself, and the phone that looks at it.
    studio = hashlib.sha256(bytes.fromhex(KEY)).hexdigest()[:32]
    devices = {
        "computer": {"fingerprint": studio, "name": COMPUTER_NAME}, "phone": "@phone", "main": {"fingerprint": studio, "name": COMPUTER_NAME},
        "devices": [{"class": "phone", "fingerprint": "@phone", "name": "Pocket phone",
                     "pairing_id": "00000000-0000-4000-8000-000000000022:0", "connected": True, "can": {"unpair": "self"}}],
        "missing_links": [], "served_at_ms": "@now"}

    begin(answers={
        "callosum.own_proof_read": write("menu/proof.json", proof),
        "callosum.computer_page_read": write("menu/computer-devices.json", devices),
        "callosum.own_declared_operations_read": write("menu/phone.json", may),
        "flow.overview": write("menu/automations.json", {"result": overview}),
        "flow.details": write("menu/automation.json", {"result": page}),
        "flow.templates": write("menu/templates.json", {"result": {"templates": []}}),
        "usage.get": write("menu/quotas.json", quotas),
        "spend.limits.status": write("menu/spending.json", spending),
        "spend.limits.events": write("menu/spending-history.json", {"result": {"rows": [], "through": "c0"}}),
        "connectors.list": write("menu/sign-ins.json", signed_in),
        "connections.overview": write("menu/services.json", services),
        "secret.home": write("menu/secrets-here.json", {"result": {"home": True, "home_member_id": None}}),
        "secret.phone_keys_register": write("menu/secrets-known.json", {"result": {"status": "stored"}}),
        "secret.list": write("menu/secrets.json", {"result": {"secrets": []}}),
        "permissions.list_all": states("menu/permissions", [{"holds": [], "ended": ["calendar ended"]}], allowed),
        **answers,
    }, opens={
        "callosum.own_declared_operations_watch": [write("menu/phone-changed.json", may)],
        "usage.watch": [],
        "spend.limits.subscribe": [],
    })
    change("permissions.revoke", write("menu/revoked.json", {"result": sample("permissions-v1/revoke-revoked.json", "reply")}),
           when={"module": "calendar", "id": "calendar"}, makes=["calendar ended"])


# ---------------------------------------------------------------------------------------------------------------------------
# Putting it together
# ---------------------------------------------------------------------------------------------------------------------------


def moments():
    """The names of all members that hold a moment. A player moves each member of such a name, so none may hold anything else."""
    near = range(START - 400 * DAY, START + 400 * DAY)
    found, others = set(), {}

    def is_moment(value):
        if isinstance(value, str):
            try:
                return datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ") and True
            except ValueError:
                return False
        return isinstance(value, int) and not isinstance(value, bool) and value in near

    def look(value, file):
        if isinstance(value, dict):
            for name, member_ in value.items():
                if is_moment(member_):
                    found.add(name)
                elif member_ is not None and not isinstance(member_, (dict, list)) and not str(member_).startswith("@"):
                    others.setdefault(name, f"{file}: {member_!r}")
                look(member_, file)
        elif isinstance(value, list):
            for one in value:
                assert not is_moment(one), f"{file} has a moment in a list"
                look(one, file)

    for name, data in files.items():
        if name.endswith(".json"):
            look(json.loads(data), name)
    wrong = {name: others[name] for name in found if name in others}
    assert not wrong, f"these names hold a moment in one place and something else in another: {wrong}"
    return sorted(found)


def main():
    folder = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else HERE / "alfonso"
    fonsos()
    pages()
    front_page()
    chats()
    the_question()
    the_approval()
    the_room()
    the_notice()
    the_menu()
    assert min(lists) == NUMBERS
    # The room's first posts have the numbers 1 to len(POSTS). Later posts take the number of steps so far (`@count`), which must
    # be higher than those by the time somebody can write one.
    assert len(steps) > len(POSTS), "the room's numbers would run into each other"
    index = {
        "mark": "alfonso-demo-world-v1",
        "format": 3,
        "starts_at": START,
        "still_at": STILL,
        "delay": DELAY,
        "clock": "now",
        "moments": moments(),
        "names": dict(sorted(names.items())),
        "computers": [{"id": COMPUTER, "key": KEY, "name": COMPUTER_NAME, "box": BOX}],
        "lists": {COMPUTER: lists},
        "steps": steps,
        "changes": changes,
        "instead": dict(sorted(instead.items())),
        "posts": [],
    }
    readme = folder / "README.md"
    kept = readme.read_bytes() if readme.exists() else None
    shutil.rmtree(folder, ignore_errors=True)
    for name, data in files.items():
        path = folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
    (folder / "index.json").write_text(json.dumps(index, ensure_ascii=False, indent=1) + "\n")
    # The apps' tests can't run this script. They compare these digests, the script's own among them, so a changed text without a
    # new folder is noticed as well as a file that was changed by hand.
    sums = {name: digest_of(data) for name, data in files.items()}
    sums["index.json"] = digest_of((folder / "index.json").read_bytes())
    sums["../make-world.py"] = digest_of(Path(__file__).read_bytes())
    (folder / "SHA256SUMS").write_text("".join(f"{sums[name]}  {name}\n" for name in sorted(sums)))
    if kept is not None:
        readme.write_bytes(kept)
    print(f"{len(files) + 1} files in {folder}")


def digest_of(data):
    return hashlib.sha256(data).hexdigest()


if __name__ == "__main__":
    main()
