#!/usr/bin/env bash
# Runs every function test_* in scripts/*_test.sh, each in a new directory with
# its own Git repository and fake gh.

set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
readonly scripts
for file in "$scripts"/*_test.sh; do
  # shellcheck source=/dev/null
  source "$file"
done

# libraries [ZLIB VERSION] pins the libraries.
libraries() {
  mkdir -p build
  local checksum
  checksum="$(printf "%064d" 0)"
  cat >build/libraries <<END
openssl openssl/openssl openssl-3.5.0 $checksum
zlib madler/zlib v${1:-1.4} $checksum
lz4 lz4/lz4 v1.12.0 $checksum
zstd facebook/zstd v1.6.0 $checksum
END
}

# pin MAJOR VERSION BUILD [CHECKSUM CHARACTER]
pin() {
  mkdir -p versions
  printf 'VERSION=%s\nBUILD=%s\nSHA256=%s\n' "$2" "$3" \
    "$(printf "%064d" 0 | tr 0 "${4:-a}")" >"versions/$1.env"
}

commit() {
  git add --all
  git commit --quiet --message change
}

# fails MESSAGE COMMAND...
fails() {
  local message="$1" output
  shift
  if output="$("$@" 2>&1)"; then
    echo "succeeded, but expected: $message"
    return 1
  fi
  if [[ "$output" != *"$message"* ]]; then
    printf 'expected: %s\nfound: %s\n' "$message" "$output"
    return 1
  fi
}

# equal ACTUAL EXPECTED
equal() {
  if [[ "$1" != "$2" ]]; then
    printf 'expected: %s\nfound: %s\n' "$2" "$1"
    return 1
  fi
}

temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
export GIT_CONFIG_GLOBAL="$temporary/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name test
git config --global user.email test@example.com
git config --global init.defaultBranch main
# A Git hook sets these, and they would point the tests at this repository.
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE

count=0
failed=0
for name in $(compgen -A function test_); do
  mkdir -p "$temporary/$name/repository" "$temporary/$name/github"
  # Not in a condition, because Bash ignores errexit there.
  set +e
  (
    set -euo pipefail
    cd "$temporary/$name/repository"
    export PATH="$scripts/testdata/bin:$PATH"
    export FAKE_GITHUB="$temporary/$name/github" GITHUB_REPOSITORY=owner/name
    echo '{"next": 100, "releases": [], "tags": {}}' \
      >"$FAKE_GITHUB/state.json"
    git init --quiet
    libraries
    "$name"
  ) >"$temporary/output" 2>&1
  status=$?
  set -e
  count=$((count + 1))
  if [[ "$status" -eq 0 ]]; then
    echo "ok $name"
  else
    failed=$((failed + 1))
    echo "FAILED $name"
    sed 's/^/    /' "$temporary/output"
  fi
done

echo "$count tests, $failed failed"
[[ "$count" -gt 0 && "$failed" -eq 0 ]]
