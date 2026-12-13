#!/usr/bin/env bash
# Table rows for the input-box text functions of common-helpers.sh (#96):
# __box_render (an original text laid out the way Claude Code wraps it in the
# input box) and __box_unwrap (the box rows of a single-line text back to the
# text, a typed newline kept as one since #99). CJK is 2 cells. The rows named
# *-346-* are screens of the real Claude Code 2.1.346 (#102, smart-compact-e2e.sh).
# Usage: box-render.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
LIB="$TESTS_DIR/../ansible/roles/claude_code/files/common-helpers.sh"
trap 'rm -rf "$ISO"' EXIT
NL=$'\n'
# r <name> <width> <text> <want rows joined by \n>: __box_render
r() {
  local got
  got="$(bash -c '. "$1"; printf "%s" "$3" | __box_render "$2"' _ "$LIB" "$2" "$3")"
  if [ "$got" = "$4" ]; then pass "$1" "$(printf '%q' "$3") -> $(printf '%q' "$4")"; else bad "$1" "$(printf '%q' "$4")" "$(printf '%q' "$got")"; fi
}
# u <name> <width> <rows joined by \n> <want text | !fail>: __box_unwrap
u() {
  local got rc
  got="$(bash -c '. "$1"; printf "%s" "$3" | __box_unwrap "$2"' _ "$LIB" "$2" "$3")"; rc=$?
  if [ "$4" = '!fail' ]; then
    [ "$rc" != 0 ] && pass "$1" "$(printf '%q' "$3") -> not readable" || bad "$1" "rc != 0" "rc=0 '$got'"
  elif [ "$rc" = 0 ] && [ "$got" = "$4" ]; then pass "$1" "$(printf '%q' "$3") -> $(printf '%q' "$4")"
  else bad "$1" "$(printf '%q' "$4")" "rc=$rc $(printf '%q' "$got")"; fi
}

