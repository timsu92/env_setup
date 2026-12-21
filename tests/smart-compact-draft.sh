#!/usr/bin/env bash
# Tests for the forced flow with a draft in the input box (#96), run through
# the entry hooks/smart-compact.sh against a model of Claude Code's box
# (tests/lib/cc-box.sh): the draft is stashed (Ctrl+S) or, under a stash hint,
# cleared and typed back before /compact, a box that cannot be read whole is
# waited out, and PostCompact compares what is in the box with the original
# laid out the way Claude Code wraps it. The restore follower's timing rows are
# in smart-compact-draft-restore.sh. Usage: smart-compact-draft.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/draft-hook.sh"

# ---- starting with a draft, no stash hint: Ctrl+S once, /compact once the box is empty ----
reset; cc_reset 'something else'; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-stash-keys "C-s${NL}/compact${NL}<CR>" "$(keys)"
ck start-draft-stash-state "queued" "$(hw phase)"
ck start-draft-stash-file "mode=stash${NL}readable=1${NL}something else" "$(draft_file)"
ck start-draft-stash-box "stash=something else box=" "stash=$(cc_stash) box=$(cc_rows)"
ck start-draft-stash-out "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"additionalContext\":\"$STOP\"}}" "$(out)"
ck start-draft-stash-no-switch "" "$(switched)"

# Ctrl+S does nothing (a dialog would also hide the box, this row keeps it): no /compact, direct switch
reset; cc_reset 'something else'; : > "$CC/cs-noop"; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-stash-not-empty-keys "C-s" "$(keys)"
ck start-draft-stash-not-empty-switch "cswap switch 2" "$(switched)"
ck start-draft-stash-not-empty-state "standby <none>" "$(hw phase) $(draft_file)"
ck start-draft-stash-not-empty-box "something else" "$(cc_rows)"

# /compact goes in but its CR does not (#100 review): no second Ctrl+S (it would stash /compact over the draft), direct
# switch, and the draft's rows are kept with a note
reset; cc_reset 'something else'; echo 2 > "$T/crs"; seq_set "switch 2" "switch 2" "switch 2"
FAKE_FAIL_CR="$T/crs" send PreToolUse --arg tool_name Bash
ck start-draft-cr-fails-keys "C-s${NL}/compact${NL}<CR>${NL}<CR>" "$(keys)"
ck start-draft-cr-fails-kept "stash=something else|mode=stash${NL}readable=1${NL}something else|cswap switch 2|1" "stash=$(cc_stash)|$(draft_file)|$(switched)|$(grep -c 'Enter did not go through' "$T/err")"

# a retype (stash hint) whose /compact goes in without its CR: the cleared draft is not typed after it, its text is kept
# in a 0600 copy of its own, named in the note, which neither going idle nor SessionStart deletes
savedf() { ls "$SDIR"/smart-compact-draft-saved.* 2>/dev/null; }
reset; cc_reset 'fix the bug'; echo '  draft stashed · ctrl+s to restore' > "$CC/hint"; cc_draw; echo 2 > "$T/crs"; seq_set "switch 2" "switch 2" "switch 2"
FAKE_FAIL_CR="$T/crs" send PreToolUse --arg tool_name Bash
ck start-draft-hint-cr-fails-keys "C-e C-u${NL}/compact${NL}<CR>${NL}<CR>" "$(keys)"
f="$(savedf)"
ck start-draft-hint-cr-fails-kept "fix the bug 600|yes" "$(cat "$f" 2>/dev/null) $(stat -c %a "$f" 2>/dev/null)|$([ -n "$f" ] && grep -qF "Enter did not go through; the draft was not typed back and is kept in $f" "$T/err" && echo yes || echo no)"
send SessionStart --arg source startup
hw_state phase=stopping phase_at=1; send Stop
ck start-draft-hint-cr-fails-survives "fix the bug" "$(cat "$f" 2>/dev/null)"
# the same, and the copy cannot be written either: the note says so, and does not send the user to the stash
mkdir -p "$T/mkbin"
printf '#!/bin/bash\ncase "$*" in *smart-compact-draft-saved*) exit 1 ;; esac\nexec /usr/bin/mktemp "$@"\n' > "$T/mkbin/mktemp"; chmod +x "$T/mkbin/mktemp"
reset; cc_reset 'fix the bug'; echo '  draft stashed · ctrl+s to restore' > "$CC/hint"; cc_draw; echo 2 > "$T/crs"; seq_set "switch 2" "switch 2" "switch 2"
PATH="$T/mkbin:$PATH" FAKE_FAIL_CR="$T/crs" send PreToolUse --arg tool_name Bash
ck start-draft-hint-cr-fails-unsaved "no copy|1|0" "$([ -n "$(savedf)" ] && echo copy || echo no copy)|$(grep -c 'its copy could not be saved' "$T/err")|$(grep -c "Claude Code's stash" "$T/err")"
# the /compact goes through but the draft cannot be typed back after it: a copy and the same kind of note
reset; cc_reset 'fix the bug'; echo '  draft stashed · ctrl+s to restore' > "$CC/hint"; cc_draw; seq_set "switch 2"
FAKE_FAIL_LIT='fix the bug' send PreToolUse --arg tool_name Bash
f="$(savedf)"
ck start-draft-hint-typeback-fails "queued|fix the bug 600|yes" "$(hw phase)|$(cat "$f" 2>/dev/null) $(stat -c %a "$f" 2>/dev/null)|$([ -n "$f" ] && grep -qF "could not be typed back into the input box; it is kept in $f" "$T/err" && echo yes || echo no)"

# the user types between the rows being saved and Ctrl+S: the longer draft is stashed, the saved rows are the old ones
reset; cc_reset 'something else'; printf ' more' > "$CC/before-cs"; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-race-typed-file "mode=stash${NL}readable=1${NL}something else" "$(draft_file)"
ck start-draft-race-typed-stash "something else more" "$(cc_stash)"
ck start-draft-race-typed-keys "C-s${NL}/compact${NL}<CR>" "$(keys)"

# another hook starts the flow between this one's look at the box and its lock: no Ctrl+S from this one
reset; cc_reset 'something else'; seq_set "switch 2"
printf '%s\n' "[ \"\$1\" = 2 ] && printf '%s\\n' phase=queued kind=forced phase_at=$(date +%s) > '$SDIR/smart-compact-state'" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash
ck start-draft-race-other-hook "keys= box=something else" "keys=$(keys) box=$(cc_rows)"

# overflow without a hint: Ctrl+S takes the whole text anyway, the rows are not the whole text
reset; cc_reset 'line 7' 'line 8'; printf '↓ 3 more' > "$CC/more"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-more-nohint-keys "C-s${NL}/compact${NL}<CR>" "$(keys)"
ck start-draft-more-nohint-file "mode=stash${NL}readable=0${NL}line 7${NL}line 8" "$(draft_file)"

# a blocked prompt with a draft in the box: the draft is stashed, the prompt kept and blocked
reset; cc_reset 'half typed'; seq_set "switch 2"
send UserPromptSubmit --arg prompt 'fix the bug'
ck start-prompt-draft-keys "C-s${NL}/compact${NL}<CR>" "$(keys)"
ck start-prompt-draft-out "{\"decision\":\"block\",\"reason\":\"$REASON\"}" "$(out)"
ck start-prompt-draft-kept "fix the bug|mode=stash" "$(cat "$SDIR/smart-compact-prompt")|$(head -n1 "$SDIR/smart-compact-draft")"

# ---- a stash hint: Ctrl+S would overwrite the user's stash ----
# readable single line: 2N-1 Ctrl+U, /compact, the text typed straight back, no Ctrl+S
reset; cc_reset 'fix the bug'; echo '  draft stashed · ctrl+s to restore' > "$CC/hint"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-keys "C-e C-u${NL}/compact${NL}<CR>${NL}fix the bug" "$(keys)"
ck start-draft-hint-retype-file "mode=retype${NL}readable=1${NL}fix the bug" "$(draft_file)"
ck start-draft-hint-retype-box "box=fix the bug submitted=/compact $COMPACT" "box=$(cc_rows) submitted=$(head -n1 "$CC/submitted")"
# three rows at a 14-column pane (text width 10): 5 Ctrl+U, the text unwrapped
reset; cc_reset hello world again; echo 'draft stashed' > "$CC/hint"; cc_draw; seq_set "switch 2"
FAKE_PANE_WIDTH=14 send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-wrapped "C-e C-u C-u C-u C-u C-u${NL}/compact${NL}<CR>${NL}hello world again" "$(keys)"
# (#102) a turn is running: the queued /compact makes Claude Code put the user's own stash back into the
# empty box at once (2.1.346 in smart-compact-e2e.sh: about 16 ms after the CR, before a paste of the
# draft got there), so the hook puts it back into the stash with one Ctrl+S before the draft goes back
reset; cc_reset 'fix the bug'; echo 'draft stashed' > "$CC/hint"; echo 'my own stash' > "$CC/stash"; : > "$CC/busy"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-busy-restash "keys=C-e C-u${NL}/compact${NL}<CR>${NL}C-s${NL}fix the bug box=fix the bug stash=my own stash state=queued" \
  "keys=$(keys) box=$(cc_rows) stash=$(cc_stash) state=$(hw phase)"
# the same with nothing put back (Claude Code did not restore it, or the turn is over): no Ctrl+S
reset; cc_reset 'fix the bug'; echo 'draft stashed' > "$CC/hint"; echo 'my own stash' > "$CC/stash"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-idle-no-restash "keys=C-e C-u${NL}/compact${NL}<CR>${NL}fix the bug box=fix the bug stash=my own stash" \
  "keys=$(keys) box=$(cc_rows) stash=$(cc_stash)"
# (review round 1) the user types right after the CR: with the stash hint still shown that text is
# theirs, so no Ctrl+S and no draft after it: the draft is kept in its copy and named on stderr
# after_cr <rows> [hint line]: right after the /compact's CR the box holds <rows> (and the hint line, if given)
after_cr() {
  printf '%s\n' "$1" > "$CC/acr-rows"; rm -f "$CC/acr-hint"; [ -z "${2:-}" ] || printf '%s\n' "$2" > "$CC/acr-hint"
  cat > "$CC/on-capture" <<ACR
grep -q '^/compact' "$CC/submitted" 2>/dev/null && [ ! -e "$CC/acr" ] || exit 0
: > "$CC/acr"; cp "$CC/acr-rows" "$CC/rows"; [ -e "$CC/acr-hint" ] && cp "$CC/acr-hint" "$CC/hint"
bash "$T/cc.sh" draw
ACR
}
reset; cc_reset 'fix the bug'; echo 'draft stashed' > "$CC/hint"; echo 'my own stash' > "$CC/stash"; cc_draw; seq_set "switch 2"
after_cr 'user typed'
send PreToolUse --arg tool_name Bash
f="$(savedf)"
ck start-draft-hint-retype-user-typed "keys=C-e C-u${NL}/compact${NL}<CR> box=user typed stash=my own stash saved=fix the bug note=yes" \
  "keys=$(keys) box=$(cc_rows) stash=$(cc_stash) saved=$(cat "$f" 2>/dev/null) note=$([ -n "$f" ] && grep -qF "it is kept in $f" "$T/err" && echo yes || echo no)"
