#!/usr/bin/env bash
# Tests for the roll call in common-helpers.sh: __sessions_scan (which sessions are alive
# and interactive), __session_alive, __session_transcript and __session_need, then the
# `smart-compact status` command built on them. Live sessions are `sleep 300` processes
# started here, with session records written from their /proc/<pid>/stat.
# Usage: smart-compact-sessions.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
# KILLS: every sleep a row starts, killed on exit
KILLS=()
trap 'kill "${KILLS[@]}" 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
cp "$SRC/common-helpers.sh" "$SRC"/smart-compact-*.sh "$T/"
cp "$SRC/hwap-helper.sh" "$T/" && chmod +x "$T/hwap-helper.sh"
ic() { bash -c 'set -u; SMART_COMPACT_HELPERS="$1" . "$2"; shift 2; "$@"' _ "$T/smart-compact-common.sh" "$SRC/smart-compact" "$@"; }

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

# Claude Code 2.1.336 records a kind: when it is there, only interactive is listed
# (no kind at all is the older record, listed as above)
kind_recs() {
  fresh; live; K1=$LP; live; K2=$LP; live; K3=$LP; live; K4=$LP
  rec "$K1" "$(pstart "$K1")" cli busy sidKi ',"kind":"interactive"'
  rec "$K2" "$(pstart "$K2")" cli busy sidKb ',"kind":"bg"'
  rec "$K3" "$(pstart "$K3")" cli busy sidKd ',"kind":"daemon"'
  rec "$K4" "$(pstart "$K4")" cli busy sidKw ',"kind":"daemon-worker"'
}
kind_recs
scan
ck scan-kind-interactive-only "$(want_line "$K1" sidKi busy - "fix bug" user /home/u/proj)|0" "$SCAN_OUT|$SCAN_RC" "kind interactive is listed, bg, daemon and daemon-worker are not"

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
for b in bash python3 sleep cat dirname date tac tail grep wc head; do ln -sf "$(command -v "$b")" "$NOJQ/$b"; done
for b in tmux cswap; do ln -sf "$TESTS_DIR/fakes/$b" "$NOJQ/$b"; done
iso_guard "$NOJQ" "$NOJQ"
if PATH="$NOJQ" command -v jq >/dev/null 2>&1; then bad scan-nojq-setup "jq still reachable" ""; fi
ic_nojq() { PATH="$NOJQ" "$NOJQ/bash" -c 'set -u; . "$1"; shift; "$@"' _ "$T/smart-compact-common.sh" "$@"; }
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
kind_recs
a="$(ic_nojq __sessions_scan 2>/dev/null)"
ck scan-nojq-kind-interactive-only "$(want_line "$K1" sidKi busy - "fix bug" user /home/u/proj)" "$a" "no jq: kind interactive is listed, bg, daemon and daemon-worker are not"
# neither jq nor python: nothing, rc 0
NOPY="$T/nopy"; mkdir -p "$NOPY"
for b in bash sleep cat dirname; do ln -sf "$(command -v "$b")" "$NOPY/$b"; done
for b in tmux cswap; do ln -sf "$TESTS_DIR/fakes/$b" "$NOPY/$b"; done
iso_guard "$NOPY" "$NOPY"
SCAN_OUT="$(PATH="$NOPY" "$NOPY/bash" -c 'set -u; . "$1"; __sessions_scan' _ "$T/smart-compact-common.sh" 2>"$T/err")"; SCAN_RC=$?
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
ck need-busy-big "yes" "$(need busy 250000 $((NOW + 60)) 'tmux /s %1' $NOW)" "busy, big context, hot cache, has a mux -> yes"
ck need-busy-cold "no cache cold" "$(need busy 250000 $((NOW - 1)) 'tmux /s %1' $NOW)" "busy with a cold cache (a tool running for over an hour) -> no cache cold"
ck need-busy-hot-edge "no cache cold" "$(need busy 250000 $NOW 'tmux /s %1' $NOW)" "busy, hot_until equal to now is cold, as for idle"
ck need-waiting "yes" "$(need waiting 250000 $((NOW + 60)) 'tmux /s %1' $NOW)" "waiting with a hot cache -> yes, a session stuck at a dialog still has to wait"
ck need-waiting-cold "no cache cold" "$(need waiting 250000 0 'tmux /s %1' $NOW)" "waiting with a cold cache -> no cache cold, the dialog is not waited for"
ck need-idle-hot "yes" "$(need idle 250000 $((NOW + 60)) 'tmux /s %1' $NOW)" "idle with a hot cache -> yes"
ck need-idle-cold "no cache cold" "$(need idle 250000 $((NOW - 1)) 'tmux /s %1' $NOW)" "idle, cache cold -> no cache cold"
ck need-idle-hot-edge "no cache cold" "$(need idle 250000 $NOW 'tmux /s %1' $NOW)" "hot_until equal to now is cold (not greater than now)"
ck need-shell-cold "no cache cold" "$(need shell 250000 0 'tmux /s %1' $NOW)" "shell, cache cold -> no cache cold"
ck need-shell-hot "yes" "$(need shell 250000 $((NOW + 60)) 'tmux /s %1' $NOW)" "shell with a hot cache -> yes"
ck need-no-mux "no no tmux" "$(need busy 250000 0 '' $NOW)" "no send target -> no no tmux"
ck need-small-context "no context 150000 < 200000" "$(need busy 150000 0 'tmux /s %1' $NOW)" "context 150000 -> no context 150000 < 200000"
ck need-context-edge "yes" "$(need busy 200000 $((NOW + 60)) 'tmux /s %1' $NOW)" "context equal to the threshold counts"
ck need-context-unknown "yes" "$(need busy '' $((NOW + 60)) 'tmux /s %1' $NOW)" "an empty (unknown) context is not 0, it counts as reached"
ck need-status-starting "no status starting" "$(need starting 250000 0 'tmux /s %1' $NOW)" "status starting -> no status starting"
ck need-status-empty "no status " "$(need '' 250000 0 'tmux /s %1' $NOW)" "an empty status -> no status "
ck need-order-mux-first "no no tmux" "$(need busy 100 0 '' $NOW)" "no mux and a small context -> the mux reason comes first"
ck need-order-status-first "no status starting" "$(need starting 100 0 '' $NOW)" "a bad status and no mux -> the status reason comes first"
ck need-order-context-before-cache "no context 100 < 200000" "$(need idle 100 0 'tmux /s %1' $NOW)" "small context and cold cache -> the context reason comes first"
ck need-now-garbage "yes" "$(ic __session_need idle 250000 100 'tmux /s %1' abc 2>&1)" "a now that is no number counts as 0: no error on stderr, and a hot_until of 100 is after it -> yes"
ck need-hot-garbage "no cache cold" "$(need idle 250000 abc 'tmux /s %1' $NOW)" "a hot_until that is no number is cold"

# ---- smart-compact status ----
SC="$SRC/smart-compact"
# DESCS: every 說明 a status call printed, for the width check at the end
DESCS="$T/descs"; : > "$DESCS"
sc() {
  SC_OUT="$(SMART_COMPACT_HELPERS="${SC_HELPERS:-$T/smart-compact-common.sh}" bash "$SC" "$@" 2>"$T/err")"; SC_RC=$?
  [ "${1:-}" != status ] || printf '%s\n' "$SC_OUT" | awk -F'\t' 'NF == 7 && NR > 1 && $1 != "pid" { print $7 }' >> "$DESCS"
}
HEADER="pid${TAB}專案${TAB}Claude${TAB}context${TAB}cache${TAB}smart compact${TAB}說明"
# the 說明 of each row of the table in docs/smart-compact.md
D_TIMEOUT='compact 超過 15 分鐘沒結束，可能失敗了'
D_BOX='看不懂輸入框，無法送指令'
D_BOX_CONT='看不懂輸入框，「繼續」送不出去'
D_COPY='在 copy mode，等使用者離開或閒置 120 秒才送指令'
D_COPY_AFTER='在 copy mode，等使用者離開或閒置 120 秒才接著做'
D_DRAFT='輸入框的草稿清不掉，無法送 compact'
D_PAUSED='已暫停計畫切換，別的 session 會等它進行下一步'
D_DIALOG='有對話框，其他 session 會等它處理完'
D_STOPPED='agent 停下了，閒置一陣子後 compact'
D_STOPPED_SKIP='agent 停下了，閒置一陣子後送「繼續」'
D_COMPACTING='正在 compact'
D_CONTINUING='已 compact，正在送「繼續」'
D_SKIP='已 skip，用量重置前不會被等'
D_NO_TRANSCRIPT='讀不到對話紀錄，不參與 compact'
D_COLD='cache 已冷，不參與 compact'
D_CONTEXT='context < 200k，不需要 compact'
D_NO_MUX='不在 tmux 裡，無法自動 compact'
D_STATUS='Claude Code 的狀態不明，不參與 compact'
D_EXEMPT='已豁免，這次切帳號前不會等它'
D_SKIPPED='這次切帳號前不會等它'
D_WAITING_ROUND='已 compact，等大家好了一起切帳號'
D_WAITING='已 compact，等可以用的帳號'
D_ARMED='手上的工作做完後會 compact 並切帳號'
D_STANDBY='正常運作'
# srow <pid> <procStart> <status> <sessionId> <cwd> <name> <nameSource> [extra json members, leading comma]
srow() {
  printf '{"pid":%s,"sessionId":"%s","cwd":"%s","procStart":"%s","entrypoint":"cli","name":"%s","nameSource":"%s","status":"%s"%s}\n' \
    "$1" "$4" "$5" "$2" "$6" "$7" "$3" "${8:-}" > "$SD/$1.json"
}
# stamp <seconds ago>: a transcript timestamp
stamp() { date -u -d "$1 seconds ago" +%Y-%m-%dT%H:%M:%S.000Z; }
# transcript <sessionId> <context> <api-request seconds ago>: the last assistant record has
# <context> input tokens, the api-request is the newest main-thread request
transcript() {
  mkdir -p "$T/projects/-x"
  printf '{"type":"api-request","timestamp":"%s","querySource":"repl_main_thread"}\n{"type":"assistant","isSidechain":false,"timestamp":"%s","message":{"usage":{"input_tokens":%s}}}\n' \
    "$(stamp "$3")" "$(stamp "$3")" "$2" > "$T/projects/-x/$1.jsonl"
}
# mux_state <sessionId> <mux>: the state file the hook of that session would have written
mux_state() { mkdir -p "$SC_TMP_BASE/-x/$1"; printf 'mux=%s\n' "$2" > "$SC_TMP_BASE/-x/$1/smart-compact-state"; }
# sstate <sessionId> <key=value>...: that session's state file with a tmux mux and the given keys
sstate() { local sid="$1"; shift; mkdir -p "$SC_TMP_BASE/-x/$sid"; printf '%s\n' "mux=tmux /s %1" "$@" > "$SC_TMP_BASE/-x/$sid/smart-compact-state"; }
# row_of <pid>: the line of status output that starts with the pid
row_of() { printf '%s\n' "$SC_OUT" | awk -F'\t' -v p="$1" '$1 == p'; }
# col_of <pid> <n>: field <n> of that row
col_of() { row_of "$1" | cut -f"$2"; }
want_row() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s' "$@"; }
rm -rf "$T/projects" "$SC_TMP_BASE"; mkdir -p "$SC_TMP_BASE"

