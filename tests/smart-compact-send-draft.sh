#!/usr/bin/env bash
# Tests for sending the draft when the stash is taken (#133, spec F): the entry hook blocks the first
# prompt after the mark, and the forced flow's seven steps against the box model (tests/lib/cc-box.sh),
# whose submitted prompts run the real entry hook in the background. Usage: smart-compact-send-draft.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/draft-hook.sh"
# (long enough that it never ends a row that is not about it, however slow the machine)
export SMART_COMPACT_SEND_WAIT_SEC=60
MARK="$SDIR/smart-compact-send-mark" TAKEN="$SDIR/smart-compact-send-taken" RELEASE="$SDIR/smart-compact-send-release"
DREASON="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_DRAFT_BLOCK_REASON"' _ "$T/smart-compact-common.sh")"
BLOCK="{\"decision\":\"block\",\"reason\":\"$DREASON\"}"
pstart() { local s; read -r s < "/proc/$1/stat"; s="${s##*) }"; set -- $s; printf '%s' "${20}"; }
# mark [<pid>] [<age>]: a mark of a control process (default: one that stays alive), <age> seconds old
mark() { local p="${1:-$CLEAN_PID}"; mkdir -p "$SDIR"; printf '%s %s %s\n' "$p" "$(pstart "$p")" "$(( $(date +%s) - ${2:-0} ))" > "$MARK"; }
# send_bg <event> [jq args]: send in the background (HOOK_PID); hook_done waits for it to end, hook_took for it to take
# the mark, both up to 30 s (well under the 60 s of the hook's own wait, so a hook that waits that out is told apart)
send_bg() {
  local ev="$1"; shift
  jq -n --arg ev "$ev" --arg tp "$TP" "$@" \
    '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: $ev} + ($ARGS.named | del(.ev, .tp))' > "$T/in"
  "$T/hooks/smart-compact.sh" < "$T/in" > "$T/out" 2> "$T/err" & HOOK_PID=$!
}
hook_took() { local i; for ((i = 0; i < 600; i++)); do [ -e "$TAKEN" ] && return 0; sleep 0.05; done; return 1; }
hook_done() { local i; for ((i = 0; i < 600; i++)); do kill -0 "$HOOK_PID" 2>/dev/null || { wait "$HOOK_PID"; return 0; }; sleep 0.05; done; return 1; }
alive() { kill -0 "$HOOK_PID" 2>/dev/null && echo alive || echo ended; }
backups() { ls "$SDIR"/smart-compact-draft-sent.*.json 2>/dev/null; }

# ---- a clock the test moves ----
# For the rows about a wait that runs out: with $T/clock first on PATH, `date +%s` stands still until `tick` moves it, so
# the time runs out at the step the row names and not before it on a slow machine. EPOCHREALTIME runs on.
# clock_start: the clock stands at the real time. tick <s> [<max>]: moves it <s> seconds, at most <max> past the start.
# clock_run: it runs again, on from where it stands.
mkdir -p "$T/clock"; export CLOCK="$T/clock/now"
cat > "$T/clock/date" <<'EOF'
#!/bin/bash
[ "$*" = +%s ] || exec /bin/date "$@"
if [ -e "$CLOCK.ahead" ]; then echo $(( $(/bin/date +%s) + $(cat "$CLOCK.ahead") )); else cat "$CLOCK"; fi
EOF
cat > "$T/clock/tick" <<'EOF'
now=$(( $(cat "$CLOCK") + $1 )) max=$(( $(cat "$CLOCK.start") + ${2:-3600} ))
[ "$now" -le "$max" ] || now=$max
echo "$now" > "$CLOCK.tmp"; mv -f "$CLOCK.tmp" "$CLOCK"
EOF
chmod +x "$T/clock/date"
clock_start() { rm -f "$CLOCK.ahead"; /bin/date +%s > "$CLOCK"; cp "$CLOCK" "$CLOCK.start"; }
clock_run() { echo $(( $(cat "$CLOCK") - $(/bin/date +%s) )) > "$CLOCK.tmp"; mv -f "$CLOCK.tmp" "$CLOCK.ahead"; }

# a background process killed before its exec does not run this test's EXIT trap, which would take $T away
for i in 1 2 3 4 5; do sleep 30 & kill "$!"; wait "$!" 2>/dev/null; done
ck killed-before-exec-keeps-files "kept" "$([ -d "$T/hooks" ] && echo kept || echo gone)"

# ---- the hook side ----
# the first prompt after the mark: taken, held until released, then blocked; neither flow sees it
reset; hw_state phase=queued; mark
send_bg UserPromptSubmit --arg prompt 'draft text'
hook_took
ck hook-first-after-mark-waits "alive|no mark|taken" "$(alive)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -e "$TAKEN" ] && echo taken || echo none)"
cp "$TAKEN" "$RELEASE"
hook_done
ck hook-first-after-mark-blocks "$BLOCK" "$(out)"
ck hook-first-after-mark-cleans "none|none|0|queued" "$([ -e "$TAKEN" ] && echo taken || echo none)|$([ -e "$RELEASE" ] && echo release || echo none)|$(a=$(hw ahead); echo "${a:-0}")|$(hw phase)"
ck hook-first-after-mark-no-turn "" "$(cat "$SDIR/turn_start" 2>/dev/null)"
f="$(backups)"
ck hook-backup-written "600|draft text|sess1" "$(stat -c %a "$f" 2>/dev/null)|$(jq -r .prompt "$f" 2>/dev/null)|$(jq -r .session_id "$f" 2>/dev/null)"

# the backup keeps the attachments (image paths) of the payload as it came
reset; hw_state phase=queued; mark; touch "$RELEASE"; cp "$MARK" "$RELEASE"
send_bg UserPromptSubmit --arg prompt 'look [Image #1]' --argjson attachments '[{"type":"image","media_type":"image/png","file_path":"/x/image-1.png"}]'
hook_done
ck hook-backup-attachments "$BLOCK|/x/image-1.png" "$(out)|$(jq -r '.attachments[0].file_path' "$(backups)" 2>/dev/null)"

# a hand-back is let through to the flows and leaves the mark for the draft
reset; hw_state phase=queued; mark
send UserPromptSubmit --arg prompt '<task-notification> bg done </task-notification>'
ck hook-handback-passes-keeps-mark "out=|mark|none" "out=$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -n "$(backups)" ] && echo backup || echo none)"
send UserPromptSubmit --arg prompt '<agent-message from="x">hi</agent-message>'
ck hook-agent-message-passes-keeps-mark "out=|mark" "out=$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)"
send UserPromptSubmit --arg prompt "$PEER_MESSAGE"
ck hook-peer-message-passes-keeps-mark "out=|mark|none" "out=$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -n "$(backups)" ] && echo backup || echo none)"

# once the mark is taken, the next prompt goes to the flows by their rules (queued: passes, ahead=1)
reset; hw_state phase=queued; mark; cp "$MARK" "$RELEASE"
send UserPromptSubmit --arg prompt 'the draft'
send UserPromptSubmit --arg prompt 'the user typed this'
ck hook-second-prompt-normal "out=|1|1" "out=$(out)|$(hw ahead)|$(ls "$SDIR"/smart-compact-draft-sent.*.json | wc -l)"

# no release: blocked after SMART_COMPACT_SEND_WAIT_SEC (here 1) all the same
# (the mark dated ahead, so a second that ticks over is not taken for a stale mark at this short wait)
reset; hw_state phase=queued; mark "$CLEAN_PID" -5
s0=$(date +%s)
SMART_COMPACT_SEND_WAIT_SEC=1 send_bg UserPromptSubmit --arg prompt 'draft text'
hook_done
ck hook-timeout-blocks "$BLOCK|none|yes" "$(out)|$([ -e "$TAKEN" ] && echo taken || echo none)|$([ $(( $(date +%s) - s0 )) -le 3 ] && echo yes || echo no)"

# the control process is gone: blocked at once, not after the wait
sleep 30 & dead=$!; reset; hw_state phase=queued; mark "$dead"; kill "$dead"; wait "$dead" 2>/dev/null
SMART_COMPACT_SEND_WAIT_SEC=60 send_bg UserPromptSubmit --arg prompt 'draft text'
ck hook-control-gone-blocks "ended|$BLOCK" "$(hook_done && echo ended || echo alive)|$(out)"

# the control gave up and released before this hook started: blocked at once
reset; hw_state phase=queued; mark; cp "$MARK" "$RELEASE"
SMART_COMPACT_SEND_WAIT_SEC=60 send_bg UserPromptSubmit --arg prompt 'draft text'
ck hook-release-before-take "ended|$BLOCK" "$(hook_done && echo ended || echo alive)|$(out)"

# a mark older than the wait, with no release and its control process gone, is stale: removed, the prompt goes to
# the flows (here standby: passes)
sleep 30 & dead=$!; reset; mark "$dead" 130; kill "$dead"; wait "$dead" 2>/dev/null
send UserPromptSubmit --arg prompt 'much later'
ck hook-stale-mark-ignored "out=|no mark|none" "out=$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -n "$(backups)" ] && echo backup || echo none)"

# the control pressed Enter on the draft (entered) and was killed before its release, and the draft's hook comes only
# past the wait: blocked all the same, never sent, with the backup kept and a line in the restore log
sleep 30 & dead=$!; reset; mark "$dead" 130; cp "$MARK" "$SDIR/smart-compact-send-entered"; kill "$dead"; wait "$dead" 2>/dev/null
send UserPromptSubmit --arg prompt 'draft text'
ck hook-stale-mark-entered-blocks "$BLOCK|no mark|none|draft text|1" "$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -e "$SDIR/smart-compact-send-entered" ] && echo entered || echo none)|$(jq -r .prompt "$(backups)" 2>/dev/null)|$(grep -c 'control process gone' "$SDIR/smart-compact-restore.log" 2>/dev/null)"
# an Enter older than SMART_COMPACT_SEND_RELEASE_TTL_SEC holds no more than a release that old: cleared, the prompt passes
sleep 30 & dead=$!; reset; mark "$dead" 2000; cp "$MARK" "$SDIR/smart-compact-send-entered"; touch -d '-11 minutes' "$SDIR/smart-compact-send-entered"; kill "$dead"; wait "$dead" 2>/dev/null
send UserPromptSubmit --arg prompt 'hours later'
ck hook-old-entered-cleared "out=|no mark|none" "out=$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -e "$SDIR/smart-compact-send-entered" ] && echo entered || echo none)"

# the control gave up at the end of its wait (released) and the draft's hook comes only after it, past the wait (a
# hook of another prompt ran before it): blocked all the same, never sent
sleep 30 & dead=$!; reset; mark "$dead" 130; cp "$MARK" "$RELEASE"; kill "$dead"; wait "$dead" 2>/dev/null
send UserPromptSubmit --arg prompt 'draft text'
ck hook-stale-mark-released-blocks "$BLOCK|no mark|none" "$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -e "$RELEASE" ] && echo release || echo none)"

# past the wait but the control process still runs and has not released: it is about to, so the prompt is taken
reset; hw_state phase=queued; mark "$CLEAN_PID" 130
send_bg UserPromptSubmit --arg prompt 'draft text'
hook_took
ck hook-late-mark-control-alive-taken "alive|taken" "$(alive)|$([ -e "$TAKEN" ] && echo taken || echo none)"
cp "$TAKEN" "$RELEASE"; hook_done
ck hook-late-mark-control-alive-blocks "$BLOCK" "$(out)"

# Esc while the hook holds the draft: Claude Code ends the hook (TERM) and submits the same prompt again, so the mark
# goes back and that second submit is the draft too: blocked as well, never handed to the flows
reset; hw_state phase=queued; mark
send_bg UserPromptSubmit --arg prompt 'draft text'
hook_took; kill -TERM "$HOOK_PID"; hook_done
ck hook-term-rearms-mark "$BLOCK|mark|none" "$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -e "$TAKEN" ] && echo taken || echo none)"
cp "$MARK" "$RELEASE"
send UserPromptSubmit --arg prompt 'draft text'
ck hook-term-resubmit-blocked "$BLOCK|0" "$(out)|$(a=$(hw ahead); echo "${a:-0}")"
# (#146 round 9) Esc ends the control process a moment before this hook (Claude Code cancels the PreToolUse hook first,
# 7 ms apart in the e2e debug log): the hook sees the control gone before its own TERM, and that TERM still puts the
# mark back, so the same prompt submitted again is the draft too
sleep 30 & ctl=$!
reset; hw_state phase=queued; mark "$ctl"
SMART_COMPACT_SEND_TERM_GRACE_SEC=30 send_bg UserPromptSubmit --arg prompt 'draft text'
hook_took; kill "$ctl"; wait "$ctl" 2>/dev/null; sleep 0.15; kill -TERM "$HOOK_PID"; hook_done
ck hook-control-gone-then-term-rearms "$BLOCK|mark|none" "$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -e "$TAKEN" ] && echo taken || echo none)"
# the control gone with no TERM after it (it was killed alone): blocked once the grace is over, and no mark is left
sleep 30 & ctl=$!
reset; hw_state phase=queued; mark "$ctl"
send_bg UserPromptSubmit --arg prompt 'draft text'
hook_took; kill "$ctl"; wait "$ctl" 2>/dev/null; hook_done
ck hook-control-gone-alone "$BLOCK|no mark|none" "$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -e "$TAKEN" ] && echo taken || echo none)"
# (#146 round 10) TERM while the hook sleeps between two looks: the mark is back at once, not when the sleep ends (a long
# poll here makes the difference plain)
reset; hw_state phase=queued; mark
SMART_COMPACT_SEND_POLL_SEC=30 send_bg UserPromptSubmit --arg prompt 'draft text'
hook_took; sleep 0.5
ck hook-term-in-sleep-took-mark "no mark|taken" "$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -e "$TAKEN" ] && echo taken || echo none)"
kill -TERM "$HOOK_PID"; for ((i = 0; i < 200; i++)); do [ -e "$MARK" ] && break; sleep 0.05; done
ck hook-term-in-sleep-rearms-at-once "mark" "$([ -e "$MARK" ] && echo mark || echo no mark)"
hook_done

