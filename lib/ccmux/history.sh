# ccmux: past Claude Code conversations: the sidebar's history section, resume, read.
# shellcheck shell=bash
#
# Claude Code keeps one transcript per conversation in
#   ${CLAUDE_CONFIG_DIR:-~/.claude}/projects/<launch dir, / and . made ->/<session id>.jsonl
# These are internal Claude Code records, not a documented format. Read here:
#   {"type":"agent-name","agentName":"..."}    the conversation's name
#   {"type":"ai-title","aiTitle":"..."}        the title Claude Code generated
#   {"type":"last-prompt","lastPrompt":"..."}  the last prompt typed
#   "cwd":"..."                                on every message; the first is the launch dir
# Transcripts with none of the three titles (nothing was ever asked) are left out.
#
# history_scan writes $STATE/history, newest first, tab-separated:
#   mtime  session-id  dir  title  transcript (relative to the projects dir)
# and $STATE/history_running, the conversations running right now, tab-separated:
#   session-id  kind  attach-id
# kind: interactive (a claude in some terminal), background (Claude Code's
# background sessions, opened with `claude attach <attach-id>`), or process.
#
# A conversation may still be running outside ccmux. The signs, checked by history_kind:
#   - `claude agents --json` lists it: every running session, interactive or
#     background, even an idle one;
#   - without that command (older Claude Code): a claude process names it,
#     `--resume <id>` or `--session-id <id>` (with --fork-session, --resume names
#     the conversation it was copied from, which is not running, so only
#     --session-id counts). A plain `claude` names no id;
#   - its transcript was written in the last HISTORY_ACTIVE_SECS: anything the
#     above missed, while it is working.
HISTORY_ACTIVE_SECS=120

claude_projects() { printf '%s/projects' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; }

valid_sid() { case $1 in "" | *[!0-9a-zA-Z-]*) return 1 ;; esac; }

# The newest CCMUX_HISTORY conversations → $STATE/history. A subshell: it cd's.
history_scan() (
  [ "$CCMUX_HISTORY" -gt 0 ] 2>/dev/null || { rm -f "$STATE/history"; exit 0; }
  cd "$(claude_projects)" 2>/dev/null || { rm -f "$STATE/history"; exit 0; }
  local files f sid dir title ts out="$STATE/.history.$$" n=0
  # Project folder names are [a-zA-Z0-9-] only, so word splitting the list is safe.
  # Twice as many as wanted: some turn out to be empty.
  files=$(ls -t -- ./*/*.jsonl 2>/dev/null | head -n $((CCMUX_HISTORY * 2)))
  [ -n "$files" ] || { rm -f "$STATE/history"; exit 0; }
  : >"$out" || exit 1
  # One grep over every file, one awk to keep the first cwd and the last of each title.
  # The order goes in through the environment: BSD awk refuses a -v with a newline.
  # shellcheck disable=SC2086
  grep -H -o -E '^\{"type":"(agent-name|ai-title|last-prompt)","[a-zA-Z]+":"([^"\\]|\\.)*"|"cwd":"([^"\\]|\\.)*"' -- $files 2>/dev/null |
    HISTORY_ORDER=$files LC_ALL=C awk '
      function unesc(s,   o, i, c) {
        o = ""
        for (i = 1; i <= length(s); i++) {
          c = substr(s, i, 1)
          if (c == "\\" && i < length(s)) {
            i++; c = substr(s, i, 1)
            if (c == "n" || c == "t" || c == "r") c = " "
            else if (c == "u") { i += 4; c = " " }
          }
          if (c == "\t") c = " "
          o = o c
        }
        return o
      }
      {
        p = index($0, ":"); f = substr($0, 1, p - 1); m = substr($0, p + 1)
        if (substr(m, 1, 7) == "\"cwd\":\"") {
          if (!(f in cwd)) cwd[f] = unesc(substr(m, 8, length(m) - 8))
          next
        }
        split(m, a, "\"")             # {"type":"KIND","key":"value..."
        q = index(m, "\":\"" ); q = index(substr(m, q + 3), "\":\"") + q + 2
        v = unesc(substr(m, q + 3, length(m) - q - 3))
        if (a[4] == "agent-name") name[f] = v
        else if (a[4] == "ai-title") ai[f] = v
        else last[f] = v
      }
      END {
        n = split(ENVIRON["HISTORY_ORDER"], fs, "\n")
        for (i = 1; i <= n; i++) {
          f = fs[i]
          t = (f in name) ? name[f] : (f in ai) ? ai[f] : (f in last) ? last[f] : ""
          if (t == "" || !(f in cwd)) continue
          sid = f; sub(/.*\//, "", sid); sub(/\.jsonl$/, "", sid)
          print sid "\t" cwd[f] "\t" t "\t" f
        }
      }' |
    while IFS="$(printf '\t')" read -r sid dir title f; do
      [ $n -ge "$CCMUX_HISTORY" ] && break
      ts=$(date -r "$f" +%s 2>/dev/null) || continue
      printf '%s\t%s\t%s\t%s\t%s\n' "$ts" "$sid" "$dir" "$title" "$f" >>"$out"
      n=$((n + 1))
    done
  mv -f "$out" "$STATE/history"
  history_running >"$STATE/.history_running.$$" &&
    mv -f "$STATE/.history_running.$$" "$STATE/history_running"
)

# history_running: the running conversations, as in $STATE/history_running
history_running() {
  local json
  json=$(${CCMUX_CLAUDE_CMD%% *} agents --json </dev/null 2>/dev/null)
  case $json in
    "["*) printf '%s\n' "$json" | history_parse_agents ;;
    *) ps -axo args 2>/dev/null | history_running_ids | sed 's/$/	process	/' ;;
  esac
}

# history_parse_agents: `claude agents --json` on stdin → session-id kind attach-id.
# A flat array of objects; awk splits it on "}" rather than parsing JSON.
history_parse_agents() {
  tr -d '\n' | awk '
    function val(key,   p, r) {
      p = index($0, "\"" key "\":")
      if (!p) return ""
      r = substr($0, p + length(key) + 3)
      sub(/^[ \t]*/, "", r)
      if (substr(r, 1, 1) != "\"") return ""
      r = substr(r, 2); sub(/".*/, "", r)
      return r
    }
    BEGIN { RS = "}" }
    {
      s = val("sessionId"); k = val("kind"); a = val("id")
      if (s !~ /^[0-9a-zA-Z-]+$/) next
      if (k != "background") k = "interactive"
      if (a !~ /^[0-9a-zA-Z-]+$/) a = s
      print s "\t" k "\t" a
    }'
}

