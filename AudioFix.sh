#!/usr/bin/env bash
#
# AudioFix v3.0.0 - Realtek HDA audio repair for Linux
#
# Unmutes outputs, turns off Auto-Mute and sends the Realtek codec start-up
# commands, then (optionally) re-applies them at every boot and wake-up.
# Repo: https://github.com/hello2himel/linux-audio-fix
#
# Run:
#   curl -fsSL https://raw.githubusercontent.com/hello2himel/linux-audio-fix/main/AudioFix.sh | bash
#   ./AudioFix.sh [options]          (see --help)
#
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 022

if [ -z "${BASH_VERSINFO:-}" ] || [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  echo "AudioFix needs bash 4 or newer (found: ${BASH_VERSION:-unknown})." >&2
  exit 1
fi

VERSION="3.0.0"
RAW_URL="https://raw.githubusercontent.com/hello2himel/linux-audio-fix/main/AudioFix.sh"
REPO_URL="https://github.com/hello2himel/linux-audio-fix"

# ---------------------------------------------------------------------------
# Paths (one place, nothing hard-coded twice)
# ---------------------------------------------------------------------------
P_PROC="/proc/asound"
P_SYS="/sys/class/sound"
P_DEV="/dev/snd"
P_ETC="/etc"
P_BIN="/usr/local/bin"
P_STATE="/var/lib/audiofix"
UNIT_NAME="audiofix-hdaverb.service"
HELPER_NAME="audiofix-replay"

# The four Realtek start-up commands: "node verb param"
GENERIC_VERBS=("0x20 0x500 0x1b" "0x20 0x477 0x4a4b" "0x20 0x500 0xf" "0x20 0x477 0x74")

# Exit codes
EXIT_OK=0; EXIT_ENV=1; EXIT_USAGE=2; EXIT_PKG=3; EXIT_ROOT=4; EXIT_HW=5; EXIT_VERIFY=6; EXIT_ABORT=130

# ---------------------------------------------------------------------------
# Options and state
# ---------------------------------------------------------------------------
DRY_RUN=0; ASSUME_YES=0; FORCE=0; LIST_ONLY=0; UNINSTALL=0; RESTORE=0; RESTORE_DIR=""
KEEP_AUTOMUTE=0; PERSIST="ask"; DO_REBOOT=0; NO_REBOOT=0; NO_COLOR_FLAG=0; PLAIN=0
OVERRIDE_CARD=""; OVERRIDE_CHIP=""; BACKUP_DIR=""; LOG_FILE_OVERRIDE=""

LOG_FILE=""; SUDO=""; SUDO_READY=0; KEEPALIVE_PID=""; LOCK_DIR=""; LOCK_CREATED=0
INTERACTIVE=0; STTY_SAVED=""; CHANGES_STARTED=0

FOUND_CARDS=(); FOUND_CODECS=(); FOUND_MODELS=(); FOUND_IFACES=(); FOUND_VENDORS=()
MODEL=""; CARD_NUM=""; CODEC_NUM=""; IFACE=""; VENDOR=""; SEL=0
USB_HINT=""; SOF_HINT=""; SOUND_SERVER="ALSA"; HAVE_SYSTEMD=0; IS_LAPTOP=0
OS_ID=""; OS_LIKE=""; OS_NAME="Linux"; PM=""; APT_UPDATED=0; BLOCK_MSG=""
NEED_UTILS=0; NEED_TOOLS=0
AMX=""; MIXER_LIST=""; AUTOMUTE_CTLS=()
DO_UNMUTE=1; DO_AUTOMUTE=1; DO_VERBS=1; DO_PERSIST=0
VERBS_OK=0; VERBS_TOTAL=${#GENERIC_VERBS[@]}; HDA_DEV=""
AUTOMUTE_STATE="none"; PERSIST_DONE=0; STATE_SAVED=0; UNMUTED_LIST=""
BACKUP_OK=0; FIX_RESULT="unknown"; FIX_REASON=""; TASK_NOTE=""; MENU_IDX=0; KEY=""

# ---------------------------------------------------------------------------
# Help
# ---------------------------------------------------------------------------
self_cmd() {
  if [ -f "${BASH_SOURCE[0]:-}" ] && [ -r "${BASH_SOURCE[0]:-}" ]; then
    printf '%s' "${BASH_SOURCE[0]}"
  else
    printf 'curl -fsSL %s | bash -s --' "$RAW_URL"
  fi
}

print_help() {
  cat <<EOF
AudioFix v${VERSION} - fix silent or muted audio on Realtek chips

Usage
  $(self_cmd) [options]

Options
  -y, --yes            Skip every question, accept the terms, use safe defaults
  -n, --dry-run        Show what would change and change nothing
      --restore[=DIR]  Put back saved sound settings (newest backup, or DIR)
      --uninstall      Remove the permanent fix and put back saved settings
      --list-chips     Show detected audio chips and exit
      --card N         Use sound card N
      --chip MODEL     Treat the chip as MODEL, for example ALC256
      --force          Allow chips that are not on the tested list
      --keep-automute  Leave Auto-Mute as it is
      --persist        Keep the fix after restart (default)
      --no-persist     Apply for this session only
      --reboot         Restart automatically when finished
      --no-reboot      Never offer a restart
      --backup-dir D   Where to save the backup
      --log-file PATH  Where to write the log
      --plain          No menus, plain text output
      --no-color       No colors (NO_COLOR is also honored)
  -h, --help           Show this help
      --version        Show the version

Exit codes
  0 done   1 error   2 bad option   3 install failed   4 needs admin rights
  5 chip not supported   6 fix did not take effect   130 stopped by you

Docs and issues: ${REPO_URL}
EOF
}

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
usage_err() { echo "AudioFix: $1 (see --help)" >&2; exit "$EXIT_USAGE"; }

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help) print_help; exit 0 ;;
      --version) echo "AudioFix v${VERSION}"; exit 0 ;;
      -y|--yes|--assume-yes) ASSUME_YES=1 ;;
      -n|--dry-run) DRY_RUN=1 ;;
      --restore)
        RESTORE=1
        if [ $# -ge 2 ] && [[ "$2" != -* ]]; then RESTORE_DIR="$2"; shift; fi ;;
      --restore=*) RESTORE=1; RESTORE_DIR="${1#*=}" ;;
      --uninstall) UNINSTALL=1 ;;
      --list-chips|--list) LIST_ONLY=1 ;;
      --card)
        [ $# -ge 2 ] || usage_err "--card needs a number"
        OVERRIDE_CARD="$2"; shift ;;
      --card=*) OVERRIDE_CARD="${1#*=}" ;;
      --chip)
        [ $# -ge 2 ] || usage_err "--chip needs a model, for example ALC256"
        OVERRIDE_CHIP="$2"; shift ;;
      --chip=*) OVERRIDE_CHIP="${1#*=}" ;;
      --backup-dir)
        [ $# -ge 2 ] || usage_err "--backup-dir needs a folder"
        BACKUP_DIR="$2"; shift ;;
      --backup-dir=*) BACKUP_DIR="${1#*=}" ;;
      --log-file)
        [ $# -ge 2 ] || usage_err "--log-file needs a path"
        LOG_FILE_OVERRIDE="$2"; shift ;;
      --log-file=*) LOG_FILE_OVERRIDE="${1#*=}" ;;
      --force) FORCE=1 ;;
      --keep-automute) KEEP_AUTOMUTE=1 ;;
      --persist) PERSIST="yes" ;;
      --no-persist) PERSIST="no" ;;
      --reboot) DO_REBOOT=1 ;;
      --no-reboot) NO_REBOOT=1 ;;
      --plain|--no-tui) PLAIN=1 ;;
      --no-color) NO_COLOR_FLAG=1 ;;
      --) shift; break ;;
      -*) usage_err "unknown option: $1" ;;
      *) usage_err "unexpected argument: $1" ;;
    esac
    shift
  done
  [ $# -eq 0 ] || usage_err "unexpected argument: $1"

  if [ -n "$OVERRIDE_CARD" ] && ! [[ "$OVERRIDE_CARD" =~ ^[0-9]+$ ]]; then
    usage_err "--card must be a number, got: $OVERRIDE_CARD"
  fi
  if [ "$DO_REBOOT" -eq 1 ] && [ "$NO_REBOOT" -eq 1 ]; then
    usage_err "--reboot and --no-reboot cannot be combined"
  fi
  if [ "$DO_REBOOT" -eq 1 ] && [ "$PERSIST" = "no" ]; then
    usage_err "--reboot with --no-persist would undo the fix"
  fi
  if [ "$DRY_RUN" -eq 1 ]; then NO_REBOOT=1; DO_REBOOT=0; fi
  return 0
}

