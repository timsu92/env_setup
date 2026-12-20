#!/usr/bin/env bash
# Tests for sending the draft when the stash is taken (#133, spec F): the entry hook blocks the first
# prompt after the mark, and the forced flow's seven steps against the box model (tests/lib/cc-box.sh),
# whose submitted prompts run the real entry hook in the background. Usage: smart-compact-send-draft.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/draft-hook.sh"
export SMART_COMPACT_SEND_WAIT_SEC=4
MARK="$SDIR/smart-compact-send-mark" TAKEN="$SDIR/smart-compact-send-taken" RELEASE="$SDIR/smart-compact-send-release"
DREASON="$(bash -c '. "$1"; printf %s "$SMART_COMPACT_DRAFT_BLOCK_REASON"' _ "$T/smart-compact-common.sh")"
BLOCK="{\"decision\":\"block\",\"reason\":\"$DREASON\"}"
pstart() { local s; read -r s < "/proc/$1/stat"; s="${s##*) }"; set -- $s; printf '%s' "${20}"; }
# mark [<pid>] [<age>]: a mark of a control process (default: one that stays alive), <age> seconds old
mark() { local p="${1:-$CLEAN_PID}"; mkdir -p "$SDIR"; printf '%s %s %s\n' "$p" "$(pstart "$p")" "$(( $(date +%s) - ${2:-0} ))" > "$MARK"; }
# send_bg <event> [jq args]: send in the background (HOOK_PID); hook_done waits for it, up to <s> seconds
send_bg() {
  local ev="$1"; shift
  jq -n --arg ev "$ev" --arg tp "$TP" "$@" \
    '{session_id: "sess1", transcript_path: $tp, cwd: "/tmp", hook_event_name: $ev} + ($ARGS.named | del(.ev, .tp))' > "$T/in"
  "$T/hooks/smart-compact.sh" < "$T/in" > "$T/out" 2> "$T/err" & HOOK_PID=$!
}
hook_done() { local i; for ((i = 0; i < ${1:-10} * 20; i++)); do kill -0 "$HOOK_PID" 2>/dev/null || { wait "$HOOK_PID"; return 0; }; sleep 0.05; done; return 1; }
alive() { kill -0 "$HOOK_PID" 2>/dev/null && echo alive || echo ended; }
backups() { ls "$SDIR"/smart-compact-draft-sent.*.json 2>/dev/null; }

# ---- the hook side ----
# the first prompt after the mark: taken, held until released, then blocked; neither flow sees it
reset; hw_state phase=queued; mark
send_bg UserPromptSubmit --arg prompt 'draft text'
sleep 0.5
ck hook-first-after-mark-waits "alive|no mark|taken" "$(alive)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -e "$TAKEN" ] && echo taken || echo none)"
cp "$TAKEN" "$RELEASE"
hook_done 2
ck hook-first-after-mark-blocks "$BLOCK" "$(out)"
ck hook-first-after-mark-cleans "none|none|0|queued" "$([ -e "$TAKEN" ] && echo taken || echo none)|$([ -e "$RELEASE" ] && echo release || echo none)|$(a=$(hw ahead); echo "${a:-0}")|$(hw phase)"
ck hook-first-after-mark-no-turn "" "$(cat "$SDIR/turn_start" 2>/dev/null)"
f="$(backups)"
ck hook-backup-written "600|draft text|sess1" "$(stat -c %a "$f" 2>/dev/null)|$(jq -r .prompt "$f" 2>/dev/null)|$(jq -r .session_id "$f" 2>/dev/null)"

# the backup keeps the attachments (image paths) of the payload as it came
reset; hw_state phase=queued; mark; touch "$RELEASE"; cp "$MARK" "$RELEASE"
send_bg UserPromptSubmit --arg prompt 'look [Image #1]' --argjson attachments '[{"type":"image","media_type":"image/png","file_path":"/x/image-1.png"}]'
hook_done 2
ck hook-backup-attachments "$BLOCK|/x/image-1.png" "$(out)|$(jq -r '.attachments[0].file_path' "$(backups)" 2>/dev/null)"

# a hand-back is let through to the flows and leaves the mark for the draft
reset; hw_state phase=queued; mark
send UserPromptSubmit --arg prompt '<task-notification> bg done </task-notification>'
ck hook-handback-passes-keeps-mark "out=|mark|none" "out=$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -n "$(backups)" ] && echo backup || echo none)"
send UserPromptSubmit --arg prompt '<agent-message from="x">hi</agent-message>'
ck hook-agent-message-passes-keeps-mark "out=|mark" "out=$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)"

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
hook_done 4
ck hook-timeout-blocks "$BLOCK|none|yes" "$(out)|$([ -e "$TAKEN" ] && echo taken || echo none)|$([ $(( $(date +%s) - s0 )) -le 3 ] && echo yes || echo no)"

# the control process is gone: blocked at once, not after the wait
sleep 30 & dead=$!; reset; hw_state phase=queued; mark "$dead"; kill "$dead"; wait "$dead" 2>/dev/null
SMART_COMPACT_SEND_WAIT_SEC=60 send_bg UserPromptSubmit --arg prompt 'draft text'
ck hook-control-gone-blocks "ended|$BLOCK" "$(hook_done 2 && echo ended || echo alive)|$(out)"

# the control gave up and released before this hook started: blocked at once
reset; hw_state phase=queued; mark; cp "$MARK" "$RELEASE"
SMART_COMPACT_SEND_WAIT_SEC=60 send_bg UserPromptSubmit --arg prompt 'draft text'
ck hook-release-before-take "ended|$BLOCK" "$(hook_done 2 && echo ended || echo alive)|$(out)"

# a mark older than the wait is stale: removed, the prompt goes to the flows (here standby: passes)
reset; mark "$CLEAN_PID" 10
send UserPromptSubmit --arg prompt 'much later'
ck hook-stale-mark-ignored "out=|no mark|none" "out=$(out)|$([ -e "$MARK" ] && echo mark || echo no mark)|$([ -n "$(backups)" ] && echo backup || echo none)"

# a release of another mark is not this one's
reset; hw_state phase=queued; mark "$CLEAN_PID" -5; echo "1 2 3" > "$RELEASE"
SMART_COMPACT_SEND_WAIT_SEC=1 send_bg UserPromptSubmit --arg prompt 'draft text'
sleep 0.5
ck hook-foreign-release-ignored "alive" "$(alive)"
hook_done 3

exit $fail
