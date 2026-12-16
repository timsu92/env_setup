# The smart compact library. Sourced (never executed) by the two flow scripts
# (hooks/smart-compact-planned.sh, hooks/smart-compact-forced.sh) and by the
# smart-compact command, which look for it in ~/.claude/. It sources the rest of
# the library from its own directory. No top-level set/trap/exit/stdin read.
# Everything here is a constant or a function definition.

case "${BASH_SOURCE[0]}" in */*) __sc_dir="${BASH_SOURCE[0]%/*}" ;; *) __sc_dir=. ;; esac
for __sc_lib in common-helpers.sh smart-compact-input-field.sh smart-compact-round.sh smart-compact-gate.sh; do
  # shellcheck source=/dev/null
  . "$__sc_dir/$__sc_lib" || return 1
done
unset __sc_dir __sc_lib

# ---- constants (the only copy; nothing else defines these) ----
SMART_COMPACT_ARM_TASKS=2
SMART_COMPACT_MARKER='[[STOP_FOR_COMPACT]]'
SMART_COMPACT_HISTORY_PER_ACCOUNT=20

# While the list stays non-empty the waiting gate keeps its last "switch" answer and asks the helper
# (a `cswap list`) again only this often: the cadence of the gate's waits before there were rounds.
SMART_COMPACT_ROUND_ASK_SEC="${SMART_COMPACT_ROUND_ASK_SEC:-120}"

# A `switching` claim on the round board that old is dead: its owner died. The owner refreshes the
# stamp right before it runs `cswap switch`, so the lease has to outlast what comes after that:
# `cswap switch` (CSWAP_SWITCH_TIMEOUT_SEC plus CSWAP_KILL_AFTER_SEC, 30 + 5) and the helper's
# `accounts` confirmation (a `cswap list`, up to 30 + 5 as well), with room to spare.
SMART_COMPACT_SWITCH_CLAIM_TTL_SEC="${SMART_COMPACT_SWITCH_CLAIM_TTL_SEC:-120}"

# Both flows start a compact only when the context has reached this many tokens
# (see __context_ready).
SMART_COMPACT_MIN_CONTEXT=200000

# How long a prompt cache stays hot after the last request that used it (see
# __cache_hot_until).
SMART_COMPACT_CACHE_TTL_SEC=3600

# An idle session whose cache has at most this percent of SMART_COMPACT_CACHE_TTL_SEC left is
# nudged at once, without waiting for the busy sessions (see __cache_nearly_cold, __round_nudge).
# Claude Code's idle compaction compacts by itself at 10 % left; a waiting gate looks every lap and
# re-asks every 120 s (about 3.3 % of an hour); the rest is a margin.
SMART_COMPACT_NUDGE_SOON_PCT=18

# ---- the input box's draft (#96, see __mux_box_scan and __box_unwrap) ----
# What the screen shows around the input box, as byte-based awk EREs (LC_ALL=C:
# a multibyte character must stand on its own or in an alternation, never in a
# bracket). Measured on Claude Code 2.1.346 (spike captures, 2026-12-12); #102
# confirms them in its end-to-end tests.
# The "stashed" hint while the one-slot Ctrl+S stash holds something: right
# aligned on the line right above the box's top rule, joined to other hints
# with " · " (e.g. `ctrl+r to search history · draft stashed`).
SMART_COMPACT_STASH_HINT_RE='draft stashed'

# The box's text is taller than the box: `↑ N more` / `↓ N more` inside the
# top / bottom rule (e.g. `─── ↑ 31 more ───`); the ❯ row may be scrolled out.
SMART_COMPACT_BOX_MORE_RE='(↑|↓) [0-9]+ more'

# An open dialog (permission prompt, AskUserQuestion). With text in the box
# the box stays and this line shows above it; Ctrl+S then stashes the draft
# and gives the dialog the focus, and later typed text is dropped.
# The line is that sentence alone (a narrow pane drops the " · ctrl+s to
# stash" part), so the same words inside other output do not match.
# 2.1.346 also shows `You can answer in a moment` there while a dialog is
# not yet ready for input (capture e9c-3e): no key may go in then either.
SMART_COMPACT_DIALOG_SEND_RE='^ *(Send or clear your message to answer|You can answer in a moment)( · .*)? *$'

# With an empty box the dialog takes the whole input area (no ❯ row) and
# shows one of these; a lone digit typed then picks an option. Lower case: the
# screen is matched case-insensitively (2.1.336 wrote `Esc to cancel`).
# 2.1.346 footers: `tab to amend · esc to cancel`, `↑/↓ to navigate · enter
# to select · esc to cancel` (or `enter to submit`); AskUserQuestion shows
# `Ask · <title>` and a `Type something else` option.
SMART_COMPACT_DIALOG_HINT_RE='do you want to proceed\?|tab to amend|esc to cancel|enter to select|enter to submit|type something else'

# Where they are looked for: the Send line only on the first line above the
# box's top rule that is neither blank nor the stash hint, the hints only in the last this many non-empty lines (the
# dialog's footer) and only when there is no box, so the same words in the
# output or in a draft do not count.
SMART_COMPACT_DIALOG_FOOTER_LINES=3

# A message the user sent while a hook (PostCompact) or a turn runs waits in Claude Code's queue
# (#101, spike E6/E11): `  ⎿  Queued · ctrl+x ctrl+s to send now` above the box (under the queued
# text, any number of rows above the box: a spinner, a tip, a todo list or a dialog can be in
# between, so every line above the box is looked at), and an empty box shows
# `Press up to edit queued messages` with the cursor at column 2. Nothing may be typed then, or it
# piles onto that message. A tool result whose first line starts with `Queued` is drawn under the
# same `  ⎿  `, so the whole line must be Claude Code's: SMART_COMPACT_QUEUED_RE and then nothing,
# or SMART_COMPACT_QUEUED_HINT or the start of it (a narrow pane cuts or wraps it; not measured,
# 2.1.346 at 100 columns shows it whole). \xbf and \xb7 are what screen's hardcopy keeps of ⎿ and ·.
SMART_COMPACT_QUEUED_RE=$'^ *(⎿|\xbf) +Queued'
SMART_COMPACT_QUEUED_HINT=' · ctrl+x ctrl+s to send now'
SMART_COMPACT_QUEUED_BOX_RE='^Press up to edit queued messages *$'

# A big paste shows as `[Pasted text #N +M lines]` (spike E4), not as its text,
# a single line over 800 characters as `[Pasted text #N]` (2.1.346, see __pasted_find).
SMART_COMPACT_PASTED_RE='\[Pasted text #[0-9]+( \+[0-9]+ lines)?\]'

# How often a forced flow waiting for a draft it cannot read checks the box again.
SMART_COMPACT_BOX_POLL_SEC="${SMART_COMPACT_BOX_POLL_SEC:-2}"

# How long, after the PostCompact hook ended, a stashed draft gets to come back
# before it counts as not restored.
SMART_COMPACT_RESTORE_WAIT_SEC="${SMART_COMPACT_RESTORE_WAIT_SEC:-10}"

# The longest the restore follower waits for a box it cannot read to change.
SMART_COMPACT_RESTORE_GIVEUP_SEC="${SMART_COMPACT_RESTORE_GIVEUP_SEC:-900}"

# How long the hold of a foreign compact, once over, waits for the UserPromptSubmit hook that blocked a
# prompt meanwhile to end (Claude Code puts the prompt back only after that, #106), before it gives the
# prompt up with a note.
SMART_COMPACT_PROMPT_HOOK_WAIT_SEC="${SMART_COMPACT_PROMPT_HOOK_WAIT_SEC:-10}"

# ---- cswap add and cswap switch (what the gate runs itself, see __gate) ----
# Tests may override all of these through the environment.
# Longest a `cswap add` may run (same as the limit on `cswap list`).
CSWAP_ADD_TIMEOUT_SEC="${CSWAP_ADD_TIMEOUT_SEC:-30}"

# Longest a `cswap switch` may run.
CSWAP_SWITCH_TIMEOUT_SEC="${CSWAP_SWITCH_TIMEOUT_SEC:-30}"

# How long after the TERM at either limit above a cswap that ignores TERM gets
# before it is killed (timeout -k), so the gate never waits on it forever.
CSWAP_KILL_AFTER_SEC="${CSWAP_KILL_AFTER_SEC:-5}"

# After a failed `cswap add`, the gate does not try again for this long.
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

# What /smart-compact-resume answers, by where it leaves the flow: stopped (the next idle_prompt, which
# Claude Code sends after a blocked command as after a turn, types /compact), armed (the agent still
# stops first), standby (nothing to start now), or a later phase of this flow or the forced flow's.
SMART_COMPACT_RESUME_REPLY_STOPPED='smart compact：已恢復，接下來一段時間沒有打字就會自動 compact'
SMART_COMPACT_RESUME_REPLY_ARMED='smart compact：已取消暫停，agent 做完這個 task 停下後會自動 compact'
SMART_COMPACT_RESUME_REPLY_STANDBY='smart compact：已清掉暫停、skip 與 suppress，下一次計畫切換照常進行'
SMART_COMPACT_RESUME_REPLY_LATER='smart compact：已清掉暫停、skip 與 suppress，這次的流程照常進行'

# ... and when text typed after it went back into the box where the resume would lead to stopped or armed:
# the text keeps idle_prompt from coming, so that resume does nothing (#107).
SMART_COMPACT_RESUME_REPLY_TEXT='smart compact：指令後面帶了文字，所以這次 resume 沒有生效，要恢復請單獨送出 /smart-compact-resume'

# ---- the forced switch flow (hooks/smart-compact-forced.sh) ----
# SMART_COMPACT_STOP_TEXT asks for no [[STOP_FOR_COMPACT]] marker on purpose: the
# forced flow's start already turned an armed or stopped planned flow into its
# own queued phase, and a Stop without the marker leaves that phase alone.
SMART_COMPACT_STOP_TEXT='帳號用量已到上限，系統已排定在這一輪結束時壓縮對話並切換帳號。這個工具呼叫或這則訊息處理完就立刻停下，不要再呼叫任何工具，也不要開始新的工作，用一句話說明目前做到哪裡就結束這一輪。背景的 subagent 與 shell 可以繼續跑，不用等它們結束。compact 之後系統會叫你繼續。'
SMART_COMPACT_FORCED_COMPACT_TEXT='這次 compact 是因為帳號用量到上限，工作被中途打斷。摘要請保留正在進行的工作做到哪一步、下一步要做什麼、還在背景執行的 subagent 與 shell，以及每一個還在等使用者回答的問題。compact 之後依摘要接著做。'

# What __round_nudge types after /compact into an idle session. Not the planned flow's text: that one
# says the user is away and to carry on with the next task, while the user may well be at this idle
# session, and when this compact ends nothing is typed into it (a held PostCompact sends no key).
SMART_COMPACT_NUDGE_COMPACT_TEXT='這次 compact 是因為這台機器要切換帳號，趁這個 session 的 cache 還熱先壓縮，不是使用者要求的。摘要請保留目前做到哪裡、完成了什麼，以及每一個還在等使用者回答的問題。compact 之後不要開始新的工作，等使用者的下一個指令。'
SMART_COMPACT_BLOCK_REASON='帳號用量已到上限，系統先壓縮對話並切換帳號，完成後會自動送出這則 prompt。'

# ---- context size (the threshold both flows check before starting a compact) ----
# __context_ready <transcript_path>: 0 when the main conversation's context has
# reached SMART_COMPACT_MIN_CONTEXT, 1 when it has not. Prints nothing.
# The context is the sum of input_tokens, cache_read_input_tokens and
# cache_creation_input_tokens in the usage of the last main-conversation
# (not isSidechain) assistant record. Returns 0 as well when it cannot tell:
# the transcript is missing or unreadable, tac, tail, wc, grep or head is
# missing, neither jq nor python 3 is there, or the parser printed nothing usable.
# Returns 1 when there is no assistant record after the last compact boundary,
# and for a readable file with no assistant record at all (a new session).
# Records whose three fields sum to 0 are skipped: Claude Code writes such
# <synthetic> records for its own messages ("No response requested.", a usage
# limit error), and they say nothing about the context. So a boundary followed
# only by those still counts as no assistant record.
# The transcript can be tens of MB. It is asked only when the planned flow
# considers standby -> armed (the budget would arm, in a multiplexer) or the
# forced flow starts, so not on every tool call. It is read from the end (tac)
# and stops at the first answer. grep -F in C picks the
# candidate lines (the two marker strings), and one jq (or python 3) process
# decides each of them by parsing: a boundary is a top-level system record with
# subtype compact_boundary, an assistant record a top-level assistant one that
# is not isSidechain. Text matching alone is not enough because a marker string
# can sit in a nested object or in a quoted tool result, and usage can hold
# nested fields with the same names as the three we sum. Either parser reads
# the lines as raw text, so a line that is not JSON is skipped, not fatal.
# The scan stops at the first answer, in three steps. The parser exits by itself
# right after its answer (jq: `halt`; first() inside try does not stop jq 1.6,
# Ubuntu 22.04 and Debian 12, which would print every answer), and `head -n1` is
# a second guard that takes the first answer whatever the parser does. But tac
# and grep only notice that the pipe is closed when they write their next line,
# and grep writes only a candidate: after a decisive record with no candidate in
# front of it they would read on to the start of the file, on each call.
# So the third step ends them: the answer is read from a process substitution
# (not from $(...), which would wait for the whole pipeline), the substitution
# first prints its own pid, and __context_stop then ends that process and every
# descendant of it, that is only what this call started.
# The substitution points its own stderr at /dev/null first (`exec 2>/dev/null`
# inside it): a redirect put on a group around the pipeline would leave the
# subshell holding the caller's stderr until the pipeline ends, and a caller
# that reads the hook's stderr to EOF would wait for it. Its stdout is the pipe
# read here, so nothing of it reaches the caller either.
# A last line without its newline (Claude Code caught in the middle of an
# append) is left out, see __context_scan. Claude Code appends while this
# runs, so the file's size is taken before and after the scan, and the scan
# is made once more when it changed.
__context_ready() {
  local t
  t="$(__context_tokens "${1:-}")"
  [ -n "$t" ] || return 0
  [ "$t" -ge "$SMART_COMPACT_MIN_CONTEXT" ]
}

# __context_tokens <transcript_path>: the context size that __context_ready
# compares, as an integer: the sum described above for the newest main assistant
# record, 0 when there is no assistant record after the last compact boundary or
# none in the whole file. Prints nothing (and returns 0 all the same) when it
# cannot tell, for the reasons listed at __context_ready: an empty answer is
# never a 0, which would make a session look small. Every property of the scan
# described there holds here, also when it is called as $(__context_tokens ...):
# the answer comes at the first line, nothing the scan leaves behind holds this
# call's stdout or stderr (so the $(...) does not wait for it), and tac and grep
# are ended by __context_stop. A caller waits on nothing but the answer.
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

# __scan_run <transcript_path> <scan function> [<last line>]: runs
# `<scan function> <transcript> <python or empty for jq>` in a process
# substitution and puts what it printed in __SCAN_OUT, one answer per line:
# only the first line when there is no <last line>, else up to and including the
# line equal to <last line>. Returns 1 (and sets nothing) when it cannot read the
# transcript or has no tool or parser for it. The stopping steps are those
# described at __context_ready: the substitution prints its own pid first,
# __context_stop ends what it started, and the file's size before and after
# decides whether the scan is made once more. Prints nothing itself.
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

# __context_stop <pid>: ends <pid> and everything below it (children, their
# children, ...), when <pid> is a child of this shell. Only /proc is read (builtins,
# no process is started), and nothing outside that tree is signalled: not the
# process group, not the hook. Nothing happens when <pid> is already gone.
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

# __context_scan <file> <python or empty for jq>: the candidate lines of the
# file, newest first, through the parser. Prints one or more answers, the
# first one counts: a number, "boundary", or "none" when the file holds neither.
__context_scan() {
  __tail_lines "$1" | __context_filter | __context_parse "$2"
}

# __tail_lines <file>: the file's lines, newest first. When the file does not
# end in a newline, its last line is still being written and tac would glue it
# to the line before it, so as many bytes as that line has are cut off the front
# of tac's output.
__tail_lines() {
  local tp="$1" plen=0
  [ -z "$(tail -c1 "$tp")" ] || plen="$(tail -n1 "$tp" | wc -c)"
  plen="${plen//[[:space:]]/}"
  case "$plen" in ''|*[!0-9]*) plen=0 ;; esac
  if [ "$plen" -gt 0 ]; then tac "$tp" | tail -c +"$((plen + 1))"; else tac "$tp"; fi
}

# __context_filter [<text>...]: stdin lines that hold one of the texts (by
# default the boundary and the assistant marker), passed on line by line. -a: a
# line with bytes that are not valid text (a tool result with binary data) is a
# line like any other, not "Binary file matches". A grep that cannot do that
# (BusyBox) is not used: everything goes to the parser, which decides by parsing
# anyway.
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

# __context_parse <python or empty for jq>: stdin lines to answers, line by
# line, and it ends with the first one: "boundary" for a boundary, for a main
# assistant record whose usage sums to more than 0 that sum, and "none" at the
# end of the input when there was no answer.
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

# ---- cache heat: how long a session's prompt cache stays hot ----
# __cache_hot_until <transcript_path> [<sessionId>]: prints the epoch second after which the
# session's prompt cache is cold, or 0 when it is cold already or cannot be
# told (no record in the transcript or the history: both missing or unreadable, no parser). It is
# SMART_COMPACT_CACHE_TTL_SEC after the later of two moments: the newest request
# of the main conversation and the newest away_summary record. A request of the
# main conversation (not a compact's or a subagent's) is an api-request record
# whose querySource is repl_main_thread, or starts with "repl_main_thread:" as it
# does with an outputStyle set ("repl_main_thread:outputStyle:<name>"); a name
# that only shares the prefix, such as repl_main_thread_x, is not one. When
# there is neither moment, the newest main-conversation
# (not isSidechain) assistant record stands in for them. A record's time is its
# timestamp read by GNU date; a record whose timestamp date cannot read is no
# record at all, so the scan goes on to an older one (see __hot_convert).
# The file is read from the end, like the context scan (same stopping steps, see
# __context_ready), and stops at the newest api-request that has a time: an
# away_summary written before it is older than it, so only those after it can
# matter.
# The session's newest /btw (__btw_last, from the history file: /btw leaves no
# transcript record) is a third moment, and the latest of the three counts. The
# session is <sessionId>, by default the transcript's name without .jsonl. When
# the history gives nothing (missing, unreadable, no /btw line it can use), only
# the transcript counts.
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

# __history_file: Claude Code's prompt history, SMART_COMPACT_HISTORY_FILE when it is set (tests), else
# <CLAUDE_CONFIG_DIR or ~/.claude>/history.jsonl.
__history_file() {
  printf '%s' "${SMART_COMPACT_HISTORY_FILE:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/history.jsonl}"
}

# __btw_last <sessionId>: prints the epoch second of that session's newest /btw, nothing when there is
# none or it cannot be told. /btw sends a request on the main conversation's cache but writes nothing to
# the transcript, only a line to the history (__history_file) before the request goes out (also when it
# fails): {"display":"/btw ...","pastedContents":{},"timestamp":<Date.now(), ms>,"project":...,
# "sessionId":...}, as Claude Code 2.1.336 writes and reads it. A line counts when it is a JSON object
# whose sessionId is <sessionId>, whose display is a string that starts with /btw followed by white
# space or nothing, and whose timestamp is a number above 0 (milliseconds, floored to seconds). Any other
# line (not JSON, another session's, a field missing or of another type) is skipped, and the scan goes on
# to an older one. The file is read from the end (__scan_run, the steps of __context_ready) and only the
# lines that hold the text /btw go to the parser, so a session that never used /btw costs a grep of the
# file. A missing or unreadable file, a directory, no parser: nothing.
__btw_last() {
  local __BTW_SID="${1:-}" res
  [ -n "$__BTW_SID" ] || return 0
  __scan_run "$(__history_file)" __btw_scan || return 0
  res="${__SCAN_OUT%%$'\n'*}"
  case "$res" in ''|*[!0-9]*) return 0 ;; esac
  [ "${#res}" -le 15 ] || return 0
  printf '%s\n' "$res"
}

# __btw_scan <file> <python or empty for jq>: the history lines that hold /btw, newest first, through
# __btw_parse for the session in __BTW_SID (a variable of the caller, __btw_last).
__btw_scan() {
  __tail_lines "$1" | __context_filter '/btw' | __btw_parse "$2" "$__BTW_SID"
}

# __btw_parse <python or empty for jq> <sessionId>: stdin history lines to the epoch second of the first
# one that is a /btw of that session (the rules at __btw_last), then it ends; "none" when there is none.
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

# __cache_nearly_cold <hot_until> <now>: 0 when the cache has at most SMART_COMPACT_NUDGE_SOON_PCT
# percent of SMART_COMPACT_CACHE_TTL_SEC left at <now> (or none: a time not after <now>), 1 when it
# has more, or when <hot_until> is not a plain number. A pure function of its arguments.
__cache_nearly_cold() {
  local hot="${1:-}" now="${2:-0}"
  case "$hot" in ''|*[!0-9]*) return 1 ;; esac
  case "$now" in ''|*[!0-9]*) now=0 ;; esac
  [ "${#hot}" -le 15 ] || return 1
  [ $(( (10#$hot - 10#$now) * 100 )) -le $(( SMART_COMPACT_CACHE_TTL_SEC * SMART_COMPACT_NUDGE_SOON_PCT )) ]
}

# __hot_scan <file> <python or empty for jq>: the lines of the file that may
# hold one of the three records, newest first, through the parser and then
# __hot_convert, which ends the stream.
__hot_scan() {
  __tail_lines "$1" | __context_filter '"type":"api-request"' '"subtype":"away_summary"' '"type":"assistant"' | __hot_parse "$2" | __hot_convert
}

# __hot_parse <python or empty for jq>: stdin lines to answers, line by line:
# "A <timestamp>" for a top-level api-request of the main thread, "S <timestamp>"
# for an away_summary, "M <timestamp>" for a main assistant record. A record
# without a plain timestamp gives nothing. It does not stop at the first "A":
# whether that record counts depends on its timestamp being one date can read,
# which only __hot_convert (the next stage) can tell.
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

# __hot_convert: stdin "<A, S or M> <timestamp>" lines to "<A, S or M> <epoch
# second>" lines, in the same order, with the timestamp read by GNU date. A line
# whose timestamp date cannot read is dropped (no such record), and so is every
# S or M after the first of its kind (only the newest counts, no date process
# for the others). It ends with "END", right after the first "A" (the record
# that decides, see __cache_hot_until) or at the end of its input: leaving
# there closes the stream, and __scan_run then ends what is still scanning.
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

# ---- state file, locks and phase timeouts ----
# Writes every IC_<key> atomically (temp file in the same directory, then mv).
__state_write() {
  local __k __n __v __tmp
  [ -n "${1:-}" ] || return 1
  mkdir -p "$1" 2>/dev/null || return 1
  __tmp="$(mktemp "$1/smart-compact-state.XXXXXX" 2>/dev/null)" || return 1
  for __k in $__IC_STATE_KEYS; do
    __n="IC_$__k"
    __v="${!__n:-}"
    printf '%s=%s\n' "$__k" "${__v//$'\n'/ }"
  done > "$__tmp" 2>/dev/null && mv -f "$__tmp" "$1/smart-compact-state" 2>/dev/null || { rm -f "$__tmp" 2>/dev/null; return 1; }
}

# __session_skips <session dir>: 0 when that session skipped this window (/smart-compact-skip) and the skip
# still holds for the account and windows of now as the statusline sees them (__obs_now: the account is
# the machine's, so another session's view of it is this one's), by __skip_holds' rule (nothing known of
# now holds). The roll call and the nudges of a round leave such a session out. Reads the state without
# a lock, in a subshell (the caller's IC_* stay), and prints nothing.
__session_skips() {
  [ -n "${1:-}" ] || return 1
  (
    __state_read "$1"
    [ "$IC_skip" = 1 ] || exit 1
    read -r __k __r5 __r7 _ <<< "$(__obs_now)"
    __skip_holds "${__k:-}" "${__r5:-}" "${__r7:-}"
  )
}

# __obs_same <obs> <obs>: 0 when two "<key> <r5> <r7>" observations name the same account and the
# same two windows (each reset within the helper's 3 s tolerance); also 0 when either is empty
# (nothing to compare). paused and the pause flag end when this says 1, and a round's nudge
# (__session_pause_flag) counts the flag as gone.
__obs_same() {
  local ka a5 a7 kb b5 b7
  [ -n "$1" ] && [ -n "$2" ] || return 0
  read -r ka a5 a7 _ <<< "$1"
  read -r kb b5 b7 _ <<< "$2"
  [ "$ka" = "$kb" ] || return 1
  awk -v a="$a5" -v b="$b5" -v c="$a7" -v d="$b7" 'BEGIN { x = a - b; y = c - d; exit !(x <= 3 && -x <= 3 && y <= 3 && -y <= 3) }'
}

# __session_pause_flag <session dir>: 0 when that session's pause flag (/smart-compact-pause) is set and not
# stale: its pause_obs and the account and windows of now as the statusline sees them (__obs_now, the account
# is the machine's) are the same by __obs_same, whose rule the next budget evaluation drops the flag by. What
# cannot be compared (no pause_obs, nothing known of now) counts as set. A round's nudge treats a standby or
# armed session with it as paused (the user's decision of 2026-12-15). Reads the state without a lock, in a
# subshell (the caller's IC_* stay), and prints nothing.
__session_pause_flag() {
  [ -n "${1:-}" ] || return 1
  (
    __state_read "$1"
    [ "$IC_pause" = 1 ] || exit 1
    __obs_same "$IC_pause_obs" "$(__obs_now)"
  )
}

# __lock <file>: a fresh fd per call (bash picks one >= 10), kept in
# __LOCK_FD for __unlock. The lock directory is created when missing.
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

# ---- backend detection, input-box check and key sending ----
# __proc_claude_alive: true while the claude process (__proc_claude_pid) exists
# and is not a zombie. A hook that waits a long time stops once it is false
# (the planned and the forced switch flow's PostCompact waits both use it).
# With IC_CLAUDE_START set (__proc_start of that pid when it was resolved, see
# the forced flow's restore follower), a process with another start time is a
# reused pid and counts as gone.
__proc_claude_alive() {
  local __pid __s
  __pid="$(__proc_claude_pid)"
  [ -n "$__pid" ] && kill -0 "$__pid" 2>/dev/null || return 1
  { read -r __s < "/proc/$__pid/stat"; } 2>/dev/null || return 1
  __s="${__s##*) }"
  [ "${__s%% *}" != Z ] || return 1
  [ -z "${IC_CLAUDE_START:-}" ] || [ "$(__proc_start "$__pid")" = "$IC_CLAUDE_START" ]
}

# __is_handback <prompt>: true for a prompt Claude Code submits itself, a
# background agent's hand-back or a background shell's completion notice,
# rather than the user speaking. The planned and the forced switch flow share
# it, so they agree on which prompts are the user's.
__is_handback() {
  case "${1:-}" in '<agent-message '*|'<task-notification>'*) return 0 ;; esac
  return 1
}

# __sc_command <prompt>: the name of the smart compact command the hook handles and blocks itself
# (the prompt's first word is the command), or nothing. The forced flow lets such a prompt through
# untouched (no gate), the planned flow handles it.
__sc_command() {
  local __f
  read -r __f _ <<< "${1:-}"
  case "$__f" in /smart-compact-pause) printf pause ;; /smart-compact-resume) printf resume ;; /smart-compact-skip) printf skip ;; esac
  return 0
}
