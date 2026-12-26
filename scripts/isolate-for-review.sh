#!/usr/bin/env bash
# Stage one committed file as a pending diff, so a comment review sees it alone.
#
# WHY THIS EXISTS. The comment reviewer reads PENDING changes, and it judges a
# diff's comments as a whole: a weak comment sitting beside enough good ones is
# absorbed and reported clean. Measured — the identical weak line flags when it
# is alone and passes when preceded by twelve good lines. So a multi-file commit
# reviewed as one batch is not evidence about any individual file in it, and
# everything already reviewed that way is effectively unreviewed.
#
# This rebuilds a committed file as the only pending change in a scratch repo,
# which is the isolation the reviewer needs. It reads history rather than
# touching the working tree, so it is safe to run against anything.
#
# Usage:
#   scripts/isolate-for-review.sh <path-in-repo> [rev]
#
# Prints the scratch repo path; point the reviewer at that directory.
set -euo pipefail

FILE="${1:?usage: isolate-for-review.sh <path-in-repo> [rev]}"
REV="${2:-HEAD}"

cd "$(dirname "$0")/.."
SOURCE_REPO="$(pwd)"

git -C "$SOURCE_REPO" cat-file -e "$REV:$FILE" 2>/dev/null || {
  echo "error: $FILE does not exist at $REV" >&2
  exit 1
}

SCRATCH="$(mktemp -d -t isolate-review)"
cd "$SCRATCH"
git init -q .
git config user.email "review@localhost"
git config user.name "isolate-for-review"

BASENAME="$(basename "$FILE")"
git -C "$SOURCE_REPO" show "$REV:$FILE" > "$BASENAME"
git add -A
git commit -q -m "the file as committed"

# Emptying it and restoring it makes the whole file a pending ADDITION, so every
# comment in it is in the diff — not just the lines some later commit touched.
: > "$BASENAME"
git add -A
git commit -q -m "emptied, so the restore below is a full-file diff"
git -C "$SOURCE_REPO" show "$REV:$FILE" > "$BASENAME"

ADDED="$(git diff --numstat | awk '{print $1}')"
if [[ "${ADDED:-0}" -eq 0 ]]; then
  echo "error: no pending diff was produced \u2014 the reviewer would see nothing" >&2
  exit 1
fi

echo "$SCRATCH"
echo "  $FILE at $REV: $ADDED lines pending in a scratch repo" >&2
echo "  review with: comments in my uncommitted changes in $SCRATCH" >&2
