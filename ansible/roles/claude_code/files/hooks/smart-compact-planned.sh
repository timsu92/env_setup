#!/usr/bin/env bash
# The planned switch flow of smart compact (story 1 in docs/smart-compact.md), run by
# smart-compact.sh. A phase of the forced flow reads as standby here (__planned_owns): this flow
# neither arms, takes over, expires nor moves it, and writes it back as it found it.
# It never blocks Claude Code, so it never exits 2: 1 when a signal cancels PostCompact's wait or the
# library is missing, else 0.
set -u

# The entry's pid (smart-compact.sh, the registered hook), empty when this runs on its own.
__ENTRY_PID="${SMART_COMPACT_ENTRY_PID-}"
unset SMART_COMPACT_ENTRY_PID

# Relative to this script (~/.claude/hooks/), so a moved ~/.claude keeps working.
LIB="$(dirname "${BASH_SOURCE[0]}")/../smart-compact-common.sh"
# Sourced (the tests do), a missing library fails the `.` instead of ending the shell that sourced it.
# shellcheck source=../smart-compact-common.sh
[ -r "$LIB" ] || { echo "smart-compact: smart-compact-common.sh not found" >&2; [ "${BASH_SOURCE[0]}" = "$0" ] || return 1; exit 1; }
. "$LIB" || { [ "${BASH_SOURCE[0]}" = "$0" ] || return 1; exit 1; }

# ---- constants and texts only this flow uses (the shared ones are in smart-compact-common.sh) ----
# The thresholds of the budget, in units: the agent is told to stop at ARM or less, and goes on without a compact above
# CANCEL.
SMART_COMPACT_ARM_UNITS=1
SMART_COMPACT_CANCEL_UNITS=4
SMART_COMPACT_MARKER='[[STOP_FOR_COMPACT]]'
SMART_COMPACT_HISTORY_PER_ACCOUNT=20

# Texts, single-quoted: they contain backticks and CJK.
SMART_COMPACT_PAUSE_TEXT='目前用量接近上限，系統會在你停下之後壓縮對話並切換帳號。請等正在跑的 subagent 與背景指令做完，自己做到一半的單位先做完，單位列到一半就先列完，不要再派新的 subagent，也不要開始下一個單位。正在做單位的 subagent 會在兩個單位之間收到停下的指示並回報，它回報時就算還有單位沒做，也先不要叫它接著做，等壓縮完、系統通知不用停下了，或系統叫你繼續，再用 `SendMessage` 叫同一個 subagent 接著做。沒有東西在跑、手上也沒有做到一半的事，就直接停下。如果有需要使用者決定或確認的事項，請先記著並等使用者詢問時提問，不要等待回答。完成後，在最後一則訊息的最後一行單獨寫上 `[[STOP_FOR_COMPACT]]`，然後停止，不要再呼叫工具。停下之後如果又被別的 session 的訊息或 subagent 的回報叫醒，處理完一樣在最後一行寫上 `[[STOP_FOR_COMPACT]]` 再停下，直到系統壓縮對話或叫你繼續為止。系統預期停止時沒有任何的 subagent、shell、timer、monitor、`/loop`執行中，因此如果有需要在 compact 後使用的請先讓他跑完，或是先讓系統 compact 後再重新執行。收到系統送的「繼續」之後，有停在一半的 subagent，或進度檔裡有不用等使用者回答的單位或 ticket，就接著做。都沒有，或剩下的都在等使用者回答，就繼續停著，並列出還沒回答的問題。'
SMART_COMPACT_SUBAGENT_PAUSE_TEXT='目前用量接近上限，系統會壓縮主對話並切換帳號。你剛才那個單位已經記下做完，不要開始下一個單位，也不要再派 subagent。請停下並回報做到哪裡、還剩哪些單位、有沒有沒 commit 的改動 (不需要為了停下而 commit)。回報裡寫明這次停下是系統要求的暫停，壓縮完之後由主 agent 用 `SendMessage` 叫同一個 subagent (也就是你) 接著做。'
# No space in it: the input box wraps at spaces only and moves a whole stretch between two to the next
# row, so one space can make the box a row taller than a small window shows.
SMART_COMPACT_PLANNED_COMPACT_TEXT='使用者不在。摘要保留各單位發現與結果、等使用者回的問題、在跑的subagent/shell、待接續subagent(名稱/id、停在哪、剩哪些單位)。compact後先讀進度檔再接著做，要等使用者回答的先不要做，待接續的用SendMessage叫同一個，不用先回報。'
SMART_COMPACT_CANCEL_TEXT='這次的 compact 已經取消，不需要停下了。請忽略先前的暫停要求，接著做原本的工作，不用寫 [[STOP_FOR_COMPACT]]。系統可能已經直接請做單位的 subagent 停下 (即使你沒收到過暫停要求)，因為這次暫停而停下、單位還沒做完的 subagent，請用 `SendMessage` 叫同一個接著做，之後才回報停下的也一樣。'

# What /smart-compact-pause answers (the block reason, shown to the user only), by where the flow is.
SMART_COMPACT_PAUSE_REPLY_STANDBY='smart compact：下一次計畫切換會暫停在 compact 之前'
SMART_COMPACT_PAUSE_REPLY_ARMED='smart compact：agent 做完手上的工作停下後會暫停，不會自動 compact'
SMART_COMPACT_PAUSE_REPLY_PAUSED='smart compact：已暫停在 compact 之前，自己 /compact 時照常切帳號'
SMART_COMPACT_PAUSE_REPLY_LATER='smart compact：這次 compact 照常進行，下一次計畫切換會暫停在 compact 之前'

# What /smart-compact-skip answers (the block reason, or a note when it goes to the agent; shown to the user only), by
# where the flow is.
SMART_COMPACT_SKIP_REPLY='smart compact：這個窗口不再計畫切換，這次切帳號也不等這個 session，強制切換照舊'
SMART_COMPACT_SKIP_REPLY_ARMED='smart compact：暫停取消了，agent 不會停下來 compact，這個窗口不再計畫切換'
SMART_COMPACT_SKIP_REPLY_STOPPED='smart compact：這次的 compact 取消了，這個窗口不再計畫切換，這次切帳號也不等這個 session'
SMART_COMPACT_SKIP_REPLY_TAKEOVER='smart compact：這個窗口不再計畫切換，已經開始的 compact 照常完成，之後不換帳號也不送「繼續」，強制切換照舊，這次切帳號也不等這個 session'

# What /smart-compact-resume answers, by where it leaves the flow.
SMART_COMPACT_RESUME_REPLY_STOPPED='smart compact：已恢復，接下來一段時間沒有打字就會自動 compact'
SMART_COMPACT_RESUME_REPLY_ARMED='smart compact：已取消暫停，agent 做完手上的工作停下後會自動 compact'
SMART_COMPACT_RESUME_REPLY_STANDBY='smart compact：已清掉暫停、skip 與 suppress，下一次計畫切換照常進行'
SMART_COMPACT_RESUME_REPLY_LATER='smart compact：已清掉暫停、skip 與 suppress，這次的流程照常進行'

# ... and when text typed after it went back into the box: the text keeps idle_prompt from coming, so
# that resume does nothing.
SMART_COMPACT_RESUME_REPLY_TEXT='smart compact：指令後面帶了文字，所以這次 resume 沒有生效，要恢復請單獨送出 /smart-compact-resume'

# __skip_clear: drops the window's skip from SC_*; the caller holds the lock and writes.
__skip_clear() {
  SC_skip=0 SC_skip_key='' SC_skip_win='' SC_skip_resets=0
}

# __suppress_clear: drops the suppress and its window from SC_*; the caller holds the lock and writes.
__suppress_clear() {
  SC_suppress=0 SC_suppress_key='' SC_suppress_win='' SC_suppress_resets=0 SC_suppress_takeover=0
}

# ---- history ----
# __history_latest <hist> <progress file>: the newest history line for that file, or empty.
__history_latest() {
  [ -r "${1:-}" ] || return 0
  SC_FILE="${2:-}" awk -F'\t' '$2 == ENVIRON["SC_FILE"] { l = $0 } END { if (l != "") print l }' "$1"
}

# __history_record <hist> <progress file> <done> <current_line> <dirty> [<switched>] [<live>]: appends one line
#   ts file done key p5 r5 p7 r7 dirty c5 c7 b5done b5pct b5r b7done b7pct b7r
# and keeps the newest SMART_COMPACT_HISTORY_PER_ACCOUNT lines of that key. A <dirty> above 0 or a
# <switched> of 1 rebases both windows. Prints `skipped`, `counted` or `baseline`. c5/c7 are '-' when
# the entry yields no number; b* is the baseline the entry carries. With <live> 1 it writes nothing and prints
# `moved` when, under the lock, the file no longer counts <done> or the history already has it: another call
# changed or recorded it, and its own hook goes on from there.
__history_record() {
  local __hist="$1" __file="$2" __done="$3" __cur="$4" __dirty="${5:-0}" __switched="${6:-0}" __live="${7:-0}"
  local __tag __key __p5 __r5 __p7 __r7 __thr5 __thr7 __buf __tol __rest
  local __prev __now __had __out __status __line __tmp='' __tmp2=''
  read -r __tag __key __p5 __r5 __p7 __r7 __thr5 __thr7 __buf __tol __rest <<< "$__cur"
  if [ "$__tag" != usage ] || [ -z "$__key" ] || [ "$__key" = - ] || [ -z "$__tol" ]; then
    printf skipped
    return 0
  fi
  __lock "$(dirname "$__hist")/smart-compact-unit-history.lock" || return 1
  __prev="$(__history_latest "$__hist" "$__file")"
  if [ "$__live" = 1 ]; then
    read -r __now _ <<< "$(__progress_counts "$__file")"
    IFS=$'\t' read -r _ _ __had _ <<< "$__prev"
    if [ "$__now" != "$__done" ] || [ "$__had" = "$__done" ]; then
      __unlock
      printf moved
      return 0
    fi
  fi
  __out="$(SC_PREV="$__prev" SC_FILE="$__file" awk -v ts="$(date +%s)" -v done="$__done" -v key="$__key" \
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
      n = split(ENVIRON["SC_PREV"], P, "\t")
      all = (n == 0 || done <= P[3] + 0 || key != P[4] || dirty + 0 > 0 || switched + 0 > 0)
      rb5 = calc(p5, r5, P[12] + 0, P[13] + 0, P[14] + 0); c5 = OC
      rb7 = calc(p7, r7, P[15] + 0, P[16] + 0, P[17] + 0); c7 = OC
      print ((c5 != "-" || c7 != "-") ? "counted" : "baseline")
      print ts, ENVIRON["SC_FILE"], done, key, p5, r5, p7, r7, dirty + 0, c5, c7, \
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

# __typeback_save <text> [<token>] [<dir>]: leaves <text> in <dir>/smart-compact-typeback, 0600 (it is
# what the user typed). With <token>, only while that is still the newest type-back, so a typer a later
# command replaced does not overwrite what that one left.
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

# __hist_of <dir>: the history file of the project <dir> belongs to; /dev/null when the project
# directory is unknown.
__hist_of() {
  local pdir
  pdir="$(__project_dir "$1" "$TPATH")"
  if [ -n "$pdir" ]; then printf '%s/smart-compact-unit-history' "$pdir"; else printf /dev/null; fi
}

# __hist_path: __hist_of the stored progress file's directory, else of the cwd. Reads the state the caller
# just read into SC_*.
__hist_path() {
  if [ -n "$SC_progress" ]; then __hist_of "$(dirname "$SC_progress")"; else __hist_of "$CWD"; fi
}

# Signal deferral (only PostCompact installs the trap): a signal between __cs_lock and __cs_unlock only
# sets __PLANNED_SIGNALED and __cs_unlock replays it, because the handler takes the lock itself and locks
# never nest.
__PLANNED_IN_CS=0 __PLANNED_SIGNALED=0 __SLEEP_PID=
__cs_lock() {
  __PLANNED_IN_CS=1
  if ! __lock "$LOCK"; then __cs_leave; return 1; fi
  # Test seam: holds the lock a moment so a signal lands inside it.
  [ -n "${SC_TEST_CS_SLEEP:-}" ] && sleep "$SC_TEST_CS_SLEEP"
  return 0
}
__cs_unlock() { __unlock; __cs_leave; }
__cs_leave() {
  __PLANNED_IN_CS=0
  [ "$__PLANNED_SIGNALED" = 1 ] && __on_signal
  return 0
}

# __planned_takeover <expected> [inputbox_fail] [user|user-before-compact]: the session was taken over or a step
# failed: standby with suppress for the window the budget counts on, only while the phase still is <expected> (or
# `nonstandby`) under the lock; else 1. `user`: the user talking took it over (suppress_takeover);
# `user-before-compact`: in to-compact, so a compact that started meanwhile goes on as the takeover's. The
# helper runs before the lock, which never spans it.
# __takeover_window: that window in TW_key, TW_win and TW_resets (empty TW_win: use armed_*).
__takeover_window() {
  local acc='' budget bwin key r5 r7
  TW_key='' TW_win='' TW_resets=0
  __get_cur
  [ -x "$__HELPER_PATH" ] && acc="$(__planned_ask accounts 2>/dev/null)"
  case "$CUR" in error:*|'') return 0 ;; esac
  __state_read "$SDIR"
  budget="$(__budget_units "$(__hist_path)" "$CUR" "$acc")"
  bwin="${budget#* }"
  # `current` is: tag key p5 r5 p7 r7 ...
  read -r _ key _ r5 _ r7 _ <<< "$CUR"
  case "$bwin" in
    5h) TW_key="$key" TW_win=5h TW_resets="$r5" ;;
    7d) TW_key="$key" TW_win=7d TW_resets="$r7" ;;
  esac
  return 0
}