# a release of another mark is not this one's
reset; hw_state phase=queued; mark "$CLEAN_PID" -5; echo "1 2 3" > "$RELEASE"
send_bg UserPromptSubmit --arg prompt 'draft text'
hook_took; sleep 0.5
ck hook-foreign-release-ignored "alive" "$(alive)"
cp "$TAKEN" "$RELEASE"; hook_done

# (fix1 round 2) the release: the Enter note goes only once the release is out; a release that cannot be written
# returns 1 and leaves the note for a late hook of the draft
mkdir -p "$T/badmv"; printf '#!/bin/bash\ncase "${*: -1}" in *smart-compact-send-release) exit 1 ;; esac\nexec /bin/mv "$@"\n' > "$T/badmv/mv"; chmod +x "$T/badmv/mv"
# rel_try: __send_release of a send whose Enter note is there, its rc, then the release and the note left
rel_try() { reset; bash -c '. "$1"; SEND_DIR="$2" SEND_TOK="7 8 9"; __send_draft_files "$SEND_DIR"; echo "$SEND_TOK" > "$SEND_ENTERED"
  __send_release; printf "rc=%s" "$?"' _ "$T/smart-compact-common.sh" "$SDIR" > "$T/rel.out"
  printf ' release=%s entered=%s' "$(cat "$RELEASE" 2>/dev/null)" "$(cat "$SDIR/smart-compact-send-entered" 2>/dev/null)" >> "$T/rel.out"; }
rel_try
ck send-release-drops-enter-note "rc=0 release=7 8 9 entered=" "$(cat "$T/rel.out")"
OLDPATH="$PATH"; PATH="$T/badmv:$PATH"; rel_try; PATH="$OLDPATH"
ck send-release-fails-keeps-enter-note "rc=1 release= entered=7 8 9" "$(cat "$T/rel.out")"

# ---- the control side: the forced flow under a stash hint (spec F's seven steps) ----
HINT='  draft stashed · ctrl+s to restore'
# sd <draft rows...>: the draft in the box, the user's own stash in the slot (hint shown), the entry hook behind
# every submitted prompt, a turn running (unset IDLE=1 for an idle one), the helper says switch
sd() { reset; cc_reset "$@"; echo "$HINT" > "$CC/hint"; echo 'my own stash' > "$CC/stash"; [ "${IDLE:-0}" = 1 ] || : > "$CC/busy"
  cc_hook "$T/hooks/smart-compact.sh" "$TP"; cc_draw; seq_set "switch 2"; }
k1() { keys | paste -sd' '; }
# stop_follower: the follower a row left waiting for the box, so it touches no later row's box
stop_follower() {
  local p; p="$(hw box_wait_pid)"
  if [ "${p:-0}" -gt 0 ] 2>/dev/null; then
    python3 "$TESTS_DIR/lib/wait-processes.py" --terminate "$p" || exit 1
  fi
  rm -f "$CC/hook" "$CC/on-capture"
}
sd 'fix the bug'
send PreToolUse --arg tool_name Bash; cc_settle
ck send-busy-single-keys "<CR> /compact <CR> C-s" "$(k1)"
ck send-busy-single-box "box=fix the bug stash=my own stash sent= phase=queued" "box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent) phase=$(hw phase)"
ck send-busy-single-out "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"additionalContext\":\"$STOP\"}}|mode=send${NL}readable=0|" "$(out)|$(draft_file)|$(switched)"
ck send-busy-single-files "none|none|none|0" "$([ -e "$MARK" ] && echo mark || echo none)|$([ -e "$TAKEN" ] && echo taken || echo none)|$([ -e "$RELEASE" ] && echo release || echo none)|$(a=$(hw box_wait_pid); echo "${a:-0}")"
ck send-busy-single-submitted "fix the bug|<CR>|/compact $COMPACT|<CR>" "$(paste -sd'|' "$CC/submitted")"

IDLE=1 sd 'fix the bug'
send PreToolUse --arg tool_name Bash; cc_settle
ck send-idle-single "keys=<CR> C-s /compact <CR> C-s box=fix the bug stash=my own stash sent=" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"

# started by a hand-back (UserPromptSubmit): Claude Code runs no other prompt's hook while this one runs, so the send
# is left to the follower, which presses nothing until this hook is over
IDLE=1 sd 'fix the bug'
send UserPromptSubmit --arg prompt '<task-notification> bg done </task-notification>'
ck send-handback-follower-out "{\"hookSpecificOutput\":{\"hookEventName\":\"UserPromptSubmit\",\"additionalContext\":\"$STOP\"}}|keys=|box_wait=yes" "$(out)|keys=$(k1)|box_wait=$([ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && echo yes || echo no)"
for ((i = 0; i < 300; i++)); do [ "$(hw box_wait_pid)" = 0 ] && break; sleep 0.1; done; cc_settle
ck send-handback-follower "keys=<CR> C-s /compact <CR> C-s box=fix the bug stash=my own stash sent= phase=queued" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent) phase=$(hw phase)"
IDLE=1 sd 'fix the bug'
send UserPromptSubmit --arg prompt "$PEER_MESSAGE"
ck send-peer-follower-out "{\"hookSpecificOutput\":{\"hookEventName\":\"UserPromptSubmit\",\"additionalContext\":\"$STOP\"}}|keys=" "$(out)|keys=$(k1)"
for ((i = 0; i < 300; i++)); do [ "$(hw box_wait_pid)" = 0 ] && break; sleep 0.1; done; cc_settle
ck send-peer-follower "keys=<CR> C-s /compact <CR> C-s box=fix the bug stash=my own stash sent= phase=queued" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent) phase=$(hw phase)"

sd 'line one' 'line two' 'line three'
send PreToolUse --arg tool_name Bash; cc_settle
ck send-busy-multiline "keys=<CR> /compact <CR> C-s box=line one|line two|line three stash=my own stash sent=" "keys=$(k1) box=$(cc_rows | paste -sd"|") stash=$(cc_stash) sent=$(cc_sent)"

# a placeholder in the draft is no reason to wait any more: it is sent like any draft
sd 'see [Pasted text #1 +5 lines] here'
send PreToolUse --arg tool_name Bash; cc_settle
ck send-busy-placeholder "keys=<CR> /compact <CR> C-s box=see [Pasted text #1 +5 lines] here stash=my own stash" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash)"

# the user's stash is the same text as the draft: the box never stops showing it, so the flow waits (paused) until
# the hook's wait is over; the hook blocks, nothing more is pressed, the start rolls back to a direct switch
IDLE=1 sd 'my own stash'; seq_set "switch 2" "switch 2" "switch 2"
SMART_COMPACT_SEND_WAIT_SEC=2 send PreToolUse --arg tool_name Bash; cc_settle
ck send-stash-equals-draft "keys=<CR> sent= switched=cswap switch 2 phase=standby" "keys=$(k1) sent=$(cc_sent) switched=$(switched) phase=$(hw phase)"
ck send-stash-equals-draft-box "my own stash|my own stash" "$(cc_rows | paste -sd'|')"

# (fix1 round 2) an earlier send's control pressed Enter on its draft and was killed, and that draft's hook has not taken
# the mark yet: no new send starts in this pane (nothing pressed, the mark and its Enter note left as they are), so the
# late hook cannot take a new send's mark and leave the new draft without one
# (a process that ended by itself: one killed before its exec would run this script's EXIT trap)
sh -c : & dead=$!; wait "$dead"
sd 'fix the bug'; printf '%s 1 %s\n' "$dead" "$(( $(date +%s) - 5 ))" > "$MARK"; cp "$MARK" "$SDIR/smart-compact-send-entered"; old="$(cat "$MARK")"
send PreToolUse --arg tool_name Bash; sleep 0.5
ck send-earlier-enter-pending-not-sent "keys= mark=$old entered=$old box=fix the bug" "keys=$(k1) mark=$(cat "$MARK" 2>/dev/null) entered=$(cat "$SDIR/smart-compact-send-entered" 2>/dev/null) box=$(cc_rows)"
stop_follower
# ... once that note is older than SMART_COMPACT_SEND_RELEASE_TTL_SEC it holds nothing back: the send goes as usual
sd 'fix the bug'; printf '%s 1 %s\n' "$dead" "$(( $(date +%s) - 2000 ))" > "$MARK"; cp "$MARK" "$SDIR/smart-compact-send-entered"; touch -d '-11 minutes' "$SDIR/smart-compact-send-entered"
send PreToolUse --arg tool_name Bash; cc_settle
ck send-old-enter-note-sends "<CR> /compact <CR> C-s|fix the bug|none" "$(k1)|$(cc_rows)|$([ -e "$SDIR/smart-compact-send-entered" ] && echo entered || echo none)"

# a draft that starts with / would run as a command: not sent, the box is left to the follower that waits for it
sd '/clear now'
send PreToolUse --arg tool_name Bash; sleep 0.5
ck send-slash-draft-not-sent "keys= box=/clear now box_wait=yes" "keys=$(k1) box=$(cc_rows) box_wait=$([ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && echo yes || echo no)"
stop_follower; reset

# follower_looked: waits until the box follower has captured the box 20 more times, so that what a row then finds not
# pressed it had the chance to press (a follower that sends presses its first key after its 6th capture)
captures() { grep -c ' capture-pane ' "$FAKE_LOG"; }
follower_looked() { local n i; n="$(captures)"; for ((i = 0; i < 600; i++)); do [ "$(captures)" -ge $((n + 20)) ] && return 0; sleep 0.05; done; return 1; }
# a draft that starts like a hand-back: the hook would let it through to the model, so it is not sent either
hb_not_sent() {  # <name> <row...>
  local name="$1"; shift
  sd "$@"
  send PreToolUse --arg tool_name Bash
  ck "$name" "looked=yes keys= box=$(IFS='|'; echo "$*") stash=my own stash sent= box_wait=yes mark=none" \
    "looked=$(follower_looked && echo yes || echo no) keys=$(k1) box=$(cc_rows | paste -sd'|') stash=$(cc_stash) sent=$(cc_sent) box_wait=$([ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && echo yes || echo no) mark=$([ -e "$MARK" ] && echo mark || echo none)"
  stop_follower; reset
}
for d in "${HANDBACK_DRAFTS[@]}"; do hb_not_sent "send-handback-draft-not-sent [${d:0:14}]" "$d"; done
# (a narrow pane wraps the opening: at a space, which the row then loses, or inside a word longer than the box)
hb_not_sent send-handback-draft-wrapped-not-sent '[Cross-session delivery' 'notice] why'
hb_not_sent send-handback-draft-broken-word-not-sent '<cross-session-mess' 'age from="x"> why'
# spaces or a newline before the opening are part of the prompt the hook gets, so it is no hand-back: sent and blocked
for d in "${HANDBACK_DRAFTS[@]}"; do
  sd "  $d"
  send PreToolUse --arg tool_name Bash; cc_settle
  ck "send-handback-draft-after-spaces [${d:0:14}]" "keys=<CR> /compact <CR> C-s box=  $d stash=my own stash sent=" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
  sd '' "$d"
  send PreToolUse --arg tool_name Bash; cc_settle
  ck "send-handback-draft-after-newline [${d:0:14}]" "keys=<CR> /compact <CR> C-s box=|$d stash=my own stash sent=" "keys=$(k1) box=$(cc_rows | paste -sd'|') stash=$(cc_stash) sent=$(cc_sent)"
done

# a dialog opens right after the draft went out: paused (box_wait_pid is the hook's, `smart-compact status` says the box
# is not understood: the row reads box_wait_pid), and once it is closed the flow goes on
sd 'fix the bug'
printf '%s\n' "grep -q '<CR>' '$CC/submitted' 2>/dev/null && [ ! -e '$CC/dlg-done' ] && { : > '$CC/dlg-done'; : > '$CC/dialog'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
send_bg PreToolUse --arg tool_name Bash
for ((i = 0; i < 300; i++)); do [ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && break; sleep 0.1; done
ck send-pause-box-wait "yes" "$([ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && echo yes || echo no)"
flock "$CC/lock" bash -c 'rm -f "$1/dialog"; bash "$2" draw' _ "$CC" "$T/cc.sh"
hook_done; cc_settle
ck send-pause-resumes "keys=<CR> /compact <CR> C-s box=fix the bug stash=my own stash box_wait=0" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) box_wait=$(a=$(hw box_wait_pid); echo "${a:-0}")"

# the hook's wait ends while the flow is paused: nothing is pressed after it, the draft comes back, direct switch
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"
printf '%s\n' "grep -q '<CR>' '$CC/submitted' 2>/dev/null && { : > '$CC/dialog'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
SMART_COMPACT_SEND_WAIT_SEC=2 send PreToolUse --arg tool_name Bash; cc_settle
rm -f "$CC/dialog" "$CC/on-capture"; bash "$T/cc.sh" draw
ck send-hook-timeout-no-keys "keys=<CR> box=fix the bug sent= switched=cswap switch 2" "keys=$(k1) box=$(cc_rows) sent=$(cc_sent) switched=$(switched)"

