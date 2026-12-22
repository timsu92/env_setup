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

round_hook_setup() {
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
}