__planned_takeover() {
  local expected="$1" fail="${2:-}" who="${3:-}" bwin s_key s_win s_resets
  __takeover_window
  bwin="$TW_win" s_key="$TW_key" s_win="$TW_win" s_resets="$TW_resets"
  __cs_lock || return 1
  __state_read "$SDIR"
  # The forced flow may have upgraded an armed phase meanwhile: not ours to take over. (A follower's: only the wait
  # it started.)
  { __planned_owns && __planned_follower_owns; } || { __cs_unlock; return 1; }
  if [ "$expected" = nonstandby ]; then
    [ "$SC_phase" != standby ] || { __cs_unlock; return 1; }
  else
    [ "$SC_phase" = "$expected" ] || { __cs_unlock; return 1; }
  fi
  if [ -z "$bwin" ]; then
    s_key="$SC_armed_key" s_win="$SC_armed_win" s_resets="$SC_armed_resets"
  fi
  if [ "$who" = user-before-compact ] && [ "$SC_user_compact" = 0 ] && { [ "$SC_phase" = compacting ] || [ "$SC_phase" = waiting ]; }; then
    # The flow's compact started since: it goes on as the compact after a takeover (user_compact).
    SC_user_compact=1 SC_pending_inject=''
  else
    __phase_set standby
  fi
  SC_suppress=1 SC_suppress_key="$s_key" SC_suppress_win="$s_win" SC_suppress_resets="${s_resets:-0}" SC_suppress_takeover=0
  [ -z "$who" ] || SC_suppress_takeover=1
  [ -n "$fail" ] && SC_inputbox_fail=1
  __state_write "$SDIR"
  __cs_unlock
  return 0
}

# __planned_pause <expected>: phase paused, only while it is still <expected> and this flow's, else 1. No
# suppress: the user still wants the compact, only not now.
__planned_pause() {
  __cs_lock || return 1
  __state_read "$SDIR"
  if [ "$SC_phase" != "$1" ] || ! __planned_owns || ! __planned_follower_owns; then __cs_unlock; return 1; fi
  __phase_set paused
  __state_write "$SDIR"
  __cs_unlock
  return 0
}

# __turn_id: this event's prompt_id, the same in every event of a turn; nothing when it is missing or does not look
# like an id: a value that every turn has would make each of them the message's.
__turn_id() {
  local id
  id="$(__hook_field prompt_id)"
  case "$id" in *[!A-Za-z0-9_-]*) ;; ????????????????*) printf '%s' "$id" ;; esac
}

# __woken_turn: on SC_* read, 0 when this event is of the turn that a message in stopped started. Told by the id, since
# Esc ends that turn without a hook and the next one may be the user's `!` command.
__woken_turn() { [ -n "$SC_woken" ] && [ "$SC_woken" = "$(__turn_id)" ]; }

# Every event first expires an overdue phase, so the handlers below never see one, except an overdue stopped on
# PostToolUse and Stop in a turn a message started. A waiting that expired lost its PostCompact, so the round is left
# here, but only when its line says `compacted` (a new round may have no line yet, and the forced flow may already have
# marked this session compacting). On a PreCompact that line is turned into the compacting mark instead, in whichever
# order the two flows run, so that no gate switches before the compact is marked.
__ttl_step() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  local seen
  __lock "$LOCK" || exit 0
  __state_read "$SDIR"
  seen="$SC_phase"
  # (stopped's seconds are for the wait after a turn, and the turn a message started may outlast them. Any other turn is
  # the user's `!` command, which must not bring back a stopped that is over)
  case "$EVENT:$seen" in PostToolUse:stopped|Stop:stopped) if __woken_turn; then __unlock; return 0; fi ;; esac
  if __phase_ttl_check "$(date +%s)"; then __state_write "$SDIR"; else seen=''; fi
  __unlock
  [ "$seen" = waiting ] || return 0
  __round_read
  if [ "$RB_exists" = 1 ] && [ -n "$(__round_mark_of "$SMART_COMPACT_SELF")" ]; then
    if [ "$EVENT" = PreCompact ]; then
      __round_turn "$SMART_COMPACT_SELF" "$RB_id" compacted compacting "$(date +%s)"
    else
      __round_leave "$SMART_COMPACT_SELF" "$RB_id" compacted
    fi
  fi
  __round_list_drop
}

# __session_notice [<mux>]: SessionStart's one-line systemMessage on the mode, nothing for a headless claude.
__session_notice() {
  local pid mode mux
  pid="$(__proc_claude_pid)"
  if [ -n "$pid" ] && __proc_headless "$pid"; then return 0; fi
  if [ "$#" -gt 0 ]; then mux="$1"; else mux="$(__mux_backend)"; fi
  case "$mux" in
    tmux*) mode='tmux mode' ;;
    *)
      # The claude launcher leaves a VS Code terminal unwrapped on purpose
      if [ "${TERM_PROGRAM:-}" = vscode ]; then mode='disabled (VS Code terminal)'
      else mode='disabled (not in tmux)'; fi ;;
  esac
  printf '{"systemMessage":"smart-compact: %s"}\n' "$mode"
}

# Every SessionStart, a compact's included, records mux for the other sessions. A new session also
# drops the old flow; dirty stays, it counts activity that already happened.
__on_session_start() {
  local new=0 changed=0 mux
  case "$(__hook_field source)" in startup|resume|clear) new=1 ;; esac
  mux="$(__mux_backend)"
  [ "$new" = 0 ] || __session_notice "$mux"
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if [ "$SC_mux" != "$mux" ]; then SC_mux="$mux"; changed=1; fi
  if [ "$new" = 1 ] && { [ "$SC_phase" != standby ] || [ "$SC_skip" != 0 ] || [ -n "$SC_skip_key" ] || [ "$SC_suppress" != 0 ] || [ -n "$SC_progress" ] \
     || [ -n "$SC_pending_inject" ] || [ -n "$SC_progress_done" ] || [ "$SC_pause" != 0 ]; }; then
    __phase_set standby
    SC_pause=0
    __skip_clear
    __suppress_clear
    SC_progress='' SC_progress_done=''
    changed=1
  fi
  [ "$changed" = 0 ] || __state_write "$SDIR"
  __unlock
}

# __type_back <text>: puts <text> back into the box, because Claude Code clears a blocked slash command
# and does not put it back. In the background, detached from the hook's output, once the hook and
# the entry have ended (Claude Code may not take keys while a hook runs), and only on an empty box.
# It goes in the way a blocked prompt does (__prompt_put), its pastes as pastes and its images by their
# files. What is not put back whole is left in smart-compact-typeback.
SMART_COMPACT_TYPE_BACK_TRIES="${SMART_COMPACT_TYPE_BACK_TRIES:-50}"
SMART_COMPACT_TYPE_BACK_WAIT_SEC="${SMART_COMPACT_TYPE_BACK_WAIT_SEC:-30}"


__type_back() {
  local text="$1" images backend flow=$$ entry="$__ENTRY_PID" token
  images="$(__hook_image_paths)"
  local -a bw
  # This command's type-back replaces any earlier one: a new token, and no stale recovery file.
  token="$$.$RANDOM.$(date +%s%N)"
  ( umask 077; mkdir -p "$SDIR" && printf '%s' "$token" > "$SDIR/smart-compact-typeback.token" ) 2>/dev/null
  rm -f "$SDIR/smart-compact-typeback" 2>/dev/null
  backend="$(__mux_backend)"
  if [ -z "$backend" ]; then
    echo "smart-compact: no tmux, so the text after the command was not put back into the input box (kept in smart-compact-typeback)" >&2
    __typeback_save "$(__prompt_copy "$text" "$images")"
    return 0
  fi
  read -r -a bw <<< "$backend"
  (
    trap - EXIT TERM HUP
    __RC_FILE=''
    keep() { __typeback_save "$(__prompt_copy "$text" "$images")" "$token"; builtin exit 0; }
    current() { [ "$(cat "$SDIR/smart-compact-typeback.token" 2>/dev/null)" = "$token" ]; }
    # The hook has to be over first: Claude Code may not take keys into the box while it runs.
    hook_over=0
    for ((i = 0; i < SMART_COMPACT_TYPE_BACK_WAIT_SEC * 20; i++)); do
      kill -0 "$flow" 2>/dev/null || { [ -n "$entry" ] && kill -0 "$entry" 2>/dev/null; } || { hook_over=1; break; }
      sleep 0.05
    done
    [ "$hook_over" = 1 ] || keep
    for ((i = 0; i < SMART_COMPACT_TYPE_BACK_TRIES; i++)); do
      current || builtin exit 0   # a later command took over
      case "$(__mux_inputbox_state "${bw[@]}")" in
        empty|placeholder) __prompt_put "${bw[@]}" "$text" "$images" "$SDIR" || keep; builtin exit 0 ;;
        draft) keep ;;
      esac
      sleep 0.2
    done
    keep
  ) </dev/null >/dev/null 2>&1 &
  disown 2>/dev/null || true
}

# /smart-compact-pause (story 20). dirty is not counted: a blocked prompt is no turn.
__on_pause_cmd() {
  local prompt="$1" reply
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  SC_pause=1
  reply="$SMART_COMPACT_PAUSE_REPLY_LATER"
  if [ "$SC_phase" = standby ]; then
    reply="$SMART_COMPACT_PAUSE_REPLY_STANDBY"
  elif __planned_owns; then
    case "$SC_phase" in
      armed) reply="$SMART_COMPACT_PAUSE_REPLY_ARMED" ;;
      stopped) __phase_set paused; reply="$SMART_COMPACT_PAUSE_REPLY_PAUSED" ;;
      paused) reply="$SMART_COMPACT_PAUSE_REPLY_PAUSED" ;;
    esac
  fi
  __state_write "$SDIR"
  __unlock
  __emit_block "$reply"
  __cmd_rest_back "$prompt" /smart-compact-pause
  return 0
}

# __cmd_rest <prompt> <command>: prints the text after the command word, without the blanks and
# newlines around it (nothing when there is none).
__cmd_rest() {
  local rest
  rest="${1#"${1%%[![:space:]]*}"}"
  rest="${rest#"$2"}"
  rest="${rest#"${rest%%[![:space:]]*}"}"
  rest="${rest%"${rest##*[!$'\n']}"}"
  printf '%s' "$rest"
}

# __cmd_rest_back <prompt> <command>: the text after the command word (__cmd_rest) goes back into the
# input box (__type_back); nothing when there is none.
__cmd_rest_back() {
  local rest
  rest="$(__cmd_rest "$1" "$2")"
  [ -n "$rest" ] || return 0
  __type_back "$rest"
  return 0
}

# __release_waiting <pid> <start>: lets this flow's waiting PostCompact go the way `smart-compact unhold`
# does (SIGTERM, only to a live smart-compact-planned with that start time) and takes the phase over in
# the same lock, so the PostCompact never reads `waiting` again. The signal comes first, so the hook
# ends before its gate's next look could see standby and leave the round: the session stays
# `compacted`. A running `cswap switch` finishes first. 1 when there was nothing to signal.
__release_waiting() {
  local cmd
  [ "${1:-0}" -gt 0 ] 2>/dev/null && [ "$1" != $$ ] || return 1
  cmd="$({ tr '\0' ' ' < "/proc/$1/cmdline"; } 2>/dev/null)"
  case "$cmd" in *smart-compact-planned*) ;; *) return 1 ;; esac
  [ "${2:-0}" = 0 ] || [ "$(__proc_start "$1")" = "$2" ] || return 1
  kill -TERM "$1" 2>/dev/null || return 1
  __phase_set standby
  __suppress_from_armed
  SC_suppress_takeover=1
  return 0
}

