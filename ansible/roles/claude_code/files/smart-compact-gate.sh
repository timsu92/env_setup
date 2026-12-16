# Part of the smart compact library, sourced by smart-compact-common.sh: the gate: cswap, the helper, holding a compact until the round ends.

# ---- the forced switch flow (hooks/smart-compact-forced.sh) ----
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

# ---- the round board: one account switch, coordinated across the sessions of this machine ----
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
