#!/usr/bin/env bash
# Table rows for the `[Pasted text …]` functions of common-helpers.sh (#99):
# __pasted_find (the placeholders in the input box's rows), __pasted_expect
# (whether a bracketed paste of a text shows as a placeholder: 3 newlines or a
# single line over 800 characters, Claude Code 2.1.346) and __pasted_split (a
# blocked prompt's `<pasted_content id=…>` wrappers: the text the box shows once
# every placeholder is expanded, and the pasted parts in order).
# Usage: pasted-text.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
LIB="$TESTS_DIR/../ansible/roles/claude_code/files/smart-compact-common.sh"
trap 'rm -rf "$ISO"' EXIT
NL=$'\n'
ck() { if [ "$2" = "$3" ]; then pass "$1" "$(printf '%q' "$2")"; else bad "$1" "$(printf '%q' "$2")" "got $(printf '%q' "$3")"; fi; }
# f <name> <rows joined by \n> <want "N M" lines>: __pasted_find
f() { ck "$1" "$3" "$(bash -c '. "$1"; printf "%s" "$2" | __pasted_find' _ "$LIB" "$2")"; }
# e <name> <text> <want>: __pasted_expect, "M", "-" or "inline"
e() { ck "$1" "$3" "$(bash -c '. "$1"; __pasted_expect "$2" || echo inline' _ "$LIB" "$2")"; }
# s <name> <prompt> <want text> <want parts joined by |>: __pasted_split
s() {
  local got
  got="$(bash -c '. "$1"; __pasted_split "$2"; printf "%s#" "$PASTED_TEXT"; (IFS="|"; printf "%s" "${PASTED_PARTS[*]}")' _ "$LIB" "$2")"
  ck "$1" "$3#$4" "$got"
}

f find-lines          '[Pasted text #1 +5 lines]'                 '1 5'
f find-single-line    '[Pasted text #3]'                          '3 -'
f find-in-text        'fix [Pasted text #12 +40 lines] now'       '12 40'
f find-two            "[Pasted text #2 +3 lines]${NL}and [Pasted text #4]" "2 3${NL}4 -"
f find-two-one-row    '[Pasted text #1 +3 lines][Pasted text #2 +7 lines]' "1 3${NL}2 7"
f find-wrapped        "some long words then [Pasted${NL}text #9 +4 lines]" '9 4'
f find-none           'nothing pasted here'                       ''
f find-no-number      '[Pasted text #]'                           ''
f find-unclosed       '[Pasted text #5 +3 lines'                  ''
f find-other-word     '[Pasted image #1]'                         ''
f find-bad-count      '[Pasted text #1 +x lines]'                 ''
f find-one-line-word  '[Pasted text #1 +1 line]'                  ''
f find-empty          ''                                          ''

L800="$(printf 'x%.0s' $(seq 800))"
e expect-one-line     'one line'                                  inline
e expect-two-newlines $'a\nb\nc'                                  inline
e expect-three-newlines $'a\nb\nc\nd'                             3
e expect-trailing-nl  $'a\nb\nc\n'                                3
e expect-many         "$(seq 40)"                                 39
e expect-800          "$L800"                                     inline
e expect-801          "${L800}y"                                  -
e expect-801-cjk      "$(printf '中%.0s' $(seq 801))"             -
e expect-800-cjk      "$(printf '中%.0s' $(seq 800))"             inline
e expect-long-two-lines "${L800}y${NL}z"                          inline

s split-none          'fix the bug'                               'fix the bug' ''
s split-one           $'BLOCKME \n\n<pasted_content id="5ec8">\nL00\nL01\nL02\nL03\n</pasted_content id="5ec8">\n' \
                      $'BLOCKME L00\nL01\nL02\nL03'               $'L00\nL01\nL02\nL03'
s split-no-final-nl   $'see \n\n<pasted_content id="a1">\np1\np2\np3\np4\n</pasted_content id="a1">' \
                      $'see p1\np2\np3\np4'                       $'p1\np2\np3\np4'
s split-two           $'a \n\n<pasted_content id="x">\n1\n2\n3\n4\n</pasted_content id="x">\n and \n\n<pasted_content id="y">\n5\n6\n7\n8\n</pasted_content id="y">\n' \
                      $'a 1\n2\n3\n4 and 5\n6\n7\n8'              $'1\n2\n3\n4|5\n6\n7\n8'
