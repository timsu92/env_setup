#!/usr/bin/env bash
# Tests for the planned flow (hooks/smart-compact-planned.sh), run through the
# entry hooks/smart-compact.sh: SessionStart, UserPromptSubmit, PreCompact,
# PostToolUse, Stop, Notification, phase timeouts and __planned_takeover. Usage: smart-compact-planned.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
source "$TESTS_DIR/lib/progress.sh"
source "$TESTS_DIR/lib/peer-prompts.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
# (#143) a key is followed by its CR only once the box shows what was typed: the fake tmux draws it
export FAKE_ECHO_TYPED="$T/echo-typed"
# SC_CLAUDE_PID: a process the test owns with an empty environment, so __mux_backend
# never picks up the multiplexer of the shell that started the test from /proc.
env -i sleep 3600 & CLEAN_PID=$!
export SC_CLAUDE_PID=$CLEAN_PID
# The fake tmux reports this shell as the pane pid: the parent of every claude
# stand-in, so __mux_backend sees the pane as hosting claude.
export FAKE_PANE_PID=$$
# KILLS: every background process a row starts (hooks, claude stand-ins), killed on exit
KILLS=()
trap 'kill "$CLEAN_PID" "${KILLS[@]}" 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
export FAKE_LOG="$T/fake.log"

# Layout mirroring ~/.claude: <T>/common-helpers.sh, <T>/hwap-helper.sh (stub), <T>/hooks/smart-compact.sh (+ the two flows)
mkdir -p "$T/hooks" "$T/cwd"
cp "$SRC/common-helpers.sh" "$SRC"/smart-compact-*.sh "$T/"
cp "$SRC/hooks/smart-compact.sh" "$SRC/hooks/smart-compact-planned.sh" "$SRC/hooks/smart-compact-forced.sh" "$T/hooks/"
# The stub helper prints the scripted `current` / `accounts` text.
cat > "$T/hwap-helper.sh" <<'STUB'
#!/usr/bin/env bash
[ -n "${FAKE_LOG:-}" ] && printf 'helper %s\n' "$*" >> "$FAKE_LOG"
[ -n "${STUB_SIDE:-}" ] && eval "$STUB_SIDE"
# __stub_planned [--exclude <list>]: the first line of $STUB_PLANNED the real
# `planned` could give. A `switch <n>` line is skipped when <n> is on the
# exclude list or is already the active account (third column of
# $STUB_ACCOUNTS is 1); any other line is printed as is. Nothing when the file
# is empty or missing, `stay` when every line was skipped.
__stub_planned() {
  local excl="" active="" a act line verb n seen=0
  [ "${1:-}" = --exclude ] && excl="${2:-}"
  while read -r a _ act _; do [ "$act" = 1 ] && active="$a"; done < "$STUB_ACCOUNTS" 2>/dev/null
  while IFS= read -r line; do
    seen=1
    read -r verb n <<< "$line"
    if [ "$verb" = switch ] && [[ "$n" =~ ^[0-9]+$ ]]; then
      case ",$excl," in *",$n,"*) continue ;; esac
      [ "$n" = "$active" ] && continue
    fi
    printf '%s\n' "$line"; return
  done < "$STUB_PLANNED" 2>/dev/null
  [ "$seen" = 1 ] && echo stay
}
case "${1:-}" in
  current) cat "$STUB_CURRENT" 2>/dev/null ;;
  accounts) cat "$STUB_ACCOUNTS" 2>/dev/null ;;
  # the planned-switch query (it may carry --exclude <list>)
  planned) shift; __stub_planned "$@" ;;
  # the gate's call (no argument, or --exclude <list> once it has a failed
  # account): $STUB_GATE is a snippet printing its answer, nothing (= ok) when unset
  ''|--exclude) [ -n "${STUB_GATE:-}" ] && eval "$STUB_GATE" ;;
esac
exit 0
STUB
chmod +x "$T/hwap-helper.sh" "$T"/hooks/*.sh
export STUB_CURRENT="$T/current" STUB_ACCOUNTS="$T/accounts" STUB_PLANNED="$T/planned"
# apply-switch: a STUB_SIDE for the stub helper. It makes the last `cswap switch <n>`
# in $FAKE_LOG take effect (<n> becomes the active account in $STUB_ACCOUNTS), unless
# the fake cswap was told to fail that switch (STUB_SWITCH_RC[_<n>]); with
# $APPLY_IGNORE_RC set it takes effect whatever the exit code (the switch took,
# but cswap exited non-zero).
cat > "$T/apply-switch" <<'APPLY'
#!/usr/bin/env bash
n="$(sed -n 's/^cswap switch //p' "$FAKE_LOG" | tail -n1)"
[ -n "$n" ] || exit 0
rcvar="STUB_SWITCH_RC_$n"
[ -n "${APPLY_IGNORE_RC:-}" ] || [ "${!rcvar:-${STUB_SWITCH_RC:-0}}" = 0 ] || exit 0
awk -v n="$n" '{ $3 = ($1 == n) ? 1 : 0; print }' "$STUB_ACCOUNTS" > "$STUB_ACCOUNTS.new" \
  && mv "$STUB_ACCOUNTS.new" "$STUB_ACCOUNTS"
APPLY
chmod +x "$T/apply-switch"


TP="$T/projects/-tmp-proj/sess1.jsonl"   # transcript_path: translated path -tmp-proj
SDIR="$SC_TMP_BASE/-tmp-proj/sess1"
HIST="$SC_TMP_BASE/-tmp-proj/smart-compact-unit-history"   # cwd is not in git: translated path
NOW=$(date +%s)

# set_state key=value...: a fresh state file: neutral defaults (phase_at is now, so no
# phase is overdue), then these keys (a later line wins when the file is read).
# "Now" is taken when the state is written, not from NOW at the start of the file: the file
# runs for about two minutes, and the 120 s limit of to-compact and continuing counted from
# NOW would make such a phase overdue before the row looks at it.
# A waiting always has its PostCompact: one that names no pc_pid gets a live process (CLEAN_PID), so the
# waiting does not time out; a row about a PostCompact that is gone names its own pc_pid.
set_state() {
  local pc=''
  case " $* " in *" phase=waiting "*) case " $* " in *" pc_pid="*) ;; *) pc="pc_pid=$CLEAN_PID" ;; esac ;; esac
  rm -rf "$SDIR"; mkdir -p "$SDIR"
  # (a new row starts with nothing typed into the box: a row whose keys got no CR leaves none behind)
  [ -z "${FAKE_ECHO_TYPED:-}" ] || : > "$FAKE_ECHO_TYPED"
  printf '%s\n' phase=standby phase_at="$(date +%s)" dirty=0 skip=0 suppress=0 $pc "$@" > "$SDIR/smart-compact-state"
}
# st <key>: value of a state key ('' when absent), the last line wins like in the reader
st() { sed -n "s/^$1=//p" "$SDIR/smart-compact-state" 2>/dev/null | tail -n1; }
# send <json fields as jq --arg pairs>: runs the hook; sets RC; stdout/stderr in $T/out, $T/err.
# cwd is $SEND_CWD when set, else $T/cwd. Every event is of the turn TURN (its prompt_id).
TURN=0a1b2c3d-0001-4000-8000-00000000aaaa OTHER_TURN=0a1b2c3d-0002-4000-8000-00000000bbbb
send() {
  local ev="$1"; shift
  jq -n --arg ev "$ev" --arg tp "$TP" --arg cwd "${SEND_CWD:-$T/cwd}" --arg turn "$TURN" "$@" \
    '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: $ev, prompt_id: $turn} + ($ARGS.named | del(.ev, .tp, .cwd, .turn))' \
    | "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"
  RC=$?
}
# ck <name> <expected> <actual>
ck() { if [ "$2" = "$3" ]; then pass "$1" "$2"; else bad "$1" "$2" "got '$3'"; fi; }
# st_all <name> <expected "k=v k=v"> : compares the listed keys
st_all() {
  local name="$1" exp="$2" got='' kv
  for kv in $exp; do got+="${kv%%=*}=$(st "${kv%%=*}") "; done
  ck "$name" "$exp " "$got"
}
txt() { bash -c '. "$1"; n="$2"; printf %s "${!n}"' _ "$T/hooks/smart-compact-planned.sh" "$1"; }
blk() { jq -cn --arg r "$1" '{decision: "block", reason: $r}'; }
outj() { jq -c . "$T/out" 2>/dev/null || cat "$T/out"; }
no_stdout() { ck "$1" "rc=0 out=" "rc=$RC out=$(cat "$T/out")"; }
woken() { set_state phase=stopped "$@"; send UserPromptSubmit --arg prompt "$PEER_MESSAGE"; }
aged() { sed -i "s/^phase_at=.*/phase_at=$(( $(date +%s) - $1 ))/" "$SDIR/smart-compact-state"; }

printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $((NOW + 9000)) $((NOW + 90000)) > "$T/current"
: > "$T/accounts"

# ---- SessionStart ----
# One line for the user (systemMessage) on the mode the hook runs in: tmux or disabled.
# This hook's claude stand-in has no multiplexer in its environment, so the plain case is disabled.
NOTICE_OFF='{"systemMessage":"smart-compact: disabled (not in tmux)"}'
for src in startup resume clear; do
  set_state phase=armed suppress=1 suppress_key=K suppress_win=5h suppress_resets=5 suppress_takeover=1 skip=1 skip_key=K skip_win=5h skip_resets=9 progress=x dirty=1 armed_key=K
  send SessionStart --arg source "$src"
  st_all "ss-$src" "phase=standby suppress=0 suppress_key= suppress_win= suppress_resets=0 suppress_takeover=0 skip=0 skip_key= skip_win= skip_resets=0 progress= dirty=1"
  ck "ss-$src-notice" "rc=0 out=$NOTICE_OFF" "rc=$RC out=$(cat "$T/out")"
done
# the window's skip alone is something of an old flow too (#98)
set_state phase=standby skip=1 skip_key=K skip_win=5h skip_resets=9
send SessionStart --arg source startup
st_all "ss-skip-only-cleared" "phase=standby skip=0 skip_key= skip_win= skip_resets=0"
set_state phase=standby pending_inject=cancel progress_done=3
send SessionStart --arg source resume
st_all "ss-pending-cleared" "phase=standby pending_inject= progress_done="
set_state phase=armed suppress=1 skip=1 progress=x dirty=1
send SessionStart --arg source compact
st_all "ss-compact-unchanged" "phase=armed suppress=1 skip=1 progress=x dirty=1"
notice() { ck "$1" "rc=0 out=$2" "rc=$RC out=$(cat "$T/out")"; }
set_state phase=standby
TERM_PROGRAM=vscode send SessionStart --arg source startup
notice "ss-notice-vscode" '{"systemMessage":"smart-compact: disabled (VS Code terminal)"}'
TMUX="$T/sock,1,0" TMUX_PANE=%3 send SessionStart --arg source startup
notice "ss-notice-tmux" '{"systemMessage":"smart-compact: tmux mode"}'
TMUX="$T/sock,1,0" TMUX_PANE=%3 TERM_PROGRAM=tmux send SessionStart --arg source resume
notice "ss-notice-tmux-term-program" '{"systemMessage":"smart-compact: tmux mode"}'
# claude run in screen without the launcher: no tmux
STY="$$.x" WINDOW=0 send SessionStart --arg source clear
notice "ss-notice-screen-is-off" "$NOTICE_OFF"
# a multiplexer's variables that do not belong to this claude count as no backend
STY="1.x" WINDOW=0 TERM_PROGRAM=vscode send SessionStart --arg source startup
notice "ss-notice-foreign-screen" '{"systemMessage":"smart-compact: disabled (VS Code terminal)"}'
# compact is not a new session: no line; a headless claude (-p / --print) has no one to read it
TMUX="$T/sock,1,0" TMUX_PANE=%3 send SessionStart --arg source compact
no_stdout "ss-notice-compact-quiet"
bash -c 'sleep 3600; :' claude -p 'fix it' & HP=$!; sleep 0.2
KILLS+=("$HP" "$(pgrep -P "$HP")")   # the sleep under it too, or it outlives the test
SC_CLAUDE_PID=$HP TMUX="$T/sock,1,0" TMUX_PANE=%3 send SessionStart --arg source startup
no_stdout "ss-notice-headless-quiet"
send SessionStart --arg source startup
[ -e "$SDIR/smart-compact-state" ] && st_all "ss-clean-standby" "phase=standby dirty=0" || pass "ss-clean-standby" "no state"

# The send target (mux) is recorded on every SessionStart, compact included: the roll call of
# smart-compact status reads it from this state. The value is __mux_backend's output.
TMUX_MUX="tmux $T/sock %3"
for src in startup resume clear compact; do
  set_state phase=standby mux=OLD
  TMUX="$T/sock,1,0" TMUX_PANE=%3 send SessionStart --arg source "$src"
  ck "session-start-records-mux-$src" "$TMUX_MUX" "$(st mux)"
done
set_state phase=armed suppress=1 skip=1 progress=x dirty=1 armed_key=K mux=OLD
TMUX="$T/sock,1,0" TMUX_PANE=%3 send SessionStart --arg source compact
st_all "session-start-mux-compact-keeps-flow" "phase=armed suppress=1 skip=1 progress=x dirty=1 armed_key=K"
ck "session-start-mux-compact-sets-mux" "$TMUX_MUX" "$(st mux)"
no_stdout "session-start-mux-compact-quiet"
set_state phase=armed suppress=1 skip=1 progress=x dirty=1 mux=OLD
TMUX="$T/sock,1,0" TMUX_PANE=%3 send SessionStart --arg source startup
st_all "session-start-mux-startup-resets" "phase=standby suppress=0 skip=0 progress= dirty=1"
ck "session-start-mux-startup-sets-mux" "$TMUX_MUX" "$(st mux)"
notice "session-start-mux-startup-notice" '{"systemMessage":"smart-compact: tmux mode"}'
set_state phase=standby mux="$TMUX_MUX"
STY="$$.x" WINDOW=2 send SessionStart --arg source resume
ck "session-start-records-mux-screen-is-none" "" "$(st mux)"
# the same value again is not written again (the file is replaced by a temp file plus mv, so its inode would change)
set_state phase=standby mux="$TMUX_MUX"
ino="$(stat -c %i "$SDIR/smart-compact-state")"
TMUX="$T/sock,1,0" TMUX_PANE=%3 send SessionStart --arg source compact
ck "session-start-mux-unchanged-no-write" "$ino" "$(stat -c %i "$SDIR/smart-compact-state")"
# no multiplexer: the field is emptied, the old value does not stay; the notice is as before
set_state phase=standby mux="tmux /old/sock %9"
send SessionStart --arg source startup
ck "session-start-no-mux" "|rc=0 out=$NOTICE_OFF" "$(st mux)|rc=$RC out=$(cat "$T/out")"
set_state phase=standby mux="tmux /old/sock %9"
send SessionStart --arg source compact
ck "session-start-no-mux-compact" "|rc=0 out=" "$(st mux)|rc=$RC out=$(cat "$T/out")"
# a claude -p has no multiplexer either
set_state phase=standby mux="tmux /old/sock %9"
SC_CLAUDE_PID=$HP TMUX="$T/sock,1,0" TMUX_PANE=%3 send SessionStart --arg source startup
ck "session-start-headless-no-mux" "" "$(st mux)"
# no state file and no multiplexer: nothing is created
rm -rf "$SDIR"
send SessionStart --arg source compact
[ ! -e "$SDIR/smart-compact-state" ] && pass "session-start-no-mux-no-file" "no state file made for an empty value" || bad "session-start-no-mux-no-file" "no file" "created"

# ---- UserPromptSubmit: dirty ----
for ph in standby armed waiting to-compact compacting continuing stopped paused; do
  set_state phase=$ph dirty=4
  send UserPromptSubmit --arg prompt "hello"
  ck "dirty-$ph" "5" "$(st dirty)"
done
set_state phase=standby
send UserPromptSubmit --arg prompt "hello"
ck "dirty-from-empty" "1" "$(st dirty)"

# ---- keyed 繼續 ----
set_state phase=continuing suppress=1 suppress_key=K dirty=0
send UserPromptSubmit --arg prompt "繼續"
st_all "continue-keyed" "phase=standby suppress=0"
ck "continue-keyed-nothing-out" "rc=0 out=" "rc=$RC out=$(cat "$T/out")"
set_state phase=armed dirty=0 armed_key=K armed_win=5h armed_resets=123
send UserPromptSubmit --arg prompt "繼續"
st_all "continue-typed-while-armed" "phase=armed suppress=0"

# ---- other prompt takeover ----
# armed is the exception: the user talking does not cancel the flow, the next completed unit
# injects the pause text again (the forced flow upgrades armed itself when its gate says so)
set_state phase=armed skip=1 pending_inject=x dirty=2 armed_key=K armed_win=5h armed_resets=123
send UserPromptSubmit --arg prompt "do something else"
st_all "prompt-armed-stays" "phase=armed suppress=0 skip=1 pending_inject=x dirty=3 armed_key=K"
no_stdout "prompt-armed-stays-quiet"
# (a takeover keeps the window's skip, #98: only SessionStart, a new window and resume end it)
for ph in waiting to-compact continuing; do
  set_state phase=$ph skip=1 pending_inject=x
  send UserPromptSubmit --arg prompt "do something else"
  st_all "takeover-$ph" "phase=standby suppress=1 skip=1 pending_inject="
  ck "takeover-$ph-marked" "1" "$(st suppress_takeover)"
  no_stdout "takeover-$ph-quiet"
done
# compacting (the flow's own compact already on): the compact goes on as a takeover's compact, so its PostCompact
# still asks the planned query and sends no 繼續 (user_compact); the suppress and the mark are the takeover's
set_state phase=compacting kind=planned skip=1 pending_inject=x
send UserPromptSubmit --arg prompt "do something else"
st_all "takeover-compacting" "phase=compacting kind=planned user_compact=1 suppress=1 suppress_takeover=1 skip=1 pending_inject="
no_stdout "takeover-compacting-quiet"
# ... also when PreCompact moved to-compact to compacting between the prompt's first lock and its takeover (here:
# while the takeover asks the helper for its window)
set_state phase=to-compact armed_key=ARMK armed_win=5h armed_resets=9
STUB_SIDE='[ "$1" = current ] && printf "phase=compacting\nkind=planned\n" >> "'"$SDIR"'/smart-compact-state"; true' send UserPromptSubmit --arg prompt "do something else"
st_all "takeover-precompact-between" "phase=compacting user_compact=1 suppress=1 suppress_takeover=1"
# ... but a user_compact already on (the user's compact from paused) is taken over as before
set_state phase=compacting kind=planned user_compact=1
send UserPromptSubmit --arg prompt "do something else"
st_all "takeover-compacting-user-compact" "phase=standby user_compact=0 suppress=1"
# ... and the compact is kept when its PostCompact moves on to waiting while the takeover asks the helper for its
# window: the prompt's first lock already made it the takeover's compact
set_state phase=compacting kind=planned armed_key=ARMK armed_win=5h armed_resets=9
STUB_SIDE='[ "$1" = current ] && printf "phase=waiting\nkind=planned\npc_pid='"$CLEAN_PID"'\n" >> "'"$SDIR"'/smart-compact-state"; true' send UserPromptSubmit --arg prompt "do something else"
st_all "takeover-compacting-then-waiting" "phase=waiting user_compact=1 suppress=1 suppress_takeover=1"
# ... also when the prompt's first lock saw to-compact and both PreCompact and PostCompact ran during the helper
set_state phase=to-compact armed_key=ARMK armed_win=5h armed_resets=9
STUB_SIDE='[ "$1" = current ] && printf "phase=waiting\nkind=planned\npc_pid='"$CLEAN_PID"'\n" >> "'"$SDIR"'/smart-compact-state"; true' send UserPromptSubmit --arg prompt "do something else"
st_all "takeover-to-compact-then-waiting" "phase=waiting user_compact=1 suppress=1 suppress_takeover=1"
# stopped: the user talking pauses the flow before its compact instead of giving it up (no suppress);
# paused stays paused, whatever the user says
set_state phase=stopped skip=1 dirty=2 armed_key=K armed_win=5h armed_resets=123
send UserPromptSubmit --arg prompt "do something else"
st_all "prompt-stopped-paused" "phase=paused kind=planned suppress=0 dirty=3 armed_key=K"
no_stdout "prompt-stopped-paused-quiet"
set_state phase=paused kind=planned pause=1 dirty=2 armed_key=K
send UserPromptSubmit --arg prompt "do something else"
st_all "prompt-paused-stays" "phase=paused suppress=0 pause=1 dirty=3 armed_key=K"
no_stdout "prompt-paused-stays-quiet"
set_state phase=standby skip=1 suppress=0 dirty=2
send UserPromptSubmit --arg prompt "do something else"
st_all "standby-other" "phase=standby suppress=0 skip=1 dirty=3"

# ---- takeover fills suppress_* from current + budget, else armed_* ----
rm -f "$HIST"; mkdir -p "$(dirname "$HIST")"
printf '1\tL\t1\tKEY1\t10\t1\t10\t1\t0\t10\t-\t0\t0\t0\t0\t0\t0\n' > "$HIST"   # c5=10: budget (97-50)/10=4 on 5h
set_state phase=continuing armed_key=ARMK armed_win=7d armed_resets=777
send UserPromptSubmit --arg prompt "x"
st_all "takeover-budget" "suppress=1 suppress_key=KEY1 suppress_win=5h suppress_resets=$((NOW + 9000))"
printf '1\tL\t1\tKEY1\t10\t1\t10\t1\t0\t-\t1\t0\t0\t0\t0\t0\t0\n' > "$HIST"   # c7=1: budget (99-20)/1=79 on 7d
set_state phase=continuing armed_key=ARMK armed_win=5h armed_resets=777
send UserPromptSubmit --arg prompt "x"
st_all "takeover-budget-7d" "suppress_key=KEY1 suppress_win=7d suppress_resets=$((NOW + 90000))"
# the budget's window goes only over the standby this takeover wrote: an event that changed the state between
# the takeover's lock and the helper's answer (here: during `current`) keeps what it wrote, and the window
# written under the first lock (armed_*) stays
printf '1\tL\t1\tKEY1\t10\t1\t10\t1\t0\t10\t-\t0\t0\t0\t0\t0\t0\n' > "$HIST"
set_state phase=continuing armed_key=ARMK armed_win=7d armed_resets=777
STUB_SIDE='[ "$1" = current ] && printf "phase=armed\nkind=planned\n" >> "'"$SDIR"'/smart-compact-state"; true' send UserPromptSubmit --arg prompt "x"
st_all "takeover-window-not-over-newer" "phase=armed suppress=1 suppress_key=ARMK suppress_win=7d suppress_resets=777"
rm -f "$HIST"
set_state phase=continuing armed_key=ARMK armed_win=7d armed_resets=777
send UserPromptSubmit --arg prompt "x"
st_all "takeover-unknown-budget" "suppress=1 suppress_key=ARMK suppress_win=7d suppress_resets=777"
printf 'error:cswap_failed\n' > "$T/current"
set_state phase=continuing armed_key=ARMK armed_win=7d armed_resets=777
send UserPromptSubmit --arg prompt "x"
st_all "takeover-helper-error" "suppress_key=ARMK suppress_win=7d suppress_resets=777"
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $((NOW + 9000)) $((NOW + 90000)) > "$T/current"

# ---- only the user talking marks the suppress as a takeover's (suppress_takeover) ----
# The suppress any other way sets, and every way that clears it, leaves the mark 0 (a stale 1 here shows it).
set_state phase=to-compact phase_at=$(( $(date +%s) - 121 )) suppress_takeover=1 armed_key=ARMK
send Stop
st_all "takeover-mark-not-on-timeout" "phase=standby suppress=1 suppress_takeover=0"
for ph in waiting continuing compacting; do
  set_state phase=$ph suppress_takeover=1
  send PreCompact --arg trigger manual
  st_all "takeover-mark-not-on-foreign-compact-$ph" "phase=standby suppress=1 suppress_takeover=0"
done
set_state phase=to-compact suppress_takeover=1 armed_key=ARMK
send UserPromptSubmit --arg prompt "/smart-compact-skip"
st_all "takeover-mark-not-on-skip" "phase=standby suppress=1 skip=1 suppress_takeover=0"
set_state phase=continuing suppress=1 suppress_key=K suppress_takeover=1
send UserPromptSubmit --arg prompt "繼續"
st_all "takeover-mark-cleared-by-continue" "phase=standby suppress=0 suppress_takeover=0"
set_state phase=standby suppress=1 suppress_key=K suppress_takeover=1
send UserPromptSubmit --arg prompt "/smart-compact-resume"
st_all "takeover-mark-cleared-by-resume" "phase=standby suppress=0 suppress_takeover=0"
set_state phase=standby suppress=1 suppress_key=K suppress_takeover=1
send SessionStart --arg source startup
st_all "takeover-mark-cleared-by-session-start" "phase=standby suppress=0 suppress_takeover=0"

# ---- __planned_takeover with a stale expected phase changes nothing ----
tk() {  # tk <expected> [arg]: runs the hook's __planned_takeover on the current state, prints its rc
  bash -c '
    . "$1/hooks/smart-compact-planned.sh"; __HELPER_PATH="$1/hwap-helper.sh"
    SDIR="$2" TPATH="$3" CWD="$4" LOCK="$2/smart-compact-state.lock"
    __planned_takeover "${@:5}"; echo "rc=$?"' _ "$T" "$SDIR" "$TP" "$T/cwd" "$@"
}
set_state phase=armed dirty=2 armed_key=ARMK
ck "takeover-stale" "rc=1" "$(tk to-compact)"
st_all "takeover-stale-unchanged" "phase=armed suppress=0 dirty=2"
ck "takeover-nonstandby-in-standby" "rc=1" "$(set_state phase=standby; tk nonstandby)"
st_all "takeover-standby-unchanged" "phase=standby suppress=0"
set_state phase=waiting
ck "takeover-expected-ok" "rc=0" "$(tk waiting)"
st_all "takeover-expected-state" "phase=standby suppress=1 inputbox_fail=0"
set_state phase=to-compact
ck "takeover-inputbox-fail" "rc=0" "$(tk to-compact 1)"
st_all "takeover-inputbox-fail-state" "phase=standby suppress=1 inputbox_fail=1"
# a phase the forced flow owns is not the planned flow's to take over: the check inside the lock
# (the forced flow can upgrade armed to queued between the planned flow's read and its lock) returns 1
# and leaves the file byte for byte as it was, whatever <expected> says
for exp in nonstandby queued; do
  set_state phase=queued kind=forced stop_pending=1 interrupted=0 suppress=0 armed_key=ARMK
  before="$(cksum < "$SDIR/smart-compact-state")"
  ck "takeover-forced-owned-$exp" "rc=1" "$(tk "$exp")"
  ck "takeover-forced-owned-$exp-bytes" "$before" "$(cksum < "$SDIR/smart-compact-state")"
done
# the window comes from __takeover_window (current + the budget), not from armed_*: with no armed_* at all the
# suppress still names the budget's account and window; with no budget (no history) or a helper error, armed_*
# (here empty) stands in
printf '1\tL\t1\tKEY1\t10\t1\t10\t1\t0\t10\t-\t0\t0\t0\t0\t0\t0\n' > "$HIST"   # c5=10: budget on 5h
set_state phase=waiting
ck "takeover-window-5h" "rc=0" "$(tk waiting)"
st_all "takeover-window-5h-state" "phase=standby suppress=1 suppress_key=KEY1 suppress_win=5h suppress_resets=$((NOW + 9000))"
printf '1\tL\t1\tKEY1\t10\t1\t10\t1\t0\t-\t1\t0\t0\t0\t0\t0\t0\n' > "$HIST"   # c7=1: budget on 7d
set_state phase=to-compact
ck "takeover-window-7d" "rc=0" "$(tk to-compact)"
st_all "takeover-window-7d-state" "phase=standby suppress=1 suppress_key=KEY1 suppress_win=7d suppress_resets=$((NOW + 90000))"
printf 'error:cswap_failed\n' > "$T/current"
set_state phase=waiting armed_key=ARMK armed_win=7d armed_resets=777
ck "takeover-window-helper-error" "rc=0" "$(tk waiting)"
st_all "takeover-window-helper-error-state" "phase=standby suppress=1 suppress_key=ARMK suppress_win=7d suppress_resets=777"
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $((NOW + 9000)) $((NOW + 90000)) > "$T/current"
rm -f "$HIST"

# ---- commands ----
# The old skill markers and /smart-compact-exempt are ordinary prompts now (#98): in stopped they pause
# the flow like any other prompt, mark nothing and print nothing
for body in 'text <!-- smart-compact:skip --> more' 'x <!-- smart-compact:exempt -->' 'x <!-- smart-compact:standby -->' '/smart-compact-exempt'; do
  set_state phase=stopped dirty=0
  send UserPromptSubmit --arg prompt "$body"
  st_all "old-marker-ordinary [$body]" "phase=paused skip=0 suppress=0 dirty=1"
  no_stdout "old-marker-ordinary-quiet [$body]"
done
# /smart-compact-standby is gone (/smart-compact-resume replaced it, #97): its name and its marker
# are ordinary prompts now (stopped pauses, armed stays, the flags stay, dirty counts it)
for body in '/smart-compact-standby' 'x <!-- smart-compact:standby -->'; do
  set_state phase=stopped skip=1 suppress=1 suppress_key=K dirty=0
  send UserPromptSubmit --arg prompt "$body"
  st_all "standby-cmd-gone-stopped [$body]" "phase=paused skip=1 suppress=1 suppress_key=K dirty=1"
  no_stdout "standby-cmd-gone-stopped-quiet [$body]"
  set_state phase=armed skip=1 suppress=1 dirty=0
  send UserPromptSubmit --arg prompt "$body"
  st_all "standby-cmd-gone-armed [$body]" "phase=armed skip=1 suppress=1 dirty=1"
done

# The old command names (before smart compact) are plain prompts now: no skill is
# deployed for them, so the hook must treat them like any other prompt. phase_at is
# left out because a takeover stamps it with the current second.
for ph in standby armed stopped; do
  for body in '/ideal-compact-skip' '/ideal-compact-standby' 'x <!-- ideal-compact:skip -->' 'x <!-- ideal-compact:standby -->'; do
    set_state phase=$ph skip=1 suppress=0 dirty=2
    send UserPromptSubmit --arg prompt "do something else"
    want_state="$(grep -v '^phase_at=' "$SDIR/smart-compact-state")"; want_out="rc=$RC out=$(cat "$T/out")"
    set_state phase=$ph skip=1 suppress=0 dirty=2
    send UserPromptSubmit --arg prompt "$body"
    ck "old-command-$ph [$body]" "$want_state|$want_out" "$(grep -v '^phase_at=' "$SDIR/smart-compact-state")|rc=$RC out=$(cat "$T/out")"
  done
done

# ---- background-agent hand-back ----
set_state phase=armed dirty=3 skip=1
send UserPromptSubmit --arg prompt $'<agent-message from="abc">\n[Subagent hand-back] done'
st_all "agent-message" "phase=armed dirty=3 skip=1 suppress=0"
no_stdout "agent-message-quiet"
# A background shell's completion notice (e2e, Claude Code 2.1.322) is not the user either.
for ph in armed stopped; do
  set_state phase=$ph dirty=3 skip=1
  send UserPromptSubmit --arg prompt $'<task-notification>\n<task-id>b1</task-id>\n<status>failed</status>\n</task-notification>'
  st_all "task-notification-$ph" "phase=$ph dirty=3 skip=1 suppress=0"
  ck "task-notification-$ph-woken" "$([ $ph = stopped ] && echo "$TURN")" "$(st woken)"
done
no_stdout "task-notification-quiet"
for ph in standby armed stopped paused to-compact compacting waiting continuing; do
  for m in "$PEER_MESSAGE" "$PEER_NOTICE"; do
    set_state phase=$ph dirty=3 skip=1
    if [ $ph = stopped ]; then
      # (all fields written first, as a hook does, so that only woken may differ)
      bash -c '. "$1"; __state_read "$2"; __state_write "$2"' _ "$T/smart-compact-common.sh" "$SDIR"
      want="$(sed "s/^woken=\$/woken=$TURN/" "$SDIR/smart-compact-state")"
      ck "peer-stopped-not-yet [${m:0:14}]" "woken=" "$(grep ^woken= "$SDIR/smart-compact-state")"
    else want="$(cat "$SDIR/smart-compact-state")"; fi
    send UserPromptSubmit --arg prompt "$m"
    ck "peer-$ph [${m:0:14}]" "$want|rc=0 out=" "$(cat "$SDIR/smart-compact-state")|rc=$RC out=$(cat "$T/out")"
  done
done
set_state phase=stopped dirty=3
send UserPromptSubmit --arg prompt "what is this? $PEER_MESSAGE"
st_all "peer-quoted-by-user" "phase=paused dirty=4"

# ---- PreCompact ----
set_state phase=to-compact dirty=0
send PreCompact --arg trigger manual
st_all "precompact-manual-to-compact" "phase=compacting dirty=1 suppress=0"
no_stdout "precompact-quiet"
set_state phase=to-compact dirty=0 armed_key=ARMK armed_win=5h armed_resets=9
rm -f "$HIST"; printf 'error:x\n' > "$T/current"
send PreCompact --arg trigger auto
st_all "precompact-auto-to-compact" "phase=standby suppress=1 dirty=1"
set_state phase=armed dirty=0
send PreCompact --arg trigger manual
st_all "precompact-manual-armed" "phase=standby suppress=1 dirty=1"
for ph in waiting continuing stopped compacting; do
  set_state phase=$ph dirty=0
  send PreCompact --arg trigger manual
  st_all "precompact-$ph" "phase=standby suppress=1 dirty=1"
done
set_state phase=standby dirty=5 suppress=0 skip=1
send PreCompact --arg trigger manual
st_all "precompact-standby" "phase=standby dirty=6 suppress=0 skip=1"
send PreCompact --arg trigger auto
ck "precompact-standby-auto" "7" "$(st dirty)"
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $((NOW + 9000)) $((NOW + 90000)) > "$T/current"

# ---- TTL before handling ----
for ev in SessionStart UserPromptSubmit PreCompact Stop PostToolUse Notification PostCompact; do
  set_state phase=to-compact phase_at=$(( $(date +%s) - 121 )) armed_key=ARMK armed_win=5h armed_resets=55
  case "$ev" in
    SessionStart) send "$ev" --arg source compact ;;
    UserPromptSubmit) send "$ev" --arg prompt "hello" ;;
    PreCompact) send "$ev" --arg trigger manual ;;
    *) send "$ev" ;;
  esac
  st_all "ttl-$ev" "phase=standby suppress=1 suppress_key=ARMK suppress_win=5h suppress_resets=55"
  no_stdout "ttl-$ev-quiet"
done
set_state phase=to-compact phase_at=$(( $(date +%s) - 100 )) armed_key=ARMK
send Stop
ck "ttl-not-yet" "to-compact" "$(st phase)"
set_state phase=standby phase_at=$(( $(date +%s) - 100000 ))
send Stop
st_all "ttl-standby-none" "phase=standby suppress=0"

# A waiting whose PostCompact is gone (SIGKILL runs no trap) times out at the next event like the other phases:
# standby, suppress from armed_*
pstart() { local s; s="$(cat "/proc/$1/stat" 2>/dev/null)" || return 0; s="${s##*) }"; set -- $s; echo "${20}"; }
# wait_state <pc_pid> <pc_start>: this flow's waiting with that PostCompact
wait_state() { set_state phase=waiting kind=planned pc_pid="$1" pc_start="$2" armed_key=ARMK armed_win=5h armed_resets=55; }
GONE="phase=standby kind= suppress=1 suppress_key=ARMK suppress_win=5h suppress_resets=55 pc_pid=0 pc_start=0"
sleep 0 & PC_DEAD=$!; wait "$PC_DEAD"
for ev in SessionStart UserPromptSubmit Stop PostToolUse Notification; do
  wait_state "$PC_DEAD" 12345
  case "$ev" in
    SessionStart) send "$ev" --arg source compact ;;
    UserPromptSubmit) send "$ev" --arg prompt "hello" ;;
    *) send "$ev" ;;
  esac
  st_all "ttl-waiting-gone-$ev" "$GONE"
  no_stdout "ttl-waiting-gone-$ev-quiet"
done
wait_state "$CLEAN_PID" "$(pstart "$CLEAN_PID")"
send Stop
st_all "ttl-waiting-alive" "phase=waiting kind=planned suppress=0 pc_pid=$CLEAN_PID"
# a start time that is not known (0) only asks whether the pid runs
wait_state "$CLEAN_PID" 0
send Stop
st_all "ttl-waiting-alive-start-unknown" "phase=waiting kind=planned suppress=0 pc_pid=$CLEAN_PID"
wait_state 0 0
send Stop
st_all "ttl-waiting-no-pid" "$GONE"
# a pid that is another process now (its start time is not the PostCompact's) counts as gone
wait_state "$CLEAN_PID" 1
send Stop
st_all "ttl-waiting-pid-reused" "$GONE"
# a PostCompact that exited but was never reaped (a zombie: its parent does not wait for it) is gone
bash -c 'sleep 0 & echo $! > "$1"; exec sleep 300' _ "$T/zombie" & ZP=$!; KILLS+=("$ZP")
for ((i = 0; i < 50; i++)); do z="$(cat "$T/zombie" 2>/dev/null)"; [ -n "$z" ] && [ "$(sed 's/.*) //; s/ .*//' "/proc/$z/stat" 2>/dev/null)" = Z ] && break; sleep 0.1; done
wait_state "$z" "$(pstart "$z")"
send Stop
st_all "ttl-waiting-zombie" "$GONE"
# The timed-out waiting leaves the round the way its gate would have: its line goes, and the board too when nothing
# is left of it (no line, no unexpired claim). Its own list file goes as well.
BRD="$SC_TMP_BASE/smart-compact-round" ENDED="$SC_TMP_BASE/smart-compact-round.ended" LST="$SC_TMP_BASE/smart-compact-round-list.sess1"
# board <line>...: a board (round g1) with these lines after started/gen, and this session's list file
board() { local now; now=$(date +%s); mkdir -p "$SC_TMP_BASE"; { printf 'started %s\ngen g1\n' "$now"; [ "$#" -eq 0 ] || printf '%s\n' "$@"; } > "$BRD"
  printf '%s g1\nsidZ\tp\t-\tbusy\t-\n' "$now" > "$LST"; }
have() { [ -e "$1" ] && echo present || echo absent; }
lines() { grep -v -e '^started ' -e '^gen ' "$BRD" 2>/dev/null | sed 's/ [0-9]*$//' | tr '\n' ';'; }
wait_state "$PC_DEAD" 12345; board "session sess1 compacted $NOW" "session other compacting $NOW"
send Stop
ck "ttl-waiting-board-left" "standby|session other compacting;|absent" "$(st phase)|$(lines)|$(have "$LST")"
wait_state "$PC_DEAD" 12345; board "session sess1 compacted $NOW"; rm -f "$ENDED"
send Stop
ck "ttl-waiting-board-deleted" "standby|absent|present|absent" "$(st phase)|$(have "$BRD")|$(have "$ENDED")|$(have "$LST")"
# another session holds an unexpired claim: the line goes, the board stays
wait_state "$PC_DEAD" 12345; board "switching other:4242 $(date +%s)" "session sess1 compacted $NOW"
send Stop
ck "ttl-waiting-board-claim-kept" "standby|switching other:4242;" "$(st phase)|$(lines)"
# a board with no line of this session (a forced round just made, nobody on it yet) is not this session's to delete
wait_state "$PC_DEAD" 12345; board; BEFORE="$(cat "$BRD")"
send Stop
ck "ttl-waiting-board-without-self" "standby|same" "$(st phase)|$([ "$(cat "$BRD" 2>/dev/null)" = "$BEFORE" ] && echo same || echo changed)"
# a PostCompact that still runs keeps its waiting, its line and its list file
wait_state "$CLEAN_PID" "$(pstart "$CLEAN_PID")"; board "session sess1 compacted $NOW"
send Stop
ck "ttl-waiting-alive-board-kept" "waiting|session sess1 compacted;|present" "$(st phase)|$(lines)|$(have "$LST")"
# only the compacted line the dead gate left is taken off: a compacting the forced flow's PreCompact marked first
# (the entry runs both flows at once) stays, and so does the board it is alone on
wait_state "$PC_DEAD" 12345; board "session sess1 compacting $NOW"
send Stop
ck "ttl-waiting-board-compacting-kept" "standby|session sess1 compacting;" "$(st phase)|$(lines)"
# the next event is a PreCompact (a /compact or an auto-compact): the session ends up compacting on the board, in
# whichever order the two flows run
wait_state "$PC_DEAD" 12345; board "session sess1 compacted $NOW" "session other compacting $NOW"
send PreCompact --arg trigger manual
ck "ttl-waiting-precompact" "suppress=1 ARMK|session other compacting;session sess1 compacting;" \
  "suppress=$(st suppress) $(st suppress_key)|$(grep '^session ' "$BRD" 2>/dev/null | sed 's/ [0-9]*$//' | sort | tr '\n' ';')"
# ... also as the board's only line, with another gate holding the right to switch: the line never leaves the board,
# so that gate cannot switch while this session compacts. Each order of the two flows is pinned with pflow.
# pflow <planned|forced> <event> [jq --arg pairs]: runs one flow script directly, the way the entry starts it
pflow() {
  local f="$1" ev="$2"; shift 2
  jq -n --arg ev "$ev" --arg tp "$TP" --arg cwd "$T/cwd" "$@" \
    '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: $ev} + ($ARGS.named | del(.ev, .tp, .cwd))' \
    | "$BASH" "$T/hooks/smart-compact-$f.sh" >/dev/null 2>&1
}
CLAIM="switching other:4242 $(date +%s)"
for order in planned-first forced-first; do
  wait_state "$PC_DEAD" 12345; board "$CLAIM" "session sess1 compacted $NOW"
  case "$order" in
    planned-first) pflow planned PreCompact --arg trigger manual; mid="$(lines)"; pflow forced PreCompact --arg trigger manual ;;
    forced-first) pflow forced PreCompact --arg trigger manual; mid="$(lines)"; pflow planned PreCompact --arg trigger manual ;;
  esac
  ck "ttl-waiting-precompact-only-line-$order" "standby|switching other:4242;session sess1 compacting;|switching other:4242;session sess1 compacting;" "$(st phase)|$mid|$(lines)"
done
# the same through the entry, without a claim: the board stays with the session compacting on it
wait_state "$PC_DEAD" 12345; board "session sess1 compacted $NOW"
send PreCompact --arg trigger manual
ck "ttl-waiting-precompact-only-line" "standby|session sess1 compacting;" "$(st phase)|$(lines)"
# the next event is a prompt: the session leaves the round, the other session's line stays
wait_state "$PC_DEAD" 12345; board "session sess1 compacted $NOW" "session other compacting $NOW"
send UserPromptSubmit --arg prompt "hello"
ck "ttl-waiting-prompt-board-left" "standby|session other compacting;|absent" "$(st phase)|$(lines)|$(have "$LST")"
rm -f "$BRD" "$LST"

# ---- robustness ----
for ev in Stop PostToolUse Notification PostCompact SessionStart UserPromptSubmit PreCompact Bogus; do
  # PostToolUse in armed may legitimately print (see below); waiting only records
  if [ "$ev" = PostToolUse ]; then set_state phase=waiting; else set_state phase=armed; fi
  send "$ev"
  ck "never-exit-2-$ev" "rc=0 out=" "rc=$RC out=$(cat "$T/out")"
done
printf '{}' | "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"; ck "empty-input" "0" "$?"
rm -f "$T/common-helpers.sh.bak"; mv "$T/common-helpers.sh" "$T/common-helpers.sh.bak"
printf '{}' | "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"; rc=$?
mv "$T/common-helpers.sh.bak" "$T/common-helpers.sh"
# the entry exits 1 here (the old planned script exited 0): the user sees the message either way and no flow runs
ck "no-library-exit" "1" "$rc"
grep -q 'common-helpers.sh not found' "$T/err" && pass "no-library-message" ok || bad "no-library-message" "stderr names the library" "$(cat "$T/err")"
# each flow run on its own without its library: rc 1 and one message naming the file that is missing, so a broken
# hook is seen (not a silent 0)
for lib in smart-compact-common.sh common-helpers.sh; do
  for flow in planned forced; do
    mv "$T/$lib" "$T/$lib.off"
    printf '%s' '{"hook_event_name":"Stop","session_id":"s1"}' | "$BASH" "$T/hooks/smart-compact-$flow.sh" >"$T/out" 2>"$T/err"; rc=$?
    mv "$T/$lib.off" "$T/$lib"
    ck "no-library-$flow-${lib%.sh}" "rc=1 out= err=smart-compact: $lib not found" "rc=$rc out=$(cat "$T/out") err=$(cat "$T/err")"
  done
done
# ... and with a common-helpers.sh older than the rest of the library (here: one that defines nothing),
# which the role leaves for a moment while it replaces the files: rc 1, nothing runs, and the message says just that
for flow in planned forced; do
  mv "$T/common-helpers.sh" "$T/common-helpers.sh.off"; : > "$T/common-helpers.sh"
  printf '%s' '{"hook_event_name":"Stop","session_id":"s1"}' | "$BASH" "$T/hooks/smart-compact-$flow.sh" >"$T/out" 2>"$T/err"; rc=$?
  mv -f "$T/common-helpers.sh.off" "$T/common-helpers.sh"
  ck "older-common-helpers-$flow" "rc=1 out= err=smart-compact: common-helpers.sh is older than smart-compact-common.sh" "rc=$rc out=$(cat "$T/out") err=$(cat "$T/err")"
done
# ... also one that lacks only the newest function this library needs (an earlier version deployed on its own)
for flow in planned forced; do
  cp "$T/common-helpers.sh" "$T/common-helpers.sh.off"; sed -i 's/^__progress_counts() {/__progress_counts_gone() {/' "$T/common-helpers.sh"
  printf '%s' '{"hook_event_name":"Stop","session_id":"s1"}' | "$BASH" "$T/hooks/smart-compact-$flow.sh" >"$T/out" 2>"$T/err"; rc=$?
  mv -f "$T/common-helpers.sh.off" "$T/common-helpers.sh"
  ck "older-common-helpers-newest-$flow" "rc=1 out= err=smart-compact: common-helpers.sh is older than smart-compact-common.sh" "rc=$rc out=$(cat "$T/out") err=$(cat "$T/err")"
done
# ... and one that lacks only the request account rule: it would take the pinned account for the one in use
for flow in planned forced; do
  cp "$T/common-helpers.sh" "$T/common-helpers.sh.off"; sed -i 's/^__request_account() {/__request_account_gone() {/' "$T/common-helpers.sh"
  printf '%s' '{"hook_event_name":"Stop","session_id":"s1"}' | "$BASH" "$T/hooks/smart-compact-$flow.sh" >"$T/out" 2>"$T/err"; rc=$?
  mv -f "$T/common-helpers.sh.off" "$T/common-helpers.sh"
  ck "older-common-helpers-request-account-$flow" "rc=1 out= err=smart-compact: common-helpers.sh is older than smart-compact-common.sh" "rc=$rc out=$(cat "$T/out") err=$(cat "$T/err")"
done
# ... and one whose state lacks only the newest field (marker_up): the hook would neither read nor write it back
for flow in planned forced; do
  cp "$T/common-helpers.sh" "$T/common-helpers.sh.off"; sed -i 's/ marker_up / /' "$T/common-helpers.sh"
  printf '%s' '{"hook_event_name":"Stop","session_id":"s1"}' | "$BASH" "$T/hooks/smart-compact-$flow.sh" >"$T/out" 2>"$T/err"; rc=$?
  mv -f "$T/common-helpers.sh.off" "$T/common-helpers.sh"
  ck "older-common-helpers-state-field-$flow" "rc=1 out= err=smart-compact: common-helpers.sh is older than smart-compact-common.sh" "rc=$rc out=$(cat "$T/out") err=$(cat "$T/err")"
done
# no jq: the Python fallback reads the same fields
mkdir -p "$T/nojq"
for b in bash dirname basename cat date mktemp mv rm mkdir flock sed awk head id python3 tr git cp sleep readlink; do
  p="$(command -v "$b")" && ln -sf "$p" "$T/nojq/$b"
done
ln -sf "$TESTS_DIR/fakes/tmux" "$T/nojq/tmux"; ln -sf "$TESTS_DIR/fakes/cswap" "$T/nojq/cswap"
iso_guard "$T/nojq" "$T/nojq"
set_state phase=continuing dirty=0 armed_key=ARMK armed_win=5h armed_resets=9
printf '%s' "{\"session_id\":\"sess1\",\"transcript_path\":\"$TP\",\"cwd\":\"$T/cwd\",\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"hi\"}" \
  | PATH="$T/nojq" "$T/nojq/bash" "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"
st_all "nojq-python" "phase=standby suppress=1 dirty=1"
# /smart-compact-pause is recognised without jq too (stopped pauses), and blocked
set_state phase=stopped dirty=0
printf '%s' "{\"session_id\":\"sess1\",\"transcript_path\":\"$TP\",\"cwd\":\"$T/cwd\",\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"/smart-compact-pause\"}" \
  | PATH="$T/nojq" "$T/nojq/bash" "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"
st_all "nojq-python-pause" "phase=paused pause=1 dirty=0"
ck "nojq-python-pause-block" "decision=block" "$(grep -o '"decision":"block"' "$T/out" | tr -d '"' | tr : =)"
# /smart-compact-resume too (paused goes back to stopped)
set_state phase=paused kind=planned pause=1 dirty=0
printf '%s' "{\"session_id\":\"sess1\",\"transcript_path\":\"$TP\",\"cwd\":\"$T/cwd\",\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"/smart-compact-resume\"}" \
  | PATH="$T/nojq" "$T/nojq/bash" "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"
st_all "nojq-python-resume" "phase=stopped pause=0 dirty=0"
ck "nojq-python-resume-block" "decision=block" "$(grep -o '"decision":"block"' "$T/out" | tr -d '"' | tr : =)"


# ---- PostToolUse ----
# A git repo with a progress file of four units; the cwd of these rows is the repo.
R="$T/repo"; mkdir -p "$R/docs" "$R/.problem-router/progress"
git -C "$R" init -q
RP="$(cd "$R" && pwd -P)"
PRG="$R/.problem-router/progress/own.tsv"; PRGP="$RP/.problem-router/progress/own.tsv"
RHIST="$SC_TMP_BASE/$(printf '%s' "$RP" | sed 's/[^A-Za-z0-9]/-/g')/smart-compact-unit-history"
R5=$((NOW + 9000)) R7=$((NOW + 90000))
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current"
PAUSE="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_PAUSE_TEXT"' _ "$T/hooks/smart-compact-planned.sh")"
CANCEL="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_CANCEL_TEXT"' _ "$T/hooks/smart-compact-planned.sh")"
SUB_PAUSE="$(txt SMART_COMPACT_SUBAGENT_PAUSE_TEXT)"
# units <n> [<file>]: the progress file with four units listed and the first <n> of them done (made once per <n>)
units() {
  local n="$1" i; local -a rows=('#9.1=todo' '#9.2=todo' '#9.3=todo' '#9.4=todo')
  if [ ! -f "$T/units-$n.tsv" ]; then
    for ((i = 1; i <= n; i++)); do rows+=("#9.$i=done: ok"); done
    prog "$T/units-$n.tsv" "${rows[@]}"
  fi
  cp "$T/units-$n.tsv" "${2:-$PRG}"
}
# seed <c5> [<done>]: history with one line of another progress file of KEY1 carrying c5 (budget
# (97-50)/c5 on 5h; '-' = unknown) and, with <done>, a line of our file at that count
seed() {
  mkdir -p "$(dirname "$RHIST")"
  printf '1\tL\t1\tKEY1\t10\t%s\t10\t%s\t0\t%s\t-\t1\t10\t%s\t1\t10\t%s\n' $R5 $R7 "$1" $R5 $R7 > "$RHIST"
  [ -z "${2:-}" ] || printf '2\t%s\t%s\tKEY1\t50\t%s\t20\t%s\t0\t-\t-\t%s\t50\t%s\t%s\t20\t%s\n' \
    "$PRGP" "$2" $R5 $R7 "$2" $R5 "$2" $R7 >> "$RHIST"
}
# hl <progress file>: history lines of that file; hlast <progress file> <field>: a field of its newest
hl() { awk -F'\t' -v l="$1" '$2 == l' "$RHIST" 2>/dev/null | wc -l | tr -d ' '; }
hlast() { awk -F'\t' -v l="$1" -v f="$2" '$2 == l { v = $f } END { print v }' "$RHIST" 2>/dev/null; }
# cfg <email>: the account the statusline reads, plus its usage hint (r5 r7 = $R5 $R7)
cfg() {
  printf '{"oauthAccount":{"emailAddress":"%s","organizationUuid":"org1"}}\n' "$1" > "$CLAUDE_CONFIG_DIR/.claude.json"
  printf '50 %s 20 %s\n' $R5 $R7 > "$HWAP_HINT_DIR/usage-$1-org1"
}
OBS_A="a@x.com-org1 $R5 $R7"
cfg a@x.com
# ptu <tool> <tool_input json> [jq args]: a PostToolUse from the repo
ptu() { local tool="$1" ti="$2"; shift 2; SEND_CWD="$R" send PostToolUse --arg tool_name "$tool" --argjson tool_input "$ti" "$@"; }
# wrote [<progress file>] [jq args]: the PostToolUse of a log.sh call on that file (the row itself is units' doing)
wrote() { ptu Bash "$(jq -cn --arg c "bash $LOG_SH '${1:-$PRG}' '#9.2' 'a step' 'a reason' 'tests/run' 'done: ok'" '{command: $c}')" "${@:2}"; }
read_any() { ptu Read '{"file_path":"/etc/hostname"}' "$@"; }
ctx() { jq -r '.hookSpecificOutput.additionalContext // empty' "$T/out" 2>/dev/null; }
export TMUX="$T/sock,1,0" TMUX_PANE=%3

# fast path: idle standby, no log.sh and no progress file named -> no lock, no helper
set_state phase=standby; : > "$FAKE_LOG"
read_any
ck "ptu-fast-no-calls" "" "$(cat "$FAKE_LOG")"
ck "ptu-fast-no-lock" "absent" "$([ -e "$SDIR/smart-compact-state.lock" ] && echo present || echo absent)"
no_stdout "ptu-fast-quiet"

# stopped + any tool call -> armed, unless the budget is high again (also from a subagent)
woken
read_any
st_all "ptu-stopped-armed" "phase=armed"
ck "ptu-stopped-told-again" "$PAUSE" "$(ctx)"
read_any
no_stdout "ptu-stopped-told-once"
woken
read_any --arg agent_id ag1
st_all "ptu-stopped-armed-subagent" "phase=armed pending_inject=pause"
no_stdout "ptu-stopped-subagent-quiet"
read_any
ck "ptu-stopped-subagent-told-later" "armed out=$PAUSE" "$(st phase) $(st pending_inject)out=$(ctx)"
# the unit written by the call that wakes it counts at once, and the agent is told again to stop
units 2; seed 40 1; woken progress="$PRGP" progress_done=1
wrote
ck "ptu-stopped-write" "armed 2 2 $PAUSE" "$(st phase) $(hlast "$PRGP" 3) $(st progress_done) $(ctx)"
# (a call without log.sh records nothing, but the budget, high again here, is weighed all the same)
units 2; seed 6 1; woken progress="$PRGP" progress_done=1
read_any
ck "ptu-stopped-read" "standby 1 1 $CANCEL" "$(st phase) $(hlast "$PRGP" 3) $(st progress_done) $(ctx)"
units 2; seed 6 1; woken progress="$PRGP" progress_done=1
wrote
ck "ptu-stopped-write-cancels" "standby 2 $CANCEL" "$(st phase) $(st progress_done) $(ctx)"
# (a budget of 3, between the two thresholds: the unit alone says nothing)
units 2; seed 13.4 1; woken progress="$PRGP" progress_done=1
wrote
ck "ptu-stopped-write-between" "armed 2 $PAUSE" "$(st phase) $(st progress_done) $(ctx)"
for row in "20 armed $PAUSE" "13.4 armed $PAUSE" "6 standby $CANCEL"; do
  read -r cost ph want <<< "$row"
  units 2; seed $cost 1; woken progress="$PRGP" progress_done=1
  wrote "$PRG" --arg agent_id ag1
  o="$(ctx)"
  read_any
  told=''; [ $ph != armed ] || told="$SUB_PAUSE"
  ck "ptu-stopped-write-subagent-$cost" "$ph 2 out=$told $want" "$(st phase) $(st progress_done) out=$o $(ctx)"
done
# every way a tool call leaves stopped (the budgets: above both thresholds, twice between them, at the lower one, unknown)
for turn in message bang; do for who in main sub; do for call in read log; do for b in 7 3 2 1 unknown; do
  units 2; case $b in 7) seed 6 1 ;; 3) seed 13.4 1 ;; 2) seed 20 1 ;; 1) seed 40 1 ;; *) rm -f "$RHIST" ;; esac
  if [ $turn = message ]; then woken progress="$PRGP" progress_done=1; else set_state phase=stopped progress="$PRGP" progress_done=1; fi
  by=(); [ $who = main ] || by=(--arg agent_id ag1)
  if [ $call = read ]; then read_any "${by[@]}"; else wrote "$PRG" "${by[@]}"; fi
  o="$(ctx)"
  if [ $who = sub ]; then o="${o:+(to the subagent) }"; read_any; o+="$(ctx)"; fi
  case "$turn:$call:$b" in
    *:7) want="standby $CANCEL" ;;
    message:*|*:log:1) want="armed $PAUSE" ;;
    *) want="armed " ;;
  esac
  case "$who:$call:$b" in sub:log:7) ;; sub:log:*) want="armed (to the subagent) ${want#armed }" ;; esac
  ck "ptu-leave-$turn-$who-$call-$b" "$want" "$(st phase) $o"
done; done; done; done
for turn in message bang; do for who in main sub; do for call in read log; do
  units 2; seed 40 1
  if [ $turn = message ]; then woken progress="$PRGP" progress_done=1; else set_state phase=stopped progress="$PRGP" progress_done=1; fi
  SEND_CWD="$R" send UserPromptSubmit --arg prompt "/smart-compact-skip"
  by=(); [ $who = main ] || by=(--arg agent_id ag1)
  if [ $call = read ]; then read_any "${by[@]}"; else wrote "$PRG" "${by[@]}"; fi
  o="$(ctx)"
  if [ $who = sub ]; then o="${o:+(to the subagent) }"; read_any; o+="$(ctx)"; fi
  ck "ptu-leave-skip-$turn-$who-$call" "standby 1 " "$(st phase) $(st skip) $o"
done; done; done
# (Esc runs no hook when it ends a turn: OTHER_TURN is the one after it)
units 2; seed 40 1; woken progress="$PRGP" progress_done=1
TURN=$OTHER_TURN read_any
ck "ptu-leave-esc" "armed " "$(st phase) $(ctx)"
# between this call's look at the phase and its lock, another call of the turn left stopped (and told the agent), or the
# user spoke. (`accounts` is asked only there; with log.sh, `current` is asked before)
for row in "armed read 20 armed" "armed log 20 armed" "armed log 40 armed $PAUSE" "armed read 6 standby $CANCEL" "paused read 6 paused" "paused log 6 paused"; do
  read -r ph call cost want <<< "$row"
  units 2; seed $cost 1; woken progress="$PRGP" progress_done=1
  export STUB_SIDE='[ "$1" = accounts ] && printf "phase='$ph'\nkind=planned\nwoken=\n" >> "'"$SDIR"'/smart-compact-state"; true'
  if [ $call = read ]; then read_any; else wrote; fi
  unset STUB_SIDE
  ck "ptu-leave-meanwhile-$ph-$call-$cost" "$want" "$(st phase)$([ ! -s "$T/out" ] || printf ' %s' "$(ctx)")"
done

# a file with no unit done counts nothing; the first completion is a baseline
rm -f "$RHIST"; units 0
set_state phase=standby
wrote
ck "ptu-no-done-no-history" "absent" "$([ -e "$RHIST" ] && echo present || echo absent)"
ck "ptu-no-done-stored" "$PRGP" "$(st progress)"
units 1
wrote
ck "ptu-first-baseline" "1 1 - -" "$(hl "$PRGP") $(hlast "$PRGP" 3) $(hlast "$PRGP" 10) $(hlast "$PRGP" 11)"
no_stdout "ptu-first-baseline-quiet"

# a completion with budget 1 -> armed + pause text
seed 40 1; units 2
set_state phase=standby
wrote
st_all "ptu-arm" "phase=armed armed_key=KEY1 armed_win=5h armed_resets=$R5 suppress=0 progress=$PRGP"
ck "ptu-arm-text" "$PAUSE" "$(ctx)"
ck "ptu-arm-json" "$(jq -cn --arg t "$PAUSE" '{hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: $t}}')" "$(cat "$T/out")"
ck "ptu-arm-obs" "$OBS_A" "$(st cheap_obs)"
ck "ptu-arm-recorded" "2" "$(hlast "$PRGP" 3)"
# the same without a backend -> stays standby
seed 40 1; units 2
set_state phase=standby
TMUX_PANE='' wrote
st_all "ptu-no-backend" "phase=standby"
no_stdout "ptu-no-backend-quiet"
ck "ptu-no-backend-recorded" "2" "$(hlast "$PRGP" 3)"

# Arming also needs the context to have reached SMART_COMPACT_MIN_CONTEXT (200000), read from
# the transcript: the sum of the last main-conversation assistant record's three input fields.
# Every other row has no transcript (TP does not exist), which counts as reached.
# tpa <in> <cache_read> <cache_create>: one assistant record; tp_put <records...>: TP holds them
tpa() { printf '{"type":"assistant","isSidechain":false,"message":{"model":"claude-fake","role":"assistant","usage":{"input_tokens":%s,"cache_read_input_tokens":%s,"cache_creation_input_tokens":%s,"output_tokens":5}}}' "$1" "$2" "$3"; }
tp_put() { mkdir -p "$(dirname "$TP")"; printf '%s\n' "$@" > "$TP"; }
# arm-below-threshold: budget 1 and a completed unit, but 199999 tokens -> stays standby, nothing said
seed 40 1; units 2
set_state phase=standby
tp_put "$(tpa 1 199372 626)"
wrote
st_all "arm-below-threshold" "phase=standby suppress=0"
no_stdout "arm-below-threshold-quiet"
ck "arm-below-threshold-recorded" "2" "$(hlast "$PRGP" 3)"
# arm-at-threshold: the same with 200000 -> armed, pause text
seed 40 1; units 2
set_state phase=standby
tp_put "$(tpa 2 199372 626)"
wrote
st_all "arm-at-threshold" "phase=armed armed_key=KEY1"
ck "arm-at-threshold-text" "$PAUSE" "$(ctx)"
# arm-after-boundary-none: nothing from the assistant since the last compact boundary -> below
seed 40 1; units 2
set_state phase=standby
tp_put "$(tpa 0 300000 0)" '{"type":"system","subtype":"compact_boundary"}' '{"type":"user","message":{"role":"user","content":"summary"}}'
wrote
st_all "arm-after-boundary-none" "phase=standby"
rm -f "$TP"

# files an older version left behind (ideal-compact-state, ideal-compact-history) are not read, written or deleted: the same events give the same result as without them
OLD_ST="$SDIR/ideal-compact-state"; OLD_HIST="$(dirname "$RHIST")/ideal-compact-history"
seed 40 1; units 2
set_state phase=standby
printf '%s\n' phase=stopped skip=1 suppress=1 dirty=9 progress=/old/own.tsv > "$OLD_ST"
printf '1\t/old/own.tsv\t1\tKEY1\t10\t1\t10\t1\t0\t99\t-\t0\t0\t0\t0\t0\t0\n' > "$OLD_HIST"
wrote
st_all "ptu-old-files-arm" "phase=armed armed_key=KEY1 armed_win=5h armed_resets=$R5 suppress=0 skip=0 progress=$PRGP"
ck "ptu-old-files-text" "$PAUSE" "$(ctx)"
ck "ptu-old-files-recorded" "2" "$(hlast "$PRGP" 3)"
ck "ptu-old-history-untouched" "1" "$(wc -l < "$OLD_HIST" | tr -d ' ')"
set_state phase=standby dirty=4
printf '%s\n' phase=stopped skip=1 suppress=1 dirty=9 progress=/old/own.tsv > "$OLD_ST"
old_sum="$(cksum < "$OLD_ST") $(cksum < "$OLD_HIST")"
send UserPromptSubmit --arg prompt "hello"
st_all "ptu-old-files-dirty" "phase=standby dirty=5 skip=0"
ck "ptu-old-files-untouched" "$old_sum" "$(cksum < "$OLD_ST") $(cksum < "$OLD_HIST")"
rm -f "$OLD_ST" "$OLD_HIST"
# smart-compact-history counts whole tasks, not units, so it is neither read nor written: reading it would arm both
# rows (budget 0, then 1)
OLD_HIST="$(dirname "$RHIST")/smart-compact-history"
seed 6 1; units 2; set_state phase=standby
for i in 1 2 3 4 5; do printf '%s\t/old/own.tsv\t%s\tKEY1\t10\t1\t10\t1\t0\t99\t99\t0\t0\t0\t0\t0\t0\n' $i $i; done > "$OLD_HIST"
old_sum="$(cksum < "$OLD_HIST")"
wrote
ck "ptu-task-history-ignored" "standby 2" "$(st phase) $(hlast "$PRGP" 3)"
seed 40 1; mv "$RHIST" "$OLD_HIST"; old_sum+=" $(cksum < "$OLD_HIST")"; set_state phase=standby
wrote
ck "ptu-task-history-only" "standby 1 -" "$(st phase) $(hl "$PRGP") $(hlast "$PRGP" 10)"
ck "ptu-task-history-untouched" "${old_sum#* * }" "$(cksum < "$OLD_HIST")"
rm -f "$OLD_HIST"

# armed: a key change re-evaluates on any tool call (the progress file is at its recorded count, so no completion)
units 2
seed 6 2; set_state phase=armed progress="$PRGP" armed_key=KEY1 armed_win=5h armed_resets=$R5 cheap_obs="$OBS_A"
cfg b@x.com
read_any
st_all "ptu-armed-cancel" "phase=standby suppress=0"
ck "ptu-armed-cancel-text" "$CANCEL" "$(ctx)"
ck "ptu-armed-cancel-rc" "0" "$RC"
seed 12 2; set_state phase=armed progress="$PRGP" armed_key=KEY1 armed_win=5h armed_resets=$R5 cheap_obs="$OBS_A"   # (97-50)/12 = 3: above ARM (1), not above CANCEL (4)
read_any
st_all "ptu-armed-mid" "phase=armed"
ck "ptu-armed-mid-obs" "b@x.com-org1 $R5 $R7" "$(st cheap_obs)"
no_stdout "ptu-armed-mid-quiet"
printf 'error:cswap_failed\n' > "$T/current"
seed 6 2; set_state phase=armed progress="$PRGP" armed_key=KEY1 armed_win=5h armed_resets=$R5 cheap_obs="$OBS_A"
read_any
st_all "ptu-armed-helper-error" "phase=armed"
no_stdout "ptu-armed-helper-error-quiet"
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current"
# unchanged observation: no evaluation even with a high budget
seed 6 2; set_state phase=armed progress="$PRGP" cheap_obs="b@x.com-org1 $R5 $R7"; : > "$FAKE_LOG"
read_any
st_all "ptu-armed-unchanged" "phase=armed"
no_stdout "ptu-armed-unchanged-quiet"
ck "ptu-armed-unchanged-no-helper" "" "$(cat "$FAKE_LOG")"
cfg a@x.com
# missing config: falls back to the helper's key and resets
mv "$CLAUDE_CONFIG_DIR/.claude.json" "$T/cfg.bak"
seed 9 2; set_state phase=armed progress="$PRGP" cheap_obs="$OBS_A"
read_any
ck "ptu-obs-fallback" "KEY1 $R5 $R7" "$(st cheap_obs)"
mv "$T/cfg.bak" "$CLAUDE_CONFIG_DIR/.claude.json"

# armed + completion with budget 1 -> pause again
seed 40 1; units 2
set_state phase=armed progress="$PRGP" armed_key=KEY1 armed_win=5h armed_resets=$R5 cheap_obs="$OBS_A"
wrote
st_all "ptu-rearm" "phase=armed"
ck "ptu-rearm-text" "$PAUSE" "$(ctx)"
# armed-stays-below: once armed, a smaller context (1000 tokens) neither cancels nor stops the
# flow, and the pause text still comes: the threshold is only for arming
seed 40 1; units 2
set_state phase=armed progress="$PRGP" armed_key=KEY1 armed_win=5h armed_resets=$R5 cheap_obs="$OBS_A"
tp_put "$(tpa 0 1000 0)"
wrote
st_all "armed-stays-below" "phase=armed"
ck "armed-stays-below-text" "$PAUSE" "$(ctx)"
rm -f "$TP"

# The thresholds are fixed, whatever the units left: a stop at a budget of 1 or under, a cancel above 4.
# work <done> <left>: the progress file with that many units done and left
work() {
  local i; local -a rows=()
  if [ ! -f "$T/work-$1-$2.tsv" ]; then
    for ((i = 1; i <= $1 + $2; i++)); do rows+=("#7.$i=todo"); done
    for ((i = 1; i <= $1; i++)); do rows+=("#7.$i=done: ok"); done
    prog "$T/work-$1-$2.tsv" "${rows[@]}"
  fi
  cp "$T/work-$1-$2.tsv" "$PRG"
}
# budget <n> [<done>]: seed, for a budget of <n>
budget() { seed "$(awk -v n="$1" 'BEGIN { printf "%.3f", 47 / (n + 0.5) }')" "${@:2}"; }
# finished <left> <budget> [<state>...]: a unit is completed, with that many left and that budget
finished() {
  work 2 "$1"; budget "$2" 1; set_state progress="$PRGP" progress_done=1 cheap_obs="$OBS_A" "${@:3}"
  wrote
}
said() { case "$(ctx)" in "$PAUSE") echo pause ;; "$CANCEL") echo cancel ;; '') echo nothing ;; *) echo other ;; esac; }
for row in "0 2 standby nothing" "0 3 standby nothing" "1 2 standby nothing" "2 3 standby nothing" "3 3 standby nothing" \
    "6 6 standby nothing" "6 7 standby nothing" "6 1 armed pause" "12 9 standby nothing" \
    "0 0 armed pause" "0 1 armed pause" "8 0 armed pause" "8 1 armed pause" "8 2 standby nothing"; do
  read -r l b want text <<< "$row"
  finished "$l" "$b"
  ck "ptu-left-$l-budget-$b" "$want $text" "$(st phase) $(said)"
done
tp_put "$(tpa 1 199372 626)"
finished 6 6
ck "ptu-left-small-context" "standby nothing" "$(st phase) $(said)"
finished 6 1
ck "ptu-left-small-context-budget-1" "standby nothing" "$(st phase) $(said)"
rm -f "$TP"
for row in "6 6 standby cancel" "6 7 standby cancel" "0 4 armed nothing" "0 5 standby cancel" "3 4 armed nothing" "5 5 standby cancel" \
    "8 1 armed pause" "8 2 armed nothing" "8 4 armed nothing" "8 5 standby cancel"; do
  read -r l b want text <<< "$row"
  finished "$l" "$b" phase=armed
  ck "ptu-armed-left-$l-budget-$b" "$want $text" "$(st phase) $(said)"
done
# never told to stop: neither the next tool call nor another account changes anything
finished 6 6; read_any
ck "ptu-never-told-next-call" "standby nothing" "$(st phase) $(said)"
cfg b@x.com; read_any
ck "ptu-never-told-weighed-again" "standby nothing $OBS_A" "$(st phase) $(said) $(st cheap_obs)"
cfg a@x.com
# told to stop, and the budget stays the same: neither the next tool call nor weighing it again (the account changed)
# cancels or repeats it
finished 6 1; read_any
ck "ptu-told-next-call" "armed nothing" "$(st phase) $(said)"
cfg b@x.com; read_any
ck "ptu-told-weighed-again" "armed nothing b@x.com-org1 $R5 $R7" "$(st phase) $(said) $(st cheap_obs)"
cfg a@x.com
# relisted <left> <budget> [<state>...]: a log.sh call that completes no unit, with that many left
relisted() {
  work 2 "$1"; budget "$2" 2; set_state progress="$PRGP" progress_done=2 cheap_obs="$OBS_A" "${@:3}"
  : > "$FAKE_LOG"; wrote
}
# listing units never stops the agent, and asks for no usage
for row in "6 6" "6 7" "1 3" "8 1" "6 0"; do
  read -r l b <<< "$row"
  relisted "$l" "$b"
  ck "ptu-listed-$l-budget-$b" "standby nothing calls=" "$(st phase) $(said) calls=$(cat "$FAKE_LOG")"
done
: > "$FAKE_LOG"; wrote
ck "ptu-listed-weighed-once" "standby" "$(st phase)$(cat "$FAKE_LOG")"
relisted 6 6 cheap_obs=
ck "ptu-listed-obs" "" "$(st cheap_obs)"
tp_put "$(tpa 1 199372 626)"
relisted 6 6
ck "ptu-listed-small-context" "standby nothing" "$(st phase) $(said)"
rm -f "$TP"
work 2 6; budget 6 2; set_state progress="$PRGP" progress_done=2
wrote "$PRG" --arg agent_id ag1
ck "ptu-listed-by-subagent" "standby  nothing" "$(st phase) $(st pending_inject) $(said)"
relisted 8 6 phase=armed
ck "ptu-listed-while-armed" "armed nothing calls=" "$(st phase) $(said) calls=$(cat "$FAKE_LOG")"
work 2 6; plog "$PRG" '#7.7' 'dropped: not needed'; plog "$PRG" '#7.8' 'dropped: not needed'
budget 5 2; set_state phase=armed progress="$PRGP" progress_done=2 cheap_obs="$OBS_A"
: > "$FAKE_LOG"; wrote
ck "ptu-dropped-while-armed" "armed nothing calls=" "$(st phase) $(said) calls=$(cat "$FAKE_LOG")"
# a unit dropped or sent back stops nothing either; a lower done count asks `current` for the history's new baseline only
for how in dropped todo; do
  work 2 3; budget 1 2; plog "$PRG" '#7.2' "$how: review"; set_state progress="$PRGP" progress_done=2 cheap_obs="$OBS_A"
  : > "$FAKE_LOG"; wrote
  ck "ptu-$how-budget-1" "standby nothing calls=helper current" "$(st phase) $(said) calls=$(cat "$FAKE_LOG")"
done
work 2 3; budget 1 2; plog "$PRG" '#7.4' "dropped: not needed"; set_state progress="$PRGP" progress_done=2 cheap_obs="$OBS_A"
: > "$FAKE_LOG"; wrote
ck "ptu-dropped-todo-budget-1" "standby nothing calls=" "$(st phase) $(said) calls=$(cat "$FAKE_LOG")"
# (moving to another file counts it, but completes nothing there)
work 2 6; cp "$PRG" "$R/.problem-router/progress/other.tsv"; budget 1 2
set_state progress="$RP/.problem-router/progress/other.tsv" progress_done=2
wrote
ck "ptu-listed-other-file" "standby $PRGP" "$(st phase) $(st progress)"
rm -f "$R/.problem-router/progress/other.tsv"
for row in "4 armed nothing" "5 standby cancel"; do
  read -r b want text <<< "$row"
  for f in "" "$T/gone/.problem-router/progress/own.tsv"; do
    budget "$b" 2; set_state phase=armed progress="$f" cheap_obs=old
    read_any
    ck "ptu-armed-no-file-budget-$b [${f:+gone}]" "$want $text" "$(st phase) $(said)"
  done
done

# standby + suppress
seed 40 1; units 2
set_state phase=standby suppress=1 suppress_key=KEY1 suppress_win=5h suppress_resets=$R5
wrote
st_all "ptu-suppress-kept" "phase=standby suppress=1"
no_stdout "ptu-suppress-kept-quiet"
seed 40 1; units 2
set_state phase=standby suppress=1 suppress_key=KEY1 suppress_win=5h suppress_resets=$((R5 - 2))
wrote
st_all "ptu-suppress-tolerance" "phase=standby suppress=1"
seed 40 1; units 2
set_state phase=standby suppress=1 suppress_key=KEY1 suppress_win=5h suppress_resets=$((R5 - 4))
wrote
st_all "ptu-suppress-reset-moved" "phase=armed suppress=0"
ck "ptu-suppress-reset-moved-text" "$PAUSE" "$(ctx)"
seed 40 1; units 2
set_state phase=standby suppress=1 suppress_key=OTHER suppress_win=5h suppress_resets=$R5
wrote
st_all "ptu-suppress-key-changed" "phase=armed suppress=0"
seed 40 1; units 2
set_state phase=standby suppress=1 armed_key=KEY1 armed_win=5h armed_resets=$R5
wrote
st_all "ptu-suppress-armed-fallback" "phase=standby suppress=1"
seed 40 1; units 2
set_state phase=standby suppress=1 armed_key=KEY1 armed_win=7d armed_resets=$((R7 + 10))
wrote
st_all "ptu-suppress-armed-fallback-moved" "phase=armed suppress=0"
seed 40 1; units 2
set_state phase=standby suppress=1
wrote
st_all "ptu-suppress-nothing-stored" "phase=standby suppress=1"
# standby with budget 5: suppress cleared, not armed
seed 9 1; units 2
set_state phase=standby suppress=1 suppress_key=OTHER suppress_win=5h suppress_resets=$R5
wrote
st_all "ptu-suppress-cleared-no-arm" "phase=standby suppress=0 suppress_key="
no_stdout "ptu-suppress-cleared-no-arm-quiet"

# two progress files of one repo are counted apart
OTHER="$R/.problem-router/progress/other.tsv"; OTHERP="$RP/.problem-router/progress/other.tsv"
units 1 "$OTHER"
seed - 3; set_state phase=standby
wrote "$OTHER"
units 2 "$OTHER"
wrote "$OTHER"
ck "ptu-other-file" "2 2 1" "$(hl "$OTHERP") $(hlast "$OTHERP" 3) $(hl "$PRGP")"
ck "ptu-other-file-stored" "$OTHERP" "$(st progress)"
SDIR2="$SC_TMP_BASE/-tmp-proj/sess2"; rm -rf "$SDIR2"
units 2; units 4 "$OTHER"; seed - 1; set_state phase=standby
wrote
jq -n --arg tp "$TP" --arg cwd "$R" --arg c "bash $LOG_SH '$OTHER' '#8.4' a b c done" \
  '{session_id: "sess2", transcript_path: $tp, cwd: $cwd, hook_event_name: "PostToolUse", tool_name: "Bash", tool_input: {command: $c}}' \
  | "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"
ck "ptu-two-sessions-own-files" "$PRGP 2 $OTHERP 4" \
  "$(st progress) $(st progress_done) $(sed -n 's/^progress=//p' "$SDIR2/smart-compact-state") $(sed -n 's/^progress_done=//p' "$SDIR2/smart-compact-state")"
ck "ptu-two-sessions-history" "2 4" "$(hlast "$PRGP" 3) $(hlast "$OTHERP" 3)"
rm -rf "$SDIR2"

# ---- which file a command writes ----
# found <row> <command> [<file, default ours>]: the file the session is on after that Bash call, none before it.
# OURS in the command stands for our file; the cwd is $FOUND_CWD, or the repo. $FOUND_ON: a file it is on before.
units 1; units 4 "$OTHER"
found() {
  rm -f "$RHIST"; set_state phase=standby progress="${FOUND_ON:-}"
  SEND_CWD="${FOUND_CWD:-$R}" send PostToolUse --arg tool_name Bash --argjson tool_input "$(jq -cn --arg c "${2//OURS/$PRG}" '{command: $c}')"
  ck "$1" "${3-$PRGP}" "$(st progress)"
}
ROW="'#9.1' 'a step' 'a reason' 'tests/run' 'done: ok'"
found "find-absolute" "bash $LOG_SH OURS $ROW"
found "find-relative" "bash $LOG_SH .problem-router/progress/own.tsv $ROW"
FOUND_CWD="$R/docs" found "find-relative-parent" "bash $LOG_SH ../.problem-router/progress/own.tsv $ROW"
FOUND_CWD="$R/docs" found "find-after-cd-cwd-followed" "cd docs && bash $LOG_SH ../.problem-router/progress/own.tsv $ROW"
FOUND_CWD="$T/cwd" found "find-after-cd" "cd '$R' && bash $LOG_SH .problem-router/progress/own.tsv $ROW"
FOUND_CWD="$T/cwd" found "find-after-cd-twice" "cd '$T'; cd repo/docs && bash $LOG_SH ../.problem-router/progress/own.tsv $ROW"
FOUND_CWD="$T/cwd" found "find-after-cd-variable" "MAIN='$R'; cd \"\$MAIN\" && bash $LOG_SH .problem-router/progress/own.tsv $ROW"
FOUND_CWD="$T/cwd" found "find-pwd-after-cd" "$(printf 'cd %s\nP=$PWD/progress/own.tsv\nbash %s "$P" %s' "$R/.problem-router" "$LOG_SH" "$ROW")"
found "find-pwd" "bash $LOG_SH \"\$PWD/.problem-router/progress/own.tsv\" $ROW"
found "find-pwd-before-cd" "P=\${PWD}/.problem-router/progress/own.tsv; cd /tmp; bash $LOG_SH \"\$P\" $ROW"
found "find-before-cd" "bash $LOG_SH .problem-router/progress/own.tsv $ROW; cd /tmp"
# the write went to the other directory, not to the file of the same name in the session's
found "find-after-cd-away-ignored" "cd /tmp && bash $LOG_SH .problem-router/progress/own.tsv $ROW" ""
found "find-after-cd-unknown-ignored" "cd \"\$(mktemp -d)\" && bash $LOG_SH .problem-router/progress/own.tsv $ROW" ""
found "find-variable" "$(printf 'LOG=OURS\nbash %s "$LOG" %s' "$LOG_SH" "$ROW")"
found "find-variable-both" "S='$LOG_SH'; LOG=\"OURS\"; bash \"\$S\" \"\${LOG}\" $ROW"
found "find-variable-directory" "MAIN='$R'; bash $LOG_SH \"\$MAIN/.problem-router/progress/own.tsv\" $ROW; tail $OTHER"
found "find-variable-both-directories" "D=${LOG_SH%/*} MAIN=$R; LOG=\${MAIN}/.problem-router/progress/own.tsv; bash \$D/log.sh \$LOG $ROW"
found "find-variable-command" "L='bash $LOG_SH OURS'; \$L $ROW"
found "find-variable-of-the-call" "THEIRS=$OTHER; LOG=OURS; tail \"\$THEIRS\"; bash $LOG_SH \"\$LOG\" $ROW"
found "find-variable-first-existing" "LOG=/gone/.problem-router/progress/own.tsv; LOG=OURS; bash $LOG_SH \"\$LOG\" $ROW"
found "find-variables-on-one-line" "$(printf 'LOG=OURS S=%s\nbash "$S" "$LOG" %s' "$LOG_SH" "$ROW")"
found "find-variables-script-first" "tail $OTHER; S=$LOG_SH LOG=OURS; bash \"\$S\" \"\$LOG\" $ROW"
found "find-variable-name-in-another" "L=$LOG_SH; LOG=OURS; bash \$L \$LOG $ROW"
found "find-script-with-blanks" "S='/a b/log.sh'; bash \"\$S\" OURS $ROW"
found "find-script-found" "S=\"\$(ls -d /nowhere/*/scripts/log.sh | head -n 1)\"; bash \"\$S\" OURS $ROW"
found "find-script-found-unquoted" "S=\$(find /nowhere -name log.sh | head -n 1); LOG=OURS; bash \$S \$LOG $ROW"
found "find-function" "log() { bash $LOG_SH \"\$LOG\" \"\$@\"; }; LOG=OURS; log $ROW; log $ROW"
found "find-function-multiline" "$(printf 'S=%s\nlog()\n{\n  if [ -n "$1" ]; then { bash "$S" "$LOG" "$@"; }; fi\n}\nLOG=OURS\nlog %s\n' "$LOG_SH" "$ROW")"
found "find-function-path-argument" "log() { local f=\"\$1\"; shift; bash $LOG_SH \"\$f\" \"\$@\"; }; log OURS $ROW; tail OURS"
found "find-function-directory-argument" "log() { bash $LOG_SH \"\$1\" a b c d done; }; MAIN='$R'; log \"\$MAIN/.problem-router/progress/own.tsv\""
found "find-function-all-arguments" "function log { bash $LOG_SH \"\$@\"; }; log OURS $ROW"
# two files the call may be writing: not guessed (on ours, it stays there: read-and-write below)
two_files=("argument|log() { local f=\"\$1\"; shift; bash $LOG_SH \"\$f\" \"\$@\"; }; log '$PRG' $ROW; tail $OTHER"
  "argument-after|tail $OTHER; log() { bash $LOG_SH \"\$1\" a b c d done; }; log '$PRG'"
  "loop-after|tail $OTHER; for f in '$PRG'; do bash $LOG_SH \"\$f\" $ROW; done"
  "variable-reused|log() { bash $LOG_SH \"\$LOG\" \"\$@\"; }; LOG='$PRG'; log $ROW; LOG=$OTHER; tail -n 3 \"\$LOG\""
  "variable-reused-after|log() { bash $LOG_SH \"\$LOG\" \"\$@\"; }; LOG=$OTHER; tail -n 3 \"\$LOG\"; LOG='$PRG'; log $ROW")
for f in "${two_files[@]}"; do found "find-two-files-ignored [${f%%|*}]" "${f#*|}" ""; done
found "find-two-files-ignored [unknown]" "tail $OTHER; log() { bash $LOG_SH \"\$1\" a b c d done; }; log \"\$(cat where)/.problem-router/progress/own.tsv\"" ""
FOUND_ON=/gone/.problem-router/progress/own.tsv found "find-function-argument-ours-gone" "log() { bash $LOG_SH \"\$1\" a b c d done; }; log OURS"
found "find-loop-variable" "for f in OURS; do bash $LOG_SH \"\$f\" $ROW; done"
found "find-loop-variable-copied" "for f in OURS; do P=\$f; bash $LOG_SH \"\$P\" $ROW; done"
found "find-loop" "for i in 1 2; do bash $LOG_SH OURS \"#9.\$i\" a b c 'done: \"ok\"' >/dev/null 2>&1; done"
found "find-sh-with-options" "sh -e -u $LOG_SH OURS $ROW"
found "find-script-quoted-directory" "P='${LOG_SH%/*}'; bash \"\$P\"/log.sh OURS $ROW"
found "find-script-variable-quoted-directory" "P='${LOG_SH%/*}'; L=\"\$P\"/log.sh; bash \"\$L\" OURS $ROW"
for w in if 'if !' elif while until time 'timeout 10' command env 'env A=b' 'A=b timeout 10' exec nohup 'rtk proxy' 'time timeout 10'; do
  found "find-after-word [$w]" "true; $w bash $LOG_SH OURS $ROW"
done
for w in /bin/bash zsh '/usr/bin/zsh -f' /bin/sh; do found "find-shell [$w]" "$w $LOG_SH OURS $ROW"; done
found "find-if-and-continuation" "$(printf 'if true; then bash %s \\\n  OURS \\\n  %s; fi' "$LOG_SH" "$ROW")"
found "find-bash-c" "bash -c 'LOG=OURS; bash $LOG_SH \"\$LOG\" a b c d done'"
found "find-text-with-shell-characters" "bash $LOG_SH OURS '#9.1' \"ran \`x\` (all; of > them)\" \"it's # fine\" 'a \"b' done"
found "find-after-heredoc" "$(printf "cat > brief.md <<'EOF'\ndon't: bash %s %s a b c d done\nEOF\nbash %s OURS %s" "$LOG_SH" "$OTHER" "$LOG_SH" "$ROW")"
found "find-after-heredoc-dashed-word" "$(printf "cat > brief.md <<'END-OF-FILE'\ndon't: bash %s %s a b c d done\nEND-OF-FILE\nbash %s OURS %s" "$LOG_SH" "$OTHER" "$LOG_SH" "$ROW")"
found "find-after-shift" "$(printf 'n=3; echo $((1<<n))\nbash %s OURS %s' "$LOG_SH" "$ROW")"
found "find-after-shift-parenthesis" "$(printf 'n=$((1 << (2)))\nbash %s OURS %s\n\nls' "$LOG_SH" "$ROW")"
found "find-after-heredoc-in-pattern" "$(printf "grep -c '<<E' x.sh\nbash %s OURS %s" "$LOG_SH" "$ROW")"
found "find-after-heredoc-in-text" "$(printf "echo 'write it with << EOF'\nbash %s OURS %s" "$LOG_SH" "$ROW")"
found "find-after-comment" "$(printf "# it's the last one\nbash %s OURS %s" "$LOG_SH" "$ROW")"
found "find-after-here-string" "$(printf 'cat <<< "one line" >/dev/null\nbash %s OURS %s' "$LOG_SH" "$ROW")"
found "find-long-word" "echo $(head -c 100000 /dev/zero | tr '\0' x) >/dev/null; bash $LOG_SH OURS $ROW"
found "find-before-reading-another" "bash $LOG_SH OURS $ROW; tail -n 5 $OTHER"
found "find-after-reading-another" "tail -n 5 $OTHER && bash $LOG_SH OURS $ROW"
found "find-last-write" "bash $LOG_SH $OTHER $ROW; bash $LOG_SH OURS $ROW"
found "find-next-to-another-log" "bash $LOG_SH OURS $ROW; bash $LOG_SH '$R/docs/decisions.tsv' $ROW"
SP="$T/a b/專案"; mkdir -p "$SP/.problem-router/progress"; SPF="$SP/.problem-router/progress/第 一組.tsv"
units 1 "$SPF"; SPP="$(cd "$SP" && pwd -P)/.problem-router/progress/第 一組.tsv"
found "find-blanks-single-quoted" "bash $LOG_SH '$SPF' $ROW" "$SPP"
found "find-blanks-double-quoted" "bash $LOG_SH \"$SPF\" $ROW" "$SPP"
found "find-blanks-escaped" "bash $LOG_SH ${SPF// /\\ } $ROW" "$SPP"
found "find-blanks-variable" "LOG=\"$SPF\"; bash $LOG_SH \"\$LOG\" $ROW" "$SPP"
set_state phase=standby
jq -cn --arg tp "$TP" --arg cwd "$R" --arg c "bash $LOG_SH '$SPF' $ROW" \
  '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "PostToolUse", tool_name: "Bash", tool_input: {command: $c}}' \
  | PATH="$T/nojq" "$T/nojq/bash" "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"
ck "find-blanks-without-jq" "$SPP" "$(st progress)"
AMP="$T/a&b\\c"; mkdir -p "$AMP/.problem-router/progress"; units 1 "$AMP/.problem-router/progress/own.tsv"
found "find-variable-directory-special" "MAIN='$AMP'; bash $LOG_SH \"\$MAIN/.problem-router/progress/own.tsv\" $ROW" "$(cd "$AMP" && pwd -P)/.problem-router/progress/own.tsv"
ln -s "$RP" "$HOME/repo"; ln -s "$PRGP" "$R/docs/link.tsv"
found "find-home" "LOG=~/repo/.problem-router/progress/own.tsv; bash $LOG_SH \"\$LOG\" $ROW"
found "find-home-variable" "bash $LOG_SH \"\$HOME/repo/.problem-router/progress/own.tsv\" $ROW"
found "find-linked-file" "bash $LOG_SH docs/link.tsv $ROW"

mkdir -p "$R/.problem-router/progress/deeper" "$R/my.problem-router/progress" "$R/progress"
for f in docs/own.tsv progress/own.tsv .problem-router/own.tsv .problem-router/progress/deeper/own.tsv \
    .problem-router/progress/own.tsv.bak .problem-router/progress/.tsv my.problem-router/progress/own.tsv; do
  units 1 "$R/$f"
  found "find-foreign-ignored [$f]" "bash $LOG_SH $R/$f $ROW" ""
  ck "find-foreign-no-history [$f]" "absent" "$([ -e "$RHIST" ] && echo present || echo absent)"
done
ln -s "$RP/docs/own.tsv" "$R/.problem-router/progress/away.tsv"
found "find-link-out-ignored" "bash $LOG_SH $R/.problem-router/progress/away.tsv $ROW" ""
found "find-missing-ignored" "bash $LOG_SH $R/.problem-router/progress/none.tsv $ROW" ""
found "find-other-script-ignored" "bash /x/mylog.sh OURS $ROW" ""
rm -rf "$R/.problem-router/progress/deeper" "$R/my.problem-router" "$R/progress" "$R/.problem-router/own.tsv" "$R/docs/"*.tsv \
  "$R/.problem-router/progress/own.tsv.bak" "$R/.problem-router/progress/.tsv" "$R/.problem-router/progress/away.tsv"

# ---- reading a file is not writing it ----
# The other group's file has more units done than any history line, and the budget is 1: taken for a completion it
# would be recorded and arm.
# reads <row> <tool> <tool_input json> [<the file a session on none is on after it>]: moving to that file completes
# nothing, so nothing is recorded or said there either
reads() {
  local own sum want
  for own in "$PRGP" ""; do
    units 2; units 4 "$OTHER"; seed 40 2; sum="$(cksum < "$RHIST")"
    set_state phase=standby progress="$own" progress_done="$([ -n "$own" ] && echo 2 || echo 0)"
    want="phase=standby progress=$own history=same out="
    [ -n "$own" ] || [ -z "${4:-}" ] || want="phase=standby progress=$4 history=same out="
    ptu "$2" "$3"
    ck "$1 [${own:+with our file}]" "$want" \
      "phase=$(st phase) progress=$(st progress) history=$([ "$(cksum < "$RHIST")" = "$sum" ] && echo same || echo changed) out=$(cat "$T/out")"
  done
}
cmd_json() { jq -cn --arg c "$1" '{command: $c}'; }
reads "read-tail" Bash "$(cmd_json "tail -n 5 '$OTHER'")"
reads "read-variable" Bash "$(cmd_json "LOG='$OTHER'; column -t \"\$LOG\" | tail")"
reads "read-tool" Read "$(jq -cn --arg f "$OTHER" '{file_path: $f}')"
reads "read-log-sh-and-file" Bash "$(cmd_json "cat $LOG_SH '$OTHER'")"
reads "read-script-in-variable" Bash "$(cmd_json "S='$LOG_SH'; cat \"\$S\" '$OTHER'")"
reads "read-grep-log-sh" Bash "$(cmd_json "grep -c log.sh '$OTHER' $LOG_SH '$OTHER'")"
reads "read-echoed-command" Bash "$(cmd_json "echo \"bash $LOG_SH $OTHER a b c d done\"")"
reads "read-commented-command" Bash "$(cmd_json "$(printf '# later; bash %s %s a b c d done\nls' "$LOG_SH" "$OTHER")")"
reads "read-heredoc-command" Bash "$(cmd_json "$(printf 'cat > brief.md <<EOF\nbash %s %s a b c d done\nEOF\n' "$LOG_SH" "$OTHER")")"
reads "read-unknown-write" Bash "$(cmd_json "bash $LOG_SH \"\$(cat where)\" a b c d done; tail '$OTHER'")"
reads "read-unknown-directory" Bash "$(cmd_json "ROOT=\"\$(git rev-parse --show-toplevel)\"; bash $LOG_SH \"\$ROOT/.problem-router/progress/own.tsv\" a b c d done; tail '$OTHER'")"
reads "read-heredoc-tabs" Bash "$(cmd_json "$(printf 'cat > brief.md <<-EOF\n\tbash %s %s a b c d done\n\tEOF\nls' "$LOG_SH" "$OTHER")")"
reads "read-heredoc-tab-in-body" Bash "$(cmd_json "$(printf 'cat > brief.md <<EOF\n\tEOF\nbash %s %s a b c d done\nEOF\nls' "$LOG_SH" "$OTHER")")"
reads "read-heredoc-dashed-word" Bash "$(cmd_json "$(printf "cat > brief.md <<'END-OF-FILE'\nbash %s %s a b c d done\nEND-OF-FILE" "$LOG_SH" "$OTHER")")"
reads "read-heredoc-after-shift" Bash "$(cmd_json "$(printf 'x=$((1<<3)); cat <<EOF>brief.md\nbash %s %s a b c d done\nEOF' "$LOG_SH" "$OTHER")")"
# a write whose file is ours or cannot be told, in a command that also reads the other group's
WR="a b c d done; tail -n 5 '$OTHER'"
own_forms=("quoted-directory|MAIN='$R'; bash $LOG_SH \"\$MAIN\"/.problem-router/progress/own.tsv $WR"
  "directory-of-directory|MAIN='$R'; D=\$MAIN/.problem-router/progress; F=\$D/own.tsv; bash $LOG_SH \"\$F\" $WR"
  "pwd|P=\$PWD/.problem-router/progress/own.tsv; bash $LOG_SH \"\$P\" $WR"
  "pwd-after-cd|cd '$R/.problem-router'; P=\$PWD/progress/own.tsv; bash $LOG_SH \"\$P\" $WR"
  "function-first|log() { bash $LOG_SH \"\$MAIN\"/.problem-router/progress/own.tsv \"\$@\"; }; MAIN='$R'; log $WR")
for f in "${own_forms[@]}"; do reads "read-other-write-${f%%|*}" Bash "$(cmd_json "${f#*|}")" "$PRGP"; done
reads "read-other-unknown-quoted-directory" Bash "$(cmd_json "MAIN=\"\$(git rev-parse --show-toplevel)\"; bash $LOG_SH \"\$MAIN\"/.problem-router/progress/own.tsv $WR")"
reads "read-other-unknown-variable" Bash "$(cmd_json "LOG=\$(ls -t x/*.tsv | head -n 1); bash $LOG_SH \"\$LOG\" $WR")"
reads "read-other-unknown-backquoted" Bash "$(cmd_json "LOG=\`cat where\`; bash $LOG_SH \"\$LOG\" $WR")"
reads "read-other-unknown-directory-of-directory" Bash "$(cmd_json "D=\$(cat where)/progress; F=\$D/own.tsv; bash $LOG_SH \"\$F\" $WR")"
reads "read-other-unknown-environment" Bash "$(cmd_json "LOG=\$GROUP_LOG; bash $LOG_SH \"\$LOG\" $WR")"
reads "read-other-environment" Bash "$(cmd_json "bash $LOG_SH \"\$GROUP_LOG\" $WR")"
reads "read-other-read-variable" Bash "$(cmd_json "read -r LOG < where; bash $LOG_SH \"\$LOG\" $WR")"
reads "read-other-unknown-pwd" Bash "$(cmd_json "cd \"\$(cat where)\"; P=\$PWD/progress/own.tsv; bash $LOG_SH \"\$P\" $WR")"
reads "read-other-unquoted-variable-before" Bash "$(cmd_json "grep -c \$X log.sh '$OTHER'")"
reads "read-agent-prompt" Agent "$(jq -cn --arg p "$(printf 'log each unit with:\nbash %s %s a b c d done' "$LOG_SH" "$OTHER")" '{description: "do it", prompt: $p}')"
reads "read-brief-written" Write "$(jq -cn --arg p "bash $LOG_SH $OTHER '#8.1' a b c done" '{file_path: "/tmp/brief.md", content: $p}')"
reads "read-file-edited" Edit "$(jq -cn --arg f "$OTHER" '{file_path: $f, old_string: "x", new_string: "y"}')"
# armed and stopped look at every tool call, one with no log.sh in it too
for phase in armed stopped; do
  for row in \
      "read-tail|Bash|$(cmd_json "tail -n 5 '$OTHER'")" \
      "read-cat|Bash|$(cmd_json "cat '$OTHER'")" \
      "read-variable|Bash|$(cmd_json "LOG='$OTHER'; column -t \"\$LOG\" | tail")" \
      "read-tool|Read|$(jq -cn --arg f "$OTHER" '{file_path: $f}')"; do
    IFS='|' read -r l tool ti <<< "$row"
    for own in "$PRGP" ""; do
      units 2; units 4 "$OTHER"; seed 40 2; sum="$(cksum < "$RHIST")"
      set_state phase="$phase" progress="$own" progress_done="$([ -n "$own" ] && echo 2)" \
        armed_key=KEY1 armed_win=5h armed_resets=$R5 cheap_obs="$OBS_A"
      ptu "$tool" "$ti"
      ck "$l-while-$phase [${own:+with our file}]" "progress=$own history=same" \
        "progress=$(st progress) history=$([ "$(cksum < "$RHIST")" = "$sum" ] && echo same || echo changed)"
    done
  done
done
units 2; units 4 "$OTHER"; seed 40 2
set_state phase=armed progress="$PRGP" progress_done=2 cheap_obs="$OBS_A"
ptu Bash "$(cmd_json "tail -n 5 '$OTHER'")"
st_all "read-armed" "phase=armed progress=$PRGP"
no_stdout "read-armed-quiet"
units 2; units 4 "$OTHER"; seed 40 1; set_state phase=standby progress="$PRGP" progress_done=1
ptu Bash "$(cmd_json "bash $LOG_SH '$PRG' $ROW; tail -n 5 '$OTHER'")"
ck "read-and-write" "armed $PRGP 2 0" "$(st phase) $(st progress) $(hlast "$PRGP" 3) $(hl "$OTHERP")"

# ---- a history with no line of our file ----
# It keeps SMART_COMPACT_HISTORY_PER_ACCOUNT lines per account for all files together, so ours can be dropped while the
# file still has done units. Only the call says then whether it completed one.
# dropped_history: 20 lines of other files, none of ours, for a budget of 1
dropped_history() {
  local i
  mkdir -p "$(dirname "$RHIST")"
  for i in $(seq 20); do
    printf '%s\tL%s\t1\tKEY1\t10\t%s\t10\t%s\t0\t31.333\t-\t1\t10\t%s\t1\t10\t%s\n' "$i" "$i" $R5 $R7 $R5 $R7
  done > "$RHIST"
}
# ran <command>: what the Bash tool does with it, then its PostToolUse
ran() { (cd "$R" && bash -c "$1") > /dev/null; : > "$FAKE_LOG"; ptu Bash "$(cmd_json "$1")"; }
# logrow <unit> <result>: the log.sh call that writes that row
logrow() { printf "bash %s '%s' '%s' 'a step' 'a reason' 'tests/run' '%s'" "$LOG_SH" "$PRG" "$1" "$2"; }
WRAP="log() { bash $LOG_SH '$PRG' \"\$@\"; }"
LOGARGS="'a step' 'a reason' 'tests/run'"
# two of four units are done; done_before is progress_done: empty until this session has counted the file
for done_before in "" 2; do
  for row in \
      "listed|standby nothing|$(logrow '#9.5' todo)" \
      "listed-in-a-loop|standby nothing|for u in '#9.5' '#9.6'; do bash $LOG_SH '$PRG' \"\$u\" $LOGARGS todo; done" \
      "listed-through-a-function|standby nothing|$WRAP; log '#9.5' $LOGARGS todo; log '#9.6' $LOGARGS todo" \
      "sent-back|standby nothing|$(logrow '#9.2' 'todo: a gap')" \
      "cancelled|standby nothing|$(logrow '#9.3' 'dropped: not needed')" \
      "done|armed pause|$(logrow '#9.3' 'done: ok')" \
      "done-then-listed|armed pause|$(logrow '#9.3' 'done: ok'); $(logrow '#9.5' todo)" \
      "done-through-a-function|armed pause|$WRAP; log '#9.3' $LOGARGS 'done: ok'" \
      "done-result-in-a-variable|armed pause|res='done: ok'; bash $LOG_SH '$PRG' '#9.3' $LOGARGS \"\$res\"" \
      "done-through-xargs|armed pause|echo '#9.3' | xargs -I{} bash $LOG_SH '$PRG' {} $LOGARGS 'done: ok'"; do
    IFS='|' read -r l want cmd <<< "$row"
    units 2; dropped_history; set_state phase=standby progress="$PRGP" progress_done="$done_before" cheap_obs="$OBS_A"
    ran "$cmd"
    ck "dropped-history-$l [${done_before:+counted}]" "$want" "$(st phase) $(said)"
  done
done
units 2; dropped_history; set_state phase=standby progress="$PRGP" cheap_obs="$OBS_A"
ran "$(logrow '#9.5' todo)"
ck "dropped-history-listed-baseline" "1 2 2 calls=helper current" \
  "$(hl "$PRGP") $(hlast "$PRGP" 3) $(st progress_done) calls=$(cat "$FAKE_LOG")"
ran "$(logrow '#9.6' todo)"
ck "dropped-history-listed-asks-once" "1 standby nothing calls=" "$(hl "$PRGP") $(st phase) $(said) calls=$(cat "$FAKE_LOG")"
# a unit sent back and done again counts, also when the line with the higher count is gone
units 3; dropped_history; set_state phase=standby progress="$PRGP" progress_done=3 cheap_obs="$OBS_A"
ran "$(logrow '#9.3' 'todo: a gap')"
ck "dropped-history-counted-sent-back" "standby nothing" "$(st phase) $(said)"
ran "$(logrow '#9.3' 'done: fixed')"
ck "dropped-history-counted-done-again" "armed pause" "$(st phase) $(said)"
# a file never recorded, with nothing done yet: its first done unit completes
prog "$PRG" '#9.1=todo'; dropped_history; set_state phase=standby progress="$PRGP" cheap_obs="$OBS_A"
ran "$(logrow '#9.2' todo)"
ck "dropped-history-new-file-listed" "standby nothing calls=" "$(st phase) $(said) calls=$(cat "$FAKE_LOG")"
ran "$(logrow '#9.1' 'done: ok')"
ck "dropped-history-new-file-done" "armed pause" "$(st phase) $(said)"
# $1 and the variable of a `for` never take a session off its file: what they stand for may not be in the command, and
# the other group's file is then the only one it names
W="tail -n 5 '$OTHER'; w() { bash $LOG_SH \"\$1\" a b c d done; }"
for f in "${own_forms[@]}" "${two_files[@]}" "environment|bash $LOG_SH \"\$GROUP_LOG\" $WR" \
    "argument-unknown|$W; LOG=\$(cat where); w \"\$LOG\"" "argument-environment|$W; w \"\$GROUP_LOG\"" \
    "loop-unknown|tail -n 5 '$OTHER'; for f in \"\$GROUP_LOG\"; do bash $LOG_SH \"\$f\" $ROW; done"; do
  units 2; units 4 "$OTHER"; seed 40 1; set_state phase=standby progress="$PRGP" progress_done=1
  ptu Bash "$(cmd_json "${f#*|}")"
  ck "read-and-write-${f%%|*}" "armed $PRGP 2 0" "$(st phase) $(st progress) $(hlast "$PRGP" 3) $(hl "$OTHERP")"
done
units 2; units 4 "$OTHER"; seed 40 1; set_state phase=standby progress="$PRGP" progress_done=1
ptu Bash "$(cmd_json "log() { bash $LOG_SH \"\$1\" \"\$2\" a b c d; }; tail -n 5 '$OTHER'; log '$PRG' '#9.2'")"
ck "ours-before-the-first-named" "armed $PRGP 2 0" "$(st phase) $(st progress) $(hlast "$PRGP" 3) $(hl "$OTHERP")"
units 2; seed 40 1; set_state phase=standby progress="$PRGP" progress_done=1
ptu Bash "$(cmd_json "bash $LOG_SH \"\$(cat where)\" $ROW")"
ck "unknown-write-recounts-ours" "armed 2" "$(st phase) $(hlast "$PRGP" 3)"
# our own file with a unit done that no call of ours has recorded (a background log.sh): reading it records nothing and
# says nothing, in standby and in armed, and the next command with log.sh in it records it, a call by its looks or not
for ph in standby armed; do
  for c in "xargs -a words bash $LOG_SH" 'bash "$(cat where)/log.sh"' 'grep -c log.sh'; do
    units 2; seed 40 1; set_state phase=$ph progress="$PRGP" progress_done=1 cheap_obs="$OBS_A"
    ptu Bash "$(cmd_json "$c '$PRG'")"
    ck "mention-ours-counted [$ph ${c%% *}]" "armed 2 2 $PAUSE" "$(st phase) $(hlast "$PRGP" 3) $(st progress_done) $(ctx)"
  done
  for c in tail Read "Read $LOG_SH"; do
    units 2; seed 40 1; set_state phase=$ph progress="$PRGP" progress_done=1 cheap_obs="$OBS_A"
    case "$c" in
      Read) ptu Read "$(jq -cn --arg f "$PRG" '{file_path: $f}')" ;;
      Read*) ptu Read "$(jq -cn --arg f "$LOG_SH" '{file_path: $f}')" ;;
      *) ptu Bash "$(cmd_json "$c '$PRG'")" ;;
    esac
    ck "read-ours-not-counted [$ph ${c%/*}]" "$ph 1 1 out=" "$(st phase) $(hlast "$PRGP" 3) $(st progress_done) out=$(cat "$T/out")"
  done
  wrote
  ck "read-ours-then-write [$ph]" "armed 2 2" "$(st phase) $(hlast "$PRGP" 3) $(st progress_done)"
  ck "read-ours-then-write-text [$ph]" "$PAUSE" "$(ctx)"
done
# armed and the account changed: a read still evaluates the budget anew, from the history of our file's repo (the cwd is
# another one), and records nothing
units 2; seed 6 1; set_state phase=armed progress="$PRGP" progress_done=1 cheap_obs="$OBS_A"
cfg b@x.com
SEND_CWD="$T/cwd" send PostToolUse --arg tool_name Bash --argjson tool_input "$(cmd_json "tail -n 3 '$PRG'")"
ck "read-ours-armed-account-changed" "standby 1 1" "$(st phase) $(hlast "$PRGP" 3) $(st progress_done)"
ck "read-ours-armed-account-changed-text" "$CANCEL" "$(ctx)"
cfg a@x.com
rm -f "$OTHER"

# the planned flow alone, so the programs the forced one runs are not seen
mkdir -p "$T/shim"
for c in awk git readlink cat jq; do
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$c" "$T/shim.log" "$(command -v "$c")" > "$T/shim/$c"
done
chmod +x "$T/shim/"*
planned_only() {
  : > "$T/shim.log"
  jq -cn --arg tp "$TP" --arg cwd "$R" --arg c "$1" \
    '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "PostToolUse", tool_name: "Bash", tool_input: {command: $c}}' \
    | PATH="$T/shim:$PATH" bash "$T/hooks/smart-compact-planned.sh" >"$T/out" 2>"$T/err"
}
units 2; seed 40 2; set_state phase=standby progress="$PRGP" progress_done=2
planned_only "ls -la; grep -rn progress . | head"
ck "ptu-fast-no-programs" "cat jq" "$(sort -u "$T/shim.log" | paste -sd' ')"   # (the hook's own reading of stdin)
fast="$(paste -sd' ' "$T/shim.log")"
planned_only "tail -n 3 '$PRG'"
ck "ptu-fast-reading-no-programs" "$fast" "$(paste -sd' ' "$T/shim.log")"
planned_only "bash $LOG_SH '$PRG' $ROW"
ck "ptu-fast-programs-seen" "awk cat git jq readlink" "$(sort -u "$T/shim.log" | paste -sd' ')"

# Claude working in a linked worktree (Claude Code puts them under .claude/worktrees/): the progress file stays in
# the main checkout, and its history is the repo's.
git -C "$R" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
WT="$R/.claude/worktrees/wt"; git -C "$R" worktree add -q "$WT" -b wt 2>/dev/null
mkdir -p "$WT/docs"
units 1; rm -f "$RHIST"; set_state phase=standby
SEND_CWD="$WT" send PostToolUse --arg tool_name Bash --argjson tool_input "$(cmd_json "bash $LOG_SH '$PRG' $ROW")"
ck "ptu-worktree-absolute" "$PRGP 1" "$(st progress) $(hl "$PRGP")"
set_state phase=standby
SEND_CWD="$WT" send PostToolUse --arg tool_name Bash --argjson tool_input "$(cmd_json "bash $LOG_SH ../../../.problem-router/progress/own.tsv $ROW")"
ck "ptu-worktree-relative" "$PRGP" "$(st progress)"
# a worktree's own docs/own.tsv is the project's, not a progress file
units 1 "$WT/docs/own.tsv"
set_state phase=standby
SEND_CWD="$WT" send PostToolUse --arg tool_name Bash --argjson tool_input "$(cmd_json "bash $LOG_SH docs/own.tsv $ROW")"
ck "ptu-worktree-foreign-ignored" "" "$(st progress)"
git -C "$R" worktree remove --force "$WT"; git -C "$R" branch -q -D wt

# the history is kept with the progress file's repo, whatever repo the session is in: the statusline reads it there
git init -q "$T/repo2"; R2HIST="$SC_TMP_BASE/$(cd "$T/repo2" && pwd -P | sed 's/[^A-Za-z0-9]/-/g')/smart-compact-unit-history"
units 1; rm -f "$RHIST"; set_state phase=standby
SEND_CWD="$T/repo2" send PostToolUse --arg tool_name Bash --argjson tool_input "$(cmd_json "bash $LOG_SH '$PRG' $ROW")"
ck "ptu-history-in-the-files-repo" "$PRGP 1 absent" "$(st progress) $(hl "$PRGP") $([ -e "$R2HIST" ] && echo present || echo absent)"

# second <command>: a subagent's Bash call for "$T/second.sh" to run once, its hook included, in the middle of another hook
second() {
  jq -cn --arg tp "$TP" --arg cwd "$R" --arg c "$1" \
    '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "PostToolUse", agent_id: "ag2", tool_name: "Bash", tool_input: {command: $c}}' > "$T/second.json"
  rm -rf "$T/second-ran"
}
cat > "$T/second.sh" <<SECOND
mkdir "$T/second-ran" 2>/dev/null || exit 0
{ bash -c "\$(jq -r .tool_input.command "$T/second.json")"; STUB_SIDE= "$T/hooks/smart-compact.sh" < "$T/second.json" > "$T/second.out"; } >/dev/null 2>&1
SECOND
IN_HELPER="[ \"\$1\" = current ] && bash '$T/second.sh'; true"
# (first on PATH: the second call runs when the hook is about to take the history's lock)
mkdir -p "$T/histbin"
printf '#!/bin/bash\ncase "$(readlink "/proc/self/fd/$1" 2>/dev/null)" in *unit-history.lock) bash "%s" ;; esac\nexec "%s" "$@"\n' \
  "$T/second.sh" "$(command -v flock)" > "$T/histbin/flock"
chmod +x "$T/histbin/flock"

# two subagents of one session finish a unit each: while the first one's helper answers, the second writes its unit
# and records both (56 %). The first records nothing older over it, so the next unit (59 %) cost 3, not 1.5
units 1; seed - 1; set_state phase=standby progress="$PRGP" progress_done=1
plog "$PRG" '#9.2' done
printf 'usage KEY1 56 %s 20 %s 95 98 120 3\n' $R5 $R7 > "$T/current"
second "bash $LOG_SH '$PRG' '#9.3' a b c done"
STUB_SIDE="$IN_HELPER" wrote "$PRG" --arg agent_id ag1
ck "ptu-two-at-once" "2 3 3" "$(hl "$PRGP") $(hlast "$PRGP" 3) $(st progress_done)"
printf 'usage KEY1 59 %s 20 %s 95 98 120 3\n' $R5 $R7 > "$T/current"
plog "$PRG" '#9.4' done; wrote
ck "ptu-two-at-once-next" "4 3" "$(hlast "$PRGP" 3) $(hlast "$PRGP" 10)"
printf 'usage KEY1 50 %s 20 %s 95 98 120 3\n' $R5 $R7 > "$T/current"

# the same, with the second one's call between the first one's last count and the history's lock
units 1; seed - 1; set_state phase=standby progress="$PRGP" progress_done=1
plog "$PRG" '#9.2' done
second "bash $LOG_SH '$PRG' '#9.3' a b c done"
PATH="$T/histbin:$PATH" wrote "$PRG" --arg agent_id ag1
ck "ptu-two-at-the-lock" "ran 2 3 3" "$([ -d "$T/second-ran" ] && echo ran) $(hl "$PRGP") $(hlast "$PRGP" 3) $(st progress_done)"
# and a second one that finished nothing, but counted the first one's unit
units 2; seed - 1; set_state phase=standby progress="$PRGP" progress_done=1
second "grep -c log.sh '$PRG'"
PATH="$T/histbin:$PATH" wrote "$PRG" --arg agent_id ag1
ck "ptu-one-at-the-lock-twice" "ran 2 2 2" "$([ -d "$T/second-ran" ] && echo ran) $(hl "$PRGP") $(hlast "$PRGP" 3) $(st progress_done)"
# a unit sent back while its completion is on the way: nothing completed, so nothing is recorded or said, and it
# counts when it is done again
for w in helper lock; do
  units 2; seed 40 1; set_state phase=standby progress="$PRGP" progress_done=1
  second "bash $LOG_SH '$PRG' '#9.2' a b c todo"
  if [ $w = helper ]; then STUB_SIDE="$IN_HELPER" wrote; else PATH="$T/histbin:$PATH" wrote; fi
  ck "ptu-sent-back [$w]" "ran standby 1 1 out=" "$([ -d "$T/second-ran" ] && echo ran) $(st phase) $(hlast "$PRGP" 3) $(st progress_done) out=$(cat "$T/out")"
  plog "$PRG" '#9.2' done; wrote
  ck "ptu-sent-back-done-again [$w]" "armed 2 2 $PAUSE" "$(st phase) $(hlast "$PRGP" 3) $(st progress_done) $(ctx)"
done

# a new file: nothing done yet and no line in the history. Listing its units counts 0, which is remembered without
# asking for usage, so its first done unit is counted however the call is spelled
new_file() {
  prog "$PRG" '#9.1=todo' '#9.2=todo'; budget 1; set_state phase=standby cheap_obs="$OBS_A"
  ran "$(logrow '#9.3' todo)"
}
new_file
ck "ptu-new-file-listed" "standby nothing 0 calls=" "$(st phase) $(said) $(st progress_done) calls=$(cat "$FAKE_LOG")"
ran "$WRAP; log '#9.1' $LOGARGS 'done: ok'; log '#9.4' $LOGARGS todo"
ck "ptu-new-file-done-then-listed-through-a-function" "armed pause" "$(st phase) $(said)"
new_file
ran "echo '#9.1' | xargs -I{} bash $LOG_SH '$PRG' {} $LOGARGS 'done: ok'; $(logrow '#9.4' todo)"
ck "ptu-new-file-done-then-listed-through-xargs" "armed pause" "$(st phase) $(said)"
# another subagent lists a unit and counts the file while the main agent's first completion is on its way: one of the
# two stops, and the main agent hears it on its next tool call at the latest
for w in helper lock; do
  new_file
  plog "$PRG" '#9.1' 'done: ok'
  second "bash $LOG_SH '$PRG' '#9.4' a b c todo"
  ti="$(cmd_json "$(logrow '#9.1' 'done: ok')")"
  if [ $w = helper ]; then STUB_SIDE="$IN_HELPER" ptu Bash "$ti"; else PATH="$T/histbin:$PATH" ptu Bash "$ti"; fi
  got="$([ -d "$T/second-ran" ] && echo ran) $(st phase)" now="$(ctx)"
  read_any
  ck "ptu-new-file-listed-meanwhile [$w]" "ran armed $PAUSE" "$got $now$(ctx)"
done
# the only done unit sent back by a session's first write: recorded when the history has the file, so it counts again
prog "$PRG" '#9.1=done: ok' '#9.2=todo'; budget 1 1; set_state phase=standby progress="$PRGP" cheap_obs="$OBS_A"
ran "$(logrow '#9.1' 'todo: a gap')"
ck "ptu-only-done-sent-back" "standby 0 0" "$(st phase) $(hlast "$PRGP" 3) $(st progress_done)"
ran "$(logrow '#9.1' 'done: fixed')"
ck "ptu-only-done-done-again" "armed pause" "$(st phase) $(said)"
for done_before in "" 1; do
  prog "$PRG" '#9.1=done: ok' '#9.2=todo'; dropped_history
  set_state phase=standby progress="$PRGP" progress_done="$done_before" cheap_obs="$OBS_A"
  ran "$(logrow '#9.1' 'todo: a gap')"
  ran "$(logrow '#9.1' 'done: fixed')"
  ck "dropped-history-only-done-done-again [${done_before:+counted}]" "armed pause" "$(st phase) $(said)"
done

# the session's first count of a file the history has no line of, while another subagent counts it too: that call
# has no count to compare either, so it records a baseline and says nothing
for w in helper lock; do
  for other in "listed|#9.5|ran armed pause" "sent-back|#9.3|ran standby nothing"; do
    IFS='|' read -r l unit want <<< "$other"
    units 2; dropped_history; set_state phase=standby cheap_obs="$OBS_A"
    plog "$PRG" '#9.3' 'done: ok'
    second "bash $LOG_SH '$PRG' '$unit' a b c todo"
    ti="$(cmd_json "$(logrow '#9.3' 'done: ok')")"
    if [ $w = helper ]; then STUB_SIDE="$IN_HELPER" ptu Bash "$ti"; else PATH="$T/histbin:$PATH" ptu Bash "$ti"; fi
    ck "dropped-history-$l-meanwhile [$w]" "$want" "$([ -d "$T/second-ran" ] && echo ran) $(st phase) $(said)"
  done
done

# one completion seen twice is recorded once; a lower count (a recreated file) is a baseline
seed - 1; units 2; set_state phase=standby
wrote
wrote
ck "ptu-seen-twice" "1" "$(awk -F'\t' -v l="$PRGP" '$2 == l && $3 == 2' "$RHIST" | wc -l | tr -d ' ')"
seed 40 2; units 1; set_state phase=standby progress="$PRGP"
wrote
ck "ptu-recreated-baseline" "1 - -" "$(hlast "$PRGP" 3) $(hlast "$PRGP" 10) $(hlast "$PRGP" 11)"
st_all "ptu-recreated-no-arm" "phase=standby"
no_stdout "ptu-recreated-quiet"

# a unit sent back for rework, then done again: the 6 is the pct since the lower count (50 to 56)
units 2; seed - 2; set_state phase=standby progress="$PRGP" progress_done=2
plog "$PRG" '#9.2' 'todo: review sent it back'
wrote; wrote
ck "ptu-sent-back-once" "2 1 - 1" "$(hl "$PRGP") $(hlast "$PRGP" 3) $(hlast "$PRGP" 10) $(st progress_done)"
st_all "ptu-sent-back-no-arm" "phase=standby"
no_stdout "ptu-sent-back-quiet"
printf 'usage KEY1 56 %s 20 %s 95 98 120 3\n' $R5 $R7 > "$T/current"
plog "$PRG" '#9.2' 'done: again'
wrote
ck "ptu-sent-back-done-again" "3 2 6 2" "$(hl "$PRGP") $(hlast "$PRGP" 3) $(hlast "$PRGP" 10) $(st progress_done)"
printf 'usage KEY1 50 %s 20 %s 95 98 120 3\n' $R5 $R7 > "$T/current"
# a session that has had no count to record yet (resumed, or just on this file) is not one that recorded 0: its first write
# sending the only done unit back is a new baseline, so the unit done again counts
for how in resumed other-file; do
  units 1; seed 40 1
  if [ $how = resumed ]; then
    set_state phase=standby progress="$PRGP" progress_done=1
    send SessionStart --arg source resume
  else
    set_state phase=standby progress=/elsewhere/own.tsv progress_done=1
  fi
  plog "$PRG" '#9.1' 'todo: review sent it back'
  wrote
  ck "ptu-first-write-sends-back [$how]" "standby 0 0 out=" "$(st phase) $(hlast "$PRGP" 3) $(st progress_done) out=$(cat "$T/out")"
  plog "$PRG" '#9.1' 'done: again'
  wrote
  ck "ptu-first-write-sends-back-done-again [$how]" "armed 1 1 $PAUSE" "$(st phase) $(hlast "$PRGP" 3) $(st progress_done) $(ctx)"
done
# the usage is asked once for that baseline, also when there is none to record it with
printf 'error:cswap_failed\n' > "$T/current"
units 1; seed - 1; set_state phase=standby
plog "$PRG" '#9.1' 'todo: review sent it back'
: > "$FAKE_LOG"; wrote
ck "ptu-first-write-sends-back-asks" "helper current 0" "$(grep -x 'helper current' "$FAKE_LOG") $(st progress_done)"
: > "$FAKE_LOG"; wrote
ck "ptu-first-write-sends-back-asks-once" "" "$(cat "$FAKE_LOG")"
printf 'usage KEY1 50 %s 20 %s 95 98 120 3\n' $R5 $R7 > "$T/current"
units 2; seed 40 2; set_state phase=standby progress="$PRGP" progress_done=2
plog "$PRG" start 'done reading'; plog "$PRG" decision done; plog "$PRG" '#10.1' todo; plog "$PRG" '#9.4' 'dropped: not needed'
wrote
ck "ptu-other-rows-no-completion" "standby 1 2" "$(st phase) $(hl "$PRGP") $(st progress_done)"
no_stdout "ptu-other-rows-quiet"

# dirty: the record carries it (a baseline) and the state's dirty drops by it
for d in 0 1; do
  mkdir -p "$(dirname "$RHIST")"
  printf '2\t%s\t1\tKEY1\t40\t%s\t20\t%s\t0\t-\t-\t1\t40\t%s\t1\t20\t%s\n' "$PRGP" $R5 $R7 $R5 $R7 > "$RHIST"
  units 2; set_state phase=standby dirty=$d
  wrote
  ck "ptu-dirty-$d" "$d $([ "$d" = 0 ] && echo 10 || echo -) 0" "$(hlast "$PRGP" 9) $(hlast "$PRGP" 10) $(st dirty)"
done

# switching groups: when this session's last recorded completion was in another
# progress file, the completion is a baseline, so the usage of the other group's units
# done in between is not charged to this one. Same file (or none yet): counted.
PRG2P="$RP/.problem-router/progress/other.tsv"
for last in other same none; do
  case "$last" in other) dl="$PRG2P" ;; same) dl="$PRGP" ;; none) dl='' ;; esac
  mkdir -p "$(dirname "$RHIST")"
  printf '2\t%s\t1\tKEY1\t40\t%s\t20\t%s\t0\t-\t-\t1\t40\t%s\t1\t20\t%s\n' "$PRGP" $R5 $R7 $R5 $R7 > "$RHIST"
  units 2; set_state phase=standby dirty=0 last_record_progress="$dl"
  wrote
  ck "ptu-switch-$last" "$([ "$last" = other ] && echo - || echo 10) 0 $PRGP 0" \
    "$(hlast "$PRGP" 10) $(hlast "$PRGP" 9) $(st last_record_progress) $(st dirty)"
done

# an overdue stopped expires, at a late message or at a tool call that no message started, and its suppress keeps a
# budget of 1 from arming
for by in message call; do
  seed 40 1; units 2
  set_state phase=stopped phase_at=$(( $(date +%s) - 81 )) armed_key=KEY1 armed_win=5h armed_resets=$R5
  [ $by = call ] || send UserPromptSubmit --arg prompt "$PEER_MESSAGE"
  wrote
  st_all "ptu-ttl-stopped-suppressed-$by" "phase=standby suppress=1 suppress_key=KEY1"
  no_stdout "ptu-ttl-stopped-quiet-$by"
done
# the message came in time, and only the turn it started went past the 80 s: nothing expires
seed 40 1; units 2
woken armed_key=KEY1 armed_win=5h armed_resets=$R5; aged 81
wrote
ck "ptu-stopped-long-turn" "armed 0 $PAUSE" "$(st phase) $(st suppress) $(ctx)"
seed 40 1; units 2
woken armed_key=KEY1 armed_win=5h armed_resets=$R5; aged 81
TURN=$OTHER_TURN wrote
st_all "ptu-stopped-esc-timed-out" "phase=standby suppress=1 suppress_key=KEY1"
no_stdout "ptu-stopped-esc-timed-out-quiet"

# armed, observation changed, backend gone -> standby + cancel
units 2; seed 40 2; set_state phase=armed progress="$PRGP" armed_key=KEY1 armed_win=5h armed_resets=$R5 cheap_obs=old
TMUX_PANE='' read_any
st_all "ptu-backend-gone" "phase=standby suppress=0"
ck "ptu-backend-gone-text" "$CANCEL" "$(ctx)"

# subagent calls: completions count, the subagent is told to stop, and the main agent's text is queued
seed 40 1; units 2; set_state phase=standby progress="$PRGP"
wrote "$PRG" --arg agent_id ag1
ck "ptu-sub-told" "$SUB_PAUSE" "$(ctx)"
st_all "ptu-sub-armed" "phase=armed pending_inject=pause cheap_obs="
ck "ptu-sub-recorded" "2" "$(hlast "$PRGP" 3)"
read_any
ck "ptu-sub-delivered" "$PAUSE" "$(ctx)"
st_all "ptu-sub-delivered-cleared" "phase=armed pending_inject="
# an ordinary prompt while armed keeps the queued pause text: the next tool call (a plain Read) still delivers it
set_state phase=armed pending_inject=pause
send UserPromptSubmit --arg prompt "do something else"
read_any
ck "prompt-armed-then-tool" "$PAUSE" "$(ctx)"
st_all "prompt-armed-then-tool-state" "phase=armed pending_inject="
seed 6 1; units 2; set_state phase=armed progress="$PRGP" cheap_obs="$OBS_A"
wrote "$PRG" --arg agent_id ag1
no_stdout "ptu-sub-cancel-quiet"
st_all "ptu-sub-cancel-queued" "phase=standby pending_inject=cancel"
read_any
ck "ptu-sub-cancel-delivered" "$CANCEL" "$(ctx)"
st_all "ptu-sub-cancel-cleared" "phase=standby pending_inject="
# a subagent never runs the observation re-evaluation
units 2; seed 6 2; set_state phase=armed progress="$PRGP" cheap_obs=old
read_any --arg agent_id ag1
st_all "ptu-sub-no-obs-eval" "phase=armed cheap_obs=old"
no_stdout "ptu-sub-no-obs-eval-quiet"
# a queued injection that no longer fits the phase is dropped
set_state phase=standby pending_inject=pause
read_any
no_stdout "ptu-pending-dropped"
st_all "ptu-pending-dropped-cleared" "phase=standby pending_inject="
# A subagent that finishes a unit while the flow is armed is told itself; the main agent is waiting for it.
# call <command> [jq args]: a subagent's Bash call, its log.sh rows already written
call() { ptu Bash "$(cmd_json "$1")" --arg agent_id ag1 "${@:2}"; }
# row <unit> <result>: the command that appends this row
row() { printf "bash %s '%s' '%s' 'a step' 'a reason' 'tests/run' '%s'" "$LOG_SH" "$PRG" "$1" "$2"; }
# logged <unit> <result>: a subagent appends that row and its PostToolUse follows
logged() { plog "$PRG" "$1" "$2"; call "$(row "$1" "$2")"; }
# at_work [<phase>] [<c5>] [<done>]: <done> units done and recorded, on that phase and budget (13.4: 3, between the
# thresholds; 40: 1; 6: 7; 20: 2)
at_work() {
  units "${3:-1}"; seed "${2:-13.4}" "${3:-1}"
  set_state phase="${1:-armed}" progress="$PRGP" progress_done="${3:-1}" armed_key=KEY1 armed_win=5h armed_resets=$R5 cheap_obs="$OBS_A"
  : > "$FAKE_LOG"
}
told() { ck "$1" "$2 $3" "$(st phase) $(ctx)"; }
at_work
logged '#9.2' 'done: ok'
told sub-told-between armed "$SUB_PAUSE"
ck "sub-told-between-event" "PostToolUse" "$(jq -r .hookSpecificOutput.hookEventName "$T/out")"
st_all "sub-told-between-main-told-before" "pending_inject="
at_work armed 40
logged '#9.2' 'done: ok'
told sub-told-at-the-threshold armed "$SUB_PAUSE"
st_all "sub-told-at-the-threshold-main" "pending_inject=pause"
at_work; rm -f "$RHIST"
logged '#9.2' 'done: ok'
told sub-told-budget-unknown armed "$SUB_PAUSE"
at_work stopped
logged '#9.2' 'done: ok'
told sub-told-main-stopped armed "$SUB_PAUSE"
at_work armed 6
logged '#9.2' 'done: ok'
told sub-budget-recovered standby ""
at_work standby 20
logged '#9.2' 'done: ok'
told sub-not-armed-budget-2 standby ""
at_work standby 40
tp_put "$(tpa 1 199372 626)"
logged '#9.2' 'done: ok'
told sub-small-context standby ""
rm -f "$TP"
at_work standby 40; set_state skip=1 skip_key=KEY1 skip_win=5h skip_resets=$R5
logged '#9.2' 'done: ok'
told sub-skipped standby ""
at_work paused
logged '#9.2' 'done: ok'
told sub-paused paused ""
at_work
plog "$PRG" '#9.2' done
ptu Bash "$(cmd_json "$(row '#9.2' done)")"
told main-unit-no-subagent-text armed ""

# Only the call that marked a unit done is told. Each row here also has #9.2 done and not yet recorded, as when
# another subagent has just written it: the counts alone would tell these calls too
unrecorded() { at_work "$@"; plog "$PRG" '#9.2' done; }
unrecorded; logged '#9.3' todo
told sub-todo-row armed ""
unrecorded; logged '#9.3' 'dropped: not needed'
told sub-dropped-row armed ""
unrecorded; plog "$PRG" start started; call "$(row start started)"
told sub-start-row armed ""
unrecorded; logged review 'done: no findings'
told sub-decision-row armed ""
unrecorded; logged '#9.1' 'done: again'
told sub-done-logged-again armed ""
unrecorded; call "false && $(row '#9.7' done) || true"
told sub-done-never-written armed ""
unrecorded; read_any --arg agent_id ag1
told sub-read armed ""
unrecorded; call "tail -n 3 '$PRG'"
told sub-tail armed ""
unrecorded; call "cat '$LOG_SH' '$PRG'"
told sub-reads-log-sh armed ""
unrecorded; logged '#9.3' 'done-ish'
told sub-other-word armed ""
# ... and the call that did is told when the counts show nothing new, another call having recorded its unit
recorded() { at_work armed 13.4 2; }
recorded; call "$(row '#9.2' 'done: ok')"
told sub-recorded-by-another armed "$SUB_PAUSE"
recorded; call "$(row '#9.2' 'done: ok') 2>&1 | tail -n 1"
told sub-redirected armed "$SUB_PAUSE"
recorded; call "cd '$R' && $(row '#9.2' done); echo logged"
told sub-then-more armed "$SUB_PAUSE"
recorded; call "$(row '#9.2' done) && $(row '#9.3' todo)"
told sub-done-and-todo armed "$SUB_PAUSE"
recorded; call "for i in 2; do bash $LOG_SH '$PRG' \"#9.\$i\" a b c done; done"
told sub-unit-in-variable armed "$SUB_PAUSE"
recorded; call "bash $LOG_SH '$PRG' '#9.2' 'say \"hi\"; (twice)' \"it's | fine\" \\
  'ran \`tests/run\`' 'done: ok'"
told sub-quoted-cells armed "$SUB_PAUSE"
recorded; call "bash $LOG_SH '$PRG' '#9.3' a b c \"\$r\""
told sub-result-in-variable-nothing-new armed ""
# ... with the unit plain in the text, that unit's own rows tell, whatever the counts show
recorded; call "r=done; bash $LOG_SH '$PRG' '#9.2' a b c \"\$r\""
told sub-result-in-variable-recorded-by-another armed "$SUB_PAUSE"
unrecorded; plog "$PRG" '#9.3' todo; call "r=todo; bash $LOG_SH '$PRG' '#9.3' a b c \"\$r\""
told sub-result-in-variable-other-unit armed ""
# (the shell takes the backslash off an unquoted word)
recorded; call "bash $LOG_SH '$PRG' \\#9.2 a b c done"
told sub-unit-backslashed armed "$SUB_PAUSE"
# a result the text does not tell: told by the counts
for form in "\"\$r\"" "\"\$(cat <<'CELL'
done: ok
CELL
)\""; do
  unrecorded; call "r=done; bash $LOG_SH '$PRG' '#9.2' a b c $form"
  told "sub-result-unsure [${form:0:4}]" armed "$SUB_PAUSE"
done
unrecorded; call "note() { bash $LOG_SH '$PRG' \"\$@\"; }; note '#9.2' a b c done"
told sub-wrapped-call armed "$SUB_PAUSE"
unrecorded; call "bash $LOG_SH '$PRG' '#9.2' \"\$(echo \"a b\")\" b c done"
told sub-nested-quotes armed "$SUB_PAUSE"

# two subagents finishing a unit at almost the same moment are both told: the second runs while the first one's
# helper answers, or between its last count and the history's lock
second_ctx() { jq -r '.hookSpecificOutput.additionalContext // empty' "$T/second.out" 2>/dev/null; }
for phase in armed standby; do for w in helper lock; do
  at_work $phase $([ $phase = armed ] && echo 13.4 || echo 40)
  rm -f "$T/second.out"; plog "$PRG" '#9.2' done
  second "bash $LOG_SH '$PRG' '#9.3' a b c done"
  if [ $w = helper ]; then STUB_SIDE="$IN_HELPER" call "$(row '#9.2' done)"; else PATH="$T/histbin:$PATH" call "$(row '#9.2' done)"; fi
  ck "sub-two-$phase [$w]" "ran armed $SUB_PAUSE|$SUB_PAUSE" "$([ -d "$T/second-ran" ] && echo ran) $(st phase) $(ctx)|$(second_ctx)"
done; done
at_work
rm -f "$T/second.out"; plog "$PRG" '#9.2' done
second "grep -c log.sh '$PRG'"
PATH="$T/histbin:$PATH" call "$(row '#9.2' done)"
ck "sub-two-one-only-reads" "ran $SUB_PAUSE|" "$([ -d "$T/second-ran" ] && echo ran) $(ctx)|$(second_ctx)"

# The main agent waiting for its subagents makes no tool call: what wakes it carries the queued text, once
NOTIFY='<task-notification><task-id>ag1</task-id></task-notification>'
AGENT_MSG=$'<agent-message from="ag1">\n[Subagent hand-back] stopped after #9.2'
for m in "$PEER_MESSAGE" "$PEER_NOTICE" "$NOTIFY" "$AGENT_MSG"; do
  at_work standby 40; logged '#9.2' 'done: ok'
  send UserPromptSubmit --arg prompt "$m"
  ck "handback-pause [${m:0:14}]" "UserPromptSubmit $PAUSE|" "$(jq -r .hookSpecificOutput.hookEventName "$T/out") $(ctx)|$(st pending_inject)"
  read_any
  ck "handback-pause-once [${m:0:14}]" "armed " "$(st phase) $(ctx)"
done
at_work armed 6; logged '#9.2' 'done: ok'
send UserPromptSubmit --arg prompt "$AGENT_MSG"
ck "handback-cancel" "standby $CANCEL|" "$(st phase) $(ctx)|$(st pending_inject)"
send UserPromptSubmit --arg prompt "$AGENT_MSG"
no_stdout "handback-cancel-once"
set_state phase=armed progress="$PRGP" pending_inject=cancel
send UserPromptSubmit --arg prompt "$AGENT_MSG"
no_stdout "handback-unfit-quiet"
st_all "handback-unfit-dropped" "phase=armed pending_inject="
at_work; send UserPromptSubmit --arg prompt "$AGENT_MSG"
no_stdout "handback-nothing-queued"

# no jq: the account key comes from the Python fallback
units 2; seed 9 2; set_state phase=armed progress="$PRGP" cheap_obs=old
printf '%s' "{\"session_id\":\"sess1\",\"transcript_path\":\"$TP\",\"cwd\":\"$R\",\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"Read\",\"tool_input\":{\"file_path\":\"/etc/hostname\"}}" \
  | PATH="$T/nojq" "$T/nojq/bash" "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"
ck "ptu-nojq-obs" "$OBS_A" "$(st cheap_obs)"
# an unrecorded completion (current not `usage`) is evaluated once, not on every call
for cl in "lastgood 0 50 $R5 20 $R7" "error:cswap_failed"; do
  printf '%s\n' "$cl" > "$T/current"
  units 2; seed - 1
  set_state phase=armed progress="$PRGP" cheap_obs="$OBS_A"
  wrote
  ck "ptu-skipped-once-done [${cl%% *}]" "1 2" "$(hl "$PRGP") $(st progress_done)"
  : > "$FAKE_LOG"
  read_any; wrote
  ck "ptu-skipped-once-no-helper [${cl%% *}]" "" "$(cat "$FAKE_LOG")"
done
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current"
# another progress file starts its remembered count over
units 2; seed - 1
set_state phase=standby progress=/elsewhere/own.tsv progress_done=5
wrote
ck "ptu-file-change-resets-done" "2 2" "$(hlast "$PRGP" 3) $(st progress_done)"
# standby with no completion never builds the observation (no helper fallback)
mv "$CLAUDE_CONFIG_DIR/.claude.json" "$T/cfg.bak"
units 2; seed - 2; set_state phase=standby progress="$PRGP" progress_done=2; : > "$FAKE_LOG"
wrote
ck "ptu-standby-no-obs" "" "$(cat "$FAKE_LOG")"
mv "$T/cfg.bak" "$CLAUDE_CONFIG_DIR/.claude.json"

# ---- Stop: marker + quiet ----
MARK='[[STOP_FOR_COMPACT]]'
# stop <message> [jq args]: a Stop with both quiet lists present and empty
stop() { local m="$1"; shift; send Stop --arg last_assistant_message "$m" --argjson background_tasks '[]' --argjson session_crons '[]' "$@"; }
set_state phase=armed
stop $'OK\n'"$MARK"
st_all "stop-armed-marker" "phase=stopped"
no_stdout "stop-quiet"
set_state phase=armed
stop $'OK\n'"$MARK"$'   \n\n \n'
st_all "stop-marker-trailing-blank" "phase=stopped"
set_state phase=armed
stop "$MARK"
st_all "stop-marker-only" "phase=stopped"
set_state phase=armed
stop $'OK\n  '"$MARK"$'\t\r\n'
st_all "stop-marker-trim" "phase=stopped"
set_state phase=armed
stop $'OK\n'"$MARK"$'\nand then some'
st_all "stop-marker-then-text" "phase=armed"
set_state phase=armed
stop "see $MARK"
st_all "stop-marker-inline" "phase=armed"
set_state phase=armed
stop "done"
st_all "stop-no-marker" "phase=armed"
set_state phase=armed
send Stop --arg last_assistant_message "$MARK" --argjson session_crons '[]'
st_all "stop-bg-missing" "phase=armed"
set_state phase=armed
send Stop --arg last_assistant_message "$MARK" --argjson background_tasks '[]'
st_all "stop-crons-missing" "phase=armed"
set_state phase=armed
send Stop --arg last_assistant_message "$MARK" --argjson background_tasks '[]' --argjson session_crons '[{"id":"c1"}]'
st_all "stop-crons-nonempty" "phase=armed"
set_state phase=armed
send Stop --arg last_assistant_message "$MARK" --argjson background_tasks '[{"id":"a1","type":"subagent","status":"running"}]' --argjson session_crons '[]'
st_all "stop-bg-running" "phase=armed"
set_state phase=armed
send Stop --arg last_assistant_message "$MARK" --argjson background_tasks null --argjson session_crons '[]'
st_all "stop-bg-null" "phase=armed"
set_state phase=armed
send Stop --argjson background_tasks '[]' --argjson session_crons '[]'
st_all "stop-no-message" "phase=armed"
# stopped + marker again: still stopped, phase_at refreshed
# (the old time comes from the clock now, not from NOW at the start of the file)
OLD_AT=$(( $(date +%s) - 50 ))
set_state phase=stopped phase_at=$OLD_AT
stop "$MARK"
ck "stop-stopped-marker" "stopped" "$(st phase)"
[ "$(st phase_at)" -gt "$OLD_AT" ] && pass "stop-stopped-phase-at" ok || bad "stop-stopped-phase-at" "refreshed" "$(st phase_at)"
# ... and after a message without the marker too
woken; aged 50; OLD_AT="$(st phase_at)"
stop "carry on"
st_all "stop-stopped-no-marker" "phase=stopped"
[ "$(st phase_at)" -gt "$OLD_AT" ] && pass "stop-stopped-no-marker-phase-at" ok || bad "stop-stopped-no-marker-phase-at" "refreshed" "$(st phase_at)"
# (that message counts for one Stop only)
stop "carry on"
st_all "stop-stopped-no-marker-next-turn" "phase=armed"
# the user's `!` command starts a turn with no UserPromptSubmit
set_state phase=stopped
stop "carry on"
st_all "stop-bang-no-marker" "phase=armed suppress=0"
for m in "$MARK" "carry on"; do
  set_state phase=stopped phase_at=$(( $(date +%s) - 81 )) armed_key=ARMK
  stop "$m"
  st_all "stop-bang-timed-out [$m]" "phase=standby suppress=1 suppress_key=ARMK"
done
woken
TURN=$OTHER_TURN stop "carry on"
st_all "stop-esc-bang-no-marker" "phase=armed suppress=0"
woken armed_key=ARMK; aged 81
TURN=$OTHER_TURN stop "carry on"
st_all "stop-esc-bang-timed-out" "phase=standby suppress=1 suppress_key=ARMK"
for id in null '""' 7 true '{"a":1}' '"two words of an id"' '"0a1b2c3d-0001-4000\nphase=standby"'; do
  set_state phase=stopped
  send UserPromptSubmit --arg prompt "$PEER_MESSAGE" --argjson prompt_id "$id"
  ck "peer-bad-prompt-id [$id]" "stopped woken=" "$(st phase) $(grep ^woken= "$SDIR/smart-compact-state")"
  stop "carry on" --argjson prompt_id "$id"
  st_all "stop-bad-prompt-id [$id]" "phase=armed"
done
woken pause=1
stop "carry on"
st_all "stop-stopped-no-marker-pause-flag" "phase=paused pause=1"
# ... unless something still runs, or it is not known: back to armed
nq() { woken; send Stop --arg last_assistant_message "carry on" "${@:2}"; st_all "stop-stopped-no-marker-$1" "phase=armed"; }
nq bg-running --argjson background_tasks '[{"id":"a1","type":"subagent","status":"running"}]' --argjson session_crons '[]'
nq cron --argjson background_tasks '[]' --argjson session_crons '[{"id":"c1"}]'
nq bg-missing --argjson session_crons '[]'
nq crons-missing --argjson background_tasks '[]'
nq bg-null --argjson background_tasks null --argjson session_crons '[]'
# with a tool call in the turn a message started, the marker is needed again
for m in "$MARK" "noted"; do
  woken
  read_any
  stop "$m"
  st_all "stop-woken-tool-call [$m]" "phase=$([ "$m" = "$MARK" ] && echo stopped || echo armed)"
done
for m in "$MARK" "noted"; do
  for row in "hello paused" "/smart-compact-pause paused" "/smart-compact-skip standby"; do
    read -r p ph <<< "$row"
    woken
    send UserPromptSubmit --arg prompt "$p"
    stop "$m"
    st_all "stop-woken-user [$p] [$m]" "phase=$ph woken= pending_inject="
  done
done
# a turn longer than stopped's 80 s does not end the flow
for m in "$MARK" "noted"; do
  woken armed_key=ARMK; aged 300
  stop "$m"
  ck "stop-woken-long-turn [$m]" "stopped 0 yes" "$(st phase) $(st suppress) $([ $(( $(date +%s) - $(st phase_at) )) -le 5 ] && echo yes || echo no)"
done
# armed with the pause flag: the agent stops as asked, and the flow pauses before its compact
set_state phase=armed pause=1
stop "$MARK"
st_all "stop-armed-pause-flag-paused" "phase=paused kind=planned pause=1"
# without the marker (or with background work) it stays armed, like without the flag
set_state phase=armed pause=1
stop "carry on"
st_all "stop-armed-pause-flag-no-marker" "phase=armed pause=1"
# paused: the agent works for the user now, its stops (marker or not) leave the phase alone
for m in "$MARK" "done"; do
  set_state phase=paused kind=planned pause=1
  stop "$m"
  st_all "stop-paused-stays [$m]" "phase=paused pause=1"
done
set_state phase=stopped
send Stop --arg last_assistant_message "$MARK" --argjson background_tasks '[{"id":"a1"}]' --argjson session_crons '[]'
st_all "stop-stopped-not-quiet" "phase=armed"
for ph in standby waiting to-compact compacting continuing; do
  set_state phase=$ph
  stop "$MARK"
  st_all "stop-$ph-unchanged" "phase=$ph"
done
# standby with the cancel still queued: the agent has not heard it, so its stop is answered with it, once
stop_told() { ck "$1" "rc=0 out=$SENT_ON" "rc=$RC out=$(cat "$T/out")"; }
SENT_ON="$(jq -cn --arg t "$CANCEL" '{hookSpecificOutput: {hookEventName: "Stop", additionalContext: $t}}')"
OLD_AT=$(( $(date +%s) - 50 ))
seed 40
set_state phase=standby phase_at=$OLD_AT pending_inject=cancel
stop "$MARK"
stop_told "stop-cancel-queued-told"
st_all "stop-cancel-queued" "phase=standby kind= pending_inject= suppress=0"
ck "stop-cancel-queued-phase-at" "$OLD_AT" "$(st phase_at)"
stop "$MARK" --argjson stop_hook_active true
no_stdout "stop-cancel-queued-told-once"
send UserPromptSubmit --arg prompt "$PEER_MESSAGE"
read_any
ck "stop-cancel-queued-not-sent" "standby " "$(st phase) $(ctx)"
# (another plugin's Stop hook kept the turn going before)
set_state phase=standby pending_inject=cancel
stop "$MARK" --argjson stop_hook_active true
stop_told "stop-cancel-queued-hook-active"
set_state phase=standby pending_inject=cancel
stop "$MARK"
send UserPromptSubmit --arg prompt "$PEER_MESSAGE"
stop "noted"
st_all "stop-cancel-queued-woken" "phase=standby woken= pending_inject="
set_state phase=standby pending_inject=cancel pause=1
stop "$MARK"
stop_told "stop-cancel-queued-pause-flag-told"
st_all "stop-cancel-queued-pause-flag" "phase=standby kind= pause=1 pending_inject="
set_state phase=standby pending_inject=cancel
stop "carry on"
no_stdout "stop-cancel-queued-no-marker-quiet"
st_all "stop-cancel-queued-no-marker" "phase=standby pending_inject=cancel"
for bg in '[{"id":"a1"}]' null; do
  set_state phase=standby pending_inject=cancel
  send Stop --arg last_assistant_message "$MARK" --argjson background_tasks "$bg" --argjson session_crons '[]'
  stop_told "stop-cancel-queued-not-quiet-told [$bg]"
  st_all "stop-cancel-queued-not-quiet [$bg]" "phase=standby pending_inject="
done
set_state phase=standby pending_inject=cancel skip=1
stop "$MARK"
stop_told "stop-cancel-queued-skip-told"
st_all "stop-cancel-queued-skip" "phase=standby pending_inject= skip=1"
# (a cancel that could not be taken off the state would be sent at every stop)
mkdir -p "$T/nomv"; printf '#!/bin/bash\ncase "$*" in *smart-compact-state) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v mv)" > "$T/nomv/mv"; chmod +x "$T/nomv/mv"
set_state phase=standby pending_inject=cancel
PATH="$T/nomv:$PATH" stop "$MARK"
ck "stop-cancel-queued-write-fails" "standby cancel out=" "$(st phase) $(st pending_inject) out=$(cat "$T/out")"
# a skip after the agent stopped sends nobody on
set_state phase=stopped
send UserPromptSubmit --arg prompt "/smart-compact-skip"
stop "carry on"
no_stdout "stop-skip-bang-no-marker-quiet"
st_all "stop-skip-bang-no-marker" "phase=standby pending_inject= skip=1 suppress=0"
woken
send UserPromptSubmit --arg prompt "/smart-compact-skip"
send Stop --arg last_assistant_message "$MARK" --argjson background_tasks '[{"id":"a1"}]' --argjson session_crons '[]'
no_stdout "stop-skip-not-quiet-quiet"
st_all "stop-skip-not-quiet" "phase=standby pending_inject= skip=1 suppress=0"
# (the skip queues a cancel itself when it ends armed)
set_state phase=armed kind=planned
send UserPromptSubmit --arg prompt "/smart-compact-skip"
stop "$MARK"
stop_told "stop-after-skip-told"
ck "stop-after-skip" "standby  1" "$(st phase) $(st pending_inject) $(st skip)"
send UserPromptSubmit --arg prompt "/smart-compact-resume"
stop "$MARK"
ck "stop-after-skip-and-resume" "standby 0 out=" "$(st phase) $(st pending_inject)$(st skip) out=$(cat "$T/out")"
set_state phase=armed kind=planned
send UserPromptSubmit --arg prompt "/smart-compact-skip"
send UserPromptSubmit --arg prompt "/smart-compact-resume"
stop "$MARK"
stop_told "stop-after-resume-of-skip-told"
# the turn goes on, so its end is not stamped
set_state phase=standby pending_inject=cancel
stop "$MARK"; one="$([ -e "$SDIR/turn_stop" ] && echo stamped || echo none)"
stop "$MARK"
ck "stop-told-turn-stop" "none stamped" "$one $([ -e "$SDIR/turn_stop" ] && echo stamped || echo none)"

# ---- a skip sent while the agent was at work: it comes right after that turn's Stop ----
S_STANDBY="$(txt SMART_COMPACT_SKIP_REPLY)" S_ARMED="$(txt SMART_COMPACT_SKIP_REPLY_ARMED)" S_STOPPED="$(txt SMART_COMPACT_SKIP_REPLY_STOPPED)"
# FAKE_UPTIME: the seconds since the boot as the hooks see them, so that no row depends on how long a hook takes
printf '%s\n' '[ -z "${FAKE_UPTIME-}" ] || __uptime() { printf %s "$FAKE_UPTIME"; }' >> "$T/smart-compact-common.sh"
export FAKE_UPTIME=5000.00
skip_cmd() { SEND_CWD="$R" send UserPromptSubmit --arg prompt "/smart-compact-skip"; }
# sent_on / not_sent <name> <reply>: the command went to the agent with the cancel, or was blocked as when idle
sent_on() { ck "$1" "rc=0 $(jq -cn --arg r "$2" --arg t "$CANCEL" '{systemMessage: $r, hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $t}}')" "rc=$RC $(outj)"; }
not_sent() { ck "$1" "rc=0 $(blk "$2")" "rc=$RC $(outj)"; }
SKIP_ON="phase=standby kind= skip=1 skip_key=KEY1 skip_win=5h skip_resets=$R5 pause=0 suppress=0 pending_inject="
BUSY='[{"id":"a1"}]'
seed 40
while read -r name bg reply state; do
  set_state kind=planned $state
  send Stop --arg last_assistant_message "$MARK" --argjson background_tasks "$bg" --argjson session_crons '[]'
  no_stdout "at-work-$name-stop-quiet"
  skip_cmd
  sent_on "at-work-$name" "${!reply}"
  st_all "at-work-$name-state" "$SKIP_ON dirty=1"
  ck "at-work-$name-turn-runs" "yes" "$([ "$(cat "$SDIR/turn_start")" -ge "$(cat "$SDIR/turn_stop")" ] && echo yes || echo no)"
  read_any; ck "at-work-$name-told-once" "" "$(cat "$T/out")"
  stop "$MARK"; no_stdout "at-work-$name-told-once-stop"
  skip_cmd; not_sent "at-work-$name-second-skip" "$S_STANDBY"
done <<ROWS
armed [] S_STOPPED phase=armed
armed-background $BUSY S_ARMED phase=armed
armed-pause-flag [] S_STOPPED phase=armed pause=1
stopped [] S_STOPPED phase=stopped
paused [] S_STOPPED phase=paused pause=1
ROWS
# the events from the stop on. M: a stop with the marker, N: one without, n: another session's message, x: the user's
# prompt, s, r, p: skip, resume, pause. What the skips did (+ sent on, - blocked), then phase, skip and pending_inject
while IFS='|' read -r evs want; do
  set_state phase=armed kind=planned; got=''
  for e in $evs; do
    case "$e" in
      M) stop "$MARK" ;;
      N) stop "which one do you want?" ;;
      n) send UserPromptSubmit --arg prompt "$PEER_MESSAGE" ;;
      x) send UserPromptSubmit --arg prompt "and the docs" ;;
      s) skip_cmd; if [ "$(ctx)" = "$CANCEL" ]; then got+=+; elif [ "$(jq -r .decision "$T/out")" = block ]; then got+=-; else got+='?'; fi ;;
      r) SEND_CWD="$R" send UserPromptSubmit --arg prompt "/smart-compact-resume" ;;
      p) send UserPromptSubmit --arg prompt "/smart-compact-pause" ;;
    esac
  done
  ck "at-work [$evs]" "$want" "$got $(st phase) $(st skip)$(st pending_inject)"
done <<'ROWS'
M s|+ standby 1
x M s|+ standby 1
M x M s|+ standby 1
M n M s|+ standby 1
N n n M s|+ standby 1
M s n N|+ standby 1
M s x N|+ standby 1
M s N s|+- standby 1
M s N r|+ stopped 0
M s N r s|+- standby 1
M r s|+ standby 1
M p s|+ standby 1
M s N p|+ standby 1
M| stopped 0
M x| paused 0
N s|- standby 1cancel
M n N s|- standby 1
M x N s|- standby 1
ROWS
set_state phase=stopped kind=planned
send UserPromptSubmit --arg prompt "$PEER_MESSAGE"; stop "$MARK"; skip_cmd
sent_on "at-work-woken" "$S_STOPPED"
# after --resume the stop before it no longer counts
set_state phase=armed kind=planned; stop "$MARK"
send SessionStart --arg source resume; skip_cmd
not_sent "at-work-resumed" "$S_STANDBY"
# up to 1.00 s after the stop, also across a whole second
for row in "5000.99 5001.99 sent_on" "5000.00 5001.01 not_sent"; do
  read -r at now want <<< "$row"
  set_state phase=armed kind=planned; FAKE_UPTIME=$at stop "$MARK"; FAKE_UPTIME=$now skip_cmd
  "$want" "at-work [$at $now]" "$S_STOPPED"
  st_all "at-work-state [$at $now]" "$SKIP_ON"
done
# the seconds are not the clock's, which may be set in between
mkdir -p "$T/clock"; printf '#!/bin/bash\n[ "$*" = +%%s ] || exec %s "$@"\necho $(( $(%s +%%s) + CLOCK ))\n' "$(command -v date)" "$(command -v date)" > "$T/clock/date"; chmod +x "$T/clock/date"
unset FAKE_UPTIME
read -r from _ < /proc/uptime
set_state phase=armed kind=planned; stop "$MARK"
read -r to _ < /proc/uptime
ck "at-work-marker-up-now" "yes" "$(awk -v a="$from" -v m="$(st marker_up)" -v b="$to" 'BEGIN { print (m ~ /^[0-9]+\.[0-9][0-9]$/ && a + 0 <= m + 0 && m + 0 <= b + 0) ? "yes" : a " " m " " b }')"
SMART_COMPACT_SKIP_AT_WORK_SEC=60 CLOCK=70 PATH="$T/clock:$PATH" skip_cmd; sent_on "at-work-clock-forward" "$S_STOPPED"
set_state phase=armed kind=planned; stop "$MARK"; sleep 2.2
CLOCK=-2 PATH="$T/clock:$PATH" skip_cmd; not_sent "at-work-clock-back" "$S_STOPPED"
export FAKE_UPTIME=5000.00
# (after a reboot the uptime starts again; the others are not a time as __uptime prints it)
for v in 6000.00 5000 5000.0 09.99 1x ''; do
  set_state phase=stopped kind=planned marker_up="$v"; skip_cmd
  not_sent "at-work-marker-up [$v]" "$S_STOPPED"
  ck "at-work-marker-up-err [$v]" "" "$(cat "$T/err")"
done
# only a stop in armed, stopped or paused counts
for row in "queued forced stopping" "stopping forced stopping" "standby planned standby" "to-compact planned standby"; do
  read -r ph kind want <<< "$row"
  set_state phase=$ph kind=$kind; stop "$MARK"
  ck "at-work-$kind-$ph-stop" "" "$(cat "$T/out")$(st marker_up)"
  skip_cmd
  ck "at-work-$kind-$ph" "block $want 1" "$(jq -r .decision "$T/out") $(st phase) $(st skip)"
done
# the forced flow has started since: the skip is not one of its prompts (ahead)
set_state phase=queued kind=forced marker_up=$FAKE_UPTIME; skip_cmd
not_sent "at-work-forced-since" "$S_STANDBY"
st_all "at-work-forced-since-state" "phase=queued kind=forced skip=1 ahead=0"
set_state phase=armed kind=planned; stop "$MARK"
send UserPromptSubmit --arg prompt "how does /smart-compact-skip work"
no_stdout "at-work-not-first-word-quiet"
st_all "at-work-not-first-word" "phase=paused skip=0"
set_state phase=armed kind=planned; stop "$MARK"
send UserPromptSubmit --arg prompt "/smart-compact-skipx"
no_stdout "at-work-other-word-quiet"
unset FAKE_UPTIME
rm -rf "$SDIR"; stop "done"
ck "stop-no-state-file" "none" "$([ -e "$SDIR/smart-compact-state" ] && echo written || echo none)"
set_state phase=armed
printf '%s' "{\"session_id\":\"sess1\",\"transcript_path\":\"$TP\",\"cwd\":\"$T/cwd\",\"hook_event_name\":\"Stop\",\"last_assistant_message\":\"OK\\n$MARK\",\"background_tasks\":[],\"session_crons\":[]}" \
  | PATH="$T/nojq" "$T/nojq/bash" "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"
st_all "stop-nojq" "phase=stopped"
set_state phase=stopped
nojq() { jq -cn --arg tp "$TP" --arg cwd "$T/cwd" --arg id "$TURN" "{session_id: \"sess1\", transcript_path: \$tp, cwd: \$cwd, prompt_id: \$id} + $1" \
  | PATH="$T/nojq" "$T/nojq/bash" "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"; }
nojq "{hook_event_name: \"UserPromptSubmit\", prompt: $(jq -Rs . <<< "$PEER_MESSAGE")}"
st_all "peer-nojq" "phase=stopped woken=$TURN"
nojq '{hook_event_name: "Stop", last_assistant_message: "noted", background_tasks: [], session_crons: []}'
st_all "stop-nojq-woken" "phase=stopped woken="
nojq "{hook_event_name: \"UserPromptSubmit\", prompt: \"/smart-compact-skip\"}"
ck "at-work-nojq-idle" "$(blk "$S_STOPPED")" "$(outj)"
set_state phase=armed kind=planned
FAKE_UPTIME=5000.00 nojq "{hook_event_name: \"Stop\", last_assistant_message: \"$MARK\", background_tasks: [], session_crons: []}"
FAKE_UPTIME=5000.00 nojq "{hook_event_name: \"UserPromptSubmit\", prompt: \"/smart-compact-skip\"}"
RC=0 sent_on "at-work-nojq" "$S_STOPPED"

# ---- Notification ----
export TMUX="$T/sock,1,0" TMUX_PANE=%3
SOCK="$T/sock"
RULE="$(printf '─%.0s' 1 2 3 4 5 6 7 8 9 10)"
NB=$'\xc2\xa0'
printf '%s\n❯%s\n%s\n' "$RULE" "$NB" "$RULE" > "$T/screen-empty"
printf '%s\n❯%sTry "fix lint errors"\n%s\n' "$RULE" "$NB" "$RULE" > "$T/screen-placeholder"
printf '%s\n❯%sdraft text\n%s\n' "$RULE" "$NB" "$RULE" > "$T/screen-draft"
: > "$T/screen-none"
COMPACT="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_PLANNED_COMPACT_TEXT"' _ "$T/hooks/smart-compact-planned.sh")"
CR=$'\r'
sent() { grep ' send-keys ' "$FAKE_LOG" 2>/dev/null; }
# idle <screen> <cursor> [phase state...]: an idle_prompt in `stopped` from the repo
idle() {
  FAKE_SCREEN="$T/screen-$1" FAKE_CURSOR="$2"; export FAKE_SCREEN FAKE_CURSOR
  shift 2
  set_state phase=stopped "$@"; : > "$FAKE_LOG"
  SEND_CWD="$R" send Notification --arg notification_type idle_prompt
}
EXP_COMPACT="tmux -S $SOCK send-keys -l -t %3 /compact $COMPACT"$'\n'"tmux -S $SOCK send-keys -l -t %3 $CR"
EXP_CONT="tmux -S $SOCK send-keys -l -t %3 繼續"$'\n'"tmux -S $SOCK send-keys -l -t %3 $CR"

seed 40
for kind in empty placeholder; do
  idle $kind "2 1 0" inputbox_fail=1
  ck "idle-$kind-compact-sent" "$EXP_COMPACT" "$(sent)"
  st_all "idle-$kind-compact-state" "phase=to-compact inputbox_fail=0 suppress=0"
  no_stdout "idle-$kind-quiet"
done
# phase_at is stamped when the compact goes out: start from an old one and expect it newer
OLD_AT=$(( $(date +%s) - 50 ))
idle empty "2 1 0" phase_at=$OLD_AT
[ "$(st phase_at)" -gt "$OLD_AT" ] && pass "idle-compact-phase-at" ok || bad "idle-compact-phase-at" "> $OLD_AT" "$(st phase_at)"
seed 6
idle empty "2 1 0" inputbox_fail=1
ck "idle-continue-sent" "$EXP_CONT" "$(sent)"
st_all "idle-continue-state" "phase=continuing inputbox_fail=0 suppress=0"
seed 5
idle placeholder "2 1 0"
ck "idle-budget-9-continues" "$EXP_CONT" "$(sent)"
seed 10   # (97-50)/10 = 4: not above CANCEL (4)
idle empty "2 1 0"
ck "idle-budget-4-compact" "$EXP_COMPACT" "$(sent)"
st_all "idle-budget-4-compact-state" "phase=to-compact"
rm -f "$RHIST"
idle empty "2 1 0"
ck "idle-budget-unknown-compact-sent" "$EXP_COMPACT" "$(sent)"
seed 40
# a turn without the marker ends 150 s after the agent first stopped: the idle_prompt 60 s after that turn compacts
idle_after() { aged 60; : > "$FAKE_LOG"; SEND_CWD="$R" send Notification --arg notification_type idle_prompt; }
woken; aged 150
stop "noted"
idle_after
ck "idle-after-woken-text-turn" "$EXP_COMPACT" "$(sent)"
st_all "idle-after-woken-text-turn-state" "phase=to-compact suppress=0"
set_state phase=stopped
stop "noted"
idle_after
ck "idle-after-bang" "armed keys=" "$(st phase) keys=$(sent)"
# a subagent does 8 units with a budget of 9:
# continue, compact: every unit costs about the average, so the agent is never told to stop. The budget at the end (7 and
# 3) is above and below what would compact a stopped agent, and nothing is sent in either
# cheap: the second unit (the first is only the baseline) costs far more than the rest, so the agent is told to stop, and
# that is taken back while it waits for the subagent, once the average is down again
at() { printf 'usage KEY1 %s %s 20 %s 95 98 120 3\n' "$1" $R5 $R7 > "$T/current"; }
tp_put "$(tpa 2 199372 626)"
for row in "continue 48 5.2 6 3 2 3 3 3 3 3" "compact 59 4 6 3 2 3 3 3 3 3" "cheap 48 5.2 6 30 1 1 1 1 1 1"; do
  read -r want used avg costs <<< "$row"
  rm -f "$RHIST"; seed $avg; at $used
  set_state phase=standby
  prog "$PRG" '#7.1=todo' '#7.2=todo' '#7.3=todo' '#7.4=todo' '#7.5=todo' '#7.6=todo' '#7.7=todo' '#7.8=todo'
  wrote
  ck "walk-$want-listed" "standby out=" "$(st phase) out=$(cat "$T/out")"
  i=0
  for cost in $costs; do
    i=$((i + 1)) used=$((used + cost)); at $used
    plog "$PRG" "#7.$i" done
    wrote "$PRG" --arg agent_id ag1
    case $want-$i in
      cheap-2) ck "walk-$want-told" "armed pause" "$(st phase) $(st pending_inject)"
               read_any
               ck "walk-$want-told-text" "$PAUSE" "$(ctx)" ;;
      cheap-7) ck "walk-$want-taken-back" "standby cancel" "$(st phase) $(st pending_inject)" ;;
    esac
  done
  inj='' told=''
  [ $want != cheap ] || inj=cancel told="$CANCEL"
  ck "walk-$want-done" "standby $inj" "$(st phase) $(st pending_inject)"
  send UserPromptSubmit --arg prompt $'<agent-message from="abc">\n[Subagent hand-back] done'
  ck "walk-$want-handback" "$told" "$(ctx)"
  stop "$MARK"
  o="$(ctx)"
  idle_after
  ck "walk-$want-sent" "standby  keys=" "$(st phase) $o keys=$(sent)"
done
at 48; seed 40
for row in "6 6 continue" "6 7 continue" "0 4 compact" "0 5 continue" "8 4 compact" "8 5 continue"; do
  read -r l b want <<< "$row"
  work 2 "$l"; budget "$b" 2
  idle empty "2 1 0" progress="$PRGP"
  if [ "$want" = compact ]; then exp="$EXP_COMPACT"; else exp="$EXP_CONT"; fi
  ck "idle-left-$l-budget-$b-$want" "$exp" "$(sent)"
done
# a skip once the agent has stopped: idle_prompt sends nothing, whatever `current` answers by then
for row in "20 on" "6 on" "20 over" "6 over" "20 reset" "20 nokey" "20 error" "20 none"; do
  read -r cost s <<< "$row"
  seed $cost
  set_state phase=stopped; [ $s != nokey ] || : > "$T/current"
  SEND_CWD="$R" send UserPromptSubmit --arg prompt "/smart-compact-skip"
  case $s in
    over) sed -i 's/ KEY1 / KEY9 /' "$T/current" ;;
    reset) printf 'usage KEY1 48 %s 20 %s 95 98 120 3\n' $((R5 + 18000)) $R7 > "$T/current" ;;
    error) printf 'error:cswap\n' > "$T/current" ;;
    none) printf 'none - 0 0 0 0\n' > "$T/current" ;;
  esac
  idle_after
  at 48
  ck "idle-skip-$s-$cost" "standby 1 keys=" "$(st phase) $(st skip) keys=$(sent)"
done
seed 40
# the user skips while the agent waits for a subagent, and leaves
set_state phase=armed kind=planned
SEND_CWD="$R" send UserPromptSubmit --arg prompt "/smart-compact-skip"
send UserPromptSubmit --arg prompt $'<agent-message from="abc">\n[Subagent hand-back] done'
ck "walk-skip-handback" "$CANCEL" "$(ctx)"
stop "$MARK"
o="$(ctx)"
idle_after
ck "walk-skip-sent" "standby  keys=" "$(st phase) $o keys=$(sent)"
SEND_CWD="$R" send UserPromptSubmit --arg prompt 繼續
st_all "walk-skip-over" "phase=standby skip=1 suppress=0 pending_inject="
budget 5 2
idle empty "2 1 0" progress="$RP/.problem-router/progress/gone.tsv"
ck "idle-no-file-budget-5-continue" "$EXP_CONT" "$(sent)"
seed 40
# a draft: the user is busy, the flow pauses before its compact (no suppress, no inputbox_fail)
idle draft "7 1 0" inputbox_fail=0
ck "idle-draft-nothing-sent" "" "$(sent)"
st_all "idle-draft-paused" "phase=paused kind=planned suppress=0 inputbox_fail=0"
for d in "${HANDBACK_DRAFTS[@]}"; do
  printf '  draft stashed · ctrl+s to restore\n%s\n❯%s%s\n%s\n' "$RULE" "$NB" "$d" "$RULE" > "$T/screen-handback"
  idle handback "7 2 0"
  ck "idle-handback-draft [${d:0:14}]" "sent= phase=paused" "sent=$(sent) phase=$(st phase)"
done
# a queued message (#101) is the user speaking too: paused, nothing sent (the box was read fine)
printf '%s\n%s\n%s\n❯%sPress up to edit queued messages\n%s\n' '❯ during-hook' '  ⎿  Queued · ctrl+x ctrl+s to send now' "$RULE" "$NB" "$RULE" > "$T/screen-queued"
idle queued "2 3 0" inputbox_fail=0
ck "idle-queued-nothing-sent" "" "$(sent)"
st_all "idle-queued-paused" "phase=paused kind=planned suppress=0 inputbox_fail=0"
# unsure (cursor query fails / no box): takeover with inputbox_fail=1
export FAKE_FAIL_CURSOR=1
idle empty "2 1 0"
ck "idle-unsure-cursor-nothing-sent" "" "$(sent)"
st_all "idle-unsure-cursor-takeover" "phase=standby suppress=1 inputbox_fail=1"
unset FAKE_FAIL_CURSOR
# (tmux's copy mode: the flow waits for the user, see the section on copy mode in stopped below)
idle none "2 1 0"
ck "idle-unsure-nobox-nothing-sent" "" "$(sent)"
st_all "idle-unsure-nobox-takeover" "phase=standby suppress=1 inputbox_fail=1"
# no backend: takeover, nothing sent, no capture
TMUX_PANE='' idle empty "2 1 0"
ck "idle-nobackend-log" "" "$(cat "$FAKE_LOG" | grep -v '^helper ')"
st_all "idle-nobackend-takeover" "phase=standby suppress=1 inputbox_fail=0"
# the takeover is tied to the stopped phase and to the budget's window
idle none "2 1 0" armed_key=ARMK
st_all "idle-takeover-suppress-key" "suppress_key=KEY1 suppress_win=5h suppress_resets=$R5"
# other notification types and other phases do nothing
set_state phase=stopped; : > "$FAKE_LOG"
SEND_CWD="$R" send Notification --arg notification_type permission_prompt
ck "idle-other-type" "stopped|" "$(st phase)|$(cat "$FAKE_LOG")"
no_stdout "idle-other-type-quiet"
SEND_CWD="$R" send Notification
ck "idle-no-type" "stopped|" "$(st phase)|$(cat "$FAKE_LOG")"
for ph in standby armed waiting to-compact compacting continuing paused; do
  set_state phase=$ph; : > "$FAKE_LOG"
  FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0" SEND_CWD="$R" send Notification --arg notification_type idle_prompt
  ck "idle-in-$ph" "$ph|" "$(st phase)|$(cat "$FAKE_LOG")"
done
# the user starts typing while the helper runs: the input box is checked after it
printf '%s\n❯%sdraft\n  more\n%s\n' "$RULE" "$NB" "$RULE" > "$T/screen-typing"
export STUB_SIDE="cp \"$T/screen-typing\" \"\$FAKE_SCREEN\""
cp "$T/screen-empty" "$T/screen-live"
FAKE_SCREEN="$T/screen-live" FAKE_CURSOR="2 1 0"; export FAKE_SCREEN FAKE_CURSOR
set_state phase=stopped; : > "$FAKE_LOG"
SEND_CWD="$R" send Notification --arg notification_type idle_prompt
ck "idle-typing-during-helper-nothing-sent" "" "$(sent)"
st_all "idle-typing-during-helper-paused" "phase=paused suppress=0 inputbox_fail=0"
unset STUB_SIDE
# the box check comes after the helper in the log
set_state phase=stopped; : > "$FAKE_LOG"
cp "$T/screen-empty" "$T/screen-live"
SEND_CWD="$R" send Notification --arg notification_type idle_prompt
# (the backend's own #{pane_pid} query comes before; it is detection, not the box)
ck "idle-box-after-helper" "helper current" "$(grep -v ' #{pane_pid}$' "$FAKE_LOG" | sed -n '1p')"
ck "idle-box-after-helper-capture" "yes" "$(awk '/^helper accounts/ { h = NR } /capture-pane/ { c = NR } END { print (h && c > h) ? "yes" : "no" }' "$FAKE_LOG")"
# races: the state changes after the input box check, before the lock
mkdir -p "$T/racebin"
cat > "$T/racebin/tmux" <<'RACE'
#!/usr/bin/env bash
"$TESTS_DIR/fakes/tmux" "$@"; rc=$?
case " $* " in *" display-message "*) [ -n "${RACE_LINE:-}" ] && printf '%s\n' "$RACE_LINE" >> "$RACE_SDIR/smart-compact-state" ;; esac
exit $rc
RACE
chmod +x "$T/racebin/tmux"
iso_guard "$T/racebin:$PATH" "$T/racebin"
export TESTS_DIR RACE_SDIR="$SDIR"
# (a /smart-compact-skip in between turns stopped into standby, #98: the phase=standby row)
for line in phase=armed phase=standby; do
  RACE_LINE="$line"; export RACE_LINE
  OLDPATH="$PATH"; PATH="$T/racebin:$PATH"
  idle empty "2 1 0" inputbox_fail=1
  PATH="$OLDPATH"
  ck "idle-race-$line-nothing-sent" "" "$(sent)"
  ck "idle-race-$line-state" "${line#*=}" "$(st "${line%%=*}")"
  ck "idle-race-$line-inputbox-fail-reset" "0" "$(st inputbox_fail)"
done
unset RACE_LINE
# /smart-compact-pause and idle_prompt at the same time, in stopped: the pause lands between
# idle_prompt's box check and its lock (the fake tmux runs FAKE_ON_CAPTURE at the capture, once).
# idle_prompt's locked re-read sees paused: nothing is typed, the flow stays paused.
cat > "$T/pause-now" <<PNOW
#!/usr/bin/env bash
[ -e "$T/pause-once" ] && exit 0
: > "$T/pause-once"
jq -n --arg tp "$TP" --arg cwd "$R" '{session_id: "sess1", transcript_path: \$tp, cwd: \$cwd, hook_event_name: "UserPromptSubmit", prompt: "/smart-compact-pause"}' \
  | "$T/hooks/smart-compact.sh" > "$T/pause-now.out" 2>/dev/null
PNOW
chmod +x "$T/pause-now"
rm -f "$T/pause-once"
FAKE_ON_CAPTURE="$T/pause-now" idle empty "2 1 0"
ck "race-pause-vs-idle-nothing-sent" "" "$(sent)"
st_all "race-pause-vs-idle-state" "phase=paused kind=planned pause=1 suppress=0"
ck "race-pause-vs-idle-pause-ran" "$(jq -cn --arg r "$(bash -c '. "$1"; printf %s "$SMART_COMPACT_PAUSE_REPLY_PAUSED"' _ "$T/hooks/smart-compact-planned.sh")" '{decision: "block", reason: $r}')" "$(jq -c . "$T/pause-now.out" 2>&1)"
# stopped's 80 s (the default threshold: the tests' config sets none) run out between idle_prompt's box check and its lock (the injection moves phase_at
# back, as if the clock had crossed the limit there): the locked re-read applies the timeout, so the
# session is not both back in standby (where another session may nudge it) and sent its own /compact
FAKE_ON_CAPTURE="sed -i \"s/^phase_at=.*/phase_at=\$(( \$(date +%s) - 81 ))/\" '$SDIR/smart-compact-state'" idle empty "2 1 0" armed_key=ARMK armed_win=5h armed_resets=55
ck "race-ttl-vs-idle-81-nothing-sent" "" "$(sent)"
st_all "race-ttl-vs-idle-81-state" "phase=standby suppress=1 suppress_key=ARMK suppress_win=5h suppress_resets=55"
# still inside the limit at the lock: /compact once, to-compact
FAKE_ON_CAPTURE="sed -i \"s/^phase_at=.*/phase_at=\$(( \$(date +%s) - 70 ))/\" '$SDIR/smart-compact-state'" idle empty "2 1 0"
ck "race-ttl-vs-idle-70-sent-once" "$EXP_COMPACT" "$(sent)"
st_all "race-ttl-vs-idle-70-state" "phase=to-compact suppress=0"
# A box that shows the typed /compact only after a long wait. Once the flow has marked its wait in box_wait_pid,
# the capture makes to-compact look 500 s old (a wait past its 120 s) and runs another hook, whose timeout
# check must leave to-compact alone, then draws the text. The CR goes out, its 120 s start again from there,
# and the PreCompact that follows is the flow's own compact.
# late_box <screen with the text drawn>: the FAKE_ON_CAPTURE script for that, once per row ($T/late-once)
jq -n --arg tp "$TP" --arg cwd "$R" '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "Notification", notification_type: "permission_prompt"}' > "$T/notif-other.json"
cat > "$T/late-box" <<LATE
#!/usr/bin/env bash
[ ! -e "$T/late-once" ] || exit 0
bw="\$(sed -n 's/^box_wait_pid=//p' '$SDIR/smart-compact-state' | tail -n1)"
[ -n "\$bw" ] && [ "\$bw" != 0 ] && [ "\$bw" != "\${LATE_SKIP_PID:-}" ] || exit 0
: > "$T/late-once"
sed -i "s/^phase_at=.*/phase_at=\$(( \$(date +%s) - 500 ))/" '$SDIR/smart-compact-state'
'$T/hooks/smart-compact.sh' < '$T/notif-other.json' > /dev/null 2>&1
sed -n 's/^phase=//p' '$SDIR/smart-compact-state' | tail -n1 > '$T/late-mid-phase'
cp "\$LATE_SCREEN" '$T/screen-live'
LATE
chmod +x "$T/late-box"
printf '%s\n❯%s/compact %s\n%s\n' "$RULE" "$NB" "$COMPACT" "$RULE" > "$T/screen-compact-typed"
cp "$T/screen-empty" "$T/screen-live"; rm -f "$T/late-once" "$T/late-mid-phase"
seed 40
T_LATE=$(date +%s)
FAKE_ECHO_TYPED='' LATE_SCREEN="$T/screen-compact-typed" FAKE_ON_CAPTURE="$T/late-box" idle live "2 1 0"
ck "idle-late-box-cr" "$EXP_COMPACT" "$(sent)"
ck "idle-late-box-not-expired-meanwhile" "to-compact" "$(cat "$T/late-mid-phase" 2>/dev/null)"
st_all "idle-late-box-state" "phase=to-compact box_wait_pid=0 suppress=0"
[ "$(st phase_at)" -ge "$T_LATE" ] && pass "idle-late-box-phase-at-reset" "phase_at restarts when the CR goes out" || bad "idle-late-box-phase-at-reset" ">= $T_LATE" "$(st phase_at)"
send PreCompact --arg trigger manual
st_all "idle-late-box-precompact-own" "phase=compacting suppress=0"
# the same with box_wait_pid holding a process that has ended (a forced 繼續 follower that gave up outside
# standby leaves its pid): the flow's wait takes the field over, so to-compact does not time out either
sleep 0 & late_dead=$!; wait "$late_dead"
cp "$T/screen-empty" "$T/screen-live"; rm -f "$T/late-once" "$T/late-mid-phase"
T_LATE=$(date +%s)
FAKE_ECHO_TYPED='' SMART_COMPACT_TYPED_WAIT_SEC=10 LATE_SKIP_PID="$late_dead" LATE_SCREEN="$T/screen-compact-typed" FAKE_ON_CAPTURE="$T/late-box" \
  idle live "2 1 0" box_wait_pid="$late_dead" box_wait_start=1
ck "idle-late-box-dead-pid-cr" "$EXP_COMPACT" "$(sent)"
ck "idle-late-box-dead-pid-not-expired-meanwhile" "to-compact" "$(cat "$T/late-mid-phase" 2>/dev/null)"
st_all "idle-late-box-dead-pid-state" "phase=to-compact box_wait_pid=0 suppress=0"
[ "$(st phase_at)" -ge "$T_LATE" ] && pass "idle-late-box-dead-pid-phase-at-reset" "phase_at restarts when the CR goes out" || bad "idle-late-box-dead-pid-phase-at-reset" ">= $T_LATE" "$(st phase_at)"
# the box never shows it: the wait gives up with no CR and leaves phase_at as it was, so once the wait is
# over the next hook times to-compact out as before
cp "$T/screen-empty" "$T/screen-live"; rm -f "$T/late-once" "$T/late-mid-phase"
FAKE_ECHO_TYPED='' SMART_COMPACT_TYPED_WAIT_SEC=3 LATE_SCREEN="$T/screen-empty" FAKE_ON_CAPTURE="$T/late-box" idle live "2 1 0"
ck "idle-late-box-gives-up-no-cr" "tmux -S $SOCK send-keys -l -t %3 /compact $COMPACT" "$(sent)"
ck "idle-late-box-gives-up-not-expired-meanwhile" "to-compact" "$(cat "$T/late-mid-phase" 2>/dev/null)"
st_all "idle-late-box-gives-up-state" "phase=to-compact box_wait_pid=0"
send Notification --arg notification_type permission_prompt
st_all "idle-late-box-gives-up-then-expires" "phase=standby suppress=1"
unset FAKE_SCREEN FAKE_CURSOR

# ---- copy mode in stopped (#150): the flow waits for the user instead of taking over ----
# The pane %3 has a screen of its own (FAKE_SCREEN_DIR), so a row can change it while the follower waits; copy mode's
# cancel takes the pane out of its mode, the way tmux does.
CMD_DIR="$T/cm-screens"; mkdir -p "$CMD_DIR"
export FAKE_SCREEN_DIR="$CMD_DIR"
export FAKE_ON_SEND='case " $* " in *" -X cancel "*) echo "2 1 0" > "$FAKE_SCREEN_DIR/%3.cursor" ;; esac'
# cm_idle <screen> <cursor> [phase state...]: like idle, on the pane's own screen; the follower it starts is killed on exit
cm_idle() {
  cp "$T/screen-$1" "$CMD_DIR/%3"; printf '%s\n' "$2" > "$CMD_DIR/%3.cursor"; rm -f "$CMD_DIR/%3.copy"
  shift 2
  set_state phase=stopped "$@"; : > "$FAKE_LOG"
  SEND_CWD="$R" send Notification --arg notification_type idle_prompt
  case "$(st box_wait_pid)" in ''|0) ;; *) KILLS+=("$(st box_wait_pid)") ;; esac
}
# cm_until <seconds> <command...>: polls every 0.1 s until the command succeeds; 1 on timeout
cm_until() {
  local n=$(( $1 * 10 )) i; shift
  for ((i = 0; i < n; i++)); do "$@" && return 0; sleep 0.1; done
  return 1
}
cm_alive() { local p; p="$(st box_wait_pid)"; [ -n "$p" ] && [ "$p" != 0 ] && kill -0 "$p" 2>/dev/null; }
cm_gone() { ! kill -0 "$1" 2>/dev/null; }
# cm_log <pid>: the restore log from that follower's start on (a follower of an earlier row may still write to it)
cm_log() { sed -n "/copy mode follower started (pid $1)/,\$p" "$SDIR/smart-compact-restore.log" 2>/dev/null; }
cm_phase() { [ "$(st phase)" = "$1" ]; }
# cm_ttl_later: what the timeout check makes of the state an hour from now (`kept` or `expired`); the follower is
# left alone (it watches phase_at, so the row cannot age the phase itself)
cm_ttl_later() { bash -c '. "$1/common-helpers.sh"; __state_read "$2"; if __phase_ttl_check $(( $(date +%s) + 3600 )); then echo expired; else echo kept; fi' _ "$T" "$SDIR"; }
cm_keys() { grep ' send-keys ' "$FAKE_LOG" 2>/dev/null | grep -v -e ' -X ' ; }
# cm_sent: the /compact and its CR are out
cm_sent() { [ "$(cm_keys | wc -l)" -ge 2 ]; }
seed 40
export SMART_COMPACT_BOX_POLL_SEC=0.2
# in copy mode the flow takes nothing over: no key, no suppress, stopped stays, a follower waits (box_wait_pid)
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1" inputbox_fail=0
ck "planned-copy-mode-nothing-sent" "" "$(sent)"
st_all "planned-copy-mode-waits" "phase=stopped suppress=0 inputbox_fail=0"
cm_alive && pass "planned-copy-mode-follower" "box_wait_pid runs" || bad "planned-copy-mode-follower" "a live box_wait_pid" "$(st box_wait_pid)"
# stopped does not time out while it waits
ck "planned-copy-mode-no-ttl" "kept" "$(cm_ttl_later)"
# ... and once the follower is gone it times out as before
cmp="$(st box_wait_pid)"; [ "${cmp:-0}" = 0 ] || { kill "$cmp" 2>/dev/null; cm_until 5 cm_gone "$cmp"; }
ck "planned-copy-mode-ttl-after-follower" "expired" "$(cm_ttl_later)"
# idle for the idle time: copy mode is left and /compact goes out as usual
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=1 cm_idle empty "2 1 1"
cm_until 10 cm_sent || true
cm_until 3 cm_phase to-compact || true
ck "planned-copy-mode-idle-left" "1" "$(grep -c ' send-keys -t %3 -X cancel$' "$FAKE_LOG")"
ck "planned-copy-mode-idle-compact" "$EXP_COMPACT" "$(cm_keys)"
st_all "planned-copy-mode-idle-state" "phase=to-compact suppress=0 inputbox_fail=0 box_wait_pid=0"
# the user leaves copy mode and has typed into the box: paused, as a draft at idle_prompt is, nothing sent
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1"
cmp="$(st box_wait_pid)"
cp "$T/screen-draft" "$CMD_DIR/%3"; echo "7 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_phase paused || true
cm_until 5 cm_gone "$cmp" || true
ck "planned-copy-mode-user-left-draft-nothing-sent" "" "$(sent)"
st_all "planned-copy-mode-user-left-draft-paused" "phase=paused kind=planned suppress=0 box_wait_pid=0"
# the user leaves copy mode with the box empty: /compact at the next look, well before the idle time
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1"
echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_sent || true
ck "planned-copy-mode-user-left-compact" "$EXP_COMPACT" "$(cm_keys)"
cm_until 3 cm_phase to-compact || true
st_all "planned-copy-mode-user-left-state" "phase=to-compact box_wait_pid=0"
# the user sends a prompt meanwhile (paused): the follower lets go, nothing typed once copy mode is left
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1"
cmp="$(st box_wait_pid)"
SEND_CWD="$R" send UserPromptSubmit --arg prompt "one more thing"
echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" && pass "planned-copy-mode-prompt-follower-ends" "ended" || bad "planned-copy-mode-prompt-follower-ends" "ended" "still runs"
ck "planned-copy-mode-prompt-nothing-sent" "" "$(sent)"
st_all "planned-copy-mode-prompt-paused" "phase=paused"
# a mode that is not someone reading (clock-mode): the box cannot be read, taken over as before, no follower
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 FAKE_COPY='clock-mode|0|0|0|0||||' cm_idle empty "2 1 1"
ck "planned-clock-mode-nothing-sent" "" "$(sent)"
st_all "planned-clock-mode-takeover" "phase=standby suppress=1 inputbox_fail=1 box_wait_pid=0"
unset FAKE_SCREEN_DIR FAKE_ON_SEND SMART_COMPACT_BOX_POLL_SEC

# ---- PostCompact: switch, wait, continue ----
# The hook runs in the background (it may wait for the gate); pc_wait collects it.
FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0"; export FAKE_SCREEN FAKE_CURSOR
PCH="$SDIR/checkpoint-hold-until"; GH="$SC_TMP_BASE/hwap-hold-until"
# pchist <c5 of KEY1> [<c5 of KEY2>]: history of the cwd's project (5h only)
pchist() {
  mkdir -p "$(dirname "$HIST")"
  printf '1\tL\t1\tKEY1\t10\t1\t10\t1\t0\t%s\t-\t0\t0\t0\t0\t0\t0\n' "$1" > "$HIST"
  [ -z "${2:-}" ] || printf '1\tL\t1\tKEY2\t10\t1\t10\t1\t0\t%s\t-\t0\t0\t0\t0\t0\t0\n' "$2" >> "$HIST"
}
# new_claude: a fresh claude stand-in in SC_CLAUDE_PID (CLAUDE_PID), so a row can kill it
new_claude() { env -i sleep 3600 & CLAUDE_PID=$!; KILLS+=("$CLAUDE_PID"); export SC_CLAUDE_PID=$CLAUDE_PID; }
# pc_bg [state...]: phase compacting (plus these keys), then the hook in the background (HPID)
pc_bg() {
  set_state phase=compacting "$@"; : > "$FAKE_LOG"; rm -f "$PCH" "$GH"
  jq -n --arg tp "$TP" --arg cwd "$T/cwd" \
    '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "PostCompact", trigger: "manual"}' > "$T/pc.json"
  "$T/hooks/smart-compact.sh" < "$T/pc.json" > "$T/out" 2> "$T/err" & HPID=$!
  KILLS+=("$HPID")
  # FPID: the planned flow, a child of the entry ($HPID), for in_sleep
  FPID=""; for _ in $(seq 50); do FPID="$(pgrep -P "$HPID" -f smart-compact-planned | head -n1)"; [ -n "$FPID" ] && break; sleep 0.1; done
  # An entry that already ended (zombie or gone) had a flow that finished before it was found: not a missing child.
  if [ -z "$FPID" ]; then
    case "$(awk '/^State:/ { print $2 }' "/proc/$HPID/status" 2>/dev/null)" in
      ''|Z) FPID=0 ;;
      *) bad "pc-bg-flow-pid" "the planned flow is a child of the entry" "no child after 5 s" ;;
    esac
  fi
}
# pc_wait <seconds>: RC = the hook's exit status, or `timeout` (the hook is then killed)
pc_wait() {
  local i
  for ((i = 0; i < $1 * 10; i++)); do kill -0 "$HPID" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$HPID" 2>/dev/null; then
    pkill -P "$HPID" 2>/dev/null; kill -9 "$HPID" 2>/dev/null; wait "$HPID" 2>/dev/null; RC=timeout
  else
    wait "$HPID"; RC=$?
  fi
}
absent() { [ -e "$1" ] && echo present || echo absent; }
# until_ok <seconds> <command...>: polls the command every 0.1 s until it succeeds
# (then waits 0.2 s more, so a just-started sleep is being waited for); 1 on timeout
until_ok() {
  local n=$(( $1 * 10 )) i; shift
  for ((i = 0; i < n; i++)); do "$@" && { sleep 0.2; return 0; }; sleep 0.1; done
  return 1
}
# in_sleep: the background planned flow is inside one of its sleeps
in_sleep() { [ -n "$FPID" ] && pgrep -P "$FPID" -x sleep >/dev/null; }
switched() { grep '^cswap switch' "$FAKE_LOG" 2>/dev/null; }
# excluded: how many helper calls of this run carried --exclude
excluded() { grep -c -e '--exclude' "$FAKE_LOG" 2>/dev/null; }
pc_cur() { printf 'usage KEY1 50 %s 20 %s 97 99 %s 3\n' "$1" $R7 "${2:-120}" > "$T/current"; }

# the helper's planned query says `switch 2` -> switch, then 繼續
pchist 20 10; pc_cur $R5
printf 'usage KEY2 10 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current-alt"
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 > "$T/accounts"
echo 'switch 2' > "$T/planned"
export STUB_SIDE="grep -q '^cswap switch 2' \"\$FAKE_LOG\" && cp \"$T/current-alt\" \"\$STUB_CURRENT\"; \"$T/apply-switch\""
pc_bg; pc_wait 10
unset STUB_SIDE
ck "pc-switch-rc" "0" "$RC"
ck "pc-switch-switched" "cswap switch 2" "$(switched)"
ck "pc-switch-no-exclude" "0" "$(excluded)"
ck "pc-switch-sent" "$EXP_CONT" "$(sent)"
st_all "pc-switch-state" "phase=continuing suppress=0"
no_stdout "pc-switch-quiet"

# A round is on (the board exists) and nobody has to compact: __pick_switch joins it. The
# switch is made once and the board is gone afterwards (the switch ended the round).
pchist 20 10; pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n3 KEY3 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 $R5 $R7 > "$T/accounts"
echo 'switch 3' > "$T/planned"
printf 'started %s\n' "$(date +%s)" > "$SC_TMP_BASE/smart-compact-round"
export STUB_SIDE="\"$T/apply-switch\""
pc_bg; pc_wait 10
unset STUB_SIDE
BOARD_AFTER="$(absent "$SC_TMP_BASE/smart-compact-round")"
rm -f "$SC_TMP_BASE/smart-compact-round"
: > "$T/accounts"; : > "$T/planned"
ck "pick-switch-joins-round-rc" "0" "$RC"
ck "pick-switch-joins-round" "cswap switch 3" "$(switched)"
ck "pick-switch-joins-round-board-gone" "absent" "$BOARD_AFTER"
ck "pick-switch-joins-round-sent" "$EXP_CONT" "$(sent)"

# A round starts while `planned` is being asked (the stub makes the board during that call) and another
# session is compacting on it: __pick_switch joins the round, so it waits for that session and switches
# nothing until the wait is over. The user takes over meanwhile (standby): the hook ends, nothing is
# switched or sent. The board stays for the other session, without this one's line (it is working again).
pchist 20 10; pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n3 KEY3 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 $R5 $R7 > "$T/accounts"
echo 'switch 3' > "$T/planned"
rm -f "$SC_TMP_BASE/smart-compact-round"
export SMART_COMPACT_ROUND_POLL_SEC=1
export STUB_SIDE='[ "$1" = planned ] && [ ! -e "$SC_TMP_BASE/smart-compact-round" ] && printf "started %s\nsession other compacting %s\n" "$(date +%s)" "$(date +%s)" > "$SC_TMP_BASE/smart-compact-round"; "'"$T"'/apply-switch"'
pc_bg; until_ok 5 in_sleep
sleep 1.5
ck "pick-switch-joins-round-waits" "|present|waiting" "$(switched)|$(absent "$SC_TMP_BASE/smart-compact-round")|$(st phase)"
ck "pick-switch-joins-round-list-written" "present" "$(absent "$SC_TMP_BASE/smart-compact-round-list.sess1")" "the waiting gate wrote this session's list file for the statusline"
printf 'phase=standby\n' >> "$SDIR/smart-compact-state"
pc_wait 8
unset STUB_SIDE SMART_COMPACT_ROUND_POLL_SEC
ck "list-dropped-on-abort-planned" "absent" "$(absent "$SC_TMP_BASE/smart-compact-round-list.sess1")" "the user took the session back (standby): the gate aborts, and the list file is gone while the board stays"
BOARD_MARK="$(grep -c '^session sess1 ' "$SC_TMP_BASE/smart-compact-round" 2>/dev/null)|$(grep -c '^session other ' "$SC_TMP_BASE/smart-compact-round" 2>/dev/null)"
rm -f "$SC_TMP_BASE/smart-compact-round"
: > "$T/accounts"; : > "$T/planned"
ck "pick-switch-joins-round-abort-rc" "0" "$RC"
ck "pick-switch-joins-round-abort-switched" "" "$(switched)"
ck "pick-switch-joins-round-abort-sent" "" "$(sent)"
ck "pick-switch-joins-round-abort-left" "0|1" "$BOARD_MARK"

# the same wait, but the user's prompt arrives (UserPromptSubmit while waiting: in a turn that auto-compacted,
# Claude Code fires it at Enter, during PostCompact; #101). The session has compacted, so the round has no
# reason to wait for it: its `compacted` line stays (no __round_leave), the hook ends at once, nothing is
# switched or sent, and the flow is back in standby.
pchist 20 10; pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n3 KEY3 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 $R5 $R7 > "$T/accounts"
echo 'switch 3' > "$T/planned"
rm -f "$SC_TMP_BASE/smart-compact-round"
export SMART_COMPACT_ROUND_POLL_SEC=30
export STUB_SIDE='[ "$1" = planned ] && [ ! -e "$SC_TMP_BASE/smart-compact-round" ] && printf "started %s\nsession other compacting %s\n" "$(date +%s)" "$(date +%s)" > "$SC_TMP_BASE/smart-compact-round"; "'"$T"'/apply-switch"'
pc_bg; until_ok 5 in_sleep
UPS_START=$(date +%s%N)
jq -n --arg tp "$TP" --arg cwd "$T/cwd" \
  '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "UserPromptSubmit", prompt: "look at this first"}' \
  | "$T/hooks/smart-compact.sh" > "$T/ups-out" 2>/dev/null; UPS_RC=$?
pc_wait 5
UPS_MS=$(( ($(date +%s%N) - UPS_START) / 1000000 ))
unset STUB_SIDE SMART_COMPACT_ROUND_POLL_SEC
BOARD_MARK="$(sed -n 's/^session sess1 \([a-z]*\) .*/\1/p' "$SC_TMP_BASE/smart-compact-round" 2>/dev/null)|$(grep -c '^session other ' "$SC_TMP_BASE/smart-compact-round" 2>/dev/null)"
rm -f "$SC_TMP_BASE/smart-compact-round" "$SC_TMP_BASE"/smart-compact-round-list.*
: > "$T/accounts"; : > "$T/planned"
# (guard rows: -keeps-compacted, -nothing-sent and -standby pass on the hook before #101 too, there the
# 30 s poll keeps the old hook from leaving the round within the row; -hook-ended and the short-poll row
# below are the ones that tell)
ck "waiting-prompt-keeps-compacted" "compacted|1" "$BOARD_MARK"
ck "waiting-prompt-hook-ended" "ended (ups rc=0 out=)" "$([ "$RC" != timeout ] && [ "$UPS_MS" -lt 5000 ] && echo ended || echo "still running ($RC, ${UPS_MS}ms)") (ups rc=$UPS_RC out=$(cat "$T/ups-out"))"
ck "waiting-prompt-nothing-sent" "|" "$(switched)|$(sent)"
st_all "waiting-prompt-standby" "phase=standby pc_pid=0"
st_all "waiting-prompt-takeover-marked" "suppress=1 suppress_takeover=1"
# (the same with a 1 s poll: a hook that only noticed the takeover at its next look would leave the round by
# then; the prompt's SIGTERM gets there first, so the line stays)
pchist 20 10; pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n3 KEY3 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 $R5 $R7 > "$T/accounts"
echo 'switch 3' > "$T/planned"
rm -f "$SC_TMP_BASE/smart-compact-round"
export SMART_COMPACT_ROUND_POLL_SEC=1
export STUB_SIDE='[ "$1" = planned ] && [ ! -e "$SC_TMP_BASE/smart-compact-round" ] && printf "started %s\nsession other compacting %s\n" "$(date +%s)" "$(date +%s)" > "$SC_TMP_BASE/smart-compact-round"; "'"$T"'/apply-switch"'
pc_bg; until_ok 5 in_sleep
jq -n --arg tp "$TP" --arg cwd "$T/cwd" \
  '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "UserPromptSubmit", prompt: "look at this first"}' \
  | "$T/hooks/smart-compact.sh" > "$T/ups-out" 2>/dev/null
pc_wait 5; sleep 1.5
unset STUB_SIDE SMART_COMPACT_ROUND_POLL_SEC
BOARD_MARK="$(sed -n 's/^session sess1 \([a-z]*\) .*/\1/p' "$SC_TMP_BASE/smart-compact-round" 2>/dev/null)|$(grep -c '^session other ' "$SC_TMP_BASE/smart-compact-round" 2>/dev/null)"
rm -f "$SC_TMP_BASE/smart-compact-round" "$SC_TMP_BASE"/smart-compact-round-list.*
: > "$T/accounts"; : > "$T/planned"
ck "waiting-prompt-keeps-compacted-short-poll" "compacted|1|" "$BOARD_MARK|$(sent)"
# the prompt arrives while `cswap switch` runs: the switch is not cut halfway (the signal waits until the
# switch and its board bookkeeping are done), then the hook ends in standby without a key
pchist 20 10; pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 > "$T/accounts"
echo 'switch 2' > "$T/planned"
rm -f "$SC_TMP_BASE/smart-compact-round"
export STUB_SIDE="\"$T/apply-switch\"" STUB_SWITCH_SLEEP=2
pc_bg; until_ok 5 switched
jq -n --arg tp "$TP" --arg cwd "$T/cwd" \
  '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "UserPromptSubmit", prompt: "look at this first"}' \
  | "$T/hooks/smart-compact.sh" > "$T/ups-out" 2>/dev/null
pc_wait 8
unset STUB_SIDE STUB_SWITCH_SLEEP
ACTIVE="$(awk '$3 == 1 { print $1 }' "$T/accounts")"
BOARD_AFTER="$(absent "$SC_TMP_BASE/smart-compact-round")"
rm -f "$SC_TMP_BASE/smart-compact-round" "$SC_TMP_BASE"/smart-compact-round-list.*
: > "$T/accounts"; : > "$T/planned"
ck "waiting-prompt-during-switch" "active=2 board=absent rc=1 sent=" "active=$ACTIVE board=$BOARD_AFTER rc=$RC sent=$(sent)"
st_all "waiting-prompt-during-switch-state" "phase=standby suppress=1 pc_pid=0"
# pc_pid is no live smart-compact-planned PostCompact of this waiting (gone, another program, or a
# smart-compact-planned process that started at another time than the one recorded): nothing is signalled,
# the takeover is the plain one
sleep 0 & DEAD=$!; wait "$DEAD"
bash -c 'exec -a smart-compact-planned-other sleep 60' & OTHER=$!; KILLS+=("$OTHER")
for v in "dead:$DEAD:0" "foreign:$CLEAN_PID:0" "other-start:$OTHER:1"; do
  IFS=: read -r name pid start <<< "$v"
  set_state phase=waiting kind=planned pc_pid="$pid" pc_start="$start" armed_key=K armed_win=5h armed_resets=7
  send UserPromptSubmit --arg prompt "look at this first"
  st_all "waiting-prompt-pid-$name" "phase=standby suppress=1 pc_pid=0"
done
ck "waiting-prompt-pid-not-signalled" "alive|alive" "$(kill -0 "$CLEAN_PID" 2>/dev/null && echo alive)|$(kill -0 "$OTHER" 2>/dev/null && echo alive)"

# the same wait, ended by a kill (what `smart-compact unhold` sends): the list file goes with the hook
pchist 20 10; pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n3 KEY3 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 $R5 $R7 > "$T/accounts"
echo 'switch 3' > "$T/planned"
rm -f "$SC_TMP_BASE/smart-compact-round" "$SC_TMP_BASE"/smart-compact-round-list.*
export SMART_COMPACT_ROUND_POLL_SEC=1
export STUB_SIDE='[ "$1" = planned ] && [ ! -e "$SC_TMP_BASE/smart-compact-round" ] && printf "started %s\nsession other compacting %s\n" "$(date +%s)" "$(date +%s)" > "$SC_TMP_BASE/smart-compact-round"; "'"$T"'/apply-switch"'
pc_bg; until_ok 5 in_sleep
sleep 1.5
TERM_BEFORE="$(absent "$SC_TMP_BASE/smart-compact-round-list.sess1")"
kill -TERM "$HPID"; pc_wait 3
unset STUB_SIDE SMART_COMPACT_ROUND_POLL_SEC
TERM_AFTER="$(absent "$SC_TMP_BASE/smart-compact-round-list.sess1")|$(absent "$SC_TMP_BASE/smart-compact-round")"
rm -f "$SC_TMP_BASE/smart-compact-round" "$SC_TMP_BASE"/smart-compact-round-list.*
: > "$T/accounts"; : > "$T/planned"
ck "list-dropped-on-signal-planned" "present|1|absent|present" "$TERM_BEFORE|$RC|$TERM_AFTER" "a planned hook waiting in a round gets TERM: it exits 1, its list file is gone, the board stays"

# #2 is usable in `accounts`, but planned does not say `switch <n>` -> no switch, 繼續.
# `switch` without a number is no switch either.
for ans in stay error:boom error:cswap_list_failed '' 'switch' 'switch x' 'switch 2x'; do
  printf '%s\n' "$ans" > "$T/planned"
  pc_bg; pc_wait 10
  ck "pc-planned-[$ans]-switched" "" "$(switched)"
  ck "pc-planned-[$ans]-sent" "$EXP_CONT" "$(sent)"
done
: > "$T/planned"; : > "$T/accounts"

# planned answers nothing -> no switch, 繼續
pc_bg; pc_wait 10
ck "pc-no-alt-switched" "" "$(switched)"
ck "pc-no-alt-sent" "$EXP_CONT" "$(sent)"
st_all "pc-no-alt-state" "phase=continuing"

# the helper fails during the gate -> 繼續 at once
pchist 20; pc_cur $R5
export STUB_GATE='printf error:boom'
pc_bg; pc_wait 3
unset STUB_GATE
ck "pc-gate-error-rc" "0" "$RC"
ck "pc-gate-error-sent" "$EXP_CONT" "$(sent)"
ck "pc-gate-error-no-hold" "absent" "$(absent "$PCH")"

# budget 2 (pchist 20) and the window's reset still ahead, but the gate lets the account through:
# 繼續 goes out at once. The budget no longer holds it back, and no hold file is written.
pchist 20; pc_cur $R5
echo stay > "$T/planned"
pc_bg; pc_wait 5
: > "$T/planned"
ck "pc-low-budget-sent-rc" "0" "$RC"
ck "pc-low-budget-sent" "$EXP_CONT" "$(sent)"
st_all "pc-low-budget-sent-state" "phase=continuing"
ck "pc-low-budget-sent-no-hold" "absent" "$(absent "$PCH")"
ck "pc-low-budget-sent-quiet" "" "$(grep 'waiting for budget' "$T/err")"

# A checkpoint-hold-until an older version left behind (an hour ahead, and written
# again after the hook started, so no start-up cleanup could remove it) does not delay
# 繼續. `current` is empty here: the account is then unknown, the case the old wait
# honoured such a hold for.
: > "$T/current"
export STUB_SIDE="echo \$(( \$(date +%s) + 3600 )) > \"$PCH\""
pc_bg; pc_wait 5
unset STUB_SIDE
ck "pc-stale-hold-ignored-rc" "0" "$RC"
ck "pc-stale-hold-ignored" "$EXP_CONT" "$(sent)"
rm -f "$PCH"; pc_cur $R5

# the gate says wait (4 s) first, then ok -> 繼續 only after the gate let the account through
: > "$T/gate-asked"
export STUB_GATE="if [ -s \"$T/gate-asked\" ]; then :; else echo asked > \"$T/gate-asked\"; printf 'wait %s %s' \$(( \$(date +%s) + 4 )) \$(( \$(date +%s) + 4 )); fi"
pc_bg; until_ok 5 test -e "$GH"
ck "pc-gate-waits-then-sent-held" "" "$(sent)"
ck "pc-gate-waits-then-sent-phase" "waiting" "$(st phase)"
pc_wait 10
unset STUB_GATE
ck "pc-gate-waits-then-sent-rc" "0" "$RC"
ck "pc-gate-waits-then-sent" "$EXP_CONT" "$(sent)"
ck "pc-gate-waits-then-sent-asked-twice" "2" "$(grep -c '^helper $' "$FAKE_LOG")"
ck "pc-gate-waits-then-sent-hold-gone" "absent" "$(absent "$GH")"

# SIGTERM during the gate's wait -> exit 1 at once, standby+suppress
export STUB_GATE='printf "wait %s %s" $(( $(date +%s) + 100 )) $(( $(date +%s) + 90 ))'
pchist 20; pc_cur $R5
pc_bg armed_key=ARMK armed_win=5h armed_resets=77; until_ok 5 in_sleep
ck "pc-term-gate-hold-published" "present" "$(absent "$GH")"
kill -TERM "$HPID"; pc_wait 1
unset STUB_GATE
ck "pc-term-gate-rc" "1" "$RC"
st_all "pc-term-gate-state" "phase=standby suppress=1 suppress_key=ARMK suppress_win=5h suppress_resets=77"
ck "pc-term-gate-hold-gone" "absent" "$(absent "$GH")"
ck "pc-term-gate-nothing-sent" "" "$(sent)"

# the claude process ends during the gate's wait -> ends, nothing sent
# The gate waits 4 s (not 1: a second boundary or a busy machine must not let the
# wait run out before the row acts). The hold file holds the gate's deadline, so the
# row can tell that the hook was in its wait (-in-wait) and that the row acted before
# the deadline (-acted-in-wait): the gate noticed the change during the wait, it did
# not just sleep it out and find nothing to do. The hook itself only looks again when
# its sleep ends, so it exits at about the deadline, not before.
export STUB_GATE='printf "wait %s %s" $(( $(date +%s) + 4 )) $(( $(date +%s) + 4 ))'
new_claude; pc_bg; until_ok 5 test -e "$GH"
GATE_END="$(cat "$GH")"
kill -0 "$HPID" 2>/dev/null && st_phase="$(st phase)" || st_phase="hook-gone"
ck "pc-claude-gone-gate-in-wait" "waiting" "$st_phase"
kill "$CLAUDE_PID"; [ "$(date +%s)" -lt "$GATE_END" ] && acted=in-wait || acted=too-late
pc_wait 8
unset STUB_GATE
ck "pc-claude-gone-gate-rc" "0" "$RC"
ck "pc-claude-gone-gate-acted-in-wait" "in-wait" "$acted"
ck "pc-claude-gone-gate-nothing-sent" "" "$(sent)"
ck "pc-claude-gone-gate-hold-gone" "absent" "$(absent "$GH")"
export SC_CLAUDE_PID=$CLEAN_PID

# another hook sets standby during the gate's wait -> ends, nothing sent
# Same 4 s wait and the same two checks as the claude-gone row above.
export STUB_GATE='printf "wait %s %s" $(( $(date +%s) + 4 )) $(( $(date +%s) + 4 ))'
pc_bg; until_ok 5 test -e "$GH"
GATE_END="$(cat "$GH")"
kill -0 "$HPID" 2>/dev/null && st_phase="$(st phase)" || st_phase="hook-gone"
ck "pc-standby-gate-in-wait" "waiting" "$st_phase"
printf 'phase=standby\n' >> "$SDIR/smart-compact-state"; [ "$(date +%s)" -lt "$GATE_END" ] && acted=in-wait || acted=too-late
pc_wait 8
unset STUB_GATE
ck "pc-standby-gate-rc" "0" "$RC"
ck "pc-standby-gate-acted-in-wait" "in-wait" "$acted"
ck "pc-standby-gate-nothing-sent" "" "$(sent)"
ck "pc-standby-gate-phase" "standby" "$(st phase)"
ck "pc-standby-gate-hold-gone" "absent" "$(absent "$GH")"
pc_cur $R5

# The planned switch did not happen: `cswap switch 2` exits 1. Account 2 goes on
# the failed list, so the next `planned` carries --exclude 2 and names 3, which
# is switched to (and confirmed through `accounts`) -> 繼續 right away, no sleep.
pchist 20 10; pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n3 KEY3 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 $R5 $R7 > "$T/accounts"
printf 'switch 2\nswitch 3\n' > "$T/planned"
export STUB_SWITCH_RC_2=1
export STUB_SIDE="grep -q '^cswap switch 3' \"\$FAKE_LOG\" && cp \"$T/current-alt\" \"\$STUB_CURRENT\"; \"$T/apply-switch\""
pc_bg; pc_wait 10
unset STUB_SIDE STUB_SWITCH_RC_2
ck "pc-switch-fail-rc" "0" "$RC"
ck "pc-switch-fail-switched" "cswap switch 2|cswap switch 3" "$(switched | paste -sd'|')"
# (the round's re-ask once the right to switch is held carries the list too: the same line twice is fine)
ck "pc-switch-fail-excluded" "helper planned --exclude 2" "$(grep -e 'helper planned --exclude' "$FAKE_LOG" | sort -u)"
ck "pc-switch-fail-sent" "$EXP_CONT" "$(sent)"
ck "pc-switch-fail-quiet" "0" "$(grep -c 'switching to account' "$T/err")"
st_all "pc-switch-fail-state" "phase=continuing"

# `cswap switch 2` exits 1 although `accounts` shows 2 as active afterwards (the
# switch took, the exit code says otherwise): still a failure, so 2 is excluded
# and the next candidate 3 is switched to. Pins the exit-code check apart from
# the active-account check.
pchist 20 10; pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n3 KEY3 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 $R5 $R7 > "$T/accounts"
printf 'switch 2\nswitch 3\n' > "$T/planned"
export STUB_SWITCH_RC_2=1 APPLY_IGNORE_RC=1
export STUB_SIDE="grep -q '^cswap switch 3' \"\$FAKE_LOG\" && cp \"$T/current-alt\" \"\$STUB_CURRENT\"; \"$T/apply-switch\""
pc_bg; pc_wait 10
unset STUB_SIDE STUB_SWITCH_RC_2 APPLY_IGNORE_RC
ck "pc-switch-nonzero-exit-rc" "0" "$RC"
ck "pc-switch-nonzero-exit-switched" "cswap switch 2|cswap switch 3" "$(switched | paste -sd'|')"
ck "pc-switch-nonzero-exit-excluded" "helper planned --exclude 2" "$(grep -e 'helper planned --exclude' "$FAKE_LOG" | sort -u)"
ck "pc-switch-nonzero-exit-sent" "$EXP_CONT" "$(sent)"
: > "$T/accounts"; : > "$T/planned"; pc_cur $R5

# `cswap switch 2` exits 0 but `accounts` still shows 1 as active (the switch did
# not take effect) -> 2 is excluded too. The next `planned` carries the list and the
# helper has nothing else to name, so there is no second switch, and 繼續 goes out.
pchist 20 10; pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 > "$T/accounts"
echo 'switch 2' > "$T/planned"
export STUB_GATE='printf ok'
pc_bg; pc_wait 10
unset STUB_GATE
ck "pc-confirm-fail-rc" "0" "$RC"
ck "pc-confirm-fail-switched-once" "cswap switch 2" "$(switched)"
# every `planned` after the switch carries the list (the two before ran before 2 failed: the question and the
# re-ask once the round's right to switch is held)
ck "pc-confirm-fail-excluded" "2 later-ones-carry-it" "$(grep -c -e 'helper planned$' "$FAKE_LOG") $(
  grep -q -e 'helper planned --exclude 2$' "$FAKE_LOG" && echo later-ones-carry-it)"
ck "pc-confirm-fail-sent" "$EXP_CONT" "$(sent)"
# the failed switch left the board with failed 2 (and this session compacted); the gate that follows
# hears ok, asks `planned --exclude 2`, hears stay and ends the round
ck "pc-confirm-fail-board-cleared" "absent" "$(absent "$SC_TMP_BASE/smart-compact-round")"
ck "pc-confirm-fail-quiet" "0" "$(grep -c 'switching to account' "$T/err")"
: > "$T/accounts"; : > "$T/planned"; pc_cur $R5

# One PostCompact wait shares one failed list between __pick_switch's `planned` and the
# gate. `planned` names 2 and `cswap switch 2` fails; the gate's question then carries
# --exclude 2 (the stub's gate answers `switch 2` only to a question without it), so 2 is
# not switched to a second time, and 繼續 goes out.
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 > "$T/accounts"
echo 'switch 2' > "$T/planned"
export STUB_SWITCH_RC_2=1 STUB_GATE='[ "$1" = --exclude ] && printf ok || echo "switch 2"'
pc_bg; pc_wait 10
unset STUB_SWITCH_RC_2 STUB_GATE
ck "pc-shared-failed-planned-rc" "0" "$RC"
ck "pc-shared-failed-planned-switched-once" "cswap switch 2" "$(switched)"
ck "pc-shared-failed-planned-gate-excludes" "helper --exclude 2" "$(grep -x -e 'helper --exclude 2' "$FAKE_LOG" | head -n1)"
ck "pc-shared-failed-planned-sent" "$EXP_CONT" "$(sent)"
ck "pc-shared-failed-planned-board-cleared" "absent" "$(absent "$SC_TMP_BASE/smart-compact-round")"
: > "$T/accounts"; : > "$T/planned"; pc_cur $R5

# `cswap switch 2` is slow and then fails; the user takes over (phase standby)
# while it runs. The failure goes on the round's board and the next candidate is
# asked for, but the gate's abort check (before every switch) ends the hook:
# nothing sent, no `cswap switch 3`.
pchist 20 10; pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n3 KEY3 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 $R5 $R7 > "$T/accounts"
printf 'switch 2\nswitch 3\n' > "$T/planned"
export STUB_SWITCH_RC=1 STUB_SWITCH_SLEEP=2
pc_bg; until_ok 5 grep -q '^cswap switch 2' "$FAKE_LOG"
printf 'phase=standby\n' >> "$SDIR/smart-compact-state"; pc_wait 8
unset STUB_SWITCH_RC STUB_SWITCH_SLEEP
ck "pc-switch-fail-takeover-rc" "0" "$RC"
ck "pc-switch-fail-takeover-switched" "cswap switch 2" "$(switched)"
ck "pc-switch-fail-takeover-nothing-sent" "" "$(sent)"
ck "pc-switch-fail-takeover-phase" "standby" "$(st phase)"
: > "$T/accounts"; : > "$T/planned"; pc_cur $R5

# SIGTERM while the helper's `planned` hangs (a stuck `cswap list`) -> the hook
# ends at once instead of after the helper, standby + suppress like any other wait
pchist 20; pc_cur $R5
export STUB_SIDE='[ "$1" = planned ] && sleep 5'
pc_bg armed_key=ARMK armed_win=5h armed_resets=77; until_ok 5 grep -q 'helper planned' "$FAKE_LOG"
kill -TERM "$HPID"; pc_wait 1
unset STUB_SIDE
ck "pc-term-planned-rc" "1" "$RC"
st_all "pc-term-planned-state" "phase=standby suppress=1 suppress_key=ARMK suppress_win=5h suppress_resets=77"
ck "pc-term-planned-nothing-sent" "" "$(sent)"

# SIGTERM while the main path holds the state lock -> no deadlock, exit 1
pchist 9
export SC_TEST_CS_SLEEP=1.5
pc_bg; until_ok 5 in_sleep
kill -TERM "$HPID"; pc_wait 2
unset SC_TEST_CS_SLEEP
ck "pc-term-in-lock-rc" "1" "$RC"
st_all "pc-term-in-lock-state" "phase=standby suppress=1"
ck "pc-term-in-lock-nothing-sent" "" "$(sent)"

# SIGTERM between the text and the CR of 繼續 -> both keys still go out, then exit 1
mkdir -p "$T/termbin"
cat > "$T/termbin/tmux" <<'TERMT'
#!/usr/bin/env bash
"$TESTS_DIR/fakes/tmux" "$@"; rc=$?
case " $* " in *" send-keys "*繼續*) kill -TERM "$PPID" ;; esac
exit $rc
TERMT
chmod +x "$T/termbin/tmux"
iso_guard "$T/termbin:$PATH" "$T/termbin"
pchist 9
OLDPATH="$PATH"; PATH="$T/termbin:$PATH"
pc_bg; pc_wait 5
PATH="$OLDPATH"
ck "pc-term-in-send-rc" "1" "$RC"
ck "pc-term-in-send-both-keys" "$EXP_CONT" "$(sent)"
ck "pc-term-in-send-state" "continuing" "$(st phase)"

# a draft in the input box at send time -> takeover, nothing sent; unsure -> inputbox_fail
pchist 9
FAKE_SCREEN="$T/screen-draft" FAKE_CURSOR="7 1 0"
pc_bg; pc_wait 5
ck "pc-draft-nothing-sent" "" "$(sent)"
st_all "pc-draft-state" "phase=standby suppress=1 inputbox_fail=0"
FAKE_SCREEN="$T/screen-none" FAKE_CURSOR="2 1 0"
pc_bg; pc_wait 5
ck "pc-unsure-nothing-sent" "" "$(sent)"
st_all "pc-unsure-state" "phase=standby suppress=1 inputbox_fail=1"
FAKE_SCREEN="$T/screen-empty"
pc_bg inputbox_fail=1; pc_wait 5
st_all "pc-empty-resets-inputbox-fail" "phase=continuing inputbox_fail=0"

# a queued message (#101): the user sent something during PostCompact. Claude Code sends it once the hook
# is over, so 繼續 would pile onto it: the user took over (standby, suppress), nothing sent, and the box was
# read fine (no inputbox_fail)
QL='  ⎿  Queued · ctrl+x ctrl+s to send now'
printf '%s\n%s\n%s\n❯%sPress up to edit queued messages\n%s\n' '❯ during-hook' "$QL" "$RULE" "$NB" "$RULE" > "$T/screen-queued"
printf '%s\n%s\n%s\n❯%s\n%s\n' '❯ an earlier prompt' '' "$RULE" "$NB" "$RULE" > "$T/screen-empty3"
FAKE_SCREEN="$T/screen-queued" FAKE_CURSOR="2 3 0"
pc_bg; pc_wait 5
ck "pc-queued-nothing-sent" "" "$(sent)"
st_all "pc-queued-state" "phase=standby suppress=1 inputbox_fail=0"
# the race: the message gets queued after the box check that chose 繼續 (capture 1), before the key goes in.
# The last look right before the key (capture 2) sees it: the same takeover, nothing sent.
cp "$T/screen-empty3" "$T/screen-live"; FAKE_SCREEN="$T/screen-live"; rm -f "$T/ncap"
export FAKE_ON_CAPTURE="n=\$(( \$(cat '$T/ncap' 2>/dev/null || echo 0) + 1 )); echo \$n > '$T/ncap'; [ \$n -ge 2 ] && cp '$T/screen-queued' '$T/screen-live'; true"
pc_bg; pc_wait 5
ck "pc-queued-race-nothing-sent" "" "$(sent)"
st_all "pc-queued-race-state" "phase=standby suppress=1 inputbox_fail=0"
# (with nothing queued the same run sends 繼續 after two captures, so the row above hit the last look; the third
# capture is the look that shows 繼續 in the box before its CR, #143)
cp "$T/screen-empty3" "$T/screen-live"; rm -f "$T/ncap"
export FAKE_ON_CAPTURE="n=\$(( \$(cat '$T/ncap' 2>/dev/null || echo 0) + 1 )); echo \$n > '$T/ncap'; true"
pc_bg; pc_wait 5
ck "pc-queued-race-control" "$EXP_CONT|3" "$(sent)|$(cat "$T/ncap")"
# the last look finds no box (unsure): the same takeover as the first look's unsure, with inputbox_fail
cp "$T/screen-empty3" "$T/screen-live"; rm -f "$T/ncap"
export FAKE_ON_CAPTURE="n=\$(( \$(cat '$T/ncap' 2>/dev/null || echo 0) + 1 )); echo \$n > '$T/ncap'; [ \$n -ge 2 ] && cp '$T/screen-none' '$T/screen-live'; true"
pc_bg; pc_wait 5
ck "pc-last-look-unsure-nothing-sent" "" "$(sent)"
st_all "pc-last-look-unsure-state" "phase=standby suppress=1 inputbox_fail=1"
# (#143) 繼續 is typed (under the lock) but the box never shows it (nothing draws what was typed): no CR. Past
# SMART_COMPACT_SEND_GRACE_SEC its pid is in box_wait_pid (smart-compact status and the statusline read it as a box
# that cannot be read), and once the wait is over it gives up and box_wait_pid is 0 again
cp "$T/screen-empty3" "$T/screen-live"; rm -f "$T/bw-seen"
export FAKE_ON_CAPTURE="sed -n 's/^box_wait_pid=//p' '$SDIR/smart-compact-state' >> '$T/bw-seen'; true"
FAKE_ECHO_TYPED='' SMART_COMPACT_TYPED_WAIT_SEC=3 pc_bg; pc_wait 10
ck "pc-continue-unseen-no-cr" "tmux -S $SOCK send-keys -l -t %3 繼續" "$(sent)"
ck "pc-continue-unseen-box-wait" "yes" "$(grep -qv '^0$' "$T/bw-seen" 2>/dev/null && echo yes || cat "$T/bw-seen")"
st_all "pc-continue-unseen-state" "phase=continuing box_wait_pid=0"
# the box shows 繼續 only after a long wait (late_box above): continuing, 500 s old by then, is not timed out
# by the hook that runs meanwhile, so the CR goes out, and continuing's 120 s start again from it
printf '%s\n%s\n%s\n❯%s繼續\n%s\n' '❯ an earlier prompt' '' "$RULE" "$NB" "$RULE" > "$T/screen-cont-typed"
cp "$T/screen-empty3" "$T/screen-live"; rm -f "$T/late-once" "$T/late-mid-phase"
unset FAKE_ON_CAPTURE
T_LATE=$(date +%s)
FAKE_ECHO_TYPED='' LATE_SCREEN="$T/screen-cont-typed" FAKE_ON_CAPTURE="$T/late-box" pc_bg; pc_wait 15
ck "pc-continue-late-box-cr" "$EXP_CONT" "$(sent)"
ck "pc-continue-late-box-not-expired-meanwhile" "continuing" "$(cat "$T/late-mid-phase" 2>/dev/null)"
st_all "pc-continue-late-box-state" "phase=continuing box_wait_pid=0 suppress=0"
[ "$(st phase_at)" -ge "$T_LATE" ] && pass "pc-continue-late-box-phase-at-reset" "phase_at restarts when the CR goes out" || bad "pc-continue-late-box-phase-at-reset" ">= $T_LATE" "$(st phase_at)"
# the user's prompt arrives after the flow wrote continuing, before 繼續 (here: during the last look). Its
# UserPromptSubmit takes the session over, and 繼續 goes out only while continuing is still the flow's own
# (read under the lock it is sent under): nothing sent
cp "$T/screen-empty3" "$T/screen-live"; rm -f "$T/ncap"
jq -n --arg tp "$TP" --arg cwd "$T/cwd" \
  '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "UserPromptSubmit", prompt: "look at this first"}' > "$T/ups.json"
export FAKE_ON_CAPTURE="n=\$(( \$(cat '$T/ncap' 2>/dev/null || echo 0) + 1 )); echo \$n > '$T/ncap'; [ \$n = 2 ] && '$T/hooks/smart-compact.sh' < '$T/ups.json' > /dev/null 2>&1; true"
pc_bg; pc_wait 5
ck "pc-continuing-prompt-race-nothing-sent" "" "$(sent)"
st_all "pc-continuing-prompt-race-state" "phase=standby suppress=1"
# the same race run in parallel, with barriers (review rounds 2 and 3): PostCompact has written continuing and
# stops at its last look (B1 waits for $T/go). The prompt hook runs alongside. The moment it asks the stub
# helper for `current` (before its lock, after it, wherever), the stub opens B1 and waits for PostCompact to
# end, so PostCompact takes the lock during that query. The takeover must already be on the file by then
# (written under the prompt hook's first lock, before any helper): PostCompact finds standby under its lock
# and sends nothing.
cp "$T/screen-empty3" "$T/screen-live"; rm -f "$T/ncap" "$T/go" "$T/at-last-look"
export FAKE_ON_CAPTURE="n=\$(( \$(cat '$T/ncap' 2>/dev/null || echo 0) + 1 )); echo \$n > '$T/ncap'; if [ \$n = 2 ]; then touch '$T/at-last-look'; for i in \$(seq 100); do [ -e '$T/go' ] && break; sleep 0.1; done; fi; true"
pc_bg; echo "$HPID" > "$T/hpid"
until_ok 5 test -e "$T/at-last-look"
STUB_SIDE='[ "$1" = current ] && [ ! -e "'"$T"'/go" ] && { touch "'"$T"'/go"; p=$(cat "'"$T"'/hpid"); for i in $(seq 50); do kill -0 "$p" 2>/dev/null || break; sleep 0.1; done; }; true' \
  "$T/hooks/smart-compact.sh" < "$T/ups.json" > /dev/null 2>&1
touch "$T/go"
pc_wait 8
ck "pc-continuing-prompt-parallel-nothing-sent" "" "$(sent)"
st_all "pc-continuing-prompt-parallel-state" "phase=standby suppress=1"
unset FAKE_ON_CAPTURE
FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0"

# b4-loop-guard: a planned compact that came back with `stay` and sent 繼續, then the next completed
# unit with a budget of 1. The context is now 120000 (after the boundary), so the flow stays in
# standby instead of arming and compacting once per unit.
pchist 20; pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 > "$T/accounts"
echo stay > "$T/planned"
pc_bg; pc_wait 10
ck "b4-loop-guard-sent" "$EXP_CONT" "$(sent)"
st_all "b4-loop-guard-continuing" "phase=continuing"
send UserPromptSubmit --arg prompt "繼續"
st_all "b4-loop-guard-keyed" "phase=standby suppress=0"
: > "$T/accounts"; : > "$T/planned"; pc_cur $R5
seed 40 1; units 2
tp_put "$(tpa 0 300000 0)" '{"type":"system","subtype":"compact_boundary"}' '{"type":"user","message":{"role":"user","content":"summary"}}' "$(tpa 0 120000 0)"
wrote
st_all "b4-loop-guard" "phase=standby"
no_stdout "b4-loop-guard-quiet"
rm -f "$TP"

# PostCompact outside compacting does nothing
for ph in standby armed waiting continuing; do
  set_state phase=$ph; : > "$FAKE_LOG"
  send PostCompact --arg trigger manual
  ck "pc-in-$ph" "$ph|" "$(st phase)|$(cat "$FAKE_LOG")"
  no_stdout "pc-in-$ph-quiet"
done
unset FAKE_SCREEN FAKE_CURSOR

# ---- copy mode after the compact and before a CR (#150 round 1): the planned flow waits for the user ----
# The pane's own screen as in the copy mode rows of the Notification section (cm_*); the PostCompact hook in the
# background (pc_bg), its follower killed on exit.
unset FAKE_ON_CAPTURE
export FAKE_SCREEN_DIR="$CMD_DIR" SMART_COMPACT_BOX_POLL_SEC=0.2
export FAKE_ON_SEND='case " $* " in *" -X cancel "*) echo "2 1 0" > "$FAKE_SCREEN_DIR/%3.cursor" ;; esac'
# cm_pc <screen> <cursor> [state...]: the pane drawn so, then PostCompact to its end (RC); its follower is killed on exit
cm_pc() {
  cp "$T/screen-$1" "$CMD_DIR/%3"; printf '%s\n' "$2" > "$CMD_DIR/%3.cursor"; rm -f "$CMD_DIR/%3.copy"
  shift 2
  pchist 9
  pc_bg "$@"; pc_wait 10
  case "$(st box_wait_pid)" in ''|0) ;; *) KILLS+=("$(st box_wait_pid)") ;; esac
}
# 繼續 is due after the compact but the pane is in copy mode: no takeover, no suppress, the hook ends and a follower
# waits in continuing, which does not time out meanwhile
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_pc empty "2 1 1"
ck "pc-copy-mode-rc" "0" "$RC"
ck "pc-copy-mode-nothing-sent" "" "$(sent)"
st_all "pc-copy-mode-waits" "phase=continuing suppress=0 inputbox_fail=0"
cm_alive && pass "pc-copy-mode-follower" "box_wait_pid runs" || bad "pc-copy-mode-follower" "a live box_wait_pid" "$(st box_wait_pid)"
ck "pc-copy-mode-no-ttl" "kept" "$(cm_ttl_later)"
# the user leaves copy mode with the box empty: 繼續 at once, the phase stamped anew (it does not time out right after)
echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_sent || true
ck "pc-copy-mode-user-left-continue" "$EXP_CONT" "$(cm_keys)"
st_all "pc-copy-mode-user-left-state" "phase=continuing box_wait_pid=0"
[ $(( $(date +%s) - $(st phase_at) )) -lt 60 ] && pass "pc-copy-mode-user-left-stamped" "phase_at anew" || bad "pc-copy-mode-user-left-stamped" "phase_at within 60 s" "$(st phase_at)"
# idle for the idle time: copy mode is left (one cancel) and 繼續 goes out
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=1 cm_pc empty "2 1 1"
cm_until 10 cm_sent || true
ck "pc-copy-mode-idle-left" "1" "$(grep -c ' send-keys -t %3 -X cancel$' "$FAKE_LOG")"
ck "pc-copy-mode-idle-continue" "$EXP_CONT" "$(cm_keys)"
# the user leaves copy mode with a draft in the box: taken over as a draft at that look always is, nothing sent
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_pc empty "2 1 1"
cmp="$(st box_wait_pid)"
cp "$T/screen-draft" "$CMD_DIR/%3"; echo "7 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_phase standby || true
cm_until 5 cm_gone "$cmp" || true
ck "pc-copy-mode-draft-nothing-sent" "" "$(sent)"
st_all "pc-copy-mode-draft-takeover" "phase=standby suppress=1 inputbox_fail=0 box_wait_pid=0"
# the user sends a prompt meanwhile: continuing's takeover, the follower ends, nothing typed once copy mode is left
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_pc empty "2 1 1"
cmp="$(st box_wait_pid)"
SEND_CWD="$R" send UserPromptSubmit --arg prompt "one more thing"
echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" && pass "pc-copy-mode-prompt-follower-ends" "ended" || bad "pc-copy-mode-prompt-follower-ends" "ended" "still runs"
ck "pc-copy-mode-prompt-nothing-sent" "" "$(sent)"
st_all "pc-copy-mode-prompt-takeover" "phase=standby suppress=1"
# the last look right before the key (the second capture) finds copy mode: the same wait, no takeover
export FAKE_ON_CAPTURE="n=\$(( \$(cat '$T/ncap' 2>/dev/null || echo 0) + 1 )); echo \$n > '$T/ncap'; [ \$n = 2 ] && echo '2 1 1' > '$CMD_DIR/%3.cursor'; true"
rm -f "$T/ncap"
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_pc empty "2 1 0"
unset FAKE_ON_CAPTURE
ck "pc-copy-mode-last-look-nothing-sent" "" "$(sent)"
st_all "pc-copy-mode-last-look-waits" "phase=continuing suppress=0 inputbox_fail=0"
echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_sent || true
ck "pc-copy-mode-last-look-continue" "$EXP_CONT" "$(cm_keys)"
# copy mode entered after 繼續 is typed, before its CR: copy mode would take the CR, so it waits until copy mode is
# left (here by the user), then the CR goes out
export FAKE_ON_SEND='case " $* " in *" -X cancel "*) echo "2 1 0" > "$FAKE_SCREEN_DIR/%3.cursor" ;; *" -l -t %3 繼續 "*) echo "2 1 1" > "$FAKE_SCREEN_DIR/%3.cursor" ;; esac'
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
pchist 9
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 pc_bg
cm_until 5 grep -q -e '-l -t %3 繼續' "$FAKE_LOG" || true
sleep 1
ck "pc-copy-mode-before-cr-no-cr" "1" "$(cm_keys | wc -l | tr -d ' ')"
ck "pc-copy-mode-before-cr-hook-over" "1" "$(cm_until 5 cm_gone "$HPID" && echo 1)"
echo "2 1 0" > "$CMD_DIR/%3.cursor"
pc_wait 10
cm_until 5 cm_sent || true
cm_until 3 cm_phase continuing || true
ck "pc-copy-mode-before-cr-continue" "$EXP_CONT" "$(cm_keys)"
st_all "pc-copy-mode-before-cr-state" "phase=continuing box_wait_pid=0"
# the same for idle_prompt's /compact
export FAKE_ON_SEND='case " $* " in *" -X cancel "*) echo "2 1 0" > "$FAKE_SCREEN_DIR/%3.cursor" ;; *" -l -t %3 /compact "*) echo "2 1 1" > "$FAKE_SCREEN_DIR/%3.cursor" ;; esac'
seed 40
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
set_state phase=stopped; : > "$FAKE_LOG"
( SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 SEND_CWD="$R" send Notification --arg notification_type idle_prompt ) & NPID=$!
KILLS+=("$NPID")
cm_until 5 grep -q -e '-l -t %3 /compact' "$FAKE_LOG" || true
sleep 1
ck "idle-copy-mode-before-cr-no-cr" "1" "$(cm_keys | wc -l | tr -d ' ')"
ck "idle-copy-mode-before-cr-hook-over" "1" "$(cm_until 5 cm_gone "$NPID" && echo 1)"
echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 10 cm_sent || true
wait "$NPID" 2>/dev/null
ck "idle-copy-mode-before-cr-compact" "$EXP_COMPACT" "$(cm_keys)"
st_all "idle-copy-mode-before-cr-state" "phase=to-compact box_wait_pid=0"
export FAKE_ON_SEND='case " $* " in *" -X cancel "*) echo "2 1 0" > "$FAKE_SCREEN_DIR/%3.cursor" ;; esac'
# (review) the follower asks the usage anew once copy mode is over: the hook saw room for a compact only (budget 4),
# the usage dropped meanwhile (budget 6), so 繼續 goes out
seed 10
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1"
printf 'usage KEY1 30 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current"
echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_sent || true
ck "planned-copy-mode-usage-asked-again" "$EXP_CONT" "$(cm_keys)"
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current"
seed 40
# ... and PostCompact's follower takes over with the account of now (another account since)
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_pc empty "2 1 1"
pchist 9 9
printf 'usage KEY2 50 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current"
cp "$T/screen-draft" "$CMD_DIR/%3"; echo "7 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_phase standby || true
st_all "pc-copy-mode-usage-asked-again" "phase=standby suppress=1 suppress_key=KEY2"
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current"
# (review) leaving stopped clears box_wait_pid; a follower of an earlier stopped types nothing into a new one
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1"
cmp="$(st box_wait_pid)"
SEND_CWD="$R" send PostToolUse --arg tool_name Read --argjson tool_input '{"file_path":"/etc/hostname"}'
st_all "planned-copy-mode-armed-clears" "phase=armed box_wait_pid=0"
printf '%s\n' phase=stopped "phase_at=$(( $(date +%s) + 5 ))" >> "$SDIR/smart-compact-state"
echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" && pass "planned-copy-mode-restopped-follower-ends" "ended" || bad "planned-copy-mode-restopped-follower-ends" "ended" "still runs"
ck "planned-copy-mode-restopped-nothing-sent" "" "$(sent)"
# ... nor when box_wait_pid names it again but the stopped is a new one (another phase_at)
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1"
cmp="$(st box_wait_pid)"
sleep 1.2
printf '%s\n' phase=armed phase=stopped "phase_at=$(( $(date +%s) + 5 ))" "box_wait_pid=$cmp" >> "$SDIR/smart-compact-state"
echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" && pass "planned-copy-mode-new-stopped-follower-ends" "ended" || bad "planned-copy-mode-new-stopped-follower-ends" "ended" "still runs"
ck "planned-copy-mode-new-stopped-nothing-sent" "" "$(sent)"
# (review) a live follower already waits (a second idle_prompt): the new one ends, the old one stays, no takeover
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 1" > "$CMD_DIR/%3.cursor"
set_state phase=stopped "box_wait_pid=$CLEAN_PID" box_wait_start=0; : > "$FAKE_LOG"
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 SEND_CWD="$R" send Notification --arg notification_type idle_prompt
cmn="$(sed -n 's/.*copy mode follower started (pid \([0-9]*\)).*/\1/p' "$SDIR/smart-compact-restore.log" 2>/dev/null | tail -n1)"
[ -n "$cmn" ] && KILLS+=("$cmn")
st_all "planned-copy-mode-second-waits" "phase=stopped suppress=0 box_wait_pid=$CLEAN_PID"
[ -n "$cmn" ] && cm_until 3 cm_gone "$cmn" && pass "planned-copy-mode-second-follower-ends" "ended" || bad "planned-copy-mode-second-follower-ends" "a started follower that ended" "pid '$cmn'"
cm_until 3 grep -q 'ended by its hook: another follower already waits' "$SDIR/smart-compact-restore.log"
ck "planned-copy-mode-second-log" "why noted|not a stuck call" "$(grep -q 'ended by its hook: another follower already waits' "$SDIR/smart-compact-restore.log" && echo 'why noted')|$(grep -q 'did not answer' "$SDIR/smart-compact-restore.log" && echo 'a stuck call' || echo 'not a stuck call')"
# (review) the forced flow takes the session over while the follower waits: it lets go, nothing typed
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1"
cmp="$(st box_wait_pid)"
printf '%s\n' kind=forced phase=queued box_wait_pid=0 >> "$SDIR/smart-compact-state"
echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" && pass "planned-copy-mode-forced-follower-ends" "ended" || bad "planned-copy-mode-forced-follower-ends" "ended" "still runs"
ck "planned-copy-mode-forced-nothing-sent" "" "$(sent)"
# (review) claude ends while the follower waits: it lets go, box_wait_pid back to 0, nothing typed
new_claude
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1"
cmp="$(st box_wait_pid)"
kill "$CLAUDE_PID"; wait "$CLAUDE_PID" 2>/dev/null
cm_until 5 cm_gone "$cmp" && pass "planned-copy-mode-claude-gone-follower-ends" "ended" || bad "planned-copy-mode-claude-gone-follower-ends" "ended" "still runs"
st_all "planned-copy-mode-claude-gone-state" "phase=stopped box_wait_pid=0"
ck "planned-copy-mode-claude-gone-nothing-sent" "" "$(sent)"
export SC_CLAUDE_PID=$CLEAN_PID
# (review) the follower cannot be recorded (the state cannot be written): it is ended and the box taken over as
# before (here that write fails too: nothing changes, nothing is sent)
if [ "$(id -u)" != 0 ]; then
  cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 1" > "$CMD_DIR/%3.cursor"
  set_state phase=stopped; : > "$FAKE_LOG"
  : > "$SDIR/smart-compact-state.lock"; : > "$SDIR/smart-compact-restore.log"; chmod 555 "$SDIR"
  SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 SEND_CWD="$R" send Notification --arg notification_type idle_prompt
  cmn="$(sed -n 's/.*copy mode follower started (pid \([0-9]*\)).*/\1/p' "$SDIR/smart-compact-restore.log" 2>/dev/null | tail -n1)"
  chmod 755 "$SDIR"
  [ -n "$cmn" ] && KILLS+=("$cmn")
  grep -q 'no follower could wait for it; taking over' "$T/err" && pass "planned-copy-mode-unrecorded-note" "a note" || bad "planned-copy-mode-unrecorded-note" "the takeover note" "$(cat "$T/err")"
  [ -n "$cmn" ] && cm_until 3 cm_gone "$cmn" && pass "planned-copy-mode-unrecorded-follower-ends" "ended" || bad "planned-copy-mode-unrecorded-follower-ends" "a started follower that ended" "pid '$cmn'"
  ck "planned-copy-mode-unrecorded-nothing-sent" "" "$(sent)"
  ck "planned-copy-mode-unrecorded-log" "why noted|not a stuck call" "$(grep -q 'ended by its hook: the state could not take it' "$SDIR/smart-compact-restore.log" && echo 'why noted')|$(grep -q 'did not answer' "$SDIR/smart-compact-restore.log" && echo 'a stuck call' || echo 'not a stuck call')"
else
  echo "SKIP [planned-copy-mode-unrecorded-*] running as root"
fi
# (review) tmux stops answering while the follower waits: it ends after SMART_COMPACT_FOLLOWER_TMUX_SEC and clears
# box_wait_pid, so stopped times out as usual
mkdir -p "$T/hangbin"
cat > "$T/hangbin/tmux" <<'HANG'
#!/usr/bin/env bash
[ -e "$HANG_FLAG" ] && sleep 30
exec "$TESTS_DIR/fakes/tmux" "$@"
HANG
chmod +x "$T/hangbin/tmux"
iso_guard "$T/hangbin:$PATH" "$T/hangbin"
export HANG_FLAG="$T/hang" TESTS_DIR; rm -f "$HANG_FLAG"
OLDPATH="$PATH"; PATH="$T/hangbin:$PATH"
SMART_COMPACT_FOLLOWER_TMUX_SEC=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1"
cmp="$(st box_wait_pid)"
touch "$HANG_FLAG"
cm_until 8 cm_gone "$cmp" && pass "planned-copy-mode-tmux-stuck-follower-ends" "ended" || bad "planned-copy-mode-tmux-stuck-follower-ends" "ended" "still runs"
rm -f "$HANG_FLAG"
PATH="$OLDPATH"
st_all "planned-copy-mode-tmux-stuck-state" "phase=stopped box_wait_pid=0"
ck "planned-copy-mode-tmux-stuck-ttl" "expired" "$(cm_ttl_later)"
ck "planned-copy-mode-tmux-stuck-nothing-sent" "" "$(sent)"
# (round 2) tmux stops answering while the follower types 繼續 under the state lock: it lets the lock go before it ends,
# box_wait_pid back to 0, continuing times out as usual (and later hooks are not held up)
HANG_SEND=1; export HANG_SEND
cat > "$T/hangbin/tmux" <<'HANG'
#!/usr/bin/env bash
if [ -e "$HANG_FLAG" ]; then
  if [ -z "${HANG_SEND:-}" ] || [[ " $* " == *" send-keys -l "* ]]; then sleep 30; fi
fi
exec "$TESTS_DIR/fakes/tmux" "$@"
HANG
export FAKE_ON_SEND='case " $* " in *" -X cancel "*) echo "2 1 0" > "$FAKE_SCREEN_DIR/%3.cursor" ;; esac'
OLDPATH="$PATH"; PATH="$T/hangbin:$PATH"
SMART_COMPACT_FOLLOWER_TMUX_SEC=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_pc empty "2 1 1"
cmp="$(st box_wait_pid)"
touch "$HANG_FLAG"
echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 10 cm_gone "$cmp" && pass "pc-copy-mode-send-stuck-follower-ends" "ended" || bad "pc-copy-mode-send-stuck-follower-ends" "ended" "still runs"
rm -f "$HANG_FLAG"; PATH="$OLDPATH"; unset HANG_SEND
flock -n -w 0 "$SDIR/smart-compact-state.lock" true && pass "pc-copy-mode-send-stuck-lock-free" "free" || bad "pc-copy-mode-send-stuck-lock-free" "free" "held"
kill -9 "$cmp" 2>/dev/null
st_all "pc-copy-mode-send-stuck-state" "phase=continuing box_wait_pid=0"
ck "pc-copy-mode-send-stuck-ttl" "expired" "$(cm_ttl_later)"
# (round 2) copy mode came before the CR; when it is over the box no longer holds only the typed text: no CR, taken
# over as a draft is
export FAKE_ON_SEND='case " $* " in *" -X cancel "*) echo "2 1 0" > "$FAKE_SCREEN_DIR/%3.cursor" ;; *" -l -t %3 繼續 "*) echo "2 1 1" > "$FAKE_SCREEN_DIR/%3.cursor" ;; esac'
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
pchist 9
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 pc_bg; pc_wait 10
cm_until 3 cm_alive || true
cmp="$(st box_wait_pid)"
printf '%s' '繼續 and more' > "$FAKE_ECHO_TYPED"
echo "7 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" || true
ck "pc-copy-mode-cr-text-changed-no-cr" "1" "$(cm_keys | wc -l | tr -d ' ')"
st_all "pc-copy-mode-cr-text-changed-takeover" "phase=standby suppress=1 inputbox_fail=0"
# ... or a dialog took the box: no CR, taken over as an unreadable box
printf '%s\n' 'some output' '' ' Do you want to proceed?' ' ❯ 1. Yes' '   2. No' '' ' Esc to cancel' > "$T/screen-dialog-cm"
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
pchist 9
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 pc_bg; pc_wait 10
cm_until 3 cm_alive || true
cmp="$(st box_wait_pid)"
cp "$T/screen-dialog-cm" "$CMD_DIR/%3"; echo "2 4 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" || true
ck "pc-copy-mode-cr-dialog-no-cr" "1" "$(cm_keys | wc -l | tr -d ' ')"
st_all "pc-copy-mode-cr-dialog-takeover" "phase=standby suppress=1 inputbox_fail=1"
# (round 3) the last look before the CR is under the state lock: the box changes while the follower waits for the
# lock (the look before it saw the typed text alone): no CR, taken over as a draft is
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
pchist 9
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 pc_bg; pc_wait 10
cm_until 3 cm_alive || true
cmp="$(st box_wait_pid)"
flock "$SDIR/smart-compact-state.lock" sleep 2 & LKP=$!
sleep 0.3
echo "7 1 0" > "$CMD_DIR/%3.cursor"
sleep 1
printf '%s' '繼續 later' > "$FAKE_ECHO_TYPED"
wait "$LKP"
cm_until 5 cm_gone "$cmp" || true
ck "pc-copy-mode-cr-race-no-cr" "1" "$(cm_keys | wc -l | tr -d ' ')"
st_all "pc-copy-mode-cr-race-takeover" "phase=standby suppress=1 inputbox_fail=0"
# (round 3) a box not shown whole (`↓ 2 more` on its bottom border) is no match even when the rows shown are the
# typed text: no CR, taken over as a box that cannot be read
printf '%s\n❯%s\n%s ↓ 2 more\n' "$RULE" "$NB" '────' > "$T/screen-overflow"
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
pchist 9
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 pc_bg; pc_wait 10
cm_until 3 cm_alive || true
cmp="$(st box_wait_pid)"
cp "$T/screen-overflow" "$CMD_DIR/%3"; echo "7 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" || true
ck "pc-copy-mode-cr-overflow-no-cr" "1" "$(cm_keys | wc -l | tr -d ' ')"
st_all "pc-copy-mode-cr-overflow-takeover" "phase=standby suppress=1 inputbox_fail=1"
# A box model for clearing (round 3): typed text is drawn wrapped 20 characters a row (copy mode entered right then
# when WRAP_COPY=1), Ctrl+E Ctrl+U takes away the last screen row as Claude Code's does, copy mode's cancel leaves it.
cat > "$T/wrapsim" <<'WRAP'
import os, sys
d = os.environ["FAKE_SCREEN_DIR"]; scr = d + "/%3"; cur = d + "/%3.cursor"
a = sys.argv[1:]
R = "─" * 10; P = "❯\u00a0"
# the lines above the box (a queued message, say) are kept as they are
def split():
    L = open(scr, encoding="utf-8").read().rstrip("\n").split("\n")
    t = next(i for i, l in enumerate(L) if l.startswith(P))
    out = [L[t][2:]]
    for l in L[t + 1:]:
        if l.startswith("──"): break
        out.append(l[2:])
    return L[:t - 1], out
def draw(rs, mode, head=None):
    if head is None: head = split()[0] if os.path.exists(scr) and P in open(scr, encoding="utf-8").read() else []
    rs = rs or [""]
    open(scr, "w", encoding="utf-8").write("\n".join(head + [R, P + rs[0]] + ["  " + r for r in rs[1:]] + [R]) + "\n")
    x = 2 if rs == [""] else 2 + len(rs[-1])
    open(cur, "w").write("%d %d %d\n" % (x, len(head) + len(rs), mode))
def mode():
    return open(cur).read().split()[2]
if "-X" in a and "cancel" in a:
    x, y, _ = open(cur).read().split(); open(cur, "w").write("%s %s 0\n" % (x, y))
elif "-l" in a and a[-1] != "\r":
    t = a[-1]
    draw([t[i:i + 20] for i in range(0, len(t), 20)], int(os.environ.get("WRAP_COPY", "0")))
    if os.environ.get("WRAP_TAKEOVER"):
        open(os.environ["WRAP_TAKEOVER"], "a").write("phase=standby\n")
elif "C-e" in a and "C-u" in a:
    head, rs = split(); rs = rs[:-1]
    # (WRAP_ALTER: the first row is changed as the first row is cleared, as if the user had typed into it)
    if os.environ.get("WRAP_ALTER") and rs: rs[0] = "user words"
    # (WRAP_SUGGEST: an emptied box shows that suggestion in gray, the cursor at its start: a placeholder)
    if not rs and os.environ.get("WRAP_SUGGEST"):
        draw([os.environ["WRAP_SUGGEST"]], int(mode()), head)
        _, y, m = open(cur).read().split(); open(cur, "w").write("2 %s %s\n" % (y, m))
    else:
        draw(rs, int(mode()), head)
WRAP
cm_box_empty() { [ "$(sed -n 2p "$CMD_DIR/%3")" = "❯$NB" ] && [ "$(wc -l < "$CMD_DIR/%3")" = 3 ]; }
cm_clears() { grep -c ' send-keys -t %3 C-e C-u$' "$FAKE_LOG"; }
export FAKE_ON_SEND='python3 "$T/wrapsim" "$@"' T
# (round 3) the user took the session over while copy mode held the CR of a long /compact (eight screen rows): once
# copy mode is over the rows are cleared one at a time, each while what is left is the start of the /compact
NROWS="$(python3 -c 'import sys; t=sys.argv[1]; print((len(t) + 19) // 20)' "/compact $COMPACT")"
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
seed 40; set_state phase=stopped; : > "$FAKE_LOG"
FAKE_ECHO_TYPED='' WRAP_COPY=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 SEND_CWD="$R" send Notification --arg notification_type idle_prompt
cm_until 3 cm_alive || true
cmp="$(st box_wait_pid)"
SEND_CWD="$R" send UserPromptSubmit --arg prompt "one more thing"
st_all "idle-copy-mode-cr-long-taken-over" "phase=standby"
read -r cx cy _ < "$CMD_DIR/%3.cursor"; echo "$cx $cy 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" || true
ck "idle-copy-mode-cr-long-cleared" "$NROWS|empty|no CR" "$(cm_clears)|$(cm_box_empty && echo empty)|$(grep -q $'send-keys -l -t %3 \r' "$FAKE_LOG" && echo CR || echo 'no CR')"
cm_log "$cmp" | grep -q 'the typed text left in the box was cleared' && pass "idle-copy-mode-cr-long-cleared-log" "noted" || bad "idle-copy-mode-cr-long-cleared-log" "noted" "$(tail -3 "$SDIR/smart-compact-restore.log")"
# (round 3) the flow moved on right as copy mode came, before the follower was recorded: it stays only to clear the
# text, and its hook does not say the state could not take it
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
seed 40; set_state phase=stopped; : > "$FAKE_LOG"
FAKE_ECHO_TYPED='' WRAP_COPY=1 WRAP_TAKEOVER="$SDIR/smart-compact-state" SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 SEND_CWD="$R" send Notification --arg notification_type idle_prompt
cmn="$(sed -n 's/.*copy mode follower started (pid \([0-9]*\)).*/\1/p' "$SDIR/smart-compact-restore.log" 2>/dev/null | tail -n1)"
[ -n "$cmn" ] && KILLS+=("$cmn")
read -r cx cy _ < "$CMD_DIR/%3.cursor"; echo "$cx $cy 0" > "$CMD_DIR/%3.cursor"
[ -n "$cmn" ] && cm_until 5 cm_gone "$cmn"
ck "idle-copy-mode-cr-moved-before-record" "$NROWS|empty|why right" "$(cm_clears)|$(cm_box_empty && echo empty)|$(grep -q 'not recorded (the flow moved on before it was recorded)' "$SDIR/smart-compact-restore.log" && ! grep -q 'could not take it' "$SDIR/smart-compact-restore.log" && echo 'why right')"
# (round 3) another flow typed into the box since (a new to-compact): the old follower clears nothing
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
seed 40; set_state phase=stopped; : > "$FAKE_LOG"
FAKE_ECHO_TYPED='' WRAP_COPY=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 SEND_CWD="$R" send Notification --arg notification_type idle_prompt
cm_until 3 cm_alive || true
cmp="$(st box_wait_pid)"
printf '%s\n' phase=standby phase=to-compact "phase_at=$(( $(date +%s) + 5 ))" box_wait_pid=0 >> "$SDIR/smart-compact-state"
read -r cx cy _ < "$CMD_DIR/%3.cursor"; echo "$cx $cy 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" || true
ck "idle-copy-mode-cr-other-flow-not-cleared" "0" "$(cm_clears)"
cm_log "$cmp" | grep -q 'another flow is at the box (to-compact)' && pass "idle-copy-mode-cr-other-flow-log" "noted" || bad "idle-copy-mode-cr-other-flow-log" "noted" "$(tail -3 "$SDIR/smart-compact-restore.log")"
# ... and the continuing path's 繼續 left alone after a takeover is cleared the same way
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
pchist 9
FAKE_ECHO_TYPED='' WRAP_COPY=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 pc_bg; pc_wait 10
cm_until 3 cm_alive || true
cmp="$(st box_wait_pid)"
SEND_CWD="$R" send UserPromptSubmit --arg prompt "one more thing"
read -r cx cy _ < "$CMD_DIR/%3.cursor"; echo "$cx $cy 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" || true
ck "pc-copy-mode-cr-taken-over" "1|empty" "$(cm_clears)|$(cm_box_empty && echo empty)"
# (round 4) copy mode entered again between the last look's mode query and its box read (the box then reads unsure):
# waited for, not taken over; the CR once it is over
printf '%s\n' "7 1 1" > "$T/cm-reenter-cursor"
export FAKE_ON_CAPTURE="[ -e '$T/cm-reenter' ] && rm -f '$T/cm-reenter' && cp '$T/cm-reenter-cursor' '$CMD_DIR/%3.cursor'; true"
export FAKE_ON_SEND='case " $* " in *" -X cancel "*) echo "2 1 0" > "$FAKE_SCREEN_DIR/%3.cursor" ;; *" -l -t %3 繼續 "*) echo "2 1 1" > "$FAKE_SCREEN_DIR/%3.cursor" ;; esac'
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
pchist 9
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 pc_bg; pc_wait 10
cm_until 3 cm_alive || true
cmp="$(st box_wait_pid)"
flock "$SDIR/smart-compact-state.lock" sleep 2 & LKP=$!
sleep 0.3
echo "7 1 0" > "$CMD_DIR/%3.cursor"
sleep 1
touch "$T/cm-reenter"
wait "$LKP"
sleep 1
ck "pc-copy-mode-cr-reenter-no-cr" "1" "$(cm_keys | wc -l | tr -d ' ')"
st_all "pc-copy-mode-cr-reenter-waits" "phase=continuing suppress=0 inputbox_fail=0"
kill -0 "$cmp" 2>/dev/null && pass "pc-copy-mode-cr-reenter-follower" "still waits" || bad "pc-copy-mode-cr-reenter-follower" "still waits" "ended"
echo "7 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_sent || true
ck "pc-copy-mode-cr-reenter-continue" "$EXP_CONT" "$(cm_keys)"
unset FAKE_ON_CAPTURE
export FAKE_ON_SEND='python3 "$T/wrapsim" "$@"'
# cm_left [<x>]: the user leaves copy mode, the cursor where it was (or in column <x>)
cm_left() { local cx cy; read -r cx cy _ < "$CMD_DIR/%3.cursor"; echo "${1:-$cx} $cy 0" > "$CMD_DIR/%3.cursor"; }
# cm_taken_cont: PostCompact's 繼續 typed and held by copy mode, then the user takes over (standby); the follower in CMP
cm_taken_cont() {
  cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
  pchist 9
  FAKE_ECHO_TYPED='' WRAP_COPY=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 pc_bg; pc_wait 10
  cm_until 3 cm_alive || true
  cmp="$(st box_wait_pid)"
  SEND_CWD="$R" send UserPromptSubmit --arg prompt "one more thing"
}
# (round 4) a message queued above the box since: the box is still read (as an empty one is with one queued), 繼續 cleared
cm_taken_cont
python3 - "$CMD_DIR/%3" <<'PYQ'
import sys
p = sys.argv[1]; L = open(p, encoding="utf-8").read().split("\n")
open(p, "w", encoding="utf-8").write("\n".join(["❯ during-hook", "  ⎿  Queued · ctrl+x ctrl+s to send now"] + L))
PYQ
read -r cx cy _ < "$CMD_DIR/%3.cursor"; echo "$cx $((cy + 2)) 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" || true
ck "pc-copy-mode-cr-queued-cleared" "1|queued kept" "$(cm_clears)|$(grep -q 'Queued' "$CMD_DIR/%3" && echo 'queued kept')"
cm_log "$cmp" | grep -q 'the typed text left in the box was cleared' && pass "pc-copy-mode-cr-queued-log" "cleared" || bad "pc-copy-mode-cr-queued-log" "cleared" "$(tail -3 "$SDIR/smart-compact-restore.log")"
# (round 4) the cursor at the start of the single row 繼續 (it reads as a placeholder): cleared all the same
cm_taken_cont
cm_left 2
cm_until 5 cm_gone "$cmp" || true
ck "pc-copy-mode-cr-placeholder-cleared" "1|empty" "$(cm_clears)|$(cm_box_empty && echo empty)"
cm_log "$cmp" | grep -q 'the typed text left in the box was cleared' && pass "pc-copy-mode-cr-placeholder-log" "cleared" || bad "pc-copy-mode-cr-placeholder-log" "cleared" "$(tail -3 "$SDIR/smart-compact-restore.log")"
# (round 4) what is left is no longer the start of the typed text halfway through: it stops, and says what may be left
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
seed 40; set_state phase=stopped; : > "$FAKE_LOG"
FAKE_ECHO_TYPED='' WRAP_COPY=1 WRAP_ALTER=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 SEND_CWD="$R" send Notification --arg notification_type idle_prompt
cm_until 3 cm_alive || true
cmp="$(st box_wait_pid)"
SEND_CWD="$R" send UserPromptSubmit --arg prompt "one more thing"
cm_left
cm_until 5 cm_gone "$cmp" || true
ck "idle-copy-mode-cr-stopped-clearing" "1" "$(cm_clears)"
cm_log "$cmp" | grep -q 'stopped clearing: .*may still hold: user words' && cm_log "$cmp" | grep -q 'Enter would send what the box holds now' && pass "idle-copy-mode-cr-stopped-clearing-log" "noted" || bad "idle-copy-mode-cr-stopped-clearing-log" "noted with what is left" "$(tail -3 "$SDIR/smart-compact-restore.log")"
# (round 5) a box not shown whole whose row shown is a placeholder (not the start of the text): not taken as empty, no key
cm_taken_cont
printf '%s\n❯%sother words\n%s ↓ 2 more\n' "$RULE" "$NB" '────' > "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
cm_until 5 cm_gone "$cmp" || true
ck "pc-copy-mode-cr-overflow-placeholder-not-cleared" "0" "$(cm_clears)"
cm_log "$cmp" | grep -q 'the box is not shown whole' && pass "pc-copy-mode-cr-overflow-placeholder-log" "noted" || bad "pc-copy-mode-cr-overflow-placeholder-log" "noted" "$(tail -3 "$SDIR/smart-compact-restore.log")"
# (round 5) once cleared, the box shows a gray suggestion that is the typed text itself: one key, then done (not 20)
WRAP_SUGGEST='繼續' cm_taken_cont
cm_left
cm_until 5 cm_gone "$cmp" || true
ck "pc-copy-mode-cr-suggestion-same-text" "1" "$(cm_clears)"
cm_log "$cmp" | grep -q 'the typed text left in the box was cleared' && pass "pc-copy-mode-cr-suggestion-same-text-log" "cleared" || bad "pc-copy-mode-cr-suggestion-same-text-log" "cleared" "$(tail -3 "$SDIR/smart-compact-restore.log")"
# (merge with F13) a nudge's stash follower marked box_wait_pid while armed; the agent stops (stopped): that process is
# not one of stopped's, so idle_prompt in copy mode starts the planned flow's own follower
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 1" > "$CMD_DIR/%3.cursor"
set_state phase=armed "box_wait_pid=$CLEAN_PID" box_wait_start=0
stop $'OK\n'"$MARK"
st_all "planned-copy-mode-armed-follower-not-stopped" "phase=stopped box_wait_pid=0"
: > "$FAKE_LOG"
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 SEND_CWD="$R" send Notification --arg notification_type idle_prompt
cmp="$(st box_wait_pid)"
case "$cmp" in ''|0|"$CLEAN_PID") ;; *) KILLS+=("$cmp") ;; esac
[ -n "$cmp" ] && [ "$cmp" != 0 ] && [ "$cmp" != "$CLEAN_PID" ] && kill -0 "$cmp" 2>/dev/null \
  && pass "planned-copy-mode-armed-follower-own" "its own follower waits" || bad "planned-copy-mode-armed-follower-own" "a live follower of its own" "box_wait_pid '$cmp'"
st_all "planned-copy-mode-armed-follower-state" "phase=stopped suppress=0"
# (round 4) copy mode outlasts SMART_COMPACT_SEND_COPY_MODE_MAX_SEC: nothing cleared, the log names the text and what
# Enter would do with it
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"
pchist 9
FAKE_ECHO_TYPED='' WRAP_COPY=1 SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 pc_bg; pc_wait 10
cm_until 3 cm_alive || true
cmp="$(st box_wait_pid)"
SEND_CWD="$R" send UserPromptSubmit --arg prompt "one more thing"
cm_until 5 cm_gone "$cmp" || true
ck "pc-copy-mode-cr-past-limit-not-cleared" "0" "$(cm_clears)"
cm_log "$cmp" | grep -q 'may still hold: 繼續' && cm_log "$cmp" | grep -q 'Enter would send it' \
  && pass "pc-copy-mode-cr-past-limit-log" "the text and what Enter does" || bad "pc-copy-mode-cr-past-limit-log" "the text and what Enter does" "$(tail -3 "$SDIR/smart-compact-restore.log")"
# (fix 6) the quick look at copy mode asks the pane's own socket: while the user stays in copy mode the follower asks
# tmux about 20 times a second (and runs the idle check once a second), never without a pause
export FAKE_ON_SEND='case " $* " in *" -X cancel "*) echo "2 1 0" > "$FAKE_SCREEN_DIR/%3.cursor" ;; esac'
SMART_COMPACT_BOX_POLL_SEC=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1"
cmp="$(st box_wait_pid)"
sleep 0.5; : > "$FAKE_LOG"; sleep 2
n="$(grep -c ' display-message ' "$FAKE_LOG")"
[ "$n" -ge 10 ] && [ "$n" -le 70 ] && pass "planned-copy-mode-quick-look-rate" "$n queries in 2 s" || bad "planned-copy-mode-quick-look-rate" "10 to 70 queries in 2 s" "$n"
ck "planned-copy-mode-quick-look-socket" "0" "$(grep -c -e '-S tmux ' "$FAKE_LOG")"
[ "${cmp:-0}" = 0 ] || { kill "$cmp" 2>/dev/null; cm_until 5 cm_gone "$cmp"; }
# (fix 6) a tmux call that ignores SIGTERM: killed SMART_COMPACT_FOLLOWER_KILL_SEC after the time limit, and the
# follower ends as for a call that did not answer (box_wait_pid back to 0)
cat > "$T/hangbin/tmux" <<'HANG'
#!/usr/bin/env bash
if [ -e "$HANG_FLAG" ]; then trap '' TERM; sleep 30; fi
exec "$TESTS_DIR/fakes/tmux" "$@"
HANG
rm -f "$HANG_FLAG"; OLDPATH="$PATH"; PATH="$T/hangbin:$PATH"
SMART_COMPACT_FOLLOWER_KILL_SEC=1 SMART_COMPACT_FOLLOWER_TMUX_SEC=1 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 cm_idle empty "2 1 1"
cmp="$(st box_wait_pid)"
touch "$HANG_FLAG"
cm_until 8 cm_gone "$cmp" && pass "planned-copy-mode-tmux-term-ignored-follower-ends" "ended" || bad "planned-copy-mode-tmux-term-ignored-follower-ends" "ended" "still runs"
rm -f "$HANG_FLAG"; PATH="$OLDPATH"
st_all "planned-copy-mode-tmux-term-ignored-state" "phase=stopped box_wait_pid=0"
cm_log "$cmp" | grep -q 'did not answer' && pass "planned-copy-mode-tmux-term-ignored-log" "noted" || bad "planned-copy-mode-tmux-term-ignored-log" "a stuck call noted" "$(tail -3 "$SDIR/smart-compact-restore.log")"
# (fix 6) a nudge's sender still at work on this session (its pid file): nothing typed, nothing taken over, a follower
# waits; once the sender is gone it looks at the box again and goes on as usual
cp "$T/screen-empty" "$CMD_DIR/%3"; echo "2 1 0" > "$CMD_DIR/%3.cursor"; rm -f "$CMD_DIR/%3.copy"
set_state phase=stopped; : > "$FAKE_LOG"
sleep 60 & NSP=$!; KILLS+=("$NSP")
printf '%s %s\n' "$NSP" "$(bash -c '. "$1/common-helpers.sh"; __proc_start "$2"' _ "$T" "$NSP")" > "$SDIR/smart-compact-nudge-send"
SEND_CWD="$R" send Notification --arg notification_type idle_prompt
cmp="$(st box_wait_pid)"
case "$cmp" in ''|0) ;; *) KILLS+=("$cmp") ;; esac
sleep 1
ck "planned-nudge-sender-nothing-sent" "" "$(cm_keys)"
st_all "planned-nudge-sender-waits" "phase=stopped suppress=0"
cm_alive && pass "planned-nudge-sender-follower" "box_wait_pid runs" || bad "planned-nudge-sender-follower" "a live box_wait_pid" "$(st box_wait_pid)"
kill "$NSP" 2>/dev/null; wait "$NSP" 2>/dev/null
cm_until 5 cm_sent || true
cm_until 3 cm_phase to-compact || true
ck "planned-nudge-sender-gone-compact" "$EXP_COMPACT" "$(cm_keys)"
st_all "planned-nudge-sender-gone-state" "phase=to-compact box_wait_pid=0"
unset FAKE_SCREEN_DIR FAKE_ON_SEND SMART_COMPACT_BOX_POLL_SEC
FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0"; export FAKE_SCREEN FAKE_CURSOR

# ---- /smart-compact-pause: handled by the hook and blocked (no skill, no model turn) ----
R_STANDBY="$(txt SMART_COMPACT_PAUSE_REPLY_STANDBY)" R_ARMED="$(txt SMART_COMPACT_PAUSE_REPLY_ARMED)"
R_PAUSED="$(txt SMART_COMPACT_PAUSE_REPLY_PAUSED)" R_LATER="$(txt SMART_COMPACT_PAUSE_REPLY_LATER)"
ck "pause-replies-one-line" "4 0" "$(for r in "$R_STANDBY" "$R_ARMED" "$R_PAUSED" "$R_LATER"; do [ -n "$r" ] && echo x; done | wc -l | tr -d ' ') $(printf '%s' "$R_STANDBY$R_ARMED$R_PAUSED$R_LATER" | tr -cd '\n' | wc -c | tr -d ' ')"
# blk <reason>: the block JSON with that reason, compact
cfg a@x.com
export FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0"
# pcmd <state...>: /smart-compact-pause from that state, through the entry (both flows run)
NL=$'\n'
pcmd() { set_state "$@"; : > "$FAKE_LOG"; SEND_CWD="$R" send UserPromptSubmit --arg prompt "${PCMD:-/smart-compact-pause}"; }
# pcmd_keep <state...>: the same, keeping the files next to the state (set_state starts the dir afresh)
pcmd_keep() { printf '%s\n' phase=standby phase_at="$(date +%s)" "$@" > "$SDIR/smart-compact-state"; : > "$FAKE_LOG"; SEND_CWD="$R" send UserPromptSubmit --arg prompt "${PCMD:-/smart-compact-pause}"; }
pcmd phase=standby dirty=2
st_all "pause-cmd-standby" "phase=standby pause=1 dirty=2"
ck "pause-cmd-standby-obs" "" "$(st pause_obs)"
ck "pause-cmd-standby-block" "rc=0 $(blk "$R_STANDBY")" "rc=$RC $(outj)"
pcmd phase=armed dirty=2 armed_key=KEY1
st_all "pause-cmd-armed" "phase=armed pause=1 dirty=2"
ck "pause-cmd-armed-obs" "" "$(st pause_obs)"
ck "pause-cmd-armed-block" "rc=0 $(blk "$R_ARMED")" "rc=$RC $(outj)"
pcmd phase=stopped dirty=2
st_all "pause-cmd-stopped" "phase=paused kind=planned pause=1 suppress=0 dirty=2"
ck "pause-cmd-stopped-block" "rc=0 $(blk "$R_PAUSED")" "rc=$RC $(outj)"
pcmd phase=paused kind=planned pause=0 dirty=2
st_all "pause-cmd-paused" "phase=paused pause=1 dirty=2"
ck "pause-cmd-paused-block" "rc=0 $(blk "$R_PAUSED")" "rc=$RC $(outj)"
for ph in to-compact compacting waiting continuing; do
  pcmd phase=$ph kind=planned dirty=2
  st_all "pause-cmd-$ph" "phase=$ph kind=planned pause=1 pause_obs= suppress=0 dirty=2"
  ck "pause-cmd-$ph-block" "rc=0 $(blk "$R_LATER")" "rc=$RC $(outj)"
done
# a phase of the forced flow: only the flag, which the forced flow does not look at
for ph in queued stopping compacting; do
  pcmd phase=$ph kind=forced interrupted=1 dirty=2
  st_all "pause-cmd-forced-$ph" "phase=$ph kind=forced interrupted=1 pause=1 dirty=2"
  ck "pause-cmd-forced-$ph-block" "rc=0 $(blk "$R_LATER")" "rc=$RC $(outj)"
done
# the forced flow runs no gate for the command (no helper call, nothing typed, no stop request with
# it): the planned flow's block is the hook's only output
export STUB_GATE='echo switch 2'
pcmd phase=standby
ck "pause-cmd-forced-no-gate" "rc=0 $(blk "$R_STANDBY")|" "rc=$RC $(outj)|$(grep -v -e '^helper current' -e '^helper accounts' -e ' #{pane_pid}$' "$FAKE_LOG")"
pcmd phase=queued kind=forced stop_pending=1
ck "pause-cmd-forced-no-stop-text" "rc=0 $(blk "$R_LATER")|1" "rc=$RC $(outj)|$(st stop_pending)"
unset STUB_GATE
# only the first word counts: a prompt that mentions the command is an ordinary prompt
PCMD='how does /smart-compact-pause work' pcmd phase=stopped dirty=2
st_all "pause-cmd-not-first-word" "phase=paused pause=0 dirty=3"
no_stdout "pause-cmd-not-first-word-quiet"
PCMD='/smart-compact-pausex' pcmd phase=standby dirty=2
st_all "pause-cmd-other-word" "phase=standby pause=0 dirty=3"
# the command alone types nothing back
pcmd phase=standby
ck "pause-cmd-only-no-keys" "" "$(grep ' send-keys ' "$FAKE_LOG")"
# typer_gone: waits (up to 15 s) until the background typer this row started has ended
typer_gone() { local i; for i in $(seq 150); do pgrep -f "$T/hooks/[s]mart-compact-planned.sh" >/dev/null || return 0; sleep 0.1; done; return 1; }
# text after the command: typed back into the box once the hook has ended and the box is empty, no CR
PCMD='/smart-compact-pause  and then fix the lint ' pcmd phase=standby
typer_gone
ck "pause-cmd-text-typed-back" "tmux -S $SOCK send-keys -l -t %3 and then fix the lint " "$(grep ' send-keys ' "$FAKE_LOG")"
st_all "pause-cmd-text-state" "phase=standby pause=1"
ck "pause-cmd-text-block" "$(blk "$R_STANDBY")" "$(outj)"
# CJK and shell characters go through as they are
PCMD=$'/smart-compact-pause 先看 $HOME 與 `ls` \\ "x"' pcmd phase=standby
typer_gone
ck "pause-cmd-text-cjk" "tmux -S $SOCK send-keys -l -t %3 先看 \$HOME 與 \`ls\` \\ \"x\"" "$(grep ' send-keys ' "$FAKE_LOG")"
# the user has typed something meanwhile (a draft): the text is not typed on top of it
FAKE_SCREEN="$T/screen-draft" FAKE_CURSOR="12 1 0" PCMD='/smart-compact-pause later' pcmd phase=standby
typer_gone
ck "pause-cmd-text-draft-not-typed" "" "$(grep ' send-keys ' "$FAKE_LOG")"
# more than one line: typed back the way a blocked prompt is (#136), M-Enter for each newline; no paste, no CR
mkdir -p "$T/pbuf"; rm -f "$T/pbuf"/* "$T/pasted"
FAKE_BUFFER_DIR="$T/pbuf" FAKE_ON_SEND='[ "$1" = paste-buffer ] && cat "$FAKE_SEND_CONTENT_FILE" >> "$FAKE_BUFFER_DIR/../pasted"' \
  PCMD=$'/smart-compact-pause first\nsecond' pcmd phase=standby
typer_gone
ck "pause-cmd-multiline-typed" "keys=first|M-Enter|second paste=0" "keys=$(grep ' send-keys ' "$FAKE_LOG" | sed 's/.* -t %3 //' | paste -sd'|') paste=$(grep -c ' paste-buffer ' "$FAKE_LOG")"
st_all "pause-cmd-multiline-state" "phase=standby pause=1"
# a big paste after the command (inside <pasted_content> wrappers): pasted back as a paste, through a named buffer
# of its own that the paste deletes
rm -f "$T/pbuf"/* "$T/pasted"
FAKE_BUFFER_DIR="$T/pbuf" FAKE_ON_SEND='[ "$1" = paste-buffer ] && cat "$FAKE_SEND_CONTENT_FILE" >> "$FAKE_BUFFER_DIR/../pasted"' \
  PCMD=$'/smart-compact-pause \n\n<pasted_content id="7f">\nl1\nl2\nl3\nl4\n</pasted_content id="7f">\n' pcmd phase=standby
typer_gone
ck "pause-cmd-pasted-content" "l1${NL}l2${NL}l3${NL}l4${NL}|buffers=" "$(cat "$T/pasted" 2>/dev/null; printf '|')buffers=$(ls "$T/pbuf")"
# (#136) an image after the command goes back as a bracketed paste of its file's path, where [Image #N] was
rm -f "$T/pbuf"/* "$T/pasted"; : > "$T/pic.png"
set_state phase=standby; : > "$FAKE_LOG"
FAKE_BUFFER_DIR="$T/pbuf" FAKE_ON_SEND='[ "$1" = paste-buffer ] && cat "$FAKE_SEND_CONTENT_FILE" >> "$FAKE_BUFFER_DIR/../pasted"' \
  SEND_CWD="$R" send UserPromptSubmit --arg prompt '/smart-compact-pause see [Image #1] later' \
  --argjson attachments "[{\"type\":\"image\",\"media_type\":\"image/png\",\"file_path\":\"$T/pic.png\"}]"
typer_gone
ck "pause-cmd-image-pasted" "keys=see | later paste=$T/pic.png" "keys=$(grep ' send-keys ' "$FAKE_LOG" | sed 's/.* -t %3 //' | paste -sd'|') paste=$(cat "$T/pasted" 2>/dev/null)"
# (#136 review) not put back (the user has a draft): the copy has the pastes' text in place and the image paths
set_state phase=standby; : > "$FAKE_LOG"
FAKE_SCREEN="$T/screen-draft" FAKE_CURSOR="12 1 0" SEND_CWD="$R" send UserPromptSubmit \
  --arg prompt $'/smart-compact-pause see [Image #1] and \n\n<pasted_content id="7f">\nl1\nl2\nl3\nl4\n</pasted_content id="7f">\n' \
  --argjson attachments "[{\"type\":\"image\",\"media_type\":\"image/png\",\"file_path\":\"$T/pic.png\"}]"
typer_gone
ck "pause-cmd-kept-with-images" "see [Image #1] and l1${NL}l2${NL}l3${NL}l4${NL}${NL}# images:${NL}$T/pic.png" "$(cat "$SDIR/smart-compact-typeback" 2>/dev/null)"
# (#136 round 3) the copy is the text as the hook got it when reading it back gives nothing (an awk that fails)
mkdir -p "$T/badawk"; printf '#!/bin/bash\ncase "$*" in *"function emit("*) exit 2 ;; esac\nexec /usr/bin/awk "$@"\n' > "$T/badawk/awk"; chmod +x "$T/badawk/awk"
PATH="$T/badawk:$PATH" PCMD='/smart-compact-pause keep me whole' TMUX_PANE='' pcmd phase=standby
ck "pause-cmd-kept-when-plan-fails" "keep me whole" "$(cat "$SDIR/smart-compact-typeback" 2>/dev/null)"
# the same with tmux: reading the text into keys fails, so nothing is typed and the copy is kept
PATH="$T/badawk:$PATH" PCMD='/smart-compact-pause keep me too' pcmd phase=standby
typer_gone
ck "pause-cmd-kept-when-plan-fails-tmux" "keep me too|" "$(cat "$SDIR/smart-compact-typeback" 2>/dev/null)|$(grep ' send-keys ' "$FAKE_LOG")"
# the typer waits for the registered hook (the entry, which may still run the forced flow) to end, not
# only for the planned flow: here the planned flow runs on its own with a stand-in entry pid that
# lives on after it. Nothing is typed while the stand-in lives, the text lands once it has ended.
sleep 300 & EPID=$!; KILLS+=("$EPID")
set_state phase=standby; : > "$FAKE_LOG"
jq -n --arg tp "$TP" --arg cwd "$R" '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "UserPromptSubmit", prompt: "/smart-compact-pause later"}' \
  | SMART_COMPACT_ENTRY_PID=$EPID "$BASH" "$T/hooks/smart-compact-planned.sh" > "$T/out" 2> "$T/err"
sleep 1.5
ck "pause-cmd-text-waits-for-entry" "" "$(grep ' send-keys ' "$FAKE_LOG")"
kill "$EPID"; wait "$EPID" 2>/dev/null
typer_gone
ck "pause-cmd-text-after-entry" "tmux -S $SOCK send-keys -l -t %3 later" "$(grep ' send-keys ' "$FAKE_LOG")"
ck "pause-cmd-text-after-entry-no-leftover" "absent" "$([ -e "$SDIR/smart-compact-typeback" ] && echo present || echo absent)"
# the hook outlives the cap on that wait (SMART_COMPACT_TYPE_BACK_WAIT_SEC): the typer gives up instead
# of typing into a box the hook may still hold, and leaves the text in the session dir
sleep 300 & EPID=$!; KILLS+=("$EPID")
set_state phase=standby; : > "$FAKE_LOG"
jq -n --arg tp "$TP" --arg cwd "$R" '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "UserPromptSubmit", prompt: "/smart-compact-pause still later"}' \
  | SMART_COMPACT_TYPE_BACK_WAIT_SEC=1 SMART_COMPACT_ENTRY_PID=$EPID "$BASH" "$T/hooks/smart-compact-planned.sh" > "$T/out" 2> "$T/err"
typer_gone
ck "pause-cmd-text-entry-cap-gives-up" "" "$(grep ' send-keys ' "$FAKE_LOG")"
ck "pause-cmd-text-entry-cap-kept" "still later" "$(cat "$SDIR/smart-compact-typeback" 2>/dev/null)"
kill "$EPID"; wait "$EPID" 2>/dev/null
# no tmux: nothing can be typed, the command still works
PCMD='/smart-compact-pause later' TMUX_PANE='' pcmd phase=standby
typer_gone
ck "pause-cmd-text-no-backend" "|phase=standby pause=1" "$(grep ' send-keys ' "$FAKE_LOG")|phase=$(st phase) pause=$(st pause)"
ck "pause-cmd-text-no-backend-kept" "later" "$(cat "$SDIR/smart-compact-typeback" 2>/dev/null)"
ck "pause-cmd-text-no-backend-note" "yes" "$(grep -q '^smart-compact: no tmux, so the text after the command was not put back' "$T/err" && echo yes || cat "$T/err")"
# a stale recovery file from an earlier command is replaced, and the file is the user's only (0600)
printf 'old text' > "$SDIR/smart-compact-typeback"; chmod 644 "$SDIR/smart-compact-typeback"
PCMD='/smart-compact-pause newer text' TMUX_PANE='' pcmd_keep phase=standby
ck "pause-cmd-text-no-backend-replaces" "newer text|600" "$(cat "$SDIR/smart-compact-typeback" 2>/dev/null)|$(stat -c %a "$SDIR/smart-compact-typeback" 2>/dev/null)"
# two quick commands: the first one's typer (still waiting for its hook, then giving up at the cap)
# must not overwrite what the second one left, nor type anything
sleep 300 & EPID=$!; KILLS+=("$EPID")
set_state phase=standby; : > "$FAKE_LOG"
jq -n --arg tp "$TP" --arg cwd "$R" '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "UserPromptSubmit", prompt: "/smart-compact-pause first"}' \
  | SMART_COMPACT_TYPE_BACK_WAIT_SEC=1 SMART_COMPACT_ENTRY_PID=$EPID "$BASH" "$T/hooks/smart-compact-planned.sh" > "$T/out" 2> "$T/err"
jq -n --arg tp "$TP" --arg cwd "$R" '{session_id: "sess1", transcript_path: $tp, cwd: $cwd, hook_event_name: "UserPromptSubmit", prompt: "/smart-compact-pause second"}' \
  | TMUX_PANE='' "$BASH" "$T/hooks/smart-compact-planned.sh" > "$T/out" 2> "$T/err"
typer_gone
ck "pause-cmd-text-old-typer-yields" "second|" "$(cat "$SDIR/smart-compact-typeback" 2>/dev/null)|$(grep ' send-keys ' "$FAKE_LOG")"
kill "$EPID"; wait "$EPID" 2>/dev/null

# ---- /smart-compact-resume: handled by the hook and blocked; clears pause, skip and suppress, then
# recomputes from the phase (paused -> stopped, standby with budget <= 1 and a big enough context ->
# stopped). The block is followed by idle_prompt as usual (spike on 2.1.346), so nothing is typed.
RS_STOPPED="$(txt SMART_COMPACT_RESUME_REPLY_STOPPED)" RS_ARMED="$(txt SMART_COMPACT_RESUME_REPLY_ARMED)"
RS_STANDBY="$(txt SMART_COMPACT_RESUME_REPLY_STANDBY)" RS_LATER="$(txt SMART_COMPACT_RESUME_REPLY_LATER)"
ck "resume-replies-one-line" "4 0" "$(for r in "$RS_STOPPED" "$RS_ARMED" "$RS_STANDBY" "$RS_LATER"; do [ -n "$r" ] && echo x; done | wc -l | tr -d ' ') $(printf '%s' "$RS_STOPPED$RS_ARMED$RS_STANDBY$RS_LATER" | tr -cd '\n' | wc -c | tr -d ' ')"
FLAGS="skip=1 skip_key=K skip_win=5h skip_resets=9 suppress=1 suppress_key=K suppress_win=5h suppress_resets=5 suppress_takeover=1 pause=1 pause_obs=x"
CLEARED="pause=0 pause_obs= skip=0 skip_key= skip_win= skip_resets=0 suppress=0 suppress_key= suppress_win= suppress_resets=0 suppress_takeover=0"
# rcmd <state...>: /smart-compact-resume (or $RCMD) from that state, through the entry
# shellcheck disable=SC2086  # $FLAGS: several key=value words on purpose
rcmd() { PCMD="${RCMD:-/smart-compact-resume}" pcmd "$@"; }
seed 40
# paused -> stopped (the flag used up), no dirty: a blocked prompt runs no turn
rcmd phase=paused kind=planned dirty=2 cheap_obs="$OBS_A" $FLAGS
st_all "resume-cmd-paused" "phase=stopped kind=planned $CLEARED dirty=2"
ck "resume-cmd-paused-block" "rc=0 $(blk "$RS_STOPPED")" "rc=$RC $(outj)"
ck "resume-cmd-paused-no-keys" "" "$(sent)"
# paused, and the account changed since the flow armed: still paused, so stopped like any paused (the
# idle_prompt reads the budget again)
cfg b@x.com
rcmd phase=paused kind=planned cheap_obs="$OBS_A" armed_key=OLD $FLAGS
st_all "resume-cmd-paused-obs-changed" "phase=stopped kind=planned armed_key=OLD $CLEARED"
ck "resume-cmd-paused-obs-changed-obs" "$OBS_A" "$(st cheap_obs)"
cfg a@x.com
# armed with a pause: the pause is cancelled, armed stays (the agent stops and the flow compacts)
rcmd phase=armed kind=planned armed_key=KEY1 dirty=2 $FLAGS
st_all "resume-cmd-armed-pause" "phase=armed kind=planned armed_key=KEY1 $CLEARED dirty=2"
ck "resume-cmd-armed-pause-block" "rc=0 $(blk "$RS_ARMED")" "rc=$RC $(outj)"
rcmd phase=armed kind=planned
st_all "resume-cmd-armed" "phase=armed pause=0"
ck "resume-cmd-armed-block" "rc=0 $(blk "$RS_ARMED")" "rc=$RC $(outj)"
# standby, budget 1, context reached (no transcript), tmux: stopped at once, armed on this account
rcmd phase=standby dirty=2 $FLAGS
st_all "resume-cmd-standby-stopped" "phase=stopped kind=planned armed_key=KEY1 armed_win=5h armed_resets=$R5 $CLEARED dirty=2"
ck "resume-cmd-standby-stopped-obs" "$OBS_A" "$(st cheap_obs)"
ck "resume-cmd-standby-stopped-block" "rc=0 $(blk "$RS_STOPPED")" "rc=$RC $(outj)"
# then idle_prompt (which follows the block) types /compact as for any stopped
: > "$FAKE_LOG"
SEND_CWD="$R" send Notification --arg notification_type idle_prompt
ck "resume-then-idle-compact" "$EXP_COMPACT" "$(sent)"
st_all "resume-then-idle-state" "phase=to-compact"
# standby that does not stop: only the flags are cleared
seed 6
rcmd phase=standby $FLAGS
st_all "resume-cmd-standby-budget" "phase=standby $CLEARED"
ck "resume-cmd-standby-budget-block" "rc=0 $(blk "$RS_STANDBY")" "rc=$RC $(outj)"
for row in "6 1 stopped" "6 6 standby" "6 7 standby" "0 1 stopped" "0 2 standby" "0 3 standby"; do
  read -r l b want <<< "$row"
  work 2 "$l"; budget "$b" 2
  rcmd phase=standby progress="$PRGP" $FLAGS
  st_all "resume-cmd-left-$l-budget-$b" "phase=$want $CLEARED"
done
seed 40
tp_put "$(tpa 1 199372 626)"
rcmd phase=standby $FLAGS
st_all "resume-cmd-standby-context" "phase=standby $CLEARED"
rm -f "$TP"
TMUX_PANE='' rcmd phase=standby $FLAGS
st_all "resume-cmd-standby-no-backend" "phase=standby $CLEARED"
cp "$T/current" "$T/current.keep"; echo 'error:list' > "$T/current"
rcmd phase=standby $FLAGS
st_all "resume-cmd-standby-helper-error" "phase=standby $CLEARED"
mv "$T/current.keep" "$T/current"
# stopped stays stopped (its idle_prompt is still to come), only the flags go
rcmd phase=stopped kind=planned $FLAGS
st_all "resume-cmd-stopped" "phase=stopped kind=planned $CLEARED"
ck "resume-cmd-stopped-block" "rc=0 $(blk "$RS_STOPPED")" "rc=$RC $(outj)"
# resume restarts stopped's 80 s (the default threshold): Claude Code's idle_prompt timer starts again at the blocked command,
# so a stopped entered 50 s ago must not expire before that idle_prompt (60 s after the command)
rcmd phase=stopped kind=planned phase_at=$(( $(date +%s) - 50 )) armed_key=KEY1 armed_win=5h armed_resets=$R5
ck "resume-cmd-stopped-timer-restarted" "stopped|yes" "$(st phase)|$([ $(( $(date +%s) - $(st phase_at) )) -le 5 ] && echo yes || echo no)"
sed -i "s/^phase_at=.*/phase_at=$(( $(st phase_at) - 40 ))/" "$SDIR/smart-compact-state"   # (40 s later: 90 s after the first stopped)
: > "$FAKE_LOG"
SEND_CWD="$R" send Notification --arg notification_type idle_prompt
ck "resume-cmd-stopped-timer-idle-compacts" "$EXP_COMPACT" "$(sent)"
st_all "resume-cmd-stopped-timer-idle-state" "phase=to-compact suppress=0"
# standby -> stopped is decided from the account and windows seen before the lock: when they change
# before the lock (another session switched the account, a window reset), the flow stays in standby
# rather than stopping on a budget that no longer counts. The change lands at the helper's `accounts`.
# (hintgone: the account switched to one with no usage hint yet, so the account and windows of now are
# unknown under the lock; this check fails closed and stays in standby)
for chg in account window hintgone; do
  case $chg in
    hintgone) export STUB_SIDE="[ \"\$1\" = accounts ] && printf '{\"oauthAccount\":{\"emailAddress\":\"c@x.com\",\"organizationUuid\":\"org1\"}}\\n' > \"\$CLAUDE_CONFIG_DIR/.claude.json\"" ;;
    account) export STUB_SIDE="[ \"\$1\" = accounts ] && printf '{\"oauthAccount\":{\"emailAddress\":\"b@x.com\",\"organizationUuid\":\"org1\"}}\\n' > \"\$CLAUDE_CONFIG_DIR/.claude.json\" && printf '50 $R5 20 $R7\\n' > \"\$HWAP_HINT_DIR/usage-b@x.com-org1\"" ;;
    window) export STUB_SIDE="[ \"\$1\" = accounts ] && printf '50 $((R5 + 18000)) 20 $R7\\n' > \"\$HWAP_HINT_DIR/usage-a@x.com-org1\"" ;;
  esac
  rcmd phase=standby $FLAGS
  unset STUB_SIDE
  st_all "resume-cmd-standby-$chg-changed-before-lock" "phase=standby $CLEARED"
  ck "resume-cmd-standby-$chg-changed-before-lock-block" "rc=0 $(blk "$RS_STANDBY")" "rc=$RC $(outj)"
  cfg a@x.com
done
for ph in to-compact compacting waiting continuing; do
  rcmd phase=$ph kind=planned dirty=2 $FLAGS
  st_all "resume-cmd-$ph" "phase=$ph kind=planned $CLEARED dirty=2"
  ck "resume-cmd-$ph-block" "rc=0 $(blk "$RS_LATER")" "rc=$RC $(outj)"
done
for ph in queued stopping compacting; do
  rcmd phase=$ph kind=forced interrupted=1 $FLAGS
  st_all "resume-cmd-forced-$ph" "phase=$ph kind=forced interrupted=1 $CLEARED"
  ck "resume-cmd-forced-$ph-block" "rc=0 $(blk "$RS_LATER")" "rc=$RC $(outj)"
done
# the forced flow runs no gate for it and prints nothing
export STUB_GATE='echo switch 2'
seed 6
rcmd phase=standby
ck "resume-cmd-forced-no-gate" "rc=0 $(blk "$RS_STANDBY")|" "rc=$RC $(outj)|$(grep -v -e '^helper current' -e '^helper accounts' -e ' #{pane_pid}$' "$FAKE_LOG")"
unset STUB_GATE
# only the first word counts
RCMD='please /smart-compact-resume' rcmd phase=stopped dirty=2
st_all "resume-cmd-not-first-word" "phase=paused dirty=3"
no_stdout "resume-cmd-not-first-word-quiet"
RCMD='/smart-compact-resumex' rcmd phase=standby dirty=2
st_all "resume-cmd-other-word" "phase=standby dirty=3"
# text after the command (#107): typed back into the box as for pause. Where the resume would lead to
# a state that waits for idle_prompt (stopped: from paused, from stopped, from a standby that would stop;
# armed), the text in the box keeps that idle_prompt from coming, so the resume does nothing: phase,
# phase_at and the flags stay, the answer says why. Elsewhere it resumes as without text.
RS_TEXT="$(txt SMART_COMPACT_RESUME_REPLY_TEXT)"
ck "resume-text-reply-one-line" "1 0 new" "$([ -n "$RS_TEXT" ] && echo 1 || echo 0) $(printf '%s' "$RS_TEXT" | tr -cd '\n' | wc -c | tr -d ' ') $(printf '%s\n' "$RS_STOPPED" "$RS_ARMED" "$RS_STANDBY" "$RS_LATER" | grep -qxF -- "$RS_TEXT" && echo old || echo new)"
# rtext <name> <state...>: the resume with text from that state; the state must stay as written
# shellcheck disable=SC2086  # $FLAGS: several key=value words on purpose
rtext() {
  local name="$1"; shift
  RCMD='/smart-compact-resume  then the docs ' rcmd "$@"
  typer_gone
  local exp='' a
  for a in "$@"; do case "$a" in *' '*) ;; *) exp+="$a " ;; esac; done   # (cheap_obs has blanks: not compared)
  st_all "$name" "${exp% }"
  ck "$name-block" "rc=0 $(blk "$RS_TEXT")" "rc=$RC $(outj)"
  ck "$name-typed-back" "tmux -S $SOCK send-keys -l -t %3 then the docs " "$(grep ' send-keys ' "$FAKE_LOG")"
}
seed 40
OLD_AT=$(( $(date +%s) - 50 ))
rtext resume-cmd-text-paused phase=paused kind=planned phase_at=$OLD_AT cheap_obs="$OBS_A" armed_key=KEY1 $FLAGS
rtext resume-cmd-text-stopped phase=stopped kind=planned phase_at=$OLD_AT armed_key=KEY1 armed_win=5h armed_resets=$R5 $FLAGS
# (budget 1, context reached, tmux: without text this standby would stop, see resume-cmd-standby-stopped)
rtext resume-cmd-text-standby-would-stop phase=standby phase_at=$OLD_AT $FLAGS
# another hook makes the phase standby between the reading before the lock and the lock (paused with the same
# account before, so no budget was read): the resume reads again for that standby, which would stop, so the text
# still makes it do nothing. The change is injected right after the reading saw paused, when it takes the lock: a
# flock wrapper first on PATH rewrites the state once, at the planned flow's second lock (the first is __ttl_step's)
mkdir -p "$T/lockbin"
printf '#!/bin/bash\nif [ -e "%s" ] && [ "${1:-}" != -u ] && tr "\\0" " " < /proc/$PPID/cmdline 2>/dev/null | grep -q smart-compact-planned.sh; then\n  n=$(( $(cat "%s.n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "%s.n"\n  [ "$n" != 2 ] || { rm -f "%s" "%s.n"; printf "%%s\\n" phase=standby phase_at=%s dirty=0 %s > "%s"; }\nfi\nexec %s "$@"\n' \
  "$T/inject" "$T/inject" "$T/inject" "$T/inject" "$T/inject" "$OLD_AT" "$FLAGS" "$SDIR/smart-compact-state" "$(command -v flock)" > "$T/lockbin/flock"
chmod +x "$T/lockbin/flock"
set_state phase=paused kind=planned phase_at=$OLD_AT cheap_obs="$OBS_A" armed_key=KEY1 $FLAGS
: > "$FAKE_LOG"; : > "$T/inject"; rm -f "$T/inject.n"
PATH="$T/lockbin:$PATH" SEND_CWD="$R" send UserPromptSubmit --arg prompt '/smart-compact-resume  then the docs '
ck "resume-cmd-text-standby-raced-injected" "yes" "$([ ! -e "$T/inject" ] && echo yes || echo no)"
typer_gone
st_all "resume-cmd-text-standby-raced" "phase=standby phase_at=$OLD_AT $FLAGS"
ck "resume-cmd-text-standby-raced-block" "$(blk "$RS_TEXT")" "$(outj)"
# the same race without text: the resume is as before #107, no second reading (no helper call), the standby stays
# standby and the flags go
set_state phase=paused kind=planned phase_at=$OLD_AT cheap_obs="$OBS_A" armed_key=KEY1 $FLAGS
: > "$FAKE_LOG"; : > "$T/inject"; rm -f "$T/inject.n"
PATH="$T/lockbin:$PATH" SEND_CWD="$R" send UserPromptSubmit --arg prompt '/smart-compact-resume'
ck "resume-cmd-standby-raced-injected" "yes" "$([ ! -e "$T/inject" ] && echo yes || echo no)"
st_all "resume-cmd-standby-raced" "phase=standby $CLEARED"
ck "resume-cmd-standby-raced-block" "$(blk "$RS_STANDBY")|0" "$(outj)|$(grep -c '^helper ' "$FAKE_LOG")"
rtext resume-cmd-text-armed phase=armed kind=planned phase_at=$OLD_AT armed_key=KEY1 $FLAGS
# paused whose account changed: it is still paused and would go on as stopped
cfg b@x.com
rtext resume-cmd-text-paused-obs-changed phase=paused kind=planned phase_at=$OLD_AT cheap_obs="$OBS_A" armed_key=OLD $FLAGS
cfg a@x.com
# the standby would stop as seen before the lock, but under the lock the account has changed: it stays
# standby, so the resume takes effect (the decision is the lock's)
export STUB_SIDE="[ \"\$1\" = accounts ] && printf '50 $((R5 + 18000)) 20 $R7\\n' > \"\$HWAP_HINT_DIR/usage-a@x.com-org1\""
RCMD='/smart-compact-resume then the docs' rcmd phase=standby $FLAGS
unset STUB_SIDE
typer_gone
st_all "resume-cmd-text-standby-changed-under-lock" "phase=standby $CLEARED"
ck "resume-cmd-text-standby-changed-under-lock-block" "rc=0 $(blk "$RS_STANDBY")" "rc=$RC $(outj)"
cfg a@x.com
# paused whose account changed, with a budget too high to stop on the new account: still a paused, which would go on as
# stopped, so the text makes the resume do nothing
seed 6; cfg b@x.com
RCMD='/smart-compact-resume then the docs' rcmd phase=paused kind=planned cheap_obs="$OBS_A" armed_key=OLD $FLAGS
typer_gone
st_all "resume-cmd-text-paused-obs-changed-stays" "phase=paused kind=planned $FLAGS"
ck "resume-cmd-text-paused-obs-changed-stays-block" "rc=0 $(blk "$RS_TEXT")" "rc=$RC $(outj)"
cfg a@x.com; seed 40
# where it resumes as without text: the flags go, the usual answer, the text is typed back
seed 6
RCMD='/smart-compact-resume  then the docs ' rcmd phase=standby $FLAGS
typer_gone
st_all "resume-cmd-text-standby-stays" "phase=standby $CLEARED"
ck "resume-cmd-text-standby-stays-block" "rc=0 $(blk "$RS_STANDBY")" "rc=$RC $(outj)"
ck "resume-cmd-text-typed-back" "tmux -S $SOCK send-keys -l -t %3 then the docs " "$(grep ' send-keys ' "$FAKE_LOG")"
seed 40
for ph in to-compact waiting; do
  RCMD='/smart-compact-resume then the docs' rcmd phase=$ph kind=planned $FLAGS
  typer_gone
  st_all "resume-cmd-text-$ph" "phase=$ph kind=planned $CLEARED"
  ck "resume-cmd-text-$ph-block" "rc=0 $(blk "$RS_LATER")" "rc=$RC $(outj)"
done
RCMD='/smart-compact-resume then the docs' rcmd phase=queued kind=forced interrupted=1 $FLAGS
typer_gone
st_all "resume-cmd-text-forced-queued" "phase=queued kind=forced $CLEARED"
ck "resume-cmd-text-forced-queued-block" "rc=0 $(blk "$RS_LATER")" "rc=$RC $(outj)"
# text on a line of its own counts too; blanks and newlines alone are no text
RCMD=$'/smart-compact-resume\nthen the docs' rcmd phase=stopped kind=planned phase_at=$OLD_AT armed_key=KEY1 $FLAGS
typer_gone
st_all "resume-cmd-text-next-line" "phase=stopped phase_at=$OLD_AT $FLAGS"
ck "resume-cmd-text-next-line-block" "rc=0 $(blk "$RS_TEXT")" "rc=$RC $(outj)"
RCMD=$'/smart-compact-resume  \n\n' rcmd phase=paused kind=planned cheap_obs="$OBS_A" $FLAGS
st_all "resume-cmd-blank-rest" "phase=stopped kind=planned $CLEARED"
ck "resume-cmd-blank-rest-block" "rc=0 $(blk "$RS_STOPPED")" "rc=$RC $(outj)"
unset FAKE_SCREEN FAKE_CURSOR

# ---- /smart-compact-skip: handled by the hook and blocked (one sent at work is above), for the rest of the window (#98) ----
S_TAKEOVER="$(txt SMART_COMPACT_SKIP_REPLY_TAKEOVER)"
ck "skip-replies-one-line" "4 0 4" "$(for r in "$S_STANDBY" "$S_ARMED" "$S_STOPPED" "$S_TAKEOVER"; do [ -n "$r" ] && echo x; done | wc -l | tr -d ' ') $(printf '%s' "$S_STANDBY$S_ARMED$S_STOPPED$S_TAKEOVER" | tr -cd '\n' | wc -c | tr -d ' ') $(printf '%s\n' "$S_STANDBY" "$S_ARMED" "$S_STOPPED" "$S_TAKEOVER" | sort -u | wc -l | tr -d ' ')"
cfg a@x.com
export FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0"
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current"
seed 40   # budget (97-50)/40 = 1 on the 5h window of KEY1
# scmd <state...>: /smart-compact-skip from that state, through the entry (both flows run)
scmd() { PCMD="${SCMD:-/smart-compact-skip}" pcmd "$@"; }
SKIP_WIN="skip=1 skip_key=KEY1 skip_win=5h skip_resets=$R5"
# standby: the window is recorded (the account and the window the budget counts on, like suppress),
# nothing else changes; a blocked prompt is no turn, so dirty is not counted
scmd phase=standby dirty=2
st_all "skip-cmd-standby" "phase=standby $SKIP_WIN suppress=0 pending_inject= dirty=2"
ck "skip-cmd-standby-block" "rc=0 $(blk "$S_STANDBY")" "rc=$RC $(outj)"
# armed: back to standby, and the agent is told on its next tool call that it need not stop
scmd phase=armed kind=planned dirty=2 armed_key=KEY1 armed_win=5h armed_resets=$R5
st_all "skip-cmd-armed" "phase=standby kind= $SKIP_WIN suppress=0 pending_inject=cancel dirty=2"
ck "skip-cmd-armed-block" "rc=0 $(blk "$S_ARMED")" "rc=$RC $(outj)"
read_any
ck "skip-cmd-armed-cancel-injected" "$(txt SMART_COMPACT_CANCEL_TEXT)" "$(ctx)"
st_all "skip-cmd-armed-after-inject" "phase=standby pending_inject= skip=1"
# stopped and paused: back to standby (no suppress: the skip is what keeps the window quiet); leaving
# paused uses the pause flag up
scmd phase=stopped kind=planned dirty=2
st_all "skip-cmd-stopped" "phase=standby kind= $SKIP_WIN suppress=0 dirty=2"
ck "skip-cmd-stopped-block" "rc=0 $(blk "$S_STOPPED")" "rc=$RC $(outj)"
scmd phase=paused kind=planned pause=1 pause_obs="$OBS_A" dirty=2
st_all "skip-cmd-paused" "phase=standby kind= $SKIP_WIN pause=0 suppress=0 dirty=2"
ck "skip-cmd-paused-block" "rc=0 $(blk "$S_STOPPED")" "rc=$RC $(outj)"
# a later phase of this flow: taken over like the user talking there (story 4), standby with suppress; the compact
# may already run or be done, so the answer says only the switch (and the round) is off, not the compact
for ph in to-compact compacting waiting continuing; do
  scmd phase=$ph kind=planned dirty=2 armed_key=ARMK armed_win=7d armed_resets=777
  st_all "skip-cmd-$ph" "phase=standby kind= $SKIP_WIN suppress=1 suppress_key=KEY1 suppress_win=5h suppress_resets=$R5 dirty=2"
  ck "skip-cmd-$ph-block" "rc=0 $(blk "$S_TAKEOVER")" "rc=$RC $(outj)"
done
# a phase of the forced flow goes on (the forced switch is not skipped): only the skip is recorded
for ph in queued stopping compacting waiting; do
  scmd phase=$ph kind=forced interrupted=1 pc_pid=$$ dirty=2
  st_all "skip-cmd-forced-$ph" "phase=$ph kind=forced interrupted=1 $SKIP_WIN suppress=0 dirty=2"
  ck "skip-cmd-forced-$ph-block" "rc=0 $(blk "$S_STANDBY")" "rc=$RC $(outj)"
done
# the skip ends a pause flag in every phase, not only paused: this window is not to be touched, and a flag
# left behind would pause the next window's planned switch
for ph in standby armed to-compact; do
  scmd phase=$ph kind=$([ $ph = standby ] || echo planned) pause=1 dirty=2
  st_all "skip-cmd-pause-flag-$ph" "phase=standby skip=1 pause=0"
done
for ph in queued compacting; do
  scmd phase=$ph kind=forced interrupted=1 pc_pid=$$ pause=1 dirty=2
  st_all "skip-cmd-pause-flag-forced-$ph" "phase=$ph kind=forced skip=1 pause=0"
done
# the forced flow runs no gate for the command: the planned flow's block is the hook's only output
export STUB_GATE='echo switch 2'
scmd phase=standby
ck "skip-cmd-forced-no-gate" "rc=0 $(blk "$S_STANDBY")|" "rc=$RC $(outj)|$(grep -v -e '^helper current' -e '^helper accounts' -e ' #{pane_pid}$' "$FAKE_LOG")"
unset STUB_GATE
# the window when the budget does not name one: armed_* while the flow runs (they are this flow's
# window), else the 5h window of the account of now (the statusline's hint), so the skip still ends
rm -f "$RHIST"
scmd phase=armed kind=planned armed_key=ARMK armed_win=7d armed_resets=777
st_all "skip-cmd-no-budget-armed" "skip=1 skip_key=ARMK skip_win=7d skip_resets=777"
scmd phase=standby armed_key=OLDK armed_win=7d armed_resets=777
st_all "skip-cmd-no-budget-standby" "skip=1 skip_key=a@x.com-org1 skip_win=5h skip_resets=$R5"
printf 'error:cswap_failed\n' > "$T/current"
seed 40
scmd phase=standby
st_all "skip-cmd-helper-error" "skip=1 skip_key=a@x.com-org1 skip_win=5h skip_resets=$R5"
rm -f "$CLAUDE_CONFIG_DIR/.claude.json"
scmd phase=standby
st_all "skip-cmd-nothing-known" "skip=1 skip_key= skip_win= skip_resets=0"
cfg a@x.com
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current"
# only the first word counts
SCMD='how does /smart-compact-skip work' scmd phase=stopped kind=planned dirty=2
st_all "skip-cmd-not-first-word" "phase=paused skip=0 dirty=3"
no_stdout "skip-cmd-not-first-word-quiet"
SCMD='/smart-compact-skipx' scmd phase=standby dirty=2
st_all "skip-cmd-other-word" "phase=standby skip=0 dirty=3"
# the text after the command goes back into the input box, like /smart-compact-pause's
SCMD='/smart-compact-skip  then run the tests ' scmd phase=standby
typer_gone
ck "skip-cmd-text-typed-back" "tmux -S $SOCK send-keys -l -t %3 then run the tests " "$(grep ' send-keys ' "$FAKE_LOG")"
ck "skip-cmd-text-block" "$(blk "$S_STANDBY")" "$(outj)"
# (sent at work, the text goes to the agent with the command)
SCMD='/smart-compact-skip  then run the tests ' FAKE_UPTIME=5000.00 scmd phase=stopped kind=planned marker_up=5000.00
sent_on "at-work-text" "$S_STOPPED"
sleep 1; ck "at-work-text-not-typed-back" "" "$(grep ' send-keys ' "$FAKE_LOG")"
unset FAKE_SCREEN FAKE_CURSOR

# skip, then resume (#97): resume drops the skip and its window (__skip_clear), and the flow recomputes at once:
# budget 1, tmux and a context that counts as reached put it straight into stopped
export FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0"
seed 40
scmd phase=standby dirty=2
st_all "skip-then-resume-skipped" "phase=standby $SKIP_WIN"
: > "$FAKE_LOG"; SEND_CWD="$R" send UserPromptSubmit --arg prompt "/smart-compact-resume"
st_all "skip-then-resume-cleared" "phase=stopped kind=planned skip=0 skip_key= skip_win= skip_resets=0 armed_key=KEY1 armed_win=5h armed_resets=$R5 dirty=2"
ck "skip-then-resume-block" "rc=0 $(blk "$RS_STOPPED")" "rc=$RC $(outj)"
unset FAKE_SCREEN FAKE_CURSOR

# ---- within the skipped window the flow does not arm; a new window or account arms as usual (#98) ----
cfg a@x.com
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current"
# skarm <name> <skip fields...> <want>: a completion that would arm (budget 1), from standby with that skip
skarm() {
  local name="$1" want="${*: -1}"
  seed 40 1; units 2
  set_state phase=standby "${@:2:$#-2}"
  wrote
  st_all "$name" "$want"
}
skarm skip-window-no-arm skip=1 skip_key=KEY1 skip_win=5h skip_resets=$R5 "phase=standby skip=1 skip_key=KEY1 skip_win=5h skip_resets=$R5"
ck "skip-window-no-arm-quiet" "" "$(ctx)"
skarm skip-window-jitter-no-arm skip=1 skip_key=KEY1 skip_win=5h skip_resets=$((R5 - 3)) "phase=standby skip=1"
skarm skip-window-7d-no-arm skip=1 skip_key=KEY1 skip_win=7d skip_resets=$R7 "phase=standby skip=1"
skarm skip-window-unknown-no-arm skip=1 skip_key= skip_win= skip_resets=0 "phase=standby skip=1"
skarm skip-window-reset-arms skip=1 skip_key=KEY1 skip_win=5h skip_resets=$((R5 - 18000)) "phase=armed skip=0 skip_key= skip_win= skip_resets=0"
ck "skip-window-reset-arms-pause-text" "$(txt SMART_COMPACT_PAUSE_TEXT)" "$(ctx)"
skarm skip-window-7d-reset-arms skip=1 skip_key=KEY1 skip_win=7d skip_resets=$((R7 - 604800)) "phase=armed skip=0"
skarm skip-account-changed-arms skip=1 skip_key=KEY9 skip_win=5h skip_resets=$R5 "phase=armed skip=0 skip_key="
# the helper's current with no usage data (`none - 0 0 0 0`, cswap's usage missing for a moment) knows nothing: the
# skip holds and stays, as suppress does (the budget is unknown then, so nothing arms either)
printf 'none - 0 0 0 0\n' > "$T/current"
skarm skip-window-helper-none-keeps skip=1 skip_key=KEY1 skip_win=5h skip_resets=$R5 "phase=standby skip=1 skip_key=KEY1 skip_win=5h skip_resets=$R5"
# the helper's tolerance (the 10th field of current) decides what is the same window, like suppress
printf 'usage KEY1 50 %s 20 %s 97 99 120 5\n' $R5 $R7 > "$T/current"
skarm skip-window-helper-tol-holds skip=1 skip_key=KEY1 skip_win=5h skip_resets=$((R5 - 5)) "phase=standby skip=1"
printf 'usage KEY1 50 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current"
skarm skip-window-helper-tol-3-ends skip=1 skip_key=KEY1 skip_win=5h skip_resets=$((R5 - 5)) "phase=armed skip=0"
# a completion that would not arm keeps a skip that holds
seed 6 1; units 2
set_state phase=standby skip=1 skip_key=KEY1 skip_win=5h skip_resets=$R5
wrote
st_all "skip-window-no-arm-budget-ok" "phase=standby skip=1 skip_key=KEY1"

# ---- leaving paused ----
# the user's /compact or Claude Code's auto-compact while paused is the flow's compact: compacting,
# with user_compact=1 (no 繼續 afterwards); leaving paused uses the flag up
for trig in manual auto; do
  set_state phase=paused kind=planned pause=1 dirty=1 armed_key=K
  send PreCompact --arg trigger $trig
  st_all "paused-precompact-$trig" "phase=compacting kind=planned user_compact=1 pause=0 suppress=0 dirty=2 armed_key=K"
  no_stdout "paused-precompact-$trig-quiet"
done
# PostCompact of that compact: the planned query is asked and the switch made as usual (a round
# joined or started), but 繼續 is not typed (the user compacted, the user goes on), and the flow ends
# in standby
export FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0"
pchist 20 10; pc_cur $R5
printf 'usage KEY2 10 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current-alt"
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 > "$T/accounts"
echo 'switch 2' > "$T/planned"
export STUB_SIDE="grep -q '^cswap switch 2' \"\$FAKE_LOG\" && cp \"$T/current-alt\" \"\$STUB_CURRENT\"; \"$T/apply-switch\""
pc_bg user_compact=1 suppress=1; pc_wait 10
unset STUB_SIDE
ck "paused-pc-switch-rc" "0" "$RC"
ck "paused-pc-switch-switched" "cswap switch 2" "$(switched)"
ck "paused-pc-switch-no-continue" "" "$(sent)"
st_all "paused-pc-switch-state" "phase=standby kind= user_compact=0 suppress=0 pc_pid=0"
no_stdout "paused-pc-switch-quiet"
pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 > "$T/accounts"
echo stay > "$T/planned"
pc_bg user_compact=1; pc_wait 10
ck "paused-pc-stay" "0||" "$RC|$(switched)|$(sent)"
st_all "paused-pc-stay-state" "phase=standby user_compact=0 pc_pid=0"
: > "$T/accounts"; : > "$T/planned"
unset FAKE_SCREEN FAKE_CURSOR

# ---- a manual /compact after the user took the planned flow over (suppress_takeover) ----
# While the takeover's suppress holds for the account and window of now, the user's /compact is the flow's
# compact, as from paused: compacting with user_compact=1, whatever the budget and the context. Any other compact
# in standby is left alone: Claude Code's auto-compact, one after the suppress of a timeout, one in another window
# or account, one after a skip, and one while a round is on (the forced flow's PostCompact holds that one).
pc_cur $R5
TKS="suppress=1 suppress_key=KEY1 suppress_win=5h suppress_resets=$R5"
set_state phase=standby $TKS suppress_takeover=1 dirty=1
send PreCompact --arg trigger manual
st_all "takeover-compact-manual" "phase=compacting kind=planned user_compact=1 $TKS suppress_takeover=1 dirty=2"
no_stdout "takeover-compact-manual-quiet"
set_state phase=standby $TKS suppress_takeover=0
send PreCompact --arg trigger manual
st_all "takeover-compact-timeout-suppress" "phase=standby user_compact=0"
set_state phase=standby
send PreCompact --arg trigger manual
st_all "standby-compact-manual-unchanged" "phase=standby user_compact=0"
set_state phase=standby
send PreCompact --arg trigger auto
st_all "standby-compact-auto-unchanged" "phase=standby user_compact=0"
set_state phase=standby $TKS suppress_takeover=1
send PreCompact --arg trigger auto
st_all "takeover-compact-auto" "phase=standby user_compact=0 suppress_takeover=1"
set_state phase=standby suppress=1 suppress_key=KEY1 suppress_win=5h suppress_resets=$((R5 - 18000)) suppress_takeover=1
send PreCompact --arg trigger manual
st_all "takeover-compact-window-reset" "phase=standby user_compact=0"
set_state phase=standby suppress=1 suppress_key=KEY9 suppress_win=5h suppress_resets=$R5 suppress_takeover=1
send PreCompact --arg trigger manual
st_all "takeover-compact-account-changed" "phase=standby user_compact=0"
set_state phase=standby $TKS suppress_takeover=1
send UserPromptSubmit --arg prompt "/smart-compact-skip"
send PreCompact --arg trigger manual
st_all "takeover-skip-then-compact" "phase=standby user_compact=0 skip=1"
board "session other compacting $(date +%s)"
set_state phase=standby $TKS suppress_takeover=1
send PreCompact --arg trigger manual
st_all "takeover-compact-round-on" "phase=standby user_compact=0"
rm -f "$BRD" "$LST" "$ENDED"
# (the helper failing: the window counts as the same, as for suppress itself; the planned query decides after)
printf 'error:cswap_failed\n' > "$T/current"
set_state phase=standby $TKS suppress_takeover=1
send PreCompact --arg trigger manual
st_all "takeover-compact-helper-error" "phase=compacting user_compact=1"
# (to-compact taken over, then the flow's own /compact runs: whoever typed it, the compact is happening, so the
# account is switched on it)
pc_cur $R5
set_state phase=to-compact armed_key=KEY1 armed_win=5h armed_resets=$R5
send UserPromptSubmit --arg prompt "wait, one more thing"
send PreCompact --arg trigger manual
st_all "takeover-to-compact-then-compact" "phase=compacting user_compact=1 suppress=1 suppress_takeover=1"
# ... also when the takeover lands between PreCompact's first look (to-compact, so no helper asked) and its lock: it
# asks the helper then and looks again. Pinned with a flock that writes the takeover's standby on its third call,
# PreCompact's lock (the timeout check locks and unlocks first), on the planned flow alone.
mkdir -p "$T/swapbin"
cat > "$T/swapbin/flock" <<SWAP
#!/bin/bash
n=\$(( \$(cat "$T/swap-n" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$T/swap-n"
[ "\$n" != 3 ] || cp "$T/swap-state" "$SDIR/smart-compact-state"
exec $(command -v flock) "\$@"
SWAP
chmod +x "$T/swapbin/flock"
set_state phase=standby $TKS suppress_takeover=1; cp "$SDIR/smart-compact-state" "$T/swap-state"
set_state phase=to-compact armed_key=KEY1 armed_win=5h armed_resets=$R5; rm -f "$T/swap-n"
PATH="$T/swapbin:$PATH" pflow planned PreCompact --arg trigger manual
st_all "takeover-before-precompact-lock" "phase=compacting user_compact=1 suppress=1 suppress_takeover=1"
ck "takeover-before-precompact-lock-swapped" "yes" "$([ "$(cat "$T/swap-n" 2>/dev/null)" -ge 3 ] && echo yes)"
# ... it goes back once only: when the state changed again before the second lock (here: a timeout's standby, not
# the takeover's), the compact is left alone and this time nothing switches
cat > "$T/swapbin/flock" <<SWAP
#!/bin/bash
n=\$(( \$(cat "$T/swap-n" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$T/swap-n"
[ "\$n" != 3 ] || cp "$T/swap-state" "$SDIR/smart-compact-state"
[ "\$n" != 5 ] || cp "$T/swap-state2" "$SDIR/smart-compact-state"
exec $(command -v flock) "\$@"
SWAP
set_state phase=standby $TKS suppress_takeover=0; cp "$SDIR/smart-compact-state" "$T/swap-state2"
set_state phase=to-compact armed_key=KEY1 armed_win=5h armed_resets=$R5; rm -f "$T/swap-n"
PATH="$T/swapbin:$PATH" pflow planned PreCompact --arg trigger manual
st_all "takeover-before-precompact-lock-again" "phase=standby user_compact=0 suppress=1 suppress_takeover=0"
ck "takeover-before-precompact-lock-again-swapped" "yes" "$([ "$(cat "$T/swap-n" 2>/dev/null)" -ge 5 ] && echo yes)"
# A manual /compact while still compacting after a takeover (the compact before it was cancelled: Esc, or nothing
# to compact, so no PostCompact came): that compact is over, so this one is the takeover's compact again
set_state phase=compacting kind=planned phase_at=$(( $(date +%s) - 300 )) user_compact=1 $TKS suppress_takeover=1
send PreCompact --arg trigger manual
st_all "takeover-compact-after-cancelled" "phase=compacting kind=planned user_compact=1 $TKS suppress_takeover=1"
ck "takeover-compact-after-cancelled-restarted" "yes" "$([ $(( $(date +%s) - $(st phase_at) )) -lt 60 ] && echo yes)"
# ... but not the flow's own compact that was cancelled (user_compact=0): taken over as any other compact
set_state phase=compacting kind=planned user_compact=0 $TKS suppress_takeover=1
send PreCompact --arg trigger manual
st_all "takeover-compact-after-cancelled-own" "phase=standby user_compact=0 suppress_takeover=0"
# PostCompact of that compact: the planned query decides as after paused (switch: a round started or joined, the
# account switched), never 繼續, and the flow ends in standby with the takeover's suppress as it was
export FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0"
pchist 20 10; pc_cur $R5
printf 'usage KEY2 10 %s 20 %s 97 99 120 3\n' $R5 $R7 > "$T/current-alt"
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 > "$T/accounts"
echo 'switch 2' > "$T/planned"
export STUB_SIDE="grep -q '^cswap switch 2' \"\$FAKE_LOG\" && cp \"$T/current-alt\" \"\$STUB_CURRENT\"; \"$T/apply-switch\""
pc_bg user_compact=1 $TKS suppress_takeover=1; pc_wait 10
unset STUB_SIDE
ck "takeover-pc-switch" "0|cswap switch 2|" "$RC|$(switched)|$(sent)"
st_all "takeover-pc-switch-state" "phase=standby kind= user_compact=0 pc_pid=0 $TKS suppress_takeover=1"
no_stdout "takeover-pc-switch-quiet"
pc_cur $R5
printf '1 KEY1 1 1 50 %s 20 %s 1 1\n2 KEY2 0 1 10 %s 20 %s 1 1\n' $R5 $R7 $R5 $R7 > "$T/accounts"
echo stay > "$T/planned"
pc_bg user_compact=1 $TKS suppress_takeover=1; pc_wait 10
ck "takeover-pc-stay" "0||" "$RC|$(switched)|$(sent)"
st_all "takeover-pc-stay-state" "phase=standby user_compact=0 pc_pid=0 $TKS suppress_takeover=1"
echo 'error:cswap_failed' > "$T/planned"
pc_bg user_compact=1 $TKS suppress_takeover=1; pc_wait 10
ck "takeover-pc-planned-error" "0||" "$RC|$(switched)|$(sent)"
st_all "takeover-pc-planned-error-state" "phase=standby user_compact=0 pc_pid=0 $TKS suppress_takeover=1"
: > "$T/accounts"; : > "$T/planned"
unset FAKE_SCREEN FAKE_CURSOR

# the account or the window the flow was armed on changed while paused: paused stays, only the user ends it.
# Looked at on the main agent's tool calls and on the user's prompts
cfg a@x.com
for how in ptu prompt; do
  set_state phase=paused kind=planned pause=1 cheap_obs="$OBS_A" armed_key=KEY1 armed_win=5h armed_resets=$R5
  case $how in ptu) read_any ;; prompt) SEND_CWD="$R" send UserPromptSubmit --arg prompt "hi" ;; esac
  st_all "paused-same-account-$how" "phase=paused pause=1"
  no_stdout "paused-same-account-$how-quiet"
  cfg b@x.com
  set_state phase=paused kind=planned pause=1 cheap_obs="$OBS_A" armed_key=KEY1 armed_win=5h armed_resets=$R5
  case $how in ptu) read_any ;; prompt) SEND_CWD="$R" send UserPromptSubmit --arg prompt "hi" ;; esac
  st_all "paused-account-changed-$how" "phase=paused kind=planned pause=1 suppress=0"
  no_stdout "paused-account-changed-$how-quiet"
  cfg a@x.com
  printf '50 %s 20 %s\n' $((R5 + 18000)) $R7 > "$HWAP_HINT_DIR/usage-a@x.com-org1"
  set_state phase=paused kind=planned pause=1 cheap_obs="$OBS_A" armed_key=KEY1 armed_win=5h armed_resets=$R5
  case $how in ptu) read_any ;; prompt) SEND_CWD="$R" send UserPromptSubmit --arg prompt "hi" ;; esac
  st_all "paused-window-reset-$how" "phase=paused pause=1"
  cfg a@x.com
done
# a reset moved by 3 s: paused stays
printf '50 %s 20 %s\n' $((R5 + 2)) $R7 > "$HWAP_HINT_DIR/usage-a@x.com-org1"
set_state phase=paused kind=planned pause=1 cheap_obs="$OBS_A"
read_any
st_all "paused-window-jitter-stays" "phase=paused pause=1"
cfg a@x.com
# a subagent's tool call on another account: paused stays
cfg b@x.com
set_state phase=paused kind=planned pause=1 cheap_obs="$OBS_A"
read_any --arg agent_id ag1
st_all "paused-account-changed-subagent-stays" "phase=paused pause=1"
cfg a@x.com
# no observation at arming time (cheap_obs empty), on another account: paused stays
cfg b@x.com
set_state phase=paused kind=planned pause=1 cheap_obs=
read_any
st_all "paused-no-obs-stays" "phase=paused pause=1"
cfg a@x.com

# a pause given in standby waits for the next planned switch, also when the account or a window changed
# since (the completion arms as usual, the flag stays). No account or windows are recorded with it
seed 40 1; units 2
set_state phase=standby pause=1 pause_obs="$OBS_A"
wrote
st_all "pause-flag-standby-same-account" "phase=armed pause=1"
ck "pause-flag-standby-same-account-obs" "" "$(st pause_obs)"
seed 40 1; units 2
set_state phase=standby pause=1 pause_obs="b@x.com-org1 $R5 $R7"
wrote
st_all "pause-flag-standby-account-changed" "phase=armed pause=1 pause_obs="
seed 40 1; units 2
set_state phase=standby pause=1 pause_obs="a@x.com-org1 $((R5 - 18000)) $R7"
wrote
st_all "pause-flag-standby-window-reset" "phase=armed pause=1 pause_obs="
# a flag kept from a later phase: it waits for the next planned switch
seed 40 1; units 2
set_state phase=standby pause=1 pause_obs=
wrote
st_all "pause-flag-standby-no-obs" "phase=armed pause=1"
ck "pause-flag-standby-no-obs-recorded" "" "$(st pause_obs)"
# a flag given during a compact stays through a completion in standby that does not arm, and through an
# account change after that
seed 6 1; units 2
set_state phase=standby pause=1 pause_obs=
wrote
st_all "pause-flag-obs-recorded-no-arm" "phase=standby pause=1"
ck "pause-flag-obs-recorded-no-arm-obs" "" "$(st pause_obs)"
cfg b@x.com; seed 40 1; units 2
sed -i 's/^progress_done=.*/progress_done=0/' "$SDIR/smart-compact-state"   # (the same completion counts again)
wrote
st_all "pause-flag-obs-recorded-then-kept" "phase=armed pause=1 pause_obs="
cfg a@x.com
# a flag given during a compact (to-compact) is for the next planned switch: it stays when this flow ends in
# standby (after its own switch), and through a change before any later completion
cfg a@x.com
pcmd phase=to-compact kind=planned
sed -i 's/^phase=to-compact$/phase=continuing/' "$SDIR/smart-compact-state"   # (compacted, switched, 繼續 typed)
SEND_CWD="$R" send UserPromptSubmit --arg prompt "繼續"
st_all "pause-flag-later-flow-end" "phase=standby pause=1"
ck "pause-flag-later-flow-end-obs" "" "$(st pause_obs)"
cfg b@x.com; seed 40 1; units 2
wrote
st_all "pause-flag-later-changed-before-completion" "phase=armed pause=1 pause_obs="
cfg a@x.com
# the same for a flag given during the forced flow: its end (here its stopping timeout) keeps it
set_state phase=stopping kind=forced phase_at=$(( $(date +%s) - 200 )) pause=1 pause_obs=
send Stop --arg last_assistant_message "x" --argjson background_tasks '[]' --argjson session_crons '[]'
st_all "pause-flag-forced-end" "phase=standby pause=1"
ck "pause-flag-forced-end-obs" "" "$(st pause_obs)"
cfg b@x.com; seed 40 1; units 2
wrote
st_all "pause-flag-forced-changed-before-completion" "phase=armed pause=1 pause_obs="
cfg a@x.com
# armed + pause, then the forced flow takes the flow over and switches the account: back in standby
# the flag stays, so the next planned switch on the new account pauses too
export FAKE_SCREEN="$T/screen-empty" FAKE_CURSOR="2 1 0"
pcmd phase=armed armed_key=KEY1 armed_win=5h armed_resets=$R5
sed -i 's/^phase=armed$/phase=standby/' "$SDIR/smart-compact-state"   # (the forced flow came and went)
cfg b@x.com; seed 40 1; units 2
wrote
st_all "pause-flag-armed-forced-switch-kept" "phase=armed pause=1 pause_obs="
stop "$MARK"
st_all "pause-flag-armed-forced-switch-pauses" "phase=paused kind=planned pause=1"
cfg a@x.com
# armed + pause, then the window resets: the budget recovers and armed goes back to standby (cancel);
# the next arming is in the new window and the flag stays
pcmd phase=armed armed_key=KEY1 armed_win=5h armed_resets=$R5 progress="$PRGP" cheap_obs="$OBS_A"
printf '50 %s 20 %s\n' $((R5 + 18000)) $R7 > "$HWAP_HINT_DIR/usage-a@x.com-org1"
seed 5 1; units 2
wrote
st_all "pause-flag-armed-window-reset-cancel" "phase=standby pause=1"
seed 40 2; units 3
wrote
st_all "pause-flag-armed-window-reset-kept" "phase=armed pause=1 pause_obs="
cfg a@x.com
# a state file an older version wrote, with the flag's account (another one) in pause_obs: the flag holds, the
# completion arms, pause_obs is gone once written, and the agent's stop pauses
seed 40 1; units 2
set_state phase=standby pause=1 pause_obs="b@x.com-org1 $R5 $R7"
wrote
st_all "pause-flag-old-state-file" "phase=armed pause=1"
ck "pause-flag-old-state-file-no-obs-line" "0" "$(grep -c '^pause_obs=' "$SDIR/smart-compact-state")"
stop "$MARK"
st_all "pause-flag-old-state-file-pauses" "phase=paused kind=planned pause=1"
# the flag next to a takeover's suppress of another account: the completion drops the suppress (the account
# changed), the flag stays, and the flow arms
cfg b@x.com; seed 40 1; units 2
set_state phase=standby pause=1 suppress=1 suppress_key=KEY0 suppress_win=5h suppress_resets=$R5 suppress_takeover=1
wrote
st_all "pause-flag-suppress-account-changed" "phase=armed pause=1 suppress=0 suppress_takeover=0"
cfg a@x.com
unset FAKE_SCREEN FAKE_CURSOR

# SessionStart (a new session, not compact's) ends paused and drops the flag like every other phase
for ph in paused standby armed; do
  set_state phase=$ph kind=planned pause=1 pause_obs=x user_compact=1
  send SessionStart --arg source startup
  st_all "ss-pause-$ph" "phase=standby pause=0 pause_obs= user_compact=0"
done
set_state phase=paused kind=planned pause=1
send SessionStart --arg source compact
st_all "ss-pause-compact-unchanged" "phase=paused pause=1"

# __suppress_holds <key> <win> <resets>, on CUR (the helper's `current`): 0 while the stored account and window
# still match, the reset within the tolerance `current` carries (3 s without one), 1 when not; nothing stored,
# nothing known of now (no line, an error, key -) or a window other than 5h/7d holds
# rows: <key>;<win>;<resets>;<CUR>;<want rc>
while IFS=';' read -r skey swin sres cur want; do
  out="$(bash -c '. "$1"; CUR="$5"; __suppress_holds "$2" "$3" "$4"; echo $?' _ "$T/hooks/smart-compact-planned.sh" "$skey" "$swin" "$sres" "$cur")"
  ck "suppress-holds [$skey $swin $sres | $cur]" "$want" "$out"
done <<'ROWS'
;5h;100;usage K 10 100 20 900 80 90 60 3;0
K;5h;100;;0
K;5h;100;error:cswap_failed;0
K;5h;100;none - 0 0 0 0 80 90 60 3;0
K;5h;100;usage L 10 100 20 900 80 90 60 3;1
K;5h;100;usage K 10 103 20 900 80 90 60 3;0
K;5h;100;usage K 10 97 20 900 80 90 60 3;0
K;5h;100;usage K 10 104 20 900 80 90 60 3;1
K;5h;100;usage K 10 96 20 900 80 90 60 3;1
K;7d;900;usage K 10 100 20 900 80 90 60 3;0
K;7d;900;usage K 10 900 20 100 80 90 60 3;1
K;;0;usage K 10 100 20 900 80 90 60 3;0
K;5h;100;usage K 10 105 20 900 80 90 60 5;0
K;5h;100;usage K 10 106 20 900 80 90 60 5;1
K;5h;100;usage K 10 104 20 900;1
K;5h;100;usage K 10 103 20 900;0
ROWS

unset TMUX TMUX_PANE

exit $fail
