# Part of the smart compact library, sourced by smart-compact-common.sh: the round of account
# switches (its board, the roll call of who it waits for, and the nudges).

# ---- the failed list ----
# Account numbers whose switch failed, comma separated, in a variable of the caller's. Every helper
# question after a failure carries --exclude <list>.
__failed_has() {
  case ",$1," in *",$2,"*) return 0 ;; esac
  return 1
}

# __failed_add <var> <num>: appends <num> to the list held in the variable <var>.
__failed_add() {
  local __fa_cur="${!1}"
  printf -v "$1" '%s' "${__fa_cur:+$__fa_cur,}$2"
}

# __failed_merge <var> <list>: appends every account of <list> that <var> does not have yet.
__failed_merge() {
  local __fm_n
  for __fm_n in ${2//,/ }; do
    __failed_has "${!1}" "$__fm_n" || __failed_add "$1" "$__fm_n"
  done
}

# ---- the roll call ----
# Claude Code's session records (~/.claude/sessions/<pid>.json) are its own format and can change, so
# every reader here skips what it does not understand. SMART_COMPACT_SESSIONS_DIR and
# SMART_COMPACT_PROJECTS_DIR move the two directories.

# __session_alive <pid> <procStart>: 0 when <pid> exists with that start time: a pid another program
# has taken since has a different one.
__session_alive() {
  local pid="${1:-}" start="${2:-}" s
  local -a f
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  [ -n "$start" ] || return 1
  { read -r s < "/proc/$pid/stat"; } 2>/dev/null || return 1
  s="${s##*) }"   # what follows the command name (which can hold spaces and parentheses)
  read -ra f <<< "$s"
  [ "${f[19]:-}" = "$start" ]
}

# __session_transcript <sessionId>: the first existing
# $SMART_COMPACT_PROJECTS_DIR/*/<sessionId>.jsonl, nothing when there is none.
__session_transcript() {
  local sid="${1:-}" dir f
  case "$sid" in ''|*/*) return 0 ;; esac
  dir="${SMART_COMPACT_PROJECTS_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects}"
  for f in "$dir"/*/"$sid".jsonl; do
    [ -e "$f" ] || continue
    printf '%s\n' "$f"
    return 0
  done
  return 0
}

# __session_parse <python or empty for jq> <file>: one tab separated line of the ten fields read from a
# session record. An empty field is "-" and a tab or newline inside one a space, so it splits back.
# Fails when the file is not a JSON object.
__session_parse() {
  if [ -z "$1" ]; then
    jq -r '
      def s: if type == "string" then . elif type == "number" then tostring else "" end;
      def f: s | gsub("[\t\n]"; " ") | if . == "" then "-" else . end;
      if type != "object" then error("not an object") else . end
      | [(.pid | f), (.sessionId | f), (.status | f), (.waitingFor | f), (.name | f), (.nameSource | f), (.cwd | f), (.procStart | f), (.entrypoint | f), (.kind | f)]
      | join("\t")' "$2"
  else
    "$1" -I -c '
import json, sys
def f(v):
    if v is None or isinstance(v, bool):
        s = ""
    elif isinstance(v, str):
        s = v
    elif isinstance(v, float) and v.is_integer():
        s = str(int(v))
    elif isinstance(v, (int, float)):
        s = str(v)
    else:
        s = ""
    s = s.replace("\t", " ").replace("\n", " ")
    return s if s else "-"
with open(sys.argv[1], "rb") as fh:
    d = json.loads(fh.read().decode("utf-8", "replace"))
if not isinstance(d, dict):
    sys.exit(1)
keys = ("pid", "sessionId", "status", "waitingFor", "name", "nameSource", "cwd", "procStart", "entrypoint", "kind")
sys.stdout.buffer.write(("\t".join(f(d.get(k)) for k in keys) + "\n").encode("utf-8", "replace"))
' "$2"
  fi
}

# __sessions_scan: <pid> <sessionId> <status> <waitingFor> <name> <nameSource> <cwd>, tab separated,
# for every live interactive CLI session. An empty field is "-", because IFS=$'\t' read merges two
# tabs in a row. A file that does not parse is read once more (Claude Code may be writing it), then
# skipped. 0 and nothing when the directory or a parser is missing.
__sessions_scan() {
  local dir f base n py='' line try pid sid status waiting_for name name_source cwd proc_start entrypoint kind
  dir="${SMART_COMPACT_SESSIONS_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/sessions}"
  [ -d "$dir" ] && [ -r "$dir" ] && [ -x "$dir" ] || return 0
  py="$(__json_parser)" || return 0
  for f in "$dir"/*.json; do
    base="${f##*/}"
    n="${base%.json}"
    case "$n" in ''|*[!0-9]*) continue ;; esac
    [ -f "$f" ] && [ -r "$f" ] || continue
    line=''
    for try in 1 2; do
      line="$(__session_parse "$py" "$f" 2>/dev/null)" && [ -n "$line" ] && break
      line=''
      [ "$try" = 1 ] && { sleep 0.1 2>/dev/null || true; }
    done
    [ -n "$line" ] || continue
    IFS=$'\t' read -r pid sid status waiting_for name name_source cwd proc_start entrypoint kind <<< "$line"
    [ "$entrypoint" = cli ] || continue
    [ "$kind" = - ] || [ "$kind" = interactive ] || continue
    __session_alive "$pid" "$proc_start" || continue
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pid" "$sid" "$status" "$waiting_for" "$name" "$name_source" "$cwd"
  done
  return 0
}

# __session_need <status> <context> <hot_until> <mux> <now>: "yes" when the session would have to
# compact before a switch, else "no <reason>", checked in this order. An empty context counts as
# reached, as in __context_ready. Callers test only `yes` against `no *`: the reason is text for a
# person and can change (smart-compact status judges the reasons of its note on its own).
__session_need() {
  local status="${1:-}" ctx="${2:-}" hot="${3:-}" mux="${4:-}" now="${5:-0}"
  case "$now" in ''|*[!0-9]*) now=0 ;; esac
  case "$status" in busy|waiting|idle|shell) ;; *) printf 'no status %s\n' "$status"; return 0 ;; esac
  [ -n "$mux" ] || { printf 'no no tmux\n'; return 0; }
  case "$ctx" in
    ''|*[!0-9]*) ;;
    *) if [ "${#ctx}" -le 15 ] && [ "$ctx" -lt "$SMART_COMPACT_MIN_CONTEXT" ]; then
         printf 'no context %s < %s\n' "$ctx" "$SMART_COMPACT_MIN_CONTEXT"; return 0
       fi ;;
  esac
  # (whatever the status: a busy or waiting session with a cold cache pays the full read after a switch anyway)
  case "$hot" in ''|*[!0-9]*) hot=0 ;; esac
  if [ "$hot" -le "$now" ]; then printf 'no cache cold\n'; return 0; fi
  printf 'yes\n'
}

