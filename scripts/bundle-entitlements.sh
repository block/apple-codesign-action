#!/bin/bash
set -euo pipefail

archive=$1

fail() {
  echo "::error::$1" >&2
  exit 1
}

if [[ -n "$ENTITLEMENTS_PATH" ]]; then
  [[ -z "$ENTITLEMENTS" ]] || fail "Use only one of entitlements and entitlements-plist-path"
  [[ -f "$ENTITLEMENTS_PATH" ]] || fail "Entitlements plist not found: $ENTITLEMENTS_PATH"
  # Legacy callers rely on the original filename.
  exec zip -uj "$archive" "$ENTITLEMENTS_PATH"
fi

entries=$(unzip -Z1 "$archive")
if grep -Eiq '^(\./)*entitlements(\.json|(-[0-9]+)?\.plist)$' <<<"$entries"; then
  fail "ZIP already contains entitlements"
fi

stage=$(mktemp -d "$RUNNER_TEMP/entitlements.XXXXXX")
copy_plist() {
  [[ -f "$1" ]] || fail "Entitlements plist not found: $1"
  cp -- "$1" "$stage/$2"
}

if [[ "$ENTITLEMENTS" =~ ^[[:space:]]*\{ ]]; then
  # Check duplicate keys before jq discards earlier values.
  spec=$(jq --stream -ces '
    map(if length == 2 then .[0] else .[0][:-1] end) as $paths |
    if ($paths | unique | length) != ($paths | length) then error("Duplicate key")
    else fromstream(.[]) end
  ' <<<"$ENTITLEMENTS") || fail "Invalid entitlements JSON"

  jq -e '
    def path_ok: type == "string" and length > 0 and (test("[[:cntrl:]]") | not);
    def target_ok: . == "." or (path_ok and (split("/") | all(. != "" and . != "." and . != "..")));
    keys - ["default", "targets"] == [] and
    (has("default") or (.targets | length > 0)) and
    ((has("default") | not) or (.default | path_ok)) and
    ((has("targets") | not) or (.targets | type == "object")) and
    all(.targets // {} | to_entries[]; (.key | target_ok) and (.value | path_ok))
  ' <<<"$spec" >/dev/null || fail "Invalid entitlements map"

  default=$(jq -r '.default // empty' <<<"$spec")
  if [[ -n "$default" ]]; then
    copy_plist "$default" entitlements.plist
  fi

  jq -r '.targets // {} | to_entries[] | "\(.key)\t\(.value)"' <<<"$spec" >"$stage/targets"
  manifest='{}'
  index=0
  while IFS=$'\t' read -r target source; do
    name="entitlements-$index.plist"
    copy_plist "$source" "$name"
    manifest=$(jq -c --arg target "$target" --arg name "$name" '.[$target] = $name' <<<"$manifest")
    index=$((index + 1))
  done <"$stage/targets"
  if ((index)); then
    printf '%s\n' "$manifest" >"$stage/entitlements.json"
  fi
else
  copy_plist "$ENTITLEMENTS" entitlements.plist
fi

zip -qj "$archive" "$stage"/entitlements*
