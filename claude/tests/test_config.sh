#!/usr/bin/env sh

set -eu

CLAUDE_DIR=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
FQ_PATH=${GENKI_FQ_PATH:-}
GENKI_DESKTOP_PROFILE_ID='7f3c9a2e-4d1b-4e8a-9c5f-2a6b8d0e4f1a'
export GENKI_CLAUDE_ANTHROPIC_AUTH_TOKEN='test-anthropic-token'
export GENKI_CLAUDE_ANTHROPIC_BASE_URL='https://claude.test.example'
unset XDG_CONFIG_HOME CLAUDE_DESKTOP_DATA_DIR GENKI_CLAUDE_DESKTOP_SKIP GENKI_CLAUDE_DESKTOP_NO_RESTART WSL_DISTRO_NAME WSL_INTEROP

if [ -z "$FQ_PATH" ] || [ ! -x "$FQ_PATH" ]; then
  printf 'Set GENKI_FQ_PATH to an executable fq v0.17.0 binary.\n' >&2
  exit 1
fi

TEST_HOME=$(mktemp -d "${TMPDIR:-/tmp}/genki-claude-test.XXXXXX")
trap 'rm -rf "$TEST_HOME"' EXIT HUP INT TERM

mkdir -p "$TEST_HOME/.claude"
cp "$CLAUDE_DIR/tests/fixtures/current/settings.json" "$TEST_HOME/.claude/settings.json"

HOME="$TEST_HOME" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

diff -u "$CLAUDE_DIR/tests/fixtures/expected/settings.json" "$TEST_HOME/.claude/settings.json"
test "$(find "$TEST_HOME/.claude" -name 'settings.json.bak.*' | wc -l | tr -d ' ')" = "1"

HOME="$TEST_HOME" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/mismatch/delete.json" \
GENKI_CLAUDE_ANTHROPIC_AUTH_TOKEN="must-not-overwrite-existing" \
GENKI_CLAUDE_ANTHROPIC_BASE_URL="https://must-not-overwrite.example" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

diff -u "$CLAUDE_DIR/tests/fixtures/expected/settings.json" "$TEST_HOME/.claude/settings.json"
test "$(find "$TEST_HOME/.claude" -name 'settings.json.bak.*' | wc -l | tr -d ' ')" = "2"

HOME="$TEST_HOME" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/delete/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

diff -u "$CLAUDE_DIR/tests/fixtures/expected/deleted.json" "$TEST_HOME/.claude/settings.json"
test "$(find "$TEST_HOME/.claude" -name 'settings.json.bak.*' | wc -l | tr -d ' ')" = "3"

HOME="$TEST_HOME" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/delete-any/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

diff -u "$CLAUDE_DIR/tests/fixtures/expected/deleted.json" "$TEST_HOME/.claude/settings.json"
test "$(find "$TEST_HOME/.claude" -name 'settings.json.bak.*' | wc -l | tr -d ' ')" = "4"

HOME="$TEST_HOME" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/delete-object/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

diff -u "$CLAUDE_DIR/tests/fixtures/expected/deleted-object.json" "$TEST_HOME/.claude/settings.json"
test "$(find "$TEST_HOME/.claude" -name 'settings.json.bak.*' | wc -l | tr -d ' ')" = "5"

if HOME="$TEST_HOME" \
  GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/invalid/settings.json" \
  GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
  GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh" >/dev/null 2>&1; then
  printf 'Claude installer unexpectedly accepted invalid JSON.\n' >&2
  exit 1
fi

diff -u "$CLAUDE_DIR/tests/fixtures/expected/deleted-object.json" "$TEST_HOME/.claude/settings.json"
test "$(find "$TEST_HOME/.claude" -name 'settings.json.bak.*' | wc -l | tr -d ' ')" = "5"

COMMENT_HOME="$TEST_HOME/comment"
COMMENT_OUTPUT="$TEST_HOME/comment-output.log"
mkdir -p "$COMMENT_HOME/.claude"
cp "$CLAUDE_DIR/tests/fixtures/comment/settings.json" "$COMMENT_HOME/.claude/settings.json"

if HOME="$COMMENT_HOME" \
  GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
  GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
  GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh" >"$COMMENT_OUTPUT" 2>&1; then
  printf 'Claude installer unexpectedly accepted JSON comments.\n' >&2
  exit 1
