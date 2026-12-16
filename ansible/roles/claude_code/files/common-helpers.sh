# Sourced (never executed) by statusline.sh and by smart-compact-common.sh, the
# smart compact library, all of which look for it in ~/.claude/. It holds only
# what the statusline needs too, so the statusline can be installed alone. No
# top-level set/trap/exit/stdin read: statusline.sh sources it under `set -u`.
# Everything here is a constant or a function definition.

# ---- constants (the only copy; nothing else defines these) ----
SMART_COMPACT_WARN_TASKS=4
SMART_COMPACT_RATE_SAMPLES=5
SMART_COMPACT_SENT_TTL_SEC=120
SMART_COMPACT_COMPACT_TTL_SEC=900

# How long a session waiting on the round board (see __round_waiting) waits before it asks
# again whether the list is empty. Tests may override both through the environment.
SMART_COMPACT_ROUND_POLL_SEC="${SMART_COMPACT_ROUND_POLL_SEC:-15}"

# stopped waits for idle_prompt, which Claude Code sends once per turn after the user has not
# typed for messageIdleNotifThresholdMs (60000 by default, read from Claude Code's global config,
# see __stopped_ttl): one that has not come SMART_COMPACT_IDLE_GRACE_SEC after that is not coming,
# and the session reads as standby again (nudgeable, see __round_nudge). SMART_COMPACT_STOPPED_TTL_SEC
# is that timeout with the default threshold, used when the setting cannot be read.
SMART_COMPACT_IDLE_GRACE_SEC=20
SMART_COMPACT_STOPPED_TTL_SEC=80

# ---- the forced switch flow (hooks/smart-compact-forced.sh) ----
# A stopping phase older than this means the queued /compact never ran.
SMART_COMPACT_STOPPING_TTL_SEC=120

# ---- paths ----
# Everything the checkpoint-compact flow keeps in /tmp lives under
# ${IC_TMP_BASE:-/tmp/claude-<uid>}, grouped by project: the session
# directory (per-session state) is <base>/<translated path>/<sid>, the
# project directory (state shared by all sessions of a repo) is
# <base>/<repo key>. These functions only print; callers mkdir.

# basename(dirname(transcript_path)): Claude Code's own name for the project
# directory under ~/.claude/projects/. Empty when the input is empty.
__translated_path() {
  local d
  [ -n "${1:-}" ] || return 0
  d="$(basename "$(dirname "$1")")"
  case "$d" in .|/) return 0 ;; esac
  printf '%s' "$d"
}

# <base>/<translated>/<sid>; empty when either part is empty.
__session_dir() {
  local tp
  tp="$(__translated_path "${1:-}")"
  [ -n "$tp" ] && [ -n "${2:-}" ] || return 0
  printf '%s' "${IC_TMP_BASE:-/tmp/claude-$(id -u)}/$tp/$2"
}

# A repo's identity regardless of worktree: the path of the shared git dir
# (main repo's .git, also from a linked worktree) with a trailing /.git cut
# off and every non-alphanumeric character turned into "-". Empty outside git.
__repo_key() {
  local common
  [ -n "${1:-}" ] || return 0
  common="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 0
  [ -n "$common" ] || return 0
  common="${common%/.git}"
  printf '%s' "$common" | sed 's/[^A-Za-z0-9]/-/g'
}

# __project_dir <ledger_dir> <transcript_path>: <base>/<repo key of the
# ledger's directory>, or <base>/<translated path> when that is not in a git
# repo. Empty when neither is known.
__project_dir() {
  local key
  key="$(__repo_key "${1:-}")"
  [ -n "$key" ] || key="$(__translated_path "${2:-}")"
  [ -n "$key" ] || return 0
  printf '%s' "${IC_TMP_BASE:-/tmp/claude-$(id -u)}/$key"
}

# ---- context size (the threshold both flows check before starting a compact) ----
# __json_parser: prints which tool parses JSON here, as the first argument of
# __context_parse, __hot_parse and __session_parse: nothing for jq, else
# python3, else a `python` that is version 3. Returns 1 when there is none.
__json_parser() {
  command -v jq >/dev/null 2>&1 && return 0
  if command -v python3 >/dev/null 2>&1; then printf python3
  elif command -v python >/dev/null 2>&1 && python -c 'import sys; sys.exit(sys.version_info[0] < 3)' 2>/dev/null; then printf python
  else return 1
  fi
}

