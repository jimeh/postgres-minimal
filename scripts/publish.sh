#!/usr/bin/env bash
# Publishes the files in DIRECTORY, which were built from COMMIT, as the
# immutable release TAG. Every step can run again after a failure.
# docs/releasing.md describes the rules.

set -euo pipefail

if [[ $# -ne 3 || ! "$1" =~ ^([0-9]+)\.[0-9]+-[0-9]+$ ]]; then
  echo "usage: $0 TAG COMMIT DIRECTORY, with a TAG such as 19.0-1" >&2
  exit 2
fi
tag="$1"
major="${BASH_REMATCH[1]}"
commit="$2"
directory="$3"
version="${tag%-*}"
build="${tag#*-}"
api="repos/${GITHUB_REPOSITORY:?}"

fail() {
  echo "$tag: $*" >&2
  exit 1
}

# In these checks, a variable takes the answer first, because Bash ignores a
# failed request inside a condition.

# A run must not publish what main has replaced.
check_main() {
  local newest
  newest="$(gh api "$api/git/ref/heads/main" --jq .object.sha)"
  if [[ "$newest" != "$commit" ]]; then
    fail "the commit $commit is not the newest one of main"
  fi
}

check_tag() {
  local target
  target="$(gh api "$api/git/ref/tags/$tag" --jq .object.sha)"
  if [[ "$target" != "$commit" ]]; then
    fail "is published, but the tag does not point at $commit. Raise BUILD in" \
      "versions/$major.env"
  fi
}

check_main
pinned="$(git show "$commit:versions/$major.env")"
if [[ "$pinned" != "VERSION=$version"$'\n'"BUILD=$build"$'\n'* ]]; then
  fail "versions/$major.env in $commit pins another version"
fi

# assemble.sh made SHA256SUMS from the complete set of archives.
if ! (cd "$directory" && sha256sum --check --strict --quiet SHA256SUMS) ||
  [[ "$(cd "$directory" && LC_ALL=C ls)" != "$(
    printf 'SHA256SUMS\n'
    cut -c 67- "$directory/SHA256SUMS"
  )" ]]; then
  fail "$directory does not have exactly the files of SHA256SUMS"
fi
expected="$(
  cd "$directory"
  for file in *; do
    jq --null-input --arg name "$file" \
      --argjson size "$(stat --format=%s "$file")" \
      --arg digest "sha256:$(sha256sum "$file" | cut -d ' ' -f 1)" \
      '{$name, $size, $digest, state: "uploaded"}'
  done | jq --slurp 'sort_by(.name)'
)"
# Checks that the release on standard input has exactly the expected files.
has_expected_assets() {
  jq --exit-status --argjson expected "$expected" \
    '[.assets[] | {name, size, digest, state}] | sort_by(.name) == $expected' \
    >/dev/null
}

releases="$(gh api --paginate --slurp "$api/releases?per_page=100" |
  jq 'add // []')"

existing="$(jq --arg tag "$tag" \
  '.[] | select(.tag_name == $tag and (.draft | not))' <<<"$releases")"
if [[ -n "$existing" ]]; then
  if jq --exit-status '.immutable' <<<"$existing" >/dev/null &&
    has_expected_assets <<<"$existing"; then
    check_tag
    echo "$tag is already published with these files"
    exit 0
  fi
  fail "is already published, but with other files or not immutable"
fi

tags="$(gh api "$api/git/matching-refs/tags/$tag")"
if jq --exit-status --arg ref "refs/tags/$tag" 'any(.ref == $ref)' \
  <<<"$tags" >/dev/null; then
  fail "the tag exists without a published release. Raise BUILD in" \
    "versions/$major.env, because GitHub does not allow the tag of a deleted" \
    "immutable release again"
fi

# previous is the newest published release of the same major version.
compared="$(jq --arg tag "$tag" '
  def numbers:
    capture("^(?<major>[0-9]+)[.](?<minor>[0-9]+)-(?<build>[0-9]+)$")
    | [.major, .minor, .build] | map(tonumber);
  ($tag | numbers) as $new
  | [.[] | select(.draft | not) | .tag_name
      | {tag: ., numbers: numbers}] | sort_by(.numbers)
  | {
      latest: all(.numbers < $new),
      previous: (map(select(.numbers[0] == $new[0])) | last)
    }
  | .outdated = (.previous != null and .previous.numbers > $new)
' <<<"$releases")"
previous="$(jq --raw-output '.previous.tag // ""' <<<"$compared")"
if [[ "$(jq .outdated <<<"$compared")" == true ]]; then
  fail "the newer $previous is already published"
fi

notes="PostgreSQL $version, build $build. PostgreSQL describes the changes in \
its [release notes](https://www.postgresql.org/docs/release/$version/).

The archives for Linux need glibc 2.28 or newer, and the ones for macOS need \
macOS 11 or newer. They need nothing else, and exist for x64 and arm64. The \
tests run on macOS 15 and newer, so macOS 11 to 14 should work, but are \
untested."
if [[ -n "$previous" ]]; then
  generated="$(jq --null-input --arg tag "$tag" --arg commit "$commit" \
    --arg previous "$previous" '{
      tag_name: $tag,
      target_commitish: $commit,
      previous_tag_name: $previous
    }' | gh api --method POST "$api/releases/generate-notes" --input - \
      --jq .body)"
  notes+=$'\n\n'"$generated"
fi

draft="$(jq --arg tag "$tag" \
  '[.[] | select(.tag_name == $tag and .draft)]' <<<"$releases")"
request="$(jq --null-input --arg tag "$tag" --arg commit "$commit" \
  --arg notes "$notes" '{
    tag_name: $tag,
    target_commitish: $commit,
    name: $tag,
    body: $notes,
    draft: true
  }')"
case "$(jq length <<<"$draft")" in
0)
  release="$(gh api --method POST "$api/releases" --input - <<<"$request")"
  ;;
1)
  id="$(jq '.[0].id' <<<"$draft")"
  release="$(gh api --method PATCH "$api/releases/$id" --input - \
    <<<"$request")"
  ;;
*) fail "has more than one draft. Delete them, and run the workflow again" ;;
esac
id="$(jq .id <<<"$release")"

# All files of an earlier attempt go, because an upload that was cut off leaves
# an incomplete one that blocks its name.
for asset in $(jq '.assets[].id' <<<"$release"); do
  gh api --method DELETE "$api/releases/assets/$asset"
done
gh release upload "$tag" "$directory"/* --repo "$GITHUB_REPOSITORY"

if ! gh api "$api/releases/$id" | has_expected_assets; then
  fail "GitHub does not have exactly the files that were built"
fi

# main can have moved during the upload.
check_main
jq '{draft: false, make_latest: (.latest | tostring)}' <<<"$compared" |
  gh api --method PATCH "$api/releases/$id" --input - >/dev/null

immutable="$(gh api "$api/releases/$id" --jq .immutable)"
if [[ "$immutable" != true ]]; then
  fail "is published, but not immutable. Enable immutable releases in the" \
    "settings of the repository"
fi
check_tag
echo "published $tag"
