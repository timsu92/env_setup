#!/usr/bin/env bash
# Tests for the roll call in common-helpers.sh: __sessions_scan (which sessions are alive
# and interactive), __session_alive, __session_transcript and __session_need. Live sessions
# are `sleep 300` processes started here, with session records written from their
# /proc/<pid>/stat. Usage: smart-compact-sessions.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
# KILLS: every sleep a row starts, killed on exit
KILLS=()
trap 'kill "${KILLS[@]}" 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
cp "$SRC/common-helpers.sh" "$T/common-helpers.sh"
ic() { bash -c 'set -u; . "$1"; shift; "$@"' _ "$T/common-helpers.sh" "$@"; }

export SMART_COMPACT_SESSIONS_DIR="$T/sessions" SMART_COMPACT_PROJECTS_DIR="$T/projects"
SD="$SMART_COMPACT_SESSIONS_DIR"
TAB=$'\t'

# live: starts a sleep, sets LP (its pid) and LS (field 22 of its /proc stat, worked out here
# on its own so a mistake in the library's own reading does not hide itself)
pstart() { local s; s="$(cat "/proc/$1/stat")"; s="${s##*) }"; set -- $s; echo "${20}"; }
live() {
  sleep 300 & LP=$!
  KILLS+=("$LP")
  LS="$(pstart "$LP")"
}
# rec <pid> <procStart> <entrypoint> <status> <sessionId> [extra json members, with a leading comma]
# writes $SD/<pid>.json
rec() {
  printf '{"pid":%s,"sessionId":"%s","cwd":"/home/u/proj","procStart":"%s","entrypoint":"%s","name":"fix bug","nameSource":"user","status":"%s"%s}\n' \
    "$1" "$5" "$2" "$3" "$4" "${6:-}" > "$SD/$1.json"
}
fresh() { rm -rf "$SD"; mkdir -p "$SD"; }
# scan: SCAN_OUT, SCAN_RC; stderr in $T/err
scan() { SCAN_OUT="$(ic __sessions_scan 2>"$T/err")"; SCAN_RC=$?; }
want_line() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s' "$1" "$2" "$3" "$4" "$5" "$6" "$7"; }
ck() { if [ "$2" = "$3" ]; then pass "$1" "$4"; else bad "$1" "$4" "want '$2', got '$3'"; fi; }

# ---- the roll call ----
fresh; live
rec "$LP" "$LS" cli busy sidA
scan
ck scan-alive-cli "$(want_line "$LP" sidA busy - "fix bug" user /home/u/proj)|0" "$SCAN_OUT|$SCAN_RC" "a live cli session: one line, seven fields in order"
[ ! -s "$T/err" ] && pass scan-quiet "nothing on stderr" || bad scan-quiet "stderr empty" "$(cat "$T/err")"

fresh
sleep 0.2 & DP=$!; wait "$DP"   # (not killed at once: a kill that lands before the exec runs this shell's EXIT trap in the child)
rec "$DP" 12345 cli busy sidDead
scan
ck scan-dead-pid "|0" "$SCAN_OUT|$SCAN_RC" "a pid that is gone is not listed (the record file alone is no proof)"

fresh; live
rec "$LP" "$((LS + 1))" cli busy sidReuse
scan
ck scan-pid-reused "|0" "$SCAN_OUT|$SCAN_RC" "the pid is alive but procStart differs (another program has the pid) -> not listed"

fresh; live; P1=$LP; live; P2=$LP
rec "$P1" "$(pstart "$P1")" sdk-cli busy sidSdk1
rec "$P2" "$LS" sdk-ts busy sidSdk2
scan
ck scan-sdk-excluded "|0" "$SCAN_OUT|$SCAN_RC" "sdk-cli and sdk-ts are not listed"

fresh; live; P1=$LP; live; P2=$LP; live; P3=$LP
rec "$P1" "$(pstart "$P1")" cli busy sidNum
# the same live session, under names that are not <number>.json
rec "$P2" "$(pstart "$P2")" cli busy sidKey; mv "$SD/$P2.json" "$SD/123.abc.key"
rec "$P3" "$LS" cli busy sidNotes; mv "$SD/$P3.json" "$SD/notes.json"
printf '%s\n' "$(cat "$SD/notes.json")" > "$SD/12x.json"
printf '%s\n' "$(cat "$SD/notes.json")" > "$SD/$P3.abc.json"
scan
ck scan-filename-filter "$(want_line "$P1" sidNum busy - "fix bug" user /home/u/proj)|0" "$SCAN_OUT|$SCAN_RC" "only <number>.json is read (not 123.abc.key, notes.json, 12x.json, <n>.abc.json)"

