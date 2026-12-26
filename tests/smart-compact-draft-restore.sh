#!/usr/bin/env bash
# Timing rows for the forced flow's restore follower (#96): after a Ctrl+S
# stash, PostCompact leaves a background process that waits for the hook to
# end and for Claude Code to put the draft back, then compares it. Claude
# Code's put-back is played by the test after the hook returned (cc_pop). These
# rows wait on real time, so they are the ones run many times in parallel
# under load. Usage: smart-compact-draft-restore.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/draft-hook.sh"
# The follower's waits are long by default here (it stops as soon as the box changes, so a passing row does not
# wait them out): a change on_back makes at a later look has to come before they run out, and on a loaded machine
# a few looks can take longer than 2 s (#104). The rows whose draft never comes back wait 2 s (EXPIRE).
export SMART_COMPACT_RESTORE_WAIT_SEC=30 SMART_COMPACT_RESTORE_GIVEUP_SEC=30
EXPIRE=2
LOG="$SDIR/smart-compact-restore.log"
# fol <prompt|-> <draft rows|-> <state args...>: a forced compacting whose box was stashed
# (the draft file says so, the model's stash holds what was in the box), PostCompact run.
# SEND_SEC is how long the hook took.
fol() {
  local p="$1" d="$2" t0; shift 2
  reset; hw_state phase=compacting "$@"
  [ "$p" = - ] || printf '%s' "$p" > "$SDIR/smart-compact-prompt"
  [ "$d" = - ] || printf 'mode=stash\nreadable=1\n%s\n' "$d" > "$SDIR/smart-compact-draft"
  t0=$(date +%s%N); send PostCompact --arg trigger manual; SEND_SEC=$(( ($(date +%s%N) - t0) / 1000000 ))
}
cc_pop() { mv "$CC/stash" "$CC/rows"; cc_draw; }
# on_back <shell code>: what Claude Code does once the hook is over (cc_pop's put-back, a dialog, a queued
# message), run by the box model at the follower's third look at the box (its captures after it wrote
# `restore follower started`; the hook itself captures nothing after it starts the follower): the first two looks
# still find the box as the hook left it, so the follower has to wait for the change (a follower that took its
# first look as final would then compare an empty box, and the row fails). A row that played
# it after the hook returned had to land inside the follower's SMART_COMPACT_RESTORE_WAIT_SEC, which a loaded
# machine can miss (#104). Set after stash_box (cc_reset clears it), before the hook runs.
POP="mv '$CC/stash' '$CC/rows'; bash '$T/cc.sh' draw"
# on_back <shell code> <n>: at the follower's nth look instead (default 3). on_back <shell code> go: at the first
# look after the row has made $CC/go (a row that checks something on the waiting follower first)
on_back() {
  local when="[ \$n = ${2:-3} ]"
  [ "${2:-}" != go ] || when="[ -e '$CC/go' ] && [ ! -e '$CC/backed' ] && : > '$CC/backed'"
  printf '%s\n' "grep -q 'restore follower started' '$LOG' 2>/dev/null || exit 0; n=\$(( \$(cat '$CC/looks' 2>/dev/null || echo 0) + 1 )); echo \$n > '$CC/looks'; $when || exit 0; date +%s > '$CC/back-at'; $1" > "$CC/on-capture"
}
# fol_done: waits (up to 30 s, a guard: a passing follower ends sooner) for the follower's last line
fol_done() {
  local i
  for ((i = 0; i < 300; i++)); do grep -q 'restore follower done' "$LOG" 2>/dev/null && return 0; sleep 0.1; done
  echo "follower never finished: $(cat "$LOG" 2>/dev/null)"
}
log_has() { grep -qF "$1" "$LOG" && echo yes || echo "no: $(cat "$LOG" 2>/dev/null)"; }
stash_box() { cc_reset; printf '%s\n' "$@" > "$CC/stash"; }

# the hook does not wait for its follower: when it returns, the follower is still waiting for the draft
# (a follower that held the hook's output would make the hook end only with it; the wait is long here so
# that a slow machine cannot run it out before the check)
stash_box 'something else'; on_back "$POP" go; fol - 'something else'
ck fol-detached "follower still running when the hook returned" "$(grep -q 'restore follower done' "$LOG" && echo "follower done first (hook ${SEND_SEC}ms)" || echo 'follower still running when the hook returned')"
: > "$CC/go"; fol_done
ck fol-draft-restored "keys= back=yes box=something else" "keys=$(keys) back=$(log_has 'the draft is back') box=$(cc_rows)"

stash_box 'something else more'; on_back "$POP"; fol - 'something else'; fol_done
ck fol-draft-differs "keys= note=yes" "keys=$(keys) note=$(log_has 'not the draft as it was (input box: differs)')"

stash_box 'fix the bug'; on_back "$POP"; fol 'fix the bug' 'fix the bug'; fol_done
ck fol-prompt-restored "<CR>" "$(keys)"

