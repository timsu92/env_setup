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
LIB="$(dirname "${BASH_SOURCE[0]}")/../common-helpers.sh"
# shellcheck source=../common-helpers.sh
if [ -r "$LIB" ]; then
  . "$LIB"
else
  echo "smart-compact: common-helpers.sh not found" >&2
  exit 1
fi

INPUT="$(cat)"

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
  HW_phase=idle HW_phase_at=0 HW_stop_pending=0 HW_interrupted=0 HW_pc_pid='' HW_held=0
  [ -n "$SDIR" ] && [ -r "$HW_STATE" ] || return 0
  __state_read "$SDIR"
  __forced_owns || return 0
  HW_phase="$IC_phase" HW_phase_at="$IC_phase_at" HW_stop_pending="$IC_stop_pending" HW_interrupted="$IC_interrupted"
  [ "$IC_pc_pid" = 0 ] || HW_pc_pid="$IC_pc_pid"
  HW_held="$IC_held"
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
    IC_stop_pending="$HW_stop_pending" IC_interrupted="$HW_interrupted" IC_pc_pid="${HW_pc_pid:-0}" IC_held="$HW_held"
  elif [ "$IC_kind" = forced ]; then
    # Standby clears skip like every return to standby (__phase_set): a skip
    # given while this flow ran does not outlive it.
    IC_phase=standby IC_kind='' IC_phase_at="$HW_phase_at" IC_skip=0
    # a pause flag given while this flow ran takes the account and windows of now (see __phase_set)
    [ "$IC_pause" != 1 ] || [ -n "$IC_pause_obs" ] || IC_pause_obs="$(__obs_now)"
    IC_stop_pending=0 IC_interrupted=0 IC_pc_pid=0 IC_held=0
  else
    return 0
  fi
  __state_write "$SDIR"
}

# __hw_phase <new>: changes the HW_* variables only (the caller writes).
# Back to idle forgets everything the flow carried, the blocked prompt too.
# held (a waiting that holds a compact of neither flow, see __hw_hold_foreign) belongs to
# one `waiting`, so any other phase clears it; the caller that holds sets it after this call.
__hw_phase() {
  HW_phase="$1"
  HW_phase_at="$(date +%s)"
  [ "$1" = waiting ] || HW_held=0
  if [ "$1" = idle ]; then
    HW_stop_pending=0 HW_interrupted=0 HW_pc_pid=''
    rm -f "$HW_PROMPT" "$HW_DRAFT" 2>/dev/null
  fi
  return 0
}

# __hw_expired: on the HW_* the caller just read under the lock. true when
# the phase outlived its timeout. The rule is __forced_expired's in
# common-helpers.sh, shared with the statusline.
__hw_expired() {
  __forced_expired "$(date +%s)" "$HW_phase" "$HW_phase_at" "$HW_pc_pid"
}

