#!/usr/bin/env bash
# Rows for the forced flow's start on an input box it cannot read (unsure, #116): the flow starts all the
# same (queued, the stop request goes out) but types no /compact; a follower looks at the box every
# SMART_COMPACT_BOX_POLL_SEC and types /compact once it can be read, the way __hw_start would have.
# The box is tests/lib/cc-box.sh's model; tmux's copy mode (its copy-mode knob) is what makes it unsure.
# Usage: smart-compact-forced-unsure.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/draft-hook.sh"
LOG="$SDIR/smart-compact-restore.log"
NOW=$(date +%s)
ctx() { printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"%s"}}' "$1" "$STOP"; }
unsure_on() { : > "$CC/copy-mode"; cc_draw; }
unsure_off() { rm -f "$CC/copy-mode"; cc_draw; }
alive() { case "${1:-}" in ''|0) echo none ;; *) kill -0 "$1" 2>/dev/null && echo alive || echo dead ;; esac; }
# bw_done: waits (up to 20 s, a guard: a passing follower ends sooner) for the follower's last line
bw_done() {
  local i
  for ((i = 0; i < 200; i++)); do grep -q 'box follower done' "$LOG" 2>/dev/null && return 0; sleep 0.1; done
  echo "box follower never finished: $(cat "$LOG" 2>/dev/null)"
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

# a draft in the box once it can be read: stashed first (Ctrl+S), then /compact, the draft file as __hw_start writes it
ROWS=('my draft'); start; ROWS=()
ck unsure-draft-waits "keys= phase=queued" "keys=$(keys) phase=$(hw phase)"
unsure_off; bw_done
ck unsure-draft-compact "C-s${NL}/compact${NL}<CR>" "$(keys)"
ck unsure-draft-file "mode=stash${NL}readable=1${NL}my draft" "$(draft_file)"
ck unsure-draft-stashed "my draft" "$(cc_stash)"

# a dialog after the copy mode: still waited out, no key until it is gone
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
disp() { bash -c '. "$1"; __phase_display "$2" "$(date +%s)"' _ "$T/common-helpers.sh" "$SDIR"; }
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
IC_CLAUDE_PID=$CP start
kill "$CP"; wait "$CP" 2>/dev/null
bw_done
ck unsure-claude-gone "keys= dead" "keys=$(keys) $(alive "$BW")"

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

# ---- the /compact cannot go in: the phase goes back, the switch is direct (as __hw_start does in the hook) ----
ROWS=('my draft'); EXTRA=2 start; ROWS=()
: > "$CC/cs-noop"
unsure_off; bw_done
ck unsure-fail-keys "C-s" "$(keys)"
ck unsure-fail-switched "cswap switch 2" "$(switched)"
ck unsure-fail-state "standby kind= box_wait_pid=0 draft=<none>" "$(hw phase) kind=$(hw kind) box_wait_pid=$(hw box_wait_pid) draft=$(draft_file)"

# ---- no tmux or screen: the direct switch, as before ----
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
BOARD="$IC_TMP_BASE/smart-compact-round"
ck unsure-round-board "board=yes skipped=0 queued switched=" "board=$([ -e "$BOARD" ] && echo yes || echo no) skipped=$(grep -c '^session sess1 skipped' "$BOARD" 2>/dev/null) $(hw phase) switched=$(switched)"
got="$(SMART_COMPACT_SELF=sidB bash -c '. "$1"; __round_waiting "$(date +%s)"' _ "$T/common-helpers.sh")"
ck unsure-round-waited-for "sess1" "$got"
# another session's gate, once its own compact is done: sess1 still has to compact, so it waits (the abort ends
# the wait at its first sleep) and switches nothing
SMART_COMPACT_SELF=sidB SMART_COMPACT_ROUND_POLL_SEC=0.1 bash -c '. "$1"; __no() { return 1; }; __gate __no' _ "$T/common-helpers.sh" 2>/dev/null; rc=$?
ck unsure-round-no-switch "rc=4 switched=" "rc=$rc switched=$(switched)"
kill "$LP" 2>/dev/null
unset SMART_COMPACT_SESSIONS_DIR SMART_COMPACT_PROJECTS_DIR
rm -f "$TP"

exit $fail