# ---- the draft does not come back by itself (#146) ----
HINT='  draft stashed · ctrl+s to restore'
# the box stays empty under the stash hint: one Ctrl+S once the wait is over pops the draft back, which is then compared
stash_box 'something else'; echo "$HINT" > "$CC/hint"; SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol - 'something else'; fol_done
ck fol-not-back-popped "keys=C-s box=something else popped=yes back=yes" "keys=$(keys) box=$(cc_rows) popped=$(log_has 'popped it back out of the stash') back=$(log_has 'the draft is back')"
# the stash slot is empty as well (Ctrl+S brings nothing back): the rows are kept in a copy, named in the note
stash_box 'something else'; rm -f "$CC/stash"; SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol - 'something else'; fol_done
f="$(sed -n 's/.*did not come back to the input box.*kept in \(\/.*\)$/\1/p' "$LOG" | tail -n1)"
ck fol-not-back-nothing "keys=C-s copy=something else" "keys=$(keys) copy=$(cat "$f" 2>/dev/null)"
# text typed into the box during the compact (the only case seen to keep the draft in the stash, spike 2026-12-23): the
# hint stays over the typed text; no key, the note says the draft is in the stash and how to get it back
typed_box() { cc_reset 'TYPED'; printf '%s\n' "$@" > "$CC/stash"; echo "$HINT" > "$CC/hint"; cc_draw; }
typed_box 'something else'; fol - 'something else'; fol_done
ck fol-typed-during-compact "keys= box=TYPED stash=something else note=yes" "keys=$(keys) box=$(cc_rows) stash=$(cc_stash) note=$(log_has 'stayed in the stash: empty the input box, then Ctrl+S')"
typed_box 'fix the bug'; fol 'fix the bug' 'fix the bug'; fol_done
ck fol-prompt-typed "keys= stash=fix the bug note=yes" "keys=$(keys) stash=$(cc_stash) note=$(log_has 'the stash stayed in its slot')"
# the hint is hidden at first (a notification over it) and shows a moment later: the typed text is not taken for the
# draft back (no "not the draft as it was" alone), the note says the draft is in the stash
typed_box 'something else'; mv "$CC/hint" "$CC/hint-later"; cc_draw; on_back "mv '$CC/hint-later' '$CC/hint'; bash '$T/cc.sh' draw" 4
fol - 'something else'; fol_done
ck fol-hint-late "keys= note=yes" "keys=$(keys) note=$(log_has 'stayed in the stash: empty the input box, then Ctrl+S')"
# (#146 review) a message gets queued right after the follower's Ctrl+S: the look after the key handles it as the first
# look does (no 繼續, nothing compared), not as a stash that did not come back
stash_box 'something else'; echo "$HINT" > "$CC/hint"
printf '%s\n' "grep -q ' send-keys -t %3 C-s' '$FAKE_LOG' && [ ! -e '$CC/queued' ] && { echo later > '$CC/queued'; bash '$T/cc.sh' draw; }; true" > "$CC/on-capture"
SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol - 'something else' interrupted=1; fol_done
ck fol-popped-then-queued "keys=C-s queued=yes compared=no" "keys=$(keys) queued=$(log_has '繼續 not sent (input box: queued)') compared=$(grep -q 'not the draft as it was' "$LOG" && echo yes || echo no)"
# (#146 review) rows that were not the whole text (readable=0) and the hint hidden for a moment: the typed text is not taken
# for the draft back
typed_box 'line 7' 'line 8'; mv "$CC/hint" "$CC/hint-later"; cc_draw; on_back "mv '$CC/hint-later' '$CC/hint'; bash '$T/cc.sh' draw" 4
reset; hw_state phase=compacting; printf 'mode=stash\nreadable=0\nline 7\nline 8\n' > "$SDIR/smart-compact-draft"
send PostCompact --arg trigger manual; fol_done
ck fol-unreadable-hint-late "keys= note=yes" "keys=$(keys) note=$(log_has 'stayed in the stash: empty the input box, then Ctrl+S')"
# (#146 review) the same with a blocked prompt in the stash: the prompt is not compared as differing alone, its copy is kept
typed_box 'fix the bug'; mv "$CC/hint" "$CC/hint-later"; cc_draw; on_back "mv '$CC/hint-later' '$CC/hint'; bash '$T/cc.sh' draw" 4
fol 'fix the bug' 'fix the bug'; fol_done
ck fol-prompt-hint-late "keys= note=yes kept=yes" "keys=$(keys) note=$(log_has 'stayed in its slot') kept=$(log_has 'it is kept in')"

stash_box 'half typed' 'fix the bug'; on_back "$POP"; fol 'fix the bug' 'half typed'; fol_done
ck fol-prompt-differs "keys= note=yes" "keys=$(keys) note=$(log_has 'not resubmitted (input box: differs)')"

# put back, then cleared by the user before the comparison: nothing is typed back
stash_box 'fix the bug'
on_back "$POP"; mv "$CC/on-capture" "$CC/pop.sh"
printf '%s\n' "bash '$CC/pop.sh'; if [ -s '$CC/rows' ] && [ -e '$CC/seen' ]; then : > '$CC/rows'; bash '$T/cc.sh' draw; fi; [ -s '$CC/rows' ] && touch '$CC/seen'; true" > "$CC/on-capture"
fol 'fix the bug' 'fix the bug'; fol_done
ck fol-prompt-cleared "keys= note=yes" "keys=$(keys) note=$(log_has 'not resubmitted (input box: empty)')"

# never put back (the stash was overwritten): the Ctrl+S on the empty box brings nothing back, so it is typed back,
# compared, CR
stash_box 'fix the bug'; rm -f "$CC/stash"; SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol 'fix the bug' 'fix the bug'; fol_done
ck fol-prompt-not-restored "C-s${NL}fix the bug${NL}<CR>" "$(keys)"

# never put back, more than one line: typed back with M-Enter for the newline, compared, CR
stash_box $'fix\nthe bug'; rm -f "$CC/stash"; SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol $'fix\nthe bug' $'fix\nthe bug'; fol_done
ck fol-prompt-multiline-not-restored "keys=C-s${NL}fix${NL}M-Enter${NL}the bug${NL}<CR> pastes=0" "keys=$(keys) pastes=$(pastes)"
# (#136 review) never put back, and putting it back fails: a copy of the prompt is kept and named
stash_box 'fix the bug'; rm -f "$CC/stash"; FAKE_FAIL_LIT='fix the bug' SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol 'fix the bug' 'fix the bug'; fol_done
f="$(sed -n 's/.*; it is kept in \(\/.*\)$/\1/p' "$LOG" | tail -n1)"
ck fol-prompt-not-restored-kept "keys=C-s${NL}fix the bug copy=fix the bug" "keys=$(keys) copy=$(cat "$f" 2>/dev/null)"
# (#136) never put back, with a paste: the paste goes back as a paste, its placeholder is compared as the paste, CR
stash_box 'x'; rm -f "$CC/stash"; SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol $'see \n\n<pasted_content id="k">\na\nb\nc\nd\n</pasted_content id="k">\n\n after' 'x'; fol_done
ck fol-prompt-pasted-not-restored "keys=C-s${NL}see ${NL} after${NL}<CR> pastes=1 sent=see [Pasted text #1 +4 lines] after${NL}<CR>" "keys=$(keys) pastes=$(pastes) sent=$(cat "$CC/submitted" 2>/dev/null)"
# put back as its placeholder (a big paste in the prompt) after a stash: the box compares the same, so it is the prompt
# (a user does not paste with nothing said around it): Enter, no copy
stash_box 'see [Pasted text #2 +3 lines]'; cc_pasted 2 $'a\nb\nc\nd'; on_back "$POP"
fol $'see \n\n<pasted_content id="k">\na\nb\nc\nd\n</pasted_content id="k">\n' 'see [Pasted text #2 +3 lines]'; fol_done
ck fol-prompt-pasted-restored "keys=<CR> pastes=0 kept=no" "keys=$(keys) pastes=$(pastes) kept=$(grep -qF 'placeholder' "$LOG" && echo yes || echo no)"

# 繼續: only into an empty box (the stash slot empty too: the Ctrl+S brings nothing back)
stash_box 'something else'; rm -f "$CC/stash"; SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol - 'something else' interrupted=1; fol_done
ck fol-continue-empty "keys=C-s${NL}繼續${NL}<CR> note=yes" "keys=$(keys) note=$(log_has 'did not come back')"
# the draft back: 繼續 all the same (#135), past it: Ctrl+S, 繼續, and its accepted submit brings the draft back
stash_box 'something else'; cc_hook "$T/hooks/smart-compact.sh" "$TP"; on_back "$POP"; fol - 'something else' interrupted=1; fol_done; cc_settle
ck fol-continue-draft "keys=C-s${NL}繼續${NL}<CR> box=something else stash= sent=繼續" "keys=$(keys) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"

