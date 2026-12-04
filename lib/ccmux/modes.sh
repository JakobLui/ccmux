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
  full_end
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
  [ "$CCMUX_EDIT_RULES" = 1 ] || return 0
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

# Yazi has the same gap: it hands only text/* and a few application/* types to
# $EDITOR, and the rest of a codebase (yaml, toml, .ts...) to xdg-open / open.
# Its config dir moves with YAZI_CONFIG_HOME, so the same trick: the user's
# files symlinked in, and a yazi.toml that adds editor rules in front of the
# defaults and, as the right pane is narrow, gives the preview column more
# room (CCMUX_YAZI_RATIO). A table the user's yazi.toml already has is left
# out (TOML can't hold it twice); with nothing left to add, yazi runs on the
# user's config as is.
YAZI_EXTS='yml,yaml,toml,json,json5,jsonc,ndjson,ini,cfg,conf,env,lock,ts,tsx,mts,cts,js,jsx,mjs,cjs,vue,svelte,astro,go,rs,kt,kts,swift,lua,zig,nix,hcl,tf,tfvars,graphql,gql,proto,prisma,sql,gradle,properties,md,mdx,rst,org,adoc,log,diff,patch,sh,bash,zsh,fish,ps1,py,rb,php,pl,c,h,cc,cpp,hpp,java,cs,scala,ex,exs,erl,hs,ml,clj,dart,r,jl,xml,csv,tsv,txt'
YAZI_NAMES='.env*,.*rc,Dockerfile*,Containerfile,Makefile,Justfile,Gemfile,Procfile,Brewfile,Caddyfile,Vagrantfile'

# Yazi 25.5 renamed [manager] → [mgr] and the open rules' file-name key name → url.
yazi_is_new() {
  local v
  # "Yazi 25.4.8 (...)" on one line, or "Yazi" then "    Version: 26.9.1 (...)"
  v=$(yazi --version 2>/dev/null | sed -n 's/^[^0-9]*\([0-9][0-9]*\)\.\([0-9][0-9]*\)\..*/\1 \2/p' | head -n 1)
  [ -n "$v" ] || return 0 # unknown: assume current
  # shellcheck disable=SC2086
  set -- $v
  [ "$1" -gt 25 ] || { [ "$1" = 25 ] && [ "$2" -ge 5 ]; }
}

yazi_layout() { # new(1|0) → the [mgr] table with the column ratio
  local table=mgr
  [ "$1" = 1 ] || table=manager
  printf '# ccmux: more room for the preview in the narrow right pane\n[%s]\nratio = [ %s ]\n\n' "$table" "$(printf '%s' "$CCMUX_YAZI_RATIO" | sed 's/ //g; s/,/, /g')"
}

yazi_rules() { # new(1|0) → the [open] table
  local key=url
  [ "$1" = 1 ] || key=name
  printf '# ccmux: text-like files that the defaults send to xdg-open / open\n[open]\nprepend_rules = [\n'
  printf '  { %s = "*.{%s}", use = [ "edit", "reveal" ] },\n' "$key" "$YAZI_EXTS"
  printf '  { %s = "{%s}", use = [ "edit", "reveal" ] },\n' "$key" "$YAZI_NAMES"
  [ $key = url ] && {
    # url globs may see the whole path: also match below any folder
    printf '  { url = "**/*.{%s}", use = [ "edit", "reveal" ] },\n' "$YAZI_EXTS"
    printf '  { url = "**/{%s}", use = [ "edit", "reveal" ] },\n' "$YAZI_NAMES"
  }
  printf '  { mime = "application/{yaml,x-yaml,toml,x-toml,xml,sql,x-sh,x-shellscript,x-perl,x-python,x-ruby,x-php,ld+json,x-ndjson,graphql}", use = [ "edit", "reveal" ] },\n]\n'
}

# Full view gives yazi a ratio of its own (CCMUX_YAZI_FULL_RATIO). Yazi reads
# its ratio once, at start; this plugin swaps the layout function of a running
# yazi (as yazi's own toggle-pane does), driven from full.sh with
# `ya emit-to <client id> plugin ccmux "P C V" | reset`. Yazi >= 25.5 only.
YAZI_PLUGIN='--- @sync entry
-- ccmux: "P C V" lays the columns out in that ratio, "reset" restores the default
local function entry(st, job)
	local a = job.args or {}
	if a[1] == "reset" then
		if st.old then Tab.layout, st.old = st.old, nil end
	else
		local p, c, v = tonumber(a[1]), tonumber(a[2]), tonumber(a[3])
		if not (p and c and v) or p + c + v <= 0 then return end
		st.old = st.old or Tab.layout
		Tab.layout = function(self)
			local all = p + c + v
			self._chunks = ui.Layout()
				:direction(ui.Layout.HORIZONTAL)
				:constraints({ ui.Constraint.Ratio(p, all), ui.Constraint.Ratio(c, all), ui.Constraint.Ratio(v, all) })
				:split(self._area)
		end
	end
	ya.emit("app:resize", {})
