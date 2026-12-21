#!/usr/bin/env bash
# Tests for the round board in common-helpers.sh: the file and its lock (__round_file,
# __round_lock, __round_read, __round_write), starting a round and marking a session's
# progress (__round_start, __round_mark, __round_clear), and which sessions the round still
# waits for (__round_waiting), and the /compact a waiting gate types into idle sessions with a hot
# cache (__round_nudge). Live sessions are `sleep 300` processes started here, written
# up the way tests/smart-compact-sessions.sh does (its helpers are repeated here on purpose, so
# neither file depends on the other). Usage: smart-compact-round.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
# KILLS: every sleep a row starts, killed on exit
KILLS=()
# (a gate a row leaves running is a bash -c with the library's path in its command line)
trap 'kill "${KILLS[@]}" 2>/dev/null; pkill -f -- "$T/smart-compact-common.sh" 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
cp "$SRC/common-helpers.sh" "$SRC"/smart-compact-*.sh "$T/"
# icx '<shell code>': runs the code with the library loaded, under set -u, like the hooks' libraries are
icx() { bash -c 'set -u; SMART_COMPACT_HELPERS="$1" . "$3"; eval "$2"' _ "$T/smart-compact-common.sh" "$1" "$SRC/smart-compact"; }

export SMART_COMPACT_SESSIONS_DIR="$T/sessions" SMART_COMPACT_PROJECTS_DIR="$T/projects"
SD="$SMART_COMPACT_SESSIONS_DIR"
BOARD="$SC_TMP_BASE/smart-compact-round"
ck() { if [ "$2" = "$3" ]; then pass "$1" "$4"; else bad "$1" "$4" "want '$2', got '$3'"; fi; }

pstart() { local s; s="$(cat "/proc/$1/stat")"; s="${s##*) }"; set -- $s; echo "${20}"; }
# live: starts a sleep, sets LP (its pid) and LS (field 22 of its /proc stat)
live() {
  sleep 300 & LP=$!
  KILLS+=("$LP")
  LS="$(pstart "$LP")"
}
stamp() { date -u -d "$1 seconds ago" +%Y-%m-%dT%H:%M:%S.000Z; }
# sim <sessionId> <context> [status] [pane]: a live session with a transcript of that context and a
# mux in its state file (pane %1 unless one is given), so the roll call says it needs a compact when
# the context is big enough. SIM_AGE: how many seconds ago its last request was (default 60)
sim() {
  live
  printf '{"pid":%s,"sessionId":"%s","cwd":"/home/u/proj","procStart":"%s","entrypoint":"cli","name":"n","nameSource":"user","status":"%s"}\n' \
    "$LP" "$1" "$LS" "${3:-busy}" > "$SD/$LP.json"
  mkdir -p "$T/projects/-x" "$SC_TMP_BASE/-x/$1"
  printf '{"type":"api-request","timestamp":"%s","querySource":"repl_main_thread"}\n{"type":"assistant","isSidechain":false,"timestamp":"%s","message":{"usage":{"input_tokens":%s}}}\n' \
    "$(stamp "${SIM_AGE:-60}")" "$(stamp "${SIM_AGE:-60}")" "$2" > "$T/projects/-x/$1.jsonl"
  printf 'mux=tmux /s %s\n' "${4:-%1}" > "$SC_TMP_BASE/-x/$1/smart-compact-state"
}
fresh() { rm -rf "$SD" "$T/projects" "$SC_TMP_BASE"; mkdir -p "$SD" "$SC_TMP_BASE"; }
# board <line>...: writes the board file as given
board() { mkdir -p "$SC_TMP_BASE"; printf '%s\n' "$@" > "$BOARD"; }
# bd: the board's lines without its gen line (the generation is random, a row compares the rest)
bd() { grep -v '^gen ' "$BOARD" 2>/dev/null; }
# waiting <now>: the sorted list __round_waiting prints, space separated, in WAIT; stderr in $T/err
waiting() { WAIT="$(icx "__round_waiting $1" 2>"$T/err" | sort | tr '\n' ' ')"; WAIT="${WAIT% }"; }

# ---- the board file ----
fresh
icx '__round_start 1000'; rc=$?
ck round-start-creates "0|started 1000" "$rc|$(bd)" "no board: __round_start 1000 makes it, rc 0, in <base>/smart-compact-round"
icx '__round_mark s1 compacting 1100'
icx '__round_start 2000'; rc=$?
ck round-start-creates-once "0|started 1000
session s1 compacting 1100" "$rc|$(bd)" "a board that is there is not touched by a second __round_start 2000 (started and the progress stay)"
# the board the caller saw (its id) must still be the one there
board "started 1000" "gen g1" "session s1 compacting 1100"
icx '__round_start 2000 g1'; rc=$?
ck round-start-seen-same "0|started 1000
session s1 compacting 1100" "$rc|$(bd)" "__round_start 2000 g1 with board g1 there: rc 0, the board is left as it is"
rm -f "$BOARD"
icx '__round_start 2000 g1'; rc=$?
ck round-start-seen-gone "2|absent" "$rc|$([ -e "$BOARD" ] && echo present || echo absent)" "the board g1 is gone: rc 2, no board is made"
board "started 1500" "gen g2"
icx '__round_start 2000 g1'; rc=$?
ck round-start-seen-replaced "2|started 1500" "$rc|$(bd)" "board g2 took g1's place: rc 2, g2 is left as it is"
# every board that is deleted leaves a new ended marker, and __round_start compares the one it was given
fresh
e0="$(icx '__round_ended_read' 2>"$T/err")"
[ ! -s "$T/err" ] && pass round-ended-none-quiet "no marker yet: __round_ended_read prints nothing on stderr" || bad round-ended-none-quiet "stderr empty" "$(cat "$T/err")"
icx '__round_start 1000; __round_clear'; e1="$(icx '__round_ended_read')"
icx '__round_start 1000; __round_read; __round_clear_if "$RB_id" x'; e2="$(icx '__round_ended_read')"
icx '__round_start 1000; __round_read; __round_leave s9 "$RB_id"'; e3="$(icx '__round_ended_read')"
if [ -z "$e0" ] && [ -n "$e1" ] && [ -n "$e2" ] && [ -n "$e3" ] && [ "$e1" != "$e2" ] && [ "$e2" != "$e3" ] && [ ! -e "$BOARD" ]; then
  pass round-ended-marker "no marker before any delete; __round_clear, __round_clear_if and __round_leave each delete the board and leave a new marker"
else bad round-ended-marker "'' then three different markers, no board" "e0='$e0' e1='$e1' e2='$e2' e3='$e3' board=$([ -e "$BOARD" ] && echo present || echo absent)"; fi
icx "__round_start 2000 '' '$e3'"; rc=$?
ck round-start-ended-same "0|started 2000" "$rc|$(bd)" "no board seen, the marker it was given is the current one: rc 0, the board is made"
icx '__round_clear'
icx "__round_start 3000 '' '$e3'"; rc=$?
ck round-start-ended-changed "2|absent" "$rc|$([ -e "$BOARD" ] && echo present || echo absent)" "no board seen, but a board was deleted since (the marker changed): rc 2, no board is made"

# every board has a generation of its own: two made in the same second differ, and a mark keeps it
fresh
icx '__round_start 1000'; g1="$(sed -n 's/^gen //p' "$BOARD")"
icx '__round_mark s1 compacted 1100'; g1b="$(sed -n 's/^gen //p' "$BOARD")"
icx '__round_clear; __round_start 1000'; g2="$(sed -n 's/^gen //p' "$BOARD")"
if [ -n "$g1" ] && [ -n "$g2" ] && [ "$g1" != "$g2" ] && [ "$g1" = "$g1b" ]; then pass round-gen-unique "a gen line at creation, kept by a mark, different for a new board made in the same second"; else bad round-gen-unique "g1 != g2, g1 kept" "g1='$g1' g1b='$g1b' g2='$g2'"; fi
got="$(icx '__round_read; printf "%s|%s" "$RB_gen" "$RB_id"')"
ck round-read-gen "$g2|$g2" "$got" "__round_read gives RB_gen and RB_id (the gen)"
board "started 1000"
got="$(icx '__round_read; printf "%s|%s" "$RB_gen" "$RB_id"')"
ck round-read-no-gen "|1000" "$got" "a board without a gen line (an older one) still reads, its identity is its started"

# forced: when a gate's own question first said switch in this round (the account ran out)
fresh
icx '__round_start 1000 "" "" 1'; rc=$?
ck round-start-forced "0|started 1000
forced 1000" "$rc|$(bd)" "__round_start 1000 with forced 1 makes the board with a forced line"
icx '__round_start 2000 "" "" 1'
ck round-start-forced-kept "started 1000
forced 1000" "$(bd)" "a second forced __round_start 2000 keeps the first forced time"
board "started 1000" "gen g1" "session s1 compacted 1100"
icx '__round_start 2000 g1 "" 1'; rc=$?
ck round-start-forced-joins "0|started 1000
forced 2000
session s1 compacted 1100" "$rc|$(bd)" "a board with no forced line that a forced __round_start 2000 joins gets forced 2000"
board "started 1000" "gen g1"
icx '__round_start 2000 g1 "" 0'; rc=$?
ck round-start-not-forced "0|started 1000" "$rc|$(bd)" "__round_start with forced 0 (the planned query's switch) writes no forced line"
board "started 1000" "forced 1200" "forced x" "session s1 compacted 1300"
got="$(icx '__round_read; printf "%s" "$RB_forced"; __round_mark s2 compacting 1400; __round_read; printf "|%s" "$RB_forced"')"
ck round-read-forced "1200|1200" "$got" "__round_read gives RB_forced (a forced line that is not a number is skipped), and a write keeps it"
board "started 1000"
ck round-read-no-forced "0" "$(icx '__round_read; printf "%s" "$RB_forced"')" "no forced line: RB_forced is 0"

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
session s2 compacting 1300" "$(bd)" "the file holds started and one session line each"

fresh
icx '__round_start 1000; __round_mark "" compacting 1100; __round_mark "a b" compacting 1100'
ck round-mark-bad-id "started 1000" "$(bd)" "an empty session id and one with a space in it are not written"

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
ck round-garbage-rewritten "started 5000" "$(bd)" "the next __round_start makes a board of it (a file that is no board counts as none)"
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
ck round-board-is-dir-clean "" "$(ls -A "$SC_TMP_BASE" | grep -v -e '^smart-compact-round$' -e '^smart-compact-round.lock$' -e '^smart-compact-round.ended$')" "and no temp file is left next to it (the ended marker of an earlier delete may be there)"
rm -rf "$BOARD"