# a dialog takes the input area instead of the draft coming back: nothing typed
# (at the first look, the one the follower always takes; then it waits the dialog out, EXPIRE s)
stash_box 'fix the bug'; on_back "printf 'Do you want to proceed?\\n  1. Yes\\n' > '$FAKE_SCREEN_DIR/%3'" 1
SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol 'fix the bug' 'fix the bug'; fol_done
ck fol-dialog "keys= note=yes" "keys=$(keys) note=$(log_has 'not resubmitted (input box: dialog)')"
# the box cannot be found at all: nothing typed, and the prompt (its stash not back) is kept in a copy
stash_box 'fix the bug'; on_back "printf 'something else entirely\\n' > '$FAKE_SCREEN_DIR/%3'"
SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol 'fix the bug' 'fix the bug'; fol_done
ck fol-unsure "keys= note=yes" "keys=$(keys) note=$(log_has 'not resubmitted (input box: unsure; the prompt may still be in the stash); it is kept in')"
# (#146 re-review) the box cannot be read at the first look, or at the look after the Ctrl+S, while the agent was
# interrupted: the note says 繼續 was not sent
stash_box 'something else'; on_back "printf 'something else entirely\\n' > '$FAKE_SCREEN_DIR/%3'" 1
SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol - 'something else' interrupted=1; fol_done
ck fol-unsure-interrupted "keys= note=yes" "keys=$(keys) note=$(log_has '繼續 not sent (input box: unsure)')"
stash_box 'something else'; echo "$HINT" > "$CC/hint"
printf '%s\n' "grep -q ' send-keys -t %3 C-s' '$FAKE_LOG' && printf 'something else entirely\\n' > '$FAKE_SCREEN_DIR/%3'; true" > "$CC/on-capture"
SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE fol - 'something else' interrupted=1; fol_done
ck fol-popped-unsure-interrupted "keys=C-s note=yes" "keys=$(keys) note=$(log_has '繼續 not sent (input box: unsure)')"

# a queued message (#101): the user sent something meanwhile, so nothing goes in after it
# with the draft back: no CR
stash_box 'fix the bug'; on_back "echo during-hook > '$CC/queued'; $POP"; fol 'fix the bug' 'fix the bug'; fol_done
ck fol-queued-prompt "keys= note=yes" "keys=$(keys) note=$(log_has 'not resubmitted (input box: queued)')"
# before the draft is back: the follower stops at once, nothing typed back, no 繼續
stash_box 'fix the bug'; on_back "echo during-hook > '$CC/queued'; bash '$T/cc.sh' draw"; fol 'fix the bug' 'fix the bug'; fol_done
ck fol-queued-prompt-not-back "keys= note=yes" "keys=$(keys) note=$(log_has 'not resubmitted (input box: queued)')"
stash_box 'something else'; on_back "echo during-hook > '$CC/queued'; bash '$T/cc.sh' draw"; fol - 'something else' interrupted=1; fol_done
ck fol-queued-no-continue "keys= note=yes" "keys=$(keys) note=$(log_has '繼續 not sent (input box: queued)')"

# ---- review fixes ----
# fol_claude <state args...>: fol, but the hook runs under a stand-in claude (no SC_CLAUDE_PID): the
# follower must find claude by itself, before its parent hook is gone
fol_claude() {
  local p="$1" d="$2"; shift 2
  reset; hw_state phase=compacting "$@"
  [ "$p" = - ] || printf '%s' "$p" > "$SDIR/smart-compact-prompt"
  [ "$d" = - ] || printf 'mode=stash\nreadable=1\n%s\n' "$d" > "$SDIR/smart-compact-draft"
  send_as_claude PostCompact --arg trigger manual
}
stash_box 'something else'; on_back "$POP"; fol_claude - 'something else' interrupted=1; fol_done
# (the draft is back and the agent was interrupted: 繼續 goes out past it, which the follower does only with claude found)
ck fol-claude-found-waits "keys=C-s${NL}繼續${NL}<CR> back=yes" "keys=$(keys) back=$(log_has 'the draft is back')"
claude_gone
# claude ends while the follower waits: nothing typed (no 繼續 into the empty box)
stash_box 'something else'; fol_claude - 'something else' interrupted=1; sleep 0.3; claude_gone; fol_done
ck fol-claude-gone-no-keys "" "$(keys)"
stash_box 'fix the bug'; fol_claude 'fix the bug' 'fix the bug'; sleep 0.3; claude_gone; fol_done
ck fol-claude-gone-prompt-not-typed "" "$(keys)"
# (#136 review) the prompt was never put back (its stash did not come back): a copy is kept and named
f="$(sed -n 's/.*claude is gone, nothing typed); it is kept in \(\/.*\)$/\1/p' "$LOG" | tail -n1)"
ck fol-claude-gone-prompt-kept "fix the bug" "$(cat "$f" 2>/dev/null)"
stash_box 'x'; fol_claude '/review the diff' 'x'; sleep 0.3; claude_gone; fol_done
f="$(sed -n 's/.*claude is gone, nothing typed); it is kept in \(\/.*\)$/\1/p' "$LOG" | tail -n1)"
ck fol-claude-gone-slash-kept "keys= copy=/review the diff" "keys=$(keys) copy=$(cat "$f" 2>/dev/null)"
# the follower runs in a process group of its own and ignores SIGHUP
stash_box 'something else'; on_back "$POP" go; fol - 'something else'
for ((i = 0; i < 200; i++)); do grep -q 'restore follower started (pid' "$LOG" 2>/dev/null && break; sleep 0.1; done
fpid="$(sed -n 's/.*restore follower started (pid \([0-9]*\)).*/\1/p' "$LOG" | tail -n1)"
fpg="$([ -n "$fpid" ] && ps -o pgid= -p "$fpid" 2>/dev/null | tr -d ' ')" mypg="$(ps -o pgid= -p $$ | tr -d ' ')"
[ -n "$fpid" ] && kill -HUP "$fpid" 2>/dev/null; sleep 0.2; : > "$CC/go"; fol_done
ck fol-own-group-ignores-hup "own-group=yes alive-after-hup=yes" "own-group=$([ -n "$fpg" ] && [ "$fpg" != "$mypg" ] && echo yes || echo "no ($fpg vs $mypg)") alive-after-hup=$(log_has 'the draft is back')"
# a stash whose rows were not the whole text (readable=0): no long wait for a compare that cannot match
stash_box 'line 7' 'line 8'; reset; hw_state phase=compacting
printf 'mode=stash\nreadable=0\nline 7\nline 8\n' > "$SDIR/smart-compact-draft"
# (timed from the follower's look that finds the draft back, not from before the hook: the hook's own run is not the
# wait this row is about, and on a loaded machine it alone can take the 4 s)
on_back "mv '$CC/stash' '$CC/rows'; printf '↓ 3 more' > '$CC/more'; bash '$T/cc.sh' draw"
send PostCompact --arg trigger manual; fol_done
ck fol-unreadable-stops-early "fast=yes note=yes" "fast=$([ -s "$CC/back-at" ] && [ $(( $(date +%s) - $(cat "$CC/back-at") )) -le 4 ] && echo yes || echo no) note=$(log_has 'not compared')"