# /smart-compact-skip (story 4): the planned switch is off for the rest of this window. The window is
# recorded like suppress; with none known, the 5h window of now (__obs_now), so that the skip still
# ends. It ends a pause flag too, in any phase. dirty is not counted, as a blocked prompt is no turn.
# One sent while the agent was at work (SMART_COMPACT_SKIP_AT_WORK, from the entry) is not blocked: with the cancel it
# starts a turn, in which the agent goes on. What the user typed behind the command is in that prompt already.
__on_skip_cmd() {
  local prompt="$1" bwin s_key s_win s_resets obs reply goes="${SMART_COMPACT_SKIP_AT_WORK:-0}"
  __takeover_window
  bwin="$TW_win" s_key="$TW_key" s_win="$TW_win" s_resets="$TW_resets"
  obs="$(__obs_now)"
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if [ -z "$bwin" ]; then
    if [ "$SC_phase" != standby ] && __planned_owns && [ -n "$SC_armed_key" ]; then
      s_key="$SC_armed_key" s_win="$SC_armed_win" s_resets="$SC_armed_resets"
    elif [ -n "$obs" ]; then
      read -r s_key s_resets _ <<< "$obs"
      s_win=5h
    fi
  fi
  case "$s_resets" in ''|*[!0-9]*) s_resets=0 ;; esac
  SC_skip=1 SC_skip_key="$s_key" SC_skip_win="$s_win" SC_skip_resets="$s_resets"
  SC_pause=0
  reply="$SMART_COMPACT_SKIP_REPLY"
  if __planned_owns; then
    case "$SC_phase" in
      armed)
        __phase_set standby
        SC_pending_inject=cancel reply="$SMART_COMPACT_SKIP_REPLY_ARMED" ;;
      stopped|paused)
        __phase_set standby
        reply="$SMART_COMPACT_SKIP_REPLY_STOPPED" ;;
      to-compact|compacting|waiting|continuing)
        # (the takeover's suppress: the same window, else armed_*, as __planned_takeover)
        if [ -z "$bwin" ]; then s_key="$SC_armed_key" s_win="$SC_armed_win" s_resets="$SC_armed_resets"; fi
        __phase_set standby
        SC_suppress=1 SC_suppress_key="$s_key" SC_suppress_win="$s_win" SC_suppress_resets="${s_resets:-0}" SC_suppress_takeover=0
        # (the compact may already run or be done: only the switch, the 繼續 and the round are off)
        reply="$SMART_COMPACT_SKIP_REPLY_TAKEOVER" ;;
    esac
  fi
  # (the cancel goes with this prompt, not with the next tool call)
  [ "$goes" = 0 ] || SC_pending_inject='' SC_dirty=$(( SC_dirty + 1 ))
  __state_write "$SDIR"
  __unlock
  if [ "$goes" = 1 ]; then __emit_context UserPromptSubmit "$SMART_COMPACT_CANCEL_TEXT" "$reply"; return 0; fi
  __emit_block "$reply"
  __cmd_rest_back "$prompt" /smart-compact-skip
  return 0
}

# __resume_preread: __on_resume_cmd's reading before the lock: the phase seen and, for a standby, the
# helper, the budget and whether a completion now would arm.
__resume_preread() {
  ready=0 pobs='' acc='' budget='' n='' bwin='' key='' r5='' r7='' backend='' hist=''
  __cheap_obs nohelper
  pobs="$OBS"   # (__obs_now alone, before the helper and the budget: what the lock compares against)
  __state_read "$SDIR"
  seen="$SC_phase"
  __planned_owns || seen=forced
  if [ "$seen" = standby ]; then
    backend="$(__mux_backend)"
    __get_cur
    case "$CUR" in error:*|'') ;; *)
      [ -x "$__HELPER_PATH" ] && acc="$("$__HELPER_PATH" accounts 2>/dev/null)"
      hist="$(__hist_path)"
      budget="$(__budget_units "$hist" "$CUR" "$acc")"
      n="${budget%% *}" bwin="${budget#* }"
      read -r _ key _ r5 _ r7 _ <<< "$CUR" ;;
    esac
    case "$n" in ''|*[!0-9]*) n='' ;; esac
    if [ -n "$n" ] && [ "$n" -le "$SMART_COMPACT_ARM_UNITS" ] && [ -n "$backend" ] && __context_ready "$TPATH"; then
      ready=1
      [ -n "$OBS" ] || __cheap_obs
    fi
  fi
  return 0
}

# /smart-compact-resume (story 4): clears pause, skip and suppress, then recomputes from the phase. Nothing
# is typed for stopped: Claude Code sends an idle_prompt after a blocked command too. With text after
# the command (which keeps idle_prompt away), a resume that would end in stopped or armed does
# nothing. The budget is read before the lock only for a phase seen as standby; when another hook made
# it standby meanwhile, a resume with text reads again once, else does nothing rather than clear the
# flags on a standby that may stop.
__on_resume_cmd() {
  local prompt="$1" reply seen ready pobs nobs acc budget n bwin key r5 r7 backend hist
  local text=0 goes tries=0 stale=0
  [ -z "$(__cmd_rest "$prompt" /smart-compact-resume)" ] || text=1
  while :; do
    __resume_preread
    __lock "$LOCK" || return 0
    __state_read "$SDIR"
    goes=other
    __planned_owns && goes="$SC_phase"
    # (only with text: without it a stale budget leaves standby as it is)
    [ "$text" = 1 ] && [ "$goes" = standby ] && [ "$seen" != standby ] || break
    if [ "$tries" -ge 1 ]; then stale=1; break; fi
    tries=$(( tries + 1 ))
    __unlock
  done
  # The budget only counts while the account and windows it was read for are still those of now. Unlike
  # __obs_same's other callers this fails closed: a reading that is gone under the lock is a change.
  if [ "$ready" = 1 ] && [ -n "$pobs" ]; then
    nobs="$(__obs_now)"
    if [ -z "$nobs" ] || ! __obs_same "$pobs" "$nobs"; then ready=0; fi
  fi
  # where this resume leads: paused goes on as stopped, a standby stops when ready; a standby whose
  # budget was not read in time counts as stopping for text
  if [ "$goes" = paused ]; then goes=stopped; fi
  if [ "$goes" = standby ] && { [ "$ready" = 1 ] || [ "$stale" = 1 ]; }; then goes=stopped; fi
  if [ "$text" = 1 ]; then
    case "$goes" in stopped|armed)
      __unlock
      __emit_block "$SMART_COMPACT_RESUME_REPLY_TEXT"
      __cmd_rest_back "$prompt" /smart-compact-resume
      return 0 ;;
    esac
  fi
  SC_pause=0
  __skip_clear
  __suppress_clear
  reply="$SMART_COMPACT_RESUME_REPLY_LATER"
  if __planned_owns && [ "$SC_phase" = paused ]; then __phase_set stopped; fi
  if __planned_owns; then
    case "$SC_phase" in
      # (Claude Code restarts its idle_prompt timer at the blocked command, so the first timeout could run
      # out before that idle_prompt comes)
      stopped) __phase_set stopped; reply="$SMART_COMPACT_RESUME_REPLY_STOPPED" ;;
      armed) reply="$SMART_COMPACT_RESUME_REPLY_ARMED" ;;
      standby)
        reply="$SMART_COMPACT_RESUME_REPLY_STANDBY"
        if [ "$ready" = 1 ]; then
          __phase_set stopped
          SC_armed_key="$key" SC_armed_win="$bwin"
          if [ "$bwin" = 7d ]; then SC_armed_resets="$r7"; else SC_armed_resets="$r5"; fi
          SC_cheap_obs="$OBS"
          reply="$SMART_COMPACT_RESUME_REPLY_STOPPED"
        fi ;;
    esac
  fi
  __state_write "$SDIR"
  __unlock
  __emit_block "$reply"
  __cmd_rest_back "$prompt" /smart-compact-resume
  return 0
}

# __pending_take: on SC_* read under the lock, drops the text queued for the main agent (pending_inject). PEND = that
# text when it still fits the phase.
__pending_take() {
  PEND=''
  case "$SC_pending_inject:$SC_phase" in
    pause:armed) PEND="$SMART_COMPACT_PAUSE_TEXT" ;;
    cancel:standby) PEND="$SMART_COMPACT_CANCEL_TEXT" ;;
  esac
  SC_pending_inject=''
}

__on_prompt() {
  local prompt kind=other seen released=0 cont=0 w_at w_key w_win w_res PEND=
  prompt="$(__hook_field prompt)"
  if __is_handback "$prompt"; then
    __state_read "$SDIR"
    # (a main agent that waits for its subagents makes no tool call, so the queued text goes with what wakes it)
    if { [ "$SC_phase" = stopped ] || [ -n "$SC_pending_inject" ]; } && __lock "$LOCK"; then
      __state_read "$SDIR"
      if [ "$SC_phase" = stopped ] && __planned_owns; then SC_woken="$(__turn_id)"; fi
      __pending_take
      __state_write "$SDIR"
      __unlock
      [ -z "$PEND" ] || __emit_context UserPromptSubmit "$PEND"
    fi
    return 0
  fi
  case "$(__sc_command "$prompt")" in
    pause) __on_pause_cmd "$prompt"; return 0 ;;
    skip) __on_skip_cmd "$prompt"; return 0 ;;
    resume) __on_resume_cmd "$prompt"; return 0 ;;
  esac
  if [ "$prompt" = "$SMART_COMPACT_CONTINUE_TEXT" ] || [ "$prompt" = "$SMART_COMPACT_FAILED_TEXT" ]; then
    kind=continue
  fi
  # The forced flow's 繼續 and resubmitted prompt arrive in standby, where they only bump dirty. The
  # forced flow relies on that: a change that makes a standby prompt do more must check it too.
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  SC_dirty=$(( SC_dirty + 1 ))
  case "$kind" in
    continue)
      # Our own keyed 繼續 ends the flow. The same word typed in any other
      # phase is an ordinary prompt.
      if [ "$SC_phase" = continuing ] && __planned_owns; then
        __phase_set standby
        __suppress_clear
      else
        kind=other
      fi ;;
  esac
  # The user talking after the agent stopped: the flow waits before its compact (paused) instead
  # of giving the window up, so the compact can still come once the user is done.
  if [ "$kind" = other ] && [ "$SC_phase" = stopped ] && __planned_owns; then __phase_set paused; fi
  if __planned_owns; then seen="$SC_phase"; else seen=standby; fi
  if [ "$kind" = other ] && [ "$seen" = waiting ] && __release_waiting "$SC_pc_pid" "$SC_pc_start"; then released=1; fi
  # continuing is taken over in this same lock, before any helper is asked: the PostCompact sends 繼續
  # only while it still reads its own continuing under the lock. armed_* stands in until the budget's
  # window replaces it after the lock.
  if [ "$kind" = other ] && [ "$seen" = continuing ]; then
    __phase_set standby
    __suppress_from_armed
    SC_suppress_takeover=1
    released=1 cont=1
    w_at="$SC_phase_at" w_key="$SC_suppress_key" w_win="$SC_suppress_win" w_res="$SC_suppress_resets"
  fi
  # The flow's own compact already on is kept as the compact after a takeover (user_compact), also in this same
  # lock: its PostCompact may move on to waiting before the budget's window is known.
  if [ "$kind" = other ] && [ "$seen" = compacting ] && [ "$SC_user_compact" = 0 ]; then
    SC_user_compact=1 SC_pending_inject=''
    __suppress_from_armed
    SC_suppress_takeover=1
    released=1 cont=2
    w_at="" w_key="$SC_suppress_key" w_win="$SC_suppress_win" w_res="$SC_suppress_resets"
  fi
  __state_write "$SDIR"
  __unlock
  # Only over the suppress this takeover wrote (for continuing, only over its standby too).
  if [ "$cont" != 0 ]; then
    __takeover_window
    if [ -n "$TW_win" ] && __lock "$LOCK"; then
      __state_read "$SDIR"
      if { [ "$cont" = 2 ] || { [ "$SC_phase" = standby ] && [ "$SC_phase_at" = "$w_at" ]; }; } \
          && [ "$SC_suppress" = 1 ] && [ "$SC_suppress_takeover" = 1 ] && [ "$SC_suppress_key" = "$w_key" ] && [ "$SC_suppress_win" = "$w_win" ] && [ "$SC_suppress_resets" = "$w_res" ]; then
        SC_suppress_key="$TW_key" SC_suppress_win="$TW_win" SC_suppress_resets="${TW_resets:-0}"
        __state_write "$SDIR"
      fi
      __unlock
    fi
  fi
  # Any other prompt while the flow runs takes it over, except in armed and paused. A waiting
  # PostCompact was let go above: this prompt only comes during PostCompact in a turn that
  # auto-compacted, so the session stays `compacted` on the board.
  if [ "$kind" = other ] && [ "$released" = 0 ] && [ "$seen" != standby ] && [ "$seen" != armed ] && [ "$seen" != paused ]; then
    if [ "$seen" = to-compact ]; then __planned_takeover nonstandby '' user-before-compact || true
    else __planned_takeover nonstandby '' user || true; fi
  fi
}