# ---- state file, locks and phase timeouts ----
# <session dir>/smart-compact-state holds key=value lines, read into IC_<key>.
# One file and one lock (smart-compact-state.lock) per session serve both switch
# flows. Writers hold __lock around read -> change -> write; readers (the
# statusline) take no lock because every write is a temp file plus mv.
# `kind` records which flow owns a phase other than standby: planned (this
# library's flow) or forced (hooks/smart-compact-forced.sh); it is empty in
# standby. The two flows run in parallel on the same event, so every write is
# read -> change -> write of the whole file under the lock, and a flow keeps
# the other one's fields (phase, kind, stop_pending, interrupted, pc_pid) as
# it found them. From armed or stopped the forced flow starts by turning the
# phase into queued with kind=forced (and suppress=1), see __hw_start. A phase
# the other flow owns is read as standby: see __planned_owns.
# `pc_pid` is the pid of the PostCompact hook that waits in `waiting` (either flow), 0 for none: the
# forced flow's timeout reads it (a dead pid means the wait is over) and `smart-compact unhold`
# signals it. `pc_start` is that process's start time (__proc_start), written with it by the
# planned flow, so a pid reused by another process is not signalled (0: not known). `held` is 1
# when that waiting is a hold of a compact that belongs to neither flow (the user's `/compact`,
# Claude Code's auto-compact, another session's) while a round is on, so a reader can tell it from
# the forced flow's own `waiting`; it is only ever 1 with kind=forced.
# `ahead` is 1 while the forced flow is `queued` behind a message the user had queued when it started
# (#106): the next Stop ends the turn before that message, so it leaves the phase queued (and ahead 0),
# and only the Stop after it moves on to `stopping`, whose timeout would otherwise run during the
# message's own turn. Only ever 1 with phase=queued and kind=forced.
# `box_wait_pid` is the pid of the forced flow's follower that waits for an input box the flow could not
# read when it started (__hw_start): no /compact is typed until it can be read. 0 for none. Only ever set
# with kind=forced and phase queued or stopping; the timeout of either then reads it (__forced_expired).
# `box_wait_start` is that process's start time (__proc_start), so a reused pid does not count (0: not known).
# `pause` is the flag /smart-compact-pause sets in any phase: the planned flow stops before its
# compact (phase `paused`) instead of compacting. It is used up when the flow leaves `paused`
# (__phase_set), and dropped on SessionStart or when the account or window changes; `pause_obs`
# is "<account key> <5h reset> <7d reset>" the flag belongs to, to tell that change: recorded when
# it is set in standby or armed, else when the flow it was given in ends in standby (__phase_set,
# the forced flow's __hw_write), else at the first budget evaluation back in standby.
# `skip` is 1 after /smart-compact-skip: the planned flow does not arm in this window, and the roll
# call and the nudges of a round leave this session out (__session_skips), whoever started the round;
# the forced flow does not look at it. `skip_key`, `skip_win` and `skip_resets` are the account and
# the window it was given in, the same key as suppress_*: it ends when they change (__skip_holds),
# and on SessionStart; returning to standby keeps it (#98). __skip_clear drops it.
# `user_compact` is 1 while this flow runs a compact the user started from `paused` (their own
# /compact or Claude Code's auto-compact): it switches like the flow's own, but sends no 繼續.
# `mux` is not part of either flow: it is where this session's keys can be sent
# (the output of __mux_backend, empty when there is none), written by the
# planned flow on every SessionStart, so that another session can find it from
# this one's sessionId (see __session_dir).

__IC_STATE_KEYS="phase kind phase_at skip skip_key skip_win skip_resets pause pause_obs user_compact suppress suppress_key suppress_win suppress_resets dirty ledger ledger_done last_record_ledger armed_key armed_win armed_resets cheap_obs inputbox_fail pending_inject stop_pending interrupted pc_pid pc_start held ahead box_wait_pid box_wait_start mux"
__IC_STATE_NUMERIC=" phase_at skip skip_resets pause user_compact suppress suppress_resets dirty ledger_done armed_resets inputbox_fail stop_pending interrupted pc_pid pc_start held ahead box_wait_pid box_wait_start "

# Sets every IC_<key> (defaults for anything missing or malformed). Parsed
# line by line, never sourced: values may hold spaces and are not trusted.
__state_read() {
  local __k __line __v
  IC_phase=standby IC_kind='' IC_phase_at=0 IC_skip=0 IC_skip_key='' IC_skip_win='' IC_skip_resets=0 IC_pause=0 IC_pause_obs='' IC_user_compact=0 IC_suppress=0 IC_suppress_key='' IC_suppress_win=''
  IC_suppress_resets=0 IC_dirty=0 IC_ledger='' IC_ledger_done=0 IC_last_record_ledger='' IC_armed_key='' IC_armed_win='' IC_armed_resets=0
  IC_cheap_obs='' IC_inputbox_fail=0 IC_pending_inject='' IC_stop_pending=0 IC_interrupted=0 IC_pc_pid=0 IC_pc_start=0 IC_held=0 IC_ahead=0 IC_box_wait_pid=0 IC_box_wait_start=0 IC_mux=''
  [ -n "${1:-}" ] && [ -r "$1/smart-compact-state" ] || return 0
  while IFS= read -r __line || [ -n "$__line" ]; do
    case "$__line" in *=*) ;; *) continue ;; esac
    __k="${__line%%=*}"
    __v="${__line#*=}"
    case " $__IC_STATE_KEYS " in *" $__k "*) ;; *) continue ;; esac
    case "$__IC_STATE_NUMERIC" in
      *" $__k "*)
        case "$__v" in ''|*[!0-9]*) continue ;; esac
        [ "${#__v}" -le 15 ] || continue
        __v=$((10#$__v)) ;;
    esac
    if [ "$__k" = phase ]; then
      case "$__v" in standby|armed|stopped|paused|to-compact|queued|stopping|compacting|waiting|continuing) ;; *) continue ;; esac
    fi
    if [ "$__k" = kind ]; then
      case "$__v" in ''|planned|forced) ;; *) continue ;; esac
    fi
    printf -v "IC_$__k" '%s' "$__v"
  done < "$1/smart-compact-state" 2>/dev/null
  # A kind belongs to a phase. Standby has none, so a file that still says
  # standby with a kind (a stray write) must not make either flow think it owns
  # anything: the kind is dropped here, wherever its line stood in the file.
  [ "$IC_phase" != standby ] || IC_kind=''
  return 0
}

