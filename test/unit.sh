#!/usr/bin/env bash
# Unit tests: no tmux. Sources ccmux and calls functions against a temp state dir.
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib.sh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/ccmux-unit.XXXXXX")
trap '[ -n "$TMP" ] && [ -d "$TMP" ] && rm -r "$TMP"' EXIT
export CCMUX_STATE_DIR="$TMP/state" CCMUX_SOCKET="ccmux-unit-$$" CCMUX_NOTIFY=0

# shellcheck disable=SC1091
. "$HERE/../bin/ccmux"
ccmux_init
mkdir -p "$AGENTS"

# tmux stand-ins: record what would have been sent
TMUX_LOG=$TMP/tmux.log
t() { printf '%s\n' "$*" >>"$TMUX_LOG"; return 0; }
client_focused() { return "${FOCUSED:-1}"; }

section "json_get"
J='{"session_id":"TOP","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"session_id":"NESTED","command":"echo \"tool_name\":\"x\""},"n":3}'
is "top-level value wins over a nested one" "$(json_get session_id "$J")" TOP
is "plain key" "$(json_get tool_name "$J")" Bash
is "missing key gives nothing" "$(json_get nope "$J")" ""
is "non-string value gives nothing" "$(json_get n "$J")" ""
is "spaces around the colon" "$(json_get a '{"a" : "b"}')" b
is "empty string value" "$(json_get a '{"a":"","b":"c"}')" ""
is "key text inside a string is not a key" "$(json_get message '{"prompt":"say \"message\":\"no\"","message":"yes"}')" yes

section "ids and state"
check "digits are a valid id" valid_id 001
check_not "empty id" valid_id ""
check_not "path as id" valid_id ../x
check_not "dot as id" valid_id .
A=$(agent_create); B2=$(agent_create)
is "first id" "$A" 001
is "second id" "$B2" 002
check "created session exists" agent_exists "$A"
mkdir -p "$TMP/state/victim"
check_not "a path that exists is not a session" agent_exists ../victim
agent_remove ../victim
check "agent_remove ignores a path" test -d "$TMP/state/victim"
aset "$A" name "it's \"x\" \$y"
is "values round-trip unchanged" "$(aget "$A" name)" "it's \"x\" \$y"
check_not "aset on a missing session fails" aset 999 name x
is "list_agents" "$(list_agents | tr '\n' ' ')" "001 002 "
sset active "$A"
is "active_id" "$(active_id)" 001
sset active 999
is "active_id ignores a session that is gone" "$(active_id)" ""
aset "$A" side_mode diff; aset "$A" pane_diff %7; aset "$A" pane_files %3
aside P "$A"
is "aside follows side_mode" "$P" %7

section "lock"
lock; check "lock is held" test -d "$STATE/lock"
is "lock records its holder" "$(cat "$STATE/lock/pid")" "$$"
unlock; check_not "unlock releases" test -d "$STATE/lock"
mkdir "$STATE/lock"; ( : ) & wait $!; echo $! >"$STATE/lock/pid"
S=$SECONDS; lock; unlock
check "a dead holder's lock is taken over" test $((SECONDS - S)) -le 4
mkdir "$STATE/lock"; echo $$ >"$STATE/lock/pid"
( lock; echo got >"$TMP/second"; unlock ) & W=$!
sleep 2
check_not "a live holder's lock is respected" test -f "$TMP/second"
rm "$STATE/lock/pid"; rmdir "$STATE/lock"; wait $W
check "the waiter gets it once released" test -f "$TMP/second"

section "modes"
check "is_mode files" is_mode files
check_not "is_mode rejects unknown" is_mode nope
check_not "is_mode rejects empty" is_mode ""
check_not "is_mode rejects a list" is_mode "files git"
for m in $MODES; do
  check "mode_run_$m is defined" eval "declare -F mode_run_$m >/dev/null"
  k=$(mode_key "$m"); mode_for_key "$k"
  is "key $k maps back to $m" "$MODE_REPLY" "$m"
done
check_not "mode_for_key rejects other keys" mode_for_key Z
aset "$A" side_mode files
is "side_cycle next" "$(side_cycle "$A" next)" git
is "side_cycle prev wraps" "$(side_cycle "$A" prev)" shell
aset "$A" side_mode shell
is "side_cycle next wraps" "$(side_cycle "$A" next)" files

section "new: argument parsing"
parse_new_args /x -n nm -- --resume "a b"
is "dir" "$P_DIR" /x
is "name" "$P_NAME" nm
eval "set -- $P_ARGS"
is "claude args survive quoting" "$1|$2" "--resume|a b"
( parse_new_args -n ) 2>/dev/null & W=$!
( sleep 3; kill $W 2>/dev/null ) & K=$!
wait $W; RC=$?; kill $K 2>/dev/null; wait $K 2>/dev/null
is "-n without a name is an error, not a hang" "$RC" 1
check_not "unknown option is an error" eval '( parse_new_args --bogus ) 2>/dev/null'

