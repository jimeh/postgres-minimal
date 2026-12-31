# shellcheck shell=bash disable=SC2154
# Tests of publish.sh.

# release TAG [FIELDS] adds a release to GitHub, published by default.
release() {
  jq --arg tag "$1" ".next += 1 | .releases += [{
    id: .next, tag_name: \$tag, target_commitish: \"old\", draft: false,
    immutable: true, assets: []} + (${2:-{\}})]
    | if .releases[-1].draft then . else .tags[\$tag] = \"old\" end" \
    "$FAKE_GITHUB/state.json" >state.new
  mv state.new "$FAKE_GITHUB/state.json"
}

# The names of the files in a release, sorted.
published="SHA256SUMS linux-arm64.tar.gz linux-x64.tar.gz macos-arm64.tar.gz"
published+=" macos-x64.tar.gz"

# publish TAG publishes five files from a commit that pins the version.
publish() {
  local major="${1%%.*}"
  pin "$major" "${1%-*}" "${1#*-}"
  mkdir -p files
  local target
  for target in linux-arm64 linux-x64 macos-arm64 macos-x64; do
    echo "$target" >"files/$target.tar.gz"
  done
  (cd files && sha256sum -- *.tar.gz >SHA256SUMS)
  git add versions
  git commit --quiet --allow-empty --message change
  "$scripts/publish.sh" "$1" "$(git rev-parse HEAD)" files
}

# state FILTER reads the state of GitHub.
state() {
  jq --raw-output "$1" "$FAKE_GITHUB/state.json"
}

writes() {
  grep --count --extended-regexp -- '--method|upload' "$FAKE_GITHUB/log" || true
}

test_publish_first_release() {
  publish 19.0-1
  equal "$(state '.releases[] | [.tag_name, .name, .draft, .immutable,
    .make_latest, (.assets | map(.name) | sort | join(" "))] | @csv')" \
    "\"19.0-1\",\"19.0-1\",false,true,\"true\",\"$published\""
  equal "$(state '.tags["19.0-1"]')" "$(git rev-parse HEAD)"
  equal "$(state '.releases[0].body | contains("docs/release/19.0/")')" true
  equal "$(state '.releases[0].body | contains("Changes since")')" false
  equal "$(state '.releases[0].body | contains("glibc 2.28 or newer")
    and contains("macOS 11 or newer")')" true
}

test_publish_wrong_arguments() {
  fails "usage:" "$scripts/publish.sh" 19.0 HEAD files
}

test_publish_old_commit() {
  FAKE_FAULT=upload-cut-off fails "connection was closed" publish 19.0-1
  local old
  old="$(git rev-parse HEAD)"
  pin 19 19.0 2
  commit
  : >"$FAKE_GITHUB/log"
  fails "is not the newest one of main" "$scripts/publish.sh" 19.0-1 "$old" files
  equal "$(writes)" 0
}

test_publish_main_moves_during_upload() {
  FAKE_FAULT=main-moves fails "is not the newest one of main" publish 19.0-1
  equal "$(state '.releases[0].draft')" true
}

test_publish_failed_requests() {
  local output
  output="$(FAKE_UNAVAILABLE="GET git/ref/heads/main" publish 19.0-1 2>&1)" &&
    return 1
  equal "$output" "HTTP 503"
  output="$(FAKE_UNAVAILABLE="GET git/ref/tags/19.0-1" publish 19.0-1 2>&1)" &&
    return 1
  equal "$output" "HTTP 503"
}

test_publish_incomplete_files() {
  publish 19.0-1
  pin 19 19.0 2
  commit
  : >"$FAKE_GITHUB/log"
  local again=("$scripts/publish.sh" 19.0-2 "$(git rev-parse HEAD)" files)
  touch files/other
  fails "exactly the files of SHA256SUMS" "${again[@]}"
  rm files/other
  echo changed >files/macos-x64.tar.gz
  fails "exactly the files of SHA256SUMS" "${again[@]}"
  rm files/macos-x64.tar.gz
  fails "exactly the files of SHA256SUMS" "${again[@]}"
  equal "$(writes)" 0
}

test_publish_commit_pins_other_version() {
  pin 19 19.1 1
  commit
  mkdir files
  fails "pins another version" "$scripts/publish.sh" 19.0-1 "$(git rev-parse HEAD)" files
  fails "pins another version" "$scripts/publish.sh" 19.1-2 "$(git rev-parse HEAD)" files
  equal "$(writes)" 0
}

