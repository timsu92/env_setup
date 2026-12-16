# Part of the smart compact library, sourced by smart-compact-common.sh: the input box: reading it, sending keys, stashing and typing back a draft, pasting, laying out its text.

# ---- backend detection, input-box check and key sending ----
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