# no stash, the box shows only the end of the prompt (overflow): those rows are found in the prompt, CR at once (#136)
cc_reset 'line 1' 'line 2' 'line 3' 'line 4' 'line 5' 'line 6' 'line 7' 'line 8'; echo 2 > "$CC/view"; cc_draw
reset; hw_state phase=compacting; printf '%s' $'line 1\nline 2\nline 3\nline 4\nline 5\nline 6\nline 7\nline 8' > "$SDIR/smart-compact-prompt"
send PostCompact --arg trigger manual
ck fol-more-partial-cr "keys=<CR> follower=no" "keys=$(keys) follower=$(grep -q 'follower started' "$LOG" 2>/dev/null && echo yes || echo no)"
ck fol-more-partial-cr-not-noted "0" "$(hw not_resent)"
# (#136 review, a stash since #134) a draft was stashed this time and rows are hidden above the blocked prompt once it is back:
# Claude Code puts the stash back first and the prompt after it with the cursor at its end (spike 2026-12-19, rows 7 and 8),
# so a prompt taller than the box hides the draft above it: no CR, which would send the draft as well
TP20="$(for i in $(seq 1 20); do printf 'line %s\n' "$i"; done)"
stash_box 'my draft'; printf '%s\n' "$TP20" >> "$CC/stash"; echo 10 > "$CC/view"; on_back "$POP"; fol "$TP20" 'my draft'; fol_done
ck fol-prompt-tall-after-stash "keys=0 note=yes" "keys=$(keys | grep -c '<CR>') note=$(log_has 'not resubmitted (input box: tall)')"
# (fix1 round 5) the statusline and `smart-compact status` say why: the state notes it
ck fol-prompt-tall-after-stash-noted "1" "$(hw not_resent)"
# (#134 review) the same after a sent draft: the stash slot was taken all along (the send puts the user's stash back into
# it), so a prompt blocked later comes back after that stash, the stash hint gone (spike 2026-12-19, row 8): rows hidden
# above can be the stash, no CR, and the statusline says why (fix1 round 6)
cc_reset 'my stash'; printf '%s\n' "$TP20" >> "$CC/rows"; echo 10 > "$CC/view"; cc_draw
reset; hw_state phase=compacting; printf '%s' "$TP20" > "$SDIR/smart-compact-prompt"; printf 'mode=send\nreadable=0\n\n' > "$SDIR/smart-compact-draft"
send PostCompact --arg trigger manual
ck fol-prompt-tall-after-send "keys=0 note=yes follower=no" "keys=$(keys | grep -c '<CR>') note=$(grep -q 'not resubmitted (input box: tall)' "$T/err" && echo yes || echo no) follower=$(grep -q 'follower started' "$LOG" 2>/dev/null && echo yes || echo no)"
ck fol-prompt-tall-after-send-noted "1" "$(hw not_resent)"
# (fix1 round 6) the same with the stash hint still shown: the stash is in its slot, not in the box, so rows hidden above
# are the prompt's own: what is seen compares the same, CR, nothing noted
cc_reset; printf '%s\n' "$TP20" > "$CC/rows"; echo 'my stash' > "$CC/stash"; echo "$HINT" > "$CC/hint"; echo 10 > "$CC/view"; cc_draw
reset; hw_state phase=compacting; printf '%s' "$TP20" > "$SDIR/smart-compact-prompt"; printf 'mode=send\nreadable=0\n\n' > "$SDIR/smart-compact-draft"
send PostCompact --arg trigger manual
ck fol-prompt-tall-after-send-hint "keys=1 noted=0" "keys=$(keys | grep -c '<CR>') noted=$(hw not_resent)"

