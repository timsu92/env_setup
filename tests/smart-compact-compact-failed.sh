#!/usr/bin/env bash
# Tests for a /compact that fails (#159), run through the entry hooks/smart-compact.sh: how a StopFailure
# is told from a subagent's or the main turn's, both flows switching without the compact and sending the
# session on, the nudged idle session, and the round board. Usage: smart-compact-compact-failed.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
export FAKE_ECHO_TYPED="$T/echo-typed"
env -i sleep 3600 & CLEAN_PID=$!
export SC_CLAUDE_PID=$CLEAN_PID
export FAKE_PANE_PID=$$
KILLS=()
trap 'kill "$CLEAN_PID" "${KILLS[@]}" 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
export FAKE_LOG="$T/fake.log"

mkdir -p "$T/hooks"
cp "$SRC/common-helpers.sh" "$SRC"/smart-compact-*.sh "$T/"
cp "$SRC/hooks/smart-compact.sh" "$SRC/hooks/smart-compact-planned.sh" "$SRC/hooks/smart-compact-forced.sh" "$T/hooks/"
chmod +x "$T"/hooks/*.sh
# As in smart-compact-forced.sh: a gate call takes the next line of $STUB_SEQ ("ok" once it is empty),
# `accounts` shows account 2 active once `cswap switch 2` is in $FAKE_LOG.
cat > "$T/hwap-helper.sh" <<'STUB'
#!/usr/bin/env bash
printf 'helper %s\n' "$*" >> "$FAKE_LOG"
if [ "${1:-}" = accounts ]; then
  if grep -q '^cswap switch 2' "$FAKE_LOG"; then a1=0 a2=1; else a1=1 a2=0; fi
  printf '1 k1 %s 1 0 0 0 0 - -\n2 k2 %s 1 0 0 0 0 - -\n' "$a1" "$a2"
  exit 0
fi
if [ "${1:-}" = current ]; then
  printf 'usage %s 40 1111 20 2222 95 98 120 3%s\n' "$(cat "$CUR_KEY_FILE")" "${STUB_REJECTED:+ rejected}"
  exit 0
fi
if { [ -z "${1:-}" ] || [ "$1" = --exclude ]; } && [ -n "${STUB_OK_ONCE_SWITCHED:-}" ] && grep -q '^cswap switch 2' "$FAKE_LOG"; then
  printf 'ok'
elif { [ -z "${1:-}" ] || [ "$1" = --exclude ]; } && [ -s "$STUB_SEQ" ]; then
  head -n1 "$STUB_SEQ"; sed -i 1d "$STUB_SEQ"
else
  printf 'ok'
fi
STUB
chmod +x "$T/hwap-helper.sh"
export STUB_SEQ="$T/seq"
export HWAP_HINT_DIR="$T/hints"
export CUR_KEY_FILE="$T/cur-key" CLAUDE_CONFIG_DIR="$T/config"
mkdir -p "$CLAUDE_CONFIG_DIR"
# login <name>: the account ~/.claude.json and the helper's `current` both name
login() {
  jq -n --arg e "$1@x.test" '{oauthAccount: {emailAddress: $e}}' > "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
  printf '%s@x.test-personal' "$1" > "$CUR_KEY_FILE"
}
seq_set() { printf '%s\n' "$@" > "$STUB_SEQ"; }

TP="$T/projects/-tmp-proj/sess1.jsonl"
mkdir -p "${TP%/*}"
SDIR="$SC_TMP_BASE/-tmp-proj/sess1"
BOARD="$SC_TMP_BASE/smart-compact-round"
FAILED="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_FAILED_TEXT"' _ "$T/smart-compact-common.sh" 2>/dev/null)"
[ -n "$FAILED" ] || FAILED='(no SMART_COMPACT_FAILED_TEXT)'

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
reset() { login one; rm -rf "$SDIR" "$T/hints"; mkdir -p "$SDIR"; : > "$FAKE_LOG"; : > "$STUB_SEQ"; : > "$TP"; rm -f "$BOARD" "$BOARD.lock"; }
ic() { sed -n "s/^$1=//p" "$SDIR/smart-compact-state" 2>/dev/null | tail -n1; }
# send <event> [jq --arg pairs]: runs the hook; RC, stdout in $T/out, stderr in $T/err. timeout: a row
# whose hook would wait for good fails instead of hanging the suite.
send() {
  local ev="$1"; shift
  jq -n --arg ev "$ev" --arg tp "$TP" "$@" \
    '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: $ev} + ($ARGS.named | del(.ev, .tp))' \
    | timeout 30 "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"
  RC=$?
}
LIMIT_TEXT="You've hit your 5-hour limit · resets 10:30am (UTC)"
# the record Claude Code writes when a /compact failed (2.1.358); ERR_TEXT: what it says after "compaction: "
err_record() {
  jq -nc --arg t "${ERR_TEXT:-$LIMIT_TEXT}" '{type: "system", subtype: "local_command", content: ("<local-command-stderr>Error during compaction: " + $t + "</local-command-stderr>"), level: "info"}' >> "$TP"
}
hint() { cat "$T/hints/usage-${1:-one}@x.test-personal" 2>/dev/null || printf none; }
precompact() { send PreCompact --arg trigger manual --arg prompt_id "${1:-p1}"; }
stopfail() { send StopFailure --arg prompt_id "${1:-p1}" --arg agent_id c1 --arg error rate_limit; }
compact_fails() { precompact p1; err_record; stopfail p1; }
ck() { if [ "$2" = "$3" ]; then pass "$1" "$4"; else bad "$1" "$4" "want '$2', got '$3'"; fi; }
keys() { grep ' send-keys ' "$FAKE_LOG" 2>/dev/null; }
switches() { grep -c '^cswap switch 2' "$FAKE_LOG" 2>/dev/null; }
rb_mark() { sed -n 's/^session sess1 \([a-z]*\) .*/\1/p' "$BOARD" 2>/dev/null; }
# nothing: no key, no switch, no gate question
quiet() { printf '%s|%s|%s' "$(keys)" "$(switches)" "$(grep -c '^helper' "$FAKE_LOG")"; }
NOTHING='|0|0'

