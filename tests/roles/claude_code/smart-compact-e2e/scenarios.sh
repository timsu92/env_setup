# The scenarios of smart-compact-e2e.sh, run inside the container: `bash scenarios.sh <name>`
# (or `list`). Each one starts from a fresh container, so a scenario sets up everything itself.
# Rows are `PASS [scenario] what` / `FAIL [scenario] what -> got`, measurements `NOTE [scenario] …`.
source /repo/tests/roles/claude_code/smart-compact-e2e/lib.sh
SCEN="${1:-}"
L_REPO=/repo/ansible/roles/claude_code/files

# The text of a smart compact library variable (the hook's own strings, so rows follow them)
H() { bash -c '. "$1"; . "$2"; printf %s "${!3}"' _ "$CL/hooks/smart-compact-planned.sh" "$CL/hooks/smart-compact-forced.sh" "$1"; }
screen_has() { cap | grep -q "$1"; }
turns_have() { turns | grep -qF "$1"; }
turns_lack() { ! turns | grep -qF "$1"; }
# A turn that makes the transcript look big enough for the forced flow (__context_ready)
big_context() { ctl "{\"input_tokens\":210000${1:+,$1}}"; turn "warm up" >/dev/null; }
# The 5-hour window crosses the gate's threshold: the gate's helper now says `switch 2`
threshold() { e2e_usage 97; }
# requests_since <n>: main-loop requests the mock got after line <n> of its log
nreq() { wc -l < "$E/requests.log"; }

# ---- forced flow, Ctrl+S stash (story 2) ----
s_forced_draft() {
  e2e_setup; e2e_launch
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":3'
  submit "RUNTOOL please"; sleep 1
  lit "my draft text"; sleep 0.5
  threshold
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  e2e_wait 20 _restore_done || true
  ok "the forced flow compacted once (queued /compact ran after the turn)" test "$(compacts)" = 1
  ok "the account was switched once, after the compact" test "$(switched)" = 1
  ok "the draft is back in the box as it was" box_is "my draft text"
  ok "the draft was never submitted" turns_lack "my draft text"
  ok "the follower compared it (restore log)" bash -c 'grep -q "the draft is back in the input box" <(cat /tmp/claude-$(id -u)/*/*/smart-compact-restore.log)'
  ok "no 繼續 into the draft" turns_lack '"繼續"'
}
_restore_done() { restore_log | grep -q 'restore follower done'; }

# ---- blocked prompts (story 2: put back, compared, resubmitted) ----
_blocked() {  # <how to type the prompt> <want resubmitted text as JSON string>
  e2e_setup; e2e_launch
  big_context
  threshold
  eval "$1"; sleep 0.5
  snap before
  local n; n="$(nevents UserPromptSubmit)"
  key Enter
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  wait_event 20 UserPromptSubmit $((n + 2)) || true
  e2e_wait 10 idle
  ok "the prompt was blocked: compacted once before anything reached the model" test "$(compacts)" = 1
  ok "the account was switched once" test "$(switched)" = 1
  eq "the prompt was resubmitted once, exactly as typed" "$2" "$(turns | tail -n +2)"
  ok "the box is empty afterwards" box_empty
}
s_blocked_multiline() {
  _blocked 'lit "first line of the prompt"; key M-Enter; lit "second line"; key M-Enter; lit "third"' \
    '"first line of the prompt\nsecond line\nthird"'
}
CJK_P="a$(printf '中%.0s' $(seq 48))文字 then some english words 混合的中文句子，標點符號也算寬字元。再來一段很長的中文讓它換行換行換行換行換行換行換行換行換行換行換行換行換行換行換行換行換行。"
s_blocked_cjk() {
  _blocked 'lit "$CJK_P"' "$(jq -n --arg p "$CJK_P" '$p')"
  # #96's layout function against what Claude Code drew (before the Enter)
  local want got
  want="$(printf %s "$CJK_P" | bash -c '. "$1"; __box_render 96' _ "$CL/hooks/smart-compact-forced.sh")"
  got="$(python3 - "$E/snap-before.txt" <<'PY'
import sys
L = open(sys.argv[1], encoding="utf-8").read().split("\n")
r = [i for i, l in enumerate(L) if l.startswith("──")]
print("\n".join(l[2:].rstrip() for l in L[r[-2] + 1:r[-1]]))
PY
)"
  eq "__box_render 96 lays the CJK prompt out as Claude Code drew it" "$got" "$want"
}
s_blocked_paste() {
  _blocked 'lit "before "; tpaste $'"'"'p1\np2\np3\np4\np5'"'"'; sleep 0.4; lit " after"' '"before p1\np2\np3\np4\np5 after"'
  local p; p="$(events UserPromptSubmit .prompt | sed -n 2p)"
  note "the blocking hook got: $p"
}

# ---- /smart-compact-pause: blocked by the hook, extra text typed back (story 20) ----
s_pause_typeback() {
  e2e_setup; e2e_launch
  turn "warm up"
  lit "/smart-compact-p"; sleep 1
  ok "the frontmatter-only skill is offered in the / menu with its description" screen_has "/smart-compact-pause .*先不要 compact"
  key C-u; sleep 0.3; key Escape; sleep 0.3
  local n; n="$(nreq)"
  lit "/smart-compact-pause extra words"; sleep 0.4; key Enter
  e2e_wait 5 box_is "extra words"
  ok "the text after the command is typed back into the box" box_is "extra words"
  eq "UserPromptSubmit fired with the raw line" '"/smart-compact-pause extra words"' "$(events UserPromptSubmit .prompt | tail -n1)"
  sleep 1
  eq "no request reached the model" 0 "$(( $(nreq) - n ))"
  ok "the pause flag is set" bash -c 'grep -qx "pause=1" <(cat /tmp/claude-$(id -u)/*/*/smart-compact-state)'
  local reason; reason="$(H SMART_COMPACT_PAUSE_REPLY_STANDBY)"
  if cap | grep -qF "$reason"; then
    pass "$SCEN" "the reason is shown to the user on one line"
  else
    note "the reason ($reason) is not on screen; transcript notice: $(grep -o 'UserPromptSubmit operation blocked by hook[^"]*' "$E/debug.txt" | head -n1)"
  fi
  snap after
}
s_pause_typeback_multiline() {
  e2e_setup; e2e_launch
  turn "warm up"
  lit "/smart-compact-pause line one"; key M-Enter; lit "line two"; sleep 0.4; key Enter
  e2e_wait 6 box_is $'line one\nline two'
  ok "two typed lines come back as two lines (tmux paste)" box_is $'line one\nline two'
  key C-u C-u C-u; sleep 0.4
  lit "/smart-compact-pause "; tpaste $'m1\nm2\nm3\nm4'; sleep 0.4; key Enter
  e2e_wait 8 box_is $'m1\nm2\nm3\nm4'
  ok "a 4-line paste after the command comes back expanded" box_is $'m1\nm2\nm3\nm4'
  eq "a paste after a slash command reaches the hook inline (no <pasted_content>)" \
    '"/smart-compact-pause m1\nm2\nm3\nm4"' "$(events UserPromptSubmit .prompt | tail -n1)"
  ok "nothing reached the model but the warm-up" test "$(turns | wc -l)" = 1
}