fresh; live
srow "$LP" "$LS" busy sidS1 /x/env_setup fix-it user
transcript sidS1 300000 600; mux_state sidS1 "tmux /s %1"
sc status
ck status-header-and-row "$HEADER
$(want_row "$LP" 'env_setup (fix-it)' busy 300000 '熱 50 分' standby "$D_STANDBY")|0|" "$SC_OUT|$SC_RC|$(cat "$T/err")" "header, then pid, project (the user's name), Claude, context, cache, smart compact, 說明, tab separated"

fresh; live
srow "$LP" "$LS" busy sidS2 /x/env_setup "fix it" derived
transcript sidS2 300000 600; mux_state sidS2 "tmux /s %1"
sc status
ck status-derived-name-hidden "$(want_row "$LP" env_setup busy 300000 '熱 50 分' standby "$D_STANDBY")" "$(row_of "$LP")" "nameSource derived -> the project alone"

fresh; live
srow "$LP" "$LS" waiting sidS3 /x/env_setup fix-it user ',"waitingFor":"permission prompt"'
transcript sidS3 300000 600; mux_state sidS3 "tmux /s %1"
sc status
ck status-waiting-for "$(want_row "$LP" 'env_setup (fix-it)' 'waiting:permission prompt' 300000 '熱 50 分' standby "$D_DIALOG")" "$(row_of "$LP")" "waitingFor follows the status as it is; a session at a dialog with a hot cache would be waited for: the dialog row"

fresh; live; P1=$LP; live; P2=$LP; live; P3=$LP
srow "$P1" "$(pstart "$P1")" busy sidR1 /x/a n1 user; transcript sidR1 250000 600
srow "$P2" "$(pstart "$P2")" busy sidR2 /x/b n2 user; transcript sidR2 150000 600; mux_state sidR2 "tmux /s %2"
srow "$P3" "$LS" idle sidR3 /x/c n3 user; transcript sidR3 250000 7200; mux_state sidR3 "tmux /s %3"
sc status
ck status-reason-no-mux "$(want_row "$P1" 'a (n1)' busy 250000 '熱 50 分' standby "$D_NO_MUX")" "$(row_of "$P1")" "no send target -> the no tmux row"
ck status-reason-context "$(want_row "$P2" 'b (n2)' busy 150000 '熱 50 分' standby "$D_CONTEXT")" "$(row_of "$P2")" "a small context -> the context row"
ck status-reason-cache-cold "$(want_row "$P3" 'c (n3)' idle 250000 冷 standby "$D_COLD")" "$(row_of "$P3")" "idle with a cold cache -> the cache row, cache says 冷"

fresh; live
srow "$LP" "$LS" busy sidR6 /x/a n1 user; transcript sidR6 250000 600; mux_state sidR6 "screen 1.pts-0.h 2"
sc status
ck status-reason-stale-screen-mux "$(want_row "$LP" 'a (n1)' busy 250000 '熱 50 分' standby "$D_NO_MUX")" "$(row_of "$LP")" "mux=screen … left in the state -> the no tmux row"
fresh; live; P1=$LP; live; P2=$LP; live; P3=$LP
srow "$P1" "$(pstart "$P1")" busy sidR1 /x/a n1 user; transcript sidR1 250000 600
srow "$P2" "$(pstart "$P2")" busy sidR2 /x/b n2 user; transcript sidR2 150000 600; mux_state sidR2 "tmux /s %2"
srow "$P3" "$LS" idle sidR3 /x/c n3 user; transcript sidR3 250000 7200; mux_state sidR3 "tmux /s %3"

# /btw leaves no transcript record, only a history line: the same idle session with a /btw of its own 10 minutes ago is hot
# (another session's newer /btw does not count). The history path comes from SMART_COMPACT_HISTORY_FILE.
btwl() { printf '{"display":"/btw %s","pastedContents":{},"timestamp":%s000,"project":"/x/c","sessionId":"%s"}\n' "$1" "$(( $(date +%s) - $2 ))" "$3"; }
{ btwl mine 600 sidR3; btwl theirs 60 sidR1; } > "$T/history.jsonl"
SMART_COMPACT_HISTORY_FILE="$T/history.jsonl" sc status
ck status-hot-btw "$(want_row "$P3" 'c (n3)' idle 250000 '熱 50 分' standby "$D_STANDBY")" "$(row_of "$P3")" "idle, transcript 2 h old, its own /btw 10 min ago: 熱 50 分"
rm -f "$T/history.jsonl"
# a busy session or one at a dialog with a cold cache is not waited for either: no yellow for the dialog
fresh; live; P1=$LP; live; P2=$LP
srow "$P1" "$(pstart "$P1")" busy sidR4 /x/a n1 user; transcript sidR4 250000 7200; mux_state sidR4 "tmux /s %1"
srow "$P2" "$LS" waiting sidR5 /x/b n2 user ',"waitingFor":"permission prompt"'; transcript sidR5 250000 7200; mux_state sidR5 "tmux /s %2"
sc status
ck status-busy-cold "$(want_row "$P1" 'a (n1)' busy 250000 冷 standby "$D_COLD")" "$(row_of "$P1")" "busy with a cold cache -> the cache row"
ck status-waiting-cold "$(want_row "$P2" 'b (n2)' 'waiting:permission prompt' 250000 冷 standby "$D_COLD")" "$(row_of "$P2")" "at a dialog with a cold cache: nobody waits for it, so the cache row, not the dialog"

# cache heat by querySource: the assistant record is two hours old, so only the newer
# api-request can keep the cache hot. With an outputStyle set, Claude Code writes
# "repl_main_thread:outputStyle:<name>"; another name that merely starts with
# repl_main_thread is not the main thread.
# transcript_qs <sessionId> <context> <api-request seconds ago> <assistant seconds ago> <querySource>
transcript_qs() {
  mkdir -p "$T/projects/-x"
  printf '{"type":"assistant","isSidechain":false,"timestamp":"%s","message":{"usage":{"input_tokens":%s}}}\n{"type":"api-request","timestamp":"%s","querySource":"%s"}\n' \
    "$(stamp "$4")" "$2" "$(stamp "$3")" "$5" > "$T/projects/-x/$1.jsonl"
}
fresh; live; P1=$LP; live; P2=$LP
srow "$P1" "$(pstart "$P1")" idle sidQ1 /x/a n1 user; transcript_qs sidQ1 250000 600 7200 'repl_main_thread:outputStyle:Explanatory'; mux_state sidQ1 "tmux /s %1"
srow "$P2" "$LS" idle sidQ2 /x/b n2 user; transcript_qs sidQ2 250000 600 7200 'repl_main_thread_x'; mux_state sidQ2 "tmux /s %2"
sc status
ck status-hot-output-style "$(want_row "$P1" 'a (n1)' idle 250000 '熱 50 分' standby "$D_STANDBY")" "$(row_of "$P1")" "querySource repl_main_thread:outputStyle:<name> is the main thread: the cache is hot"
ck status-hot-other-prefix "$(want_row "$P2" 'b (n2)' idle 250000 冷 standby "$D_COLD")" "$(row_of "$P2")" "querySource repl_main_thread_x is not the main thread: the cache is cold"
# the same two transcripts without jq
hot_nj() { ic_nojq __cache_hot_until "$T/projects/-x/$1.jsonl" 2>&1; }
nq1="$(hot_nj sidQ1)"; nq2="$(hot_nj sidQ2)"; nnow="$(date +%s)"
ck status-hot-output-style-nojq "hot|cold" "$([ "$nq1" -gt "$nnow" ] && echo hot || echo cold)|$([ "$nq2" -gt "$nnow" ] && echo hot || echo cold)" "without jq (python 3 reads them): the outputStyle request is hot, repl_main_thread_x is not"

ESC=$'\e'
# color_of <說明>: the SGR color of that row of the table (red 31, yellow 33, blue 34, gray 90, green 32)
color_of() {
  case "$1" in
    "$D_TIMEOUT"|"$D_BOX"|"$D_BOX_CONT"|"$D_DRAFT") echo 31 ;;
    "$D_PAUSED"|"$D_DIALOG"|"$D_COPY"|"$D_COPY_AFTER") echo 33 ;;
    "$D_STOPPED"|"$D_STOPPED_SKIP"|"$D_COMPACTING"|"$D_CONTINUING") echo 34 ;;
    "$D_SKIP"|"$D_NO_TRANSCRIPT"|"$D_COLD"|"$D_CONTEXT"|"$D_NO_MUX"|"$D_STATUS"|"$D_EXEMPT"|"$D_SKIPPED") echo 90 ;;
    "$D_WAITING_ROUND"|"$D_WAITING"|"$D_ARMED"|"$D_STANDBY") echo 32 ;;
    *) echo '?' ;;
  esac
}
# tty_sc [env...]: status on a pty, \r dropped
tty_sc() {
  TTY_OUT="$(env "$@" SHELL=/bin/bash SMART_COMPACT_HELPERS="$T/smart-compact-common.sh" script -qec "bash '$SC' status" /dev/null 2>"$T/err" | tr -d '\r')"
}
# tty_row <pid>: the line of TTY_OUT that starts with that pid (tab or spaces after it, column may align it)
tty_row() { printf '%s\n' "$TTY_OUT" | grep -E "^$1[[:space:]]"; }
# cck <label> <pid> <說明>: the same status on a pty, that row's 說明 wrapped in its color and a reset
cck() {
  local r code
  command -v script >/dev/null 2>&1 || { bad "$1-color" "script (util-linux) to make a pty" "not installed"; return; }
  code="$(color_of "$3")"
  tty_sc
  r="$(tty_row "$2")"
  case "$r" in *"${ESC}[${code}m${3}${ESC}[0m") pass "$1-color" "on a terminal: the 說明 in color $code" ;;
    *) bad "$1-color" "the 說明 in color $code" "$r" ;; esac
}
# no transcript to be found: the context is ? (not 0) and the cache is cold. Without the
# transcript's path the session's state directory is not known either, so the phase is standby
fresh; live
srow "$LP" "$LS" busy sidU1 /x/a n1 user
sc status
ck status-unknown-context "$(want_row "$LP" 'a (n1)' busy '?' 冷 standby "$D_NO_TRANSCRIPT")" "$(row_of "$LP")" "no transcript found: context ?, cache 冷, and the no-transcript row (before the cache row)"
cck status-unknown-context "$LP" "$D_NO_TRANSCRIPT"
# a transcript that cannot be read: the path is known, the context is not; the cache heat cannot be read either
if [ "$(id -u)" != 0 ]; then
  fresh; live; P1=$LP; live; P2=$LP
  srow "$P1" "$(pstart "$P1")" busy sidU2 /x/a n1 user; transcript sidU2 250000 600; mux_state sidU2 "tmux /s %1"; chmod 000 "$T/projects/-x/sidU2.jsonl"
  srow "$P2" "$LS" idle sidU3 /x/b n2 user; transcript sidU3 250000 600; mux_state sidU3 "tmux /s %2"; chmod 000 "$T/projects/-x/sidU3.jsonl"
  sc status
  chmod 600 "$T/projects/-x/sidU2.jsonl" "$T/projects/-x/sidU3.jsonl"
  ck status-unreadable-transcript-busy "$(want_row "$P1" 'a (n1)' busy '?' 冷 standby "$D_COLD")" "$(row_of "$P1")" "unreadable transcript, busy: context ?, the cache counts as cold"
  ck status-unreadable-transcript-idle "$(want_row "$P2" 'b (n2)' idle '?' 冷 standby "$D_COLD")" "$(row_of "$P2")" "unreadable transcript, idle: context ?, the cache row"