# __takeover_compact_due: on SC_*, whether a manual compact now is the one after a takeover (story 4): standby, or
# still compacting a takeover's compact (a new compact means that one was cancelled), with the takeover's
# suppress, no skip and no round (the forced flow's PostCompact holds a compact then).
__takeover_compact_due() {
  { [ "$SC_phase" = standby ] || { [ "$SC_phase" = compacting ] && [ "$SC_user_compact" = 1 ] && __planned_owns; }; } \
    && [ "$SC_suppress" = 1 ] && [ "$SC_suppress_takeover" = 1 ] && [ "$SC_skip" = 0 ] && ! __round_exists
}

__on_precompact() {
  local seen moved=0 manual=0
  [ "$(__hook_field trigger)" = manual ] && manual=1
  # The helper is asked before the lock, and only when it can matter. A takeover that lands between this look
  # and the lock makes the lock go back for it, once.
  __state_read "$SDIR"
  [ "$manual" = 1 ] && __takeover_compact_due && __get_cur
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if [ "$manual" = 1 ] && [ "$CUR_ASKED" = 0 ] && __takeover_compact_due; then
    __unlock
    __get_cur
    __lock "$LOCK" || return 0
    __state_read "$SDIR"
  fi
  SC_dirty=$(( SC_dirty + 1 ))
  if [ "$SC_phase" = to-compact ] && __planned_owns && [ "$manual" = 1 ]; then
    # Our own /compact reached the CLI.
    __phase_set compacting
    moved=1
  elif [ "$SC_phase" = paused ] && __planned_owns; then
    # The user's own /compact (or Claude Code's auto-compact) while the flow waited for them: it is
    # the flow's compact, but the user goes on afterwards, so no 繼續 (user_compact).
    __phase_set compacting
    SC_user_compact=1
    moved=1
  elif [ "$manual" = 1 ] && [ "$CUR_ASKED" = 1 ] && __takeover_compact_due && __stored_suppress_holds; then
    # The same as from paused, in the window the takeover's suppress still holds for.
    __phase_set compacting
    SC_user_compact=1
    moved=1
  fi
  if __planned_owns; then seen="$SC_phase"; else seen=standby; fi
  __state_write "$SDIR"
  __unlock
  # Any other compaction is not ours; the forced flow's lands here as its own phase, read as standby.
  if [ "$moved" = 0 ] && [ "$seen" != standby ]; then
    __planned_takeover nonstandby || true
  fi
}

# ---- PostToolUse: unit completions, arming and cancelling ----

# __get_cur: the helper's `current` line into CUR, asked once per run.
CUR='' CUR_ASKED=0
__get_cur() {
  [ "$CUR_ASKED" = 1 ] && return 0
  CUR_ASKED=1
  [ -x "$__HELPER_PATH" ] && CUR="$(__planned_ask current 2>/dev/null)"
  return 0
}

# __cheap_obs [nohelper]: OBS = "<key> <r5> <r7>" without asking cswap, else from the helper's `current`
# (not with nohelper, which must stay quick); empty when that fails too.
OBS=''
__cheap_obs() {
  local key r5='' r7='' _x
  OBS="$(__obs_now)"
  if [ -z "$OBS" ]; then
    [ "${1:-}" != nohelper ] || return 0
    __get_cur
    case "$CUR" in error:*|'') return 0 ;; esac
    read -r _x key _x r5 _x r7 _x <<< "$CUR"
    [ -n "$key" ] && [ "$key" != - ] || return 0
    OBS="$key $r5 $r7"
  fi
  return 0
}

