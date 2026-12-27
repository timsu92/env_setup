#!/usr/bin/env bash
# Rows for the forced flow's start on an input box it cannot read (unsure, #116): the flow starts all the
# same (queued, the stop request goes out) but types no /compact; a follower looks at the box every
# SMART_COMPACT_BOX_POLL_SEC and types /compact once it can be read, the way __forced_start would have.
# The box is tests/lib/cc-box.sh's model; a mode that `send-keys -X cancel` cannot leave (its mode-stuck knob, like
# tmux's clock-mode) is what makes it unsure. tmux's copy mode is waited for the same way until the user is idle in it
# (#147): the copy mode section.
# Usage: smart-compact-forced-unsure.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/draft-hook.sh"
LOG="$SDIR/smart-compact-restore.log"
NOW=$(date +%s)
ctx() { printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"%s"}}' "$1" "$STOP"; }
# (every look sends the stuck mode one `-X cancel`, which fails there as tmux's does in clock-mode and is no key
# for Claude Code, so keys leaves it out; the copy mode rows count it in the log)
eval "all_$(declare -f keys)"
keys() { all_keys | grep -vx -e '-X cancel'; }
cancels() { grep -c ' send-keys -t %3 -X cancel$' "$FAKE_LOG"; }
unsure_on() { : > "$CC/mode-stuck"; cc_draw; }
unsure_off() { rm -f "$CC/mode-stuck"; cc_draw; }
# alive <pid>: none (no pid), alive, or dead. A zombie is dead: it has exited, and whether it is reaped depends on
# what the container's pid 1 does with orphans (bash reaps them, su as pid 1 does not), not on the follower
alive() {
  local st
  case "${1:-}" in ''|0) echo none; return ;; esac
  st="$({ read -r st < "/proc/$1/stat"; } 2>/dev/null; st="${st##*) }"; printf '%s' "${st%% *}")"
  if [ -n "$st" ] && [ "$st" != Z ]; then echo alive; else echo dead; fi
}
# bw_done: waits (up to 20 s, a guard: a passing follower ends sooner) for the follower's last line
bw_done() {
  local i
  for ((i = 0; i < 200; i++)); do grep -q 'box follower done' "$LOG" 2>/dev/null && return 0; sleep 0.1; done
  echo "box follower never finished: $(cat "$LOG" 2>/dev/null)"
}
# restore_done: the same for the restore follower PostCompact leaves after a stash
restore_done() {
  local i
  for ((i = 0; i < 200; i++)); do grep -q 'restore follower done' "$LOG" 2>/dev/null && return 0; sleep 0.1; done
  echo "restore follower never finished: $(cat "$LOG" 2>/dev/null)"
}
pstart() { local s; s="$(cat "/proc/$1/stat" 2>/dev/null)" || return 0; s="${s##*) }"; set -- $s; echo "${20}"; }
# take_over_at_cs: at the first capture after the follower's Ctrl+S, the flow is taken over (the user's own /compact
# starting: compacting, no follower), the way a PreCompact landing right then would leave the state
take_over_at_cs() {
  printf '%s\n' "grep -q 'send-keys -t %3 C-s' '$FAKE_LOG' && [ ! -e '$CC/took' ] && { : > '$CC/took'; sed -i -e 's/^phase=.*/phase=compacting/' -e 's/^box_wait_pid=.*/box_wait_pid=0/' '$SDIR/smart-compact-state'; }; true" > "$CC/on-capture"
}
log_has() { grep -qF "$1" "$LOG" 2>/dev/null && echo yes || echo "no: $(cat "$LOG" 2>/dev/null)"; }
# start [event args...]: a fresh session whose box is unsure (ROWS in it), the gate's helper naming account 2
# (EXTRA more times after the first), and the hook run (PreToolUse of the main agent unless told otherwise). The follower of
# an earlier row is ended first.
BW_PIDS=()
start() {
  [ "${#BW_PIDS[@]}" = 0 ] || kill "${BW_PIDS[@]}" 2>/dev/null
  reset; cc_reset "${ROWS[@]}"; unsure_on; seq_set "switch 2"
  local i; for ((i = 0; i < ${EXTRA:-0}; i++)); do echo "switch 2" >> "$STUB_SEQ"; done
  if [ $# = 0 ]; then send PreToolUse --arg tool_name Bash; else send "$@"; fi
  BW="$(hw box_wait_pid)"
  case "$BW" in ''|0) ;; *) BW_PIDS+=("$BW") ;; esac
}
trap 'kill "$CLEAN_PID" "${BW_PIDS[@]}" 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
ROWS=()

