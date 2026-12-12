# Sourced by the draft tests (#96): a small model of Claude Code's input box
# behind the fake tmux, driven by FAKE_ON_SEND / FAKE_ON_CAPTURE, so a hook's
# keys change the screen the way the spike saw Claude Code 2.1.336 do it:
#   C-s      a draft goes to the one-slot stash and the box empties; on an
#            empty box it pops the stash back
#   C-u      clears the last row, or removes an empty last row (N rows: 2N-1)
#   -l text  appends to the last row; a CR submits the box (logged to
#            $CC/submitted); a submitted /compact pops the stash at once
#            when $CC/busy exists (queued while busy)
# The box is $CC/rows (one row per line), the stash $CC/stash. Knobs (files in
# $CC): hint (a line drawn right above the top border), more (text added to the
# bottom border), cursor-off (the cursor sits this many characters before the
# end of the last row: C-u keeps what is after it, C-e moves it to the end),
# cs-noop / cu-noop (the key does nothing, as with a dialog
# open), before-cs (text the user types right before C-s acts), after-cu (text
# the user types right after C-u), dialog (a permission dialog is open, drawn
# the way Claude Code 2.1.346 does: above the box with a "Send or clear your
# message to answer" line when the box holds text, in place of the whole input
# area when it is empty), on-capture (a script run before each capture,
# with $CC/ncap counting captures). A key sent while dialog is set is logged to
# $CC/violations. cc_draw writes the screen and the cursor
# into $FAKE_SCREEN_DIR for pane %3.
CC="$T/cc"; mkdir -p "$CC" "$T/screens"
export CC FAKE_SCREEN_DIR="$T/screens"
cat > "$T/cc.sh" <<'CCEOF'
#!/usr/bin/env bash
RULE='────────────────────────────────────────' NB=$'\xc2\xa0'
draw() {
  local -a rows=() lines=('● output'); local r y x last
  [ -s "$CC/rows" ] && mapfile -t rows < "$CC/rows"
  if [ -e "$CC/dialog" ] && [ "${#rows[@]}" = 0 ]; then
    lines+=(' Bash command' ' Do you want to proceed?' ' ❯ 1. Yes' '   2. No' ' tab to amend · esc to cancel')
    printf '%s\n' "${lines[@]}" > "$FAKE_SCREEN_DIR/%3"; printf '1 6 0\n' > "$FAKE_SCREEN_DIR/%3.cursor"; return
  fi
  if [ -e "$CC/dialog" ]; then
    lines=('● output' ' Do you want to proceed?' '   1. Yes' '  Send or clear your message to answer · ctrl+s to stash')
  elif [ -e "$CC/hint" ]; then lines+=("$(cat "$CC/hint")"); else lines+=(''); fi
  lines+=("$RULE")
  if [ "${#rows[@]}" = 0 ]; then lines+=("❯$NB"); y=$((${#lines[@]} - 1)); x=2
  else
    lines+=("❯$NB${rows[0]}")
    for r in "${rows[@]:1}"; do lines+=("  $r"); done
    y=$((${#lines[@]} - 1)); last="${rows[-1]}"; x=$((2 + ${#last} - $(cat "$CC/cursor-off" 2>/dev/null || echo 0)))
  fi
  if [ -e "$CC/more" ]; then lines+=("$RULE $(cat "$CC/more") ─"); else lines+=("$RULE"); fi
  lines+=('  ? for shortcuts')
  printf '%s\n' "${lines[@]}" > "$FAKE_SCREEN_DIR/%3"
  printf '%s %s 0\n' "$x" "$y" > "$FAKE_SCREEN_DIR/%3.cursor"
}
append() {  # text: appended to the last row
  local -a rows=()
  [ -s "$CC/rows" ] && mapfile -t rows < "$CC/rows"
  [ "${#rows[@]}" = 0 ] && rows=('')
  rows[-1]+="$1"
  printf '%s\n' "${rows[@]}" > "$CC/rows"
}
case "$1" in
  draw) draw; exit 0 ;;
  capture)
    n=$(( $(cat "$CC/ncap" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$CC/ncap"
    [ -e "$CC/on-capture" ] && bash "$CC/on-capture" "$n"
    exit 0 ;;
esac
shift  # the fake tmux subcommand and its arguments follow
[ "$1" = send-keys ] || exit 0
shift
lit=0 keys=()
while [ $# -gt 0 ]; do
  case "$1" in -l) lit=1 ;; -t) shift ;; *) keys+=("$1") ;; esac
  shift
done
if [ "$lit" = 1 ]; then
  t="${keys[-1]}"
  [ -e "$CC/dialog" ] && echo "typed while a dialog is open: $t" >> "$CC/violations"
  if [ "$t" = $'\r' ]; then
    cat "$CC/rows" >> "$CC/submitted" 2>/dev/null; echo '<CR>' >> "$CC/submitted"
    if head -n1 "$CC/rows" 2>/dev/null | grep -q '^/compact' && [ -e "$CC/busy" ] && [ -e "$CC/stash" ]; then
      mv "$CC/stash" "$CC/rows"
    else
      : > "$CC/rows"
    fi
  elif [ ! -e "$CC/dialog" ]; then  # (an open dialog drops typed text)
    append "$t"
  fi
  draw; exit 0
fi
for k in "${keys[@]}"; do
  case "$k" in
    C-s)
      [ -e "$CC/dialog" ] && echo "C-s while a dialog is open" >> "$CC/violations"
      [ -e "$CC/cs-noop" ] && continue
      [ -e "$CC/before-cs" ] && { append "$(cat "$CC/before-cs")"; rm -f "$CC/before-cs"; }
      if [ -s "$CC/rows" ]; then mv "$CC/rows" "$CC/stash"; : > "$CC/rows"
      elif [ -e "$CC/stash" ]; then mv "$CC/stash" "$CC/rows"; fi ;;
    C-e) rm -f "$CC/cursor-off" ;;
    C-u)
      [ -e "$CC/cu-noop" ] && continue
      mapfile -t rows < "$CC/rows"
      off="$(cat "$CC/cursor-off" 2>/dev/null || echo 0)"
      if [ "$off" -gt 0 ] && [ "${#rows[@]}" -gt 0 ]; then
        # the cursor is mid-row: only what is before it goes, the tail stays (and the cursor is at its start)
        rows[-1]="${rows[-1]: -$off}"; printf '%s\n' "${rows[@]}" > "$CC/rows"; echo "${#rows[-1]}" > "$CC/cursor-off"
        continue
      fi
      [ -s "$CC/cursor-off" ] && [ "$(cat "$CC/cursor-off")" != 0 ] && continue
      if [ "${#rows[@]}" -gt 0 ]; then
        if [ -n "${rows[-1]}" ]; then rows[-1]=''; elif [ "${#rows[@]}" -gt 1 ]; then unset 'rows[-1]'; fi
      fi
      if [ "${#rows[@]}" = 1 ] && [ -z "${rows[0]}" ]; then : > "$CC/rows"; else printf '%s\n' "${rows[@]}" > "$CC/rows"; fi ;;
  esac
done
case " ${keys[*]} " in *' C-u '*) [ -e "$CC/after-cu" ] && { append "$(cat "$CC/after-cu")"; rm -f "$CC/after-cu"; } ;; esac
draw
CCEOF
export FAKE_ON_SEND="bash '$T/cc.sh' send \"\$@\"" FAKE_ON_CAPTURE="bash '$T/cc.sh' capture"
# cc_reset [row...]: a fresh model with these rows in the box, no knobs
cc_reset() { rm -rf "$CC"; mkdir -p "$CC"; : > "$CC/rows"; [ $# -gt 0 ] && printf '%s\n' "$@" > "$CC/rows"; cc_draw; }
cc_draw() { bash "$T/cc.sh" draw; }
cc_rows() { cat "$CC/rows" 2>/dev/null; }
cc_stash() { cat "$CC/stash" 2>/dev/null; }
