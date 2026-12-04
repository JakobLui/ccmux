# ccmux: session state on disk. The only code that reads or writes $STATE.
# shellcheck shell=bash
#
# Plain files, one value per file, written atomically (temp file + rename).
#
#   $STATE/<key>                 global
#     active                     id of the session shown in the main window
#     seq                        last id handed out
#     main_win bar tabs          tmux ids of the main window, sidebar, tab bar
#     ph_mid ph_side             the two placeholder panes
#     wide                       1 while the right pane has claude's width
#     full                       "ID PANE PLACEHOLDER" while a tab is in full view (full.sh)
#   $STATE/agents/<id>/<key>     per session; <id> is digits only
#     name dir args created
#     status status_msg status_ts
#     session_id                 Claude's conversation id (for resume)
#     branch                     git branch, refreshed by the sidebar
#     win claude_pane filler     the session's hidden window and its panes
#     side_mode                  the right-pane tab on show
#     pane_<mode>                that tab's pane, once it has been opened
#
# The right pane on show is always pane_<side_mode>; it is not stored twice.

# aread VAR ID KEY — read one session field into VAR without forking
aread() {
  local __f="$AGENTS/$2/$3"
  if [ -f "$__f" ]; then IFS= read -r "$1" <"$__f" || true; else eval "$1=''"; fi
}
aget() { local __v; aread __v "$1" "$2"; printf '%s' "$__v"; }
aset() { # atomic write
  [ -d "$AGENTS/$1" ] || return 1
  printf '%s\n' "$3" >"$AGENTS/$1/.$2.$$" && mv -f "$AGENTS/$1/.$2.$$" "$AGENTS/$1/$2"
}
sread() { local __f="$STATE/$2"; if [ -f "$__f" ]; then IFS= read -r "$1" <"$__f" || true; else eval "$1=''"; fi; }
sset() { printf '%s\n' "$2" >"$STATE/.$1.$$" && mv -f "$STATE/.$1.$$" "$STATE/$1"; }
sclear() { # key... — forget global values
  local k
  for k in "$@"; do
    case $k in "" | */* | .*) continue ;; esac
    rm -f "${STATE:?}/$k"
  done
}

# Ids are digits only. Checking that here keeps a stray "../x" (from the command
# line or a hook's environment) from ever being joined onto $AGENTS.
valid_id() { case $1 in "" | *[!0-9]*) return 1 ;; esac; }
agent_exists() { valid_id "$1" && [ -d "$AGENTS/$1" ]; }
active_id() { local a; sread a active; agent_exists "$a" && printf '%s' "$a"; }

list_agents() {
  local d
  for d in "$AGENTS"/*/; do
    [ -d "$d" ] || continue
    d=${d%/}; d=${d##*/}
    valid_id "$d" && printf '%s\n' "$d"
  done
}

agent_create() { # → new id on stdout
  local n
  sread n seq
  n=$(( ${n:-0} + 1 ))
  sset seq "$n"
  n=$(printf '%03d' "$n")
  mkdir -p "$AGENTS/$n" && printf '%s' "$n"
}
agent_remove() { valid_id "$1" && rm -rf "${AGENTS:?}/$1"; }

# Start from nothing: called when a new tmux server is created or stopped.
state_reset() {
  [ -n "$STATE" ] && [ -n "$AGENTS" ] || return 1
  local id
  for id in $(list_agents); do agent_remove "$id"; done
  sclear active seq wide full
  [ -d "$STATE/lock" ] && { rm -f "${STATE:?}/lock/pid"; rmdir "$STATE/lock" 2>/dev/null; }
  mkdir -p "$AGENTS"
}

# aside VAR ID — the pane of the session's current right-pane tab
aside() {
  local __m
  aread __m "$2" side_mode
  aread "$1" "$2" "pane_$__m"
  # in full view the pane is in the popup and a placeholder holds its slot
  [ -f "$STATE/full" ] || return 0
  local __full # not __f: sread's own local would hide it
  sread __full full
  case $__full in "$2 ${!1} "*) eval "$1=\${__full##* }" ;; esac
}

# One lock for everything that moves panes or creates/removes sessions.
# The holder's pid is stored inside, so a lock is only broken when its holder is
# gone (or has been stuck for 30s), never just because someone waited a while.
LOCKED=0
lock() {
  local i=0 pid
  while ! mkdir "$STATE/lock" 2>/dev/null; do
    i=$((i + 1))
    if [ $((i % 10)) -eq 0 ]; then
      pid=""
      [ -f "$STATE/lock/pid" ] && IFS= read -r pid <"$STATE/lock/pid"
      if { [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; } || [ $i -ge 300 ]; then
        log "breaking stale lock (holder ${pid:-unknown})"
        rm -f "${STATE:?}/lock/pid"
        rmdir "$STATE/lock" 2>/dev/null
        i=0
        continue
      fi
    fi
    sleep 0.1
  done
  printf '%s\n' "$$" >"$STATE/lock/pid"
  LOCKED=1
}
unlock() {
  [ "$LOCKED" = 1 ] || return 0
  rm -f "${STATE:?}/lock/pid"
  rmdir "$STATE/lock" 2>/dev/null
  LOCKED=0
}
