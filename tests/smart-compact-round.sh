#!/usr/bin/env bash
# Tests for the round board in common-helpers.sh: the file and its lock (__round_file,
# __round_lock, __round_read, __round_write), starting a round and marking a session's
# progress (__round_start, __round_mark, __round_clear), and which sessions the round still
# waits for (__round_waiting). Live sessions are `sleep 300` processes started here, written
# up the way tests/smart-compact-sessions.sh does (its helpers are repeated here on purpose, so
# neither file depends on the other). Usage: smart-compact-round.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
# KILLS: every sleep a row starts, killed on exit
KILLS=()
# (a gate a row leaves running is a bash -c with the library's path in its command line)
trap 'kill "${KILLS[@]}" 2>/dev/null; pkill -f -- "$T/common-helpers.sh" 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
cp "$SRC/common-helpers.sh" "$T/common-helpers.sh"
# icx '<shell code>': runs the code with the library loaded, under set -u, like the hooks' libraries are
icx() { bash -c 'set -u; . "$1"; eval "$2"' _ "$T/common-helpers.sh" "$1"; }

export SMART_COMPACT_SESSIONS_DIR="$T/sessions" SMART_COMPACT_PROJECTS_DIR="$T/projects"
SD="$SMART_COMPACT_SESSIONS_DIR"
BOARD="$IC_TMP_BASE/smart-compact-round"
ck() { if [ "$2" = "$3" ]; then pass "$1" "$4"; else bad "$1" "$4" "want '$2', got '$3'"; fi; }

pstart() { local s; s="$(cat "/proc/$1/stat")"; s="${s##*) }"; set -- $s; echo "${20}"; }
# live: starts a sleep, sets LP (its pid) and LS (field 22 of its /proc stat)
live() {
  sleep 300 & LP=$!
  KILLS+=("$LP")
  LS="$(pstart "$LP")"
}
stamp() { date -u -d "$1 seconds ago" +%Y-%m-%dT%H:%M:%S.000Z; }
# sim <sessionId> <context> [status]: a live session with a transcript of that context and a
# mux in its state file, so the roll call says it needs a compact when the context is big enough
sim() {
  live
  printf '{"pid":%s,"sessionId":"%s","cwd":"/home/u/proj","procStart":"%s","entrypoint":"cli","name":"n","nameSource":"user","status":"%s"}\n' \
    "$LP" "$1" "$LS" "${3:-busy}" > "$SD/$LP.json"
  mkdir -p "$T/projects/-x" "$IC_TMP_BASE/-x/$1"
  printf '{"type":"api-request","timestamp":"%s","querySource":"repl_main_thread"}\n{"type":"assistant","isSidechain":false,"timestamp":"%s","message":{"usage":{"input_tokens":%s}}}\n' \
    "$(stamp 60)" "$(stamp 60)" "$2" > "$T/projects/-x/$1.jsonl"
  printf 'mux=tmux /s %%1\n' > "$IC_TMP_BASE/-x/$1/smart-compact-state"
}
fresh() { rm -rf "$SD" "$T/projects" "$IC_TMP_BASE"; mkdir -p "$SD" "$IC_TMP_BASE"; }
# board <line>...: writes the board file as given
board() { mkdir -p "$IC_TMP_BASE"; printf '%s\n' "$@" > "$BOARD"; }
# waiting <now>: the sorted list __round_waiting prints, space separated, in WAIT; stderr in $T/err
waiting() { WAIT="$(icx "__round_waiting $1" 2>"$T/err" | sort | tr '\n' ' ')"; WAIT="${WAIT% }"; }

# ---- the board file ----
fresh
icx '__round_start 1000'; rc=$?
ck round-start-creates "0|started 1000" "$rc|$(cat "$BOARD" 2>/dev/null)" "no board: __round_start 1000 makes it, rc 0, in <base>/smart-compact-round"
icx '__round_mark s1 compacting 1100'
icx '__round_start 2000'; rc=$?
ck round-start-creates-once "0|started 1000
session s1 compacting 1100" "$rc|$(cat "$BOARD")" "a board that is there is not touched by a second __round_start 2000 (started and the progress stay)"

