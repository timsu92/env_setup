# The smart compact library, sourced (never executed) by the two flow scripts and the
# smart-compact command. It sources the rest of the library from its own directory.
# No top-level set/trap/exit/stdin read. When it cannot load, it says why on stderr and returns 1, so a
# caller adds no message of its own.

case "${BASH_SOURCE[0]}" in */*) __sc_dir="${BASH_SOURCE[0]%/*}" ;; *) __sc_dir=. ;; esac
for __sc_lib in common-helpers.sh smart-compact-input-field.sh smart-compact-round.sh smart-compact-gate.sh; do
  [ -r "$__sc_dir/$__sc_lib" ] || { echo "smart-compact: $__sc_lib not found" >&2; return 1; }
  # shellcheck source=/dev/null
  . "$__sc_dir/$__sc_lib" || return 1
done
unset __sc_dir __sc_lib
# The role replaces common-helpers.sh last, so for a moment an older one can sit next to this file. It
# may read the state into other variable names, and a hook would then write back a state it never read.
# What is checked is the functions, the newest state field and the newest board field this library needs.
declare -F __progress_counts >/dev/null && declare -F __request_account >/dev/null \
  && [[ " ${__SC_STATE_KEYS:-} " == *" marker_up "* ]] && [[ " ${__RB_VARS:-} " == *" RB_forced "* ]] \
  || { echo "smart-compact: common-helpers.sh is older than smart-compact-common.sh" >&2; return 1; }

# ---- constants (the statusline's own are in common-helpers.sh, each flow's own in its script) ----
# How often a waiting gate asks the helper again while it keeps its last "switch" answer.
SMART_COMPACT_ROUND_ASK_SEC="${SMART_COMPACT_ROUND_ASK_SEC:-120}"

# A `switching` claim that old is dead. The owner refreshes it right before `cswap switch`, so it has
# to outlast that (30 + 5 s) and the helper's `accounts` confirmation (30 + 5 s), with room to spare.
SMART_COMPACT_SWITCH_CLAIM_TTL_SEC="${SMART_COMPACT_SWITCH_CLAIM_TTL_SEC:-120}"
SMART_COMPACT_MIN_CONTEXT=200000
SMART_COMPACT_CACHE_TTL_SEC=3600

# Claude Code's idle compaction compacts by itself at 10 % left, and a waiting gate re-asks every
# 120 s (about 3.3 % of an hour); the rest is a margin.
SMART_COMPACT_NUDGE_SOON_PCT=18

# ---- what the screen shows around the input box ----
# Byte-based awk EREs (LC_ALL=C): a multibyte character must stand on its own or in an alternation,
# never in a bracket. The texts are Claude Code's, see docs/smart-compact.md.
SMART_COMPACT_STASH_HINT_RE='draft stashed'

# `─── ↑ 31 more ───`: the box's text is taller than the box, the ❯ row may be scrolled out.
SMART_COMPACT_BOX_MORE_RE='(↑|↓) [0-9]+ more'

# The whole line must match (a narrow pane drops " · ctrl+s to stash"), so the same words inside other
# output do not count.
SMART_COMPACT_DIALOG_SEND_RE='^ *(Send or clear your message to answer|You can answer in a moment)( · .*)? *$'

# Matched case-insensitively: Claude Code has written both `Esc to cancel` and `esc to cancel`.
SMART_COMPACT_DIALOG_HINT_RE='do you want to proceed\?|tab to amend|esc to cancel|enter to select|enter to submit|type something else'

# The dialog's footer: the hints only count in this many last non-empty lines, and only with no box.
SMART_COMPACT_DIALOG_FOOTER_LINES=3

# The whole line must be Claude Code's, because a tool result whose first line starts with `Queued`
# is drawn under the same `  ⎿  `. A narrow pane may cut the hint.
SMART_COMPACT_QUEUED_RE='^ *⎿ +Queued'
SMART_COMPACT_QUEUED_HINT=' · ctrl+x ctrl+s to send now'
SMART_COMPACT_QUEUED_BOX_RE='^Press up to edit queued messages *$'
SMART_COMPACT_PASTED_RE='\[Pasted text #[0-9]+( \+[0-9]+ lines)?\]'

# ---- cswap limits (the tests override them through the environment) ----
CSWAP_ADD_TIMEOUT_SEC="${CSWAP_ADD_TIMEOUT_SEC:-30}"
CSWAP_SWITCH_TIMEOUT_SEC="${CSWAP_SWITCH_TIMEOUT_SEC:-30}"

# A cswap that ignores TERM is killed this long after it (timeout -k), so the gate never waits forever.
CSWAP_KILL_AFTER_SEC="${CSWAP_KILL_AFTER_SEC:-5}"
CSWAP_ADD_RETRY_SEC="${CSWAP_ADD_RETRY_SEC:-600}"

# ---- copy texts (single-quoted: they contain backticks and CJK) ----
SMART_COMPACT_CONTINUE_TEXT='繼續'

# Sent in 繼續's place when the compact failed: the stop request and its "compact 之後系統會叫你繼續" are still in the
# conversation then, so 繼續 alone does not take them back.
SMART_COMPACT_FAILED_TEXT='compact 失敗了，系統已經直接切換帳號。先前要你停下、等 compact 的指示已經失效，請從剛才停下的地方接著做。'

# The reason of the block that hands the draft back (__send_draft_hook): Claude Code shows it to the user.
SMART_COMPACT_DRAFT_BLOCK_REASON='smart compact 正在自動送出 /compact 或「繼續」，這段輸入框草稿沒有送給 model，已經原樣放回輸入框。'

# Not the planned flow's text, which says the user is away and to go on: the user may well be at
# this idle session, and nothing is typed into it after this compact. Nor does it say to wait for the
# user: a message from another session has to be acted on right after this compact.
SMART_COMPACT_NUDGE_COMPACT_TEXT='這次 compact 是因為這台機器要切換帳號，趁這個 session 的 cache 還熱先壓縮，不是使用者要求的。摘要請保留目前做到哪裡、完成了什麼、每一個還在等使用者回答的問題。若有待接續 subagent，也保留名稱/id、停在哪、剩哪些單位。'

# ---- context size ----
# __context_ready <transcript_path>: 0 when the main conversation's context (input, cache read and
# cache creation tokens of the last non-sidechain assistant record) has reached
# SMART_COMPACT_MIN_CONTEXT, also when it cannot tell. 1 when there is no assistant record after the
# last compact boundary. Records whose three fields sum to 0 are Claude Code's <synthetic> ones and
# are skipped.
# The transcript can be tens of MB, so it is read from the end and the scan stops at the first
# answer. grep -F only picks candidate lines; the parser decides, because a marker string can sit in
# a nested object or a quoted tool result. Stopping takes three steps: the parser halts after its
# answer (jq 1.6's first() inside try does not stop), `head -n1` guards that, and since tac and grep
# only notice the closed pipe at their next write, the answer is read from a process substitution
# that first prints its own pid, which __context_stop then ends with everything below it. Not
# $(...), which would wait for the whole pipeline. The substitution sends its own stderr to
# /dev/null from inside: a redirect on a group around it would keep the caller's stderr open until
# the pipeline ends. Claude Code appends while this runs, so the scan is made again when the file's
# size changed.
__context_ready() {
  local t
  t="$(__context_tokens "${1:-}")"
  [ -n "$t" ] || return 0
  [ "$t" -ge "$SMART_COMPACT_MIN_CONTEXT" ]
}

# __context_tokens <transcript_path>: the size __context_ready compares, 0 when there is no
# assistant record after the last boundary. Nothing (rc 0) when it cannot tell: an empty answer is
# never a 0, which would make a session look small. Safe inside $(...), see __context_ready.
__context_tokens() {
  local res
  __scan_run "${1:-}" __context_scan || return 0
  res="${__SCAN_OUT%%$'\n'*}"
  # "boundary" and "none" (no answer in the file) are 0, a number is the
  # answer, anything else (the parser failed) is "cannot tell".
  case "$res" in
    boundary|none) printf '0\n' ;;
    ''|*[!0-9]*) ;;
    *) printf '%s\n' "$res" ;;
  esac
  return 0
}

# __scan_run <file> <scan function> [<last line>]: runs the scan of <file> (a transcript or the prompt
# history) in a process substitution and puts its answers in __SCAN_OUT: the first line, or up to <last
# line>. 1 when it cannot read the file or has no tool or parser. The stopping steps are those at __context_ready.
__scan_run() {
  local file="${1:-}" fn="$2" last="${3:-}" py="" size1 size2 tries=0 c fd spid line
  [ -n "$file" ] && [ -f "$file" ] && [ -r "$file" ] || return 1
  for c in tac tail wc grep head; do command -v "$c" >/dev/null 2>&1 || return 1; done
  py="$(__json_parser)" || return 1
  while :; do
    size1="$(wc -c < "$file" 2>/dev/null)"
    __SCAN_OUT='' spid=''
    if [ -z "$last" ]; then
      exec {fd}< <(exec 2>/dev/null; printf '%s\n' "$BASHPID"; "$fn" "$file" "$py" | head -n1)
    else
      exec {fd}< <(exec 2>/dev/null; printf '%s\n' "$BASHPID"; "$fn" "$file" "$py")
    fi
    IFS= read -r spid <&"$fd" || true
    while IFS= read -r line <&"$fd"; do
      __SCAN_OUT+="$line"$'\n'
      [ -z "$last" ] && break
      [ "$line" = "$last" ] && break
    done
    exec {fd}<&-
    __context_stop "$spid"
    size2="$(wc -c < "$file" 2>/dev/null)"
    [ "$size1" = "$size2" ] && break
    tries=$((tries + 1))
    [ "$tries" -lt 2 ] || break
  done
  return 0
}

# __context_stop <pid>: ends <pid> and everything below it when <pid> is a child of this shell. Only
# /proc is read, and nothing outside that tree is signalled: not the process group, not the hook.
__context_stop() {
  local root="$1" p s grew=1 list=" $1 "
  local -A par=()
  case "$root" in ''|*[!0-9]*) return 0 ;; esac
  kill -0 "$root" 2>/dev/null || return 0
  for p in /proc/[0-9]*; do
    p="${p#/proc/}"
    { read -r s < "/proc/$p/stat"; } 2>/dev/null || continue
    s="${s##*) }"; s="${s#* }"
    par[$p]="${s%% *}"
  done
  [ "${par[$root]:-}" = "$BASHPID" ] || return 0
  while [ "$grew" = 1 ]; do
    grew=0
    for p in "${!par[@]}"; do
      case "$list" in *" $p "*) continue ;; esac
      case "$list" in *" ${par[$p]} "*) list+="$p "; grew=1 ;; esac
    done
  done
  # shellcheck disable=SC2086  # a list of pids
  kill $list 2>/dev/null
  return 0
}

# __context_scan <file> <python or empty for jq>: answers, newest first; the first one counts: a
# number, "boundary", or "none".
__context_scan() {
  __tail_lines "$1" | __context_filter | __context_parse "$2"
}

# __tail_lines <file>: the lines newest first. A last line without its newline is still being written
# and tac would glue it to the one before it, so it is cut off.
__tail_lines() {
  local file="$1" plen=0
  [ -z "$(tail -c1 "$file")" ] || plen="$(tail -n1 "$file" | wc -c)"
  plen="${plen//[[:space:]]/}"
  case "$plen" in ''|*[!0-9]*) plen=0 ;; esac
  if [ "$plen" -gt 0 ]; then tac "$file" | tail -c +"$((plen + 1))"; else tac "$file"; fi
}

# __context_filter [<text>...]: stdin lines holding one of the texts. -a, so a tool result with binary
# data stays a line; a grep without it (BusyBox) is not used and the parser gets everything.
__context_filter() {
  local -a pats=()
  local t
  [ "$#" -gt 0 ] || set -- '"subtype":"compact_boundary"' '"type":"assistant"'
  for t in "$@"; do pats+=(-e "$t"); done
  if printf 'x\n' | grep -a --line-buffered -F -e x >/dev/null 2>&1; then
    grep -a --line-buffered -F "${pats[@]}"
  else
    cat
  fi
}

# __context_parse <python or empty for jq>: stdin lines to answers, ending with the first one.
__context_parse() {
  if [ -z "$1" ]; then
    jq -nrR --unbuffered '
      def n: if type == "number" then floor else 0 end;
      (inputs | (fromjson? // empty) | select(type == "object") | (try (
        if .type == "system" and .subtype == "compact_boundary" then "boundary"
        elif .type == "assistant" and .isSidechain != true then
          ((.message.usage // {}) | ((.input_tokens | n) + (.cache_read_input_tokens | n) + (.cache_creation_input_tokens | n))) | select(. > 0)
        else empty end
      ) catch empty) | (., halt)), "none"'
  else
    "$1" -c '
import json, sys
def n(v):
    return int(v) if isinstance(v, (int, float)) and not isinstance(v, bool) else 0
for raw in sys.stdin.buffer:
    try:
        d = json.loads(raw.decode("utf-8", "replace"))
    except ValueError:
        continue
    if not isinstance(d, dict):
        continue
    if d.get("type") == "system" and d.get("subtype") == "compact_boundary":
        print("boundary")
        break
    if d.get("type") == "assistant" and d.get("isSidechain") is not True:
        try:
            u = d["message"]["usage"]
            s = sum(n(u.get(k)) for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
        except Exception:
            continue
        if s > 0:
            print(s)
            break
else:
    print("none")
'
  fi
}

# ---- cache heat ----
# __cache_hot_until <transcript_path> [<sessionId>]: the epoch second the prompt cache goes cold, 0
# when cold or unknown. The rules for which records count are in docs/smart-compact.md. The scan
# stops at the newest main-thread api-request that has a time, because an away_summary before it is
# older; a timestamp GNU date cannot read is no record at all.
__cache_hot_until() {
  local line api='' away='' asst='' best=0 sid="${2:-}" btw
  if [ -z "$sid" ]; then sid="${1##*/}"; sid="${sid%.jsonl}"; fi
  btw="$(__btw_last "$sid")"
  __SCAN_OUT=''
  __scan_run "${1:-}" __hot_scan END || __SCAN_OUT=''
  while IFS= read -r line; do
    case "${line#? }" in ''|*[!0-9]*) continue ;; esac
    case "$line" in
      'A '*) [ -n "$api" ] || api="${line#A }" ;;
      'S '*) [ -n "$away" ] || away="${line#S }" ;;
      'M '*) [ -n "$asst" ] || asst="${line#M }" ;;
    esac
  done <<< "$__SCAN_OUT"
  if [ -n "$api" ] || [ -n "$away" ]; then
    best="${api:-0}"
    [ -z "$away" ] || [ "$away" -le "$best" ] || best="$away"
  elif [ -n "$asst" ]; then
    best="$asst"
  fi
  [ -z "$btw" ] || [ "$btw" -le "$best" ] || best="$btw"
  if [ "$best" -gt 0 ]; then printf '%s\n' $(( best + SMART_COMPACT_CACHE_TTL_SEC )); else printf '0\n'; fi
  return 0
}

