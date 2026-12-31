#!/usr/bin/env bash
# The one registered Claude Code hook of smart compact: it runs the planned and the forced flow
# (the two scripts next to it, never registered themselves) as parallel child processes on the same
# stdin, then merges their output and exit codes. The dispatch, merge, exit code and signal rules are
# in docs/smart-compact.md. Two processes rather than one: the forced flow's gate can sleep for hours
# on UserPromptSubmit, and one flow's `exit` must not cut the other short.
# A flow's exit code comes from the rc file it writes (SMART_COMPACT_RC_FILE), because a TERM/HUP
# that comes in the moment a flow exits non-zero can make `wait` report 0 for it.
# Only bash builtins and cat, mktemp, rm, jq/python3 are used here, besides what sourcing the library runs, the wait
# for the draft (__send_draft_hook) and what remembers and waits for a compact (__compact_*).
set -u

# Signals first, so none is lost while the input is still being read: until the flows exist a
# signal is only noted, then replayed to them.
TMP="" STARTED=0 SIG_PENDING="" SIG_SEEN="" PID_PLANNED="" PID_FORCED=""
# __alive <pid>: <pid> is still one of this script's children and not a zombie.
# Read from /proc, not `kill -0` or `jobs`, because bash reaps a finished flow at
# once and its PID may then belong to anybody. Without /proc, `kill -0` is all
# there is.
__alive() {
  local k v st="" pp=""
  [ -r "/proc/$$/status" ] || { kill -0 "$1" 2>/dev/null; return; }
  [ -r "/proc/$1/status" ] || return 1
  { while read -r k v; do
      case "$k" in State:) st="${v%% *}" ;; PPid:) pp="$v" ;; esac
    done < "/proc/$1/status"; } 2>/dev/null
  [ "$pp" = "$$" ] && [ "$st" != Z ]
}
# __forward <signal>: the same signal to every flow that is still running
__forward() {
  if [ -n "$PID_PLANNED" ] && __alive "$PID_PLANNED"; then kill -s "$1" "$PID_PLANNED" 2>/dev/null; fi
  if [ -n "$PID_FORCED" ] && __alive "$PID_FORCED"; then kill -s "$1" "$PID_FORCED" 2>/dev/null; fi
}
# __on_signal <signal>: pass it on, or note it when the flows have not started yet
__on_signal() {
  SIG_SEEN=1
  if [ "$STARTED" = 1 ]; then __forward "$1"; else SIG_PENDING="$SIG_PENDING $1"; fi
}
trap '__on_signal TERM' TERM
trap '__on_signal HUP' HUP
trap '[ -z "$TMP" ] || rm -rf "$TMP"' EXIT

