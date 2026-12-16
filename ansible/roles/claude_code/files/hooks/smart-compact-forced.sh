#!/usr/bin/env bash
# The forced switch flow of smart compact, run by smart-compact.sh (the hook
# Claude Code calls; this script is never registered on its own): smart-compact.sh
# runs it on PreToolUse, UserPromptSubmit, PostToolUse, Stop, PreCompact,
# PostCompact and SessionStart, in parallel with the planned flow.
# PreToolUse/UserPromptSubmit gate (sleep, never deny) until the active
# cswap-managed account is under the rate-limit threshold. What "usable"
# means is decided by ../hwap-helper.sh, which statusline.sh shares.
# When the helper names another account to switch to and the session runs in
# tmux or screen, the switch waits for a compact instead (compact-before-switch
# flow): /compact is typed into the input box, the agent is asked to stop, and
# PostCompact switches and resumes. Without a multiplexer the switch happens
# at once, as before. The flow is described in docs/superpowers/specs/
# 2026-11-19-hwap-compact-before-switch-design.md; it shares the state file and
# lock with the planned switch flow (smart-compact-planned.sh), see below.
# (That doc predates the shared state: its meeting-point section no longer applies.)
# UserPromptSubmit/Stop also stamp turn_start/turn_stop for the
# statusline's turn-duration display — always AFTER the gate clears, so
# time spent waiting never counts as part of the turn's duration.
set -u

# The rc file of smart-compact.sh (#78): the entry hands this flow a path in
# SMART_COMPACT_RC_FILE and prefers the code written there over what its `wait`
# reports, which can be wrong when a signal races with this flow's exit.
# The function below shadows the `exit` builtin on purpose: every exit of this
# flow, a signal handler's `exit 1` and any exit added later included, stores
# its code in __RC_CODE before it sets __RC_EXITING, and the EXIT trap writes
# __RC_CODE (not $?) only when __RC_EXITING is set. A fatal signal this flow
# does not trap also runs the EXIT trap, with a stale $? and no `exit` call, so
# nothing is written and the entry keeps `wait`'s 128+n. One that lands inside
# the function itself still finds the chosen code. Run on its own (no
# SMART_COMPACT_RC_FILE) this writes nothing. The variable is not passed on to
# the programs this flow starts.
__RC_FILE="${SMART_COMPACT_RC_FILE-}" __RC_EXITING=0 __RC_CODE=
unset SMART_COMPACT_RC_FILE
exit() { local rc=$?; __RC_CODE="${1:-$rc}"; __RC_EXITING=1; builtin exit "$__RC_CODE"; }
[ -z "$__RC_FILE" ] || trap '[ "$__RC_EXITING" = 0 ] || { printf "%s\n" "$__RC_CODE" > "$__RC_FILE"; } 2>/dev/null' EXIT

# Relative to this script (~/.claude/hooks/), so a moved ~/.claude keeps working.
# The library holds the gate and finds hwap-helper.sh next to itself.
LIB="$(dirname "${BASH_SOURCE[0]}")/../smart-compact-common.sh"
# shellcheck source=../smart-compact-common.sh
if [ -r "$LIB" ]; then
  . "$LIB"
else
  echo "smart-compact: smart-compact-common.sh not found" >&2
  exit 1
fi

# ---- the input box's text, laid out the way Claude Code wraps it (#96) ----
# __box_render <width> < text: the rows the input box shows for the text, one
# per line (see above).
__box_render() {
  IC_TXT="$(cat; printf x)" IC_W="$1" LC_ALL=C awk "$__BOX_AWK_U8"'
    BEGIN { u8init(); t = ENVIRON["IC_TXT"]; t = substr(t, 1, length(t) - 1)
      w = ENVIRON["IC_W"] + 0; if (w < 2) w = 2
      m = layout(t, w); for (k = 1; k <= m; k++) print ROWS[k] }'
}

__field() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$INPUT" | jq -r --arg k "$1" '.[$k] // empty' 2>/dev/null
  else
    local py=""
    if command -v python3 >/dev/null 2>&1; then py=python3
    elif command -v python >/dev/null 2>&1; then py=python
    fi
    [ -z "$py" ] && { printf ''; return; }
    HWAP_INPUT="$INPUT" HWAP_KEY="$1" "$py" - <<'PYEOF' 2>/dev/null
import json, os
d = json.loads(os.environ.get('HWAP_INPUT', '{}') or '{}')
print(d.get(os.environ.get('HWAP_KEY', ''), ''), end='')
PYEOF
  fi
}

__stamp_turn() {
  [ -n "$SDIR" ] || return 0
  mkdir -p "$SDIR"
  date +%s > "$SDIR/$1"
}

# ---- state: <session dir>/smart-compact-state, shared with the planned flow ----
# One file and one lock for both flows (see common-helpers.sh). This flow keeps
# its phase there as kind=forced and sees the HW_* variables below: a phase the
# planned flow owns (or none) reads as HW_phase=idle. Writers hold HW_LOCK
# around read -> change -> write, and __hw_write re-reads the whole file under
# that lock before it puts the HW_* on top, so what the planned flow wrote
# meanwhile (dirty, skip, armed_*, its own phase) is kept.

# __hw_read: HW_* from the file (idle when it is missing or not this flow's).
__hw_read() {
  HW_phase=idle HW_phase_at=0 HW_stop_pending=0 HW_interrupted=0 HW_pc_pid='' HW_held=0 HW_ahead=0 HW_box_wait_pid=0 HW_box_wait_start=0
  [ -n "$SDIR" ] && [ -r "$HW_STATE" ] || return 0
  __state_read "$SDIR"
  __forced_owns || return 0
  HW_phase="$IC_phase" HW_phase_at="$IC_phase_at" HW_stop_pending="$IC_stop_pending" HW_interrupted="$IC_interrupted"
  [ "$IC_pc_pid" = 0 ] || HW_pc_pid="$IC_pc_pid"
  HW_held="$IC_held" HW_ahead="$IC_ahead" HW_box_wait_pid="$IC_box_wait_pid" HW_box_wait_start="$IC_box_wait_start"
  return 0
}

# __hw_write: the caller holds HW_LOCK and has changed the HW_* since its last
# __hw_read. A phase other than idle is written with kind=forced and this flow's
# fields. Idle ends this flow's phase (standby, kind and its fields cleared)
# only when the file still says it is this flow's; a phase the planned flow owns
# is left as it is.
__hw_write() {
  [ -n "$SDIR" ] || return 1
  __state_read "$SDIR"
  if [ "$HW_phase" != idle ]; then
    IC_phase="$HW_phase" IC_kind=forced IC_phase_at="$HW_phase_at"
    IC_stop_pending="$HW_stop_pending" IC_interrupted="$HW_interrupted" IC_pc_pid="${HW_pc_pid:-0}" IC_held="$HW_held" IC_ahead="$HW_ahead"
    IC_box_wait_pid="$HW_box_wait_pid" IC_box_wait_start="$HW_box_wait_start"
  elif [ "$IC_kind" = forced ]; then
    # (the window's skip, /smart-compact-skip, is not this flow's: it stays)
    IC_phase=standby IC_kind='' IC_phase_at="$HW_phase_at"
    # a pause flag given while this flow ran takes the account and windows of now (see __phase_set)
    [ "$IC_pause" != 1 ] || [ -n "$IC_pause_obs" ] || IC_pause_obs="$(__obs_now)"
    IC_stop_pending=0 IC_interrupted=0 IC_pc_pid=0 IC_held=0 IC_ahead=0 IC_box_wait_pid=0 IC_box_wait_start=0
  else
    return 0
  fi
  __state_write "$SDIR"
}

# __hw_phase <new>: changes the HW_* variables only (the caller writes).
# Back to idle forgets everything the flow carried, the blocked prompt too.
# held (a waiting that holds a compact of neither flow, see __hw_hold_foreign) belongs to
# one `waiting`, so any other phase clears it; the caller that holds sets it after this call.
# ahead (a message queued before this flow's /compact, #106) belongs to `queued` the same way, and
# box_wait_pid (the follower that has yet to type the /compact, see __hw_start) to queued and stopping.
__hw_phase() {
  HW_phase="$1"
  HW_phase_at="$(date +%s)"
  [ "$1" = waiting ] || HW_held=0
  [ "$1" = queued ] || HW_ahead=0
  case "$1" in queued|stopping) ;; *) HW_box_wait_pid=0 HW_box_wait_start=0 ;; esac
  if [ "$1" = idle ]; then
    HW_stop_pending=0 HW_interrupted=0 HW_pc_pid=''
    rm -f "$HW_PROMPT" "$HW_DRAFT" "$HW_PROMPT_HOOK" 2>/dev/null
  fi
  return 0
}

# __hw_expired: on the HW_* the caller just read under the lock. true when
# the phase outlived its timeout. The rule is __forced_expired's in
# common-helpers.sh, shared with the statusline.
__hw_expired() {
  __forced_expired "$(date +%s)" "$HW_phase" "$HW_phase_at" "$HW_pc_pid" "$HW_box_wait_pid" "$HW_box_wait_start"
}

# __hw_step: every event (but PostToolUse's fast path) first reads the state
# and lets an expired phase go back to idle. Leaves the state in HW_*. Only a
# phase of this flow can expire, so the lock is taken only for one.
__hw_step() {
  HW_phase=idle HW_stop_pending=0 HW_interrupted=0 HW_held=0 HW_ahead=0 HW_box_wait_pid=0 HW_box_wait_start=0
  [ -n "$SDIR" ] && [ -e "$HW_STATE" ] || return 0
  __hw_read
  [ "$HW_phase" != idle ] || return 0
  __lock "$HW_LOCK" || return 0
  __hw_read
  if __hw_expired; then __hw_phase idle; __hw_write; fi
  __unlock
}

