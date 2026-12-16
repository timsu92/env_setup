# Part of the smart compact library, sourced by smart-compact-common.sh: the round board and the roll call of a round, and the nudges.

# ---- the forced switch flow (hooks/smart-compact-forced.sh) ----
# The failed list: account numbers whose switch failed, comma separated, kept in
# a variable of the caller's. Every helper question after a failure carries
# --exclude <list>, so a failed account is not the target again.
# __failed_has <list> <num>: 0 when <num> is on the list.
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

# ---- the roll call: which sessions are alive, and which would need a compact ----
# Claude Code keeps one record per running session in ~/.claude/sessions/<pid>.json
# (its own format, not ours: it can change under a new version, so every reader
# here skips what it does not understand) and the transcript of a session in
# ~/.claude/projects/<project>/<sessionId>.jsonl. Both directories can be moved
# with SMART_COMPACT_SESSIONS_DIR and SMART_COMPACT_PROJECTS_DIR.

# __session_alive <pid> <procStart>: 0 when the process <pid> exists and its
# start time, field 22 of /proc/<pid>/stat, is <procStart>. A record whose pid
# another program has taken since has a different one. Prints nothing.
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

# __session_parse <python or empty for jq> <file>: one line, tab separated, of
# the fields we read from a session record: pid sessionId status waitingFor
# name nameSource cwd procStart entrypoint kind. An empty or missing field is "-",
# a tab or newline inside a field becomes a space, so the line splits back into
# ten fields. Fails (prints nothing) when the file is not a JSON object.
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

# __sessions_scan: one line for every live interactive session, tab separated:
# <pid> <sessionId> <status> <waitingFor> <name> <nameSource> <cwd>. An empty
# field is "-" (a tab separates by IFS whitespace, so `IFS=$'\t' read` would
# merge two in a row and shift the rest); a tab or newline inside a field is
# a space. Only files named <number>.json are read (the directory holds other
# files too), only a session whose entrypoint is cli (not the SDK's or
# `claude -p`), only an interactive one when the record has a kind (Claude Code
# 2.1.336 writes interactive, bg, daemon or daemon-worker; a record without a
# kind is from an older version and counts), only a live one (__session_alive,
# the pid alone is no proof).
# A file that does not parse is read once more, because Claude Code may be
# writing it, and skipped when it still does not: one broken file leaves the
# others as they are. Nothing is printed, and 0 returned, when the directory
# is missing or unreadable or there is no parser (jq or python 3).
__sessions_scan() {
  local dir f base n py='' line try pid sid status wf name ns cwd ps ep kd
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
    IFS=$'\t' read -r pid sid status wf name ns cwd ps ep kd <<< "$line"
    [ "$ep" = cli ] || continue
    [ "$kd" = - ] || [ "$kd" = interactive ] || continue
    __session_alive "$pid" "$ps" || continue
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pid" "$sid" "$status" "$wf" "$name" "$ns" "$cwd"
  done
  return 0
}

# __session_need <status> <context> <hot_until> <mux> <now>: prints "yes" when
# the session would have to be compacted before an account switch, else "no
# <reason>". A pure function of its arguments, checked in this order:
#   1. status is none of busy, waiting, idle, shell: no status <status>
#   2. no send target (mux is empty): no no tmux/screen
#   3. context is a number below SMART_COMPACT_MIN_CONTEXT: no context <n> < <min>
#      (an empty context is "cannot tell" and counts as reached, as in __context_ready)
#   4. status is idle or shell and hot_until is not after now: no cache cold
#      (nothing is waiting on a cold cache, so there is nothing to save by a compact)
#   5. otherwise yes. A waiting session counts too: one stuck at a dialog still
#      has to be waited for.
# A caller tests only `yes` against `no *` (case "$need" in yes) ...; no\ *) ...).
# What follows "no " is text for a person (smart-compact status prints it), not
# a value to compare, and it can change.
__session_need() {
  local status="${1:-}" ctx="${2:-}" hot="${3:-}" mux="${4:-}" now="${5:-0}"
  case "$now" in ''|*[!0-9]*) now=0 ;; esac
  case "$status" in busy|waiting|idle|shell) ;; *) printf 'no status %s\n' "$status"; return 0 ;; esac
  [ -n "$mux" ] || { printf 'no no tmux/screen\n'; return 0; }
  case "$ctx" in
    ''|*[!0-9]*) ;;
    *) if [ "${#ctx}" -le 15 ] && [ "$ctx" -lt "$SMART_COMPACT_MIN_CONTEXT" ]; then
         printf 'no context %s < %s\n' "$ctx" "$SMART_COMPACT_MIN_CONTEXT"; return 0
       fi ;;
  esac
  case "$status" in
    idle|shell)
      case "$hot" in ''|*[!0-9]*) hot=0 ;; esac
      if [ "$hot" -le "$now" ]; then printf 'no cache cold\n'; return 0; fi ;;
  esac
  printf 'yes\n'
}

# __session_mux <transcript_path> <sessionId>: prints the send target (the
# state field mux, as __mux_backend wrote it, e.g. `tmux /tmp/tmux-1000/default
# %3`) recorded for that session, nothing when there is none or the session's
# state directory is not known. The state is read in a subshell: __state_read
# sets every IC_* variable, and a caller (a hook) may be holding its own state
# in them. Takes no lock, so it only reads.
__session_mux() {
  local dir
  dir="$(__session_dir "${1:-}" "${2:-}")"
  [ -n "$dir" ] || return 0
  ( __state_read "$dir"; printf '%s' "$IC_mux" )
}