fresh
icx '__round_mark s1 compacting 1000'; rc=$?
ck round-mark-only-when-exists "0|absent" "$rc|$([ -e "$BOARD" ] && echo present || echo absent)" "no board: __round_mark does not make one"

fresh
icx '__round_start 1000; __round_mark s1 compacting 1100; __round_mark s1 compacted 1200; __round_mark s2 compacting 1300'
got="$(icx '__round_read; printf "%s|%s\n%s\n" "$RB_exists" "$RB_started" "$RB_sessions"')"
ck round-mark-roundtrip "1|1000
s1 compacted 1200
s2 compacting 1300" "$got" "compacting then compacted for s1, compacting for s2: two lines, s1 compacted, none twice"
ck round-mark-file "started 1000
session s1 compacted 1200
session s2 compacting 1300" "$(cat "$BOARD")" "the file holds started and one session line each"

fresh
icx '__round_start 1000; __round_mark "" compacting 1100; __round_mark "a b" compacting 1100'
ck round-mark-bad-id "started 1000" "$(cat "$BOARD")" "an empty session id and one with a space in it are not written"

fresh
icx '__round_start 1000'
got="$(icx '__round_read; printf "%s" "$RB_exists"'; icx '__round_clear'; [ -e "$BOARD" ] && echo present || echo absent)"
ck round-clear "1absent" "$got" "__round_clear deletes the board"
icx '__round_clear'; rc=$?
ck round-clear-none "0" "$rc" "clearing a board that is not there is fine"

# failed, switching and what is not understood
board "started 1000" "failed 1,x" "failed 2,3" "switching s3 900" "session s1 bogus 5" "session s2 compacting 7" "session s4 compacted abc" "nonsense line" "" "session s2 compacted 8 extra"
got="$(icx '__round_read; printf "%s|%s|%s|%s|%s|%s" "$RB_exists" "$RB_started" "$RB_failed" "$RB_switching_sid" "$RB_switching_at" "$RB_sessions"' 2>"$T/err")"
ck round-read-skips-bad-lines "1|1000|2,3|s3|900|s2 compacting 7" "$got" "lines that are not understood are skipped, the valid ones are read ('failed 1,x' and a six-field session line are not)"
got="$(icx '__round_read; __round_write; cat "$(__round_file)"')"
ck round-write-keeps-all "started 1000
failed 2,3
switching s3 900
session s2 compacting 7" "$got" "__round_write puts every field back"

# a file that cannot be read at all
printf '\000\377\376\001garbage \000\n\000\000session s1' > "$BOARD"
got="$(icx '__round_read; printf "%s|%s" "$?" "$RB_exists|$RB_sessions"' 2>"$T/err")"
ck round-garbage-file "0|0|" "$got" "binary rubbish and half a session line: __round_read returns 0, RB_exists 0, no sessions"
[ ! -s "$T/err" ] && pass round-garbage-quiet "nothing on stderr" || bad round-garbage-quiet "stderr empty" "$(cat "$T/err")"
cp "$BOARD" "$T/garbage"
icx '__round_mark s1 compacting 1000'
cmp -s "$BOARD" "$T/garbage" && pass round-garbage-mark-nothing "__round_mark leaves it alone" || bad round-garbage-mark-nothing "unchanged" "$(cat "$BOARD")"
icx '__round_start 5000'
ck round-garbage-rewritten "started 5000" "$(cat "$BOARD")" "the next __round_start makes a board of it (a file that is no board counts as none)"
printf 'session s1 compacting 1000\n' > "$BOARD"
got="$(icx '__round_read; printf "%s" "$RB_exists"')"
ck round-no-started-line "0" "$got" "session lines but no started line: no board"

