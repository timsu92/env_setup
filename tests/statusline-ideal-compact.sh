#!/usr/bin/env bash
# Tests for statusline.sh's ideal-compact budget line (the third line).
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
FILES="$TESTS_DIR/../ansible/roles/claude_code/files"
BASH_BIN="$(command -v bash)"
T="$ISO/t"
mkdir -p "$T/deploy" "$T/nolib" "$T/ledger" "$T/cfg"
# A process whose environment holds no TMUX/STY: the "claude" that __mux_backend inspects.
env -i sleep 600 & BARE_PID=$!
# The fake tmux reports this shell (BARE_PID's parent) as the pane pid, so a
# tmux backend is seen as hosting claude.
export FAKE_PANE_PID=$$
trap 'kill "$BARE_PID" 2>/dev/null; rm -rf "$ISO"' EXIT

# Deployed-style layouts (repo files lack the exec bit).
for d in deploy nolib; do cp "$FILES/statusline.sh" "$T/$d/statusline.sh"; done
cp "$FILES/common-helpers.sh" "$T/deploy/common-helpers.sh"
# A stub helper: scripted answers per mode, every call logged by mode.
for d in deploy nolib; do
  cat > "$T/$d/hwap-helper.sh" <<'STUB'
#!/usr/bin/env bash
echo "${1:-default}" >> "$STUB_LOG"
case "${1:-}" in
  current)  printf '%s\n' "$STUB_CURRENT" ;;
  accounts) printf '%s\n' "$STUB_ACCOUNTS" ;;
  --with-usage) printf '%s\n%s' "$STUB_DECISION" "$STUB_USAGE" ;;
  *) printf '%s' "$STUB_DECISION" ;;
esac
STUB
  chmod +x "$T/$d/statusline.sh" "$T/$d/hwap-helper.sh"
done
echo '{"oauthAccount":{"emailAddress":"ic-test@example.invalid"}}' > "$T/cfg/.claude.json"
NOW="$(date +%s)"

# Plan with 4 tasks, ledger with 2 done, plan-path next to it.
PLAN="$T/ledger/plan.md"
printf '### Task 1: a\n### Task 2: b\n### Task 3: c\n### Task 4: d\n' > "$PLAN"
LEDGER="$T/ledger/progress.md"
printf 'Task 1: complete\nTask 2: complete\n' > "$LEDGER"
echo "$PLAN" > "$T/ledger/plan-path"
OLD="$T/old"; mkdir -p "$OLD"
printf 'Task 1: complete\nTask 2: complete\n' > "$OLD/progress.md"   # no plan-path, no header: plan unknown

PROJ="$IC_TMP_BASE/-sl-proj"
HIST="$PROJ/smart-compact-history"
# hist <c5>: one history line for key k1 (fields: ts ledger done key p5 r5 p7 r7 dirty c5 c7 b5done b5pct b5r b7done b7pct b7r)
hist() { mkdir -p "$PROJ"; printf '%s\t%s\t1\tk1\t0\t0\t0\t0\t0\t%s\t-\t-\t-\t-\t-\t-\t-\n' "$NOW" "$LEDGER" "$1" > "$HIST"; }

fail=0; n=0
check() { if [ "$2" = 1 ]; then echo "PASS $1"; else echo "FAIL $1 -> $3"; fail=1; fi; }

SID=''; SDIR=''
new_session() { n=$((n+1)); SID="icsl-$$-$n"; SDIR="$PROJ/$SID"; mkdir -p "$SDIR"; rm -f "$HIST"; : > "$T/log"; }
state() { printf '%s\n' "$@" > "$SDIR/smart-compact-state"; }
# render [deploy|nolib]: sets RAW, TXT, CALLS (helper modes, one per line)
render() {
  local dir="${1:-deploy}"
  RAW="$(printf '{"session_id":"%s","transcript_path":"%s/%s.jsonl","model":{"display_name":"M"},"workspace":{"current_dir":"%s"}}' \
      "$SID" "$ISO/projects/-sl-proj" "$SID" "$T" |
    env STATUSLINE_COLS=200 CLAUDE_CONFIG_DIR="$T/cfg" IC_CLAUDE_PID="$BARE_PID" ${BACKEND_ENV:-} \
        STUB_LOG="$T/log" STUB_DECISION=ok STUB_USAGE=none \
        STUB_CURRENT="${CURRENT:-usage k1 67 0 20 0 97 99 120 3}" STUB_ACCOUNTS="" \
        "$BASH_BIN" "$T/$dir/statusline.sh" 2>/dev/null)"
  TXT="$(printf '%s' "$RAW" | sed 's/\x1b\[[0-9;]*m//g')"
  SAME="$(printf '%s' "$TXT" | sed '1s/^[^ ]* //')"   # the first glyph is random
  CALLS="$(cat "$T/log")"
  LINE3="$(printf '%s' "$TXT" | sed -n 3p)"
}
WARN_SGR=$'\033[1;38;2;224;175;104m'
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
ok() { check "$1" 1; }
bad() { check "$1" 0 "$2"; }
line3_is() { [ "$LINE3" = "$2" ] && ok "$1" || bad "$1" "line3 '$LINE3' want '$2'"; }
line3_has() { has "$LINE3" "$2" && ok "$1" || bad "$1" "line3 '$LINE3' lacks '$2'"; }
line3_lacks() { has "$LINE3" "$2" && bad "$1" "line3 '$LINE3' has '$2'" || ok "$1"; }

