# ccmux: the sidebar (session list) TUI.
# shellcheck shell=bash

sb_line() { # text action [bg]  — bg paints the whole line
  LN=$((LN + 1))
  [ $LN -gt "$MAXLN" ] && { LN=$((LN - 1)); return; }
  ACT[$LN]=$2
  [ $LN -gt 1 ] && BUF="$BUF"$'\n'
  BUF="$BUF$R$3${E}[2K$1${E}[K$R"
}

fmt_age() {
  local s=$1
  if [ "$s" -lt 60 ]; then printf '%ss' "$s"
  elif [ "$s" -lt 3600 ]; then printf '%sm' $((s / 60))
  elif [ "$s" -lt 86400 ]; then printf '%sh' $((s / 3600))
  else printf '%sd' $((s / 86400)); fi
}

age_to() { # VAR seconds — fmt_age without a subshell
  local s=$2 __v
  if [ "$s" -lt 60 ]; then __v="${s}s"
  elif [ "$s" -lt 3600 ]; then __v="$((s / 60))m"
  elif [ "$s" -lt 86400 ]; then __v="$((s / 3600))h"
  else __v="$((s / 86400))d"; fi
  eval "$1=\$__v"
}

ellipsis() { # VAR text width — cut to width, marking the cut with …
  local __s=$2 __w=$3
  [ "$__w" -lt 1 ] && __s="" || { [ ${#__s} -gt "$__w" ] && __s="${__s:0:$((__w - 1))}…"; }
  eval "$1=\$__s"
}

# Past conversations from $STATE/history (history.sh) → HS_TS HS_SID HS_DIR HS_TITLE.
# Ones whose directory is gone can't be resumed, so they aren't listed.
sb_load_history() {
  local ts sid dir title f n=0 tab
  tab=$(printf '\t')
  HS_TS=() HS_SID=() HS_DIR=() HS_TITLE=() HS_RUN=" " HS_BG=" "
  if [ -f "$STATE/history_running" ]; then
    while IFS="$tab" read -r sid title f; do
      HS_RUN="$HS_RUN$sid "
      [ "$title" = background ] && HS_BG="$HS_BG$sid "
    done <"$STATE/history_running"
  fi
  [ -f "$STATE/history" ] || return 0
  while IFS="$tab" read -r ts sid dir title f; do
    [ -d "$dir" ] || continue
    n=$((n + 1))
    HS_TS[$n]=$ts HS_SID[$n]=$sid HS_DIR[$n]=$dir HS_TITLE[$n]=$title
  done <"$STATE/history"
}

hv_line() { # text action bg — one line of the history, before scrolling
  VN=$((VN + 1)); VT[$VN]=$1 VA[$VN]=$2 VB[$VN]=$3
}

# sb_history N_SESSIONS " live sids " — appends the history section to the sidebar.
#   ▎Slow computer performance…     title; › and bold when selected
#     ~ · 11m                read   project · age, and the read button
# Sets HN (entries listed) and adds them to SELS after the N sessions.
sb_history() {
  local n=$1 live=$2 i sid group g ts title proj age bgc mark tcol rcol line w room sel=0 first=0 lastl bg
  local now midnight hms
  HN=0 VN=0 VT=() VA=() VB=()
  hms=$(date '+%s %H %M %S')
  # shellcheck disable=SC2086
  set -- $hms
  now=$1 midnight=$(( $1 - 10#$2 * 3600 - 10#$3 * 60 - 10#$4 ))
  group=""
  i=0
  while [ $i -lt ${#HS_SID[@]} ]; do
    i=$((i + 1)) sid=${HS_SID[$i]} ts=${HS_TS[$i]:-$now}
    case $live in *" $sid "*) continue ;; esac
    HN=$((HN + 1)); SELS[$((n + HN))]="h:$sid"
    if [ "$ts" -ge $midnight ]; then g=TODAY
    elif [ "$ts" -ge $((midnight - 86400)) ]; then g=YESTERDAY
    elif [ "$ts" -ge $((midnight - 6 * 86400)) ]; then g="THIS WEEK"
    else g=OLDER; fi
    if [ "$g" != "$group" ]; then
      [ -n "$group" ] && hv_line "" "" ""
      hv_line " ${D}${g}${R}" "" ""
      group=$g
    fi
    bgc="" mark=" " tcol="${E}[38;5;250m" rcol="${E}[38;5;238m"
    if [ "$HOV" = "hr:$sid" ] || [ "$HOV" = "hp:$sid" ]; then bgc=$BG_HOV rcol=$C_IDLE; fi
    if [ "$SEL" = "h:$sid" ]; then mark="${C_ACC}▎" tcol="${E}[38;5;255m${B}" rcol=$C_IDLE sel=$((VN + 1)); fi
    [ "$HOV" = "hp:$sid" ] && rcol="${C_ACC}${B}"
    ellipsis title "${HS_TITLE[$i]}" $((COLS - 3))
    hv_line "${bgc}${mark}${R}${bgc} ${tcol}${title}" "h:$sid" "$bgc"
    if [ "${HS_DIR[$i]}" = "$HOME" ]; then proj="~"; else proj=${HS_DIR[$i]##*/}; fi
    # still running: in the background, or perhaps in another terminal (history_kind)
    case $HS_RUN in *" $sid "*) ts=$now ;; esac
    case $HS_BG in *" $sid "*) bg=1 ;; *) bg=0 ;; esac
    if [ $bg = 1 ]; then
      ellipsis proj "$proj" $((COLS - 24))
      line="${bgc}   ${C_IDLE}${proj}${R}${bgc} ${C_RUN}● background${R}${bgc}"
    elif [ $((now - ts)) -lt $HISTORY_ACTIVE_SECS ]; then
      ellipsis proj "$proj" $((COLS - 20))
      line="${bgc}   ${C_IDLE}${proj}${R}${bgc} ${C_RUN}● active${R}${bgc}"
    else
      age_to age $((now - ts))
      ellipsis proj "$proj" $((COLS - 14 - ${#age}))
      line="${bgc}   ${C_IDLE}${proj}${R}${bgc}${D} · ${age}${R}${bgc}"
    fi
    [ $COLS -ge 16 ] && line="$line${E}[$((COLS - 5))G${rcol}read"
    hv_line "$line" "H:$sid" "$bgc"
  done
  [ $HN -gt 0 ] || return 0

  room=$((MAXLN - LN - 1)) # minus the header line
  [ $room -ge 2 ] || return 0
  # keep the selected entry (and its group label when it starts the group) in view
  if [ $sel -gt 0 ]; then
    first=$sel
    [ $first -gt 1 ] && [ -z "${VA[$((first - 1))]}" ] && [ -n "${VT[$((first - 1))]}" ] && first=$((first - 1))
    [ $first -le "$HOFF" ] && HOFF=$((first - 1))
    [ $((sel + 2)) -gt $((HOFF + room)) ] && HOFF=$((sel + 2 - room))
  fi
  [ "$HOFF" -gt $((VN - room)) ] && HOFF=$((VN - room))
  [ "$HOFF" -lt 0 ] && HOFF=0

  line=" ${C_IDLE}${B}history${R} ${E}[38;5;238m"
  w=$((COLS - 10))
  if [ $VN -gt $room ]; then
    local more="" up=$HOFF down=$((VN - HOFF - room))
    [ $up -gt 0 ] && more="↑"
    [ $down -gt 0 ] && more="$more↓"
    w=$((w - ${#more} - 1))
  fi
  while [ $w -gt 0 ]; do line="$line─"; w=$((w - 1)); done
  [ -n "${more:-}" ] && line="$line ${C_IDLE}${more}"
  sb_line "$line" ""
  lastl=$((HOFF + room)); [ $lastl -gt $VN ] && lastl=$VN
  i=$HOFF
  while [ $i -lt $lastl ]; do
    i=$((i + 1))
    sb_line "${VT[$i]}" "${VA[$i]}" "${VB[$i]}"
  done
}

sb_render() {
  local w now active id n=0 name st ts sm dir branch bgc mark icon col label age avail line xbtn
  local live=" " sid hn=0
  now=$(date +%s)
  active=$(active_id)
  BUF="" LN=0 ACT=() IDS=() SELS=()
  MAXLN=$((ROWS - 3))
  sb_line " ${C_ACC}${B}ccmux${R}${D}  sessions${R}" ""
  sb_line "" ""
  if [ "$HOV" = new ]; then sb_line "${BG_HOV} ${C_ACC}${B}+ new session" "new" "$BG_HOV"
  else sb_line " ${C_ACC}${B}+ new session${R}" "new"; fi
  sb_line "" ""
  for id in $(list_agents); do
    n=$((n + 1)); IDS[$n]=$id SELS[$n]=$id
    aread name "$id" name; aread st "$id" status; aread ts "$id" status_ts
    aread sm "$id" status_msg; aread dir "$id" dir; aread branch "$id" branch
    aread sid "$id" session_id; [ -n "$sid" ] && live="$live$sid "
    age=$(fmt_age $((now - ${ts:-$now})))
    status_style "$st"
    col=$ST_COL icon=$ST_ICON label=$ST_LABEL
    [ "$st" = running ] && icon=${SPIN[$((now % 10))]}
    bgc="" mark=" " xbtn="${D}✕"
    if [ "$id" = "$active" ]; then bgc=$BG_ACT; mark="${C_ACC}❯"
    elif [ "$st" = waiting ] && [ $((now % 2)) = 0 ]; then bgc=$BG_ALERT
    elif [ "$HOV" = "r:$id" ] || [ "$HOV" = "x:$id" ]; then bgc=$BG_HOV
    fi
    [ "$HOV" = "x:$id" ] && xbtn="${C_WAIT}${B}✕"
    [ "$id" = "$SEL" ] && [ "$id" != "$active" ] && mark="${C_IDLE}›"
    w=$((COLS - 7)); [ $w -lt 0 ] && w=0  # a negative substring length is fatal in bash
    name=${name:0:$w}
    sb_line "${bgc}${mark}${R}${bgc}${D}${n}${R}${bgc} ${B}${name}${R}${bgc}${E}[$((COLS - 1))G${xbtn}" "a:$id" "$bgc"
    avail=$((COLS - 9 - ${#label} - ${#age}))
    line="${bgc}   ${col}${icon} ${label}${R}${bgc}${D}  ${age}"
    if [ $avail -gt 2 ] && [ -n "$branch" ]; then line="$line  ${branch:0:$avail}"; fi
    sb_line "$line" "s:$id" "$bgc"
    if [ "$st" = waiting ] && [ -n "$sm" ] && [ $COLS -gt 4 ]; then sb_line "${bgc}   ${C_WAIT}${sm:0:$((COLS - 4))}" "s:$id" "$bgc"; fi
    sb_line "" ""
  done
  NAG=$n
  [ $n -eq 0 ] && { sb_line " ${D}no sessions yet${R}" ""; sb_line "" ""; }

  # History: past conversations not open above, grouped by day, two lines each,
  # scrolled so the selection stays in view.
  sb_history "$n" "$live"
  hn=$HN
  NSEL=$((n + hn))
  # footer, pinned to the bottom
  MAXLN=$ROWS
  while [ $LN -lt $((ROWS - 1)) ]; do sb_line "" ""; done
  case $SEL in
    h:*) sb_line " ${D}⏎${R} resume ${D}p${R} read ${D}n${R} new" "" ;;
    *) sb_line " ${D}n${R} new ${D}x${R} kill ${D}r${R} rename ${D}⏎${R} open" "" ;;
  esac
  printf '%s[H%s%s[J' "$E" "$BUF" "$E"
}

sb_sel_move() { # +1/-1 over the sessions, then the history
  [ "${NSEL:-0}" -gt 0 ] || return
  local i=0 idx=0
  while [ $i -lt "$NSEL" ]; do i=$((i + 1)); [ "${SELS[$i]}" = "$SEL" ] && idx=$i; done
  idx=$((idx + $1))
  [ $idx -lt 1 ] && idx=1
  [ $idx -gt "$NSEL" ] && idx=$NSEL
  SEL=${SELS[$idx]}
}

sb_sel_valid() {
  case $SEL in
    h:*) case " ${SELS[*]} " in *" $SEL "*) return 0 ;; esac; return 1 ;;
    *) agent_exists "$SEL" ;;
  esac
}

sb_open() { # the selected session or past conversation
  case $SEL in
    "") ;;
    h:*) "$SELF" _open-past "${SEL#h:}" ;;
    *) "$SELF" switch "$SEL" ;;
  esac
}

sb_target() { # x y → TGT: r:ID (row) | x:ID (close button) | hr:SID (resume) | hp:SID (read) | new | ""
  local act=${ACT[$2]}
  TGT=""
  case $act in
    a:*) if [ "$1" -ge $((COLS - 2)) ]; then TGT="x:${act#a:}"; else TGT="r:${act#a:}"; fi ;;
    s:*) TGT="r:${act#s:}" ;;
    h:*) TGT="hr:${act#h:}" ;;
    H:*) if [ "$1" -ge $((COLS - 6)) ]; then TGT="hp:${act#H:}"; else TGT="hr:${act#H:}"; fi ;;
    new) TGT=new ;;
  esac
}

