# ccmux: generated tmux.conf (settings, key bindings) and the Claude hooks file.
# shellcheck shell=bash

# Session keys: prefix key | Alt key (CCMUX_ALT_KEYS) | Alt-arrow (CCMUX_ARROW_KEYS) | ccmux command
# The right-pane mode keys come from MODES/MODE_KEYS (modes.sh) and 1-9 are
# generated below. `usage` (cli.sh) and the README describe these by hand.
#
# Prefix-less keys use only Alt combos Claude Code doesn't (it has Alt-p/o/t/w
# and Alt-b/f/d for word editing). Alt-arrows mirror Alt-k/j/h/l: Claude loses
# Alt-Up/Down (it also has Ctrl-Up/Down) and Alt-Left/Right word jumps.
KEYMAP='j|M-j|M-Down|next
k|M-k|M-Up|prev
n|M-n||_prompt-new
X|||_confirm-kill
R|||_prompt-rename
s|||focus sidebar
c|||focus claude
e|||focus right
Tab|||focus next
BTab|||focus prev
l|M-l|M-Right|focus right-of
h|M-h|M-Left|focus left-of
F|M-z||full #{client_name}
|M-.||side next
|M-,||side prev'

write_tmux_conf() {
  local term=screen-256color
  infocmp tmux-256color >/dev/null 2>&1 && term=tmux-256color
  {
    if [ "$CCMUX_USER_TMUX_CONF" = 1 ]; then
      echo 'source-file -q ~/.tmux.conf'
      echo 'source-file -q ~/.config/tmux/tmux.conf'
    fi
    cat <<EOF
set -g default-terminal "$term"
set -saq terminal-features ",*:RGB"
set -sq extended-keys on
set -sq escape-time 10
set -g focus-events on
set -g mouse on
set -g history-limit 50000
set -g remain-on-exit on
set -gq allow-passthrough on
set -g base-index 0
set -wg automatic-rename off
set -wg allow-rename off
set -g set-titles on
set -g set-titles-string "ccmux"
set -g status on
set -g status-position bottom
set -g status-interval 2
set -g status-style "bg=colour235,fg=colour250"
set -g status-left-length 60
set -g status-right-length 90
set -g status-left "#[bold,fg=colour208] ccmux #[default]#($SELFQ _summary left) "
set -g status-right "#($SELFQ _summary right)"
set -g window-status-format ""
set -g window-status-current-format ""
set -g window-status-separator ""
set -g pane-border-status off
set -g pane-border-style "fg=colour238"
set -g pane-active-border-style "fg=colour208"
set -g display-time 3000
set-hook -g client-resized "run-shell -b '$SELFQ _relayout'"
set-hook -g client-attached "run-shell -b '$SELFQ _relayout'"
set-hook -ga pane-focus-in "run-shell -b '$SELFQ _focus-changed'"

bind z resize-pane -Z
bind -n MouseDown1Pane if -F -t = "#{@ccmux_ui}" "send-keys -M -t =" "select-pane -t = ; send-keys -M"
bind ? display-popup -E -w 84 -h 36 "$SELFQ help | less"
EOF
    local pk ak rk cmd i m
    bind_cmd() { echo "bind $1 run-shell -b \"$SELFQ $2\""; }
    while IFS='|' read -r pk ak rk cmd; do
      [ -n "$cmd" ] || continue
      [ -n "$pk" ] && bind_cmd "$pk" "$cmd"
      [ -n "$ak" ] && [ "$CCMUX_ALT_KEYS" = 1 ] && bind_cmd "-n $ak" "$cmd"
      [ -n "$rk" ] && [ "$CCMUX_ARROW_KEYS" = 1 ] && bind_cmd "-n $rk" "$cmd"
    done <<EOF
$KEYMAP
EOF
    for m in $MODES; do bind_cmd "$(mode_key "$m")" "side $m"; done
    for i in 1 2 3 4 5 6 7 8 9; do
      bind_cmd "$i" "nth $i"
      [ "$CCMUX_ALT_KEYS" = 1 ] && bind_cmd "-n M-$i" "nth $i"
    done
    if [ -n "$CCMUX_PREFIX" ]; then
      echo "set -g prefix $CCMUX_PREFIX"
      echo "bind $CCMUX_PREFIX send-prefix"
    fi
  } >"$STATE/tmux.conf"
}

json_str() { local s=$1; s=${s//\\/\\\\}; s=${s//\"/\\\"}; printf '"%s"' "$s"; }

write_hooks_file() {
  local ev cmd first=1 matcher
  {
    printf '{"hooks":{'
    for ev in SessionStart UserPromptSubmit PreToolUse PostToolUse Notification Stop; do
      cmd=$(json_str "$SELFQ _hook $ev")
      matcher=""
      case $ev in PreToolUse | PostToolUse) matcher='"matcher":"*",' ;; esac
      [ $first = 1 ] || printf ','
      first=0
      printf '"%s":[{%s"hooks":[{"type":"command","command":%s,"timeout":10}]}]' "$ev" "$matcher" "$cmd"
    done
    printf '}}\n'
  } >"$STATE/hooks.json"
}