# ---- output ----
__json_str() { local t="${1//\\/\\\\}"; printf '%s' "${t//\"/\\\"}"; }
__emit_context() {
  printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"%s"}}\n' "$1" "$(__json_str "$2")"
}
__emit_block() {
  printf '{"decision":"block","reason":"%s"}\n' "$(__json_str "$SMART_COMPACT_BLOCK_REASON")"
}

# __hw_deliver_stop <event>: a subagent started the flow while the main agent
# may be busy; the main agent's next tool event (or prompt) carries the stop
# request. Delivering it means the main agent was interrupted: interrupted=1,
# so PostCompact sends 繼續.
__hw_deliver_stop() {
  [ "$HW_stop_pending" = 1 ] && [ -z "$(__field agent_id)" ] || return 0
  __lock "$HW_LOCK" || return 0
  __hw_read
  if [ "$HW_stop_pending" != 1 ]; then __unlock; return 0; fi
  HW_stop_pending=0 HW_interrupted=1
  __hw_write
  __unlock
  __emit_context "$1" "$SMART_COMPACT_STOP_TEXT"
}

# __hw_prompt_queued: a prompt that finds this flow's phase queued (closing review of #92). Its
# UserPromptSubmit fires at Enter while a turn runs (#102), so the message is queued in Claude Code too, and
# one the user sent after __hw_last_look's capture but before /compact was typed went in ahead of the
# /compact without any look seeing it: ahead=1, under the lock, like a message __hw_start saw (see
# __on_stop). One sent after the /compact is behind it, and ahead=1 then only keeps queued through the
# next Stop instead of moving on to stopping: the /compact runs while queued all the same (__on_precompact).
# A stop request waiting for the main agent (stop_pending, __hw_deliver_stop) goes out in the same write.
# In any other phase only the stop request is delivered.
__hw_prompt_queued() {
  local changed=0 emit=0
  [ "$HW_phase" = queued ] || { __hw_deliver_stop UserPromptSubmit; return 0; }
  __lock "$HW_LOCK" || return 0
  __hw_read
  if [ "$HW_phase" = queued ] && [ "$HW_ahead" != 1 ]; then HW_ahead=1 changed=1; fi
  if [ "$HW_stop_pending" = 1 ] && [ -z "$(__field agent_id)" ]; then HW_stop_pending=0 HW_interrupted=1 changed=1 emit=1; fi
  [ "$changed" = 0 ] || __hw_write
  __unlock
  [ "$emit" = 0 ] || __emit_context UserPromptSubmit "$SMART_COMPACT_STOP_TEXT"
}

# ---- a draft in the input box (#96) ----
# Claude Code's Ctrl+S is a one-slot stash: it moves the box's text there,
# and puts it back after the next submit (an idle /compact: after the compact
# and PostCompact are over; a /compact queued while busy: at once). Pressed
# on an empty box it pops the stash instead, so it goes out at most once per
# start, only after this hook won the state lock.

# __hw_draft_plan <backend words...>: how the box gets empty before /compact,
# in HW_PLAN and the HW_DRAFT_* (__box_plan, common-helpers.sh). What
# __box_plan cannot decide yet (a hinted draft that cannot be read whole, an
# open dialog) is waited out: the box is checked again every
# SMART_COMPACT_BOX_POLL_SEC until it leaves that state, for as long as claude
# lives. On screen (#99) the hardcopy keeps one byte per character, so the
# rows are never the text: __box_plan stashes a draft (readable=0, nothing
# compared later), and one under a stash hint is waited out, as it can be
# neither stashed nor read back.
# 1: the box cannot be read (unsure, no rows), or claude is gone.
__hw_draft_plan() {
  local rc
  while :; do
    __box_plan "$@"; rc=$?
    [ "$rc" = 2 ] || return "$rc"
    __proc_claude_alive || return 1
    sleep "$SMART_COMPACT_BOX_POLL_SEC"
  done
}

# __hw_draft_write: HW_DRAFT from HW_PLAN and the HW_DRAFT_* (none: no file).
__hw_draft_write() { __box_draft_write "$HW_DRAFT"; }

# __hw_act <backend words...>: empties the box as HW_PLAN says and types
# /compact (__box_stash_send, __box_retype_send). Non-zero when the box did
# not get empty or /compact could not be submitted, with the draft left where
# the user finds it: 3 (their rc) when /compact went in but its CR did not,
# so the draft is still in the stash (or was not typed back) and HW_DRAFT is
# the only copy of its rows. Before a retype clears anything, the box is read again: the user
# may have typed since __hw_draft_plan looked. Changed rows are planned again
# (which can wait, or turn into a stash or nothing to clear) and HW_DRAFT is
# rewritten, so what goes back is what is there now.
# Right before /compact is typed, one last look (__hw_last_look) notes a message the user queued since
# __hw_start looked (#106).
__hw_act() {
  local compact="/compact $SMART_COMPACT_FORCED_COMPACT_TEXT" now try
  local BOX_BEFORE_SUBMIT="${HW_BEFORE_SUBMIT:-__hw_last_look}"
  case "$HW_PLAN" in
    none) "$BOX_BEFORE_SUBMIT" "$@" || return 2; __mux_send "$@" "$compact" ;;
    stash) __box_stash_send "$compact" "$@" ;;
    retype)
      for ((try = 0; ; try++)); do
        now="$(__hw_box_rows "$@")" || return 1
        [ "$now" = "$HW_DRAFT_ROWS" ] && break
        [ "$try" -lt 3 ] || return 1
        __hw_draft_plan "$@" || return 1
        __hw_draft_write
        [ "$HW_PLAN" = retype ] || { __hw_act "$@"; return; }
      done
      __box_retype_send "$compact" "$@" ;;
    *) return 1 ;;
  esac
}

# __hw_last_look <backend words...>: HW_LATE_QUEUED=1 when the box reads queued right now (the
# queued message counted, unlike BOX_QUEUED_OK's reading), else 0.
HW_LATE_QUEUED=0
__hw_last_look() {
  HW_LATE_QUEUED=0
  [ "$(BOX_QUEUED_OK=0 __mux_inputbox_state "$@")" != queued ] || HW_LATE_QUEUED=1
  return 0
}

# __hw_late_ahead: a message queued between __hw_start's look and the /compact (HW_LATE_QUEUED from
# the last look, #106): the /compact went in behind it, so the phase gets ahead=1 after all. The write
# comes after the /compact so that the look stays right before it; a Stop that came in between (the
# turn before that message ended) already moved queued on to stopping, which goes back to queued with
# ahead used up, as that Stop would have left it. Only while this flow's phase is still one of them.
__hw_late_ahead() {
  __lock "$HW_LOCK" || return 0
  __state_read "$SDIR"
  if [ "$IC_kind" = forced ]; then
    case "$IC_phase" in
      queued) IC_ahead=1; __state_write "$SDIR" ;;
      stopping) IC_phase=queued IC_phase_at="$(date +%s)" IC_ahead=0; __state_write "$SDIR" ;;
    esac
  fi
  __unlock
}