# __session_mux <transcript_path> <sessionId>: the send target recorded in that session's state,
# nothing when none or when it is not tmux (a state written before smart compact dropped screen can
# still hold `screen …`). Read in a subshell, because a calling hook may hold its own state in SC_*.
__session_mux() {
  local dir
  dir="$(__session_dir "${1:-}" "${2:-}")"
  [ -n "$dir" ] || return 0
  ( __state_read "$dir"; case "$SC_mux" in "tmux "*) printf '%s' "$SC_mux" ;; esac )
}

# __session_project <cwd>: the last part of the directory, or `-`. Forks nothing.
__session_project() {
  local c="${1:--}"
  while [ "${#c}" -gt 1 ] && [ "${c%/}" != "$c" ]; do c="${c%/}"; done
  case "$c" in /) printf '/' ;; *) printf '%s' "${c##*/}" ;; esac
}

# __session_roll <pid> <sessionId> <status> <now>: "<transcript> <context> <hot_until> <mux> <need>", tab
# separated, "-" for empty. <pid> is not read: it lets a caller pass a __sessions_scan line as it comes.
__session_roll() {
  local sid="${2:-}" status="${3:-}" now="${4:-0}" transcript ctx hot mux need
  transcript="$(__session_transcript "$sid")"
  if [ -z "$transcript" ]; then
    printf -- '-\t-\t0\t-\tno no transcript\n'
    return 0
  fi
  ctx="$(__context_tokens "$transcript")"
  hot="$(__cache_hot_until "$transcript" "$sid")"
  mux="$(__session_mux "$transcript" "$sid")"
  need="$(__session_need "$status" "$ctx" "$hot" "$mux" "$now")"
  printf '%s\t%s\t%s\t%s\t%s\n' "$transcript" "${ctx:--}" "$hot" "${mux:--}" "$need"
}

# ---- the round board ----
# The format and the lock rules are in docs/smart-compact.md. A file with no valid `started` line
# reads as no board, but is not deleted: whoever writes next rewrites it whole. Its lock has its own
# fd variable, so it never clashes with __lock.
SMART_COMPACT_SELF="${SMART_COMPACT_SELF:-}"
__ROUND_LOCK_FD=''

__round_lock() {
  local __fd file
  file="$(__round_file).lock"
  mkdir -p "${file%/*}" 2>/dev/null || return 1
  { exec {__fd}>>"$file"; } 2>/dev/null || return 1
  if ! flock "$__fd"; then exec {__fd}>&-; return 1; fi
  __ROUND_LOCK_FD="$__fd"
}

__round_unlock() {
  local __fd="${__ROUND_LOCK_FD:-}"
  [ -n "$__fd" ] || return 0
  flock -u "$__fd" 2>/dev/null
  exec {__fd}>&-
  __ROUND_LOCK_FD=''
  return 0
}

# __round_mark_of <sessionId>: `<state> <epoch>` of that session in RB_sessions, or nothing. Always 0.
__round_mark_of() {
  local s st e out=''
  while read -r s st e; do
    [ "$s" = "$1" ] && out="$st $e"
  done <<< "$RB_sessions"
  [ -z "$out" ] || printf '%s' "$out"
  return 0
}

# __round_write: writes RB_* back (temp file, then mv). The caller holds the lock. 1 when it could not.
__round_write() {
  local file tmp s st e
  file="$(__round_file)"
  # (mv would move the temp file into a directory that is in the way and report success)
  [ ! -d "$file" ] || return 1
  mkdir -p "${file%/*}" 2>/dev/null || return 1
  tmp="$(mktemp "$file.XXXXXX" 2>/dev/null)" || return 1
  {
    printf 'started %s\n' "$RB_started"
    [ -z "$RB_gen" ] || printf 'gen %s\n' "$RB_gen"
    [ -z "$RB_failed" ] || printf 'failed %s\n' "$RB_failed"
    [ -z "$RB_switching_sid" ] || printf 'switching %s %s\n' "$RB_switching_sid" "$RB_switching_at"
    [ "$RB_checked" = 0 ] || printf 'checked %s\n' "$RB_checked"
    [ "$RB_forced" = 0 ] || printf 'forced %s\n' "$RB_forced"
    while read -r s st e; do
      [ -z "$s" ] || printf 'session %s %s %s\n' "$s" "$st" "$e"
    done <<< "$RB_sessions"
  } > "$tmp" 2>/dev/null && mv -f "$tmp" "$file" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
}

# __round_newgen: RB_gen and RB_id, a name no other board has, even one made in the same second.
__round_newgen() {
  RB_gen="$$-$RANDOM$RANDOM-${EPOCHREALTIME:-$SECONDS}"
  RB_gen="${RB_gen//[^A-Za-z0-9._-]/}"
  RB_id="$RB_gen"
}

# __round_start <now> [<seen id> [<seen ended> [<forced>]]]: under the lock, creates the board when there
# is none. 0 when a board exists afterwards, 1 when it could not be made. 2 when the round the caller saw
# is over: that board is gone or replaced, or the ended marker changed (which also catches a round made
# and deleted with no board at either end); nothing is made then. <forced> 1 (the gate's own question
# said switch) sets the board's `forced` to <now> unless it has one.
__round_start() {
  local rc=0
  __round_lock || return 1
  __round_read
  if { [ -n "${2:-}" ] && { [ "$RB_exists" = 0 ] || [ "$RB_id" != "$2" ]; }; } \
      || { [ "$#" -ge 3 ] && [ "$(__round_ended_read)" != "$3" ]; }; then
    rc=2
  elif [ "$RB_exists" = 0 ]; then
    RB_started="${1:-0}"
    __round_newgen
    [ "${4:-0}" != 1 ] || RB_forced="${1:-0}"
    __round_write || rc=1
  elif [ "${4:-0}" = 1 ] && [ "$RB_forced" = 0 ]; then
    RB_forced="${1:-0}"
    __round_write || rc=1
  fi
  __round_unlock
  return "$rc"
}

# __round_mark <sessionId> <state> <now>: under the lock, only when the board exists. A session id
# that is empty or has a space is not written.
__round_mark() {
  local sid="${1:-}"
  case "$sid" in ''|*[[:space:]]*) return 0 ;; esac
  __round_lock || return 0
  __round_read
  if [ "$RB_exists" = 1 ]; then
    __round_put "$sid" "$2" "${3:-0}"
    __round_write || true
  fi
  __round_unlock
  return 0
}

# __round_list_clear: deletes every list file. Called wherever the board is deleted.
__round_list_clear() { rm -f "$(__tmp_dir)"/smart-compact-round-list.* 2>/dev/null; return 0; }

# __round_list_drop: deletes this session's own list file, wherever it leaves the wait the file
# describes (a gate told to stop, the flows' signal handlers). Never fails.
__round_list_drop() {
  local file
  file="$(__round_list_file "${SMART_COMPACT_SELF:-}")" || return 0
  rm -f "$file" 2>/dev/null
  return 0
}

