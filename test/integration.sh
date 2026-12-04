#!/usr/bin/env bash
# Integration tests: a real tmux server on a private socket, with test/fake-claude
# standing in for claude. Checks what the code is most likely to get wrong: which
# pane is in which window after new / switch / side / kill.
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib.sh"

for dep in tmux jq git; do
  command -v "$dep" >/dev/null 2>&1 || { echo "integration tests need $dep"; exit 1; }
done

TMP=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/ccmux-int.XXXXXX")" && pwd -P)
export HOME=$TMP/home
export CCMUX_SOCKET="ccmux-test-$$" CCMUX_STATE_DIR="$TMP/state"
export CCMUX_CLAUDE_CMD="$HERE/fake-claude" CCMUX_USER_TMUX_CONF=0 CCMUX_NOTIFY=0
export CCMUX_DEFAULT_MODE=shell SHELL=/bin/sh FAKE_AGENTS="$TMP/agents.json"
OUTER="ccmux-test-outer-$$"
CCMUX=$HERE/../bin/ccmux
ST=$CCMUX_STATE_DIR

cleanup() {
  tmux -L "$CCMUX_SOCKET" kill-server 2>/dev/null
  tmux -L "$OUTER" kill-server 2>/dev/null
  local sockdir
  sockdir=${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)
  rm -f "$sockdir/ccmux-test-$$" "$sockdir/ccmux-test-outer-$$"
  [ -n "$TMP" ] && [ -d "$TMP" ] && rm -r "$TMP"
}
trap cleanup EXIT

mkdir -p "$HOME" "$TMP/proj1" "$TMP/proj2" "$TMP/it's here" "$TMP/bin"
# a stand-in for yazi's ya: records what full view sends to the files tab's yazi.
# No real file browser runs: the files tab only says there is none.
printf '#!/bin/sh\necho "$*" >>"%s/ya.log"\n' "$TMP" >"$TMP/bin/ya"; chmod +x "$TMP/bin/ya"
export PATH="$TMP/bin:$PATH" CCMUX_FILES=none
export CCMUX_DEBUG=1 # $ST/debug.log, shown when a timing check fails
debug_dump() {
  echo "    --- debug: lock: $(ls -A "$ST/lock" 2>/dev/null | tr '\n' ' ')pid=$(cat "$ST/lock/pid" 2>/dev/null) full=$(gl full)"
  echo "    sidebar pane: $(tm display-message -p -t "$(gl bar)" '#{pane_id} dead=#{pane_dead} #{pane_current_command}' 2>/dev/null)"
  echo "    clients: $(tm list-clients -F '#{session_name}' 2>/dev/null | tr '\n' ' ')"
  echo "    test ccmux processes: $(ps -eo pid,args 2>/dev/null | grep -F "$CCMUX " | grep -v -F 'sh -c' | sed 's/^ *//; s|[^ ]*/bin/ccmux|ccmux|' | cut -c1-60 | tr '\n' ';')"
  grep -v ' ev=' "$ST/debug.log" 2>/dev/null | tail -n 15 | sed 's/^/    /'
  echo "    last sidebar events: $(grep "$(gl bar) ev=" "$ST/debug.log" 2>/dev/null | tail -n 5 | sed 's/.* ev=\([a-z]*\).*/\1/' | tr '\n' ' ')"
}
( cd "$TMP/proj1" && git init -q && echo hello >a.txt && git add . &&
  git -c user.email=a@b -c user.name=a commit -qm init && echo changed >>a.txt )

tm() { tmux -L "$CCMUX_SOCKET" "$@"; }
ag() { cat "$ST/agents/$1/$2" 2>/dev/null; }      # session field
gl() { cat "$ST/$1" 2>/dev/null; }                # global field
win_of() { tm display-message -p -t "$1" '#{window_id}' 2>/dev/null; }
in_main() { [ -n "$1" ] && [ "$(win_of "$1")" = "$(gl main_win)" ]; }
in_own() { [ -n "$2" ] && [ "$(win_of "$2")" = "$(ag "$1" win)" ]; } # id pane
alive() { [ -n "$1" ] && [ "$(tm display-message -p -t "$1" '#{pane_id}' 2>/dev/null)" = "$1" ]; }
wait_for() { # seconds command...
  local n=$(($1 * 10)); shift
  while [ $n -gt 0 ]; do "$@" && return 0; sleep 0.1; n=$((n - 1)); done
  return 1
}
status_is() { [ "$(ag "$1" status)" = "$2" ]; }
say() { tm send-keys -t "$(ag "$1" claude_pane)" "$2" Enter; } # type a fake-claude command

