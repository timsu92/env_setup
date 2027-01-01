#!/usr/bin/env bash
# The forced switch flow of smart compact (story 2 in docs/smart-compact.md), run by smart-compact.sh,
# with the rate-limit gate: PreToolUse/UserPromptSubmit sleep (never deny) until the active account
# is usable. When the helper names another account and the session runs in tmux, it
# compacts first. UserPromptSubmit/Stop stamp turn_start/turn_stop for the statusline only after the
# gate clears, so waiting never counts toward the turn.
set -u

# Relative to this script (~/.claude/hooks/), so a moved ~/.claude keeps working.
LIB="$(dirname "${BASH_SOURCE[0]}")/../smart-compact-common.sh"
# Sourced (the tests do), a missing library fails the `.` instead of ending the shell that sourced it.
# shellcheck source=../smart-compact-common.sh
[ -r "$LIB" ] || { echo "smart-compact: smart-compact-common.sh not found" >&2; [ "${BASH_SOURCE[0]}" = "$0" ] || return 1; exit 1; }
. "$LIB" || { [ "${BASH_SOURCE[0]}" = "$0" ] || return 1; exit 1; }

# ---- constants and texts only this flow uses (the shared ones are in smart-compact-common.sh) ----
# A look at this session's own box leaves tmux's copy mode once the user is idle in it, and reads unsure until
# then (__mux_inputbox_state); the timer is in this session's directory (BOX_COPY_MODE_DIR, set with SDIR).
BOX_LEAVE_COPY_MODE=idle

# How long the follower looks for a stashed draft that is not back after the PostCompact hook ended, before it
# decides (one back with no stash hint ends the wait at once).
SMART_COMPACT_RESTORE_WAIT_SEC="${SMART_COMPACT_RESTORE_WAIT_SEC:-2}"
SMART_COMPACT_RESTORE_GIVEUP_SEC="${SMART_COMPACT_RESTORE_GIVEUP_SEC:-900}"

# Claude Code puts a blocked prompt back only after its UserPromptSubmit hook ended: how long the
# hold of a foreign compact waits for that before it gives the prompt up with a note.
SMART_COMPACT_PROMPT_HOOK_WAIT_SEC="${SMART_COMPACT_PROMPT_HOOK_WAIT_SEC:-10}"

# No [[STOP_FOR_COMPACT]] marker on purpose: the forced flow's start already turned an armed or
# stopped planned flow into its own queued phase, which a Stop without the marker leaves alone.
SMART_COMPACT_STOP_TEXT='帳號用量已到上限，系統已排定在這個回合結束時壓縮對話並切換帳號。這個工具呼叫或這則訊息處理完就立刻停下，不要再呼叫任何工具，也不要開始新的工作，用一句話說明目前做到哪裡就結束這個回合。背景的 subagent 與 shell 可以繼續跑，不用等它們結束。compact 之後系統會叫你繼續。'
# No space in it: the input box wraps at spaces only and moves a whole stretch between two to the next
# row, so one space can make the box a row taller than a small window shows.
SMART_COMPACT_FORCED_COMPACT_TEXT='用量到上限而中斷。摘要保留做到哪、下一步、等使用者回的問題、在跑的subagent/shell、待接續subagent(名稱/id、停在哪、剩哪些單位)。compact後接著做，要等使用者回答的先不要做，待接續的用SendMessage叫同一個。'
SMART_COMPACT_BLOCK_REASON='帳號用量已到上限，系統先壓縮對話並切換帳號，完成後會自動送出這則 prompt。'

__stamp_turn() {
  [ -n "$SDIR" ] || return 0
  mkdir -p "$SDIR"
  date +%s > "$SDIR/$1"
}

# ---- state ----
# A phase the planned flow owns (or none) reads as FORCED_phase=idle. __forced_write re-reads the whole file
# under the lock before it puts the FORCED_* on top, so what the planned flow wrote meanwhile is kept.

# __forced_read: FORCED_* from the file (idle when it is missing or not this flow's).
__forced_read() {
  FORCED_phase=idle FORCED_phase_at=0 FORCED_stop_pending=0 FORCED_interrupted=0 FORCED_pc_pid='' FORCED_held=0 FORCED_ahead=0 FORCED_box_wait_pid=0 FORCED_box_wait_start=0
  [ -n "$SDIR" ] && [ -r "$STATE_FILE" ] || return 0
  __state_read "$SDIR"
  __forced_owns || return 0
  FORCED_phase="$SC_phase" FORCED_phase_at="$SC_phase_at" FORCED_stop_pending="$SC_stop_pending" FORCED_interrupted="$SC_interrupted"
  [ "$SC_pc_pid" = 0 ] || FORCED_pc_pid="$SC_pc_pid"
  FORCED_held="$SC_held" FORCED_ahead="$SC_ahead" FORCED_box_wait_pid="$SC_box_wait_pid" FORCED_box_wait_start="$SC_box_wait_start"
  return 0
}

# __forced_write: the caller holds LOCK. Idle ends this flow's phase only when the file still says it is
# this flow's; a phase the planned flow owns is left as it is.
__forced_write() {
  [ -n "$SDIR" ] || return 1
  __state_read "$SDIR"
  if [ "$FORCED_phase" != idle ]; then
    SC_phase="$FORCED_phase" SC_kind=forced SC_phase_at="$FORCED_phase_at"
    SC_stop_pending="$FORCED_stop_pending" SC_interrupted="$FORCED_interrupted" SC_pc_pid="${FORCED_pc_pid:-0}" SC_held="$FORCED_held" SC_ahead="$FORCED_ahead"
    SC_box_wait_pid="$FORCED_box_wait_pid" SC_box_wait_start="$FORCED_box_wait_start"
  elif [ "$SC_kind" = forced ]; then
    # (the skip is not this flow's: it stays)
    SC_phase=standby SC_kind='' SC_phase_at="$FORCED_phase_at"
    SC_stop_pending=0 SC_interrupted=0 SC_pc_pid=0 SC_held=0 SC_ahead=0 SC_box_wait_pid=0 SC_box_wait_start=0
  else
    return 0
  fi
  __state_write "$SDIR"
}

# __forced_phase <new>: changes FORCED_* only (the caller writes). Back to idle forgets everything the flow
# carried, the blocked prompt too. held belongs to one `waiting`, ahead to `queued` and box_wait_pid
# to queued and stopping, so any other phase clears them.
__forced_phase() {
  FORCED_phase="$1"
  FORCED_phase_at="$(date +%s)"
  [ "$1" = waiting ] || FORCED_held=0
  [ "$1" = queued ] || FORCED_ahead=0
  case "$1" in queued|stopping) ;; *) FORCED_box_wait_pid=0 FORCED_box_wait_start=0 ;; esac
  if [ "$1" = idle ]; then
    FORCED_stop_pending=0 FORCED_interrupted=0 FORCED_pc_pid=''
    rm -f "$PROMPT_FILE" "$PROMPT_IMAGES_FILE" "$DRAFT_FILE" "$PROMPT_HOOK_FILE" 2>/dev/null
  fi
  return 0
}

# __forced_phase_expired: on FORCED_*, __phase_expired's rule (shared with the statusline).
__forced_phase_expired() {
  __phase_expired forced "$(date +%s)" "$FORCED_phase" "$FORCED_phase_at" "$FORCED_pc_pid" 0 "$FORCED_box_wait_pid" "$FORCED_box_wait_start"
}

# __forced_step: every event but PostToolUse's fast path first lets an expired phase go back to idle. Only
# a phase of this flow can expire, so the lock is taken only for one.
__forced_step() {
  FORCED_phase=idle FORCED_stop_pending=0 FORCED_interrupted=0 FORCED_held=0 FORCED_ahead=0 FORCED_box_wait_pid=0 FORCED_box_wait_start=0
  [ -n "$SDIR" ] && [ -e "$STATE_FILE" ] || return 0
  __forced_read
  [ "$FORCED_phase" != idle ] || return 0
  __lock "$LOCK" || return 0
  __forced_read
  if __forced_phase_expired; then __forced_phase idle; __forced_write; fi
  __unlock
}

# __forced_deliver_stop <event>: the main agent's next tool event or prompt carries the stop request a
# subagent's start left. Delivering it means the main agent was interrupted, so PostCompact sends 繼續.
__forced_deliver_stop() {
  [ "$FORCED_stop_pending" = 1 ] && [ -z "$(__hook_field agent_id)" ] || return 0
  __lock "$LOCK" || return 0
  __forced_read
  if [ "$FORCED_stop_pending" != 1 ]; then __unlock; return 0; fi
  FORCED_stop_pending=0 FORCED_interrupted=1
  __forced_write
  __unlock
  __emit_context "$1" "$SMART_COMPACT_STOP_TEXT"
}

# __forced_prompt_queued: a prompt that finds this flow's phase queued. Its UserPromptSubmit fires at Enter
# while a turn runs, so a message sent after the last look but before /compact went in ahead of it
# unseen: ahead=1, under the lock. A waiting stop request goes out in the same write.
__forced_prompt_queued() {
  local changed=0 emit=0
  [ "$FORCED_phase" = queued ] || { __forced_deliver_stop UserPromptSubmit; return 0; }
  __lock "$LOCK" || return 0
  __forced_read
  if [ "$FORCED_phase" = queued ] && [ "$FORCED_ahead" != 1 ]; then FORCED_ahead=1 changed=1; fi
  if [ "$FORCED_stop_pending" = 1 ] && [ -z "$(__hook_field agent_id)" ]; then FORCED_stop_pending=0 FORCED_interrupted=1 changed=1 emit=1; fi
  [ "$changed" = 0 ] || __forced_write
  __unlock
  [ "$emit" = 0 ] || __emit_context UserPromptSubmit "$SMART_COMPACT_STOP_TEXT"
}

# ---- a draft in the input box ----
# Ctrl+S or the draft's Enter goes out at most once per start, only after this hook won the state lock.

# __forced_draft_plan <backend words...>: __box_look, with a dialog waited out every
# SMART_COMPACT_BOX_POLL_SEC while claude lives. 1: the box cannot be read, or claude is gone.
__forced_draft_plan() {
  local rc
  while :; do
    __box_look "$@"; rc=$?
    [ "$rc" = 2 ] || return "$rc"
    __proc_claude_alive || return 1
    sleep "$SMART_COMPACT_BOX_POLL_SEC"
  done
}

# __forced_draft_write: DRAFT_FILE from BOX_PLAN and the BOX_DRAFT_* (none: no file). A send's draft
# comes back by itself and is not compared; its `mode=send` file only says that the draft was sent.
__forced_draft_write() {
  if [ "$BOX_PLAN" = send ]; then BOX_DRAFT_ROWS='' BOX_DRAFT_READABLE=0 __box_draft_write "$DRAFT_FILE"; return 0; fi
  __box_draft_write "$DRAFT_FILE"
}

# __forced_act <backend words...>: as BOX_PLAN says, types /compact into the empty box, after a Ctrl+S
# (stash), or sends the draft first (send, __send_draft). Non-zero when /compact did not go in, with the
# draft left where the user finds it: 3 when /compact may be in the box without its CR, 5 when the send gave up
# while the user still worked in tmux's copy mode (the caller waits for the box, as on an unreadable one). A send whose
# box is no draft any more looks again: the user may have changed it since the plan. The last look
# right before /compact (before the draft's Enter with a send, whose draft then shows as queued itself)
# notes a message queued since __forced_start looked.
__forced_act() {
  local compact="/compact $SMART_COMPACT_FORCED_COMPACT_TEXT" try rc
  local BOX_BEFORE_SUBMIT="${FORCED_BEFORE_SUBMIT:-__forced_last_look}"
  case "$BOX_PLAN" in
    none) "$BOX_BEFORE_SUBMIT" "$@" || return 2; BOX_ON_PAUSE=__forced_send_pause __mux_send "$@" "$compact" ;;
    stash)
      BOX_ON_PAUSE=__forced_send_pause __box_stash_send "$compact" "$@"; rc=$?
      # (Ctrl+S's wait for an empty box ran out while the user worked in copy mode)
      [ "$rc" != 1 ] || [ "${BOX_COPY_GAVE_UP:-0}" != 1 ] || return 5
      return "$rc" ;;
    send)
      for ((try = 0; ; try++)); do
        "$BOX_BEFORE_SUBMIT" "$@" || return 2
        SEND_DIR="$SDIR" SEND_ON_PAUSE=__forced_send_pause __send_draft "$compact" "$@"; rc=$?
        [ "$rc" = 1 ] || break
        [ "$try" -lt 3 ] || return 1
        __forced_draft_plan "$@" || return 1
        __forced_draft_write
        [ "$BOX_PLAN" = send ] || { __forced_act "$@"; return; }
      done
      case "$rc" in
        0) return 0 ;;
        4) echo "smart-compact: your stashed draft came back into the input box and could not be stashed again; the draft that was sent is back below it" >&2; return 0 ;;
        3) return 3 ;;
        # (given up while the user still worked in copy mode: the draft comes back, the box is waited for)
        2) [ "${SEND_COPY_GAVE_UP:-0}" != 1 ] || return 5; return 1 ;;
        *) return 1 ;;
      esac ;;
    *) return 1 ;;
  esac
}

# __forced_send_pause <1|0>: a send that pauses shows as the flow waiting for a box it cannot read: this
# process's pid in box_wait_pid, back to 0 when it goes on. The follower's own pid is there already.
__forced_send_pause() {
  local me=$BASHPID
  [ "${FORCED_IN_FOLLOWER:-0}" != 1 ] || return 0
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if [ "$SC_kind" = forced ] && { [ "$SC_phase" = queued ] || [ "$SC_phase" = stopping ]; }; then
    __box_wait_mark "$1" "$me" "$SDIR"
  fi
  __unlock
}

