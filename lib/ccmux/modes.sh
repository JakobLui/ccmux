# ccmux: right-pane modes (tabs): registry, switching, and the programs they run.
# shellcheck shell=bash

# Registry. To add a mode: put its name and key in the two lists below (same
# order) and define mode_run_<name>. The tmux bindings, the tab bar, the sidebar
# keys and `ccmux side` all read these lists.
#   mode_run_<name> ID DIR     runs in the mode's pane; restarted when it returns
#   mode_shown_<name> PANE     optional: called when an open tab is shown again
MODES="files git diff shell"
MODE_KEYS="f g v t"

is_mode() {
  case $1 in "" | *" "*) return 1 ;; esac
  case " $MODES " in *" $1 "*) return 0 ;; esac
  return 1
}

mode_for_key() { # key → MODE_REPLY (returns 1 if the key isn't a mode key)
  local want=$1 m
  # shellcheck disable=SC2086
  set -- $MODE_KEYS
  for m in $MODES; do
    [ "$1" = "$want" ] && { MODE_REPLY=$m; return 0; }
    shift
  done
  MODE_REPLY=""
  return 1
}

mode_key() { # mode → its key on stdout
  local want=$1 m
  # shellcheck disable=SC2086
  set -- $MODE_KEYS
  for m in $MODES; do
    [ "$m" = "$want" ] && { printf '%s' "$1"; return 0; }
    shift
  done
  return 1
}

# Each mode's program runs in its own pane, kept alive in a hidden window sized
# like the right slot; switching tabs swaps panes, so nothing restarts or reflows.
cmd_side() {
  local mode=$1 id=${2:-$(active_id)} sp dir cur tp out reshown=0
  agent_exists "$id" || { msg "no active session"; return 1; }
  case $mode in next | prev) mode=$(side_cycle "$id" "$mode") ;; esac
  is_mode "$mode" || { msg "unknown mode '$mode' (${MODES// /|}|next|prev)"; return 1; }
  lock
  aread dir "$id" dir; aread cur "$id" side_mode; aread sp "$id" "pane_$cur"
  tp=$sp
  if [ "$mode" != "$cur" ]; then
    aread tp "$id" "pane_$mode"
    if pane_alive "$tp"; then
      reshown=1
    else
      slot_sizes
      if ! out=$(t new-window -d -t "=$SESSION:" -n "sm-$id" -c "$dir" -P -F '#{window_id} #{pane_id}' "$SELFQ _side $id $mode"); then
        unlock
        msg "could not open the $mode tab"
        return 1
      fi
      tp=${out#* }
      fit_window "${out% *}" "$SIDEW" "$SIDEH"
      aset "$id" "pane_$mode" "$tp"
    fi
    # side_mode changes only once the swap has happened, so it always names
    # the pane that is really in the session's right slot
    if ! t swap-pane -d -s "$tp" -t "$sp"; then
      unlock
      msg "could not show the $mode tab"
      return 1
    fi
    aset "$id" side_mode "$mode"
  fi
  [ "$id" = "$(active_id)" ] && t select-pane -t "$tp" 2>/dev/null
  unlock
  if [ $reshown = 1 ] && declare -F "mode_shown_$mode" >/dev/null; then "mode_shown_$mode" "$tp"; fi
  poke
  return 0
}

side_cycle() { # id next|prev → the neighbouring tab, wrapping around
  local cur m first="" last="" prev="" found=0 out=""
  aread cur "$1" side_mode
  for m in $MODES; do
    [ -z "$first" ] && first=$m
    if [ $found = 1 ] && [ -z "$out" ] && [ "$2" = next ]; then out=$m; fi
    if [ "$m" = "$cur" ]; then found=1; [ "$2" = prev ] && out=$prev; fi
    prev=$m; last=$m
  done
  if [ -z "$out" ]; then if [ "$2" = next ]; then out=$first; else out=$last; fi; fi
  printf '%s' "$out"
}

# Fails when there is no terminal left to read from (the pane was killed): callers in
# a loop must stop then, or they spin at full speed. bash's read gives EOF/EIO at once.
wait_key() { printf '\n%s%s%s' "$D" "${1:-press any key to retry}" "$R"; IFS= read -rsn1 _; }