# the lock: a second holder waits, and the lock is its own (not __lock's fd)
fresh
icx '__round_lock && __round_unlock; echo "$?"' >/dev/null
got="$(icx '__round_lock; a="$__ROUND_LOCK_FD"; __lock "$SC_TMP_BASE/x.lock"; b="$__LOCK_FD"; echo "$a|$b|$__ROUND_LOCK_FD"; __unlock; __round_unlock; echo "[${__ROUND_LOCK_FD}][${__LOCK_FD}]"')"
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
got="$(icx 'RB_exists=7 RB_sessions=mine SC_phase=armed; __round_waiting '"$NOW"' >/dev/null; echo "$RB_exists|$RB_sessions|$SC_phase"')"
ck waiting-keeps-callers-vars "7|mine|armed" "$got" "__round_waiting leaves the caller's RB_* and SC_* as they were"

# a cache gone cold rules a session out whatever its status: busy (a tool running for over an hour), at a dialog,
# or a forced flow that waits for an input box it cannot read
fresh; sim sidA 300000; SIM_AGE=4000 sim sidB 300000 busy
waiting "$NOW"
ck waiting-busy-cold-excluded "sidA" "$WAIT" "sidB is busy but its last request was 4000 s ago: only sidA is waited for"
fresh; sim sidA 300000; SIM_AGE=4000 sim sidB 300000 waiting
waiting "$NOW"
ck waiting-dialog-cold-excluded "sidA" "$WAIT" "sidB sits at a dialog with a cache 4000 s old: only sidA is waited for"
fresh; sim sidA 300000; SIM_AGE=4000 sim sidB 300000 busy
printf '%s\n' phase=queued kind=forced "phase_at=$NOW" "box_wait_pid=$LP" "box_wait_start=$LS" >> "$SC_TMP_BASE/-x/sidB/smart-compact-state"
waiting "$NOW"
ck waiting-box-wait-cold-excluded "sidA" "$WAIT" "sidB's forced flow waits for its input box, but its cache is 4000 s old: only sidA is waited for"

# ---- __round_waiting_detail: the list with what the statusline shows for each ----
# <sid> TAB <project> TAB <name> TAB <status> TAB <waitingFor>, for the same sessions, in the same order, as __round_waiting
TAB=$'\t'
# patch <sed expression>: edits the record the last sim wrote
patch() { sed -i "$1" "$SD/$LP.json"; }
fresh; sim sidB 300000; patch 's/"nameSource":"user"/"nameSource":"auto"/'
sim sidC 300000 waiting; patch 's#"cwd":"/home/u/proj"#"cwd":"/home/u/other","waitingFor":"permission prompt"#'
sim sidD 300000; patch 's/"name":"n"/"name":"work"/'
board "started $NOW"
got="$(icx "__round_waiting_detail $NOW" 2>"$T/err" | sort)"
waiting "$NOW"
ck detail-matches-waiting "$WAIT" "$(printf '%s\n' "$got" | cut -f1 | tr '\n' ' ' | sed 's/ $//')" "the first column of the detail, sorted, is what __round_waiting prints"
ck detail-waiting-is-the-three "sidB sidC sidD" "$WAIT" "and that is the three sessions"
ck detail-fields "sidB${TAB}proj${TAB}-${TAB}busy${TAB}-
sidC${TAB}other${TAB}n${TAB}waiting${TAB}permission prompt
sidD${TAB}proj${TAB}work${TAB}busy${TAB}-" "$got" "project is the cwd's last part; the name only when nameSource is user (sidB's is auto: -); waitingFor as recorded"
[ ! -s "$T/err" ] && pass detail-quiet "nothing on stderr" || bad detail-quiet "stderr empty" "$(cat "$T/err")"

fresh
sleep 0.2 & DP=$!; wait "$DP"
printf '{"pid":%s,"sessionId":"sidX","cwd":"/p","procStart":"12345","entrypoint":"cli","name":"n","nameSource":"user","status":"busy"}\n' "$DP" > "$SD/$DP.json"
board "started $NOW" "session sidX compacting $((NOW - 10))" "session sidY compacting $((NOW - 10))"
got="$(icx "__round_waiting_detail $NOW" 2>/dev/null | sort)"
ck detail-dead-compacting "sidX${TAB}-${TAB}-${TAB}compacting${TAB}-
sidY${TAB}-${TAB}-${TAB}compacting${TAB}-" "$got" "a session that is gone (or not listed) and marked compacting is in the detail with no project or name and status compacting"
board "started $NOW" "session sidX compacting $((NOW - 901))"
ck detail-dead-compacting-expired "" "$(icx "__round_waiting_detail $NOW" 2>/dev/null)" "compacting for 901 s and gone: not in the detail"

fresh; sim sidA 300000
board "started $NOW" "session sidA compacting $((NOW - 10))"
ck detail-live-compacting "sidA${TAB}proj${TAB}n${TAB}busy${TAB}-" "$(icx "__round_waiting_detail $NOW" 2>/dev/null)" "listed by the roll call and compacting on the board: one line, with the roll call's fields"
board "started $NOW"
ck detail-excludes-self "" "$(SMART_COMPACT_SELF=sidA icx "__round_waiting_detail $NOW" 2>/dev/null)" "never this session"

# the list file is deleted with the board
LISTF="$SC_TMP_BASE/smart-compact-round-list"
lists() { local n=0 f; for f in "$LISTF".*; do [ -e "$f" ] && n=$((n + 1)); done; echo "$n"; }
mklists() { mkdir -p "$SC_TMP_BASE"; printf '1 g1\nsidZ\tp\t-\tbusy\t-\n' > "$LISTF.sidA"; printf '1 g1\nsidZ\tp\t-\tbusy\t-\n' > "$LISTF.sidB"; }
fresh; board "started $NOW" "gen g1" "session sidZ compacting $NOW"; mklists
icx '__round_clear'
ck list-removed-with-board-clear "absent|0" "$([ -e "$BOARD" ] && echo present || echo absent)|$(lists)" "__round_clear deletes the board and every list file (sidA's and sidB's)"
fresh; board "started $NOW" "gen g1" "session sidZ compacting $NOW"; mklists
icx '__round_clear_if g2 sidA'
ck list-kept-clear-if-other-round "present|2" "$([ -e "$BOARD" ] && echo present || echo absent)|$(lists)" "__round_clear_if for another round's id keeps the board, and the list files"
icx '__round_clear_if g1 sidA'
ck list-removed-with-board-clear-if "absent|0" "$([ -e "$BOARD" ] && echo present || echo absent)|$(lists)" "__round_clear_if for this round's id deletes the board and the list files"
fresh; board "started $NOW" "gen g1" "session sidA compacting $NOW" "session sidZ compacting $NOW"; mklists
icx '__round_leave sidA g1'
ck list-kept-leave-board-stays "present|2" "$([ -e "$BOARD" ] && echo present || echo absent)|$(lists)" "__round_leave that leaves another session's line keeps the board, and the list files"
icx '__round_leave sidZ g1'
ck list-removed-with-board-leave "absent|0" "$([ -e "$BOARD" ] && echo present || echo absent)|$(lists)" "__round_leave that deletes the whole board deletes the list files"
# a leave for a round that has been replaced changes nothing on the new board, not even the session's own line
fresh; board "started $NOW" "gen g2" "session sidA compacted $NOW"; before="$(cat "$BOARD")"
icx '__round_leave sidA g1'
ck leave-other-round-untouched "same" "$([ "$(cat "$BOARD" 2>/dev/null)" = "$before" ] && echo same || echo "changed: $(cat "$BOARD" 2>/dev/null)")" "__round_leave with the old round's id leaves the new board as it is"
# with a state given, only a line in that state is taken off: another state (a compact the forced flow just marked) stays
fresh; board "started $NOW" "gen g1" "session sidA compacting $NOW"; before="$(cat "$BOARD")"
icx '__round_leave sidA g1 compacted'
ck leave-state-other-kept "same" "$([ "$(cat "$BOARD" 2>/dev/null)" = "$before" ] && echo same || echo "changed: $(cat "$BOARD" 2>/dev/null)")" "__round_leave ... compacted keeps a compacting line and the board"
icx '__round_leave sidA g1 compacting'
ck leave-state-match-removed "absent" "$([ -e "$BOARD" ] && echo present || echo absent)" "__round_leave ... compacting on its only line takes it off and deletes the board"
# __round_turn <sid> <id> <from> <to> <now>: only this round's line in <from> becomes <to> at <now>; nothing else changes
same_board() { [ "$(cat "$BOARD" 2>/dev/null)" = "$before" ] && echo same || echo "changed: $(cat "$BOARD" 2>/dev/null)"; }
fresh; board "started $NOW" "gen g1" "switching sidB:42 $NOW" "session sidA compacted 100" "session sidZ compacting 200"
icx '__round_turn sidA g1 compacted compacting 5000'
ck turn-match "switching sidB:42 $NOW|session sidA compacting 5000|session sidZ compacting 200" \
  "$(grep -e '^switching ' "$BOARD")|$(grep '^session sidA ' "$BOARD")|$(grep '^session sidZ ' "$BOARD")" "the compacted line of round g1 becomes compacting at the given time; the claim and the other line stay"
fresh; board "started $NOW" "gen g2" "session sidA compacted 100"; before="$(cat "$BOARD")"
icx '__round_turn sidA g1 compacted compacting 5000'
ck turn-other-round-untouched "same" "$(same_board)" "a turn for a round that has been replaced leaves the new board as it is"
for cur in compacting skipped; do
  fresh; board "started $NOW" "gen g1" "session sidA $cur 100"; before="$(cat "$BOARD")"
  icx '__round_turn sidA g1 compacted compacting 5000'
  ck "turn-state-$cur-untouched" "same" "$(same_board)" "a line that is $cur, not compacted, is left as it is (its time too)"
done
fresh; board "started $NOW" "gen g1" "session sidZ compacting 200"; before="$(cat "$BOARD")"
icx '__round_turn sidA g1 compacted compacting 5000'
ck turn-no-line-untouched "same" "$(same_board)" "no line of the session: nothing is added"
fresh
icx '__round_turn sidA g1 compacted compacting 5000'
ck turn-no-board "absent" "$([ -e "$BOARD" ] && echo present || echo absent)" "no board: none is made"