# __hw_start <main|sub|prompt|handback>: starts the compact-before-switch
# flow (queued). 0 when it started here, 2 when another hook started it a
# moment ago (the caller treats the event as one arriving while queued), 1
# when it cannot start and the caller switches directly (unless the planned
# flow's own compact is lined up or running, see __hw_gate). Conditions, all of
# them: a context that has reached SMART_COMPACT_MIN_CONTEXT (__context_ready:
# below it a compact saves too little re-reading to be worth the wait, and
# with no assistant message since the last compact boundary /compact answers
# "Not enough messages to compact", PreCompact fires but PostCompact never
# does; an unreadable transcript counts as reached), a multiplexer, the phase
# in standby, armed, stopped or paused and not this flow's (any later phase means the
# planned flow's own compact is under way or just done, and its PostCompact
# chooses the account), an input box that is or can be made empty
# (__hw_draft_plan, __hw_act: a draft is stashed or cleared first). The context check
# comes first and is not repeated after the planned flow's phase is upgraded,
# so a context below the threshold leaves that phase as it was.
# A box that cannot be read (unsure: copy mode, no box on screen) does not stop the start: the phase is
# written as for any start and the stop request goes out, but no /compact is typed. A follower
# (__hw_spawn_box_wait) does that once the box can be read, and its pid is box_wait_pid until then. The
# prompt that starts the flow is blocked and kept as always, with stop_pending=1, as nothing tells whether
# a turn is running.
# From armed, stopped or paused the planned flow's phase is upgraded in the same
# write: queued with kind=forced, and suppress=1 for the window it was armed
# on (armed_* copied, like a phase timeout), so the planned flow does not
# re-arm until that window resets. The window's skip is not touched. A /compact
# that cannot be sent puts back what this write changed (__hw_sent).
# A message the user queued (#106, story 43) does not stop the start: the
# /compact is typed and queued behind it (BOX_QUEUED_OK, see
# __mux_inputbox_state: #102 measured that it then runs as a slash command of
# its own once that message's turn is over, never merged into it), and a draft
# under it is moved out as usual. The phase records ahead=1 (see __on_stop).
# When the queued message is the prompt that triggers the flow (sent while a
# turn runs, so UserPromptSubmit fires at Enter), it is blocked and kept like
# any, and that turn gets the stop request with the main agent's next tool
# event (stop_pending), as a subagent's start does.
__hw_start() {
  local kind="$1" backend tmp rc queued=0 unsure=0 fpid n_flags
  local BOX_QUEUED_OK=1
  local -a bw
  local o_phase o_kind o_at o_sup o_skey o_swin o_sres o_pend o_sp o_int o_pc o_pause o_pobs
  [ -n "$SDIR" ] || return 1
  __context_ready "$(__field transcript_path)" || return 1
  backend="$(__mux_backend)"
  [ -n "$backend" ] || return 1
  # This unlocked read only filters early; the decision is the locked re-read below.
  __state_read "$SDIR"
  if ! __forced_owns; then
    case "$IC_phase" in standby|armed|stopped|paused) ;; *) return 1 ;; esac
  fi
  read -r -a bw <<< "$backend"
  if ! __hw_draft_plan "${bw[@]}"; then
    __proc_claude_alive || return 1
    unsure=1 HW_PLAN=none
  fi
  [ "$unsure" = 1 ] || [ "$(BOX_QUEUED_OK=0 __mux_inputbox_state "${bw[@]}")" != queued ] || queued=1

  __lock "$HW_LOCK" || return 1
  __state_read "$SDIR"
  if __forced_owns; then __unlock; return 2; fi
  case "$IC_phase" in standby|armed|stopped|paused) ;; *) __unlock; return 1 ;; esac
  o_phase="$IC_phase" o_kind="$IC_kind" o_at="$IC_phase_at" o_pend="$IC_pending_inject"
  o_pause="$IC_pause" o_pobs="$IC_pause_obs"
  o_sup="$IC_suppress" o_skey="$IC_suppress_key" o_swin="$IC_suppress_win" o_sres="$IC_suppress_resets"
  o_sp="$IC_stop_pending" o_int="$IC_interrupted" o_pc="$IC_pc_pid"
  IC_kind=forced
  __phase_set queued
  IC_stop_pending=0 IC_interrupted=0 IC_pc_pid=0 IC_ahead="$queued" IC_box_wait_pid=0 IC_box_wait_start=0
  # (until the follower's own pid is in, this flow's pid holds the place: a flow killed meanwhile leaves a phase
  # that times out, see __forced_expired)
  [ "$unsure" = 0 ] || IC_box_wait_pid=$$ IC_box_wait_start="$(__proc_start $$)"
  case "$o_phase" in
    armed|stopped|paused)
      # The upgrade is the takeover of the planned flow (back to standby in the
      # old design). Leaving paused uses the pause flag up (__phase_set); one
      # carried in armed or stopped stays for the next planned switch, this flow
      # does not look at it.
      IC_suppress=1 IC_suppress_key="$IC_armed_key" IC_suppress_win="$IC_armed_win" IC_suppress_resets="$IC_armed_resets" ;;
  esac
  case "$kind" in
    main|handback) IC_interrupted=1 ;;
    sub) IC_stop_pending=1 ;;
    prompt)
      [ "$queued" = 0 ] && [ "$unsure" = 0 ] || IC_stop_pending=1
      tmp="$(mktemp "$HW_PROMPT.XXXXXX" 2>/dev/null)" \
        && { printf '%s' "$(__field prompt)" > "$tmp" && mv -f "$tmp" "$HW_PROMPT" || rm -f "$tmp"; } 2>/dev/null ;;
  esac
  # (the user's flags as this write leaves them: a rollback much later must not undo what the user said since, __hw_undo)
  n_flags="$IC_pause|$IC_pause_obs|$IC_suppress|$IC_suppress_key|$IC_suppress_win|$IC_suppress_resets"
  __hw_draft_write
  if ! __state_write "$SDIR"; then
    rm -f "$HW_PROMPT" "$HW_DRAFT" 2>/dev/null
    __unlock
    return 1
  fi
  __unlock

  if [ "$unsure" = 1 ]; then
    fpid="$(__hw_spawn_box_wait "${bw[@]}")"
    if [ -z "$fpid" ] || ! __hw_box_wait_handover "$fpid"; then
      [ -z "$fpid" ] || kill "$fpid" 2>/dev/null
      __hw_undo $$
      rm -f "$HW_PROMPT" 2>/dev/null
      return 1
    fi
  else
    BOX_SAVED_PATH=''
    __hw_act "${bw[@]}"; rc=$?
    __hw_sent "$rc" || return 1
    [ "$queued" = 1 ] || [ "$HW_LATE_QUEUED" != 1 ] || __hw_late_ahead
  fi
  case "$kind" in
    main) __emit_context PreToolUse "$SMART_COMPACT_STOP_TEXT" ;;
    handback) __emit_context UserPromptSubmit "$SMART_COMPACT_STOP_TEXT" ;;
    prompt) __emit_block ;;
  esac
  return 0
}

# __hw_sent <rc> [<box wait pid>]: after __hw_act (<rc> its code) in __hw_start or in its follower
# (<box wait pid> its pid): 0 when the /compact went in. Otherwise no compact is coming from this start: the
# phase and what the upgrade set go back (__hw_undo; HW_UNDONE says whether they did), a note says where the
# draft is, and the blocked prompt is dropped, but only when the rollback happened: a state that moved on
# (a compact that took the flow over) keeps it for that compact's PostCompact. 1.
HW_UNDONE=0
__hw_sent() {
  local rc="$1"
  HW_UNDONE=0
  # (a cleared draft that could not be typed back, whatever came of the /compact: __box_retype_send kept a copy of
  # its own, named here; no cleanup of this flow deletes it)
  if [ -n "$BOX_SAVED_PATH" ]; then
    if [ "$rc" = 3 ]; then
      echo "smart-compact: /compact was typed but its Enter did not go through; the draft was not typed back and is kept in $BOX_SAVED_PATH" >&2
    else
      echo "smart-compact: the draft could not be typed back into the input box; it is kept in $BOX_SAVED_PATH" >&2
    fi
  fi
  [ "$rc" != 0 ] || return 0
  if __hw_undo "${2:-}"; then
    HW_UNDONE=1
    rm -f "$HW_PROMPT" 2>/dev/null
  fi
  # (/compact is in the box without its CR: the draft is in the stash or was not typed back, and these
  # rows are all that is left of it, so they stay)
  if [ "$rc" = 3 ] && [ -n "$BOX_SAVED_PATH" ]; then
    rm -f "$HW_DRAFT" 2>/dev/null
  elif [ "$rc" = 3 ] && [ "$HW_PLAN" = retype ]; then
    echo "smart-compact: /compact was typed but its Enter did not go through; the draft was cleared, could not be typed back, and its copy could not be saved (its rows are in $HW_DRAFT until this flow next starts)" >&2
  elif [ "$rc" = 3 ]; then
    echo "smart-compact: /compact was typed but its Enter did not go through; the draft is in Claude Code's stash (Ctrl+S on an empty box brings it back), its rows are kept in $HW_DRAFT" >&2
  else
    rm -f "$HW_DRAFT" 2>/dev/null
  fi
  return 1
}

# __hw_undo [<box wait pid>]: puts back the phase and what __hw_start's write changed (the o_* of that
# call), but only while the file still holds that start: queued, or with <box wait pid> queued or stopping
# with that very box_wait_pid (its follower's, or the flow's own while it holds the place). 0 when it did.
# The user's flags (pause, suppress) go back only while they are as that write left them (n_flags): a
# /smart-compact-pause or -resume since is the user's newer word and stays. A paused whose pause flag the
# user cleared goes back as stopped, where the resume of a paused leads. HW_UNDO_MARK is then the phase,
# kind and phase_at it wrote (__hw_undo_mark), for a later look that nothing has moved on since.
HW_UNDO_MARK=''
__hw_undo() {
  local rc=1
  __lock "$HW_LOCK" || return 1
  __state_read "$SDIR"
  if [ "$IC_kind" = forced ] && { { [ -z "${1:-}" ] && [ "$IC_phase" = queued ]; } \
      || { [ -n "${1:-}" ] && [ "$IC_box_wait_pid" = "$1" ] && { [ "$IC_phase" = queued ] || [ "$IC_phase" = stopping ]; }; }; }; then
    IC_phase="$o_phase" IC_kind="$o_kind" IC_phase_at="$o_at" IC_pending_inject="$o_pend"
    if [ "$IC_pause|$IC_pause_obs|$IC_suppress|$IC_suppress_key|$IC_suppress_win|$IC_suppress_resets" = "$n_flags" ]; then
      IC_pause="$o_pause" IC_pause_obs="$o_pobs"
      IC_suppress="$o_sup" IC_suppress_key="$o_skey" IC_suppress_win="$o_swin" IC_suppress_resets="$o_sres"
    elif [ "$o_phase" = paused ] && [ "$IC_pause" != 1 ]; then
      IC_phase=stopped IC_phase_at="$(date +%s)"
    fi
    IC_stop_pending="$o_sp" IC_interrupted="$o_int" IC_pc_pid="$o_pc" IC_ahead=0 IC_box_wait_pid=0 IC_box_wait_start=0
    __state_write "$SDIR" && rc=0 HW_UNDO_MARK="$IC_phase|$IC_kind|$IC_phase_at"
  fi
  __unlock
  return "$rc"
}

# ---- an input box that cannot be read at the start ----

# __hw_box_wait_mine <pid>: on a fresh read of the state (IC_*), true while the flow still waits for the
# box with <pid> as its follower: kind=forced, queued or stopping, box_wait_pid <pid>.
__hw_box_wait_mine() {
  __state_read "$SDIR"
  [ "$IC_kind" = forced ] && [ "$IC_box_wait_pid" = "$1" ] || return 1
  case "$IC_phase" in queued|stopping) return 0 ;; esac
  return 1
}

