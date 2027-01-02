#!/usr/bin/env bash
# Tests for the forced flow's (hooks/smart-compact-forced.sh) compact-before-switch flow,
# run through the entry hooks/smart-compact.sh:
# starting it from each trigger, the stop request, Stop/PreCompact/PostCompact,
# timeouts, and how it shares smart-compact-state with the planned flow (the
# upgrade from armed or stopped, ownership of phases, the two flows writing the
# same file). Usage: smart-compact-forced.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
source "$TESTS_DIR/lib/progress.sh"
source "$TESTS_DIR/lib/peer-prompts.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
# (#143) a key is followed by its CR only once the box shows what was typed: the fake tmux draws it
export FAKE_ECHO_TYPED="$T/echo-typed"
# SC_CLAUDE_PID: a process the test owns with an empty environment, so __mux_backend
# never picks up the multiplexer of the shell that started the test from /proc.
env -i sleep 3600 & CLEAN_PID=$!
export SC_CLAUDE_PID=$CLEAN_PID
# The fake tmux reports this shell as the pane pid, the parent of the claude stand-in.
export FAKE_PANE_PID=$$
KILLS=()
trap 'kill "$CLEAN_PID" "${KILLS[@]}" 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
export FAKE_LOG="$T/fake.log"

# Layout mirroring ~/.claude: <T>/common-helpers.sh, <T>/hwap-helper.sh (stub), <T>/hooks/smart-compact*.sh
mkdir -p "$T/hooks"
cp "$SRC/common-helpers.sh" "$SRC"/smart-compact-*.sh "$T/"
cp "$SRC/hooks/smart-compact.sh" "$SRC/hooks/smart-compact-planned.sh" "$SRC/hooks/smart-compact-forced.sh" "$T/hooks/"
chmod +x "$T"/hooks/*.sh
# The stub helper answers a gate call (no argument, or --exclude <list> once an
# account failed) with the first line of $STUB_SEQ, removing it; "ok" once the
# file is empty. `accounts` (what __switch_to confirms a switch with) shows account
# 1 active, and account 2 once `cswap switch 2` is in $FAKE_LOG. Every call is logged.
cat > "$T/hwap-helper.sh" <<'STUB'
#!/usr/bin/env bash
printf 'helper %s\n' "$*" >> "$FAKE_LOG"
# STUB_ON_CURRENT: a script run once, on the first `current` call (the planned flow's takeover
# asks for it outside the lock), so a test can land another hook's work inside that window.
if [ "${1:-}" = current ] && [ -n "${STUB_ON_CURRENT:-}" ] && [ ! -e "$STUB_ON_CURRENT.done" ]; then
  : > "$STUB_ON_CURRENT.done"; bash "$STUB_ON_CURRENT" >/dev/null 2>&1
fi
if [ "${1:-}" = accounts ]; then
  if grep -q '^cswap switch 2' "$FAKE_LOG"; then a1=0 a2=1; else a1=1 a2=0; fi
  printf '1 k1 %s 1 0 0 0 0 - -\n2 k2 %s 1 0 0 0 0 - -\n' "$a1" "$a2"
  exit 0
fi
if { [ -z "${1:-}" ] || [ "$1" = --exclude ]; } && [ -s "$STUB_SEQ" ]; then
  head -n1 "$STUB_SEQ"; sed -i 1d "$STUB_SEQ"
else
  printf 'ok'
fi
STUB
chmod +x "$T/hwap-helper.sh"
export STUB_SEQ="$T/seq"
seq_set() { printf '%s\n' "$@" > "$STUB_SEQ"; }

TP="$T/projects/-tmp-proj/sess1.jsonl"
SDIR="$SC_TMP_BASE/-tmp-proj/sess1"
NOW=$(date +%s)
L() { bash -c '. "$1"; n="$2"; printf %s "${!n}"' _ "$T/hooks/smart-compact-forced.sh" "$1"; }
STOP="$(L SMART_COMPACT_STOP_TEXT)" COMPACT="$(L SMART_COMPACT_FORCED_COMPACT_TEXT)" REASON="$(L SMART_COMPACT_BLOCK_REASON)"

# One file holds both flows' state. hw_state key=value...: the forced flow's phase in it
# (kind=forced; phase=idle means standby, nobody's phase). ic_state key=value...: a planned
# flow's phase (kind=planned when the phase is not standby). Both start from a fresh file
# (phase_at now), these keys win.
state_file() {  # <kind-for-a-phase> key=value...
  local kind="$1" a ph=standby; shift
  local -a lines=(phase_at="$(date +%s)" dirty=0 skip=0 suppress=0)
  for a in "$@"; do
    case "$a" in phase=idle) a=phase=standby ;; phase=*) ph="${a#phase=}" ;; esac
    lines+=("$a")
  done
  mkdir -p "$SDIR"
  { printf 'phase=%s\n' "$ph"; [ "$ph" = standby ] || printf 'kind=%s\n' "$kind"; printf '%s\n' "${lines[@]}"; } > "$SDIR/smart-compact-state"
}
hw_state() { state_file forced "$@"; }
ic_state() { state_file planned "$@"; }
# (the round board too: a gate that starts one leaves it behind, and a PostCompact now holds for as long as it is
# there, so a row must not inherit the board of an earlier one)
# NOW is taken again at every reset: a row's phase_at=$((NOW - age)) is compared with the clock when its
# hook runs, and under load the whole file takes longer than the shortest TTL (stopped, 80 s) (#104)
reset() { NOW=$(date +%s); rm -rf "$SDIR"; mkdir -p "$SDIR"; : > "$FAKE_LOG"; : > "$STUB_SEQ"; rm -f "$SC_TMP_BASE/smart-compact-round" "$SC_TMP_BASE/smart-compact-round.lock"; }
ic() { sed -n "s/^$1=//p" "$SDIR/smart-compact-state" 2>/dev/null | tail -n1; }
hw() { ic "$@"; }
# send <event> [jq --arg pairs]: runs the hook; RC, stdout in $T/out, stderr in $T/err
send() {
  local ev="$1"; shift
  jq -n --arg ev "$ev" --arg tp "$TP" "$@" \
    '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: $ev} + ($ARGS.named | del(.ev, .tp))' \
    | "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"
  RC=$?
}
ck() { if [ "$2" = "$3" ]; then pass "$1" "$2"; else bad "$1" "$2" "got '$3'"; fi; }
hw_all() {
  local name="$1" exp="$2" got='' kv
  for kv in $exp; do got+="${kv%%=*}=$(hw "${kv%%=*}") "; done
  ck "$name" "$exp " "$got"
}
out() { cat "$T/out"; }
keys() { grep ' send-keys ' "$FAKE_LOG" 2>/dev/null; }
switched() { grep '^cswap switch' "$FAKE_LOG" 2>/dev/null; }
ctx() { printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"%s"}}' "$1" "$STOP"; }

export TMUX="$T/sock,1,0" TMUX_PANE=%3
SOCK="$T/sock" CR=$'\r'
RULE="$(printf '─%.0s' 1 2 3 4 5 6 7 8 9 10)" NB=$'\xc2\xa0'
printf '%s\n❯%s\n%s\n' "$RULE" "$NB" "$RULE" > "$T/screen-empty"
printf '%s\n❯%sfix the bug\n  in main.c\n%s\n' "$RULE" "$NB" "$RULE" > "$T/screen-restored"
printf '%s\n❯%ssomething else\n%s\n' "$RULE" "$NB" "$RULE" > "$T/screen-draft"
box() { FAKE_SCREEN="$T/screen-$1" FAKE_CURSOR="$2"; export FAKE_SCREEN FAKE_CURSOR; }
EXP_COMPACT="tmux -S $SOCK send-keys -l -t %3 /compact $COMPACT"$'\n'"tmux -S $SOCK send-keys -l -t %3 $CR"
EXP_CONT="tmux -S $SOCK send-keys -l -t %3 繼續"$'\n'"tmux -S $SOCK send-keys -l -t %3 $CR"
EXP_CR="tmux -S $SOCK send-keys -l -t %3 $CR"

# ---- starting the flow ----
reset; box empty "2 1 0"; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck "main-start-out" "$(ctx PreToolUse)" "$(out)"
ck "main-start-keys" "$EXP_COMPACT" "$(keys)"
ck "main-start-no-switch" "" "$(switched)"
hw_all "main-start-state" "phase=queued interrupted=1 stop_pending=0"

# queued: every later tool call passes without asking the helper or typing again
: > "$FAKE_LOG"; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck "queued-pass" "rc=0 out= log=" "rc=$RC out=$(out) log=$(cat "$FAKE_LOG")"
send PreToolUse --arg tool_name Bash --arg agent_id a1
ck "queued-sub-pass" "rc=0 out= log=" "rc=$RC out=$(out) log=$(cat "$FAKE_LOG")"

# a subagent's tool call starts it without telling the subagent; the main
# agent's next tool event carries the stop request, once
reset; box empty "2 1 0"; seq_set "switch 2"
send PreToolUse --arg tool_name Bash --arg agent_id a1
ck "sub-start-out" "" "$(out)"
ck "sub-start-keys" "$EXP_COMPACT" "$(keys)"
hw_all "sub-start-state" "phase=queued interrupted=0 stop_pending=1"
send PostToolUse --arg tool_name Bash --arg agent_id a1
ck "sub-posttool-sub-quiet" "" "$(out)"
send PostToolUse --arg tool_name Bash
ck "sub-posttool-main-out" "$(ctx PostToolUse)" "$(out)"
hw_all "sub-posttool-main-state" "phase=queued interrupted=1 stop_pending=0"
send PostToolUse --arg tool_name Bash
ck "sub-posttool-once" "" "$(out)"
reset; box empty "2 1 0"; hw_state phase=queued stop_pending=1
send PreToolUse --arg tool_name Bash
ck "sub-pretool-main-out" "$(ctx PreToolUse)" "$(out)"
hw_all "sub-pretool-main-state" "interrupted=1 stop_pending=0"
reset; hw_state phase=queued stop_pending=1
send UserPromptSubmit --arg prompt '<agent-message from="x">done</agent-message>'
ck "sub-handback-carries-stop" "$(ctx UserPromptSubmit)" "$(out)"
reset; hw_state phase=idle stop_pending=0
send PostToolUse --arg tool_name Bash
ck "posttool-idle-quiet" "rc=0 out= log=" "rc=$RC out=$(out) log=$(cat "$FAKE_LOG")"

# the user's prompt is blocked and kept; no turn starts
reset; box empty "2 1 0"; seq_set "switch 2"
send UserPromptSubmit --arg prompt $'fix the bug\nin main.c'
ck "prompt-block-out" "{\"decision\":\"block\",\"reason\":\"$REASON\"}" "$(out)"
ck "prompt-block-keys" "$EXP_COMPACT" "$(keys)"
ck "prompt-block-kept" $'fix the bug\nin main.c' "$(cat "$SDIR/smart-compact-prompt")"
hw_all "prompt-block-state" "phase=queued interrupted=0"
[ ! -e "$SDIR/turn_start" ] && pass "prompt-block-no-turn" "no turn_start" || bad "prompt-block-no-turn" "none" "stamped"
# (#136) its images' paths are kept next to it, and go with it
reset; box empty "2 1 0"; seq_set "switch 2"
send UserPromptSubmit --arg prompt 'look [Image #1] and [Image #2]' \
  --argjson attachments '[{"type":"image","media_type":"image/png","file_path":"/p/a.png"},{"type":"image","media_type":"image/png","file_path":"/p/b.png"}]'
ck "prompt-block-images-kept" $'/p/a.png\n/p/b.png' "$(cat "$SDIR/smart-compact-prompt-images" 2>/dev/null)"
send SessionStart --arg source startup
ck "prompt-block-images-gone" "gone" "$([ -e "$SDIR/smart-compact-prompt-images" ] && echo kept || echo gone)"
# (#136 review) going idle deletes them with the prompt
reset; hw_state phase=compacting; printf x > "$SDIR/smart-compact-prompt"; printf '/p/a.png\n' > "$SDIR/smart-compact-prompt-images"
send PostCompact --arg trigger manual
ck "prompt-images-gone-at-idle" "standby gone" "$(hw phase) $([ -e "$SDIR/smart-compact-prompt-images" ] && echo kept || echo gone)"
# a start whose /compact cannot be typed is rolled back, and the images' paths go with the prompt
reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"
FAKE_FAIL_SEND_KEYS=1 send UserPromptSubmit --arg prompt 'look [Image #1]' \
  --argjson attachments '[{"type":"image","media_type":"image/png","file_path":"/p/a.png"}]'
ck "prompt-images-gone-at-undo" "gone gone" "$([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo gone) $([ -e "$SDIR/smart-compact-prompt-images" ] && echo kept || echo gone)"

# a hand-back is never blocked: its result would be lost
reset; box empty "2 1 0"; seq_set "switch 2"
send UserPromptSubmit --arg prompt '<task-notification>shell done</task-notification>'
ck "handback-out" "$(ctx UserPromptSubmit)" "$(out)"
hw_all "handback-state" "phase=queued interrupted=1"
for m in "$PEER_MESSAGE" "$PEER_NOTICE"; do
  reset; box empty "2 1 0"; seq_set "switch 2"
  send UserPromptSubmit --arg prompt "$m"
  ck "peer-start [${m:0:14}]" "$(ctx UserPromptSubmit)|$EXP_COMPACT|no prompt kept" "$(out)|$(keys)|$([ -e "$SDIR/smart-compact-prompt" ] && echo "prompt kept" || echo "no prompt kept")"
  hw_all "peer-start-state [${m:0:14}]" "phase=queued interrupted=1"
done

# ---- falling back to the direct switch ----
# The first gate call only names account 2 (the flow is refused, nothing is
# switched), the second (direct) call names it again, is asked once more when it holds
# the right to switch (a third answer), and switches; `accounts` then shows 2 active, so
# the switch is confirmed and no --exclude is ever asked.
fallback() {  # <name> [keys]: nothing typed (or only these keys), switched to account 2, no flow
  ck "$1-keys" "${2:-}" "$(keys)"
  ck "$1-switched" "cswap switch 2" "$(switched)"
  ck "$1-confirmed" "0" "$(grep -c -e '--exclude' "$FAKE_LOG")"
  local ph; ph="$(hw phase)"
  ck "$1-state" "standby kind=" "${ph:-standby} kind=$(hw kind)"
}
# a draft that Ctrl+S does not take out of the box (the screen here never changes): one C-s, then the
# direct switch (tests/smart-compact-draft.sh has the draft rows against a model of the box)
reset; box draft "16 1 0"; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
fallback "draft" "tmux -S $SOCK send-keys -t %3 C-s"
reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"
(unset TMUX TMUX_PANE; send PreToolUse --arg tool_name Bash)
fallback "no-mux"
# (compacting: a main agent's tool call means the planned flow's compact failed, see below)
for ph in compacting waiting continuing; do
  reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"; ic_state phase=$ph
  send PreToolUse --arg tool_name Bash
  # the planned flow's own later phases are not upgraded: the switch is direct, the phase stays its own
  ck "ic-$ph-direct" "cswap switch 2 phase=$ph kind=planned" "$(switched) phase=$(ic phase) kind=$(ic kind)"
  ck "ic-$ph-no-keys" "" "$(keys)"
  ck "ic-$ph-confirmed" "0" "$(grep -c -e '--exclude' "$FAKE_LOG")"
done
# The planned flow's own /compact is lined up (to-compact) or running (compacting): a direct switch
# would come before it, and the compact would run on the new account. The event passes instead
# (no block, no stop request, nothing typed or switched) and the planned flow's PostCompact
# switches. A main agent's tool call during compacting is not one of them (the row above): the
# compact failed.
ic_pass() {  # <name> <phase>: passed, nothing switched or typed, the planned phase left as it was
  ck "$1-pass" "rc=0 out=" "rc=$RC out=$(out)"
  ck "$1-no-switch" "" "$(switched)"
  ck "$1-no-keys" "" "$(keys)"
  ck "$1-state" "phase=$2 kind=planned" "phase=$(ic phase) kind=$(ic kind)"
}
for ph in to-compact compacting; do
  reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"; ic_state phase=$ph
  send PreToolUse --arg tool_name Bash --arg agent_id a1
  ic_pass "ic-$ph-sub" "$ph"
  reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"; ic_state phase=$ph
  send UserPromptSubmit --arg prompt '<task-notification>shell done</task-notification>'
  ic_pass "ic-$ph-handback" "$ph"
  [ -f "$SDIR/turn_start" ] && pass "ic-$ph-handback-stamp" "turn_start" || bad "ic-$ph-handback-stamp" "turn_start" "missing"
  reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"; ic_state phase=$ph
  send UserPromptSubmit --arg prompt "$PEER_MESSAGE"
  ic_pass "ic-$ph-peer" "$ph"
done
reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"; ic_state phase=to-compact
send PreToolUse --arg tool_name Bash
ic_pass "ic-to-compact-main" to-compact
# an expired phase (the /compact never ran, or its PostCompact never came) lets nothing through:
# the gate switches as usual
for e in "to-compact 121" "compacting 901"; do
  read -r ph age <<< "$e"
  reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"; ic_state phase=$ph phase_at=$((NOW - age))
  send PreToolUse --arg tool_name Bash --arg agent_id a1
  ck "ic-$ph-expired-sub-direct" "rc=0 cswap switch 2" "rc=$RC $(switched)"
  ck "ic-$ph-expired-sub-no-keys" "" "$(keys)"
done
# The flow starts only once the context has reached SMART_COMPACT_MIN_CONTEXT (200000, the sum
# of the last main-conversation assistant record's three input fields). Below it a /compact
# saves too little re-reading to be worth the wait, and with no assistant message since the
# last compact boundary /compact would fail without a PostCompact: the switch is direct.
# An unreadable transcript counts as reached (the rows above and below have none).
# tpa <in> <cache_read> <cache_create> [sidechain] [model]: one assistant record
tpa() { printf '{"type":"assistant","isSidechain":%s,"message":{"model":"%s","role":"assistant","usage":{"input_tokens":%s,"cache_read_input_tokens":%s,"cache_creation_input_tokens":%s,"output_tokens":5}}}\n' "${4:-false}" "${5:-claude-fake}" "$1" "$2" "$3"; }
tpb() { printf '{"type":"system","subtype":"compact_boundary"}\n{"type":"user","message":{"role":"user","content":"summary"}}\n'; }
mkdir -p "$(dirname "$TP")"
# start-below-threshold: 1 + 199372 + 626 = 199999
{ tpa 1 199372 626; } > "$TP"
reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"
send UserPromptSubmit --arg prompt "hello"
fallback "start-below-threshold"
ck "start-below-threshold-not-blocked" "" "$(out)"
# start-at-threshold: 2 + 199372 + 626 = 200000
{ tpa 2 199372 626; } > "$TP"
reset; box empty "2 1 0"; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck "start-at-threshold" "queued" "$(hw phase)"
# a session with no assistant message at all (the old no-history row)
printf '%s\n' '{"type":"user","message":{"role":"user","content":"hi"}}' > "$TP"
reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"
send UserPromptSubmit --arg prompt "hello"
fallback "start-no-assistant"
ck "start-no-assistant-not-blocked" "" "$(out)"
# start-after-boundary-none: 300000 before the last compact boundary does not count
{ tpa 0 300000 0; tpb; } > "$TP"
reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
fallback "start-after-boundary-none"
# an assistant record after the boundary that reaches the threshold: the flow starts
{ tpa 0 100 0; tpb; tpa 0 250000 0; } > "$TP"
reset; box empty "2 1 0"; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck "start-after-boundary-found" "queued" "$(hw phase)"
# start-synthetic-last: the account just hit its limit and Claude Code wrote an all-zero <synthetic> error
# record last: the context is the 300000 before it, so the flow starts
{ tpa 0 300000 0; tpa 0 0 0 false '<synthetic>'; } > "$TP"
reset; box empty "2 1 0"; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck "start-synthetic-last" "queued" "$(hw phase)"
rm -f "$TP"

# a main-agent tool call while compacting: the compact failed, the gate is back
reset; hw_state phase=compacting; seq_set "switch 2" "switch 2" "switch 2"
box draft "16 1 0"
send PreToolUse --arg tool_name Bash
ck "compacting-main-tool" "standby cswap switch 2" "$(hw phase) $(switched)"
reset; hw_state phase=compacting; seq_set "switch 2"
send PreToolUse --arg tool_name Bash --arg agent_id a1
ck "compacting-sub-tool" "compacting " "$(hw phase) $(switched)"

reset; box empty "2 1 0"; seq_set "error:x"
send PreToolUse --arg tool_name Bash
ck "helper-error" "rc=1 keys=" "rc=$RC keys=$(keys)"

# flow <planned|forced> <event> [jq --arg pairs]: runs one flow script directly (stdout in
# $T/out-<flow>, exit code in FRC). Claude Code runs the two flows in parallel through the
# entry; running them one after the other pins one of the possible schedules.
flow() {
  local f="$1" ev="$2"; shift 2
  jq -n --arg ev "$ev" --arg tp "$TP" "$@" \
    '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: $ev} + ($ARGS.named | del(.ev, .tp))' \
    | "$BASH" "$T/hooks/smart-compact-$f.sh" >"$T/out-$f" 2>"$T/err-$f"
  FRC=$?
}
# ---- upgrading the planned flow's armed or stopped phase ----
# From armed or stopped, the same write that starts the flow makes the phase queued
# kind=forced and suppress=1 for the window it was armed on (armed_* copied). The window's skip
# (/smart-compact-skip, #98) is not the forced flow's: it stays as it was (skip=1 in the fixture).
# A planned phase that is not armed or stopped is not upgraded.
UP_FIX="armed_key=KA armed_win=5h armed_resets=111 dirty=3 skip=1 pending_inject=pause stop_pending=0 interrupted=0 pc_pid=0 suppress_resets=0"
UP_WANT="phase=queued kind=forced skip=1 suppress=1 suppress_key=KA suppress_win=5h suppress_resets=111 dirty=3 armed_key=KA armed_win=5h armed_resets=111 pending_inject= stop_pending=0"
for ph in armed stopped; do
  reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=$ph $UP_FIX
  send PreToolUse --arg tool_name Bash
  ck "up-$ph-out" "$(ctx PreToolUse)" "$(out)"
  ck "up-$ph-keys" "$EXP_COMPACT" "$(keys)"
  ck "up-$ph-no-switch" "" "$(switched)"
  hw_all "up-$ph-state" "$UP_WANT interrupted=1"
  reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=$ph $UP_FIX
  send PreToolUse --arg tool_name Bash --arg agent_id a1
  ck "up-$ph-sub-quiet" "" "$(out)"
  hw_all "up-$ph-sub-state" "${UP_WANT/stop_pending=0/stop_pending=1} interrupted=1"
  reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=$ph $UP_FIX
  send UserPromptSubmit --arg prompt $'fix the bug\nin main.c'
  ck "up-$ph-prompt-block" "{\"decision\":\"block\",\"reason\":\"$REASON\"}" "$(out)"
  ck "up-$ph-prompt-kept" $'fix the bug\nin main.c' "$(cat "$SDIR/smart-compact-prompt")"
  # (through the entry the planned flow's UserPromptSubmit runs in parallel and counts the prompt)
  hw_all "up-$ph-prompt-state" "${UP_WANT/dirty=3/dirty=4} interrupted=0"
done
# paused (the planned flow waits for the user before its compact): upgraded like stopped, and leaving
# paused uses the pause flag up. A flag carried in armed or stopped stays: the forced flow does not
# look at it, it waits for the next planned switch
reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=paused pause=1 $UP_FIX
send PreToolUse --arg tool_name Bash
ck "up-paused-keys" "$EXP_COMPACT" "$(keys)"
hw_all "up-paused-state" "$UP_WANT interrupted=1 pause=0"
reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=paused pause=1 $UP_FIX
send UserPromptSubmit --arg prompt "fix it"
ck "up-paused-prompt-block" "{\"decision\":\"block\",\"reason\":\"$REASON\"}" "$(out)"
hw_all "up-paused-prompt-state" "${UP_WANT/dirty=3/dirty=4} pause=0"
for ph in armed stopped; do
  reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=$ph pause=1 $UP_FIX
  send PreToolUse --arg tool_name Bash
  hw_all "up-$ph-pause-flag-kept" "phase=queued kind=forced pause=1"
done
# standby: nothing to upgrade, a suppress the planned flow already holds stays as it is
reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=standby skip=0 armed_key=KA armed_win=5h armed_resets=111
send PreToolUse --arg tool_name Bash
hw_all "up-standby-untouched" "phase=queued kind=forced skip=0 suppress=0 suppress_key="
# from standby nothing is taken over, so the user's skip stays
reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=standby skip=1
send PreToolUse --arg tool_name Bash
hw_all "up-standby-skip-kept" "phase=queued kind=forced skip=1"
reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=standby suppress=1 suppress_key=K0 suppress_win=7d suppress_resets=9 armed_key=KA armed_win=5h armed_resets=111
send PreToolUse --arg tool_name Bash
hw_all "up-standby-keeps-suppress" "phase=queued kind=forced suppress=1 suppress_key=K0 suppress_win=7d suppress_resets=9"
# /compact cannot be typed: no compact is coming, so everything the upgrade wrote is put back
# (the phase, its time, suppress*, pending_inject, the planned flow's other fields) and the switch is direct
UP_ALL="phase kind phase_at skip suppress suppress_key suppress_win suppress_resets dirty armed_key armed_win armed_resets cheap_obs pending_inject woken stop_pending interrupted pc_pid progress"
snap() { local k out=''; for k in $UP_ALL; do out+="$k=$(ic "$k") "; done; printf '%s' "$out"; }
# (under the user's skip that phase would lead to a compact all the same: the flow ends as the command ends it)
for ph in armed stopped; do
  for kind in main sub prompt; do for sk in '' -skip; do
    reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"
    ic_state phase=$ph phase_at=$((NOW - 50)) $UP_FIX cheap_obs="KA 1 2" skip=$([ -z "$sk" ] && echo 0 || echo 1) dirty=3 progress=/x/own.tsv woken=0a1b-2c
    before="$(snap)"
    case "$kind" in
      main) FAKE_FAIL_SEND_KEYS=1 send PreToolUse --arg tool_name Bash ;;
      sub) FAKE_FAIL_SEND_KEYS=1 send PreToolUse --arg tool_name Bash --arg agent_id a1 ;;
      # (the forced flow alone: through the entry the planned flow would count the prompt)
      prompt) FAKE_FAIL_SEND_KEYS=1 flow forced UserPromptSubmit --arg prompt "fix it" ;;
    esac
    if [ -z "$sk" ]; then ck "up-sendfail-$ph-$kind-restored" "$before" "$(snap)"
    else hw_all "up-sendfail-$ph-$kind-skip" "phase=standby kind= skip=1 suppress=0 pending_inject=$([ $ph = stopped ] || echo cancel) woken= dirty=3 armed_key=KA armed_win=5h armed_resets=111 progress=/x/own.tsv stop_pending=0 interrupted=0 pc_pid=0"; fi
    ck "up-sendfail-$ph-$kind$sk-prompt-gone" "gone" "$([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo gone)"
    ck "up-sendfail-$ph-$kind$sk-direct" "cswap switch 2" "$(switched)"
    ck "up-sendfail-$ph-$kind$sk-quiet" "" "$(out)"
  done; done
done
# /compact cannot be typed from paused: everything is put back, the flag too, except under the user's skip
for sk in 0 1; do
  reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"
  ic_state phase=paused pause=1 phase_at=$((NOW - 50)) $UP_FIX cheap_obs="KA 1 2" dirty=3 woken= skip=$sk
  before="$(snap) pause=$(ic pause)"
  FAKE_FAIL_SEND_KEYS=1 send PreToolUse --arg tool_name Bash
  if [ $sk = 0 ]; then ck "up-sendfail-paused-restored" "$before" "$(snap) pause=$(ic pause)"
  else hw_all "up-sendfail-paused-skip" "phase=standby kind= skip=1 pause=0 suppress=0 pending_inject= dirty=3"; fi
  ck "up-sendfail-paused-direct-$sk" "cswap switch 2" "$(switched)"
done
# up-below-threshold: the conditions hold but the context is 1000 tokens: the planned flow's phase is not
# upgraded (every field as it was, like after a failed /compact) and the switch is direct
for ph in armed stopped; do
  reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"
  ic_state phase=$ph phase_at=$((NOW - 50)) $UP_FIX cheap_obs="KA 1 2" skip=1 dirty=3 progress=/x/own.tsv
  mkdir -p "$(dirname "$TP")"; tpa 0 1000 0 > "$TP"
  before="$(snap)"
  send PreToolUse --arg tool_name Bash
  ck "up-below-threshold-$ph" "$before" "$(snap)"
  ck "up-below-threshold-$ph-direct" "cswap switch 2" "$(switched)"
  ck "up-below-threshold-$ph-keys" "" "$(keys)"
  ck "up-below-threshold-$ph-quiet" "" "$(out)"
  rm -f "$TP"
done
# a subagent starts it while the main agent only waits for its subagents: the main agent hears no stop request, so only
# 繼續 tells it to go on. It is sent when the planned flow had asked it to stop (armed, stopped): a subagent that stopped
# for that would wait until another one reports. Not under the pause flag (/smart-compact-pause): the user asked it to
# wait. A flag carried in armed or stopped stays for the next planned switch; leaving paused uses it up
for row in armed:0:1 stopped:0:1 standby:0:0 paused:1:0 armed:1:0 stopped:1:0; do
  IFS=: read -r ph flag int <<< "$row"
  name=$ph keep=$flag
  if [ $ph = paused ]; then keep=0; elif [ $flag = 1 ]; then name=$ph-flag; fi
  reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"
  ic_state phase=$ph pause=$flag
  send PreToolUse --arg tool_name Bash --arg agent_id a1
  hw_all "sub-idle-$name-start" "phase=queued interrupted=$int stop_pending=1 pause=$keep"
  send PreCompact --arg trigger manual
  : > "$FAKE_LOG"; box empty "2 1 0"; send PostCompact --arg trigger manual
  ck "sub-idle-$name-switched" "cswap switch 2" "$(switched)"
  ck "sub-idle-$name-resume" "$([ $int = 0 ] || printf %s "$EXP_CONT")" "$(keys)"
  hw_all "sub-idle-$name-done" "phase=standby interrupted=0 stop_pending=0 pause=$keep"
done
# (a main agent that is at work after all still gets the stop request at its next tool call)
reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=armed
send PreToolUse --arg tool_name Bash --arg agent_id a1
send PostToolUse --arg tool_name Bash
ck "sub-busy-armed-stop" "$(ctx PostToolUse)" "$(out)"
hw_all "sub-busy-armed-state" "phase=queued interrupted=1 stop_pending=0"
# a skip sent while the agent was at work goes to the agent (the entry, marker_up): the account ran out by then
CANCEL="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_CANCEL_TEXT"' _ "$T/hooks/smart-compact-planned.sh")"
skip_at_work() {
  local up; read -r up _ < /proc/uptime
  ic_state phase=stopped marker_up="$up" $UP_FIX skip=0 dirty=3; SMART_COMPACT_SKIP_AT_WORK_SEC=60 send UserPromptSubmit --arg prompt "/smart-compact-skip"
}
# ... with a compact to come it is told to stop only, and the skip is not sent again after the compact
reset; box empty "2 1 0"; seq_set "switch 2"; skip_at_work
ck "skip-at-work-compact-out" "rc=0 $(ctx UserPromptSubmit)" "rc=$RC $(out)"
ck "skip-at-work-compact-keys" "$EXP_COMPACT" "$(keys)"
hw_all "skip-at-work-compact-state" "phase=queued kind=forced interrupted=1 stop_pending=0 skip=1"
ck "skip-at-work-compact-not-kept" "none" "$([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo none)"
[ -f "$SDIR/turn_start" ] && pass "skip-at-work-compact-stamp" "turn_start" || bad "skip-at-work-compact-stamp" "turn_start" "missing"
for why in small-context sendfail; do
  reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"
  if [ $why = sendfail ]; then FAKE_FAIL_SEND_KEYS=1 skip_at_work
  else mkdir -p "$(dirname "$TP")"; tpa 0 1000 0 > "$TP"; skip_at_work; rm -f "$TP"; fi
  ck "skip-at-work-$why-direct" "cswap switch 2" "$(switched)"
  ck "skip-at-work-$why-out" "rc=0 $CANCEL" "rc=$RC $(jq -r .hookSpecificOutput.additionalContext "$T/out")"
  hw_all "skip-at-work-$why-state" "phase=standby kind= skip=1 dirty=4"
done
for c in pause resume; do
  reset; box empty "2 1 0"; seq_set "switch 2"
  read -r up _ < /proc/uptime; ic_state phase=stopped marker_up="$up" $UP_FIX skip=0
  SMART_COMPACT_SKIP_AT_WORK_SEC=60 send UserPromptSubmit --arg prompt "/smart-compact-$c"
  ck "$c-after-marker" "block " "$(jq -r .decision "$T/out") $(switched)$(keys)$([ -e "$SDIR/turn_start" ] && echo stamped)"
done
# the compact fails and something else (a PreCompact) already moved the phase on: left alone
reset; box empty "2 1 0"; seq_set "switch 2" "switch 2"; ic_state phase=armed $UP_FIX
FAKE_FAIL_SEND_KEYS=1 FAKE_ON_CAPTURE="sed -i 's/^phase=armed\$/phase=to-compact/' '$SDIR/smart-compact-state'" \
  send PreToolUse --arg tool_name Bash
ck "up-moved-on-skip" "skip=1 phase=to-compact kind=planned suppress=0" "skip=$(ic skip) phase=$(ic phase) kind=$(ic kind) suppress=$(ic suppress)"
# the planned flow moves on between the forced flow's unlocked check and its locked re-read
# (the fake tmux's capture-pane runs inside that window): the forced flow backs off, and since the
# planned flow's own /compact is now lined up, nothing is switched before it (its PostCompact switches)
reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"; ic_state phase=armed skip=0
FAKE_ON_CAPTURE="sed -i 's/^phase=armed\$/phase=to-compact/' '$SDIR/smart-compact-state'" \
  send PreToolUse --arg tool_name Bash
ck "ic-moved-on-skip" "skip=0 phase=to-compact kind=planned suppress=0" "skip=$(ic skip) phase=$(ic phase) kind=$(ic kind) suppress=$(ic suppress)"
ck "ic-moved-on-not-switched" "rc=0 out=" "rc=$RC out=$(out)$(switched)"
ck "ic-moved-on-keys" "" "$(keys)"

# /compact cannot be typed and the planned flow writes a skip inside that window (its
# /smart-compact-skip ran after the upgrade and before the restore): the restore must not drop
# it. The forced flow never writes skip, so whatever the file holds stays.
for ph in armed stopped; do
  pend="$([ $ph = stopped ] || echo cancel)"
  reset; box empty "2 1 0"; seq_set "switch 2" "switch 2" "switch 2"; ic_state phase=$ph $UP_FIX skip=0
  FAKE_FAIL_SEND_KEYS=1 FAKE_ON_SEND="sed -i 's/^skip=0\$/skip=1/' '$SDIR/smart-compact-state'" \
    send PreToolUse --arg tool_name Bash
  ck "up-sendfail-$ph-concurrent-skip-kept" "skip=1 phase=standby kind= $pend" "skip=$(ic skip) phase=$(ic phase) kind=$(ic kind) $(ic pending_inject)"
  ck "up-sendfail-$ph-concurrent-skip-direct" "cswap switch 2" "$(switched)"
  # the same failure with no write in the window: the old skip stays
  reset; box empty "2 1 0"; seq_set "switch 2" "switch 2"; ic_state phase=$ph $UP_FIX skip=1
  FAKE_FAIL_SEND_KEYS=1 send PreToolUse --arg tool_name Bash
  ck "up-sendfail-$ph-no-concurrent-skip-restored" "skip=1 phase=standby kind= $pend" "skip=$(ic skip) phase=$(ic phase) kind=$(ic kind) $(ic pending_inject)"
done

# kind=forced is the forced flow's only while a phase of it is there: a standby file that still says
# kind=forced is nobody's (the reader drops the kind), so the flow starts at the gate instead of
# treating it as another hook's start (rc 2, no gate, no switch); an armed phase with kind=forced
# is not a forced phase either and is upgraded like any armed phase.
reset; box empty "2 1 0"; seq_set "switch 2"
printf '%s\n' phase=standby kind=forced phase_at="$(date +%s)" dirty=0 skip=0 suppress=0 > "$SDIR/smart-compact-state"
send PreToolUse --arg tool_name Bash
ck "stale-kind-standby-starts" "$EXP_COMPACT" "$(keys)"
hw_all "stale-kind-standby-state" "phase=queued kind=forced interrupted=1"
reset; box empty "2 1 0"; seq_set "switch 2"
printf '%s\n' phase=armed kind=forced phase_at="$(date +%s)" dirty=0 skip=0 suppress=0 > "$SDIR/smart-compact-state"
send PreToolUse --arg tool_name Bash
ck "stale-kind-armed-starts" "$EXP_COMPACT" "$(keys)"
hw_all "stale-kind-armed-state" "phase=queued kind=forced interrupted=1"

# A prompt in stopped reaches both flows: the planned flow pauses (no takeover, so no helper call
# outside the lock and no window between its read and its write any more), the forced flow
# upgrades. Whichever runs first, the end is the forced flow's queued with suppress for the armed
# window: from paused the upgrade is the same as from stopped (the pause flag is used up).
for order in planned-first forced-first; do
  reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=stopped pause=1 $UP_FIX
  case $order in
    planned-first) flow planned UserPromptSubmit --arg prompt "hello"; mid="$(ic phase)"; flow forced UserPromptSubmit --arg prompt "hello" ;;
    forced-first) flow forced UserPromptSubmit --arg prompt "hello"; mid="$(ic phase)"; flow planned UserPromptSubmit --arg prompt "hello" ;;
  esac
  ck "up-stopped-prompt-$order-mid" "$([ $order = planned-first ] && echo paused || echo queued)" "$mid"
  hw_all "up-stopped-prompt-$order-state" "phase=queued kind=forced skip=1 suppress=1 suppress_key=KA dirty=4 pause=$([ $order = planned-first ] && echo 0 || echo 1)"
  ck "up-stopped-prompt-$order-prompt" "hello" "$(cat "$SDIR/smart-compact-prompt" 2>/dev/null)"
  ck "up-stopped-prompt-$order-keys" "$EXP_COMPACT" "$(keys)"
done

# ---- the two flows on the same event, run one after the other in either order ----
# Each order is pinned with flow(). From armed the planned flow only counts the prompt and the
# forced flow upgrades armed itself. From stopped the planned flow takes it over first (standby
# with suppress) and the forced flow upgrades that. The result is the same either way.
RACE_WANT="phase=queued kind=forced skip=1 suppress=1 suppress_key=KA suppress_win=5h suppress_resets=111 dirty=4 armed_key=KA armed_win=5h armed_resets=111 stop_pending=0 interrupted=0"
for ph in armed stopped; do
  for order in "planned forced" "forced planned"; do
    o="${order// /-}"
    reset; box empty "2 1 0"; seq_set "switch 2"; ic_state phase=$ph armed_key=KA armed_win=5h armed_resets=111 dirty=3 skip=1
    for f in $order; do flow "$f" UserPromptSubmit --arg prompt "do it"; done
    hw_all "up-race-$ph-$o-state" "$RACE_WANT"
    ck "up-race-$ph-$o-block" "{\"decision\":\"block\",\"reason\":\"$REASON\"}" "$(cat "$T/out-forced")"
    ck "up-race-$ph-$o-keys" "$EXP_COMPACT" "$(keys)"
    ck "up-race-$ph-$o-prompt" "do it" "$(cat "$SDIR/smart-compact-prompt")"
  done
done

# ---- a phase of the forced flow, seen by the planned flow ----
# queued: the planned flow reads standby: no takeover (no helper call), no TTL, no phase change.
# What it does on these events anyway (dirty, progress, progress_done) is written next to the
# forced flow's phase, kind and fields, which stay as they were.
OWN_FIX="stop_pending=1 interrupted=0 pc_pid=0 dirty=2 suppress=1 suppress_key=KA suppress_win=5h suppress_resets=111 armed_key=KA armed_win=5h armed_resets=111"
OWN_KEYS="phase kind phase_at stop_pending interrupted pc_pid suppress suppress_key suppress_win suppress_resets armed_key armed_win armed_resets pending_inject skip"
osnap() { local k out=''; for k in $OWN_KEYS; do out+="$k=$(ic "$k") "; done; printf '%s' "$out"; }
for p in queued stopping; do
  reset; hw_state phase=$p phase_at=$((NOW - 5)) $OWN_FIX; before="$(osnap)"
  flow planned UserPromptSubmit --arg prompt "hello"
  ck "own-prompt-$p-kept" "$before" "$(osnap)"
  ck "own-prompt-$p-dirty" "3" "$(ic dirty)"
  ck "own-prompt-$p-no-takeover" "" "$(cat "$FAKE_LOG")"
done
# a prompt through the entry: the forced flow delivers the stop request, the planned flow counts it
reset; hw_state phase=queued phase_at=$((NOW - 5)) $OWN_FIX
send UserPromptSubmit --arg prompt "hello"
ck "own-prompt-entry-out" "$(ctx UserPromptSubmit)" "$(out)"
hw_all "own-prompt-entry-state" "phase=queued kind=forced stop_pending=0 interrupted=1 dirty=3 suppress=1 suppress_key=KA"
# a unit completed (its progress file is written and its done count recorded) while the forced flow owns the phase
PRG="$T/group/.problem-router/progress/own.tsv"; prog "$PRG" '#1.1=done'
PRGP="$(cd "$(dirname "$PRG")" && pwd -P)/own.tsv"
reset; hw_state phase=stopping phase_at=$((NOW - 5)) $OWN_FIX; before="$(osnap)"
flow planned PostToolUse --arg tool_name Bash --argjson tool_input "{\"command\":\"bash $LOG_SH $PRG '#1.1' a b c done\"}"
ck "own-ptu-recorded" "progress=$PRGP progress_done=1" "progress=$(ic progress) progress_done=$(ic progress_done)"
ck "own-ptu-kept" "$before" "$(osnap)"
ck "own-ptu-quiet" "" "$(cat "$T/out-planned")"
# TTL: a forced phase far past the planned flow's timeouts is not expired by the planned flow
reset; hw_state phase=compacting phase_at=$((NOW - 5000)) $OWN_FIX; before="$(osnap)"
flow planned Stop
ck "own-ttl-kept" "$before" "$(osnap)"
# PreCompact (manual or auto): not a takeover, only dirty
for trig in manual auto; do
  reset; hw_state phase=queued phase_at=$((NOW - 5)) $OWN_FIX; before="$(osnap)"
  flow planned PreCompact --arg trigger $trig
  ck "own-precompact-$trig" "$before dirty=3 log=" "$(osnap) dirty=$(ic dirty) log=$(cat "$FAKE_LOG")"
done
# PostCompact: compacting kind=forced is not the planned flow's: no switch, no waiting, no change
reset; hw_state phase=compacting phase_at=$((NOW - 5)) $OWN_FIX; before="$(osnap)"
flow planned PostCompact --arg trigger manual
ck "own-postcompact" "$before rc=0 log=" "$(osnap) rc=$FRC log=$(cat "$FAKE_LOG")"
# Notification: the upgrade turned stopped into queued; nothing is sent
reset; hw_state phase=queued phase_at=$((NOW - 5)) $OWN_FIX; before="$(osnap)"
box empty "2 1 0"
flow planned Notification --arg notification_type idle_prompt
ck "own-notification" "$before keys=" "$(osnap) keys=$(keys)"
# ... also when the upgrade lands after the planned flow's own checks (the fake tmux's capture-pane runs
# between them and the lock): its re-read finds queued, nothing is sent, and its inputbox_fail reset is not lost
reset; box empty "2 1 0"; ic_state phase=stopped phase_at=$((NOW - 5)) inputbox_fail=1 dirty=2
FAKE_ON_CAPTURE="sed -i 's/^phase=stopped\$/phase=queued/; s/^kind=planned\$/kind=forced/' '$SDIR/smart-compact-state'" \
  flow planned Notification --arg notification_type idle_prompt
ck "own-notification-race" "phase=queued kind=forced keys= inputbox_fail=0" "phase=$(ic phase) kind=$(ic kind) keys=$(keys) inputbox_fail=$(ic inputbox_fail)"
# __planned_wait_abort: a waiting that kind names the forced flow's is not the planned flow's wait
wa() { bash -c '. "$1/smart-compact-common.sh"; SDIR="$2"
  eval "$(sed -n "/^__planned_wait_abort() {/,/^}/p" "$1/hooks/smart-compact-planned.sh")"
  __planned_wait_abort; echo "rc=$?"' _ "$T" "$SDIR"; }
reset; ic_state phase=waiting;                    ck "own-wait-planned" "rc=0" "$(wa)"
reset; hw_state phase=waiting pc_pid=$CLEAN_PID;  ck "own-wait-forced-aborts" "rc=1" "$(wa)"
reset; ic_state phase=compacting;                 ck "own-wait-not-waiting" "rc=1" "$(wa)"

# ---- the forced flow's writes keep the planned flow's fields, and leave its phases alone ----
PL_KEYS="dirty skip suppress suppress_key suppress_win suppress_resets progress progress_done armed_key armed_win armed_resets cheap_obs inputbox_fail woken"
PL_FIX="dirty=5 skip=1 suppress=1 suppress_key=KA suppress_win=5h suppress_resets=111 progress=/x/own.tsv progress_done=2 armed_key=KA armed_win=5h armed_resets=111 cheap_obs=KA-1-2 inputbox_fail=1 woken=0a1b-2c"
plsnap() { local k out=''; for k in $PL_KEYS; do out+="$k=$(ic "$k") "; done; printf '%s' "$out"; }
reset; hw_state phase=queued $PL_FIX; before="$(plsnap)"
send Stop
ck "sh-forced-stop-keeps-planned" "phase=stopping kind=forced $before" "phase=$(ic phase) kind=$(ic kind) $(plsnap)"
reset; hw_state phase=compacting $PL_FIX; before="$(plsnap)"
send PreToolUse --arg tool_name Bash
ck "sh-forced-idle-keeps-planned" "phase=standby kind= $before" "phase=$(ic phase) kind=$(ic kind) $(plsnap)"
# the forced flow's idle never touches a phase of the planned flow
for ph in armed stopped to-compact compacting waiting continuing; do
  reset; ic_state phase=$ph phase_at=$((NOW - 5)) $PL_FIX; before="phase=$(ic phase) kind=$(ic kind) phase_at=$(ic phase_at) $(plsnap)"
  flow forced SessionStart --arg source startup
  ck "sh-forced-idle-leaves-$ph" "$before" "phase=$(ic phase) kind=$(ic kind) phase_at=$(ic phase_at) $(plsnap)"
done

# ---- a skip given while the forced flow owns the phase outlives it ----
# (/smart-compact-skip is for the window, #98: the forced flow's end in standby, whatever it is, keeps it;
# the planned flow's SessionStart clears it, see smart-compact-planned.sh)
reset; hw_state phase=compacting phase_at=$((NOW - 5)); box empty "2 1 0"
flow planned UserPromptSubmit --arg prompt "/smart-compact-skip"
ck "skip-in-forced-window" "phase=compacting kind=forced skip=1" "phase=$(ic phase) kind=$(ic kind) skip=$(ic skip)"
send PostCompact --arg trigger manual
ck "skip-kept-postcompact" "phase=standby kind= skip=1" "phase=$(ic phase) kind=$(ic kind) skip=$(ic skip)"
reset; hw_state phase=compacting skip=1 skip_key=KA skip_win=5h skip_resets=111; box draft "16 1 0"; seq_set "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
ck "skip-kept-compact-failed" "phase=standby kind= skip=1 KA 5h 111" "phase=$(ic phase) kind=$(ic kind) skip=$(ic skip) $(ic skip_key) $(ic skip_win) $(ic skip_resets)"
reset; hw_state phase=stopping phase_at=$((NOW - 200)) skip=1
send Stop
ck "skip-kept-ttl" "phase=standby kind= skip=1" "phase=$(ic phase) kind=$(ic kind) skip=$(ic skip)"
reset; hw_state phase=waiting skip=1 pc_pid=$CLEAN_PID
flow forced SessionStart --arg source startup
ck "skip-kept-forced-sessionstart" "phase=standby kind= skip=1" "phase=$(ic phase) kind=$(ic kind) skip=$(ic skip)"

# ---- SessionStart while the forced flow owns the phase: both flows reset, nothing of it stays ----
SS_WANT="phase=standby kind= stop_pending=0 interrupted=0 pc_pid=0 dirty=2"
reset; hw_state phase=compacting stop_pending=1 interrupted=1 pc_pid=$CLEAN_PID dirty=2
send SessionStart --arg source startup
hw_all "ss-forced-entry" "$SS_WANT"
for order in "planned forced" "forced planned"; do
  reset; hw_state phase=compacting stop_pending=1 interrupted=1 pc_pid=$CLEAN_PID dirty=2
  printf x > "$SDIR/smart-compact-prompt"
  for f in $order; do flow "$f" SessionStart --arg source startup; done
  hw_all "ss-forced-${order// /-}" "$SS_WANT"
  ck "ss-forced-${order// /-}-prompt" "gone" "$([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo gone)"
done

# ---- files an older version left behind are not read, written or deleted ----
# (ideal-compact-state, hwap-compact-state, hwap-compact-prompt in the session directory)
old_files() {
  printf '%s\n' phase=to-compact skip=1 > "$SDIR/ideal-compact-state"
  printf '%s\n' phase=queued stop_pending=1 interrupted=1 > "$SDIR/hwap-compact-state"
  printf 'old blocked prompt' > "$SDIR/hwap-compact-prompt"
}
old_sum() { cksum "$SDIR"/ideal-compact-state "$SDIR"/hwap-compact-state "$SDIR"/hwap-compact-prompt 2>&1; }
reset; box empty "2 1 0"; seq_set "switch 2"; old_files; sum0="$(old_sum)"
send PreToolUse --arg tool_name Bash
ck "old-files-start-out" "$(ctx PreToolUse)" "$(out)"
ck "old-files-start-keys" "$EXP_COMPACT" "$(keys)"
hw_all "old-files-start-state" "phase=queued kind=forced interrupted=1"
ck "old-files-start-untouched" "$sum0" "$(old_sum)"
reset; old_files; sum0="$(old_sum)"
send PostToolUse --arg tool_name Bash; o1="$(out)"
send UserPromptSubmit --arg prompt "hello"
ck "old-files-no-stop-delivered" "" "$o1$(out)"
ck "old-files-quiet-untouched" "$sum0" "$(old_sum)"
reset; box empty "2 1 0"; old_files; hw_state phase=compacting; sum0="$(old_sum)"
send PostCompact --arg trigger manual
ck "old-files-postcompact" "keys= state=standby" "keys=$(keys) state=$(hw phase)"
ck "old-files-postcompact-untouched" "$sum0" "$(old_sum)"

# another hook starts the flow inside the same window: this event passes
# like one arriving while queued (a user prompt is not blocked, starts a turn
# and carries a waiting stop request)
# (under the state lock, as the other hook's __forced_start writes it: the entry runs the planned flow next to the forced
# one, and an unlocked write can land inside the planned flow's locked read and write of the same file, which then
# puts the old phase back, #104)
printf '%s\n' "printf '%s\\n' phase=queued kind=forced phase_at=\$(date +%s) stop_pending=1 > '$SDIR/smart-compact-state'" > "$T/race-hw.sh"
race_hw="flock '$SDIR/smart-compact-state.lock' bash '$T/race-hw.sh'"
reset; box empty "2 1 0"; seq_set "switch 2"
FAKE_ON_CAPTURE="$race_hw" send UserPromptSubmit --arg prompt "hello"
ck "race-prompt-out" "$(ctx UserPromptSubmit)" "$(out)"
ck "race-prompt-keys" "" "$(keys)"
hw_all "race-prompt-state" "phase=queued interrupted=1 stop_pending=0"
[ -f "$SDIR/turn_start" ] && pass "race-prompt-stamp" "turn_start" || bad "race-prompt-stamp" "turn_start" "missing"
reset; box empty "2 1 0"; seq_set "switch 2"
FAKE_ON_CAPTURE="$race_hw" send PreToolUse --arg tool_name Bash --arg agent_id a1
ck "race-sub-quiet" "" "$(out)$(keys)$(switched)"
hw_all "race-sub-state" "phase=queued stop_pending=1"

# ---- Stop, PreCompact, timeouts, SessionStart ----
reset; hw_state phase=queued
send Stop
ck "stop-queued" "stopping" "$(hw phase)"
[ -f "$SDIR/turn_stop" ] && pass "stop-stamp" "turn_stop" || bad "stop-stamp" "turn_stop" "missing"
for ph in queued stopping; do
  for trig in manual auto; do
    reset; hw_state phase=$ph stop_pending=1
    send PreCompact --arg trigger $trig
    hw_all "precompact-$ph-$trig" "phase=compacting stop_pending=0"
  done
done
reset; hw_state phase=idle
send PreCompact --arg trigger manual
ck "precompact-idle" "standby" "$(hw phase)"
reset; hw_state phase=stopping phase_at=$((NOW - 200)) interrupted=1
printf 'x' > "$SDIR/smart-compact-prompt"
send PreToolUse --arg tool_name Bash
hw_all "ttl-stopping" "phase=standby kind= interrupted=0"
[ ! -e "$SDIR/smart-compact-prompt" ] && pass "ttl-prompt-gone" "removed" || bad "ttl-prompt-gone" "removed" "kept"
reset; hw_state phase=stopping phase_at=$((NOW - 60))
send PreToolUse --arg tool_name Bash
ck "ttl-stopping-fresh" "stopping" "$(hw phase)"
reset; hw_state phase=compacting phase_at=$((NOW - 1000))
send Stop
ck "ttl-compacting" "standby" "$(hw phase)"
reset; sleep 0 & dead=$!; wait "$dead"; hw_state phase=waiting pc_pid=$dead
send Stop
ck "ttl-waiting-dead" "standby" "$(hw phase)"
reset; hw_state phase=waiting pc_pid=$CLEAN_PID
send Stop
ck "ttl-waiting-alive" "waiting" "$(hw phase)"
# a PostCompact that exited but was never reaped (a zombie: its parent does not wait for it) is gone too
bash -c 'sleep 0 & echo $! > "$1"; exec sleep 300' _ "$T/zombie" & ZP=$!; KILLS+=("$ZP")
for ((i = 0; i < 50; i++)); do z="$(cat "$T/zombie" 2>/dev/null)"; [ -n "$z" ] && [ "$(sed 's/.*) //; s/ .*//' "/proc/$z/stat" 2>/dev/null)" = Z ] && break; sleep 0.1; done
reset; hw_state phase=waiting pc_pid="$z"
send Stop
ck "ttl-forced-waiting-zombie" "standby" "$(hw phase)"
# the forced flow's waiting that timed out leaves its board line as it was: the round does not wait for a compacted session
reset; sleep 0 & dead=$!; wait "$dead"; hw_state phase=waiting pc_pid=$dead
printf 'started %s\ngen g1\nsession sess1 compacted %s\n' "$NOW" "$NOW" > "$SC_TMP_BASE/smart-compact-round"
send Stop
ck "ttl-forced-waiting-board-kept" "standby|session sess1 compacted $NOW" "$(hw phase)|$(grep '^session ' "$SC_TMP_BASE/smart-compact-round" 2>/dev/null)"
for src in startup resume clear compact; do
  reset; hw_state phase=queued stop_pending=1 interrupted=1
  send SessionStart --arg source $src
  if [ $src = compact ]; then exp="queued forced"; else exp="standby "; fi
  ck "sessionstart-$src" "$exp" "$(hw phase) $(hw kind)"