# ---- the gate ----
# __gate with a board: starts a round, pauses while other sessions have to compact, claims the right to
# switch, and ends the round. A stub helper answers by file (hmode) and by what `cswap switch` was logged
# (the fake cswap logs every call to FAKE_LOG), and records every call it gets while the board's lock is held.
export FAKE_LOG="$T/fake.log" SMART_COMPACT_ROUND_POLL_SEC=1 SMART_COMPACT_SWITCH_CLAIM_TTL_SEC=3
export HMODE_FILE="$T/hmode" PLANNED_FILE="$T/planned" VIOL="$T/viol" HCOUNT="$T/hcount"
env -i sleep 3600 & CLEAN_PID=$!
KILLS+=("$CLEAN_PID")
export SC_CLAUDE_PID=$CLEAN_PID FAKE_PANE_PID=$$
mkdir -p "$T/hooks"
cp "$SRC/hooks/smart-compact.sh" "$SRC/hooks/smart-compact-planned.sh" "$SRC/hooks/smart-compact-forced.sh" "$T/hooks/"
chmod +x "$T"/hooks/*.sh
# hmode: ok | sw<n> (switch <n> until it is active) | fail2 (switch 2, and 3 once 2 is excluded) |
# fail23 (like fail2, but ok once 2 or 3 is active) | fail2x (switch 2, error:x once 2 is excluded) | once2 (switch 2 the first time, ok after). FAILSW: accounts whose `cswap switch` fails, so they never
# become active (HDONE=1: an account is active once its `cswap switch` finished, through the wrapper below).
# STUB_HELPER_SLEEP delays a gate question's answer. PLANNED_HOOK: a snippet run on every `planned` question.
cat > "$T/hwap-helper.sh" <<'STUB'
#!/usr/bin/env bash
printf 'helper %s\n' "$*" >> "$FAKE_LOG"
# This helper was started by a process that holds the board's lock when it still has that file open
# (the descriptor is inherited): the call is recorded. Another gate holding the lock is not.
lock="$SC_TMP_BASE/smart-compact-round.lock"
for f in /proc/$$/fd/*; do
  [ "$(readlink "$f" 2>/dev/null)" = "$lock" ] && { printf 'helper %s\n' "$*" >> "$VIOL"; break; }
done
# the active account: the last `cswap switch` that was logged (at its start), or with HDONE the last that finished
active=1
if [ -n "${HDONE:-}" ]; then
  for n in 1 2 3; do [ -e "$DONE_DIR/done-$n" ] && active="$n"; done
else
  while read -r _ _ n; do
    case " ${FAILSW:-} " in *" $n "*) ;; *) active="$n" ;; esac
  done < <(grep '^cswap switch ' "$FAKE_LOG" 2>/dev/null)
fi
case "${1:-}" in
  # `current`: $STUB_CURRENT_LINE when a row sets it (a resume's budget), else the gate's answer below
  current) [ -n "${STUB_CURRENT_LINE:-}" ] && { printf '%s\n' "$STUB_CURRENT_LINE"; exit 0; } ;;
  accounts)
    for n in 1 2 3; do a=0; [ "$n" = "$active" ] && a=1; printf '%s k%s %s 1 0 0 0 0 - -\n' "$n" "$n" "$a"; done
    exit 0 ;;
  planned)
    [ -z "${PLANNED_HOOK:-}" ] || eval "$PLANNED_HOOK"
    cat "$PLANNED_FILE" 2>/dev/null || echo stay; exit 0 ;;
esac
# STUB_REASK_SLEEP delays every gate question of a session after its first
k="$HCOUNT.${SMART_COMPACT_SELF:-x}"; c="$(cat "$k" 2>/dev/null || echo 0)"; echo $((c + 1)) > "$k"
[ -z "${STUB_REASK_SLEEP:-}" ] || [ "$c" -lt 1 ] || sleep "$STUB_REASK_SLEEP"
# ASK_HOOK: a snippet run on a session's second gate question (the one asked once it holds the right to switch)
[ -z "${ASK_HOOK:-}" ] || [ "$c" != 1 ] || eval "$ASK_HOOK"
# FIRST_ASK_HOOK: a snippet run on a session's first gate question
[ -z "${FIRST_ASK_HOOK:-}" ] || [ "$c" != 0 ] || eval "$FIRST_ASK_HOOK"
[ -z "${STUB_HELPER_SLEEP:-}" ] || sleep "$STUB_HELPER_SLEEP"
excl=''; [ "${1:-}" = --exclude ] && excl="${2:-}"
case "$(cat "$HMODE_FILE" 2>/dev/null)" in
  sw2) [ "$active" = 2 ] && printf ok || printf 'switch 2' ;;
  fail2)
    case ",$excl," in
      *,2,*) [ "$active" = 3 ] && printf ok || printf 'switch 3' ;;
      *) [ "$active" = 2 ] && printf ok || printf 'switch 2' ;;
    esac ;;
  fail23)
    case ",$excl," in
      *,2,*) [ "$active" = 3 ] && printf ok || printf 'switch 3' ;;
      *) [ "$active" = 1 ] && printf 'switch 2' || printf ok ;;
    esac ;;
  fail2x)
    case ",$excl," in *,2,*) printf 'error:x' ;; *) printf 'switch 2' ;; esac ;;
  waitl) printf 'wait %s %s' "$(( $(date +%s) + 600 ))" "$(( $(date +%s) + 500 ))" ;;
  once2)
    c="$(cat "$HCOUNT" 2>/dev/null || echo 0)"; echo $((c + 1)) > "$HCOUNT"
    [ "$c" = 0 ] && printf 'switch 2' || printf ok ;;
  err) printf 'error:x' ;;
  *) printf ok ;;
esac
STUB
chmod +x "$T/hwap-helper.sh"
# the fake cswap, wrapped so that a finished `cswap switch <n>` leaves $DONE_DIR/done-<n>. With SWITCH_HOLD set, a
# `cswap switch` is logged, leaves $DONE_DIR/started, and goes on only once the file SWITCH_HOLD names exists: a row
# looks at the board while the switch is surely running, without guessing how long the hook takes to get there
export DONE_DIR="$T/done"; mkdir -p "$DONE_DIR" "$T/cbin"
cat > "$T/cbin/cswap" <<W
#!/usr/bin/env bash
if [ "\${1:-}" = switch ] && [ -n "\${SWITCH_HOLD:-}" ]; then
  printf 'cswap %s\n' "\$*" >> "\$FAKE_LOG"; : > "\$DONE_DIR/started"
  # (at most 60 s: a row that fails before it lets go leaves no loop behind)
  for ((i = 0; i < 1200; i++)); do [ -e "\$SWITCH_HOLD" ] && break; sleep 0.05; done
  FAKE_LOG=''
fi
"$TESTS_DIR/fakes/cswap" "\$@"; rc=\$?
[ "\${1:-}" = switch ] && [ "\$rc" = 0 ] && : > "\$DONE_DIR/done-\${2:-}"
exit \$rc
W
chmod +x "$T/cbin/cswap"
export PATH="$T/cbin:$PATH"
iso_guard "$PATH" "$T/cbin"
rm -f "$VIOL"
# gate_kill: ends every gate still running (one that waits for ever, a row's last act)
gate_kill() {
  python3 "$TESTS_DIR/lib/wait-processes.py" --terminate --match "$T/smart-compact-common.sh" || exit 1
}
gfresh() {
  gate_kill
  fresh; : > "$FAKE_LOG"; rm -f "$T"/g-* "$PLANNED_FILE" "$HCOUNT" "$HCOUNT".* "$DONE_DIR"/*
  echo ok > "$HMODE_FILE"; echo stay > "$PLANNED_FILE"
  export FAILSW=''; unset SWITCH_HOLD STUB_SWITCH_RC_2 STUB_SWITCH_SLEEP STUB_HELPER_SLEEP STUB_REASK_SLEEP HDONE PLANNED_HOOK ASK_HOOK FIRST_ASK_HOOK GATE_PRE
}
# GATE_PRE: a snippet the gate's bash runs right after it sources the library (a row overrides a function with it)
# GATE_TIMEOUT: seconds after which a gate that is run in the foreground is killed (a loop then shows as a failed row, not a hang)
# gate <name> <self> [defer] [abort_fn] [mode]: __gate in a fresh bash as session <self> (mode: planned or empty; the
# failed list is the gate's own); its return code goes to $T/g-<name>.rc
gate() {
  rm -f "$T/g-$1.rc"
  SMART_COMPACT_SELF="$2" ${GATE_TIMEOUT:+timeout "$GATE_TIMEOUT"} bash -c '. "$1"; eval "${GATE_PRE:-:}"; __HELPER_PATH="$2"; __gate "${4:-}" "${3:-}" "" "${6:-}"; echo "$?" > "$5"' \
    _ "$T/smart-compact-common.sh" "$T/hwap-helper.sh" "${3:-}" "${4:-}" "$T/g-$1.rc" "${5:-}" 2>"$T/g-$1.err"
}
gate_bg() { gate "$@" 2>/dev/null & GPID=$!; KILLS+=("$GPID"); disown "$GPID"; }
# GUARD_SEC: how long a row waits for something that has to happen (a gate or hook to end) before it calls it hung.
# A row's own deadline of 5 s or more is such a guard and is raised to this: under load a gate lap or a hook takes
# several times longer, and a guard costs nothing when the thing happens sooner. Shorter deadlines (0 to 3 s) are what
# a row asserts (still running after that long, or done within less than a poll) and are kept as given, and so is a
# guard called with EXACT=1 (hold-own-forced-released keeps "the hook ends within 6 s" as a check of its own).
GUARD_SEC=30
guard() { if [ -z "${EXACT:-}" ] && [ "$1" -ge 5 ]; then echo "$GUARD_SEC"; else echo "$1"; fi; }
# wait_rc <name> <seconds>: waits for the gate to finish, prints its return code ('running' when it did not)
wait_rc() {
  local i t; t="$(guard "$2")"
  for ((i = 0; i < t * 10; i++)); do [ -e "$T/g-$1.rc" ] && break; sleep 0.1; done
  if [ -e "$T/g-$1.rc" ]; then cat "$T/g-$1.rc"; else echo running; fi
}
switched() { grep -c '^cswap switch' "$FAKE_LOG"; }
# until_ok <seconds> <condition>: evaluates the condition every 0.1 s until it holds (rc 0) or the seconds run out
# (rc 1). For a row that needs something to have happened: under load a hook takes longer to get there, so the row
# waits for the thing itself, the seconds being only a guard against a hang
until_ok() { local i; for ((i = 0; i < $1 * 10; i++)); do eval "$2" && return 0; sleep 0.1; done; return 1; }
# hold_switch: the next `cswap switch` waits for release_switch (see SWITCH_HOLD); switch_started <seconds>: waits for it
hold_switch() { rm -f "$T/switch-go" "$DONE_DIR/started"; export SWITCH_HOLD="$T/switch-go"; }
switch_started() { until_ok "$1" '[ -e "$DONE_DIR/started" ]'; }
release_switch() { : > "$T/switch-go"; }
# settle <seconds> <condition>: for a row that checks both that something has happened and that something else has
# not: the sleep is the span in which nothing else may happen (load only makes that span hold less), the condition,
# waited for after it (30 s at most, see until_ok), is what must have happened by the time the row looks
settle() { sleep "$1"; until_ok 30 "$2"; }
has_board() { [ -e "$BOARD" ] && echo present || echo absent; }
# board_clear: ends the round the way the library does, under the board's lock (__round_clear). A plain rm while a
# hook or gate runs can land between that process's locked read and its write, and the write then puts the board
# back: the round never ends for it (a hold then waits for ever). Every delete in the library takes the lock.
board_clear() { icx '__round_clear'; }
NOW=$(date +%s)

gfresh; echo sw2 > "$HMODE_FILE"
gate one sidA
ck gate-single-session-switches "0|1|absent|3" "$(cat "$T/g-one.rc")|$(switched)|$(has_board)|$(grep '^helper ' "$FAKE_LOG" | grep -vc 'helper accounts')" "one session: the round starts and ends, one cswap switch, the helper is asked three times (the answer, again once the right to switch is held, and after the switch)"

gfresh; echo sw2 > "$HMODE_FILE"
gate d sidA 1
ck gate-defer-starts-round "5|0|present" "$(cat "$T/g-d.rc")|$(switched)|$(has_board)" "defer: the round starts, nothing is switched, the gate returns 5"

gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 300000
gate_bg w sidA; WP=$GPID
settle 2 '[ -e "$BOARD" ]'
ck gate-waits-for-other-paused "running|0|present" "$(wait_rc w 0)|$(switched)|$(has_board)" "sidB needs a compact and has no progress: the gate is still running 2 s later, with no switch, the round is on"
icx '__round_mark sidB compacted 1'
ck gate-waits-for-other "0|1|absent" "$(wait_rc w 8)|$(switched)|$(has_board)" "sidB compacted: the gate switches once and ends the round"

# the waiting gate writes its list for the statusline: <epoch> <gen>, then the detail of every session it waits for
LISTA="$SC_TMP_BASE/smart-compact-round-list.sidA"
gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 300000
old_umask="$(umask)"; umask 022
gate_bg wl sidA
until_ok 30 '[ -e "$LISTA" ]'
umask "$old_umask"
ln1="$(sed -n 1p "$LISTA" 2>/dev/null)"
ck list-mode-600 "600" "$(stat -c %a "$LISTA" 2>/dev/null)" "the list file holds session ids, project names and dialog reasons: under umask 022 a gate lap still leaves it 0600, like every other state file"
ck list-written-by-gate "present|$(sed -n 's/^gen //p' "$BOARD")|sidB${TAB}proj${TAB}n${TAB}busy${TAB}-" "$([ -e "$LISTA" ] && echo present || echo absent)|${ln1#* }|$(sed -n 2p "$LISTA" 2>/dev/null)" "a gate that waits for sidB writes smart-compact-round-list.sidA: its first line ends with the board's gen, the second is sidB's detail"
case "${ln1%% *}" in ''|*[!0-9]*) bad list-written-epoch "an epoch first" "'$ln1'" ;; *) [ $(( $(date +%s) - ${ln1%% *} )) -le 5 ] && pass list-written-epoch "the first field is a current epoch" || bad list-written-epoch "within 5 s" "$ln1" ;; esac
[ "$(sed -n '$=' "$LISTA")" = 2 ] && pass list-written-lines "two lines: the stamp and one session" || bad list-written-lines "2 lines" "$(sed -n '$=' "$LISTA")"
icx '__round_mark sidB compacted 1'
ck list-removed-when-empty "0|1|absent|0" "$(wait_rc wl 8)|$(switched)|$(has_board)|$(lists)" "sidB compacted: the gate switches, the board is deleted, and the list file is gone"

# an empty list while another session holds the right to switch: the gate deletes its own file
gfresh; echo sw2 > "$HMODE_FILE"; NOW=$(date +%s)
board "started $NOW" "gen g9" "switching sidZ:1 $NOW"
mkdir -p "$SC_TMP_BASE"; printf '1 g9\nsidZ\tp\t-\tbusy\t-\n' > "$LISTA"
gate_bg we sidA
until_ok 30 '[ ! -e "$LISTA" ]'
ck list-removed-when-list-empty "absent|running|0" "$([ -e "$LISTA" ] && echo present || echo absent)|$(wait_rc we 0)|$(switched)" "nothing to wait for but another session holds the right to switch: the gate removes its list file and keeps waiting"
gate_kill

# a session id that cannot be a file name's end gets no list file
for badsid in 'a/b' 'a b'; do
  case "$badsid" in */*) bl=slash ;; *) bl=space ;; esac
  gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 300000
  gate_bg wb "$badsid"
  settle 2 '[ -e "$BOARD" ]'
  ck "list-not-written-bad-sid-$bl" "0|running|0|present" "$(lists)|$(wait_rc wb 0)|$(switched)|$(has_board)" "SMART_COMPACT_SELF '$badsid': no list file is written, and the gate waits as usual"
  gate_kill
