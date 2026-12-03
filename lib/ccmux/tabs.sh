# ccmux: the tab bar above the right pane.
# shellcheck shell=bash

tb_render() {
  local active mode dir m lab pos=2 line=" " path col
  active=$(active_id)
  mode="" dir=""
  [ -n "$active" ] && { aread mode "$active" side_mode; aread dir "$active" dir; }
  TS=() TE=() TN=()
  for m in $MODES; do
    lab=$m
    if [ -z "$active" ]; then line="$line${D} $lab ${R}"
    elif [ "$m" = "$mode" ]; then line="$line${REV}${C_ACC}${B} $lab ${R}"
    elif [ "$HOV" = "t:$m" ]; then line="$line$(bg 238)$(fg 231) $lab ${R}"
    else line="$line $lab "; fi
    TS+=("$pos"); TE+=($((pos + ${#lab} + 1))); TN+=("$m")
    pos=$((pos + ${#lab} + 2))
    line="$line "; pos=$((pos + 1))
  done
  if [ -n "$dir" ]; then
    path=$(short_path "$dir")
    col=$((COLS - ${#path}))
    if [ $col -gt $((pos + 1)) ]; then line="$line${E}[${col}G${D}${path}${R}"; fi
  fi
  printf '%s[H%s[2K%s%s[J' "$E" "$E" "$line" "$E"
}

tb_target() { # x → TGT: t:MODE for a clickable (inactive) tab, else ""
  local i a mode
  TGT=""
  a=$(active_id); [ -n "$a" ] || return 0
  aread mode "$a" side_mode
  for i in "${!TN[@]}"; do
    if [ "$1" -ge "${TS[$i]}" ] && [ "$1" -le "${TE[$i]}" ] && [ "${TN[$i]}" != "$mode" ]; then TGT="t:${TN[$i]}"; fi
  done
}

cmd_tabs() {
  tui_init
  local i draw=1
  while :; do
    [ $draw = 1 ] && tb_render
    draw=1
    read_event
    case $EV in
      move) hover_moved "$MX" "$MY"; tb_target "$MX"; hover_to "$TGT" || draw=0 ;;
      timeout) hover_tick ;;
      leave) hover_to "" || draw=0 ;;
      click)
        for i in "${!TN[@]}"; do
          if [ "$MX" -ge "${TS[$i]}" ] && [ "$MX" -le "${TE[$i]}" ]; then "$SELF" side "${TN[$i]}"; fi
        done
        hover_to "" ;;
      key)
        mode_for_key "$KEY" && "$SELF" side "$MODE_REPLY" ;;
    esac
  done
}