r render-fits             10 'hello'                     'hello'
r render-exact            10 '0123456789'                '0123456789'
r render-space-break      10 'hello world again'         "hello${NL}world${NL}again"
r render-space-at-edge    10 '0123456789 abc'            "0123456789${NL}abc"
r render-hard-cut         10 'abcdefghijklmnop'          "abcdefghij${NL}klmnop"
r render-hard-cut-long    4  'abcdefghij'                "abcd${NL}efgh${NL}ij"
r render-multiline        10 $'ab\n\ncd'                 "ab${NL}${NL}cd"
r render-multiline-wrap   10 $'hello world again\nx'     "hello${NL}world${NL}again${NL}x"
r render-leading-spaces   8  '  hi there you'            "  hi${NL}there${NL}you"
r render-trailing-spaces  10 'hi   '                     'hi'
r render-two-spaces-break 10 'abcdefgh  ij'              "abcdefgh${NL}ij"
# (#102: Claude Code 2.1.346 drops the spaces that would start a wrapped row, see render-346-spaces-at-wrap)
r render-spaces-next-row  4  'abc   def'                 "abc${NL}def"
r render-cjk              6  '中文字測試'                "中文字${NL}測試"
r render-cjk-odd-width    5  '中文字'                    "中文${NL}字"
r render-cjk-mixed        6  '修 bug 很快'               "修 bug${NL}很快"
r render-cjk-fullwidth    4  '（好）'                    "（好${NL}）"
r render-cjk-48-fit       96 "$(printf '中%.0s' $(seq 48))" "$(printf '中%.0s' $(seq 48))"
r render-cjk-49-moves     96 "$(printf '中%.0s' $(seq 49))" "$(printf '中%.0s' $(seq 48))${NL}中"
r render-cjk-odd-boundary 95 "$(printf '中%.0s' $(seq 48))" "$(printf '中%.0s' $(seq 47))${NL}中"
r render-cjk-after-ascii  6  'ab中文字'                "ab中文${NL}字"
r render-100-cols         96 "$(printf 'word %.0s' $(seq 20))" "$(printf 'word %.0s' $(seq 18))word${NL}word"
# (#102) A word wider than the row is cut where it stands, after what is already on the row, unless
# starting it on the next row saves a cut (wrap-ansi's hard mode, measured on Claude Code 2.1.346); a
# word that fits a row but not what is left of this one moves whole
r render-long-word-same-row  10 'ab cdefghijklmnop'        "ab cdefghi${NL}jklmnop"
r render-long-word-next-row  10 'abcdefg hijklmnopqrstu'   "abcdefg${NL}hijklmnopq${NL}rstu"
r render-long-word-fits-next 10 'abc defghijk'             "abc${NL}defghijk"
X94="$(printf 'x%.0s' $(seq 94))" X100="$(printf 'x%.0s' $(seq 100))" C47="$(printf '中%.0s' $(seq 47))" C48="$(printf '中%.0s' $(seq 48))"
r render-346-spaces-at-wrap  96 "$X94   yyyyyyyyyy"        "$X94${NL}yyyyyyyyyy"
r render-346-leading-long    96 "  $X100"                  "  ${X100:0:94}${NL}${X100:0:6}"
r render-346-ascii-long-word 96 "hello ${X100}${X100:0:50}" "hello ${X100:0:90}${NL}${X100:0:60}"
CJK_IN="a${C48}文字 then some english words 混合的中文句子，標點符號也算寬字元。再來一段很長的中文讓它換行換行換行換行換行換行換行換行換行換行換行換行換行換行換行換行換行。"
CJK_ROWS="a${C47}${NL}中文字 then some english words 混合的中文句子，標點符號也算寬字元。再來一段很長的中文讓它換行換${NL}行換行換行換行換行換行換行換行換行換行換行換行換行換行換行換行。"
r render-346-cjk-run         96 "$CJK_IN"                  "$CJK_ROWS"
# A full row that holds a space, when the row below starts a word that, joined to the row's last
# word, is wider than a row: a wrap at a space there and a cut inside that one long word lay out to
# the same rows. Read anyway (spec, the user's 2026-12-13 decision): with a wide character on both
# sides of the break it is a cut (no space, a CJK run), anything else a space
u unwrap-346-cjk-run         96 "$CJK_ROWS"                "$CJK_IN"
u unwrap-long-word-cut-or-wrap 10 "ab cdefghi${NL}jklmnop"   'ab cdefghi jklmnop'
u unwrap-long-word-ambiguous 10 "ab cdefghi${NL}jklmnopqrs" 'ab cdefghi jklmnopqrs'
C37="$(printf '中%.0s' $(seq 37))" C23="$(printf '文%.0s' $(seq 23))"
u unwrap-english-then-cjk-run 96 "fix the bug in parser ${C37}${NL}${C23}" "fix the bug in parser ${C37}${C23}"
u unwrap-wide-then-ascii     10 "ab 中文字${NL}defgh"        'ab 中文字 defgh'
u unwrap-full-row-short-next 10 "ab cdefghi${NL}jk"         'ab cdefghi jk'
u unwrap-long-word-from-row-start 10 "abcdefghij${NL}klm"   'abcdefghijklm'
u unwrap-one-row          10 'hello'                     'hello'
u unwrap-space-wrap       10 "hello${NL}world${NL}again" 'hello world again'
u unwrap-space-at-edge    10 "0123456789${NL}abc"        '0123456789abc'
u unwrap-hard-cut         10 "abcdefghij${NL}klmnop"     'abcdefghijklmnop'
u unwrap-cjk-cut          5  "中文${NL}字"               '中文字'
u unwrap-cjk-full         6  "中文字${NL}測試"           '中文字測試'
u unwrap-leading-spaces   8  "  hi${NL}there${NL}you"    '  hi there you'
u unwrap-newline          10 "ab${NL}cd ef"              "ab${NL}cd ef"
u unwrap-empty-row        10 "ab${NL}${NL}cd ef"         "ab${NL}${NL}cd ef"
u unwrap-newline-and-wrap 12 "x${NL}hello world${NL}again" "x${NL}hello world again"
# (review round 1) a typed newline is only read when no narrower pane could have wrapped the rows
# that way: rows that a smaller width explains (every row break a wrap or cut at the widest row's
# width) are not read, as #96 did for any newline
u unwrap-newline-narrower 10 "ab${NL}cd"                 '!fail'
u unwrap-wrong-width      20 "hello${NL}world${NL}again" '!fail'
u unwrap-narrower-mixed   10 "hello${NL}world${NL}x${NL}again" '!fail'
u unwrap-empty-row-narrower 10 "ab${NL}${NL}cd"          '!fail'
# (review round 2) one break that is surely a typed newline does not make the others sure: any break read
# as a newline that a narrower pane would also wrap there makes the whole draft unreadable
u unwrap-mixed-ambiguous  20 "abcde${NL}fghij${NL}z${NL}qq" '!fail'
u unwrap-mixed-wrap-later 30 "short${NL}hello world foo${NL}bar" '!fail'
u unwrap-newline-cjk      6  "中文字${NL}測試${NL}o"    "中文字測試${NL}o"
u unwrap-pasted           40 '[Pasted text #1 +5 lines]' '!fail'
u unwrap-pasted-in-text   40 'see [Pasted text #2 +12 lines] ok' '!fail'

