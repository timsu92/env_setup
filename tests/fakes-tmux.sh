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
# argv joined with '|', then the buffer name and the content file's bytes
REC='printf "%s buf=%s content=%s\n" "$(IFS="|"; echo "$*")" "${FAKE_SEND_BUFFER-unset}" "$( [ -n "${FAKE_SEND_CONTENT_FILE:-}" ] && cat "$FAKE_SEND_CONTENT_FILE")" >> "$REC_FILE"'
export REC_FILE="$T/rec"
reset() { : > "$REC_FILE"; : > "$FAKE_LOG"; rm -f "$T"/buffers/*; printf 'before\n' > "$FAKE_SCREEN"; }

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
FAKE_ON_SEND="printf 'pasted\n' >> '$FAKE_SCREEN'" tmux paste-buffer -t %1
ck paste-buffer-screen "before
pasted" "$(tmux capture-pane -p -t %1)" "a script run by paste-buffer changes the screen"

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
tmux send-keys -t %1 C-s; rc1=$?
printf 'x\n' | tmux load-buffer -b a -; rc2=$?
tmux paste-buffer -b a -t %1; rc3=$?
ck unset-rc "0 0 0" "$rc1 $rc2 $rc3" "with no script every send/buffer command still exits 0"
ck unset-log "tmux send-keys -t %1 C-s
tmux load-buffer -b a -
tmux paste-buffer -b a -t %1" "$(cat "$FAKE_LOG")" "with no script they are only logged"
ck unset-screen "before" "$(tmux capture-pane -p -t %1)" "with no script the screen is untouched"
[ -z "$(ls "$T/buffers")" ] && pass unset-nobuf "with no script nothing is stored" || bad unset-nobuf "with no script nothing is stored" "buffers written"

# the script set but no place for buffers: fail loudly, never silently skip
reset
FAKE_ON_SEND="$REC" tmux load-buffer -b a "$T/in" 2>/dev/null; rc=$?
ck no-bufdir "1" "$rc" "load-buffer with a script but no FAKE_BUFFER_DIR fails"
exit $fail
