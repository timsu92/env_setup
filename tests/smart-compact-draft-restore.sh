#!/usr/bin/env bash
# Timing rows for the forced flow's restore follower (#96): after a Ctrl+S
# stash, PostCompact leaves a background process that waits for the hook to
# end and for Claude Code to put the draft back, then compares it. Claude
# Code's put-back is played by the test after the hook returned (cc_pop). These
# rows wait on real time, so they are the ones run many times in parallel
# under load. Usage: smart-compact-draft-restore.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/draft-hook.sh"
export SMART_COMPACT_RESTORE_WAIT_SEC=2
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
# fol_done: waits (up to 20 s) for the follower's last line
fol_done() {
  local i
  for ((i = 0; i < 200; i++)); do grep -q 'restore follower done' "$LOG" 2>/dev/null && return 0; sleep 0.1; done
  echo "follower never finished: $(cat "$LOG" 2>/dev/null)"
}
log_has() { grep -qF "$1" "$LOG" && echo yes || echo "no: $(cat "$LOG" 2>/dev/null)"; }
stash_box() { cc_reset; printf '%s\n' "$@" > "$CC/stash"; }

# the hook does not wait for its follower: when it returns, the follower is still waiting for the draft
# (a follower that held the hook's output would make the hook end only with it; the wait is long here so
# that a slow machine cannot run it out before the check)
stash_box 'something else'; SMART_COMPACT_RESTORE_WAIT_SEC=30 fol - 'something else'
ck fol-detached "follower still running when the hook returned" "$(grep -q 'restore follower done' "$LOG" && echo "follower done first (hook ${SEND_SEC}ms)" || echo 'follower still running when the hook returned')"
sleep 0.3; cc_pop; fol_done
ck fol-draft-restored "keys= back=yes box=something else" "keys=$(keys) back=$(log_has 'the draft is back') box=$(cc_rows)"

stash_box 'something else more'; fol - 'something else'; sleep 0.3; cc_pop; fol_done
ck fol-draft-differs "keys= note=yes" "keys=$(keys) note=$(log_has 'not the draft as it was (input box: differs)')"

stash_box 'fix the bug'; fol 'fix the bug' 'fix the bug'; sleep 0.3; cc_pop; fol_done
ck fol-prompt-restored "<CR>" "$(keys)"

stash_box 'half typed' 'fix the bug'; fol 'fix the bug' 'half typed'; sleep 0.3; cc_pop; fol_done
ck fol-prompt-differs "keys= note=yes" "keys=$(keys) note=$(log_has 'not resubmitted (input box: differs)')"

# put back, then cleared by the user before the comparison: nothing is typed back
stash_box 'fix the bug'
printf '%s\n' "if [ -s '$CC/rows' ] && [ -e '$CC/seen' ]; then : > '$CC/rows'; bash '$T/cc.sh' draw; fi; [ -s '$CC/rows' ] && touch '$CC/seen'; true" > "$CC/on-capture"
fol 'fix the bug' 'fix the bug'; sleep 0.3; cc_pop; fol_done
ck fol-prompt-cleared "keys= note=yes" "keys=$(keys) note=$(log_has 'not resubmitted (input box: empty)')"

# never put back (the stash was overwritten): typed back, compared, CR
stash_box 'fix the bug'; fol 'fix the bug' 'fix the bug'; fol_done
ck fol-prompt-not-restored "fix the bug${NL}<CR>" "$(keys)"

# (#99) never put back, more than one line: pasted back, compared, CR
stash_box $'fix\nthe bug'; fol $'fix\nthe bug' $'fix\nthe bug'; fol_done
ck fol-prompt-multiline-not-restored "keys=<CR> pastes=1" "keys=$(keys) pastes=$(pastes)"
# put back as its placeholder (a big paste in the prompt): pasted again, expanded, compared, CR
stash_box 'see [Pasted text #2 +3 lines]'; cc_pasted 2 $'a\nb\nc\nd'
fol $'see \n\n<pasted_content id="k">\na\nb\nc\nd\n</pasted_content id="k">\n' 'see [Pasted text #2 +3 lines]'; sleep 0.3; cc_pop; fol_done
ck fol-prompt-pasted-restored "keys=<CR> pastes=1 sent=see a${NL}b${NL}c${NL}d${NL}<CR>" "keys=$(keys) pastes=$(pastes) sent=$(cat "$CC/submitted" 2>/dev/null)"

# (#99) screen: the stash comes back with the blocked prompt: left there, no Enter; never back: pasted, no Enter
cc_screen
stash_box 'fix the bug'; (unset TMUX TMUX_PANE; export STY="$$.x" WINDOW=0; fol 'fix the bug' 'fix the bug'); sleep 0.3; cc_pop; fol_done
ck fol-screen-prompt-left "stuff= box=fix the bug note=yes" "stuff=$(grep -c -e ' -X stuff ' -e ' -X paste ' "$FAKE_LOG" | sed 's/^0$//') box=$(cc_rows) note=$(log_has 'left in the input box, not resubmitted (screen')"
stash_box 'something'; (unset TMUX TMUX_PANE; export STY="$$.x" WINDOW=0; fol $'fix\nthe bug' 'something'); fol_done
ck fol-screen-prompt-pasted "box=fix${NL}the bug sent= note=yes" "box=$(cc_rows) sent=$(cat "$CC/submitted" 2>/dev/null) note=$(log_has 'put back into the input box, not resubmitted (screen')"
stash_box 'something'; (unset TMUX TMUX_PANE; export STY="$$.x" WINDOW=0; fol - 'something'); sleep 0.3; cc_pop; fol_done
ck fol-screen-draft-back "stuff= note=yes" "stuff=$(grep -c ' -X stuff ' "$FAKE_LOG" | sed 's/^0$//') note=$(log_has 'a draft is back in the input box')"
cc_noscreen