# ---- idle_prompt after a blocked command (spec #92: who compacts after /smart-compact-resume) ----
# Claude Code sends idle_prompt once per turn, messageIdleNotifThresholdMs after the turn ends if the user has
# not typed since. A slash command the hook blocks starts no turn: does an idle_prompt still come after it, and
# from when is it timed? The threshold is set to 5 s in ~/.claude.json, which also checks that this is where
# Claude Code reads it (with the 60 s default the first row would time out).
_idle_ts() { events Notification 'select(.notification_type == "idle_prompt") | ._ts' | sed -n "${1}p"; }
_ups_ts() { events UserPromptSubmit '._ts' | tail -n1; }
_stop_ts() { events Stop '._ts' | tail -n1; }
# _ms <from> <to>: milliseconds between two spy stamps
_ms() { python3 -c 'import sys; print(int((float(sys.argv[2]) - float(sys.argv[1])) * 1000))' "$1" "$2"; }
_idles() { nevents Notification 'select(.notification_type == "idle_prompt")'; }
s_idle_after_block() {
  e2e_setup
  jq '.messageIdleNotifThresholdMs = 5000' "$HOME/.claude.json" > "$E/c.json" && mv "$E/c.json" "$HOME/.claude.json"
  e2e_launch
  turn "warm up"
  e2e_wait 20 _at_least_idles 1
  local d; d="$(_ms "$(_stop_ts)" "$(_idle_ts 1)")"
  ok "messageIdleNotifThresholdMs in ~/.claude.json sets the idle_prompt delay (5 s, not the 60 s default)" test "$d" -ge 4500 -a "$d" -lt 15000
  note "turn end -> idle_prompt: $d ms (threshold 5000)"
  # a blocked command 2 s into the idle time: the idle_prompt that comes is timed from the command
  turn "second"
  sleep 2
  submit "/smart-compact-pause"
  e2e_wait 20 _at_least_idles 2
  ok "an idle_prompt comes after a blocked command sent before the turn's idle_prompt" test "$(_idles)" -ge 2
  d="$(_ms "$(_ups_ts)" "$(_idle_ts 2)")"
  ok "...timed from the blocked command, not from the turn's end" test "$d" -ge 4500
  note "blocked command -> idle_prompt: $d ms; turn end -> idle_prompt: $(_ms "$(_stop_ts)" "$(_idle_ts 2)") ms"
  # a blocked command after this idle time's idle_prompt has already come: another one comes
  sleep 1
  submit "/smart-compact-pause"
  e2e_wait 20 _at_least_idles 3
  ok "an idle_prompt comes again after a blocked command sent once idle_prompt has come" test "$(_idles)" -ge 3
  d="$(_ms "$(_ups_ts)" "$(_idle_ts 3)")"
  note "second blocked command -> idle_prompt: $d ms"
  ok "...again timed from the blocked command" test "$d" -ge 4500
  ok "nothing reached the model but the two turns" test "$(turns | wc -l)" = 2
}
_at_least_idles() { [ "$(_idles)" -ge "$1" ]; }

# ---- claude run in GNU screen without the launcher: no tmux, so no auto-compact ----
s_screen_no_tmux() {
  e2e_setup; e2e_launch screen
  ok "SessionStart says smart compact is off (not in tmux)" screen_has "smart-compact: disabled (not in tmux)"
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":3'
  submit "RUNTOOL please"; sleep 1
  lit "screen draft"; sleep 0.5
  threshold
  e2e_wait 40 _switched_once || bad "$SCEN" "switch" "none in 40 s"
  e2e_wait 20 idle || true
  ok "switched once, directly" test "$(switched)" = 1
  ok "no compact" test "$(compacts)" = 0
  ok "the draft is still in the box" box_is "screen draft"
  ok "the draft was never submitted" turns_lack "screen draft"
}
_switched_once() { [ "$(switched)" -ge 1 ]; }
# the same with TMUX passed on into screen: the tmux pane is an ancestor of claude while screen's
# attacher runs, but no key may go to it (it shows whichever screen window is current)
s_screen_in_tmux_no_keys() {
  e2e_setup; e2e_launch screen-in-tmux
  local cp; cp="$(pgrep -x claude | head -1)"
  ok "claude has the pane's TMUX and STY" bash -c "tr '\\0' '\\n' < /proc/$cp/environ | grep -q '^TMUX_PANE=' && tr '\\0' '\\n' < /proc/$cp/environ | grep -q '^STY='"
  ok "SessionStart says smart compact is off (not in tmux)" screen_has "smart-compact: disabled (not in tmux)"
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":3'
  submit "RUNTOOL please"; sleep 1
  lit "screen draft"; sleep 0.5
  threshold
  e2e_wait 40 _switched_once || bad "$SCEN" "switch" "none in 40 s"
  e2e_wait 20 idle || true
  ok "switched once, directly" test "$(switched)" = 1
  ok "no compact" test "$(compacts)" = 0
  ok "the draft is still in the box" box_is "screen draft"
  ok "the draft was never submitted" turns_lack "screen draft"
}

