# Part of the smart compact library, sourced by smart-compact-common.sh: the gate (cswap, the
# helper, holding a compact until the round ends).

# Next to this file, so a moved ~/.claude keeps working. Callers and tests may override it.
__HELPER_PATH="$(dirname "${BASH_SOURCE[0]}")/hwap-helper.sh"

# __compact_mark_spent <5|7> <account key>: the usage limit refused this session's compact, so that window of the account
# is full, whatever cswap last read. Said the way statusline.sh says it, in the hint file the helper reads. Nothing when
# another account is in use by now: someone switched already. Nor while cswap's refusal of the account stands
# (`current` ends in `rejected`): the helper counts it as used up until the real reset, and through a pin the
# message may name the other account's window.
__compact_mark_spent() {
  local tag='' key='' p5 r5 p7 r7 refused='' dir tmp
  [ -x "$__HELPER_PATH" ] || return 0
  read -r tag key p5 r5 p7 r7 _ _ _ _ refused <<<"$("$__HELPER_PATH" current 2>/dev/null)"
  case "$tag" in usage|lastgood) ;; *) return 0 ;; esac
  [ "$key" != - ] && [ "$key" = "${2:-}" ] && [[ "$key" =~ ^[A-Za-z0-9._@+-]+$ ]] || return 0
  [ "$refused" != rejected ] || return 0
  if [ "$1" = 7 ]; then p7=100; else p5=100; fi
  dir="${HWAP_HINT_DIR:-/tmp/claude-$(id -u)}"
  mkdir -p "$dir" 2>/dev/null && tmp="$(mktemp "$dir/.usage-tmp.XXXXXX" 2>/dev/null)" || return 0
  printf '%s %s %s %s\n' "$p5" "$r5" "$p7" "$r7" > "$tmp" 2>/dev/null && mv -f "$tmp" "$dir/usage-$key" 2>/dev/null \
    || rm -f "$tmp"
  return 0
}

__cswap_bin() {
  if command -v cswap >/dev/null 2>&1; then printf 'cswap'; return 0; fi
  if [ -x "$HOME/.local/bin/cswap" ]; then printf '%s' "$HOME/.local/bin/cswap"; return 0; fi
  return 1
}

__publish_hold_until() {
  # Display only, for the statusline in the buffer after a reset, when cswap already reports the
  # account as usable. Never read back, only written while actually waiting.
  local new="$1" dir file tmp
  dir="$(__tmp_dir)"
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
  # Called whenever a gate starts or finishes, so a file left by an interrupted gate (nothing runs on
  # SIGTERM) goes the next time any gate runs.
  rm -f "$(__tmp_dir)/hwap-hold-until" 2>/dev/null
}

__cswap_add_failed_file() {
  printf '%s/cswap-add-failed-at' "$(__tmp_dir)"
}

__cswap_add_failed() {
  # <message>: tells the user and records the time, so no gate retries within CSWAP_ADD_RETRY_SEC.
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
  # 0 when `cswap add` succeeded, 1 when it was not run (a recent failure) or failed. Every gate runs on
  # every tool event, so an add that hangs or keeps failing must not cost each of them 30 s or a
  # message: hence the record.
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
  # __run_cswap <seconds> <cswap> <args...>: cswap's exit status under a limit of <seconds>; __CSWAP_TIMED_OUT
  # is 1 when the limit was hit. Backgrounded and waited for, like every sleep here, so the caller's
  # SIGTERM trap fires at once (__SLEEP_PID is what it kills). -k sends KILL when cswap ignores TERM, or
  # timeout would wait forever; a timeout without -k (some BusyBox) gets the plain form.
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
  # 124 is timeout's own code after TERM, 137 GNU timeout -k's after KILL, 143 BusyBox timeout's after TERM.
  if [ "$via_timeout" -eq 1 ] && { [ "$rc" -eq 124 ] || [ "$rc" -eq 143 ] || { [ "$has_kill" -eq 1 ] && [ "$rc" -eq 137 ]; }; }; then
    __CSWAP_TIMED_OUT=1
  fi
  return "$rc"
}