section "new"
"$CCMUX" new "$TMP/proj1" -n one
is "first session id" "$(gl active)" 001
is "name" "$(ag 001 name)" one
is "dir" "$(ag 001 dir)" "$TMP/proj1"
check "claude pane is in the main window" in_main "$(ag 001 claude_pane)"
check "right pane is in the main window" in_main "$(ag 001 pane_shell)"
check "placeholders moved to the session's window" in_own 001 "$(gl ph_mid)"
check "both placeholders" in_own 001 "$(gl ph_side)"
check_not "no duplicate side_pane key" test -e "$ST/agents/001/side_pane"
check "ls lists it as active" eval '"$CCMUX" ls | grep -q "^\* 001  *one "'

section "hooks through fake-claude"
check "SessionStart → idle" wait_for 5 status_is 001 idle
check "session id recorded" test -n "$(ag 001 session_id)"
say 001 run
check "prompt → running" wait_for 5 status_is 001 running
say 001 perm
check "permission prompt → waiting" wait_for 5 status_is 001 waiting
is "waiting message names the tool" "$(ag 001 status_msg)" Bash
say 001 post
check "tool done → running" wait_for 5 status_is 001 running

section "second session and switching"
"$CCMUX" new "$TMP/proj2" -n two
is "second session is active" "$(gl active)" 002
check "its claude pane is shown" in_main "$(ag 002 claude_pane)"
check "its right pane is shown" in_main "$(ag 002 pane_shell)"
check "first session's claude pane went home" in_own 001 "$(ag 001 claude_pane)"
check "first session's right pane went home" in_own 001 "$(ag 001 pane_shell)"
check "placeholders are with the active session" in_own 002 "$(gl ph_mid)"
say 001 stop
check "Stop in the background → done" wait_for 5 status_is 001 done
"$CCMUX" switch 001
is "switch" "$(gl active)" 001
check "shown again" in_main "$(ag 001 claude_pane)"
check "other one hidden" in_own 002 "$(ag 002 claude_pane)"
is "done is cleared by looking at it" "$(ag 001 status)" idle
"$CCMUX" next; is "next" "$(gl active)" 002
"$CCMUX" next; is "next wraps" "$(gl active)" 001
"$CCMUX" prev; is "prev wraps" "$(gl active)" 002
"$CCMUX" nth 1; is "nth" "$(gl active)" 001
"$CCMUX" switch 999 2>/dev/null
is "switching to a missing session changes nothing" "$(gl active)" 001
main_panes=$(tm list-panes -t "$(gl main_win)" | wc -l | tr -d ' ')
is "main window has sidebar, claude, tab bar, right pane" "$main_panes" 4

section "right-pane tabs"
"$CCMUX" side diff
is "mode" "$(ag 001 side_mode)" diff
check "diff pane is shown" in_main "$(ag 001 pane_diff)"
check_not "shell pane is hidden" in_main "$(ag 001 pane_shell)"
check "shell pane kept alive" alive "$(ag 001 pane_shell)"
"$CCMUX" side next
is "next tab wraps to the last mode's neighbour" "$(ag 001 side_mode)" shell
check "shell pane is back" in_main "$(ag 001 pane_shell)"
check_not "diff pane is hidden" in_main "$(ag 001 pane_diff)"
"$CCMUX" side prev
is "prev tab" "$(ag 001 side_mode)" diff
"$CCMUX" side bogus 2>/dev/null
is "unknown mode changes nothing" "$(ag 001 side_mode)" diff
"$CCMUX" side git 002
is "tab of a background session" "$(ag 002 side_mode)" git
check_not "does not appear in the main window" in_main "$(ag 002 pane_git)"
"$CCMUX" switch 002
check "background session shows the tab it was given" in_main "$(ag 002 pane_git)"
check "previous session's diff pane went home with it" in_own 001 "$(ag 001 pane_diff)"
"$CCMUX" switch 001
main_panes=$(tm list-panes -t "$(gl main_win)" | wc -l | tr -d ' ')
is "main window still has 4 panes" "$main_panes" 4