# a directory in place of the file, and no write access to the directory: no error, no crash
rm -rf "$BOARD"; mkdir -p "$BOARD"
got="$(icx '__round_read; echo "$?|$RB_exists"; __round_mark s1 compacting 1; echo "$?"' 2>"$T/err")"
ck round-board-is-dir "0|0
0" "$got" "the board path is a directory: reads as no board, marking does nothing and does not fail"
got="$(icx '__round_start 5; echo "$?"' 2>/dev/null)"
ck round-board-is-dir-write "1|" "$got|$(ls -A "$BOARD")" "the board path is a directory: __round_start fails (1) and nothing is moved into it"
ck round-board-is-dir-clean "" "$(ls -A "$IC_TMP_BASE" | grep -v -e '^smart-compact-round$' -e '^smart-compact-round.lock$')" "and no temp file is left next to it"
rm -rf "$BOARD"

# the lock: a second holder waits, and the lock is its own (not __lock's fd)
fresh
icx '__round_lock && __round_unlock; echo "$?"' >/dev/null
got="$(icx '__round_lock; a="$__ROUND_LOCK_FD"; __lock "$IC_TMP_BASE/x.lock"; b="$__LOCK_FD"; echo "$a|$b|$__ROUND_LOCK_FD"; __unlock; __round_unlock; echo "[${__ROUND_LOCK_FD}][${__LOCK_FD}]"')"
IFS='|' read -r fa fb fc <<< "$(printf '%s\n' "$got" | head -n1)"
if [ -n "$fa" ] && [ "$fa" != "$fb" ] && [ "$fa" = "$fc" ] && [ "$(printf '%s\n' "$got" | tail -n1)" = '[][]' ]; then
  pass round-lock-own-fd "__round_lock keeps its fd apart from __lock's (fds $fa and $fb), both are released"
else
  bad round-lock-own-fd "two fds, both released" "$got"
fi
# a holder signals through files: ready once it has the lock, and lets go when told to
rm -f "$T/ready" "$T/release" "$T/got"
( RDY="$T/ready" REL="$T/release" icx '__round_lock; : > "$RDY"; for _ in $(seq 200); do [ -e "$REL" ] && break; sleep 0.05; done; __round_unlock' ) & HP=$!
KILLS+=("$HP")
for _ in $(seq 100); do [ -e "$T/ready" ] && break; sleep 0.05; done
( GOT="$T/got" icx '__round_lock; : > "$GOT"; __round_unlock' ) & TP2=$!
KILLS+=("$TP2")
sleep 0.5   # a taker that is not blocked would have the lock long before this
if [ -e "$T/ready" ] && [ ! -e "$T/got" ]; then pass round-lock-blocks "a second __round_lock waits while the first is held"; else bad round-lock-blocks "ready and not got" "ready=$([ -e "$T/ready" ] && echo y || echo n) got=$([ -e "$T/got" ] && echo y || echo n)"; fi
: > "$T/release"
wait "$HP" "$TP2"
[ -e "$T/got" ] && pass round-lock-released "the second taker gets the lock once the first lets go" || bad round-lock-released "got" "second taker never got it"

# ---- __round_waiting ----
NOW=$(date +%s)
fresh; sim sidA 300000; sim sidB 300000
waiting "$NOW"
ck waiting-need-yes "sidA sidB" "$WAIT" "two live sessions that need a compact, no progress: both are waited for"
[ ! -s "$T/err" ] && pass waiting-quiet "nothing on stderr" || bad waiting-quiet "stderr empty" "$(cat "$T/err")"

board "started $NOW" "session sidA compacted $((NOW - 5))"
waiting "$NOW"
ck waiting-compacted-excluded "sidB" "$WAIT" "one has compacted: only the other is left"
board "started $NOW" "session sidA exempt $((NOW - 5))"
waiting "$NOW"
ck waiting-exempt-excluded "sidB" "$WAIT" "one is exempt: only the other is left"
rm -f "$BOARD"
waiting "$NOW"
ck waiting-no-board "sidA sidB" "$WAIT" "no board at all: the roll call alone decides"