# ---- a draft another session's nudge cleared out of the box (#100) ----
# The nudge leaves the rows in this session's smart-compact-draft; the compact is not the forced flow's (standby),
# so PostCompact holds while the round's board is there and compares the draft once it is over: a note, no key.
BOARD="$SC_TMP_BASE/smart-compact-round"
export SMART_COMPACT_ROUND_POLL_SEC=1
# board_clear: ends the round under the board's lock, as every delete in the library does: a plain rm can land between
# the held hook's locked read and its write (its gate stamping `checked`), which puts the board back (#104)
board_clear() { bash -c '. "$1"; __round_clear' _ "$T/smart-compact-common.sh"; }
# nudged <mode> <board|-> <rows...>: standby, a nudge's draft file (stamped with the board's round, an older board's
# id being its started, and now), PostCompact in the background (HP). STAMP overrides the stamp line, STATE the state.
nudged() {
  local mode="$1" b="$2" t; shift 2
  t="$(date +%s)"
  reset; mkdir -p "$SC_TMP_BASE"
  [ "$b" = - ] || printf 'started %s\n' "$t" > "$BOARD"
  printf '%s\n' "${STATE:-phase=standby}" > "$SDIR/smart-compact-state"
  { printf 'mode=%s\nreadable=1\n%s\n' "$mode" "${STAMP:-round=$t at=$t}"; printf '%s\n' "$@"; } > "$SDIR/smart-compact-draft"
  ( send PostCompact --arg trigger manual; cp "$T/err" "$T/err-held" ) & HP=$!
}
# hook_end <seconds>: waits for the held hook, prints done or running (30: a guard against a hang, the hook ends sooner)
hook_end() {
  local i
  for ((i = 0; i < $1 * 10; i++)); do kill -0 "$HP" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$HP" 2>/dev/null; then echo running; else echo done; fi
}
# The foreign PostCompact has published its waiting state and entered the round gate.
wait_nudged_hold() {
  local i
  for ((i = 0; i < 300; i++)); do
    if [ "$(hw phase)" = waiting ] && grep -q '^helper planned' "$FAKE_LOG"; then return 0; fi
    sleep 0.1
  done
  echo 'FAIL cleanup: foreign PostCompact never entered its hold' >&2
  exit 1
}
stash_box 'something else'; on_back "$POP"; nudged stash board 'something else'; wait_nudged_hold; sleep 1.5
w1="$(hook_end 0) $(cat "$LOG" 2>/dev/null | grep -c 'restore follower started')"
board_clear; w2="$(hook_end 30)"; fol_done
ck nudged-stash-held-then-compared "running 0|done|keys= back=yes draft=<none>" "$w1|$w2|keys=$(keys) back=$(log_has 'the draft is back') draft=$(draft_file)" "a nudge stashed the draft: PostCompact holds while the board is there with no follower yet; the round ends, the hook ends, the draft comes back and is compared in a note, no key, the draft file is used up"
stash_box 'something else'; on_back "$POP"; nudged stash - 'something else'; w2="$(hook_end 30)"; fol_done
ck nudged-stash-no-board "done|keys= back=yes" "$w2|keys=$(keys) back=$(log_has 'the draft is back')" "the round was over before the nudged session compacted: no hold, the draft is still compared once it is back"
# a file of a mode this version no longer writes (a retype from before the nudge sent drafts): not compared, no key
cc_reset 'fix the bug'; nudged retype board 'fix the bug'; wait_nudged_hold; board_clear; w2="$(hook_end 30)"
ck nudged-retype-ignored "done|keys= note=no follower=0" "$w2|keys=$(keys) note=$(grep -qE 'draft (is|did)|not the draft' "$T/err-held" && echo yes || echo no) follower=$(cat "$LOG" 2>/dev/null | grep -c 'follower started')" "a nudge's draft file of mode retype: once the round is over nothing is compared or typed, no follower"
# (#134 review) a retype-pending file an older version left (the draft out of the box, its CR lost): nothing is typed, but the
# note names the copy (saved=), or a copy made from text= when there is none
CP="$SDIR/smart-compact-draft-saved.20261212-000000.abcdef"
cc_reset; nudged retype-pending board 'text=fix the bug' "saved=$CP" 'fix the bug'; mkdir -p "$SDIR"; printf 'fix the bug\n' > "$CP"
wait_nudged_hold; board_clear; hook_end 30 >/dev/null
ck nudged-legacy-pending-saved-noted "keys= copy=fix the bug note=yes" "keys=$(keys) copy=$(cat "$CP" 2>/dev/null) note=$(grep -qF "kept in $CP" "$T/err-held" && echo yes || cat "$T/err-held")"
cc_reset; nudged retype-pending board 'text=fix\nthe bug' 'fix the bug'; wait_nudged_hold; board_clear; hook_end 30 >/dev/null
newf="$(sed -n 's/.*; it is kept in \(\/.*\)$/\1/p' "$T/err-held" | tail -n1)"
ck nudged-legacy-pending-text-kept "keys= copy=fix${NL}the bug" "keys=$(keys) copy=$(cat "$newf" 2>/dev/null)"
stash_box 'something else'; on_back "printf 'something else more\\n' > '$CC/rows'; rm -f '$CC/stash'; bash '$T/cc.sh' draw"
nudged stash board 'something else'; wait_nudged_hold; board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-stash-differs "keys= note=yes" "keys=$(keys) note=$(log_has 'not the draft as it was (input box: differs)')" "the box after the compact is not the draft the nudge saved (the user typed between the look and Ctrl+S): a note, no key"
# (#136 review) a prompt blocked while the hold waited after a stale nudge draft (checked by the follower since #146):
# rows hidden above it can be that draft, so a box taller than the screen is not resubmitted
cc_reset; STAMP='round=g0 at=1' nudged stash board 'my draft'; wait_nudged_hold
send UserPromptSubmit --arg prompt "$TP20"
{ echo 'my draft'; printf '%s\n' "$TP20"; } > "$CC/rows"; echo 10 > "$CC/view"; cc_draw
board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-stale-tall-prompt "keys= note=yes" "keys=$(keys) note=$(log_has 'not resubmitted (input box: tall)')"
ck nudged-stale-tall-prompt-noted "1" "$(hw not_resent)"
# (#134 review) a nudge sent the draft (a stamped mode=send file): the user's stash stayed in its slot, so the prompt blocked
# while the hold waited comes back after it, the hint gone: rows hidden above can be the stash, no CR (fix1 round 6)
cc_reset; nudged send board ''; wait_nudged_hold
send UserPromptSubmit --arg prompt "$TP20"
{ echo 'my stash'; printf '%s\n' "$TP20"; } > "$CC/rows"; echo 10 > "$CC/view"; cc_draw
board_clear; hook_end 30 >/dev/null
ck nudged-send-tall-prompt "keys= note=yes follower=0" "keys=$(keys) note=$(grep -q 'not resubmitted (input box: tall)' "$T/err-held" && echo yes || echo no) follower=$(cat "$LOG" 2>/dev/null | grep -c 'follower started')"
ck nudged-send-tall-prompt-noted "1" "$(hw not_resent)"
# stale or not a nudge's (#100 review): another round's draft and a stamp 900 s old or more are used up and checked all
# the same (#146), with a note that says so; a file with no stamp (the forced flow's own) is left alone
stash_box 'something else'; STAMP='round=g0 at=1' nudged stash board 'something else'; wait_nudged_hold; board_clear; hook_end 30 >/dev/null
sleep 0.3; cc_pop; fol_done
ck nudged-other-round "keys= follower=1 draft=<none> stale=yes back=yes" "keys=$(keys) follower=$(cat "$LOG" 2>/dev/null | grep -c 'follower started') draft=$(draft_file) stale=$(log_has 'from an earlier round or 900 s old') back=$(log_has 'the draft is back')" "a draft file stamped with another round: checked by the follower with a note that it is stale, no key, the file is deleted"
stash_box 'something else'; STAMP="round=x at=$(( $(date +%s) - 900 ))" nudged stash - 'something else'; hook_end 30 >/dev/null
sleep 0.3; cc_pop; fol_done
ck nudged-old-stamp "keys= follower=1 draft=<none> stale=yes back=yes" "keys=$(keys) follower=$(cat "$LOG" 2>/dev/null | grep -c 'follower started') draft=$(draft_file) stale=$(log_has 'from an earlier round or 900 s old') back=$(log_has 'the draft is back')" "no board and the stamp is 900 s old (a nudge whose session never compacted then): checked all the same, with the note, the file is deleted"
# (#146) a stale file whose draft did not come back: the empty box under the hint still gets its one Ctrl+S
stash_box 'something else'; echo "$HINT" > "$CC/hint"; STAMP='round=g0 at=1' SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE nudged stash board 'something else'; wait_nudged_hold; board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-other-round-popped "keys=C-s box=something else stale=yes" "keys=$(keys) box=$(cc_rows) stale=$(log_has 'from an earlier round or 900 s old')"
# (#149) a nudge's sender gave up in copy mode after its Ctrl+S, kept its (now older) draft file, and the restore log told
# the user to empty the box and press Ctrl+S, which they did: the draft is in the box, the stash is empty. A later compact's
# follower presses nothing over it, whether the box holds the draft as it was or the user went on typing in it
cc_reset 'something else'; STAMP='round=g0 at=1' nudged stash board 'something else'; wait_nudged_hold; board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-gave-up-popped-by-user "keys= box=something else stash= back=yes" "keys=$(keys) box=$(cc_rows) stash=$(cc_stash) back=$(log_has 'the draft is back')"
cc_reset 'something else and more'; STAMP='round=g0 at=1' nudged stash board 'something else'; wait_nudged_hold; board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-gave-up-popped-edited "keys= box=something else and more stash=" "keys=$(keys) box=$(cc_rows) stash=$(cc_stash)"
# (#146) the nudge's stash not back (empty box under the hint): one Ctrl+S pops it
stash_box 'something else'; echo "$HINT" > "$CC/hint"; SMART_COMPACT_RESTORE_WAIT_SEC=$EXPIRE nudged stash board 'something else'; wait_nudged_hold; board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-stash-not-back-popped "keys=C-s box=something else popped=yes" "keys=$(keys) box=$(cc_rows) popped=$(log_has 'popped it back out of the stash')"
# (#146) text typed into the nudged box during its compact: no key, the note says the draft is in the stash
typed_box 'something else'; nudged stash board 'something else'; wait_nudged_hold; board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-stash-typed "keys= box=TYPED stash=something else note=yes" "keys=$(keys) box=$(cc_rows) stash=$(cc_stash) note=$(log_has 'stayed in the stash: empty the input box, then Ctrl+S')"
# (#146) the same with the hint hidden for a moment
typed_box 'something else'; mv "$CC/hint" "$CC/hint-later"; cc_draw; on_back "mv '$CC/hint-later' '$CC/hint'; bash '$T/cc.sh' draw" 4
nudged stash board 'something else'; wait_nudged_hold; board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-stash-hint-late "keys= note=yes" "keys=$(keys) note=$(log_has 'stayed in the stash: empty the input box, then Ctrl+S')"
# (#146 review) a prompt blocked while the hold waited is put back into the box over the nudge's stash, whose hint stays: it
# is the prompt, not typing, so it is compared and resubmitted (that submit brings the stash back)
cc_reset 'my draft'; nudged stash board 'my draft'; wait_nudged_hold
send UserPromptSubmit --arg prompt 'fix the bug'
mv "$CC/rows" "$CC/stash"; echo 'fix the bug' > "$CC/rows"; echo "$HINT" > "$CC/hint"; cc_draw
board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-prompt-under-hint "keys=<CR> stayed=no" "keys=$(keys) stayed=$(grep -q 'stayed in' "$LOG" && echo yes || echo no)"
# (#146 review) other text than the prompt under the hint: not resubmitted, the copy is kept, the note says the stash
# stayed in its slot and how to get it back without losing the text
cc_reset 'my draft'; nudged stash board 'my draft'; wait_nudged_hold
send UserPromptSubmit --arg prompt 'fix the bug'
mv "$CC/rows" "$CC/stash"; echo 'TYPED' > "$CC/rows"; echo "$HINT" > "$CC/hint"; cc_draw
board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-other-text-under-hint "keys= note=yes kept=yes" "keys=$(keys) note=$(log_has 'stayed in its slot') kept=$(log_has 'it is kept in')"
# (#146 re-review) a prompt that is all one paste, and a paste's placeholder under the hint: placeholders match any paste,
# and a placeholder that compares the same is taken for the prompt's (fix1 round 3): Enter, no copy
cc_reset 'my draft'; nudged stash board 'my draft'; wait_nudged_hold
send UserPromptSubmit --arg prompt $'\n\n<pasted_content id="k">\na\nb\nc\nd\n</pasted_content id="k">\n'
mv "$CC/rows" "$CC/stash"; echo '[Pasted text #7 +40 lines]' > "$CC/rows"; echo "$HINT" > "$CC/hint"; cc_draw
board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-paste-under-hint "keys=<CR> kept=no" "keys=$(keys) kept=$(grep -qF 'it is kept in' "$LOG" && echo yes || echo no)"
# (#146 re-review) the same with an image: a prompt that is one image, an image's placeholder under the hint
cc_reset 'my draft'; nudged stash board 'my draft'; wait_nudged_hold
send UserPromptSubmit --arg prompt '[Image #1]' --argjson attachments '[{"type":"image","media_type":"image/png","file_path":"/x/image-1.png"}]'
mv "$CC/rows" "$CC/stash"; echo '[Image #9]' > "$CC/rows"; echo "$HINT" > "$CC/hint"; cc_draw
board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-image-under-hint "keys=<CR> kept=no" "keys=$(keys) kept=$(grep -qF 'it is kept in' "$LOG" && echo yes || echo no)"
# (#146 re-review) the blocked prompt taller than the box under the hint: the stash is still in its slot, so rows hidden
# above are the prompt's own; what is seen compares the same, CR, nothing noted (fix1 round 6)
cc_reset 'my draft'; nudged stash board 'my draft'; wait_nudged_hold
send UserPromptSubmit --arg prompt "$TP20"
mv "$CC/rows" "$CC/stash"; printf '%s\n' "$TP20" > "$CC/rows"; echo 10 > "$CC/view"; echo "$HINT" > "$CC/hint"; cc_draw
board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-tall-under-hint "keys=<CR> note=no other=no" "keys=$(keys) note=$(grep -q 'not resubmitted' "$LOG" && echo yes || echo no) other=$(grep -q 'other text is in the input box' "$LOG" && echo yes || echo no)"
ck nudged-tall-under-hint-noted "0" "$(hw not_resent)"
# (#146 round 3) a placeholder cut over two rows (a narrow pane) is found as the comparison finds it, spaces and row
# breaks taken out: Enter
cc_reset 'my draft'; nudged stash board 'my draft'; wait_nudged_hold
send UserPromptSubmit --arg prompt $'\n\n<pasted_content id="k">\na\nb\nc\nd\n</pasted_content id="k">\n'
mv "$CC/rows" "$CC/stash"; printf '%s\n' '[Pasted text #7 +4' '0 lines]' > "$CC/rows"; echo "$HINT" > "$CC/hint"; cc_draw
board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-split-placeholder-under-hint "keys=<CR> kept=no" "keys=$(keys) kept=$(grep -qF 'it is kept in' "$LOG" && echo yes || echo no)"
# (#146 round 3) a truncated-text placeholder (the comparison takes it for any stretch): Enter
cc_reset 'my draft'; nudged stash board 'my draft'; wait_nudged_hold
send UserPromptSubmit --arg prompt 'fix the bug'
mv "$CC/rows" "$CC/stash"; echo '[...Truncated text #3 +12 lines...]' > "$CC/rows"; echo "$HINT" > "$CC/hint"; cc_draw
board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-truncated-under-hint "keys=<CR> kept=no" "keys=$(keys) kept=$(grep -qF 'it is kept in' "$LOG" && echo yes || echo no)"
# (#146 round 3) the hint hidden (the box reads as the draft back) and a paste's placeholder in the box: Enter
cc_reset 'my draft'; nudged stash board 'my draft'; wait_nudged_hold
send UserPromptSubmit --arg prompt $'\n\n<pasted_content id="k">\na\nb\nc\nd\n</pasted_content id="k">\n'
mv "$CC/rows" "$CC/stash"; echo '[Pasted text #7 +40 lines]' > "$CC/rows"; rm -f "$CC/hint"; cc_draw
board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-paste-hint-hidden "keys=<CR> kept=no" "keys=$(keys) kept=$(grep -qF 'it is kept in' "$LOG" && echo yes || echo no)"
# (#146 round 4) the blocked prompt put back with rows hidden below it (`↓ N more`): what is hidden is not compared, so
# after a stash it is tall, no Enter
cc_reset 'my draft'; nudged stash board 'my draft'; wait_nudged_hold
send UserPromptSubmit --arg prompt "$TP20"
mv "$CC/rows" "$CC/stash"; printf '%s\n' "$TP20" > "$CC/rows"; echo 10 > "$CC/view"; echo 0 > "$CC/cursor-row"; echo 0 > "$CC/cursor-col"; rm -f "$CC/hint"; cc_draw
board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-rows-hidden-below "keys= note=yes" "keys=$(keys) note=$(log_has 'input box: tall')"
# (fix1 round 5) only rows hidden above are noted: what is below may be the user's own typing, which the box shows
ck nudged-rows-hidden-below-not-noted "0" "$(hw not_resent)"
# (#146 round 4) a team setup guide placeholder under the hint (the comparison takes it for any stretch): Enter
cc_reset 'my draft'; nudged stash board 'my draft'; wait_nudged_hold
send UserPromptSubmit --arg prompt 'fix the bug'
mv "$CC/rows" "$CC/stash"; echo '[✦ Team setup guide #2]' > "$CC/rows"; echo "$HINT" > "$CC/hint"; cc_draw
board_clear; hook_end 30 >/dev/null; fol_done
ck nudged-team-guide-under-hint "keys=<CR> kept=no" "keys=$(keys) kept=$(grep -qF 'it is kept in' "$LOG" && echo yes || echo no)"
stash_box 'something else'; nudged stash - 'something else'; sed -i 3d "$SDIR/smart-compact-draft"; hook_end 30 >/dev/null
ck nudged-unstamped-kept "keys= follower=0 mode=stash" "keys=$(keys) follower=$(cat "$LOG" 2>/dev/null | grep -c 'follower started') mode=$(head -n1 "$SDIR/smart-compact-draft" 2>/dev/null | sed 's/^mode=//')" "a draft file with no stamp is the forced flow's own: a foreign compact leaves it alone"
# the hold exits early (the phase is not standby: the planned flow is armed): the draft is still compared
stash_box 'something else'; on_back "$POP"; STATE=$'phase=armed\nkind=planned' nudged stash board 'something else'; hook_end 30 >/dev/null; fol_done
ck nudged-early-exit-compared "keys= back=yes" "keys=$(keys) back=$(log_has 'the draft is back')" "the PostCompact does not hold (the phase is armed, not standby): the nudge's draft is compared all the same"
rm -f "$BOARD"
unset SMART_COMPACT_ROUND_POLL_SEC


