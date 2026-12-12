#!/usr/bin/env bash
# Tests for the forced flow with a draft in the input box (#96), run through
# the entry hooks/smart-compact.sh against a model of Claude Code's box
# (tests/lib/cc-box.sh): the draft is stashed (Ctrl+S) or, under a stash hint,
# cleared and typed back before /compact, a box that cannot be read whole is
# waited out, and PostCompact compares what is in the box with the original
# laid out the way Claude Code wraps it. The restore follower's timing rows are
# in smart-compact-draft-restore.sh. Usage: smart-compact-draft.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/draft-hook.sh"

# ---- starting with a draft, no stash hint: Ctrl+S once, /compact once the box is empty ----
reset; cc_reset 'something else'; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-stash-keys "C-s${NL}/compact${NL}<CR>" "$(keys)"
ck start-draft-stash-state "queued" "$(hw phase)"
ck start-draft-stash-file "mode=stash${NL}readable=1${NL}something else" "$(draft_file)"
ck start-draft-stash-box "stash=something else box=" "stash=$(cc_stash) box=$(cc_rows)"
ck start-draft-stash-out "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"additionalContext\":\"$STOP\"}}" "$(out)"
ck start-draft-stash-no-switch "" "$(switched)"

# Ctrl+S does nothing (a dialog would also hide the box, this row keeps it): no /compact, direct switch
reset; cc_reset 'something else'; : > "$CC/cs-noop"; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-stash-not-empty-keys "C-s" "$(keys)"
ck start-draft-stash-not-empty-switch "cswap switch 2" "$(switched)"
ck start-draft-stash-not-empty-state "standby <none>" "$(hw phase) $(draft_file)"
ck start-draft-stash-not-empty-box "something else" "$(cc_rows)"

# the user types between the rows being saved and Ctrl+S: the longer draft is stashed, the saved rows are the old ones
reset; cc_reset 'something else'; printf ' more' > "$CC/before-cs"; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-race-typed-file "mode=stash${NL}readable=1${NL}something else" "$(draft_file)"
ck start-draft-race-typed-stash "something else more" "$(cc_stash)"
ck start-draft-race-typed-keys "C-s${NL}/compact${NL}<CR>" "$(keys)"

# another hook starts the flow between this one's look at the box and its lock: no Ctrl+S from this one
reset; cc_reset 'something else'; seq_set "switch 2"
printf '%s\n' "[ \"\$1\" = 2 ] && printf '%s\\n' phase=queued kind=forced phase_at=$(date +%s) > '$SDIR/smart-compact-state'" > "$CC/on-capture"
send PreToolUse --arg tool_name Bash
ck start-draft-race-other-hook "keys= box=something else" "keys=$(keys) box=$(cc_rows)"

# overflow without a hint: Ctrl+S takes the whole text anyway, the rows are not the whole text
reset; cc_reset 'line 7' 'line 8'; printf '↓ 3 more' > "$CC/more"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-more-nohint-keys "C-s${NL}/compact${NL}<CR>" "$(keys)"
ck start-draft-more-nohint-file "mode=stash${NL}readable=0${NL}line 7${NL}line 8" "$(draft_file)"

# a blocked prompt with a draft in the box: the draft is stashed, the prompt kept and blocked
reset; cc_reset 'half typed'; seq_set "switch 2"
send UserPromptSubmit --arg prompt 'fix the bug'
ck start-prompt-draft-keys "C-s${NL}/compact${NL}<CR>" "$(keys)"
ck start-prompt-draft-out "{\"decision\":\"block\",\"reason\":\"$REASON\"}" "$(out)"
ck start-prompt-draft-kept "fix the bug|mode=stash" "$(cat "$SDIR/smart-compact-prompt")|$(head -n1 "$SDIR/smart-compact-draft")"