# __job_running <pid>: 0 while <pid> is a child of this shell that bash has not reaped yet. Asked of bash's
# job table, not of the pid: once the child is reaped, its pid may already belong to another process.
__job_running() {
  local j
  for j in $(jobs -pr); do [ "$j" = "$1" ] && return 0; done
  return 1
}

# __wait_child <pid>: like `wait`, except that while __HOLD_SIGNALS is 1 a deferred trap may have cut the
# wait short, so it waits again for the child's own status. Once the child is reaped, __SLEEP_PID, which
# the flows' signal handlers kill, no longer names it.
__wait_child() {
  local rc r2
  wait "$1"; rc=$?
  if [ "$rc" -gt 128 ] && [ "${__HOLD_SIGNALS:-0}" = 1 ]; then
    while __job_running "$1"; do wait "$1"; rc=$?; done
    # (bash keeps an ended child's status: asked again it gives the child's own, 127 when it has none)
    wait "$1"; r2=$?
    [ "$r2" = 127 ] || rc=$r2
  fi
  if [ "${__SLEEP_PID:-}" = "$1" ] && ! __job_running "$1"; then __SLEEP_PID=; fi
  return "$rc"
}

# __HOLD_SIGNALS is 1 while __gate switches and does the board's bookkeeping for it: a flow whose trap
# honours it only remembers a signal then, so a prompt or an unhold does not cut a switch halfway.
# __release_signals then calls the flow's __ON_SIGNALS_RELEASED (a function name, or empty).
__HOLD_SIGNALS=0 __ON_SIGNALS_RELEASED=''

__release_signals() {
  __HOLD_SIGNALS=0
  [ -z "$__ON_SIGNALS_RELEASED" ] || "$__ON_SIGNALS_RELEASED"
  return 0
}

__helper_run() {
  # __helper_run [helper args...]: the helper's exit status, its stdout in __HELPER_OUT. Backgrounded like
  # __run_cswap, because `cswap list` can hang and the caller's SIGTERM trap must not wait that long. The
  # output goes through a file unlinked at once, so a gate ended by SIGTERM leaves nothing behind.
  local dir tmp wfd rfd rc=0
  __HELPER_OUT=''
  dir="$(__tmp_dir)"
  mkdir -p "$dir" 2>/dev/null
  if ! tmp="$(mktemp "$dir/hwap-helper-out.XXXXXX" 2>/dev/null)"; then
    # No foreground fallback: it would defer the caller's SIGTERM trap while `cswap list` hangs.
    __HELPER_OUT='error:helper_tmp_failed'
    return 1
  fi
  exec {wfd}>"$tmp" {rfd}<"$tmp"
  rm -f "$tmp"
  "$__HELPER_PATH" "$@" >&"$wfd" & __SLEEP_PID=$!
  __wait_child "$__SLEEP_PID" || rc=$?
  __HELPER_OUT="$(cat <&"$rfd")"
  exec {wfd}>&- {rfd}<&-
  return "$rc"
}

__switch_to() {
  # __switch_to <num>: 0 when `cswap switch` exited 0 and the helper's `accounts` then shows <num> active.
  # Prints nothing and never sleeps: the gate decides what a failure means.
  local num="$1" cswap n active
  cswap="$(__cswap_bin)" || return 1
  __run_cswap "$CSWAP_SWITCH_TIMEOUT_SEC" "$cswap" switch "$num" || return 1
  [ -x "$__HELPER_PATH" ] || return 1
  __helper_run accounts || return 1
  while read -r n _ active _; do
    [ "$active" = 1 ] && [ "$n" = "$num" ] && return 0
  done <<< "$__HELPER_OUT"
  return 1
}

