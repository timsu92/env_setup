#!/usr/bin/env bash
# Tests for statusline.sh's smart compact budget line (the third line).
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/progress.sh"
FILES="$TESTS_DIR/../ansible/roles/claude_code/files"
BASH_BIN="$(command -v bash)"
T="$ISO/t"
mkdir -p "$T/deploy" "$T/nolib" "$T/cfg"
# A process whose environment holds no TMUX: the "claude" that __mux_backend inspects.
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
all=" $* "
case "${1:-}" in
  current)  printf '%s\n' "$STUB_CURRENT" ;;
  accounts) printf '%s\n' "$STUB_ACCOUNTS" ;;
  emails)   printf '%s\n' "$STUB_EMAILS" ;;
  --with-usage) printf '%s\n%s' "$STUB_DECISION" "$STUB_USAGE"
                case "$all" in *" --emails "*) echo with-emails >> "$STUB_LOG"; printf '\n%s' "$STUB_EMAILS" ;; esac ;;
  *) printf '%s' "$STUB_DECISION" ;;
esac
STUB
  chmod +x "$T/$d/statusline.sh" "$T/$d/hwap-helper.sh"
done
echo '{"oauthAccount":{"emailAddress":"ic-test@example.invalid"}}' > "$T/cfg/.claude.json"
NOW="$(date +%s)"

# Two of five units left: two are done and one is dropped.
PRG="$T/group/.problem-router/progress/own.tsv"
prog "$PRG" '#1.1=todo' '#1.2=todo' '#1.3=todo' '#1.4=todo' '#1.5=todo' '#1.1=done: ok' '#1.2=done: ok' '#1.3=dropped' 'decision=done'

PROJ="$SC_TMP_BASE/-sl-proj"
HIST="$PROJ/smart-compact-unit-history"
# hist <c5>: one history line for key k1 (fields: ts file done key p5 r5 p7 r7 dirty c5 c7 b5done b5pct b5r b7done b7pct b7r)
hist() { mkdir -p "$PROJ"; printf '%s\t%s\t1\tk1\t0\t0\t0\t0\t0\t%s\t-\t-\t-\t-\t-\t-\t-\n' "$NOW" "$PRG" "$1" > "$HIST"; }

fail=0; n=0
check() { if [ "$2" = 1 ]; then echo "PASS $1"; else echo "FAIL $1 -> $3"; fail=1; fi; }

