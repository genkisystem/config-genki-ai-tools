#!/usr/bin/env sh

set -eu

umask 077

SETTINGS_PATH="${CLAUDE_SETTINGS_PATH:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json}"
BACKUP_ROOT="${GENKI_CLAUDE_RESET_BACKUP_DIR:-$HOME/.genki-claude-reset-backups}"
RESTORE_TARGET="${GENKI_CLAUDE_RESTORE_BACKUP:-}"

log() {
  printf '%s\n' "$*"
}

fail() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

is_wsl() {
  if [ -n "${WSL_DISTRO_NAME:-}" ] || [ -n "${WSL_INTEROP:-}" ]; then
    return 0
  fi
  if [ -r /proc/version ] && grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null; then
    return 0
  fi
  return 1
}

is_safe_path() {
  p=$1
  [ -n "$p" ] || return 1
  p_trimmed=${p%/}
  home_trimmed=${HOME%/}
  case "$p_trimmed" in
    ""|"$home_trimmed"|.)
      return 1
      ;;
  esac
  return 0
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
  if [ -n "${CLAUDE_DESKTOP_DATA_DIR:-}" ]; then
    return 0
  fi
  case "${GENKI_CLAUDE_DESKTOP_NO_RESTART:-}" in
    1|true|TRUE|yes|YES)
      return 0
      ;;
  esac

  is_claude_desktop_running || return 0
  command -v pkill >/dev/null 2>&1 || fail "Claude Desktop is running and pkill is not available. Please quit Claude Desktop manually first."

  case "$(uname -s)" in
    Darwin) quit_proc="Claude" ;;
    Linux) quit_proc="claude-desktop" ;;
    *) return 0 ;;
  esac

  log "Closing Claude Desktop..."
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
    fail "could not close Claude Desktop automatically. Please quit Claude Desktop manually and retry."
  fi
}

append_desktop_targets() {
  list_file=$1
  prefix=$2
  normal_dir=$3
  threep_dir=$4

  printf '%s-normal-config\t%s\n' "$prefix" "${normal_dir}/claude_desktop_config.json" >> "$list_file"
  printf '%s-normal-dev-settings\t%s\n' "$prefix" "${normal_dir}/developer_settings.json" >> "$list_file"
  printf '%s-3p-config\t%s\n' "$prefix" "${threep_dir}/claude_desktop_config.json" >> "$list_file"
  printf '%s-3p-dev-settings\t%s\n' "$prefix" "${threep_dir}/developer_settings.json" >> "$list_file"
  printf '%s-3p-config-library\t%s\n' "$prefix" "${threep_dir}/configLibrary" >> "$list_file"
  printf '%s-3p-sync-hash\t%s\n' "$prefix" "${threep_dir}/.genki-sync-hash" >> "$list_file"
}