in_git_repo() { git -C "$1" rev-parse --git-dir >/dev/null 2>&1; }

diff_view() {
  local dir=$1 cols lessopts="-R"
  in_git_repo "$dir" || { clear; printf '\n  %snot a git repository%s\n  %s\n' "$B" "$R" "$(short_path "$dir")"; wait_key; return; }
  cols=$(stty size 2>/dev/null | cut -d' ' -f2)
  less --help 2>/dev/null | grep -q -- '--mouse' && lessopts="$lessopts --mouse"
  {
    printf '%s%s diff  %s%s\n' "$B" "$C_ACC" "$(short_path "$dir")" "$R"
    git -C "$dir" -c color.status=always status -sb
    echo
    if has delta; then
      diff_stream "$dir" | delta --paging=never --width="${cols:-80}"
    else
      diff_stream "$dir" color
    fi
  } | less $lessopts -P'q=refresh  /=search  space=page'
}

# Raw diff of everything not committed: changes since HEAD (staged + unstaged)
# and new untracked files in full. Ignored files stay out (.gitignore).
diff_stream() { # dir [color]
  local dir=$1 color=never f size
  [ "$2" = color ] && color=always
  (
    cd "$dir" || exit 0
    if git rev-parse -q --verify HEAD >/dev/null 2>&1; then
      git -c color.diff=$color diff HEAD
    else # no commits yet: staged + unstaged changes
      git -c color.diff=$color diff --cached
      git -c color.diff=$color diff
    fi
    git ls-files -z --others --exclude-standard | while IFS= read -r -d '' f; do
      [ -f "$f" ] || continue
      size=$(wc -c <"$f" | tr -d ' ')
      if [ "${size:-0}" -gt 524288 ]; then
        printf 'diff --git a/%s b/%s\nnew file (%s bytes, too large to show)\n' "$f" "$f" "$size"
        continue
      fi
      git -c color.diff=$color diff --no-index -- /dev/null "$f"
    done
  )
  return 0
}

# Ranger opens files through rifle, which only hands text/* MIME types and a short
# list of extensions to $EDITOR (our popup wrapper). Newer Pythons call .yml
# application/yaml and .ts video/mp2t, and those fall through to xdg-open / open:
# a GUI app outside the terminal, or nothing at all over ssh. So ranger gets a
# config dir of its own: the user's ranger files symlinked in, plus a rifle.conf
# that is the rules below followed by the user's rifle.conf (or ranger's
# default). Rifle takes the first match, and the rules skip anything with a
# text/* type, so only files that would have missed the editor change.
RIFLE_EDIT='label editor = ${VISUAL:-$EDITOR} -- "$@"'
RIFLE_RULES="# ccmux: text-like files that rifle's defaults send to xdg-open / open
!mime ^text, ext ya?ml|toml|json5?|jsonc|ndjson|ini|cfg|conf|env|lock|ts|tsx|mts|cts|jsx|mjs|cjs|vue|svelte|astro|go|rs|kt|kts|swift|lua|zig|nix|hcl|tf|tfvars|graphql|gql|proto|prisma|sql|gradle|properties|md|mdx|rst|org|adoc|log|diff|patch|bash|zsh|fish|ps1|c|h|cc|cpp|hpp|java|cs|scala|ex|exs|erl|hs|ml|clj|dart|r|jl|xml|csv|tsv|txt, $RIFLE_EDIT
!mime ^text, mime ^application/(json|(x-)?yaml|x?toml|xml|sql|(x-)?javascript|x-sh|x-shellscript|x-perl|x-python|x-ruby|x-php|x-httpd-php|ld\\+json|x-ndjson|graphql)\$, $RIFLE_EDIT
!mime ^text, name ^(\\.env.*|\\.[a-z]*rc|Dockerfile.*|Containerfile|Makefile|Justfile|Gemfile|Procfile|Brewfile|Caddyfile|Vagrantfile)\$, $RIFLE_EDIT
# ccmux: end of rules
"