else
  echo "SKIP [status-unreadable-transcript-busy] running as root"
fi

# ---- smart-compact status: the phase, the flags and the table of 說明 ----
# one session per check: busy, 300000 tokens, a hot cache and a tmux mux unless said otherwise. NOWS is now.
NOWS="$(date +%s)"
# one <sessionId> <status> [extra json]: a fresh list with that session alone, its pid in LP
one() { rm -rf "$T/projects" "$SC_TMP_BASE"; mkdir -p "$SC_TMP_BASE"; fresh; live; srow "$LP" "$LS" "$2" "$1" /x/p - derived "${3:-}"; transcript "$1" "${CTX:-300000}" "${AGO:-600}"; }
# expl <label> <smart compact> <說明> <what>: checks fields 6 and 7 of LP's row after a status call
expl() { sc status; ck "$1" "$2|$3" "$(col_of "$LP" 6)|$(col_of "$LP" 7)" "$4"; cck "$1" "$LP" "$3"; }
# a sleep standing in for a background process that is still there; DEAD a pid that has ended
live; BGP=$LP
sleep 0.2 & DEAD=$!; wait "$DEAD"

# red
one sidT1 idle; sstate sidT1 phase=compacting kind=planned "phase_at=$((NOWS - 1000))"
expl status-compacting-timeout compacting "$D_TIMEOUT" "compacting for longer than SMART_COMPACT_COMPACT_TTL_SEC: compacting stays in the column (not standby), red timeout row"
one sidT1b idle; sstate sidT1b phase=compacting kind=forced "phase_at=$((NOWS - 1000))"
expl status-compacting-timeout-forced compacting "$D_TIMEOUT" "the forced flow's compacting times out the same way"
one sidT2 idle; sstate sidT2 phase=queued kind=forced "phase_at=$NOWS" "box_wait_pid=$BGP" box_wait_start=0
expl status-box-wait queued "$D_BOX" "the forced flow waits for the box (its background process is alive): red box row"
one sidT2b idle; sstate sidT2b phase=stopping kind=forced "phase_at=$NOWS" "box_wait_pid=$BGP" box_wait_start=0
expl status-box-wait-stopping stopping "$D_BOX" "stopping with the box wait: red box row too"
# (#135) after a forced compact, the follower that sends 繼續 past a draft waits for the box: standby with its pid
one sidT2f idle; sstate sidT2f phase=standby "box_wait_pid=$BGP" box_wait_start=0
expl status-box-wait-continue standby "$D_BOX_CONT" "standby with a live box_wait_pid (the 繼續 follower waits for the box): red row"
# (#147 round 2, M7) the box waited for because the pane is in tmux's copy mode: the user is reading, yellow, no 繼續
FAKE_CURSOR='2 4 1' FAKE_COPY='copy-mode|0|0|0|0||||' one sidT2c idle
sstate sidT2c phase=queued kind=forced "phase_at=$NOWS" "box_wait_pid=$BGP" box_wait_start=0
FAKE_CURSOR='2 4 1' FAKE_COPY='copy-mode|0|0|0|0||||' expl status-box-wait-copy queued "$D_COPY" "the forced flow waits for the box, the pane in copy mode: yellow copy mode row"
one sidT2d idle; sstate sidT2d phase=standby "box_wait_pid=$BGP" box_wait_start=0
FAKE_CURSOR='2 4 1' FAKE_COPY='copy-mode|0|0|0|0||||' expl status-box-wait-copy-after standby "$D_COPY_AFTER" "after the compact a follower waits, the pane in copy mode: yellow, says nothing of 繼續"
# (fix1 round 5) a blocked prompt not resubmitted because the user's earlier draft is above it: a line under the table,
# yellow on a terminal; none once it is cleared
one sidNR idle; sstate sidNR phase=standby not_resent=1; sc status
ck status-not-resent "p (pid $LP): Your message wasn't resent: your earlier unsent text is above it in the box|$D_STANDBY" "$(printf '%s\n' "$SC_OUT" | grep "wasn't resent")|$(col_of "$LP" 7)"
tty_sc; case "$TTY_OUT" in *"${ESC}[33mp (pid $LP): Your message"*) pass status-not-resent-color "yellow on a terminal" ;; *) bad status-not-resent-color "yellow" "$TTY_OUT" ;; esac
one sidNR0 idle; sstate sidNR0 phase=standby not_resent=0; sc status
ck status-not-resent-off "" "$(printf '%s\n' "$SC_OUT" | grep "wasn't resent")"
# (#147 round 7) a nudge's stash restored while the planned flow is armed: its follower waits for copy mode the same way
one sidT2e idle; sstate sidT2e phase=armed kind=planned "phase_at=$NOWS" "box_wait_pid=$BGP" box_wait_start=0
FAKE_CURSOR='2 4 1' FAKE_COPY='copy-mode|0|0|0|0||||' expl status-box-wait-copy-armed armed "$D_COPY_AFTER" "armed with a live box_wait_pid, the pane in copy mode: the same yellow row as after a forced compact"
# (#150) the planned flow's follower waits in stopped for the user in copy mode: the same yellow row
one sidT2j idle; sstate sidT2j phase=stopped kind=planned "phase_at=$NOWS" "box_wait_pid=$BGP" box_wait_start=0
FAKE_CURSOR='2 4 1' FAKE_COPY='copy-mode|0|0|0|0||||' expl status-box-wait-copy-stopped stopped "$D_COPY_AFTER" "stopped with a live box_wait_pid, the pane in copy mode: yellow copy mode row"
# (#150 round 1) after the compact the planned flow waits in continuing for the user in copy mode, or a CR waits in to-compact
one sidT2k idle; sstate sidT2k phase=continuing kind=planned "phase_at=$NOWS" "box_wait_pid=$BGP" box_wait_start=0
FAKE_CURSOR='2 4 1' FAKE_COPY='copy-mode|0|0|0|0||||' expl status-box-wait-copy-continuing continuing "$D_COPY_AFTER" "continuing with a live box_wait_pid, the pane in copy mode: yellow copy mode row"
one sidT2l idle; sstate sidT2l phase=to-compact kind=planned "phase_at=$NOWS" "box_wait_pid=$BGP" box_wait_start=0
FAKE_CURSOR='2 4 1' FAKE_COPY='copy-mode|0|0|0|0||||' expl status-box-wait-copy-to-compact to-compact "$D_COPY_AFTER" "to-compact with a live box_wait_pid, the pane in copy mode: yellow copy mode row"
one sidT2g idle; sstate sidT2g phase=standby "box_wait_pid=$DEAD" box_wait_start=0
expl status-box-wait-continue-dead standby "$D_STANDBY" "standby with a box_wait_pid whose process is gone: no red row"
# (#143) the planned flow typed /compact or 繼續 and waits for the box to show it before Enter
one sidT2h idle; sstate sidT2h phase=to-compact kind=planned "phase_at=$NOWS" "box_wait_pid=$BGP" box_wait_start=0
expl status-box-wait-planned-compact to-compact "$D_BOX" "to-compact with a live box_wait_pid (/compact typed, the box does not show it): red box row"
one sidT2i idle; sstate sidT2i phase=continuing kind=planned "phase_at=$NOWS" "box_wait_pid=$BGP" box_wait_start=0
expl status-box-wait-planned-continue continuing "$D_BOX_CONT" "continuing with a live box_wait_pid (繼續 typed, the box does not show it): red row"
one sidT2j idle; sstate sidT2j phase=continuing kind=planned "phase_at=$NOWS" "box_wait_pid=$DEAD" box_wait_start=0
expl status-box-wait-planned-dead continuing "$D_CONTINUING" "continuing with a box_wait_pid whose process is gone: the usual continuing row"
# a long box wait: to-compact/continuing older than their 120 s do not time out while the waiting process runs
one sidT2k idle; sstate sidT2k phase=to-compact kind=planned "phase_at=$((NOWS - 500))" "box_wait_pid=$BGP" box_wait_start=0
expl status-box-wait-planned-compact-long to-compact "$D_BOX" "to-compact 500 s old with a live box_wait_pid: not timed out, red box row"
one sidT2l idle; sstate sidT2l phase=continuing kind=planned "phase_at=$((NOWS - 500))" "box_wait_pid=$BGP" box_wait_start=0
expl status-box-wait-planned-continue-long continuing "$D_BOX_CONT" "continuing 500 s old with a live box_wait_pid: not timed out, red row"
one sidT2m idle; sstate sidT2m phase=continuing kind=planned "phase_at=$((NOWS - 500))" "box_wait_pid=$DEAD" box_wait_start=0
expl status-box-wait-planned-long-dead standby "$D_STANDBY" "continuing 500 s old whose box wait has ended: timed out to standby"
one sidT2c idle; sstate sidT2c inputbox_fail=1
expl status-inputbox-fail-not-red standby "$D_STANDBY" "inputbox_fail=1 alone (the planned flow let go of a box it could not read): not red, the statusline alone says so"
one sidT2e waiting ',"waitingFor":"permission prompt"'; sstate sidT2e inputbox_fail=1
expl status-inputbox-fail-dialog standby "$D_DIALOG" "inputbox_fail=1 and a dialog the round would wait for: the yellow dialog row"
one sidT2d idle; sstate sidT2d phase=queued kind=forced "phase_at=$NOWS" "box_wait_pid=$DEAD" box_wait_start=0
expl status-box-wait-gone standby "$D_STANDBY" "the box wait's process has ended: queued times out to standby, no red row"