# __round_list_write <id> <now> <detail>: writes this session's list file, or deletes it when <detail>
# is empty. Never fails.
__round_list_write() {
  local file tmp
  file="$(__round_list_file "${SMART_COMPACT_SELF:-}")" || return 0
  if [ -z "${3:-}" ]; then rm -f "$file" 2>/dev/null; return 0; fi
  # (mv would move the temp file into a directory that is in the way and report success)
  [ ! -d "$file" ] || return 0
  mkdir -p "${file%/*}" 2>/dev/null || return 0
  # (0600 by mktemp: the file holds session ids, names and dialog reasons)
  tmp="$(mktemp "$file.XXXXXX" 2>/dev/null)" || return 0
  { printf '%s %s\n%s\n' "${2:-0}" "${1:-}" "$3" > "$tmp" && mv -f "$tmp" "$file"; } 2>/dev/null \
    || rm -f "$tmp" 2>/dev/null
  return 0
}

# The ended marker gets a new value each time a board is deleted: a round made and deleted while a gate
# waits for the helper leaves no board at either end, and only the marker tells.
__round_ended_file() { printf '%s/smart-compact-round.ended' "$(__tmp_dir)"; }

__round_ended_read() {
  local m=''
  { read -r m < "$(__round_ended_file)"; } 2>/dev/null || true
  printf '%s' "$m"
}

# __round_delete: deletes the board and the list files after a new ended marker (one that cannot be
# written does not stop the delete). The caller holds the lock. Every delete goes through here.
__round_delete() {
  local f tmp
  f="$(__round_ended_file)"
  if [ ! -d "$f" ] && tmp="$(mktemp "$f.XXXXXX" 2>/dev/null)"; then
    { printf '%s\n' "$$-$RANDOM$RANDOM-${EPOCHREALTIME:-$SECONDS}" > "$tmp" && mv -f "$tmp" "$f"; } 2>/dev/null || rm -f "$tmp" 2>/dev/null
  fi
  rm -f "$(__round_file)" 2>/dev/null
  __round_list_clear
}

__round_clear() {
  __round_lock || return 1
  __round_delete
  __round_unlock
}

# __round_self: this process on the board: SMART_COMPACT_SELF, or gate-<pid> when there is none or it
# has a space, which the board cannot hold.
__round_self() {
  local me="${SMART_COMPACT_SELF:-}"
  case "$me" in ''|*[[:space:]]*) me="gate-$$" ;; esac
  printf '%s' "$me"
}

# __round_token: a claim's holder, `<sid>:<pid>`: two gate processes of one session are two holders.
__round_token() { printf '%s:%s' "$(__round_self)" "$$"; }

# __round_skip <sessionId> <now>: under the lock, marks it `skipped` unless it is `compacting` or
# `compacted`. Only when the board exists.
__round_skip() {
  local sid="${1:-}" cur=''
  case "$sid" in ''|*[[:space:]]*) return 0 ;; esac
  __round_lock || return 0
  __round_read
  if [ "$RB_exists" = 1 ]; then
    cur="$(__round_mark_of "$sid")"
    case "${cur%% *}" in
      compacting|compacted) ;;
      *) __round_put "$sid" skipped "${2:-0}"; __round_write || true ;;
    esac
  fi
  __round_unlock
  return 0
}

# __round_clear_if <id> <sessionId>: under the lock, deletes the board only when it is still round <id>
# and no other session holds an unexpired claim. 0 when it is gone afterwards. A clear after a helper
# call uses this, because a newer round may have replaced the board meanwhile.
__round_clear_if() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS rc=0 now
  now=$(date +%s)
  __round_lock || return 1
  __round_read
  if [ "$RB_exists" = 1 ]; then
    if [ "$RB_id" != "$1" ]; then
      rc=1
    elif [ -n "$RB_switching_sid" ] && [ "$RB_switching_sid" != "$2" ] \
        && [ $(( now - RB_switching_at )) -lt "$SMART_COMPACT_SWITCH_CLAIM_TTL_SEC" ]; then
      rc=1
    else
      __round_delete
    fi
  fi
  __round_unlock
  return "$rc"
}

# The dissolved marker names the last round that ended with no switch because only sessions that wait
# for the user were left (__round_dissolve): a planned gate that waited for that round must not ask
# again and make a new board, since the planned query still says switch.
__round_dissolved_file() { printf '%s/smart-compact-round.dissolved' "$(__tmp_dir)"; }

__round_dissolved_read() {
  local m=''
  { read -r m < "$(__round_dissolved_file)"; } 2>/dev/null || true
  printf '%s' "$m"
}

# __round_dissolve <id> <sessions> <token>: under the lock, ends round <id> with no switch, only while the
# board is still that round, its session lines are still <sessions> (what the caller decided on) and no
# other holder has an unexpired claim. The marker is written before the delete, so a reader that finds
# the board gone finds the marker too; no marker, no delete. 0 when the board is gone afterwards.
__round_dissolve() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  local rc=1 now f tmp
  now=$(date +%s)
  __round_lock || return 1
  __round_read
  if [ "$RB_exists" = 1 ] && [ "$RB_id" = "${1:-}" ] && [ "$RB_sessions" = "${2:-}" ] \
      && { [ -z "$RB_switching_sid" ] || [ "$RB_switching_sid" = "${3:-}" ] \
        || [ $(( now - RB_switching_at )) -ge "$SMART_COMPACT_SWITCH_CLAIM_TTL_SEC" ]; }; then
    f="$(__round_dissolved_file)"
    if [ ! -d "$f" ] && tmp="$(mktemp "$f.XXXXXX" 2>/dev/null)"; then
      if { printf '%s\n' "$RB_id" > "$tmp" && mv -f "$tmp" "$f"; } 2>/dev/null; then
        __round_delete
        rc=0
      else
        rm -f "$tmp" 2>/dev/null
      fi
    fi
  fi
  __round_unlock
  return "$rc"
}

# __round_leave <sessionId> <id> [<state>]: under the lock, only while the board is still round <id>, takes
# that session's line off (its gate was told to stop), with <state> only when the line is in that state,
# and deletes the board when nothing is left of it (no line, no unexpired claim). Always 0.
__round_leave() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  local sid="${1:-}" only="${3:-}" s st e keep='' now cur
  now=$(date +%s)
  __round_lock || return 0
  __round_read
  cur="$(__round_mark_of "$sid")"
  if [ "$RB_exists" = 1 ] && [ "$RB_id" = "${2:-}" ] && { [ -z "$only" ] || [ "${cur%% *}" = "$only" ]; }; then
    while read -r s st e; do
      [ -n "$s" ] && [ "$s" != "$sid" ] && keep+="$s $st $e"$'\n'
    done <<< "$RB_sessions"
    RB_sessions="${keep%$'\n'}"
    if [ -z "$RB_sessions" ] \
        && { [ -z "$RB_switching_sid" ] || [ $(( now - RB_switching_at )) -ge "$SMART_COMPACT_SWITCH_CLAIM_TTL_SEC" ]; }; then
      __round_delete
    else
      __round_write || true
    fi
  fi
  __round_unlock
  return 0
}

