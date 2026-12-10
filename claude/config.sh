#!/usr/bin/env sh

set -eu

REPOSITORY_RAW_URL="https://raw.githubusercontent.com/genkisystem/config-genki-ai-tools/main"
FQ_VERSION="0.17.0"
CLAUDE_DESKTOP_PROFILE_ID="7f3c9a2e-4d1b-4e8a-9c5f-2a6b8d0e4f1a"
CLAUDE_DESKTOP_PROFILE_NAME="Genki"

CONFIG_BASE_URL="${GENKI_CONFIG_BASE_URL:-$REPOSITORY_RAW_URL}"
SETTINGS_URL="${GENKI_CLAUDE_SETTINGS_URL:-${CONFIG_BASE_URL%/}/claude/settings.json}"
DELETE_URL="${GENKI_CLAUDE_DELETE_URL:-${CONFIG_BASE_URL%/}/claude/delete.json}"
SETTINGS_PATH="${CLAUDE_SETTINGS_PATH:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json}"

umask 077

TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/genki-claude-config.XXXXXX")
ACTIVE_STAGE=""
TTY_STATE=""

cleanup() {
  if [ -n "$TTY_STATE" ]; then
    stty "$TTY_STATE" < /dev/tty >/dev/null 2>&1 || true
  fi
  if [ -n "$ACTIVE_STAGE" ]; then
    rm -f "$ACTIVE_STAGE"
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT HUP INT TERM

log() {
  printf '%s\n' "$*"
}

fail() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

download() {
  curl -fsSL --retry 3 --connect-timeout 15 "$1" -o "$2"
}

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    fail "sha256sum or shasum is required to verify fq"
  fi
}

install_fq() {
  if [ -n "${GENKI_FQ_PATH:-}" ]; then
    [ -x "$GENKI_FQ_PATH" ] || fail "GENKI_FQ_PATH is not executable: $GENKI_FQ_PATH"
    FQ_PATH=$GENKI_FQ_PATH
    return
  fi

  os=$(uname -s)
  arch=$(uname -m)

  case "$os/$arch" in
    Darwin/arm64|Darwin/aarch64)
      asset="fq_${FQ_VERSION}_macos_arm64.zip"
      expected="b3007aa0d2ade57eeb21b7cec14ef71ac8adc5ce34221045aece68efd539ff34"
      archive_type="zip"
      ;;
    Darwin/x86_64|Darwin/amd64)
      asset="fq_${FQ_VERSION}_macos_amd64.zip"
      expected="55221b37ad199005777f2e2b00528f2eb6f5cdb74e174a4230d24c6796d61ad8"
      archive_type="zip"
      ;;
    Linux/arm64|Linux/aarch64)
      asset="fq_${FQ_VERSION}_linux_arm64.tar.gz"
      expected="217eba0d2cd03c8cbf9c54e45ecb9700b7100d592b71410ee3628c6d423cd328"
      archive_type="tar"
      ;;
    Linux/x86_64|Linux/amd64)
      asset="fq_${FQ_VERSION}_linux_amd64.tar.gz"
      expected="41c277c59dffacfba9c9f9f4ad3a75bef591d341e40b9ac89fc85acbdf645fee"
      archive_type="tar"
      ;;
    *) fail "fq does not provide a supported binary for $os/$arch" ;;
  esac

  archive="$TMP_DIR/$asset"
  download "https://github.com/wader/fq/releases/download/v${FQ_VERSION}/${asset}" "$archive"
  actual=$(sha256 "$archive")
  [ "$actual" = "$expected" ] || fail "checksum verification failed for $asset"

  extract_dir="$TMP_DIR/fq"
  mkdir -p "$extract_dir"
  if [ "$archive_type" = "zip" ]; then
    command -v unzip >/dev/null 2>&1 || fail "unzip is required to extract fq"
    unzip -q "$archive" -d "$extract_dir"
  else
    command -v tar >/dev/null 2>&1 || fail "tar is required to extract fq"
    tar -xzf "$archive" -C "$extract_dir"
  fi

  FQ_PATH="$extract_dir/fq"
  [ -f "$FQ_PATH" ] || fail "fq executable was not found in $asset"
  chmod +x "$FQ_PATH"
}

