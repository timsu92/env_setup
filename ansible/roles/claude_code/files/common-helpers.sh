# Sourced (never executed) by the two flow scripts (hooks/smart-compact-planned.sh,
# hooks/smart-compact-forced.sh) and by statusline.sh, all of which look for it
# in ~/.claude/. hooks/smart-compact.sh, which runs the two flows, only checks
# that it is readable. No top-level set/trap/exit/stdin read: statusline.sh
# sources it under `set -u`. Everything here is a constant or a function
# definition.

# ---- constants (the only copy; nothing else defines these) ----
SMART_COMPACT_WARN_TASKS=4
SMART_COMPACT_ARM_TASKS=2
SMART_COMPACT_MARKER='[[STOP_FOR_COMPACT]]'
SMART_COMPACT_RATE_SAMPLES=5
SMART_COMPACT_HISTORY_PER_ACCOUNT=20
SMART_COMPACT_SENT_TTL_SEC=120
SMART_COMPACT_COMPACT_TTL_SEC=900
# How long a session waiting on the round board (see __round_waiting) waits before it asks
# again whether the list is empty. Tests may override both through the environment.
SMART_COMPACT_ROUND_POLL_SEC="${SMART_COMPACT_ROUND_POLL_SEC:-15}"
# While the list stays non-empty the waiting gate keeps its last "switch" answer and asks the helper
# (a `cswap list`) again only this often: the cadence of the gate's waits before there were rounds.
SMART_COMPACT_ROUND_ASK_SEC="${SMART_COMPACT_ROUND_ASK_SEC:-120}"
# A `switching` claim on the round board that old is dead: its owner died. The owner refreshes the
# stamp right before it runs `cswap switch`, so the lease has to outlast what comes after that:
# `cswap switch` (CSWAP_SWITCH_TIMEOUT_SEC plus CSWAP_KILL_AFTER_SEC, 30 + 5) and the helper's
# `accounts` confirmation (a `cswap list`, up to 30 + 5 as well), with room to spare.
SMART_COMPACT_SWITCH_CLAIM_TTL_SEC="${SMART_COMPACT_SWITCH_CLAIM_TTL_SEC:-120}"
# stopped waits for idle_prompt, which Claude Code sends once per turn after the user has not
# typed for messageIdleNotifThresholdMs (60000 by default, read from Claude Code's global config,
# see __stopped_ttl): one that has not come SMART_COMPACT_IDLE_GRACE_SEC after that is not coming,
# and the session reads as standby again (nudgeable, see __round_nudge). SMART_COMPACT_STOPPED_TTL_SEC
# is that timeout with the default threshold, used when the setting cannot be read.
SMART_COMPACT_IDLE_GRACE_SEC=20
SMART_COMPACT_STOPPED_TTL_SEC=80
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
# A stopping phase older than this means the queued /compact never ran.
SMART_COMPACT_STOPPING_TTL_SEC=120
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

# Next to this file (~/.claude/), so a moved ~/.claude keeps working. Callers
# and tests may override it after sourcing.
__HWAP_HELPER="$(dirname "${BASH_SOURCE[0]}")/hwap-helper.sh"

__cswap_bin() {
  if command -v cswap >/dev/null 2>&1; then printf 'cswap'; return 0; fi
  if [ -x "$HOME/.local/bin/cswap" ]; then printf '%s' "$HOME/.local/bin/cswap"; return 0; fi
  return 1
}

__publish_hold_until() {
  # Display only: tells statusline.sh how long this gate will still wait,
  # which matters in the buffer after a reset, when cswap already reports the
  # account as usable. Always overwritten with the gate's latest estimate (the
  # gate never reads it back), and only written while actually waiting.
  local new="$1" dir file tmp
  dir="${IC_TMP_BASE:-/tmp/claude-$(id -u)}"
  file="$dir/hwap-hold-until"
  mkdir -p "$dir" 2>/dev/null || return 0
  tmp="$(mktemp "$file.XXXXXX" 2>/dev/null)" || return 0
  if printf '%s\n' "$new" > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$file" 2>/dev/null
  else
    rm -f "$tmp" 2>/dev/null
  fi
}

__clear_hold_until() {
  # Called whenever a gate starts or finishes, so a file left behind by an
  # interrupted gate (nothing runs on SIGTERM) disappears the next time any
  # gate runs. Stop never gates and so never calls this.
  rm -f "${IC_TMP_BASE:-/tmp/claude-$(id -u)}/hwap-hold-until" 2>/dev/null
}

__cswap_add_failed_file() {
  # Where the time of the last failed `cswap add` is recorded.
  printf '%s/cswap-add-failed-at' "${IC_TMP_BASE:-/tmp/claude-$(id -u)}"
}

__cswap_add_failed() {
  # <message>: tells the user on stderr and records the time, so no gate
  # retries within CSWAP_ADD_RETRY_SEC.
  local file tmp
  echo "smart-compact: $1" >&2
  file="$(__cswap_add_failed_file)"
  mkdir -p "${file%/*}" 2>/dev/null || return 0
  tmp="$(mktemp "$file.XXXXXX" 2>/dev/null)" || return 0
  if date +%s > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$file" 2>/dev/null
  else
    rm -f "$tmp" 2>/dev/null
  fi
}

__cswap_add() {
  # Brings the login Claude Code is using under cswap's management. Returns 0
  # when `cswap add` succeeded (the caller asks the helper again), 1 when it
  # was not run (a failure is recent) or did not succeed (the user has been
  # told and the time recorded, by __cswap_add_failed). Every gate runs on
  # every tool event, so a cswap add that hangs or keeps failing must not cost
  # each of them 30 seconds or a message: hence the record.
  local file last now cswap rc=0 note=''
  file="$(__cswap_add_failed_file)"
  now=$(date +%s)
  if [ -r "$file" ]; then
    read -r last < "$file" 2>/dev/null
    case "$last" in
      ''|*[!0-9]*) ;;  # unreadable record: treated as absent
      *) [ "$now" -ge "$last" ] && [ $(( now - last )) -lt "$CSWAP_ADD_RETRY_SEC" ] && return 1 ;;
    esac
  fi
  if ! cswap="$(__cswap_bin)"; then
    __cswap_add_failed "the current login is not managed by cswap, and cswap was not found to run cswap add"
    return 1
  fi
  __run_cswap "$CSWAP_ADD_TIMEOUT_SEC" "$cswap" add || rc=$?
  if [ "$rc" -eq 0 ]; then
    rm -f "$file" 2>/dev/null
    echo "smart-compact: the current login was not managed by cswap; ran cswap add to bring it under management" >&2
    return 0
  fi
  if [ "$__CSWAP_TIMED_OUT" -eq 1 ]; then
    note=" (timeout after ${CSWAP_ADD_TIMEOUT_SEC}s)"
  fi
  __cswap_add_failed "cswap add failed (rc=$rc)$note, so the current login is not managed by cswap: run cswap add yourself. Not retrying for ${CSWAP_ADD_RETRY_SEC}s"
  return 1
}

__run_cswap() {
  # Usage: __run_cswap <seconds> <cswap> <args...>. Runs cswap with stdin and
  # both outputs on /dev/null under a limit of <seconds> when `timeout`
  # exists, and returns its exit status. Sets __CSWAP_TIMED_OUT to 1 when that
  # status means the limit was hit, else 0.
  # Backgrounded and waited for, like every sleep here, so the caller's SIGTERM
  # trap fires at once; __SLEEP_PID is what that trap kills. timeout forwards
  # the signal to cswap. -k makes timeout send KILL when cswap ignores that
  # TERM, or timeout would wait on it forever; an old timeout without -k (some
  # busybox) gets the plain form.
  local secs="$1" cswap="$2" rc=0 has_kill=0 via_timeout=0
  shift 2
  __CSWAP_TIMED_OUT=0
  if command -v timeout >/dev/null 2>&1; then
    via_timeout=1
    if timeout -k 1 1 true >/dev/null 2>&1; then
      has_kill=1
      timeout -k "$CSWAP_KILL_AFTER_SEC" "$secs" "$cswap" "$@" </dev/null >/dev/null 2>&1 & __SLEEP_PID=$!
    else
      timeout "$secs" "$cswap" "$@" </dev/null >/dev/null 2>&1 & __SLEEP_PID=$!
    fi
  else
    "$cswap" "$@" </dev/null >/dev/null 2>&1 & __SLEEP_PID=$!
  fi
  __wait_child "$__SLEEP_PID" || rc=$?
  # Only when it ran under timeout: 124 is timeout's own code after TERM, 137
  # is GNU timeout -k after it had to KILL, 143 is what BusyBox timeout exits
  # with after TERM (the same three as the helper's cswap list).
  if [ "$via_timeout" -eq 1 ] && { [ "$rc" -eq 124 ] || [ "$rc" -eq 143 ] || { [ "$has_kill" -eq 1 ] && [ "$rc" -eq 137 ]; }; }; then
    __CSWAP_TIMED_OUT=1
  fi
  return "$rc"
}

# __wait_child <pid>: waits for a child started in the background, like `wait`, except while
# __HOLD_SIGNALS is 1: a trap that ran meanwhile (and deferred itself, see __release_signals) cut the
# wait short, so it waits again for the child's own status.
__wait_child() {
  local rc r2
  wait "$1"; rc=$?
  if [ "$rc" -gt 128 ] && [ "${__HOLD_SIGNALS:-0}" = 1 ]; then
    while kill -0 "$1" 2>/dev/null; do wait "$1"; rc=$?; done
    # (bash keeps an ended child's status: asked again it gives the child's own, 127 when it has none)
    wait "$1"; r2=$?
    [ "$r2" = 127 ] || rc=$r2
  fi
  return "$rc"
}

# __HOLD_SIGNALS is 1 while __gate runs `cswap switch`, confirms it and does the board's bookkeeping
# for it: a flow whose trap honours it (the planned flow, see its __on_signal) only remembers a signal
# then, so a prompt or an unhold does not cut a switch halfway (#101). __release_signals ends that and
# calls the flow's __ON_SIGNALS_RELEASED (a function name, empty for none), which acts on what it remembered.
__HOLD_SIGNALS=0 __ON_SIGNALS_RELEASED=''
__release_signals() {
  __HOLD_SIGNALS=0
  [ -z "$__ON_SIGNALS_RELEASED" ] || "$__ON_SIGNALS_RELEASED"
  return 0
}

__helper_run() {
  # Usage: __helper_run [helper args...]. Runs the helper and leaves its stdout
  # in __HELPER_OUT (trailing newlines cut), returning its exit status. Like
  # __run_cswap it is backgrounded and waited for, with the pid in
  # __SLEEP_PID: the helper runs `cswap list`, which can hang for up to
  # CSWAP_LIST_TIMEOUT_SEC plus its kill-after, and the caller's SIGTERM trap
  # must not wait that long. The output goes through a file that is unlinked
  # at once (a write and a read descriptor on it), so a gate ended by SIGTERM
  # leaves nothing behind. When that file cannot be created the helper is not
  # run at all: __HELPER_OUT is then error:helper_tmp_failed, returning 1.
  local dir tmp wfd rfd rc=0
  __HELPER_OUT=''
  dir="${IC_TMP_BASE:-/tmp/claude-$(id -u)}"
  mkdir -p "$dir" 2>/dev/null
  if ! tmp="$(mktemp "$dir/hwap-helper-out.XXXXXX" 2>/dev/null)"; then
    # No foreground fallback: it would defer the caller's SIGTERM trap while
    # `cswap list` hangs. The gate treats any error:* as "skip this turn".
    __HELPER_OUT='error:helper_tmp_failed'
    return 1
  fi
  exec {wfd}>"$tmp" {rfd}<"$tmp"
  rm -f "$tmp"
  "$__HWAP_HELPER" "$@" >&"$wfd" & __SLEEP_PID=$!
  __wait_child "$__SLEEP_PID" || rc=$?
  __HELPER_OUT="$(cat <&"$rfd")"
  exec {wfd}>&- {rfd}<&-
  return "$rc"
}

__switch_to() {
  # Usage: __switch_to <num>. Switches to cswap account <num> and checks it
  # took effect: 0 when `cswap switch` exited 0 and the helper's `accounts`
  # then shows <num> as the active one, 1 otherwise (cswap missing, non-zero or
  # timed out, the helper failed, or another account is active). Prints
  # nothing and never sleeps: the gate decides what a failure means.
  local num="$1" cswap n active
  cswap="$(__cswap_bin)" || return 1
  __run_cswap "$CSWAP_SWITCH_TIMEOUT_SEC" "$cswap" switch "$num" || return 1
  [ -x "$__HWAP_HELPER" ] || return 1
  __helper_run accounts || return 1
  while read -r n _ active _; do
    [ "$active" = 1 ] && [ "$n" = "$num" ] && return 0
  done <<< "$__HELPER_OUT"
  return 1
}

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

# __gate_ask <planned> [<failed list>]: asks the helper for __gate: the gate's own question
# (`planned` is 0), or the `planned` query (1; its stderr is dropped, as the planned flow always
# did), with --exclude <list> when the list is not empty. The answer is in __HELPER_OUT.
__gate_ask() {
  if [ "$1" = 1 ]; then
    __helper_run planned ${2:+--exclude "$2"} 2>/dev/null
  else
    __helper_run ${2:+--exclude "$2"}
  fi
}