# the same while a notification row hides the hint: the hint being gone is not taken for the stash coming back
reset; cc_reset 'fix the bug'; echo 'draft stashed' > "$CC/hint"; echo 'my own stash' > "$CC/stash"; cc_draw; seq_set "switch 2"
after_cr 'user typed' "  tmux focus-events off · add 'set -g focus-events on' to ~/.tmux.conf and reattach for focus tra…"
send PreToolUse --arg tool_name Bash
f="$(savedf)"
ck start-draft-hint-retype-notice-user-typed "keys=C-e C-u${NL}/compact${NL}<CR> box=user typed stash=my own stash saved=fix the bug" \
  "keys=$(keys) box=$(cc_rows) stash=$(cc_stash) saved=$(cat "$f" 2>/dev/null)"
# Ctrl+U does nothing: the box still shows the draft as it was, nothing typed back, direct switch
reset; cc_reset 'fix the bug'; echo 'draft stashed' > "$CC/hint"; : > "$CC/cu-noop"; cc_draw; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-clear-noop "keys=C-e C-u box=fix the bug switched=cswap switch 2 state=standby" "keys=$(keys) box=$(cc_rows) switched=$(switched) state=$(hw phase)"
# the user types while it clears: the box is not empty and not the draft: the backup goes back in, direct switch
reset; cc_reset 'fix the bug'; echo 'draft stashed' > "$CC/hint"; printf 'x' > "$CC/after-cu"; cc_draw; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-clear-typed "keys=C-e C-u${NL}fix the bug box=xfix the bug switched=cswap switch 2" "keys=$(keys) box=$(cc_rows) switched=$(switched)"

# the cursor sits mid-line: C-e first, so C-u takes the whole line and no tail is left behind
reset; cc_reset 'fix the bug'; echo 'draft stashed' > "$CC/hint"; echo 4 > "$CC/cursor-off"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-cursor-mid "keys=C-e C-u${NL}/compact${NL}<CR>${NL}fix the bug box=fix the bug state=queued" "keys=$(keys) box=$(cc_rows) state=$(hw phase)"
# the user types between the snapshot and C-u: the box is read again right before C-u, the new text is planned
# again and is what goes back (nothing the user typed is lost)
reset; cc_reset 'fix the bug'; echo 'draft stashed' > "$CC/hint"; cc_draw; seq_set "switch 2"
printf '[ "$1" = 3 ] && { printf "%%s\n" "fix the bugx" > "%s"; bash "%s" draw; }
' "$CC/rows" "$T/cc.sh" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-race "keys=C-e C-u${NL}/compact${NL}<CR>${NL}fix the bugx box=fix the bugx state=queued file=fix the bugx" "keys=$(keys) box=$(cc_rows) state=$(hw phase) file=$(tail -n1 "$SDIR/smart-compact-draft" 2>/dev/null)"

# review round 2: the cursor on row 1 of a 3-row draft: it is moved down to the last row first (as many
# Down as there are rows below it, never more: Down on the last row would go to the history)
reset; cc_reset hello world again; echo 'draft stashed' > "$CC/hint"; echo 0 > "$CC/cursor-row"; echo 2 > "$CC/cursor-col"; cc_draw; seq_set "switch 2"
FAKE_PANE_WIDTH=14 send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-cursor-row1 "keys=Down Down C-e C-u C-u C-u C-u C-u${NL}/compact${NL}<CR>${NL}hello world again box=hello world again state=queued" "keys=$(keys) box=$(cc_rows) state=$(hw phase)"
# text the user types right after a round of Ctrl+U ("again", which is also the end of a draft row) is not
# what is left of the draft (its first rows): no further round clears it, the backup goes back, direct switch
reset; cc_reset hello world again; echo 'draft stashed' > "$CC/hint"; printf 'again' > "$CC/after-cu"; cc_draw; seq_set "switch 2" "switch 2" "switch 2"
FAKE_PANE_WIDTH=14 send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-user-text-kept "box-starts=again switched=cswap switch 2 compact=0" "box-starts=$(head -c5 "$CC/rows") switched=$(switched) compact=$(keys | grep -c '^/compact')"

# a 40-row draft: 79 Ctrl+U go out in batches of at most 40 keys (64 or more in one send-keys are ignored)
WORDS=(); for i in $(seq 40); do WORDS+=("$(printf 'w%08d' "$i")"); done
reset; cc_reset "${WORDS[@]}"; echo 'draft stashed' > "$CC/hint"; cc_draw; seq_set "switch 2"
FAKE_PANE_WIDTH=14 send PreToolUse --arg tool_name Bash
maxk="$(grep ' send-keys -t %3 ' "$FAKE_LOG" | sed 's/.* send-keys -t %3 //' | awk '{ if (NF > m) m = NF } END { print m + 0 }')"
ck start-draft-hint-retype-batches "max-keys<=40=yes violations= box=${WORDS[*]} state=queued" "max-keys<=40=$([ "$maxk" -le 40 ] && echo yes || echo "no ($maxk)") violations=$(cat "$CC/violations" 2>/dev/null) box=$(cc_rows) state=$(hw phase)"

