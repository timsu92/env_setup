#!/usr/bin/env bash
# The planned switch flow of smart compact, run by smart-compact.sh (the hook Claude
# Code calls; this script is never registered on its own): pause at a task
# boundary, /compact through the terminal multiplexer, switch account, send
# 繼續.
# The forced switch flow (smart-compact-forced.sh) runs a separate
# compact-before-switch flow on the same state file and lock. Both flows keep
# their phases there, `kind` says whose a phase is, and a phase of the forced
# flow reads as standby here (__planned_owns): this flow neither arms, takes
# over, expires nor moves it, and writes it back as it found it. From armed or
# stopped the forced flow turns the phase into its own queued; the next write
# of this flow, which re-reads the file under the lock, sees that.
# smart-compact.sh runs it on PostToolUse, Stop, Notification, PreCompact,
# PostCompact, SessionStart and UserPromptSubmit (not PreToolUse), in parallel
# with the forced flow.
# It never blocks Claude Code, so it never exits 2. Its exit codes: 1 when a
# SIGTERM/SIGHUP cancels PostCompact's wait (__on_signal), 0 on every other
# path, a missing library included. Nothing goes to stdout except PostToolUse's
# additionalContext JSON, SessionStart's one-line systemMessage and UserPromptSubmit's block
# of its own commands (/smart-compact-pause, /smart-compact-skip).
set -u

# The rc file of smart-compact.sh (#78): the entry hands this flow a path in
# SMART_COMPACT_RC_FILE and prefers the code written there over what its `wait`
# reports, which can be wrong when a signal races with this flow's exit.
# The function below shadows the `exit` builtin on purpose: every exit of this
# flow, a signal handler's `exit 1` and any exit added later included, stores
# its code in __RC_CODE before it sets __RC_EXITING, and the EXIT trap writes
# __RC_CODE (not $?) only when __RC_EXITING is set. A fatal signal this flow
# does not trap also runs the EXIT trap, with a stale $? and no `exit` call, so
# nothing is written and the entry keeps `wait`'s 128+n. One that lands inside
# the function itself still finds the chosen code. Run on its own (no
# SMART_COMPACT_RC_FILE) this writes nothing. The variable is not passed on to
# the programs this flow starts.
__RC_FILE="${SMART_COMPACT_RC_FILE-}" __RC_EXITING=0 __RC_CODE=
unset SMART_COMPACT_RC_FILE
exit() { local rc=$?; __RC_CODE="${1:-$rc}"; __RC_EXITING=1; builtin exit "$__RC_CODE"; }
[ -z "$__RC_FILE" ] || trap '[ "$__RC_EXITING" = 0 ] || { printf "%s\n" "$__RC_CODE" > "$__RC_FILE"; } 2>/dev/null' EXIT
# The entry's pid (smart-compact.sh, the registered hook), empty when this runs on its own.
__ENTRY_PID="${SMART_COMPACT_ENTRY_PID-}"
unset SMART_COMPACT_ENTRY_PID

# Relative to this script (~/.claude/hooks/), so a moved ~/.claude keeps working.
LIB="$(dirname "${BASH_SOURCE[0]}")/../smart-compact-common.sh"
# shellcheck source=../smart-compact-common.sh
if [ -r "$LIB" ] && . "$LIB"; then
  :
else
  echo "smart-compact: smart-compact-common.sh not found" >&2
  exit 0
fi

# ---- state file, locks and phase timeouts ----
# __skip_clear: drops the window's skip (/smart-compact-skip) from the IC_* variables; the caller holds
# the lock and writes. SessionStart and an expired window call it, and so does resume (#97).
__skip_clear() {
  IC_skip=0 IC_skip_key='' IC_skip_win='' IC_skip_resets=0
}

# ---- ledger counting, history and per-task consumption ----
# __history_latest <hist> <ledger>: the newest history line for that
# ledger (field 2), or empty.
__history_latest() {
  [ -r "${1:-}" ] || return 0
  IC_LEDGER="${2:-}" awk -F'\t' '$2 == ENVIRON["IC_LEDGER"] { l = $0 } END { if (l != "") print l }' "$1"
}

# __history_record <hist> <ledger> <done> <current_line> <dirty> [<switched>]:
# appends one line
#   ts ledger done key p5 r5 p7 r7 dirty c5 c7 b5done b5pct b5r b7done b7pct b7r
# and keeps only the newest SMART_COMPACT_HISTORY_PER_ACCOUNT lines of that
# key. <current_line> is the helper's `current` line. A <dirty> above 0 (the
# user spoke or a compact ran) or a <switched> of 1 (the session's previous
# entry was for another ledger) rebases both windows; only <dirty> is stored.
# Prints `skipped` (nothing written) when it is not a usage reading with a
# known key, else `counted` when a window got a per-task consumption, else
# `baseline`.
# c5/c7 are '-' when the entry yields no number. b* is the window's baseline
# snapshot this entry carries: the entry itself after a rebase, the previous
# entry's snapshot when the delta is 0.
__history_record() {
  local __hist="$1" __ledger="$2" __done="$3" __cur="$4" __dirty="${5:-0}" __switched="${6:-0}"
  local __tag __key __p5 __r5 __p7 __r7 __thr5 __thr7 __buf __tol __rest
  local __prev __out __status __line __tmp='' __tmp2=''
  read -r __tag __key __p5 __r5 __p7 __r7 __thr5 __thr7 __buf __tol __rest <<< "$__cur"
  if [ "$__tag" != usage ] || [ -z "$__key" ] || [ "$__key" = - ] || [ -z "$__tol" ]; then
    printf skipped
    return 0
  fi
  __lock "$(dirname "$__hist")/smart-compact-history.lock" || return 1
  __prev="$(__history_latest "$__hist" "$__ledger")"
  __out="$(IC_PREV="$__prev" IC_LEDGER="$__ledger" awk -v ts="$(date +%s)" -v done="$__done" -v key="$__key" \
    -v p5="$__p5" -v r5="$__r5" -v p7="$__p7" -v r7="$__r7" -v dirty="$__dirty" -v switched="$__switched" -v tol="$__tol" '
    # Sets OC (consumption or "-") and returns 1 when the window is rebased
    # onto this entry, 0 when the previous baseline is carried.
    function calc(pct, r, bd, bp, br,    d) {
      OC = "-"
      if (all || r - br > tol || br - r > tol) return 1
      d = pct - bp
      if (d < -1e-9 || done - bd <= 0) return 1
      if (d <= 1e-9) return 0
      OC = sprintf("%.4f", d / (done - bd))
      sub(/0+$/, "", OC); sub(/\.$/, "", OC)
      return 1
    }
    BEGIN {
      OFS = "\t"
      n = split(ENVIRON["IC_PREV"], P, "\t")
      all = (n == 0 || done <= P[3] + 0 || key != P[4] || dirty + 0 > 0 || switched + 0 > 0)
      rb5 = calc(p5, r5, P[12] + 0, P[13] + 0, P[14] + 0); c5 = OC
      rb7 = calc(p7, r7, P[15] + 0, P[16] + 0, P[17] + 0); c7 = OC
      print ((c5 != "-" || c7 != "-") ? "counted" : "baseline")
      print ts, ENVIRON["IC_LEDGER"], done, key, p5, r5, p7, r7, dirty + 0, c5, c7, \
        rb5 ? done : P[12], rb5 ? p5 : P[13], rb5 ? r5 : P[14], \
        rb7 ? done : P[15], rb7 ? p7 : P[16], rb7 ? r7 : P[17]
    }')"
  __status="${__out%%$'\n'*}"
  __line="${__out#*$'\n'}"
  __tmp="$(mktemp "$__hist.XXXXXX" 2>/dev/null)" && __tmp2="$(mktemp "$__hist.XXXXXX" 2>/dev/null)" || {
    rm -f "$__tmp" 2>/dev/null; __unlock; return 1
  }
  { [ -r "$__hist" ] && cat "$__hist"; printf '%s\n' "$__line"; } > "$__tmp" 2>/dev/null
  # Drop this key's lines beyond the newest <keep> (the file is in append order).
  if awk -F'\t' -v k="$__key" -v keep="$SMART_COMPACT_HISTORY_PER_ACCOUNT" \
       'NR == FNR { if ($4 == k) total++; next } $4 == k && ++seen <= total - keep { next } { print }' \
       "$__tmp" "$__tmp" > "$__tmp2" 2>/dev/null && mv -f "$__tmp2" "$__hist" 2>/dev/null; then
    rm -f "$__tmp"
  else
    rm -f "$__tmp" "$__tmp2" 2>/dev/null
    __unlock
    return 1
  fi
  __unlock
  printf '%s' "$__status"
}