# yellow
one sidT4 idle; sstate sidT4 phase=paused kind=planned "phase_at=$NOWS" pause=1
expl status-paused paused "$D_PAUSED" "paused: yellow pause row, and no +pause next to paused"
one sidT4b idle; sstate sidT4b pause=1
expl status-pause-flag-standby 'standby +pause' "$D_PAUSED" "standby with the pause flag: +pause, yellow pause row"
one sidT4c busy; sstate sidT4c phase=armed kind=planned "phase_at=$NOWS" pause=1
expl status-pause-flag-armed 'armed +pause' "$D_PAUSED" "armed with the pause flag: +pause, yellow pause row"
one sidT4d idle; sstate sidT4d pause=1 'pause_obs=other@x 1 2'
printf '{"oauthAccount":{"emailAddress":"now@x"}}\n' > "$CLAUDE_CONFIG_DIR/.claude.json"
expl status-pause-flag-other-account 'standby +pause' "$D_PAUSED" "a pause flag from another account (an old pause_obs line) still holds: yellow"
rm -f "$CLAUDE_CONFIG_DIR/.claude.json"
AGO=7200 one sidT4e idle; sstate sidT4e phase=paused kind=planned "phase_at=$NOWS"
expl status-paused-cold-not-yellow paused "$D_COLD" "paused with a cold cache: nobody waits for it, so the gray cache row, the column still says paused"
one sidT5 waiting ',"waitingFor":"permission prompt"'; sstate sidT5
expl status-dialog standby "$D_DIALOG" "at a dialog with a hot cache: yellow dialog row"

# blue
one sidT6 idle; sstate sidT6 phase=stopped kind=planned "phase_at=$NOWS"
expl status-stopped stopped "$D_STOPPED" "stopped: blue stopped row"
for ph in to-compact:planned compacting:planned queued:forced stopping:forced compacting:forced; do
  one "sidT7-${ph%%:*}" busy; sstate "sidT7-${ph%%:*}" "phase=${ph%%:*}" "kind=${ph#*:}" "phase_at=$NOWS"
  expl "status-compacting-$ph" "${ph%%:*}" "$D_COMPACTING" "${ph%%:*} of the ${ph#*:} flow: blue compacting row"
done
one sidT8 busy; sstate sidT8 phase=continuing kind=planned "phase_at=$NOWS"
expl status-continuing continuing "$D_CONTINUING" "continuing: blue continuing row"

# gray
one sidT9 busy; sstate sidT9 skip=1
expl status-skip 'standby +skip' "$D_SKIP" "a skip of this window: +skip, gray skip row"
CTX=100000 one sidT12 busy; sstate sidT12
expl status-context standby "$D_CONTEXT" "context 100000: gray context row"
one sidT13 busy
expl status-no-mux standby "$D_NO_MUX" "no state file, so no mux: gray no tmux row"
one sidT14 starting; sstate sidT14
expl status-unknown-status standby "$D_STATUS" "Claude's status is starting: gray status row"

# green
one sidT18 idle; sstate sidT18 phase=waiting kind=planned "phase_at=$NOWS" "pc_pid=$BGP"
expl status-waiting-no-round waiting "$D_WAITING" "waiting with no board (its PostCompact is alive): green waiting-for-an-account row"
one sidT19 busy; sstate sidT19 phase=armed kind=planned "phase_at=$NOWS"
expl status-armed armed "$D_ARMED" "armed with no pause flag: green armed row"
one sidT20 busy; sstate sidT20
expl status-standby standby "$D_STANDBY" "standby: green"
one sidT21 busy; sstate sidT21 phase=armed kind=planned "phase_at=$NOWS" skip=1
expl status-armed-skip 'armed +skip' "$D_SKIP" "armed with a skip: armed +skip"
one sidT22 idle; sstate sidT22 phase=stopped kind=planned "phase_at=$NOWS" skip=1
expl status-stopped-skip 'stopped +skip' "$D_STOPPED_SKIP" "stopped with a skip: no compact comes, 繼續 does"

# priority: red > yellow > blue > gray > green, and the table's order within a color
one sidP1 waiting ',"waitingFor":"permission prompt"'; sstate sidP1 phase=queued kind=forced "phase_at=$NOWS" "box_wait_pid=$BGP" box_wait_start=0
expl status-prio-red-over-yellow queued "$D_BOX" "the forced flow waits for the box and a dialog is open: red beats yellow"
one sidP2 idle; sstate sidP2 phase=compacting kind=planned "phase_at=$((NOWS - 1000))" pause=1
expl status-prio-red-over-pause 'compacting +pause' "$D_TIMEOUT" "compacting timed out with a pause flag: red beats yellow"
one sidP3 waiting ',"waitingFor":"permission prompt"'; sstate sidP3 phase=stopped kind=planned "phase_at=$NOWS"
expl status-prio-yellow-over-blue stopped "$D_DIALOG" "stopped and at a dialog: yellow beats blue"
one sidP4 waiting ',"waitingFor":"permission prompt"'; sstate sidP4 pause=1
expl status-prio-yellow-order 'standby +pause' "$D_PAUSED" "a pause flag and a dialog: the pause row comes first in the table"
one sidP5 busy; sstate sidP5 phase=queued kind=forced "phase_at=$NOWS" skip=1
expl status-prio-blue-over-gray 'queued +skip' "$D_COMPACTING" "the forced flow runs despite a skip: blue beats gray"
CTX=100000 AGO=7200 one sidP6 idle; sstate sidP6
expl status-prio-gray-order standby "$D_COLD" "a small context and a cold cache: the cache row comes first in the table"
AGO=7200 one sidP7 idle; sstate sidP7 skip=1
expl status-prio-gray-skip-first 'standby +skip' "$D_SKIP" "a skip and a cold cache: the skip row comes first"
AGO=7200 one sidP8 busy; sstate sidP8 phase=armed kind=planned "phase_at=$NOWS"
expl status-prio-gray-over-green armed "$D_COLD" "armed with a cold cache: gray beats green"
CTX=50000 one sidP9 idle; sstate sidP9 phase=waiting kind=planned "phase_at=$NOWS" "pc_pid=$BGP"
expl status-waiting-small-context waiting "$D_WAITING" "waiting with a small context (it has compacted): the gray rows do not apply to waiting"

# color: only on a terminal (a pty from script) and without NO_COLOR
rm -rf "$T/projects" "$SC_TMP_BASE"; mkdir -p "$SC_TMP_BASE"; fresh
live; CR=$LP; srow "$CR" "$LS" idle sidC1 /x/r - derived; transcript sidC1 300000 600; sstate sidC1 phase=queued kind=forced "phase_at=$NOWS" "box_wait_pid=$BGP" box_wait_start=0
live; CY=$LP; srow "$CY" "$LS" idle sidC2 /x/y - derived; transcript sidC2 300000 600; sstate sidC2 pause=1
live; CB=$LP; srow "$CB" "$LS" idle sidC3 /x/b - derived; transcript sidC3 300000 600; sstate sidC3 phase=stopped kind=planned "phase_at=$NOWS"
live; CG=$LP; srow "$CG" "$LS" idle sidC4 /x/g - derived; transcript sidC4 300000 600; sstate sidC4 skip=1
live; CN=$LP; srow "$CN" "$LS" busy sidC5 /x/n - derived; transcript sidC5 300000 600; sstate sidC5
if command -v script >/dev/null 2>&1; then
  tty_sc
  ok=1 got=''
  for pc in "$CR:31:$D_BOX" "$CY:33:$D_PAUSED" "$CB:34:$D_STOPPED" "$CG:90:$D_SKIP" "$CN:32:$D_STANDBY"; do
    p="${pc%%:*}" rest="${pc#*:}"; code="${rest%%:*}" text="${rest#*:}"
    r="$(tty_row "$p")"
    case "$r" in *"${ESC}[${code}m${text}${ESC}[0m") ;; *) ok=0; got+="[$r] " ;; esac
  done
  [ "$ok" = 1 ] && pass status-color-tty "on a terminal each 說明 is wrapped in its color (red 31, yellow 33, blue 34, gray 90, green 32) and a reset" \
    || bad status-color-tty "each 說明 in its color" "$got"
  # the escapes are only around the last field: with them taken out of it, nothing is left
  ok=1 got=''
  while IFS= read -r line; do
    stripped="${line%%"${ESC}["[0-9]*}"
    case "$stripped" in *"$ESC"*) ok=0; got+="[$line] " ;; esac
    rest="${line#"$stripped"}"
    [ -z "$rest" ] || [[ "$rest" =~ ^${ESC}\[[0-9]+m[^${ESC}]*${ESC}\[0m$ ]] || { ok=0; got+="[$line] "; }
  done <<< "$TTY_OUT"
  [ "$ok" = 1 ] && pass status-color-only-last-column "no escape before the 說明, and the 說明 is one color and one reset" \
    || bad status-color-only-last-column "escapes in the 說明 only" "$got"
  tty_sc NO_COLOR=1
  case "$TTY_OUT" in *"$ESC"*) bad status-no-color-env "no escape with NO_COLOR=1" "$TTY_OUT" ;; *)
    [ -n "$(tty_row "$CR")" ] && pass status-no-color-env "NO_COLOR=1 on a terminal: no escape at all" || bad status-no-color-env "the rows" "$TTY_OUT" ;; esac
  tty_sc NO_COLOR=
  case "$(tty_row "$CR")" in *"${ESC}[31m${D_BOX}${ESC}[0m") pass status-no-color-empty "an empty NO_COLOR is no NO_COLOR: colored" ;;
    *) bad status-no-color-empty "colored" "$(tty_row "$CR")" ;; esac
else
  bad status-color-tty "script (util-linux) to make a pty" "not installed"
fi
# column reads the bytes as characters of the locale: in a locale that is not UTF-8 it prints the Chinese as \xe5...
# A column of our own records the charmap it runs under and passes the table through.
CB="$T/colbin"; mkdir -p "$CB"
printf '#!/bin/sh\nlocale charmap > "%s/charmap" 2>/dev/null\nexec cat\n' "$CB" > "$CB/column"; chmod +x "$CB/column"
if command -v script >/dev/null 2>&1; then
  rm -f "$CB/charmap"
  tty_sc PATH="$CB:$PATH" LANG=C LC_ALL=C
  ck status-column-c-locale "UTF-8|1" "$(cat "$CB/charmap" 2>/dev/null || echo not-called)|$(tty_row "$CR" | grep -c "$D_BOX")" "LC_ALL=C on a terminal with column: column runs under a UTF-8 charmap, and the 說明 is the text itself"
  rm -f "$CB/charmap"
  tty_sc PATH="$CB:$PATH" LC_ALL=C.UTF-8
  ck status-column-utf8-locale "UTF-8" "$(cat "$CB/charmap" 2>/dev/null || echo not-called)" "a UTF-8 locale: column runs in it"
