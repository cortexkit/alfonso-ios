#!/bin/bash
# Reports the state of the SubcClient package this app builds against.
#
# The dependency is a LOCAL PATH to a sibling checkout (see project.yml), so
# whatever sits in that working tree is what compiles into the app — including
# edits nobody made here and nothing records. A build can therefore contain a
# temporary revert or an in-progress experiment from that checkout, and the
# resulting binary reproduces bugs that are fixed in every commit. Nothing in
# the build output says so, which is what makes it expensive: the symptom looks
# like the app, and the cause is a file in another directory.
#
# Run before any device build. Exits non-zero when the tree is dirty so it can
# gate a build in CI or a wrapper script; the report is printed either way.
set -euo pipefail

DEPENDENCY_PATH="${1:-../subconscious}"

package=clients/subc-client-swift
# A linked release worktree has a .git file. Ask Git to verify the root so
# an ordinary directory inside another checkout cannot pass as the SDK.
if ! root=$(git -C "$DEPENDENCY_PATH" rev-parse --show-toplevel) ||
   [ ! "$DEPENDENCY_PATH" -ef "$root" ] ||
   [ ! -f "$root/$package/Package.swift" ] ||
   ! git -C "$root" ls-files --error-unmatch -- "$package/Package.swift" >/dev/null; then
  echo "SubcClient dependency: no valid checkout with the Swift package at $DEPENDENCY_PATH" >&2
  exit 2
fi

head_commit=$(git -C "$DEPENDENCY_PATH" log --oneline -1)
branch=$(git -C "$DEPENDENCY_PATH" branch --show-current)
echo "SubcClient dependency: $DEPENDENCY_PATH"
echo "  branch: ${branch:-(detached)}"
echo "  HEAD:   $head_commit"

# Only the package's own sources matter for this app's build; unrelated churn
# elsewhere in the repo is noise.
dirty=$(git -C "$DEPENDENCY_PATH" status --porcelain --untracked-files=all -- "$package")
if [ -z "$dirty" ]; then
  echo "  state:  clean — the build matches the committed package"
  exit 0
fi

echo "  state:  DIRTY — these uncommitted files will compile into the app:"
echo "$dirty" | sed 's/^/          /'
exit 1