# __hw_box_wait_handover <pid>: the follower's pid goes into box_wait_pid in place of this flow's. 1 when
# it could not be written. A state that has moved on meanwhile (the user's own /compact, say) is left as it
# is and the follower is ended: 0, the flow did start.
__hw_box_wait_handover() {
  __lock "$HW_LOCK" || return 1
  if __hw_box_wait_mine $$; then
    IC_box_wait_pid="$1" IC_box_wait_start="$(__proc_start "$1")"
    __state_write "$SDIR" || { __unlock; return 1; }
  else
    kill "$1" 2>/dev/null
  fi
  __unlock
  return 0
}

# __hw_spawn_box_wait <backend words...>: __hw_box_wait in a follower that outlives the hook, started the
# way __hw_spawn_after starts the restore follower (none of the hook's file descriptors, its own process
# group, SIGHUP ignored, notes in $SDIR/smart-compact-restore.log). Prints its pid (nothing when it could
# not be started). It is a fork of this call, so it has __hw_start's o_* and kind.
__hw_spawn_box_wait() {
  local cpid cstart
  HW_HOOK_PID=$PPID HW_FLOW_PID=$$
  cpid="$(__proc_claude_pid)"
  cstart="$([ -n "$cpid" ] && __proc_start "$cpid")"
  ( set -m
    ( trap - EXIT TERM; trap '' HUP; __RC_FILE=''; __HW_IN_CS=0
      IC_CLAUDE_PID="$cpid" IC_CLAUDE_START="$cstart"
      echo "smart-compact: box follower started (pid $BASHPID)" >&2
      __hw_box_wait "$@"; echo "smart-compact: box follower done" >&2 ) \
      </dev/null >>"$SDIR/smart-compact-restore.log" 2>&1 &
    printf '%s' "$!" ) </dev/null 2>/dev/null
}

# __hw_box_wait <backend words...>: the follower. It waits for the hook to end (its pid is box_wait_pid
# only from then on), then looks at the box every SMART_COMPACT_BOX_POLL_SEC, and ends with nothing typed
# once the flow is no longer waiting for it (__hw_box_wait_mine: the user's own compact, SessionStart, a
# timeout) or claude is gone. What __hw_draft_plan would wait for (a dialog, a hinted draft that cannot be
# read whole) is waited for too. Once __box_plan decides, the rest of __hw_start's start follows: the
# draft file, __hw_act, __hw_sent. The flow is looked at once more right before the /compact goes in
# (__hw_box_wait_last_look): taken over by then, nothing is submitted and a draft moved out goes back. A
# /compact that went in clears box_wait_pid (__hw_box_wait_sent); one that did not puts the phase back and
# switches directly, as the hook does when it cannot start, but only when the phase did go back (a flow
# taken over is not this start's to switch for), and only for as long as nothing moves on (__hw_fallback_ok).
__hw_box_wait() {
  local me=$BASHPID rc q=0 end HW_BEFORE_SUBMIT=__hw_box_wait_last_look
  end=$(( $(date +%s) + SMART_COMPACT_RESTORE_GIVEUP_SEC ))
  while { kill -0 "$HW_HOOK_PID" || kill -0 "$HW_FLOW_PID"; } 2>/dev/null && [ "$(date +%s)" -lt "$end" ]; do sleep 0.1; done
  while :; do
    sleep "$SMART_COMPACT_BOX_POLL_SEC"
    __hw_box_wait_mine "$me" || { echo "smart-compact: the flow moved on, no /compact typed" >&2; return 0; }
    __proc_claude_alive || { echo "smart-compact: claude is gone, no /compact typed" >&2; return 0; }
    __box_plan "$@" && break
  done
  [ "$(BOX_QUEUED_OK=0 __mux_inputbox_state "$@")" != queued ] || q=1
  __lock "$HW_LOCK" || return 0
  if ! __hw_box_wait_mine "$me"; then
    __unlock; echo "smart-compact: the flow moved on, no /compact typed" >&2; return 0
  fi
  __hw_draft_write
  __unlock
  BOX_SAVED_PATH=''
  __hw_act "$@"; rc=$?
  if ! __hw_sent "$rc" "$me"; then
    if [ "$HW_UNDONE" != 1 ]; then echo "smart-compact: the flow moved on, no /compact typed" >&2; return 0; fi
    echo "smart-compact: /compact could not be typed (rc $rc); switching without a compact" >&2
    __hw_planned_compact_pending "$kind" || __gate __hw_fallback_ok || true
    return 0
  fi
  echo "smart-compact: /compact typed" >&2
  __hw_box_wait_sent "$me" "$q"
}

# __hw_fallback_ok: the abort_fn of the follower's direct switch: true while claude lives and the state is
# still the one __hw_undo left (HW_UNDO_MARK: phase, kind and phase_at), so a flow that started since (the
# forced flow again, the planned flow arming) is not switched away from under it.
__hw_fallback_ok() {
  __proc_claude_alive || return 1
  [ "$(__state_read "$SDIR"; printf '%s|%s|%s' "$IC_phase" "$IC_kind" "$IC_phase_at")" = "$HW_UNDO_MARK" ]
}

# __hw_box_wait_last_look <backend words...>: the follower's BOX_BEFORE_SUBMIT (its pid in __hw_box_wait's me):
# __hw_last_look, then 1 when the flow no longer waits for it (__box_submit then types nothing).
__hw_box_wait_last_look() {
  __hw_last_look "$@"
  __hw_box_wait_mine "$me"
}

# __hw_box_wait_sent <pid> <queued>: the follower typed the /compact. While the flow still waits with <pid>,
# box_wait_pid goes back to 0. A stopping (the agent stopped before the /compact went in) goes back to queued:
# the /compact runs at once then, and a turn the user started meanwhile moves it on with its Stop as usual.
# A message the user had queued (<queued> 1 from the look before, or HW_LATE_QUEUED from the last look in
# __hw_act) is ahead of the /compact: ahead=1 (see __on_stop).
__hw_box_wait_sent() {
  __lock "$HW_LOCK" || return 0
  if __hw_box_wait_mine "$1"; then
    IC_box_wait_pid=0 IC_box_wait_start=0
    [ "$IC_phase" != stopping ] || IC_phase=queued IC_phase_at="$(date +%s)" IC_ahead=0
    [ "$2" != 1 ] && [ "$HW_LATE_QUEUED" != 1 ] || IC_ahead=1
    __state_write "$SDIR"
  fi
  __unlock
}

# __hw_planned_compact_pending <kind>: true when this session's own compact of
# the planned flow is lined up (to-compact) or running (compacting), by the
# phase the statusline shows (__phase_display: an expired one reads as
# standby, so a /compact that never ran stops counting after
# SMART_COMPACT_SENT_TTL_SEC, one whose PostCompact never came after
# SMART_COMPACT_COMPACT_TTL_SEC). A main agent's tool call (kind main) during
# compacting is not one: the main agent runs no tool while a compaction is in
# progress, so that compact failed and no PostCompact is coming.
__hw_planned_compact_pending() {
  [ -n "$SDIR" ] || return 1
  case "$(__phase_display "$SDIR" "$(date +%s)")" in
    to-compact) return 0 ;;
    compacting) [ "$1" != main ] ;;
    *) return 1 ;;
  esac
}

# __hw_gate <kind> <event>: the gate, compacting before a switch when it can.
# Sets HW_STARTED=1 when the flow started here. When another hook started it
# a moment ago, the event passes like one arriving while queued (a waiting
# stop request goes out with it, and a prompt records ahead=1, see
# __hw_prompt_queued). When the flow cannot start because the
# planned flow's own compact is lined up or running (__hw_planned_compact_pending),
# the event passes too, with nothing switched, typed or written: a direct
# switch here would come before that compact is done, so it would run on the
# new account, and the planned flow's PostCompact switches anyway once the
# compact is done (its gate after __pick_switch). No stop request is needed: the
# planned flow typed /compact at idle_prompt, so it runs after whatever turn is
# going. Exits 1 (non-blocking error) when the helper failed: Claude Code
# treats exit 2 as a "deny" and aborts the turn.
HW_STARTED=0
__hw_gate() {
  local rc
  if [ "$HW_phase" = idle ]; then
    __gate '' 1; rc=$?
    case "$rc" in
      0) return 0 ;;
      5)
        __hw_start "$1"; rc=$?
        case "$rc" in
          0) HW_STARTED=1; return 0 ;;
          2)
            __hw_read
            if [ "$2" = UserPromptSubmit ]; then __hw_prompt_queued; else __hw_deliver_stop "$2"; fi
            return 0 ;;
          1) ! __hw_planned_compact_pending "$1" || return 0 ;;
        esac ;;
      *) exit 1 ;;
    esac
  fi
  __gate || exit 1
}

# ---- events ----

__on_pre_tool_use() {
  local hw_failed=0
  __hw_step
  # The main agent runs no tool while a compaction is in progress: one that
  # does means the compact failed (no PostCompact will come). Back to idle,
  # so the gate below applies again.
  if [ "$HW_phase" = compacting ] && [ -z "$(__field agent_id)" ] && __lock "$HW_LOCK"; then
    __hw_read
    [ "$HW_phase" = compacting ] && { __hw_phase idle; __hw_write; hw_failed=1; }
    __unlock
    # No PostCompact is coming, so the round must not keep waiting for this session's
    # `compacting` mark (it would for 900 s): skipped, as a gate that cannot compact it says.
    # (After the state lock is released: the board's lock never goes together with it.)
    [ "${hw_failed:-0}" != 1 ] || __round_mark "$SMART_COMPACT_SELF" skipped "$(date +%s)"
  fi
  case "$HW_phase" in
    # The compact is queued: let everything through, no gate, no second /compact.
    queued|stopping|compacting) __hw_deliver_stop PreToolUse; return 0 ;;
  esac
  if [ -n "$(__field agent_id)" ]; then __hw_gate sub PreToolUse; else __hw_gate main PreToolUse; fi
}