# 1. No state: today's output, two lines, no helper calls beyond the usual one.
new_session; render
[ "$(printf '%s\n' "$TXT" | wc -l)" = 2 ] && ! has "$TXT" '📋' && ok "no state: two lines, no budget line" || bad "no state: two lines" "$TXT"
[ "$(grep -c '^current$\|^accounts$' <<<"$CALLS")" = 0 ] && ok "no state: no current/accounts call" || bad "no state: helper calls" "$CALLS"
BASE_RAW="$RAW"

# 2. State without a ledger: only the phase part is printed, and only when it is not empty.
new_session; state phase=armed ledger=
render
line3_is "no ledger: phase only" '[armed]'
[ "$(grep -c '^current$\|^accounts$' <<<"$CALLS")" = 0 ] && ok "no ledger: no current/accounts call" || bad "no ledger: helper calls" "$CALLS"
line3_lacks "no ledger: no budget text" '📋'
new_session; state phase=armed
render; line3_is "no ledger field: phase only" '[armed]'
new_session; state phase=compacting kind=forced "phase_at=$((NOW-5))"
render; line3_is "no ledger: forced compacting" '[compacting]'
new_session; state phase=armed skip=1 suppress=1 inputbox_fail=1
render; line3_is "no ledger: flags follow the phase" '[armed] skip suppressed · input box check failed'
for ph in standby waiting; do
  new_session; state phase=$ph kind=forced "phase_at=$((NOW-5))" "pc_pid=$$"
  render
  [ "$(printf '%s\n' "$TXT" | wc -l)" = 2 ] && ok "no ledger: $ph prints nothing" || bad "no ledger: $ph prints nothing" "$TXT"
  [ "$(grep -c '^current$\|^accounts$' <<<"$CALLS")" = 0 ] && ok "no ledger: $ph, no helper call" || bad "no ledger: $ph, helper calls" "$CALLS"
done
new_session; state phase=standby skip=1 suppress=1 inputbox_fail=1
render
[ "$(printf '%s\n' "$TXT" | wc -l)" = 2 ] && ok "no ledger: standby with flags prints nothing" || bad "no ledger: standby with flags prints nothing" "$TXT"

# 3. A ledger path that is not readable counts as no ledger.
new_session; state phase=armed "ledger=$T/ledger/missing.md"
render
line3_is "unreadable ledger: phase only" '[armed]'
[ "$(grep -c '^current$\|^accounts$' <<<"$CALLS")" = 0 ] && ok "unreadable ledger: no helper call" || bad "unreadable ledger: helper calls" "$CALLS"

# 4. 2 of 4 done, budget 4 (SMART_COMPACT_WARN_TASKS) -> warning colour; phase standby is not shown.
new_session; state phase=standby "ledger=$LEDGER"; hist 7.0
BACKEND_ENV="TMUX=$T/sock,1,0 TMUX_PANE=%1" render; BACKEND_ENV=''
line3_is "budget 4: text" '📋 2 left · budget 4'
has "$RAW" "$WARN_SGR" && ok "budget 4: warning colour" || bad "budget 4: warning colour" "no SGR 1;38;2;224;175;104"
[ "$(grep -c '^current$' <<<"$CALLS")" = 1 ] && [ "$(grep -c '^accounts$' <<<"$CALLS")" = 1 ] && ok "ledger: one current and one accounts call" || bad "helper calls" "$CALLS"

# 5. Budget 5, just above the warning line, and budget 9: not the warning colour.
new_session; state phase=standby "ledger=$LEDGER"; hist 5.5
render
line3_is "budget 5: text" '📋 2 left · budget 5'
has "$RAW" "$WARN_SGR" && bad "budget 5: no warning colour" "SGR present" || ok "budget 5: no warning colour"
new_session; state phase=standby "ledger=$LEDGER"; hist 3.3
render
line3_is "budget 9: text" '📋 2 left · budget 9'
has "$RAW" "$WARN_SGR" && bad "budget 9: no warning colour" "SGR present" || ok "budget 9: no warning colour"