fi

grep -F 'Error: the existing Claude settings file is not a valid JSON object' "$COMMENT_OUTPUT" >/dev/null
diff -u "$CLAUDE_DIR/tests/fixtures/comment/settings.json" "$COMMENT_HOME/.claude/settings.json"
test "$(find "$COMMENT_HOME/.claude" -name 'settings.json.bak.*' | wc -l | tr -d ' ')" = "0"

DUPLICATE_HOME="$TEST_HOME/duplicate-hook"
mkdir -p "$DUPLICATE_HOME/.claude"
cp "$CLAUDE_DIR/tests/fixtures/duplicate-hook/settings.json" "$DUPLICATE_HOME/.claude/settings.json"

if HOME="$DUPLICATE_HOME" \
  GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
  GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
  GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh" >/dev/null 2>&1; then
  printf 'Claude installer unexpectedly accepted duplicate GENKI_HOOK_ID values.\n' >&2
  exit 1
fi

diff -u "$CLAUDE_DIR/tests/fixtures/duplicate-hook/settings.json" "$DUPLICATE_HOME/.claude/settings.json"
test "$(find "$DUPLICATE_HOME/.claude" -name 'settings.json.bak.*' | wc -l | tr -d ' ')" = "0"

APPEND_HOME="$TEST_HOME/append-hook"
mkdir -p "$APPEND_HOME/.claude"
cp "$CLAUDE_DIR/tests/fixtures/append-hook/settings.json" "$APPEND_HOME/.claude/settings.json"

HOME="$APPEND_HOME" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

test "$("$FQ_PATH" -r '[.hooks.PreToolUse[].hooks[].command | select(startswith("GENKI_HOOK_ID=deny_nested_agent;"))] | length' "$APPEND_HOME/.claude/settings.json")" = "1"
test "$("$FQ_PATH" -r '[.hooks.PreToolUse[].hooks[].command | select(startswith("GENKI_HOOK_ID=deny_nested_agent_2;"))] | length' "$APPEND_HOME/.claude/settings.json")" = "1"
test "$("$FQ_PATH" -r '[.hooks.PreToolUse[].hooks[].command | select(. == "existing-bash-hook")] | length' "$APPEND_HOME/.claude/settings.json")" = "1"
test "$(find "$APPEND_HOME/.claude" -name 'settings.json.bak.*' | wc -l | tr -d ' ')" = "1"

EMPTY_BASE_URL_HOME="$TEST_HOME/empty-base-url"
mkdir -p "$EMPTY_BASE_URL_HOME/.claude"
cp "$CLAUDE_DIR/tests/fixtures/empty-base-url/settings.json" "$EMPTY_BASE_URL_HOME/.claude/settings.json"

HOME="$EMPTY_BASE_URL_HOME" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
GENKI_CLAUDE_ANTHROPIC_BASE_URL="https://claude.empty-replacement.example" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

test "$("$FQ_PATH" -r '.env.ANTHROPIC_BASE_URL' "$EMPTY_BASE_URL_HOME/.claude/settings.json")" = "https://claude.empty-replacement.example"
test "$("$FQ_PATH" -r '.env.ANTHROPIC_AUTH_TOKEN' "$EMPTY_BASE_URL_HOME/.claude/settings.json")" = "existing-token"

EMPTY_INPUT_HOME="$TEST_HOME/empty-input"
mkdir -p "$EMPTY_INPUT_HOME/.claude"
cp "$CLAUDE_DIR/tests/fixtures/empty-input/settings.json" "$EMPTY_INPUT_HOME/.claude/settings.json"

HOME="$EMPTY_INPUT_HOME" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
GENKI_CLAUDE_ANTHROPIC_AUTH_TOKEN='' \
GENKI_CLAUDE_ANTHROPIC_BASE_URL='' \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

test "$("$FQ_PATH" -r '.env.ANTHROPIC_BASE_URL' "$EMPTY_INPUT_HOME/.claude/settings.json")" = ""
test "$("$FQ_PATH" -r '.env | has("ANTHROPIC_AUTH_TOKEN")' "$EMPTY_INPUT_HOME/.claude/settings.json")" = "false"

PIPE_HOME="$TEST_HOME/pipe"
mkdir -p "$PIPE_HOME/.claude"
cp "$CLAUDE_DIR/tests/fixtures/current/settings.json" "$PIPE_HOME/.claude/settings.json"