__gate() {
  # Usage: __gate [abort_fn] [defer] [failed_var] [mode]. Returns 0 when the active account is
  # usable, 3 when the helper failed (the caller decides what that means; the
  # message is already printed), 4 when abort_fn returned non-zero (it is
  # called right before sleeping and right before each switch attempt, and, without defer and outside
  # planned mode, before a `switch` answer touches the round board), 5 when defer is 1
  # and the helper named an account to switch to: nothing is switched (the
  # forced switch flow compacts first, then its PostCompact asks the helper again).
  # Blocks (never denies) until the active account is usable. Re-asks the
  # helper fresh every iteration (capped at 2 minutes between checks) rather
  # than trusting one static estimate, so a disabled/enabled account, a newly
  # added one or an out-of-band reset is noticed promptly. The one exception is
  # a "wait" whose <reset> is 0: nothing is known about when any account
  # clears, so <resume> is only the helper's chosen time to ask again (5
  # minutes on) and the gate sleeps right up to it, uncapped. A newly added or
  # re-enabled account is then noticed at most that much later.
  # "unmanaged" (the login in use is not a cswap account) is never switched
  # away from nor waited on: the gate runs `cswap add` once per call, with
  # stdin on /dev/null and a CSWAP_ADD_TIMEOUT_SEC limit when `timeout`
  # exists, then asks the helper again. When add fails, times out, or the
  # helper still says "unmanaged", the gate lets the turn through (return 0)
  # with a stderr hint, and records the time in <IC_TMP_BASE>/cswap-add-failed-at:
  # within CSWAP_ADD_RETRY_SEC of it no add is attempted, silently. Any earlier
  # "wait" is forgotten, hold file included.
  # The helper reports "wait <resume> <reset>" while nothing is usable. Both
  # are remembered, overwritten each time (never only moved forward, so the
  # estimate can shrink again): <resume> is reset plus the buffer. Once
  # resetsAt passes the helper may already say "ok" (fresh data, low pct) and
  # the original numbers are gone, so remembering them is what keeps the
  # buffer in effect. "ok" while the clock is still before <reset> means a
  # *different* account cleared (e.g. one enabled or added mid-pause), not
  # that the awaited one reset, so the buffer, which only exists to wait out a
  # reset that already landed, must not apply.
  # "switch <num>": __switch_to runs `cswap switch` and confirms through the
  # helper's `accounts` that <num> is now the active one. An account that fails
  # (or that the helper names again after a confirmed switch, "did not take
  # effect") goes on a failed list kept for this call, and every later helper
  # question carries --exclude <list>, so the gate neither retries it nor
  # sleeps over it. The list is a fresh one per call, unless failed_var names a
  # variable that holds one (comma separated): the gate then starts from it and
  # adds its own failures to it, so a caller that switches elsewhere too (like
  # the planned switch flow's PostCompact, which calls the gate once after its
  # own __pick_switch) shares one list with the gate. The forced switch flow passes none.
  # mode is empty (the gate described here) or `planned`, the planned switch flow's way of taking
  # part in a round, which shares everything below and differs in these points only: every helper
  # question is the `planned` query (the one asked once the right to switch is held too); only
  # `switch <num>` is acted on and any other answer (stay, ok, wait, unmanaged, an error, nothing)
  # returns 1 without a word on stderr, as does a target that is on the failed list; the session
  # has just compacted, so it is marked `compacted` on the board (instead of `skipped`); and a
  # confirmed switch returns 0 at once, because the planned switch is one account (the query may
  # still say `switch` after it). A switch that fails is handled as below: the account goes on the
  # failed lists and the next candidate is asked for. abort_fn returns 4 as always, after
  # this session has left the round (__round_leave: it is working again, so its line goes off the
  # board, and a board with no session left on it and no claim is deleted). A planned gate that is
  # waiting for the round keeps waiting when a later question to the helper fails (error), on the
  # last `switch` answer. The gate prints nothing on stderr in this mode.
  # The round board (see "the round board" below) makes the switch one decision for every
  # session of the machine. A "switch <num>" answer first starts a round (the board, when there
  # is none; but when the round the answer belongs to is over, because the board this lap read
  # before the answer is gone or replaced, or a board was deleted since, nothing is started and the
  # helper is asked again), and with defer that is all: the return is 5. Otherwise, while
  # __round_waiting names a session (it has to compact first) or another session holds the right
  # to switch (a `switching` line younger than SMART_COMPACT_SWITCH_CLAIM_TTL_SEC), nothing is
  # switched: the gate sleeps SMART_COMPACT_ROUND_POLL_SEC (abort_fn first, no hold file) and asks
  # the helper afresh, except that while the list stays non-empty the last "switch" answer is kept
  # and the helper is asked again only every SMART_COMPACT_ROUND_ASK_SEC (the roll call runs every
  # poll), or at once when the board's failed list has taken in the account that answer names.
  # While the list is not empty every lap also calls __round_nudge, which types /compact into the
  # idle sessions whose cache is still hot, so that they have compacted by the time the list is empty:
  # at once when the cache is nearly cold, else once every busy session on the list has started
  # compacting (see __round_nudge).
  # With the list empty the gate takes the right to switch (__round_claim, under the board's
  # lock, for the board generation the list was counted from; the board gone or replaced means ask
  # again). The holder is a token of the session and this process (__round_token), so two gates of
  # one session do not share a claim. The gate always asks the helper once more, then refreshes
  # the claim right before it switches (__round_refresh, which also fails when another session
  # has started compacting meanwhile; the claim is then given back), and switches only if the
  # helper still says "switch" and the refresh went through: success ends the round (the board is
  # deleted), a failure goes on the board's failed list and the round stays (every helper question
  # carries this call's failed list plus the board's). When the helper says "ok" and a round is
  # on, the helper's `planned` answer decides: "stay" ends the round, "switch" leaves it and nudges
  # the idle sessions on its list by the same rules (__round_nudge), anything else leaves it. That
  # question is asked at most once per SMART_COMPACT_ROUND_ASK_SEC by all the gates of the machine
  # together (the board's `checked` line, __round_check_due); the others let the turn through.
  # Every clear is conditional on the board that was looked at (__round_clear_if): a newer round
  # is left alone. A gate without defer marks its own session `skipped` on the board (nothing can
  # compact it from here, so nobody waits for it; a session the board has as `compacting` keeps
  # that mark). Without a board (it could not be made) every step above is skipped and the gate
  # switches directly. The board's lock is only held to read or write the board: the helper, the
  # roll call, cswap and sleep all run outside it, and no state lock is held with it.
  # Every sleep, the helper call and the cswap commands run in the background
  # and are waited for, so a SIGTERM trap in the caller fires at once instead
  # of after they finish. Their pid goes in __SLEEP_PID, the same variable the
  # caller's own sleeps use, so the trap kills whichever one is running.
  local abort_fn="${1:-}" defer="${2:-}" fv="${3:-}" mode="${4:-}" pl=0 hold_until=0 reset_at=0 add_tried=0 last_target='' __gate_failed=''
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  local me pending='' have_pending=0 cached='' cached_id='' ask_at=0 scan_id stale
  me="$(__round_token)"
  [ "$mode" != planned ] || pl=1
  # what a `switch` answer looks like (the gate takes any text after "switch " for the account)
  local switch_re='^switch '
  [ "$pl" = 0 ] || switch_re='^switch [0-9]+$'
  [ -n "$fv" ] || fv=__gate_failed
  __clear_hold_until
  while :; do
    local result now wait_s target failed board claimed waiting crc detail line seen seen_ended joined src
    # What failed is this call's list plus the round's, when a round is on (read without the
    # lock: a stale answer only costs one more helper question). With no board it is the list
    # of this call alone, as it always was.
    # (the round this lap's answer belongs to, for __round_start below: the ended marker first, then
    # the board, so that a board deleted between the two reads changes one or the other)
    seen_ended="$(__round_ended_read)"
    __round_read
    seen=''
    [ "$RB_exists" = 0 ] || seen="$RB_id"
    failed="${!fv}"
    __failed_merge failed "$RB_failed"
    if [ "$have_pending" = 1 ]; then
      # The helper's answer from the question asked once the right to switch was taken.
      result="$pending" pending='' have_pending=0
    elif [ -n "$cached" ] && [ "$RB_id" = "$cached_id" ] \
        && [ $(( $(date +%s) - ask_at )) -lt "$SMART_COMPACT_ROUND_ASK_SEC" ] \
        && ! __failed_has "$failed" "${cached#switch }"; then
      # Waiting for the round: the helper was asked less than ROUND_ASK_SEC ago and the board is
      # still the one the wait began on, so its "switch" answer stands (a claim asks again before
      # anything is switched). A board that is gone or replaced is news: ask. So is the board's
      # failed list having taken in that very account meanwhile (another session's switch to it
      # failed): the answer is stale, and the helper is asked at once for the next candidate.
      result="$cached" cached=''
    elif [ -x "$__HWAP_HELPER" ]; then
      # The accounts that failed to switch are left out of the helper's
      # candidates (--exclude), though their resets still count for a wait.
      stale="$cached" cached=''
      __gate_ask "$pl" "$failed"
      result="$__HELPER_OUT"
      ask_at=$(date +%s)
      # A planned gate that is waiting for the round (it has a `switch` answer from this very
      # board) goes on waiting when the helper fails: the wait can last hours and a `cswap list`
      # that timed out once says nothing about it.
      if [ "$pl" = 1 ] && [ -n "$stale" ] && [ "$RB_id" = "$cached_id" ] && [[ "$result" == error:* ]] \
          && ! __failed_has "$failed" "${stale#switch }"; then
        result="$stale"
      fi
    else
      result="error:hwap_helper_not_found ($__HWAP_HELPER)"
    fi
    if [ "$pl" = 1 ]; then
      # Planned mode acts on a well-formed `switch <num>` and nothing else (no message, no wait,
      # no round of its own for another answer); the helper naming an account that failed is no
      # switch either.
      [[ "$result" =~ $switch_re ]] || return 1
      ! __failed_has "$failed" "${result#switch }" || return 1
    fi
    case "$result" in
      error:*)
        echo "smart-compact: cswap check failed (${result#error:}); skipping rate-limit gate for this turn" >&2
        return 3  # The gate hook maps this to exit 1, not 2: Claude Code treats exit 2 as a "deny" and aborts the turn; we want to continue instead.
        ;;
      wait\ *)
        read -r _ hold_until reset_at <<< "$result"
        __publish_hold_until "$hold_until"
        last_target=''
        ;;
      unmanaged)
        # cswap lists accounts but none is active: the login in use is not one
        # cswap knows. Never switch it away (cswap could not switch back), and
        # whatever an earlier "wait" said no longer applies, so drop it
        # instead of sleeping on a stale hold_until.
        hold_until=0 reset_at=0 last_target=''
        __clear_hold_until
        if [ "$add_tried" -eq 0 ]; then
          add_tried=1
          # Added: ask the helper again, so the normal rules apply to it now.
          __cswap_add && continue
        else
          # Added once already, yet still not managed: do not loop.
          __cswap_add_failed "cswap add succeeded but the current login is still not managed by cswap; not trying again for ${CSWAP_ADD_RETRY_SEC}s"
        fi
        return 0
        ;;
      switch\ *)
        # The active account is exhausted but an enabled one is usable. The
        # helper only names it, so the switch happens here, and __switch_to
        # confirms it took effect. A failed account goes on the failed list,
        # which the next helper question excludes, so it is not tried again
        # during this call; the helper then names another one, or reports
        # "wait"/"ok". No sleep is needed: the loop is bounded because a failed
        # account is excluded, and a target the helper names again right after a
        # confirmed switch is treated as not having taken effect and excluded too.
        target="${result#switch }"
        # A round is on from here (see the round board): it exists before the forced flow
        # takes over, and it is what makes the other sessions' switch points hold back. When
        # it cannot be made (no lock, no write) there is no board and the gate switches as it
        # always did.
        # The answer belongs to the round this lap looked at (seen, seen_ended). When that round has
        # ended meanwhile (another session switched and deleted the board, after the helper answered or
        # while this gate kept the answer through its wait, or a whole round came and went while there
        # was no board to see), the answer is stale: a new board made from it would wait for every
        # session that needs a compact, for an account that may already be the active one.
        # __round_start then makes nothing (2) and the helper is asked again (#82).
        board=0 claimed=0
        # (a caller that may no longer switch does not touch the board either: its `skipped` would let the other
        # sessions stop waiting for a flow of this session that started since, see the forced flow's __hw_fallback_ok)
        if [ "$defer" != 1 ] && [ "$pl" = 0 ] && [ -n "$abort_fn" ] && ! "$abort_fn"; then
          __round_list_drop; __clear_hold_until; return 4
        fi
        now=$(date +%s)
        __round_start "$now" "$seen" "$seen_ended"; src=$?
        [ "$src" != 2 ] || continue
        [ "$src" != 0 ] || board=1
        if [ "$defer" = 1 ]; then
          __clear_hold_until
          return 5
        fi
        if [ "$board" = 1 ]; then
          joined="$RB_id"
          # This gate cannot start a forced compact for its session (the forced flow, which can,
          # passes defer), so the round must not wait for it: mark it skipped. A session that
          # is compacting or compacted keeps that mark. In planned mode the session has just
          # compacted, though the board may have been made after the forced flow's PostCompact
          # looked: it is marked so.
          if [ "$pl" = 1 ]; then
            __round_mark "${SMART_COMPACT_SELF:-}" compacted "$now"
          else
            __round_skip "${SMART_COMPACT_SELF:-}" "$now"
          fi
          # Sessions this round still waits for (counted outside the board's lock). While there
          # are any, and while another session holds the right to switch, nothing is switched:
          # sleep, then ask the helper afresh. The wait publishes no hold file.
          scan_id="$RB_id"
          # The mark reads the board again (unless the session id is unusable: then RB_* stay as
          # __round_start left them): when it is gone (RB_id empty) or another took its place since
          # __round_start (joined is the board that call left), the round ended meanwhile, so ask
          # again, as for a claim that finds the board gone. Waiting on would keep the answer for
          # no board at all (an empty scan_id), and the next lap, finding no board, would take it
          # for the board it waited on and make a new one from the stale answer (#82).
          [ -n "$scan_id" ] && [ "$scan_id" = "$joined" ] || continue
          detail="$(__round_waiting_detail "$now")"
          waiting=''
          while IFS= read -r line; do waiting+="${line%%$'\t'*}"$'\n'; done <<< "$detail"
          waiting="${waiting%$'\n'}"
          crc=2
          if [ -z "$waiting" ]; then __round_claim "$me" "$now" "$scan_id"; crc=$?; fi
          case "$crc" in
            0) claimed=1 ;;
            1)
              # The board is gone: whoever ended the round may have switched. Ask again.
              continue ;;
            2)
              cached="$result" cached_id="$scan_id"
              __clear_hold_until
              # (the list for the statusline: written every lap, and removed when it is empty)
              __round_list_write "$scan_id" "$(date +%s)" "$detail"
              # (only with a list: when the list is empty another session holds the right to switch, and
              # nobody has to be sent anything)
              [ -z "$waiting" ] || __round_nudge "$now" "$detail" "$scan_id"
              if [ -n "$abort_fn" ] && ! "$abort_fn"; then
                [ "$pl" = 0 ] || __round_leave "${SMART_COMPACT_SELF:-}" "$scan_id"
                __round_list_drop
                return 4
              fi
              sleep "$SMART_COMPACT_ROUND_POLL_SEC" >/dev/null 2>&1 & __SLEEP_PID=$!
              wait "$__SLEEP_PID"
              continue ;;
          esac
          # (3: the board could not be written. No claim to make, switch as before.)
        fi
        if [ "$claimed" = 1 ]; then
          # Holding the right to switch: confirm, outside the lock, that a switch is still wanted.
          # The answer that led here may predate another session's switch (this call may even
          # have made a new board after that switch ended the old one), so it is always asked
          # again, with the failed accounts of this call and of the board.
          failed="${!fv}"
          __failed_merge failed "$RB_failed"
          __gate_ask "$pl" "$failed"
          # (planned mode takes only a well-formed `switch <num>` for an account that has not
          # failed; the answer it does not take goes through the check at the top of the loop)
          if [[ "$__HELPER_OUT" =~ $switch_re ]] \
              && { [ "$pl" = 0 ] || ! __failed_has "$failed" "${__HELPER_OUT#switch }"; }; then
            target="${__HELPER_OUT#switch }"
          else
            # No longer a switch: give the right back and treat the new answer like any other.
            __round_release "$me"
            pending="$__HELPER_OUT" have_pending=1
            continue
          fi
        fi
        # A failed or slow `cswap switch` can outlast the wait (up to ~35 s): if
        # the caller says stop meanwhile, never start another switch, which
        # would change the account machine-wide after the wait is over.
        if [ -n "$abort_fn" ] && ! "$abort_fn"; then
          [ "$claimed" = 0 ] || __round_release "$me"
          [ "$pl" = 0 ] || [ "$board" = 0 ] || __round_leave "${SMART_COMPACT_SELF:-}" "$RB_id"
          __round_list_drop
          __clear_hold_until; return 4
        fi
        if __failed_has "$failed" "$target"; then
          # Excluded, yet named again: the helper ignores --exclude. Stop
          # here instead of spinning.
          echo "smart-compact: the helper named account $target again after it failed (${failed}); skipping rate-limit gate for this turn" >&2
          [ "$claimed" = 0 ] || __round_release "$me"
          __clear_hold_until
          return 3
        fi
        # The claim's lease runs from here: the re-ask above can have taken a while. A refresh that
        # does not go through means the claim is no longer this call's (the board is gone or
        # another session took the claim over): nothing is switched, ask again.
        if [ "$claimed" = 1 ] && ! __round_refresh "$me" "$(date +%s)"; then
          __round_release "$me"
          continue
        fi
        if [ "$target" = "$last_target" ]; then
          # The last switch was confirmed, yet the helper wants this account
          # again: whatever it sees differs from cswap's `accounts`.
          echo "smart-compact: switching to account $target did not take effect" >&2
          __failed_add "$fv" "$target"
          [ "$board" = 0 ] || __round_release "$me" "$target"
        elif __HOLD_SIGNALS=1; __switch_to "$target"; then
          last_target="$target"
          # The round is over (this also gives the right to switch back), unless a newer round has
          # replaced the one this call took part in.
          [ "$board" = 0 ] || __round_clear_if "$RB_id" "$me"
          __release_signals
          # The planned switch is one account: done, whatever the query says now.
          [ "$pl" = 0 ] || return 0
        else
          # (planned mode is silent, as the planned flow always was; its other messages above are
          # not reachable in it: it returns before them)
          [ "$pl" = 1 ] || echo "smart-compact: switching to account $target failed (cswap switch did not succeed, or the account is not active afterwards)" >&2
          __failed_add "$fv" "$target"
          # The failure stays on the board for the rest of the round.
          [ "$board" = 0 ] || __round_release "$me" "$target"
          __release_signals
        fi
        continue
        ;;
      *)
        last_target=''
        if [ "$result" = ok ] && [ "$RB_exists" = 1 ] && [ -x "$__HWAP_HELPER" ]; then
          # A round is on and the active account is usable. When the helper's planned query does
          # not want a switch either, nobody is waiting for the round any more: end it, and every
          # session it held back goes on with its own account. `switch <n>` there (a planned
          # switch, which a later round handles) or an error leaves the round as it is. Either
          # way this gate lets the turn through as it always did. The planned question takes a
          # while, so the clear only applies to the board that was looked at before it. It is
          # asked at most once per SMART_COMPACT_ROUND_ASK_SEC for the whole machine
          # (__round_check_due), as a round that is waiting for sessions that use their tools all
          # the while would otherwise ask it on every one of their hook events.
          # `switch <n>` means the round is still wanted, and the idle sessions it waits for need
          # someone to type their /compact: maybe no gate waits for the list (the session that
          # started the round was unheld, and nobody else waits). So this gate nudges, by the rules
          # of a waiting gate's lap (__round_nudge), for the board that was looked at.
          if __round_check_due "$(date +%s)"; then
            __gate_ask 1 "$failed"
            case "$__HELPER_OUT" in
              stay) __round_clear_if "$RB_id" "$me" ;;
              switch\ *)
                # (the answer is about the board the check stamped (__CHECKED_ID, __CHECKED_ENDED: it may differ from
                # the one this lap read, and it cannot be checked again for ROUND_ASK_SEC). When that board was
                # replaced or a board was deleted while the question ran, the answer says nothing about the round there
                # now, so nothing is nudged this time; __round_nudge checks the id once more under the lock, right before
                # each key)
                if [ "$(__round_ended_read)" = "$__CHECKED_ENDED" ] && __round_is "$__CHECKED_ID"; then
                  now=$(date +%s)
                  detail="$(__round_waiting_detail "$now")"
                  [ -z "$detail" ] || __round_nudge "$now" "$detail" "$__CHECKED_ID"
                fi ;;
            esac
          fi
        fi
        ;;
    esac
    now=$(date +%s)
    if [ "$result" = "ok" ] && [ "$now" -lt "$reset_at" ]; then
      __clear_hold_until
      return 0
    fi
    wait_s=$(( hold_until - now ))
    if [ "$wait_s" -le 0 ]; then
      __clear_hold_until
      return 0
    fi
    # The 2 minute cap does not apply while the reset is unknown (see above).
    if [ "$wait_s" -gt 120 ] && ! { [[ "$result" == wait\ * ]] && [ "$reset_at" -eq 0 ]; }; then wait_s=120; fi
    if [ -n "$abort_fn" ] && ! "$abort_fn"; then __round_list_drop; __clear_hold_until; return 4; fi
    sleep "$wait_s" >/dev/null 2>&1 & __SLEEP_PID=$!
    wait "$__SLEEP_PID"
  done
}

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

