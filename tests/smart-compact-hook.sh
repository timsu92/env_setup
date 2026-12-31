#!/usr/bin/env bash
# Tests for hooks/smart-compact.sh, the one entry hook that runs the planned and
# the forced flow as parallel child processes and merges their output.
# Usage: smart-compact-hook.sh
#
# The first part puts the entry and the library in a temp dir next to two FAKE
# flow scripts (smart-compact-planned.sh, smart-compact-forced.sh). A fake flow
# is the entry's external collaborator, like tests/fakes/tmux: it logs that it
# ran, saves the stdin it got, prints $FAKE_<FLOW>_OUT, exits $FAKE_<FLOW>_RC and
# can sleep so a row can send a signal. The contract under test is the one the
# entry has with Claude Code: which flows run for an event, what reaches stdout,
# the exit code and the signals. The second part runs the real flows.
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
KILLS=()
trap 'kill "${KILLS[@]}" 2>/dev/null; pkill -P $$ 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
# every temp file the entry makes lands here, so a row can check it cleaned up
mkdir -p "$T/tmp"; export TMPDIR="$T/tmp"

ck() { if [ "$2" = "$3" ]; then pass "$1" "$2"; else bad "$1" "$2" "got '$3'"; fi; }

# ---- part 1: the entry against fake flows ----
FAKE="$T/fake"
mkdir -p "$FAKE/hooks"
cp "$SRC/hooks/smart-compact.sh" "$FAKE/hooks/smart-compact.sh" 2>/dev/null
cp "$SRC/common-helpers.sh" "$SRC"/smart-compact-*.sh "$FAKE/"
for f in planned forced; do
  cat > "$FAKE/hooks/smart-compact-$f.sh" <<'FAKEFLOW'
#!/usr/bin/env bash
n="$(basename "$0" .sh)"; n="${n#smart-compact-}"
u="${n^^}"
cat > "$FAKE_DIR/stdin-$n"
printf '%s ran\n' "$n" >> "$FAKE_DIR/log"
printf '%s' "$$" > "$FAKE_DIR/pid-$n"
printf '%s' "${SMART_COMPACT_SKIP_AT_WORK-}" > "$FAKE_DIR/at-work-$n"
if [ "$n" = forced ]; then
  p="$(cat "$FAKE_DIR/pid-planned" 2>/dev/null)"
  if [ -z "$p" ]; then echo none; elif [ -d "/proc/$p" ]; then echo runs; else echo over; fi > "$FAKE_DIR/planned-then"
fi
o="FAKE_${u}_OUT" rc="FAKE_${u}_RC" sl="FAKE_${u}_SLEEP" sr="FAKE_${u}_SIGRC"
printf '%s' "${!o-}"
# the entry's rc file, like the real flows: the exit code on the way out, or FAKE_<FLOW>_RCFILE in its
# place (none: no file at all, like a flow that was killed before its EXIT trap could run)
rf="FAKE_${u}_RCFILE"
if [ -n "${SMART_COMPACT_RC_FILE-}" ] && [ "${!rf-}" != none ]; then
  trap 'c=$?; printf "%s\n" "${!rf:-$c}" > "$SMART_COMPACT_RC_FILE"' EXIT
fi
# FAKE_<FLOW>_KILLPARENT=<signal>: signal the entry and end at once, so the signal and the exit race
kp="FAKE_${u}_KILLPARENT"
if [ -n "${!kp-}" ]; then trap '' TERM HUP; kill -s "${!kp}" "$PPID"; fi
if [ -n "${!sl-}" ]; then
  # a flow's own signal handler: log it, take a moment to finish, exit with its own code
  trap 'printf "%s got signal\n" "$n" >> "$FAKE_DIR/log"; sleep 0.5; printf "%s finished\n" "$n" >> "$FAKE_DIR/log"; exit "${!sr:-1}"' TERM HUP
  printf '%s ready\n' "$n" >> "$FAKE_DIR/log"
  sleep "${!sl}" & wait $!