# ---- backend detection, input-box check and key sending ----
# __typeback_save <text> [<token>] [<dir>]: leaves <text> in <dir>/smart-compact-typeback (<dir>
# defaults to the running hook's SDIR) for the user, readable by them only (0600: it is what they
# typed). With <token>, only while that is still the newest type-back
# (smart-compact-typeback.token), so a typer that a later command replaced does not overwrite what
# that one left. The planned flow's blocked command (#95); a draft cleared before /compact has its
# own files (__draft_save), so neither replaces the other.
__typeback_save() {
  local d="${3:-${SDIR:-}}"
  [ -n "$d" ] || return 0
  (
    umask 077
    if [ -n "${2:-}" ]; then
      [ "$(cat "$d/smart-compact-typeback.token" 2>/dev/null)" = "$2" ] || exit 0
    fi
    mkdir -p "$d" 2>/dev/null || exit 0
    f="$(mktemp "$d/smart-compact-typeback.XXXXXX" 2>/dev/null)" || exit 0
    printf '%s' "$1" > "$f" && mv -f "$f" "$d/smart-compact-typeback" || rm -f "$f"
  ) 2>/dev/null
}

# __py: the name of a Python interpreter, or nothing.
__py() {
  if command -v python3 >/dev/null 2>&1; then printf python3
  elif command -v python >/dev/null 2>&1; then printf python
  fi
}

# __field <key>: a top-level field of the hook input as text. A nested value
# (tool_input) comes back as compact JSON.
__field() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$INPUT" | jq -r --arg k "$1" '(.[$k] // empty) | if type == "string" then . else tojson end' 2>/dev/null
  else
    local py
    py="$(__py)"
    [ -z "$py" ] && { printf ''; return; }
    IC_INPUT="$INPUT" IC_KEY="$1" "$py" - <<'PYEOF' 2>/dev/null
import json, os
d = json.loads(os.environ.get('IC_INPUT', '{}') or '{}')
v = d.get(os.environ.get('IC_KEY', ''), '')
print(v if isinstance(v, str) else json.dumps(v, separators=(',', ':'), ensure_ascii=False), end='')
PYEOF
  fi
}

# __hist_path: the history file of the project the stored ledger (else the
# cwd) belongs to; /dev/null when the project directory is unknown. Reads the
# state the caller just read into IC_*.
__hist_path() {
  local pdir
  if [ -n "$IC_ledger" ]; then
    pdir="$(__project_dir "$(dirname "$IC_ledger")" "$TPATH")"
  else
    pdir="$(__project_dir "$CWD" "$TPATH")"
  fi
  if [ -n "$pdir" ]; then printf '%s/smart-compact-history' "$pdir"; else printf /dev/null; fi
}

# Signal deferral (PostCompact only installs the trap, see __on_signal): every
# lock...unlock of the state lock goes through __cs_lock/__cs_unlock, and a
# signal that arrives in between only sets __IC_SIGNALED; __cs_unlock replays
# it. The handler itself takes the lock, which would never return while this
# process already holds it (locks never nest).
__IC_IN_CS=0 __IC_SIGNALED=0 __SLEEP_PID=
__cs_lock() {
  __IC_IN_CS=1
  if ! __lock "$LOCK"; then __cs_leave; return 1; fi
  # Test seam: holds the lock a moment so a signal lands inside it.
  [ -n "${IC_TEST_CS_SLEEP:-}" ] && sleep "$IC_TEST_CS_SLEEP"
  return 0
}
__cs_unlock() { __unlock; __cs_leave; }
__cs_leave() {
  __IC_IN_CS=0
  [ "$__IC_SIGNALED" = 1 ] && __on_signal
  return 0
}

# __ic_takeover <expected> [inputbox_fail]: the user (or something else) took
# the session over while the flow was running, or a step failed. Sets phase
# standby with suppress=1 for the window the budget is currently counted on,
# so the flow does not re-arm until that window resets. <expected> is a phase
# name or `nonstandby`; the takeover happens only when the phase still is that
# (checked again under the lock) and returns 1 changing nothing otherwise. Any
# second argument also sets inputbox_fail=1 in the same write.
# The helper and the budget run BEFORE the lock (the lock never spans them);
# when the helper fails or the budget is unknown, armed_* is used instead.
# __takeover_window: the window a takeover suppresses, from the helper's current and the budget, in
# TW_key, TW_win (5h or 7d; empty when unknown: the caller uses armed_* then) and TW_resets. Asks the
# helper, so it runs before the lock.
__takeover_window() {
  local cur='' acc='' budget bwin key r5 r7
  TW_key='' TW_win='' TW_resets=0
  if [ -x "$__HWAP_HELPER" ]; then
    cur="$("$__HWAP_HELPER" current 2>/dev/null)"
    acc="$("$__HWAP_HELPER" accounts 2>/dev/null)"
  fi
  case "$cur" in error:*|'') return 0 ;; esac
  __state_read "$SDIR"
  budget="$(__budget_tasks "$(__hist_path)" "$cur" "$acc")"
  bwin="${budget#* }"
  # `current` is: tag key p5 r5 p7 r7 ...
  read -r _ key _ r5 _ r7 _ <<< "$cur"
  case "$bwin" in
    5h) TW_key="$key" TW_win=5h TW_resets="$r5" ;;
    7d) TW_key="$key" TW_win=7d TW_resets="$r7" ;;
  esac
  return 0
}

__ic_takeover() {
  local expected="$1" fail="${2:-}" bwin s_key s_win s_resets
  __takeover_window
  bwin="$TW_win" s_key="$TW_key" s_win="$TW_win" s_resets="$TW_resets"
  __cs_lock || return 1
  __state_read "$SDIR"
  # The forced flow may have taken the phase meanwhile (an armed phase it
  # upgraded to queued): not ours to take over.
  __planned_owns || { __cs_unlock; return 1; }
  if [ "$expected" = nonstandby ]; then
    [ "$IC_phase" != standby ] || { __cs_unlock; return 1; }
  else
    [ "$IC_phase" = "$expected" ] || { __cs_unlock; return 1; }
  fi
  if [ -z "$bwin" ]; then
    s_key="$IC_armed_key" s_win="$IC_armed_win" s_resets="$IC_armed_resets"
  fi
  __phase_set standby
  IC_suppress=1 IC_suppress_key="$s_key" IC_suppress_win="$s_win" IC_suppress_resets="${s_resets:-0}"
  [ -n "$fail" ] && IC_inputbox_fail=1
  __state_write "$SDIR"
  __cs_unlock
  return 0
}

# __ic_pause <expected>: the flow stops before its compact (phase paused) and waits for the user:
# only while the phase is still <expected> and this flow's (checked under the lock), else 1 and
# nothing changes. No suppress: the user still wants the compact, only not now.
__ic_pause() {
  __cs_lock || return 1
  __state_read "$SDIR"
  if [ "$IC_phase" != "$1" ] || ! __planned_owns; then __cs_unlock; return 1; fi
  __phase_set paused
  __state_write "$SDIR"
  __cs_unlock
  return 0
}

# Every event first lets an overdue phase go back to standby (with suppress),
# so the handlers below never see an expired one.
__ttl_step() {
  __lock "$LOCK" || exit 0
  __state_read "$SDIR"
  if __phase_ttl_check "$(date +%s)"; then __state_write "$SDIR"; fi
  __unlock
}

# __session_notice [<mux>]: SessionStart's systemMessage, one line for the user on the
# mode this session runs in: tmux or screen (the hook can type /compact into
# it), or disabled. Nothing for a headless claude, which has no one to read it.
# <mux> is __mux_backend's output when the caller already has it.
__session_notice() {
  local pid mode mux
  pid="$(__proc_claude_pid)"
  if [ -n "$pid" ] && __proc_headless "$pid"; then return 0; fi
  if [ "$#" -gt 0 ]; then mux="$1"; else mux="$(__mux_backend)"; fi
  case "$mux" in
    tmux*) mode='tmux mode' ;;
    screen*) mode='screen mode' ;;
    *)
      # The claude launcher leaves a VS Code terminal unwrapped on purpose
      if [ "${TERM_PROGRAM:-}" = vscode ]; then mode='disabled (VS Code terminal)'
      else mode='disabled (not in tmux or screen)'; fi ;;
  esac
  printf '{"systemMessage":"smart-compact: %s"}\n' "$mode"
}

# Every SessionStart, whatever its source (a compact included), records where
# this session's keys can be sent (state field mux), so that another session,
# which finds it by this one's sessionId, knows whether this one can be reached
# and how. The value is not written again when it has not changed. A new
# session (startup, resume, clear; not the one /compact restarts) also has
# nothing of an old flow apply: dirty stays, it counts activity that already
# happened.
__on_session_start() {
  local new=0 changed=0 mux
  case "$(__field source)" in startup|resume|clear) new=1 ;; esac
  mux="$(__mux_backend)"
  [ "$new" = 0 ] || __session_notice "$mux"
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if [ "$IC_mux" != "$mux" ]; then IC_mux="$mux"; changed=1; fi
  if [ "$new" = 1 ] && { [ "$IC_phase" != standby ] || [ "$IC_skip" != 0 ] || [ -n "$IC_skip_key" ] || [ "$IC_suppress" != 0 ] || [ -n "$IC_ledger" ] \
     || [ -n "$IC_pending_inject" ] || [ "$IC_ledger_done" != 0 ] || [ "$IC_pause" != 0 ] || [ -n "$IC_pause_obs" ]; }; then
    __phase_set standby
    IC_pause=0 IC_pause_obs=''
    __skip_clear
    IC_suppress=0 IC_suppress_key='' IC_suppress_win='' IC_suppress_resets=0 IC_ledger='' IC_ledger_done=0
    changed=1
  fi
  [ "$changed" = 0 ] || __state_write "$SDIR"
  __unlock
}

