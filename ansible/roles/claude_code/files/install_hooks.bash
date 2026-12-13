#!/usr/bin/env bash
# Registers a hook script in settings.json's "hooks" key, or removes it.
#
# Usage: install_hooks.bash <hook-script> <Event>[:<timeout-seconds>]...
#        install_hooks.bash --remove <hook-script>
#   e.g. install_hooks.bash ~/.claude/hooks/foo.sh PreToolUse:600 Stop
#
# Each <Event> gets one entry running <hook-script>. An entry already running
# the same <hook-script> is replaced where it stands (extra copies of it are
# dropped); otherwise the entry is appended. Updating in place, instead of
# moving our entry to the end, is what keeps re-runs idempotent when several
# hook scripts (or RTK) register on the same event: none of them reorders the
# others. Several hook scripts can be registered by separate invocations
# without touching each other's (or anyone else's) entries.
#
# Malformed parts of settings.json are someone else's and are left as they are
# (#77): an entry that is not an object with a "hooks" array whose first item
# is an object is kept in its place, and an <Event> whose value is not an array
# (an object, a string, a number, true/false) is skipped with one line on
# stderr naming it, while the other <Event>s are still registered. A null
# <Event> counts as missing. A "hooks" key that is null counts as missing too;
# one that is anything else but an object fails the run and leaves the file.
#
# settings.json is rewritten only when its parsed content changes, so another
# writer's formatting or key order is never reported as a change. A rewrite
# first copies the old file to settings.json.bak, overwriting the previous
# backup (RTK's `rtk init` uses the same name), so only the latest one is kept.
#
# --remove drops every entry running <hook-script> from every event, leaving
# the other entries in their order, and removes an event that is left with no
# entry. It takes no <Event>, and it never creates settings.json: with no file
# (or nothing to remove) it reports "no change".
#
# Exit codes: 0 = settings.json changed, 10 = already correct (no change
# needed, also when every <Event> was skipped), anything else = failure (the
# jq backend exits 5 on a "hooks" that is not an object, python exits 1; on a
# settings.json that does not parse or is not an object, jq exits 2 or 5 and
# python exits 1, and the file is left as it is).
set -euo pipefail

__usage() {
  echo "Usage: $0 <hook-script> <Event>[:<timeout-seconds>]..." >&2
  echo "       $0 --remove <hook-script>" >&2
  exit 2
}

REMOVE=0
if [ "${1:-}" = "--remove" ]; then
  REMOVE=1
  shift
  [ "$#" -eq 1 ] || __usage
else
  [ "$#" -ge 2 ] || __usage
fi
HOOK_SCRIPT="$1"
shift
EVENT_SPECS=("$@")

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SETTINGS="$CLAUDE_DIR/settings.json"
if [ "$REMOVE" = 1 ]; then
  # Nothing registered, so nothing to remove (and nothing to create).
  [ -s "$SETTINGS" ] || exit 10
else
  mkdir -p "$CLAUDE_DIR"
  [ -s "$SETTINGS" ] || echo '{}' > "$SETTINGS"
fi

# Replaces $SETTINGS with the merged file $1, keeping the old one as the
# single backup $SETTINGS.bak.
__commit() {
  cp "$SETTINGS" "$SETTINGS.bak"
  mv "$1" "$SETTINGS"
}

# An entry running $script, the same test as the python backend's runs_script.
JQ_OURS='
  def ours:
    type == "object" and (.hooks | type) == "array"
    and (.hooks[0] | type) == "object" and .hooks[0].command == $script;
'

# Names a skipped <Event> on stderr. The python backend prints the same line.
__skipped() {
  echo "install_hooks.bash: hooks.$1 in $SETTINGS is not an array; left as it is, $HOOK_SCRIPT not registered on it" >&2
}

