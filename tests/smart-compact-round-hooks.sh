#!/usr/bin/env bash
# Round tests through the hook entry and the nudge controller.
source "$(dirname "${BASH_SOURCE[0]}")/lib/round-base.sh"
source "$TESTS_DIR/lib/round-gate.sh"
round_hook_setup
NOW=$(date +%s)

# ---- a planned switch with several sessions (through the hook entry) ----
# Every hook of these rows runs with TMUX_PANE %3, so a key sent to any session shows as one `send-keys` in FAKE_LOG.
# pstate <sid> <phase> [key=value...]: that session's state file as `sim` made it (the mux), in this phase
pstate() {
  local sid="$1" ph="$2"; shift 2
  printf '%s\n' "phase=$ph" "phase_at=$(date +%s)" dirty=0 skip=0 suppress=0 'mux=tmux /s %1' "$@" > "$SC_TMP_BASE/-x/$sid/smart-compact-state"
}
keys() { grep -c ' send-keys ' "$FAKE_LOG"; }
# sfield <sid> <key>: the last value of that key in the session's state file
sfield() { sed -n "s/^$2=//p" "$SC_TMP_BASE/-x/$1/smart-compact-state" | tail -n1; }
# hook_rcs <seconds> <pid>...: waits up to that long for each background hook, then sets HRCS to their exit
# codes, space separated ("running" for one that did not end)
hook_rcs() {
  local t="$1" p r=''; shift
  for p; do
    if [ "$(hook_done "$p" "$t")" = done ]; then wait "$p"; r+="$? "; else r+="running "; fi
  done
  HRCS="${r% }"
}
hooks_kill() {
  python3 "$TESTS_DIR/lib/wait-processes.py" --terminate --match "$T/hooks/smart-compact.sh" || exit 1
}
# waits for the background hook of `send ... &` (pid in $1) for $2 seconds: done or running
hook_done() {
  local i t; t="$(guard "$2")"
  for ((i = 0; i < t * 10; i++)); do kill -0 "$1" 2>/dev/null || break; sleep 0.1; done
  kill -0 "$1" 2>/dev/null && echo running || echo done
}
# pc_start: sidA and sidB need a compact, sidA's planned flow is compacting and its PostCompact runs (APID)
pc_start() {
  gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidA 300000; sim sidB 300000
  # after the first switch the planned query says stay (as the real one does once the account is usable)
  export PLANNED_HOOK='grep -q "^cswap switch" "$FAKE_LOG" && echo stay > "$PLANNED_FILE"'
  pstate sidA compacting
  send sidA PostCompact --arg trigger manual & APID=$!
  KILLS+=("$APID")
  settle 2 '[ -e "$BOARD" ]'
}
pc_start
ck planned-round-waits-for-busy "0|present|0|running" "$(switched)|$(has_board)|$(keys)|$(hook_done "$APID" 0)" "sidA's planned PostCompact, planned says switch 2, sidB is busy: after 2 s no cswap switch, the board is on, no key went to anyone"
pstate sidB compacting
send sidB PostCompact --arg trigger manual & BPID=$!
KILLS+=("$BPID")
hook_rcs 15 "$APID" "$BPID"
ck planned-round-other-planned-joins "0 0|1|absent|2|" "$HRCS|$(switched)|$(has_board)|$(conts)|$(cat "$T/e-sidA" "$T/e-sidB")" "sidB compacts through the planned flow too: both PostCompact hooks end, one cswap switch, the board is gone, both got the follow-up key"
hooks_kill

pc_start
echo sw2 > "$HMODE_FILE"
send sidB PreToolUse --arg tool_name Bash
send sidB PreCompact --arg trigger manual
send sidB PostCompact --arg trigger manual & BPID=$!
KILLS+=("$BPID")
hook_rcs 15 "$APID" "$BPID"
ck planned-round-other-forced-joins "0 0|1|absent|2|" "$HRCS|$(switched)|$(has_board)|$(conts)|$(cat "$T/e-sidA" "$T/e-sidB")" "sidB reaches the limit and goes through the forced flow (PreToolUse, compact, PostCompact): both PostCompact hooks end, one cswap switch, the board is gone, both got the follow-up key"
hooks_kill

# a planned PostCompact that finds a round already on (a forced one, made by sidB) joins it: it waits for sidB
gfresh; sim sidA 300000; sim sidB 300000
export PLANNED_HOOK='grep -q "^cswap switch" "$FAKE_LOG" && echo stay > "$PLANNED_FILE"'
echo sw2 > "$HMODE_FILE"
send sidB PreToolUse --arg tool_name Bash
echo ok > "$HMODE_FILE"; echo 'switch 2' > "$PLANNED_FILE"
pstate sidA compacting
send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
sleep 2
ck planned-round-joins-existing-waits "running|0|present|0" "$(hook_done "$APID" 0)|$(switched)|$(has_board)|$(conts)" "sidB's forced round is on and sidB has not compacted: sidA's planned PostCompact (planned says switch 2) waits, no switch, no follow-up key"
send sidB PreCompact --arg trigger manual
send sidB PostCompact --arg trigger manual & BPID=$!
KILLS+=("$BPID")
hook_rcs 15 "$APID" "$BPID"
ck planned-round-joins-existing-done "0 0|1|absent|2|" "$HRCS|$(switched)|$(has_board)|$(conts)|$(cat "$T/e-sidA" "$T/e-sidB")" "sidB compacted: both hooks end, one cswap switch, the board is gone, both got the follow-up key"
hooks_kill
# the same, but the window resets and sidB sits at a dialog instead: the round ends with no switch and sidA's
# planned flow sends 繼續 on the old account
gfresh; sim sidA 300000; sim sidB 300000
echo sw2 > "$HMODE_FILE"
send sidB PreToolUse --arg tool_name Bash
echo ok > "$HMODE_FILE"; echo 'switch 2' > "$PLANNED_FILE"
pstate sidA compacting
SMART_COMPACT_ROUND_ASK_SEC=1 send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
sleep 2
w="$(hook_done "$APID" 0)"
sed -i 's/"status":"busy"/"status":"waiting"/' "$SD/$(grep -l '"sidB"' "$SD"/*.json | xargs -n1 basename)"
hook_rcs 15 "$APID"
ck planned-waiting-reset-dissolve-continue "running|0|0|absent|1" "$w|$HRCS|$(switched)|$(has_board)|$(conts)" "sidA's planned PostCompact waits for sidB in sidB's forced round; the account is usable again and sidB goes to a dialog: sidA's hook ends, no switch, the board is gone, 繼續 goes out"
hooks_kill

# a session the user interrupted (standby, suppress) is still on the list
for kind in 'suppress=1'; do
  pc_start
  pstate sidB standby "$kind"
  sleep 2
  ck "planned-round-${kind%=1}-still-waited" "0|present|running" "$(switched)|$(has_board)|$(hook_done "$APID" 0)" "sidB is in standby with $kind: sidA still waits, 2 s later nothing is switched"
  icx '__round_mark sidB compacted 1'
  hook_rcs 10 "$APID"
  ck "planned-round-${kind%=1}-then-switches" "0|1|" "$HRCS|$(switched)|$(cat "$T/e-sidA")" "sidB compacted: sidA's hook switches once and ends"
  hooks_kill
done

# /smart-compact-skip (#98), through the hooks: a session that skips the window is not waited for, whoever started
# the round, and one that skips while it waits in the round leaves it
pc_start
send sidB UserPromptSubmit --arg prompt "/smart-compact-skip"
hook_rcs 10 "$APID"
ck planned-round-skip-not-waited "0|1|absent|1|1" "$HRCS|$(switched)|$(has_board)|$(conts)|$(sfield sidB skip)" "sidA waits for sidB (busy); sidB's user types /smart-compact-skip: sidA's PostCompact switches once, the board is gone, sidA gets its follow-up key"
hooks_kill
pc_start
send sidA UserPromptSubmit --arg prompt "/smart-compact-skip"
hook_rcs 10 "$APID"
ck planned-round-skip-while-waiting "0|0|0|absent|standby|1|1" "$HRCS|$(switched)|$(conts)|$(has_board)|$(sfield sidA phase)|$(sfield sidA skip)|$(sfield sidA suppress)" "sidA waits in the round for sidB; sidA's user types /smart-compact-skip: sidA's PostCompact ends with no switch and no key, sidA has left the round (it was the only line: the board is gone), sidA is in standby with skip and suppress"
hooks_kill
# the forced flow is not skipped: sidB skipped the window, yet at the limit its own gate pulls it in, its compact is
# typed and its PreCompact is on the board
gfresh; sim sidA 300000; sim sidB 300000; pstate sidB standby
send sidB UserPromptSubmit --arg prompt "/smart-compact-skip"
echo sw2 > "$HMODE_FILE"
send sidB PreToolUse --arg tool_name Bash
f1="$(compacts)|$(has_board)|$(sfield sidB phase)|$(sfield sidB kind)"
send sidB PreCompact --arg trigger manual
ck skip-forced-still-runs "1|present|queued|forced|compacting|1" "$f1|$(bd | sed -n 's/^session sidB \([a-z]*\) .*/\1/p')|$(sfield sidB skip)" "sidB skipped, then its account is used up: its PreToolUse types /compact (forced, queued), the round is on, its PreCompact marks it compacting on the board, the skip stays"
hooks_kill

# the planned flow's armed and stopped start no round, though planned says `switch 2` and a session needs a compact
gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidA 300000; sim sidB 300000
pstate sidA stopped
send sidA PostToolUse --arg tool_name Read --argjson tool_input '{"file_path":"/etc/hostname"}'
a1="$(sed -n 's/^phase=//p' "$SC_TMP_BASE/-x/sidA/smart-compact-state" | tail -n1)|$(has_board)"
send sidA Stop --arg last_assistant_message '[[STOP_FOR_COMPACT]]' --argjson background_tasks '[]' --argjson session_crons '[]'
a2="$(sed -n 's/^phase=//p' "$SC_TMP_BASE/-x/sidA/smart-compact-state" | tail -n1)|$(has_board)"
ck planned-armed-no-round "armed|absent stopped|absent" "$a1 $a2" "stopped -> armed (a tool call) -> stopped (the marker): the board is never made"

# the global throttle on planned when the helper says ok and a round is on: one question per ROUND_ASK_SEC
gfresh; board "started $NOW" "gen thr"; echo 'switch 2' > "$PLANNED_FILE"
for i in 1 2 3 4 5; do gate "th$i" sidC; done
ck gate-ok-planned-throttled "0 0 0 0 0|1|present" "$(for i in 1 2 3 4 5; do cat "$T/g-th$i.rc"; done | paste -sd' ')|$(grep -c '^helper planned' "$FAKE_LOG")|$(has_board)" "a round is on, the helper says ok, planned says switch 2: five gates in the same second all let the turn through, planned was asked once, the board stays"
ck gate-ok-planned-checked-written "1" "$(grep -c '^checked [0-9]*$' "$BOARD")" "the board has one checked line"
sed -i "s/^checked .*/checked $((NOW - 121))/" "$BOARD"; echo stay > "$PLANNED_FILE"
gate th6 sidC
ck gate-ok-planned-due-again "0|2|absent" "$(cat "$T/g-th6.rc")|$(grep -c '^helper planned' "$FAKE_LOG")|$(has_board)" "the last question was 121 s ago: planned is asked again, says stay, and the board is gone"
gfresh; board "started $NOW" "gen thr2" "checked $(( $(date +%s) - 115 ))"; echo stay > "$PLANNED_FILE"
gate th7 sidC
ck gate-ok-planned-not-due "0|0|present" "$(cat "$T/g-th7.rc")|$(grep -c '^helper planned' "$FAKE_LOG")|$(has_board)" "the last question was 115 s ago: planned is not asked, the board stays"

# __round_check_due and the checked line
fresh
icx '__round_check_due 1000'; rc=$?
ck check-due-no-board "1|absent" "$rc|$(has_board)" "no board: not due, nothing is made"
board "started 900" "gen g" "session s1 compacted 950"
icx '__round_check_due 1000'; rc=$?
ck check-due-first "0|started 900
checked 1000
session s1 compacted 950" "$rc|$(bd)" "a board without a checked line is due, and the line is written (everything else stays)"
icx '__round_check_due 1119'; rc=$?
ck check-due-recent "1|checked 1000" "$rc|$(grep '^checked' "$BOARD")" "119 s later: not due, the line is untouched"
icx '__round_check_due 1120'; rc=$?
ck check-due-edge "0|checked 1120" "$rc|$(grep '^checked' "$BOARD")" "120 s later: due, the line is renewed"
board "started 900" "checked 5000"
icx '__round_check_due 1000'; rc=$?
ck check-due-future-stamp "0|checked 1000" "$rc|$(grep '^checked' "$BOARD")" "a checked stamp later than now (the clock stepped back) is due, and is rewritten to now"
board "started 900" "checked abc" "checked 1 2" "checked -5"
got="$(icx '__round_read; printf "%s" "$RB_checked"')"
ck round-read-checked-bad "0" "$got" "a checked line that is not a number, or has more fields, is skipped: 0"
board "started 900" "checked 777"
icx '__round_mark s1 compacted 800; __round_release me; __round_refresh me 900; __round_claim me 900'
ck round-checked-survives-writes "checked 777" "$(grep '^checked' "$BOARD")" "a mark, a release and a claim write the board again and keep the checked line"

# a cached `switch <n>` that another gate has since put on the board's failed list is asked for again (excluding it)
# at once: the gate that holds the claim fails 2 and is stopped, the other must carry the round on to 3
gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidC 300000
export STUB_SWITCH_RC_2=1 FAILSW=2
export PLANNED_HOOK='case "$*" in *--exclude*2*) echo "switch 3" > "$PLANNED_FILE" ;; esac'
export GATE_PRE='__ab() { ! grep -q "^cswap switch 2" "$FAKE_LOG"; }'
gate_bg fa sidA "" __ab planned
SMART_COMPACT_ROUND_POLL_SEC=5 gate_bg fb sidB "" "" planned
sleep 2
icx '__round_mark sidC compacted 1'
ck gate-planned-failed-by-other-reasks "4|0|cswap switch 2 cswap switch 3|" "$(wait_rc fa 12)|$(wait_rc fb 15)|$(grep '^cswap switch' "$FAKE_LOG" | paste -sd' ')|$(cat "$T/g-fb.err")" "two planned waiters cache switch 2, the first holds the claim, fails 2 and is stopped: the other asks again with --exclude 2, and switches to 3 (rc 0)"
unset GATE_PRE PLANNED_HOOK
gfresh; echo fail23 > "$HMODE_FILE"; sim sidC 300000
export STUB_SWITCH_RC_2=1 FAILSW=2
export GATE_PRE='__ab() { ! grep -q "^cswap switch 2" "$FAKE_LOG"; }'
gate_bg da sidA "" __ab
SMART_COMPACT_ROUND_POLL_SEC=5 gate_bg db sidB
sleep 2
icx '__round_mark sidC compacted 1'
ck gate-failed-by-other-reasks "4|0|cswap switch 2 cswap switch 3|" "$(wait_rc da 12)|$(wait_rc db 15)|$(grep '^cswap switch' "$FAKE_LOG" | paste -sd' ')|$(cat "$T/g-db.err")" "the same for the default gate: the other asks again with the failed account excluded and switches to 3, without the 'named again' message"
unset GATE_PRE

# an error from the helper while a planned gate is already waiting is no reason to stop waiting
gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidC 300000
SMART_COMPACT_ROUND_ASK_SEC=2 gate_bg er sidA "" "" planned
settle 1 '[ -e "$BOARD" ]'
echo error:x > "$PLANNED_FILE"
sleep 4
ck gate-planned-error-while-waiting-keeps-waiting "running|0|present" "$(wait_rc er 0)|$(switched)|$(has_board)" "the helper answers error:x at the gate's re-asks while it waits: it is still waiting, nothing switched"
echo 'switch 2' > "$PLANNED_FILE"
icx '__round_mark sidC compacted 1'
ck gate-planned-error-while-waiting-switches "0|1" "$(wait_rc er 8)|$(switched)" "sidC compacted and the helper says switch 2 again: one cswap switch, rc 0"