# __forced_last_look <backend words...>: FORCED_LATE_QUEUED=1 when the box reads queued right now (unlike BOX_QUEUED_OK).
FORCED_LATE_QUEUED=0
__forced_last_look() {
  FORCED_LATE_QUEUED=0
  [ "$(BOX_QUEUED_OK=0 __mux_inputbox_state "$@")" != queued ] || FORCED_LATE_QUEUED=1
  return 0
}

# __forced_late_ahead: the /compact went in behind a message queued after __forced_start's look: ahead=1 after
# all. Written after the /compact so that the look stays right before it; a Stop in between already
# moved queued on to stopping, which goes back to queued with ahead used up.
__forced_late_ahead() {
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  if [ "$SC_kind" = forced ]; then
    case "$SC_phase" in
      queued) SC_ahead=1; __state_write "$SDIR" ;;
      stopping) SC_phase=queued SC_phase_at="$(date +%s)" SC_ahead=0; __state_write "$SDIR" ;;
    esac
  fi
  __unlock
}

# __forced_start <main|sub|prompt|handback>: starts the flow (queued). 0 when it started here, 2 when another
# hook started it a moment ago, 1 when it cannot start and the caller switches directly. The
# conditions are in docs/smart-compact.md (story 2). The context check comes first, so a context below
# SMART_COMPACT_MIN_CONTEXT leaves a planned phase as it was: with no assistant message since the last
# compact boundary, /compact answers "Not enough messages to compact" and no PostCompact comes.
# A box that cannot be read still starts the flow, but the /compact is left to a follower
# (__forced_spawn_box_wait). A message the user queued does not stop the start either: the /compact queues
# behind it and runs as a slash command of its own, never merged into it (ahead=1).
__forced_start() {
  local kind="$1" backend tmp rc queued=0 unsure=0 fpid n_flags
  local BOX_QUEUED_OK=1
  local -a bw
  local o_phase o_kind o_at o_sup o_skey o_swin o_sres o_pend o_woken o_sp o_int o_pc o_pause
  [ -n "$SDIR" ] || return 1
  __context_ready "$(__hook_field transcript_path)" || return 1
  backend="$(__mux_backend)"
  [ -n "$backend" ] || return 1
  # This unlocked read only filters early; the decision is the locked re-read below.
  __state_read "$SDIR"
  if ! __forced_owns; then
    case "$SC_phase" in standby|armed|stopped|paused) ;; *) return 1 ;; esac
  fi
  read -r -a bw <<< "$backend"
  if ! __forced_draft_plan "${bw[@]}"; then
    __proc_claude_alive || return 1
    unsure=1 BOX_PLAN=none
  fi
  # Claude Code runs no other prompt's UserPromptSubmit hook while this one runs, so a send started from
  # one would wait for the draft's hook forever: it is left to the follower, which starts once this hook
  # is over.
  if [ "$BOX_PLAN" = send ] && { [ "$kind" = prompt ] || [ "$kind" = handback ]; }; then
    unsure=1 BOX_PLAN=none FORCED_FOLLOW_NOW=1
  fi
  [ "$unsure" = 1 ] || [ "$(BOX_QUEUED_OK=0 __mux_inputbox_state "${bw[@]}")" != queued ] || queued=1

  __lock "$LOCK" || return 1
  __state_read "$SDIR"
  if __forced_owns; then __unlock; return 2; fi
  case "$SC_phase" in standby|armed|stopped|paused) ;; *) __unlock; return 1 ;; esac
  o_phase="$SC_phase" o_kind="$SC_kind" o_at="$SC_phase_at" o_pend="$SC_pending_inject" o_woken="$SC_woken"
  o_pause="$SC_pause"
  o_sup="$SC_suppress" o_skey="$SC_suppress_key" o_swin="$SC_suppress_win" o_sres="$SC_suppress_resets"
  o_sp="$SC_stop_pending" o_int="$SC_interrupted" o_pc="$SC_pc_pid"
  SC_kind=forced
  __phase_set queued
  SC_stop_pending=0 SC_interrupted=0 SC_pc_pid=0 SC_ahead="$queued" SC_box_wait_pid=0 SC_box_wait_start=0
  # (this flow's pid holds the place until the follower's is in: a flow killed meanwhile leaves a phase
  # that times out)
  [ "$unsure" = 0 ] || SC_box_wait_pid=$$ SC_box_wait_start="$(__proc_start $$)"
  case "$o_phase" in
    armed|stopped|paused)
      # Leaving paused uses the pause flag up (__phase_set); one carried in armed or stopped stays for the
      # next planned switch.
      __suppress_from_armed ;;
  esac
  case "$kind" in
    main|handback) SC_interrupted=1 ;;
    sub)
      SC_stop_pending=1
      # armed or stopped: the planned flow asked the agents to stop, so a subagent may be waiting for the main agent. An
      # idle main agent hears no stop request here, and without 繼續 stays idle until other work reports back. Not under
      # the pause flag: the user asked to be waited for.
      [ "$o_pause" = 1 ] || case "$o_phase" in armed|stopped) SC_interrupted=1 ;; esac ;;
    prompt)
      [ "$queued" = 0 ] && [ "$unsure" = 0 ] || SC_stop_pending=1
      tmp="$(mktemp "$PROMPT_FILE.XXXXXX" 2>/dev/null)" \
        && { printf '%s' "$(__hook_field prompt)" > "$tmp" && mv -f "$tmp" "$PROMPT_FILE" || rm -f "$tmp"; } 2>/dev/null
      __forced_keep_images ;;
  esac
  # (the user's flags as this write leaves them: a rollback much later must not undo what the user said since)
  n_flags="$SC_pause|$SC_suppress|$SC_suppress_key|$SC_suppress_win|$SC_suppress_resets"
  __forced_draft_write
  if ! __state_write "$SDIR"; then
    rm -f "$PROMPT_FILE" "$PROMPT_IMAGES_FILE" "$DRAFT_FILE" 2>/dev/null
    __unlock
    return 1
  fi
  __unlock

  if [ "$unsure" = 1 ]; then
    __forced_follow_box "${bw[@]}"; rc=$?
    [ "$rc" != 1 ] || return 1
    [ "$rc" = 0 ] || return 0
  else
    __forced_act "${bw[@]}"; rc=$?
    if [ "$rc" = 5 ]; then
      # (the send gave up in copy mode: this flow's pid holds the place, then the follower waits for the box)
      if ! __forced_box_wait_claim; then __forced_copy_handover_failed; return; fi
      __forced_follow_box "${bw[@]}"; rc=$?
      [ "$rc" != 1 ] || return 1
      [ "$rc" = 0 ] || return 0
    else
      __forced_sent "$rc" || return 1
      [ "$queued" = 1 ] || [ "$FORCED_LATE_QUEUED" != 1 ] || __forced_late_ahead
    fi
  fi
  case "$kind" in
    main) __emit_context PreToolUse "$SMART_COMPACT_STOP_TEXT" ;;
    handback) __emit_context UserPromptSubmit "$SMART_COMPACT_STOP_TEXT" ;;
    prompt) __emit_block "$SMART_COMPACT_BLOCK_REASON" ;;
  esac
  return 0
}

# __forced_sent <rc> [<box wait pid>]: 0 when the /compact went in. Otherwise the start is rolled back
# (__forced_undo), a note says where the draft is, and the blocked prompt is dropped, but only when the
# rollback happened: a compact that took the flow over keeps it for its PostCompact. Then 1.
FORCED_UNDONE=0
__forced_sent() {
  local rc="$1"
  FORCED_UNDONE=0
  [ "$rc" != 0 ] || return 0
  if __forced_undo "${2:-}"; then
    FORCED_UNDONE=1
    rm -f "$PROMPT_FILE" "$PROMPT_IMAGES_FILE" 2>/dev/null
  fi
  if [ "$rc" = 3 ] && [ "$BOX_PLAN" = send ] && [ "${SEND_COPY_GAVE_UP:-0}" = 1 ]; then
    echo "smart-compact: /compact was typed but did not go out while the input box was in copy mode; /compact may still be at the top of the input box, above the draft that comes back: delete it before you send (a copy of the draft is in $SDIR/smart-compact-draft-sent.*.json)" >&2
  elif [ "$rc" = 3 ] && [ "$BOX_PLAN" = send ]; then
    echo "smart-compact: /compact was typed but did not go out; it was cleared where it could be, and the draft was not sent and comes back into the input box (a copy of the prompt is in $SDIR/smart-compact-draft-sent.*.json)" >&2
  elif [ "$rc" = 3 ] && [ "$BOX_PLAN" = none ]; then
    echo "smart-compact: /compact was typed but the input box never showed it, so Enter was not pressed; it may still be in the input box" >&2
  elif [ "$rc" = 3 ]; then
    echo "smart-compact: /compact was typed but its Enter did not go through; the draft is in Claude Code's stash (Ctrl+S on an empty box brings it back), its rows are kept in $DRAFT_FILE" >&2
  # (a stash's copy that a follower kept for an empty box stays: the draft is likely in the stash still)
  elif [ "$BOX_PLAN" != none ] || ! __box_draft_read "$DRAFT_FILE" || [ "$DF_mode" != stash ]; then
    rm -f "$DRAFT_FILE" 2>/dev/null
  fi
  return 1
}

# __forced_undo [<box wait pid>|-]: puts back what __forced_start's write changed, only while the file still holds
# that start (with -: queued or stopping, box_wait_pid 0 or this flow's own). The user's flags go back only while they are as that write left them: a pause or resume
# since is the user's newer word. A paused whose flag a resume cleared goes back as stopped.
# FORCED_UNDO_MARK records the state it wrote, for a later look that nothing has moved on since.
FORCED_UNDO_MARK=''
__forced_undo() {
  local rc=1
  __lock "$LOCK" || return 1
  __state_read "$SDIR"
  if [ "$SC_kind" = forced ] && { { [ -z "${1:-}" ] && [ "$SC_phase" = queued ]; } \
      || { [ "${1:-}" = - ] && { [ "$SC_box_wait_pid" = 0 ] || [ "$SC_box_wait_pid" = $$ ]; } && { [ "$SC_phase" = queued ] || [ "$SC_phase" = stopping ]; }; } \
      || { [ -n "${1:-}" ] && [ "${1:-}" != - ] && [ "$SC_box_wait_pid" = "$1" ] && { [ "$SC_phase" = queued ] || [ "$SC_phase" = stopping ]; }; }; }; then
    SC_phase="$o_phase" SC_kind="$o_kind" SC_phase_at="$o_at" SC_pending_inject="$o_pend" SC_woken="$o_woken"
    if [ "$SC_pause|$SC_suppress|$SC_suppress_key|$SC_suppress_win|$SC_suppress_resets" = "$n_flags" ]; then
      SC_pause="$o_pause"
      SC_suppress="$o_sup" SC_suppress_key="$o_skey" SC_suppress_win="$o_swin" SC_suppress_resets="$o_sres"
    elif [ "$o_phase" = paused ] && [ "$SC_pause" != 1 ]; then
      SC_phase=stopped SC_phase_at="$(date +%s)"
    fi
    SC_stop_pending="$o_sp" SC_interrupted="$o_int" SC_pc_pid="$o_pc" SC_ahead=0 SC_box_wait_pid=0 SC_box_wait_start=0
    # (a skip since ends the planned flow that comes back, as the command does)
    if [ "$SC_skip" = 1 ]; then
      case "$SC_phase" in armed) __phase_set standby; SC_pending_inject=cancel ;; stopped|paused) __phase_set standby ;; esac
    fi
    __state_write "$SDIR" && rc=0 FORCED_UNDO_MARK="$SC_phase|$SC_kind|$SC_phase_at"
  fi
  __unlock
  return "$rc"
}

# ---- an input box that cannot be read at the start ----

# __forced_follow_box <backend words...>: __forced_start's follower, in place of this flow's pid in box_wait_pid.
# When it could not start, the start is put back: 1, for a direct switch, the blocked prompt dropped; a start that
# cannot be put back switches nothing: 2 (__forced_not_put_back).
__forced_follow_box() {
  local fpid
  fpid="$(__forced_spawn_box_wait "$@")"
  if [ -z "$fpid" ] || ! __forced_box_wait_handover "$fpid"; then
    [ -z "$fpid" ] || kill "$fpid" 2>/dev/null
    if __forced_undo $$; then
      rm -f "$PROMPT_FILE" "$PROMPT_IMAGES_FILE" 2>/dev/null
      return 1
    fi
    __forced_not_put_back "the box follower could not start"
    return 2
  fi
}

# __forced_not_put_back <why>: a start that cannot be put back (the state file cannot be written, or another compact
# took the flow over) switches nothing, with a note. A prompt that started it is not blocked then (the caller returns
# before the block), so its copy goes: no later PostCompact resubmits it.
__forced_not_put_back() {
  echo "smart-compact: $1, and the state could not be put back; not switching" >&2
  [ "${kind:-}" != prompt ] || rm -f "$PROMPT_FILE" "$PROMPT_IMAGES_FILE" 2>/dev/null
}

