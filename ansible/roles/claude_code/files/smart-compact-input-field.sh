# Part of the smart compact library, sourced by smart-compact-common.sh: the input box (reading it,
# sending keys, clearing and typing back a draft, pasting, laying out its text).

# ---- reading the box and sending keys ----
# __mux_box_scan <prompt prefix> <rule char> < capture: the last line starting with the prefix whose
# line above is a rule and that is followed, after continuation lines, by another rule. A rule starts
# at column 0 and is at least 8 rule chars, because a short or indented run of them is draft text.
# Prints "<box lines> <0-based line of the first one> <1 if text> <dialog> <queued> <queued box>", or
# nothing with no box. With `text`, the box's text with every space removed instead. With `rows`,
# "<hint> <more> <pasted>" and then the rows (prompt prefix or 2-space indent and trailing spaces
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

__mux_pane_width() {
  local __w
  __w="$(tmux -S "$1" display-message -p -t "$2" '#{pane_width}' 2>/dev/null)" || return 1
  case "$__w" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' "$__w"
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
  local __scr __cur __box __n __row __has __x __y='' __mode='' __at_prompt=0 __dlg=0 __que=0 __qbox=0
  case "${1:-}" in
    tmux)
      [ -n "${2:-}" ] && [ -n "${3:-}" ] || { printf unsure; return 0; }
      __scr="$(tmux -S "$2" capture-pane -p -t "$3" 2>/dev/null)" || { printf unsure; return 0; }
      __cur="$(tmux -S "$2" display-message -p -t "$3" '#{cursor_x} #{cursor_y} #{pane_in_mode}' 2>/dev/null)" || { printf unsure; return 0; }
      read -r __x __y __mode _ <<< "$__cur"
      # In copy mode the pane eats typed keys. With BOX_LEAVE_COPY_MODE=1 copy mode's cancel goes out once:
      # in no mode it fails and no key reaches Claude Code; a mode it cannot leave (clock-mode), or another
      # one under it, stays unsure.
      case "$__mode" in ''|0|*[!0-9]*) ;; *)
        if [ "${BOX_LEAVE_COPY_MODE:-0}" = 1 ] && tmux -S "$2" send-keys -t "$3" -X cancel >/dev/null 2>&1; then
          __scr="$(tmux -S "$2" capture-pane -p -t "$3" 2>/dev/null)" || { printf unsure; return 0; }
          __cur="$(tmux -S "$2" display-message -p -t "$3" '#{cursor_x} #{cursor_y} #{pane_in_mode}' 2>/dev/null)" || { printf unsure; return 0; }
          read -r __x __y __mode _ <<< "$__cur"
        fi ;;
      esac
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

# __mux_send <backend words...> <text>: types <text> and then CR as two calls (one tmux call turned the
# CR into a newline). The backend's rc.
__mux_send() {
  case "${1:-}" in
    tmux)
      tmux -S "$2" send-keys -l -t "$3" "$4" >/dev/null 2>&1 || return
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

# __mux_put <backend words...> <text>: puts <text> back into the box without a CR: typed when one line,
# else pasted. A paste that shows as a placeholder is pasted once more when the placeholder is
# there (up to 1 s), which expands it in place. 1 on an empty text or a failed send.
__mux_put() {
  local __m __c0 __c __i
  [ "${1:-}" = tmux ] || return 1
  case "$4" in '') return 1 ;; *$'\n'*) ;; *) __mux_type "$@"; return ;; esac
  if ! __m="$(__pasted_expect "$4")"; then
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

# ---- clearing a draft out of the box before /compact ----
# Shared by the forced flow (its own box) and __round_nudge (another session's). Ctrl+S is a one-slot
# stash and pressed on an empty box pops it, so a caller sends it at most once per compact, after it
# has won its lock. These work on the caller's BOX_PLAN and BOX_DRAFT_* (a caller other than the forced
# flow makes them local).

# __box_plan <backend words...>: one look at the box, the decision in BOX_PLAN: none, stash (a draft and
# no stash hint) or retype (with the hint, Ctrl+S would overwrite the user's own stash). The rows go in
# BOX_DRAFT_ROWS (BOX_DRAFT_N), BOX_DRAFT_READABLE says whether they can be compared with the screen later,
# BOX_DRAFT_TEXT is the text to type back. A hinted draft taller than the box is read whole by
# __box_tall_scan, which moves the cursor, and BOX_DRAFT_TALL=1 then. 0: decided. 2: not now (a
# dialog, or a hinted draft that cannot be read whole). 1: no.
__box_plan() {
  local head rows hint more pasted w again
  BOX_PLAN=none BOX_DRAFT_ROWS='' BOX_DRAFT_READABLE=0 BOX_DRAFT_TEXT='' BOX_DRAFT_N=0 BOX_DRAFT_TALL=0 BOX_TALL_BACK=0
  for ((again = 0; again < 3; again++)); do
    case "$(__mux_inputbox_state "$@")" in
      empty|placeholder) BOX_PLAN=none; return 0 ;;
      draft) ;;
      dialog) return 2 ;;
      *) return 1 ;;
    esac
    [ "$1" = tmux ] || return 1
    rows="$(__mux_box_read "$2" "$3")" || return 1
    head="${rows%%$'\n'*}"
    case "$rows" in *$'\n'*) rows="${rows#*$'\n'}" ;; *) rows='' ;; esac
    read -r hint more pasted <<< "$head"
    # The box changed between the two captures (it reads empty now): look again, a few times.
    [ -n "${rows//[$'\n ']/}" ] || continue
    BOX_DRAFT_ROWS="$rows" BOX_DRAFT_N="$(printf '%s\n' "$rows" | wc -l)"
    if [ "$hint" != 1 ]; then
      BOX_PLAN=stash BOX_DRAFT_READABLE=1
      [ "$more" = 0 ] && [ "$pasted" = 0 ] || BOX_DRAFT_READABLE=0
      return 0
    fi
    if [ "$more" = 0 ] && [ "$pasted" = 0 ] && w="$(__mux_pane_width "$2" "$3")" \
      && BOX_DRAFT_TEXT="$(printf '%s' "$rows" | __box_unwrap $((w - 4)))"; then
      BOX_PLAN=retype BOX_DRAFT_READABLE=1
      return 0
    fi
    # (the screen shows only part of it, so after the type-back it cannot be compared: readable=0)
    # (an x after the text keeps the newlines a draft ends with, which a command substitution drops)
    if [ "$more" = 1 ] && [ "$pasted" = 0 ] && __box_tall_scan "$2" "$3" && w="$(__mux_pane_width "$2" "$3")" \
      && BOX_DRAFT_TEXT="$(printf '%s' "$TS_ROWS" | __box_unwrap $((w - 4)) && printf x)" && [ -n "$BOX_DRAFT_TEXT" ]; then
      BOX_PLAN=retype BOX_DRAFT_TALL=1 BOX_DRAFT_ROWS="$TS_ROWS" BOX_DRAFT_N="$TS_N" BOX_DRAFT_TEXT="${BOX_DRAFT_TEXT%x}"
      return 0
    fi
    return 2
  done
  return 1
}