__on_prompt() {
  local kind=prompt
  __hw_step
  # A command the planned flow handles and blocks (/smart-compact-pause, -resume, -skip): no turn runs, so there is
  # no gate to pass, no stop request to carry and no turn to stamp, and this flow prints nothing
  # (any output of its own would replace the planned flow's block, see smart-compact.sh).
  [ -z "$(__sc_command "$(__field prompt)")" ] || return 0
  case "$HW_phase" in
    queued|stopping|compacting)
      __hw_prompt_queued
      __stamp_turn turn_start
      return 0 ;;
  esac
  # Both flows use __is_handback, so they agree on which prompts are the user
  # speaking.
  __is_handback "$(__field prompt)" && kind=handback
  # The hold of a foreign compact (#106): the user's prompt is kept and blocked, no gate, no turn.
  if [ "$HW_phase" = waiting ] && [ "$HW_held" = 1 ] && [ "$kind" = prompt ] && __hw_hold_prompt; then return 0; fi
  __hw_gate "$kind" UserPromptSubmit
  # A blocked prompt starts no turn.
  [ "$HW_STARTED" = 1 ] && [ "$kind" = prompt ] && return 0
  __stamp_turn turn_start
}

__on_post_tool_use() {
  # Fast path: runs on every tool call, so nothing but one file read unless a
  # stop request is waiting for the main agent.
  [ -n "$SDIR" ] && [ -r "$HW_STATE" ] || return 0
  [ -z "$(__field agent_id)" ] || return 0
  __hw_read
  [ "$HW_stop_pending" = 1 ] || return 0
  case "$HW_phase" in queued|stopping) __hw_deliver_stop PostToolUse ;; esac
}

# A message the user had queued when the flow started (ahead=1, #106) runs as a turn of its own
# before the queued /compact: the first Stop ends the turn before it, so the phase stays queued
# (queued has no timeout, stopping's would run during that turn) and the next Stop moves on.
__on_stop() {
  __stamp_turn turn_stop
  __hw_step
  [ "$HW_phase" = queued ] || return 0
  __lock "$HW_LOCK" || return 0
  __hw_read
  if [ "$HW_phase" = queued ] && [ "$HW_ahead" = 1 ]; then HW_ahead=0; __hw_write
  elif [ "$HW_phase" = queued ]; then __hw_phase stopping; __hw_write
  fi
  __unlock
}

# Any compaction while queued or stopping counts as ours: a manual one is
# the /compact this flow typed, an auto one compacts just the same. The planned
# flow's __on_precompact sees the same event and reads the phase as standby (it
# is this flow's), so it only counts dirty and its PostCompact does nothing:
# only this flow's PostCompact switches and resumes. The planned flow's own
# compact never runs while this flow is queued or stopping.
__on_precompact() {
  # While a round is on (the board exists), every compact of this session is progress the round
  # waits for, whoever started it and whether or not this flow is running: the state lock is
  # not held here, the board's lock never goes together with it.
  __round_mark "$SMART_COMPACT_SELF" compacting "$(date +%s)"
  __hw_step
  case "$HW_phase" in queued|stopping) ;; *) return 0 ;; esac
  __lock "$HW_LOCK" || return 0
  __hw_read
  case "$HW_phase" in
    queued|stopping) __hw_phase compacting; HW_stop_pending=0; __hw_write ;;
  esac
  __unlock
}

__on_session_start() {
  case "$(__field source)" in startup|resume|clear) ;; *) return 0 ;; esac
  [ -n "$SDIR" ] || return 0
  rm -f "$HW_PROMPT" "$HW_DRAFT" "$HW_PROMPT_HOOK" 2>/dev/null
  [ -e "$HW_STATE" ] || return 0
  __lock "$HW_LOCK" || return 0
  __hw_read
  __hw_phase idle
  __hw_write
  __unlock
}

# ---- PostCompact: switch, wait for a usable account, resume ----
# Registered with the gate's ~8 day timeout. A signal (the user's kill) ends
# the wait and sends nothing; one that lands while the state lock is held is
# remembered and acted on once it is released (the handler takes the lock).
__HW_IN_CS=0 __HW_SIGNALED=0 __SLEEP_PID=
__hw_on_signal() {
  if [ "$__HW_IN_CS" = 1 ]; then __HW_SIGNALED=1; return 0; fi
  __HW_IN_CS=1
  [ -n "${__SLEEP_PID:-}" ] && kill "$__SLEEP_PID" 2>/dev/null
  # (a signal that lands inside a board critical section must not leave its lock behind)
  __round_unlock
  if __lock "$HW_LOCK"; then
    __hw_read
    [ "$HW_phase" = waiting ] && { __hw_phase idle; __hw_write; }
    __unlock
  fi
  __round_list_drop
  __clear_hold_until
  exit 1
}
__hw_cs_lock() { __HW_IN_CS=1; __lock "$HW_LOCK" && return 0; __hw_cs_leave; return 1; }
__hw_cs_leave() { __HW_IN_CS=0; [ "$__HW_SIGNALED" = 1 ] && __hw_on_signal; return 0; }

# The gate's abort_fn: stop waiting once someone else moved the phase on or
# claude is gone. Reads without the lock (every write is atomic).
__hw_wait_ok() {
  __hw_read
  [ "$HW_phase" = waiting ] && __proc_claude_alive
}

# ---- after the compact: the draft and the blocked prompt (#96) ----
# HW_had_prompt/HW_prompt (the blocked prompt) and HW_draft_mode/_readable/_rows
# (what __hw_start cleared out of the box, see HW_DRAFT) are read by
# __on_post_compact before it goes idle, which deletes both files.

# __hw_note <text>: one line for the user. In PostCompact it is the hook's
# stderr; in the follower, stderr is $SDIR/smart-compact-restore.log.
__hw_note() { echo "smart-compact: account switched after compact; $1" >&2; }

# __hw_box_compare <backend words...> <rows>: compares the box with <rows>
# (the original laid out, see __box_render). The box is read until two reads
# 0.2 s apart are the same (5 tries; one that keeps changing counts as
# differs), so a box Claude Code or the user is still changing is not
# compared halfway. HW_CMP: same, differs, empty (or a placeholder),
# unreadable (overflow or pasted text: not the whole text), dialog (one is
# open: no key may go in), queued (a message the user sent waits in Claude
# Code's queue: no key either, #101) or unsure.
__hw_box_compare() {
  local want="$4" prev='' cur='' head hint more pasted i box
  HW_CMP=differs HW_CMP_MORE=0 HW_CMP_ROWS=
  for ((i = 0; i < 5; i++)); do
    box="$(__mux_inputbox_state "$1" "$2" "$3")"
    case "$box" in
      empty|placeholder) HW_CMP=empty; return 0 ;;
      draft) ;;
      dialog|queued) HW_CMP="$box"; return 0 ;;
      *) HW_CMP=unsure; return 0 ;;
    esac
    cur="$(__mux_box_read "$2" "$3")" || { HW_CMP=unsure; return 0; }
    [ -n "$prev" ] && [ "$cur" = "$prev" ] && break
    prev="$cur" cur=''
    sleep 0.2
  done
  [ -n "$cur" ] || return 0
  head="${cur%%$'\n'*}"
  case "$cur" in *$'\n'*) cur="${cur#*$'\n'}" ;; *) cur='' ;; esac
  read -r hint more pasted <<< "$head"
  HW_CMP_MORE="$more" HW_CMP_ROWS="$cur"
  if [ "$more" != 0 ] || [ "$pasted" != 0 ]; then HW_CMP=unreadable
  elif [ "$cur" = "$want" ]; then HW_CMP=same
  fi
}

# __hw_queued_note: the note for a queued message (#101): Claude Code sends
# it once the hook is over, so nothing of this flow goes in, whatever it was
# going to be.
__hw_queued_note() {
  if [ "$HW_had_prompt" = 1 ]; then __hw_note "the blocked prompt was not resubmitted (input box: queued)"
  elif [ "$HW_was_interrupted" = 1 ]; then __hw_note "繼續 not sent (input box: queued)"
  else __hw_note "the draft was not checked (input box: queued)"
  fi
}

# __hw_still <empty|draft> <backend words...>: one more look at the box right
# before a key goes in, after the capture that chose the key (a message can
# get queued, or a dialog open, in between, #101): 0 when it still reads
# <empty> (or a placeholder) or <draft>, else 1 with the state in HW_STILL.
__hw_still() {
  local want="$1"
  shift
  HW_STILL="$(__mux_inputbox_state "$@")"
  case "$want:$HW_STILL" in empty:empty|empty:placeholder|draft:draft) return 0 ;; esac
  return 1
}