# ---- the stash is taken: the draft is sent, its hook blocks it, /compact runs after it (spec F, #133) ----
# The draft goes in after the user's own stash; once the flow is over the box must hold the draft exactly as typed
# (placeholders and their numbers too), the stash must still be stashed (popped into the cleared box at the end),
# no request may carry either, and the compact must have run once.
_png() { python3 - "$1" <<'PY2'
import struct, sys, zlib
w = h = 8
raw = b"".join(b"\x00" + b"\xff\x00\x00" * w for _ in range(h))
ch = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + ch(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                              + ch(b"IDAT", zlib.compress(raw)) + ch(b"IEND", b""))
PY2
}
# a clipboard that holds a PNG, for Ctrl+V
fake_clip() {
  _png "$E/img.png"
  cat > "$E/bin/xclip" <<'XC'
#!/bin/bash
case " $* " in
  *" TARGETS "*) printf 'TARGETS\nimage/png\n' ;;
  *" image/png "*) cat "$HOME/e2e/img.png" ;;
  *) exit 1 ;;
esac
XC
  chmod +x "$E/bin/xclip"
}
_rows12() { local i; for i in $(seq 1 12); do printf 'pasted row %s\n' "$i"; done; }
d_single() { lit "DRAFT single line"; }
d_multi() { lit "DRAFT line one"; key M-Enter; lit "line two"; key M-Enter; lit "line three"; }
d_paste() { lit "DRAFT before "; tpaste "$(_rows12)"; sleep 0.5; lit " after"; }
d_image() { lit "DRAFT look "; key C-v; sleep 1.2; lit " please"; }
d_mixed() { lit "DRAFT rich "; tpaste "$(_rows12)"; sleep 0.5; lit " pic "; key C-v; sleep 1.2; lit " end"; }
stash_it() { lit "STASH saved draft"; sleep 0.3; key C-s; sleep 0.5; }
# _sd_setup <busy|idle> <draft fn> [stash|nostash]: the session, the stash, the draft; WANT is the box as typed.
# busy: a turn runs a tool (its PreToolUse starts the flow). idle: a background shell's notice starts it.
_sd_setup() {
  e2e_setup; fake_clip
  [ -z "${SD_ENV:-}" ] || echo "export $SD_ENV" >> "$E/env.sh"
  e2e_launch
  if [ "$1" = busy ]; then
    big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":6'
    submit "RUNTOOL please"; sleep 0.5
  else
    big_context '"tool_when":"BGRUN","tool_input":{"command":"sleep 8","description":"bg","run_in_background":true}'
    turn "BGRUN please"
  fi
  [ "${3:-stash}" = nostash ] || stash_it
  "$2"; sleep 0.6
  WANT="$(box)"
  ok "the user's own stash shows the draft stashed hint" bash -c "[ '${3:-stash}' = nostash ] || tmux capture-pane -p -t $PANE | grep -q 'draft stashed'"
  snap before
  threshold
}
# stash_peek: what the stash holds, popped into the box once it is cleared (destroys the box)
stash_peek() { key C-e; local i; for i in $(seq 1 30); do key C-u; done; sleep 0.4; key C-s; sleep 0.6; box; }
# _sd_check [stash|nostash]: the four things every scenario checks once the flow is over
_sd_check() {
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  sleep 2; e2e_wait 20 idle
  snap after
  eq "the draft is back in the box exactly as typed" "$WANT" "$(box)"
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the draft never reached the model" bash -c '! grep -qF "DRAFT " "$1"' _ "$E/requests.log"
  ok "the stash never reached the model" bash -c '! grep -qF "STASH saved" "$1"' _ "$E/requests.log"
  ok "the hook kept a backup of the draft" bash -c 'grep -qF "DRAFT " /tmp/claude-$(id -u)/*/*/smart-compact-draft-sent.*.json'
  if [ "${2:-}" = payload ]; then _sd_payload; return; fi
  if [ "${1:-stash}" = nostash ]; then eq "nothing is stashed" "" "$(stash_peek)"
  else eq "the user's own stash is still stashed" "STASH saved draft" "$(stash_peek)"; fi
}
# _sd_payload: the draft put back still carries its pasted text and its image: submitted now, the prompt holds the
# 12 pasted rows, and the request the mock gets holds them and an image block (2.1.346's payload had no
# attachments field, so the image is checked in the request); that submit brings the user's stash back into the box
_sd_payload() {
  local n p; n="$(nevents UserPromptSubmit)"
  key Enter
  wait_event 20 UserPromptSubmit $((n + 1)) || bad "$SCEN" "resubmit" "no UserPromptSubmit"
  p="$(events UserPromptSubmit | tail -n1)"
  ok "the put-back draft still holds its pasted text" bash -c 'jq -r .prompt <<<"$1" | grep -q "<pasted_content" && jq -r .prompt <<<"$1" | grep -q "pasted row 12"' _ "$p"
  e2e_wait 20 idle
  ok "the request of that submit carries the pasted rows and an image block" _last_req_rich
  eq "that submit brought the user's own stash back into the box" "STASH saved draft" "$(box)"
}
s_send_draft_single_busy() { _sd_setup busy d_single; _sd_check; }
s_send_draft_multi_busy() { _sd_setup busy d_multi; _sd_check; }
s_send_draft_paste_busy() { _sd_setup busy d_paste; _sd_check; }
s_send_draft_image_busy() { _sd_setup busy d_image; _sd_check; }
s_send_draft_mixed_busy() { _sd_setup busy d_mixed; _sd_check stash payload; }
s_send_draft_single_idle() { _sd_setup idle d_single; _sd_check; }
s_send_draft_multi_idle() { _sd_setup idle d_multi; _sd_check; }
s_send_draft_paste_idle() { _sd_setup idle d_paste; _sd_check; }
s_send_draft_image_idle() { _sd_setup idle d_image; _sd_check; }
s_send_draft_mixed_idle() { _sd_setup idle d_mixed; _sd_check stash payload; }
# the stash slot is empty: no hint, so the draft is stashed with Ctrl+S as before (nothing to send)
s_send_draft_no_stash() {
  _sd_setup busy d_mixed nostash
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  e2e_wait 20 _restore_done || true; e2e_wait 20 idle
  snap after
  eq "the draft is back in the box exactly as typed" "$WANT" "$(box)"
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the draft never reached the model" bash -c '! grep -qF "DRAFT " "$1"' _ "$E/requests.log"
  eq "nothing is stashed" "" "$(stash_peek)"
}
# the box cannot be read the moment the draft has gone out (clock-mode, entered by the spy as the draft's hook starts):
# the flow pauses, `smart-compact status` says the box is not understood, nothing is compacted; out of clock-mode it goes on
_status_unsure() { smart-compact status 2>/dev/null | grep -q '看不懂輸入框'; }
s_send_draft_pause() {
  _sd_setup busy d_single
  printf 'tmux clock-mode -t %s\n' "$PANE" > "$E/on-draft"
  wait_event 30 UserPromptSubmit 3 || bad "$SCEN" "draft" "its UserPromptSubmit never came"
  e2e_wait 10 _state_has '^box_wait_pid=[1-9]' || true
  sleep 2
  snap paused
  ok "paused: the pane is in clock-mode" test "$(tmux display -p -t "$PANE" '#{pane_mode}')" = clock-mode
  ok "paused: box_wait_pid is set" _state_has '^box_wait_pid=[1-9]'
  ok "paused: smart-compact status says the box is not understood" _status_unsure
  ok "paused: nothing compacted, nothing switched" test "$(compacts)/$(switched)" = 0/0
  tmux copy-mode -q -t "$PANE"
  _sd_check
}
# ---- a draft taller than the box (15 lines, `↑ N more` on the top border) ----
# boxv: the borders and the rows the box shows (box() needs the ❯ row, which is scrolled out here)
boxv() { cap | python3 -c '
import sys
L = sys.stdin.read().split("\n")
r = [i for i, l in enumerate(L) if l.startswith("──")]
t, b = r[-2], r[-1]
print("top=" + L[t].strip("─ ") + " bottom=" + L[b].strip("─ "))
for l in L[t + 1:b]: print(l[2:].rstrip())'; }
_tall() { lit "$1"; key M-Enter; local i; for i in $(seq 2 15); do lit "line $i"; [ "$i" -lt 15 ] && key M-Enter; done; }
d_tall() { _tall "DRAFT first line"; }
d_tall_clear() { _tall "/clear DRAFT first line"; }
# a 15-line draft that does not start with /: its first row is read (the cursor moved up and back), then it is sent,
# blocked and put back whole: submitted at the end, the prompt is the 15 lines
s_send_draft_tall() {
  _sd_setup busy d_tall
  local want; want="$(boxv)"
  ok "the draft is taller than the box" grep -qE '↑ [0-9]+ more' "$E/snap-before.txt"
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  sleep 2; e2e_wait 20 idle
  snap after
  eq "the box shows what it showed before" "$want" "$(boxv)"
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the draft never reached the model" bash -c '! grep -qF "DRAFT " "$1"' _ "$E/requests.log"
  local n; n="$(nevents UserPromptSubmit)"
  key Enter
  wait_event 20 UserPromptSubmit $((n + 1)) || bad "$SCEN" "resubmit" "no UserPromptSubmit"
  eq "the draft put back is all 15 lines" "$(jq -n --arg p "DRAFT first line$(printf '\nline %s' $(seq 2 15))" '$p')" "$(events UserPromptSubmit .prompt | tail -n1)"
}
# a 15-line draft whose hidden first row starts with /clear: Enter would clear the conversation (a built-in command
# never reaches UserPromptSubmit), so it is not sent: the flow waits for the box (smart-compact status says so), the
# draft stays in the box as it was, nothing is cleared or compacted
s_send_draft_tall_clear() {
  _sd_setup busy d_tall_clear
  local want; want="$(boxv)"
  wait_event 30 PreToolUse 1 || bad "$SCEN" "PreToolUse" "none in 30 s"
  sleep 8; e2e_wait 20 idle
  snap after
  ok "the flow waits for the box (box_wait_pid)" _state_has '^box_wait_pid=[1-9]'
  ok "smart-compact status says the box is not understood" _status_unsure
  eq "the box shows what it showed before" "$want" "$(boxv)"
  ok "the draft was never submitted" test "$(events UserPromptSubmit .prompt | grep -c 'DRAFT first line')" = 0
  ok "nothing cleared: no SessionStart from /clear" test "$(events SessionStart 'select(.source == "clear")' | wc -l)" = 0
  ok "nothing compacted" test "$(compacts)" = 0
  ok "the /clear never reached the model" bash -c '! grep -qF "DRAFT first line" "$1"' _ "$E/requests.log"
}

# the user types right after the draft went out (a turn runs, so the stash hint stays): no Ctrl+S, the flow pauses; then
# the user presses Esc while it is paused, as one does to get rid of something unexpected. The draft must neither reach
# the model nor be lost (back in the box, or at least in the hook's backup)
s_send_draft_pause_esc() {
  _sd_setup busy d_single
  printf 'tmux send-keys -t %s -l "user typed"\n' "$PANE" > "$E/on-draft"
  wait_event 30 UserPromptSubmit 3 || bad "$SCEN" "draft" "its UserPromptSubmit never came"
  e2e_wait 10 _state_has '^box_wait_pid=[1-9]' || true
  sleep 1.5
  snap paused
  ok "paused under the hint: no Ctrl+S, the stash hint is still there" screen_has "draft stashed"
  ok "paused: box_wait_pid is set" _state_has '^box_wait_pid=[1-9]'
  key Escape
  sleep 4
  snap after-esc
  note "after Esc the box holds: $(box | paste -sd'|')"
  note "after Esc: compacts=$(compacts) switched=$(switched) phase=$(state | sed -n 's/^phase=//p')"
  e2e_wait 60 _settled || true
  sleep 2; e2e_wait 20 idle
  snap after
  note "at the end the box holds: $(box | paste -sd'|'); compacts=$(compacts) switched=$(switched)"
  ok "the draft never reached the model" bash -c '! grep -qF "DRAFT " "$1"' _ "$E/requests.log"
  ok "the stash never reached the model" bash -c '! grep -qF "STASH saved" "$1"' _ "$E/requests.log"
  ok "the draft is not lost: it is in the box" bash -c 'grep -qF "DRAFT single line" <<<"$1"' _ "$(box)"
  # (Esc cancels the draft's hook and Claude Code submits it again: that submit must be taken as the draft too, not
  # kept as a blocked prompt that the forced flow would send after its compact)
  ok "Claude Code submitted the draft again after Esc (the premise of putting the mark back)" test "$(events UserPromptSubmit .prompt | grep -cx '"DRAFT single line"')" -ge 2
  ok "the draft submitted again after Esc was blocked as the draft" bash -c '! grep -q "完成後會自動送出這則 prompt。.*Original prompt: DRAFT" "$1"' _ "$E/debug.txt"
}
_last_req_rich() {
  python3 - "$E/requests.log" <<'PY2'
import json, sys
last = None
for l in open(sys.argv[1], encoding="utf-8"):
    b = json.loads(l).get("body")
    if isinstance(b, dict) and b.get("tools"):
        last = b
c = [m for m in last["messages"] if m["role"] == "user"][-1]["content"]
c = c if isinstance(c, list) else [{"type": "text", "text": c}]
ok = any(x.get("type") == "image" for x in c) and any("pasted row 12" in (x.get("text") or "") for x in c)
sys.exit(0 if ok else 1)
PY2
}
# (the flow is over one way or the other: compacted, or switched directly)
_settled() { [ "$(switched)" -ge 1 ]; }

# the turn ends while the draft's hook waits: the flow starts with a box it cannot read (clock-mode), so its follower
# sends the draft once the box is back; the spy puts the pane into clock-mode again as the draft's hook starts, which
# pauses the follower until the turn is over, then it goes on
s_send_draft_turn_ends() {
  _sd_setup busy d_single
  tmux clock-mode -t "$PANE"
  wait_event 30 PreToolUse 1 || bad "$SCEN" "PreToolUse" "none in 30 s"
  sleep 1
  printf 'tmux clock-mode -t %s\n' "$PANE" > "$E/on-draft"
  tmux copy-mode -q -t "$PANE"
  e2e_wait 20 _draft_ups || bad "$SCEN" "draft" "its UserPromptSubmit never came"
  local n; n="$(nevents Stop)"
  wait_event 40 Stop $((n + 1)) || bad "$SCEN" "Stop" "the turn did not end"
  sleep 1
  ok "the turn ended while the draft's hook waited: nothing compacted yet" test "$(compacts)" = 0
  tmux copy-mode -q -t "$PANE"
  _sd_check
}
_draft_ups() { events UserPromptSubmit .prompt | grep -c DRAFT; }
# the hook's wait is over while the flow is paused (SMART_COMPACT_SEND_WAIT_SEC=8): the draft is blocked, never sent,
# and the flow gives the compact up and switches directly
s_send_draft_timeout() {
  SD_ENV=SMART_COMPACT_SEND_WAIT_SEC=8 _sd_setup busy d_single
  printf 'tmux clock-mode -t %s\n' "$PANE" > "$E/on-draft"
  e2e_wait 30 _switched_once || bad "$SCEN" "switch" "none in 30 s"
  tmux copy-mode -q -t "$PANE"
  sleep 3; e2e_wait 20 idle
  snap after
  ok "switched once, no compact" test "$(compacts)/$(switched)" = 0/1
  ok "the draft never reached the model" bash -c '! grep -qF "DRAFT " "$1"' _ "$E/requests.log"
  eq "the draft is back in the box" "$WANT" "$(box)"
  if grep -q "did not release the draft" "$E/debug.txt"; then pass "$SCEN" "the hook's note is in the debug log"
  else note "the hook's stderr note is not in the debug log"; fi
}

# ---- tmux's copy mode (#128): the forced flow leaves it and goes on as with any box ----
s_forced_copy_mode() {
  e2e_setup; e2e_launch
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":3'
  submit "RUNTOOL please"; sleep 1
  lit "my draft text"; sleep 0.5
  tmux copy-mode -t "$PANE"; tmux send-keys -t "$PANE" -X scroll-up
  threshold
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  e2e_wait 20 _restore_done || true
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the copy mode was left" test "$(tmux display -p -t "$PANE" '#{pane_in_mode}')" = 0
  ok "no box follower: the flow did not wait for the box" bash -c '! grep -q "box follower started" <(cat /tmp/claude-$(id -u)/*/*/smart-compact-restore.log)'
  ok "the draft is back in the box as it was" box_is "my draft text"
  ok "the draft was never submitted" turns_lack "my draft text"
}

# ---- an open dialog: no Ctrl+S, no /compact until it is gone (spec, dialog section) ----
s_dialog_draft() {
  e2e_setup
  jq '.permissions.allow = ["Bash(sleep:*)"]' "$CL/settings.json" > "$E/s.json" && mv "$E/s.json" "$CL/settings.json"
  e2e_launch
  big_context '"tool_when":"DIALOG","tool_cmd":"touch /tmp/e2e-dialog","delay":1'
  submit "DIALOG please"
  e2e_wait 15 screen_has "Do you want to proceed" \
    || bad "$SCEN" "dialog" "never opened"
  threshold
  lit "late prompt"; sleep 0.4; key Enter; sleep 1   # queued above the dialog; UserPromptSubmit fires now
  lit "a draft"; sleep 6
  ok "while the dialog is open: no switch" test "$(switched)" = 0
  ok "while the dialog is open: no /compact" test "$(compacts)" = 0
  ok "while the dialog is open: the draft stays in the box (no Ctrl+S)" box_is "a draft"
  ok "while the dialog is open: it is still open" screen_has "Do you want to proceed"
  key Escape
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  sleep 3; e2e_wait 10 idle
  ok "after Esc: compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  eq "the blocked prompt came back under the stashed draft: the box differs, nothing resubmitted" $'a draft\nlate prompt' "$(box)"
  ok "the blocked prompt never reached the model" turns_lack "late prompt"
}

# ---- an input box the forced flow cannot read when it starts (#116): it waits, then types /compact ----
# tmux's clock-mode makes the box unsure (copy mode would be left, #128; `send-keys -X cancel` cannot leave
# clock-mode). The flow starts all the same (queued, the stop request goes out), types nothing and switches
# nothing while the box cannot be read, and its follower types /compact once the mode is left; then the flow
# goes on as always (compact, switch, 繼續).
_state_has() { state | grep -Eq "$1"; }
# req_has <text>: some request the mock got carries <text> (anywhere in its body)
req_has() {
  python3 - "$E/requests.log" "$1" <<'PY'
import json, sys
for l in open(sys.argv[1], encoding="utf-8"):
    if sys.argv[2] in json.dumps(json.loads(l).get("body"), ensure_ascii=False):
        sys.exit(0)
sys.exit(1)
PY
}
s_forced_unsure_box() {
  e2e_setup; e2e_launch
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":3'
  submit "RUNTOOL please"; sleep 1
  tmux clock-mode -t "$PANE"
  threshold
  wait_event 20 PreToolUse 1 || bad "$SCEN" "PreToolUse" "none in 20 s"
  sleep 6
  snap unsure
  ok "while the box cannot be read: no switch" test "$(switched)" = 0
  ok "while the box cannot be read: no /compact" test "$(compacts)" = 0
  ok "while the box cannot be read: the pane is still in clock-mode" test "$(tmux display -p -t "$PANE" '#{pane_mode}')" = clock-mode
  ok "the flow waits (queued or stopping) with a follower" _state_has '^phase=(queued|stopping)$'
  ok "...whose pid is in box_wait_pid" _state_has '^box_wait_pid=[1-9]'
  local stop; stop="$(H SMART_COMPACT_STOP_TEXT)"
  ok "the agent got the stop request" req_has "${stop:0:12}"
  tmux copy-mode -q -t "$PANE"
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  sleep 3; e2e_wait 20 idle
  snap after
  ok "after the clock-mode: compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the follower typed the /compact (restore log)" bash -c 'grep -q "/compact typed" <(cat /tmp/claude-$(id -u)/*/*/smart-compact-restore.log)'
  ok "繼續 reached the model after the compact" turns_have '"繼續"'
  ok "the flow is over (standby)" _state_has '^phase=standby$'
}

# ---- a prompt sent while a turn runs: UserPromptSubmit at Enter, the hook sees it queued ----
# (#106, story 43) The box reads queued (Claude Code draws the prompt as queued while its hook runs), and
# the forced flow queues its /compact behind it all the same instead of switching at once. The prompt is
# blocked and kept, the running turn gets the stop request with its next tool event, the /compact runs
# once that turn is over, and after the switch the prompt goes back by the blocked prompt's rules.
# first_line <text>: the line of requests.log where <text> first shows up (0: never)
first_line() { grep -n -m1 -F "$1" "$E/requests.log" 2>/dev/null | cut -d: -f1 || true; }
compact_line() { grep -n -m1 'TEXT ONLY' "$E/requests.log" 2>/dev/null | cut -d: -f1 || true; }
s_busy_prompt() {
  e2e_setup; e2e_launch
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 8","delay":0'
  submit "RUNTOOL please"; sleep 2.5
  threshold
  local n; n="$(nevents UserPromptSubmit)"
  submit "busy prompt"; sleep 1.5
  snap blocked
  note "1.5 s after the busy prompt's Enter the box holds: $(box | paste -sd'|')"
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  wait_event 20 UserPromptSubmit $((n + 2)) || true
  sleep 2; e2e_wait 20 idle
  snap after
  ok "compacted once (the /compact queued behind the prompt ran after the turn)" test "$(compacts)" = 1
  ok "switched once" test "$(switched)" = 1
  ok "the hook got the prompt twice: blocked at Enter, then resubmitted" test "$(events UserPromptSubmit .prompt | grep -cxF '"busy prompt"')" = 2
  eq "the prompt reached the model once, as the last turn" '"busy prompt"' "$(turns | grep -F 'busy prompt')"
  ok "the prompt reached the model only after the compact" test "$(first_line 'busy prompt')" -gt "$(compact_line)"
  ok "the box is empty afterwards" box_empty
}
# (#106) a message the user queued before the flow starts, then the prompt that starts it: the queued message
# reaches the model first, the /compact after it (not merged into it), then the blocked prompt goes back.
# (2.1.346 hands a message queued during a tool call to the running turn with that tool's result, as "The user
# sent a new message while you were working: …", not as a turn of its own: the first run of this scenario saw it)
s_busy_queued_ahead() {
  e2e_setup; e2e_launch
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 10","delay":0'
  submit "RUNTOOL please"; sleep 2.5
  submit "queued first"; sleep 1
  threshold
  submit "trigger prompt"; sleep 1.5
  snap blocked
  note "after the trigger prompt's Enter: $(cap | grep -E 'Queued|queued first|trigger prompt' | paste -sd'|')"
  wait_event 80 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 80 s"
  sleep 3; e2e_wait 20 idle
  snap after
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  note "the queued message reached the model as: $(turns | grep -F 'queued first' | cut -c1-80)"
  ok "the queued message reached the model once" test "$(turns | grep -cF 'queued first')" = 1
  eq "the blocked prompt was the last turn, once" '"trigger prompt"' "$(turns | grep -F 'trigger prompt')"
  eq "...and the last turn of all" '"trigger prompt"' "$(turns | tail -n1)"
  ok "the queued message went before the compact" test "$(first_line 'queued first')" -lt "$(compact_line)"
  ok "the trigger prompt went after it" test "$(first_line 'trigger prompt')" -gt "$(compact_line)"
  ok "the box is empty afterwards" box_empty
}

# ---- a box taller than the screen: `↑ N more` / `↓ N more` on its borders ----
# _mux <function> [args]: one of the library's readers on the real pane
_mux() { bash -c 'source "$1"; shift; "$@"' _ "$CL/smart-compact-common.sh" "$@"; }
_sock() { tmux display -p '#{socket_path}'; }
_pane() { tmux display -p -t "$PANE" '#{pane_id}'; }
_type_lines() { local i; for i in $(seq 1 "$1"); do lit "line $i"; [ "$i" -lt "$1" ] && key M-Enter; done; sleep 0.8; }
s_probe_overflow() {
  e2e_setup; e2e_launch
  _type_lines 40
  snap bottom
  local top; top="$(cap | grep -E '^─+ ↑ [0-9]+ more ─' | head -n1)"
  ok "the top border reads '─── ↑ 30 more ───'" test "$(sed -E 's/^(─+) (↑ [0-9]+ more) ─+$/\1 \2/' <<<"$top")" = "─── ↑ 30 more"
  eq "the hooks read it as a draft" draft "$(_mux __mux_inputbox_state tmux "$(_sock)" "$(_pane)")"
  eq "__mux_box_read: no hint, overflow, no paste; the rows shown" "0 1 0|line 31" "$(_mux __mux_box_read "$(_sock)" "$(_pane)" | head -n2 | paste -sd'|')"
  local i; for i in $(seq 1 25); do key Up; done; sleep 0.6
  snap middle
  ok "scrolled up: '↑ 9 more' on the top border, '↓ 21 more' on the bottom one" \
    bash -c 'grep -qE "^─+ ↑ 9 more ─" "$1" && grep -qE "^─+ ↓ 21 more ─" "$1"' _ "$E/snap-middle.txt"
  eq "scrolled up: still read as a draft that is not whole" "draft 0 1 0" \
    "$(_mux __mux_inputbox_state tmux "$(_sock)" "$(_pane)") $(_mux __mux_box_read "$(_sock)" "$(_pane)" | head -n1)"
  note "bottom: $(grep -E '↑|↓' "$E/snap-bottom.txt" | sed -E 's/ ─+$//' | paste -sd'|')  middle: $(grep -E '↑|↓' "$E/snap-middle.txt" | sed -E 's/ ─+$//' | paste -sd'|')"
}
# the forced flow meets a draft taller than the screen: stashed anyway (not readable whole, so not
# compared), compacted, the draft comes back
s_forced_overflow_draft() {
  e2e_setup; e2e_launch
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":10'
  submit "RUNTOOL please"; sleep 1
  _type_lines 40
  ok "the draft overflows the box" screen_has "↑ 30 more"
  threshold
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  e2e_wait 20 _restore_done || true
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the draft is back (its last rows on screen)" screen_has "line 40"
  ok "the restore log says it came back, not compared" bash -c 'grep -q "not compared: it was not readable whole" <(cat /tmp/claude-$(id -u)/*/*/smart-compact-restore.log)'
  ok "the draft was never submitted" turns_lack "line 40"
}

# ---- a manual /compact after the user took the planned flow over (story 4): the planned query switches ----
# The planned flow is seeded in continuing (its 繼續 typed), the user's own words take it over (standby with the
# takeover's suppress), and the user's /compact then switches like the flow's compact, with no 繼續. A /compact
# before the takeover, in plain standby, switches nothing. The accounts have emails, so the suppress names a
# real account and window, and plan tiers, so the planned query can say `switch 2`.
_cur() { bash -c 'source "$1"; "$2" current' _ "$E/env.sh" "$CL/hwap-helper.sh"; }
s_takeover_manual_compact() {
  e2e_setup
  e2e_usage 50
  jq '.accounts[0].email = "one@e2e.test" | .accounts[1].email = "two@e2e.test"' "$E/cswap.json" > "$E/c.json" && mv "$E/c.json" "$E/cswap.json"
  mkdir -p "$HOME/.local/share/claude-swap/configs"
  local n
  for n in 1 2; do
    printf '{"oauthAccount":{"userRateLimitTier":"default_claude_max_5x"}}\n' > "$HOME/.local/share/claude-swap/configs/.claude-config-$n-e2e.json"
  done
  e2e_launch
  turn "warm up"
  submit "/compact"
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  sleep 2; e2e_wait 20 idle
  ok "a /compact in plain standby compacts and switches nothing" test "$(compacts)/$(switched)" = 1/0
  local key r5 f
  read -r _ key _ r5 _ <<< "$(_cur)"
  note "helper current: key=$key r5=$r5"
  f="$(ls /tmp/claude-"$(id -u)"/*/*/smart-compact-state)"
  printf '%s\n' phase=continuing kind=planned "phase_at=$(date +%s)" "armed_key=$key" armed_win=5h "armed_resets=$r5" > "$f.tmp" && mv "$f.tmp" "$f"
  turn "let me look at something first"
  ok "the user's words took the flow over (standby, the takeover's suppress)" _state_has '^phase=standby$'
  ok "...with suppress_takeover=1" _state_has '^suppress_takeover=1$'
  ok "...for the active account" _state_has "^suppress_key=$key\$"
  submit "/compact"
  wait_event 40 PostCompact 2 || bad "$SCEN" "PostCompact" "no second one in 40 s"
  sleep 3; e2e_wait 20 idle
  snap after
  ok "the /compact after the takeover compacted once more and switched once" test "$(compacts)/$(switched)" = 2/1
  ok "account 2 is active afterwards" test "$(jq -r '.accounts[] | select(.active) | .number' "$E/cswap.json")" = 2
  ok "no 繼續 reached the model" turns_lack '"繼續"'
  ok "the flow is back in standby" _state_has '^phase=standby$'
  ok "...with the takeover's suppress as it was" _state_has '^suppress_takeover=1$'
  ok "the box is empty afterwards" box_empty
}

# ---- measurements ----
# _bst: one line about the box now: cursor (x,y), the box's first row on screen, the markers, the rows shown
_bst() {
  local s cy cx; s="$(cap)"; read -r cx cy <<< "$(tmux display -p -t "$PANE" '#{cursor_x} #{cursor_y}')"
  python3 - "$cx" "$cy" <<PY
import sys
L = """$s""".split("\n")
rules = [i for i, l in enumerate(L) if l.startswith("──")]
top, bot = rules[-2], rules[-1]
rows = [l[2:].rstrip() for l in L[top + 1:bot]]
mk = lambda l: l.strip("─ ").strip()
print("cur=(%s,%s) first=%d n=%d top=[%s] bot=[%s] rows=%s" % (sys.argv[1], sys.argv[2], top + 1, len(rows), mk(L[top]), mk(L[bot]), "|".join(rows)))
PY
}
s_probe_box_scroll() {
  e2e_setup; e2e_launch
  _type_lines 40
  note "A0 bottom: $(_bst)"
  local i
  for i in 1 2 3 9 10 11 12 20 30 38 39; do
    while [ "${_up:-0}" -lt "$i" ]; do key Up; _up=$(( ${_up:-0} + 1 )); done; sleep 0.4
    note "A up=$i: $(_bst)"
  done
  for i in 1 5 10 20 39; do
    while [ "${_dn:-0}" -lt "$i" ]; do key Down; _dn=$(( ${_dn:-0} + 1 )); done; sleep 0.4
    note "A down=$i: $(_bst)"
  done
  key C-e; sleep 0.3; note "B C-e: $(_bst)"
  for i in 1 2 3 4 5 6; do key C-u; sleep 0.4; note "B C-u x$i: $(_bst)"; done
  key C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u; sleep 0.6; note "B C-u x26: $(_bst)"
  # C: three lines, cursor in the middle row; Down, C-e, 5 C-u
  key C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u; sleep 0.6
  note "C cleared first: $(_bst)"
  lit "alpha one"; key M-Enter; lit "beta two"; key M-Enter; lit "gamma three"; sleep 0.3; key Up Left Left; sleep 0.3
  note "C before: $(_bst)"
  key Down C-e C-u C-u C-u C-u C-u; sleep 0.5
  note "C after Down C-e 5xC-u: $(_bst)"
  # D: wrapped logical lines in an overflowing box (does N more count screen rows?)
  for i in 1 2 3 4 5 6; do lit "w$i $(printf 'word%.0s ' $(seq 1 30))end$i"; [ "$i" -lt 6 ] && key M-Enter; done; sleep 0.8
  note "D bottom: $(_bst)"
  key Up; sleep 0.3; note "D up1: $(_bst)"
  key Up; sleep 0.3; note "D up2: $(_bst)"
  key Down Down; sleep 0.3; key C-e; sleep 0.3; note "D back, C-e: $(_bst)"
  key C-u; sleep 0.4; note "D C-u x1: $(_bst)"
  key C-u; sleep 0.4; note "D C-u x2: $(_bst)"
  key C-u; sleep 0.4; note "D C-u x3: $(_bst)"
  # E: send-keys -X cancel outside and inside copy mode
  key C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u; sleep 0.5
  lit "zz"; sleep 0.3
  tmux send-keys -t "$PANE" -X cancel; note "E cancel outside copy mode: rc=$? box=$(box | paste -sd'|') mode=$(tmux display -p -t "$PANE" '#{pane_in_mode}')"
  tmux copy-mode -t "$PANE"; sleep 0.3; note "E in copy mode: mode=$(tmux display -p -t "$PANE" '#{pane_in_mode}')"
  tmux send-keys -t "$PANE" -X cancel; sleep 0.3; note "E cancel inside: rc=$? mode=$(tmux display -p -t "$PANE" '#{pane_in_mode}') box=$(box | paste -sd'|')"
  tmux copy-mode -t "$PANE"; tmux send-keys -t "$PANE" -X scroll-up; tmux send-keys -t "$PANE" -X scroll-up; sleep 0.3
  note "E scrolled copy mode: mode=$(tmux display -p -t "$PANE" '#{pane_in_mode}') scroll=$(tmux display -p -t "$PANE" '#{scroll_position}')"
  tmux send-keys -t "$PANE" -X cancel; sleep 0.3; note "E cancel scrolled: mode=$(tmux display -p -t "$PANE" '#{pane_in_mode}') box=$(box | paste -sd'|')"
  # F: how long Claude Code takes to redraw the box after one Ctrl+U (each key sent once the last one showed)
  key C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u C-u; sleep 0.5
  _type_lines 30; local before t0 ms all='' max=0
  for i in $(seq 1 20); do
    before="$(cap)"; t0=$(date +%s%N); key C-u
    while [ "$(cap)" = "$before" ] && [ $(( ($(date +%s%N) - t0) / 1000000 )) -lt 5000 ]; do :; done
    ms=$(( ($(date +%s%N) - t0) / 1000000 )); all+=" $ms"; [ "$ms" -le "$max" ] || max=$ms
  done
  note "F redraw after one Ctrl+U (ms):$all (max $max)"
  pass "$SCEN" "measured"
}
s_probe_long_line() {
  e2e_setup; e2e_launch
  lit "$(printf 'x%.0s' $(seq 801))"; sleep 0.8
  if box | grep -q '\[Pasted text'; then note "send-keys -l of 801 characters became a placeholder: $(box)"
  else note "send-keys -l of 801 characters went in as text ($(box | tr -d '\n' | wc -c) characters in the box)"; fi
  pass "$SCEN" "measured"
}

case "$SCEN" in
  list) declare -F | sed -n 's/^declare -f s_//p' | tr _ - ;;
  '') echo "usage: scenarios.sh <name>|list" >&2; exit 2 ;;
  *) f="s_${SCEN//-/_}"; declare -F "$f" >/dev/null || { echo "no scenario $SCEN" >&2; exit 2; }
     "$f"; e2e_teardown ;;
esac