# __forced_copy_handover_failed: a send given up in copy mode, and box_wait_pid could not take this flow's pid for a
# follower. The start goes back (queued or stopping, box_wait_pid 0 or this flow's own) and the blocked prompt is
# dropped: 1, the caller switches directly. A start that cannot be put back switches nothing: 0 (__forced_not_put_back).
__forced_copy_handover_failed() {
  if __forced_undo -; then
    echo "smart-compact: the input box was to wait for copy mode, but the state could not take the follower; switching without a compact" >&2
    rm -f "$PROMPT_FILE" "$PROMPT_IMAGES_FILE" 2>/dev/null
    return 1
  fi
  __forced_not_put_back "the input box was to wait for copy mode, but the state could not take the follower"
  return 0
}

# __forced_box_wait_claim: this flow's pid into box_wait_pid of the flow __forced_start wrote (still queued or
# stopping, no follower; this flow's own pid may still be there from a paused send), so __forced_follow_box can hand it over. 1 when the state moved on or cannot be written.
__forced_box_wait_claim() {
  __lock "$LOCK" || return 1
  __state_read "$SDIR"
  if [ "$SC_kind" = forced ] && { [ "${SC_box_wait_pid:-0}" = 0 ] || [ "$SC_box_wait_pid" = $$ ]; } && { [ "$SC_phase" = queued ] || [ "$SC_phase" = stopping ]; }; then
    SC_box_wait_pid=$$ SC_box_wait_start="$(__proc_start $$)"
    __state_write "$SDIR" || { __unlock; return 1; }
    __unlock; return 0
  fi
  __unlock
  return 1
}

# __forced_box_wait_mine <pid>: on a fresh read of the state (SC_*), true while the flow still waits for the
# box with <pid> as its follower: kind=forced, queued or stopping, box_wait_pid <pid>.
__forced_box_wait_mine() {
  __state_read "$SDIR"
  [ "$SC_kind" = forced ] && [ "$SC_box_wait_pid" = "$1" ] || return 1
  case "$SC_phase" in queued|stopping) return 0 ;; esac
  return 1
}

# __forced_box_wait_handover <pid>: the follower's pid goes into box_wait_pid in place of this flow's. 1 when
# it could not be written. A state that moved on meanwhile is left alone and the follower ended: 0.
__forced_box_wait_handover() {
  __lock "$LOCK" || return 1
  if __forced_box_wait_mine $$; then
    SC_box_wait_pid="$1" SC_box_wait_start="$(__proc_start "$1")"
    __state_write "$SDIR" || { __unlock; return 1; }
  else
    kill "$1" 2>/dev/null
  fi
  __unlock
  return 0
}

# __forced_spawn_box_wait <backend words...>: __forced_box_wait in a follower, started like __forced_spawn_after's.
# Prints its pid. It is a fork, so it has __forced_start's o_* and kind.
__forced_spawn_box_wait() {
  local cpid cstart
  FORCED_HOOK_PID=$PPID FORCED_FLOW_PID=$$
  cpid="$(__proc_claude_pid)"
  cstart="$([ -n "$cpid" ] && __proc_start "$cpid")"
  ( set -m
    ( trap - EXIT TERM; trap '' HUP; __RC_FILE=''; __FORCED_IN_CS=0 FORCED_IN_FOLLOWER=1
      SC_CLAUDE_PID="$cpid" SC_CLAUDE_START="$cstart"
      echo "smart-compact: box follower started (pid $BASHPID)" >&2
      __forced_box_wait "$@"; echo "smart-compact: box follower done" >&2 ) \
      </dev/null >>"$SDIR/smart-compact-restore.log" 2>&1 &
    printf '%s' "$!" ) </dev/null 2>/dev/null
}

# __forced_box_wait <backend words...>: the follower. It waits for the hook to end, then looks at the box
# every SMART_COMPACT_BOX_POLL_SEC until the flow stops waiting for it or claude is gone, then does
# the rest of __forced_start's start. A /compact that did not go in rolls back and switches directly, but
# only when the rollback happened and for as long as nothing moves on (__forced_fallback_ok).
__forced_box_wait() {
  local me=$BASHPID rc q=0 end FORCED_BEFORE_SUBMIT=__forced_box_wait_last_look
  end=$(( $(date +%s) + SMART_COMPACT_RESTORE_GIVEUP_SEC ))
  while { kill -0 "$FORCED_HOOK_PID" || kill -0 "$FORCED_FLOW_PID"; } 2>/dev/null && [ "$(date +%s)" -lt "$end" ]; do sleep 0.1; done
  while :; do
    while :; do
      # (a send left here looks at once: the box was readable)
      if [ "${FORCED_FOLLOW_NOW:-0}" = 1 ]; then FORCED_FOLLOW_NOW=0; else sleep "$SMART_COMPACT_BOX_POLL_SEC"; fi
      __forced_box_wait_mine "$me" || { echo "smart-compact: the flow moved on, no /compact typed" >&2; return 0; }
      __proc_claude_alive || { echo "smart-compact: claude is gone, no /compact typed" >&2; return 0; }
      __box_look "$@" && break
    done
    q=0
    [ "$(BOX_QUEUED_OK=0 __mux_inputbox_state "$@")" != queued ] || q=1
    __lock "$LOCK" || return 0
    if ! __forced_box_wait_mine "$me"; then
      __unlock; echo "smart-compact: the flow moved on, no /compact typed" >&2; return 0
    fi
    # (an empty box after a Ctrl+S that stashed the draft before copy mode came: its copy stays for after the compact)
    if [ "$BOX_PLAN" != none ] || ! __box_draft_read "$DRAFT_FILE" || [ "$DF_mode" != stash ]; then __forced_draft_write; fi
    __unlock
    __forced_act "$@"; rc=$?
    [ "$rc" = 5 ] || break
    echo "smart-compact: the draft's send gave up while the input box was in copy mode; waiting for the box again" >&2
  done
  if ! __forced_sent "$rc" "$me"; then
    if [ "$FORCED_UNDONE" != 1 ]; then echo "smart-compact: the flow moved on, no /compact typed" >&2; return 0; fi
    echo "smart-compact: /compact could not be typed (rc $rc); switching without a compact" >&2
    __forced_planned_compact_pending "$kind" || __gate __forced_fallback_ok || true
    return 0
  fi
  echo "smart-compact: /compact typed" >&2
  __forced_box_wait_sent "$me" "$q"
}

# __forced_fallback_ok: the follower's abort_fn: true while claude lives and the state is the one __forced_undo
# left, so a flow that started since is not switched away from under it.
__forced_fallback_ok() {
  __proc_claude_alive || return 1
  [ "$(__state_read "$SDIR"; printf '%s|%s|%s' "$SC_phase" "$SC_kind" "$SC_phase_at")" = "$FORCED_UNDO_MARK" ]
}

# __forced_box_wait_last_look <backend words...>: the follower's BOX_BEFORE_SUBMIT: 1 when the flow no longer waits.
__forced_box_wait_last_look() {
  __forced_last_look "$@"
  __forced_box_wait_mine "$me"
}

# __forced_box_wait_sent <pid> <queued>: the follower typed the /compact. box_wait_pid back to 0; a stopping
# goes back to queued (the /compact runs at once then); a message queued before it means ahead=1.
__forced_box_wait_sent() {
  __lock "$LOCK" || return 0
  if __forced_box_wait_mine "$1"; then
    SC_box_wait_pid=0 SC_box_wait_start=0
    [ "$SC_phase" != stopping ] || SC_phase=queued SC_phase_at="$(date +%s)" SC_ahead=0
    [ "$2" != 1 ] && [ "$FORCED_LATE_QUEUED" != 1 ] || SC_ahead=1
    __state_write "$SDIR"
  fi
  __unlock
}

# __forced_planned_compact_pending <kind>: true when the planned flow's own compact is lined up or running,
# by the phase the statusline shows (an expired one reads as standby). A main agent's tool call during
# compacting is not one: the main agent runs no tool while a compaction is in progress.
__forced_planned_compact_pending() {
  [ -n "$SDIR" ] || return 1
  case "$(__phase_display "$SDIR" "$(date +%s)")" in
    to-compact) return 0 ;;
    compacting) [ "$1" != main ] ;;
    *) return 1 ;;
  esac
}

# __forced_gate <kind> <event>: the gate, compacting before a switch when it can. FORCED_STARTED=1 when the flow
# started here. While the planned flow's own compact is lined up or running, the event passes with
# nothing switched: a direct switch would come before that compact, which would then run on the new
# account. Exits 1 (non-blocking error) when the helper failed, because exit 2 would deny the turn.
FORCED_STARTED=0
__forced_gate() {
  local rc
  if [ "$FORCED_phase" = idle ]; then
    __gate '' 1; rc=$?
    case "$rc" in
      0) return 0 ;;
      5)
        __forced_start "$1"; rc=$?
        case "$rc" in
          0) FORCED_STARTED=1; return 0 ;;
          2)
            __forced_read
            if [ "$2" = UserPromptSubmit ]; then __forced_prompt_queued; else __forced_deliver_stop "$2"; fi
            return 0 ;;
          1) ! __forced_planned_compact_pending "$1" || return 0 ;;
        esac ;;
      *) exit 1 ;;
    esac
  fi
  __gate || exit 1
}

# ---- events ----

__on_pre_tool_use() {
  local compact_failed=0
  __forced_step
  # The main agent runs no tool while a compaction is in progress: one that does means the compact
  # failed and no PostCompact will come.
  if [ "$FORCED_phase" = compacting ] && [ -z "$(__hook_field agent_id)" ] && __lock "$LOCK"; then
    __forced_read
    [ "$FORCED_phase" = compacting ] && { __forced_phase idle; __forced_write; compact_failed=1; }
    __unlock
    # The round must not wait 900 s for this session's `compacting` mark. After the state lock is released:
    # the board's lock never goes together with it.
    [ "${compact_failed:-0}" != 1 ] || __round_mark "$SMART_COMPACT_SELF" skipped "$(date +%s)"
  fi
  case "$FORCED_phase" in
    # The compact is queued: let everything through, no gate, no second /compact.
    queued|stopping|compacting) __forced_deliver_stop PreToolUse; return 0 ;;
  esac
  if [ -n "$(__hook_field agent_id)" ]; then __forced_gate sub PreToolUse; else __forced_gate main PreToolUse; fi
}

__on_prompt() {
  local kind=prompt
  __forced_step
  # A command the planned flow handles and blocks: no turn runs, and any output here would replace the
  # planned flow's block. A skip that it lets through starts a turn, but is not kept and sent again after a compact as
  # the user's prompts are: the agent would be idle then, and the skip blocked.
  if [ -n "$(__sc_command "$(__hook_field prompt)")" ]; then
    [ "${SMART_COMPACT_SKIP_AT_WORK:-0}" = 1 ] || return 0
    kind=handback
  fi
  case "$FORCED_phase" in
    queued|stopping|compacting)
      __forced_prompt_queued
      __stamp_turn turn_start
      return 0 ;;
  esac
  __is_handback "$(__hook_field prompt)" && kind=handback
  # A PostCompact waits (this flow's own compact or the hold of a foreign one): the user's prompt is kept
  # and blocked, no gate, no turn.
  if [ "$FORCED_phase" = waiting ] && [ "$kind" = prompt ] && __forced_hold_prompt; then return 0; fi
  __forced_gate "$kind" UserPromptSubmit
  # A blocked prompt starts no turn.
  [ "$FORCED_STARTED" = 1 ] && [ "$kind" = prompt ] && return 0
  __stamp_turn turn_start
}

__on_post_tool_use() {
  # Fast path: every tool call, so one file read unless a stop request is waiting.
  [ -n "$SDIR" ] && [ -r "$STATE_FILE" ] || return 0
  [ -z "$(__hook_field agent_id)" ] || return 0
  __forced_read
  [ "$FORCED_stop_pending" = 1 ] || return 0
  case "$FORCED_phase" in queued|stopping) __forced_deliver_stop PostToolUse ;; esac
}

# With ahead=1 the first Stop ends the turn before the queued message, so the phase stays queued
# (stopping's timeout would run during that turn) and the next Stop moves on.
__on_stop() {
  __stamp_turn turn_stop
  __forced_step
  [ "$FORCED_phase" = queued ] || return 0
  __lock "$LOCK" || return 0
  __forced_read
  if [ "$FORCED_phase" = queued ] && [ "$FORCED_ahead" = 1 ]; then FORCED_ahead=0; __forced_write
  elif [ "$FORCED_phase" = queued ]; then __forced_phase stopping; __forced_write
  fi
  __unlock
}

# Any compaction while queued or stopping counts as ours, an auto one too. The planned flow reads this
# phase as standby, so only this flow's PostCompact switches and resumes.
__on_precompact() {
  # While a round is on, every compact of this session is progress the round waits for. The state lock
  # is not held here: the board's lock never goes together with it.
  __round_mark "$SMART_COMPACT_SELF" compacting "$(date +%s)"
  __forced_step
  case "$FORCED_phase" in queued|stopping) ;; *) return 0 ;; esac
  __lock "$LOCK" || return 0
  __forced_read
  case "$FORCED_phase" in
    queued|stopping) __forced_phase compacting; FORCED_stop_pending=0; __forced_write ;;
  esac
  __unlock
}

__on_session_start() {
  case "$(__hook_field source)" in startup|resume|clear) ;; *) return 0 ;; esac
  [ -n "$SDIR" ] || return 0
  rm -f "$PROMPT_FILE" "$PROMPT_IMAGES_FILE" "$DRAFT_FILE" "$PROMPT_HOOK_FILE" 2>/dev/null
  [ -e "$STATE_FILE" ] || return 0
  __lock "$LOCK" || return 0
  __forced_read
  __forced_phase idle
  __forced_write
  __unlock
}