done
# a prompt file left behind with no state file is removed too
reset; printf 'x' > "$SDIR/smart-compact-prompt"
send SessionStart --arg source startup
ck "sessionstart-orphan-prompt" "gone" "$([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo gone)"

# queued: a user prompt passes and starts a turn
reset; hw_state phase=queued; seq_set "switch 2"
send UserPromptSubmit --arg prompt "hello"
ck "queued-prompt" "rc=0 out= log=" "rc=$RC out=$(out) log=$(cat "$FAKE_LOG")"
[ -f "$SDIR/turn_start" ] && pass "queued-prompt-stamp" "turn_start" || bad "queued-prompt-stamp" "turn_start" "missing"

# ---- PostCompact ----
pc() {  # <screen> <cursor> <seq...|-> then state args via PC_STATE
  box "$1" "$2"; shift 2
  reset; [ "$1" = - ] || seq_set "$@"
  hw_state phase=compacting $PC_STATE
  send PostCompact --arg trigger manual
}
PC_STATE="interrupted=1" pc empty "2 1 0" "switch 2" "switch 2"
ck "pc-interrupted-switch" "cswap switch 2" "$(switched)"
ck "pc-interrupted-confirmed" "0" "$(grep -c -e '--exclude' "$FAKE_LOG")"
ck "pc-interrupted-keys" "$EXP_CONT" "$(keys)"
ck "pc-interrupted-state" "standby rc=0" "$(hw phase) rc=$RC"
PC_STATE="interrupted=0" pc empty "2 1 0" -
ck "pc-waiting-agent-nothing" "" "$(keys)"
ck "pc-waiting-agent-state" "standby" "$(hw phase)"
# a draft: the hook presses nothing itself and leaves 繼續 to a follower that runs once it is over (#135); this
# screen never changes, so the follower's Ctrl+S does not empty the box and nothing more goes out
PC_STATE="interrupted=1" pc draft "16 1 0" -
ck "pc-draft-hook-no-keys" "" "$(keys)"
for ((i = 0; i < 100; i++)); do grep -q 'restore follower done' "$SDIR/smart-compact-restore.log" 2>/dev/null && break; sleep 0.1; done
ck "pc-draft-follower" "C-s|1" "$(keys | sed 's/.* //' | paste -sd'|')|$(grep -c '繼續 not sent' "$SDIR/smart-compact-restore.log" 2>/dev/null)"
# the blocked prompt, put back in the box by Claude Code: CR only when it is still exactly there
box restored "11 2 0"; reset; hw_state phase=compacting
printf '%s' $'fix the bug\nin main.c' > "$SDIR/smart-compact-prompt"
send PostCompact --arg trigger manual
ck "pc-prompt-restored-cr" "$EXP_CR" "$(keys)"
ck "pc-prompt-restored-state" "standby gone" "$(hw phase) $([ -e "$SDIR/smart-compact-prompt" ] && echo kept || echo gone)"
box draft "16 1 0"; reset; hw_state phase=compacting
printf '%s' $'fix the bug\nin main.c' > "$SDIR/smart-compact-prompt"
send PostCompact --arg trigger manual
ck "pc-prompt-other-draft" "" "$(keys)"
grep -q 'blocked prompt was not resubmitted (input box: differs)' "$T/err" && pass "pc-prompt-other-note" "stderr" || bad "pc-prompt-other-note" "stderr" "$(cat "$T/err")"
box empty "2 1 0"; reset; hw_state phase=compacting interrupted=1
printf '%s' 'fix it' > "$SDIR/smart-compact-prompt"
send PostCompact --arg trigger manual
# an empty box: the user cleared the prompt Claude Code put back, so nothing is sent (a slash command,
# which Claude Code never puts back, is typed back: tests/smart-compact-draft.sh)
ck "pc-prompt-empty-not-sent" "" "$(keys)"
box empty "2 1 0"; reset; hw_state phase=compacting
printf '%s' $'two\nlines' > "$SDIR/smart-compact-prompt"
send PostCompact --arg trigger manual
ck "pc-prompt-multiline-empty" "" "$(keys)"
for ph in idle queued stopping waiting; do
  box empty "2 1 0"; reset; hw_state phase=$ph interrupted=1 pc_pid=$CLEAN_PID
  send PostCompact --arg trigger manual
  ck "pc-in-$ph" "${ph/idle/standby}||" "$(hw phase)|$(keys)|$(out)"