# __json_block <reason>: UserPromptSubmit's block on stdout. Claude Code shows the reason to the
# user only: the model does not see the prompt or the reason, and no turn runs.
__json_block() {
  local t="${1//\\/\\\\}"
  t="${t//\"/\\\"}"
  printf '{"decision":"block","reason":"%s"}\n' "$t"
}

# __type_back <text>: puts <text> back into the input box (no CR): Claude Code clears a blocked
# slash command from the box and does not put it back. Runs in the background, detached from the
# hook's output, once the hook has ended (this flow, then the entry smart-compact.sh, which may still
# be running the forced flow) and only on an empty box or a placeholder. It gives up on a hook still
# running after SMART_COMPACT_TYPE_BACK_WAIT_SEC (a long one, or a pid reused), on a draft (the user
# is typing again), on a box unreadable for SMART_COMPACT_TYPE_BACK_TRIES looks 0.2 s apart, and when
# a later command's type-back replaced it. Text not typed back, a missing multiplexer included, is
# left in <session dir>/smart-compact-typeback (__typeback_save). One line is typed, more lines are
# pasted (__mux_put, #99), and a paste the hook got inside `<pasted_content>` wrappers goes back as
# its text (__pasted_split).
SMART_COMPACT_TYPE_BACK_TRIES="${SMART_COMPACT_TYPE_BACK_TRIES:-50}"
SMART_COMPACT_TYPE_BACK_WAIT_SEC="${SMART_COMPACT_TYPE_BACK_WAIT_SEC:-30}"

# (__typeback_save is in common-helpers.sh: the forced flow and __round_nudge keep text there too)


__type_back() {
  local text backend flow=$$ entry="$__ENTRY_PID" token
  __pasted_split "$1"
  text="$PASTED_TEXT"
  local -a bw
  # This command's type-back replaces any earlier one: a new token, and no stale recovery file.
  token="$$.$RANDOM.$(date +%s%N)"
  ( umask 077; mkdir -p "$SDIR" && printf '%s' "$token" > "$SDIR/smart-compact-typeback.token" ) 2>/dev/null
  rm -f "$SDIR/smart-compact-typeback" 2>/dev/null
  backend="$(__mux_backend)"
  if [ -z "$backend" ]; then
    echo "smart-compact: no tmux/screen, so the text after the command was not put back into the input box (kept in smart-compact-typeback)" >&2
    __typeback_save "$text"
    return 0
  fi
  read -r -a bw <<< "$backend"
  (
    trap - EXIT TERM HUP
    __RC_FILE=''
    keep() { __typeback_save "$text" "$token"; builtin exit 0; }
    current() { [ "$(cat "$SDIR/smart-compact-typeback.token" 2>/dev/null)" = "$token" ]; }
    # The hook has to be over first: Claude Code may not take keys into the box while it runs.
    hook_over=0
    for ((i = 0; i < SMART_COMPACT_TYPE_BACK_WAIT_SEC * 20; i++)); do
      kill -0 "$flow" 2>/dev/null || { [ -n "$entry" ] && kill -0 "$entry" 2>/dev/null; } || { hook_over=1; break; }
      sleep 0.05
    done
    [ "$hook_over" = 1 ] || keep
    for ((i = 0; i < SMART_COMPACT_TYPE_BACK_TRIES; i++)); do
      current || builtin exit 0   # a later command took over
      case "$(__mux_inputbox_state "${bw[@]}")" in
        empty|placeholder) __mux_put "${bw[@]}" "$text" || keep; builtin exit 0 ;;
        draft) keep ;;
      esac
      sleep 0.2
    done
    keep
  ) </dev/null >/dev/null 2>&1 &
  disown 2>/dev/null || true
}

# /smart-compact-pause (__sc_command): sets the pause flag in any phase and blocks the prompt with a
# one-line answer. stopped pauses at once; armed pauses when the agent stops (__on_stop); standby
# keeps the flag for the next planned switch; both record the account and resets of now (pause_obs,
# so a changed account or window drops it); a later phase of this flow (to-compact, compacting, waiting,
# continuing) and a phase of the forced flow only keep the flag: this compact goes on. dirty is not
# counted: a blocked prompt is no turn and uses nothing. Text typed after the command goes back
# into the input box (__type_back).
__on_pause_cmd() {
  local prompt="$1" obs reply
  __cheap_obs nohelper
  obs="$OBS"
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  IC_pause=1
  reply="$SMART_COMPACT_PAUSE_REPLY_LATER"
  if [ "$IC_phase" = standby ]; then
    IC_pause_obs="$obs" reply="$SMART_COMPACT_PAUSE_REPLY_STANDBY"
  elif __planned_owns; then
    case "$IC_phase" in
      # armed: the pause is for this flow, so it is tied to this account and these windows too
      # (else the arming observation): a forced takeover that switches, or a reset that cancels
      # armed, leaves a flag the next completion drops
      armed) IC_pause_obs="${obs:-$IC_cheap_obs}" reply="$SMART_COMPACT_PAUSE_REPLY_ARMED" ;;
      stopped) __phase_set paused; reply="$SMART_COMPACT_PAUSE_REPLY_PAUSED" ;;
      paused) reply="$SMART_COMPACT_PAUSE_REPLY_PAUSED" ;;
    esac
  fi
  __state_write "$SDIR"
  __unlock
  __json_block "$reply"
  __cmd_rest_back "$prompt" /smart-compact-pause
  return 0
}

# __cmd_rest <prompt> <command>: prints the text after the command word, without the blanks and
# newlines around it (nothing when there is none).
__cmd_rest() {
  local rest
  rest="${1#"${1%%[![:space:]]*}"}"
  rest="${rest#"$2"}"
  rest="${rest#"${rest%%[![:space:]]*}"}"
  rest="${rest%"${rest##*[!$'\n']}"}"
  printf '%s' "$rest"
}

# __cmd_rest_back <prompt> <command>: the text after the command word (__cmd_rest) goes back into the
# input box (__type_back); nothing when there is none.
__cmd_rest_back() {
  local rest
  rest="$(__cmd_rest "$1" "$2")"
  [ -n "$rest" ] || return 0
  __type_back "$rest"
  return 0
}

# __release_waiting <pid> <start>: under the state lock, the planned flow's PostCompact that waits (its
# pc_pid, started at pc_start) is let go the way `smart-compact unhold` does it: SIGTERM, only to a
# live smart-compact-planned process with that start time (a pid given to another program since is
# left alone; start 0 is not checked). The phase is taken over in the same lock (standby, suppress
# from armed_* like __on_signal), so the PostCompact, which cannot take the lock meanwhile, never
# reads `waiting` again: its handler finds standby and only exits, and a PostCompact that was about to
# write `continuing` finds standby instead and sends nothing. The signal comes first, so the hook ends
# before its gate's next look could see standby and leave the round: the session stays `compacted`
# on the board (#101). A `cswap switch` that is running finishes first (__HOLD_SIGNALS). 1 when there
# was nothing to signal (nothing changed).
__release_waiting() {
  local cmd
  [ "${1:-0}" -gt 0 ] 2>/dev/null && [ "$1" != $$ ] || return 1
  cmd="$({ tr '\0' ' ' < "/proc/$1/cmdline"; } 2>/dev/null)"
  case "$cmd" in *smart-compact-planned*) ;; *) return 1 ;; esac
  [ "${2:-0}" = 0 ] || [ "$(__proc_start "$1")" = "$2" ] || return 1
  kill -TERM "$1" 2>/dev/null || return 1
  __phase_set standby
  IC_suppress=1 IC_suppress_key="$IC_armed_key" IC_suppress_win="$IC_armed_win" IC_suppress_resets="$IC_armed_resets"
  return 0
}