# not readable under a hint: wait, checking again, until the box leaves that state
wait_rows() {  # <name> <capture after which the box changes> <change script> <want keys>
  reset; seq_set "switch 2"
  printf '[ "$1" = %s ] && { %s; bash "%s" draw; }\n' "$2" "$3" "$T/cc.sh" > "$CC/on-capture"
  send PreToolUse --arg tool_name Bash
  ck "$1" "$4 ncap>=$2" "$(keys) ncap>=$([ "$(cat "$CC/ncap")" -ge "$2" ] && echo "$2" || cat "$CC/ncap")"
}
cc_reset 'see [Pasted text #1 +20 lines]'; echo 'draft stashed' > "$CC/hint"; cc_draw
wait_rows start-draft-hint-wait-pasted 4 "rm -f '$CC/hint'" "C-s${NL}/compact${NL}<CR>"
# ---- a draft taller than the box under a hint (#128): every row read by moving the cursor (never out of the box),
# then cleared one Ctrl+U at a time from the last row, /compact, typed back. The model's box shows 4 of the 12 rows
# (an empty one among them) and logs any Up on the first row or Down on the last one as a violation ----
TALL=(); for i in $(seq 1 12); do TALL+=("line $i"); done; TALL[5]=''
tall() {  # [cursor row] [rows...]: these rows (default TALL) in a box that shows 4, the user's own stash under the hint
  local cr="${1:-}"; shift 2>/dev/null
  reset; if [ $# -gt 0 ]; then cc_reset "$@"; else cc_reset "${TALL[@]}"; fi
  echo 4 > "$CC/view"; echo 'draft stashed' > "$CC/hint"; echo mine > "$CC/stash"
  if [ -n "$cr" ]; then echo "$cr" > "$CC/cursor-row"; echo 0 > "$CC/cursor-col"; fi
  cc_draw; seq_set "switch 2"
}
nkey() { keys | grep -o "\b$1\b" | wc -l; }
moves() { echo "up=$(nkey Up) down=$(nkey Down) cu=$(nkey C-u)"; }
viol() { cat "$CC/violations" 2>/dev/null; }
tall_ok() {  # <name>: /compact went into an empty box, the draft is back as it was, the user's stash untouched, nothing left the box
  ck "$1" "submitted=/compact $COMPACT${NL}<CR> box=$(printf '%s\n' "${TALL[@]}") stash=mine violations= state=queued" \
    "submitted=$(cat "$CC/submitted" 2>/dev/null) box=$(cc_rows) stash=$(cc_stash) violations=$(viol) state=$(hw phase)"
}
tall; send PreToolUse --arg tool_name Bash
tall_ok start-draft-hint-tall
ck start-draft-hint-tall-file "mode=retype${NL}readable=0${NL}$(printf '%s\n' "${TALL[@]}")" "$(draft_file)"
# (11 Up to the first row and 11 Down back to the last one to read it, then 11 newlines and 11 non-empty rows to clear:
# the empty row takes one Ctrl+U, every other row two, the first row one)
ck start-draft-hint-tall-keys "up=11 down=11 cu=22" "$(moves)"
# the cursor in the middle, rows hidden above and below it
tall 5; send PreToolUse --arg tool_name Bash
tall_ok start-draft-hint-tall-middle
# copy mode on top of it: left first
tall; : > "$CC/copy-mode"; cc_draw; send PreToolUse --arg tool_name Bash
tall_ok start-draft-hint-tall-copy-mode
ck start-draft-hint-tall-copy-mode-first "-X cancel" "$(keys | head -n1)"
# the box shows Claude Code's placeholder once it is empty: that is empty, not the user typing
tall; echo 'Try "fix lint errors"' > "$CC/placeholder"; cc_draw; send PreToolUse --arg tool_name Bash
tall_ok start-draft-hint-tall-placeholder
# the user moves the cursor while the rows are read: that read stops (the cursor goes back by the counts the screen shows),
# the next look reads it again
tall; printf '[ "$1" = 6 ] && [ ! -e "%s/moved" ] && { : > "%s/moved"; echo 2 > "%s/cursor-row"; echo 0 > "%s/cursor-col"; bash "%s" draw; }; true\n' "$CC" "$CC" "$CC" "$CC" "$T/cc.sh" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash
tall_ok start-draft-hint-tall-cursor-moved
# the user's own paste hidden above the screen: nothing is cleared, the cursor goes back where it was, and the box is not
# read again while it looks the same; once the user empties the box the flow goes on
tall '' "${TALL[0]}" 'see [Pasted text #1 +5 lines]' "${TALL[@]:2}"
printf '[ "$1" = 40 ] && { : > "%s/rows"; rm -f "%s/hint" "%s/view"; bash "%s" draw; }; true\n' "$CC" "$CC" "$CC" "$T/cc.sh" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-tall-hidden-pasted "up=11 down=11 cu=0 violations= last=/compact|<CR> stash=mine" "$(moves) violations=$(viol) last=$(keys | tail -n2 | paste -sd'|') stash=$(cc_stash)"
# a paste on the screen: waited out as before, the cursor never moves
tall '' "${TALL[@]:0:11}" 'see [Pasted text #1 +5 lines]'
printf '[ "$1" = 10 ] && { : > "%s/rows"; rm -f "%s/hint" "%s/view"; bash "%s" draw; }; true\n' "$CC" "$CC" "$CC" "$T/cc.sh" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-tall-visible-pasted "up=0 down=0 cu=0 last=/compact|<CR>" "$(moves) last=$(keys | tail -n2 | paste -sd'|')"
# the user types right after the first Ctrl+U: the clearing stops and what it cleared goes back, so no word is lost;
# no /compact, the switch is direct
tall; printf 'X' > "$CC/after-cu"; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-tall-user-types "compact=0 box=$(printf '%s\n' "${TALL[@]:0:11}")${NL}Xline 12 switched=cswap switch 2 violations=" \
  "compact=$(keys | grep -c '^/compact') box=$(cc_rows) switched=$(switched) violations=$(viol)"
# ...and the whole draft is kept in a copy of its own as well, named in the note
f="$(savedf)"
ck start-draft-hint-tall-user-types-saved "saved=$(printf '%s\n' "${TALL[@]}") note=yes" \
  "saved=$(cat "$f" 2>/dev/null) note=$([ -n "$f" ] && grep -qF "$f" "$T/err" && echo yes || echo "no: $(cat "$T/err")")"
# the window the screen cannot see: a key that lands between the hook's look at the box and its next Ctrl+U goes
# into the row that Ctrl+U clears, so the box then looks as expected and the clearing goes on; that key is lost
# (docs/smart-compact.md), the draft itself comes back whole after the /compact
tall; printf 'X' > "$CC/before-cu"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-tall-user-types-before-cu "compact=1 box=$(printf '%s\n' "${TALL[@]}")" "compact=$(keys | grep -c '^/compact') box=$(cc_rows)"
# the user changes another row the box shows (the cursor back where it was): the whole box is compared after each
# key, so the clearing stops, what it cleared goes back, and the copy is kept
tall; printf '9 Z\n' > "$CC/after-cu-edit"; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
EDIT=("${TALL[@]}"); EDIT[9]+='Z'
ck start-draft-hint-tall-user-edits-other-row "compact=0 box=$(printf '%s\n' "${EDIT[@]}") saved=yes" \
  "compact=$(keys | grep -c '^/compact') box=$(cc_rows) saved=$([ -n "$(savedf)" ] && echo yes || echo no)"
# the cursor leaves the end of the last row (the user pressed Left): the next Ctrl+U would clear only part of it, so
# the clearing stops; the cleared text goes back at the end of the box (Ctrl+E first), not into the middle of a row
tall; printf '2 3\n' > "$CC/after-cu-cursor"; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-tall-cursor-left "compact=0 box=$(printf '%s\n' "${TALL[@]}") saved=yes" \
  "compact=$(keys | grep -c '^/compact') box=$(cc_rows) saved=$([ -n "$(savedf)" ] && echo yes || echo no)"
# the user scrolls into copy mode while the box is cleared: copy mode is left before anything is typed back (in it
# every key goes to copy mode), so what was cleared goes back whole, and the copy is kept
tall; seq_set "switch 2" "switch 2" "switch 2"
printf '%s\n' "grep -q ' send-keys -t %3 C-u' '$FAKE_LOG' && [ ! -e '$CC/cm' ] && { : > '$CC/cm'; : > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; true" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-tall-copy-mode-midway "compact=0 box=$(printf '%s\n' "${TALL[@]}") saved=yes eaten=" \
  "compact=$(keys | grep -c '^/compact') box=$(cc_rows) saved=$([ -n "$(savedf)" ] && echo yes || echo no) eaten=$(cat "$CC/eaten" 2>/dev/null)"
# a draft that ends with an empty row: the newline it ends with is typed back too
tall '' "${TALL[@]}" ''
send PreToolUse --arg tool_name Bash
ck start-draft-hint-tall-trailing-newline "compact=1 rows=13 last=empty violations=" \
  "compact=$(keys | grep -c '^/compact') rows=$(wc -l < "$CC/rows") last=$([ -z "$(tail -n1 "$CC/rows")" ] && echo empty || tail -n1 "$CC/rows") violations=$(viol)"
# the box's lock is taken by someone else right when the clearing starts (another hook reading the same box):
# the clearing waits for it instead of giving the /compact up
tall
printf '%s\n' "[ \"\$(grep -c ' send-keys -t %3 Down' '$FAKE_LOG')\" -ge 4 ] && [ ! -e '$CC/held' ] && { : > '$CC/held'; ( exec 9>>'$SC_TMP_BASE/smart-compact-box-$(printf '%s %s' "$T/sock" %3 | cksum | cut -d' ' -f1).lock'; flock 9; sleep 1.5 ) </dev/null >/dev/null 2>&1 & }; true" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash
tall_ok start-draft-hint-tall-clear-waits-lock
# another process holds the box's lock: no key until it lets go
tall; LF="$SC_TMP_BASE/smart-compact-box-$(printf '%s %s' "$T/sock" %3 | cksum | cut -d' ' -f1).lock"
( exec 9>>"$LF"; flock 9; sleep 1; echo RELEASED >> "$FAKE_LOG" ) & HOLD=$!; sleep 0.3
send PreToolUse --arg tool_name Bash; wait "$HOLD"
ck start-draft-hint-tall-locked "moves-before-release=0" "moves-before-release=$(sed -n '1,/^RELEASED$/p' "$FAKE_LOG" | grep -cE ' send-keys -t %3 .*(Up|Down|C-u)')"
tall_ok start-draft-hint-tall-locked-then
# after the compact the box still shows only part of the draft: not compared, said so, no follower left waiting
tall; send PreToolUse --arg tool_name Bash
send PreCompact --arg trigger manual; seq_set "switch 2" "switch 2"
send PostCompact --arg trigger manual
ck start-draft-hint-tall-postcompact "note=yes switched=cswap switch 2" "note=$(grep -q 'a draft is back in the input box (not compared' "$T/err" && echo yes || echo "no: $(cat "$T/err")") switched=$(switched)"
# more than one line under a hint (#99): read back with its newlines, cleared, /compact, pasted back
reset; cc_reset 'ab' 'cd ef'; echo 'draft stashed' > "$CC/hint"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-multiline "keys=C-e C-u C-u C-u${NL}/compact${NL}<CR> pastes=1 box=ab${NL}cd ef state=queued" "keys=$(keys) pastes=$(pastes) box=$(cc_rows) state=$(hw phase)"
ck start-draft-hint-retype-multiline-file "mode=retype${NL}readable=1${NL}ab${NL}cd ef" "$(draft_file)"
# rows a narrower pane could also have wrapped that way (#107): read with the newline as at this width,
# not waited out as #99 did, also when the first row is the widest
reset; cc_reset 'ab' 'cd'; echo 'draft stashed' > "$CC/hint"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-ambiguous-newline "keys=C-e C-u C-u C-u${NL}/compact${NL}<CR> pastes=1 box=ab${NL}cd state=queued" "keys=$(keys) pastes=$(pastes) box=$(cc_rows) state=$(hw phase)"
reset; cc_reset 'fix the bug' 'thanks'; echo 'draft stashed' > "$CC/hint"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-first-row-longest "keys=C-e C-u C-u C-u${NL}/compact${NL}<CR> pastes=1 box=fix the bug${NL}thanks state=queued" "keys=$(keys) pastes=$(pastes) box=$(cc_rows) state=$(hw phase)"
ck start-draft-hint-retype-first-row-longest-file "mode=retype${NL}readable=1${NL}fix the bug${NL}thanks" "$(draft_file)"
# four lines: the paste shows as a placeholder, so it is pasted a second time, which expands it
reset; cc_reset a b c 'dd ee ff'; echo 'draft stashed' > "$CC/hint"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-four-lines "pastes=2 box=a${NL}b${NL}c${NL}dd ee ff buffers=" "pastes=$(pastes) box=$(cc_rows) buffers=$(ls "$FAKE_BUFFER_DIR")"
# claude goes away while it waits: no flow, direct switch
reset; cc_reset 'see [Pasted text #1 +20 lines]'; echo 'draft stashed' > "$CC/hint"; cc_draw; seq_set "switch 2" "switch 2" "switch 2"
env -i sleep 3600 & GONE=$!
printf '[ "$1" = 3 ] && kill %s\n' "$GONE" > "$CC/on-capture"
SC_CLAUDE_PID=$GONE send PreToolUse --arg tool_name Bash
wait "$GONE" 2>/dev/null
ck start-draft-hint-wait-claude-gone "keys= switched=cswap switch 2" "keys=$(keys) switched=$(switched)"

# a dialog is open (Claude Code 2.1.346): no Ctrl+S (it would hand the dialog the focus), no /compact,
# the hook waits until the dialog is gone
dialog_rows() {  # <name> <capture after which the dialog closes> <want keys> <box rows...>
  local name="$1" at="$2" want="$3"; shift 3
  reset; cc_reset "$@"; : > "$CC/dialog"; cc_draw; seq_set "switch 2"
  printf '[ "$1" = %s ] && { rm -f "%s"; bash "%s" draw; }\n' "$at" "$CC/dialog" "$T/cc.sh" > "$CC/on-capture"
  send PreToolUse --arg tool_name Bash
  ck "$name" "$want violations=" "$(keys) violations=$(cat "$CC/violations" 2>/dev/null)"
}
dialog_rows start-dialog-draft-waits 4 "C-s${NL}/compact${NL}<CR>" 'half typed'
dialog_rows start-dialog-empty-waits 4 "/compact${NL}<CR>"
# a dialog and the user's own stash (its hint between the Send line and the rule, as in captures A5 and
# e10-*-stashdraft-*): no Ctrl+S, which would overwrite that stash with the dialog open
reset; cc_reset 'half typed'; : > "$CC/dialog"; printf '%86sdraft stashed\n' '' > "$CC/hint"; cc_draw; seq_set "switch 2"
printf '[ "$1" = 8 ] && { rm -f "%s"; bash "%s" draw; }\n' "$CC/dialog" "$T/cc.sh" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash
ck start-dialog-stash-hint-draft "C-e C-u${NL}/compact${NL}<CR>${NL}half typed violations=" "$(keys) violations=$(cat "$CC/violations" 2>/dev/null)"
reset; cc_reset 'half typed'; : > "$CC/dialog"; cc_draw; seq_set "switch 2" "switch 2" "switch 2"
env -i sleep 3600 & GONE=$!
printf '[ "$1" = 3 ] && kill %s\n' "$GONE" > "$CC/on-capture"
SC_CLAUDE_PID=$GONE send PreToolUse --arg tool_name Bash
wait "$GONE" 2>/dev/null
ck start-dialog-claude-gone "keys= switched=cswap switch 2 box=half typed violations=" "keys=$(keys) switched=$(switched) box=$(cc_rows) violations=$(cat "$CC/violations" 2>/dev/null)"
# ---- a queued message at the start (#106, story 43): /compact is queued behind it, no direct switch ----
# #102 measured that a /compact queued behind the user's message runs as a slash command of its own once that
# message's turn is over, so the flow starts as with an empty box. ahead=1: the next Stop is the turn before
# that message, so the phase stays queued through it (no stopping timeout while the message's turn runs).
reset; cc_reset; echo during-turn > "$CC/queued"; : > "$CC/busy"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-queued-compact "keys=/compact${NL}<CR> switched= state=queued ahead=1 interrupted=1" \
  "keys=$(keys) switched=$(switched) state=$(hw phase) ahead=$(hw ahead) interrupted=$(hw interrupted)"
ck start-queued-compact-out "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"additionalContext\":\"$STOP\"}}" "$(out)"
ck start-queued-compact-submitted "/compact $COMPACT" "$(head -n1 "$CC/submitted" 2>/dev/null)"
# a draft in the box under the queued message: the draft rules do not change (Ctrl+S, then /compact)
reset; cc_reset 'half typed'; echo during-turn > "$CC/queued"; : > "$CC/busy"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-queued-draft-stash "keys=C-s${NL}/compact${NL}<CR> switched= state=queued ahead=1 file=mode=stash" \
  "keys=$(keys) switched=$(switched) state=$(hw phase) ahead=$(hw ahead) file=$(head -n1 "$SDIR/smart-compact-draft" 2>/dev/null)"
# the queued message is the prompt that triggers the flow (sent while the turn runs: UserPromptSubmit fires at Enter,
# with the prompt drawn as queued): handled the same way, blocked and kept, and the turn still running gets the stop
# request with the main agent's next tool event (stop_pending)
reset; cc_reset; echo 'fix the bug' > "$CC/queued"; : > "$CC/busy"; cc_draw; seq_set "switch 2"
send UserPromptSubmit --arg prompt 'fix the bug'
ck start-queued-own-prompt "keys=/compact${NL}<CR> switched= state=queued ahead=1 stop_pending=1 interrupted=0 kept=fix the bug" \
  "keys=$(keys) switched=$(switched) state=$(hw phase) ahead=$(hw ahead) stop_pending=$(hw stop_pending) interrupted=$(hw interrupted) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null)"
ck start-queued-own-prompt-out "{\"decision\":\"block\",\"reason\":\"$REASON\"}" "$(out)"
# an idle prompt (nothing queued) is blocked as before, with no stop request and no ahead
reset; cc_reset; seq_set "switch 2"
send UserPromptSubmit --arg prompt 'fix the bug'
ck start-idle-prompt-no-ahead "keys=/compact${NL}<CR> ahead=0 stop_pending=0" "keys=$(keys) ahead=$(hw ahead) stop_pending=$(hw stop_pending)"
# ahead: the first Stop leaves queued (ahead used up), the next one moves on to stopping
reset; hw_state phase=queued ahead=1 interrupted=1
send Stop
ck queued-ahead-first-stop "queued 0 1" "$(hw phase) $(hw ahead) $(hw interrupted)"
send Stop
ck queued-ahead-second-stop "stopping 0" "$(hw phase) $(hw ahead)"
# the queued message was a command with no turn (no second Stop): the /compact runs while still queued
reset; hw_state phase=queued ahead=0 interrupted=1
send PreCompact --arg trigger manual
ck queued-ahead-precompact "compacting 0" "$(hw phase) $(hw ahead)"
# the stop request queued for the busy prompt goes out with the main agent's next tool call
reset; hw_state phase=queued ahead=1 stop_pending=1
send PreToolUse --arg tool_name Bash
ck start-queued-own-prompt-stop-delivered "stop_pending=0 interrupted=1 ahead=1" "stop_pending=$(hw stop_pending) interrupted=$(hw interrupted) ahead=$(hw ahead)"
# (#106 review, codex P2) a message queued after the start's look at the box and before the /compact: the /compact
# goes in behind it all the same, so the last look right before it is typed records ahead=1
# (captures: 1 the plan, 2 the start's look, 3 the last look before /compact)
q_late() { printf '%s\n' "$1 && [ ! -e '$CC/queued' ] && { echo later > '$CC/queued'; bash '$T/cc.sh' draw; }; true" > "$CC/on-capture"; }
reset; cc_reset; q_late '[ "$1" -ge 3 ]'; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-late-queued-ahead "keys=/compact${NL}<CR> state=queued ahead=1" "keys=$(keys) state=$(hw phase) ahead=$(hw ahead)"
# the same with a draft: queued after the Ctrl+S, before /compact is typed
reset; cc_reset 'half typed'; q_late "[ -e '$CC/stash' ]"; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-late-queued-stash-ahead "keys=C-s${NL}/compact${NL}<CR> state=queued ahead=1" "keys=$(keys) state=$(hw phase) ahead=$(hw ahead)"
# the turn before that message ends (Stop) between the /compact's CR and the write: stopping goes back to queued,
# that Stop counted as the one ahead
reset; cc_reset; q_late '[ "$1" -ge 3 ]'; seq_set "switch 2"
cat > "$T/onsend-stop.sh" <<ONSEND
bash '$T/cc.sh' send "\$@"
case "\$*" in *\$'\r'*)
  [ -e '$CC/stop-once' ] || { : > '$CC/stop-once'
    jq -n --arg tp '$TP' '{session_id: "sess1", transcript_path: \$tp, cwd: "/tmp", hook_event_name: "Stop"}' | '$T/hooks/smart-compact.sh' >/dev/null 2>&1; } ;;
