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

sb_render() {
  local w now active id n=0 name st ts sm dir branch bgc mark icon col label age avail line xbtn
  now=$(date +%s)
  active=$(active_id)
  BUF="" LN=0 ACT=() IDS=()
  MAXLN=$((ROWS - 3))
  sb_line " ${C_ACC}${B}ccmux${R}${D}  sessions${R}" ""
  sb_line "" ""
  if [ "$HOV" = new ]; then sb_line "${BG_HOV} ${C_ACC}${B}+ new session" "new" "$BG_HOV"
  else sb_line " ${C_ACC}${B}+ new session${R}" "new"; fi
  sb_line "" ""
  for id in $(list_agents); do
    n=$((n + 1)); IDS[$n]=$id
    aread name "$id" name; aread st "$id" status; aread ts "$id" status_ts
    aread sm "$id" status_msg; aread dir "$id" dir; aread branch "$id" branch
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
  [ $n -eq 0 ] && sb_line " ${D}no sessions yet${R}" ""
  # footer, pinned to the bottom
  MAXLN=$ROWS
  while [ $LN -lt $((ROWS - 1)) ]; do sb_line "" ""; done
  sb_line " ${D}n${R} new ${D}x${R} kill ${D}r${R} rename ${D}⏎${R} open" ""
  printf '%s[H%s%s[J' "$E" "$BUF" "$E"
}

sb_sel_move() { # +1/-1
  [ "$NAG" -gt 0 ] || return
  local i idx=0
  for i in $(seq 1 "$NAG"); do [ "${IDS[$i]}" = "$SEL" ] && idx=$i; done
  idx=$((idx + $1))
  [ $idx -lt 1 ] && idx=1
  [ $idx -gt "$NAG" ] && idx=$NAG
  SEL=${IDS[$idx]}
}

sb_target() { # x y → TGT: r:ID (row) | x:ID (close button) | new | ""
  local act=${ACT[$2]}
  TGT=""
  case $act in
    a:*) if [ "$1" -ge $((COLS - 2)) ]; then TGT="x:${act#a:}"; else TGT="r:${act#a:}"; fi ;;
    s:*) TGT="r:${act#s:}" ;;
    new) TGT=new ;;
  esac
}

sb_click() { # x y
  local x=$1 act=${ACT[$2]}
  case $act in
    a:*) if [ "$x" -ge $((COLS - 2)) ]; then "$SELF" _confirm-kill "${act#a:}"; else SEL=${act#a:}; "$SELF" switch "$SEL"; fi ;;
    s:*) SEL=${act#s:}; "$SELF" switch "$SEL" ;;
    new) "$SELF" _prompt-new ;;
  esac
}

cmd_sidebar() {
  tui_init
  local tick=0 eofs=0 id d br a last="" draw=1
  SEL=""
  while :; do
    a=$(active_id)
    # cursor follows the active session whenever it changes
    if [ "$a" != "$last" ] || ! agent_exists "$SEL"; then SEL=$a; last=$a; fi
    [ $draw = 1 ] && sb_render
    draw=1
    read_event
    case $EV in
      move) hover_moved "$MX" "$MY"; sb_target "$MX" "$MY"; hover_to "$TGT" || draw=0; continue ;;
      leave) hover_to "" || draw=0; continue ;;
      timeout)
        hover_tick
        tick=$((tick + 1))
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
          "" | $'\r' | l | " ") [ -n "$SEL" ] && "$SELF" switch "$SEL" ;;
          n | +) "$SELF" _prompt-new ;;
          x | d) [ -n "$SEL" ] && "$SELF" _confirm-kill "$SEL" ;;
          r) [ -n "$SEL" ] && "$SELF" _prompt-rename "$SEL" ;;
          [1-9]) "$SELF" nth "$KEY" ;;
          *) mode_for_key "$KEY" && "$SELF" side "$MODE_REPLY" ;;
        esac ;;
    esac
  done
}