# ---- tmux's copy mode after the compact (#147): the follower waits for the user to go idle, then goes on ----
# (the user went into copy mode while the compact ran; the copy-mode knob holds its values; idle 1 s)
COPYV='copy-mode|0|2|27|0||||'
# the stash comes back while the pane is in copy mode: once idle, copy mode is left, the draft compared, 繼續 past it
stash_box 'something else'; cc_hook "$T/hooks/smart-compact.sh" "$TP"; echo "$COPYV" > "$CC/copy-mode"; cc_draw; on_back "$POP"
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=1 fol - 'something else' interrupted=1; fol_done; cc_settle
ck fol-copy-continue "keys=-X cancel${NL}C-s${NL}繼續${NL}<CR> back=yes sent=繼續" "keys=$(keys) back=$(log_has 'the draft is back') sent=$(cc_sent)"
# the blocked prompt back with the stash, in copy mode: the user leaves copy mode by hand, so no cancel, then the CR
# (looks in copy mode read no screen, so the user's leaving is played on a timer once the follower runs)
stash_box 'fix the bug'; echo "$COPYV" > "$CC/copy-mode"; cc_draw; rm -f "$LOG"
( for ((i = 0; i < 100; i++)); do grep -q 'restore follower started' "$LOG" 2>/dev/null && break; sleep 0.1; done
  sleep 1.5; rm -f "$CC/copy-mode"; mv "$CC/stash" "$CC/rows"; bash "$T/cc.sh" draw ) & LEAVER=$!
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=30 fol 'fix the bug' 'fix the bug'; fol_done; wait "$LEAVER"
ck fol-copy-prompt-user-left "keys=<CR>" "keys=$(keys)"
# no stash, the blocked prompt already back in the box, the pane in copy mode at PostCompact: the hook leaves it to a
# follower (it never waits in the hook), which sends the CR once the user is idle
cc_reset 'fix the bug'; echo "$COPYV" > "$CC/copy-mode"; cc_draw
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=1 fol 'fix the bug' -
ck fol-copy-prompt-now-hook "keys= follower=yes" "keys=$(keys) follower=$(grep -q 'restore follower started' "$LOG" 2>/dev/null && echo yes || echo no)"
fol_done
ck fol-copy-prompt-now "keys=-X cancel${NL}<CR>" "keys=$(keys)"
# copy mode entered right after 繼續's Enter on the Ctrl+S path: the settle waits for copy mode to be left before it
# judges, so the draft that came back is seen as back (no wrong "it is in the stash" note)
stash_box 'something else'; cc_hook "$T/hooks/smart-compact.sh" "$TP"; on_back "$POP"
printf '%s\n' "grep -q '繼續' '$CC/submitted' 2>/dev/null && [ ! -e '$CC/copied' ] && { : > '$CC/copied'; echo '$COPYV' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }" "$(cat "$CC/on-capture")" > "$CC/on-capture"
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=1 fol - 'something else' interrupted=1; fol_done; cc_settle
ck fol-copy-after-continue "keys=C-s${NL}繼續${NL}<CR>${NL}-X cancel stash-note=no" "keys=$(keys) stash-note=$(grep -q 'in the stash' "$LOG" && echo yes || echo no)"