done

# one rule for which session ids get a list file: __round_list_file prints nothing and fails for the others
for badsid in '' 'a/b' 'a b'; do
  icx_out="$(bash -c 'set -u; . "$1"; __round_list_file "$2"; echo "rc=$?"' _ "$T/smart-compact-common.sh" "$badsid" | tr '\n' '|')"
  ck "list-file-bad-sid-[$badsid]" "rc=1|" "$icx_out" "__round_list_file '$badsid' prints no path and fails"
done
got="$(bash -c 'set -u; . "$1"; __round_list_file "$2"; echo " rc=$?"' _ "$T/smart-compact-common.sh" sidA)"
ck list-file-good-sid "$SC_TMP_BASE/smart-compact-round-list.sidA rc=0" "$got" "a usable session id gets its path"
# the list path being a directory is left alone (mv would move the temp file into it)
rm -rf "$SC_TMP_BASE"; mkdir -p "$LISTA"
icx_out="$(SMART_COMPACT_SELF=sidA icx '__round_list_write g1 1 "sidB	p	-	busy	-"; echo "rc=$?"' 2>&1)"
ck list-write-dir-in-the-way "rc=0|0" "$icx_out|$(ls "$LISTA" | wc -l)" "the list file's path is a directory: __round_list_write returns 0 and puts nothing in it"
rm -rf "$LISTA"

# a gate that leaves the wait takes its own list file away: abort_fn said stop (the user is back in the session)
export ABORT_FILE="$T/abort"
ab_wait_list() { until_ok 30 '[ -e "$LISTA" ]'; }
gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 300000; rm -f "$ABORT_FILE"
export GATE_PRE='__ab() { [ ! -e "$ABORT_FILE" ]; }'
gate_bg la sidA "" __ab
ab_wait_list
had="$([ -e "$LISTA" ] && echo present || echo absent)"
: > "$ABORT_FILE"
ck list-dropped-on-abort "present|4|absent" "$had|$(wait_rc la 8)|$([ -e "$LISTA" ] && echo present || echo absent)" "a waiting gate has written its list; abort_fn says stop while sidB is still waited for: the gate returns 4 and its list file is gone"
# the abort comes after the wait ended (sidB compacted, the claim is held, the helper is asked again)
gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 300000; rm -f "$ABORT_FILE"
export GATE_PRE='__ab() { [ ! -e "$ABORT_FILE" ]; }'
export ASK_HOOK=': > "$ABORT_FILE"'
gate_bg lb sidA "" __ab
ab_wait_list
had="$([ -e "$LISTA" ] && echo present || echo absent)"
icx '__round_mark sidB compacted 1'
ck list-dropped-on-abort-after-wait "present|4|0|absent" "$had|$(wait_rc lb 8)|$(switched)|$([ -e "$LISTA" ] && echo present || echo absent)" "the list is empty, the claim is held and the abort comes with the second question: return 4, no switch, no list file"
# a gate that waits for an account's reset (no round) and is told to stop
gfresh; echo waitl > "$HMODE_FILE"; rm -f "$ABORT_FILE"; : > "$ABORT_FILE"
export GATE_PRE='__ab() { [ ! -e "$ABORT_FILE" ]; }'
mkdir -p "$SC_TMP_BASE"; printf '%s g1\nsidZ\tp\t-\tbusy\t-\n' "$(date +%s)" > "$LISTA"
GATE_TIMEOUT=15 gate lc sidA "" __ab
ck list-dropped-on-abort-in-hold "4|absent" "$(cat "$T/g-lc.rc" 2>/dev/null)|$([ -e "$LISTA" ] && echo present || echo absent)" "the gate waits for an account and is told to stop: return 4, and a list file of its own is gone"
unset GATE_PRE ASK_HOOK ABORT_FILE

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
until_ok "$GUARD_SEC" '! kill -0 "$APID" 2>/dev/null'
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
SMART_COMPACT_ROUND_ASK_SEC=2 gate_bg r sidA
sleep 2
echo ok > "$HMODE_FILE"
ck window-reset-ends-round "0|0|absent" "$(wait_rc r 8)|$(switched)|$(has_board)" "the helper says ok while the gate is paused (planned says stay): it returns 0, no switch, the board is gone"

gfresh; board "started $NOW"; echo 'switch 3' > "$PLANNED_FILE"
gate p sidA
ck planned-switch-keeps-round "0|0|present" "$(cat "$T/g-p.rc")|$(switched)|$(has_board)" "ok but planned says switch 3: the gate lets the turn through and the board stays"

# The window reset during a round the account's limit started (a forced line on the board), while planned still
# says switch: when every session the round still waits for waits for the user, the round ends with no switch
# rstate <sid> <line>...: adds lines to a session's state file (sim wrote its mux)
rstate() { local f="$SC_TMP_BASE/-x/$1/smart-compact-state"; shift; printf '%s\n' "$@" >> "$f"; }
# dissolved <id>: whether the dissolved marker names round <id>
dissolved() { [ "$(cat "$SC_TMP_BASE/smart-compact-round.dissolved" 2>/dev/null)" = "$1" ] && echo yes || echo no; }
# rboard [<line>...]: a forced board, round g1, sidA skipped; the helper says ok, planned says switch 3
rboard() { gfresh; board "started $NOW" "gen g1" "forced $NOW" "session sidA skipped $NOW" "$@"; echo 'switch 3' > "$PLANNED_FILE"; }
export GATE_TIMEOUT=60

gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 300000 waiting
SMART_COMPACT_ROUND_ASK_SEC=2 gate_bg r sidA
until_ok 10 '[ -e "$LISTA" ]'
forced="$(grep -c '^forced ' "$BOARD")"
echo 'switch 3' > "$PLANNED_FILE"; echo ok > "$HMODE_FILE"
ck reset-dissolve-dialog "1|0|0|absent" "$forced|$(wait_rc r 8)|$(switched)|$(has_board)" "the gate's own question said switch 2 (the board gets a forced line), then ok with planned saying switch 3, sidB at a dialog: the gate returns 0, no switch, the board is gone"

gfresh; echo 'switch 3' > "$PLANNED_FILE"; sim sidB 300000
gate_bg mp sidA "" "" planned
until_ok 10 '[ -e "$LISTA" ]'
ck gate-planned-no-forced "present|0" "$(has_board)|$(grep -c '^forced ' "$BOARD")" "a round the planned query started has no forced line"
gate_kill

for c in paused pause-flag; do
  rboard; sim sidB 300000 busy
  case "$c" in
    paused) rstate sidB phase=paused kind=planned "phase_at=$NOW" ;;
    pause-flag) rstate sidB phase=armed kind=planned "phase_at=$NOW" pause=1 ;;
  esac
  gate d sidA
  ck "reset-dissolve-$c" "0|0|absent|yes" "$(cat "$T/g-d.rc")|$(switched)|$(has_board)|$(dissolved g1)" "sidB is busy but $c (waits for the user): the round ends, no switch, the dissolved marker names it"
