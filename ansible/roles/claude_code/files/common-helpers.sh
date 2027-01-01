# Sourced, never executed, by statusline.sh and by smart-compact-common.sh. Only
# what the statusline also uses lives here, so the statusline works installed
# alone. No top-level set/trap/exit/stdin read: statusline.sh sources it under
# `set -u`.

# ---- constants the statusline reads too (the rest: smart-compact-common.sh) ----
SMART_COMPACT_WARN_TASKS=4
SMART_COMPACT_RATE_SAMPLES=5
SMART_COMPACT_SENT_TTL_SEC=120
SMART_COMPACT_COMPACT_TTL_SEC=900

# The tests override it through the environment.
SMART_COMPACT_ROUND_POLL_SEC="${SMART_COMPACT_ROUND_POLL_SEC:-15}"

# stopped's timeout is Claude Code's idle_prompt threshold plus the grace (__stopped_ttl). The
# 80 is that sum for the default threshold, used when the setting cannot be read.
SMART_COMPACT_IDLE_GRACE_SEC=20
SMART_COMPACT_STOPPED_TTL_SEC=80

# The queued /compact never ran when stopping is older than this.
SMART_COMPACT_STOPPING_TTL_SEC=120

# The statusline's line and `smart-compact status`'s note while not_resent is set.
SMART_COMPACT_NOT_RESENT_TEXT="Your message wasn't resent: your earlier unsent text is above it in the box"

# __planned_box_wait_phase <phase>: one of the planned phases in which a live box_wait_pid is the planned flow
# waiting for the input box (to-compact and continuing: its typed /compact or 繼續 to show, or the user in tmux's
# copy mode; stopped: the user in copy mode). Such a phase does not time out while that process runs, and the
# process waits for that phase only.
__planned_box_wait_phase() {
  case "$1" in to-compact|continuing|stopped) return 0 ;; esac
  return 1
}

# ---- paths ----
# These only print; callers mkdir.

# __tmp_dir: the directory every temp file of smart compact lives under. A function, not a variable:
# the tests set SC_TMP_BASE after sourcing.
__tmp_dir() { printf '%s' "${SC_TMP_BASE:-/tmp/claude-$(id -u)}"; }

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
  local translated
  translated="$(__translated_path "${1:-}")"
  [ -n "$translated" ] && [ -n "${2:-}" ] || return 0
  printf '%s' "$(__tmp_dir)/$translated/$2"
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
  printf '%s' "$(__tmp_dir)/$key"
}

# ---- JSON ----
# __json_parser: what parses JSON here, as the first argument of __context_parse, __hot_parse and
# __session_parse: nothing for jq, else python3, else a `python` that is version 3. 1 when none.
__json_parser() {
  command -v jq >/dev/null 2>&1 && return 0
  if command -v python3 >/dev/null 2>&1; then printf python3
  elif command -v python >/dev/null 2>&1 && python -c 'import sys; sys.exit(sys.version_info[0] < 3)' 2>/dev/null; then printf python
  else return 1
  fi
}

# ---- state file and phase timeouts ----
# <session dir>/smart-compact-state, key=value lines read into SC_<key> (the fields are in
# docs/smart-compact.md). Readers take no lock: every write is a temp file plus mv.

__SC_STATE_KEYS="phase kind phase_at skip skip_key skip_win skip_resets pause user_compact suppress suppress_key suppress_win suppress_resets suppress_takeover dirty ledger ledger_done last_record_ledger armed_key armed_win armed_resets cheap_obs inputbox_fail pending_inject stop_pending interrupted pc_pid pc_start held ahead box_wait_pid box_wait_start not_resent mux"
__SC_STATE_NUMERIC=" phase_at skip skip_resets pause user_compact suppress suppress_resets suppress_takeover dirty ledger_done armed_resets inputbox_fail stop_pending interrupted pc_pid pc_start held ahead box_wait_pid box_wait_start not_resent "