# ---- a stash hint: Ctrl+S would overwrite the user's stash ----
# readable single line: 2N-1 Ctrl+U, /compact, the text typed straight back, no Ctrl+S
reset; cc_reset 'fix the bug'; echo '  draft stashed · ctrl+s to restore' > "$CC/hint"; cc_draw; seq_set "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-keys "C-u${NL}/compact${NL}<CR>${NL}fix the bug" "$(keys)"
ck start-draft-hint-retype-file "mode=retype${NL}readable=1${NL}fix the bug" "$(draft_file)"
ck start-draft-hint-retype-box "box=fix the bug submitted=/compact $COMPACT" "box=$(cc_rows) submitted=$(head -n1 "$CC/submitted")"
# three rows at a 14-column pane (text width 10): 5 Ctrl+U, the text unwrapped
reset; cc_reset hello world again; echo 'draft stashed' > "$CC/hint"; cc_draw; seq_set "switch 2"
FAKE_PANE_WIDTH=14 send PreToolUse --arg tool_name Bash
ck start-draft-hint-retype-wrapped "C-u C-u C-u C-u C-u${NL}/compact${NL}<CR>${NL}hello world again" "$(keys)"
# Ctrl+U does nothing: the box still shows the draft as it was, nothing typed back, direct switch
reset; cc_reset 'fix the bug'; echo 'draft stashed' > "$CC/hint"; : > "$CC/cu-noop"; cc_draw; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-clear-noop "keys=C-u box=fix the bug switched=cswap switch 2 state=standby" "keys=$(keys) box=$(cc_rows) switched=$(switched) state=$(hw phase)"
# the user types while it clears: the box is not empty and not the draft: the backup goes back in, direct switch
reset; cc_reset 'fix the bug'; echo 'draft stashed' > "$CC/hint"; printf 'x' > "$CC/after-cu"; cc_draw; seq_set "switch 2" "switch 2" "switch 2"
send PreToolUse --arg tool_name Bash
ck start-draft-hint-clear-typed "keys=C-u${NL}fix the bug box=xfix the bug switched=cswap switch 2" "keys=$(keys) box=$(cc_rows) switched=$(switched)"

# not readable under a hint: wait, checking again, until the box leaves that state
wait_rows() {  # <name> <capture after which the box changes> <change script> <want keys>
  reset; seq_set "switch 2"
  printf '[ "$1" = %s ] && { %s; bash "%s" draw; }\n' "$2" "$3" "$T/cc.sh" > "$CC/on-capture"
  send PreToolUse --arg tool_name Bash
  ck "$1" "$4 ncap>=$2" "$(keys) ncap>=$([ "$(cat "$CC/ncap")" -ge "$2" ] && echo "$2" || cat "$CC/ncap")"
}
cc_reset 'line 7' 'line 8'; echo 'draft stashed' > "$CC/hint"; printf '↓ 3 more' > "$CC/more"; cc_draw
wait_rows start-draft-hint-wait-more 4 ": > '$CC/rows'; rm -f '$CC/hint' '$CC/more'" "/compact${NL}<CR>"
cc_reset 'see [Pasted text #1 +20 lines]'; echo 'draft stashed' > "$CC/hint"; cc_draw
wait_rows start-draft-hint-wait-pasted 4 "rm -f '$CC/hint'" "C-s${NL}/compact${NL}<CR>"
cc_reset 'ab' 'cd'; echo 'draft stashed' > "$CC/hint"; cc_draw
wait_rows start-draft-hint-wait-multiline 6 "echo 'abcd' > '$CC/rows'" "C-u${NL}/compact${NL}<CR>${NL}abcd"
# claude goes away while it waits: no flow, direct switch
reset; cc_reset 'ab' 'cd'; echo 'draft stashed' > "$CC/hint"; cc_draw; seq_set "switch 2" "switch 2" "switch 2"
env -i sleep 3600 & GONE=$!
printf '[ "$1" = 3 ] && kill %s\n' "$GONE" > "$CC/on-capture"
IC_CLAUDE_PID=$GONE send PreToolUse --arg tool_name Bash
wait "$GONE" 2>/dev/null
ck start-draft-hint-wait-claude-gone "keys= switched=cswap switch 2" "keys=$(keys) switched=$(switched)"

# screen keeps the old rule for a draft (#99): direct switch, nothing typed
reset; seq_set "switch 2" "switch 2" "switch 2"
printf '\0\0\0\0\0\0\0\0\0\0\no\xa0something\n\0\0\0\0\0\0\0\0\0\0\n' > "$T/hardcopy"
(unset TMUX TMUX_PANE FAKE_ON_SEND FAKE_ON_CAPTURE; STY="$$.x" WINDOW=0 FAKE_SCREEN="$T/hardcopy" FAKE_CURSOR='(12,2) 80x24' send PreToolUse --arg tool_name Bash)
ck start-draft-screen "stuff= switched=cswap switch 2" "stuff=$(grep -c ' stuff ' "$FAKE_LOG" | sed 's/^0$//') switched=$(switched)"

exit $fail