# __session_field <sessionId> <key>: prints the value of one state key (IC_<key>, e.g. phase
# or pc_pid) of that session, as __state_read reads it (its default when the file has none),
# nothing when the session's state directory is not known. Read in a subshell like
# __session_mux, so a caller's own IC_* stay as they are. Takes no lock, so it only reads.
__session_field() {
  local tp dir n
  case "${2:-}" in ''|*[!A-Za-z0-9_]*) return 0 ;; esac
  tp="$(__session_transcript "${1:-}")"
  [ -n "$tp" ] || return 0
  dir="$(__session_dir "$tp" "$1")"
  [ -n "$dir" ] || return 0
  n="IC_$2"
  ( __state_read "$dir"; printf '%s' "${!n:-}" )
}

# __session_project <cwd>: the last part of a session's directory (what the user calls its project), or `-`
# when there is none (an empty cwd, or the `-` __sessions_scan puts for one). Trailing slashes do not count and
# `/` is `/`. It forks nothing.
__session_project() {
  local c="${1:--}"
  while [ "${#c}" -gt 1 ] && [ "${c%/}" != "$c" ]; do c="${c%/}"; done
  case "$c" in /) printf '/' ;; *) printf '%s' "${c##*/}" ;; esac
}

# __session_matches <query> <pid> <sessionId> <name> <nameSource> <cwd>: 0 when <query> names that session (the
# fields of a __sessions_scan line): its name when the user gave it (nameSource user), its project
# (__session_project), its claude pid or its sessionId equals <query> exactly. The one rule of
# __session_resolve and of the completion's token count.
__session_matches() {
  local q="$1" name="$4"
  [ "$5" = user ] || name=-
  [ "$(__session_project "$6")" = "$q" ] || [ "$2" = "$q" ] || [ "$3" = "$q" ] \
    || { [ "$name" != - ] && [ "$name" = "$q" ]; }
}