# ---- a round on holds every compact of a session in its PostCompact until the round is over ----
# A compact the user typed, one Claude Code started by itself or one another session sent is not a compact of either
# flow. While the board exists the forced flow's PostCompact holds it (phase waiting, kind forced, held 1, pc_pid its
# own pid) and sends nothing when the round ends; the two flows' own compacts wait for the round too, before the
# follow-up key. The planned query says `switch 2` in these rows, which is what keeps a round alive: sidB is busy
# and has to compact first, and a hook that holds joins the round through the planned query like any other gate.
# hs <sid> <key>: one key of that session's state file (the last line that has it)
hs() { sed -n "s/^$2=//p" "$SC_TMP_BASE/-x/$1/smart-compact-state" | tail -n1; }
# HELD: a condition for settle: sidA's hook holds, its state file says waiting with a pc_pid
HELD='[ "$(hs sidA phase)" = waiting ] && [ "$(hs sidA pc_pid)" -gt 0 ] 2>/dev/null'
# pcok <pid> <flow>: ok when the pid is alive and is that flow's script (what unhold will check)
pcok() {
  if [ -n "$1" ] && [ "$1" != 0 ] && kill -0 "$1" 2>/dev/null && tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null | grep -q "smart-compact-$2.sh"; then echo ok; else echo "bad($1)"; fi
}
# hold_case <name> <trigger> <release> <board line>...: sidA gets the PostCompact of a compact that is none of its flows'
# while the round is on and sidB has not compacted; <release> is how the round ends: mark (sidB compacts, planned
# says stay, which ends the round through the gate) or delete (the board is deleted, planned says stay)
hold_case() {
  local name="$1" trig="$2" rel="$3"; shift 3
  gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidA 300000; sim sidB 300000
  NOW=$(date +%s)
  board "started $NOW" "$@"
  send sidA PreCompact --arg trigger "$trig"
  send sidA PostCompact --arg trigger "$trig" & APID=$!
  KILLS+=("$APID")
  settle 2 "$HELD"
  ck "$name" "running|waiting|forced|1|ok|0|present" "$(hook_done "$APID" 0)|$(hs sidA phase)|$(hs sidA kind)|$(hs sidA held)|$(pcok "$(hs sidA pc_pid)" forced)|$(keys)|$(has_board)" "$trig compact, the round is on and sidB has not compacted: 2 s later the hook is still running, sidA is waiting (kind forced, held 1, pc_pid the forced flow's script), no key, the board stays"
  echo stay > "$PLANNED_FILE"
  case "$rel" in
    mark) icx '__round_mark sidB compacted 1' ;;
    delete) board_clear ;;
  esac
  hook_rcs 6 "$APID"
  ck "$name-released" "0|standby||0|0|0|" "$HRCS|$(hs sidA phase)|$(hs sidA kind)|$(hs sidA held)|$(hs sidA pc_pid)|$(keys)|$(cat "$T/e-sidA")" "the round ends ($rel): the hook ends, rc 0, sidA is back in standby (held 0, pc_pid 0), no key at all, nothing on stderr"
  hooks_kill
}
hold_case hold-manual manual mark
hold_case hold-auto auto delete
# the compact was sent for sidA by another session: the board has it as sent, PreCompact marks it compacting
hold_case hold-sent manual delete "session sidA sent $NOW"

# no board: the PostCompact of a foreign compact ends at once, the state is as it was, nobody is asked
gfresh; sim sidA 300000; sim sidB 300000
cp "$SC_TMP_BASE/-x/sidA/smart-compact-state" "$T/state-before"
send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
hook_rcs 3 "$APID"
cmp -s "$T/state-before" "$SC_TMP_BASE/-x/sidA/smart-compact-state" && same=same || same=changed
ck hold-no-board "0|same|0|0|" "$HRCS|$same|$(grep -c '^helper ' "$FAKE_LOG")|$(keys)|$(cat "$T/e-sidA")" "no board: the PostCompact of a foreign compact ends at once, the state file is the same, no helper call, no key"
# (the board is gone before the hold starts: __round_hold returns at the first look, without a helper call)
got="$(icx '__round_hold "" F; echo "$?"')"
ck hold-no-board-direct "0|0" "$got|$(grep -c '^helper ' "$FAKE_LOG")" "__round_hold with no board returns 0 at once and asks nobody"

# the round ends between PostCompact reading the board and the hold's first look: the planned question the hold
# asks first deletes it, so the hook must end at once and not sleep a poll (15 s here) first
gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidA 300000; sim sidB 300000
export PLANNED_HOOK='rm -f "$SC_TMP_BASE/smart-compact-round"; echo stay > "$PLANNED_FILE"'
NOW=$(date +%s); board "started $NOW"
SMART_COMPACT_ROUND_POLL_SEC=15 send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
hook_rcs 1 "$APID"
ck hold-round-ends-at-start "0|standby|0|" "$HRCS|$(hs sidA phase)|$(keys)|$(cat "$T/e-sidA")" "the board is deleted while the hold asks its first question: the hook ends within 1 s (a poll is 15 s), back in standby, no key"
hooks_kill

# the hook is the last one on the round (every waiter left): the planned question that says switch 2 makes it switch
gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidA 300000
export PLANNED_HOOK='grep -q "^cswap switch" "$FAKE_LOG" && echo stay > "$PLANNED_FILE"'
NOW=$(date +%s); board "started $NOW" "session sidA compacting $NOW"
send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
hook_rcs 8 "$APID"
ck hold-last-participant-switches "0|1|absent|0|standby|" "$HRCS|$(switched)|$(has_board)|$(keys)|$(hs sidA phase)|$(cat "$T/e-sidA")" "only sidA is left on the round and planned says switch 2: the held hook switches once, the board is gone, no key, back in standby"
hooks_kill

# claude ends while the hook holds: the hook ends, standby, no key
gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidA 300000; sim sidB 300000
sleep 300 & CP=$!; KILLS+=("$CP")
NOW=$(date +%s); board "started $NOW"
SC_CLAUDE_PID=$CP send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
settle 2 "$HELD"
w1="$(hook_done "$APID" 0)|$(hs sidA phase)"
kill "$CP"; wait "$CP" 2>/dev/null
hook_rcs 6 "$APID"
ck hold-claude-gone "running|waiting 0|standby|0|0|" "$w1 $HRCS|$(hs sidA phase)|$(hs sidA held)|$(keys)|$(cat "$T/e-sidA")" "claude's process ends while the hook holds: the hook ends, standby, held 0, no key"
hooks_kill

# the planned flow is armed when a foreign compact (the user's /compact) starts: its PreCompact takes the compact over
# (__planned_takeover: standby, suppress=1), so the PostCompact finds standby and holds like any other. The hold's return to
# standby must keep the suppress the takeover recorded (the user stepped in for this window), and sends no key.
gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidA 300000; sim sidB 300000
NOW=$(date +%s); board "started $NOW"
pstate sidA armed
send sidA PreCompact --arg trigger manual
t1="$(hs sidA phase)|$(hs sidA suppress)"
send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
settle 2 "$HELD"
ck hold-armed-takeover "standby|1 running|waiting|forced|1|0" "$t1 $(hook_done "$APID" 0)|$(hs sidA phase)|$(hs sidA kind)|$(hs sidA held)|$(keys)" "sidA's planned flow is armed, the user's /compact: PreCompact takes it over (standby, suppress 1), PostCompact holds (waiting, kind forced, held 1), no key"
echo stay > "$PLANNED_FILE"; board_clear
hook_rcs 6 "$APID"
ck hold-armed-takeover-released "0|standby||0|1|0|" "$HRCS|$(hs sidA phase)|$(hs sidA kind)|$(hs sidA held)|$(hs sidA suppress)|$(keys)|$(cat "$T/e-sidA")" "the round ends: the hook ends, back in standby with held 0 and suppress still 1, no key, nothing on stderr"
hooks_kill

# the forced flow's own compact: the gate lets it through (the account is usable) but another session's planned round
# is still on: the follow-up key waits for that round to end
gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidA 300000; sim sidB 300000
NOW=$(date +%s); board "started $NOW"
pstate sidA compacting kind=forced interrupted=1
send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
settle 3 "$HELD"
ck hold-own-forced "running|waiting|forced|0|ok|0" "$(hook_done "$APID" 0)|$(hs sidA phase)|$(hs sidA kind)|$(hs sidA held)|$(pcok "$(hs sidA pc_pid)" forced)|$(conts)" "the forced flow's own compact, the gate returns but the round is still on: 3 s later the hook waits (waiting, pc_pid its own, held 0) and no 繼續 went out"
echo stay > "$PLANNED_FILE"; board_clear
EXACT=1 hook_rcs 6 "$APID"   # (the one hold row that keeps its limit: see GUARD_SEC)
ck hold-own-forced-released "0|1|standby|" "$HRCS|$(conts)|$(hs sidA phase)|$(cat "$T/e-sidA")" "the round ends: the hook ends within 6 s and sends 繼續 once, back in standby"
hooks_kill

# A TERM (what `smart-compact unhold` sends) reaches the forced PostCompact while its gate runs `cswap switch`: the
# signal waits until the switch and the board's bookkeeping for it are done, then the hook ends (rc 1, no key).
# The switch is held (hold_switch) until the TERM is in; HDONE makes an account active only once its switch finished.
# forced_switch_term <rc of cswap switch 2> [<TERMs>]: the row's run; B_HELD is the hook and the switch 1 s after the
# TERM (or the TERMs, 0.3 s apart)
forced_switch_term() {
  local i
  gfresh; echo sw2 > "$HMODE_FILE"; export HDONE=1 SMART_COMPACT_SWITCH_CLAIM_TTL_SEC=60; sim sidA 300000
  [ "$1" = 0 ] || export STUB_SWITCH_RC_2="$1"
  pstate sidA compacting kind=forced interrupted=1
  hold_switch
  send sidA PostCompact --arg trigger manual & APID=$!
  KILLS+=("$APID")
  switch_started 30
  for ((i = 0; i < ${2:-1}; i++)); do [ "$i" = 0 ] || sleep 0.3; kill -TERM "$(hs sidA pc_pid)"; done
  sleep 1
  B_HELD="$(hook_done "$APID" 0)|$(pgrep -f "[/]${T#/}/cbin/cswap switch 2" >/dev/null && echo cswap-running || echo cswap-gone)"
  release_switch
  hook_rcs 15 "$APID"
  export SMART_COMPACT_SWITCH_CLAIM_TTL_SEC=3
}
forced_switch_term 0
ck forced-term-during-switch-held "running|cswap-running" "$B_HELD" "1 s after the TERM the hook still runs and cswap switch was not killed"
ck forced-term-during-switch-done "1|done|absent|0|standby" "$HRCS|$([ -e "$DONE_DIR/done-2" ] && echo done || echo cut)|$(has_board)|$(conts)|$(hs sidA phase)" "once released the switch finishes, the round is over (board gone), then the TERM ends the hook: rc 1, no 繼續, standby"
hooks_kill
forced_switch_term 1
ck forced-term-during-failed-switch-held "running|cswap-running" "$B_HELD" "the same with a switch that fails: the hook waits for it too"
ck forced-term-during-failed-switch-done "1|failed 2|no-claim|0" "$HRCS|$(grep '^failed ' "$BOARD" 2>/dev/null)|$(grep -q '^switching sidA' "$BOARD" 2>/dev/null && echo claim-left || echo no-claim)|$(conts)" "the failed switch is put on the board (failed 2) and the right to switch handed back before the TERM ends the hook"
hooks_kill
# a second TERM while the first is held changes nothing: the hook still waits for the switch, then ends once
forced_switch_term 0 2
ck forced-two-terms-during-switch "running|cswap-running|1|done|absent|0|standby" "$B_HELD|$HRCS|$([ -e "$DONE_DIR/done-2" ] && echo done || echo cut)|$(has_board)|$(conts)|$(hs sidA phase)" "two TERMs during the switch: the switch finishes and the round is over, then the hook ends with rc 1, no 繼續"
hooks_kill
# the same TERM while another session's compact is held (__forced_hold_foreign) and the hold's gate runs a switch that
# fails: the board stays (failed 2), so the round goes on, yet the TERM ends the hook as soon as the switch is done,
# not once the round is over
gfresh; echo sw2 > "$HMODE_FILE"; echo 'switch 2' > "$PLANNED_FILE"; export HDONE=1 SMART_COMPACT_SWITCH_CLAIM_TTL_SEC=60 STUB_SWITCH_RC_2=1
sim sidA 300000; NOW=$(date +%s); board "started $NOW"
pstate sidA standby
hold_switch
send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
switch_started 30
kill -TERM "$(hs sidA pc_pid)"
sleep 1
B_HELD="$(hook_done "$APID" 0)|$(pgrep -f "[/]${T#/}/cbin/cswap switch 2" >/dev/null && echo cswap-running || echo cswap-gone)"
release_switch
EXACT=1 hook_rcs 5 "$APID"
export SMART_COMPACT_SWITCH_CLAIM_TTL_SEC=3
ck forced-hold-term-during-switch "running|cswap-running|1|present|failed 2|standby|0" "$B_HELD|$HRCS|$(has_board)|$(grep '^failed ' "$BOARD" 2>/dev/null)|$(hs sidA phase)|$(hs sidA held)" "a held compact: the TERM waits for the hold's switch, then ends the hook within 5 s while the round is still on (rc 1, standby, held 0)"
hooks_kill

# the planned flow's own compact: planned says stay and the account is usable, yet the board stays (it was asked
# less than ROUND_ASK_SEC ago): the follow-up key waits for the board to go, and pc_pid is the planned flow's pid
gfresh; echo stay > "$PLANNED_FILE"; sim sidA 300000
NOW=$(date +%s); board "started $NOW" "checked $NOW"
pstate sidA compacting
send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
settle 3 "$HELD"
ck hold-own-planned "running|waiting|planned|ok|0" "$(hook_done "$APID" 0)|$(hs sidA phase)|$(hs sidA kind)|$(pcok "$(hs sidA pc_pid)" planned)|$(conts)" "the planned flow's own compact, planned says stay, the board stays: 3 s later the hook waits (waiting, pc_pid the planned flow's own) and no 繼續 went out"
board_clear
hook_rcs 6 "$APID"
ck hold-own-planned-released "0|1|continuing|0|" "$HRCS|$(conts)|$(hs sidA phase)|$(hs sidA pc_pid)|$(cat "$T/e-sidA")" "the board is deleted: the hook ends and sends 繼續 once (continuing, pc_pid back to 0)"
hooks_kill

# claude ends while the planned flow's own compact holds (here the gates have nothing left to wait for, so the
# hold's own look at abort_fn is what ends it): the hook ends without a key
gfresh; echo stay > "$PLANNED_FILE"; sim sidA 300000
sleep 300 & CP=$!; KILLS+=("$CP")
NOW=$(date +%s); board "started $NOW" "checked $NOW"
pstate sidA compacting
SC_CLAUDE_PID=$CP send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
settle 3 "$HELD"
w1="$(hook_done "$APID" 0)|$(hs sidA phase)"
kill "$CP"; wait "$CP" 2>/dev/null
hook_rcs 6 "$APID"
ck hold-own-planned-claude-gone "running|waiting 0|0|" "$w1 $HRCS|$(conts)|$(cat "$T/e-sidA")" "claude's process ends while the planned flow's hook holds: it ends without sending 繼續"
hooks_kill
unset PLANNED_HOOK

# ---- smart-compact unhold lets go of a hook that holds ----
# uh <query>: `smart-compact unhold <query>` against the sessions of these rows; rc in UR, stdout in UO, stderr in UE
uh() { UO="$(SMART_COMPACT_HELPERS="$T/smart-compact-common.sh" bash "$SRC/smart-compact" unhold "$1" 2>"$T/u-err")"; UR=$?; UE="$(cat "$T/u-err")"; }
# project <sid> <name>: the session's directory is /home/u/<name> (sim gives every session the same one)
project() { sed -i "s#/home/u/proj#/home/u/$2#" "$(grep -l "\"sessionId\":\"$1\"" "$SD"/*.json)"; }

# a foreign compact (the user's /compact) is held, the round is not over: unhold ends the hook, sends no key, and the
# round goes on
gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidA 300000; project sidA alpha; sim sidB 300000; project sidB beta
NOW=$(date +%s); board "started $NOW"
send sidA PreCompact --arg trigger manual
send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
settle 2 "$HELD"
w1="$(hook_done "$APID" 0)|$(hs sidA phase)"
PC="$(hs sidA pc_pid)"
uh alpha
hook_rcs 3 "$APID"
ck unhold-releases "running|waiting|0|unheld alpha (n): sent SIGTERM to $PC||1|standby|0|0|0|present|" "$w1|$UR|$UO|$UE|$HRCS|$(hs sidA phase)|$(hs sidA held)|$(hs sidA pc_pid)|$(keys)|$(has_board)|$(cat "$T/e-sidA")" "the hook holds sidA's foreign compact: unhold alpha exits 0 and says so, the hook ends within 3 s (rc 1, as on any SIGTERM), sidA is back in standby (held 0, pc_pid 0), no key, the board is still there"
hooks_kill

# the planned flow's own compact is held: unhold ends that hook too, and no 繼續 goes out
gfresh; echo stay > "$PLANNED_FILE"; sim sidA 300000; project sidA alpha
NOW=$(date +%s); board "started $NOW" "checked $NOW"
pstate sidA compacting
send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
settle 3 "$HELD"
w1="$(hook_done "$APID" 0)|$(hs sidA phase)"
PC="$(hs sidA pc_pid)"
uh alpha
hook_rcs 3 "$APID"
ck unhold-planned-own "running|waiting|0|unheld alpha (n): sent SIGTERM to $PC||1|standby|0|0|present|" "$w1|$UR|$UO|$UE|$HRCS|$(hs sidA phase)|$(hs sidA pc_pid)|$(conts)|$(has_board)|$(cat "$T/e-sidA")" "the planned flow's own compact is held: unhold alpha exits 0, the hook ends within 3 s, sidA is back in standby (pc_pid 0), no 繼續, the board stays"
hooks_kill

# the helper fails while a hook holds: the default gate inside the hold says nothing (its "skipping rate-limit gate for
# this turn" is about a turn, and the hold goes on), and nothing is typed
gfresh; echo err > "$HMODE_FILE"; echo stay > "$PLANNED_FILE"; sim sidA 300000; sim sidB 300000
NOW=$(date +%s); board "started $NOW" "checked $NOW"
send sidA PreCompact --arg trigger manual
send sidA PostCompact --arg trigger manual & APID=$!
KILLS+=("$APID")
settle 3 "$HELD"
w1="$(hook_done "$APID" 0)|$(hs sidA phase)|$(cat "$T/e-sidA")"
board_clear
hook_rcs 6 "$APID"
ck hold-helper-error-quiet "running|waiting| 0|0|" "$w1 $HRCS|$(keys)|$(cat "$T/e-sidA")" "the helper answers error:x to the hold's questions: 3 s later the hook still holds with nothing on stderr; the board is deleted, it ends, no key, nothing on stderr"
hooks_kill

# ---- a waiting session types /compact into the idle sessions whose cache is still hot ----
# __round_nudge <now> (what the gate's waiting branch calls): for every session that is idle or at a
# shell, needs a compact (hot cache, big context, a send target) and has no progress of its own on the
# board, types `/compact <text>` and records `session <sid> sent <now>`. sidA is the caller (self),
# sidB the session that is nudged: pane %5, whose screen the fake tmux takes from $FAKE_SCREEN_DIR.
export FAKE_SCREEN_DIR="$T/screens"
NTXT="$(icx 'printf %s "$SMART_COMPACT_NUDGE_COMPACT_TEXT"')"
# nfresh [status] [context]: sidA (self, idle, hot, big) and sidB (given status, default idle) with an empty input box in %5
nfresh() {
  gfresh; rm -rf "${FAKE_SCREEN_DIR:?}"; mkdir -p "$FAKE_SCREEN_DIR"
  cp "$T/screen-empty" "$FAKE_SCREEN_DIR/%5"; echo "2 1 0" > "$FAKE_SCREEN_DIR/%5.cursor"
  sim sidA 300000 idle; sim sidB "${2:-300000}" "${1:-idle}" %5
  NOW=$(date +%s)
}
# nudge <now>: __round_nudge as sidA, its rc in NRC
# (and then waits for the senders it may have started, see nsend_all; NUDGE_NOWAIT=1: returns with the gate)
nudge() { SMART_COMPACT_SELF=sidA icx "__round_nudge $1" 2>"$T/err"; NRC=$?; [ "${NUDGE_NOWAIT:-0}" = 1 ] || nsend_all; }
# nsend_all: waits (up to 30 s) for every nudge sender still running, in any session's directory
nsend_all() {
  local i p f left
  for ((i = 0; i < 300; i++)); do
    left=0
    for f in "$SC_TMP_BASE"/-x/*/smart-compact-nudge-send; do
      { read -r p _ < "$f"; } 2>/dev/null && kill -0 "$p" 2>/dev/null && left=1
    done
    [ "$left" = 1 ] || return 0
    sleep 0.1
  done
  NSEND_STUCK="a nudge sender was still running 30 s after the gate returned"
}
# (a sender nsend_all gave up on fails the next row, with that reason)
eval "$(declare -f ck | sed '1s/^ck /__ck_rows /')"
ck() { if [ -n "${NSEND_STUCK:-}" ]; then bad "$1" "$4" "$NSEND_STUCK"; NSEND_STUCK=''; return; fi; __ck_rows "$@"; }
# sent <pane>: how many /compact <text> went to that pane
sent() { grep -cxF "tmux -S /s send-keys -l -t $1 /compact $NTXT" "$FAKE_LOG"; }
# in_waiting <now>: whether __round_waiting lists sidB
in_waiting() { waiting "$1"; case " $WAIT " in *" sidB "*) echo yes ;; *) echo no ;; esac; }
# bstate <sid> <key=value>...: adds those keys to the session's state file
bstate() { local f="$SC_TMP_BASE/-x/$1/smart-compact-state"; shift; printf '%s\n' "$@" >> "$f"; }
# bsb: sidB's line on the board
bsb() { bd | grep '^session sidB '; }
# bsbt: sidB's line on the board with its stamp as <t> (a claim is stamped when it is taken, not with the lap's now)
bsbt() { bsb | sed -E 's/ [0-9]+$/ <t>/'; }
# crs: the CR-only send-keys that went to %5; keys5: every send-keys that went to %5
crs() { grep -c "send-keys -l -t %5 $CR\$" "$FAKE_LOG"; }
keys5() { grep -c 'send-keys -l -t %5' "$FAKE_LOG"; }