# __skip_holds <key> <r5> <r7> [<tol>]: on the IC_* variables the caller just read, 0 while the window's
# skip still holds for the account <key> whose 5h and 7d windows reset at <r5> and <r7>: same account,
# and the reset of the window it was given in (skip_win) within <tol> seconds of skip_resets (the
# helper's tolerance from its `current` line, 3 without one). 1 when there is no skip, or it was given
# for another account or window. What cannot be compared holds, like suppress (__suppress_holds): no
# account recorded with the skip, nothing known of now (an empty <key>, or `-`, the helper's `current`
# with no usage data), no window recorded (only the account counts then), or no reset known for that
# window. So one helper call without data does not end the user's skip. A skip recorded with no
# account at all (neither the helper nor __obs_now knew one) holds until SessionStart or resume.
__skip_holds() {
  local r t="${4:-3}"
  [ "${IC_skip:-0}" = 1 ] || return 1
  [ -n "${IC_skip_key:-}" ] && [ -n "${1:-}" ] && [ "$1" != - ] || return 0
  [ "$1" = "$IC_skip_key" ] || return 1
  case "${IC_skip_win:-}" in 5h) r="${2:-}" ;; 7d) r="${3:-}" ;; *) return 0 ;; esac
  [[ "$r" =~ ^[0-9]+$ ]] || return 0
  [[ "$t" =~ ^[0-9]+$ ]] || t=3
  [ $(( r - IC_skip_resets )) -le "$t" ] && [ $(( IC_skip_resets - r )) -le "$t" ]
}

# __phase_set <new>: only changes the IC_* variables; the caller writes.
# Standby clears kind and the forced flow's fields; any other phase sets
# kind=planned when it is empty (the forced flow sets kind=forced itself).
# A caller that queues an injection sets IC_pending_inject after this call.
# Only standby clears pc_pid and held; a caller that leaves `waiting` for another phase clears them
# itself, and one that enters `waiting` with its own pid writes IC_pc_pid=$$ after this call.
# Leaving `paused` uses the pause flag up; standby keeps it otherwise (a pause given in standby or
# during a compact waits for the next planned switch), but ends user_compact. A kept flag that has
# no pause_obs yet (given during a compact) takes the account and windows of now (__obs_now): this
# flow's own switch is behind it, any later change drops it. The window's skip is not touched.
__phase_set() {
  [ "${IC_phase:-standby}" != paused ] || [ "$1" = paused ] || IC_pause=0 IC_pause_obs=''
  IC_phase="$1"
  IC_phase_at="$(date +%s)"
  IC_pending_inject=''
  if [ "$1" = standby ]; then
    [ "${IC_pause:-0}" != 1 ] || [ -n "${IC_pause_obs:-}" ] || IC_pause_obs="$(__obs_now)"
    IC_user_compact=0
    IC_kind=''
    IC_stop_pending=0 IC_interrupted=0 IC_pc_pid=0 IC_pc_start=0 IC_held=0 IC_ahead=0 IC_box_wait_pid=0 IC_box_wait_start=0   # nothing the forced flow carried survives standby
  elif [ -z "${IC_kind:-}" ]; then
    IC_kind=planned
  fi
  return 0
}