# __box_draft_write <file> [<round id> <epoch>]: the draft file (format in docs/smart-compact.md), whole
# or not at all, 0600. The round stamp lets the other session's PostCompact tell this round's draft
# from a stale one.
__box_draft_write() {
  local tmp stamp='' textl='' savedl=''
  rm -f "$1" 2>/dev/null
  [ "$BOX_PLAN" != none ] || return 0
  [ -z "${2:-}" ] || stamp="round=$2 at=${3:-0}"$'\n'
  if [ "$BOX_PLAN" = retype-pending ]; then
    textl="${BOX_DRAFT_TEXT//\\/\\\\}"; textl="text=${textl//$'\n'/\\n}"$'\n'
  fi
  [ -z "${2:-}" ] || [ -z "${BOX_SAVED_PATH:-}" ] || savedl="saved=$BOX_SAVED_PATH"$'\n'
  tmp="$(mktemp "$1.XXXXXX" 2>/dev/null)" \
    && { printf 'mode=%s\nreadable=%s\n%s%s%s%s\n' "$BOX_PLAN" "$BOX_DRAFT_READABLE" "$stamp" "$textl" "$savedl" "$BOX_DRAFT_ROWS" > "$tmp" \
      && mv -f "$tmp" "$1" || rm -f "$tmp"; } 2>/dev/null
}

# __box_draft_read <file>: into DF_mode, DF_readable, DF_rid, DF_at, DF_text, DF_saved and DF_rows.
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

# __box_cleared <backend words...>: waits up to 1 s for the box to read
# empty (or a placeholder: nothing typed).
__box_cleared() {
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    case "$(__mux_inputbox_state "$@")" in empty|placeholder) return 0 ;; esac
    sleep 0.1
  done
  return 1
}

# __box_rows <backend words...>: the box's rows now (no header), or fails.
__box_rows() {
  local r
  r="$(__mux_box_read "$2" "$3")" || return 1
  case "$r" in *$'\n'*) printf '%s' "${r#*$'\n'}" ;; esac
}

# __box_send_keys <backend words...> <key...>: at most 40 keys per send-keys call, because Claude Code
# ignores a whole send-keys of 64 keys or more.
__box_send_keys() {
  local -a bw=("$1" "$2" "$3") k
  shift 3
  while [ "$#" -gt 0 ]; do
    k=("${@:1:40}")
    __mux_key "${bw[@]}" "${k[@]}" || return 1
    shift "${#k[@]}"
  done
}

# __box_rows_below <backend words...>: how many box rows are below the cursor's
# row (0 when it cannot be told).
__box_rows_below() {
  local scr cur y n row
  scr="$(tmux -S "$2" capture-pane -p -t "$3" 2>/dev/null)" || { echo 0; return; }
  read -r _ cur _ <<< "$(tmux -S "$2" display-message -p -t "$3" '#{cursor_x} #{cursor_y} #{pane_in_mode}' 2>/dev/null)"
  read -r n row _ <<< "$(printf '%s\n' "$scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80')"
  case "$cur$n$row" in ''|*[!0-9]*) echo 0; return ;; esac
  y=$((row + n - 1 - cur))
  [ "$y" -ge 0 ] && [ "$y" -lt "$n" ] || y=0
  echo "$y"
}

# __box_clear <backend words...>: empties a box holding BOX_DRAFT_ROWS. Ctrl+U deletes only what is
# before the cursor in its screen row, so the cursor goes to the last row first (one Down per row below
# it, never more: Down on the last row recalls history) and to its end, then 2N-1 Ctrl+U. After each
# round another goes out only when what is left is exactly the first rows of the draft: nothing the
# draft did not have is ever cleared. 1 when it does not get empty. A draft taller than the box goes to
# __box_clear_tall.
__box_clear() {
  local i k n below now left prevlen=-1 draft
  local -a keys
  [ "${BOX_DRAFT_TALL:-0}" != 1 ] || { __box_clear_tall "$@"; return; }
  draft=$'\n'"$BOX_DRAFT_ROWS"$'\n'
  for ((i = 0; i < 4; i++)); do
    now="$(__box_rows "$@")" || return 1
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
    below="$(__box_rows_below "$@")"
    keys=()
    for ((k = 0; k < below; k++)); do keys+=(Down); done
    keys+=(C-e)
    for ((k = 1; k < 2 * n; k++)); do keys+=(C-u); done
    __box_send_keys "$@" "${keys[@]}" || return 1
    __box_cleared "$@" && return 0
  done
  return 1
}

# ---- a draft taller than the box (`↑ N more` / `↓ M more` on its borders), tmux only ----
# Moving the cursor scrolls hidden rows into the box and the counts follow; a cleared last row lets the
# row above it scroll down (measured in docs/smart-compact.md). Every Up or Down count comes from the
# counts, the box's rows and the cursor's row, and each move is checked on the screen before the next,
# so the cursor never leaves the box: Up on the first row or Down on the last one does not do anything
# fixed. A move that does not land as counted stops all moving. Two processes moving the same cursor
# would break each other's counts, hence a lock per pane: a scan never waits for it, a clearing waits
# up to 10 seconds.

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