# __round_turn <sessionId> <id> <from> <to> <now>: under the lock, only while the board is still round <id>
# and that session's line is <from>, makes it <to> at <now>. Always 0.
__round_turn() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  local cur
  __round_lock || return 0
  __round_read
  cur="$(__round_mark_of "${1:-}")"
  if [ "$RB_exists" = 1 ] && [ "$RB_id" = "${2:-}" ] && [ "${cur%% *}" = "${3:-}" ]; then
    __round_put "$1" "$4" "${5:-0}"
    __round_write || true
  fi
  __round_unlock
  return 0
}

# __round_refresh <token> <now>: under the lock, renews that holder's claim. 1 when the claim is not its
# own, or another session is `compacting`, or anything failed: the caller must not switch then. The
# last locked check before `cswap switch`.
__round_refresh() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  local rc=1 s st e
  __round_lock || return 1
  __round_read
  if [ "$RB_exists" = 1 ] && [ "$RB_switching_sid" = "$1" ]; then
    rc=0
    while read -r s st e; do
      [ "$st" = compacting ] && [ -n "$s" ] && [ "$s" != "${1%:*}" ] || continue
      [ $(( $2 - e )) -lt "$SMART_COMPACT_COMPACT_TTL_SEC" ] && rc=1
    done <<< "$RB_sessions"
    if [ "$rc" = 0 ]; then
      RB_switching_at="$2"
      __round_write || rc=1
    fi
  fi
  __round_unlock
  return "$rc"
}

# __round_is <id>: 0 when the board exists and is round <id>. No lock; the caller's RB_* stay.
__round_is() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  __round_read
  [ "$RB_exists" = 1 ] && [ -n "${1:-}" ] && [ "$RB_id" = "$1" ]
}

__round_exists() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  __round_read
  [ "$RB_exists" = 1 ]
}

# __round_check_due <now>: whether this gate should ask the helper's `planned` query now. Every hook
# event of every session asks while a round is on and a gate is one process per event, so the time
# of the last question lives on the board (`checked`) and the machine asks at most once per
# SMART_COMPACT_ROUND_ASK_SEC. A stamp in the future (the clock stepped back) counts as due. 0: this
# call asks, and __CHECKED_ID/__CHECKED_ENDED name the board it stamped and the ended marker under the
# same lock, because another round may have replaced the board the caller read. The caller's RB_* stay.
__CHECKED_ID='' __CHECKED_ENDED=''

__round_check_due() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  local rc=1
  __round_lock || return 1
  __round_read
  if [ "$RB_exists" = 1 ] && { [ "$RB_checked" -gt "${1:-0}" ] \
      || [ $(( ${1:-0} - RB_checked )) -ge "$SMART_COMPACT_ROUND_ASK_SEC" ]; }; then
    RB_checked="${1:-0}"
    if __round_write; then rc=0; __CHECKED_ID="$RB_id" __CHECKED_ENDED="$(__round_ended_read)"; fi
  fi
  __round_unlock
  return "$rc"
}

# __round_claim <token> <now> [<id>]: under the lock, takes the right to switch: 0. Not taken: 1 when the
# board is gone or not round <id>, 2 when another holder has an unexpired claim or another session is
# `compacting`, 3 when the lock or the write failed. A claim older than the TTL is its owner's death
# and is taken over. The board stays in RB_*, which the caller looks at next and declares local.
__round_claim() {
  local me="$1" now="$2" rc=0 s st e
  __round_lock || return 3
  __round_read
  if [ "$RB_exists" = 0 ] || { [ -n "${3:-}" ] && [ "$RB_id" != "$3" ]; }; then
    rc=1
  elif [ -n "$RB_switching_sid" ] && [ "$RB_switching_sid" != "$me" ] \
      && [ $(( now - RB_switching_at )) -lt "$SMART_COMPACT_SWITCH_CLAIM_TTL_SEC" ]; then
    rc=2
  else
    while read -r s st e; do
      [ "$st" = compacting ] && [ -n "$s" ] && [ "$s" != "${me%:*}" ] || continue
      [ $(( now - e )) -lt "$SMART_COMPACT_COMPACT_TTL_SEC" ] && rc=2
    done <<< "$RB_sessions"
    if [ "$rc" = 0 ]; then
      RB_switching_sid="$me" RB_switching_at="$now"
      __round_write || rc=3
    fi
  fi
  __round_unlock
  return "$rc"
}

# __round_release <sessionId> [<account>]: under the lock, gives the claim back (only that session's) and
# adds <account> to the failed list. The board stays.
__round_release() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  __round_lock || return 1
  __round_read
  if [ "$RB_exists" = 1 ]; then
    [ -z "${2:-}" ] || __failed_has "$RB_failed" "$2" || __failed_add RB_failed "$2"
    if [ "$RB_switching_sid" = "$1" ]; then RB_switching_sid='' RB_switching_at=0; fi
    __round_write || true
  fi
  __round_unlock
  return 0
}

# __round_waiting_detail <now>: <sessionId> TAB <project> TAB <name> TAB <status> TAB <waitingFor>, one
# line per session the round still waits for (who that is: docs/smart-compact.md). The name only when
# the user gave it. A `compacting` session the roll call does not list has `-` and `compacting`. No
# lock, because the roll call reads transcripts; the caller's RB_* stay. The gate takes its count and
# its list file from one run, so the two cannot disagree.
__round_waiting_detail() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local now="${1:-0}" $__RB_VARS
  local scan pid sid status waiting_for name name_source cwd s st e state roll transcript ctx hot mux need seen=$'\n' self project rstatus rwaiting_for rname
  self="$(__round_self)"
  case "$now" in ''|*[!0-9]*) now=0 ;; esac
  __round_read
  scan="$(__sessions_scan 2>/dev/null)"
  while read -r s st e; do
    [ "$st" = compacting ] && [ "$s" != "$self" ] || continue
    # (a stamp later than now gives a negative age, which is below the limit: fresh)
    if [ $(( now - e )) -lt "$SMART_COMPACT_COMPACT_TTL_SEC" ]; then
      rstatus=compacting rwaiting_for=- rname=- project=-
      if [ -n "$scan" ]; then
        while IFS=$'\t' read -r pid sid status waiting_for name name_source cwd <&3; do
          [ "$sid" = "$s" ] || continue
          rstatus="$status" rwaiting_for="$waiting_for" rname="$name" project="$(__session_project "$cwd")"
          [ "$name_source" = user ] || rname=-
          break
        done 3<<< "$scan"
      fi
      printf '%s\t%s\t%s\t%s\t%s\n' "$s" "$project" "$rname" "$rstatus" "$rwaiting_for"
      seen+="$s"$'\n'
    fi
  done <<< "$RB_sessions"
  [ -n "$scan" ] || return 0
  while IFS=$'\t' read -r pid sid status waiting_for name name_source cwd <&3; do
    [ -n "$sid" ] || continue
    [ "$sid" != "$self" ] || continue
    case "$seen" in *$'\n'"$sid"$'\n'*) continue ;; esac
    state="$(__round_mark_of "$sid")"
    case "${state%% *}" in compacted|exempt|skipped) continue ;; esac
    roll="$(__session_roll "$pid" "$sid" "$status" "$now" </dev/null 2>/dev/null)"
    IFS=$'\t' read -r transcript ctx hot mux need <<< "$roll"
    # (a session that skipped this window is not waited for, whoever started the round)
    [ "$need" != yes ] || ! __session_skips "$(__session_dir "$transcript" "$sid")" || continue
    case "$need" in
      yes)
        [ "$name_source" = user ] || name=-
        printf '%s\t%s\t%s\t%s\t%s\n' "$sid" "$(__session_project "$cwd")" "$name" "$status" "$waiting_for" ;;
    esac
  done 3<<< "$scan"
  return 0
}