export TMUX="$T/sock,1,0" TMUX_PANE=%3
SOCK="$T/sock" CR=$'\r'
RULE="$(printf '─%.0s' 1 2 3 4 5 6 7 8 9 10)" NB=$'\xc2\xa0'
printf '%s\n❯%s\n%s\n' "$RULE" "$NB" "$RULE" > "$T/screen-empty"
export FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0"
EXP_FAILED="tmux -S $SOCK send-keys -l -t %3 $FAILED"$'\n'"tmux -S $SOCK send-keys -l -t %3 $CR"
EXP_CONT="tmux -S $SOCK send-keys -l -t %3 繼續"$'\n'"tmux -S $SOCK send-keys -l -t %3 $CR"

# ---- the forced flow ----
reset; state_file forced phase=queued interrupted=1; seq_set "switch 2" "switch 2"
compact_fails
ck forced-switch "1" "$(switches)" "forced, the compact failed: switched once, without a compact"
ck forced-send "$EXP_FAILED" "$(keys)" "the session that was told to stop is sent on, with no second /compact"
ck forced-end "standby rc=0" "$(ic phase) rc=$RC" "the flow is over"

# (a subagent's start whose stop request never reached the main agent: nothing to take back)
reset; state_file forced phase=queued stop_pending=1; seq_set "switch 2" "switch 2"
compact_fails
ck forced-not-stopped "1|" "$(switches)|$(keys)" "forced, nobody was told to stop: switched, nothing typed"

