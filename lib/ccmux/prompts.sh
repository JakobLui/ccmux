# ccmux: tmux prompts for new / rename / kill.
# shellcheck shell=bash
#
# What the user types never becomes part of a shell command. The prompt stores
# it in a tmux option (`%1%` is tmux's quote-escaped form of `%1`), and the
# follow-up command reads it back with show-options. A directory or name with
# quotes, spaces, `$` or `;` in it is just text.

prompt_take() { # VAR option — read a prompt answer and clear it
  local __v
  __v=$(t show-options -gqv "$2" 2>/dev/null)
  t set-option -gqu "$2" 2>/dev/null
  eval "$1=\$__v"
}

cmd_prompt_new() {
  local a def
  a=$(active_id)
  [ -n "$a" ] && aread def "$a" dir
  def=$(short_path "${def:-$HOME}")
  t command-prompt -I "$def," -p "directory:,name (optional):" \
    "set-option -g @ccmux_in1 \"%1%\" ; set-option -g @ccmux_in2 \"%2%\" ; run-shell -b \"$SELFQ _prompt-new-done\""
}

cmd_prompt_new_done() {
  local dir name
  prompt_take dir @ccmux_in1
  prompt_take name @ccmux_in2
  [ -n "$dir" ] || return 0
  case $dir in -*) dir=./$dir ;; esac
  if [ -n "$name" ]; then cmd_new "$dir" -n "$name"; else cmd_new "$dir"; fi
}

cmd_prompt_rename() {
  local id=${1:-$(active_id)} name
  agent_exists "$id" || return 0
  aread name "$id" name
  t command-prompt -I "$name" -p "rename session:" \
    "set-option -g @ccmux_in1 \"%1%\" ; run-shell -b \"$SELFQ _prompt-rename-done $id\""
}

cmd_prompt_rename_done() { # id
  local name
  prompt_take name @ccmux_in1
  [ -n "$name" ] || return 0
  cmd_rename "$1" "$name"
}

cmd_confirm_kill() {
  local id=${1:-$(active_id)} name
  agent_exists "$id" || return 0
  aread name "$id" name
  t confirm-before -p "kill session '$name'? (y/n)" "run-shell -b \"$SELFQ kill $id\""
}