# 6. Old-style ledger: tasks left unknown.
new_session; state phase=standby "ledger=$OLD/progress.md"; hist 5.5
BACKEND_ENV="TMUX=$T/sock,1,0 TMUX_PANE=%1" render; BACKEND_ENV=''
line3_is "old-style ledger: ? left" '📋 ? left · budget 5'

# 7. Empty history: budget unknown, no warning colour.
new_session; state phase=standby "ledger=$LEDGER"
render
line3_is "no history: budget ?" '📋 2 left · budget ?'
has "$RAW" "$WARN_SGR" && bad "budget ?: no warning colour" "SGR present" || ok "budget ?: no warning colour"

# 8. Phase, skip, suppressed.
new_session; state phase=armed "ledger=$LEDGER"; hist 3.3
render; line3_is "armed phase" '📋 2 left · budget 9 [armed]'
new_session; state phase=armed skip=1 "ledger=$LEDGER"; hist 3.3
render; line3_is "skip" '📋 2 left · budget 9 [armed] skip'
new_session; state phase=standby suppress=1 "ledger=$LEDGER"; hist 3.3
render; line3_is "suppressed" '📋 2 left · budget 9 suppressed'

# 9. An expired to-compact shows no phase, and the state file is not touched.
new_session; state phase=to-compact "phase_at=$((NOW-1000))" "ledger=$LEDGER"; hist 3.3
BEFORE="$(cat "$SDIR/smart-compact-state")"; BEFORE_M="$(stat -c %Y.%y "$SDIR/smart-compact-state")"
render
line3_is "expired to-compact: no phase" '📋 2 left · budget 9'
[ "$(cat "$SDIR/smart-compact-state")" = "$BEFORE" ] && [ "$(stat -c %Y.%y "$SDIR/smart-compact-state")" = "$BEFORE_M" ] \
  && ok "expired to-compact: state file unchanged" || bad "state file unchanged" "changed"
new_session; state phase=to-compact "phase_at=$((NOW-5))" "ledger=$LEDGER"; hist 3.3
render; line3_is "fresh to-compact is shown" '📋 2 left · budget 9 [to-compact]'

# 9b. The third line shows the forced flow's phase too, except waiting (the Paused line explains that one).
for ph in queued stopping compacting; do
  new_session; state phase=$ph kind=forced "phase_at=$((NOW-5))" "ledger=$LEDGER"; hist 3.3
  render; line3_is "forced $ph shown" "📋 2 left · budget 9 [$ph]"
done
new_session; state phase=queued kind=planned "phase_at=$((NOW-5))" "ledger=$LEDGER"; hist 3.3
render; line3_is "planned queued is shown" '📋 2 left · budget 9 [queued]'
for k in planned forced; do
  new_session; state phase=waiting kind=$k "phase_at=$((NOW-5))" "pc_pid=$$" "ledger=$LEDGER"; hist 3.3
  render; line3_is "waiting has no label ($k)" '📋 2 left · budget 9'
done
new_session; state phase=compacting kind=forced "phase_at=$((NOW-1000))" "ledger=$LEDGER"; hist 3.3
render; line3_is "forced compacting expired" '📋 2 left · budget 9'
new_session; state phase=compacting kind=forced "phase_at=$((NOW-800))" "ledger=$LEDGER"; hist 3.3
render; line3_is "forced compacting past the planned TTL but not its own" '📋 2 left · budget 9 [compacting]'
new_session; state phase=stopping kind=forced "phase_at=$((NOW-130))" "ledger=$LEDGER"; hist 3.3
render; line3_is "forced stopping expired" '📋 2 left · budget 9'
new_session; state phase=compacting kind=planned "phase_at=$((NOW-1000))" "ledger=$LEDGER"; hist 3.3
render; line3_is "planned compacting past the TTL: standby" '📋 2 left · budget 9'
new_session; state phase=armed kind=forced "ledger=$LEDGER"; hist 3.3
render; line3_is "forced-kind with a planned phase" '📋 2 left · budget 9 [armed]'
new_session; state phase=to-compact kind=forced "phase_at=$((NOW-1000))" "ledger=$LEDGER"; hist 3.3
render; line3_is "forced-kind with an expired planned phase" '📋 2 left · budget 9'

