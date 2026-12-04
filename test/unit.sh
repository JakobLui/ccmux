#!/usr/bin/env bash
# Unit tests: no tmux. Sources ccmux and calls functions against a temp state dir.
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib.sh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/ccmux-unit.XXXXXX")
trap '[ -n "$TMP" ] && [ -d "$TMP" ] && rm -r "$TMP"' EXIT
export CCMUX_STATE_DIR="$TMP/state" CCMUX_SOCKET="ccmux-unit-$$" CCMUX_NOTIFY=0
export CCMUX_CLAUDE_CMD="$HERE/fake-claude" FAKE_AGENTS="$TMP/agents.json" # never the real claude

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
parse_new_args /x -r abc-123 -- --model m
eval "set -- $P_ARGS"
is "-r resumes a conversation, ahead of other claude args" "$P_SID|$*" "abc-123|--resume abc-123 --model m"
check_not "-r takes only an id" eval '( parse_new_args -r "../x" ) 2>/dev/null'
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

section "history"
export CLAUDE_CONFIG_DIR=$TMP/claude
PJ=$CLAUDE_CONFIG_DIR/projects
mkdir -p "$PJ/-w-a" "$PJ/-w-b" "$PJ/-w-a/sid-one/subagents"
cat >"$PJ/-w-a/sid-one.jsonl" <<'EOF'
{"type":"mode","mode":"normal","sessionId":"sid-one"}
{"parentUuid":null,"isSidechain":false,"type":"user","message":{"role":"user","content":"<local-command-caveat>caveat</local-command-caveat>"},"isMeta":true,"cwd":"/w/a","sessionId":"sid-one"}
{"parentUuid":"1","isSidechain":false,"type":"user","message":{"role":"user","content":"<command-name>/model</command-name>\n<command-args>opus</command-args>"},"cwd":"/w/a","sessionId":"sid-one"}
{"parentUuid":"2","isSidechain":false,"type":"user","message":{"role":"user","content":"fix the \"bug\"\nplease æøå 😀"},"cwd":"/w/a/sub","sessionId":"sid-one"}
{"type":"ai-title","aiTitle":"Generated title","sessionId":"sid-one"}
{"parentUuid":"3","isSidechain":false,"message":{"model":"m","role":"assistant","content":[{"type":"thinking","thinking":"secret thoughts"}]},"type":"assistant","cwd":"/w/a"}
{"parentUuid":"4","isSidechain":false,"message":{"model":"m","role":"assistant","content":[{"type":"text","text":"Looking at it."},{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls -la\necho hi","description":"List files"}}]},"type":"assistant","cwd":"/w/a"}
{"parentUuid":"5","isSidechain":false,"type":"user","message":{"role":"user","content":[{"tool_use_id":"t1","type":"tool_result","content":"TOOL OUTPUT"}]},"cwd":"/w/a"}
{"parentUuid":"6","isSidechain":false,"message":{"model":"m","role":"assistant","content":[{"type":"tool_use","id":"t2","name":"Read","input":{"file_path":"/w/a/x.txt"}}]},"type":"assistant","cwd":"/w/a"}
{"parentUuid":"7","isSidechain":false,"message":{"model":"m","role":"assistant","content":[{"type":"text","text":"Done."}]},"type":"assistant","cwd":"/w/a"}
{"type":"agent-name","agentName":"My name","sessionId":"sid-one"}
{"type":"last-prompt","lastPrompt":"fix the bug","sessionId":"sid-one"}
EOF
printf '%s\n' '{"parentUuid":null,"type":"user","message":{"role":"user","content":"<command-name>/model</command-name>"},"isMeta":true,"cwd":"/w/b","sessionId":"sid-empty"}' >"$PJ/-w-b/sid-empty.jsonl"
printf '%s\n' '{"parentUuid":null,"type":"user","message":{"role":"user","content":"q"},"cwd":"/w/b","sessionId":"sid-two"}' \
  '{"type":"last-prompt","lastPrompt":"say \"hi\"\tnow","sessionId":"sid-two"}' >"$PJ/-w-b/sid-two.jsonl"
printf '%s\n' '{"type":"ai-title","aiTitle":"subagent","sessionId":"x"}' >"$PJ/-w-a/sid-one/subagents/agent-1.jsonl"
touch -t 202601010000 "$PJ/-w-b/sid-two.jsonl"
touch -t 202602010000 "$PJ/-w-b/sid-empty.jsonl"
touch -t 202603010000 "$PJ/-w-a/sid-one.jsonl"
CCMUX_HISTORY=40 history_scan
TAB=$(printf '\t')
is "newest first, empty and subagent transcripts left out" "$(cut -f2 "$STATE/history" | tr '\n' ' ')" "sid-one sid-two "
is "the conversation's name wins, the first cwd is its dir" "$(head -n 1 "$STATE/history" | cut -f3,4)" "/w/a${TAB}My name"
is "last prompt as a fallback title, unescaped" "$(sed -n 2p "$STATE/history" | cut -f4)" 'say "hi" now'
CCMUX_HISTORY=1 history_scan
is "CCMUX_HISTORY caps the list" "$(wc -l <"$STATE/history" | tr -d ' ')" 1
CCMUX_HISTORY=0 history_scan
check_not "CCMUX_HISTORY=0 turns it off" test -f "$STATE/history"
CCMUX_HISTORY=40 history_scan
check "history_find" history_find sid-two
is "history_find fields" "$H_DIR|$H_TITLE|$(basename "$H_FILE")" '/w/b|say "hi" now|sid-two.jsonl'
rm "$STATE/history"
check "history_find without the cache" history_find sid-one
is "history_find reads the transcript" "$H_DIR|$H_TITLE" "/w/a|My name"
check_not "history_find rejects a path" history_find "../x"
CCMUX_HISTORY=40 history_scan
OUT=$(history_render "$PJ/-w-a/sid-one.jsonl" | LC_ALL=C sed "s/${E}\[[0-9;]*m//g")
case $OUT in *"fix the \"bug\""*"  please æøå 😀"*) ok "prompt, unescaped, with \\u escapes as UTF-8" ;; *) no "prompt rendered" "$OUT" ;; esac
case $OUT in *"› /model opus"*) ok "slash command shown" ;; *) no "slash command shown" "$OUT" ;; esac
case $OUT in *"Looking at it."*"⏵ Bash: List files"*"⏵ Read: /w/a/x.txt"*"Done."*) ok "replies and tool calls in order" ;; *) no "replies and tool calls" "$OUT" ;; esac
case $OUT in *caveat* | *"TOOL OUTPUT"* | *"secret thoughts"*) no "meta lines, tool output and thinking are hidden" "$OUT" ;; *) ok "meta lines, tool output and thinking are hidden" ;; esac

