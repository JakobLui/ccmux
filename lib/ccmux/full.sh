# ccmux: full view: the right pane's tab, live, in a large tmux popup.
# shellcheck shell=bash
#
# The tab's pane moves into a tmux session of its own, and a nested client in a
# popup shows that session; a placeholder takes the pane's place in the right
# slot (`aside` gives that placeholder while it does, so layout and focus code
# see the slot as it is). State: $STATE/full = "ID PANE PLACEHOLDER".
#
# full_end swaps the pane back and kills the session, which also closes the
# popup. It runs when the popup closes (its client detached), on the full-view
# key pressed again (inside the popup too: the nested client has the same key
# bindings), and before anything else moves panes: switch, side, kill.

full_session() { printf '%s-full' "$SESSION"; }

full_active() { local f; sread f full; [ -n "$f" ]; }

cmd_full() { # [client]: open the active session's tab in full view, or end it
  local client=$1 id pane ph mode dir title
  if full_active; then full_end; return 0; fi
  server_running || { msg "ccmux is not running"; return 1; }
  tmux_version_ok || { msg "full view needs tmux >= 3.2"; return 1; }
  id=$(active_id)
  [ -n "$id" ] || { msg "no active session"; return 1; }
  lock
  # pressed twice quickly: the first one may have opened it while we waited
  if full_active; then unlock; full_end; return 0; fi
  aread mode "$id" side_mode; aread dir "$id" dir; aread pane "$id" "pane_$mode"
  if ! pane_alive "$pane"; then unlock; msg "no $mode tab to show"; return 1; fi
  # Left over from a crash. Safe to kill: `full` is written before a tab's pane
  # goes in, so with no `full` there is no live pane in it.
  t kill-session -t "=$(full_session)" 2>/dev/null
  if ! ph=$(t new-session -d -s "$(full_session)" -x 80 -y 24 -P -F '#{pane_id}' "$SELFQ _placeholder full"); then
    unlock; msg "could not open the full view"; return 1
  fi
  # the popup's client sizes the window, has no status bar of its own
  # (set-option takes a pane target: "=session" alone is not one, "=session:" is)
  t set -t "=$(full_session):" status off \; set -w -t "=$(full_session):" window-size latest 2>/dev/null
  sset full "$id $pane $ph"
  if ! t swap-pane -d -s "$pane" -t "$ph"; then
    sclear full
    t kill-session -t "=$(full_session)" 2>/dev/null
    unlock; msg "could not open the full view"; return 1
  fi
  unlock
  poke
  [ "$mode" = files ] && yazi_full_layout "$id" on
  title=" $mode · $(short_path "$dir") "
  # blocks until the popup closes
  if tmux_at_least 3 3; then
    t display-popup ${client:+-c "$client"} -E -w 90% -h 90% -T "$title" "$SELFQ _full-attach"
  else
    t display-popup ${client:+-c "$client"} -E -w 90% -h 90% "$SELFQ _full-attach"
  fi
  full_end
  if [ "$(active_id)" = "$id" ] && [ "$(aget "$id" side_mode)" = "$mode" ]; then t select-pane -t "$pane" 2>/dev/null; fi
  return 0
}

# Put the pane back where its placeholder is, and close the popup.
full_end() {
  local f id pane ph files had=$LOCKED
  [ -f "$STATE/full" ] || return 0
  [ "$had" = 1 ] || lock
  sread f full # again: the popup closing and the key can both get here
  if [ -z "$f" ]; then [ "$had" = 1 ] || unlock; return 0; fi
  # shellcheck disable=SC2086
  set -- $f
  id=$1 pane=$2 ph=$3
  if pane_alive "$pane"; then
    if pane_alive "$ph"; then
      t swap-pane -d -s "$pane" -t "$ph" 2>/dev/null
    else
      # its place is gone: keep it alive in a hidden window of its own
      log "full view: placeholder $ph is gone; parking $pane"
      t break-pane -d -s "$pane" -t "=$SESSION:" 2>/dev/null
    fi
  fi
  sclear full
  t kill-session -t "=$(full_session)" 2>/dev/null
  relayout
  [ "$had" = 1 ] || unlock
  poke
  aread files "$id" pane_files
  [ "$files" = "$pane" ] && yazi_full_layout "$id" off
  return 0
}

# yazi_full_layout ID on|off: the files tab's yazi in its full-view ratio, or back
yazi_full_layout() {
  local y r
  aread y "$1" yazi_id
  [ -n "$y" ] && has ya || return 0
  if [ "$2" = on ]; then r=$(printf '%s' "$CCMUX_YAZI_FULL_RATIO" | tr ',' ' '); else r=reset; fi
  # in the background: never hold anything up on a yazi that doesn't answer
  ( ya emit-to "$y" plugin ccmux "$r" >/dev/null 2>&1 & )
}

# The popup's command: a client of this server showing the full-view session.
cmd_full_attach() {
  unset TMUX TMUX_PANE
  exec tmux -L "$SOCK" attach -t "=$(full_session)"
}
