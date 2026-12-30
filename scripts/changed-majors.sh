#!/usr/bin/env bash
# Prints the major versions, as a JSON list, whose archives can differ between
# the commit BASE and HEAD. Without BASE, or if it does not exist, prints all.

set -euo pipefail

base="${1:-}"
all=()
for file in versions/*.env; do
  all+=("$(basename "$file" .env)")
done

changed=()
if [[ -z "$base" ]] ||
  ! git rev-parse --quiet --verify "$base^{commit}" >/dev/null; then
  changed=("${all[@]}")
else
  files="$(git diff --name-only --no-renames "$base" HEAD)"
  if grep --quiet '^build/\|^\.github/workflows/build\.yml$' <<<"$files"; then
    changed=("${all[@]}")
  else
    for major in "${all[@]}"; do
      if grep --quiet --line-regexp "versions/$major\.env" <<<"$files"; then
        changed+=("$major")
      fi
    done
  fi
fi

jq --compact-output --null-input '$ARGS.positional' --args "${changed[@]}"