# /smart-compact-skip (__sc_command): the planned switch is off for the rest of this window (#98). It
# records the window like suppress (the account and the window the budget counts on, from the helper's
# current; armed_* when that names none while the flow runs; else the 5h window of the account of now,
# __obs_now, so that the skip still ends) and blocks the prompt with a one-line answer. By phase: armed
# goes back to standby and queues the cancel text for the main agent's next tool call; stopped and
# paused go back to standby; a later phase of this flow (to-compact, compacting, waiting, continuing) is
# taken over like the user talking there (story 4: standby with suppress, and a waiting PostCompact
# then leaves the round, __ic_wait_abort); a phase of the forced flow goes on (the forced switch is not
# skipped). Within the window the flow does not arm (__on_post_tool_use) and the rounds leave this
# session out (__session_skips). dirty is not counted: a blocked prompt is no turn. Text typed after the
# command goes back into the input box (__cmd_rest_back).
__on_skip_cmd() {
  local prompt="$1" cur='' acc='' budget bwin='' key r5 r7 s_key='' s_win='' s_resets=0 obs reply
  if [ -x "$__HWAP_HELPER" ]; then
    cur="$("$__HWAP_HELPER" current 2>/dev/null)"
    acc="$("$__HWAP_HELPER" accounts 2>/dev/null)"
  fi
  case "$cur" in error:*) cur='' ;; esac
  __state_read "$SDIR"
  if [ -n "$cur" ]; then
    budget="$(__budget_tasks "$(__hist_path)" "$cur" "$acc")"
    bwin="${budget#* }"
    read -r _ key _ r5 _ r7 _ <<< "$cur"
    case "$bwin" in
      5h) s_key="$key" s_win=5h s_resets="$r5" ;;
      7d) s_key="$key" s_win=7d s_resets="$r7" ;;
      *) bwin='' ;;
    esac
  fi
  obs="$(__obs_now)"
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if [ -z "$bwin" ]; then
    if [ "$IC_phase" != standby ] && __planned_owns && [ -n "$IC_armed_key" ]; then
      s_key="$IC_armed_key" s_win="$IC_armed_win" s_resets="$IC_armed_resets"
    elif [ -n "$obs" ]; then
      read -r s_key s_resets _ <<< "$obs"
      s_win=5h
    fi
  fi
  case "$s_resets" in ''|*[!0-9]*) s_resets=0 ;; esac
  IC_skip=1 IC_skip_key="$s_key" IC_skip_win="$s_win" IC_skip_resets="$s_resets"
  reply="$SMART_COMPACT_SKIP_REPLY"
  if __planned_owns; then
    case "$IC_phase" in
      armed)
        __phase_set standby
        IC_pending_inject=cancel reply="$SMART_COMPACT_SKIP_REPLY_ARMED" ;;
      stopped|paused)
        __phase_set standby
        reply="$SMART_COMPACT_SKIP_REPLY_STOPPED" ;;
      to-compact|compacting|waiting|continuing)
        # (the takeover's suppress: the same window, else armed_*, as __ic_takeover)
        if [ -z "$bwin" ]; then s_key="$IC_armed_key" s_win="$IC_armed_win" s_resets="$IC_armed_resets"; fi
        __phase_set standby
        IC_suppress=1 IC_suppress_key="$s_key" IC_suppress_win="$s_win" IC_suppress_resets="${s_resets:-0}"
        # (the compact may already run or be done: only the switch, the 繼續 and the round are off)
        reply="$SMART_COMPACT_SKIP_REPLY_TAKEOVER" ;;
    esac
  fi
  __state_write "$SDIR"
  __unlock
  __json_block "$reply"
  __cmd_rest_back "$prompt" /smart-compact-skip
  return 0
}

# __resume_preread: __on_resume_cmd's reading before the lock (into its locals): the phase as seen
# (seen), and for a standby the helper, the budget and whether a completion now would arm (ready).
__resume_preread() {
  ready=0 pobs='' acc='' budget='' n='' bwin='' key='' r5='' r7='' backend='' hist=''
  __cheap_obs nohelper
  pobs="$OBS"   # (__obs_now alone, before the helper and the budget: what the lock compares against)
  __state_read "$SDIR"
  seen="$IC_phase"
  __planned_owns || seen=forced
  if [ "$seen" = paused ] && ! __obs_same "$OBS" "$IC_cheap_obs"; then seen=standby; fi
  if [ "$seen" = standby ]; then
    backend="$(__mux_backend)"
    __get_cur
    case "$CUR" in error:*|'') ;; *)
      [ -x "$__HWAP_HELPER" ] && acc="$("$__HWAP_HELPER" accounts 2>/dev/null)"
      hist="$(__hist_path)"
      budget="$(__budget_tasks "$hist" "$CUR" "$acc")"
      n="${budget%% *}" bwin="${budget#* }"
      read -r _ key _ r5 _ r7 _ <<< "$CUR" ;;
    esac
    case "$n" in ''|*[!0-9]*) n='' ;; esac
    if [ -n "$n" ] && [ "$n" -le "$SMART_COMPACT_ARM_TASKS" ] && [ -n "$backend" ] && __context_ready "$TPATH"; then
      ready=1
      [ -n "$OBS" ] || __cheap_obs
    fi
  fi
  return 0
}

# /smart-compact-resume (__sc_command): clears pause, skip and suppress in any phase, then recomputes
# from the phase, and blocks the prompt with a one-line answer:
#   paused  -> stopped, unless the account or a window changed since the flow armed (__obs_same):
#              that paused is over, and the resume goes on as from standby
#   armed   -> stays armed (a pause given there is cancelled: the agent stops, the flow compacts)
#   standby -> stopped when a completion now would arm (budget <= SMART_COMPACT_ARM_TASKS, a
#              multiplexer, a context that reached SMART_COMPACT_MIN_CONTEXT), armed on this account
#              and window like an arming; else it stays standby
#   stopped -> stopped, its timer started again (__stopped_ttl from now)
#   any other phase, and a phase of the forced flow: only the flags
# A standby that would stop stays standby when the account or a window changed between the budget's
# reading and the lock. stopped is then left to idle_prompt as after a turn: Claude Code sends one
# after a blocked command too (spike on 2.1.346, #97; e2e idle-after-block), restarting its timer there, so nothing is typed
# here. The helper, the budget and the transcript
# are read before the lock, only when the phase may stop. dirty is not counted (no turn runs). Text
# typed after the command goes back into the input box (__type_back), and then no idle_prompt comes
# (typing keeps it away, and a box with a draft pauses a stopped): where the resume would end in
# stopped or armed (decided under the lock, as below) it does nothing then, the state is left as it
# was and the answer is SMART_COMPACT_RESUME_REPLY_TEXT (#107). Elsewhere text changes nothing.
# The budget is read only for a phase seen as standby before the lock: when another hook made it
# standby meanwhile, a resume with text lets the lock go and reads again (once); still not matching
# then, it does nothing rather than clear the flags on a standby that may stop. Without text the
# stale reading stands, as before: that standby stays standby.
__on_resume_cmd() {
  local prompt="$1" reply seen ready pobs nobs acc budget n bwin key r5 r7 backend hist
  local text=0 goes tries=0 stale=0
  [ -z "$(__cmd_rest "$prompt" /smart-compact-resume)" ] || text=1
  while :; do
    __resume_preread
    __lock "$LOCK" || return 0
    __state_read "$SDIR"
    # (the phase as the resume takes it under the lock: paused whose account or window changed is standby)
    goes=other
    if __planned_owns; then
      goes="$IC_phase"
      if [ "$goes" = paused ] && ! __obs_same "$OBS" "$IC_cheap_obs"; then goes=standby; fi
    fi
    # (only with text: without it the resume stays as before, a stale budget leaves standby as it is)
    [ "$text" = 1 ] && [ "$goes" = standby ] && [ "$seen" != standby ] || break
    if [ "$tries" -ge 1 ]; then stale=1; break; fi
    tries=$(( tries + 1 ))
    __unlock
  done
  # The account and windows the budget was read for (OBS, before the lock) must still be the ones of
  # now: another session may have switched the account, or a window reset, meanwhile, and then the
  # budget no longer counts. __obs_now only reads files, so it may run under the lock; it is compared
  # with its own reading at the start, before the helper and the budget (pobs). Unlike __obs_same's other callers this fails closed:
  # a reading that is gone under the lock (an account with no usage hint yet) when there was one
  # before is a change too. With no reading before the lock (no config or hint at all) there is
  # nothing to compare.
  if [ "$ready" = 1 ] && [ -n "$pobs" ]; then
    nobs="$(__obs_now)"
    if [ -z "$nobs" ] || ! __obs_same "$pobs" "$nobs"; then ready=0; fi
  fi
  # where this resume leads: paused goes on as stopped (its account and windows unchanged), a standby
  # stops when ready; a standby whose budget was not read in time counts as stopping for text
  if [ "$goes" = paused ]; then goes=stopped; fi
  if [ "$goes" = standby ] && { [ "$ready" = 1 ] || [ "$stale" = 1 ]; }; then goes=stopped; fi
  if [ "$text" = 1 ]; then
    case "$goes" in stopped|armed)
      __unlock
      __json_block "$SMART_COMPACT_RESUME_REPLY_TEXT"
      __cmd_rest_back "$prompt" /smart-compact-resume
      return 0 ;;
    esac
  fi
  IC_pause=0 IC_pause_obs=''
  __skip_clear
  IC_suppress=0 IC_suppress_key='' IC_suppress_win='' IC_suppress_resets=0
  reply="$SMART_COMPACT_RESUME_REPLY_LATER"
  if __planned_owns && [ "$IC_phase" = paused ]; then
    if __obs_same "$OBS" "$IC_cheap_obs"; then __phase_set stopped; else __phase_set standby; fi
  fi
  if __planned_owns; then
    case "$IC_phase" in
      # (stopped's timer starts again: Claude Code's idle_prompt timer restarts at the blocked command,
      # so the timeout from the first entry into stopped, __stopped_ttl, could run out before that idle_prompt comes)
      stopped) __phase_set stopped; reply="$SMART_COMPACT_RESUME_REPLY_STOPPED" ;;
      armed) reply="$SMART_COMPACT_RESUME_REPLY_ARMED" ;;
      standby)
        reply="$SMART_COMPACT_RESUME_REPLY_STANDBY"
        if [ "$ready" = 1 ]; then
          __phase_set stopped
          IC_armed_key="$key" IC_armed_win="$bwin"
          if [ "$bwin" = 7d ]; then IC_armed_resets="$r7"; else IC_armed_resets="$r5"; fi
          IC_cheap_obs="$OBS"
          reply="$SMART_COMPACT_RESUME_REPLY_STOPPED"
        fi ;;
    esac
  fi
  __state_write "$SDIR"
  __unlock
  __json_block "$reply"
  __cmd_rest_back "$prompt" /smart-compact-resume
  return 0
}

