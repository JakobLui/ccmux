# ccmux: configuration, paths and the helpers every module uses.
# shellcheck shell=bash
#
# Sourcing this file (or any other module) only defines things. Nothing touches
# the disk or tmux until ccmux_init runs, so tests can source the lot.

CCMUX_VERSION=0.1.0
SESSION=ccmux

# Colours are numbered once here; status.sh uses the numbers for tmux's
# #[fg=colourN] and the C_* strings for the TUIs.
N_ACC=208 N_RUN=214 N_WAIT=203 N_DONE=114 N_IDLE=244 N_DEAD=240 N_ALERT=52
E=$'\e'
R="${E}[0m" B="${E}[1m" D="${E}[2m" REV="${E}[7m"
C_ACC="${E}[38;5;${N_ACC}m" C_RUN="${E}[38;5;${N_RUN}m" C_WAIT="${E}[38;5;${N_WAIT}m"
C_DONE="${E}[38;5;${N_DONE}m" C_IDLE="${E}[38;5;${N_IDLE}m" C_DEAD="${E}[38;5;${N_DEAD}m"
BG_ACT="${E}[48;5;237m" BG_HOV="${E}[48;5;235m" BG_ALERT="${E}[48;5;${N_ALERT}m"
fg() { printf '%s[38;5;%sm' "$E" "$1"; }
bg() { printf '%s[48;5;%sm' "$E" "$1"; }

# Load the user's config, apply defaults, work out the paths.
# Every default lives here; ccmux.conf.example documents the same list.
ccmux_init() {
  CONFIG_FILE=${CCMUX_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/ccmux/config}
  # shellcheck disable=SC1090
  [ -f "$CONFIG_FILE" ] && . "$CONFIG_FILE"

  : "${CCMUX_CLAUDE_CMD:=claude}"      # command used to start claude (word-split)
  : "${CCMUX_SIDEBAR_WIDTH:=30}"       # columns
  : "${CCMUX_RIGHT_WIDTH:=38}"         # percent of window width
  : "${CCMUX_DEFAULT_MODE:=files}"     # files | git | diff | shell
  : "${CCMUX_NOTIFY:=1}"               # desktop notifications: 1 | 0 | always
  : "${CCMUX_USER_TMUX_CONF:=1}"       # source ~/.tmux.conf first
  : "${CCMUX_EDIT_POPUP:=1}"           # open the editor in a tmux popup
  : "${CCMUX_FILES:=auto}"             # files tab: auto (yazi, else ranger) | yazi | ranger
  : "${CCMUX_YAZI_RATIO=1,2,4}"       # yazi columns: parent, files, preview; empty = yazi's own
  : "${CCMUX_YAZI_FULL_RATIO=2,2,5}"  # the same in full view; empty = as in the pane
  : "${CCMUX_EDIT_RULES:=${CCMUX_RANGER_EDIT_RULES:-1}}" # yazi/ranger open yaml/toml/ts/... in the editor
  : "${CCMUX_ALT_KEYS:=1}"             # prefix-less Alt-j/k/h/l/n/1-9 (see usage)
  : "${CCMUX_ARROW_KEYS:=1}"           # Alt-arrows = Alt-k/j/h/l (takes Alt-arrows from claude)
  : "${CCMUX_PREFIX:=}"                # e.g. C-Space; empty = keep your tmux prefix
  : "${CCMUX_POINTER:=1}"              # hand pointer over clickable items (kitty, ghostty, iTerm2, foot)
  : "${CCMUX_FOCUS_RESIZE:=1}"         # right pane takes claude's width while it has focus
  : "${CCMUX_HISTORY:=40}"            # past conversations in the sidebar; 0 = none
  : "${CCMUX_SOCKET:=ccmux}"

  SOCK=$CCMUX_SOCKET
  STATE=${CCMUX_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/ccmux/$SOCK}
  AGENTS=$STATE/agents
}

die() { printf 'ccmux: %s\n' "$*" >&2; exit 1; }
has() { command -v "$1" >/dev/null 2>&1; }

# CCMUX_DEBUG=1 appends to $STATE/debug.log, including every tmux command that fails.
log() {
  [ -n "${CCMUX_DEBUG:-}" ] || return 0
  printf '%s [%s] %s\n' "$(date +%T)" "$$" "$*" >>"$STATE/debug.log" 2>/dev/null
  return 0
}

# All tmux calls go through here: ccmux's own server, never the user's.
t() {
  if [ -z "${CCMUX_DEBUG:-}" ]; then tmux -L "$SOCK" "$@"; return; fi
  local rc
  tmux -L "$SOCK" "$@"; rc=$?
  [ $rc -eq 0 ] || log "tmux exit $rc: $*"
  return $rc
}

# Compare the answer with the id: newer tmux (seen on 3.6) exits 0 and prints
# nothing for a pane that no longer exists, so the exit status proves nothing.
pane_alive() { [ -n "$1" ] && [ "$(tmux -L "$SOCK" display-message -p -t "$1" '#{pane_id}' 2>/dev/null)" = "$1" ]; }
server_running() { t has-session -t "=$SESSION" 2>/dev/null; }
short_path() { case $1 in "$HOME") printf '~' ;; "$HOME"/*) printf '~/%s' "${1#"$HOME"/}" ;; *) printf '%s' "$1" ;; esac; }

tmux_version_ok() { tmux_at_least 3 2; } # popups and terminal-features

tmux_at_least() { # MAJOR MINOR
  local v
  v=$(tmux -V 2>/dev/null | sed 's/[^0-9.]*\([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2/')
  # shellcheck disable=SC2086
  set -- $v "$1" "$2"
  [ -n "$1" ] && [ -n "$3" ] && { [ "$1" -gt "$3" ] || { [ "$1" -eq "$3" ] && [ "${2:-0}" -ge "$4" ]; }; }
}

msg() { if [ -n "${TMUX:-}" ] || server_running; then t display-message -d 3000 "ccmux: $*" 2>/dev/null || printf 'ccmux: %s\n' "$*" >&2; else printf 'ccmux: %s\n' "$*" >&2; fi; }