fresh; live; P1=$LP; live; P2=$LP
printf '{"pid":' > "$SD/1.json"
rec "$P2" "$LS" cli idle sidOk
scan
ck scan-bad-json-skipped "$(want_line "$P2" sidOk idle - "fix bug" user /home/u/proj)|0" "$SCAN_OUT|$SCAN_RC" "half a JSON file is skipped, the other session is still listed, rc 0"
printf '[1,2]' > "$SD/2.json"; printf '' > "$SD/3.json"
scan
ck scan-non-object-skipped "$(want_line "$P2" sidOk idle - "fix bug" user /home/u/proj)|0" "$SCAN_OUT|$SCAN_RC" "an array and an empty file are skipped too"

# retry once: a jq that fails on its first call and works after that
fresh; live
rec "$LP" "$LS" cli busy sidRetry
FJ="$T/fakejq"; mkdir -p "$FJ"; real_jq="$(command -v jq)"
cat > "$FJ/jq" <<FAKE
#!/bin/sh
n=\$(cat "$FJ/count" 2>/dev/null || echo 0); echo \$((n + 1)) > "$FJ/count"
[ "\$n" = 0 ] && { echo 'parse error: Unfinished JSON term' >&2; exit 2; }
exec "$real_jq" "\$@"
FAKE
chmod +x "$FJ/jq"; rm -f "$FJ/count"
SCAN_OUT="$(PATH="$FJ:$PATH" ic __sessions_scan 2>/dev/null)"; SCAN_RC=$?
ck scan-retry-once "$(want_line "$LP" sidRetry busy - "fix bug" user /home/u/proj)|0|2" "$SCAN_OUT|$SCAN_RC|$(cat "$FJ/count")" "the first read fails, the second works -> listed (jq called twice)"
# a file that never parses is read twice, not forever
fresh; printf '{"pid":' > "$SD/1.json"; rm -f "$FJ/count"
printf '#!/bin/sh\nn=$(cat "%s/count" 2>/dev/null || echo 0); echo $((n + 1)) > "%s/count"; exit 2\n' "$FJ" "$FJ" > "$FJ/jq"
SCAN_OUT="$(PATH="$FJ:$PATH" ic __sessions_scan 2>/dev/null)"; SCAN_RC=$?
ck scan-retry-twice-only "|0|2" "$SCAN_OUT|$SCAN_RC|$(cat "$FJ/count")" "a file that still fails is read twice in all, then skipped"

# unreadable or missing directory
SCAN_OUT="$(SMART_COMPACT_SESSIONS_DIR="$T/nowhere" ic __sessions_scan 2>"$T/err")"; SCAN_RC=$?
ck scan-unreadable-dir "|0|" "$SCAN_OUT|$SCAN_RC|$(cat "$T/err")" "a directory that is not there -> nothing printed, rc 0, no error"
fresh; : > "$SD/file"
SCAN_OUT="$(SMART_COMPACT_SESSIONS_DIR="$SD/file" ic __sessions_scan 2>"$T/err")"; SCAN_RC=$?
ck scan-dir-is-a-file "|0|" "$SCAN_OUT|$SCAN_RC|$(cat "$T/err")" "the path is a file -> nothing printed, rc 0"
if [ "$(id -u)" != 0 ]; then
  fresh; live; rec "$LP" "$LS" cli busy sidMode; chmod 000 "$SD"
  scan
  chmod 700 "$SD"
  ck scan-mode000-dir "|0|" "$SCAN_OUT|$SCAN_RC|$(cat "$T/err")" "a directory with mode 000 -> nothing printed, rc 0, no error"
else
  echo "SKIP [scan-mode000-dir] running as root"
fi

# empty fields: no waitingFor, a name with a tab
fresh; live
printf '{"pid":%s,"sessionId":"sidE","cwd":"/home/u/p","procStart":"%s","entrypoint":"cli","name":"a\\tb","nameSource":"user","status":"busy"}\n' "$LP" "$LS" > "$SD/$LP.json"
scan
ck scan-empty-fields "$(want_line "$LP" sidE busy - "a b" user /home/u/p)|0" "$SCAN_OUT|$SCAN_RC" "no waitingFor -> '-', the tab in the name becomes a space"
IFS=$'\t' read -r f1 f2 f3 f4 f5 f6 f7 extra <<< "$SCAN_OUT"
ck scan-empty-fields-read "$f4|$f5|$f6|$f7|${extra:-}" "-|a b|user|/home/u/p|" "read with IFS=tab gives the seven fields, none shifted"
fresh; live
printf '{"pid":%s,"sessionId":"sidW","cwd":"/home/u/p","procStart":"%s","entrypoint":"cli","name":"","nameSource":"derived","status":"waiting","waitingFor":"approve Bash\\nnow"}\n' "$LP" "$LS" > "$SD/$LP.json"
scan
ck scan-waiting-for "$(want_line "$LP" sidW waiting "approve Bash now" - derived /home/u/p)|0" "$SCAN_OUT|$SCAN_RC" "waitingFor kept (newline -> space), an empty name -> '-'"