# ---------------------------------------------------------------------------
# Terminal UI: colors, glyphs, keys, menus
# ---------------------------------------------------------------------------
C_RESET=""; C_BOLD=""; C_DIM=""; C_ACC=""; C_GOOD=""; C_BAD=""; C_WARN=""
USE_UTF8=0; W=60
G_PTR=">"; G_OK="+"; G_FAIL="x"; G_WARN="!"; G_DOT="."; G_BUL="-"; G_RULE="-"; G_SEP="-"
SPIN=('|' '/' '-' '\')
FOOTER="up/down move   enter select"

init_ui() {
  local nc cols codeset
  if [ "$NO_COLOR_FLAG" -eq 0 ] && [ -z "${NO_COLOR:-}" ] && [ -t 1 ] && [ "${TERM:-dumb}" != "dumb" ]; then
    nc=$(tput colors 2>/dev/null || echo 0)
    [[ "$nc" =~ ^[0-9]+$ ]] || nc=0
    if [ "$nc" -ge 256 ]; then
      C_RESET=$'\e[0m'; C_BOLD=$'\e[1m'; C_DIM=$'\e[38;5;245m'
      C_ACC=$'\e[38;5;81m'; C_GOOD=$'\e[38;5;114m'; C_BAD=$'\e[38;5;203m'; C_WARN=$'\e[38;5;179m'
    elif [ "$nc" -ge 8 ]; then
      C_RESET=$'\e[0m'; C_BOLD=$'\e[1m'; C_DIM=$'\e[2m'
      C_ACC=$'\e[36m'; C_GOOD=$'\e[32m'; C_BAD=$'\e[31m'; C_WARN=$'\e[33m'
    fi
  fi

  codeset="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ "$codeset" =~ [Uu][Tt][Ff]-?8 ]]; then USE_UTF8=1
  elif [ "$(locale charmap 2>/dev/null || echo ASCII)" = "UTF-8" ]; then USE_UTF8=1; fi
  if [ "$USE_UTF8" -eq 1 ]; then
    G_PTR="›"; G_OK="✓"; G_FAIL="✗"; G_WARN="!"; G_DOT="·"; G_BUL="·"; G_RULE="─"; G_SEP="·"
    SPIN=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    FOOTER="↑/↓ move   enter select"
  fi

  cols=$(tput cols 2>/dev/null || true)
  [[ "$cols" =~ ^[0-9]+$ ]] || cols="${COLUMNS:-80}"
  [[ "$cols" =~ ^[0-9]+$ ]] || cols=80
  W=$((cols - 4))
  [ "$W" -gt 64 ] && W=64
  [ "$W" -lt 36 ] && W=36

  INTERACTIVE=0
  if [ "$PLAIN" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ] && [ -t 1 ] && [ "${TERM:-dumb}" != "dumb" ] \
     && ( : </dev/tty ) 2>/dev/null; then
    INTERACTIVE=1
    exec 4</dev/tty
    STTY_SAVED=$(stty -g <&4 2>/dev/null || true)
    stty -echo <&4 2>/dev/null || true
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Text helpers
# ---------------------------------------------------------------------------
rule() {
  local s
  printf -v s '%*s' "$W" ''
  printf '  %s%s%s\n' "$C_DIM" "${s// /$G_RULE}" "$C_RESET"
}

clear_screen() { if [ "$INTERACTIVE" -eq 1 ]; then printf '\e[H\e[2J'; fi; return 0; }

brand() {
  if [ "$INTERACTIVE" -eq 1 ]; then
    clear_screen
    printf '\n'
    if [ "$USE_UTF8" -eq 1 ]; then
      printf '  %s▄▀█ █ █ █▀▄ █ █▀█ █▀▀ █ ▀▄▀%s\n' "$C_ACC$C_BOLD" "$C_RESET"
      printf '  %s█▀█ █▄█ █▄▀ █ █▄█ █▀  █ ▄▀▄%s\n' "$C_ACC$C_BOLD" "$C_RESET"
    else
      printf '  %sA U D I O F I X%s\n' "$C_ACC$C_BOLD" "$C_RESET"
    fi
    printf '  %sRealtek audio repair for Linux  %s  v%s%s\n\n' "$C_DIM" "$G_SEP" "$VERSION" "$C_RESET"
    rule
    printf '\n'
  else
    printf '\nAudioFix v%s\n' "$VERSION"
  fi
}

page() {
  if [ "$INTERACTIVE" -eq 1 ]; then
    clear_screen
    printf '\n  %sAudioFix%s  %s%s%s  %s%s%s\n' "$C_ACC$C_BOLD" "$C_RESET" "$C_DIM" "$G_SEP" "$C_RESET" "$C_BOLD" "$1" "$C_RESET"
    rule
    printf '\n'
  else
    printf '\n%s\n' "$1"
  fi
}

wrap() { printf '%s\n' "$1" | fold -s -w "$2"; }

para() {
  local l
  while IFS= read -r l; do printf '  %s\n' "$l"; done < <(wrap "$1" "$W")
}

note() {
  local l
  while IFS= read -r l; do printf '  %s%s%s\n' "$C_DIM" "$l" "$C_RESET"; done < <(wrap "$1" "$W")
}

heading() { printf '  %s%s%s\n' "$C_BOLD" "$1" "$C_RESET"; }

bullet() {
  local l first=1
  while IFS= read -r l; do
    if [ "$first" -eq 1 ]; then printf '  %s%s%s %s\n' "$C_ACC" "$G_BUL" "$C_RESET" "$l"; first=0
    else printf '    %s\n' "$l"; fi
  done < <(wrap "$1" "$((W - 4))")
}

kv() { printf '  %s%-9s%s %s\n' "$C_DIM" "$1" "$C_RESET" "$2"; }

blank() { printf '\n'; }

logp() { if [ -n "$LOG_FILE" ]; then printf '%s\n' "$1" >>"$LOG_FILE" 2>/dev/null || true; fi; return 0; }

line_mark() { # color glyph label note
  printf '  %s%s%s %s' "$1" "$2" "$C_RESET" "$3"
  if [ -n "${4:-}" ]; then printf '  %s%s%s' "$C_DIM" "$4" "$C_RESET"; fi
  printf '\n'
}
line_ok()   { line_mark "$C_GOOD" "$G_OK" "$1" "${2:-}";   logp "[ok] $1 ${2:-}"; }
line_fail() { line_mark "$C_BAD"  "$G_FAIL" "$1" "${2:-}"; logp "[fail] $1 ${2:-}"; }
line_warn() { line_mark "$C_WARN" "$G_WARN" "$1" "${2:-}"; logp "[warn] $1 ${2:-}"; }
line_skip() { line_mark "$C_DIM"  "$G_DOT" "$1" "${2:-}";  logp "[skip] $1 ${2:-}"; }

# task "label" func [args]
# func returns 0 ok, 2 warning, 3 skipped, anything else failed; may set TASK_NOTE
task() {
  local label="$1" rc; shift
  TASK_NOTE=""
  if [ "$INTERACTIVE" -eq 1 ]; then printf '  %s%s%s %s' "$C_DIM" "$G_DOT" "$C_RESET" "$label"; fi
  "$@"; rc=$?
  if [ "$INTERACTIVE" -eq 1 ]; then printf '\r\e[2K'; fi
  case "$rc" in
    0) line_ok "$label" "$TASK_NOTE" ;;
    2) line_warn "$label" "$TASK_NOTE" ;;
    3) line_skip "$label" "$TASK_NOTE" ;;
    *) line_fail "$label" "$TASK_NOTE" ;;
  esac
  return "$rc"
}

# run: quiet command, output to the log; no-op in dry-run
run() {
  local rc
  if [ "$DRY_RUN" -eq 1 ]; then logp "(dry-run) $*"; return 0; fi
  logp "RUN: $*"
  "$@" >>"$LOG_FILE" 2>&1 </dev/null; rc=$?
  logp "EXIT($rc)"
  return "$rc"
}

# spin "label" cmd...: like run, with a spinner while it works
spin() {
  local label="$1" pid i=0 rc; shift
  if [ "$DRY_RUN" -eq 1 ]; then logp "(dry-run) $*"; return 0; fi
  logp "RUN: $*"
  "$@" >>"$LOG_FILE" 2>&1 </dev/null &
  pid=$!
  if [ "$INTERACTIVE" -eq 1 ]; then
    while kill -0 "$pid" 2>/dev/null; do
      printf '\r  %s%s%s %s' "$C_ACC" "${SPIN[$((i % ${#SPIN[@]}))]}" "$C_RESET" "$label"
      i=$((i + 1)); sleep 0.1
    done
    printf '\r\e[2K'
  fi
  wait "$pid"; rc=$?
  logp "EXIT($rc)"
  return "$rc"
}

# ---------------------------------------------------------------------------
# Keys and menus (read from /dev/tty, so it also works under curl | bash)
# ---------------------------------------------------------------------------
read_key() {
  local k rest
  KEY="other"
  if ! IFS= read -rsn1 -u 4 k; then KEY="eof"; return 0; fi
  case "$k" in
    "") KEY="enter" ;;
    $'\e')
      if IFS= read -rsn2 -t 0.1 -u 4 rest; then
        case "$rest" in
          "[A"|"OA") KEY="up" ;;
          "[B"|"OB") KEY="down" ;;
          *) KEY="other" ;;
        esac
      else KEY="esc"; fi ;;
    k|K) KEY="up" ;;
    j|J) KEY="down" ;;
    [1-9]) KEY="num:$k" ;;
    *) KEY="other" ;;
  esac
  return 0
}

# menu "Question" "Label|hint" ...  -> MENU_IDX (0-based)
menu() {
  local prompt="$1"; shift
  local -a lab=() hint=()
  local o n sel=0 first=1 i max
  for o in "$@"; do
    lab+=("${o%%|*}")
    if [[ "$o" == *"|"* ]]; then hint+=("${o#*|}"); else hint+=(""); fi
  done
  n=${#lab[@]}; MENU_IDX=0
  if [ "$INTERACTIVE" -ne 1 ]; then return 0; fi
  max=$((W - 6))
  if [ -n "$prompt" ]; then printf '  %s%s%s\n\n' "$C_BOLD" "$prompt" "$C_RESET"; fi
  printf '\e[?25l'
  while :; do
    if [ "$first" -eq 0 ]; then printf '\e[%dA' $((n + 3)); fi
    first=0
    for ((i = 0; i < n; i++)); do
      if [ "$i" -eq "$sel" ]; then
        printf '\r\e[2K   %s%s %s%s\n' "$C_ACC$C_BOLD" "$G_PTR" "${lab[$i]:0:$max}" "$C_RESET"
      else
        printf '\r\e[2K     %s\n' "${lab[$i]:0:$max}"
      fi
    done
    printf '\r\e[2K\n'
    printf '\r\e[2K  %s%s%s\n' "$C_DIM" "${hint[$sel]:0:$((W - 2))}" "$C_RESET"
    printf '\r\e[2K  %s%s%s\n' "$C_DIM" "$FOOTER" "$C_RESET"
    read_key
    case "$KEY" in
      up) sel=$(((sel - 1 + n) % n)) ;;
      down) sel=$(((sel + 1) % n)) ;;
      num:*) i=$((${KEY#num:} - 1)); if [ "$i" -lt "$n" ]; then sel=$i; fi ;;
      enter) break ;;
      eof) printf '\e[?25h\n'; exit "$EXIT_ABORT" ;;
    esac
  done
  printf '\e[%dA\r\e[J' $((n + 3))
  printf '  %s%s%s %s\n' "$C_ACC" "$G_OK" "$C_RESET" "${lab[$sel]}"
  printf '\e[?25h'
  MENU_IDX=$sel
  return 0
}

