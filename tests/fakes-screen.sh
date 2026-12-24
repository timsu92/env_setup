#!/usr/bin/env bash
# Tests for tests/fakes/screen itself (#99): with $FAKE_BUFFER_DIR set it keeps
# the exact bytes `readbuf` and `readreg` read and every `paste`, and runs
# $FAKE_ON_SEND on `stuff` and `paste`, so a test can check the bracketed paste
# markers and `msgwait 0` and change the screen the way Claude Code would.
# Usage: fakes-screen.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T" "$ISO"' EXIT
export FAKE_LOG="$T/log" FAKE_BUFFER_DIR="$T/buffers"
mkdir -p "$FAKE_BUFFER_DIR"
ck() { if [ "$2" = "$3" ]; then pass "$1" "$4"; else bad "$1" "$4" "want '$2', got '$3'"; fi; }
reset() { : > "$FAKE_LOG"; rm -f "$T"/buffers/* "$T/rec"; }

# readbuf keeps the file's bytes as buffer `.`, readreg as register <r>; the file itself may go away after
reset
printf '\033[200~a\nb\n\033[201~' > "$T/in"
screen -S 1.x -p 0 -X readbuf "$T/in"
cmp -s "$T/in" "$FAKE_BUFFER_DIR/screen-buffer" && pass readbuf-bytes "readbuf keeps the exact bytes, markers included" || bad readbuf-bytes "readbuf keeps the exact bytes" "differs"
printf 'reg text' > "$T/in2"
screen -S 1.x -p 0 -X readreg s "$T/in2"; rm -f "$T/in2"
ck readreg-bytes "reg text" "$(cat "$FAKE_BUFFER_DIR/screen-reg-s" 2>/dev/null)" "readreg keeps the bytes as that register"

# paste appends what it pastes to screen-pasted, one numbered file per paste; `paste .` is the buffer
screen -S 1.x -p 0 -X paste s
screen -S 1.x -p 0 -X paste .
ck paste-count "2" "$(ls "$FAKE_BUFFER_DIR" | grep -c '^screen-paste\.')" "each paste is kept in its own file"
ck paste-reg "reg text" "$(cat "$FAKE_BUFFER_DIR/screen-paste.1")" "paste <register> pastes that register"
cmp -s "$T/in" "$FAKE_BUFFER_DIR/screen-paste.2" && pass paste-buffer "paste . pastes the readbuf buffer" || bad paste-buffer "paste . pastes the readbuf buffer" "differs"
ck paste-log "screen -S 1.x -p 0 -X readbuf $T/in
screen -S 1.x -p 0 -X readreg s $T/in2
screen -S 1.x -p 0 -X paste s
screen -S 1.x -p 0 -X paste ." "$(cat "$FAKE_LOG")" "every call is logged"

# a register never read pastes nothing and fails
reset
screen -S 1.x -p 0 -X paste q; rc=$?
ck paste-unknown "1 0" "$rc $(ls "$FAKE_BUFFER_DIR" | grep -c '^screen-paste\.')" "paste of an empty register fails and keeps nothing"

# FAKE_ON_SEND runs on stuff and paste with the subcommand and its arguments; paste also gets the content file
reset
screen -S 1.x -p 0 -X readreg s "$T/in"
REC="$T/x.rec" FAKE_ON_SEND='printf "%s|" "$@" >> "$REC"; echo "content=$(cat "${FAKE_SEND_CONTENT_FILE:-/dev/null}" | tr -d "\033")" >> "$REC"' \
  bash -c 'export REC FAKE_ON_SEND; screen -S 1.x -p 0 -X stuff "$(printf "\x13")"; screen -S 1.x -p 0 -X paste s'
ck on-send "stuff|$(printf '\x13')|content=
paste|s|content=[200~a
b
[201~" "$(cat "$T/x.rec")" "the script sees stuff's text, and paste's register and content"

# msgwait and the rest only log
reset
screen -S 1.x -p 0 -X msgwait 0; rc=$?
ck msgwait "0 screen -S 1.x -p 0 -X msgwait 0" "$rc $(cat "$FAKE_LOG")" "msgwait is logged and succeeds"

# FAKE_FAIL_SCREEN_CMD=<subcommand>: that -X subcommand fails (logged, nothing kept)
reset
FAKE_FAIL_SCREEN_CMD=readreg screen -S 1.x -p 0 -X readreg s "$T/in"; rc=$?
ck fail-cmd "1 0" "$rc $(ls "$FAKE_BUFFER_DIR" | grep -c '^screen-reg-')" "a failing subcommand exits 1 and keeps nothing"

# without FAKE_BUFFER_DIR: only logged, as before
reset; unset FAKE_BUFFER_DIR
screen -S 1.x -p 0 -X readbuf "$T/in"; rc1=$?
screen -S 1.x -p 0 -X paste .; rc2=$?
ck unset-rc "0 0" "$rc1 $rc2" "with no FAKE_BUFFER_DIR readbuf and paste still exit 0"
exit $fail