# __round_nudge_open <sessionId> <now>: 0 when nothing on the board (the caller's RB_sessions) rules out
# typing /compact into that session: no line, an unanswered `sent` past SMART_COMPACT_SENT_TTL_SEC, or
# a `compacting` past SMART_COMPACT_COMPACT_TTL_SEC. A stamp in the future counts as fresh.
__round_nudge_open() {
  local st e
  read -r st e <<< "$(__round_mark_of "$1")"
  case "$st" in
    '') ;;
    sent) [ $(( $2 - e )) -ge "$SMART_COMPACT_SENT_TTL_SEC" ] || return 1 ;;
    compacting) [ $(( $2 - e )) -ge "$SMART_COMPACT_COMPACT_TTL_SEC" ] || return 1 ;;
    *) return 1 ;;
  esac
  return 0
}

# __round_nudge_held <now> <detail> <scan> <self>: 0 while a busy session the round waits for (or this
# one) has not started compacting. A session at a dialog or one that waits for the user does not hold
# back: none of them compacts by itself, so the idle ones would wait until their cache is nearly cold.
__round_nudge_held() {
  local now="${1:-0}" sid status st e
  while IFS=$'\t' read -r sid _ _ status _; do
    [ -n "$sid" ] && [ "$status" = busy ] || continue
    read -r st e <<< "$(__round_mark_of "$sid")"
    if [ "$st" = compacting ] && [ $(( now - e )) -lt "$SMART_COMPACT_COMPACT_TTL_SEC" ]; then continue; fi
    ! __round_waits_user "$sid" </dev/null 2>/dev/null || continue
    return 0
  done <<< "${2:-}"
  __round_self_working "$now" "${3:-}" "${4:-}"
}

# __round_self_working <now> <scan> <self>: 0 while that session (the caller's own, which the list never
# names) still has to compact and works by itself: no mark on the board (the caller's RB_sessions) or only
# `sent`, busy, needed by the roll call, not waiting for the user.
__round_self_working() {
  local now="${1:-0}" st e pid ssid sstatus roll transcript ctx hot mux need
  read -r st e <<< "$(__round_mark_of "${3:-}")"
  case "$st" in ''|sent) ;; *) return 1 ;; esac
  while IFS=$'\t' read -r pid ssid sstatus _; do
    [ "$ssid" = "${3:-}" ] && [ "$sstatus" = busy ] || continue
    roll="$(__session_roll "$pid" "$ssid" "$sstatus" "$now" </dev/null 2>/dev/null)"
    IFS=$'\t' read -r transcript ctx hot mux need <<< "$roll"
    [ "$need" = yes ] || return 1
    ! __round_waits_user "$ssid" </dev/null 2>/dev/null || return 1
    return 0
  done <<< "${2:-}"
  return 1
}

# __round_reset_dissolve <id> <now> <token>: for a gate that found the account usable while planned still
# says switch. Round <id> ends with no switch (__round_dissolve) when it is forced and every session it
# still waits for waits for the user (at a dialog, or __round_waits_user), none of them `compacting` on the
# board, and this gate's own session does not work by itself. 0: ended. 1: it goes on, and __ROUND_DETAIL
# holds the list that was looked at. 2: the board is gone or changed meanwhile.
__ROUND_DETAIL=''

__round_reset_dissolve() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  local now="${2:-0}" snap sid status st e
  __ROUND_DETAIL=''
  __round_read
  [ "$RB_exists" = 1 ] && [ "$RB_id" = "${1:-}" ] || return 2
  snap="$RB_sessions"
  __ROUND_DETAIL="$(__round_waiting_detail "$now")"
  [ "$RB_forced" != 0 ] && [ -n "$__ROUND_DETAIL" ] || return 1
  while IFS=$'\t' read -r sid _ _ status _; do
    [ -n "$sid" ] || continue
    read -r st e <<< "$(__round_mark_of "$sid")"
    if [ "$st" = compacting ] && [ $(( now - e )) -lt "$SMART_COMPACT_COMPACT_TTL_SEC" ]; then return 1; fi
    [ "$status" = waiting ] || __round_waits_user "$sid" </dev/null 2>/dev/null || return 1
  done <<< "$__ROUND_DETAIL"
  ! __round_self_working "$now" "$(__sessions_scan 2>/dev/null)" "$(__round_self)" || return 1
  __round_dissolve "$1" "$snap" "${3:-}" || return 2
}

# __round_waits_user <sessionId>: 0 when that session waits for the user and will not compact by itself:
# paused, or standby or armed with a pause flag.
__round_waits_user() {
  local transcript dir ph kind
  transcript="$(__session_transcript "${1:-}")"
  [ -n "$transcript" ] || return 1
  dir="$(__session_dir "$transcript" "$1")"
  [ -n "$dir" ] || return 1
  read -r ph kind <<< "$(__state_read "$dir"; printf '%s %s' "$SC_phase" "${SC_kind:--}")"
  case "$ph:$kind" in
    paused:*) return 0 ;;
    standby:*|armed:*) __session_pause_flag "$dir" ;;
    *) return 1 ;;
  esac
}

# __round_nudge_unclaim <sessionId> <now> <rc> <prev> <id>: after a claimed nudge that could not be sent,
# rc 1 marks the session skipped, any other puts back <prev>, so the next lap tries again. Only while
# the board is round <id> and holds that very claim. 1 when the board is gone or replaced.
__round_nudge_unclaim() {
  local out='' s st e try
  # (a lock failure is a passing one, and giving up leaves the claim standing for SENT_TTL)
  for try in 1 2 3 4 5; do
    __round_lock && break
    [ "$try" -lt 5 ] || return 0
    sleep 0.2
  done
  __round_read
  if [ "$RB_exists" = 1 ] && [ -n "$5" ] && [ "$RB_id" != "$5" ]; then RB_exists=0; fi
  if [ "$RB_exists" = 1 ] && [ "$(__round_mark_of "$1")" = "sent $2" ]; then
    if [ "$3" = 1 ]; then
      __round_put "$1" skipped "$2"
    elif [ -n "$4" ]; then
      __round_put "$1" "${4% *}" "${4##* }"
    else
      while read -r s st e; do
        [ -n "$s" ] && [ "$s" != "$1" ] && out+="$s $st $e"$'\n'
      done <<< "$RB_sessions"
      RB_sessions="${out%$'\n'}"
    fi
    __round_write || true
  fi
  __round_unlock
  [ "$RB_exists" = 1 ]
}