# __session_project <cwd>: the last part of a session's directory (what the user calls its project), or `-`
# when there is none (an empty cwd, or the `-` __sessions_scan puts for one). Trailing slashes do not count and
# `/` is `/`. It forks nothing.
__session_project() {
  local c="${1:--}"
  while [ "${#c}" -gt 1 ] && [ "${c%/}" != "$c" ]; do c="${c%/}"; done
  case "$c" in /) printf '/' ;; *) printf '%s' "${c##*/}" ;; esac
}

# __session_roll <pid> <sessionId> <status> <now>: what the roll call knows of
# one live session, as one line of tab separated fields:
#   <transcript> <context> <hot_until> <mux> <need>
# an empty transcript, context or mux written as "-", hot_until an epoch second
# (0 for a cold cache), need what __session_need prints. A session whose
# transcript is not found has no context, no state directory to read the mux
# from and no cache to speak of, so its need is "no no transcript" (the status
# is not looked at then). <pid> is not read: it is there so a caller can hand
# over the fields of a __sessions_scan line as they come. The context is "-" also when
# the transcript cannot be read, which __session_need counts as reached.
__session_roll() {
  local sid="${2:-}" status="${3:-}" now="${4:-0}" tp ctx hot mux need
  tp="$(__session_transcript "$sid")"
  if [ -z "$tp" ]; then
    printf -- '-\t-\t0\t-\tno no transcript\n'
    return 0
  fi
  ctx="$(__context_tokens "$tp")"
  hot="$(__cache_hot_until "$tp" "$sid")"
  mux="$(__session_mux "$tp" "$sid")"
  need="$(__session_need "$status" "$ctx" "$hot" "$mux" "$now")"
  printf '%s\t%s\t%s\t%s\t%s\n' "$tp" "${ctx:--}" "$hot" "${mux:--}" "$need"
}

# ---- the round board: one account switch, coordinated across the sessions of this machine ----
# <base>/smart-compact-round (base is ${IC_TMP_BASE:-/tmp/claude-<uid>}), one line per fact,
# fields separated by spaces:
#   started <epoch>                       when this round began
#   gen <nonce>                           this board's own generation (a name no other board has, even
#                                         one made in the same second); an older board has none and its
#                                         `started` stands for it (RB_id)
#   failed <n,n,...>                      accounts whose switch failed this round (omitted when none)
#   switching <sessionId> <epoch>         the session that holds the right to switch (omitted when none)
#   checked <epoch>                       when a gate last asked the helper's `planned` query because the
#                                         active account was usable (see __round_check_due; omitted when
#                                         never: an older board has none, read as 0)
#   session <sessionId> <state> <epoch>   the progress of one session: compacting, compacted, exempt,
#                                         skipped (a gate that cannot start a forced compact for it,
#                                         so nobody waits for it); `sent` only has to be understood here
# It exists only while a round runs. A line that is not understood is skipped, and a file with
# no valid `started` line is read as no board at all (but not deleted: whoever writes next
# rewrites it whole). __round_lock guards it on a lock of its own, with its own fd variable,
# so it never clashes with __lock. The rules for the lock: hold it only to read or write the
# board, never while running the helper, the roll call, cswap or sleep, and never together
# with a session's state lock.
# SMART_COMPACT_SELF is the sessionId of the hook that is running (set by both flow scripts).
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

# __RB_VARS: the names of the board's fields (what __round_read sets). A function that must leave the caller's
# board variables alone declares them `local $__RB_VARS` (unquoted on purpose: the list is split into words), so a
# new field is added here and in __round_read, and nowhere else.
__RB_VARS="RB_exists RB_started RB_failed RB_switching_sid RB_switching_at RB_sessions RB_gen RB_id RB_checked"

# __round_mark_of <sessionId>: `<state> <epoch>` of that session's line in RB_sessions (the board as the
# caller read it), or nothing when it has none. Always returns 0.
__round_mark_of() {
  local s st e out=''
  while read -r s st e; do
    [ "$s" = "$1" ] && out="$st $e"
  done <<< "$RB_sessions"
  [ -z "$out" ] || printf '%s' "$out"
  return 0
}

# __round_write: writes RB_started, RB_failed, RB_switching_*, RB_checked and RB_sessions back (a temp file
# in the same directory, then mv). The caller holds the lock. 1 when it could not.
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
    while read -r s st e; do
      [ -z "$s" ] || printf 'session %s %s %s\n' "$s" "$st" "$e"
    done <<< "$RB_sessions"
  } > "$tmp" 2>/dev/null && mv -f "$tmp" "$file" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
}

# __round_newgen: sets RB_gen and RB_id to a name no other board has: this process, a random number
# and the clock (to the microsecond when bash has it).
__round_newgen() {
  RB_gen="$$-$RANDOM$RANDOM-${EPOCHREALTIME:-$SECONDS}"
  RB_gen="${RB_gen//[^A-Za-z0-9._-]/}"
  RB_id="$RB_gen"
}