# __cache_nearly_cold <hot_until> <now>: 0 when the cache has at most SMART_COMPACT_NUDGE_SOON_PCT (18) percent of
# SMART_COMPACT_CACHE_TTL_SEC left (at 3600 s that is 648 s, 10.8 minutes), so the nudge cannot wait for the busy sessions
# rows: <ttl> <seconds left> <want rc>
while read -r ttl left want; do
  got="$(icx "SMART_COMPACT_CACHE_TTL_SEC=$ttl; __cache_nearly_cold \$(( 1780000000 + $left )) 1780000000; echo \$?" 2>&1)"
  ck "nearly-cold-$ttl-$left" "$want" "$got" "TTL $ttl s with $left s left: rc $want"
done <<'ROWS'
3600 648 0
3600 649 1
3600 1 0
3600 0 0
3600 -5 0
3600 3600 1
300 54 0
300 55 1
ROWS
for arg in "" "x" "12a"; do
  got="$(icx "__cache_nearly_cold '$arg' 1780000000; echo \$?" 2>&1)"
  ck "nearly-cold-bad-${arg:-empty}" 1 "$got" "hot_until '$arg' is not a time: not nearly cold (rc 1), nothing on stderr"
done
ck nearly-cold-pct 18 "$(icx 'printf %s "$SMART_COMPACT_NUDGE_SOON_PCT"')" "the threshold is 18 percent"

ck nudge-text "這次 compact 是因為這台機器要切換帳號，趁這個 session 的 cache 還熱先壓縮，不是使用者要求的。摘要請保留目前做到哪裡、完成了什麼、每一個還在等使用者回答的問題。若有待接續 subagent，也保留名稱/id、停在哪、剩哪些單位。" "$NTXT" "the text __round_nudge types: why the compact happens and what the summary keeps, nothing that tells the session to stop afterwards"

nfresh; board "started $NOW"
nudge "$NOW"
ck nudge-hot-idle "0|1|0|started $NOW
session sidB sent $NOW" "$NRC|$(sent %5)|$(grep -c 'send-keys -l -t %1' "$FAKE_LOG")|$(bd)" "sidB idle and hot: one /compact <text> goes to its pane %5 (none to self's %1) and the board has sidB sent now"
ck nudge-cr "1" "$(grep -c "send-keys -l -t %5 $CR\$" "$FAKE_LOG")" "the text is followed by a CR"

nfresh shell; board "started $NOW"
nudge "$NOW"
ck nudge-shell "1|session sidB sent $NOW" "$(sent %5)|$(bsb)" "sidB at a shell gets it too"

nfresh; SIM_AGE=7200 sim sidB 300000 idle %5; board "started $NOW"
nudge "$NOW"
ck nudge-cold "0|started $NOW|no" "$(sent %5)|$(bd)|$(in_waiting "$NOW")" "sidB's cache went cold 2 h ago: nothing is sent, the board is as it was, and sidB is not waited for"

nfresh waiting; board "started $NOW"
nudge "$NOW"
ck nudge-waiting-status "0|started $NOW|yes" "$(sent %5)|$(bd)|$(in_waiting "$NOW")" "sidB sits at a dialog (status waiting): no key goes in, and it is still waited for"

nfresh busy; board "started $NOW"
nudge "$NOW"
ck nudge-busy "0|started $NOW" "$(sent %5)|$(bd)" "sidB is busy: nothing is sent (its own gate deals with it)"

nfresh idle 100000; board "started $NOW"
nudge "$NOW"
ck nudge-small-context "0|started $NOW" "$(sent %5)|$(bd)" "sidB's context is 100000, below the minimum: nothing is sent"

# a draft in sidB's box (#100): the box model of tests/lib/cc-box.sh plays Claude Code in pane %5 (Ctrl+S stashes,
# Ctrl+U clears, a CR submits); its hooks go only to the rows that call mnudge
source "$TESTS_DIR/lib/cc-box.sh"
source "$TESTS_DIR/lib/peer-prompts.sh"
# (sidB's entry hook, for the rows whose box model runs it behind a submitted prompt)
mkdir -p "$T/hooks"; cp "$SRC"/hooks/smart-compact*.sh "$T/hooks/"; chmod +x "$T"/hooks/*.sh
export CC_PANE=%5
CC_ON_SEND="$FAKE_ON_SEND" CC_ON_CAPTURE="$FAKE_ON_CAPTURE"
unset FAKE_ON_SEND FAKE_ON_CAPTURE
# mnudge <now>: nudge with the box model behind the fake tmux
mnudge() { FAKE_ON_SEND="$CC_ON_SEND" FAKE_ON_CAPTURE="$CC_ON_CAPTURE" nudge "$@"; }
# mdraft <row>...: nfresh, a board, and these rows in sidB's box
mdraft() { nfresh; board "started $NOW"; cc_reset "$@"; }
# k5: every key that went to %5, in order: C-s, C-e C-u…, a typed text (the nudge as /compact) or <CR>
k5() {
  grep ' send-keys .*-t %5 ' "$FAKE_LOG" | sed -e 's/^tmux -S [^ ]* send-keys -l -t %5 //' -e 's/^tmux -S [^ ]* send-keys -t %5 //' \
    -e "s|^/compact $NTXT\$|/compact|" | sed "s/\r/<CR>/"
}
mdraft 'hello'
mnudge "$NOW"
ck nudge-draft-stash "C-s|/compact|<CR>|session sidB sent <t>|yes|hello|" "$(k5 | tr '\n' '|')$(bsbt)|$(in_waiting "$NOW")|$(cc_stash)|$(cc_rows)" "sidB's box holds a draft and no stash hint: one Ctrl+S, the box reads empty, /compact goes in, sent is on the board and the round waits for sidB; the draft is in Claude Code's stash"
mdraft 'hello'; : > "$CC/cs-noop"
mnudge "$NOW"
ck nudge-draft-stash-not-empty "C-s|session sidB skipped <t>|no|hello" "$(k5 | tr '\n' '|')$(bsbt)|$(in_waiting "$NOW")|$(cc_rows)" "Ctrl+S leaves the box as it was: no /compact, sidB is skipped and not waited for, the draft is still in the box"
# sidB's state still holds the mux written before smart compact dropped screen: no key goes anywhere,
# the draft stays and nothing is submitted
mdraft 'hello'; printf 'mux=screen 77.sb 0\n' > "$SC_TMP_BASE/-x/sidB/smart-compact-state"
mnudge "$NOW"
ck nudge-stale-screen-mux-no-key "|hello||no" "$(k5 | tr '\n' '|')|$(cc_rows)|$(cat "$CC/submitted" 2>/dev/null)$(grep '^screen ' "$FAKE_LOG")|$(in_waiting "$NOW")" \
  "mux=screen … in sidB's state counts as no tmux: no key, the draft stays, nothing submitted, not waited for"
mdraft 'hello'; : > "$CC/dialog"; cc_draw
mnudge "$NOW"
ck nudge-draft-dialog "|started $NOW|yes|" "$(k5 | tr '\n' '|')|$(bd)|$(in_waiting "$NOW")|$(cat "$CC/violations" 2>/dev/null)" "a permission dialog is open above sidB's draft: no key at all this lap, no mark, sidB is still waited for"
mdraft; : > "$CC/dialog"; cc_draw
mnudge "$NOW"
ck nudge-dialog-empty-box "|started $NOW|yes|" "$(k5 | tr '\n' '|')|$(bd)|$(in_waiting "$NOW")|$(cat "$CC/violations" 2>/dev/null)" "a dialog took sidB's whole input area (empty box): no key this lap, no mark, still waited for"
# a message the user queued in sidB (#101): /compact (or Ctrl+S) would pile onto it, so no key this lap and no mark,
# and sidB is still waited for (its queued message starts a turn of its own)
mdraft; echo during-hook > "$CC/queued"; cc_draw
mnudge "$NOW"
ck nudge-queued-empty-box "|started $NOW|yes" "$(k5 | tr '\n' '|')|$(bd)|$(in_waiting "$NOW")" "sidB's box shows 'Press up to edit queued messages' under a Queued line: no key this lap, no mark, still waited for"
mdraft 'hello'; echo during-hook > "$CC/queued"; cc_draw
mnudge "$NOW"
ck nudge-queued-draft "|started $NOW|yes|hello" "$(k5 | tr '\n' '|')|$(bd)|$(in_waiting "$NOW")|$(cc_rows)" "a Queued line above sidB's draft: no Ctrl+S, no key this lap, no mark, the draft stays"
# tmux cannot send at all: neither Ctrl+S nor /compact went in, so nothing is recorded and the next lap tries again
nfresh; board "started $NOW"
printf '%s\n❯%shello\n%s\n' "$RULE" "$NB" "$RULE" > "$FAKE_SCREEN_DIR/%5"; echo "8 1 0" > "$FAKE_SCREEN_DIR/%5.cursor"
FAKE_FAIL_SEND_KEYS=1 nudge "$NOW"
ck nudge-draft-keys-fail "1|0|started $NOW|yes" "$(grep -c 'send-keys -t %5 C-s' "$FAKE_LOG")|$(sent %5)|$(bd)|$(in_waiting "$NOW")" "send-keys fails for sidB's pane: Ctrl+S was tried once, no /compact, no mark (not skipped), sidB is still waited for"
# the board says compacting by the time the lock is taken: the draft does not turn it into skipped
nfresh; board "started $NOW"
printf '%s\n❯%shello\n%s\n' "$RULE" "$NB" "$RULE" > "$FAKE_SCREEN_DIR/%5"; echo "8 1 0" > "$FAKE_SCREEN_DIR/%5.cursor"
FAKE_ON_CAPTURE="printf 'started %s\nsession sidB compacting %s\n' $NOW $((NOW - 10)) > '$BOARD'" nudge "$NOW"
ck nudge-draft-compacting-kept "0|session sidB compacting $((NOW - 10))" "$(keys5)|$(bsb)" "sidB turns compacting on the board after its draft was seen and before the lock is taken: the compacting mark stays, nothing is sent"
# a stash hint above sidB's box (#134, spec F): Ctrl+S would overwrite the user's own stash, so the draft is sent the way the
# forced flow sends it (__send_draft): Enter on the draft, whose UserPromptSubmit in sidB (the real entry hook behind the box
# model) holds and then blocks it, Ctrl+S for the stash the Enter brought back, /compact, Ctrl+S again, the release. The draft
# comes back into sidB's box exactly as it was, the user's stash stays stashed, /compact goes in once
HINT='  draft stashed · ctrl+s to restore'
export SMART_COMPACT_SEND_WAIT_SEC=10 SMART_COMPACT_NUDGE_SEND_WAIT_SEC=10
BDIR="$SC_TMP_BASE/-x/sidB"
# msend <rows...>: mdraft, the stash hint, the user's own stash, and the entry hook behind every prompt sidB submits;
# BPID is sidB's claude
msend() { mdraft "$@"; BPID=$LP; echo "$HINT" > "$CC/hint"; echo 'mine' > "$CC/stash"; cc_hook "$T/hooks/smart-compact.sh" "$T/projects/-x/sidB.jsonl" sidB; cc_draw; }
# nsend_done: waits (up to 30 s) for the nudge's sender, which runs on after the gate returned, to end
nsend_done() { local i p; for ((i = 0; i < 300; i++)); do { read -r p _ < "$BDIR/smart-compact-nudge-send"; } 2>/dev/null || return 0; kill -0 "$p" 2>/dev/null || return 0; sleep 0.1; done; echo "the sender never ended"; }
# sfiles: what of the send is left in sidB's directory (the draft file's mode, the mark files, the hook's backups)
sfiles() { local f n=0; [ -e "$BDIR/smart-compact-draft" ] && head -n1 "$BDIR/smart-compact-draft"; for f in "$BDIR"/smart-compact-send-* "$BDIR"/smart-compact-nudge-send; do [ -e "$f" ] && echo "${f##*/}"; done; for f in "$BDIR"/smart-compact-draft-sent.*.json; do [ -e "$f" ] && n=$((n + 1)); done; echo "backups=$n"; }
# hold_at_compact: the box model holds every capture while /compact sits in sidB's box until $T/go (up to 10 s), after
# marking $T/held
hold_at_compact() { rm -f "$T/go" "$T/held"; printf '%s\n' "head -n1 '$CC/rows' | grep -q '^/compact' || exit 0; : > '$T/held'; for i in \$(seq 100); do [ -e '$T/go' ] && break; sleep 0.1; done; exit 0" > "$CC/on-capture"; }
msend 'fix the bug'
mnudge "$NOW"; nsend_done; cc_settle
ck nudge-send-draft "<CR>|C-s|/compact|<CR>|C-s|session sidB sent <t>|yes|box=fix the bug|stash=mine|sent=|mode=send|backups=1" \
  "$(k5 | tr '\n' '|')$(bsbt)|$(in_waiting "$NOW")|box=$(cc_rows)|stash=$(cc_stash)|sent=$(cc_sent)|$(sfiles | paste -sd'|')" \
  "sidB's draft under a stash hint: Enter on the draft, Ctrl+S, /compact, Ctrl+S; sent and waited for; the draft is back in sidB's box as it was, the user's stash still stashed, the draft never passed the hook (blocked, a backup kept), only a mode=send draft file left (no mark, no sender)"
