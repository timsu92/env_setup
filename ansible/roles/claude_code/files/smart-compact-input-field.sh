# Part of the smart compact library, sourced by smart-compact-common.sh: the input box (reading it,
# sending keys, clearing and typing back a draft, pasting, laying out its text).

# ---- reading the box and sending keys ----
# __mux_box_scan <prompt prefix> <rule char> < screen: the last line starting with the prefix whose
# line above is a rule and that is followed, after continuation lines, by another rule. A rule starts
# at column 0 and is at least 8 rule chars, because under screen's lossy hardcopy a CJK character
# such as 一/丁 has the same low byte as ─, and a short or indented run of them is draft text.
# Prints "<box lines> <0-based line of the first one> <1 if text> <dialog> <queued> <queued box>", or
# nothing with no box. With `text`, the box's text with every space removed instead. With `rows`,
# "<hint> <more> <pasted>" and then the rows (prompt prefix or 2-space indent and trailing spaces
# dropped). With `view`, "<box lines> <first line> <N of ↑ N more> <M of ↓ M more> <hint> <pasted>" and
# then the rows. Byte-based (LC_ALL=C).
__mux_box_scan() {
  SC_P="$1" SC_R="$2" SC_M="${3:-}" SC_HINT="$SMART_COMPACT_STASH_HINT_RE" SC_MORE="$SMART_COMPACT_BOX_MORE_RE" \
    SC_PASTED="$SMART_COMPACT_PASTED_RE" SC_SEND="$SMART_COMPACT_DIALOG_SEND_RE" \
    SC_QUE="$SMART_COMPACT_QUEUED_RE" SC_QH="$SMART_COMPACT_QUEUED_HINT" SC_QH2="${SMART_COMPACT_QUEUED_HINT/·/$'\xb7'}" \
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
      return t == "" || index(ENVIRON["SC_QH"], t) == 1 || index(ENVIRON["SC_QH2"], t) == 1 }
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
# continuation indent only add spaces), for comparing with a known text. tmux only: screen's hardcopy
# keeps one byte per character. Fails with no box.
__mux_box_text() {
  local __scr __t
  __scr="$(tmux -S "$1" capture-pane -p -t "$2" 2>/dev/null)" || return 1
  __t="$(printf '%s\n' "$__scr" | __mux_box_scan $'\xe2\x9d\xaf\xc2\xa0' $'\xe2\x94\x80' text)"
  [ -n "$__t" ] || return 1
  printf '%s' "$__t"
}

# __mux_box_read <tmux socket> <pane>: one capture through __mux_box_scan's `rows`. tmux only.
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

# __mux_dialog_scan < screen: 1 when the dialog footer holds SMART_COMPACT_DIALOG_HINT_RE (a dialog
# that took the whole input area; only asked when no box was found), else 0.
__mux_dialog_scan() {
  SC_HINT="$SMART_COMPACT_DIALOG_HINT_RE" SC_N="$SMART_COMPACT_DIALOG_FOOTER_LINES" LC_ALL=C awk '
    /[^ ]/ { L[++n] = $0 }
    END { d = 0
      for (i = n; i >= 1 && i > n - ENVIRON["SC_N"]; i--) if (tolower(L[i]) ~ ENVIRON["SC_HINT"]) d = 1
      print d }'
}

# __mux_inputbox_state <backend words...>: empty, placeholder, draft, dialog, queued or unsure. One box
# line with the cursor right after the prompt (tmux: col 2, 0-based; screen: col 3, 1-based) is empty
# or a suggested placeholder; anything else in a box is a draft. screen's hardcopy keeps only the low
# byte of each character and a CJK character can split a row, so screen never compares rows. Every
# caller treats dialog like unsure. With BOX_QUEUED_OK=1 (only the forced flow's start, whose
# /compact is meant to queue behind the message) a queued message does not count.
__mux_inputbox_state() {
  local __scr __cur __box __n __row __has __x __y='' __mode='' __f __i __at_prompt=0 __dlg=0 __que=0 __qbox=0 __rc=0
  case "${1:-}" in
    tmux)
      [ -n "${2:-}" ] && [ -n "${3:-}" ] || { printf unsure; return 0; }
      __scr="$(tmux -S "$2" capture-pane -p -t "$3" 2>/dev/null)" || { printf unsure; return 0; }
      __cur="$(tmux -S "$2" display-message -p -t "$3" '#{cursor_x} #{cursor_y} #{pane_in_mode}' 2>/dev/null)" || { printf unsure; return 0; }
      read -r __x __y __mode _ <<< "$__cur"
      # In copy mode the pane eats typed keys. With BOX_LEAVE_COPY_MODE=1 copy mode's cancel goes out once:
      # in no mode it fails and no key reaches Claude Code; a mode it cannot leave (clock-mode), or another
      # one under it, stays unsure. screen's copy mode cannot be told from the outside (docs/smart-compact.md).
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
    screen)
      [ -n "${2:-}" ] && [ -n "${3:-}" ] || { printf unsure; return 0; }
      __f="$(__tmp_dir)"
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
      # A keystroke between the hardcopy and this query moves the cursor off column 3: draft.
      __cur="$(__screen_msgwait0 "$2" "$3" screen -S "$2" -p "$3" -Q info 2>/dev/null)"; __rc=$?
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

