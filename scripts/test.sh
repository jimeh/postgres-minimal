#!/usr/bin/env bash
# Runs every function test_* in scripts/*_test.sh, each in a new directory with
# its own Git repository and fake gh. With NAME, only those that begin with
# test_NAME. Four run at the same time.

set -euo pipefail

if [[ $# -gt 1 ]]; then
  echo "usage: $0 [NAME]" >&2
  exit 2
fi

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
# A Git hook sets some of these, and they would point the tests at this
# repository. The other settings of the person who runs the tests do not apply
# either.
unset "${!GIT_@}"
export GIT_CONFIG_GLOBAL="$temporary/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name test
git config --global user.email test@example.com
git config --global init.defaultBranch main
git config --global core.excludesFile /dev/null
git config --global core.attributesFile /dev/null

# run TEST leaves its output, and the file "passed" if there was no error.
run() {
  local directory="$temporary/$1" status
  mkdir -p "$directory/repository" "$directory/github"
  # Not in a condition, because Bash ignores errexit there.
  set +e
  (
    set -euo pipefail
    cd "$directory/repository"
    export PATH="$scripts/testdata/bin:$PATH"
    export FAKE_GITHUB="$directory/github" GITHUB_REPOSITORY=owner/name
    echo '{"next": 100, "releases": [], "tags": {}}' \
      >"$FAKE_GITHUB/state.json"
    git init --quiet
    libraries
    "$1"
  ) >"$directory/output" 2>&1
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    touch "$directory/passed"
    echo "ok $1"
  fi
}

mapfile -t tests < <(compgen -A function "test_${1:-}")
for index in "${!tests[@]}"; do
  if [[ "$index" -ge 4 ]]; then
    wait -n || true
  fi
  run "${tests[index]}" &
done
wait

# Only here, so that the output of two tests does not mix.
failed=0
for name in "${tests[@]}"; do
  if [[ ! -f "$temporary/$name/passed" ]]; then
    failed=$((failed + 1))
    echo "FAILED $name"
    sed 's/^/    /' "$temporary/$name/output"
  fi
done
echo "${#tests[@]} tests, $failed failed"
[[ "${#tests[@]}" -gt 0 && "$failed" -eq 0 ]]