# ---- the box's rows, the stash hint, overflow and pasted text: __mux_box_read, __mux_pane_width ----
T="$(mktemp -d)"; trap 'rm -rf "$ISO" "$T"' EXIT
export FAKE_SCREEN="$T/scr" FAKE_LOG="$T/log"
RULE='────────────────────' NB=$'\xc2\xa0'
scr() { printf '%s\n' "$@" > "$FAKE_SCREEN"; }
# b <name> <want>: __mux_box_read on the screen set up before (header line then rows)
b() {
  local got
  got="$(bash -c '. "$1"; __mux_box_read S %1' _ "$LIB")" || got="rc=$?"
  if [ "$got" = "$2" ]; then pass "$1" "$(printf '%q' "$2")"; else bad "$1" "$(printf '%q' "$2")" "$(printf '%q' "$got")"; fi
}
scr '● older output' '' "$RULE" "❯${NB}fix the bug in   " '   main.c  ' "$RULE" '  ? for shortcuts'
b rows-plain "0 0 0${NL}fix the bug in${NL} main.c"
scr '  draft stashed · ctrl+s to restore' "$RULE" "❯${NB}hello" "$RULE"
b rows-hint "1 0 0${NL}hello"
scr '  draft stashed' '' "$RULE" "❯${NB}hello" "$RULE"
b rows-hint-elsewhere "0 0 0${NL}hello"
scr '● run git stash pop first' "$RULE" "❯${NB}hello" "$RULE"
b rows-hint-git-stash "0 0 0${NL}hello"
scr '' "$RULE" "❯${NB}line 7" '  line 8' "${RULE} ↓ 3 more ─" '  ? for shortcuts'
b rows-more-bottom "0 1 0${NL}line 7${NL}line 8"
scr '' "${RULE} ↑ 12 more ─" "❯${NB}line 13" "$RULE"
b rows-more-top "0 1 0${NL}line 13"
scr '' "${RULE} ↑ 2 more · ↓ 4 more ─" "❯${NB}x" "$RULE"
b rows-more-both "0 1 0${NL}x"
scr '' "$RULE" "❯${NB}see [Pasted text #1 +20 lines] ok" "$RULE"
b rows-pasted "0 0 1${NL}see [Pasted text #1 +20 lines] ok"
scr '' "$RULE" "❯${NB}" "$RULE"
b rows-empty "0 0 0"
scr 'no box here'
b rows-no-box "rc=1"
got="$(FAKE_PANE_WIDTH=87 bash -c '. "$1"; __mux_pane_width S %1' _ "$LIB")"
ck_w="$(grep -c 'display-message -p -t %1 #{pane_width}' "$FAKE_LOG")"
[ "$got/$ck_w" = "87/1" ] && pass pane-width "tmux #{pane_width}" || bad pane-width "87/1" "$got/$ck_w"
FAKE_FAIL_CURSOR=1 bash -c '. "$1"; __mux_pane_width S %1' _ "$LIB" >/dev/null \
  && bad pane-width-fail "fails" "succeeded" || pass pane-width-fail "tmux fails -> fails"
