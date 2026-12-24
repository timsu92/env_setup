#!/usr/bin/env bash
# Tests for the round board in common-helpers.sh: the file and its lock (__round_file,
# __round_lock, __round_read, __round_write), starting a round and marking a session's
# progress (__round_start, __round_mark, __round_clear), and which sessions the round still
# waits for (__round_waiting), and the /compact a waiting gate types into idle sessions with a hot
# cache (__round_nudge). Live sessions are `sleep 300` processes started here, written
# up the way tests/smart-compact-sessions.sh does (its helpers are repeated here on purpose, so
# neither file depends on the other). Usage: smart-compact-round.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/round-base.sh"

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

source "$TESTS_DIR/lib/round-gate.sh"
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

# the answer turns from switch to a wait for an account: the gate no longer waits for the round, so its list goes
gfresh; echo sw2 > "$HMODE_FILE"; sim sidB 300000
SMART_COMPACT_ROUND_ASK_SEC=1 gate_bg wa sidA
until_ok 30 '[ -e "$LISTA" ]'
echo waitl > "$HMODE_FILE"
until_ok 15 '[ ! -e "$LISTA" ]'
ck list-removed-on-account-wait "absent|running|0" "$([ -e "$LISTA" ] && echo present || echo absent)|$(wait_rc wa 0)|$(switched)" "the helper now answers a wait: the gate sleeps for the account, and the list file is gone so the statusline shows the wait, not the round"
gate_kill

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
round_hook_setup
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

# Both files must detect helper calls made under the board lock; the PASS row is in the second file.
[ ! -s "$VIOL" ] || bad helper-not-under-lock "helper called under the board lock" "$(cat "$VIOL")"
exit "$fail"