SID=''; SDIR=''
new_session() { n=$((n+1)); SID="icsl-$$-$n"; SDIR="$PROJ/$SID"; mkdir -p "$SDIR"; rm -f "$HIST"; : > "$T/log"; }
state() { printf '%s\n' "$@" > "$SDIR/smart-compact-state"; }
DEFAULT_EMAILS=$'1 sw-a@example.com\n2 sw-b@example.com\n3 sw-c@example.com'
# render [deploy|nolib]: sets RAW, TXT, CALLS (helper modes, one per line)
render() {
  local dir="${1:-deploy}"
  RAW="$(printf '{"session_id":"%s","transcript_path":"%s/%s.jsonl","model":{"display_name":"M"},"workspace":{"current_dir":"%s"}}' \
      "$SID" "$ISO/projects/-sl-proj" "$SID" "$T" |
    env -u TERM STATUSLINE_COLS="${COLS-200}" COLUMNS="${COLUMNS_ENV:-}" CLAUDE_CONFIG_DIR="$T/cfg" SC_CLAUDE_PID="$BARE_PID" ${BACKEND_ENV:-} \
        STUB_LOG="$T/log" STUB_DECISION=ok STUB_USAGE=none \
        STUB_CURRENT="${CURRENT:-usage k1 67 0 20 0 97 99 120 3}" STUB_ACCOUNTS="" STUB_EMAILS="${EMAILS-$DEFAULT_EMAILS}" \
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

# 2. State without a progress file: only the phase part is printed, and only when it is not empty.
new_session; state phase=armed progress=
render
line3_is "no progress file: phase only" '[armed]'
[ "$(grep -c '^current$\|^accounts$' <<<"$CALLS")" = 0 ] && ok "no progress file: no current/accounts call" || bad "no progress file: helper calls" "$CALLS"
line3_lacks "no progress file: no budget text" '📋'
new_session; state phase=armed
render; line3_is "no progress field: phase only" '[armed]'
new_session; state phase=compacting kind=forced "phase_at=$((NOW-5))"
render; line3_is "no progress file: forced compacting" '[compacting]'
new_session; state phase=armed skip=1 suppress=1 inputbox_fail=1
render; line3_is "no progress file: flags follow the phase" '[armed] skip suppressed · input box check failed'
for ph in standby waiting; do
  new_session; state phase=$ph kind=forced "phase_at=$((NOW-5))" "pc_pid=$$"
  render
  [ "$(printf '%s\n' "$TXT" | wc -l)" = 2 ] && ok "no progress file: $ph prints nothing" || bad "no progress file: $ph prints nothing" "$TXT"
  [ "$(grep -c '^current$\|^accounts$' <<<"$CALLS")" = 0 ] && ok "no progress file: $ph, no helper call" || bad "no progress file: $ph, helper calls" "$CALLS"
done
new_session; state phase=standby suppress=1 inputbox_fail=1
render
[ "$(printf '%s\n' "$TXT" | wc -l)" = 2 ] && ok "no progress file: standby with flags prints nothing" || bad "no progress file: standby with flags prints nothing" "$TXT"
# the window's skip (/smart-compact-skip, #98) is shown in standby too, with the other flags
new_session; state phase=standby skip=1 suppress=1 inputbox_fail=1
render; line3_is "no progress file: standby with a skip" 'skip suppressed · input box check failed'
# only while it holds for the account the statusline reads and its usage hint (nothing known holds)
SK_KEY=ic-test@example.invalid-personal SK_R5=$((NOW + 9000)) SK_R7=$((NOW + 90000))
printf '50 %s 20 %s\n' $SK_R5 $SK_R7 > "$HWAP_HINT_DIR/usage-$SK_KEY"
new_session; state phase=standby skip=1 skip_key=$SK_KEY skip_win=5h skip_resets=$SK_R5
render; line3_is "skip for this window" 'skip'
new_session; state phase=standby skip=1 skip_key=$SK_KEY skip_win=7d skip_resets=$SK_R7 "progress=$PRG"; hist 3.3
render; line3_is "skip for this 7d window, with a progress file" '📋 2 left · budget 9 skip'
new_session; state phase=standby skip=1 skip_key=$SK_KEY skip_win=5h skip_resets=$((SK_R5 - 18000))
render
[ "$(printf '%s\n' "$TXT" | wc -l)" = 2 ] && ok "skip for an older window: nothing" || bad "skip for an older window: nothing" "$TXT"
new_session; state phase=standby skip=1 skip_key=other@x-personal skip_win=5h skip_resets=$SK_R5 "progress=$PRG"; hist 3.3
render; line3_is "skip for another account: not shown" '📋 2 left · budget 9'
rm -f "$HWAP_HINT_DIR/usage-$SK_KEY"

# 3. A progress file that is not readable counts as none.
new_session; state phase=armed "progress=$T/group/.problem-router/progress/missing.tsv"
render
line3_is "unreadable progress file: phase only" '[armed]'
[ "$(grep -c '^current$\|^accounts$' <<<"$CALLS")" = 0 ] && ok "unreadable progress file: no helper call" || bad "unreadable progress file: helper calls" "$CALLS"

# 4. 2 units left, budget 4 -> no warning colour (above SMART_COMPACT_WARN_UNITS); phase standby is not shown.
new_session; state phase=standby "progress=$PRG"; hist 7.0
BACKEND_ENV="TMUX=$T/sock,1,0 TMUX_PANE=%1" render; BACKEND_ENV=''
line3_is "budget 4: text" '📋 2 left · budget 4'
has "$RAW" "$WARN_SGR" && bad "budget 4: no warning colour" "SGR present" || ok "budget 4: no warning colour"
[ "$(grep -c '^current$' <<<"$CALLS")" = 1 ] && [ "$(grep -c '^accounts$' <<<"$CALLS")" = 1 ] && ok "progress file: one current and one accounts call" || bad "helper calls" "$CALLS"

# 5. Budget 5, just above the warning line, and budget 9: not the warning colour.
new_session; state phase=standby "progress=$PRG"; hist 5.5
render
line3_is "budget 5: text" '📋 2 left · budget 5'
has "$RAW" "$WARN_SGR" && bad "budget 5: no warning colour" "SGR present" || ok "budget 5: no warning colour"
new_session; state phase=standby "progress=$PRG"; hist 3.3
render
line3_is "budget 9: text" '📋 2 left · budget 9'
has "$RAW" "$WARN_SGR" && bad "budget 9: no warning colour" "SGR present" || ok "budget 9: no warning colour"

# 5b. Warned at a budget of SMART_COMPACT_WARN_UNITS or less, whatever the units left. (67 % of the 95 are used,
# so 28/(n + 0.5) % a unit makes a budget of <n>.)
WORK="$T/group/.problem-router/progress/work.tsv"
warned() {  # <left> <budget> <yes|no>
  local rows=('#5.1=done') i sgr=no note=no
  for ((i = 2; i <= $1 + 1; i++)); do rows+=("#5.$i=todo"); done
  prog "$WORK" "${rows[@]}"
  new_session; state phase=standby "progress=$WORK"; hist "$(awk -v n="$2" 'BEGIN { printf "%.3f", 28 / (n + 0.5) }')"
  CURRENT='usage k1 67 0 20 0 95 98 120 3' render; CURRENT=''
  ! has "$RAW" "$WARN_SGR" || sgr=yes
  ! has "$LINE3" ' · no auto-compact: no tmux' || note=yes
  [ "${LINE3%% · no auto*}|$sgr$note" = "📋 $1 left · budget $2|$3$3" ] && ok "$1 left, budget $2: warned $3" || bad "$1 left, budget $2: warned $3" "$LINE3|$sgr$note"
}
warned 6 6 no
warned 6 7 no
warned 12 9 no
warned 0 4 no
warned 0 5 no
warned 0 1 yes
warned 0 2 yes
warned 0 3 no
warned 8 2 yes
warned 8 3 no

# 6. The units left.
left() {
  local name="$1" want="$2"; shift 2
  prog "$T/group/.problem-router/progress/left.tsv" "$@"
  new_session; state phase=standby "progress=$T/group/.problem-router/progress/left.tsv"; hist 5.5
  BACKEND_ENV="TMUX=$T/sock,1,0 TMUX_PANE=%1" render; BACKEND_ENV=''
  line3_is "$name" "📋 $want left · budget 5"
}
left "no unit listed: ? left" '?' 'decision=done'
left "all done: 0 left" 0 '#1.1=todo' '#1.2=todo' '#1.1=done' '#1.2=done'
left "all dropped: 0 left" 0 '#1.1=todo' '#1.1=dropped'
left "sent back: left again" 2 '#1.1=todo' '#1.2=todo' '#1.1=done' '#1.1=todo: review sent it back'
new_session; state phase=standby "progress=$PRG"; hist 5.5; render; FIRST="$LINE3"
new_session; state phase=standby "progress=$T/group/.problem-router/progress/third.tsv"; hist 5.5
prog "$T/group/.problem-router/progress/third.tsv" '#2.1=todo' '#2.2=todo' '#2.3=todo'; render
[ "$FIRST|$LINE3" = '📋 2 left · budget 5|📋 3 left · budget 5' ] && ok "two sessions: each its own units" || bad "two sessions: each its own units" "$FIRST|$LINE3"

# 7. Empty history: budget unknown, no warning colour.
new_session; state phase=standby "progress=$PRG"
render
line3_is "no history: budget ?" '📋 2 left · budget ?'
has "$RAW" "$WARN_SGR" && bad "budget ?: no warning colour" "SGR present" || ok "budget ?: no warning colour"

# 8. Phase, skip, suppressed.
new_session; state phase=armed "progress=$PRG"; hist 3.3
render; line3_is "armed phase" '📋 2 left · budget 9 [armed]'
new_session; state phase=armed skip=1 "progress=$PRG"; hist 3.3
render; line3_is "skip" '📋 2 left · budget 9 [armed] skip'
new_session; state phase=standby suppress=1 "progress=$PRG"; hist 3.3
render; line3_is "suppressed" '📋 2 left · budget 9 suppressed'

# 8b. paused, and the pause flag that has not been used yet (/smart-compact-pause before the flow pauses)
new_session; state phase=paused kind=planned "phase_at=$((NOW-86400))" pause=1
render; line3_is "paused: label, never expires, no pause flag" '[paused]'
new_session; state phase=paused kind=planned pause=1 "progress=$PRG"; hist 3.3
render; line3_is "paused with a progress file" '📋 2 left · budget 9 [paused]'
new_session; state phase=armed pause=1 skip=1 "progress=$PRG"; hist 3.3
render; line3_is "pause flag while armed" '📋 2 left · budget 9 [armed] pause skip'
new_session; state phase=standby pause=1 "progress=$PRG"; hist 3.3
render; line3_is "pause flag in standby" '📋 2 left · budget 9 pause'
new_session; state phase=standby pause=1
render; line3_is "pause flag in standby, no progress file" 'pause'
new_session; state phase=compacting kind=forced "phase_at=$((NOW-5))" pause=1
render; line3_is "pause flag during a forced compact" '[compacting] pause'
new_session; state phase=stopped kind=planned "phase_at=$((NOW-81))" "progress=$PRG"; hist 3.3
render; line3_is "stopped expires after 80 s" '📋 2 left · budget 9'

# 9. An expired to-compact shows no phase, and the state file is not touched.
new_session; state phase=to-compact "phase_at=$((NOW-1000))" "progress=$PRG"; hist 3.3
BEFORE="$(cat "$SDIR/smart-compact-state")"; BEFORE_M="$(stat -c %Y.%y "$SDIR/smart-compact-state")"
render
line3_is "expired to-compact: no phase" '📋 2 left · budget 9'
[ "$(cat "$SDIR/smart-compact-state")" = "$BEFORE" ] && [ "$(stat -c %Y.%y "$SDIR/smart-compact-state")" = "$BEFORE_M" ] \
  && ok "expired to-compact: state file unchanged" || bad "state file unchanged" "changed"
new_session; state phase=to-compact "phase_at=$((NOW-5))" "progress=$PRG"; hist 3.3
render; line3_is "fresh to-compact is shown" '📋 2 left · budget 9 [to-compact]'

# 9b. The third line shows the forced flow's phase too, except waiting (the Paused line explains that one).
for ph in queued stopping compacting; do
  new_session; state phase=$ph kind=forced "phase_at=$((NOW-5))" "progress=$PRG"; hist 3.3
  render; line3_is "forced $ph shown" "📋 2 left · budget 9 [$ph]"
done
new_session; state phase=queued kind=planned "phase_at=$((NOW-5))" "progress=$PRG"; hist 3.3
render; line3_is "planned queued is shown" '📋 2 left · budget 9 [queued]'
for k in planned forced; do
  new_session; state phase=waiting kind=$k "phase_at=$((NOW-5))" "pc_pid=$$" "progress=$PRG"; hist 3.3
  render; line3_is "waiting has no label ($k)" '📋 2 left · budget 9'
done
new_session; state phase=compacting kind=forced "phase_at=$((NOW-1000))" "progress=$PRG"; hist 3.3
render; line3_is "forced compacting expired" '📋 2 left · budget 9'
new_session; state phase=compacting kind=forced "phase_at=$((NOW-800))" "progress=$PRG"; hist 3.3
render; line3_is "forced compacting past the planned TTL but not its own" '📋 2 left · budget 9 [compacting]'
new_session; state phase=stopping kind=forced "phase_at=$((NOW-130))" "progress=$PRG"; hist 3.3
render; line3_is "forced stopping expired" '📋 2 left · budget 9'
new_session; state phase=compacting kind=planned "phase_at=$((NOW-1000))" "progress=$PRG"; hist 3.3
render; line3_is "planned compacting past the TTL: standby" '📋 2 left · budget 9'
new_session; state phase=armed kind=forced "progress=$PRG"; hist 3.3
render; line3_is "forced-kind with a planned phase" '📋 2 left · budget 9 [armed]'
new_session; state phase=to-compact kind=forced "phase_at=$((NOW-1000))" "progress=$PRG"; hist 3.3
render; line3_is "forced-kind with an expired planned phase" '📋 2 left · budget 9'

# 9c. B3: files an older version left behind are not read.
new_session; printf '%s\n' phase=armed "progress=$PRG" > "$SDIR/ideal-compact-state"; hist 3.3
render
[ "$(printf '%s\n' "$TXT" | wc -l)" = 2 ] && ok "old ideal-compact-state: no budget line" || bad "old ideal-compact-state" "$TXT"
new_session; state phase=armed "progress=$PRG"
mkdir -p "$PROJ"; printf '%s\t%s\t1\tk1\t0\t0\t0\t0\t0\t%s\t-\t-\t-\t-\t-\t-\t-\n' "$NOW" "$PRG" 3.3 > "$PROJ/ideal-compact-history"
render; line3_is "old ideal-compact-history: budget unknown" '📋 2 left · budget ? [armed]'
rm -f "$PROJ/ideal-compact-history"

# 10. No backend: the text appears with budget <= 2 only (with the warning colour).
new_session; state phase=armed "progress=$PRG"; hist 13.0
render; line3_is "budget 2, no backend" '📋 2 left · budget 2 [armed] · no auto-compact: no tmux'
new_session; state phase=armed "progress=$PRG"; hist 9.5
render; line3_lacks "budget 3, no backend: no such text" 'no auto-compact'
new_session; state phase=armed "progress=$PRG"; hist 7.0
render; line3_lacks "budget 4, no backend: no such text" 'no auto-compact'
new_session; state phase=armed "progress=$PRG"; hist 5.5
render; line3_lacks "budget 5, no backend: no such text" 'no auto-compact'
new_session; state phase=armed "progress=$PRG"; hist 3.3
render; line3_lacks "budget 9, no backend: no such text" 'no auto-compact'
new_session; state phase=armed "progress=$PRG"; hist 13.0
BACKEND_ENV="TMUX=$T/sock,1,0 TMUX_PANE=%1" render; BACKEND_ENV=''
line3_is "budget 2, tmux: no such text" '📋 2 left · budget 2 [armed]'
new_session; state phase=armed "progress=$PRG"
render; line3_lacks "budget ?, no backend: no such text" 'no auto-compact'

# 11. Input box check failed.
new_session; state phase=armed inputbox_fail=1 "progress=$PRG"; hist 3.3
render; line3_is "inputbox_fail" '📋 2 left · budget 9 [armed] · input box check failed'
# all three flags with a progress file: skip and suppressed after the label, the input box check last
new_session; state phase=armed skip=1 suppress=1 inputbox_fail=1 "progress=$PRG"; hist 3.3
render; line3_is "all flags, progress file" '📋 2 left · budget 9 [armed] skip suppressed · input box check failed'

# 11b. (#143) A process waits for an input box it can read (box_wait_pid alive): a flag after the others,
# gone once that process is
BW="box_wait_pid=$BARE_PID" BWS="box_wait_start=$(awk '{ print $22 }' "/proc/$BARE_PID/stat")"
new_session; state phase=queued kind=forced "phase_at=$((NOW-5))" "$BW" "$BWS"
render; line3_is "box wait: forced queued" '[queued] · waiting for a readable input box'
new_session; state phase=continuing "phase_at=$((NOW-5))" "$BW" "$BWS"
render; line3_is "box wait: planned continuing" '[continuing] · waiting for a readable input box'
# (a wait longer than the phase's 120 s: the phase does not time out while that process runs)
for ph in to-compact continuing; do
  new_session; state phase=$ph "phase_at=$((NOW-500))" "$BW" "$BWS"
  render; line3_is "box wait: planned $ph past its 120 s" "[$ph] · waiting for a readable input box"
done
new_session; state phase=to-compact "phase_at=$((NOW-500))" "box_wait_pid=$BARE_PID" "box_wait_start=1"
render; line3_is "box wait: planned to-compact past its 120 s, pid reused: timed out" ''
# (the follower that sends 繼續 after a forced compact waits in standby)
new_session; state phase=standby "$BW" "$BWS"
render; line3_is "box wait: standby (繼續 follower)" 'waiting for a readable input box'
new_session; state phase=continuing "phase_at=$((NOW-5))" "box_wait_pid=$BARE_PID" "box_wait_start=1"
render; line3_is "box wait: a pid reused by another process shows nothing" '[continuing]'
new_session; state phase=armed inputbox_fail=1 "$BW" "$BWS" "progress=$PRG"; hist 3.3
render; line3_is "box wait with a failed check, progress file" '📋 2 left · budget 9 [armed] · waiting for a readable input box · input box check failed'

# 12. A garbage state file renders and exits 0.
new_session; printf '\377\000garbage\nphase=bogus\nprogress\n=\n' > "$SDIR/smart-compact-state"
RAW="$(printf '{"session_id":"%s","transcript_path":"%s/%s.jsonl","model":{"display_name":"M"}}' "$SID" "$ISO/projects/-sl-proj" "$SID" |
  env STATUSLINE_COLS=200 CLAUDE_CONFIG_DIR="$T/cfg" SC_CLAUDE_PID="$BARE_PID" STUB_LOG="$T/log" STUB_DECISION=ok STUB_USAGE=none \
      STUB_CURRENT="usage k1 67 0 20 0 97 99 120 3" STUB_ACCOUNTS="" "$BASH_BIN" "$T/deploy/statusline.sh" 2>/dev/null)"; rc=$?