# Wait for enter (a one-choice menu)
press_continue() { menu "" "Continue"; }

# ---------------------------------------------------------------------------
# Logging, errors, sudo, lock, cleanup
# ---------------------------------------------------------------------------
canon_path() {
  if command -v realpath >/dev/null 2>&1; then realpath -m -- "$1" 2>/dev/null || printf '%s' "$1"
  else printf '%s' "$1"; fi
}

state_root() {
  if [ "${EUID:-$(id -u)}" -eq 0 ]; then printf '%s' "$P_STATE"
  elif [ -n "${HOME:-}" ] && [ -w "${HOME}" ]; then printf '%s' "${HOME}/.local/state/audiofix"
  else printf '%s' "/var/tmp"; fi
}

path_is_allowed() { # backups and logs may only live in our own folders
  local c; c="$(canon_path "$1")"
  case "$c" in
    "$P_STATE"/*|/var/tmp/audiofix*|/tmp/audiofix*) return 0 ;;
  esac
  if [ -n "${HOME:-}" ]; then
    case "$c" in "${HOME}"/.local/state/audiofix/*) return 0 ;; esac
  fi
  return 1
}

init_log() {
  local root f
  if [ -n "$LOG_FILE_OVERRIDE" ]; then
    path_is_allowed "$LOG_FILE_OVERRIDE" || usage_err "--log-file must be inside $P_STATE, ~/.local/state/audiofix or /var/tmp"
    [ -L "$LOG_FILE_OVERRIDE" ] && usage_err "--log-file must not be a symlink"
    mkdir -p "$(dirname "$LOG_FILE_OVERRIDE")" 2>/dev/null || true
    : >"$LOG_FILE_OVERRIDE" 2>/dev/null || usage_err "cannot write the log file: $LOG_FILE_OVERRIDE"
    LOG_FILE="$LOG_FILE_OVERRIDE"
  else
    root="$(state_root)"
    if mkdir -p "$root" 2>/dev/null; then chmod 700 "$root" 2>/dev/null || true; else root="/var/tmp"; fi
    f=$(mktemp "$root/audiofix.XXXXXX" 2>/dev/null) || f=$(mktemp "/tmp/audiofix.XXXXXX" 2>/dev/null) || {
      echo "AudioFix: cannot create a log file." >&2; exit "$EXIT_ENV"; }
    mv "$f" "$f.log" 2>/dev/null && f="$f.log"
    LOG_FILE="$f"
    find "$root" -maxdepth 1 -name 'audiofix.*.log' -mtime +7 -delete 2>/dev/null || true
  fi
  chmod 600 "$LOG_FILE" 2>/dev/null || true
  logp "AudioFix v${VERSION} $(date -u +%FT%TZ) $(uname -sr 2>/dev/null || true)"
}

die() { # die "message" [code]
  local code="${2:-$EXIT_ENV}"
  logp "[fail] $1"
  if [ "$INTERACTIVE" -eq 1 ]; then printf '\e[?25h'; fi
  printf '\n  %s%s%s %s\n' "$C_BAD" "$G_FAIL" "$C_RESET" "$1" >&2
  if [ -n "$LOG_FILE" ]; then printf '  %sLog: %s%s\n\n' "$C_DIM" "$LOG_FILE" "$C_RESET" >&2; fi
  exit "$code"
}

# sx: run a read-only command with sudo only if we already have it
sx() {
  if [ "$SUDO_READY" -eq 1 ] && [ -n "$SUDO" ]; then sudo "$@"; else "$@"; fi
}

init_sudo() {
  local parent=$$
  if [ "${EUID:-$(id -u)}" -eq 0 ]; then SUDO=""; SUDO_READY=1; return 0; fi
  command -v sudo >/dev/null 2>&1 || die "Administrator rights are needed and sudo is not installed. Run AudioFix as root." "$EXIT_ROOT"
  SUDO="sudo"
  if [ "$DRY_RUN" -eq 1 ]; then return 0; fi
  if [ "$INTERACTIVE" -eq 1 ]; then
    printf '\e[?25h'
    para "AudioFix needs administrator rights to change audio settings. Your password is not stored."
    blank
  fi
  sudo -v || die "Could not get administrator rights. Nothing was changed." "$EXIT_ROOT"
  SUDO_READY=1
  ( while kill -0 "$parent" 2>/dev/null; do sudo -n -v 2>/dev/null || exit 0; sleep 50; done ) >/dev/null 2>&1 &
  KEEPALIVE_PID=$!
  if [ "$INTERACTIVE" -eq 1 ]; then printf '\e[?25l'; fi
  return 0
}

acquire_lock() {
  if [ "${EUID:-$(id -u)}" -eq 0 ]; then LOCK_DIR="/run/audiofix.lock"
  else LOCK_DIR="${XDG_RUNTIME_DIR:-${HOME:-/tmp}/.cache}/audiofix-$(id -u).lock"; fi
  mkdir -p "$(dirname "$LOCK_DIR")" 2>/dev/null || true
  [ -L "$LOCK_DIR" ] && die "Refusing to use a symlink as lock: $LOCK_DIR" "$EXIT_ENV"
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    local pid; pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
      die "Another AudioFix run is active (process $pid)." "$EXIT_ENV"
    fi
    rm -f "$LOCK_DIR/pid" 2>/dev/null; rmdir "$LOCK_DIR" 2>/dev/null || true
    mkdir "$LOCK_DIR" 2>/dev/null || die "Could not create the lock folder $LOCK_DIR." "$EXIT_ENV"
  fi
  printf '%s\n' "$$" >"$LOCK_DIR/pid" 2>/dev/null || true
  LOCK_CREATED=1
}

cleanup() {
  if [ -n "$KEEPALIVE_PID" ]; then
    kill "$KEEPALIVE_PID" 2>/dev/null || true
    wait "$KEEPALIVE_PID" 2>/dev/null || true
    KEEPALIVE_PID=""
  fi
  if [ "$LOCK_CREATED" -eq 1 ]; then
    rm -f "$LOCK_DIR/pid" 2>/dev/null || true
    rmdir "$LOCK_DIR" 2>/dev/null || true
    LOCK_CREATED=0
  fi
  if [ "$INTERACTIVE" -eq 1 ]; then
    printf '\e[?25h'
    if [ -n "$STTY_SAVED" ]; then stty "$STTY_SAVED" <&4 2>/dev/null || true; fi
  fi
  return 0
}

on_interrupt() {
  trap - INT TERM HUP
  cleanup
  printf '\n\n  %sStopped.%s ' "$C_BOLD" "$C_RESET"
  if [ "$CHANGES_STARTED" -eq 1 ]; then
    printf 'Sound settings may be half-applied. Undo with:\n\n    %s --restore%s\n\n' \
      "$(self_cmd)" "${BACKUP_DIR:+=\"$BACKUP_DIR\"}"
  else
    printf 'Nothing was changed.\n\n'
  fi
  exit "$EXIT_ABORT"
}

# ---------------------------------------------------------------------------
# System facts and packages
# ---------------------------------------------------------------------------
detect_os() {
  local k v
  if [ -r /etc/os-release ]; then
    while IFS='=' read -r k v; do
      v="${v%\"}"; v="${v#\"}"
      case "$k" in
        ID) OS_ID="${v,,}" ;;
        ID_LIKE) OS_LIKE="${v,,}" ;;
        PRETTY_NAME) OS_NAME="$v" ;;
      esac
    done </etc/os-release
  fi
  local fam=" ${OS_ID} ${OS_LIKE} " c
  case "$fam" in
    *" arch "*|*" manjaro "*|*" endeavouros "*|*" steamos "*|*" cachyos "*) PM="pacman" ;;
    *" debian "*|*" ubuntu "*|*" linuxmint "*|*" pop "*|*" kali "*|*" raspbian "*) PM="apt" ;;
    *" fedora "*|*" rhel "*|*" centos "*|*" rocky "*|*" almalinux "*|*" nobara "*) PM="dnf" ;;
    *" suse "*|*" opensuse "*|*" sles "*) PM="zypper" ;;
    *" gentoo "*) PM="emerge" ;;
    *" alpine "*) PM="apk" ;;
    *" void "*) PM="xbps" ;;
  esac
  if [ -z "$PM" ]; then
    for c in pacman apt-get dnf zypper apk xbps-install; do
      if command -v "$c" >/dev/null 2>&1; then PM="${c%-get}"; PM="${PM%-install}"; break; fi
    done
  fi
  # Systems where we must not install packages or write system files ourselves
  case "$OS_ID" in
    steamos) BLOCK_MSG="SteamOS has a read-only system. Run: sudo steamos-readonly disable; sudo pacman-key --init; sudo pacman-key --populate archlinux; sudo pacman -S --needed alsa-utils alsa-tools. Then run AudioFix again." ;;
    nixos) BLOCK_MSG="NixOS is configured declaratively. Add alsa-utils and alsa-tools to environment.systemPackages, rebuild, then run AudioFix again." ;;
  esac
  if [ -z "$BLOCK_MSG" ] && [ -e /run/ostree-booted ]; then
    BLOCK_MSG="This system has an immutable base. Run: rpm-ostree install alsa-utils alsa-tools, restart, then run AudioFix again."
  fi
  if [ -d /run/systemd/system ]; then HAVE_SYSTEMD=1; fi
  if compgen -G '/sys/class/power_supply/BAT*' >/dev/null 2>&1; then IS_LAPTOP=1; fi
  if pgrep -x pipewire >/dev/null 2>&1 || pgrep -x pipewire-pulse >/dev/null 2>&1; then SOUND_SERVER="PipeWire"
  elif pgrep -x pulseaudio >/dev/null 2>&1; then SOUND_SERVER="PulseAudio"
  else SOUND_SERVER="ALSA"; fi
  command -v amixer >/dev/null 2>&1 && command -v alsactl >/dev/null 2>&1 || NEED_UTILS=1
  command -v hda-verb >/dev/null 2>&1 || NEED_TOOLS=1
  return 0
}

pkgs_for() { # $1 = utils | tools
  case "$PM:$1" in
    dnf:utils) echo "alsa-utils alsa-ucm" ;;
    xbps:utils) echo "alsa-utils" ;;
    emerge:utils) echo "media-sound/alsa-utils" ;;
    emerge:tools) echo "media-sound/alsa-tools" ;;
    *:utils) echo "alsa-utils alsa-ucm-conf" ;;
    *:tools) echo "alsa-tools" ;;
  esac
}

install_pkgs() { # label packages...
  local label="$1"; shift
  # shellcheck disable=SC2086
  case "$PM" in
    pacman) spin "$label" $SUDO pacman -S --needed --noconfirm "$@" ;;
    apt)
      if [ "$APT_UPDATED" -eq 0 ]; then spin "Updating package lists" $SUDO apt-get update -qq || true; APT_UPDATED=1; fi
      spin "$label" $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@" ;;
    dnf)
      if command -v dnf >/dev/null 2>&1; then spin "$label" $SUDO dnf install -y "$@"
      else spin "$label" $SUDO yum install -y "$@"; fi ;;
    zypper) spin "$label" $SUDO zypper --non-interactive install "$@" ;;
    emerge) spin "$label" $SUDO emerge --ask=n "$@" ;;
    apk) spin "$label" $SUDO apk add "$@" ;;
    xbps) spin "$label" $SUDO xbps-install -Sy "$@" ;;
    *) return 1 ;;
  esac
}

install_deps() {
  local p
  if [ "$NEED_UTILS" -eq 1 ]; then
    p="$(pkgs_for utils)"
    # shellcheck disable=SC2086
    install_pkgs "Installing sound tools" $p || return 1
    command -v amixer >/dev/null 2>&1 || [ "$DRY_RUN" -eq 1 ] || return 1
  fi
  if [ "$NEED_TOOLS" -eq 1 ]; then
    p="$(pkgs_for tools)"
    # shellcheck disable=SC2086
    install_pkgs "Installing chip tools" $p || return 1
    command -v hda-verb >/dev/null 2>&1 || [ "$DRY_RUN" -eq 1 ] || return 1
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Backups
# ---------------------------------------------------------------------------
backup_settings() {
  local base="${BACKUP_DIR:-}"
  if [ -z "$base" ]; then base="$(state_root)/audiofix-backup-$(date +%Y%m%d-%H%M%S)"; fi
  path_is_allowed "$base/x" || { TASK_NOTE="unsafe folder"; return 1; }
  [ -L "$base" ] && { TASK_NOTE="symlink refused"; return 1; }
  BACKUP_DIR="$base"
  if [ "$DRY_RUN" -eq 1 ]; then TASK_NOTE="preview"; return 0; fi
  mkdir -p "$BACKUP_DIR" 2>/dev/null && chmod 700 "$BACKUP_DIR" 2>/dev/null || { TASK_NOTE="cannot create folder"; return 1; }
  local f="$BACKUP_DIR/asound.state.card${CARD_NUM}"
  if ! command -v alsactl >/dev/null 2>&1 || ! $SUDO alsactl -f "$f" store "$CARD_NUM" >>"$LOG_FILE" 2>&1 || [ ! -s "$f" ]; then
    TASK_NOTE="not available here"; return 1
  fi
  $SUDO chmod 600 "$f" 2>/dev/null || true
  amixer_run -c "$CARD_NUM" contents >"$BACKUP_DIR/amixer-contents.card${CARD_NUM}.txt" 2>>"$LOG_FILE" || true
  printf 'version=%s\ncard=%s\nchip=%s\nwhen=%s\n' "$VERSION" "$CARD_NUM" "$MODEL" "$(date -u +%FT%TZ)" >"$BACKUP_DIR/meta" 2>/dev/null || true
  BACKUP_OK=1
  logp "Backup: $f"
  return 0
}

latest_backup_dir() { # prints the newest backup folder that holds saved settings
  local root d list found
  for root in "$P_STATE" "${HOME:-/nonexistent}/.local/state/audiofix" /var/tmp; do
    list=$(sx find "$root" -maxdepth 1 -type d -name 'audiofix-backup-*' 2>/dev/null | LC_ALL=C sort -r || true)
    while IFS= read -r d; do
      [ -n "$d" ] || continue
      found=$(sx find "$d" -maxdepth 1 -name 'asound.state.card*' 2>/dev/null || true)
      if [ -n "$found" ]; then printf '%s' "$d"; return 0; fi
    done <<<"$list"
  done
  return 1
}

restore_backup_dir() { # $1 = folder; puts back every saved card
  local dir="$1" f card n=0 bad=0
  path_is_allowed "$dir/x" || { TASK_NOTE="unexpected folder"; return 1; }
  [ -L "$dir" ] && { TASK_NOTE="symlink refused"; return 1; }
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    [[ "$f" =~ asound\.state\.card([0-9]+)$ ]] || continue
    card="${BASH_REMATCH[1]}"
    if [ "$DRY_RUN" -eq 1 ]; then n=$((n + 1)); continue; fi
    if $SUDO alsactl -f "$f" restore "$card" >>"$LOG_FILE" 2>&1; then
      $SUDO alsactl store "$card" >>"$LOG_FILE" 2>&1 || true
      n=$((n + 1))
    else bad=$((bad + 1)); fi
  done < <(sx find "$dir" -maxdepth 1 -name 'asound.state.card*' 2>/dev/null | LC_ALL=C sort || true)
  TASK_NOTE="$(basename "$dir")"
  [ "$n" -gt 0 ] && [ "$bad" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Chip database
# HDA = hda-verb commands apply. USB and SOF = they do not.
# ---------------------------------------------------------------------------
normalize_model() {
  local up tok
  up=$(printf '%s' "$1" | LC_ALL=C tr '[:lower:]' '[:upper:]')
  tok=""
  if [[ "$up" =~ (ALCS?[0-9]+[A-Z]*|RT[0-9]+[A-Z]*) ]]; then tok="${BASH_REMATCH[1]}"; fi
  if [ -n "$tok" ]; then
    case "$tok" in
      ALCS1220A|ALCS1200A|ALC1220P) echo "ALC1220" ;;
      ALC897P) echo "ALC897" ;;
      ALC271X) echo "ALC271" ;;
      ALC272X|ALC273X) echo "${tok%X}" ;;
      ALC861VD) echo "ALC861" ;;
      *) echo "$tok" ;;
    esac
    return 0
  fi
  up=$(printf '%s' "$up" | LC_ALL=C tr -cd 'A-Z0-9-')
  [ -n "$up" ] || up="UNKNOWN"
  printf '%s\n' "${up:0:24}"
}

chip_iface() { # HDA | USB | SOF | UNKNOWN
  case "$1" in
    ALC4080|ALC4082|ALC4040|ALC4050|ALC4070) echo "USB" ;;
    RT5682|RT5682S|RT715|RT714|RT1318|ALC1318|RT1320|RT722) echo "SOF" ;;
    ALC221|ALC231|ALC233|ALC234|ALC235|ALC236|ALC245|ALC255|ALC256|ALC257|ALC259|\
ALC260|ALC262|ALC267|ALC268|ALC269|ALC270|ALC271|ALC272|ALC273|ALC274|ALC275|ALC276|\
ALC280|ALC282|ALC283|ALC284|ALC285|ALC286|ALC287|ALC288|ALC289|ALC290|ALC292|ALC293|\
ALC294|ALC295|ALC298|ALC299|ALC300|ALC215|ALC225|ALC230|ALC3246|ALC3253|ALC3254|\
ALC3234|ALC3220|ALC3204|ALC700|ALC660|ALC861|ALC867|ALC662|ALC663|ALC665|ALC668|\
ALC670|ALC671|ALC672|ALC676|ALC680|ALC891|ALC880|ALC882|ALC883|ALC885|ALC887|ALC888|\
ALC889|ALC892|ALC898|ALC899|ALC1150|ALC1220|ALC1250|ALC897|ALC1200|ALC3306) echo "HDA" ;;
    *) echo "UNKNOWN" ;;
  esac
}

# ---------------------------------------------------------------------------
# Detection
# ---------------------------------------------------------------------------
detect_chips() {
  FOUND_CARDS=(); FOUND_CODECS=(); FOUND_MODELS=(); FOUND_IFACES=(); FOUND_VENDORS=()
  USB_HINT=""; SOF_HINT=""
  local -a files=()
  local f content line codec_line vendor model tok card codec out i m
  local re_tok='(ALCS?[0-9]+[A-Za-z]*|RT[0-9]+[A-Za-z]*)'

  shopt -s nullglob
  files=("$P_PROC"/card*/codec#*)
  shopt -u nullglob
  for f in "${files[@]+"${files[@]}"}"; do
    [ -r "$f" ] || continue
    [[ "$f" =~ card([0-9]+)/codec#([0-9]+)$ ]] || continue
    card="${BASH_REMATCH[1]}"; codec="${BASH_REMATCH[2]}"
    content=$(cat "$f" 2>/dev/null || true)
    codec_line=""; vendor=""
    while IFS= read -r line; do
      case "$line" in
        Codec:*) [ -n "$codec_line" ] || codec_line="$line" ;;
        "Vendor Id:"*) [ -n "$vendor" ] || vendor="${line#*: }" ;;
      esac
    done <<<"$content"
    vendor="${vendor,,}"; vendor="${vendor//[[:space:]]/}"
    case "${codec_line,,}" in *hdmi*|*displayport*) continue ;; esac
    if [[ "$vendor" == 0x10ec* ]] || [[ "${codec_line,,}" == *realtek* ]]; then
      tok=""
      if [[ "$codec_line" =~ $re_tok ]]; then tok="${BASH_REMATCH[1]}"; fi
      model="UNKNOWN"
      [ -n "$tok" ] && model="$(normalize_model "$tok")"
      FOUND_CARDS+=("$card"); FOUND_CODECS+=("$codec"); FOUND_MODELS+=("$model")
      FOUND_IFACES+=("$(chip_iface "$model")"); FOUND_VENDORS+=("$vendor")
    fi
  done

  # Fallback: aplay -l (low confidence; no vendor id)
  if [ "${#FOUND_MODELS[@]}" -eq 0 ] && command -v aplay >/dev/null 2>&1; then
    out=$(LC_ALL=C aplay -l 2>/dev/null || true)
    while IFS= read -r line; do
      [[ "$line" =~ ^card[[:space:]]+([0-9]+): ]] || continue
      card="${BASH_REMATCH[1]}"
      if [[ "$line" =~ $re_tok ]]; then
        model="$(normalize_model "${BASH_REMATCH[1]}")"
        FOUND_CARDS+=("$card"); FOUND_CODECS+=("0"); FOUND_MODELS+=("$model")
        FOUND_IFACES+=("$(chip_iface "$model")"); FOUND_VENDORS+=("")
      fi
    done <<<"$out"
  fi

  # Hints (logged; shown only when they matter)
  if command -v lsusb >/dev/null 2>&1; then
    out=$(lsusb 2>/dev/null || true)
    USB_HINT=$(grep -iE 'audio|headset|ALC40' <<<"$out" 2>/dev/null | head -n1 | LC_ALL=C tr -d '\033\007\r' | head -c 160 || true)
  fi
  out=""
  if command -v lspci >/dev/null 2>&1; then out=$(lspci -k 2>/dev/null || true); fi
  if grep -qiE 'snd_sof|sof-audio|Smart Sound' <<<"$out"; then SOF_HINT="Intel SOF audio driver in use"; fi
  out=$(dmesg 2>/dev/null || sx dmesg 2>/dev/null || true)
  if grep -qiE 'CSC3551|CS35L41|sof-audio|rt5682|rt715|rt1318' <<<"$out"; then
    SOF_HINT="${SOF_HINT:+$SOF_HINT; }smart-amp or SOF marker in kernel log"
  fi
  [ -z "$USB_HINT" ] || logp "USB hint: $USB_HINT"
  [ -z "$SOF_HINT" ] || logp "SOF hint: $SOF_HINT"

  # --card / --chip overrides
  if [ -n "$OVERRIDE_CARD" ]; then
    local -a c2=() k2=() m2=() i2=() v2=()
    for i in "${!FOUND_CARDS[@]}"; do
      if [ "${FOUND_CARDS[$i]}" = "$OVERRIDE_CARD" ]; then
        c2+=("${FOUND_CARDS[$i]}"); k2+=("${FOUND_CODECS[$i]}"); m2+=("${FOUND_MODELS[$i]}")
        i2+=("${FOUND_IFACES[$i]}"); v2+=("${FOUND_VENDORS[$i]}")
      fi
    done
    FOUND_CARDS=("${c2[@]+"${c2[@]}"}"); FOUND_CODECS=("${k2[@]+"${k2[@]}"}"); FOUND_MODELS=("${m2[@]+"${m2[@]}"}")
    FOUND_IFACES=("${i2[@]+"${i2[@]}"}"); FOUND_VENDORS=("${v2[@]+"${v2[@]}"}")
  fi
  if [ -n "$OVERRIDE_CHIP" ]; then
    m="$(normalize_model "$OVERRIDE_CHIP")"
    if [ "${#FOUND_MODELS[@]}" -eq 0 ]; then
      FOUND_CARDS=("${OVERRIDE_CARD:-0}"); FOUND_CODECS=("0"); FOUND_MODELS=("$m")
      FOUND_IFACES=("$(chip_iface "$m")"); FOUND_VENDORS=("")
    else
      for i in "${!FOUND_MODELS[@]}"; do FOUND_MODELS[$i]="$m"; FOUND_IFACES[$i]="$(chip_iface "$m")"; done
    fi
  fi
  [ "${#FOUND_MODELS[@]}" -gt 0 ] || return "$EXIT_HW"
  return 0
}