# ---- tmux's copy mode in the middle of the send (#147) ----
# copy mode right after the draft went out, the user moves the cursor for a while (past the hook's own 5 s), then stops:
# the wait is moved on while copy mode waits, so once idle (2 s) copy mode is left and the send goes on: /compact, no switch
COPYV='copy-mode|0|2|27|0||||'
# (QTICK: a second passes at each copy mode query while copy mode is on, up to 20 s)
QTICK="[ ! -e '$CC/copy-mode' ] || bash '$T/clock/tick' 1 20; true"
copy_queries() { grep -c 'display-message -p -t %3 #{pane_in_mode}|' "$FAKE_LOG"; }
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"
printf '%s\n' "grep -q '<CR>' '$CC/submitted' 2>/dev/null && [ ! -e '$CC/copied' ] && { : > '$CC/copied'; echo '$COPYV' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
cat > "$T/moveq" <<EOF
[ -e '$CC/copy-mode' ] || exit 0
n=\$(( \$(cat '$CC/mq' 2>/dev/null || echo 0) + 1 )); echo \$n > '$CC/mq'
case \$n in 2) v='copy-mode|0|3|27|0||||' ;; 4) v='copy-mode|0|3|26|0||||' ;; 6) v='copy-mode|0|3|26|1|3|26|3|26' ;; *) v='' ;; esac
[ -z "\$v" ] || { echo "\$v" > '$CC/copy-mode'; bash '$T/cc.sh' draw; }
bash '$T/clock/tick' 1 8
EOF
clock_start
PATH="$T/clock:$PATH" FAKE_ON_COPY_QUERY="bash '$T/moveq'; true" SMART_COMPACT_SEND_WAIT_SEC=5 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=2 send PreToolUse --arg tool_name Bash; cc_settle
ck send-copy-mode-extends "keys=<CR> -X cancel /compact <CR> C-s box=fix the bug stash=my own stash switched= phase=queued" \
  "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) switched=$(switched) phase=$(hw phase)"
ck send-copy-mode-extend-file "none" "$([ -e "$SDIR/smart-compact-send-extend" ] && echo left || echo none)"
# still in copy mode when SMART_COMPACT_SEND_COPY_MODE_MAX_SEC (7 s) is over: the send gives up, the draft comes back,
# and the flow waits for the box (a follower), no direct switch; once the user leaves copy mode it sends again
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"
printf '%s\n' "grep -q '<CR>' '$CC/submitted' 2>/dev/null && [ ! -e '$CC/copied' ] && { : > '$CC/copied'; echo '$COPYV' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
clock_start; PATH="$T/clock:$PATH" FAKE_ON_COPY_QUERY="$QTICK" SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=7 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 send PreToolUse --arg tool_name Bash
ck send-copy-mode-cap-waits "switched= phase=queued box_wait=yes" "switched=$(switched) phase=$(hw phase) box_wait=$([ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && echo yes || echo no)"
clock_run; rm -f "$CC/on-capture" "$CC/copy-mode"; bash "$T/cc.sh" draw
for ((i = 0; i < 300; i++)); do [ "$(hw box_wait_pid)" = 0 ] && break; sleep 0.2; done; cc_settle
ck send-copy-mode-cap-resends "compact=yes switched= box_wait=0" "compact=$(k1 | grep -q '/compact <CR>' && echo yes || echo no) switched=$(switched) box_wait=$(hw box_wait_pid)"
stop_follower

# (round 2, M2) copy mode after /compact is typed, before its Enter: the copy mode limit does not apply once the text is
# typed (stopping there would leave /compact in front of the draft that comes back), so the send waits for copy mode to
# be left (here once idle) and goes on: the Enter, no switch, the draft back alone
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"
printf '%s\n' "grep -q 'send-keys -l -t %3 /compact' '$FAKE_LOG' 2>/dev/null && [ ! -e '$CC/copied' ] && { : > '$CC/copied'; echo '$COPYV' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
clock_start; PATH="$T/clock:$PATH" FAKE_ON_COPY_QUERY="$QTICK" SMART_COMPACT_SEND_WAIT_SEC=5 SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=3 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=4 send PreToolUse --arg tool_name Bash; cc_settle
ck send-copy-mode-typed-waits "keys=<CR> /compact -X cancel <CR> C-s box=fix the bug switched= phase=queued" \
  "keys=$(k1) box=$(cc_rows) switched=$(switched) phase=$(hw phase)"

# (round 3, Codex P2-2) copy mode once /compact is in (the box left it) and the stash is being put back: the limit
# applies again, so the send ends at it (rc 4: the compact went in, nothing typed again), no endless wait, no switch
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"
printf '%s\n' "grep -q 'send-keys -t %3 C-s' '$FAKE_LOG' 2>/dev/null && [ ! -e '$CC/copied' ] && { : > '$CC/copied'; echo '$COPYV' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
clock_start; PATH="$T/clock:$PATH" FAKE_ON_COPY_QUERY="$QTICK" SMART_COMPACT_SEND_WAIT_SEC=5 SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=4 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 send_bg PreToolUse --arg tool_name Bash
ended="$(hook_done && echo ended || echo running)"
ck send-copy-mode-queued-capped "ended compact=1 switched= phase=queued" "$ended compact=$(grep -c "send-keys -l -t %3 /compact" "$FAKE_LOG") switched=$(switched) phase=$(hw phase)"
rm -f "$CC/on-capture" "$CC/copy-mode"; bash "$T/cc.sh" draw; [ "$ended" = ended ] || { kill "$HOOK_PID" 2>/dev/null; wait "$HOOK_PID" 2>/dev/null; }
# (round 5) copy mode after /compact is typed lasts past the copy mode limit (3 s); once the user leaves it, the rest
# needs no waiting and goes on as always: the Enter, the stash pressed back in, the draft alone in the box
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"
rm -f "$CC/capcopy"
printf '%s\n' "grep -q 'send-keys -l -t %3 /compact' '$FAKE_LOG' 2>/dev/null && [ ! -e '$CC/copied' ] && { : > '$CC/copied'; echo '$COPYV' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; [ ! -e '$CC/copy-mode' ] || echo x >> '$CC/capcopy'; exit 0" > "$CC/on-capture"
# (the user leaves it after 30 queries, or after 40 s when the send looks at a slower pace)
( for ((i = 0; i < 800; i++)); do [ "$(copy_queries)" -ge 30 ] && break; sleep 0.05; done; copy_queries > "$CC/left-q"; rm -f "$CC/copy-mode"; bash "$T/cc.sh" draw ) & LEAVER=$!
clock_start; PATH="$T/clock:$PATH" FAKE_ON_COPY_QUERY="$QTICK" SMART_COMPACT_SEND_PAUSE_POLL_SEC=30 SMART_COMPACT_SEND_WAIT_SEC=5 SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=3 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 send PreToolUse --arg tool_name Bash; wait "$LEAVER"; cc_settle
ck send-copy-mode-past-limit-goes-on "keys=<CR> /compact <CR> C-s box=fix the bug switched= phase=queued" "keys=$(k1) box=$(cc_rows) switched=$(switched) phase=$(hw phase)"
# (round 7) while a step waits in copy mode it looks as often as any step (every 50 ms, not the paused pace, 30 s here), so
# the look after the user leaves comes at once: the 30 queries come long before the user leaves without them
ck send-copy-mode-polls-fast "fast" "$([ "$(cat "$CC/left-q")" -ge 30 ] && echo fast || echo "slow: $(cat "$CC/left-q")")"
# (round 8) while it waits in copy mode a step asks tmux only for the copy mode values, not the whole screen: 30 queries
# in copy mode, and the screen is captured at most a few times in it (the look that found it)
ck send-copy-mode-asks-mode-only "few" "$([ "$(wc -l < "$CC/capcopy" 2>/dev/null || echo 0)" -le 3 ] && echo few || echo "many: $(wc -l < "$CC/capcopy")")"
rm -f "$CC/on-capture"
# (round 8, Codex P2) the user leaves copy mode right after a look captured the box in it (between the capture and the
# copy mode query after that look, the second one: the look's own is the first): the next look comes at the usual pace,
# not after the paused one (30 s here, so a slow machine is not taken for it)
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"; rm -f "$CC/cq" "$CC/left-at" "$CC/cap-after"
printf '%s\n' "grep -q 'send-keys -l -t %3 /compact' '$FAKE_LOG' 2>/dev/null && [ ! -e '$CC/copied' ] && { : > '$CC/copied'; echo '$COPYV' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; [ -e '$CC/left-at' ] && [ ! -e '$CC/cap-after' ] && date +%s%N > '$CC/cap-after'; exit 0" > "$CC/on-capture"
LEAVEQ="[ -e '$CC/copied' ] || exit 0; n=\$(( \$(cat '$CC/cq' 2>/dev/null || echo 0) + 1 )); echo \$n > '$CC/cq'; [ \$n = 2 ] && { rm -f '$CC/copy-mode'; bash '$T/cc.sh' draw; date +%s%N > '$CC/left-at'; }; true"
FAKE_ON_COPY_QUERY="$LEAVEQ" SMART_COMPACT_SEND_PAUSE_POLL_SEC=30 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 send PreToolUse --arg tool_name Bash; cc_settle
ck send-copy-mode-left-look-soon "soon" "$([ -s "$CC/left-at" ] && [ -s "$CC/cap-after" ] && [ $(( ($(cat "$CC/cap-after") - $(cat "$CC/left-at")) / 1000000 )) -lt 15000 ] && echo soon || echo "late: $(cat "$CC/left-at" "$CC/cap-after" 2>/dev/null | paste -sd' ')")"
rm -f "$CC/on-capture"
# (round 4/5, Codex P2-1) the same, and copy mode again right after that Ctrl+S: that step would wait in copy mode past
# the limit, so it ends at once (rc 4: the compact is in), not at the ends moved on while /compact was typed (10 s)
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"
printf '%s\n' "grep -q 'send-keys -l -t %3 /compact' '$FAKE_LOG' 2>/dev/null && [ ! -e '$CC/copied' ] && { : > '$CC/copied'; echo '$COPYV' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; grep -q 'send-keys -t %3 C-s' '$FAKE_LOG' 2>/dev/null && [ ! -e '$CC/copied2' ] && { : > '$CC/copied2'; date +%s > '$CC/copied2-at'; echo '$COPYV' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
( for ((i = 0; i < 100; i++)); do [ -e "$CC/copied" ] && break; sleep 0.1; done; sleep 4; rm -f "$CC/copy-mode"; bash "$T/cc.sh" draw ) & LEAVER=$!
SMART_COMPACT_SEND_WAIT_SEC=10 SMART_COMPACT_SEND_COPY_MODE_MAX_SEC=3 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 send PreToolUse --arg tool_name Bash; done_at=$(date +%s); wait "$LEAVER"
ck send-copy-mode-past-limit-ends "compact=1 switched= soon=yes" "compact=$(grep -c "send-keys -l -t %3 /compact" "$FAKE_LOG") switched=$(switched) soon=$([ -s "$CC/copied2-at" ] && [ $(( done_at - $(cat "$CC/copied2-at") )) -le 4 ] && echo yes || echo no)"
rm -f "$CC/on-capture" "$CC/copy-mode"; bash "$T/cc.sh" draw
# (round 3, N1) the hook's end cannot be moved on (its file cannot be written): a send in copy mode after /compact is
# typed gives up at the hook's own end, and the note says /compact may still be at the top of the box
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"
mkdir -p "$SDIR/smart-compact-send-extend"; chmod 555 "$SDIR/smart-compact-send-extend"
printf '%s\n' "grep -q 'send-keys -l -t %3 /compact' '$FAKE_LOG' 2>/dev/null && [ ! -e '$CC/copied' ] && { : > '$CC/copied'; echo '$COPYV' > '$CC/copy-mode'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
clock_start; PATH="$T/clock:$PATH" FAKE_ON_COPY_QUERY="$QTICK" SMART_COMPACT_SEND_WAIT_SEC=4 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 send PreToolUse --arg tool_name Bash; cc_settle
ck send-copy-mode-no-extend-note "note=yes copy=yes" "note=$(grep -q 'may still be at the top of the input box' "$T/err" && echo yes || echo no) copy=$(grep -q 'smart-compact-draft-sent' "$T/err" && echo yes || echo no)"
chmod 755 "$SDIR/smart-compact-send-extend"; rm -f "$CC/on-capture" "$CC/copy-mode"; bash "$T/cc.sh" draw

