# ccmux: session status: the states, how they look, transitions, notifications.
# shellcheck shell=bash
#
# States and who sets them:
#   starting   claude is being launched              (panes.sh)
#   idle       waiting for a prompt                  (SessionStart; Stop while you watch;
#                                                     looking at a `done` session)
#   running    working                               (UserPromptSubmit, Pre/PostToolUse)
#   waiting    needs you: permission, question, plan (PreToolUse, Notification)
#   done       finished while you were elsewhere     (Stop)
#   exited     the claude process ended              (panes.sh)
# Every change goes through set_status. hook.sh maps Claude's events onto it.

# status_style STATUS → ST_COL ST_ICON ST_LABEL (for the sidebar)
status_style() {
  case $1 in
    running) ST_COL=$C_RUN ST_ICON="⠿" ST_LABEL=running ;;
    waiting) ST_COL="$C_WAIT$B" ST_ICON="!" ST_LABEL="needs input" ;;
    done) ST_COL=$C_DONE ST_ICON="✓" ST_LABEL=done ;;
    idle) ST_COL=$C_IDLE ST_ICON="◦" ST_LABEL=idle ;;
    exited) ST_COL=$C_DEAD ST_ICON="✗" ST_LABEL=exited ;;
    *) ST_COL=$C_IDLE ST_ICON="◦" ST_LABEL=${1:-starting} ;;
  esac
}

client_focused() { t list-clients -F '#{client_flags}' 2>/dev/null | grep -q focused; }

desktop_notify() { # title body
  [ "$CCMUX_NOTIFY" = 0 ] && return 0
  local title=$1 body=$2
  if [ "$(uname -s)" = Darwin ]; then
    title=${title//\"/\'}; body=${body//\"/\'}
    title=${title//\\/}; body=${body//\\/}
    osascript -e "display notification \"$body\" with title \"ccmux\" subtitle \"$title\" sound name \"Glass\"" >/dev/null 2>&1 &
  elif has notify-send; then
    notify-send -a ccmux "ccmux · $title" "$body" >/dev/null 2>&1 &
  fi
}

set_status() { # id status [message]
  local id=$1 st=$2 m=$3 old oldm name a
  aread old "$id" status; aread oldm "$id" status_msg
  [ "$old" = "$st" ] && [ "$oldm" = "$m" ] && return 0
  aset "$id" status "$st" || return 0 # session is gone
  aset "$id" status_msg "$m"
  aset "$id" status_ts "$(date +%s)"
  poke
  [ "$old" = "$st" ] && return 0
  case $st in waiting | done) ;; *) return 0 ;; esac
  aread name "$id" name
  a=$(active_id)
  local text
  if [ "$st" = waiting ]; then text="needs your input${m:+: $m}"; else text="finished"; fi
  if [ "$a" != "$id" ]; then
    t display-message -d 4000 "#[fg=colour$N_ACC]ccmux#[default]: $name $text" 2>/dev/null
  fi
  if [ "$a" != "$id" ] || ! client_focused || [ "$CCMUX_NOTIFY" = always ]; then
    desktop_notify "$name" "$text"
  fi
  t refresh-client -S 2>/dev/null
  return 0
}

# Claude finished its turn: `done` is a flag for a session you weren't watching.
status_stopped() { # id
  if [ "$(active_id)" = "$1" ] && client_focused; then set_status "$1" idle; else set_status "$1" done; fi
}

# You switched to the session: a `done` flag has been seen.
status_seen() { # id
  local st
  aread st "$1" status
  [ "$st" = done ] && set_status "$1" idle
  return 0
}

# tmux status line: `left` = active session's name, `right` = counters
cmd_summary() {
  server_running || return 0
  local id st w=0 d=0 r=0 a name out=""
  if [ "$1" = left ]; then
    a=$(active_id)
    [ -n "$a" ] && { aread name "$a" name; printf '#[fg=colour%s]▸ #[fg=colour252]%s#[default]' "$N_IDLE" "$name"; }
    return 0
  fi
  for id in $(list_agents); do
    aread st "$id" status
    case $st in waiting) w=$((w + 1)) ;; done) d=$((d + 1)) ;; running) r=$((r + 1)) ;; esac
  done
  [ $w -gt 0 ] && out="$out#[bg=colour$N_ALERT,fg=colour231,bold] ! $w waiting #[default] "
  [ $d -gt 0 ] && out="$out#[fg=colour$N_DONE]✓ $d done#[default]  "
  [ $r -gt 0 ] && out="$out#[fg=colour$N_RUN]⠿ $r running#[default]  "
  printf '%s#[fg=colour%s]prefix ? help#[default] ' "$out" "$N_DEAD"
}