[ "$rc" = 0 ] && has "$RAW" 'M' && ok "garbage state: renders, exit 0" || bad "garbage state" "rc=$rc"
[ "$(printf '%s\n' "$RAW" | wc -l)" = 2 ] && ok "garbage state: no budget line" || bad "garbage state lines" "$RAW"

# 13. Without the library the output is today's, even with a progress file in the state.
new_session; state phase=armed "progress=$PRG"; hist 5.5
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
# The global hold file is still read from the SC_TMP_BASE seam, with the session's file next to it.
new_session; echo $((NOW+640)) > "$SDIR/checkpoint-hold-until"; echo $((NOW+3700)) > "$SC_TMP_BASE/hwap-hold-until"
render
has "$TXT" 'Paused, resuming in 1h' && ok "global hold file via SC_TMP_BASE is read" || bad "global hold file" "$TXT"
rm -f "$SC_TMP_BASE/hwap-hold-until"

# 15. The round board (C7): the waiting gate's list file says what the round waits for.
# The tests write the board and the list file themselves (no gate runs). The list file is
# <SC_TMP_BASE>/smart-compact-round-list.<sid>: `<epoch> <board id>`, then one
# `<sid>\t<project>\t<name>\t<status>\t<waitingFor>` per session ("-" for an empty field).
RBOARD="$SC_TMP_BASE/smart-compact-round"
# rboard [failed]: a board with id g1 (and a failed line when given)
rboard() { mkdir -p "$SC_TMP_BASE"; { printf 'started 1000\ngen g1\n'; [ -z "${1:-}" ] || printf 'failed %s\n' "$1"; } > "$RBOARD"; }
# rlist <age> <id> <detail line>...: this session's list file, written <age> seconds ago
rlist() { local age="$1" id="$2"; shift 2
  { printf '%s %s\n' "$(( $(date +%s) - age ))" "$id"; [ "$#" -eq 0 ] || printf '%s\n' "$@"; } > "$SC_TMP_BASE/smart-compact-round-list.$SID"; }
