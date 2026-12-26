# Part of the smart compact library, sourced by smart-compact-common.sh: the input box (reading it,
# sending keys, stashing or sending a draft, pasting, the blocked prompt).

# ---- reading the box and sending keys ----
# __mux_box_scan <prompt prefix> <rule char> < capture: the last line starting with the prefix whose
# line above is a rule and that is followed, after continuation lines, by another rule. A rule starts
# at column 0 and is at least 8 rule chars, because a short or indented run of them is draft text.
# Prints "<box lines> <0-based line of the first one> <1 if text> <dialog> <queued> <queued box>", or
# nothing with no box. With `text`, the box's text with every space removed instead. With `rows`,
# "<hint> <more> <pasted>" (pasted: a paste placeholder by SMART_COMPACT_PASTED_RE, rows joined by a space; the full set of
# placeholders, found however a row cuts them, is __rows_have_placeholder's) and then the rows (prompt prefix or 2-space indent and trailing spaces
# dropped). With `view`, "<box lines> <first line> <N of ↑ N more> <M of ↓ M more> <hint> <pasted>" and
# then the rows. Byte-based (LC_ALL=C).
__mux_box_scan() {
  SC_P="$1" SC_R="$2" SC_M="${3:-}" SC_HINT="$SMART_COMPACT_STASH_HINT_RE" SC_MORE="$SMART_COMPACT_BOX_MORE_RE" \
    SC_PASTED="$SMART_COMPACT_PASTED_RE" SC_SEND="$SMART_COMPACT_DIALOG_SEND_RE" \
    SC_QUE="$SMART_COMPACT_QUEUED_RE" SC_QH="$SMART_COMPACT_QUEUED_HINT" \
    SC_QBOX="$SMART_COMPACT_QUEUED_BOX_RE" LC_ALL=C awk '
    function isrule(s,    t, n) { t = s; sub(/ +$/, "", t); n = 0
      while (index(t, R) == 1) { t = substr(t, length(R) + 1); n++ }
      return t == "" && n >= 8 }
    # The top border may carry the session name; the bottom one never does.
    function istop(s,    t, n) { if (isrule(s)) return 1
      t = s; sub(/ +$/, "", t); n = 0
      while (index(t, R) == 1) { t = substr(t, length(R) + 1); n++ }
      return n >= 8 && substr(t, 1, 1) == " " && length(t) >= length(R) + 2 \
        && substr(t, length(t) - length(R)) == " " R }
    # A border that shows "↑ N more" / "↓ N more": rules, a space, the marker.
    function ismore(s,    t, n) { t = s; n = 0
      while (index(t, R) == 1) { t = substr(t, length(R) + 1); n++ }
      return n >= 3 && substr(t, 1, 1) == " " && t ~ ENVIRON["SC_MORE"] }
    function rtrim(s) { sub(/ +$/, "", s); return s }
    # The queued line: the head, then nothing or the start of the hint.
    function isqueued(s,    t) { if (s !~ ENVIRON["SC_QUE"]) return 0
      t = s; sub(ENVIRON["SC_QUE"], "", t); t = rtrim(t)
      return t == "" || index(ENVIRON["SC_QH"], t) == 1 }
    BEGIN { P = ENVIRON["SC_P"]; R = ENVIRON["SC_R"] }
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
      # Going up from the top rule, blank lines and right-aligned hint lines (10 or more leading spaces)
      # are skipped, and so is the notification row right above the rule whatever it holds: it can show a
      # left-aligned `tmux focus-events off · …` for a while. The first other line decides the dialog.
      hint1 = 0; dlg = 0
      for (k = bi - 2; k >= 1; k--) {
        if (L[k] ~ /^ *$/) continue
        if (L[k] ~ /^          /) { if (L[k] ~ ENVIRON["SC_HINT"]) hint1 = 1; continue }
        if (k == bi - 2) { if (L[k] ~ ENVIRON["SC_HINT"]) hint1 = 1; continue }
        dlg = (L[k] ~ ENVIRON["SC_SEND"]); break
      }
      que = 0
      for (k = bi - 2; k >= 1; k--) if (isqueued(L[k])) { que = 1; break }
      r = L[bi]; qbox = 0
      if (n == 1 && index(r, P) == 1) { r = substr(r, length(P) + 1); qbox = (rtrim(r) ~ ENVIRON["SC_QBOX"]) }
      if (ENVIRON["SC_M"] == "rows" || ENVIRON["SC_M"] == "view") {
        hint = hint1
        more = (ismore(L[bi - 1]) || ismore(L[bj]))
        r = L[bi]; if (index(r, P) == 1) r = substr(r, length(P) + 1); else r = substr(r, 3)
        pasted = 0; rows = rtrim(r)
        for (k = bi + 1; k < bj; k++) {
          r = L[k]; if (substr(r, 1, 2) == "  ") r = substr(r, 3)
          rows = rows "\n" rtrim(r)
        }
        # (rows joined by a space: a placeholder wrapped at one of its spaces lost it)
        pj = rows; gsub(/\n/, " ", pj); pasted = (pj ~ ENVIRON["SC_PASTED"])
        if (ENVIRON["SC_M"] == "rows") { printf "%d %d %d\n%s\n", hint, more, pasted, rows; exit }
        # (the number after the arrow: 3 bytes of ↑ or ↓ and a space before it, " more" after it)
        up = 0; down = 0
        if (ismore(L[bi - 1]) && match(L[bi - 1], /↑ [0-9]+ more/)) up = substr(L[bi - 1], RSTART + 4, RLENGTH - 9) + 0
        if (ismore(L[bj]) && match(L[bj], /↓ [0-9]+ more/)) down = substr(L[bj], RSTART + 4, RLENGTH - 9) + 0
        printf "%d %d %d %d %d %d\n%s\n", n, row, up, down, hint, pasted, rows
        exit
      }
      if (ENVIRON["SC_M"] == "text") printf "%s", btext
      else printf "%d %d %d %d %d %d", n, row, has, dlg, que, qbox
    }'
}

# __mux_box_text <tmux socket> <pane>: the box's text with every space removed (wrapping and the
# continuation indent only add spaces), for comparing with a known text. Fails with no box.
__mux_box_text() {
  local __scr __t
  __scr="$(tmux -S "$1" capture-pane -p -t "$2" 2>/dev/null)" || return 1
  __t="$(printf '%s\n' "$__scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80' text)"
  [ -n "$__t" ] || return 1
  printf '%s' "$__t"
}

# __mux_box_read <tmux socket> <pane>: one capture through __mux_box_scan's `rows`.
__mux_box_read() {
  local __scr __t
  __scr="$(tmux -S "$1" capture-pane -p -t "$2" 2>/dev/null)" || return 1
  __t="$(printf '%s\n' "$__scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80' rows)"
  [ -n "$__t" ] || return 1
  printf '%s\n' "$__t"
}

# __mux_dialog_scan < capture: 1 when the dialog footer holds SMART_COMPACT_DIALOG_HINT_RE (a dialog
# that took the whole input area; only asked when no box was found), else 0.
__mux_dialog_scan() {
  SC_HINT="$SMART_COMPACT_DIALOG_HINT_RE" SC_N="$SMART_COMPACT_DIALOG_FOOTER_LINES" LC_ALL=C awk '
    /[^ ]/ { L[++n] = $0 }
    END { d = 0
      for (i = n; i >= 1 && i > n - ENVIRON["SC_N"]; i--) if (tolower(L[i]) ~ ENVIRON["SC_HINT"]) d = 1
      print d }'
}

# __mux_inputbox_state <backend words...>: empty, placeholder, draft, dialog, queued or unsure. One box
# line with the cursor right after the prompt (col 2, 0-based) is empty or a suggested placeholder;
# anything else in a box is a draft. Every caller treats dialog like unsure. With BOX_QUEUED_OK=1 (only
# the forced flow's start, whose /compact is meant to queue behind the message) a queued message does
# not count.
__mux_inputbox_state() {
  local __scr __cur __box __n __row __has __x __y='' __mode='' __at_prompt=0 __dlg=0 __que=0 __qbox=0 __leave
  case "${1:-}" in
    tmux)
      [ -n "${2:-}" ] && [ -n "${3:-}" ] || { printf unsure; return 0; }
      __scr="$(tmux -S "$2" capture-pane -p -t "$3" 2>/dev/null)" || { printf unsure; return 0; }
      __cur="$(tmux -S "$2" display-message -p -t "$3" '#{cursor_x} #{cursor_y} #{pane_in_mode}' 2>/dev/null)" || { printf unsure; return 0; }
      read -r __x __y __mode _ <<< "$__cur"
      # In copy mode the pane eats typed keys. With BOX_LEAVE_COPY_MODE=idle copy mode's cancel goes out only once
      # __box_copy_mode saw the user idle (timer in BOX_COPY_MODE_DIR, the looked-at session's directory; none: never),
      # and the box is unsure until then; a mode it cannot leave (clock-mode), or another one under it, stays unsure.
      case "$__mode" in ''|0|*[!0-9]*) ;; *)
        __leave=0
        if [ "${BOX_LEAVE_COPY_MODE:-0}" = idle ] && [ -n "${BOX_COPY_MODE_DIR:-}" ]; then
          __box_copy_mode "$2" "$3" "$BOX_COPY_MODE_DIR" >/dev/null && __leave=1
        fi
        if [ "$__leave" = 1 ]; then
          __scr="$(tmux -S "$2" capture-pane -p -t "$3" 2>/dev/null)" || { printf unsure; return 0; }
          __cur="$(tmux -S "$2" display-message -p -t "$3" '#{cursor_x} #{cursor_y} #{pane_in_mode}' 2>/dev/null)" || { printf unsure; return 0; }
          read -r __x __y __mode _ <<< "$__cur"
        fi ;;
      esac
      # (out of any mode: a timer kept from before is dropped, so coming back into copy mode starts over)
      if [ "$__mode" = 0 ] && [ "${BOX_LEAVE_COPY_MODE:-0}" = idle ] && [ -n "${BOX_COPY_MODE_DIR:-}" ]; then
        __box_copy_drop "$2" "$3" "$BOX_COPY_MODE_DIR"
      fi
      case "$__y" in ''|*[!0-9]*) printf unsure; return 0 ;; esac
      [ "$__mode" = 0 ] || { printf unsure; return 0; }
      __box="$(printf '%s\n' "$__scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80')"
      [ -n "$__box" ] || __dlg="$(printf '%s\n' "$__scr" | __mux_dialog_scan)"
      ;;
    *) printf unsure; return 0 ;;
  esac
  case "$__x" in ''|*[!0-9]*) printf unsure; return 0 ;; esac
  [ "$__dlg" = 1 ] && { printf dialog; return 0; }
  [ -n "$__box" ] || { printf unsure; return 0; }
  read -r __n __row __has __dlg __que __qbox <<< "$__box"
  [ "$__dlg" = 1 ] && { printf dialog; return 0; }
  [ "$__que" = 1 ] && [ "${BOX_QUEUED_OK:-0}" != 1 ] && { printf queued; return 0; }
  [ "$__x" = 2 ] && [ "$__y" = "$__row" ] && __at_prompt=1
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

# ---- tmux's copy mode: left once the user is idle ----
# The user counts as still there while any of these changes (measured in
# docs/superpowers/spikes/2026-12-23-copy-mode-idle-signals.md). history_size is not one of them: it grows
# with the pane's output while the user does nothing.
SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC="${SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC:-120}"
# How often a process waiting for a box it cannot read (a dialog, copy mode) looks again.
SMART_COMPACT_BOX_POLL_SEC="${SMART_COMPACT_BOX_POLL_SEC:-2}"
# (tests/fakes/tmux checks this exact format: change it there too)
__BOX_COPY_MODE_FMT='#{pane_in_mode}|#{pane_mode}|#{scroll_position}|#{copy_cursor_x}|#{copy_cursor_y}|#{selection_present}|#{selection_start_x}|#{selection_start_y}|#{selection_end_x}|#{selection_end_y}'