fresh; sim sidA 100000
board "started $NOW" "session sidA compacting $((NOW - 100))"
waiting "$NOW"
ck waiting-compacting-overrides "sidA" "$WAIT" "compacting 100 s ago is waited for although the roll call says no (context 100000)"
board "started $NOW" "session sidA compacting $((NOW - 901))"
waiting "$NOW"
ck waiting-compacting-expired "" "$WAIT" "compacting 901 s ago has timed out: the roll call says no, so not waited for"
board "started $NOW" "session sidA compacting $((NOW - 899))"
waiting "$NOW"
ck waiting-compacting-edge "sidA" "$WAIT" "compacting 899 s ago is still waited for"
fresh; sim sidA 300000
board "started $NOW" "session sidA compacting $((NOW - 901))"
waiting "$NOW"
ck waiting-compacting-expired-needs "sidA" "$WAIT" "compacting but timed out, and the roll call says it needs a compact: waited for (it is not compacted or exempt)"
fresh
sleep 0.2 & DP=$!; wait "$DP"
printf '{"pid":%s,"sessionId":"sidD","cwd":"/p","procStart":"12345","entrypoint":"cli","name":"n","nameSource":"user","status":"busy"}\n' "$DP" > "$SD/$DP.json"
board "started $NOW" "session sidD compacting $((NOW - 100))"
waiting "$NOW"
ck waiting-dead-compacting "sidD" "$WAIT" "a session that is gone but was marked compacting 100 s ago is still waited for (until compacted or 900 s)"
board "started $NOW" "session sidD compacting $((NOW - 901))"
waiting "$NOW"
ck waiting-dead-compacting-expired "" "$WAIT" "marked compacting 901 s ago and gone: not waited for"
fresh   # no session record at all, not even a dead one
board "started $NOW" "session sidG compacting $((NOW - 100))"
waiting "$NOW"
ck waiting-unlisted-compacting "sidG" "$WAIT" "a compacting session the roll call does not list at all is waited for"
board "started $NOW" "session sidG compacted $((NOW - 100))"
waiting "$NOW"
ck waiting-unlisted-compacted "" "$WAIT" "once it is compacted it is not"
fresh; sim sidA 300000
board "started $NOW" "session sidA compacting $((NOW - 100))"
waiting "$NOW"
ck waiting-dedup "sidA" "$WAIT" "listed by the roll call and compacting on the board: named once"
board "started $NOW" "session sidA compacting $((NOW + 100))"
SMART_COMPACT_SESSIONS_DIR="$T/nowhere" waiting "$NOW"
ck waiting-compacting-future "sidA" "$WAIT" "a compacting stamp later than now (clock skew) counts as fresh"
board "started $NOW" "session sidB compacting $((NOW - 100))"
WAIT="$(SMART_COMPACT_SELF=sidB icx "__round_waiting $NOW" 2>/dev/null | sort | tr '\n' ' ')"
ck waiting-self-compacting-unlisted "sidA " "$WAIT" "self marked compacting is left out (only sidA, needing a compact, remains)"

fresh; sim sidA 300000; sim sidB 300000
board "started $NOW"
WAIT="$(SMART_COMPACT_SELF=sidA icx "__round_waiting $NOW" 2>/dev/null)"
ck waiting-excludes-self "sidB" "$WAIT" "SMART_COMPACT_SELF is sidA: only sidB is on the list"
board "started $NOW" "session sidA compacting $((NOW - 10))"
WAIT="$(SMART_COMPACT_SELF=sidA icx "__round_waiting $NOW" 2>/dev/null | sort | tr '\n' ' ')"
ck waiting-excludes-self-compacting "sidB " "$WAIT" "self is left out even when the board has it as compacting"

fresh; sim sidA 300000
SMART_COMPACT_SESSIONS_DIR="$T/nowhere" waiting "$NOW"
ck waiting-no-sessions "" "$WAIT" "the sessions directory is not there and the board is empty: an empty list"
board "started $NOW" "session sidA compacting $((NOW - 10))"
SMART_COMPACT_SESSIONS_DIR="$T/nowhere" waiting "$NOW"
ck waiting-no-sessions-compacting "sidA" "$WAIT" "no roll call at all, but a fresh compacting on the board: still waited for"

