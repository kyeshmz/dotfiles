#!/bin/sh
# Install the Bitwarden MCP server (https://github.com/bitwarden/mcp-server)
# and register it with OpenCode as `bitwarden`.
#
# The packages go into their own npm prefix, not `npm install -g`: under mise,
# global packages belong to one node version and vanish when node is bumped.
# Versions are pinned because this server can read the whole vault, and because
# run_once state is keyed on this file's hash: bumping a version here reinstalls
# on every machine at its next apply.
#
# opencode.json is not in this repo (live tokens; the repo is public), so the
# server is registered with `opencode mcp add`, which edits it in place. The
# entry runs ~/.local/bin/bitwarden-mcp, which reads the vault session from a
# runtime file. Unlock with `bitwarden-mcp unlock`.
#
# Missing npm or opencode is a warn-and-skip, matching opencode-plugins.sh, so
# the rest of the bootstrap still runs.
set -eu

MCP_SERVER_VERSION=2026.7.0
BW_CLI_VERSION=2026.11.0

step() { printf '==> %s\n' "$1"; }
skip() { printf '==> SKIPPED: %s\n' "$1" >&2; }

prefix="$HOME/.local/share/bitwarden-mcp"
launcher="$HOME/.local/bin/bitwarden-mcp"
PATH="$PATH:$HOME/.local/bin:$HOME/.local/share/mise/shims:/opt/homebrew/bin:/usr/local/bin"

# --- packages --------------------------------------------------------------
if ! command -v npm >/dev/null 2>&1; then
	skip "npm not found. Install node 22+ (mise install), then re-run this script by hand"
	exit 0
fi

pkgs="@bitwarden/mcp-server@$MCP_SERVER_VERSION"
# macOS gets bw from the Brewfile. Elsewhere install a pinned bw next to the
# server, unless the machine already has a bw of its own.
if [ "$(uname -s)" != Darwin ]; then
	case "$(command -v bw || true)" in
	"" | "$HOME/.local/bin/bw") pkgs="$pkgs @bitwarden/cli@$BW_CLI_VERSION" ;;
	esac
fi

step "npm install --prefix $prefix $pkgs"
mkdir -p "$prefix" "$HOME/.local/bin"
# shellcheck disable=SC2086 # $pkgs is a space-separated package list
npm install --prefix "$prefix" --save-exact --no-fund --no-audit $pkgs

if [ -x "$prefix/node_modules/.bin/bw" ]; then
	ln -sfn "$prefix/node_modules/.bin/bw" "$HOME/.local/bin/bw"
fi

# --- opencode registration -------------------------------------------------
OPENCODE=""
for candidate in "$(command -v opencode || true)" "$(command -v opencode2 || true)" \
	"$HOME/.opencode/bin/opencode" "$HOME/.opencode/bin/opencode2" \
	"$HOME"/.opencode/desktop-ssh/*/opencode; do
	if [ -n "$candidate" ] && [ -x "$candidate" ]; then
		OPENCODE="$candidate"
		break
	fi
done

if [ -z "$OPENCODE" ]; then
	skip "opencode not found. Install OpenCode, then run: opencode mcp add bitwarden --global -- $launcher"
	exit 0
fi

CONFIG="$HOME/.config/opencode/opencode.json"
[ -f "$CONFIG" ] || CONFIG="$HOME/.config/opencode/opencode.jsonc"

if [ -f "$CONFIG" ] && grep -qE '"bitwarden"[[:space:]]*:' "$CONFIG"; then
	skip "bitwarden MCP server already in $CONFIG"
else
	step "opencode mcp add bitwarden --global -- $launcher"
	"$OPENCODE" mcp add bitwarden --global -- "$launcher"
fi

step "done. Unlock the vault for OpenCode with: bitwarden-mcp unlock"