backup_target_file() {
  backup_src=$1
  if [ -f "$backup_src" ]; then
    timestamp=$(date '+%Y%m%d%H%M%S')
    backup="${backup_src}.bak.${timestamp}"
    if [ -e "$backup" ]; then
      backup="${backup}.$$"
    fi
    cp -p "$backup_src" "$backup"
    log "Backup: $backup"
  fi
}

backup_file() {
  backup_target_file "$SETTINGS_PATH"
}

assert_valid_json_object() {
  if ! "$FQ_PATH" -R -s -V '
    fromjson
    | if type == "object" then
        .
      else
        error("the top-level JSON value must be an object")
      end
  ' "$1" < /dev/null > /dev/null; then
    fail "$2 is not a valid JSON object"
  fi
}

write_token_input() {
  token_input=$1
  printf 'null\n' > "$token_input"

  token_exists=$(
    "$FQ_PATH" -r '
      has("env")
      and (.env | type == "object")
      and (.env | has("ANTHROPIC_AUTH_TOKEN"))
    ' "$TMP_DIR/current.json" < /dev/null
  ) || fail "could not inspect the existing Claude authentication configuration"

  case "$token_exists" in
    true) return ;;
    false) ;;
    *) fail "could not determine whether ANTHROPIC_AUTH_TOKEN already exists" ;;
  esac

  if [ "${GENKI_CLAUDE_ANTHROPIC_AUTH_TOKEN+x}" = "x" ]; then
    token=$GENKI_CLAUDE_ANTHROPIC_AUTH_TOKEN
  else
    TTY_STATE=$(stty -g < /dev/tty 2>/dev/null) || \
      fail "a terminal is required to enter ANTHROPIC_AUTH_TOKEN; set GENKI_CLAUDE_ANTHROPIC_AUTH_TOKEN for non-interactive use"
    printf 'Enter Claude ANTHROPIC_AUTH_TOKEN: ' > /dev/tty
    stty -echo < /dev/tty
    if ! IFS= read -r token < /dev/tty; then
      stty "$TTY_STATE" < /dev/tty
      TTY_STATE=""
      printf '\n' > /dev/tty
      fail "could not read ANTHROPIC_AUTH_TOKEN"
    fi
    stty "$TTY_STATE" < /dev/tty
    TTY_STATE=""
    printf '\n' > /dev/tty
  fi

  if [ -z "$token" ]; then
    unset token
    return
  fi

  token_raw="$TMP_DIR/token.txt"
  printf '%s' "$token" > "$token_raw"
  chmod 600 "$token_raw"
  if ! "$FQ_PATH" -R -s '.' "$token_raw" < /dev/null > "$token_input"; then
    fail "could not encode ANTHROPIC_AUTH_TOKEN"
  fi
  rm -f "$token_raw"
  unset token
}

write_base_url_input() {
  base_url_input=$1
  printf 'null\n' > "$base_url_input"

  base_url_exists=$(
    "$FQ_PATH" -r '
      has("env")
      and (.env | type == "object")
      and (.env | has("ANTHROPIC_BASE_URL"))
      and (.env.ANTHROPIC_BASE_URL | type == "string")
      and (.env.ANTHROPIC_BASE_URL | test("\\S"))
    ' "$TMP_DIR/current.json" < /dev/null
  ) || fail "could not inspect the existing Claude base URL configuration"

  case "$base_url_exists" in
    true) return ;;
    false) ;;
    *) fail "could not determine whether ANTHROPIC_BASE_URL already has a value" ;;
  esac

  if [ "${GENKI_CLAUDE_ANTHROPIC_BASE_URL+x}" = "x" ]; then
    base_url=$GENKI_CLAUDE_ANTHROPIC_BASE_URL
  else
    printf 'Enter Claude ANTHROPIC_BASE_URL: ' > /dev/tty
    if ! IFS= read -r base_url < /dev/tty; then
      fail "could not read ANTHROPIC_BASE_URL"
    fi
  fi

  case "$base_url" in
    *[![:space:]]*) ;;
    *)
      unset base_url
      return
      ;;
  esac

  base_url_raw="$TMP_DIR/base-url.txt"
  printf '%s' "$base_url" > "$base_url_raw"
  chmod 600 "$base_url_raw"
  if ! "$FQ_PATH" -R -s '.' "$base_url_raw" < /dev/null > "$base_url_input"; then
    fail "could not encode ANTHROPIC_BASE_URL"
  fi
  rm -f "$base_url_raw"
  unset base_url
}