# Sets every SC_<key>, with defaults for anything missing or malformed. Parsed line by line,
# never sourced: values may hold spaces and are not trusted.
__state_read() {
  local __k __line __v
  SC_phase=standby SC_kind='' SC_phase_at=0 SC_skip=0 SC_skip_key='' SC_skip_win='' SC_skip_resets=0 SC_pause=0 SC_user_compact=0 SC_suppress=0 SC_suppress_key='' SC_suppress_win=''
  SC_suppress_resets=0 SC_suppress_takeover=0 SC_dirty=0 SC_ledger='' SC_ledger_done=0 SC_last_record_ledger='' SC_armed_key='' SC_armed_win='' SC_armed_resets=0
  SC_cheap_obs='' SC_inputbox_fail=0 SC_pending_inject='' SC_stop_pending=0 SC_interrupted=0 SC_pc_pid=0 SC_pc_start=0 SC_held=0 SC_ahead=0 SC_box_wait_pid=0 SC_box_wait_start=0 SC_not_resent=0 SC_mux=''
  [ -n "${1:-}" ] && [ -r "$1/smart-compact-state" ] || return 0
  while IFS= read -r __line || [ -n "$__line" ]; do
    case "$__line" in *=*) ;; *) continue ;; esac
    __k="${__line%%=*}"
    __v="${__line#*=}"
    case " $__SC_STATE_KEYS " in *" $__k "*) ;; *) continue ;; esac
    case "$__SC_STATE_NUMERIC" in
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
    printf -v "SC_$__k" '%s' "$__v"
  done < "$1/smart-compact-state" 2>/dev/null
  # A stray write may leave standby with a kind; neither flow may then think it owns anything.
  [ "$SC_phase" != standby ] || SC_kind=''
  return 0
}

# __window_holds <stored key> <stored win> <stored resets> <key> <r5> <r7> [<tol>]: 0 while <key> is the
# stored account and the reset of the stored window (r5 for 5h, r7 for 7d) is within <tol> seconds (3 by
# default) of the stored one, else 1. What cannot be compared holds (nothing stored, no key or `-`, a
# window other than 5h/7d, a reset that is not a number), so one helper call without data does not end
# a skip or a suppress.
__window_holds() {
  local r t="${7:-3}"
  [ -n "${1:-}" ] && [ -n "${4:-}" ] && [ "$4" != - ] || return 0
  [ "$4" = "$1" ] || return 1
  case "${2:-}" in 5h) r="${5:-}" ;; 7d) r="${6:-}" ;; *) return 0 ;; esac
  [[ "$r" =~ ^[0-9]+$ ]] || return 0
  [[ "$t" =~ ^[0-9]+$ ]] || t=3
  [ $(( r - ${3:-0} )) -le "$t" ] && [ $(( ${3:-0} - r )) -le "$t" ]
}

# __skip_holds <key> <r5> <r7> [<tol>]: 0 while the skip in SC_* still holds for this account and
# window (__window_holds).
__skip_holds() {
  [ "${SC_skip:-0}" = 1 ] || return 1
  __window_holds "${SC_skip_key:-}" "${SC_skip_win:-}" "${SC_skip_resets:-0}" "${1:-}" "${2:-}" "${3:-}" "${4:-}"
}

# __phase_set <new>: only changes SC_*; the caller writes. Standby clears kind, pc_pid, held and the
# forced flow's fields; any other phase fills in kind=planned when it is empty. Leaving `paused` uses
# the pause flag up.
__phase_set() {
  [ "${SC_phase:-standby}" != paused ] || [ "$1" = paused ] || SC_pause=0
  # (a process waiting for the box in a __planned_box_wait_phase waits for that phase only; a process another phase
  # left there, such as a nudge's stash follower from armed, is not one of stopped's)
  if [ "$1" != "${SC_phase:-standby}" ] && { __planned_box_wait_phase "${SC_phase:-standby}" || [ "$1" = stopped ]; }; then
    SC_box_wait_pid=0 SC_box_wait_start=0
  fi
  SC_phase="$1"
  SC_phase_at="$(date +%s)"
  SC_pending_inject=''
  if [ "$1" = standby ]; then
    SC_user_compact=0
    SC_kind=''
    SC_stop_pending=0 SC_interrupted=0 SC_pc_pid=0 SC_pc_start=0 SC_held=0 SC_ahead=0 SC_box_wait_pid=0 SC_box_wait_start=0   # nothing the forced flow carried survives standby
  elif [ -z "${SC_kind:-}" ]; then
    SC_kind=planned
  fi
  return 0
}