done

# a kill while waiting for an account: back to idle, nothing typed, exit 1
box empty "2 1 0"; reset; hw_state phase=compacting interrupted=1
seq_set "wait $((NOW + 600)) $((NOW + 500))"
jq -n --arg tp "$TP" '{session_id: "sess1", transcript_path: $tp, hook_event_name: "PostCompact", trigger: "manual"}' \
  | "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err" & PC=$!
KILLS+=("$PC")
for _ in $(seq 50); do [ "$(hw phase)" = waiting ] && break; sleep 0.1; done
# pc_pid is the forced flow, a live child of the entry ($PC), no longer the entry itself
pc_pid="$(hw pc_pid)"
ck "pc-kill-waiting" "waiting alive parent=$PC" "$(hw phase) $(kill -0 "$pc_pid" 2>/dev/null && echo alive || echo dead) parent=$(awk '/^PPid:/ { print $2 }' "/proc/$pc_pid/status" 2>/dev/null)"
# (a list file of this session's, as a waiting gate leaves it: it goes with the wait)
mkdir -p "$SC_TMP_BASE"; printf '%s g1\nsidZ\tp\t-\tbusy\t-\n' "$(date +%s)" > "$SC_TMP_BASE/smart-compact-round-list.sess1"
sleep 0.3; kill -TERM "$PC"; wait "$PC"; RC=$?
ck "pc-kill" "rc=1 standby keys=" "rc=$RC $(hw phase) keys=$(keys)"
ck "list-dropped-on-signal-forced" "absent" "$([ -e "$SC_TMP_BASE/smart-compact-round-list.sess1" ] && echo present || echo absent)" "a TERM while the forced flow waits for an account: the session's list file is gone"

