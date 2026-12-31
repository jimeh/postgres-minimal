# shellcheck shell=bash disable=SC2016,SC2154
# Tests of set-up-signing.sh.

# set_up [BRANCH...] runs the script with a complete item.
set_up() {
  SIGNING_ITEM="op://some vault/owner/name signing" "$scripts/set-up-signing.sh" "$@"
}

item() {
  mkdir item
  printf 'ABCDE12345' >item/team-id
  printf ' pass $word"' >item/p12-password
  # Long enough for more than one line of Base64, and with a zero byte.
  { printf 'certificate\0' && printf '%0100d' 0; } \
    >item/developer-id-application.p12
  printf 'issuer' >item/notary-issuer-id
  printf 'key-id' >item/notary-key-id
  printf -- '-----BEGIN PRIVATE KEY-----\nprivate\n-----END PRIVATE KEY-----\n' \
    >item/notary-key.p8
}

environment() {
  jq --raw-output ".environment | $1" "$FAKE_GITHUB/state.json"
}

test_signing_new_environment() {
  item
  local output value
  output="$(set_up 2>&1)"
  equal "$(environment '.policies | map(.name) | join(" ")')" main
  equal "$(environment '.settings.deployment_branch_policy
    | .custom_branch_policies and (.protected_branches | not)')" true
  equal "$(environment '.secret | keys | join(" ")')" \
    "MACOS_CERTIFICATE MACOS_CERTIFICATE_PASSWORD NOTARY_KEY"
  equal "$(environment '.variable | [.APPLE_TEAM_ID, .NOTARY_ISSUER_ID,
    .NOTARY_KEY_ID] | join(" ")')" "ABCDE12345 issuer key-id"
  environment .secret.MACOS_CERTIFICATE | base64 --decode |
    cmp - item/developer-id-application.p12
  equal "$(environment '.secret.MACOS_CERTIFICATE | contains("\n")')" false
  equal "$(environment .secret.MACOS_CERTIFICATE_PASSWORD)" ' pass $word"'
  equal "$(environment .secret.NOTARY_KEY)" "$(cat item/notary-key.p8)"
  # Neither the arguments of gh nor the output have a secret.
  output+="$(cat "$FAKE_GITHUB/log")"
  for value in 'pass $word' private "$(environment .secret.MACOS_CERTIFICATE)"; do
    if [[ "$output" == *"$value"* ]]; then
      echo "found a secret: $value"
      return 1
    fi
  done
}

test_signing_branches() {
  item
  set_up topic/one main
  equal "$(environment '.policies | map(.name) | sort | join(" ")')" \
    "main topic/one"
  # A tag with the name of a branch does not count as the branch.
  jq '.environment.policies |= map(if .name == "main" then .type = "tag"
    else . end)' "$FAKE_GITHUB/state.json" >state.new
  mv state.new "$FAKE_GITHUB/state.json"
  printf 'new' >item/notary-key-id
  set_up
  equal "$(environment '.policies | map("\(.type) \(.name)") | join(", ")')" \
    "branch main"
  equal "$(environment .variable.NOTARY_KEY_ID)" new
}

test_signing_changes_nothing_with_a_wrong_item() {
  item
  local name
  for name in item/*; do
    mv "$name" saved
    fails "cannot read ${name#item/}" set_up
    : >"$name"
    fails "GitHub did not change" set_up
    mv saved "$name"
  done
  SIGNING_ITEM="" fails "SIGNING_ITEM must have" "$scripts/set-up-signing.sh"
  SIGNING_ITEM="op://some vault/other" fails \
    "cannot find the item other in the vault some vault" \
    "$scripts/set-up-signing.sh"
  fails "not a branch: release/*" set_up 'release/*'
  equal "$(cat "$FAKE_GITHUB/log" 2>/dev/null || true)" ""
}