select_chip() { # SEL -> MODEL, CARD_NUM, ...
  SEL="${1:-0}"
  MODEL="${FOUND_MODELS[$SEL]}"; CARD_NUM="${FOUND_CARDS[$SEL]}"; CODEC_NUM="${FOUND_CODECS[$SEL]}"
  IFACE="${FOUND_IFACES[$SEL]}"; VENDOR="${FOUND_VENDORS[$SEL]}"
  logp "Chip: $MODEL ($IFACE) card=$CARD_NUM codec=$CODEC_NUM vendor=${VENDOR:-?}"
}

list_chips() {
  local i
  printf '\n  %-4s %-10s %-8s %-5s %-6s %s\n' "No." "Chip" "Type" "Card" "Codec" "Vendor ID"
  for i in "${!FOUND_MODELS[@]}"; do
    printf '  %-4s %-10s %-8s %-5s %-6s %s\n' "$i" "${FOUND_MODELS[$i]}" "${FOUND_IFACES[$i]}" \
      "${FOUND_CARDS[$i]}" "${FOUND_CODECS[$i]}" "${FOUND_VENDORS[$i]:--}"
  done
  [ -z "$SOF_HINT" ] || printf '\n  Note: %s\n' "$SOF_HINT"
  printf '\n'
}

# ---------------------------------------------------------------------------
# Mixer helpers (amixer may need sudo on SSH or non-audio-group sessions)
# ---------------------------------------------------------------------------
amixer_run() { $AMX amixer "$@"; }