# __box_copy_mode <socket> <pane> <dir>: one look at the pane's mode. The time of the last change of the
# values above is kept in <dir>/smart-compact-copy-mode (the pane, `<start> <last look>` in microseconds,
# the values), so whoever looks at that pane next goes on with the same timer. A timer of another pane, or
# one nobody looked at for the idle time and at least SMART_COMPACT_TMUX_COPY_MODE_STALE_SEC (the user may
# have left and come back unseen), starts again. When writing it in <dir> fails (<dir> cannot be written, a full
# disk), the timer goes to a file of the pane's under the temp dir (a note on stderr when it starts there), and is read
# from there until it is dropped; with nowhere to keep it at all, copy mode is left at once (a note too).
#   off   (rc 0) not in a mode (the timer dropped), or just left with one `-X cancel` once the values held
#                still for SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC
#   wait  (rc 1) in a mode, the user not idle for that long yet
#   stuck (rc 2) still in a mode after that cancel (clock-mode, or another mode under it), or the pane
#                cannot be read; either way the timer is dropped and starts again at the next look
# BOX_PANE_MODE is the pane's #{pane_mode} as read (e.g. copy-mode, clock-mode).
SMART_COMPACT_TMUX_COPY_MODE_STALE_SEC="${SMART_COMPACT_TMUX_COPY_MODE_STALE_SEC:-30}"
# __box_copy_file <socket> <pane> <dir>: where __box_copy_mode reads that pane's timer: <dir>/smart-compact-copy-mode,
# or the pane's file under the temp dir when that one holds it or <dir> cannot be written.
__box_copy_file() {
  local b
  b="$(__box_key "$1" "$2").copy-mode"
  if [ -e "$b" ] || [ ! -d "$3" ] || [ ! -w "$3" ]; then printf '%s' "$b"; else printf '%s' "$3/smart-compact-copy-mode"; fi
}
# __box_copy_drop <socket> <pane> <dir>: the timer dropped, from both places.
__box_copy_drop() { rm -f "$3/smart-compact-copy-mode" "$(__box_key "$1" "$2").copy-mode" 2>/dev/null; }
# __box_copy_put <file> <lines...>: the timer written whole into <file> (0), or nothing changed there (1).
__box_copy_put() {
  local f="$1" tmp
  shift
  tmp="$(mktemp "$f.XXXXXX" 2>/dev/null)" || return 1
  { printf '%s\n' "$@" > "$tmp" && mv -f "$tmp" "$f"; } 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
}
# BOX_COPY_LEFT=1 when this look found copy mode left since the last one (by the user, or by its own cancel).
__box_copy_mode() {
  local f b q inmode sig now idle stale k='' t1='' t2='' osig='' since every go=0
  BOX_COPY_LEFT=0
  f="$(__box_copy_file "$1" "$2" "$3")" b="$(__box_key "$1" "$2").copy-mode"
  q="$(tmux -S "$1" display-message -p -t "$2" "$__BOX_COPY_MODE_FMT" 2>/dev/null)" || { __box_copy_drop "$@"; printf stuck; return 2; }
  inmode="${q%%|*}" sig="${q#*|}"
  BOX_PANE_MODE="${sig%%|*}"
  case "$inmode" in
    0) [ ! -e "$f" ] || BOX_COPY_LEFT=1; __box_copy_drop "$@"; printf off; return 0 ;;
    ''|*[!0-9]*) __box_copy_drop "$@"; printf stuck; return 2 ;;
  esac
  now="${EPOCHREALTIME/./}" idle="$(__sec_us "$SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC")"
  stale="$(__sec_us "$SMART_COMPACT_TMUX_COPY_MODE_STALE_SEC")"; [ "$stale" -ge "$idle" ] || stale="$idle"
  { IFS= read -r k; read -r t1 t2; IFS= read -r osig; } 2>/dev/null < "$f"
  case "$t1$t2" in ''|*[!0-9]*) t1='' ;; esac
  since="$t1"
  if [ "$k" != "$1 $2" ] || [ "$osig" != "$sig" ] || [ -z "$t1" ] || [ $((now - t2)) -ge "$stale" ]; then since="$now"; fi
  [ $((now - since)) -lt "$idle" ] || go=1
  # (rewritten on a change, else at most once a second or a quarter of the idle time: the send steps look
  # every 50 ms)
  every=$((idle / 4)); [ "$every" -le 1000000 ] || every=1000000
  if [ "$go" = 0 ] && { [ "$since" != "$t1" ] || [ $((now - t2)) -ge "$every" ]; }; then
    # (the session dir first; once that fails, the pane's file, which is then read until the timer is dropped)
    if [ "$f" != "$b" ] && __box_copy_put "$f" "$1 $2" "$since $now" "$sig"; then :
    elif mkdir -p "${b%/*}" 2>/dev/null && __box_copy_put "$b" "$1 $2" "$since $now" "$sig"; then
      [ "$f" = "$b" ] || rm -f "$f" 2>/dev/null
      { [ "$f" = "$b" ] && [ -n "$k" ]; } || echo "smart-compact: $3 cannot be written; the copy mode timer of pane $2 is kept in $b" >&2
    else
      echo "smart-compact: the copy mode timer of pane $2 cannot be kept anywhere ($f); leaving copy mode now" >&2
      go=1
    fi
  fi
  if [ "$go" = 1 ]; then
    __box_copy_drop "$@"
    tmux -S "$1" send-keys -t "$2" -X cancel >/dev/null 2>&1
    q="$(tmux -S "$1" display-message -p -t "$2" '#{cursor_x} #{cursor_y} #{pane_in_mode}' 2>/dev/null)"
    read -r _ _ q _ <<< "$q"
    [ "$q" = 0 ] || { printf stuck; return 2; }
    BOX_COPY_LEFT=1
    printf off; return 0
  fi
  printf wait; return 1
}

# __box_copy_waiting <backend words...>: after a look that read unsure, whether that was the user in copy mode, for
# callers that asked to wait for it (BOX_LEAVE_COPY_MODE=idle with BOX_COPY_MODE_DIR). One more look
# (__box_copy_mode). 0: the user is not idle in it yet, with the pane in copy-mode or view-mode (a mode such as
# clock-mode is an unreadable box as before, not someone reading). 2: copy mode was left since the look before (by
# the user, or by the cancel of this look): look at the box again. 1: neither.
__box_copy_waiting() {
  local rc
  [ "${BOX_LEAVE_COPY_MODE:-0}" = idle ] && [ -n "${BOX_COPY_MODE_DIR:-}" ] && [ "$1" = tmux ] || return 1
  __box_copy_mode "$2" "$3" "$BOX_COPY_MODE_DIR" >/dev/null; rc=$?
  [ "$rc" != 0 ] || [ "$BOX_COPY_LEFT" != 1 ] || return 2
  [ "$rc" = 1 ] && { [ "$BOX_PANE_MODE" = copy-mode ] || [ "$BOX_PANE_MODE" = view-mode ]; }
}

# __box_in_copy_mode <socket> <pane>: the pane is in copy-mode or view-mode now. Only looks (no timer, no key).
__box_in_copy_mode() {
  local q m
  q="$(tmux -S "$1" display-message -p -t "$2" "$__BOX_COPY_MODE_FMT" 2>/dev/null)" || return 1
  m="${q#*|}"; m="${m%%|*}"
  case "${q%%|*}" in ''|0|*[!0-9]*) return 1 ;; esac
  [ "$m" = copy-mode ] || [ "$m" = view-mode ]
}

# A CR that Claude Code reads together with the text typed before it becomes a newline in the box, not a
# submit (one tmux call for both, or two calls while Claude Code is slow to read). So a CR after typed text
# goes out only once the box shows that text. A box that does not show it (a dialog, say) gets no CR at all,
# since a CR there could pick a dialog option (spec F, story 6): the send waits as a box that cannot be read,
# and gives up after this long.
SMART_COMPACT_TYPED_WAIT_SEC="${SMART_COMPACT_TYPED_WAIT_SEC:-120}"

# __box_shows <tmux socket> <pane> <text>: waits up to SMART_COMPACT_TYPED_WAIT_SEC for the box to hold
# <text> (spaces and newlines aside). 1 when it never did. BOX_ON_PAUSE, when set, is called with 1 once the
# box has not shown it for SMART_COMPACT_SEND_GRACE_SEC (then it is looked at less often, as a paused send
# step), and with 0 and this function's rc when the wait ends.
__box_shows() {
  local want t0 end grace now paused=0 rc=1
  want="$(printf '%s' "$3" | LC_ALL=C tr -d ' \t\r\n')"
  t0="${EPOCHREALTIME/./}"
  end=$(( t0 + $(__sec_us "$SMART_COMPACT_TYPED_WAIT_SEC") )) grace=$(( t0 + $(__sec_us "$SMART_COMPACT_SEND_GRACE_SEC") ))
  while :; do
    if [ "$(__mux_box_text "$1" "$2")" = "$want" ]; then rc=0; break; fi
    now="${EPOCHREALTIME/./}"
    [ "$now" -lt "$end" ] || break
    if [ "$paused" = 0 ] && [ "$now" -ge "$grace" ] && [ -n "${BOX_ON_PAUSE:-}" ]; then
      paused=1; "$BOX_ON_PAUSE" 1 || true
    fi
    if [ "$paused" = 1 ]; then sleep "$SMART_COMPACT_SEND_PAUSE_POLL_SEC"; else sleep "$SMART_COMPACT_SEND_POLL_SEC"; fi
  done
  [ "$paused" = 0 ] || "$BOX_ON_PAUSE" 0 "$rc" || true
  return "$rc"
}

# __sec_us <seconds>: a number such as 3 or 0.5 in microseconds. (`10#<int>0 / 10` reads an empty integer
# part, as in .5, as 0.)
__sec_us() {
  local f=''
  [[ "$1" != *.* ]] || f="${1#*.}"
  f="${f}000000"
  printf '%s' $(( 10#${1%%.*}0 / 10 * 1000000 + 10#${f:0:6} ))
}

# __mux_send <backend words...> <text>: types <text>, then a CR once the box shows it (__box_shows), as two
# calls. The backend's rc; 3 with no CR when the box never showed <text> (it may still be in the box).
# BOX_AFTER_TYPE, when set, runs right after the typing; BOX_BEFORE_CR runs once the box shows <text>, and
# its failure means no CR (1).
__mux_send() {
  case "${1:-}" in
    tmux)
      tmux -S "$2" send-keys -l -t "$3" "$4" >/dev/null 2>&1 || return
      [ -z "${BOX_AFTER_TYPE:-}" ] || "$BOX_AFTER_TYPE" || true
      __box_shows "$2" "$3" "$4" || return 3
      [ -z "${BOX_BEFORE_CR:-}" ] || "$BOX_BEFORE_CR" || return 1
      tmux -S "$2" send-keys -l -t "$3" $'\r' >/dev/null 2>&1
      ;;
    *) return 1 ;;
  esac
}

# __mux_cr <backend words...>: only a CR, which submits what is in the box. The backend's rc.
__mux_cr() {
  case "${1:-}" in
    tmux) tmux -S "$2" send-keys -l -t "$3" $'\r' >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# __mux_type <backend words...> <text>: types one line into the box without a CR (a newline would
# submit). tmux reads an argument starting with - as a flag unless -- comes first, and a ; ending the
# last argument as a command separator, so text starting with - gets a --, and the ;s it ends with go as
# hex keys (3b). The backend's rc.
__mux_type() {
  local __t="$4" __n=0 __k=()
  case "$4" in *$'\n'*|'') return 1 ;; esac
  [ "${1:-}" = tmux ] || return 1
  while [ "${__t%;}" != "$__t" ]; do __t="${__t%;}"; __n=$((__n + 1)); done
  if [ -n "$__t" ]; then
    case "$__t" in
      -*) tmux -S "$2" send-keys -l -t "$3" -- "$__t" >/dev/null 2>&1 || return ;;
      *) tmux -S "$2" send-keys -l -t "$3" "$__t" >/dev/null 2>&1 || return ;;
    esac
  fi
  # (16 at most per send-keys: Claude Code once ignored one with 64 keys or more)
  while [ "$__n" -gt 0 ]; do
    __k=(); while [ "$__n" -gt 0 ] && [ "${#__k[@]}" -lt 16 ]; do __k+=(3b); __n=$((__n - 1)); done
    tmux -S "$2" send-keys -t "$3" -H "${__k[@]}" >/dev/null 2>&1 || return
  done
}

