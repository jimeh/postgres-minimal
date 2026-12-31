#!/usr/bin/env bash
# Creates or updates the environment macos-signing on GitHub from an item in
# 1Password. Only main and each BRANCH may use the environment afterwards.
# SIGNING_ITEM has the reference of the item, such as op://vault/item.
# docs/releasing.md describes the fields of the item.

set -euo pipefail

for branch in "$@"; do
  if ! git check-ref-format --branch "$branch" >/dev/null 2>&1; then
    echo "usage: $0 [BRANCH...], and this is not a branch: $branch" >&2
    exit 2
  fi
done
if [[ ! "${SIGNING_ITEM:-}" =~ ^op://([^/]+)/(.+)$ ]]; then
  echo "SIGNING_ITEM must have the reference of an item in 1Password, such as" \
    "op://vault/item" >&2
  exit 2
fi
vault="${BASH_REMATCH[1]}"
title="${BASH_REMATCH[2]}"

fail() {
  echo "$*. GitHub did not change" >&2
  exit 1
}

# Reads everything first, so that a wrong item changes nothing on GitHub. No
# value may be in an argument or in the output, because others can see these.

# op read does not accept names with a slash and some other characters, but
# always accepts IDs.
item="$(op item get "$title" --vault "$vault" --format json |
  jq --raw-output '"op://\(.vault.id)/\(.id)"')" ||
  fail "cannot find the item $title in the vault $vault"
field() {
  op read --no-newline "$item/$1" || fail "cannot read $1 of the item"
}
team_id="$(field team-id)"
certificate_password="$(field p12-password)"
certificate="$(field developer-id-application.p12 | base64 | tr -d '\n')"
notary_issuer_id="$(field notary-issuer-id)"
notary_key_id="$(field notary-key-id)"
notary_key="$(field notary-key.p8)"

if [[ ! "$team_id" =~ ^[A-Z0-9]{10}$ ]]; then
  fail "team-id does not have ten capital letters and digits"
fi
if [[ "$notary_key" != "-----BEGIN PRIVATE KEY-----"* ]]; then
  fail "notary-key.p8 is not a private key"
fi
if [[ -z "$certificate_password" || -z "$certificate" ||
  -z "$notary_issuer_id" || -z "$notary_key_id" ]]; then
  fail "a field of the item is empty"
fi

repository="${GITHUB_REPOSITORY:-$(
  gh repo view --json nameWithOwner --jq .nameWithOwner
)}"
name=macos-signing
environment="repos/$repository/environments/$name"
echo "== Environment $name of $repository"

# The limit to some branches comes before the secrets.
gh api --method PUT "$environment" --input - >/dev/null <<'END'
{
  "wait_timer": 0,
  "reviewers": null,
  "deployment_branch_policy": {
    "protected_branches": false,
    "custom_branch_policies": true
  }
}
END
policies="$(gh api "$environment/deployment-branch-policies?per_page=100")"
changes="$(jq --raw-output '
  .branch_policies as $old
  | ($ARGS.positional | unique) as $new
  | ($old[] | select(.type != "branch" or (.name | IN($new[]) | not))
      | "remove \(.id) \(.name)"),
    ($new - [$old[] | select(.type == "branch") | .name] | .[]
      | "add - \(.)")
' --args main "$@" <<<"$policies")"
while read -r change id branch; do
  case "$change" in
  remove)
    gh api --method DELETE "$environment/deployment-branch-policies/$id"
    echo "no longer allowed: $branch"
    ;;
  add)
    jq --null-input --arg name "$branch" '{$name, type: "branch"}' |
      gh api --method POST "$environment/deployment-branch-policies" \
        --input - >/dev/null
    echo "allowed: $branch"
    ;;
  esac
done <<<"$changes"

# set_value KIND NAME VALUE, with secret or variable as KIND.
set_value() {
  printf '%s' "$3" | gh "$1" set "$2" --env "$name" --repo "$repository"
  echo "set the $1 $2"
}
set_value secret MACOS_CERTIFICATE "$certificate"
set_value secret MACOS_CERTIFICATE_PASSWORD "$certificate_password"
set_value secret NOTARY_KEY "$notary_key"
set_value variable NOTARY_KEY_ID "$notary_key_id"
set_value variable NOTARY_ISSUER_ID "$notary_issuer_id"
set_value variable APPLE_TEAM_ID "$team_id"
