#!/bin/sh
# Sync opencode config + provider keys between this repo, Bitwarden, and $HOME.
#
#   opencode/sync.sh push   Regenerate the repo templates from the live files
#                           in $HOME, then upload the secrets to the Bitwarden
#                           item "opencode". Run this after changing providers,
#                           keys, MCP servers, or after opencode rotates OAuth
#                           tokens in auth.json / mcp-auth.json. Commit the
#                           template changes it writes.
#   opencode/sync.sh pull   Apply the repo state to $HOME. Needs the vault
#                           unlocked: export BW_SESSION=$(bw unlock --raw)
#
# The repo is public, so no secret value may ever reach the source state. The
# templates read everything sensitive at apply time via chezmoi's
# bitwardenFields function; sync.sh is the only thing that writes secrets, and
# only into Bitwarden.
set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)
item=opencode
cfg="$HOME/.config/opencode/opencode.json"
auth_dir="$HOME/.local/share/opencode"

require_bw() {
    status=$(bw status 2>/dev/null | jq -r '.status // "unauthenticated"')
    if [ "$status" != "unlocked" ]; then
        echo "Bitwarden vault is $status. Run: bw login   then: export BW_SESSION=\$(bw unlock --raw)" >&2
        exit 1
    fi
    bw sync >/dev/null
}

push() {
    cfg_clean() { perl -0pe 's/,\s*([\]}])/$1/g' "$cfg"; }
    gh_tok=$(cfg_clean | jq -r '.mcp["github-mcp"].headers.Authorization | sub("^Bearer "; "")')
    sb_tok=$(cfg_clean | jq -r '.mcp["supabase-physioscroll-mcp"].headers.Authorization | sub("^Bearer "; "")')
    c7_tok=$(cfg_clean | jq -r '.mcp["context7"].headers["CONTEXT7_API_KEY"]')

    # Rewrite the live config with placeholders, then swap each placeholder for
    # a bitwardenFields lookup (two args: object type, then item name). jq
    # round-trips the JSON so token values with special characters can never
    # break the substitution. The trailing-comma strip first: opencode
    # tolerates them in opencode.json, jq does not.
    mkdir -p "$repo/dot_config/opencode" "$repo/dot_local/private_share/opencode"
    perl -0pe 's/,\s*([\]}])/$1/g' "$cfg" \
        | jq --arg gh __OC_SYNC_GH__ --arg sb __OC_SYNC_SB__ --arg c7 __OC_SYNC_C7__ \
        '.mcp["github-mcp"].headers.Authorization = "Bearer __OC_SYNC_GH__"
       | .mcp["supabase-physioscroll-mcp"].headers.Authorization = "Bearer __OC_SYNC_SB__"
       | .mcp["context7"].headers["CONTEXT7_API_KEY"] = "__OC_SYNC_C7__"' \
        | sed -e 's|__OC_SYNC_GH__|{{ (bitwardenFields "item" "opencode").github_mcp_token.value }}|' \
              -e 's|__OC_SYNC_SB__|{{ (bitwardenFields "item" "opencode").supabase_mcp_token.value }}|' \
              -e 's|__OC_SYNC_C7__|{{ (bitwardenFields "item" "opencode").context7_api_key.value }}|' \
        > "$repo/dot_config/opencode/opencode.json.tmpl"

    # auth.json / mcp-auth.json are passed through verbatim from Bitwarden, so
    # their templates are static: only the stored copies change. They live in
    # the item's notes as a JSON envelope -- Bitwarden caps a *field* at 5000
    # encrypted chars, which auth.json (3.8k) overflows, while notes allow
    # 10000.
    printf '%s\n' '{{ ((bitwarden "item" "opencode").notes | fromJson).auth_json }}' \
        > "$repo/dot_local/private_share/opencode/private_auth.json.tmpl"
    printf '%s\n' '{{ ((bitwarden "item" "opencode").notes | fromJson).mcp_auth_json }}' \
        > "$repo/dot_local/private_share/opencode/private_mcp-auth.json.tmpl"

    notes=$(jq -n \
        --rawfile auth_json "$auth_dir/auth.json" \
        --rawfile mcp_auth_json "$auth_dir/mcp-auth.json" \
        '{auth_json:$auth_json, mcp_auth_json:$mcp_auth_json}')
    fields=$(jq -n \
        --arg github_mcp_token "$gh_tok" \
        --arg supabase_mcp_token "$sb_tok" \
        --arg context7_api_key "$c7_tok" \
        '[{name:"github_mcp_token",value:$github_mcp_token,type:1},
          {name:"supabase_mcp_token",value:$supabase_mcp_token,type:1},
          {name:"context7_api_key",value:$context7_api_key,type:1}]')

    require_bw
    id=$(bw list items --search "$item" | jq -r 'if length > 0 then .[0].id else empty end')
    if [ -z "$id" ]; then
        bw get template item \
            | jq --arg n "$item" --argjson f "$fields" --arg n2 "$notes" \
                '.name=$n | .fields=$f | .notes=$n2' \
            | bw encode | bw create item >/dev/null
        echo "Created Bitwarden item \"$item\"."
    else
        bw get item "$id" \
            | jq --argjson f "$fields" --arg n "$notes" '.fields=$f | .notes=$n' \
            | bw encode | bw edit item "$id" >/dev/null
        echo "Updated Bitwarden item \"$item\"."
    fi
    echo "Wrote templates under dot_config/opencode and dot_local/private_share/opencode."
}

pull() {
    require_bw
    chezmoi apply --source "$repo" "$HOME/.config/opencode" "$HOME/.local/share/opencode"
    echo "Applied opencode config and auth files."
}

case "${1:-}" in
    push) push ;;
    pull) pull ;;
    *) echo "usage: opencode/sync.sh push|pull" >&2; exit 2 ;;
esac