# __mux_key <backend words...> <key...>: named keys in one call.
__mux_key() {
  local __s="$2" __p="$3"
  case "${1:-}" in
    tmux) shift 3; tmux -S "$__s" send-keys -t "$__p" "$@" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# __mux_paste <backend words...> <text>: <text> as one bracketed paste, so its newlines do not submit.
# A named buffer of this process, deleted afterwards, so the user's own buffers are untouched. The
# backend's rc.
__mux_paste() {
  local __d __f __b __rc
  [ -n "$4" ] || return 1
  __d="$(__tmp_dir)"
  mkdir -p "$__d" 2>/dev/null && __f="$(mktemp "$__d/ic-paste.XXXXXX" 2>/dev/null)" || return 1
  case "${1:-}" in
    tmux)
      printf '%s' "$4" > "$__f" || { rm -f "$__f"; return 1; }
      __b="smart-compact-paste-$$.$RANDOM"
      tmux -S "$2" load-buffer -b "$__b" "$__f" >/dev/null 2>&1 \
        && tmux -S "$2" paste-buffer -p -d -b "$__b" -t "$3" >/dev/null 2>&1; __rc=$?
      [ "$__rc" = 0 ] || tmux -S "$2" delete-buffer -b "$__b" >/dev/null 2>&1 ;;
    *) __rc=1 ;;
  esac
  rm -f "$__f"
  return "$__rc"
}

# ---- a draft stashed out of the box before /compact ----
# Shared by the forced flow (its own box) and __round_nudge (another session's). Ctrl+S is a one-slot
# stash and pressed on an empty box pops it, so a caller sends it at most once per compact, after it
# has won its lock. These work on the caller's BOX_PLAN and BOX_DRAFT_* (a caller other than the forced
# flow makes them local). A stash that is taken is handled by __send_draft instead.

# __box_draft_write <file> [<round id> <epoch>]: the draft file (format in docs/smart-compact.md), whole
# or not at all, 0600. The round stamp lets the other session's PostCompact tell this round's draft
# from a stale one.
__box_draft_write() {
  local tmp stamp=''
  rm -f "$1" 2>/dev/null
  [ "$BOX_PLAN" != none ] || return 0
  [ -z "${2:-}" ] || stamp="round=$2 at=${3:-0}"$'\n'
  tmp="$(mktemp "$1.XXXXXX" 2>/dev/null)" \
    && { printf 'mode=%s\nreadable=%s\n%s%s\n' "$BOX_PLAN" "$BOX_DRAFT_READABLE" "$stamp" "$BOX_DRAFT_ROWS" > "$tmp" \
      && mv -f "$tmp" "$1" || rm -f "$tmp"; } 2>/dev/null
}

# __box_draft_read <file>: into DF_mode, DF_readable, DF_rid, DF_at and DF_rows.
__box_draft_read() {
  local l n=0 got=0
  DF_mode='' DF_readable=0 DF_rid='' DF_at='' DF_rows=''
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
    if [ "$got" = 1 ]; then DF_rows+=$'\n'"$l"; else DF_rows="$l" got=1; fi
  done < "$1"
  # (as $(sed ...) read them: trailing empty rows dropped)
  while [[ "$DF_rows" == *$'\n' ]]; do DF_rows="${DF_rows%$'\n'}"; done
  return 0
}

# __box_cleared <backend words...>: waits up to 1 s for the box to read
# empty (or a placeholder: nothing typed). Looks while the user works in copy mode (__box_copy_waiting) do
# not count: the wait goes on until copy mode is left, for up to SMART_COMPACT_SEND_COPY_MODE_MAX_SEC, then 1 with
# BOX_COPY_GAVE_UP=1.
__box_cleared() {
  local i=0 cap rc
  BOX_COPY_GAVE_UP=0
  cap=$(( $(date +%s) + SMART_COMPACT_SEND_COPY_MODE_MAX_SEC ))
  while [ "$i" -lt 10 ]; do
    case "$(__mux_inputbox_state "$@")" in
      empty|placeholder) return 0 ;;
      unsure)
        __box_copy_waiting "$@"; rc=$?
        if [ "$rc" = 0 ]; then
          [ "$(date +%s)" -lt "$cap" ] || { BOX_COPY_GAVE_UP=1; return 1; }
          sleep 0.5; continue
        fi
        [ "$rc" != 2 ] || continue ;;
    esac
    sleep 0.1; i=$((i + 1))
  done
  return 1
}

# ---- a draft taller than the box (`↑ N more` / `↓ M more` on its borders), tmux only ----
# Moving the cursor scrolls hidden rows into the box and the counts follow (measured in
# docs/smart-compact.md). Every Up or Down count comes from the counts, the box's rows and the cursor's
# row, and each move is checked on the screen before the next, so the cursor never leaves the box: Up on
# the first row or Down on the last one does not do anything fixed. A move that does not land as counted
# stops all moving. Two processes moving the same cursor would break each other's counts, hence a lock
# per pane, which __box_unsendable never waits for.

# __box_view <socket> <pane>: one capture and one cursor query into BV_n (box rows on screen), BV_row
# (screen line of the first), BV_above/BV_below (the counts), BV_hint, BV_pasted, BV_rows, BV_x, BV_y,
# BV_at (the cursor's row in the whole draft) and BV_total. 1 when there is no box, a mode is on or the
# cursor is not in a box row.
__box_view() {
  local scr cur h
  scr="$(tmux -S "$1" capture-pane -p -t "$2" 2>/dev/null)" || return 1
  cur="$(tmux -S "$1" display-message -p -t "$2" '#{cursor_x} #{cursor_y} #{pane_in_mode}' 2>/dev/null)" || return 1
  read -r BV_x BV_y BV_mode _ <<< "$cur"
  h="$(printf '%s\n' "$scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80' view)"
  [ -n "$h" ] || return 1
  read -r BV_n BV_row BV_above BV_below BV_hint BV_pasted <<< "${h%%$'\n'*}"
  case "$h" in *$'\n'*) BV_rows="${h#*$'\n'}" ;; *) BV_rows='' ;; esac
  case "$BV_x$BV_y$BV_mode$BV_n$BV_row$BV_above$BV_below" in ''|*[!0-9]*) return 1 ;; esac
  [ "$BV_mode" = 0 ] && [ "$BV_n" -ge 1 ] && [ "$BV_y" -ge "$BV_row" ] && [ "$BV_y" -lt $((BV_row + BV_n)) ] || return 1
  BV_at=$((BV_above + BV_y - BV_row)) BV_total=$((BV_above + BV_n + BV_below))
}

# __box_view_rows: BV_rows into the array BVR, with the empty last rows a command substitution dropped.
__box_view_rows() {
  mapfile -t BVR <<< "$BV_rows"
  while [ "${#BVR[@]}" -lt "$BV_n" ]; do BVR+=(''); done
}

# __box_key <socket> <pane>: the path, without suffix, of this pane's lock and paste mark.
__box_key() { printf '%s/smart-compact-box-%s' "$(__tmp_dir)" "$(printf '%s %s' "$1" "$2" | cksum | cut -d' ' -f1)"; }

# __box_lock <socket> <pane> [<seconds>]: this pane's box lock (flock), waited for up to <seconds> (default
# not at all): 1 when another process still has it.
__box_lock() {
  local f fd
  f="$(__box_key "$1" "$2").lock"
  mkdir -p "${f%/*}" 2>/dev/null || return 1
  { exec {fd}>>"$f"; } 2>/dev/null || return 1
  if [ -n "${3:-}" ]; then flock -w "$3" "$fd" 2>/dev/null; else flock -n "$fd" 2>/dev/null; fi || { exec {fd}>&-; return 1; }
  __BOX_LOCK_FD="$fd"
}
__box_unlock() {
  local fd="${__BOX_LOCK_FD:-}"
  [ -n "$fd" ] || return 0
  flock -u "$fd" 2>/dev/null
  exec {fd}>&-
  __BOX_LOCK_FD=''
}

# __box_goto <socket> <pane> <row>: from BV_at (a fresh __box_view) to <row> of the draft by Up or Down,
# at most 40 keys at a time, each batch followed by up to 1 s for the screen to show the cursor where it
# counted with the same total, and the next batch counted from that screen. 1 otherwise, and the caller
# moves no more: keys still on their way would add up with any count taken from this screen.
__box_goto() {
  local n k i b want total="$BV_total"
  local -a keys
  while [ "$BV_at" != "$3" ]; do
    n=$(($3 - BV_at)) k=Down
    [ "$n" -ge 0 ] || n=$((-n)) k=Up
    b=$n; [ "$b" -le 40 ] || b=40
    if [ "$k" = Up ]; then want=$((BV_at - b)); else want=$((BV_at + b)); fi
    keys=(); for ((i = 0; i < b; i++)); do keys+=("$k"); done
    __mux_key tmux "$1" "$2" "${keys[@]}" || return 1
    for ((i = 0; i < 10; i++)); do
      __box_view "$1" "$2" && [ "$BV_total" = "$total" ] && [ "$BV_at" = "$want" ] && break
      sleep 0.1
    done
    [ "$i" -lt 10 ] || return 1
  done
  return 0
}

# __box_view_sum: a checksum of what a fresh __box_view shows, the cursor included.
__box_view_sum() { printf '%s %s %s %s %s\n%s' "$BV_above" "$BV_below" "$BV_x" "$BV_y" "$BV_n" "$BV_rows" | cksum; }

# __box_cells <text>: how many cells it takes (wide characters 2).
__box_cells() {
  SC_TXT="$1" LC_ALL=C awk "$__BOX_AWK_U8"'BEGIN { u8init(); n = u8split(ENVIRON["SC_TXT"]); c = 0
    for (i = 1; i <= n; i++) c += WD[i]; print c }'
}

# __box_submit <text> <backend words...>: types <text> into a box the caller has just emptied, then a
# CR once the box shows it (__box_shows), as two calls. 0: both went through. 2: <text> did not go in.
# 3: <text> may be in the box but no CR went through (the box never showed <text>, or the CR failed even
# after one retry): the caller must not press Ctrl+S (it would stash <text> over the draft) or type
# anything after it.
__box_submit() {
  local t="$1" want got
  shift
  # (BOX_BEFORE_SUBMIT <backend words...>: the caller's last look right before <text> goes in; non-zero is 2)
  [ -z "${BOX_BEFORE_SUBMIT:-}" ] || "$BOX_BEFORE_SUBMIT" "$@" || return 2
  if ! __mux_type "$@" "$t"; then
    # (read for up to 1 s, not once: a box still redrawing must not pass for one without <text>)
    __box_cleared "$@" && return 2
    return 3
  fi
  __box_shows "$2" "$3" "$t" || return 3
  __mux_cr "$@" && return 0
  want="$(printf '%s' "$t" | LC_ALL=C tr -d ' \t\r\n')"
  got="$(__mux_box_text "$2" "$3")" && [ "$got" = "$want" ] && __mux_cr "$@" && return 0
  return 3
}

# __box_stash_send <text> <backend words...>: one Ctrl+S, then <text> once the box reads empty. 1: it did
# not get empty, nothing typed. 2: nothing of <text> is in the box (a second Ctrl+S popped the stash
# back). 3: the CR failed: no second Ctrl+S, which would stash <text> in the draft's place.
__box_stash_send() {
  local t="$1" rc
  shift
  __mux_key "$@" C-s || return 2
  __box_cleared "$@" || return 1
  __box_submit "$t" "$@"; rc=$?
  [ "$rc" = 2 ] && __mux_key "$@" C-s
  return "$rc"
}

# __draft_save <text> [<dir>]: keeps <text> in a 0600 file of its own and prints its path. One file per
# draft, so a later one never replaces one not read yet.
__draft_save() {
  local d="${2:-${SDIR:-}}" f
  [ -n "$d" ] || return 1
  f="$(umask 077; mkdir -p "$d" 2>/dev/null && mktemp "$d/smart-compact-draft-saved.$(date +%Y%m%d-%H%M%S).XXXXXX" 2>/dev/null)" || return 1
  printf '%s\n' "$1" > "$f" 2>/dev/null || { rm -f "$f"; return 1; }
  printf '%s' "$f"
}