# ---- PostCompact: switch, wait for a usable account, resume ----
# A signal ends the wait and sends nothing; one that lands while the state lock is held is acted on
# once it is released (the handler takes the lock), and one that lands while __gate switches
# (__HOLD_SIGNALS) once the switch and its board bookkeeping are done, so a switch is never cut halfway.
__FORCED_IN_CS=0 __FORCED_SIGNALED=0 __SLEEP_PID=
__forced_on_signal() {
  if [ "$__FORCED_IN_CS" = 1 ] || [ "${__HOLD_SIGNALS:-0}" = 1 ]; then __FORCED_SIGNALED=1; return 0; fi
  __FORCED_IN_CS=1
  [ -n "${__SLEEP_PID:-}" ] && kill "$__SLEEP_PID" 2>/dev/null
  # (a signal that lands inside a board critical section must not leave its lock behind)
  __round_unlock
  if __lock "$LOCK"; then
    __forced_read
    [ "$FORCED_phase" = waiting ] && { __forced_phase idle; __forced_write; }
    __unlock
  fi
  __round_list_drop
  __clear_hold_until
  exit 1
}
__forced_cs_lock() { __FORCED_IN_CS=1; __lock "$LOCK" && return 0; __forced_cs_leave; return 1; }
__forced_cs_leave() { __FORCED_IN_CS=0; [ "$__FORCED_SIGNALED" = 1 ] && __forced_on_signal; return 0; }

# The gate's abort_fn: stop waiting once someone else moved the phase on or
# claude is gone. Reads without the lock (every write is atomic).
__forced_wait_ok() {
  __forced_read
  [ "$FORCED_phase" = waiting ] && __proc_claude_alive
}

# ---- after the compact: the draft and the blocked prompt ----
# Both are read by __on_post_compact before it goes idle, which deletes both files.

# __forced_note <text>: one line for the user. In PostCompact it is the hook's
# stderr; in the follower, stderr is $SDIR/smart-compact-restore.log.
__forced_note() { echo "smart-compact: account switched after ${FORCED_AFTER_WHAT:-compact}; $1" >&2; }

# __forced_copy_wait <backend words...>: in a follower, when the box reads unsure because the user works in tmux's
# copy mode (__box_copy_waiting): looked at every SMART_COMPACT_BOX_POLL_SEC (box_wait_pid this process meanwhile,
# `smart-compact status`) until copy mode is left, by the user or once idle (0: the caller looks again, only while the
# phase is still this follower's). 1 at once when that is not why, and when a mode that cannot be left stays, claude
# is gone, a new flow started (__forced_own_phase, also checked once copy mode is left) or
# SMART_COMPACT_RESTORE_GIVEUP_SEC is over.
__forced_copy_wait() {
  local end rc
  [ "${FORCED_IN_FOLLOWER:-0}" = 1 ] || return 1
  # (before the look at copy mode, which can cancel it: the box of a new flow is not this follower's)
  __forced_own_phase || return 1
  __box_copy_waiting "$@"; rc=$?
  if [ "$rc" = 2 ]; then __forced_own_phase; return; fi
  [ "$rc" = 0 ] || return 1
  end=$(( $(date +%s) + SMART_COMPACT_RESTORE_GIVEUP_SEC ))
  __forced_cont_pause 1
  while :; do
    sleep "$SMART_COMPACT_BOX_POLL_SEC"
    if ! __proc_claude_alive || ! __forced_own_phase || [ "$(date +%s)" -ge "$end" ]; then rc=1; break; fi
    __box_copy_mode "$2" "$3" "$BOX_COPY_MODE_DIR" >/dev/null; rc=$?
    [ "$rc" = 1 ] || break
  done
  __forced_cont_pause 0
  [ "$rc" = 0 ] && __forced_own_phase
}

# __forced_box_compare <backend words...> <rows>: compares the box with <rows> once two reads 0.2 s apart are
# the same, so a box still changing is not compared halfway. FORCED_CMP: same, differs, empty, unreadable,
# dialog, queued or unsure.
__forced_box_compare() {
  local want="$4" prev='' cur='' head hint more pasted i box
  FORCED_CMP=differs FORCED_CMP_MORE=0 FORCED_CMP_ROWS=
  for ((i = 0; i < 5; i++)); do
    box="$(__mux_inputbox_state "$1" "$2" "$3")"
    case "$box" in
      empty|placeholder) FORCED_CMP=empty; return 0 ;;
      draft) ;;
      dialog|queued) FORCED_CMP="$box"; return 0 ;;
      *) FORCED_CMP=unsure; return 0 ;;
    esac
    cur="$(__mux_box_read "$2" "$3")" || { FORCED_CMP=unsure; return 0; }
    [ -n "$prev" ] && [ "$cur" = "$prev" ] && break
    prev="$cur" cur=''
    sleep 0.2
  done
  [ -n "$cur" ] || return 0
  head="${cur%%$'\n'*}"
  case "$cur" in *$'\n'*) cur="${cur#*$'\n'}" ;; *) cur='' ;; esac
  read -r hint more pasted <<< "$head"
  FORCED_CMP_MORE="$more" FORCED_CMP_ROWS="$cur"
  if [ "$more" != 0 ] || [ "$pasted" != 0 ]; then FORCED_CMP=unreadable
  elif [ "$cur" = "$want" ]; then FORCED_CMP=same
  fi
}

# __forced_queued_note [<kept 0|1>]: Claude Code sends a queued message once the hook is over, so nothing goes
# in. <kept> as in __forced_prompt_note.
__forced_queued_note() {
  if [ "$FORCED_had_prompt" = 1 ]; then __forced_prompt_note "input box: queued" "${1:-0}"
  elif [ "$FORCED_was_interrupted" = 1 ]; then __forced_note "繼續 not sent (input box: queued)"
  else __forced_note "the draft was not checked (input box: queued)"
  fi
}

# __forced_still <empty|draft> <backend words...>: one more look right before a key, after the capture that
# chose it: 0 when it still reads the same, else 1 with the state in FORCED_STILL.
__forced_still() {
  local want="$1"
  shift
  FORCED_STILL="$(__mux_inputbox_state "$@")"
  case "$want:$FORCED_STILL" in empty:empty|empty:placeholder|draft:draft) return 0 ;; esac
  return 1
}

# How often the follower looks while a stashed draft has not come back yet after the PostCompact hook ended.
SMART_COMPACT_RESTORE_POLL_SEC="${SMART_COMPACT_RESTORE_POLL_SEC:-0.5}"

# __forced_restore_class <backend words...>: one look after a stash that should come back: back (a draft, no stash
# hint), typed (a draft under the hint: the stash is still in its slot, the text is someone's typing), empty, dialog,
# queued or unsure.
__forced_restore_class() {
  local st r h=0
  st="$(__mux_inputbox_state "$@")"
  case "$st" in
    empty|placeholder|draft) r="$(__mux_box_read "$2" "$3")" || { echo unsure; return 0; }; read -r h _ <<< "${r%%$'\n'*}" ;;
    dialog|queued) echo "$st"; return 0 ;;
    *) echo unsure; return 0 ;;
  esac
  case "$st:$h" in draft:1) echo typed ;; draft:*) echo back ;; *) echo empty ;; esac
}

# __forced_restore_wait <backend words...>: FORCED_RB from __forced_restore_class, looked at every
# SMART_COMPACT_RESTORE_POLL_SEC until it is back, typed or queued, or SMART_COMPACT_RESTORE_WAIT_SEC is over (with
# FORCED_RB_QUICK=1, 1 s of looks every 0.1 s, after a key); gone once claude has ended.
__forced_restore_wait() {
  local end poll="$SMART_COMPACT_RESTORE_POLL_SEC" wait="$SMART_COMPACT_RESTORE_WAIT_SEC"
  [ "${FORCED_RB_QUICK:-0}" != 1 ] || poll=0.1 wait=1
  end=$(( ${EPOCHREALTIME/./} + $(__sec_us "$wait") ))
  while :; do
    __proc_claude_alive || { FORCED_RB=gone; return 0; }
    FORCED_RB="$(__forced_restore_class "$@")"
    case "$FORCED_RB" in back|typed|queued) return 0 ;; esac
    [ "${EPOCHREALTIME/./}" -lt "$end" ] || return 0
    sleep "$poll"
  done
}

# __forced_after <how> <backend words...>: what goes into the box after the compact (the rules are in
# docs/smart-compact.md, story 2). <how>:
#   now     in PostCompact, for a blocked prompt only: the box already holds what it will hold.
#   restore in the follower after a stash: Claude Code puts it back once the compact and the
#           PostCompact hook are over, so this waits for both, and a draft that cannot be read whole
#           yet is checked until it can.
#   continue in the follower: 繼續 past the draft in the box (__forced_continue_draft).
#   prompt  in the follower: a blocked prompt that `now` found in tmux's copy mode, once it is left.
# A blocked prompt is compared at once (__forced_after_prompt).
__forced_after() {
  local how="$1" want end restored=0 popped FORCED_RESTORING=0
  shift
  if [ "$how" = continue ]; then __forced_continue_draft "$@"; return 0; fi
  if [ "$how" = prompt ]; then __forced_after_prompt now 0 "$@"; return 0; fi
  [ "$how" != restore ] || FORCED_RESTORING=1
  if [ "$how" = restore ]; then
    end=$(( $(date +%s) + SMART_COMPACT_RESTORE_GIVEUP_SEC ))
    while { kill -0 "$FORCED_HOOK_PID" 2>/dev/null || kill -0 "$FORCED_FLOW_PID" 2>/dev/null; } && [ "$(date +%s)" -lt "$end" ]; do sleep 0.1; done
    [ "${FORCED_draft_stale:-0}" != 1 ] || __forced_note "the draft file is a nudge's from an earlier round or 900 s old; the input box is checked all the same"
    __forced_restore_wait "$@"
    # (the look after a Ctrl+S on the empty box goes through the same cases; only a box still empty then is a stash
    # slot that was empty too)
    popped=0
    while :; do
      case "$FORCED_RB" in
        gone)
          # claude is gone: nothing is typed into a box no one will read
          if [ "$FORCED_had_prompt" = 1 ]; then __forced_prompt_note "claude is gone, nothing typed" "$(__forced_prompt_not_back restore 0)"
          else __forced_note "claude is gone, nothing typed"
          fi
          return 0 ;;
        back)
          restored=1
          [ "$popped" = 0 ] || __forced_note "the draft did not come back by itself; Ctrl+S popped it back out of the stash"
          break ;;
        queued) __forced_queued_note 1; return 0 ;;
        typed)
          # (a blocked prompt put back over the stash looks the same as typing: it is compared first)
          if [ "$FORCED_had_prompt" = 1 ]; then
            __forced_prompt_compare "$@"
            # (the same box goes on to __forced_after_prompt, which compares it again and checks the placeholders)
            if [ "$FORCED_CMP" = same ]; then restored=1; break; fi
            if [ "$FORCED_CMP" = differs ]; then __forced_prompt_note "$SMART_COMPACT_PROMPT_UNDER_HINT" 1
            else __forced_prompt_note "input box: $FORCED_CMP, under the stash hint; the stash may still be in its slot" 1
            fi
            return 0
          fi
          FORCED_CMP=typed; __forced_after_draft "$@"; return 0 ;;
        empty)
          [ "$popped" = 0 ] || { FORCED_popped_nothing=1; break; }
          # (an empty box: Ctrl+S pops the stash, and does nothing when the stash slot is empty)
          __forced_still empty "$@" && __mux_key "$@" C-s || break
          popped=1
          FORCED_RB_QUICK=1 __forced_restore_wait "$@" ;;
        unsure)
          # (the user works in tmux's copy mode: once it is left, the box is looked at again)
          if __forced_copy_wait "$@"; then __forced_restore_wait "$@"; continue; fi
          if [ "$FORCED_had_prompt" = 1 ]; then __forced_prompt_note "input box: unsure; the prompt may still be in the stash" 1
          else __forced_note "the input box could not be read after the compact (draft not checked; it may still be in the stash: empty the input box, then Ctrl+S)"
          fi
          [ "$FORCED_was_interrupted" != 1 ] || __forced_note "繼續 not sent (input box: unsure)"
          return 0 ;;
        *) break ;;
      esac
    done
  fi
  # A stash whose rows were not the whole text: nothing to compare, say what is there.
  if [ "$FORCED_had_prompt" != 1 ] && [ -n "$FORCED_draft_mode" ] && [ "$FORCED_draft_readable" != 1 ]; then
    FORCED_CMP="$(__mux_inputbox_state "$@")"
    while [ "$FORCED_CMP" = unsure ] && __forced_copy_wait "$@"; do FORCED_CMP="$(__mux_inputbox_state "$@")"; done
    case "$FORCED_CMP" in
      draft) FORCED_CMP=same ;;
      empty|placeholder) FORCED_CMP=empty ;;
      dialog|queued) ;;
      *) FORCED_CMP=unsure ;;
    esac
    # (nothing to compare with: a draft is looked at again for a stash hint hidden for a moment)
    [ "$how" != restore ] || [ "$FORCED_CMP" != same ] || __forced_hint_recheck "$@"
    __forced_after_draft "$@"
    return 0
  fi
  if [ "$FORCED_had_prompt" = 1 ]; then __forced_after_prompt "$how" "$restored" "$@"; return 0; fi
  want="$FORCED_draft_rows"
  __forced_box_compare "$@" "$want"
  while [ "$FORCED_CMP" = unsure ] && __forced_copy_wait "$@"; do __forced_box_compare "$@" "$want"; done
  if [ "$FORCED_CMP" = unreadable ]; then
    end=$(( $(date +%s) + SMART_COMPACT_RESTORE_GIVEUP_SEC ))
    while [ "$FORCED_CMP" = unreadable ] && [ "$(date +%s)" -lt "$end" ] && __proc_claude_alive; do
      sleep "$SMART_COMPACT_BOX_POLL_SEC"
      __forced_box_compare "$@" "$want"
      while [ "$FORCED_CMP" = unsure ] && __forced_copy_wait "$@"; do __forced_box_compare "$@" "$want"; done
    done
    __proc_claude_alive || { __forced_note "claude is gone, nothing typed"; return 0; }
  fi
  [ "$FORCED_CMP" != differs ] || __forced_hint_recheck "$@"
  __forced_after_draft "$@"
}