# __round_start <now> [<seen id> [<seen ended>]]: under the lock, creates the board when there is none
# (a board that is there is left as it is). 0 when a board exists afterwards, 1 when it could not be
# created (the lock or the write failed). The other two are what the caller looked at before it decided
# to start: <seen id> the RB_id of the board (empty: there was none), <seen ended> the ended marker
# (__round_ended_read, read before the board). When that board is no longer the one there (it is gone,
# or another took its place), or the marker has changed (a board was deleted since, which also catches a
# round that was made and deleted with no board at either end), the round the caller saw is over and
# nothing is made or left as it is: 2.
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
    __round_write || rc=1
  fi
  __round_unlock
  return "$rc"
}

# __round_mark <sessionId> <state> <now>: under the lock, records that session's progress, only
# when the board exists (this never makes one). A session id with a space in it, or an empty
# one, is not written.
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

# __round_list_clear: deletes every list file (the round they belong to is over). Called wherever
# the board is deleted.
__round_list_clear() { rm -f "${IC_TMP_BASE:-/tmp/claude-$(id -u)}"/smart-compact-round-list.* 2>/dev/null; return 0; }

# __round_list_drop: deletes this session's own list file (SMART_COMPACT_SELF), when it can have one.
# Called wherever this session leaves the wait the file describes: a gate that returns 4 (abort_fn
# said stop), and the signal handlers of the flows (the user took the session back). It never fails.
__round_list_drop() {
  local file
  file="$(__round_list_file "${SMART_COMPACT_SELF:-}")" || return 0
  rm -f "$file" 2>/dev/null
  return 0
}

# __round_list_write <id> <now> <detail>: writes this session's list file (SMART_COMPACT_SELF) for
# the round <id>, or deletes it when <detail> is empty. Nothing is written when the session has no
# list file (__round_list_file). It never fails.
__round_list_write() {
  local file tmp
  file="$(__round_list_file "${SMART_COMPACT_SELF:-}")" || return 0
  if [ -z "${3:-}" ]; then rm -f "$file" 2>/dev/null; return 0; fi
  # (mv would move the temp file into a directory that is in the way and report success)
  [ ! -d "$file" ] || return 0
  mkdir -p "${file%/*}" 2>/dev/null || return 0
  # (mktemp makes it 0600, like the board: the file holds session ids, names and dialog reasons)
  tmp="$(mktemp "$file.XXXXXX" 2>/dev/null)" || return 0
  { printf '%s %s\n%s\n' "${2:-0}" "${1:-}" "$3" > "$tmp" && mv -f "$tmp" "$file"; } 2>/dev/null \
    || rm -f "$tmp" 2>/dev/null
  return 0
}

# The ended marker, <base>/smart-compact-round.ended: one line, a name no other delete has (made like a
# board's gen), written each time a board is deleted. A gate reads it at the top of each lap, before the
# board: a round that is made and deleted again while the gate waits for the helper leaves no board at
# either end, and only the changed marker tells (see __round_start).
__round_ended_file() { printf '%s/smart-compact-round.ended' "${IC_TMP_BASE:-/tmp/claude-$(id -u)}"; }

# __round_ended_read: prints the ended marker (nothing when there is none or it cannot be read). No lock.
__round_ended_read() {
  local m=''
  { read -r m < "$(__round_ended_file)"; } 2>/dev/null || true
  printf '%s' "$m"
}

# __round_delete: deletes the board and the list files, and writes a new ended marker first (a temp file,
# then mv, as for the board; a marker that cannot be written does not stop the delete). The caller holds
# the lock. Every delete of a board goes through here.
__round_delete() {
  local f tmp
  f="$(__round_ended_file)"
  if [ ! -d "$f" ] && tmp="$(mktemp "$f.XXXXXX" 2>/dev/null)"; then
    { printf '%s\n' "$$-$RANDOM$RANDOM-${EPOCHREALTIME:-$SECONDS}" > "$tmp" && mv -f "$tmp" "$f"; } 2>/dev/null || rm -f "$tmp" 2>/dev/null
  fi
  rm -f "$(__round_file)" 2>/dev/null
  __round_list_clear
}

# __round_clear: under the lock, deletes the board (and the list files).
__round_clear() {
  __round_lock || return 1
  __round_delete
  __round_unlock
}

# __round_self: the identity this process has on the board: SMART_COMPACT_SELF, or gate-<pid> when
# there is none (or it has a space in it, which the board cannot hold). The gate and the roll call
# (__round_waiting leaves it out) use this one.
__round_self() {
  local me="${SMART_COMPACT_SELF:-}"
  case "$me" in ''|*[[:space:]]*) me="gate-$$" ;; esac
  printf '%s' "$me"
}

# __round_token: who holds a claim on the board: the session id and this process (`<sid>:<pid>`).
# Two gate processes of one session are two holders. The session part is what everything else
# (__round_waiting, the skip and compacting marks) goes by.
__round_token() { printf '%s:%s' "$(__round_self)" "$$"; }

# __round_skip <sessionId> <now>: under the lock, records that session as `skipped`, unless the
# board already has it `compacting` or `compacted` (a later mark replaces it as any mark does).
# Only when the board exists. An empty session id, or one with a space in it, is not written.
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

# __round_clear_if <id> <sessionId>: under the lock, deletes the board only when it is still
# the round the caller looked at (its RB_id is <id>: its generation, or its `started` for an
# older board) and no session other than
# <sessionId> holds an unexpired claim. 0 when it is gone afterwards (deleted or not there),
# 1 when it was kept (or the lock failed). A clear that follows a helper call uses this, because
# the board may have been replaced by a newer round meanwhile.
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