section "the main window is never pinned to a fixed size"
main_free() { [ -z "$(tm show-options -wv -t "$(gl main_win)" window-size 2>/dev/null)" ]; }
check "after switching sessions and tabs" main_free
# tab switches racing with relayouts (focus and resize hooks fire these)
( i=0; while [ $i -lt 12 ]; do "$CCMUX" _relayout; i=$((i + 1)); done ) & RL=$!
i=0; while [ $i -lt 8 ]; do "$CCMUX" side next; i=$((i + 1)); done
wait $RL
check "after tab switches racing with relayouts" main_free
is "tab state still matches what is shown" "$(win_of "$(ag 001 "pane_$(ag 001 side_mode)")")" "$(gl main_win)"
tm resize-window -t "$(gl main_win)" -x 120 -y 40   # what a stray fit would do
check_not "(pinned for the test)" main_free
"$CCMUX" _relayout
check "a relayout unpins it again" main_free
is "hidden session window fits the visible slots" "$(tm display-message -p -t "$(ag 002 win)" '#{window_height}')" "$(tm display-message -p -t "$(gl main_win)" '#{window_height}')"

section "focus"
"$CCMUX" focus right
is "focus right" "$(tm display-message -p -t "$(gl main_win)" '#{pane_id}')" "$(ag 001 pane_diff)"
"$CCMUX" focus left-of
is "focus left-of" "$(tm display-message -p -t "$(gl main_win)" '#{pane_id}')" "$(ag 001 claude_pane)"
"$CCMUX" focus sidebar
is "focus sidebar" "$(tm display-message -p -t "$(gl main_win)" '#{pane_id}')" "$(gl bar)"

section "rename and bad input"
"$CCMUX" rename 001 "it's \"one\""
is "rename keeps quotes" "$(ag 001 name)" "it's \"one\""
"$CCMUX" new -n >/dev/null 2>&1 & W=$!
( sleep 5; kill $W 2>/dev/null ) & K=$!
wait $W; RC=$?; kill $K 2>/dev/null; wait $K 2>/dev/null
is "new -n without a name fails at once" "$RC" 1
mkdir -p "$ST/victim"
"$CCMUX" kill ../victim 2>/dev/null
check "kill with a path as id removes nothing" test -d "$ST/victim"
is "and no session was lost" "$("$CCMUX" ls | wc -l | tr -d ' ')" 2

section "prompts (typed into a real client)"
tmux -L "$OUTER" -f /dev/null new-session -d -x 200 -y 50 "TMUX= tmux -L $CCMUX_SOCKET attach"
client_up() { [ -n "$(tm list-clients 2>/dev/null)" ]; }
if wait_for 5 client_up; then
  type_keys() { tmux -L "$OUTER" send-keys "$@"; sleep 0.3; }
  "$CCMUX" _prompt-new & sleep 0.5 # blocks until answered (tmux >= 3.3)
  type_keys C-u
  type_keys -l "$TMP/it's here"
  type_keys Enter
  type_keys -l "a\"b; touch $TMP/pwned; \$(touch $TMP/pwned)"
  type_keys Enter
  has3() { [ -d "$ST/agents/003" ] && [ -n "$(ag 003 claude_pane)" ]; }
  check "prompt created a session" wait_for 5 has3
  is "directory with a quote" "$(ag 003 dir)" "$TMP/it's here"
  is "name is kept as typed" "$(ag 003 name)" "a\"b; touch $TMP/pwned; \$(touch $TMP/pwned)"
  check_not "nothing typed was run" test -e "$TMP/pwned"
  "$CCMUX" _prompt-rename 003 & sleep 0.5
  type_keys C-u
  type_keys -l "x'y \$HOME"
  type_keys Enter
  renamed() { [ "$(ag 003 name)" = "x'y \$HOME" ]; }
  check "rename prompt keeps the text as typed" wait_for 5 renamed
  "$CCMUX" kill 003
else
  no "could not attach a client for the prompt tests"
fi

