#!/usr/bin/env bash
# The one Claude Code hook of smart compact. It replaces the two hooks it grew
# from: smart-compact-planned.sh (checkpoint-compact flow, was ideal-compact.sh)
# and smart-compact-forced.sh (compact-before-switch flow plus the rate-limit
# gate, was high-watermark-auto-pause.sh). Register this script on every event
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
# the other flow short. They are two processes for now, because B3 unifies the
# two state files and then a single process replaces this. Both read the very
# same stdin (kept in a temp file, deleted on exit).
#
# Library: common-helpers.sh next to this script's directory must be readable,
# else this prints `smart-compact: common-helpers.sh not found` once on stderr,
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
#                           planned output` on stderr. Only the forced flow can
#                           block, and a block must not be diluted
#
# Exit code: the forced flow's when it is not 0, else the planned flow's. With
# one flow, that flow's.
#
# Signals: TERM and HUP are passed to every flow still running, then this waits
# for them to end (each flow cancels itself its own way, e.g. PostCompact
# leaves `waiting`) and merges and exits as above. A flow killed directly, by
# the PID it prints on stderr, behaves as before.
#
# Only bash builtins and cat, mktemp, rm, dirname, jq/python3 are used here.
set -u

DIR="$(dirname "${BASH_SOURCE[0]}")"
LIB="$DIR/../common-helpers.sh"
if [ ! -r "$LIB" ]; then
  echo "smart-compact: common-helpers.sh not found" >&2
  exit 1
fi

TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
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

PID_PLANNED="" PID_FORCED=""
# __forward <signal>: the same signal to every flow that is still running
__forward() {
  [ -z "$PID_PLANNED" ] || kill -s "$1" "$PID_PLANNED" 2>/dev/null
  [ -z "$PID_FORCED" ] || kill -s "$1" "$PID_FORCED" 2>/dev/null
}
trap '__forward TERM' TERM
trap '__forward HUP' HUP

if [ "$RUN_PLANNED" = 1 ]; then
  bash "$DIR/smart-compact-planned.sh" < "$TMP/in" > "$TMP/out-planned" &
  PID_PLANNED=$!
fi
if [ "$RUN_FORCED" = 1 ]; then
  bash "$DIR/smart-compact-forced.sh" < "$TMP/in" > "$TMP/out-forced" &
  PID_FORCED=$!
fi

# __wait_for <pid>: the pid's exit status. A signal this script traps ends `wait`
# early (status above 128 while the child lives), so wait again.
__wait_for() {
  local rc
  wait "$1"; rc=$?
  while [ "$rc" -gt 128 ] && kill -0 "$1" 2>/dev/null; do wait "$1"; rc=$?; done
  return "$rc"
}
RC_PLANNED=0 RC_FORCED=0
if [ -n "$PID_PLANNED" ]; then __wait_for "$PID_PLANNED"; RC_PLANNED=$?; PID_PLANNED=""; fi
if [ -n "$PID_FORCED" ]; then __wait_for "$PID_FORCED"; RC_FORCED=$?; PID_FORCED=""; fi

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