curl -fsSL "file://$CLAUDE_DIR/config.sh" | \
  HOME="$PIPE_HOME" \
  GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
  GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
  GENKI_FQ_PATH="$FQ_PATH" \
  sh

diff -u "$CLAUDE_DIR/tests/fixtures/expected/settings.json" "$PIPE_HOME/.claude/settings.json"
test "$(find "$PIPE_HOME/.claude" -name 'settings.json.bak.*' | wc -l | tr -d ' ')" = "1"

# Verify Claude Desktop 3P configuration generated during normal run
DESKTOP_ROOT="$TEST_HOME/.config"
DESKTOP_PROFILE="$DESKTOP_ROOT/Claude-3p/configLibrary/${GENKI_DESKTOP_PROFILE_ID}.json"
DESKTOP_META="$DESKTOP_ROOT/Claude-3p/configLibrary/_meta.json"
DESKTOP_THREEP_CFG="$DESKTOP_ROOT/Claude-3p/claude_desktop_config.json"
DESKTOP_NORMAL_CFG="$DESKTOP_ROOT/Claude/claude_desktop_config.json"

test "$("$FQ_PATH" -r '.inferenceProvider' "$DESKTOP_PROFILE")" = "gateway"
test "$("$FQ_PATH" -r '.inferenceCredentialKind' "$DESKTOP_PROFILE")" = "static"
test "$("$FQ_PATH" -r '.inferenceGatewayBaseUrl' "$DESKTOP_PROFILE")" = "https://claude.test.example"
test "$("$FQ_PATH" -r '.inferenceGatewayApiKey' "$DESKTOP_PROFILE")" = "test-anthropic-token"
test "$("$FQ_PATH" -r '.inferenceGatewayAuthScheme' "$DESKTOP_PROFILE")" = "bearer"
test "$("$FQ_PATH" -r '.disableDeploymentModeChooser' "$DESKTOP_PROFILE")" = "true"
test "$("$FQ_PATH" -r '.appliedId' "$DESKTOP_META")" = "$GENKI_DESKTOP_PROFILE_ID"
test "$("$FQ_PATH" -r '.entries | length' "$DESKTOP_META")" = "1"
test "$("$FQ_PATH" -r '.entries[0].id' "$DESKTOP_META")" = "$GENKI_DESKTOP_PROFILE_ID"
test "$("$FQ_PATH" -r '.entries[0].name' "$DESKTOP_META")" = "Genki"
test "$("$FQ_PATH" -r '.deploymentMode' "$DESKTOP_THREEP_CFG")" = "3p"
test "$("$FQ_PATH" -r '.deploymentMode' "$DESKTOP_NORMAL_CFG")" = "3p"

# Repeated runs with identical Desktop config must not create unnecessary backups
test "$(find "$DESKTOP_ROOT" -name '*.bak.*' | wc -l | tr -d ' ')" = "0"

# Empty credentials must skip creating Claude Desktop config
test ! -e "$EMPTY_INPUT_HOME/.config/Claude-3p"
test ! -e "$EMPTY_INPUT_HOME/.config/Claude"

# Preserve existing MCP config, other _meta.json entries, custom profile keys, handle spaces in path, and strip trailing slash
MERGE_DESKTOP_HOME="$TEST_HOME/merge-desktop"
MERGE_DESKTOP_DATA="$MERGE_DESKTOP_HOME/Application Support"
mkdir -p "$MERGE_DESKTOP_HOME/.claude" "$MERGE_DESKTOP_DATA/Claude" "$MERGE_DESKTOP_DATA/Claude-3p/configLibrary"
printf '{"env":{"ANTHROPIC_AUTH_TOKEN":"rotated-token","ANTHROPIC_BASE_URL":"  https://llm-internal.genkisol.com///  "}}\n' > "$MERGE_DESKTOP_HOME/.claude/settings.json"
printf '{"mcpServers":{"playwright":{"command":"npx"}},"deploymentMode":"1p"}\n' > "$MERGE_DESKTOP_DATA/Claude/claude_desktop_config.json"
printf '{"mcpServers":{"local":{"command":"node"}}}\n' > "$MERGE_DESKTOP_DATA/Claude-3p/claude_desktop_config.json"
printf '{"appliedId":"11111111-1111-4111-8111-111111111111","entries":[{"id":"11111111-1111-4111-8111-111111111111","name":"Default"},{"id":"%s","name":"OldName","extra":"keep"}]}\n' "$GENKI_DESKTOP_PROFILE_ID" > "$MERGE_DESKTOP_DATA/Claude-3p/configLibrary/_meta.json"
printf '{"coworkEgressAllowedHosts":["*.genkisol.com"],"inferenceGatewayApiKey":"enc:old"}\n' > "$MERGE_DESKTOP_DATA/Claude-3p/configLibrary/${GENKI_DESKTOP_PROFILE_ID}.json"