# ---- the start: queued, the stop request, no /compact, no switch ----
start
ck unsure-main-out "$(ctx PreToolUse)" "$(out)"
ck unsure-main-nothing-sent "keys= switched=" "keys=$(keys) switched=$(switched)"
ck unsure-main-state "queued forced interrupted=1 stop_pending=0" "$(hw phase) $(hw kind) interrupted=$(hw interrupted) stop_pending=$(hw stop_pending)"
ck unsure-main-follower "alive" "$(alive "$BW")"
ck unsure-main-follower-start "yes" "$(st="$(hw box_wait_start)"; [ -n "$st" ] && [ "$st" = "$(pstart "$BW")" ] && echo yes || echo "no: '$st'")"
ck unsure-main-follower-log "yes" "$(log_has 'box follower started')"
sleep 0.6
ck unsure-main-still-waits "keys= phase=queued follower=alive" "keys=$(keys) phase=$(hw phase) follower=$(alive "$BW")"

# ---- the box becomes readable: /compact goes in, then the flow goes on as always ----
unsure_off; bw_done
ck unsure-empty-compact "/compact${NL}<CR>" "$(keys)"
ck unsure-empty-state "queued box_wait_pid=0 switched=" "$(hw phase) box_wait_pid=$(hw box_wait_pid) switched=$(switched)"
ck unsure-empty-follower-gone "dead" "$(alive "$BW")"
send PreCompact --arg trigger manual
ck unsure-empty-precompact "compacting" "$(hw phase)"
: > "$FAKE_LOG"; seq_set "switch 2" "switch 2"
send PostCompact --arg trigger manual
ck unsure-empty-postcompact "switched=cswap switch 2 keys=繼續${NL}<CR> phase=standby" "switched=$(switched) keys=$(keys) phase=$(hw phase)"

# a draft in the box once it can be read: stashed first (Ctrl+S), then /compact, the draft file as __forced_start writes it
ROWS=('my draft'); start; ROWS=()
ck unsure-draft-waits "keys= phase=queued" "keys=$(keys) phase=$(hw phase)"
unsure_off; bw_done
ck unsure-draft-compact "C-s${NL}/compact${NL}<CR>" "$(keys)"
ck unsure-draft-file "mode=stash${NL}readable=1${NL}my draft" "$(draft_file)"
ck unsure-draft-stashed "my draft" "$(cc_stash)"

# a dialog after the stuck mode: still waited out, no key until it is gone
start
: > "$CC/dialog"; unsure_off; sleep 0.6
ck unsure-dialog-waits "keys= phase=queued follower=alive" "keys=$(keys) phase=$(hw phase) follower=$(alive "$BW")"
rm -f "$CC/dialog"; cc_draw; bw_done
ck unsure-dialog-then-compact "/compact${NL}<CR>" "$(keys)"

# ---- the prompt that starts the flow: blocked and kept, the stop request waits for the main agent ----
# (no box to read: a turn may be running, so stop_pending=1; Claude Code puts the blocked prompt back into the
# box, which the follower then stashes like any draft)
start UserPromptSubmit --arg prompt 'fix the bug'
ck unsure-prompt-out "{\"decision\":\"block\",\"reason\":\"$REASON\"}" "$(out)"
ck unsure-prompt-state "queued stop_pending=1 kept=fix the bug keys=" "$(hw phase) stop_pending=$(hw stop_pending) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null) keys=$(keys)"
printf 'fix the bug\n' > "$CC/rows"; unsure_off; bw_done
ck unsure-prompt-compact "C-s${NL}/compact${NL}<CR>" "$(keys)"
# ...and after the compact the prompt Claude Code puts back from the stash gets its Enter, and no 繼續
send PreCompact --arg trigger manual
: > "$FAKE_LOG"; seq_set "switch 2" "switch 2"
send PostCompact --arg trigger manual
mv "$CC/stash" "$CC/rows"; cc_draw
restore_done
ck unsure-prompt-resubmitted "switched=cswap switch 2 keys=<CR> sent=fix the bug${NL}<CR> phase=standby" \
  "switched=$(switched) keys=$(keys) sent=$(tail -n 2 "$CC/submitted" 2>/dev/null) phase=$(hw phase)"
# a subagent's tool call: the stop request waits for the main agent, as always
start PreToolUse --arg tool_name Bash --arg agent_id a1
ck unsure-sub "out= queued stop_pending=1 interrupted=0" "out=$(out) $(hw phase) stop_pending=$(hw stop_pending) interrupted=$(hw interrupted)"