# How long a draft that is back but not as it was is looked at again for the stash hint: one hidden for a moment (a
# notification over it) makes text typed over the stash look like the draft back.
SMART_COMPACT_RESTORE_HINT_SEC="${SMART_COMPACT_RESTORE_HINT_SEC:-2}"

# __forced_hint_recheck <backend words...>: FORCED_CMP=typed once a look every SMART_COMPACT_RESTORE_POLL_SEC, up to
# SMART_COMPACT_RESTORE_HINT_SEC, finds the draft under the stash hint.
__forced_hint_recheck() {
  local end
  end=$(( ${EPOCHREALTIME/./} + $(__sec_us "$SMART_COMPACT_RESTORE_HINT_SEC") ))
  while [ "${EPOCHREALTIME/./}" -lt "$end" ]; do
    sleep "$SMART_COMPACT_RESTORE_POLL_SEC"
    [ "$(__forced_restore_class "$@")" != typed ] || { FORCED_CMP=typed; return 0; }
  done
}

# __forced_keep_images: the hook input's image paths into PROMPT_IMAGES_FILE (none: no file). The caller has
# just written PROMPT_FILE.
__forced_keep_images() {
  local tmp paths
  rm -f "$PROMPT_IMAGES_FILE" 2>/dev/null
  paths="$(__hook_image_paths)"
  [ -n "$paths" ] || return 0
  tmp="$(mktemp "$PROMPT_IMAGES_FILE.XXXXXX" 2>/dev/null)" \
    && { printf '%s\n' "$paths" > "$tmp" && mv -f "$tmp" "$PROMPT_IMAGES_FILE" || rm -f "$tmp"; } 2>/dev/null
  return 0
}

# __forced_prompt_compare <backend words...>: compares the box with the blocked prompt (__prompt_same) once two
# reads 0.2 s apart are the same, so a box still changing is not compared halfway. FORCED_CMP: same,
# differs, tall, empty, dialog, queued or unsure. Tall: rows hidden above while the stash slot held something this time
# (a draft stashed, the forced flow's own or a nudge's, a stale one too; or the user's stash when a draft was sent,
# FORCED_STASH_HELD) and the stash hint is gone, FORCED_TALL_ABOVE=1: Claude Code puts the stash back first and the
# prompt after it, the cursor at its end, so the stash can be up there and a CR would send it as well; or, with
# FORCED_RESTORING=1, rows hidden below, not compared and maybe typed during the compact. Rows hidden above under the
# hint, or with nothing in the slot this time, are the prompt's own and not compared.
__forced_prompt_compare() {
  local prev='' cur='' up down hint i box
  FORCED_CMP=differs FORCED_TALL_ABOVE=0
  for ((i = 0; i < 5; i++)); do
    box="$(__mux_inputbox_state "$1" "$2" "$3")"
    case "$box" in
      empty|placeholder) FORCED_CMP=empty; return 0 ;;
      draft) ;;
      dialog|queued) FORCED_CMP="$box"; return 0 ;;
      *) FORCED_CMP=unsure; return 0 ;;
    esac
    cur="$(__prompt_box_read "$2" "$3")" || { FORCED_CMP=unsure; return 0; }
    [ -n "$prev" ] && [ "$cur" = "$prev" ] && break
    prev="$cur" cur=''
    sleep 0.2
  done
  [ -n "$cur" ] || return 0
  read -r up down hint _ <<< "${cur%%$'\n'*}"
  case "$up$down" in ''|*[!0-9]*) FORCED_CMP=unsure; return 0 ;; esac
  if [ "$up" -gt 0 ] && [ "${hint:-0}" != 1 ] \
    && { [ -n "${FORCED_draft_mode:-}" ] || [ "${FORCED_RESTORING:-0}" = 1 ] || [ "${FORCED_STASH_HELD:-0}" = 1 ]; }; then
    FORCED_CMP=tall FORCED_TALL_ABOVE=1; return 0
  fi
  # (after a stash, rows hidden below are not compared either, and could be text typed during the compact)
  if [ "$down" -gt 0 ] && [ "${FORCED_RESTORING:-0}" = 1 ]; then FORCED_CMP=tall; return 0; fi
  case "$cur" in *$'\n'*) cur="${cur#*$'\n'}" ;; *) cur='' ;; esac
  if printf '%s\n' "$cur" | __prompt_same "$FORCED_prompt" "$up" "$down"; then FORCED_CMP=same; fi
}

# __forced_prompt_not_back <how> <restored 0|1>: 1 when Claude Code does not put the blocked prompt back (a
# slash command, or a stash that never came back), else 0.
__forced_prompt_not_back() {
  if [ "${FORCED_prompt:0:1}" = / ] || { [ "$1" = restore ] && [ "$2" = 0 ]; }; then echo 1; else echo 0; fi
}

# __forced_prompt_note <why> <kept 0|1>: the note for a blocked prompt not resubmitted. With <kept> 1 (Claude
# Code did not put it back, so the box may not hold it) a copy of it, its image paths included, is kept and
# named.
__forced_prompt_note() {
  local t f
  [ "${FORCED_CMP:-}" != tall ] || [ "${FORCED_TALL_ABOVE:-0}" != 1 ] || __forced_not_resent_mark
  if [ "$2" != 1 ]; then __forced_note "the blocked prompt was not resubmitted ($1)"; return 0; fi
  t="$(__prompt_copy "$FORCED_prompt" "${FORCED_prompt_images:-}")"
  f="$(__draft_save "$t")"
  __forced_note "the blocked prompt was not resubmitted ($1); it is kept in ${f:-<nowhere: the copy could not be written>}"
}

# __forced_not_resent_mark: not_resent=1 in the state, for the statusline and `smart-compact status` to say the blocked
# prompt was not resubmitted because the user's earlier draft is above it in the box. Cleared by the entry hook.
__forced_not_resent_mark() {
  __lock "$LOCK" || return 0
  __state_read "$SDIR"
  SC_not_resent=1; __state_write "$SDIR"
  __unlock
}

# The note's reason when the box holds other text than the blocked prompt under the stash hint: the stash (the prompt, or a
# draft stashed before it) stayed in its slot.
SMART_COMPACT_PROMPT_UNDER_HINT='other text is in the input box under the stash hint, so the stash stayed in its slot: move that text out of the box (cut or send it), then Ctrl+S on the empty box'

# __forced_after_prompt <how> <restored 0|1> <backend words...>: a CR only when the box shows the blocked prompt.
# When Claude Code does not put it back, it goes into the empty box first, and a copy is kept whenever it is
# not resubmitted.
__forced_after_prompt() {
  local lost how="$1"
  lost="$(__forced_prompt_not_back "$1" "$2")"
  shift 2
  __forced_prompt_compare "$@"
  # (copy mode is never waited out in the hook, which would hold Claude Code: a follower does it)
  if [ "$FORCED_CMP" = unsure ] && [ "${FORCED_IN_FOLLOWER:-0}" != 1 ]; then
    __box_copy_waiting "$@"
    case $? in
      0) __forced_spawn_after prompt "$@"; return 0 ;;
      2) __forced_prompt_compare "$@" ;;
    esac
  fi
  while [ "$FORCED_CMP" = unsure ] && __forced_copy_wait "$@"; do __forced_prompt_compare "$@"; done
  if [ "$how" = restore ] && [ "$FORCED_CMP" = differs ]; then
    __forced_hint_recheck "$@"
    if [ "$FORCED_CMP" = typed ]; then __forced_prompt_note "$SMART_COMPACT_PROMPT_UNDER_HINT" 1; return 0; fi
  fi
  if [ "$FORCED_CMP" = empty ] && [ "$lost" = 1 ]; then
    if ! __forced_still empty "$@"; then
      __forced_prompt_note "input box: $FORCED_STILL" 1; return 0
    fi
    __prompt_put "$@" "$FORCED_prompt" "${FORCED_prompt_images:-}" "$SDIR"
    case $? in
      0) ;;
      2) __forced_prompt_note "put back, but an image file is gone" 1; return 0 ;;
      *) __forced_prompt_note "the keys or the paste that put it back failed" 1; return 0 ;;
    esac
    __forced_prompt_compare "$@"
    while [ "$FORCED_CMP" = unsure ] && __forced_copy_wait "$@"; do __forced_prompt_compare "$@"; done
  fi
  if [ "$FORCED_CMP" = same ]; then
    if __forced_still draft "$@"; then __mux_cr "$@" || true
    else __forced_prompt_note "input box: $FORCED_STILL" "$lost"
    fi
    return 0
  fi
  __forced_prompt_note "input box: $FORCED_CMP" "$lost"
}


# __forced_draft_lost_note: the box is empty after the compact (FORCED_popped_nothing=1: a Ctrl+S on it brought
# nothing back); rows that are the whole text are kept in a copy, named in the note.
__forced_draft_lost_note() {
  local f t="the draft did not come back to the input box"
  [ "${FORCED_popped_nothing:-0}" != 1 ] || t="$t, and Ctrl+S on the empty box brought nothing back"
  if [ "$FORCED_draft_readable" = 1 ] && [ -n "$FORCED_draft_rows" ]; then
    f="$(__draft_save "$FORCED_draft_rows")"
    __forced_note "$t; its rows are kept in ${f:-<nowhere: the copy could not be written>}"
  else
    __forced_note "$t"
  fi
}

# __forced_after_draft <backend words...>: a note on FORCED_CMP, and 繼續 into an empty box or past a draft that
# is no nudge's (__forced_continue_later).
__forced_after_draft() {
  if [ -n "$FORCED_draft_mode" ]; then
    case "$FORCED_CMP" in
      same) [ "$FORCED_draft_readable" = 1 ] && __forced_note "the draft is back in the input box" \
        || __forced_note "a draft is back in the input box (not compared: it was not readable whole)" ;;
      empty) __forced_draft_lost_note ;;
      typed) __forced_note "text was typed into the input box meanwhile, so the draft stayed in the stash: empty the input box, then Ctrl+S" ;;
      *) __forced_note "the input box after the compact is not the draft as it was (input box: $FORCED_CMP); if the draft is not in it, it may still be in the stash: empty the input box, then Ctrl+S" ;;
    esac
  fi
  [ "$FORCED_was_interrupted" = 1 ] || return 0
  if [ "$FORCED_CMP" = empty ] && __forced_still empty "$@"; then
    BOX_ON_PAUSE=__forced_cont_pause __mux_send "$@" "$SMART_COMPACT_CONTINUE_TEXT" || true
  else
    case "$FORCED_CMP:$FORCED_draft_mode" in
      empty:*) __forced_note "繼續 not sent (input box: $FORCED_STILL)" ;;
      dialog:*|queued:*|unsure:*) __forced_note "繼續 not sent (input box: $FORCED_CMP)" ;;
      *:|*:stash) __forced_continue_later "$@" ;;
      *) __forced_note "繼續 not sent (input box: draft)" ;;
    esac
  fi
}

# __forced_continue_later <backend words...>: __forced_continue_draft, in a follower (spawned here when this is
# the PostCompact hook itself).
__forced_continue_later() {
  if [ "${FORCED_IN_FOLLOWER:-0}" = 1 ]; then __forced_continue_draft "$@"; else __forced_spawn_after continue "$@"; fi
}