__on_prompt() {
  local prompt kind=other seen released=0 cont=0 w_at w_key w_win w_res
  prompt="$(__field prompt)"
  # A background agent's hand-back or a background shell's completion notice
  # is not the user speaking.
  __is_handback "$prompt" && return 0
  case "$(__sc_command "$prompt")" in
    pause) __on_pause_cmd "$prompt"; return 0 ;;
    skip) __on_skip_cmd "$prompt"; return 0 ;;
    resume) __on_resume_cmd "$prompt"; return 0 ;;
  esac
  # paused ends when the account or a window changed since the flow armed (__obs_same): looked
  # at here, before the lock, only while paused
  __state_read "$SDIR"
  [ "$IC_phase" != paused ] || __cheap_obs nohelper
  if [ "$prompt" = "$SMART_COMPACT_CONTINUE_TEXT" ]; then
    kind=continue
  fi
  # The forced switch flow sends the same 繼續 (and resubmits a prompt it blocked) after its own
  # compact, by which time the phase is standby again: there both count as an
  # ordinary prompt, which only bumps dirty. The forced flow relies on that, so a
  # change that makes a standby prompt do more must check the forced flow too.
  # While the forced flow owns the phase, dirty and the commands still count,
  # and the phase, kind and the forced flow's fields are written back as read.
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  IC_dirty=$(( IC_dirty + 1 ))
  case "$kind" in
    continue)
      # Our own keyed 繼續 ends the flow. The same word typed in any other
      # phase is an ordinary prompt.
      if [ "$IC_phase" = continuing ] && __planned_owns; then
        __phase_set standby
        IC_suppress=0 IC_suppress_key='' IC_suppress_win='' IC_suppress_resets=0
      else
        kind=other
      fi ;;
  esac
  # The user talking after the agent stopped: the flow waits before its compact (paused) instead
  # of giving the window up, so the compact can still come once the user is done.
  if [ "$kind" = other ] && [ "$IC_phase" = stopped ] && __planned_owns; then __phase_set paused; fi
  if [ "$kind" = other ] && [ "$IC_phase" = paused ] && __planned_owns && ! __obs_same "$OBS" "$IC_cheap_obs"; then
    __phase_set standby
  fi
  if __planned_owns; then seen="$IC_phase"; else seen=standby; fi
  if [ "$kind" = other ] && [ "$seen" = waiting ] && __release_waiting "$IC_pc_pid" "$IC_pc_start"; then released=1; fi
  # continuing is taken over in this same lock too, before any helper is asked (#101): the PostCompact
  # that wrote it sends 繼續 only while it still reads its own continuing under the lock, so every moment
  # between this prompt and that write is a window for 繼續 to go out on top of it. The suppress window is
  # armed_* for now; the one the budget names (__takeover_window, which asks the helper) replaces it
  # after the lock, below.
  if [ "$kind" = other ] && [ "$seen" = continuing ]; then
    __phase_set standby
    IC_suppress=1 IC_suppress_key="$IC_armed_key" IC_suppress_win="$IC_armed_win" IC_suppress_resets="$IC_armed_resets"
    released=1 cont=1
    w_at="$IC_phase_at" w_key="$IC_suppress_key" w_win="$IC_suppress_win" w_res="$IC_suppress_resets"
  fi
  __state_write "$SDIR"
  __unlock
  # The second half of the continuing takeover: the budget's window, written only over the standby this
  # takeover wrote (the same phase_at and suppress fields, nothing else changed them since). A helper
  # error or an unknown budget keeps armed_*, as __ic_takeover does.
  if [ "$cont" = 1 ]; then
    __takeover_window
    if [ -n "$TW_win" ] && __lock "$LOCK"; then
      __state_read "$SDIR"
      if [ "$IC_phase" = standby ] && [ "$IC_phase_at" = "$w_at" ] && [ "$IC_suppress" = 1 ] \
          && [ "$IC_suppress_key" = "$w_key" ] && [ "$IC_suppress_win" = "$w_win" ] && [ "$IC_suppress_resets" = "$w_res" ]; then
        IC_suppress_key="$TW_key" IC_suppress_win="$TW_win" IC_suppress_resets="${TW_resets:-0}"
        __state_write "$SDIR"
      fi
      __unlock
    fi
  fi
  # Any other prompt while the flow runs takes it over, except while armed (the
  # user talking then does not cancel the flow) and paused (stopped became paused
  # above; the flow waits there for the user anyway). Every later phase
  # (to-compact, compacting, waiting, continuing) still gives up. pending_inject
  # stays: it is a text a subagent call queued, delivered on the main agent's
  # next PostToolUse. The pause text, which a prompt may have made the agent
  # forget, is sent again on each completed task by the completion branch.
  # waiting was given up above already, together with its PostCompact (__release_waiting): this prompt
  # comes during PostCompact only in a turn that auto-compacted (Claude Code fires UserPromptSubmit at
  # Enter then; after a /compact it waits for the hook to end), and the session has compacted, so it
  # stays `compacted` on the round's board instead of leaving the round, and the hook ends at once
  # instead of at its next look (#101). With no live PostCompact to signal, the takeover is the plain one.
  if [ "$kind" = other ] && [ "$released" = 0 ] && [ "$seen" != standby ] && [ "$seen" != armed ] && [ "$seen" != paused ]; then
    __ic_takeover nonstandby || true
  fi
}

__on_precompact() {
  local seen moved=0
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  IC_dirty=$(( IC_dirty + 1 ))
  if [ "$IC_phase" = to-compact ] && __planned_owns && [ "$(__field trigger)" = manual ]; then
    # Our own /compact reached the CLI.
    __phase_set compacting
    moved=1
  elif [ "$IC_phase" = paused ] && __planned_owns; then
    # The user's own /compact (or Claude Code's auto-compact) while the flow waited for them: it is
    # the flow's compact, but the user goes on afterwards, so no 繼續 (user_compact).
    __phase_set compacting
    IC_user_compact=1
    moved=1
  fi
  if __planned_owns; then seen="$IC_phase"; else seen=standby; fi
  __state_write "$SDIR"
  __unlock
  # Any other compaction while the flow is active is not ours. The forced switch
  # flow's compact (hooks/smart-compact-forced.sh) lands here as a phase that
  # flow owns, read as standby, so only the forced flow's PostCompact switches
  # and resumes.
  if [ "$moved" = 0 ] && [ "$seen" != standby ]; then
    __ic_takeover nonstandby || true
  fi
}

# ---- PostToolUse: task completions, arming and cancelling ----

# __get_cur: the helper's `current` line into CUR, asked once per run.
CUR='' CUR_ASKED=0
__get_cur() {
  [ "$CUR_ASKED" = 1 ] && return 0
  CUR_ASKED=1
  [ -x "$__HWAP_HELPER" ] && CUR="$("$__HWAP_HELPER" current 2>/dev/null)"
  return 0
}

# __cheap_obs [nohelper]: OBS = "<key> <r5> <r7>" without asking cswap: the key from
# __obs_key and the resets from its statusline usage hint. When either is
# missing, the helper's `current` key and resets instead (not with nohelper,
# which must stay quick); empty when that fails too.
OBS=''
__cheap_obs() {
  local key r5='' r7='' _x
  OBS="$(__obs_now)"
  if [ -z "$OBS" ]; then
    [ "${1:-}" != nohelper ] || return 0
    __get_cur
    case "$CUR" in error:*|'') return 0 ;; esac
    read -r _x key _x r5 _x r7 _x <<< "$CUR"
    [ -n "$key" ] && [ "$key" != - ] || return 0
    OBS="$key $r5 $r7"
  fi
  return 0
}

# Words of a tool_input text, one per line: split at quotes, blanks and
# shell/JSON punctuation (JSON escapes split at the backslash).
__IC_DELIMS="\"' "$'\t\n'':=,;()<>|&`\\'
__words() { printf '%s' "$1" | tr -s "$__IC_DELIMS" '\n'; }
__abs() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$CWD" "$1" ;; esac; }
# __phys <path>: physical absolute path (its directory must exist), or nothing.
__phys() {
  local d
  d="$(cd "$(dirname "$1")" 2>/dev/null && pwd -P)" || return 0
  printf '%s/%s' "$d" "$(basename "$1")"
}