sb_click() { # x y
  local x=$1 act=${ACT[$2]}
  case $act in
    a:*) if [ "$x" -ge $((COLS - 2)) ]; then "$SELF" _confirm-kill "${act#a:}"; else SEL=${act#a:}; "$SELF" switch "$SEL"; fi ;;
    s:*) SEL=${act#s:}; "$SELF" switch "$SEL" ;;
    h:* | H:*) SEL=h:${act#?:}
      if [ "${act%%:*}" = H ] && [ "$x" -ge $((COLS - 6)) ]; then "$SELF" _read-popup "${SEL#h:}"; else "$SELF" _open-past "${SEL#h:}"; fi ;;
    new) "$SELF" _prompt-new ;;
  esac
}

cmd_sidebar() {
  tui_init
  local tick=0 eofs=0 id d br a last="" draw=1
  SEL="" HOFF=0 NSEL=0 SELS=()
  "$SELF" _history-scan >/dev/null 2>&1 &
  while :; do
    a=$(active_id)
    # cursor follows the active session whenever it changes
    if [ "$a" != "$last" ] || ! sb_sel_valid; then SEL=$a; last=$a; fi
    [ $draw = 1 ] && sb_render
    draw=1
    read_event
    case $EV in
      move) hover_moved "$MX" "$MY"; sb_target "$MX" "$MY"; hover_to "$TGT" || draw=0; continue ;;
      leave) hover_to "" || draw=0; continue ;;
      timeout)
        hover_tick
        tick=$((tick + 1))
        sb_load_history
        [ $((tick % 30)) = 0 ] && { "$SELF" _history-scan >/dev/null 2>&1 & }
        if [ $((tick % 5)) = 0 ]; then
          prune_dead
          for id in $(list_agents); do
            aread d "$id" dir
            br=$(git -C "$d" symbolic-ref --short -q HEAD 2>/dev/null)
            [ "$br" = "$(aget "$id" branch)" ] || aset "$id" branch "$br"
          done
        fi
        continue ;;
      intr) eofs=$((eofs + 1)); [ $eofs -gt 20 ] && { sleep 1; eofs=0; }; continue ;;
    esac
    eofs=0
    case $EV in
      up | wheelup) sb_sel_move -1 ;;
      down | wheeldown) sb_sel_move 1 ;;
      click) sb_click "$MX" "$MY" ;;
      key)
        case $KEY in
          j) sb_sel_move 1 ;;
          k) sb_sel_move -1 ;;
          "" | $'\r' | l | " ") sb_open ;;
          n | +) "$SELF" _prompt-new ;;
          p) case $SEL in h:*) "$SELF" _read-popup "${SEL#h:}" ;; esac ;;
          x | d) case $SEL in "" | h:*) ;; *) "$SELF" _confirm-kill "$SEL" ;; esac ;;
          r) case $SEL in "" | h:*) ;; *) "$SELF" _prompt-rename "$SEL" ;; esac ;;
          [1-9]) "$SELF" nth "$KEY" ;;
          *) mode_for_key "$KEY" && "$SELF" side "$MODE_REPLY" ;;
        esac ;;
    esac
  done
}