pick_amixer() {
  AMX=""
  if amixer -c "$CARD_NUM" controls >/dev/null 2>&1; then return 0; fi
  if [ "$SUDO_READY" -eq 1 ] && [ -n "$SUDO" ]; then AMX="sudo"; fi
  return 0
}

mixer_has() { [[ "$MIXER_LIST" == *"'$1'"* ]]; }

find_automute() {
  AUTOMUTE_CTLS=()
  local out line re="name='([^']*Auto-Mute[^']*)'"
  out=$(amixer_run -c "$CARD_NUM" controls 2>/dev/null || true)
  while IFS= read -r line; do
    if [[ "$line" =~ $re ]]; then AUTOMUTE_CTLS+=("${BASH_REMATCH[1]}"); fi
  done <<<"$out"
  MIXER_LIST=$(amixer_run -c "$CARD_NUM" scontrols 2>/dev/null || true)
  return 0
}

# Current value of an Auto-Mute enum: reads the Item0 line only (the Items line
# lists every option, so it always contains "Disabled").
automute_value() {
  local out line re="^[[:space:]]*Item0:[[:space:]]*'(.*)'"
  out=$(amixer_run -c "$CARD_NUM" sget "$1" 2>/dev/null) || return 1
  while IFS= read -r line; do
    if [[ "$line" =~ $re ]]; then printf '%s' "${BASH_REMATCH[1]}"; return 0; fi
  done <<<"$out"
  return 2
}

value_is_off() { case "${1,,}" in disabled|disable|off) return 0 ;; esac; return 1; }

mixer_max_pct() { # highest channel percentage of a control, or -1
  local out line rest max=-1 re='\[([0-9]+)%\]'
  out=$(amixer_run -c "$CARD_NUM" sget "$1" 2>/dev/null) || { echo -1; return 0; }
  while IFS= read -r line; do
    rest="$line"
    while [[ "$rest" =~ $re ]]; do
      if [ "${BASH_REMATCH[1]}" -gt "$max" ]; then max="${BASH_REMATCH[1]}"; fi
      rest="${rest#*"${BASH_REMATCH[0]}"}"
    done
  done <<<"$out"
  echo "$max"
}

# ---------------------------------------------------------------------------
# Actions (each returns 0 ok, 2 warning, 3 skipped, else failed; may set TASK_NOTE)
# ---------------------------------------------------------------------------
do_unmute() {
  local ctl pct
  local -a list=() raised=()
  for ctl in Master Headphone Speaker PCM Front; do
    mixer_has "$ctl" || continue
    if [ "$DRY_RUN" -eq 1 ]; then list+=("$ctl"); continue; fi
    if amixer_run -c "$CARD_NUM" sset "$ctl" unmute >>"$LOG_FILE" 2>&1; then
      list+=("$ctl")
      pct=$(mixer_max_pct "$ctl")
      if [ "$pct" -eq 0 ] && amixer_run -c "$CARD_NUM" sset "$ctl" 40% >>"$LOG_FILE" 2>&1; then raised+=("$ctl"); fi
    else
      logp "could not unmute $ctl"
    fi
  done
  if [ "${#list[@]}" -eq 0 ]; then TASK_NOTE="no output controls found"; return 2; fi
  UNMUTED_LIST="${list[*]}"
  TASK_NOTE="${UNMUTED_LIST// /, }"
  if [ "${#raised[@]}" -gt 0 ]; then TASK_NOTE+=" (raised from 0%)"; fi
  return 0
}

do_automute() {
  local ctl cur val vrc fixed=0 already=0 failed=0 unverified=0 res
  AUTOMUTE_STATE="none"
  if [ "${#AUTOMUTE_CTLS[@]}" -eq 0 ]; then TASK_NOTE="this chip has none"; return 3; fi
  for ctl in "${AUTOMUTE_CTLS[@]}"; do
    cur=$(automute_value "$ctl"); vrc=$?
    if [ "$vrc" -eq 0 ] && value_is_off "$cur"; then already=$((already + 1)); continue; fi
    if [ "$DRY_RUN" -eq 1 ]; then fixed=$((fixed + 1)); continue; fi
    res=0
    for val in Disabled Off; do
      amixer_run -c "$CARD_NUM" sset "$ctl" "$val" >>"$LOG_FILE" 2>&1 || continue
      cur=$(automute_value "$ctl"); vrc=$?
      if [ "$vrc" -eq 0 ]; then
        if value_is_off "$cur"; then res=1; break; fi
      else
        res=2; break
      fi
    done
    case "$res" in
      1) fixed=$((fixed + 1)) ;;
      2) unverified=$((unverified + 1)) ;;
      *) failed=$((failed + 1)); logp "Auto-Mute '$ctl' did not change" ;;
    esac
  done
  if [ "$DRY_RUN" -eq 1 ]; then AUTOMUTE_STATE="preview"; TASK_NOTE="preview"; return 0; fi
  if [ "$failed" -gt 0 ]; then AUTOMUTE_STATE="failed"; TASK_NOTE="the control did not change"; return 1; fi
  if [ "$unverified" -gt 0 ]; then AUTOMUTE_STATE="unverified"; TASK_NOTE="could not confirm the new value"; return 2; fi
  AUTOMUTE_STATE="off"
  if [ "$fixed" -eq 0 ] && [ "$already" -gt 0 ]; then TASK_NOTE="was already off"; fi
  return 0
}