section "conversations that may still be running"
RUNNING=$(printf '%s\n' 'claude --settings x --resume sid-a' \
  '/u/.local/share/claude/versions/2.1 --session-id sid-b --fork-session --resume /p/-w/sid-c.jsonl' \
  'claude --resume=sid-d' 'vim --resume sid-e' 'claude --resume' | history_running_ids | tr '\n' ' ')
is "ids named by claude processes; a fork's source and other programs are not" "$RUNNING" "sid-a sid-b sid-d "
printf '%s\n' sid-a >"$STATE/history_running"
check "a claude process names it" history_active sid-a 1
check "written to a moment ago" history_active sid-x "$(date +%s)"
check_not "neither" history_active sid-x 1
touch -t 202001010000 "$PJ/-w-b/sid-two.jsonl"
check_not "the transcript's own time when none is given" history_active sid-two
touch "$PJ/-w-b/sid-two.jsonl"
check "a transcript written just now" history_active sid-two
rm -f "$STATE/history_running"
cat >"$FAKE_AGENTS" <<'EOF'
[
  {
    "pid": 1,
    "id": "bgshort",
    "cwd": "/w/a",
    "kind": "background",
    "sessionId": "sid-bg",
    "name": "a } brace",
    "status": "idle"
  },
  {
    "pid": 2,
    "kind": "interactive",
    "sessionId": "sid-term",
    "id": null,
    "status": "busy"
  }
]
EOF
TAB=$(printf '\t')
is "claude agents --json is read: kinds and attach ids" "$(history_running | tr '\n' '|')" \
  "sid-bg${TAB}background${TAB}bgshort|sid-term${TAB}interactive${TAB}sid-term|"