section "full view: the live tab in a popup"
if client_up; then
  "$CCMUX" switch 001
  fm=$(ag 001 side_mode); fp=$(ag 001 "pane_$fm")
  nclients() { tm list-clients 2>/dev/null | wc -l | tr -d ' '; }
  full_on() { [ -n "$(gl full)" ] && [ "$(nclients)" -ge 2 ]; }
  full_off() { [ -z "$(gl full)" ] && [ "$(nclients)" = 1 ]; }
  "$CCMUX" full & FULL=$!
  check "a popup with a client of its own shows it" wait_for 5 full_on
  is "the tab's pane is in the full-view session" "$(tm display-message -p -t "$fp" '#{session_name}')" ccmux-full
  is "which has no status bar of its own" "$(tm show -v -t =ccmux-full: status)" off
  fph=$(gl full | cut -d' ' -f3)
  check "a placeholder holds its place in the right slot" in_main "$fph"
  popup_wide() { [ "$(tm display-message -p -t "$fp" '#{pane_width}')" -gt "$(tm display-message -p -t "$fph" '#{pane_width}')" ]; }
  # the popup's client attaching runs a relayout (client-attached hook): let it
  sleep 1
  check "the popup is wider than the right slot" popup_wide
  is "and as wide as the popup's client" "$(tm display-message -p -t "$fp" '#{pane_width}')" "$(tm list-clients -F '#{session_name} #{client_width}' | sed -n 's/^ccmux-full //p')"
  "$CCMUX" focus right
  is "focus right finds the placeholder" "$(tm display-message -p -t "$(gl main_win)" '#{pane_id}')" "$fph"
  "$CCMUX" _relayout
  is "a relayout leaves it in the popup" "$(tm display-message -p -t "$fp" '#{session_name}')" ccmux-full
  check "at the popup's width" popup_wide
  check_not "with its window not pinned to a size" eval "[ -n \"\$(tm show-options -wv -t \"\$(win_of $fp)\" window-size 2>/dev/null | grep -v latest)\" ]"
  check "and doesn't pin the main window" main_free
  "$CCMUX" full
  check "full again closes the popup" wait_for 5 full_off
  wait $FULL
  check "the pane is back in the right slot" in_main "$fp"
  is "same tab as before" "$(ag 001 side_mode)" "$fm"
  check_not "the full-view session is gone" eval "tm has-session -t =ccmux-full 2>/dev/null"
  check_not "and so is its placeholder" alive "$fph"
  "$CCMUX" full & FULL=$!
  wait_for 5 full_on
  "$CCMUX" switch 002
  check "switching session ends it" wait_for 5 full_off
  wait $FULL
  check "the tab went home with its session" in_own 001 "$fp"
  check "the other session's tab is shown" in_main "$(ag 002 "pane_$(ag 002 side_mode)")"
  "$CCMUX" switch 001
  check "and comes back with it" in_main "$fp"
  "$CCMUX" full & FULL=$!
  wait_for 5 full_on
  tmux -L "$OUTER" send-keys M-z
  check "Alt-z inside the popup closes it" wait_for 5 full_off
  wait $FULL
  check "the pane is back" in_main "$fp"
  # the files tab's yazi gets the full-view ratio, and its own back afterwards
  "$CCMUX" side files
  printf '4242\n' >"$ST/agents/001/yazi_id"
  "$CCMUX" full & FULL=$!
  wait_for 5 full_on
  ya_said() { grep -qx "$1" "$TMP/ya.log" 2>/dev/null; }
  check "yazi is told the full-view ratio" wait_for 5 ya_said "emit-to 4242 plugin ccmux 2 2 5"
  "$CCMUX" full
  check "and to reset it" wait_for 5 ya_said "emit-to 4242 plugin ccmux reset"
  wait $FULL
  "$CCMUX" side diff
  : >"$TMP/ya.log"
  "$CCMUX" full & FULL=$!
  wait_for 5 full_on
  "$CCMUX" full; wait $FULL
  sleep 0.5
  check_not "another tab sends yazi nothing" test -s "$TMP/ya.log"
else
  no "no client for the full view tests"
fi

section "a placeholder that was killed is replaced"
old_ph=$(gl ph_side)
tm kill-pane -t "$old_ph"
"$CCMUX" switch 002
check "new placeholder" alive "$(gl ph_side)"
check_not "not the dead one" test "$(gl ph_side)" = "$old_ph"
check "session is shown" in_main "$(ag 002 claude_pane)"
check "its right pane too" in_main "$(ag 002 pane_git)"
"$CCMUX" switch 001
check "and switching back works" in_main "$(ag 001 claude_pane)"

section "kill"
cp1=$(ag 001 claude_pane); sh1=$(ag 001 pane_shell); df1=$(ag 001 pane_diff)
"$CCMUX" switch 001
"$CCMUX" kill 001
check_not "session state removed" test -d "$ST/agents/001"
check_not "claude pane gone" alive "$cp1"
check_not "shell pane gone" alive "$sh1"
check_not "diff pane gone" alive "$df1"
is "another session takes over" "$(gl active)" 002
check "and is shown" in_main "$(ag 002 claude_pane)"
"$CCMUX" kill
check_not "kill without id closes the active session" test -d "$ST/agents/002"
is "no active session" "$(gl active)" ""
check "placeholders are back in the main window" in_main "$(gl ph_mid)"
check "both of them" in_main "$(gl ph_side)"

section "a session whose claude pane dies is forgotten"
"$CCMUX" new "$TMP/proj1" -n three
id=$(gl active)
tm kill-pane -t "$(ag "$id" claude_pane)"
gone() { [ ! -d "$ST/agents/$id" ]; }
check "pruned by the sidebar" wait_for 12 gone
gone || debug_dump