# the caller's own RB_* and state survive the call
fresh; sim sidA 300000
board "started $NOW" "session sidB compacted 5"
got="$(icx 'RB_exists=7 RB_sessions=mine IC_phase=armed; __round_waiting '"$NOW"' >/dev/null; echo "$RB_exists|$RB_sessions|$IC_phase"')"
ck waiting-keeps-callers-vars "7|mine|armed" "$got" "__round_waiting leaves the caller's RB_* and IC_* as they were"

# ---- the gate ----
# __gate with a board: starts a round, pauses while other sessions have to compact, claims the right to
# switch, and ends the round. A stub helper answers by file (hmode) and by what `cswap switch` was logged
# (the fake cswap logs every call to FAKE_LOG), and records every call it gets while the board's lock is held.
export FAKE_LOG="$T/fake.log" SMART_COMPACT_ROUND_POLL_SEC=1 SMART_COMPACT_SWITCH_CLAIM_TTL_SEC=3
export HMODE_FILE="$T/hmode" PLANNED_FILE="$T/planned" VIOL="$T/viol" HCOUNT="$T/hcount"
env -i sleep 3600 & CLEAN_PID=$!
KILLS+=("$CLEAN_PID")
export IC_CLAUDE_PID=$CLEAN_PID FAKE_PANE_PID=$$
mkdir -p "$T/hooks"
cp "$SRC/hooks/smart-compact.sh" "$SRC/hooks/smart-compact-planned.sh" "$SRC/hooks/smart-compact-forced.sh" "$T/hooks/"
chmod +x "$T"/hooks/*.sh
# hmode: ok | sw<n> (switch <n> until it is active) | fail2 (switch 2, and 3 once 2 is excluded) |
# fail2x (switch 2, error:x once 2 is excluded) | once2 (switch 2 the first time, ok after). FAILSW: accounts whose `cswap switch` fails, so they never
# become active. STUB_HELPER_SLEEP delays a gate question's answer.
cat > "$T/hwap-helper.sh" <<'STUB'
#!/usr/bin/env bash
printf 'helper %s\n' "$*" >> "$FAKE_LOG"
lock="$IC_TMP_BASE/smart-compact-round.lock"
if [ -e "$lock" ] && ! ( flock -n 9 ) 9>>"$lock" 2>/dev/null; then printf 'helper %s\n' "$*" >> "$VIOL"; fi
active=1
while read -r _ _ n; do
  case " ${FAILSW:-} " in *" $n "*) ;; *) active="$n" ;; esac
done < <(grep '^cswap switch ' "$FAKE_LOG" 2>/dev/null)
case "${1:-}" in
  accounts)
    for n in 1 2 3; do a=0; [ "$n" = "$active" ] && a=1; printf '%s k%s %s 1 0 0 0 0 - -\n' "$n" "$n" "$a"; done
    exit 0 ;;
  planned) cat "$PLANNED_FILE" 2>/dev/null || echo stay; exit 0 ;;
esac
[ -z "${STUB_HELPER_SLEEP:-}" ] || sleep "$STUB_HELPER_SLEEP"
excl=''; [ "${1:-}" = --exclude ] && excl="${2:-}"
case "$(cat "$HMODE_FILE" 2>/dev/null)" in
  sw2) [ "$active" = 2 ] && printf ok || printf 'switch 2' ;;
  fail2)
    case ",$excl," in
      *,2,*) [ "$active" = 3 ] && printf ok || printf 'switch 3' ;;
      *) [ "$active" = 2 ] && printf ok || printf 'switch 2' ;;
    esac ;;
  fail2x)
    case ",$excl," in *,2,*) printf 'error:x' ;; *) printf 'switch 2' ;; esac ;;
  once2)
    c="$(cat "$HCOUNT" 2>/dev/null || echo 0)"; echo $((c + 1)) > "$HCOUNT"
    [ "$c" = 0 ] && printf 'switch 2' || printf ok ;;
  *) printf ok ;;
esac
STUB
chmod +x "$T/hwap-helper.sh"
rm -f "$VIOL"
# gate_kill: ends every gate still running (one that waits for ever, a row's last act)
gate_kill() { pkill -f -- "$T/common-helpers.sh" 2>/dev/null; sleep 0.2; }
gfresh() {
  gate_kill
  fresh; : > "$FAKE_LOG"; rm -f "$T"/g-* "$PLANNED_FILE" "$HCOUNT"
  echo ok > "$HMODE_FILE"; echo stay > "$PLANNED_FILE"
  export FAILSW=''; unset STUB_SWITCH_RC_2 STUB_SWITCH_SLEEP STUB_HELPER_SLEEP
}
# gate <name> <self> [defer] [abort_fn]: __gate in a fresh bash as session <self>; its return code goes to $T/g-<name>.rc
gate() {
  rm -f "$T/g-$1.rc"
  SMART_COMPACT_SELF="$2" bash -c '. "$1"; __HWAP_HELPER="$2"; __gate "${4:-}" "${3:-}"; echo "$?" > "$5"' \
    _ "$T/common-helpers.sh" "$T/hwap-helper.sh" "${3:-}" "${4:-}" "$T/g-$1.rc" 2>"$T/g-$1.err"
}
gate_bg() { gate "$@" 2>/dev/null & GPID=$!; KILLS+=("$GPID"); disown "$GPID"; }
# wait_rc <name> <seconds>: waits for the gate to finish, prints its return code ('running' when it did not)
wait_rc() {
  local i
  for ((i = 0; i < $2 * 10; i++)); do [ -e "$T/g-$1.rc" ] && break; sleep 0.1; done
  if [ -e "$T/g-$1.rc" ]; then cat "$T/g-$1.rc"; else echo running; fi
}
switched() { grep -c '^cswap switch' "$FAKE_LOG"; }
has_board() { [ -e "$BOARD" ] && echo present || echo absent; }
NOW=$(date +%s)

gfresh; echo sw2 > "$HMODE_FILE"
gate one sidA
ck gate-single-session-switches "0|1|absent|2" "$(cat "$T/g-one.rc")|$(switched)|$(has_board)|$(grep '^helper ' "$FAKE_LOG" | grep -vc 'helper accounts')" "one session: the round starts and ends, one cswap switch, the helper is asked twice as before (no board, no extra question)"

gfresh; echo sw2 > "$HMODE_FILE"
gate d sidA 1
ck gate-defer-starts-round "5|0|present" "$(cat "$T/g-d.rc")|$(switched)|$(has_board)" "defer: the round starts, nothing is switched, the gate returns 5"

gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 300000
gate_bg w sidA; WP=$GPID
sleep 2
ck gate-waits-for-other-paused "running|0|present" "$(wait_rc w 0)|$(switched)|$(has_board)" "sidB needs a compact and has no progress: the gate is still running 2 s later, with no switch, the round is on"
icx '__round_mark sidB compacted 1'
ck gate-waits-for-other "0|1|absent" "$(wait_rc w 8)|$(switched)|$(has_board)" "sidB compacted: the gate switches once and ends the round"

# two sessions through the entry: the second is pulled in at its next event
export TMUX="$T/sock,1,0" TMUX_PANE=%3
SOCK="$T/sock" CR=$'\r'
RULE="$(printf '─%.0s' 1 2 3 4 5 6 7 8 9 10)" NB=$'\xc2\xa0'
printf '%s\n❯%s\n%s\n' "$RULE" "$NB" "$RULE" > "$T/screen-empty"
export FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0"
# send <sid> <event> [jq --arg pairs]: runs the hook for a session made by `sim`, stdout/stderr in $T/o-<sid>, $T/e-<sid>
send() {
  local sid="$1" ev="$2"; shift 2
  jq -n --arg ev "$ev" --arg sid "$sid" --arg tp "$T/projects/-x/$sid.jsonl" "$@" \
    '{session_id: $sid, transcript_path: $tp, cwd: "/tmp", hook_event_name: $ev} + ($ARGS.named | del(.ev, .sid, .tp))' \
    | "$T/hooks/smart-compact.sh" >"$T/o-$sid" 2>"$T/e-$sid"
}
compacts() { grep -c 'send-keys -l -t %3 /compact' "$FAKE_LOG"; }
conts() { grep -c 'send-keys -l -t %3 繼續' "$FAKE_LOG"; }
gfresh; echo sw2 > "$HMODE_FILE"; sim sidA 300000; sim sidB 300000
send sidA PreToolUse --arg tool_name Bash
ck second-pulled-in-a-starts "1|present|0" "$(compacts)|$(has_board)|$(switched)" "sidA's PreToolUse: its /compact goes out, the round is on, no switch"
send sidB PreToolUse --arg tool_name Bash
ck second-pulled-in-b-follows "2|present|0" "$(compacts)|$(has_board)|$(switched)" "sidB's PreToolUse: the board does not block its forced flow, it sends /compact as well"
send sidA PreCompact --arg trigger manual
send sidA PostCompact --arg trigger manual > /dev/null & APID=$!
KILLS+=("$APID")
sleep 2.5
ck second-pulled-in-a-waits "present|0|0" "$(has_board)|$(switched)|$(conts)" "sidA compacted but sidB has not: sidA's PostCompact holds, nothing switched, nothing sent"
send sidB PreCompact --arg trigger manual
send sidB PostCompact --arg trigger manual
for _ in $(seq 80); do kill -0 "$APID" 2>/dev/null || break; sleep 0.1; done
kill -0 "$APID" 2>/dev/null && ad=running || ad=done
ck second-pulled-in-done "done|absent|1|2" "$ad|$(has_board)|$(switched)|$(conts)" "after sidB's PostCompact both are let through: one switch, the board is gone, both get the follow-up key"

# several sessions find the list empty together: one switch
gfresh; echo sw2 > "$HMODE_FILE"; export STUB_HELPER_SLEEP=0.5 STUB_SWITCH_SLEEP=1
board "started $NOW" "session sidA compacted $NOW" "session sidB compacted $NOW"
gate_bg a sidA; PA=$GPID; gate_bg b sidB; PB=$GPID
ra="$(wait_rc a 10)"; rb="$(wait_rc b 10)"
ck one-switch-per-round "0|0|1|absent" "$ra|$rb|$(switched)|$(has_board)" "two gates see an empty list at the same time: one cswap switch in total, both return 0"

# holding the right to switch, with another session on the board: asked once more before switching
gfresh; echo once2 > "$HMODE_FILE"
board "started $NOW" "session sidB compacted $NOW"
gate q sidA
ck reask-before-switch "0|0|2" "$(cat "$T/g-q.rc")|$(switched)|$(cat "$HCOUNT")" "the first answer was switch 2, the question asked once the right to switch is held says ok: nothing is switched"

# the window reset: the round ends, nobody switches
gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 300000
gate_bg r sidA
sleep 2
echo ok > "$HMODE_FILE"
ck window-reset-ends-round "0|0|absent" "$(wait_rc r 8)|$(switched)|$(has_board)" "the helper says ok while the gate is paused (planned says stay): it returns 0, no switch, the board is gone"

gfresh; board "started $NOW"; echo 'switch 3' > "$PLANNED_FILE"
gate p sidA
ck planned-switch-keeps-round "0|0|present" "$(cat "$T/g-p.rc")|$(switched)|$(has_board)" "ok but planned says switch 3: the gate lets the turn through and the board stays"

gfresh; board "started $NOW"
gate s sidA
ck stale-round-after-switch "0|0|absent|1" "$(cat "$T/g-s.rc")|$(switched)|$(has_board)|$(grep -c '^helper planned' "$FAKE_LOG")" "a board is left over and the helper says ok, planned says stay: the gate clears it"

# a failed switch is kept on the board for the rest of the round
gfresh; echo fail2x > "$HMODE_FILE"; export STUB_SWITCH_RC_2=1 FAILSW=2
gate f sidA
ck failed-switch-not-retried "3|1|started failed 2" "$(cat "$T/g-f.rc")|$(switched)|$(tr '\n' ' ' < "$BOARD" | sed 's/started [0-9]*/started/; s/ *$//')" "cswap switch 2 fails: the round stays with failed 2 on it, and 2 is not tried again"
ck failed-switch-excluded "helper|helper --exclude 2" "$(grep '^helper ' "$FAKE_LOG" | grep -v 'helper accounts' | sed 's/ *$//' | paste -sd'|')" "the second question of that call carries --exclude 2"
: > "$FAKE_LOG"; echo fail2 > "$HMODE_FILE"
gate f2 sidB
ck failed-switch-next-gate "0|helper --exclude 2|cswap switch 3|absent" "$(cat "$T/g-f2.rc")|$(grep '^helper ' "$FAKE_LOG" | grep -v 'helper accounts' | head -n1 | sed 's/ *$//')|$(grep '^cswap switch' "$FAKE_LOG" | head -n1)|$(has_board)" "another gate, later: its first question carries --exclude 2 from the board, it switches to 3 and ends the round"