# ---- the account requests use ----
# While an account is pinned (cswap's claude_swap/pin.py `stands`), ~/.claude.json names the pinned one;
# requests use the active one in cswap's sequence.json.

# __request_account: "<key>", "<email>" and "<alias>" of the account requests use, one line each (<key> as
# __obs_key prints it). rc 1 when the config file is the one to ask: CLAUDE_CONFIG_DIR is set (its own login),
# nothing is pinned, no cswap, or its files name no account. Hooks call this often: keep the unpinned path to
# file tests (only a pin-proxy/ without an identity file reads the settings).
__request_account() {
  local data xdg="${XDG_DATA_HOME:-}" id=0 main=/dev/null loc=/dev/null py out
  [ -z "${CLAUDE_CONFIG_DIR:-}" ] || return 1
  # (cswap expands a leading ~ itself before it asks whether the path is absolute)
  case "$xdg" in '~'|'~/'*) xdg="$HOME${xdg#\~}" ;; esac
  case "$xdg" in /*) data="$xdg/claude-swap" ;; *) data="$HOME/.local/share/claude-swap" ;; esac
  # (pin-proxy/ stays after `cswap pin --clear`, so it alone does not say that a pin stands)
  [ -d "$data/pin-proxy" ] && [ -r "$data/sequence.json" ] || return 1
  command -v cswap >/dev/null 2>&1 || [ -x "$HOME/.local/bin/cswap" ] || return 1
  if [ -e "$data/pin-proxy/pin-identity.json" ]; then
    id=1
  else
    [ ! -e "$data/pin-cleared" ] || return 1
    [ ! -r "$data/settings.json" ] || main="$data/settings.json"
    [ ! -r "$data/settings.local.json" ] || loc="$data/settings.local.json"
    [ "$main$loc" != /dev/null/dev/null ] || return 1
  fi
  py="$(__json_parser)" || return 1
  if [ -z "$py" ]; then
    # (-s: a file that is not exactly one JSON document names no account)
    out="$(jq -rs --argjson id "$id" --rawfile main "$main" --rawfile loc "$loc" '
      def obj: (fromjson? // {}) | if type == "object" then . else {} end;
      def clean: gsub("[^A-Za-z0-9._@+-]"; "_");
      def line: tostring | gsub("[[:cntrl:]]"; "");
      (if length == 1 then .[0] else empty end)
      | ($main | obj) as $m | ($loc | obj) as $l
      | (if ($l | has("remoteControl") | not) then $m.remoteControl
         elif ($m.remoteControl | type) == "object" and ($l.remoteControl | type) == "object"
         then $m.remoteControl + $l.remoteControl
         else $l.remoteControl end) as $rc
      | if $id == 1 or ($rc | (type == "object" and (.pinnedEmail | type == "string" and . != ""))) then . else empty end
      | .accounts[.activeAccountNumber | tostring] as $a
      | if ($a.email // "") == "" then empty
        else "\($a.email | clean)-\(if ($a.organizationUuid // "") == "" then "personal" else ($a.organizationUuid | clean) end)",
          ($a.email | line), ($a.alias // "" | line) end' "$data/sequence.json" 2>/dev/null)" || return 1
  else
    out="$(SC_ID="$id" SC_MAIN="$main" SC_LOCAL="$loc" SC_SEQ="$data/sequence.json" "$py" - <<'PYEOF' 2>/dev/null
import json, os, re, sys
def obj(path):
    try:
        with open(path, encoding='utf-8') as f:
            d = json.load(f)
    except (OSError, ValueError):
        return {}
    return d if isinstance(d, dict) else {}
def clean(x):
    return re.sub(r'[^A-Za-z0-9._@+-]', '_', x)
def line(x):
    return re.sub(r'[\x00-\x1f\x7f-\x9f]', '', str(x))
if os.environ['SC_ID'] != '1':
    main, loc = obj(os.environ['SC_MAIN']), obj(os.environ['SC_LOCAL'])
    rc = main.get('remoteControl')
    if 'remoteControl' in loc:
        over = loc['remoteControl']
        rc = dict(rc, **over) if isinstance(rc, dict) and isinstance(over, dict) else over
    email = rc.get('pinnedEmail') if isinstance(rc, dict) else None
    if not (isinstance(email, str) and email):
        sys.exit(1)
with open(os.environ['SC_SEQ'], encoding='utf-8') as f:
    seq = json.load(f)
a = seq['accounts'][str(seq.get('activeAccountNumber'))]
e, o = a.get('email') or '', a.get('organizationUuid') or ''
if not e:
    sys.exit(1)
key = '%s-%s' % (clean(e), clean(o) if o else 'personal')
sys.stdout.buffer.write(('%s\n%s\n%s\n' % (key, line(e), line(a.get('alias') or ''))).encode('utf-8'))
PYEOF
)" || return 1
  fi
  [ -n "$out" ] || return 1
  printf '%s' "$out"
}

# __obs_key: the account key (the helper's rule: <email>-<organizationUuid or personal>,
# [^A-Za-z0-9._@+-] -> _) of the account requests use: __request_account's, else that of the config file the
# statusline's __oauth_login reads, same lookup order. Nothing when unknown.
__obs_key() {
  local home cfg py req
  if req="$(__request_account)"; then printf '%s' "${req%%$'\n'*}"; return 0; fi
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
    SC_CFG="$cfg" "$py" - <<'PYEOF' 2>/dev/null
import json, os, re
def clean(x):
    return re.sub(r'[^A-Za-z0-9._@+-]', '_', str(x))
try:
    with open(os.environ['SC_CFG'], encoding='utf-8') as f:
        a = json.load(f).get('oauthAccount') or {}
    e, o = a.get('emailAddress') or '', a.get('organizationUuid') or ''
    if e:
        print('%s-%s' % (clean(e), clean(o) if o else 'personal'), end='')
except Exception:
    pass
PYEOF
  fi
}

# __obs_now: "<key> <r5> <r7>" of the active account without asking cswap (the resets from the
# statusline's usage hint); nothing when either is missing.
__obs_now() {
  local key r5='' r7='' _x
  key="$(__obs_key)"
  [[ "$key" =~ ^[A-Za-z0-9._@+-]+$ ]] || return 0
  { read -r _x r5 _x r7 _x < "${HWAP_HINT_DIR:-/tmp/claude-$(id -u)}/usage-$key"; } 2>/dev/null
  [[ "$r5" =~ ^[0-9]+$ && "$r7" =~ ^[0-9]+$ ]] || return 0
  printf '%s %s %s' "$key" "$r5" "$r7"
}

# ---- the round board, as far as the statusline reads it ----
__round_file() { printf '%s/smart-compact-round' "$(__tmp_dir)"; }

# __round_put <sessionId> <state> <epoch>: sets that session's line in RB_sessions (one per session).
__round_put() {
  local out='' s st e
  while read -r s st e; do
    [ -n "$s" ] && [ "$s" != "$1" ] && out+="$s $st $e"$'\n'
  done <<< "$RB_sessions"
  RB_sessions="${out}$1 $2 $3"
}

# A function that must leave the caller's board variables alone declares `local $__RB_VARS`
# (unquoted on purpose), so a new field is added here and in __round_read, and nowhere else.
__RB_VARS="RB_exists RB_started RB_failed RB_switching_sid RB_switching_at RB_sessions RB_gen RB_id RB_checked RB_forced"

# __round_read: reads the board into RB_*; RB_exists is 0 or 1, RB_checked and RB_forced 0 when the
# board has none, RB_sessions one `<sessionId> <state> <epoch>` per line. Always 0, prints nothing.
# Without the lock the result is only good for a decision that can be taken back.
__round_read() {
  local file line kw a b c extra have=0
  RB_exists=0 RB_started=0 RB_failed='' RB_switching_sid='' RB_switching_at=0 RB_sessions='' RB_gen='' RB_id='' RB_checked=0 RB_forced=0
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
      forced)
        case "$a" in ''|*[!0-9]*) continue ;; esac
        [ "${#a}" -le 15 ] && [ -z "$b" ] || continue
        RB_forced=$((10#$a)) ;;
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
    RB_started=0 RB_failed='' RB_switching_sid='' RB_switching_at=0 RB_sessions='' RB_gen='' RB_id='' RB_checked=0 RB_forced=0
  fi
  return 0
}

# __account_names <list> <emails> <prefix>: how the accounts of the comma separated <list> are shown,
# as "a, b": the email `hwap-helper.sh emails` printed for the number, followed by " (account
# <number>)" when another number has the same one, else <prefix><number>. No control character of an
# email is printed: the result goes to a terminal.
__account_names() {
  local num n email own name out=""
  for num in ${1//,/ }; do
    own="" name="$3$num"
    while read -r n email; do
      if [ "$n" = "$num" ] && [ -n "$email" ]; then own="$email"; break; fi
    done <<< "$2"
    if [ -n "$own" ]; then
      name="${own//[[:cntrl:]]/}"
      while read -r n email; do
        if [ "$n" != "$num" ] && [ "$email" = "$own" ]; then name+=" (account $num)"; break; fi
      done <<< "$2"
    fi
    out+="${out:+, }$name"
  done
  printf '%s' "$out"
}

# __round_list_file <sessionId>: the path of that session's list file (written without the board's
# lock: each is its session's own). A session id that cannot end a file name (empty, `/` or white
# space in it) has none: nothing printed, rc 1. The writer, the dropper and the statusline all go by
# this one rule.
__round_list_file() {
  case "${1:-}" in ''|*/*|*[[:space:]]*) return 1 ;; esac
  printf '%s/smart-compact-round-list.%s' "$(__tmp_dir)" "$1"
}