# __round_leave <sessionId> <id>: under the lock, takes that session's line off the board (it has
# stopped taking part in the round: its gate was told to stop, because the user is working in it
# again), and deletes the board when it is still the round the caller looked at (its RB_id is
# <id>) and nothing is left of it: no session line and no `switching` claim that has not expired
# (a claim of any holder; the caller has given its own back). A line of that session on another
# board is taken off too. Always 0; it prints nothing. Nothing happens when there is no board.
__round_leave() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  local sid="${1:-}" s st e keep='' now
  now=$(date +%s)
  __round_lock || return 0
  __round_read
  if [ "$RB_exists" = 1 ]; then
    while read -r s st e; do
      [ -n "$s" ] && [ "$s" != "$sid" ] && keep+="$s $st $e"$'\n'
    done <<< "$RB_sessions"
    RB_sessions="${keep%$'\n'}"
    if [ "$RB_id" = "${2:-}" ] && [ -z "$RB_sessions" ] \
        && { [ -z "$RB_switching_sid" ] || [ $(( now - RB_switching_at )) -ge "$SMART_COMPACT_SWITCH_CLAIM_TTL_SEC" ]; }; then
      __round_delete
    else
      __round_write || true
    fi
  fi
  __round_unlock
  return 0
}

# __round_refresh <token> <now>: under the lock, renews the `switching` stamp, only when that
# holder still has the claim (a claim that was taken over is not taken back). 0 when the claim is
# the holder's, the stamp is written and no other session is `compacting` (for less than
# SMART_COMPACT_COMPACT_TTL_SEC: one that started after the claim was taken), 1 otherwise (no
# board, no claim, another holder, a session compacting, the lock or the write failed): the
# caller must not switch then. This is the last locked check before `cswap switch`.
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

# __round_is <id>: 0 when the board exists and is round <id> (its RB_id). It reads without the lock and leaves the
# caller's RB_* variables as they were.
__round_is() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  __round_read
  [ "$RB_exists" = 1 ] && [ -n "${1:-}" ] && [ "$RB_id" = "$1" ]
}

# __round_exists: 0 when the board exists. It reads without the lock and leaves the caller's RB_*
# variables as they were.
__round_exists() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  __round_read
  [ "$RB_exists" = 1 ]
}

# __round_check_due <now>: whether the calling gate should ask the helper's `planned` query now
# (the active account is usable and a round is on: is the round still needed?). The question runs a
# `cswap list` and every hook event of every session with a board on asks it, so the whole machine
# asks it at most once per SMART_COMPACT_ROUND_ASK_SEC: the time of the last question is the
# board's `checked` line (RB_checked), because a gate is one process per hook event and cannot
# remember anything itself. Under the lock it reads the board and, when the board exists and the
# last question is at least that old (or a stamp later than <now>: the clock was stepped back, and a
# stamp in the future would block the question until the clock caught up), writes
# `checked <now>` and returns 0: this call asks, outside the lock. It returns 1 when it need not
# ask: no board, a question asked recently, or the lock or the write failed (nothing is asked then,
# and the next call tries again). It leaves the caller's RB_* variables as they were. On 0 it sets
# __CHECKED_ID and __CHECKED_ENDED to the RB_id of the board it stamped and the ended marker read under the same
# lock: the question that follows is about that board, which need not be the one the caller read before (another
# round may have replaced it meanwhile), and nobody can check that board again for ROUND_ASK_SEC.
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

# __round_claim <token> <now> [<id>]: under the lock, takes the right to switch accounts for that
# holder (__round_token): writes `switching <token> <now>`. It is not taken, and nothing is
# written, when
#   - the board is gone, or <id> is given and the board is not that generation (the caller
#     counted the sessions to wait for on another board): returns 1
#   - another holder has it for less than SMART_COMPACT_SWITCH_CLAIM_TTL_SEC, or another session
#     is `compacting` on the board for less than SMART_COMPACT_COMPACT_TTL_SEC (it started after
#     the caller counted the sessions to wait for): returns 2
#   - the lock or the write failed: returns 3
# 0 when it is taken. It leaves the board as it read it in the caller's RB_* variables (RB_failed
# and RB_sessions are what the caller looks at next), so the caller declares them local. A claim
# older than the TTL is its owner's death and is taken over.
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

# __round_release <sessionId> [<account>]: under the lock, gives the right to switch back (only
# when that session holds it) and, when <account> is given, adds it to the board's failed list.
# The board stays. Nothing happens when there is no board.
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