# __obs_key: the key (helper's rule: <email>-<organizationUuid or personal>,
# [^A-Za-z0-9._@+-] -> _) of the account in the config file the statusline's
# __oauth_email reads, same lookup order. Nothing when unknown.
__obs_key() {
  local home cfg py
  home="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  if [ -f "$home/.config.json" ]; then
    cfg="$home/.config.json"
  else
    cfg="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
  fi
  [ -f "$cfg" ] || return 0
  if command -v jq >/dev/null 2>&1; then
    jq -r 'def clean: tostring | gsub("[^A-Za-z0-9._@+-]"; "_");
      (.oauthAccount // {}) as $a
      | if ($a.emailAddress // "") == "" then empty
        else "\($a.emailAddress | clean)-\(if ($a.organizationUuid // "") == "" then "personal" else ($a.organizationUuid | clean) end)" end' \
      "$cfg" 2>/dev/null
  else
    py="$(__json_parser)" || return 0
    [ -n "$py" ] || return 0
    IC_CFG="$cfg" "$py" - <<'PYEOF' 2>/dev/null
import json, os, re
def clean(x):
    return re.sub(r'[^A-Za-z0-9._@+-]', '_', str(x))
try:
    with open(os.environ['IC_CFG'], encoding='utf-8') as f:
        a = json.load(f).get('oauthAccount') or {}
    e, o = a.get('emailAddress') or '', a.get('organizationUuid') or ''
    if e:
        print('%s-%s' % (clean(e), clean(o) if o else 'personal'), end='')
except Exception:
    pass
PYEOF
  fi
}

# __obs_now: "<key> <r5> <r7>" of the active account without asking cswap: the key from
# __obs_key and the two resets from the statusline's usage hint for it; nothing when either is
# missing. The pause flag is tied to this (pause_obs).
__obs_now() {
  local key r5='' r7='' _x
  key="$(__obs_key)"
  [[ "$key" =~ ^[A-Za-z0-9._@+-]+$ ]] || return 0
  { read -r _x r5 _x r7 _x < "${HWAP_HINT_DIR:-/tmp/claude-$(id -u)}/usage-$key"; } 2>/dev/null
  [[ "$r5" =~ ^[0-9]+$ && "$r7" =~ ^[0-9]+$ ]] || return 0
  printf '%s %s %s' "$key" "$r5" "$r7"
}

# ---- the round board: one account switch, coordinated across the sessions of this machine ----
__round_file() { printf '%s/smart-compact-round' "${IC_TMP_BASE:-/tmp/claude-$(id -u)}"; }

# __round_put <sessionId> <state> <epoch>: sets that session's line in RB_sessions, replacing
# the one it had (a session never has two).
__round_put() {
  local out='' s st e
  while read -r s st e; do
    [ -n "$s" ] && [ "$s" != "$1" ] && out+="$s $st $e"$'\n'
  done <<< "$RB_sessions"
  RB_sessions="${out}$1 $2 $3"
}

# __round_read: reads the board into RB_exists (0 or 1), RB_started, RB_failed,
# RB_switching_sid, RB_switching_at, RB_checked (0 when the board has no such line) and RB_sessions
# (one `<sessionId> <state> <epoch>` per line). Always returns 0 and prints nothing. The caller may
# hold the lock or not (without it the result is only good for a decision that can be taken back).
__round_read() {
  local file line kw a b c extra have=0
  RB_exists=0 RB_started=0 RB_failed='' RB_switching_sid='' RB_switching_at=0 RB_sessions='' RB_gen='' RB_id='' RB_checked=0
  file="$(__round_file)"
  [ -f "$file" ] && [ -r "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    kw='' a='' b='' c='' extra=''
    read -r kw a b c extra <<< "$line"
    [ -z "$extra" ] || continue
    case "$kw" in
      started)
        case "$a" in ''|*[!0-9]*) continue ;; esac
        [ "${#a}" -le 15 ] && [ -z "$b" ] || continue
        RB_started=$((10#$a)); have=1 ;;
      gen)
        case "$a" in ''|*[!A-Za-z0-9._-]*) continue ;; esac
        [ "${#a}" -le 64 ] && [ -z "$b" ] || continue
        RB_gen="$a" ;;
      failed)
        case "$a" in ''|*[!0-9,]*|,*|*,|*,,*) continue ;; esac
        [ -z "$b" ] || continue
        RB_failed="$a" ;;
      switching)
        case "$b" in ''|*[!0-9]*) continue ;; esac
        [ -n "$a" ] && [ "${#b}" -le 15 ] && [ -z "$c" ] || continue
        RB_switching_sid="$a" RB_switching_at=$((10#$b)) ;;
      checked)
        case "$a" in ''|*[!0-9]*) continue ;; esac
        [ "${#a}" -le 15 ] && [ -z "$b" ] || continue
        RB_checked=$((10#$a)) ;;
      session)
        case "$b" in compacting|compacted|exempt|sent|skipped) ;; *) continue ;; esac
        case "$c" in ''|*[!0-9]*) continue ;; esac
        [ -n "$a" ] && [ "${#c}" -le 15 ] || continue
        __round_put "$a" "$b" "$((10#$c))" ;;
    esac
  done < "$file" 2>/dev/null
  if [ "$have" = 1 ]; then
    RB_exists=1
    RB_id="${RB_gen:-$RB_started}"
  else
    RB_started=0 RB_failed='' RB_switching_sid='' RB_switching_at=0 RB_sessions='' RB_gen='' RB_id='' RB_checked=0
  fi
  return 0
}