# __LOG_CALLS: awk, a shell command on stdin, the cwd in SC_CWD: for each call `log.sh <file> ...` in it, the paths its
# file may be, then a tab and what the call marks done (logged() below) unless that is nothing, then an empty line.
# A path is taken with its leading variable put in: all it is set to when set only after the call; for $1, $@ or the X
# of "for X in", every progress file the text names, unless the session is already on one (SC_ON=1); none for any other
# unset variable (the text may name another group's file, so it is not guessed). A match on the text, not a shell:
# here-documents and comment lines are left out.
# shellcheck disable=SC2016
__LOG_CALLS='
  { line[NR] = $0 }
  # the word x begins with, without its quotes ("$DIR"/x.tsv is one word)
  function word(x,   v) {
    if (match(x, /^("[^"]*"|\047[^\047]*\047)/)) { v = substr(x, 2, RLENGTH - 2); x = substr(x, RLENGTH + 1) }
    if (!match(x, /^([^ \t\n;&|<>()"\047\\]|\\.)+/)) return v
    x = substr(x, 1, RLENGTH); gsub(/\\/, "", x)
    return v x
  }
  # x with the variable it begins with put in, as far as the text has set it
  function value(x,   name) {
    if (!match(x, /^[$][A-Za-z_][A-Za-z0-9_]*[}]/)) return x
    name = substr(x, 2, RLENGTH - 2)
    return (name in V) ? V[name] substr(x, RLENGTH + 1) : x
  }
  # the next word of the command in REST into A, without its quotes; 0 when the command has no more
  function arg(   seg, bare) {
    sub(/^[ \t]+/, "", REST)
    A = ""
    if (REST == "" || REST ~ /^([\n;&|<>()#]|[0-9]+[<>])/) return 0
    while (match(REST, /^("([^"\\]|\\.)*"|\047[^\047]*\047|([^ \t\n;&|<>()"\047\\]|\\.)+)/)) {
      seg = substr(REST, 1, RLENGTH); REST = substr(REST, RLENGTH + 1)
      if (seg ~ /^["\047]/) seg = substr(seg, 2, length(seg) - 2)
      else {
        # (outside quotes a backslash only keeps the character after it from the shell)
        for (bare = ""; match(seg, /\\./); seg = substr(seg, RSTART + 2)) bare = bare substr(seg, 1, RSTART - 1) substr(seg, RSTART + 1, 1)
        seg = bare seg
      }
      A = A seg
    }
    return 1
  }
  # what the call with its file in REST marks done: "done <id>", "done" when the unit is in a variable, "? <id>" when
  # the text tells the unit but not the result, "?" when it tells neither, "" for nothing
  function logged(   i, unit, res) {
    for (i = 1; i <= 6; i++) { if (!arg()) return "?"; if (i == 2) unit = A }
    res = A
    # (a seventh word: the words were not told apart right, as with quotes inside $(...))
    if (arg()) return "?"
    if (unit !~ /[$`]/ && unit !~ /^[^ \047][^ ]*\.[0-9]+$/) return ""
    sub(/^ +/, "", res)
    if (res ~ /^[$`]/) return unit ~ /[$`]/ ? "?" : "? " unit
    if (res !~ /^done/ || substr(res, 5) ~ /^-?[A-Za-z0-9_]/) return ""
    return unit ~ /[$`]/ ? "done" : "done " unit
  }
  # every progress file the text names, one per line
  function named(   r, v, out) {
    for (r = text; match(r, /[ \t\n=(]/); ) {
      r = substr(r, RSTART + 1); v = value(word(r))
      if (v ~ /\.problem-router\/progress\/[^\/]*\.tsv$/) out = out v "\n"
    }
    return out
  }
  END {
    for (i = 1; i <= NR; i++) {
      if (line[i] ~ /^[ \t]*#/) continue
      text = text "\n" line[i]; l = line[i]; gsub(/<<</, "", l)
      while (match(l, /<<-?[ \t]*/)) {
        tabs = substr(l, RSTART + 2, 1) == "-"; l = substr(l, RSTART + RLENGTH); doc = word(l)
        # (without a line that ends it, this is a shift or a text about here-documents)
        for (j = i + 1; j <= NR && doc != ""; j++) {
          x = line[j]; if (tabs) sub(/^\t+/, "", x)
          if (x == doc) { i = j; break }
        }
      }
    }
    text = text "\n"; gsub(/\\\n/, " ", text)
    # $X and ${X} both as $X}, so that $L is not the start of $LOG
    gsub(/[$][A-Za-z_][A-Za-z0-9_]*/, "&}", text); gsub(/[$][{]/, "$", text)
    # S=<...>/log.sh; bash "$S" ...: the variable stands for the script
    for (r = text; match(r, /[ \t\n;&({][A-Za-z_][A-Za-z0-9_]*=("[^"\n]*"|\047[^\047\n]*\047)?("[^"\n]*|\047[^\047\n]*|[$][(][^)\n]*|[^ \t\n;&|"\047]*)log\.sh/); ) {
      name = substr(r, RSTART + 1, index(substr(r, RSTART), "=") - 2)
      r = substr(r, RSTART + RLENGTH)
      gsub("[$]" name "[}]", "/log.sh", text)
    }
    V["HOME"] = ENVIRON["HOME"]; V["PWD"] = ENVIRON["SC_CWD"]
    first = "([\n;&|(){!]|(then|do|else)[ \t])[ \t]*"
    call = first "(([A-Za-z_][A-Za-z0-9_]*=[^ \t\n;&|]*|if|elif|while|until|time|timeout[ \t]+[^ \t\n;&|]+|command|env|exec|nohup|rtk[ \t]+proxy)[ \t]+)*" \
      "(([^ \t\n;&|()\"\047=]*/)?(bash|sh|zsh)[ \t]+(-[a-z]+[ \t]+)*)?(\"[^\"\n;&|=]*\"|\047[^\047\n;&|=]*\047)?" \
      "([^ \t\n;&|()\"\047=]*/|\"[^\"\n;&|=]*/|\047[^\047\n;&|=]*/)?log\\.sh[\"\047]?[ \t]+"
    for (r = text; match(r, "[^A-Za-z0-9_.$/-][A-Za-z_][A-Za-z0-9_]*=|" first "cd[ \t]+|" call); ) {
      x = substr(r, RSTART, RLENGTH); r = substr(r, RSTART + RLENGTH); v = value(word(r))
      if (x ~ /=$/) { name = substr(x, 2, length(x) - 2); V[name] = v; set[name] = set[name] v "\n" }
      else if (x !~ /cd[ \t]+$/) { file[++n] = v; dir[n] = V["PWD"]; after[n] = r }
      else if (v ~ /^[\/~$]/) V["PWD"] = cd = v
      else if (cd != "") V["PWD"] = cd = cd "/" v   # (without one before it, the cwd may already have followed)
    }
    for (i = 1; i <= n; i++) {
      v = value(file[i])
      if (file[i] ~ /^[$][A-Za-z0-9_@*]+[}]?$/) {
        name = file[i]; gsub(/[$}]/, "", name)
        if (name in set) v = set[name]
        else {
          v = (name !~ /^[A-Za-z_]/ || text ~ ("[^A-Za-z0-9_]for[ \t]+" name "[ \t]+in[ \t]"))
          v = (v && !ENVIRON["SC_ON"]) ? named() : ""
        }
      }
      m = split(v, part, "\n")
      for (j = 1; j <= m; j++) if (part[j] != "") print (part[j] ~ /^[\/~]/ ? "" : dir[i] "/") part[j]
      REST = after[i]; w = logged()
      if (w != "") print "\t" w
      print ""
    }
  }'

# __progress_file <path>: the physical path, when that is an existing <...>/.problem-router/progress/<name>.tsv.
__progress_file() {
  local p="${1/#\~\//$HOME/}"
  [ -f "$p" ] && p="$(readlink -f -- "$p" 2>/dev/null)" || return 0
  case "${p%/*}:${p##*/}" in */.problem-router/progress:?*.tsv) printf '%s' "$p" ;; esac
}

# __find_progress <tool_input>: FOUND = the progress file this Bash command writes with log.sh (its last such call's),
# or nothing when the command does not tell it; 1 when it has no log.sh in it. LOGGED holds what each call it read marks
# done, a line each as __LOG_CALLS says it. Only a write names the session's file: a
# command that reads another group's (tail, a brief) must not take the session there. Among several files a call may
# mean, none is guessed.
__find_progress() {
  local cmd line path on='' first='' file=''
  FOUND='' LOGGED=''
  [[ "$1" == *log.sh* ]] || return 1
  cmd="$(INPUT="$1"; __hook_field command)"
  [[ "$cmd" == *log.sh* ]] || return 1
  [ -r "$SC_progress" ] && on=1
  while IFS= read -r line; do
    if [ -z "$line" ]; then FOUND="${file:-$FOUND}" file='' first=''; continue; fi
    case "$line" in $'\t'*) LOGGED+="${line#?}"$'\n'; continue ;; esac
    path="$(__progress_file "$line")"
    # (a path that is no file counts as another one: it may be where the write went)
    line="${path:-$line}"
    if [ -z "$first" ]; then first="$line" file="$path"; elif [ "$line" != "$first" ]; then file=''; fi
  done < <(printf '%s\n' "$cmd" | SC_CWD="$CWD" SC_ON="$on" LC_ALL=C awk "$__LOG_CALLS")
}

# __marked_done <progress file>: what the command read by __find_progress did to that file: 0 it marked a unit done,
# 1 it did not, 2 its text does not tell.
__marked_done() {
  local w rest=1
  while IFS= read -r w; do
    case "$w" in
      done) return 0 ;;
      'done '*|'? '*) [[ "$(__progress_counts "$1" "${w#* }")" != *new ]] || return 0 ;;
      '?') rest=2 ;;
    esac
  done <<< "$LOGGED"
  return "$rest"
}

# __suppress_holds <key> <win> <resets>: 0 while the stored account and window still match `current`
# (__window_holds, with the helper's tolerance). `current` unknown also holds.
__suppress_holds() {
  local key r5 r7 tol
  case "$CUR" in error:*|'') return 0 ;; esac
  read -r _ key _ r5 _ r7 _ _ _ tol _ <<< "$CUR"
  __window_holds "$1" "$2" "$3" "$key" "$r5" "$r7" "$tol"
}

# __stored_suppress_holds: __suppress_holds for the suppress in SC_*, armed_* when it names no account.
__stored_suppress_holds() {
  if [ -n "$SC_suppress_key" ]; then
    __suppress_holds "$SC_suppress_key" "$SC_suppress_win" "$SC_suppress_resets"
  else
    __suppress_holds "$SC_armed_key" "$SC_armed_win" "$SC_armed_resets"
  fi
}

# __units_due <progress file>: counts its done units into done, and sets record=1 when the history has another count to
# get, completion=1 too when a unit was completed: the done count grew past the history and past progress_done, so one
# the history skipped is not evaluated again on every call. A lower count (a unit sent back, a recreated file) is a new
# baseline, once. record and completion are 0 otherwise. unseen=1 when neither the history nor progress_done has a
# count of the file. A first count that then finds done units (their lines are dropped among all files' newest, or none
# was recorded yet) cannot show that one was completed: the command or the newest unit row has to, and it is a baseline
# otherwise. Reads the state the caller just read into SC_*; done, record, completion, unseen and hist are the caller's.
__units_due() {
  local latest
  record=0 completion=0
  read -r done _ <<< "$(__progress_counts "$1")"
  latest="$(__history_latest "$hist" "$1" | awk -F'\t' '{ print $3 }')"
  case "$latest" in *[!0-9]*) latest='' ;; esac
  [ -n "$latest$SC_progress_done" ] || unseen=1
  if [ "$done" -ge 1 ] && { [ -z "$latest" ] || [ "$done" -gt "$latest" ]; } && [ "$done" -gt "${SC_progress_done:--1}" ]; then
    completion=1 record=1
    if [ -z "$latest$SC_progress_done" ] && ! __marked_done "$1" && [[ "$(__progress_counts "$1" '*')" != *new ]]; then
      completion=0
    fi
  elif [ "$done" -lt "${latest:-${SC_progress_done:-0}}" ] && [ "$done" != "$SC_progress_done" ]; then
    record=1
  fi
}

__on_post_tool_use() {
  local sub=0 PEND='' mention=0 progress hist='' done record=0 completion=0 unseen=0 found='' still weigh=0 d0 res sw first=0 own=0 tell=0
  local seen changed=0 acc budget n bwin backend key r5 r7 tol='' text='' kind='' again=0 ready FOUND='' LOGGED=
  [ -n "$(__hook_field agent_id)" ] && sub=1
  __state_read "$SDIR"
  if [ "$sub" = 0 ] && [ -n "$SC_pending_inject" ]; then
    __lock "$LOCK" || return 0
    __state_read "$SDIR"
    __pending_take
    __state_write "$SDIR"
    __unlock
  fi

  __find_progress "$TI" && mention=1
  progress="$FOUND"
  if [ -n "$progress" ] && [ "$progress" != "$SC_progress" ]; then
    __lock "$LOCK" || return 0
    __state_read "$SDIR"
    SC_progress="$progress" SC_progress_done=''
    __state_write "$SDIR"
    __unlock
  fi
  [ -n "$progress" ] || progress="$SC_progress"

  # The file the session is on is counted whenever the command has log.sh in it, also when the call is spelled in a way
  # __LOG_CALLS does not see: a session that always writes that way would never record a unit. A read completes nothing.
  if [ "$mention" = 1 ] && [ -n "$progress" ] && [ -r "$progress" ]; then
    hist="$(__hist_of "$(dirname "$progress")")"
    [ "$hist" = /dev/null ] || __units_due "$progress"
    [ "$unseen" = 0 ] || [ "$completion" = 0 ] || found="$done"
    # (a 0 is remembered so that the first done unit shows in the count alone; not while the history has a line of the
    # file, so that a first write which sends the only done unit back is recorded)
    if [ "$unseen" = 1 ] && [ "$done" = 0 ] && __lock "$LOCK"; then
      __state_read "$SDIR"
      # (another call may have counted the file or moved the session meanwhile)
      if [ "$SC_progress" = "$progress" ] && [ -z "$SC_progress_done" ]; then
        SC_progress_done=0
        __state_write "$SDIR"
      fi
      __unlock
    fi
    first="$completion"
    # A subagent is told itself right after it marked a unit done. The counts cannot say whose unit it was: another
    # call may have recorded it already, or this one may only write next to it.
    if [ "$sub" = 1 ]; then
      __marked_done "$progress"
      case $? in 0) own=1 ;; 2) own="$first" ;; esac
    fi
  fi
  if [ "$record" = 1 ]; then
    __get_cur
    __state_read "$SDIR"
    # (counted again: another subagent's unit may have been recorded while the helper answered)
    __units_due "$progress"
  fi
  if [ "$record" = 1 ]; then
    d0="$SC_dirty"
    # This session's last completion was in another progress file: the usage since includes the other
    # group's work, so this entry is a baseline.
    sw=0
    [ -n "$SC_last_record_progress" ] && [ "$SC_last_record_progress" != "$progress" ] && sw=1
    res="$(__history_record "$hist" "$progress" "$done" "$CUR" "$d0" "$sw" 1)"
    if [ "$res" = moved ]; then
      # (progress_done stays: a unit sent back meanwhile must count when it is done again)
      completion=0
    elif __lock "$LOCK"; then
      __state_read "$SDIR"
      # Only what this record carried: a prompt meanwhile stays counted.
      case "$res" in baseline|counted) SC_dirty=$(( SC_dirty > d0 ? SC_dirty - d0 : 0 )) SC_last_record_progress="$progress" ;; esac
      [ "$SC_progress" = "$progress" ] && SC_progress_done="$done"
      __state_write "$SDIR"
      __unlock
    fi
  fi

  # A call that counted the file meanwhile had no count of it either, so it may have recorded this completion as a
  # baseline without saying anything. A unit sent back meanwhile lowers the count and completes nothing.
  if [ -n "$found" ]; then
    read -r still _ <<< "$(__progress_counts "$progress")"
    [ "$still" -lt "$found" ] || completion=1
  fi

  # A subagent's call cannot carry text to the main agent, so that text is queued in pending_inject.
  __state_read "$SDIR"
  seen="$SC_phase"
  # (the agent works again after it stopped)
  [ "$seen" != stopped ] || weigh=1
  [ "$own" = 0 ] || case "$seen" in standby|armed|stopped) weigh=1 ;; esac
  if [ "$seen" = standby ] || [ "$seen" = armed ] || [ "$seen" = stopped ]; then
    # Built only where it is used: when this call may arm, or armed.
    [ "$sub" = 0 ] && { [ "$seen" = armed ] || [ "$completion" = 1 ] || [ "$weigh" = 1 ]; } && __cheap_obs
    [ "$sub" = 0 ] && [ "$seen" = armed ] && [ -n "$OBS" ] && [ "$OBS" != "$SC_cheap_obs" ] && changed=1
  fi
  if [ "$completion" = 1 ] || [ "$changed" = 1 ] || [ "$weigh" = 1 ]; then
    __get_cur
    acc=''
    [ -x "$__HELPER_PATH" ] && acc="$("$__HELPER_PATH" accounts 2>/dev/null)"
    [ -n "$hist" ] || [ ! -r "$SC_progress" ] || hist="$(__hist_path)"
    # no progress file, or its project is unknown: the cwd's
    case "$hist" in ''|/dev/null) hist="$(__hist_of "$CWD")" ;; esac
    case "$CUR" in error:*|'') budget='unknown -' ;; *) budget="$(__budget_units "$hist" "$CUR" "$acc")" ;; esac
    n="${budget%% *}" bwin="${budget#* }"
    case "$n" in ''|*[!0-9]*) n='' ;; esac
    key='' r5='' r7=''
    case "$CUR" in error:*|'') ;; *) read -r _ key _ r5 _ r7 _ _ _ tol _ <<< "$CUR" ;; esac
    backend="$(__mux_backend)"
    # Arming needs SMART_COMPACT_MIN_CONTEXT, asked before the lock (no transcript read under it) and only
    # when the budget would arm. A context that shrank does not cancel armed.
    ready=1
    if [ "$seen" = standby ] && [ -n "$n" ] && [ "$n" -le "$SMART_COMPACT_ARM_UNITS" ] && [ -n "$backend" ]; then
      __context_ready "$TPATH" || ready=0
    fi
    __lock "$LOCK" || return 0
    __state_read "$SDIR"
    if [ "$SC_phase" = standby ] && [ "$seen" = standby ] && __planned_owns; then
      # The skip: no arming while it holds; once the account or windows changed it is dropped.
      if [ "$SC_skip" = 1 ] && ! __skip_holds "$key" "$r5" "$r7" "$tol"; then __skip_clear; fi
      if [ "$SC_suppress" = 1 ] && ! __stored_suppress_holds; then
        __suppress_clear
      fi
      if [ "$SC_suppress" = 0 ] && [ "$SC_skip" = 0 ] && [ -n "$n" ] && [ "$n" -le "$SMART_COMPACT_ARM_UNITS" ] && [ -n "$backend" ] && [ "$ready" = 1 ]; then
        __phase_set armed
        SC_armed_key="$key" SC_armed_win="$bwin"
        if [ "$bwin" = 7d ]; then SC_armed_resets="$r7"; else SC_armed_resets="$r5"; fi
        [ "$sub" = 0 ] && SC_cheap_obs="$OBS"
        kind=pause
      fi
      [ "$sub" = 1 ] && [ -n "$kind" ] && SC_pending_inject="$kind"
      __state_write "$SDIR"
    elif [[ "$seen:$SC_phase" =~ ^(armed:armed|stopped:stopped|stopped:armed)$ ]] && __planned_owns; then
      # A turn that ends without the marker stays in armed, so the agent is told again to stop, but not in the turn of
      # the user's `!` command: the marker it would then write brings a compact while they are there.
      if [ "$SC_phase" = stopped ]; then
        if __woken_turn; then again=1; fi
        __phase_set armed
      fi
      if [ -z "$backend" ] || { [ -n "$n" ] && [ "$n" -gt "$SMART_COMPACT_CANCEL_UNITS" ]; }; then
        __phase_set standby
        kind=cancel
      else
        if [ -n "$n" ] && [ "$n" -le "$SMART_COMPACT_ARM_UNITS" ]; then
          # Still armed: follow the account and window the budget is now counted on.
          SC_armed_key="$key" SC_armed_win="$bwin"
          if [ "$bwin" = 7d ]; then SC_armed_resets="$r7"; else SC_armed_resets="$r5"; fi
          [ "$completion" = 0 ] || again=1
        fi
        [ "$again" = 0 ] || kind=pause
      fi
      [ "$sub" = 0 ] && [ -n "$OBS" ] && SC_cheap_obs="$OBS"
      [ "$sub" = 1 ] && [ -n "$kind" ] && SC_pending_inject="$kind"
      __state_write "$SDIR"
    fi
    if [ "$own" = 1 ] && [ "$SC_phase" = armed ] && __planned_owns; then tell=1; fi
    __unlock
  fi
  if [ "$sub" = 1 ]; then
    [ "$tell" = 0 ] || __emit_context PostToolUse "$SMART_COMPACT_SUBAGENT_PAUSE_TEXT"
    return 0
  fi
  case "$kind" in
    pause) text="$SMART_COMPACT_PAUSE_TEXT" ;;
    cancel) text="$SMART_COMPACT_CANCEL_TEXT" ;;
    *) text="$PEND" ;;
  esac
  [ -n "$text" ] && __emit_context PostToolUse "$text"
  return 0
}

# ---- Stop and Notification ----