TB=$'\t'
D_ALPHA="s-a${TB}alpha${TB}-${TB}busy${TB}-"
D_BETA="s-b${TB}beta${TB}work${TB}waiting${TB}permission prompt"
rreset() { rm -f "$SC_TMP_BASE"/smart-compact-round "$SC_TMP_BASE"/smart-compact-round-list.*; }
# the phase=waiting states: planned with a progress file, and forced without one
wstate() { state phase=waiting kind=planned "phase_at=$((NOW-5))" "pc_pid=$$" "progress=$PRG"; hist 3.3; }
fstate() { state phase=waiting kind=forced "phase_at=$((NOW-5))" "pc_pid=$$" held=1; }
line2_of() { printf '%s' "$TXT" | sed -n 2p; }
PL='⏸  Paused: waiting for 2 sessions to compact: alpha, beta (work): permission prompt'
# line2_has <name> <text>
line2_has() { has "$(line2_of)" "$2" && ok "$1" || bad "$1" "line2 '$(line2_of)'"; }
line2_lacks() { has "$(line2_of)" "$2" && bad "$1" "line2 '$(line2_of)' has '$2'" || ok "$1"; }

rreset
new_session; wstate; rboard; rlist 5 g1 "$D_ALPHA" "$D_BETA"; render
line2_has "round-waiting-label" "$PL"
line3_is "round-waiting-label: no list on line 3" '📋 2 left · budget 9'
new_session; wstate; rboard; rlist 5 g1 "$D_ALPHA"; render
line2_has "round-waiting-one" '⏸  Paused: waiting for 1 session to compact: alpha'
line3_is "round-waiting-one: no list on line 3" '📋 2 left · budget 9'
new_session; fstate; rboard; rlist 5 g1 "$D_ALPHA"; render
line2_has "round-waiting-no-file" '⏸  Paused: waiting for 1 session to compact: alpha'
[ "$(printf '%s\n' "$TXT" | wc -l)" = 2 ] && ok "round-waiting-no-file: no third line" || bad "round-waiting-no-file: no third line" "$TXT"
new_session; state phase=waiting kind=forced "phase_at=$((NOW-5))" "pc_pid=$$" held=1 suppress=1; rboard; rlist 5 g1 "$D_ALPHA"; render
line2_has "round-waiting-no-file-flags" '⏸  Paused: waiting for 1 session to compact: alpha'
line3_is "round-waiting-no-file-flags: only the flags on line 3" 'suppressed'
new_session; fstate; rboard; rlist 5 g1 "$D_ALPHA" "$D_BETA" \
  "s-c${TB}gamma${TB}-${TB}compacting${TB}-" "s-d${TB}delta${TB}-${TB}busy${TB}-" "s-e${TB}eps${TB}-${TB}busy${TB}-"; render