# __round_nudge <now> [<detail> [<id>]]: types `/compact <SMART_COMPACT_NUDGE_COMPACT_TEXT>` into every
# session that has to compact before the switch but will not by itself (who is picked and how a draft
# is handled: docs/smart-compact.md). <detail> is the list the caller has just counted; <id> the round
# its answer belongs to, and another board ends the loop.
# The box is looked at outside the board's lock, because __mux_inputbox_state sleeps; a draft typed
# after the look is the price. Under the lock the board is read again, so two waiters that picked the
# same session send once. `sent` goes on the board only after the key went through, so a failed one
# is tried again next lap. A draft is the exception: moving it aside waits for the box, which may not
# happen under the lock, so `sent` goes on first as a claim. Always 0, prints nothing.
__round_nudge() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local now="${1:-0}" $__RB_VARS
  local self scan pid sid status waiting_for name name_source cwd roll transcript ctx hot mux need ph dir box i want got act ok claimed prev rc claim_id at
  local detail="${2:-}" have_detail=0 held='' want_id="${3:-}"
  local BOX_PLAN BOX_DRAFT_ROWS BOX_DRAFT_READABLE
  # (another session's box: tmux's copy mode is left only once its user is idle, timed in that session's
  # directory, set for each candidate, so whichever gate looks next goes on with the same timer)
  local BOX_LEAVE_COPY_MODE=idle BOX_COPY_MODE_DIR=''
  local -a pick_sid=() pick_mux=() pick_dir=() pick_pid=() mw=()
  [ "$#" -lt 2 ] || have_detail=1
  want="$(printf '%s' "/compact $SMART_COMPACT_NUDGE_COMPACT_TEXT" | LC_ALL=C tr -d ' \t\r\n')"
  case "$now" in ''|*[!0-9]*) now=0 ;; esac
  __round_read
  [ "$RB_exists" = 1 ] || return 0
  [ -z "$want_id" ] || [ "$RB_id" = "$want_id" ] || return 0
  self="$(__round_self)"
  scan="$(__sessions_scan 2>/dev/null)"
  [ -n "$scan" ] || return 0
  while IFS=$'\t' read -r pid sid status waiting_for name name_source cwd <&3; do
    case "$sid" in ''|*[[:space:]]*) continue ;; esac
    [ "$sid" != "$self" ] || continue
    case "$status" in idle|shell) ;; *) continue ;; esac
    __round_nudge_open "$sid" "$now" || continue
    roll="$(__session_roll "$pid" "$sid" "$status" "$now" </dev/null 2>/dev/null)"
    IFS=$'\t' read -r transcript ctx hot mux need <<< "$roll"
    [ "$need" = yes ] || continue
    dir="$(__session_dir "$transcript" "$sid")"
    [ -n "$dir" ] || continue
    ! __session_skips "$dir" || continue
    ph="$(__phase_display "$dir" "$now" </dev/null 2>/dev/null)"
    case "$ph" in standby|armed) ;; *) continue ;; esac
    ! __session_pause_flag "$dir" </dev/null 2>/dev/null || continue
    # (a draft is being sent into it: an earlier nudge whose claim has run out, or its own flow)
    ! __round_nudge_sending "$dir" || continue
    # (a cache that is nearly cold cannot wait; any other waits for the busy sessions, worked out once)
    if ! __cache_nearly_cold "$hot" "$now"; then
      if [ -z "$held" ]; then
        [ "$have_detail" = 1 ] || detail="$(__round_waiting_detail "$now" </dev/null 2>/dev/null)"
        held=0
        __round_nudge_held "$now" "$detail" "$scan" "$self" && held=1
      fi
      [ "$held" = 0 ] || continue
    fi
    pick_sid+=("$sid") pick_mux+=("$mux") pick_dir+=("$dir") pick_pid+=("$pid")
  done 3<<< "$scan"
  for i in "${!pick_sid[@]}"; do
    sid="${pick_sid[i]}" BOX_COPY_MODE_DIR="${pick_dir[i]}"
    read -ra mw <<< "${pick_mux[i]}"
    box="$(__mux_inputbox_state "${mw[@]}" </dev/null 2>/dev/null)"
    act=type
    case "$box" in
      empty|placeholder) ;;
      draft)
        if [ "${mw[0]}" = tmux ] && got="$(__mux_box_text "${mw[1]}" "${mw[2]}" </dev/null 2>/dev/null)" \
            && [ "$got" = "$want" ]; then
          act=cr
        else
          # (anything the look cannot decide now waits for the next lap, nothing sent or marked)
          __box_look "${mw[@]}" </dev/null >/dev/null 2>&1 || continue
          case "$BOX_PLAN" in
            none) ;;
            stash|send) act="$BOX_PLAN" ;;
            *) continue ;;
          esac
        fi ;;
      *) continue ;;
    esac
    __round_lock || return 0
    __round_read
    # (a board that another round has replaced since is not the round this nudge is for: it ends the loop like a board
    # that is gone)
    if [ "$RB_exists" = 1 ] && [ -n "$want_id" ] && [ "$RB_id" != "$want_id" ]; then RB_exists=0; fi
    claimed=0
    # (a skip the session recorded since the pick, /smart-compact-skip, or a pause flag: nothing sent, nothing recorded)
    if [ "$RB_exists" = 1 ] && __round_nudge_open "$sid" "$now" && ! __session_skips "${pick_dir[i]}" \
        && ! __session_pause_flag "${pick_dir[i]}"; then
      ok=1
      case "$act" in
        cr)
          if __mux_cr "${mw[@]}" </dev/null >/dev/null 2>&1; then
            __round_put "$sid" sent "$now"
          else
            ok=0
          fi ;;
        stash|send)
          # (claimed with `sent` under the lock, so a second waiter sends no key of its own; the keys go out
          # after the lock is released, because waiting for the box to empty sleeps)
          # (stamped now, not with the lap's <now>: the claim's SMART_COMPACT_SENT_TTL_SEC runs from here)
          prev="$(__round_mark_of "$sid")" claim_id="$RB_id" at="$(date +%s)"
          __round_put "$sid" sent "$at"
          claimed=1 ;;
        *)
          if SMART_COMPACT_TYPED_WAIT_SEC="$SMART_COMPACT_NUDGE_TYPED_WAIT_SEC" \
              __mux_send "${mw[@]}" "/compact $SMART_COMPACT_NUDGE_COMPACT_TEXT" </dev/null >/dev/null 2>&1; then
            __round_put "$sid" sent "$now"
          else
            ok=0
          fi ;;
      esac
      [ "$ok" = 0 ] || __round_write || claimed=0
    fi
    __round_unlock
    [ "$RB_exists" = 1 ] || return 0
    [ "$claimed" = 1 ] || continue
    # (in a process of its own, so a signal that ends this gate does not stop it halfway, with /compact typed, and
    # the gate does not wait for the box meanwhile: its pid file keeps other gates off this session once the claim
    # has run out)
    __round_nudge_spawn "$sid" "$at" "$prev" "$claim_id" "${pick_dir[i]}" "${pick_pid[i]}" "$act" "${mw[@]}"
  done
  return 0
}