# 繼續: only into an empty box
stash_box 'something else'; fol - 'something else' interrupted=1; fol_done
ck fol-continue-empty "keys=繼續${NL}<CR> note=yes" "keys=$(keys) note=$(log_has 'did not come back')"
stash_box 'something else'; fol - 'something else' interrupted=1; sleep 0.3; cc_pop; fol_done
ck fol-continue-draft "keys= note=yes" "keys=$(keys) note=$(log_has '繼續 not sent (input box: draft)')"

# a dialog takes the input area instead of the draft coming back: nothing typed
stash_box 'fix the bug'; fol 'fix the bug' 'fix the bug'; sleep 0.3
printf 'Do you want to proceed?\n  1. Yes\n' > "$FAKE_SCREEN_DIR/%3"; fol_done
ck fol-dialog "keys= note=yes" "keys=$(keys) note=$(log_has 'not resubmitted (input box: dialog)')"
# the box cannot be found at all: nothing typed
stash_box 'fix the bug'; fol 'fix the bug' 'fix the bug'; sleep 0.3
printf 'something else entirely\n' > "$FAKE_SCREEN_DIR/%3"; fol_done
ck fol-unsure "keys= note=yes" "keys=$(keys) note=$(log_has 'could not be read')"

# ---- review fixes ----
# fol_claude <state args...>: fol, but the hook runs under a stand-in claude (no IC_CLAUDE_PID): the
# follower must find claude by itself, before its parent hook is gone
fol_claude() {
  local p="$1" d="$2"; shift 2
  reset; hw_state phase=compacting "$@"
  [ "$p" = - ] || printf '%s' "$p" > "$SDIR/smart-compact-prompt"
  [ "$d" = - ] || printf 'mode=stash\nreadable=1\n%s\n' "$d" > "$SDIR/smart-compact-draft"
  send_as_claude PostCompact --arg trigger manual
}
stash_box 'something else'; fol_claude - 'something else' interrupted=1; sleep 0.5; cc_pop; fol_done
ck fol-claude-found-waits "keys= back=yes" "keys=$(keys) back=$(log_has 'the draft is back')"
claude_gone
# claude ends while the follower waits: nothing typed (no 繼續 into the empty box)
stash_box 'something else'; fol_claude - 'something else' interrupted=1; sleep 0.3; claude_gone; fol_done
ck fol-claude-gone-no-keys "" "$(keys)"
stash_box 'fix the bug'; fol_claude 'fix the bug' 'fix the bug'; sleep 0.3; claude_gone; fol_done
ck fol-claude-gone-prompt-not-typed "" "$(keys)"
# the follower runs in a process group of its own and ignores SIGHUP
stash_box 'something else'; fol - 'something else'; sleep 0.2
fpid="$(sed -n 's/.*restore follower started (pid \([0-9]*\)).*/\1/p' "$LOG" | tail -n1)"
fpg="$([ -n "$fpid" ] && ps -o pgid= -p "$fpid" 2>/dev/null | tr -d ' ')" mypg="$(ps -o pgid= -p $$ | tr -d ' ')"
[ -n "$fpid" ] && kill -HUP "$fpid" 2>/dev/null; sleep 0.2; cc_pop; fol_done
ck fol-own-group-ignores-hup "own-group=yes alive-after-hup=yes" "own-group=$([ -n "$fpg" ] && [ "$fpg" != "$mypg" ] && echo yes || echo "no ($fpg vs $mypg)") alive-after-hup=$(log_has 'the draft is back')"
# a stash whose rows were not the whole text (readable=0): no long wait for a compare that cannot match
stash_box 'line 7' 'line 8'; reset; hw_state phase=compacting
printf 'mode=stash\nreadable=0\nline 7\nline 8\n' > "$SDIR/smart-compact-draft"
t0=$(date +%s); send PostCompact --arg trigger manual; sleep 0.3; cc_pop; printf '↓ 3 more' > "$CC/more"; cc_draw; fol_done
ck fol-unreadable-stops-early "fast=yes note=yes" "fast=$([ $(( $(date +%s) - t0 )) -le 4 ] && echo yes || echo no) note=$(log_has 'not compared')"

# no stash, but the box shows only part of the prompt (overflow): a follower waits it out, then compares
cc_reset 'line 7' 'line 8'; printf '↑ 6 more' > "$CC/more"; cc_draw
reset; hw_state phase=compacting; printf '%s' $'line 7\nline 8' > "$SDIR/smart-compact-prompt"
send PostCompact --arg trigger manual
ck fol-more-waits "keys= rc=0" "keys=$(keys) rc=$RC"
sleep 0.5; rm -f "$CC/more"; cc_draw; fol_done
ck fol-more-then-cr "<CR>" "$(keys)"

exit $fail