FQ_QUERY='
def manifest_paths:
  def descend($path):
    if type == "object" then
      to_entries[] | .key as $key | .value | descend($path + [$key])
    else
      $path
    end;
  descend([]);

def prune_empty_objects:
  walk(if type == "object" then with_entries(select(.value != {})) else . end);

def block_anchor_id:
  [
    .hooks[]?
    | select(.type? == "command")
    | .command?
    | select(type == "string")
    | select(contains("GENKI_HOOK_ID="))
    | if test("GENKI_HOOK_ID=[A-Za-z0-9_-]+;") then
        split("GENKI_HOOK_ID=")[1] | split(";")[0]
      else
        error("invalid GENKI_HOOK_ID marker")
      end
  ] as $ids
  | if ($ids | length) == 0 then
      null
    elif ($ids | length) == 1 then
      $ids[0]
    else
      error("a managed hook matcher block must contain exactly one GENKI_HOOK_ID")
    end;

def managed_hook_blocks:
  (.hooks // {})
  | if type == "object" then . else error("settings.hooks must be an object") end
  | to_entries[]
  | if (.value | type) == "array" then . else error("each hook event must be an array") end
  | .key as $event
  | .value[]
  | . as $block
  | (block_anchor_id) as $id
  | select($id != null)
  | {event: $event, id: $id, block: $block};

def without_managed_hook_blocks:
  . as $settings
  | reduce ((.hooks // {}) | keys[]) as $event (
      $settings;
      (.hooks[$event] | map(select(block_anchor_id == null))) as $regular_blocks
      | if ($regular_blocks | length) == 0 then
          del(.hooks[$event])
        else
          .hooks[$event] = $regular_blocks
        end
    )
  | if .hooks? == {} then del(.hooks) else . end;

def matching_hook_blocks($settings; $id):
  [
    ($settings.hooks // {} | to_entries[]) as $event
    | ($event.value | to_entries[]) as $indexed_block
    | $indexed_block.value.hooks[]?
    | select(.type? == "command")
    | .command?
    | select(type == "string")
    | select(contains("GENKI_HOOK_ID=" + $id + ";"))
    | {event: $event.key, index: $indexed_block.key}
  ];

def append_hook_block($event; $block):
  if .hooks? == null then .hooks = {} else . end
  | if .hooks[$event]? == null then .hooks[$event] = [] else . end
  | .hooks[$event] += [$block];

def remove_hook_block($event; $index):
  delpaths([["hooks", $event, $index]])
  | if (.hooks[$event] | length) == 0 then del(.hooks[$event]) else . end
  | if .hooks == {} then del(.hooks) else . end;

def upsert_managed_hook_blocks($settings; $managed_blocks):
  reduce $managed_blocks[] as $managed (
    $settings;
    (matching_hook_blocks(.; $managed.id)) as $matches
    | if ($matches | length) > 1 then
        error("duplicate GENKI_HOOK_ID=" + $managed.id)
      elif ($matches | length) == 0 then
        append_hook_block($managed.event; $managed.block)
      else
        $matches[0] as $match
        | if $match.event == $managed.event then
            setpath(["hooks", $match.event, $match.index]; $managed.block)
          else
            remove_hook_block($match.event; $match.index)
            | append_hook_block($managed.event; $managed.block)
          end
      end
  );

.[0] as $current
| .[1] as $incoming
| .[3] as $prompted_token
| .[4] as $prompted_base_url
| (
    $incoming
    | if $prompted_token == null then
        delpaths([["env", "ANTHROPIC_AUTH_TOKEN"]])
      else
        setpath(["env", "ANTHROPIC_AUTH_TOKEN"]; $prompted_token)
      end
    | if $prompted_base_url == null then
        delpaths([["env", "ANTHROPIC_BASE_URL"]])
      else
        setpath(["env", "ANTHROPIC_BASE_URL"]; $prompted_base_url)
      end
  ) as $effective_incoming
| ($effective_incoming | [managed_hook_blocks]) as $managed_blocks
| if (($managed_blocks | map(.id) | unique | length) != ($managed_blocks | length)) then
    error("duplicate GENKI_HOOK_ID in managed Claude settings")
  else
    .
  end
| reduce $managed_blocks[] as $managed (
    $current;
    if (matching_hook_blocks($current; $managed.id) | length) > 1 then
      error("duplicate GENKI_HOOK_ID=" + $managed.id + " in current Claude settings")
    else
      .
    end
  ) as $validated_current
| ($effective_incoming | without_managed_hook_blocks) as $regular_incoming
| ($validated_current * $regular_incoming) as $base_merged
| upsert_managed_hook_blocks($base_merged; $managed_blocks) as $merged
| .[2] as $manifest
| reduce ($manifest | manifest_paths) as $path (
    $merged;
    ($manifest | getpath($path)) as $expected
    | (try getpath($path) catch null) as $actual
    | if (
        $expected == "__GENKI_DELETE_ANY__"
        or (($actual | type) == ($expected | type) and $actual == $expected)
      ) then
        delpaths([$path])
      else
        .
      end
  )
| prune_empty_objects
'

command -v curl >/dev/null 2>&1 || fail "curl is required"

log "Downloading managed Claude configuration..."
download "$SETTINGS_URL" "$TMP_DIR/settings.json"
download "$DELETE_URL" "$TMP_DIR/delete.json"
install_fq

target_dir=$(dirname "$SETTINGS_PATH")
mkdir -p "$target_dir"

if [ -f "$SETTINGS_PATH" ]; then
  cp "$SETTINGS_PATH" "$TMP_DIR/current.json"
else
  printf '{}\n' > "$TMP_DIR/current.json"
fi

assert_valid_json_object "$TMP_DIR/current.json" "the existing Claude settings file"
assert_valid_json_object "$TMP_DIR/settings.json" "the downloaded Claude settings file"
assert_valid_json_object "$TMP_DIR/delete.json" "the downloaded Claude deletion file"
write_token_input "$TMP_DIR/token.json"
write_base_url_input "$TMP_DIR/base-url.json"

ACTIVE_STAGE=$(mktemp "$target_dir/.genki-config.XXXXXX")
if ! "$FQ_PATH" -d json -Vs "$FQ_QUERY" \
  "$TMP_DIR/current.json" \
  "$TMP_DIR/settings.json" \
  "$TMP_DIR/delete.json" \
  "$TMP_DIR/token.json" \
  "$TMP_DIR/base-url.json" \
  < /dev/null > "$ACTIVE_STAGE"; then
  fail "could not merge Claude settings; the existing file was left unchanged"
fi

assert_valid_json_object "$ACTIVE_STAGE" "the merged Claude settings file"

chmod 600 "$ACTIVE_STAGE"
backup_file
mv -f "$ACTIVE_STAGE" "$SETTINGS_PATH"
ACTIVE_STAGE=""

is_wsl() {
  if [ -n "${WSL_DISTRO_NAME:-}" ] || [ -n "${WSL_INTEROP:-}" ]; then
    return 0
  fi
  if [ -r /proc/version ] && grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null; then
    return 0
  fi
  return 1
}

resolve_desktop_dirs() {
  if [ -n "${CLAUDE_DESKTOP_DATA_DIR:-}" ]; then
    desktop_base=${CLAUDE_DESKTOP_DATA_DIR%/}
    DESKTOP_NORMAL_DIR="${desktop_base}/Claude"
    DESKTOP_THREEP_DIR="${desktop_base}/Claude-3p"
    return 0
  fi

  desktop_os=$(uname -s)
  case "$desktop_os" in
    Darwin)
      DESKTOP_NORMAL_DIR="$HOME/Library/Application Support/Claude"
      DESKTOP_THREEP_DIR="$HOME/Library/Application Support/Claude-3p"
      return 0
      ;;
    Linux)
      if is_wsl; then
        log "Skipping Claude Desktop configuration on WSL. Run claude/config.ps1 in Windows PowerShell to configure Claude Desktop on Windows."
        return 1
      fi
      case "${XDG_CONFIG_HOME:-}" in
        /*) desktop_xdg_base=${XDG_CONFIG_HOME%/} ;;
        *) desktop_xdg_base="$HOME/.config" ;;
      esac
      DESKTOP_NORMAL_DIR="${desktop_xdg_base}/Claude"
      DESKTOP_THREEP_DIR="${desktop_xdg_base}/Claude-3p"
      return 0
      ;;
    *)
      log "Skipping Claude Desktop configuration: unsupported OS ($desktop_os)."
      return 1
      ;;
  esac
}

load_existing_json_or_empty() {
  src_file=$1
  dst_file=$2
  src_label=$3

  if [ -f "$src_file" ]; then
    cp "$src_file" "$dst_file"
  else
    printf '{}\n' > "$dst_file"
  fi
  assert_valid_json_object "$dst_file" "$src_label"
}

commit_json_file() {
  commit_src=$1
  commit_dst=$2
  commit_label=$3

  assert_valid_json_object "$commit_src" "$commit_label"

  if [ -f "$commit_dst" ] && cmp -s "$commit_dst" "$commit_src"; then
    chmod 600 "$commit_dst"
    return 0
  fi

  commit_dir=$(dirname "$commit_dst")
  mkdir -p "$commit_dir"

  ACTIVE_STAGE=$(mktemp "$commit_dir/.genki-config.XXXXXX")
  cp "$commit_src" "$ACTIVE_STAGE"
  chmod 600 "$ACTIVE_STAGE"
  backup_target_file "$commit_dst"
  mv -f "$ACTIVE_STAGE" "$commit_dst"
  ACTIVE_STAGE=""
  log "Updated: $commit_dst"
}

DESKTOP_DEPLOYMENT_QUERY='
.deploymentMode = "3p"
'

DESKTOP_PROFILE_QUERY='
.[0] as $current
| .[1] as $creds
| $current
| .inferenceProvider = "gateway"
| .inferenceCredentialKind = "static"
| .inferenceGatewayBaseUrl = $creds.base_url
| (
    if $creds.preserve_key
      and (.inferenceGatewayApiKey? | type == "string")
      and (.inferenceGatewayApiKey | test("\\S"))
    then
      .
    else
      .inferenceGatewayApiKey = $creds.token
    end
  )
| .inferenceGatewayAuthScheme = "bearer"
| .disableDeploymentModeChooser = true
'

DESKTOP_META_QUERY='
.[0] as $current
| .[1] as $profile
| (
    if ($current | has("entries")) then
      if ($current.entries | type) == "array" then
        $current
      else
        error("Claude Desktop _meta.json entries must be an array")
      end
    else
      $current + {entries: []}
    end
  )
| if ([.entries[] | select(type == "object" and .id? == $profile.id)] | length) > 0 then
    .entries = [
      .entries[]
      | if (type == "object" and .id? == $profile.id) then
          . + {id: $profile.id, name: $profile.name}
        else
          .
        end
    ]
  else
    .entries += [{id: $profile.id, name: $profile.name}]
  end
| .appliedId = $profile.id
'

file_needs_update() {
  check_src=$1
  check_dst=$2
  if [ ! -f "$check_dst" ] || ! cmp -s "$check_dst" "$check_src"; then
    return 0
  fi
  return 1
}

is_claude_desktop_running() {
  command -v pgrep >/dev/null 2>&1 || return 1
  case "$(uname -s)" in
    Darwin)
      pgrep -x Claude >/dev/null 2>&1
      ;;
    Linux)
      pgrep -x claude-desktop >/dev/null 2>&1
      ;;
    *)
      return 1
      ;;
  esac
}

quit_claude_desktop() {
  command -v pkill >/dev/null 2>&1 || return 1
  case "$(uname -s)" in
    Darwin)
      quit_proc="Claude"
      ;;
    Linux)
      quit_proc="claude-desktop"
      ;;
    *)
      return 1
      ;;
  esac

  log "Closing Claude Desktop to apply updated configuration..."
  pkill -TERM -x "$quit_proc" >/dev/null 2>&1 || true

  wait_sec=0
  while [ "$wait_sec" -lt 8 ] && is_claude_desktop_running; do
    sleep 1
    wait_sec=$((wait_sec + 1))
  done

  if is_claude_desktop_running; then
    pkill -KILL -x "$quit_proc" >/dev/null 2>&1 || true
    wait_sec=0
    while [ "$wait_sec" -lt 3 ] && is_claude_desktop_running; do
      sleep 1
      wait_sec=$((wait_sec + 1))
    done
  fi

  if is_claude_desktop_running; then
    return 1
  fi
  return 0
}

reopen_claude_desktop() {
  case "$(uname -s)" in
    Darwin)
      log "Reopening Claude Desktop..."
      if command -v open >/dev/null 2>&1; then
        if ! open -b com.anthropic.claudefordesktop >/dev/null 2>&1; then
          open -a Claude >/dev/null 2>&1 || log "Warning: could not reopen Claude Desktop automatically. Please open it manually."
        fi
      else
        log "Warning: could not reopen Claude Desktop automatically. Please open it manually."
      fi
      ;;
    Linux)
      if command -v claude-desktop >/dev/null 2>&1; then
        log "Reopening Claude Desktop..."
        nohup claude-desktop >/dev/null 2>&1 </dev/null &
      else
        log "Warning: could not reopen Claude Desktop automatically. Please open it manually."
      fi
      ;;
  esac
}

desktop_restart_allowed() {
  if [ -n "${CLAUDE_DESKTOP_DATA_DIR:-}" ]; then
    return 1
  fi
  case "${GENKI_CLAUDE_DESKTOP_NO_RESTART:-}" in
    1|true|TRUE|yes|YES)
      return 1
      ;;
  esac
  return 0
}

configure_claude_desktop() {
  case "${GENKI_CLAUDE_DESKTOP_SKIP:-}" in
    1|true|TRUE|yes|YES)
      log "Skipping Claude Desktop configuration (GENKI_CLAUDE_DESKTOP_SKIP is set)."
      return 0
      ;;
  esac

  if ! resolve_desktop_dirs; then
    return 0
  fi

  desktop_creds_file="$TMP_DIR/desktop-creds.json"
  if ! "$FQ_PATH" -d json -V '
    {
      token: (
        if has("env")
          and (.env | type == "object")
          and (.env | has("ANTHROPIC_AUTH_TOKEN"))
          and (.env.ANTHROPIC_AUTH_TOKEN | type == "string")
          and (.env.ANTHROPIC_AUTH_TOKEN | test("\\S"))
        then
          .env.ANTHROPIC_AUTH_TOKEN
        else
          null
        end
      ),
      base_url: (
        if has("env")
          and (.env | type == "object")
          and (.env | has("ANTHROPIC_BASE_URL"))
          and (.env.ANTHROPIC_BASE_URL | type == "string")
          and (.env.ANTHROPIC_BASE_URL | test("\\S"))
        then
          (.env.ANTHROPIC_BASE_URL | sub("^\\s+"; "") | sub("\\s+$"; "") | sub("/+$"; ""))
        else
          null
        end
      )
    }
  ' "$SETTINGS_PATH" < /dev/null > "$desktop_creds_file"; then
    fail "could not read credentials from $SETTINGS_PATH for Claude Desktop configuration"
  fi
  chmod 600 "$desktop_creds_file"

  desktop_creds_ready=$(
    "$FQ_PATH" -r '(.token != null) and (.base_url != null)' "$desktop_creds_file" < /dev/null
  ) || fail "could not inspect Claude Desktop credentials"

  if [ "$desktop_creds_ready" != "true" ]; then
    log "Skipping Claude Desktop configuration: ANTHROPIC_AUTH_TOKEN and ANTHROPIC_BASE_URL are required."
    return 0
  fi

  desktop_url_valid=$(
    "$FQ_PATH" -r '
      .base_url | test("^(https://|http://(localhost|127\\.0\\.0\\.1|\\[::1\\])(:[0-9]+)?(/|$))")
    ' "$desktop_creds_file" < /dev/null
  ) || fail "could not validate ANTHROPIC_BASE_URL for Claude Desktop"

  if [ "$desktop_url_valid" != "true" ]; then
    log "Warning: Skipping Claude Desktop configuration because ANTHROPIC_BASE_URL must start with https:// (or http://localhost / http://127.0.0.1)."
    return 0
  fi

  desktop_normal_config="$DESKTOP_NORMAL_DIR/claude_desktop_config.json"
  desktop_threep_config="$DESKTOP_THREEP_DIR/claude_desktop_config.json"
  desktop_library_dir="$DESKTOP_THREEP_DIR/configLibrary"
  desktop_profile_path="$desktop_library_dir/${CLAUDE_DESKTOP_PROFILE_ID}.json"
  desktop_meta_path="$desktop_library_dir/_meta.json"
  desktop_sync_hash_path="$DESKTOP_THREEP_DIR/.genki-sync-hash"

  desktop_sync_input="$TMP_DIR/desktop-sync-input.txt"
  if ! "$FQ_PATH" -r '"\(.base_url)\n\(.token)"' "$desktop_creds_file" < /dev/null > "$desktop_sync_input"; then
    fail "could not compute Claude Desktop credential fingerprint"
  fi
  chmod 600 "$desktop_sync_input"
  desktop_sync_hash=$(sha256 "$desktop_sync_input")
  rm -f "$desktop_sync_input"

  desktop_preserve_key="false"
  if [ -f "$desktop_sync_hash_path" ] && [ -f "$desktop_profile_path" ]; then
    existing_sync_hash=$(tr -d '\r\n[:space:]' < "$desktop_sync_hash_path")
    if [ "$existing_sync_hash" = "$desktop_sync_hash" ]; then
      desktop_preserve_key="true"
    fi
  fi

  desktop_creds_with_flag="$TMP_DIR/desktop-creds-render.json"
  if [ "$desktop_preserve_key" = "true" ]; then
    if ! "$FQ_PATH" -d json -V '. + {preserve_key: true}' "$desktop_creds_file" < /dev/null > "$desktop_creds_with_flag"; then
      fail "could not prepare Claude Desktop profile inputs"
    fi
  else
    if ! "$FQ_PATH" -d json -V '. + {preserve_key: false}' "$desktop_creds_file" < /dev/null > "$desktop_creds_with_flag"; then
      fail "could not prepare Claude Desktop profile inputs"
    fi
  fi
  chmod 600 "$desktop_creds_with_flag"

  load_existing_json_or_empty "$desktop_normal_config" "$TMP_DIR/desktop-normal-current.json" "the existing Claude Desktop config file ($desktop_normal_config)"
  load_existing_json_or_empty "$desktop_threep_config" "$TMP_DIR/desktop-threep-current.json" "the existing Claude Desktop 3P config file ($desktop_threep_config)"
  load_existing_json_or_empty "$desktop_profile_path" "$TMP_DIR/desktop-profile-current.json" "the existing Claude Desktop profile file ($desktop_profile_path)"
  load_existing_json_or_empty "$desktop_meta_path" "$TMP_DIR/desktop-meta-current.json" "the existing Claude Desktop _meta.json file ($desktop_meta_path)"

  desktop_profile_meta_file="$TMP_DIR/desktop-profile-meta.json"
  printf '{"id":"%s","name":"%s"}\n' "$CLAUDE_DESKTOP_PROFILE_ID" "$CLAUDE_DESKTOP_PROFILE_NAME" > "$desktop_profile_meta_file"

  if ! "$FQ_PATH" -d json -V "$DESKTOP_DEPLOYMENT_QUERY" \
    "$TMP_DIR/desktop-normal-current.json" \
    < /dev/null > "$TMP_DIR/desktop-normal-out.json"; then
    fail "could not render Claude Desktop config ($desktop_normal_config)"
  fi

  if ! "$FQ_PATH" -d json -V "$DESKTOP_DEPLOYMENT_QUERY" \
    "$TMP_DIR/desktop-threep-current.json" \
    < /dev/null > "$TMP_DIR/desktop-threep-out.json"; then
    fail "could not render Claude Desktop 3P config ($desktop_threep_config)"
  fi

  if ! "$FQ_PATH" -d json -Vs "$DESKTOP_PROFILE_QUERY" \
    "$TMP_DIR/desktop-profile-current.json" \
    "$desktop_creds_with_flag" \
    < /dev/null > "$TMP_DIR/desktop-profile-out.json"; then
    fail "could not render Claude Desktop gateway profile ($desktop_profile_path)"
  fi
  chmod 600 "$TMP_DIR/desktop-profile-out.json"

  if ! "$FQ_PATH" -d json -Vs "$DESKTOP_META_QUERY" \
    "$TMP_DIR/desktop-meta-current.json" \
    "$desktop_profile_meta_file" \
    < /dev/null > "$TMP_DIR/desktop-meta-out.json"; then
    fail "could not render Claude Desktop _meta.json ($desktop_meta_path)"
  fi

  assert_valid_json_object "$TMP_DIR/desktop-profile-out.json" "the rendered Claude Desktop gateway profile"
  assert_valid_json_object "$TMP_DIR/desktop-meta-out.json" "the rendered Claude Desktop _meta.json"
  assert_valid_json_object "$TMP_DIR/desktop-threep-out.json" "the rendered Claude Desktop 3P config"
  assert_valid_json_object "$TMP_DIR/desktop-normal-out.json" "the rendered Claude Desktop config"

  desktop_has_changes="false"
  if file_needs_update "$TMP_DIR/desktop-profile-out.json" "$desktop_profile_path" \
    || file_needs_update "$TMP_DIR/desktop-meta-out.json" "$desktop_meta_path" \
    || file_needs_update "$TMP_DIR/desktop-threep-out.json" "$desktop_threep_config" \
    || file_needs_update "$TMP_DIR/desktop-normal-out.json" "$desktop_normal_config"; then
    desktop_has_changes="true"
  fi

  if [ "$desktop_has_changes" != "true" ]; then
    chmod 600 "$desktop_profile_path"
    if [ ! -f "$desktop_sync_hash_path" ]; then
      printf '%s\n' "$desktop_sync_hash" > "$desktop_sync_hash_path"
      chmod 600 "$desktop_sync_hash_path"
    fi
    rm -f "$desktop_creds_file" "$desktop_creds_with_flag" "$TMP_DIR/desktop-profile-out.json"
    log "Claude Desktop 3P configuration is already up to date (profile: $CLAUDE_DESKTOP_PROFILE_NAME)."
    return 0
  fi

  desktop_should_reopen="false"
  desktop_manual_restart_note="false"
  if desktop_restart_allowed; then
    if is_claude_desktop_running; then
      if quit_claude_desktop; then
        desktop_should_reopen="true"
      else
        desktop_manual_restart_note="true"
      fi
    fi
  elif [ -z "${CLAUDE_DESKTOP_DATA_DIR:-}" ] && is_claude_desktop_running; then
    desktop_manual_restart_note="true"
  fi

  commit_json_file "$TMP_DIR/desktop-profile-out.json" "$desktop_profile_path" "the Claude Desktop gateway profile"
  commit_json_file "$TMP_DIR/desktop-meta-out.json" "$desktop_meta_path" "the Claude Desktop _meta.json"
  commit_json_file "$TMP_DIR/desktop-threep-out.json" "$desktop_threep_config" "the Claude Desktop 3P config"
  commit_json_file "$TMP_DIR/desktop-normal-out.json" "$desktop_normal_config" "the Claude Desktop config"

  ACTIVE_STAGE=$(mktemp "$DESKTOP_THREEP_DIR/.genki-sync.XXXXXX")
  printf '%s\n' "$desktop_sync_hash" > "$ACTIVE_STAGE"
  chmod 600 "$ACTIVE_STAGE"
  mv -f "$ACTIVE_STAGE" "$desktop_sync_hash_path"
  ACTIVE_STAGE=""

  rm -f "$desktop_creds_file" "$desktop_creds_with_flag" "$TMP_DIR/desktop-profile-out.json"

  log "Claude Desktop 3P configuration updated (profile: $CLAUDE_DESKTOP_PROFILE_NAME)."
  if [ "$desktop_should_reopen" = "true" ]; then
    reopen_claude_desktop
  elif [ "$desktop_manual_restart_note" = "true" ]; then
    log "Note: Claude Desktop is still running. Fully quit and reopen Claude Desktop to apply the new configuration."
  fi
}

log "Updated: $SETTINGS_PATH"
configure_claude_desktop
log "Claude configuration installed successfully. Managed values override matching local values."