line2_has "round-waiting-many" '⏸  Paused: waiting for 5 sessions to compact: alpha, beta (work): permission prompt, gamma, +2 more'
new_session; fstate; rboard; rlist 5 g1 "$D_ALPHA" "$D_BETA" "s-c${TB}gamma${TB}-${TB}compacting${TB}-"; render
line2_has "round-waiting-three" '⏸  Paused: waiting for 3 sessions to compact: alpha, beta (work): permission prompt, gamma'
new_session; fstate; rboard; rlist 5 g1 "abcdefghijkl${TB}-${TB}-${TB}compacting${TB}-"; render
line2_has "round-waiting-dead" '⏸  Paused: waiting for 1 session to compact: abcdefgh'
# a waiting status without a reason has no ": " after it
new_session; fstate; rboard; rlist 5 g1 "s-b${TB}beta${TB}-${TB}waiting${TB}-"; render
line2_has "round-waiting-no-reason" '⏸  Paused: waiting for 1 session to compact: beta'
# the last line keeps its own phase label under the round's text (and under the red line, the board having failed accounts)
new_session; state phase=armed "progress=$PRG"; hist 3.3; rboard 2; rlist 5 g1 "$D_ALPHA" "$D_BETA"; render
[ "$(printf '%s' "$TXT" | sed -n 4p)" = '📋 2 left · budget 9 [armed]' ] && ok "round-label-only-when-waiting" || bad "round-label-only-when-waiting" "$TXT"
new_session; state phase=standby "progress=$PRG"; hist 3.3; rboard 2; rlist 5 g1 "$D_ALPHA"; render
[ "$(printf '%s' "$TXT" | sed -n 4p)" = '📋 2 left · budget 9' ] && ok "round-label-standby-file" || bad "round-label-standby-file" "$TXT"
# only a waiting status has a reason after it
new_session; fstate; rboard; rlist 5 g1 "s-b${TB}beta${TB}-${TB}busy${TB}leftover"; render
line2_has "round-waiting-reason-only-when-waiting" '⏸  Paused: waiting for 1 session to compact: beta'

new_session; fstate; rboard; rlist 40 g1 "$D_ALPHA"; render
line3_is "round-list-stale" ''
line2_lacks "round-list-stale: no list on line 2" 'Paused: waiting for'
new_session; fstate; rboard; rlist 33 g1 "$D_ALPHA"; render
line2_has "round-list-fresh-edge" '⏸  Paused: waiting for 1 session to compact: alpha'
new_session; fstate; rboard; rlist 5 g0 "$D_ALPHA"; render
line3_is "round-list-other-round" ''
line2_lacks "round-list-other-round: no list on line 2" 'Paused: waiting for'
new_session; fstate; rboard; render
line3_is "round-no-list" ''
line2_lacks "round-no-list: no list on line 2" 'Paused: waiting for'
# the poll interval sets the window: 2 x poll + 5
new_session; fstate; rboard; rlist 40 g1 "$D_ALPHA"
SMART_COMPACT_ROUND_POLL_SEC=30 render
line2_has "round-list-window-follows-poll" '⏸  Paused: waiting for 1 session to compact: alpha'