# __history_file: Claude Code's prompt history (SMART_COMPACT_HISTORY_FILE for the tests).
__history_file() {
  printf '%s' "${SMART_COMPACT_HISTORY_FILE:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/history.jsonl}"
}

# __btw_last <sessionId>: the epoch second of that session's newest /btw, nothing when none. /btw
# uses the main conversation's cache but writes no transcript record, only a history line. Only the
# lines that hold /btw go to the parser, so a session that never used /btw costs a grep.
__btw_last() {
  local __BTW_SID="${1:-}" res
  [ -n "$__BTW_SID" ] || return 0
  __scan_run "$(__history_file)" __btw_scan || return 0
  res="${__SCAN_OUT%%$'\n'*}"
  case "$res" in ''|*[!0-9]*) return 0 ;; esac
  [ "${#res}" -le 15 ] || return 0
  printf '%s\n' "$res"
}

# __btw_scan <file> <python or empty for jq>: for the session in the caller's __BTW_SID.
__btw_scan() {
  __tail_lines "$1" | __context_filter '/btw' | __btw_parse "$2" "$__BTW_SID"
}

# __btw_parse <python or empty for jq> <sessionId>: the first /btw line of that session, "none" at the end.
__btw_parse() {
  if [ -z "$1" ]; then
    jq -nrR --unbuffered --arg sid "$2" '
      (inputs | (fromjson? // empty) | select(type == "object") | (try (
        # the /btw rule: keep in sync with the python branch below
        if .sessionId == $sid and (.display | type) == "string" and (.display | test("^/btw(\\s|$)"))
           and (.timestamp | type) == "number" and .timestamp > 0 then (.timestamp / 1000 | floor)
        else empty end
      ) catch empty) | (., halt)), "none"'
  else
    "$1" -I -u -c '
