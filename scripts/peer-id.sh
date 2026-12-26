#!/usr/bin/env bash
# Resolve a peer between its two encodings, and query the audit log correctly.
#
# A peer has a PUBLIC KEY and a FINGERPRINT, sha256(pubkey_bytes) rendered as hex.
# They share no characters. Different surfaces print different ones: the app's dial
# trace and the fed profile carry the public key, while the daemon's log lines and the
# fed_audit table carry the fingerprint.
#
# The failure this exists to prevent is silent. Querying fed_audit with a public-key
# prefix matches nothing and returns an empty result — not an error — so a live device
# reads as "no calls, ever", which is indistinguishable from a real absence and is
# exactly the wrong answer to act on.
#
#   scripts/peer-id.sh                       list every peer in all three forms
#   scripts/peer-id.sh <name|pubkey|fp>      resolve one, whichever form you hold
#   scripts/peer-id.sh <peer> --calls 30     that peer's audit activity, N minutes
set -euo pipefail

PROFILE="${FED_PROFILE:-$HOME/.config/cortexkit/fed-profile.json}"
STORE="${CALLOSUM_STORE:-$HOME/.local/share/cortexkit/callosum/store.db}"

query="${1:-}"
minutes=""
if [[ "${2:-}" == "--calls" ]]; then minutes="${3:-30}"; fi

python3 - "$PROFILE" "$STORE" "$query" "$minutes" <<'PY'
import hashlib, json, sqlite3, sys

profile_path, store_path, query, minutes = sys.argv[1:5]

with open(profile_path) as handle:
    profile = json.load(handle)

peers = []
for peer in profile.get("peers", []):
    pubkey = peer.get("public_key_hex", "")
    if not pubkey:
        continue
    peers.append({
        "name": peer.get("name", "?"),
        "pubkey": pubkey,
        # The daemon truncates to 32 hex characters wherever it prints this.
        "fingerprint": hashlib.sha256(bytes.fromhex(pubkey)).hexdigest()[:32],
    })

# This host itself is a peer to everyone else, and it is the one most often looked up
# while reading its own logs — so it belongs in the list even though the profile
# describes only remote peers.
try:
    with open(profile.get("device_key_path", "")) as handle:
        own = json.load(handle)["public_key_hex"]
    peers.append({
        "name": "this-mac",
        "pubkey": own,
        "fingerprint": hashlib.sha256(bytes.fromhex(own)).hexdigest()[:32],
    })
except Exception:
    pass

def matches(peer, needle):
    needle = needle.lower()
    return (needle in peer["name"].lower()
            or peer["pubkey"].startswith(needle)
            or peer["fingerprint"].startswith(needle))

selected = [p for p in peers if matches(p, query)] if query else peers
if query and not selected:
    print(f"  no peer matches '{query}' by name, public key, or fingerprint")
    raise SystemExit(1)

for peer in selected:
    print(f"  {peer['name']}")
    print(f"    pubkey      {peer['pubkey']}")
    print(f"    fingerprint {peer['fingerprint']}")

    if not minutes:
        continue
    try:
        connection = sqlite3.connect(f"file:{store_path}?mode=ro", uri=True)
        rows = connection.execute(
            """SELECT tool, COUNT(*) n,
                      MAX(datetime(ts_unix_ms/1000,'unixepoch','localtime')) last
               FROM fed_audit
               WHERE peer_fingerprint LIKE ?
                 AND ts_unix_ms > (strftime('%s','now',?) * 1000)
               GROUP BY tool ORDER BY n DESC""",
            (peer["fingerprint"][:12] + "%", f"-{minutes} minutes")).fetchall()
    except sqlite3.Error as error:
        print(f"    audit unreadable: {error}")
        continue

    if not rows:
        # Stated rather than left blank: an empty result here is a real absence,
        # because the query used the fingerprint the column actually holds.
        print(f"    no calls in the last {minutes} minutes")
    for tool, count, last in rows:
        print(f"    {count:>5}  {tool}  (last {last})")
PY