# __box_tall_scan <socket> <pane>: every row of a box taller than the screen, in TS_ROWS (TS_N rows),
# read by moving the cursor to the first row and down again, n-1 rows a step, then back where it was.
# 2: not now (the lock is taken, the box changed within 0.3 s, a move did not land, or the rows hold a
# `[Pasted text …]`, whose text never was on the screen). A box found with one is marked by what the
# screen shows then, and not read again while it shows the same.
__box_tall_scan() {
  local rc mark
  TS_ROWS='' TS_N=0
  __box_lock "$1" "$2" || return 2
  mark="$(__box_key "$1" "$2").pasted"
  __box_tall_scan_locked "$1" "$2"; rc=$?
  __box_unlock
  return "$rc"
}
__box_view_sum() { printf '%s %s %s %s %s\n%s' "$BV_above" "$BV_below" "$BV_x" "$BV_y" "$BV_n" "$BV_rows" | cksum; }
__box_tall_scan_locked() {
  local fp c t step i
  local -A got=()
  local -a BVR
  __box_view "$1" "$2" || return 2
  fp="$(__box_view_sum)"
  [ "$fp" != "$(cat "$mark" 2>/dev/null)" ] || return 2
  # (someone typing now would have keys land in another row once the cursor moves)
  sleep 0.3
  __box_view "$1" "$2" && [ "$(__box_view_sum)" = "$fp" ] || return 2
  c=$BV_at t=$BV_total
  [ "$t" -gt "$BV_n" ] || return 2
  __box_tall_take || return 2
  __box_goto "$1" "$2" 0 && __box_tall_take || return 2
  step=$((BV_n - 1)); [ "$step" -ge 1 ] || step=1
  while [ "$BV_at" -lt $((t - 1)) ]; do
    i=$((BV_at + step)); [ "$i" -le $((t - 1)) ] || i=$((t - 1))
    __box_goto "$1" "$2" "$i" && __box_tall_take || return 2
  done
  __box_goto "$1" "$2" "$c" || return 2
  for ((i = 0; i < t; i++)); do
    [ -n "${got[$i]+x}" ] || return 2
    if [ "$i" = 0 ]; then TS_ROWS="${got[0]}"; else TS_ROWS+=$'\n'"${got[$i]}"; fi
  done
  TS_N=$t
  if [[ "${TS_ROWS//$'\n'/ }" =~ $SMART_COMPACT_PASTED_RE ]]; then
    __box_view_sum > "$mark" 2>/dev/null
    TS_ROWS='' TS_N=0
    return 2
  fi
  rm -f "$mark" 2>/dev/null
  return 0
}
# __box_tall_take: the rows on screen into got[] by their row in the draft; 1 when one differs from
# what an earlier screen showed there.
__box_tall_take() {
  local i
  __box_view_rows
  for ((i = 0; i < BV_n; i++)); do
    if [ -n "${got[$((BV_above + i))]+x}" ]; then [ "${got[$((BV_above + i))]}" = "${BVR[i]}" ] || return 1; fi
    got[$((BV_above + i))]="${BVR[i]}"
  done
}

# __box_unchanged <backend words...>: true while the box still shows BOX_DRAFT_ROWS: all of them, or for
# a tall draft the ones the counts say are on screen, with the same total.
__box_unchanged() {
  local now i
  local -a d BVR
  if [ "${BOX_DRAFT_TALL:-0}" != 1 ]; then
    now="$(__box_rows "$@")" && [ "$now" = "$BOX_DRAFT_ROWS" ]
    return
  fi
  [ "$1" = tmux ] && __box_view "$2" "$3" || return 1
  mapfile -t d <<< "$BOX_DRAFT_ROWS"
  [ "$BV_total" = "${#d[@]}" ] || return 1
  __box_view_rows
  for ((i = 0; i < BV_n; i++)); do [ "${BVR[i]}" = "${d[BV_above + i]}" ] || return 1; done
}

# __box_cells <text>: how many cells it takes (wide characters 2).
__box_cells() {
  SC_TXT="$1" LC_ALL=C awk "$__BOX_AWK_U8"'BEGIN { u8init(); n = u8split(ENVIRON["SC_TXT"]); c = 0
    for (i = 1; i <= n; i++) c += WD[i]; print c }'
}