# ---- the round board: PreCompact/PostCompact mark this session's progress ----
# Whoever sent the compact and whatever the flow is doing (here: standby), as long as the board
# is there. The hook's output and keys stay as they were. A PostCompact that is no compact of the
# flow is held while the board is there (__forced_hold_foreign, tests/smart-compact-round.sh has the rows
# for the hold itself): these rows look at the board while it holds (the stub helper's planned answer
# is never `stay`, so nothing here ends the round), then delete the board to let it go.
BOARD="$SC_TMP_BASE/smart-compact-round"
export SMART_COMPACT_ROUND_POLL_SEC=1
rb_mark() { grep -c "^session sess1 $1 [0-9][0-9]*\$" "$BOARD" 2>/dev/null; }
rb_lines() { grep -c '^session ' "$BOARD" 2>/dev/null; }
# send_held <event> [jq args]: `send` in the background, until it holds (RC is the hook's): the hook marks the board,
# then writes phase=waiting and holds. Waited for (20 s at most), not a fixed second: under load it takes longer
send_held() {
  local i
  ( send "$@"; exit "$RC" ) & HP=$!; KILLS+=("$HP")
  for ((i = 0; i < 200; i++)); do [ "$(hw phase)" = waiting ] && break; sleep 0.1; done
}
# let_go: the round ends (the board is deleted), the held hook ends, RC is its code
# (bounded: a hook that does not end fails the row, with RC running, instead of hanging the suite).
# The delete goes through the library, under the board's lock, as every delete there does: a plain rm can land
# between the held hook's locked read and its write (its gate stamping `checked`), which puts the board back (#104)
let_go() {
  local i
  bash -c '. "$1"; __round_clear' _ "$T/smart-compact-common.sh"
  for ((i = 0; i < 100; i++)); do kill -0 "$HP" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$HP" 2>/dev/null; then kill "$HP" 2>/dev/null; RC=running; else wait "$HP"; RC=$?; fi
}
for trig in manual auto; do
  reset; rm -f "$BOARD"; printf 'started %s\n' "$NOW" > "$BOARD"; hw_state phase=idle
  send PreCompact --arg trigger $trig
  ck "precompact-marks-$trig" "compacting 1 line rc=0 out= keys=" "compacting $(rb_mark compacting) line rc=$RC out=$(out) keys=$(keys)" "PreCompact ($trig) with a board and the flow in standby: this session is compacting"
  send_held PostCompact --arg trigger $trig
  mk="compacted $(rb_mark compacted) line $(rb_lines)"
  let_go
  ck "postcompact-marks-$trig" "compacted 1 line 1 rc=0 out= keys=" "$mk rc=$RC out=$(out) keys=$(keys)" "PostCompact ($trig): the same session line is compacted, there is still one"