# a planned waiting whose PostCompact is gone (SIGKILL runs no trap) shows as standby: no waiting label, even with
# the dead gate's list file still fresh. The statusline writes neither the state nor the board.
pstart() { local s; s="$(cat "/proc/$1/stat" 2>/dev/null)" || return 0; s="${s##*) }"; set -- $s; echo "${20}"; }
pcstate() { state phase=waiting kind=planned "phase_at=$((NOW-5))" "$@" "progress=$PRG"; hist 3.3; }
new_session; pcstate "pc_pid=$BARE_PID" "pc_start=$(pstart "$BARE_PID")"; rboard; rlist 5 g1 "$D_ALPHA"; render
has "$(line2_of)" 'Paused: waiting for 1 session to compact: alpha' && ok "ttl-waiting-alive" || bad "ttl-waiting-alive" "line2 '$(line2_of)'"
sleep 0 & PC_DEAD=$!; wait "$PC_DEAD"
new_session; pcstate "pc_pid=$PC_DEAD" "pc_start=1"; rboard; printf 'session %s compacted 1000\n' "$SID" >> "$RBOARD"; rlist 5 g1 "$D_ALPHA"
BEFORE="$(cat "$SDIR/smart-compact-state")|$(cat "$RBOARD")"
render
line3_is "ttl-waiting-gone" '📋 2 left · budget 9'
has "$(line2_of)" 'Paused' && bad "ttl-waiting-gone-line2" "line2 '$(line2_of)' has a Paused text" || ok "ttl-waiting-gone-line2"
[ "$(cat "$SDIR/smart-compact-state")|$(cat "$RBOARD")" = "$BEFORE" ] && ok "ttl-waiting-gone-readonly" || bad "ttl-waiting-gone-readonly" "the state or the board changed"
new_session; pcstate "pc_pid=0"; rboard; rlist 5 g1 "$D_ALPHA"; render
line3_is "ttl-waiting-no-pid" '📋 2 left · budget 9'
line2_lacks "ttl-waiting-no-pid: no list on line 2" 'Paused: waiting for'
# a pid that is another process now (its start time is not the PostCompact's) counts as gone
new_session; pcstate "pc_pid=$BARE_PID" "pc_start=1"; rboard; rlist 5 g1 "$D_ALPHA"; render
line3_is "ttl-waiting-pid-reused" '📋 2 left · budget 9'
line2_lacks "ttl-waiting-pid-reused: no list on line 2" 'Paused: waiting for'
# a PostCompact that exited but was never reaped (a zombie) is gone
bash -c 'sleep 0 & echo $! > "$1"; exec sleep 300' _ "$T/zombie" & ZP=$!
for ((i = 0; i < 50; i++)); do z="$(cat "$T/zombie" 2>/dev/null)"; [ -n "$z" ] && [ "$(sed 's/.*) //; s/ .*//' "/proc/$z/stat" 2>/dev/null)" = Z ] && break; sleep 0.1; done
new_session; pcstate "pc_pid=$z" "pc_start=$(pstart "$z")"; rboard; rlist 5 g1 "$D_ALPHA"; render
line3_is "ttl-waiting-zombie" '📋 2 left · budget 9'
line2_lacks "ttl-waiting-zombie: no list on line 2" 'Paused: waiting for'
kill "$ZP" 2>/dev/null
# the forced flow's waiting whose PostCompact is gone: the same, no round text on either line
new_session; state phase=waiting kind=forced "phase_at=$((NOW-5))" "pc_pid=$PC_DEAD" held=1; rboard; rlist 5 g1 "$D_ALPHA"; render
line3_is "ttl-forced-waiting-gone" ''
has "$(line2_of)" 'Paused' && bad "ttl-forced-waiting-gone-line2" "line2 '$(line2_of)' has a Paused text" || ok "ttl-forced-waiting-gone-line2"
# a session that is not waiting itself still shows its gate's pause (the list file is its gate's)
new_session; state phase=standby "progress=$PRG"; hist 3.3; rboard; rlist 5 g1 "$D_ALPHA"; render
has "$(line2_of)" 'Paused: waiting for 1 session to compact: alpha' && ok "ttl-standby-line2-paused" || bad "ttl-standby-line2-paused" "line2 '$(line2_of)'"

# a session that is not waiting itself: the Paused line on line 2
new_session; state phase=standby; rboard; rlist 5 g1 "$D_ALPHA" "$D_BETA"; render
LINE2="$(line2_of)"
has "$LINE2" '⏸  Paused: waiting for 2 sessions to compact: alpha, beta (work): permission prompt' && ! has "$LINE2" 'resuming in' \
  && ok "round-paused" || bad "round-paused" "line2 '$LINE2'"
[ "$(printf '%s\n' "$TXT" | wc -l)" = 2 ] && ok "round-paused: no third line" || bad "round-paused: no third line" "$TXT"
# no state at all counts as standby
new_session; rboard; rlist 5 g1 "$D_ALPHA"; render
LINE2="$(line2_of)"
has "$LINE2" '⏸  Paused: waiting for 1 session to compact: alpha' && ok "round-paused-no-state" || bad "round-paused-no-state" "line2 '$LINE2'"
# the round's text replaces "resuming in" while the gate waits for the round
new_session; state phase=standby; rboard; rlist 5 g1 "$D_ALPHA"; echo $((NOW+640)) > "$SC_TMP_BASE/hwap-hold-until"; render
LINE2="$(line2_of)"; rm -f "$SC_TMP_BASE/hwap-hold-until"
has "$LINE2" 'Paused: waiting for 1 session' && ! has "$LINE2" 'resuming in' && ok "round-paused-replaces-resuming" || bad "round-paused-replaces-resuming" "line2 '$LINE2'"
# the same for a session that waits itself; once the list is empty the hold file's time is back
new_session; fstate; rboard; rlist 5 g1 "$D_ALPHA"; echo $((NOW+640)) > "$SC_TMP_BASE/hwap-hold-until"; render
LINE2="$(line2_of)"
has "$LINE2" 'Paused: waiting for 1 session' && ! has "$LINE2" 'resuming in' && ok "round-waiting-list-over-resuming" || bad "round-waiting-list-over-resuming" "line2 '$LINE2'"
rlist 5 g1; render
LINE2="$(line2_of)"; rm -f "$SC_TMP_BASE/hwap-hold-until"
has "$LINE2" 'Paused, resuming in' && ! has "$LINE2" 'Paused: waiting' && ok "round-waiting-empty-list-resuming" || bad "round-waiting-empty-list-resuming" "line2 '$LINE2'"
# stale list or another round, standby: no Paused text
new_session; state phase=standby; rboard; rlist 40 g1 "$D_ALPHA"; render
has "$TXT" 'Paused' && bad "round-paused-stale" "$TXT" || ok "round-paused-stale"
new_session; state phase=standby; rboard; rlist 5 g0 "$D_ALPHA"; render
has "$TXT" 'Paused' && bad "round-paused-other-round" "$TXT" || ok "round-paused-other-round"
# any phase but waiting gets the Paused text, the planned flow's armed phase included
new_session; state phase=armed; rboard; rlist 5 g1 "$D_ALPHA"; render
LINE2="$(line2_of)"
has "$LINE2" 'Paused: waiting' && ok "round-paused-armed-too" || bad "round-paused-armed-too" "line2 '$LINE2'"