# The waiting gates' list files, one per session: <base>/smart-compact-round-list.<sessionId>. The
# first line is `<epoch> <the board's id>` (RB_id), then one line of __round_waiting_detail for each
# session that gate waits for. The statusline reads its own session's file to say what the round
# waits for, and judges by the id and the age whether the gate is still waiting (a gate has many
# exits and not all of them clear the file). Each file is its session's own, written without the
# board's lock: a temp file and a `mv`.
# __round_list_file <sessionId>: the path of that session's list file. A session id that cannot be the
# end of a file name (empty, or with a `/` or white space in it) has none: nothing is printed, and 1
# is returned. The writer, the dropper and the statusline all go by this one rule.
__round_list_file() {
  case "${1:-}" in ''|*/*|*[[:space:]]*) return 1 ;; esac
  printf '%s/smart-compact-round-list.%s' "${IC_TMP_BASE:-/tmp/claude-$(id -u)}" "$1"
}

# __round_list_read <sessionId> <id> <now>: the detail lines (as __round_waiting_detail wrote them, one per
# line) of that session's list file, printed only when the file is that of the round <id> (its first line is
# `<epoch> <id>`, a well-formed one) and was written at most 2 * SMART_COMPACT_ROUND_POLL_SEC + 5 seconds before
# <now> (the gate rewrites it on every poll, and a gate that has left may have left its file behind). 0 when it
# printed at least one line; 1 otherwise (no list file for that id, no file, another round, too old, nothing
# in it). A POLL that is not a plain integer counts as its integer part, 0 when it has none. It takes no lock.
__round_list_read() {
  local file poll hdr='' line epoch id extra out=''
  file="$(__round_list_file "${1:-}")" || return 1
  [ -r "$file" ] || return 1
  poll="${SMART_COMPACT_ROUND_POLL_SEC%%.*}"
  case "$poll" in ''|*[!0-9]*) poll=0 ;; esac
  while IFS= read -r line || [ -n "$line" ]; do
    if [ -z "$hdr" ]; then
      hdr=1
      read -r epoch id extra <<< "$line"
      case "$epoch" in ''|*[!0-9]*) return 1 ;; esac
      [ "${#epoch}" -le 15 ] && [ -z "$extra" ] && [ "$id" = "${2:-}" ] || return 1
      [ $(( ${3:-0} - 10#$epoch )) -le $(( 2 * 10#$poll + 5 )) ] || return 1
      continue
    fi
    [ -z "$line" ] || out+="$line"$'\n'
  done < "$file" 2>/dev/null
  [ -n "$out" ] || return 1
  printf '%s' "$out"
}

# __planned_owns: on the IC_* variables the caller just read, true when the
# planned flow may act on the phase: standby (nobody owns it), or any phase the
# forced flow does not own. Every place of the planned flow that changes the
# phase checks it first, and a phase the forced flow owns reads as standby
# there. Phases both flows use (compacting, waiting) belong to whoever kind
# names. An empty kind outside standby never happens (__phase_set fills it in)
# and counts as planned's, so a stray state still gets its timeout.
__planned_owns() {
  [ "${IC_phase:-standby}" = standby ] || [ "${IC_kind:-}" != forced ]
}

# __forced_owns: on the IC_* variables the caller just read, true when the
# forced flow owns the phase: kind=forced AND one of the phases it uses. Any
# other kind=forced (an armed phase, say) is nobody's and is not the forced
# flow's running state.
__forced_owns() {
  [ "${IC_kind:-}" = forced ] || return 1
  case "${IC_phase:-standby}" in queued|stopping|compacting|waiting) return 0 ;; *) return 1 ;; esac
}

# __stopped_ttl: prints stopped's timeout in seconds: Claude Code's messageIdleNotifThresholdMs
# (rounded up to seconds) plus SMART_COMPACT_IDLE_GRACE_SEC. Claude Code reads the setting from its
# global config, <CLAUDE_CONFIG_DIR or ~>/.claude.json (2.1.346 measured, the e2e scenario
# idle-after-block), and only that file is read: a legacy .config.json next to it (which __obs_key
# prefers for the account) does not hide it. A file or value that cannot be read, or one that is not a non-negative number,
# gives SMART_COMPACT_STOPPED_TTL_SEC (the 60000 default plus the grace). Prints nothing else.
__stopped_ttl() {
  local cfg="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" py v=''
  if [ -f "$cfg" ] && [ -r "$cfg" ] && py="$(__json_parser)"; then
    if [ -z "$py" ]; then
      v="$(jq -r 'if type == "object" then .messageIdleNotifThresholdMs else null end
        | if type == "number" and . >= 0 then (. / 1000 | ceil) else empty end' "$cfg" 2>/dev/null)"
    else
      v="$(IC_CFG="$cfg" "$py" - <<'PYEOF' 2>/dev/null
import json, math, os
try:
    with open(os.environ['IC_CFG'], encoding='utf-8') as f:
        d = json.load(f)
    m = d.get('messageIdleNotifThresholdMs') if isinstance(d, dict) else None
    if isinstance(m, (int, float)) and not isinstance(m, bool) and m >= 0:
        print(int(math.ceil(m / 1000.0)), end='')
except Exception:
    pass
PYEOF
)"
    fi
  fi
  case "$v" in
    ''|*[!0-9]*) printf '%s' "$SMART_COMPACT_STOPPED_TTL_SEC" ;;
    *) printf '%s' $((10#$v + SMART_COMPACT_IDLE_GRACE_SEC)) ;;
  esac
}

# __phase_ttl_check <now>: works on the IC_* variables the caller just read
# (the caller holds the lock and writes afterwards). A phase that outlived
# its timeout goes back to standby with suppress=1 for the window it was
# armed on; armed_* is copied rather than asking the helper because the
# helper must not run under the lock. stopped's timeout follows Claude Code's idle_prompt
# threshold (__stopped_ttl). Returns 0 when it expired one. A phase
# the forced flow owns is never expired here (it runs its own timeouts).
__phase_ttl_check() {
  local ttl
  __planned_owns || return 1
  case "$IC_phase" in
    to-compact|continuing) ttl="$SMART_COMPACT_SENT_TTL_SEC" ;;
    compacting) ttl="$SMART_COMPACT_COMPACT_TTL_SEC" ;;
    stopped) ttl="$(__stopped_ttl)" ;;
    *) return 1 ;;
  esac
  [ $(( $1 - IC_phase_at )) -gt "$ttl" ] || return 1
  IC_suppress=1
  IC_suppress_key="$IC_armed_key" IC_suppress_win="$IC_armed_win" IC_suppress_resets="$IC_armed_resets"
  __phase_set standby
  return 0
}

# __box_wait_alive <pid> [<start>]: true while the process <pid> runs and, when <start> is known (not empty
# or 0), still has that start time (__proc_start): a pid the system gave to another process is not it.
__box_wait_alive() {
  kill -0 "$1" 2>/dev/null || return 1
  case "${2:-0}" in 0) return 0 ;; esac
  [ "$(__proc_start "$1")" = "$2" ]
}

# __forced_expired <now> <phase> <phase_at> <pc_pid> [<box_wait_pid> [<box_wait_start>]]: the forced flow's timeout
# rule, on values the caller passes in (the hook has HW_*, the statusline IC_*).
# Returns 0 when the phase outlived its timeout: stopping (the queued /compact
# never ran), compacting (PostCompact never came) or waiting whose PostCompact
# process is gone (SIGKILL runs no trap; an empty or 0 pc_pid means there is
# none). queued has no timeout: a long tool call or a subagent may keep the
# turn going for any length of time. A queued or stopping whose /compact is not
# typed yet (a box_wait_pid other than 0 or empty) times out only when that
# follower is gone (__box_wait_alive). Any other phase returns 1. Prints nothing.
__forced_expired() {
  case "$2:${5:-0}" in
    queued:0|stopping:0) ;;
    queued:*|stopping:*) ! __box_wait_alive "$5" "${6:-0}"; return ;;
  esac
  case "$2" in
    stopping) [ $(( $1 - $3 )) -gt "$SMART_COMPACT_STOPPING_TTL_SEC" ] ;;
    compacting) [ $(( $1 - $3 )) -gt "$SMART_COMPACT_COMPACT_TTL_SEC" ] ;;
    waiting) { [ -n "$4" ] && [ "$4" != 0 ]; } || return 0; ! kill -0 "$4" 2>/dev/null ;;
    *) return 1 ;;
  esac
}

# __phase_display <session_dir> <now>: the phase the statusline shows: the one
# the session's flow is in, or standby when it is expired or there is no state.
# The planned flow's phase expires by __phase_ttl_check, the forced flow's by
# __forced_expired. One read decides the owner and the phase. Reads only, in a
# subshell so the caller's IC_* variables stay untouched.
__phase_display() {
  (
    __state_read "$1"
    if __forced_owns; then
      if __forced_expired "$2" "$IC_phase" "$IC_phase_at" "$IC_pc_pid" "$IC_box_wait_pid" "$IC_box_wait_start"; then printf standby; else printf '%s' "$IC_phase"; fi
    else
      # kind=forced with a phase only the planned flow uses is nobody's: it is
      # shown, and expires, by the planned flow's rules.
      __planned_owns || IC_kind=planned
      __phase_ttl_check "$2" >/dev/null
      printf '%s' "$IC_phase"
    fi
  )
}

# ---- ledger counting, history and per-task consumption ----
# A task is complete when "Task N: complete" is a line of the plan's ledger
# (superpowers' progress.md). Every completion appends one line to the
# project's history; see the design's section 4 for the consumption rules.

# __ledger_done <ledger>: the number of distinct N in "Task N: complete"
# lines (task-done does not deduplicate, a rerun adds a line). 0 when the
# ledger is unreadable.
__ledger_done() {
  [ -r "${1:-}" ] || { printf 0; return 0; }
  awk '/^Task [0-9]+: complete/ { split($0, a, /[: ]+/); seen[a[2] + 0] = 1 }
       END { n = 0; for (k in seen) n++; printf "%d", n }' "$1"
}

# __plan_total <plan>: the number of "### Task N:" headings; 0 when the
# plan is unreadable.
__plan_total() {
  [ -r "${1:-}" ] || { printf 0; return 0; }
  awk '/^### Task [0-9]+:/ { n++ } END { printf "%d", n }' "$1"
}

# __ledger_plan <ledger>: the plan's physical absolute path, or empty.
# Candidates come from the plan-path file next to the ledger (written by
# superpowers' sdd-workspace), then from the ledger's first line
# "# SDD ledger — plan: <path>". An absolute path is used as is; a relative
# one is tried against the repo root of the ledger's directory and then
# against the ledger's directory, and the first that exists wins.
__ledger_plan() {
  local __dir __root __cand __rel __base
  [ -n "${1:-}" ] || return 0
  __dir="$(dirname "$1")"
  __root="$(git -C "$__dir" rev-parse --show-toplevel 2>/dev/null)" || __root=''
  for __rel in \
    "$( [ -r "$__dir/plan-path" ] && head -n 1 "$__dir/plan-path" | tr -d '\r' )" \
    "$( [ -r "$1" ] && head -n 1 "$1" | tr -d '\r' | sed -n 's/^# SDD ledger — plan: //p' )"
  do
    [ -n "$__rel" ] || continue
    case "$__rel" in
      /*) __cand="$__rel"; [ -f "$__cand" ] || continue ;;
      *)
        if [ -n "$__root" ] && [ -f "$__root/$__rel" ]; then __cand="$__root/$__rel"
        elif [ -f "$__dir/$__rel" ]; then __cand="$__dir/$__rel"
        else continue
        fi ;;
    esac
    __base="$(basename "$__cand")"
    __dir="$(cd "$(dirname "$__cand")" 2>/dev/null && pwd -P)" || continue
    printf '%s/%s' "$__dir" "$__base"
    return 0
  done
  return 0
}

# __budget_tasks <hist> <current_line> <accounts_text>: how many more tasks fit
# before the lower threshold is hit, as "<n> <win>" (win 5h or 7d, the
# smaller window; 5h on a tie) or "unknown -". No trailing newline.
# Read-only: no lock, no write. <current_line> is the helper's `current`
# line (tag key p5 r5 p7 r7 thr5 thr7 buf tol), <accounts_text> its
# `accounts` output (empty or an error: line = no accounts).
# Per window, avg is the mean of the newest SMART_COMPACT_RATE_SAMPLES
# positive c of this key. Only when the key has none, positive c of other
# keys count, each c * source multiplier / current multiplier, both taken
# from <accounts_text> (`-`/missing = unknown = skipped), newest N across
# keys. A window without an avg is left out.
__budget_tasks() {
  local __hist="$1" __cur="${2:-}" __acc="${3:-}"
  local __tag __key __p5 __r5 __p7 __r7 __thr5 __thr7 __rest
  read -r __tag __key __p5 __r5 __p7 __r7 __thr5 __thr7 __rest <<< "$__cur"
  if [ "$__tag" != usage ] || [ -z "$__key" ] || [ "$__key" = - ]; then
    printf 'unknown -'
    return 0
  fi
  [ -r "$__hist" ] || __hist=/dev/null
  IC_ACC="$__acc" awk -F'\t' -v key="$__key" -v p5="$__p5" -v p7="$__p7" -v t5="$__thr5" -v t7="$__thr7" \
    -v nmax="${SMART_COMPACT_RATE_SAMPLES:-5}" '
    function isnum(x) { return x ~ /^[0-9]+([.][0-9]+)?$/ }
    function mean(arr, cnt,    i, from, sum, n) {
      from = cnt - nmax + 1; if (from < 1) from = 1
      for (i = from; i <= cnt; i++) { sum += arr[i]; n++ }
      return sum / n
    }
    function budget(pct, thr, avg,    b) {
      if (!isnum(pct) || !isnum(thr)) return -1
      b = int((thr - pct) / avg + 1e-9)
      return (thr - pct) / avg < 0 ? 0 : b
    }
    BEGIN {
      n = split(ENVIRON["IC_ACC"], L, "\n")
      for (i = 1; i <= n; i++) {
        m = split(L[i], A, /[ \t]+/)
        if (m < 10) continue
        M5[A[2]] = isnum(A[9]) && A[9] + 0 > 0 ? A[9] + 0 : 0
        M7[A[2]] = isnum(A[10]) && A[10] + 0 > 0 ? A[10] + 0 : 0
      }
    }
    NF >= 11 {
      for (w = 5; w <= 7; w += 2) {
        c = $(w == 5 ? 10 : 11)
        if (!isnum(c) || c + 0 <= 0) continue
        if ($4 == key) { o[w, ++on[w]] = c + 0; continue }
        src = (w == 5 ? M5[$4] : M7[$4]); cm = (w == 5 ? M5[key] : M7[key])
        if (src > 0 && cm > 0) { x[w, ++xn[w]] = c * src / cm }
      }
    }
    END {
      for (w = 5; w <= 7; w += 2) {
        cnt = 0
        if (on[w] > 0) { for (i = 1; i <= on[w]; i++) T[++cnt] = o[w, i] }
        else if (xn[w] > 0) { for (i = 1; i <= xn[w]; i++) T[++cnt] = x[w, i] }
        else continue
        b = budget(w == 5 ? p5 : p7, w == 5 ? t5 : t7, mean(T, cnt))
        for (i = 1; i <= cnt; i++) delete T[i]
        if (b < 0) continue
        if (best == "" || b < best) { best = b; win = (w == 5 ? "5h" : "7d") }
      }
      if (best == "") printf "unknown -"; else printf "%d %s", best, win
    }' "$__hist"
}

# ---- backend detection, input-box check and key sending ----
# The backend is the multiplexer the claude process runs in, as words:
# `tmux <socket> <pane>` or `screen <sty> <window>`. Every tmux call names
# the socket (-S), every screen call the window (-p), so keys and captures
# only ever reach this session's own pane/window. Only builtins are used
# while reading /proc, so a missing binary is noticed before any call. A
# backend is only returned once it is known to host this claude: tmux's
# #{pane_pid}, or the pid in screen's STY (<pid>.<name>), is claude or one
# of its ancestors.

# __proc_ppid <pid>: the parent pid from /proc/<pid>/stat (field 4). comm can
# hold spaces and parens, so the fields are counted after the last ')'.
__proc_ppid() {
  local __s
  { read -r __s < "/proc/$1/stat"; } 2>/dev/null || return 1
  __s="${__s##*) }"
  read -r _ __s _ <<< "$__s"
  case "$__s" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' "$__s"
}

# __proc_comm <pid>: /proc/<pid>/comm, or nothing.
__proc_comm() {
  local __c
  { read -r __c < "/proc/$1/comm"; } 2>/dev/null || return 1
  printf '%s' "$__c"
}

# $IC_CLAUDE_PID when set, else the nearest ancestor of $$ named claude, else empty.
__proc_claude_pid() {
  local __p="$$" __i
  if [ -n "${IC_CLAUDE_PID:-}" ]; then printf '%s' "$IC_CLAUDE_PID"; return 0; fi
  for ((__i = 0; __i < 64; __i++)); do
    __p="$(__proc_ppid "$__p")" || return 0
    [ "$__p" -gt 1 ] || return 0
    [ "$(__proc_comm "$__p")" = claude ] && { printf '%s' "$__p"; return 0; }
  done
  return 0
}

# __proc_start <pid>: the process's start time (field 22 of /proc/<pid>/stat,
# clock ticks since boot), empty when it cannot be read.
__proc_start() {
  local __s
  { read -r __s < "/proc/$1/stat"; } 2>/dev/null || return 0
  __s="${__s##*) }"
  set -- $__s
  printf '%s' "${20:-}"
}

# __proc_hosts <pid> <claude pid>: true when <pid> (> 1) is <claude pid> or
# one of its ancestors.
__proc_hosts() {
  local __a="$1" __p="$2" __i
  case "$__a" in ''|*[!0-9]*) return 1 ;; esac
  [ "$__a" -gt 1 ] || return 1
  for ((__i = 0; __i < 64; __i++)); do
    [ "$__p" = "$__a" ] && return 0
    __p="$(__proc_ppid "$__p")" || return 1
    [ "$__p" -gt 1 ] || return 1
  done
  return 1
}

# __proc_headless <pid>: true when the process was started with -p or --print
# (an argument of its own in /proc/<pid>/cmdline). Such a claude has no input
# box, so nothing can be typed into it.
__proc_headless() {
  local __a
  [ -r "/proc/$1/cmdline" ] || return 1
  while IFS= read -r -d '' __a; do
    case "$__a" in -p|--print) return 0 ;; esac
  done < "/proc/$1/cmdline" 2>/dev/null
  return 1
}

# __mux_backend: see the section comment; empty when there is none. A headless
# claude (__proc_headless) has none either. TMUX,
# TMUX_PANE, STY and WINDOW come from the hook's own environment when any of
# them is set there, else all four from /proc/<claude pid>/environ. With both
# multiplexers present, the first of claude's ancestors named tmux* or
# screen*/SCREEN* wins (screen when none is found). The chosen one must host
# claude (one tmux call for the pane pid); an unknown claude pid, a failed
# query or a mismatch means no backend.
__mux_backend() {
  local __pid __kv __t='' __tp='' __sty='' __w='' __has_t=0 __has_s=0 __p __i __c
  __pid="$(__proc_claude_pid)"
  [ -n "$__pid" ] || return 0
  __proc_headless "$__pid" && return 0
  if [ -n "${TMUX:-}${TMUX_PANE:-}${STY:-}${WINDOW:-}" ]; then
    __t="${TMUX:-}" __tp="${TMUX_PANE:-}" __sty="${STY:-}" __w="${WINDOW:-}"
  elif [ -r "/proc/$__pid/environ" ]; then
    while IFS= read -r -d '' __kv; do
      case "$__kv" in
        TMUX=*) __t="${__kv#TMUX=}" ;;
        TMUX_PANE=*) __tp="${__kv#TMUX_PANE=}" ;;
        STY=*) __sty="${__kv#STY=}" ;;
        WINDOW=*) __w="${__kv#WINDOW=}" ;;
      esac
    done < "/proc/$__pid/environ" 2>/dev/null
  fi
  __t="${__t%%,*}"
  [ -n "$__t" ] && [ -n "$__tp" ] && command -v tmux >/dev/null 2>&1 && __has_t=1
  [ -n "$__sty" ] && [ -n "$__w" ] && command -v screen >/dev/null 2>&1 && __has_s=1
  if [ "$__has_t" = 1 ] && [ "$__has_s" = 1 ]; then
    __has_t=0
    __p="$__pid"
    for ((__i = 0; __i < 64; __i++)); do
      [ -n "$__p" ] || break
      __p="$(__proc_ppid "$__p")" || break
      [ "$__p" -gt 1 ] || break
      __c="$(__proc_comm "$__p")"
      case "$__c" in
        tmux*) __has_t=1; __has_s=0; break ;;
        screen*|SCREEN*) break ;;
      esac
    done
  fi
  if [ "$__has_t" = 1 ]; then
    __p="$(tmux -S "$__t" display-message -p -t "$__tp" '#{pane_pid}' 2>/dev/null)" \
      && __proc_hosts "$__p" "$__pid" && printf 'tmux %s %s' "$__t" "$__tp"
  elif [ "$__has_s" = 1 ]; then
    __proc_hosts "${__sty%%.*}" "$__pid" && printf 'screen %s %s' "$__sty" "$__w"
  fi
  return 0
}