end
return { entry = entry }'

ratio_ok() { case $1 in "" | *[!0-9,\ ]*) return 1 ;; esac; }

yazi_confdir() { # id → path for YAZI_CONFIG_HOME, or nothing (plain yazi)
  local user=${YAZI_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/yazi} dir=$AGENTS/$1/yazi f p
  local open=$CCMUX_EDIT_RULES layout=1 new=0 plugin=1
  ratio_ok "$CCMUX_YAZI_RATIO" || layout=0
  ratio_ok "$CCMUX_YAZI_FULL_RATIO" && has ya || plugin=0
  yazi_is_new && new=1
  [ $new = 1 ] || plugin=0
  if [ -f "$user/yazi.toml" ]; then
    grep -q -E '^[[:space:]]*\[open\]|^[[:space:]]*open[[:space:]]*[.=]|prepend_rules' "$user/yazi.toml" && open=0
    grep -q -E '^[[:space:]]*\[(mgr|manager)\]|^[[:space:]]*(mgr|manager)[[:space:]]*[.=]' "$user/yazi.toml" && layout=0
  fi
  [ "$open" = 1 ] || [ $layout = 1 ] || [ $plugin = 1 ] || return 0
  # rebuilt on every start so changes to the user's config apply
  rm -rf "$dir" && mkdir -p "$dir" || return 0
  for f in "$user"/* "$user"/.[!.]*; do
    [ -e "$f" ] || continue
    case ${f##*/} in
      yazi.toml) ;;
      plugins) [ $plugin = 1 ] || ln -s "$f" "$dir/plugins" ;;
      *) ln -s "$f" "$dir/${f##*/}" ;;
    esac
  done
  if [ $plugin = 1 ]; then
    # the user's plugins, linked one by one, next to ccmux's own
    mkdir -p "$dir/plugins/ccmux.yazi" || return 0
    for p in "$user"/plugins/*; do
      [ -e "$p" ] && [ "${p##*/}" != ccmux.yazi ] && ln -s "$p" "$dir/plugins/${p##*/}"
    done
    printf '%s\n' "$YAZI_PLUGIN" >"$dir/plugins/ccmux.yazi/main.lua" || return 0
  fi
  {
    [ -f "$user/yazi.toml" ] && cat "$user/yazi.toml" && echo
    if [ $layout = 1 ]; then yazi_layout $new; fi
    if [ "$open" = 1 ]; then yazi_rules $new; fi
  } >"$dir/yazi.toml" || return 0
  printf '%s' "$dir"
}

# Yazi's search runs `fd`, which Debian and Ubuntu install as fdfind (and bat as batcat).
tool_shims() { # → a PATH entry with fd/bat links where only the Debian names exist
  local dir=$STATE/bin pair
  for pair in fd:fdfind bat:batcat; do
    has "${pair%%:*}" && continue
    has "${pair#*:}" || continue
    mkdir -p "$dir" && ln -sf "$(command -v "${pair#*:}")" "$dir/${pair%%:*}"
  done
  [ -d "$dir" ] && printf '%s' "$dir"
}

files_program() { # → yazi | ranger | nothing, from CCMUX_FILES (auto | yazi | ranger)
  case $CCMUX_FILES in
    yazi | ranger) has "$CCMUX_FILES" && printf '%s' "$CCMUX_FILES" ;;
    *) if has yazi; then printf yazi; elif has ranger; then printf ranger; fi ;;
  esac
}

mode_run_files() { # id dir
  local conf shims prog
  prog=$(files_program)
  case $prog in
    yazi)
      shims=$(tool_shims); [ -n "$shims" ] && PATH=$shims:$PATH
      conf=$(yazi_confdir "$1")
      if [ -n "$conf" ] && [ -f "$conf/plugins/ccmux.yazi/main.lua" ]; then
        # a known client id lets full view reach this yazi (ya emit-to)
        aset "$1" yazi_id "$$"
        YAZI_CONFIG_HOME=$conf yazi --client-id "$$" "$2"
      else
        aset "$1" yazi_id ""
        if [ -n "$conf" ]; then YAZI_CONFIG_HOME=$conf yazi "$2"; else yazi "$2"; fi
      fi ;;
    ranger)
      aset "$1" yazi_id ""
      conf=$(ranger_confdir "$1")
      if [ -n "$conf" ]; then ranger --confdir="$conf" "$2"; else ranger "$2"; fi ;;
    *)
      printf '\n  %sno file browser installed%s\n\n  yazi (recommended):  brew install yazi fd fzf ripgrep\n  or ranger:           brew install ranger\n\n  prefix %s: shell · prefix %s: diff\n' "$B" "$R" "$(mode_key shell)" "$(mode_key diff)"
      wait_key ;;
  esac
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
