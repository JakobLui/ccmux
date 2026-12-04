# ccmux: programs that run inside panes: the claude wrapper and the placeholders.
# shellcheck shell=bash

cmd_claude_pane() {
  local id=$1 dir args sid k rc att mode=first
  aread dir "$id" dir
  cd "$dir" || exit 1
  export CCMUX_AGENT_ID=$id CCMUX_SOCKET=$SOCK CCMUX_STATE_DIR=$STATE
  [ -f "$STATE/hooks.json" ] || write_hooks_file
  while :; do
    case $mode in
      first) aread args "$id" args; eval "set -- $args" ;;
      resume) aread sid "$id" session_id; if [ -n "$sid" ]; then set -- --resume "$sid"; else set -- --continue; fi ;;
      new) set -- ;;
    esac
    # A background session (ccmux new --attach): open it with `claude attach`,
    # first and on resume, for as long as it is still running in the background.
    att=""
    if [ $mode != new ]; then
      aread att "$id" attach
      if [ -n "$att" ] && [ $mode = resume ]; then
        aread sid "$id" session_id
        history_running >"$STATE/.history_running.$$" 2>/dev/null &&
          mv -f "$STATE/.history_running.$$" "$STATE/history_running"
        if ! history_kind "$sid" 1 || [ "$H_KIND" != background ]; then
          att=""; aset "$id" attach ""; set -- --resume "$sid" # it has ended: resume it
        fi
      fi
    fi
    if [ -n "$att" ]; then
      set_status "$id" idle # its own hooks report from here on, if it has ccmux's
      # shellcheck disable=SC2086 # CCMUX_CLAUDE_CMD is intentionally word-split
      $CCMUX_CLAUDE_CMD attach "$att"
    else
      set_status "$id" starting
      # shellcheck disable=SC2086
      $CCMUX_CLAUDE_CMD --settings "$STATE/hooks.json" "$@"
    fi
    rc=$?
    set_status "$id" exited
    while :; do
      printf '\n%s claude exited (code %s) %s\n\n' "$D" "$rc" "$R"
      printf '   %sr%s  resume this conversation\n' "$B" "$R"
      printf '   %sn%s  start a new conversation\n' "$B" "$R"
      printf '   %ss%s  open a shell here\n' "$B" "$R"
      printf '   %sx%s  close this session\n\n' "$B" "$R"
      IFS= read -rsn1 k || exit 0 # no terminal left: the pane is gone
      case $k in
        r) mode=resume; break ;;
        n) mode=new; break ;;
        s) "${SHELL:-/bin/bash}"; continue ;;
        x) t run-shell -b "$SELFQ kill $id"; sleep 5; exit 0 ;; # detached: this pane dies
      esac
    done
    clear
  done
}

center_msg() { # lines...
  local rows cols sz i=0 line pad top
  sz=$(stty size 2>/dev/null) || sz="24 80"
  rows=${sz% *}; cols=${sz#* }
  top=$(( (rows - $#) / 2 )); [ $top -lt 0 ] && top=0
  printf '%s[2J%s[H' "$E" "$E"
  while [ $i -lt $top ]; do echo; i=$((i + 1)); done
  for line in "$@"; do
    local plain
    plain=$(printf '%s' "$line" | LC_ALL=C sed "s/${E}\[[0-9;]*m//g")
    pad=$(( (cols - ${#plain}) / 2 )); [ $pad -lt 0 ] && pad=0
    printf '%*s%s\n' "$pad" '' "$line"
  done
}

cmd_placeholder() {
  printf '%s[?25l' "$E"
  if [ "$1" = blank ]; then
    draw() { printf '%s[2J' "$E"; }
  elif [ "$1" = full ]; then
    draw() { center_msg "${D}shown in full view${R}" "" "${D}Alt-z or prefix F to bring it back${R}"; }
  elif [ "$1" = mid ]; then
    draw() { center_msg "${C_ACC}${B}ccmux${R}" "" "${D}no session selected${R}" "" \
      "click ${B}+ new session${R} in the sidebar" "or press ${B}prefix n${R}"; }
  else
    draw() { center_msg "${D}files  git  diff  shell${R}" "${D}for the active session${R}"; }
  fi
  trap draw WINCH
  draw
  while :; do sleep 60 & wait $!; done
}