import json, math, re, sys
sid = sys.argv[1]
btw = re.compile(r"/btw(\s|$)")
for raw in sys.stdin.buffer:
    try:
        d = json.loads(raw.decode("utf-8", "replace"))
    except ValueError:
        continue
    if not isinstance(d, dict):
        continue
    # the /btw rule: keep in sync with the jq branch above
    s, t = d.get("display"), d.get("timestamp")
    if d.get("sessionId") != sid or not isinstance(s, str) or not btw.match(s):
        continue
    if isinstance(t, bool) or not isinstance(t, (int, float)) or not math.isfinite(t) or t <= 0:
        continue
    print(int(t // 1000))
    sys.stdout.flush()
    break
else:
    print("none")
' "$2"
  fi
}

# __cache_nearly_cold <hot_until> <now>: 0 when at most SMART_COMPACT_NUDGE_SOON_PCT of the TTL is left.
__cache_nearly_cold() {
  local hot="${1:-}" now="${2:-0}"
  case "$hot" in ''|*[!0-9]*) return 1 ;; esac
  case "$now" in ''|*[!0-9]*) now=0 ;; esac
  [ "${#hot}" -le 15 ] || return 1
  [ $(( (10#$hot - 10#$now) * 100 )) -le $(( SMART_COMPACT_CACHE_TTL_SEC * SMART_COMPACT_NUDGE_SOON_PCT )) ]
}

# __hot_scan <file> <python or empty for jq>: through the parser and __hot_convert, which ends the stream.
__hot_scan() {
  __tail_lines "$1" | __context_filter '"type":"api-request"' '"subtype":"away_summary"' '"type":"assistant"' | __hot_parse "$2" | __hot_convert
}

# __hot_parse <python or empty for jq>: "A|S|M <timestamp>" per record. It does not stop at the first
# "A": whether it counts depends on a timestamp date can read, which only __hot_convert can tell.
__hot_parse() {
  if [ -z "$1" ]; then
    jq -nrR --unbuffered '
      def ts: if (.timestamp | type) == "string" and (.timestamp | test("^[-0-9T:.+Z ]+$")) then .timestamp else empty end;
      inputs | (fromjson? // empty) | select(type == "object") | (try (
        # the main-thread querySource rule: keep in sync with the python branch below
        if .type == "api-request" and (.querySource | type) == "string"
           and (.querySource == "repl_main_thread" or (.querySource | startswith("repl_main_thread:"))) then "A " + ts
        elif .type == "system" and .subtype == "away_summary" then "S " + ts
        elif .type == "assistant" and .isSidechain != true then "M " + ts
        else empty end
      ) catch empty)'
  else
    "$1" -u -c '
import json, re, sys
ok = re.compile(r"[-0-9T:.+Z ]+")
for raw in sys.stdin.buffer:
    try:
        d = json.loads(raw.decode("utf-8", "replace"))
    except ValueError:
        continue
    if not isinstance(d, dict):
        continue
    t = d.get("timestamp")
    if not (isinstance(t, str) and ok.fullmatch(t)):
        continue
    # the main-thread querySource rule: keep in sync with the jq branch above
    qs = d.get("querySource")
    if d.get("type") == "api-request" and isinstance(qs, str) and (qs == "repl_main_thread" or qs.startswith("repl_main_thread:")):
        print("A " + t)
    elif d.get("type") == "system" and d.get("subtype") == "away_summary":
        print("S " + t)
    elif d.get("type") == "assistant" and d.get("isSidechain") is not True:
        print("M " + t)
'
  fi
}

# __hot_convert: the timestamps to epoch seconds by GNU date, dropping unreadable ones and every S or
# M after the first. It ends with "END" after the first "A": leaving closes the stream, and
# __scan_run then ends what is still scanning.
__hot_convert() {
  local line kind e got_s=0 got_m=0
  while IFS= read -r line; do
    kind="${line%% *}"
    case "$kind" in S) [ "$got_s" = 0 ] || continue ;; M) [ "$got_m" = 0 ] || continue ;; esac
    e="$(date -u -d "${line#? }" +%s 2>/dev/null)" || continue
    case "$e" in ''|*[!0-9]*) continue ;; esac
    printf '%s %s\n' "$kind" "$e"
    case "$kind" in A) break ;; S) got_s=1 ;; M) got_m=1 ;; esac
  done
  printf 'END\n'
}