# ---- measured on Claude Code 2.1.346 (spike raw captures dialog346-*): hint, overflow, open dialogs ----
R3='───' LONG='──────────────────────────────────────'
scr "$(printf '%85s' '')draft stashed" "$R3 ↑ 31 more $LONG" '  line 32' '  line 33' "$RULE" '  ⏸ manual mode on'
b rows-346-overflow-bottom "1 1 0${NL}line 32${NL}line 33"
scr '' "$R3 ↑ 15 more $LONG" '  line 16' '  line 17' "$R3 ↓ 16 more $LONG" '  ⏸ manual mode on'
b rows-346-overflow-mid "0 1 0${NL}line 16${NL}line 17"
scr '  ctrl+r to search history · draft stashed' "$RULE" "❯${NB}hello" "$RULE"
b rows-346-hint-joined "1 0 0${NL}hello"
# st <name> <cursor> <want>: __mux_inputbox_state on the screen set up before
st() {
  local got
  got="$(FAKE_CURSOR="$2" bash -c '. "$1"; __mux_inputbox_state tmux S %1' _ "$LIB")"
  if [ "$got" = "$3" ]; then pass "$1" "$3"; else bad "$1" "$3" "$got"; fi
}
scr "$(printf '%85s' '')draft stashed" "$R3 ↑ 31 more $LONG" '  line 32' '  line 33' "$RULE" '  ⏸ manual mode on'
st state-346-overflow-draft "9 3 0" draft
DIALOG=(' Bash command' ' spike sleep' ' Do you want to proceed?' '   1. Yes' '   2. Yes, and switch to auto mode' '   3. No')
# (as in the 2.1.346 captures: a blank line between the Send line and the box's top rule)
scr '● Spike sleep' "${DIALOG[@]}" '' '  Send or clear your message to answer · ctrl+s to stash' '' "$RULE" "❯${NB}typed while busy" "$RULE" '  ⏸ manual mode on'
st state-346-dialog-with-draft "18 11 0" dialog
scr '● Spike sleep' "${DIALOG[@]:0:3}" ' ❯ 1. Yes' "${DIALOG[@]:4}" ' tab to amend · esc to cancel'
st state-346-dialog-empty-box "1 8 0" dialog
scr "$RULE" '  Ask · Color' '  Which color?' '    1. Red' '    3. Type something else' '' '  Send or clear your message to answer · ctrl+s to stash' '' "$RULE" "❯${NB}draft for ask" "$RULE" '  ⏸ manual mode on'
st state-346-ask-with-draft "15 9 0" dialog
scr '  Which color?' '  enter to select · esc to cancel'
st state-346-ask-empty-box "1 1 0" dialog
# (#102) the line right above the box's top rule is Claude Code's notification row, whatever it
# holds: under tmux without focus-events it reads `tmux focus-events off · …` for a while, left-aligned
# (real 2.1.346 screens from smart-compact-e2e.sh)
TFE="  tmux focus-events off · add 'set -g focus-events on' to ~/.tmux.conf and reattach for focus tra…"
D346=(' Do you want to proceed?' '   1. Yes' '   2. Yes, and always allow access to /tmp from this project' '   3. Yes, and switch to auto mode · auto mode handles these prompts for you' '   4. No' '')
scr "${D346[@]}" '  Send or clear your message to answer · ctrl+s to stash' "$TFE" "$RULE" "❯${NB}late prompt" "$RULE" '  ⏸ manual mode on'
st state-346-dialog-draft-tmux-notice "13 9 0" dialog
scr '❯ late prompt' '  ⎿  Queued · ctrl+x ctrl+s to send now' '' "${D346[@]}" '  You can answer in a moment' "$TFE" "$RULE" "❯${NB}Press up to edit queued messages" "$RULE" '  ⏸ manual mode on · esc to interrupt · ← for agents'
st state-346-dialog-queued-tmux-notice "2 12 0" dialog
scr '● output' '' "$TFE" "$RULE" "❯${NB}" "$RULE" '  ⏸ manual mode on · ? for shortcuts'
st state-346-tmux-notice-empty "2 4 0" empty
# review fixes: the dialog is anchored to the line right above the box's top rule (with a box), or
# to the footer (without one), not to anywhere in the last lines
scr '● the spec says: Send or clear your message to answer' '' "$RULE" "❯${NB}" "$RULE" '  ? for shortcuts'
st state-dialog-phrase-in-output "2 3 0" empty
scr '' "$RULE" "❯${NB}Send or clear your message to answer" "$RULE" '  ? for shortcuts'
st state-dialog-phrase-in-draft "38 2 0" draft
scr '● Do you want to proceed? asked the agent' '' "$RULE" "❯${NB}" "$RULE" '  ? for shortcuts'
st state-dialog-hint-in-output-with-box "2 3 0" empty
scr '● output' ' Do you want to proceed?' '' '  Send or clear your message to answer · ctrl+s to stash' '' "$RULE" "❯${NB}r1" '  r2' '  r3' '  r4' '  r5' '  r6' '  r7' '  r8' '  r9' '  r10' "$RULE" '  ⏸ manual mode on'
st state-dialog-tall-draft "5 15 0" dialog
# review round 2: a capitalized footer (2.1.336), AskUserQuestion's footer with "enter to submit"
# (the real 2.1.346 screens, a stash hint or a whitespace line between the Send line and the rule
# included, are table rows in tests/cc-captures.sh)
scr '  Which color?' '  Esc to cancel'
st state-dialog-capitalized-footer "1 1 0" dialog
scr '  Which color?' '  ↑/↓ to navigate · enter to submit · esc to cancel'
st state-dialog-submit-footer "1 1 0" dialog
# the hints of a dialog with a box under them (no "Send or clear" line) are not an open dialog
scr '● told the user: press esc to cancel' "$RULE" "❯${NB}" "$RULE" '  ? for shortcuts'
st state-346-hint-words-with-box "2 2 0" empty
# "Send or clear…" far up in the history (above the bottom 12 lines) does not count
scr '  Send or clear your message to answer · ctrl+s to stash' 1 2 3 4 5 6 7 8 9 10 11 12 "$RULE" "❯${NB}" "$RULE" '  ? for shortcuts'
st state-346-old-dialog-line "2 14 0" empty
exit $fail