done
reset; rm -f "$BOARD"; printf 'started %s\n' "$NOW" > "$BOARD"; hw_state phase=queued stop_pending=1
send PreCompact --arg trigger manual
ck "precompact-marks-and-flow" "1 compacting" "$(rb_mark compacting) $(hw phase)" "the flow's own queued compact is marked too, and the flow still moves to compacting"
reset; rm -f "$BOARD"; printf 'started %s\n' "$NOW" > "$BOARD"; hw_state phase=idle
send_held PostCompact --arg trigger manual
mk="$(rb_mark compacted) line $(rb_lines)"
let_go
ck "postcompact-marks-without-precompact" "1 line 1" "$mk" "the board came up after PreCompact: PostCompact alone writes compacted"
reset; rm -f "$BOARD"; hw_state phase=idle
for ev in PreCompact PostCompact; do for trig in manual auto; do send $ev --arg trigger $trig; done; done
ck "no-round-no-file" "absent" "$([ -e "$BOARD" ] && echo present || echo absent)" "no board: a round of PreCompact/PostCompact does not make one"
reset; rm -f "$BOARD"; hw_state phase=compacting interrupted=1; box empty "2 1 0"
send PostCompact --arg trigger manual
ck "no-round-same-as-before" "standby rc=0 board=absent" "$(hw phase) rc=$RC board=$([ -e "$BOARD" ] && echo present || echo absent)" "no board, forced compacting: PostCompact ends as before and makes no board"

unset TMUX TMUX_PANE FAKE_SCREEN FAKE_CURSOR SMART_COMPACT_ROUND_POLL_SEC
exit $fail
