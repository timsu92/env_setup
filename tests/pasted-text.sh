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
LIB="$TESTS_DIR/../ansible/roles/claude_code/files/common-helpers.sh"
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
s split-unclosed      $'x \n\n<pasted_content id="u">\nno end'    $'x \n\n<pasted_content id="u">\nno end' ''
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
exit $fail