# __hw_expand <backend words...> <rows>: after __hw_box_compare read the box as
# unreadable because of `[Pasted text …]` (no overflow), pastes each of the
# blocked prompt's pasted texts (PASTED_PARTS, __pasted_split) a second time,
# in order, which expands each placeholder in place (spike E4), then compares
# again. Only when the box's placeholders are exactly those pastes: as many,
# and each with the line count its text gives (__pasted_expect). Anything else
# (the user's own paste in a draft, a box that changed) is not pasted into.
__hw_expand() {
  local want="$4" i m
  local -a ph
  [ "$HW_CMP" = unreadable ] && [ "$HW_CMP_MORE" = 0 ] && [ "${#PASTED_PARTS[@]}" -gt 0 ] || return 0
  mapfile -t ph < <(printf '%s\n' "$HW_CMP_ROWS" | __pasted_find)
  [ "${#ph[@]}" = "${#PASTED_PARTS[@]}" ] || return 0
  for ((i = 0; i < ${#ph[@]}; i++)); do
    m="$(__pasted_expect "${PASTED_PARTS[i]}")" || return 0
    [ "${ph[i]#* }" = "$m" ] || return 0
  done
  # (one more look before pasting: a message queued since the comparison gets nothing, #101)
  __hw_still draft "$@" || { HW_CMP="$HW_STILL"; return 0; }
  for ((i = 0; i < ${#PASTED_PARTS[@]}; i++)); do
    __mux_paste "$1" "$2" "$3" "${PASTED_PARTS[i]}" || return 0
  done
  __hw_box_compare "$@" "$want"
}

# __hw_after <how> <backend words...>: what goes into the input box after the
# compact, tmux only. <how>:
#   now     in PostCompact: the box already holds what it will hold (a blocked
#           prompt Claude Code put back when it was blocked, a draft typed back
#           right after /compact). A box that cannot be read whole is left
#           to a follower (`wait`), so PostCompact does not hold the session.
#   restore in the follower, after a Ctrl+S stash: Claude Code puts the
#           stash back once the compact AND the PostCompact hook are over, so
#           this waits for the hook to end and then up to
#           SMART_COMPACT_RESTORE_WAIT_SEC for a draft that stays the same.
#   wait    in the follower: a box that cannot be read whole is checked every
#           SMART_COMPACT_BOX_POLL_SEC until it can, up to
#           SMART_COMPACT_RESTORE_GIVEUP_SEC, while claude lives.
# The blocked prompt: the same rows as the prompt laid out at the pane's
# width get a CR, anything else is left alone, and so is an empty box (the
# user cleared it) unless Claude Code never put it back: a slash command
# (Claude Code does not put a blocked one back) or a stash that did not come
# back, then it is put back (__mux_put: typed, or pasted when it has more than
# one line) and compared once more. A prompt that held a big paste is compared
# as the box shows it once every placeholder is expanded (__pasted_split), and
# its placeholders in the box are expanded first (__hw_expand).
# A draft gets no key: it is only compared, in a note. 繼續 goes out only
# when the main agent was interrupted and the box is empty. A queued message
# stops everything (__hw_queued_note), and every key is preceded by one more
# look at the box (__hw_still).
# screen (#99): a blocked prompt cannot be compared, so it never gets a CR
# (__hw_after_screen_prompt).
__hw_after() {
  local how="$1" w want end restored=0 i
  shift
  if [ "$how" = restore ]; then
    end=$(( $(date +%s) + SMART_COMPACT_RESTORE_GIVEUP_SEC ))
    while { kill -0 "$HW_HOOK_PID" 2>/dev/null || kill -0 "$HW_FLOW_PID" 2>/dev/null; } && [ "$(date +%s)" -lt "$end" ]; do sleep 0.1; done
    end=$(( $(date +%s) + SMART_COMPACT_RESTORE_WAIT_SEC ))
    while :; do
      case "$(__mux_inputbox_state "$@")" in
        draft) restored=1; break ;;
        empty|placeholder|dialog) ;;
        queued) __hw_queued_note; return 0 ;;
        *) __hw_note "the input box could not be read after the compact (draft not checked)"; return 0 ;;
      esac
      [ "$(date +%s)" -lt "$end" ] && __proc_claude_alive || break
      sleep 0.2
    done
    # claude is gone: nothing is typed into a box no one will read
    __proc_claude_alive || { __hw_note "claude is gone, nothing typed"; return 0; }
  fi
  if [ "$1" = screen ]; then
    [ "$HW_had_prompt" = 1 ] && { __hw_after_screen_prompt "$how" "$restored" "$@"; return 0; }
    # (the hardcopy's rows are never the text: a draft is only seen to be back)
    HW_draft_readable=0
  fi
  # A stash whose rows were not the whole text: nothing to compare, say what is there.
  if [ "$HW_had_prompt" != 1 ] && [ -n "$HW_draft_mode" ] && [ "$HW_draft_readable" != 1 ]; then
    HW_CMP="$(__mux_inputbox_state "$@")"
    case "$HW_CMP" in
      draft) HW_CMP=same ;;
      empty|placeholder) HW_CMP=empty ;;
      dialog|queued) ;;
      *) HW_CMP=unsure ;;
    esac
    __hw_after_draft "$@"
    return 0
  fi
  PASTED_TEXT='' PASTED_PARTS=()
  if [ "$HW_had_prompt" = 1 ]; then
    w="$(__mux_pane_width "$2" "$3")" || { __hw_note "the blocked prompt was not resubmitted (no pane width)"; return 0; }
    __pasted_split "$HW_prompt"
    want="$(printf '%s' "$PASTED_TEXT" | __box_render $((w - 4)))"
  else
    want="$HW_draft_rows"
  fi
  __hw_box_compare "$@" "$want"
  __hw_expand "$@" "$want"
  if [ "$HW_CMP" = unreadable ]; then
    case "$how" in
      now) __hw_spawn_after wait "$@"; return 0 ;;
      *)
        end=$(( $(date +%s) + SMART_COMPACT_RESTORE_GIVEUP_SEC ))
        while [ "$HW_CMP" = unreadable ] && [ "$(date +%s)" -lt "$end" ] && __proc_claude_alive; do
          sleep "$SMART_COMPACT_BOX_POLL_SEC"
          __hw_box_compare "$@" "$want"
          __hw_expand "$@" "$want"
        done
        __proc_claude_alive || { __hw_note "claude is gone, nothing typed"; return 0; } ;;
    esac
  fi
  if [ "$HW_had_prompt" = 1 ]; then
    if [ "$HW_CMP" = empty ] && { [ "$how" = restore ] && [ "$restored" = 0 ] || [ "${HW_prompt:0:1}" = / ]; }; then
      if ! __hw_still empty "$@"; then
        __hw_note "the blocked prompt was not resubmitted (input box: $HW_STILL)"; return 0
      elif __mux_put "$@" "$PASTED_TEXT"; then
        __hw_box_compare "$@" "$want"
      else
        __hw_note "the blocked prompt was not put back (the keys or the paste failed)"; return 0
      fi
    fi
    if [ "$HW_CMP" = same ]; then
      if __hw_still draft "$@"; then __mux_cr "$@" || true
      else __hw_note "the blocked prompt was not resubmitted (input box: $HW_STILL)"
      fi
      return 0
    fi
    __hw_note "the blocked prompt was not resubmitted (input box: $HW_CMP)"
    return 0
  fi
  __hw_after_draft "$@"
}

# __hw_after_screen_prompt <how> <restored> <backend words...>: a blocked
# prompt on screen, whose hardcopy cannot be compared: one Claude Code put back
# (a draft in the box) stays there without a CR; an empty box gets the prompt
# put back (__mux_put, no CR) only when Claude Code never put it back (a slash
# command, or a stash that did not come back), else the user cleared it. A note
# says which.
__hw_after_screen_prompt() {
  local how="$1" restored="$2" box
  shift 2
  box="$(__mux_inputbox_state "$@")"
  case "$box" in
    draft) __hw_note "the blocked prompt was left in the input box, not resubmitted (screen: the box cannot be compared)" ;;
    empty|placeholder)
      if { [ "$how" = restore ] && [ "$restored" = 0 ]; } || [ "${HW_prompt:0:1}" = / ]; then
        __pasted_split "$HW_prompt"
        if ! __hw_still empty "$@"; then
          __hw_note "the blocked prompt was not resubmitted (input box: $HW_STILL)"
        elif __mux_put "$@" "$PASTED_TEXT"; then
          __hw_note "the blocked prompt was put back into the input box, not resubmitted (screen: the box cannot be compared)"
        else
          __hw_note "the blocked prompt was not put back (the keys or the paste failed)"
        fi
      else
        __hw_note "the blocked prompt was not resubmitted (input box: empty)"
      fi ;;
    *) __hw_note "the blocked prompt was not resubmitted (input box: $box)" ;;
  esac
}

# __hw_after_draft <backend words...>: the end of __hw_after for a draft (no
# blocked prompt), on HW_CMP: a note, and 繼續 only into an empty box.
__hw_after_draft() {
  if [ -n "$HW_draft_mode" ]; then
    case "$HW_CMP" in
      same) [ "$HW_draft_readable" = 1 ] && __hw_note "the draft is back in the input box" \
        || __hw_note "a draft is back in the input box (not compared: it was not readable whole)" ;;
      empty) __hw_note "the draft did not come back to the input box" ;;
      *) __hw_note "the input box after the compact is not the draft as it was (input box: $HW_CMP)" ;;
    esac
  fi
  [ "$HW_was_interrupted" = 1 ] || return 0
  if [ "$HW_CMP" = empty ] && __hw_still empty "$@"; then
    __mux_send "$@" "$SMART_COMPACT_CONTINUE_TEXT" || true
  else
    case "$HW_CMP" in
      empty) __hw_note "繼續 not sent (input box: $HW_STILL)" ;;
      dialog|queued|unsure) __hw_note "繼續 not sent (input box: $HW_CMP)" ;;
      *) __hw_note "繼續 not sent (input box: draft)" ;;
    esac
  fi
}

