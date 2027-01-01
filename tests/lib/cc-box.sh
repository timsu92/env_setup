# Sourced by the draft tests (#96): a small model of Claude Code's input box
# behind the fake tmux, driven by FAKE_ON_SEND / FAKE_ON_CAPTURE, so a hook's
# keys change the screen the way the spike saw Claude Code 2.1.336 do it:
#   C-s      a draft goes to the one-slot stash and the box empties; on an
#            empty box it pops the stash back, the stash hint going with it
#   C-u      clears the last row, or removes an empty last row (N rows: 2N-1)
#   -l text  appends to the last row; a CR submits the box (logged to
#            $CC/submitted); a /compact submitted while $CC/busy exists is
#            queued behind the turn (drawn as the queued knob below) and
#            pops the stash at once, the stash hint ($CC/hint) going with it
#            until the next Ctrl+S stashes something (#102, Claude Code 2.1.346)
# The box is $CC/rows (one row per line), the stash $CC/stash. Knobs (files in
# $CC): hint (a line drawn right above the top border), more (text added to the
# bottom border), cursor-off (the cursor sits this many characters before the
# end of the last row) or cursor-row/cursor-col (its row and column; C-u
# deletes what is before it in its row, or at column 0 joins the row to the one
# above, C-e goes to the end of the row, Down/Up one row down/up; Up on the first
# row or Down on the last one is logged to $CC/violations: it would leave the box),
# cs-noop / cu-noop (the key does nothing, as with a dialog
# open), before-cs (text the user types right before C-s acts), after-cu (text
# the user types right after C-u), dialog (a permission dialog is open, drawn
# the way Claude Code 2.1.346 does: above the box with a "Send or clear your
# message to answer" line when the box holds text, in place of the whole input
# area when it is empty), queued (a message the user sent is queued, the file
# holds its text: drawn above the box with Claude Code 2.1.346's `⎿  Queued ·`
# line, and an empty box shows `Press up to edit queued messages`, cursor at
# column 2; #101), copy-mode (the pane is in tmux's copy mode: the cursor
# query says pane_in_mode 1; `send-keys -X cancel` leaves it, and any other key or
# typed text goes to copy mode, logged to $CC/eaten, as tmux does; the file's text, when there is some,
# is the pane's answer to the copy mode query after pane_in_mode, e.g. `copy-mode|0|4|26|0||||`, so a test
# moves the copy mode cursor by writing it and drawing), mode-stuck (a mode
# such as clock-mode that `-X cancel` cannot leave), view (the most rows the box
# shows, 10 in Claude Code 2.1.346 at 30 lines: a taller box shows rows top..top+view-1
# with top = clamp(cursor row - view/2, 0, rows - view), as measured, `─── ↑ N more`
# on the top border and `─── ↓ M more` on the bottom one, and a first row shown that
# is not the first row indented like a continuation row), placeholder (the grey
# suggestion an empty box shows, cursor at column 2, until text is typed),
# before-cu (text the user types right before the next C-u acts: it lands in the
# row that C-u clears), after-cu-edit (`<row> <text>`: right after the next C-u,
# the user adds the text to that row, 0-based, and the cursor stays where it was),
# after-cu-cursor (`<n> <col>`: right after the n-th C-u the cursor goes to that
# column of its row),
# on-capture (a script run before each capture,
# with $CC/ncap counting captures). A key sent while dialog is set is logged to
# $CC/violations. cc_draw writes the screen and the cursor
# into $FAKE_SCREEN_DIR for pane $CC_PANE (default %3).
# Pastes (#99, spike E4/E5/E11, Claude Code 2.1.346): `paste-buffer -p` is one
# bracketed paste, inserted at the end of the box without a submit; without
# the markers every newline submits like a CR. A bracketed paste with 3 or more
# newlines shows as `[Pasted text #N +M lines]` (M = its newlines), a single
# line over 800 characters as `[Pasted text #N]`, with the footer `paste again
# to expand`; the text behind placeholder N is $CC/pastes/N. Pasting the same
# text again while its placeholder is in the box expands it in place.
# cc_pasted <N> <text> registers a placeholder the test put into the rows itself. A bracketed paste
# of a line of $CC/images (an image file's path) shows as `[Image #N]`, numbered with the pastes, and the
# path is logged to $CC/pasted-images; with the knob image-late it shows only at the next capture (Claude
# Code reads the file first). M-Enter starts a new row. With the knob type-late a typed text shows only its first
# half until the next capture, and text typed before that is logged to $CC/violations.
CC="$T/cc"; mkdir -p "$CC" "$T/screens"
# (CC_JQ: the model's own jq, found here, so a row can run a hook whose PATH has none)
export CC FAKE_SCREEN_DIR="$T/screens" CC_JQ="$(command -v jq)"
cat > "$T/cc.sh" <<'CCEOF'
#!/usr/bin/env bash
RULE='────────────────────────────────────────' NB=$'\xc2\xa0'
# put <line...>: the screen, replaced whole (a capture never sees half of it)
put() { local f="$FAKE_SCREEN_DIR/${CC_PANE:-%3}"; printf '%s\n' "$@" > "$f.$$"; mv -f "$f.$$" "$f"; }
putc() { local f="$FAKE_SCREEN_DIR/${CC_PANE:-%3}.cursor"; printf '%s %s %s\n' "$@" > "$f.$$"; mv -f "$f.$$" "$f"; }
draw() {
  local -a rows=() lines=('● output'); local r y x last
  [ -s "$CC/rows" ] && mapfile -t rows < "$CC/rows"
  if [ -e "$CC/queued" ]; then
    local q p='❯ '
    while IFS= read -r q || [ -n "$q" ]; do lines+=("$p$q"); p="  "; done < "$CC/queued"
    lines+=('  ⎿  Queued · ctrl+x ctrl+s to send now')
  fi
  if [ -e "$CC/dialog" ] && [ "${#rows[@]}" = 0 ]; then
    lines+=(' Bash command' ' Do you want to proceed?' ' ❯ 1. Yes' '   2. No' ' tab to amend · esc to cancel')
    put "${lines[@]}"; putc 1 6 0; return
  fi
  if [ -e "$CC/dialog" ]; then
    # (as in the 2.1.346 captures: the Send line, then a blank line, or the stash hint when there is one)
    lines=('● output' ' Do you want to proceed?' '   1. Yes' '' '  Send or clear your message to answer · ctrl+s to stash')
    if [ -e "$CC/hint" ]; then lines+=("$(cat "$CC/hint")"); else lines+=(''); fi
  elif [ -e "$CC/hint" ]; then lines+=("$(cat "$CC/hint")"); else lines+=(''); fi
  lines+=("$RULE")
  local n top=0 h cr below=0 shown
  n=${#rows[@]} h="$(cat "$CC/view" 2>/dev/null)"; [ -n "$h" ] || h=$n
  cr="$(cat "$CC/cursor-row" 2>/dev/null)"; [ -n "$cr" ] || cr=$((n - 1))
  if [ "$n" -gt "$h" ]; then
    top=$((cr - h / 2)); [ "$top" -le $((n - h)) ] || top=$((n - h)); [ "$top" -ge 0 ] || top=0
    below=$((n - h - top))
  fi
  if [ "$top" -gt 0 ]; then lines[-1]="─── ↑ $top more $RULE"; fi
  if [ "${#rows[@]}" = 0 ]; then
    if [ -e "$CC/queued" ]; then lines+=("❯${NB}Press up to edit queued messages")
    elif [ -e "$CC/placeholder" ]; then lines+=("❯$NB$(cat "$CC/placeholder")")
    else lines+=("❯$NB"); fi
    y=$((${#lines[@]} - 1)); x=2
  else
    shown=("${rows[@]:top:h}")
    if [ "$top" = 0 ]; then lines+=("❯$NB${shown[0]}"); else lines+=("  ${shown[0]}"); fi
    for r in "${shown[@]:1}"; do lines+=("  $r"); done
    y=$((${#lines[@]} - 1)); last="${rows[-1]}"; x=$((2 + ${#last} - $(cat "$CC/cursor-off" 2>/dev/null || echo 0)))
    if [ -e "$CC/cursor-row" ]; then
      y=$((${#lines[@]} - ${#shown[@]} + cr - top)); x=$((2 + $(cat "$CC/cursor-col")))
    fi
  fi
  if [ "$below" -gt 0 ]; then lines+=("─── ↓ $below more $RULE")
  elif [ -e "$CC/more" ]; then lines+=("$RULE $(cat "$CC/more") ─"); else lines+=("$RULE"); fi
  # (a bash match, not a grep: draw runs on every key and capture)
  if [[ "${rows[*]}" == *'[Pasted text #'* ]]; then lines+=('  paste again to expand'); else lines+=('  ? for shortcuts'); fi
  put "${lines[@]}"
  putc "$x" "$y" "$([ -e "$CC/copy-mode" ] || [ -e "$CC/mode-stuck" ] && echo 1 || echo 0)"
  putcopy
}
# putcopy: the pane's answer to the copy mode query (the fake tmux's .copy file): the copy-mode knob's text,
# clock-mode's for mode-stuck, the fake's default otherwise
putcopy() {
  local f="$FAKE_SCREEN_DIR/${CC_PANE:-%3}.copy"
  if [ -s "$CC/copy-mode" ]; then cat "$CC/copy-mode" > "$f.$$"
  elif [ -e "$CC/mode-stuck" ]; then printf 'clock-mode||||||||\n' > "$f.$$"
  else rm -f "$f"; return 0; fi
  mv -f "$f.$$" "$f"
}
# paste <file> <bracketed 0|1>: the file's text pasted at the end of the box (see the header)
paste() {
  local f="$1" br="$2" t nl k id done=0 pre post i
  local -a rows=() parts=() out=()
  t="$(cat "$f"; printf x)"; t="${t%x}"
  if [ -e "$CC/dialog" ]; then echo "pasted while a dialog is open: $t" >> "$CC/violations"; return; fi
  if [ "$br" = 0 ]; then
    while [[ "$t" == *$'\n'* ]]; do
      append "${t%%$'\n'*}"; t="${t#*$'\n'}"
      cat "$CC/rows" >> "$CC/submitted"; echo '<CR>' >> "$CC/submitted"; : > "$CC/rows"
    done
    [ -z "$t" ] || append "$t"
    return
  fi
  # an image file's path (listed in $CC/images) becomes `[Image #N]`, numbered with the pastes
  if [ -e "$CC/images" ] && grep -qxF -- "$t" "$CC/images"; then
    k=$(( $(cat "$CC/paste-n" 2>/dev/null || echo 0) + 1 )); echo "$k" > "$CC/paste-n"
    printf '%s\n' "$t" >> "$CC/pasted-images"
    if [ -e "$CC/image-late" ]; then echo "[Image #$k]" > "$CC/late"; else append "[Image #$k]"; fi
    return
  fi
  [ -s "$CC/rows" ] && mapfile -t rows < "$CC/rows"
  mkdir -p "$CC/pastes"
  # the same text again: its placeholder in the box is replaced by the text
  for id in $(ls "$CC/pastes" 2>/dev/null | sort -n); do
    cmp -s "$f" "$CC/pastes/$id" || continue
    for ((i = 0; i < ${#rows[@]}; i++)); do
      [[ "${rows[i]}" == *"[Pasted text #$id"[]\ ]* ]] || continue
      pre="${rows[i]%%"[Pasted text #$id"*}"; post="${rows[i]#*"[Pasted text #$id"}"; post="${post#*]}"
      mapfile -t parts < <(printf '%s\n' "$t")
      parts[0]="$pre${parts[0]}"; parts[-1]+="$post"
      out=("${rows[@]:0:i}" "${parts[@]}" "${rows[@]:i+1}")
      printf '%s\n' "${out[@]}" > "$CC/rows"; rm -f "$CC/cursor-row" "$CC/cursor-col"
      done=1; break 2
    done
  done
  [ "$done" = 1 ] && return
  nl="${t//[!$'\n']/}"; nl=${#nl}
  if [ "$nl" -ge 3 ] || { [ "$nl" = 0 ] && [ "${#t}" -gt 800 ]; }; then
    k=$(( $(cat "$CC/paste-n" 2>/dev/null || echo 0) + 1 )); echo "$k" > "$CC/paste-n"
    cp "$f" "$CC/pastes/$k"
    if [ "$nl" = 0 ]; then append "[Pasted text #$k]"; else append "[Pasted text #$k +$nl lines]"; fi
    return
  fi
  mapfile -t parts < <(printf '%s\n' "$t")
  append "${parts[0]}"
  [ "${#parts[@]}" -gt 1 ] && printf '%s\n' "${parts[@]:1}" >> "$CC/rows"
  rm -f "$CC/cursor-row" "$CC/cursor-col"
}
append() {  # text: appended to the last row
  local -a rows=()
  rm -f "$CC/placeholder" "$CC/goal-col"
  [ -s "$CC/rows" ] && mapfile -t rows < "$CC/rows"
  [ "${#rows[@]}" = 0 ] && rows=('')
  rows[-1]+="$1"
  printf '%s\n' "${rows[@]}" > "$CC/rows"; rm -f "$CC/cursor-row" "$CC/cursor-col"
}
pending() { compgen -G "$CC/pending.*" >/dev/null; }
# submit_prompt: with $CC/hook (line 1 the entry hook, run as `/bin/sh -c <line 1>` by the stand-in claude $CC_HOST_PID, line 2 the transcript path, line 3 the session id, sess1
# when absent), a submitted prompt runs the hook in the background as Claude Code does (spec F spikes): while
# a turn runs ($CC/busy) or another
# prompt's hook is still running, the prompt is queued and the box empties. The stash comes back into the
# box (its hint goes) when the submit is accepted: at once when no turn runs (also when it is queued behind
# another prompt's hook), and once its own hook lets it through while a turn runs (2.1.353, about 0.1 s after
# the Enter: spike 2026-12-21); a prompt its hook blocks while a turn runs brings nothing back. A block puts
# the prompt back after what the box holds then (a newline between), a pass logs it to $CC/sent (it reached
# the model). Knobs: hook-delay (the next submitted prompt's hook gets its input this many seconds late, so it acts that
# much later), hook-hold (while it is there, no prompt's hook gets its input), hook-late (line 1 seconds, line 2 a text: the same for the hook of a prompt that is exactly that text, and late-started is
# made when its hook starts, after the tmux call that pressed Enter), hook-block (a
# prompt that is exactly this file's text is blocked by some other hook at once: it stays in the box as it
# was, no stash comes back, and the entry hook does not run), hook-early (line 1 seconds, line 2 a text: the hook of a
# prompt that is exactly that text starts at once, and the tmux call that pressed Enter comes back that much later).
pop_stash() { mv "$CC/stash" "$CC/rows"; [ -e "$CC/hint" ] && mv "$CC/hint" "$CC/hint-off"; return 0; }
# send_callers: this model script and the fake tmux call above it that ran it (the pids, nearest first)
send_callers() {
  local p=$$ i a
  for ((i = 0; i < 4; i++)); do
    a="$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null)"
    case "$a" in *cc.sh*|*/fakes/tmux*) printf '%s ' "$p" ;; *) break ;; esac
    p="$(awk '{print $4}' "/proc/$p/stat" 2>/dev/null)"; [ -n "$p" ] || break
  done
}
submit_prompt() {
  local text n hook tp sid delay='' busy=0 w late=0
  text="$(cat "$CC/rows")"
  [ -e "$CC/hook-block" ] && [ "$text" = "$(cat "$CC/hook-block")" ] && { draw; return 0; }
  [ -e "$CC/hook-delay" ] && { delay="$(cat "$CC/hook-delay")"; rm -f "$CC/hook-delay"; }
  [ -e "$CC/hook-late" ] && [ "$text" = "$(sed -n 2p "$CC/hook-late")" ] && { delay="$(sed -n 1p "$CC/hook-late")"; late=1; }
  if [ -e "$CC/busy" ]; then
    busy=1; printf '%s\n' "$text" > "$CC/queued"; : > "$CC/rows"
  elif pending; then
    printf '%s\n' "$text" > "$CC/queued"
    if [ -e "$CC/stash" ]; then pop_stash; else : > "$CC/rows"; fi
  elif [ -e "$CC/stash" ]; then
    pop_stash
  else
    : > "$CC/rows"
  fi
  n=$(( $(cat "$CC/hook-n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$CC/hook-n"
  hook="$(sed -n 1p "$CC/hook")" tp="$(sed -n 2p "$CC/hook")" sid="$(sed -n 3p "$CC/hook")"
  : > "$CC/pending.$n"
  "${CC_JQ:-jq}" -n --arg p "$text" --arg tp "$tp" --arg sid "${sid:-sess1}" '{session_id: $sid, transcript_path: $tp, cwd: "/tmp", hook_event_name: "UserPromptSubmit", prompt: $p}' > "$CC/hook-in.$n"
  # (run by the stand-in claude as its own `/bin/sh -c <hook>` child, as Claude Code does, so a follower can see it run)
  # (requested once the tmux call that pressed Enter has returned: Claude Code starts the hook only after the key
  # arrives, so a follower timing the hook from its Enter must not see it start before that)
  w="$(send_callers)"
  # (hook-early: the hook starts at once, before the tmux call is back; that call comes back that many seconds later)
  if [ -e "$CC/hook-early" ] && [ "$text" = "$(sed -n 2p "$CC/hook-early")" ]; then w=""; SEND_RETURN_LATE="$(sed -n 1p "$CC/hook-early")"; fi
  ( export -p > "$CC/hook-env.$n"
    [ -z "$delay" ] || printf '%s\n' "$delay" > "$CC/hook-delay-run.$n"
    for p in $w; do while kill -0 "$p" 2>/dev/null; do sleep 0.01; done; done
    [ "$late" = 0 ] || : > "$CC/late-started"
    printf '%s\n' "$n" > "$CC_HOST_FIFO"
    for ((i = 0; i < 3000; i++)); do [ -s "$CC/hook-pid.$n" ] && break; sleep 0.01; done
    p="$(cat "$CC/hook-pid.$n" 2>/dev/null)"
    # (no pid: the stand-in never ran the hook, so the prompt is neither sent nor blocked)
    [ -n "$p" ] || { echo "the stand-in claude did not start the hook of prompt $n in 30 s: $text" >> "$CC/violations"; exit 0; }
    # (done once gone or a zombie: the stand-in reaps its children only now and then)
    while [ -n "$p" ] && { read -r st < "/proc/$p/stat"; } 2>/dev/null && st="${st##*) }" && [ "${st%% *}" != Z ]; do sleep 0.02; done
    exec 9>>"$CC/lock"; flock 9
    if grep -q '"decision":"block"' "$CC/hook-out.$n"; then
      [ "$(cat "$CC/queued" 2>/dev/null)" != "$text" ] || rm -f "$CC/queued"
      if [ -s "$CC/rows" ]; then printf '%s\n' "$text" >> "$CC/rows"; else printf '%s\n' "$text" > "$CC/rows"; fi
    else
      printf '%s\n' "$text" >> "$CC/sent"
      [ "$busy" = 1 ] && [ -e "$CC/stash" ] && [ ! -s "$CC/rows" ] && pop_stash
    fi
    rm -f "$CC/pending.$n"; draw ) </dev/null >/dev/null 2>&1 9>&- &
  [ -z "${CC_BG_PIDS:-}" ] || echo "$!" >> "$CC_BG_PIDS"
}
case "$1" in
  draw) draw; exit 0 ;;
  capture)
    exec 9>>"$CC/lock"; flock 9
    n=$(( $(cat "$CC/ncap" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$CC/ncap"
    [ -e "$CC/late" ] && { append "$(cat "$CC/late")"; rm -f "$CC/late"; draw; }
    [ -e "$CC/late-rest" ] && { append "$(cat "$CC/late-rest")"; rm -f "$CC/late-rest"; draw; }
    [ -e "$CC/on-capture" ] && bash "$CC/on-capture" "$n"
    exit 0 ;;
esac
shift  # the fake tmux subcommand and its arguments follow
exec 9>>"$CC/lock"; flock 9
case "$1" in
  paste-buffer)
    br=0; for a in "$@"; do [ "$a" = -p ] && br=1; done
    paste "$FAKE_SEND_CONTENT_FILE" "$br"; draw; exit 0 ;;
  send-keys) ;;
  *) exit 0 ;;
esac
shift
lit=0 xcmd=0 hex=0 keys=()
while [ $# -gt 0 ]; do
  case "$1" in -l) lit=1 ;; -X) xcmd=1 ;; -H) hex=1 ;; --) ;; -t) shift ;; *) keys+=("$1") ;; esac
  shift
done
# -H: each key a hex byte, typed as text
if [ "$hex" = 1 ]; then t=''; for k in "${keys[@]}"; do t+="$(printf "\\x$k")"; done; keys=("$t"); lit=1; fi
[ "$lit" = 1 ] && [ "${#keys[@]}" = 0 ] && { draw; exit 0; }
if [ "$xcmd" = 1 ]; then
  # (only copy mode's cancel; the fake tmux runs this only while the pane is in a mode)
  [ "${keys[*]}" = cancel ] && [ -e "$CC/copy-mode" ] || exit 1
  rm -f "$CC/copy-mode"; draw; exit 0
fi
if [ -e "$CC/copy-mode" ]; then echo "${keys[*]}" >> "$CC/eaten"; exit 0; fi
if [ "$lit" = 1 ]; then
  t="${keys[-1]}"
  [ -e "$CC/dialog" ] && echo "typed while a dialog is open: $t" >> "$CC/violations"
  if [ "$t" = $'\r' ] && [ -e "$CC/cr-late" ]; then
    # (cr-late: this CR is acted on that many seconds later, as a Claude Code slow to read it)
    d="$(cat "$CC/cr-late")"; rm -f "$CC/cr-late"
    ( sleep "$d"; bash "$0" send send-keys -l $'\r' ) </dev/null >/dev/null 2>&1 9>&- &
    exit 0
  fi
  if [ "$t" = $'\r' ]; then
    cat "$CC/rows" >> "$CC/submitted" 2>/dev/null; echo '<CR>' >> "$CC/submitted"; rm -f "$CC/cursor-row" "$CC/cursor-col"
    if [ -e "$CC/hook" ] && [ -s "$CC/rows" ] && ! head -n1 "$CC/rows" | grep -q '^/compact'; then
      submit_prompt
      if [ -n "${SEND_RETURN_LATE:-}" ]; then
        # (hook-early: back only once the hook runs, and that much later)
        for ((i = 0; i < 3000; i++)); do [ -s "$CC/hook-pid.$(cat "$CC/hook-n")" ] && break; sleep 0.01; done
        [ -s "$CC/hook-pid.$(cat "$CC/hook-n")" ] || echo "hook-early: the hook did not start before the Enter's tmux call came back" >> "$CC/violations"
        sleep "$SEND_RETURN_LATE"
      fi
    elif head -n1 "$CC/rows" 2>/dev/null | grep -q '^/compact' && { [ -e "$CC/busy" ] || pending; }; then
      # (queued behind the turn and drawn as a queued message; a stash comes back at once and the
      # stash hint goes with it until the next Ctrl+S, #102)
      head -n1 "$CC/rows" > "$CC/queued"
      if [ -e "$CC/stash" ]; then
        mv "$CC/stash" "$CC/rows"; [ -e "$CC/hint" ] && mv "$CC/hint" "$CC/hint-off"
      else
        : > "$CC/rows"
      fi
    else
      : > "$CC/rows"
    fi
  elif [ ! -e "$CC/dialog" ]; then  # (an open dialog drops typed text)
    if [ -e "$CC/late-rest" ]; then echo "typed before the box showed the last piece: $t" >> "$CC/violations"; append "$(cat "$CC/late-rest")"; rm -f "$CC/late-rest"; fi
    if [ -e "$CC/type-late" ] && [ "${#t}" -gt 1 ]; then
      append "${t:0:$(( ${#t} / 2 ))}"; printf '%s' "${t:$(( ${#t} / 2 ))}" > "$CC/late-rest"
    else
      append "$t"
    fi
  fi
  draw; exit 0
fi
# (2.1.346: one send-keys with 64 keys or more is ignored as a whole)
[ -e "$CC/dialog" ] && echo "keys while a dialog is open: ${keys[*]}" >> "$CC/violations"
if [ "${#keys[@]}" -ge 64 ]; then echo "send-keys with ${#keys[@]} keys (ignored)" >> "$CC/violations"; draw; exit 0; fi
rows=(); [ -s "$CC/rows" ] && mapfile -t rows < "$CC/rows"
n=${#rows[@]}
cr="$(cat "$CC/cursor-row" 2>/dev/null)"; [ -n "$cr" ] || cr=$((n - 1)); [ "$cr" -ge 0 ] || cr=0
ccol="$(cat "$CC/cursor-col" 2>/dev/null)"; [ -n "$ccol" ] || { r="${rows[cr]:-}"; ccol=${#r}; }
if [ -e "$CC/cursor-off" ] && [ "$n" -gt 0 ]; then cr=$((n - 1)); r="${rows[cr]}"; ccol=$(( ${#r} - $(cat "$CC/cursor-off") )); rm -f "$CC/cursor-off"; fi
moved=0 goal="$(cat "$CC/goal-col" 2>/dev/null)"
for k in "${keys[@]}"; do
  case "$k" in
    C-s)
      [ -e "$CC/cs-noop" ] && continue
      [ -e "$CC/before-cs" ] && { append "$(cat "$CC/before-cs")"; rm -f "$CC/before-cs"; rows=(); mapfile -t rows < "$CC/rows"; }
      rm -f "$CC/cursor-row" "$CC/cursor-col"; moved=0
      if [ "${#rows[@]}" -gt 0 ]; then printf '%s\n' "${rows[@]}" > "$CC/stash"; rows=(); [ -e "$CC/hint-off" ] && mv "$CC/hint-off" "$CC/hint"
      elif [ -e "$CC/stash" ]; then mapfile -t rows < "$CC/stash"; rm -f "$CC/stash"; [ -e "$CC/hint" ] && mv "$CC/hint" "$CC/hint-off"; fi
      printf '%s\n' "${rows[@]}" > "$CC/rows"; [ "${#rows[@]}" -gt 0 ] || : > "$CC/rows"
      continue ;;
    C-e) r="${rows[cr]:-}"; ccol=${#r}; goal=''; moved=1 ;;
    M-Enter) [ "${#rows[@]}" -gt 0 ] || rows=(''); rows+=(''); cr=$((${#rows[@]} - 1)); ccol=0; goal=''; moved=1 ;;
    # (Up and Down keep the column the cursor had before the first of them, as Claude Code 2.1.353 does)
    Down)
      [ -n "$goal" ] || goal=$ccol
      if [ "$cr" -lt $((${#rows[@]} - 1)) ]; then cr=$((cr + 1)); else echo "Down on the last row" >> "$CC/violations"; fi
      r="${rows[cr]:-}"; ccol=$goal; [ "$ccol" -le "${#r}" ] || ccol=${#r}; moved=1 ;;
    Up)
      [ -n "$goal" ] || goal=$ccol
      if [ "$cr" -gt 0 ]; then cr=$((cr - 1)); else echo "Up on the first row" >> "$CC/violations"; fi
      r="${rows[cr]:-}"; ccol=$goal; [ "$ccol" -le "${#r}" ] || ccol=${#r}; moved=1 ;;
    C-u)
      [ -e "$CC/cu-noop" ] && continue
      if [ -e "$CC/before-cu" ] && [ "${#rows[@]}" -gt 0 ]; then rows[cr]+="$(cat "$CC/before-cu")"; ccol=${#rows[cr]}; rm -f "$CC/before-cu"; fi
      [ "${#rows[@]}" -gt 0 ] || continue
      if [ "$ccol" -gt 0 ]; then rows[cr]="${rows[cr]:ccol}"; ccol=0
      elif [ "$cr" -gt 0 ]; then
        p="${rows[cr - 1]}"; rows[cr - 1]+="${rows[cr]}"; rows=("${rows[@]:0:cr}" "${rows[@]:cr+1}"); cr=$((cr - 1)); ccol=${#p}
      fi
      moved=1 ;;
  esac
done
if [ -n "$goal" ] && [[ " ${keys[*]} " == *' Up '* || " ${keys[*]} " == *' Down '* ]] && [[ " ${keys[*]} " != *' C-e '* && " ${keys[*]} " != *' C-u '* ]]; then echo "$goal" > "$CC/goal-col"; else rm -f "$CC/goal-col"; fi
if [ "$moved" = 1 ]; then
  if [ "${#rows[@]}" = 1 ] && [ -z "${rows[0]}" ] || [ "${#rows[@]}" = 0 ]; then : > "$CC/rows"; rm -f "$CC/cursor-row" "$CC/cursor-col"
  else printf '%s\n' "${rows[@]}" > "$CC/rows"; echo "$cr" > "$CC/cursor-row"; echo "$ccol" > "$CC/cursor-col"; fi
fi
case " ${keys[*]} " in *' C-u '*) [ -e "$CC/after-cu" ] && { append "$(cat "$CC/after-cu")"; rm -f "$CC/after-cu"; } ;; esac
case " ${keys[*]} " in *' C-u '*)
  if [ -e "$CC/after-cu-edit" ]; then
    read -r er et < "$CC/after-cu-edit"; rm -f "$CC/after-cu-edit"
    mapfile -t rows < "$CC/rows"; rows[er]+="$et"; printf '%s\n' "${rows[@]}" > "$CC/rows"
  fi
  if [ -e "$CC/after-cu-cursor" ]; then
    read -r cn cc < "$CC/after-cu-cursor"
    if [ "$(grep -c ' send-keys -t [^ ]* C-u' "$FAKE_LOG" 2>/dev/null)" -ge "$cn" ]; then
      rm -f "$CC/after-cu-cursor"; echo "$cc" > "$CC/cursor-col"; [ -e "$CC/cursor-row" ] || echo $(( $(wc -l < "$CC/rows") - 1 )) > "$CC/cursor-row"
    fi
  fi ;;
esac
draw
CCEOF
export FAKE_ON_SEND="bash '$T/cc.sh' send \"\$@\"" FAKE_ON_CAPTURE="bash '$T/cc.sh' capture"
# The stand-in claude ($CC_HOST_PID): runs each submitted prompt's hook (request <n> on its FIFO) as its own direct
# `/bin/sh -c <hook command>` child, with the submitter's environment ($CC/hook-env.<n>); the knob's delay
# ($CC/hook-delay-run.<n>) holds back the hook's input, so the hook runs (and shows as running) that much longer; <n>'s pid goes to
# $CC/hook-pid.<n>. A follower given SC_CLAUDE_PID=$CC_HOST_PID sees the hook run as it would under Claude Code. It ends
# once the test shell is gone.
mkdir -p "$T/cchost"; mkfifo "$T/cchost/req"
cat > "$T/cchost/host.sh" <<'HOSTEOF'
#!/usr/bin/env bash
exec 3<> "$1"
host_vars="$(compgen -e)"
n=''
while :; do
  # (a read that times out in the middle of a request keeps what it has: the rest comes with the next read)
  if ! read -r -t "${CC_HOST_POLL_SEC:-5}" part <&3; then n+="$part"; kill -0 "$2" 2>/dev/null || exit 0; continue; fi
  n+="$part"
  if [ -e "$CC/hook-cmd.$n" ]; then cmd="$(cat "$CC/hook-cmd.$n")"; else cmd="$(sed -n 1p "$CC/hook")"; fi; delay="$(cat "$CC/hook-delay-run.$n" 2>/dev/null)"
  # (the child becomes `/bin/sh -c` at once, with builtins only before the exec: a follower looking at it in between
  # would not take it for a hook)
  envf="$CC/hook-env.$n"
  # shellcheck disable=SC2086  # (the stand-in's own exported names, split)
  ( unset $host_vars; . "$envf" 2>/dev/null; exec /bin/sh -c "$cmd" ) \
      < <([ -z "$delay" ] || sleep "$delay"; while [ -e "$CC/hook-hold" ]; do sleep 0.05; done; cat "$CC/hook-in.$n") > "$CC/hook-out.$n" 2> "$CC/hook-err.$n" &
  echo "$!" > "$CC/hook-pid.$n.tmp"; mv -f "$CC/hook-pid.$n.tmp" "$CC/hook-pid.$n"
  n=''
done
HOSTEOF
CC="$CC" bash "$T/cchost/host.sh" "$T/cchost/req" "$$" </dev/null >/dev/null 2>&1 &
export CC_HOST_PID=$! CC_HOST_FIFO="$T/cchost/req" CC_BG_PIDS="$T/cchost/bg"
export FAKE_BUFFER_DIR="${FAKE_BUFFER_DIR:-$T/buffers}"; mkdir -p "$FAKE_BUFFER_DIR"
# cc_reset [row...]: a fresh model with these rows in the box, no knobs
# cc_kill_tree <pid>...: each process and everything under it
cc_kill_tree() {
  local p c
  for p in "$@"; do
    for c in $(pgrep -P "$p" 2>/dev/null); do cc_kill_tree "$c"; done
    kill "$p" 2>/dev/null
  done
}
# cc_stop_leftovers: ends what an earlier row left running (a prompt still waiting for its hook, the hook itself), which
# would otherwise act on the next row's box and session files; waits up to 2 s for the stand-in's hooks to be gone.
cc_stop_leftovers() {
  local p i
  while read -r p; do cc_kill_tree "$p"; done < "$CC_BG_PIDS" 2>/dev/null; : > "$CC_BG_PIDS"
  # shellcheck disable=SC2046  # (one pid per word)
  cc_kill_tree $(cc_live_children "$CC_HOST_PID")
  for ((i = 0; i < 40; i++)); do [ -n "$(cc_live_children "$CC_HOST_PID")" ] || break; sleep 0.05; done
}
# cc_live_children <pid>: its children that have not ended (the stand-in reaps its ended ones only now and then)
cc_live_children() { ps -o pid=,stat= --ppid "$1" 2>/dev/null | awk '$2 !~ /^Z/ { print $1 }'; }
# cc_reset [rows...]: a new box for the next row, with nothing an earlier row started still running
cc_reset() {
  cc_stop_leftovers
  rm -rf "$CC"; mkdir -p "$CC"; : > "$CC/rows"
  [ $# -gt 0 ] && printf '%s\n' "$@" > "$CC/rows"; cc_draw
}
cc_pasted() { mkdir -p "$CC/pastes"; printf '%s' "$2" > "$CC/pastes/$1"; [ "$(cat "$CC/paste-n" 2>/dev/null || echo 0)" -ge "$1" ] || echo "$1" > "$CC/paste-n"; }
cc_draw() { bash "$T/cc.sh" draw; }
cc_rows() { cat "$CC/rows" 2>/dev/null; }
# cc_hook <hook> <transcript path> [<session id>, default sess1]: submitted prompts run the hook (see submit_prompt); cc_settle waits up to
# <s> seconds (default 10) for every hook it started to end
cc_hook() {
  printf '%s\n%s\n%s\n' "$1" "$2" "${3:-sess1}" > "$CC/hook"
  cc_settings_hook "$1"
}
# cc_host_spawn <command>: the stand-in claude runs <command> now as a `/bin/sh -c` child with no input, a hook
# that no Enter of the test started (listed in settings.json like the entry hook)
cc_host_spawn() {
  local n="x$RANDOM$RANDOM" i
  printf '%s\n' "$1" > "$CC/hook-cmd.$n"; : > "$CC/hook-in.$n"; export -p > "$CC/hook-env.$n"
  cc_settings_hook "$1"
  printf '%s\n' "$n" > "$CC_HOST_FIFO"
  for ((i = 0; i < 3000; i++)); do [ -s "$CC/hook-pid.$n" ] && return 0; sleep 0.01; done
  echo "the stand-in claude did not start: $1" >> "$CC/violations"
}
# cc_settings_hook <command>: <command> listed as a UserPromptSubmit hook in $CLAUDE_CONFIG_DIR/settings.json (as the role
# installs the entry hook), so a follower counts it among the hooks it waits for; the rest of the file is kept
cc_settings_hook() {
  local f="$CLAUDE_CONFIG_DIR/settings.json" t
  t="$(mktemp)"
  { [ -s "$f" ] && cat "$f" || echo '{}'; } | "${CC_JQ:-jq}" --arg c "$1" \
    'if ([.hooks.UserPromptSubmit[]?.hooks[]?.command] | index($c)) then . else .hooks.UserPromptSubmit += [{hooks: [{type: "command", command: $c}]}] end' \
    > "$t" 2>/dev/null && mv -f "$t" "$f" || rm -f "$t"
}
cc_settle() { local i; for ((i = 0; i < ${1:-10} * 20; i++)); do compgen -G "$CC/pending.*" >/dev/null || return 0; sleep 0.05; done; return 1; }
cc_sent() { cat "$CC/sent" 2>/dev/null; }
cc_stash() { cat "$CC/stash" 2>/dev/null; }