# __round_list_read <sessionId> <id> <now>: the detail lines of that session's list file, only when
# it is that of the round <id> and at most 2 * SMART_COMPACT_ROUND_POLL_SEC + 5 seconds old: a gate
# has many exits and not all of them clear the file. 0 when it printed a line. A POLL that is not a
# plain integer counts as its integer part. Takes no lock.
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

# __planned_owns: on SC_*, true when the planned flow may act on the phase: standby, or any phase
# the forced flow does not own. An empty kind outside standby counts as planned's, so a stray
# state still gets its timeout.
__planned_owns() {
  [ "${SC_phase:-standby}" = standby ] || [ "${SC_kind:-}" != forced ]
}

# __forced_owns: on SC_*, true for kind=forced with one of the forced flow's phases. Any other
# kind=forced (an armed phase, say) is nobody's.
__forced_owns() {
  [ "${SC_kind:-}" = forced ] || return 1
  case "${SC_phase:-standby}" in queued|stopping|compacting|waiting) return 0 ;; *) return 1 ;; esac
}

# __stopped_ttl: stopped's timeout in seconds, Claude Code's messageIdleNotifThresholdMs (rounded
# up) plus SMART_COMPACT_IDLE_GRACE_SEC. Claude Code reads the setting from
# <CLAUDE_CONFIG_DIR or ~>/.claude.json only, so a legacy .config.json next to it (which __obs_key
# prefers for the account) does not hide it. Anything unreadable gives SMART_COMPACT_STOPPED_TTL_SEC.
__stopped_ttl() {
  local cfg="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" py v=''
  if [ -f "$cfg" ] && [ -r "$cfg" ] && py="$(__json_parser)"; then
    if [ -z "$py" ]; then
      v="$(jq -r 'if type == "object" then .messageIdleNotifThresholdMs else null end
        | if type == "number" and . >= 0 then (. / 1000 | ceil) else empty end' "$cfg" 2>/dev/null)"
    else
      v="$(SC_CFG="$cfg" "$py" - <<'PYEOF' 2>/dev/null
import json, math, os
try:
    with open(os.environ['SC_CFG'], encoding='utf-8') as f:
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

# __phase_ttl <planned|forced> <phase>: the seconds rows of __phase_expired's table. rc 1 for a phase of
# that flow with no timeout in seconds. Keyed by the flow too, so a stray state, like kind=planned in
# stopping, does not start to time out.
__phase_ttl() {
  case "$1:$2" in
    planned:to-compact|planned:continuing) printf '%s' "$SMART_COMPACT_SENT_TTL_SEC" ;;
    planned:compacting|forced:compacting) printf '%s' "$SMART_COMPACT_COMPACT_TTL_SEC" ;;
    planned:stopped) __stopped_ttl ;;
    forced:stopping) printf '%s' "$SMART_COMPACT_STOPPING_TTL_SEC" ;;
    *) return 1 ;;
  esac
}