# ---- state writes and locks ----
# __box_wait_mark <1|0> <pid> <session dir> [<pid it may replace>]: on the SC_* just read (under the caller's lock),
# box_wait_pid becomes <pid> (1, only while it is 0, names a process that has ended, or is <pid it may replace>) or 0
# again (0, only while it is <pid>), and the state is written. A waiter that ended without clearing it must not keep a
# new wait out. 0: written, or nothing to do for 0. 1: (1) another live process holds it. 2: the state could not be written.
__box_wait_mark() {
  if [ "$1" = 1 ]; then
    [ "$SC_box_wait_pid" = 0 ] || [ "$SC_box_wait_pid" = "${4:-}" ] || ! __pid_alive "$SC_box_wait_pid" "${SC_box_wait_start:-0}" || return 1
    SC_box_wait_pid="$2" SC_box_wait_start="$(__proc_start "$2")"; __state_write "$3" || return 2
  elif [ "$1" = 0 ] && [ "$SC_box_wait_pid" = "$2" ]; then
    SC_box_wait_pid=0 SC_box_wait_start=0; __state_write "$3" || return 2
  fi
  return 0
}

# __not_resent_clear <session dir>: not_resent back to 0, under the state lock, when it is set.
__not_resent_clear() {
  [ -n "${1:-}" ] && grep -q '^not_resent=1$' "$1/smart-compact-state" 2>/dev/null || return 0
  __lock "$1/smart-compact-state.lock" || return 0
  __state_read "$1"
  [ "$SC_not_resent" != 1 ] || { SC_not_resent=0; __state_write "$1"; }
  __unlock
}

