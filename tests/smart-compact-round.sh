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
trap 'kill "${KILLS[@]}" 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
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

exit $fail