: >"$FAKE_AGENTS"
is "without it, running processes are looked at instead" "$(history_running | grep -c "${TAB}process${TAB}")" "$(ps -axo args 2>/dev/null | history_running_ids | wc -l | tr -d ' ')"
printf 'sid-bg\tbackground\tbgshort\nsid-term\tinteractive\tsid-term\n' >"$STATE/history_running"
history_kind sid-bg 1; is "history_kind: background, with its attach id" "$H_KIND|$H_ATTACH" "background|bgshort"
history_kind sid-term 1; is "history_kind: interactive" "$H_KIND" interactive
history_kind sid-x "$(date +%s)"; is "history_kind: only recently written" "$H_KIND" recent
check_not "history_kind: not running" history_kind sid-x 1
rm -f "$STATE/history_running"
parse_new_args /x -r sid-bg --attach bgshort
is "--attach replaces --resume" "$P_SID|$P_ATTACH|$P_ARGS" "sid-bg|bgshort|"

section "sidebar history section"
ROWS=40 COLS=30 HOV="" SEL="" HOFF=0
mkdir -p "$TMP/wa" "$TMP/wb"
NOW=$(date +%s)
printf '%s\t%s\t%s\t%s\t%s\n' "$NOW" sid-one "$TMP/wa" "My name" x "$NOW" sid-two "$TMP/wb" two x \
  "$NOW" sid-gone "$TMP/no-such-dir" gone x >"$STATE/history"
aset "$B2" session_id sid-two # already open as a session
sb_load_history
is "history loaded, without conversations whose directory is gone" "${HS_SID[*]}" "sid-one sid-two"
sb_render >/dev/null
case " ${SELS[*]} " in *" h:sid-one "*) ok "past conversation is selectable" ;; *) no "past conversation is selectable" "${SELS[*]}" ;; esac
case " ${SELS[*]} " in *" h:sid-two "*) no "a conversation open as a session is not listed twice" "${SELS[*]}" ;; *) ok "a conversation open as a session is not listed twice" ;; esac
SEL=$B2; sb_sel_move 1
is "selection moves from the sessions into the history" "$SEL" h:sid-one
check "history selection is valid" sb_sel_valid
ROW=0 r=0
while [ $r -lt 40 ]; do r=$((r + 1)); [ "${ACT[$r]}" = h:sid-one ] && { ROW=$r; break; }; done
sb_target 5 "$ROW"; is "click target: title resumes" "$TGT" hr:sid-one
sb_target 27 "$ROW"; is "click target: end of the title resumes too" "$TGT" hr:sid-one
sb_target 5 $((ROW + 1)); is "click target: second line resumes" "$TGT" hr:sid-one
sb_target 27 $((ROW + 1)); is "click target: read button" "$TGT" hp:sid-one
ellipsis T "abcdef" 4; is "ellipsis marks the cut" "$T" "abc…"
ellipsis T "abc" 4; is "ellipsis leaves short text alone" "$T" "abc"
age_to T 7200; is "age_to" "$T" 2h
ROWS=8 sb_render >/dev/null
is "a short sidebar still renders and keeps the selection" "$SEL" h:sid-one
plain() { printf '%s' "$BUF" | LC_ALL=C sed "s/${E}\[[0-9;]*[A-Za-z]//g"; }
ROWS=40; sb_render >/dev/null
case $(plain) in *"● active"*) ok "a conversation written to just now is marked active" ;; *) no "marked active" "$(plain)" ;; esac
printf '%s\t%s\t%s\t%s\t%s\n' 1 sid-one "$TMP/wa" "My name" x >"$STATE/history"
printf '%s\n' sid-one >"$STATE/history_running"
sb_load_history; sb_render >/dev/null
case $(plain) in *"● active"*) ok "one a claude process names is marked active, however old" ;; *) no "running marked" "$(plain)" ;; esac
printf 'sid-one\tbackground\tshort\n' >"$STATE/history_running"
sb_load_history; sb_render >/dev/null
case $(plain) in *"● background"*) ok "a background session is marked as one" ;; *) no "background marked" "$(plain)" ;; esac
rm -f "$STATE/history_running"; sb_load_history; sb_render >/dev/null
case $(plain) in *"● "*) no "an old one is not marked" "$(plain)" ;; *) ok "an old one is not marked" ;; esac
unset CLAUDE_CONFIG_DIR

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