# Writes every SC_<key> atomically (temp file in the same directory, then mv).
__state_write() {
  local __k __n __v __tmp
  [ -n "${1:-}" ] || return 1
  mkdir -p "$1" 2>/dev/null || return 1
  __tmp="$(mktemp "$1/smart-compact-state.XXXXXX" 2>/dev/null)" || return 1
  for __k in $__SC_STATE_KEYS; do
    __n="SC_$__k"
    __v="${!__n:-}"
    printf '%s=%s\n' "$__k" "${__v//$'\n'/ }"
  done > "$__tmp" 2>/dev/null && mv -f "$__tmp" "$1/smart-compact-state" 2>/dev/null || { rm -f "$__tmp" 2>/dev/null; return 1; }
}

# __session_skips <session dir>: 0 when that session's skip holds for the account and windows of now as
# the statusline sees them (the account is the machine's, so another session's view is this one's).
# Reads without a lock, in a subshell.
__session_skips() {
  [ -n "${1:-}" ] || return 1
  (
    __state_read "$1"
    [ "$SC_skip" = 1 ] || exit 1
    read -r __k __r5 __r7 _ <<< "$(__obs_now)"
    __skip_holds "${__k:-}" "${__r5:-}" "${__r7:-}"
  )
}

# __obs_same <obs> <obs>: 0 when two "<key> <r5> <r7>" name the same account and windows (3 s
# tolerance), also when either is empty.
__obs_same() {
  local ka a5 a7 kb b5 b7
  [ -n "$1" ] && [ -n "$2" ] || return 0
  read -r ka a5 a7 _ <<< "$1"
  read -r kb b5 b7 _ <<< "$2"
  [ "$ka" = "$kb" ] || return 1
  awk -v a="$a5" -v b="$b5" -v c="$a7" -v d="$b7" 'BEGIN { x = a - b; y = c - d; exit !(x <= 3 && -x <= 3 && y <= 3 && -y <= 3) }'
}

