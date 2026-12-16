#!/usr/bin/env bash
# Tests for the input-box model of tests/lib/cc-box.sh (#99): bracketed paste
# through the fake tmux (`paste-buffer -p`) and the fake screen (markers in the
# register), a paste without markers, the `[Pasted text …]` placeholder at the
# 2.1.346 thresholds (3 newlines, a single line over 800 characters) and its
# expansion in place when the same text is pasted again (spike E4, E11).
# Usage: cc-box-paste.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T" "$ISO"' EXIT
export FAKE_LOG="$T/log" FAKE_BUFFER_DIR="$T/buffers"
mkdir -p "$FAKE_BUFFER_DIR"
source "$TESTS_DIR/lib/cc-box.sh"
NL=$'\n'
ck() { if [ "$2" = "$3" ]; then pass "$1" "$(printf '%q' "$2")"; else bad "$1" "$(printf '%q' "$2")" "got $(printf '%q' "$3")"; fi; }
# tp <text> [-p]: loads <text> into a named buffer and pastes it into pane %3 (bracketed with -p)
tp() { printf '%s' "$1" > "$T/in"; tmux load-buffer -b t "$T/in"; tmux paste-buffer ${2:-} -d -b t -t %3; }
sub() { cat "$CC/submitted" 2>/dev/null; }

cc_reset; tp $'one\ntwo' -p
ck paste-two-lines "one${NL}two|" "$(cc_rows)|$(sub)"
cc_reset 'abc'; tp $'PA\nPB' -p
ck paste-appends "abcPA${NL}PB" "$(cc_rows)"
cc_reset; tp $'a\nb\nc' -p
ck paste-three-lines-inline "a${NL}b${NL}c" "$(cc_rows)"
cc_reset; tp $'a\nb\nc\nd' -p
ck paste-four-lines-placeholder "[Pasted text #1 +3 lines]" "$(cc_rows)"
cc_reset; tp $'a\nb\nc\n' -p
ck paste-trailing-newline-placeholder "[Pasted text #1 +3 lines]" "$(cc_rows)"
L800="$(printf 'x%.0s' $(seq 800))"
cc_reset; tp "$L800" -p
ck paste-800-inline "$L800" "$(cc_rows)"
cc_reset; tp "${L800}y" -p
ck paste-801-placeholder "[Pasted text #1]" "$(cc_rows)"
# the same text again expands the placeholder in place (one copy); another text makes a new one
cc_reset 'see '; tp $'a\nb\nc\nd' -p; tp $'a\nb\nc\nd' -p
ck paste-again-expands "see a${NL}b${NL}c${NL}d" "$(cc_rows)"
cc_reset; tp $'a\nb\nc\nd' -p; tp $'w\nx\ny\nz' -p
ck paste-other-new-placeholder "[Pasted text #1 +3 lines][Pasted text #2 +3 lines]" "$(cc_rows)"
cc_reset; tp $'a\nb\nc\nd' -p; tp $'a\nb\nc\nd' -p; tp $'a\nb\nc\nd' -p
ck paste-third-time-new "a${NL}b${NL}c${NL}d[Pasted text #2 +3 lines]" "$(cc_rows)"
# a placeholder already in the box (the user's own paste, restored with a blocked prompt) expands too
cc_reset 'fix [Pasted text #7 +4 lines] now'; cc_pasted 7 $'p1\np2\np3\np4\np5'; tp $'p1\np2\np3\np4\np5' -p
ck paste-known-expands "fix p1${NL}p2${NL}p3${NL}p4${NL}p5 now" "$(cc_rows)"
# no markers: every newline submits what is in the box
cc_reset; tp $'s1\ns2\ns3'
ck paste-plain-submits "s3|s1${NL}<CR>${NL}s2${NL}<CR>" "$(cc_rows)|$(sub)"
# a dialog is open: the paste is a violation and lands nowhere
cc_reset; : > "$CC/dialog"; cc_draw; tp $'a\nb' -p
ck paste-dialog "rows= violation=yes" "rows=$(cc_rows) violation=$(grep -q 'pasted while a dialog is open' "$CC/violations" 2>/dev/null && echo yes || echo no)"
# the screen shows the placeholder and the footer Claude Code draws under it
cc_reset; tp $'a\nb\nc\nd' -p
ck paste-screen "yes yes" "$(grep -q "❯$(printf '\xc2\xa0')\[Pasted text #1 +3 lines\]" "$FAKE_SCREEN_DIR/%3" && echo yes || echo no) $(grep -q 'paste again to expand' "$FAKE_SCREEN_DIR/%3" && echo yes || echo no)"

# ---- screen: markers inside the register paste, stuff for keys, a hardcopy and a cursor ----
cc_screen
sp() { printf '%s' "$1" > "$T/in"; screen -S 1.x -p 0 -X readreg s "$T/in"; screen -S 1.x -p 0 -X paste s; }
cc_reset; sp $'\033[200~one\ntwo\033[201~'
ck screen-paste-markers "one${NL}two|" "$(cc_rows)|$(sub)"
cc_reset; sp $'one\ntwo'
ck screen-paste-plain-submits "two|one${NL}<CR>" "$(cc_rows)|$(sub)"
cc_reset 'draft'; screen -S 1.x -p 0 -X stuff $'\x13'
ck screen-stuff-cs "rows= stash=draft" "rows=$(cc_rows) stash=$(cc_stash)"
cc_reset; screen -S 1.x -p 0 -X stuff 'hi'; screen -S 1.x -p 0 -X stuff $'\r'
ck screen-stuff-text-cr "hi${NL}<CR>" "$(sub)"
cc_reset 'abc'
hc="$(tr '\000' '#' < "$FAKE_SCREEN" | grep -a 'abc')"
ck screen-hardcopy "o$(printf '\xa0')abc $(screen -S 1.x -p 0 -Q info)" "$hc $(cat "$CC/screen-cursor")"
exit $fail
