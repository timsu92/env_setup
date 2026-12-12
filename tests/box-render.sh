#!/usr/bin/env bash
# Table rows for the input-box text functions of common-helpers.sh (#96):
# __box_render (an original text laid out the way Claude Code wraps it in the
# input box) and __box_unwrap (the box rows of a single-line text back to the
# text). CJK is taken as 2 cells: #102 measures the real layout.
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
r render-spaces-next-row  4  'abc   def'                 "abc${NL} def"
r render-cjk              6  '中文字測試'                "中文字${NL}測試"
r render-cjk-odd-width    5  '中文字'                    "中文${NL}字"
r render-cjk-mixed        6  '修 bug 很快'               "修 bug${NL}很快"
r render-cjk-fullwidth    4  '（好）'                    "（好${NL}）"
r render-100-cols         96 "$(printf 'word %.0s' $(seq 20))" "$(printf 'word %.0s' $(seq 18))word${NL}word"
u unwrap-one-row          10 'hello'                     'hello'
u unwrap-space-wrap       10 "hello${NL}world${NL}again" 'hello world again'
u unwrap-space-at-edge    10 "0123456789${NL}abc"        '0123456789abc'
u unwrap-hard-cut         10 "abcdefghij${NL}klmnop"     'abcdefghijklmnop'
u unwrap-cjk-cut          5  "中文${NL}字"               '中文字'
u unwrap-cjk-full         6  "中文字${NL}測試"           '中文字測試'
u unwrap-leading-spaces   8  "  hi${NL}there${NL}you"    '  hi there you'
u unwrap-newline          10 "ab${NL}cd"                 '!fail'
u unwrap-empty-row        10 "ab${NL}${NL}cd"            '!fail'
u unwrap-pasted           40 '[Pasted text #1 +5 lines]' '!fail'
u unwrap-pasted-in-text   40 'see [Pasted text #2 +12 lines] ok' '!fail'
exit $fail