ck nudge-send-draft-submitted "fix the bug|<CR>|/compact $NTXT|<CR>" "$(paste -sd'|' "$CC/submitted")" "what went out of sidB's box: the draft (blocked) and then /compact with the nudge's text"
ck nudge-send-draft-stamped "round=" "$(sed -n '3p' "$BDIR/smart-compact-draft" 2>/dev/null | cut -c1-6)" "the mode=send draft file carries the round's stamp, so sidB's PostCompact knows a draft was moved aside this round"
msend '[Pasted text #1 +5 lines]'
mnudge "$NOW"; nsend_done; cc_settle
ck nudge-send-pasted "<CR>|C-s|/compact|<CR>|C-s|session sidB sent <t>|box=[Pasted text #1 +5 lines]|stash=mine" \
  "$(k5 | tr '\n' '|')$(bsbt)|box=$(cc_rows)|stash=$(cc_stash)" "a draft holding a paste placeholder is sent all the same (Claude Code puts it back with its text): /compact goes in, the placeholder is back"
# a draft taller than the box (the model shows 3 of its 8 rows): its hidden first row is read, then it is sent
NT=(); for i in $(seq 1 8); do NT+=("row $i"); done
msend "${NT[@]}"; echo 3 > "$CC/view"; cc_draw
mnudge "$NOW"; nsend_done; cc_settle
ck nudge-send-tall "session sidB sent <t>|$(printf '%s\n' "${NT[@]}")|mine|1|" "$(bsbt)|$(cc_rows)|$(cc_stash)|$(grep -cxF "/compact $NTXT" "$CC/submitted")|$(cat "$CC/violations" 2>/dev/null)" \
  "a draft taller than the box: sent, /compact goes in once, the 8 rows are back in sidB's box, the user's stash still stashed, the cursor never left the box"
# a draft that starts with / would run as a command: no key at all, no mark, still waited for
msend '/clear later'
mnudge "$NOW"; nsend_done
ck nudge-send-slash-draft "0|started $NOW|yes|/clear later" "$(k5 | grep -c '<CR>')|$(bd)|$(in_waiting "$NOW")|$(cc_rows)" "sidB's draft starts with /: no Enter, no claim, still waited for, the box as it was"
for d in "${HANDBACK_DRAFTS[@]}"; do
  msend "$d"
  mnudge "$NOW"; nsend_done
  ck "nudge-send-handback-draft [${d:0:14}]" "|started $NOW|yes|$d|mine|" "$(k5 | paste -sd'|')|$(bd)|$(in_waiting "$NOW")|$(cc_rows)|$(cc_stash)|$(cc_sent)" \
    "sidB's draft starts like a hand-back, which sidB's hook would let through: no key, no claim, still waited for, the box as it was"
done
msend " ${HANDBACK_DRAFTS[0]}"
mnudge "$NOW"; nsend_done; cc_settle
ck nudge-send-handback-draft-after-space "session sidB sent <t>| ${HANDBACK_DRAFTS[0]}|mine|" "$(bsbt)|$(cc_rows)|$(cc_stash)|$(cc_sent)" \
  "a space before the opening: sidB's hook blocks it, so it is sent like any draft and comes back"
# the user types in sidB right after the draft went out while the stash hint is still there (the stash did not come back,
# as while a turn runs): no Ctrl+S, which would stash the typing over the user's stash; the sender gives up after its own
# short wait (SMART_COMPACT_NUDGE_SEND_WAIT_SEC, here 4), the draft comes back after the typing, nothing else goes in, and the
# claim stays as a back-off: the next try waits for SMART_COMPACT_SENT_TTL_SEC instead of pressing Enter on the box every lap
msend 'fix the bug'; : > "$CC/busy"
printf '%s\n' "grep -q '<CR>' '$CC/submitted' 2>/dev/null && [ ! -e '$CC/typed' ] && { : > '$CC/typed'; echo 'x' > '$CC/rows'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
t0=$(date +%s)
SMART_COMPACT_NUDGE_SEND_WAIT_SEC=4 mnudge "$NOW"; nsend_done; cc_settle; t1=$(date +%s)
ck nudge-send-user-types "<CR>|session sidB sent <t>|yes|stash=mine|box=x|fix the bug|sent=|none|fast" "$(k5 | tr '\n' '|')$(bsbt)|$(in_waiting "$NOW")|stash=$(cc_stash)|box=$(cc_rows | paste -sd'|')|sent=$(cc_sent)|$([ -e "$BDIR/smart-compact-draft" ] && echo file || echo none)|$([ $((t1 - t0)) -lt 8 ] && echo fast || echo "$((t1 - t0)) s")" \
  "the user types under the stash hint after the draft's Enter: no Ctrl+S, no /compact; the draft comes back after the typing within the sender's short wait (not sidB's hook's 10 s), the user's stash is still stashed, no draft file; the claim stays (back-off), still waited for"
# /compact's Enter brings the stash back and Ctrl+S then does nothing: /compact went in, the stash is in the box with the
# draft below it, and sidB's restore log says so
msend 'fix the bug'
printf '%s\n' "grep -q '^/compact' '$CC/submitted' 2>/dev/null && : > '$CC/cs-noop'; exit 0" > "$CC/on-capture"
SMART_COMPACT_NUDGE_SEND_WAIT_SEC=5 mnudge "$NOW"; nsend_done; cc_settle
ck nudge-send-stash-left "session sidB sent <t>|box=mine|fix the bug|note=1" "$(bsbt)|box=$(cc_rows | paste -sd'|')|note=$(grep -c 'stashed draft came back into the input box' "$BDIR/smart-compact-restore.log" 2>/dev/null)" \
  "the stash /compact brought back cannot be stashed again: sent stays, the stash and the draft below it are in the box, a note in sidB's restore log"
# /compact is typed but its Enter fails (rc 3): what is left of /compact is cleared before the release, so the draft comes back
# into an empty box rather than after /compact; the claim stays
msend 'fix the bug'; : > "$T/crs"
printf '%s\n' "head -n1 '$CC/rows' | grep -q '^/compact' && [ ! -e '$T/crs-set' ] && { : > '$T/crs-set'; echo 1 > '$T/crs'; }; exit 0" > "$CC/on-capture"; rm -f "$T/crs-set"
FAKE_FAIL_CR="$T/crs" SMART_COMPACT_NUDGE_SEND_WAIT_SEC=5 mnudge "$NOW"; nsend_done; cc_settle
ck nudge-send-cr-fails "session sidB sent <t>|box=fix the bug|0|stash=mine" "$(bsbt)|box=$(cc_rows | paste -sd'|')|$(grep -c '^/compact' "$CC/submitted")|stash=$(cc_stash)" \
  "the Enter of /compact fails: /compact is cleared out of sidB's box, the draft comes back into the empty box, nothing of /compact was submitted, the claim stays, the user's stash still stashed"
# the gate that nudges ends (its session's Esc sends its hook TERM) while /compact sits in sidB's box: the send runs in a process
# of its own, in a process group of its own, so it still presses Enter and the draft comes back after /compact has run
# (the gate's group keeps a member after the gate returns, so the TERM reaches a live group)
msend 'fix the bug'; hold_at_compact; rm -f "$T/gate-returned"
set -m; { NUDGE_NOWAIT=1 mnudge "$NOW"; : > "$T/gate-returned"; sleep 30; } & G=$!; set +m
until_ok 10 "[ -e '$T/held' ]"
gone=$([ -e "$T/gate-returned" ] && echo returned || echo running)
grp=$(kill -0 -- "-$G" 2>/dev/null && echo live || echo empty)
kill -TERM -- "-$G" 2>/dev/null; : > "$T/go"
nsend_done; cc_settle
ck nudge-send-gate-killed "returned|live|session sidB sent <t>|box=fix the bug|1|stash=mine" "$gone|$grp|$(bsbt)|box=$(cc_rows | paste -sd'|')|$(grep -cxF "/compact $NTXT" "$CC/submitted")|stash=$(cc_stash)" \
  "the gate has returned while /compact waits in sidB's box, and a TERM to its still live process group does not stop the send: /compact goes out once, the draft is back in the box, the user's stash still stashed"
# the sender itself gets a TERM while /compact waits in sidB's box: /compact is cleared out of the box, the release lets sidB's
# hook block the draft, which comes back into the empty box; the sender's pid file is gone, and the taken mark and release
# are the hook's to remove; the claim stays
msend 'fix the bug'; hold_at_compact
NUDGE_NOWAIT=1 mnudge "$NOW"; until_ok 10 "[ -e '$T/held' ]"
{ read -r sp _ < "$BDIR/smart-compact-nudge-send"; } 2>/dev/null
kill -TERM "$sp" 2>/dev/null; : > "$T/go"
until_ok 10 "! kill -0 '$sp' 2>/dev/null"; cc_settle
ck nudge-send-sender-killed "session sidB sent <t>|box=fix the bug|0|stash=mine|mode=send|backups=1" "$(bsbt)|box=$(cc_rows | paste -sd'|')|$(grep -c '^/compact' "$CC/submitted")|stash=$(cc_stash)|$(sfiles | paste -sd'|')" \
  "a TERM to the sender while /compact is in sidB's box: /compact cleared and never submitted, the draft back in the box, the user's stash still stashed, the claim stays; left: only the mode=send draft file and the hook's backup (no pid file, mark, taken mark or release)"
# a pid file without a start time (the sender ended before the spawner read it): not a send under way, even while that pid
# runs as another process
nsending() { icx "__round_nudge_sending '$1' && echo sending || echo idle"; }
nfresh; mkdir -p "$BDIR"; sleep 30 & sp=$!
echo "$sp" > "$BDIR/smart-compact-nudge-send"; a=$(nsending "$BDIR")
echo "$sp $(icx "__proc_start $sp")" > "$BDIR/smart-compact-nudge-send"; b=$(nsending "$BDIR")
kill "$sp" 2>/dev/null; wait "$sp" 2>/dev/null; rm -f "$BDIR/smart-compact-nudge-send"
ck nudge-send-pid-no-start "idle|sending" "$a|$b" "a pid file holding a live pid and no start time does not count as a sender (a reused pid would block sidB's nudges); with the start time it does"
# a second gate's lap while the first send is still under way and its claim has run out (now + 121): sidB is skipped, nothing is
# typed into its box a second time, and the first send's files are left alone
msend 'fix the bug'; hold_at_compact
NUDGE_NOWAIT=1 mnudge "$NOW"; until_ok 10 "[ -e '$T/held' ]"
NUDGE_NOWAIT=1 mnudge "$((NOW + 121))"
w="$(grep -cxF "tmux -S /s send-keys -l -t %5 /compact $NTXT" "$FAKE_LOG")|$(grep -c "send-keys -l -t %5 $CR\$" "$FAKE_LOG")|$([ -e "$BDIR/smart-compact-send-taken" ] && echo taken || echo none)"
: > "$T/go"; nsend_done; cc_settle
ck nudge-send-under-way-skipped "1|1|taken|box=fix the bug|1" "$w|box=$(cc_rows | paste -sd'|')|$(grep -cxF "/compact $NTXT" "$CC/submitted")" \
  "a lap 121 s later finds the first send still holding sidB's mark: no second /compact, no second Enter, the taken mark still there; once the first send goes on, /compact goes out once and the draft is back"
# sidB's claude ends while its draft is held: the sender gives up at once rather than after its wait, and takes its mark, taken
# mark and release away, so a resumed session's first prompt is not taken for the draft
msend 'fix the bug'; : > "$CC/busy"
printf '%s\n' "grep -q '<CR>' '$CC/submitted' 2>/dev/null && kill $BPID 2>/dev/null; exit 0" > "$CC/on-capture"
t0=$(date +%s)
mnudge "$NOW"; nsend_done; t1=$(date +%s); cc_settle
ck nudge-send-target-gone "0|fast|backups=1" "$(grep -cxF "tmux -S /s send-keys -l -t %5 /compact $NTXT" "$FAKE_LOG")|$([ $((t1 - t0)) -lt 6 ] && echo fast || echo "$((t1 - t0)) s")|$(sfiles | grep -v '^mode=' | paste -sd'|')" \
  "sidB's claude is gone after the draft's Enter: no /compact, the sender ends within a few seconds (its wait is 10), and no mark, taken mark, release or sender file is left in sidB's directory"
# tmux's copy mode in sidB's pane (#149): the lap that finds it skips sidB, with no key and nothing on the board, and the
# idle timer goes into sidB's own directory
export SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=3
BCOPY="$BDIR/smart-compact-copy-mode"
# gnudge <gate> <now>: mnudge from that gate's session; until <EPOCHREALTIME>: sleeps until then
gnudge() { FAKE_ON_SEND="$CC_ON_SEND" FAKE_ON_CAPTURE="$CC_ON_CAPTURE" SMART_COMPACT_SELF="$1" icx "__round_nudge $2" 2>"$T/err"; [ "${NUDGE_NOWAIT:-0}" = 1 ] || nsend_all; }
until_t() { sleep "$(awk -v a="$1" -v b="$EPOCHREALTIME" 'BEGIN { d = a - b; if (d < 0) d = 0; printf "%.2f", d }')"; }
at() { awk -v a="$1" -v s="$2" 'BEGIN { printf "%.6f", a + s }'; }
mdraft; echo 'copy-mode|0|4|26|0||||' > "$CC/copy-mode"; cc_draw
t0=$EPOCHREALTIME; gnudge sidA "$NOW"
ck nudge-copy-mode-skips "|started $NOW|yes|in copy mode|timer" "$(k5 | tr '\n' '|')|$(bd)|$(in_waiting "$NOW")|$([ -e "$CC/copy-mode" ] && echo in copy mode)|$([ -e "$BCOPY" ] && echo timer)" \
  "sidB's pane is in copy mode: no key at all (no cancel, no /compact), nothing on the board, sidB still waited for, still in copy mode, the timer in sidB's directory"
# another gate (sidC) looks next and goes on with the same timer: within the idle time (3 s) from sidA's look it skips too,
# and once 3 s have passed since sidA's look, its own look leaves copy mode (a timer of its own would have started at
# its first look, under 3 s before). (sidC is not a session of its own, so this nudge also picks sidA, whose pane has no
# box: only sidB's keys and line are compared)
gnudge sidC "$NOW"; t1=$EPOCHREALTIME
w="$(k5 | tr '\n' '|')|$(bsb)|$([ -e "$CC/copy-mode" ] && echo in copy mode)"
ck nudge-copy-mode-other-gate "||in copy mode|early" "$w|$(awk -v a="$t0" -v b="$t1" 'BEGIN { print (b - a < 2) ? "early" : "late " b - a }')" \
  "sidC looks within the idle time after sidA's look: no key to sidB, no line for sidB on the board, still in copy mode"