fi
exit "${!rc:-0}"
FAKEFLOW
done
chmod +x "$FAKE"/hooks/*.sh 2>/dev/null
export FAKE_DIR="$FAKE"
ENTRY="$FAKE/hooks/smart-compact.sh"

evj() { printf '{"hook_event_name":"%s","session_id":"s1"}' "$1"; }
# run <stdin text>: the entry once; RC, stdout in $T/out, stderr in $T/err, the fakes' trace in $FAKE/log
run() {
  rm -f "$FAKE"/log "$FAKE"/stdin-* "$FAKE"/pid-*; : > "$FAKE/log"
  printf '%s' "$1" | "$ENTRY" >"$T/out" 2>"$T/err"; RC=$?
}
ran() { sort "$FAKE/log" | tr '\n' ' '; }
# fresh_env: clears every knob of the fake flows (FAKE_PLANNED_*, FAKE_FORCED_*), new ones included;
# FAKE_DIR, FAKE_LOG and FAKE_PANE_PID stay
fresh_env() { local v; for v in ${!FAKE_PLANNED_@} ${!FAKE_FORCED_@}; do unset "$v"; done; }
# same_bytes <name> <expected bytes> : $T/out equals them exactly
same_bytes() {
  printf '%s' "$2" > "$T/exp"
  if cmp -s "$T/exp" "$T/out"; then pass "$1" "bytes equal"; else bad "$1" "stdout bytes" "$(od -c "$T/out" | head -5)"; fi
}

# dispatch: PreToolUse only forced, Notification only planned, everything else both
fresh_env
run "$(evj PreToolUse)";   ck "disp-PreToolUse" "forced ran " "$(ran)"
run "$(evj Notification)"; ck "disp-Notification" "planned ran " "$(ran)"
for ev in UserPromptSubmit PostToolUse Stop PreCompact PostCompact SessionStart; do
  run "$(evj "$ev")"; ck "disp-$ev" "forced ran planned ran " "$(ran)"
done
run '{}';                  ck "disp-no-event" "forced ran planned ran " "$(ran)"
run '{"hook_event_name":"SomethingNew"}'; ck "disp-unknown-event" "forced ran planned ran " "$(ran)"
run 'not json at all';     ck "disp-garbage-input" "forced ran planned ran " "$(ran)"
run '';                    ck "disp-empty-input" "forced ran planned ran " "$(ran)"

# stdin: both flows read the very same bytes the entry got
IN='{"hook_event_name":"UserPromptSubmit","prompt":"héllo 繼續 \"q\"\\n","n":[1,2]}'
run "$IN"
ck "stdin-planned" "$IN" "$(cat "$FAKE/stdin-planned")"
ck "stdin-forced" "$IN" "$(cat "$FAKE/stdin-forced")"
run "$IN"$'\n\n'   # trailing newlines survive too
ck "stdin-bytes" "$(printf '%s' "$IN"$'\n\n' | od -c)" "$(od -c "$FAKE/stdin-forced")"
run "$(evj PreToolUse)"
ck "stdin-forced-only" "$(evj PreToolUse)" "$(cat "$FAKE/stdin-forced")"
ck "stdin-planned-absent" "absent" "$([ -e "$FAKE/stdin-planned" ] && echo present || echo absent)"

# stdout: the flows' text is what the entry prints
CTX_F='{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"FORCED TEXT 停下"}}'
CTX_P='{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"PLANNED TEXT 暫停"}}'
MERGED='{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"FORCED TEXT 停下\n\nPLANNED TEXT 暫停"}}'
PTU="$(evj PostToolUse)"

# both print a context JSON: one JSON object, forced text first
FAKE_FORCED_OUT="$CTX_F"$'\n' FAKE_PLANNED_OUT="$CTX_P"$'\n' run "$PTU"
same_bytes "merge-both-bytes" "$MERGED"$'\n'
ck "merge-both-one-line" "1" "$(wc -l < "$T/out" | tr -d ' ')"
ck "merge-both-valid-json" "FORCED TEXT 停下

PLANNED TEXT 暫停" "$(jq -r '.hookSpecificOutput.additionalContext' "$T/out")"
ck "merge-both-quiet" "rc=0 err=" "rc=$RC err=$(cat "$T/err")"
# forced is the base: its other keys stay, and the order of the inputs does not matter for which one is the base
FAKE_FORCED_OUT='{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"F"},"extra":1}'$'\n' \
  FAKE_PLANNED_OUT='{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"P"},"other":2}'$'\n' run "$PTU"
same_bytes "merge-forced-is-base" '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"F\n\nP"},"extra":1}'$'\n'
# a text with quotes and a backslash survives the merge
FAKE_FORCED_OUT='{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"a \"q\" \\ b"}}'$'\n' \
  FAKE_PLANNED_OUT='{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"c"}}'$'\n' run "$PTU"
same_bytes "merge-escapes" '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"a \"q\" \\ b\n\nc"}}'$'\n'

# only one side prints: its bytes untouched (no re-serialising)
ODD_F='{ "hookSpecificOutput" : { "additionalContext":"x", "hookEventName":"PostToolUse" } }'   # no trailing newline, odd spacing, key order
FAKE_FORCED_OUT="$ODD_F" run "$PTU";   same_bytes "only-forced-bytes" "$ODD_F"
ODD_P=$'{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"y"}}\n\n'
FAKE_PLANNED_OUT="$ODD_P" run "$PTU";  same_bytes "only-planned-bytes" "$ODD_P"
FAKE_FORCED_OUT=$'plain text, not json\n' run "$PTU"; same_bytes "only-forced-nonjson" $'plain text, not json\n'
ck "only-one-quiet" "" "$(cat "$T/err")"
# an event with one flow prints that flow's bytes too
FAKE_FORCED_OUT="$ODD_F" run "$(evj PreToolUse)"; same_bytes "pre-tool-use-bytes" "$ODD_F"
FAKE_PLANNED_OUT="$ODD_P" run "$(evj Notification)"; same_bytes "notification-bytes" "$ODD_P"
FAKE_PLANNED_OUT="$ODD_P" FAKE_FORCED_OUT="$ODD_F" run "$(evj PreToolUse)"; same_bytes "pre-tool-use-no-planned" "$ODD_F"

# both print but they cannot be merged: forced only, planned dropped with one note, a block stays whole
BLOCK='{"decision":"block","reason":"blocked 原因"}'
DROP='smart-compact: dropped planned output'
FAKE_FORCED_OUT="$BLOCK"$'\n' FAKE_PLANNED_OUT="$CTX_P"$'\n' run "$(evj UserPromptSubmit)"
same_bytes "drop-forced-block" "$BLOCK"$'\n'
ck "drop-forced-block-note" "1" "$(grep -cx "$DROP" "$T/err")"
FAKE_FORCED_OUT="$CTX_F"$'\n' FAKE_PLANNED_OUT='{"systemMessage":"smart-compact: tmux mode"}'$'\n' run "$PTU"
same_bytes "drop-no-additionalContext" "$CTX_F"$'\n'
ck "drop-no-additionalContext-note" "1" "$(grep -cx "$DROP" "$T/err")"
FAKE_FORCED_OUT="$CTX_F"$'\n' FAKE_PLANNED_OUT="$CTX_P"$'\n'"$CTX_P"$'\n' run "$PTU"
same_bytes "drop-two-documents" "$CTX_F"$'\n'
ck "drop-two-documents-note" "1" "$(grep -cx "$DROP" "$T/err")"
FAKE_FORCED_OUT=$'not json\n' FAKE_PLANNED_OUT="$CTX_P"$'\n' run "$PTU"
same_bytes "drop-forced-nonjson" $'not json\n'
FAKE_FORCED_OUT="$CTX_F"$'\n' FAKE_PLANNED_OUT=$'not json\n' run "$PTU"
same_bytes "drop-planned-nonjson" "$CTX_F"$'\n'
FAKE_FORCED_OUT='{"hookSpecificOutput":{"additionalContext":5}}'$'\n' FAKE_PLANNED_OUT="$CTX_P"$'\n' run "$PTU"
same_bytes "drop-context-not-text" '{"hookSpecificOutput":{"additionalContext":5}}'$'\n'

# exit code: forced's when it is not 0, else planned's; one flow = that flow's
for combo in "0 0 0" "1 0 1" "0 2 2" "1 2 2" "3 0 3" "0 1 1"; do
  read -r prc frc want <<< "$combo"
  FAKE_PLANNED_RC=$prc FAKE_FORCED_RC=$frc run "$PTU"
  ck "rc-planned$prc-forced$frc" "$want" "$RC"
done
FAKE_FORCED_RC=1 run "$(evj PreToolUse)";    ck "rc-pretooluse-forced1" "1" "$RC"
FAKE_PLANNED_RC=1 run "$(evj PreToolUse)";   ck "rc-pretooluse-planned-not-run" "0" "$RC"
FAKE_PLANNED_RC=1 run "$(evj Notification)"; ck "rc-notification-planned1" "1" "$RC"
FAKE_FORCED_RC=1 run "$(evj Notification)";  ck "rc-notification-forced-not-run" "0" "$RC"
# the code a flow wrote to its rc file wins over the one `wait` reports (the file is what the flow chose)
FAKE_PLANNED_RCFILE=9 run "$(evj Notification)"; ck "rc-file-wins-planned" "9" "$RC"
FAKE_FORCED_RCFILE=8 run "$(evj PreToolUse)";    ck "rc-file-wins-forced" "8" "$RC"
# no rc file (the flow died before its EXIT trap, e.g. SIGKILL, or a fatal signal it does not trap): the
# code `wait` reports, and nothing about the missing file on stderr
FAKE_PLANNED_RCFILE=none FAKE_PLANNED_RC=6 run "$(evj Notification)"
ck "rc-file-missing-planned" "rc=6 err=" "rc=$RC err=$(cat "$T/err")"
FAKE_FORCED_RCFILE=none FAKE_FORCED_RC=4 FAKE_PLANNED_RC=2 run "$(evj Stop)"
ck "rc-file-missing-forced" "rc=4 err=" "rc=$RC err=$(cat "$T/err")"
# the rc does not hide the output
FAKE_FORCED_RC=1 FAKE_FORCED_OUT="$CTX_F"$'\n' FAKE_PLANNED_OUT="$CTX_P"$'\n' run "$PTU"
ck "rc-with-merged-output" "rc=1 $MERGED" "rc=$RC $(cat "$T/out")"

# the temp files are gone afterwards
ck "tmp-clean" "" "$(ls -A "$T/tmp")"

# signals: TERM and HUP reach both live flows, the entry waits for them, then merges and exits with the rc rule
sigrow() {
  local sig="$1" name="$2" want_rc="$3" i
  rm -f "$FAKE"/log "$FAKE"/stdin-*; : > "$FAKE/log"
  evj PostCompact > "$T/sig.json"
  "$ENTRY" < "$T/sig.json" > "$T/out" 2> "$T/err" & EP=$!
  KILLS+=("$EP")
  for ((i = 0; i < 100; i++)); do [ "$(grep -c ' ready$' "$FAKE/log")" = 2 ] && break; sleep 0.1; done
  kill -s "$sig" "$EP"
  wait "$EP"; RC=$?
  ck "$name-flows" "forced finished forced got signal forced ran forced ready planned finished planned got signal planned ran planned ready " "$(ran)"
  ck "$name-rc" "$want_rc" "$RC"
}
FAKE_PLANNED_SLEEP=30 FAKE_FORCED_SLEEP=30 FAKE_PLANNED_SIGRC=4 FAKE_FORCED_SIGRC=3 sigrow TERM sig-term 3
FAKE_PLANNED_SLEEP=30 FAKE_FORCED_SLEEP=30 FAKE_PLANNED_SIGRC=4 FAKE_FORCED_SIGRC=0 sigrow TERM sig-term-planned-rc 4
FAKE_PLANNED_SLEEP=30 FAKE_FORCED_SLEEP=30 FAKE_PLANNED_SIGRC=1 FAKE_FORCED_SIGRC=1 sigrow HUP sig-hup 1
ck "sig-tmp-clean" "" "$(ls -A "$T/tmp")"
# a flow that ends before the signal is not signalled, and the other one still is
rm -f "$FAKE"/log; : > "$FAKE/log"
FAKE_PLANNED_SLEEP=30 FAKE_PLANNED_SIGRC=7 FAKE_FORCED_RC=0 "$ENTRY" < "$T/sig.json" > "$T/out" 2> "$T/err" & EP=$!
KILLS+=("$EP")
for ((i = 0; i < 100; i++)); do grep -q 'planned ready' "$FAKE/log" && break; sleep 0.1; done
kill -TERM "$EP"; wait "$EP"; RC=$?
ck "sig-one-flow-left" "rc=7 forced ran planned finished planned got signal planned ran planned ready " "rc=$RC $(ran)"

# a flow that already ended gets no signal (its PID may be somebody else's by now): the forced flow ends at
# once, the planned flow sleeps, TERM goes to the entry. A `kill` function sourced through BASH_ENV logs
# every kill the entry makes, because a flow that has ended cannot show a signal in its own log.
rm -f "$FAKE"/log "$FAKE"/pid-* "$T/killlog"; : > "$FAKE/log"
printf 'kill() { printf "%%s\n" "$*" >> "%s"; builtin kill "$@"; }\n' "$T/killlog" > "$T/killenv.sh"
FAKE_PLANNED_SLEEP=30 FAKE_PLANNED_SIGRC=4 BASH_ENV="$T/killenv.sh" "$ENTRY" < "$T/sig.json" > "$T/out" 2> "$T/err" & EP=$!
KILLS+=("$EP")
for ((i = 0; i < 100; i++)); do grep -q 'planned ready' "$FAKE/log" && grep -q 'forced ran' "$FAKE/log" && break; sleep 0.1; done
sleep 0.5   # bash has reaped the forced flow by now
kill -TERM "$EP"; wait "$EP"; RC=$?
ck "sig-ended-flow-planned-told" "rc=4 forced ran planned finished planned got signal planned ran planned ready " "rc=$RC $(ran)"
ck "sig-ended-flow-only-planned-killed" "-s TERM $(cat "$FAKE/pid-planned")" "$(paste -sd'|' "$T/killlog")"
ck "sig-ended-flow-pid-untouched" "0" "$(grep -c "$(cat "$FAKE/pid-forced")" "$T/killlog")"

# TERM that comes in while the input is still being read (before any flow exists): no flow is started, the
# entry exits 143 and removes its temp dir. The entry's own kill calls prove nothing was signalled either.
rm -f "$FAKE"/log "$FAKE"/pid-* "$T/fifo" "$T/killlog"; : > "$FAKE/log"; mkfifo "$T/fifo"
FAKE_PLANNED_SLEEP=30 FAKE_FORCED_SLEEP=30 FAKE_PLANNED_SIGRC=4 FAKE_FORCED_SIGRC=3 BASH_ENV="$T/killenv.sh" "$ENTRY" < "$T/fifo" > "$T/out" 2> "$T/err" & EP=$!
KILLS+=("$EP")
exec 9> "$T/fifo"
for ((i = 0; i < 100; i++)); do pgrep -P "$EP" -x cat >/dev/null && break; sleep 0.1; done
ck "sig-early-entry-in-cat" "yes" "$(pgrep -P "$EP" -x cat >/dev/null && echo yes || echo no)"
kill -TERM "$EP"
evj PostCompact >&9; exec 9>&-
wait "$EP"; RC=$?
ck "sig-early-rc" "143" "$RC"
ck "sig-early-no-flow-started" "" "$(ran)"
ck "sig-early-no-kill" "0" "$(cat "$T/killlog" 2>/dev/null | wc -l)"
ck "sig-early-no-output" "" "$(cat "$T/out" "$T/err")"
ck "sig-early-tmp-clean" "" "$(ls -A "$T/tmp")"

# the rc is the flow's own exit status when a signal races with its exit (30 rounds, the flow signals the
# entry and exits 5 at the same time). `wait` alone reported 0 in about 1 round of 200 (#78), the rc file
# the flow writes is what keeps this at 5
got=""
for ((i = 0; i < 30; i++)); do
  FAKE_PLANNED_KILLPARENT=TERM FAKE_PLANNED_RC=5 run "$(evj Notification)"; got+="$RC "
done
ck "sig-race-rc-is-flows" "$(printf '5 %.0s' $(seq 30))" "$got"
ck "sig-race-tmp-clean" "" "$(ls -A "$T/tmp")"
fresh_env

# a skip sent while the agent was at work: the planned flow is over before the forced one starts.
# skip_env [<marker_up>]: the state for one, sent just after the agent stopped; seen: SMART_COMPACT_SKIP_AT_WORK as the
# planned and the forced flow got it, and what the planned flow was doing when the forced one started
SKIP_TP="$T/projects/-tmp-skip/s1.jsonl" SKIP_DIR="$SC_TMP_BASE/-tmp-skip/s1"
SKIP="$(jq -cn --arg tp "$SKIP_TP" '{hook_event_name: "UserPromptSubmit", session_id: "s1", transcript_path: $tp, prompt: "/smart-compact-skip"}')"
CTX_S='{"systemMessage":"the note","hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"go on"}}'
skip_env() {
  local up; read -r up _ < /proc/uptime
  fresh_env; rm -f "$FAKE"/at-work-* "$FAKE"/planned-then "$FAKE"/pid-*
  mkdir -p "$SKIP_DIR"; printf '%s\n' phase=stopped kind=planned "phase_at=$(date +%s)" "marker_up=${1-${up%%.*}}" > "$SKIP_DIR/smart-compact-state"
}
seen() { printf '%s %s %s' "$(cat "$FAKE/at-work-planned")" "$(cat "$FAKE/at-work-forced" 2>/dev/null || echo -)" "$(cat "$FAKE/planned-then" 2>/dev/null || echo -)"; }
skip_env; FAKE_PLANNED_SLEEP=0.5 FAKE_PLANNED_OUT="$CTX_S" run "$SKIP"
ck "skip-order-goes" "1 1 over" "$(seen)"; same_bytes "skip-order-goes-out" "$CTX_S"
skip_env; FAKE_PLANNED_SLEEP=0.5 FAKE_PLANNED_OUT="$BLOCK" run "$SKIP"
ck "skip-order-blocked" "1 0 over" "$(seen)"; same_bytes "skip-order-blocked-out" "$BLOCK"
# (nothing blocked the prompt, so a turn starts)
skip_env; FAKE_PLANNED_RC=1 run "$SKIP"; ck "skip-order-no-output" "1 1 over rc=1" "$(seen) rc=$RC"
skip_env ''; FAKE_PLANNED_SLEEP=0.5 FAKE_PLANNED_OUT="$BLOCK" run "$SKIP"
ck "skip-order-idle" "0 0 parallel" "$(seen | sed 's/ runs$/ parallel/; s/ none$/ parallel/')"
for combo in "0 0 0" "1 0 1" "0 2 2" "1 2 2"; do
  read -r prc frc want <<< "$combo"
  skip_env; FAKE_PLANNED_OUT="$CTX_S" FAKE_PLANNED_RC=$prc FAKE_FORCED_RC=$frc run "$SKIP"
  ck "skip-order-rc-planned$prc-forced$frc" "$want" "$RC"
done
# a signal goes to the flow that runs, and after one the forced flow, whose gate can wait for hours, is not started
skip_sig() {  # <signal> <flow>: the signal once that flow is up
  local i
  rm -f "$FAKE"/log; : > "$FAKE/log"; printf '%s' "$SKIP" > "$T/skip.json"
  "$ENTRY" < "$T/skip.json" > "$T/out" 2> "$T/err" & EP=$!
  KILLS+=("$EP")
  for ((i = 0; i < 100; i++)); do grep -q "^$2 ready$" "$FAKE/log" && break; sleep 0.1; done
  kill -s "$1" "$EP"; wait "$EP"; RC=$?
}
for sig in TERM HUP; do
  skip_env; FAKE_PLANNED_SLEEP=30 FAKE_PLANNED_SIGRC=4 skip_sig $sig planned
  ck "skip-sig-$sig-planned" "rc=143 planned finished planned got signal planned ran planned ready " "rc=$RC $(ran)"
  skip_env; FAKE_PLANNED_OUT="$CTX_S" FAKE_FORCED_SLEEP=30 FAKE_FORCED_SIGRC=3 skip_sig $sig forced
  ck "skip-sig-$sig-forced" "rc=3 forced finished forced got signal forced ran forced ready planned ran " "rc=$RC $(ran)"
  same_bytes "skip-sig-$sig-forced-out" "$CTX_S"
done
got=''
for ((i = 0; i < 10; i++)); do
  skip_env; FAKE_PLANNED_KILLPARENT=TERM run "$SKIP"; got+="$RC $(ran)|"
done
ck "skip-sig-as-planned-ends" "$(printf '143 planned ran |%.0s' $(seq 10))" "$got"
ck "skip-sig-tmp-clean" "" "$(ls -A "$T/tmp")"
fresh_env; rm -rf "$SKIP_DIR"

# the entry finishes when the slower flow does, not at the next poll: one flow ends at once, the other
# runs 0.4 s (both ways round). The entry's own start-up is a few tens of milliseconds.
# MS is the minimum over 3 runs: a loaded machine slows a run down, never speeds one up, so the minimum
# is the one the entry's own wait decides. A poll of 0.5 s makes every run take about 900 ms or more.
timed() {
  local t0 t1 i ms
  MS=''
  for i in 1 2 3; do
    t0=$(date +%s%N); run "$1"; t1=$(date +%s%N); ms=$(( (t1 - t0) / 1000000 ))
    if [ -z "$MS" ] || [ "$ms" -lt "$MS" ]; then MS=$ms; fi
  done
}
fast() { if [ "$MS" -lt 650 ]; then printf 'fast'; else printf 'slow(%sms)' "$MS"; fi; }
FAKE_FORCED_SLEEP=0.4 timed "$(evj PostCompact)"
ck "wait-prompt-forced-slow" "rc=0 forced ran forced ready planned ran  fast" "rc=$RC $(ran) $(fast)"
fresh_env
FAKE_PLANNED_SLEEP=0.4 timed "$(evj PostCompact)"
ck "wait-prompt-planned-slow" "rc=0 forced ran planned ran planned ready  fast" "rc=$RC $(ran) $(fast)"
fresh_env

# no temp dir: one message on stderr, rc 1, no flow runs
fresh_env
printf '%s' "$(evj Stop)" | TMPDIR="$T/no-such-dir" "$ENTRY" > "$T/out" 2> "$T/err"; RC=$?
ck "no-tmpdir" "rc=1 err=smart-compact: cannot create temp dir" "rc=$RC err=$(head -c 200 "$T/err" | head -n1)"

# library missing: one message, rc 1, no flow runs
fresh_env
mv "$FAKE/common-helpers.sh" "$FAKE/common-helpers.sh.off"
run "$PTU"
mv "$FAKE/common-helpers.sh.off" "$FAKE/common-helpers.sh"
ck "no-lib" "rc=1 ran= out=" "rc=$RC ran=$(ran) out=$(cat "$T/out")"
ck "no-lib-message-once" "1" "$(grep -c 'common-helpers.sh not found' "$T/err")"
ck "no-lib-message-text" "smart-compact: common-helpers.sh not found" "$(cat "$T/err")"
ck "no-lib-tmp-clean" "" "$(ls -A "$T/tmp")"
# a common-helpers.sh older than the rest of the library (here: one that defines nothing): one message that says
# so, rc 1, no flow runs
fresh_env
mv "$FAKE/common-helpers.sh" "$FAKE/common-helpers.sh.off"; : > "$FAKE/common-helpers.sh"
run "$PTU"
mv -f "$FAKE/common-helpers.sh.off" "$FAKE/common-helpers.sh"
ck "older-lib" "rc=1 ran= out=" "rc=$RC ran=$(ran) out=$(cat "$T/out")"
ck "older-lib-message" "smart-compact: common-helpers.sh is older than smart-compact-common.sh" "$(cat "$T/err")"
# one that has every function and state field but not the board's forced field
fresh_env
mv "$FAKE/common-helpers.sh" "$FAKE/common-helpers.sh.off"; sed '/^__RB_VARS=/s/ RB_forced//' "$FAKE/common-helpers.sh.off" > "$FAKE/common-helpers.sh"
run "$PTU"
mv -f "$FAKE/common-helpers.sh.off" "$FAKE/common-helpers.sh"
ck "older-lib-no-forced" "rc=1 ran= err=smart-compact: common-helpers.sh is older than smart-compact-common.sh" "rc=$RC ran=$(ran) err=$(cat "$T/err")"

# no jq: the event and the merge come from python3
mkdir -p "$T/nojq"
for b in bash dirname basename cat date mktemp mv rm mkdir sed awk head id python3 tr cp sleep wc; do
  p="$(command -v "$b")" && ln -sf "$p" "$T/nojq/$b"
done
run_nojq() {
  rm -f "$FAKE"/log "$FAKE"/stdin-*; : > "$FAKE/log"
  printf '%s' "$1" | PATH="$T/nojq" "$T/nojq/bash" "$ENTRY" >"$T/out" 2>"$T/err"; RC=$?
}
run_nojq "$(evj PreToolUse)";   ck "nojq-disp-PreToolUse" "forced ran " "$(ran)"
run_nojq "$(evj Notification)"; ck "nojq-disp-Notification" "planned ran " "$(ran)"
run_nojq "$(evj Stop)";         ck "nojq-disp-Stop" "forced ran planned ran " "$(ran)"
# an input larger than one environment string may be (128 KB, e.g. a Write of a big file): the event still reads
run_nojq "$(printf '{"hook_event_name":"PreToolUse","session_id":"s1","tool_input":{"content":"%s"}}' "$(head -c 200000 /dev/zero | tr '\0' a)")"
ck "nojq-big-input-PreToolUse" "forced ran " "$(ran)"
FAKE_FORCED_OUT="$CTX_F"$'\n' FAKE_PLANNED_OUT="$CTX_P"$'\n' run_nojq "$PTU"
same_bytes "nojq-merge-bytes" "$MERGED"$'\n'
ck "nojq-merge-quiet" "rc=0 err=" "rc=$RC err=$(cat "$T/err")"
FAKE_FORCED_OUT="$BLOCK"$'\n' FAKE_PLANNED_OUT="$CTX_P"$'\n' run_nojq "$(evj UserPromptSubmit)"
same_bytes "nojq-drop" "$BLOCK"$'\n'
ck "nojq-drop-note" "1" "$(grep -cx "$DROP" "$T/err")"
# neither jq nor python: the event is unreadable (both flows run) and two outputs cannot be merged
rm -f "$T/nojq/python3"
FAKE_FORCED_OUT="$CTX_F"$'\n' FAKE_PLANNED_OUT="$CTX_P"$'\n' run_nojq "$(evj PreToolUse)"
ck "nopy-event-unreadable" "forced ran planned ran " "$(ran)"
same_bytes "nopy-drop" "$CTX_F"$'\n'
ck "nopy-drop-note" "1" "$(grep -cx "$DROP" "$T/err")"
fresh_env

# ---- part 2: the real flows through the entry ----
# Same layout as tests/smart-compact-forced.sh: the real library, entry and flows, a stub hwap-helper, the fake tmux.
REAL="$T/real"
mkdir -p "$REAL/hooks" "$T/cwd"
cp "$SRC/common-helpers.sh" "$SRC"/smart-compact-*.sh "$REAL/"
cp "$SRC/hooks/smart-compact.sh" "$SRC/hooks/smart-compact-planned.sh" "$SRC/hooks/smart-compact-forced.sh" "$REAL/hooks/"
chmod +x "$REAL"/hooks/*.sh
cat > "$REAL/hwap-helper.sh" <<'STUB'
#!/usr/bin/env bash
printf 'helper %s\n' "$*" >> "$FAKE_LOG"
[ -z "${SMART_COMPACT_RC_FILE-}" ] || printf 'helper saw rc file\n' >> "$FAKE_LOG"
case "${1:-}" in
  current) cat "$STUB_CURRENT" 2>/dev/null ;;
  accounts|planned) ;;
  ''|--exclude) if [ -n "${STUB_GATE:-}" ]; then eval "$STUB_GATE"; else printf ok; fi ;;
esac
exit 0
STUB
chmod +x "$REAL/hwap-helper.sh"
export FAKE_LOG="$T/fake.log" STUB_CURRENT="$T/current"
# SC_CLAUDE_PID: a process with an empty environment, so __mux_backend never reads the multiplexer of the shell that started the test
env -i sleep 3600 & CLEAN_PID=$!; KILLS+=("$CLEAN_PID")
export SC_CLAUDE_PID=$CLEAN_PID FAKE_PANE_PID=$$
export TMUX="$T/sock,1,0" TMUX_PANE=%3
REALENTRY="$REAL/hooks/smart-compact.sh"
TP="$T/projects/-tmp-proj/sess1.jsonl"
SDIR="$SC_TMP_BASE/-tmp-proj/sess1"
NOW=$(date +%s)
R5=$((NOW + 9000)) R7=$((NOW + 90000))
# the texts come from the library, not retyped here
L() { bash -c '. "$1"; . "$2"; n="$3"; printf %s "${!n}"' _ "$REAL/hooks/smart-compact-planned.sh" "$REAL/hooks/smart-compact-forced.sh" "$1"; }
STOP="$(L SMART_COMPACT_STOP_TEXT)" PAUSE="$(L SMART_COMPACT_PAUSE_TEXT)"
# neither text has a character JSON would escape, so they go into the expected JSON as they are
case "$STOP$PAUSE" in *'"'*|*'\'*) bad "real-texts-plain" "no quote or backslash in the texts" "has one" ;; esac
ctx_json() { printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"%s"}}\n' "$1"; }
# One state file for both flows: hw_state is the forced flow's phase in it (kind=forced), ic_state the
# planned flow's (kind=planned unless the phase is standby). Both write a fresh file; no argument is standby.
state_file() {
  local kind="$1" a ph=standby; shift
  for a in "$@"; do case "$a" in phase=*) ph="${a#phase=}" ;; esac; done
  mkdir -p "$SDIR"
  { printf 'phase=%s\n' "$ph"; [ "$ph" = standby ] || printf 'kind=%s\n' "$kind"
    printf '%s\n' phase_at="$(date +%s)" dirty=0 skip=0 suppress=0 "$@"; } > "$SDIR/smart-compact-state"
}
hw_state() { state_file forced "$@"; }
ic_state() { state_file planned "$@"; }
reset() { rm -rf "$SDIR" "$SC_TMP_BASE/hwap-hold-until"; mkdir -p "$SDIR"; : > "$FAKE_LOG"; unset STUB_GATE; }
ic() { sed -n "s/^$1=//p" "$SDIR/smart-compact-state" 2>/dev/null | tail -n1; }
hw() { ic "$@"; }
keys() { grep ' send-keys ' "$FAKE_LOG" 2>/dev/null; }
evreal() { jq -n --arg ev "$1" --arg tp "$TP" --arg cwd "$T/cwd" '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: $ev, trigger: "manual", tool_name: "Bash"}'; }
rsend() { evreal "$1" | "$REALENTRY" >"$T/out" 2>"$T/err"; RC=$?; }

# 1. one PostToolUse where the forced flow owns the phase and a stale pause text is still queued: both flows run, but the
# planned flow reads the phase as standby, so only the forced stop request goes out, in one JSON, and the stale text is
# dropped. (No two-text merge happens with real flows any more: the forced flow's start clears the planned flow's
# pending_inject, so the merge of two texts is pinned with stand-in flows in part 1. This is the stale-inject case.)
reset; hw_state phase=queued stop_pending=1 pending_inject=pause
rsend PostToolUse
same_bytes "real-forced-stale-inject-bytes" "$(ctx_json "$STOP")"$'\n'
ck "real-forced-stale-inject-one-document" "1" "$(jq -s length "$T/out")"
ck "real-forced-stale-inject-flows-both-ran" "phase=queued kind=forced stop_pending=0 interrupted=1 pending_inject=" "phase=$(ic phase) kind=$(ic kind) stop_pending=$(hw stop_pending) interrupted=$(hw interrupted) pending_inject=$(ic pending_inject)"
ck "real-forced-stale-inject-rc" "0" "$RC"
# one side only: that side's text alone
reset; hw_state phase=queued stop_pending=1
rsend PostToolUse;  same_bytes "real-forced-only-bytes" "$(ctx_json "$STOP")"$'\n'
reset; ic_state phase=armed pending_inject=pause
rsend PostToolUse;  same_bytes "real-planned-only-bytes" "$(ctx_json "$PAUSE")"$'\n'
# no jq on the PATH: python3 builds the same merged JSON
mkdir -p "$T/nojq"
for b in bash dirname basename cat date mktemp mv rm mkdir flock sed awk head id python3 tr git cp sleep wc; do
  p="$(command -v "$b")" && ln -sf "$p" "$T/nojq/$b"
done
for c in tmux cswap; do ln -sf "$TESTS_DIR/fakes/$c" "$T/nojq/$c"; done
iso_guard "$T/nojq" "$T/nojq"
reset; hw_state phase=queued stop_pending=1 pending_inject=pause
evreal PostToolUse > "$T/ptu.json"
PATH="$T/nojq" "$T/nojq/bash" "$REALENTRY" < "$T/ptu.json" >"$T/out" 2>"$T/err"; RC=$?
same_bytes "real-forced-stale-inject-nojq-bytes" "$(ctx_json "$STOP")"$'\n'
ck "real-forced-stale-inject-nojq-rc" "0" "$RC"

# 2. PostCompact waits for an account, then the entry gets TERM: both flows are told and cancel like before
reset; export STUB_GATE='printf "wait %s %s" $(( $(date +%s) + 600 )) $(( $(date +%s) + 500 ))'
hw_state phase=compacting interrupted=1
evreal PostCompact > "$T/pc.json"
"$REALENTRY" < "$T/pc.json" > "$T/out" 2> "$T/err" & EP=$!
KILLS+=("$EP")
for _ in $(seq 50); do [ "$(hw phase)" = waiting ] && break; sleep 0.1; done
ck "real-pc-term-waiting" "waiting" "$(hw phase)"
sleep 0.3; kill -TERM "$EP"; wait "$EP"; RC=$?
ck "real-pc-term-forced" "rc=1 standby keys=" "rc=$RC $(hw phase) keys=$(keys)"
# a PostCompact of the planned flow's compacting (one phase, one flow's: the forced flow reads it as idle and does
# nothing): one TERM reaches the entry's flows, the planned flow cancels like before
reset; export STUB_GATE='printf "wait %s %s" $(( $(date +%s) + 600 )) $(( $(date +%s) + 500 ))'
ic_state phase=compacting armed_key=ARMK armed_win=5h armed_resets=77
"$REALENTRY" < "$T/pc.json" > "$T/out" 2> "$T/err" & EP=$!
KILLS+=("$EP")
for _ in $(seq 50); do [ "$(ic phase)/$(ic kind)" = waiting/planned ] && break; sleep 0.1; done
ck "real-pc-term-planned-waiting" "waiting/planned" "$(ic phase)/$(ic kind)"
sleep 0.3; kill -TERM "$EP"; wait "$EP"; RC=$?
ck "real-pc-term-planned" "rc=1 phase=standby kind= suppress=1 suppress_key=ARMK keys=" "rc=$RC phase=$(ic phase) kind=$(ic kind) suppress=$(ic suppress) suppress_key=$(ic suppress_key) keys=$(keys)"

# 3. the rc file the entry hands each flow (SMART_COMPACT_RC_FILE), with the real flows run on their own. A flow
# that exits writes its exit code there, and a signal trap's code and cleanup stay as they were. A flow killed by a
# signal it does not trap writes nothing (its EXIT trap would only see a stale code), so the entry keeps `wait`'s.
# rflow <flow> <event json file>: the flow in the background, its rc file $T/rcf; EP is its PID
rflow() { rm -f "$T/rcf"; SMART_COMPACT_RC_FILE="$T/rcf" "$REAL/hooks/smart-compact-$1.sh" < "$2" > "$T/out" 2> "$T/err" & EP=$!; KILLS+=("$EP"); }
rcf() { if [ -e "$T/rcf" ]; then cat "$T/rcf"; else printf none; fi; }
reset; export STUB_GATE='printf "wait %s %s" $(( $(date +%s) + 600 )) $(( $(date +%s) + 500 ))'
hw_state phase=compacting interrupted=1
rflow forced "$T/pc.json"
for _ in $(seq 50); do [ "$(hw phase)" = waiting ] && break; sleep 0.1; done
sleep 0.3; kill -TERM "$EP"; wait "$EP"; RC=$?
ck "real-rcfile-forced-signal-trap" "rc=1 file=1 standby" "rc=$RC file=$(rcf) $(hw phase)"
reset; export STUB_GATE='printf "wait %s %s" $(( $(date +%s) + 600 )) $(( $(date +%s) + 500 ))'
ic_state phase=compacting armed_key=ARMK armed_win=5h armed_resets=77
rflow planned "$T/pc.json"
for _ in $(seq 50); do [ "$(ic phase)/$(ic kind)" = waiting/planned ] && break; sleep 0.1; done
sleep 0.3; kill -TERM "$EP"; wait "$EP"; RC=$?
ck "real-rcfile-planned-signal-trap" "rc=1 file=1 phase=standby suppress=1" "rc=$RC file=$(rcf) phase=$(ic phase) suppress=$(ic suppress)"
# the gate of PreToolUse traps no signal: TERM kills the forced flow, and no rc file is left
reset; export STUB_GATE='printf "wait %s %s" $(( $(date +%s) + 600 )) $(( $(date +%s) + 500 ))'
evreal PreToolUse > "$T/pre.json"
rflow forced "$T/pre.json"
for _ in $(seq 50); do grep -q '^helper' "$FAKE_LOG" && break; sleep 0.1; done
sleep 0.3; kill -TERM "$EP"; wait "$EP"; RC=$?
ck "real-rcfile-untrapped-signal-none" "rc=143 file=none" "rc=$RC file=$(rcf)"
ck "real-rcfile-not-passed-on" "0" "$(grep -c 'saw rc file' "$FAKE_LOG")"
unset STUB_GATE
# a plain exit: the code it exits with
reset; evreal Stop > "$T/stop.json"
rflow forced "$T/stop.json"; wait "$EP"; RC=$?
ck "real-rcfile-forced-exit" "rc=0 file=0" "rc=$RC file=$(rcf)"
rflow planned "$T/stop.json"; wait "$EP"; RC=$?
ck "real-rcfile-planned-exit" "rc=0 file=0" "rc=$RC file=$(rcf)"
# an untrapped TERM inside the exit wrapper, right before `builtin exit`: the EXIT trap still writes the code the
# flow chose, not the $? of the wrapper's own last step. The flows' rc-file lines are taken as they are and run in a
# shell whose DEBUG trap (set -T reaches into functions) sends that TERM at exactly that command. Both flows set
# them up with the one __rc_file_setup in smart-compact-common.sh, so one row covers both.
sed -n '/^  __RC_FILE=/,/ EXIT$/p' "$REAL/smart-compact-common.sh" > "$T/rcblock.sh"
rm -f "$T/rcf"
SMART_COMPACT_RC_FILE="$T/rcf" bash -c 'set -T; . "$1"; trap '"'"'case "$BASH_COMMAND" in "builtin exit"*) kill -TERM $$ ;; esac'"'"' DEBUG; exit 3' _ "$T/rcblock.sh" 2>/dev/null; RC=$?
ck "real-rcfile-setup-term-inside-exit" "lines=4 rc=143 file=3" "lines=$(wc -l < "$T/rcblock.sh") rc=$RC file=$(rcf)"
# run on their own, without SMART_COMPACT_RC_FILE: nothing written, nothing on stderr
for f in forced planned; do
  reset; "$REAL/hooks/smart-compact-$f.sh" < "$T/stop.json" > "$T/out" 2> "$T/err"; RC=$?
  ck "real-rcfile-$f-standalone" "rc=0 err=" "rc=$RC err=$(cat "$T/err")"
done

# 4. sourced (the tests do), a flow only defines its functions: exit is still the builtin and no EXIT trap is
# set, even with SMART_COMPACT_RC_FILE. Without the library, it fails the `.` with 1 instead of ending the
# shell that sourced it.
mkdir -p "$T/nolib/hooks"
for f in forced planned; do
  rm -f "$T/rcf"
  out="$(SMART_COMPACT_RC_FILE="$T/rcf" bash -c '. "$1"; printf "%s|%s|" "$(type -t exit)" "$(trap -p EXIT)"' _ "$REAL/hooks/smart-compact-$f.sh" 2>&1)"
  ck "real-sourced-$f-no-top-level" "builtin|||file=none" "$out|file=$(rcf)"
  cp "$REAL/hooks/smart-compact-$f.sh" "$T/nolib/hooks/"
  out="$(bash -c '. "$1"; printf "rc=%s alive" "$?"' _ "$T/nolib/hooks/smart-compact-$f.sh" 2>&1)"
  ck "real-sourced-$f-no-lib" "smart-compact: smart-compact-common.sh not found
rc=1 alive" "$out"
done

exit $fail