# the session that holds the right to switch died
gfresh; echo sw2 > "$HMODE_FILE"
board "started $NOW" "switching other $((NOW - 4))"
gate_bg c sidA
ck claim-holder-dies "0|1|absent" "$(wait_rc c 10)|$(switched)|$(has_board)" "switching other 4 s ago, the limit being 3: the gate takes over, switches, ends the round"
gfresh; echo sw2 > "$HMODE_FILE"
board "started $NOW" "switching other $(date +%s)"
gate_bg c2 sidA
ck claim-held-pauses "running|0" "$(wait_rc c2 1)|$(switched)" "switching other just now: the gate does not switch"
gate_kill

# compacting timed out
gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 100000
board "started $NOW" "session sidB compacting $((NOW - 901))"
gate_bg t sidA
ck compacting-timeout-releases "0|1|absent" "$(wait_rc t 10)|$(switched)|$(has_board)" "sidB compacting 901 s ago: the gate does not wait for it, it switches and ends the round"
gfresh; echo sw2 > "$HMODE_FILE"
board "started $NOW" "session sidB compacting $((NOW - 100))"
gate_bg t2 sidA
ck compacting-fresh-pauses "running|0" "$(wait_rc t2 2)|$(switched)" "sidB compacting 100 s ago: the gate waits"
gate_kill