# __hw_step: every event (but PostToolUse's fast path) first reads the state
# and lets an expired phase go back to idle. Leaves the state in HW_*. Only a
# phase of this flow can expire, so the lock is taken only for one.
__hw_step() {
  HW_phase=idle HW_stop_pending=0 HW_interrupted=0 HW_held=0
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

# ---- a draft in the input box (#96) ----
# Claude Code's Ctrl+S is a one-slot stash: it moves the box's text there,
# and puts it back after the next submit (an idle /compact: after the compact
# and PostCompact are over; a /compact queued while busy: at once). Pressed
# on an empty box it pops the stash instead, so it goes out at most once per
# start, only after this hook won the state lock.

# __hw_draft_plan <backend words...>: how the box gets empty before /compact,
# in HW_PLAN: none (it is empty or a placeholder), stash (a draft and no stash
# hint: Ctrl+S) or retype (a draft and the hint: Ctrl+S would overwrite the
# user's own stash, so the text is backed up, cleared with Ctrl+U and typed
# back after /compact, pasted when it has more than one line, see __box_unwrap
# and __mux_put). A hinted draft that cannot be read whole (overflow, pasted
# text) is waited out: the box is checked again
# every SMART_COMPACT_BOX_POLL_SEC until it leaves that state, for as long as
# claude lives. The box's rows go in HW_DRAFT_ROWS, HW_DRAFT_READABLE says
# whether they are the whole text, HW_DRAFT_TEXT holds the text to type back.
# An open dialog (__mux_inputbox_state's dialog) is waited out the same way.
# On screen (#99) the hardcopy keeps one byte per character, so the rows are
# never the text: a draft is stashed (readable=0, nothing compared later), and
# under a stash hint it is waited out, as it can be neither stashed nor read
# back. 1: the flow cannot start (unsure box, no rows, claude gone).
__hw_draft_plan() {
  local box head rows hint more pasted w again=0
  HW_PLAN=none HW_DRAFT_ROWS='' HW_DRAFT_READABLE=0 HW_DRAFT_TEXT='' HW_DRAFT_N=0
  while :; do
    box="$(__mux_inputbox_state "$@")"
    case "$box" in
      empty|placeholder) HW_PLAN=none; return 0 ;;
      draft) ;;
      # An open dialog would take Ctrl+S (stash, then the focus) and drop typed text: wait it out.
      dialog) __proc_claude_alive || return 1; sleep "$SMART_COMPACT_BOX_POLL_SEC"; continue ;;
      *) return 1 ;;
    esac
    if [ "$1" = screen ]; then
      head="$(__mux_box_head_screen "$2" "$3")" || return 1
      read -r hint more pasted <<< "$head"
      if [ "$hint" != 1 ]; then HW_PLAN=stash HW_DRAFT_READABLE=0 HW_DRAFT_ROWS='' HW_DRAFT_N=0; return 0; fi
      __proc_claude_alive || return 1
      sleep "$SMART_COMPACT_BOX_POLL_SEC"
      continue
    fi
    rows="$(__mux_box_read "$2" "$3")" || return 1
    head="${rows%%$'\n'*}"
    case "$rows" in *$'\n'*) rows="${rows#*$'\n'}" ;; *) rows='' ;; esac
    read -r hint more pasted <<< "$head"
    # The box changed between the two captures (it reads empty now): look again, a few times.
    if [ -z "${rows//[$'\n ']/}" ]; then
      ((++again < 3)) && continue
      return 1
    fi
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
    __proc_claude_alive || return 1
    sleep "$SMART_COMPACT_BOX_POLL_SEC"
  done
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