test_publish_again() {
  publish 19.0-1
  : >"$FAKE_GITHUB/log"
  equal "$("$scripts/publish.sh" 19.0-1 "$(git rev-parse HEAD)" files)" \
    "19.0-1 is already published with these files"
  equal "$(writes)" 0
}

test_publish_published_with_other_files() {
  release 19.0-1
  fails "but with other files" publish 19.0-1
  equal "$(writes)" 0
}

test_publish_published_but_not_immutable() {
  FAKE_FAULT=mutable fails "but not immutable" publish 19.0-1
  equal "$(state '.releases[0].draft')" false
  : >"$FAKE_GITHUB/log"
  fails "or not immutable" publish 19.0-1
  equal "$(writes)" 0
}

test_publish_tag_without_release() {
  jq '.tags["19.0-1"] = "old"' "$FAKE_GITHUB/state.json" >state.new
  mv state.new "$FAKE_GITHUB/state.json"
  fails "Raise BUILD" publish 19.0-1
  equal "$(writes)" 0
}

test_publish_tag_with_the_same_beginning() {
  release 19.0-10
  release 19.0-10 '{draft: true}'
  fails "the newer 19.0-10" publish 19.0-1
  jq 'del(.releases[0])' "$FAKE_GITHUB/state.json" >state.new
  mv state.new "$FAKE_GITHUB/state.json"
  publish 19.0-1
}

test_publish_older_than_published() {
  release 19.10-1
  fails "the newer 19.10-1" publish 19.9-1
  fails "the newer 19.10-1" publish 19.9-2
  release 19.10-10
  fails "the newer 19.10-10" publish 19.10-9
  equal "$(writes)" 0
}

test_publish_uses_draft() {
  release 19.0-1 '{draft: true, assets: [
    {id: 1, name: "archive.tar.gz", state: "starter", size: 0, digest: null},
    {id: 2, name: "other", state: "uploaded", size: 1, digest: "sha256:1"}]}'
  publish 19.0-1
  equal "$(state '.releases | length')" 1
  equal "$(state '.releases[0].assets | map(.name) | sort | join(" ")')" \
    "$published"
  equal "$(state '.releases[0].target_commitish')" "$(git rev-parse HEAD)"
}

test_publish_more_than_one_draft() {
  release 19.0-1 '{draft: true}'
  release 19.0-1 '{draft: true}'
  fails "more than one draft" publish 19.0-1
  equal "$(writes)" 0
}

test_publish_after_upload_was_cut_off() {
  FAKE_FAULT=upload-cut-off fails "connection was closed" publish 19.0-1
  equal "$(state '.releases[0].draft')" true
  publish 19.0-1
  equal "$(state '.releases | length')" 1
  equal "$(state '.releases[0].draft')" false
}

test_publish_wrong_digest() {
  FAKE_FAULT=wrong-digest fails "exactly the files" publish 19.0-1
  equal "$(state '.releases[0].draft')" true
}

test_publish_wrong_tag() {
  FAKE_FAULT=wrong-tag fails "the tag does not point at" publish 19.0-1
  fails "the tag does not point at" \
    "$scripts/publish.sh" 19.0-1 "$(git rev-parse HEAD)" files
}

test_publish_minor_of_older_major_is_not_latest() {
  release 19.9-1
  release 20.0-1
  publish 19.10-1
  equal "$(state '.releases[-1].make_latest')" false
  equal "$(state '.releases[-1].body | contains("Changes since 19.9-1")')" true
}

test_publish_compares_numbers() {
  release 19.9-1
  release 19.8-1
  publish 19.10-1
  equal "$(state '.releases[-1].make_latest')" true
  equal "$(state '.releases[-1].body | contains("Changes since 19.9-1")')" true
  publish 19.10-2
  equal "$(state '.releases[-1].make_latest')" true
  equal "$(state '.releases[-1].body | contains("Changes since 19.10-1")')" true
}

test_publish_first_of_new_major() {
  release 19.9-1
  publish 20.0-1
  equal "$(state '.releases[-1].make_latest')" true
  equal "$(state '.releases[-1].body | contains("Changes since")')" false
}