# __mux_send <backend words...> <text>: types <text> and then CR as two calls (one tmux call turned the
# CR into a newline). screen's stuff treats \ as an escape, so each one is doubled. The backend's rc.
__mux_send() {
  case "${1:-}" in
    tmux)
      tmux -S "$2" send-keys -l -t "$3" "$4" >/dev/null 2>&1 || return
      tmux -S "$2" send-keys -l -t "$3" $'\r' >/dev/null 2>&1
      ;;
    screen)
      screen -S "$2" -p "$3" -X stuff "${4//\\/\\\\}" >/dev/null 2>&1 || return
      screen -S "$2" -p "$3" -X stuff $'\r' >/dev/null 2>&1
      ;;
    *) return 1 ;;
  esac
}

# __mux_cr <backend words...>: only a CR, which submits what is in the box. The backend's rc.
__mux_cr() {
  case "${1:-}" in
    tmux) tmux -S "$2" send-keys -l -t "$3" $'\r' >/dev/null 2>&1 ;;
    screen) screen -S "$2" -p "$3" -X stuff $'\r' >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# __mux_type <backend words...> <text>: types one line into the box without a CR (a newline would
# submit). On screen it goes through register s: `stuff` would expand $VAR and turn ^M into a CR, and
# the user's paste buffer `.` stays untouched. The backend's rc.
__mux_type() {
  local __f __d __rc
  case "$4" in *$'\n'*|'') return 1 ;; esac
  case "${1:-}" in
    tmux) tmux -S "$2" send-keys -l -t "$3" "$4" >/dev/null 2>&1 ;;
    screen)
      __d="$(__tmp_dir)"
      mkdir -p "$__d" 2>/dev/null && __f="$(mktemp "$__d/ic-type.XXXXXX" 2>/dev/null)" || return 1
      printf '%s' "$4" > "$__f" || { rm -f "$__f"; return 1; }
      __screen_paste_reg "$2" "$3" "$__f"; __rc=$?
      rm -f "$__f"
      return "$__rc" ;;
    *) return 1 ;;
  esac
}

# __mux_key <backend words...> <key...>: named keys in one call. On screen only C-s, C-u and C-e, each
# `stuff`ed as its control character.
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

# __mux_box_head_screen <sty> <window>: the `rows` header of a screen hardcopy. Its ASCII parts hold
# up under one byte per character; the rows do not and are left out.
__mux_box_head_screen() {
  local __f __h __i
  __f="$(__tmp_dir)"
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

# __screen_msgwait0 <sty> <window> <command...>: runs <command> with screen's msgwait at 0, then back at
# screen's default 5, and returns <command>'s rc. screen shows a query's answer or a paste as a message
# and stops updating the window for msgwait (5 s); msgwait cannot be queried, so the user's own value
# cannot be put back.
__screen_msgwait0() {
  local __rc
  screen -S "$1" -p "$2" -X msgwait 0 >/dev/null 2>&1
  "${@:3}"; __rc=$?
  screen -S "$1" -p "$2" -X msgwait 5 >/dev/null 2>&1
  return "$__rc"
}

# __screen_paste_reg <sty> <window> <file>: <file> into register s, then pasted.
__screen_paste_reg() {
  screen -S "$1" -p "$2" -X readreg s "$3" >/dev/null 2>&1 \
    && screen -S "$1" -p "$2" -X paste s >/dev/null 2>&1
}

# __mux_paste <backend words...> <text>: <text> as one bracketed paste, so its newlines do not submit.
# tmux: a named buffer of this process, deleted afterwards, so the user's own buffers are untouched.
# screen: the file carries the paste markers itself (screen's paste adds none) and goes through
# register s, not the paste buffer `.`. The backend's rc.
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
    screen)
      printf '\033[200~%s\033[201~' "$4" > "$__f" || { rm -f "$__f"; return 1; }
      __screen_msgwait0 "$2" "$3" __screen_paste_reg "$2" "$3" "$__f"; __rc=$? ;;
    *) __rc=1 ;;
  esac
  rm -f "$__f"
  return "$__rc"
}

# __mux_put <backend words...> <text>: puts <text> back into the box without a CR: typed when one line,
# else pasted. On tmux, a paste that shows as a placeholder is pasted once more when the placeholder is
# there (up to 1 s), which expands it in place. 1 on an empty text or a failed send.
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

# ---- clearing a draft out of the box before /compact ----
# Shared by the forced flow (its own box) and __round_nudge (another session's). Ctrl+S is a one-slot
# stash and pressed on an empty box pops it, so a caller sends it at most once per compact, after it
# has won its lock. These work on the caller's BOX_PLAN and BOX_DRAFT_* (a caller other than the forced
# flow makes them local). On screen only the box state and the stash hint are read, never the rows.