fi
sc status
case "$SC_OUT" in *"$ESC"*) bad status-no-color-pipe "no escape into a pipe" "$SC_OUT" ;;
  *) ck status-no-color-pipe "$D_BOX" "$(col_of "$CR" 7)" "stdout is a pipe: no escape, the plain 說明" ;; esac

# nothing to list
fresh
sc status
ck status-no-sessions-empty-dir "$HEADER|0|" "$SC_OUT|$SC_RC|$(cat "$T/err")" "an empty sessions directory -> only the header, rc 0, no error"
SC_OUT="$(SMART_COMPACT_SESSIONS_DIR="$T/nowhere" SMART_COMPACT_HELPERS="$T/smart-compact-common.sh" bash "$SC" status 2>"$T/err")"; SC_RC=$?
ck status-no-sessions-missing-dir "$HEADER|0|" "$SC_OUT|$SC_RC|$(cat "$T/err")" "a sessions directory that is not there -> only the header, rc 0, no error"
# no library: run, it exits 1; sourced (the tests do), it fails the `.` with 1 and the shell that sourced it goes on
SC_OUT="$(SMART_COMPACT_HELPERS="$T/nowhere/smart-compact-common.sh" bash "$SC" status 2>"$T/err")"; SC_RC=$?
ck cli-no-lib-run "|1|smart-compact: cannot read $T/nowhere/smart-compact-common.sh" "$SC_OUT|$SC_RC|$(cat "$T/err")" "the library is not there: nothing on stdout, rc 1, the missing file on stderr"
SC_OUT="$(SMART_COMPACT_HELPERS="$T/nowhere/smart-compact-common.sh" bash -c '. "$1"; printf "rc=%s alive" "$?"' _ "$SC" 2>/dev/null)"
ck cli-no-lib-sourced "rc=1 alive" "$SC_OUT" "sourced without the library: the . fails with 1, the sourcing shell is not ended"
fresh; live; P1=$LP; live; P2=$LP
srow "$P1" "$(pstart "$P1")" busy sidX1 /x/a n1 user
srow "$P2" "$LS" busy sidX2 /x/b n2 user; sed -i 's/"entrypoint":"cli"/"entrypoint":"sdk-cli"/' "$SD/$P2.json"
srow 1 12345 busy sidX3 /x/c n3 user
sc status
ck status-only-live-cli "$(want_row "$P1" 'a (n1)' busy '?' 冷 standby "$D_NO_TRANSCRIPT")" "$(printf '%s\n' "$SC_OUT" | tail -n +2)" "an SDK session and a pid whose procStart differs (pid 1 here) are not in the list"

# the command line
USAGE_LINE="Usage: smart-compact"
sc
ck cli-usage-no-args "0|1|" "$SC_RC|$(printf '%s\n' "$SC_OUT" | grep -c "^$USAGE_LINE")|$(cat "$T/err")" "no arguments -> the usage on stdout, rc 0"
sc --help
ck cli-usage-help "0|1|" "$SC_RC|$(printf '%s\n' "$SC_OUT" | grep -c "^$USAGE_LINE")|$(cat "$T/err")" "--help -> the usage on stdout, rc 0"
sc -h
ck cli-usage-h "0|1|" "$SC_RC|$(printf '%s\n' "$SC_OUT" | grep -c "^$USAGE_LINE")|$(cat "$T/err")" "-h -> the usage on stdout, rc 0"
sc bogus
ck cli-usage-bogus "2||1" "$SC_RC|$SC_OUT|$(grep -c "^$USAGE_LINE" "$T/err")" "an unknown subcommand -> the usage on stderr, nothing on stdout, rc 2"
SC_HELPERS="$T/no-such-file" sc status
ck cli-missing-helpers "1||1" "$SC_RC|$SC_OUT|$(grep -c 'smart-compact' "$T/err")" "the library is not there -> an error on stderr, rc 1, no output"
SC_HELPERS="$T/no-such-file" sc bogus
ck cli-missing-helpers-first "1" "$SC_RC" "the library is loaded before the subcommand is looked at: rc 1, not 2"

# ---- __session_resolve, __session_field and smart-compact unhold ----
# wstate <sessionId> <key=value>...: that session's state file, as its hook would have written it
wstate() { local sid="$1"; shift; mkdir -p "$SC_TMP_BASE/-x/$sid"; printf '%s\n' "$@" > "$SC_TMP_BASE/-x/$sid/smart-compact-state"; }
# holder: a process whose command line says it is a smart-compact script, HP is its pid
holder() {
  bash -c 'exec -a smart-compact-fake sleep 300' & HP=$!
  KILLS+=("$HP")
  local i
  for ((i = 0; i < 30; i++)); do tr '\0' ' ' < "/proc/$HP/cmdline" 2>/dev/null | grep -q smart-compact-fake && break; sleep 0.1; done
}
resolve() { ic __session_resolve "$1"; }
# the project of a directory, whatever shape it comes in: the last part, no trailing slash, `/` is `/`, nothing is `-`
for pc in '/x/alpha:alpha' '/x/alpha/:alpha' '/x/alpha//:alpha' 'rel:rel' '/:/' '//:/' '-:-' ':-'; do
  ck "session-project-[${pc%%:*}]" "${pc#*:}" "$(ic __session_project "${pc%%:*}")" "__session_project '${pc%%:*}' is '${pc#*:}'"
done
rm -rf "$T/projects" "$SC_TMP_BASE"; mkdir -p "$SC_TMP_BASE"

fresh; live; P1=$LP; live; P2=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/alpha one user
srow "$P2" "$(pstart "$P2")" busy sidB /x/beta two user
ck resolve-by-project "$P2${TAB}sidB${TAB}beta${TAB}two" "$(resolve beta)" "the query is a project (the basename of the cwd): one line, pid, sessionId, project, name"
ck resolve-by-project-not-a-prefix "" "$(resolve bet)" "a part of a project name does not match"

fresh; live; P1=$LP; live; P2=$LP; live; P3=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/alpha work user
srow "$P2" "$(pstart "$P2")" busy sidB /x/beta work derived
srow "$P3" "$(pstart "$P3")" busy sidC /x/gamma other user
ck resolve-by-user-name "$P1${TAB}sidA${TAB}alpha${TAB}work" "$(resolve work)" "the query is a name the user gave: that session only, a session whose name is derived is not matched by it"
ck resolve-derived-name-shown-as-dash "$P2${TAB}sidB${TAB}beta${TAB}-" "$(resolve beta)" "a session whose name the user did not give shows - for the name"

fresh; live; P1=$LP; live; P2=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/work one user
srow "$P2" "$(pstart "$P2")" busy sidB /x/beta work user
ck resolve-project-and-name-both "2" "$(resolve work | wc -l)" "one session's project and another's name are both <query>: two lines"
# two unnamed sessions of one project cannot be told apart by it: the pid (what the ambiguity listing shows) and the
# sessionId each pick exactly one
fresh; live; P1=$LP; live; P2=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/alpha - derived
srow "$P2" "$(pstart "$P2")" busy sidB /x/alpha - derived
ck resolve-by-pid "$P2${TAB}sidB${TAB}alpha${TAB}-" "$(resolve "$P2")" "two sessions in alpha: the query is the pid of one of them: that one only"
ck resolve-by-sid "$P1${TAB}sidA${TAB}alpha${TAB}-" "$(resolve sidA)" "the same two: the query is a sessionId: that session only"
ck resolve-pid-is-exact "|" "$(resolve "${P2}0")|$(resolve sid)" "a pid with a digit added, a part of a sessionId: no line (the whole string has to be equal)"

ck resolve-empty-query "" "$(resolve '')" "an empty query matches nothing"

# __session_field: one key of another session's state, read in a subshell
rm -rf "$T/projects" "$SC_TMP_BASE"; mkdir -p "$SC_TMP_BASE"
transcript sidF1 250000 600; wstate sidF1 phase=waiting pc_pid=4242 kind=forced
transcript sidF2 250000 600
ck field-reads-key "waiting|4242" "$(ic __session_field sidF1 phase)|$(ic __session_field sidF1 pc_pid)" "phase and pc_pid of that session's state file"
ck field-default "standby|0" "$(ic __session_field sidF2 phase)|$(ic __session_field sidF2 pc_pid)" "a transcript but no state file: the defaults (standby, 0)"
ck field-no-transcript "" "$(ic __session_field sidNone phase)" "a session with no transcript: nothing"
ck field-empty-args "|" "$(ic __session_field '' phase)|$(ic __session_field sidF1 '')" "an empty sessionId or key: nothing"
OWN="$(bash -c 'set -u; SMART_COMPACT_HELPERS="$1" . "$3"; SC_phase=armed; SC_pc_pid=7; SC_progress=/l
  __session_field sidF1 phase > "$2"
  echo "$(cat "$2")|$SC_phase|$SC_pc_pid|$SC_progress"' _ "$T/smart-compact-common.sh" "$T/field-out" "$SRC/smart-compact")"
ck field-keeps-callers-state "waiting|armed|7|/l" "$OWN" "the caller's own SC_phase, SC_pc_pid and SC_progress are unchanged after the call"

# the command line
fresh; live; P1=$LP; live; P2=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/alpha one user
srow "$P2" "$(pstart "$P2")" busy sidB /x/alpha two user
transcript sidA 250000 600; transcript sidB 250000 600
holder; H1=$HP; holder; H2=$HP
wstate sidA phase=waiting kind=forced held=1 pc_pid=$H1; wstate sidB phase=waiting kind=forced held=1 pc_pid=$H2
sc unhold alpha
ck resolve-ambiguous-cli "2||smart-compact: alpha is ambiguous:|  alpha (one) pid $P1
  alpha (two) pid $P2" "$SC_RC|$SC_OUT|$(head -n1 "$T/err")|$(tail -n +2 "$T/err" | sort)" "two sessions of the project alpha: rc 2, the first line of stderr says so, then one line for each (in any order)"
ck resolve-ambiguous-no-signal "yes yes" "$(kill -0 "$H1" 2>/dev/null && echo yes) $(kill -0 "$H2" 2>/dev/null && echo yes)" "no signal was sent to either hook"
sc unhold "$P1"
ck unhold-by-pid-after-ambiguity "0|unheld alpha (one): sent SIGTERM to $H1||yes" "$SC_RC|$SC_OUT|$(cat "$T/err")|$(kill -0 "$H2" 2>/dev/null && echo yes)" "unhold alpha was ambiguous: the pid it listed names the held session, whose hook gets the SIGTERM, and the other one is left alone"
wait "$H1" 2>/dev/null
sc unhold nope
ck resolve-none-cli "2||smart-compact: no session matches nope" "$SC_RC|$SC_OUT|$(cat "$T/err")" "no session matches: rc 2, one line on stderr"
sc unhold
ck unhold-no-argument "2||1" "$SC_RC|$SC_OUT|$(grep -c "^$USAGE_LINE" "$T/err")" "no session given: the usage on stderr, rc 2"
sc unhold alpha beta
ck unhold-two-arguments "2||1" "$SC_RC|$SC_OUT|$(grep -c "^$USAGE_LINE" "$T/err")" "two arguments: the usage on stderr, rc 2"
sc --help
ck usage-lists-unhold "1" "$(printf '%s\n' "$SC_OUT" | grep -c 'unhold <session>')" "--help names unhold <session>"