# How long a nudge's /compact waits for the box to show it before its CR (__box_shows). Short, because a
# nudge that gave up is finished by a later lap (it finds exactly that /compact in the box and sends only the
# CR), and the typed one waits under the round lock.
SMART_COMPACT_NUDGE_TYPED_WAIT_SEC="${SMART_COMPACT_NUDGE_TYPED_WAIT_SEC:-3}"

# The control side's wait when a nudge sends a draft (__send_draft's SMART_COMPACT_SEND_WAIT_SEC), well
# under SMART_COMPACT_SENT_TTL_SEC, so the claim outlives the send. The session's own hook keeps its own
# wait; a send given up early has written the release, which that hook blocks on at once.
SMART_COMPACT_NUDGE_SEND_WAIT_SEC="${SMART_COMPACT_NUDGE_SEND_WAIT_SEC:-20}"

# __round_nudge_sending <session dir>: 0 while a draft is being sent into that session: a nudge's sender
# still runs (its pid file), or a live control process holds the send mark (__send_busy).
__round_nudge_sending() {
  local p st
  # (no start time: the sender had exited before the spawner read it, and a bare pid may be reused)
  { read -r p st < "$1/smart-compact-nudge-send"; } 2>/dev/null && [ -n "$p" ] && [ -n "$st" ] && __pid_alive "$p" "$st" && return 0
  __send_busy "$1"
}

# __round_nudge_spawn <sid> <claim epoch> <prev> <claim id> <dir> <claude pid> <stash|send> <backend words...>:
# __round_nudge_send in a process that outlives the gate, started like __forced_spawn_after's follower:
# its own process group, SIGHUP ignored, none of the hook's file descriptors. Its `<pid> <start>` is in
# <dir>/smart-compact-nudge-send before this returns; it removes the file when it is done.
__round_nudge_spawn() {
  local f="$5/smart-compact-nudge-send"
  ( set -m
    ( trap - EXIT; trap '' HUP; __round_nudge_send "$@" ) </dev/null >/dev/null 2>&1 &
    p=$!
    tmp="$(mktemp "$f.XXXXXX" 2>/dev/null)" && { printf '%s %s\n' "$p" "$(__proc_start "$p")" > "$tmp" && mv -f "$tmp" "$f" || rm -f "$tmp"; }
  ) </dev/null >/dev/null 2>&1
}

# __round_nudge_send <sid> <claim epoch> <prev> <claim id> <dir> <claude pid> <stash|send> <backend words...>: moves the
# session's draft aside the way __box_look decided (BOX_PLAN; BOX_DRAFT_* as the caller had them), then sends /compact,
# only while the board is still round <claim id> (a round that ended meanwhile, say while copy mode held a step, wants no
# compact any more).
# stash: one Ctrl+S and /compact once the box reads empty (as __box_stash_send). 0 and 3 keep the claim and the draft file
# (3: /compact is in the box but its CR did not go through; a lap after SMART_COMPACT_SENT_TTL_SEC sends only the CR, and
# the draft file is for the comparison once the draft comes back). 1 with the box still in copy mode at
# SMART_COMPACT_SEND_COPY_MODE_MAX_SEC (BOX_COPY_GAVE_UP) keeps the draft file, the draft being in the stash (noted in the
# session's restore log); the claim ran out long before, so a later lap looks at the box again and, once the user is
# idle or out of copy mode, types /compact into it, and the compact's follower uses that file. Any other 1 marks the
# session skipped, 2 puts back <prev>. The round over before /compact: the draft goes back into the box with one more
# Ctrl+S when the box still reads empty, else it stays in the stash, noted; the draft file goes either way.
# send: the draft and then /compact (__send_draft, SMART_COMPACT_NUDGE_SEND_WAIT_SEC). 0, 3 and 4 keep the claim (4 noted
# in the session's restore log); 2 (the draft went out, /compact did not, the round over included) keeps it too, so the
# next try waits SMART_COMPACT_SENT_TTL_SEC rather than pressing Enter on a box the user is typing in every lap; 1 puts
# back <prev>. A stamped `mode=send` draft file says a draft was moved aside this round, so a prompt blocked later in a
# box taller than the screen is not resubmitted (the user's stash can come back above it).
__round_nudge_send() {
  local sid="$1" at="$2" prev="$3" cid="$4" dir="$5" cpid="$6" rc BOX_PLAN="$7"
  local BOX_DRAFT_ROWS="${BOX_DRAFT_ROWS:-}" BOX_DRAFT_READABLE="${BOX_DRAFT_READABLE:-0}"
  shift 7
  __NUDGE_PID_FILE="$dir/smart-compact-nudge-send" __NUDGE_BACKEND=("$@") __NUDGE_CID="$cid" __NUDGE_OVER=0 __NUDGE_ALIVE=''
  trap '__round_nudge_term' TERM
  [ "$BOX_PLAN" != send ] || BOX_DRAFT_ROWS='' BOX_DRAFT_READABLE=0
  __box_draft_write "$dir/smart-compact-draft" "$cid" "$at"
  if [ "$BOX_PLAN" = stash ]; then
    if ! __mux_key "$@" C-s; then
      rc=2
    elif ! __box_cleared "$@"; then
      rc=1
    else
      BOX_BEFORE_SUBMIT=__round_nudge_on SMART_COMPACT_TYPED_WAIT_SEC="$SMART_COMPACT_NUDGE_TYPED_WAIT_SEC" \
        __box_submit "/compact $SMART_COMPACT_NUDGE_COMPACT_TEXT" "$@"; rc=$?
      if [ "$rc" = 2 ] && [ "$__NUDGE_OVER" = 1 ]; then
        __round_nudge_unstash "$dir" "$@"
      elif [ "$rc" = 2 ]; then
        __mux_key "$@" C-s
      fi
    fi
    case "$rc" in
      0|3) ;;
      1) if [ "${BOX_COPY_GAVE_UP:-0}" = 1 ]; then
           printf 'smart-compact: a nudge stashed your draft, but the input box stayed in tmux'"'"'s copy mode, so its /compact was not typed; the draft is in the stash: empty the input box, then Ctrl+S\n' \
             >> "$dir/smart-compact-restore.log" 2>/dev/null
         else
           rm -f "$dir/smart-compact-draft"; __round_nudge_unclaim "$sid" "$at" 1 "$prev" "$cid"
         fi ;;
      # (the round over: the draft file stays when the draft may still be in the stash, __round_nudge_unstash)
      2) [ "$__NUDGE_OVER" = 1 ] || { rm -f "$dir/smart-compact-draft"; __round_nudge_unclaim "$sid" "$at" 2 "$prev" "$cid"; } ;;
      *) rm -f "$dir/smart-compact-draft"; __round_nudge_unclaim "$sid" "$at" "$rc" "$prev" "$cid" ;;
    esac
    __round_nudge_sent_done
    return 0
  fi
  SMART_COMPACT_SEND_WAIT_SEC="$SMART_COMPACT_NUDGE_SEND_WAIT_SEC" SEND_DIR="$dir" SEND_ALIVE=__round_nudge_send_alive SEND_BEFORE_CR=__round_nudge_on \
    SEND_TARGET="$cpid $(__proc_start "$cpid")" __send_draft "/compact $SMART_COMPACT_NUDGE_COMPACT_TEXT" "$@"; rc=$?
  case "$rc" in
    4) printf 'smart-compact: a nudge'"'"'s /compact went in, but your stashed draft came back into the input box and could not be stashed again; the draft that was sent is back below it\n' \
         >> "$dir/smart-compact-restore.log" 2>/dev/null ;;
    1) rm -f "$dir/smart-compact-draft"; __round_nudge_unclaim "$sid" "$at" 2 "$prev" "$cid" ;;
    2) rm -f "$dir/smart-compact-draft" ;;
    # (/compact cleared before its Enter because the round was over: the draft is back, nothing to compare)
    3) [ "$__NUDGE_OVER" != 1 ] || rm -f "$dir/smart-compact-draft" ;;
  esac
  __round_nudge_sent_done
}

