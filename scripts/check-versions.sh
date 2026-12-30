#!/usr/bin/env bash
# Checks the version files and the pinned libraries. With a commit as BASE it also
# checks that they only changed in ways that a release can follow.

set -euo pipefail

base="${1:-}"
if [[ -n "$base" ]] &&
  ! git rev-parse --quiet --verify "$base^{commit}" >/dev/null; then
  echo "there is no commit $base to compare with" >&2
  exit 1
fi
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

libraries_changed=false
file=build/libraries
names=""
while IFS= read -r line; do
  number='(0|[1-9][0-9]*)'
  format="^([a-z0-9]+) [A-Za-z0-9_-]+/[A-Za-z0-9_-]+ ([a-z0-9]+-|v)$number(\\.$number)+ [0-9a-f]{64}\$"
  if [[ ! "$line" =~ $format ]]; then
    fail "has an unexpected line: $line"
  fi
  names+="${line%% *} "
done <"$file"
if [[ "$names" != "openssl zlib lz4 zstd " ]]; then
  fail "does not have exactly OpenSSL, zlib, lz4, and zstd"
fi
if [[ -n "$base" ]] && ! git diff --quiet "$base" -- "$file"; then
  libraries_changed=true
fi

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
  elif [[ "$new_build" -eq "$build" && "$libraries_changed" == true ]]; then
    fail "build/libraries changes without a new VERSION or BUILD"
  fi
done

exit "$failed"
