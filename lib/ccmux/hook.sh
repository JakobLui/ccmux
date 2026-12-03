# ccmux: Claude Code hook handler: attributes an event to a session and updates its status.
# shellcheck shell=bash

# json_get KEY BLOB — the first "key":"string" in a single-line JSON blob.
# Crude on purpose (no jq on a stock Mac), and enough for hook input: Claude
# Code puts the fields we read at the top level, ahead of nested tool input, so
# the first match is the top-level one. Keys inside string values are escaped
# (\"key\") and never match. Escaped quotes inside the value cut it short.
json_get() {
  local rest=$2 v
  while :; do
    case $rest in *"\"$1\""*) ;; *) return 0 ;; esac
    rest=${rest#*"\"$1\""}
    v=${rest#"${rest%%[![:space:]]*}"}
    case $v in :*) ;; *) continue ;; esac
    v=${v#:}
    v=${v#"${v%%[![:space:]]*}"}
    case $v in \"*) ;; *) continue ;; esac
    v=${v#\"}
    printf '%s' "${v%%\"*}"
    return 0
  done
}

# Which session a hook event belongs to → HOOK_ID ("" = none of ours). Claude Code can
# move a conversation into a background process forked from another session's claude:
# that process inherits the other session's CCMUX_AGENT_ID, has no TMUX_PANE, and gets
# a new session_id. So the environment alone can't be trusted:
#   1. a session_id we already recorded wins;
#   2. else the claude in the session's own pane (TMUX_PANE matches) is trusted;
#   3. else a conversation forked from a recorded one (the transcript's "derived-from"
#      line, an internal Claude Code record) belongs to that session.
# Cases 2 and 3 record the new session_id, so `resume` follows the conversation.
hook_agent() { # input-json
  local sid tp env_id id rec parents p
  HOOK_ID=""
  sid=$(json_get session_id "$1")
  env_id=${CCMUX_AGENT_ID:-}
  if [ -n "$sid" ]; then
    for id in $(list_agents); do
      aread rec "$id" session_id
      [ "$rec" = "$sid" ] && { HOOK_ID=$id; return 0; }
    done
  fi
  if agent_exists "$env_id" && [ -n "${TMUX_PANE:-}" ] && [ "$TMUX_PANE" = "$(aget "$env_id" claude_pane)" ]; then
    HOOK_ID=$env_id
  else
    tp=$(json_get transcript_path "$1")
    [ -n "$sid" ] && [ -f "$tp" ] || return 0
    parents=$(head -n 50 "$tp" | grep '"type":"derived-from"' |
      grep -o '"id":"[^"]*"' | sed 's/"id":"\(.*\)"/\1/')
    for p in $parents; do
      for id in $(list_agents); do
        aread rec "$id" session_id
        [ -n "$rec" ] && [ "$rec" = "$p" ] && { HOOK_ID=$id; break 2; }
      done
    done
    [ -n "$HOOK_ID" ] || return 0
  fi
  [ -n "$sid" ] && aset "$HOOK_ID" session_id "$sid"
  return 0
}

cmd_hook() {
  local ev=$1 input id tool ntype m
  input=$(cat | tr -d '\n')
  hook_agent "$input"
  id=$HOOK_ID
  agent_exists "$id" || return 0
  case $ev in
    SessionStart) set_status "$id" idle ;;
    UserPromptSubmit) set_status "$id" running ;;
    PreToolUse)
      tool=$(json_get tool_name "$input")
      case $tool in
        AskUserQuestion) set_status "$id" waiting "question" ;;
        ExitPlanMode) set_status "$id" waiting "plan approval" ;;
        *) set_status "$id" running ;;
      esac ;;
    PostToolUse) set_status "$id" running ;;
    Notification)
      ntype=$(json_get notification_type "$input")
      m=$(json_get message "$input")
      case $ntype in
        permission_prompt) set_status "$id" waiting "${m#Claude needs your permission to use }" ;;
        elicitation_dialog) set_status "$id" waiting "${m:-input requested}" ;;
        idle_prompt | auth_success) ;;
        "") case $m in *"waiting for your input"* | "") ;; *) set_status "$id" waiting "$m" ;; esac ;;
      esac ;;
    Stop)
      status_stopped "$id" ;;
  esac
  return 0
}