esac
ONSEND
FAKE_ON_SEND="bash '$T/onsend-stop.sh' \"\$@\"" send PreToolUse --arg tool_name Bash
ck start-late-queued-stop-between "stop=yes state=queued ahead=0" "stop=$([ -e "$CC/stop-once" ] && echo yes || echo no) state=$(hw phase) ahead=$(hw ahead)"
# (closing review, codex P2) the user sends a prompt after the last look's capture is over and before /compact is
# typed: no capture sees it, but its UserPromptSubmit (fired at Enter, #102) finds the phase queued and records ahead=1
# under the lock, so the first Stop (the turn before that prompt) does not move on to stopping
reset; cc_reset; seq_set "switch 2"
cat > "$T/onsend-ups.sh" <<ONSEND
case "\$*" in *'/compact '*)
  [ -e '$CC/ups-once' ] || { : > '$CC/ups-once'
    jq -n --arg tp '$TP' '{session_id: "sess1", transcript_path: \$tp, cwd: "/tmp", hook_event_name: "UserPromptSubmit", prompt: "one more thing"}' \
      | '$T/hooks/smart-compact.sh' > '$CC/ups-out' 2>/dev/null; } ;;
esac
bash '$T/cc.sh' send "\$@"
ONSEND
FAKE_ON_SEND="bash '$T/onsend-ups.sh' \"\$@\"" send PreToolUse --arg tool_name Bash
ck start-late-prompt-ahead "ups=yes out= keys=/compact${NL}<CR> state=queued ahead=1" \
  "ups=$([ -e "$CC/ups-once" ] && echo yes || echo no) out=$(cat "$CC/ups-out" 2>/dev/null) keys=$(keys) state=$(hw phase) ahead=$(hw ahead)"
send Stop
ck start-late-prompt-first-stop "queued 0" "$(hw phase) $(hw ahead)"
# a prompt while queued with a stop request waiting (the busy-prompt start): one locked write does both, the stop
# request goes out (interrupted=1) and ahead=1
reset; hw_state phase=queued ahead=0 stop_pending=1
send UserPromptSubmit --arg prompt 'one more thing'
ck queued-prompt-ahead-stop-delivered "stop_pending=0 interrupted=1 ahead=1" "stop_pending=$(hw stop_pending) interrupted=$(hw interrupted) ahead=$(hw ahead)"
# stopping: the turn before the /compact is over, a prompt now is behind it and records nothing
reset; hw_state phase=stopping ahead=0
send UserPromptSubmit --arg prompt 'one more thing'
ck stopping-prompt-no-ahead "stopping 0" "$(hw phase) $(hw ahead)"
# a smart compact command while queued is no message for the queue (the hook blocks it, no turn)
reset; hw_state phase=queued ahead=0
send UserPromptSubmit --arg prompt '/smart-compact-pause'
ck queued-command-no-ahead "queued 0" "$(hw phase) $(hw ahead)"
# the flow cannot start for another reason (Ctrl+S does not empty the box): the direct switch, as before
reset; cc_reset 'half typed'; echo during-turn > "$CC/queued"; : > "$CC/cs-noop"; cc_draw; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
ck start-queued-cannot-start "keys=C-s switched=cswap switch 2 state=standby ahead=0" "keys=$(keys) switched=$(switched) state=$(hw phase) ahead=$(hw ahead)"

# ---- claude run in screen without the launcher: no tmux, so the direct switch and no key ----
# (a stub screen that only records calls is first on PATH: nothing may run it)
mkdir -p "$T/scrstub"; printf '#!/usr/bin/env bash\necho "screen $*" >> "%s"\n' "$T/scr.log" > "$T/scrstub/screen"; chmod +x "$T/scrstub/screen"
reset; : > "$T/scr.log"; cc_reset 'something else'; seq_set "switch 2" "switch 2" "switch 2"
(unset TMUX TMUX_PANE; export STY="$$.x" WINDOW=0 PATH="$T/scrstub:$PATH"; send PreToolUse --arg tool_name Bash)
ck start-in-screen-direct-switch "keys= switched=cswap switch 2 box=something else sent= screen=" \
  "keys=$(keys) switched=$(switched) box=$(cc_rows) sent=$(cat "$CC/submitted" 2>/dev/null) screen=$(cat "$T/scr.log")"