HOME="$MERGE_DESKTOP_HOME" \
CLAUDE_DESKTOP_DATA_DIR="$MERGE_DESKTOP_DATA" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

MERGED_PROFILE="$MERGE_DESKTOP_DATA/Claude-3p/configLibrary/${GENKI_DESKTOP_PROFILE_ID}.json"
MERGED_META="$MERGE_DESKTOP_DATA/Claude-3p/configLibrary/_meta.json"
MERGED_NORMAL="$MERGE_DESKTOP_DATA/Claude/claude_desktop_config.json"
MERGED_THREEP="$MERGE_DESKTOP_DATA/Claude-3p/claude_desktop_config.json"

test "$("$FQ_PATH" -r '.inferenceGatewayBaseUrl' "$MERGED_PROFILE")" = "https://llm-internal.genkisol.com"
test "$("$FQ_PATH" -r '.inferenceGatewayApiKey' "$MERGED_PROFILE")" = "rotated-token"
test "$("$FQ_PATH" -r '.coworkEgressAllowedHosts[0]' "$MERGED_PROFILE")" = "*.genkisol.com"
test "$("$FQ_PATH" -r '.appliedId' "$MERGED_META")" = "$GENKI_DESKTOP_PROFILE_ID"
test "$("$FQ_PATH" -r '.entries | length' "$MERGED_META")" = "2"
test "$("$FQ_PATH" -r '.entries[0].name' "$MERGED_META")" = "Default"
test "$("$FQ_PATH" -r '.entries[1].name' "$MERGED_META")" = "Genki"
test "$("$FQ_PATH" -r '.entries[1].extra' "$MERGED_META")" = "keep"
test "$("$FQ_PATH" -r '.deploymentMode' "$MERGED_NORMAL")" = "3p"
test "$("$FQ_PATH" -r '.mcpServers.playwright.command' "$MERGED_NORMAL")" = "npx"
test "$("$FQ_PATH" -r '.deploymentMode' "$MERGED_THREEP")" = "3p"
test "$("$FQ_PATH" -r '.mcpServers.local.command' "$MERGED_THREEP")" = "node"
test "$(find "$MERGE_DESKTOP_DATA" -name '*.bak.*' | wc -l | tr -d ' ')" = "4"

# Non-HTTPS non-loopback base URL skips Desktop config with warning
BAD_URL_HOME="$TEST_HOME/bad-url"
BAD_URL_LOG="$TEST_HOME/bad-url.log"
mkdir -p "$BAD_URL_HOME/.claude"
printf '{"env":{"ANTHROPIC_AUTH_TOKEN":"tok","ANTHROPIC_BASE_URL":"http://insecure.example.com"}}\n' > "$BAD_URL_HOME/.claude/settings.json"

HOME="$BAD_URL_HOME" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh" >"$BAD_URL_LOG" 2>&1

grep -F 'Warning: Skipping Claude Desktop configuration' "$BAD_URL_LOG" >/dev/null
test ! -e "$BAD_URL_HOME/.config/Claude-3p"

# GENKI_CLAUDE_DESKTOP_SKIP=1 skips Desktop config
SKIP_HOME="$TEST_HOME/skip-desktop"
mkdir -p "$SKIP_HOME/.claude"
HOME="$SKIP_HOME" \
GENKI_CLAUDE_DESKTOP_SKIP=1 \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

test ! -e "$SKIP_HOME/.config/Claude-3p"
test ! -e "$SKIP_HOME/.config/Claude"