# ---- characters and their cells in awk ----
# Byte-based awk (LC_ALL=C) with its own UTF-8 decoding, so no UTF-8 locale is needed.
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
'

# ---- the blocked prompt (compared with the box after the compact, put back when Claude Code did not) ----
# The rules are in docs/smart-compact.md (story 2, a prompt that starts the flow).

# What goes into the box for an image whose file is gone (N is its number): it must not read as a placeholder.
SMART_COMPACT_IMAGE_MISSING='[圖片遺失 #N]'

# __prompt_box_read <socket> <pane>: one capture: "<N of ↑ N more> <M of ↓ M more> <1 with the stash hint, else 0>", then the box's rows
# (as __mux_box_read gives them). Fails with no box.
__prompt_box_read() {
  local __scr __t __up __down __hint
  __scr="$(tmux -S "$1" capture-pane -p -t "$2" 2>/dev/null)" || return 1
  __t="$(printf '%s\n' "$__scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80' view)"
  [ -n "$__t" ] || return 1
  read -r _ _ __up __down __hint _ <<< "${__t%%$'\n'*}"
  printf '%s %s %s\n' "$__up" "$__down" "$__hint"
  case "$__t" in *$'\n'*) printf '%s\n' "${__t#*$'\n'}" ;; esac
}

# The placeholders Claude Code shows in the box (a paste, an image, a truncated text, a team setup guide), as an ERE on
# the box's text with every space and row break taken out, so one cut anywhere is found as well.
SMART_COMPACT_PLACEHOLDER_RE='\[(Pastedtext#[0-9]+(\+[0-9]+lines)?|Image#[0-9]+|\.\.\.Truncatedtext#[0-9]+\+[0-9]+lines\.\.\.|'$'\xe2\x9c\xa6''Teamsetupguide#[0-9]+)\]'

# __rows_have_placeholder <rows>: 0 when rows already read (as __mux_box_read gives them, without its first line) hold a
# placeholder.
__rows_have_placeholder() {
  local r="${1//[$' \n']/}" LC_ALL=C
  [[ "$r" =~ $SMART_COMPACT_PLACEHOLDER_RE ]]
}

# __prompt_file <prompt>: a new 0600 file holding the prompt and an x after it, its path. The prompt goes to awk
# through it, not the environment: one environment string holds about 128 KiB, and a hook prompt can be longer.
__prompt_file() {
  local f
  f="$(mktemp "${TMPDIR:-/tmp}/smart-compact-prompt.XXXXXX")" || return 1
  printf '%sx' "$1" > "$f" || { rm -f "$f"; return 1; }
  printf '%s' "$f"
}
# readp(): the prompt in the file of SC_PROMPT_FILE (__prompt_file), without the x.
__PROMPT_AWK_READ='
  function readp(    f, l, p, k) {
    f = ENVIRON["SC_PROMPT_FILE"]; p = ""; k = 0
    while ((getline l < f) > 0) p = p (k++ ? "\n" : "") l
    close(f)
    return substr(p, 1, length(p) - 1)
  }'

# __prompt_same <prompt> <up> <down> < rows: rc 0 when the box's rows show the prompt the hook got, else 1.
# <up>/<down> are the rows hidden above/below (↑/↓ N more): the rows shown have to be found in the prompt in
# order, from its start when none is hidden above and up to its end when none is hidden below.
# Byte-based (LC_ALL=C).
__prompt_same() {
  local f rc
  f="$(__prompt_file "$1")" || return 1
  SC_PH_RE="$SMART_COMPACT_PLACEHOLDER_RE" SC_PROMPT_FILE="$f" SC_UP="$2" SC_DOWN="$3" SC_TXT="$(cat; printf x)" LC_ALL=C awk "$__PROMPT_AWK_READ"'
    # mseg(a, b, j): elements K[a..b] matched from byte j of O; the byte after them, or -1
    function mseg(a, b, j,    x, e, c) {
      for (x = a; x <= b; x++) {
        e = K[x]
        if (e == "O") { if (substr(O, j, 1) == " ") j++; continue }
        c = (e == "W") ? " " : (e == "P") ? "\002" : (e == "I") ? "\003" : substr(e, 2)
        if (substr(O, j, 1) != c) return -1
        j++
      }
      return j
    }
    function isph(e) { return e == "P" || e == "I" || e == "S" }
    BEGIN {
      t = ENVIRON["SC_TXT"]; t = substr(t, 1, length(t) - 1); sub(/\n+$/, "", t)
      gsub(/\n/, "\001", t); n = length(t)
      # Placeholders are found with every space and row break taken out, so one wrapped at a space and
      # one cut anywhere are both found.
      s = ""; m = 0
      for (i = 1; i <= n; i++) { c = substr(t, i, 1); if (c != " " && c != "\001") { s = s c; MAP[++m] = i } }
      re = ENVIRON["SC_PH_RE"]
      off = 0; rest = s
      while (match(rest, re)) {
        a = off + RSTART; b = off + RSTART + RLENGTH - 1; ph = substr(rest, RSTART, RLENGTH)
        PE[MAP[a]] = MAP[b]; PT[MAP[a]] = (ph ~ /^\[Pasted/) ? "P" : (ph ~ /^\[Image/) ? "I" : "S"
        off = b; rest = substr(s, b + 1)
      }
      # The box as elements: L<byte>, W (spaces, maybe with row breaks), O (row breaks only: a space or
      # nothing), P/I (a paste/an image) and S (any stretch).
      k = 0; i = 1
      while (i <= n) {
        if (i in PE) { R[++k] = PT[i]; i = PE[i] + 1; continue }
        c = substr(t, i, 1)
        if (c == " " || c == "\001") {
          sp = 0
          while (i <= n && !(i in PE) && ((c = substr(t, i, 1)) == " " || c == "\001")) { if (c == " ") sp = 1; i++ }
          R[++k] = sp ? "W" : "O"; continue
        }
        R[++k] = "L" c; i++
      }
      # (spaces at either end or next to a placeholder are not compared)
      nk = 0
      for (i = 1; i <= k; i++) {
        if ((R[i] == "W" || R[i] == "O") && (i == 1 || i == k || isph(R[i - 1]) || isph(R[i + 1]))) continue
        K[++nk] = R[i]
      }
      # The prompt: each <pasted_content> is \002, each [Image #N] outside them \003, whitespace one space.
      p = readp(); O = ""
      while ((i = index(p, "<pasted_content id=\"")) > 0) {
        pre = substr(p, 1, i - 1); r = substr(p, i + 20)
        j = index(r, "\""); if (j == 0) break
        id = substr(r, 1, j - 1); r = substr(r, j + 1)
        if (substr(r, 1, 1) != ">") break
        cl = "</pasted_content id=\"" id "\">"; j = index(r, cl); if (j == 0) break
        gsub(/\[Image #[0-9]+\]/, "\003", pre)
        O = O pre "\002"; p = substr(r, j + length(cl))
      }
      gsub(/\[Image #[0-9]+\]/, "\003", p); O = O p
      gsub(/[ \t\r\n]+/, " ", O)
      gsub(/ ?\002 ?/, "\002", O); gsub(/ ?\003 ?/, "\003", O)
      sub(/^ /, "", O); sub(/ $/, "", O)
      len = length(O)
      # Segments between the S elements; rows hidden above or below let that end start or end anywhere.
      up = (ENVIRON["SC_UP"] + 0 > 0); down = (ENVIRON["SC_DOWN"] + 0 > 0); ns = 1; SA[1] = 1
      for (i = 1; i <= nk; i++) if (K[i] == "S") { SB[ns] = i - 1; SA[++ns] = i + 1 }
      SB[ns] = nk
      j = 1
      for (q = 1; q <= ns; q++) {
        first = (q == 1 && !up); last = (q == ns && !down)
        if (first) {
          r = mseg(SA[q], SB[q], 1)
          if (r < 0 || (last && r != len + 1)) exit 1
          j = r; continue
        }
        found = 0
        for (x = j; x <= len + 1; x++) {
          r = mseg(SA[q], SB[q], x)
          if (r < 0 || (last && r != len + 1)) continue
          found = 1; break
        }
        if (!found) exit 1
        j = r
      }
      exit 0
    }'
  rc=$?
  rm -f "$f"
  return "$rc"
}

# __prompt_plan <prompt>: the keys that put the prompt back, as records ending in \036: first
# C<the N of every [Image #N], space-separated>, then T<text to type> (at most 200 characters, see __prompt_put), N (a newline),
# P<text to paste> or I<N of [Image #N]>. Each <pasted_content> is one paste, with a newline added when
# its text has one (Claude Code dropped a final newline of the paste and adds it back to the count).
__prompt_plan() {
  local f rc
  f="$(__prompt_file "$1")" || return 1
  SC_PROMPT_FILE="$f" LC_ALL=C awk "$__BOX_AWK_U8$__PROMPT_AWK_READ"'
    function emit(r) { OUT = OUT r "\036" }
    function text(s,    lines, nl, a, i, j, m, pre, num, chunk, c) {
      nl = split(s, lines, "\n")
      for (a = 1; a <= nl; a++) {
        if (a > 1) emit("N")
        s = lines[a]
        while (s != "") {
          if (match(s, /\[Image #[0-9]+\]/)) { pre = substr(s, 1, RSTART - 1); num = substr(s, RSTART + 8, RLENGTH - 9); s = substr(s, RSTART + RLENGTH) }
          else { pre = s; num = ""; s = "" }
          m = u8split(pre); chunk = ""; c = 0
          for (i = 1; i <= m; i++) { chunk = chunk CH[i]; if (++c == 200) { emit("T" chunk); chunk = ""; c = 0 } }
          if (chunk != "") emit("T" chunk)
          if (num != "") { emit("I" num); NI = NI (NI == "" ? "" : " ") num }
        }
      }
    }
    BEGIN { u8init(); p = readp(); OUT = ""; NI = ""
      while ((i = index(p, "<pasted_content id=\"")) > 0) {
        pre = substr(p, 1, i - 1); r = substr(p, i + 20)
        j = index(r, "\""); if (j == 0) break
        id = substr(r, 1, j - 1); r = substr(r, j + 1)
        if (substr(r, 1, 1) != ">") break
        cl = "</pasted_content id=\"" id "\">"; j = index(r, cl); if (j == 0) break
        body = substr(r, 2, j - 2); r = substr(r, j + length(cl))
        sub(/\n\n$/, "", pre); sub(/^\n/, "", body); sub(/\n$/, "", body); sub(/^\n/, "", r)
        # (the one more newline Claude Code puts before text that follows, unless that is the next paste)
        if (index(r, "\n\n<pasted_content id=\"") != 1) sub(/^\n/, "", r)
        text(pre)
        emit("P" body (index(body, "\n") ? "\n" : ""))
        p = r
      }
      text(p)
      printf "C%s\036%s", NI, OUT }' </dev/null
  rc=$?
  rm -f "$f"
  return "$rc"
}

# __prompt_text <prompt>: the prompt with each <pasted_content> replaced by its text, for a copy a person reads.
__prompt_text() {
  local rec t=''
  while IFS= read -r -d $'\036' rec; do
    case "${rec:0:1}" in
      T) t+="${rec:1}" ;;
      N) t+=$'\n' ;;
      I) t+="[Image #${rec:1}]" ;;
      P) rec="${rec:1}"; case "$rec" in *$'\n'*) rec="${rec%?}" ;; esac; t+="$rec" ;;
    esac
  done < <(__prompt_plan "$1")
  printf '%s' "$t"
}

# __prompt_copy <prompt> <image paths, one per line>: __prompt_text (the prompt as it is when that gives nothing),
# then the image paths under "# images:".
__prompt_copy() {
  local t
  t="$(__prompt_text "$1")"
  [ -n "$t" ] || t="$1"
  printf '%s' "$t"
  [ -z "$2" ] || printf '\n\n# images:\n%s' "$2"
}

# __prompt_box_count <socket> <pane> <placeholder start without spaces>: how many the box shows
__prompt_box_count() {
  local __t
  __t="$(__mux_box_text "$1" "$2")" || __t=''
  __t="${__t//"$3"/$'\n'}"
  __t="${__t//[!$'\n']/}"
  printf '%s' "${#__t}"
}

# __prompt_image <N> <the N of every [Image #N]> <image paths, one per line> <session dir>: the file of [Image #N]:
# the path of attachments that goes with N (attachments are in the order of N, not of the text; only when
# there is one per image), else <session dir>/images/<N>.*, where Claude Code also keeps it (a fallback: no
# attachments before 2.1.351). Nothing when neither is a readable file.
__prompt_image() {
  local f='' i
  local -a nums=() paths=()
  read -r -a nums <<< "$2"
  [ -n "$3" ] && mapfile -t paths <<< "$3"
  if [ "${#paths[@]}" = "${#nums[@]}" ]; then
    mapfile -t nums < <(printf '%s\n' "${nums[@]}" | sort -n)
    for ((i = 0; i < ${#nums[@]}; i++)); do [ "${nums[i]}" = "$1" ] && { f="${paths[i]}"; break; }; done
  fi
  if [ -z "$f" ] || [ ! -r "$f" ]; then
    f="$(compgen -G "$4/images/$1.*" | head -n 1)"
    [ -n "$f" ] && [ -r "$f" ] || f=''
  fi
  printf '%s' "$f"
}

# __prompt_put <backend words...> <prompt> <image paths, one per line> <session dir>: puts the prompt into
# the box without a CR. Text is typed (a newline is M-Enter), each paste pasted, and each image pasted as
# its file's path (__prompt_image). Claude Code takes a long typed text for a paste (around 800 characters
# read at once), hence at most 200 per send-keys, each waited for until the box ends with it (up to 1 s) so
# that pieces are not read together. A paste and an image show up a moment later, so the next key waits for them (up to 2 s). rc 0, 1 when a key or a paste failed or the prompt could not be read into keys (nothing typed then),
# 2 when an image file is missing (SMART_COMPACT_IMAGE_MISSING typed in its place).
__prompt_put() {
  local rec kind nums='' f before want now i rc=0 plan
  [ "${1:-}" = tmux ] || return 1
  plan="$(__prompt_plan "$4")" || return 1
  while IFS= read -r -d $'\036' rec; do
    kind="${rec:0:1}" rec="${rec:1}"
    case "$kind" in
      C) nums="$rec" ;;
      T)
        # (spaces alone do not show in __mux_box_text, which drops ASCII spaces only, so they are not waited for)
        case "$rec" in *[!\ ]*) ;; *) __mux_type "$1" "$2" "$3" "$rec" || return 1; continue ;; esac
        before="$(__mux_box_text "$2" "$3")" want="${rec// /}"
        __mux_type "$1" "$2" "$3" "$rec" || return 1
        for ((i = 0; i < 20; i++)); do
          now="$(__mux_box_text "$2" "$3")"
          [ "$now" != "$before" ] && [[ "$now" == *"$want" ]] && break
          sleep 0.05
        done ;;
      N) __mux_key "$1" "$2" "$3" M-Enter || return 1 ;;
      P)
        before="$(__mux_box_text "$2" "$3")"
        __mux_paste "$1" "$2" "$3" "$rec" || return 1
        for ((i = 0; i < 40; i++)); do [ "$(__mux_box_text "$2" "$3")" != "$before" ] && break; sleep 0.05; done ;;
      I)
        f="$(__prompt_image "$rec" "$nums" "$5" "$6")"
        if [ -z "$f" ]; then
          __mux_type "$1" "$2" "$3" "${SMART_COMPACT_IMAGE_MISSING//N/$rec}" || return 1
          rc=2; continue
        fi
        before="$(__prompt_box_count "$2" "$3" '[Image#')"
        __mux_paste "$1" "$2" "$3" "$f" || return 1
        for ((i = 0; i < 40; i++)); do [ "$(__prompt_box_count "$2" "$3" '[Image#')" -gt "$before" ] && break; sleep 0.05; done ;;
    esac
  done <<< "$plan"
  return "$rc"
}