until_t "$(at "$t0" 3.4)"; gnudge sidC "$NOW"
ck nudge-copy-mode-idle-sends "-X cancel|/compact|<CR>|session sidB sent $NOW|out|no timer" "$(k5 | tr '\n' '|')$(bsb)|$([ -e "$CC/copy-mode" ] && echo in || echo out)|$([ -e "$BCOPY" ] && echo timer || echo no timer)" \
  "3.4 s after sidA's first look, sidC's look finds the user idle for the idle time: one -X cancel, then /compact and its CR, sent; the timer is gone"
# the user moves the copy mode cursor between two laps: the idle time counts again from that change
mdraft; echo 'copy-mode|0|4|26|0||||' > "$CC/copy-mode"; cc_draw
t0=$EPOCHREALTIME; gnudge sidA "$NOW"
until_t "$(at "$t0" 2)"; echo 'copy-mode|0|4|25|0||||' > "$CC/copy-mode"; cc_draw; gnudge sidA "$NOW"
until_t "$(at "$t0" 4)"; gnudge sidA "$NOW"
w="$(k5 | tr '\n' '|')|$(bd)|$([ -e "$CC/copy-mode" ] && echo in copy mode)"
until_t "$(at "$t0" 5.6)"; gnudge sidA "$NOW"
ck nudge-copy-mode-restarts "|started $NOW|in copy mode -X cancel|/compact|<CR>|session sidB sent $NOW" "$w $(k5 | tr '\n' '|')$(bsb)" \
  "the cursor moves 2 s after the first look: 4 s after it (2 s after the move) still no key and nothing on the board; 5.6 s after it (3.6 s after the move) one -X cancel, /compact, sent"
# the user leaves copy mode themselves: the next lap sends at once, with no cancel, and the timer is gone
mdraft; echo 'copy-mode|0|4|26|0||||' > "$CC/copy-mode"; cc_draw
gnudge sidA "$NOW"; rm -f "$CC/copy-mode"; cc_draw; gnudge sidA "$NOW"
ck nudge-copy-mode-user-left "/compact|<CR>|session sidB sent $NOW|no timer" "$(k5 | tr '\n' '|')$(bsb)|$([ -e "$BCOPY" ] && echo timer || echo no timer)" \
  "the user left copy mode after a skipped lap: the next lap types /compact and its CR with no -X cancel, sent; the timer is gone"
# (#149 fix 1) the user goes into copy mode right after the nudge's Ctrl+S (no stash hint), and keeps working in it: the
# stash and /compact are sent by a detached sender, as a draft's send is, so the gate returns at once, and a second gate's
# lap after the claim ran out (SMART_COMPACT_SENT_TTL_SEC) finds the sender still running and sends nothing; once the user
# leaves copy mode the sender types /compact, once
export SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60
# cm_after_cs: the pane goes into copy mode at the first capture after the draft went into the stash
cm_after_cs() { rm -f "$T/cm-set"; printf '%s\n' "grep -q . '$CC/stash' 2>/dev/null && [ ! -e '$T/cm-set' ] && { : > '$T/cm-set'; echo 'copy-mode|0|4|26|0||||' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"; }
mdraft 'hello'; cm_after_cs
t0=$EPOCHREALTIME; SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=20 NUDGE_NOWAIT=1 gnudge sidA "$NOW"; t1=$EPOCHREALTIME
until_ok 10 "[ -e '$T/cm-set' ]"; sleep 1
sp=''; { read -r sp _ < "$BDIR/smart-compact-nudge-send"; } 2>/dev/null
ck nudge-stash-copy-mode-gate-returns "fast|C-s||session sidB sent <t>|sending" \
  "$(awk -v a="$t0" -v b="$t1" 'BEGIN { print (b - a < 3) ? "fast" : "took " b - a " s" }')|$(k5 | tr '\n' '|')|$(bsbt)|$([ -n "$sp" ] && kill -0 "$sp" 2>/dev/null && echo sending)" \
  "the pane goes into copy mode right after the nudge's Ctrl+S: the gate returns within 3 s, the claim is on the board, and a sender of sidB's is still running (waiting for copy mode)"
b1="$(bsb)" n0="$(k5 | wc -l)"
# (that gate's idle time is 0, so its look would leave copy mode at once and type /compact into the emptied box: only the
# sender's pid file keeps it off sidB)
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=0 SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=20 NUDGE_NOWAIT=1 gnudge sidC "$((NOW + 130))"
ck nudge-stash-copy-mode-second-gate "0|same claim|in copy mode" "$(( $(k5 | wc -l) - n0 ))|$([ "$(bsb)" = "$b1" ] && echo same claim || echo "$(bsb)")|$([ -e "$CC/copy-mode" ] && echo in copy mode)" \
  "another gate's lap 130 s later (the claim ran out), whose idle time is 0, finds sidB's sender still running: no key to sidB (not even a cancel), the board line as it was, still in copy mode"
rm -f "$CC/copy-mode"; cc_draw; nsend_all; cc_settle
ck nudge-stash-copy-mode-left "1|hello|session sidB sent <t>" "$(grep -cxF "/compact $NTXT" "$CC/submitted")|$(cc_stash)|$(bsbt)" \
  "the user leaves copy mode: the sender types /compact once, the draft stays in the stash, sent stays"
# copy mode outlasts SMART_COMPACT_SEND_COPY_MODE_MAX_SEC after the Ctrl+S: the sender gives up without typing /compact, but the
# claim and the draft file stay (the draft is in the stash), and sidB's restore log says so
mdraft 'hello'; cm_after_cs
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=2 gnudge sidA "$NOW"
ck nudge-stash-copy-mode-gave-up "C-s||session sidB sent <t>|mode=stash|note=1|hello|in copy mode" \
  "$(k5 | tr '\n' '|')|$(bsbt)|$(head -n1 "$BDIR/smart-compact-draft" 2>/dev/null)|note=$(grep -c 'copy mode' "$BDIR/smart-compact-restore.log" 2>/dev/null)|$(cc_stash)|$([ -e "$CC/copy-mode" ] && echo in copy mode)" \
  "copy mode outlasts the cap after the Ctrl+S: no /compact, the claim stays, the draft file (mode=stash) stays, a note in sidB's restore log, the draft still in the stash"
rm -f "$CC/copy-mode" "$CC/on-capture"
# (#149 fix 2) the round ends (its board deleted) while the sender waits for copy mode after the Ctrl+S: once the user leaves,
# no /compact, which would only cost a compact now that no switch is wanted; the box read empty just before, so one more
# Ctrl+S puts the draft back where it was, and the draft file goes
mdraft 'hello'; cm_after_cs
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=20 NUDGE_NOWAIT=1 gnudge sidA "$NOW"
until_ok 10 "[ -e '$T/cm-set' ]"; sleep 0.5
board_clear; rm -f "$CC/copy-mode"; cc_draw; nsend_all; cc_settle
ck nudge-stash-round-over "C-s|C-s||box=hello|stash=|none" "$(k5 | tr '\n' '|')|box=$(cc_rows)|stash=$(cc_stash)|$([ -e "$BDIR/smart-compact-draft" ] && echo file || echo none)" \
  "the round ends while copy mode holds the sender after its Ctrl+S: after the user leaves, no /compact, a second Ctrl+S pops the draft back into the box, the stash is empty, no draft file"
# (#149 fix 3) the Ctrl+S that should bring the draft back does nothing (a key eaten, say): the box is not seen to hold the
# draft, so the draft is taken to be still in the stash: its rows are kept in a copy named in sidB's restore log, and the
# draft file stays for a later compact's follower
# kept_copy: the text of the copy sidB's restore log names
kept_copy() { local f; f="$(sed -n 's/.*its rows are kept in \(\/[^ ]*\)$/\1/p' "$BDIR/smart-compact-restore.log" 2>/dev/null | tail -n1)"; [ -n "$f" ] && cat "$f" 2>/dev/null; }
mdraft 'hello'; cm_after_cs
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=20 NUDGE_NOWAIT=1 gnudge sidA "$NOW"
until_ok 10 "[ -e '$T/cm-set' ]"; sleep 0.5
board_clear; : > "$CC/cs-noop"; rm -f "$CC/copy-mode"; cc_draw; nsend_all; cc_settle
ck nudge-stash-round-over-not-back "C-s|C-s||stash=hello|copy=hello|mode=stash" "$(k5 | tr '\n' '|')|stash=$(cc_stash)|copy=$(kept_copy)|$(head -n1 "$BDIR/smart-compact-draft" 2>/dev/null)" \
  "the round ends and the Ctrl+S meant to bring the draft back does nothing: the draft (still in the stash) is kept in a copy named in sidB's restore log, and its draft file stays"
# the box reads as a placeholder (grey text, or the user's text with the cursor at its start): no Ctrl+S, which would stash
# that text over the draft; the copy and the note as above
mdraft 'hello'; cm_after_cs
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=20 NUDGE_NOWAIT=1 gnudge sidA "$NOW"
until_ok 10 "[ -e '$T/cm-set' ]"; sleep 0.5
board_clear; echo 'try this' > "$CC/placeholder"; rm -f "$CC/copy-mode"; cc_draw; nsend_all; cc_settle
ck nudge-stash-round-over-placeholder "C-s||stash=hello|copy=hello|mode=stash" "$(k5 | tr '\n' '|')|stash=$(cc_stash)|copy=$(kept_copy)|$(head -n1 "$BDIR/smart-compact-draft" 2>/dev/null)" \
  "the round ends and the box reads as a placeholder: no second Ctrl+S, the draft stays in the stash, kept in a copy named in sidB's restore log, its draft file stays"
rm -f "$CC/placeholder" "$CC/cs-noop"
# (#149 fix 5) the Ctrl+S meant to bring the draft back is eaten and the user types text that differs from the draft only in
# its spaces: that is not the draft back (compared row by row, not with the spaces removed), so the copy, the note and the
# draft file are kept
mdraft 'a b'; rm -f "$T/cm-set" "$T/typed2"
printf '%s\n' "grep -q . '$CC/stash' 2>/dev/null && [ ! -e '$T/cm-set' ] && { : > '$T/cm-set'; echo 'copy-mode|0|4|26|0||||' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; [ \$(grep -c 'send-keys -t %5 C-s' '$FAKE_LOG') -ge 2 ] && [ ! -e '$T/typed2' ] && { : > '$T/typed2'; echo ab > '$CC/rows'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=20 NUDGE_NOWAIT=1 gnudge sidA "$NOW"
until_ok 10 "[ -e '$T/cm-set' ]"; sleep 0.5
board_clear; : > "$CC/cs-noop"; rm -f "$CC/copy-mode"; cc_draw; nsend_all; cc_settle
ck nudge-stash-round-over-spaces "C-s|C-s||box=ab|stash=a b|copy=a b|mode=stash" "$(k5 | tr '\n' '|')|box=$(cc_rows)|stash=$(cc_stash)|copy=$(kept_copy)|$(head -n1 "$BDIR/smart-compact-draft" 2>/dev/null)" \
  "the round ends, the Ctrl+S meant to bring 'a b' back is eaten and the user types 'ab': not taken for the draft, which is kept in a copy named in sidB's restore log, its draft file stays"
rm -f "$CC/cs-noop" "$CC/on-capture"
# (#149 fix 6) a draft holding an image placeholder: its rows are only the label, so a box showing them again proves nothing
# about the image; the Ctrl+S goes out, but the draft does not count as back, no copy is kept (it would be only the label)
mdraft '[Image #1] look at this'; cm_after_cs
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=20 NUDGE_NOWAIT=1 gnudge sidA "$NOW"
until_ok 10 "[ -e '$T/cm-set' ]"; sleep 0.5
board_clear; rm -f "$CC/copy-mode"; cc_draw; nsend_all; cc_settle
ck nudge-stash-round-over-image "C-s|C-s||box=[Image #1] look at this|copy=|mode=stash|note=1" \
  "$(k5 | tr '\n' '|')|box=$(cc_rows)|copy=$(kept_copy)|$(head -n1 "$BDIR/smart-compact-draft" 2>/dev/null)|note=$(grep -c 'a Ctrl+S was pressed to bring it back.*holds a placeholder' "$BDIR/smart-compact-restore.log" 2>/dev/null)" \
  "the round ends with a draft holding an image placeholder: one more Ctrl+S, but it does not count as back: the draft file stays, no copy, and sidB's restore log says a Ctrl+S was tried and the draft holds a placeholder"
# a draft not read whole (a paste placeholder): the Ctrl+S on the empty box still goes out (nothing in an empty box can be
# stashed over), but the box cannot be compared with it, so it does not count as back: the draft file stays and the note
# says a Ctrl+S was tried
mdraft '[Pasted text #1 +5 lines]'; cm_after_cs
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=20 NUDGE_NOWAIT=1 gnudge sidA "$NOW"
until_ok 10 "[ -e '$T/cm-set' ]"; sleep 0.5
board_clear; rm -f "$CC/copy-mode"; cc_draw; nsend_all; cc_settle
ck nudge-stash-round-over-unread "C-s|C-s||box=[Pasted text #1 +5 lines]|stash=|mode=stash|note=1" \
  "$(k5 | tr '\n' '|')|box=$(cc_rows)|stash=$(cc_stash)|$(head -n1 "$BDIR/smart-compact-draft" 2>/dev/null)|note=$(grep -c 'a Ctrl+S was pressed to bring it back.*holds a placeholder' "$BDIR/smart-compact-restore.log" 2>/dev/null)" \
  "the round ends with a draft not read whole in the stash: one more Ctrl+S on the empty box brings it back, but it is not compared, so the draft file stays and sidB's restore log says a Ctrl+S was tried"
# the same while a draft's send (stash hint) waits for copy mode after the draft's Enter: /compact is not typed, the draft
# comes back into the box and the user's stash stays stashed
msend 'fix the bug'; rm -f "$T/cm-set"
printf '%s\n' "grep -q '<CR>' '$CC/submitted' 2>/dev/null && [ ! -e '$T/cm-set' ] && { : > '$T/cm-set'; echo 'copy-mode|0|4|26|0||||' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=20 NUDGE_NOWAIT=1 gnudge sidA "$NOW"
until_ok 10 "[ -e '$T/cm-set' ]"; sleep 0.5
board_clear; rm -f "$CC/copy-mode"; cc_draw; nsend_all; cc_settle
ck nudge-send-round-over "0|box=fix the bug|stash=mine" "$(grep -c '^/compact' "$CC/submitted")|box=$(cc_rows | paste -sd'|')|stash=$(cc_stash)" \
  "the round ends while copy mode holds a draft's send after the draft's Enter: after the user leaves, no /compact is submitted, the draft is back in the box, the user's stash still stashed"
rm -f "$CC/copy-mode" "$CC/on-capture"
# (#149 fix 3) the round ends after /compact was typed and before its Enter, while copy mode holds the send: once the user
# leaves, no Enter; /compact is cleared, the draft comes back into the box and the user's stash stays stashed
msend 'fix the bug'; rm -f "$T/cm-set"
printf '%s\n' "head -n1 '$CC/rows' | grep -q '^/compact' && [ ! -e '$T/cm-set' ] && { : > '$T/cm-set'; echo 'copy-mode|0|4|26|0||||' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=20 NUDGE_NOWAIT=1 gnudge sidA "$NOW"
until_ok 10 "[ -e '$T/cm-set' ]"; sleep 0.5
board_clear; rm -f "$CC/copy-mode"; cc_draw; nsend_all; cc_settle
ck nudge-send-round-over-typed "0|box=fix the bug|stash=mine" "$(grep -c '^/compact' "$CC/submitted")|box=$(cc_rows | paste -sd'|')|stash=$(cc_stash)" \
  "the round ends while copy mode holds a draft's send between /compact typed and its Enter: after the user leaves, no /compact is submitted, it is cleared, the draft is back in the box, the user's stash still stashed"
rm -f "$CC/copy-mode" "$CC/on-capture"
unset SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC

