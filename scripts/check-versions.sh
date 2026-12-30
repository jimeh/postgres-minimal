#!/usr/bin/env bash
# Checks the version files. With a commit as BASE it also checks that they only
# changed in ways that a release can follow.

set -euo pipefail

base="${1:-}"
failed=0

fail() {
  echo "$file: $*" >&2
  failed=1
}

# Sets version (as numbers), build, and checksum.
parse() {
  local number='(0|[1-9][0-9]*)' line=$'\n'
  local format="^VERSION=$number\\.$number${line}BUILD=([1-9][0-9]*)"
  format+="${line}SHA256=([0-9a-f]{64})\$"
  [[ "$1" =~ $format ]] || return 1
  major="${BASH_REMATCH[1]}"
  minor="${BASH_REMATCH[2]}"
  build="${BASH_REMATCH[3]}"
  checksum="${BASH_REMATCH[4]}"
}

for file in versions/*; do
  if ! parse "$(<"$file")"; then
    fail "does not consist of VERSION, BUILD, and SHA256"
    continue
  fi
  if [[ "$file" != "versions/$major.env" ]]; then
    fail "pins PostgreSQL $major"
    continue
  fi
  if [[ -z "$base" ]]; then
    continue
  fi

  if [[ -z "$(git ls-tree --name-only "$base" -- "$file")" ]]; then
    if [[ "$build" -ne 1 ]]; then
      fail "BUILD of a new version is 1"
    fi
    continue
  fi
  new_minor="$minor" new_build="$build" new_checksum="$checksum"
  if ! parse "$(git show "$base:$file")"; then
    fail "cannot read this file in $base"
  elif [[ "$new_minor" -lt "$minor" ]]; then
    fail "VERSION goes down"
  elif [[ "$new_minor" -gt "$minor" ]]; then
    if [[ "$new_build" -ne 1 ]]; then
      fail "BUILD of a new version is 1"
    fi
  elif [[ "$new_build" -lt "$build" ]]; then
    fail "BUILD goes down"
  elif [[ "$new_build" -eq "$build" && "$new_checksum" != "$checksum" ]]; then
    fail "SHA256 changes without a new VERSION or BUILD"
  fi
done

exit "$failed"