# --- chip commands ---------------------------------------------------------
vendor_eq() { # compare two hex ids numerically
  [[ "$1" =~ ^0x[0-9a-fA-F]{1,8}$ && "$2" =~ ^0x[0-9a-fA-F]{1,8}$ ]] || return 1
  [ $(($1)) -eq $(($2)) ]
}

node_vendor() { # prints the vendor id of an HDA device node, if readable
  local dev="$1" b v out
  b="$(basename "$dev")"
  if [ -r "$P_SYS/$b/vendor_id" ]; then
    v=$(cat "$P_SYS/$b/vendor_id" 2>/dev/null || true); v="${v,,}"; v="${v//[[:space:]]/}"
    if [ -n "$v" ]; then printf '%s' "$v"; return 0; fi
  fi
  if [ "$SUDO_READY" -eq 1 ] || [ "${EUID:-$(id -u)}" -eq 0 ]; then
    out=$(sx hda-verb "$dev" 0x0 0xF00 0x00 2>/dev/null || true)
    if [[ "$out" =~ value[[:space:]]*=[[:space:]]*(0x[0-9a-fA-F]+) ]]; then
      v="${BASH_REMATCH[1]}"; printf '%s' "${v,,}"; return 0
    fi
  fi
  return 1
}

# Find the device node of the chosen Realtek codec. Never trusts a node by
# number alone: its vendor id must match (so an HDMI codec is never picked).
resolve_hda_dev() {
  local cand v
  for cand in "$P_DEV/hwC${CARD_NUM}D${CODEC_NUM}" "$P_DEV"/hwC"${CARD_NUM}"D*; do
    [ -e "$cand" ] || continue
    if v=$(node_vendor "$cand"); then
      if [ -n "$VENDOR" ]; then vendor_eq "$v" "$VENDOR" || continue
      else [[ "$v" == 0x10ec* ]] || continue; fi
    elif [ "$DRY_RUN" -ne 1 ]; then
      continue
    fi
    printf '%s' "$cand"; return 0
  done
  return 1
}

do_verbs() {
  local dev cmd
  VERBS_OK=0
  if ! dev=$(resolve_hda_dev); then TASK_NOTE="no matching Realtek device"; return 1; fi
  HDA_DEV="$dev"
  logp "Target: $dev"
  if [ "$DRY_RUN" -eq 1 ]; then VERBS_OK=$VERBS_TOTAL; TASK_NOTE="preview"; return 0; fi
  for cmd in "${GENERIC_VERBS[@]}"; do
    # shellcheck disable=SC2086
    if $SUDO hda-verb "$dev" $cmd >>"$LOG_FILE" 2>&1; then VERBS_OK=$((VERBS_OK + 1)); fi
  done
  TASK_NOTE="$VERBS_OK of $VERBS_TOTAL"
  [ "$VERBS_OK" -eq "$VERBS_TOTAL" ]
}

# --- keep the fix after restart (systemd replay) ---------------------------
write_root_file() { # mode dest content
  local mode="$1" dest="$2" content="$3" tmp dir rc
  if [ -L "$dest" ]; then logp "refusing to overwrite symlink $dest"; return 1; fi
  dir="${BACKUP_DIR:-/var/tmp}"; [ -d "$dir" ] || dir="/var/tmp"
  tmp=$(mktemp "$dir/af.XXXXXX") || return 1
  printf '%s\n' "$content" >"$tmp" || { rm -f "$tmp"; return 1; }
  $SUDO install -D -m "$mode" -o root -g root "$tmp" "$dest" >>"$LOG_FILE" 2>&1; rc=$?
  rm -f "$tmp"
  return "$rc"
}

helper_script() {
  local body
  body=$(cat <<'EOF'
#!/usr/bin/env bash
# Generated by AudioFix. Re-sends the Realtek codec start-up commands.
# Runs at boot and after suspend or hibernate. Settings: @CONF@
set -u
CONF="@CONF@"; SYS="@SYS@"; DEV="@DEV@"
[ -r "$CONF" ] || exit 0
command -v hda-verb >/dev/null 2>&1 || { echo "audiofix: hda-verb not found" >&2; exit 1; }
vid=""; verbs=()
while IFS='=' read -r k v; do
  case "$k" in VENDOR_ID) vid="$v" ;; VERB) verbs+=("$v") ;; esac
done <"$CONF"
[[ "$vid" =~ ^0x[0-9a-fA-F]{1,8}$ ]] || { echo "audiofix: bad VENDOR_ID in $CONF" >&2; exit 1; }
[ "${#verbs[@]}" -gt 0 ] || exit 0
vendor_of() {
  local n v out
  n="$(basename "$1")"
  if [ -r "$SYS/$n/vendor_id" ]; then cat "$SYS/$n/vendor_id" 2>/dev/null; return 0; fi
  out=$(hda-verb "$DEV/$n" 0x0 0xF00 0x00 2>/dev/null) || return 1
  if [[ "$out" =~ value[[:space:]]*=[[:space:]]*(0x[0-9a-fA-F]+) ]]; then echo "${BASH_REMATCH[1]}"; return 0; fi
  return 1
}
node=""
for ((t = 0; t < 30; t++)); do
  for d in "$SYS"/hwC*D*; do
    [ -e "$d" ] || continue
    v=$(vendor_of "$d") || continue
    if [[ "$v" =~ ^0x[0-9a-fA-F]{1,8}$ ]] && [ $((v)) -eq $((vid)) ]; then node="$DEV/$(basename "$d")"; break 2; fi
  done
  sleep 1
done
{ [ -n "$node" ] && [ -e "$node" ]; } || { echo "audiofix: codec $vid not found" >&2; exit 1; }
rc=0
for line in "${verbs[@]}"; do
  # shellcheck disable=SC2086
  hda-verb "$node" $line >/dev/null 2>&1 || rc=1
done
exit "$rc"
EOF
)
  body="${body//@CONF@/$P_ETC/audiofix/codec.conf}"
  body="${body//@SYS@/$P_SYS}"
  body="${body//@DEV@/$P_DEV}"
  printf '%s' "$body"
}

do_persist() {
  local conf="$P_ETC/audiofix/codec.conf" unit="$P_ETC/systemd/system/$UNIT_NAME" helper v cmd content
  if [ "$HAVE_SYSTEMD" -ne 1 ]; then TASK_NOTE="needs systemd"; return 3; fi
  v="$VENDOR"
  if [ -z "$v" ] && [ -n "$HDA_DEV" ]; then v=$(node_vendor "$HDA_DEV" || true); fi
  if ! [[ "$v" =~ ^0x[0-9a-fA-F]{1,8}$ ]]; then TASK_NOTE="could not read the chip id"; return 1; fi
  if [ "$DRY_RUN" -eq 1 ]; then TASK_NOTE="preview"; return 0; fi

  content="# Generated by AudioFix v${VERSION} on $(date -u +%FT%TZ) for ${MODEL}
VENDOR_ID=${v,,}"
  for cmd in "${GENERIC_VERBS[@]}"; do content+=$'\n'"VERB=$cmd"; done
  write_root_file 644 "$conf" "$content" || { TASK_NOTE="could not write settings"; return 1; }

  helper="$P_BIN/$HELPER_NAME"
  if ! write_root_file 755 "$helper" "$(helper_script)"; then
    helper="$P_ETC/audiofix/replay"
    write_root_file 755 "$helper" "$(helper_script)" || { TASK_NOTE="could not write helper"; return 1; }
  fi

  write_root_file 644 "$unit" "[Unit]
Description=AudioFix: re-apply Realtek codec settings
After=sound.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target

[Service]
Type=oneshot
ExecStart=${helper}

[Install]
WantedBy=multi-user.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target" \
    || { TASK_NOTE="could not write the service"; return 1; }

  run $SUDO systemctl daemon-reload || true
  run $SUDO systemctl enable "$UNIT_NAME" || { TASK_NOTE="could not enable the service"; return 1; }
  PERSIST_DONE=1
  TASK_NOTE="boot and wake-up"
  return 0
}

do_store_state() {
  if [ "$DRY_RUN" -eq 1 ]; then TASK_NOTE="preview"; return 0; fi
  if $SUDO alsactl store "$CARD_NUM" >>"$LOG_FILE" 2>&1; then STATE_SAVED=1; return 0; fi
  TASK_NOTE="mixer values may reset on restart"
  return 2
}

do_verify() {
  local ctl cur vrc
  FIX_RESULT="ok"; FIX_REASON=""
  if [ "$DRY_RUN" -eq 1 ]; then TASK_NOTE="preview"; return 0; fi
  if [ "$DO_VERBS" -eq 1 ] && [ "$VERBS_OK" -lt "$VERBS_TOTAL" ]; then
    FIX_RESULT="failed"; FIX_REASON="The chip did not accept the start-up commands."
  fi
  if [ "$DO_AUTOMUTE" -eq 1 ] && [ "${#AUTOMUTE_CTLS[@]}" -gt 0 ]; then
    for ctl in "${AUTOMUTE_CTLS[@]}"; do
      cur=$(automute_value "$ctl"); vrc=$?
      if [ "$vrc" -eq 0 ] && ! value_is_off "$cur"; then
        AUTOMUTE_STATE="failed"
        if [ "$FIX_RESULT" = "ok" ]; then FIX_RESULT="partial"; FIX_REASON="Auto-Mute is still on."; fi
      fi
    done
  fi
  [ "$FIX_RESULT" = "ok" ] && return 0
  [ "$FIX_RESULT" = "partial" ] && return 2
  return 1
}