done
# a forced flow that waits for an input box it cannot read does not wait for the user, busy or stopped (idle): its
# follower types the /compact once it can read the box, so the round goes on
for st in busy idle; do
  rboard; sim sidB 300000 "$st"
  live; rstate sidB phase=queued kind=forced "phase_at=$NOW" "box_wait_pid=$LP" "box_wait_start=$LS"
  gate d sidA
  ck "reset-dissolve-box-wait-$st" "0|0|present|no" "$(cat "$T/g-d.rc")|$(switched)|$(has_board)|$(dissolved g1)" "sidB is $st and its forced flow waits for its input box: it does not wait for the user, the round goes on"
done

# a flag an older version tied to the window before the reset: still waits for the user, so the round ends
rboard; sim sidB 300000 busy
rstate sidB phase=armed kind=planned "phase_at=$NOW" pause=1 "pause_obs=a@x.com-org1 $((NOW - 9000)) $((NOW + 90000))"
printf '{"oauthAccount":{"emailAddress":"a@x.com","organizationUuid":"org1"}}\n' > "$CLAUDE_CONFIG_DIR/.claude.json"
printf '50 %s 20 %s\n' $((NOW + 9000)) $((NOW + 90000)) > "$HWAP_HINT_DIR/usage-a@x.com-org1"
gate d sidA
ck reset-dissolve-pause-flag-old-window "0|0|absent|yes" "$(cat "$T/g-d.rc")|$(switched)|$(has_board)|$(dissolved g1)" "sidB is busy, armed with a pause flag of the window before the reset: it waits for the user, the round ends, no switch"
rm -f "$CLAUDE_CONFIG_DIR/.claude.json" "$HWAP_HINT_DIR/usage-a@x.com-org1"

rboard; sim sidB 300000 busy
gate d sidA
ck reset-busy-keeps-waiting "0|0|present|no" "$(cat "$T/g-d.rc")|$(switched)|$(has_board)|$(dissolved g1)" "sidB works by itself: the gate lets its turn through and the round goes on"
rboard; sim sidB 300000 waiting; sim sidC 300000 busy %2
gate d sidA
ck reset-mixed-keeps-waiting "0|present" "$(switched)|$(has_board)" "sidB at a dialog, sidC working: the round goes on"
rboard "session sidC compacting $NOW"; sim sidB 300000 waiting
gate d sidA
ck reset-compacting-keeps-waiting "0|present" "$(switched)|$(has_board)" "sidB at a dialog, sidC compacting on the board: the round goes on"
rboard; sim sidB 300000 waiting; sim sidC 300000 busy %2
gate d sidC
ck reset-self-working-keeps-waiting "0|present" "$(switched)|$(has_board)" "the gate runs in sidC, which works and still has to compact (the list never names itself): the round goes on"
gfresh; board "started $NOW" "gen g1" "session sidA compacted $NOW"; echo 'switch 3' > "$PLANNED_FILE"; sim sidB 300000 waiting
gate d sidC
ck reset-not-forced-keeps-waiting "0|present" "$(switched)|$(has_board)" "a round the planned query started (no forced line): sidB's dialog is waited for as before"
rboard; echo stay > "$PLANNED_FILE"; sim sidB 300000 waiting
gate d sidA
ck reset-stay-ends-round "0|absent|no" "$(switched)|$(has_board)|$(dissolved g1)" "planned says stay: the round ends as before (no dissolved marker)"
rboard
gate d sidA
r1="$(cat "$T/g-d.rc")|$(has_board)"
gate p sidA "" "" planned
ck reset-empty-list-switches "0|present|0|1|absent" "$r1|$(cat "$T/g-p.rc")|$(switched)|$(has_board)" "nobody left to wait for: nothing ends the round, and the planned gate switches as usual"

# a planned gate that waits for the list asks its own question too, every time it asks planned again
rboard; sim sidB 300000 waiting
gate p sidC "" "" planned
ck reset-dissolve-planned-waiter "1|0|absent|yes" "$(cat "$T/g-p.rc")|$(switched)|$(has_board)|$(dissolved g1)" "a planned gate in a forced round, its own question says ok, sidB at a dialog: it ends the round and returns 1, no switch"
# a planned gate that waited for a round another gate ended does not start a new one (planned still says switch)
rboard; sim sidB 300000 busy
SMART_COMPACT_ROUND_ASK_SEC=600 gate_bg w sidC "" "" planned
until_ok 10 '[ -e "$LISTF.sidC" ]'
sed -i 's/"status":"busy"/"status":"waiting"/' "$SD"/*.json
gate d sidA
ck reset-dissolve-waiter-no-new-round "absent|1|absent|0" "$(has_board)|$(wait_rc w 8)|$(has_board)|$(switched)" "sidC's planned gate waits for sidB, sidB goes to a dialog, sidA's gate ends the round: sidC's gate returns 1 and makes no new board"

# Review Focus: a session starts compacting after the roll call, before the lock
rboard; sim sidB 300000 waiting
export GATE_PRE='eval "$(declare -f __round_waiting_detail | sed "1s/^__round_waiting_detail/__wd0/")"; __round_waiting_detail() { __wd0 "$@"; __round_mark sidC compacting "$(date +%s)"; }'
gate d sidA
unset GATE_PRE
ck reset-dissolve-board-changed "0|0|present|1|no" "$(cat "$T/g-d.rc")|$(switched)|$(has_board)|$(grep -c '^session sidC compacting' "$BOARD")|$(dissolved g1)" "sidC is marked compacting between the roll call and the lock: the round goes on"
# Review Focus: two planned gates decide in the same lap: one ends the round, neither makes a new one
rboard; echo sw2 > "$HMODE_FILE"; sim sidB 300000 waiting
SMART_COMPACT_ROUND_ASK_SEC=2 gate_bg t1 sidC "" "" planned; SMART_COMPACT_ROUND_ASK_SEC=2 gate_bg t2 sidD "" "" planned
until_ok 10 '[ -e "$LISTF.sidC" ] && [ -e "$LISTF.sidD" ]'
echo ok > "$HMODE_FILE"
ck reset-dissolve-two-gates "1|1|0|absent" "$(wait_rc t1 8)|$(wait_rc t2 8)|$(switched)|$(has_board)" "two planned gates wait, then the account is usable: both return 1, no switch, no board is made again"
# Review Focus: the dialog closes while planned is asked
rboard; sim sidB 300000 waiting
export PLANNED_HOOK='sed -i "s/\"status\":\"waiting\"/\"status\":\"busy\"/" "$SMART_COMPACT_SESSIONS_DIR"/*.json'
gate d sidA
unset PLANNED_HOOK
ck reset-dialog-closed-keeps-waiting "0|present" "$(switched)|$(has_board)" "sidB's dialog closes (busy) while planned is asked: the round goes on"
# Review Focus: an idle session with a cold cache is not on the list, so it does not keep the round
rboard; sim sidB 300000 waiting; SIM_AGE=4000 sim sidD 300000 idle %4
gate d sidA
ck reset-dissolve-cold-idle-ignored "0|absent|yes" "$(switched)|$(has_board)|$(dissolved g1)" "sidB at a dialog, sidD idle with a cold cache: the round ends"
# a busy session or one at a dialog whose cache is cold is not on the list either: the other session's compact switches
for st in waiting busy; do
  gfresh; echo sw2 > "$HMODE_FILE"; board "started $NOW" "gen c1" "session sidA compacted $NOW"; SIM_AGE=4000 sim sidB 300000 "$st"
  gate c sidA
  case "$st" in waiting) n=dialog ;; *) n=$st ;; esac
  ck "cold-$n-switches" "0|1|absent" "$(cat "$T/g-c.rc")|$(switched)|$(has_board)" "sidA compacted, sidB $st with a cache 4000 s old: sidA's gate switches, the board is gone"
done
unset GATE_TIMEOUT

gfresh; board "started $NOW"
gate s sidA
ck stale-round-after-switch "0|0|absent|1" "$(cat "$T/g-s.rc")|$(switched)|$(has_board)|$(grep -c '^helper planned' "$FAKE_LOG")" "a board is left over and the helper says ok, planned says stay: the gate clears it"

# a failed switch is kept on the board for the rest of the round
gfresh; echo fail2x > "$HMODE_FILE"; export STUB_SWITCH_RC_2=1 FAILSW=2
gate f sidA
ck failed-switch-not-retried "3|1|started failed 2 forced" "$(cat "$T/g-f.rc")|$(switched)|$(bd | grep -v '^session' | sed 's/^forced [0-9]*$/forced/' | tr '\n' ' ' | sed 's/started [0-9]*/started/; s/ *$//')" "cswap switch 2 fails: the round stays with failed 2 on it, and 2 is not tried again"
ck failed-switch-excluded "helper|helper|helper --exclude 2" "$(grep '^helper ' "$FAKE_LOG" | grep -v 'helper accounts' | sed 's/ *$//' | paste -sd'|')" "the question after the failure carries --exclude 2"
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
mkdir -p "$SC_TMP_BASE/-x/sidA"
printf 'phase=compacting\nkind=planned\nphase_at=%s\ndirty=0\nskip=0\nsuppress=0\nmux=tmux /s %%1\n' "$(date +%s)" > "$SC_TMP_BASE/-x/sidA/smart-compact-state"
jq -n --arg tp "$T/projects/-x/sidA.jsonl" '{session_id: "sidA", transcript_path: $tp, cwd: "/tmp", hook_event_name: "PostCompact", trigger: "manual"}' \
  | "$BASH" "$T/hooks/smart-compact-planned.sh" >"$T/o-plan" 2>"$T/e-plan" & PP=$!
KILLS+=("$PP")
until_ok "$GUARD_SEC" '! kill -0 "$PP" 2>/dev/null'
kill -0 "$PP" 2>/dev/null && pd=running || pd=done
ck postcompact-does-not-wait-self "done|1|absent|1" "$pd|$(switched)|$(has_board)|$(conts)" "its own roll-call entry needs a compact and it is not marked: it does not wait for itself, it switches and sends the follow-up key"

# ---- fix round 1 ----
# F1: an answer that predates another gate's switch must not become a second switch. B's first question
# is slow (2 s) and was answered before A switched; by the time B has a board of its own, A is done.
gfresh; echo sw2 > "$HMODE_FILE"; export STUB_SWITCH_SLEEP=1
STUB_HELPER_SLEEP=2 gate_bg b sidB
sleep 0.3
gate_bg a sidA
ra="$(wait_rc a 10)"; rb="$(wait_rc b 10)"
ck gate-stale-answer-lone "0|0|1|absent" "$ra|$rb|$(switched)|$(has_board)" "B's stale 'switch 2' arrives after A switched and cleared the board: B makes a new board, asks again, hears ok: one cswap switch"
gfresh; echo sw2 > "$HMODE_FILE"; export STUB_SWITCH_SLEEP=1
board "started $NOW" "session sidA compacted $NOW" "session sidB compacted $NOW"
STUB_HELPER_SLEEP=2 gate_bg b sidB
sleep 0.3
gate_bg a sidA
ra="$(wait_rc a 10)"; rb="$(wait_rc b 10)"
ck gate-stale-answer-others "0|0|1|absent" "$ra|$rb|$(switched)|$(has_board)" "the same with both sessions compacted on the old board: still one cswap switch"
gfresh; echo once2 > "$HMODE_FILE"
gate q1 sidA
ck reask-lone-session "0|0|2" "$(cat "$T/g-q1.rc")|$(switched)|$(cat "$HCOUNT")" "alone on the board it is still asked again once the right to switch is held: the second answer is ok, nothing is switched"
gfresh; echo once2 > "$HMODE_FILE"; echo 'switch 3' > "$PLANNED_FILE"
gate q2 sidA
ck ok-after-reask-asks-planned "0|0|present" "$(cat "$T/g-q2.rc")|$(switched)|$(has_board)" "a round the gate made itself, ok on the second answer, planned says switch 3: the round stays (it never ends without asking planned)"