# __session_resolve <query>: the live interactive sessions (__sessions_scan) that <query> names,
# one line each, tab separated: <pid> <sessionId> <project> <name>. A session matches when its
# name, given by the user (nameSource user), is exactly <query>, or when the basename of its
# directory (the project) is, or when its claude pid or its sessionId is (the pid is what the
# listing of an ambiguous query shows, so it is the way to be more specific when two sessions
# have no name of their own, and a held session cannot be renamed). <name> is "-" when the user
# gave none. No line when nothing matches (or <query> is empty); the caller decides what none,
# one and several lines mean.
__session_resolve() {
  local q="${1:-}" pid sid status wf name ns cwd
  [ -n "$q" ] || return 0
  while IFS=$'\t' read -r pid sid status wf name ns cwd; do
    [ -n "$pid" ] || continue
    if __session_matches "$q" "$pid" "$sid" "$name" "$ns" "$cwd"; then
      [ "$ns" = user ] || name=-
      printf '%s\t%s\t%s\t%s\n' "$pid" "$sid" "$(__session_project "$cwd")" "$name"
    fi
  done < <(__sessions_scan)
  return 0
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

# __skip_clear: drops the window's skip (/smart-compact-skip) from the IC_* variables; the caller holds
# the lock and writes. SessionStart and an expired window call it, and so does resume (#97).
__skip_clear() {
  IC_skip=0 IC_skip_key='' IC_skip_win='' IC_skip_resets=0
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

__round_file() { printf '%s/smart-compact-round' "${IC_TMP_BASE:-/tmp/claude-$(id -u)}"; }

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

# __round_put <sessionId> <state> <epoch>: sets that session's line in RB_sessions, replacing
# the one it had (a session never has two).
__round_put() {
  local out='' s st e
  while read -r s st e; do
    [ -n "$s" ] && [ "$s" != "$1" ] && out+="$s $st $e"$'\n'
  done <<< "$RB_sessions"
  RB_sessions="${out}$1 $2 $3"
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

# __round_waiting <now>: prints the sessionId of every session this round still waits for, one
# per line, and nothing when none: the first column of __round_waiting_detail, which has the rules.
__round_waiting() {
  local line
  while IFS= read -r line; do
    printf '%s\n' "${line%%$'\t'*}"
  done < <(__round_waiting_detail "$@")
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

# __round_hold <abort_fn> <failed_var>: blocks until the round is over, for a PostCompact that must
# not send its follow-up key (or let a compact that is nobody's go on as if nothing happened) while
# the round is on: a compact of this session does not end the round for the others, and a key typed
# now would start work on the account the round is about to switch away from. Returns 0 when the
# board is gone (the round is over, which includes a board that was never there: nothing is asked
# then) and 4 when abort_fn says stop. abort_fn is called right before each sleep (and the gates
# below call it themselves, as they do for any caller), so a hook that is told to stop (claude gone,
# another hook took the phase) leaves within one poll; <failed_var> names the caller's failed list,
# as for __gate.
# The holder takes part in the round instead of only waiting for it, because the sessions the round
# waited for may all have left while it was held (a planned round can outlive every waiter): then
# nobody else would switch. So the first look, and every SMART_COMPACT_ROUND_ASK_SEC after, it
#   1. runs __gate in planned mode (a `switch <num>` from the planned query makes it join the round,
#      wait for the sessions that still have to compact, claim the right to switch and switch; any
#      other answer returns 1 at once),
#   2. when the board is still there, runs the default __gate (it joins a forced round when the
#      active account is used up; with a usable account it asks the planned query at most once per
#      SMART_COMPACT_ROUND_ASK_SEC for the whole machine and ends the round on `stay`). A helper
#      error (3) is no reason to stop: the hold goes on.
# Every look at the board is a read without the lock, and nothing here holds a lock while it waits:
# the gates keep the rules of the board's lock, and the sleep (SMART_COMPACT_ROUND_POLL_SEC, in the
# background with its pid in __SLEEP_PID, like the gates') runs outside of any. The state lock is
# the caller's business and is not held here.
__round_hold() {
  local abort_fn="${1:-}" fv="${2:-}" ask_at=0 now rc
  while :; do
    __round_exists || return 0
    now=$(date +%s)
    if [ "$now" -lt "$ask_at" ] || [ $(( now - ask_at )) -ge "$SMART_COMPACT_ROUND_ASK_SEC" ]; then
      __gate "$abort_fn" '' "$fv" planned; rc=$?
      __SLEEP_PID=
      [ "$rc" != 4 ] || return 4
      if __round_exists; then
        # (stderr off: while the hook holds, "skipping rate-limit gate for this turn" after a helper
        # error would be every ASK_SEC and is not true of a hold, which goes on)
        __gate "$abort_fn" '' "$fv" 2>/dev/null; rc=$?
        __SLEEP_PID=
        [ "$rc" != 4 ] || return 4
      fi
      ask_at=$(date +%s)
      __round_exists || return 0
    fi
    if [ -n "$abort_fn" ] && ! "$abort_fn"; then return 4; fi
    sleep "$SMART_COMPACT_ROUND_POLL_SEC" >/dev/null 2>&1 & __SLEEP_PID=$!
    wait "$__SLEEP_PID"
    __SLEEP_PID=
  done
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

# __history_latest <hist> <ledger>: the newest history line for that
# ledger (field 2), or empty.
__history_latest() {
  [ -r "${1:-}" ] || return 0
  IC_LEDGER="${2:-}" awk -F'\t' '$2 == ENVIRON["IC_LEDGER"] { l = $0 } END { if (l != "") print l }' "$1"
}

# __history_record <hist> <ledger> <done> <current_line> <dirty> [<switched>]:
# appends one line
#   ts ledger done key p5 r5 p7 r7 dirty c5 c7 b5done b5pct b5r b7done b7pct b7r
# and keeps only the newest SMART_COMPACT_HISTORY_PER_ACCOUNT lines of that
# key. <current_line> is the helper's `current` line. A <dirty> above 0 (the
# user spoke or a compact ran) or a <switched> of 1 (the session's previous
# entry was for another ledger) rebases both windows; only <dirty> is stored.
# Prints `skipped` (nothing written) when it is not a usage reading with a
# known key, else `counted` when a window got a per-task consumption, else
# `baseline`.
# c5/c7 are '-' when the entry yields no number. b* is the window's baseline
# snapshot this entry carries: the entry itself after a rebase, the previous
# entry's snapshot when the delta is 0.
__history_record() {
  local __hist="$1" __ledger="$2" __done="$3" __cur="$4" __dirty="${5:-0}" __switched="${6:-0}"
  local __tag __key __p5 __r5 __p7 __r7 __thr5 __thr7 __buf __tol __rest
  local __prev __out __status __line __tmp='' __tmp2=''
  read -r __tag __key __p5 __r5 __p7 __r7 __thr5 __thr7 __buf __tol __rest <<< "$__cur"
  if [ "$__tag" != usage ] || [ -z "$__key" ] || [ "$__key" = - ] || [ -z "$__tol" ]; then
    printf skipped
    return 0
  fi
  __lock "$(dirname "$__hist")/smart-compact-history.lock" || return 1
  __prev="$(__history_latest "$__hist" "$__ledger")"
  __out="$(IC_PREV="$__prev" IC_LEDGER="$__ledger" awk -v ts="$(date +%s)" -v done="$__done" -v key="$__key" \
    -v p5="$__p5" -v r5="$__r5" -v p7="$__p7" -v r7="$__r7" -v dirty="$__dirty" -v switched="$__switched" -v tol="$__tol" '
    # Sets OC (consumption or "-") and returns 1 when the window is rebased
    # onto this entry, 0 when the previous baseline is carried.
    function calc(pct, r, bd, bp, br,    d) {
      OC = "-"
      if (all || r - br > tol || br - r > tol) return 1
      d = pct - bp
      if (d < -1e-9 || done - bd <= 0) return 1
      if (d <= 1e-9) return 0
      OC = sprintf("%.4f", d / (done - bd))
      sub(/0+$/, "", OC); sub(/\.$/, "", OC)
      return 1
    }
    BEGIN {
      OFS = "\t"
      n = split(ENVIRON["IC_PREV"], P, "\t")
      all = (n == 0 || done <= P[3] + 0 || key != P[4] || dirty + 0 > 0 || switched + 0 > 0)
      rb5 = calc(p5, r5, P[12] + 0, P[13] + 0, P[14] + 0); c5 = OC
      rb7 = calc(p7, r7, P[15] + 0, P[16] + 0, P[17] + 0); c7 = OC
      print ((c5 != "-" || c7 != "-") ? "counted" : "baseline")
      print ts, ENVIRON["IC_LEDGER"], done, key, p5, r5, p7, r7, dirty + 0, c5, c7, \
        rb5 ? done : P[12], rb5 ? p5 : P[13], rb5 ? r5 : P[14], \
        rb7 ? done : P[15], rb7 ? p7 : P[16], rb7 ? r7 : P[17]
    }')"
  __status="${__out%%$'\n'*}"
  __line="${__out#*$'\n'}"
  __tmp="$(mktemp "$__hist.XXXXXX" 2>/dev/null)" && __tmp2="$(mktemp "$__hist.XXXXXX" 2>/dev/null)" || {
    rm -f "$__tmp" 2>/dev/null; __unlock; return 1
  }
  { [ -r "$__hist" ] && cat "$__hist"; printf '%s\n' "$__line"; } > "$__tmp" 2>/dev/null
  # Drop this key's lines beyond the newest <keep> (the file is in append order).
  if awk -F'\t' -v k="$__key" -v keep="$SMART_COMPACT_HISTORY_PER_ACCOUNT" \
       'NR == FNR { if ($4 == k) total++; next } $4 == k && ++seen <= total - keep { next } { print }' \
       "$__tmp" "$__tmp" > "$__tmp2" 2>/dev/null && mv -f "$__tmp2" "$__hist" 2>/dev/null; then
    rm -f "$__tmp"
  else
    rm -f "$__tmp" "$__tmp2" 2>/dev/null
    __unlock
    return 1
  fi
  __unlock
  printf '%s' "$__status"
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

# __proc_start <pid>: the process's start time (field 22 of /proc/<pid>/stat,
# clock ticks since boot), empty when it cannot be read.
__proc_start() {
  local __s
  { read -r __s < "/proc/$1/stat"; } 2>/dev/null || return 0
  __s="${__s##*) }"
  set -- $__s
  printf '%s' "${20:-}"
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

# __mux_box_scan <prompt prefix> <rule char> < screen: finds the last line
# starting with the prefix whose line above is a rule and that is followed,
# after any continuation lines, by another rule. A rule starts at column 0
# and is at least 8 rule chars, then only trailing spaces: continuation
# lines are indented two spaces, and under screen's lossy hardcopy a CJK
# character such as 一/丁 has the same low byte as ─, so a short or
# indented run of them is draft text, not a rule. Prints "<box lines>
# <0-based line of the first one> <1 if text>", or nothing when there is
# no such box. The line above the prompt may be a border with a name in it
# (see istop). Either border may carry the overflow marker
# (SMART_COMPACT_BOX_MORE_RE, see ismore). With a third argument `text`,
# prints the box's text instead (prompt prefix and every space removed). With
# `rows`, prints "<hint> <more> <pasted>" (1 or 0 each: the stash hint on the
# nearest non-blank line above the top border, the overflow marker on a border, a pasted
# text placeholder in a row) and then the box's rows, one per line: the prompt
# prefix or the 2-space continuation indent and trailing spaces dropped.
# The stats line has a fourth field: 1 when the first line above the top rule
# that is neither blank nor the stash hint is a dialog's
# SMART_COMPACT_DIALOG_SEND_RE line, a fifth: 1 when any line above the top
# rule is Claude Code's queued line (SMART_COMPACT_QUEUED_RE), and a sixth: 1 when the
# box is one row reading SMART_COMPACT_QUEUED_BOX_RE (its cursor decides,
# __mux_inputbox_state). Byte-based (LC_ALL=C).
__mux_box_scan() {
  IC_P="$1" IC_R="$2" IC_M="${3:-}" IC_HINT="$SMART_COMPACT_STASH_HINT_RE" IC_MORE="$SMART_COMPACT_BOX_MORE_RE" \
    IC_PASTED="$SMART_COMPACT_PASTED_RE" IC_SEND="$SMART_COMPACT_DIALOG_SEND_RE" \
    IC_QUE="$SMART_COMPACT_QUEUED_RE" IC_QH="$SMART_COMPACT_QUEUED_HINT" IC_QH2="${SMART_COMPACT_QUEUED_HINT/·/$'\xb7'}" \
    IC_QBOX="$SMART_COMPACT_QUEUED_BOX_RE" LC_ALL=C awk '
    function isrule(s,    t, n) { t = s; sub(/ +$/, "", t); n = 0
      while (index(t, R) == 1) { t = substr(t, length(R) + 1); n++ }
      return t == "" && n >= 8 }
    # The top border may carry the session name: >= 8 rules, a space, the
    # name, and always a closing " " + one rule char. The bottom border never
    # does, so it keeps using isrule.
    function istop(s,    t, n) { if (isrule(s)) return 1
      t = s; sub(/ +$/, "", t); n = 0
      while (index(t, R) == 1) { t = substr(t, length(R) + 1); n++ }
      return n >= 8 && substr(t, 1, 1) == " " && length(t) >= length(R) + 2 \
        && substr(t, length(t) - length(R)) == " " R }
    # A border that shows "↑ N more" / "↓ N more": rules, a space, the marker.
    function ismore(s,    t, n) { t = s; n = 0
      while (index(t, R) == 1) { t = substr(t, length(R) + 1); n++ }
      return n >= 3 && substr(t, 1, 1) == " " && t ~ ENVIRON["IC_MORE"] }
    function rtrim(s) { sub(/ +$/, "", s); return s }
    # Claude Code'"'"'s queued line: the head, then nothing or the start of the hint (see SMART_COMPACT_QUEUED_HINT).
    function isqueued(s,    t) { if (s !~ ENVIRON["IC_QUE"]) return 0
      t = s; sub(ENVIRON["IC_QUE"], "", t); t = rtrim(t)
      return t == "" || index(ENVIRON["IC_QH"], t) == 1 || index(ENVIRON["IC_QH2"], t) == 1 }
    BEGIN { P = ENVIRON["IC_P"]; R = ENVIRON["IC_R"] }
    { L[NR] = $0 }
    END {
      found = 0
      for (i = 1; i <= NR; i++) {
        # (under an overflow marker the first row shown can be a continuation row)
        if (i < 2) continue
        if (!((index(L[i], P) == 1 && (istop(L[i - 1]) || ismore(L[i - 1]))) \
          || (ismore(L[i - 1]) && substr(L[i], 1, 2) == "  "))) continue
        for (j = i + 1; j <= NR && !isrule(L[j]) && !ismore(L[j]); j++) ;
        if (j > NR) continue
        text = substr(L[i], length(P) + 1)
        for (k = i + 1; k < j; k++) text = text L[k]
        gsub(/ /, "", text)
        n = j - i; row = i - 1; has = (text != ""); btext = text; found = 1
        bi = i; bj = j
      }
      if (!found) exit
      # Above the top rule, going up: blank (or whitespace-only) lines are
      # skipped, and so are the right-aligned hint lines Claude Code draws
      # there (10 or more leading spaces: `draft stashed`, which sets hint1,
      # `ctrl+r to search history · draft stashed`, `ctrl+y to paste deleted
      # text`). The first other line decides whether a dialog is open: the
      # 2.1.346 order is the Send line, a blank line or a hint line, the rule.
      # The line right above the rule is Claude Code'"'"'s notification row and is
      # skipped whatever it holds (#102: `tmux focus-events off · …`, drawn
      # left-aligned for a while under a tmux without focus-events).
      hint1 = 0; dlg = 0
      for (k = bi - 2; k >= 1; k--) {
        if (L[k] ~ /^ *$/) continue
        if (L[k] ~ /^          /) { if (L[k] ~ ENVIRON["IC_HINT"]) hint1 = 1; continue }
        if (k == bi - 2) { if (L[k] ~ ENVIRON["IC_HINT"]) hint1 = 1; continue }
        dlg = (L[k] ~ ENVIRON["IC_SEND"]); break
      }
      que = 0
      for (k = bi - 2; k >= 1; k--) if (isqueued(L[k])) { que = 1; break }
      r = L[bi]; qbox = 0
      if (n == 1 && index(r, P) == 1) { r = substr(r, length(P) + 1); qbox = (rtrim(r) ~ ENVIRON["IC_QBOX"]) }
      if (ENVIRON["IC_M"] == "rows") {
        hint = hint1
        more = (ismore(L[bi - 1]) || ismore(L[bj]))
        r = L[bi]; if (index(r, P) == 1) r = substr(r, length(P) + 1); else r = substr(r, 3)
        pasted = 0; rows = rtrim(r)
        for (k = bi + 1; k < bj; k++) {
          r = L[k]; if (substr(r, 1, 2) == "  ") r = substr(r, 3)
          rows = rows "\n" rtrim(r)
        }
        # (rows joined by a space: a placeholder wrapped at one of its spaces lost it)
        pj = rows; gsub(/\n/, " ", pj); pasted = (pj ~ ENVIRON["IC_PASTED"])
        printf "%d %d %d\n%s\n", hint, more, pasted, rows
        exit
      }
      if (ENVIRON["IC_M"] == "text") printf "%s", btext
      else printf "%d %d %d %d %d %d", n, row, has, dlg, que, qbox
    }'
}

# __mux_box_text <tmux socket> <pane>: the input box's text with every space
# removed (wrapping and continuation indent only add spaces), for comparing
# with a known text. tmux only: screen's hardcopy keeps one byte per
# character, so its text cannot be compared. Fails when there is no box.
__mux_box_text() {
  local __scr __t
  __scr="$(tmux -S "$1" capture-pane -p -t "$2" 2>/dev/null)" || return 1
  __t="$(printf '%s\n' "$__scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80' text)"
  [ -n "$__t" ] || return 1
  printf '%s' "$__t"
}

# __mux_box_read <tmux socket> <pane>: one capture of the pane through
# __mux_box_scan's `rows`: "<hint> <more> <pasted>" and then the rows. tmux
# only (screen's hardcopy keeps one byte per character). Fails when there is
# no box.
__mux_box_read() {
  local __scr __t
  __scr="$(tmux -S "$1" capture-pane -p -t "$2" 2>/dev/null)" || return 1
  __t="$(printf '%s\n' "$__scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80' rows)"
  [ -n "$__t" ] || return 1
  printf '%s\n' "$__t"
}

# __mux_pane_width <tmux socket> <pane>: the pane's width in columns.
__mux_pane_width() {
  local __w
  __w="$(tmux -S "$1" display-message -p -t "$2" '#{pane_width}' 2>/dev/null)" || return 1
  case "$__w" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' "$__w"
}

# __mux_dialog_scan < screen: prints 1 when the last
# SMART_COMPACT_DIALOG_FOOTER_LINES non-empty lines hold one of
# SMART_COMPACT_DIALOG_HINT_RE, case-insensitively (a dialog that took the whole input area; only
# asked when no box was found), else 0. Byte-based (LC_ALL=C).
__mux_dialog_scan() {
  IC_HINT="$SMART_COMPACT_DIALOG_HINT_RE" IC_N="$SMART_COMPACT_DIALOG_FOOTER_LINES" LC_ALL=C awk '
    /[^ ]/ { L[++n] = $0 }
    END { d = 0
      for (i = n; i >= 1 && i > n - ENVIRON["IC_N"]; i--) if (tolower(L[i]) ~ ENVIRON["IC_HINT"]) d = 1
      print d }'
}

# __mux_inputbox_state <backend words...>: empty, placeholder, draft, dialog, queued or unsure.
# One box line with the cursor right after the prompt (tmux: col 2 of that
# row, 0-based; screen: col 3, 1-based) is empty or, with text, a suggested
# placeholder; anything else in a box is a draft. No box or no cursor is
# unsure. screen's hardcopy keeps only the low byte of each character (the
# prompt reads o+0xa0, a rule NULs) and a CJK character can split a row, so
# screen never compares rows. dialog (the Send line above the box, or
# a dialog footer with no box, see SMART_COMPACT_DIALOG_FOOTER_LINES): a dialog is open;
# every caller treats it like unsure and types nothing (#96). queued (after
# dialog): a SMART_COMPACT_QUEUED_RE line above the box, or the box's one row
# is the queued hint with the cursor right after the prompt; nothing may be
# typed, no CR either (#101). With BOX_QUEUED_OK=1 (the forced flow's start
# only, #106: its /compact is meant to queue behind the message) a queued
# message does not count: the box under it reads as it is, and the queued
# hint with the cursor right after the prompt reads empty.
__mux_inputbox_state() {
  local __scr __cur __box __n __row __has __x __y='' __mode='' __f __i __at_prompt=0 __dlg=0 __que=0 __qbox=0 __rc=0
  case "${1:-}" in
    tmux)
      [ -n "${2:-}" ] && [ -n "${3:-}" ] || { printf unsure; return 0; }
      __scr="$(tmux -S "$2" capture-pane -p -t "$3" 2>/dev/null)" || { printf unsure; return 0; }
      # In copy mode the pane eats typed keys, so anything but pane_in_mode 0
      # is unsure. screen's copy mode is not detected: keys sent there are
      # lost, the flow's TTL expires and it falls back to standby + suppress.
      __cur="$(tmux -S "$2" display-message -p -t "$3" '#{cursor_x} #{cursor_y} #{pane_in_mode}' 2>/dev/null)" || { printf unsure; return 0; }
      read -r __x __y __mode _ <<< "$__cur"
      case "$__y" in ''|*[!0-9]*) printf unsure; return 0 ;; esac
      [ "$__mode" = 0 ] || { printf unsure; return 0; }
      __box="$(printf '%s\n' "$__scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80')"
      [ -n "$__box" ] || __dlg="$(printf '%s\n' "$__scr" | __mux_dialog_scan)"
      ;;
    screen)
      [ -n "${2:-}" ] && [ -n "${3:-}" ] || { printf unsure; return 0; }
      __f="${IC_TMP_BASE:-/tmp/claude-$(id -u)}"
      mkdir -p "$__f" 2>/dev/null && __f="$(mktemp "$__f/ic-hardcopy.XXXXXX" 2>/dev/null)" || { printf unsure; return 0; }
      if ! screen -S "$2" -p "$3" -X hardcopy "$__f" >/dev/null 2>&1; then
        rm -f "$__f"; printf unsure; return 0
      fi
      for __i in 1 2 3 4 5 6 7 8 9 10; do
        [ -s "$__f" ] && break
        sleep 0.1
      done
      __box="$(tr '\000' '\001' < "$__f" 2>/dev/null | __mux_box_scan $'o\xa0' $'\001')"
      [ -n "$__box" ] || __dlg="$(__mux_dialog_scan < "$__f" 2>/dev/null)"
      rm -f "$__f"
      # The cursor is read after the hardcopy (up to ~1 s later): a keystroke
      # in between moves it off column 3, which reads as draft (abandon).
      # screen 4.09 shows the answer as a message and stops updating the
      # window (its output and the keys typed into it) for msgwait, 5 s by
      # default (#102: a Ctrl+S right after this landed seconds late), so
      # msgwait is 0 around the query, then screen's default 5 again, which
      # resets a msgwait the user set (screen cannot tell its value), like
      # __mux_put does.
      screen -S "$2" -p "$3" -X msgwait 0 >/dev/null 2>&1
      __cur="$(screen -S "$2" -p "$3" -Q info 2>/dev/null)"; __rc=$?
      screen -S "$2" -p "$3" -X msgwait 5 >/dev/null 2>&1
      [ "$__rc" = 0 ] || { printf unsure; return 0; }
      __x="$(printf '%s' "$__cur" | sed -n '1s/^(\([0-9]*\),[0-9]*).*/\1/p')"
      ;;
    *) printf unsure; return 0 ;;
  esac
  case "$__x" in ''|*[!0-9]*) printf unsure; return 0 ;; esac
  [ "$__dlg" = 1 ] && { printf dialog; return 0; }
  [ -n "$__box" ] || { printf unsure; return 0; }
  read -r __n __row __has __dlg __que __qbox <<< "$__box"
  [ "$__dlg" = 1 ] && { printf dialog; return 0; }
  [ "$__que" = 1 ] && [ "${BOX_QUEUED_OK:-0}" != 1 ] && { printf queued; return 0; }
  if [ "$1" = tmux ]; then
    [ "$__x" = 2 ] && [ "$__y" = "$__row" ] && __at_prompt=1
  else
    [ "$__x" = 3 ] && __at_prompt=1
  fi
  if [ "$__qbox" = 1 ] && [ "$__at_prompt" = 1 ]; then
    if [ "${BOX_QUEUED_OK:-0}" = 1 ]; then printf empty; else printf queued; fi
    return 0
  fi
  if [ "$__n" = 1 ] && [ "$__at_prompt" = 1 ]; then
    if [ "$__has" = 1 ]; then printf placeholder; else printf empty; fi
  else
    printf draft
  fi
}

# __mux_send <backend words...> <text>: types <text> and then CR as two calls
# (one tmux call turned the CR into a newline). screen's stuff treats '\' as
# an escape, so each one is doubled. Returns the backend's rc.
__mux_send() {
  case "${1:-}" in
    tmux)
      tmux -S "$2" send-keys -l -t "$3" "$4" >/dev/null 2>&1 || return
      tmux -S "$2" send-keys -l -t "$3" $'\r' >/dev/null 2>&1
      ;;
    screen)
      # Only \ is escaped: the copy texts hold no other character stuff
      # interprets ($, ^).
      screen -S "$2" -p "$3" -X stuff "${4//\\/\\\\}" >/dev/null 2>&1 || return
      screen -S "$2" -p "$3" -X stuff $'\r' >/dev/null 2>&1
      ;;
    *) return 1 ;;
  esac
}

