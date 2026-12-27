#!/usr/bin/env bash
# Take the pages that a full check on GitHub found changed as their new recordings.
#
#   scripts/take-changed-pages.sh <run id>            downloads them and says where they are, so you can look at each
#   scripts/take-changed-pages.sh <run id> <page>...  takes these pages (names without an ending, or "all")
#
# Look at every picture first: a page that changed by mistake must not become its own reference.
set -euo pipefail
cd "$(dirname "$0")/.."
run="${1:?the id of the run}"; shift
folder="DerivedData/changed-pages/$run"
if [ ! -d "$folder" ]; then
  mkdir -p "$folder"
  gh run download "$run" -p 'log-*' -D "$folder/logs"
  # Two parts never test the same page, so nothing is overwritten.
  find "$folder/logs" -type d -name changed-pages -exec cp -R {}/. "$folder/" \;
  rm -rf "$folder/logs"
fi
if [ $# = 0 ]; then
  find "$folder" -name '*.png' | sort
  exit
fi
fixtures=AlfonsoTests/Fixtures/uikit-port
find "$folder" -name '*.ax.json' | while IFS= read -r file; do
  page="$(basename "$file" .ax.json)"
  case " $* " in *" $page "* | " all ") ;; *) continue ;; esac
  target="$fixtures/${file#"$folder"/}"
  [ -f "$target" ] || { echo "no recording has this name: $target" >&2; exit 1; }
  cp "$file" "$target"
  echo "taken: $target"
done