# 9c. B3: files an older version left behind are not read.
new_session; printf '%s\n' phase=armed "ledger=$LEDGER" > "$SDIR/ideal-compact-state"; hist 3.3
render
[ "$(printf '%s\n' "$TXT" | wc -l)" = 2 ] && ok "old ideal-compact-state: no budget line" || bad "old ideal-compact-state" "$TXT"
new_session; state phase=armed "ledger=$LEDGER"
mkdir -p "$PROJ"; printf '%s\t%s\t1\tk1\t0\t0\t0\t0\t0\t%s\t-\t-\t-\t-\t-\t-\t-\n' "$NOW" "$LEDGER" 3.3 > "$PROJ/ideal-compact-history"
render; line3_is "old ideal-compact-history: budget unknown" '📋 2 left · budget ? [armed]'
rm -f "$PROJ/ideal-compact-history"

# 10. No backend: the text appears with budget <= 4 only.
new_session; state phase=armed "ledger=$LEDGER"; hist 7.0
render; line3_is "budget 4, no backend" '📋 2 left · budget 4 [armed] · no auto-compact: no tmux/screen'
new_session; state phase=armed "ledger=$LEDGER"; hist 5.5
render; line3_lacks "budget 5, no backend: no such text" 'no auto-compact'
new_session; state phase=armed "ledger=$LEDGER"; hist 3.3
render; line3_lacks "budget 9, no backend: no such text" 'no auto-compact'
new_session; state phase=armed "ledger=$LEDGER"; hist 7.0
BACKEND_ENV="TMUX=$T/sock,1,0 TMUX_PANE=%1" render; BACKEND_ENV=''
line3_lacks "budget 4, tmux: no such text" 'no auto-compact'
new_session; state phase=armed "ledger=$LEDGER"
render; line3_lacks "budget ?, no backend: no such text" 'no auto-compact'

# 11. Input box check failed.
new_session; state phase=armed inputbox_fail=1 "ledger=$LEDGER"; hist 3.3
render; line3_is "inputbox_fail" '📋 2 left · budget 9 [armed] · input box check failed'
# all three flags with a ledger: skip and suppressed after the label, the input box check last
new_session; state phase=armed skip=1 suppress=1 inputbox_fail=1 "ledger=$LEDGER"; hist 3.3
render; line3_is "all flags, ledger" '📋 2 left · budget 9 [armed] skip suppressed · input box check failed'

# 12. A garbage state file renders and exits 0.
new_session; printf '\377\000garbage\nphase=bogus\nledger\n=\n' > "$SDIR/smart-compact-state"
RAW="$(printf '{"session_id":"%s","transcript_path":"%s/%s.jsonl","model":{"display_name":"M"}}' "$SID" "$ISO/projects/-sl-proj" "$SID" |
  env STATUSLINE_COLS=200 CLAUDE_CONFIG_DIR="$T/cfg" IC_CLAUDE_PID="$BARE_PID" STUB_LOG="$T/log" STUB_DECISION=ok STUB_USAGE=none \
      STUB_CURRENT="usage k1 67 0 20 0 97 99 120 3" STUB_ACCOUNTS="" "$BASH_BIN" "$T/deploy/statusline.sh" 2>/dev/null)"; rc=$?
[ "$rc" = 0 ] && has "$RAW" 'M' && ok "garbage state: renders, exit 0" || bad "garbage state" "rc=$rc"
[ "$(printf '%s\n' "$RAW" | wc -l)" = 2 ] && ok "garbage state: no budget line" || bad "garbage state lines" "$RAW"

# 13. Without the library the output is today's, even with a ledger in the state.
new_session; state phase=armed "ledger=$LEDGER"; hist 5.5
render nolib; NOLIB_TXT="$TXT"; NOLIB_SAME="$SAME"
[ "$(printf '%s\n' "$NOLIB_TXT" | wc -l)" = 2 ] && ! has "$NOLIB_TXT" '📋' && ok "no library: two lines, no budget line" || bad "no library" "$NOLIB_TXT"
new_session; render nolib
[ "$SAME" = "$NOLIB_SAME" ] && ok "no library: same output with or without a state" || bad "no library: same output" "differs"
new_session; render
[ "$SAME" = "$NOLIB_SAME" ] && ok "no state: same text as without the library" || bad "no state vs no library" "$TXT vs $NOLIB_TXT"

# 14. The session's checkpoint-hold-until is no longer read (nothing writes it).
new_session; echo $((NOW+640)) > "$SDIR/checkpoint-hold-until"
render
has "$TXT" 'Paused' && bad "session hold file ignored" "$TXT" || ok "session hold file ignored"
# The global hold file is still read from the IC_TMP_BASE seam, with the session's file next to it.
new_session; echo $((NOW+640)) > "$SDIR/checkpoint-hold-until"; echo $((NOW+3700)) > "$IC_TMP_BASE/hwap-hold-until"
render
has "$TXT" 'Paused, resuming in 1h' && ok "global hold file via IC_TMP_BASE is read" || bad "global hold file" "$TXT"
rm -f "$IC_TMP_BASE/hwap-hold-until"

exit $fail