# __mux_cr <backend words...>: sends only a CR, which submits what is already
# in the input box. Returns the backend's rc.
__mux_cr() {
  case "${1:-}" in
    tmux) tmux -S "$2" send-keys -l -t "$3" $'\r' >/dev/null 2>&1 ;;
    screen) screen -S "$2" -p "$3" -X stuff $'\r' >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# __mux_type <backend words...> <text>: types <text> into the input box without a CR, so it stays
# there as a draft. One line only: a newline would submit, so a text with one (or an empty
# text) fails (multi-line paste: #99). On screen the text goes through a temp
# file read into register s and pasted (`stuff` would expand $VAR and turn ^M into a CR); the user's
# paste buffer `.` is not touched. Returns the backend's rc.
__mux_type() {
  local __f __d __rc
  case "$4" in *$'\n'*|'') return 1 ;; esac
  case "${1:-}" in
    tmux) tmux -S "$2" send-keys -l -t "$3" "$4" >/dev/null 2>&1 ;;
    screen)
      __d="${IC_TMP_BASE:-/tmp/claude-$(id -u)}"
      mkdir -p "$__d" 2>/dev/null && __f="$(mktemp "$__d/ic-type.XXXXXX" 2>/dev/null)" || return 1
      printf '%s' "$4" > "$__f" || { rm -f "$__f"; return 1; }
      screen -S "$2" -p "$3" -X readreg s "$__f" >/dev/null 2>&1 \
        && screen -S "$2" -p "$3" -X paste s >/dev/null 2>&1; __rc=$?
      rm -f "$__f"
      return "$__rc" ;;
    *) return 1 ;;
  esac
}

# __mux_key <backend words...> <key...>: sends named keys (C-s, C-u) to the
# pane, all in one call. On screen (#99) only C-s, C-u and C-e, each `stuff`ed
# as its control character (any other key fails before anything is sent).
__mux_key() {
  local __s="$2" __p="$3" __k __t=''
  case "${1:-}" in
    tmux) shift 3; tmux -S "$__s" send-keys -t "$__p" "$@" >/dev/null 2>&1 ;;
    screen)
      shift 3
      for __k in "$@"; do
        case "$__k" in C-s) __t+=$'\x13' ;; C-u) __t+=$'\x15' ;; C-e) __t+=$'\x05' ;; *) return 1 ;; esac
      done
      [ -n "$__t" ] || return 1
      screen -S "$__s" -p "$__p" -X stuff "$__t" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# __mux_box_head_screen <sty> <window>: __mux_box_scan's `rows` header
# ("<hint> <more> <pasted>") of a screen hardcopy, the ASCII parts of which
# (the stash hint, the overflow marker, a placeholder) hold up under its one
# byte per character; the rows themselves do not and are left out (#99). Fails
# when there is no box.
__mux_box_head_screen() {
  local __f __h __i
  __f="${IC_TMP_BASE:-/tmp/claude-$(id -u)}"
  mkdir -p "$__f" 2>/dev/null && __f="$(mktemp "$__f/ic-hardcopy.XXXXXX" 2>/dev/null)" || return 1
  if ! screen -S "$1" -p "$2" -X hardcopy "$__f" >/dev/null 2>&1; then rm -f "$__f"; return 1; fi
  for __i in 1 2 3 4 5 6 7 8 9 10; do
    [ -s "$__f" ] && break
    sleep 0.1
  done
  __h="$(tr '\000' '\001' < "$__f" 2>/dev/null | __mux_box_scan $'o\xa0' $'\001' rows | head -n1)"
  rm -f "$__f"
  [ -n "$__h" ] || return 1
  printf '%s\n' "$__h"
}