section "small helpers"
is "fmt_age seconds" "$(fmt_age 59)" 59s
is "fmt_age minutes" "$(fmt_age 60)" 1m
is "fmt_age hours" "$(fmt_age 7200)" 2h
is "fmt_age days" "$(fmt_age 172800)" 2d
is "short_path home" "$(short_path "$HOME")" "~"
is "short_path under home" "$(short_path "$HOME/a b")" "~/a b"
is "short_path elsewhere" "$(short_path /etc)" /etc
is "json_str escapes" "$(json_str 'a"b\c')" '"a\"b\\c"'

section "hooks → status"
hook() { printf '%s' "$2" | cmd_hook "$1"; } # event json
aset "$A" claude_pane %5; aset "$A" status starting; aset "$A" name one
aset "$B2" claude_pane %6; aset "$B2" status starting; aset "$B2" name two
sset active "$A"
export CCMUX_AGENT_ID=$A TMUX_PANE=%5
hook SessionStart '{"session_id":"s-one","hook_event_name":"SessionStart"}'
is "SessionStart → idle" "$(aget "$A" status)" idle
is "session id is recorded" "$(aget "$A" session_id)" s-one
hook UserPromptSubmit '{"session_id":"s-one","prompt":"hi"}'
is "prompt → running" "$(aget "$A" status)" running
hook PreToolUse '{"session_id":"s-one","tool_name":"AskUserQuestion"}'
is "question → waiting" "$(aget "$A" status)|$(aget "$A" status_msg)" "waiting|question"
hook PostToolUse '{"session_id":"s-one","tool_name":"AskUserQuestion"}'
is "tool finished → running" "$(aget "$A" status)" running
hook Notification '{"session_id":"s-one","message":"Claude needs your permission to use Bash","notification_type":"permission_prompt"}'
is "permission prompt → waiting, names the tool" "$(aget "$A" status)|$(aget "$A" status_msg)" "waiting|Bash"
hook Notification '{"session_id":"s-one","message":"Claude is waiting for your input","notification_type":"idle_prompt"}'
is "idle prompt is ignored" "$(aget "$A" status)" waiting
FOCUSED=0 hook Stop '{"session_id":"s-one"}'
is "Stop while watching → idle" "$(aget "$A" status)" idle
aset "$A" status running
FOCUSED=1 hook Stop '{"session_id":"s-one"}'
is "Stop while away → done" "$(aget "$A" status)" done
status_seen "$A"
is "looking at a done session → idle" "$(aget "$A" status)" idle

# attribution: the environment says session one, the session id says otherwise
aset "$B2" session_id s-two
hook UserPromptSubmit '{"session_id":"s-two","prompt":"x"}'
is "a recorded session id beats the environment" "$(aget "$B2" status)|$(aget "$A" status)" "running|idle"
TMUX_PANE="" hook UserPromptSubmit '{"session_id":"s-stranger","prompt":"x"}'
is "unknown session id outside the session's pane is ignored" "$(aget "$A" status)" idle
printf '%s\n' '{"type":"derived-from","id":"s-one"}' >"$TMP/transcript"
TMUX_PANE="" hook UserPromptSubmit '{"session_id":"s-fork","transcript_path":"'"$TMP/transcript"'","prompt":"x"}'
is "a conversation forked from ours follows its parent" "$(aget "$A" status)|$(aget "$A" session_id)" "running|s-fork"
CCMUX_AGENT_ID=../victim hook Stop '{"session_id":"nobody"}'
check "a bogus session in the environment is ignored" test -d "$TMP/state/victim"

section "generated files"
write_tmux_conf
CONF=$STATE/tmux.conf
check "prefix key binding" grep -q '^bind j run-shell -b ".*ccmux next"$' "$CONF"
check "alt key binding" grep -q '^bind -n M-j run-shell -b ".*ccmux next"$' "$CONF"
check "arrow key binding" grep -q '^bind -n M-Down run-shell -b ".*ccmux next"$' "$CONF"
for m in $MODES; do check "mode key for $m" grep -q "^bind $(mode_key "$m") run-shell -b \".*ccmux side $m\"\$" "$CONF"; done
check "digit binding" grep -q '^bind -n M-9 run-shell -b ".*ccmux nth 9"$' "$CONF"
CCMUX_ALT_KEYS=0 CCMUX_ARROW_KEYS=0 write_tmux_conf
check_not "CCMUX_ALT_KEYS=0 drops alt keys" grep -q 'bind -n M-j' "$CONF"
check_not "CCMUX_ARROW_KEYS=0 drops arrows" grep -q 'M-Down' "$CONF"
check "prefix keys stay" grep -q '^bind j ' "$CONF"
write_hooks_file
if command -v jq >/dev/null 2>&1; then
  is "hooks file is valid JSON with all six events" "$(jq -r '.hooks | keys | length' "$STATE/hooks.json")" 6
fi

finish