s split-at-start      $'<pasted_content id="z">\nq1\nq2\nq3\nq4\n</pasted_content id="z">\n' \
                      $'q1\nq2\nq3\nq4'                           $'q1\nq2\nq3\nq4'
# (#102) prompts Claude Code 2.1.346 handed a blocking hook (smart-compact-e2e.sh): a wrapper is
# `\n\n<open>\n<text>\n<close>\n`, plus one more `\n` when text follows that does not already start
# with one. So a newline typed right after a paste reads the same as none (taken as none: the box then
# differs and nothing is resubmitted), and every paste of a session has the same id.
W() { printf '\n\n<pasted_content id="cac5">\n%s\n</pasted_content id="cac5">\n' "$1"; }
P5=$'p1\np2\np3\np4\np5' Q4=$'q1\nq2\nq3\nq4'
s split-346-end       "x $(W "$P5")${NL}"                         "x $P5"                     "$P5"
s split-346-middle    "before $(W "$P5")${NL}${NL} after"         "before $P5 after"          "$P5"
s split-346-start     "$(W "$P5")${NL}${NL} y"                    "$P5 y"                     "$P5"
s split-346-no-space  "a$(W "$P5")${NL}${NL}b"                    "a${P5}b"                   "$P5"
s split-346-two       "a $(W "$P5")${NL}$(W "$Q4")${NL}${NL}b"    "a ${P5}${Q4}b"             "$P5|$Q4"
s split-346-nl-after  "a $(W "$P5")${NL}${NL}z"                   "a ${P5}z"                  "$P5"
s split-nl-before     "a${NL}$(W "$P5")${NL}${NL}b"               "a${NL}${P5}b"              "$P5"
s split-unclosed     $'x \n\n<pasted_content id="u">\nno end'    $'x \n\n<pasted_content id="u">\nno end' ''
s split-other-close   $'x <pasted_content id="u">\n1\n</pasted_content id="v">' $'x <pasted_content id="u">\n1\n</pasted_content id="v">' ''

# the stats line of __mux_box_scan: a placeholder split over two rows is still pasted text
T="$(mktemp -d)"; trap 'rm -rf "$ISO" "$T"' EXIT
RULE='────────────────────' NB=$'\xc2\xa0'
printf '%s\n' '' "$RULE" "❯${NB}some long words then [Pasted" '  text #9 +4 lines]' "$RULE" > "$T/scr"
got="$(FAKE_SCREEN="$T/scr" bash -c '. "$1"; __mux_box_read S %1' _ "$LIB" | head -n1)"
ck rows-pasted-wrapped "0 0 1" "$got"
printf '%s\n' '' "$RULE" "❯${NB}[Pasted text #9" "$RULE" > "$T/scr"
got="$(FAKE_SCREEN="$T/scr" bash -c '. "$1"; __mux_box_read S %1' _ "$LIB" | head -n1)"
ck rows-pasted-unclosed-not "0 0 0" "$got"
# the real 2.1.346 screens (spike E10): the box's rows read through __mux_box_read, then __pasted_find
FX="$TESTS_DIR/fixtures/cc-2.1.346"
for c in 'e10-bash-paste-cs-0before|1 5' 'e10-bash-paste-lit-1after|3 5' 'e10-ask-paste-paste-1after|9 5'; do
  got="$(FAKE_SCREEN="$FX/${c%%|*}.txt" bash -c '. "$1"; __mux_box_read S %1 | tail -n +2 | __pasted_find' _ "$LIB")"
  ck "find-capture-${c%%|*}" "${c#*|}" "$got"
done