__merge_with_jq() {
  local tmp rc=0
  tmp="$(mktemp)"
  if [ "$REMOVE" = 1 ]; then
    # An event already empty before we touched it is someone else's, so only
    # events that end up empty because of us are dropped. An event that is not
    # an array is left as it is.
    jq --arg script "$HOOK_SCRIPT" "$JQ_OURS"'
      if (.hooks | type) == "object" then
        .hooks |= with_entries(
          if (.value | type) == "array" then
            (.value | length) as $n
            | .value |= map(select(ours | not))
            | select($n == 0 or (.value | length) > 0)
          else . end
        )
      else . end
    ' "$SETTINGS" > "$tmp" || rc=$?
  else
    # An event that is neither an array nor null is skipped, untouched (`//`
    # is not used for the default, since it would turn false into []).
    jq --arg script "$HOOK_SCRIPT" "$JQ_OURS"'
      def upsert_hook(event; extra):
        { "hooks": [ ( { "type": "command", "command": $script } + extra ) ] } as $new
        | (.hooks[event] | if . == null then [] else . end) as $list
        | if ($list | type) != "array" then .
          else
            ([ $list | to_entries[] | select(.value | ours) | .key ] | first) as $at
            | .hooks[event] = (
                if $at == null then $list + [ $new ]
                else [ $list | to_entries[]
                       | if .key == $at then $new
                         elif .value | ours then empty
                         else .value end ]
                end
              )
          end;
      if (.hooks | type) as $t | $t != "null" and $t != "object" then
        error("settings.json: hooks is not an object")
      else . end
      | reduce $ARGS.positional[] as $spec (.;
          ($spec | split(":")) as $p
          | upsert_hook($p[0]; if $p[1] then {"timeout": ($p[1] | tonumber)} else {} end)
        )
    ' "$SETTINGS" --args "${EVENT_SPECS[@]}" > "$tmp" || rc=$?
    if [ "$rc" = 0 ]; then
      local ev
      while IFS= read -r ev; do __skipped "$ev"; done < <(jq -r '
        .hooks as $h | $ARGS.positional[] | split(":")[0]
        | select(($h[.] | type) as $t | $t != "null" and $t != "array")
      ' "$SETTINGS" --args "${EVENT_SPECS[@]}")
    fi
  fi
  if [ "$rc" -ne 0 ]; then
    rm -f "$tmp"
    return "$rc"
  fi
  # `==` on parsed values ignores formatting and object key order.
  if jq -e -n --slurpfile a "$SETTINGS" --slurpfile b "$tmp" '$a == $b' >/dev/null; then
    rm -f "$tmp"
    return 10
  fi
  __commit "$tmp"
}

# The python script exits 10 without writing OUT_PATH when nothing changed.
__merge_with_python() {
  local py="$1" tmp rc=0
  tmp="$(mktemp)"
  HOOK_SCRIPT="$HOOK_SCRIPT" SETTINGS_PATH="$SETTINGS" OUT_PATH="$tmp" REMOVE="$REMOVE" "$py" - ${EVENT_SPECS[@]+"${EVENT_SPECS[@]}"} <<'PYEOF' || rc=$?
import copy, json, os, sys

settings_path = os.environ['SETTINGS_PATH']
script = os.environ['HOOK_SCRIPT']

# Like jq: a file that does not parse, or whose top level is not an object
# (null aside), fails the run and is left as it is, never replaced with {} (that
# would wipe every other setting).
try:
    with open(settings_path, 'r', encoding='utf-8') as f:
        d = json.load(f)
except Exception as e:
    sys.exit('install_hooks.bash: cannot parse %s (%s); left as it is' % (settings_path, e))
if d is None:
    d = {}
elif not isinstance(d, dict):
    sys.exit('install_hooks.bash: %s is not a JSON object; left as it is' % settings_path)
before = copy.deepcopy(d)

remove = os.environ['REMOVE'] == '1'
if not remove:
    if d.get('hooks') is None:
        d['hooks'] = {}
    elif not isinstance(d['hooks'], dict):
        sys.exit('settings.json: hooks is not an object')
hooks = d.get('hooks')


def runs_script(h):
    inner = h.get('hooks') if isinstance(h, dict) else None
    return (isinstance(inner, list) and bool(inner) and isinstance(inner[0], dict)
            and inner[0].get('command') == script)


def upsert_hook(event, extra):
    entry = {'type': 'command', 'command': script}
    entry.update(extra)
    new = {'hooks': [entry]}
    entries = hooks.get(event)
    if entries is None:
        entries = []
    elif not isinstance(entries, list):
        sys.stderr.write('install_hooks.bash: hooks.%s in %s is not an array; left as it is, %s not registered on it\n'
                         % (event, settings_path, script))
        return
    result, placed = [], False
    for h in entries:
        if not runs_script(h):
            result.append(h)
        elif not placed:
            result.append(new)
            placed = True
    if not placed:
        result.append(new)
    hooks[event] = result


def remove_hook():
    for event in list(hooks):
        entries = hooks[event]
        if not isinstance(entries, list):
            continue
        kept = [h for h in entries if not runs_script(h)]
        if len(kept) == len(entries):
            continue
        if kept:
            hooks[event] = kept
        else:
            del hooks[event]


if remove:
    if isinstance(hooks, dict):
        remove_hook()
else:
    for spec in sys.argv[1:]:
        event, _, timeout = spec.partition(':')
        upsert_hook(event, {'timeout': int(timeout)} if timeout else {})

# dict/list equality ignores formatting and object key order.
if d == before:
    sys.exit(10)
with open(os.environ['OUT_PATH'], 'w', encoding='utf-8') as f:
    json.dump(d, f, indent=2)
PYEOF
  if [ "$rc" -ne 0 ]; then
    rm -f "$tmp"
    return "$rc"
  fi
  __commit "$tmp"
}

if command -v jq >/dev/null 2>&1; then
  __merge_with_jq
  exit $?
fi
if command -v python3 >/dev/null 2>&1; then
  __merge_with_python python3
  exit $?
fi
if command -v python >/dev/null 2>&1; then
  __merge_with_python python
  exit $?
fi

echo "Could not merge settings.json: need jq or python3/python on PATH." >&2
exit 1