# history_running_ids: process command lines on stdin → conversation ids, one per line
history_running_ids() {
  awk '
    /claude/ {
      fork = index($0, "--fork-session") > 0
      for (i = 1; i <= NF; i++) {
        v = ""
        if (i < NF && ($i == "--session-id" || (!fork && $i == "--resume"))) v = $(i + 1)
        else if ($i ~ /^--session-id=/ || (!fork && $i ~ /^--resume=/)) { v = $i; sub(/^[^=]*=/, "", v) }
        if (v == "") continue
        sub(/.*\//, "", v); sub(/\.jsonl$/, "", v)
        if (v ~ /^[0-9a-zA-Z-]+$/) print v
      }
    }'
}

# history_kind SID [MTIME] → H_KIND H_ATTACH; returns 1 if it isn't running
# anywhere, as far as can be told. H_KIND: interactive | background | process |
# recent (only its transcript's time says so). Without MTIME the transcript's
# own is looked up (history_find).
history_kind() {
  local sid=$1 ts=$2 r k a tab
  tab=$(printf '\t')
  H_KIND="" H_ATTACH=""
  if [ -f "$STATE/history_running" ]; then
    while IFS="$tab" read -r r k a; do
      [ "$r" = "$sid" ] && { H_KIND=$k H_ATTACH=$a; return 0; }
    done <"$STATE/history_running"
  fi
  if [ -z "$ts" ]; then
    history_find "$sid" || return 1
    ts=$(date -r "$H_FILE" +%s 2>/dev/null) || return 1
  fi
  [ $(( $(date +%s) - ts )) -lt $HISTORY_ACTIVE_SECS ] || return 1
  H_KIND=recent
}
history_active() { history_kind "$@"; }

# history_find SID → H_TS H_DIR H_TITLE H_FILE (absolute); returns 1 if unknown.
# Looks in the cache first, then for the transcript itself (older than the cache).
history_find() {
  local ts sid dir title f tab
  tab=$(printf '\t')
  H_TS="" H_DIR="" H_TITLE="" H_FILE=""
  valid_sid "$1" || return 1
  if [ -f "$STATE/history" ]; then
    while IFS="$tab" read -r ts sid dir title f; do
      [ "$sid" = "$1" ] || continue
      H_TS=$ts H_DIR=$dir H_TITLE=$title H_FILE=$(claude_projects)/$f
      [ -f "$H_FILE" ] && return 0
    done <"$STATE/history"
  fi
  for f in "$(claude_projects)"/*/"$1".jsonl; do
    [ -f "$f" ] || continue
    H_FILE=$f
    H_DIR=$(grep -m 1 -o '"cwd":"[^"]*"' -- "$f" | sed 's/^"cwd":"//; s/"$//')
    H_TITLE=$(grep -o -E '^\{"type":"(agent-name|ai-title)","[a-zA-Z]+":"[^"]*"' -- "$f" | tail -n 1 | sed 's/.*:"//; s/"$//')
    H_TS=$(date -r "$f" +%s 2>/dev/null)
    return 0
  done
  return 1
}

# ccmux resume SID: continue a past conversation as a new session (or show the
# session that already has it open).
# ccmux resume [-f] SID. A background session is attached to (`claude attach`),
# not resumed. Any other that may still be running elsewhere is only resumed
# with -f, or after a yes on a terminal: two claude processes on one
# conversation would both write to it.
cmd_resume() {
  local force=0 sid id rec name ans kind=""
  [ "$1" = -f ] && { force=1; shift; }
  sid=$1
  valid_sid "$sid" || { msg "resume: expected a session id (see ccmux history)"; return 1; }
  for id in $(list_agents); do
    aread rec "$id" session_id
    [ "$rec" = "$sid" ] && { cmd_switch "$id"; return; }
  done
  history_kind "$sid" && kind=$H_KIND
  history_find "$sid" || { msg "no conversation $sid"; return 1; }
  if [ "$kind" = background ]; then
    [ -d "$H_DIR" ] || H_DIR=$HOME
    cmd_new "$H_DIR" -n "${H_TITLE:-$(basename "$H_DIR")}" -r "$sid" --attach "$H_ATTACH"
    return
  fi
  if [ $force = 0 ] && [ -n "$kind" ]; then
    if [ -t 0 ] && [ -t 1 ]; then
      printf 'that conversation may still be running in another terminal. resume it here too? [y/N] '
      read -r ans; case $ans in y | Y | yes) ;; *) return 1 ;; esac
    else
      msg "$sid may still be running elsewhere; ccmux resume -f $sid resumes it anyway"
      return 1
    fi
  fi
  [ -d "$H_DIR" ] || { msg "the directory of that conversation is gone: ${H_DIR:-unknown}"; return 1; }
  name=$H_TITLE
  [ -n "$name" ] || name=$(basename "$H_DIR")
  cmd_new "$H_DIR" -n "$name" --resume "$sid"
}

cmd_history() { # list for the terminal
  local now ts sid dir title f tab age
  tab=$(printf '\t')
  history_scan
  [ -f "$STATE/history" ] || { echo "no past conversations found in $(claude_projects)"; return 0; }
  now=$(date +%s)
  while IFS="$tab" read -r ts sid dir title f; do
    age=$(fmt_age $((now - ts)))
    if history_kind "$sid" "$ts"; then
      if [ "$H_KIND" = background ]; then age=background; else age=active; fi
    fi
    printf '%s  %10s  %-28s %s\n' "$sid" "$age" "$(short_path "$dir")" "$title"
  done <"$STATE/history"
}

# From the sidebar and the reader: resume (or attach to a background session),
# but ask first when it may still be running elsewhere. The prompt has no title
# in it: tmux expands #{...} in prompts.
cmd_open_past() { # SID
  valid_sid "$1" || return 1
  if history_kind "$1" && [ "$H_KIND" != background ]; then
    t confirm-before -p "this conversation may still be running in another terminal. resume it here too? (y/n)" \
      "run-shell -b \"$SELFQ resume -f $1\""
  else
    cmd_resume "$1"
  fi
}

# history_render FILE: the transcript as text: prompts, replies, one line per tool call.
# Plain awk (mawk, BSD awk and busybox all run it) in the C locale, so it works
# on bytes and builds UTF-8 for \u escapes itself.
history_render() {
  LC_ALL=C awk -v E="$E" '
    function hexval(h,   i, v) {
      v = 0
      for (i = 1; i <= 4; i++) v = v * 16 + index("0123456789abcdef", tolower(substr(h, i, 1))) - 1
      return v
    }
    function utf8(c) {
      if (c < 128) return sprintf("%c", c)
      if (c < 2048) return sprintf("%c%c", 192 + int(c / 64), 128 + c % 64)
      if (c < 65536) return sprintf("%c%c%c", 224 + int(c / 4096), 128 + int(c / 64) % 64, 128 + c % 64)
      return sprintf("%c%c%c%c", 240 + int(c / 262144), 128 + int(c / 4096) % 64, 128 + int(c / 64) % 64, 128 + c % 64)
    }
    # jstr(s, i, max): decode the JSON string starting right after its opening quote at i
    function jstr(s, i, max,   o, c, n, u, lo) {
      o = ""; n = length(s)
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == "\"") break
        if (c == "\\") {
          i++; c = substr(s, i, 1)
          if (c == "n") c = "\n"
          else if (c == "t") c = "\t"
          else if (c == "r") c = ""
          else if (c == "b" || c == "f") c = ""
          else if (c == "u") {
            u = hexval(substr(s, i + 1, 4)); i += 4
            if (u >= 55296 && u < 56320 && substr(s, i + 1, 2) == "\\u") {
              lo = hexval(substr(s, i + 3, 4))
              if (lo >= 56320 && lo < 57344) { u = 65536 + (u - 55296) * 1024 + (lo - 56320); i += 6 }
            }
            c = (u < 32) ? "" : utf8(u)
          }
        }
        o = o c
        if (max && length(o) >= max) { o = o "…"; break }
        i++
      }
      return o
    }
    # value(s, key, max): the first "key":"..." string in s
    function value(s, key, max,   p) {
      p = index(s, "\"" key "\":\"")
      if (!p) return ""
      return jstr(s, p + length(key) + 4, max)
    }
    function firstline(s) { sub(/\n.*/, "", s); return s }
    BEGIN { R = E "[0m"; B = E "[1m"; D = E "[2m"; ACC = E "[38;5;208m" }
    /"isMeta":true/ || /"isSidechain":true/ { next }
    index($0, "\"message\":{\"role\":\"user\"") {
      if (index($0, "\"type\":\"tool_result\"")) next
      p = index($0, "\"content\":")
      if (!p) next
      rest = substr($0, p + 10)
      if (substr(rest, 1, 1) == "\"") t = jstr(rest, 2, 0)
      else { t = ""; s = rest
        while ((q = index(s, "{\"type\":\"text\",\"text\":\"")) > 0) {
          s = substr(s, q + 23); t = t (t == "" ? "" : "\n") jstr(s, 1, 0)
        }
      }
      if (t == "" || t ~ /^<(local-command-caveat|system-reminder)>/) next
      if (t ~ /^<command-name>/) {
        c = t; sub(/^<command-name>/, "", c); sub(/<\/command-name>.*/, "", c)
        a = ""; if (index(t, "<command-args>")) { a = t; sub(/.*<command-args>/, "", a); sub(/<\/command-args>.*/, "", a) }
        print D "› " c (a == "" ? "" : " " a) R; next
      }
      if (t ~ /^<local-command-stdout>/) {
        sub(/^<local-command-stdout>/, "", t); sub(/<\/local-command-stdout>.*/, "", t)
        if (t != "") print D t R
        next
      }
      gsub(/\n/, "\n  ", t)
      print ""; print ACC B "❯ " R B t R; print ""
      next
    }
    index($0, "\"role\":\"assistant\"") && index($0, "{\"parentUuid\"") == 1 {
      s = $0
      while (1) {
        pt = index(s, "{\"type\":\"text\",\"text\":\"")
        pu = index(s, "{\"type\":\"tool_use\",")
        if (!pt && !pu) break
        if (pt && (!pu || pt < pu)) { s = substr(s, pt + 23); print jstr(s, 1, 0) }
        else {
          s = substr(s, pu + 19)
          name = value(s, "name", 60)
          p = index(s, "\"input\":{")
          d = ""
          if (p) { s2 = substr(s, p)
            d = value(s2, "description", 120)
            if (d == "") d = value(s2, "command", 120)
            if (d == "") d = value(s2, "file_path", 120)
            if (d == "") d = value(s2, "pattern", 120)
            if (d == "") d = value(s2, "url", 120)
            if (d == "") d = value(s2, "prompt", 120)
          }
          print D "  ⏵ " name (d == "" ? "" : ": " firstline(d)) R
        }
      }
    }
  ' "$1"
}

# ccmux _read SID: the transcript in less, then offer to resume it. Runs in a popup.
cmd_read() {
  local sid=$1 k
  history_find "$sid" || { printf 'no conversation %s\n' "$sid"; sleep 2; return 1; }
  {
    printf '%s%s%s%s\n' "$C_ACC" "$B" "${H_TITLE:-untitled}" "$R"
    printf '%s%s · %s · %s%s\n' "$D" "$(short_path "$H_DIR")" "$sid" "$(date -r "$H_FILE" '+%Y-%m-%d %H:%M' 2>/dev/null)" "$R"
    history_render "$H_FILE"
  } | if has less; then less -R +G; else cat; fi
  printf '\n  %sc%s continue this conversation   %sany other key%s close ' "$B" "$R" "$B" "$R"
  IFS= read -rsn1 k
  [ "$k" = c ] && t run-shell -b "$SELFQ _open-past $sid"
  return 0
}

cmd_read_popup() { # SID
  valid_sid "$1" || return 1
  t display-popup -E -w 90% -h 90% "$SELFQ _read $1"
}