# ---- PostCompact without a stash: the box already holds what it will hold ----
# pc <prompt|-> <state args...>: a forced compacting with this blocked prompt, PostCompact run (helper: ok, no switch)
pc() {
  local p="$1"; shift
  reset; hw_state phase=compacting "$@"
  [ "$p" = - ] || printf '%s' "$p" > "$SDIR/smart-compact-prompt"
  eval "${PC_SETUP:-:}"
  send PostCompact --arg trigger manual
}
err_has() { grep -qF "$1" "$T/err" && echo yes || echo "no: $(cat "$T/err")"; }
# kept: the copy of the blocked prompt a note named (nothing when no note names one)
kept() { local f; f="$(sed -n 's/.*; it is kept in \(\/.*\)$/\1/p' "${1:-$T/err}" 2>/dev/null | tail -n1)"; [ -n "$f" ] && cat "$f" 2>/dev/null; }
cc_reset 'fix the bug'; pc 'fix the bug'
ck pc-prompt-equal "<CR>" "$(keys)"
ck pc-prompt-equal-state "standby" "$(hw phase)"
# (#136) the box is compared loosely: newlines and spaces read as space, a placeholder stands for a paste
# or an image whatever its content, the rest of the text has to be the same
cc_reset 'fix the bug'; pc 'fix the  bug'
ck pc-prompt-spaces-collapsed "<CR>" "$(keys)"
cc_reset 'fix thebug'; pc 'fix the bug'
ck pc-prompt-space-removed-differs "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: differs)')"
cc_reset 'fix the bug more'; pc 'fix the bug'
ck pc-prompt-edited-differs "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: differs)')"
cc_reset hello world again; FAKE_PANE_WIDTH=14 pc 'hello world again'
ck pc-prompt-wrapped "<CR>" "$(keys)"
cc_reset 'line one' 'line two'; pc $'line one\nline two'
ck pc-prompt-multiline-restored "<CR>" "$(keys)"
cc_reset 'line one' '' '  indented'; pc $'line one\n\n  indented'
ck pc-prompt-blank-line-indent "<CR>" "$(keys)"
# a wrap inside CJK text has no space in the original, whatever the pane's width
cc_reset '修正這個錯' '誤然後跑測' '試'; pc '修正這個錯誤然後跑測試'
ck pc-prompt-cjk-soft-wrap "<CR>" "$(keys)"
# the stash came back first and the prompt follows it on the next row: not the prompt as it was
cc_reset 'my stash' 'fix the bug'; pc 'fix the bug'
ck pc-prompt-after-stash-differs "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: differs)')"
cc_reset; pc 'fix it'
ck pc-prompt-empty-cleared "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: empty)')"
# `[Pasted text …]` stands for one <pasted_content> of the prompt: nothing is pasted, its lines are not compared
PP=$'fix \n\n<pasted_content id="ab12">\np1\np2\np3\np4\np5\n</pasted_content id="ab12">\n'
cc_reset 'fix [Pasted text #7 +4 lines]'; pc "$PP"
ck pc-prompt-pasted "keys=<CR> pastes=0" "keys=$(keys) pastes=$(pastes)"
cc_reset 'fix [Pasted text #7 +9 lines]'; pc "$PP"
ck pc-prompt-pasted-lines-not-compared "<CR>" "$(keys)"
cc_reset 'fix [Pasted text #7' '+4 lines]'; pc "$PP"
ck pc-prompt-pasted-wrapped "<CR>" "$(keys)"
cc_reset '[Pasted text #2 +4 lines]after'; pc $'\n\n<pasted_content id="x">\n1\n2\n3\n4\n5\n</pasted_content id="x">\n\nafter'
ck pc-prompt-pasted-glued "<CR>" "$(keys)"
PP2=$'a \n\n<pasted_content id="x">\n1\n2\n3\n4\n</pasted_content id="x">\n and \n\n<pasted_content id="y">\n5\n6\n7\n8\n9\n</pasted_content id="y">\n'
cc_reset 'a [Pasted text #3 +3 lines] and [Pasted text #4 +4 lines]'; pc "$PP2"
ck pc-prompt-pasted-two "keys=<CR> pastes=0" "keys=$(keys) pastes=$(pastes)"
cc_reset 'fix [Pasted text #7 +4 lines] [Pasted text #8 +4 lines]'; pc "$PP"
ck pc-prompt-pasted-count-differs "keys= pastes=0 note=yes" "keys=$(keys) pastes=$(pastes) note=$(err_has 'not resubmitted (input box: differs)')"
# `[Image #N]` stands for an image of the prompt, its number is not compared
cc_reset 'look at [Image #5] please'; pc 'look at [Image #1] please'
ck pc-prompt-image "<CR>" "$(keys)"
cc_reset 'look at please'; pc 'look at [Image #1] please'
ck pc-prompt-image-removed-differs "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: differs)')"
# a placeholder cut in two at the row's edge (E14: 47 CJK characters and then an image)
CJK47="$(printf '中%.0s' $(seq 47))"
cc_reset "${CJK47}[I" 'mage #1]'; pc "${CJK47}[Image #1]"
ck pc-prompt-image-hard-cut "<CR>" "$(keys)"
cc_reset "${CJK47}[I" 'mage #1]x'; pc "${CJK47}[Image #1]"
ck pc-prompt-image-hard-cut-edited-differs "" "$(keys)"
# `[...Truncated text …]` stands for any stretch of the prompt
LONGP="1 $(printf 'w%.0s' $(seq 60))"$'\n'"2 middle line"$'\n'"3 $(printf 'z%.0s' $(seq 40))"
cc_reset "1 wwwww[...Truncated text #4 +2 lines...]zzz"; pc "$LONGP"
ck pc-prompt-truncated "<CR>" "$(keys)"
cc_reset "1 wwwww[...Truncated text #4 +2 lines...]zzzq"; pc "$LONGP"
ck pc-prompt-truncated-edited-differs "" "$(keys)"
cc_reset 'see [✦ Team setup guide #3] ok'; pc 'see the whole guide here ok'
ck pc-prompt-team-guide "<CR>" "$(keys)"
# taller than the box: the rows shown (with `↑ 10 more`) have to be found in the prompt in order
TALL=(); for i in $(seq 1 20); do TALL+=("line $i"); done
cc_reset "${TALL[@]}"; echo 10 > "$CC/view"; cc_draw; pc "$(printf '%s\n' "${TALL[@]}")"
ck pc-prompt-partial-view "<CR>" "$(keys)"
cc_reset "${TALL[@]:0:19}" 'line 20 edited'; echo 10 > "$CC/view"; cc_draw; pc "$(printf '%s\n' "${TALL[@]}")"
ck pc-prompt-partial-view-edited-differs "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: differs)')"
# (#136 review) nothing hidden below: the last row shown is the prompt's end, so its last rows deleted are seen
cc_reset "${TALL[@]:0:18}"; echo 10 > "$CC/view"; cc_draw; pc "$(printf '%s\n' "${TALL[@]}")"
ck pc-prompt-partial-view-tail-deleted-differs "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: differs)')"
# a draft was put aside this time and rows are hidden above: they can be that draft, so no CR
cc_reset 'my draft' "${TALL[@]}"; echo 10 > "$CC/view"; cc_draw
PC_SETUP="printf 'mode=retype\\nreadable=1\\nmy draft\\n' > '$SDIR/smart-compact-draft'" pc "$(printf '%s\n' "${TALL[@]}")"
ck pc-prompt-partial-view-after-draft-differs "keys=0 note=yes" "keys=$(keys | grep -c '<CR>') note=$(err_has 'not resubmitted (input box: tall)')"
cc_reset; pc '/review the diff'
ck pc-prompt-empty-slash "/review the diff${NL}<CR>" "$(keys)"
cc_reset; pc $'/review\nthe diff'
ck pc-prompt-empty-slash-multiline "keys=/review${NL}M-Enter${NL}the diff${NL}<CR> pastes=0 sent=/review${NL}the diff${NL}<CR>" "keys=$(keys) pastes=$(pastes) sent=$(cat "$CC/submitted" 2>/dev/null)"
# (#136) a slash command's text is typed, at most 200 characters per send-keys (Claude Code takes ~800 at once
# for a paste, and a pasted slash command is no command)
LONGS="/echo $(printf 'y%.0s' $(seq 900))"
cc_reset; pc "$LONGS"
ck pc-slash-long-chunked "typed=5 pastes=0 sent=${LONGS}${NL}<CR>" "typed=$(keys | grep -vc '<CR>') pastes=$(pastes) sent=$(cat "$CC/submitted" 2>/dev/null)"
# the image of a slash command goes back as a bracketed paste of its file's path, where [Image #N] was
: > "$T/pic.png"; printf '%s\n' "$T/pic.png" > "$T/images.list"
img_setup() { cp "$T/images.list" "$CC/images"; }
cc_reset; img_setup; PC_SETUP="printf '%s\\n' '$T/pic.png' > '$SDIR/smart-compact-prompt-images'" pc '/echo look at [Image #2] please'
ck pc-slash-image-attachments "keys=/echo look at ${NL} please${NL}<CR> pastes=1 sent=/echo look at [Image #1] please${NL}<CR>" "keys=$(keys) pastes=$(pastes) sent=$(cat "$CC/submitted" 2>/dev/null)"
# no attachments (Claude Code 2.1.346): the image Claude Code keeps in the session directory as images/<N>.png
cc_reset; printf '%s\n' "$SDIR/images/2.png" > "$CC/images"
PC_SETUP="mkdir -p '$SDIR/images'; : > '$SDIR/images/2.png'" pc '/echo look at [Image #2] please'
ck pc-slash-image-fallback-dir "keys=/echo look at ${NL} please${NL}<CR> pastes=1" "keys=$(keys) pastes=$(pastes)"
# the file is gone: a marker that is no placeholder goes in its place, no CR (it would send the prompt without its
# image), and a copy of the prompt with its image paths is kept
cc_reset; img_setup; PC_SETUP="printf '%s\\n' '$T/gone.png' > '$SDIR/smart-compact-prompt-images'" pc '/echo look at [Image #2] please'
ck pc-slash-image-missing "keys=/echo look at ${NL}[圖片遺失 #2]${NL} please pastes=0 note=yes copy=/echo look at [Image #2] please${NL}${NL}# images:${NL}$T/gone.png" \
  "keys=$(keys) pastes=$(pastes) note=$(err_has 'an image file is gone') copy=$(kept)"