# __mux_paste <backend words...> <text>: puts <text> into the input box as one
# bracketed paste, so its newlines do not submit (#99, spike E4/E5). tmux: a
# named buffer of this process (`load-buffer -b`, then `paste-buffer -p -d -b`,
# which deletes it; deleted by hand when the paste did not happen), so the
# user's own buffers are not touched. screen: the file carries the ESC[200~ …
# ESC[201~ markers itself (screen's paste adds none), `msgwait 0` goes first
# (else the paste waits ~5 s behind the "Slurped" message) and the file is
# read into register s, not the paste buffer `.` the user may hold. The text
# goes through a 0600 temp file that is removed afterwards. Returns the
# backend's rc. Measured on GNU screen 4.09.01 (#99 review, a raw-mode program
# with bracketed paste on in an attached window): `readreg s` + `paste s`
# delivers the same bytes as `readbuf` + `paste .` (markers intact, `$`/`^`
# literal, each LF turned into a CR by screen in both), readreg has read the
# file when its -X returns (removing it right after is safe), and no 5 s delay
# showed up with or without `msgwait 0`. msgwait cannot be queried, so it is
# set back to screen's default 5 afterwards on every path.
__mux_paste() {
  local __d __f __b __rc
  [ -n "$4" ] || return 1
  __d="${IC_TMP_BASE:-/tmp/claude-$(id -u)}"
  mkdir -p "$__d" 2>/dev/null && __f="$(mktemp "$__d/ic-paste.XXXXXX" 2>/dev/null)" || return 1
  case "${1:-}" in
    tmux)
      printf '%s' "$4" > "$__f" || { rm -f "$__f"; return 1; }
      __b="smart-compact-paste-$$.$RANDOM"
      tmux -S "$2" load-buffer -b "$__b" "$__f" >/dev/null 2>&1 \
        && tmux -S "$2" paste-buffer -p -d -b "$__b" -t "$3" >/dev/null 2>&1; __rc=$?
      [ "$__rc" = 0 ] || tmux -S "$2" delete-buffer -b "$__b" >/dev/null 2>&1 ;;
    screen)
      printf '\033[200~%s\033[201~' "$4" > "$__f" || { rm -f "$__f"; return 1; }
      screen -S "$2" -p "$3" -X msgwait 0 >/dev/null 2>&1
      screen -S "$2" -p "$3" -X readreg s "$__f" >/dev/null 2>&1 \
        && screen -S "$2" -p "$3" -X paste s >/dev/null 2>&1; __rc=$?
      screen -S "$2" -p "$3" -X msgwait 5 >/dev/null 2>&1 ;;
    *) __rc=1 ;;
  esac
  rm -f "$__f"
  return "$__rc"
}

# __mux_put <backend words...> <text>: puts <text> back into the input box
# without a CR. One line is typed (__mux_type), more lines are pasted
# (__mux_paste). On tmux, a paste big enough to show as a placeholder
# (__pasted_expect) is pasted a second time once one more placeholder with its
# line count is in the box (up to 1 s), which expands it in place; one that
# never shows up is not pasted again. 1 on an empty text or a failed send.
__mux_put() {
  local __m __c0 __c __i
  case "$4" in '') return 1 ;; *$'\n'*) ;; *) __mux_type "$@"; return ;; esac
  if [ "$1" != tmux ] || ! __m="$(__pasted_expect "$4")"; then
    __mux_paste "$@"; return
  fi
  __c0="$(__mux_box_read "$2" "$3" | tail -n +2 | __pasted_find | grep -c " $__m\$")"
  __mux_paste "$@" || return
  for __i in 1 2 3 4 5 6 7 8 9 10; do
    __c="$(__mux_box_read "$2" "$3" | tail -n +2 | __pasted_find | grep -c " $__m\$")"
    [ "$__c" -gt "$__c0" ] && { __mux_paste "$@"; return; }
    sleep 0.1
  done
  return 0
}

# __typeback_save <text> [<token>] [<dir>]: leaves <text> in <dir>/smart-compact-typeback (<dir>
# defaults to the running hook's SDIR) for the user, readable by them only (0600: it is what they
# typed). With <token>, only while that is still the newest type-back
# (smart-compact-typeback.token), so a typer that a later command replaced does not overwrite what
# that one left. The planned flow's blocked command (#95); a draft cleared before /compact has its
# own files (__draft_save), so neither replaces the other.
__typeback_save() {
  local d="${3:-${SDIR:-}}"
  [ -n "$d" ] || return 0
  (
    umask 077
    if [ -n "${2:-}" ]; then
      [ "$(cat "$d/smart-compact-typeback.token" 2>/dev/null)" = "$2" ] || exit 0
    fi
    mkdir -p "$d" 2>/dev/null || exit 0
    f="$(mktemp "$d/smart-compact-typeback.XXXXXX" 2>/dev/null)" || exit 0
    printf '%s' "$1" > "$f" && mv -f "$f" "$d/smart-compact-typeback" || rm -f "$f"
  ) 2>/dev/null
}

# ---- clearing a draft out of the input box before /compact (#96, #100) ----
# Shared by the forced flow (its own box, smart-compact-forced.sh) and
# __round_nudge (another session's box). Claude Code's Ctrl+S is a one-slot
# stash: it moves the box's text there and puts it back after the next submit
# (an idle /compact: after the compact and PostCompact are over), and pressed
# on an empty box it pops the stash instead, so a caller sends it at most once
# per compact, after it has won its lock. These work on the caller's
# HW_PLAN, HW_DRAFT_ROWS, HW_DRAFT_READABLE, HW_DRAFT_TEXT and HW_DRAFT_N (a
# caller that is not the forced flow makes them local). On screen the
# hardcopy keeps one byte per character (#99), so only the box state and the
# ASCII stash hint are read there: never the rows.

# __box_plan <backend words...>: one look at the box, the decision in HW_PLAN:
# none (empty or a placeholder), stash (a draft and no stash hint: Ctrl+S) or
# retype (a draft and the hint: Ctrl+S would overwrite the user's own stash,
# so the text is backed up, cleared with Ctrl+U and put back after
# /compact, pasted when it has more than one line, see __box_unwrap and
# __mux_put). The box's rows go in HW_DRAFT_ROWS (HW_DRAFT_N of them),
# HW_DRAFT_READABLE says whether they are the whole text (no overflow marker,
# no pasted text placeholder), HW_DRAFT_TEXT holds the text to type back.
# On screen (#99, closing review of #92) a draft with no stash hint is a
# stash with no rows (HW_DRAFT_READABLE=0: nothing is compared later, Claude
# Code puts the draft back by itself) and one under the hint is 2, as it can
# be neither stashed nor read back.
# 0: decided. 2: not now (a dialog is open, or a hinted draft cannot be read
# whole: overflow, pasted text, screen), the caller waits or looks
# again later. 1: no (unsure box, no rows, no box head on screen).
__box_plan() {
  local head rows hint more pasted w again
  HW_PLAN=none HW_DRAFT_ROWS='' HW_DRAFT_READABLE=0 HW_DRAFT_TEXT='' HW_DRAFT_N=0
  for ((again = 0; again < 3; again++)); do
    case "$(__mux_inputbox_state "$@")" in
      empty|placeholder) HW_PLAN=none; return 0 ;;
      draft) ;;
      # An open dialog would take Ctrl+S (stash, then the focus) and drop typed text.
      dialog) return 2 ;;
      *) return 1 ;;
    esac
    if [ "$1" = screen ]; then
      head="$(__mux_box_head_screen "$2" "$3")" || return 1
      read -r hint more pasted <<< "$head"
      [ "$hint" = 1 ] && return 2
      HW_PLAN=stash
      return 0
    fi
    [ "$1" = tmux ] || return 1
    rows="$(__mux_box_read "$2" "$3")" || return 1
    head="${rows%%$'\n'*}"
    case "$rows" in *$'\n'*) rows="${rows#*$'\n'}" ;; *) rows='' ;; esac
    read -r hint more pasted <<< "$head"
    # The box changed between the two captures (it reads empty now): look again, a few times.
    [ -n "${rows//[$'\n ']/}" ] || continue
    HW_DRAFT_ROWS="$rows" HW_DRAFT_N="$(printf '%s\n' "$rows" | wc -l)"
    if [ "$hint" != 1 ]; then
      HW_PLAN=stash HW_DRAFT_READABLE=1
      [ "$more" = 0 ] && [ "$pasted" = 0 ] || HW_DRAFT_READABLE=0
      return 0
    fi
    if [ "$more" = 0 ] && [ "$pasted" = 0 ] && w="$(__mux_pane_width "$2" "$3")" \
      && HW_DRAFT_TEXT="$(printf '%s' "$rows" | __box_unwrap $((w - 4)))"; then
      HW_PLAN=retype HW_DRAFT_READABLE=1
      return 0
    fi
    return 2
  done
  return 1
}

# __box_draft_write <file> [<round id> <epoch>]: <file> from HW_PLAN and the
# HW_DRAFT_*: `mode=`, `readable=`, then the rows (none: no file). With a
# round id (a nudge's draft, written into another session's directory) a
# `round=<id> at=<epoch>` line comes before the rows, so that session's
# PostCompact can tell this round's draft from a stale one
# (__hw_foreign_draft). HW_PLAN retype-pending (a retype whose /compact went
# in without its CR, so the cleared draft is not back in the box yet) adds a
# `text=<HW_DRAFT_TEXT>` line after that, the text to type back, with `\` as
# `\\` and a newline as `\n` (#99: a retyped draft can have more lines). A stamped
# file whose draft has a saved copy (BOX_SAVED_PATH, __box_save) adds a
# `saved=<path>` line too. Written whole or not at all, 0600.
__box_draft_write() {
  local tmp stamp='' textl='' savedl=''
  rm -f "$1" 2>/dev/null
  [ "$HW_PLAN" != none ] || return 0
  [ -z "${2:-}" ] || stamp="round=$2 at=${3:-0}"$'\n'
  if [ "$HW_PLAN" = retype-pending ]; then
    textl="${HW_DRAFT_TEXT//\\/\\\\}"; textl="text=${textl//$'\n'/\\n}"$'\n'
  fi
  [ -z "${2:-}" ] || [ -z "${BOX_SAVED_PATH:-}" ] || savedl="saved=$BOX_SAVED_PATH"$'\n'
  tmp="$(mktemp "$1.XXXXXX" 2>/dev/null)" \
    && { printf 'mode=%s\nreadable=%s\n%s%s%s%s\n' "$HW_PLAN" "$HW_DRAFT_READABLE" "$stamp" "$textl" "$savedl" "$HW_DRAFT_ROWS" > "$tmp" \
      && mv -f "$tmp" "$1" || rm -f "$tmp"; } 2>/dev/null
}

# __box_draft_read <file>: reads a file __box_draft_write wrote into DF_mode,
# DF_readable, DF_rid and DF_at (empty without a stamp line), DF_text and
# DF_saved (empty without their lines, which only a stamped file has) and
# DF_rows. Fails when the file cannot be read.
__box_draft_read() {
  local l n=0 got=0
  DF_mode='' DF_readable=0 DF_rid='' DF_at='' DF_text='' DF_saved='' DF_rows=''
  [ -r "$1" ] || return 1
  while IFS= read -r l || [ -n "$l" ]; do
    n=$((n + 1))
    case "$n" in
      1) DF_mode="${l#mode=}"; continue ;;
      2) DF_readable="${l#readable=}"; continue ;;
    esac
    if [ "$n" = 3 ] && [[ "$l" =~ ^round=([^[:space:]]+)\ at=([0-9]+)$ ]]; then
      DF_rid="${BASH_REMATCH[1]}" DF_at="${BASH_REMATCH[2]}"; continue
    fi
    if [ "$n" -le 4 ] && [ "$got" = 0 ] && [ -n "$DF_rid" ] && [ "$DF_mode" = retype-pending ] && [ -z "$DF_text" ] && [[ "$l" == text=* ]]; then
      DF_text="${l#text=}"
      # (decoded: \\ is a backslash, \n a newline)
      DF_text="${DF_text//\\\\/$'\x01'}"; DF_text="${DF_text//\\n/$'\n'}"; DF_text="${DF_text//$'\x01'/\\}"
      continue
    fi
    if [ "$n" -le 5 ] && [ "$got" = 0 ] && [ -n "$DF_rid" ] && [ -z "$DF_saved" ] && [[ "$l" == saved=* ]] \
        && { [ "$DF_mode" = retype ] || [ "$DF_mode" = retype-pending ]; }; then
      DF_saved="${l#saved=}"; continue
    fi
    if [ "$got" = 1 ]; then DF_rows+=$'\n'"$l"; else DF_rows="$l" got=1; fi
  done < "$1"
  # (as $(sed ...) read them: trailing empty rows dropped)
  while [[ "$DF_rows" == *$'\n' ]]; do DF_rows="${DF_rows%$'\n'}"; done
  return 0
}

