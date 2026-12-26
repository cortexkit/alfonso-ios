#!/usr/bin/env bash
# Fail when Git tracks a .cortexkit/ path outside the allowlist that every
# CortexKit repository shares: release-notes/, rules/, WORKER.md, and
# top-level `<module>.jsonc` files, which the CortexKit daemon reads as
# project settings. Skills live in .agents/skills/, the Agent Skills location.
# Everything else under .cortexkit/ is private working space (internal
# documents, scripts, reports) and must stay out of Git.
#
# An allowlist rather than `git ls-files -ci`: that lists only files that are
# both tracked and ignored, so a private file un-ignored by a stray `!` rule
# would pass unseen. A failing `git ls-files` must not read as an empty list.
#
# Both the local gate (scripts/prepush.sh) and CI run this script.
set -eo pipefail
cd "$(dirname "$0")/.."

if ! tracked="$(git ls-files -- .cortexkit)"; then
  echo 'error: git ls-files failed; .cortexkit layout not checked' >&2
  exit 2
fi
outside="$(printf '%s\n' "$tracked" | grep -vE '^\.cortexkit/(release-notes/|rules/|WORKER\.md$|[a-z0-9-]+\.jsonc$)' | grep -v '^$' || true)"
if [ -n "$outside" ]; then
  echo 'error: tracked .cortexkit files outside the allowlist:' >&2
  printf '%s\n' "$outside" >&2
  exit 1
fi
echo '.cortexkit layout: ok'