# ---- Stop while the box is unsure: stopping, which does not time out while the follower waits ----
start
send Stop
ck unsure-stop "stopping box_wait_pid=$BW" "$(hw phase) box_wait_pid=$(hw box_wait_pid)"
unsure_off; bw_done
ck unsure-stop-compact "/compact${NL}<CR>" "$(keys)"
# (the agent stopped before /compact went in: the /compact runs at once, and queued has no timeout)
at="$(hw phase_at)"
ck unsure-stop-back-to-queued "queued box_wait_pid=0 fresh" "$(hw phase) box_wait_pid=$(hw box_wait_pid) $([ $(( $(date +%s) - at )) -le 5 ] && echo fresh || echo "old: $at")"
[ "${#BW_PIDS[@]}" = 0 ] || kill "${BW_PIDS[@]}" 2>/dev/null

# the timeout rule (hook and statusline): a phase with a follower times out when the follower is gone, and only then
sleep 0 & dead=$!; wait "$dead"
disp() { bash -c '. "$1"; __phase_display "$2" "$(date +%s)"' _ "$T/smart-compact-common.sh" "$SDIR"; }
reset; cc_reset; hw_state phase=stopping phase_at=$((NOW - 200)) box_wait_pid=$CLEAN_PID
ck ttl-stopping-follower-alive-display "stopping" "$(disp)"
send PreToolUse --arg tool_name Bash
ck ttl-stopping-follower-alive "stopping" "$(hw phase)"
for ph in queued stopping; do
  reset; cc_reset; hw_state phase=$ph box_wait_pid=$dead
  ck "ttl-$ph-follower-dead-display" "standby" "$(disp)"
  send Stop
  ck "ttl-$ph-follower-dead" "standby kind= box_wait_pid=0" "$(hw phase) kind=$(hw kind) box_wait_pid=$(hw box_wait_pid)"
done
reset; cc_reset; hw_state phase=queued box_wait_pid=$CLEAN_PID
ck ttl-queued-follower-alive-display "queued" "$(disp)"
# a pid that is another process now (its start time is not the follower's) counts as gone
reset; cc_reset; hw_state phase=stopping phase_at=$((NOW - 200)) box_wait_pid=$CLEAN_PID box_wait_start=1
ck ttl-follower-pid-reused-display "standby" "$(disp)"
send Stop
ck ttl-follower-pid-reused "standby box_wait_pid=0" "$(hw phase) box_wait_pid=$(hw box_wait_pid)"
# a follower that exited but was never reaped (a zombie: its parent is a pid 1 that does not wait for orphans) is gone
bash -c 'sleep 0 & echo $! > "$1"; exec sleep 300' _ "$T/zombie" & ZP=$!
for ((i = 0; i < 50; i++)); do z="$(cat "$T/zombie" 2>/dev/null)"; [ -n "$z" ] && [ "$(alive "$z")" = dead ] && [ -e "/proc/$z" ] && break; sleep 0.1; done
reset; cc_reset; hw_state phase=stopping box_wait_pid="$z" box_wait_start="$(pstart "$z")"
ck ttl-follower-zombie-display "standby" "$(disp)"
send Stop
ck ttl-follower-zombie "standby box_wait_pid=0" "$(hw phase) box_wait_pid=$(hw box_wait_pid)"
kill "$ZP" 2>/dev/null

# ---- the follower ends when the flow moves on without it, or claude is gone ----
# the user's own /compact (or an auto-compact): the flow's compact all the same, the follower types nothing
start
send PreCompact --arg trigger manual
ck unsure-taken-precompact "compacting box_wait_pid=0" "$(hw phase) box_wait_pid=$(hw box_wait_pid)"
unsure_off; bw_done
ck unsure-taken-precompact-follower "keys= dead" "keys=$(keys) $(alive "$BW")"
# SessionStart (clear): both flows reset
start
send SessionStart --arg source clear
bw_done
ck unsure-taken-sessionstart "standby keys= dead" "$(hw phase) keys=$(keys) $(alive "$BW")"
# claude is gone
sleep 300 & CP=$!
SC_CLAUDE_PID=$CP start
kill "$CP"; wait "$CP" 2>/dev/null
bw_done
ck unsure-claude-gone "keys= dead" "keys=$(keys) $(alive "$BW")"