# (round 3, N4) the user leaves copy mode between the look that read unsure and the next one (the third copy mode query:
# the hook's first look, the comparison's look, then the check whether to wait): the PostCompact hook compares again at
# once and sends the CR itself, no cancel, no follower
CQ="n=\$(( \$(cat '$CC/cq' 2>/dev/null || echo 0) + 1 )); echo \$n > '$CC/cq'; [ \$n = 3 ] && { rm -f '$CC/copy-mode'; bash '$T/cc.sh' draw; }; true"
cc_reset 'fix the bug'; echo "$COPYV" > "$CC/copy-mode"; cc_draw
FAKE_ON_COPY_QUERY="$CQ" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=30 fol 'fix the bug' -
ck fol-copy-prompt-now-just-left "keys=<CR> follower=no" "keys=$(keys) follower=$(grep -q 'restore follower started' "$LOG" 2>/dev/null && echo yes || echo no)"
# the same in the restore follower (the hook's look, the follower's look, then the check): it looks again and compares
cc_reset 'something else'; echo "$COPYV" > "$CC/copy-mode"; cc_draw; reset; hw_state phase=compacting
printf 'mode=stash\nreadable=1\nsomething else\n' > "$SDIR/smart-compact-draft"
FAKE_ON_COPY_QUERY="$CQ" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=30 send PostCompact --arg trigger manual; fol_done
ck fol-copy-restore-just-left "keys= back=yes" "keys=$(keys) back=$(log_has 'the draft is back')"
# 繼續's Ctrl+S, then copy mode until the copy mode limit (1 s): the follower looks at the box again, and once the user
# leaves copy mode it sends 繼續 into the box
stash_box 'something else'; cc_hook "$T/hooks/smart-compact.sh" "$TP"; on_back "$POP"
printf '%s\n' "grep -q 'send-keys -t %3 C-s' '$FAKE_LOG' 2>/dev/null && [ ! -e '$CC/copied' ] && { : > '$CC/copied'; echo '$COPYV' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }" "$(cat "$CC/on-capture")" > "$CC/on-capture"
( for ((i = 0; i < 200; i++)); do [ -e "$CC/copied" ] && break; sleep 0.1; done; sleep 3; rm -f "$CC/copy-mode"; bash "$T/cc.sh" draw ) & LEAVER=$!
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 fol - 'something else' interrupted=1; fol_done; wait "$LEAVER"; cc_settle
ck fol-copy-continue-stash-cap "again=yes cont=yes" "again=$(log_has "Ctrl+S's wait gave up") cont=$(keys | grep -q '^繼續$' && echo yes || echo no)"