# __suppress_from_armed: suppress=1 for the account and window armed_* holds, not a takeover's; only
# changes SC_*.
__suppress_from_armed() {
  SC_suppress=1 SC_suppress_key="$SC_armed_key" SC_suppress_win="$SC_armed_win" SC_suppress_resets="$SC_armed_resets" SC_suppress_takeover=0
}

# __phase_ttl_check <now>: on SC_*, under the caller's lock. A planned phase that outlived its
# timeout goes back to standby with suppress=1. armed_* is copied rather than asking the helper,
# because the helper must not run under the lock. 0 when it expired one.
__phase_ttl_check() {
  __planned_owns || return 1
  __phase_expired planned "$1" "$SC_phase" "$SC_phase_at" "${SC_pc_pid:-0}" "${SC_pc_start:-0}" "${SC_box_wait_pid:-0}" "${SC_box_wait_start:-0}" || return 1
  __suppress_from_armed
  __phase_set standby
  return 0
}

# __pid_alive <pid> [<start>]: true while <pid> runs (not a zombie) and, when <start> is known, still
# has that start time, so a reused pid does not count.
__pid_alive() {
  local __s
  kill -0 "$1" 2>/dev/null || return 1
  # (a zombie has exited: nothing reaps an orphan under a pid 1 that waits only for its own child)
  { read -r __s < "/proc/$1/stat"; } 2>/dev/null || return 1
  __s="${__s##*) }"
  [ "${__s%% *}" != Z ] || return 1
  case "${2:-0}" in 0) return 0 ;; esac
  [ "$(__proc_start "$1")" = "$2" ]
}

