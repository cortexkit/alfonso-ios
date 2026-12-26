#!/usr/bin/env bash
# Copies Android's crate `phone-signed` into vendor/, so that both phones read a signed card with the same code. The
# crate is copied because its repository has no remote that a build server could fetch it from. Nothing in the copy is
# edited here: a change is made in alfonso-android and taken again.
#
#   take-phone-signed.sh <commit>   take the crate as it is at that commit, and write down what was taken
#   take-phone-signed.sh --check    say whether the copy is still what vendor/PHONE_SIGNED says
#
# ALFONSO_ANDROID names the checkout of alfonso-android; without it, the one beside this repository is used.
set -euo pipefail
cd "$(dirname "$0")/.."
copy=vendor/phone-signed
note=vendor/PHONE_SIGNED

if command -v sha256sum >/dev/null; then sum=(sha256sum); else sum=(shasum -a 256); fi

# One hash over every file's hash and path, in an order that no locale changes. A file more or less changes it, too.
tree_hash() {
    (cd "$1" && find . -type f ! -name .DS_Store -print0 | LC_ALL=C sort -z | xargs -0 "${sum[@]}") |
        "${sum[@]}" | cut -d' ' -f1
}

case "${1:-}" in
    "" | -h | --help)
        echo "usage: $0 <commit> | --check" >&2
        exit 2
        ;;
    --check)
        told=$(sed -n 's/^sha256 //p' "$note")
        found=$(tree_hash "$copy")
        if [[ -z "$told" || "$told" != "$found" ]]; then
            echo "error: $copy isn't the copy that $note names" >&2
            echo "  written down: ${told:-nothing}" >&2
            echo "  found:        $found" >&2
            exit 1
        fi
        echo "$copy is $(sed -n 's/^commit //p' "$note"), $(find "$copy" -type f ! -name .DS_Store | wc -l | tr -d ' ') files, sha256 $found"
        ;;
    -*)
        echo "error: unknown option $1" >&2
        exit 2
        ;;
    *)
        # In a worktree the repository beside this one is found from the main checkout.
        main=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")
        android=${ALFONSO_ANDROID:-$(dirname "$main")/alfonso-android}
        commit=$(git -C "$android" rev-parse --verify "$1^{commit}")
        fresh=$(mktemp -d vendor/.taking.XXXXXX)
        trap 'rm -rf "$fresh"' EXIT
        git -C "$android" archive --format=tar "$commit" rust/phone-signed | tar -x -C "$fresh"
        rm -rf "$copy"
        mv "$fresh/rust/phone-signed" "$copy"
        printf 'repository alfonso-android\ndirectory rust/phone-signed\ncommit %s\nsha256 %s\n' \
            "$commit" "$(tree_hash "$copy")" >"$note"
        scripts/take-phone-signed.sh --check
        ;;
esac
