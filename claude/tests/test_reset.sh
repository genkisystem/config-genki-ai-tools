#!/usr/bin/env sh

set -eu

CLAUDE_DIR=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
unset XDG_CONFIG_HOME XDG_CACHE_HOME CLAUDE_CONFIG_DIR CLAUDE_STATE_PATH CLAUDE_DESKTOP_DATA_DIR GENKI_CLAUDE_RESET_BACKUP_DIR GENKI_CLAUDE_RESTORE_BACKUP GENKI_CLAUDE_DESKTOP_NO_RESTART WSL_DISTRO_NAME WSL_INTEROP

TEST_HOME=$(mktemp -d "${TMPDIR:-/tmp}/genki-claude-reset-test.XXXXXX")
trap 'rm -rf "$TEST_HOME"' EXIT HUP INT TERM

# Populate simulated pre-existing Claude Code + Claude Desktop state (with space in data dir)
DATA_DIR="$TEST_HOME/Application Support"
mkdir -p "$TEST_HOME/.claude/projects" "$DATA_DIR/Claude" "$DATA_DIR/Claude-3p/configLibrary" "$TEST_HOME/Claude"
printf '{"env":{"ANTHROPIC_AUTH_TOKEN":"orig-token","ANTHROPIC_BASE_URL":"https://orig.example"}}\n' > "$TEST_HOME/.claude/settings.json"
printf 'session-transcript\n' > "$TEST_HOME/.claude/projects/chat.jsonl"
printf '{"hasCompletedOnboarding":true}\n' > "$TEST_HOME/.claude.json"
printf '{"deploymentMode":"3p","mcpServers":{"pw":{"command":"npx"}}}\n' > "$DATA_DIR/Claude/claude_desktop_config.json"
printf '{"appliedId":"orig-id"}\n' > "$DATA_DIR/Claude-3p/configLibrary/_meta.json"
printf 'user-artifact-must-stay\n' > "$TEST_HOME/Claude/important.txt"

# 1. Reset moves all state to backup and leaves ~/Claude user files untouched
HOME="$TEST_HOME" \
CLAUDE_DESKTOP_DATA_DIR="$DATA_DIR" \
  sh "$CLAUDE_DIR/reset.sh"

test ! -e "$TEST_HOME/.claude"
test ! -e "$TEST_HOME/.claude.json"
test ! -e "$DATA_DIR/Claude"
test ! -e "$DATA_DIR/Claude-3p"
test -f "$TEST_HOME/Claude/important.txt"
test "$(find "$TEST_HOME/.genki-claude-reset-backups" -maxdepth 2 -name manifest.tsv | wc -l | tr -d ' ')" = "1"

# 2. Running reset again on clean state is a no-op (no second backup created)
CLEAN_LOG="$TEST_HOME/clean.log"
HOME="$TEST_HOME" \
CLAUDE_DESKTOP_DATA_DIR="$DATA_DIR" \
  sh "$CLAUDE_DIR/reset.sh" >"$CLEAN_LOG" 2>&1

grep -F 'already in a clean post-install state' "$CLEAN_LOG" >/dev/null
test "$(find "$TEST_HOME/.genki-claude-reset-backups" -maxdepth 2 -name manifest.tsv | wc -l | tr -d ' ')" = "1"

# 3. Simulate test run creating fresh state
mkdir -p "$TEST_HOME/.claude" "$DATA_DIR/Claude-3p/configLibrary"
printf '{"env":{"ANTHROPIC_AUTH_TOKEN":"test-token"}}\n' > "$TEST_HOME/.claude/settings.json"
printf '{"appliedId":"test-id"}\n' > "$DATA_DIR/Claude-3p/configLibrary/_meta.json"

# 4. Restore latest backup replaces test state with exact original state
HOME="$TEST_HOME" \
CLAUDE_DESKTOP_DATA_DIR="$DATA_DIR" \
GENKI_CLAUDE_RESTORE_BACKUP=latest \
  sh "$CLAUDE_DIR/reset.sh"

grep -F 'orig-token' "$TEST_HOME/.claude/settings.json" >/dev/null
grep -F 'session-transcript' "$TEST_HOME/.claude/projects/chat.jsonl" >/dev/null
grep -F 'hasCompletedOnboarding' "$TEST_HOME/.claude.json" >/dev/null
grep -F 'playwright' "$DATA_DIR/Claude/claude_desktop_config.json" >/dev/null 2>&1 || grep -F '"pw"' "$DATA_DIR/Claude/claude_desktop_config.json" >/dev/null
grep -F 'orig-id' "$DATA_DIR/Claude-3p/configLibrary/_meta.json" >/dev/null
test -f "$TEST_HOME/Claude/important.txt"

# 5. ABSENT items created during test are cleaned up on restore
ABSENT_HOME="$TEST_HOME/absent-case"
mkdir -p "$ABSENT_HOME/.claude"
printf '{"keep":true}\n' > "$ABSENT_HOME/.claude/settings.json"

HOME="$ABSENT_HOME" sh "$CLAUDE_DIR/reset.sh"
test ! -e "$ABSENT_HOME/.claude"

# Simulate config.sh creating ~/.config/Claude-3p which did not exist originally
mkdir -p "$ABSENT_HOME/.config/Claude-3p/configLibrary" "$ABSENT_HOME/.claude"
printf '{"test":true}\n' > "$ABSENT_HOME/.config/Claude-3p/configLibrary/test.json"

HOME="$ABSENT_HOME" GENKI_CLAUDE_RESTORE_BACKUP=latest sh "$CLAUDE_DIR/reset.sh"
grep -F '"keep":true' "$ABSENT_HOME/.claude/settings.json" >/dev/null
test ! -e "$ABSENT_HOME/.config/Claude-3p"

printf 'Claude reset/restore test passed.\n'