# the failed accounts: a red line of their own between the first and the second line
line_of() { printf '%s' "$TXT" | sed -n "$1p"; }
lines() { printf '%s\n' "$TXT" | wc -l; }
# line_is <name> <line number> <text>
line_is() { [ "$(line_of "$2")" = "$3" ] && ok "$1" || bad "$1" "line$2 '$(line_of "$2")' want '$3'"; }
# third_has <name> <text>: the Paused text is on line 3, below the red line
third_has() { has "$(line_of 3)" "$2" && ok "$1" || bad "$1" "line3 '$(line_of 3)' lacks '$2'"; }
OLD_TEXT='switch failed'
new_session; wstate; rboard 2; rlist 5 g1 "$D_ALPHA" "$D_BETA"; render
line_is "failed-one" 2 "Couldn't switch to sw-b@example.com"
third_has "failed-one: the Paused text moves to line 3" "$PL "
line_is "failed-one: the budget line moves to line 4" 4 '📋 2 left · budget 9'
[ "$(lines)" = 4 ] && ! has "$TXT" "$OLD_TEXT" && ok "failed-one: four lines, no old text" || bad "failed-one: four lines, no old text" "$TXT"
has "$RAW" $'\033[1;38;2;224;104;104m'"Couldn't switch to" && ok "failed-one: red" || bad "failed-one: red" "$(printf '%s' "$RAW" | od -c | head -20)"
new_session; wstate; rboard 2,3; rlist 5 g1 "$D_ALPHA"; render
line_is "failed-many" 2 "Couldn't switch to sw-b@example.com, sw-c@example.com"
# an account cswap's list has no email for is named by its number
new_session; wstate; rboard 4; rlist 5 g1 "$D_ALPHA"; render
line_is "failed-unmapped" 2 "Couldn't switch to account 4"
new_session; wstate; rboard 2,4; rlist 5 g1 "$D_ALPHA"; render
line_is "failed-partly-mapped" 2 "Couldn't switch to sw-b@example.com, account 4"
new_session; wstate; rboard 2,3; rlist 5 g1 "$D_ALPHA"; EMAILS='error:cswap_timeout' render
line_is "failed-helper-error" 2 "Couldn't switch to account 2, account 3"
new_session; wstate; rboard 2; rlist 5 g1 "$D_ALPHA"; EMAILS="$(printf '2 sw\033]0;x\a@example.com\r')" render
line_is "failed-control-chars" 2 "Couldn't switch to sw]0;x@example.com"
# a session that is not waiting itself, paused by its gate
new_session; state phase=standby; rboard 2; rlist 5 g1 "$D_ALPHA"; render
line_is "failed-paused" 2 "Couldn't switch to sw-b@example.com"
third_has "failed-paused: Paused below it" '⏸  Paused: waiting for 1 session to compact: alpha'
[ "$(lines)" = 3 ] && ok "failed-paused: three lines" || bad "failed-paused: three lines" "$TXT"
# waiting for an account: with and without a progress file, and with a stale list
new_session; fstate; rboard 2; render
line_is "failed-account-wait" 2 "Couldn't switch to sw-b@example.com"
[ "$(lines)" = 3 ] && ! has "$TXT" "$OLD_TEXT" && ok "failed-account-wait: no label line" || bad "failed-account-wait: no label line" "$TXT"
new_session; wstate; rboard 2; render
line_is "failed-account-wait-file" 2 "Couldn't switch to sw-b@example.com"
line_is "failed-account-wait-file: no label" 4 '📋 2 left · budget 9'
new_session; fstate; rboard 2; rlist 40 g1 "$D_ALPHA"; render
line_is "failed-stale-list" 2 "Couldn't switch to sw-b@example.com"
# not waiting for the round or an account: nothing, and no extra cswap call
new_session; state phase=standby; rboard 2; render
! has "$TXT" "Couldn't" && [ "$(lines)" = 2 ] && ok "failed-working: nothing" || bad "failed-working: nothing" "$TXT"
[ "$(grep -c '^emails$' <<<"$CALLS")" = 0 ] && ok "failed-working: no emails call" || bad "failed-working: emails call" "$CALLS"
new_session; state phase=armed "progress=$PRG"; hist 3.3; rboard 2; render
! has "$TXT" "Couldn't" && ok "failed-armed: nothing" || bad "failed-armed: nothing" "$TXT"
new_session; wstate; rboard; rlist 5 g1 "$D_ALPHA"; render
! has "$TXT" "Couldn't" && [ "$(grep -c '^emails$' <<<"$CALLS")" = 0 ] && ok "failed-none: no line, no emails call" || bad "failed-none" "$TXT / $CALLS"
# longer than the terminal: cut with … like Claude Code cuts every status line, 4 columns short of the width
new_session; wstate; rboard 1,2,3; rlist 5 g1 "$D_ALPHA"; COLS=44 render
line_is "failed-truncated" 2 "Couldn't switch to sw-a@example.com, sw…"
new_session; wstate; rboard 2; rlist 5 g1 "$D_ALPHA"; COLS=39 render
line_is "failed-just-fits" 2 "Couldn't switch to sw-b@example.com"

