# ccmux: tmux geometry: server start, the main window's slots, pane swapping sizes, focus.
# shellcheck shell=bash

init_server() {
  has tmux || die "tmux is not installed (brew install tmux)"
  tmux_version_ok || printf 'ccmux: warning: tmux >= 3.2 recommended (found %s)\n' "$(tmux -V)" >&2
  mkdir -p "$STATE"
  state_reset
  write_tmux_conf
  write_hooks_file

  local cols=200 rows=50 sz
  sz=$(stty size 2>/dev/null </dev/tty) && { rows=${sz% *}; cols=${sz#* }; }
  [ "$cols" -gt 0 ] 2>/dev/null || cols=200

  local bar mid side tabs win
  t -f "$STATE/tmux.conf" new-session -d -s "$SESSION" -n main -x "$cols" -y "$((rows - 1))" \
    "$SELFQ _sidebar" ||
    die "could not start tmux server"
  t set-environment -g CCMUX_SOCKET "$SOCK"
  t set-environment -g CCMUX_STATE_DIR "$STATE"
  win=$(t display-message -p -t "=$SESSION:" '#{window_id}')
  bar=$(t display-message -p -t "$win" '#{pane_id}')
  mid=$(t split-window -h -d -t "$bar" -P -F '#{pane_id}' "$SELFQ _placeholder mid")
  side=$(t split-window -h -d -t "$mid" -P -F '#{pane_id}' "$SELFQ _placeholder side")
  tabs=$(t split-window -v -b -d -l 1 -t "$side" -P -F '#{pane_id}' "$SELFQ _tabs")
  sset main_win "$win"
  sset tabs "$tabs"
  t set -p -t "$bar" @ccmux_ui 1
  t set -p -t "$tabs" @ccmux_ui 1
  sset bar "$bar"
  sset ph_mid "$mid"
  sset ph_side "$side"
  t set -p -t "$bar" @ccmux_title "sessions"
  t set -p -t "$mid" @ccmux_title "claude"
  t set -p -t "$side" @ccmux_title "workspace"
  cmd_relayout
  t select-pane -t "$bar"
}

# Make sure the two placeholder panes exist (someone may have killed them).
ensure_placeholders() {
  local p
  sread p ph_mid
  if ! pane_alive "$p"; then
    p=$(t new-window -d -t "=$SESSION:" -n ph -P -F '#{pane_id}' "$SELFQ _placeholder mid")
    sset ph_mid "$p"
  fi
  sread p ph_side
  if ! pane_alive "$p"; then
    p=$(t new-window -d -t "=$SESSION:" -n ph -P -F '#{pane_id}' "$SELFQ _placeholder side")
    sset ph_side "$p"
  fi
}

# Re-fit everything to the main window's size. Takes the lock (unless the caller
# holds it): a relayout that runs halfway through a pane swap would read state
# that doesn't match the windows yet.
cmd_relayout() {
  server_running || return 0
  local had=$LOCKED
  [ "$had" = 1 ] || lock
  relayout
  [ "$had" = 1 ] || unlock
  return 0
}

relayout() {
  local win bar side tabs a w
  sread win main_win
  sread bar bar
  sread tabs tabs
  # The main window must follow the terminal. If it ever got pinned (see
  # fit_window), unpin it here so a relayout always repairs the layout.
  [ -n "$(t show-options -wv -t "$win" window-size 2>/dev/null)" ] && {
    log "main window was pinned to a fixed size; unpinning"
    t set-option -wu -t "$win" window-size 2>/dev/null
  }
  w=$(t display-message -p -t "$win" '#{window_width}' 2>/dev/null) || return 0
  pane_alive "$bar" && t resize-pane -t "$bar" -x "$CCMUX_SIDEBAR_WIDTH" 2>/dev/null
  pane_alive "$tabs" && t resize-pane -t "$tabs" -y 1 2>/dev/null
  a=$(active_id)
  if [ -n "$a" ]; then aside side "$a"; else sread side ph_side; fi
  local sidew wide
  sidew=$((w * CCMUX_RIGHT_WIDTH / 100))
  sread wide wide
  # wide: right and claude swap widths
  [ "$wide" = 1 ] && [ "$CCMUX_FOCUS_RESIZE" = 1 ] && sidew=$((w - CCMUX_SIDEBAR_WIDTH - 2 - sidew))
  pane_alive "$side" && t resize-pane -t "$side" -x "$sidew" 2>/dev/null
  slot_sizes
  # Hidden tab panes each sit alone in a window of their own, sized like the
  # right slot. Where a pane is comes from tmux, not from our state.
  # A tab in full view is in the popup's window, which its client sizes.
  local id m p pw aw full
  sread full full
  for id in $(list_agents); do
    fit_agent "$id"
    aread aw "$id" win
    for m in $MODES; do
      aread p "$id" "pane_$m"
      [ -n "$p" ] || continue
      case $full in *" $p "*) continue ;; esac
      pw=$(t display-message -p -t "$p" '#{window_id}' 2>/dev/null)
      [ -n "$pw" ] && [ "$pw" != "$aw" ] && fit_window "$pw" "$SIDEW" "$SIDEH"
    done
  done
  return 0
}

# Sizes of the visible claude slot and right slot → MIDW MIDH SIDEW SIDEH
slot_sizes() {
  local a mp sp
  a=$(active_id)
  if [ -n "$a" ]; then aread mp "$a" claude_pane; aside sp "$a"; else sread mp ph_mid; sread sp ph_side; fi
  # shellcheck disable=SC2046
  set -- $(t display-message -p -t "$mp" '#{pane_width} #{pane_height}' 2>/dev/null) \
         $(t display-message -p -t "$sp" '#{pane_width} #{pane_height}' 2>/dev/null)
  MIDW=${1:-120} MIDH=${2:-40} SIDEW=${3:-80} SIDEH=${4:-38}
}

# fit_window WINDOW W H — give a hidden window a fixed size. resize-window also
# sets `window-size manual` on it, which is right for hidden windows and would
# be a disaster for the main one (it would stop following the terminal), so the
# main window is refused here whatever the caller thinks it is passing.
fit_window() {
  [ -n "$1" ] || return 0
  local __main
  sread __main main_win
  if [ "$1" = "$__main" ]; then log "refusing to pin the main window ($1)"; return 0; fi
  t resize-window -t "$1" -x "$2" -y "$3" 2>/dev/null
  return 0
}

# A session's hidden window mirrors the main layout: [claude | filler/right]
fit_agent() {
  local win fl left
  aread win "$1" win; aread fl "$1" filler
  [ -n "$win" ] && [ -n "$fl" ] || return 0
  fit_window "$win" $((MIDW + 1 + SIDEW)) "$MIDH"
  left=$(t list-panes -t "$win" -F '#{pane_left} #{pane_id}' 2>/dev/null | sort -n | head -n 1)
  [ -n "$left" ] && t resize-pane -t "${left#* }" -x "$MIDW" 2>/dev/null
  t resize-pane -t "$fl" -y 1 2>/dev/null
  return 0
}

# Ask the sidebar and tab bar to redraw now. A signal doesn't work: bash >= 4
# finishes its `read -t` before running the trap. A keypress (F12, which
# read_event turns into EV=wake) ends the read at once in every bash version.
poke() {
  local bar tabs
  sread bar bar; sread tabs tabs
  [ -n "$bar" ] && t send-keys -t "$bar" F12 2>/dev/null
  [ -n "$tabs" ] && t send-keys -t "$tabs" F12 2>/dev/null
  return 0
}

# The three focus targets of the main window, left to right → FBAR FMID FSIDE
focus_panes() {
  local a
  a=$(active_id)
  sread FBAR bar
  if [ -n "$a" ]; then aread FMID "$a" claude_pane; aside FSIDE "$a"
  else sread FMID ph_mid; sread FSIDE ph_side; fi
}

cmd_focus() {
  local p cur idx=1 tabs win
  focus_panes
  sread tabs tabs; sread win main_win
  cur=$(t display-message -p -t "$win" '#{pane_id}' 2>/dev/null)
  case $cur in "$FBAR") idx=0 ;; "$FMID") idx=1 ;; "$FSIDE" | "$tabs") idx=2 ;; esac
  case $1 in
    sidebar) idx=0 ;;
    claude) idx=1 ;;
    right) idx=2 ;;
    next) idx=$(( (idx + 1) % 3 )) ;;
    prev) idx=$(( (idx + 2) % 3 )) ;;
    right-of) [ $idx -lt 2 ] && idx=$((idx + 1)) ;;
    left-of) [ $idx -gt 0 ] && idx=$((idx - 1)) ;;
    *) msg "focus: sidebar|claude|right|next|prev|left-of|right-of"; return 1 ;;
  esac
  case $idx in 0) p=$FBAR ;; 1) p=$FMID ;; 2) p=$FSIDE ;; esac
  [ -n "$p" ] && t select-pane -t "$p"
  return 0
}

# pane-focus-in hook: widen the right pane while it has focus, restore when
# claude gets focus back (the sidebar leaves the layout as it is).
cmd_focus_changed() {
  [ "$CCMUX_FOCUS_RESIZE" = 1 ] || return 0
  server_running || return 0
  local win cur want have
  focus_panes
  sread win main_win
  cur=$(t display-message -p -t "$win" '#{pane_id}' 2>/dev/null)
  case $cur in
    "$FSIDE") want=1 ;;
    "$FMID") want=0 ;;
    *) return 0 ;;
  esac
  sread have wide
  [ "${have:-0}" = "$want" ] && return 0
  sset wide "$want"
  cmd_relayout
}