# no jq: python3 gives the same
NOJQ="$T/nojq"; mkdir -p "$NOJQ"
for b in bash python3 sleep cat dirname; do ln -sf "$(command -v "$b")" "$NOJQ/$b"; done
for b in tmux screen cswap; do ln -sf "$TESTS_DIR/fakes/$b" "$NOJQ/$b"; done
iso_guard "$NOJQ" "$NOJQ"
if PATH="$NOJQ" command -v jq >/dev/null 2>&1; then bad scan-nojq-setup "jq still reachable" ""; fi
ic_nojq() { PATH="$NOJQ" "$NOJQ/bash" -c 'set -u; . "$1"; shift; "$@"' _ "$T/common-helpers.sh" "$@"; }
parity() { # <label> <what>: the scan with and without jq must agree, and must not be empty when $3 says so
  local a b
  a="$(ic __sessions_scan 2>/dev/null)"; b="$(ic_nojq __sessions_scan 2>/dev/null)"
  if [ "$a" = "$b" ] && { [ "$3" = empty ] || [ -n "$a" ]; }; then pass "$1" "$2"; else bad "$1" "$2" "jq '$a' vs python '$b'"; fi
}
fresh; live
rec "$LP" "$LS" cli busy sidA
parity scan-nojq-alive-cli "no jq: a live cli session is listed the same" full
fresh; live; P1=$LP; live; P2=$LP
rec "$P1" "$(pstart "$P1")" sdk-cli busy sidS; rec "$P2" "$(pstart "$P2")" sdk-ts busy sidT
parity scan-nojq-sdk "no jq: SDK sessions are left out the same" empty
fresh; live; P1=$LP; live; P2=$LP
rec "$P1" "$(pstart "$P1")" cli busy sidNum; rec "$P2" "$(pstart "$P2")" cli busy sidKey; mv "$SD/$P2.json" "$SD/123.abc.key"
parity scan-nojq-filename "no jq: only <number>.json is read" full
fresh; live; P1=$LP; live; P2=$LP
printf '{"pid":' > "$SD/1.json"; printf '[1]' > "$SD/2.json"; rec "$P2" "$LS" cli idle sidOk
parity scan-nojq-bad-json "no jq: a broken file is skipped, the others are listed" full
fresh; live
printf '{"pid":%s,"sessionId":"sidE","cwd":"/home/u/p","procStart":"%s","entrypoint":"cli","name":"a\\tb\\n中文","nameSource":"user","status":"busy"}\n' "$LP" "$LS" > "$SD/$LP.json"
parity scan-nojq-empty-fields "no jq: empty fields, tab in the name, CJK" full
fresh; live; rec "$LP" "$LS" cli busy sidA
a="$(ic_nojq __sessions_scan 2>/dev/null)"
ck scan-nojq-alive-value "$(want_line "$LP" sidA busy - "fix bug" user /home/u/proj)" "$a" "the python path itself gives the full line (not only the same as jq)"
# neither jq nor python: nothing, rc 0
NOPY="$T/nopy"; mkdir -p "$NOPY"
for b in bash sleep cat dirname; do ln -sf "$(command -v "$b")" "$NOPY/$b"; done
for b in tmux screen cswap; do ln -sf "$TESTS_DIR/fakes/$b" "$NOPY/$b"; done
iso_guard "$NOPY" "$NOPY"
SCAN_OUT="$(PATH="$NOPY" "$NOPY/bash" -c 'set -u; . "$1"; __sessions_scan' _ "$T/common-helpers.sh" 2>"$T/err")"; SCAN_RC=$?
ck scan-no-parser "|0|" "$SCAN_OUT|$SCAN_RC|$(cat "$T/err")" "neither jq nor python: nothing printed, rc 0, no error"