# __phase_expired <planned|forced> <now> <phase> <phase_at> <pc_pid> <pc_start> [<box_wait_pid>
# [<box_wait_start>]]: the timeout table of both flows, on values passed in (the forced flow has
# FORCED_*, the planned flow and the statusline SC_*). 0 when the phase outlived its timeout. A waiting
# whose PostCompact is gone has (SIGKILL runs no trap). The forced queued has no timeout, because a
# long tool call or a subagent may keep the turn going for any length of time. The planned to-compact
# and continuing do not run out while <box_wait_pid> runs (the key typed for them waits for the box to
# show it, up to SMART_COMPACT_TYPED_WAIT_SEC), nor does stopped (its follower waits for the user in
# tmux's copy mode); without it their seconds apply.
__phase_expired() {
  local ttl
  case "$1:$3:${7:-0}" in
    forced:queued:0|forced:stopping:0) ;;
    forced:queued:*|forced:stopping:*) ! __pid_alive "$7" "${8:-0}"; return ;;
    planned:*)
      if [ "${7:-0}" != 0 ] && __planned_box_wait_phase "$3"; then ! __pid_alive "$7" "${8:-0}" || return 1; fi ;;
  esac
  if [ "$3" = waiting ]; then
    { [ -n "$5" ] && [ "$5" != 0 ]; } || return 0
    ! __pid_alive "$5" "${6:-0}"
    return
  fi
  ttl="$(__phase_ttl "$1" "$3")" || return 1
  [ $(( $2 - $4 )) -gt "$ttl" ]
}

# __phase_display <session_dir> <now>: the phase the statusline shows, standby when it is expired or
# there is no state. One read decides the owner and the phase, in a subshell so the caller's SC_*
# stay untouched.
__phase_display() {
  (
    __state_read "$1"
    if __forced_owns; then
      # (0: the forced flow records no start time for its PostCompact)
      if __phase_expired forced "$2" "$SC_phase" "$SC_phase_at" "$SC_pc_pid" 0 "$SC_box_wait_pid" "$SC_box_wait_start"; then printf standby; else printf '%s' "$SC_phase"; fi
    else
      # kind=forced with a planned-only phase is nobody's: it expires by the planned rules.
      __planned_owns || SC_kind=planned
      __phase_ttl_check "$2" >/dev/null
      printf '%s' "$SC_phase"
    fi
  )
}

# ---- ledger and budget ----

# __ledger_done <ledger>: distinct N in "Task N: complete" lines (a rerun of task-done adds a line).
# 0 when unreadable.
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

# __ledger_plan <ledger>: the plan's physical absolute path, or empty. From the plan-path file next to
# the ledger (superpowers' sdd-workspace), else the ledger's first line "# SDD ledger — plan: <path>".
# A relative path is tried against the ledger's repo root, then the ledger's directory.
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