# __session_pause_flag <session dir>: 0 when that session's pause flag is set. Reads without a lock, in
# a subshell.
__session_pause_flag() {
  [ -n "${1:-}" ] || return 1
  (
    __state_read "$1"
    [ "$SC_pause" = 1 ]
  )
}

# __lock <file>: a fresh fd per call, kept in __LOCK_FD for __unlock.
__LOCK_FD=''

__lock() {
  local __fd
  mkdir -p "$(dirname "$1")" 2>/dev/null || return 1
  { exec {__fd}>>"$1"; } 2>/dev/null || return 1
  if ! flock "$__fd"; then exec {__fd}>&-; return 1; fi
  __LOCK_FD="$__fd"
}

__unlock() {
  local __fd="${__LOCK_FD:-}"
  [ -n "$__fd" ] || return 0
  flock -u "$__fd" 2>/dev/null
  exec {__fd}>&-
  __LOCK_FD=''
  return 0
}

# ---- the hook input ----
# __hook_field <key>: a top-level field of the hook input in INPUT as text, a nested value as compact
# JSON. Nothing when it cannot be read. python gets the input on stdin, not in an environment variable,
# which Linux caps at 128 KB.
__hook_field() {
  local py
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$INPUT" | jq -r --arg k "$1" '(.[$k] // empty) | if type == "string" then . else tojson end' 2>/dev/null
  else
    py="$(__json_parser)" || return 0
    printf '%s' "$INPUT" | SC_KEY="$1" "$py" -c '
import json, os, sys
d = json.loads(sys.stdin.read() or "{}")
v = d.get(os.environ.get("SC_KEY", ""), "")
print(v if isinstance(v, str) else json.dumps(v, separators=(",", ":"), ensure_ascii=False), end="")
' 2>/dev/null
  fi
}