# ---- sending the draft: the stash is taken (spec F, docs/smart-compact.md) ----
# The control side (__send_draft) writes a mark and presses Enter on the draft; the entry hook takes the
# mark on the first UserPromptSubmit after it that is not a hand-back (__send_draft_hook), and holds that
# prompt until the control side writes the release, then blocks it, so Claude Code puts it back. The
# three files hold the same token, `<control pid> <its start time> <epoch the mark was written>`.
SMART_COMPACT_SEND_POLL_SEC="${SMART_COMPACT_SEND_POLL_SEC:-0.05}"
# How long the draft's hook still waits for its own TERM once the control process is gone (Esc ends both, the control
# first), so that TERM puts the mark back for the prompt Claude Code submits again.
SMART_COMPACT_SEND_TERM_GRACE_SEC="${SMART_COMPACT_SEND_TERM_GRACE_SEC:-1}"
# The hook's whole wait, and the age past which a mark is stale. Claude Code's own UserPromptSubmit
# timeout is far longer (691200 s as the role registers it), so this one is what ends the wait.
SMART_COMPACT_SEND_WAIT_SEC="${SMART_COMPACT_SEND_WAIT_SEC:-120}"
# While a step waits for the user to go idle in tmux's copy mode, the control side moves both ends of the wait
# on (the hook's through SEND_EXTEND), up to this long after the send started; past that it gives up with
# SEND_COPY_GAVE_UP=1, for its caller to wait for the box rather than give the compact up.
SMART_COMPACT_SEND_COPY_MODE_MAX_SEC="${SMART_COMPACT_SEND_COPY_MODE_MAX_SEC:-600}"
# A step whose box is not there yet after this long counts as unexpected: paused, looked at less often.
SMART_COMPACT_SEND_GRACE_SEC="${SMART_COMPACT_SEND_GRACE_SEC:-1}"
SMART_COMPACT_SEND_PAUSE_POLL_SEC="${SMART_COMPACT_SEND_PAUSE_POLL_SEC:-0.5}"
SMART_COMPACT_SEND_RELEASE_TTL_SEC="${SMART_COMPACT_SEND_RELEASE_TTL_SEC:-600}"

# __send_draft_files <dir>: SEND_MARK, SEND_TAKEN, SEND_RELEASE, SEND_EXTEND (`<token> <epoch>`: the hook
# waits until then instead, when later than its own end) and SEND_ENTERED (the token, written just before the
# Enter on the draft) in <dir>.
__send_draft_files() {
  SEND_MARK="$1/smart-compact-send-mark" SEND_TAKEN="$1/smart-compact-send-taken" SEND_RELEASE="$1/smart-compact-send-release"
  SEND_EXTEND="$1/smart-compact-send-extend" SEND_ENTERED="$1/smart-compact-send-entered"
}

# __send_token_live <token>: its control process still runs.
__send_token_live() {
  local pid start
  read -r pid start _ <<< "$1"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  __pid_alive "$pid" "${start:-0}"
}

# __send_busy <session dir>: 0 while a live control process holds that session's mark or its taken mark,
# that is, a send into it is under way; and while a mark no hook has taken yet has its Enter note
# (smart-compact-send-entered) younger than SMART_COMPACT_SEND_RELEASE_TTL_SEC, whose control was killed after the
# Enter: that draft's hook may still come and take a new send's mark.
__send_busy() {
  local f t e=''
  for f in "$1/smart-compact-send-mark" "$1/smart-compact-send-taken"; do
    t=''; { read -r t < "$f"; } 2>/dev/null
    [ -n "$t" ] && __send_token_live "$t" && return 0
  done
  t=''; { read -r t < "$1/smart-compact-send-mark"; } 2>/dev/null
  { read -r e < "$1/smart-compact-send-entered"; } 2>/dev/null
  [ -n "$t" ] && [ "$t" = "$e" ] \
    && [ $(( $(date +%s) - $(stat -c %Y "$1/smart-compact-send-entered" 2>/dev/null || echo 0) )) -lt "$SMART_COMPACT_SEND_RELEASE_TTL_SEC" ]
}

# __send_draft_hook <session dir>: on UserPromptSubmit (INPUT is the payload). 0 when this prompt is the
# draft (the first one after a mark that is not stale): the mark is taken, the payload kept as a 0600 backup, and the
# block printed once the release comes, the control process has been gone for SMART_COMPACT_SEND_TERM_GRACE_SEC or
# SMART_COMPACT_SEND_WAIT_SEC is over, whichever is first. A TERM or HUP the entry noted in SIG_PENDING ends it too,
# and puts the mark back. 1: not the draft, the flows go on.
__send_draft_hook() {
  local tok at end b rel ext t gone='' nap late=''
  [ -n "${1:-}" ] || return 1
  __send_draft_files "$1"
  [ -e "$SEND_MARK" ] || return 1
  ! __is_handback "$(__hook_field prompt)" || return 1
  { read -r tok < "$SEND_MARK"; } 2>/dev/null || return 1
  read -r _ _ at <<< "$tok"
  case "$at" in ''|*[!0-9]*) at=0 ;; esac
  rel=''; { read -r rel < "$SEND_RELEASE"; } 2>/dev/null
  # Released means the Enter went out: whatever comes first is blocked however late it is, up to
  # SMART_COMPACT_SEND_RELEASE_TTL_SEC after the release (a draft's hook is never that late; a mark
  # whose Enter never became a prompt must not block the user's prompt hours later). Without a release a
  # mark is stale with no control process and past the wait, unless its Enter went out (SEND_ENTERED): the control
  # was killed before its release, and this late prompt may be the draft, so it is blocked as a released one is.
  if [ "$rel" = "$tok" ]; then
    if [ $(( $(date +%s) - $(stat -c %Y "$SEND_RELEASE" 2>/dev/null || echo 0) )) -ge "$SMART_COMPACT_SEND_RELEASE_TTL_SEC" ]; then
      [ "$(cat "$SEND_MARK" 2>/dev/null)" != "$tok" ] || rm -f "$SEND_MARK"
      rm -f "$SEND_RELEASE"
      return 1
    fi
  elif [ $(( $(date +%s) - at )) -ge "$SMART_COMPACT_SEND_WAIT_SEC" ] && ! __send_token_live "$tok"; then
    if [ "$(cat "$SEND_ENTERED" 2>/dev/null)" != "$tok" ] \
      || [ $(( $(date +%s) - $(stat -c %Y "$SEND_ENTERED" 2>/dev/null || echo 0) )) -ge "$SMART_COMPACT_SEND_RELEASE_TTL_SEC" ]; then
      [ "$(cat "$SEND_MARK" 2>/dev/null)" != "$tok" ] || rm -f "$SEND_MARK"
      [ "$(cat "$SEND_ENTERED" 2>/dev/null)" != "$tok" ] || rm -f "$SEND_ENTERED"
      return 1
    fi
    late=1
  fi
  # (another hook that got here first has it)
  mv -f "$SEND_MARK" "$SEND_TAKEN" 2>/dev/null || return 1
  b="$(umask 077; mktemp --suffix=.json "$1/smart-compact-draft-sent.$(date +%Y%m%d-%H%M%S).XXXXXX" 2>/dev/null)" \
    && { printf '%s\n' "$INPUT" > "$b" || rm -f "$b"; }
  # (the control reads which backup is this send's: the token, then the path)
  if [ -s "${b:-}" ]; then
    t="$(mktemp "$1/smart-compact-send-backup.XXXXXX" 2>/dev/null)" \
      && { printf '%s\n%s\n' "$tok" "$b" > "$t" && mv -f "$t" "$1/smart-compact-send-backup" || rm -f "$t"; }
  fi
  [ -z "$late" ] || echo "smart-compact: $(date '+%F %T') a prompt came $(( $(date +%s) - at )) s after the draft's Enter with its control process gone; blocked as the draft, copy: ${b:-none}" \
    >> "$1/smart-compact-restore.log" 2>/dev/null
  end=$(( $(date +%s) + SMART_COMPACT_SEND_WAIT_SEC ))
  while :; do
    # (checked first: Esc ends the control process at the same moment. It cancels this hook, and Claude Code
    # then submits the same prompt again, so the mark goes back for it)
    if [ -n "${SIG_PENDING:-}" ]; then
      [ "$(cat "$SEND_TAKEN" 2>/dev/null)" != "$tok" ] || mv -f "$SEND_TAKEN" "$SEND_MARK" 2>/dev/null
      break
    fi
    rel=''; { read -r rel < "$SEND_RELEASE"; } 2>/dev/null
    [ "$rel" != "$tok" ] || break
    # (Esc ends the control process a moment before this hook: a TERM within SMART_COMPACT_SEND_TERM_GRACE_SEC of the
    # control going away is still the Esc, and puts the mark back above)
    if ! __send_token_live "$tok"; then
      [ -n "$gone" ] || gone=$(( ${EPOCHREALTIME/./} + $(__sec_us "$SMART_COMPACT_SEND_TERM_GRACE_SEC") ))
      [ "${EPOCHREALTIME/./}" -lt "$gone" ] || break
    fi
    if [ "$(date +%s)" -ge "$end" ]; then
      ext=''; { read -r ext < "$SEND_EXTEND"; } 2>/dev/null
      if [ "${ext% *}" = "$tok" ] && [[ "${ext##* }" =~ ^[0-9]+$ ]] && [ "${ext##* }" -gt "$end" ]; then end="${ext##* }"; continue; fi
      echo "smart-compact: the control process did not release the draft within ${SMART_COMPACT_SEND_WAIT_SEC} s; blocked" >&2
      break
    fi
    # (in the background and waited for: a TERM then runs its trap at once, not after the sleep, so the mark is back
    # before Claude Code submits the prompt again)
    sleep "$SMART_COMPACT_SEND_POLL_SEC" & nap=$!
    wait "$nap" 2>/dev/null || { kill "$nap" 2>/dev/null; wait "$nap" 2>/dev/null; }
  done
  [ "$(cat "$SEND_RELEASE" 2>/dev/null)" != "$tok" ] || rm -f "$SEND_RELEASE"
  [ "$(cat "$SEND_TAKEN" 2>/dev/null)" != "$tok" ] || rm -f "$SEND_TAKEN"
  [ -n "${SIG_PENDING:-}" ] || [ "$(cat "$SEND_ENTERED" 2>/dev/null)" != "$tok" ] || rm -f "$SEND_ENTERED"
  ext=''; { read -r ext < "$SEND_EXTEND"; } 2>/dev/null; [ "${ext% *}" != "$tok" ] || rm -f "$SEND_EXTEND"
  # (a control that never read it, e.g. one that was killed, leaves it here)
  [ "$(head -n1 "$1/smart-compact-send-backup" 2>/dev/null)" != "$tok" ] || rm -f "$1/smart-compact-send-backup"
  __emit_block "$SMART_COMPACT_DRAFT_BLOCK_REASON"
  return 0
}