# the flow is taken over between the follower's look and its /compact: nothing is submitted, the stashed draft is
# popped back (a second Ctrl+S on the empty box), and nothing is switched
ROWS=('my draft'); EXTRA=2 start; ROWS=()
take_over_at_cs
unsure_off; bw_done
ck unsure-race-no-compact "keys=C-s${NL}C-s box=my draft" "keys=$(keys) box=$(cc_rows)"
ck unsure-race-no-switch "switched= compacting draft=<none>" "switched=$(switched) $(hw phase) draft=$(draft_file)"
# ...and when the /compact could not go in either: no rollback (the flow is not this start's any more), so no
# direct switch
ROWS=('my draft'); EXTRA=2 start; ROWS=()
: > "$CC/cs-noop"
take_over_at_cs
unsure_off; bw_done
ck unsure-race-fail-main-no-switch "keys=C-s switched= compacting" "keys=$(keys) switched=$(switched) $(hw phase)"
# (the same for a prompt), and the blocked prompt stays for the PostCompact of the compact that took over
EXTRA=2 start UserPromptSubmit --arg prompt 'fix the bug'
printf 'fix the bug\n' > "$CC/rows"; : > "$CC/cs-noop"
take_over_at_cs
unsure_off; bw_done
ck unsure-race-fail-no-switch "keys=C-s switched= compacting kept=fix the bug" "keys=$(keys) switched=$(switched) $(hw phase) kept=$(cat "$SDIR/smart-compact-prompt" 2>/dev/null)"

# the /compact cannot go in and the rollback happens, so the follower switches directly; but a new forced flow of
# the session starts while that gate still waits for an account: the gate stops before it switches (the state is no
# longer what the rollback left), and the new flow is left alone
ROWS=('my draft'); start; ROWS=()
rm -f "$SC_TMP_BASE/smart-compact-round"
: > "$CC/cs-noop"
now=$(date +%s); seq_set "wait $((now + 5)) $((now + 4))" "switch 2" "switch 2" "switch 2"
unsure_off
for ((i = 0; i < 100; i++)); do grep -q '^wait' "$STUB_SEQ" || break; sleep 0.1; done
sleep 0.5; hw_state phase=queued
bw_done
ck unsure-fallback-new-flow "keys=C-s switched= queued forced" "keys=$(keys) switched=$(switched) $(hw phase) $(hw kind)"

# ---- a /smart-compact-resume while the follower waits survives the rollback of a /compact that cannot go in ----
# (from paused: the start used the pause flag up and set suppress; the resume clears both, and paused goes on as
# stopped, as the resume itself does with a paused)
[ "${#BW_PIDS[@]}" = 0 ] || kill "${BW_PIDS[@]}" 2>/dev/null
reset; cc_reset 'my draft'; unsure_on; seq_set "switch 2" "switch 2" "switch 2"
printf 'phase=paused\nkind=planned\nphase_at=%s\npause=1\npause_obs=k 1 2\nsuppress=0\n' "$(date +%s)" > "$SDIR/smart-compact-state"
send PreToolUse --arg tool_name Bash
BW="$(hw box_wait_pid)"; BW_PIDS+=("$BW")
ck unsure-resume-started "queued forced pause=0 suppress=1" "$(hw phase) $(hw kind) pause=$(hw pause) suppress=$(hw suppress)"
send UserPromptSubmit --arg prompt /smart-compact-resume
: > "$CC/cs-noop"; unsure_off; bw_done
ck unsure-resume-kept "stopped planned pause=0 suppress=0" "$(hw phase) $(hw kind) pause=$(hw pause) suppress=$(hw suppress)"
# with no word of the user's meanwhile, the rollback puts back what the start changed (pause, suppress, paused)
[ "${#BW_PIDS[@]}" = 0 ] || kill "${BW_PIDS[@]}" 2>/dev/null
reset; cc_reset 'my draft'; unsure_on; seq_set "switch 2" "switch 2" "switch 2"
printf 'phase=paused\nkind=planned\nphase_at=%s\npause=1\npause_obs=k 1 2\nsuppress=0\n' "$(date +%s)" > "$SDIR/smart-compact-state"
send PreToolUse --arg tool_name Bash
BW="$(hw box_wait_pid)"; BW_PIDS+=("$BW")
: > "$CC/cs-noop"; unsure_off; bw_done
ck unsure-rollback-paused "paused planned pause=1 suppress=0" "$(hw phase) $(hw kind) pause=$(hw pause) suppress=$(hw suppress)"