# __hook_image_paths: the file_path of each image in the hook input's attachments, one per line, in order.
__hook_image_paths() {
  local py
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$INPUT" | jq -r '(.attachments // [])[] | select(.type == "image") | .file_path // empty' 2>/dev/null
  else
    py="$(__json_parser)" || return 0
    printf '%s' "$INPUT" | "$py" -c '
import json, sys
d = json.loads(sys.stdin.read() or "{}")
for a in d.get("attachments") or []:
    if isinstance(a, dict) and a.get("type") == "image" and a.get("file_path"):
        print(a["file_path"])
' 2>/dev/null
  fi
}

# ---- the flows' exit code ----
# __rc_file_setup: called by each flow once it has loaded the library, never at source time.
# `exit` is shadowed on purpose: every exit stores its code before it sets __RC_EXITING, and the EXIT
# trap writes the code to the entry's rc file (SMART_COMPACT_RC_FILE) only then. A fatal signal the flow
# does not trap also runs the EXIT trap, with a stale $? and no `exit` call, so nothing is written and the
# entry keeps `wait`'s 128+n.
__rc_file_setup() {
  __RC_FILE="${SMART_COMPACT_RC_FILE-}" __RC_EXITING=0 __RC_CODE=
  unset SMART_COMPACT_RC_FILE
  exit() { local rc=$?; __RC_CODE="${1:-$rc}"; __RC_EXITING=1; builtin exit "$__RC_CODE"; }
  [ -z "$__RC_FILE" ] || trap '[ "$__RC_EXITING" = 0 ] || { printf "%s\n" "$__RC_CODE" > "$__RC_FILE"; } 2>/dev/null' EXIT
}

# ---- a compact that failed ----
# No PostCompact comes then, only a StopFailure from the agent that summarizes. That alone is no proof: after some errors
# (a context too long) the compaction tries again and can still succeed. The proof is, for a /compact, the local_command
# record Claude Code writes once it gave up. An automatic one writes none: its proof is that the turn failed as well.
# SDIR/smart-compact-compacting holds "<prompt_id> <transcript bytes> <trigger> <account key|-> [failed]", the account
# being the one in use when the compact began, so the one a refused summary request came from.

# __compact_begin <session dir> <prompt_id> <transcript> <trigger>: what a failure of this compact is told by.
__compact_begin() {
  local size key
  size="$(wc -c < "$3" 2>/dev/null)" || size=0
  key="$(__obs_key)"
  mkdir -p "$1" 2>/dev/null \
    && printf '%s %s %s %s\n' "$2" "$(( size ))" "${4:-manual}" "${key:--}" > "$1/smart-compact-compacting" 2>/dev/null
  return 0
}

__compact_end() { rm -f "$1/smart-compact-compacting" 2>/dev/null; return 0; }

# __compact_error_since <transcript> <bytes>: what the last failed compact's record written after <bytes> says; 1 without one.
__compact_error_since() {
  local lines py mark='<local-command-stderr>Error during compaction:'
  lines="$(tail -c +"$(( $2 + 1 ))" "$1" 2>/dev/null | grep -F "$mark")"
  [ -n "$lines" ] || return 1
  if command -v jq >/dev/null 2>&1; then
    printf '%s\n' "$lines" | jq -Rner --arg m "$mark" '[inputs | fromjson? | select(.type == "system" and .subtype == "local_command" and ((.content | tostring) | startswith($m))) | .content | gsub("\n"; " ")] | last // empty' 2>/dev/null
  else
    py="$(__json_parser)" || return 1
    printf '%s\n' "$lines" | SC_MARK="$mark" "$py" -c '
import json, os, sys
found = None
for l in sys.stdin:
    try:
        d = json.loads(l)
    except ValueError:
        continue
    if d.get("type") == "system" and d.get("subtype") == "local_command" and str(d.get("content", "")).startswith(os.environ["SC_MARK"]):
        found = str(d["content"]).replace("\n", " ")
if found is None:
    sys.exit(1)
sys.stdout.buffer.write((found + "\n").encode("utf-8"))' 2>/dev/null
  fi
}

# __compact_claim <marker>: only one of the hooks that see a failure acts on it.
__compact_claim() {
  mv "$1" "$1.$BASHPID" 2>/dev/null || return 1
  rm -f "$1.$BASHPID"
}