# /compact goes in but its CR does not (#100 review): no second Ctrl+S (it would stash /compact over the draft), the claim
# and the draft file stay, so a later lap sends only the CR to the half-sent nudge and the draft can still be compared
BDRAFT="$SC_TMP_BASE/-x/sidB/smart-compact-draft"
mdraft 'hello'; echo 2 > "$T/crs"
FAKE_FAIL_CR="$T/crs" mnudge "$NOW"
ck nudge-draft-cr-fails "C-s|/compact|<CR>|<CR>|1|session sidB sent <t>|hello|mode=stash" "$(k5 | tr '\n' '|')$(grep -c 'send-keys -t %5 C-s' "$FAKE_LOG")|$(bsbt)|$(cc_stash)|$(head -n1 "$BDRAFT" 2>/dev/null)" "the CR fails twice (the first try and the one after the box is seen to hold exactly the nudge): one Ctrl+S only, sent stays, the draft stays in the stash and its file in sidB's directory"
mdraft 'hello'; echo 1 > "$T/crs"
FAKE_FAIL_CR="$T/crs" mnudge "$NOW"
ck nudge-draft-cr-retried "1|1|session sidB sent <t>|hello|" "$(grep -c 'send-keys -t %5 C-s' "$FAKE_LOG")|$(sent %5)|$(bsbt)|$(cc_stash)|$(cc_rows)" "the first CR fails, the box holds exactly the nudge, the second CR goes through: one Ctrl+S, one /compact, sent, the box submitted"

# the claim is given back only while the board still holds it (#100 review): a board another round put in its place,
# or a compacting that sidB's own PreCompact wrote meanwhile, is left as it is
for kind in replaced replaced-same-line compacting; do
  nfresh; board "started $NOW" "gen g1"; cc_reset 'hello'; : > "$CC/cs-noop"
  case "$kind" in
    replaced) nb="started $NOW\ngen g2\n" ;;
    replaced-same-line) nb="started $NOW\ngen g2\nsession sidB sent $NOW\n" ;;
    compacting) nb="started $NOW\ngen g1\nsession sidB compacting $((NOW - 1))\n" ;;
  esac
  FAKE_ON_SEND="$CC_ON_SEND; case \" \$* \" in *' C-s '*) printf '$nb' > '$BOARD' ;; esac" FAKE_ON_CAPTURE="$CC_ON_CAPTURE" nudge "$NOW"
  ck "nudge-unclaim-$kind" "$(printf "$nb")" "$(cat "$BOARD")" "Ctrl+S does not empty the box, and at that moment the board becomes '$kind': the claim is not turned into skipped and the board is kept as it is"
done

# a nudge whose text went in but whose CR did not (__mux_send types the two in two calls): on tmux the box then
# holds exactly the nudge, and only the CR is sent; any other draft is left alone
half_sent() { printf '%s\n❯%s%s\n%s\n' "$RULE" "$NB" "$1" "$RULE" > "$FAKE_SCREEN_DIR/%5"; echo "8 1 0" > "$FAKE_SCREEN_DIR/%5.cursor"; }
nfresh; board "started $NOW"; half_sent "/compact $NTXT"
nudge "$NOW"
ck nudge-half-sent-resubmitted "0|1|1|session sidB sent $NOW" "$(sent %5)|$(crs)|$(keys5)|$(bsb)" "sidB's box holds exactly the nudge (its CR was lost): one CR and nothing else goes to %5, no second /compact text, and sent is on the board"
mdraft "/compact $NTXT but with something else after it"
mnudge "$NOW"
ck nudge-other-draft-stashed "C-s|/compact|<CR>|session sidB sent <t>" "$(k5 | tr '\n' '|')$(bsbt)" "a different draft in sidB's box (it only starts like the nudge): no lone CR, it is stashed like any other draft and the nudge goes in"
for own in '/compact' '/compact 保留測試結果' '/compact 這次 compact 是因為這台機器要切換帳號'; do
  mdraft "$own"
  mnudge "$NOW"
  ck "nudge-own-compact-stashed-${own#/compact}" "C-s|/compact|<CR>|session sidB sent <t>|/compact $NTXT|<CR>|$own" "$(k5 | tr '\n' '|')$(bsbt)|$(paste -sd'|' "$CC/submitted")|$(cc_stash)" \
    "sidB's box holds the user's own '$own': stashed, never submitted, only the nudge's /compact goes out"
  msend "$own"
  mnudge "$NOW"; nsend_done
  ck "nudge-own-compact-stash-taken-${own#/compact}" "|started $NOW|yes|$own|" "$(k5 | tr '\n' '|')|$(bd)|$(in_waiting "$NOW")|$(cc_rows)|$(cat "$CC/submitted" 2>/dev/null)" \
    "the user's own '$own' under a stash hint: no key at all, no mark, the box as it was"
done
nfresh; board "started $NOW" "session sidB sent $((NOW - 30))"; half_sent "/compact $NTXT"
nudge "$NOW"
ck nudge-half-sent-fresh "0|session sidB sent $((NOW - 30))" "$(keys5)|$(bsb)" "the half-sent nudge is there but sent is 30 s old: no CR yet"
nfresh; board "started $NOW"; half_sent "/compact $NTXT"
FAKE_FAIL_SEND_KEYS=1 nudge "$NOW"
ck nudge-half-sent-cr-fails "0|started $NOW" "$(sent %5)|$(bd)" "the CR fails as well: sent is not recorded, the next lap tries again"

nfresh; board "started $NOW"
printf '%s\n❯%sTry something\n%s\n' "$RULE" "$NB" "$RULE" > "$FAKE_SCREEN_DIR/%5"
nudge "$NOW"
ck nudge-placeholder "1" "$(sent %5)" "a suggested placeholder in the box is not a draft: it is sent"
nfresh; board "started $NOW"
echo "no input box on this screen" > "$FAKE_SCREEN_DIR/%5"
nudge "$NOW"
ck nudge-unsure-kept "0|started $NOW|yes" "$(keys5)|$(bd)|$(in_waiting "$NOW")" "no input box to be seen (unsure): no key, no mark, and sidB is still waited for (the next lap looks again)"

nfresh; board "started $NOW" "session sidB sent $((NOW - 30))"
nudge "$NOW"
ck nudge-sent-fresh "0|session sidB sent $((NOW - 30))|yes" "$(sent %5)|$(bsb)|$(in_waiting "$NOW")" "sent 30 s ago: not sent again, the stamp stays, and sidB is still waited for"
nfresh; board "started $NOW" "session sidB sent $((NOW - 119))"
nudge "$NOW"
ck nudge-sent-edge-fresh "0" "$(sent %5)" "sent 119 s ago (the limit is 120): not sent again"
nfresh; board "started $NOW" "session sidB sent $((NOW - 130))"
nudge "$NOW"
ck nudge-sent-expired "1|session sidB sent $NOW" "$(sent %5)|$(bsb)" "sent 130 s ago and still not compacting: sent once more, the stamp is now"
nfresh; board "started $NOW" "session sidB sent $((NOW - 120))"
nudge "$NOW"
ck nudge-sent-edge-expired "1" "$(sent %5)" "sent exactly 120 s ago: sent again"

for st in compacting compacted exempt skipped; do
  nfresh; board "started $NOW" "session sidB $st $((NOW - 10))"
  nudge "$NOW"
  ck "nudge-board-$st" "0|session sidB $st $((NOW - 10))" "$(sent %5)|$(bsb)" "the board has sidB as $st: nothing is sent and the line is kept"
done

# a compacting mark older than SMART_COMPACT_COMPACT_TTL_SEC has failed (the roll call stops waiting for it by the
# mark alone): an idle hot session with one is typed into again, one with a fresh mark is not
nfresh; board "started $NOW" "session sidB compacting $((NOW - 901))"
nudge "$NOW"
ck nudge-compacting-expired "1|session sidB sent $NOW" "$(sent %5)|$(bsb)" "compacting 901 s ago and the session is idle and hot (standby): its compact never finished, so /compact is typed again and the board has sent now"
nfresh; board "started $NOW" "session sidB compacting $((NOW - 899))"
nudge "$NOW"
ck nudge-compacting-edge-fresh "0|session sidB compacting $((NOW - 899))" "$(sent %5)|$(bsb)" "compacting 899 s ago (the limit is 900): nothing is sent, the mark stays"
nfresh; board "started $NOW" "session sidB compacting $((NOW - 900))"
nudge "$NOW"
ck nudge-compacting-edge-expired "1" "$(sent %5)" "compacting exactly 900 s ago: sent again"

# the session's own compact is already lined up or going: a second /compact would compact twice. The phase is
# the one the statusline shows (an expired one reads as standby), and a stopped one that has not expired is about to
# type its own /compact from idle_prompt
for ph in queued to-compact stopping compacting waiting continuing; do
  nfresh; board "started $NOW"; bstate sidB "phase=$ph" "kind=forced" "phase_at=$NOW" "pc_pid=$$"
  nudge "$NOW"
  ck "nudge-phase-$ph" "0|started $NOW" "$(sent %5)|$(bd)" "sidB's own phase is $ph: nothing is sent"
done
for ph in armed standby; do
  nfresh; board "started $NOW"; bstate sidB "phase=$ph" "kind=planned" "phase_at=$NOW"
  nudge "$NOW"
  ck "nudge-phase-$ph" "1|session sidB sent $NOW" "$(sent %5)|$(bsb)" "sidB's own phase is $ph: sent (the planned flow's PreCompact takes over)"
done
nfresh; board "started $NOW"; bstate sidB "phase=stopped" "kind=planned" "phase_at=$NOW"
nudge "$NOW"
ck nudge-phase-stopped-young "0|started $NOW" "$(sent %5)|$(bd)" "sidB is stopped and young: its own idle_prompt is about to type /compact and 繼續, so nothing is sent"
nfresh; board "started $NOW"; bstate sidB "phase=stopped" "kind=planned" "phase_at=$((NOW - 81))"
nudge "$NOW"
ck nudge-phase-stopped-old "1|session sidB sent $NOW" "$(sent %5)|$(bsb)" "sidB has been stopped for 81 s (the limit is 80): it reads as standby, sent"
# paused: the user said not to compact yet, and paused never expires: no /compact, however old,
# but the roll call still waits for it (it is alive, hot and big; a switch would make it re-read all)
for age in 0 864000; do
  nfresh; board "started $NOW"; bstate sidB "phase=paused" "kind=planned" "phase_at=$((NOW - age))"
  nudge "$NOW"
  ck "nudge-phase-paused-$age" "0|started $NOW|yes" "$(sent %5)|$(bd)|$(in_waiting "$NOW")" "sidB has been paused for $age s: nothing is sent, the round still waits for it"
