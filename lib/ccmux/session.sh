# ccmux: sessions: create, switch, kill, rename, list.
# shellcheck shell=bash
#
# Each session owns a hidden window [claude | filler / right pane]. Showing a
# session swaps its claude pane and right pane with the two placeholder panes
# of the main window.
#
# Invariant: the two placeholders are always either in the main window (no
# active session) or in the active session's hidden window. `active` is only
# written after the swap that makes it true has succeeded.

update_titles() {
  local id=$1 name dir mode cp sp
  aread name "$id" name; aread dir "$id" dir; aread mode "$id" side_mode
  aread cp "$id" claude_pane; aside sp "$id"
  dir=$(short_path "$dir")
  [ -n "$cp" ] && t set -p -t "$cp" @ccmux_title "$name · $dir" 2>/dev/null
  [ -n "$sp" ] && t set -p -t "$sp" @ccmux_title "$mode · $dir" 2>/dev/null
  return 0
}

# parse: [dir] [-n name] [-r session-id] [--attach id] [-- claude args...]
#   →  P_DIR P_NAME P_SID P_ATTACH P_ARGS(shell-quoted)
# --attach: run `claude attach <id>` (a background session) instead of claude.
parse_new_args() {
  P_DIR="" P_NAME="" P_SID="" P_ATTACH="" P_ARGS=""
  while [ $# -gt 0 ]; do
    case $1 in
      -n | --name)
        [ $# -ge 2 ] || die "$1 needs a name"
        P_NAME=$2; shift 2 ;;
      -r | --resume)
        valid_sid "${2:-}" || die "$1 needs a conversation id"
        P_SID=$2; shift 2 ;;
      --attach)
        valid_sid "${2:-}" || die "$1 needs a background session id"
        P_ATTACH=$2; shift 2 ;;
      --) shift; break ;;
      -*) die "unknown option: $1 (pass claude flags after --)" ;;
      *) [ -z "$P_DIR" ] && P_DIR=$1 || die "unexpected argument: $1"; shift ;;
    esac
  done
  local a
  [ -n "$P_SID" ] && [ -z "$P_ATTACH" ] && set -- --resume "$P_SID" "$@"
  for a in "$@"; do P_ARGS="$P_ARGS $(printf '%q' "$a")"; done
}

cmd_new() {
  parse_new_args "$@"
  local dir=${P_DIR:-$PWD} name=$P_NAME id cp sp fl out mode=$CCMUX_DEFAULT_MODE
  is_mode "$mode" || mode=${MODES%% *}
  case $dir in "~") dir=$HOME ;; "~/"*) dir=$HOME/${dir#"~/"} ;; esac
  [ -d "$dir" ] || { msg "no such directory: $dir"; return 1; }
  dir=$(cd "$dir" && pwd -P)
  [ -n "$name" ] || name=$(basename "$dir")
  server_running || init_server

  lock
  id=$(agent_create) || { unlock; msg "could not create session state"; return 1; }
  aset "$id" name "$name"
  aset "$id" dir "$dir"
  aset "$id" args "$P_ARGS"
  [ -n "$P_SID" ] && aset "$id" session_id "$P_SID"
  [ -n "$P_ATTACH" ] && aset "$id" attach "$P_ATTACH"
  aset "$id" side_mode "$mode"
  aset "$id" status starting
  aset "$id" status_ts "$(date +%s)"
  aset "$id" created "$(date +%s)"
  if ! out=$(t new-window -d -t "=$SESSION:" -n "ag-$id" -c "$dir" -P -F '#{window_id} #{pane_id}' "$SELFQ _claude $id"); then
    agent_remove "$id"
    unlock
    msg "could not create a window for $name"
    return 1
  fi
  cp=${out#* }
  sp=$(t split-window -h -d -t "$cp" -c "$dir" -P -F '#{pane_id}' "$SELFQ _side $id $mode")
  fl=$(t split-window -v -b -d -l 1 -t "$sp" -P -F '#{pane_id}' "$SELFQ _placeholder blank")
  aset "$id" win "${out% *}"
  aset "$id" filler "$fl"
  aset "$id" claude_pane "$cp"
  aset "$id" "pane_$mode" "$sp"
  slot_sizes
  fit_agent "$id"
  unlock
  update_titles "$id"
  cmd_switch "$id"
}

swap_out() { # put active agent's panes back into its own window
  local c
  c=$(swap_out_cmds "$1")
  # shellcheck disable=SC2086
  [ -n "$c" ] && t $c 2>/dev/null
  return 0
}

swap_out_cmds() { # tmux command chain (no spaces in pane ids) for swap_out
  local a=$1 cp sp phm phs out=""
  aread cp "$a" claude_pane; aside sp "$a"
  sread phm ph_mid; sread phs ph_side
  pane_alive "$cp" && out="swap-pane -d -s $cp -t $phm ;"
  pane_alive "$sp" && out="$out swap-pane -d -s $sp -t $phs ;"
  printf '%s' "$out"
}

cmd_switch() {
  local id=$1 cur cp sp phm phs win
  log "switch $id (ppid $PPID)"
  agent_exists "$id" || { msg "no such session: $id"; return 1; }
  server_running || die "ccmux is not running"
  full_end
  lock
  ensure_placeholders
  cur=$(active_id)
  aread cp "$id" claude_pane; aside sp "$id"
  sread win main_win
  if [ "$cur" != "$id" ]; then
    # one tmux invocation = one redraw: no flash of placeholders in between
    local chain=""
    [ -n "$cur" ] && chain=$(swap_out_cmds "$cur")
    sread phm ph_mid; sread phs ph_side
    # shellcheck disable=SC2086
    if t $chain swap-pane -d -s "$cp" -t "$phm" \; swap-pane -d -s "$sp" -t "$phs" \; \
      select-window -t "$win" \; select-pane -t "$cp"; then
      sset active "$id"
    else
      # tmux stops a command chain at the first error, so some swaps may have
      # happened. With no active session recorded, the next switch starts from
      # ensure_placeholders instead of trusting a layout that isn't there.
      log "switch to $id failed; clearing active"
      sclear active
      unlock
      msg "could not show session $id"
      poke
      return 1
    fi
  else
    t select-window -t "$win" \; select-pane -t "$cp" 2>/dev/null
  fi
  status_seen "$id"
  unlock
  t refresh-client -S 2>/dev/null
  poke
  return 0
}

cmd_nth() {
  local n=$1 i=0 id
  case $n in "" | *[!0-9]*) msg "nth: expected a number"; return 1 ;; esac
  for id in $(list_agents); do i=$((i + 1)); [ $i -eq "$n" ] && { cmd_switch "$id"; return; }; done
  msg "no session #$n"
}