# __compact_await_failure <session dir> <prompt_id> <transcript> <agent_id> <abort_fn>: on a StopFailure, the summarizing agent's
# (agent_id) or the turn's own (none). 0, once per compact, when the compact of <prompt_id> is known to have failed; 1
# otherwise (another prompt's, it ended or another began, not the event that decides, abort_fn, or it is
# SMART_COMPACT_COMPACT_TTL_SEC old). Sets __COMPACT_SPENT to "<5|7> <account key>" when the record says that window of
# the account is used up.
__compact_await_failure() {
  local f="$1/smart-compact-compacting" id='' off='' trigger='' key='' seen='' cur end n msg
  __COMPACT_SPENT=
  { read -r id off trigger key _ < "$f"; } 2>/dev/null
  [ -n "$2" ] && [ "$id" = "$2" ] || return 1
  if [ "$trigger" = auto ]; then
    if [ -n "$4" ]; then
      printf '%s %s auto %s failed\n' "$id" "$off" "${key:--}" > "$f" 2>/dev/null
      return 1
    fi
    # (the two hooks run at once: give the agent's a moment to leave its note)
    for n in 1 2 3 4 5 6 7 8 9 10; do
      { read -r _ _ _ _ seen < "$f"; } 2>/dev/null
      [ "$seen" != failed ] || break
      sleep 0.2
    done
    [ "$seen" = failed ] || return 1
    __compact_claim "$f"
    return
  fi
  [ -n "$4" ] || return 1
  end=$(( $(date +%s) + SMART_COMPACT_COMPACT_TTL_SEC ))
  while :; do
    cur=''
    { read -r cur _ < "$f"; } 2>/dev/null
    [ "$cur" = "$id" ] || return 1
    if msg="$(__compact_error_since "$3" "$off")"; then
      case "$msg" in
        *'hit your'*week*limit*|*'hit your'*7-day*limit*) __COMPACT_SPENT="7 $key" ;;
        *'hit your'*limit*) __COMPACT_SPENT="5 $key" ;;
      esac
      break
    fi
    [ "$(date +%s)" -lt "$end" ] && ! "$5" || return 1
    sleep 0.2
  done
  __compact_claim "$f"
}

# ---- hook output ----
# Only backslashes and double quotes are escaped: the texts are one line each.
__json_str() { local t="${1//\\/\\\\}"; printf '%s' "${t//\"/\\\"}"; }

# __emit_context <event> <text> [<note>]: the additionalContext JSON on stdout. The note is shown to the user only.
__emit_context() {
  local note=''
  [ -z "${3:-}" ] || note="\"systemMessage\":\"$(__json_str "$3")\","
  printf '{%s"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"%s"}}\n' "$note" "$1" "$(__json_str "$2")"
}

# __emit_block <reason>: UserPromptSubmit's block. Claude Code shows the reason to the user only, and
# no turn runs.
__emit_block() {
  printf '{"decision":"block","reason":"%s"}\n' "$(__json_str "$1")"
}

# ---- processes and prompts ----
# __uptime: the seconds since the boot with two decimals, which setting the clock does not move; nothing when unknown.
__uptime() { local s=''; { read -r s _ < /proc/uptime; } 2>/dev/null; printf '%s' "$s"; }

# __proc_claude_alive: true while the claude process exists and is not a zombie. With SC_CLAUDE_START
# set, a process with another start time is a reused pid and counts as gone.
__proc_claude_alive() {
  local __pid __s
  __pid="$(__proc_claude_pid)"
  [ -n "$__pid" ] && kill -0 "$__pid" 2>/dev/null || return 1
  { read -r __s < "/proc/$__pid/stat"; } 2>/dev/null || return 1
  __s="${__s##*) }"
  [ "${__s%% *}" != Z ] || return 1
  [ -z "${SC_CLAUDE_START:-}" ] || [ "$(__proc_start "$__pid")" = "$SC_CLAUDE_START" ]
}

# __is_handback <prompt>: true for a prompt Claude Code submits itself: a background agent's hand-back, a
# background shell's notice, a message another session sent with SendMessage, the notice about a message this
# session sent. Blocked, such a prompt is lost: Claude Code does not put it back into the box. Both flows use it,
# so they agree on which prompts are the user's. Only the start is looked at: the user may quote one.
__is_handback() {
  case "${1:-}" in
    '<agent-message '*|'<task-notification>'*|'<cross-session-message '*|'[Cross-session delivery notice] '*) return 0 ;;
  esac
  return 1
}

# __sc_command <prompt>: the smart compact command the prompt is (its first word), or nothing.
__sc_command() {
  local __f
  read -r __f _ <<< "${1:-}"
  case "$__f" in /smart-compact-pause) printf pause ;; /smart-compact-resume) printf resume ;; /smart-compact-skip) printf skip ;; esac
  return 0
}
