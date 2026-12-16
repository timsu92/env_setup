#!/usr/bin/env bash
# The one Claude Code hook of smart compact. It replaces the two hooks it grew
# from: smart-compact-planned.sh (the planned switch flow, was ideal-compact.sh)
# and smart-compact-forced.sh (the forced switch flow plus the rate-limit gate,
# was high-watermark-auto-pause.sh). Register this script on every event
# either flow handles; the flow scripts next to it are never registered.
#
# Dispatch, by hook_event_name:
#   PreToolUse    forced only (the planned flow was never registered on it, and
#                 running it would take its lock on every tool call)
#   Notification  planned only (the forced flow was never registered on it)
#   anything else both flows. That includes an event that cannot be read, such
#                 as `{}`, because the two old hooks were both called then too
# The event is read with `jq`, else `python3`, like the flows' own __field.
#
# The flows run as parallel child processes, because the two old hooks ran in
# parallel and their timing is part of what they do: the gate of the forced
# flow can sleep for hours on UserPromptSubmit, and a flow's `exit` must not cut
# the other flow short. So the two flows stay two processes: each one decides on
# its own when to stop and what to print, and they only meet in the state file
# (under its lock). Both read the very same stdin (kept in a temp file, deleted
# on exit).
#
# Library: smart-compact-common.sh and the files it sources, next to this
# script's directory, must be readable, else this prints
# `smart-compact: <file> not found` once on stderr,
# exits 1 and runs no flow. (The forced flow already exited 1 there, the
# planned flow 0; the user sees the message either way.)
#
# stdout, in one invocation (only PostToolUse can make both flows print):
#   one flow printed        its bytes, untouched
#   both printed JSON with  one JSON object: the forced one as the base, its
#   hookSpecificOutput.     additionalContext + "\n\n" + the planned one's. Forced
#   additionalContext       comes first because its stop request is what takes
#                           effect when the two disagree
#   anything else           the forced output only, and `smart-compact: dropped
#                           planned output` on stderr. A block must not be
#                           diluted. The forced flow blocks a prompt it saves for
#                           its compact; the planned flow blocks only its own
#                           commands (/smart-compact-pause, -resume, -skip), where the forced flow
#                           prints nothing, so the two never block together
#
# Exit code: the forced flow's when it is not 0, else the planned flow's. With
# one flow, that flow's. A non-zero code from either flow means Claude Code
# ignores the JSON the other flow printed. That cannot happen today: the forced
# flow exits 1 only on the PreToolUse/UserPromptSubmit gate errors, where the
# planned flow prints nothing, and the planned flow exits 1 only when
# PostCompact is cancelled, where the forced flow prints nothing.
# A flow's code is the one it wrote to its rc file (#78): this hands each flow
# a path in SMART_COMPACT_RC_FILE ($TMP/rc-planned, $TMP/rc-forced) and the
# flow's EXIT trap writes the code of its `exit` there. Only when there is no
# such file, or it holds no number, does `wait`'s code count: a flow killed by
# SIGKILL or by a signal it does not trap writes nothing. `wait` alone is not
# enough, because a TERM/HUP that comes in the moment a flow exits non-zero
# can make bash report 0 for it.
#
# Timeout: both flows now share the one timeout of the event's registration
# (settings.json), so the planned flow's UserPromptSubmit gets 691200 s, and a
# planned PostToolUse that runs past 60 s now takes the forced flow's output
# down with it.
#
# Signals: TERM and HUP are passed to every flow still running, then this waits
# for them to end (each flow cancels itself its own way, e.g. PostCompact
# leaves `waiting`) and merges and exits as above. A flow killed directly, not
# through this entry, behaves as before. Only flows that are still
# running get the signal (a flow that ended may have had its PID reused). A
# signal that comes in before the flows have started ends this with 143
# without starting any flow (the temp dir is still removed), because a flow
# that has not set its traps yet would just die of it.
#
# Waiting: `wait -n -p` (bash 5.1 or newer) returns the moment either flow ends,
# so this adds no delay to the slower flow, and it reaps each flow right away
# so its PID cannot be reused before its status is read.
#
# The planned flow gets this script's pid in SMART_COMPACT_ENTRY_PID: what it leaves running in the
# background after the hook (the type-back of /smart-compact-pause, -resume and -skip) waits for this script, the hook
# Claude Code waits for, to end.
#
# Only bash builtins and cat, mktemp, rm, jq/python3 are used here.
set -u

# Signals first, so none is lost while the input is still being read: until the
# flows exist a signal is only noted, then replayed to them (see below).
TMP="" STARTED=0 SIG_PENDING="" PID_PLANNED="" PID_FORCED=""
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

TMP="$(mktemp -d 2>/dev/null)" || { echo "smart-compact: cannot create temp dir" >&2; exit 1; }
cat > "$TMP/in"