# __box_plan <backend words...>: one look at the box, the decision in BOX_PLAN: none, stash (a draft and
# no stash hint) or retype (with the hint, Ctrl+S would overwrite the user's own stash). The rows go in
# BOX_DRAFT_ROWS (BOX_DRAFT_N), BOX_DRAFT_READABLE says whether they can be compared with the screen later,
# BOX_DRAFT_TEXT is the text to type back. A hinted draft taller than the box (tmux) is read whole by
# __box_tall_scan, which moves the cursor, and BOX_DRAFT_TALL=1 then. On screen a draft with no hint is a
# stash with no rows. 0: decided. 2: not now (a dialog, or a hinted draft that cannot be read whole).
# 1: no.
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
    if [ "$1" = screen ]; then
      head="$(__mux_box_head_screen "$2" "$3")" || return 1
      read -r hint more pasted <<< "$head"
      [ "$hint" = 1 ] && return 2
      BOX_PLAN=stash
      return 0
    fi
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
# then up to 1 s for the screen to show the cursor there with the same total. 1 otherwise, and the
# caller moves no more: keys still on their way would add up with any count taken from this screen.
__box_goto() {
  local n k i total="$BV_total"
  local -a keys=()
  n=$(($3 - BV_at)) k=Down
  [ "$n" -ge 0 ] || n=$((-n)) k=Up
  for ((i = 0; i < n; i++)); do keys+=("$k"); done
  [ "$n" = 0 ] || __box_send_keys tmux "$1" "$2" "${keys[@]}" || return 1
  for ((i = 0; i < 10; i++)); do
    __box_view "$1" "$2" && [ "$BV_total" = "$total" ] && [ "$BV_at" = "$3" ] && return 0
    sleep 0.1
  done
  return 1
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
# emptied, within SMART_COMPACT_BOX_REDRAW_SEC; and before each key the session's activity time must not
# have moved since the clearing began (a key from a client: the user typing, which the screen shows too
# late when it lands right before a Ctrl+U). Anything else stops it (__box_tall_stop). The lock is waited
# for: whoever has it is reading the box and lets go within seconds. 1 when it does not get empty.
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
# __box_activity <socket> <pane>: the time (s) a client of the pane's session last had a key; nothing
# when tmux does not say. tmux's own send-keys does not move it.
__box_activity() {
  local a
  a="$(tmux -S "$1" display-message -p -t "$2" '#{session_activity}' 2>/dev/null)" || return 0
  case "$a" in ''|*[!0-9]*) return 0 ;; esac
  printf '%s' "$a"
}
__box_clear_tall_locked() {
  local T=${#d[@]} R e R2 e2 i ok cells act0 tries
  local -a BVR
  __box_unchanged "$@" || return 1
  __box_goto "$2" "$3" $((T - 1)) || return 1
  act0="$(__box_activity "$2" "$3")"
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
    [ "$(__box_activity "$2" "$3")" = "$act0" ] || { __box_tall_stop "$@" "$R" "$e"; return 1; }
    __mux_key "$@" C-u || { __box_tall_stop "$@" "$R" "$e" "$R2" "$e2"; return 1; }
    for ((i = 0, ok = 0; i < tries; i++)); do
      if [ "$R2" = 1 ] && [ "$e2" = 1 ]; then
        case "$(__mux_inputbox_state "$@")" in empty|placeholder) ok=1; break ;; esac
      elif __box_view "$2" "$3" && __box_tall_is "$R2" "$e2" && [ $((BV_y - BV_row)) = $((BV_n - 1)) ]; then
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
# (draft, empty or placeholder) gets back what was cleared: from <R> <e> when the screen still shows
# it (the key never reached Claude Code), else from <R2> <e2> (a row twice rather than one lost).
# BOX_TALL_BACK is 1 when that went back and the box then reads as a draft.
__box_tall_stop() {
  local R="$4" e="$5" st
  BOX_TALL_BACK=0
  __box_save
  case "$(BOX_LEAVE_COPY_MODE=1 __mux_inputbox_state "$1" "$2" "$3")" in draft|empty|placeholder) ;; *) return 0 ;; esac
  if [ -n "${6:-}" ] && ! { __box_view "$2" "$3" && __box_tall_is "$R" "$e"; }; then R="$6" e="$7"; fi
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
  SC_TXT="$1" LC_ALL=C awk "$__BOX_AWK_U8"'
    BEGIN { u8init(); t = ENVIRON["SC_TXT"]; nl = gsub(/\n/, "&", t)
      if (nl >= 3) { print nl; exit 0 }
      if (nl == 0 && u8split(t) > 800) { print "-"; exit 0 }
      exit 1 }'
}

# __pasted_split <prompt>: PASTED_TEXT, the prompt with every wrapper replaced by its text, and
# PASTED_PARTS, the pasted texts. Claude Code writes `\n\n<open>\n<text>\n<close>\n` and one more `\n` when
# text follows that does not start with a newline, so a newline typed right after a paste reads as
# none. A paste that ended in a newline loses it, so its placeholder's line count no longer matches
# and it is not pasted again.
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
