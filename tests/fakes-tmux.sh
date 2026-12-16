#!/usr/bin/env bash
# Tests for tests/fakes/tmux itself: the $FAKE_ON_SEND script it runs on every
# send-keys, load-buffer and paste-buffer, what that script is handed, and that
# the fake behaves as before when the variable is unset. Usage: fakes-tmux.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T" "$ISO"' EXIT
export FAKE_LOG="$T/log" FAKE_SCREEN="$T/screen" FAKE_BUFFER_DIR="$T/buffers"
mkdir -p "$FAKE_BUFFER_DIR"
ck() { if [ "$2" = "$3" ]; then pass "$1" "$4"; else bad "$1" "$4" "want '$2', got '$3'"; fi; }
# the script under test records what it was handed, one line per call:
# argv joined with '|', then the buffer name and the content file's text (trailing
# newlines stripped), and a byte-exact copy of the content file in $REC_FILE.bytes
REC='rm -f "$REC_FILE.bytes"; [ -n "${FAKE_SEND_CONTENT_FILE:-}" ] && cp "$FAKE_SEND_CONTENT_FILE" "$REC_FILE.bytes"; printf "%s buf=%s content=%s\n" "$(IFS="|"; echo "$*")" "${FAKE_SEND_BUFFER-unset}" "$( [ -n "${FAKE_SEND_CONTENT_FILE:-}" ] && cat "$FAKE_SEND_CONTENT_FILE")" >> "$REC_FILE"'
export REC_FILE="$T/rec"
reset() { : > "$REC_FILE"; rm -f "$REC_FILE.bytes"; : > "$FAKE_LOG"; rm -f "$T"/buffers/*; printf 'before\n' > "$FAKE_SCREEN"; }

# send-keys
reset
FAKE_ON_SEND="$REC" tmux send-keys -t %1 C-s
ck send-keys-args "send-keys|-t|%1|C-s buf=unset content=" "$(cat "$REC_FILE")" "send-keys runs the script with the subcommand and its arguments"

reset
FAKE_ON_SEND="printf 'after\n' > '$FAKE_SCREEN'" tmux send-keys -t %1 C-s
ck send-keys-screen "after" "$(tmux capture-pane -p -t %1)" "a script run by send-keys changes what the next capture-pane prints"

# load-buffer: a file, a named buffer, stdin
reset
printf 'line1\nline2\n' > "$T/in"
FAKE_ON_SEND="$REC" tmux load-buffer -b mybuf "$T/in"
ck load-buffer-file "load-buffer|-b|mybuf|$T/in buf=mybuf content=line1
line2" "$(cat "$REC_FILE")" "load-buffer hands the script the buffer name and the file's content"

reset
printf 'from stdin\n' | FAKE_ON_SEND="$REC" tmux load-buffer -b sb -
ck load-buffer-stdin "load-buffer|-b|sb|- buf=sb content=from stdin" "$(cat "$REC_FILE")" "load-buffer - reads the content from stdin"

reset
FAKE_ON_SEND="$REC" tmux load-buffer "$T/in"
ck load-buffer-default "load-buffer|$T/in buf= content=line1
line2" "$(cat "$REC_FILE")" "load-buffer without -b gives an empty buffer name"

# paste-buffer sees what load-buffer loaded under the same name
reset
tmux load-buffer -b a "$T/in"
printf 'other\n' | tmux load-buffer -b b -
FAKE_ON_SEND="$REC" tmux paste-buffer -b a -t %1
ck paste-buffer "paste-buffer|-b|a|-t|%1 buf=a content=line1
line2" "$(cat "$REC_FILE")" "paste-buffer hands the script the loaded content of that buffer"

reset
tmux load-buffer "$T/in"
FAKE_ON_SEND="printf 'pasted\n' >> '$FAKE_SCREEN'" tmux paste-buffer -t %1
ck paste-buffer-screen "before
pasted" "$(tmux capture-pane -p -t %1)" "a script run by paste-buffer changes the screen"

# the content reaches the script byte for byte: trailing newlines, blank lines, no newline at all
reset
printf 'a\n\nb  \n\n\n' > "$T/nl"
FAKE_ON_SEND="$REC" tmux load-buffer -b x "$T/nl"
cmp -s "$T/nl" "$REC_FILE.bytes" && pass bytes-trailing-newlines "content with trailing newlines arrives byte-exact" || bad bytes-trailing-newlines "content with trailing newlines arrives byte-exact" "bytes differ"
printf 'no newline at the end' | FAKE_ON_SEND="$REC" tmux load-buffer -b y -
printf 'no newline at the end' | cmp -s - "$REC_FILE.bytes" && pass bytes-no-newline "content without a final newline arrives byte-exact" || bad bytes-no-newline "content without a final newline arrives byte-exact" "bytes differ"
FAKE_ON_SEND="$REC" tmux paste-buffer -b x -t %1
cmp -s "$T/nl" "$REC_FILE.bytes" && pass bytes-paste "paste-buffer hands over the same bytes" || bad bytes-paste "paste-buffer hands over the same bytes" "bytes differ"

# like real tmux: pasting a buffer that was never loaded, or loading a missing file, fails
reset
tmux paste-buffer -b nope -t %1 2>"$T/err"; rc=$?
ck paste-unknown-rc "1" "$rc" "paste-buffer of a never-loaded buffer fails"
[ -s "$T/err" ] && pass paste-unknown-err "paste-buffer of a never-loaded buffer says why on stderr" || bad paste-unknown-err "paste-buffer of a never-loaded buffer says why on stderr" "stderr empty"
FAKE_ON_SEND="$REC" tmux paste-buffer -b nope -t %1 2>/dev/null
ck paste-unknown-noscript "" "$(cat "$REC_FILE")" "the script is not run for a paste that fails"
tmux load-buffer -b z "$T/missing" 2>"$T/err"; rc=$?
ck load-missing-rc "1" "$rc" "load-buffer of a missing file fails"
[ -s "$T/err" ] && pass load-missing-err "load-buffer of a missing file says why on stderr" || bad load-missing-err "load-buffer of a missing file says why on stderr" "stderr empty"
[ -e "$FAKE_BUFFER_DIR/z" ] && bad load-missing-nobuf "a failed load-buffer leaves no buffer" "buffer z exists" || pass load-missing-nobuf "a failed load-buffer leaves no buffer"

# paste-buffer -d deletes that buffer once pasted (after the script saw it), and only that one (#99)
reset
tmux load-buffer -b mine "$T/in"
tmux load-buffer -b sc "$T/in"
FAKE_ON_SEND="$REC" tmux paste-buffer -p -d -b sc -t %1
ck paste-delete-script "paste-buffer|-p|-d|-b|sc|-t|%1 buf=sc content=line1
line2" "$(cat "$REC_FILE")" "paste-buffer -d still hands the script the content"
ck paste-delete-gone "gone kept" "$([ -e "$FAKE_BUFFER_DIR/sc" ] && echo kept || echo gone) $([ -e "$FAKE_BUFFER_DIR/mine" ] && echo kept || echo gone)" "paste-buffer -d deletes the pasted buffer, the user's own stays"
tmux paste-buffer -b mine -t %1
ck paste-nodelete-kept "kept" "$([ -e "$FAKE_BUFFER_DIR/mine" ] && echo kept || echo gone)" "paste-buffer without -d keeps the buffer"

# a failing script does not change the answer: its exit status is ignored for all three
reset
FAKE_ON_SEND='exit 7' tmux send-keys -t %1 C-s; rc1=$?
FAKE_ON_SEND='exit 7' tmux load-buffer -b a "$T/in"; rc2=$?
FAKE_ON_SEND='exit 7' tmux paste-buffer -b a -t %1; rc3=$?
ck script-status-ignored "0 0 0" "$rc1 $rc2 $rc3" "the script's exit status is ignored"

# load-buffer content is not lost when the script is not set
reset
tmux load-buffer -b a "$T/in"
ck buffer-kept "line1
line2" "$(cat "$FAKE_BUFFER_DIR/a")" "load-buffer keeps the content in FAKE_BUFFER_DIR even with no script"

# other subcommands do not run the script
reset
FAKE_ON_SEND="$REC" tmux capture-pane -p -t %1 >/dev/null
FAKE_ON_SEND="$REC" tmux display-message -p -t %1 x >/dev/null
ck other-cmds "" "$(cat "$REC_FILE")" "capture-pane and display-message do not run the script"

# unset: exactly as before
reset
unset FAKE_ON_SEND FAKE_BUFFER_DIR
mkdir "$T/cwd"; cd "$T/cwd"
tmux send-keys -t %1 C-s; rc1=$?
printf 'x\n' | tmux load-buffer -b a -; rc2=$?
tmux paste-buffer -b a -t %1; rc3=$?
ck unset-rc "0 0 0" "$rc1 $rc2 $rc3" "with no script every send/buffer command still exits 0"
ck unset-log "tmux send-keys -t %1 C-s
tmux load-buffer -b a -
tmux paste-buffer -b a -t %1" "$(cat "$FAKE_LOG")" "with no script they are only logged"
# the fake has no other place to put a buffer than $FAKE_BUFFER_DIR, so also look for stray files
ck unset-nofiles "" "$(find "$T/cwd" "$T/buffers" -type f)" "with no script nothing is written anywhere"
cd "$TESTS_DIR"

# the script set but no place for buffers: fail loudly, never silently skip
reset
FAKE_ON_SEND="$REC" tmux load-buffer -b a "$T/in" 2>/dev/null; rc=$?
ck no-bufdir "1" "$rc" "load-buffer with a script but no FAKE_BUFFER_DIR fails"
# FAKE_FAIL_CR: a lone CR fails (and runs no script) while the counter file is above 0; other keys go through
reset; echo 1 > "$T/crs"
FAKE_FAIL_CR="$T/crs" FAKE_ON_SEND="$REC" tmux send-keys -l -t %1 hi; r1=$?
FAKE_FAIL_CR="$T/crs" FAKE_ON_SEND="$REC" tmux send-keys -l -t %1 $'\r'; r2=$?
FAKE_FAIL_CR="$T/crs" FAKE_ON_SEND="$REC" tmux send-keys -l -t %1 $'\r'; r3=$?
ck fail-cr-count "0 1 0|0|2" "$r1 $r2 $r3|$(cat "$T/crs")|$(wc -l < "$REC_FILE")" "with 1 in the file: text goes through, the first CR fails without the script, the second goes through"
reset
FAKE_FAIL_LIT=hi FAKE_ON_SEND="$REC" tmux send-keys -l -t %1 hi; r1=$?
FAKE_FAIL_LIT=hi FAKE_ON_SEND="$REC" tmux send-keys -l -t %1 ho; r2=$?
ck fail-lit "1 0|1" "$r1 $r2|$(wc -l < "$REC_FILE")" "FAKE_FAIL_LIT=hi: typing exactly hi fails without the script, typing ho goes through"
reset
FAKE_FAIL_LIT=$'hi\nho' FAKE_ON_SEND="$REC" tmux send-keys -l -t %1 ho; r1=$?
ck fail-lit-lines "1|0" "$r1|$(wc -l < "$REC_FILE")" "FAKE_FAIL_LIT with two lines: typing the second one fails too"
exit $fail