# __hw_spawn_after <how> <backend words...>: __hw_after in a follower that
# outlives the hook. It holds none of the hook's file descriptors (Claude Code
# waits for their end before it counts the hook as over, and only then puts a
# stash back), writes its notes to $SDIR/smart-compact-restore.log, and does
# not run this flow's exit and signal handlers.
# claude is resolved here, while this flow still runs (__proc_claude_pid walks
# up from it, and the follower's parents are gone), and handed over with its
# start time. The follower runs in a process group of its own (job control in
# the subshell that starts it) and ignores SIGHUP, so a kill aimed at the
# hook's group or the end of the terminal session does not take it along
# (whether Claude Code does either is for #102 to measure); TERM still ends it.
__hw_spawn_after() {
  local cpid cstart
  HW_HOOK_PID=$PPID HW_FLOW_PID=$$
  cpid="$(__proc_claude_pid)"
  cstart="$([ -n "$cpid" ] && __proc_start "$cpid")"
  ( set -m
    ( trap - EXIT TERM; trap '' HUP; __RC_FILE=''; __HW_IN_CS=0
      IC_CLAUDE_PID="$cpid" IC_CLAUDE_START="$cstart"
      echo "smart-compact: restore follower started (pid $BASHPID)" >&2
      __hw_after "$@"; echo "smart-compact: restore follower done" >&2 ) \
      </dev/null >>"$SDIR/smart-compact-restore.log" 2>&1 & ) </dev/null >/dev/null 2>&1
}

# __hw_resume <backend words...>: after the switch. A stash goes to the
# follower; a blocked prompt or a typed-back draft is handled here
# (__hw_after now). Else 繼續, only when the main agent was interrupted (a
# main agent that was only waiting for background work is woken by their
# hand-back), only into an empty box. On screen a blocked prompt is never
# resubmitted, as it cannot be compared there (__hw_after_screen_prompt).
# The 繼續 and the resubmitted prompt reach the planned flow's UserPromptSubmit
# after this flow is back in standby, where both are an ordinary prompt that
# only bumps dirty. It treats 繼續 as its own only in continuing, which it
# cannot be in after this flow's compact.
# A message the user queued meanwhile (#101) goes out once this hook is over:
# nothing is typed, no CR, and no follower is left to type after it.
__hw_resume() {
  local box
  box="$(__mux_inputbox_state "$@")"
  if [ "$box" = queued ]; then __hw_queued_note; return 0; fi
  if [ "$HW_draft_mode" = stash ]; then __hw_spawn_after restore "$@"; return 0; fi
  if [ "$HW_had_prompt" = 1 ] || [ -n "$HW_draft_mode" ]; then __hw_after now "$@"; return 0; fi
  [ "$HW_was_interrupted" = 1 ] || return 0
  case "$box" in
    empty|placeholder)
      if __hw_still empty "$@"; then __mux_send "$@" "$SMART_COMPACT_CONTINUE_TEXT" || true
      else __hw_note "繼續 not sent (input box: $HW_STILL)"
      fi ;;
    *) __hw_note "繼續 not sent (input box: $box)" ;;
  esac
}

# The failed list of the holds below (__round_hold's failed_var), one for the whole PostCompact run.
HW_HOLD_FAILED=''

# __hw_hold_foreign: a PostCompact that is not this flow's own compact (HW_phase is not
# compacting). While a round is on, every compact of every session is part of it, whoever started
# it, and nothing may be typed into the session until the round is over:
#   - a compact the user typed (/compact),
#   - one Claude Code started by itself (auto-compact),
#   - one another session sent for this session (the board has it as sent),
# all three arrive here the same way. A session that another session's nudge cleared a draft out of
# (#100) has that draft's rows in HW_DRAFT: once the hold is over (or at once with no board), the
# draft is compared like the forced flow's own (__hw_foreign_draft), with a note and no key. The planned flow's own compact looks the same from the
# HW_* (a phase this flow does not own reads as idle), so the raw state is read under the lock:
# the planned flow's compacting and waiting are its own business (its PostCompact holds them, see
# smart-compact-planned.sh), and any other phase is left alone too. A planned flow that was armed,
# stopped or continuing when the foreign compact started is not in such a phase by now: its
# PreCompact took the compact over (__ic_takeover: standby, suppress=1), so that compact is held
# like any other, and the held return to standby keeps the suppress the takeover set. Only
# standby, with no flow running, is held: the phase becomes waiting with kind=forced, held=1 and
# pc_pid this process, so there is a pid for `smart-compact unhold`, a SIGTERM handler
# (__hw_on_signal) and a waiting for the statusline to show. held tells this waiting from the
# forced flow's own. Then __round_hold waits for the round (and takes part in it, see there).
# Whatever ends the hold (the round is over, claude is gone, a signal), the session goes back to
# standby and NOTHING of this flow's own is sent: the compact was not this flow's to follow up, and
# the user's own next word is what continues the session. That word may come while the hold waits
# (an auto-compact in a turn: UserPromptSubmit fires at Enter): it is kept and blocked
# (__hw_hold_prompt, #106) and, once the round is over and claude still runs, goes back by the
# blocked prompt's rules (__hw_foreign_after). The prompt and the nudge's draft are read in the same
# lock that goes back to standby (which deletes both files), so a prompt blocked a moment later is
# not lost: it finds standby and passes the gate. No board: nothing at all happens, the hook is
# what it always was (nothing is read or written).
__hw_hold_foreign() {
  local go=0
  [ -n "$SDIR" ] || return 0
  if ! __round_exists; then __hw_foreign_draft; return 0; fi
  trap __hw_on_signal TERM HUP
  __hw_cs_lock || return 0
  __state_read "$SDIR"
  if [ "$IC_phase" != standby ]; then __unlock; __hw_cs_leave; __hw_foreign_draft; return 0; fi
  __hw_read
  __hw_phase waiting
  HW_pc_pid=$$ HW_held=1
  __hw_write
  __unlock
  __hw_cs_leave
  # (the state lock is not held while waiting, and the board's lock is only held inside the gates)
  __round_hold __hw_wait_ok HW_HOLD_FAILED || true
  __SLEEP_PID=
  __hw_cs_lock || return 0
  __hw_read
  if [ "$HW_phase" = waiting ]; then
    # (before going idle, which deletes HW_PROMPT and HW_DRAFT)
    if __proc_claude_alive; then
      go=1 HW_had_prompt=0 HW_prompt='' HW_prompt_hook=''
      if [ -r "$HW_PROMPT" ]; then
        HW_had_prompt=1; HW_prompt="$(cat "$HW_PROMPT" 2>/dev/null)"
        HW_prompt_hook="$(cat "$HW_PROMPT_HOOK" 2>/dev/null)"
      fi
      # (only a nudge's file counts, see __hw_foreign_draft)
      __box_draft_read "$HW_DRAFT" || DF_rid=''
    fi
    __hw_phase idle
    __hw_write
  fi
  __unlock
  # Signals stay deferred through the send, so text and CR go out as a unit.
  [ "$go" = 0 ] || __hw_foreign_after
  __hw_cs_leave
}

# __hw_hold_prompt: a prompt while __hw_hold_foreign holds (#106, story 44), like the one that starts
# the forced flow: kept in HW_PROMPT and blocked. Only while that hold is still on (waiting, held=1),
# checked and written under the lock the held hook reads the file in, so the prompt is either found
# there or, the hold over, passes the gate (1: nothing written, nothing printed).
# Claude Code takes the block, and puts the prompt back into the box, only once this whole hook is
# over: the entry hooks/smart-compact.sh, this flow's parent, which waits for the planned flow too.
# The hold can end before that, so the entry's pid and start time go into HW_PROMPT_HOOK with the
# prompt, and __hw_foreign_after waits for it (nothing is written when the parent is not the entry,
# a flow run on its own).
__hw_hold_prompt() {
  local tmp hook=''
  case "$({ tr '\0' ' ' < "/proc/$PPID/cmdline"; } 2>/dev/null)" in
    *smart-compact.sh*) hook="$PPID $(__proc_start "$PPID")" ;;
  esac
  __lock "$HW_LOCK" || return 1
  __hw_read
  if [ "$HW_phase" != waiting ] || [ "$HW_held" != 1 ]; then __unlock; return 1; fi
  tmp="$(mktemp "$HW_PROMPT.XXXXXX" 2>/dev/null)" \
    && { printf '%s' "$(__field prompt)" > "$tmp" && mv -f "$tmp" "$HW_PROMPT" || { rm -f "$tmp"; false; }; } 2>/dev/null \
    || { __unlock; return 1; }
  rm -f "$HW_PROMPT_HOOK" 2>/dev/null
  if [ -n "$hook" ]; then
    tmp="$(mktemp "$HW_PROMPT_HOOK.XXXXXX" 2>/dev/null)" \
      && { printf '%s\n' "$hook" > "$tmp" && mv -f "$tmp" "$HW_PROMPT_HOOK" || rm -f "$tmp"; } 2>/dev/null
  fi
  __unlock
  __emit_block
}

# __hw_foreign_draft: after a compact that is not this flow's, the draft another session's nudge
# cleared out of the box (HW_DRAFT, see __round_nudge) is compared as __hw_resume compares the forced
# flow's own (__hw_foreign_after). Only a nudge's file counts: its third line is
# `round=<id> at=<epoch>` (__box_draft_write). A file without it is the forced flow's own and is left
# alone. A nudge's file is used once and deleted.
__hw_foreign_draft() {
  __box_draft_read "$HW_DRAFT" || return 0
  [ -n "$DF_rid" ] || return 0
  rm -f "$HW_DRAFT" 2>/dev/null
  HW_had_prompt=0 HW_prompt=''
  __hw_foreign_after
}