# (#136) two images, the second pasted in front of the first: attachments are in the order of the numbers, not of
# the text (measured on 2.1.351), so [Image #2] gets the second path
: > "$T/a.png"; : > "$T/b.png"; printf '%s\n' "$T/a.png" "$T/b.png" > "$T/images2.list"
cc_reset; cp "$T/images2.list" "$CC/images"
PC_SETUP="printf '%s\\n' '$T/a.png' '$T/b.png' > '$SDIR/smart-compact-prompt-images'" pc '/echo [Image #2] mid [Image #1]'
ck pc-slash-two-images-order "order=$T/b.png|$T/a.png keys=<CR>" "order=$(paste -sd'|' "$CC/pasted-images" 2>/dev/null) keys=$(keys | tail -n1)"
# attachments first, images/<N> (keyed by the number) for an image whose attachment is gone
cc_reset; printf '%s\n' "$SDIR/images/1.png" "$T/b.png" > "$CC/images"
PC_SETUP="mkdir -p '$SDIR/images'; : > '$SDIR/images/1.png'; printf '%s\\n' '$T/gone.png' '$T/b.png' > '$SDIR/smart-compact-prompt-images'" pc '/echo [Image #2] mid [Image #1]'
ck pc-slash-two-images-mixed "order=$T/b.png|$SDIR/images/1.png keys=<CR>" "order=$(paste -sd'|' "$CC/pasted-images" 2>/dev/null) keys=$(keys | tail -n1)"
# the image's placeholder shows a moment after the paste: the text after it waits for it
cc_reset; img_setup; : > "$CC/image-late"; PC_SETUP="printf '%s\\n' '$T/pic.png' > '$SDIR/smart-compact-prompt-images'" pc '/echo look at [Image #2] please'
ck pc-slash-image-late "sent=/echo look at [Image #1] please${NL}<CR>" "sent=$(cat "$CC/submitted" 2>/dev/null)"
# (#136 review) tmux reads a typed piece starting with - as a flag (so it goes after --) and a ; ending it as a
# command separator (so trailing ;s go as hex keys)
cc_reset; pc $'/echo\n- a\n- b'
ck pc-slash-bullets "keys=/echo${NL}M-Enter${NL}-- - a${NL}M-Enter${NL}-- - b${NL}<CR> sent=/echo${NL}- a${NL}- b${NL}<CR>" "keys=$(keys) sent=$(cat "$CC/submitted" 2>/dev/null)"
cc_reset; pc $'/echo a;\nb;;'
ck pc-slash-semicolons "keys=/echo a${NL}-H 3b${NL}M-Enter${NL}b${NL}-H 3b 3b${NL}<CR> sent=/echo a;${NL}b;;${NL}<CR>" "keys=$(keys) sent=$(cat "$CC/submitted" 2>/dev/null)"
# a piece of spaces only between two images is not waited for (it does not show in the box's text)
cc_reset; printf '%s\n' "$T/a.png" "$T/b.png" > "$CC/images"
PC_SETUP="printf '%s\\n' '$T/a.png' '$T/b.png' > '$SDIR/smart-compact-prompt-images'" pc '/echo [Image #1] [Image #2]'
ck pc-slash-space-between-images "keys=<CR> fast=yes" "keys=$(keys | tail -n1) fast=$([ "$(cat "$CC/ncap")" -lt 30 ] && echo yes || echo "no: $(cat "$CC/ncap") captures")"
# (#136 round 3) the box draws a typed piece in two steps: the next piece waits until the box ends with the whole one
L300="/echo $(printf 'z%.0s' $(seq 300))"
cc_reset; : > "$CC/type-late"; pc "$L300"
ck pc-slash-typed-redraw-late "violations= sent=${L300}${NL}<CR>" "violations=$(cat "$CC/violations" 2>/dev/null) sent=$(cat "$CC/submitted" 2>/dev/null)"
# a full-width space is no ASCII space: kept in what the box has to end with, so the piece is not waited out
cc_reset; pc '/echo 中文　全形 then more'
ck pc-slash-fullwidth-space "keys=<CR> fast=yes" "keys=$(keys | tail -n1) fast=$([ "$(cat "$CC/ncap")" -lt 30 ] && echo yes || echo "no: $(cat "$CC/ncap") captures")"
# pieces of ;s only, starting with -, a multi-byte character before ;, and 20 ;s (sent 16 at most at a time)
SEMI20="a$(printf ';%.0s' $(seq 20))"
cc_reset; pc $'/echo\n;;\n-x;\n中;\n'"$SEMI20"
ck pc-slash-semicolon-shapes "keys=/echo${NL}M-Enter${NL}-H 3b 3b${NL}M-Enter${NL}-- -x${NL}-H 3b${NL}M-Enter${NL}中${NL}-H 3b${NL}M-Enter${NL}a${NL}-H$(printf ' 3b%.0s' $(seq 16))${NL}-H 3b 3b 3b 3b${NL}<CR> sent=/echo${NL};;${NL}-x;${NL}中;${NL}${SEMI20}${NL}<CR>" "keys=$(keys) sent=$(cat "$CC/submitted" 2>/dev/null)"
# CJK text is cut by characters, at most 200 per send-keys
CJK250="/echo $(printf '中%.0s' $(seq 250))"
cc_reset; pc "$CJK250"
ck pc-slash-long-cjk "typed=2 sent=${CJK250}${NL}<CR>" "typed=$(keys | grep -vc '<CR>') sent=$(cat "$CC/submitted" 2>/dev/null)"
# (#136 review) Claude Code does not put a slash command back, so when it is not resubmitted a copy is kept and named:
# the user typed something meanwhile, a dialog, the box filled right before the put-back, a key that failed
cc_reset 'something new'; pc '/review the diff'
ck pc-slash-kept-differs "keys= note=yes copy=/review the diff" "keys=$(keys) note=$(err_has 'not resubmitted (input box: differs); it is kept in') copy=$(kept)"
cc_reset; : > "$CC/dialog"; cc_draw; pc '/review the diff'
ck pc-slash-kept-dialog "keys= copy=/review the diff" "keys=$(keys) copy=$(kept)"
cc_reset; printf '[ "$1" = 3 ] && { printf "%%s\\n" "typing" > "%s"; bash "%s" draw; }; true\n' "$CC/rows" "$T/cc.sh" > "$CC/on-capture"; pc '/review the diff'
ck pc-slash-kept-filled "keys= copy=/review the diff" "keys=$(keys) copy=$(kept)"
cc_reset; FAKE_FAIL_LIT='/review the diff' pc '/review the diff'
ck pc-slash-kept-key-failed "note=yes copy=/review the diff" "note=$(err_has 'the keys or the paste that put it back failed); it is kept in') copy=$(kept)"
# a prompt Claude Code put back is in the box: no copy
cc_reset 'fix the bug more'; pc 'fix the bug'
ck pc-prompt-differs-no-copy "copy=" "copy=$(kept)"
# the box changes between the two reads of the comparison: it is read again until it holds still, then differs
cc_reset 'fix the bug'
printf '[ "$1" = 3 ] && { printf "%%s\\n" "fix the bugx" > "%s"; bash "%s" draw; }\n' "$CC/rows" "$T/cc.sh" > "$CC/on-capture"
pc 'fix the bug'
ck pc-prompt-changing "keys= box=fix the bugx" "keys=$(keys) box=$(cc_rows)"
# a dialog is open over the restored prompt: no CR (Enter would only queue it)
cc_reset 'fix the bug'; : > "$CC/dialog"; cc_draw; pc 'fix the bug'
ck pc-prompt-dialog "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: dialog)')"
# typed back right after /compact (stash hint): only compared, 繼續 not sent over it
cc_reset 'fix the bug'
reset; hw_state phase=compacting interrupted=1; printf 'mode=retype\nreadable=1\nfix the bug\n' > "$SDIR/smart-compact-draft"
send PostCompact --arg trigger manual
ck pc-retype-confirmed "keys= back=yes cont=yes gone=yes" "keys=$(keys) back=$(err_has 'the draft is back') cont=$(err_has '繼續 not sent (input box: draft)') gone=$([ -e "$SDIR/smart-compact-draft" ] && echo no || echo yes)"
cc_reset
reset; hw_state phase=compacting interrupted=1; printf 'mode=retype\nreadable=1\nfix the bug\n' > "$SDIR/smart-compact-draft"
send PostCompact --arg trigger manual
ck pc-retype-gone-continue "keys=繼續${NL}<CR> note=yes" "keys=$(keys) note=$(err_has 'did not come back')"
cc_reset 'fix the bug'; printf '↓ 2 more' > "$CC/more"; cc_draw
reset; hw_state phase=compacting interrupted=0; printf 'mode=retype\nreadable=1\nfix the bug\n' > "$SDIR/smart-compact-draft"
env -i sleep 3600 & FOLLOWER_CLAUDE=$!
SC_CLAUDE_PID=$FOLLOWER_CLAUDE send PostCompact --arg trigger manual
ck pc-retype-unreadable-no-keys "" "$(keys)"
# (the follower it left waiting stops once claude is gone)
kill "$FOLLOWER_CLAUDE"; wait "$FOLLOWER_CLAUDE" 2>/dev/null; sleep 0.5
# no draft, no prompt: 繼續 into an empty box as before
cc_reset; pc - interrupted=1
ck pc-plain-continue "繼續${NL}<CR>" "$(keys)"

# ---- a queued message (#101): the user sent something during PostCompact ----
# Claude Code sends it once the hook is over, so whatever this flow typed would pile onto it.
# q_on: a queued message in the model (drawn above the box)
q_on() { echo 'during-hook' > "$CC/queued"; cc_draw; }
cc_reset 'fix the bug'; q_on; pc 'fix the bug'
ck pc-queued-prompt "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: queued)')"
cc_reset; q_on; pc 'fix the bug'
ck pc-queued-prompt-empty "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: queued)')"
cc_reset; q_on; pc '/review the diff'
ck pc-queued-slash-not-typed "keys= note=yes copy=/review the diff" "keys=$(keys) note=$(err_has 'not resubmitted (input box: queued)') copy=$(kept)"
cc_reset; q_on; pc - interrupted=1
ck pc-queued-no-continue "keys= note=yes" "keys=$(keys) note=$(err_has '繼續 not sent (input box: queued)')"
cc_reset 'fix the bug'; q_on
reset; hw_state phase=compacting interrupted=1; printf 'mode=retype\nreadable=1\nfix the bug\n' > "$SDIR/smart-compact-draft"
send PostCompact --arg trigger manual
ck pc-queued-retype "keys= note=yes" "keys=$(keys) note=$(err_has '繼續 not sent (input box: queued)')"
# a stash: no follower is left behind to press Enter once the queued message has gone out
cc_reset; printf '%s\n' 'fix the bug' > "$CC/stash"; q_on
reset; hw_state phase=compacting; printf 'fix the bug' > "$SDIR/smart-compact-prompt"; printf 'mode=stash\nreadable=1\nfix the bug\n' > "$SDIR/smart-compact-draft"
send PostCompact --arg trigger manual
ck pc-queued-stash-no-follower "keys= note=yes follower=no" "keys=$(keys) note=$(err_has 'not resubmitted (input box: queued)') follower=$(grep -q 'follower started' "$SDIR/smart-compact-restore.log" 2>/dev/null && echo yes || echo no)"
# the race (spec #92 Testing Decisions): the message is queued after the capture that decided, before
# the key goes in. One more look right before the key catches it.
# q_at <n>: the queued message appears at the n-th capture from now
q_at() { printf '[ "$1" -ge %s ] && [ ! -e "%s" ] && { echo during-hook > "%s"; bash "%s" draw; }; true\n' "$1" "$CC/queued" "$CC/queued" "$T/cc.sh" > "$CC/on-capture"; }
# capture 1 decides, the comparison reads the box (state, rows) until two reads agree (2-5), 6 is the last look
cc_reset 'fix the bug'; q_at 6; pc 'fix the bug'
ck pc-queued-race-cr "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: queued)')"
cc_reset; q_at 2; pc - interrupted=1
ck pc-queued-race-continue "keys= note=yes" "keys=$(keys) note=$(err_has '繼續 not sent (input box: queued)')"
# a blocked slash command is typed back into the empty box: the last look before typing it (capture 3, after
# the first look and the comparison's one read of the empty box) sees the queued message, nothing typed
cc_reset; q_at 3; pc '/review the diff'
ck pc-queued-race-typed-back "keys= note=yes" "keys=$(keys) note=$(err_has 'not resubmitted (input box: queued)')"
# the same with a multi-line slash command, which goes back as one bracketed paste (#99): no paste either
cc_reset; q_at 3; pc $'/review\nthe diff'
ck pc-queued-race-multiline-put "keys= pastes=0 note=yes" "keys=$(keys) pastes=$(pastes) note=$(err_has 'not resubmitted (input box: queued)')"
# (the same rows with nothing queued: the keys go in after that many captures, so the rows above hit the last look)
cc_reset 'fix the bug'; pc 'fix the bug'
ck pc-queued-race-cr-control "<CR> captures=6" "$(keys) captures=$(cat "$CC/ncap")"
cc_reset; pc - interrupted=1
ck pc-queued-race-continue-control "繼續${NL}<CR> captures=2" "$(keys) captures=$(cat "$CC/ncap")"