# __gate_ask <planned> [<failed list>]: the gate's own question (0) or the `planned` query (1, stderr
# dropped), with --exclude <list>. The answer is in __HELPER_OUT.
__gate_ask() {
  if [ "$1" = 1 ]; then
    __helper_run planned ${2:+--exclude "$2"} 2>/dev/null
  else
    __helper_run ${2:+--exclude "$2"}
  fi
}

__gate() {
  # __gate [abort_fn] [defer] [failed_var] [mode]: blocks (never denies) until the active account is usable,
  # then 0. 3: the helper failed (the message is printed). 4: abort_fn returned non-zero (called right
  # before each sleep and each switch). 5: defer is 1 and the helper named an account (nothing is
  # switched: the forced flow compacts first). In `planned` mode only a well-formed `switch <num>` is
  # acted on, anything else returns 1 silently, and a confirmed switch returns 0 at once.
  # failed_var names a caller's failed list to start from and add to. What the gate does with each
  # answer and with the round board is in docs/smart-compact.md (stories 8 to 16).
  # The helper is asked afresh every lap, capped at 2 minutes, rather than trusting one estimate, so an
  # enabled or added account or an early reset is noticed. A "wait" is remembered and overwritten each
  # time (the estimate can shrink): once the reset passes the helper may already say "ok" and the
  # numbers are gone, so remembering them keeps the buffer. "ok" before <reset> means a different
  # account cleared, and the buffer must not apply.
  # Every sleep, the helper and cswap run in the background with their pid in __SLEEP_PID, so the
  # caller's SIGTERM trap fires at once.
  local abort_fn="${1:-}" defer="${2:-}" fv="${3:-}" mode="${4:-}" pl=0 hold_until=0 reset_at=0 add_tried=0 last_target='' __gate_failed=''
  # shellcheck disable=SC2086  # the board fields, split on purpose (__RB_VARS)
  local $__RB_VARS
  local me pending='' have_pending=0 cached='' cached_id='' ask_at=0 scan_id stale waited_id='' asked
  me="$(__round_token)"
  [ "$mode" != planned ] || pl=1
  # (any text after "switch " is taken for the account)
  local switch_re='^switch '
  [ "$pl" = 0 ] || switch_re='^switch [0-9]+$'
  [ -n "$fv" ] || fv=__gate_failed
  __clear_hold_until
  while :; do
    local result now wait_s target failed board claimed waiting crc detail line seen seen_ended joined start_rc
    # This call's failed list plus the round's (read without the lock: a stale answer costs one more
    # question). The ended marker is read before the board, so a delete between the two changes one of them.
    seen_ended="$(__round_ended_read)"
    __round_read
    seen=''
    [ "$RB_exists" = 0 ] || seen="$RB_id"
    if [ "$pl" = 1 ] && [ -n "$waited_id" ] && [ "$RB_id" != "$waited_id" ] && [ "$(__round_dissolved_read)" = "$waited_id" ]; then
      __round_list_drop; return 1
    fi
    asked=0
    failed="${!fv}"
    __failed_merge failed "$RB_failed"
    if [ "$have_pending" = 1 ]; then
      # The answer from the question asked once the right to switch was taken.
      result="$pending" pending='' have_pending=0
    elif [ -n "$cached" ] && [ "$RB_id" = "$cached_id" ] \
        && [ $(( $(date +%s) - ask_at )) -lt "$SMART_COMPACT_ROUND_ASK_SEC" ] \
        && ! __failed_has "$failed" "${cached#switch }"; then
      # A kept "switch" answer stands while the board is the one the wait began on and its failed list has
      # not taken in that very account.
      result="$cached" cached=''
    elif [ -x "$__HELPER_PATH" ]; then
      # Failed accounts are left out of the candidates, though their resets still count for a wait.
      stale="$cached" cached=''
      __gate_ask "$pl" "$failed"
      result="$__HELPER_OUT"
      ask_at=$(date +%s) asked=1
      # A planned gate waiting for the round goes on when the helper fails: the wait can last hours and one
      # timed-out `cswap list` says nothing about it.
      if [ "$pl" = 1 ] && [ -n "$stale" ] && [ "$RB_id" = "$cached_id" ] && [[ "$result" == error:* ]] \
          && ! __failed_has "$failed" "${stale#switch }"; then
        result="$stale"
      fi
    else
      result="error:hwap_helper_not_found ($__HELPER_PATH)"
    fi
    # The list file describes a wait for the round, which only a `switch` answer leads to: any other answer
    # leaves that wait, and a stale list would hide the statusline's `resuming in`.
    case "$result" in switch\ *) ;; *) __round_list_drop ;; esac
    if [ "$pl" = 1 ]; then
      # Planned mode acts on a well-formed `switch <num>` for an account that has not failed, nothing else.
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
        # The login in use is not one cswap knows. Never switch it away (cswap could not switch back), and drop
        # any earlier "wait" instead of sleeping on a stale hold_until.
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
        # The loop is bounded without a sleep: a failed account is excluded, and a target named again right
        # after a confirmed switch counts as not having taken effect.
        target="${result#switch }"
        # When the round this lap looked at has ended meanwhile, the answer is stale: a new board made from it
        # would wait for every session for an account that may already be active. Nothing is made (2) and the
        # helper is asked again.
        board=0 claimed=0
        # (a caller that may no longer switch does not touch the board either: its `skipped` would let the
        # others stop waiting for a flow of this session that started since)
        if [ "$defer" != 1 ] && [ "$pl" = 0 ] && [ -n "$abort_fn" ] && ! "$abort_fn"; then
          __round_list_drop; __clear_hold_until; return 4
        fi
        now=$(date +%s)
        __round_start "$now" "$seen" "$seen_ended" "$(( 1 - pl ))"; start_rc=$?
        [ "$start_rc" != 2 ] || continue
        [ "$start_rc" != 0 ] || board=1
        if [ "$defer" = 1 ]; then
          __clear_hold_until
          return 5
        fi
        if [ "$board" = 1 ]; then
          joined="$RB_id"
          # This gate cannot start a forced compact for its session, so the round must not wait for it.
          if [ "$pl" = 1 ]; then
            __round_mark "${SMART_COMPACT_SELF:-}" compacted "$now"
          else
            __round_skip "${SMART_COMPACT_SELF:-}" "$now"
          fi
          # The wait publishes no hold file.
          scan_id="$RB_id"
          # The board is gone or replaced since __round_start: the round ended, ask again. Waiting on would keep
          # the answer for no board, and the next lap would make a new board from the stale answer.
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
              if [ "$pl" = 1 ]; then
                waited_id="$scan_id"
                # (planned mode only asks planned: in a forced round, its own question tells whether the window reset)
                if [ "$asked" = 1 ] && [ "$RB_forced" != 0 ] && __gate_ask 0 "$failed" 2>/dev/null && [ "$__HELPER_OUT" = ok ]; then
                  __round_reset_dissolve "$scan_id" "$(date +%s)" "$me"
                  case $? in 0) __round_list_drop; return 1 ;; 2) continue ;; esac
                fi
              fi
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
              __wait_child "$__SLEEP_PID"
              continue ;;
          esac
          # (3: the board could not be written: no claim to make, switch directly)
        fi
        if [ "$claimed" = 1 ]; then
          # Always asked again: the answer may predate another session's switch.
          failed="${!fv}"
          __failed_merge failed "$RB_failed"
          __gate_ask "$pl" "$failed"
          # (an answer planned mode does not take goes through the check at the top of the loop)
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
        # A failed or slow `cswap switch` can outlast the wait (~35 s): never start another once the caller says
        # stop, which would change the account machine-wide after the wait is over.
        if [ -n "$abort_fn" ] && ! "$abort_fn"; then
          [ "$claimed" = 0 ] || __round_release "$me"
          [ "$pl" = 0 ] || [ "$board" = 0 ] || __round_leave "${SMART_COMPACT_SELF:-}" "$RB_id"
          __round_list_drop
          __clear_hold_until; return 4
        fi
        if __failed_has "$failed" "$target"; then
          # Excluded, yet named again: the helper ignores --exclude. Stop instead of spinning.
          echo "smart-compact: the helper named account $target again after it failed (${failed}); skipping rate-limit gate for this turn" >&2
          [ "$claimed" = 0 ] || __round_release "$me"
          __clear_hold_until
          return 3
        fi
        # The lease runs from here: the re-ask above can take a while.
        if [ "$claimed" = 1 ] && ! __round_refresh "$me" "$(date +%s)"; then
          __round_release "$me"
          continue
        fi
        if [ "$target" = "$last_target" ]; then
          # Confirmed, yet wanted again: the helper sees something other than cswap's `accounts`.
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
          # (planned mode is silent and returns before the messages above)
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
        if [ "$result" = ok ] && [ "$RB_exists" = 1 ] && [ -x "$__HELPER_PATH" ]; then
          # A round is on and the account is usable: the planned query decides whether it is still wanted. The
          # clear only applies to the board looked at before the question. On `switch`, a forced round in which
          # only sessions that wait for the user are left ends here; otherwise maybe no gate waits for the list
          # any more, so this one nudges.
          if __round_check_due "$(date +%s)"; then
            __gate_ask 1 "$failed"
            case "$__HELPER_OUT" in
              stay) __round_clear_if "$RB_id" "$me" ;;
              switch\ *)
                # (the answer is about the board the check stamped, which cannot be checked again for ROUND_ASK_SEC:
                # when it was replaced or a board was deleted meanwhile, nothing is nudged)
                if [ "$(__round_ended_read)" = "$__CHECKED_ENDED" ] && __round_is "$__CHECKED_ID"; then
                  now=$(date +%s)
                  __round_reset_dissolve "$__CHECKED_ID" "$now" "$me"; crc=$?
                  [ "$crc" != 1 ] || [ -z "$__ROUND_DETAIL" ] || __round_nudge "$now" "$__ROUND_DETAIL" "$__CHECKED_ID"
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
    __wait_child "$__SLEEP_PID"
  done
}