# __budget_tasks <hist> <current_line> <accounts_text>: "<n> <win>" (the smaller window, 5h on a
# tie) or "unknown -", no trailing newline. Read-only. <current_line> is the helper's `current` line,
# <accounts_text> its `accounts` output.
__budget_tasks() {
  local __hist="$1" __cur="${2:-}" __acc="${3:-}"
  local __tag __key __p5 __r5 __p7 __r7 __thr5 __thr7 __rest
  read -r __tag __key __p5 __r5 __p7 __r7 __thr5 __thr7 __rest <<< "$__cur"
  if [ "$__tag" != usage ] || [ -z "$__key" ] || [ "$__key" = - ]; then
    printf 'unknown -'
    return 0
  fi
  [ -r "$__hist" ] || __hist=/dev/null
  SC_ACC="$__acc" awk -F'\t' -v key="$__key" -v p5="$__p5" -v p7="$__p7" -v t5="$__thr5" -v t7="$__thr7" \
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
      n = split(ENVIRON["SC_ACC"], L, "\n")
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

# ---- processes and the multiplexer ----
# A backend is `tmux <socket> <pane>`. Every tmux call names the socket (-S) and the pane (-t), so keys
# and captures only reach this session's pane.
# Only builtins read /proc, so a missing binary is noticed before any call.

# __proc_ppid <pid>: field 4 of /proc/<pid>/stat, counted after the last ')' because comm can hold
# spaces and parens.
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

# $SC_CLAUDE_PID when set, else the nearest ancestor of $$ named claude, else empty.
__proc_claude_pid() {
  local __p="$$" __i
  if [ -n "${SC_CLAUDE_PID:-}" ]; then printf '%s' "$SC_CLAUDE_PID"; return 0; fi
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

# __proc_headless <pid>: true for a claude started with -p/--print, which has no input box.
__proc_headless() {
  local __a
  [ -r "/proc/$1/cmdline" ] || return 1
  while IFS= read -r -d '' __a; do
    case "$__a" in -p|--print) return 0 ;; esac
  done < "/proc/$1/cmdline" 2>/dev/null
  return 1
}

# __mux_backend: the backend, empty when there is none (also for a headless claude, and for a claude
# run in screen). TMUX and TMUX_PANE come from the hook's environment when either is set there, else
# both from /proc/<claude pid>/environ. The pane must host claude (its pane pid is claude or an
# ancestor), with no process named screen or SCREEN between them: a claude in a screen started inside
# a tmux pane inherits TMUX, and while screen's first attacher runs, the pane is still an ancestor
# (pane shell -> screen attacher -> SCREEN -> shell -> claude), but keys sent to the pane go to
# whichever screen window is shown. Anything unknown means none.
__mux_backend() {
  local __pid __kv __t='' __tp='' __p __q __i
  __pid="$(__proc_claude_pid)"
  [ -n "$__pid" ] || return 0
  __proc_headless "$__pid" && return 0
  if [ -n "${TMUX:-}${TMUX_PANE:-}" ]; then
    __t="${TMUX:-}" __tp="${TMUX_PANE:-}"
  elif [ -r "/proc/$__pid/environ" ]; then
    while IFS= read -r -d '' __kv; do
      case "$__kv" in
        TMUX=*) __t="${__kv#TMUX=}" ;;
        TMUX_PANE=*) __tp="${__kv#TMUX_PANE=}" ;;
      esac
    done < "/proc/$__pid/environ" 2>/dev/null
  fi
  __t="${__t%%,*}"
  [ -n "$__t" ] && [ -n "$__tp" ] && command -v tmux >/dev/null 2>&1 || return 0
  __p="$(tmux -S "$__t" display-message -p -t "$__tp" '#{pane_pid}' 2>/dev/null)" \
    && __proc_hosts "$__p" "$__pid" || return 0
  __q="$__pid"
  for ((__i = 0; __i < 64; __i++)); do
    [ "$__q" = "$__p" ] && break
    case "$(__proc_comm "$__q")" in screen|SCREEN) return 0 ;; esac
    __q="$(__proc_ppid "$__q")" || return 0
  done
  printf 'tmux %s %s' "$__t" "$__tp"
  return 0
}
