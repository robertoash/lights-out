#!/usr/bin/env bash
# lights-out installer for Claude Code.
# Installs hooks, scripts, skill, and slash command into ~/.claude/.
# Works on Linux and macOS (POSIX-compatible).

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

red()    { printf '\033[31m%s\033[0m\n' "$*"; }
green()  { printf '\033[32m%s\033[0m\n' "$*"; }
yellow() { printf '\033[33m%s\033[0m\n' "$*"; }
bold()   { printf '\033[1m%s\033[0m\n' "$*"; }

bold "lights-out installer"
echo "Source: $REPO_DIR"
echo "Target: $CLAUDE_DIR"
echo

# --- Sanity checks ------------------------------------------------------------

for cmd in python3 git bash; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    red "ERROR: required command '$cmd' not found on PATH."
    exit 1
  fi
done

# GNU date is required by lights-out-check.sh (uses `date -d`).
# On macOS, the default `date` is BSD; install `coreutils` via Homebrew and
# the script will fall back to `gdate` if we symlink it — but the simplest
# advice is to install coreutils and prepend its gnubin to PATH.
if ! date -d "yesterday" +%Y-%m-%d >/dev/null 2>&1; then
  yellow "WARNING: 'date -d' (GNU date) is not available."
  yellow "  lights-out-check.sh requires GNU date."
  case "$(uname -s)" in
    Darwin)
      yellow "  On macOS: brew install coreutils, then add the gnubin to PATH:"
      yellow "    export PATH=\"/opt/homebrew/opt/coreutils/libexec/gnubin:\$PATH\""
      ;;
    *)
      yellow "  Install GNU coreutils for your distribution."
      ;;
  esac
  echo
fi

mkdir -p "$CLAUDE_DIR/skills/lights-out" \
         "$CLAUDE_DIR/hooks" \
         "$CLAUDE_DIR/scripts" \
         "$CLAUDE_DIR/commands"

# --- Install files (copy, not symlink; keeps installs self-contained) ---------

install_file() {
  local src="$1" dst="$2"
  if [[ -e "$dst" && ! -L "$dst" ]]; then
    if ! cmp -s "$src" "$dst"; then
      yellow "  exists (differs): $dst — backing up to $dst.bak"
      cp "$dst" "$dst.bak"
    fi
  fi
  cp "$src" "$dst"
  chmod +x "$dst" 2>/dev/null || true
  green "  installed: $dst"
}

bold "Installing files..."
install_file "$REPO_DIR/skills/lights-out/SKILL.md"    "$CLAUDE_DIR/skills/lights-out/SKILL.md"
install_file "$REPO_DIR/hooks/lights-out-prompt.sh"    "$CLAUDE_DIR/hooks/lights-out-prompt.sh"
install_file "$REPO_DIR/hooks/lights-out-stop.sh"      "$CLAUDE_DIR/hooks/lights-out-stop.sh"
install_file "$REPO_DIR/scripts/lights-out-check.sh"   "$CLAUDE_DIR/scripts/lights-out-check.sh"
install_file "$REPO_DIR/scripts/lights-out-redday.sh"  "$CLAUDE_DIR/scripts/lights-out-redday.sh"
install_file "$REPO_DIR/commands/lights-out.md"        "$CLAUDE_DIR/commands/lights-out.md"

# SKILL.md should not be executable
chmod -x "$CLAUDE_DIR/skills/lights-out/SKILL.md" 2>/dev/null || true
chmod -x "$CLAUDE_DIR/commands/lights-out.md"     2>/dev/null || true

echo

# --- Wire up settings.json hooks ---------------------------------------------

SETTINGS="$CLAUDE_DIR/settings.json"

bold "Hook wiring"
if command -v jq >/dev/null 2>&1; then
  if [[ ! -f "$SETTINGS" ]]; then
    echo "{}" > "$SETTINGS"
  fi
  cp "$SETTINGS" "$SETTINGS.bak.$(date +%s)"

  # Idempotent merge: only add the hooks if no entry with the same command exists.
  tmp=$(mktemp)
  jq '
    def ensure_hook(event; cmd):
      if any(.hooks[event][]?.hooks[]?; .command == cmd) then .
      else .hooks[event] += [{hooks: [{type: "command", command: cmd}]}]
      end;
    .hooks //= {}
    | ensure_hook("UserPromptSubmit"; "bash $HOME/.claude/hooks/lights-out-prompt.sh 2>/dev/null || true")
    | ensure_hook("Stop"; "bash $HOME/.claude/hooks/lights-out-stop.sh 2>/dev/null || true")
  ' "$SETTINGS" > "$tmp" && mv "$tmp" "$SETTINGS"

  green "  hooks merged into $SETTINGS (backup written)"
else
  yellow "  jq not found — please manually merge settings.example.json into:"
  yellow "    $SETTINGS"
  yellow "  (see settings.example.json in this repo)"
fi

echo
bold "Done."
echo
echo "Recommended next steps:"
echo "  1. Add the 'Lights-Out Enforcement' guidance to $CLAUDE_DIR/CLAUDE.md"
echo "     (see the README for the recommended snippet)."
echo "  2. Test it: LIGHTS_OUT_NOW=\"\$(date +%Y-%m-%d) 23:30\" $CLAUDE_DIR/scripts/lights-out-check.sh"
echo "  3. Customize windows in scripts/lights-out-check.sh if 22:00–05:00 doesn't fit."
echo
echo "Dependencies the skill assumes (optional but recommended):"
echo "  - 'wtf' skill (for /wtf wrap handoff)"
echo "  - 'git:sync' skill or equivalent push-all command"
echo "  Without these the skill falls back to writing HANDOFF.md and pushing the current repo only."