reset; state_file forced phase=queued interrupted=1
precompact p1; err_record
send StopFailure --arg prompt_id p1 --arg agent_id a1 --arg agent_type general-purpose --arg error rate_limit
ck subagent-failure "$NOTHING compacting" "$(quiet) $(ic phase)" "a subagent hitting the limit during the compact is not the compact failing"
send StopFailure --arg prompt_id p1 --arg error rate_limit
ck main-turn-failure "$NOTHING compacting" "$(quiet) $(ic phase)" "a StopFailure of the main turn is not the compact failing"
send StopFailure --arg prompt_id p0 --arg agent_id c1 --arg error rate_limit
ck other-prompt-failure "$NOTHING compacting" "$(quiet) $(ic phase)" "a StopFailure of another prompt is not this compact's"

# (a context too long: Claude Code drops the oldest messages and compacts again, after a StopFailure)
reset; state_file forced phase=queued interrupted=1; err_record   # (an earlier failure's record, which must not count)
precompact p1
( stopfail p1; printf '%s' "$RC" > "$T/rc-fail" ) & FP=$!; KILLS+=("$FP")
sleep 1
ck retry-waits "$NOTHING" "$(quiet)" "no record yet: nothing is done while the compact may still succeed"
seq_set "switch 2" "switch 2"
send PostCompact --arg trigger manual
for _ in $(seq 100); do kill -0 "$FP" 2>/dev/null || break; sleep 0.1; done
kill -0 "$FP" 2>/dev/null && { kill "$FP"; echo running > "$T/rc-fail"; }
ck retry-succeeded "1|$EXP_CONT|rc=0" "$(switches)|$(keys)|rc=$(cat "$T/rc-fail")" "the retry succeeded: 繼續 as after any compact, and the StopFailure hook ended without doing anything"

reset; state_file forced phase=queued interrupted=1; seq_set "switch 2" "switch 2"
precompact p1
( sleep 1; err_record ) & KILLS+=("$!")
stopfail p1
ck late-record "1|$EXP_FAILED" "$(switches)|$(keys)" "the record lands after the hook started: still handled"

# no account is usable yet
reset; state_file forced phase=queued interrupted=1; NOW=$(date +%s); seq_set "wait $((NOW + 2)) $((NOW + 2))" "switch 2" "switch 2"
compact_fails
ck wait-then-switch "1|$EXP_FAILED" "$(switches)|$(keys)" "no account to switch to: waits, then switches and sends the session on"

# ---- the round board ----
# (another session still compacting: the failed one must be neither waited for nor nudged)
reset; state_file forced phase=queued interrupted=1
printf 'started %s\nsession other compacting %s\n' "$(date +%s)" "$(date +%s)" > "$BOARD"
precompact p1; err_record
SMART_COMPACT_ROUND_POLL_SEC=0.2 stopfail p1 & HP=$!; KILLS+=("$HP")
for _ in $(seq 100); do [ "$(rb_mark)" = skipped ] && break; sleep 0.1; done
ck round-skipped "skipped" "$(rb_mark)" "a failed compact marks the session skipped on the board, not compacting"
bash -c '. "$1"; __round_clear' _ "$T/smart-compact-common.sh"
for _ in $(seq 150); do kill -0 "$HP" 2>/dev/null || break; sleep 0.1; done
kill "$HP" 2>/dev/null

# ---- a nudged idle session ----
reset; state_file '' phase=idle; printf 'started %s\nsession sess1 sent %s\n' "$(date +%s)" "$(date +%s)" > "$BOARD"
compact_fails
ck nudged "skipped|$NOTHING|rc=0" "$(rb_mark)|$(quiet)|rc=$RC" "a nudged idle session: skipped for this round, nothing typed, no prompt"
ck nudged-not-again "1" "$(bash -c '. "$1"; __round_read; __round_nudge_open sess1 "$(date +%s)"; echo $?' _ "$T/smart-compact-common.sh")" "and the round does not send it /compact again"

# ---- the user's own /compact, no switch going on ----
reset; state_file '' phase=idle
compact_fails
ck own-compact "$NOTHING|absent|rc=0" "$(quiet)|$([ -e "$BOARD" ] && echo present || echo absent)|rc=$RC" "a /compact that fails outside a switch: nothing happens"

