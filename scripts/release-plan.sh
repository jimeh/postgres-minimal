#!/usr/bin/env bash
# Prints the major versions, as a JSON list, whose pinned version and build have
# no published release. A draft does not count.

set -euo pipefail

published="$(gh api --paginate --slurp \
  "repos/${GITHUB_REPOSITORY:?}/releases?per_page=100" |
  jq --raw-output 'add // [] | .[] | select(.draft | not) | .tag_name')"

missing=()
for file in versions/*.env; do
  # shellcheck source=versions/19.env
  source "$file"
  if ! grep --quiet --line-regexp --fixed-strings "$VERSION-$BUILD" \
    <<<"$published"; then
    missing+=("$(basename "$file" .env)")
  fi
done

jq --compact-output --null-input '$ARGS.positional' --args "${missing[@]}"