# __round_nudge_unstash <dir> <backend words...>: the round ended after the sender's Ctrl+S and before /compact. A box
# that reads `empty` (not a placeholder: text of the user's with the cursor at its start reads as one too) gets one more
# Ctrl+S to put the draft back (in an empty box nothing can be stashed over). It counts as back once the box, within 1 s,
# shows no stash hint and holds the draft's rows (BOX_DRAFT_ROWS, whole) row by row, and the draft file goes. Otherwise
# the draft may still be in the stash: its rows, when whole, are kept in a copy, the session's restore log says so and
# how to get it back, and the draft file stays for a later compact's follower. Rows not read whole, or holding a
# placeholder (__rows_have_placeholder), cannot be compared, so then it never counts as back.
__round_nudge_unstash() {
  local dir="$1" got head hint more pasted i f='' tried=0 whole="$BOX_DRAFT_READABLE"
  shift
  # (an image or other placeholder stands for content the rows do not hold: neither compared nor copied)
  ! __rows_have_placeholder "$BOX_DRAFT_ROWS" || whole=0
  if [ "$(__mux_inputbox_state "$@")" = empty ] && __mux_key "$@" C-s; then
    tried=1
    if [ "$whole" = 1 ]; then
      # (back: no stash hint, nothing scrolled out or pasted, and every row as captured, spaces included)
      for ((i = 0; i < 10; i++)); do
        if [ "$(__mux_inputbox_state "$@")" = draft ] && got="$(__mux_box_read "$2" "$3" 2>/dev/null)"; then
          head="${got%%$'\n'*}"
          case "$got" in *$'\n'*) got="${got#*$'\n'}" ;; *) got='' ;; esac
          read -r hint more pasted <<< "$head"
          if [ "$hint" != 1 ] && [ "$more" = 0 ] && [ "$pasted" = 0 ] && [ "$got" = "$BOX_DRAFT_ROWS" ]; then
            rm -f "$dir/smart-compact-draft"; return 0
          fi
        fi
        sleep 0.1
      done
    fi
  fi
  [ "$whole" != 1 ] || f="$(__draft_save "$BOX_DRAFT_ROWS" "$dir")" || f=''
  if [ "$whole" = 1 ]; then
    f="its rows are kept in ${f:-<nowhere: the copy could not be written>}"
  elif __rows_have_placeholder "$BOX_DRAFT_ROWS"; then
    f='it holds a placeholder (an image or a paste), so no copy was kept'
  else
    f='it was not read whole, so no copy was kept'
  fi
  if [ "$tried" = 1 ]; then
    printf 'smart-compact: a nudge stashed your draft, and its round ended before /compact was typed; a Ctrl+S was pressed to bring it back: if the input box does not hold your draft, empty it, then Ctrl+S; %s\n' "$f" \
      >> "$dir/smart-compact-restore.log" 2>/dev/null
  else
    printf 'smart-compact: a nudge stashed your draft, and its round ended before /compact was typed; the draft may still be in the stash (empty the input box, then Ctrl+S); %s\n' "$f" \
      >> "$dir/smart-compact-restore.log" 2>/dev/null
  fi
}

# __round_nudge_on: the sender's last look before /compact goes in (BOX_BEFORE_SUBMIT): 1, with __NUDGE_OVER=1, once the
# board is no longer the round the claim was for.
__round_nudge_on() {
  __round_is "$__NUDGE_CID" && return 0
  __NUDGE_OVER=1
  return 1
}
# __round_nudge_send_alive: __send_draft's SEND_ALIVE for a nudge: once /compact is about to be typed (SEND_TYPED, __send_draft's),
# the round must still be on. Looked up once, right before the typing, and that answer kept: giving up any earlier would
# leave the stash in the box, and a later no would stop __send_clear_text from clearing a /compact already typed.
__round_nudge_send_alive() {
  [ "${SEND_TYPED:-0}" = 1 ] || return 0
  case "${__NUDGE_ALIVE:-}" in 1) return 0 ;; 0) return 1 ;; esac
  if __round_is "$__NUDGE_CID"; then __NUDGE_ALIVE=1; return 0; fi
  __NUDGE_ALIVE=0 __NUDGE_OVER=1
  return 1
}

# __round_nudge_term: the sender's TERM. A send under way gives up as on rc 3 (__send_abort) and the claim
# stays. Reads only the sender's __NUDGE_* globals: the trap runs inside __send_draft, whose locals hide
# any name of __round_nudge_send's.
__round_nudge_term() {
  __send_abort "${__NUDGE_BACKEND[@]}"
  __round_nudge_sent_done
  exit 143
}
# (the pid file only while it is this process's: the spawner may write it after this one is done)
__round_nudge_sent_done() {
  local p
  { read -r p _ < "$__NUDGE_PID_FILE"; } 2>/dev/null
  [ "$p" != "$BASHPID" ] || rm -f "$__NUDGE_PID_FILE"
}