# ---- the hook does not wait for the follower and does not share its output with it ----
# (the hook's stdout and stderr go into a pipe: a follower that held either would keep the pipe open, and the
# command substitution would wait for it, here until the timeout)
[ "${#BW_PIDS[@]}" = 0 ] || kill "${BW_PIDS[@]}" 2>/dev/null
reset; cc_reset; unsure_on; seq_set "switch 2"
jq -n --arg tp "$TP" '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: "PreToolUse", tool_name: "Bash"}' > "$T/in"
got="$(timeout 10 bash -c '"$1" < "$2" 2>&1 | cat' _ "$T/hooks/smart-compact.sh" "$T/in")"; rc=$?
BW="$(hw box_wait_pid)"; BW_PIDS+=("$BW")
ck unsure-detached "rc=0 out=$(ctx PreToolUse) follower=alive" "rc=$rc out=$got follower=$(alive "$BW")"
ck unsure-follower-own-group "yes" "$(case "$BW" in ''|0) false ;; esac && [ "$(ps -o pgid= -p "$BW" | tr -d ' ')" = "$BW" ] && echo yes || echo "no: $(ps -o pid=,pgid= -p "$BW")")"

# ---- the /compact cannot go in: the phase goes back, the switch is direct (as __forced_start does in the hook) ----
ROWS=('my draft'); EXTRA=2 start; ROWS=()
: > "$CC/cs-noop"
unsure_off; bw_done
ck unsure-fail-keys "C-s" "$(keys)"
ck unsure-fail-switched "cswap switch 2" "$(switched)"
ck unsure-fail-state "standby kind= box_wait_pid=0 draft=<none>" "$(hw phase) kind=$(hw kind) box_wait_pid=$(hw box_wait_pid) draft=$(draft_file)"

# ---- tmux's copy mode (#147): the start waits as on an unreadable box until the user is idle in it ----
# (the copy mode values are the copy-mode knob's text; SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC is 1 s here)
copy_start() {
  [ "${#BW_PIDS[@]}" = 0 ] || kill "${BW_PIDS[@]}" 2>/dev/null
  reset; cc_reset "$@"; echo 'copy-mode|0|2|27|0||||' > "$CC/copy-mode"; cc_draw; seq_set "switch 2"
  SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=1 send PreToolUse --arg tool_name Bash
  BW="$(hw box_wait_pid)"
  case "$BW" in ''|0) ;; *) BW_PIDS+=("$BW") ;; esac
}
mode_is() { [ -e "$CC/copy-mode" ] && echo still || echo gone; }
copy_start
ck copy-mode-waits "cancels=0 keys= phase=queued follower=alive mode=still" \
  "cancels=$(cancels) keys=$(keys) phase=$(hw phase) follower=$(alive "$BW") mode=$(mode_is)"
ck copy-mode-waits-out "$(ctx PreToolUse)" "$(out)"
# the user keeps moving the cursor and selecting, a change every 0.5 s for 2.5 s: no cancel, nothing typed
for v in 'copy-mode|0|3|27|0||||' 'copy-mode|0|3|26|0||||' 'copy-mode|0|3|26|1|3|26|3|26' 'copy-mode|0|8|25|1|3|26|8|25' 'copy-mode|0|8|25|0||||'; do
  sleep 0.5; echo "$v" > "$CC/copy-mode"; cc_draw
done
sleep 0.5
ck copy-mode-active-no-cancel "cancels=0 keys= follower=alive mode=still" "cancels=$(cancels) keys=$(keys) follower=$(alive "$BW") mode=$(mode_is)"
# then nothing changes: the idle time after the last change, one cancel and the /compact
bw_done
ck copy-mode-idle-left "cancels=1 keys=/compact${NL}<CR> phase=queued box_wait_pid=0 mode=gone" \
  "cancels=$(cancels) keys=$(keys) phase=$(hw phase) box_wait_pid=$(hw box_wait_pid) mode=$(mode_is)"
ck copy-mode-timer-dropped "gone" "$([ -e "$SDIR/smart-compact-copy-mode" ] && echo kept || echo gone)"
# a draft: Ctrl+S once copy mode is left
copy_start 'my draft'
bw_done
ck copy-mode-draft "cancels=1 keys=C-s${NL}/compact${NL}<CR> stash=my draft box_wait_pid=0" "cancels=$(cancels) keys=$(keys) stash=$(cc_stash) box_wait_pid=$(hw box_wait_pid)"
# the user leaves copy mode: the next look goes on, no cancel
copy_start
sleep 0.3; rm -f "$CC/copy-mode"; cc_draw; bw_done
ck copy-mode-user-left "cancels=0 keys=/compact${NL}<CR> box_wait_pid=0" "cancels=$(cancels) keys=$(keys) box_wait_pid=$(hw box_wait_pid)"