# __round_waiting_detail <now>: one line for every session this round still waits for, and nothing
# when none: <sessionId> TAB <project> TAB <name> TAB <status> TAB <waitingFor>. The project is the last
# part of the session's directory, the name is there only when its nameSource is `user` (a name
# Claude Code made up is no use to a person), status and waitingFor are the session record's;
# an empty field is `-`. A session the board has as `compacting` that the roll call does not list
# (it has died) has no record: `<sessionId> TAB - TAB - TAB compacting TAB -`. It takes no lock (the
# roll call reads transcripts, which must not happen under it) and does not touch the caller's RB_*
# variables. The list is the union of
#   - the sessions the board has as `compacting` for less than SMART_COMPACT_COMPACT_TTL_SEC
#     (a stamp later than now counts as fresh), whatever the roll call says or whether the
#     roll call lists them at all: the wait ends when the session turns `compacted`, or at the
#     timeout, which is what keeps it finite
#   - the sessions the roll call lists (alive, interactive) that need a compact and are not
#     `compacted`, `exempt` or `skipped` on the board, and did not skip this window
#     (/smart-compact-skip, __session_skips; its own compact still counts by the first part)
# each named once, and never this session (__round_self: its own compact is the forced
# flow's business, and its `compacted` may not be written yet when its PostCompact asks).
# An unreadable sessions directory means an empty roll call, so only the first part is left.
# The gate takes its count and its list file (__round_list_write) from this one run, so the two
# cannot disagree.
__round_waiting_detail() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local now="${1:-0}" $__RB_VARS
  local scan pid sid status wf name ns cwd s st e state roll tp ctx hot mux need seen=$'\n' self project rstatus rwf rname
  self="$(__round_self)"
  case "$now" in ''|*[!0-9]*) now=0 ;; esac
  __round_read
  scan="$(__sessions_scan 2>/dev/null)"
  while read -r s st e; do
    [ "$st" = compacting ] && [ "$s" != "$self" ] || continue
    # (a stamp later than now gives a negative age, which is below the limit: fresh)
    if [ $(( now - e )) -lt "$SMART_COMPACT_COMPACT_TTL_SEC" ]; then
      rstatus=compacting rwf=- rname=- project=-
      if [ -n "$scan" ]; then
        while IFS=$'\t' read -r pid sid status wf name ns cwd <&3; do
          [ "$sid" = "$s" ] || continue
          rstatus="$status" rwf="$wf" rname="$name" project="$(__session_project "$cwd")"
          [ "$ns" = user ] || rname=-
          break
        done 3<<< "$scan"
      fi
      printf '%s\t%s\t%s\t%s\t%s\n' "$s" "$project" "$rname" "$rstatus" "$rwf"
      seen+="$s"$'\n'
    fi
  done <<< "$RB_sessions"
  [ -n "$scan" ] || return 0
  while IFS=$'\t' read -r pid sid status wf name ns cwd <&3; do
    [ -n "$sid" ] || continue
    [ "$sid" != "$self" ] || continue
    case "$seen" in *$'\n'"$sid"$'\n'*) continue ;; esac
    state="$(__round_mark_of "$sid")"
    case "${state%% *}" in compacted|exempt|skipped) continue ;; esac
    roll="$(__session_roll "$pid" "$sid" "$status" "$now" </dev/null 2>/dev/null)"
    IFS=$'\t' read -r tp ctx hot mux need <<< "$roll"
    # (a session that skipped this window is not waited for, whoever started the round)
    [ "$need" != yes ] || ! __session_skips "$(__session_dir "$tp" "$sid")" || continue
    case "$need" in
      yes)
        [ "$ns" = user ] || name=-
        printf '%s\t%s\t%s\t%s\t%s\n' "$sid" "$(__session_project "$cwd")" "$name" "$status" "$wf" ;;
    esac
  done 3<<< "$scan"
  return 0
}

# __round_nudge_open <sessionId> <now>: 0 when the board (in the caller's RB_sessions) has nothing
# that rules out typing /compact into that session: no line for it, or a `sent` that has gone
# unanswered for SMART_COMPACT_SENT_TTL_SEC, or a `compacting` older than SMART_COMPACT_COMPACT_TTL_SEC
# (the roll call stops counting it by then: its compact never finished) (a stamp later than now counts
# as fresh for both). compacted, exempt and skipped are the session's own business or nobody's. 1 otherwise.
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

# __round_nudge_held <now> <detail> <scan> <self>: 0 when a busy session still holds the nudges back:
# a session that the round waits for (a line of <detail>, __round_waiting_detail's output) or this
# session (<self>, which the list never names: it counts when the board has no mark for it, or only
# `sent`, and the roll call says it needs a compact) whose status (<scan>, __sessions_scan's output,
# for this session) is busy and that has not started compacting: no `compacting` younger than
# SMART_COMPACT_COMPACT_TTL_SEC on the board (the caller's RB_sessions). compacted, exempt and skipped
# ones are not on the list. A session at a dialog (status waiting) does not hold back, and neither
# does one that waits for the user (__round_waits_user: paused, or standby or armed with the pause
# flag): none of them compacts by itself, so the idle ones would wait until their cache is nearly cold.
# 1 when nothing holds back. Takes no lock and prints nothing.
__round_nudge_held() {
  local now="${1:-0}" sid status st e pid ssid sstatus roll tp ctx hot mux need
  while IFS=$'\t' read -r sid _ _ status _; do
    [ -n "$sid" ] && [ "$status" = busy ] || continue
    read -r st e <<< "$(__round_mark_of "$sid")"
    if [ "$st" = compacting ] && [ $(( now - e )) -lt "$SMART_COMPACT_COMPACT_TTL_SEC" ]; then continue; fi
    ! __round_waits_user "$sid" </dev/null 2>/dev/null || continue
    return 0
  done <<< "${2:-}"
  read -r st e <<< "$(__round_mark_of "${4:-}")"
  case "$st" in ''|sent) ;; *) return 1 ;; esac
  while IFS=$'\t' read -r pid ssid sstatus _; do
    [ "$ssid" = "${4:-}" ] && [ "$sstatus" = busy ] || continue
    roll="$(__session_roll "$pid" "$ssid" "$sstatus" "$now" </dev/null 2>/dev/null)"
    IFS=$'\t' read -r tp ctx hot mux need <<< "$roll"
    [ "$need" = yes ] || return 1
    ! __round_waits_user "$ssid" </dev/null 2>/dev/null || return 1
    return 0
  done <<< "${3:-}"
  return 1
}