done
nfresh; board "started $NOW"; bstate sidB "phase=stopping" "kind=forced" "phase_at=$((NOW - 121))"
nudge "$NOW"
ck nudge-phase-stopping-expired "1|session sidB sent $NOW" "$(sent %5)|$(bsb)" "sidB has been stopping for 121 s (the limit is 120) and an idle session runs no hook to expire it: it reads as standby, sent"
nfresh; board "started $NOW"; bstate sidB "phase=paused" "kind=planned" "phase_at=$((NOW - 7200))"
nudge "$NOW"
ck nudge-phase-paused "0|started $NOW" "$(sent %5)|$(bd)" "sidB is paused (two hours ago: paused has no timeout): the user said not to compact, nothing is sent"
# /smart-compact-skip (#98): for the window it was given in, the roll call does not list the session and no /compact
# goes to it, whoever waits; the window is told from the account the statusline reads and its usage hint
SK_R5=$((NOW + 9000)) SK_R7=$((NOW + 90000))
printf '{"oauthAccount":{"emailAddress":"a@x.com","organizationUuid":"org1"}}\n' > "$CLAUDE_CONFIG_DIR/.claude.json"
printf '50 %s 20 %s\n' $SK_R5 $SK_R7 > "$HWAP_HINT_DIR/usage-a@x.com-org1"
# rows: <name> <skip fields> <want sent> <want waited for>
while read -r name fields want_sent want_wait; do
  nfresh; board "started $NOW"
  # shellcheck disable=SC2086  # the fields, split on purpose
  bstate sidB phase=standby ${fields//|/ }
  nudge "$NOW"
  ck "nudge-$name" "$want_sent|$want_wait" "$(sent %5)|$(in_waiting "$NOW")" "sidB idle and hot, ${fields//|/ }: $want_sent /compact sent, waited for: $want_wait"
done <<ROWS
skip-this-window skip=1|skip_key=a@x.com-org1|skip_win=5h|skip_resets=$SK_R5 0 no
skip-this-7d-window skip=1|skip_key=a@x.com-org1|skip_win=7d|skip_resets=$SK_R7 0 no
skip-no-window skip=1 0 no
skip-old-window skip=1|skip_key=a@x.com-org1|skip_win=5h|skip_resets=$((SK_R5 - 18000)) 1 yes
skip-other-account skip=1|skip_key=b@x.com-org1|skip_win=5h|skip_resets=$SK_R5 1 yes
skip-flag-off skip=0|skip_key=a@x.com-org1|skip_win=5h|skip_resets=$SK_R5 1 yes
ROWS
# the target records its skip after the pick and before the key (the fake tmux's capture-pane, the box check, runs in
# between): the pick is looked at once more under the board's lock, so nothing is sent and nothing is recorded
nfresh; board "started $NOW"
FAKE_ON_CAPTURE="printf '%s\n' skip=1 skip_key=a@x.com-org1 skip_win=5h skip_resets=$SK_R5 >> '$SC_TMP_BASE/-x/sidB/smart-compact-state'" nudge "$NOW"
ck nudge-skip-after-pick "0|started $NOW" "$(sent %5)|$(bd)" "sidB skips between the pick and the key: no /compact, no sent on the board"
# a busy session that skipped is not on the list either, so it holds no idle session back
# selfw: the list as sidA (the caller) sees it, sorted, space separated
selfw() { SMART_COMPACT_SELF=sidA icx "__round_waiting $NOW" 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//'; }
nfresh; sim sidC 300000 busy %6; bstate sidC phase=standby skip=1 skip_key=a@x.com-org1 skip_win=5h skip_resets=$SK_R5; board "started $NOW"
ck waiting-skip-busy-not-listed "sidB" "$(selfw)" "sidB idle and sidC busy, both need a compact, sidC skipped this window: only sidB is listed"
nudge "$NOW"
ck nudge-skip-busy-does-not-hold "1" "$(sent %5)" "sidC (busy, skipped) holds nothing back: sidB is sent"
# the forced flow is not skipped: a skipped session whose own compact is on the board as compacting is waited for
nfresh; board "started $NOW" "session sidB compacting $((NOW - 10))"; bstate sidB phase=compacting kind=forced phase_at=$NOW skip=1 skip_key=a@x.com-org1 skip_win=5h skip_resets=$SK_R5
ck waiting-skip-own-compact-counted "sidB" "$(selfw)" "sidB skipped the window but its forced compact is on the board (compacting 10 s ago): the round waits for it to finish"
# the pause flag (/smart-compact-pause) in standby or armed (the user's decision of 2026-12-15): treated as paused, so no
# /compact and nothing on the board, but the round still waits for the session. Only the user ends the flag: a
# pause_obs an older version recorded for another account or window changes nothing.
PO="a@x.com-org1 $SK_R5 $SK_R7"
# rows: <name> <phase> <state fields, | separated, ~ for a space inside a value> <want sent>
while read -r name ph fields want_sent; do
  nfresh; board "started $NOW"
  IFS='|' read -ra kv <<< "$fields"
  bstate sidB "phase=$ph" "kind=$([ "$ph" = standby ] || echo planned)" "phase_at=$NOW" "${kv[@]//\~/ }"
  nudge "$NOW"
  if [ "$want_sent" = 1 ]; then wb="session sidB sent $NOW"; else wb="started $NOW"; fi
  ck "nudge-$name" "$want_sent|$wb|yes" "$(sent %5)|$(bd | tail -1)|$(in_waiting "$NOW")" "sidB idle and hot, $ph, ${fields//\~/ }: $want_sent /compact sent, the round waits for it"
done <<ROWS
pause-flag-standby standby pause=1|pause_obs=a@x.com-org1~$SK_R5~$SK_R7 0
pause-flag-armed armed pause=1|pause_obs=a@x.com-org1~$SK_R5~$SK_R7 0
pause-flag-no-obs standby pause=1 0
pause-flag-other-account standby pause=1|pause_obs=b@x.com-org1~$SK_R5~$SK_R7 0
pause-flag-old-window standby pause=1|pause_obs=a@x.com-org1~$((SK_R5 - 18000))~$SK_R7 0
pause-flag-armed-other-account armed pause=1|pause_obs=b@x.com-org1~$SK_R5~$SK_R7 0
pause-flag-off standby pause=0|pause_obs=a@x.com-org1~$SK_R5~$SK_R7 1
ROWS
# the flag is set after the pick and before the key (at the box check): the look under the lock sees it, no key, no mark
nfresh; board "started $NOW"
FAKE_ON_CAPTURE="printf '%s\n' pause=1 'pause_obs=$PO' >> '$SC_TMP_BASE/-x/sidB/smart-compact-state'" nudge "$NOW"
ck nudge-pause-flag-after-pick "0|started $NOW" "$(sent %5)|$(bd)" "sidB's pause flag is set between the pick and the key: no /compact, no sent on the board"
# a busy session whose flag holds in standby or armed does not compact by itself either, so it holds nobody back
for ph in standby armed; do
  nfresh; sim sidC 300000 busy %6; bstate sidC "phase=$ph" "kind=$([ "$ph" = standby ] || echo planned)" "phase_at=$NOW" pause=1 "pause_obs=$PO"; board "started $NOW"
  nudge "$NOW"
  ck "nudge-pause-flag-$ph-does-not-hold" "1|0" "$(sent %5)|$(sent %6)" "sidC is busy and $ph with the pause flag: it holds nothing back, sidB is sent and sidC gets nothing"
done
nfresh; sim sidC 300000 busy %6; bstate sidC phase=armed kind=planned phase_at=$NOW pause=1 "pause_obs=b@x.com-org1 $SK_R5 $SK_R7"; board "started $NOW"
nudge "$NOW"
ck nudge-pause-flag-old-account-does-not-hold "1|0" "$(sent %5)|$(sent %6)" "sidC is busy and armed with a pause flag an older version tied to another account: it still holds nothing back, sidB is sent and sidC gets nothing"
nfresh; sim sidA 300000 busy %7; bstate sidA phase=standby phase_at=$NOW pause=1 "pause_obs=$PO"; board "started $NOW"
nudge "$NOW"
ck nudge-self-pause-flag-does-not-hold "1" "$(sent %5)" "sidA, the caller, is busy with the pause flag: it holds nothing back, sidB is sent"
# the flag was set on account a, then the account the statusline reads became b (its hint too): still no /compact
nfresh; board "started $NOW"; bstate sidB phase=standby phase_at=$NOW pause=1
printf '{"oauthAccount":{"emailAddress":"b@x.com","organizationUuid":"org1"}}\n' > "$CLAUDE_CONFIG_DIR/.claude.json"
printf '50 %s 20 %s\n' $((SK_R5 + 18000)) $SK_R7 > "$HWAP_HINT_DIR/usage-b@x.com-org1"
nudge "$NOW"
ck nudge-pause-flag-account-switched "0|started $NOW|yes" "$(sent %5)|$(bd | tail -1)|$(in_waiting "$NOW")" "sidB idle and hot with the pause flag, the account switched since: no /compact, the round waits for it"
printf '{"oauthAccount":{"emailAddress":"a@x.com","organizationUuid":"org1"}}\n' > "$CLAUDE_CONFIG_DIR/.claude.json"
rm -f "$HWAP_HINT_DIR/usage-b@x.com-org1"
rm -f "$CLAUDE_CONFIG_DIR/.claude.json" "$HWAP_HINT_DIR/usage-a@x.com-org1"

# a session id with a space in it cannot be put on the board: it gets no key
nfresh busy; board "started $NOW"; sim "sid B" 300000 idle %5
nudge "$NOW"
ck nudge-sid-space "0|0|started $NOW" "$NRC|$(keys5)|$(bd)" "a session whose id has a space in it (and is otherwise a candidate): no key, no board line"

nfresh; board "started $NOW"
nudge "$NOW"
ck nudge-self "0" "$(grep -c 'send-keys -l -t %1' "$FAKE_LOG")" "sidA, the caller, is idle and hot as well: nothing goes to its pane %1"

nfresh; rm -f "$BOARD"
nudge "$NOW"
ck nudge-no-board "0|0|absent|absent|0" "$NRC|$(sent %5)|$([ -e "$BOARD" ] && echo present || echo absent)|$([ -e "$BOARD.lock" ] && echo present || echo absent)|$(grep -c capture-pane "$FAKE_LOG")" "no board: nothing is sent, no board and no lock file made, the panes are not even looked at"

# the round ends between the pick and the send
nfresh; board "started $NOW"
FAKE_ON_CAPTURE="rm -f '$BOARD'" nudge "$NOW"
ck nudge-board-gone "0|0|absent" "$NRC|$(sent %5)|$([ -e "$BOARD" ] && echo present || echo absent)" "the board is deleted after sidB is picked and before the lock is taken: nothing is sent, no board is made"

nfresh; board "started $NOW"
FAKE_FAIL_SEND_KEYS=1 nudge "$NOW"
ck nudge-send-fails "0|1|started $NOW|yes" "$NRC|$(keys5)|$(bd)|$(in_waiting "$NOW")" "tmux fails to send: the send was tried once, sent is not recorded (the next lap tries again), rc is still 0"

# two waiters (both sidA, so both pick only sidB) pick it together: the one that takes the lock second sees the first one's sent
nfresh; board "started $NOW"
export FAKE_ON_CAPTURE='sleep 0.5'
SMART_COMPACT_SELF=sidA icx "__round_nudge $NOW" 2>/dev/null & n1=$!
SMART_COMPACT_SELF=sidA icx "__round_nudge $NOW" 2>/dev/null & n2=$!
wait "$n1" "$n2"
unset FAKE_ON_CAPTURE
ck nudge-two-waiters-one-send "1|session sidB sent $NOW" "$(sent %5)|$(bsb)" "two waiters (both sidA) pick sidB at the same time, both looking at its box before either sends: it gets one /compact, not two"
# the same with a draft in sidB's box (#100). Ctrl+S is a one-slot stash (a second one on the emptied box would pop the
# draft back), so only one Ctrl+S and one /compact may go in. A barrier makes the order certain: waiter 2 looks at the
# box only once waiter 1 has claimed sidB on the board, and waiter 1's Ctrl+S waits until waiter 2 is done, so waiter 2
# sees both the draft and the claim
mdraft 'hello'; rm -f "$T/w2done"
W1_SEND="case \" \$* \" in *' C-s '*) for i in \$(seq 100); do [ -e '$T/w2done' ] && break; sleep 0.1; done ;; esac"
W2_CAP="for i in \$(seq 100); do grep -q '^session sidB sent ' '$BOARD' && break; sleep 0.1; done"
WAITER=1 FAKE_ON_SEND="$W1_SEND; $CC_ON_SEND" FAKE_ON_CAPTURE="$CC_ON_CAPTURE" SMART_COMPACT_SELF=sidA icx "__round_nudge $NOW" 2>/dev/null & n1=$!
WAITER=2 FAKE_ON_SEND="$CC_ON_SEND" FAKE_ON_CAPTURE="$W2_CAP; $CC_ON_CAPTURE" SMART_COMPACT_SELF=sidA icx "__round_nudge $NOW" 2>/dev/null & n2=$!
# (the fake logs a key before its script runs, so waiter 1's Ctrl+S, held at the barrier, is already in the log)
wait "$n2"; w2="$(k5 | tr '\n' ' ')|$(cc_rows)"; : > "$T/w2done"
# (waiter 1's Ctrl+S and /compact go out in its detached sender, #149 fix 1)
wait "$n1"; nsend_all; cc_settle
ck nudge-two-waiters-one-stash "C-s |hello|1|1|session sidB sent <t>|hello|" "$w2|$(grep -c 'send-keys -t %5 C-s' "$FAKE_LOG")|$(sent %5)|$(bsbt)|$(cc_stash)|$(cc_rows)" "waiter 2 looks at sidB's draft after waiter 1's claim and sends nothing (only waiter 1's held Ctrl+S is logged, the draft is still in the box); in the end one Ctrl+S and one /compact, sent on the board, the draft in the stash and the box empty"
# the same with the stash hint (#134): waiter 2 looks after waiter 1's claim and presses nothing; one Enter on the draft,
# one /compact in the end
msend 'hello'; rm -f "$T/w2done"
W1_SEND="[ -e '$T/w1held' ] || { : > '$T/w1held'; for i in \$(seq 100); do [ -e '$T/w2done' ] && break; sleep 0.1; done; }"
rm -f "$T/w1held"
WAITER=1 FAKE_ON_SEND="$W1_SEND; $CC_ON_SEND" FAKE_ON_CAPTURE="$CC_ON_CAPTURE" SMART_COMPACT_SELF=sidA icx "__round_nudge $NOW" 2>/dev/null & n1=$!
WAITER=2 FAKE_ON_SEND="$CC_ON_SEND" FAKE_ON_CAPTURE="$W2_CAP; $CC_ON_CAPTURE" SMART_COMPACT_SELF=sidA icx "__round_nudge $NOW" 2>/dev/null & n2=$!
wait "$n2"; w2="$(k5 | tr '\n' ' ')|$(cc_rows)"; : > "$T/w2done"
wait "$n1"; nsend_done; cc_settle
ck nudge-send-two-waiters "<CR> |hello|2|1|session sidB sent <t>|hello|mine" "$w2|$(grep -c "send-keys -l -t %5 $CR\$" "$FAKE_LOG")|$(sent %5)|$(bsbt)|$(cc_rows)|$(cc_stash)" \
  "waiter 2 looks at sidB's draft after waiter 1's claim and presses nothing (only waiter 1's held Enter is logged); in the end two Enters (the draft's and /compact's) and one /compact, sent on the board, the draft back in the box and the user's stash stashed"

# /smart-compact-resume (#97) in sidB while sidA's nudge decides: whatever the order, sidB gets one /compact.
# bcompacts: every /compact that went to sidB's pane %5 (the nudge's and sidB's own idle_prompt's)
bcompacts() { grep -c 'send-keys -l -t %5 /compact' "$FAKE_LOG"; }
# bfield <key>: a key of sidB's state (the last line wins)
bfield() { sed -n "s/^$1=//p" "$SC_TMP_BASE/-x/sidB/smart-compact-state" | tail -n1; }
# bsend <event> [jq args]: sidB's own hook (its pane is %5)
bsend() { TMUX_PANE=%5 send sidB "$@"; }
# once_inject <snippet>: a FAKE_ON_CAPTURE that runs <snippet> at the first capture only (the snippet's
# own hook captures too, which must not run it again)
once_inject() {
  rm -f "$T/inject-once"
  cat > "$T/inject" <<INJ
#!/usr/bin/env bash
[ -e "$T/inject-once" ] && exit 0
: > "$T/inject-once"
$1
INJ
  chmod +x "$T/inject"
}
RESUME_B="jq -n --arg tp '$T/projects/-x/sidB.jsonl' '{session_id: \"sidB\", transcript_path: \$tp, cwd: \"/tmp\", hook_event_name: \"UserPromptSubmit\", prompt: \"/smart-compact-resume\"}' | TMUX_PANE=%5 '$T/hooks/smart-compact.sh' > '$T/o-resume' 2>/dev/null"
# paused -> stopped before the nudge looks at sidB: stopped is not picked (its idle_prompt is coming)
nfresh; board "started $NOW"; bstate sidB "phase=paused" "kind=planned" "phase_at=$NOW"
bsend UserPromptSubmit --arg prompt /smart-compact-resume
nudge "$NOW"
ck race-resume-paused-before-nudge "0|stopped" "$(bcompacts)|$(bfield phase)" "sidB resumes (paused -> stopped) before the nudge reads its phase: the nudge sends nothing"
bsend Notification --arg notification_type idle_prompt
ck race-resume-paused-before-nudge-idle "1|to-compact" "$(bcompacts)|$(bfield phase)" "then sidB's own idle_prompt types the one /compact"
# the nudge has read sidB as paused (not picked) and works on its other pick, sidC: the resume lands at
# sidC's box check, so sidB is stopped by the time the nudge sends to sidC, and gets nothing from it
nfresh; sim sidC 300000 idle %6; cp "$T/screen-empty" "$FAKE_SCREEN_DIR/%6"; echo "2 1 0" > "$FAKE_SCREEN_DIR/%6.cursor"
board "started $NOW"; bstate sidB "phase=paused" "kind=planned" "phase_at=$NOW"
once_inject "$RESUME_B"
FAKE_ON_CAPTURE="$T/inject" nudge "$NOW"
ck race-resume-paused-during-nudge "0|1|stopped|$(bash -c '. "$1"; printf %s "$SMART_COMPACT_RESUME_REPLY_STOPPED"' _ "$T/hooks/smart-compact-planned.sh")" "$(bcompacts)|$(sent %6)|$(bfield phase)|$(jq -r .reason "$T/o-resume" 2>&1)" "sidB resumes while the nudge decides (at sidC's box check): sidC is sent, sidB nothing"
bsend Notification --arg notification_type idle_prompt
ck race-resume-paused-during-nudge-idle "1|to-compact" "$(bcompacts)|$(bfield phase)" "then sidB's own idle_prompt types the one /compact"
# standby -> stopped after the nudge picked sidB (sidB's real resume, at sidB's box check, from a `current` line
# and a history entry, a context of 300000, pane %5): the nudge's /compact goes out, and sidB's PreCompact takes
# its stopped over (standby), so the idle_prompt that would follow the block types nothing
# resume_during_nudge <percent used of the 5-hour window>: with the history's cost a unit, 70 is a budget of 1
# and 50 a budget of 2
resume_during_nudge() {
  nfresh; board "started $NOW"
  R5B=$((NOW + 9000)) R7B=$((NOW + 90000))
  export STUB_CURRENT_LINE="usage KEY1 $1 $R5B 20 $R7B 97 99 120 3"
  printf '1\tL\t1\tKEY1\t10\t%s\t10\t%s\t0\t20\t-\t1\t10\t%s\t1\t10\t%s\n' $R5B $R7B $R5B $R7B > "$SC_TMP_BASE/-x/smart-compact-unit-history"
  once_inject "$RESUME_B"
  FAKE_ON_CAPTURE="$T/inject" nudge "$NOW"
  unset STUB_CURRENT_LINE
}
resume_during_nudge 70
ck race-resume-standby-during-nudge "1|stopped|KEY1|$(bash -c '. "$1"; printf %s "$SMART_COMPACT_RESUME_REPLY_STOPPED"' _ "$T/hooks/smart-compact-planned.sh")" "$(bcompacts)|$(bfield phase)|$(bfield armed_key)|$(jq -r .reason "$T/o-resume" 2>&1)" "sidB's resume turns its standby into stopped after the nudge picked it: the nudge's /compact is sent"
bsend PreCompact --arg trigger manual
bsend Notification --arg notification_type idle_prompt
ck race-resume-standby-during-nudge-idle "1|standby" "$(bcompacts)|$(bfield phase)" "sidB's PreCompact takes the stopped over and its idle_prompt sends nothing: one /compact in all"
resume_during_nudge 50
ck race-resume-standby-budget-2-during-nudge "1|standby||$(bash -c '. "$1"; printf %s "$SMART_COMPACT_RESUME_REPLY_STANDBY"' _ "$T/hooks/smart-compact-planned.sh")" "$(bcompacts)|$(bfield phase)|$(bfield armed_key)|$(jq -r .reason "$T/o-resume" 2>&1)" "a budget of 2 is not low enough to stop sidB: its resume only clears, and the nudge's /compact is sent"
bsend PreCompact --arg trigger manual
bsend Notification --arg notification_type idle_prompt
ck race-resume-standby-budget-2-during-nudge-idle "1|standby" "$(bcompacts)|$(bfield phase)" "and its idle_prompt sends nothing: one /compact in all"

# when to nudge (#94): an idle session whose cache is still well hot waits until every busy session on the list has
# started compacting (or is done), so it does not stop for good while the others still work. sidC (pane %6) is busy.
nfresh; sim sidC 300000 busy %6; board "started $NOW"
nudge "$NOW"
ck nudge-held-by-busy "0|0|started $NOW" "$NRC|$(sent %5)|$(bd)" "sidB idle with 59 min of cache left, sidC busy and on the list: nothing is sent, the board is as it was"
SIM_AGE=3000 nfresh; sim sidC 300000 busy %6; board "started $NOW"
nudge "$NOW"
ck nudge-soon-cold-despite-busy "1|0|session sidB sent $NOW" "$(sent %5)|$(sent %6)|$(bsb)" "sidB's last request was 50 min ago (10 min left, at most 18 % of the hour): it is sent at once although sidC is busy, and nothing goes to sidC"
# a busy session whose cache is cold is not on the list, so it holds nothing back
nfresh; SIM_AGE=4000 sim sidC 300000 busy %6; board "started $NOW"
nudge "$NOW"
ck nudge-busy-cold-does-not-hold "1|0|session sidB sent $NOW" "$(sent %5)|$(sent %6)|$(bsb)" "sidC is busy but its last request was 4000 s ago: sidB is sent at once, nothing goes to sidC"
# a forced flow that waits for an input box it cannot read counts as working while busy (#127), not once it has stopped
for st in busy idle; do
  nfresh; sim sidC 300000 "$st" %6; board "started $NOW"
  bstate sidC phase=queued kind=forced "phase_at=$NOW" "box_wait_pid=$LP" "box_wait_start=$LS"
  nudge "$NOW"
  case "$st" in
    busy) ck nudge-held-by-box-wait "0|0|started $NOW" "$(sent %5)|$(sent %6)|$(bd)" "sidC is busy and its forced flow waits for its input box: sidB is not sent, the board is as it was" ;;
    idle) ck nudge-box-wait-idle-does-not-hold "1|0|session sidB sent $NOW" "$(sent %5)|$(sent %6)|$(bsb)" "sidC waits for its input box but has stopped (idle): it holds nothing back, and its queued phase is not nudged" ;;
  esac