# __hw_box_cleared <backend words...>: waits up to 1 s for the box to read
# empty (or a placeholder: nothing typed).
__hw_box_cleared() {
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    case "$(__mux_inputbox_state "$@")" in empty|placeholder) return 0 ;; esac
    sleep 0.1
  done
  return 1
}

# __hw_box_rows <backend words...>: the box's rows now (no header), or fails.
__hw_box_rows() {
  local r
  r="$(__mux_box_read "$2" "$3")" || return 1
  case "$r" in *$'\n'*) printf '%s' "${r#*$'\n'}" ;; esac
}

# __hw_send_keys <backend words...> <key...>: the keys in send-keys calls of
# at most 40 (2.1.346 ignores a whole send-keys of 64 keys or more).
__hw_send_keys() {
  local -a bw=("$1" "$2" "$3") k
  shift 3
  while [ "$#" -gt 0 ]; do
    k=("${@:1:40}")
    __mux_key "${bw[@]}" "${k[@]}" || return 1
    shift "${#k[@]}"
  done
}

# __hw_rows_below <backend words...>: how many box rows are below the cursor's
# row (0 when it cannot be told).
__hw_rows_below() {
  local scr cur y n row
  scr="$(tmux -S "$2" capture-pane -p -t "$3" 2>/dev/null)" || { echo 0; return; }
  read -r _ cur _ <<< "$(tmux -S "$2" display-message -p -t "$3" '#{cursor_x} #{cursor_y} #{pane_in_mode}' 2>/dev/null)"
  read -r n row _ <<< "$(printf '%s\n' "$scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80')"
  case "$cur$n$row" in ''|*[!0-9]*) echo 0; return ;; esac
  y=$((row + n - 1 - cur))
  [ "$y" -ge 0 ] && [ "$y" -lt "$n" ] || y=0
  echo "$y"
}

# __hw_clear <backend words...>: empties a box holding HW_DRAFT_ROWS. Ctrl+U
# deletes only what is before the cursor in its line, so the cursor goes to
# the last row first (one Down per row below it, never more: Down on the last
# row recalls history) and to the end of it (Ctrl+E), then 2N-1 Ctrl+U for N
# rows. That clears the rows from the last one up, so a round that stops short
# leaves the first rows of the draft. Whether Down and Ctrl+E move by visual row
# is not measured, so the box is read again after each round, and another round
# goes out only when what is left is exactly the first rows of the draft (empty
# rows at the end aside) and there is less of it than before. Anything else
# (text the user typed meanwhile, a tail left mid-row) stops here: nothing the
# draft did not have is ever cleared. 1 when it does not get empty.
__hw_clear() {
  local i k n below now left prevlen=-1 draft
  local -a keys
  draft=$'\n'"$HW_DRAFT_ROWS"$'\n'
  for ((i = 0; i < 4; i++)); do
    now="$(__hw_box_rows "$@")" || return 1
    [ -n "${now//[$'\n ']/}" ] || return 0
    if [ "$i" -gt 0 ]; then
      left="$now"
      while [[ "$left" == *$'\n' ]] || [[ "$left" =~ $'\n'' *'$ ]]; do left="${left%$'\n'*}"; done
      [ "${draft:0:${#left}+2}" = $'\n'"$left"$'\n' ] || return 1
      [ "${#left}" -lt "$prevlen" ] || return 1
      prevlen=${#left}
    else
      prevlen=${#now}
    fi
    n="$(printf '%s\n' "$now" | wc -l)"
    below="$(__hw_rows_below "$@")"
    keys=()
    for ((k = 0; k < below; k++)); do keys+=(Down); done
    keys+=(C-e)
    for ((k = 1; k < 2 * n; k++)); do keys+=(C-u); done
    __hw_send_keys "$@" "${keys[@]}" || return 1
    __hw_box_cleared "$@" && return 0
  done
  return 1
}

# __box_submit <text> <backend words...>: types <text> into a box the caller
# has just emptied and then a CR, as two calls (the CR can fail on its own,
# like __mux_send's). 0: both went through. 2: <text> did not go in: the box
# still reads empty (nothing of it is there). 3: <text> may be in the box but
# the CR did not go through: the box is read again and, when it holds exactly
# <text> (__mux_box_text, every space removed on both sides), the CR is tried
# once more; still no CR (or a box that holds anything else) is 3 and nothing
# else is sent, so the caller must not press Ctrl+S (it would stash <text>
# over the draft) or type anything after it.
__box_submit() {
  local t="$1" want got
  shift
  # (a caller's last look at the box right before <text> goes in, BOX_BEFORE_SUBMIT <backend words...>:
  # the forced flow's start, which records a message queued meanwhile, #106)
  # (a non-zero answer stops it there, as a key that could not be sent: 2, nothing of <text> typed)
  [ -z "${BOX_BEFORE_SUBMIT:-}" ] || "$BOX_BEFORE_SUBMIT" "$@" || return 2
  if ! __mux_type "$@" "$t"; then
    # (read for up to 1 s, not once: a box still redrawing must not pass for one without <text>)
    __hw_box_cleared "$@" && return 2
    return 3
  fi
  __mux_cr "$@" && return 0
  want="$(printf '%s' "$t" | LC_ALL=C tr -d ' \t\r\n')"
  got="$(__mux_box_text "$2" "$3")" && [ "$got" = "$want" ] && __mux_cr "$@" && return 0
  return 3
}

# __box_stash_send <text> <backend words...>: one Ctrl+S, then <text> (and a
# CR, __box_submit) once the box reads empty within 1 s. 1: the box did not
# get empty (a dialog that came up, the user typing): nothing is typed. 2: a
# key could not be sent and nothing of <text> is in the box: Ctrl+S (nothing
# happened), or <text>, and then a second Ctrl+S on the empty box pops the
# stash back. 3: <text> went in but its CR did not: the draft stays in the
# stash, no second Ctrl+S (it would put <text> in the stash in its place), so
# the caller keeps its copy of the rows.
__box_stash_send() {
  local t="$1" rc
  shift
  __mux_key "$@" C-s || return 2
  __hw_box_cleared "$@" || return 1
  __box_submit "$t" "$@"; rc=$?
  [ "$rc" = 2 ] && __mux_key "$@" C-s
  return "$rc"
}

# __box_retype_send <text> <backend words...>: for a box the caller has just
# read as HW_DRAFT_ROWS: clears it (__hw_clear), types <text> (and a CR,
# __box_submit) and types HW_DRAFT_TEXT back at once, not after PreCompact,
# once a stash Claude Code put back meanwhile is stashed again
# (__box_settle_stash; when that fails the draft is only kept, rc 0).
# 1: the box did not get empty, and what was cleared of the draft is typed
# back (unless the box still shows it as it was). 2: <text> did not go in,
# and the draft is typed back. 3: <text> went in but its CR did not: nothing
# is typed after it (the draft would join it). Whenever the cleared draft
# is not typed back (rc 3, or a type-back that fails), its text is kept in a
# copy of its own (__box_save, path in BOX_SAVED_PATH) in BOX_SAVE_DIR, the
# directory of the session whose box this is (the running hook's SDIR when
# unset), so it is never lost.
__box_retype_send() {
  local t="$1" now rc
  shift
  if ! __hw_clear "$@"; then
    now="$(__hw_box_rows "$@")" && [ "$now" = "$HW_DRAFT_ROWS" ] && return 1
    __box_type_back "$@"
    return 1
  fi
  __box_submit "$t" "$@"; rc=$?
  if [ "$rc" = 0 ] && ! __box_settle_stash "$@"; then
    __box_save
    return 0
  fi
  case "$rc" in
    0|2) __box_type_back "$@" ;;
    *) __box_save ;;
  esac
  return "$rc"
}

# __box_settle_stash <backend words...>: right after the CR of a /compact that
# a running turn queues, Claude Code 2.1.346 puts the user's own stash back
# into the empty box (#102: about 16 ms later), so a draft typed back would be
# joined to it and the stash emptied. For up to 0.5 s the box is read: empty
# (or only the queued-message line) waits on; text with the stash hint still
# shown is the user typing, and text with the hint gone counts as the stash
# coming back only when nothing hides the hint, that is the notification row
# right above the box is blank or right-aligned (Claude Code's own hints such
# as `ctrl+y to paste deleted text · draft restored`), not a left-aligned
# notification such as `tmux focus-events off · …`, which can hide the hint
# while the user types.
# Only then one Ctrl+S puts it back into the stash. 0 when the box can take
# the draft (it stayed empty, or the stash went back), 1 when it cannot (the
# user's text, or a stash that would not go back): nothing is typed and the
# caller keeps the draft's copy.
__box_settle_stash() {
  local i
  for ((i = 0; i < 5; i++)); do
    sleep 0.1
    __box_stash_look "$2" "$3" || continue
    [ "$BOX_EMPTY" = 1 ] && continue
    [ "$BOX_HINT" = 0 ] && [ "$BOX_NOTE_CLEAR" = 1 ] || return 1
    __mux_key "$@" C-s || return 1
    # (the box then shows the queued /compact's "Press up to edit queued messages", which
    # __mux_inputbox_state reads as queued, so emptiness is read here: no text, the hint back)
    for ((i = 0; i < 10; i++)); do
      sleep 0.1
      __box_stash_look "$2" "$3" && [ "$BOX_HINT" = 1 ] && [ "$BOX_EMPTY" = 1 ] && return 0
    done
    return 1
  done
  return 0
}

# __box_stash_look <socket> <pane>: from one capture, BOX_HINT (1: the stash
# hint is shown), BOX_EMPTY (1: no text in the box, its queued-message line
# counting as none) and BOX_NOTE_CLEAR (1: the notification row right above
# the box's top rule is blank or right-aligned); 1 when no box is found.
__box_stash_look() {
  local scr st b n row
  scr="$(tmux -S "$1" capture-pane -p -t "$2" 2>/dev/null)" || return 1
  st="$(printf '%s\n' "$scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80')"
  [ -n "$st" ] || return 1
  read -r n row _ <<< "$st"
  b="$(printf '%s\n' "$scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80' rows)"
  read -r BOX_HINT _ <<< "${b%%$'\n'*}"
  case "$b" in *$'\n'*) b="${b#*$'\n'}" ;; *) b='' ;; esac
  BOX_EMPTY=0
  { [ -z "$b" ] || [[ "$b" =~ $SMART_COMPACT_QUEUED_BOX_RE ]]; } && BOX_EMPTY=1
  BOX_NOTE_CLEAR=0
  [ "$row" -ge 2 ] 2>/dev/null || return 0
  b="$(printf '%s\n' "$scr" | sed -n "$((row - 1))p")"
  # (blank, or right-aligned like the hints Claude Code draws there, e.g. `ctrl+y to paste deleted text`)
  { [[ "$b" =~ ^[[:space:]]*$ ]] || [[ "$b" == '          '* ]]; } && BOX_NOTE_CLEAR=1
  return 0
}

# __box_type_back <backend words...>: puts HW_DRAFT_TEXT back into the box
# (__mux_put: pasted when it has more than one line), or keeps it (__box_save)
# when that fails.
__box_type_back() {
  __mux_put "$@" "$HW_DRAFT_TEXT" && return 0
  __box_save
  return 1
}

# __draft_save <text> [<dir>]: keeps <text> in a file of its own,
# <dir>/smart-compact-draft-saved.<YYYYmmdd-HHMMSS>.<random> (<dir> defaults to
# the running hook's SDIR), readable by the user only (0600), and prints its
# path. One file per draft, so a later one never replaces an earlier one that
# was not read yet, and #95's smart-compact-typeback is a different file.
__draft_save() {
  local d="${2:-${SDIR:-}}" f
  [ -n "$d" ] || return 1
  f="$(umask 077; mkdir -p "$d" 2>/dev/null && mktemp "$d/smart-compact-draft-saved.$(date +%Y%m%d-%H%M%S).XXXXXX" 2>/dev/null)" || return 1
  printf '%s\n' "$1" > "$f" 2>/dev/null || { rm -f "$f"; return 1; }
  printf '%s' "$f"
}