# ---------------------------------------------------------------------------
# Undo
# ---------------------------------------------------------------------------
PERM_ITEMS=()
list_permanent() {
  local f
  PERM_ITEMS=()
  for f in "$P_ETC/systemd/system/$UNIT_NAME" "$P_BIN/$HELPER_NAME" "$P_ETC/audiofix/replay" \
           "$P_ETC/audiofix/codec.conf" "$P_BIN/audiofix-verbs.sh"; do
    if [ -e "$f" ] || [ -L "$f" ]; then PERM_ITEMS+=("$f"); fi
  done
  f="$P_ETC/modprobe.d/alsa-fix.conf"
  if [ -f "$f" ] && [ ! -L "$f" ] && grep -q 'Generated by AudioFix' "$f" 2>/dev/null; then PERM_ITEMS+=("$f"); fi
  return 0
}

remove_permanent() {
  local f n=0 bad=0 unit="$P_ETC/systemd/system/$UNIT_NAME" bdir
  list_permanent
  if [ "${#PERM_ITEMS[@]}" -eq 0 ]; then TASK_NOTE="nothing installed"; return 3; fi
  if [ "$DRY_RUN" -eq 1 ]; then TASK_NOTE="${#PERM_ITEMS[@]} item(s)"; return 0; fi
  if [ -e "$unit" ] && command -v systemctl >/dev/null 2>&1; then
    run $SUDO systemctl disable "$UNIT_NAME" || true
  fi
  for f in "${PERM_ITEMS[@]}"; do
    if [ -L "$f" ]; then logp "refusing to remove symlink $f"; bad=$((bad + 1)); continue; fi
    if $SUDO rm -f "$f" >>"$LOG_FILE" 2>&1; then n=$((n + 1)); else bad=$((bad + 1)); fi
  done
  $SUDO rmdir "$P_ETC/audiofix" >>"$LOG_FILE" 2>&1 || true
  if command -v systemctl >/dev/null 2>&1; then run $SUDO systemctl daemon-reload || true; fi
  # Older versions overwrote a modprobe file; put the user's original back if we saved one.
  if bdir=$(latest_backup_dir) && [ -f "$bdir/alsa-fix.conf" ] && ! grep -q 'Generated by AudioFix' "$bdir/alsa-fix.conf" 2>/dev/null; then
    $SUDO install -D -m 644 "$bdir/alsa-fix.conf" "$P_ETC/modprobe.d/alsa-fix.conf" >>"$LOG_FILE" 2>&1 || true
  fi
  TASK_NOTE="$n item(s)"
  [ "$bad" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Screens
# ---------------------------------------------------------------------------
bye() { # bye "message"  (clean exit, nothing changed)
  printf '\n  %s%s%s\n\n' "$C_DIM" "$1" "$C_RESET"
  exit "$EXIT_OK"
}

screen_welcome() {
  brand
  para "Fixes silent, muted or cut-off sound on Realtek audio chips."
  note "Takes about a minute. Your sound settings are saved first."
  blank
  menu "Start AudioFix?" "Yes, start|Begin the guided fix" "No, exit|Close without changing anything"
  [ "$MENU_IDX" -eq 0 ] || bye "Nothing was changed."
}

screen_about() {
  page "What this fixes"
  para "On some Realtek chips, Linux leaves the amplifier or Auto-Mute in the wrong state: no sound, though nothing looks muted."
  blank
  heading "You may have it if"
  bullet "Speakers stay silent after you unplug headphones."
  bullet "The front headphone jack is silent, but the rear one works."
  bullet "Volume is up, nothing is muted, and there is still no sound."
  blank
  note "Terms: carefully tested and made for the issue above. Provided as is, with no warranty. Use at your own risk."
  blank
  menu "Do you agree and want to proceed?" \
    "I agree, proceed|You accept the terms above" \
    "I'm not sure, exit|Close without changing anything"
  [ "$MENU_IDX" -eq 0 ] || bye "Nothing was changed."
}

no_chip_screen() {
  line_fail "No Realtek audio chip found"
  blank
  if [ -n "$OVERRIDE_CARD" ]; then note "Sound card ${OVERRIDE_CARD} has no Realtek codec. Run with --list-chips to see what exists."
  else
    note "Checked your sound cards and found nothing this fix applies to. If no card shows up at all, check that onboard audio is enabled in the BIOS."
  fi
  if [ -n "$USB_HINT" ]; then
    blank
    note "A USB audio device was found. USB sound (such as ALC4080) needs a different fix: a USB-Audio profile, not these chip commands."
  fi
  blank
  exit "$EXIT_HW"
}

unknown_chip_gate() {
  if [ "$FORCE" -eq 1 ]; then logp "Unknown chip allowed by --force"; return 0; fi
  if [ "$INTERACTIVE" -ne 1 ]; then
    die "Chip ${MODEL} is not on the tested list, so the standard commands may not suit it. Nothing was changed. Re-run with --chip ALCxxx --force to try anyway." "$EXIT_HW"
  fi
  blank
  line_warn "Chip ${MODEL} is not on the tested list"
  note "The standard commands may not suit it. Nothing has been changed yet."
  blank
  menu "Continue anyway?" "Stop|Recommended: nothing is changed" "Continue anyway|Use the standard commands on this chip"
  [ "$MENU_IDX" -eq 1 ] || bye "Nothing was changed."
}

screen_check() {
  local i label
  page "Checking your system"
  init_sudo
  line_ok "System" "$OS_NAME"
  line_ok "Sound server" "$SOUND_SERVER"
  if [ "$NEED_UTILS" -eq 1 ] || [ "$NEED_TOOLS" -eq 1 ]; then
    if [ -n "$BLOCK_MSG" ]; then
      line_fail "Sound tools are missing"; blank; para "$BLOCK_MSG"; blank; exit "$EXIT_PKG"
    fi
    if [ -z "$PM" ]; then
      line_fail "Sound tools are missing"; blank
      para "Install alsa-utils and alsa-tools with your package manager, then run AudioFix again."; blank
      exit "$EXIT_PKG"
    fi
    line_warn "Sound tools" "will be installed"
  else
    line_ok "Sound tools" "installed"
  fi
  detect_chips || no_chip_screen
  if [ "${#FOUND_MODELS[@]}" -eq 1 ]; then SEL=0
  elif [ "$INTERACTIVE" -eq 1 ]; then
    blank
    local -a opts=()
    for i in "${!FOUND_MODELS[@]}"; do opts+=("Realtek ${FOUND_MODELS[$i]}, card ${FOUND_CARDS[$i]}|${FOUND_IFACES[$i]} codec"); done
    menu "More than one chip found. Which one is not working?" "${opts[@]}"
    SEL="$MENU_IDX"
  else
    SEL=0; logp "Several chips found; using the first (use --card N to choose)"
  fi
  select_chip "$SEL"
  label="Realtek ${MODEL}, card ${CARD_NUM}"
  line_ok "Audio chip" "$label"

  DO_VERBS=1
  case "$IFACE" in
    UNKNOWN) unknown_chip_gate ;;
    USB|SOF)
      if [ "$FORCE" -eq 1 ]; then line_warn "${MODEL} is ${IFACE} audio" "chip commands forced"
      else DO_VERBS=0; line_warn "${MODEL} is ${IFACE} audio" "chip commands do not apply"; fi ;;
  esac

  DO_AUTOMUTE=1
  [ "$KEEP_AUTOMUTE" -eq 0 ] || DO_AUTOMUTE=0
  if [ "$NEED_UTILS" -eq 0 ]; then pick_amixer; find_automute; fi
  if [ "$DO_AUTOMUTE" -eq 1 ] && [ "$NEED_UTILS" -eq 0 ] && [ "${#AUTOMUTE_CTLS[@]}" -eq 0 ]; then DO_AUTOMUTE=0; fi
  if [ "$DO_AUTOMUTE" -eq 1 ] && [ "$IS_LAPTOP" -eq 1 ] && [ "$INTERACTIVE" -eq 1 ]; then
    blank
    note "This looks like a laptop. With Auto-Mute off, the speakers keep playing when headphones are plugged in."
    blank
    menu "Auto-Mute" "Turn it off (the standard fix)|Recommended if speakers go silent" "Leave it as it is|Only unmute and send the chip commands"
    [ "$MENU_IDX" -eq 0 ] || DO_AUTOMUTE=0
  fi
  if [ "$INTERACTIVE" -eq 1 ]; then press_continue; fi
}