# __find_ledger <tool_input text>: the ledger this call names, as a physical
# absolute path, or nothing. `task-done <plan>`: the .superpowers/sdd/*/progress.md
# whose plan is that plan, under the cwd's repo root, then the plan's. Else the
# first word naming a progress.md file that __is_sdd_ledger accepts.
__find_ledger() {
  local words w prev='' plan='' root seen='' f
  words="$(__words "$1")"
  if [[ "$1" == *task-done* ]]; then
    while IFS= read -r w; do
      case "$prev" in task-done|*/task-done) plan="$w"; break ;; esac
      prev="$w"
    done <<< "$words"
    [ -n "$plan" ] && plan="$(__phys "$(__abs "$plan")")"
    if [ -n "$plan" ]; then
      for root in "$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null)" \
                  "$(git -C "$(dirname "$plan")" rev-parse --show-toplevel 2>/dev/null)"; do
        [ -n "$root" ] && [ "$root" != "$seen" ] || continue
        seen="$root"
        for f in "$root"/.superpowers/sdd/*/progress.md; do
          [ -f "$f" ] || continue
          [ "$(__ledger_plan "$f")" = "$plan" ] && { __phys "$f"; return 0; }
        done
      done
    fi
  fi
  if [[ "$1" == *progress.md* ]]; then
    while IFS= read -r w; do
      case "$w" in progress.md|*/progress.md) ;; *) continue ;; esac
      f="$(__phys "$(__abs "$w")")"
      [ -n "$f" ] && [ -f "$f" ] && __is_sdd_ledger "$f" && { printf '%s' "$f"; return 0; }
    done <<< "$words"
  fi
  return 0
}

# __is_sdd_ledger <path>: true for superpowers' ledgers only, that is
# .superpowers/sdd/progress.md (the old flat layout) or
# .superpowers/sdd/<plan>/progress.md. Any other progress.md belongs to the project.
__is_sdd_ledger() {
  local d="${1%/progress.md}"
  [[ "$d" == */.superpowers/sdd || "${d%/*}" == */.superpowers/sdd ]]
}

# __suppress_holds <key> <win> <resets>: 0 while the stored account and
# window still match `current` (resets within the helper's tolerance).
# Nothing stored, or `current` unknown, also holds.
__suppress_holds() {
  local key r5 r7 tol r
  [ -n "$1" ] || return 0
  case "$CUR" in error:*|'') return 0 ;; esac
  read -r _ key _ r5 _ r7 _ _ _ tol _ <<< "$CUR"
  [ -n "$key" ] && [ "$key" != - ] || return 0
  [ "$key" = "$1" ] || return 1
  case "$2" in 5h) r="$r5" ;; 7d) r="$r7" ;; *) return 0 ;; esac
  awk -v a="$r" -v b="$3" -v t="${tol:-3}" 'BEGIN { d = a - b; exit !(d <= t && -d <= t) }'
}

# __inject <text>: PostToolUse's additionalContext JSON on stdout.
__inject() {
  local t="${1//\\/\\\\}"
  t="${t//\"/\\\"}"
  printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"%s"}}\n' "$t"
}

__on_post_tool_use() {
  local sub=0 pend='' ledger hist='' pdir done latest record=0 completion=0 d0 res sw
  local seen changed=0 acc budget n bwin backend key r5 r7 tol='' text='' kind='' ready pobs
  [ -n "$(__field agent_id)" ] && sub=1
  __state_read "$SDIR"
  # The agent called a tool after it stopped: it is working again.
  if [ "$IC_phase" = stopped ]; then
    __lock "$LOCK" || return 0
    __state_read "$SDIR"
    if [ "$IC_phase" = stopped ] && __planned_owns; then __phase_set armed; __state_write "$SDIR"; fi
    __unlock
    return 0
  fi
  # paused (the agent works for the user): ends when the account or a window changed since the flow
  # armed (main agent only, like armed's re-evaluation). Completions are still recorded below.
  if [ "$IC_phase" = paused ] && [ "$sub" = 0 ]; then
    __cheap_obs nohelper
    if ! __obs_same "$OBS" "$IC_cheap_obs"; then
      __lock "$LOCK" || return 0
      __state_read "$SDIR"
      if [ "$IC_phase" = paused ] && __planned_owns && ! __obs_same "$OBS" "$IC_cheap_obs"; then
        __phase_set standby
        __state_write "$SDIR"
      fi
      __unlock
    fi
    OBS=''
  fi
  # A text queued by a subagent call reaches the main agent now, if it still fits.
  if [ "$sub" = 0 ] && [ -n "$IC_pending_inject" ]; then
    __lock "$LOCK" || return 0
    __state_read "$SDIR"
    case "$IC_pending_inject:$IC_phase" in
      pause:armed) pend="$SMART_COMPACT_PAUSE_TEXT" ;;
      cancel:standby) pend="$SMART_COMPACT_CANCEL_TEXT" ;;
    esac
    IC_pending_inject=''
    __state_write "$SDIR"
    __unlock
  fi

  ledger="$(__find_ledger "$TI")"
  if [ -n "$ledger" ] && [ "$ledger" != "$IC_ledger" ]; then
    __lock "$LOCK" || return 0
    __state_read "$SDIR"
    IC_ledger="$ledger" IC_ledger_done=0
    __state_write "$SDIR"
    __unlock
  fi
  [ -n "$ledger" ] || ledger="$IC_ledger"

  # Completion: the ledger's done count grew past its newest history entry
  # and past the count this session already evaluated (ledger_done), so a
  # completion the history skipped (current not `usage`) is not evaluated
  # again on every call. A lower count (the ledger was recreated) is recorded
  # as a new baseline, once per count.
  if [ -n "$ledger" ] && [ -r "$ledger" ]; then
    pdir="$(__project_dir "$(dirname "$ledger")" "$TPATH")"
    if [ -n "$pdir" ]; then
      hist="$pdir/smart-compact-history"
      done="$(__ledger_done "$ledger")"
      case "$done" in ''|*[!0-9]*) done=0 ;; esac
      latest="$(__history_latest "$hist" "$ledger" | awk -F'\t' '{ print $3 }')"
      case "$latest" in *[!0-9]*) latest='' ;; esac
      if [ "$done" -ge 1 ] && { [ -z "$latest" ] || [ "$done" -gt "$latest" ]; } && [ "$done" -gt "$IC_ledger_done" ]; then
        completion=1 record=1
      elif [ -n "$latest" ] && [ "$done" -lt "$latest" ] && [ "$done" != "$IC_ledger_done" ]; then
        record=1
      fi
    fi
  fi
  if [ "$record" = 1 ]; then
    __get_cur
    __state_read "$SDIR"
    d0="$IC_dirty"
    # This session's last recorded completion was in another ledger (a paused
    # ticket resumed after another one ran): the usage since this ledger's own
    # last entry includes the other ticket's work, so this entry is a baseline.
    sw=0
    [ -n "$IC_last_record_ledger" ] && [ "$IC_last_record_ledger" != "$ledger" ] && sw=1
    res="$(__history_record "$hist" "$ledger" "$done" "$CUR" "$d0" "$sw")"
    if __lock "$LOCK"; then
      __state_read "$SDIR"
      # Only what this record carried: a prompt meanwhile stays counted.
      case "$res" in baseline|counted) IC_dirty=$(( IC_dirty > d0 ? IC_dirty - d0 : 0 )) IC_last_record_ledger="$ledger" ;; esac
      [ "$IC_ledger" = "$ledger" ] && IC_ledger_done="$done"
      __state_write "$SDIR"
      __unlock
    fi
  fi

  # Evaluate on a completion, or in armed when the account or a window's
  # reset changed (main agent only). Other phases only record. A subagent's
  # call cannot carry text to the controller, so its text is queued in
  # pending_inject (set after __phase_set, which clears it).
  __state_read "$SDIR"
  seen="$IC_phase"
  if [ "$seen" = standby ] || [ "$seen" = armed ]; then
    # Built only where it is used: arming on a completion, or armed.
    [ "$sub" = 0 ] && { [ "$seen" = armed ] || [ "$completion" = 1 ]; } && __cheap_obs
    [ "$sub" = 0 ] && [ "$seen" = armed ] && [ -n "$OBS" ] && [ "$OBS" != "$IC_cheap_obs" ] && changed=1
  fi
  if [ "$completion" = 1 ] || [ "$changed" = 1 ]; then
    __get_cur
    acc=''
    [ -x "$__HWAP_HELPER" ] && acc="$("$__HWAP_HELPER" accounts 2>/dev/null)"
    if [ -z "$hist" ]; then
      pdir="$(__project_dir "$CWD" "$TPATH")"
      hist=/dev/null
      [ -n "$pdir" ] && hist="$pdir/smart-compact-history"
    fi
    case "$CUR" in error:*|'') budget='unknown -' ;; *) budget="$(__budget_tasks "$hist" "$CUR" "$acc")" ;; esac
    n="${budget%% *}" bwin="${budget#* }"
    case "$n" in ''|*[!0-9]*) n='' ;; esac
    key='' r5='' r7=''
    case "$CUR" in error:*|'') ;; *) read -r _ key _ r5 _ r7 _ _ _ tol _ <<< "$CUR" ;; esac
    backend="$(__mux_backend)"
    # Arming (standby to armed, below) needs a context that has reached
    # SMART_COMPACT_MIN_CONTEXT: below it a compact saves too little, and the
    # task right after a compact would arm again. Asked here, before the lock (no
    # transcript read while it is held), and only when the budget would arm. An
    # armed flow is never asked: a context that shrank does not cancel it.
    ready=1
    if [ "$seen" = standby ] && [ -n "$n" ] && [ "$n" -le "$SMART_COMPACT_ARM_TASKS" ] && [ -n "$backend" ]; then
      __context_ready "$TPATH" || ready=0
    fi
    __lock "$LOCK" || return 0
    __state_read "$SDIR"
    if [ "$IC_phase" = standby ] && [ "$seen" = standby ] && __planned_owns; then
      # A pause given in standby is for this account and these windows (pause_obs): dropped once
      # they changed. The observation is the cheap one, else the helper's current.
      # A flag kept from a compact or a forced phase has none yet: it gets this observation, so a
      # later change drops it too.
      if [ "$IC_pause" = 1 ]; then
        if [ -n "$OBS" ]; then pobs="$OBS"; elif [ -n "$key" ]; then pobs="$key $r5 $r7"; else pobs=''; fi
        if [ -z "$IC_pause_obs" ]; then IC_pause_obs="$pobs"
        else __obs_same "$IC_pause_obs" "$pobs" || IC_pause=0 IC_pause_obs=''; fi
      fi
      # The window's skip (/smart-compact-skip): no arming while it holds for the account and the
      # windows of now (the helper's current, as suppress); once they changed it is dropped and this
      # completion is evaluated as usual. Nothing known of now holds.
      if [ "$IC_skip" = 1 ] && ! __skip_holds "$key" "$r5" "$r7" "$tol"; then __skip_clear; fi
      if [ "$IC_suppress" = 1 ]; then
        if [ -n "$IC_suppress_key" ]; then
          __suppress_holds "$IC_suppress_key" "$IC_suppress_win" "$IC_suppress_resets"
        else
          __suppress_holds "$IC_armed_key" "$IC_armed_win" "$IC_armed_resets"
        fi || IC_suppress=0 IC_suppress_key='' IC_suppress_win='' IC_suppress_resets=0
      fi
      if [ "$IC_suppress" = 0 ] && [ "$IC_skip" = 0 ] && [ -n "$n" ] && [ "$n" -le "$SMART_COMPACT_ARM_TASKS" ] && [ -n "$backend" ] && [ "$ready" = 1 ]; then
        __phase_set armed
        IC_armed_key="$key" IC_armed_win="$bwin"
        if [ "$bwin" = 7d ]; then IC_armed_resets="$r7"; else IC_armed_resets="$r5"; fi
        [ "$sub" = 0 ] && IC_cheap_obs="$OBS"
        kind=pause
      fi
      [ "$sub" = 1 ] && [ -n "$kind" ] && IC_pending_inject="$kind"
      __state_write "$SDIR"
    elif [ "$IC_phase" = armed ] && [ "$seen" = armed ] && __planned_owns; then
      if [ -z "$backend" ] || { [ -n "$n" ] && [ "$n" -gt "$SMART_COMPACT_WARN_TASKS" ]; }; then
        __phase_set standby
        kind=cancel
      elif [ -n "$n" ] && [ "$n" -le "$SMART_COMPACT_ARM_TASKS" ]; then
        # Still armed: follow the account and window the budget is now counted on.
        IC_armed_key="$key" IC_armed_win="$bwin"
        if [ "$bwin" = 7d ]; then IC_armed_resets="$r7"; else IC_armed_resets="$r5"; fi
        [ "$completion" = 1 ] && kind=pause
      fi
      [ "$sub" = 0 ] && [ -n "$OBS" ] && IC_cheap_obs="$OBS"
      [ "$sub" = 1 ] && [ -n "$kind" ] && IC_pending_inject="$kind"
      __state_write "$SDIR"
    fi
    __unlock
  fi
  [ "$sub" = 1 ] && return 0
  case "$kind" in
    pause) text="$SMART_COMPACT_PAUSE_TEXT" ;;
    cancel) text="$SMART_COMPACT_CANCEL_TEXT" ;;
    *) text="$pend" ;;
  esac
  [ -n "$text" ] && __inject "$text"
  return 0
}