# __round_waits_user <sessionId>: 0 when that session waits for the user and will not compact by itself: its
# planned flow's phase (as the state file has it) is paused, or it is standby or armed and its pause flag holds
# (__session_pause_flag: a stale one, of another account or window, does not), or its forced flow waits for an
# input box it cannot read (queued or stopping with a follower that still runs, box_wait_pid: the /compact goes
# in only once the user leaves tmux's copy mode, say). 1 otherwise, and when the session's state directory is
# not known. Takes no lock and prints nothing.
__round_waits_user() {
  local tp dir ph kind pid start
  tp="$(__session_transcript "${1:-}")"
  [ -n "$tp" ] || return 1
  dir="$(__session_dir "$tp" "$1")"
  [ -n "$dir" ] || return 1
  read -r ph kind pid start <<< "$(__state_read "$dir"; printf '%s %s %s %s' "$IC_phase" "${IC_kind:--}" "$IC_box_wait_pid" "$IC_box_wait_start")"
  case "$ph:$kind" in
    paused:*) return 0 ;;
    standby:*|armed:*) __session_pause_flag "$dir" ;;
    queued:forced|stopping:forced) [ "$pid" != 0 ] && __box_wait_alive "$pid" "$start" ;;
    *) return 1 ;;
  esac
}

