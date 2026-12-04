# ccmux: user-facing entry points: start, stop, doctor, usage.
# shellcheck shell=bash

cmd_start() {
  has tmux || die "tmux is not installed. macOS: brew install tmux"
  has "${CCMUX_CLAUDE_CMD%% *}" || die "'${CCMUX_CLAUDE_CMD%% *}' not found (install Claude Code first)"
  local fresh=0
  if ! server_running; then init_server; fresh=1; fi
  if [ $fresh = 1 ] || [ $# -gt 0 ]; then cmd_new "$@" || true; fi
  case ${TMUX:-} in
    */"$SOCK",*) return 0 ;; # already inside ccmux
  esac
  [ -n "${TMUX:-}" ] && printf 'ccmux: nesting inside your current tmux session\n' >&2
  TMUX='' exec tmux -L "$SOCK" attach -t "=$SESSION"
}

cmd_stop() {
  server_running || { echo "ccmux is not running"; return 0; }
  if [ "$1" != -f ] && [ -t 0 ]; then
    printf 'kill all ccmux sessions (%s)? [y/N] ' "$(list_agents | wc -l | tr -d ' ')"
    read -r ans; case $ans in y | Y | yes) ;; *) return 0 ;; esac
  fi
  t kill-server
  state_reset
}

cmd_doctor() {
  local c
  printf 'ccmux %s\n  script: %s\n  state:  %s\n  config: %s %s\n\n' "$CCMUX_VERSION" "$SELF" "$STATE" "$CONFIG_FILE" "$([ -f "$CONFIG_FILE" ] && echo '' || echo '(none)')"
  for c in tmux "${CCMUX_CLAUDE_CMD%% *}" yazi ranger fd fzf rg lazygit delta git less; do
    [ "$c" = fd ] && ! has fd && has fdfind && c=fdfind
    if has "$c"; then printf '  ✓ %-8s %s\n' "$c" "$(command -v "$c")"
    else
      case $c in tmux | claude) printf '  ✗ %-8s MISSING (required)\n' "$c" ;; *) printf '  - %-8s not installed (optional)\n' "$c" ;; esac
    fi
  done
  has tmux && { tmux_version_ok && printf '\n  %s ok\n' "$(tmux -V)" || printf '\n  %s is too old, need >= 3.2\n' "$(tmux -V)"; }
}

usage() {
  cat <<EOF
ccmux $CCMUX_VERSION — tmux multiplexer for Claude Code sessions

usage:
  ccmux [dir] [-n name] [-- claude args]   start / attach (new session if dir given)
  ccmux new [dir] [-n name] [-r id] [-- args]  add a session (-r: resume conversation id)
  ccmux history                            past conversations, newest first
  ccmux resume [-f] <id>                   continue one as a session in its directory
                                           (-f: even if it may be running elsewhere)
  ccmux ls                                 list sessions
  ccmux switch <id> | next | prev | nth N  switch the active session
  ccmux side files|git|diff|shell|next|prev [id]   change the right pane tab
  ccmux full                               right pane tab in a large popup (again: back)
  ccmux rename <id> <name>                 rename a session
  ccmux kill [id]                          close a session (default: active)
  ccmux stop [-f]                          kill everything
  ccmux doctor                             check dependencies

keys (after the tmux prefix, default C-b):
  j / k   next / prev session        1-9   jump to session N
  n       new session                X     kill session      R  rename
  f g v t right pane: files / lazygit / diff / shell
  s c e   focus sidebar / claude / right pane      z  zoom pane
  F       right pane tab in full view (a large popup); F again brings it back
  Tab     cycle focus (Shift-Tab back)     h / l  focus left / right

without the prefix (CCMUX_ALT_KEYS=1):
  Alt-j / Alt-k   next / prev session      Alt-1..9  jump to session N
  Alt-h / Alt-l   focus left / right       Alt-n     new session
  Alt-. / Alt-,   next / prev tab in the right pane
  Alt-z           right pane tab in full view / back
  Alt-arrows      same as Alt-k/j/h/l (CCMUX_ARROW_KEYS=0 gives them back to claude)
  (macOS: let Option send Alt — iTerm2: Profiles > Keys > Option = Esc+,
   Terminal.app: "Use Option as Meta key", Ghostty: macos-option-as-alt = true)
  d       detach (run 'ccmux' to come back)
In the sidebar: click a session to open it, ✕ to close it, or use
j/k/⏎ n x r f g v t 1-9. Under "history", click a past conversation (or ⏎)
to continue it, ≡ (or p) to read it. Click the tabs above the right pane to change it.

config: $CONFIG_FILE (see ccmux.conf.example)
EOF
}