# (round 2, M3) copy mode right after the start's Ctrl+S: the wait for an empty box stops at the copy mode limit and the
# box is left to a follower (no direct switch); once copy mode is left the follower types /compact
[ "${#BW_PIDS[@]}" = 0 ] || kill "${BW_PIDS[@]}" 2>/dev/null
reset; cc_reset 'my draft'; seq_set "switch 2" "switch 2" "switch 2"
printf '%s\n' "grep -q 'send-keys -t %3 C-s' '$FAKE_LOG' && [ ! -e '$CC/copied' ] && { : > '$CC/copied'; echo 'copy-mode|0|2|27|0||||' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; true" > "$CC/on-capture"
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 send PreToolUse --arg tool_name Bash
BW="$(hw box_wait_pid)"; case "$BW" in ''|0) ;; *) BW_PIDS+=("$BW") ;; esac
ck copy-mode-stash-cap-waits "switched= phase=queued follower=alive" "switched=$(switched) phase=$(hw phase) follower=$(alive "$BW")"
rm -f "$CC/on-capture" "$CC/copy-mode"; cc_draw; bw_done
ck copy-mode-stash-cap-compact "keys=C-s${NL}/compact${NL}<CR> switched=" "keys=$(keys) switched=$(switched)"
# (round 3, N2) the Ctrl+S had stashed the draft: the follower's empty box keeps the stash's copy for after the compact
ck copy-mode-stash-cap-backup "mode=stash${NL}readable=1${NL}my draft" "$(draft_file | grep -v '^round=')"
# (round 2, M4) the claim after a send given up in copy mode takes the place this flow's own pid may still hold
reset; hw_state phase=queued box_wait_pid=0
got="$(bash -c '. "$1"; SDIR="$2" STATE_FILE="$2/smart-compact-state" LOCK="$2/smart-compact-state.lock"
  sed -i "s/^box_wait_pid=.*/box_wait_pid=$$/" "$STATE_FILE"; __forced_box_wait_claim && echo claimed || echo failed' _ "$T/hooks/smart-compact-forced.sh" "$SDIR")"
ck copy-mode-claim-own-pid "claimed" "$got"