# ---- a prompt while the hold of a foreign compact waits (#106, story 44) ----
# A round is on and a compact of neither flow ends (Claude Code's auto-compact in a turn, during which
# UserPromptSubmit fires at Enter): __forced_hold_foreign holds the PostCompact. A prompt then is kept and
# blocked like the one that starts the forced flow, the hold goes on, and once it is over the prompt goes
# back by the blocked prompt's rules: a CR only when the box holds it as it was, a slash command (which
# Claude Code does not put back) or a multi-line one put back first, nothing into a queued box or a dialog.
BOARDF="$SC_TMP_BASE/smart-compact-round"
# hold_on: a board, sidA in standby, the PostCompact of an auto-compact held in the background (HPID)
hold_on() {
  reset; mkdir -p "$SC_TMP_BASE"; printf 'started %s\n' "$(date +%s)" > "$BOARDF"
  jq -n --arg tp "$TP" '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: "PostCompact", trigger: "auto"}' \
    | SMART_COMPACT_ROUND_POLL_SEC=0.2 "$T/hooks/smart-compact.sh" >"$T/hout" 2>"$T/herr" & HPID=$!
  local i; for ((i = 0; i < 50; i++)); do [ "$(hw held)" = 1 ] && break; sleep 0.1; done
}
# hold_off: the round ends (board deleted); waits up to 5 s for the held hook to end
hold_off() {
  rm -f "$BOARDF"
  local i; for ((i = 0; i < 50; i++)); do kill -0 "$HPID" 2>/dev/null || break; sleep 0.1; done
  kill -0 "$HPID" 2>/dev/null && HELD_END=running || HELD_END=done
  wait "$HPID" 2>/dev/null
}
herr_has() { grep -qF "$1" "$T/herr" && echo yes || echo "no: $(cat "$T/herr")"; }
# put_back <row...>: what Claude Code does with a blocked prompt (the model does not): the rows in the box
put_back() { printf '%s\n' "$@" > "$CC/rows"; cc_draw; }

cc_reset; hold_on
send UserPromptSubmit --arg prompt 'fix the bug'
ck hold-prompt-blocked "out={\"decision\":\"block\",\"reason\":\"$REASON\"} kept=fix the bug phase=waiting held=1 keys=" \
  "out=$(out) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null) phase=$(hw phase) held=$(hw held) keys=$(keys)"
put_back 'fix the bug'
hold_off
ck hold-prompt-resubmitted "end=done keys=<CR> sent=fix the bug phase=standby kept=" \
  "end=$HELD_END keys=$(keys) sent=$(head -n1 "$CC/submitted" 2>/dev/null) phase=$(hw phase) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null)"
# (#136 review) a slash command with an image while the hold waits: its image's path is kept, and the image goes
# back by it once the hold is over
cc_reset; img_setup; hold_on
send UserPromptSubmit --arg prompt '/echo look at [Image #3]' \
  --argjson attachments "[{\"type\":\"image\",\"media_type\":\"image/png\",\"file_path\":\"$T/pic.png\"}]"
ck hold-prompt-images-kept "$T/pic.png" "$(cat "$SDIR/smart-compact-prompt-images" 2>/dev/null)"
hold_off
ck hold-prompt-slash-image "pasted=$T/pic.png sent=/echo look at [Image #1]${NL}<CR>" "pasted=$(cat "$CC/pasted-images" 2>/dev/null) sent=$(cat "$CC/submitted" 2>/dev/null)"
# a multi-line prompt Claude Code put back as it was: one CR
cc_reset; hold_on
send UserPromptSubmit --arg prompt $'first line\nsecond line'
put_back 'first line' 'second line'
hold_off
ck hold-prompt-multiline "keys=<CR> sent=first line${NL}second line${NL}<CR>" "keys=$(keys) sent=$(cat "$CC/submitted" 2>/dev/null)"
# a multi-line slash command, which Claude Code does not put back: typed back (M-Enter for the newline), compared, a CR
cc_reset; hold_on
send UserPromptSubmit --arg prompt $'/review\nthe diff'
hold_off
ck hold-prompt-multiline-slash "pastes=0 keys=/review${NL}M-Enter${NL}the diff${NL}<CR> sent=/review${NL}the diff${NL}<CR>" "pastes=$(pastes) keys=$(keys) sent=$(cat "$CC/submitted" 2>/dev/null)"
# the user cleared the put-back prompt meanwhile: nothing sent
cc_reset; hold_on
send UserPromptSubmit --arg prompt 'fix the bug'
hold_off
ck hold-prompt-cleared "keys= note=yes" "keys=$(keys) note=$(herr_has 'not resubmitted (input box: empty)')"
# a queued message, or a dialog, when the hold is over: nothing sent
cc_reset; hold_on
send UserPromptSubmit --arg prompt 'fix the bug'
put_back 'fix the bug'; echo 'later' > "$CC/queued"; cc_draw
hold_off
ck hold-prompt-queued "keys= note=yes" "keys=$(keys) note=$(herr_has 'not resubmitted (input box: queued)')"
cc_reset; hold_on
send UserPromptSubmit --arg prompt 'fix the bug'
put_back 'fix the bug'; : > "$CC/dialog"; cc_draw
hold_off
ck hold-prompt-dialog "keys= violations= note=yes" "keys=$(keys) violations=$(cat "$CC/violations" 2>/dev/null) note=$(herr_has 'not resubmitted (input box: dialog)')"
# queued after the comparison, right before the CR (the last look catches it)
cc_reset; hold_on
send UserPromptSubmit --arg prompt 'fix the bug'
put_back 'fix the bug'; echo 0 > "$CC/ncap"
printf '[ "$1" -ge 6 ] && [ ! -e "%s" ] && { echo later > "%s"; bash "%s" draw; }; true\n' "$CC/queued" "$CC/queued" "$T/cc.sh" > "$CC/on-capture"
hold_off
ck hold-prompt-queued-race "keys= note=yes" "keys=$(keys) note=$(herr_has 'not resubmitted (input box: queued)')"
# (#106 review, codex P2) the round ends while the UserPromptSubmit hook that blocked the prompt is still running:
# Claude Code still shows the prompt as queued, and puts it back only once that hook is over. The held hook waits
# for the process named in smart-compact-prompt-hook (here a stand-in), then up to 1 s for a box still queued.
pstart() { sed 's/.*) //' "/proc/$1/stat" | cut -d' ' -f20; }
# hook_race <hook ends after> <box redrawn after>: the prompt is blocked, then made to look as if its hook still ran
hook_race() {
  send UserPromptSubmit --arg prompt 'fix the bug'
  echo 'fix the bug' > "$CC/queued"; cc_draw
  sleep "$1" & SPID=$!
  printf '%s %s\n' "$SPID" "$(pstart "$SPID")" > "$SDIR/smart-compact-prompt-hook"
  ( sleep "$2"; rm -f "$CC/queued"; put_back 'fix the bug' ) & RPID=$!
}
cc_reset; hold_on; hook_race 1.5 1.4
hold_off; wait "$SPID" "$RPID" 2>/dev/null
ck hold-prompt-hook-still-running "keys=<CR> sent=fix the bug" "keys=$(keys) sent=$(head -n1 "$CC/submitted" 2>/dev/null)"
# the hook is over a moment before Claude Code redraws the box: the queued box gets up to 1 s
cc_reset; hold_on; hook_race 0.8 1.3
hold_off; wait "$SPID" "$RPID" 2>/dev/null
ck hold-prompt-hook-box-late "keys=<CR> sent=fix the bug" "keys=$(keys) sent=$(head -n1 "$CC/submitted" 2>/dev/null)"
# the hook does not end within SMART_COMPACT_PROMPT_HOOK_WAIT_SEC: not sent, a note
cc_reset; SMART_COMPACT_PROMPT_HOOK_WAIT_SEC=1 hold_on; hook_race 30 0.5
hold_off; kill "$SPID" 2>/dev/null; wait "$SPID" "$RPID" 2>/dev/null
ck hold-prompt-hook-timeout "keys= note=yes" "keys=$(keys) note=$(herr_has 'not resubmitted (its UserPromptSubmit hook did not end)')"
# (#106 review) the hook file is written through the entry: the pid and start time of hooks/smart-compact.sh itself
# (the blocking UserPromptSubmit runs as its child), read here while the entry waits on its stdin
cc_reset; hold_on
rm -f "$T/ein"; mkfifo "$T/ein"
"$T/hooks/smart-compact.sh" < "$T/ein" > "$T/out" 2>"$T/err" & EPID=$!
sleep 0.2; EST="$(pstart "$EPID")"
jq -n --arg tp "$TP" '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: "UserPromptSubmit", prompt: "fix the bug"}' > "$T/ein"
wait "$EPID"
ck hold-prompt-hook-file-entry "out={\"decision\":\"block\",\"reason\":\"$REASON\"} hook=$EPID $EST" "out=$(out) hook=$(cat "$SDIR/smart-compact-prompt-hook" 2>/dev/null)"
put_back 'fix the bug'
hold_off
ck hold-prompt-hook-file-entry-sent "keys=<CR> sent=fix the bug" "keys=$(keys) sent=$(head -n1 "$CC/submitted" 2>/dev/null)"
# a background agent's hand-back is not the user speaking: never blocked
cc_reset; hold_on
send UserPromptSubmit --arg prompt '<task-notification> done'
ck hold-handback-not-blocked "out= kept=" "out=$(out) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null)"
hold_off
# unhold (SIGTERM to the held hook): the hold ends and nothing is sent, the prompt stays where Claude Code put it
cc_reset; hold_on
send UserPromptSubmit --arg prompt 'fix the bug'
put_back 'fix the bug'
kill -TERM "$(hw pc_pid)" 2>/dev/null
for ((i = 0; i < 30; i++)); do kill -0 "$HPID" 2>/dev/null || break; sleep 0.1; done
ck hold-prompt-unhold "keys= phase=standby box=fix the bug kept=" "keys=$(keys) phase=$(hw phase) box=$(cc_rows) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null)"
hold_off
# (#106 review) the resubmitted prompt meets a gate that still says switch: right after the compact the hold
# followed, the context is below SMART_COMPACT_MIN_CONTEXT (no assistant record after the compact boundary), so
# the forced flow cannot start again: a direct switch, the prompt passes, no second /compact, no loop
mkdir -p "$(dirname "$TP")"
printf '%s\n' '{"type":"assistant","isSidechain":false,"message":{"model":"claude-fake","role":"assistant","usage":{"input_tokens":0,"cache_read_input_tokens":300000,"cache_creation_input_tokens":0,"output_tokens":5}}}' \
  '{"type":"system","subtype":"compact_boundary"}' '{"type":"user","message":{"role":"user","content":"summary"}}' > "$TP"