cmd_cycle() { # +1 / -1
  local dir=$1 cur ids n=0 i=0 idx=0 id
  cur=$(active_id)
  ids=$(list_agents)
  for id in $ids; do n=$((n + 1)); [ "$id" = "$cur" ] && idx=$n; done
  [ $n -eq 0 ] && return 0
  idx=$(( (idx - 1 + dir + n) % n + 1 ))
  for id in $ids; do i=$((i + 1)); [ $i -eq $idx ] && { cmd_switch "$id"; return; }; done
  return 0
}

cmd_kill() {
  local id=${1:-$(active_id)} cur next
  agent_exists "$id" || { msg "no such session: $id"; return 1; }
  full_end
  lock
  cur=$(active_id)
  if [ "$cur" = "$id" ]; then swap_out "$id"; sclear active; fi
  local m p
  for m in $MODES; do
    aread p "$id" "pane_$m"
    [ -n "$p" ] && t kill-pane -t "$p" 2>/dev/null
  done
  for m in filler claude_pane; do
    aread p "$id" "$m"
    [ -n "$p" ] && t kill-pane -t "$p" 2>/dev/null
  done
  agent_remove "$id"
  unlock
  if [ "$cur" = "$id" ]; then
    next=$(list_agents | head -n 1)
    if [ -n "$next" ]; then cmd_switch "$next"; else
      local bar; sread bar bar; t select-pane -t "$bar" 2>/dev/null
    fi
  fi
  t refresh-client -S 2>/dev/null
  poke
  return 0
}

cmd_rename() {
  local id=$1; shift
  agent_exists "$id" || { msg "no such session: $id"; return 1; }
  [ -n "$*" ] || return 0
  aset "$id" name "$*"
  update_titles "$id"
  poke
}

cmd_ls() {
  server_running || { echo "ccmux is not running"; return 0; }
  local id a name st dir
  a=$(active_id)
  for id in $(list_agents); do
    aread name "$id" name; aread st "$id" status; aread dir "$id" dir
    printf '%s %-4s %-20s %-9s %s\n' "$([ "$id" = "$a" ] && echo '*' || echo ' ')" "$id" "$name" "$st" "$(short_path "$dir")"
  done
}

# Forget sessions whose claude pane vanished. Takes the lock, so it can't run
# halfway through cmd_new (which registers the session before its pane exists).
prune_dead() {
  local id cp panes
  lock
  if ! panes=" $(t list-panes -a -F '#{pane_id}' 2>/dev/null | tr '\n' ' ') " || [ "$panes" = "  " ]; then
    unlock # no answer from tmux: that is not evidence that panes died
    return 0
  fi
  for id in $(list_agents); do
    aread cp "$id" claude_pane
    [ -n "$cp" ] && case $panes in *" $cp "*) continue ;; esac
    log "pruning session $id (claude pane ${cp:-unset} is gone)"
    [ "$(active_id)" = "$id" ] && sclear active
    agent_remove "$id"
  done
  unlock
}