# ---- an automatic compact ----
# Claude Code 2.1.358 writes no record for it. Past the limit: the summarizing agent's StopFailure, then the main
# turn's, both with the turn's prompt_id, and no PostCompact.
precompact_auto() { send PreCompact --arg trigger auto --arg prompt_id p1; }
mainfail() { send StopFailure --arg prompt_id "${1:-p1}" --arg error rate_limit; }

reset; state_file forced phase=queued interrupted=1; seq_set "switch 2" "switch 2"
precompact_auto; stopfail p1
ck auto-summary-only "$NOTHING compacting rc=0" "$(quiet) $(ic phase) rc=$RC" "only the summary failed so far: the turn may still go on, so nothing is done and nothing waits"
mainfail p1
ck auto-both "1|$EXP_FAILED" "$(switches)|$(keys)" "the turn failed too: switched and sent on"

reset; state_file forced phase=queued interrupted=1; seq_set "switch 2" "switch 2"
precompact_auto
( sleep 0.5; stopfail p1 ) & KILLS+=("$!")
mainfail p1
ck auto-main-first "1|$EXP_FAILED" "$(switches)|$(keys)" "the main turn's StopFailure may be handled before the summary's"

reset; state_file forced phase=queued interrupted=1; seq_set "switch 2" "switch 2"
precompact_auto; mainfail p1
ck auto-main-only "$NOTHING compacting" "$(quiet) $(ic phase)" "the turn failed with the summary still running: not a failed compact"

reset; state_file forced phase=queued interrupted=1; seq_set "switch 2" "switch 2"
precompact_auto; stopfail p1; mainfail p2
ck auto-later-turn "$NOTHING compacting" "$(quiet) $(ic phase)" "a later turn failing is not that compact failing"

# ---- the usage limit refused the summary: the account is used up, whatever cswap last read ----
reset; state_file planned phase=to-compact; seq_set "switch 2" "switch 2"
compact_fails
ck spent-5h "100 1111 20 2222" "$(hint)" "planned: the 5-hour window is told to the helper as full"

reset; state_file planned phase=to-compact; seq_set "switch 2" "switch 2"
ERR_TEXT="You've hit your weekly limit · resets Jan 3 (UTC)" compact_fails
ck spent-7d "40 1111 100 2222" "$(hint)" "a weekly limit fills the 7-day window"

reset; state_file planned phase=to-compact; seq_set "switch 2" "switch 2"
ERR_TEXT="API Error: 500 Internal server error" compact_fails
ck spent-not-limit none "$(hint)" "another error says nothing about the account's usage"

reset; state_file '' phase=idle
compact_fails
ck spent-own-compact none "$(hint)" "outside a switch nothing is written"

# (another session switched before this failure was handled: the account in use now is not the one that was refused)
reset; state_file planned phase=to-compact; seq_set "switch 2" "switch 2"
precompact p1; err_record; login two; stopfail p1
ck spent-switched-already "none none" "$(hint one) $(hint two)" "the account that is in use by then is not marked as used up"

# (#172: cswap already has the refusal, `current` ends in `rejected`. The message may name the other
# account's window, so nothing is written: the helper counts the account as used up by itself)
for w in 5-hour weekly; do
  reset; state_file planned phase=to-compact; seq_set "switch 2" "switch 2"
  STUB_REJECTED=1 ERR_TEXT="You've hit your $w limit · resets Jan 3 (UTC)" compact_fails
  ck "refused-$w" "none|1|$EXP_FAILED" "$(hint)|$(switches)|$(keys)" "a $w limit with cswap's refusal standing: no hint, switched and sent on"
done

# ---- an account is pinned (#172) ----
# .claude.json names the pinned account; requests, the refused summary's too, use cswap's active one. cswap
# then has the same account active as the helper's `current`.
PIN_DATA="$XDG_DATA_HOME/claude-swap"
pinned() {  # <the pinned account's name> <the request account's name>
  mkdir -p "$PIN_DATA/pin-proxy" "$HOME"; printf '{}' > "$PIN_DATA/pin-proxy/pin-identity.json"
  jq -n --arg e "$2@example.com" '{activeAccountNumber: 2, accounts: {"2": {email: $e, organizationUuid: ""}}}' > "$PIN_DATA/sequence.json"
  jq -n --arg e "$1@example.com" '{oauthAccount: {emailAddress: $e}}' > "$HOME/.claude.json"
  printf '%s@example.com-personal' "$2" > "$CUR_KEY_FILE"
}
pinned_hint() { cat "$T/hints/usage-$1@example.com-personal" 2>/dev/null || printf none; }
unset CLAUDE_CONFIG_DIR