cc_reset; hold_on
send UserPromptSubmit --arg prompt 'fix the bug'
put_back 'fix the bug'
hold_off
seq_set "switch 2" "switch 2" "switch 2"
send UserPromptSubmit --arg prompt 'fix the bug'
ck hold-resubmit-gate-switch "keys=<CR> out= switched=cswap switch 2 phase=standby" "keys=$(keys) out=$(out) switched=$(switched) phase=$(hw phase)"
rm -f "$TP"
# no hold (no board): a prompt in standby passes the gate as before
cc_reset; reset
send UserPromptSubmit --arg prompt 'fix the bug'
ck no-hold-prompt-passes "out= kept=" "out=$(out) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null)"

# ---- a prompt while the forced flow's own PostCompact waits (#120) ----
# The same as the hold above, but the compact is the forced flow's own (interrupted=1, held=0): the prompt is kept
# and blocked, goes back by the blocked prompt's rules once the wait is over, and 繼續 never goes out after it.
# own_on: a board, the forced flow's own compact, its PostCompact waiting in the background (HPID)
own_on() {
  reset; mkdir -p "$SC_TMP_BASE"; printf 'started %s\n' "$(date +%s)" > "$BOARDF"
  hw_state phase=compacting interrupted=1
  jq -n --arg tp "$TP" '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: "PostCompact", trigger: "manual"}' \
    | SMART_COMPACT_ROUND_POLL_SEC=0.2 "$T/hooks/smart-compact.sh" >"$T/hout" 2>"$T/herr" & HPID=$!
  local i; for ((i = 0; i < 50; i++)); do [ "$(hw phase)" = waiting ] && break; sleep 0.1; done
}
cc_reset; own_on
send UserPromptSubmit --arg prompt 'fix the bug'
ck own-wait-prompt-blocked "out={\"decision\":\"block\",\"reason\":\"$REASON\"} kept=fix the bug phase=waiting held=0 interrupted=0 keys=" \
  "out=$(out) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null) phase=$(hw phase) held=$(hw held) interrupted=$(hw interrupted) keys=$(keys)"
put_back 'fix the bug'
hold_off
ck own-wait-prompt-resubmitted "end=done keys=<CR> sent=fix the bug phase=standby kept=" \
  "end=$HELD_END keys=$(keys) sent=$(head -n1 "$CC/submitted" 2>/dev/null) phase=$(hw phase) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null)"
# the user cleared the put-back prompt: neither the prompt nor 繼續
cc_reset; own_on
send UserPromptSubmit --arg prompt 'fix the bug'
hold_off
ck own-wait-prompt-cleared "keys= note=yes" "keys=$(keys) note=$(herr_has 'not resubmitted (input box: empty)')"
# the hook that blocked the prompt does not end in time: not resubmitted, and no 繼續 either
cc_reset; SMART_COMPACT_PROMPT_HOOK_WAIT_SEC=1 own_on; hook_race 30 0.5
hold_off; kill "$SPID" 2>/dev/null; wait "$SPID" "$RPID" 2>/dev/null
ck own-wait-prompt-hook-timeout "keys= note=yes" "keys=$(keys) note=$(herr_has 'not resubmitted (its UserPromptSubmit hook did not end)')"
# the same while the box still shows the prompt as queued: that one note, nothing about the box
cc_reset; SMART_COMPACT_PROMPT_HOOK_WAIT_SEC=1 own_on; hook_race 30 30
hold_off; kill "$SPID" "$RPID" 2>/dev/null; wait "$SPID" "$RPID" 2>/dev/null
ck own-wait-prompt-hook-timeout-queued "keys= notes=1" "keys=$(keys) notes=$(grep -c '^smart-compact: account switched' "$T/herr")"
# a background agent's hand-back is not the user speaking: never blocked, and 繼續 still goes out
cc_reset; own_on
send UserPromptSubmit --arg prompt '<task-notification> done'
ck own-wait-handback-not-blocked "out= kept= interrupted=1" "out=$(out) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null) interrupted=$(hw interrupted)"
hold_off
ck own-wait-handback-continue "keys=繼續${NL}<CR>" "keys=$(keys)"
# (review focus) a TERM ends the wait (unhold): nothing sent, the prompt file gone, the prompt stays in the box
cc_reset; own_on
send UserPromptSubmit --arg prompt 'fix the bug'
put_back 'fix the bug'
kill -TERM "$(hw pc_pid)" 2>/dev/null
for ((i = 0; i < 30; i++)); do kill -0 "$HPID" 2>/dev/null || break; sleep 0.1; done
ck own-wait-prompt-term "keys= phase=standby box=fix the bug kept=" "keys=$(keys) phase=$(hw phase) box=$(cc_rows) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null)"
hold_off
# (review focus) SIGKILL: no trap runs, the prompt file stays until the next event finds the waiting expired; that
# event's prompt then passes the gate as in standby
cc_reset; own_on
send UserPromptSubmit --arg prompt 'fix the bug'
kill -KILL "$(hw pc_pid)" 2>/dev/null; kill -KILL "$HPID" 2>/dev/null; wait "$HPID" 2>/dev/null
before="$(cat "$SDIR/smart-compact-prompt" 2>/dev/null)"; rm -f "$BOARDF"
send UserPromptSubmit --arg prompt 'fix the bug'
ck own-wait-prompt-killed "before=fix the bug out= kept= phase=standby keys=" \
  "before=$before out=$(out) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null) phase=$(hw phase) keys=$(keys)"
# (review focus) a queued message when the wait is over: neither the prompt nor 繼續
cc_reset; own_on
send UserPromptSubmit --arg prompt 'fix the bug'
put_back 'fix the bug'; echo 'later' > "$CC/queued"; cc_draw
hold_off
ck own-wait-prompt-queued "keys= note=yes" "keys=$(keys) note=$(herr_has 'not resubmitted (input box: queued)')"
# (review focus) two prompts: the last one is what goes back
cc_reset; own_on
send UserPromptSubmit --arg prompt 'first try'
send UserPromptSubmit --arg prompt 'second try'
ck own-wait-prompt-twice-kept "second try" "$(cat "$SDIR/smart-compact-prompt" 2>/dev/null)"
put_back 'second try'
hold_off
ck own-wait-prompt-twice "keys=<CR> sent=second try" "keys=$(keys) sent=$(head -n1 "$CC/submitted" 2>/dev/null)"
# (review focus) a slash command, which Claude Code does not put back: typed back, compared, a CR
cc_reset; own_on
send UserPromptSubmit --arg prompt '/review'
hold_off
ck own-wait-prompt-slash "keys=/review${NL}<CR> sent=/review" "keys=$(keys) sent=$(head -n1 "$CC/submitted" 2>/dev/null)"
# (review focus) the user typed into the put-back prompt before the wait was over: neither the prompt nor 繼續
cc_reset; own_on
send UserPromptSubmit --arg prompt 'fix the bug'
put_back 'fix the bug more'
hold_off
ck own-wait-prompt-edited "keys= box=fix the bug more note=yes" "keys=$(keys) box=$(cc_rows) note=$(herr_has 'not resubmitted (input box: differs)')"

# ---- the window reset while the forced flow's own PostCompact waits (#122) ----
# The round was started by the account's limit (forced line), the account is usable again and planned still says
# switch 2. sidB, another session, works at first; once it sits at a dialog nobody left works by itself, so the
# round ends with no switch and the wait goes on by its own rules: the blocked prompt goes back, or 繼續.
export SMART_COMPACT_SESSIONS_DIR="$T/sessions" SMART_COMPACT_PROJECTS_DIR="$T/projects" SMART_COMPACT_ROUND_ASK_SEC=1 STUB_PLANNED='switch 2'
# reset_on: sidB busy with a big context and a mux, a forced board, the forced flow's own compact waiting (HPID)
reset_on() {
  reset; rm -rf "$T/sessions"; mkdir -p "$T/sessions" "$T/projects/-x" "$SC_TMP_BASE/-x/sidB"
  sleep 300 & BPID=$!
  printf '{"pid":%s,"sessionId":"sidB","cwd":"/tmp","procStart":"%s","entrypoint":"cli","status":"busy"}\n' "$BPID" "$(pstart "$BPID")" > "$T/sessions/$BPID.json"
  printf '{"type":"assistant","isSidechain":false,"timestamp":"%s","message":{"usage":{"input_tokens":300000}}}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" > "$T/projects/-x/sidB.jsonl"
  printf 'mux=tmux /s %%9\n' > "$SC_TMP_BASE/-x/sidB/smart-compact-state"
  printf 'started %s\nforced %s\n' "$(date +%s)" "$(date +%s)" > "$BOARDF"
  hw_state phase=compacting interrupted=1
  jq -n --arg tp "$TP" '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: "PostCompact", trigger: "manual"}' \
    | SMART_COMPACT_ROUND_POLL_SEC=0.2 "$T/hooks/smart-compact.sh" >"$T/hout" 2>"$T/herr" & HPID=$!
  local i; for ((i = 0; i < 50; i++)); do [ "$(hw phase)" = waiting ] && break; sleep 0.1; done
}
# to_dialog: sidB now sits at a dialog; waits up to 30 s for the held hook to end by itself
to_dialog() {
  sed -i 's/"status":"busy"/"status":"waiting"/' "$T/sessions/$BPID.json"
  local i; for ((i = 0; i < 300; i++)); do kill -0 "$HPID" 2>/dev/null || break; sleep 0.1; done
  kill -0 "$HPID" 2>/dev/null && HELD_END=running || HELD_END=done
  [ -e "$BOARDF" ] && HELD_BOARD=present || HELD_BOARD=absent
  hold_off; kill "$BPID" 2>/dev/null
}
cc_reset; reset_on
sleep 1.5
before="$(kill -0 "$HPID" 2>/dev/null && echo waits || echo ended)"
send UserPromptSubmit --arg prompt 'fix the bug'
put_back 'fix the bug'
to_dialog
ck own-wait-prompt-reset-dissolve "before=waits end=done board=absent keys=<CR> sent=fix the bug switched=" \
  "before=$before end=$HELD_END board=$HELD_BOARD keys=$(keys) sent=$(head -n1 "$CC/submitted" 2>/dev/null) switched=$(switched)"
cc_reset; reset_on
to_dialog
ck own-wait-reset-dissolve-continue "end=done board=absent keys=繼續${NL}<CR> switched=" "end=$HELD_END board=$HELD_BOARD keys=$(keys) switched=$(switched)"
unset SMART_COMPACT_SESSIONS_DIR SMART_COMPACT_PROJECTS_DIR SMART_COMPACT_ROUND_ASK_SEC STUB_PLANNED

exit $fail