section "resume a past conversation"
mkdir -p "$HOME/.claude/projects/-proj2"
printf '%s\n' '{"parentUuid":null,"type":"user","message":{"role":"user","content":"hello"},"cwd":"'"$TMP/proj2"'","sessionId":"old-conv"}' \
  '{"type":"ai-title","aiTitle":"Old work","sessionId":"old-conv"}' >"$HOME/.claude/projects/-proj2/old-conv.jsonl"
touch -t 202001010000 "$HOME/.claude/projects/-proj2/old-conv.jsonl"
check "ccmux history lists it" eval '"$CCMUX" history | grep -q "^old-conv .*Old work$"'
"$CCMUX" resume old-conv
rid=$(gl active)
is "it opens as a session named after it, in its directory" "$(ag "$rid" name)|$(ag "$rid" dir)" "Old work|$TMP/proj2"
is "with its conversation id" "$(ag "$rid" session_id)" old-conv
resumed() { tm capture-pane -p -t "$(ag "$rid" claude_pane)" | grep -q 'arg: old-conv'; }
check "claude was started with --resume <id>" wait_for 5 resumed
"$CCMUX" new "$TMP/proj1" -n other
"$CCMUX" resume old-conv
is "resuming it again shows the open session" "$(gl active)" "$rid"
is "instead of opening a second one" "$(ls "$ST/agents" | wc -l | tr -d ' ')" 2

section "a conversation that may still be running elsewhere"
printf '%s\n' '{"parentUuid":null,"type":"user","message":{"role":"user","content":"hi"},"cwd":"'"$TMP/proj1"'","sessionId":"busy-conv"}' \
  '{"type":"ai-title","aiTitle":"Busy","sessionId":"busy-conv"}' >"$HOME/.claude/projects/-proj2/busy-conv.jsonl"
check "ccmux history marks it active" eval '"$CCMUX" history | grep -q "^busy-conv  *active "'
"$CCMUX" resume busy-conv </dev/null >/dev/null 2>&1
is "resume without a terminal to ask on leaves it alone" "$(ls "$ST/agents" | wc -l | tr -d ' ')" 2
"$CCMUX" resume -f busy-conv
is "resume -f opens it" "$(ag "$(gl active)" session_id)" busy-conv

section "a background session is attached to, not resumed"
printf '%s\n' '{"parentUuid":null,"type":"user","message":{"role":"user","content":"hi"},"cwd":"'"$TMP/proj1"'","sessionId":"bg-conv"}' \
  '{"type":"ai-title","aiTitle":"In the background","sessionId":"bg-conv"}' >"$HOME/.claude/projects/-proj2/bg-conv.jsonl"
touch -t 202001010000 "$HOME/.claude/projects/-proj2/bg-conv.jsonl"
printf '%s\n' '[{"id":"bgshort","kind":"background","sessionId":"bg-conv","status":"idle"}]' >"$FAKE_AGENTS"
check "ccmux history marks it background" eval '"$CCMUX" history | grep -q "^bg-conv  *background "'
"$CCMUX" resume bg-conv </dev/null
bid=$(gl active)
is "it opens as a session, no questions asked" "$(ag "$bid" name)|$(ag "$bid" session_id)" "In the background|bg-conv"
attached() { tm capture-pane -p -t "$(ag "$bid" claude_pane)" | grep -q 'attached: bgshort'; }
check "with claude attach <id>" wait_for 5 attached
: >"$FAKE_AGENTS" # it ends in the background
say "$bid" quit
menu() { tm capture-pane -p -t "$(ag "$bid" claude_pane)" | grep -q 'resume this conversation'; }
check "leaving it shows the menu" wait_for 5 menu
tm send-keys -t "$(ag "$bid" claude_pane)" r
resumed_bg() { tm capture-pane -p -t "$(ag "$bid" claude_pane)" | grep -q 'arg: bg-conv'; }
check "once it has ended, r resumes it instead" wait_for 5 resumed_bg

section "stop"
"$CCMUX" stop -f
check_not "server is gone" eval 'tm has-session 2>/dev/null'
is "no sessions left on disk" "$(ls "$ST/agents" 2>/dev/null | wc -l | tr -d ' ')" 0
check_not "no lock left behind" test -d "$ST/lock"
# A pane program whose terminal is gone must exit, not loop on a failing read.
SELF_PATH=$(cd "$HERE/../bin" && pwd -P)/ccmux
leftover() { ps -eo args | grep -F "$SELF_PATH _" | grep -v grep >/dev/null; }
noleft() { ! leftover; }
check "no pane program outlives the server" wait_for 5 noleft

finish