# ---- round 1 of the review ----
# (I2) the user types right after the draft went out (a turn runs, so the stash stays in its slot and its hint stays
# on screen): that text is the user's, so no Ctrl+S, which would overwrite the stash; the step pauses until the hook's
# wait is over, the draft comes back after the typed text, the start rolls back to a direct switch
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"
printf '%s\n' "grep -q '<CR>' '$CC/submitted' 2>/dev/null && [ ! -e '$CC/typed' ] && { : > '$CC/typed'; echo 'user typed' > '$CC/rows'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
SMART_COMPACT_SEND_WAIT_SEC=4 send PreToolUse --arg tool_name Bash; cc_settle
ck send-user-typed-no-ctrl-s "keys=<CR> stash=my own stash box=user typed|fix the bug sent= switched=cswap switch 2" "keys=$(k1) stash=$(cc_stash) box=$(cc_rows | paste -sd'|') sent=$(cc_sent) switched=$(switched)"
# the same after a long pause (a dialog right after the draft went out): the user types once it is closed, still no
# Ctrl+S
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"
printf '%s\n' "grep -q '<CR>' '$CC/submitted' 2>/dev/null && [ ! -e '$CC/dlg-done' ] && { : > '$CC/dlg-done'; : > '$CC/dialog'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
SMART_COMPACT_SEND_WAIT_SEC=5 send_bg PreToolUse --arg tool_name Bash
for ((i = 0; i < 300; i++)); do [ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && break; sleep 0.1; done
sleep 1; flock "$CC/lock" bash -c 'rm -f "$1/dialog"; echo "typed later" > "$1/rows"; bash "$2" draw' _ "$CC" "$T/cc.sh"
hook_done; cc_settle
ck send-user-typed-after-pause "keys=<CR> stash=my own stash box=typed later|fix the bug sent=" "keys=$(k1) stash=$(cc_stash) box=$(cc_rows | paste -sd'|') sent=$(cc_sent)"

# (M1) /compact is typed but its Enter does not go through: it is cleared before the release, so the draft comes back
# into an empty box and an Enter there sends only the draft, never the draft as /compact's instructions
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"; echo 0 > "$T/crs"
printf '%s\n' "grep -q '^/compact' '$CC/rows' 2>/dev/null && [ ! -e '$CC/crf' ] && { : > '$CC/crf'; echo 1 > '$T/crs'; }; exit 0" > "$CC/on-capture"
FAKE_FAIL_CR="$T/crs" send PreToolUse --arg tool_name Bash; cc_settle
ck send-text-cr-fails-cleared "keys=<CR> /compact <CR> C-e C-u box=fix the bug stash=my own stash sent= switched=cswap switch 2" "keys=$(k1) box=$(cc_rows | paste -sd'|') stash=$(cc_stash) sent=$(cc_sent) switched=$(switched)"
# no key in the hook's last 2 s: with a 2 s wait nothing at all goes out after the draft's Enter
sd 'fix the bug'; seq_set "switch 2" "switch 2" "switch 2"
SMART_COMPACT_SEND_WAIT_SEC=2 send PreToolUse --arg tool_name Bash; cc_settle
ck send-no-key-near-end "keys=<CR> box=fix the bug stash=my own stash sent=" "keys=$(k1) box=$(cc_rows | paste -sd'|') stash=$(cc_stash) sent=$(cc_sent)"

# (M2) the stash /compact brought back cannot be stashed again: /compact went in (the flow goes on, queued), a note
# says the stash is in the box, the draft comes back below it
sd 'fix the bug'
# (the clock runs from that Ctrl+S on, a second per capture, until the flow gives up)
printf '%s\n' "grep -q '^/compact' '$CC/queued' 2>/dev/null && : > '$CC/cs-noop'; grep -q 'send-keys -t %3 C-s' '$FAKE_LOG' && bash '$T/clock/tick' 1; exit 0" > "$CC/on-capture"
clock_start; PATH="$T/clock:$PATH" SMART_COMPACT_SEND_WAIT_SEC=5 send PreToolUse --arg tool_name Bash; cc_settle
ck send-stash-left-in-box "phase=queued box=my own stash|fix the bug sent= note=1" "phase=$(hw phase) box=$(cc_rows | paste -sd'|') sent=$(cc_sent) note=$(grep -c 'stashed draft came back into the input box' "$T/err")"
# (#134 review) another control still holds the session's taken mark and its release (a send under way): nothing is pressed
# and that send's files are left alone
sd 'fix the bug'; mark; mv "$MARK" "$TAKEN"; cp "$TAKEN" "$RELEASE"
rc="$(bash -c '. "$1"; SEND_DIR="$2" __send_draft "/compact x" tmux "$3" %3; echo $?' _ "$T/smart-compact-common.sh" "$SDIR" "$T/sock" 2>/dev/null)"
ck send-other-control-busy "rc=1 keys= taken release" "rc=$rc keys=$(k1) $([ -e "$TAKEN" ] && echo taken || echo none) $([ -e "$RELEASE" ] && echo release || echo none)"

# (M4) a message the user queued before the flow: the draft is sent all the same (its hook runs at Enter, after that
# message's), and the /compact queues behind both: ahead=1
sd 'fix the bug'; echo 'queued first' > "$CC/queued"; cc_draw
send PreToolUse --arg tool_name Bash; cc_settle
ck send-queued-ahead "keys=<CR> /compact <CR> C-s box=fix the bug stash=my own stash ahead=1" "keys=$(k1) box=$(cc_rows | paste -sd'|') stash=$(cc_stash) ahead=$(hw ahead)"

# ---- round 2: a draft taller than the box whose first row is scrolled out (`↑ N more`) ----
# The model's box shows 4 of the 12 rows; the cursor is on the last row. The first row is read by moving the cursor up
# exactly as many rows as the counts say (never an Up on the first row: that is a violation in the model) and back.
TALL=(); for i in $(seq 2 12); do TALL+=("line $i"); done
tall_sd() { sd "$1" "${TALL[@]}"; echo 4 > "$CC/view"; rm -f "$SC_TMP_BASE"/smart-compact-box-*.slash; cc_draw; }
ups() { keys | grep -o '\bUp\b' | wc -l; }
downs() { keys | grep -o '\bDown\b' | wc -l; }
# (#134 re-review) a send under way and a tall draft: nothing at all is pressed, not even the Ups and Downs that read the
# first row
tall_sd 'fix the bug'; mark; mv "$MARK" "$TAKEN"; cp "$TAKEN" "$RELEASE"
rc="$(bash -c '. "$1"; SEND_DIR="$2" __send_draft "/compact x" tmux "$3" %3; echo $?' _ "$T/smart-compact-common.sh" "$SDIR" "$T/sock" 2>/dev/null)"
ck send-other-control-busy-tall "rc=1 keys= taken release" "rc=$rc keys=$(k1) $([ -e "$TAKEN" ] && echo taken || echo none) $([ -e "$RELEASE" ] && echo release || echo none)"
# (#134 re-review) another send starts while the first row of a tall draft is read (its mark appears after the first Up):
# checked again before the mark is written, so nothing more is pressed and that send's mark is left as it is
tall_sd 'fix the bug'; mkdir -p "$SDIR"; OTOK="$CLEAN_PID $(pstart "$CLEAN_PID") $(date +%s)"
printf '%s\n' "grep -q ' Up' '$FAKE_LOG' && [ ! -e '$MARK' ] && echo '$OTOK' > '$MARK'; exit 0" > "$CC/on-capture"
rc="$(bash -c '. "$1"; SEND_DIR="$2" __send_draft "/compact x" tmux "$3" %3; echo $?' _ "$T/smart-compact-common.sh" "$SDIR" "$T/sock" 2>/dev/null)"
rm -f "$CC/on-capture"
ck send-other-control-starts-mid-read "rc=1 cr=0 mark=other" "rc=$rc cr=$(keys | grep -c '<CR>') mark=$([ "$(cat "$MARK" 2>/dev/null)" = "$OTOK" ] && echo other || echo "'$(cat "$MARK" 2>/dev/null)'")"
# a /clear at the top: not sent (Enter would run it), the box as it was, the follower waits for it, and it does not
# move the cursor again while the box looks the same (one read only, back at the end of the last row)
tall_sd '/clear everything'
send PreToolUse --arg tool_name Bash; sleep 0.5
ck send-tall-slash-not-sent "cr=0 ups=11 downs=11 violations= box_wait=yes" "cr=$(keys | grep -c '<CR>') ups=$(ups) downs=$(downs) violations=$(cat "$CC/violations" 2>/dev/null) box_wait=$([ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && echo yes || echo no)"
ck send-tall-slash-box-kept "/clear everything|line 2|line 3|line 4|line 5|line 6|line 7|line 8|line 9|line 10|line 11|line 12" "$(cc_rows | paste -sd'|')"
# the same box later, past SMART_COMPACT_SLASH_MARK_SEC (here 0): read once more
SMART_COMPACT_SLASH_MARK_SEC=0 bash -c '. "$1"; __box_unsendable tmux "$2" %3' _ "$T/smart-compact-common.sh" "$T/sock"
ck send-tall-slash-mark-expires "rc=0 ups=22" "rc=$? ups=$(ups)"
stop_follower; reset
# the same for one that starts like a hand-back; a second look at the unchanged box still says why
tall_sd "${HANDBACK_DRAFTS[3]}"
send PreToolUse --arg tool_name Bash
ck send-tall-handback-not-sent "looked=yes cr=0 ups=11 downs=11 violations= box_wait=yes" "looked=$(follower_looked && echo yes || echo no) cr=$(keys | grep -c '<CR>') ups=$(ups) downs=$(downs) violations=$(cat "$CC/violations" 2>/dev/null) box_wait=$([ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && echo yes || echo no)"
ck send-tall-handback-look-again "rc=1 why=handback ups=11" "$(bash -c '. "$1"; __box_look tmux "$2" %3; echo "rc=$? why=$BOX_LOOK_WHY"' _ "$T/smart-compact-common.sh" "$T/sock") ups=$(ups)"
stop_follower; reset
# no / at the top: read the same way, back, then sent and blocked, the draft back whole, the stash in its slot
tall_sd 'line 1'
send PreToolUse --arg tool_name Bash; cc_settle
ck send-tall-sent "cr=2 violations= box=line 1|$(printf '%s|' "${TALL[@]}" | sed 's/|$//') stash=my own stash sent=" "cr=$(keys | grep -c '<CR>') violations=$(cat "$CC/violations" 2>/dev/null) box=$(cc_rows | paste -sd'|') stash=$(cc_stash) sent=$(cc_sent)"
# the user moves the cursor while it is read (the box is not as before once it is back): cannot tell, not sent
tall_sd 'line 1'
printf '%s\n' "[ \"\$(grep -c ' Up' '$FAKE_LOG')\" -ge 1 ] && [ ! -e '$CC/moved' ] && { : > '$CC/moved'; echo 9 > '$CC/cursor-row'; bash '$T/cc.sh' draw; }; exit 0" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash; sleep 0.5
ck send-tall-moved-not-sent "cr=0 box_wait=yes" "cr=$(keys | grep -c '<CR>') box_wait=$([ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && echo yes || echo no)"
stop_follower; reset

# ---- round 3 ----
# (N1) the user keeps typing (every capture finds one more character): the screen never holds still for 0.3 s, so no
# key goes out at all, and the box is one that cannot be read, which the follower waits for
tall_sd 'line 1'
printf '%s\n' "sed -i '\$ s/\$/x/' '$CC/rows'; bash '$T/cc.sh' draw; exit 0" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash; sleep 0.5
ck send-tall-typing-no-move "ups=0 cr=0 box_wait=yes" "ups=$(ups) cr=$(keys | grep -c '<CR>') box_wait=$([ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && echo yes || echo no)"
stop_follower; reset
# (N2) the cursor in the middle of the draft and of its row: read, back to the same row and column, then sent
tall_sd '/clear everything'
echo 6 > "$CC/cursor-row"; echo 3 > "$CC/cursor-col"; cc_draw
send PreToolUse --arg tool_name Bash; sleep 0.5
ck send-tall-mid-cursor-back "cr=0 ups=6 downs=6 row=6 col=3 violations=" "cr=$(keys | grep -c '<CR>') ups=$(ups) downs=$(downs) row=$(cat "$CC/cursor-row") col=$(cat "$CC/cursor-col") violations=$(cat "$CC/violations" 2>/dev/null)"
stop_follower; reset
# (N2) the cursor does not come back to its column (a Claude Code that does not keep it): the draft is as it was, so the
# reading still counts and the draft is sent
tall_sd 'line 1'
echo 2 > "$CC/cursor-col"; echo 11 > "$CC/cursor-row"; cc_draw
printf '%s\n' "[ -e '$CC/goal-col' ] && rm -f '$CC/goal-col'; exit 0" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash; cc_settle
ck send-tall-col-lost-still-sent "cr=2 sent= stash=my own stash" "cr=$(keys | grep -c '<CR>') sent=$(cc_sent) stash=$(cc_stash)"
# (N5) more than 40 rows above the cursor: the Up go out in batches of 40, each counted from a fresh screen
TALL=(); for i in $(seq 2 50); do TALL+=("line $i"); done
tall_sd '/clear everything'
send PreToolUse --arg tool_name Bash; sleep 0.5
ck send-tall-batches "ups=49 downs=49 batches=2 violations=" "ups=$(ups) downs=$(downs) batches=$(grep -c ' send-keys -t %3 Up' "$FAKE_LOG") violations=$(cat "$CC/violations" 2>/dev/null)"
stop_follower; reset
TALL=(); for i in $(seq 2 12); do TALL+=("line $i"); done
# (N3) a released mark nobody took: the user's prompt blocks only within SMART_COMPACT_SEND_RELEASE_TTL_SEC of the
# release; after it, the mark and the release are cleared and the prompt goes to the flows
sleep 30 & dead=$!; reset; mark "$dead" 2000; cp "$MARK" "$RELEASE"; touch -d '-11 minutes' "$RELEASE"; kill "$dead"; wait "$dead" 2>/dev/null
send UserPromptSubmit --arg prompt 'hours later'
ck hook-old-release-cleared "out=|no mark|no release" "out=$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -e "$RELEASE" ] && echo release || echo no release)"

# ---- 繼續 after the compact (#135): the box holds a draft, the agent was interrupted ----
# The PostCompact hook only leaves a follower: the draft's own UserPromptSubmit hook would not start while PostCompact
# runs (spike 2026-12-21). With the stash hint, the follower sends the draft for the hook to block and 繼續 after it;
# with none, it stashes the draft with Ctrl+S, and 繼續's accepted submit brings it back.
RLOG="$SDIR/smart-compact-restore.log"
fol_done() { local i; for ((i = 0; i < 300; i++)); do grep -q 'restore follower done' "$RLOG" 2>/dev/null && return 0; sleep 0.1; done; echo "follower never finished: $(cat "$RLOG" 2>/dev/null)"; }
# cpc <hint|nohint> <draft rows...>: a forced compacting that interrupted the agent, the draft in the box (with the
# user's own stash and its hint, or none), the entry hook behind every submitted prompt, PostCompact run, then the
# follower and every hook it started waited for. BUSY=1: a turn runs (a hand-back opened one); CPC_PRE: shell code
# run on the model right before PostCompact (knobs).
cpc() {
  local h="$1"; shift
  # (an earlier row's hooks are stopped before its session files go, so a dying one cannot write them back)
  cc_stop_leftovers; reset; cc_reset "$@"
  # (nohint: the slot is empty, and the hint shows once something is stashed)
  if [ "$h" = hint ]; then echo "$HINT" > "$CC/hint"; echo 'my own stash' > "$CC/stash"; else echo "$HINT" > "$CC/hint-off"; fi
  [ "${BUSY:-0}" = 1 ] && : > "$CC/busy"
  cc_hook "$T/hooks/smart-compact.sh" "$TP"; eval "${CPC_PRE:-}"; cc_draw
  # shellcheck disable=SC2086  # (CPC_STATE: key=value words)
  hw_state phase=compacting ${CPC_STATE:-interrupted=1}
  # (claude is the model's stand-in, whose children are the submitted prompts' hooks; a row with its own stand-in
  # (SPAWNER) uses that one)
  local pid=$CC_HOST_PID
  if [ -n "${SC_CLAUDE_PID_CPC:-}" ] && [ -n "${SPAWNER:-}" ]; then pid=$SPAWNER; fi
  if [ -n "${CPC_PATH:-}" ]; then
    # (the hook, and the follower it leaves, under this PATH)
    jq -n --arg tp "$TP" '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: "PostCompact", trigger: "manual"}' \
      | SC_CLAUDE_PID=$pid PATH="$CPC_PATH" "$T/hooks/smart-compact.sh" > "$T/out" 2> "$T/err"
  else
    SC_CLAUDE_PID=$pid send PostCompact --arg trigger manual
  fi
  [ "${CPC_NOFOL:-0}" = 1 ] || fol_done; cc_settle
}
cpc hint 'fix the bug'
ck cont-send-idle "keys=<CR> C-s 繼續 <CR> C-s box=fix the bug stash=my own stash sent=繼續 phase=standby" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent) phase=$(hw phase)"
BUSY=1 cpc hint 'fix the bug'
ck cont-send-busy "keys=<CR> 繼續 <CR> C-s box=fix the bug stash=my own stash sent=繼續" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
# (a row's leftovers) the draft's hook gets its input 15 s late and the send gives up after 2 s, so that hook still
# waits when the row ends: the next row starts with it stopped, not acting on that row's box and mark later
SMART_COMPACT_SEND_WAIT_SEC=2 BUSY=1 CPC_PRE="echo 15 > '$CC/hook-delay'" cpc hint 'fix the bug'
BUSY=1 cpc hint 'fix the bug'; sleep 12; cc_settle
ck cc-box-row-leftovers-stopped "keys=<CR> 繼續 <CR> C-s box=fix the bug stash=my own stash sent=繼續" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
# 繼續's own hook takes 0.5 s while a turn runs: the stash comes back only then, so the box empty under the hint
# right after the Enter is not the end of step 6 (the follower sees that hook run under claude, however long a loaded
# machine makes it take); Ctrl+S once it is back, and the draft comes back alone
BUSY=1 CPC_PRE="printf '0.5\n繼續\n' > '$CC/hook-late'" cpc hint 'fix the bug'
ck cont-send-busy-late-pop "keys=<CR> 繼續 <CR> C-s box=fix the bug stash=my own stash sent=繼續" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
# (#146 round 7) 繼續's own hook runs longer than the settle while a turn runs (4 s): the follower sees it run under claude, so
# step 6 waits for it instead of taking the empty box under the hint for a stash that stays; Ctrl+S once the stash is back
BUSY=1 CPC_PRE="printf '4\n繼續\n' > '$CC/hook-late'" cpc hint 'fix the bug'
ck cont-send-busy-slow-own-hook "keys=<CR> 繼續 <CR> C-s box=fix the bug stash=my own stash sent=繼續" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
# (#146 round 7) the stash comes back between the two captures of one look (the box's state, then its rows): the
# rows show it with its hint already gone, which is not an empty box with no hint, so it is the stash back: Ctrl+S
# (the capture after the state's lets go of the model's lock and waits there for 繼續's hook to let it through; torn
# says the stash did come back right then)
printf '%s\n' "grep -q '^繼續\$' '$CC/submitted' 2>/dev/null && [ -e '$CC/stash' ] && [ ! -s '$CC/rows' ] && [ ! -e '$CC/torn' ] || exit 0
tail -n 2 '$FAKE_LOG' | head -n 1 | grep -q display-message || exit 0
: > '$CC/torn'; flock -u 9
for ((i = 0; i < 200; i++)); do [ -s '$CC/rows' ] && { : > '$CC/torn-hit'; break; }; sleep 0.05; done" > "$T/oc-torn"
torn() { [ -e "$CC/torn-hit" ] && echo yes || echo no; }
BUSY=1 CPC_PRE="printf '1\n繼續\n' > '$CC/hook-late'; cp '$T/oc-torn' '$CC/on-capture'" cpc hint 'fix the bug'
ck cont-send-busy-pop-between-captures "keys=<CR> 繼續 <CR> C-s box=fix the bug stash=my own stash sent=繼續 torn=yes" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent) torn=$(torn)"
# (#146 round 8) the same with a placeholder in the empty box (no queued line shown): the state reads a placeholder,
# the rows the stash
{ printf '%s\n' "grep -q '^繼續\$' '$CC/submitted' 2>/dev/null && [ -e '$CC/queued' ] && { rm -f '$CC/queued'; echo 'Try \"fix lint errors\"' > '$CC/placeholder'; bash '$T/cc.sh' draw; }"; cat "$T/oc-torn"; } > "$T/oc-torn-ph"
BUSY=1 CPC_PRE="printf '1\n繼續\n' > '$CC/hook-late'; cp '$T/oc-torn-ph' '$CC/on-capture'" cpc hint 'fix the bug'
ck cont-send-busy-pop-between-captures-placeholder "keys=<CR> 繼續 <CR> C-s box=fix the bug stash=my own stash sent=繼續 torn=yes" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent) torn=$(torn)"
# (#146 round 8) Claude Code starts 繼續's hook before the tmux call that sent its Enter is back (that call comes back
# 0.3 s later), and the hook runs 4 s: still 繼續's own, so step 6 waits for it
BUSY=1 CPC_PRE="printf '0.3\n繼續\n' > '$CC/hook-early'; printf '4\n繼續\n' > '$CC/hook-late'" cpc hint 'fix the bug'
ck cont-send-busy-hook-before-cr-back "keys=<CR> 繼續 <CR> C-s box=fix the bug stash=my own stash sent=繼續 violations=" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent) violations=$(cat "$CC/violations" 2>/dev/null)"
# the draft's hook starts 0.5 s after 繼續 could have been typed (two hooks run at once while a turn runs): 繼續 waits
# for the mark to be taken, so the draft, not 繼續, is the one blocked
BUSY=1 CPC_PRE="echo 0.5 > '$CC/hook-delay'" cpc hint 'fix the bug'
ck cont-busy-waits-for-mark "box=fix the bug sent=繼續 backup=fix the bug" "box=$(cc_rows) sent=$(cc_sent) backup=$(jq -r .prompt $(backups) 2>/dev/null)"
# 繼續 is blocked (by some other hook): the box keeps showing it, so no Ctrl+S, which would stash it over the user's
# stash; it is cleared before the release, the draft comes back alone (the clock runs from 繼續's Enter on, a second per
# capture, up to the last 2 s of the wait, in which 繼續 is cleared)
printf '%s\n' "grep -q '^繼續\$' '$CC/submitted' 2>/dev/null && bash '$T/clock/tick' 1 8; true" > "$T/oc-blocked"
clock_start; PATH="$T/clock:$PATH" SMART_COMPACT_SEND_WAIT_SEC=10 CPC_PRE="echo 繼續 > '$CC/hook-block'; cp '$T/oc-blocked' '$CC/on-capture'" cpc hint 'fix the bug'
ck cont-send-blocked-no-ctrl-s "keys=<CR> C-s 繼續 <CR> C-e C-u box=fix the bug stash=my own stash sent=" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
# (#146) 繼續 is accepted but the user's stash does not come back (the box stays empty under the hint): step 6 is done once
# the box held still past the settle, with no second Ctrl+S (the stash is where step 6 wants it), long before the wait
# runs out, and the note says 繼續 went out
KEEPSTASH="printf '%s\n' \"grep -q '^繼續\$' '$CC/submitted' 2>/dev/null && [ -e '$CC/hint-off' ] && [ ! -e '$CC/kept' ] && { : > '$CC/kept'; mv '$CC/rows' '$CC/stash'; : > '$CC/rows'; mv '$CC/hint-off' '$CC/hint'; bash '$T/cc.sh' draw; }; true\" > '$CC/on-capture'"
# (#146 review: the wait for the settle is no pause, so the state never marks the follower as waiting for a box: every
# capture logs box_wait_pid)
WAITLOG="printf '%s\n' \"sed -n 's/^box_wait_pid=//p' '$SDIR/smart-compact-state' >> '$CC/waitlog'\" >> '$CC/on-capture'"
t0=$(date +%s); SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$KEEPSTASH; $WAITLOG" cpc hint 'fix the bug'; dt=$(( $(date +%s) - t0 ))
ck cont-send-stash-stays-no-pause "paused=no" "paused=$(grep -qv '^0$' "$CC/waitlog" 2>/dev/null && echo yes || echo no)"
ck cont-send-stash-stays "keys=<CR> C-s 繼續 <CR> box=fix the bug stash=my own stash sent=繼續 fast=yes note=yes" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent) fast=$([ "$dt" -le 15 ] && echo yes || echo "no (${dt}s)") note=$(grep -q 'is still in the stash' "$RLOG" && ! grep -q 'did not go out' "$RLOG" && echo yes || cat "$RLOG")"
# (#146 round 8) a hook claude started before 繼續's Enter (no prompt of this flow) runs on for 30 s: not 繼續's, so step
# 6 does not wait for it, and the stash that stays ends the step in a few seconds
# (early: that hook still ran right before the flow started)
EARLY="cc_host_spawn 'sleep 30 # earlier hook'; for f in '$CC'/hook-pid.x*; do kill -0 \"\$(cat \"\$f\")\" 2>/dev/null && : > '$CC/early-alive'; done"
t0=$(date +%s); SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$EARLY; $KEEPSTASH" cpc hint 'fix the bug'; dt=$(( $(date +%s) - t0 ))
for f in "$CC"/hook-pid.x*; do [ -e "$f" ] && { pkill -P "$(cat "$f")"; kill "$(cat "$f")"; } 2>/dev/null; done
ck cont-send-earlier-hook-not-waited "early=yes keys=<CR> C-s 繼續 <CR> stash=my own stash fast=yes violations=" "early=$([ -e "$CC/early-alive" ] && echo yes || echo no) keys=$(k1) stash=$(cc_stash) fast=$([ "$dt" -le 15 ] && echo yes || echo "no (${dt}s)") violations=$(cat "$CC/violations" 2>/dev/null)"
# (#146) the same, and the user types into the empty box under the hint: no Ctrl+S (it would stash the typing over the
# stash), the draft comes back below the typed text, the note says where the stash is, names the draft's backup and
# does not say to empty the box (that would delete the draft)
KEEPTYPED="printf '%s\n' \"grep -q '^繼續\$' '$CC/submitted' 2>/dev/null && [ -e '$CC/hint-off' ] && [ ! -e '$CC/kept' ] && { : > '$CC/kept'; mv '$CC/rows' '$CC/stash'; echo TYPED > '$CC/rows'; mv '$CC/hint-off' '$CC/hint'; bash '$T/cc.sh' draw; }; true\" > '$CC/on-capture'"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$KEEPTYPED" cpc hint 'fix the bug'
ck cont-send-typed "keys=<CR> C-s 繼續 <CR> box=TYPED${NL}fix the bug stash=my own stash note=yes" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) note=$(grep -q 'text was typed into the input box meanwhile' "$RLOG" && ! grep -q 'empty the input box' "$RLOG" && grep -q 'cut everything in the box to somewhere else (so the box is empty)' "$RLOG" && grep -q 'smart-compact-draft-sent\.' "$RLOG" && echo yes || cat "$RLOG")"
# (#146 review) the stash does not come back and its hint is hidden (no hint over the empty box): step 6 waits for the
# settle all the same (the stash may still be on its way) instead of ending at once, and presses no Ctrl+S. Timed from
# 繼續's submit (its hook input is written then) to the end of the draft's hook (released after step 6)
KEEPHIDDEN="printf '%s\n' \"grep -q '^繼續\$' '$CC/submitted' 2>/dev/null && [ -e '$CC/hint-off' ] && [ ! -e '$CC/kept' ] && { : > '$CC/kept'; mv '$CC/rows' '$CC/stash'; : > '$CC/rows'; bash '$T/cc.sh' draw; }; true\" > '$CC/on-capture'"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$KEEPHIDDEN" cpc hint 'fix the bug'
held="$(awk -v a="$(date -r "$CC/hook-in.2" +%s.%N 2>/dev/null)" -v b="$(date -r "$CC/hook-out.1" +%s.%N 2>/dev/null)" 'BEGIN { print (b - a >= 2.5) ? "yes" : "no (" b - a "s)" }')"
ck cont-send-hint-hidden "keys=<CR> C-s 繼續 <CR> box=fix the bug stash=my own stash waited=yes" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) waited=$held"
# (#146 re-review) the same, and the user types while the hint stays hidden: the text could be the stash back, but the
# step saw an empty box with no hint before, and the text is not the stash it read at step 4, so no Ctrl+S (it would put
# the typing over the stash); the draft comes back below the text, the note says the stash may still be in its slot (typed
# 1 s after the stash is kept, timed so it lands before the settle ends however slow the machine)
KEEPHIDTYPE="printf '%s\n' \"if grep -q '^繼續\$' '$CC/submitted' 2>/dev/null && [ -e '$CC/hint-off' ] && [ ! -e '$CC/kept' ]; then echo \\\${EPOCHREALTIME/./} > '$CC/kept'; mv '$CC/rows' '$CC/stash'; : > '$CC/rows'; bash '$T/cc.sh' draw; elif [ -e '$CC/kept' ] && [ ! -e '$CC/typed' ]; then n=\\\$(( \\\$(cat '$CC/kn' 2>/dev/null || echo 0) + 1 )); echo \\\$n > '$CC/kn'; [ \\\$(( (\\\${EPOCHREALTIME/./} - \\\$(cat '$CC/kept')) / 1000 )) -lt 1000 ] || [ \\\$n -lt 2 ] || { : > '$CC/typed'; echo TYPED > '$CC/rows'; bash '$T/cc.sh' draw; }; fi; true\" > '$CC/on-capture'"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$KEEPHIDTYPE" cpc hint 'fix the bug'
ck cont-send-hidden-typed "keys=<CR> C-s 繼續 <CR> box=TYPED${NL}fix the bug stash=my own stash note=yes" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) note=$(grep -q 'could not be identified' "$RLOG" && grep -q 'copy everything in it somewhere safe' "$RLOG" && ! grep -q 'send or move' "$RLOG" && echo yes || cat "$RLOG")"
# (#146 re-review) 繼續 accepted and the stash stays, then the box cannot be read for a moment (the step pauses), then it
# reads again: once the box waits for the settle the pause is lifted. box_wait_pid is logged from the capture that draws
# the box again on: at most the first look after it can still find the pause
UNREAD="printf '%s\n' \"if [ -e '$CC/kept' ] && [ ! -e '$CC/redrawn' ]; then n=\\\$(( \\\$(cat '$CC/un' 2>/dev/null || echo 0) + 1 )); echo \\\$n > '$CC/un'; if [ \\\$n -lt 12 ]; then printf 'unreadable\\\\n' > '$FAKE_SCREEN_DIR/%3'; else : > '$CC/redrawn'; bash '$T/cc.sh' draw; fi; elif [ -e '$CC/redrawn' ]; then sed -n 's/^box_wait_pid=//p' '$SDIR/smart-compact-state' >> '$CC/waitkept'; fi; true\" >> '$CC/on-capture'"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$KEEPSTASH; $WAITLOG; $UNREAD" cpc hint 'fix the bug'
ck cont-send-pause-lifted "paused=yes lifted=yes" "paused=$(grep -qv '^0$' "$CC/waitlog" && echo yes || echo no) lifted=$(n="$(grep -cv '^0$' "$CC/waitkept" 2>/dev/null)"; z="$(grep -c '^0$' "$CC/waitkept" 2>/dev/null)"; [ "${n:-0}" -le 1 ] && [ "${z:-0}" -ge 1 ] && echo yes || echo "no (${n:-?} paused, ${z:-?} not after the box read again)")"
# (#146 re-review) the draft's backup could not be written this time, and an older one is in the session directory: the
# typed note does not name the older one
mkdir -p "$T/failbin"; printf '#!/bin/bash\ncase "$*" in *draft-sent*) exit 1 ;; esac\nexec /usr/bin/mktemp "$@"\n' > "$T/failbin/mktemp"; chmod +x "$T/failbin/mktemp"
OLDB="printf '{}' > '$SDIR/smart-compact-draft-sent.20200101-000000.oldold.json'"
PATH="$T/failbin:$PATH" SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$KEEPTYPED; $OLDB" cpc hint 'fix the bug'
ck cont-send-typed-no-backup "old=no none=yes" "old=$(grep -q 'oldold' "$RLOG" && echo yes || echo no) none=$(grep -q 'no copy of this draft was written' "$RLOG" && echo yes || cat "$RLOG")"
# ---- (#146 round 3) step 6 presses Ctrl+S only when the text is surely the stash ----
# oc <name> <script>: an on-capture script of the model, kept as $T/oc-<name> and put in place by CPC_PRE="$(oc_use <name>)".
# In the scripts: K is set once 繼續 is accepted and the stash kept in its slot (as KEEPHIDDEN does), n counts the captures
# after that and e the ms since. ev <id> <ms>: true once, at the first capture at least <ms> after K and at least 2
# captures after the previous event, so every scripted change lands before step 6's settle ends however slow the machine
# (a count of captures alone took longer than the settle on a slow CI runner), and a look sees each state in between.
oc() { printf '%s\n' "K='$CC/kept'; N='$CC/kn'; S='$FAKE_SCREEN_DIR/%3'; D() { bash '$T/cc.sh' draw; }
if grep -q '^繼續\$' '$CC/submitted' 2>/dev/null && [ -e '$CC/hint-off' ] && [ ! -e \"\$K\" ]; then echo \"\${EPOCHREALTIME/./}\" > \"\$K\"; mv '$CC/rows' '$CC/stash'; : > '$CC/rows'; ${OC_HINT:-mv '$CC/hint-off' '$CC/hint'}; D; exit 0; fi
[ -e \"\$K\" ] || exit 0; n=\$(( \$(cat \"\$N\" 2>/dev/null || echo 0) + 1 )); echo \$n > \"\$N\"
e=\$(( (\${EPOCHREALTIME/./} - \$(cat \"\$K\")) / 1000 ))
ev() { [ ! -e '$CC/ev-'\"\$1\" ] && [ \"\$e\" -ge \"\$2\" ] && [ \$(( n - \$(cat '$CC/ev-last' 2>/dev/null || echo 0) )) -ge 2 ] || return 1; : > '$CC/ev-'\"\$1\"; echo \$n > '$CC/ev-last'; }
$2" > "$T/oc-$1"; }
oc_use() { printf "cp '%s' '%s'" "$T/oc-$1" "$CC/on-capture"; }
# typed under the hint, then the hint hidden: no Ctrl+S
oc typed-hidden "ev a 300 && { echo TYPED > '$CC/rows'; D; }; ev b 900 && { mv '$CC/hint' '$CC/hint-later'; D; }; true"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$(oc_use typed-hidden)" cpc hint 'fix the bug'
ck cont-send-typed-then-hidden "keys=<CR> C-s 繼續 <CR> stash=my own stash" "keys=$(k1) stash=$(cc_stash)"
# the hint hidden, then text with no hint that shows the stash read at step 4 only in part (it was taller than the box
# then): no Ctrl+S, though the stash it is
TALLSTASH="$(for i in $(seq 1 14); do printf 'stash row %s\n' "$i"; done)"
OC_HINT=: oc tall-back "ev a 1000 && { mv '$CC/stash' '$CC/rows'; D; }; true"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="printf '%s\n' \"\$TALLSTASH\" > '$CC/stash'; echo 10 > '$CC/view'; $(oc_use tall-back)" cpc hint 'fix the bug'
ck cont-send-partial-stash "keys=<CR> C-s 繼續 <CR> note=yes" "keys=$(k1) note=$(grep -q 'could not be identified' "$RLOG" && echo yes || cat "$RLOG")"
# the hint hidden, text appears, then the hint shows over it while looked at again: typed, no Ctrl+S
OC_HINT=: oc hint-returns "ev a 500 && { echo TYPED > '$CC/rows'; D; }; ev b 800 && { mv '$CC/hint-off' '$CC/hint'; D; }; true"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$(oc_use hint-returns)" cpc hint 'fix the bug'
ck cont-send-hint-returns "keys=<CR> C-s 繼續 <CR> stash=my own stash typed=yes" "keys=$(k1) stash=$(cc_stash) typed=$(grep -q 'text was typed into the input box meanwhile' "$RLOG" && echo yes || cat "$RLOG")"
# the hint hidden, then the stash read whole at step 4 comes back, no hint ever: it is surely the stash, Ctrl+S as usual
OC_HINT=: oc whole-back "ev a 1000 && { mv '$CC/stash' '$CC/rows'; D; }; true"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$(oc_use whole-back)" cpc hint 'fix the bug'
ck cont-send-whole-stash-back "keys=<CR> C-s 繼續 <CR> C-s box=fix the bug stash=my own stash" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash)"
# the hint hidden, text appears and is gone again while looked at for the hint: back to waiting for the settle, so the
# step does not end before it (timed from 繼續's submit to the end of the draft's hook)
OC_HINT=: oc typed-gone "ev a 200 && { echo TYPED > '$CC/rows'; D; }; ev b 500 && { : > '$CC/rows'; D; }; true"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$(oc_use typed-gone)" cpc hint 'fix the bug'
held="$(awk -v a="$(date -r "$CC/hook-in.2" +%s.%N 2>/dev/null)" -v b="$(date -r "$CC/hook-out.1" +%s.%N 2>/dev/null)" 'BEGIN { print (b - a >= 2.5) ? "yes" : "no (" b - a "s)" }')"
ck cont-send-typed-gone-settles "keys=<CR> C-s 繼續 <CR> waited=yes" "keys=$(k1) waited=$held"
# (#146 round 4) with the stash read whole at step 4, text with no hint is compared with it even when no unsure look came
# first: the hint hidden and text typed within one look's interval (an empty box under the hint before): no Ctrl+S
oc hidden-and-typed "ev a 500 && { echo TYPED > '$CC/rows'; mv '$CC/hint' '$CC/hint-later'; D; }; true"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$(oc_use hidden-and-typed)" cpc hint 'fix the bug'
ck cont-send-hidden-and-typed-at-once "keys=<CR> C-s 繼續 <CR> stash=my own stash" "keys=$(k1) stash=$(cc_stash)"
# (#146 round 4) the box cannot be read for a while (the hint hidden meanwhile), and the first readable look shows text: no
# Ctrl+S
oc unreadable-then-typed "ev a 200; ev b 900 && { echo TYPED > '$CC/rows'; mv '$CC/hint' '$CC/hint-later'; D; }; [ -e '$CC/ev-a' ] && [ ! -e '$CC/ev-b' ] && printf 'unreadable\\n' > \"\$S\"; true"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="$(oc_use unreadable-then-typed)" cpc hint 'fix the bug'
ck cont-send-unreadable-then-typed "keys=<CR> C-s 繼續 <CR> stash=my own stash" "keys=$(k1) stash=$(cc_stash)"
# (#146 round 6) idle, step 4 sees the stash come back but cannot read it whole (taller than the box): there is nothing
# whole to compare with, so after the hint was seen hidden (an empty box with no hint), text that then appears gets no
# Ctrl+S
oc hidden-then-typed-tall "ev a 300 && { mv '$CC/hint' '$CC/hint-later'; D; }; ev b 700 && { echo TYPED > '$CC/rows'; D; }; true"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="printf '%s\n' \"\$TALLSTASH\" > '$CC/stash'; echo 10 > '$CC/view'; $(oc_use hidden-then-typed-tall)" cpc hint 'fix the bug'
ck cont-send-tall-stash-hidden-and-typed "keys=<CR> C-s 繼續 <CR> stash=$(printf '%s' "$TALLSTASH" | head -n1)" "keys=$(k1) stash=$(cc_stash | head -n1)"
# (#146 round 6) idle, the same tall stash comes back the usual way (the empty box under the hint turns into it with no
# hint at one look): taken for the stash back as when busy, Ctrl+S, the draft does not end up below it
oc tall-normal-back "ev a 500 && { mv '$CC/stash' '$CC/rows'; mv '$CC/hint' '$CC/hint-off'; D; }; true"
SMART_COMPACT_SEND_WAIT_SEC=60 CPC_PRE="printf '%s\n' \"\$TALLSTASH\" > '$CC/stash'; echo 10 > '$CC/view'; $(oc_use tall-normal-back)" cpc hint 'fix the bug'
ck cont-send-tall-stash-back "keys=<CR> C-s 繼續 <CR> C-s box=fix the bug stash=$(printf '%s' "$TALLSTASH" | head -n1)" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash | head -n1)"
# (#146 round 5) busy (step 4 does not see the stash), the box unreadable for a while (the hint hidden meanwhile), then
# text: the unreadable looks count as unsure, so no Ctrl+S
SMART_COMPACT_SEND_WAIT_SEC=60 BUSY=1 CPC_PRE="$(oc_use unreadable-then-typed)" cpc hint 'fix the bug'
ck cont-send-busy-unreadable-then-typed "keys=<CR> 繼續 <CR> stash=my own stash" "keys=$(k1) stash=$(cc_stash)"
# (#147 round 6) busy (step 4 does not see the stash), the user goes into tmux's copy mode while step 6 waits, the stash
# comes back meanwhile, and copy mode is left: the looks in copy mode were the user reading, not the hint hidden, so the
# text with no hint after the empty box under it is the stash back: Ctrl+S
# (on a timer once copy mode is on: in copy mode the steps ask for its values only, no captures to count)
oc copy-then-back "[ \$n = 4 ] && { echo '$COPYV' > '$CC/copy-mode'; D; ( sleep 1; mv '$CC/stash' '$CC/rows'; mv '$CC/hint' '$CC/hint-off'; D; sleep 1; rm -f '$CC/copy-mode'; D ) </dev/null >/dev/null 2>&1 & }; true"
SMART_COMPACT_SEND_WAIT_SEC=60 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 BUSY=1 CPC_PRE="$(oc_use copy-then-back)" cpc hint 'fix the bug'
ck cont-send-busy-copy-mode-back "keys=<CR> 繼續 <CR> C-s box=fix the bug stash=my own stash" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash)"
# (#147 round 9) busy, copy mode while step 6 waits; the user leaves it before a look's capture (the query between two
# looks finds it left), and that capture cannot be read; then text with no hint: that unreadable look was outside copy
# mode, so it counts as the hint maybe hidden, and the text gets no Ctrl+S
oc copy-left-unreadable "[ \$n = 4 ] && { echo '$COPYV' > '$CC/copy-mode'; D; }; if [ -e '$CC/leftq' ]; then m=\$(( \$(cat '$CC/lm' 2>/dev/null || echo 0) + 1 )); echo \$m > '$CC/lm'; [ \$m = 1 ] && printf 'unreadable\\n' > \"\$S\"; [ \$m = 2 ] && { echo TYPED > '$CC/rows'; mv '$CC/hint' '$CC/hint-later'; D; }; fi; true"
LEFTQ="[ -e '$CC/copy-mode' ] || exit 0; q=\$(( \$(cat '$CC/lq' 2>/dev/null || echo 0) + 1 )); echo \$q > '$CC/lq'; [ \$q = 4 ] && { rm -f '$CC/copy-mode'; bash '$T/cc.sh' draw; : > '$CC/leftq'; }; true"
FAKE_ON_COPY_QUERY="$LEFTQ" SMART_COMPACT_SEND_WAIT_SEC=60 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=60 BUSY=1 CPC_PRE="rm -f '$CC/leftq' '$CC/lm' '$CC/lq'; $(oc_use copy-left-unreadable)" cpc hint 'fix the bug'
ck cont-send-busy-left-then-unreadable "keys=<CR> 繼續 <CR> stash=my own stash" "keys=$(k1) stash=$(cc_stash)"
# no stash hint: Ctrl+S, 繼續, and its submit brings the draft back
cpc nohint 'fix the bug'
ck cont-stash "keys=C-s 繼續 <CR> box=fix the bug stash= sent=繼續" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
# the same while a turn runs (a hand-back opened one): the draft comes back once 繼續's hook lets it through
BUSY=1 cpc nohint 'fix the bug'
ck cont-stash-busy "keys=C-s 繼續 <CR> box=fix the bug stash= sent=繼續" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
# Claude Code reads the Enter only 2 s later: 繼續 shows under the hint all that time, which is no block yet, so
# nothing clears it; the submit then brings the draft back
CPC_PRE="echo 2 > '$CC/cr-late'" cpc nohint 'fix the bug'
ck cont-stash-slow-enter "keys=C-s 繼續 <CR> box=fix the bug stash= sent=繼續" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
# The follower waits for the UserPromptSubmit hooks only: a `/bin/sh -c <command>` child of claude whose command is
# one of the hook commands of the settings or an enabled plugin's hooks.json, as written (Claude Code 2.1.353 runs them
# unexpanded, ${CLAUDE_PLUGIN_ROOT} included: spike part 8). A stand-in claude ($SPAWNER, passed as SC_CLAUDE_PID)
# starts such children for the rows below; the hooks only sleep.
mkdir -p "$T/inst/hooks" "$T/plg/hooks" "$CLAUDE_CONFIG_DIR/plugins"
UPS_SLOW="$T/inst/hooks/smart-compact.sh" STATUSLINE="$T/statusline.sh" PLG_CMD='${CLAUDE_PLUGIN_ROOT}/slow.sh'
printf '#!/bin/bash\nsleep "${SLOW:-3.2}"\n' | tee "$UPS_SLOW" > "$T/plg/slow.sh"; printf '#!/bin/bash\nsleep 60\n' > "$STATUSLINE"
chmod +x "$UPS_SLOW" "$T/plg/slow.sh" "$STATUSLINE"
# (their `sleep 3.2` is this one: it lasts until the model let 繼續 through and brought the draft back, so the hook is never
# over before that on a slow machine)
mkdir -p "$T/slowbin"; printf '#!/bin/bash\n[ "$*" = 3.2 ] || exec /bin/sleep "$@"\nfor ((i = 0; i < 600; i++)); do grep -q "^繼續" "%s/sent" 2>/dev/null && break; /bin/sleep 0.1; done\n' "$CC" > "$T/slowbin/sleep"; chmod +x "$T/slowbin/sleep"
jq -n --arg c "$PLG_CMD" '{hooks: {UserPromptSubmit: [{hooks: [{type: "command", command: $c}]}]}}' > "$T/plg/hooks/hooks.json"
jq -n --arg p "$T/plg" '{version: 2, plugins: {"slow@mk": [{scope: "user", installPath: $p}]}}' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
UPS_MULTI="sleep 3.2
:"
ups_settings() {
  jq -n --arg c "$UPS_SLOW" --arg m "$UPS_MULTI" '{hooks: {UserPromptSubmit: [{hooks: [{type: "command", command: $c}, {type: "command", command: $m}]}]},
    enabledPlugins: {"slow@mk": true}}' > "$CLAUDE_CONFIG_DIR/settings.json"
}
ups_settings
# spawner <when: late (once 繼續 is submitted) | now> <command> [env...]: a stand-in claude that runs `/bin/sh -c <command>`
spawner() {
  local w="$1" c="$2"; shift 2
  env PATH="$T/slowbin:$PATH" "$@" bash -c "[ '$w' = now ] || while [ ! -e '$CC/late-started' ]; do sleep 0.02; done; /bin/sh -c '$c'; sleep 60" & SPAWNER=$!
}
# spawner_pd <rel dir>: spawner late, as a stand-in claude started from $T/pdbase with `--plugin-dir <rel dir>`, that runs
# that plugin's hook (`/bin/sh -c '${CLAUDE_PLUGIN_ROOT}/pd-slow.sh'`)
spawner_pd() {
  ( cd "$T/pdbase" && exec env PATH="$T/slowbin:$PATH" CLAUDE_PLUGIN_ROOT="$T/pdbase/$1" bash -c "while [ ! -e '$CC/late-started' ]; do sleep 0.02; done; /bin/sh -c '\${CLAUDE_PLUGIN_ROOT}/pd-slow.sh'; sleep 60" claude --plugin-dir "$1" ) & SPAWNER=$!
}
# spawn_claude <when: late|now> <dir> <command> [argv...]: a stand-in claude started in <dir> with these arguments, that
# runs `/bin/sh -c <command>` (the command may hold newlines); env given before the call is passed on
spawn_claude() {
  local w="$1" d="$2" c="$3"; shift 3
  ( cd "$d" && PATH="$T/slowbin:$PATH" HOOKCMD="$c" exec bash -c "[ '$w' = now ] || while [ ! -e '$CC/late-started' ]; do sleep 0.02; done; /bin/sh -c \"\$HOOKCMD\"; sleep 60" claude "$@" ) &
  SPAWNER=$!
}
stop_spawners() { local p; for p in ${SPAWNER:-} ${OTHER:-}; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done; SPAWNER='' OTHER=''; }
# 繼續's hook takes 3 s while a turn runs (the box stays empty under the hint all that time): no Ctrl+S while it runs,
# since it may still let 繼續 through and bring the draft back itself
SPAWNER=''; BUSY=1 CPC_PRE="printf '3\\n繼續\\n' > '$CC/hook-late'; spawner late '$UPS_SLOW'" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-stash-busy-slow-hook "keys=C-s 繼續 <CR> box=fix the bug stash= sent=繼續" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
stop_spawners
# the same with another plugin's slow hook (its command as written, ${CLAUDE_PLUGIN_ROOT} unexpanded)
SPAWNER=''; BUSY=1 CPC_PRE="printf '3\n繼續\n' > '$CC/hook-late'; spawner late '$PLG_CMD' CLAUDE_PLUGIN_ROOT='$T/plg'" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-stash-busy-slow-plugin-hook "keys=C-s 繼續 <CR> box=fix the bug stash= sent=繼續" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
stop_spawners
# accepted, but the draft does not come back by itself (the box stays empty under the hint): one Ctrl+S pops it
NOPOP="printf '%s\n' \"grep -q '^繼續\$' '$CC/submitted' 2>/dev/null && [ -e '$CC/hint-off' ] && [ ! -e '$CC/nopop' ] && { : > '$CC/nopop'; mv '$CC/rows' '$CC/stash'; : > '$CC/rows'; mv '$CC/hint-off' '$CC/hint'; bash '$T/cc.sh' draw; }; true\" > '$CC/on-capture'"
CPC_PRE="$NOPOP" cpc nohint 'fix the bug'
ck cont-stash-no-pop "keys=C-s 繼續 <CR> C-s box=fix the bug stash= note=1" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) note=$(grep -c 'popped back out of the stash' "$RLOG")"
# the same with a plugin claude was started with `--plugin-dir` (a relative path, from claude's working directory): it is
# in no settings file, and its hook counts all the same
mkdir -p "$T/pdbase/pd/hooks"; cp "$UPS_SLOW" "$T/pdbase/pd/pd-slow.sh"
jq -n '{hooks: {UserPromptSubmit: [{hooks: [{type: "command", command: "${CLAUDE_PLUGIN_ROOT}/pd-slow.sh"}]}]}}' > "$T/pdbase/pd/hooks/hooks.json"
SPAWNER=''; BUSY=1 CPC_PRE="printf '3\n繼續\n' > '$CC/hook-late'; spawner_pd pd" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-stash-busy-slow-plugin-dir-hook "keys=C-s 繼續 <CR> box=fix the bug stash= sent=繼續" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
stop_spawners
# (#135 round 3) more places a UserPromptSubmit hook can come from, each a slow hook that counts:
# a command of several lines (compared newlines and all)
SPAWNER=''; BUSY=1 CPC_PRE="printf '3\\n繼續\\n' > '$CC/hook-late'; spawn_claude late '$T' \"\$UPS_MULTI\"" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-slow-hook-multiline "keys=C-s 繼續 <CR> box=fix the bug sent=繼續" "keys=$(k1) box=$(cc_rows) sent=$(cc_sent)"
stop_spawners
# a drop-in of the managed settings
mkdir -p "$T/managed/managed-settings.d"
jq -n '{hooks: {UserPromptSubmit: [{hooks: [{type: "command", command: "sleep 3.2 # managed"}]}]}}' > "$T/managed/managed-settings.d/10-x.json"
SPAWNER=''; SMART_COMPACT_MANAGED_DIR="$T/managed" BUSY=1 CPC_PRE="printf '3\\n繼續\\n' > '$CC/hook-late'; spawn_claude late '$T' 'sleep 3.2 # managed'" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-slow-hook-managed-dropin "keys=C-s 繼續 <CR> box=fix the bug sent=繼續" "keys=$(k1) box=$(cc_rows) sent=$(cc_sent)"
stop_spawners
# claude's --settings <file> (relative to its working directory) and --settings=<json>
jq -n '{hooks: {UserPromptSubmit: [{hooks: [{type: "command", command: "sleep 3.2 # settings file"}]}]}}' > "$T/pdbase/extra.json"
SPAWNER=''; BUSY=1 CPC_PRE="printf '3\\n繼續\\n' > '$CC/hook-late'; spawn_claude late '$T/pdbase' 'sleep 3.2 # settings file' --settings extra.json" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-slow-hook-settings-file "keys=C-s 繼續 <CR> box=fix the bug sent=繼續" "keys=$(k1) box=$(cc_rows) sent=$(cc_sent)"
stop_spawners
SJSON='{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"sleep 3.2 # settings json"}]}]}}'
SPAWNER=''; BUSY=1 CPC_PRE="printf '3\\n繼續\\n' > '$CC/hook-late'; spawn_claude late '$T' 'sleep 3.2 # settings json' \"--settings=\$SJSON\"" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-slow-hook-settings-json "keys=C-s 繼續 <CR> box=fix the bug sent=繼續" "keys=$(k1) box=$(cc_rows) sent=$(cc_sent)"
stop_spawners
# hooks written into plugin.json itself, of a plugin given as --plugin-dir=<absolute dir>
mkdir -p "$T/pj/.claude-plugin"
jq -n '{name: "pj", hooks: {UserPromptSubmit: [{hooks: [{type: "command", command: "sleep 3.2 # plugin.json"}]}]}}' > "$T/pj/.claude-plugin/plugin.json"
SPAWNER=''; BUSY=1 CPC_PRE="printf '3\\n繼續\\n' > '$CC/hook-late'; spawn_claude late '$T' 'sleep 3.2 # plugin.json' '--plugin-dir=$T/pj'" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-slow-hook-plugin-json-abs-dir "keys=C-s 繼續 <CR> box=fix the bug sent=繼續" "keys=$(k1) box=$(cc_rows) sent=$(cc_sent)"
stop_spawners
# (#135 round 4) plugin.json's other forms: `hooks` as a path (relative to the plugin), as paths (relative and
# absolute), and as an object that wraps the events in another `hooks`
pj_row() {
  SPAWNER=''; BUSY=1 CPC_PRE="printf '3\\n繼續\\n' > '$CC/hook-late'; spawn_claude late '$T' '$2' '--plugin-dir=$T/$1'" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
  ck "$3" "keys=C-s 繼續 <CR> box=fix the bug sent=繼續" "keys=$(k1) box=$(cc_rows) sent=$(cc_sent)"
  stop_spawners
}
ups_file() { jq -n --arg c "$2" '{hooks: {UserPromptSubmit: [{hooks: [{type: "command", command: $c}]}]}}' > "$1"; }
mkdir -p "$T/pjs/.claude-plugin" "$T/pjs/more" "$T/pja/.claude-plugin" "$T/pjh/.claude-plugin"
jq -n '{name: "pjs", hooks: "./more/ups.json"}' > "$T/pjs/.claude-plugin/plugin.json"
ups_file "$T/pjs/more/ups.json" 'sleep 3.2 # path'
pj_row pjs 'sleep 3.2 # path' cont-slow-hook-plugin-json-path
jq -n --arg a "$T/pja-abs.json" '{name: "pja", hooks: ["./rel.json", $a]}' > "$T/pja/.claude-plugin/plugin.json"
ups_file "$T/pja/rel.json" 'sleep 3.2 # relative path'; ups_file "$T/pja-abs.json" 'sleep 3.2 # absolute path'
pj_row pja 'sleep 3.2 # relative path' cont-slow-hook-plugin-json-paths-rel
pj_row pja 'sleep 3.2 # absolute path' cont-slow-hook-plugin-json-paths-abs
jq -n '{name: "pjh", hooks: {hooks: {UserPromptSubmit: [{hooks: [{type: "command", command: "sleep 3.2 # wrapped"}]}]}}}' > "$T/pjh/.claude-plugin/plugin.json"
pj_row pjh 'sleep 3.2 # wrapped' cont-slow-hook-plugin-json-wrapped
# an installed plugin turned on only by an inline --settings (no settings file enables it): its hook counts
mkdir -p "$T/inl/hooks"; ups_file "$T/inl/hooks/hooks.json" 'sleep 3.2 # inline enabled'
jq --arg p "$T/inl" '.plugins["inl@mk"] = [{scope: "user", installPath: $p}]' "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" > "$T/ip.json"
mv "$T/ip.json" "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
IJSON='{"enabledPlugins":{"inl@mk":true}}'
SPAWNER=''; BUSY=1 CPC_PRE="printf '3\\n繼續\\n' > '$CC/hook-late'; spawn_claude late '$T' 'sleep 3.2 # inline enabled' --settings \"\$IJSON\"" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-slow-hook-inline-enabled-plugin "keys=C-s 繼續 <CR> box=fix the bug sent=繼續" "keys=$(k1) box=$(cc_rows) sent=$(cc_sent)"
stop_spawners
# claude ends while 繼續's hook still runs: the follower stops at once, presses nothing more, and names the stash
SPAWNER=''; BUSY=1 CPC_PRE="printf '6\\n繼續\\n' > '$CC/hook-late'; spawner late '$UPS_SLOW' SLOW=6; (sleep 1.5; kill \$SPAWNER) &" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-claude-gone-while-settling "keys=C-s 繼續 <CR> note=1" "keys=$(k1) note=$(grep -c 'claude is gone): it is in the stash' "$RLOG")"
stop_spawners; cc_settle 10
# a resident `/bin/sh -c` child of claude that is no UserPromptSubmit hook (a statusline) is not waited for: the
# accepted 繼續 whose draft did not come back gets its Ctrl+S
CPC_PRE="$NOPOP; spawner now '$STATUSLINE'" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-statusline-not-a-hook "keys=C-s 繼續 <CR> C-s box=fix the bug" "keys=$(k1) box=$(cc_rows)"
stop_spawners
# a UserPromptSubmit hook running under another session's claude is not this one's
CPC_PRE="$NOPOP; spawner now '$UPS_SLOW' SLOW=60; OTHER=\$SPAWNER; spawner now '$STATUSLINE'" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-other-claude-hook-not-counted "keys=C-s 繼續 <CR> C-s box=fix the bug" "keys=$(k1) box=$(cc_rows)"
stop_spawners
# the hook list cannot be read (settings.json is no JSON): any `/bin/sh -c` child of claude counts, so the resident one
# keeps the follower from pressing anything until SMART_COMPACT_SEND_WAIT_SEC; the draft stays in the stash, named
echo '{ not json' > "$CLAUDE_CONFIG_DIR/settings.json"
SMART_COMPACT_SEND_WAIT_SEC=4 CPC_PRE="$NOPOP; spawner now '$STATUSLINE'" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-hook-list-unreadable "keys=C-s 繼續 <CR> note=1" "keys=$(k1) note=$(grep -c 'a hook still ran' "$RLOG")"
stop_spawners; ups_settings
# no jq on the PATH (the hooks fall back to python for their own JSON): the hook list cannot be read, so as above
mkdir -p "$T/nojq"; for b in /usr/local/bin/* /usr/bin/* /bin/*; do [ "${b##*/}" = jq ] || [ -e "$T/nojq/${b##*/}" ] || ln -s "$b" "$T/nojq/${b##*/}"; done
SMART_COMPACT_SEND_WAIT_SEC=4 CPC_PATH="$TESTS_DIR/fakes:$T/nojq" CPC_PRE="$NOPOP; spawner now '$STATUSLINE'" SC_CLAUDE_PID_CPC=1 cpc nohint 'fix the bug'
ck cont-hook-list-no-jq "keys=C-s 繼續 <CR> note=1" "keys=$(k1) note=$(grep -c 'a hook still ran' "$RLOG")"
stop_spawners
# no stash hint and 繼續 blocked: 繼續 is cleared and the draft popped back out of the stash
CPC_PRE="echo 繼續 > '$CC/hook-block'" cpc nohint 'fix the bug'
ck cont-stash-blocked "keys=C-s 繼續 <CR> C-e C-u C-s box=fix the bug stash= sent=" "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent)"
# a draft that starts with / under the hint: Enter would run it, nothing is pressed
cpc hint '/clear now'
ck cont-slash-not-sent "keys= box=/clear now note=1" "keys=$(k1) box=$(cc_rows) note=$(grep -c '繼續 not sent' "$RLOG")"
for d in "${HANDBACK_DRAFTS[@]}"; do
  cpc hint "$d"
  ck "cont-handback-draft-not-sent [${d:0:14}]" "keys= box=$d stash=my own stash sent= note=1" \
    "keys=$(k1) box=$(cc_rows) stash=$(cc_stash) sent=$(cc_sent) note=$(grep -c '繼續 not sent (input box: a draft that starts like a prompt Claude Code submits itself)' "$RLOG")"
done
# the user empties the box once, before the follower looks: 繼續 straight into it
CPC_PRE="rm -f '$CC/user-cleared'; printf '%s\n' \"[ ! -e '$CC/user-cleared' ] && grep -q 'restore follower started' '$RLOG' 2>/dev/null && [ -s '$CC/rows' ] && { : > '$CC/rows'; touch '$CC/user-cleared'; bash '$T/cc.sh' draw; }; true\" > '$CC/on-capture'" cpc nohint 'fix the bug'
ck cont-empty-at-look "keys=繼續 <CR> sent=繼續" "keys=$(k1) sent=$(cc_sent)"
# dialog_at_follower <close at look n|never>: a dialog opens at the follower's first look at the box (PostCompact
# itself still finds the draft) and closes at its nth; at its third look box_wait_pid is kept in $CC/bw
dialog_at_follower() {
  cat > "$CC/on-capture" <<EOF
grep -q 'restore follower started' '$RLOG' 2>/dev/null || exit 0
n=\$(( \$(cat '$CC/dl' 2>/dev/null || echo 0) + 1 )); echo \$n > '$CC/dl'
[ \$n = 1 ] && { : > '$CC/dialog'; bash '$T/cc.sh' draw; }
[ \$n = 3 ] && sed -n 's/^box_wait_pid=//p' '$SDIR/smart-compact-state' > '$CC/bw'
[ \$n = "$1" ] && { rm -f '$CC/dialog'; bash '$T/cc.sh' draw; }
true
EOF
}
# a dialog at the follower's first looks: looked at again (box_wait_pid shows it meanwhile), and once it is closed
# 繼續 goes out
CPC_PRE="dialog_at_follower 5" cpc nohint 'fix the bug'
ck cont-dialog-retried "keys=C-s 繼續 <CR> box=fix the bug waiting=yes after=0" "keys=$(k1) box=$(cc_rows) waiting=$([ "$(cat "$CC/bw" 2>/dev/null)" -gt 0 ] 2>/dev/null && echo yes || echo no) after=$(hw box_wait_pid)"
# the dialog stays: given up after SMART_COMPACT_RESTORE_GIVEUP_SEC, nothing pressed, a note
SMART_COMPACT_RESTORE_GIVEUP_SEC=1 CPC_PRE="dialog_at_follower never" cpc nohint 'fix the bug'
ck cont-dialog-gives-up "keys= note=1 after=0" "keys=$(k1) note=$(grep -c 'dialog; gave up' "$RLOG") after=$(hw box_wait_pid)"
# the pane is in a mode that cannot be left when PostCompact looks (the box cannot be read): the follower looks
# again, and once the mode is gone 繼續 goes out past the draft
cat > "$T/stuck-pre" <<EOF
: > '$CC/mode-stuck'
cat > '$CC/on-capture' <<'EOC'
grep -q 'restore follower started' '$RLOG' 2>/dev/null || exit 0
n=\$(( \$(cat '$CC/sl' 2>/dev/null || echo 0) + 1 )); echo \$n > '$CC/sl'
[ \$n = 3 ] && { rm -f '$CC/mode-stuck'; bash '$T/cc.sh' draw; }
true
EOC
EOF
CPC_PRE="source '$T/stuck-pre'" cpc nohint 'fix the bug'
ck cont-unsure-at-postcompact "keys=C-s 繼續 <CR> box=fix the bug sent=繼續" "keys=$(k1 | sed 's/-X cancel //g') box=$(cc_rows) sent=$(cc_sent)"
# the user sends a prompt of their own while the follower waits for the dialog (the planned flow bumps dirty): the
# session goes on with that prompt, so no 繼續 once the dialog is gone
cat > "$T/dirty-pre" <<EOF
dialog_at_follower 5
cat >> '$CC/on-capture' <<'EOC'
n=\$(cat '$CC/dl' 2>/dev/null); f='$SDIR/smart-compact-state'
[ "\$n" = 2 ] && { grep -q '^dirty=' "\$f" && sed -i 's/^dirty=.*/dirty=9/' "\$f" || echo dirty=9 >> "\$f"; }
true
EOC
EOF
CPC_PRE="source '$T/dirty-pre'" cpc nohint 'fix the bug'
ck cont-user-prompt-meanwhile "keys= box=fix the bug note=1" "keys=$(k1) box=$(cc_rows) note=$(grep -c 'a prompt went in meanwhile' "$RLOG")"
# a recorded unit lowers dirty while the follower waits (no prompt): 繼續 still goes out once the dialog is gone
cat > "$T/unit-pre" <<EOF
dialog_at_follower 5
cat >> '$CC/on-capture' <<'EOC'
n=\$(cat '$CC/dl' 2>/dev/null); f='$SDIR/smart-compact-state'
[ "\$n" = 2 ] && sed -i 's/^dirty=.*/dirty=2/' "\$f"
true
EOC
EOF
CPC_STATE="interrupted=1 dirty=5" CPC_PRE="source '$T/unit-pre'" cpc nohint 'fix the bug'
ck cont-unit-record-meanwhile "keys=C-s 繼續 <CR> box=fix the bug note=0" "keys=$(k1) box=$(cc_rows) note=$(grep -c 'a prompt went in meanwhile' "$RLOG")"
# a recorded unit lowers dirty (5 to 2), then a prompt of the user's raises it (to 3, still under 5): that prompt is
# seen, so 繼續 does not go out
cat > "$T/unit-up-pre" <<EOF
dialog_at_follower 8
cat >> '$CC/on-capture' <<'EOC'
n=\$(cat '$CC/dl' 2>/dev/null); f='$SDIR/smart-compact-state'
[ "\$n" = 2 ] && sed -i 's/^dirty=.*/dirty=2/' "\$f"
[ "\$n" = 4 ] && sed -i 's/^dirty=.*/dirty=3/' "\$f"
true
EOC
EOF
CPC_STATE="interrupted=1 dirty=5" CPC_PRE="source '$T/unit-up-pre'" cpc nohint 'fix the bug'
ck cont-unit-then-prompt "keys= box=fix the bug note=1" "keys=$(k1) box=$(cc_rows) note=$(grep -c 'a prompt went in meanwhile' "$RLOG")"
# a send that pauses (the draft's hook is held until the pause was seen, so the mark is not taken within a second) shows
# in box_wait_pid, back to 0 once it goes on
reset; cc_reset 'fix the bug'; echo "$HINT" > "$CC/hint"; echo 'my own stash' > "$CC/stash"; : > "$CC/hook-hold"
cc_hook "$T/hooks/smart-compact.sh" "$TP"; cc_draw; hw_state phase=compacting interrupted=1
send PostCompact --arg trigger manual
seen=no; for ((i = 0; i < 300; i++)); do [ "$(hw box_wait_pid)" -gt 0 ] 2>/dev/null && { seen=yes; break; }; sleep 0.05; done; rm -f "$CC/hook-hold"
fol_done; cc_settle
ck cont-pause-status "during=yes after=0 sent=繼續" "during=$seen after=$(hw box_wait_pid) sent=$(cc_sent)"
# the agent was not interrupted: no 繼續, nothing pressed
CPC_NOFOL=1 CPC_STATE=interrupted=0 cpc hint 'fix the bug'
ck cont-not-interrupted "keys= box=fix the bug" "keys=$(k1) box=$(cc_rows)"

# claude ends while the send waits for the mark (the draft's hook has not started): the follower gives up at once,
# not at the hook's wait, and leaves no mark or release behind for a later prompt of the session
reset; cc_reset 'fix the bug'; echo "$HINT" > "$CC/hint"; echo 'my own stash' > "$CC/stash"; echo 30 > "$CC/hook-delay"
cc_hook "$T/hooks/smart-compact.sh" "$TP"; cc_draw; hw_state phase=compacting interrupted=1
SMART_COMPACT_SEND_WAIT_SEC=60 send_as_claude PostCompact --arg trigger manual
sleep 1.5; claude_gone; t0=$(date +%s); fol_done
ck cont-claude-gone "fast=yes mark=no release=no note=1" "fast=$([ $(( $(date +%s) - t0 )) -le 3 ] && echo yes || echo no) mark=$([ -e "$MARK" ] || [ -e "$TAKEN" ] && echo yes || echo no) release=$([ -e "$RELEASE" ] && echo yes || echo no) note=$(grep -c 'claude is gone' "$RLOG")"
rm -f "$CC/hook"

exit $fail