# __hw_foreign_after: what goes back into the box after a compact that is not this flow's, on the DF_*
# of a nudge's draft file (__box_draft_read; DF_rid empty: none) and HW_had_prompt/HW_prompt (a prompt
# blocked while the hold waited, __hw_hold_prompt). The draft: a stash by the follower once Claude
# Code puts it back, a typed-back draft at once, a note (stderr or smart-compact-restore.log) and
# never a key. It is stale (not compared) when the board now is another round than <id>, or when
# <epoch> is SMART_COMPACT_COMPACT_TTL_SEC or more ago (a nudge whose session never compacted then).
# Compared on tmux only (a nudge stashes a draft on screen too, but with no rows: Claude Code puts
# it back, nothing is compared). The prompt goes back by the blocked prompt's rules
# (__hw_resume, __hw_after: a CR only when the box holds it as it was, put back first when Claude Code
# did not, nothing into a queued box or a dialog, no CR on screen). The agent was not interrupted, so
# no 繼續.
__hw_foreign_after() {
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local backend box $__RB_VARS
  local -a bw
  HW_was_interrupted=0 HW_draft_mode='' HW_draft_readable=0 HW_draft_rows=''
  backend="$(__mux_backend)"
  read -r -a bw <<< "$backend"
  if [ -n "$DF_rid" ]; then
    # (a copy is only ever one of __draft_save's files in this session's directory: anything else is not touched)
    __draft_saved_ok "$DF_saved" "$SDIR" || DF_saved=''
    __round_read
    if { [ "$RB_exists" = 1 ] && [ "$RB_id" != "$DF_rid" ]; } || [ $(( $(date +%s) - DF_at )) -ge "$SMART_COMPACT_COMPACT_TTL_SEC" ]; then
      # (stale: not compared, but a draft that was taken out of the box and never put back still has its copy)
      if [ "$DF_mode" = retype-pending ] || [ -n "$DF_saved" ]; then __hw_saved_keep "the type-back of an older nudge was never done"; fi
    elif [ "$DF_mode" != stash ] && [ "$DF_mode" != retype ] && [ "$DF_mode" != retype-pending ]; then
      :
    elif [ "${bw[0]:-}" != tmux ]; then
      if [ "$DF_mode" = retype-pending ] || [ -n "$DF_saved" ]; then __hw_saved_keep "no tmux"; fi
    else
      HW_draft_mode="$DF_mode" HW_draft_readable="$DF_readable" HW_draft_rows="$DF_rows"
    fi
  fi
  if [ "$HW_draft_mode" = retype-pending ]; then
    # (the nudge cleared the draft and its /compact went in without a CR; that /compact has run now, so the draft
    # goes back into an empty box, and the copy goes only once the box is seen to hold it)
    box="$(__mux_inputbox_state "${bw[@]}")"
    case "$box" in
      empty|placeholder)
        if __mux_put "${bw[@]}" "$DF_text"; then HW_draft_mode=retype; else __hw_saved_keep "unsure"; HW_draft_mode=''; fi ;;
      *) __hw_saved_keep "$box"; HW_draft_mode='' ;;
    esac
    [ -n "$HW_draft_mode" ] || DF_saved=''
  fi
  [ "$HW_had_prompt" != 1 ] || __hw_prompt_hook_wait "${bw[@]}" || HW_had_prompt=0
  [ -n "$HW_draft_mode" ] || [ "$HW_had_prompt" = 1 ] || return 0
  [ -n "$backend" ] || return 0
  HW_CMP=''
  __hw_resume "${bw[@]}"
  # (a typed-back draft is compared at once: found as it was, its copy is not needed any more)
  if [ -n "$HW_draft_mode" ] && [ -n "$DF_saved" ]; then
    if [ "$HW_draft_mode" = retype ] && [ "$HW_CMP" = same ]; then rm -f "$DF_saved"; else __hw_saved_keep "${HW_CMP:-unsure}"; fi
  fi
}

# __hw_prompt_hook_wait <backend words...>: before the blocked prompt is compared, the UserPromptSubmit
# hook that blocked it (HW_prompt_hook, `<pid> <start>`, see __hw_hold_prompt) must be over: until then
# Claude Code still shows the prompt as queued and has not put it back. Waits up to
# SMART_COMPACT_PROMPT_HOOK_WAIT_SEC for that process (a pid now another process's, by its start time,
# counts as over), then up to 1 s more for a box that still reads queued to be redrawn. 1 (with a
# note, nothing sent) when the hook has not ended by then. Nothing recorded: 0 at once.
__hw_prompt_hook_wait() {
  local pid start end i
  read -r pid start _ <<< "${HW_prompt_hook:-}"
  case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  end=$(( $(date +%s) + SMART_COMPACT_PROMPT_HOOK_WAIT_SEC ))
  while kill -0 "$pid" 2>/dev/null && [ "$(__proc_start "$pid")" = "$start" ]; do
    if [ "$(date +%s)" -ge "$end" ]; then
      __hw_note "the blocked prompt was not resubmitted (its UserPromptSubmit hook did not end)"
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

# __hw_saved_keep <why>: a cleared draft that is not back in the box as it was keeps its copy: the one the
# nudge saved (DF_saved), or a new one (__draft_save) when there is none, with a note that names the file.
__hw_saved_keep() {
  local f="$DF_saved"
  [ -n "$f" ] && [ -e "$f" ] || f="$(__draft_save "${DF_text:-$HW_draft_rows}")"
  __hw_note "the draft was not typed back ($1); it is kept in ${f:-<nowhere: the copy could not be written>}"
}

# PostCompact. A compact of this flow (compacting): waits for the round and for a usable account,
# then resumes (below). Any other compact: __hw_hold_foreign. The planned flow's PostCompact sees
# the same event and does its own part (see there): the phase says whose compact it is.
__on_post_compact() {
  local rc backend
  local -a bw
  __round_mark "$SMART_COMPACT_SELF" compacted "$(date +%s)"   # before anything waits (see __on_precompact)
  __hw_step
  if [ "$HW_phase" != compacting ]; then __hw_hold_foreign; return 0; fi
  trap __hw_on_signal TERM HUP
  __hw_cs_lock || return 0
  __hw_read
  if [ "$HW_phase" != compacting ]; then __unlock; __hw_cs_leave; return 0; fi
  __hw_phase waiting
  HW_pc_pid=$$
  __hw_write
  __unlock
  __hw_cs_leave

  # Switches to the account the helper names, or waits until one is usable.
  # A helper error (rc 3) resumes anyway, like the planned switch flow's PostCompact.
  __gate __hw_wait_ok; rc=$?
  __SLEEP_PID=
  [ "$rc" = 4 ] && return 0
  # A round that is still on (another session's planned switch, or one this gate did not end) holds
  # the follow-up key too: it goes out once the round is over, not before.
  __round_hold __hw_wait_ok HW_HOLD_FAILED; rc=$?
  __SLEEP_PID=
  [ "$rc" = 4 ] && return 0
  __hw_wait_ok || return 0

  HW_had_prompt=0 HW_prompt='' HW_draft_mode='' HW_draft_readable=0 HW_draft_rows=''
  if [ -r "$HW_PROMPT" ]; then HW_had_prompt=1; HW_prompt="$(cat "$HW_PROMPT" 2>/dev/null)"; fi
  if [ -r "$HW_DRAFT" ]; then
    HW_draft_mode="$(sed -n '1s/^mode=//p' "$HW_DRAFT" 2>/dev/null)"
    HW_draft_readable="$(sed -n '2s/^readable=//p' "$HW_DRAFT" 2>/dev/null)"
    # (a stamp line, which only a nudge's file has, is not a row)
    HW_draft_rows="$(sed '1,2d; 3{/^round=[^ ]* at=[0-9]*$/d}' "$HW_DRAFT" 2>/dev/null)"
  fi
  backend="$(__mux_backend)"
  __hw_cs_lock || return 0
  __hw_read
  if [ "$HW_phase" != waiting ]; then __unlock; __hw_cs_leave; return 0; fi
  # Idle first: the text sent below must find no flow running. Going idle
  # clears interrupted, so __hw_resume reads the copy.
  HW_was_interrupted="$HW_interrupted"
  __hw_phase idle
  __hw_write
  __unlock
  # Signals stay deferred through the send, so text and CR go out as a unit.
  if [ -n "$backend" ]; then
    read -r -a bw <<< "$backend"
    __hw_resume "${bw[@]}"
  fi
  __hw_cs_leave
}

# Sourced (the tests do), this file only defines its functions.
if [ "${BASH_SOURCE[0]}" != "$0" ]; then return 0; fi

INPUT="$(cat)"

EVENT="$(__field hook_event_name)"
SMART_COMPACT_SELF="$(__field session_id)"
SDIR="$(__session_dir "$(__field transcript_path)" "$(__field session_id)")"
HW_STATE="$SDIR/smart-compact-state"
HW_LOCK="$SDIR/smart-compact-state.lock"
HW_PROMPT="$SDIR/smart-compact-prompt"
# The draft this flow cleared out of the input box before its /compact (#96):
# `mode=stash` (Ctrl+S, Claude Code puts it back) or `mode=retype` (cleared with
# Ctrl+U and typed back right after /compact), `readable=1|0` (whether the rows
# below are the whole text), then the box's rows as they were.
HW_DRAFT="$SDIR/smart-compact-draft"
# The UserPromptSubmit hook that blocked a prompt while __hw_hold_foreign waited (#106): `<pid> <start>`
# of the entry hooks/smart-compact.sh that runs it (see __hw_hold_prompt).
HW_PROMPT_HOOK="$SDIR/smart-compact-prompt-hook"

case "$EVENT" in
  PreToolUse) __on_pre_tool_use ;;
  UserPromptSubmit) __on_prompt ;;
  PostToolUse) __on_post_tool_use ;;
  Stop) __on_stop ;;
  PreCompact) __on_precompact ;;
  PostCompact) __on_post_compact ;;
  SessionStart) __on_session_start ;;
esac

exit 0