ranger_confdir() { # id → path for ranger --confdir, or nothing (plain ranger)
  [ "$CCMUX_RANGER_EDIT_RULES" = 1 ] || return 0
  local user=${XDG_CONFIG_HOME:-$HOME/.config}/ranger dir=$AGENTS/$1/ranger
  local def=$STATE/ranger-default rifle f
  if [ -f "$user/rifle.conf" ]; then rifle=$user/rifle.conf
  else
    # ranger's own default, refreshed when ranger is upgraded
    if [ ! -f "$def/rifle.conf" ] || [ "$(command -v ranger)" -nt "$def/rifle.conf" ]; then
      rm -rf "$def"
      ranger --confdir="$def" --copy-config=rifle </dev/null >/dev/null 2>&1
    fi
    [ -f "$def/rifle.conf" ] || return 0
    rifle=$def/rifle.conf
  fi
  # rebuilt on every start so changes to the user's config apply
  rm -rf "$dir" && mkdir -p "$dir" || return 0
  for f in "$user"/* "$user"/.[!.]*; do
    [ -e "$f" ] || continue
    [ "${f##*/}" = rifle.conf ] || ln -s "$f" "$dir/${f##*/}"
  done
  { printf '%s\n' "$RIFLE_RULES"; cat "$rifle"; } >"$dir/rifle.conf" || return 0
  printf '%s' "$dir"
}

mode_run_files() { # id dir
  local conf
  if has ranger; then
    conf=$(ranger_confdir "$1")
    if [ -n "$conf" ]; then ranger --confdir="$conf" "$2"; else ranger "$2"; fi
  else
    printf '\n  %sranger is not installed%s\n\n  brew install ranger\n  (or: pip install ranger-fm)\n\n  prefix %s: shell · prefix %s: diff\n' "$B" "$R" "$(mode_key shell)" "$(mode_key diff)"
    wait_key
  fi
}

mode_run_git() { # id dir
  if ! has lazygit; then
    printf '\n  %slazygit is not installed%s\n\n  macOS:  brew install lazygit\n  Linux:  sudo apt install lazygit\n\n  %sthe diff tab shows a read-only diff meanwhile%s\n' "$B" "$R" "$D" "$R"
    wait_key
  elif ! in_git_repo "$2"; then
    printf '\n  %snot a git repository%s\n  %s\n' "$B" "$R" "$(short_path "$2")"
    wait_key
  else lazygit -p "$2"; fi
}

mode_run_diff() { diff_view "$2"; }
mode_shown_diff() { t send-keys -t "$1" q 2>/dev/null; } # quit less: the loop re-runs git diff

mode_run_shell() { "${SHELL:-/bin/bash}"; }

# The program of one tab's pane: run the mode, and run it again when it exits.
cmd_side_pane() {
  local id=$1 mode=$2 dir start
  is_mode "$mode" || mode=${MODES%% *}
  aread dir "$id" dir
  cd "$dir" || exit 1
  export CCMUX_AGENT_ID=$id
  case "${VISUAL:-${EDITOR:-}}" in *" _edit") ;; *) export CCMUX_REAL_EDITOR="${VISUAL:-${EDITOR:-vi}}" ;; esac
  export EDITOR="$SELFQ _edit" VISUAL="$SELFQ _edit"
  while :; do
    start=$(date +%s)
    clear
    "mode_run_$mode" "$id" "$dir"
    # something crashed instantly: don't spin. No terminal to wait on: the pane is gone.
    if [ $(( $(date +%s) - start )) -lt 1 ]; then
      wait_key "exited immediately — press any key to restart" || exit 0
    fi
  done
}

cmd_edit() { # EDITOR wrapper: open the real editor in a tmux popup
  [ "$1" = "--" ] && shift
  local real=${CCMUX_REAL_EDITOR:-vi} cmd f
  if [ "$CCMUX_EDIT_POPUP" = 1 ] && [ -n "${TMUX:-}" ] && tmux_version_ok; then
    cmd=$real
    for f in "$@"; do cmd="$cmd $(printf '%q' "$f")"; done
    tmux display-popup -E -w 90% -h 90% -d "$PWD" "$cmd"
  else
    # shellcheck disable=SC2086
    exec $real "$@"
  fi
}