# __trim <text>: without leading and trailing whitespace.
__trim() {
  local t="$1"
  t="${t#"${t%%[![:space:]]*}"}"
  printf '%s' "${t%"${t##*[![:space:]]}"}"
}

# The agent stopped with the marker last and nothing in the background: armed -> stopped (or paused with the pause
# flag). From stopped, a turn that a message started needs no marker (a tool call that worked would have left stopped).
# Any other stop that does not meet this takes stopped back to armed.
# With the marker, a cancel not heard of yet sends the agent on in the same turn, whatever runs in the background. It is
# taken off the state first, so this happens once (other plugins' Stop hooks set stop_hook_active too).
# marker_up is when the agent last stopped as it was told, empty once a turn ends otherwise (__skip_at_work).
__on_stop() {
  local last quiet=0 ok=0 told=0 up='' write=0
  last="$(__hook_field last_assistant_message | awk 'NF { l = $0 } END { print l }')"
  [ "$(__trim "$last")" = "$SMART_COMPACT_MARKER" ] || last=''
  [ "$(__trim "$(__hook_field background_tasks)")" = '[]' ] && [ "$(__trim "$(__hook_field session_crons)")" = '[]' ] && quiet=1
  [ -n "$last" ] && [ "$quiet" = 1 ] && ok=1
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if [ -n "$last" ] && [ "$SC_phase:$SC_pending_inject" = standby:cancel ]; then
    SC_pending_inject=''
    ! __state_write "$SDIR" || told=1
    __unlock
    [ "$told" = 0 ] || __emit_context Stop "$SMART_COMPACT_CANCEL_TEXT"
    return 0
  fi
  if [ "$SC_phase:$quiet" = stopped:1 ] && __woken_turn; then ok=1; fi
  if __planned_owns; then
    case "$SC_phase:$ok" in
      armed:1|stopped:1)
        if [ "$SC_pause" = 1 ]; then __phase_set paused; else __phase_set stopped; fi
        write=1 ;;
      stopped:0) __phase_set armed; write=1 ;;
    esac
    case "$SC_phase" in armed|stopped|paused) [ -z "$last" ] || up="$(__uptime)" ;; esac
  fi
  if [ "$SC_marker_up" != "$up" ]; then SC_marker_up="$up" write=1; fi
  [ "$write" = 0 ] || __state_write "$SDIR"
  __unlock
}

# ---- waiting for the user in tmux's copy mode (story 4) ----
# A follower's calls to tmux and the helper that do not answer in this long end the follower (its box_wait_pid is
# cleared, so the phase it held times out as usual). A call that outlives its SIGTERM is killed this much later.
SMART_COMPACT_FOLLOWER_TMUX_SEC="${SMART_COMPACT_FOLLOWER_TMUX_SEC:-10}"
SMART_COMPACT_FOLLOWER_HELPER_SEC="${SMART_COMPACT_FOLLOWER_HELPER_SEC:-60}"
SMART_COMPACT_FOLLOWER_KILL_SEC="${SMART_COMPACT_FOLLOWER_KILL_SEC:-2}"

# __planned_ask <helper args...>: the helper; in a follower (PLANNED_FOLLOWER=1) with a time limit.
__planned_ask() {
  if [ "${PLANNED_FOLLOWER:-0}" = 1 ]; then __planned_timed "$SMART_COMPACT_FOLLOWER_HELPER_SEC" "$__HELPER_PATH" "$@"
  else "$__HELPER_PATH" "$@"; fi
}

# __planned_timed <seconds> <command...>: the command, given up after <seconds> (SIGTERM, then SIGKILL
# SMART_COMPACT_FOLLOWER_KILL_SEC later); then the follower is told to end (SIGTERM to PLANNED_FOLLOWER_PID,
# __planned_follower_stuck), since a later call would hang the same way.
__planned_timed() {
  local sec="$1" rc
  shift
  timeout -k "$SMART_COMPACT_FOLLOWER_KILL_SEC" "$sec" "$@"; rc=$?
  if [ "$rc" = 124 ] || [ "$rc" = 137 ]; then
    echo "smart-compact: $1 did not answer in $sec s; the follower gives up" >&2
    kill -TERM "${PLANNED_FOLLOWER_PID:-0}" 2>/dev/null
  fi
  return "$rc"
}

# __planned_look <backend words...>: the box as __mux_inputbox_state reads it, copy mode left once the user was idle
# in it (timer in SDIR), or `copy` while the user is still in copy-mode or view-mode, or while a nudge's sender is
# still at work on this session (__round_nudge_sending).
__planned_look() {
  local box again rc
  # (its /compact and ours would compact twice)
  if __round_nudge_sending "$SDIR"; then
    echo "smart-compact: a nudge is sending into this session; waiting for it to finish" >&2
    printf copy; return 0
  fi
  for again in 0 1; do
    box="$(BOX_LEAVE_COPY_MODE=idle BOX_COPY_MODE_DIR="$SDIR" __mux_inputbox_state "$@")"
    [ "$box" = unsure ] || break
    # (2: copy mode was left right after that look: look once more)
    BOX_LEAVE_COPY_MODE=idle BOX_COPY_MODE_DIR="$SDIR" __box_copy_waiting "$@"; rc=$?
    [ "$rc" != 0 ] || { box=copy; break; }
    [ "$rc" = 2 ] || break
  done
  printf '%s' "$box"
}

# __planned_follower_owns: on SC_* read under the lock, true outside a follower, and in one only while the phase is
# still the one it started to wait in (the same phase_at) with it as box_wait_pid.
__planned_follower_owns() {
  [ -n "${PLANNED_FOLLOW_AT:-}" ] || return 0
  [ "$SC_box_wait_pid" = "$BASHPID" ] && [ "$SC_phase_at" = "$PLANNED_FOLLOW_AT" ]
}

# idle_prompt while stopped: /compact, or 繼續 when the budget has room again. The box is checked last,
# right before the lock, so nothing slow sits between the check and the keys. A user reading the pane in
# tmux's copy mode is waited for by a follower (__planned_copy_follow).
__on_notification() {
  local backend rc
  local -a bw
  [ "$(__hook_field notification_type)" = idle_prompt ] || return 0
  __state_read "$SDIR"
  [ "$SC_phase" = stopped ] && __planned_owns || return 0
  backend="$(__mux_backend)"
  if [ -z "$backend" ]; then
    __planned_takeover stopped || true
    return 0
  fi
  read -r -a bw <<< "$backend"
  __planned_idle_go "${bw[@]}"; rc=$?
  [ "$rc" = 3 ] || return 0
  __planned_copy_follow stopped go "${bw[@]}"
}

# __planned_idle_go <backend words...>: the budget, then the box, then /compact or 繼續 (or paused, or a
# takeover). rc 3, with nothing changed: the user is in tmux's copy mode and not idle in it for
# SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC yet (once idle, the look leaves it).
__planned_idle_go() {
  local box acc='' budget n next text
  local -a PLANNED_BW=("$@")
  __get_cur
  [ -x "$__HELPER_PATH" ] && acc="$(__planned_ask accounts 2>/dev/null)"
  n=''
  case "$CUR" in
    error:*|'') ;;
    *) budget="$(__budget_units "$(__hist_path)" "$CUR" "$acc")"; n="${budget%% *}" ;;
  esac
  case "$n" in ''|*[!0-9]*) n='' ;; esac
  box="$(__planned_look "$@")"
  case "$box" in
    copy) return 3 ;;
    empty|placeholder) ;;
    draft|queued) __planned_pause stopped || true; return 0 ;;
    *) __planned_takeover stopped 1 || true; return 0 ;;
  esac
  if [ -n "$n" ] && [ "$n" -gt "$SMART_COMPACT_CANCEL_UNITS" ]; then
    next=continuing text="$SMART_COMPACT_CONTINUE_TEXT"
  else
    next=to-compact text="/compact $SMART_COMPACT_PLANNED_COMPACT_TEXT"
  fi
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  # A check that answered empty/placeholder resets inputbox_fail in this write
  # whatever the re-read finds.
  SC_inputbox_fail=0
  # The timeout is applied again: stopped may have run out since __ttl_step, and then other sessions read
  # it as standby and may nudge it, so our own /compact would compact twice. This re-read is also what
  # keeps the forced flow's queued or a pause from meeting our keys.
  __phase_ttl_check "$(date +%s)" || true
  if [ "$SC_phase" != stopped ] || ! __planned_owns || ! __planned_follower_owns; then
    __state_write "$SDIR"
    __unlock
    return 0
  fi
  # (leaving stopped also ends a follower's wait: box_wait_pid back to 0, __phase_set)
  __phase_set "$next"
  __state_write "$SDIR"
  __unlock
  PLANNED_FOLLOW_AT='' PLANNED_CR_TEXT="$text" PLANNED_CR_PHASE="$next"
  BOX_BEFORE_CR=__planned_before_cr PLANNED_CR_NEXT='' BOX_ON_PAUSE=__planned_box_pause __mux_send "$@" "$text" || true
}

# __planned_cont_go <backend words...>: PostCompact's last look before 繼續, in its follower once copy mode is
# over: 繼續 on an empty box (continuing stamped anew, its seconds start again), a takeover as PostCompact's own
# look does otherwise. rc 3, with nothing changed: still in copy mode.
__planned_cont_go() {
  local box
  local -a PLANNED_BW=("$@")
  box="$(__planned_look "$@")"
  case "$box" in
    copy) return 3 ;;
    empty|placeholder) ;;
    draft|queued) __planned_takeover continuing || true; return 0 ;;
    *) __planned_takeover continuing 1 || true; return 0 ;;
  esac
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if [ "$SC_phase" = continuing ] && __planned_owns && __planned_follower_owns; then
    SC_box_wait_pid=0 SC_box_wait_start=0 SC_phase_at="$(date +%s)" SC_inputbox_fail=0
    __state_write "$SDIR"
    PLANNED_FOLLOW_AT='' PLANNED_CR_TEXT="$SMART_COMPACT_CONTINUE_TEXT" PLANNED_CR_PHASE=continuing
    BOX_AFTER_TYPE=__unlock BOX_BEFORE_CR=__planned_before_cr PLANNED_CR_NEXT=__planned_relock_continuing \
      BOX_ON_PAUSE=__planned_box_pause __mux_send "$@" "$SMART_COMPACT_CONTINUE_TEXT" || true
  fi
  __unlock
}

# __planned_before_cr: the planned flow's BOX_BEFORE_CR. Copy mode entered after the text (PLANNED_CR_TEXT, typed for
# PLANNED_CR_PHASE) went in would take the CR, so no CR now (1): the wait for the user goes to a follower (a follower
# waits itself), which checks the flow, the box and the text again before its CR (__planned_cr_go). Else
# PLANNED_CR_NEXT, when set. PLANNED_BW: the backend.
__planned_before_cr() {
  if [ "${PLANNED_BW[0]:-}" = tmux ] && __box_in_copy_mode "${PLANNED_BW[1]}" "${PLANNED_BW[2]}"; then
    echo "smart-compact: copy mode came after the text was typed; the CR waits for the user" >&2
    if [ "${PLANNED_FOLLOWER:-0}" = 1 ]; then
      __planned_cr_wait_here "${PLANNED_BW[@]}"
    else
      __planned_copy_follow "$PLANNED_CR_PHASE" cr "${PLANNED_BW[@]}"
    fi
    return 1
  fi
  [ -z "${PLANNED_CR_NEXT:-}" ] || "$PLANNED_CR_NEXT"
}

# __planned_cr_wait_here <backend words...>: a follower that typed the text waits for copy mode to end itself: its pid in
# box_wait_pid (while the phase is still this flow's PLANNED_CR_PHASE and nobody else waits), then the follower's loop.
# A flow that moved on already only gets the typed text cleared (__planned_cr_cleanup).
__planned_cr_wait_here() {
  local got=0
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if [ "$SC_phase" = "$PLANNED_CR_PHASE" ] && __planned_owns \
     && { [ "$SC_box_wait_pid" = 0 ] || [ "$SC_box_wait_pid" = "$BASHPID" ] || ! __pid_alive "$SC_box_wait_pid" "${SC_box_wait_start:-0}"; }; then
    SC_box_wait_pid=$BASHPID SC_box_wait_start="$(__proc_start "$BASHPID")"
    ! __state_write "$SDIR" || got=1
  fi
  PLANNED_FOLLOW_AT="$SC_phase_at"
  __unlock
  if [ "$got" != 1 ]; then
    echo "smart-compact: the CR could not wait for copy mode (the flow moved on, or the state could not take it); no CR" >&2
    __planned_cr_cleanup "$@"
    return 0
  fi
  __planned_follow_loop "$PLANNED_CR_PHASE" cr "$@"
}