# __hw_draft_write: HW_DRAFT from HW_PLAN and the HW_DRAFT_* (none: no file).
__hw_draft_write() {
  local tmp
  rm -f "$HW_DRAFT" 2>/dev/null
  [ "$HW_PLAN" != none ] || return 0
  tmp="$(mktemp "$HW_DRAFT.XXXXXX" 2>/dev/null)" \
    && { printf 'mode=%s\nreadable=%s\n%s\n' "$HW_PLAN" "$HW_DRAFT_READABLE" "$HW_DRAFT_ROWS" > "$tmp" \
      && mv -f "$tmp" "$HW_DRAFT" || rm -f "$tmp"; } 2>/dev/null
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

# __hw_act <backend words...>: empties the box as HW_PLAN says and types
# /compact. 1 when the box did not get empty or /compact could not be typed,
# with the draft left where the user finds it: a stash that went out is popped
# back by a second Ctrl+S on the empty box, a retype that cleared some of the
# text types the backup back in (unless the box still shows it as it was).
# Before a retype clears anything, the box is read again: the user may have
# typed since __hw_draft_plan looked. Changed rows are planned again (which can
# wait, or turn into a stash or nothing to clear) and HW_DRAFT is rewritten, so
# what goes back is what is there now. Ctrl+U only deletes up to the cursor,
# so Ctrl+E (end of line) goes first.
__hw_act() {
  local compact="/compact $SMART_COMPACT_FORCED_COMPACT_TEXT" i keys=() now try
  case "$HW_PLAN" in
    none) __mux_send "$@" "$compact" ;;
    stash)
      __mux_key "$@" C-s || return 1
      __hw_box_cleared "$@" || return 1
      __mux_send "$@" "$compact" && return 0
      __mux_key "$@" C-s
      return 1 ;;
    retype)
      for ((try = 0; ; try++)); do
        now="$(__hw_box_rows "$@")" || return 1
        [ "$now" = "$HW_DRAFT_ROWS" ] && break
        [ "$try" -lt 3 ] || return 1
        __hw_draft_plan "$@" || return 1
        __hw_draft_write
        [ "$HW_PLAN" = retype ] || { __hw_act "$@"; return; }
      done
      if ! __hw_clear "$@"; then
        now="$(__hw_box_rows "$@")" && [ "$now" = "$HW_DRAFT_ROWS" ] && return 1
        __mux_put "$@" "$HW_DRAFT_TEXT"
        return 1
      fi
      if ! __mux_send "$@" "$compact"; then __mux_put "$@" "$HW_DRAFT_TEXT"; return 1; fi
      # Typed back at once, not after PreCompact: PostCompact compares it.
      __mux_put "$@" "$HW_DRAFT_TEXT" || true ;;
    *) return 1 ;;
  esac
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
# From armed, stopped or paused the planned flow's phase is upgraded in the same
# write: queued with kind=forced, and suppress=1 for the window it was armed
# on (armed_* copied, like a phase timeout), so the planned flow does not
# re-arm until that window resets, and skip=0 like any takeover. A /compact
# that cannot be sent puts back what this write changed.
__hw_start() {
  local kind="$1" backend tmp
  local -a bw
  local o_phase o_kind o_at o_skip o_sup o_skey o_swin o_sres o_pend o_sp o_int o_pc o_pause o_pobs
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
  __hw_draft_plan "${bw[@]}" || return 1

  __lock "$HW_LOCK" || return 1
  __state_read "$SDIR"
  if __forced_owns; then __unlock; return 2; fi
  case "$IC_phase" in standby|armed|stopped|paused) ;; *) __unlock; return 1 ;; esac
  o_phase="$IC_phase" o_kind="$IC_kind" o_at="$IC_phase_at" o_pend="$IC_pending_inject" o_skip="$IC_skip"
  o_pause="$IC_pause" o_pobs="$IC_pause_obs"
  o_sup="$IC_suppress" o_skey="$IC_suppress_key" o_swin="$IC_suppress_win" o_sres="$IC_suppress_resets"
  o_sp="$IC_stop_pending" o_int="$IC_interrupted" o_pc="$IC_pc_pid"
  IC_kind=forced
  __phase_set queued
  IC_stop_pending=0 IC_interrupted=0 IC_pc_pid=0
  case "$o_phase" in
    armed|stopped|paused)
      # The upgrade is the takeover of the planned flow (back to standby in the
      # old design), so skip is cleared like there. Leaving paused uses the
      # pause flag up (__phase_set); one carried in armed or stopped stays for
      # the next planned switch, this flow does not look at it.
      IC_skip=0
      IC_suppress=1 IC_suppress_key="$IC_armed_key" IC_suppress_win="$IC_armed_win" IC_suppress_resets="$IC_armed_resets" ;;
  esac
  case "$kind" in
    main|handback) IC_interrupted=1 ;;
    sub) IC_stop_pending=1 ;;
    prompt)
      tmp="$(mktemp "$HW_PROMPT.XXXXXX" 2>/dev/null)" \
        && { printf '%s' "$(__field prompt)" > "$tmp" && mv -f "$tmp" "$HW_PROMPT" || rm -f "$tmp"; } 2>/dev/null ;;
  esac
  __hw_draft_write
  if ! __state_write "$SDIR"; then
    rm -f "$HW_PROMPT" "$HW_DRAFT" 2>/dev/null
    __unlock
    return 1
  fi
  __unlock

  if ! __hw_act "${bw[@]}"; then
    # No compact is coming: put the phase and what the upgrade set back, but
    # only while the file still holds the queued this call wrote.
    if __lock "$HW_LOCK"; then
      __state_read "$SDIR"
      if [ "$IC_kind" = forced ] && [ "$IC_phase" = queued ]; then
        IC_phase="$o_phase" IC_kind="$o_kind" IC_phase_at="$o_at" IC_pending_inject="$o_pend"
        # skip=0 is what the upgrade wrote: a skip the planned flow wrote since
        # (its /smart-compact-skip) is the user's newer word and stays.
        case "$o_phase" in armed|stopped|paused) [ "$IC_skip" != 0 ] || IC_skip="$o_skip" ;; esac
        # the same for a pause flag the upgrade used up (a /smart-compact-pause since stays)
        [ "$IC_pause" != 0 ] || IC_pause="$o_pause" IC_pause_obs="$o_pobs"
        IC_suppress="$o_sup" IC_suppress_key="$o_skey" IC_suppress_win="$o_swin" IC_suppress_resets="$o_sres"
        IC_stop_pending="$o_sp" IC_interrupted="$o_int" IC_pc_pid="$o_pc"
        __state_write "$SDIR"
      fi
      __unlock
    fi
    rm -f "$HW_PROMPT" "$HW_DRAFT" 2>/dev/null
    return 1
  fi
  case "$kind" in
    main) __emit_context PreToolUse "$SMART_COMPACT_STOP_TEXT" ;;
    handback) __emit_context UserPromptSubmit "$SMART_COMPACT_STOP_TEXT" ;;
    prompt) __emit_block ;;
  esac
  return 0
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
# stop request goes out with it). When the flow cannot start because the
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
          2) __hw_read; __hw_deliver_stop "$2"; return 0 ;;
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
  # A command the planned flow handles and blocks (/smart-compact-pause): no turn runs, so there is
  # no gate to pass, no stop request to carry and no turn to stamp, and this flow prints nothing
  # (any output of its own would replace the planned flow's block, see smart-compact.sh).
  [ -z "$(__sc_command "$(__field prompt)")" ] || return 0
  case "$HW_phase" in
    queued|stopping|compacting)
      __hw_deliver_stop UserPromptSubmit
      __stamp_turn turn_start
      return 0 ;;
  esac
  # Both flows use __is_handback, so they agree on which prompts are the user
  # speaking.
  __is_handback "$(__field prompt)" && kind=handback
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