# F2: sessions that cannot start a forced compact (no defer) are not waited for
gfresh; echo sw2 > "$HMODE_FILE"; sim sidA 300000; sim sidB 300000
gate_bg a sidA; gate_bg b sidB
ra="$(wait_rc a 12)"; rb="$(wait_rc b 12)"
ck two-skipping-gates-resolve "0|0|1|absent" "$ra|$rb|$(switched)|$(has_board)" "two sessions that need a compact and both only gate (no defer): they do not wait for each other, one switch, both return"
gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 300000
gate_bg s sidA
settle 1.5 'grep -q "^session sidA skipped " "$BOARD" 2>/dev/null'
ck gate-marks-itself-skipped "session sidA skipped" "$(grep -o '^session sidA [a-z]*' "$BOARD")" "a gate without defer puts its own session on the board as skipped"
icx "__round_mark sidA compacted $NOW"
ck compacted-after-skipped "session sidA compacted $NOW" "$(grep '^session sidA' "$BOARD" | tr -s ' ')" "a later compacted replaces skipped (last mark wins), one line"
gate_kill
gfresh; echo sw2 > "$HMODE_FILE"
gate d2 sidA 1
ck defer-does-not-skip "5|0" "$(cat "$T/g-d2.rc")|$(grep -c '^session' "$BOARD")" "a gate with defer (the forced flow compacts first) does not mark itself skipped"
fresh; sim sidA 300000
board "started $NOW" "session sidA skipped $NOW"
waiting "$NOW"
ck skipped-not-waited "" "$WAIT" "a skipped session that needs a compact is not waited for"

# F3: the planned switch takes part in the claim. A forced gate that arrives while it switches waits, then
# asks again and finds the account already switched.
# (the lease is 60 s in these two rows: the switch is held until the gate below has asked, and a 3 s lease could run out
# meanwhile under load, which would let the gate take the claim over and switch a second time)
gfresh; export HDONE=1 SMART_COMPACT_SWITCH_CLAIM_TTL_SEC=60; echo sw2 > "$HMODE_FILE"; echo 'switch 2' > "$PLANNED_FILE"; hold_switch
mkdir -p "$SC_TMP_BASE/-x/sidP"
printf 'phase=compacting\nkind=planned\nphase_at=%s\ndirty=0\nskip=0\nsuppress=0\n' "$(date +%s)" > "$SC_TMP_BASE/-x/sidP/smart-compact-state"
jq -n --arg tp "$T/projects/-x/sidP.jsonl" '{session_id: "sidP", transcript_path: $tp, cwd: "/tmp", hook_event_name: "PostCompact", trigger: "manual"}' \
  | "$BASH" "$T/hooks/smart-compact-planned.sh" >"$T/o-plan" 2>"$T/e-plan" & PP=$!
KILLS+=("$PP")
switch_started 30
ck planned-switch-holds-claim "1|1" "$(grep -c '^cswap switch' "$FAKE_LOG")|$(grep -c '^switching sidP' "$BOARD" 2>/dev/null)" "while the planned flow switches, the board is there with its claim"
# (the gate's __round_claim logs each return code to $T/g-claim: the switch is let go only once the gate has been
# refused the claim (2: sidP holds it), so the row sees the gate wait for the claim, not merely arrive)
GATE_PRE='eval "$(declare -f __round_claim | sed "1s/^__round_claim/__claim_orig/")"; __round_claim() { __claim_orig "$@"; local rc=$?; echo "$rc" >> '"'$T/g-claim'"'; return "$rc"; }' \
  gate_bg g sidB
until_ok "$GUARD_SEC" 'grep -qx 2 "$T/g-claim" 2>/dev/null'
refused="$(grep -cx 2 "$T/g-claim" 2>/dev/null)"
release_switch
until_ok "$GUARD_SEC" '! kill -0 "$PP" 2>/dev/null'
rg="$(wait_rc g 10)"
export SMART_COMPACT_SWITCH_CLAIM_TTL_SEC=3
ck planned-switch-gate-waits "0|1|absent|yes" "$rg|$(switched)|$(has_board)|$([ "${refused:-0}" -ge 1 ] && echo yes || echo no)" "a forced gate that arrives during the planned switch is refused the claim and waits, then asks again and does not switch a second time"

# F4: the holder's stamp is refreshed right before it switches. The question asked once the claim is held
# takes 2 s here, so a stamp that is not refreshed is 2 s older than the start of the switch.
gfresh; echo sw2 > "$HMODE_FILE"; export STUB_REASK_SLEEP=2; hold_switch
T0=$(date +%s)
gate_bg h sidA
switch_started 30
stamp="$(sed -n 's/^switching sidA:[0-9]* //p' "$BOARD")"
release_switch
if [ -n "$stamp" ] && [ $((stamp - T0)) -ge 2 ]; then pass claim-refreshed-before-switch "the claim's stamp is from the start of the switch ($((stamp - T0)) s after the gate started)"; else bad claim-refreshed-before-switch "stamp at least 2 s after the start" "stamp '$stamp', start $T0"; fi
wait_rc h 10 >/dev/null
ck claim-ttl-default "120" "$(env -u SMART_COMPACT_SWITCH_CLAIM_TTL_SEC bash -c '. "$1"; echo $SMART_COMPACT_SWITCH_CLAIM_TTL_SEC' _ "$T/smart-compact-common.sh")" "the default lease is 120 s"

# F5: a clear is conditional on the board it looked at
fresh
board "started 1000"
icx '__round_clear_if 999 me'; rc=$?
ck clear-if-other-round "1|present" "$rc|$(has_board)" "another round's board (different started): kept"
icx '__round_clear_if 1000 me'; rc=$?
ck clear-if-same-round "0|absent" "$rc|$(has_board)" "the same round: deleted"
icx '__round_clear_if 1000 me'; rc=$?
ck clear-if-no-board "0" "$rc" "no board: nothing to do"
board "started 1000" "switching other $(date +%s)"
icx '__round_clear_if 1000 me'
ck clear-if-other-holds-claim "present" "$(has_board)" "another session holds a fresh claim: kept"
board "started 1000" "switching me $(date +%s)"
icx '__round_clear_if 1000 me'
ck clear-if-own-claim "absent" "$(has_board)" "its own claim does not keep the board"
board "started 1000" "switching other $(( $(date +%s) - 1000 ))"
icx '__round_clear_if 1000 me'
ck clear-if-claim-expired "absent" "$(has_board)" "another session's claim past its lease does not keep the board"
gfresh; board "started $NOW"
export PLANNED_HOOK='printf "started 5555\n" > "$SC_TMP_BASE/smart-compact-round"'
gate k sidA
ck ok-clear-keeps-newer-round "0|started 5555" "$(cat "$T/g-k.rc")|$(cat "$BOARD")" "the board is replaced by a newer round while planned is being asked: the gate's clear leaves it"

gfresh; echo sw2 > "$HMODE_FILE"; hold_switch; echo 'switch 3' > "$PLANNED_FILE"   # (planned keeps the newer round, as it does for the gate's last question)
gate_bg n sidA
switch_started 30
printf 'started 7777\n' > "$BOARD"
release_switch
ck switch-clear-keeps-newer-round "0|1|started 7777
checked N" "$(wait_rc n 10)|$(switched)|$(sed 's/^checked [0-9][0-9]*$/checked N/' "$BOARD" 2>/dev/null)" "a newer round replaces the board while the switch runs: the switch's clear leaves it (the gate's last question, once the account is usable, adds a checked line to it)"

# F5 again: the board's identity is its generation, not the second it started in
fresh
board "started 1000" "gen aaa"
icx '__round_clear_if aaa me'; rc=$?
ck clear-if-same-gen "0|absent" "$rc|$(has_board)" "the same generation: deleted"
board "started 1000" "gen bbb"
icx '__round_clear_if aaa me'; rc=$?
ck clear-if-same-second-new-gen "1|present" "$rc|$(has_board)" "a board made in the same second but with another generation: kept"
gfresh; board "started $NOW" "gen first"
export PLANNED_HOOK='printf "started %s\ngen second\n" '"$NOW"' > "$SC_TMP_BASE/smart-compact-round"'
gate k2 sidA
ck ok-clear-keeps-same-second-round "0|gen second" "$(cat "$T/g-k2.rc")|$(grep '^gen' "$BOARD")" "the board is replaced within the same second while planned is asked: the gate's clear leaves it"

# F9: the refresh says whether the claim is still ours and written
fresh
board "started 1000" "gen g" "switching me 500"
icx '__round_refresh me 900'; rc=$?
ck refresh-ours "0|switching me 900" "$rc|$(grep '^switching' "$BOARD")" "the holder's refresh succeeds and renews the stamp"
board "started 1000" "gen g" "switching other 500"
icx '__round_refresh me 900'; rc=$?
ck refresh-not-ours "1|switching other 500" "$rc|$(grep '^switching' "$BOARD")" "a claim another session holds is not refreshed: rc 1, untouched"
board "started 1000" "gen g"
icx '__round_refresh me 900'; rc=$?
ck refresh-no-claim "1" "$rc" "no claim on the board: rc 1"
rm -f "$BOARD"
icx '__round_refresh me 900'; rc=$?
ck refresh-no-board "1|absent" "$rc|$(has_board)" "no board: rc 1, none made"
# the claim is taken over between the gate's claim and its refresh (the second question is where the
# hook lands): the gate does not switch on a claim that is no longer its own
gfresh; echo sw2 > "$HMODE_FILE"
export ASK_HOOK='printf "started %s\nswitching other %s\n" "$(date +%s)" "$(date +%s)" > "$SC_TMP_BASE/smart-compact-round"'
gate_bg u sidA
ck refresh-fails-no-switch "running|0" "$(wait_rc u 1)|$(switched)" "another session took the claim while this gate was asked again: this gate does not switch, it goes back to ask"
gate_kill