# without STATUSLINE_COLS (a test seam) the width is the COLUMNS Claude Code sets, tput or not
new_session; wstate; rboard 1,2,3; rlist 5 g1 "$D_ALPHA"; COLS='' COLUMNS_ENV=44 render
line_is "failed-columns-env" 2 "Couldn't switch to sw-a@example.com, sw…"
new_session; wstate; rboard 1,2,3; rlist 5 g1 "$D_ALPHA"; COLS='' COLUMNS_ENV=200 render
line_is "failed-columns-env-wide" 2 "Couldn't switch to sw-a@example.com, sw-b@example.com, sw-c@example.com"
# one email in two organizations: the number tells the accounts apart
DUP=$'1 sw-a@example.com\n2 sw-a@example.com\n3 sw-c@example.com'
new_session; wstate; rboard 1,2,3; rlist 5 g1 "$D_ALPHA"; EMAILS="$DUP" render
line_is "failed-duplicate-email" 2 "Couldn't switch to sw-a@example.com (account 1), sw-a@example.com (account 2), sw-c@example.com"
new_session; wstate; rboard 2; rlist 5 g1 "$D_ALPHA"; EMAILS="$DUP" render
line_is "failed-duplicate-email-one-failed" 2 "Couldn't switch to sw-a@example.com (account 2)"
# the emails come with the render's one --with-usage call, asked for only when the red line shows
new_session; wstate; rboard 2; rlist 5 g1 "$D_ALPHA"; render
[ "$(grep -c '^emails$' <<<"$CALLS")" = 0 ] && [ "$(grep -c '^--with-usage$' <<<"$CALLS")" = 1 ] && [ "$(grep -c '^with-emails$' <<<"$CALLS")" = 1 ] \
  && ok "failed-emails-in-usage-call" || bad "failed-emails-in-usage-call" "$CALLS"
new_session; wstate; rboard; rlist 5 g1 "$D_ALPHA"; render
[ "$(grep -c '^with-emails$' <<<"$CALLS")" = 0 ] && ok "failed-none: no emails asked" || bad "failed-none: emails asked" "$CALLS"
# with the real helper and the fake cswap: one `cswap list` for a render with the red line, and the
# usage line is still read right with the email lines after it
mkdir -p "$T/real"
cp "$FILES/statusline.sh" "$FILES/common-helpers.sh" "$FILES/hwap-helper.sh" "$T/real/"
chmod +x "$T/real/statusline.sh" "$T/real/hwap-helper.sh"
printf '{"accounts":[{"number":1,"email":"ic-test@example.invalid","active":true,"usageStatus":"ok","usage":{"fiveHour":{"pct":31},"sevenDay":{"pct":52}},"usageAgeSeconds":3},{"number":2,"email":"sw-b@example.com","active":false}]}' > "$T/cswap.json"
new_session; fstate; rboard 2; rlist 5 g1 "$D_ALPHA"; : > "$T/cswap.log"
STUB_JSON="$T/cswap.json" FAKE_LOG="$T/cswap.log" render real
line_is "failed-real-helper" 2 "Couldn't switch to sw-b@example.com"
has "$(line_of 3)" '31%/52%' && ok "failed-real-helper: usage still read" || bad "failed-real-helper: usage" "$TXT"
[ "$(grep -c '^cswap list' "$T/cswap.log")" = 1 ] && ok "failed-real-helper: one cswap list" || bad "failed-real-helper: cswap calls" "$(cat "$T/cswap.log")"

# no board: the list file alone changes nothing
rreset; new_session; fstate; rlist 5 g1 "$D_ALPHA"; render; WITH="$SAME"
rm -f "$SC_TMP_BASE"/smart-compact-round-list.*; render
[ "$SAME" = "$WITH" ] && ok "round-no-board" || bad "round-no-board" "with list: $WITH / without: $SAME"
# a list file without a board never counts, even one that names no round
rreset; new_session; fstate; printf '%s \n%s\n' "$(date +%s)" "$D_ALPHA" > "$SC_TMP_BASE/smart-compact-round-list.$SID"; render
line3_is "round-no-board-empty-id" ''
line2_lacks "round-no-board-empty-id: no list on line 2" 'Paused: waiting for'
new_session; state phase=standby; rlist 5 g1 "$D_ALPHA"; render
has "$TXT" 'Paused' && bad "round-no-board-standby" "$TXT" || ok "round-no-board-standby"

# a session id the writer would not write for is not looked up (it has no file name to look for)
new_session; rboard; SID="$SID y"; rlist 5 g1 "$D_ALPHA"; render
has "$TXT" 'Paused' && bad "round-sid-space" "$TXT" || ok "round-sid-space"
new_session; rboard; SID="$SID/y"; mkdir -p "$SC_TMP_BASE/smart-compact-round-list.${SID%%/*}"; rlist 5 g1 "$D_ALPHA"; render
has "$TXT" 'Paused' && bad "round-sid-slash" "$TXT" || ok "round-sid-slash"

# names and reasons: long, with control characters
LONG="$(printf 'n%.0s' $(seq 1 200))"
new_session; fstate; rboard; rlist 5 g1 "s-a${TB}alpha${TB}${LONG}${TB}waiting${TB}permission prompt"; render
[ "$(printf '%s\n' "$TXT" | wc -l)" = 2 ] && has "$(line2_of)" "alpha ($LONG): permission prompt " \
  && ok "round-long-name" || bad "round-long-name" "lines=$(printf '%s\n' "$TXT" | wc -l) line2 length $(line2_of | wc -c)"
new_session; fstate; rboard; rlist 5 g1 "$(printf 's-a\talpha\tbo\033[31mb\r\twaiting\tper\033]0;x\amission\r')"; render
[ "$(printf '%s\n' "$RAW" | wc -l)" = 2 ] && ! has "$RAW" $'\r' && ! has "$RAW" $'\033]' && ! has "$RAW" $'\a' \
  && has "$(line2_of)" '⏸  Paused: waiting for 1 session to compact: alpha (bo[31mb): per]0;xmission ' \
  && ok "round-control-chars" || bad "round-control-chars" "$(printf '%s' "$RAW" | od -c | tail -5)"

# (fix1 round 5) the blocked prompt was not resubmitted, the user's earlier draft above it: a yellow line of its own
# between the first and the second, cut to 4 columns short of the terminal
NR="Your message wasn't resent: your earlier unsent text is above it in the box"
new_session; state phase=standby not_resent=1; render
line_is "not-resent-line" 2 "$NR"
has "$RAW" $'\033[1;38;2;224;175;104m'"Your message" && ok "not-resent-yellow" || bad "not-resent-yellow" "$(printf '%s' "$RAW" | od -c | head -20)"
new_session; state phase=standby not_resent=1; COLS=40 render
line_is "not-resent-cut" 2 "${NR:0:35}…"
new_session; state phase=standby not_resent=0; render
has "$TXT" "wasn't resent" && bad "not-resent-off" "$TXT" || ok "not-resent-off"

exit $fail
