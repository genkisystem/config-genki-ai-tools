#!/usr/bin/env sh

set -eu

CLAUDE_DIR=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
unset XDG_CONFIG_HOME CLAUDE_CONFIG_DIR CLAUDE_SETTINGS_PATH CLAUDE_DESKTOP_DATA_DIR GENKI_CLAUDE_RESET_BACKUP_DIR GENKI_CLAUDE_RESTORE_BACKUP GENKI_CLAUDE_DESKTOP_NO_RESTART WSL_DISTRO_NAME WSL_INTEROP

TEST_HOME=$(mktemp -d "${TMPDIR:-/tmp}/genki-claude-reset-test.XXXXXX")
trap 'rm -rf "$TEST_HOME"' EXIT HUP INT TERM

# Populate simulated pre-existing Claude Code + Claude Desktop state (with space in data dir)
DATA_DIR="$TEST_HOME/Application Support"
mkdir -p \
  "$TEST_HOME/.claude/projects" \
  "$DATA_DIR/Claude" \
  "$DATA_DIR/Claude-3p/configLibrary" \
  "$DATA_DIR/Claude-3p/vm_bundles" \
  "$DATA_DIR/Claude-3p/local-agent-mode-sessions" \
  "$TEST_HOME/Claude"

printf '{"env":{"ANTHROPIC_AUTH_TOKEN":"orig-token","ANTHROPIC_BASE_URL":"https://orig.example"}}\n' > "$TEST_HOME/.claude/settings.json"
printf 'session-transcript\n' > "$TEST_HOME/.claude/projects/chat.jsonl"
printf '{"hasCompletedOnboarding":true}\n' > "$TEST_HOME/.claude.json"
printf '{"deploymentMode":"3p","mcpServers":{"pw":{"command":"npx"}}}\n' > "$DATA_DIR/Claude/claude_desktop_config.json"
printf '{"allowDevTools":true}\n' > "$DATA_DIR/Claude/developer_settings.json"
printf '{"deploymentMode":"3p"}\n' > "$DATA_DIR/Claude-3p/claude_desktop_config.json"
printf '{"allowDevTools":true}\n' > "$DATA_DIR/Claude-3p/developer_settings.json"
printf '{"appliedId":"orig-id"}\n' > "$DATA_DIR/Claude-3p/configLibrary/_meta.json"
printf 'deadbeef\n' > "$DATA_DIR/Claude-3p/.genki-sync-hash"
printf 'vm-image-placeholder\n' > "$DATA_DIR/Claude-3p/vm_bundles/rootfs.img"
printf 'cowork-history\n' > "$DATA_DIR/Claude-3p/local-agent-mode-sessions/session.json"
printf 'user-artifact-must-stay\n' > "$TEST_HOME/Claude/important.txt"

# 1. Reset moves ONLY config items and preserves history, vm_bundles, ~/.claude.json, and ~/Claude
HOME="$TEST_HOME" \
CLAUDE_DESKTOP_DATA_DIR="$DATA_DIR" \
  sh "$CLAUDE_DIR/reset.sh"

test ! -e "$TEST_HOME/.claude/settings.json"
test ! -e "$DATA_DIR/Claude/claude_desktop_config.json"
test ! -e "$DATA_DIR/Claude/developer_settings.json"
test ! -e "$DATA_DIR/Claude-3p/claude_desktop_config.json"
test ! -e "$DATA_DIR/Claude-3p/developer_settings.json"
test ! -e "$DATA_DIR/Claude-3p/configLibrary"
test ! -e "$DATA_DIR/Claude-3p/.genki-sync-hash"

# Preserved data must still exist untouched
test -f "$TEST_HOME/.claude/projects/chat.jsonl"
test -f "$TEST_HOME/.claude.json"
test -f "$DATA_DIR/Claude-3p/vm_bundles/rootfs.img"
test -f "$DATA_DIR/Claude-3p/local-agent-mode-sessions/session.json"
test -f "$TEST_HOME/Claude/important.txt"
test "$(find "$TEST_HOME/.genki-claude-reset-backups" -maxdepth 2 -name manifest.tsv | wc -l | tr -d ' ')" = "1"

