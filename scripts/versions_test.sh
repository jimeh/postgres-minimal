# shellcheck shell=bash disable=SC2154
# Tests of check-versions.sh, changed-majors.sh, release-plan.sh, assemble.sh.

test_versions_format() {
  pin 19 19.1 2
  "$scripts/check-versions.sh"
  echo "OTHER=1" >>versions/19.env
  fails "does not consist of" "$scripts/check-versions.sh"
  pin 19 19.01 1
  fails "does not consist of" "$scripts/check-versions.sh"
  pin 19 19.1 0
  fails "does not consist of" "$scripts/check-versions.sh"
  pin 19 20.1 1
  fails "pins PostgreSQL 20" "$scripts/check-versions.sh"
}

# after VERSION BUILD CHECKSUM checks a change that begins at 19.9, build 2.
after() {
  pin 19 19.9 2 a
  commit
  pin 19 "$1" "$2" "$3"
  "$scripts/check-versions.sh" HEAD
}

test_versions_new_minor() {
  after 19.10 1 b
  fails "BUILD of a new version is 1" after 19.10 2 b
}

test_versions_new_build() {
  after 19.9 3 a
}

test_versions_replaced_source() {
  after 19.9 3 b
  fails "SHA256 changes without" after 19.9 2 b
}

test_versions_never_go_down() {
  fails "VERSION goes down" after 19.8 1 b
  fails "BUILD goes down" after 19.9 1 a
}

test_versions_new_major() {
  pin 19 19.9 2
  commit
  pin 20 20.0 1
  "$scripts/check-versions.sh" HEAD
  pin 20 20.0 2
  fails "BUILD of a new version is 1" "$scripts/check-versions.sh" HEAD
}

test_versions_unknown_base() {
  pin 19 19.9 1
  commit
  fails "there is no commit" "$scripts/check-versions.sh" "$(printf '0%.0s' {1..40})"
}

test_versions_libraries_format() {
  pin 19 19.1 1
  libraries 1.4-beta
  fails "has an unexpected line" "$scripts/check-versions.sh"
  libraries
  sed -i /lz4/d build/libraries
  fails "does not have exactly" "$scripts/check-versions.sh"
}

test_versions_new_library() {
  pin 19 19.9 2
  pin 20 20.0 1
  commit
  libraries 1.5
  pin 19 19.9 3
  fails "versions/20.env: build/libraries changes without" \
    "$scripts/check-versions.sh" HEAD
  pin 20 20.1 1
  "$scripts/check-versions.sh" HEAD
}

# changed FILE prints the majors to build after a change of that file.
changed() {
  pin 19 19.0 1
  pin 20 20.0 1
  mkdir -p build .github/workflows
  commit
  echo "# changed" >>"$1"
  commit
  "$scripts/changed-majors.sh" HEAD^
}

test_changed_nothing_that_matters() {
  equal "$(changed README.md)" '[]'
}

test_changed_one_version() {
  equal "$(changed versions/20.env)" '["20"]'
}

test_changed_build() {
  equal "$(changed build/extensions)" '["19","20"]'
}

test_changed_build_workflow() {
  equal "$(changed .github/workflows/build.yml)" '["19","20"]'
}

test_changed_unknown_base() {
  pin 19 19.0 1
  commit
  equal "$("$scripts/changed-majors.sh")" '["19"]'
  equal "$("$scripts/changed-majors.sh" "$(printf '%040d' 0)")" '["19"]'
}

test_changed_removed_version() {
  pin 19 19.0 1
  pin 20 20.0 1
  commit
  git rm --quiet versions/19.env
  commit
  equal "$("$scripts/changed-majors.sh" HEAD^)" '[]'
}

test_plan() {
  pin 19 19.10 1
  pin 20 20.0 2
  equal "$("$scripts/release-plan.sh")" '["19","20"]'
  release 19.1-1
  release 20.0-1
  release 19.10-1 '{draft: true}'
  equal "$("$scripts/release-plan.sh")" '["19","20"]'
  release 20.0-2
  equal "$("$scripts/release-plan.sh")" '["19"]'
  release 19.10-1
  equal "$("$scripts/release-plan.sh")" '[]'
}

test_plan_fails_without_github() {
  pin 19 19.0 1
  rm "$FAKE_GITHUB/state.json"
  fails "" "$scripts/release-plan.sh"
}

# archives TARGET... makes the archives of 19.0-1 for these targets.
archives() {
  mkdir -p files
  local target
  for target in "$@"; do
    touch "files/postgresql-19.0-1-$target.tar.gz"
  done
}

test_assemble() {
  pin 19 19.0 1
  archives linux-x64 linux-arm64 macos-x64 macos-arm64
  "$scripts/assemble.sh" 19 files
  (cd files && sha256sum --check SHA256SUMS)
  equal "$(wc -l <files/SHA256SUMS)" 4
  fails "expected:" "$scripts/assemble.sh" 19 files
}

test_assemble_missing_archive() {
  pin 19 19.0 1
  archives linux-x64 linux-arm64 macos-x64
  fails "expected:" "$scripts/assemble.sh" 19 files
  rm files/postgresql-19.0-1-linux-x64.tar.gz
  archives macos-arm64
  fails "expected:" "$scripts/assemble.sh" 19 files
}
