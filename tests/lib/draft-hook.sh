# Sourced by the draft tests (#96): the hook layout of smart-compact-forced.sh's
# tests (a stub helper, send, keys) plus the box model of cc-box.sh. Sets T, SDIR,
# the fakes' environment and the helpers below; the caller ends with `exit $fail`.
source "$(dirname "${BASH_SOURCE[0]}")/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
source "$TESTS_DIR/lib/peer-prompts.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
env -i sleep 3600 & CLEAN_PID=$!
export SC_CLAUDE_PID=$CLEAN_PID FAKE_PANE_PID=$$
# (only the test itself: a `cmd &` killed before its exec is still a copy of this shell, and runs this trap)
trap '[ "$BASHPID" = "$$" ] || exit; kill "$CLEAN_PID" 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
export FAKE_LOG="$T/fake.log" SMART_COMPACT_BOX_POLL_SEC=0.1 SMART_COMPACT_RESTORE_GIVEUP_SEC=5
mkdir -p "$T/hooks"
cp "$SRC/common-helpers.sh" "$SRC"/smart-compact-*.sh "$T/"
cp "$SRC/hooks/smart-compact.sh" "$SRC/hooks/smart-compact-planned.sh" "$SRC/hooks/smart-compact-forced.sh" "$T/hooks/"
chmod +x "$T"/hooks/*.sh
# The stub helper answers a gate call with the first line of $STUB_SEQ ("ok" once
# empty); `accounts` shows account 2 active once `cswap switch 2` is logged.
cat > "$T/hwap-helper.sh" <<'STUB'
#!/usr/bin/env bash
printf 'helper %s\n' "$*" >> "$FAKE_LOG"
if [ "${1:-}" = accounts ]; then
  if grep -q '^cswap switch 2' "$FAKE_LOG"; then a1=0 a2=1; else a1=1 a2=0; fi
  printf '1 k1 %s 1 0 0 0 0 - -\n2 k2 %s 1 0 0 0 0 - -\n' "$a1" "$a2"; exit 0
fi
# STUB_PLANNED: the answer to the `planned` query (else "ok", which planned mode does not act on)
if [ "${1:-}" = planned ] && [ -n "${STUB_PLANNED:-}" ]; then printf '%s' "$STUB_PLANNED"; exit 0; fi
if { [ -z "${1:-}" ] || [ "$1" = --exclude ]; } && [ -s "$STUB_SEQ" ]; then
  head -n1 "$STUB_SEQ"; sed -i 1d "$STUB_SEQ"
else
  printf 'ok'
fi
STUB
chmod +x "$T/hwap-helper.sh"
export STUB_SEQ="$T/seq"
seq_set() { printf '%s\n' "$@" > "$STUB_SEQ"; }
TP="$T/projects/-tmp-proj/sess1.jsonl"
SDIR="$SC_TMP_BASE/-tmp-proj/sess1"
L() { bash -c '. "$1"; n="$2"; printf %s "${!n}"' _ "$T/hooks/smart-compact-forced.sh" "$1"; }
COMPACT="$(L SMART_COMPACT_FORCED_COMPACT_TEXT)" REASON="$(L SMART_COMPACT_BLOCK_REASON)" STOP="$(L SMART_COMPACT_STOP_TEXT)"
reset() { rm -rf "$SDIR"; mkdir -p "$SDIR"; : > "$FAKE_LOG"; : > "$STUB_SEQ"; rm -f "$SC_TMP_BASE/smart-compact-round"; }
hw() { sed -n "s/^$1=//p" "$SDIR/smart-compact-state" 2>/dev/null | tail -n1; }
hw_state() {  # key=value...: a forced phase (kind=forced)
  mkdir -p "$SDIR"; { printf 'phase_at=%s\nkind=forced\n' "$(date +%s)"; printf '%s\n' "$@"; } > "$SDIR/smart-compact-state"
}
# send_as_claude <event> [jq --arg pairs]: like send, but with no SC_CLAUDE_PID: the hook runs as the child
# of a stand-in process named claude ($CLAUDE_PID), which outlives the hook until the test kills it
# (claude_gone), so the hook finds claude the way it does for real (__proc_claude_pid walks up from itself).
mkdir -p "$T/cbin"
printf '#!/bin/bash\n"$1" < "$2" > "$3" 2> "$4"; echo $? > "$5"\nsleep 60 & wait\n' > "$T/cbin/claude"
chmod +x "$T/cbin/claude"
send_as_claude() {
  local ev="$1" i; shift
  jq -n --arg ev "$ev" --arg tp "$TP" "$@" \
    '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: $ev} + ($ARGS.named | del(.ev, .tp))' > "$T/in"
  rm -f "$T/claude-rc"
  (unset SC_CLAUDE_PID; exec "$T/cbin/claude" "$T/hooks/smart-compact.sh" "$T/in" "$T/out" "$T/err" "$T/claude-rc") & CLAUDE_PID=$!
  for ((i = 0; i < 200; i++)); do [ -s "$T/claude-rc" ] && break; sleep 0.05; done
  RC="$(cat "$T/claude-rc" 2>/dev/null)"
}
claude_gone() { kill "$CLAUDE_PID" 2>/dev/null; wait "$CLAUDE_PID" 2>/dev/null; }
send() {
  local ev="$1"; shift
  jq -n --arg ev "$ev" --arg tp "$TP" "$@" \
    '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: $ev} + ($ARGS.named | del(.ev, .tp))' \
    | "$T/hooks/smart-compact.sh" >"$T/out" 2>"$T/err"
  RC=$?
}
# (a row whose box model never started a prompt's hook fails whatever it compares: that prompt was never decided. Only
# a violations file written since the last ck counts, so a row that does not drive the model never sees another row's)
ck() {
  local v=''
  if [ -n "${CC:-}" ] && [ "$CC/violations" -nt "$T/ck-stamp" ]; then
    v="$(grep -s 'the stand-in claude did not start' "$CC/violations" | head -n 1)"
  fi
  : > "$T/ck-stamp"
  if [ -n "$v" ]; then bad "$1" "$(printf '%q' "$2")" "$v"; return; fi
  if [ "$2" = "$3" ]; then pass "$1" "$(printf '%q' "$2")"; return; fi
  # (a failing row that ran a restore follower also shows its last notes, so a failure seen once can be told apart)
  bad "$1" "$(printf '%q' "$2")" "got $(printf '%q' "$3")$([ -s "${RLOG:-}" ] && printf ' | follower: %s' "$(tail -n 4 "$RLOG" | tr '\n' ' ')")"
}
out() { cat "$T/out"; }
# keys: what the hook sent, one line each: C-s, C-u…, a typed text or <CR>
keys() {
  grep ' send-keys ' "$FAKE_LOG" 2>/dev/null | sed -e 's/^tmux -S [^ ]* send-keys -l -t %3 //' -e 's/^tmux -S [^ ]* send-keys -t %3 //' \
    -e "s|^/compact $COMPACT\$|/compact|" | sed "s/\r/<CR>/"
}
switched() { grep '^cswap switch' "$FAKE_LOG" 2>/dev/null; }
# pastes: how many bracketed pastes the hook sent (#99)
pastes() { grep -c ' paste-buffer -p -d -b smart-compact-paste-' "$FAKE_LOG" 2>/dev/null; }
draft_file() { cat "$SDIR/smart-compact-draft" 2>/dev/null || echo '<none>'; }
export TMUX="$T/sock,1,0" TMUX_PANE=%3
source "$TESTS_DIR/lib/cc-box.sh"
NL=$'\n'