# __draft_saved_ok <path> <dir>: true when <path> is one of __draft_save's
# copies in <dir>: its directory is exactly <dir> and its name is
# smart-compact-draft-saved.<something> with no `/` and no `..` in it. A
# `saved=` line read from a file is used (deleted, named) only then.
__draft_saved_ok() {
  local b="${1##*/}"
  [ -n "$1" ] && [ -n "$2" ] && [ "${1%/*}" = "$2" ] || return 1
  [[ "$b" == smart-compact-draft-saved.?* ]] && [[ "$b" != *..* ]] && [[ "${1#"$2"/}" != */* ]]
}

# __box_save: HW_DRAFT_TEXT kept with __draft_save in BOX_SAVE_DIR, the copy's
# path in BOX_SAVED_PATH (the caller resets it and names it in its note).
__box_save() {
  BOX_SAVED_PATH="$(__draft_save "$HW_DRAFT_TEXT" "${BOX_SAVE_DIR:-}")"
}

# __box_pending_type_back <dir> <round id> <backend words...>: when <dir>'s
# smart-compact-draft is a retype-pending of round <id> (__box_draft_write),
# the /compact it was waiting for has just been submitted: its text is typed
# back and the file becomes a plain retype, compared after the compact by
# that session's PostCompact, which removes the saved copy (`saved=`) only
# once it finds the draft in the box. A type-back that fails leaves the file
# pending (that PostCompact tries again). 1 when there was nothing to do.
__box_pending_type_back() {
  local d="$1" rid="$2" f
  shift 2
  f="$d/smart-compact-draft"
  __box_draft_read "$f" && [ "$DF_mode" = retype-pending ] && [ "$DF_rid" = "$rid" ] && [ -n "$DF_text" ] || return 1
  __draft_saved_ok "$DF_saved" "$d" || DF_saved=''
  __mux_put "$@" "$DF_text" || return 0
  HW_PLAN=retype HW_DRAFT_READABLE="$DF_readable" HW_DRAFT_ROWS="$DF_rows" HW_DRAFT_TEXT="$DF_text" BOX_SAVED_PATH="$DF_saved"
  __box_draft_write "$f" "$DF_rid" "$DF_at"
  return 0
}

# ---- the input box's text, laid out the way Claude Code wraps it (#96) ----
# Claude Code 2.1.336 (spike, 100-column pane): column 0 of the first box row
# is ❯, column 1 U+00A0, the text starts at column 2; continuation rows start
# with 2 spaces and the 2 rightmost columns stay empty, so the text is the pane
# width minus 4 wide. Each line is wrapped word by word, the words being what
# lies between single spaces (Claude Code 2.1.346, measured by #102: wrap-ansi
# in hard mode). A word that does not fit what is left of the row but fits a
# whole row moves to the next row, and the space before it stays behind
# (trailing, so not seen). A word wider than a row is cut where it stands,
# right after what the row already holds, unless starting it on the next row
# saves a cut; then it starts there. Spaces that would start a wrapped row are
# dropped, while the spaces a line starts with are kept. capture-pane drops
# trailing spaces, so the screen cannot tell a typed newline from a wrap: the
# original is laid out and compared row by row instead of rebuilt from the
# screen. A CJK character is 2 cells and never split: one that does not fit
# goes to the next row (2.1.346: 48 fill a 96-cell row). Byte-based awk
# (LC_ALL=C) with its own UTF-8 decoding, so no UTF-8 locale is needed.
__BOX_AWK_U8='
function u8init(   i) { for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i }
function u8wide(cp) {
  return (cp >= 4352 && cp <= 4447) || (cp >= 11904 && cp <= 12350) \
    || (cp >= 12353 && cp <= 13311) || (cp >= 13312 && cp <= 19903) \
    || (cp >= 19968 && cp <= 40959) || (cp >= 40960 && cp <= 42191) \
    || (cp >= 44032 && cp <= 55203) || (cp >= 63744 && cp <= 64255) \
    || (cp >= 65072 && cp <= 65103) || (cp >= 65280 && cp <= 65376) \
    || (cp >= 65504 && cp <= 65510) || (cp >= 127744 && cp <= 128591) \
    || (cp >= 129280 && cp <= 129535) || (cp >= 131072 && cp <= 262141)
}
# u8split <s>: CH[1..n] the characters of s, WD[1..n] their cells; returns n
function u8split(s,   n, i, j, len, b, k, c, cp) {
  n = 0; i = 1; len = length(s)
  while (i <= len) {
    b = ORD[substr(s, i, 1)]
    if (b >= 240) k = 4; else if (b >= 224) k = 3; else if (b >= 192) k = 2; else k = 1
    c = substr(s, i, k)
    if (k == 1) cp = b; else if (k == 2) cp = b % 32; else if (k == 3) cp = b % 16; else cp = b % 8
    for (j = 2; j <= k; j++) cp = cp * 64 + ORD[substr(c, j, 1)] % 64
    n++; CH[n] = c; WD[n] = u8wide(cp) ? 2 : 1
    i += k
  }
  return n
}
function rtrim(s) { sub(/ +$/, "", s); return s }
# layout <text> <width>: ROWS[1..m] the rows of the text, trailing spaces
# trimmed; returns m. Each newline starts a row, an empty line is an empty row.
# The rules are in the comment above; RN, RC and PUSHED are the row being
# filled, its cells and whether this line has wrapped yet.
function newrow() { ROWS[++M] = rtrim(RN); RN = ""; RC = 0; PUSHED = 1 }
function layout(t, w,   nl, L, k, n, i, j, x, lw, rem) {
  M = 0
  if (t == "") return 0
  nl = split(t, L, "\n")
  for (k = 1; k <= nl; k++) {
    n = u8split(L[k])
    if (n == 0) { ROWS[++M] = ""; continue }
    RN = ""; RC = 0; PUSHED = 0
    for (i = 1; ; i = j + 1) {
      lw = 0
      for (j = i; j <= n && CH[j] != " "; j++) lw += WD[j]
      if (i > 1) {
        if (RC >= w) newrow()
        if (RC > 0 || !PUSHED) { RN = RN " "; RC++ }
      }
      if (lw > w) {
        rem = w - RC
        if (int((lw - 1) / w) < 1 + int((lw - rem - 1) / w)) newrow()
        for (x = i; x < j; x++) {
          if (RC + WD[x] > w) newrow()
          RN = RN CH[x]; RC += WD[x]
          if (RC == w && x < j - 1) newrow()
        }
      } else {
        if (RC + lw > w && RC > 0 && lw > 0) newrow()
        for (x = i; x < j; x++) RN = RN CH[x]
        RC += lw
      }
      if (j > n) break
    }
    ROWS[++M] = rtrim(RN)
  }
  return M
}
'

# __box_render <width> < text: the rows the input box shows for the text, one
# per line (see above).
__box_render() {
  IC_TXT="$(cat; printf x)" IC_W="$1" LC_ALL=C awk "$__BOX_AWK_U8"'
    BEGIN { u8init(); t = ENVIRON["IC_TXT"]; t = substr(t, 1, length(t) - 1)
      w = ENVIRON["IC_W"] + 0; if (w < 2) w = 2
      m = layout(t, w); for (k = 1; k <= m; k++) print ROWS[k] }'
}

# __box_unwrap <width> < rows: the text the box rows show, or rc 1 when it
# cannot be told. A row break is a hard cut when the row has no space and is
# full (or one cell short with a wide character next), else a wrap at a dropped
# space, which needs the next word not to have fitted on the row; a break that
# is neither is a typed newline, kept as one (#99). All three are judged at
# this width only: rows another (narrower) width laid out read their wraps as
# newlines, which is taken (#107) rather than waiting, so a first row that is
# the widest (`fix the bug` / `thanks`) is read too. A `[Pasted text …]`
# placeholder is not the text. The answer laid out again must give the same
# rows. A full row that
# holds a space, where joining it to the next row with no space (one word
# wider than a row, cut where it stands) lays out to the same rows, cannot be
# told apart: it is read as a cut when the characters on both sides of the
# break are wide (a CJK run), else as a space (#102, spec: never refused). Three cases read
# wrong and lay out to the same rows: a space typed right at a full row's edge
# (read as a hard cut), extra spaces at a break (read as one) and a newline
# typed where a wrap could also be (read as a wrap, so a space).
__box_unwrap() {
  IC_TXT="$(cat; printf x)" IC_W="$1" IC_PASTED="$SMART_COMPACT_PASTED_RE" LC_ALL=C awk "$__BOX_AWK_U8"'
    function cells(s,   n, i, c) { n = u8split(s); c = 0; for (i = 1; i <= n; i++) c += WD[i]; return c }
    function firstwide(s) { return u8split(s) > 0 && WD[1] == 2 }
    function lastwide(s,   n) { n = u8split(s); return n > 0 && WD[n] == 2 }
    function firstword(s) { sub(/ .*/, "", s); return s }
    # joined(<k>): the rows joined by S[], with break <k> (0: none) joined with no space
    function joined(cut,   i, o) { o = R[1]; for (i = 1; i < n; i++) o = o (i == cut ? "" : S[i]) R[i + 1]; return o }
    function same(o,   i) { if (layout(o, w) != n) return 0; for (i = 1; i <= n; i++) if (ROWS[i] != R[i]) return 0; return 1 }
    BEGIN { u8init(); t = ENVIRON["IC_TXT"]; t = substr(t, 1, length(t) - 1)
      w = ENVIRON["IC_W"] + 0; if (w < 2) w = 2
      n = split(t, R, "\n")
      if (n == 0) exit 1
      pj = R[1]; for (k = 2; k <= n; k++) pj = pj " " R[k]
      if (pj ~ ENVIRON["IC_PASTED"]) exit 1
      for (k = 1; k < n; k++) {
        c = cells(R[k]); full = c == w || (c == w - 1 && firstwide(R[k + 1]))
        if (index(R[k], " ") == 0 && full) S[k] = ""
        else if (c + 1 + cells(firstword(R[k + 1])) > w) { S[k] = " "; if (full) FW[k] = 1 }
        else S[k] = "\n"
      }
      # (#102) a full row with a space read as a wrap: when the row below can also be the rest of one
      # word wider than a row, cut right there, both texts give these rows. Not refused (spec, the
      # user'"'"'s 2026-12-13 decision): a wide character on both sides of the break makes it a cut
      # (no space, as in a CJK run), anything else stays a space
      for (k = 1; k < n; k++) if (FW[k] && lastwide(R[k]) && firstwide(R[k + 1])) {
        S[k] = ""; if (!same(joined(0))) S[k] = " "
      }
      out = joined(0)
      if (!same(out)) exit 1
      printf "%s", out
    }'
}

# ---- `[Pasted text …]` placeholders (#99) ----
# Claude Code 2.1.346 (spike E4, E11): a bracketed paste with 3 or more newlines
# (4 lines, or 3 lines and a final newline) shows in the box as
# `[Pasted text #N +M lines]`, M its newlines, and a single line over 800
# characters as `[Pasted text #N]`; anything less goes in as text. Pasting the
# same text again while the placeholder is in the box expands it in place (one
# copy). A blocked prompt that held such a paste comes back to the box as its
# placeholder, while the hook got the text inside `<pasted_content id="…">`
# wrappers (spike E1b, see __pasted_split for the exact shape).

# __pasted_find < rows: one line "N M" per placeholder in the box's rows, in
# order (M is - for `[Pasted text #N]`). The rows are joined by a space, so a
# placeholder wrapped at one of its spaces is found too.
__pasted_find() {
  LC_ALL=C awk '{ t = (NR == 1 ? $0 : t " " $0) }
    END { while (match(t, /\[Pasted text #[0-9]+( \+[0-9]+ lines)?\]/)) {
        s = substr(t, RSTART + 14, RLENGTH - 15); t = substr(t, RSTART + RLENGTH)
        n = s; sub(/ .*/, "", n); m = "-"
        if (index(s, "+")) { m = s; sub(/^[0-9]+ \+/, "", m); sub(/ lines$/, "", m) }
        print n, m } }'
}

# __pasted_expect <text>: prints the M a bracketed paste of <text> shows as
# (__pasted_find's second field: its newlines, or - for one long line); rc 1
# when it goes in as text. Characters, not bytes, are counted.
__pasted_expect() {
  IC_TXT="$1" LC_ALL=C awk "$__BOX_AWK_U8"'
    BEGIN { u8init(); t = ENVIRON["IC_TXT"]; nl = gsub(/\n/, "&", t)
      if (nl >= 3) { print nl; exit 0 }
      if (nl == 0 && u8split(t) > 800) { print "-"; exit 0 }
      exit 1 }'
}

# __pasted_split <prompt>: PASTED_TEXT, the prompt as the box shows it with
# every placeholder expanded (each wrapper replaced by its text), and
# PASTED_PARTS, the pasted texts in order. A wrapper without its closing tag is
# left as it is. Claude Code 2.1.346 (#102) writes each placeholder as
# `\n\n<open>\n<text>\n<close>\n` and one more `\n` when text follows that
# does not start with a newline, so a newline typed right after a paste reads
# the same as none: it is taken as none, and such a box then differs. A paste
# that ended in a newline loses it (`<text>\n<close>`): its placeholder's line
# count no longer matches, so it is not pasted again (__hw_expand).
__pasted_split() {
  local p="$1" pre rest id close body
  PASTED_TEXT='' PASTED_PARTS=()
  while [[ "$p" == *'<pasted_content id="'* ]]; do
    pre="${p%%<pasted_content id=\"*}"
    rest="${p#*<pasted_content id=\"}"
    id="${rest%%\"*}"
    rest="${rest#*\"}"
    [ "${rest:0:1}" = '>' ] || break
    rest="${rest:1}"
    close="</pasted_content id=\"$id\">"
    [[ "$rest" == *"$close"* ]] || break
    body="${rest%%"$close"*}"
    rest="${rest#*"$close"}"
    pre="${pre%$'\n\n'}" body="${body#$'\n'}" body="${body%$'\n'}" rest="${rest#$'\n'}"
    # (the one more newline Claude Code puts before text that follows, unless that is the next wrapper)
    [[ "$rest" == $'\n\n<pasted_content id="'* ]] || rest="${rest#$'\n'}"
    PASTED_TEXT+="$pre$body"
    PASTED_PARTS+=("$body")
    p="$rest"
  done
  PASTED_TEXT+="$p"
}