# __box_clear_tall <backend words...>: empties a box holding the tall draft BOX_DRAFT_ROWS from its last
# row, one Ctrl+U at a time (the rule of __box_clear), as the rows above scroll down. A row that starts a
# line takes two (its text, then the newline before it), a wrapped one goes with one: the breaks are
# __box_unwrap's. After each key the box must show the draft's first rows, the last one perhaps just
# emptied, every row the box shows as expected, the cursor at the end of the last one, within
# SMART_COMPACT_BOX_REDRAW_SEC. Anything else (the user typing or editing a row) stops it
# (__box_tall_stop). A key the user types between that look and the next Ctrl+U lands in the row the
# Ctrl+U clears and is not seen (docs/smart-compact.md). The lock is waited for: whoever has it is
# reading the box and lets go within seconds. 1 when it does not get empty.
SMART_COMPACT_BOX_REDRAW_SEC="${SMART_COMPACT_BOX_REDRAW_SEC:-3}"
__box_clear_tall() {
  local rc w seps
  local -a d
  [ "$1" = tmux ] || return 1
  mapfile -t d <<< "$BOX_DRAFT_ROWS"
  w="$(__mux_pane_width "$2" "$3")" || return 1
  seps="$(printf '%s' "$BOX_DRAFT_ROWS" | __box_unwrap $((w - 4)) seps)" || return 1
  __box_lock "$2" "$3" 10 || return 1
  __box_clear_tall_locked "$@"; rc=$?
  __box_unlock
  return "$rc"
}
__box_clear_tall_locked() {
  local T=${#d[@]} R e R2 e2 i ok cells tries
  local -a BVR
  __box_unchanged "$@" || return 1
  __box_goto "$2" "$3" $((T - 1)) || return 1
  __mux_key "$@" C-e || return 1
  cells="$(__box_cells "${d[T - 1]}")"
  for ((i = 0, ok = 0; i < 10; i++)); do
    __box_view "$2" "$3" && __box_tall_is "$T" 0 && [ "$BV_x" -ge $((2 + cells)) ] && { ok=1; break; }
    sleep 0.1
  done
  [ "$ok" = 1 ] || return 1
  tries=${SMART_COMPACT_BOX_REDRAW_SEC%%[!0-9]*}; tries=$(( 10#${tries:-0} * 10 )); [ "$tries" -ge 10 ] || tries=10
  R=$T e=0
  [ -n "${d[R - 1]}" ] || e=1
  while [ "$R" -gt 1 ] || [ "$e" = 0 ]; do
    if [ "$e" = 1 ]; then R2=$((R - 1)) e2=0
    elif [ "$R" = 1 ] || [ "${seps:R-2:1}" = n ]; then R2=$R e2=1
    else R2=$((R - 1)) e2=0
    fi
    # (an empty row of the draft is one that has just been emptied)
    [ "$e2" = 1 ] || [ -n "${d[R2 - 1]}" ] || e2=1
    if [ "$e2" = 1 ]; then cells=0; else cells="$(__box_cells "${d[R2 - 1]}")"; fi
    __mux_key "$@" C-u || { __box_tall_stop "$@" "$R" "$e" "$R2" "$e2"; return 1; }
    for ((i = 0, ok = 0; i < tries; i++)); do
      if [ "$R2" = 1 ] && [ "$e2" = 1 ]; then
        case "$(__mux_inputbox_state "$@")" in empty|placeholder) ok=1; break ;; esac
      elif __box_view "$2" "$3" && __box_tall_is "$R2" "$e2" && [ $((BV_y - BV_row)) = $((BV_n - 1)) ] \
          && [ "$BV_x" -ge $((2 + cells)) ]; then
        ok=1; break
      fi
      sleep 0.1
    done
    [ "$ok" = 1 ] || { __box_tall_stop "$@" "$R" "$e" "$R2" "$e2"; return 1; }
    R=$R2 e=$e2
  done
  return 0
}
# __box_tall_is <R> <e>: the screen (a fresh __box_view) shows the draft's first <R> rows, the last
# one emptied when <e> is 1, and nothing below them.
__box_tall_is() {
  local i r
  [ "$BV_total" = "$1" ] && [ "$BV_below" = 0 ] || return 1
  __box_view_rows
  for ((i = 0; i < BV_n; i++)); do
    r="${d[BV_above + i]}"
    [ "$2" = 0 ] || [ $((BV_above + i)) != $(($1 - 1)) ] || r=''
    [ "${BVR[i]}" = "$r" ] || return 1
  done
}
# __box_tall_stop <backend words...> <R> <e> [<R2> <e2>]: the clearing stopped in state <R> <e>, or, with
# <R2> <e2>, while a key that leads there was on its way. The whole draft is kept first (__box_save,
# BOX_SAVED_PATH). Copy mode is left (keys typed in it go to copy mode), and only a box that takes text
# (draft, empty or placeholder) with the cursor on its last row gets back, after a Ctrl+E, what was
# cleared: from <R> <e> when the screen still shows it (the key never reached Claude Code), else from
# <R2> <e2> (a row twice rather than one lost).
# BOX_TALL_BACK is 1 when that went back and the box then reads as a draft.
__box_tall_stop() {
  local R="$4" e="$5" st
  BOX_TALL_BACK=0
  __box_save
  case "$(BOX_LEAVE_COPY_MODE=1 __mux_inputbox_state "$1" "$2" "$3")" in draft|empty|placeholder) ;; *) return 0 ;; esac
  if [ -n "${6:-}" ] && ! { __box_view "$2" "$3" && __box_tall_is "$R" "$e"; }; then R="$6" e="$7"; fi
  # (typed at the end of the box only: the cursor on its last row, so Ctrl+E moves no row)
  __box_view "$2" "$3" && [ "$BV_below" = 0 ] && [ $((BV_y - BV_row)) = $((BV_n - 1)) ] || return 0
  __mux_key "$1" "$2" "$3" C-e || return 0
  __box_tall_back "$1" "$2" "$3" "$R" "$e" || return 0
  st="$(__mux_inputbox_state "$1" "$2" "$3")"
  [ "$st" != draft ] || BOX_TALL_BACK=1
}
# __box_tall_back <backend words...> <R> <e>: types back what clearing down to that state took out.
# A wrapped row's space stays with the row above it, a newline goes with the row after it.
__box_tall_back() {
  local from k t=''
  if [ "$5" = 1 ]; then from=$(($4 - 1)); else from=$4; fi
  [ "$from" -lt "${#d[@]}" ] || return 0
  [ "$5" = 1 ] || [ "$from" = 0 ] || [ "${seps:from-1:1}" != n ] || t=$'\n'
  t+="${d[from]}"
  for ((k = from + 1; k < ${#d[@]}; k++)); do
    case "${seps:k-1:1}" in n) t+=$'\n' ;; s) t+=' ' ;; esac
    t+="${d[k]}"
  done
  __mux_put "$1" "$2" "$3" "$t"
}

# __box_submit <text> <backend words...>: types <text> into a box the caller has just emptied, then a
# CR, as two calls. 0: both went through. 2: <text> did not go in. 3: <text> may be in the box but the
# CR did not go through even after one retry: the caller must not press Ctrl+S (it would stash <text>
# over the draft) or type anything after it.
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

# __box_retype_send <text> <backend words...>: clears a box read as BOX_DRAFT_ROWS, types <text> and a CR,
# and types the draft back at once. 1: it did not get empty (what was cleared is typed back). 2: <text>
# did not go in (the draft is typed back). 3: the CR failed and nothing is typed after it. A draft that
# is not typed back is kept in a copy (__box_save), so it is never lost.
__box_retype_send() {
  local t="$1" now rc
  shift
  if ! __box_clear "$@"; then
    # (a tall draft's clearing typed back what it took out, or kept it)
    [ "${BOX_DRAFT_TALL:-0}" != 1 ] || return 1
    now="$(__box_rows "$@")" && [ "$now" = "$BOX_DRAFT_ROWS" ] && return 1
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

# __box_settle_stash <backend words...>: right after the CR of a /compact that a running turn queues,
# Claude Code puts the user's own stash back into the empty box, and a draft typed back would join it.
# For up to 0.5 s: text with the hint gone counts as the stash coming back only when nothing can hide
# the hint (the notification row is blank or right-aligned); then one Ctrl+S puts it back. 0 when the
# box can take the draft, 1 when it cannot.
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

# __box_stash_look <socket> <pane>: BOX_HINT, BOX_EMPTY and BOX_NOTE_CLEAR from one capture; 1 with no box.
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

# __box_type_back <backend words...>: puts BOX_DRAFT_TEXT back into the box
# (__mux_put: pasted when it has more than one line), or keeps it (__box_save)
# when that fails.
__box_type_back() {
  __mux_put "$@" "$BOX_DRAFT_TEXT" && return 0
  __box_save
  return 1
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

# __draft_saved_ok <path> <dir>: true when <path> is one of __draft_save's copies in <dir>. A `saved=`
# line read from a file is only used (deleted, named) then.
__draft_saved_ok() {
  local b="${1##*/}"
  [ -n "$1" ] && [ -n "$2" ] && [ "${1%/*}" = "$2" ] || return 1
  [[ "$b" == smart-compact-draft-saved.?* ]] && [[ "$b" != *..* ]] && [[ "${1#"$2"/}" != */* ]]
}

# __box_save: BOX_DRAFT_TEXT kept with __draft_save in BOX_SAVE_DIR, the copy's
# path in BOX_SAVED_PATH (the caller resets it and names it in its note).
__box_save() {
  BOX_SAVED_PATH="$(__draft_save "$BOX_DRAFT_TEXT" "${BOX_SAVE_DIR:-}")"
}

# __box_pending_type_back <dir> <round id> <backend words...>: when <dir>'s draft is a retype-pending
# of that round, the /compact it waited for was just submitted: the text is typed back and the file
# becomes a plain retype. A failed type-back leaves it pending. 1 when there was nothing to do.
__box_pending_type_back() {
  local d="$1" rid="$2" f
  shift 2
  f="$d/smart-compact-draft"
  __box_draft_read "$f" && [ "$DF_mode" = retype-pending ] && [ "$DF_rid" = "$rid" ] && [ -n "$DF_text" ] || return 1
  __draft_saved_ok "$DF_saved" "$d" || DF_saved=''
  __mux_put "$@" "$DF_text" || return 0
  BOX_PLAN=retype BOX_DRAFT_READABLE="$DF_readable" BOX_DRAFT_ROWS="$DF_rows" BOX_DRAFT_TEXT="$DF_text" BOX_SAVED_PATH="$DF_saved"
  __box_draft_write "$f" "$DF_rid" "$DF_at"
  return 0
}

# ---- the box's text, laid out the way Claude Code wraps it ----
# capture-pane drops trailing spaces, so the screen cannot tell a typed newline from a wrap: the
# original is laid out and compared row by row instead of rebuilt from the screen. The wrap rules are
# in docs/smart-compact.md. Byte-based awk (LC_ALL=C) with its own UTF-8 decoding, so no UTF-8 locale
# is needed.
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
# layout <text> <width>: ROWS[1..m] the rows of the text, trailing spaces trimmed; returns m.
# RN, RC and PUSHED are the row being filled, its cells and whether this line has wrapped yet.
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

# __box_unwrap <width> [seps] < rows: the text the rows show, or rc 1. With `seps`, one letter per break
# instead: n (a typed newline), s (a wrap at a dropped space) or c (a hard cut). A break is a hard cut
# when the row has no space and is full, else a wrap at a dropped space, else a typed newline. Rows laid out at another
# width read their wraps as newlines, which is taken rather than waiting. The answer laid out again
# must give the same rows. A full row with a space that could also be a cut is read as a cut when
# both sides of the break are wide characters, else as a space. Three cases read wrong and lay out
# the same: a space typed at a full row's edge, extra spaces at a break, a newline where a wrap
# could be.
__box_unwrap() {
  SC_TXT="$(cat; printf x)" SC_W="$1" SC_SEPS="${2:-}" SC_PASTED="$SMART_COMPACT_PASTED_RE" LC_ALL=C awk "$__BOX_AWK_U8"'
    function cells(s,   n, i, c) { n = u8split(s); c = 0; for (i = 1; i <= n; i++) c += WD[i]; return c }
    function firstwide(s) { return u8split(s) > 0 && WD[1] == 2 }
    function lastwide(s,   n) { n = u8split(s); return n > 0 && WD[n] == 2 }
    function firstword(s) { sub(/ .*/, "", s); return s }
    # joined(<k>): the rows joined by S[], with break <k> (0: none) joined with no space
    function joined(cut,   i, o) { o = R[1]; for (i = 1; i < n; i++) o = o (i == cut ? "" : S[i]) R[i + 1]; return o }
    function same(o,   i) { if (layout(o, w) != n) return 0; for (i = 1; i <= n; i++) if (ROWS[i] != R[i]) return 0; return 1 }
    BEGIN { u8init(); t = ENVIRON["SC_TXT"]; t = substr(t, 1, length(t) - 1)
      w = ENVIRON["SC_W"] + 0; if (w < 2) w = 2
      n = split(t, R, "\n")
      if (n == 0) exit 1
      pj = R[1]; for (k = 2; k <= n; k++) pj = pj " " R[k]
      if (pj ~ ENVIRON["SC_PASTED"]) exit 1
      for (k = 1; k < n; k++) {
        c = cells(R[k]); full = c == w || (c == w - 1 && firstwide(R[k + 1]))
        if (index(R[k], " ") == 0 && full) S[k] = ""
        else if (c + 1 + cells(firstword(R[k + 1])) > w) { S[k] = " "; if (full) FW[k] = 1 }
        else S[k] = "\n"
      }
      # a full row with a space that could also be a cut: a wide character on both sides makes it a cut
      for (k = 1; k < n; k++) if (FW[k] && lastwide(R[k]) && firstwide(R[k + 1])) {
        S[k] = ""; if (!same(joined(0))) S[k] = " "
      }
      out = joined(0)
      if (!same(out)) exit 1
      if (ENVIRON["SC_SEPS"] == "seps") {
        for (k = 1; k < n; k++) printf "%s", (S[k] == "\n" ? "n" : (S[k] == " " ? "s" : "c"))
        exit 0
      }
      printf "%s", out
    }'
}

# ---- `[Pasted text …]` placeholders ----
# A blocked prompt that held a big paste comes back to the box as its placeholder, while the hook got
# the text inside `<pasted_content id="…">` wrappers.

# __pasted_find < rows: one line "N M" per placeholder in the box's rows, in
# order (M is - for `[Pasted text #N]`). The rows are joined by a space, so a
# placeholder wrapped at one of its spaces is found too.
__pasted_find() {
  SC_PASTED="$SMART_COMPACT_PASTED_RE" LC_ALL=C awk '{ t = (NR == 1 ? $0 : t " " $0) }
    END { while (match(t, ENVIRON["SC_PASTED"])) {
        s = substr(t, RSTART + 14, RLENGTH - 15); t = substr(t, RSTART + RLENGTH)
        n = s; sub(/ .*/, "", n); m = "-"
        if (index(s, "+")) { m = s; sub(/^[0-9]+ \+/, "", m); sub(/ lines$/, "", m) }
        print n, m } }'
}

# __pasted_expect <text>: prints the M a bracketed paste of <text> shows as
# (__pasted_find's second field: its newlines, or - for one long line); rc 1
# when it goes in as text. Characters, not bytes, are counted.
__pasted_expect() {
  SC_TXT="$1" LC_ALL=C awk "$__BOX_AWK_U8"'
    BEGIN { u8init(); t = ENVIRON["SC_TXT"]; nl = gsub(/\n/, "&", t)
      if (nl >= 3) { print nl; exit 0 }
      if (nl == 0 && u8split(t) > 800) { print "-"; exit 0 }
      exit 1 }'
}


# ---- the blocked prompt (compared with the box after the compact, put back when Claude Code did not) ----
# The rules are in docs/smart-compact.md (story 2, a prompt that starts the flow).

# What goes into the box for an image whose file is gone (N is its number): it must not read as a placeholder.
SMART_COMPACT_IMAGE_MISSING='[圖片遺失 #N]'

# __prompt_box_read <socket> <pane>: one capture: "<N of ↑ N more> <M of ↓ M more>", then the box's rows
# (as __mux_box_read gives them). Fails with no box.
__prompt_box_read() {
  local __scr __t __up __down
  __scr="$(tmux -S "$1" capture-pane -p -t "$2" 2>/dev/null)" || return 1
  __t="$(printf '%s\n' "$__scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80' view)"
  [ -n "$__t" ] || return 1
  read -r _ _ __up __down _ <<< "${__t%%$'\n'*}"
  printf '%s %s\n' "$__up" "$__down"
  case "$__t" in *$'\n'*) printf '%s\n' "${__t#*$'\n'}" ;; esac
}

# __prompt_same <prompt> <up> <down> < rows: rc 0 when the box's rows show the prompt the hook got, else 1.
# <up>/<down> are the rows hidden above/below (↑/↓ N more): the rows shown have to be found in the prompt in
# order, from its start when none is hidden above and up to its end when none is hidden below.
# Byte-based (LC_ALL=C).
__prompt_same() {
  SC_PROMPT="$1" SC_UP="$2" SC_DOWN="$3" SC_TXT="$(cat; printf x)" LC_ALL=C awk '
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
      re = "\\[(Pastedtext#[0-9]+(\\+[0-9]+lines)?|Image#[0-9]+|\\.\\.\\.Truncatedtext#[0-9]+\\+[0-9]+lines\\.\\.\\.|\342\234\246Teamsetupguide#[0-9]+)\\]"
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
      p = ENVIRON["SC_PROMPT"]; O = ""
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
}

# __prompt_plan <prompt>: the keys that put the prompt back, as records ending in \036: first
# C<the N of every [Image #N], space-separated>, then T<text to type> (at most 200 characters, see __prompt_put), N (a newline),
# P<text to paste> or I<N of [Image #N]>. Each <pasted_content> is one paste, with a newline added when
# its text has one (Claude Code dropped a final newline of the paste and adds it back to the count).
__prompt_plan() {
  SC_PROMPT="$1" LC_ALL=C awk "$__BOX_AWK_U8"'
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
    BEGIN { u8init(); p = ENVIRON["SC_PROMPT"]; OUT = ""; NI = ""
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
# that pieces are not read together. A paste and an image show up a moment later, so the next key waits for them (up to 2 s). rc 0, 1 when a key or a paste failed,
# 2 when an image file is missing (SMART_COMPACT_IMAGE_MISSING typed in its place).
__prompt_put() {
  local rec kind nums='' f before want now i rc=0
  [ "${1:-}" = tmux ] || return 1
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
  done < <(__prompt_plan "$4")
  return "$rc"
}

# ---- sending the draft: the stash is taken (spec F, docs/smart-compact.md) ----
# The control side (__send_draft) writes a mark and presses Enter on the draft; the entry hook takes the
# mark on the first UserPromptSubmit after it that is not a hand-back (__send_draft_hook), and holds that
# prompt until the control side writes the release, then blocks it, so Claude Code puts it back. The
# three files hold the same token, `<control pid> <its start time> <epoch the mark was written>`.
SMART_COMPACT_SEND_POLL_SEC="${SMART_COMPACT_SEND_POLL_SEC:-0.05}"
# The hook's whole wait, and the age past which a mark is stale. Claude Code's own UserPromptSubmit
# timeout is far longer, so this one is what ends the wait.
SMART_COMPACT_SEND_WAIT_SEC="${SMART_COMPACT_SEND_WAIT_SEC:-120}"
# A step whose box is not there yet after this long counts as unexpected: paused, looked at less often.
SMART_COMPACT_SEND_GRACE_SEC="${SMART_COMPACT_SEND_GRACE_SEC:-1}"
SMART_COMPACT_SEND_PAUSE_POLL_SEC="${SMART_COMPACT_SEND_PAUSE_POLL_SEC:-0.5}"
SMART_COMPACT_SEND_RELEASE_TTL_SEC="${SMART_COMPACT_SEND_RELEASE_TTL_SEC:-600}"

# __send_draft_files <dir>: SEND_MARK, SEND_TAKEN and SEND_RELEASE in <dir>.
__send_draft_files() {
  SEND_MARK="$1/smart-compact-send-mark" SEND_TAKEN="$1/smart-compact-send-taken" SEND_RELEASE="$1/smart-compact-send-release"
}

# __send_token_live <token>: its control process still runs.
__send_token_live() {
  local pid start
  read -r pid start _ <<< "$1"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  __pid_alive "$pid" "${start:-0}"
}

# __send_draft_hook <session dir>: on UserPromptSubmit (INPUT is the payload). 0 when this prompt is the
# draft (the first one after a mark that is not stale): the mark is taken, the payload kept as a 0600 backup, and the block printed once the release
# comes, the control process is gone or SMART_COMPACT_SEND_WAIT_SEC is over, whichever is first. A TERM or
# HUP the entry noted in SIG_PENDING ends it too, and puts the mark back. 1: not the draft, the flows go on.
__send_draft_hook() {
  local tok at end b rel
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
  # mark is stale with no control process and past the wait.
  if [ "$rel" = "$tok" ]; then
    if [ $(( $(date +%s) - $(stat -c %Y "$SEND_RELEASE" 2>/dev/null || echo 0) )) -ge "$SMART_COMPACT_SEND_RELEASE_TTL_SEC" ]; then
      [ "$(cat "$SEND_MARK" 2>/dev/null)" != "$tok" ] || rm -f "$SEND_MARK"
      rm -f "$SEND_RELEASE"
      return 1
    fi
  elif [ $(( $(date +%s) - at )) -ge "$SMART_COMPACT_SEND_WAIT_SEC" ] && ! __send_token_live "$tok"; then
    [ "$(cat "$SEND_MARK" 2>/dev/null)" != "$tok" ] || rm -f "$SEND_MARK"
    return 1
  fi
  # (another hook that got here first has it)
  mv -f "$SEND_MARK" "$SEND_TAKEN" 2>/dev/null || return 1
  b="$(umask 077; mktemp --suffix=.json "$1/smart-compact-draft-sent.$(date +%Y%m%d-%H%M%S).XXXXXX" 2>/dev/null)" \
    && { printf '%s\n' "$INPUT" > "$b" || rm -f "$b"; }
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
    __send_token_live "$tok" || break
    if [ "$(date +%s)" -ge "$end" ]; then
      echo "smart-compact: the control process did not release the draft within ${SMART_COMPACT_SEND_WAIT_SEC} s; blocked" >&2
      break
    fi
    sleep "$SMART_COMPACT_SEND_POLL_SEC"
  done
  [ "$(cat "$SEND_RELEASE" 2>/dev/null)" != "$tok" ] || rm -f "$SEND_RELEASE"
  [ "$(cat "$SEND_TAKEN" 2>/dev/null)" != "$tok" ] || rm -f "$SEND_TAKEN"
  __emit_block "$SMART_COMPACT_DRAFT_BLOCK_REASON"
  return 0
}

# __box_look <backend words...>: one look at the box for the forced flow, the decision in BOX_PLAN: none
# (empty), stash (a draft and no stash hint: Ctrl+S, the rows kept in BOX_DRAFT_ROWS as __box_plan
# does) or send (a draft and the hint: __send_draft). 0: decided. 2: not now (a dialog). 1: no (the box
# cannot be read, or the draft starts with / and Enter would run it as a command), why in BOX_LOOK_WHY: queued,
# slash, or unsure (the box or the draft's first row cannot be read now).
__box_look() {
  local rows head hint more pasted again st rc
  BOX_PLAN=none BOX_DRAFT_ROWS='' BOX_DRAFT_READABLE=0 BOX_DRAFT_TEXT='' BOX_DRAFT_N=0 BOX_DRAFT_TALL=0 BOX_LOOK_WHY=unsure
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
      BOX_PLAN=stash BOX_DRAFT_ROWS="$rows" BOX_DRAFT_N="$(printf '%s\n' "$rows" | wc -l)" BOX_DRAFT_READABLE=1
      [ "$more" = 0 ] && [ "$pasted" = 0 ] || BOX_DRAFT_READABLE=0
      return 0
    fi
    __box_slash_first "$@"; rc=$?
    [ "$rc" != 0 ] || BOX_LOOK_WHY=slash
    [ "$rc" = 1 ] || return 1
    BOX_PLAN=send
    return 0
  done
  return 1
}

# __box_slash_first <backend words...>: whether the draft starts with / (its text without spaces and
# newlines), which Enter would run as a command (a built-in one never reaches UserPromptSubmit). 0: it
# does. 1: it does not. 2: cannot tell. A draft taller than the box whose first row is scrolled out
# (`↑ N more`) is read by moving the cursor to its first row, exactly as many Up as the counts say (an Up
# more on the first row can recall the history), then back where it was. Only a screen that held still
# for 0.3 s is moved in; the move counts only when the box then shows no `↑` and the same total, and
# the draft must be as before once the cursor is back; anything else, or the pane's lock taken, is
# cannot tell. Claude Code has no key that jumps to the
# start (docs/superpowers/spikes/2026-12-20-input-jump-to-start.md).
SMART_COMPACT_SLASH_MARK_SEC="${SMART_COMPACT_SLASH_MARK_SEC:-60}"
__box_slash_first() {
  local t rc mark
  local -a BVR
  [ "$1" = tmux ] && __box_view "$2" "$3" || return 2
  if [ "$BV_above" = 0 ]; then
    __box_view_rows; t="$(printf '%s' "${BVR[*]}")"; t="${t//[$' \n']/}"
    [ "${t:0:1}" = / ] && return 0
    return 1
  fi
  # (a box already read as a command is not read again for SMART_COMPACT_SLASH_MARK_SEC while it looks the
  # same, so a follower that looks every few seconds does not keep moving the cursor; an edit hidden
  # above the screen is seen once that is over)
  mark="$(__box_key "$2" "$3").slash"
  t='' rc=''
  { read -r t rc < "$mark"; } 2>/dev/null
  [ "$t" != "$(__box_slash_sum | cut -d' ' -f1)" ] || [ $(( $(date +%s) - ${rc:-0} )) -ge "$SMART_COMPACT_SLASH_MARK_SEC" ] || return 0
  __box_lock "$2" "$3" || return 2
  __box_slash_first_locked "$2" "$3"; rc=$?
  __box_unlock
  if [ "$rc" = 0 ]; then
    __box_view "$2" "$3" && printf '%s %s\n' "$(__box_slash_sum | cut -d' ' -f1)" "$(date +%s)" > "$mark" 2>/dev/null
  else
    rm -f "$mark" 2>/dev/null
  fi
  return "$rc"
}
# __box_slash_sum: what a fresh __box_view shows, but the cursor's column, which moving up and down may
# not give back.
__box_slash_sum() { printf '%s %s %s %s\n%s' "$BV_above" "$BV_below" "$BV_y" "$BV_n" "$BV_rows" | cksum; }
__box_slash_first_locked() {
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
    if [ -n "$c2" ]; then
      if [ "${c2:0:1}" = / ]; then rc=0; else rc=1; fi
    fi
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
# goes on; SEND_ALIVE, when set, is checked before every key and look, and its failure gives up as the
# hook's end does. Not to be called inside a UserPromptSubmit hook of that same session: Claude Code runs the
# draft's hook only after it.
#   0  <text> went in and the hook was released
#   1  nothing pressed (the box is no draft, the draft starts with / or cannot be told not to, or the
#      mark could not be written)
#   2  the draft went out, <text> did not
#   3  <text> was typed but did not go out: what of it is still in the box is cleared first when it can be
#   4  <text> went in, but the stash it brought back is still in the box (Ctrl+S did not empty it): the
#      draft comes back after it, and the stash slot is empty
# On 2 to 4 the release is written too, so the draft comes back whenever its hook runs and is never
# sent. Once the hook has the mark, this returns only after it has ended (up to 1 s), so the caller then
# sees the box as it stays; a caller looks at the box again rather than retrying.
__send_draft() {
  local text="$1" want pre tok tmp me rc SEND_TOK SEND_PAUSED=0 SEND_END SEND_HARD_END
  shift
  [ -n "${SEND_DIR:-}" ] && [ "$1" = tmux ] || return 1
  __send_draft_files "$SEND_DIR"
  [ "$(BOX_QUEUED_OK=1 __mux_inputbox_state "$@")" = draft ] || return 1
  pre="$(__mux_box_text "$2" "$3")" || return 1
  __box_slash_first "$@"; [ "$?" = 1 ] || return 1
  want="$(printf '%s' "$text" | LC_ALL=C tr -d ' \t\r\n')"
  me=$BASHPID
  tok="$me $(__proc_start "$me") $(date +%s)"
  rm -f "$SEND_RELEASE" "$SEND_TAKEN" 2>/dev/null
  tmp="$(mktemp "$SEND_MARK.XXXXXX" 2>/dev/null)" && { printf '%s\n' "$tok" > "$tmp" && mv -f "$tmp" "$SEND_MARK" || { rm -f "$tmp"; false; }; } 2>/dev/null || return 1
  # (no key in the hook's last 2 s, so none lands after its block)
  SEND_TOK="$tok" SEND_HARD_END=$(( $(date +%s) + SMART_COMPACT_SEND_WAIT_SEC )) SEND_END=$(( $(date +%s) + SMART_COMPACT_SEND_WAIT_SEC - 2 ))
  __mux_cr "$@" || { rm -f "$SEND_MARK"; return 1; }
  SEND_PRE="$pre" SEND_WANT="$want" SEND_TEXT_RAW="$text" __send_steps "$@"; rc=$?
  __send_release
  __send_hook_end
  return "$rc"
}

# __send_steps <backend words...>: steps 3 to 6 of __send_draft, its return code.
__send_steps() {
  # 3. the box is no longer the draft, holds still, and holds no text under the stash hint
  __send_until __send_left_draft "$@" || return 2
  # 4. the stash came back (idle): back into the slot
  if [ "$SEND_STATE" != empty ]; then
    __send_key "$@" C-s && __send_until __send_empty "$@" || return 2
  fi
  # 5. the hook has the mark and the box is empty: <text>, exactly, then Enter
  __send_until __send_taken_empty "$@" || return 2
  __send_live && __mux_type "$@" "$SEND_TEXT_RAW" || { __send_clear_text "$@"; return 2; }
  __send_until __send_is_text "$@" && __send_live && __mux_cr "$@" || { __send_clear_text "$@"; return 3; }
  # 6. the box left <text> (a blocked 繼續 never does), holds still, no text under the hint; the stash
  # came back: Ctrl+S. A plain text always brings the stash back once accepted, while a turn runs only once
  # its own hook let it through, so for it an empty box still under the hint is not there yet; a /compact
  # queued behind the draft's hook with no turn running brings nothing back
  if [ "${SEND_TEXT_RAW:0:1}" = / ]; then
    __send_until __send_left_text "$@" || { __send_clear_text "$@"; return 3; }
  else
    __send_until __send_left_text_back "$@" || { __send_clear_text "$@"; return 3; }
  fi
  if [ "$SEND_STATE" != empty ]; then
    __send_key "$@" C-s && __send_until __send_empty "$@" || return 4
  fi
  return 0
}

# The look of a step: SEND_STATE (empty, draft, dialog or unsure; the queued box counts as empty),
# SEND_TEXT (the box's text without spaces, '' when empty) and SEND_HINT (1 with the stash hint).
__send_look() {
  local r
  SEND_STATE="$(BOX_QUEUED_OK=1 __mux_inputbox_state "$@")" SEND_TEXT='' SEND_HINT=0
  case "$SEND_STATE" in
    empty|placeholder)
      SEND_STATE=empty
      r="$(__mux_box_read "$2" "$3")" && read -r SEND_HINT _ <<< "${r%%$'\n'*}" ;;
    draft)
      if r="$(__mux_box_read "$2" "$3")"; then
        read -r SEND_HINT _ <<< "${r%%$'\n'*}"
        case "$r" in *$'\n'*) r="${r#*$'\n'}" ;; *) r='' ;; esac
        SEND_TEXT="${r//[$' \n']/}"
      else
        SEND_STATE=unsure
      fi ;;
  esac
}
# (a box holding text under the stash hint is not the stash coming back: Ctrl+S would overwrite it)
__send_no_typed() { [ "$SEND_STATE" = empty ] || [ "$SEND_HINT" != 1 ]; }
__send_left_draft() { [ "$SEND_TEXT" != "$SEND_PRE" ] && __send_no_typed; }
__send_empty() { [ "$SEND_STATE" = empty ]; }
__send_taken_empty() { [ "$SEND_STATE" = empty ] && [ "$(cat "$SEND_TAKEN" 2>/dev/null)" = "$SEND_TOK" ]; }
__send_is_text() { [ "$SEND_TEXT" = "$SEND_WANT" ]; }
__send_left_text() { [ "$SEND_TEXT" != "$SEND_WANT" ] && __send_no_typed; }
__send_left_text_back() { [ "$SEND_TEXT" != "$SEND_WANT" ] && __send_no_typed && { [ "$SEND_STATE" != empty ] || [ "$SEND_HINT" != 1 ]; }; }

# __send_live [<end>]: the hook still waits for this run (the mark is not taken yet, or taken and not
# given up) and <end> (SEND_END) is not reached.
__send_live() {
  [ "$(date +%s)" -lt "${1:-$SEND_END}" ] || return 1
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
  local pred="$1" prev='' cur t0 grace g="$SMART_COMPACT_SEND_GRACE_SEC" f=''
  shift
  # (the grace in microseconds, from a number such as 1 or 0.5)
  [[ "$g" != *.* ]] || f="${g#*.}"
  f="${f}000000"
  t0="${EPOCHREALTIME/./}" grace=$(( 10#${g%%.*}0 / 10 * 1000000 + 10#${f:0:6} ))
  while __send_live; do
    __send_look "$@"
    if [ "$SEND_STATE" != dialog ] && [ "$SEND_STATE" != unsure ] && "$pred"; then
      cur="$SEND_STATE|$SEND_TEXT|$SEND_HINT"
      if [ "$cur" = "$prev" ]; then __send_pause 0; return 0; fi
      prev="$cur"
    else
      prev=''
      { [ "$SEND_STATE" = dialog ] || [ "$SEND_STATE" = unsure ] || [ $(( ${EPOCHREALTIME/./} - t0 )) -ge "$grace" ]; } && __send_pause 1
    fi
    if [ "$SEND_PAUSED" = 1 ]; then sleep "$SMART_COMPACT_SEND_PAUSE_POLL_SEC"; else sleep "$SMART_COMPACT_SEND_POLL_SEC"; fi
  done
  __send_pause 0
  return 1
}

# __send_pause <1|0>: SEND_ON_PAUSE once per change.
__send_pause() {
  [ "$SEND_PAUSED" != "$1" ] || return 0
  SEND_PAUSED="$1"
  [ -z "${SEND_ON_PAUSE:-}" ] || "$SEND_ON_PAUSE" "$1" || true
}

# __send_release: the hook may block now (given up, it blocks whenever it runs).
__send_release() {
  local tmp
  tmp="$(mktemp "$SEND_RELEASE.XXXXXX" 2>/dev/null)" && { printf '%s\n' "$SEND_TOK" > "$tmp" && mv -f "$tmp" "$SEND_RELEASE" || rm -f "$tmp"; } 2>/dev/null
}