# ---- smart-compact exempt ----
SBOARD="$SC_TMP_BASE/smart-compact-round"
# round_board <line>...: the board file, as the round writes it
round_board() { mkdir -p "$SC_TMP_BASE"; printf '%s\n' "$@" > "$SBOARD"; }
rb() { grep -v '^gen ' "$SBOARD" 2>/dev/null; }
fresh; live; P1=$LP; live; P2=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/alpha - derived
srow "$P2" "$(pstart "$P2")" busy sidB /x/beta - derived
rm -rf "$SC_TMP_BASE"; round_board "started 1000" "session sidA sent 1100"
sc exempt beta
ck exempt-cli-marks "0|exempted beta (-) from this account switch||started 1000
session sidA sent 1100
session sidB exempt" "$SC_RC|$SC_OUT|$(cat "$T/err")|$(rb | sed 's/^\(session sidB exempt\) [0-9]*$/\1/')" "a round is on: exempt beta says so on stdout, rc 0, and beta's session is exempt on the board (the other lines stay)"
round_board "started 1000" "session sidB compacting $(date +%s)"
ck exempt-cli-over-compacting-before "sidB" "$(SMART_COMPACT_SELF=other ic __round_waiting "$(date +%s)")" "sidB is compacting on the board a moment ago: the round (seen as another session) waits for it"
sc exempt beta
ck exempt-cli-over-compacting "0|session sidB exempt|" "$SC_RC|$(rb | grep '^session sidB' | cut -d' ' -f1-3)|$(SMART_COMPACT_SELF=other ic __round_waiting "$(date +%s)")" "sidB is compacting on the board: exempt makes it exempt (the user said not to wait for it), and the round no longer waits for it"
# a session that has compacted is not waited for: exempt leaves its mark alone; held, the user is pointed to unhold
fresh; live; P1=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/alpha one user; transcript sidA 250000 600
round_board "started 1000" "session sidA compacted 1100"
sc exempt alpha
ck exempt-cli-compacted "0|alpha (one) has already compacted; this account switch does not wait for it||started 1000
session sidA compacted 1100" "$SC_RC|$SC_OUT|$(cat "$T/err")|$(rb)" "sidA is compacted and not held: rc 0, said on stdout, and the mark stays compacted"
holder; wstate sidA phase=waiting kind=forced held=1 pc_pid=$HP
sc exempt alpha
ck exempt-cli-held "1||smart-compact: alpha (one) has already compacted and is held until the account switch is over; smart-compact unhold alpha lets it go|session sidA compacted 1100" "$SC_RC|$SC_OUT|$(cat "$T/err")|$(rb | grep '^session sidA')" "sidA is compacted and held: rc 1, the way out on stderr (with the query the user gave), and the mark stays compacted"
kill "$HP" 2>/dev/null; wait "$HP" 2>/dev/null
rm -rf "$SC_TMP_BASE"; mkdir -p "$SC_TMP_BASE"
sc exempt beta
ck exempt-cli-no-round "1||smart-compact: no account switch is waiting|absent" "$SC_RC|$SC_OUT|$(cat "$T/err")|$([ -e "$SBOARD" ] && echo present || echo absent)" "no board: rc 1, nothing on stdout, 'no account switch is waiting' on stderr, and no board is made"
fresh; live; P1=$LP; live; P2=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/alpha one user
srow "$P2" "$(pstart "$P2")" busy sidB /x/alpha two user
round_board "started 1000" "session sidA sent 1100"
sc exempt alpha
ck exempt-cli-ambiguous "2||smart-compact: alpha is ambiguous:|  alpha (one) pid $P1
  alpha (two) pid $P2|started 1000
session sidA sent 1100" "$SC_RC|$SC_OUT|$(head -n1 "$T/err")|$(tail -n +2 "$T/err" | sort)|$(rb)" "two sessions of the project alpha: rc 2, the same listing as unhold, and the board is as it was"
rm -rf "$SC_TMP_BASE"; mkdir -p "$SC_TMP_BASE"
sc exempt nope
ck exempt-cli-no-round-unknown "1||smart-compact: no account switch is waiting|absent" "$SC_RC|$SC_OUT|$(cat "$T/err")|$([ -e "$SBOARD" ] && echo present || echo absent)" "no board and a session that matches nothing: the answer is still rc 1, 'no account switch is waiting' (the board is looked at before the session)"
sc exempt alpha
ck exempt-cli-no-round-ambiguous "1||smart-compact: no account switch is waiting|absent" "$SC_RC|$SC_OUT|$(cat "$T/err")|$([ -e "$SBOARD" ] && echo present || echo absent)" "no board and two sessions of the project alpha: rc 1, the one line, no candidates listed"
round_board "started 1000" "session sidA sent 1100"
sc exempt nope
ck exempt-cli-none "2||smart-compact: no session matches nope" "$SC_RC|$SC_OUT|$(cat "$T/err")" "no session matches: rc 2, one line on stderr"
sc exempt
ck exempt-no-argument "2||1" "$SC_RC|$SC_OUT|$(grep -c "^$USAGE_LINE" "$T/err")" "no session given: the usage on stderr, rc 2"
sc exempt alpha beta
ck exempt-two-arguments "2||1" "$SC_RC|$SC_OUT|$(grep -c "^$USAGE_LINE" "$T/err")" "two arguments: the usage on stderr, rc 2"
sc --help
ck usage-lists-exempt "1" "$(printf '%s\n' "$SC_OUT" | grep -c 'smart-compact exempt <session>')" "--help names smart-compact exempt <session>"
rm -rf "$SC_TMP_BASE"

# unhold sends SIGTERM to the pid the state records, when that is a smart-compact process that waits
fresh; live; P1=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/alpha one user; transcript sidA 250000 600
holder; wstate sidA phase=waiting kind=forced held=1 pc_pid=$HP
sc unhold alpha
wait "$HP" 2>/dev/null; hrc=$?
ck unhold-signals "0|unheld alpha (one): sent SIGTERM to $HP||143" "$SC_RC|$SC_OUT|$(cat "$T/err")|$hrc" "a waiting session, its pid a smart-compact process: rc 0, the message, the process ended by SIGTERM (143)"
sc unhold one
ck unhold-by-name "1|alpha: not held" "$SC_RC|$(cat "$T/err")" "the user's name finds the session too (and the pid is gone by now: not held)"

fresh; live; P1=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/alpha one user; transcript sidA 250000 600
holder; wstate sidA phase=compacting kind=forced pc_pid=$HP
sc unhold alpha
ck unhold-not-held "1||alpha: not held|yes" "$SC_RC|$SC_OUT|$(cat "$T/err")|$(kill -0 "$HP" 2>/dev/null && echo yes)" "phase is not waiting (even with a live smart-compact pid): rc 1, alpha: not held on stderr, no signal"
wstate sidA phase=waiting kind=forced pc_pid=0
sc unhold alpha
ck unhold-no-pid "1||alpha: not held" "$SC_RC|$SC_OUT|$(cat "$T/err")" "waiting but pc_pid is 0: not held"
rm -f "$SC_TMP_BASE/-x/sidA/smart-compact-state"
sc unhold alpha
ck unhold-no-state "1||alpha: not held" "$SC_RC|$SC_OUT|$(cat "$T/err")" "no state file at all: not held"

fresh; live; P1=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/alpha one user; transcript sidA 250000 600
sleep 0.2 & DP=$!; wait "$DP"
wstate sidA phase=waiting kind=planned pc_pid=$DP
sc unhold alpha
ck unhold-dead-pid "1||alpha: not held" "$SC_RC|$SC_OUT|$(cat "$T/err")" "waiting, but the pid it records has ended (a planned hold that was cut off with claude): not held, nothing is signalled"

fresh; live; P1=$LP; live; P2=$LP
srow "$P1" "$(pstart "$P1")" busy sidA /x/alpha one user; transcript sidA 250000 600
wstate sidA phase=waiting kind=forced held=1 pc_pid=$P2
sc unhold alpha
ck unhold-reused-pid "1||alpha: not held|yes" "$SC_RC|$SC_OUT|$(cat "$T/err")|$(kill -0 "$P2" 2>/dev/null && echo yes)" "waiting, the pid is alive but is a sleep (the pid was reused): rc 1, and that program is still alive"

# ---- smart-compact status: the round ----
# With a board, a line before the header says what it waits for, the smart compact column says where each session is on
# it, and the 說明 can say so. Without one, there is no such line.
RSTART=1700000000
RTIME="$(date -d "@$RSTART" "+%m-%d %H:%M")"   # (RSTART is not today: month-day and time)
RNOW="$(date +%s)"
# rline <time> <n> [failed]: the line before the header, <failed> being its whole last part
rline() { printf '等其他 session compact 完再一起切帳號：%s 開始，還在等 %s 個' "$1" "$2"; [ -z "${3:-}" ] || printf '，%s' "$3"; }
# rsess <sessionId> <cwd> [name] [nameSource] [context]: a live session that needs a compact (busy, a hot
# cache, a mux, 300000 tokens unless said otherwise), its pid in LP
rsess() {
  live
  srow "$LP" "$LS" busy "$1" "$2" "${3:--}" "${4:-derived}"
  transcript "$1" "${5:-300000}" 600; mux_state "$1" "tmux /s %1"
}
rstart() { rm -rf "$T/projects" "$SC_TMP_BASE"; mkdir -p "$SC_TMP_BASE"; fresh; }

rstart; rsess sidN1 /x/alpha one user; PN=$LP
sc status
ck status-no-board "$HEADER
$(want_row "$PN" 'alpha (one)' busy 300000 '熱 50 分' standby "$D_STANDBY")|0|" "$SC_OUT|$SC_RC|$(cat "$T/err")" "no board: no line before the header, and nothing after the phase"