# 2. Running reset again on clean config is a no-op (no second backup created)
CLEAN_LOG="$TEST_HOME/clean.log"
HOME="$TEST_HOME" \
CLAUDE_DESKTOP_DATA_DIR="$DATA_DIR" \
  sh "$CLAUDE_DIR/reset.sh" >"$CLEAN_LOG" 2>&1

grep -F 'configuration is already clean' "$CLEAN_LOG" >/dev/null
test "$(find "$TEST_HOME/.genki-claude-reset-backups" -maxdepth 2 -name manifest.tsv | wc -l | tr -d ' ')" = "1"

# 3. Simulate test run creating fresh config files
mkdir -p "$DATA_DIR/Claude-3p/configLibrary"
printf '{"env":{"ANTHROPIC_AUTH_TOKEN":"test-token"}}\n' > "$TEST_HOME/.claude/settings.json"
printf '{"appliedId":"test-id"}\n' > "$DATA_DIR/Claude-3p/configLibrary/_meta.json"
printf 'cafebabe\n' > "$DATA_DIR/Claude-3p/.genki-sync-hash"

# 4. Restore latest backup replaces test config with exact original config while keeping history intact
HOME="$TEST_HOME" \
CLAUDE_DESKTOP_DATA_DIR="$DATA_DIR" \
GENKI_CLAUDE_RESTORE_BACKUP=latest \
  sh "$CLAUDE_DIR/reset.sh"

grep -F 'orig-token' "$TEST_HOME/.claude/settings.json" >/dev/null
grep -F '"pw"' "$DATA_DIR/Claude/claude_desktop_config.json" >/dev/null
grep -F '"allowDevTools":true' "$DATA_DIR/Claude/developer_settings.json" >/dev/null
grep -F 'orig-id' "$DATA_DIR/Claude-3p/configLibrary/_meta.json" >/dev/null
grep -F 'deadbeef' "$DATA_DIR/Claude-3p/.genki-sync-hash" >/dev/null
test -f "$TEST_HOME/.claude/projects/chat.jsonl"
test -f "$DATA_DIR/Claude-3p/vm_bundles/rootfs.img"
test -f "$DATA_DIR/Claude-3p/local-agent-mode-sessions/session.json"

# 5. ABSENT config items created during test are cleaned up on restore
ABSENT_HOME="$TEST_HOME/absent-case"
mkdir -p "$ABSENT_HOME/.claude"
printf '{"keep":true}\n' > "$ABSENT_HOME/.claude/settings.json"

HOME="$ABSENT_HOME" sh "$CLAUDE_DIR/reset.sh"
test ! -e "$ABSENT_HOME/.claude/settings.json"

# Simulate config.sh creating configLibrary and claude_desktop_config.json which did not exist originally
mkdir -p "$ABSENT_HOME/.config/Claude-3p/configLibrary" "$ABSENT_HOME/.config/Claude"
printf '{"test":true}\n' > "$ABSENT_HOME/.config/Claude-3p/configLibrary/test.json"
printf '{"deploymentMode":"3p"}\n' > "$ABSENT_HOME/.config/Claude/claude_desktop_config.json"

HOME="$ABSENT_HOME" GENKI_CLAUDE_RESTORE_BACKUP=latest sh "$CLAUDE_DIR/reset.sh"
grep -F '"keep":true' "$ABSENT_HOME/.claude/settings.json" >/dev/null
test ! -e "$ABSENT_HOME/.config/Claude-3p/configLibrary"
test ! -e "$ABSENT_HOME/.config/Claude/claude_desktop_config.json"

printf 'Claude reset/restore test passed.\n'
