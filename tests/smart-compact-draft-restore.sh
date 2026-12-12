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

stash_box 'something else'; fol - 'something else'
ck fol-detached "hook<2000ms" "hook<$([ "$SEND_SEC" -lt 2000 ] && echo 2000ms || echo "${SEND_SEC}ms")"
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

# no stash, but the box shows only part of the prompt (overflow): a follower waits it out, then compares
cc_reset 'line 7' 'line 8'; printf '↑ 6 more' > "$CC/more"; cc_draw
reset; hw_state phase=compacting; printf '%s' $'line 7\nline 8' > "$SDIR/smart-compact-prompt"
send PostCompact --arg trigger manual
ck fol-more-waits "keys= rc=0" "keys=$(keys) rc=$RC"
sleep 0.5; rm -f "$CC/more"; cc_draw; fol_done
ck fol-more-then-cr "<CR>" "$(keys)"

exit $fail