# (#147 round 6) a nudge's stash restored while the planned flow is armed (not standby), the pane in copy mode: the
# follower still waits for the user to go idle past its own look of 1 s (the phase was armed when it started and still
# is), then compares
stash_box 'something else'; echo "$COPYV" > "$CC/copy-mode"; cc_draw; on_back "$POP"
rm -f "$CC/armedwait"
STATE=$'phase=armed\nkind=planned' SMART_COMPACT_RESTORE_WAIT_SEC=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=3 nudged stash board 'something else'
( for ((i = 0; i < 80; i++)); do v="$(sed -n 's/^box_wait_pid=//p' "$SDIR/smart-compact-state" 2>/dev/null)"; [ "${v:-0}" = 0 ] || { echo "$v" > "$CC/armedwait"; break; }; sleep 0.1; done ) & SAMPLER=$!
hook_end 30 >/dev/null; fol_done; wait "$SAMPLER"
# (round 8) while it waits, its pid is in box_wait_pid (armed: `smart-compact status` shows the copy mode wait)
ck fol-copy-armed-restore "keys=-X cancel back=yes marked=yes" "keys=$(keys) back=$(log_has 'the draft is back') marked=$([ -s "$CC/armedwait" ] && echo yes || echo no)"
rm -f "$BOARD" "$CC/copy-mode"

# (#147 round 7) a new flow starts while the follower still waits for the stash, before it waits for copy mode: once
# the user leaves copy mode the follower presses nothing (the box is the new flow's)
# (the restore log is gone first: the last case's "started" line would let the new flow start before this follower does)
stash_box 'something else'; echo "$COPYV" > "$CC/copy-mode"; cc_draw; rm -f "$LOG"
( for ((i = 0; i < 100; i++)); do grep -q 'restore follower started' "$LOG" 2>/dev/null && break; sleep 0.1; done
  printf 'phase=queued\nkind=forced\nphase_at=%s\n' "$(( $(date +%s) + 5 ))" > "$SDIR/smart-compact-state"
  sleep 3.5; rm -f "$CC/copy-mode"; bash "$T/cc.sh" draw ) & NEWF=$!
SMART_COMPACT_RESTORE_WAIT_SEC=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=30 fol - 'something else'; fol_done; wait "$NEWF"
ck fol-copy-new-flow-first "keys=" "keys=$(keys)"

# (#147 round 8) the same order (the hook's look, the follower's one look, then the check), a new flow starts at the
# follower's look, and the user leaves copy mode at the check: the follower presses nothing and sends no cancel (the box is the new
# flow's)
CQN="n=\$(( \$(cat '$CC/cq' 2>/dev/null || echo 0) + 1 )); echo \$n > '$CC/cq'; [ \$n = 2 ] && printf 'phase=queued\\nkind=forced\\nphase_at=%s\\n' \$(( \$(date +%s) + 5 )) > '$SDIR/smart-compact-state'; [ \$n = 3 ] && { rm -f '$CC/copy-mode'; bash '$T/cc.sh' draw; }; true"
cc_reset; echo 'something else' > "$CC/stash"; echo "$COPYV" > "$CC/copy-mode"; cc_draw; reset; rm -f "$CC/cq"; hw_state phase=compacting
printf 'mode=stash\nreadable=1\nsomething else\n' > "$SDIR/smart-compact-draft"
FAKE_ON_COPY_QUERY="$CQN" SMART_COMPACT_RESTORE_WAIT_SEC=0 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=30 send PostCompact --arg trigger manual; fol_done
ck fol-copy-just-left-new-flow "keys=" "keys=$(keys)"
# (fix 6) the same, but the new flow starts at the check itself, the moment the user leaves copy mode: the follower
# looks at the phase again once copy mode is over and presses nothing
CQM="n=\$(( \$(cat '$CC/cq' 2>/dev/null || echo 0) + 1 )); echo \$n > '$CC/cq'; [ \$n = 3 ] && { printf 'phase=queued\\nkind=forced\\nphase_at=%s\\n' \$(( \$(date +%s) + 5 )) > '$SDIR/smart-compact-state'; rm -f '$CC/copy-mode'; bash '$T/cc.sh' draw; }; true"
cc_reset; echo 'something else' > "$CC/stash"; echo "$COPYV" > "$CC/copy-mode"; cc_draw; reset; rm -f "$CC/cq"; hw_state phase=compacting
printf 'mode=stash\nreadable=1\nsomething else\n' > "$SDIR/smart-compact-draft"
FAKE_ON_COPY_QUERY="$CQM" SMART_COMPACT_RESTORE_WAIT_SEC=0 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=30 send PostCompact --arg trigger manual; fol_done
ck fol-copy-just-left-new-flow-at-check "keys=" "keys=$(keys)"

# ---- (fix1 round 5) the not-resubmitted note lasts until the user's next prompt or this session's next compact ----
nr_state() { reset; printf '%s\n' phase=standby not_resent=1 > "$SDIR/smart-compact-state"; }
nr_state; send UserPromptSubmit --arg prompt 'next thing'
ck not-resent-cleared-by-prompt "0" "$(hw not_resent)"
nr_state; send UserPromptSubmit --arg prompt '<task-notification> bg done </task-notification>'
ck not-resent-kept-by-handback "1" "$(hw not_resent)"
nr_state; send UserPromptSubmit --arg prompt "$PEER_MESSAGE"
ck not-resent-kept-by-peer "1" "$(hw not_resent)"
nr_state; send PreCompact --arg trigger manual
ck not-resent-cleared-by-precompact "0" "$(hw not_resent)"
nr_state; send PreToolUse --arg tool_name Bash
ck not-resent-kept-by-tool "1" "$(hw not_resent)"

exit $fail