__on_stop() {
  __stamp_turn turn_stop
  __hw_step
  [ "$HW_phase" = queued ] || return 0
  __lock "$HW_LOCK" || return 0
  __hw_read
  [ "$HW_phase" = queued ] && { __hw_phase stopping; __hw_write; }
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
  rm -f "$HW_PROMPT" "$HW_DRAFT" 2>/dev/null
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
# open: no key may go in) or unsure.
__hw_box_compare() {
  local want="$4" prev='' cur='' head hint more pasted i
  HW_CMP=differs HW_CMP_MORE=0 HW_CMP_ROWS=
  for ((i = 0; i < 5; i++)); do
    case "$(__mux_inputbox_state "$1" "$2" "$3")" in
      empty|placeholder) HW_CMP=empty; return 0 ;;
      draft) ;;
      dialog) HW_CMP=dialog; return 0 ;;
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
# when the main agent was interrupted and the box is empty.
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
    case "$(__mux_inputbox_state "$@")" in
      draft) HW_CMP=same ;;
      empty|placeholder) HW_CMP=empty ;;
      dialog) HW_CMP=dialog ;;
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
      if __mux_put "$@" "$PASTED_TEXT"; then
        __hw_box_compare "$@" "$want"
      else
        __hw_note "the blocked prompt was not put back (the keys or the paste failed)"; return 0
      fi
    fi
    if [ "$HW_CMP" = same ]; then __mux_cr "$@" || true; return 0; fi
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
        if __mux_put "$@" "$PASTED_TEXT"; then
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
  if [ "$HW_CMP" = empty ]; then
    __mux_send "$@" "$SMART_COMPACT_CONTINUE_TEXT" || true
  else
    __hw_note "繼續 not sent (input box: draft)"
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
__hw_resume() {
  local box
  if [ "$HW_draft_mode" = stash ]; then __hw_spawn_after restore "$@"; return 0; fi
  if [ "$HW_had_prompt" = 1 ] || [ -n "$HW_draft_mode" ]; then __hw_after now "$@"; return 0; fi
  box="$(__mux_inputbox_state "$@")"
  [ "$HW_was_interrupted" = 1 ] || return 0
  case "$box" in
    empty|placeholder) __mux_send "$@" "$SMART_COMPACT_CONTINUE_TEXT" || true ;;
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
# all three arrive here the same way. The planned flow's own compact looks the same from the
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
# standby and NOTHING is sent: the compact was not this flow's to follow up, and the user's own
# next word is what continues the session. No board: nothing at all happens, the hook is what it
# always was (nothing is read or written).
__hw_hold_foreign() {
  __round_exists || return 0
  [ -n "$SDIR" ] || return 0
  trap __hw_on_signal TERM HUP
  __hw_cs_lock || return 0
  __state_read "$SDIR"
  if [ "$IC_phase" != standby ]; then __unlock; __hw_cs_leave; return 0; fi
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
  if [ "$HW_phase" = waiting ]; then __hw_phase idle; __hw_write; fi
  __unlock
  __hw_cs_leave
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
    HW_draft_rows="$(sed '1,2d' "$HW_DRAFT" 2>/dev/null)"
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