# ---- Stop and Notification ----

# __trim <text>: without leading and trailing whitespace.
__trim() {
  local t="$1"
  t="${t#"${t%%[![:space:]]*}"}"
  printf '%s' "${t%"${t##*[![:space:]]}"}"
}

# The agent stopped. Its last message ends with the marker and nothing runs
# in the background (both lists present and empty): armed -> stopped, a
# repeated one refreshes stopped, and with the pause flag (/smart-compact-pause)
# either goes to paused instead. Anything else sends stopped back to armed.
# paused is left alone: the agent works for the user there.
# The forced switch flow's stop request asks for no marker, and it has already
# turned an armed or stopped phase into its own queued, which this flow leaves
# alone.
__on_stop() {
  local last quiet=0 ok=0
  last="$(__field last_assistant_message | awk 'NF { l = $0 } END { print l }')"
  [ "$(__trim "$last")" = "$SMART_COMPACT_MARKER" ] || last=''
  [ "$(__trim "$(__field background_tasks)")" = '[]' ] && [ "$(__trim "$(__field session_crons)")" = '[]' ] && quiet=1
  [ -n "$last" ] && [ "$quiet" = 1 ] && ok=1
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if __planned_owns; then
    case "$IC_phase:$ok" in
      armed:1|stopped:1)
        if [ "$IC_pause" = 1 ]; then __phase_set paused; else __phase_set stopped; fi
        __state_write "$SDIR" ;;
      stopped:0) __phase_set armed; __state_write "$SDIR" ;;
    esac
  fi
  __unlock
}

# The user is away (idle_prompt) while stopped: send /compact, or 繼續 when
# the budget says the paused window has room again. The helper and the budget
# run first and the input box is checked last, right before the lock, so
# nothing slow sits between the check and the keys. The lock only re-reads and
# writes the phase, the keys go out after it. Outcomes by precedence: no
# backend or an unsure box -> takeover; a draft or a queued message (the user
# is busy with something, #101) -> paused; else the budget picks the text.
__on_notification() {
  local backend box cur='' acc='' budget n next text
  local -a bw
  [ "$(__field notification_type)" = idle_prompt ] || return 0
  __state_read "$SDIR"
  [ "$IC_phase" = stopped ] && __planned_owns || return 0
  backend="$(__mux_backend)"
  if [ -z "$backend" ]; then
    __ic_takeover stopped || true
    return 0
  fi
  read -r -a bw <<< "$backend"
  if [ -x "$__HWAP_HELPER" ]; then
    cur="$("$__HWAP_HELPER" current 2>/dev/null)"
    acc="$("$__HWAP_HELPER" accounts 2>/dev/null)"
  fi
  n=''
  case "$cur" in
    error:*|'') ;;
    *) budget="$(__budget_tasks "$(__hist_path)" "$cur" "$acc")"; n="${budget%% *}" ;;
  esac
  case "$n" in ''|*[!0-9]*) n='' ;; esac
  box="$(__mux_inputbox_state "${bw[@]}")"
  case "$box" in
    empty|placeholder) ;;
    draft|queued) __ic_pause stopped || true; return 0 ;;
    *) __ic_takeover stopped 1 || true; return 0 ;;
  esac
  if [ -n "$n" ] && [ "$n" -gt "$SMART_COMPACT_WARN_TASKS" ]; then
    next=continuing text="$SMART_COMPACT_CONTINUE_TEXT"
  else
    next=to-compact text="/compact $SMART_COMPACT_PLANNED_COMPACT_TEXT"
  fi
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  # A check that answered empty/placeholder resets inputbox_fail in this write
  # whatever the re-read finds.
  IC_inputbox_fail=0
  # The timeout is applied again here: stopped may have run out since __ttl_step
  # (the helper and the box check take time), and from then on the statusline
  # and other sessions read it as standby (they may nudge it), so typing our own
  # /compact now could compact it twice. The forced switch flow turns stopped
  # into its own queued, and /smart-compact-pause turns it into paused, under
  # this lock, so this re-read is what keeps either from meeting our keys.
  __phase_ttl_check "$(date +%s)" || true
  if [ "$IC_phase" != stopped ] || ! __planned_owns; then
    __state_write "$SDIR"
    __unlock
    return 0
  fi
  __phase_set "$next"
  __state_write "$SDIR"
  __unlock
  __mux_send "${bw[@]}" "$text" || true
}

# ---- PostCompact: switch account, pass the gate, send 繼續 ----
# Registered with a timeout of days: the hook may wait that long, in the gate.
# Every sleep and helper call runs in the background and is waited for
# (__SLEEP_PID), so a SIGTERM/SIGHUP (Claude Code, the entry, or the user) acts
# at once.

# The trap handler: a signal while waiting hands the session back to the user
# (standby with suppress). suppress_* comes from armed_* like a phase timeout:
# asking the helper here would delay the exit. A signal inside a lock section
# is only remembered and replayed by __cs_unlock.
__on_signal() {
  # (also while __gate runs a switch: acted on once it is done, __release_signals -> __cs_leave)
  if [ "$__IC_IN_CS" = 1 ] || [ "${__HOLD_SIGNALS:-0}" = 1 ]; then __IC_SIGNALED=1; return 0; fi
  # From here on a second signal only sets the flag; this path exits anyway.
  __IC_SIGNALED=0 __IC_IN_CS=1
  [ -n "${__SLEEP_PID:-}" ] && kill "$__SLEEP_PID" 2>/dev/null
  # (a signal that lands inside a board critical section must not leave its lock behind)
  __round_unlock
  if __lock "$LOCK"; then
    __state_read "$SDIR"
    if [ "$IC_phase" = waiting ] && __planned_owns; then
      __phase_set standby
      IC_suppress=1 IC_suppress_key="$IC_armed_key" IC_suppress_win="$IC_armed_win" IC_suppress_resets="$IC_armed_resets"
      __state_write "$SDIR"
    fi
    __unlock
  fi
  __round_list_drop
  __clear_hold_until
  exit 1
}

