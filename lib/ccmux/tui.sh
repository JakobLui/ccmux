# ccmux: shared TUI toolkit for the sidebar and tab bar: input events, hover, pointer.
# shellcheck shell=bash

sb_size() {
  local sz
  sz=$(stty size 2>/dev/null) || sz="24 30"
  ROWS=${sz% *}; COLS=${sz#* }
}

SPIN=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)

# read_event: one key / mouse event, or a 1s timeout.
#   EV = timeout | intr | key | up | down | click | move | wheelup | wheeldown | leave | wake | none
# tmux never tells a pane that the mouse left it, so hover is cleared on focus-out,
# after ~1s idle when the last motion was at the pane edge, or after ~5s idle.
read_event() {
  read_event_raw
  [ -n "${CCMUX_DEBUG:-}" ] && [ "$EV" != timeout ] &&
    log "$(printf '%s ev=%s x=%s y=%s key=%q hov=%s' "${TMUX_PANE:-?}" "$EV" "$MX" "$MY" "$KEY" "$HOV")"
  return 0
}

read_event_raw() {
  EV="" KEY="" MX=0 MY=0
  local k2 c seq="" b rc t0=$SECONDS
  IFS= read -rsn1 -t 1 KEY; rc=$?
  # bash >= 4: timeout = 142 (128+SIGALRM), trapped signal = 128+n.
  # bash 3.2 (macOS): timeout, signal and EOF all return 1, so look at the clock.
  if [ $rc -eq 142 ]; then EV=timeout; return; fi
  if [ $rc -ne 0 ]; then
    if [ $rc -le 128 ] && [ $((SECONDS - t0)) -ge 1 ]; then EV=timeout; else EV=intr; fi
    return
  fi
  if [ "$KEY" != "$E" ]; then EV=key; return; fi
  EV=none
  IFS= read -rsn1 -t 1 k2; [ "$k2" = "[" ] || return
  # CSI: parameter bytes, then one final byte — consume the whole thing
  while IFS= read -rsn1 -t 1 c; do
    case $c in [0-9\;\<\=\>\?]) seq="$seq$c" ;; *) break ;; esac
  done
  case $c in
    A) EV=up ;;
    B) EV=down ;;
    O) EV=leave ;; # focus out (pane lost focus)
    "~") [ "$seq" = 24 ] && EV=wake ;; # F12 from poke(): just redraw
    M | m)
      case $seq in "<"*) ;; *) return ;; esac
      IFS=';' read -r b MX MY <<<"${seq#<}"
      if [ "$c" = M ]; then
        case $b in 0) EV=click ;; 35) EV=move ;; 64) EV=wheelup ;; 65) EV=wheeldown ;; esac
      fi ;;
  esac
}

tui_init() {
  # 1003 = report all mouse motion (hover), 1006 = SGR coordinates, 1004 = focus in/out
  # Echo off for the whole lifetime: input that arrives while we're busy (e.g. the
  # mouse release during a switch) would otherwise be echoed as raw escape codes.
  stty -echo -icanon min 1 time 0 2>/dev/null
  printf '%s[?1049h%s[?25l%s[?1003h%s[?1006h%s[?1004h' "$E" "$E" "$E" "$E" "$E"
  trap 'set_pointer default; printf "%s[?1004l%s[?1003l%s[?1006l%s[?25h%s[?1049l" "$E" "$E" "$E" "$E" "$E"; stty sane 2>/dev/null' EXIT
  trap 'sb_size' WINCH
  HOV="" PTR="" HIDLE=0 HEDGE=0
  sb_size
}

# OSC 22 pointer shape, passed through tmux. Terminals without support ignore it.
set_pointer() {
  [ "$CCMUX_POINTER" = 1 ] || return 0
  [ "$1" = "$PTR" ] && return 0
  PTR=$1
  printf '%sPtmux;%s%s]22;%s\a%s\\' "$E" "$E" "$E" "$1" "$E"
}

# hover_to TARGET — returns 1 (nothing to redraw) if the hover target didn't change
hover_to() {
  [ "$1" = "$HOV" ] && return 1
  HOV=$1
  if [ -n "$1" ]; then set_pointer pointer; else set_pointer default; fi
  return 0
}

hover_moved() { # x y — remember whether the mouse is on the pane's edge
  HIDLE=0 HEDGE=0
  if [ "$1" -le 1 ] || [ "$1" -ge $((COLS - 1)) ] || [ "$2" -le 1 ] || [ "$2" -ge "$ROWS" ]; then HEDGE=1; fi
}

hover_tick() { # on each 1s timeout; returns 0 if the hover was cleared
  [ -n "$HOV" ] || return 1
  HIDLE=$((HIDLE + 1))
  if [ "$HEDGE" = 1 ] || [ $HIDLE -ge 5 ]; then hover_to ""; return 0; fi
  return 1
}