# __forced_continue_draft <backend words...>: 繼續 past the draft in the box, in a follower once the hook is over:
# Claude Code starts the draft's own UserPromptSubmit hook only after PostCompact's. Under the stash hint the
# draft is sent for the hook to block (__send_draft); with no hint it is stashed with Ctrl+S, and 繼續's
# accepted submit brings it back. A dialog, or a box (or a tall draft's first row) that cannot be read now, is
# looked at again every SMART_COMPACT_BOX_POLL_SEC, up to SMART_COMPACT_RESTORE_GIVEUP_SEC, while claude runs and
# no flow has started; meanwhile and while a send pauses, box_wait_pid is this process (`smart-compact status`).
__forced_continue_draft() {
  local end rc dirty f t="$SMART_COMPACT_CONTINUE_TEXT" FORCED_SET_TICKS FORCED_SET_FROM FORCED_SET_HOOK_AT
  end=$(( $(date +%s) + SMART_COMPACT_RESTORE_GIVEUP_SEC ))
  while { { [ -n "${FORCED_HOOK_PID:-}" ] && kill -0 "$FORCED_HOOK_PID" 2>/dev/null; } \
       || { [ -n "${FORCED_FLOW_PID:-}" ] && kill -0 "$FORCED_FLOW_PID" 2>/dev/null; }; } && [ "$(date +%s)" -lt "$end" ]; do
    sleep 0.1
  done
  __state_read "$SDIR"; dirty="$SC_dirty"
  while :; do
    __proc_claude_alive || { __forced_cont_pause 0; __forced_note "claude is gone, nothing typed"; return 0; }
    # (a prompt of the user's bumps dirty over the last look: it went in while this looked again, so the session goes on
    # without 繼續; a recorded unit lowers it, which is no prompt)
    __state_read "$SDIR"
    if [ "${SC_dirty:-0}" -gt "${dirty:-0}" ] 2>/dev/null; then __forced_cont_pause 0; __forced_note "繼續 not sent (a prompt went in meanwhile)"; return 0; fi
    dirty="$SC_dirty"
    __box_look "$@"; rc=$?
    [ "$rc" = 0 ] && break
    if [ "$rc" = 1 ] && [ "$BOX_LOOK_WHY" != unsure ]; then
      __forced_cont_pause 0
      case "$BOX_LOOK_WHY" in
        slash) f='a draft that starts with /' ;;
        handback) f='a draft that starts like a prompt Claude Code submits itself' ;;
        *) f="$BOX_LOOK_WHY" ;;
      esac
      __forced_note "繼續 not sent (input box: $f)"
      return 0
    fi
    if [ "$(date +%s)" -ge "$end" ] || ! __forced_cont_standby; then
      __forced_cont_pause 0
      __forced_note "繼續 not sent (input box: $([ "$rc" = 2 ] && echo dialog || echo 'cannot be read'); gave up)"
      return 0
    fi
    __forced_cont_pause 1
    sleep "$SMART_COMPACT_BOX_POLL_SEC"
  done
  __forced_cont_pause 0
  case "$BOX_PLAN" in
    none)
      if __forced_still empty "$@"; then BOX_ON_PAUSE=__forced_cont_pause __mux_send "$@" "$t" || true
      else __forced_note "繼續 not sent (input box: $FORCED_STILL)"
      fi ;;
    stash) __forced_continue_stash "$@" ;;
    send)
      FORCED_SET_TICKS='' FORCED_SET_FROM=0 FORCED_SET_HOOK_AT=0
      SEND_DIR="$SDIR" SEND_ON_PAUSE=__forced_cont_pause SEND_ALIVE=__proc_claude_alive SEND_STASH_SETTLED=__forced_cont_settled \
        __send_draft "$t" "$@"; rc=$?
      __forced_cont_pause 0
      if ! __proc_claude_alive; then
        # (no prompt of a session that is gone may find the mark or the release later, e.g. after a resume)
        rm -f "$SDIR/smart-compact-send-mark" "$SDIR/smart-compact-send-taken" "$SDIR/smart-compact-send-release"
        __forced_note "claude is gone, nothing more typed"; return 0
      fi
      case "$rc" in
        0)
          case "$SEND_STASH_RESULT" in
            stayed) __forced_note "繼續 sent past the draft, which the hook blocked back into the input box; your stashed draft did not come back and is still in the stash (your next submit brings it back)" ;;
            typed)
              f="${SEND_BACKUP:+a copy is in $SEND_BACKUP}"
              __forced_note "繼續 sent past the draft; text was typed into the input box meanwhile, the draft is back below it (${f:-no copy of this draft was written}), and your stashed draft is still in the stash: cut everything in the box to somewhere else (so the box is empty), then Ctrl+S on the empty box" ;;
            unknown)
              f="${SEND_BACKUP:+a copy of the input-box draft only is in $SEND_BACKUP}"
              __forced_note "繼續 sent past the draft, so no Ctrl+S: the text now at the top of the input box could not be identified, with your input-box draft below it. It may be your stashed draft, which has come back (there is no other copy of it), or text typed meanwhile. Do not send or clear the box yet: first copy everything in it somewhere safe. Then, if your stashed draft is in it, it is back: keep it and separate the two. If it is not, empty the box and press Ctrl+S to get it back. (${f:-No copy of the input-box draft was written.})" ;;
            *) __forced_note "繼續 sent past the draft, which the hook blocked back into the input box" ;;
          esac ;;
        1) __forced_note "繼續 not sent (input box: draft)" ;;
        2)
          if [ "${SEND_COPY_GAVE_UP:-0}" = 1 ]; then
            __forced_note "the send of 繼續 gave up while the input box was in copy mode; looking at it again"
            __forced_continue_draft "$@"; return 0
          fi
          __forced_note "繼續 not sent; the draft was blocked back into the input box" ;;
        3) __forced_note "繼續 did not go out; the draft was blocked back into the input box" ;;
        *) __forced_note "繼續 sent; the stashed draft it brought back is still in the input box, the draft below it" ;;
      esac ;;
  esac
}

# __forced_cont_settled: SEND_STASH_SETTLED of 繼續's send (__send_draft step 6 under the stash hint), by
# __forced_continue_stash's rule: SMART_COMPACT_CONT_SETTLE_SEC after 繼續's Enter, no UserPromptSubmit hook left that
# claude started from its Enter going out (the draft's own hook, started before it, waits for the release) up to 0.5 s
# after the tmux call that sent it came back, and the box as it is for a second since then. The caller sets
# FORCED_SET_TICKS='' and FORCED_SET_HOOK_AT=0 before the send.
__forced_cont_settled() {
  local now hz t
  if [ -z "$FORCED_SET_TICKS" ]; then
    hz="$(getconf CLK_TCK 2>/dev/null)"; case "$hz" in ''|*[!0-9]*) hz=100 ;; esac
    # (now read with the uptime: the forks around it must not shift the window)
    read -r t now <<< "$(__forced_ticks_now with-now)"
    FORCED_SET_FROM=$(( t - (now - SEND_TEXT_CR_SENT) * hz / 1000000 - hz / 50 ))
    FORCED_SET_TICKS=$(( t - (now - SEND_TEXT_CR_AT) * hz / 1000000 + hz / 2 ))
    __forced_ups_hooks
  fi
  now="${EPOCHREALTIME/./}"
  if __forced_hook_running "$FORCED_SET_TICKS" "$FORCED_SET_FROM"; then FORCED_SET_HOOK_AT=$now; return 1; fi
  [ $(( now - SEND_TEXT_CR_AT )) -ge "$(__sec_us "$SMART_COMPACT_CONT_SETTLE_SEC")" ] || return 1
  [ $(( now - SEND_SAME_SINCE )) -ge 1000000 ] && [ $(( now - FORCED_SET_HOOK_AT )) -ge 1000000 ]
}

# __forced_cont_standby: no flow has started since this compact's (the phase is still standby).
__forced_cont_standby() { __state_read "$SDIR"; [ "$SC_phase" = standby ]; }

# __forced_own_phase: the state read, and its phase still the one this follower was started in (its phase and
# phase_at, FORCED_FOLLOW_PHASE: a nudge's stash is restored while the planned flow is armed too); with none known,
# standby. Any other is a new flow's.
__forced_own_phase() {
  __state_read "$SDIR"
  if [ -n "${FORCED_FOLLOW_PHASE:-}" ]; then [ "$SC_phase|$SC_phase_at" = "$FORCED_FOLLOW_PHASE" ]; else [ "$SC_phase" = standby ]; fi
}

# __forced_cont_pause <1|0>: this follower's pid in box_wait_pid while it waits for a box (1), only while the phase is
# still its own (__forced_own_phase: standby, or armed for a nudge's stash), back to 0 (0): `smart-compact status`
# reads it as 繼續 not going out, or as copy mode waited out. Any other phase belongs to a new flow.
__forced_cont_pause() {
  local me=$BASHPID
  __lock "$LOCK" || return 0
  # (__box_wait_mark never takes over a live process's mark, and only clears its own)
  if __forced_own_phase || [ "$1" = 0 ]; then __box_wait_mark "$1" "$me" "$SDIR"; fi
  __unlock
}

# The window in which a 繼續 that keeps showing under the stash hint counts as blocked rather than not handled yet
# (Claude Code takes well under 0.1 s for an Enter), and the part of it the box must hold still.
SMART_COMPACT_CONT_SETTLE_SEC="${SMART_COMPACT_CONT_SETTLE_SEC:-2.5}"

# __forced_cont_look <backend words...>: FORCED_CL from one look after 繼續's Enter on the Ctrl+S path: back (a draft
# that is not 繼續, no stash hint: the stash came back), cont (exactly 繼續 under the hint), empty (an empty box
# under the hint: accepted, the stash not back), unsure (the box cannot be read, e.g. tmux's copy mode), other
# (anything else, e.g. text typed over the hint).
__forced_cont_look() {
  local st r hint want
  want="$(printf '%s' "$SMART_COMPACT_CONTINUE_TEXT" | LC_ALL=C tr -d ' \t\r\n')"
  FORCED_CL=other
  st="$(BOX_QUEUED_OK=1 __mux_inputbox_state "$@")"
  r="$(__mux_box_read "$2" "$3")" || return 0
  read -r hint _ <<< "${r%%$'\n'*}"
  case "$r" in *$'\n'*) r="${r#*$'\n'}" ;; *) r='' ;; esac
  r="${r//[$' \n']/}"
  case "$st" in
    unsure) FORCED_CL=unsure ;;
    draft)
      if [ "$r" = "$want" ]; then [ "$hint" != 1 ] || FORCED_CL=cont
      elif [ "$hint" != 1 ]; then FORCED_CL=back
      fi ;;
    empty|placeholder) [ "$hint" != 1 ] || FORCED_CL=empty ;;
  esac
}

# __forced_cont_unstash <backend words...>: a box that still shows exactly 繼續 under the stash hint (looked at once
# more right before the keys): Ctrl+E Ctrl+U clear it, and Ctrl+S on the empty box pops the draft back. 0: done.
__forced_cont_unstash() {
  __forced_cont_look "$@"
  [ "$FORCED_CL" = cont ] && __mux_key "$@" C-e C-u && __box_cleared "$@" && __mux_key "$@" C-s
}

# __forced_ticks_now [with-now]: clock ticks since boot, the unit of a process's start time in /proc/<pid>/stat; with-now,
# then the EPOCHREALTIME (no dot) read right with it.
__forced_ticks_now() {
  local up hz int frac at="${EPOCHREALTIME/./}"
  { read -r up _ < /proc/uptime; at="${EPOCHREALTIME/./}"; } 2>/dev/null || { echo "0${1:+ $at}"; return; }
  hz="$(getconf CLK_TCK 2>/dev/null)"; case "$hz" in ''|*[!0-9]*) hz=100 ;; esac
  int="${up%%.*}" frac=0
  [[ "$up" != *.* ]] || frac="${up#*.}"
  frac="${frac}00"
  echo "$(( (10#$int * 100 + 10#${frac:0:2}) * hz / 100 ))${1:+ $at}"
}

# Where the managed settings live (managed-settings.json and the managed-settings.d drop-ins).
SMART_COMPACT_MANAGED_DIR="${SMART_COMPACT_MANAGED_DIR:-/etc/claude-code}"