# __box_look <backend words...>: one look at the box for the forced flow and __round_nudge, the decision in
# BOX_PLAN: none (empty), stash (a draft and no stash hint: Ctrl+S, the rows kept in BOX_DRAFT_ROWS, and
# BOX_DRAFT_READABLE 1 when they are the whole text) or send (a draft and the hint: __send_draft).
# 0: decided. 2: not now (a dialog). 1: no (the box cannot be read, or the draft must not be sent), why in
# BOX_LOOK_WHY: queued, slash or handback (__box_unsendable), or unsure (the box or the draft's first row
# cannot be read now).
__box_look() {
  local rows head hint more pasted again st rc
  BOX_PLAN=none BOX_DRAFT_ROWS='' BOX_DRAFT_READABLE=0 BOX_LOOK_WHY=unsure
  for ((again = 0; again < 3; again++)); do
    st="$(__mux_inputbox_state "$@")"
    case "$st" in
      empty|placeholder) return 0 ;;
      draft) ;;
      dialog) return 2 ;;
      queued) BOX_LOOK_WHY=queued; return 1 ;;
      *) return 1 ;;
    esac
    [ "$1" = tmux ] || return 1
    rows="$(__mux_box_read "$2" "$3")" || return 1
    head="${rows%%$'\n'*}"
    case "$rows" in *$'\n'*) rows="${rows#*$'\n'}" ;; *) rows='' ;; esac
    read -r hint more pasted <<< "$head"
    # The box changed between the two captures (it reads empty now): look again, a few times.
    [ -n "${rows//[$'\n ']/}" ] || continue
    if [ "$hint" != 1 ]; then
      BOX_PLAN=stash BOX_DRAFT_ROWS="$rows" BOX_DRAFT_READABLE=1
      [ "$more" = 0 ] && [ "$pasted" = 0 ] || BOX_DRAFT_READABLE=0
      return 0
    fi
    __box_unsendable "$@"; rc=$?
    [ "$rc" != 0 ] || BOX_LOOK_WHY="$BOX_UNSENDABLE"
    [ "$rc" = 1 ] || return 1
    BOX_PLAN=send
    return 0
  done
  return 1
}