# WSL environment skips Linux Desktop config unless CLAUDE_DESKTOP_DATA_DIR is set
WSL_HOME="$TEST_HOME/wsl-desktop"
mkdir -p "$WSL_HOME/.claude"
HOME="$WSL_HOME" \
WSL_DISTRO_NAME="Ubuntu" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

test ! -e "$WSL_HOME/.config/Claude-3p"

# Invalid _meta.json entries shape fails cleanly without mutating any Desktop files
BAD_META_HOME="$TEST_HOME/bad-meta"
BAD_META_DATA="$BAD_META_HOME/desktop"
mkdir -p "$BAD_META_HOME/.claude" "$BAD_META_DATA/Claude" "$BAD_META_DATA/Claude-3p/configLibrary"
printf '{"deploymentMode":"1p"}\n' > "$BAD_META_DATA/Claude/claude_desktop_config.json"
printf '{"entries":"not-an-array"}\n' > "$BAD_META_DATA/Claude-3p/configLibrary/_meta.json"

if HOME="$BAD_META_HOME" \
  CLAUDE_DESKTOP_DATA_DIR="$BAD_META_DATA" \
  GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
  GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
  GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh" >/dev/null 2>&1; then
  printf 'Claude installer unexpectedly accepted invalid Claude Desktop _meta.json.\n' >&2
  exit 1
fi

test "$("$FQ_PATH" -r '.deploymentMode' "$BAD_META_DATA/Claude/claude_desktop_config.json")" = "1p"
test ! -e "$BAD_META_DATA/Claude-3p/configLibrary/${GENKI_DESKTOP_PROFILE_ID}.json"

# Simulate Claude Desktop encrypting inferenceGatewayApiKey in place:
# re-running with unchanged credentials must preserve the encrypted key and avoid backups/restarts.
ENC_HOME="$TEST_HOME/encrypted-preserve"
ENC_DATA="$ENC_HOME/desktop"
ENC_LOG="$TEST_HOME/encrypted-preserve.log"
mkdir -p "$ENC_HOME/.claude"
printf '{"env":{"ANTHROPIC_AUTH_TOKEN":"my-key-1","ANTHROPIC_BASE_URL":"https://llm-internal.genkisol.com"}}\n' > "$ENC_HOME/.claude/settings.json"

HOME="$ENC_HOME" \
CLAUDE_DESKTOP_DATA_DIR="$ENC_DATA" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

ENC_PROFILE="$ENC_DATA/Claude-3p/configLibrary/${GENKI_DESKTOP_PROFILE_ID}.json"
"$FQ_PATH" -d json -V '.inferenceGatewayApiKey = "enc:v1:simulated-ciphertext"' "$ENC_PROFILE" < /dev/null > "$ENC_PROFILE.tmp"
mv "$ENC_PROFILE.tmp" "$ENC_PROFILE"

HOME="$ENC_HOME" \
CLAUDE_DESKTOP_DATA_DIR="$ENC_DATA" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh" >"$ENC_LOG" 2>&1

grep -F 'Claude Desktop 3P configuration is already up to date' "$ENC_LOG" >/dev/null
test "$("$FQ_PATH" -r '.inferenceGatewayApiKey' "$ENC_PROFILE")" = "enc:v1:simulated-ciphertext"
test "$(find "$ENC_DATA" -name '*.bak.*' | wc -l | tr -d ' ')" = "0"

# Rotating token in settings.json must replace the encrypted key with the new token
printf '{"env":{"ANTHROPIC_AUTH_TOKEN":"my-key-2","ANTHROPIC_BASE_URL":"https://llm-internal.genkisol.com"}}\n' > "$ENC_HOME/.claude/settings.json"

HOME="$ENC_HOME" \
CLAUDE_DESKTOP_DATA_DIR="$ENC_DATA" \
GENKI_CLAUDE_SETTINGS_URL="file://$CLAUDE_DIR/tests/fixtures/source/settings.json" \
GENKI_CLAUDE_DELETE_URL="file://$CLAUDE_DIR/tests/fixtures/source/delete.json" \
GENKI_FQ_PATH="$FQ_PATH" \
  sh "$CLAUDE_DIR/config.sh"

test "$("$FQ_PATH" -r '.inferenceGatewayApiKey' "$ENC_PROFILE")" = "my-key-2"
test "$(find "$ENC_DATA" -name '*.bak.*' | wc -l | tr -d ' ')" = "1"

printf 'Claude installer test passed.\n'