# PostCompact of a session that needs a compact itself and has no mark of its own yet (the planned flow
# does not mark; run alone here, one possible schedule of the two parallel flows)
gfresh; echo sw2 > "$HMODE_FILE"; sim sidA 300000
mkdir -p "$IC_TMP_BASE/-x/sidA"
printf 'phase=compacting\nkind=planned\nphase_at=%s\ndirty=0\nskip=0\nsuppress=0\nmux=tmux /s %%1\n' "$(date +%s)" > "$IC_TMP_BASE/-x/sidA/smart-compact-state"
jq -n --arg tp "$T/projects/-x/sidA.jsonl" '{session_id: "sidA", transcript_path: $tp, cwd: "/tmp", hook_event_name: "PostCompact", trigger: "manual"}' \
  | "$BASH" "$T/hooks/smart-compact-planned.sh" >"$T/o-plan" 2>"$T/e-plan" & PP=$!
KILLS+=("$PP")
for _ in $(seq 80); do kill -0 "$PP" 2>/dev/null || break; sleep 0.1; done
kill -0 "$PP" 2>/dev/null && pd=running || pd=done
ck postcompact-does-not-wait-self "done|1|absent|1" "$pd|$(switched)|$(has_board)|$(conts)" "its own roll-call entry needs a compact and it is not marked: it does not wait for itself, it switches and sends the follow-up key"

ck helper-not-under-lock "" "$(cat "$VIOL" 2>/dev/null)" "no helper call arrived while the board's lock was held"

unset FAKE_SCREEN FAKE_CURSOR TMUX TMUX_PANE
exit $fail