case "${BASH_SOURCE[0]}" in */*) DIR="${BASH_SOURCE[0]%/*}" ;; *) DIR=. ;; esac
for LIB in smart-compact-common.sh common-helpers.sh smart-compact-input-field.sh smart-compact-round.sh smart-compact-gate.sh; do
  if [ ! -r "$DIR/../$LIB" ]; then
    echo "smart-compact: $LIB not found" >&2
    exit 1
  fi
done

# For __hook_field and __json_parser, the same ones the flows use.
# shellcheck source=../smart-compact-common.sh
. "$DIR/../smart-compact-common.sh" || exit 1   # (it says why itself)

TMP="$(mktemp -d 2>/dev/null)" || { echo "smart-compact: cannot create temp dir" >&2; exit 1; }
cat > "$TMP/in"

# __context_json <file>: success when the file holds exactly one JSON value, an
# object whose .hookSpecificOutput.additionalContext is a string.
__context_json() {
  if command -v jq >/dev/null 2>&1; then
    jq -e -s 'length == 1 and (.[0] | type == "object") and ((.[0].hookSpecificOutput? | type) == "object") and ((.[0].hookSpecificOutput.additionalContext | type) == "string")' "$1" >/dev/null 2>&1
  else
    local py
    py="$(__json_parser)" || return 1
    "$py" - "$1" <<'PYEOF' >/dev/null 2>&1
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
h = d.get('hookSpecificOutput') if isinstance(d, dict) else None
sys.exit(0 if isinstance(h, dict) and isinstance(h.get('additionalContext'), str) else 1)
PYEOF
  fi
}

# __merge <forced file> <planned file>: one JSON object, the forced one first (its stop request is
# what takes effect when the two disagree). Fails when it cannot be built.
__merge() {
  if command -v jq >/dev/null 2>&1; then
    jq -c --slurpfile p "$2" '.hookSpecificOutput.additionalContext += "\n\n" + $p[0].hookSpecificOutput.additionalContext' "$1" 2>/dev/null
  else
    local py
    py="$(__json_parser)" || return 1
    "$py" - "$1" "$2" <<'PYEOF' 2>/dev/null
import json, sys
f = json.load(open(sys.argv[1], encoding='utf-8'))
p = json.load(open(sys.argv[2], encoding='utf-8'))
f['hookSpecificOutput']['additionalContext'] += '\n\n' + p['hookSpecificOutput']['additionalContext']
sys.stdout.buffer.write((json.dumps(f, separators=(',', ':'), ensure_ascii=False) + '\n').encode('utf-8'))
PYEOF
  fi
}

INPUT="$(cat "$TMP/in")"
EVENT="$(__hook_field hook_event_name)"
# The compact in progress, remembered from its PreCompact. StopFailure is for the flows only when that compact failed
# (__compact_await_failure). A subagent's has an agent_type, unlike the one of the agent that summarizes.
__compact_wait_over() { [ -n "$SIG_PENDING" ] || ! __proc_claude_alive; }
export SMART_COMPACT_SPENT=''   # "<5|7> <account key>" the failed compact's error says is used up, for the flows
case "$EVENT" in
  PreCompact|PostCompact)
    if [ -z "$(__hook_field agent_id)" ]; then
      CDIR="$(__session_dir "$(__hook_field transcript_path)" "$(__hook_field session_id)")"
      if [ -z "$CDIR" ]; then :
      elif [ "$EVENT" = PreCompact ]; then
        __compact_begin "$CDIR" "$(__hook_field prompt_id)" "$(__hook_field transcript_path)" "$(__hook_field trigger)"
      else __compact_end "$CDIR"
      fi
    fi ;;
  StopFailure)
    [ -z "$(__hook_field agent_type)" ] || exit 0
    CDIR="$(__session_dir "$(__hook_field transcript_path)" "$(__hook_field session_id)")"
    # (a signal that ended the wait falls through to the exit 143 below)
    [ -n "$CDIR" ] && __compact_await_failure "$CDIR" "$(__hook_field prompt_id)" "$(__hook_field transcript_path)" \
      "$(__hook_field agent_id)" __compact_wait_over || [ -n "$SIG_PENDING" ] || exit 0
    SMART_COMPACT_SPENT="${__COMPACT_SPENT:-}" ;;
esac

RUN_PLANNED=1 RUN_FORCED=1
case "$EVENT" in
  PreToolUse) RUN_PLANNED=0 ;;
  Notification) RUN_FORCED=0 ;;
esac

# A signal that came in while the input was read: end here, no flow is started.
if [ -n "$SIG_PENDING" ]; then exit 143; fi

# The draft the forced flow sent after its mark is neither flow's prompt: held and blocked here.
if [ "$EVENT" = UserPromptSubmit ] \
   && __send_draft_hook "$(__session_dir "$(__hook_field transcript_path)" "$(__hook_field session_id)")"; then
  exit 0
fi

# The note that a blocked prompt was not resubmitted (not_resent, the forced flow) lasts until the user's next prompt or
# this session's next compact.
if [ "$EVENT" = PreCompact ] || { [ "$EVENT" = UserPromptSubmit ] && ! __is_handback "$(__hook_field prompt)"; }; then
  __not_resent_clear "$(__session_dir "$(__hook_field transcript_path)" "$(__hook_field session_id)")"
fi

# __skip_at_work <session dir>: 0 when a /smart-compact-skip that comes now was sent while the agent was at work. Claude
# Code runs a command sent during a turn only once that turn is over, but then at once (0.1 s, plus what the slowest Stop
# hook of any plugin takes). A user who sees the agent stop and then types one needs longer than this.
SMART_COMPACT_SKIP_AT_WORK_SEC="${SMART_COMPACT_SKIP_AT_WORK_SEC:-5}"
__skip_at_work() {
  local now since
  __state_read "$1"
  case "$SC_phase" in armed|stopped|paused) ;; *) return 1 ;; esac
  now="$(__uptime)"
  [ -n "$SC_marker_up" ] && [ -n "$now" ] || return 1
  since=$(( now - SC_marker_up ))
  [ "$since" -ge 0 ] && [ "$since" -le "$SMART_COMPACT_SKIP_AT_WORK_SEC" ]
}
# For both flows: the planned one lets such a skip through to the agent, and then the forced one treats it as a prompt
# that starts a turn.
export SMART_COMPACT_SKIP_AT_WORK=0
if [ "$EVENT" = UserPromptSubmit ] && [ "$(__sc_command "$(__hook_field prompt)")" = skip ] \
   && __skip_at_work "$(__session_dir "$(__hook_field transcript_path)" "$(__hook_field session_id)")"; then
  SMART_COMPACT_SKIP_AT_WORK=1
fi

RC_PLANNED=0 RC_FORCED=0
# __run_flows: starts the flows RUN_* name, and waits for them.
# `wait -n -p WHO` returns as soon as either flow ends and reaps it at once, so its PID cannot be
# reused before its status is read. A trapped signal returns above 128 with WHO unset: look again.
# Without `wait -n -p` (bash older than 5.1) the rest is waited for one flow at a time.
__run_flows() {
  local sig RC WHO
  local -a PIDS
  if [ "$RUN_PLANNED" = 1 ]; then
    SMART_COMPACT_RC_FILE="$TMP/rc-planned" SMART_COMPACT_ENTRY_PID=$$ "$BASH" "$DIR/smart-compact-planned.sh" < "$TMP/in" > "$TMP/out-planned" &
    PID_PLANNED=$!
  fi
  if [ "$RUN_FORCED" = 1 ]; then
    SMART_COMPACT_RC_FILE="$TMP/rc-forced" "$BASH" "$DIR/smart-compact-forced.sh" < "$TMP/in" > "$TMP/out-forced" &
    PID_FORCED=$!
  fi
  STARTED=1
  # A signal that came before the flows were up: pass it on now.
  for sig in $SIG_PENDING; do __forward "$sig"; done
  while [ -n "$PID_PLANNED$PID_FORCED" ]; do
    PIDS=()
    [ -z "$PID_PLANNED" ] || PIDS+=("$PID_PLANNED")
    [ -z "$PID_FORCED" ] || PIDS+=("$PID_FORCED")
    wait -n -p WHO "${PIDS[@]}"; RC=$?
    if [ -z "${WHO-}" ]; then
      [ "$RC" -gt 128 ] && continue
      if [ -n "$PID_PLANNED" ]; then wait "$PID_PLANNED"; RC_PLANNED=$?; PID_PLANNED=""; fi
      if [ -n "$PID_FORCED" ]; then wait "$PID_FORCED"; RC_FORCED=$?; PID_FORCED=""; fi
      break
    fi
    if [ "$WHO" = "$PID_PLANNED" ]; then RC_PLANNED=$RC; PID_PLANNED=""
    else RC_FORCED=$RC; PID_FORCED=""; fi
  done
  STARTED=0
}
if [ "$SMART_COMPACT_SKIP_AT_WORK" = 1 ]; then
  # One after the other: the forced flow may switch the account at once, and the skip is for the one it was sent in.
  RUN_FORCED=0 __run_flows
  # A skip that could not be recorded is blocked, and starts no turn.
  [[ "$(cat "$TMP/out-planned")" != '{"decision":"block"'* ]] || SMART_COMPACT_SKIP_AT_WORK=0
  # (a signal is for this whole hook, so there is no forced flow any more: as if it had ended by it)
  if [ -n "$SIG_SEEN" ]; then RC_FORCED=143; else RUN_PLANNED=0 __run_flows; fi
else
  __run_flows
fi
# __read_rc_file <file> <var>: <var> becomes the number in <file>, when it holds one.
__read_rc_file() {
  local v=""
  { read -r v < "$1"; } 2>/dev/null
  case "$v" in ''|*[!0-9]*) ;; *) printf -v "$2" '%s' "$v" ;; esac
}
__read_rc_file "$TMP/rc-planned" RC_PLANNED
__read_rc_file "$TMP/rc-forced" RC_FORCED

# The planned flow answers a Stop only to send the agent on: the turn is not over, though the forced flow stamped it so.
if [ "$EVENT" = Stop ] && [ -s "$TMP/out-planned" ]; then
  rm -f "$(__session_dir "$(__hook_field transcript_path)" "$(__hook_field session_id)")/turn_stop"
fi

if [ -s "$TMP/out-planned" ] && [ -s "$TMP/out-forced" ]; then
  # (a skip at work: the planned flow's cancel tells the agent to go on, past the stop the forced flow asks for)
  if [ "$SMART_COMPACT_SKIP_AT_WORK" = 0 ] && __context_json "$TMP/out-forced" && __context_json "$TMP/out-planned" \
     && __merge "$TMP/out-forced" "$TMP/out-planned" > "$TMP/out-merged" && [ -s "$TMP/out-merged" ]; then
    cat "$TMP/out-merged"
  else
    echo "smart-compact: dropped planned output" >&2
    cat "$TMP/out-forced"
  fi
elif [ -s "$TMP/out-forced" ]; then
  cat "$TMP/out-forced"
elif [ -s "$TMP/out-planned" ]; then
  cat "$TMP/out-planned"
fi

if [ "$RC_FORCED" -ne 0 ]; then exit "$RC_FORCED"; fi
exit "$RC_PLANNED"