# __forced_ups_hooks: FORCED_UPS_CMDS, every UserPromptSubmit hook command Claude Code may run for this session (one
# per line, a newline inside a command as \x01; as written: Claude Code runs it as `/bin/sh -c <command>` without
# expanding anything first, not even ${CLAUDE_PLUGIN_ROOT}). From the managed settings and their drop-ins, the user
# and project settings (the project is claude's working directory), the settings of claude's `--settings <file|json>`,
# and the hooks of every enabled plugin (of every installed one when what is enabled cannot be told) and of every
# plugin claude was started with `--plugin-dir`: hooks/hooks.json, and plugin.json's own `hooks` (inline, or paths).
# FORCED_UPS_OK=0 when a file there cannot be parsed or jq is missing.
__forced_ups_hooks() {
  local c cfg cwd f l en i v r
  local q='.hooks.UserPromptSubmit[]?.hooks[]? | select(.type == "command") | .command | strings | gsub("\n"; "\u0001")'
  local -a files=() sets=() argv=() inline=() roots=()
  FORCED_UPS_CMDS='' FORCED_UPS_OK=1
  command -v jq >/dev/null 2>&1 || { FORCED_UPS_OK=0; return 0; }
  cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  c="$(__proc_claude_pid)"; cwd="$([ -n "$c" ] && readlink "/proc/$c/cwd" 2>/dev/null)"
  sets=("$SMART_COMPACT_MANAGED_DIR/managed-settings.json" "$SMART_COMPACT_MANAGED_DIR"/managed-settings.d/*.json
        "$cfg/settings.json" "$cfg/settings.local.json")
  [ -z "$cwd" ] || sets+=("$cwd/.claude/settings.json" "$cwd/.claude/settings.local.json")
  # (claude's own arguments: --settings <file|json>, --plugin-dir <dir>, also as --opt=<value>; a relative path is
  # from claude's working directory)
  if [ -n "$c" ] && { mapfile -d '' -t argv < "/proc/$c/cmdline"; } 2>/dev/null; then
    for ((i = 1; i < ${#argv[@]}; i++)); do
      case "${argv[i]}" in
        --settings|--plugin-dir) r="${argv[i]#--}" v="${argv[i + 1]:-}"; i=$((i + 1)) ;;
        --settings=*|--plugin-dir=*) r="${argv[i]%%=*}" r="${r#--}" v="${argv[i]#*=}" ;;
        *) continue ;;
      esac
      [ -n "$v" ] || continue
      if [ "$r" = settings ] && [[ "$v" =~ ^[[:space:]]*\{ ]]; then inline+=("$v"); continue; fi
      [ "${v:0:1}" = / ] || v="$cwd/$v"
      if [ "$r" = settings ]; then sets+=("$v"); else roots+=("$v"); fi
    done
  fi
  for f in "${sets[@]}"; do [ ! -e "$f" ] || files+=("$f"); done
  if [ -e "$cfg/plugins/installed_plugins.json" ]; then
    # (enabledPlugins of every settings file and inline --settings, `name@marketplace` set to true)
    en="$( [ "$(( ${#files[@]} + ${#inline[@]} ))" = 0 ] || { [ "${#files[@]}" = 0 ] || cat "${files[@]}"; printf '%s\n' "${inline[@]}"; } |
      jq -s '[.[] | .enabledPlugins? // {} | to_entries[] | select(.value == true) | .key]' 2>/dev/null)" || en=''
    if l="$(jq -r --argjson en "${en:-null}" '
        if (.plugins | type) == "object" and $en != null
        then .plugins | to_entries[] | select(.key as $k | $en | index($k)) | .value | .. | objects | .installPath? | strings
        else .. | objects | .installPath? | strings end' "$cfg/plugins/installed_plugins.json" 2>/dev/null)"; then
      while IFS= read -r f; do [ -z "$f" ] || roots+=("$f"); done <<< "$l"
    else
      FORCED_UPS_OK=0
    fi
  fi
  for r in "${roots[@]}"; do
    files+=("$r/hooks/hooks.json")
    [ -e "$r/.claude-plugin/plugin.json" ] || continue
    # (plugin.json's hooks: an object like hooks.json's `hooks` (C<command>), or one or more paths (P<path>))
    l="$(jq -r '.hooks // empty | if type == "object" then ((.hooks? // .) | {hooks: .} | '"$q"' | "C" + .)
        else ((if type == "string" then [.] elif type == "array" then . else [] end)[] | strings | "P" + .) end' \
        "$r/.claude-plugin/plugin.json" 2>/dev/null)" || { FORCED_UPS_OK=0; continue; }
    while IFS= read -r v; do
      case "$v" in
        C*) FORCED_UPS_CMDS+="${v#C}"$'\n' ;;
        P/*) files+=("${v#P}") ;;
        P?*) v="${v#P}"; files+=("$r/${v#./}") ;;
      esac
    done <<< "$l"
  done
  for f in "${files[@]}"; do
    [ -e "$f" ] || continue
    l="$(jq -r "$q" "$f" 2>/dev/null)" || { FORCED_UPS_OK=0; continue; }
    [ -z "$l" ] || FORCED_UPS_CMDS+="$l"$'\n'
  done
  for v in "${inline[@]}"; do
    l="$(jq -r "$q" <<< "$v" 2>/dev/null)" || { FORCED_UPS_OK=0; continue; }
    [ -z "$l" ] || FORCED_UPS_CMDS+="$l"$'\n'
  done
}

# __forced_hook_running <ticks> [<from ticks>]: 0 while claude (SC_CLAUDE_PID, or the nearest claude above; another
# session's claude never counts) runs one of the UserPromptSubmit hooks in FORCED_UPS_CMDS, a direct `/bin/sh -c <command>`
# child that started at or before <ticks> (and at or after <from ticks>). Without a hook list (FORCED_UPS_OK=0) any `/bin/sh -c` child counts: one too
# many only waits longer.
__forced_hook_running() {
  local c d st l x
  local -a f a
  c="$(__proc_claude_pid)"; [ -n "$c" ] || return 1
  for d in /proc/[0-9]*; do
    { read -r st < "$d/stat"; } 2>/dev/null || continue
    read -r -a f <<< "${st##*) }"
    [ "${f[1]}" = "$c" ] && [ "${f[0]}" != Z ] && [ "${f[19]:-0}" -le "$1" ] && [ "${f[19]:-0}" -ge "${2:-0}" ] 2>/dev/null || continue
    a=(); { mapfile -d '' -t a < "$d/cmdline"; } 2>/dev/null
    [ "${a[0]:-}" = /bin/sh ] && [ "${a[1]:-}" = -c ] && [ "${#a[@]}" = 3 ] || continue
    [ "${FORCED_UPS_OK:-0}" = 1 ] || return 0
    x="${a[2]//$'\n'/$'\x01'}"
    while IFS= read -r l; do [ -n "$l" ] && [ "$l" = "$x" ] && return 0; done <<< "$FORCED_UPS_CMDS"
  done
  return 1
}

# __forced_continue_stash <backend words...>: Ctrl+S, 繼續, and the draft back from the stash once the submit is
# accepted (at once when idle, once 繼續's hooks let it through while a turn runs). Looked at until
# SMART_COMPACT_CONT_SETTLE_SEC is over and the box held still for a second with no UserPromptSubmit hook left that
# claude started up to 0.5 s after the Enter (a slow hook keeps the box as it was): the draft back ends it; 繼續 still there
# under the hint through that second was blocked: cleared, the draft popped back, so a Ctrl+S of the user's
# never stashes 繼續 over it; an empty box under the hint through that second was accepted without the stash
# coming back: one Ctrl+S pops it. Past SMART_COMPACT_SEND_WAIT_SEC, or with claude gone, no key at all.
__forced_continue_stash() {
  local rc t0 now last='' since=0 settle f hold=1000000 ticks end
  BOX_ON_PAUSE=__forced_cont_pause __box_stash_send "$SMART_COMPACT_CONTINUE_TEXT" "$@"; rc=$?
  case "$rc" in
    0) ;;
    1)
      if [ "${BOX_COPY_GAVE_UP:-0}" = 1 ]; then
        __forced_note "Ctrl+S's wait gave up while the input box was in copy mode; looking at it again"
        __forced_continue_draft "$@"; return 0
      fi
      __forced_note "繼續 not sent (Ctrl+S did not empty the input box: the draft may be in the stash; empty the box, then Ctrl+S)"; return 0 ;;
    2) __forced_note "繼續 not sent (it did not go in; the draft is back in the input box)"; return 0 ;;
    *)
      if __forced_cont_unstash "$@"; then __forced_note "繼續 did not go out; cleared, the draft popped back out of the stash"
      else __forced_note "繼續 did not go out; the draft is in the stash: empty the input box, then Ctrl+S"
      fi
      return 0 ;;
  esac
  ticks=$(( $(__forced_ticks_now) + $(getconf CLK_TCK 2>/dev/null || echo 100) / 2 ))
  __forced_ups_hooks
  end=$(( $(date +%s) + SMART_COMPACT_SEND_WAIT_SEC ))
  settle="$SMART_COMPACT_CONT_SETTLE_SEC" f=''
  [[ "$settle" != *.* ]] || f="${settle#*.}"
  f="${f}000000" settle=$(( 10#${settle%%.*}0 / 10 * 1000000 + 10#${f:0:6} ))
  t0="${EPOCHREALTIME/./}"
  while :; do
    sleep 0.05
    __forced_cont_look "$@"
    [ "$FORCED_CL" = back ] && return 0
    # (the user went into copy mode: the box is judged afresh once it is left)
    if [ "$FORCED_CL" = unsure ] && __forced_copy_wait "$@"; then
      t0="${EPOCHREALTIME/./}" last='' since=0 end=$(( $(date +%s) + SMART_COMPACT_SEND_WAIT_SEC ))
      continue
    fi
    now="${EPOCHREALTIME/./}"
    [ "$FORCED_CL" = "$last" ] || { last="$FORCED_CL" since=$now; }
    # (the box counts only once it held still for a second with no such hook left: Claude Code acts on a hook's
    # answer right after the hook ends)
    if __forced_hook_running "$ticks"; then since=$now; fi
    if [ $(( now - t0 )) -ge "$settle" ] && [ $(( now - since )) -ge "$hold" ]; then break; fi
    if [ "$(date +%s)" -ge "$end" ] || ! __proc_claude_alive; then
      __forced_note "the draft did not come back after 繼續 (a hook still ran, or claude is gone): it is in the stash (empty the input box, then Ctrl+S)"
      return 0
    fi
  done
  case "$last" in
    cont)
      if __forced_cont_unstash "$@"; then __forced_note "繼續 was blocked; cleared, the draft popped back out of the stash"
      else __forced_note "繼續 was blocked; the draft is in the stash: empty the input box, then Ctrl+S"
      fi ;;
    empty)
      __forced_cont_look "$@"
      if [ "$FORCED_CL" = empty ] && __mux_key "$@" C-s; then __forced_note "繼續 sent; the draft did not come back by itself and was popped back out of the stash"
      else __forced_note "繼續 sent; the draft is in the stash: empty the input box, then Ctrl+S"
      fi ;;
    *) __forced_note "the draft did not come back after 繼續: it is in the stash (empty the input box, then Ctrl+S)" ;;
  esac
}

# __forced_spawn_after <how> <backend words...>: __forced_after in a follower that outlives the hook. It holds none
# of the hook's file descriptors, because Claude Code waits for them to close before it counts the
# hook as over and puts a stash back. claude is resolved here, while the parents still exist. It runs
# in a process group of its own and ignores SIGHUP, so a kill aimed at the hook's group or the end
# of the terminal does not take it along; TERM still ends it.
__forced_spawn_after() {
  local cpid cstart ph
  FORCED_HOOK_PID=$PPID FORCED_FLOW_PID=$$
  cpid="$(__proc_claude_pid)"
  cstart="$([ -n "$cpid" ] && __proc_start "$cpid")"
  # (the phase this follower's work belongs to: any change of it later is a new flow, __forced_copy_wait)
  ph="$(__state_read "$SDIR"; printf '%s|%s' "$SC_phase" "$SC_phase_at")"
  ( set -m
    ( trap - EXIT TERM; trap '' HUP; __RC_FILE=''; __FORCED_IN_CS=0 FORCED_IN_FOLLOWER=1 FORCED_FOLLOW_PHASE="$ph"
      SC_CLAUDE_PID="$cpid" SC_CLAUDE_START="$cstart"
      echo "smart-compact: restore follower started (pid $BASHPID)" >&2
      __forced_after "$@"; echo "smart-compact: restore follower done" >&2 ) \
      </dev/null >>"$SDIR/smart-compact-restore.log" 2>&1 & ) </dev/null >/dev/null 2>&1
}

# __forced_resume <backend words...>: after the switch. A stash goes to the follower; a blocked prompt is
# handled here. 繼續 only when it is owed (interrupted): the main agent was interrupted, or the planned flow had asked
# the agents to stop (and the user had not paused it) when a subagent started this flow. Otherwise a main agent waiting for background work is woken
# by their hand-back. It goes into an empty box, or past a draft by a follower (__forced_continue_draft).
# The planned flow takes 繼續 as its own only in continuing, which it cannot be in after this flow's compact.
__forced_resume() {
  local box
  box="$(__mux_inputbox_state "$@")"
  if [ "$box" = queued ]; then __forced_queued_note "$(__forced_prompt_not_back now 0)"; return 0; fi
  if [ "$FORCED_draft_mode" = stash ]; then __forced_spawn_after restore "$@"; return 0; fi
  if [ "$FORCED_had_prompt" = 1 ]; then __forced_after now "$@"; return 0; fi
  [ "$FORCED_was_interrupted" = 1 ] || return 0
  case "$box" in
    empty|placeholder)
      if __forced_still empty "$@"; then BOX_ON_PAUSE=__forced_cont_pause __mux_send "$@" "$SMART_COMPACT_CONTINUE_TEXT" || true
      else __forced_note "繼續 not sent (input box: $FORCED_STILL)"
      fi ;;
    # (a dialog or a box that cannot be read now may clear up: the follower looks again)
    draft|dialog|unsure) __forced_spawn_after continue "$@" ;;
    *) __forced_note "繼續 not sent (input box: $box)" ;;
  esac
}

FORCED_HOLD_FAILED=''

# __forced_hold_foreign: a PostCompact of a compact that is not this flow's own (the user's, Claude Code's,
# or one another session sent; story 14). The planned flow's own compact looks the same from FORCED_*, so
# the raw state is read under the lock: only standby is held, as waiting with kind=forced, held=1 and
# pc_pid this process (for `smart-compact unhold`, the signal handler and the statusline). Whatever ends
# the hold, nothing of this flow's own is sent: the user's next word continues the session. A prompt
# blocked while it waits is read in the same lock that goes back to standby, so one blocked a moment
# later finds standby and passes the gate. No board: nothing happens.
__forced_hold_foreign() {
  local go=0
  [ -n "$SDIR" ] || return 0
  if ! __round_exists; then __forced_foreign_draft; return 0; fi
  trap __forced_on_signal TERM HUP
  __ON_SIGNALS_RELEASED=__forced_cs_leave
  __forced_cs_lock || return 0
  __state_read "$SDIR"
  if [ "$SC_phase" != standby ]; then __unlock; __forced_cs_leave; __forced_foreign_draft; return 0; fi
  __forced_read
  __forced_phase waiting
  FORCED_pc_pid=$$ FORCED_held=1
  __forced_write
  __unlock
  __forced_cs_leave
  # (no lock is held while waiting)
  __round_hold __forced_wait_ok FORCED_HOLD_FAILED || true
  __forced_cs_lock || return 0
  __forced_read
  if [ "$FORCED_phase" = waiting ]; then
    # (before going idle, which deletes PROMPT_FILE and DRAFT_FILE)
    if __proc_claude_alive; then
      go=1 FORCED_had_prompt=0 FORCED_prompt='' FORCED_prompt_images='' FORCED_prompt_hook=''
      if [ -r "$PROMPT_FILE" ]; then
        FORCED_had_prompt=1; FORCED_prompt="$(cat "$PROMPT_FILE" 2>/dev/null)"
        FORCED_prompt_images="$(cat "$PROMPT_IMAGES_FILE" 2>/dev/null)"
        FORCED_prompt_hook="$(cat "$PROMPT_HOOK_FILE" 2>/dev/null)"
      fi
      # (only a nudge's file counts)
      __box_draft_read "$DRAFT_FILE" || DF_rid=''
    fi
    __forced_phase idle
    __forced_write
  fi
  __unlock
  # Signals stay deferred through the send, so text and CR go out as a unit.
  [ "$go" = 0 ] || __forced_foreign_after
  __forced_cs_leave
}

# __forced_hold_prompt: a prompt while a PostCompact waits is kept and blocked, only while it still waits
# (checked under the lock that PostCompact reads the file in); else 1 and it passes the gate. The prompt
# takes 繼續's place (interrupted=0). Claude Code puts the prompt back only once the whole hook (the
# entry, which waits for the planned flow too) is over, and the wait can end before that, so the
# entry's pid and start time go into PROMPT_HOOK_FILE.
__forced_hold_prompt() {
  local tmp hook=''
  case "$({ tr '\0' ' ' < "/proc/$PPID/cmdline"; } 2>/dev/null)" in
    *smart-compact.sh*) hook="$PPID $(__proc_start "$PPID")" ;;
  esac
  __lock "$LOCK" || return 1
  __forced_read
  if [ "$FORCED_phase" != waiting ]; then __unlock; return 1; fi
  tmp="$(mktemp "$PROMPT_FILE.XXXXXX" 2>/dev/null)" \
    && { printf '%s' "$(__hook_field prompt)" > "$tmp" && mv -f "$tmp" "$PROMPT_FILE" || { rm -f "$tmp"; false; }; } 2>/dev/null \
    || { __unlock; return 1; }
  __forced_keep_images
  rm -f "$PROMPT_HOOK_FILE" 2>/dev/null
  if [ -n "$hook" ]; then
    tmp="$(mktemp "$PROMPT_HOOK_FILE.XXXXXX" 2>/dev/null)" \
      && { printf '%s\n' "$hook" > "$tmp" && mv -f "$tmp" "$PROMPT_HOOK_FILE" || rm -f "$tmp"; } 2>/dev/null
  fi
  if [ "$FORCED_interrupted" = 1 ]; then FORCED_interrupted=0; __forced_write; fi
  __unlock
  __emit_block "$SMART_COMPACT_BLOCK_REASON"
}

# __forced_foreign_draft: the draft another session's nudge stashed out of the box. Only a nudge's file
# (with a round stamp) counts; it is used once and deleted.
__forced_foreign_draft() {
  __box_draft_read "$DRAFT_FILE" || return 0
  [ -n "$DF_rid" ] || return 0
  rm -f "$DRAFT_FILE" 2>/dev/null
  FORCED_had_prompt=0 FORCED_prompt=''
  __forced_foreign_after
}

# __forced_foreign_after: what goes back into the box after a foreign compact: the nudge's stashed draft (checked
# as the forced flow's stash is, a stale one too: the board is another round or it is COMPACT_TTL old) and a prompt blocked
# while the hold waited (by the blocked prompt's rules). No 繼續: this flow did not stop the agent.
__forced_foreign_after() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local backend $__RB_VARS
  local -a bw
  FORCED_was_interrupted=0 FORCED_draft_mode='' FORCED_draft_readable=0 FORCED_draft_rows='' FORCED_draft_stale=0 FORCED_STASH_HELD=0
  backend="$(__mux_backend)"
  read -r -a bw <<< "$backend"
  if [ -n "$DF_rid" ]; then
    __round_read
    # (a nudge that sent the draft left the user's stash in its slot)
    [ "$DF_mode" != send ] || FORCED_STASH_HELD=1
    if [ "$DF_mode" = retype ] || [ "$DF_mode" = retype-pending ]; then
      __forced_legacy_draft_note
    elif [ "$DF_mode" = stash ] && [ "${bw[0]:-}" = tmux ]; then
      FORCED_draft_mode="$DF_mode" FORCED_draft_readable="$DF_readable" FORCED_draft_rows="$DF_rows" FORCED_draft_stale=0
      if { [ "$RB_exists" = 1 ] && [ "$RB_id" != "$DF_rid" ]; } || [ $(( $(date +%s) - DF_at )) -ge "$SMART_COMPACT_COMPACT_TTL_SEC" ]; then
        FORCED_draft_stale=1
      fi
    fi
  fi
  [ "$FORCED_had_prompt" != 1 ] || __forced_prompt_hook_wait "${bw[@]}" || FORCED_had_prompt=0
  [ -n "$FORCED_draft_mode" ] || [ "$FORCED_had_prompt" = 1 ] || return 0
  [ -n "$backend" ] || return 0
  FORCED_CMP=''
  __forced_resume "${bw[@]}"
}

# __forced_legacy_draft_note: a nudge's draft file from a version that cleared the draft out of the box
# (`retype`, `retype-pending`): its `saved=` copy, or else its `text=`, kept in a copy, is named in a note,
# so the user finds a draft that may never have been typed back. Nothing is typed.
__forced_legacy_draft_note() {
  local l saved='' text='' got=0 f b
  while IFS= read -r l; do
    case "$l" in
      saved=*) [ -n "$saved" ] || saved="${l#saved=}" ;;
      text=*) [ -n "$text" ] || { text="${l#text=}"; got=1; } ;;
      *) break ;;
    esac
  done <<< "$DF_rows"
  b="${saved##*/}"
  if [ -n "$saved" ] && [ "${saved%/*}" = "$SDIR" ] && [[ "$b" == smart-compact-draft-saved.?* ]] && [[ "$b" != *..* ]] && [ -f "$saved" ]; then
    f="$saved"
  elif [ "$got" = 1 ]; then
    # (\\ is a backslash, \n a newline)
    text="${text//\\\\/$'\x01'}"; text="${text//\\n/$'\n'}"; text="${text//$'\x01'/\\}"
    f="$(__draft_save "$text")"
  else
    return 0
  fi
  __forced_note "a nudge of an older version moved the draft out of the input box; it is kept in ${f:-<nowhere: the copy could not be written>}"
}