# __box_unsendable <backend words...>: whether Enter must not go out on the draft. 0: it must not, why in
# BOX_UNSENDABLE: slash (its text without spaces and newlines starts with /, which Enter would run as a
# command, and a built-in one never reaches UserPromptSubmit) or handback (it starts like a prompt Claude Code
# submits itself, which the hook lets through, so the draft would reach the model). 1: it may be sent. 2: cannot
# tell. A draft taller than the box whose first row is scrolled out (`↑ N more`) is read by moving the cursor to
# its first row, exactly as many Up as the counts say (an Up more on the first row can recall the history), then
# back where it was. Only a screen that held still for 0.3 s is moved in; the move counts only when the box then
# shows no `↑` and the same total, and the draft must be as before once the cursor is back; anything else, or the
# pane's lock taken, is cannot tell. Claude Code has no key that jumps to the start
# (docs/superpowers/spikes/2026-12-20-input-jump-to-start.md).
SMART_COMPACT_SLASH_MARK_SEC="${SMART_COMPACT_SLASH_MARK_SEC:-60}"
__box_unsendable() {
  local t rc why mark
  local -a BVR
  BOX_UNSENDABLE=''
  [ "$1" = tmux ] && __box_view "$2" "$3" || return 2
  if [ "$BV_above" = 0 ]; then
    __box_view_rows; __box_rows_unsendable; return
  fi
  # (a box already read as not to be sent is not read again for SMART_COMPACT_SLASH_MARK_SEC while it looks the
  # same, so a follower that looks every few seconds does not keep moving the cursor; an edit hidden
  # above the screen is seen once that is over)
  mark="$(__box_key "$2" "$3").slash"
  t='' rc='' why=''
  { read -r t rc why < "$mark"; } 2>/dev/null
  if [ "$t" = "$(__box_unsendable_sum | cut -d' ' -f1)" ] && [ $(( $(date +%s) - ${rc:-0} )) -lt "$SMART_COMPACT_SLASH_MARK_SEC" ]; then
    BOX_UNSENDABLE="$why"; return 0
  fi
  __box_lock "$2" "$3" || return 2
  __box_unsendable_locked "$2" "$3"; rc=$?
  __box_unlock
  if [ "$rc" = 0 ]; then
    __box_view "$2" "$3" && printf '%s %s %s\n' "$(__box_unsendable_sum | cut -d' ' -f1)" "$(date +%s)" "$BOX_UNSENDABLE" > "$mark" 2>/dev/null
  else
    rm -f "$mark" 2>/dev/null
  fi
  return "$rc"
}
# __box_rows_unsendable: __box_unsendable's 0 or 1, from the draft's rows in BVR, its first row included.
__box_rows_unsendable() {
  local t IFS=' '
  BOX_UNSENDABLE=''
  t="${BVR[*]}"
  case "${t//[$' \n']/}" in /*) BOX_UNSENDABLE=slash; return 0 ;; esac
  # (an empty first row is a newline or spaces, which the hook gets before the opening: not a hand-back to it)
  [ -n "${BVR[0]}" ] || return 1
  # (a row that wrapped at a space lost it; one that wrapped inside a word longer than the box had none)
  __is_handback "$t" || { IFS=''; __is_handback "${BVR[*]}"; } || return 1
  BOX_UNSENDABLE=handback
}
# __box_unsendable_sum: what a fresh __box_view shows, but the cursor's column, which moving up and down may
# not give back.
__box_unsendable_sum() { printf '%s %s %s %s\n%s' "$BV_above" "$BV_below" "$BV_y" "$BV_n" "$BV_rows" | cksum; }
__box_unsendable_locked() {
  local c c2 t rc=2 x end=0 last fp i
  local -A was=()
  local -a BVR
  __box_view "$1" "$2" || return 2
  # (someone typing now would have keys land in another row once the cursor moves: the screen must hold
  # still for 0.3 s first, or nothing is pressed)
  fp="$(__box_view_sum)"
  sleep 0.3
  __box_view "$1" "$2" && [ "$(__box_view_sum)" = "$fp" ] || return 2
  c=$BV_at x=$BV_x t=$BV_total
  __box_view_rows
  for ((i = 0; i < BV_n; i++)); do was[$((BV_above + i))]="${BVR[i]}"; done
  last="${BVR[BV_y - BV_row]}"
  [ "$x" -lt $((2 + $(__box_cells "$last"))) ] || end=1
  if __box_goto "$1" "$2" 0 && [ "$BV_above" = 0 ]; then
    __box_view_rows; c2="$(printf '%s' "${BVR[*]}")"; c2="${c2//[$' \n']/}"
    if [ -n "$c2" ]; then __box_rows_unsendable; rc=$?; fi
  fi
  # Back to its row (Claude Code keeps the column and the scroll it had), Ctrl+E when it was at the end
  # of its row and is not. What counts is that the draft is as it was: the same total, and every row
  # both screens show the same. The cursor's column and the scroll are not compared, so a box whose
  # cursor did not land quite where it was still goes on.
  __box_view "$1" "$2" && __box_goto "$1" "$2" "$c" || return 2
  if [ "$end" = 1 ] && [ "$BV_x" != "$x" ]; then __mux_key tmux "$1" "$2" C-e; sleep 0.1; __box_view "$1" "$2" || return 2; fi
  [ "$BV_total" = "$t" ] || return 2
  __box_view_rows
  for ((i = 0; i < BV_n; i++)); do
    [ -z "${was[$((BV_above + i))]+x}" ] || [ "${was[$((BV_above + i))]}" = "${BVR[i]}" ] || return 2
  done
  return "$rc"
}

# __send_draft <text> <backend words...>: the seven steps of spec F: Enter on the draft (the hook holds
# it), the stash that came back put back with Ctrl+S, <text> typed and sent once the hook has the mark,
# Ctrl+S again for the stash that <text>'s Enter brought back, then the release: the hook blocks and
# Claude Code puts the draft back into the empty box, and <text> runs after it. A Ctrl+S goes out only
# once the stash hint is gone from a box that holds text: with the hint still there the slot is not
# empty, so the text is someone's typing and the step pauses instead. SEND_DIR is the directory of the
# session the box belongs to; SEND_ON_PAUSE, when set, is called with 1 when a step pauses and 0 when it
# goes on. SEND_TARGET, when set, is `<pid> <start time>` of that session's claude: once it is gone the send
# gives up and takes its mark, taken mark and release away (no hook will read them). SEND_ALIVE, when set,
# is checked before every key and look, and its failure gives up as the hook's end does. SEND_BEFORE_CR, when set, is
# checked once more right before <text>'s Enter; its failure clears <text> and returns 3. Not to be called
# inside a UserPromptSubmit hook of that same session: Claude Code runs the draft's hook only after it.
# SEND_STASH_SETTLED, when set, is a function that says (0) whether a plain <text>'s step 6, with an empty box or text
# still under the stash hint after <text>'s Enter (SEND_TEXT_CR_AT) and with the box as it is since SEND_SAME_SINCE, may take the stash for
# staying in its slot; without it that step waits. SEND_STASH_RESULT is then stayed (an empty box) or typed (text in
# the box, the draft comes back after it) or unknown (text with no hint after an empty box with none, not the stash read
# at step 4), with no Ctrl+S; else empty. SEND_BACKUP is the path of the hook's backup of this draft ('' when none).
#   0  <text> went in and the hook was released
#   1  nothing pressed (the box is no draft, the draft must not be sent or cannot be told to be safe
#      (__box_unsendable), another send into the session is under way, or the mark could not be written)
#   2  the draft went out, <text> did not
#   3  <text> was typed but did not go out: what of it is still in the box is cleared first when it can be
#   4  <text> went in, but the stash it brought back is still in the box (Ctrl+S did not empty it): the
#      draft comes back after it, and the stash slot is empty
# On 2 to 4 the release is written too, so the draft comes back whenever its hook runs and is never
# sent. Once the hook has the mark, this returns only after it has ended (up to 1 s), so the caller then
# sees the box as it stays; a caller looks at the box again rather than retrying. SEND_COPY_GAVE_UP=1 when it
# gave up while a step still waited for the user in copy mode (SMART_COMPACT_SEND_COPY_MODE_MAX_SEC was over).
__send_draft() {
  local text="$1" want pre tok tmp me rc f t SEND_TOK SEND_PAUSED=0 SEND_END SEND_HARD_END SEND_COPY_CAP SEND_TYPED=0 SEND_EXTEND_NOTED=0 SEND_LOOK_KEY='' SEND_SAME_SINCE=0 SEND_TEXT_CR_SENT=0 SEND_TEXT_CR_AT=0 SEND_STASH_ROWS='' SEND_SAW_HIDDEN=0
  SEND_COPY_GAVE_UP=0
  shift
  SEND_STASH_RESULT='' SEND_BACKUP=''
  [ -n "${SEND_DIR:-}" ] && [ "$1" = tmux ] || return 1
  __send_draft_files "$SEND_DIR"
  [ "$(BOX_QUEUED_OK=1 __mux_inputbox_state "$@")" = draft ] || return 1
  pre="$(__mux_box_text "$2" "$3")" || return 1
  ! __send_busy "$SEND_DIR" || return 1
  __box_unsendable "$@"; [ "$?" = 1 ] || return 1
  want="$(printf '%s' "$text" | LC_ALL=C tr -d ' \t\r\n')"
  me=$BASHPID
  tok="$me $(__proc_start "$me") $(date +%s)"
  # (again: another send can start while __box_unsendable reads a tall draft)
  ! __send_busy "$SEND_DIR" || return 1
  # (a release or taken mark of a live control is that send's, not stale)
  for f in "$SEND_RELEASE" "$SEND_TAKEN" "$SEND_ENTERED"; do
    t=''; { read -r t < "$f"; } 2>/dev/null
    [ -n "$t" ] && __send_token_live "$t" || rm -f "$f" 2>/dev/null
  done
  tmp="$(mktemp "$SEND_MARK.XXXXXX" 2>/dev/null)" && { printf '%s\n' "$tok" > "$tmp" && mv -f "$tmp" "$SEND_MARK" || { rm -f "$tmp"; false; }; } 2>/dev/null || return 1
  # (no key in the hook's last 2 s, so none lands after its block)
  SEND_TOK="$tok" SEND_HARD_END=$(( $(date +%s) + SMART_COMPACT_SEND_WAIT_SEC )) SEND_END=$(( $(date +%s) + SMART_COMPACT_SEND_WAIT_SEC - 2 ))
  SEND_COPY_CAP=$(( $(date +%s) + SMART_COMPACT_SEND_COPY_MODE_MAX_SEC ))
  # (written before the Enter: a control killed right after it leaves it for the draft's hook, however late)
  tmp="$(mktemp "$SEND_ENTERED.XXXXXX" 2>/dev/null)" && { printf '%s\n' "$tok" > "$tmp" && mv -f "$tmp" "$SEND_ENTERED" || { rm -f "$tmp"; false; }; } 2>/dev/null \
    || { rm -f "$SEND_MARK"; return 1; }
  __mux_cr "$@" || { rm -f "$SEND_MARK" "$SEND_ENTERED"; return 1; }
  SEND_PRE="$pre" SEND_WANT="$want" SEND_TEXT_RAW="$text" __send_steps "$@"; rc=$?
  __send_backup_take
  __send_release || echo "smart-compact: the release of the draft could not be written; its Enter note stays for the hook" >&2
  t=''; { read -r t < "$SEND_EXTEND"; } 2>/dev/null; [ "${t% *}" != "$SEND_TOK" ] || rm -f "$SEND_EXTEND"
  if __send_target_gone; then
    for f in "$SEND_MARK" "$SEND_TAKEN" "$SEND_RELEASE"; do
      [ "$(cat "$f" 2>/dev/null)" != "$SEND_TOK" ] || rm -f "$f"
    done
    return "$rc"
  fi
  __send_hook_end
  return "$rc"
}

# __send_abort <backend words...>: from a signal trap of the process running __send_draft, before it exits:
# once the mark is written, what of <text> is in the box is cleared and the release written, as on rc 3.
# Nothing before that.
__send_abort() {
  [ -n "${SEND_TOK:-}" ] || return 0
  __send_clear_text "$@"
  __send_backup_take
  __send_release
}

# __send_backup_take: SEND_BACKUP, the path the hook wrote this send's backup to ('' when it wrote none), and that note
# of the hook's taken away. Before the release: the hook writes it when it takes the mark.
__send_backup_take() {
  local t='' f=''
  { read -r t && read -r f; } < "$SEND_DIR/smart-compact-send-backup" 2>/dev/null
  [ "$t" = "$SEND_TOK" ] || return 0
  SEND_BACKUP="$f"
  rm -f "$SEND_DIR/smart-compact-send-backup"
}

# __send_target_gone: SEND_TARGET is set and that claude has ended.
__send_target_gone() {
  local p st
  [ -n "${SEND_TARGET:-}" ] || return 1
  read -r p st <<< "$SEND_TARGET"
  case "$p" in ''|*[!0-9]*) return 1 ;; esac
  ! __pid_alive "$p" "${st:-0}"
}

# __send_steps <backend words...>: steps 3 to 6 of __send_draft, its return code.
__send_steps() {
  # 3. the box is no longer the draft, holds still, and holds no text under the stash hint
  __send_until __send_left_draft "$@" || return 2
  # 4. the stash came back (idle): back into the slot
  if [ "$SEND_STATE" != empty ]; then
    __send_stash_read "$2" "$3"
    __send_key "$@" C-s && __send_until __send_empty "$@" || return 2
  fi
  # 5. the hook has the mark and the box is empty: <text>, exactly, then Enter
  __send_until __send_taken_empty "$@" || return 2
  SEND_TYPED=1
  __send_live && __mux_type "$@" "$SEND_TEXT_RAW" || { __send_clear_text "$@"; return 2; }
  # (SEND_TEXT_CR_SENT when the Enter goes out, SEND_TEXT_CR_AT once the tmux call is back: Claude Code can start the
  # prompt's hooks in between)
  __send_until __send_is_text "$@" && __send_live && { [ -z "${SEND_BEFORE_CR:-}" ] || "$SEND_BEFORE_CR"; } \
    && SEND_TEXT_CR_SENT="${EPOCHREALTIME/./}" && __mux_cr "$@" || { __send_clear_text "$@"; return 3; }
  SEND_TEXT_CR_AT="${EPOCHREALTIME/./}"
  # 6. the box left <text> (a blocked 繼續 never does), holds still, no text under the hint; the stash
  # came back: Ctrl+S. A plain text always brings the stash back once accepted, while a turn runs only once
  # its own hook let it through, so for it an empty box still under the hint is not there yet; a /compact
  # queued behind the draft's hook with no turn running brings nothing back
  if [ "${SEND_TEXT_RAW:0:1}" = / ]; then
    __send_until __send_left_text "$@" || { __send_clear_text "$@"; return 3; }
  else
    # (text with no hint after an empty box with none, or after text under the hint: the hint may be hidden over someone's
    # typing; an empty box or the hint seen while looked at again waits for the settle once more)
    while :; do
      SEND_SETTLING=1 __send_until __send_left_text_back "$@" || { __send_clear_text "$@"; return 3; }
      __send_pending_or_hidden "$@" || continue
      break
    done
    # (empty or still under the hint once SEND_STASH_SETTLED let it end: the stash stayed in its slot, no Ctrl+S)
    if __send_stash_pending; then
      if [ "$SEND_STATE" = empty ]; then SEND_STASH_RESULT=stayed; else SEND_STASH_RESULT=typed; fi
      return 0
    fi
    [ -z "$SEND_STASH_RESULT" ] || return 0
  fi
  # (<text> is out of the box: the copy mode limit holds again, __send_until)
  SEND_TYPED=2
  if [ "$SEND_STATE" != empty ]; then
    __send_key "$@" C-s && __send_until __send_empty "$@" || return 4
  fi
  return 0
}

# The look of a step: SEND_STATE (empty, draft, dialog or unsure; the queued box counts as empty),
# SEND_TEXT (the box's text without spaces, '' when empty), SEND_HINT (1 with the stash hint) and SEND_SAME_SINCE
# (EPOCHREALTIME without the dot when the box first looked like this).
__send_look() {
  local r i raw
  for ((i = 0; i < 3; i++)); do
    raw="$(BOX_QUEUED_OK=1 __mux_inputbox_state "$@")" SEND_STATE='' SEND_TEXT='' SEND_HINT=0 r=''
    case "$raw" in
      empty|placeholder)
        SEND_STATE=empty
        r="$(__mux_box_read "$2" "$3")" && read -r SEND_HINT _ <<< "${r%%$'\n'*}"
        # (the state and the rows are two captures: text in the rows of a box the state saw empty, other than the
        # line an empty box shows while prompts are queued, may have come in between, such as the stash coming back
        # with its hint already gone, and so may the text in the rows of a box that showed a placeholder; a box that
        # no longer looks the same at a third capture is looked at again, not taken as empty with no hint; unsure if
        # it keeps changing)
        case "$r" in *$'\n'*) r="${r#*$'\n'}" ;; *) r='' ;; esac
        if { [ "$raw" = placeholder ] || { [ -n "${r//[$' \n']/}" ] && ! [[ "$r" =~ $SMART_COMPACT_QUEUED_BOX_RE ]]; }; } \
          && [ "$(BOX_QUEUED_OK=1 __mux_inputbox_state "$@")" != "$raw" ]; then
          [ "$i" -lt 2 ] && continue; SEND_STATE=unsure
        fi ;;
      draft)
        if r="$(__mux_box_read "$2" "$3")"; then
          read -r SEND_HINT _ <<< "${r%%$'\n'*}"
          case "$r" in *$'\n'*) r="${r#*$'\n'}" ;; *) r='' ;; esac
          SEND_TEXT="${r//[$' \n']/}"
        else
          SEND_STATE=unsure
        fi ;;
    esac
    break
  done
  [ -n "$SEND_STATE" ] || SEND_STATE="$raw"
  case "$SEND_STATE" in placeholder) SEND_STATE=empty ;; esac
  r="$SEND_STATE|$SEND_TEXT|$SEND_HINT"
  [ "$r" = "${SEND_LOOK_KEY:-}" ] || { SEND_LOOK_KEY="$r"; SEND_SAME_SINCE="${EPOCHREALTIME/./}"; }
}
# (a box holding text under the stash hint is not the stash coming back: Ctrl+S would overwrite it)
__send_no_typed() { [ "$SEND_STATE" = empty ] || [ "$SEND_HINT" != 1 ]; }
__send_left_draft() { [ "$SEND_TEXT" != "$SEND_PRE" ] && __send_no_typed; }
__send_empty() { [ "$SEND_STATE" = empty ]; }
__send_taken_empty() { [ "$SEND_STATE" = empty ] && [ "$(cat "$SEND_TAKEN" 2>/dev/null)" = "$SEND_TOK" ]; }
__send_is_text() { [ "$SEND_TEXT" = "$SEND_WANT" ]; }
__send_left_text() { [ "$SEND_TEXT" != "$SEND_WANT" ] && __send_no_typed; }
# (a plain text: an empty box, or text under the hint (someone's typing), while the stash may still come back; it counts
# only once the caller's SEND_STASH_SETTLED says the stash will not. An empty box with no hint is asked too: the hint
# can be hidden for a moment)
__send_left_text_back() {
  [ "$SEND_TEXT" != "$SEND_WANT" ] || return 1
  { [ "$SEND_STATE" = empty ] && [ "$SEND_HINT" != 1 ]; } || { [ "$SEND_STATE" = draft ] && [ "$SEND_HINT" = 1 ]; } && SEND_SAW_HIDDEN=1
  __send_stash_pending || return 0
  [ -n "${SEND_STASH_SETTLED:-}" ] && "$SEND_STASH_SETTLED"
}
__send_stash_pending() { [ "$SEND_STATE" = empty ] || [ "$SEND_HINT" = 1 ]; }

# __send_stash_read <socket> <pane>: SEND_STASH_ROWS, the stash as step 4 sees it back in the box, only when the box
# shows it whole (no `↑`/`↓ N more`, no placeholder); else ''.
__send_stash_read() {
  local r more rows=''
  SEND_STASH_ROWS=''
  r="$(__mux_box_read "$1" "$2")" || return 0
  read -r _ more _ <<< "${r%%$'\n'*}"
  case "$r" in *$'\n'*) rows="${r#*$'\n'}" ;; esac
  [ "$more" = 0 ] && ! __rows_have_placeholder "$rows" || return 0
  SEND_STASH_ROWS="$rows"
}

# __send_pending_or_hidden <backend words...>: after step 6 for a plain text ended on text with no hint. Once an empty box
# with no hint, text under the hint, a dialog or a box that could not be read was seen (SEND_SAW_HIDDEN), the box is
# looked at again every SMART_COMPACT_RESTORE_POLL_SEC, up to SMART_COMPACT_RESTORE_HINT_SEC, for the hint. 1 when it
# is empty or under the hint again (the caller waits for the settle once more). Then, whenever the stash was read whole
# at step 4 (SEND_STASH_ROWS), the text counts as the stash back (Ctrl+S) only when its rows are exactly those, with no
# hint; else SEND_STASH_RESULT=unknown (no Ctrl+S: it could put someone's typing over the stash). When step 4 did not
# read the stash whole (busy, or it was taller than the box, held a placeholder or could not be read) and nothing unsure
# was seen, the text is the stash back unchecked, as an empty box under the hint that turns into text with no hint at
# one look is the stash coming back; after an unsure look, with nothing whole to compare with, it is unknown.
__send_pending_or_hidden() {
  local end r more hint
  ! __send_stash_pending || return 0
  if [ "${SEND_SAW_HIDDEN:-0}" = 1 ]; then
    end=$(( ${EPOCHREALTIME/./} + $(__sec_us "${SMART_COMPACT_RESTORE_HINT_SEC:-2}") ))
    while [ "${EPOCHREALTIME/./}" -lt "$end" ] && __send_live; do
      sleep "${SMART_COMPACT_RESTORE_POLL_SEC:-0.5}"
      __send_look "$@"
      { [ "$SEND_STATE" = draft ] || [ "$SEND_STATE" = empty ]; } && __send_stash_pending && return 1
    done
  elif [ -z "$SEND_STASH_ROWS" ]; then
    return 0
  fi
  if [ -n "$SEND_STASH_ROWS" ] && r="$(__mux_box_read "$2" "$3")"; then
    read -r hint more _ <<< "${r%%$'\n'*}"
    [ "$hint" != 1 ] || return 1
    case "$r" in *$'\n'*) r="${r#*$'\n'}" ;; *) r='' ;; esac
    [ "$more" = 0 ] && [ "$r" = "$SEND_STASH_ROWS" ] && return 0
  fi
  SEND_STASH_RESULT=unknown
}

# __send_live [<end>]: the hook still waits for this run (the mark is not taken yet, or taken and not
# given up), <end> (SEND_END) is not reached and the target claude (SEND_TARGET) still runs.
__send_live() {
  [ "$(date +%s)" -lt "${1:-$SEND_END}" ] || return 1
  ! __send_target_gone || return 1
  [ -z "${SEND_ALIVE:-}" ] || "$SEND_ALIVE" || return 1
  [ "$(cat "$SEND_MARK" 2>/dev/null)" = "$SEND_TOK" ] || [ "$(cat "$SEND_TAKEN" 2>/dev/null)" = "$SEND_TOK" ]
}

# __send_key <backend words...> <key>: one key, only while the hook still waits.
__send_key() { __send_live && __mux_key "$@"; }

# __send_clear_text <backend words...>: before giving up with <text> (or the start of it) in the box,
# while the hook still waits: Ctrl+E and Ctrl+U until the box is empty, each only while what is left is
# the start of <text>, so nothing else is cleared. A draft put back after <text> would otherwise make
# Enter send it as <text>'s instructions.
__send_clear_text() {
  local i
  for ((i = 0; i < 20; i++)); do
    __send_look "$@"
    [ "$SEND_STATE" = draft ] || return 0
    [ "${SEND_WANT#"$SEND_TEXT"}" != "$SEND_WANT" ] || return 0
    __send_live "$SEND_HARD_END" && __mux_key "$@" C-e C-u || return 0
    sleep "$SMART_COMPACT_SEND_POLL_SEC"
  done
}

# __send_hook_end: once the hook has the mark, waits up to 1 s for it to end.
__send_hook_end() {
  local i
  for ((i = 0; i < 20; i++)); do
    [ "$(cat "$SEND_MARK" 2>/dev/null)" != "$SEND_TOK" ] || return 0
    [ "$(cat "$SEND_TAKEN" 2>/dev/null)" = "$SEND_TOK" ] || return 0
    sleep "$SMART_COMPACT_SEND_POLL_SEC"
  done
}

# __send_until <predicate> <backend words...>: looks every SMART_COMPACT_SEND_POLL_SEC until the predicate
# holds on two looks in a row that read the same. A dialog, a box that cannot be read, or a step not done
# within SMART_COMPACT_SEND_GRACE_SEC pauses it (SEND_ON_PAUSE 1, a look every
# SMART_COMPACT_SEND_PAUSE_POLL_SEC) until it holds. 1 once the hook no longer waits.
__send_until() {
  local pred="$1" prev='' cur t0 grace g="$SMART_COMPACT_SEND_GRACE_SEC" f='' copyw=0 cw=1
  shift
  # (the grace in microseconds, from a number such as 1 or 0.5)
  [[ "$g" != *.* ]] || f="${g#*.}"
  f="${f}000000"
  t0="${EPOCHREALTIME/./}" grace=$(( 10#${g%%.*}0 / 10 * 1000000 + 10#${f:0:6} ))
  while __send_live; do
    # (still in copy mode since the last look: only its values are asked for, and the box is looked at once it is left)
    if [ "$cw" = 0 ]; then __box_copy_waiting "$@"; cw=$?; else cw=1; fi
    if [ "$cw" != 0 ]; then
      __send_look "$@"
      # (the step after copy mode was left gets a whole wait too. An unreadable look is asked about copy mode again:
      # one left before this look's capture is no copy mode for it (1), only one left after it is (2))
      if [ "$SEND_STATE" != unsure ]; then cw=1
      else __box_copy_waiting "$@"; cw=$?
      fi
    fi
    # (a step that would wait in copy mode past the copy mode limit, outside the typed stretch, ends here: also over
    # ends moved past the limit while <text> was typed; a step that needs no waiting goes on as always)
    if [ "$cw" = 0 ] && [ "${SEND_TYPED:-0}" != 1 ] && [ "$(date +%s)" -ge "${SEND_COPY_CAP:-0}" ]; then copyw=1; break; fi
    if [ "$cw" = 0 ]; then copyw=1; __send_extend
    elif [ "$copyw" = 1 ]; then copyw=0; __send_extend
    fi
    if [ "$SEND_STATE" != dialog ] && [ "$SEND_STATE" != unsure ] && "$pred"; then
      cur="$SEND_STATE|$SEND_TEXT|$SEND_HINT"
      if [ "$cur" = "$prev" ]; then __send_pause 0; return 0; fi
      prev="$cur"
    else
      prev=''
      # (a dialog or a box that cannot be read while step 6 waits: the hint may be hidden by the time it reads again. Not
      # tmux's copy mode: the keyboard goes to tmux there, not into the box; a tmux paste can still reach the box, the same
      # rare case as typing between two looks)
      if [ "${SEND_SETTLING:-0}" = 1 ] && { [ "$SEND_STATE" = dialog ] || { [ "$SEND_STATE" = unsure ] && [ "$cw" = 1 ]; }; }; then
        SEND_SAW_HIDDEN=1
      fi
      # (with SEND_SETTLING, <text> gone from a box that waits for SEND_STASH_SETTLED is no step running late, and
      # lifts a pause from before)
      if [ "$SEND_STATE" != dialog ] && [ "$SEND_STATE" != unsure ] && __send_settling; then __send_pause 0
      elif [ "$SEND_STATE" = dialog ] || [ "$SEND_STATE" = unsure ] || [ $(( ${EPOCHREALTIME/./} - t0 )) -ge "$grace" ]; then __send_pause 1
      fi
    fi
    # (in copy mode, or just out of it, at the usual pace, not the paused one: the look after the user leaves it comes at
    # once)
    if [ "$SEND_PAUSED" = 1 ] && [ "$cw" = 1 ]; then sleep "$SMART_COMPACT_SEND_PAUSE_POLL_SEC"; else sleep "$SMART_COMPACT_SEND_POLL_SEC"; fi
  done
  [ "$copyw" = 0 ] || SEND_COPY_GAVE_UP=1
  __send_pause 0
  return 1
}

# __send_extend: a step waits for the user in copy mode: the hook's end (SEND_EXTEND) moves to a full
# SMART_COMPACT_SEND_WAIT_SEC from now, no later than SEND_COPY_CAP except while <text> is typed and not yet seen
# gone from the box (SEND_TYPED=1: stopping then would leave <text> in front of the draft that comes back; once idle,
# copy mode is left by itself), and SEND_END and SEND_HARD_END with it, only once the hook can read it: else both
# ends stay the same (one note per send).
__send_extend() {
  local want tmp
  want=$(( $(date +%s) + SMART_COMPACT_SEND_WAIT_SEC ))
  [ "${SEND_TYPED:-0}" = 1 ] || [ "$want" -le "${SEND_COPY_CAP:-0}" ] || want="${SEND_COPY_CAP:-0}"
  [ "$want" -gt "$SEND_HARD_END" ] || return 0
  if tmp="$(mktemp "$SEND_EXTEND.XXXXXX" 2>/dev/null)" \
      && { printf '%s %s\n' "$SEND_TOK" "$want" > "$tmp" && mv -f "$tmp" "$SEND_EXTEND" || { rm -f "$tmp"; false; }; } 2>/dev/null; then
    SEND_HARD_END="$want" SEND_END=$(( want - 2 ))
  else
    [ "${SEND_EXTEND_NOTED:-0}" = 1 ] || echo "smart-compact: $SEND_EXTEND cannot be written; the send's wait is not moved on for copy mode" >&2
    SEND_EXTEND_NOTED=1
  fi
}

# __send_settling: SEND_SETTLING is set, the box left <text> and the stash may still come back (__send_stash_pending).
__send_settling() { [ "${SEND_SETTLING:-0}" = 1 ] && [ "$SEND_TEXT" != "$SEND_WANT" ] && __send_stash_pending; }

# __send_pause <1|0>: SEND_ON_PAUSE once per change.
__send_pause() {
  [ "$SEND_PAUSED" != "$1" ] || return 0
  SEND_PAUSED="$1"
  [ -z "${SEND_ON_PAUSE:-}" ] || "$SEND_ON_PAUSE" "$1" || true
}

# __send_release: the hook may block now (given up, it blocks whenever it runs). Once the release is written, this
# send's Enter note goes: the release covers a late hook from then on. 1 when it could not be written (the note stays).
__send_release() {
  local tmp
  tmp="$(mktemp "$SEND_RELEASE.XXXXXX" 2>/dev/null)" \
    && { printf '%s\n' "$SEND_TOK" > "$tmp" && mv -f "$tmp" "$SEND_RELEASE" || { rm -f "$tmp"; false; }; } 2>/dev/null || return 1
  [ "$(cat "$SEND_ENTERED" 2>/dev/null)" != "$SEND_TOK" ] || rm -f "$SEND_ENTERED"
  return 0
}