rstart; rsess sidB /x/beta two user; PB=$LP; rsess sidC /x/gamma; PC=$LP
round_board "started $RSTART" "session sidC exempt $RNOW"
sc status
ck status-round-summary "$(rline "$RTIME" 1)
$HEADER|0|" "$(printf '%s\n' "$SC_OUT" | head -n2)|$SC_RC|$(cat "$T/err")" "a board, sidB to wait for and sidC exempt: the line says since when and how many are still waited for, then the same header"
# the failed accounts are named by the emails of cswap's list (the fake one), by number without one
printf '{"accounts":[{"number":1,"email":"sc-a@example.com","active":true},{"number":2,"email":"sc-b@example.com"},{"number":3,"email":"sc-c@example.com"}]}' > "$T/cswap-emails.json"
rfailed() { # <row> <failed> <want> <what>
  round_board "started $RSTART" "failed $2" "session sidC exempt $RNOW"
  STUB_JSON="$T/cswap-emails.json" sc status
  ck "$1" "$(rline "$RTIME" 1 "$3")" "$(printf '%s\n' "$SC_OUT" | head -n1)" "$4"
}
rfailed status-round-failed 2 '切換到 sc-b@example.com 失敗' "the board has a failed account: the line names its email after the count"
rfailed status-round-failed-many 2,3 '切換到 sc-b@example.com, sc-c@example.com 失敗' "several failed accounts: all of them"
rfailed status-round-failed-unmapped 4 '切換到帳號 4 失敗' "an account cswap's list does not have: its number"
rfailed status-round-failed-partly 4,2 '切換到帳號 4, sc-b@example.com 失敗' "each account on its own"
printf '{"accounts":[{"number":1,"email":"sc-a@example.com","active":true},{"number":2,"email":"sc-a@example.com"}]}' > "$T/cswap-dup.json"
round_board "started $RSTART" "failed 2" "session sidC exempt $RNOW"
STUB_JSON="$T/cswap-dup.json" sc status
ck status-round-failed-duplicate-email "$(rline "$RTIME" 1 '切換到 sc-a@example.com (account 2) 失敗')" "$(printf '%s\n' "$SC_OUT" | head -n1)" "one email in two accounts: the number tells which"
STUB_FAIL=1 rfailed status-round-failed-cswap-fails 2 '切換到帳號 2 失敗' "cswap's list fails: the number"

rstart; rsess sidB /x/beta two user; PB=$LP; rsess sidC /x/gamma; PC=$LP
rsess sidD /x/delta; PD=$LP; rsess sidE /x/eps - derived 100000; PE=$LP
round_board "started $RSTART" "session sidB compacting $RNOW" "session sidC exempt $RNOW"
sc status
ck status-round-column "standby · compacting|standby · exempt|standby · to compact|standby" "$(col_of "$PB" 6)|$(col_of "$PC" 6)|$(col_of "$PD" 6)|$(col_of "$PE" 6)" "the board's mark after ' · ' when it has one; to compact for one the round waits for with none; nothing for one that takes no part (sidE's context is too small)"
ck status-round-column-desc "$D_COMPACTING|$D_EXEMPT|$D_STANDBY|$D_CONTEXT" "$(col_of "$PB" 7)|$(col_of "$PC" 7)|$(col_of "$PD" 7)|$(col_of "$PE" 7)" "a compacting mark: blue compacting; exempt: gray exempt row; to compact and busy: standby; sidE: context"
cck status-round-column-desc-compacting "$PB" "$D_COMPACTING"; cck status-round-column-desc-exempt "$PC" "$D_EXEMPT"; cck status-round-column-desc-context "$PE" "$D_CONTEXT"
ck status-round-column-row "$(want_row "$PD" delta busy 300000 '熱 50 分' 'standby · to compact' "$D_STANDBY")|$(rline "$RTIME" 2)" "$(row_of "$PD")|$(printf '%s\n' "$SC_OUT" | head -n1)" "the row has the same seven fields, and the two the round waits for (sidB compacting, sidD) are counted"
round_board "started $RSTART" "session sidB sent $RNOW"
sc status
ck status-round-sent "standby · /compact sent|$D_COMPACTING|standby · to compact" "$(col_of "$PB" 6)|$(col_of "$PB" 7)|$(col_of "$PD" 6)" "sent is shown as /compact sent, and the 說明 says it is compacting"

# a session at a dialog that is exempt is not waited for: no yellow
rstart; live; PX=$LP; srow "$PX" "$LS" waiting sidX /x/ex - derived ',"waitingFor":"permission prompt"'; transcript sidX 300000 600; mux_state sidX "tmux /s %1"
round_board "started $RSTART" "session sidX exempt $RNOW"
sc status
ck status-exempt-dialog "standby · exempt|$D_EXEMPT" "$(col_of "$PX" 6)|$(col_of "$PX" 7)" "exempt and at a dialog: the gray exempt row, not the yellow dialog"
cck status-exempt-dialog "$PX" "$D_EXEMPT"
round_board "started $RSTART"
sc status
ck status-round-dialog "standby · to compact|$D_DIALOG" "$(col_of "$PX" 6)|$(col_of "$PX" 7)" "the same session waited for by the round: the yellow dialog row"
cck status-round-dialog "$PX" "$D_DIALOG"

# held: its phase is waiting and its pc_pid is a live smart-compact process
rstart; rsess sidB /x/beta two user; PB=$LP
round_board "started $RSTART" "session sidB compacted $RNOW"
holder; wstate sidB phase=waiting kind=forced held=1 pc_pid=$HP
sc status
ck status-round-held "waiting · compacted,held|$D_WAITING_ROUND" "$(col_of "$PB" 6)|$(col_of "$PB" 7)" "sidB is held until the round is over (its hook is alive): ,held after the board's mark, and the green waiting row of a round (no mux in its state: the gray rows do not apply to waiting)"
cck status-round-held "$PB" "$D_WAITING_ROUND"
wstate sidB phase=standby kind=forced pc_pid=$HP
sc status
ck status-round-not-held-phase "standby · compacted" "$(col_of "$PB" 6)" "a smart-compact pid but the phase is not waiting: no ,held"
sleep 0.2 & DP=$!; wait "$DP"
wstate sidB phase=waiting kind=planned pc_pid=$DP
sc status
ck status-round-not-held-dead "standby · compacted" "$(col_of "$PB" 6)" "waiting, but the pid it records has ended: no ,held (and waiting has timed out to standby)"
round_board "started $RSTART"
wstate sidB phase=waiting kind=forced held=1 pc_pid=$HP "mux=tmux /s %1"   # (the state file holds the mux, and no mux is no need)
sc status
ck status-round-held-waiting "waiting · to compact,held" "$(col_of "$PB" 6)" "held on top of waiting (no mark on the board)"
kill "$HP" 2>/dev/null; wait "$HP" 2>/dev/null

# a session on the board that is not alive is not a row, and nothing is said about it
rstart; rsess sidB /x/beta two user; PB=$LP
round_board "started $RSTART" "session sidGone exempt $RNOW" "session sidB exempt $RNOW"
sc status
ck status-round-dead-session "$(rline "$RTIME" 0)
$HEADER
$(want_row "$PB" 'beta (two)' busy 300000 '熱 50 分' 'standby · exempt' "$D_EXEMPT")|0|" "$SC_OUT|$SC_RC|$(cat "$T/err")" "the board knows sidGone, no session of it is alive: the table has the one live row only, rc 0, no error"

# a name with a space stays one field
rstart; rsess sidB /x/beta 'fix the bug' user; PB=$LP
round_board "started $RSTART" "session sidB sent $RNOW"
sc status
ck status-round-name-with-space "7|beta (fix the bug)|standby · /compact sent" "$(row_of "$PB" | awk -F'\t' '{print NF "|" $2 "|" $6}')" "a name with spaces: seven tab separated fields, project and name in the second"

# a round that started today shows the time only, one that started on an earlier day shows the date too
rstart; rsess sidB /x/beta two user
round_board "started $RNOW"
sc status
ck status-round-today "$(rline "$(date -d "@$RNOW" +%H:%M)" 1)" "$(printf '%s\n' "$SC_OUT" | head -n1)" "started today: HH:MM only"
YEST="$(date -d 'yesterday 12:00' +%s)"
round_board "started $YEST"
sc status
ck status-round-date "$(rline "$(date -d "@$YEST" '+%m-%d %H:%M')" 1)" "$(printf '%s\n' "$SC_OUT" | head -n1)" "started yesterday: MM-DD HH:MM"

# a compacting mark past the TTL on a session that needs no compact is not what the round waits for
rstart; rsess sidE /x/eps - derived 100000; PE=$LP
round_board "started $RSTART" "session sidE compacting $((RNOW - 2000))"
sc status
ck status-round-stale-compacting "standby|$D_CONTEXT" "$(col_of "$PE" 6)|$(col_of "$PE" 7)" "a compacting mark older than SMART_COMPACT_COMPACT_TTL_SEC, and the round does not wait for the session: nothing after the phase, not compacting"

# waiting with a board: the green row of a round; with a small context (it has compacted) still green
rstart; live; PW=$LP; srow "$PW" "$LS" idle sidW /x/w - derived; transcript sidW 50000 600
sstate sidW phase=waiting kind=planned "phase_at=$RNOW" "pc_pid=$BGP"
round_board "started $RSTART" "session sidW compacted $RNOW"
sc status
ck status-round-waiting "waiting · compacted|$D_WAITING_ROUND" "$(col_of "$PW" 6)|$(col_of "$PW" 7)" "waiting, compacted on the board, context 50000: the green waiting row of a round"
cck status-round-waiting "$PW" "$D_WAITING_ROUND"

# skipped on the board: red when the box still holds a draft (the nudge could not clear it), gray when it does not
export FAKE_SCREEN_DIR="$T/screens"; rm -rf "$FAKE_SCREEN_DIR"; mkdir -p "$FAKE_SCREEN_DIR"
RULE="$(printf '─%.0s' 1 2 3 4 5 6 7 8 9 10)" NB=$'\xc2\xa0'
rstart; rsess sidB /x/beta two user; PB=$LP
round_board "started $RSTART" "session sidB skipped $RNOW"
printf '%s\n❯%shello\n%s\n' "$RULE" "$NB" "$RULE" > "$FAKE_SCREEN_DIR/%1"; echo "8 1 0" > "$FAKE_SCREEN_DIR/%1.cursor"
sc status
ck status-round-skipped-draft "standby · skipped|$D_DRAFT" "$(col_of "$PB" 6)|$(col_of "$PB" 7)" "skipped, and the pane's input box holds a draft: the red draft row"
cck status-round-skipped-draft "$PB" "$D_DRAFT"
rstart; rsess sidBW /x/bw; PBW=$LP; sstate sidBW phase=queued kind=forced "phase_at=$RNOW" "box_wait_pid=$BGP" box_wait_start=0
round_board "started $RSTART" "session sidBW skipped $RNOW"
printf '%s\n❯%shello\n%s\n' "$RULE" "$NB" "$RULE" > "$FAKE_SCREEN_DIR/%1"; echo "8 1 0" > "$FAKE_SCREEN_DIR/%1.cursor"
sc status
ck status-prio-red-order "$D_BOX" "$(col_of "$PBW" 7)" "the forced flow waits for the box, and skipped with a draft: the box row comes first in the table"
cck status-prio-red-order "$PBW" "$D_BOX"
rstart; rsess sidB /x/beta two user; PB=$LP
round_board "started $RSTART" "session sidB skipped $RNOW"
printf '%s\n❯%s\n%s\n' "$RULE" "$NB" "$RULE" > "$FAKE_SCREEN_DIR/%1"; echo "2 1 0" > "$FAKE_SCREEN_DIR/%1.cursor"
sc status
ck status-round-skipped-plain "standby · skipped|$D_SKIPPED" "$(col_of "$PB" 6)|$(col_of "$PB" 7)" "skipped, and the box is empty: the gray skipped row"
cck status-round-skipped-plain "$PB" "$D_SKIPPED"
unset FAKE_SCREEN_DIR
rm -rf "$SC_TMP_BASE"; mkdir -p "$SC_TMP_BASE"