# __planned_box_exact <backend words...>: one look (the caller holds the lock and sends the CR right after): 0 when the
# pane is in no mode and the box holds exactly PLANNED_CR_TEXT (spaces and newlines aside, as __box_shows compares),
# shown whole (no `↑`/`↓ N more`, no paste placeholder). Else 1, with PLANNED_BOX_STATE: copy (copy mode again),
# overflow (a box not shown whole), or the box's state (a text other than the typed one reads as draft).
__planned_box_exact() {
  local r more pasted rows want
  PLANNED_BOX_STATE=copy
  ! __box_in_copy_mode "$2" "$3" || return 1
  PLANNED_BOX_STATE="$(__mux_inputbox_state "$@")"
  # (copy mode entered again between the two queries reads as unsure: it is waited for, not taken as unreadable)
  if [ "$PLANNED_BOX_STATE" = unsure ] && __box_in_copy_mode "$2" "$3"; then PLANNED_BOX_STATE=copy; return 1; fi
  # (the text alone reads as a draft; a box drawn without the cursor after it can read as a placeholder)
  case "$PLANNED_BOX_STATE" in draft|placeholder) ;; *) return 1 ;; esac
  r="$(__mux_box_read "$2" "$3")" || { PLANNED_BOX_STATE=unsure; return 1; }
  read -r _ more pasted _ <<< "${r%%$'\n'*}"
  [ "$more" = 0 ] && [ "$pasted" = 0 ] || { PLANNED_BOX_STATE=overflow; return 1; }
  case "$r" in *$'\n'*) rows="${r#*$'\n'}" ;; *) rows='' ;; esac
  want="$(printf '%s' "$PLANNED_CR_TEXT" | LC_ALL=C tr -d ' \t\r\n')"
  [ "$(printf '%s' "$rows" | LC_ALL=C tr -d ' \t\r\n')" = "$want" ] || { PLANNED_BOX_STATE=draft; return 1; }
}

# __planned_cr_go <backend words...>: the CR of PLANNED_CR_TEXT once copy mode is over, only when the flow is still the
# one that typed it (phase, phase_at, box_wait_pid this follower) and the box holds exactly that text, both checked
# under the lock right before the CR (__planned_box_exact), with phase_at stamped anew. Otherwise no CR: a flow that
# moved on gets the text cleared (__planned_cr_cleanup); one still waiting for it takes over (a box that cannot be read,
# or is not shown whole, with inputbox_fail). rc 3: copy mode again.
__planned_cr_go() {
  local own=0
  [ "$(__planned_look "$@")" != copy ] || return 3
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  [ "$SC_phase" = "$PLANNED_CR_PHASE" ] && __planned_owns && __planned_follower_owns && own=1
  if [ "$own" = 1 ] && __planned_box_exact "$@"; then
    SC_box_wait_pid=0 SC_box_wait_start=0 SC_phase_at="$(date +%s)"
    __state_write "$SDIR"
    __mux_cr "$@"
    __unlock
    echo "smart-compact: copy mode over, the text still in the box: CR sent" >&2
    return 0
  fi
  __unlock
  if [ "$own" = 0 ]; then
    echo "smart-compact: copy mode over, but the flow moved on: no CR" >&2
    __planned_cr_cleanup "$@"
    return 0
  fi
  [ "$PLANNED_BOX_STATE" != copy ] || return 3
  echo "smart-compact: copy mode over, but the box is not the typed text alone ($PLANNED_BOX_STATE): no CR" >&2
  case "$PLANNED_BOX_STATE" in
    empty|placeholder|draft|queued) __planned_takeover "$PLANNED_CR_PHASE" || true ;;
    *) __planned_takeover "$PLANNED_CR_PHASE" 1 || true ;;
  esac
}

# __planned_cr_cleanup <backend words...>: the typed text (PLANNED_CR_TEXT) of a flow that moved on is cleared, so the
# user's next Enter does not send it. First copy mode has to be over (looked at every SMART_COMPACT_SEND_POLL_SEC, up to
# SMART_COMPACT_SEND_COPY_MODE_MAX_SEC, then left with a note). Then, as __send_clear_text does: Ctrl+E Ctrl+U (one
# screen row each), looked at again, and on only while what is left is the start of the text, 20 times at most. Each
# key goes out under the state lock, only while no other flow types or waits at the box (to-compact, continuing,
# queued, stopping, or someone else's live box_wait_pid), the box is shown whole, and at the first one it holds exactly
# the text.
__planned_cr_cleanup() {
  local end i r more pasted rows st text want why='' last=''
  end=$(( $(date +%s) + SMART_COMPACT_SEND_COPY_MODE_MAX_SEC ))
  want="$(printf '%s' "$PLANNED_CR_TEXT" | LC_ALL=C tr -d ' \t\r\n')"
  i=0
  while [ "$i" -lt 20 ]; do
    while __box_in_copy_mode "$2" "$3"; do
      __proc_claude_alive || return 0
      if [ "$(date +%s)" -ge "$end" ]; then
        echo "smart-compact: copy mode lasted past ${SMART_COMPACT_SEND_COPY_MODE_MAX_SEC} s, so the box was not cleared; it may still hold: $PLANNED_CR_TEXT" >&2
        echo "smart-compact: Enter would send it (/compact compacts the conversation, 繼續 makes the agent go on); clear it if that is not wanted" >&2
        return 0
      fi
      sleep "$SMART_COMPACT_SEND_POLL_SEC"
    done
    __lock "$LOCK" || return 0
    __state_read "$SDIR"
    case "$SC_phase" in to-compact|continuing|queued|stopping) why="another flow is at the box ($SC_phase)" ;; esac
    if [ "${SC_box_wait_pid:-0}" != 0 ] && [ "$SC_box_wait_pid" != "$BASHPID" ] && __pid_alive "$SC_box_wait_pid" "${SC_box_wait_start:-0}"; then
      why="another process waits for the box"
    fi
    if [ -n "$why" ]; then __unlock; echo "smart-compact: $why; the typed text may still be in the box" >&2; return 0; fi
    # (copy mode again since the look above: wait for it once more)
    if __box_in_copy_mode "$2" "$3"; then __unlock; continue; fi
    # (as __send_look: a message queued above the box does not make the box unreadable)
    st="$(BOX_QUEUED_OK=1 __mux_inputbox_state "$@")"
    case "$st" in
      empty|placeholder|draft) ;;
      *) __unlock; echo "smart-compact: the box cannot be read ($st); it may still hold: $PLANNED_CR_TEXT" >&2; return 0 ;;
    esac
    r="$(__mux_box_read "$2" "$3")" || { __unlock; [ "$st" = empty ] || echo "smart-compact: the box cannot be read; it may still hold: $PLANNED_CR_TEXT" >&2; return 0; }
    read -r _ more pasted _ <<< "${r%%$'\n'*}"
    case "$r" in *$'\n'*) rows="${r#*$'\n'}" ;; *) rows='' ;; esac
    text="$(printf '%s' "$rows" | LC_ALL=C tr -d ' \t\r\n')"
    # (a box not shown whole says nothing of the rows it hides, placeholder or not)
    if [ -n "$text" ] && { [ "$more" != 0 ] || [ "$pasted" != 0 ]; }; then
      __unlock; echo "smart-compact: the box is not shown whole; it may still hold: $PLANNED_CR_TEXT" >&2; return 0
    fi
    # (a placeholder is no empty box: the text alone with the cursor at its start reads as one, so its rows are
    # compared as a draft's. A suggestion of Claude Code's that is not the start of the text, or one the last key did
    # not change, is an empty box)
    if [ "$st" = empty ] || [ -z "$text" ] \
       || { [ "$st" = placeholder ] && { [ "${want#"$text"}" = "$want" ] || { [ "$i" -gt 0 ] && [ "$text" = "$last" ]; }; }; }; then
      __unlock; [ "$i" = 0 ] || echo "smart-compact: the typed text left in the box was cleared" >&2; return 0
    fi
    # (the first key only on the text itself; then only while what is left is its start)
    if { [ "$i" = 0 ] && [ "$text" != "$want" ]; } || [ "${want#"$text"}" = "$want" ]; then
      __unlock
      if [ "$i" = 0 ]; then echo "smart-compact: the box holds other text than the typed one; nothing cleared" >&2
      else
        echo "smart-compact: stopped clearing: what is left is not the start of the typed text; the box may still hold: $(printf '%s' "$rows" | tr '\n' ' ')" >&2
        echo "smart-compact: Enter would send what the box holds now; clear it if that is not wanted" >&2
      fi
      return 0
    fi
    last="$text"
    __mux_key "$@" C-e C-u || { __unlock; return 0; }
    __unlock
    i=$((i + 1))
    sleep "$SMART_COMPACT_SEND_POLL_SEC"
  done
  echo "smart-compact: the typed text could not be cleared in 20 tries; it may still be in the box" >&2
}

# __planned_copy_follow <phase> <go|cr> <backend words...>: a follower waits for the user in copy mode, its pid in
# box_wait_pid so the phase does not time out meanwhile (__phase_expired): `go` does what the hook would have once
# copy mode is over (stopped, continuing), `cr` sends the CR of the text typed for that phase (__planned_cr_go). One
# that cannot be recorded is a takeover, as an unreadable box is; a live follower already there goes on waiting alone.
__planned_copy_follow() {
  local ph="$1" act="$2" fpid got=0 why moved=0
  shift 2
  fpid="$(__planned_spawn_copy_wait "$ph" "$act" "$@")"
  if [ -n "$fpid" ] && __lock "$LOCK"; then
    __state_read "$SDIR"
    if __phase_ttl_check "$(date +%s)"; then
      __state_write "$SDIR"; moved=1
    elif [ "$SC_phase" != "$ph" ] || ! __planned_owns; then
      moved=1
    else
      # (this process's own pid: its wait for the box to show the text was over)
      __box_wait_mark 1 "$fpid" "$SDIR" "$BASHPID"
      case $? in 0) got=1 ;; 1) got=2 ;; esac
    fi
    __unlock
  fi
  [ "$got" = 1 ] && return 0
  # (a CR follower stays when its flow moved on or could not record it: it clears the typed text, __planned_cr_cleanup)
  if [ "$got" = 2 ]; then why="another follower already waits"
  elif [ "$moved" = 1 ]; then why="the flow moved on before it was recorded"
  else why="the state could not take it"; fi
  if [ "$act" = cr ] && [ -n "$fpid" ]; then
    echo "smart-compact: copy mode follower $fpid not recorded ($why); it only clears the typed text" >> "$SDIR/smart-compact-restore.log" 2>/dev/null
    [ "$moved" = 1 ] || [ "$got" = 2 ] || __planned_takeover "$ph" 1 || true
    return 0
  fi
  if [ -n "$fpid" ]; then
    echo "smart-compact: copy mode follower $fpid ended by its hook: $why" >> "$SDIR/smart-compact-restore.log" 2>/dev/null
    kill -USR1 "$fpid" 2>/dev/null
  fi
  if [ "$got" = 2 ] || [ "$moved" = 1 ]; then return 0; fi
  echo "smart-compact: the input box is in copy mode, but no follower could wait for it; taking over" >&2
  __planned_takeover "$ph" 1 || true
}

# __planned_spawn_copy_wait <phase> <go|cr> <backend words...>: __planned_copy_wait in a process group of its own that
# ignores SIGHUP and does not hold the hook's stdout, so the hook ends at once (as the forced flow's followers). Prints
# its pid. SIGUSR1 (its hook could not record it) ends it quietly.
__planned_spawn_copy_wait() {
  local cpid cstart
  PLANNED_FLOW_PID=$$
  cpid="$(__proc_claude_pid)"
  cstart="$([ -n "$cpid" ] && __proc_start "$cpid")"
  ( set -m
    ( trap - EXIT; trap '' HUP; __RC_FILE=''; PLANNED_FOLLOWER=1 PLANNED_FOLLOWER_PID=$BASHPID
      trap __planned_follower_stuck TERM
      trap 'builtin exit 0' USR1
      SC_CLAUDE_PID="$cpid" SC_CLAUDE_START="$cstart"
      echo "smart-compact: copy mode follower started (pid $BASHPID)" >&2
      __planned_copy_wait "$@"; echo "smart-compact: copy mode follower done" >&2 ) \
      </dev/null >>"$SDIR/smart-compact-restore.log" 2>&1 &
    printf '%s' "$!" ) </dev/null 2>/dev/null
}

# __planned_follower_stuck: the follower's SIGTERM (a call that did not answer, __planned_timed). A lock it holds then
# (a key typed under it) is let go first, else taking it again here would wait for itself forever; then its
# box_wait_pid back to 0, so the phase it held times out as usual.
__planned_follower_stuck() {
  trap '' TERM
  __unlock
  if __lock "$LOCK"; then
    __state_read "$SDIR"
    __box_wait_mark 0 "$PLANNED_FOLLOWER_PID" "$SDIR"
    __unlock
  fi
  echo "smart-compact: copy mode follower ended (a call did not answer), nothing more typed" >&2
  echo "smart-compact: copy mode follower done" >&2
  builtin exit 0
}

