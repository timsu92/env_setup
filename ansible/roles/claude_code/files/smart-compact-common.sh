# The smart compact library, sourced (never executed) by the two flow scripts and the
# smart-compact command. It sources the rest of the library from its own directory.
# No top-level set/trap/exit/stdin read.

case "${BASH_SOURCE[0]}" in */*) __sc_dir="${BASH_SOURCE[0]%/*}" ;; *) __sc_dir=. ;; esac
for __sc_lib in common-helpers.sh smart-compact-input-field.sh smart-compact-round.sh smart-compact-gate.sh; do
  # shellcheck source=/dev/null
  . "$__sc_dir/$__sc_lib" || return 1
done
unset __sc_dir __sc_lib

# ---- constants (the statusline's own are in common-helpers.sh) ----
SMART_COMPACT_ARM_TASKS=2
SMART_COMPACT_MARKER='[[STOP_FOR_COMPACT]]'
SMART_COMPACT_HISTORY_PER_ACCOUNT=20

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
# is drawn under the same `  ⎿  `. A narrow pane may cut the hint. \xbf and \xb7 are what screen's
# hardcopy keeps of ⎿ and ·.
SMART_COMPACT_QUEUED_RE=$'^ *(⎿|\xbf) +Queued'
SMART_COMPACT_QUEUED_HINT=' · ctrl+x ctrl+s to send now'
SMART_COMPACT_QUEUED_BOX_RE='^Press up to edit queued messages *$'
SMART_COMPACT_PASTED_RE='\[Pasted text #[0-9]+( \+[0-9]+ lines)?\]'
SMART_COMPACT_BOX_POLL_SEC="${SMART_COMPACT_BOX_POLL_SEC:-2}"

# How long a stashed draft gets to come back after the PostCompact hook ended.
SMART_COMPACT_RESTORE_WAIT_SEC="${SMART_COMPACT_RESTORE_WAIT_SEC:-10}"
SMART_COMPACT_RESTORE_GIVEUP_SEC="${SMART_COMPACT_RESTORE_GIVEUP_SEC:-900}"

# Claude Code puts a blocked prompt back only after its UserPromptSubmit hook ended: how long the
# hold of a foreign compact waits for that before it gives the prompt up with a note.
SMART_COMPACT_PROMPT_HOOK_WAIT_SEC="${SMART_COMPACT_PROMPT_HOOK_WAIT_SEC:-10}"

# ---- cswap limits (the tests override them through the environment) ----
CSWAP_ADD_TIMEOUT_SEC="${CSWAP_ADD_TIMEOUT_SEC:-30}"
CSWAP_SWITCH_TIMEOUT_SEC="${CSWAP_SWITCH_TIMEOUT_SEC:-30}"

# A cswap that ignores TERM is killed this long after it (timeout -k), so the gate never waits forever.
CSWAP_KILL_AFTER_SEC="${CSWAP_KILL_AFTER_SEC:-5}"
CSWAP_ADD_RETRY_SEC="${CSWAP_ADD_RETRY_SEC:-600}"

# ---- copy texts (single-quoted: they contain backticks and CJK) ----
SMART_COMPACT_PAUSE_TEXT='目前用量接近上限，系統會在這個 task 結束後壓縮對話並切換帳號。請把當前 task 做完，不要開始下一個 task，如果當前 task 已經完成，就直接停下。如果有需要使用者決定或確認的事項，請先記著並等使用者詢問時提問，不要等待回答。完成後，在最後一則訊息的最後一行單獨寫上 `[[STOP_FOR_COMPACT]]`，然後停止，不要再呼叫工具。系統預期停止時沒有任何的 subagent、shell、timer、monitor、`/loop`執行中，因此如果有需要在 compact 後使用的請先讓他跑完，或是先讓系統 compact 後再重新執行。'
SMART_COMPACT_PLANNED_COMPACT_TEXT='使用者目前不在場，不知道上次查看之後發生了什麼事。摘要請保留這幾個 task 過程中發現的事、完成了什麼與結果如何，以及每一個還在等使用者回答的問題，讓使用者回來問的時候答得出來。compact 之後不用先回報，依摘要接著做下一個 task。'
SMART_COMPACT_CANCEL_TEXT='用量已經恢復，不需要停下了。請忽略先前的暫停要求，繼續正常工作，不用寫 [[STOP_FOR_COMPACT]]。'
SMART_COMPACT_CONTINUE_TEXT='繼續'

# What /smart-compact-pause answers (the block reason, shown to the user only), by where the flow is.
SMART_COMPACT_PAUSE_REPLY_STANDBY='smart compact：下一次計畫切換會暫停在 compact 之前'
SMART_COMPACT_PAUSE_REPLY_ARMED='smart compact：agent 做完這個 task 停下後會暫停，不會自動 compact'
SMART_COMPACT_PAUSE_REPLY_PAUSED='smart compact：已暫停在 compact 之前，自己 /compact 時照常切帳號'
SMART_COMPACT_PAUSE_REPLY_LATER='smart compact：這次 compact 照常進行，下一次計畫切換會暫停在 compact 之前'

# What /smart-compact-skip answers (the block reason, shown to the user only), by where the flow is.
SMART_COMPACT_SKIP_REPLY='smart compact：這個窗口不再計畫切換，一輪也不等這個 session，強制切換照舊'
SMART_COMPACT_SKIP_REPLY_ARMED='smart compact：暫停取消了，agent 不會停下來 compact，這個窗口不再計畫切換'
SMART_COMPACT_SKIP_REPLY_STOPPED='smart compact：這次的 compact 取消了，這個窗口不再計畫切換，一輪也不等這個 session'
SMART_COMPACT_SKIP_REPLY_TAKEOVER='smart compact：這個窗口不再計畫切換，已經開始的 compact 照常完成，之後不換帳號也不送「繼續」，強制切換照舊，一輪也不等這個 session'

# What /smart-compact-resume answers, by where it leaves the flow.
SMART_COMPACT_RESUME_REPLY_STOPPED='smart compact：已恢復，接下來一段時間沒有打字就會自動 compact'
SMART_COMPACT_RESUME_REPLY_ARMED='smart compact：已取消暫停，agent 做完這個 task 停下後會自動 compact'
SMART_COMPACT_RESUME_REPLY_STANDBY='smart compact：已清掉暫停、skip 與 suppress，下一次計畫切換照常進行'
SMART_COMPACT_RESUME_REPLY_LATER='smart compact：已清掉暫停、skip 與 suppress，這次的流程照常進行'

# ... and when text typed after it went back into the box: the text keeps idle_prompt from coming, so
# that resume does nothing.
SMART_COMPACT_RESUME_REPLY_TEXT='smart compact：指令後面帶了文字，所以這次 resume 沒有生效，要恢復請單獨送出 /smart-compact-resume'

# No [[STOP_FOR_COMPACT]] marker on purpose: the forced flow's start already turned an armed or
# stopped planned flow into its own queued phase, which a Stop without the marker leaves alone.
SMART_COMPACT_STOP_TEXT='帳號用量已到上限，系統已排定在這一輪結束時壓縮對話並切換帳號。這個工具呼叫或這則訊息處理完就立刻停下，不要再呼叫任何工具，也不要開始新的工作，用一句話說明目前做到哪裡就結束這一輪。背景的 subagent 與 shell 可以繼續跑，不用等它們結束。compact 之後系統會叫你繼續。'
SMART_COMPACT_FORCED_COMPACT_TEXT='這次 compact 是因為帳號用量到上限，工作被中途打斷。摘要請保留正在進行的工作做到哪一步、下一步要做什麼、還在背景執行的 subagent 與 shell，以及每一個還在等使用者回答的問題。compact 之後依摘要接著做。'

# Not the planned flow's text, which says the user is away and to go on: the user may well be at
# this idle session, and nothing is typed into it after this compact.
SMART_COMPACT_NUDGE_COMPACT_TEXT='這次 compact 是因為這台機器要切換帳號，趁這個 session 的 cache 還熱先壓縮，不是使用者要求的。摘要請保留目前做到哪裡、完成了什麼，以及每一個還在等使用者回答的問題。compact 之後不要開始新的工作，等使用者的下一個指令。'
SMART_COMPACT_BLOCK_REASON='帳號用量已到上限，系統先壓縮對話並切換帳號，完成後會自動送出這則 prompt。'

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

# __scan_run <transcript_path> <scan function> [<last line>]: runs the scan in a process substitution
# and puts its answers in __SCAN_OUT: the first line, or up to <last line>. 1 when it cannot read the
# transcript or has no tool or parser. The stopping steps are those at __context_ready.
__scan_run() {
  local tp="${1:-}" fn="$2" last="${3:-}" py="" size1 size2 tries=0 c fd spid line
  [ -n "$tp" ] && [ -f "$tp" ] && [ -r "$tp" ] || return 1
  for c in tac tail wc grep head; do command -v "$c" >/dev/null 2>&1 || return 1; done
  py="$(__json_parser)" || return 1
  while :; do
    size1="$(wc -c < "$tp" 2>/dev/null)"
    __SCAN_OUT='' spid=''
    if [ -z "$last" ]; then
      exec {fd}< <(exec 2>/dev/null; printf '%s\n' "$BASHPID"; "$fn" "$tp" "$py" | head -n1)
    else
      exec {fd}< <(exec 2>/dev/null; printf '%s\n' "$BASHPID"; "$fn" "$tp" "$py")
    fi
    IFS= read -r spid <&"$fd" || true
    while IFS= read -r line <&"$fd"; do
      __SCAN_OUT+="$line"$'\n'
      [ -z "$last" ] && break
      [ "$line" = "$last" ] && break
    done
    exec {fd}<&-
    __context_stop "$spid"
    size2="$(wc -c < "$tp" 2>/dev/null)"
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
  local tp="$1" plen=0
  [ -z "$(tail -c1 "$tp")" ] || plen="$(tail -n1 "$tp" | wc -c)"
  plen="${plen//[[:space:]]/}"
  case "$plen" in ''|*[!0-9]*) plen=0 ;; esac
  if [ "$plen" -gt 0 ]; then tac "$tp" | tail -c +"$((plen + 1))"; else tac "$tp"; fi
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
    [ "$SC_pause" = 1 ] || exit 1
    __obs_same "$SC_pause_obs" "$(__obs_now)"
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
# JSON. Nothing when it cannot be read.
__hook_field() {
  local py
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$INPUT" | jq -r --arg k "$1" '(.[$k] // empty) | if type == "string" then . else tojson end' 2>/dev/null
  else
    py="$(__json_parser)" || return 0
    SC_INPUT="$INPUT" SC_KEY="$1" "$py" - <<'PYEOF' 2>/dev/null
import json, os
d = json.loads(os.environ.get('SC_INPUT', '{}') or '{}')
v = d.get(os.environ.get('SC_KEY', ''), '')
print(v if isinstance(v, str) else json.dumps(v, separators=(',', ':'), ensure_ascii=False), end='')
PYEOF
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

# ---- hook output ----
# Only backslashes and double quotes are escaped: the texts are one line each.
__json_str() { local t="${1//\\/\\\\}"; printf '%s' "${t//\"/\\\"}"; }

# __emit_context <event> <text>: the additionalContext JSON on stdout.
__emit_context() {
  printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"%s"}}\n' "$1" "$(__json_str "$2")"
}

# __emit_block <reason>: UserPromptSubmit's block. Claude Code shows the reason to the user only, and
# no turn runs.
__emit_block() {
  printf '{"decision":"block","reason":"%s"}\n' "$(__json_str "$1")"
}

# ---- processes and prompts ----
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

# __is_handback <prompt>: true for a prompt Claude Code submits itself (a background agent's hand-back,
# a background shell's notice). Both flows use it, so they agree on which prompts are the user's.
__is_handback() {
  case "${1:-}" in '<agent-message '*|'<task-notification>'*) return 0 ;; esac
  return 1
}

# __sc_command <prompt>: the smart compact command the prompt is (its first word), or nothing.
__sc_command() {
  local __f
  read -r __f _ <<< "${1:-}"
  case "$__f" in /smart-compact-pause) printf pause ;; /smart-compact-resume) printf resume ;; /smart-compact-skip) printf skip ;; esac
  return 0
}