# ---- holding a compact until the round ends ----
# __round_hold <abort_fn> <failed_var>: blocks until the board is gone, for a PostCompact that must not
# send its follow-up key while a round is on (a key now would start work on the account the round
# is about to leave). 0 when the board is gone, 4 when abort_fn says stop.
# The holder takes part in the round instead of only waiting, because the sessions it waited for may
# all have left: then nobody else would switch. So every SMART_COMPACT_ROUND_ASK_SEC it runs the gate
# in planned mode and then, while the board is there, the default gate. No lock is held while waiting.
__round_hold() {
  local abort_fn="${1:-}" fv="${2:-}" ask_at=0 now rc
  while :; do
    __round_exists || return 0
    now=$(date +%s)
    if [ "$now" -lt "$ask_at" ] || [ $(( now - ask_at )) -ge "$SMART_COMPACT_ROUND_ASK_SEC" ]; then
      __gate "$abort_fn" '' "$fv" planned; rc=$?
      [ "$rc" != 4 ] || return 4
      if __round_exists; then
        # (stderr off: "skipping rate-limit gate" after a helper error is not true of a hold, which goes on)
        __gate "$abort_fn" '' "$fv" 2>/dev/null; rc=$?
        [ "$rc" != 4 ] || return 4
      fi
      ask_at=$(date +%s)
      __round_exists || return 0
    fi
    if [ -n "$abort_fn" ] && ! "$abort_fn"; then return 4; fi
    sleep "$SMART_COMPACT_ROUND_POLL_SEC" >/dev/null 2>&1 & __SLEEP_PID=$!
    __wait_child "$__SLEEP_PID"
  done
}