# (round 3, Codex P2-1) the follower could not be handed the box after a send given up in copy mode: the start goes
# back from queued or from stopping (box_wait_pid 0 or this flow's own), the blocked prompt dropped, rc 1 (direct switch);
# a start that cannot be put back switches nothing (rc 0) and keeps the prompt, with a note
hof() {  # <phase> [readonly]: __forced_copy_handover_failed on a fresh forced start in <phase>
  reset; hw_state "phase=$1" interrupted=1 box_wait_pid=0; printf 'p' > "$SDIR/smart-compact-prompt"
  bash -c '. "$1"; SDIR="$2" STATE_FILE="$2/smart-compact-state" LOCK="$2/smart-compact-state.lock" PROMPT_FILE="$2/smart-compact-prompt" PROMPT_IMAGES_FILE="$2/x"
    o_phase=standby o_kind= o_at=0 o_pend= o_woken=0 o_pause=0 o_sup=0 o_skey= o_swin= o_sres=0 o_sp=0 o_int=0 o_pc=0 n_flags="0|0|||0" kind="${KIND:-main}"
    sed -i "s/^box_wait_pid=.*/box_wait_pid=$$/" "$STATE_FILE"
    [ "${3:-}" != readonly ] || { chmod 555 "$SDIR"; chmod 444 "$STATE_FILE"; }
    __forced_copy_handover_failed; echo "rc=$?"' _ "$T/hooks/smart-compact-forced.sh" "$SDIR" "${2:-}" 2>"$T/hof.err"
  chmod 755 "$SDIR" 2>/dev/null; chmod 644 "$SDIR/smart-compact-state" 2>/dev/null
}
got="$(hof queued)"
ck copy-handover-failed-queued "rc=1 standby prompt=gone" "$got $(hw phase) prompt=$([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo gone)"
got="$(hof stopping)"
ck copy-handover-failed-stopping "rc=1 standby prompt=gone" "$got $(hw phase) prompt=$([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo gone)"
got="$(hof queued readonly)"
ck copy-handover-failed-unwritable "rc=0 queued prompt=kept note=yes" "$got $(hw phase) prompt=$([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo gone) note=$(grep -q 'not switching' "$T/hof.err" && echo yes || echo no)"
# (round 4, m1) started by the prompt itself: that prompt was not blocked, so its copy goes (no resubmit after a compact);
# here the start cannot be put back because another compact took the flow over (compacting)
got="$(KIND=prompt hof compacting)"
ck copy-handover-failed-unwritable-prompt "rc=0 prompt=gone" "$got prompt=$([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo gone)"
# (round 4, Codex P2-2) the follower itself cannot start (or take over box_wait_pid): the same rule in __forced_follow_box,
# the real caller (the spawn made to fail): put back -> 1 (switch), prompt gone; cannot be put back -> 2 (no switch)
hfb() {  # [readonly]: __forced_follow_box with a spawn that prints no pid, on a queued start holding box_wait_pid
  reset; hw_state phase=queued interrupted=1 box_wait_pid=0; printf 'p' > "$SDIR/smart-compact-prompt"
  bash -c '. "$1"; SDIR="$2" STATE_FILE="$2/smart-compact-state" LOCK="$2/smart-compact-state.lock" PROMPT_FILE="$2/smart-compact-prompt" PROMPT_IMAGES_FILE="$2/x"
    o_phase=standby o_kind= o_at=0 o_pend= o_woken=0 o_pause=0 o_sup=0 o_skey= o_swin= o_sres=0 o_sp=0 o_int=0 o_pc=0 n_flags="0|0|||0" kind=main
    sed -i "s/^box_wait_pid=.*/box_wait_pid=$$/" "$STATE_FILE"
    __forced_spawn_box_wait() { :; }
    [ "${3:-}" != readonly ] || { chmod 555 "$SDIR"; chmod 444 "$STATE_FILE"; }
    __forced_follow_box tmux s %3; echo "rc=$?"' _ "$T/hooks/smart-compact-forced.sh" "$SDIR" "${1:-}" 2>"$T/hfb.err"
  chmod 755 "$SDIR" 2>/dev/null; chmod 644 "$SDIR/smart-compact-state" 2>/dev/null
}
got="$(hfb)"
ck follow-box-failed-undone "rc=1 standby prompt=gone" "$got $(hw phase) prompt=$([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo gone)"
got="$(hfb readonly)"
ck follow-box-failed-not-undone "rc=2 queued prompt=kept note=yes" "$got $(hw phase) prompt=$([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo gone) note=$(grep -q 'not switching' "$T/hfb.err" && echo yes || echo no)"
# (round 4, m2) a follower whose /compact could not go in keeps the stash's copy it kept for an empty box
reset; hw_state phase=queued; printf 'mode=stash\nreadable=1\nmy draft\n' > "$SDIR/smart-compact-draft"
bash -c '. "$1"; SDIR="$2" STATE_FILE="$2/smart-compact-state" LOCK="$2/smart-compact-state.lock" PROMPT_FILE="$2/p" PROMPT_IMAGES_FILE="$2/x" DRAFT_FILE="$2/smart-compact-draft"
  BOX_PLAN=none; __forced_sent 2 999999' _ "$T/hooks/smart-compact-forced.sh" "$SDIR" 2>/dev/null
ck sent-failed-keeps-stash-copy "mode=stash" "$(head -n1 "$SDIR/smart-compact-draft" 2>/dev/null)"

# ---- no tmux: the direct switch, as before ----
reset; cc_reset; unsure_on; seq_set "switch 2" "switch 2" "switch 2"
(unset TMUX TMUX_PANE; send PreToolUse --arg tool_name Bash)
ck unsure-no-mux "switched=cswap switch 2 keys= phase=standby follower=none log=none" \
  "switched=$(switched) keys=$(keys) phase=$(ph="$(hw phase)"; echo "${ph:-standby}") follower=$(alive "$(hw box_wait_pid)") log=$([ -e "$LOG" ] && echo some || echo none)"