# ---- __session_alive ----
fresh; live
ic __session_alive "$LP" "$LS"; rc=$?
ck alive-match "0" "$rc" "alive pid with the right procStart -> 0"
ic __session_alive "$LP" "$((LS + 1))"; rc=$?
[ "$rc" != 0 ] && pass alive-mismatch "procStart differs -> not 0" || bad alive-mismatch "non-zero" "rc=$rc"
ic __session_alive "$LP" ""; rc=$?
[ "$rc" != 0 ] && pass alive-empty-procstart "empty procStart -> not 0" || bad alive-empty-procstart "non-zero" "rc=$rc"
ic __session_alive "" "$LS"; rc=$?
[ "$rc" != 0 ] && pass alive-empty-pid "empty pid -> not 0" || bad alive-empty-pid "non-zero" "rc=$rc"
ic __session_alive "../$LP" "$LS"; rc=$?
[ "$rc" != 0 ] && pass alive-bad-pid "a pid with a path in it -> not 0" || bad alive-bad-pid "non-zero" "rc=$rc"

# ---- __session_transcript ----
rm -rf "$T/projects"; mkdir -p "$T/projects/-a" "$T/projects/-b"
: > "$T/projects/-b/sidT.jsonl"
ck transcript-found "$T/projects/-b/sidT.jsonl" "$(ic __session_transcript sidT)" "found in the second project directory"
ck transcript-missing "" "$(ic __session_transcript nope)" "no such session -> empty"
ck transcript-empty-id "" "$(ic __session_transcript '')" "empty id -> empty"
: > "$T/projects/-a/sidT.jsonl"
ck transcript-first "$T/projects/-a/sidT.jsonl" "$(ic __session_transcript sidT)" "in two directories -> the first"
ck transcript-slash-id "" "$(ic __session_transcript '../projects/-a/sidT')" "an id with a slash is no id -> empty"

# ---- __session_need <status> <context> <hot_until> <mux> <now> ----
need() { ic __session_need "$@"; }
NOW=1000000
ck need-busy-big "yes" "$(need busy 250000 0 'tmux /s %1' $NOW)" "busy, big context, has a mux -> yes (busy does not need a hot cache)"
ck need-waiting "yes" "$(need waiting 250000 0 'tmux /s %1' $NOW)" "waiting -> yes, a session stuck at a dialog still has to wait"
ck need-idle-hot "yes" "$(need idle 250000 $((NOW + 60)) 'tmux /s %1' $NOW)" "idle with a hot cache -> yes"
ck need-idle-cold "no cache cold" "$(need idle 250000 $((NOW - 1)) 'tmux /s %1' $NOW)" "idle, cache cold -> no cache cold"
ck need-idle-hot-edge "no cache cold" "$(need idle 250000 $NOW 'tmux /s %1' $NOW)" "hot_until equal to now is cold (not greater than now)"
ck need-shell-cold "no cache cold" "$(need shell 250000 0 'tmux /s %1' $NOW)" "shell, cache cold -> no cache cold"
ck need-shell-hot "yes" "$(need shell 250000 $((NOW + 60)) 'tmux /s %1' $NOW)" "shell with a hot cache -> yes"
ck need-no-mux "no no tmux/screen" "$(need busy 250000 0 '' $NOW)" "no send target -> no no tmux/screen"
ck need-small-context "no context 150000 < 200000" "$(need busy 150000 0 'tmux /s %1' $NOW)" "context 150000 -> no context 150000 < 200000"
ck need-context-edge "yes" "$(need busy 200000 0 'tmux /s %1' $NOW)" "context equal to the threshold counts"
ck need-context-unknown "yes" "$(need busy '' 0 'tmux /s %1' $NOW)" "an empty (unknown) context is not 0, it counts as reached"
ck need-status-starting "no status starting" "$(need starting 250000 0 'tmux /s %1' $NOW)" "status starting -> no status starting"
ck need-status-empty "no status " "$(need '' 250000 0 'tmux /s %1' $NOW)" "an empty status -> no status "
ck need-order-mux-first "no no tmux/screen" "$(need busy 100 0 '' $NOW)" "no mux and a small context -> the mux reason comes first"
ck need-order-status-first "no status starting" "$(need starting 100 0 '' $NOW)" "a bad status and no mux -> the status reason comes first"
ck need-order-context-before-cache "no context 100 < 200000" "$(need idle 100 0 'tmux /s %1' $NOW)" "small context and cold cache -> the context reason comes first"
ck need-now-garbage "yes" "$(ic __session_need idle 250000 100 'tmux /s %1' abc 2>&1)" "a now that is no number counts as 0: no error on stderr, and a hot_until of 100 is after it -> yes"
ck need-hot-garbage "no cache cold" "$(need idle 250000 abc 'tmux /s %1' $NOW)" "a hot_until that is no number is cold"

exit $fail