# ---- final review wave ----
# F1: two gate processes of one session: the claim belongs to the process, not to the session id
gfresh; echo sw2 > "$HMODE_FILE"; export STUB_HELPER_SLEEP=0.5 STUB_SWITCH_SLEEP=1
gate_bg a1 sidA; gate_bg a2 sidA
ra="$(wait_rc a1 10)"; rb="$(wait_rc a2 10)"
ck same-session-gates-one-switch "0|0|1|absent" "$ra|$rb|$(switched)|$(has_board)" "two gates of the same session at once: one cswap switch (the claim holder is the gate process, not the session)"
fresh
board "started 1000" "gen g" "switching sidA:111 $NOW"
icx 'SMART_COMPACT_SELF=sidA; __round_claim sidA:222 '"$NOW"' g'; rc=$?
ck claim-same-session-other-process "2" "$rc" "a claim held by another process of the same session is not taken"
board "started 1000" "gen g" "switching sidA:111 $NOW"
icx '__round_refresh sidA:222 '"$NOW"; rc=$?
ck refresh-same-session-other-process "1" "$rc" "nor refreshed"
board "started 1000" "gen g" "switching sidA:111 $(date +%s)"
icx '__round_clear_if g sidA:222'
ck clear-if-same-session-other-process "present" "$(has_board)" "nor does its clear delete the board"
got="$(icx 'SMART_COMPACT_SELF=sidA; [ "$(__round_token)" = "sidA:$$" ] && echo ok')"
ck round-token "ok" "$got" "the claim token is the session id and the process id"

# F2: the last locked check before switching refuses a compacting session that came after the claim
fresh
board "started 1000" "gen g" "switching s1:5 $NOW" "session sidX compacting $NOW"
icx '__round_refresh s1:5 '"$NOW"; rc=$?
ck refresh-refuses-compacting "1" "$rc" "another session compacting (fresh): the refresh fails"
board "started 1000" "gen g" "switching s1:5 $NOW" "session sidX compacting $((NOW - 901))"
icx '__round_refresh s1:5 '"$NOW"; rc=$?
ck refresh-ignores-old-compacting "0" "$rc" "one that started compacting more than 900 s ago does not count"
board "started 1000" "gen g" "switching s1:5 $NOW" "session s1 compacting $NOW"
icx '__round_refresh s1:5 '"$NOW"; rc=$?
ck refresh-ignores-own-compacting "0" "$rc" "nor does the claim holder's own session"
gfresh; echo sw2 > "$HMODE_FILE"
export ASK_HOOK='printf "session sidX compacting %s\n" "$(date +%s)" >> "$SC_TMP_BASE/smart-compact-round"'
gate_bg v sidA
ck refresh-compacting-no-switch "running|0" "$(wait_rc v 1)|$(switched)" "a session starts compacting while the gate is asked again: no switch, the gate goes back to waiting"
gate_kill

# F3: a claim belongs to the board the waiting list was counted for
gfresh; echo sw2 > "$HMODE_FILE"
export GATE_PRE='__round_waiting_detail() { printf "started %s\ngen g%s\n" "$(date +%s)" "$RANDOM$RANDOM" > "$(__round_file)"; }'
gate_bg y sidA
ck claim-refuses-replaced-board "running|0" "$(wait_rc y 1)|$(switched)" "the board is replaced by a new round after the waiting list was counted: no claim, no switch"
gate_kill
unset GATE_PRE
fresh
board "started 1000" "gen new"
icx '__round_claim s1:5 '"$NOW"' old'; rc=$?
ck claim-wrong-gen "1|" "$rc|$(grep '^switching' "$BOARD")" "__round_claim given another generation: 1, nothing written"
icx '__round_claim s1:5 '"$NOW"' new'; rc=$?
ck claim-right-gen "0" "$rc" "the same generation: taken"

# F4: a failed compact (a main-agent tool call while compacting) puts the session on the board as skipped
gfresh; sim sidA 300000; echo 'switch 3' > "$PLANNED_FILE"
board "started $NOW" "session sidA compacting $NOW"
mkdir -p "$SC_TMP_BASE/-x/sidA"
printf 'phase=compacting\nkind=forced\nphase_at=%s\ndirty=0\nskip=0\nsuppress=0\nmux=tmux /s %%1\ninterrupted=1\nstop_pending=0\npc_pid=0\n' "$(date +%s)" > "$SC_TMP_BASE/-x/sidA/smart-compact-state"
send sidA PreToolUse --arg tool_name Bash
ck failed-compact-marks-skipped "session sidA skipped" "$(grep '^session sidA' "$BOARD" | cut -d' ' -f1-3)" "the forced flow sees a main-agent tool call while compacting: the compacting mark does not stay for 900 s"

# F5: a gate does not turn a compacting session into skipped
gfresh; echo sw2 > "$HMODE_FILE"; sim sidC 300000
board "started $NOW" "session sidB compacting $NOW"
gate_bg m sidB
sleep 1.5
ck skip-keeps-compacting "session sidB compacting" "$(grep '^session sidB' "$BOARD" | cut -d' ' -f1-3)" "a gate of a session the board has as compacting leaves that mark"
gate_kill

# F6: a paused gate asks the helper no more often than every SMART_COMPACT_ROUND_ASK_SEC (120 s)
gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 300000
gate_bg p sidA
settle 4 '[ "$(grep "^helper " "$FAKE_LOG" | grep -vc -e "helper accounts" -e "helper planned")" -ge 1 ]'
ck paused-gate-asks-rarely "1" "$(grep '^helper ' "$FAKE_LOG" | grep -vc -e 'helper accounts' -e 'helper planned')" "paused for 4 s (four polls): the helper was asked once"
gate_kill

# F6: both flows' signal handlers give the board's lock back before they take the state lock
for spec in smart-compact-forced.sh:__forced_on_signal smart-compact-planned.sh:__on_signal; do
  f="${spec%%:*}" fn="${spec##*:}"
  body="$(sed -n "/^$fn() {/,/^}/p" "$T/hooks/$f")"
  u="$(printf '%s\n' "$body" | grep -n '__round_unlock' | head -n1 | cut -d: -f1)"
  l="$(printf '%s\n' "$body" | grep -n '__lock ' | head -n1 | cut -d: -f1)"
  if [ -n "$u" ] && [ -n "$l" ] && [ "$u" -lt "$l" ]; then pass "signal-handler-unlocks-board-${f%.sh}" "$fn calls __round_unlock before __lock"; else bad "signal-handler-unlocks-board-${f%.sh}" "__round_unlock before __lock" "unlock line '$u', lock line '$l'"; fi
done

# F7: the gate and the roll call use one identity
got="$(SMART_COMPACT_SELF='a b' bash -c '. "$1"; [ "$(__round_self)" = "gate-$$" ] && echo same; SMART_COMPACT_SELF=sidZ; __round_self' _ "$T/smart-compact-common.sh" | tr '\n' ' ')"
ck round-self-identity "same sidZ" "$got" "no usable session id (empty or with a space): gate-<pid>; else the session id"

# ---- the gate's planned mode (the planned switch flow takes part in a round) ----
# __gate with mode planned asks the helper's `planned` query, marks its session compacted (it has just
# compacted), switches at most once and returns 0 (switched), 1 (no switch) or 4 (abort_fn said stop).
hnp() { grep '^helper ' "$FAKE_LOG" | grep -v 'helper accounts'; }
gfresh; echo 'switch 2' > "$PLANNED_FILE"
gate one sidA "" "" planned
ck gate-planned-single-switches "0|1|absent||0" "$(cat "$T/g-one.rc")|$(switched)|$(has_board)|$(cat "$T/g-one.err")|$(hnp | grep -vc '^helper planned')" "alone: planned says switch 2, one cswap switch, the board is gone, nothing on stderr, every question was a planned one"

gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidB 300000
gate_bg pm sidA "" "" planned
settle 1 'bd | grep -q "^session sidA compacted "'
ck gate-planned-marks-compacted "1|0|running" "$(bd | grep -c '^session sidA compacted ')|$(switched)|$(wait_rc pm 0)" "sidB has to compact: the board has sidA as compacted, nothing is switched, the gate is still running"
icx '__round_mark sidB compacted 1'
ck gate-planned-waits-then-switches "0|1|absent" "$(wait_rc pm 8)|$(switched)|$(has_board)" "sidB compacted: the planned gate switches once and ends the round"

gfresh; echo stay > "$PLANNED_FILE"
gate st sidA "" "" planned
ck gate-planned-stay-no-board "1|0|absent|1" "$(cat "$T/g-st.rc")|$(switched)|$(has_board)|$(hnp | grep -c '^helper planned')" "planned says stay: no switch, return 1, no round was started"
for ans in error:boom '' ok unmanaged 'wait 10 10' 'switch' 'switch x'; do
  gfresh; printf '%s\n' "$ans" > "$PLANNED_FILE"
  GATE_TIMEOUT=15 gate pa sidA "" "" planned
  ck "gate-planned-answer-[$ans]" "1|0|absent|" "$(cat "$T/g-pa.rc")|$(switched)|$(has_board)|$(cat "$T/g-pa.err")" "planned answers [$ans]: no switch, return 1, no round, nothing on stderr"
done

gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidB 300000
gate_bg gone sidA "" "" planned
settle 1.5 '[ -e "$BOARD" ]'
# another process switches and ends the round, and the helper no longer wants a switch
cswap switch 2 > /dev/null; board_clear; echo stay > "$PLANNED_FILE"
ck gate-planned-board-gone-reasks "1|1" "$(wait_rc gone 8)|$(switched)" "the board is gone while the gate waits: it asks planned again, hears stay and does not switch (one cswap switch in all)"

gfresh; echo 'switch 2' > "$PLANNED_FILE"; sim sidB 300000
export ABORT_FILE="$T/abort"; rm -f "$ABORT_FILE"
export GATE_PRE='__ab() { [ ! -e "$ABORT_FILE" ]; }'
gate_bg ab sidA "" __ab planned
settle 1.5 'grep -q "^session sidA compacted " "$BOARD" 2>/dev/null'
: > "$ABORT_FILE"
ck gate-planned-abort "4|0|absent" "$(wait_rc ab 8)|$(switched)|$(has_board)" "abort_fn says stop while waiting, nobody else is on the board: return 4, no switch, the board is gone (nothing is left of the round)"
# the same with another session on the board: the round stays, without sidA's line
gfresh; echo 'switch 2' > "$PLANNED_FILE"; board "started $NOW" "gen ab2" "session sidD compacting $(date +%s)"
rm -f "$ABORT_FILE"
gate_bg ab2 sidA "" __ab planned
settle 1.5 'grep -q "^session sidA compacted " "$BOARD" 2>/dev/null'
: > "$ABORT_FILE"
ck gate-planned-abort-others-stay "4|0|present|0|1" "$(wait_rc ab2 8)|$(switched)|$(has_board)|$(grep -c '^session sidA ' "$BOARD")|$(grep -c '^session sidD ' "$BOARD")" "abort_fn says stop while sidD is compacting: return 4, no switch, the board stays with sidD's line and without sidA's (it is working again)"
# the abort comes right before the switch, with the claim held: the claim is given back, the round with no one on it goes
gfresh; echo 'switch 2' > "$PLANNED_FILE"
export ABORT_FILE="$T/abort2"; rm -f "$ABORT_FILE"
export GATE_PRE='__ab() { [ ! -e "$ABORT_FILE" ]; }'
# (the user types while the gate asks planned the second time, the question it asks once it holds the claim)
export PLANNED_HOOK='n=$(cat "$HCOUNT.pq" 2>/dev/null || echo 0); echo $((n + 1)) > "$HCOUNT.pq"; [ "$n" != 1 ] || : > "$ABORT_FILE"'
gate abc sidA "" __ab planned
ck gate-planned-abort-before-switch "4|0|absent" "$(cat "$T/g-abc.rc")|$(switched)|$(has_board)" "abort_fn says stop when the claim is held, right before the switch: return 4, no switch, no claim and no board left"
unset GATE_PRE ABORT_FILE PLANNED_HOOK