# __forced_prompt_hook_wait <backend words...>: until the hook that blocked the prompt is over, Claude Code
# still shows it as queued. Waits up to SMART_COMPACT_PROMPT_HOOK_WAIT_SEC (a reused pid counts as over),
# then up to 1 s for the box to be redrawn. 1 with a note when it has not ended by then.
__forced_prompt_hook_wait() {
  local pid start end i
  read -r pid start _ <<< "${FORCED_prompt_hook:-}"
  case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  end=$(( $(date +%s) + SMART_COMPACT_PROMPT_HOOK_WAIT_SEC ))
  while kill -0 "$pid" 2>/dev/null && [ "$(__proc_start "$pid")" = "$start" ]; do
    if [ "$(date +%s)" -ge "$end" ]; then
      __forced_prompt_note "its UserPromptSubmit hook did not end" "$(__forced_prompt_not_back now 0)"
      return 1
    fi
    sleep 0.1
  done
  for ((i = 0; i < 10; i++)); do
    [ "$(__mux_inputbox_state "$@")" = queued ] || break
    sleep 0.1
  done
  return 0
}

# A compact of this flow waits for the round and a usable account, then resumes; any other is held.
__on_post_compact() {
  __round_mark "$SMART_COMPACT_SELF" compacted "$(date +%s)"   # before anything waits (see __on_precompact)
  __forced_step
  if [ "$FORCED_phase" != compacting ]; then __forced_hold_foreign; return 0; fi
  __forced_after_compact
}

# A compact that failed (the entry lets only that StopFailure through): this session is not compacted this round, so
# nobody waits for it or sends it /compact again. This flow's own goes on as after the compact, with
# SMART_COMPACT_FAILED_TEXT in 繼續's place; any other session only gets a nudge's stashed draft back.
__on_compact_failed() {
  __round_mark "$SMART_COMPACT_SELF" skipped "$(date +%s)"
  __forced_step
  if [ "$FORCED_phase" != compacting ]; then __forced_foreign_draft; return 0; fi
  SMART_COMPACT_CONTINUE_TEXT="$SMART_COMPACT_FAILED_TEXT" FORCED_AFTER_WHAT='the compact failed'
  __forced_after_compact
}

__forced_after_compact() {
  local rc backend
  local -a bw
  [ -z "${SMART_COMPACT_SPENT:-}" ] || __compact_mark_spent $SMART_COMPACT_SPENT
  trap __forced_on_signal TERM HUP
  __ON_SIGNALS_RELEASED=__forced_cs_leave
  __forced_cs_lock || return 0
  __forced_read
  if [ "$FORCED_phase" != compacting ]; then __unlock; __forced_cs_leave; return 0; fi
  __forced_phase waiting
  FORCED_pc_pid=$$
  __forced_write
  __unlock
  __forced_cs_leave

  # A helper error (rc 3) resumes anyway, like the planned flow's PostCompact.
  __gate __forced_wait_ok; rc=$?
  [ "$rc" = 4 ] && return 0
  # A round still on holds the follow-up key until it is over.
  __round_hold __forced_wait_ok FORCED_HOLD_FAILED; rc=$?
  [ "$rc" = 4 ] && return 0
  __forced_wait_ok || return 0

  backend="$(__mux_backend)"
  __forced_cs_lock || return 0
  __forced_read
  if [ "$FORCED_phase" != waiting ]; then __unlock; __forced_cs_leave; return 0; fi
  # (in the lock that goes idle, which deletes the files: a prompt blocked while it waited is read here)
  FORCED_had_prompt=0 FORCED_prompt='' FORCED_prompt_images='' FORCED_prompt_hook='' FORCED_draft_mode='' FORCED_draft_readable=0 FORCED_draft_rows='' FORCED_STASH_HELD=0
  if [ -r "$PROMPT_FILE" ]; then
    FORCED_had_prompt=1; FORCED_prompt="$(cat "$PROMPT_FILE" 2>/dev/null)"
    FORCED_prompt_images="$(cat "$PROMPT_IMAGES_FILE" 2>/dev/null)"
    FORCED_prompt_hook="$(cat "$PROMPT_HOOK_FILE" 2>/dev/null)"
  fi
  if [ -r "$DRAFT_FILE" ]; then
    FORCED_draft_mode="$(sed -n '1s/^mode=//p' "$DRAFT_FILE" 2>/dev/null)"
    FORCED_draft_readable="$(sed -n '2s/^readable=//p' "$DRAFT_FILE" 2>/dev/null)"
    # (a stamp line, which only a nudge's file has, is not a row)
    FORCED_draft_rows="$(sed '1,2d; 3{/^round=[^ ]* at=[0-9]*$/d}' "$DRAFT_FILE" 2>/dev/null)"
    # (a sent draft is back already: nothing to compare; the user's stash stayed in its slot)
    if [ "$FORCED_draft_mode" = send ]; then FORCED_draft_mode='' FORCED_draft_rows='' FORCED_STASH_HELD=1; fi
  fi
  # Idle first: the text sent below must find no flow running. Going idle
  # clears interrupted, so __forced_resume reads the copy.
  FORCED_was_interrupted="$FORCED_interrupted"
  __forced_phase idle
  __forced_write
  __unlock
  # Signals stay deferred through the send, so text and CR go out as a unit.
  if [ -n "$backend" ]; then
    read -r -a bw <<< "$backend"
    [ "$FORCED_had_prompt" != 1 ] || __forced_prompt_hook_wait "${bw[@]}" || FORCED_had_prompt=0
    if [ "$FORCED_had_prompt" = 1 ] || [ -n "$FORCED_draft_mode" ] || [ "$FORCED_was_interrupted" = 1 ]; then
      __forced_resume "${bw[@]}"
    fi
  fi
  __forced_cs_leave
}

# Sourced (the tests do), this file only defines its functions.
if [ "${BASH_SOURCE[0]}" != "$0" ]; then return 0; fi
__rc_file_setup

INPUT="$(cat)"

EVENT="$(__hook_field hook_event_name)"
SMART_COMPACT_SELF="$(__hook_field session_id)"
SDIR="$(__session_dir "$(__hook_field transcript_path)" "$(__hook_field session_id)")"
BOX_COPY_MODE_DIR="$SDIR"
STATE_FILE="$SDIR/smart-compact-state"
LOCK="$SDIR/smart-compact-state.lock"
PROMPT_FILE="$SDIR/smart-compact-prompt"
# The blocked prompt's image paths (attachments[].file_path), one per line, next to PROMPT_FILE.
PROMPT_IMAGES_FILE="$SDIR/smart-compact-prompt-images"
# The draft this flow stashed with Ctrl+S before its /compact (format in docs/smart-compact.md).
DRAFT_FILE="$SDIR/smart-compact-draft"
# `<pid> <start>` of the entry that ran the UserPromptSubmit hook which blocked a prompt while a PostCompact waited.
PROMPT_HOOK_FILE="$SDIR/smart-compact-prompt-hook"

case "$EVENT" in
  PreToolUse) __on_pre_tool_use ;;
  UserPromptSubmit) __on_prompt ;;
  PostToolUse) __on_post_tool_use ;;
  Stop) __on_stop ;;
  PreCompact) __on_precompact ;;
  PostCompact) __on_post_compact ;;
  StopFailure) __on_compact_failed ;;
  SessionStart) __on_session_start ;;
esac

exit 0