CHOICE_ACTIONS=()
screen_plan() {
  local title="Review" can_persist=1 why="" ctl
  local -a opts=()
  CHOICE_ACTIONS=()
  [ "$DRY_RUN" -eq 0 ] || title="Preview (nothing will change)"
  page "$title"
  kv "Chip" "Realtek ${MODEL}, card ${CARD_NUM}"
  kv "System" "${OS_NAME}, ${SOUND_SERVER}"
  blank
  heading "AudioFix will"
  if [ "$NEED_UTILS" -eq 1 ] || [ "$NEED_TOOLS" -eq 1 ]; then
    local need=""
    [ "$NEED_UTILS" -eq 0 ] || need="alsa-utils"
    [ "$NEED_TOOLS" -eq 0 ] || need="${need:+$need, }alsa-tools"
    bullet "Install the missing tools: ${need}"
  fi
  bullet "Unmute your outputs (Master, Speaker, Headphone)"
  [ "$DO_AUTOMUTE" -eq 0 ] || bullet "Turn off Auto-Mute"
  [ "$DO_VERBS" -eq 0 ] || bullet "Send ${VERBS_TOTAL} start-up commands to the chip"
  blank
  note "A backup of your sound settings is saved first."
  if [ -n "$SOF_HINT" ]; then note "Your system also uses SOF audio. If sound is still missing afterwards, a firmware or kernel update may be needed."; fi
  blank

  [ "$DO_VERBS" -eq 1 ] || { can_persist=0; why="Only chip commands need re-applying"; }
  [ "$HAVE_SYSTEMD" -eq 1 ] || { can_persist=0; why="Keeping it after restart needs systemd"; }
  [ "$OS_ID" != "nixos" ] || { can_persist=0; why="NixOS manages system files itself"; }

  if [ "$PERSIST" = "no" ]; then can_persist=0; why="Session only (--no-persist)"; fi
  if [ "$can_persist" -eq 1 ] && [ "$PERSIST" = "yes" ]; then
    opts=("Apply and keep after restart|Re-applied at every boot and wake-up" "Cancel|Nothing is changed")
    CHOICE_ACTIONS=(persist cancel)
  elif [ "$can_persist" -eq 1 ]; then
    opts=("Apply and keep after restart|Recommended: re-applied at every boot and wake-up"
          "Apply for this session only|Lost on the next restart"
          "Cancel|Nothing is changed")
    CHOICE_ACTIONS=(persist temp cancel)
  else
    opts=("Apply the fix|${why:-Takes effect now}" "Cancel|Nothing is changed")
    CHOICE_ACTIONS=(temp cancel)
  fi
  if [ "$INTERACTIVE" -eq 1 ]; then
    menu "Apply the fix?" "${opts[@]}"
    case "${CHOICE_ACTIONS[$MENU_IDX]}" in
      persist) DO_PERSIST=1 ;;
      temp) DO_PERSIST=0 ;;
      *) bye "Nothing was changed." ;;
    esac
  else
    if [ "${CHOICE_ACTIONS[0]}" = "persist" ]; then DO_PERSIST=1; else DO_PERSIST=0; fi
  fi
  [ "$DO_VERBS" -eq 1 ] || DO_PERSIST=0
  return 0
}

screen_apply() {
  local title="Applying"
  [ "$DRY_RUN" -eq 0 ] || title="Preview"
  page "$title"
  if [ "$NEED_UTILS" -eq 1 ] || [ "$NEED_TOOLS" -eq 1 ]; then
    task "Install the missing tools" install_deps || die "Could not install the sound tools. Install alsa-utils and alsa-tools yourself, then run AudioFix again." "$EXIT_PKG"
    NEED_UTILS=0; NEED_TOOLS=0
    pick_amixer; find_automute
    if [ "$DO_AUTOMUTE" -eq 1 ] && [ "${#AUTOMUTE_CTLS[@]}" -eq 0 ]; then DO_AUTOMUTE=0; fi
  fi
  if ! task "Save a backup" backup_settings; then
    if [ "$INTERACTIVE" -eq 1 ]; then
      blank
      menu "No backup could be saved. Continue anyway?" "Stop|Recommended: nothing is changed" "Continue without a backup|Undo will not be possible"
      [ "$MENU_IDX" -eq 1 ] || bye "Nothing was changed."
    else
      logp "Continuing without a backup"
    fi
  fi
  CHANGES_STARTED=1
  [ "$DRY_RUN" -eq 1 ] && CHANGES_STARTED=0

  task "Unmute outputs" do_unmute || true
  if [ "$DO_AUTOMUTE" -eq 1 ]; then task "Turn off Auto-Mute" do_automute || true
  else line_skip "Auto-Mute" "left as it is"; fi
  if [ "$DO_VERBS" -eq 1 ]; then task "Send chip commands" do_verbs || true
  else line_skip "Chip commands" "not used for ${IFACE} audio"; fi
  if [ "$DO_PERSIST" -eq 1 ]; then
    if [ "$VERBS_OK" -eq "$VERBS_TOTAL" ]; then task "Keep the fix after restart" do_persist || true
    else line_skip "Keep the fix after restart" "skipped: the commands did not work"; fi
  fi
  task "Save mixer settings" do_store_state || true
  task "Check the result" do_verify || true
}

screen_result() {
  blank
  rule
  blank
  if [ "$DRY_RUN" -eq 1 ]; then
    line_ok "Preview finished" "nothing was changed"
    blank; return 0
  fi
  case "$FIX_RESULT" in
    ok)
      line_ok "Your audio fix is active"
      note "Play a sound to check it."
      if [ "$DO_PERSIST" -eq 1 ] && [ "$PERSIST_DONE" -eq 0 ]; then
        blank; line_warn "It was not made permanent" "a restart will undo it"
      elif [ "$DO_PERSIST" -eq 0 ] && [ "$DO_VERBS" -eq 1 ]; then
        blank; line_warn "Session only" "a restart will undo the chip commands"
      fi ;;
    partial)
      line_warn "Applied, with a problem"; note "$FIX_REASON" ;;
    *)
      line_fail "The fix did not take effect"; note "$FIX_REASON"
      note "Nothing was made permanent. Run again with --dry-run, or share the log below when you ask for help." ;;
  esac
  blank
  if [ "$BACKUP_OK" -eq 1 ]; then kv "Undo" "$(self_cmd) --restore"; fi
  kv "Log" "$LOG_FILE"
  blank
}

do_reboot() {
  local n
  printf '  %sRestarting in 3 seconds. Press Ctrl+C to cancel.%s\n' "$C_DIM" "$C_RESET"
  for n in 3 2 1; do sleep 1; done
  logp "Restarting"
  # shellcheck disable=SC2086
  $SUDO systemctl reboot >>"$LOG_FILE" 2>&1 || $SUDO reboot >>"$LOG_FILE" 2>&1 || die "Could not restart. Please restart manually." "$EXIT_ENV"
}

offer_reboot() {
  [ "$NO_REBOOT" -eq 0 ] || return 0
  [ "$DRY_RUN" -eq 0 ] || return 0
  [ "$FIX_RESULT" != "failed" ] || return 0
  if [ "$PERSIST_DONE" -ne 1 ]; then return 0; fi
  if [ "$DO_REBOOT" -eq 1 ]; then do_reboot; return 0; fi
  if [ "$INTERACTIVE" -eq 1 ]; then
    menu "Restart your computer now?" \
      "Restart now|The fix is already active; a restart confirms it survives boot" \
      "Restart later|Restart whenever you like"
    if [ "$MENU_IDX" -eq 0 ]; then do_reboot; else printf '\n'; fi
  else
    note "Restart when you like to confirm the fix survives boot."
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Flows
# ---------------------------------------------------------------------------
flow_undo() {
  local bdir="" do_remove=0 any=0
  [ "$UNINSTALL" -eq 0 ] || do_remove=1
  if [ "$INTERACTIVE" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
    usage_err "no terminal for the menus. Run it in a terminal, or add --yes"
  fi
  if [ "$INTERACTIVE" -eq 1 ]; then page "Undo"; else printf '\nUndo\n'; fi
  [ "$DRY_RUN" -eq 1 ] || acquire_lock
  init_sudo
  if [ -n "$RESTORE_DIR" ]; then
    bdir="$RESTORE_DIR"
    [ -d "$bdir" ] || die "Backup folder not found: $bdir" "$EXIT_USAGE"
  else
    bdir=$(latest_backup_dir || true)
  fi
  list_permanent
  heading "AudioFix will"
  if [ "$do_remove" -eq 1 ] && [ "${#PERM_ITEMS[@]}" -gt 0 ]; then bullet "Remove the permanent fix (boot service and settings)"; any=1; fi
  if [ -n "$bdir" ]; then bullet "Put back the sound settings saved in $(basename "$bdir")"; any=1; fi
  blank
  if [ "$any" -eq 0 ]; then
    [ -z "$RESTORE_DIR" ] || die "No saved sound settings in $RESTORE_DIR." "$EXIT_ENV"
    bye "Nothing to undo. No backup or permanent fix was found."
  fi
  if [ "$INTERACTIVE" -eq 1 ]; then
    menu "Undo now?" "Undo|Put things back as they were" "Cancel|Nothing is changed"
    [ "$MENU_IDX" -eq 0 ] || bye "Nothing was changed."
  fi
  local rc=0
  if [ "$do_remove" -eq 1 ] && [ "${#PERM_ITEMS[@]}" -gt 0 ]; then task "Remove the permanent fix" remove_permanent || rc=1; fi
  if [ -n "$bdir" ]; then
    if [ "$NEED_UTILS" -eq 1 ]; then line_fail "Put back saved settings" "alsa-utils is not installed"; rc=1
    else task "Put back saved settings" restore_backup_dir "$bdir" || rc=1; fi
  fi
  blank
  if [ "$DRY_RUN" -eq 1 ]; then line_ok "Preview finished" "nothing was changed"
  elif [ "$rc" -eq 0 ]; then line_ok "Undo finished"
  else line_fail "Undo finished with problems"; kv "Log" "$LOG_FILE"; fi
  blank
  return "$rc"
}

flow_fix() {
  if [ "$INTERACTIVE" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
    usage_err "no terminal for the menus. Run it in a terminal, or add --yes to accept the terms and apply the recommended fix"
  fi
  if [ "$INTERACTIVE" -eq 1 ]; then
    screen_welcome
    screen_about
  else
    brand
    [ "$ASSUME_YES" -eq 0 ] || note "--yes means you accept the terms: no warranty, use at your own risk."
  fi
  [ "$DRY_RUN" -eq 1 ] || acquire_lock
  screen_check
  screen_plan
  screen_apply
  screen_result
  offer_reboot
  case "$FIX_RESULT" in
    ok) return 0 ;;
    *) return "$EXIT_VERIFY" ;;
  esac
}

# ---------------------------------------------------------------------------
# Main (last line of the file, so a cut-off download can never run half a script)
# ---------------------------------------------------------------------------
main() {
  local rc=0
  parse_args "$@"
  init_ui
  init_log
  trap cleanup EXIT
  trap on_interrupt INT TERM HUP
  detect_os

  if [ "$LIST_ONLY" -eq 1 ]; then
    detect_chips || { echo "No Realtek audio chip found." >&2; exit "$EXIT_HW"; }
    list_chips
    exit 0
  fi
  if [ "$RESTORE" -eq 1 ] || [ "$UNINSTALL" -eq 1 ]; then
    flow_undo; rc=$?
    exit "$rc"
  fi
  flow_fix; rc=$?
  exit "$rc"
}

main "$@"
