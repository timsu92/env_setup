#!/usr/bin/env bash
# Tests for common-helpers.sh (the shared library) and the gate hook that sources it.
# Usage: common-helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
trap 'rm -rf "$T" "$ISO"' EXIT
export FAKE_LOG="$T/fake.log"

# Layout mirroring ~/.claude: <T>/common-helpers.sh, <T>/hwap-helper.sh (stub), <T>/hooks/smart-compact*.sh
mkdir -p "$T/hooks"
cp "$SRC/common-helpers.sh" "$SRC"/smart-compact-*.sh "$T/"
cp "$SRC/hooks/smart-compact.sh" "$SRC/hooks/smart-compact-planned.sh" "$SRC/hooks/smart-compact-forced.sh" "$T/hooks/"
chmod +x "$T"/hooks/*.sh
# The stub helper logs its arguments ("helper <args>") to $FAKE_LOG. `accounts` prints $STUB_ACCOUNTS (the
# __switch_to confirmation reads it). `planned` (asked when a round board is there and the answer is ok) prints
# $STUB_PLANNED (default stay) and takes nothing from the sequence. Any other call, which is a gate question
# with or without --exclude,
# first sleeps $STUB_HELPER_SLEEP seconds (default none), then prints the first line of $STUB_SEQ and removes
# it, one answer per call; "ok" once the file is empty. A switch is asked twice (the second time once the gate
# holds the right to switch), so a row that expects one switch gives "switch <n>" twice.
cat > "$T/hwap-helper.sh" <<'STUB'
#!/usr/bin/env bash
printf 'helper %s\n' "$*" >> "$FAKE_LOG"
if [ "${1:-}" = accounts ]; then
  [ -n "${STUB_ACCOUNTS:-}" ] && printf '%s\n' "$STUB_ACCOUNTS"
  exit 0
fi
if [ "${1:-}" = planned ]; then
  printf '%s\n' "${STUB_PLANNED:-stay}"
  exit 0
fi
[ -n "${STUB_HELPER_SLEEP:-}" ] && sleep "$STUB_HELPER_SLEEP"
if [ -s "$STUB_SEQ" ]; then
  head -n1 "$STUB_SEQ"
  sed -i 1d "$STUB_SEQ"
else
  printf 'ok'
fi
STUB
chmod +x "$T/hwap-helper.sh"
export STUB_SEQ="$T/seq"

# seq_set <answer>...: the helper's next answers, one per call. It also removes the round board: a gate whose
# switch failed leaves the board with the failed account on it (for the next gate of that round to keep
# off), and every row here is a round of its own.
seq_set() { rm -f "$SC_TMP_BASE/smart-compact-round" "$SC_TMP_BASE/smart-compact-round.lock"; printf '%s\n' "$@" > "$STUB_SEQ"; }
# helper_calls: the helper's gate questions, one per line ("" = no --exclude)
helper_calls() { grep '^helper ' "$FAKE_LOG" | grep -v -e '^helper accounts' -e '^helper planned' | sed 's/^helper //'; }
# planned_calls: the helper's `planned` questions, one per line
planned_calls() { grep '^helper planned' "$FAKE_LOG" | sed 's/^helper //'; }
# acct <num> [active 0|1]: one `accounts` line
acct() { printf '%s k%s %s 1 0 0 0 0 - -' "$1" "$1" "${2:-1}"; }
# run_gate [abort_fn] [defer]: runs __gate in a fresh bash, prints "rc=<n> secs=<n>" and keeps stderr in $T/err
run_gate() {
  local s e rc
  s=$(date +%s.%N)
  bash -c '. "$1"; __HELPER_PATH="$2"; __gate "${3:-}" "${4:-}"; echo "rc=$?"' _ "$T/smart-compact-common.sh" "$T/hwap-helper.sh" "${1:-}" "${2:-}" 2>"$T/err" >"$T/out"
  e=$(date +%s.%N)
  rc="$(grep -o 'rc=[0-9]*' "$T/out")"
  printf '%s secs=%s' "$rc" "$(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.1f", b-a}')"
}
secs_between() { awk -v v="${1##*secs=}" -v lo="$2" -v hi="$3" 'BEGIN{exit !(v>=lo && v<=hi)}'; }

# ---- a stub screen that only records its calls: smart compact never runs screen ----
mkdir -p "$T/scrstub"
printf '#!/usr/bin/env bash\nprintf "screen %%s\\n" "$*" >> "$SCR_LOG"\n' > "$T/scrstub/screen"
chmod +x "$T/scrstub/screen"
iso_guard "$T/scrstub:$PATH" "$T/scrstub"
export SCR_LOG="$T/scr.log"; : > "$SCR_LOG"

# ---- sourcing the library ----
out="$(bash -c 'set -u; . "$1"; declare -F __field >/dev/null && echo has_field; echo "${SMART_COMPACT_WARN_UNITS}/${SMART_COMPACT_ARM_UNITS}/${SMART_COMPACT_CANCEL_UNITS}/${SMART_COMPACT_MARKER}/${SMART_COMPACT_RATE_SAMPLES}/${SMART_COMPACT_HISTORY_PER_ACCOUNT}/${SMART_COMPACT_SENT_TTL_SEC}/${SMART_COMPACT_COMPACT_TTL_SEC}/${SMART_COMPACT_STOPPED_TTL_SEC}/${SMART_COMPACT_CONTINUE_TEXT}"' _ "$T/hooks/smart-compact-planned.sh" 2>&1)"
[ "$out" = '2/1/4/[[STOP_FOR_COMPACT]]/5/20/120/900/80/繼續' ] && pass source "set -u: no __field, constants defined, no output" || bad source "constants" "$out"
src_out="$(bash -c 'set -u; . "$1"' _ "$T/smart-compact-common.sh" 2>&1 </dev/null)"
[ -z "$src_out" ] && pass source-quiet "sourcing prints nothing" || bad source-quiet "output" "$src_out"
for v in PAUSE SUBAGENT_PAUSE PLANNED_COMPACT CANCEL; do
  txt="$(bash -c '. "$1"; n=SMART_COMPACT_'$v'_TEXT; printf %s "${!n}"' _ "$T/hooks/smart-compact-planned.sh")"
  [ -n "$txt" ] && pass "text-$v" "defined ($(printf %s "$txt" | wc -c) bytes)" || bad "text-$v" "empty" ""
done
pause="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_PAUSE_TEXT"' _ "$T/hooks/smart-compact-planned.sh")"
case "$pause" in *'`[[STOP_FOR_COMPACT]]`'*'`/loop`執行中'*) pass text-pause-ticks "backticks kept verbatim" ;; *) bad text-pause-ticks "ticks" "$pause" ;; esac
case "$pause" in *'等正在跑的 subagent 與背景指令做完'*'做到一半的單位先做完'*'列到一半就先列完'*'不要再派新的'*'不要開始下一個單位'*'`[[STOP_FOR_COMPACT]]`'*'叫醒'*'`[[STOP_FOR_COMPACT]]`'*'直到系統壓縮對話或叫你繼續為止。'*) pass text-pause-units "wait, nothing new, the marker, the marker after a wake-up" ;; *) bad text-pause-units "wait, nothing new, the marker, the marker after a wake-up" "$pause" ;; esac
case "$pause" in *'不要開始下一個單位'*'單位之間收到停下的指示'*'先不要叫它接著做'*'壓縮完'*'不用停下了'*'叫你繼續'*'`SendMessage`'*'同一個 subagent'*'`[[STOP_FOR_COMPACT]]`'*) pass text-pause-subagent "a subagent that stopped is resumed only later, the same one" ;; *) bad text-pause-subagent "a subagent that stopped is resumed only later, the same one" "$pause" ;; esac
case "$pause" in *'收到系統送的「繼續」之後'*'停在一半的 subagent'*'進度檔裡有不用等使用者回答的單位或 ticket'*'接著做'*'剩下的都在等使用者回答'*'繼續停著'*'列出還沒回答的問題'*) pass text-pause-continue "what to go on with after 繼續, and when to stay stopped" ;; *) bad text-pause-continue "what to go on with after 繼續, and when to stay stopped" "$pause" ;; esac
sub="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_SUBAGENT_PAUSE_TEXT"' _ "$T/hooks/smart-compact-planned.sh")"
case "$sub" in *'不要開始下一個單位'*'不要再派 subagent'*'做到哪裡'*'還剩哪些單位'*'沒 commit 的改動'*'不需要為了停下而 commit'*'暫停'*'`SendMessage`'*'同一個 subagent'*) pass text-subagent-stop "stop between units, report, resumed by the same id" ;; *) bad text-subagent-stop "stop between units, report, resumed by the same id" "$sub" ;; esac
# (the marker only counts in the main agent's message)
case "$sub" in *STOP_FOR_COMPACT*) bad text-subagent-no-marker "no marker asked of a subagent" "$sub" ;; *) pass text-subagent-no-marker "no marker asked of a subagent" ;; esac
cancel="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_CANCEL_TEXT"' _ "$T/hooks/smart-compact-planned.sh")"
case "$cancel" in *'不需要停下了'*'即使你沒收到過暫停要求'*'subagent'*'`SendMessage`'*'同一個接著做'*'之後才回報停下的也一樣'*) pass text-cancel-subagent "stopped subagents are resumed, also without a pause ever heard" ;; *) bad text-cancel-subagent "stopped subagents are resumed, also without a pause ever heard" "$cancel" ;; esac
ctext="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_PLANNED_COMPACT_TEXT"' _ "$T/hooks/smart-compact-planned.sh")"
case "$ctext" in *'待接續subagent'*'名稱/id'*'停在哪'*'剩哪些單位'*'待接續的用SendMessage叫同一個'*) pass text-compact-stopped "the summary keeps which subagent stopped and where" ;; *) bad text-compact-stopped "the summary keeps which subagent stopped and where" "$ctext" ;; esac
forced="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_FORCED_COMPACT_TEXT"' _ "$T/hooks/smart-compact-forced.sh")"
case "$forced" in *'待接續subagent'*'名稱/id'*'停在哪'*'剩哪些單位'*'待接續的用SendMessage叫同一個'*) pass text-compact-stopped-forced "a forced compact over a planned stop keeps the subagent too" ;; *) bad text-compact-stopped-forced "a forced compact over a planned stop keeps the subagent too" "$forced" ;; esac
case "$ctext" in *'使用者不在'*'發現與結果'*'使用者回的問題'*'在跑的subagent/shell'*) pass text-compact-background-planned "results, background work and open questions are kept in the summary" ;; *) bad text-compact-background-planned "results, background work and open questions are kept in the summary" "$ctext" ;; esac
case "$forced" in *'做到哪、下一步'*'使用者回的問題'*'在跑的subagent/shell'*) pass text-compact-background-forced "the work at hand, background work and open questions are kept in the summary" ;; *) bad text-compact-background-forced "the work at hand, background work and open questions are kept in the summary" "$forced" ;; esac
case "$ctext" in *'compact後先讀進度檔再接著做'*'不用先回報。') pass text-compact-progress "the progress file first, then on with the work" ;; *) bad text-compact-progress "the progress file first, then on with the work" "$ctext" ;; esac
case "$ctext|$forced" in *'compact後先讀進度檔再接著做，要等使用者回答的先不要做'*'|'*'compact後接著做，要等使用者回答的先不要做'*) pass text-compact-unanswered "what waits for the user's answer is not started after the compact" ;; *) bad text-compact-unanswered "what waits for the user's answer is not started after the compact" "$ctext|$forced" ;; esac
nudge="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_NUDGE_COMPACT_TEXT"' _ "$T/smart-compact-common.sh")"
case "$nudge" in *'若有待接續 subagent'*'名稱/id'*'停在哪'*'剩哪些單位'*) pass text-compact-stopped-nudge "a nudge's compact keeps a stopped subagent too, if there is one" ;; *) bad text-compact-stopped-nudge "a nudge's compact keeps a stopped subagent too, if there is one" "$nudge" ;; esac
case "$nudge" in *接著做*|*SendMessage*) bad text-compact-nudge-stays "a nudge's compact does not set the session going" "$nudge" ;; *) pass text-compact-nudge-stays "a nudge's compact does not set the session going" ;; esac
case "$ctext$forced" in *' '*) bad text-compact-no-spaces "the planned and forced /compact texts have no space" "$ctext|$forced" ;; *) pass text-compact-no-spaces "the planned and forced /compact texts have no space" ;; esac
# The /compact texts of the planned flow, the forced flow and a nudge are typed into Claude Code's input box, and Enter is pressed only
# while the box shows all of the text: one the box cannot hold is never sent. At these widths in terminal columns all
# fit an 80x24 window with the role's statusline; measure that again before raising them. The box wraps at spaces only,
# so a rewording within these widths can still need more rows: measure then too.
cols() { python3 -c 'import sys, unicodedata; print(sum(1 + (unicodedata.east_asian_width(c) in "WF") for c in sys.argv[1]))' "$1"; }
for w in "planned 221 $ctext" "forced 201 $forced" "nudge 165 $nudge"; do
  read -r name max text <<< "$w"
  n="$(cols "$text")"
  [ "$n" -ge 1 ] && [ "$n" -le "$max" ] && pass "text-compact-width-$name" "$n columns, at most $max" || bad "text-compact-width-$name" "at most $max columns" "$n"
done
[ "$(bash -c '. "$1"; printf %s "$__HELPER_PATH"' _ "$T/smart-compact-common.sh")" = "$T/hwap-helper.sh" ] \
  && pass helper-path "default __HELPER_PATH sits next to the library" || bad helper-path "default" ""

texts="$(bash -c '. "$1"; for v in ${!SMART_COMPACT_*}; do printf "%s=%s\n" "$v" "${!v}"; done' _ "$T/hooks/smart-compact-planned.sh" | grep -E '^SMART_COMPACT_[A-Z_]*(TEXT|REPLY)')"
g="$(grep -w task <<<"$texts")"
case "$texts" in *SMART_COMPACT_PAUSE_TEXT=*) ;; *) g="no text was read" ;; esac
[ -z "$g" ] && pass text-no-task "no text calls a unit a task" || bad text-no-task "no text calls a unit a task" "$g"

# ---- __gate ----
NOW=$(date +%s)
: > "$FAKE_LOG"
seq_set ok
r="$(run_gate)"; [ "$r" = "rc=0 secs=${r##*secs=}" ] && secs_between "$r" 0 0.9 && pass gate-ok "ok -> rc 0 without sleeping" || bad gate-ok "ok" "$r"

seq_set "wait $((NOW + 2)) $((NOW + 1))" ok
r="$(run_gate)"; case "$r" in rc=0*) secs_between "$r" 1.0 3.5 && pass gate-wait "wait then ok -> rc 0 after ~2 s ($r)" || bad gate-wait "timing" "$r" ;; *) bad gate-wait "rc" "$r" ;; esac
[ -e "$SC_TMP_BASE/hwap-hold-until" ] && bad gate-hold-cleared "hold file left behind" "" || pass gate-hold-cleared "hold file removed when the gate finishes"

: > "$FAKE_LOG"
seq_set "switch 3" "switch 3" ok
r="$(STUB_ACCOUNTS="$(acct 3)" run_gate)"; case "$r" in rc=0*) grep -qx 'cswap switch 3' "$FAKE_LOG" && pass gate-switch "switch 3 -> cswap switch 3, then rc 0" || bad gate-switch "no switch logged" "$(cat "$FAKE_LOG")" ;; *) bad gate-switch "rc" "$r" ;; esac

seq_set "error:x"
r="$(run_gate)"; case "$r" in rc=3*) grep -q 'cswap check failed (x)' "$T/err" && pass gate-error "error:x -> rc 3 + stderr message" || bad gate-error "stderr" "$(cat "$T/err")" ;; *) bad gate-error "rc" "$r" ;; esac

NOW=$(date +%s)
abort_once() { return 1; }
export -f abort_once
seq_set "wait $((NOW + 300)) $((NOW + 299))"
r="$(run_gate abort_once)"; case "$r" in rc=4*) secs_between "$r" 0 1.0 && pass gate-abort "abort fn failing -> rc 4 within 1 s" || bad gate-abort "timing" "$r" ;; *) bad gate-abort "rc" "$r" ;; esac
[ -e "$SC_TMP_BASE/hwap-hold-until" ] && bad gate-abort-hold "hold file left behind" "" || pass gate-abort-hold "hold file removed on abort"

# abort fn that keeps saying yes does not stop a normal wait. <resume> is 3 s out, so even when a
# second boundary passes before the gate reads the clock it still sleeps (a 1 s margin would let
# the gate skip the sleep and the abort_fn call this row is about); the row checks that it
# really slept: abort_fn consulted, the trailing ok consumed, the helper asked twice.
abort_never() { echo called >> "$FAKE_LOG.abort"; return 0; }
export -f abort_never
: > "$FAKE_LOG"; rm -f "$FAKE_LOG.abort"
NOW=$(date +%s); seq_set "wait $((NOW + 3)) $((NOW + 2))" ok
r="$(run_gate abort_never)"
if [ "${r%% *}" = rc=0 ] && secs_between "$r" 0.9 4 && [ "$(cat "$FAKE_LOG.abort" 2>/dev/null | wc -l)" = 1 ] \
   && [ ! -s "$STUB_SEQ" ] && [ "$(helper_calls | wc -l)" = 2 ]; then
  pass gate-abort-ok "abort fn returning 0 lets the gate finish: consulted once, slept, helper asked twice ($r)"
else bad gate-abort-ok "rc/timing/abort calls" "$r | abort calls: $(cat "$FAKE_LOG.abort" 2>/dev/null | wc -l) | $(cat "$FAKE_LOG")"; fi

# SIGTERM during a long wait ends a subshell with a TERM trap at once
NOW=$(date +%s); seq_set "wait $((NOW + 300)) $((NOW + 299))"
( . "$T/smart-compact-common.sh"; __HELPER_PATH="$T/hwap-helper.sh"; trap 'exit 0' TERM; __gate; exit 9 ) >/dev/null 2>&1 &
pid=$!
sleep 0.7
spid="$(pgrep -P "$pid" sleep)"  # the orphaned sleep, cleaned up below
s=$(date +%s.%N); kill -TERM "$pid"; wait "$pid"; rc=$?; e=$(date +%s.%N)
d="$(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.1f", b-a}')"
[ "$rc" = 0 ] && awk -v d="$d" 'BEGIN{exit !(d<=1.0)}' && pass gate-sigterm "TERM during a 300 s wait ended it in ${d}s" || bad gate-sigterm "rc=$rc after ${d}s" ""
[ -n "$spid" ] && kill "$spid" 2>/dev/null

# A wait whose <reset> is 0 (no account has a known reset) is slept to <resume>,
# not capped at 2 minutes: the sleep subprocess is asked to sleep about 300 s.
NOW=$(date +%s); seq_set "wait $((NOW + 300)) 0"
( . "$T/smart-compact-common.sh"; __HELPER_PATH="$T/hwap-helper.sh"; trap 'exit 0' TERM; __gate; exit 9 ) >/dev/null 2>&1 &
pid=$!
sleep 0.7
spid="$(pgrep -P "$pid" sleep)"
sarg="$(tr '\0' ' ' < "/proc/$spid/cmdline" 2>/dev/null)"; sarg="${sarg#sleep }"; sarg="${sarg% }"
[[ "$sarg" =~ ^[0-9]+$ ]] && [ "$sarg" -ge 290 ] && [ "$sarg" -le 300 ] \
  && pass gate-unknown-reset-sleep "wait <now+300> 0 -> sleep $sarg, not capped at 120" || bad gate-unknown-reset-sleep "sleep 290..300" "'$sarg'"
s=$(date +%s.%N); kill -TERM "$pid"; wait "$pid"; rc=$?; e=$(date +%s.%N)
d="$(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.1f", b-a}')"
[ "$rc" = 0 ] && awk -v d="$d" 'BEGIN{exit !(d<=1.0)}' && pass gate-unknown-reset-sigterm "TERM during an unknown-reset wait ended it in ${d}s" || bad gate-unknown-reset-sigterm "rc=$rc after ${d}s" ""
[ -n "$spid" ] && kill "$spid" 2>/dev/null
# a known reset is still capped at 2 minutes
NOW=$(date +%s); seq_set "wait $((NOW + 300)) $((NOW + 180))"
( . "$T/smart-compact-common.sh"; __HELPER_PATH="$T/hwap-helper.sh"; trap 'exit 0' TERM; __gate; exit 9 ) >/dev/null 2>&1 &
pid=$!
sleep 0.7
spid="$(pgrep -P "$pid" sleep)"
sarg="$(tr '\0' ' ' < "/proc/$spid/cmdline" 2>/dev/null)"; sarg="${sarg#sleep }"; sarg="${sarg% }"
[ "$sarg" = 120 ] && pass gate-known-reset-cap "wait with a known reset keeps the 120 s cap" || bad gate-known-reset-cap "sleep 120" "'$sarg'"
kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
[ -n "$spid" ] && kill "$spid" 2>/dev/null
# wait <now+2> 0, then ok: rc 0 after about 2 s
NOW=$(date +%s); seq_set "wait $((NOW + 2)) 0" ok
r="$(run_gate)"; case "$r" in rc=0*) secs_between "$r" 1.0 3.5 && pass gate-unknown-reset-ok "wait <now+2> 0 then ok -> rc 0 after ~2 s ($r)" || bad gate-unknown-reset-ok "timing" "$r" ;; *) bad gate-unknown-reset-ok "rc" "$r" ;; esac

# ---- __gate: unmanaged login -> cswap add ----
FAILED_AT="$SC_TMP_BASE/cswap-add-failed-at"
add_reset() { rm -f "$FAILED_AT"; : > "$FAKE_LOG"; }

add_reset
seq_set unmanaged ok
r="$(run_gate)"
if [ "${r%% *}" = rc=0 ] && [ "$(grep -c '^cswap add' "$FAKE_LOG")" = 1 ] && ! grep -q '^cswap switch' "$FAKE_LOG" \
   && grep -q 'cswap add' "$T/err" && grep -qi 'not managed' "$T/err" && [ ! -e "$FAILED_AT" ]; then
  pass gate-add-ok "unmanaged then ok, add rc 0 -> one cswap add, rc 0, stderr explains, no failure file"
else bad gate-add-ok "add/rc/stderr/file" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

add_reset
seq_set unmanaged "switch 3" "switch 3"
r="$(run_gate)"
if [ "${r%% *}" = rc=0 ] && [ "$(grep '^cswap' "$FAKE_LOG" | grep -v '^cswap list')" = $'cswap add\ncswap switch 3' ]; then
  pass gate-add-then-switch "unmanaged then switch 3 -> cswap add, then cswap switch 3 (normal rules once managed)"
else bad gate-add-then-switch "order" "$r | $(cat "$FAKE_LOG")"; fi

# the hwap hook's idle path runs the gate with defer: unmanaged, add, then a
# switch is deferred (rc 5), not made
add_reset
seq_set unmanaged "switch 4"
r="$(run_gate "" 1)"
if [ "${r%% *}" = rc=5 ] && grep -q '^cswap add' "$FAKE_LOG" && ! grep -q '^cswap switch' "$FAKE_LOG"; then
  pass gate-add-then-defer "unmanaged then switch 4 with defer -> cswap add, rc 5, no cswap switch"
else bad gate-add-then-defer "rc/log" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

add_reset
seq_set unmanaged
r="$(STUB_ADD_RC=1 run_gate)"
if [ "${r%% *}" = rc=0 ] && grep -q 'cswap add' "$T/err" && grep -q 'rc=1' "$T/err" && [ -s "$FAILED_AT" ] \
   && ! grep -q '^cswap switch' "$FAKE_LOG" && [ "$(grep -c '^cswap add' "$FAKE_LOG")" = 1 ]; then
  pass gate-add-fail "add rc 1 -> rc 0 (not blocked), stderr names cswap add and rc, failure file written, no switch"
else bad gate-add-fail "rc/stderr/file" "$r | $(cat "$T/err") | $(cat "$FAKE_LOG")"; fi
case "$(cat "$FAILED_AT" 2>/dev/null)" in ''|*[!0-9]*) bad gate-add-fail-file "an epoch" "$(cat "$FAILED_AT" 2>/dev/null)" ;; *) pass gate-add-fail-file "failure file holds an epoch" ;; esac

# Within the retry window: no add, no message. Past it: add again.
add_reset
echo $(( $(date +%s) - 60 )) > "$FAILED_AT"
seq_set unmanaged
r="$(run_gate)"
if [ "${r%% *}" = rc=0 ] && ! grep -q '^cswap add' "$FAKE_LOG" && [ ! -s "$T/err" ]; then
  pass gate-add-backoff "failure 60 s ago -> no cswap add, rc 0, silent"
else bad gate-add-backoff "ran or spoke" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi
add_reset
echo $(( $(date +%s) - 601 )) > "$FAILED_AT"
seq_set unmanaged ok
r="$(run_gate)"
if [ "${r%% *}" = rc=0 ] && grep -q '^cswap add' "$FAKE_LOG" && [ ! -e "$FAILED_AT" ]; then
  pass gate-add-retry-after-window "failure 601 s ago -> cswap add runs again and the success clears the file"
else bad gate-add-retry-after-window "did not retry" "$r | $(cat "$FAKE_LOG")"; fi

# add succeeds but the helper still says unmanaged: one add, then let through
add_reset
seq_set unmanaged unmanaged unmanaged
r="$(run_gate)"
if [ "${r%% *}" = rc=0 ] && [ "$(grep -c '^cswap add' "$FAKE_LOG")" = 1 ] && [ -s "$FAILED_AT" ] && grep -q 'still' "$T/err" \
   && secs_between "$r" 0 2; then
  pass gate-add-still-unmanaged "add rc 0 but helper still unmanaged -> only one add, rc 0, notice, failure recorded"
else bad gate-add-still-unmanaged "loop or no record" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

# a hung cswap add is cut off by CSWAP_ADD_TIMEOUT_SEC
add_reset
seq_set unmanaged
r="$(CSWAP_ADD_TIMEOUT_SEC=1 STUB_ADD_SLEEP=5 run_gate)"
if [ "${r%% *}" = rc=0 ] && secs_between "$r" 0.8 2.5 && grep -qi 'timeout' "$T/err" && [ -s "$FAILED_AT" ]; then
  pass gate-add-timeout "hung add + timeout 1 -> rc 0 after ~1 s, stderr says timeout, failure recorded ($r)"
else bad gate-add-timeout "timing/stderr" "$r | $(cat "$T/err")"; fi

# a cswap add that ignores TERM is KILLed CSWAP_KILL_AFTER_SEC after the
# TERM. The fake lives 8 s on its own, so a gate without the kill-after takes
# about 8 s and fails the bound (never hangs the suite).
add_reset
seq_set unmanaged
r="$(CSWAP_ADD_TIMEOUT_SEC=1 CSWAP_KILL_AFTER_SEC=1 STUB_ADD_SLEEP=8 STUB_ADD_IGNORE_TERM=1 run_gate)"
if [ "${r%% *}" = rc=0 ] && secs_between "$r" 1.5 4 && grep -qi 'timeout' "$T/err" && [ -s "$FAILED_AT" ]; then
  pass gate-add-ignore-term "add ignoring TERM + timeout 1, kill-after 1 -> rc 0 after ~2 s, stderr says timeout, failure recorded ($r)"
else bad gate-add-ignore-term "timing/stderr (a gate without kill-after takes ~8 s)" "$r | $(cat "$T/err")"; fi

# no `timeout` command on PATH: add still runs (without a limit)
NOTO="$T/notimeout"; mkdir -p "$NOTO"
for c in env bash date id mkdir mktemp mv rm sleep dirname head sed cat; do ln -sf "$(command -v "$c")" "$NOTO/$c"; done
NOTO_PATH="$NOTO:$TESTS_DIR/fakes"
iso_guard "$NOTO_PATH" "$NOTO"
PATH="$NOTO_PATH" command -v timeout >/dev/null 2>&1 && bad gate-add-no-timeout-setup "timeout still reachable" ""
add_reset
seq_set unmanaged ok
PATH="$NOTO_PATH" "$(command -v bash)" -c '. "$1"; __HELPER_PATH="$2"; __gate; echo "rc=$?"' _ "$T/smart-compact-common.sh" "$T/hwap-helper.sh" >"$T/out" 2>"$T/err"
if grep -qx 'rc=0' "$T/out" && grep -q '^cswap add' "$FAKE_LOG" && [ ! -e "$FAILED_AT" ]; then
  pass gate-add-no-timeout "no timeout command on PATH -> cswap add still runs and succeeds"
else bad gate-add-no-timeout "not added" "$(cat "$T/out") | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

# unmanaged after an earlier wait: the stale hold must not make the gate sleep
# again (a fake sleep, first on PATH, logs its arguments and returns at once)
FS="$T/fakesleep"; mkdir -p "$FS"
# Past 5 calls it kills the gate, so a gate that loops on stale state fails the row instead of spinning.
cat > "$FS/sleep" <<'SLP'
#!/usr/bin/env bash
echo "$*" >> "$SLEEP_LOG"
[ "$(wc -l < "$SLEEP_LOG")" -ge 5 ] && kill -9 "$PPID"
exit 0
SLP
chmod +x "$FS/sleep"
export SLEEP_LOG="$T/sleep.log"
for variant in ok fail; do
  add_reset; : > "$SLEEP_LOG"
  NOW=$(date +%s)
  # <resume> is in the future, <reset> already passed: the buffer after a reset
  seq_set "wait $((NOW + 300)) $((NOW - 5))" unmanaged ok
  if [ "$variant" = fail ]; then rc_add=1; else rc_add=0; fi
  r="$(PATH="$FS:$PATH" STUB_ADD_RC=$rc_add run_gate)"
  if [ "${r%% *}" = rc=0 ] && [ "$(wc -l < "$SLEEP_LOG")" = 1 ] && [ ! -e "$SC_TMP_BASE/hwap-hold-until" ]; then
    pass "gate-unmanaged-clears-hold-$variant" "wait, then unmanaged (add rc $rc_add) -> the stale hold is dropped: one sleep only, no hold file"
  else bad "gate-unmanaged-clears-hold-$variant" "slept again or hold left" "$r | sleeps: $(cat "$SLEEP_LOG") | $(ls "$SC_TMP_BASE")"; fi
done

# ---- __gate: switch confirmation and the failed list ----
# `accounts` (what __switch_to reads back) comes from $STUB_ACCOUNTS; $STUB_SWITCH_RC_<n> makes
# `cswap switch <n>` fail.
n_switch() { grep -c '^cswap switch' "$FAKE_LOG"; }

# switch 3 fails (rc 1), the helper then names 4 (confirmed): both switched once, the
# second question excludes 3, no "did not take effect", no 30 s sleep
: > "$FAKE_LOG"
seq_set "switch 3" "switch 3" "switch 4" "switch 4" ok
r="$(STUB_SWITCH_RC_3=1 STUB_ACCOUNTS="$(acct 4)" run_gate)"
if [ "${r%% *}" = rc=0 ] && [ "$(grep '^cswap switch' "$FAKE_LOG")" = $'cswap switch 3\ncswap switch 4' ] && secs_between "$r" 0 1 \
   && [ "$(helper_calls)" = $'\n\n--exclude 3\n--exclude 3\n--exclude 3' ] && ! grep -q 'did not take effect' "$T/err" && grep -q 'account 3 failed' "$T/err"; then
  pass gate-switch-fail-next "switch 3 fails, switch 4 confirmed -> each switched once, --exclude 3 after the failure, rc 0 in under 1 s, no 'did not take effect'"
else bad gate-switch-fail-next "log/err/timing" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

# switch 3 exits 1 although `accounts` shows 3 active (the switch took, the exit code says
# otherwise): still a failure, so the next question excludes 3 (pins the exit-code check
# apart from the active-account check)
: > "$FAKE_LOG"
seq_set "switch 3" "switch 3" ok
r="$(STUB_SWITCH_RC_3=1 STUB_ACCOUNTS="$(acct 3)" run_gate)"
if [ "${r%% *}" = rc=0 ] && [ "$(n_switch)" = 1 ] && [ "$(helper_calls)" = $'\n\n--exclude 3' ] && grep -q 'account 3 failed' "$T/err"; then
  pass gate-switch-nonzero-exit "switch 3 exits 1 but accounts shows 3 active -> counted as failed, next question has --exclude 3"
else bad gate-switch-nonzero-exit "log/err" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

# switch 3 exits 0 but cswap still has account 1 active: a failure, excluded from then on
: > "$FAKE_LOG"
seq_set "switch 3" "switch 3" ok
r="$(STUB_ACCOUNTS="$(acct 1 1)"$'\n'"$(acct 3 0)" run_gate)"
if [ "${r%% *}" = rc=0 ] && [ "$(n_switch)" = 1 ] && [ "$(helper_calls)" = $'\n\n--exclude 3' ] && grep -q 'account 3 failed' "$T/err"; then
  pass gate-switch-unconfirmed "switch 3 rc 0 but account 1 stays active -> counted as failed, next question has --exclude 3"
else bad gate-switch-unconfirmed "log/err" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

# no active account in `accounts` (or an error): not confirmed either
: > "$FAKE_LOG"
seq_set "switch 3" "switch 3" ok
r="$(STUB_ACCOUNTS="error:cswap_list_failed" run_gate)"
[ "${r%% *}" = rc=0 ] && [ "$(helper_calls)" = $'\n\n--exclude 3' ] \
  && pass gate-switch-unconfirmed-error "accounts answers an error -> not confirmed, --exclude 3" || bad gate-switch-unconfirmed-error "log" "$r | $(cat "$FAKE_LOG")"

# confirmed, then the helper names 3 again: "did not take effect", no second cswap switch 3, no
# sleep, then the question excludes 3
: > "$FAKE_LOG"
seq_set "switch 3" "switch 3" "switch 3" "switch 3" ok
r="$(STUB_ACCOUNTS="$(acct 3)" run_gate)"
if [ "${r%% *}" = rc=0 ] && [ "$(n_switch)" = 1 ] && grep -q 'switching to account 3 did not take effect' "$T/err" \
   && [ "$(helper_calls)" = $'\n\n\n\n--exclude 3' ] && secs_between "$r" 0 1; then
  pass gate-switch-same-target "confirmed switch 3 then switch 3 again -> 'did not take effect', one cswap switch 3, then --exclude 3, no 30 s sleep"
else bad gate-switch-same-target "log/err/timing" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

# confirmed switch 3, then the helper names a DIFFERENT account 4 (its target changed, e.g. a
# fresher account appeared): that is a new switch, not "did not take effect", and it is
# confirmed on its own. The stub's `accounts` shows both as active so each confirmation passes.
: > "$FAKE_LOG"
seq_set "switch 3" "switch 3" "switch 4" "switch 4" ok
r="$(STUB_ACCOUNTS="$(acct 3)"$'\n'"$(acct 4)" run_gate)"
if [ "${r%% *}" = rc=0 ] && [ "$(grep '^cswap switch' "$FAKE_LOG")" = $'cswap switch 3\ncswap switch 4' ] \
   && ! grep -q 'did not take effect' "$T/err" && [ ! -s "$T/err" ] && [ "$(helper_calls | wc -l)" = 5 ] \
   && ! helper_calls | grep -q -e '--exclude' && secs_between "$r" 0 1; then
  pass gate-switch-new-target "confirmed switch 3, then switch 4 (a different account) -> both switched once, no 'did not take effect', rc 0 in under 1 s"
else bad gate-switch-new-target "rc/log/err/timing" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

# every candidate fails: the helper (told --exclude 3) answers wait, the gate sleeps that out.
# <resume> is 3 s out, so a second boundary passing before the gate reads the clock (the failed
# switch itself takes time) still leaves a sleep to wait out; the row checks it happened: the
# trailing ok consumed and the helper asked three times (first, after the failure, after the sleep).
: > "$FAKE_LOG"
NOW=$(date +%s); seq_set "switch 3" "switch 3" "wait $((NOW + 3)) $((NOW + 2))" ok
r="$(STUB_SWITCH_RC=1 STUB_ACCOUNTS="$(acct 1)" run_gate)"
if [ "${r%% *}" = rc=0 ] && [ "$(n_switch)" = 1 ] && [ "$(helper_calls | sed -n 3p)" = '--exclude 3' ] && secs_between "$r" 0.9 4.5 \
   && [ ! -s "$STUB_SEQ" ] && [ "$(helper_calls | wc -l)" = 4 ]; then
  pass gate-switch-all-failed "switch 3 fails, helper answers wait, then ok -> rc 0 after the sleep, no extra switch ($r)"
else bad gate-switch-all-failed "log/timing" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

# a helper that keeps naming an excluded account is not obeyed forever
: > "$FAKE_LOG"
seq_set "switch 3" "switch 3" "switch 3" "switch 3"
r="$(STUB_SWITCH_RC=1 run_gate)"
if [ "${r%% *}" = rc=3 ] && [ "$(n_switch)" = 1 ] && secs_between "$r" 0 1 && grep -q 'named account 3 again' "$T/err"; then
  pass gate-switch-excluded-again "helper names 3 again after it failed -> one switch only, rc 3 with a message"
else bad gate-switch-excluded-again "rc/log" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

# the first `cswap switch` is slow and fails, and during it the caller's abort_fn starts
# saying stop (the user took over, or Claude exited): the helper then names account 4, but
# nothing more is switched, since a machine-wide switch must not outlive the wait. abort_fn
# goes false once a `cswap switch` has been logged.
: > "$FAKE_LOG"
abort_after_switch() { ! grep -q '^cswap switch' "$FAKE_LOG"; }
export -f abort_after_switch
seq_set "switch 3" "switch 3" "switch 4" "switch 4" ok
r="$(STUB_SWITCH_SLEEP=1 STUB_SWITCH_RC=1 STUB_ACCOUNTS="$(acct 4)" run_gate abort_after_switch)"
if [ "${r%% *}" = rc=4 ] && [ "$(grep '^cswap switch' "$FAKE_LOG")" = 'cswap switch 3' ] && secs_between "$r" 0.8 3 \
   && [ ! -e "$SC_TMP_BASE/hwap-hold-until" ]; then
  pass gate-switch-abort-after-fail "slow failed switch 3, abort_fn then says stop, helper names 4 -> rc 4, no second cswap switch ($r)"
else bad gate-switch-abort-after-fail "rc/log" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

# a hung cswap switch is cut off by CSWAP_SWITCH_TIMEOUT_SEC and counts as failed
: > "$FAKE_LOG"
seq_set "switch 3" "switch 3" ok
r="$(CSWAP_SWITCH_TIMEOUT_SEC=1 STUB_SWITCH_SLEEP=5 STUB_ACCOUNTS="$(acct 3)" run_gate)"
if [ "${r%% *}" = rc=0 ] && secs_between "$r" 0.8 2.5 && [ "$(helper_calls)" = $'\n\n--exclude 3' ]; then
  pass gate-switch-timeout "hung switch + timeout 1 -> failed after ~1 s even though accounts says 3 ($r)"
else bad gate-switch-timeout "timing/log" "$r | $(cat "$FAKE_LOG")"; fi
# ... and one that ignores TERM is KILLed CSWAP_KILL_AFTER_SEC later
: > "$FAKE_LOG"
seq_set "switch 3" "switch 3" ok
r="$(CSWAP_SWITCH_TIMEOUT_SEC=1 CSWAP_KILL_AFTER_SEC=1 STUB_SWITCH_SLEEP=8 STUB_SWITCH_IGNORE_TERM=1 STUB_ACCOUNTS="$(acct 3)" run_gate)"
if [ "${r%% *}" = rc=0 ] && secs_between "$r" 1.5 4 && [ "$(helper_calls)" = $'\n\n--exclude 3' ]; then
  pass gate-switch-ignore-term "switch ignoring TERM + timeout 1, kill-after 1 -> failed after ~2 s ($r)"
else bad gate-switch-ignore-term "timing/log (without kill-after ~8 s)" "$r | $(cat "$FAKE_LOG")"; fi

# SIGTERM while `cswap switch` runs (the fake sleeps 5 s) or while the helper hangs ends the gate at once
# Record the actual sleep PIDs before exec so the orphan (if any) can be waited on.
mkdir -p "$T/orphan-bin"
export ORPHAN_SLEEP_PIDS="$T/orphan-pids" REAL_SLEEP="$(command -v sleep)"
cat > "$T/orphan-bin/sleep" <<'STUB'
#!/usr/bin/env bash
[ "$1" != 5 ] || echo "$$" >> "$ORPHAN_SLEEP_PIDS"
exec "$REAL_SLEEP" "$@"
STUB
chmod +x "$T/orphan-bin/sleep"
ORIGINAL_PATH="$PATH"; export PATH="$T/orphan-bin:$PATH"
for what in switch helper; do
  : > "$FAKE_LOG"; seq_set "switch 3" "switch 3"
  if [ "$what" = switch ]; then export STUB_SWITCH_SLEEP=5; else export STUB_HELPER_SLEEP=5; fi
  ( . "$T/smart-compact-common.sh"; __HELPER_PATH="$T/hwap-helper.sh"; trap 'exit 0' TERM; __gate; exit 9 ) >/dev/null 2>&1 &
  pid=$!
  sleep 0.7
  s=$(date +%s.%N); kill -TERM "$pid"; wait "$pid"; rc=$?; e=$(date +%s.%N)
  d="$(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.1f", b-a}')"
  unset STUB_SWITCH_SLEEP STUB_HELPER_SLEEP
  [ "$rc" = 0 ] && awk -v d="$d" 'BEGIN{exit !(d<=1.0)}' && pass "gate-sigterm-$what" "TERM while the $what hangs (5 s) ended the gate in ${d}s" || bad "gate-sigterm-$what" "rc=$rc after ${d}s" ""
  [ "$what" = helper ] && [ -z "$(find "$SC_TMP_BASE" -name 'hwap-helper-out.*')" ] \
    && pass gate-sigterm-helper-tmp "no temp file left behind after TERM" || { [ "$what" = helper ] && bad gate-sigterm-helper-tmp "left" "$(find "$SC_TMP_BASE" -name 'hwap-helper-out.*')"; }
done
export PATH="$ORIGINAL_PATH"
mapfile -t orphan_pids < "$ORPHAN_SLEEP_PIDS" || { echo "FAIL cleanup: sleep PIDs missing"; exit 1; }
[ "${#orphan_pids[@]}" -ge 2 ] || { echo "FAIL cleanup: expected both sleeps"; exit 1; }
python3 "$TESTS_DIR/lib/wait-processes.py" "${orphan_pids[@]}" || exit 1
unset ORPHAN_SLEEP_PIDS REAL_SLEEP

# defer: no switch and no `accounts` question
: > "$FAKE_LOG"
seq_set "switch 3"
r="$(run_gate "" 1)"
[ "${r%% *}" = rc=5 ] && [ "$(n_switch)" = 0 ] && ! grep -q '^helper accounts' "$FAKE_LOG" \
  && pass gate-switch-defer "defer=1 with switch 3 -> rc 5, no cswap switch" || bad gate-switch-defer "rc/log" "$r | $(cat "$FAKE_LOG")"

# the helper's output file cannot be created (a failing fake mktemp first on PATH): the gate takes its
# error branch, names the cause on stderr, and the helper is never run (not even in the foreground)
BM="$T/badmktemp"; mkdir -p "$BM"; printf '#!/usr/bin/env bash\nexit 1\n' > "$BM/mktemp"; chmod +x "$BM/mktemp"
: > "$FAKE_LOG"; seq_set "switch 3"
r="$(PATH="$BM:$PATH" run_gate)"
if [ "${r%% *}" = rc=3 ] && grep -q 'cswap check failed (helper_tmp_failed)' "$T/err" && ! grep -q '^helper ' "$FAKE_LOG" && [ "$(n_switch)" = 0 ]; then
  pass gate-helper-tmp-failed "mktemp fails -> rc 3, stderr names helper_tmp_failed, the helper never ran, no switch"
else bad gate-helper-tmp-failed "rc/log/err" "$r | $(cat "$FAKE_LOG") | $(cat "$T/err")"; fi

# BusyBox timeout exits 143 (not 124) after a timeout: a fake timeout that always does, first on PATH
BB="$T/bb"; mkdir -p "$BB"; printf '#!/usr/bin/env bash\nexit 143\n' > "$BB/timeout"; chmod +x "$BB/timeout"
rc_info() { PATH="$1:$PATH" bash -c '. "$2"; __run_cswap 3 "$(command -v cswap)" list; rc=$?; echo "rc=$rc timed_out=$__CSWAP_TIMED_OUT"' _ "$1" "$T/smart-compact-common.sh"; }
[ "$(rc_info "$BB")" = "rc=143 timed_out=1" ] && pass run-cswap-busybox "a timeout that exits 143 -> timed out"  || bad run-cswap-busybox "143 under timeout" "$(rc_info "$BB")"
add_reset; seq_set unmanaged
r="$(PATH="$BB:$PATH" run_gate)"
if [ "${r%% *}" = rc=0 ] && grep -qi 'timeout' "$T/err" && grep -q 'rc=143' "$T/err"; then
  pass gate-add-busybox "cswap add under a timeout exiting 143 -> the failure notice says timeout"
else bad gate-add-busybox "stderr" "$r | $(cat "$T/err")"; fi
[ "$(STUB_SWITCH_SLEEP=5 bash -c '. "$1"; __run_cswap 1 "$(command -v cswap)" switch 3; echo "rc=$? timed_out=$__CSWAP_TIMED_OUT"' _ "$T/smart-compact-common.sh")" = "rc=124 timed_out=1" ] \
  && pass run-cswap-timeout "a real timeout -> rc 124, timed out" || bad run-cswap-timeout "real timeout" ""
# no timeout command: a plain cswap that exits 143 is just a failure
[ "$(PATH="$NOTO_PATH" STUB_SWITCH_RC=143 "$(command -v bash)" -c '. "$1"; __run_cswap 3 "$(command -v cswap)" switch 3; echo "rc=$? timed_out=$__CSWAP_TIMED_OUT"' _ "$T/smart-compact-common.sh")" = "rc=143 timed_out=0" ] \
  && pass run-cswap-143-no-timeout "no timeout on PATH, cswap exits 143 -> not a timeout" || bad run-cswap-143-no-timeout "143 without timeout" ""
# a background child is forgotten once it is reaped: __SLEEP_PID (what a signal handler kills) is empty after
# __run_cswap and __helper_run, so a handler that runs later never kills a pid the system may have given to another process
out="$(bash -c '. "$1"; __run_cswap 3 "$(command -v cswap)" list; printf "[%s]" "$__SLEEP_PID"; __HELPER_PATH=true; __helper_run x; printf "[%s]" "$__SLEEP_PID"' _ "$T/smart-compact-common.sh")"
[ "$out" = "[][]" ] && pass sleep-pid-forgotten "after cswap and the helper are reaped, __SLEEP_PID is empty" || bad sleep-pid-forgotten "[][]" "$out"
# a signal held during a switch (__HOLD_SIGNALS) and replayed by __release_signals finds no pid to kill: here the helper
# itself sends the TERM to the shell that runs it, and the replayed handler prints the __SLEEP_PID it would kill
printf '#!/usr/bin/env bash\nkill -TERM "$PPID"; sleep 0.3\n' > "$T/term-parent"; chmod +x "$T/term-parent"
out="$(bash -c '. "$1"; held=0
  on_sig() { if [ "$__HOLD_SIGNALS" = 1 ]; then held=1; return 0; fi; printf "kill [%s]" "${__SLEEP_PID:-}"; }
  replay() { [ "$held" = 0 ] || on_sig; }
  trap on_sig TERM; __ON_SIGNALS_RELEASED=replay __HOLD_SIGNALS=1
  __HELPER_PATH="$2"; __helper_run x; echo " rc=$? held=$held"; __release_signals' _ "$T/smart-compact-common.sh" "$T/term-parent")"
[ "$out" = " rc=0 held=1
kill []" ] && pass sleep-pid-replay-no-stale "the TERM held during the helper is replayed after it with no pid to kill" || bad sleep-pid-replay-no-stale "' rc=0 held=1' then 'kill []'" "$out"
# the same once the pid has gone to another process right after the child was reaped (kill -0 made to answer yes for
# every pid): whether the child was reaped is asked of bash, not of the pid, so __SLEEP_PID is still emptied, and a held
# signal's wait does not spin on a pid that is no longer this shell's child
printf '#!/usr/bin/env bash\nkill -USR1 "$PPID"; sleep 0.3\n' > "$T/usr1-parent"; chmod +x "$T/usr1-parent"
out="$(timeout 10 bash -c '. "$1"; kill() { [ "$1" = -0 ] && return 0; builtin kill "$@"; }
  __HELPER_PATH=true; __helper_run x; printf "[%s]" "$__SLEEP_PID"
  trap : USR1; __HOLD_SIGNALS=1 __HELPER_PATH="$2"; __helper_run x; printf "[%s] rc=%s" "$__SLEEP_PID" "$?"' _ "$T/smart-compact-common.sh" "$T/usr1-parent"; echo " exit=$?")"
[ "$out" = "[][] rc=0 exit=0" ] && pass sleep-pid-reused "a reused pid: __SLEEP_PID emptied, the held wait ends with the child's status" || bad sleep-pid-reused "[][] rc=0 exit=0" "$out"

# ---- __gate defer (hwap's compact-before-switch) ----
: > "$FAKE_LOG"
seq_set "switch 4"
out="$(bash -c '. "$1"; __HELPER_PATH="$2"; __gate "" 1; echo "rc=$?"' _ "$T/smart-compact-common.sh" "$T/hwap-helper.sh" 2>&1)"
[ "$out" = "rc=5" ] && ! grep -q '^cswap switch' "$FAKE_LOG" \
  && pass gate-defer "switch with defer -> rc 5, nothing switched" || bad gate-defer "rc=5" "$out $(cat "$FAKE_LOG")"
seq_set "switch 4" "switch 4"
out="$(STUB_ACCOUNTS="$(acct 4)" bash -c '. "$1"; __HELPER_PATH="$2"; __gate; echo "rc=$?"' _ "$T/smart-compact-common.sh" "$T/hwap-helper.sh" 2>&1)"
[ "$out" = "rc=0" ] && grep -qx 'cswap switch 4' "$FAKE_LOG" \
  && pass gate-no-defer "switch without defer -> switched as before" || bad gate-no-defer "rc=0" "$out $(cat "$FAKE_LOG")"

# ---- __is_handback, __mux_box_text, __mux_cr ----
hb() { bash -c '. "$1"; __is_handback "$2" && echo yes || echo no' _ "$T/smart-compact-common.sh" "$1"; }
[ "$(hb '<agent-message from="a">x</agent-message>')/$(hb '<task-notification>x')/$(hb 'fix <agent-message ')/$(hb '')" = "yes/yes/no/no" ] \
  && pass is-handback "hand-back and shell notice only, at the start" || bad is-handback "yes/yes/no/no" ""
source "$TESTS_DIR/lib/peer-prompts.sh"
[ "$(hb "$PEER_MESSAGE")/$(hb "$PEER_NOTICE")" = "yes/yes" ] \
  && pass is-handback-peer "another session's message and the notice about one sent" || bad is-handback-peer "yes/yes" "$(hb "$PEER_MESSAGE")/$(hb "$PEER_NOTICE")"
got="$(hb "what is this: $PEER_MESSAGE")/$(hb "why did I get $PEER_NOTICE")/$(hb '<cross-session-messages> is a tag?')/$(hb '[Cross-session delivery] is broken')"
[ "$got" = "no/no/no/no" ] \
  && pass is-handback-peer-quoted "a prompt of the user's that only mentions them is the user's" || bad is-handback-peer-quoted "no/no/no/no" "$got"
RULE="$(printf '─%.0s' 1 2 3 4 5 6 7 8 9 10)"
printf 'old\n%s\n❯\xc2\xa0fix the  bug\n  in main.c\n%s\nstatus\n' "$RULE" "$RULE" > "$T/scr"
txt="$(FAKE_SCREEN="$T/scr" bash -c '. "$1"; __mux_box_text S %1' _ "$T/smart-compact-common.sh")"
[ "$txt" = "fixthebuginmain.c" ] && pass box-text "box text without prompt and spaces" || bad box-text "fixthebuginmain.c" "$txt"
: > "$T/scr"
FAKE_SCREEN="$T/scr" bash -c '. "$1"; __mux_box_text S %1' _ "$T/smart-compact-common.sh" >/dev/null \
  && bad box-text-none "fails" "succeeded" || pass box-text-none "no box -> fails"
: > "$FAKE_LOG"
bash -c '. "$1"; __mux_cr tmux S %1; __mux_cr none; echo "rc=$?"' _ "$T/smart-compact-common.sh" > "$T/out"
[ "$(cat "$FAKE_LOG")" = "tmux -S S send-keys -l -t %1 "$'\r' ] && grep -qx 'rc=1' "$T/out" \
  && pass mux-cr "only a CR; no backend -> 1" || bad mux-cr "CR" "$(cat "$FAKE_LOG")"

# ---- the real gate hook, sourcing the library ----
PRE='{"hook_event_name":"PreToolUse","session_id":"s1"}'
seq_set "error:x"
hout="$("$T/hooks/smart-compact.sh" <<<"$PRE" 2>"$T/herr")"; hrc=$?
[ "$hrc" = 1 ] && [ -z "$hout" ] && grep -q 'smart-compact: cswap check failed (x); skipping rate-limit gate for this turn' "$T/herr" \
  && pass hook-error "helper error -> exit 1, same stderr message" || bad hook-error "rc=$hrc" "$(cat "$T/herr")"
seq_set ok
hout="$("$T/hooks/smart-compact.sh" <<<"$PRE" 2>"$T/herr")"; hrc=$?
[ "$hrc" = 0 ] && [ -z "$hout" ] && [ ! -s "$T/herr" ] && pass hook-ok "ok -> exit 0, silent" || bad hook-ok "rc=$hrc" "$(cat "$T/herr")"
mv "$T/common-helpers.sh" "$T/common-helpers.sh.off"
hout="$("$T/hooks/smart-compact.sh" <<<"$PRE" 2>"$T/herr")"; hrc=$?
mv "$T/common-helpers.sh.off" "$T/common-helpers.sh"
[ "$hrc" = 1 ] && grep -qx 'smart-compact: common-helpers.sh not found' "$T/herr" \
  && pass hook-no-lib "missing library -> exit 1 + message" || bad hook-no-lib "rc=$hrc" "$(cat "$T/herr")"

# ---- path helpers ----
ic() { bash -c 'set -u; . "$1"; shift; "$@"' _ "$T/smart-compact-common.sh" "$@"; }
tp="$(ic __translated_path "$HOME/.claude/projects/-home-tim-projects-env-setup/abc.jsonl")"
[ "$tp" = "-home-tim-projects-env-setup" ] && pass translated "transcript path -> project dir name" || bad translated "got" "$tp"
[ -z "$(ic __translated_path '')" ] && pass translated-empty "empty input -> empty" || bad translated-empty "not empty" ""
[ "$(ic __session_dir "/h/projects/-p/abc.jsonl" sid1)" = "$SC_TMP_BASE/-p/sid1" ] \
  && pass session-dir "<base>/<translated>/<sid>" || bad session-dir "got" "$(ic __session_dir "/h/projects/-p/abc.jsonl" sid1)"
[ -z "$(ic __session_dir '' sid1)" ] && [ -z "$(ic __session_dir "/h/projects/-p/abc.jsonl" '')" ] \
  && pass session-dir-empty "empty transcript or sid -> empty" || bad session-dir-empty "not empty" ""
[ ! -e "$SC_TMP_BASE/-p" ] && pass session-dir-nomkdir "prints only, creates nothing" || bad session-dir-nomkdir "created" "$SC_TMP_BASE/-p"

REPO_ROOT="$(cd "$TESTS_DIR/.." && pwd)"
want="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir | sed 's#/\.git$##; s/[^A-Za-z0-9]/-/g')"
[ -n "$want" ] || { echo "cannot compute expected repo key"; exit 2; }
[ "$(ic __repo_key "$REPO_ROOT")" = "$want" ] && pass repo-key-root "this checkout -> $want" || bad repo-key-root "got" "$(ic __repo_key "$REPO_ROOT")"
[ "$(ic __repo_key "$REPO_ROOT/ansible/roles")" = "$want" ] && pass repo-key-subdir "subdirectory -> same key" || bad repo-key-subdir "got" "$(ic __repo_key "$REPO_ROOT/ansible/roles")"

# a throwaway repo with a linked worktree: both give the main repo's key (never touches the real repo)
GR="$T/gitrepo"; GW="$T/gitwt"
git init -q "$GR" && git -C "$GR" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init \
  && git -C "$GR" worktree add -q "$GW" -b wt >/dev/null 2>&1
want_tmp="$(printf '%s' "$GR" | sed 's/[^A-Za-z0-9]/-/g')"
[ "$(ic __repo_key "$GR")" = "$want_tmp" ] && pass repo-key-tmp "temp repo -> its path" || bad repo-key-tmp "got" "$(ic __repo_key "$GR")"
[ "$(ic __repo_key "$GW")" = "$want_tmp" ] && pass repo-key-worktree "linked worktree -> main repo's key" || bad repo-key-worktree "got" "$(ic __repo_key "$GW")"

NG="$T/nogit"; mkdir -p "$NG"
[ -z "$(ic __repo_key "$NG")" ] && pass repo-key-nogit "outside git -> empty" || bad repo-key-nogit "not empty" "$(ic __repo_key "$NG")"
[ -z "$(ic __repo_key '')" ] && pass repo-key-empty "empty dir -> empty" || bad repo-key-empty "not empty" ""
[ "$(ic __project_dir "$GW" "/h/projects/-p/abc.jsonl")" = "$SC_TMP_BASE/$want_tmp" ] \
  && pass project-dir-git "git: <base>/<repo key>" || bad project-dir-git "got" "$(ic __project_dir "$GW" "/h/projects/-p/abc.jsonl")"
[ "$(ic __project_dir "$NG" "/h/projects/-p/abc.jsonl")" = "$SC_TMP_BASE/-p" ] \
  && pass project-dir-nogit "no git: falls back to the translated path" || bad project-dir-nogit "got" "$(ic __project_dir "$NG" "/h/projects/-p/abc.jsonl")"

# ---- the hook's turn stamps ----
sdir="$SC_TMP_BASE/-proj-a/s9"
UPS='{"hook_event_name":"UserPromptSubmit","session_id":"s9","transcript_path":"/h/.claude/projects/-proj-a/s9.jsonl","prompt":"hi"}'
seq_set ok
"$T/hooks/smart-compact.sh" <<<"$UPS" >/dev/null 2>&1
[ -f "$sdir/turn_start" ] && [ ! -e "$SC_TMP_BASE/s9" ] \
  && pass stamp-start "turn_start under <base>/<translated>/<sid>/, not <base>/<sid>/" || bad stamp-start "layout" "$(find "$SC_TMP_BASE" -name 'turn_*' 2>&1)"
"$T/hooks/smart-compact.sh" <<<"${UPS/UserPromptSubmit/Stop}" >/dev/null 2>&1
[ -f "$sdir/turn_stop" ] && pass stamp-stop "turn_stop beside it" || bad stamp-stop "missing" "$(ls "$sdir")"
rm -rf "$SC_TMP_BASE/-proj-a" "$SC_TMP_BASE/s8"
NOTP='{"hook_event_name":"UserPromptSubmit","session_id":"s8","prompt":"hi"}'
seq_set ok
"$T/hooks/smart-compact.sh" <<<"$NOTP" >/dev/null 2>&1
[ -z "$(find "$SC_TMP_BASE" -name 'turn_*')" ] && [ ! -e "$SC_TMP_BASE/s8" ] \
  && pass stamp-no-transcript "no transcript_path -> nothing written" || bad stamp-no-transcript "wrote" "$(find "$SC_TMP_BASE" -name 'turn_*')"

# ---- state file ----
KEYS="phase kind phase_at skip skip_key skip_win skip_resets pause user_compact suppress suppress_key suppress_win suppress_resets suppress_takeover dirty progress progress_done last_record_progress armed_key armed_win armed_resets cheap_obs inputbox_fail pending_inject woken marker_up stop_pending interrupted pc_pid pc_start held ahead box_wait_pid box_wait_start not_resent mux"
DUMP='for k in '"$KEYS"'; do n=SC_$k; printf "%s=%s\n" "$k" "${!n}"; done'
DEFAULTS="$(printf '%s\n' phase=standby kind= phase_at=0 skip=0 skip_key= skip_win= skip_resets=0 pause=0 user_compact=0 suppress=0 suppress_key= suppress_win= suppress_resets=0 suppress_takeover=0 dirty=0 progress= progress_done= last_record_progress= armed_key= armed_win= armed_resets=0 cheap_obs= inputbox_fail=0 pending_inject= woken= marker_up= stop_pending=0 interrupted=0 pc_pid=0 pc_start=0 held=0 ahead=0 box_wait_pid=0 box_wait_start=0 not_resent=0 mux=)"
# sc '<script>': the script runs in a fresh bash with the library sourced under set -u
sc() { bash -c 'set -u; . "$1"; shift; eval "$1"' _ "$T/hooks/smart-compact-planned.sh" "$1"; }

SD="$T/sess/s1"
out="$(sc "SC_phase=armed SC_dirty=7 SC_cheap_obs=old; __state_read '$T/sess/missing'; $DUMP" 2>&1)"
[ "$out" = "$DEFAULTS" ] && pass state-missing "missing file -> every SC_<key> at its default (and stale values reset)" || bad state-missing "got" "$out"
out="$(sc "__state_read ''; $DUMP" 2>&1)"
[ "$out" = "$DEFAULTS" ] && pass state-no-dir "empty session dir -> defaults" || bad state-no-dir "got" "$out"

sc "SC_phase=to-compact SC_phase_at=1700000000 SC_skip=1 SC_skip_key=kk1 SC_skip_win=7d SC_skip_resets=1700000700 SC_pause=1 SC_user_compact=1 SC_suppress=1 SC_suppress_key=sk SC_suppress_win=5h SC_suppress_resets=1700000500 SC_suppress_takeover=1 SC_dirty=3 SC_progress=/a/b/own.tsv SC_progress_done=4 SC_last_record_progress=/a/c/other.tsv SC_armed_key=ak SC_armed_win=7d SC_armed_resets=1700009999 SC_cheap_obs='3 4  5=x' SC_inputbox_fail=2 SC_pending_inject='繼續 now' SC_woken=0a1b-2c SC_marker_up=5461.07 SC_kind=forced SC_stop_pending=1 SC_interrupted=1 SC_pc_pid=4242 SC_pc_start=987654 SC_held=1 SC_ahead=1 SC_box_wait_pid=777 SC_box_wait_start=888 SC_not_resent=1 SC_mux='tmux /s/sock %3'; __state_write '$SD'"
[ -f "$SD/smart-compact-state" ] && [ "$(ls -A "$SD" | wc -l)" = 1 ] && pass state-write "mkdir -p, one file, no temp left behind" || bad state-write "dir" "$(ls -A "$SD" 2>&1)"
want="$(printf '%s\n' phase=to-compact kind=forced phase_at=1700000000 skip=1 skip_key=kk1 skip_win=7d skip_resets=1700000700 pause=1 user_compact=1 suppress=1 suppress_key=sk suppress_win=5h suppress_resets=1700000500 suppress_takeover=1 dirty=3 progress=/a/b/own.tsv progress_done=4 last_record_progress=/a/c/other.tsv armed_key=ak armed_win=7d armed_resets=1700009999 'cheap_obs=3 4  5=x' inputbox_fail=2 'pending_inject=繼續 now' woken=0a1b-2c marker_up=5461.07 stop_pending=1 interrupted=1 pc_pid=4242 pc_start=987654 held=1 ahead=1 box_wait_pid=777 box_wait_start=888 not_resent=1 'mux=tmux /s/sock %3')"
[ "$(sc "__state_read '$SD'; $DUMP")" = "$want" ] && pass state-roundtrip "every key survives write -> read (spaces, '=' and CJK in values)" || bad state-roundtrip "got" "$(sc "__state_read '$SD'; $DUMP")"
[ "$(cat "$SD/smart-compact-state")" = "$want" ] && pass state-format "plain key=value lines" || bad state-format "file" "$(cat "$SD/smart-compact-state")"

mkdir -p "$T/g"
printf 'phase=bogus\n\nphase_at\n=x\nskip=1\ndirty=abc\nsuppress_key=kk\nunknown=zz\nsuppress_resets=-5\nlinewithout\nprogress_done=x1\narmed_win=7d\ncheap_obs=a=b c\narme' > "$T/g/smart-compact-state"
out="$(sc "__state_read '$T/g'; $DUMP" 2>&1)"
want="$(printf '%s\n' phase=standby kind= phase_at=0 skip=1 skip_key= skip_win= skip_resets=0 pause=0 user_compact=0 suppress=0 suppress_key=kk suppress_win= suppress_resets=0 suppress_takeover=0 dirty=0 progress= progress_done= last_record_progress= armed_key= armed_win=7d armed_resets=0 'cheap_obs=a=b c' inputbox_fail=0 pending_inject= woken= marker_up= stop_pending=0 interrupted=0 pc_pid=0 pc_start=0 held=0 ahead=0 box_wait_pid=0 box_wait_start=0 not_resent=0 mux=)"
[ "$out" = "$want" ] && pass state-garbage "bogus phase, '=x', no-'=', non-numbers, unknown key, truncated tail -> defaults, rest kept, no output" || bad state-garbage "got" "$out"
: > "$T/g/smart-compact-state"
[ "$(sc "__state_read '$T/g'; $DUMP" 2>&1)" = "$DEFAULTS" ] && pass state-empty "empty file -> defaults" || bad state-empty "got" "$(sc "__state_read '$T/g'; $DUMP" 2>&1)"
for ph in standby armed stopped to-compact queued stopping compacting waiting continuing; do
  printf 'phase=%s\n' "$ph" > "$T/g/smart-compact-state"
  [ "$(sc "__state_read '$T/g'; echo \$SC_phase")" = "$ph" ] && pass "state-phase-$ph" "read as is" || bad "state-phase-$ph" "got" "$(sc "__state_read '$T/g'; echo \$SC_phase")"
done

# the forced flow's fields and kind (B3), and the old file name is not read
printf 'phase=queued\nkind=forced\nstop_pending=1\ninterrupted=1\npc_pid=77\n' > "$T/g/smart-compact-state"
out="$(sc "__state_read '$T/g'; echo \"\$SC_phase \$SC_kind \$SC_stop_pending \$SC_interrupted \$SC_pc_pid\"")"
[ "$out" = "queued forced 1 1 77" ] && pass state-forced-fields "kind and the forced flow's three numeric fields are read" || bad state-forced-fields "got" "$out"
printf 'phase=stopping\nkind=planned\n' > "$T/g/smart-compact-state"
out="$(sc "__state_read '$T/g'; echo \"\$SC_phase \$SC_kind\"")"
[ "$out" = "stopping planned" ] && pass state-kind-planned "kind=planned is read as is" || bad state-kind-planned "got" "$out"
for bad_kind in Forced forced2 other 'planned forced' ; do
  printf 'phase=queued\nkind=%s\n' "$bad_kind" > "$T/g/smart-compact-state"
  out="$(sc "__state_read '$T/g'; echo \"\$SC_phase [\$SC_kind]\"")"
  [ "$out" = "queued []" ] && pass "state-kind-bogus-$bad_kind" "a kind other than empty/planned/forced -> empty" || bad "state-kind-bogus-$bad_kind" "got" "$out"
done
printf 'phase=queued\nkind=forced\nkind=nope\n' > "$T/g/smart-compact-state"
out="$(sc "__state_read '$T/g'; echo \"\$SC_kind\"")"
[ "$out" = "forced" ] && pass state-kind-bogus-later-line "a rejected later line leaves the earlier valid kind" || bad state-kind-bogus-later-line "got" "$out"
# a kind belongs to a phase: standby has none, so a standby file that says kind=forced (or planned) reads as empty
for k in forced planned; do
  printf 'phase=standby\nkind=%s\n' "$k" > "$T/g/smart-compact-state"
  out="$(sc "__state_read '$T/g'; echo \"\$SC_phase [\$SC_kind]\"")"
  [ "$out" = "standby []" ] && pass "state-kind-standby-$k" "standby with kind=$k reads as kind empty" || bad "state-kind-standby-$k" "got" "$out"
done
printf 'kind=forced\nphase=standby\n' > "$T/g/smart-compact-state"
out="$(sc "__state_read '$T/g'; echo \"\$SC_phase [\$SC_kind]\"")"
[ "$out" = "standby []" ] && pass state-kind-standby-order "kind line before the phase line: still empty" || bad state-kind-standby-order "got" "$out"
printf 'phase=queued\nkind=forced\n' > "$T/g/smart-compact-state"
out="$(sc "__state_read '$T/g'; echo \"\$SC_phase [\$SC_kind]\"")"
[ "$out" = "queued [forced]" ] && pass state-kind-nonstandby-kept "a real phase keeps its kind" || bad state-kind-nonstandby-kept "got" "$out"
printf 'phase=armed\nstop_pending=x\ninterrupted=-1\npc_pid=1a\n' > "$T/g/smart-compact-state"
out="$(sc "__state_read '$T/g'; echo \"\$SC_stop_pending \$SC_interrupted \$SC_pc_pid\"")"
[ "$out" = "0 0 0" ] && pass state-forced-numeric "non-numeric stop_pending/interrupted/pc_pid -> 0" || bad state-forced-numeric "got" "$out"
rm -f "$T/g/smart-compact-state"
printf 'phase=armed\nskip=1\ndirty=5\n' > "$T/g/ideal-compact-state"
printf 'phase=stopped\nstop_pending=1\n' > "$T/g/hwap-compact-state"
[ "$(sc "__state_read '$T/g'; $DUMP" 2>&1)" = "$DEFAULTS" ] && pass state-old-name "ideal-compact-state and hwap-compact-state are not read" || bad state-old-name "got" "$(sc "__state_read '$T/g'; $DUMP" 2>&1)"
rm -f "$T/g/ideal-compact-state" "$T/g/hwap-compact-state"
sc "SC_phase=armed SC_dirty=2; __state_write '$T/g'"
[ -f "$T/g/smart-compact-state" ] && [ ! -e "$T/g/ideal-compact-state" ] && pass state-write-name "written to smart-compact-state only" || bad state-write-name "files" "$(ls "$T/g")"
rm -f "$T/g/smart-compact-state"

# __phase_set
out="$(sc "SC_phase=armed SC_skip=1 SC_skip_key=K SC_skip_win=5h SC_skip_resets=9 SC_pending_inject=x SC_phase_at=5; b=\$(date +%s); __phase_set standby; a=\$(date +%s); echo \"\$SC_phase \$SC_skip \$SC_skip_key \$SC_skip_win \$SC_skip_resets [\$SC_pending_inject] \$((SC_phase_at>=b && SC_phase_at<=a))\"")"
[ "$out" = "standby 1 K 5h 9 [] 1" ] && pass setphase-standby "standby keeps the window's skip (#98), clears pending_inject, stamps phase_at" || bad setphase-standby "got" "$out"
out="$(sc "SC_phase=armed SC_skip=1 SC_pending_inject=x; __phase_set to-compact; echo \"\$SC_phase \$SC_skip [\$SC_pending_inject]\"")"
[ "$out" = "to-compact 1 []" ] && pass setphase-other "other phase keeps skip, clears pending_inject" || bad setphase-other "got" "$out"

# __skip_holds <key> <r5> <r7> (#98): on the SC_* just read, 0 while /smart-compact-skip still holds for the account and
# window of now (the window's reset within 3 s of the recorded one), 1 when there is no skip or it is for another
# account or window; what cannot be compared (nothing recorded, or nothing known of now) holds
# rows: <skip> <skip_key> <skip_win> <skip_resets> <key> <r5> <r7> <want rc>
while read -r sk skey swin sres key r5 r7 want; do
  [ "$skey" = - ] && skey=''; [ "$swin" = - ] && swin=''; [ "$key" = - ] && key=''; [ "$r5" = - ] && r5=''; [ "$r7" = - ] && r7=''
  out="$(sc "SC_skip=$sk SC_skip_key='$skey' SC_skip_win='$swin' SC_skip_resets=$sres; __skip_holds '$key' '$r5' '$r7'; echo \$?")"
  [ "$out" = "$want" ] && pass "skip-holds [$sk $skey $swin $sres | $key $r5 $r7]" "rc $want" || bad "skip-holds [$sk $skey $swin $sres | $key $r5 $r7]" "rc $want" "got $out"
done <<'ROWS'
0 K 5h 100 K 100 900 1
1 K 5h 100 K 100 900 0
1 K 5h 100 K 103 900 0
1 K 5h 100 K 97 900 0
1 K 5h 100 K 104 900 1
1 K 5h 100 K 96 900 1
1 K 5h 100 K 18100 900 1
1 K 7d 900 K 18100 900 0
1 K 7d 900 K 100 1500 1
1 K 5h 100 L 100 900 1
1 - - 0 L 100 900 0
1 K 5h 100 - - - 0
1 K 5h 100 K - 900 0
1 K - 0 K 100 900 0
1 K - 0 L 100 900 1
ROWS
# a key of `-` is the helper's `current` with no usage data (`none - 0 0 0 0`): nothing known, the skip holds, as
# suppress does; a fourth argument is the helper's tolerance (its `current` line), 3 s without one
# rows: <skip_resets> <key> <r5> <tol> <want rc>
while read -r sres key r5 tol want; do
  [ "$tol" = - ] && tol=''
  out="$(sc "SC_skip=1 SC_skip_key=K SC_skip_win=5h SC_skip_resets=$sres; __skip_holds '$key' '$r5' 900 '$tol'; echo \$?")"
  [ "$out" = "$want" ] && pass "skip-holds-tol [$sres | $key $r5 tol=$tol]" "rc $want" || bad "skip-holds-tol [$sres | $key $r5 tol=$tol]" "rc $want" "got $out"
done <<'ROWS'
100 - 0 - 0
100 - 0 3 0
100 K 105 5 0
100 K 106 5 1
100 K 95 5 0
100 K 104 - 1
100 K 101 0 1
ROWS
# __skip_clear: the skip and its window are gone (what resume, #97, calls)
out="$(sc "SC_skip=1 SC_skip_key=K SC_skip_win=5h SC_skip_resets=9 SC_suppress=1; __skip_clear; echo \"\$SC_skip [\$SC_skip_key] [\$SC_skip_win] \$SC_skip_resets \$SC_suppress\"")"
[ "$out" = "0 [] [] 0 1" ] && pass skip-clear "__skip_clear empties skip and its window, nothing else" || bad skip-clear "got" "$out"

# kind follows the owner rule: standby clears it, a phase set from an empty kind makes it planned
out="$(sc "SC_phase=standby SC_kind=''; __phase_set armed; echo \"\$SC_phase [\$SC_kind]\"")"
[ "$out" = "armed [planned]" ] && pass setphase-kind-planned "armed from an empty kind -> kind=planned" || bad setphase-kind-planned "got" "$out"
out="$(sc "SC_phase=armed SC_kind=planned; __phase_set standby; echo \"\$SC_phase [\$SC_kind]\"")"
[ "$out" = "standby []" ] && pass setphase-kind-standby "standby clears planned kind" || bad setphase-kind-standby "got" "$out"
out="$(sc "SC_phase=queued SC_kind=forced; __phase_set standby; echo \"\$SC_phase [\$SC_kind]\"")"
[ "$out" = "standby []" ] && pass setphase-kind-standby-forced "standby clears forced kind too" || bad setphase-kind-standby-forced "got" "$out"
out="$(sc "SC_phase=queued SC_kind=forced; __phase_set compacting; echo \"\$SC_phase [\$SC_kind]\"")"
[ "$out" = "compacting [forced]" ] && pass setphase-kind-kept "a shared phase keeps the owner already recorded" || bad setphase-kind-kept "got" "$out"
out="$(sc "SC_phase=armed SC_kind=planned; __phase_set to-compact; echo \"\$SC_phase [\$SC_kind]\"")"
[ "$out" = "to-compact [planned]" ] && pass setphase-kind-planned-kept "planned stays planned across phases" || bad setphase-kind-planned-kept "got" "$out"

# standby also drops what the forced flow carried
out="$(sc "SC_phase=waiting SC_kind=forced SC_stop_pending=1 SC_interrupted=1 SC_pc_pid=42 SC_held=1 SC_box_wait_pid=77 SC_dirty=3; __phase_set standby; echo \"\$SC_phase [\$SC_kind] \$SC_stop_pending \$SC_interrupted \$SC_pc_pid \$SC_held \$SC_box_wait_pid \$SC_dirty\"")"
[ "$out" = "standby [] 0 0 0 0 0 3" ] && pass setphase-standby-forced-fields "standby clears stop_pending/interrupted/pc_pid/held/box_wait_pid, keeps dirty" || bad setphase-standby-forced-fields "got" "$out"
out="$(sc "SC_phase=queued SC_kind=forced SC_stop_pending=1 SC_interrupted=1 SC_pc_pid=42; __phase_set stopping; echo \"\$SC_stop_pending \$SC_interrupted \$SC_pc_pid\"")"
[ "$out" = "1 1 42" ] && pass setphase-other-forced-fields "another phase keeps the forced fields" || bad setphase-other-forced-fields "got" "$out"

# __planned_owns: standby is nobody's, so the planned flow may act; any other phase is the planned flow's unless kind=forced
# (an empty kind outside standby does not happen in practice and counts as the planned flow's)
for row in "standby '' 0" "standby planned 0" "standby forced 0" "armed planned 0" "armed '' 0" "stopped planned 0" "to-compact planned 0" "continuing planned 0" \
           "compacting planned 0" "waiting planned 0" "queued forced 1" "stopping forced 1" "compacting forced 1" "waiting forced 1" "armed forced 1"; do
  eval "set -- $row"
  out="$(sc "SC_phase=$1 SC_kind='$2'; __planned_owns; echo \$?")"
  [ "$out" = "$3" ] && pass "owns-$1-${2:-empty}" "planned_owns rc=$3" || bad "owns-$1-${2:-empty}" "rc=$3" "got $out"
done
out="$(sc "unset SC_phase SC_kind; __planned_owns; echo \$?")"
[ "$out" = "0" ] && pass owns-unset "no SC_* read yet -> standby, planned's" || bad owns-unset "got" "$out"

# __forced_owns: kind=forced AND a phase the forced flow uses (queued, stopping, compacting, waiting); nothing else
for row in "queued forced 0" "stopping forced 0" "compacting forced 0" "waiting forced 0" "standby forced 1" "armed forced 1" "stopped forced 1" \
           "to-compact forced 1" "continuing forced 1" "queued planned 1" "compacting planned 1" "waiting '' 1" "armed planned 1"; do
  eval "set -- $row"
  out="$(sc "SC_phase=$1 SC_kind='$2'; __forced_owns; echo \$?")"
  [ "$out" = "$3" ] && pass "fowns-$1-${2:-empty}" "forced_owns rc=$3" || bad "fowns-$1-${2:-empty}" "rc=$3" "got $out"
done
out="$(sc "unset SC_phase SC_kind; __forced_owns; echo \$?")"
[ "$out" = "1" ] && pass fowns-unset "no SC_* read yet -> not forced's" || bad fowns-unset "got" "$out"

# __phase_ttl_check: rows are "phase ttl"
suppress_kw='armed_key=AK
armed_win=5h
armed_resets=1700004000'
ttl_run() {  # ttl_run <phase> <age> [<key=value>] -> "rc phase suppress key/win/resets skip"
  local d="$T/ttl"; rm -rf "$d"; mkdir -p "$d"
  printf 'phase=%s\nphase_at=1700000000\nskip=1\ndirty=2\n%s\n%s\n' "$1" "$suppress_kw" "${3:-}" > "$d/smart-compact-state"
  sc "__state_read '$d'; __phase_ttl_check $((1700000000 + $2)); r=\$?; echo \"\$r \$SC_phase \$SC_suppress \$SC_suppress_key/\$SC_suppress_win/\$SC_suppress_resets \$SC_skip \$SC_dirty\""
}
for row in "to-compact 120" "continuing 120" "compacting 900" "stopped 80"; do
  set -- $row
  [ "$(ttl_run "$1" "$2")" = "1 $1 0 //0 1 2" ] && pass "ttl-$1-edge" "$2 s -> unchanged" || bad "ttl-$1-edge" "got" "$(ttl_run "$1" "$2")"
  [ "$(ttl_run "$1" "$(($2 + 1))")" = "0 standby 1 AK/5h/1700004000 1 2" ] && pass "ttl-$1-expired" "$(($2 + 1)) s -> standby, suppress=1, armed_* copied, the window's skip kept (#98)" || bad "ttl-$1-expired" "got" "$(ttl_run "$1" "$(($2 + 1))")"
done
# (a waiting has no timeout in seconds: only its PostCompact, here this shell, going away ends it)
for ph in armed waiting standby paused; do
  [ "$(ttl_run "$ph" 864000 "pc_pid=$$")" = "1 $ph 0 //0 1 2" ] && pass "ttl-$ph-never" "10 days -> unchanged" || bad "ttl-$ph-never" "got" "$(ttl_run "$ph" 864000 "pc_pid=$$")"
done
ttl_forced="$T/ttlf"; mkdir -p "$ttl_forced"
printf 'phase=compacting\nkind=forced\nphase_at=1700000000\n' > "$ttl_forced/smart-compact-state"
[ "$(sc "__state_read '$ttl_forced'; __phase_ttl_check 1700864000; echo \"\$? \$SC_phase \$SC_kind\"")" = "1 compacting forced" ] && pass ttl-forced-owned "a forced-owned phase is not expired by the planned flow's TTL" || bad ttl-forced-owned "got" "$(sc "__state_read '$ttl_forced'; __phase_ttl_check 1700864000; echo \"\$? \$SC_phase \$SC_kind\"")"
[ "$(ttl_run to-compact 119)" = "1 to-compact 0 //0 1 2" ] && pass ttl-young "well under the TTL -> unchanged" || bad ttl-young "got" "$(ttl_run to-compact 119)"
# to-compact and continuing do not time out while box_wait_pid is a process that still runs (the flow typed
# /compact or 繼續 and waits for the box to show it); once it is gone, or the pid was reused, the TTL applies
sleep 0 & ttl_dead=$!; wait "$ttl_dead"
ttl_me_start="$(awk '{ print $22 }' "/proc/$$/stat")"
for ph in to-compact continuing; do
  got="$(ttl_run "$ph" 500 "box_wait_pid=$$")|$(ttl_run "$ph" 500 "box_wait_pid=$$
box_wait_start=$ttl_me_start")"
  [ "$got" = "1 $ph 0 //0 1 2|1 $ph 0 //0 1 2" ] && pass "ttl-$ph-box-wait-alive" "500 s, box_wait_pid running -> unchanged" || bad "ttl-$ph-box-wait-alive" "got" "$got"
  got="$(ttl_run "$ph" 500 "box_wait_pid=$ttl_dead")|$(ttl_run "$ph" 500 "box_wait_pid=$$
box_wait_start=1")"
  [ "$got" = "0 standby 1 AK/5h/1700004000 1 2|0 standby 1 AK/5h/1700004000 1 2" ] && pass "ttl-$ph-box-wait-gone" "500 s, box_wait_pid ended or reused -> standby" || bad "ttl-$ph-box-wait-gone" "got" "$got"
  # (a box_wait_pid that ended does not shorten the TTL: a young phase stays)
  [ "$(ttl_run "$ph" 60 "box_wait_pid=$ttl_dead")" = "1 $ph 0 //0 1 2" ] && pass "ttl-$ph-box-wait-gone-young" "60 s, box_wait_pid ended -> unchanged" || bad "ttl-$ph-box-wait-gone-young" "got" "$(ttl_run "$ph" 60 "box_wait_pid=$ttl_dead")"
done
# (compacting keeps its TTL with a live box_wait_pid: nothing of the flow waits for the box then)
got="$(ttl_run compacting 901 "box_wait_pid=$$")"
[ "$got" = "0 standby 1 AK/5h/1700004000 1 2" ] && pass ttl-box-wait-other-phases "compacting expires even with a live box_wait_pid" || bad ttl-box-wait-other-phases "got" "$got"
# (#150) stopped does not run out while its follower waits for the user in tmux's copy mode; once it is gone, it does
got="$(ttl_run stopped 81 "box_wait_pid=$$")|$(ttl_run stopped 81 "box_wait_pid=$ttl_dead")"
[ "$got" = "1 stopped 0 //0 1 2|0 standby 1 AK/5h/1700004000 1 2" ] && pass ttl-stopped-box-wait "81 s: a live box_wait_pid keeps stopped, an ended one does not" || bad ttl-stopped-box-wait "got" "$got"

# paused: a phase of the planned flow that is read back as it is (not dropped as unknown)
d="$T/paused"; mkdir -p "$d"
printf 'phase=paused\nkind=planned\npause=1\npause_obs=K 1 2\nuser_compact=1\n' > "$d/smart-compact-state"
ck_out="$(sc "__state_read '$d'; echo \"\$SC_phase \$SC_kind \$SC_pause \$SC_user_compact\"")"
[ "$ck_out" = "paused planned 1 1" ] && pass state-read-paused "paused, pause and user_compact are read back" || bad state-read-paused "paused planned 1 1" "$ck_out"
# the pause_obs line an older version wrote is not a field any more: not read, gone once the file is written again
ck_out="$(sc "__state_read '$d'; echo \"\${SC_pause_obs-unset}\"; __state_write '$d'")|$(grep -c '^pause_obs=' "$d/smart-compact-state")|$(sed -n 's/^pause=//p' "$d/smart-compact-state")"
[ "$ck_out" = "unset|0|1" ] && pass state-read-old-pause-obs "an old pause_obs line is skipped and dropped on write, the flag stays" || bad state-read-old-pause-obs "unset|0|1" "$ck_out"
# __phase_set: leaving paused uses the pause flag up; any other move (standby included) keeps it
ps_run() { sc "SC_phase=$1 SC_kind=planned SC_pause=1 SC_user_compact=0; __phase_set $2; echo \"\$SC_phase \$SC_pause\""; }
got="$(ps_run paused standby)|$(ps_run paused compacting)|$(ps_run paused paused)|$(ps_run continuing standby)|$(ps_run stopped armed)|$(ps_run armed stopped)"
[ "$got" = "standby 0|compacting 0|paused 1|standby 1|armed 1|stopped 1" ] && pass phase-set-leaves-paused-clears-pause "only leaving paused clears pause" || bad phase-set-leaves-paused-clears-pause "standby 0|compacting 0|paused 1|standby 1|armed 1|stopped 1" "$got"
# user_compact (a compact the user started from paused: no 繼續) belongs to one flow: standby clears it
got="$(sc "SC_phase=waiting SC_kind=planned SC_user_compact=1; __phase_set standby; echo \$SC_user_compact")"
[ "$got" = 0 ] && pass phase-set-standby-clears-user-compact "standby clears user_compact" || bad phase-set-standby-clears-user-compact "0" "$got"

# __phase_display
d="$T/disp"; mkdir -p "$d"
printf 'phase=to-compact\nphase_at=%s\nskip=1\narmed_key=AK\n' "$(( $(date +%s) - 500 ))" > "$d/smart-compact-state"
before="$(cksum < "$d/smart-compact-state")"
out="$(sc "SC_phase=armed SC_armed_key=mine SC_dirty=9; p=\$(__phase_display '$d' \$(date +%s)); echo \"\$p \$SC_phase \$SC_armed_key \$SC_dirty\"")"
[ "$out" = "standby armed mine 9" ] && pass display-expired "expired to-compact shows standby, caller's SC_* untouched" || bad display-expired "got" "$out"
[ "$before" = "$(cksum < "$d/smart-compact-state")" ] && pass display-readonly "file byte-identical afterwards" || bad display-readonly "file changed" ""
printf 'phase=compacting\nphase_at=%s\n' "$(( $(date +%s) - 500 ))" > "$d/smart-compact-state"
[ "$(sc "__phase_display '$d' \$(date +%s)")" = "compacting" ] && pass display-live "unexpired phase shown as is" || bad display-live "got" "$(sc "__phase_display '$d' \$(date +%s)")"
[ "$(sc "__phase_display '$T/nodir' \$(date +%s)")" = "standby" ] && pass display-missing "no state file -> standby" || bad display-missing "got" "$(sc "__phase_display '$T/nodir' \$(date +%s)")"

# __phase_display: a phase the forced flow owns is shown as it is, unless it expired (then standby)
NOW_D="$(date +%s)"
dp() { sc "__phase_display '$d' \$(date +%s)"; }
live_ok=1; got=''
for ph in queued stopping compacting waiting; do
  printf 'phase=%s\nkind=forced\nphase_at=%s\npc_pid=%s\n' "$ph" "$NOW_D" "$$" > "$d/smart-compact-state"
  r="$(dp)"; got+="$ph=$r "; [ "$r" = "$ph" ] || live_ok=0
done
[ "$live_ok" = 1 ] && pass display-forced-live "a forced flow's phase is shown as it is" || bad display-forced-live "got" "$got"
sleep 0 & dead_pid=$!; wait "$dead_pid"
printf 'phase=stopping\nkind=forced\nphase_at=%s\n' "$(( NOW_D - 121 ))" > "$d/smart-compact-state"; r1="$(dp)"
printf 'phase=compacting\nkind=forced\nphase_at=%s\n' "$(( NOW_D - 901 ))" > "$d/smart-compact-state"; r2="$(dp)"
printf 'phase=waiting\nkind=forced\nphase_at=%s\npc_pid=%s\n' "$NOW_D" "$dead_pid" > "$d/smart-compact-state"; r3="$(dp)"
[ "$r1 $r2 $r3" = "standby standby standby" ] && pass display-forced-expired "expired stopping/compacting/waiting show standby" || bad display-forced-expired "got" "$r1 $r2 $r3"
printf 'phase=queued\nkind=forced\nphase_at=%s\n' "$(( NOW_D - 86400 ))" > "$d/smart-compact-state"
[ "$(dp)" = "queued" ] && pass display-forced-queued-no-ttl "queued never expires" || bad display-forced-queued-no-ttl "got" "$(dp)"
# __phase_expired forced <now> <phase> <phase_at> <pc_pid> 0
fe() { sc "__phase_expired forced $* 0; echo \$?"; }
got="$(fe 1000 stopping 880 "''")  $(fe 1000 stopping 879 "''")  $(fe 1000 waiting 1000 "''")  $(fe 1000 waiting 1000 0)"
[ "$got" = "1  0  0  0" ] && pass forced-expired-shared "stopping at 120s is alive, 121s expired; waiting with no pid is expired" || bad forced-expired-shared "got" "$got"
got="$(fe 2000 compacting 1100 "''")  $(fe 2000 compacting 1099 "''")  $(fe 2000 waiting 2000 $$)  $(fe 2000 queued 0 "''")  $(fe 2000 armed 0 "''")"
[ "$got" = "1  0  1  1  1" ] && pass forced-expired-others "compacting 900/901, live waiting pid, queued and other phases never expire" || bad forced-expired-others "got" "$got"
# __phase_display: kind=forced with a phase only the planned flow uses is nobody's, shown by the planned flow's rules (its TTL applies)
printf 'phase=to-compact\nkind=forced\nphase_at=%s\n' "$(( NOW_D - 1000 ))" > "$d/smart-compact-state"; r1="$(dp)"
printf 'phase=to-compact\nkind=forced\nphase_at=%s\n' "$NOW_D" > "$d/smart-compact-state"; r2="$(dp)"
[ "$r1" = standby ] && pass display-orphan-expired "kind=forced + an old to-compact -> standby" || bad display-orphan-expired "got" "$r1"
[ "$r2" = to-compact ] && pass display-orphan-fresh "kind=forced + a fresh to-compact is shown" || bad display-orphan-fresh "got" "$r2"
# __phase_display: an old to-compact/continuing of the planned flow is shown while its box wait runs, standby once it is gone
got=''
for ph in to-compact continuing; do
  printf 'phase=%s\nkind=planned\nphase_at=%s\nbox_wait_pid=%s\n' "$ph" "$(( NOW_D - 500 ))" "$$" > "$d/smart-compact-state"; got+="$(dp) "
  printf 'phase=%s\nkind=planned\nphase_at=%s\nbox_wait_pid=%s\n' "$ph" "$(( NOW_D - 500 ))" "$dead_pid" > "$d/smart-compact-state"; got+="$(dp) "
done
[ "$got" = "to-compact standby continuing standby " ] && pass display-planned-box-wait "an old to-compact/continuing shows while box_wait_pid runs, standby once it ended" || bad display-planned-box-wait "got" "$got"
# __box_wait_mark 1 takes box_wait_pid over from a process that has ended (or a reused pid), never from one that runs
bwm() { sc "SC_box_wait_pid=$1 SC_box_wait_start=$2; __box_wait_mark 1 4242 '$T/bwm'; echo \$SC_box_wait_pid"; }
got="$(bwm 0 0) $(bwm "$dead_pid" 0) $(bwm $$ 1) $(bwm $$ 0)"
[ "$got" = "4242 4242 4242 $$" ] && pass box-wait-mark-takes-dead "0, an ended pid and a reused pid are taken over, a running one is kept" || bad box-wait-mark-takes-dead "4242 4242 4242 $$" "$got"
printf 'phase=queued\nkind=planned\nphase_at=%s\n' "$(date +%s)" > "$d/smart-compact-state"
[ "$(sc "__phase_display '$d' \$(date +%s)")" = "queued" ] && pass display-planned "the same phase with kind=planned is shown" || bad display-planned "got" "$(sc "__phase_display '$d' \$(date +%s)")"

# locks
out="$(sc "__lock '$T/lk/new/x.lock'; r1=\$?; f1=\$__LOCK_FD; __lock '$T/lk/new/y.lock'; f2=\$__LOCK_FD; echo \"\$r1 \$((f1>=10)) \$((f1!=f2)) \$([ -e /proc/self/fd/\$f1 ] && echo open)\"; __unlock; echo \"\$([ -e /proc/self/fd/\$f2 ] && echo open || echo closed) \$([ -e /proc/self/fd/\$f1 ] && echo open || echo closed)\"")"
[ "$out" = "0 1 1 open
closed open" ] && pass lock-fd "missing dir created, each call its own fd, unlock closes the current one" || bad lock-fd "got" "$out"
sc "__lock '$T/lk/h.lock'; sleep 1; __unlock" &
hp=$!; sleep 0.3
s=$(date +%s.%N)
sc "__lock '$T/lk/h.lock'; __unlock"
e=$(date +%s.%N); wait "$hp"
awk -v a="$s" -v b="$e" 'BEGIN{exit !(b-a>=0.5)}' && pass lock-blocks "a second locker waits for the holder ($(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.1f", b-a}') s)" || bad lock-blocks "did not wait" ""
sc "__lock '$T/lk/h.lock'; __unlock; __unlock; echo done" >/dev/null 2>&1 && pass unlock-twice "unlock without a lock is harmless" || bad unlock-twice "failed" ""
s=$(date +%s.%N)
sc "__lock '$T/lk/h.lock'; __unlock"
e=$(date +%s.%N)
awk -v a="$s" -v b="$e" 'BEGIN{exit !(b-a<0.5)}' && pass lock-released "free again after unlock" || bad lock-released "still held" ""

# __lock must not leave a stderr redirect behind in the caller's shell
out="$(sc "__lock '$T/lk/err.lock'; echo e >&2; __unlock; echo e2 >&2" 2>&1)"
[ "$out" = "e
e2" ] && pass lock-stderr "stderr still reaches the caller after __lock" || bad lock-stderr "got" "$out"
# leading zeros read as decimal numbers
printf 'dirty=08\nphase_at=0009\nskip=00\n' > "$T/g/smart-compact-state"
out="$(sc "__state_read '$T/g'; echo \"\$((SC_dirty+1)) \$((SC_phase_at+1)) \$((SC_skip+1))\"" 2>&1)"
[ "$out" = "9 10 1" ] && pass state-leading-zero "08/0009/00 -> 8/9/0, safe in \$(( ))" || bad state-leading-zero "got" "$out"

# two writers, 50 read-modify-write rounds each under the lock -> dirty ends at 100
CD="$T/conc"; mkdir -p "$CD"
rmw='for i in $(seq 50); do __lock "$2/smart-compact-state.lock"; __state_read "$2"; SC_dirty=$((SC_dirty+1)); __state_write "$2"; __unlock; done'
bash -c '. "$1"; '"$rmw" _ "$T/smart-compact-common.sh" "$CD" & w1=$!
bash -c '. "$1"; '"$rmw" _ "$T/smart-compact-common.sh" "$CD" & w2=$!
wait "$w1" "$w2"
[ "$(sc "__state_read '$CD'; echo \$SC_dirty")" = 100 ] && pass lock-concurrent "2 writers x 50 rounds -> dirty=100" || bad lock-concurrent "got" "$(sc "__state_read '$CD'; echo \$SC_dirty")"


# ---- the progress file ----
# pc <file>: "<done> <todo> <units>"
source "$TESTS_DIR/lib/progress.sh"
PD="$T/prog"; PF="$PD/p.tsv"
pc() { sc "__progress_counts '$1'"; }
# pck <id> <what> <expected> [<file>]
pck() { local g; g="$(pc "${4:-$PF}")"; [ "$g" = "$3" ] && pass "$1" "$2 -> $3" || bad "$1" "$2, expected '$3'" "$g"; }
pck progress-missing "no file" "0 0 0" "$PD/none.tsv"
mkdir -p "$PD/dir.tsv"; pck progress-directory "a directory" "0 0 0" "$PD/dir.tsv"
: > "$PD/empty.tsv"; pck progress-empty "an empty file" "0 0 0" "$PD/empty.tsv"
prog "$PF"
pck progress-no-units "the header and a start row" "0 0 0"
prog "$PF" '#73.1=todo' '#73.2=todo' '#73.3=todo' '#73.1=done: tests/run green'
pck progress-basic "three units listed, one done" "1 2 3"
plog "$PF" '#73.1' 'todo: review sent it back'
pck progress-redo "a done unit sent back counts as todo again, its last row wins" "0 3 3"
plog "$PF" '#73.1' done; plog "$PF" '#73.1' 'done again'
pck progress-done-twice "a unit done twice counts once" "1 2 3"
plog "$PF" '#73.3' 'dropped: not needed'
pck progress-dropped "a dropped unit is neither done nor left, but still a unit" "1 1 3"
prog "$PF" '#73.1=todo' '#73.2=todo' '#73.1=dropped' '#73.2=dropped'
pck progress-all-dropped "every unit dropped" "0 0 2"
prog "$PF" '#73.1=done' '#74.1=todo' '#74.10=todo' 'agent-skills#75.3=todo' '#74.1=done'
pck progress-tickets "ids of several tickets, 74.1 and 74.10 apart" "2 2 4"
prog "$PF" '7.1=todo' '7.10=done' '7.1=done' '7.10=done'
g="$(sc "__progress_counts '$PF' 7.1")"
[ "$g" = "2 0 2 new" ] && pass progress-ids-as-text "7.10 is not the unit 7.1" || bad progress-ids-as-text "2 0 2 new" "$g"
prog "$PF" '#1.1=done：全綠' '#1.2=done, all green' '#1.3=done (3 files)' '#1.4=done。' '#1.5=done - ok' '#1.6=todo—之後' '#1.7=dropped/not needed'
pck progress-state-then-text "text after the state, full-width punctuation too" "5 1 7"
prog "$PF" '#1.1=  done: ok' '#1.2= todo'
pck progress-state-after-blanks "blanks before the state" "1 1 2"
prog "$PF" '#1.1=done-ish' '#1.2=doneness' '#1.3=done_1' '#1.4=done2' '#1.5=Done' '#1.6=not done' '#1.7=todos' '#1.8=dropped-out' '#1.9='
pck progress-state-other-words "words that only begin with or contain a state" "0 0 0"
prog "$PF" '#73.1=todo' 'decision=done' 'start=done' '#73=done' '#73.=done' '#73.a=done' '#73.2b=done' '.5=done' '#73 a.2=done' 'review #73.2=done' '#73.1=started'
pck progress-decision-rows "decision rows, start rows and ids that are not <ticket>.<number>" "0 1 1"
prog "$PF" '#73.1=todo'
for id in =73.2 +73.3 -73.4 @73.5; do plog "$PF" "$id" done; done
plog "$PF" '#73.6' -done
[ "$(grep -c "$(printf '\t')'[=+@-]" "$PF")" = 5 ] && pass progress-quoted-made "log.sh quoted those five cells" || bad progress-quoted-made "quoted cells" "$(cat "$PF")"
pck progress-quoted-ids "ids and results log.sh put a single quote before" "0 1 1"
prog "$PF"; plog "$PF" '#73.1' 'done: ok' "$(printf 'two\tcells\nand lines')" '=why' -
pck progress-quoted-other-cells "a unit row whose other cells were quoted or held a tab and a newline" "1 0 1"
# two writers creating the file together leave a second header
prog "$PF" '#73.1=done'; prog "$PD/other.tsv" '#73.2=todo'; cat "$PD/other.tsv" >> "$PF"
[ "$(grep -c '^ts' "$PF")" = 2 ] && pass progress-two-headers-made "the file has two headers" || bad progress-two-headers-made "headers" "$(cat "$PF")"
pck progress-two-headers "a repeated header" "1 1 2"
prog "$PF" '#73.1=todo' '#73.2=todo'
size="$(wc -c < "$PF")"; plog "$PF" '#73.1' 'done: ok'; plog "$PF" '#73.2' 'done：全綠'; full="$(wc -c < "$PF")"
row1=$(( $(head -n 5 "$PF" | wc -c) )) got=''
for ((i = size + 1; i < full; i++)); do
  head -c "$i" "$PF" > "$PD/cut.tsv"
  want="0 2 2"; [ "$i" -lt "$row1" ] || want="1 1 2"
  g="$(pc "$PD/cut.tsv")"; [ "$g" = "$want" ] || got+="$i:$g "
done
[ -z "$got" ] && [ "$row1" -gt "$size" ] && pass progress-half-row "cut anywhere in a new row, the row does not count until its newline" || bad progress-half-row "cuts that miscount" "$got"
pck progress-half-row-done "the same file whole" "2 0 2"
# the awks the hook may meet (mawk is ubuntu:24.04's)
prog "$PF" '#73.1=todo' '#73.2=todo' "@73.9=done" '#73.1=done：全綠' '#73.2=done-ish' '#73.3=dropped' 'decision=done'
for a in mawk gawk busybox; do
  command -v "$a" >/dev/null 2>&1 || continue
  mkdir -p "$PD/awk-$a"; ln -sf "$(command -v "$a")" "$PD/awk-$a/awk"
  for loc in C C.UTF-8; do
    g="$(PATH="$PD/awk-$a:$PATH" LC_ALL=$loc pc "$PF")"
    [ "$g" = "1 1 3" ] && pass "progress-awk-$a-$loc" "the same counts with $a" || bad "progress-awk-$a-$loc" "counts with $a" "$g"
  done
done

# ---- history ----
HD="$T/hist"; H="$HD/smart-compact-unit-history"
R5=1800000000 R7=1900000000
# rec <progress file> <done> <p5> <r5> <p7> <r7> [key=k1] [dirty=0] [tag=usage]; prints the function's answer
rec() { sc "__history_record '$H' '$1' '$2' '${9:-usage} ${7:-k1} $3 $4 $5 $6 97 99 120 3' '${8:-0}'"; }
# fld <progress file> <n>: field n of the newest line for that file
fld() { sc "__history_latest '$H' '$1'" | cut -f"$2"; }
# num_eq <a> <b>: numeric equality
num_eq() { awk -v a="$1" -v b="$2" 'BEGIN{d=a-b; exit !(d<1e-9 && d>-1e-9)}'; }
chk() { # chk <id> <desc> <progress file> <field> <expected>
  local g; g="$(fld "$3" "$4")"
  if [ "$g" = "$5" ] || { [[ "$g" =~ ^[0-9.]+$ && "$5" =~ ^[0-9.]+$ ]] && num_eq "$g" "$5"; }; then pass "$1" "$2"; else bad "$1" "$2" "field $4 = '$g', expected '$5'"; fi
}

[ -z "$(sc "__history_latest '$H' '/l/a'")" ] && pass hist-latest-missing "no file -> empty" || bad hist-latest-missing "got" ""
A=/l/a
out="$(rec $A 2 10 $R5 20 $R7)"
[ "$out" = baseline ] && pass hist-first "first record of a progress file -> baseline" || bad hist-first "got" "$out"
chk hist-first-c "first record has no numbers" $A 10 -
chk hist-first-c7 "first record has no 7d number" $A 11 -
chk hist-first-base "baseline snapshot = this entry" $A 12 2
[ "$(fld $A 13)" = 10 ] && [ "$(fld $A 14)" = $R5 ] && [ "$(fld $A 15)" = 2 ] && [ "$(fld $A 16)" = 20 ] && [ "$(fld $A 17)" = $R7 ] && pass hist-first-snap "all six baseline fields" || bad hist-first-snap "fields" "$(sc "__history_latest '$H' '$A'")"
[ "$(fld $A 2)" = "$A" ] && [ "$(fld $A 3)" = 2 ] && [ "$(fld $A 4)" = k1 ] && [ "$(fld $A 5)" = 10 ] && [ "$(fld $A 6)" = $R5 ] && [ "$(fld $A 9)" = 0 ] && pass hist-layout "file/done/key/pct/reset/dirty columns" || bad hist-layout "fields" "$(sc "__history_latest '$H' '$A'")"
[[ "$(fld $A 1)" =~ ^[0-9]{10}$ ]] && pass hist-ts "epoch timestamp" || bad hist-ts "got" "$(fld $A 1)"

out="$(rec $A 3 10 $R5 22 $R7)"
[ "$out" = counted ] && pass hist-delta-7d "7d moved, 5h did not -> counted" || bad hist-delta-7d "got" "$out"
chk hist-zero-c5 "delta 0 -> c5 '-'" $A 10 -
chk hist-zero-b5done "delta 0 -> 5h baseline carried (done stays 2)" $A 12 2
chk hist-zero-b5pct "5h baseline pct carried" $A 13 10
chk hist-c7 "7d: 2 over 1 unit" $A 11 2
chk hist-b7done "7d baseline moved to 3" $A 15 3
chk hist-b7pct "7d baseline pct moved to 22" $A 16 22
out="$(rec $A 4 12 $R5 22 $R7)"
chk hist-c5 "5h: 2 over (4-2) units = 1" $A 10 1
chk hist-c5-b "5h baseline moved to 4" $A 12 4
chk hist-c5-bpct "5h baseline pct 12" $A 13 12
chk hist-c7-zero "7d delta 0 -> '-'" $A 11 -
chk hist-b7-carry "7d baseline carried (3/22)" $A 15 3
[ "$out" = counted ] && pass hist-counted "counted" || bad hist-counted "got" "$out"
out="$(rec $A 5 12 $R5 22 $R7)"
[ "$out" = baseline ] && pass hist-both-zero "both deltas 0 -> baseline (no number)" || bad hist-both-zero "got" "$out"
chk hist-both-zero-b "baselines both carried" $A 12 4

# reset tolerance
B=/l/b
rec $B 1 10 $R5 10 $R7 >/dev/null
out="$(rec $B 2 11 $((R5+4)) 11 $R7)"
chk reset-4s-c5 "5h reset moved 4 s -> no number" $B 10 -
chk reset-4s-rebase "5h window rebased to this entry" $B 12 2
chk reset-4s-c7 "7d window still yields its number" $B 11 1
[ "$out" = counted ] && pass reset-4s-out "counted" || bad reset-4s-out "got" "$out"
C=/l/c
rec $C 1 10 $R5 10 $R7 >/dev/null
rec $C 2 11 $((R5+3)) 11 $((R7-3)) >/dev/null
chk reset-3s-c5 "5h reset moved 3 s -> same window" $C 10 1
chk reset-3s-c7 "7d reset moved 3 s earlier -> same window" $C 11 1

# negative delta
D=/l/d
rec $D 1 10 $R5 10 $R7 >/dev/null
out="$(rec $D 2 9 $R5 12 $R7)"
chk neg-c5 "5h delta -1 -> no number" $D 10 -
chk neg-b5 "5h rebased (done 2)" $D 12 2
chk neg-b5pct "5h rebased (pct 9)" $D 13 9
chk neg-c7 "7d still counted" $D 11 2

# key change, dirty, done regression
E=/l/e
rec $E 1 10 $R5 10 $R7 >/dev/null
out="$(rec $E 2 12 $R5 12 $R7 k2)"
[ "$out" = baseline ] && pass key-change "key changed -> baseline" || bad key-change "got" "$out"
[ "$(fld $E 10)" = - ] && [ "$(fld $E 11)" = - ] && [ "$(fld $E 12)" = 2 ] && [ "$(fld $E 15)" = 2 ] && [ "$(fld $E 4)" = k2 ] && pass key-change-b "no numbers, both rebased to the new key" || bad key-change-b "line" "$(sc "__history_latest '$H' '$E'")"
out="$(rec $E 3 14 $R5 14 $R7 k2 1)"
[ "$out" = baseline ] && pass dirty "dirty=1 -> baseline" || bad dirty "got" "$out"
[ "$(fld $E 10)" = - ] && [ "$(fld $E 11)" = - ] && [ "$(fld $E 12)" = 3 ] && [ "$(fld $E 9)" = 1 ] && pass dirty-b "no numbers, rebased, dirty stored" || bad dirty-b "line" "$(sc "__history_latest '$H' '$E'")"
out="$(rec $E 4 16 $R5 16 $R7 k2 3)"
[ "$out" = baseline ] && [ "$(fld $E 9)" = 3 ] && pass dirty-counter "dirty counter 3 -> baseline" || bad dirty-counter "got" "$out"
out="$(rec $E 5 18 $R5 18 $R7 k2 0)"
[ "$out" = counted ] && [ "$(fld $E 10)" = 2 ] && pass dirty-zero "dirty=0 counts" || bad dirty-zero "got" "$out"
out="$(rec $E 1 20 $R5 20 $R7 k2)"
[ "$out" = baseline ] && [ "$(fld $E 12)" = 1 ] && [ "$(fld $E 10)" = - ] && pass done-regress "done 1 after 5 -> baseline, rebased" || bad done-regress "got" "$out"
out="$(rec $E 1 21 $R5 21 $R7 k2)"
[ "$out" = baseline ] && pass done-equal "done equal to the previous -> baseline" || bad done-equal "got" "$out"

# arithmetic: floats, 4 decimals
F=/l/f
rec $F 1 40.0 $R5 10.0 $R7 >/dev/null
rec $F 4 41.5 $R5 11.0 $R7 >/dev/null
chk float-c5 "40.0 -> 41.5 over 3 units = 0.5" $F 10 0.5
chk float-c7 "10.0 -> 11.0 over 3 units = 0.3333" $F 11 0.3333
chk float-pct-kept "raw pct stored as given" $F 5 41.5

# skipped
before="$(cksum < "$H")"
out="$(rec $A 9 50 $R5 50 $R7 k1 0 lastgood)"
[ "$out" = skipped ] && [ "$before" = "$(cksum < "$H")" ] && pass skip-tag "tag lastgood -> skipped, file unchanged" || bad skip-tag "got" "$out"
out="$(rec $A 9 50 $R5 50 $R7 - 0)"
[ "$out" = skipped ] && [ "$before" = "$(cksum < "$H")" ] && pass skip-key "key '-' -> skipped, file unchanged" || bad skip-key "got" "$out"
out="$(rec $A 9 50 $R5 50 $R7 k1 0 none)"
[ "$out" = skipped ] && [ "$before" = "$(cksum < "$H")" ] && pass skip-none "tag none -> skipped" || bad skip-none "got" "$out"
[ "$(sc "__history_latest '$H' '$A'" | cut -f3)" = 5 ] && pass skip-latest "skipped record is not the latest" || bad skip-latest "got" ""

# pruning per account
P=/l/p; H0="$H"; H="$HD/prune/smart-compact-unit-history"
for i in $(seq 25); do rec $P $i 10 $R5 10 $R7 >/dev/null; done
rec /l/q 1 10 $R5 10 $R7 k2 >/dev/null
n1="$(awk -F'\t' '$4=="k1"' "$H" | wc -l)"; n2="$(awk -F'\t' '$4=="k2"' "$H" | wc -l)"
[ "$n1" = 20 ] && [ "$n2" = 1 ] && pass prune "25 k1 + 1 k2 -> 20 k1 lines and the k2 line" || bad prune "counts" "k1=$n1 k2=$n2"
[ "$(awk -F'\t' '$4=="k1"{print $3}' "$H" | head -1)" = 6 ] && [ "$(awk -F'\t' '$4=="k1"{print $3}' "$H" | tail -1)" = 25 ] && pass prune-newest "the newest 20 are kept (done 6..25)" || bad prune-newest "range" "$(awk -F'\t' '$4=="k1"{print $3}' "$H" | tr '\n' ' ')"
[ -z "$(ls "$HD/prune" | grep -v '^smart-compact-unit-history')" ] && [ "$(ls "$HD/prune" | wc -l)" = 2 ] && pass prune-clean "history file and lock only, no temp left" || bad prune-clean "dir" "$(ls "$HD/prune")"

# two progress files interleaving
H="$HD/inter/smart-compact-unit-history"
rec /l/x 1 10 $R5 10 $R7 >/dev/null
rec /l/y 1 50 $R5 50 $R7 >/dev/null
rec /l/x 2 12 $R5 12 $R7 >/dev/null
rec /l/y 2 55 $R5 56 $R7 >/dev/null
[ "$(fld /l/x 10)" = 2 ] && [ "$(fld /l/y 10)" = 5 ] && [ "$(fld /l/y 11)" = 6 ] && pass interleave "each file pairs with its own previous line" || bad interleave "got" "x=$(fld /l/x 10) y=$(fld /l/y 10)"
rec /l/y 3 58 $R5 56 $R7 >/dev/null
[ "$(fld /l/y 10)" = 3 ] && pass interleave-2 "y: 55 -> 58 over one unit" || bad interleave-2 "got" "$(fld /l/y 10)"
[ "$(sc "__history_latest '$H' /l/x" | cut -f3)" = 2 ] && [ -z "$(sc "__history_latest '$H' /l/z")" ] && pass hist-latest-file "latest per file; unknown file -> empty" || bad hist-latest-file "got" ""

# concurrent writers keep every line
H="$HD/conc/smart-compact-unit-history"
wr='for i in $(seq 20); do __history_record "$2" "$3" "$i" "usage k$4 $i 1800000000 $i 1900000000 97 99 120 3" 0 >/dev/null; done'
bash -c '. "$1"; '"$wr" _ "$T/hooks/smart-compact-planned.sh" "$H" /l/m 1 & w1=$!
bash -c '. "$1"; '"$wr" _ "$T/hooks/smart-compact-planned.sh" "$H" /l/n 2 & w2=$!
wait "$w1" "$w2"
[ "$(wc -l < "$H")" = 40 ] && [ "$(awk -F'\t' 'NF==17' "$H" | wc -l)" = 40 ] && pass hist-concurrent "2 writers x 20 records -> 40 whole lines" || bad hist-concurrent "lines" "$(wc -l < "$H")"

# ---- budget ----
BD="$T/budget"; mkdir -p "$BD"; BH="$BD/smart-compact-unit-history"
# hl <key> <c5> <c7>: one history line (17 fields), appended to $BH
hl() { printf '1\t/l/x\t1\t%s\t0\t0\t0\t0\t0\t%s\t%s\t0\t0\t0\t0\t0\t0\n' "$1" "$2" "$3" >> "$BH"; }
# bud <current_line> [accounts_text]: __budget_units on $BH
bud() { sc "__budget_units '$BH' '$1' '$2'"; }
TH='97 99 120 3'
: > "$BH"
for c in 1 1 1 1 1 3; do hl k1 "$c" -; done
out="$(bud "usage k1 90 $R5 10 $R7 $TH")"
[ "$out" = "5 5h" ] && pass bud-5h "newest 5 of 1 1 1 1 1 3 -> avg 1.4, (97-90)/1.4 = 5" || bad bud-5h "got" "$out"
: > "$BH"; for c in 1 1 1 1 1 3; do hl k1 "$c" 0.5; done
out="$(bud "usage k1 90 $R5 98 $R7 $TH")"
[ "$out" = "2 7d" ] && pass bud-7d "7d avg 0.5, (99-98)/0.5 = 2 beats 5h 5 -> 2 7d" || bad bud-7d "got" "$out"
out="$(bud "usage k1 97 $R5 10 $R7 $TH")"
[ "$out" = "0 5h" ] && pass bud-zero "p5 at 97 -> 0 5h" || bad bud-zero "got" "$out"
out="$(bud "usage k1 99 $R5 10 $R7 $TH")"
[ "$out" = "0 5h" ] && pass bud-floor0 "p5 above the threshold never goes below 0" || bad bud-floor0 "got" "$out"
out="$(bud "usage k1 90 $R5 10 $R7 $TH")"
[ "$out" = "5 5h" ] && pass bud-5h-smaller "5h 5, 7d 178 -> the smaller window" || bad bud-5h-smaller "got" "$out"
out="$(sc "__budget_units '$BH' 'usage k1 90 $R5 98 $R7 $TH' ''" | wc -c)"
[ "$out" = 4 ] && pass bud-no-newline "'2 7d' without a trailing newline" || bad bud-no-newline "bytes" "$out"

# conversion from other keys
: > "$BH"; hl k2 2 -
ACC="1 k1 1 1 90 $R5 10 $R7 1 1
2 k2 0 1 5 $R5 5 $R7 5 5"
out="$(bud "usage k1 90 $R5 10 $R7 $TH" "$ACC")"
[ "$out" = "0 5h" ] && pass bud-convert "no own 5h samples: k2 c5 2 x 5/1 = 10 -> (97-90)/10 = 0.7 -> 0" || bad bud-convert "got" "$out"
ACC="1 k1 1 1 50 $R5 10 $R7 1 1
2 k2 0 1 5 $R5 5 $R7 5 5"
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "$ACC")"
[ "$out" = "4 5h" ] && pass bud-convert-n "(97-50)/10 = 4" || bad bud-convert-n "got" "$out"
ACC="1 k1 1 1 50 $R5 10 $R7 - 1
2 k2 0 1 5 $R5 5 $R7 5 5"
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "$ACC")"
[ "$out" = "unknown -" ] && pass bud-cur-unknown-mult "current mult5 '-' -> window left out" || bad bud-cur-unknown-mult "got" "$out"
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "")"
[ "$out" = "unknown -" ] && pass bud-no-accounts "no accounts text -> no conversion" || bad bud-no-accounts "got" "$out"
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "error:cswap failed")"
[ "$out" = "unknown -" ] && pass bud-error-accounts "error line -> no accounts" || bad bud-error-accounts "got" "$out"
ACC="1 k3 1 1 50 $R5 10 $R7 1 1
2 k2 0 1 5 $R5 5 $R7 5 5"
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "$ACC")"
[ "$out" = "unknown -" ] && pass bud-cur-not-listed "current key not in accounts -> no conversion" || bad bud-cur-not-listed "got" "$out"
: > "$BH"; hl k2 - 2
ACC="1 k1 1 1 50 $R5 10 $R7 1 -
2 k2 0 1 5 $R5 5 $R7 5 5"
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "$ACC")"
[ "$out" = "unknown -" ] && pass bud-7d-team-cur "7d conversion, current is a Team seat -> left out" || bad bud-7d-team-cur "got" "$out"
ACC="1 k1 1 1 50 $R5 10 $R7 1 1
2 k2 0 1 5 $R5 5 $R7 5 -"
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "$ACC")"
[ "$out" = "unknown -" ] && pass bud-7d-team-src "7d conversion, source is a Team seat -> left out" || bad bud-7d-team-src "got" "$out"
ACC="1 k1 1 1 50 $R5 10 $R7 1 1
2 k2 0 1 5 $R5 5 $R7 5 5"
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "$ACC")"
[ "$out" = "8 7d" ] && pass bud-7d-convert "7d: 2 x 5 = 10 -> (99-10)/10 = 8.9 -> 8, 5h has no source" || bad bud-7d-convert "got" "$out"
# newest 5 across other keys, each with its own multiplier
: > "$BH"; hl k2 1 -; hl k3 4 -; for i in 1 2 3 4; do hl k2 1 -; done
ACC="1 k1 1 1 50 $R5 10 $R7 2 1
2 k2 0 1 5 $R5 5 $R7 2 5
3 k3 0 1 5 $R5 5 $R7 6 5"
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "$ACC")"
[ "$out" = "14 5h" ] && pass bud-convert-newest5 "newest 5 of the others: k3 4x6/2 = 12 and four k2 1x2/2 = 1 -> avg 3.2, 47/3.2 = 14" || bad bud-convert-newest5 "got" "$out"
: > "$BH"; hl k3 4 -; hl k2 1 -; hl k2 1 -
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "$ACC")"
# k3: 4 x 6/2 = 12 ; k2: 1 x 2/2 = 1, 1 -> mean 14/3 = 4.667 -> 47/4.667 = 10.07
[ "$out" = "10 5h" ] && pass bud-convert-mixed "per-key multipliers applied, mean over the sources" || bad bud-convert-mixed "got" "$out"
# own samples win over conversion
: > "$BH"; hl k2 2 -; hl k1 2 -
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "$ACC")"
[ "$out" = "23 5h" ] && pass bud-own-first "own sample present -> no conversion (47/2 = 23)" || bad bud-own-first "got" "$out"
# only positive samples count
: > "$BH"; hl k1 2 -; hl k1 0 -; hl k1 - -
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "")"
[ "$out" = "23 5h" ] && pass bud-positive-only "0 and '-' are not samples" || bad bud-positive-only "got" "$out"
# tags
out="$(bud "lastgood k1 50 $R5 10 $R7 $TH" "")"
[ "$out" = "unknown -" ] && pass bud-lastgood "tag lastgood -> unknown -" || bad bud-lastgood "got" "$out"
out="$(bud "none - - - - - $TH" "")"
[ "$out" = "unknown -" ] && pass bud-none "tag none -> unknown -" || bad bud-none "got" "$out"
BH_SAVE="$BH"; BH="$BD/missing"
out="$(bud "usage k1 50 $R5 10 $R7 $TH" "")"
[ "$out" = "unknown -" ] && pass bud-no-file "no history file -> unknown -" || bad bud-no-file "got" "$out"
BH="$BH_SAVE"

# read-only: no writes. The call must really read the history (a known budget,
# not `unknown -`), or the row would pass without touching $BH.
: > "$BH"; for c in 1 1 1 1 1 3; do hl k1 "$c" -; done
before="$(cksum < "$BH")"; out="$(bud "usage k1 50 $R5 10 $R7 $TH" "")"
[ "$out" != "unknown -" ] && [ "$before" = "$(cksum < "$BH")" ] && [ "$(ls "$BD" | wc -l)" = 1 ] && pass bud-read-only "history read (got '$out'), untouched, no lock or temp file created" || bad bud-read-only "known budget, history untouched, one file in dir" "out '$out', dir: $(ls "$BD")"

# ---- backend detection ----
# Wrapper scripts whose comm is their file name (the shebang names bash
# directly: through env the comm would be bash): each runs its arguments in
# the background and waits, so a chain of them is a chain of ancestors.
PR_D="$T/procs"; mkdir -p "$PR_D"
for n in claude tmux screen SCREEN screenkey 'a) b'; do printf '#!%s\n"$@" &\nwait\n' "$BASH" > "$PR_D/$n"; chmod +x "$PR_D/$n"; done
SLEEP_BIN="$(command -v sleep)"
# chain <wrapper...>: starts wrapper1 -> wrapper2 -> ... -> bash -> sleep and
# prints the sleep pid (the "claude" pid of a row)
chain() {
  local pf="$T/procs/pid.$RANDOM" i
  "${@/#/$PR_D/}" bash -c 'sleep 30 & echo $! > "$1"; wait' _ "$pf" >/dev/null 2>&1 &
  for i in $(seq 50); do [ -s "$pf" ] && break; sleep 0.1; done
  cat "$pf"
}
# The fake tmux answers #{pane_pid} with $FAKE_PANE_PID: the test shell, an
# ancestor of SC_CLAUDE_PID=$$ (itself) and of every sleeper it starts.
export FAKE_PANE_PID=$$
pp() { sc "__proc_ppid $1"; }
: > "$FAKE_LOG"
out="$(TMUX=/tmp/s,1,0 TMUX_PANE=%3 sc __mux_backend)"
[ "$out" = "tmux /tmp/s %3" ] && pass backend-tmux "own TMUX + TMUX_PANE, pane pid an ancestor of claude -> tmux <socket> <pane>" || bad backend-tmux "got" "$out"
grep -qxF 'tmux -S /tmp/s display-message -p -t %3 #{pane_pid}' "$FAKE_LOG" \
  && pass backend-tmux-query "pane pid asked of -S <socket> -t <pane>" || bad backend-tmux-query "log" "$(cat "$FAKE_LOG")"
env -i "$SLEEP_BIN" 30 & up=$!
out="$(FAKE_PANE_PID=$up TMUX=/tmp/s,1,0 TMUX_PANE=%3 sc __mux_backend)"
[ -z "$out" ] && pass backend-tmux-foreign "pane pid not claude or an ancestor -> no backend" || bad backend-tmux-foreign "got" "$out"
out="$(FAKE_FAIL_PANE_PID=1 TMUX=/tmp/s,1,0 TMUX_PANE=%3 sc __mux_backend)"
[ -z "$out" ] && pass backend-tmux-query-fails "pane pid query fails -> no backend" || bad backend-tmux-query-fails "got" "$out"
out="$(FAKE_PANE_PID='' TMUX=/tmp/s,1,0 TMUX_PANE=%3 sc __mux_backend)"
[ -z "$out" ] && pass backend-tmux-query-blank "pane pid query prints nothing -> no backend" || bad backend-tmux-query-blank "got" "$out"
# scs <code>: sc with the recording screen first on PATH
scs() { PATH="$T/scrstub:$PATH" sc "$1"; }
out="$(STY=$$.x WINDOW=2 scs __mux_backend)"
[ -z "$out" ] && pass backend-screen-is-none "claude in screen (STY + WINDOW, no tmux) -> no backend" || bad backend-screen-is-none "got" "$out"
out="$(TMUX=/tmp/s,1,0 scs __mux_backend)"
[ -z "$out" ] && pass backend-no-pane "TMUX without TMUX_PANE -> no backend" || bad backend-no-pane "got" "$out"
out="$(TMUX_PANE=%3 scs __mux_backend)"
[ -z "$out" ] && pass backend-halves "TMUX_PANE alone -> no backend" || bad backend-halves "got" "$out"
# claude in a screen started inside a tmux pane, screen's first attacher still running: the pane is an
# ancestor (pane shell -> screen -> SCREEN -> shell -> claude), with screen in between
# (a chain's first wrapper stands for the pane's shell: the chain is reparented once chain() returns)
anc() { local p="$1" i; for ((i = 0; i < $2; i++)); do p="$(pp "$p")"; done; printf '%s' "$p"; }
cp1="$(chain tmux screen)"; cp3="$(chain tmux SCREEN)"; cp4="$(chain tmux)"; cp5="$(chain tmux screenkey)"
out="$(FAKE_PANE_PID="$(anc "$cp1" 3)" SC_CLAUDE_PID="$cp1" TMUX=/tmp/s,1,0 TMUX_PANE=%3 STY=123.x WINDOW=2 scs __mux_backend)"
[ -z "$out" ] && pass backend-screen-inside-tmux "TMUX + STY, a screen process between the pane and claude -> no backend" || bad backend-screen-inside-tmux "got" "$out"
out="$(FAKE_PANE_PID="$(anc "$cp3" 3)" SC_CLAUDE_PID="$cp3" TMUX=/tmp/s,1,0 TMUX_PANE=%3 STY=123.x WINDOW=2 scs __mux_backend)"
[ -z "$out" ] && pass backend-SCREEN-inside-tmux "the same with the process named SCREEN -> no backend" || bad backend-SCREEN-inside-tmux "got" "$out"
out="$(FAKE_PANE_PID="$(anc "$cp5" 3)" SC_CLAUDE_PID="$cp5" TMUX=/tmp/s,1,0 TMUX_PANE=%3 STY=123.x WINDOW=2 scs __mux_backend)"
[ "$out" = "tmux /tmp/s %3" ] && pass backend-screenkey-not-screen "a process named screenkey between the pane and claude is not screen -> tmux" || bad backend-screenkey-not-screen "got" "$out"
cp2="$(chain SCREEN tmux)"
out="$(FAKE_PANE_PID=$cp2 SC_CLAUDE_PID="$cp2" TMUX=/tmp/s,1,0 TMUX_PANE=%3 STY=123.x WINDOW=2 scs __mux_backend)"
[ "$out" = "tmux /tmp/s %3" ] && pass backend-tmux-inside-screen "tmux opened inside screen (the launcher) -> tmux" || bad backend-tmux-inside-screen "got" "$out"
out="$(FAKE_PANE_PID="$(anc "$cp4" 2)" SC_CLAUDE_PID="$cp4" TMUX=/tmp/s,1,0 TMUX_PANE=%3 STY=123.x WINDOW=2 scs __mux_backend)"
[ "$out" = "tmux /tmp/s %3" ] && pass backend-tmux-with-sty "TMUX + a stale STY, no screen process between the pane and claude -> tmux" || bad backend-tmux-with-sty "got" "$out"
env TMUX=/tmp/t,1,0 TMUX_PANE=%9 "$SLEEP_BIN" 30 & ep1=$!
env -i "$SLEEP_BIN" 30 & ep2=$!
env STY=$$.y WINDOW=4 TMUX=/tmp/u,1,0 "$SLEEP_BIN" 30 & ep3=$!
sleep 0.2
out="$(SC_CLAUDE_PID="$ep1" scs __mux_backend)"
[ "$out" = "tmux /tmp/t %9" ] && pass backend-environ "nothing in the hook env -> /proc/<claude>/environ" || bad backend-environ "got" "$out"
out="$(SC_CLAUDE_PID="$ep3" scs __mux_backend)"
[ -z "$out" ] && pass backend-environ-screen-is-none "environ STY + WINDOW (TMUX without pane) -> no backend" || bad backend-environ-screen-is-none "got" "$out"
out="$(SC_CLAUDE_PID="$ep1" TMUX_PANE=%1 scs __mux_backend)"
[ -z "$out" ] && pass backend-one-source "any var in the hook env -> environ not mixed in" || bad backend-one-source "got" "$out"
out="$(SC_CLAUDE_PID="$ep2" scs __mux_backend)"
[ -z "$out" ] && pass backend-none "nothing anywhere -> empty" || bad backend-none "got" "$out"
# Headless claude (-p / --print) has no input box to type into. The trailing
# `; :` keeps bash from exec'ing sleep, so the cmdline stays as written.
bash -c 'sleep 30; :' claude -p 'fix it' & hp1=$!
bash -c 'sleep 30; :' claude --print & hp2=$!
bash -c 'sleep 30; :' claude 'explain -p' --model x & hp3=$!
sleep 0.2
out="$(SC_CLAUDE_PID="$hp1" TMUX=/tmp/s,1,0 TMUX_PANE=%3 scs __mux_backend)"
[ -z "$out" ] && pass backend-headless-p "claude started with -p -> no backend" || bad backend-headless-p "got" "$out"
out="$(SC_CLAUDE_PID="$hp2" TMUX=/tmp/s,1,0 TMUX_PANE=%3 scs __mux_backend)"
[ -z "$out" ] && pass backend-headless-print "claude started with --print -> no backend" || bad backend-headless-print "got" "$out"
out="$(SC_CLAUDE_PID="$hp3" TMUX=/tmp/s,1,0 TMUX_PANE=%3 scs __mux_backend)"
[ "$out" = "tmux /tmp/s %3" ] && pass backend-interactive-args "-p only inside another argument -> backend kept" || bad backend-interactive-args "got" "$out"
kill "$hp1" "$hp2" "$hp3" 2>/dev/null
mkdir -p "$T/notmux"; ln -s "$T/scrstub/screen" "$T/notmux/screen"; ln -s "$(command -v dirname)" "$T/notmux/dirname"
if [ -z "$(PATH="$T/notmux" command -v tmux)" ]; then
  out="$(TMUX=/tmp/s,1,0 TMUX_PANE=%3 STY=$$.x WINDOW=2 PATH="$T/notmux" "$BASH" -c '. "$1"; __mux_backend' _ "$T/smart-compact-common.sh")"
  [ -z "$out" ] && pass backend-no-binary "no tmux binary, screen vars too -> empty" || bad backend-no-binary "got" "$out"
else
  bad backend-no-binary "isolation" "tmux found under the stub PATH"
fi
[ ! -s "$SCR_LOG" ] && pass backend-never-runs-screen "detection never runs screen" || bad backend-never-runs-screen "no calls" "$(cat "$SCR_LOG")"
out="$(grep -v ' display-message -p -t [^ ]* #{pane_pid}$' "$FAKE_LOG")"
[ -z "$out" ] && pass backend-no-calls "detection only asks tmux for the pane pid, never screen" || bad backend-no-calls "log" "$out"
unset FAKE_PANE_PID
# __proc_claude_pid walks /proc: claude -> 'a) b' -> bash; comm with ') ' does not confuse the stat parse
"$PR_D/claude" "$PR_D/a) b" bash -c 'unset SC_CLAUDE_PID; . "$1"; __proc_claude_pid > "$2"' _ "$T/smart-compact-common.sh" "$T/cpid" & wp=$!
wait "$wp"
[ "$(cat "$T/cpid")" = "$wp" ] && pass claude-pid-walk "nearest ancestor named claude, through a comm holding ') '" || bad claude-pid-walk "got" "$(cat "$T/cpid") want $wp"
out="$(SC_CLAUDE_PID=4242 sc __proc_claude_pid)"
[ "$out" = 4242 ] && pass claude-pid-env "SC_CLAUDE_PID wins" || bad claude-pid-env "got" "$out"
# Orphaned (double fork), so the claude session running these tests is no longer an ancestor.
( bash -c 'sleep 0.3; unset SC_CLAUDE_PID; . "$1"; __proc_claude_pid > "$2.tmp"; mv "$2.tmp" "$2"' _ "$T/smart-compact-common.sh" "$T/cpid-none" & )
for i in $(seq 50); do [ -e "$T/cpid-none" ] && break; sleep 0.1; done
out="$(cat "$T/cpid-none" 2>/dev/null || echo missing)"
[ -z "$out" ] && pass claude-pid-none "no claude ancestor -> empty" || bad claude-pid-none "got" "$out"
kill "$cp1" "$cp2" "$cp3" "$cp4" "$cp5" "$ep1" "$ep2" "$ep3" "$up" 2>/dev/null
wait 2>/dev/null

# ---- input box ----
NB=$'\xc2\xa0'; RULE='────────────────────'
export FAKE_SCREEN="$T/screen.txt"
tfix() { printf '%s\n' "$@" > "$FAKE_SCREEN"; }
ibs() { FAKE_CURSOR="$1" sc "__mux_inputbox_state $2"; }
HIST=('● old output' '❯ an earlier prompt' '')
tfix "${HIST[@]}" "$RULE" "❯$NB" "$RULE" '  ? for shortcuts'
: > "$FAKE_LOG"
out="$(ibs '2 4 0' 'tmux /tmp/s %3')"
[ "$out" = empty ] && pass box-tmux-empty "empty box, cursor col 2 of the box row -> empty" || bad box-tmux-empty "got" "$out"
grep -qxF 'tmux -S /tmp/s capture-pane -p -t %3' "$FAKE_LOG" && grep -qxF 'tmux -S /tmp/s display-message -p -t %3 #{cursor_x} #{cursor_y} #{pane_in_mode}' "$FAKE_LOG" \
  && pass box-tmux-target "capture-pane and display-message aimed at -S <socket> -t <pane>" || bad box-tmux-target "log" "$(cat "$FAKE_LOG")"
out="$(ibs '2 1 0' 'tmux /tmp/s %3')"
[ "$out" = draft ] && pass box-tmux-wrong-row "cursor col 2 but not on the box row -> draft" || bad box-tmux-wrong-row "got" "$out"
tfix "${HIST[@]}" "$RULE" "❯${NB}Try \"fix lint errors\"" "$RULE" '  ? for shortcuts'
out="$(ibs '2 4 0' 'tmux /tmp/s %3')"
[ "$out" = placeholder ] && pass box-tmux-placeholder "text, cursor right after the prompt -> placeholder" || bad box-tmux-placeholder "got" "$out"
out="$(ibs '24 4 0' 'tmux /tmp/s %3')"
[ "$out" = draft ] && pass box-tmux-draft1 "text, cursor after it -> draft" || bad box-tmux-draft1 "got" "$out"
tfix "${HIST[@]:0:2}" '                              ctrl+g to edit in Vim' "$RULE" "❯${NB}123" '  456' "$RULE" '  ? for shortcuts'
out="$(ibs '5 5 0' 'tmux /tmp/s %3')"
[ "$out" = draft ] && pass box-tmux-draft2 "two-line draft 123/456, cursor col 5 of the second row -> draft" || bad box-tmux-draft2 "got" "$out"
out="$(ibs '2 3 0' 'tmux /tmp/s %3')"
[ "$out" = draft ] && pass box-tmux-draft2-home "two box lines, cursor at the prompt -> still draft" || bad box-tmux-draft2-home "got" "$out"
# Claude Code writes the session name into the top border: rules, a space, the
# name, a space and one more rule (seen on agf as 106 ─ + " AGF-#184 ─").
LABELED="${RULE}${RULE}${RULE}${RULE}${RULE} AGF-#184 ─"
tfix "${HIST[@]}" "$LABELED" "❯$NB" "$RULE" '  ? for shortcuts'
out="$(ibs '2 4 0' 'tmux /tmp/s %3')"
[ "$out" = empty ] && pass box-tmux-labeled-top "session name inside the top border -> still a box, empty" || bad box-tmux-labeled-top "got" "$out"
tfix "${HIST[@]}" "$LABELED" "❯${NB}hello" "$RULE" '  ? for shortcuts'
out="$(ibs '7 4 0' 'tmux /tmp/s %3')"
[ "$out" = draft ] && pass box-tmux-labeled-top-draft "session name inside the top border, text typed -> draft" || bad box-tmux-labeled-top-draft "got" "$out"
tfix "${HIST[@]}" "──── not a border" "❯$NB" "$RULE" '  ? for shortcuts'
out="$(ibs '2 4 0' 'tmux /tmp/s %3')"
[ "$out" = unsure ] && pass box-tmux-short-label-top "4 ─ then text is not a top border -> unsure" || bad box-tmux-short-label-top "got" "$out"
tfix "${HIST[@]}" "${RULE} AGF-#184" "❯$NB" "$RULE" '  ? for shortcuts'
out="$(ibs '2 4 0' 'tmux /tmp/s %3')"
[ "$out" = unsure ] && pass box-tmux-label-no-closing-rule "name without the closing ' ─' is not a top border -> unsure" || bad box-tmux-label-no-closing-rule "got" "$out"
tfix "${HIST[@]}" "${RULE}text ─" "❯$NB" "$RULE" '  ? for shortcuts'
out="$(ibs '2 4 0' 'tmux /tmp/s %3')"
[ "$out" = unsure ] && pass box-tmux-glued-text-top "text glued to the rules (no space) is not a top border -> unsure" || bad box-tmux-glued-text-top "got" "$out"
tfix "${HIST[@]}" "$RULE" "❯${NB}hello" '  ─' '' "$RULE" '  ? for shortcuts'
out="$(ibs '2 4 0' 'tmux /tmp/s %3')"
[ "$out" = draft ] && pass box-tmux-indented-rule "a draft line of ─ indented two spaces is not the bottom rule -> draft" || bad box-tmux-indented-rule "got" "$out"
tfix "${HIST[@]}" "$RULE" "❯${NB}hello" '───' "$RULE" '  ? for shortcuts'
out="$(ibs '2 4 0' 'tmux /tmp/s %3')"
[ "$out" = draft ] && pass box-tmux-short-rule "an unindented line of 3 ─ is not a rule -> draft" || bad box-tmux-short-rule "got" "$out"
tfix "${HIST[@]}" "❯$NB" '  ? for shortcuts'
out="$(ibs '2 3 0' 'tmux /tmp/s %3')"
[ "$out" = unsure ] && pass box-tmux-no-rules "no rows of ─ -> unsure" || bad box-tmux-no-rules "got" "$out"
tfix "${HIST[@]}" "$RULE" '❯ an earlier prompt' "$RULE"
out="$(ibs '2 4 0' 'tmux /tmp/s %3')"
[ "$out" = unsure ] && pass box-tmux-history "❯ + ASCII space (history) is not the box -> unsure" || bad box-tmux-history "got" "$out"
tfix "${HIST[@]}" "$RULE" "❯$NB" "$RULE"
out="$(FAKE_FAIL_CURSOR=1 ibs '2 4' 'tmux /tmp/s %3')"
[ "$out" = unsure ] && pass box-tmux-no-cursor "cursor query fails -> unsure" || bad box-tmux-no-cursor "got" "$out"
out="$(ibs '' 'tmux /tmp/s %3')"
[ "$out" = unsure ] && pass box-tmux-blank-cursor "cursor query prints nothing -> unsure" || bad box-tmux-blank-cursor "got" "$out"
out="$(ibs '2 4 1' 'tmux /tmp/s %3')"
[ "$out" = unsure ] && pass box-tmux-copy-mode "empty box but the pane is in copy mode -> unsure" || bad box-tmux-copy-mode "got" "$out"
out="$(ibs '2 4 0' 'tmux /tmp/s %3')"
[ "$out" = empty ] && pass box-tmux-not-in-mode "empty box, pane_in_mode 0 -> empty" || bad box-tmux-not-in-mode "got" "$out"
out="$(ibs '2 4' 'tmux /tmp/s %3')"
[ "$out" = unsure ] && pass box-tmux-no-mode-field "answer without pane_in_mode -> unsure" || bad box-tmux-no-mode-field "got" "$out"
# copy mode is not left unless the caller asks (BOX_LEAVE_COPY_MODE=idle, below). The pane's cursor answer lives in a
# file of its own here, so a cancel can change it.
MD="$T/modes"; mkdir -p "$MD"; cp "$FAKE_SCREEN" "$MD/%3"
ibm() {  # <cursor before> <cursor after a cancel that works, or "fail"> [BOX_LEAVE_COPY_MODE]
  printf '%s\n' "$1" > "$MD/%3.cursor"; : > "$FAKE_LOG"
  local on="printf '%s\n' '$2' > '$MD/%3.cursor'"; [ "$2" = fail ] && on='exit 1'
  FAKE_SCREEN_DIR="$MD" FAKE_ON_SEND="$on" BOX_LEAVE_COPY_MODE="${3:-}" sc "__mux_inputbox_state tmux /tmp/s %3"
}
xkeys() { grep -c ' send-keys ' "$FAKE_LOG"; }
out="$(ibm '2 4 1' '2 4 0')"
[ "$out|$(xkeys)" = "unsure|0" ] && pass box-tmux-copy-mode-not-asked "copy mode, the caller did not ask to leave it -> unsure, no key sent" || bad box-tmux-copy-mode-not-asked "got" "$out|$(cat "$FAKE_LOG")"

# copy mode left once the user is idle (BOX_LEAVE_COPY_MODE=idle, #147): __box_copy_mode keeps the time of the last
# change of the copy mode values (scroll position, cursor, selection) in <dir>/smart-compact-copy-mode and cancels once
# they held still for SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC. The pane's copy mode values live in $MD/%3.copy. Looks are
# less than the idle time apart, as the forced flow's every 2 s are: a gap of the idle time starts the time again.
CMD="$T/cmdir"; mkdir -p "$CMD"
cm_reset() { rm -f "$CMD/smart-compact-copy-mode"; printf '%s\n' "$1" > "$MD/%3.cursor"; printf '%s\n' "${2:-copy-mode|0|2|27|0||||}" > "$MD/%3.copy"; : > "$FAKE_LOG"; }
cm() {  # [<cursor after a cancel that works, or "fail">]: one __box_copy_mode, "<output> rc=<rc>"
  local on="printf '%s\n' '${1:-2 4 0}' > '$MD/%3.cursor'"; [ "${1:-}" = fail ] && on='exit 1'
  FAKE_SCREEN_DIR="$MD" FAKE_ON_SEND="$on" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC="${IDLE:-0.6}" \
    sc "__box_copy_mode /tmp/s %3 '$CMD'; echo \" rc=\$?\"" | tr -d '\n'
}
cm_reset '2 4 1'
out="$(cm)"
[ "$out|$(xkeys)|$([ -s "$CMD/smart-compact-copy-mode" ] && echo kept)" = "wait rc=1|0|kept" ] && pass copy-idle-first-look "copy mode seen for the first time -> wait (rc 1), no cancel, the timer kept in the session dir" || bad copy-idle-first-look "got" "$out|$(cat "$FAKE_LOG")"
sleep 0.3; out="$(cm)"
[ "$out|$(xkeys)" = "wait rc=1|0" ] && pass copy-idle-not-yet "values unchanged for less than the idle time -> still wait" || bad copy-idle-not-yet "got" "$out|$(cat "$FAKE_LOG")"
sleep 0.4; out="$(cm)"
[ "$out|$(xkeys)|$(grep -c '^tmux -S /tmp/s send-keys -t %3 -X cancel$' "$FAKE_LOG")|$([ -e "$CMD/smart-compact-copy-mode" ] && echo kept || echo gone)" = "off rc=0|1|1|gone" ] && pass copy-idle-cancel "values unchanged for the idle time -> one -X cancel, out of the mode: off (rc 0), the timer dropped" || bad copy-idle-cancel "got" "$out|$(cat "$FAKE_LOG")"
# every change starts the time again: scroll, cursor, selection
cm_reset '2 4 1'; cm >/dev/null
for v in 'copy-mode|3|2|27|0||||' 'copy-mode|3|5|20|0||||' 'copy-mode|3|5|20|1|5|20|5|20' 'copy-mode|3|5|19|1|5|20|5|19'; do
  sleep 0.4; printf '%s\n' "$v" > "$MD/%3.copy"; out="$(cm)"
  [ "$out" = "wait rc=1" ] || break
done
[ "$out|$(xkeys)" = "wait rc=1|0" ] && pass copy-idle-change-restarts "scroll, cursor and selection changes 0.4 s apart (idle 0.6 s) -> waits throughout, no cancel" || bad copy-idle-change-restarts "got" "$out|$(cat "$FAKE_LOG")"
sleep 0.4; out="$(cm)"
[ "$out|$(xkeys)" = "wait rc=1|0" ] && pass copy-idle-counted-from-change "0.4 s after the last change (0.8 s after the one before) -> still wait" || bad copy-idle-counted-from-change "got" "$out"
sleep 0.3; out="$(cm)"
[ "$out|$(xkeys)" = "off rc=0|1" ] && pass copy-idle-after-last-change "idle time after the last change -> cancel, off" || bad copy-idle-after-last-change "got" "$out|$(cat "$FAKE_LOG")"
# the user left copy mode: off at once, the timer dropped, no key
cm_reset '2 4 1'; cm >/dev/null; printf '2 4 0\n' > "$MD/%3.cursor"; out="$(cm)"
[ "$out|$(xkeys)|$([ -e "$CMD/smart-compact-copy-mode" ] && echo kept || echo gone)" = "off rc=0|0|gone" ] && pass copy-idle-user-left "the user left copy mode -> off (rc 0) at once, no key, the timer dropped" || bad copy-idle-user-left "got" "$out|$(cat "$FAKE_LOG")"
# a mode -X cancel cannot leave (clock-mode), or another mode under the copy mode: stuck, one cancel per idle time
cm_reset '2 4 1' 'clock-mode||||||||'; cm >/dev/null; sleep 0.4; cm >/dev/null; sleep 0.3; out="$(cm fail)"
[ "$out|$(xkeys)" = "stuck rc=2|1" ] && pass copy-idle-stuck "clock-mode idle for the idle time -> one -X cancel that fails: stuck (rc 2)" || bad copy-idle-stuck "got" "$out|$(cat "$FAKE_LOG")"
: > "$FAKE_LOG"; out="$(cm fail)"
[ "$out|$(xkeys)" = "wait rc=1|0" ] && pass copy-idle-stuck-restarts "the look after a failed cancel -> the time starts again, no second cancel at once" || bad copy-idle-stuck-restarts "got" "$out|$(cat "$FAKE_LOG")"
cm_reset '2 4 3' 'tree-mode||||||||'; cm >/dev/null; sleep 0.4; cm >/dev/null; sleep 0.3; out="$(cm '2 4 1')"
[ "$out|$(xkeys)" = "stuck rc=2|1" ] && pass copy-idle-mode-under "choose-tree over copy mode: the cancel leaves one mode, still in a mode -> stuck" || bad copy-idle-mode-under "got" "$out|$(cat "$FAKE_LOG")"
# a timer of another pane, or one nobody looked at for the idle time, starts again
cm_reset '2 4 1'; printf '/tmp/s %%9\n1 1\ncopy-mode|0|2|27|0||||\n' > "$CMD/smart-compact-copy-mode"; out="$(cm)"
[ "$out|$(xkeys)" = "wait rc=1|0" ] && pass copy-idle-other-pane "a timer kept for another pane (same values, long ago) -> starts again: wait" || bad copy-idle-other-pane "got" "$out|$(cat "$FAKE_LOG")"
cm_reset '2 4 1'; cm >/dev/null
read -r k1 k2 < "$CMD/smart-compact-copy-mode"
{ printf '%s %s\n' "$k1" "$k2"; printf '%s %s\n' 1000000 1000000; sed -n 3p "$CMD/smart-compact-copy-mode"; } > "$CMD/t" && mv "$CMD/t" "$CMD/smart-compact-copy-mode"
out="$(cm)"
[ "$out|$(xkeys)" = "wait rc=1|0" ] && pass copy-idle-stale "a timer of this pane nobody looked at for the idle time (the user may have left and come back) -> starts again: wait" || bad copy-idle-stale "got" "$out|$(cat "$FAKE_LOG")"
# through __mux_inputbox_state
ibi() {  # <dir or ''>: __mux_inputbox_state with BOX_LEAVE_COPY_MODE=idle
  FAKE_SCREEN_DIR="$MD" FAKE_ON_SEND="printf '2 4 0\n' > '$MD/%3.cursor'" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=0.6 \
    BOX_LEAVE_COPY_MODE=idle BOX_COPY_MODE_DIR="$1" sc "__mux_inputbox_state tmux /tmp/s %3"
}
cm_reset '2 4 1'; out="$(ibi "$CMD")"
[ "$out|$(xkeys)" = "unsure|0" ] && pass box-idle-wait "BOX_LEAVE_COPY_MODE=idle, the user not idle yet -> unsure, no key" || bad box-idle-wait "got" "$out|$(cat "$FAKE_LOG")"
sleep 0.4; ibi "$CMD" >/dev/null; sleep 0.3; out="$(ibi "$CMD")"
[ "$out|$(xkeys)" = "empty|1" ] && pass box-idle-left "BOX_LEAVE_COPY_MODE=idle, idle for the idle time -> one -X cancel, looked at again: empty" || bad box-idle-left "got" "$out|$(cat "$FAKE_LOG")"
cm_reset '2 4 1'; out="$(ibi '')"; sleep 0.4; ibi '' >/dev/null; sleep 0.3; out="$out $(ibi '')"
[ "$out|$(xkeys)" = "unsure unsure|0" ] && pass box-idle-no-dir "BOX_LEAVE_COPY_MODE=idle with no BOX_COPY_MODE_DIR -> never cancels: unsure" || bad box-idle-no-dir "got" "$out|$(cat "$FAKE_LOG")"
# the pane in no mode: the box is read as usual, no key, no timer
cm_reset '2 4 0'; out="$(ibi "$CMD")"
[ "$out|$(xkeys)|$([ -e "$CMD/smart-compact-copy-mode" ] && echo kept || echo gone)" = "empty|0|gone" ] && pass box-idle-not-in-mode "BOX_LEAVE_COPY_MODE=idle, pane_in_mode 0 -> empty, no key, no timer" || bad box-idle-not-in-mode "got" "$out|$(cat "$FAKE_LOG")"

# leaving copy mode by hand drops the timer at the look that sees it, so coming back at the same spot starts over
cm_reset '2 4 1'; ibi "$CMD" >/dev/null; sleep 0.4
printf '2 4 0\n' > "$MD/%3.cursor"; ibi "$CMD" >/dev/null; sleep 0.3
printf '2 4 1\n' > "$MD/%3.cursor"; out="$(ibi "$CMD")"
[ "$out|$(xkeys)" = "unsure|0" ] && pass box-idle-reentry "left by hand, back at the same spot 0.7 s after the first look (idle 0.6 s) -> the time starts again: unsure, no cancel" || bad box-idle-reentry "got" "$out|$(cat "$FAKE_LOG")"
# a pane that cannot be read: stuck, and the timer starts again (never an earlier cancel)
cm_reset '2 4 1'; cm >/dev/null
out="$(FAKE_FAIL_CURSOR=1 cm)"
[ "$out|$([ -e "$CMD/smart-compact-copy-mode" ] && echo kept || echo gone)" = "stuck rc=2|gone" ] && pass copy-idle-unreadable "the copy mode query fails -> stuck, the timer dropped" || bad copy-idle-unreadable "got" "$out"
# looks further apart than the idle time (idle shorter than the poll): still left, not started over each time
cm_reset '2 4 1'; IDLE=0.3 cm >/dev/null; sleep 0.5; out="$(IDLE=0.3 cm)"
[ "$out|$(xkeys)" = "off rc=0|1" ] && pass copy-idle-poll-longer "idle 0.3 s, looks 0.5 s apart -> the second look cancels" || bad copy-idle-poll-longer "got" "$out|$(cat "$FAKE_LOG")"
# a session dir that cannot be written: the timer goes to a file of the pane's under the temp dir, with a note
cm_reset '2 4 1'
cmx() { FAKE_SCREEN_DIR="$MD" FAKE_ON_SEND="printf '2 4 0\n' > '$MD/%3.cursor'" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=0.6 \
  sc "__box_copy_mode /tmp/s %3 '$T/no-such-dir'; echo \" rc=\$?\"" 2>"$T/cmx.err" | tr -d '\n'; }
out="$(cmx)"; sleep 0.4; cmx >/dev/null; sleep 0.3; out="$out $(cmx)"
[ "$out|$(xkeys)|$(grep -c 'copy mode' "$T/cmx.err")" = "wait rc=1 off rc=0|1|0" ] && pass copy-idle-dir-fallback "session dir missing -> timed in the temp dir: wait, then off after the idle time" || bad copy-idle-dir-fallback "got" "$out|$(cat "$FAKE_LOG")|$(cat "$T/cmx.err")"
cm_reset '2 4 1'; cmx >/dev/null
grep -q 'copy mode' "$T/cmx.err" && pass copy-idle-dir-fallback-note "the timer started outside the session dir -> a note on stderr" || bad copy-idle-dir-fallback-note "stderr" "$(cat "$T/cmx.err")"
# (round 6) the session dir can be written, but writing the timer there fails (a full disk, a quota): the timer goes to
# the pane's file under the temp dir all the same (with the note), copy mode is not left at once, and later looks read
# that file; once copy mode is left, neither file is kept
cmf() { FAKE_SCREEN_DIR="$MD" FAKE_ON_SEND="printf '2 4 0\n' > '$MD/%3.cursor'" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=0.6 \
  sc "mktemp() { case \"\$1\" in '$CMD'/*) return 1 ;; esac; command mktemp \"\$@\"; }; __box_copy_mode /tmp/s %3 '$CMD'; echo \" rc=\$?\"" 2>"$T/cmf.err" | tr -d '\n'; }
CMB="$(sc "__box_key /tmp/s %3")".copy-mode
cm_reset '2 4 1'; rm -f "$CMB"; out="$(cmf)"; note="$(grep -c 'is kept in' "$T/cmf.err")"; sleep 0.4; cmf >/dev/null; sleep 0.3; out="$out $(cmf)"
[ "$out|$(xkeys)|$note|$(ls "$CMD"/smart-compact-copy-mode* "$CMB" 2>/dev/null | wc -l)" = "wait rc=1 off rc=0|1|1|0" ] \
  && pass copy-idle-write-fallback "writing in the session dir fails -> timed in the temp dir: wait, then off after the idle time, no file kept" \
  || bad copy-idle-write-fallback "got" "$out|$(cat "$FAKE_LOG")|$note|$(cat "$T/cmf.err")"
# __box_cleared (1 s after a Ctrl+S) does not count looks while the user works in copy mode
cm_reset '2 4 1'
( sleep 1.6; printf '2 4 0\n' > "$MD/%3.cursor" ) & FLIP=$!
out="$(FAKE_SCREEN_DIR="$MD" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=30 BOX_LEAVE_COPY_MODE=idle BOX_COPY_MODE_DIR="$CMD" \
  sc "__box_cleared tmux /tmp/s %3 && echo cleared || echo not")"
wait "$FLIP"
[ "$out|$(xkeys)" = "cleared|0" ] && pass box-cleared-copy-wait "copy mode for 1.6 s, then an empty box -> cleared (the 1 s wait does not run out in copy mode), no cancel" || bad box-cleared-copy-wait "got" "$out|$(cat "$FAKE_LOG")"

# only copy mode counts as someone reading: clock-mode reads as an unreadable box, not as a wait for the user
cm_reset '2 4 1' 'clock-mode||||||||'
out="$(FAKE_SCREEN_DIR="$MD" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=30 BOX_LEAVE_COPY_MODE=idle BOX_COPY_MODE_DIR="$CMD" \
  sc "__box_copy_waiting tmux /tmp/s %3 && echo waiting || echo no")"
cm_reset '2 4 1'
out="$out $(FAKE_SCREEN_DIR="$MD" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=30 BOX_LEAVE_COPY_MODE=idle BOX_COPY_MODE_DIR="$CMD" \
  sc "__box_copy_waiting tmux /tmp/s %3 && echo waiting || echo no")"
[ "$out" = "no waiting" ] && pass box-copy-waiting-copy-only "clock-mode -> not a wait for the user; copy mode -> waiting" || bad box-copy-waiting-copy-only "got" "$out"

# (round 2, M1) copy mode left between the look that read unsure and the next one: "just left", the caller reads again
cw() { FAKE_SCREEN_DIR="$MD" FAKE_ON_SEND="printf '2 4 0\n' > '$MD/%3.cursor'" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC="${IDLE:-30}" \
  BOX_LEAVE_COPY_MODE=idle BOX_COPY_MODE_DIR="$CMD" sc "__box_copy_waiting tmux /tmp/s %3; echo \$?"; }
cm_reset '2 4 1'; cw >/dev/null; printf '2 4 0\n' > "$MD/%3.cursor"; out="$(cw) $(cw)"
[ "$out" = "2 1" ] && pass box-copy-waiting-user-left "left by hand since the last look -> 2 (read again), then 1 (not a wait)" || bad box-copy-waiting-user-left "got" "$out"
cm_reset '2 4 1'; IDLE=0.3 cw >/dev/null; sleep 0.4; out="$(IDLE=0.3 cw)"
[ "$out|$(xkeys)" = "2|1" ] && pass box-copy-waiting-idle-left "the idle time runs out at this look: cancelled -> 2 (read again)" || bad box-copy-waiting-idle-left "got" "$out|$(cat "$FAKE_LOG")"
# (round 2, M6) the timer kept in the temp dir: dropped too when the user leaves, and its note printed once
cm_reset '2 4 1'; rm -f "$SC_TMP_BASE"/smart-compact-box-*.copy-mode
cmx >/dev/null; n1="$(grep -c 'copy mode' "$T/cmx.err")"
printf 'copy-mode|0|9|9|0||||\n' > "$MD/%3.copy"; cmx >/dev/null; n2="$(grep -c 'copy mode' "$T/cmx.err")"
had="$(ls "$SC_TMP_BASE"/smart-compact-box-*.copy-mode 2>/dev/null | wc -l)"
printf '2 4 0\n' > "$MD/%3.cursor"
FAKE_SCREEN_DIR="$MD" BOX_LEAVE_COPY_MODE=idle BOX_COPY_MODE_DIR="$T/no-such-dir" sc "__mux_inputbox_state tmux /tmp/s %3" >/dev/null
left="$(ls "$SC_TMP_BASE"/smart-compact-box-*.copy-mode 2>/dev/null | wc -l)"
[ "$n1|$n2|$had|$left" = "1|0|1|0" ] && pass copy-idle-fallback-once-cleared "temp dir timer: one note (none when the values change), dropped when the user leaves" || bad copy-idle-fallback-once-cleared "n1|n2|had|left" "$n1|$n2|$had|$left"
# (round 2, M3) Ctrl+S's wait for an empty box in copy mode stops at SMART_COMPACT_SEND_COPY_MODE_MAX_SEC: 1, BOX_COPY_GAVE_UP=1
cm_reset '2 4 1'; t0=$(date +%s)
out="$(FAKE_SCREEN_DIR="$MD" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=30 SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=1 BOX_LEAVE_COPY_MODE=idle BOX_COPY_MODE_DIR="$CMD" \
  sc "__box_cleared tmux /tmp/s %3; echo \"rc=\$? gave_up=\$BOX_COPY_GAVE_UP\"")"
[ "$out|$([ $(( $(date +%s) - t0 )) -le 4 ] && echo soon)" = "rc=1 gave_up=1|soon" ] && pass box-cleared-copy-cap "copy mode past the send's copy mode limit (1 s) -> 1 with BOX_COPY_GAVE_UP=1" || bad box-cleared-copy-cap "got" "$out"
# (round 2, M5) the hook's end cannot be written: the control side does not move its own end either (and says so)
now=$(date +%s)
out="$(sc "SEND_TOK='1 2 3' SEND_COPY_CAP=$((now + 100)) SEND_HARD_END=$now SEND_END=$((now - 2)) SEND_EXTEND='$T/no-such-dir/x'; __send_extend; echo \"\$SEND_HARD_END \$SEND_END\"" 2>"$T/ext.err")"
[ "$out|$(grep -c 'cannot' "$T/ext.err")" = "$now $((now - 2))|1" ] && pass send-extend-write-fails "SEND_EXTEND cannot be written -> both ends stay, one note" || bad send-extend-write-fails "got" "$out|$(cat "$T/ext.err")"

# (round 3, N3) the hook's end cannot be written: its note once per send, not at every look
now=$(date +%s)
sc "SEND_TOK='1 2 3' SEND_COPY_CAP=$((now + 100)) SEND_HARD_END=$now SEND_END=$((now - 2)) SEND_EXTEND='$T/no-such-dir/x'; __send_extend; sleep 1.1; __send_extend" 2>"$T/ext2.err" >/dev/null
[ "$(grep -c 'cannot' "$T/ext2.err")" = 1 ] && pass send-extend-note-once "two failed writes a second apart -> one note" || bad send-extend-note-once "stderr" "$(cat "$T/ext2.err")"

# a screen backend (a state written before smart compact dropped screen) is no backend: nothing runs screen
: > "$SCR_LOG"
out="$(FAKE_CURSOR='2 4' scs "__mux_inputbox_state screen 123.x 2")"
[ "$out|$(cat "$SCR_LOG")" = "unsure|" ] && pass inputbox-screen-backend-unsure "screen <sty> <window> -> unsure, screen never run" || bad inputbox-screen-backend-unsure "unsure|" "$out|$(cat "$SCR_LOG")"
out="$(ibs '2 4' '')"
[ "$out" = unsure ] && pass box-no-backend "no backend words -> unsure" || bad box-no-backend "got" "$out"

# A queued message (#101): Claude Code 2.1.346 draws `⎿  Queued · ctrl+x ctrl+s to send now` above
# the box, and an empty box reads `Press up to edit queued messages` with the cursor at column 2.
# Nothing may be typed then: the state is queued, not placeholder (or draft).
QL='  ⎿  Queued · ctrl+x ctrl+s to send now' QB='Press up to edit queued messages'
tfix "${HIST[@]}" '❯ during-hook' "$QL" '' '✻ Puttering… (5s)' '  ⎿  Tip: x' '' "$RULE" "❯${NB}$QB" "$RULE" '  ? for shortcuts'
out="$(ibs '2 10 0' 'tmux /tmp/s %3')"
[ "$out" = queued ] && pass box-tmux-queued "Queued line above, the box shows the queued hint at col 2 -> queued" || bad box-tmux-queued "got" "$out"
tfix "${HIST[@]}" '❯ during-hook' "$QL" '' "$RULE" "❯${NB}fix the bug" "$RULE" '  ? for shortcuts'
out="$(ibs '13 7 0' 'tmux /tmp/s %3')"
[ "$out" = queued ] && pass box-tmux-queued-draft "Queued line above a draft (the restored prompt) -> queued" || bad box-tmux-queued-draft "got" "$out"
tfix "${HIST[@]}" '' "$RULE" "❯${NB}$QB" "$RULE" '  ? for shortcuts'
out="$(ibs '2 5 0' 'tmux /tmp/s %3')"
[ "$out" = queued ] && pass box-tmux-queued-hint-only "no Queued line in sight, the box shows the queued hint at col 2 -> queued" || bad box-tmux-queued-hint-only "got" "$out"
out="$(ibs '34 5 0' 'tmux /tmp/s %3')"
[ "$out" = draft ] && pass box-tmux-queued-hint-typed "the same words with the cursor after them (typed) -> draft" || bad box-tmux-queued-hint-typed "got" "$out"
tfix "${HIST[@]}" '● it says ⎿ Queued · in the docs' '  Queued · ctrl+x' '' "$RULE" "❯${NB}" "$RULE" '  ? for shortcuts'
out="$(ibs '2 7 0' 'tmux /tmp/s %3')"
[ "$out" = empty ] && pass box-tmux-queued-lookalike "Queued not at the start of a ⎿ line -> empty" || bad box-tmux-queued-lookalike "got" "$out"
# a tool result whose first line starts with `Queued · ` is drawn the same way, `  ⎿  ` and all: only
# Claude Code's own line (`Queued · ctrl+x ctrl+s to send now`, or that cut short by a narrow pane) counts
tfix "${HIST[@]}" '● Bash(cat notes.txt)' '  ⎿  Queued · send later' '' "$RULE" "❯${NB}" "$RULE" '  ? for shortcuts'
out="$(ibs '2 7 0' 'tmux /tmp/s %3')"
[ "$out" = empty ] && pass box-tmux-queued-tool-output "a tool result 'Queued · send later' under ⎿, empty box -> empty" || bad box-tmux-queued-tool-output "got" "$out"
tfix "${HIST[@]}" '❯ during-hook' '  ⎿  Queued · ctrl+x' '' "$RULE" "❯${NB}fix" "$RULE" '  ? for shortcuts'
out="$(ibs '5 7 0' 'tmux /tmp/s %3')"
[ "$out" = queued ] && pass box-tmux-queued-narrow "the Queued line cut short (narrow pane) above a draft -> queued" || bad box-tmux-queued-narrow "got" "$out"

# ---- sending ----
# lag_box: a model of Claude Code on a busy machine. It draws the typed text into the empty box only
# LAG_DELAY s after the keys came; "shown" goes to the log at that moment.
lag_box() {
  local d="$T/lag"; mkdir -p "$d"
  tfix "${HIST[@]}" "$RULE" "❯$NB" "$RULE" '  ? for shortcuts'
  cat > "$d/on-send" <<'LAG'
[ "$1" = send-keys ] && [ "$2" = -l ] || exit 0
last="${*: -1}"
[ "$last" != $'\r' ] || exit 0
( sleep "$LAG_DELAY"
  printf '%s\n' '● old output' '❯ an earlier prompt' '' "$LAG_RULE" "❯$LAG_NB$last" "$LAG_RULE" > "$FAKE_SCREEN"
  echo shown >> "$FAKE_LOG" ) &
LAG
  echo "$d/on-send"
}
# the log without the reads of the box
sends_tmux() { grep -v -e ' capture-pane ' -e ' display-message ' "$FAKE_LOG"; }
ctext="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_PLANNED_COMPACT_TEXT"' _ "$T/hooks/smart-compact-planned.sh")"
want="$(printf 'tmux -S /tmp/s send-keys -l -t %%3 /compact %s\nshown\ntmux -S /tmp/s send-keys -l -t %%3 \r' "$ctext")"
: > "$FAKE_LOG"
on="$(lag_box)"
LAG_DELAY=0.6 LAG_RULE="$RULE" LAG_NB="$NB" FAKE_ON_SEND="bash $on \"\$@\"" \
  sc '__mux_send tmux /tmp/s %3 "/compact $SMART_COMPACT_PLANNED_COMPACT_TEXT"'; rc=$?
[ "$rc" = 0 ] && [ "$(sends_tmux)" = "$want" ] && pass send-tmux "text, then CR only once the box shows the text (drawn 0.6 s late), as two send-keys -l calls on -S <socket> -t <pane>" || bad send-tmux "rc=$rc log" "$(cat -A "$FAKE_LOG")"
# the stash path types into the box it emptied, and its CR waits for the text the same way
: > "$FAKE_LOG"
on="$(lag_box)"
LAG_DELAY=0.6 LAG_RULE="$RULE" LAG_NB="$NB" FAKE_ON_SEND="bash $on \"\$@\"" \
  sc '__box_submit "/compact $SMART_COMPACT_PLANNED_COMPACT_TEXT" tmux /tmp/s %3'; rc=$?
[ "$rc" = 0 ] && [ "$(sends_tmux)" = "$want" ] && pass box-submit-waits-text "the stash path: CR only once the box shows the text (drawn 0.6 s late)" || bad box-submit-waits-text "rc=$rc log" "$(cat -A "$FAKE_LOG")"
# drawn later than SMART_COMPACT_SEND_GRACE_SEC: the wait counts as paused (BOX_ON_PAUSE 1), then goes on (0, with the
# wait's rc 0: the box showed it) before the CR
: > "$FAKE_LOG"
on="$(lag_box)"
LAG_DELAY=1.6 LAG_RULE="$RULE" LAG_NB="$NB" FAKE_ON_SEND="bash $on \"\$@\"" \
  sc 'p() { echo "pause $*" >> "$FAKE_LOG"; }; BOX_ON_PAUSE=p __mux_send tmux /tmp/s %3 "/compact $SMART_COMPACT_PLANNED_COMPACT_TEXT"'; rc=$?
want="$(printf 'tmux -S /tmp/s send-keys -l -t %%3 /compact %s\npause 1\nshown\npause 0 0\ntmux -S /tmp/s send-keys -l -t %%3 \r' "$ctext")"
[ "$rc" = 0 ] && [ "$(sends_tmux)" = "$want" ] && pass send-tmux-paused "drawn 1.6 s late: paused after the grace, back with rc 0 once the box shows it, then the CR" || bad send-tmux-paused "rc=$rc log" "$(cat -A "$FAKE_LOG")"
# BOX_AFTER_TYPE runs right after the typing (the planned 繼續 lets its lock go there), BOX_BEFORE_CR once the box
# shows the text: its failure (continuing is no longer the flow's) means no CR
: > "$FAKE_LOG"
on="$(lag_box)"
LAG_DELAY=0.3 LAG_RULE="$RULE" LAG_NB="$NB" FAKE_ON_SEND="bash $on \"\$@\"" \
  sc 'a() { echo "after type" >> "$FAKE_LOG"; }; b() { echo "before cr" >> "$FAKE_LOG"; false; }; BOX_AFTER_TYPE=a BOX_BEFORE_CR=b __mux_send tmux /tmp/s %3 "繼續"'; rc=$?
want="$(printf 'tmux -S /tmp/s send-keys -l -t %%3 繼續\nafter type\nshown\nbefore cr')"
[ "$rc" = 1 ] && [ "$(sends_tmux)" = "$want" ] && pass send-tmux-before-cr-refused "after the typing, then once shown the check before the CR fails: no CR, rc 1" || bad send-tmux-before-cr-refused "rc=$rc log" "$(cat -A "$FAKE_LOG")"
# a box that never shows the text (a dialog, nothing readable): no CR at all (spec F, story 6), and the send
# gives up after the wait with 3 (the text may be in the box)
: > "$FAKE_LOG"
tfix "${HIST[@]}" '(no input box on this screen)'
t0=$SECONDS
SMART_COMPACT_TYPED_WAIT_SEC=1 sc '__mux_send tmux /tmp/s %3 "/compact x"'; rc=$?
want="$(printf 'tmux -S /tmp/s send-keys -l -t %%3 /compact x')"
[ "$rc" = 3 ] && [ "$(sends_tmux)" = "$want" ] && [ $((SECONDS - t0)) -le 3 ] && pass send-tmux-unseen "a box that never shows the text: no CR, rc 3 once the wait is over" || bad send-tmux-unseen "rc=$rc $((SECONDS - t0)) s log" "$(cat -A "$FAKE_LOG")"
# the same past SMART_COMPACT_SEND_GRACE_SEC: paused (1), then back with the wait's rc 1 (it gave up), no CR
: > "$FAKE_LOG"
SMART_COMPACT_TYPED_WAIT_SEC=2 sc 'p() { echo "pause $*" >> "$FAKE_LOG"; }; BOX_ON_PAUSE=p __mux_send tmux /tmp/s %3 "/compact x"'; rc=$?
want="$(printf 'tmux -S /tmp/s send-keys -l -t %%3 /compact x\npause 1\npause 0 1')"
[ "$rc" = 3 ] && [ "$(sends_tmux)" = "$want" ] && pass send-tmux-unseen-paused "a box that never shows the text past the grace: paused, back with rc 1, no CR" || bad send-tmux-unseen-paused "rc=$rc log" "$(cat -A "$FAKE_LOG")"
: > "$FAKE_LOG"
want="$(printf 'tmux -S /tmp/s send-keys -l -t %%3 /compact x')"
SMART_COMPACT_TYPED_WAIT_SEC=1 sc '__box_submit "/compact x" tmux /tmp/s %3'; rc=$?
[ "$rc" = 3 ] && [ "$(sends_tmux)" = "$want" ] && pass box-submit-unseen "the stash path, box never showing the text: no CR, 3 (no Ctrl+S after it)" || bad box-submit-unseen "rc=$rc log" "$(cat -A "$FAKE_LOG")"
: > "$FAKE_LOG"
: > "$SCR_LOG"
out="$(scs 'for f in "__mux_send screen 123.x 2 hi" "__mux_cr screen 123.x 2" "__mux_key screen 123.x 2 C-s" "__mux_type screen 123.x 2 hi" \
  "__mux_paste screen 123.x 2 x"; do eval "$f"; printf "%s " "$?"; done')"
[ "$out" = "1 1 1 1 1 " ] && [ ! -s "$FAKE_LOG" ] && [ ! -s "$SCR_LOG" ] && pass mux-send-screen-backend-fails "screen <sty> <window>: send, cr, key, type and paste fail, nothing run" || bad mux-send-screen-backend-fails "1 x5, no calls" "$out $(cat "$FAKE_LOG" "$SCR_LOG")"
: > "$FAKE_LOG"
sc '__mux_send "" "" "" x'; rc=$?
[ "$rc" != 0 ] && [ ! -s "$FAKE_LOG" ] && pass send-no-backend "no backend -> non-zero, nothing sent" || bad send-no-backend "rc=$rc" "$(cat "$FAKE_LOG")"

# ---- __context_ready: does the main conversation's context reach 200k? ----
# Fixtures are transcripts written line by line: ctx_a <in> <cache_read> <cache_create> [sidechain] [model]
# is one assistant record, ctx_b a compact boundary, ctx_u a user record. cr <file> runs the function
# (jq path) and keeps rc and everything it printed.
CTX="$T/ctx"; mkdir -p "$CTX"
ctx_a() { printf '{"type":"assistant","isSidechain":%s,"message":{"model":"%s","role":"assistant","usage":{"input_tokens":%s,"cache_read_input_tokens":%s,"cache_creation_input_tokens":%s,"output_tokens":534}}}\n' "${4:-false}" "${5:-claude-fake}" "$1" "$2" "$3"; }
ctx_b() { printf '{"type":"system","subtype":"compact_boundary","content":"Conversation compacted"}\n'; }
ctx_u() { printf '{"type":"user","isSidechain":false,"message":{"role":"user","content":"hello"}}\n'; }
cr() { CR_OUT="$(ic __context_ready "$1" 2>&1)"; CR_RC=$?; }
# ctx_check <label> <want rc> <file> <what>: the function returns <want rc> and prints nothing
ctx_check() {
  cr "$3"
  [ "$CR_RC" = "$2" ] && [ -z "$CR_OUT" ] && pass "$1" "$4" || bad "$1" "want rc=$2, silent; got rc=$CR_RC" "$CR_OUT"
}
ctx_const="$(bash -c '. "$1"; echo "$SMART_COMPACT_MIN_CONTEXT"' _ "$T/smart-compact-common.sh")"
[ "$ctx_const" = 200000 ] && pass ctx-const "SMART_COMPACT_MIN_CONTEXT is 200000" || bad ctx-const "constant" "$ctx_const"

{ ctx_u; ctx_a 2 199372 626; } > "$CTX/at"
ctx_check ctx-200000-ready 0 "$CTX/at" "2 + 199372 + 626 = 200000 -> ready (>=, not >)"
{ ctx_u; ctx_a 1 199372 626; } > "$CTX/below"
ctx_check ctx-199999-below 1 "$CTX/below" "1 + 199372 + 626 = 199999 -> below"
for f in "200000 0 0" "0 200000 0" "0 0 200000"; do
  # shellcheck disable=SC2086
  ctx_a $f > "$CTX/one-${f// /-}"
  ctx_check "ctx-sum-of-three-${f// /-}" 0 "$CTX/one-${f// /-}" "only the field '$f' reaches the threshold -> all three fields are summed"
done
{ ctx_a 0 300000 0; ctx_a 0 1000 0; } > "$CTX/last"
{ ctx_a 0 1000 0; ctx_a 0 300000 0; } > "$CTX/multi"
# badutf8: made here, before the no-jq loop below reads it: a missing file is "cannot tell" = ready, which would pass that row for the wrong reason
{ ctx_a 0 100 0; printf '{"type":"assistant","isSidechain":false,"message":{"role":"assistant","content":[{"type":"text","text":"\377\376 bytes"}],"usage":{"input_tokens":300000,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}\n'; } > "$CTX/badutf8"
ctx_check ctx-multi-records-ready 0 "$CTX/multi" "1000 then 300000: the newest decides although older answers follow it (jq 1.6 prints every answer) -> ready"
ctx_check ctx-last-wins 1 "$CTX/last" "300000 then 1000 -> the last record decides, not the largest"
{ ctx_a 0 300000 0; ctx_b; ctx_u; } > "$CTX/after-none"
ctx_check ctx-after-boundary-none 1 "$CTX/after-none" "300000 before the boundary, only a user record after -> below"
{ ctx_a 0 300000 0; ctx_b; ctx_u; ctx_a 0 250000 0; } > "$CTX/after-found"
ctx_check ctx-after-boundary-found 0 "$CTX/after-found" "boundary in the file, 250000 after it -> ready"
{ ctx_a 0 1000 0; ctx_a 0 900000 0 true; } > "$CTX/side"
ctx_check ctx-sidechain-ignored 1 "$CTX/side" "a sidechain record of 900000 after the main 1000 -> below"
{ ctx_a 0 300000 0; ctx_a 0 0 0 false '<synthetic>'; } > "$CTX/syn"
ctx_check ctx-synthetic-skipped 0 "$CTX/syn" "last record is a <synthetic> all-zero one, the one before has 300000 -> ready"
{ ctx_a 0 300000 0; ctx_b; ctx_a 0 0 0 false '<synthetic>'; } > "$CTX/syn-after"
ctx_check ctx-only-synthetic-after-boundary 1 "$CTX/syn-after" "only a <synthetic> record after the boundary -> below, not looking past the boundary"
mkdir -p "$CTX/adir"
ctx_check ctx-unreadable-missing 0 "$CTX/does-not-exist" "missing transcript -> ready"
ctx_check ctx-unreadable-empty-path 0 "" "empty path -> ready"
ctx_check ctx-unreadable-directory 0 "$CTX/adir" "a directory -> ready"
cp "$CTX/below" "$CTX/mode000"; chmod 000 "$CTX/mode000"
if [ "$(id -u)" = 0 ]; then
  echo "SKIP [ctx-unreadable-mode000] running as root, a mode 000 file is still readable"
else
  [ ! -r "$CTX/mode000" ] || bad ctx-unreadable-mode000-setup "file still readable" ""
  ctx_check ctx-unreadable-mode000 0 "$CTX/mode000" "mode 000 file -> ready"
fi
chmod 600 "$CTX/mode000"
ctx_u > "$CTX/only-user"
ctx_check ctx-empty-session-below 1 "$CTX/only-user" "readable file with only a user record -> below, not unreadable"
: > "$CTX/zero-bytes"
ctx_check ctx-empty-file-below 1 "$CTX/zero-bytes" "readable empty file -> below"
printf '{"type":"assistant","isSidechain":false,"message":{"model":"claude-fake","role":"assistant","usage":{"iterations":[{"input_tokens":999999,"cache_read_input_tokens":999999,"cache_creation_input_tokens":999999}],"input_tokens":300,"cache_read_input_tokens":300,"cache_creation_input_tokens":400,"output_tokens":5}}}\n' > "$CTX/nested"
ctx_check ctx-nested-usage 1 "$CTX/nested" "nested same-named fields (listed BEFORE the top-level ones) are not counted: top-level sum is 1000 -> below"
# A last line without its newline is Claude Code caught in the middle of an append: it is ignored and the
# last complete record decides (under plain tac it would be glued to the record before it, which then
# is lost too).
{ ctx_a 0 300000 0; printf '{"type":"assistant","isSidechain":false,"message":{"usage":{"input_tokens":1'; } > "$CTX/partial"
ctx_check ctx-partial-last-line 0 "$CTX/partial" "complete 300000 record, then an unfinished line with no newline -> the 300000 decides -> ready"
{ ctx_a 0 300000 0; ctx_b; ctx_a 0 250000 0; printf '{"type":"assistant","isSidechain":false,"mess'; } > "$CTX/partial-boundary"
ctx_check ctx-partial-after-boundary 0 "$CTX/partial-boundary" "boundary, a complete 250000 record, then an unfinished line -> ready"
{ ctx_a 0 300000 0; ctx_b; printf '{"type":"assistant","isSidechain":false,"mess'; } > "$CTX/partial-boundary-last"
ctx_check ctx-partial-boundary-last 1 "$CTX/partial-boundary-last" "the last complete line is the boundary, then an unfinished line -> below"
printf '{"type":"assistant","isSidechain":false,"message":{"usage":{"input_tokens":9' > "$CTX/partial-only"
ctx_check ctx-partial-only-line 1 "$CTX/partial-only" "a file that is one unfinished line -> no record -> below"
# Candidates are chosen by text but decided by parsing: a record that merely holds a marker string in a nested
# object (not at its top level) is neither a boundary nor an assistant record, and a main assistant record that
# holds "isSidechain":true in a nested object is still a main one.
printf '{"type":"user","message":{"role":"user","content":"x"},"meta":{"subtype":"compact_boundary"}}\n' > "$CTX/quote.tail"
{ ctx_a 0 300000 0; cat "$CTX/quote.tail"; } > "$CTX/quoted"
ctx_check ctx-quoted-boundary 0 "$CTX/quoted" "a user record with a nested compact_boundary is not a boundary: the 300000 before it decides -> ready"
printf '{"type":"user","message":{"role":"user","content":"x","usage":{"input_tokens":900000}},"meta":{"type":"assistant"}}\n' > "$CTX/quote2.tail"
{ ctx_a 0 1000 0; cat "$CTX/quote2.tail"; } > "$CTX/quoted2"
ctx_check ctx-quoted-assistant 1 "$CTX/quoted2" "a user record with a nested assistant marker is skipped (its own usage is not read): the 1000 decides -> below"
printf '{"type":"assistant","isSidechain":false,"message":{"role":"assistant","usage":{"input_tokens":300000,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}},"meta":{"isSidechain":true}}\n' > "$CTX/textside"
ctx_check ctx-sidechain-nested-not-flag 0 "$CTX/textside" "a main record with a nested isSidechain:true is still a main record -> ready"

# No jq on PATH: python3 parses; no jq and no python: ready. Both PATHs carry what the function and the library need.
CTX_NOJQ="$T/ctx-nojq"; CTX_NOPY="$T/ctx-nopy"; mkdir -p "$CTX_NOJQ" "$CTX_NOPY"
for b in bash tac tail grep wc head python3 dirname cat; do ln -sf "$(command -v "$b")" "$CTX_NOJQ/$b"; done
for b in bash tac tail grep wc head dirname cat; do ln -sf "$(command -v "$b")" "$CTX_NOPY/$b"; done
for b in tmux cswap; do ln -sf "$TESTS_DIR/fakes/$b" "$CTX_NOJQ/$b"; ln -sf "$TESTS_DIR/fakes/$b" "$CTX_NOPY/$b"; done
iso_guard "$CTX_NOJQ" "$CTX_NOJQ"; iso_guard "$CTX_NOPY" "$CTX_NOPY"
ctx_nojq() { # <dir> <file>: runs the function with only <dir> on PATH
  CR_OUT="$(PATH="$1" "$1/bash" -c 'set -u; . "$1"; __context_ready "$2"' _ "$T/smart-compact-common.sh" "$2" 2>&1)"; CR_RC=$?
}
for d in "$CTX_NOJQ" "$CTX_NOPY"; do
  if PATH="$d" command -v jq >/dev/null 2>&1 || PATH="$d" command -v python >/dev/null 2>&1; then
    bad ctx-nojq-setup "jq or python still reachable on $d" ""
  fi
done
if ! PATH="$CTX_NOJQ" command -v python3 >/dev/null 2>&1 || PATH="$CTX_NOPY" command -v python3 >/dev/null 2>&1; then
  bad ctx-nojq-setup "python3 must be on the no-jq PATH and absent from the no-python one" ""
fi
bad_nojq=""
[ -s "$CTX/badutf8" ] || bad_nojq=" badutf8(fixture missing)"
for row in "at:0" "below:1" "syn:0" "last:1" "side:1" "nested:1" "after-none:1" "syn-after:1" "partial:0" "partial-boundary:0" "partial-boundary-last:1" "partial-only:1" "quoted:0" "quoted2:1" "textside:0" "multi:0" "badutf8:0"; do
  ctx_nojq "$CTX_NOJQ" "$CTX/${row%%:*}"
  { [ "$CR_RC" = "${row##*:}" ] && [ -z "$CR_OUT" ]; } || bad_nojq="$bad_nojq ${row%%:*}(rc=$CR_RC want ${row##*:})"
done
[ -z "$bad_nojq" ] && pass ctx-nojq-python "no jq: python3 gives the same answers on 17 fixtures (200000, 199999, synthetic, last, sidechain, nested, boundary, partial last line, quoted markers)" \
  || bad ctx-nojq-python "differs from the jq path" "$bad_nojq"
ctx_nojq "$CTX_NOPY" "$CTX/below"
{ [ "$CR_RC" = 0 ] && [ -z "$CR_OUT" ]; } && pass ctx-nojq-nopython-ready "neither jq nor python: ready, silent" || bad ctx-nojq-nopython-ready "rc=$CR_RC" "$CR_OUT"

# jq 1.6 (Ubuntu 22.04, Debian 12) does not stop at first() inside try: it prints every answer, newest first.
# A fake jq on PATH that prints several answers pins the shell-level stop (the first line counts).
CTX_FJQ="$T/ctx-fakejq"; mkdir -p "$CTX_FJQ"
fake_jq() { printf '#!/bin/sh\ncat >/dev/null\n%s\n' "$1" > "$CTX_FJQ/jq"; chmod +x "$CTX_FJQ/jq"; }
ctx_fjq() { CR_OUT="$(PATH="$CTX_FJQ:$PATH" ic __context_ready "$1" 2>&1)"; CR_RC=$?; }
fake_jq 'printf "%s\n" 300000 1 2'
ctx_fjq "$CTX/below"
{ [ "$CR_RC" = 0 ] && [ -z "$CR_OUT" ]; } && pass ctx-jq16-first-answer-ready "a jq that prints 300000, 1, 2: the first line counts -> ready" || bad ctx-jq16-first-answer-ready "rc=$CR_RC" "$CR_OUT"
fake_jq 'printf "%s\n" 1 300000 boundary'
ctx_fjq "$CTX/at"
{ [ "$CR_RC" = 1 ] && [ -z "$CR_OUT" ]; } && pass ctx-jq16-first-answer-below "a jq that prints 1, 300000, boundary: the first line counts -> below" || bad ctx-jq16-first-answer-below "rc=$CR_RC" "$CR_OUT"
fake_jq 'printf "%s\n" boundary 300000'
ctx_fjq "$CTX/at"
{ [ "$CR_RC" = 1 ] && [ -z "$CR_OUT" ]; } && pass ctx-jq16-boundary-first "a jq that prints boundary, 300000 -> below" || bad ctx-jq16-boundary-first "rc=$CR_RC" "$CR_OUT"
# a parser that fails or prints something that is no answer: cannot tell -> ready
fake_jq 'echo oops'
ctx_fjq "$CTX/below"
{ [ "$CR_RC" = 0 ] && [ -z "$CR_OUT" ]; } && pass ctx-parser-garbage-ready "parser output that is no answer -> cannot tell -> ready" || bad ctx-parser-garbage-ready "rc=$CR_RC" "$CR_OUT"
fake_jq 'exit 3'
ctx_fjq "$CTX/below"
{ [ "$CR_RC" = 0 ] && [ -z "$CR_OUT" ]; } && pass ctx-parser-silent-ready "parser that prints nothing and fails -> cannot tell -> ready" || bad ctx-parser-silent-ready "rc=$CR_RC" "$CR_OUT"

# Python 2 cannot run the parser (sys.stdin.buffer): a `python` that is not version 3, with no jq and no python3, is no parser at all -> ready
CTX_PY2="$T/ctx-py2"; mkdir -p "$CTX_PY2"
for b in bash tac tail grep wc head dirname cat; do ln -sf "$(command -v "$b")" "$CTX_PY2/$b"; done
# (it answers the version question with failure; as a parser it would say "none" = below, so using it would show)
printf '#!/bin/sh\ncase "$*" in *version_info*) exit 1 ;; esac\ncat >/dev/null; echo none\n' > "$CTX_PY2/python"; chmod +x "$CTX_PY2/python"
for b in tmux cswap; do ln -sf "$TESTS_DIR/fakes/$b" "$CTX_PY2/$b"; done
iso_guard "$CTX_PY2" "$CTX_PY2"
ctx_nojq "$CTX_PY2" "$CTX/below"
{ [ "$CR_RC" = 0 ] && [ -z "$CR_OUT" ]; } && pass ctx-python2-ready "only a python that is not 3: no parser -> ready" || bad ctx-python2-ready "rc=$CR_RC" "$CR_OUT"

# The stages pass lines on as they come: the answer reaches the end of the pipe while the producer is still busy
# (a block-buffering grep, or a parser that waits for more input, would deliver it only at the end of the input).
for pp in "" python3; do
  out="$(bash -c '. "$1"; { cat "$2"; sleep 3; } | __context_filter | __context_parse "$3" | { read -r -t 1.5 x; printf %s "$x"; }' _ "$T/smart-compact-common.sh" "$CTX/at" "$pp" 2>/dev/null)"
  [ "$out" = 200000 ] && pass "ctx-stream-${pp:-jq}" "the answer arrives within 1.5 s although the input stays open for 3 s" || bad "ctx-stream-${pp:-jq}" "answer 200000" "got '$out'"
done

# The call returns with the first answer: it does not wait for the rest of the pipeline, which would go on to the next
# candidate or to the end of the file (and on every tool call), and nothing of that rest holds the hook's stdout or stderr
# open, which a caller may read until EOF. A fake tac prints one record (199999, below) and then stays open for 3 s with
# nothing more to say; the whole __context_ready call must give rc 1 within 1.5 s (jq path, then python3 path), also when
# the caller's stderr (or stdout) is a pipe that is read to its end. rc 1 and not just "done": a parser that failed would
# give 0 ("cannot tell") just as quickly.
{ ctx_a 1 199372 626; } > "$CTX/one-record"
CTX_FTAC="$T/ctx-ftac"; CTX_FTAC_PY="$T/ctx-ftac-py"; mkdir -p "$CTX_FTAC" "$CTX_FTAC_PY"
# The slow child must exist when the first record reaches the parser; otherwise it can fork during the cleanup scan.
printf '#!/bin/sh\nsleep 3 & child=$!\ncat "%s"\nwait "$child"\n' "$CTX/one-record" > "$CTX_FTAC/tac"; chmod +x "$CTX_FTAC/tac"
for b in bash tail grep wc head dirname cat sleep python3; do ln -sf "$(command -v "$b")" "$CTX_FTAC_PY/$b"; done
cp "$CTX_FTAC/tac" "$CTX_FTAC_PY/tac"
for b in tmux cswap; do ln -sf "$TESTS_DIR/fakes/$b" "$CTX_FTAC_PY/$b"; done
iso_guard "$CTX_FTAC_PY" "$CTX_FTAC_PY"
# ctx_timed <PATH> <mode>: CT_RC and CT_EL (seconds); mode plain (both streams to /dev/null), err (stderr read to EOF
# through a pipe), out (stdout read to EOF through a pipe)
ctx_timed() {
  local s e
  s=$(date +%s.%N)
  case "$2" in
    plain) PATH="$1" bash -c 'set -u; . "$1"; __context_ready "$2"' _ "$T/smart-compact-common.sh" "$CTX/at" >/dev/null 2>&1; CT_RC=$? ;;
    err) PATH="$1" bash -c 'set -u; . "$1"; __context_ready "$2"' _ "$T/smart-compact-common.sh" "$CTX/at" 2>&1 >/dev/null | cat >/dev/null; CT_RC="${PIPESTATUS[0]}" ;;
    out) PATH="$1" bash -c 'set -u; . "$1"; __context_ready "$2"' _ "$T/smart-compact-common.sh" "$CTX/at" 2>/dev/null | cat >/dev/null; CT_RC="${PIPESTATUS[0]}" ;;
  esac
  e=$(date +%s.%N)
  CT_EL="$(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.2f", b-a}')"
}
# ctx_row_procs <mark> <comm regex>: "pid:name" of every live (not zombie) process whose name matches the regex and whose
# environment carries CTX_ROW_MARK=<mark>. A row sets that variable only on its own ctx_timed call, so whatever carries it
# was started by that call (children inherit the environment, also after they are orphaned). Nothing else on the machine
# is looked at, and nothing is killed by name.
ctx_row_procs() {
  local d pid name state
  for d in /proc/[0-9]*; do
    pid="${d#/proc/}"
    tr '\0' '\n' < "$d/environ" 2>/dev/null | grep -qx "CTX_ROW_MARK=$1" || continue
    state="$(awk '/^State:/ { print $2 }' "$d/status" 2>/dev/null)"
    [ "$state" = Z ] && continue
    name="$(cat "$d/comm" 2>/dev/null)"
    [[ "$name" =~ ^($2)$ ]] && printf '%s:%s\n' "$pid" "$name"
  done
}
for pp in jq python3; do
  if [ "$pp" = jq ]; then ctx_path="$CTX_FTAC:$PATH"; else ctx_path="$CTX_FTAC_PY"; fi
  for mode in plain err out; do
    CTX_ROW_MARK="parser-$pp-$mode" ctx_timed "$ctx_path" "$mode"
    { [ "$CT_RC" = 1 ] && awk -v x="$CT_EL" 'BEGIN{exit !(x < 1.5)}'; } \
      && pass "ctx-returns-at-first-answer-$pp-$mode" "below (rc 1) after $CT_EL s although the input stays open for 3 s" \
      || bad "ctx-returns-at-first-answer-$pp-$mode" "rc 1 within 1.5 s" "rc=$CT_RC after $CT_EL s"
    if [ "$mode" = plain ]; then
      # the parser itself is gone by now too (jq: halt), not waiting for the input that is still open
      sleep 0.3
      left="$(ctx_row_procs "parser-$pp-$mode" "$pp" | paste -sd' ')"
      [ -z "$left" ] && pass "ctx-parser-exits-at-first-answer-$pp" "no $pp process left 0.3 s after the answer" || bad "ctx-parser-exits-at-first-answer-$pp" "no $pp process of this call" "pids: $left"
      # (only a process this row's own call started; a leftover is ended by pid, not by name)
      for e in $left; do kill "${e%%:*}" 2>/dev/null; done
    fi
  done
done

# After the answer, tac and grep must be ended: grep notices a closed pipe only when it writes, and here nothing in front of the
# decisive record is a candidate, so they would read on (to the start of the file) on every tool call. A fake tac prints the
# decisive record (199999, below) and then goes on producing lines that are no candidate, forever (`yes`). After the call has
# returned, with rc 1, no yes, grep, jq or python3 of this call may be left a moment later (the row looks at the processes
# its own call started, see ctx_row_procs, not at every process of that name on the machine).
CTX_FYES="$T/ctx-fyes"; CTX_FYES_PY="$T/ctx-fyes-py"; mkdir -p "$CTX_FYES" "$CTX_FYES_PY"
printf '#!/bin/sh\ncat "%s"\nexec yes filler\n' "$CTX/one-record" > "$CTX_FYES/tac"; chmod +x "$CTX_FYES/tac"
for b in bash tail grep wc head dirname cat python3 yes; do ln -sf "$(command -v "$b")" "$CTX_FYES_PY/$b"; done
cp "$CTX_FYES/tac" "$CTX_FYES_PY/tac"
for b in tmux cswap; do ln -sf "$TESTS_DIR/fakes/$b" "$CTX_FYES_PY/$b"; done
iso_guard "$CTX_FYES_PY" "$CTX_FYES_PY"
for pp in jq python3; do
  if [ "$pp" = jq ]; then ctx_path="$CTX_FYES:$PATH"; else ctx_path="$CTX_FYES_PY"; fi
  CTX_ROW_MARK="producers-$pp" ctx_timed "$ctx_path" plain
  sleep 0.5
  left="$(ctx_row_procs "producers-$pp" "yes|grep|$pp" | paste -sd' ')"
  { [ "$CT_RC" = 1 ] && awk -v x="$CT_EL" 'BEGIN{exit !(x < 1.5)}' && [ -z "$left" ]; } \
    && pass "ctx-producers-stopped-$pp" "below (rc 1) after $CT_EL s, and no yes, grep or $pp process left 0.5 s later" \
    || bad "ctx-producers-stopped-$pp" "rc 1 within 1.5 s, no yes/grep/$pp left" "rc=$CT_RC after $CT_EL s, left: ${left:-none}"
  for e in $left; do kill "${e%%:*}" 2>/dev/null; done   # (only what this row's call left behind, by pid)
done

# A line that is not valid text (a tool result with binary data in the decisive record) is a candidate like any other:
# without grep -a, in a UTF-8 locale, it becomes "Binary file (standard input) matches" and the record is lost.
# (the fixture $CTX/badutf8 is made next to the other fixtures, above)
CR_OUT="$(LC_ALL=C.UTF-8 ic __context_ready "$CTX/badutf8" 2>&1)"; CR_RC=$?
{ [ "$CR_RC" = 0 ] && [ -z "$CR_OUT" ]; } && pass ctx-invalid-utf8-line "the decisive record has bytes that are not UTF-8 -> still read -> ready" || bad ctx-invalid-utf8-line "rc=0 silent" "rc=$CR_RC $CR_OUT"

# The file grows between the scan's reads: it ends in a newline when its last byte is looked at, and an unfinished line
# is appended right after (by a fake tail), so tac would glue it to the 300000 record. The size changed, so the scan is made again.
CTX_RACE="$T/ctx-race"; mkdir -p "$CTX_RACE"; rm -f "$CTX_RACE/done"
real_tail="$(command -v tail)"
cat > "$CTX_RACE/tail" <<RACE
#!/usr/bin/env bash
$real_tail "\$@"; rc=\$?
if [ ! -e "$CTX_RACE/done" ]; then : > "$CTX_RACE/done"; printf '%s' '{"type":"assistant","isSidechain":false,"mess' >> "$CTX_RACE/file"; fi
exit \$rc
RACE
chmod +x "$CTX_RACE/tail"
ctx_a 0 300000 0 > "$CTX_RACE/file"
CR_OUT="$(PATH="$CTX_RACE:$PATH" ic __context_ready "$CTX_RACE/file" 2>&1)"; CR_RC=$?
{ [ "$CR_RC" = 0 ] && [ -z "$CR_OUT" ] && [ -e "$CTX_RACE/done" ]; } && pass ctx-grow-during-scan "an unfinished line appended during the scan: scanned again, the 300000 decides -> ready" || bad ctx-grow-during-scan "rc=$CR_RC done=$([ -e "$CTX_RACE/done" ] && echo yes || echo no)" "$CR_OUT"

# Speed: a ~40 MB transcript whose last record decides is answered from the tail, without reading the rest.
big="$CTX/big"; : > "$big"
for _ in $(seq 1 2000); do printf '{"type":"user","isSidechain":false,"message":{"role":"user","content":"%s"}}\n' "$(head -c 20000 /dev/zero | tr '\0' x)"; done >> "$big"
cat "$CTX/at" >> "$big"
s=$(date +%s.%N); ctx_check ctx-big-transcript 0 "$big" "40 MB transcript with the decisive record at the end -> ready"; e=$(date +%s.%N)
awk -v a="$s" -v b="$e" 'BEGIN{exit !(b-a < 3)}' && pass ctx-big-fast "answered in under 3 s ($(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.2f", b-a}') s)" || bad ctx-big-fast "too slow" "$(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.2f", b-a}') s"
rm -f "$big"

# ---- __context_tokens: the number itself, for the roll call (smart-compact status) ----
# Same scan as __context_ready, which now asks it: the sum for the newest main assistant record, 0 when there is none after
# the last boundary (or in the whole file), nothing at all when it cannot tell (a 0 there would make a session look small).
tk() { ic __context_tokens "$1" 2>&1; }
tk_check() { # <label> <want> <file> <what>
  local got; got="$(tk "$3")"
  [ "$got" = "$2" ] && pass "$1" "$4" || bad "$1" "want '$2'" "got '$got'"
}
tk_check tokens-number 200000 "$CTX/at" "2 + 199372 + 626 -> 200000 (a number, not an rc, not one field)"
tk_check tokens-below 199999 "$CTX/below" "1 + 199372 + 626 -> 199999"
tk_check tokens-last-wins 1000 "$CTX/last" "300000 then 1000 -> the newest decides"
tk_check tokens-sidechain-ignored 1000 "$CTX/side" "a sidechain record after the main one is not counted"
tk_check tokens-synthetic-skipped 300000 "$CTX/syn" "a <synthetic> all-zero record is skipped"
tk_check tokens-boundary-zero 0 "$CTX/after-none" "only a user record after the last boundary -> 0"
tk_check tokens-no-assistant-zero 0 "$CTX/only-user" "a readable file with no assistant record -> 0"
tk_check tokens-empty-file-zero 0 "$CTX/zero-bytes" "an empty file -> 0"
tk_check tokens-partial-last-line 300000 "$CTX/partial" "an unfinished last line is left out"
tk_check tokens-unreadable-missing "" "$CTX/does-not-exist" "a missing file -> nothing (cannot tell), not 0"
tk_check tokens-unreadable-empty-path "" "" "an empty path -> nothing"
tk_check tokens-unreadable-directory "" "$CTX/adir" "a directory -> nothing"
if [ "$(id -u)" != 0 ]; then
  chmod 000 "$CTX/mode000"
  tk_check tokens-unreadable-mode000 "" "$CTX/mode000" "a mode 000 file -> nothing"
  chmod 600 "$CTX/mode000"
fi
fake_jq 'echo oops'
got="$(PATH="$CTX_FJQ:$PATH" tk "$CTX/below")"
[ -z "$got" ] && pass tokens-parser-garbage-empty "a parser that prints no answer -> nothing (cannot tell)" || bad tokens-parser-garbage-empty "empty" "got '$got'"
fake_jq 'printf "%s\n" 300000 1 2'
got="$(PATH="$CTX_FJQ:$PATH" tk "$CTX/below")"
[ "$got" = 300000 ] && pass tokens-jq16-first-answer "a jq that prints 300000, 1, 2: the first line counts" || bad tokens-jq16-first-answer "300000" "got '$got'"
got="$(PATH="$CTX_NOJQ" "$CTX_NOJQ/bash" -c 'set -u; . "$1"; __context_tokens "$2"' _ "$T/smart-compact-common.sh" "$CTX/at" 2>&1)"
[ "$got" = 200000 ] && pass tokens-nojq-python "no jq: python3 prints 200000" || bad tokens-nojq-python "200000" "got '$got'"
got="$(PATH="$CTX_NOPY" "$CTX_NOPY/bash" -c 'set -u; . "$1"; __context_tokens "$2"' _ "$T/smart-compact-common.sh" "$CTX/at" 2>&1)"
[ -z "$got" ] && pass tokens-nojq-nopython-empty "neither jq nor python -> nothing" || bad tokens-nojq-nopython-empty "empty" "got '$got'"
# __context_ready is __context_tokens plus a comparison: the same fixtures give the same rc through it
for row in "at:0" "below:1" "after-none:1" "only-user:1" "does-not-exist:0"; do
  cr "$CTX/${row%%:*}"
  { [ "$CR_RC" = "${row##*:}" ] && [ -z "$CR_OUT" ]; } && pass "tokens-ready-agrees-${row%%:*}" "__context_ready on '${row%%:*}' gives rc ${row##*:}" || bad "tokens-ready-agrees-${row%%:*}" "rc ${row##*:}, silent" "rc=$CR_RC '$CR_OUT'"
done

# $(__context_tokens ...) must not wait for what the scan leaves behind: with a tac that stays open for 3 s (sleep), or that
# never stops (yes), the whole call returns within 1.5 s with the right number, holds neither stdout nor stderr of the caller
# (the outer $(...) and the pipe below are read to EOF), and leaves no yes, grep, jq or python3 of its own.
tok_timed() { # <PATH> <mode>: TK_OUT, TK_EL; modes out (stdout read to EOF by $(...)) and err (stderr read to EOF through a pipe)
  local s e
  s=$(date +%s.%N)
  case "$2" in
    out) TK_OUT="$(PATH="$1" bash -c 'set -u; . "$1"; v="$(__context_tokens "$2")"; printf "%s" "$v"' _ "$T/smart-compact-common.sh" "$CTX/at" 2>/dev/null)" ;;
    err) PATH="$1" bash -c 'set -u; . "$1"; v="$(__context_tokens "$2")"; printf "%s" "$v"' _ "$T/smart-compact-common.sh" "$CTX/at" 2>&1 >/dev/null | cat >/dev/null; TK_OUT='' ;;
  esac
  e=$(date +%s.%N)
  TK_EL="$(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.2f", b-a}')"
}
for pp in jq python3; do
  if [ "$pp" = jq ]; then sl_path="$CTX_FTAC:$PATH"; ye_path="$CTX_FYES:$PATH"; else sl_path="$CTX_FTAC_PY"; ye_path="$CTX_FYES_PY"; fi
  for kind in sleep yes; do
    if [ "$kind" = sleep ]; then tp_path="$sl_path"; else tp_path="$ye_path"; fi
    for mode in out err; do
      CTX_ROW_MARK="tokens-$pp-$kind-$mode" tok_timed "$tp_path" "$mode"
      sleep 0.5
      left="$(ctx_row_procs "tokens-$pp-$kind-$mode" "yes|grep|sleep|tac|$pp" | paste -sd' ')"
      if [ "$mode" = out ]; then okv=$([ "$TK_OUT" = 199999 ] && echo 1 || echo 0); else okv=1; fi
      { [ "$okv" = 1 ] && awk -v x="$TK_EL" 'BEGIN{exit !(x < 1.5)}' && [ -z "$left" ]; } \
        && pass "tokens-substitution-returns-$pp-$kind-$mode" "\$(__context_tokens) came back in $TK_EL s (${TK_OUT:+199999, }nothing of its scan left 0.5 s later)" \
        || bad "tokens-substitution-returns-$pp-$kind-$mode" "199999 within 1.5 s, nothing left" "out='$TK_OUT' after $TK_EL s, left: ${left:-none}"
      for e in $left; do kill "${e%%:*}" 2>/dev/null; done
    done
  done
done

# ---- __cache_hot_until: when the prompt cache stops being hot ----
# (it converts timestamps with date, which the stripped-down PATHs of the rows above do not carry)
for d in "$CTX_NOJQ" "$CTX_NOPY"; do ln -sf "$(command -v date)" "$d/date"; done
# max(newest api-request with querySource repl_main_thread, newest away_summary) + 1 hour; failing both, the newest main
# assistant record; failing that 0 (cold). Timestamps are written the way Claude Code writes them.
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%S.000Z; }
h_api() { printf '{"type":"api-request","timestamp":"%s","querySource":"%s","model":"x"}\n' "$(iso "$1")" "${2:-repl_main_thread}"; }
h_away() { printf '{"type":"system","subtype":"away_summary","isSidechain":false,"timestamp":"%s","content":"recap"}\n' "$(iso "$1")"; }
h_asst() { printf '{"type":"assistant","isSidechain":%s,"timestamp":"%s","message":{"role":"assistant","usage":{"input_tokens":1,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}\n' "${2:-false}" "$(iso "$1")"; }
HT=1780000000
hot() { ic __cache_hot_until "$1" 2>&1; }
hot_check() { # <label> <want> <file> <what>
  local got; got="$(hot "$3")"
  [ "$got" = "$2" ] && pass "$1" "$4" || bad "$1" "want '$2'" "got '$got'"
}
HOT="$T/hot"; mkdir -p "$HOT"
{ ctx_u; h_api $((HT - 500)); ctx_u; h_api "$HT"; ctx_u; } > "$HOT/api"
hot_check hot-api-request $((HT + 3600)) "$HOT/api" "the newest api-request (not the first one) + 3600"
{ h_api "$HT"; h_away $((HT + 100)); ctx_u; } > "$HOT/away-later"
hot_check hot-away-summary-later $((HT + 3700)) "$HOT/away-later" "api-request at T, away_summary at T+100 -> T+3700"
{ h_away "$HT"; h_api $((HT + 100)); ctx_u; } > "$HOT/api-later"
hot_check hot-api-later-than-away $((HT + 3700)) "$HOT/api-later" "away_summary at T, api-request at T+100 -> T+3700"
{ h_away $((HT - 900)); h_away "$HT"; ctx_u; } > "$HOT/away-only"
hot_check hot-away-only $((HT + 3600)) "$HOT/away-only" "no api-request, two away_summary -> the newest + 3600"
{ ctx_u; h_asst $((HT - 50)); h_asst "$HT"; ctx_u; } > "$HOT/asst"
hot_check hot-fallback-assistant $((HT + 3600)) "$HOT/asst" "neither of the two: the newest main assistant record + 3600"
{ ctx_u; ctx_u; } > "$HOT/none"
hot_check hot-cold 0 "$HOT/none" "nothing at all -> 0"
: > "$HOT/empty"
hot_check hot-cold-empty-file 0 "$HOT/empty" "an empty file -> 0"
hot_check hot-cold-missing 0 "$HOT/does-not-exist" "a missing file -> 0"
hot_check hot-cold-empty-path 0 "" "an empty path -> 0"
{ h_api $((HT - 700)); h_api $((HT + 200)) compact; ctx_u; } > "$HOT/qs"
hot_check hot-ignores-other-querysource $((HT - 700 + 3600)) "$HOT/qs" "the newest api-request is a compact one: the older repl_main_thread one counts"
{ h_asst "$HT"; h_asst $((HT + 500)) true; ctx_u; } > "$HOT/side"
hot_check hot-ignores-sidechain-assistant $((HT + 3600)) "$HOT/side" "a sidechain assistant record at T+500 does not count: the main one at T does"
{ h_api "$HT" compact; h_api "$HT" repl_sub_thread; } > "$HOT/qs-none"
hot_check hot-other-querysource-only 0 "$HOT/qs-none" "api-requests that are not repl_main_thread, nothing else -> 0"
# text matching alone is not enough: a record that only holds the marker in a nested object is not an api-request
printf '{"type":"user","message":{"content":"x"},"meta":{"type":"api-request","querySource":"repl_main_thread","timestamp":"%s"}}\n' "$(iso $((HT + 900)))" > "$HOT/nest.tail"
{ h_api "$HT"; cat "$HOT/nest.tail"; } > "$HOT/nested"
hot_check hot-nested-marker $((HT + 3600)) "$HOT/nested" "a record with a nested api-request is not one: the real one at T counts"
{ h_api "$HT"; printf '{"type":"api-request","timestamp":"%s","querySource":"repl_main_thread"' "$(iso $((HT + 400)))"; } > "$HOT/partial"
hot_check hot-partial-last-line $((HT + 3600)) "$HOT/partial" "an unfinished last line is left out"
{ h_api "$HT"; printf '{"type":"api-request","timestamp":"not a time","querySource":"repl_main_thread"}\n'; } > "$HOT/baddate"
hot_check hot-bad-timestamp-skipped $((HT + 3600)) "$HOT/baddate" "a timestamp date cannot read counts as no such record"
# a timestamp that passes the shape check but that date cannot read (month 99) is no record, and the scan goes on to an older one
h_badapi() { printf '{"type":"api-request","timestamp":"2026-99-99T00:00:00Z","querySource":"repl_main_thread"}\n'; }
{ h_api "$HT"; h_badapi; } > "$HOT/bad-api"
hot_check hot-unconvertible-api $((HT + 3600)) "$HOT/bad-api" "the newest api-request has a timestamp date cannot read: the older api-request at T counts -> T+3600"
{ h_away "$HT"; h_badapi; } > "$HOT/bad-api-away"
hot_check hot-unconvertible-api-then-away $((HT + 3600)) "$HOT/bad-api-away" "the newest api-request cannot be read, an older away_summary at T -> T+3600"
{ h_asst "$HT"; h_badapi; } > "$HOT/bad-api-asst"
hot_check hot-unconvertible-api-then-assistant $((HT + 3600)) "$HOT/bad-api-asst" "the newest api-request cannot be read, only an older assistant record at T -> T+3600"
{ h_api "$HT"; h_badapi; h_badapi; } > "$HOT/bad-api-twice"
hot_check hot-unconvertible-api-twice $((HT + 3600)) "$HOT/bad-api-twice" "two api-requests that cannot be read, then a good one -> T+3600"
{ h_api "$HT"; h_away $((HT + 100)); h_badapi; } > "$HOT/bad-api-newer-away"
hot_check hot-unconvertible-api-newer-away $((HT + 3700)) "$HOT/bad-api-newer-away" "api at T, away_summary at T+100, newest api cannot be read -> T+3700"
printf '{"type":"api-request","querySource":"repl_main_thread"}\n' > "$HOT/nots"
hot_check hot-no-timestamp 0 "$HOT/nots" "an api-request with no timestamp -> 0"
got="$(bash -c '. "$1"; echo "$SMART_COMPACT_CACHE_TTL_SEC"' _ "$T/smart-compact-common.sh")"
[ "$got" = 3600 ] && pass hot-ttl-const "SMART_COMPACT_CACHE_TTL_SEC is 3600" || bad hot-ttl-const "3600" "got '$got'"
# no jq: python3 reads the same; neither: cold
for row in "api:$((HT + 3600))" "away-later:$((HT + 3700))" "api-later:$((HT + 3700))" "asst:$((HT + 3600))" "none:0" "qs:$((HT - 700 + 3600))" "side:$((HT + 3600))" "nested:$((HT + 3600))" "partial:$((HT + 3600))" "baddate:$((HT + 3600))" "bad-api:$((HT + 3600))" "bad-api-away:$((HT + 3600))" "bad-api-asst:$((HT + 3600))" "bad-api-twice:$((HT + 3600))" "bad-api-newer-away:$((HT + 3700))"; do
  got="$(PATH="$CTX_NOJQ" "$CTX_NOJQ/bash" -c 'set -u; . "$1"; __cache_hot_until "$2"' _ "$T/smart-compact-common.sh" "$HOT/${row%%:*}" 2>&1)"
  [ "$got" = "${row##*:}" ] && pass "hot-nojq-${row%%:*}" "no jq: python3 gives ${row##*:}" || bad "hot-nojq-${row%%:*}" "${row##*:}" "got '$got'"
done
got="$(PATH="$CTX_NOPY" "$CTX_NOPY/bash" -c 'set -u; . "$1"; __cache_hot_until "$2"' _ "$T/smart-compact-common.sh" "$HOT/api" 2>&1)"
[ "$got" = 0 ] && pass hot-nojq-nopython-cold "neither jq nor python -> 0 (cold)" || bad hot-nojq-nopython-cold "0" "got '$got'"

# ---- __btw_last: the newest /btw of a session in Claude Code's history.jsonl ----
# /btw writes no transcript record, only a history line (display, pastedContents, timestamp in ms, project, sessionId).
# __btw_last <sessionId> prints that line's time in epoch seconds, nothing when there is none. The file is
# SMART_COMPACT_HISTORY_FILE, by default <CLAUDE_CONFIG_DIR or ~/.claude>/history.jsonl. Synthetic lines only.
BTW="$T/btw"; mkdir -p "$BTW"
ck() { if [ "$2" = "$3" ]; then pass "$1" "$4"; else bad "$1" "$4" "want '$2', got '$3'"; fi; }
# hl <display> <timestamp json> [sessionId]: one history line (sessionId sidH unless given; "-" leaves it out)
hl() {
  local sid=',"sessionId":"'"${3:-sidH}"'"'
  [ "${3:-}" != - ] || sid=''
  printf '{"display":"%s","pastedContents":{},"timestamp":%s,"project":"/home/u/proj"%s}\n' "$1" "$2" "$sid"
}
ms() { printf '%s%03d' "$1" "${2:-0}"; }
{ hl "/btw what is X" "$(ms $((HT - 900)))"; hl "/btw and Y" "$(ms "$HT" 123)"; hl "hello" "$(ms $((HT + 50)))"; } > "$BTW/newest"
{ hl "/btw mine" "$(ms "$HT")"; hl "/btw theirs" "$(ms $((HT + 500)))" sidO; } > "$BTW/other-session"
{ hl "/btw mine" "$(ms "$HT")"; printf 'not json /btw at all\n{"display":"/btw x","sessionId":"sidH","timestamp":\n'; } > "$BTW/broken"
{ hl "/btw mine" "$(ms "$HT")"; printf '{"display":"/btw x","pastedContents":{},"project":"/p","sessionId":"sidH"}\n'; } > "$BTW/no-timestamp"
{ hl "/btw mine" "$(ms "$HT")"; hl "/btw x" '"2026-12-12T10:00:00Z"'; hl "/btw y" null; hl "/btw z" true; } > "$BTW/bad-timestamp"
{ hl "/btw mine" "$(ms "$HT")"; hl "/btw x" "$(ms $((HT + 500)))" -; } > "$BTW/no-session"
{ hl "/btw mine" "$(ms "$HT")"; printf '{"pastedContents":{},"timestamp":%s,"project":"/btw","sessionId":"sidH"}\n' "$(ms $((HT + 500)))"; } > "$BTW/no-display"
{ hl "/btw mine" "$(ms "$HT")"; hl "/btwx" "$(ms $((HT + 500)))"; hl "ask about /btw" "$(ms $((HT + 600)))"; hl " /btw lead" "$(ms $((HT + 700)))"; } > "$BTW/not-btw"
{ hl "/btw mine" "$(ms $((HT - 10)))"; hl "/btw" "$(ms "$HT")"; } > "$BTW/bare"
{ hl "/btw mine" "$(ms "$HT")"; hl "/btw x" "$(ms $((HT + 500)))" | tr -d '\n'; } > "$BTW/partial"
{ hl "/btw theirs" "$(ms "$HT")" sidO; hl "hello" "$(ms "$HT")"; } > "$BTW/none"
{ hl "/btw mine" "$(ms "$HT")"; printf '[1,2]\n"/btw"\n{"display":"/btw x","timestamp":%s,"sessionId":["sidH"]}\n' "$(ms $((HT + 500)))"; } > "$BTW/not-object"
: > "$BTW/empty"
btw_rows="newest:$HT other-session:$HT broken:$HT no-timestamp:$HT bad-timestamp:$HT no-session:$HT no-display:$HT not-btw:$HT bare:$HT partial:$HT none: not-object:$HT empty: missing:"
for row in $btw_rows; do
  got="$(SMART_COMPACT_HISTORY_FILE="$BTW/${row%%:*}" ic __btw_last sidH 2>&1)"
  ck "btw-${row%%:*}" "${row#*:}" "$got" "history '${row%%:*}': '${row#*:}'"
  got="$(SMART_COMPACT_HISTORY_FILE="$BTW/${row%%:*}" PATH="$CTX_NOJQ" "$CTX_NOJQ/bash" -c 'set -u; . "$1"; __btw_last sidH' _ "$T/smart-compact-common.sh" 2>&1)"
  ck "btw-nojq-${row%%:*}" "${row#*:}" "$got" "no jq (python 3): history '${row%%:*}' gives '${row#*:}' as well"
done
got="$(SMART_COMPACT_HISTORY_FILE="$BTW/newest" PATH="$CTX_NOPY" "$CTX_NOPY/bash" -c 'set -u; . "$1"; __btw_last sidH' _ "$T/smart-compact-common.sh" 2>&1)"
ck btw-no-parser "" "$got" "neither jq nor python: nothing, nothing on stderr"
got="$(SMART_COMPACT_HISTORY_FILE="$BTW" ic __btw_last sidH 2>&1)"
ck btw-directory "" "$got" "the history path is a directory: nothing, nothing on stderr"
if [ "$(id -u)" != 0 ]; then
  cp "$BTW/newest" "$BTW/unreadable"; chmod 000 "$BTW/unreadable"
  got="$(SMART_COMPACT_HISTORY_FILE="$BTW/unreadable" ic __btw_last sidH 2>&1)"
  ck btw-unreadable "" "$got" "an unreadable history: nothing, nothing on stderr"
else
  echo "SKIP [btw-unreadable] running as root"
fi
cp "$BTW/newest" "$CLAUDE_CONFIG_DIR/history.jsonl"
got="$(env -u SMART_COMPACT_HISTORY_FILE bash -c 'set -u; . "$1"; __btw_last sidH' _ "$T/smart-compact-common.sh" 2>&1)"
ck btw-default-path "$HT" "$got" "no SMART_COMPACT_HISTORY_FILE: <CLAUDE_CONFIG_DIR>/history.jsonl is read"
rm -f "$CLAUDE_CONFIG_DIR/history.jsonl"
got="$(SMART_COMPACT_HISTORY_FILE="$BTW/newest" ic __btw_last '' 2>&1)"
ck btw-empty-session "" "$got" "an empty sessionId: nothing"

# __cache_hot_until <transcript> [<sessionId>]: the session's newest /btw counts as a request too, the latest of the three
# wins. The sessionId defaults to the transcript's name (<sessionId>.jsonl). History that cannot be used: the transcript alone.
{ h_api "$HT"; ctx_u; } > "$HOT/sidH.jsonl"
{ ctx_u; h_asst "$HT"; } > "$HOT/sidA.jsonl"
{ ctx_u; } > "$HOT/sidN.jsonl"
cp "$HOT/sidH.jsonl" "$HOT/sidZ.jsonl"
{ hl "/btw later" "$(ms $((HT + 300)))"; hl "/btw asst" "$(ms $((HT + 100)))" sidA; hl "/btw only" "$(ms "$HT")" sidN; hl "/btw other" "$(ms $((HT + 300)))" sidX; } > "$BTW/hot"
{ hl "/btw earlier" "$(ms $((HT - 300)))"; } > "$BTW/hot-older"
printf 'garbage /btw\n{"display":"/btw","sessionId":"sidH"\n' > "$BTW/hot-broken"
while read -r name hist tp sid want; do
  [ "$sid" != - ] || sid=''
  got="$(SMART_COMPACT_HISTORY_FILE="$BTW/$hist" ic __cache_hot_until "$HOT/$tp" ${sid:+"$sid"} 2>&1)"
  ck "hot-btw-$name" "$want" "$got" "transcript $tp, history $hist${sid:+, sessionId $sid}: $want"
done <<ROWS
later hot sidH.jsonl - $((HT + 300 + 3600))
later-explicit-sid hot sidH.jsonl sidH $((HT + 300 + 3600))
other-sid-named hot sidH.jsonl sidX $((HT + 300 + 3600))
older hot-older sidH.jsonl - $((HT + 3600))
over-assistant hot sidA.jsonl - $((HT + 100 + 3600))
only-btw hot sidN.jsonl - $((HT + 3600))
broken-history hot-broken sidH.jsonl - $((HT + 3600))
missing-history nowhere sidH.jsonl - $((HT + 3600))
other-session hot sidZ.jsonl - $((HT + 3600))
ROWS
got="$(SMART_COMPACT_HISTORY_FILE="$BTW/hot" PATH="$CTX_NOJQ" "$CTX_NOJQ/bash" -c 'set -u; . "$1"; __cache_hot_until "$2"' _ "$T/smart-compact-common.sh" "$HOT/sidH.jsonl" 2>&1)"
ck hot-btw-nojq "$((HT + 300 + 3600))" "$got" "no jq (python 3): the later /btw counts as well"

# a long transcript whose newest api-request is at the end is answered from the tail
hbig="$HOT/big"; : > "$hbig"
for _ in $(seq 1 2000); do printf '{"type":"user","isSidechain":false,"message":{"role":"user","content":"%s"}}\n' "$(head -c 20000 /dev/zero | tr '\0' x)"; done >> "$hbig"
h_api "$HT" >> "$hbig"
s=$(date +%s.%N); got="$(hot "$hbig")"; e=$(date +%s.%N)
{ [ "$got" = $((HT + 3600)) ] && awk -v a="$s" -v b="$e" 'BEGIN{exit !(b-a < 3)}'; } && pass hot-big-fast "40 MB transcript, api-request at the end: right answer in $(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.2f", b-a}') s" || bad hot-big-fast "answer under 3 s" "'$got' in $(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.2f", b-a}') s"
rm -f "$hbig"
# the scan stops at the answer: a tac that never ends (yes) leaves nothing of its own behind, and the call is quick
h_api "$HT" > "$HOT/one-api"
# (its own fake tac dirs: the ones above belong to the rows that use them)
HOT_FYES="$T/hot-fyes"; HOT_FYES_PY="$T/hot-fyes-py"; mkdir -p "$HOT_FYES" "$HOT_FYES_PY"
printf '#!/bin/sh\ncat "%s"\nexec yes filler\n' "$HOT/one-api" > "$HOT_FYES/tac"; chmod +x "$HOT_FYES/tac"
for b in bash tail grep wc head dirname cat python3 yes date; do ln -sf "$(command -v "$b")" "$HOT_FYES_PY/$b"; done
cp "$HOT_FYES/tac" "$HOT_FYES_PY/tac"
for b in tmux cswap; do ln -sf "$TESTS_DIR/fakes/$b" "$HOT_FYES_PY/$b"; done
iso_guard "$HOT_FYES_PY" "$HOT_FYES_PY"
for pp in jq python3; do
  if [ "$pp" = jq ]; then ye_path="$HOT_FYES:$PATH"; else ye_path="$HOT_FYES_PY"; fi
  s=$(date +%s.%N)
  got="$(CTX_ROW_MARK="hot-stop-$pp" PATH="$ye_path" bash -c 'set -u; . "$1"; v="$(__cache_hot_until "$2")"; printf "%s" "$v"' _ "$T/smart-compact-common.sh" "$CTX/at" 2>/dev/null)"
  e=$(date +%s.%N)
  sleep 0.5
  left="$(ctx_row_procs "hot-stop-$pp" "yes|grep|$pp" | paste -sd' ')"
  { [ "$got" = $((HT + 3600)) ] && [ -z "$left" ] && awk -v a="$s" -v b="$e" 'BEGIN{exit !(b-a < 1.5)}'; } && pass "hot-producers-stopped-$pp" "back in $(awk -v a="$s" -v b="$e" 'BEGIN{printf "%.2f", b-a}') s, no yes, grep or $pp left 0.5 s later" || bad "hot-producers-stopped-$pp" "right answer within 1.5 s, nothing left" "left: ${left:-none}, got '$got'"
  for e in $left; do kill "${e%%:*}" 2>/dev/null; done
done

# ---- __stopped_ttl: stopped's timeout from Claude Code's idle_prompt threshold (closing review of #92) ----
# The spec: messageIdleNotifThresholdMs (default 60000) plus 20 s. Claude Code 2.1.346 reads it from its global config,
# <CLAUDE_CONFIG_DIR or ~>/.claude.json (the e2e scenario idle-after-block sets it there and measures it). Seconds are
# rounded up; a value that is missing or not a non-negative number falls back to 80 (SMART_COMPACT_STOPPED_TTL_SEC).
ck() { if [ "$2" = "$3" ]; then pass "$1" "$4"; else bad "$1" "$4" "want '$2', got '$3'"; fi; }
STL="$T/stl"; mkdir -p "$STL"
while IFS='|' read -r name json want; do
  [ "$json" = MISSING ] && rm -f "$STL/.claude.json" || printf '%s\n' "$json" > "$STL/.claude.json"
  got="$(CLAUDE_CONFIG_DIR="$STL" ic __stopped_ttl 2>&1)"
  ck "stopped-ttl-$name" "$want" "$got" "~/.claude.json $json: stopped times out after $want s"
  got="$(CLAUDE_CONFIG_DIR="$STL" PATH="$CTX_NOJQ" "$CTX_NOJQ/bash" -c 'set -u; . "$1"; __stopped_ttl' _ "$T/smart-compact-common.sh" 2>&1)"
  ck "stopped-ttl-nojq-$name" "$want" "$got" "no jq (python 3): $json gives $want s as well"
done <<'ROWS'
default|{"theme":"dark"}|80
missing-file|MISSING|80
set-30s|{"messageIdleNotifThresholdMs":30000}|50
set-90s|{"messageIdleNotifThresholdMs":90000}|110
round-up|{"messageIdleNotifThresholdMs":1500}|22
zero|{"messageIdleNotifThresholdMs":0}|20
fraction|{"messageIdleNotifThresholdMs":2500.5}|23
negative|{"messageIdleNotifThresholdMs":-5}|80
string|{"messageIdleNotifThresholdMs":"30000"}|80
null|{"messageIdleNotifThresholdMs":null}|80
boolean|{"messageIdleNotifThresholdMs":true}|80
nested|{"projects":{"x":{"messageIdleNotifThresholdMs":1000}}}|80
broken|{"messageIdleNotifThresholdMs":30000|80
not-object|[1,2]|80
ROWS
printf '{"messageIdleNotifThresholdMs":30000}\n' > "$STL/.claude.json"
got="$(CLAUDE_CONFIG_DIR="$STL" PATH="$CTX_NOPY" "$CTX_NOPY/bash" -c 'set -u; . "$1"; __stopped_ttl' _ "$T/smart-compact-common.sh" 2>&1)"
ck stopped-ttl-no-parser 80 "$got" "neither jq nor python: 80, nothing on stderr"
mkdir -p "$STL/home"; printf '{"messageIdleNotifThresholdMs":10000}\n' > "$STL/home/.claude.json"
got="$(env -u CLAUDE_CONFIG_DIR HOME="$STL/home" bash -c 'set -u; . "$1"; __stopped_ttl' _ "$T/smart-compact-common.sh" 2>&1)"
ck stopped-ttl-home 30 "$got" "no CLAUDE_CONFIG_DIR: ~/.claude.json is read"
# (closing review round 2, codex P2) the account's legacy <dir>/.config.json does not hide the setting: Claude Code
# reads messageIdleNotifThresholdMs from .claude.json, so that is the file read, whatever else is next to it
mkdir -p "$STL/cfgdir"; printf '{"messageIdleNotifThresholdMs":10000}\n' > "$STL/cfgdir/.claude.json"
printf '{"oauthAccount":{"emailAddress":"a@x.com"}}\n' > "$STL/cfgdir/.config.json"
got="$(CLAUDE_CONFIG_DIR="$STL/cfgdir" ic __stopped_ttl 2>&1)"
ck stopped-ttl-config-json-beside 30 "$got" "a .config.json next to .claude.json (the setting only in .claude.json): 30 s, not 80"
printf '{"messageIdleNotifThresholdMs":90000}\n' > "$STL/cfgdir/.config.json"; rm -f "$STL/cfgdir/.claude.json"
got="$(CLAUDE_CONFIG_DIR="$STL/cfgdir" ic __stopped_ttl 2>&1)"
ck stopped-ttl-config-json-only 80 "$got" "the setting only in .config.json: not read there, 80"
# the planned flow's timeout rule uses it: stopped 51 s old with a 30 s threshold has expired, 49 s old has not
printf '{"messageIdleNotifThresholdMs":30000}\n' > "$STL/.claude.json"
for age in 49 51; do
  got="$(CLAUDE_CONFIG_DIR="$STL" bash -c 'set -u; . "$1"; SC_kind=planned SC_phase=stopped SC_phase_at=$(( 1000 - $2 )) SC_armed_key=k SC_armed_win=5h SC_armed_resets=1; __phase_ttl_check 1000; echo "$? $SC_phase"' _ "$T/smart-compact-common.sh" "$age" 2>&1)"
  ck "stopped-ttl-check-$age" "$([ "$age" = 51 ] && echo '0 standby' || echo '1 stopped')" "$got" "a 30 s threshold: stopped $age s old $([ "$age" = 51 ] && echo has || echo has not) expired (50 s)"
done
rm -rf "$STL"

exit $fail