# __py: the name of a Python interpreter, or nothing.
__py() {
  if command -v python3 >/dev/null 2>&1; then printf python3
  elif command -v python >/dev/null 2>&1; then printf python
  fi
}

# __event: hook_event_name of the input, empty when it cannot be read.
__event() {
  if command -v jq >/dev/null 2>&1; then
    jq -r '.hook_event_name // empty' < "$TMP/in" 2>/dev/null
  else
    local py
    py="$(__py)"
    [ -n "$py" ] || return 0
    "$py" - "$TMP/in" <<'PYEOF' 2>/dev/null
import json, sys
try:
    v = json.load(open(sys.argv[1], encoding='utf-8')).get('hook_event_name', '')
except Exception:
    v = ''
print(v if isinstance(v, str) else '', end='')
PYEOF
  fi
}

# __context_json <file>: success when the file holds exactly one JSON value, an
# object whose .hookSpecificOutput.additionalContext is a string.
__context_json() {
  if command -v jq >/dev/null 2>&1; then
    jq -e -s 'length == 1 and (.[0] | type == "object") and ((.[0].hookSpecificOutput? | type) == "object") and ((.[0].hookSpecificOutput.additionalContext | type) == "string")' "$1" >/dev/null 2>&1
  else
    local py
    py="$(__py)"
    [ -n "$py" ] || return 1
    "$py" - "$1" <<'PYEOF' >/dev/null 2>&1
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
h = d.get('hookSpecificOutput') if isinstance(d, dict) else None
sys.exit(0 if isinstance(h, dict) and isinstance(h.get('additionalContext'), str) else 1)
PYEOF
  fi
}

# __merge <forced file> <planned file>: the one JSON object on stdout (see the
# header). Nothing printed and a failure when it cannot be built.
__merge() {
  if command -v jq >/dev/null 2>&1; then
    jq -c --slurpfile p "$2" '.hookSpecificOutput.additionalContext += "\n\n" + $p[0].hookSpecificOutput.additionalContext' "$1" 2>/dev/null
  else
    local py
    py="$(__py)"
    [ -n "$py" ] || return 1
    "$py" - "$1" "$2" <<'PYEOF' 2>/dev/null
import json, sys
f = json.load(open(sys.argv[1], encoding='utf-8'))
p = json.load(open(sys.argv[2], encoding='utf-8'))
f['hookSpecificOutput']['additionalContext'] += '\n\n' + p['hookSpecificOutput']['additionalContext']
sys.stdout.buffer.write((json.dumps(f, separators=(',', ':'), ensure_ascii=False) + '\n').encode('utf-8'))
PYEOF
  fi
}

EVENT="$(__event)"
RUN_PLANNED=1 RUN_FORCED=1
case "$EVENT" in
  PreToolUse) RUN_PLANNED=0 ;;
  Notification) RUN_FORCED=0 ;;
esac

# A signal that came in while the input was read: end here, no flow is started.
if [ -n "$SIG_PENDING" ]; then exit 143; fi

if [ "$RUN_PLANNED" = 1 ]; then
  SMART_COMPACT_RC_FILE="$TMP/rc-planned" SMART_COMPACT_ENTRY_PID=$$ "$BASH" "$DIR/smart-compact-planned.sh" < "$TMP/in" > "$TMP/out-planned" &
  PID_PLANNED=$!
fi
if [ "$RUN_FORCED" = 1 ]; then
  SMART_COMPACT_RC_FILE="$TMP/rc-forced" "$BASH" "$DIR/smart-compact-forced.sh" < "$TMP/in" > "$TMP/out-forced" &
  PID_FORCED=$!
fi

STARTED=1
# A signal in the few microseconds since the check above: pass it on now.
for sig in $SIG_PENDING; do __forward "$sig"; done

# Wait for both flows together, each one's real exit status. `wait -n -p WHO`
# returns as soon as either ends. A trapped signal that interrupts it returns
# above 128 with WHO unset: look again (the trap has already forwarded it).
# With WHO set, that flow is done and the other one is waited for next. When
# `wait -n -p` does not work at all (bash older than 5.1), the rest is waited
# for one flow at a time.
RC_PLANNED=0 RC_FORCED=0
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
# __read_rc_file <file> <var>: <var> becomes the number in <file>, when it holds one.
# The code a flow wrote there wins over the one `wait` reported (see "Exit
# code" in the header).
__read_rc_file() {
  local v=""
  { read -r v < "$1"; } 2>/dev/null
  case "$v" in ''|*[!0-9]*) ;; *) printf -v "$2" '%s' "$v" ;; esac
}
__read_rc_file "$TMP/rc-planned" RC_PLANNED
__read_rc_file "$TMP/rc-forced" RC_FORCED

if [ -s "$TMP/out-planned" ] && [ -s "$TMP/out-forced" ]; then
  if __context_json "$TMP/out-forced" && __context_json "$TMP/out-planned" \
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