# __ic_wait_abort: non-zero (abort) when the phase is no longer this flow's
# waiting (the user or another hook took over, and the forced flow may have
# reached its own waiting since) or the claude process is gone or a zombie.
# Reads without the lock (every write is atomic). Also __gate's abort_fn.
__ic_wait_abort() {
  __state_read "$SDIR"
  [ "$IC_phase" = waiting ] && __planned_owns || return 1
  __proc_claude_alive
}

# __pick_switch: takes part in the round for the switch the helper's `planned` query names
# (`switch <num>`): the session has just compacted, so it joins the round (the board is made when
# there is none), waits while other sessions still have to compact, and switches through
# __switch_to, which also confirms through the helper's `accounts` that <num> is now the active
# account; 0 when it did (the round is over then). That is __gate's planned mode, which holds
# everything about rounds (see there). Any other answer (`stay`, `error:*`, empty) is no switch
# and no round, and so is __ic_wait_abort ending the wait (this session then leaves the round,
# which is deleted when nobody else is on it): 1. An account whose switch failed goes on PC_FAILED (comma separated,
# one list for the whole PostCompact run, shared with the __gate call of the same PostCompact: it
# takes it as its failed_var, so an account that failed in either place is not the target of the
# other) and every later `planned` carries --exclude <list>, so it is not picked again; the next
# candidate is asked for at once, until one switch works or none is left.
# `planned` runs through __helper_run (in the background, its pid in __SLEEP_PID), so the SIGTERM
# trap is not deferred while a `cswap list` hangs.
PC_FAILED=''
__pick_switch() {
  local rc
  [ -x "$__HWAP_HELPER" ] || return 1
  __gate __ic_wait_abort '' PC_FAILED planned; rc=$?
  __SLEEP_PID=
  [ "$rc" = 0 ]
}

# Our /compact finished (compacting -> waiting). When the helper's `planned`
# query names an account (`switch <n>`; `stay` or an error is no switch), this
# session joins the round (__pick_switch, __gate's planned mode: the round is
# made when there is none), waits there for every other session that still has
# to compact, which can take a long time, and switches once (or, when another
# session's switch ended the round first, not at all); the user typing meanwhile
# ends the wait and the hook (the session leaves the round). Then the gate
# decides: it waits until the active account is usable (it switches
# only when the active account is unusable and another one is usable), returns
# 0 when it is, or 3 when the helper failed. While a round is still on after that, the hook holds
# (__round_hold) with pc_pid its own pid in `waiting`, so that `smart-compact unhold` can end it; once the
# round is over both send 繼續 (waiting -> continuing). The budget is not looked at
# any more. __ic_wait_abort ends the hook without sending (gate or hold rc 4) once the
# user or another hook took over or claude is gone. The input box is checked
# last, right before the lock, and once more right before 繼續 (a queued message
# either time: no 繼續, #101). Only this flow's own compact (compacting) is handled here: any other
# compact while a round is on (the user's, Claude Code's own, another session's) is held by the forced
# flow's PostCompact (__hw_hold_foreign), and this one does nothing for it.
__on_post_compact() {
  local rc box backend
  local -a bw
  __state_read "$SDIR"
  [ "$IC_phase" = compacting ] && __planned_owns || return 0
  trap __on_signal TERM HUP
  __ON_SIGNALS_RELEASED=__cs_leave   # a signal held during a switch (__HOLD_SIGNALS) is acted on once it is done
  __cs_lock || return 0
  __state_read "$SDIR"
  if [ "$IC_phase" != compacting ] || ! __planned_owns; then __cs_unlock; return 0; fi
  __phase_set waiting
  IC_pc_pid=$$   # the pid `smart-compact unhold` signals (cleared when this waiting ends: standby, or continuing below)
  IC_pc_start="$(__proc_start $$)"; IC_pc_start="${IC_pc_start:-0}"
  __state_write "$SDIR"
  __cs_unlock
  __pick_switch || true
  __ic_wait_abort || return 0
  __gate __ic_wait_abort '' PC_FAILED; rc=$?
  __SLEEP_PID=
  [ "$rc" = 4 ] && return 0
  # A round that is still on holds the follow-up key: it goes out once the round is over (the gates
  # above only end it when the planned query says stay, and then only once per ROUND_ASK_SEC for the
  # whole machine). The hold takes part in the round too (see __round_hold), because the sessions it
  # waited for may all have left. A stop (the user typed, claude gone) ends the hook without a key.
  __round_hold __ic_wait_abort PC_FAILED; rc=$?
  __SLEEP_PID=
  [ "$rc" = 4 ] && return 0

  __ic_wait_abort || return 0
  # The user compacted from paused (user_compact): switched like the flow's own compact, but the
  # user goes on by themselves, so the flow ends here without 繼續.
  if [ "$IC_user_compact" = 1 ]; then
    __cs_lock || return 0
    __state_read "$SDIR"
    if [ "$IC_phase" = waiting ] && __planned_owns; then
      __phase_set standby
      IC_suppress=0 IC_suppress_key='' IC_suppress_win='' IC_suppress_resets=0
      __state_write "$SDIR"
    fi
    __cs_unlock
    return 0
  fi
  backend="$(__mux_backend)"
  if [ -z "$backend" ]; then
    __ic_takeover waiting || true
    return 0
  fi
  read -r -a bw <<< "$backend"
  box="$(__mux_inputbox_state "${bw[@]}")"
  case "$box" in
    empty|placeholder) ;;
    # (a queued message: the user sent something during this hook, which Claude Code sends once the
    # hook is over; 繼續 would pile onto it, #101)
    draft|queued) __ic_takeover waiting || true; return 0 ;;
    *) __ic_takeover waiting 1 || true; return 0 ;;
  esac
  __cs_lock || return 0
  __state_read "$SDIR"
  IC_inputbox_fail=0
  if [ "$IC_phase" != waiting ] || ! __planned_owns; then
    __state_write "$SDIR"
    __cs_unlock
    return 0
  fi
  __phase_set continuing
  IC_pc_pid=0 IC_pc_start=0   # no longer waiting: nothing for `smart-compact unhold` to signal
  __state_write "$SDIR"
  # The lock is released but signals stay deferred through the send, so the
  # text and its CR go out as a unit; a signal meanwhile is replayed after.
  __unlock
  # One more look right before the key: a message queued (or a draft typed) since the check above
  # gets nothing on top of it, and the flow gives the session back (#101), with inputbox_fail when
  # the box cannot be read any more, like the first look.
  box="$(__mux_inputbox_state "${bw[@]}")"
  case "$box" in
    empty|placeholder) ;;
    draft|queued) __cs_leave; __ic_takeover continuing || true; return 0 ;;
    *) __cs_leave; __ic_takeover continuing 1 || true; return 0 ;;
  esac
  # 繼續 goes out under the lock, only while `continuing` is still this flow's: a prompt that came
  # since (its UserPromptSubmit took the session over) gets nothing on top of it.
  __lock "$LOCK" || { __cs_leave; return 0; }
  __state_read "$SDIR"
  if [ "$IC_phase" = continuing ] && __planned_owns; then __mux_send "${bw[@]}" "$SMART_COMPACT_CONTINUE_TEXT" || true; fi
  __unlock
  __cs_leave
}

# Sourced (the tests do), this file only defines its functions.
if [ "${BASH_SOURCE[0]}" != "$0" ]; then return 0; fi

INPUT="$(cat)"

EVENT="$(__field hook_event_name)"
SMART_COMPACT_SELF="$(__field session_id)"
TPATH="$(__field transcript_path)"
CWD="$(__field cwd)"
SDIR="$(__session_dir "$TPATH" "$(__field session_id)")"
[ -n "$SDIR" ] || exit 0
LOCK="$SDIR/smart-compact-state.lock"

# Fast path, before any lock: an idle standby with nothing queued and no
# ledger in sight is the common tool call and costs no helper, cswap or git.
# standby has no timeout, so skipping __ttl_step is safe.
TI=''
if [ "$EVENT" = PostToolUse ]; then
  TI="$(__field tool_input)"
  __state_read "$SDIR"
  if [ "$IC_phase" = standby ] && [ -z "$IC_pending_inject" ]; then
    case "$TI" in *progress.md*|*task-done*) ;; *) exit 0 ;; esac
  fi
fi

__ttl_step
case "$EVENT" in
  SessionStart) __on_session_start ;;
  UserPromptSubmit) __on_prompt ;;
  PreCompact) __on_precompact ;;
  PostToolUse) __on_post_tool_use ;;
  Stop) __on_stop ;;
  Notification) __on_notification ;;
  PostCompact) __on_post_compact ;;
esac
exit 0