done
for st in compacting compacted exempt skipped; do
  nfresh; sim sidC 300000 busy %6; board "started $NOW" "session sidC $st $((NOW - 10))"
  nudge "$NOW"
  ck "nudge-busy-$st-releases" "1|session sidB sent $NOW" "$(sent %5)|$(bsb)" "sidC is busy but $st on the board: it holds nothing back, sidB is sent"
done
for st in sent "compacting-901"; do
  nfresh; sim sidC 300000 busy %6
  if [ "$st" = sent ]; then board "started $NOW" "session sidC sent $((NOW - 10))"; else board "started $NOW" "session sidC compacting $((NOW - 901))"; fi
  nudge "$NOW"
  ck "nudge-busy-$st-holds" "0|started $NOW" "$(sent %5)|$(bd | grep -v '^session sidC ')" "sidC is busy and $st on the board (it has not started compacting, or its compact never finished): sidB is not sent"
done
nfresh; sim sidC 300000 waiting %6; board "started $NOW"
nudge "$NOW"
ck nudge-dialog-does-not-hold "1|session sidB sent $NOW" "$(sent %5)|$(bsb)" "sidC sits at a dialog (status waiting, story 12): it does not compact by itself, so it holds nothing back"
nfresh; sim sidC 300000 busy %6; bstate sidC "phase=paused" "kind=planned" "phase_at=$NOW"; board "started $NOW"
nudge "$NOW"
ck nudge-paused-does-not-hold "1|session sidB sent $NOW" "$(sent %5)|$(bsb)" "sidC is busy but its phase is paused (the user said not to compact): it holds nothing back"
nfresh; sim sidC 300000 busy %6; bstate sidC "phase=armed" "kind=planned" "phase_at=$NOW"; board "started $NOW"
nudge "$NOW"
ck nudge-armed-holds "0" "$(sent %5)" "the control: sidC busy and armed holds sidB back"
nfresh; sim sidC 100000 busy %6; board "started $NOW"
nudge "$NOW"
ck nudge-busy-off-list-does-not-hold "1" "$(sent %5)" "sidC is busy with a context of 100000: not on the list, so it holds nothing back"
# this session (the caller) is never on its own list: busy, with no mark and a compact to make, it holds back as well
nfresh; sim sidA 300000 busy %7; board "started $NOW"
nudge "$NOW"
ck nudge-self-busy-holds "0|started $NOW" "$(sent %5)|$(bd)" "sidA, the caller, is busy and still has to compact (no mark): sidB is not sent"
for st in compacted skipped; do
  nfresh; sim sidA 300000 busy %7; board "started $NOW" "session sidA $st $NOW"
  nudge "$NOW"
  ck "nudge-self-$st-does-not-hold" "1" "$(sent %5)" "sidA, the caller, is busy but $st on the board (a waiting gate marks its own session so): sidB is sent"
done

# through the gate
# sent_within <pane> <seconds>: waits until a /compact <text> went to that pane (a deadline, not a fixed sleep: under
# load a lap takes longer), then prints how many did
sent_within() { local i; for ((i = 0; i < $2 * 10; i++)); do [ "$(sent "$1")" -ge 1 ] && break; sleep 0.1; done; sent "$1"; }
# sent_mark_within <sid> <seconds>: waits until the board has `session <sid> sent` (written right after the key went
# through), then prints how many such lines it has
sent_mark_within() { local i; for ((i = 0; i < $2 * 10; i++)); do bd | grep -q "^session $1 sent " && break; sleep 0.1; done; bd | grep -c "^session $1 sent "; }
# lap_done <sid> <row>: waits (20 s at most) until that session's gate writes its list file with a newer epoch than the
# first one seen. The list is written before the lap's nudge, so this proves that the lap before it finished, nudge
# included, not the one now running: a row that must see a whole lap go by calls it twice. A timeout is a failed row
# (<row>-lap-timeout), not a silent return.
lap_done() {
  local f="$SC_TMP_BASE/smart-compact-round-list.$1" i e1='' e=''
  for ((i = 0; i < 200; i++)); do read -r e1 _ < "$f" 2>/dev/null && [ -n "$e1" ] && break; e1=''; sleep 0.1; done
  if [ -n "$e1" ]; then
    for ((i = 0; i < 200; i++)); do read -r e _ < "$f" 2>/dev/null && [ -n "$e" ] && [ "$e" -gt "$e1" ] && return 0; sleep 0.1; done
  fi
  bad "$2-lap-timeout" "the gate of $1 finished a lap within 20 s" "list file epoch '${e1:-none}' then '${e:-none}'"
  return 1
}
nfresh; echo sw2 > "$HMODE_FILE"
gate_bg n1 sidA
w1="$(sent_within %5 20)|$(sent_mark_within sidB 20)"
lap_done sidA nudge-from-gate; lap_done sidA nudge-from-gate
ck nudge-from-gate "1|1|1|0|running" "$w1|$(sent %5)|$(switched)|$(wait_rc n1 0)" "a gate that waits for sidB (idle, hot) types one /compact into it and puts sent on the board; two laps later it is still one, and the gate still waits"
gate_kill

nfresh; echo sw2 > "$HMODE_FILE"; echo 'switch 2' > "$PLANNED_FILE"
gate_bg n2 sidA "" "" planned
w1="$(sent_within %5 20)|$(sent_mark_within sidB 20)"
lap_done sidA nudge-from-planned-gate; lap_done sidA nudge-from-planned-gate
ck nudge-from-planned-gate "1|1|1|0|running" "$w1|$(sent %5)|$(switched)|$(wait_rc n2 0)" "the same through a gate in planned mode: one /compact, still one two laps later"
gate_kill

# nobody is waited for, another session just holds the right to switch: nothing is nudged
nfresh; echo sw2 > "$HMODE_FILE"
board "started $NOW" "switching sidZ $((NOW + 100))" "session sidB compacted $NOW"
GATE_PRE='__round_nudge() { echo NUDGE-CALLED >> "$FAKE_LOG"; }' gate_bg n3 sidA
sleep 2.5
ck nudge-not-when-list-empty "running|0|0" "$(wait_rc n3 0)|$(grep -c NUDGE-CALLED "$FAKE_LOG")|$(grep -c capture-pane "$FAKE_LOG")" "the list is empty and another session holds the right to switch: the gate waits and __round_nudge is not called"
gate_kill
nfresh; echo sw2 > "$HMODE_FILE"
GATE_PRE='__round_nudge() { echo NUDGE-CALLED >> "$FAKE_LOG"; }' gate_bg n4 sidA
for _ in $(seq 200); do grep -q NUDGE-CALLED "$FAKE_LOG" && break; sleep 0.1; done
ck nudge-called-when-list-not-empty "1" "$([ "$(grep -c NUDGE-CALLED "$FAKE_LOG")" -ge 1 ] && echo 1 || echo 0)" "the control: with sidB on the list the gate calls __round_nudge"
gate_kill
# through the gate: it waits for busy sidC and idle sidB; sidB's cache is well hot, so it is left alone until sidC has
# started compacting, and then the next lap sends it
nfresh; echo sw2 > "$HMODE_FILE"; sim sidC 300000 busy %6
gate_bg n5 sidA
lap_done sidA nudge-gate-waits-for-busy; lap_done sidA nudge-gate-waits-for-busy
w1="$(sent %5)|$(wait_rc n5 0)"
icx "__round_mark sidC compacting $(date +%s)"
ck nudge-gate-waits-for-busy "0|running|1|0|running" "$w1|$(sent_within %5 20)|$(switched)|$(wait_rc n5 0)" "a gate waits for busy sidC and idle hot sidB: no /compact after a whole lap; sidC turns compacting, and a later lap sends sidB one; no switch, the gate still waits"
gate_kill
SIM_AGE=3000 nfresh; echo sw2 > "$HMODE_FILE"; sim sidC 300000 busy %6
gate_bg n6 sidA
ck nudge-gate-soon-cold-at-once "1|running" "$(sent_within %5 20)|$(wait_rc n6 0)" "the same with 10 min of cache left on sidB: it gets its /compact although sidC is busy, and the gate still waits"
gate_kill
# a gate whose account is usable asks the planned query every ROUND_ASK_SEC whether the round is still wanted (story 15);
# when it says switch, that gate nudges by the same rule (the one that started the round may have been unheld, and then
# nobody waits for the list)
okgate() { GATE_TIMEOUT=20 gate "$1" "${2:-sidA}"; }
nfresh; echo 'switch 2' > "$PLANNED_FILE"; board "started $NOW" "gen ok1"
okgate k1
ck nudge-ok-check-switch "0|1|0|session sidB sent $NOW|1" "$(cat "$T/g-k1.rc")|$(sent %5)|$(switched)|$(bsb | sed "s/ [0-9]*\$/ $NOW/")|$(grep -c '^helper planned' "$FAKE_LOG")" "account usable, a board on, the check is due and planned says switch 2: the gate lets the turn through (0), sidB (idle, hot) gets one /compact, nothing is switched"
nfresh; echo stay > "$PLANNED_FILE"; board "started $NOW" "gen ok2"
okgate k2
ck nudge-ok-check-stay "0|0|absent" "$(cat "$T/g-k2.rc")|$(sent %5)|$(has_board)" "planned says stay: the round ends and nothing is sent"
nfresh; echo 'switch 2' > "$PLANNED_FILE"; board "started $NOW" "gen ok3" "checked $NOW"
okgate k3
ck nudge-ok-check-not-due "0|0|0" "$(cat "$T/g-k3.rc")|$(sent %5)|$(grep -c '^helper planned' "$FAKE_LOG")" "the check was made this second by another gate: no planned question, nothing is sent"
nfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidC 300000 busy %6; board "started $NOW" "gen ok4"
okgate k4
ck nudge-ok-check-busy-holds "0|0" "$(cat "$T/g-k4.rc")|$(sent %5)" "planned says switch but sidC is busy and on the list: sidB (59 min left) is not sent"
SIM_AGE=3000 nfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidC 300000 busy %6; board "started $NOW" "gen ok5"
okgate k5
ck nudge-ok-check-soon-cold "0|1" "$(cat "$T/g-k5.rc")|$(sent %5)" "the same with 10 min left on sidB: it is sent"
nfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidA 300000 busy %7; board "started $NOW" "gen ok6"
okgate k6
ck nudge-ok-check-self-busy-holds "0|0" "$(cat "$T/g-k6.rc")|$(sent %5)" "the gate's own session sidA is busy and still has to compact: sidB is not sent"
# the answer belongs to the board that was checked: when another round replaced it while planned was being asked, the
# answer says nothing about the new one, and nothing is nudged this time
nfresh; echo 'switch 2' > "$PLANNED_FILE"; board "started $NOW" "gen ok7"
PLANNED_HOOK="printf 'started %s\ngen ok7b\n' $NOW > '$BOARD'" okgate k7
ck nudge-ok-check-board-replaced "0|0|gen ok7b" "$(cat "$T/g-k7.rc")|$(sent %5)|$(grep '^gen ' "$BOARD")" "the board is replaced (gen ok7 -> ok7b) while planned is asked and says switch: the gate lets the turn through, no /compact goes to sidB, the new board is left alone"
nfresh; echo 'switch 2' > "$PLANNED_FILE"; board "started $NOW" "gen ok8"
PLANNED_HOOK="printf 'x\n' > '$SC_TMP_BASE/smart-compact-round.ended'" okgate k8
ck nudge-ok-check-round-ended "0|0" "$(cat "$T/g-k8.rc")|$(sent %5)" "a board was deleted (the ended marker changed) while planned was asked: nothing is nudged"
# the board is replaced before the check (during the gate's ordinary question): the check stamps the new board, so the
# answer is about that one and its idle sessions are nudged now (they could not be checked again for ROUND_ASK_SEC)
nfresh; echo 'switch 2' > "$PLANNED_FILE"; board "started $NOW" "gen ok10"
FIRST_ASK_HOOK="printf 'started %s\ngen ok10b\n' $NOW > '$BOARD'" okgate k10
ck nudge-ok-check-board-replaced-before-check "0|1|gen ok10b|checked" "$(cat "$T/g-k10.rc")|$(sent %5)|$(grep '^gen ' "$BOARD")|$(grep -o '^checked' "$BOARD")" "board ok10 turns into ok10b during the ordinary question, before the check: ok10b is stamped checked and planned's switch nudges sidB on it"
# __round_nudge <now> <detail> <id>: the board must still be round <id> when the key is about to be typed
nfresh; board "started $NOW" "gen ok9"
FAKE_ON_CAPTURE="printf 'started %s\ngen ok9b\n' $NOW > '$BOARD'" SMART_COMPACT_SELF=sidA icx "__round_nudge $NOW \"\$(__round_waiting_detail $NOW)\" ok9" 2>/dev/null
ck nudge-id-replaced-before-send "0|gen ok9b" "$(sent %5)|$(grep '^gen ' "$BOARD")" "__round_nudge for round ok9: the board turns into ok9b between the box check and the lock: no key, no mark on the new board"
# #90: a gate with no SMART_COMPACT_SELF does not read the board again when it marks itself, so a board deleted (or
# replaced) between __round_start and the roll call leaves the gate with a non-empty list for a round that is over.
# No /compact may go out on that lap: __round_nudge gets the id and finds the board gone or another round.
export T90="$T/i90-once"
# the roll call, once: first does $I90_ACT (delete the board, or put another round in its place), then counts as usual
I90_PRE='eval "$(declare -f __round_waiting_detail | sed "1s/^__round_waiting_detail/__wd0/")"; __round_waiting_detail() { [ -e "$T90" ] || { : > "$T90"; eval "$I90_ACT"; }; __wd0 "$@"; }'
# the control: nothing happens to the board, and the idle hot sidB gets its /compact
nfresh; rm -f "$T90"; echo once2 > "$HMODE_FILE"
I90_ACT=':' GATE_PRE="$I90_PRE" gate_bg i90none ""
ck nudge-no-self-board-control "1" "$(sent_within %5 20)" "no SMART_COMPACT_SELF, the board left alone: the waiting gate types /compact into sidB"
gate_kill
for act in clear replace; do
  case "$act" in
    clear) I90_ACT='__round_clear' ;;
    replace) I90_ACT='printf "started %s\ngen i90b\n" "$(date +%s)" > "$(__round_file)"' ;;
  esac
  nfresh; rm -f "$T90"; echo once2 > "$HMODE_FILE"
  I90_ACT="$I90_ACT" GATE_PRE="$I90_PRE" gate_bg "i90$act" ""
  rc="$(wait_rc "i90$act" 20)"
  ck "nudge-no-self-board-$act" "0|0|0" "$rc|$(sent %5)|$(switched)" "no SMART_COMPACT_SELF, the helper says switch once and ok after; the board is gone ($act) by the time the roll call counts sidB: no /compact goes out for the round that is over, nothing is switched, the gate returns 0"
  gate_kill
done
unset T90 I90_ACT I90_PRE
unset FAKE_SCREEN_DIR

# ---- /smart-compact-exempt is gone (#98): the prompt is an ordinary one and marks nothing on the board ----
# as_waiting <self> <now>: the sorted list __round_waiting prints for that caller, space separated
# ebd: a board the hook's gate leaves alone (a checked line that is not due: the gate would end a round the helper no longer asks for)
ebd() { board "started $NOW" "gen ex" "checked $NOW"; }
as_waiting() { local w; w="$(SMART_COMPACT_SELF="$1" icx "__round_waiting $2" 2>/dev/null | sort | tr '\n' ' ')"; printf '%s' "${w% }"; }
gfresh; NOW=$(date +%s); sim sidA 300000; sim sidB 300000; ebd
send sidA UserPromptSubmit --arg prompt "/smart-compact-exempt"
ck exempt-cmd-gone "|sidA|" "$(bd | grep '^session sidA ')|$(as_waiting sidB "$NOW")|$(cat "$T/o-sidA")" "/smart-compact-exempt as sidA's prompt: no mark on the board, sidB's list still has sidA, nothing printed"

ck helper-not-under-lock "" "$(cat "$VIOL" 2>/dev/null)" "no helper call arrived while the board's lock was held"

unset FAKE_SCREEN FAKE_CURSOR TMUX TMUX_PANE
exit $fail