collect_targets() {
  target_list_file=$1
  : > "$target_list_file"

  printf 'claude-settings\t%s\n' "$SETTINGS_PATH" >> "$target_list_file"

  if [ -n "${CLAUDE_DESKTOP_DATA_DIR:-}" ]; then
    desktop_base=${CLAUDE_DESKTOP_DATA_DIR%/}
    append_desktop_targets "$target_list_file" "desktop" "${desktop_base}/Claude" "${desktop_base}/Claude-3p"
    return 0
  fi

  os=$(uname -s)
  case "$os" in
    Darwin)
      append_desktop_targets "$target_list_file" "desktop" \
        "$HOME/Library/Application Support/Claude" \
        "$HOME/Library/Application Support/Claude-3p"
      ;;
    Linux)
      if is_wsl; then
        log "Note: Running on WSL — only resetting WSL Claude Code settings.json. Run claude/reset.ps1 in Windows PowerShell to reset Claude Desktop config on Windows."
        return 0
      fi
      case "${XDG_CONFIG_HOME:-}" in
        /*) xdg_config=${XDG_CONFIG_HOME%/} ;;
        *) xdg_config="$HOME/.config" ;;
      esac
      append_desktop_targets "$target_list_file" "desktop" \
        "${xdg_config}/Claude" \
        "${xdg_config}/Claude-3p"
      ;;
    *)
      log "Note: Unsupported OS ($os) for Claude Desktop reset; only resetting Claude Code settings.json."
      ;;
  esac
}

do_reset() {
  TMP_LIST=$(mktemp "${TMPDIR:-/tmp}/genki-claude-reset.XXXXXX")
  trap 'rm -f "$TMP_LIST"' EXIT HUP INT TERM

  collect_targets "$TMP_LIST"

  has_any="false"
  while IFS='	' read -r item_key target_path; do
    if [ -e "$target_path" ] || [ -L "$target_path" ]; then
      has_any="true"
      break
    fi
  done < "$TMP_LIST"

  if [ "$has_any" != "true" ]; then
    log "Claude Code and Claude Desktop configuration is already clean (nothing to reset)."
    return 0
  fi

  quit_claude_desktop

  timestamp=$(date '+%Y%m%d%H%M%S')
  backup_dir="${BACKUP_ROOT%/}/${timestamp}"
  if [ -e "$backup_dir" ]; then
    backup_dir="${backup_dir}.$$"
  fi
  mkdir -p "$backup_dir"
  chmod 700 "$backup_dir"
  manifest="$backup_dir/manifest.tsv"
  : > "$manifest"
  chmod 600 "$manifest"

  moved_count=0
  while IFS='	' read -r item_key target_path; do
    is_safe_path "$target_path" || fail "refusing to reset unsafe path: $target_path"
    if [ -e "$target_path" ] || [ -L "$target_path" ]; then
      mv "$target_path" "$backup_dir/$item_key"
      printf 'MOVED\t%s\t%s\n' "$item_key" "$target_path" >> "$manifest"
      log "Moved to backup: $target_path"
      moved_count=$((moved_count + 1))
    else
      printf 'ABSENT\t-\t%s\n' "$target_path" >> "$manifest"
    fi
  done < "$TMP_LIST"

  log ""
  log "Config reset complete ($moved_count item(s) moved to backup)."
  log "Backup location: $backup_dir"
  log "Preserved: chat/Cowork history, vm_bundles/, Claude Code projects, and ~/Claude."
  log "To restore your previous configuration after testing:"
  log "  GENKI_CLAUDE_RESTORE_BACKUP=\"$backup_dir\" <reset command>"
  log "  (or set GENKI_CLAUDE_RESTORE_BACKUP=latest)"
}

resolve_restore_dir() {
  if [ "$RESTORE_TARGET" = "latest" ]; then
    [ -d "$BACKUP_ROOT" ] || fail "no backup directory found at $BACKUP_ROOT"
    latest_dir=""
    for candidate in "${BACKUP_ROOT%/}"/*; do
      if [ -d "$candidate" ] && [ -f "$candidate/manifest.tsv" ]; then
        latest_dir="$candidate"
      fi
    done
    [ -n "$latest_dir" ] || fail "no valid reset backups found in $BACKUP_ROOT"
    printf '%s\n' "$latest_dir"
  else
    [ -d "$RESTORE_TARGET" ] || fail "backup directory does not exist: $RESTORE_TARGET"
    [ -f "$RESTORE_TARGET/manifest.tsv" ] || fail "backup manifest not found: $RESTORE_TARGET/manifest.tsv"
    printf '%s\n' "$RESTORE_TARGET"
  fi
}

do_restore() {
  restore_dir=$(resolve_restore_dir)
  manifest="$restore_dir/manifest.tsv"

  while IFS='	' read -r action item_key target_path; do
    is_safe_path "$target_path" || fail "refusing to restore unsafe path from manifest: $target_path"
    case "$action" in
      MOVED)
        [ -n "$item_key" ] || fail "invalid manifest entry (missing item key)"
        if [ ! -e "$restore_dir/$item_key" ] && [ ! -L "$restore_dir/$item_key" ]; then
          fail "backup item missing: $restore_dir/$item_key"
        fi
        ;;
      ABSENT)
        ;;
      *)
        fail "unknown manifest action: $action"
        ;;
    esac
  done < "$manifest"

  quit_claude_desktop

  restored_count=0
  cleaned_count=0
  while IFS='	' read -r action item_key target_path; do
    if [ -e "$target_path" ] || [ -L "$target_path" ]; then
      rm -rf "$target_path"
      if [ "$action" = "ABSENT" ]; then
        log "Removed test config: $target_path"
        cleaned_count=$((cleaned_count + 1))
      fi
    fi

    if [ "$action" = "MOVED" ]; then
      mkdir -p "$(dirname "$target_path")"
      mv "$restore_dir/$item_key" "$target_path"
      log "Restored: $target_path"
      restored_count=$((restored_count + 1))
    fi
  done < "$manifest"

  rm -f "$manifest"
  rmdir "$restore_dir" 2>/dev/null || true

  log ""
  log "Restore complete ($restored_count item(s) restored, $cleaned_count test item(s) removed)."
}

if [ -n "$RESTORE_TARGET" ]; then
  do_restore
else
  do_reset
fi