# ---- smart-compact __complete: the candidates the zsh completion offers ----
# One line per session, <token> TAB <project> (<name>). The token is the first of the user's name, the project and
# the pid that makes __session_resolve name that session and no other, so `smart-compact exempt <token>` works.
rstart; rsess sidB /x/beta - derived; PB=$LP; rsess sidC /x/gamma; PC=$LP
round_board "started $RSTART" "session sidC compacted $RNOW"
sc __complete exempt
ck complete-exempt "0|beta${TAB}beta (-)|" "$SC_RC|$SC_OUT|$(cat "$T/err")" "a board, sidB (beta) is waited for and sidC (gamma) is compacted: only beta is offered, by its project, described as project (name)"
rstart; rsess sidB /x/beta; rsess sidC /x/gamma; rsess sidD /x/delta; rsess sidE /x/eps; rsess sidF /x/phi
round_board "started $RSTART" "session sidB sent $RNOW" "session sidC compacting $RNOW" "session sidD exempt $RNOW" "session sidE skipped $RNOW" "session sidF compacted $RNOW"
sc __complete exempt
ck complete-exempt-marks "beta gamma" "$(printf '%s\n' "$SC_OUT" | cut -f1 | sort | tr '\n' ' ' | sed 's/ $//')" "sent and compacting are still waited for (offered); exempt, skipped and compacted are not"
rstart; rsess sidB /x/beta; rsess sidC /x/gamma
sc __complete exempt
ck complete-exempt-no-board "0||" "$SC_RC|$SC_OUT|$(cat "$T/err")" "no board: nothing is printed, rc 0, nothing on stderr"

rstart; rsess sidA /x/alpha; rsess sidB /x/beta; PB=$LP
holder; wstate sidB phase=waiting kind=forced held=1 pc_pid=$HP
sc __complete unhold
ck complete-unhold "0|beta${TAB}beta (-)|" "$SC_RC|$SC_OUT|$(cat "$T/err")" "sidB is held (a live smart-compact pid, phase waiting), sidA is not: only beta is offered (no board is needed)"
kill "$HP" 2>/dev/null; wait "$HP" 2>/dev/null

# the user's name comes before the project
rstart; rsess sidB /x/beta work user
holder; wstate sidB phase=waiting kind=forced held=1 pc_pid=$HP
sc __complete unhold
ck complete-user-name-first "work${TAB}beta (work)" "$SC_OUT" "a held session the user named work: the token is the name, the description names the project and the name"
kill "$HP" 2>/dev/null; wait "$HP" 2>/dev/null

# two sessions of one project: the project is no token, the pid is, and it resolves back
rstart; rsess sidA /x/alpha; PA=$LP; rsess sidB /x/alpha; PB=$LP
round_board "started $RSTART"
sc __complete exempt
ck complete-same-project-pid "$(printf '%s\n' "$PA" "$PB" | sort | sed "s/\$/${TAB}alpha (-)/")" "$(printf '%s\n' "$SC_OUT" | sort)" "two alpha sessions are waited for: both tokens are the pids (alpha names two sessions)"
n=0
for tok in "$PA" "$PB"; do
  n=$((n + 1))
  sc exempt "$tok"
  ck "complete-token-resolves-$n" "0|exempted alpha (-) from this account switch" "$SC_RC|$SC_OUT" "the token $tok is accepted by smart-compact exempt (rc 0)"
done
# one of two sessions of a project has a name of its own: that name is its token, the other one has only its pid
rstart; rsess sidA /x/alpha one user; PA=$LP; rsess sidB /x/alpha; PB=$LP
round_board "started $RSTART"
sc __complete exempt
ck complete-name-then-pid "$(printf '%s\n' "one${TAB}alpha (one)" "$PB${TAB}alpha (-)" | sort)" "$(printf '%s\n' "$SC_OUT" | sort)" "the named session's token is its name, the other's is its pid"

# another session's project equals the pid of one of two same-project sessions: that pid names two sessions, so the
# token of the one it belongs to is its sessionId, and it still resolves back
rstart; rsess sidA /x/alpha; PA=$LP; rsess sidB /x/alpha; PB=$LP; rsess sidC "/x/$PA"
round_board "started $RSTART"
sc __complete exempt
ck complete-pid-collides "$(printf '%s\n' sidA "$PB" | sort)" "$(printf '%s\n' "$SC_OUT" | awk -F'\t' '$2 == "alpha (-)" {print $1}' | sort)" "the pid of sidA is also the project of sidC: sidA's token is its sessionId, sidB's is its pid"
sc exempt sidA
ck complete-pid-collides-resolves "0|exempted alpha (-) from this account switch" "$SC_RC|$SC_OUT" "the sessionId token is accepted by smart-compact exempt (rc 0)"

# the sessions offered are the ones the round waits for: a compacting mark past the TTL on a session that needs no
# compact is on the board but not waited for
rstart; rsess sidB /x/beta; rsess sidE /x/eps - derived 100000
round_board "started $RSTART" "session sidE compacting $((RNOW - 2000))"
sc __complete exempt
ck complete-exempt-stale-compacting "beta" "$(printf '%s\n' "$SC_OUT" | cut -f1)" "sidB is waited for (offered), sidE's stale compacting mark is not a wait (not offered)"

sc __complete foo
ck complete-unknown "0||" "$SC_RC|$SC_OUT|$(cat "$T/err")" "an argument that is not exempt or unhold: nothing printed, rc 0"
sc __complete
ck complete-no-argument "0||" "$SC_RC|$SC_OUT|$(cat "$T/err")" "no argument: nothing printed, rc 0"
rm -rf "$SC_TMP_BASE"; mkdir -p "$SC_TMP_BASE"

# ---- __session_mux and __session_roll ----
# another session's mux is read in a subshell: the caller's own SC_* stay as they are (the call writes to a file,
# not into $(...), which would be a subshell on its own and hide the difference)
rm -rf "$T/projects" "$SC_TMP_BASE"; mkdir -p "$SC_TMP_BASE"
transcript sidM1 250000 600; mux_state sidM1 "tmux /s %7"
transcript sidM2 250000 600
TP1="$T/projects/-x/sidM1.jsonl"
ck mux-other-session "tmux /s %7" "$(ic __session_mux "$TP1" sidM1)" "the mux recorded for that session"
ck mux-none-recorded "" "$(ic __session_mux "$T/projects/-x/sidM2.jsonl" sidM2)" "a session with no state file -> empty"
ck mux-empty-transcript "" "$(ic __session_mux '' sidM1)" "an empty transcript path -> empty"
ck mux-empty-session-id "" "$(ic __session_mux "$TP1" '')" "an empty sessionId -> empty"
OWN="$(bash -c 'set -u; . "$1"; SC_phase=armed; SC_mux="screen mine"; SC_skip=1; SC_progress=/l
  __session_mux "$2" sidM1 > "$3"
  echo "$(cat "$3")|$SC_phase|$SC_mux|$SC_skip|$SC_progress"' _ "$T/smart-compact-common.sh" "$TP1" "$T/mux-out")"
ck mux-keeps-callers-state "tmux /s %7|armed|screen mine|1|/l" "$OWN" "the caller's SC_phase, SC_mux, SC_skip and SC_progress are unchanged after the call"

# __session_roll <pid> <sessionId> <status> <now>: transcript, context, hot_until, mux, need; tab separated, - for an empty one
NOW2=$(date +%s)
roll() { ic __session_roll 1234 "$@"; }
HOTAT=$((NOW2 + 3000))
transcript sidK1 300000 600; mux_state sidK1 "tmux /s %1"
got="$(roll sidK1 busy "$NOW2")"
IFS=$'\t' read -r r_tp r_ctx r_hot r_mux r_need <<< "$got"
ck roll-found "$T/projects/-x/sidK1.jsonl|300000|tmux /s %1|yes" "$r_tp|$r_ctx|$r_mux|$r_need" "a session with a transcript and a mux: transcript, context, mux and need"
[ "$r_hot" -ge $((HOTAT - 5)) ] && [ "$r_hot" -le $((HOTAT + 5)) ] && pass roll-hot-until "hot_until is the api-request's time + 3600 ($r_hot)" || bad roll-hot-until "about $HOTAT" "got '$r_hot'"
got="$(roll sidK-none busy "$NOW2")"
ck roll-no-transcript "-	-	0	-	no no transcript" "$got" "no transcript: context and mux unknown (-), hot_until 0, need says no no transcript"
transcript sidK2 150000 600
got="$(roll sidK2 busy "$NOW2")"
IFS=$'\t' read -r r_tp r_ctx r_hot r_mux r_need <<< "$got"
ck roll-no-mux "150000|-|no no tmux" "$r_ctx|$r_mux|$r_need" "a transcript but no state: mux -, the need keeps __session_need's reason (no mux comes before the context)"
# a session whose state still holds the mux written before smart compact dropped screen
transcript sidK3 300000 600; mux_state sidK3 "screen 1.pts-0.h 2"
got="$(roll sidK3 busy "$NOW2")"
IFS=$'\t' read -r r_tp r_ctx r_hot r_mux r_need <<< "$got"
ck roll-stale-screen-mux "300000|-|no no tmux" "$r_ctx|$r_mux|$r_need" "mux=screen … in the state counts as no tmux: not waited for"
ck roll-bad-status "no status starting" "$(roll sidK1 starting "$NOW2" | cut -f5)" "the need is __session_need's, with the status given"

# every 說明 printed by the status calls above fits in 25 Chinese characters (50 columns)
if [ -s "$DESCS" ]; then
  wide="$(python3 -I -c '
import sys, unicodedata
for line in open(sys.argv[1], encoding="utf-8"):
    t = line.rstrip("\n")
    w = sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in t)
    if w > 50:
        print("%d %s" % (w, t))
' "$DESCS")"
  ck status-desc-width "" "$wide" "every 說明 seen ($(sort -u "$DESCS" | wc -l) different ones) is at most 50 columns wide"
else
  bad status-desc-width "說明 seen" "none"
fi

exit $fail