# ---- the round: the session is waited for, and another session's compact does not switch ----
# (sess1 is a live session of the roll call: busy, a context above the threshold, a send target)
export SMART_COMPACT_SESSIONS_DIR="$T/sessions" SMART_COMPACT_PROJECTS_DIR="$T/projects"
mkdir -p "$T/sessions" "$T/projects/-tmp-proj"
sleep 300 & LP=$!
lps="$(s="$(cat "/proc/$LP/stat")"; s="${s##*) }"; set -- $s; echo "${20}")"
printf '{"pid":%s,"sessionId":"sess1","cwd":"/tmp/proj","procStart":"%s","entrypoint":"cli","status":"busy"}\n' "$LP" "$lps" > "$T/sessions/$LP.json"
printf '{"type":"assistant","isSidechain":false,"timestamp":"%s","message":{"usage":{"input_tokens":210000}}}\n' \
  "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" > "$TP"
[ "${#BW_PIDS[@]}" = 0 ] || kill "${BW_PIDS[@]}" 2>/dev/null
# (the helper names account 2 three times: the old direct switch would have used the next two, so it would
# have switched here; the flow leaves both to another session's gate below)
reset; cc_reset; unsure_on; seq_set "switch 2" "switch 2" "switch 2"
printf 'mux=tmux %s %%3\n' "$T/sock" > "$SDIR/smart-compact-state"
send PreToolUse --arg tool_name Bash
BW="$(hw box_wait_pid)"; BW_PIDS+=("$BW")
BOARD="$SC_TMP_BASE/smart-compact-round"
ck unsure-round-board "board=yes skipped=0 queued switched=" "board=$([ -e "$BOARD" ] && echo yes || echo no) skipped=$(grep -c '^session sess1 skipped' "$BOARD" 2>/dev/null) $(hw phase) switched=$(switched)"
got="$(SMART_COMPACT_SELF=sidB bash -c 'SMART_COMPACT_HELPERS="$1" . "$2"; __round_waiting "$(date +%s)"' _ "$T/smart-compact-common.sh" "$SRC/smart-compact")"
ck unsure-round-waited-for "sess1" "$got"
# another session's gate, once its own compact is done: sess1 still has to compact, so it waits (the abort ends
# the wait at its first sleep) and switches nothing
SMART_COMPACT_SELF=sidB SMART_COMPACT_ROUND_POLL_SEC=0.1 bash -c '. "$1"; __no() { return 1; }; __gate __no' _ "$T/smart-compact-common.sh" 2>/dev/null; rc=$?
ck unsure-round-no-switch "rc=4 switched=" "rc=$rc switched=$(switched)"
# it counts as a working session (#127): idle sessions wait for it to start compacting before they are nudged
got="$(SMART_COMPACT_SELF=sidB bash -c '. "$1"; now=$(date +%s); d="$(__round_waiting_detail "$now")"; s="$(__sessions_scan)"
  __round_nudge_held "$now" "$d" "$s" sidB && echo held || echo free' _ "$T/smart-compact-common.sh")"
ck unsure-round-nudge-held "held" "$got"
# the follower's direct switch (a /compact that could not go in, rolled back) waits for an account; meanwhile a new
# forced flow of the session starts a round and is queued. When the old gate gets its switch answer it stops before
# it touches that board: no `skipped` for the session, so another session still waits for the new flow's compact
[ "${#BW_PIDS[@]}" = 0 ] || kill "${BW_PIDS[@]}" 2>/dev/null
reset; cc_reset 'my draft'; unsure_on; seq_set "switch 2"
printf 'mux=tmux %s %%3\n' "$T/sock" > "$SDIR/smart-compact-state"
send PreToolUse --arg tool_name Bash
BW="$(hw box_wait_pid)"; BW_PIDS+=("$BW")
rm -f "$BOARD"
: > "$CC/cs-noop"
now=$(date +%s); seq_set "wait $((now + 5)) $((now + 4))" "switch 2" "switch 2" "switch 2"
unsure_off
for ((i = 0; i < 100; i++)); do grep -q '^wait' "$STUB_SEQ" || break; sleep 0.1; done
sleep 0.5
printf 'started %s\n' "$(date +%s)" > "$BOARD"; hw_state phase=queued "mux=tmux $T/sock %3"
bw_done
ck unsure-fallback-board-untouched "switched= skipped=0 switching=0" \
  "switched=$(switched) skipped=$(grep -c '^session sess1 skipped' "$BOARD" 2>/dev/null) switching=$(grep -c '^switching ' "$BOARD" 2>/dev/null)"
got="$(SMART_COMPACT_SELF=sidB bash -c 'SMART_COMPACT_HELPERS="$1" . "$2"; __round_waiting "$(date +%s)"' _ "$T/smart-compact-common.sh" "$SRC/smart-compact")"
ck unsure-fallback-new-flow-waited-for "sess1" "$got"
kill "$LP" 2>/dev/null
unset SMART_COMPACT_SESSIONS_DIR SMART_COMPACT_PROJECTS_DIR
rm -f "$TP"

exit $fail
