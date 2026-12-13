#!/usr/bin/env bash
# Table rows over real Claude Code 2.1.346 screens (#96): every capture in
# tests/fixtures/cc-2.1.346 (capture-pane output from the Docker spike, a
# `cursor=x,y` line last) goes through __mux_inputbox_state and, when it has a
# box, __mux_box_read. Expected, from the capture itself and not from the
# scanner:
#   - dialog: the capture has the dialog's `Send or clear your message to
#     answer` (or `You can answer in a moment`) line, or a dialog footer (esc to cancel, tab to amend, enter to
#     select/submit) in its last 3 non-empty lines and no ❯ row
#   - stash hint: a `draft stashed` line; overflow: `↑ N more` / `↓ N more`
#   - any other capture: the state in tests/fixtures/cc-2.1.346/STATES
# Usage: cc-captures.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
LIB="$TESTS_DIR/../ansible/roles/claude_code/files/common-helpers.sh"
FIX="$TESTS_DIR/fixtures/cc-2.1.346"
T="$(mktemp -d)"; trap 'rm -rf "$ISO" "$T"' EXIT
export FAKE_LOG="$T/log" FAKE_SCREEN="$T/screen"
for f in "$FIX"/*.txt; do
  n="${f##*/}"; n="${n%.txt}"
  grep -v '^cursor=' "$f" > "$FAKE_SCREEN"
  c="$(sed -n 's/^cursor=\([0-9]*\),\([0-9]*\)$/\1 \2 0/p' "$f")"
  send=$(grep -c -E '^ *(Send or clear your message to answer|You can answer in a moment)' "$f")
  footer=$(grep -v '^ *$' "$FAKE_SCREEN" | tail -n 3 | grep -ci -e 'esc to cancel' -e 'tab to amend' -e 'enter to select' -e 'enter to submit')
  prompt=$(grep -c $'^\xe2\x9d\xaf\xc2\xa0' "$FAKE_SCREEN")
  if [ "$send" -gt 0 ] || { [ "$footer" -gt 0 ] && [ "$prompt" = 0 ]; }; then want=dialog
  else want="$(sed -n "s/^$n //p" "$FIX/STATES")"; [ -n "$want" ] || want='(missing from STATES)'; fi
  got="$(FAKE_CURSOR="$c" bash -c '. "$1"; __mux_inputbox_state tmux S %1' _ "$LIB")"
  flags=''
  if head="$(bash -c '. "$1"; __mux_box_read S %1' _ "$LIB" | head -n1)" && [ -n "$head" ]; then
    read -r h m _ <<< "$head"
    wh=$(grep -c 'draft stashed' "$FAKE_SCREEN"); [ "$wh" -gt 0 ] && wh=1
    wm=$(grep -c -E '─ (↑|↓) [0-9]+ more' "$FAKE_SCREEN"); [ "$wm" -gt 0 ] && wm=1
    flags=" hint=$h more=$m"; wantflags=" hint=$wh more=$wm"
  else wantflags=''; fi
  if [ "$got$flags" = "$want$wantflags" ]; then pass "cap-$n" "$want$wantflags"; else bad "cap-$n" "$want$wantflags" "$got$flags"; fi
done
exit $fail