reset; pinned one two; state_file planned phase=to-compact; seq_set "switch 2" "switch 2"
compact_fails
ck pinned-spent-5h "100 1111 20 2222|none" "$(pinned_hint two)|$(pinned_hint one)" "pinned: the request account's 5-hour window is told as full"

reset; pinned one two; state_file planned phase=to-compact; seq_set "switch 2" "switch 2"
ERR_TEXT="You've hit your weekly limit · resets Jan 3 (UTC)" compact_fails
ck pinned-spent-7d "40 1111 100 2222|none" "$(pinned_hint two)|$(pinned_hint one)" "pinned: and the 7-day window for a weekly limit"

rm -rf "$PIN_DATA"
export CLAUDE_CONFIG_DIR="$T/config"

# ---- every session's compact fails ----
reset; state_file forced phase=queued interrupted=1; seq_set "switch 2" "switch 2" "switch 2" "switch 2"
TP2="${TP%/*}/sess2.jsonl" SDIR1="$SDIR"
: > "$TP2"
SDIR="${SDIR1%/*}/sess2"; rm -rf "$SDIR"; state_file forced phase=queued interrupted=1; SDIR2="$SDIR"; SDIR="$SDIR1"
printf 'started %s\nsession sess1 compacting %s\nsession sess2 compacting %s\n' "$(date +%s)" "$(date +%s)" "$(date +%s)" > "$BOARD"
fail_session() {  # <session id> <transcript>
  local ev
  for ev in PreCompact record StopFailure; do
    if [ "$ev" = record ]; then TP="$2" err_record; continue; fi
    jq -n --arg ev "$ev" --arg tp "$2" --arg sid "$1" \
      '{session_id: $sid, transcript_path: $tp, cwd: "/tmp", hook_event_name: $ev, prompt_id: "p1", trigger: "manual"} + (if $ev == "StopFailure" then {agent_id: "c1", error: "rate_limit"} else {} end)' \
      | STUB_OK_ONCE_SWITCHED=1 SMART_COMPACT_ROUND_POLL_SEC=0.2 timeout 40 "$T/hooks/smart-compact.sh" >/dev/null 2>&1
  done
}
fail_session sess1 "$TP" & A=$!; fail_session sess2 "$TP2" & B=$!; KILLS+=("$A" "$B")
wait "$A" "$B"
ck all-fail-one-switch "1 standby standby" "$(switches) $(ic phase) $(SDIR="$SDIR2" ic phase)" "both compacts failed: one switch, both flows over"
rm -rf "$SDIR2"

# ---- the planned flow ----
reset; state_file planned phase=to-compact; seq_set "switch 2" "switch 2"
compact_fails
ck planned-switch "1|$EXP_FAILED" "$(switches)|$(keys)" "planned, the compact failed: switched and sent on, with no second /compact"
ck planned-continuing "continuing" "$(ic phase)" "the planned flow waits for its own prompt"
send UserPromptSubmit --arg prompt "$FAILED"
ck planned-takes-own-prompt "standby suppress_takeover=0" "$(ic phase) suppress_takeover=$(ic suppress_takeover | grep . || echo 0)" "that prompt ends the flow, and is not taken for the user taking over"

reset; state_file planned phase=paused; seq_set "switch 2" "switch 2"
compact_fails
ck planned-user-compact "1||standby" "$(switches)|$(keys)|$(ic phase)" "the user's own /compact from paused: switched, the user goes on by themselves"

unset TMUX TMUX_PANE FAKE_SCREEN FAKE_CURSOR
exit $fail