# __round_nudge_unclaim <sessionId> <now> <rc> <prev> <id>: __round_nudge claimed the session with
# `sent <now>` and then could not send: rc 1 (the box did not get empty) marks it skipped, as the
# rule for a session that cannot take part says; any other puts back <prev> (its mark before the
# claim, __round_mark_of's "<state> <epoch>", or none), so the next lap tries again. Only while the
# board is still round <id> (the board the claim was written on) and holds that very claim: a
# compacting the session's own PreCompact wrote meanwhile stays, and so does a board another round
# put in its place. 1 when the board is gone or replaced (the caller's loop ends), else 0.
__round_nudge_unclaim() {
  local out='' s st e try
  # (the lock is only ever held for a read or a write, so a failure is a passing one: it is
  # tried a few times, because giving up leaves the claim standing for SMART_COMPACT_SENT_TTL_SEC)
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

# __round_nudge <now> [<detail> [<id>]]: for the gate that waits for the round (and for a gate whose check of a
# round it does not wait for gets `switch` from the planned query, see __gate), types `/compact <text>`
# (SMART_COMPACT_NUDGE_COMPACT_TEXT) into every session that has to compact before the switch
# but will not do it by itself, so that the wait does not depend on the user coming back to it.
# A session is picked when
#   - it is not this session (__round_self), its id has no space in it (the board cannot hold
#     one), and its status is idle or shell (a busy one is handled by its own gate, a waiting
#     one is at a dialog and gets no key)
#   - the roll call says it needs a compact (hot cache, big enough context, a send target: the
#     target is the one in that session's own state, __session_roll's mux)
#   - the board has nothing against it (__round_nudge_open: not compacted, exempt or skipped, no
#     `compacting` younger than SMART_COMPACT_COMPACT_TTL_SEC and no `sent` younger than
#     SMART_COMPACT_SENT_TTL_SEC)
#   - it did not skip this window (/smart-compact-skip, __session_skips)
#   - its phase as the statusline shows it (__phase_display: a phase that has outlived its
#     timeout reads as standby, which an idle session never expires itself, because it runs no
#     hook) is standby or armed. Any other phase means a compact of its own is lined up
#     (to-compact, queued, stopping), going (compacting), waited for (waiting, continuing) or
#     about to be typed by its own idle_prompt (a stopped one that has not expired), and a
#     second /compact would compact twice or take that compact's text and 繼續 away. An armed
#     one is fine: the planned flow's PreCompact takes the nudge over (paused, the user's "not
#     yet", is not picked either)
#   - it has no pause flag that holds (__session_pause_flag): standby or armed with /smart-compact-pause
#     is treated as paused (the user's decision of 2026-12-15), it is not picked and stays on the list
#   - its cache is nearly cold (__cache_nearly_cold: at most SMART_COMPACT_NUDGE_SOON_PCT of the
#     TTL left, from __session_roll's hot_until), or no busy session holds the nudges back
#     (__round_nudge_held: every busy session on the list has started compacting or is done). A
#     nudged session stops until the user comes back, so it is sent only once the busy ones are
#     on their way too, unless its cache would go cold first. <detail> is the list the caller
#     has just counted (__round_waiting_detail's output); without it the list is counted here,
#     and only when a pick needs it. <id>, when given, is the round the caller's answer belongs to
#     (RB_id): a board that is another round, at the start or under the lock before a key, gets
#     nothing, and the loop ends
# The picks are then handled one at a time, each with its own look at the input box and its own
# short stay under the lock, so that what separates the look from the key is one box check and
# not the later sessions' work. The box is looked at outside the lock, because
# __mux_inputbox_state sleeps and retries (the lock may not be held for that), so a draft typed
# after the look is the price: /compact then follows the draft, as the planned flow's key can.
#   - empty or a placeholder: the nudge is typed
#   - a draft (#100): it is cleared out of the way first, as the forced flow does (__box_plan and the
#     rest of the "clearing a draft" helpers), and the round waits for the session as usual. With no
#     stash hint, one Ctrl+S and /compact once the box reads empty (__box_stash_send); with the hint
#     and a draft that reads back whole (one line or more, __box_unwrap), the box is cleared, /compact
#     typed and the text put back at once, typed or, with more than one line, pasted
#     (__box_retype_send), after a last look that the box still holds what was looked at.
#     The rows are left as `smart-compact-draft` in that session's own directory, for its PostCompact
#     to compare once the draft is back (__hw_hold_foreign in smart-compact-forced.sh: a note, no
#     key). A box that does not get empty marks it `skipped` (the session cannot take part, and its
#     own later PreCompact still overwrites that with `compacting`). A hinted draft that cannot be
#     read whole (overflow, pasted text) gets nothing this lap and no mark: the next lap looks again.
#     On screen the box text cannot be read (#99), but its state and the stash hint can: a draft with
#     no hint is stashed the same way, with no rows in the file (readable=0, nothing is compared,
#     Claude Code puts it back by itself), and one under the hint waits for the next lap like an
#     unreadable one (closing review of #92). Before any of that, on tmux a box
#     that holds exactly this nudge (__mux_box_text, every space, tab, CR and LF removed on both
#     sides, as __hw_resume compares): our own half-sent one (__mux_send types the text and the
#     CR as two calls and the CR can be rejected), which gets only a CR (__mux_cr). On screen a
#     half-sent nudge cannot be told from a draft: with no hint it is stashed and a new /compact
#     typed (Claude Code then puts the half-sent text back into the box, where it waits unsent), and
#     a half-sent one of a stash (under the hint its own Ctrl+S left) waits for the user
#   - a dialog (__mux_inputbox_state's dialog), no box to be seen, or copy mode (unsure): nothing is
#     done and nothing is marked, the next lap looks again
# Under the lock the board is read again and the pick is looked at once more
# (__round_nudge_open): two waiters that picked the same session together send only once,
# because the second sees the first one's `sent`; a session that has meanwhile turned
# compacting, compacted or exempt keeps that mark; a board that has gone (the round is over)
# gets no key and ends the loop. The key is typed under the lock (it does not sleep), and
# `session <sid> sent <now>` is put on the board only when the send (or the CR) went through, so
# a failed one is tried again on the next lap. A draft is the exception: clearing it waits for the
# box, which may not happen under the lock, so `sent <now>` is put on the board first as a claim
# (the second waiter sees it and sends no Ctrl+S of its own) and the keys go out after the lock is
# released. A box that did not get empty turns the claim into `skipped`, a key that failed or a box
# that changed before the keys gives the earlier mark back (__round_nudge_unclaim), only while the
# board still holds the claim. A /compact that went in without its CR (__box_submit's 3) keeps the
# claim and the draft file and gets no Ctrl+S: a lap after SMART_COMPACT_SENT_TTL_SEC sees the
# half-sent nudge and sends only the CR. A session that never turns `compacting` is sent
# to again after SMART_COMPACT_SENT_TTL_SEC, and `sent` stays on the roll call's list meanwhile
# (__round_waiting does not look at it). The status is not read again before the key: a session
# that has just started working gets its /compact after its turn, which is what its own compact
# would do. Always returns 0; takes no lock when there is no board or nobody is picked, and
# prints nothing.
__round_nudge() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local now="${1:-0}" $__RB_VARS
  local self scan pid sid status wf name ns cwd roll tp ctx hot mux need ph dir box i want got act ok claimed prev rc claim_id
  local detail="${2:-}" have_detail=0 held='' want_id="${3:-}"
  local HW_PLAN HW_DRAFT_ROWS HW_DRAFT_READABLE HW_DRAFT_TEXT HW_DRAFT_N DF_mode DF_readable DF_rid DF_at DF_text DF_saved DF_rows BOX_SAVED_PATH
  local -a pick_sid=() pick_mux=() pick_dir=() mw=()
  [ "$#" -lt 2 ] || have_detail=1
  want="$(printf '%s' "/compact $SMART_COMPACT_NUDGE_COMPACT_TEXT" | LC_ALL=C tr -d ' \t\r\n')"
  case "$now" in ''|*[!0-9]*) now=0 ;; esac
  __round_read
  [ "$RB_exists" = 1 ] || return 0
  [ -z "$want_id" ] || [ "$RB_id" = "$want_id" ] || return 0
  self="$(__round_self)"
  scan="$(__sessions_scan 2>/dev/null)"
  [ -n "$scan" ] || return 0
  while IFS=$'\t' read -r pid sid status wf name ns cwd <&3; do
    case "$sid" in ''|*[[:space:]]*) continue ;; esac
    [ "$sid" != "$self" ] || continue
    case "$status" in idle|shell) ;; *) continue ;; esac
    __round_nudge_open "$sid" "$now" || continue
    roll="$(__session_roll "$pid" "$sid" "$status" "$now" </dev/null 2>/dev/null)"
    IFS=$'\t' read -r tp ctx hot mux need <<< "$roll"
    [ "$need" = yes ] || continue
    dir="$(__session_dir "$tp" "$sid")"
    [ -n "$dir" ] || continue
    ! __session_skips "$dir" || continue
    ph="$(__phase_display "$dir" "$now" </dev/null 2>/dev/null)"
    case "$ph" in standby|armed) ;; *) continue ;; esac
    ! __session_pause_flag "$dir" </dev/null 2>/dev/null || continue
    # (a cache that is nearly cold cannot wait; any other waits for the busy sessions, worked out once)
    if ! __cache_nearly_cold "$hot" "$now"; then
      if [ -z "$held" ]; then
        [ "$have_detail" = 1 ] || detail="$(__round_waiting_detail "$now" </dev/null 2>/dev/null)"
        held=0
        __round_nudge_held "$now" "$detail" "$scan" "$self" && held=1
      fi
      [ "$held" = 0 ] || continue
    fi
    pick_sid+=("$sid") pick_mux+=("$mux") pick_dir+=("$dir")
  done 3<<< "$scan"
  for i in "${!pick_sid[@]}"; do
    sid="${pick_sid[i]}"
    read -ra mw <<< "${pick_mux[i]}"
    box="$(__mux_inputbox_state "${mw[@]}" </dev/null 2>/dev/null)"
    act=send
    case "$box" in
      empty|placeholder) ;;
      draft)
        if [ "${mw[0]}" = tmux ] && got="$(__mux_box_text "${mw[1]}" "${mw[2]}" </dev/null 2>/dev/null)" \
            && [ "$got" = "$want" ]; then
          act=cr
        else
          # (#96's look at the box: anything it cannot decide now, a dialog or a hinted draft that
          # cannot be read whole, waits for the next lap, with nothing sent and nothing marked. On screen
          # a draft with no stash hint is stashed, one under the hint waits, see __box_plan)
          __box_plan "${mw[@]}" </dev/null >/dev/null 2>&1 || continue
          case "$HW_PLAN" in
            none) ;;
            stash|retype) act="$HW_PLAN" ;;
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
            # (a half-sent nudge of a retype: the draft goes back right after the CR, as the retype does)
            __box_pending_type_back "${pick_dir[i]}" "$RB_id" "${mw[@]}" </dev/null >/dev/null 2>&1
          else
            ok=0
          fi ;;
        stash|retype)
          # (claimed with `sent` under the lock, so a second waiter sends no Ctrl+S of its own; the keys go out
          # after the lock is released, because waiting for the box to empty sleeps)
          prev="$(__round_mark_of "$sid")" claim_id="$RB_id"
          __round_put "$sid" sent "$now"
          claimed=1 ;;
        *)
          if __mux_send "${mw[@]}" "/compact $SMART_COMPACT_NUDGE_COMPACT_TEXT" </dev/null >/dev/null 2>&1; then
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
    BOX_SAVED_PATH=''
    __box_draft_write "${pick_dir[i]}/smart-compact-draft" "$claim_id" "$now"
    if [ "$act" = stash ]; then
      __box_stash_send "/compact $SMART_COMPACT_NUDGE_COMPACT_TEXT" "${mw[@]}" </dev/null >/dev/null 2>&1; rc=$?
    elif got="$(__hw_box_rows "${mw[@]}" </dev/null 2>/dev/null)" && [ "$got" = "$HW_DRAFT_ROWS" ]; then
      BOX_SAVE_DIR="${pick_dir[i]}" __box_retype_send "/compact $SMART_COMPACT_NUDGE_COMPACT_TEXT" "${mw[@]}" </dev/null >/dev/null 2>&1; rc=$?
    else
      # (the box is not what was looked at any more, the user may be typing: the next lap looks again)
      rc=4
    fi
    # (3: /compact is in the box but its CR did not go through. The claim stays: a lap after
    # SMART_COMPACT_SENT_TTL_SEC finds the half-sent nudge and sends only the CR, and the draft file stays
    # for the comparison once the draft comes back)
    # (a retype whose CR is missing has the draft out of the box: the file says so and holds the text, for whoever
    # sees the /compact go through, this loop's CR on a later lap or that session's PostCompact, to type it back)
    if [ "$rc" = 3 ] && [ "$act" = retype ]; then
      HW_PLAN=retype-pending
      __box_draft_write "${pick_dir[i]}/smart-compact-draft" "$claim_id" "$now"
    elif [ "$rc" = 0 ] && [ -n "$BOX_SAVED_PATH" ]; then
      # (sent, but the draft could not be typed back after it: the file names the copy for that session's PostCompact)
      __box_draft_write "${pick_dir[i]}/smart-compact-draft" "$claim_id" "$now"
    fi
    case "$rc" in 0|3) continue ;; esac
    rm -f "${pick_dir[i]}/smart-compact-draft" 2>/dev/null
    # (no compact is coming, so no PostCompact will name the copy of a draft that could not be typed back: the note
    # goes into that session's restore log, where the forced flow's follower writes its notes too)
    [ -z "$BOX_SAVED_PATH" ] || printf 'smart-compact: a nudge cleared the draft out of the input box and could not type it back; it is kept in %s\n' \
      "$BOX_SAVED_PATH" >> "${pick_dir[i]}/smart-compact-restore.log" 2>/dev/null
    __round_nudge_unclaim "$sid" "$now" "$rc" "$prev" "$claim_id" || return 0
  done
  return 0
}