# a failed planned switch goes on the board and the next candidate is tried, once
gfresh; echo fail2 > "$HMODE_FILE"; export STUB_SWITCH_RC_2=1 FAILSW=2
printf 'switch 2\n' > "$PLANNED_FILE"
PLANNED_HOOK='case "$*" in *--exclude*2*) echo "switch 3" > "$PLANNED_FILE" ;; esac'
export PLANNED_HOOK
gate fl sidA "" "" planned
ck gate-planned-failed-next "0|cswap switch 2 cswap switch 3|absent|" "$(cat "$T/g-fl.rc")|$(grep '^cswap switch' "$FAKE_LOG" | paste -sd' ')|$(has_board)|$(cat "$T/g-fl.err")" "cswap switch 2 fails: it goes on the failed list, the next planned question excludes it and names 3, which is switched to; nothing at all on stderr"
unset PLANNED_HOOK

# the gate in planned mode with a failed list of its own named again by the helper: no switch, no message
gfresh; echo 'switch 2' > "$PLANNED_FILE"
timeout 15 bash -c '. "$1"; __HELPER_PATH="$2"; F=2; __gate "" "" F planned; echo "$?"' _ "$T/smart-compact-common.sh" "$T/hwap-helper.sh" > "$T/g-ex.rc" 2> "$T/g-ex.err"
ck gate-planned-named-again "1|0||absent" "$(cat "$T/g-ex.rc")|$(switched)|$(cat "$T/g-ex.err")|$(has_board)" "the helper names an account that is on the caller's failed list: return 1, no switch, nothing on stderr"

# A `switch` answer belongs to the round the gate looked at before it got the answer. When that round
# ends meanwhile (another session switched and deleted the board), the answer is stale: the gate asks
# again instead of making a new board from it, which would wait for every session that needs a compact
# (#82). In the rows below another session's switch is OTHER_SWITCHES: it writes `cswap switch 2` to
# FAKE_LOG, deletes the board and touches $INJ, so a row can tell the injection really ran (a refactor
# that moves the call it is tied to fails the row instead of letting it pass without the race).
export INJ="$T/injected" ROUND_LIB="$T/smart-compact-common.sh"
OTHER_SWITCHES='rm -f "$SC_TMP_BASE/smart-compact-round"; echo "cswap switch 2" >> "$FAKE_LOG"; : > "$INJ"'
# wrap_nth <function> <n> <snippet>: a GATE_PRE that runs the snippet right before the gate's nth call of
# that library function (the call itself still runs)
wrap_nth() {
  printf 'eval "$(declare -f %s | sed "1s/^%s/__wrapped_fn/")"; __wrap_n=0\n%s() { __wrap_n=$((__wrap_n + 1)); [ "$__wrap_n" != %s ] || { %s; }; __wrapped_fn "$@"; }' \
    "$1" "$1" "$1" "$2" "$3"
}
injected() { [ -e "$INJ" ] && echo ran || echo not-run; }
# The waiting gate's kept answer: the board goes between the lap's read and its __round_start (#82's race)
gfresh; rm -f "$INJ"; echo 'switch 2' > "$PLANNED_FILE"; sim sidB 300000
board "started $NOW" "gen st1" "session sidB compacting $(date +%s)"
export PLANNED_HOOK='grep -q "^cswap switch" "$FAKE_LOG" && echo stay > "$PLANNED_FILE"'
GATE_PRE="$(wrap_nth __round_start 2 "$OTHER_SWITCHES")"; export GATE_PRE
GATE_TIMEOUT=8 gate stc sidA "" "" planned
ck gate-planned-kept-answer-round-gone "ran|1|absent|1|2" "$(injected)|$(cat "$T/g-stc.rc" 2>/dev/null)|$(has_board)|$(switched)|$(grep -c '^helper planned' "$FAKE_LOG")" "the board the kept switch 2 belongs to is gone at the next lap: no new board, planned is asked again, says stay, return 1 (the only cswap switch is the other session's)"
unset GATE_PRE PLANNED_HOOK
# the default gate: the board goes while the helper answers its question
gfresh; rm -f "$INJ"; echo sw2 > "$HMODE_FILE"; sim sidB 300000
board "started $NOW" "gen st2" "session sidB compacting $(date +%s)"
# (the stub runs ASK_HOOK on a session's second question: this count makes the first one that)
echo 1 > "$HCOUNT.sidA"
export ASK_HOOK="$OTHER_SWITCHES"
GATE_TIMEOUT=8 gate std sidA
ck gate-answer-round-gone "ran|0|absent|1" "$(injected)|$(cat "$T/g-std.rc" 2>/dev/null)|$(has_board)|$(switched)" "the board is deleted while the helper answers switch 2: no new board, the helper is asked again, says ok (2 is active), return 0"
unset ASK_HOOK
# The board goes right after the gate joined it, before it marks its own session: the gate asks again.
# It must not keep the answer for "no board", which the next lap would read as the board it waited on.
for m in planned default; do
  gfresh; rm -f "$INJ"; sim sidB 300000
  board "started $NOW" "gen st3" "session sidB compacting $(date +%s)"
  if [ "$m" = planned ]; then
    echo 'switch 2' > "$PLANNED_FILE"; fn=__round_mark
    export PLANNED_HOOK='grep -q "^cswap switch" "$FAKE_LOG" && echo stay > "$PLANNED_FILE"'
  else
    echo sw2 > "$HMODE_FILE"; fn=__round_skip
  fi
  GATE_PRE="$(wrap_nth "$fn" 1 "$OTHER_SWITCHES")"; export GATE_PRE
  GATE_TIMEOUT=8 gate "stm-$m" sidA "" "" "$([ "$m" = planned ] && echo planned)"
  want=0; [ "$m" = planned ] && want=1
  ck "gate-$m-round-gone-before-mark" "ran|$want|absent|1" "$(injected)|$(cat "$T/g-stm-$m.rc" 2>/dev/null)|$(has_board)|$(switched)" "$m gate: the board is deleted between its __round_start and the mark of its session: no new board on the next lap, the helper is asked again (planned: stay, return 1; default: ok, return 0)"
  unset GATE_PRE PLANNED_HOOK
done
# No board when the lap looked, and a whole round of another session (made, switched, deleted, through
# the library itself) while the helper answers: no board at either end, yet the answer is stale. The
# gate asks again instead of making a board from it.
gfresh; rm -f "$INJ"; echo 'switch 2' > "$PLANNED_FILE"; sim sidB 300000
export PLANNED_HOOK='if [ ! -e "$INJ" ]; then bash -c ". \"\$1\"; __round_start 1 && __round_clear" _ "$ROUND_LIB"; echo "cswap switch 2" >> "$FAKE_LOG"; : > "$INJ"; else echo stay > "$PLANNED_FILE"; fi'
GATE_TIMEOUT=8 gate aba sidA "" "" planned
ck gate-planned-whole-round-meanwhile "ran|1|absent|1|2" "$(injected)|$(cat "$T/g-aba.rc" 2>/dev/null)|$(has_board)|$(switched)|$(grep -c '^helper planned' "$FAKE_LOG")" "no board, and another session's round starts, switches and ends while planned answers switch 2: no new board, planned is asked again, says stay, return 1"
unset PLANNED_HOOK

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
nudge() { SMART_COMPACT_SELF=sidA icx "__round_nudge $1" 2>"$T/err"; NRC=$?; }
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

ck nudge-text "這次 compact 是因為這台機器要切換帳號，趁這個 session 的 cache 還熱先壓縮，不是使用者要求的。摘要請保留目前做到哪裡、完成了什麼，以及每一個還在等使用者回答的問題。compact 之後不要開始新的工作，等使用者的下一個指令。" "$NTXT" "the text __round_nudge types is the one the ticket gives"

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
set -m; { mnudge "$NOW"; : > "$T/gate-returned"; sleep 30; } & G=$!; set +m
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
mnudge "$NOW"; until_ok 10 "[ -e '$T/held' ]"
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
mnudge "$NOW"; until_ok 10 "[ -e '$T/held' ]"
mnudge "$((NOW + 121))"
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
# tmux's copy mode in sidB's pane: left with one -X cancel, then the nudge goes in as into any empty box
mdraft; : > "$CC/copy-mode"; cc_draw
mnudge "$NOW"
ck nudge-copy-mode "-X cancel|/compact|<CR>|session sidB sent $NOW" "$(k5 | tr '\n' '|')$(bsb)" "sidB's pane is in copy mode: one -X cancel, then /compact and its CR; sent"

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
wait "$n1"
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
# standby -> stopped after the nudge picked sidB (sidB's real resume, at sidB's box check: budget 2 from
# a `current` line and a history entry, a context of 300000, pane %5): the nudge's /compact goes out, and
# sidB's PreCompact takes its stopped over (standby), so the idle_prompt that would follow the block
# types nothing
nfresh; board "started $NOW"
R5B=$((NOW + 9000)) R7B=$((NOW + 90000))
export STUB_CURRENT_LINE="usage KEY1 50 $R5B 20 $R7B 97 99 120 3"
printf '1\tL\t1\tKEY1\t10\t%s\t10\t%s\t0\t20\t-\t1\t10\t%s\t1\t10\t%s\n' $R5B $R7B $R5B $R7B > "$SC_TMP_BASE/-x/smart-compact-history"
once_inject "$RESUME_B"
FAKE_ON_CAPTURE="$T/inject" nudge "$NOW"
unset STUB_CURRENT_LINE
ck race-resume-standby-during-nudge "1|stopped|KEY1|$(bash -c '. "$1"; printf %s "$SMART_COMPACT_RESUME_REPLY_STOPPED"' _ "$T/hooks/smart-compact-planned.sh")" "$(bcompacts)|$(bfield phase)|$(bfield armed_key)|$(jq -r .reason "$T/o-resume" 2>&1)" "sidB's resume turns its standby into stopped after the nudge picked it: the nudge's /compact is sent"
bsend PreCompact --arg trigger manual
bsend Notification --arg notification_type idle_prompt
ck race-resume-standby-during-nudge-idle "1|standby" "$(bcompacts)|$(bfield phase)" "sidB's PreCompact takes the stopped over and its idle_prompt sends nothing: one /compact in all"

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