# ---- __mux_paste / __mux_put against the box model (tests/lib/cc-box.sh) ----
export FAKE_LOG="$T/log"
source "$TESTS_DIR/lib/cc-box.sh"
# put <backend> <text>: __mux_put into pane %3 (tmux socket S, or screen 1.x window 0)
put() {
  : > "$FAKE_LOG"
  if [ "$1" = tmux ]; then bash -c '. "$1"; __mux_put tmux S %3 "$2"' _ "$LIB" "$2"
  else bash -c '. "$1"; __mux_put screen 1.x 0 "$2"' _ "$LIB" "$2"; fi
  RC=$?
}
calls() { sed -e 's/^tmux -S S //' -e 's/^screen -S 1.x -p 0 //' -e 's/smart-compact-paste-[0-9a-z.]*/<buf>/g' -e "s|$SC_TMP_BASE/ic-paste\.[A-Za-z0-9]*|<file>|g" "$FAKE_LOG"; }
cc_reset; printf 'mine' > "$FAKE_BUFFER_DIR/mine"
put tmux 'one line'
ck put-one-line "rc=0 send-keys -l -t %3 one line|one line" "rc=$RC $(calls)|$(cc_rows)"
cc_reset; put tmux $'two\nlines'
ck put-two-lines "rc=0 load-buffer -b <buf> <file>${NL}paste-buffer -p -d -b <buf> -t %3|two${NL}lines" "rc=$RC $(calls)|$(cc_rows)"
ck put-buffer-gone "mine" "$(ls "$FAKE_BUFFER_DIR")"
ck put-no-temp-left "" "$(ls "$SC_TMP_BASE" | grep ic-paste)"
cc_reset 'see '; put tmux $'a\nb\nc\nd'
ck put-placeholder-expanded "rc=0 pastes=2|see a${NL}b${NL}c${NL}d" "rc=$RC pastes=$(calls | grep -c '^paste-buffer -p -d -b <buf> -t %3$')|$(cc_rows)"
# the user's own placeholder with the same line count is in the box already: only the new one is expanded
cc_reset '[Pasted text #1 +3 lines]'; cc_pasted 1 $'w\nx\ny\nz'; put tmux $'a\nb\nc\nd'
ck put-placeholder-user-one-kept "rc=0 pastes=2|[Pasted text #1 +3 lines]a${NL}b${NL}c${NL}d" "rc=$RC pastes=$(calls | grep -c '^paste-buffer')|$(cc_rows)"
# the paste never shows a placeholder (here: a dialog swallows it): not pasted a second time
cc_reset 'x'; : > "$CC/dialog"; cc_draw; put tmux $'a\nb\nc\nd'
ck put-no-placeholder-once "pastes=1" "pastes=$(calls | grep -c '^paste-buffer')"
rm -f "$CC/dialog"
# a failed load: the buffer is deleted all the same, rc 1, no temp file left
cc_reset; FAKE_BUFFER_DIR='' put tmux $'a\nb'
ck put-load-fails "rc=1 delete-buffer -b <buf>" "rc=$RC $(calls | grep -v -e load-buffer -e paste-buffer)"
ck put-load-fails-no-temp "" "$(ls "$SC_TMP_BASE" | grep ic-paste)"
cc_reset; put tmux ''
ck put-empty "rc=1 calls=" "rc=$RC calls=$(calls)"
# screen: markers inside the register file, msgwait 0 before the register is read, then paste; no stuff
cc_screen; cc_reset; rm -f "$FAKE_BUFFER_DIR"/screen-*; put screen $'two\nlines'
ck put-screen-calls "rc=0 -X msgwait 0${NL}-X readreg s <file>${NL}-X paste s${NL}-X msgwait 5" "rc=$RC $(calls)"
ck put-screen-markers "$(printf '\033[200~two\nlines\033[201~')" "$(cat "$FAKE_BUFFER_DIR/screen-paste.1")"
ck put-screen-box "two${NL}lines|" "$(cc_rows)|$(cat "$CC/submitted" 2>/dev/null)"
ck put-screen-no-temp "" "$(ls "$SC_TMP_BASE" | grep ic-paste)"
# (review round 1) msgwait goes back to screen's default 5 on every path, a failed read or paste included
for c in readreg paste; do
  cc_reset; FAKE_FAIL_SCREEN_CMD=$c put screen $'two\nlines'
  ck "put-screen-$c-fails-msgwait-back" "rc=1 last=-X msgwait 5" "rc=$RC last=$(calls | tail -n1)"
done
# a retype-pending draft file (#100's nudge) keeps a multi-line text, backslashes included (#99)
for txt in $'two\nlines' $'a\\nb\\\\c\nd' 'one line'; do
  got="$(bash -c '. "$1"; BOX_PLAN=retype-pending BOX_DRAFT_READABLE=1 BOX_DRAFT_ROWS="r1" BOX_DRAFT_TEXT="$2"
    __box_draft_write "$3/df" rid1 5; __box_draft_read "$3/df"; printf "%s|%s|%s" "$DF_mode" "$DF_rows" "$DF_text"' _ "$LIB" "$txt" "$T")"
  ck "draft-file-text-roundtrip-$(printf '%q' "$txt")" "retype-pending|r1|$txt" "$got"
done
exit $fail