# __planned_copy_wait <phase> <go|cr> <backend words...>: the follower. Its tmux calls have a time limit. It waits
# for the hook to end, then for copy mode (__planned_follow_loop).
__planned_copy_wait() {
  local ph="$1" act="$2" end
  shift 2
  tmux() { __planned_timed "$SMART_COMPACT_FOLLOWER_TMUX_SEC" tmux "$@"; }
  end=$(( $(date +%s) + 10 ))
  while kill -0 "$PLANNED_FLOW_PID" 2>/dev/null && [ "$(date +%s)" -lt "$end" ]; do sleep 0.05; done
  __state_read "$SDIR"
  PLANNED_FOLLOW_AT="$SC_phase_at"
  __planned_follow_loop "$ph" "$act" "$@"
}

# __planned_follow_loop <phase> <go|cr> <backend words...>: asks tmux every 0.05 s whether the pane is still in copy
# mode (a look at its mode only), and every SMART_COMPACT_BOX_POLL_SEC runs the idle check (which leaves copy mode
# once the user was idle long enough). Out of copy mode: `go` does what the hook would have (__planned_idle_go in
# stopped, __planned_cont_go in continuing) with the usage asked anew, `cr` the CR (__planned_cr_go). It lets go once
# the phase is not the one it started to wait in (same phase_at, PLANNED_FOLLOW_AT) with it as box_wait_pid, or
# claude is gone; its box_wait_pid back to 0 at the end.
__planned_follow_loop() {
  local ph="$1" act="$2" me=$BASHPID next rc poll
  shift 2
  poll="$(__sec_us "$SMART_COMPACT_BOX_POLL_SEC")"
  next=$(( ${EPOCHREALTIME/./} + poll ))
  while :; do
    __state_read "$SDIR"
    if [ "$SC_phase" != "$ph" ] || ! __planned_owns || ! __planned_follower_owns; then
      echo "smart-compact: the flow moved on, nothing typed" >&2
      [ "$act" != cr ] || __planned_cr_cleanup "$@"
      break
    fi
    __proc_claude_alive || { echo "smart-compact: claude is gone, nothing typed" >&2; break; }
    # (a nudge's sender still at work on this pane: nothing typed until it is done, then the box is looked at anew)
    if __round_nudge_sending "$SDIR"; then sleep "$SMART_COMPACT_BOX_POLL_SEC"; continue; fi
    if [ "$1" = tmux ] && __box_in_copy_mode "$2" "$3" && [ "${EPOCHREALTIME/./}" -lt "$next" ]; then sleep 0.05; continue; fi
    next=$(( ${EPOCHREALTIME/./} + poll ))
    BOX_LEAVE_COPY_MODE=idle BOX_COPY_MODE_DIR="$SDIR" __box_copy_waiting "$@"
    [ "$?" != 0 ] || continue
    # (the usage may have changed while the user read: asked again)
    CUR='' CUR_ASKED=0
    if [ "$act" = cr ]; then __planned_cr_go "$@"
    elif [ "$ph" = stopped ]; then __planned_idle_go "$@"
    else __planned_cont_go "$@"; fi
    rc=$?
    [ "$rc" = 3 ] || break
  done
  if __lock "$LOCK"; then
    __state_read "$SDIR"
    __box_wait_mark 0 "$me" "$SDIR"
    __unlock
  fi
}

# __planned_box_pause <1|0> [<rc of the wait>]: while a key of this flow waits for the box to show its text
# (__box_shows), this process's pid in box_wait_pid, so `smart-compact status` and the statusline say the box
# cannot be read, and to-compact/continuing do not time out (__phase_expired); back to 0 after. Only while the
# phase it typed for is still this flow's. A wait that ends with the text shown (rc 0) stamps phase_at anew,
# so the phase's seconds run from the CR that follows rather than from the typing.
__planned_box_pause() {
  local me=$BASHPID
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if { [ "$SC_phase" = to-compact ] || [ "$SC_phase" = continuing ]; } && __planned_owns; then
    if [ "$1" = 0 ] && [ "${2:-1}" = 0 ]; then
      SC_phase_at="$(date +%s)"
      [ "$SC_box_wait_pid" != "$me" ] || SC_box_wait_pid=0 SC_box_wait_start=0
      __state_write "$SDIR"
    else
      __box_wait_mark "$1" "$me" "$SDIR"
    fi
  fi
  __unlock
}

# __planned_relock_continuing: the lock again, kept for the CR, and 0 while continuing is still this flow's.
__planned_relock_continuing() {
  __lock "$LOCK" || return 1
  __state_read "$SDIR"
  [ "$SC_phase" = continuing ] && __planned_owns
}

# ---- PostCompact: switch account, pass the gate, send 繼續 ----
# Every sleep and helper call runs in the background (__SLEEP_PID), so a signal acts at once.

# A signal while waiting hands the session back (standby with suppress from armed_*: asking the helper
# here would delay the exit). Inside a lock section it is only remembered.
__on_signal() {
  # (also while __gate runs a switch: acted on once it is done, __release_signals -> __cs_leave)
  if [ "$__PLANNED_IN_CS" = 1 ] || [ "${__HOLD_SIGNALS:-0}" = 1 ]; then __PLANNED_SIGNALED=1; return 0; fi
  # From here on a second signal only sets the flag; this path exits anyway.
  __PLANNED_SIGNALED=0 __PLANNED_IN_CS=1
  [ -n "${__SLEEP_PID:-}" ] && kill "$__SLEEP_PID" 2>/dev/null
  # (a signal that lands inside a board critical section must not leave its lock behind)
  __round_unlock
  if __lock "$LOCK"; then
    __state_read "$SDIR"
    if [ "$SC_phase" = waiting ] && __planned_owns; then
      __phase_set standby
      __suppress_from_armed
      __state_write "$SDIR"
    fi
    __unlock
  fi
  __round_list_drop
  __clear_hold_until
  exit 1
}

# __planned_wait_abort: non-zero when the phase is no longer this flow's waiting or claude is gone. Reads
# without the lock (every write is atomic). Also __gate's abort_fn.
__planned_wait_abort() {
  __state_read "$SDIR"
  [ "$SC_phase" = waiting ] && __planned_owns || return 1
  __proc_claude_alive
}

# __pick_switch: __gate in planned mode for the account the `planned` query names; 0 when it switched.
# PC_FAILED is one failed list for the whole PostCompact, shared with its later __gate call.
PC_FAILED=''
__pick_switch() {
  local rc
  [ -x "$__HELPER_PATH" ] || return 1
  __gate __planned_wait_abort '' PC_FAILED planned; rc=$?
  [ "$rc" = 0 ]
}

# Our /compact finished (story 1, steps 8 to 10). Only this flow's own compact is handled here: any
# other compact while a round is on is held by the forced flow's PostCompact.
__on_post_compact() {
  local rc box backend
  local -a bw
  __state_read "$SDIR"
  [ "$SC_phase" = compacting ] && __planned_owns || return 0
  trap __on_signal TERM HUP
  __ON_SIGNALS_RELEASED=__cs_leave   # a signal held during a switch (__HOLD_SIGNALS) is acted on once it is done
  __cs_lock || return 0
  __state_read "$SDIR"
  if [ "$SC_phase" != compacting ] || ! __planned_owns; then __cs_unlock; return 0; fi
  __phase_set waiting
  SC_pc_pid=$$   # the pid `smart-compact unhold` signals (cleared when this waiting ends: standby, or continuing below)
  SC_pc_start="$(__proc_start $$)"; SC_pc_start="${SC_pc_start:-0}"
  __state_write "$SDIR"
  __cs_unlock
  [ -z "${SMART_COMPACT_SPENT:-}" ] || __compact_mark_spent $SMART_COMPACT_SPENT
  __pick_switch || true
  __planned_wait_abort || return 0
  __gate __planned_wait_abort '' PC_FAILED; rc=$?
  [ "$rc" = 4 ] && return 0
  # A round still on holds the follow-up key. The hold takes part in the round, because the sessions it
  # waited for may all have left.
  __round_hold __planned_wait_abort PC_FAILED; rc=$?
  [ "$rc" = 4 ] && return 0

  __planned_wait_abort || return 0
  # The user compacted from paused or after a takeover (user_compact): switched like the flow's own
  # compact, but the user goes on by themselves, so the flow ends here without 繼續. A takeover's suppress
  # stays as it was.
  if [ "$SC_user_compact" = 1 ]; then
    __cs_lock || return 0
    __state_read "$SDIR"
    if [ "$SC_phase" = waiting ] && __planned_owns; then
      __phase_set standby
      [ "$SC_suppress_takeover" = 1 ] || __suppress_clear
      __state_write "$SDIR"
    fi
    __cs_unlock
    return 0
  fi
  backend="$(__mux_backend)"
  if [ -z "$backend" ]; then
    __planned_takeover waiting || true
    return 0
  fi
  read -r -a bw <<< "$backend"
  box="$(__planned_look "${bw[@]}")"
  case "$box" in
    # (copy: the user reads in tmux's copy mode; a follower waits in continuing, below)
    empty|placeholder|copy) ;;
    # (a queued message is sent once the hook is over; 繼續 would pile onto it)
    draft|queued) __planned_takeover waiting || true; return 0 ;;
    *) __planned_takeover waiting 1 || true; return 0 ;;
  esac
  __cs_lock || return 0
  __state_read "$SDIR"
  [ "$box" = copy ] || SC_inputbox_fail=0
  if [ "$SC_phase" != waiting ] || ! __planned_owns; then
    __state_write "$SDIR"
    __cs_unlock
    return 0
  fi
  __phase_set continuing
  SC_pc_pid=0 SC_pc_start=0   # no longer waiting: nothing for `smart-compact unhold` to signal
  __state_write "$SDIR"
  # The lock is released but signals stay deferred through the send, so the
  # text and its CR go out as a unit; a signal meanwhile is replayed after.
  __unlock
  # One more look right before the key.
  [ "$box" = copy ] || box="$(__planned_look "${bw[@]}")"
  case "$box" in
    empty|placeholder) ;;
    # (the hook does not wait for the user: Claude Code would sit in PostCompact meanwhile)
    copy) __cs_leave; __planned_copy_follow continuing go "${bw[@]}"; return 0 ;;
    draft|queued) __cs_leave; __planned_takeover continuing || true; return 0 ;;
    *) __cs_leave; __planned_takeover continuing 1 || true; return 0 ;;
  esac
  # 繼續 is typed and its CR goes out under the lock, each only while `continuing` is still this flow's: a
  # prompt that came since (its UserPromptSubmit took the session over) gets nothing on top of it. The wait
  # for the box to show 繼續 in between holds no lock, so that UserPromptSubmit is not kept waiting.
  __lock "$LOCK" || { __cs_leave; return 0; }
  __state_read "$SDIR"
  if [ "$SC_phase" = continuing ] && __planned_owns; then
    PLANNED_BW=("${bw[@]}") PLANNED_CR_TEXT="$SMART_COMPACT_CONTINUE_TEXT" PLANNED_CR_PHASE=continuing
    BOX_AFTER_TYPE=__unlock BOX_BEFORE_CR=__planned_before_cr PLANNED_CR_NEXT=__planned_relock_continuing \
      BOX_ON_PAUSE=__planned_box_pause __mux_send "${bw[@]}" "$SMART_COMPACT_CONTINUE_TEXT" || true
  fi
  __unlock
  __cs_leave
}

# Sourced (the tests do), this file only defines its functions.
if [ "${BASH_SOURCE[0]}" != "$0" ]; then return 0; fi
__rc_file_setup

INPUT="$(cat)"

EVENT="$(__hook_field hook_event_name)"
SMART_COMPACT_SELF="$(__hook_field session_id)"
TPATH="$(__hook_field transcript_path)"
CWD="$(__hook_field cwd)"
SDIR="$(__session_dir "$TPATH" "$(__hook_field session_id)")"
[ -n "$SDIR" ] || exit 0
LOCK="$SDIR/smart-compact-state.lock"

# Fast path, before any lock: an idle standby with nothing queued and no log.sh in
# sight is the common tool call and costs no helper, cswap, awk or git.
# standby has no timeout, so skipping __ttl_step is safe.
TI=''
if [ "$EVENT" = PostToolUse ]; then
  TI="$(__hook_field tool_input)"
  __state_read "$SDIR"
  if [ "$SC_phase" = standby ] && [ -z "$SC_pending_inject" ]; then
    case "$TI" in *log.sh*) ;; *) exit 0 ;; esac
  fi
fi

__ttl_step
case "$EVENT" in
  SessionStart) __on_session_start ;;
  UserPromptSubmit) __on_prompt ;;
  PreCompact) __on_precompact ;;
  PostToolUse) __on_post_tool_use ;;
  Stop) __on_stop ;;
  Notification) __on_notification ;;
  PostCompact) __on_post_compact ;;
  # (the compact failed: the same switch, with a text that takes the stop request back)
  StopFailure) SMART_COMPACT_CONTINUE_TEXT="$SMART_COMPACT_FAILED_TEXT"; __on_post_compact ;;
esac
exit 0
