# The scenarios of smart-compact-e2e.sh, run inside the container: `bash scenarios.sh <name>`
# (or `list`). Each one starts from a fresh container, so a scenario sets up everything itself.
# Rows are `PASS [scenario] what` / `FAIL [scenario] what -> got`, measurements `NOTE [scenario] …`.
source /repo/tests/roles/claude_code/smart-compact-e2e/lib.sh
source /repo/tests/roles/claude_code/smart-compact-e2e/pin-lib.sh
# LOG_SH, the real log.sh that writes every progress file here
TESTS_DIR=/repo/tests
source "$TESTS_DIR/lib/progress.sh"
SCEN="${1:-}"
L_REPO=/repo/ansible/roles/claude_code/files

# The text of a smart compact library variable (the hook's own strings, so rows follow them)
H() { bash -c '. "$1"; . "$2"; printf %s "${!3}"' _ "$CL/hooks/smart-compact-planned.sh" "$CL/hooks/smart-compact-forced.sh" "$1"; }
submit() {
  lit "$1"
  if [[ "$1" == /* ]]; then
    sleep 0.3
  else
    e2e_wait 10 box_is "$1" || bad "$SCEN" "input redraw" "typed prompt not visible"
  fi
  key Enter
}
screen_has() { cap | grep -q "$1"; }
wait_ui() { e2e_wait 10 "$@" || bad "$SCEN" "input redraw" "condition did not become true: $1"; }
box_matches() { [[ "$(box)" =~ $1 ]]; }
turns_have() { turns | grep -qF "$1"; }
turns_lack() { ! turns | grep -qF "$1"; }
# A turn that makes the transcript look big enough for the forced flow (__context_ready)
big_context() {
  ctl '{"input_tokens":210000}'
  turn "warm up" >/dev/null || bad "$SCEN" "warm up" "no Stop"
  e2e_wait 15 idle || bad "$SCEN" "warm up" "box did not settle"
  ctl "{\"input_tokens\":210000${1:+,$1}}"
}
# A gated RUNTOOL request must be in progress before we manipulate its input box.
start_gated_turn() {
  submit "RUNTOOL please"
  e2e_wait 15 test -e "$E/tool.go.waiting" || bad "$SCEN" "busy turn" "no tool request at the gate"
  e2e_wait 15 busy || bad "$SCEN" "busy turn" "not busy"
}
release_tool() { touch "$E/tool.go"; }
# The 5-hour window crosses the gate's threshold: the gate's helper now says `switch 2`
threshold() { e2e_usage 97; }
# requests_since <n>: main-loop requests the mock got after line <n> of its log
nreq() { wc -l < "$E/requests.log"; }

# ---- forced flow, Ctrl+S stash (story 2) ----
s_forced_draft() {
  e2e_setup; e2e_launch
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","tool_gate":"tool.go"'
  start_gated_turn
  lit "my draft text"; wait_ui box_is "my draft text"
  threshold; release_tool
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  e2e_wait 20 _restore_done || true
  ok "the forced flow compacted once (queued /compact ran after the turn)" test "$(compacts)" = 1
  ok "the account was switched once, after the compact" test "$(switched)" = 1
  ok "繼續 went out past the draft (#135)" e2e_wait 30 _cont_sent
  e2e_wait 30 idle
  ok "the draft is back in the box as it was" box_is "my draft text"
  ok "the draft was never submitted" turns_lack "my draft text"
  ok "the follower compared it (restore log)" bash -c 'grep -q "the draft is back in the input box" <(cat /tmp/claude-$(id -u)/*/*/smart-compact-restore.log)'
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
  [ -z "$2" ] || eq "the prompt was resubmitted once, exactly as typed" "$2" "$(turns | tail -n +2)"
  ok "the box is empty afterwards" box_empty
}
s_blocked_multiline() {
  _blocked 'lit "first line of the prompt"; key M-Enter; lit "second line"; key M-Enter; lit "third"' \
    '"first line of the prompt\nsecond line\nthird"'
}
CJK_P="a$(printf '中%.0s' $(seq 48))文字 then some english words 混合的中文句子，標點符號也算寬字元。再來一段很長的中文讓它換行換行換行換行換行換行換行換行換行換行換行換行換行換行換行換行換行。"
s_blocked_cjk() {
  _blocked 'lit "$CJK_P"' "$(jq -n --arg p "$CJK_P" '$p')"
}
s_blocked_paste() {
  _blocked 'lit "before "; tpaste $'"'"'p1\np2\np3\np4\np5'"'"'; sleep 0.4; lit " after"' ''
  # (#136) the placeholder Claude Code put back is compared as the paste: resubmitted as it was
  eq "the resubmitted prompt is the blocked one, paste included" "$(events UserPromptSubmit .prompt | sed -n 2p)" "$(events UserPromptSubmit .prompt | tail -n1)"
  ok "the model got the paste once" test "$(turns | grep -c 'p1\\np2\\np3\\np4\\np5')" = 1
}
# (#136) a blocked prompt with an image: Claude Code puts it back with its [Image #N], compared loosely,
# resubmitted with the image
s_blocked_image() {
  e2e_setup; e2e_launch
  _png "$HOME/work/pic.png"
  big_context
  threshold
  lit "look at "; tpaste "$HOME/work/pic.png"; sleep 0.6; lit " please"; sleep 0.5
  local n; n="$(nevents UserPromptSubmit)"
  key Enter
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  wait_event 20 UserPromptSubmit $((n + 2)) || true
  e2e_wait 10 idle
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  eq "resubmitted as it was" '"look at [Image #1] please"' "$(events UserPromptSubmit .prompt | tail -n1)"
  ok "the model got the image" _has_image
  ok "the box is empty afterwards" box_empty
}
_has_image() { all_blocks | grep -q 'user:image'; }
_blocks_have() { all_blocks | grep -q "$1"; }
# (#136) a blocked slash command with an image: Claude Code does not put it back, the hook types it and
# pastes the image's path where [Image #N] was; the model gets the image
s_blocked_slash_image() {
  e2e_setup
  mkdir -p "$CL/commands"; printf 'Echo this: $ARGUMENTS\n' > "$CL/commands/echo.md"
  e2e_launch
  _png "$HOME/work/pic.png"
  big_context
  threshold
  lit "/echo look at "; sleep 0.3; tpaste "$HOME/work/pic.png"; sleep 0.6; lit " please"; sleep 0.5
  local n; n="$(nevents UserPromptSubmit)"
  key Enter
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  wait_event 20 UserPromptSubmit $((n + 2)) || true
  e2e_wait 10 idle
  snap after
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  local got; got="$(events UserPromptSubmit .prompt | tail -n1)"
  ok "resubmitted: the command, the text around the image, a new [Image #N] where it was" \
    bash -c '[[ "$1" =~ ^\"/echo\ look\ at\ \[Image\ \#[0-9]+\]\ please\"$ ]]' _ "$got"
  note "resubmitted prompt: $got (attachments: $(events UserPromptSubmit '.attachments // [] | length' | tail -n1))"
  ok "the model got the image" _has_image
  ok "the model got the command's text" _blocks_have 'Echo this: look at \[Image #[0-9]*\] please'
  ok "the box is empty afterwards" box_empty
}
# (#136 review) two images, the second pasted in front of the first: each goes back where its [Image #N] was
s_blocked_slash_two_images() {
  e2e_setup
  mkdir -p "$CL/commands"; printf 'Echo this: $ARGUMENTS\n' > "$CL/commands/echo.md"
  e2e_launch
  _png "$HOME/work/a.png" 255; _png "$HOME/work/b.png" 10
  big_context
  threshold
  lit "/echo mid "; tpaste "$HOME/work/a.png"; sleep 0.6; key C-a; sleep 0.3; key Right Right Right Right Right Right; sleep 0.3
  tpaste "$HOME/work/b.png"; sleep 0.6; lit " start "; sleep 0.5
  snap before
  local n; n="$(nevents UserPromptSubmit)"
  key Enter
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  wait_event 20 UserPromptSubmit $((n + 2)) || true
  e2e_wait 10 idle
  local first got sd
  first="$(events UserPromptSubmit .prompt | sed -n "$((n + 1))p")"
  got="$(events UserPromptSubmit .prompt | tail -n1)"
  note "blocked: $first resubmitted: $got"
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "resubmitted with two images" bash -c '[[ "$1" =~ ^\"/echo\ \[Image\ \#[0-9]+\]\ start\ mid\ \[Image\ \#[0-9]+\]\"$ ]]' _ "$got"
  sd="$(dirname "$(ls -d /tmp/claude-$(id -u)/*/*/images)")"
  local k1 k2; k1="$(sed 's/[^#]*#\([0-9]*\).*/\1/' <<< "$got")"; k2="$(sed 's/.*#\([0-9]*\).*/\1/' <<< "$got")"
  eq "the first [Image #N] is image b, as before" "$(sha256sum < "$HOME/work/b.png")" "$(sha256sum < "$(ls "$sd"/images/"$k1".* | head -n1)")"
  eq "the second is image a" "$(sha256sum < "$HOME/work/a.png")" "$(sha256sum < "$(ls "$sd"/images/"$k2".* | head -n1)")"
}
# (#136 review) a blocked slash command with list items and a line ending in ;: typed back, `- ` lines and the ;
# included (tmux reads a piece starting with - as a flag and a ; ending it as a separator)
s_blocked_slash_bullets() {
  e2e_setup
  mkdir -p "$CL/commands"; printf 'Echo this: $ARGUMENTS\n' > "$CL/commands/echo.md"
  e2e_launch
  big_context
  threshold
  lit "/echo items"; key M-Enter; tmux send-keys -t "$PANE" -l -- "- one"; key M-Enter
  tmux send-keys -t "$PANE" -l -- "- two"; tmux send-keys -t "$PANE" -H 3b; sleep 0.5
  snap before
  local n; n="$(nevents UserPromptSubmit)"
  key Enter
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  wait_event 20 UserPromptSubmit $((n + 2)) || true
  e2e_wait 10 idle
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  eq "the blocked command was the one typed" '"/echo items\n- one\n- two;"' "$(events UserPromptSubmit .prompt | sed -n "$((n + 1))p")"
  eq "resubmitted as it was" '"/echo items\n- one\n- two;"' "$(events UserPromptSubmit .prompt | tail -n1)"
  ok "the model got the expanded command" _blocks_have 'Echo this: items'
  ok "the box is empty afterwards" box_empty
}
# (#136, tmux role) every scenario runs under the tmux role's tmux.conf (extended keys, passthrough) by default; these
# run the blocked-prompt ones without it, so M-Enter, bracketed paste and Enter are checked both ways
s_notmuxconf_blocked_multiline() { E2E_TMUX_CONF=0 s_blocked_multiline; ok "the server ran with extended-keys off" _extkeys_off; }
s_notmuxconf_blocked_paste() { E2E_TMUX_CONF=0 s_blocked_paste; ok "the server ran with extended-keys off" _extkeys_off; }
s_notmuxconf_blocked_slash_image() { E2E_TMUX_CONF=0 s_blocked_slash_image; ok "the server ran with extended-keys off" _extkeys_off; }
s_notmuxconf_blocked_slash_bullets() { E2E_TMUX_CONF=0 s_blocked_slash_bullets; ok "the server ran with extended-keys off" _extkeys_off; }
_extkeys_off() { [ "$(tmux show -sv extended-keys 2>/dev/null)" = off ]; }
# (#143) Claude Code reads its keys late, as on a busy machine: it is stopped for 1 s from the moment a hook
# types /compact. A CR read together with that text becomes a newline in the box and nothing runs, so the
# CR has to wait until the box shows the text.
_slow_read_tmux() {
  cat > "$E/bin/tmux" <<WRAP
#!/bin/bash
last="\${!#}"
if [[ " \$* " == *" send-keys "* ]]; then
  if [[ "\$last" == '/compact '* ]] && pid="\$(pgrep -x claude | head -1)" && [ -n "\$pid" ]; then
    kill -STOP "\$pid"
    for i in 1 2 3 4 5 6 7 8 9 10; do grep -q '^State:.*T' "/proc/\$pid/status" && { echo "\$EPOCHREALTIME stopped" >> "$E/slow-read"; break; }; sleep 0.02; done
    ( sleep 1; kill -CONT "\$pid"; echo "\$EPOCHREALTIME resumed" >> "$E/slow-read" ) >/dev/null 2>&1 &
  elif [ "\$last" = \$'\\r' ]; then
    # (what the box held when the CR went out: the hook must have seen /compact there, not given up waiting)
    if /usr/bin/tmux capture-pane -p -t "$PANE" | grep -q '❯.*/compact '; then seen=shown; else seen=unseen; fi
    echo "\$EPOCHREALTIME cr \$seen" >> "$E/slow-read"
  fi
fi
exec /usr/bin/tmux "\$@"
WRAP
  chmod +x "$E/bin/tmux"
}
# the first CR after the stop: "after" when Claude Code had been resumed by then
_slow_read_cr() { awk '$2 == "stopped" { s = 1 } s && $2 == "resumed" { r = 1 } s && $2 == "cr" { print (r ? "after" : "before"); exit }' "$E/slow-read" 2>/dev/null; }
s_slow_read_compact() {
  e2e_setup; _slow_read_tmux; E2E_NO_EXEC=1 e2e_launch
  big_context
  threshold
  lit "a prompt on a busy machine"; wait_ui box_is "a prompt on a busy machine"
  local n; n="$(nevents UserPromptSubmit)"
  key Enter
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  wait_event 20 UserPromptSubmit $((n + 2)) || true
  e2e_wait 10 idle
  ok "Claude Code was stopped while the hook typed /compact" grep -q ' stopped$' "$E/slow-read"
  eq "the CR went out only once Claude Code was running again" after "$(_slow_read_cr)"
  eq "the box showed the whole /compact line when the CR went out (seen, not the wait running out)" shown "$(awk '$2 == "cr" { print $3; exit }' "$E/slow-read")"
  note "stop, resume, CR: $(awk '{ printf "%s %s; ", $2, $1 }' "$E/slow-read")"
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  eq "the blocked prompt was resubmitted once, exactly as typed" '"a prompt on a busy machine"' "$(turns | tail -n +2)"
  ok "the box is empty afterwards" box_empty
}
# (#136) a long blocked slash command is typed back in pieces, so it goes back as a command, not a paste
s_blocked_slash_long() {
  e2e_setup
  mkdir -p "$CL/commands"; printf 'Echo this: $ARGUMENTS\n' > "$CL/commands/echo.md"
  e2e_launch
  big_context
  threshold
  local y; y="$(printf 'y%.0s' $(seq 900))"
  # (typed in pieces a moment apart: one burst of ~800 characters would go in as a paste)
  local i; lit "/echo "; for ((i = 0; i < 900; i += 100)); do lit "${y:i:100}"; sleep 0.3; done; lit " end"; sleep 0.5
  local n; n="$(nevents UserPromptSubmit)"
  key Enter
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  wait_event 20 UserPromptSubmit $((n + 2)) || true
  e2e_wait 10 idle
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  eq "resubmitted as the same command" "$(jq -n --arg p "/echo $y end" '$p')" "$(events UserPromptSubmit .prompt | tail -n1)"
  ok "the model got the expanded command" _blocks_have 'Echo this: yyyy'
}

# ---- /smart-compact-pause: blocked by the hook, extra text typed back (story 20) ----
s_pause_typeback() {
  e2e_setup; e2e_launch
  turn "warm up"
  lit "/smart-compact-p"; wait_ui screen_has "/smart-compact-pause .*先不要 compact"
  ok "the frontmatter-only skill is offered in the / menu with its description" screen_has "/smart-compact-pause .*先不要 compact"
  key C-u; wait_ui box_empty; key Escape; wait_ui box_empty
  local n; n="$(nreq)"
  lit "/smart-compact-pause extra words"; wait_ui box_is "/smart-compact-pause extra words"; key Enter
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
  lit "/smart-compact-pause line one"; key M-Enter; lit "line two"; wait_ui box_is $'/smart-compact-pause line one\nline two'; key Enter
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
  wait_ui screen_has "smart-compact: disabled (not in tmux)"
  ok "SessionStart says smart compact is off (not in tmux)" screen_has "smart-compact: disabled (not in tmux)"
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","tool_gate":"tool.go"'
  start_gated_turn
  lit "screen draft"; wait_ui box_is "screen draft"
  threshold; release_tool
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
  wait_ui screen_has "smart-compact: disabled (not in tmux)"
  ok "SessionStart says smart compact is off (not in tmux)" screen_has "smart-compact: disabled (not in tmux)"
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","tool_gate":"tool.go"'
  start_gated_turn
  lit "screen draft"; wait_ui box_is "screen draft"
  threshold; release_tool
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
d_single() { lit "DRAFT single line"; wait_ui box_is "DRAFT single line"; }
d_multi() { lit "DRAFT line one"; key M-Enter; lit "line two"; key M-Enter; lit "line three"; wait_ui box_is $'DRAFT line one\nline two\nline three'; }
d_paste() {
  lit "DRAFT before "; tpaste "$(_rows12)"
  wait_ui box_matches '^DRAFT before \[Pasted text #[0-9]+ \+11 lines\]$'
  lit " after"; wait_ui box_matches '^DRAFT before \[Pasted text #[0-9]+ \+11 lines\] after$'
}
d_image() {
  lit "DRAFT look "; key C-v
  wait_ui box_matches '^DRAFT look \[Image #[0-9]+\]$'
  lit " please"; wait_ui box_matches '^DRAFT look \[Image #[0-9]+\] please$'
}
d_mixed() {
  local prefix='^DRAFT rich \[Pasted text #[0-9]+ \+11 lines\]'
  lit "DRAFT rich "; tpaste "$(_rows12)"; wait_ui box_matches "$prefix"'$'
  lit " pic "; key C-v; wait_ui box_matches "$prefix"' pic \[Image #[0-9]+\]$'
  lit " end"; wait_ui box_matches "$prefix"' pic \[Image #[0-9]+\] end$'
}
stash_it() {
  lit "STASH saved draft"; wait_ui box_is "STASH saved draft"
  key C-s; wait_ui box_empty; wait_ui screen_has "draft stashed"
}
# _sd_setup <busy|idle> <draft fn> [stash|nostash]: the session, the stash, the draft; WANT is the box as typed.
# busy: a turn runs a tool (its PreToolUse starts the flow). idle: a background shell's notice starts it.
_sd_setup() {
  e2e_setup; fake_clip
  [ -z "${SD_ENV:-}" ] || echo "export $SD_ENV" >> "$E/env.sh"
  e2e_launch
  if [ "$1" = busy ]; then
    big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","tool_gate":"tool.go","result_gate":"result.go"'
    start_gated_turn
  else
    big_context '"tool_when":"BGRUN","tool_input":{"command":"sleep 8","description":"bg","run_in_background":true}'
    turn "BGRUN please"
  fi
  [ "${3:-stash}" = nostash ] || stash_it
  "$2"
  WANT="$(box)"
  ok "the user's own stash shows the draft stashed hint" bash -c "[ '${3:-stash}' = nostash ] || tmux capture-pane -p -t $PANE | grep -q 'draft stashed'"
  snap before
  threshold
  if [ "$1" = busy ]; then
    case "$SCEN" in
      send-draft-turn-ends|send-draft-pause|send-draft-pause-esc) ;;
      send-draft-timeout) touch "$E/result.go" ;;
      *) release_tool; touch "$E/result.go" ;;
    esac
  fi
}
# stash_peek: what the stash holds, popped into the box once it is cleared (destroys the box)
stash_peek() { key C-e; local i; for i in $(seq 1 30); do key C-u; done; sleep 0.4; key C-s; sleep 0.6; box; }
# _sd_check [stash|nostash]: the four things every scenario checks once the flow is over
_sd_check() {
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  _sd_continued
  eq "the draft is back in the box exactly as typed" "$WANT" "$(box)"
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the draft never reached the model" bash -c '! grep -qF "DRAFT " "$1"' _ "$E/requests.log"
  ok "the stash never reached the model" bash -c '! grep -qF "STASH saved" "$1"' _ "$E/requests.log"
  [ "${1:-stash}" = nostash ] || ok "the hook kept a backup of the draft" bash -c 'grep -qF "DRAFT " /tmp/claude-$(id -u)/*/*/smart-compact-draft-sent.*.json'
  if [ "${2:-}" = payload ]; then _sd_payload; return; fi
  if [ "${1:-stash}" = nostash ]; then eq "nothing is stashed" "" "$(stash_peek)"
  else eq "the user's own stash is still stashed" "STASH saved draft" "$(stash_peek)"; fi
}
# _sd_continued: the follower that sends 繼續 past the draft is done, 繼續 reached the model, and that turn is over
_cont_sent() { turns | grep -qx '"繼續"'; }
# _cont_over: a Stop came after 繼續's UserPromptSubmit (the mock answers late, so the request alone is too early)
_cont_over() {
  local c s
  c="$(events UserPromptSubmit 'select(.prompt == "繼續") | ._ts' | tail -n1)"; s="$(events Stop '._ts' | tail -n1)"
  [ -n "$c" ] && [ -n "$s" ] && python3 -c 'import sys; sys.exit(0 if float(sys.argv[2]) > float(sys.argv[1]) else 1)' "$c" "$s"
}
_sd_continued() {
  e2e_wait 30 _restore_done || note "restore log: $(restore_log | tail -n 3 | paste -sd'|'); state: $(state | grep -E '^(phase|kind|interrupted|box_wait_pid)=' | paste -sd' ')"
  ok "繼續 reached the model after the compact" e2e_wait 30 _cont_sent
  e2e_wait 40 _cont_over || note "no Stop after 繼續"
  if [ "${1:-}" = tall ]; then
    e2e_wait 30 _tall_cont_idle || bad "$SCEN" "tall idle" "the continued turn did not settle"
  else
    e2e_wait 30 idle || bad "$SCEN" "idle" "the continued turn did not settle"
  fi
  snap after
}
# _sd_payload: the draft put back still carries its pasted text and its image: submitted now, the prompt holds the
# 12 pasted rows, and the request the mock gets holds them and an image block (2.1.346's payload had no
# attachments field, so the image is checked in the request); that submit brings the user's stash back into the box
_sd_payload() {
  local n p stops; n="$(nevents UserPromptSubmit)"; stops="$(nevents Stop)"
  key Enter
  wait_event 20 UserPromptSubmit $((n + 1)) || bad "$SCEN" "resubmit" "no UserPromptSubmit"
  p="$(events UserPromptSubmit | tail -n1)"
  ok "the put-back draft still holds its pasted text" bash -c 'jq -r .prompt <<<"$1" | grep -q "<pasted_content" && jq -r .prompt <<<"$1" | grep -q "pasted row 12"' _ "$p"
  wait_event 30 Stop $((stops + 1)) || bad "$SCEN" "resubmit" "the draft turn did not end"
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
# the stash slot is empty: no hint, so the draft is stashed with Ctrl+S as before (nothing to send), and 繼續 too
# goes out past it with Ctrl+S (#135)
s_send_draft_no_stash() {
  _sd_setup busy d_mixed nostash
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  _sd_continued
  eq "the draft is back in the box exactly as typed" "$WANT" "$(box)"
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the draft never reached the model" bash -c '! grep -qF "DRAFT " "$1"' _ "$E/requests.log"
  eq "nothing is stashed" "" "$(stash_peek)"
}
# a nudge (#134): another session's gate types /compact into this idle session, whose box holds a draft under the
# user's own stash. It is sent the same way (the nudge runs outside this Claude Code, as __round_nudge does from a gate
# of another session): this session's hook blocks the draft, /compact runs, the draft is back as typed, the stash stashed
_board() { printf '%s/smart-compact-round' "/tmp/claude-$(id -u)"; }
_nudge() { SMART_COMPACT_SELF=nudger bash -c 'source "$1"; __round_nudge "$(date +%s)"' _ "$CL/smart-compact-common.sh"; }
_round_clear() { bash -c 'source "$1"; __round_clear' _ "$CL/smart-compact-common.sh"; }
s_nudge_send_draft() {
  local sid b
  e2e_setup; e2e_launch
  big_context
  stash_it; d_single
  WANT="$(box)"
  snap before
  sid="$(events SessionStart .session_id | tail -n1 | tr -d '"')"
  printf 'started %s\n' "$(date +%s)" > "$(_board)"
  _nudge
  b="$(cat "$(_board)" 2>/dev/null)"
  # (its PreCompact may have turned sent into compacting already)
  ok "the board has this session sent" grep -Eq "^session $sid (sent|compacting) " <<<"$b"
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  _round_clear
  e2e_wait 20 box_is "$WANT" || bad "$SCEN" "draft restore" "draft not visible"
  e2e_wait 20 idle || bad "$SCEN" "idle" "box did not settle"
  snap after
  eq "the draft is back in the box exactly as typed" "$WANT" "$(box)"
  ok "compacted once, no switch" test "$(compacts)/$(switched)" = 1/0
  ok "the draft never reached the model" bash -c '! grep -qF "DRAFT " "$1"' _ "$E/requests.log"
  ok "the stash never reached the model" bash -c '! grep -qF "STASH saved" "$1"' _ "$E/requests.log"
  ok "the hook kept a backup of the draft" bash -c 'grep -qF "DRAFT " /tmp/claude-$(id -u)/*/*/smart-compact-draft-sent.*.json'
  # (the PostCompact hook that deletes it may still be running when the box looks done)
  e2e_wait 10 bash -c '! ls /tmp/claude-$(id -u)/*/*/smart-compact-draft 2>/dev/null | grep -q .'
  ok "no draft file is left for a comparison" bash -c '! ls /tmp/claude-$(id -u)/*/*/smart-compact-draft 2>/dev/null | grep -q .'
  eq "the user's own stash is still stashed" "STASH saved draft" "$(stash_peek)"
}
# a draft under the user's own stash that starts like a prompt Claude Code submits itself: sent, this session's hook would
# let it through to the model, so the nudge presses nothing. Once a space comes before it the hook gets that space too
# and blocks it, so the next nudge sends it like any draft
s_nudge_send_handback_draft() {
  local d='[Cross-session delivery notice] DRAFT why did I get this' b
  e2e_setup; e2e_launch
  big_context
  stash_it
  lit "$d"; wait_ui box_is "$d"
  b="started $(date +%s)"
  printf '%s\n' "$b" > "$(_board)"
  _nudge
  sleep 2
  snap untouched
  eq "nothing is on the board for this session" "$b" "$(cat "$(_board)")"
  ok "the draft is in the box as typed" box_is "$d"
  ok "nothing was submitted or compacted" test "$(events UserPromptSubmit .prompt | grep -c DRAFT)/$(compacts)" = 0/0
  key C-a; lit " "; wait_ui box_is " $d"
  _nudge
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  _round_clear
  e2e_wait 20 box_is " $d" || bad "$SCEN" "draft restore" "draft not visible"
  e2e_wait 20 idle || bad "$SCEN" "idle" "box did not settle"
  snap after
  ok "with a space before it: compacted once, the draft is back in the box" test "$(compacts)/$(box)" = "1/ $d"
  ok "the draft never reached the model" bash -c '! grep -qF "DRAFT " "$1"' _ "$E/requests.log"
  eq "the user's own stash is still stashed" "STASH saved draft" "$(stash_peek)"
}
# (#146) text typed into the box while the compact runs keeps the stashed draft in the stash (spike 2026-12-23, the only
# case seen to do that). It needs an idle compact (a /compact queued behind a turn brings the stash back at once), which
# a nudge gives: the draft is stashed with Ctrl+S, /compact runs at once, the user types meanwhile. The follower presses
# no Ctrl+S over the typing, the note says how to get the draft back, and doing that brings it back
s_nudge_stash_typed_during_compact() {
  e2e_setup; e2e_launch
  big_context '"compact_delay":6'
  lit "my draft text"; wait_ui box_is "my draft text"
  printf 'started %s\n' "$(date +%s)" > "$(_board)"
  _nudge
  wait_event 40 PreCompact 1 || bad "$SCEN" "PreCompact" "none in 40 s"
  sleep 1; lit "TYPED"
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  _round_clear
  e2e_wait 40 _restore_done || bad "$SCEN" "follower" "not done in 40 s"
  e2e_wait 20 idle
  snap after
  ok "compacted once" test "$(compacts)" = 1
  ok "the follower said the draft stayed in the stash and how to get it back" bash -c 'grep -q "the draft stayed in the stash: empty the input box, then Ctrl+S" <(cat /tmp/claude-$(id -u)/*/*/smart-compact-restore.log)'
  ok "the typed text is alone in the box" box_is "TYPED"
  ok "neither the draft nor the typed text reached the model" eval 'turns_lack "my draft text" && turns_lack TYPED'
  key C-u; e2e_wait 10 box_empty || bad "$SCEN" "clear the box" "box not empty"
  key C-s
  ok "emptying the box and Ctrl+S bring the draft back (it was not overwritten)" e2e_wait 10 box_is "my draft text"
}
# (#134 review) after a nudge sent the draft, this session is held in PostCompact until the round ends; the user then submits
# a prompt taller than the box. Measured: Claude Code queues it until PostCompact is over (its UserPromptSubmit does not run
# during the hold, so the hold does not block it) and the submit brings the user's own stash back into the box. Once the
# round ends the prompt goes out as typed, and the stash, still in the box, never reaches the model
# _busy_peer: a second, fake session the round still waits for (a live process with a session record, a big hot transcript,
# a tmux target and `compacting` on the board), so this session's PostCompact holds until the board is cleared. Being
# compacting, it does not hold the nudge back. The board is written here
_busy_peer() {
  local p st now ts
  sleep 600 & p=$!; echo "$p" > "$E/peer.pid"
  st="$(awk '{ sub(/^.*\) /, ""); split($0, f, " "); print f[20] }' /proc/$p/stat)"
  now="$(date +%s)" ts="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
  mkdir -p "$CL/sessions" "$CL/projects/-peer" "/tmp/claude-$(id -u)/-peer/peer1"
  printf '{"pid":%s,"sessionId":"peer1","cwd":"/tmp","procStart":"%s","entrypoint":"cli","status":"busy"}\n' "$p" "$st" > "$CL/sessions/$p.json"
  printf '{"type":"api-request","timestamp":"%s","querySource":"repl_main_thread"}\n{"type":"assistant","isSidechain":false,"timestamp":"%s","message":{"usage":{"input_tokens":300000}}}\n' "$ts" "$ts" > "$CL/projects/-peer/peer1.jsonl"
  printf 'mux=tmux /nonexistent %%99\n' > "/tmp/claude-$(id -u)/-peer/peer1/smart-compact-state"
  printf 'started %s\nsession peer1 compacting %s\n' "$now" "$now" > "$(_board)"
}
_box_has_stash() { boxv | grep -qF "STASH saved draft"; }
s_nudge_send_hold_prompt() {
  local i n
  e2e_setup; e2e_launch
  big_context
  stash_it; d_single
  _busy_peer
  # (with the account still usable the held gate's planned check would end the round at once: past the threshold it waits)
  threshold
  _nudge
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  sleep 2
  key C-e; for i in $(seq 1 30); do key C-u; done; sleep 0.4
  n="$(nevents UserPromptSubmit)"
  _tall "HOLD first line"; sleep 0.5; key Enter
  sleep 3
  snap held
  note "box while held: $(boxv | paste -sd'|')"
  ok "held: the prompt's UserPromptSubmit has not run" test "$(nevents UserPromptSubmit)" = "$n"
  ok "held: the prompt is queued" screen_has 'Queued'
  ok "held: the submit brought the user's stash back into the box" _box_has_stash
  # (the peer goes first: past the threshold, a gate would start a round again that waits for it)
  kill "$(cat "$E/peer.pid")" 2>/dev/null; _round_clear
  wait_event 30 UserPromptSubmit $((n + 1)) || bad "$SCEN" "prompt" "its UserPromptSubmit never came after the round"
  sleep 3; e2e_wait 20 idle
  snap after
  ok "the prompt reached the model once, as typed" test "$(turns | grep -c 'HOLD first line')" = 1
  ok "the stash never reached the model" bash -c '! grep -qF "STASH saved" "$1"' _ "$E/requests.log"
  ok "the draft never reached the model" bash -c '! grep -qF "DRAFT " "$1"' _ "$E/requests.log"
}
# an idle session gets a nudge's compact, then two reports from another real Claude Code session (SendMessage). The test
# presses no key in it: a report has to start the turn by itself. The second one comes with the account over the
# threshold, so it starts the forced flow, and still has to reach the model.
# The peer runs without hooks: events.log then holds only this session's events, and past the threshold no gate
# blocks the peer's own prompt.
_report() {  # <name> <text> [<gate>]: the peer sends the text to the session of that name, once the gate file is there
  ctl "$(jq -nc --arg to "$1" --arg m "$2" --arg g "${3:-}" '{input_tokens: 210000, tool_when: "SENDREPORT", tool_name: "SendMessage",
    tool_input: {to: $to, summary: "owner report", message: $m}} + (if $g != "" then {tool_gate: $g} else {} end)')"
  PANE=peer submit "SENDREPORT please"
}
# _got_report <text>: a request to the model held another session's message with this text
_got_report() { grep -Eq "<cross-session-message [^>]*>.{1,4}$1" "$E/requests.log"; }
_dirty() { state | sed -n 's/^dirty=//p'; }
s_nudge_peer_report() {
  local sid name d n
  e2e_setup; e2e_launch
  big_context
  sid="$(events SessionStart .session_id | tail -n1 | tr -d '"')"
  name="$(jq -r --arg s "$sid" 'select(.sessionId == $s) | .name' "$CL"/sessions/*.json)"
  printf '{"disableAllHooks":true}\n' > "$E/peer-settings.json"
  PANE=peer E2E_ARGS="--settings $E/peer-settings.json" e2e_launch || { bad "$SCEN" "peer" "did not start"; return; }
  printf 'started %s\n' "$(date +%s)" > "$(_board)"
  _nudge
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  _round_clear
  e2e_wait 20 idle || bad "$SCEN" "idle" "box did not settle"
  e2e_wait 20 _state_has '^phase=standby$' || bad "$SCEN" "standby" "$(state | grep ^phase=)"
  ok "the nudge compacted it once" test "$(compacts)" = 1
  ok "the compact's instructions say why and what to keep" grep -Eq '這次 compact 是因為這台機器要切換帳號.*每一個還在等使用者回答的問題' <(grep 'TEXT ONLY' "$E/requests.log")
  ok "the compact's instructions do not tell it to stop" bash -c '! grep "TEXT ONLY" "$1" | grep -Eq "不要開始|等使用者的下一個指令"' _ "$E/requests.log"
  d="$(_dirty)" n="$(nevents Stop)"
  _report "$name" "REPORT one is done"
  ok "the report started a turn by itself" wait_event 20 Stop $((n + 1))
  snap report-one
  ok "the model got the report" _got_report "REPORT one is done"
  ok "the hook got it with the tag first" test "$(events UserPromptSubmit .prompt | tail -n1 | cut -c1-24)" = '"<cross-session-message '
  eq "the planned flow did not take it as the user speaking" "$d" "$(_dirty)"
  e2e_wait 20 idle
  threshold
  _report "$name" "REPORT two is done"
  wait_event 40 PostCompact 2 || bad "$SCEN" "second PostCompact" "none in 40 s"
  ok "over the threshold the report still reached the model" _got_report "REPORT two is done"
  ok "繼續 went out after the forced compact" e2e_wait 30 _cont_sent
  e2e_wait 20 idle
  snap after
  ok "the forced flow compacted once more and switched once" test "$(compacts)/$(switched)" = 2/1
}
# _planned_peer: a session that has just ended a turn, and a peer that sends it a report once $E/report.go is there.
# Sets f, the session's state file.
_planned_peer() {
  local sid name
  e2e_setup
  jq '.messageIdleNotifThresholdMs = 5000' "$HOME/.claude.json" > "$E/c.json" && mv "$E/c.json" "$HOME/.claude.json"
  e2e_launch
  turn "warm up"
  sid="$(events SessionStart .session_id | tail -n1 | tr -d '"')"
  name="$(jq -r --arg s "$sid" 'select(.sessionId == $s) | .name' "$CL"/sessions/*.json)"
  f="$(ls /tmp/claude-"$(id -u)"/*/*/smart-compact-state)"
  printf '{"disableAllHooks":true}\n' > "$E/peer-settings.json"
  PANE=peer E2E_ARGS="--settings $E/peer-settings.json" e2e_launch || { bad "$SCEN" "peer" "did not start"; return 1; }
  _report "$name" "REPORT one is done" report.go
  e2e_wait 20 test -e "$E/report.go.waiting" || bad "$SCEN" "peer" "did not get to its SendMessage"
  turn "second"
  sleep 1   # (the Stop hook of that turn is over before the state is written)
}
# Another session's message wakes the agent while the planned flow is in stopped, and it answers in text without the
# marker, which takes longer than stopped's timeout (5 + 20 s). The flow still compacts at the next idle_prompt.
s_planned_peer_message() {
  local f n at
  _planned_peer || return
  at="$(date +%s)"
  { cat "$f"; printf '%s\n' phase=stopped kind=planned "phase_at=$at"; } > "$f.tmp" && mv "$f.tmp" "$f"
  n="$(nevents Stop)"
  ctl '{"delay": 27}'
  touch "$E/report.go"
  wait_event 50 Stop $((n + 1)) || bad "$SCEN" "Stop" "the message started no turn"
  ctl '{}'
  snap answered
  ok "the message reached the model" _got_report "REPORT one is done"
  ok "the answer took longer than stopped's timeout" test "$(_ms "$at" "$(_stop_ts)")" -gt 25000
  ok "it had no marker and no tool call" test "$(events Stop .last_assistant_message | tail -n1)/$(nevents PostToolUse)" = '"ok"/0'
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  ok "繼續 went out after the compact" e2e_wait 30 _cont_sent
  e2e_wait 20 idle
  snap after
  ok "compacted once, no suppress" test "$(compacts) $(state | grep -c '^suppress=1$')" = "1 0"
}
# A `!` command starts a turn with no UserPromptSubmit, and the user is there: the next idle_prompt compacts nothing.
s_planned_bang() {
  local f n i
  e2e_setup
  jq '.messageIdleNotifThresholdMs = 5000' "$HOME/.claude.json" > "$E/c.json" && mv "$E/c.json" "$HOME/.claude.json"
  e2e_launch
  turn "warm up"
  f="$(ls /tmp/claude-"$(id -u)"/*/*/smart-compact-state)"
  sleep 1   # (the Stop hook of that turn is over before the state is written)
  n="$(nevents Stop)" i="$(_idles)"
  { cat "$f"; printf '%s\n' phase=stopped kind=planned "phase_at=$(date +%s)"; } > "$f.tmp" && mv "$f.tmp" "$f"
  key '!'; sleep 0.3; lit "echo hello"; sleep 0.3; key Enter
  wait_event 20 Stop $((n + 1)) || bad "$SCEN" "Stop" "the command started no turn"
  ok "no UserPromptSubmit came with it" test "$(nevents UserPromptSubmit)" = 1
  e2e_wait 20 _at_least_idles $((i + 1)) || bad "$SCEN" "idle_prompt" "none after the command"
  sleep 3
  snap after
  ok "not compacted, waiting for the agent to stop again" test "$(compacts) $(nevents PreCompact) $(state | grep -cx phase=armed)" = "0 0 1"
}
# Esc runs no hook when it ends the turn a message started, and the user's `!` command after it is another turn: the
# next idle_prompt compacts nothing.
s_planned_esc_bang() {
  local f n i
  _planned_peer || return
  { cat "$f"; printf '%s\n' phase=stopped kind=planned "phase_at=$(date +%s)"; } > "$f.tmp" && mv "$f.tmp" "$f"
  n="$(nevents UserPromptSubmit)"
  ctl '{"delay": 20}'
  touch "$E/report.go"
  wait_event 20 UserPromptSubmit $((n + 1)) || bad "$SCEN" "message" "did not start a turn"
  sleep 2
  n="$(nevents Stop)" i="$(_idles)"
  key Escape
  e2e_wait 10 idle || bad "$SCEN" "Esc" "the turn went on"
  ctl '{}'
  ok "Esc ran no Stop, and the flow is still in stopped" test "$(nevents Stop) $(state | grep -cx phase=stopped)" = "$n 1"
  key '!'; sleep 0.3; lit "echo hello"; sleep 0.3; key Enter
  wait_event 20 Stop $((n + 1)) || bad "$SCEN" "Stop" "the command started no turn"
  e2e_wait 20 _at_least_idles $((i + 1)) || bad "$SCEN" "idle_prompt" "none after the command"
  sleep 3
  snap after
  ok "not compacted, waiting for the agent to stop again" test "$(compacts) $(nevents PreCompact) $(state | grep -cx phase=armed)" = "0 0 1"
}
# _unit_cost <percent>: what one unit took of the 5-hour window, for the budget at the 10 % used. (An account without an
# email has no key, and no budget.)
_unit_cost() {
  local key
  jq '.accounts |= map(.email = "account\(.number)@example.com")' "$E/cswap.json" > "$E/c.json" && mv "$E/c.json" "$E/cswap.json"
  key="$(source "$E/env.sh"; "$CL/hwap-helper.sh" current | cut -d' ' -f2)"
  printf '1\tL\t1\t%s\t10\t0\t10\t0\t0\t%s\t-\t1\t10\t0\t1\t10\t0\n' "$key" "$1" > "$(dirname "$(dirname "$f")")/smart-compact-unit-history"
}
# _answers <seconds:marker|text:...|tool:...|bg:...|agent:...>...: the agent's answers from now on, the last one again and
# again (a tool call, one in the background, a background subagent with that prompt); the answers of job_answers stay
MARK='[[STOP_FOR_COMPACT]]'
_answer_list() {
  local a w
  for a in "$@"; do
    w="${a#*:}"
    case "$w" in
      marker) w="$(jq -nc --arg t "$MARK" '{text: $t}')" ;;
      text:*) w="$(jq -nc --arg t "${w#text:}" '{text: $t}')" ;;
      tool:*) w="$(jq -nc --arg t "${w#tool:}" '{tool_cmd: $t}')" ;;
      bg:*) w="$(jq -nc --arg t "${w#bg:}" '{tool_name: "Bash", tool_input: {command: $t, description: "e2e", run_in_background: true}}')" ;;
      agent:*) w="$(jq -nc --arg t "${w#agent:}" '{tool_name: "Agent", tool_input: {prompt: $t, description: "e2e", subagent_type: "general-purpose", run_in_background: true}}')" ;;
    esac
    jq -c --argjson d "${a%%:*}" '. + {delay: $d}' <<< "$w"
  done | jq -sc .
}
_put_ctl() { jq -c --argjson a "$(_answer_list "${@:2}")" --argjson t "${TOKENS:-50}" "$1" "$E/ctl.json" > "$E/ctl.new" && mv "$E/ctl.new" "$E/ctl.json"; }
_answers() { _put_ctl '{input_tokens: $t, answers: $a, job_answers: (.job_answers // {})}' "$@"; }
_armed() { { cat "$f"; printf '%s\n' phase=armed kind=planned "phase_at=$(date +%s)" "$@"; } > "$f.tmp" && mv "$f.tmp" "$f"; }
_told() { req_has "$(H SMART_COMPACT_CANCEL_TEXT)"; }
_not_told() { ! _told; }
_last_stop() { events Stop '[.last_assistant_message, .stop_hook_active] | map(tostring) | join(" ")' | tail -n1 | tr -d '"'; }
_flow_over() { test "$(compacts) $(turns | grep -c '"繼續"') $(state | grep -cx -e phase=standby -e pending_inject= -e suppress=0)" = "0 0 3"; }
# _sent_on <stops before the marker's>: the agent stopped as it was told, and is sent on in the same turn
_sent_on() {
  local n="$1" i
  i="$(_idles)"
  wait_event 50 Stop $((n + 2)) || bad "$SCEN" "Stop" "$(nevents Stop) stops: the turn did not go on"
  eq "it stopped as it was told" "$MARK" "$(events Stop .last_assistant_message | sed -n "$((n + 1))p" | tr -d '"')"
  ok "the model was told of the cancel" _told
  ok "it went on in the same turn, with a tool call" test \
    "$(jq -r 'select(.hook_event_name == "Stop" or .hook_event_name == "PostToolUse") | .prompt_id' "$E/events.log" | tail -n 3 | sort -u | wc -l)/$(events PostToolUse .tool_input.command | tail -n1)" = '1/"echo went on"'
  eq "then it stopped as usual" "all done true" "$(_last_stop)"
  snap sent-on
  ok "the screen shows it as something the hook says, not as an error" screen_has "Stop hook says:"
  e2e_wait 20 _at_least_idles $((i + 1)) || bad "$SCEN" "idle_prompt" "none after the turn"
  sleep 2
  snap after
  ok "not compacted, no 繼續, the flow is over, no cancel left" _flow_over
}
_queue_cancel() { { grep -vx -e 'phase=.*' -e 'pending_inject=.*' "$f"; printf '%s\n' phase=standby kind= pending_inject=cancel; } > "$f.tmp" && mv "$f.tmp" "$f"; }
# _stop_before_cancel: a cancel is queued while the agent answers the report, as a subagent's call does, and the agent
# stops as it was told, with no tool call to bring it the cancel
_stop_before_cancel() {
  local n
  n="$(nevents Stop)"
  _answers 8:marker "0:tool:echo went on" "0:text:all done"
  touch "$E/report.go"
  e2e_wait 20 _got_report "REPORT one is done" || bad "$SCEN" "message" "did not reach the model"
  _queue_cancel
  ok "the agent had not stopped yet" test "$(nevents Stop)" = "$n"
  _sent_on "$n"
}
# _came_with <text> <other>: the main agent has <text>, and every request of its that holds it holds <other> too, so
# <other> did not come at a later hook
_came_with() { local all; all="$(_heard main "$1")"; [ "$all" -ge 1 ] && [ "$(_heard main "$1" "$2")" = "$all" ]; }
# _cancel_with_report: a cancel is queued when the report wakes the agent, which gets it with the report and goes on
_cancel_with_report() {
  local n i
  ok "standby with the cancel queued" test "$(state | grep -cx -e phase=standby -e pending_inject=cancel)" = 2
  n="$(nevents Stop)"; i="$(_idles)"
  _answers "0:tool:echo went on" "0:text:all done"
  touch "$E/report.go"
  wait_event 50 Stop $((n + 1)) || bad "$SCEN" "Stop" "the message started no turn"
  ok "the message reached the model" _got_report "REPORT one is done"
  ok "the cancel came with it" _came_with '<cross-session-message ' "$(H SMART_COMPACT_CANCEL_TEXT)"
  eq "it finished without being sent on again" "all done false" "$(_last_stop)"
  e2e_wait 20 _at_least_idles $((i + 1)) || bad "$SCEN" "idle_prompt" "none after the turn"
  sleep 2
  snap after
  ok "not compacted, no 繼續, the flow is over, no cancel left" _flow_over
}
# the budget rose while the agent waited: 17 units
s_planned_cancel_queued() {
  local f
  _planned_peer || return
  _unit_cost 5
  _queue_cancel
  _cancel_with_report
}
# the same, queued only once the agent is answering the report
s_planned_cancel_queued_stop() {
  local f
  _planned_peer || return
  _unit_cost 5
  _stop_before_cancel
}
# _plugin <commands>: another plugin's Stop hook, which blocks the first stop it sees
_plugin() {
  local n
  cat > "$E/plugin.sh" <<P
#!/bin/bash
${1:-}
[ -e "\$0.once" ] || { : > "\$0.once"; echo '{"decision":"block","reason":"PLUGIN: run the linter"}'; }
P
  chmod +x "$E/plugin.sh"
  n="$(_settings_read)"
  bash "$SRC/install_hooks.bash" "$E/plugin.sh" Stop >/dev/null
  e2e_wait 10 _settings_read_since "$n" || bad "$SCEN" "plugin" "the changed settings were not read"
}
_settings_read() { grep -c 'Settings changed from userSettings' "$E/debug.txt"; }
_settings_read_since() { [ "$(_settings_read)" -gt "$1" ]; }
s_planned_cancel_queued_plugin() {
  local f
  _planned_peer || return
  _plugin
  _stop_before_cancel
  ok "the plugin's reason reached the model too" req_has "PLUGIN: run the linter"
}
# the user skipped while the agent waited: without the skip a budget of 1 would compact
s_planned_skip_queued() {
  local f
  _planned_peer || return
  _unit_cost 60
  _armed
  submit "/smart-compact-skip"
  e2e_wait 10 _state_has '^skip=1$' || bad "$SCEN" "skip" "not taken"
  _cancel_with_report
  ok "the skip is still on" _state_has '^skip=1$'
}
# ---- /smart-compact-skip sent while a turn runs: Claude Code runs it only once the turn is over ----
# _turn_session: a session told to stop (armed) whose idle_prompt comes 5 s after a turn; sets f, its state file
_turn_session() {
  e2e_setup
  jq '.messageIdleNotifThresholdMs = 5000' "$HOME/.claude.json" > "$E/c.json" && mv "$E/c.json" "$HOME/.claude.json"
  e2e_launch || return 1
  ctl "{\"input_tokens\":${TOKENS:-50}}"
  turn "warm up"
  sleep 1   # (the Stop hook of that turn is over before the state is written)
  f="$(ls /tmp/claude-"$(id -u)"/*/*/smart-compact-state)"
  _armed
}
_queue() { sleep 1.5; for c in "$@"; do submit "$c"; sleep 0.5; done; }
_last_prompt() { events UserPromptSubmit .prompt | tail -n1 | tr -d '"'; }
_said_not_blocked() { screen_has "UserPromptSubmit says:" && ! screen_has "blocked by hook"; }
# _goes_on <stops before the marker's>: the agent stopped as it was told, and the skip that waited starts a turn in which
# it goes on
_goes_on() {
  local n="$1" i
  i="$(_idles)"
  wait_event 50 Stop $((n + 2)) || bad "$SCEN" "Stop" "$(nevents Stop) stops: the agent did not go on"
  eq "it stopped as it was told" "$MARK" "$(events Stop .last_assistant_message | sed -n "$((n + 1))p" | tr -d '"')"
  eq "then the command ran" "/smart-compact-skip" "$(_last_prompt)"
  ok "the model was told of the cancel" _told
  ok "it went on in that turn, with a tool call" test \
    "$(jq -r 'select(.hook_event_name == "Stop" or .hook_event_name == "PostToolUse" or .hook_event_name == "UserPromptSubmit") | .prompt_id' "$E/events.log" | tail -n 3 | sort -u | wc -l)/$(events PostToolUse .tool_input.command | tail -n1)" = '1/"echo went on"'
  eq "then it stopped as usual" "all done false" "$(_last_stop)"
  snap goes-on
  ok "the user sees what the skip did, not a blocked prompt" _said_not_blocked
  e2e_wait 20 _at_least_idles $((i + 1)) || bad "$SCEN" "idle_prompt" "none after the turn"
  sleep 2
  snap after
  ok "not compacted, no 繼續, the flow is over, no cancel left" _flow_over
  ok "the skip is on" _state_has '^skip=1$'
}
s_planned_skip_midturn() {
  local f n
  _turn_session || return
  n="$(nevents Stop)"
  _answers 6:marker "3:tool:echo went on" "0:text:all done"
  submit "work"; _queue "/smart-compact-skip"
  ok "the command waits: no hook has seen it" test "$(state | grep -cx -e phase=armed -e skip=0)/$(_last_prompt)" = 2/work
  wait_event 20 Stop $((n + 1)); sleep 1.5
  ok "the statusline's stamps say that a turn runs" test "$(cat "$(dirname "$f")/turn_start")" -ge "$(cat "$(dirname "$f")/turn_stop")"
  _goes_on "$n"
}
# (the prompts around the command go to the running turn at its tool call)
s_planned_skip_midturn_tool() {
  local f n
  _turn_session || return
  n="$(nevents Stop)"
  _answers "0:tool:sleep 5" "3:marker" "0:tool:echo went on" "0:text:all done"
  submit "work"; _queue "look at the docs" "/smart-compact-skip" "and at the tests"
  _goes_on "$n"
}
s_planned_skip_midturn_woken() {
  local f n
  _planned_peer || return
  { cat "$f"; printf '%s\n' phase=stopped kind=planned "phase_at=$(date +%s)"; } > "$f.tmp" && mv "$f.tmp" "$f"
  n="$(nevents Stop)"
  _answers 7:marker "0:tool:echo went on" "0:text:all done"
  touch "$E/report.go"
  e2e_wait 20 _state_has '^woken=.' || bad "$SCEN" "message" "did not wake the agent"
  _queue "/smart-compact-skip"
  _goes_on "$n"
}
# (the command runs only after the slowest Stop hook)
s_planned_skip_midturn_plugin() {
  local f n
  _turn_session || return
  _plugin "sleep 0.3"
  n="$(nevents Stop)"
  _answers 6:marker "0:tool:echo linted" 0:marker "0:tool:echo went on" "0:text:all done"
  submit "work"; _queue "/smart-compact-skip"
  wait_event 30 Stop $((n + 1))
  _goes_on $((n + 1))
  ok "the plugin's reason reached the model too" req_has "PLUGIN: run the linter"
}
# (longer than the entry waits for: the command counts as sent to an idle agent)
s_planned_skip_midturn_slow_plugin() {
  local f n i
  _turn_session || return
  _plugin "sleep 3"
  n="$(nevents Stop)"; i="$(_idles)"
  _answers 6:marker "0:tool:echo linted" 0:marker "0:text:all done"
  submit "work"; _queue "/smart-compact-skip"
  e2e_wait 40 _state_has '^skip=1$' || bad "$SCEN" "skip" "not taken"
  e2e_wait 20 _at_least_idles $((i + 1)) || bad "$SCEN" "idle_prompt" "none after the command"
  sleep 2
  snap after
  ok "the agent stays stopped" test "$(nevents Stop) $(_last_stop) $(_last_prompt)" = "$((n + 2)) $MARK true /smart-compact-skip"
  ok "it was not told of a cancel" _not_told
  ok "not compacted, no 繼續, the flow is over, no cancel left" _flow_over
}
# (two background shells end around the skip: Claude Code runs both notices first, as one turn)
s_planned_skip_midturn_notices() {
  local f n
  _turn_session || return
  n="$(nevents Stop)"
  _answers "0:bg:sleep 2" "0:bg:sleep 7" "11:text:waiting for the shells" 4:marker "0:tool:echo went on" "0:text:all done"
  submit "work"; sleep 3; _queue "/smart-compact-skip"
  _goes_on $((n + 1))
  eq "both notices came before the command" "work notice notice /smart-compact-skip" \
    "$(events UserPromptSubmit .prompt | tail -n4 | sed 's/^"<task-notification>.*/notice/' | tr -d '"' | paste -sd' ')"
}
s_planned_skip_midturn_up() {
  local f n
  _turn_session || return
  n="$(nevents Stop)"
  _answers 6:marker "0:text:all done"
  submit "work"; _queue "/smart-compact-skip"
  key Up; wait_ui box_is "/smart-compact-skip"
  wait_event 20 Stop $((n + 1)); sleep 2
  snap stopped
  ok "the agent stopped" test "$(nevents Stop) $(state | grep -cxE 'phase=(stopped|paused)')" = "$((n + 1)) 1"
  sleep 5; key Enter
  e2e_wait 10 _state_has '^skip=1$' || bad "$SCEN" "skip" "not taken"
  sleep 2
  snap after
  ok "sent to the idle agent later, it starts no turn" test "$(nevents Stop) $(_last_prompt)" = "$((n + 1)) /smart-compact-skip"
  ok "the agent was not told of a cancel" _not_told
}
s_planned_skip_midturn_resume() {
  local f n TOKENS=210000
  _turn_session || return
  _unit_cost 60
  n="$(nevents Stop)"
  _answers 6:marker "0:tool:echo went on" "0:text:all done"
  submit "work"; _queue "/smart-compact-skip" "/smart-compact-resume"
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  ok "the agent went on first" test "$(_told && echo told) $(events PostToolUse .tool_input.command)" = 'told "echo went on"'
  ok "繼續 went out after the compact" e2e_wait 30 _cont_sent
}
# (--resume does not restore a killed claude's queue)
s_planned_skip_resumed() {
  local f n sid pid
  E2E_NO_EXEC=1 _turn_session || return
  sid="$(events SessionStart .session_id | tail -n1 | tr -d '"')"
  _answers 30:marker
  submit "work"; _queue "/smart-compact-skip" "and the tests"
  pid="$(jq -r --arg s "$sid" 'select(.sessionId == $s) | .pid' "$CL"/sessions/*.json)"
  kill -KILL "$pid"; sleep 1; tmux kill-session -t "$PANE" 2>/dev/null; sleep 1
  E2E_ARGS="--resume $sid" e2e_launch || return
  wait_event 20 SessionStart 2 || bad "$SCEN" "SessionStart" "none after --resume"
  sleep 2; _armed   # (the flow's own SessionStart hook, which resets the state, is over)
  n="$(nevents Stop)"
  _answers 5:marker "0:text:all done"
  submit "work again"; _queue "and the docs"
  wait_event 20 Stop $((n + 2)) || bad "$SCEN" "Stop" "the queued prompt had no turn"
  ok "that skip is gone" test "$(_not_told && echo not told) $(state | grep -x skip=0)" = "not told skip=0"
  n="$(nevents Stop)"
  _armed
  _answers 6:marker "0:tool:echo went on" "0:text:all done"
  submit "once more"; _queue "/smart-compact-skip"
  _goes_on "$n"
}
# (a subagent's own shell ends while it works: its notice waits in the queue, ahead of the user's prompts)
s_planned_skip_done_then_resume() {
  local f n
  _turn_session || return
  { cat "$f"; printf '%s\n' phase=standby kind=; } > "$f.tmp" && mv "$f.tmp" "$f"
  _put_ctl '. + {job_answers: {JOBALPHA: $a}}' "0:bg:sleep 2" "14:tool:echo sub" "3:text:sub done"
  _answers "0:agent:JOBALPHA one" 9:text:hello 0:text:ok
  n="$(nevents Stop)"
  submit "work"; sleep 3; _queue "do the docs too"
  wait_event 40 Stop $((n + 3)) || bad "$SCEN" "Stop" "the subagent did not come back"
  sleep 2; _armed
  _answers "5:text:which one?"
  n="$(nevents Stop)"
  submit "more work"; _queue "/smart-compact-skip"
  e2e_wait 20 _state_has '^skip=1$' || bad "$SCEN" "skip" "not taken"
  submit "/smart-compact-resume"; e2e_wait 10 _state_has '^skip=0$' || bad "$SCEN" "resume" "not taken"
  sleep 1; _armed pending_inject=
  _answers 2:marker "0:text:hello again"
  n="$(nevents Stop)"
  submit "go on"; wait_event 20 Stop $((n + 1)); sleep 3
  snap stopped
  ok "the agent stopped as it was told" test "$(nevents Stop) $(_last_stop) $(state | grep -x -e phase=stopped)" = "$((n + 1)) $MARK false phase=stopped"
  ok "nobody told it of a cancel" _not_told
  eq "the subagent had its own answers" 'sleep 2,echo sub' "$(events PostToolUse 'select(.agent_id != null) | .tool_input.command' | tr -d '"' | paste -sd,)"
}
s_planned_skip_midturn_window() {
  local f n was
  _reset_in() { jq --arg r "$(date -u -d "$1" +%FT%TZ)" '.accounts[0].usage.fiveHour.resetsAt = $r' "$E/cswap.json" > "$E/c.json" && mv "$E/c.json" "$E/cswap.json"; }
  _resets() { source "$E/env.sh"; "$CL/hwap-helper.sh" current | cut -d' ' -f4; }
  _turn_session || return
  _unit_cost 40; _reset_in '+3 hours'
  was="$(_resets)"
  n="$(nevents Stop)"
  _answers 6:marker "4:tool:echo one" "3:tool:echo went on" "0:text:all done"
  submit "work"; _queue "/smart-compact-skip"
  wait_event 20 Stop $((n + 1)); e2e_wait 10 _state_has '^skip=1$' || bad "$SCEN" "skip" "not taken"
  _reset_in '+8 hours'
  ok "another window by now" test "$(_resets)" != "$was"
  _goes_on "$n"
  eq "the skip is for the window in which it was sent" "skip_resets=$was" "$(state | grep '^skip_resets=')"
}
s_planned_skip_midturn_forced() {
  local f TOKENS=210000
  _turn_session || return
  _answers "0:tool:sleep 4" "0:tool:echo over the threshold" 3:marker "0:text:all done"
  submit "work"; _queue "/smart-compact-skip"
  threshold
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  ok "繼續 went out after the compact" e2e_wait 30 _cont_sent
  e2e_wait 20 idle
  ok "compacted and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the agent was not told of a cancel" _not_told
}
# the account runs out while the agent writes its last answer: the forced flow starts at the command's own prompt
s_planned_skip_midturn_limit() {
  local f TOKENS=210000
  _turn_session || return
  _answers 7:marker "0:text:up to here" "0:tool:echo went on" "0:text:all done"
  submit "work"; _queue "/smart-compact-skip"
  threshold
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  ok "繼續 went out after the compact" e2e_wait 30 _cont_sent
  e2e_wait 20 _at_least PostToolUse 1 || bad "$SCEN" "PostToolUse" "the agent did not go on"
  e2e_wait 20 idle
  ok "compacted and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the agent was told to stop, not to go on" test "$(_not_told && req_has "$(H SMART_COMPACT_STOP_TEXT)" && echo yes)" = yes
  ok "the skip is on" _state_has '^skip=1$'
}
# 繼續 after the compact past a draft in the box, the stash slot empty (#135): single line, paste, image
s_continue_single_nostash() { _sd_setup busy d_single nostash; _sd_check nostash; }
s_continue_paste_nostash() { _sd_setup busy d_paste nostash; _sd_check nostash; }
s_continue_image_nostash() { _sd_setup busy d_image nostash; _sd_check nostash; }
# the box cannot be read the moment the draft has gone out (clock-mode, entered by the spy as the draft's hook starts):
# the flow pauses, `smart-compact status` says the box is not understood, nothing is compacted; out of clock-mode it goes on
_status_unsure() { smart-compact status 2>/dev/null | grep -q '看不懂輸入框'; }
s_send_draft_pause() {
  _sd_setup busy d_single
  printf 'tmux clock-mode -t %s\n' "$PANE" > "$E/on-draft"
  release_tool
  wait_event 30 UserPromptSubmit 3 || bad "$SCEN" "draft" "its UserPromptSubmit never came"
  e2e_wait 10 _state_has '^box_wait_pid=[1-9]' || true
  sleep 2
  snap paused
  ok "paused: the pane is in clock-mode" test "$(tmux display -p -t "$PANE" '#{pane_mode}')" = clock-mode
  ok "paused: box_wait_pid is set" _state_has '^box_wait_pid=[1-9]'
  ok "paused: smart-compact status says the box is not understood" _status_unsure
  ok "paused: nothing compacted, nothing switched" test "$(compacts)/$(switched)" = 0/0
  tmux copy-mode -q -t "$PANE"
  touch "$E/result.go"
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
# A tall input box has its prompt marker above the visible rows.
_tall_idle() {
  local s; s="$(cap)"
  grep -qE '^──.*↑ [0-9]+ more' <<<"$s" && ! grep -q 'esc to interrupt' <<<"$s"
}
_tall_cont_idle() { _cont_over && _tall_idle; }
_tall() { lit "$1"; key M-Enter; local i; for i in $(seq 2 15); do lit "line $i"; [ "$i" -lt 15 ] && key M-Enter; done; }
d_tall() { _tall "DRAFT first line"; wait_ui _last_visible_line "line 15"; }
d_tall_clear() { _tall "/clear DRAFT first line"; wait_ui _last_visible_line "line 15"; }
# a 15-line draft that does not start with /: its first row is read (the cursor moved up and back), then it is sent,
# blocked and put back whole: submitted at the end, the prompt is the 15 lines
s_send_draft_tall() {
  _sd_setup busy d_tall
  local want; want="$(boxv)"
  ok "the draft is taller than the box" grep -qE '↑ [0-9]+ more' "$E/snap-before.txt"
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  _sd_continued tall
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
  sleep 8
  wait_event 20 Stop 2 || bad "$SCEN" "Stop" "the busy turn did not end"
  e2e_wait 20 _tall_idle || bad "$SCEN" "tall idle" "the tall box did not settle"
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
  release_tool
  wait_event 30 UserPromptSubmit 3 || bad "$SCEN" "draft" "its UserPromptSubmit never came"
  e2e_wait 10 _state_has '^box_wait_pid=[1-9]' || true
  sleep 1.5
  snap paused
  ok "paused under the hint: no Ctrl+S, the stash hint is still there" screen_has "draft stashed"
  ok "paused: box_wait_pid is set" _state_has '^box_wait_pid=[1-9]'
  key Escape
  touch "$E/result.go"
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
  release_tool
  wait_event 30 PreToolUse 1 || bad "$SCEN" "PreToolUse" "none in 30 s"
  sleep 1
  printf 'tmux clock-mode -t %s\n' "$PANE" > "$E/on-draft"
  tmux copy-mode -q -t "$PANE"
  e2e_wait 20 _draft_ups || bad "$SCEN" "draft" "its UserPromptSubmit never came"
  e2e_wait 10 _clock_mode || bad "$SCEN" "draft hook" "clock-mode not entered again"
  e2e_wait 10 _state_has '^box_wait_pid=[1-9]' || bad "$SCEN" "draft hook" "follower did not pause"
  local n; n="$(nevents Stop)"
  touch "$E/result.go"
  wait_event 40 Stop $((n + 1)) || bad "$SCEN" "Stop" "the turn did not end"
  sleep 1
  ok "the turn ended while the draft's hook waited: nothing compacted yet" test "$(compacts)" = 0
  tmux copy-mode -q -t "$PANE"
  _sd_check
}
_draft_ups() { events UserPromptSubmit .prompt | grep -c DRAFT; }
_clock_mode() { [ "$(tmux display -p -t "$PANE" '#{pane_mode}')" = clock-mode ]; }
# the hook's wait is over while the flow is paused (SMART_COMPACT_SEND_WAIT_SEC=8): the draft is blocked, never sent,
# and the flow gives the compact up and switches directly
s_send_draft_timeout() {
  SD_ENV=SMART_COMPACT_SEND_WAIT_SEC=8 _sd_setup busy d_single
  printf 'tmux clock-mode -t %s\n' "$PANE" > "$E/on-draft"
  release_tool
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

# copy mode as the draft's hook starts (the flow sends the draft, the user's stash being taken), idle time 10 s, the
# hook's own wait 8 s: the wait is moved on while copy mode waits, so once idle the send goes on and compacts (#147)
s_send_draft_copy_mode() {
  SD_ENV="SMART_COMPACT_SEND_WAIT_SEC=8 SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=10" _sd_setup busy d_single
  printf 'tmux copy-mode -t %s\n' "$PANE" > "$E/on-draft"
  e2e_wait 30 _draft_ups || bad "$SCEN" "draft" "its UserPromptSubmit never came"
  e2e_wait 10 _in_copy || bad "$SCEN" "copy mode" "not entered as the draft's hook started"
  sleep 9
  ok "past the hook's own 8 s, still in copy mode: nothing switched yet" test "$(switched)" = 0
  _sd_check
}

# ---- tmux's copy mode (#147): the forced flow waits until the user is idle in it, then leaves it and goes on ----
# _copy_setup <idle seconds>: a draft in the box, the pane in copy mode (entered from the keyboard: Claude Code takes
# the mouse itself), and the forced flow started on a tool call; it waits with a follower
_copy_setup() {
  e2e_setup
  echo "export SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=$1" >> "$E/env.sh"
  e2e_launch
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","tool_gate":"tool.go"'
  start_gated_turn
  lit "my draft text"; wait_ui box_is "my draft text"
  tmux copy-mode -t "$PANE"
  threshold; release_tool
  wait_event 20 PreToolUse 1 || bad "$SCEN" "PreToolUse" "none in 20 s"
  e2e_wait 10 _state_has '^box_wait_pid=[1-9]' || bad "$SCEN" "follower" "the flow did not wait for the box"
}
_in_copy() { [ "$(tmux display -p -t "$PANE" '#{pane_in_mode}')" != 0 ]; }
_out_of_copy() { ! _in_copy; }
_copy_check_after() {
  e2e_wait 40 _restore_done || bad "$SCEN" "restore" "the stashed draft's follower did not finish"
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the copy mode was left" test "$(tmux display -p -t "$PANE" '#{pane_in_mode}')" = 0
  ok "the follower typed the /compact (restore log)" bash -c 'grep -q "/compact typed" <(cat /tmp/claude-$(id -u)/*/*/smart-compact-restore.log)'
  ok "the draft is back in the box as it was" box_is "my draft text"
  ok "the draft was never submitted" turns_lack "my draft text"
}
# the user moves the cursor and selects for 16 s (a change every 2 s, idle time 6 s): copy mode stays, nothing is
# typed; once they stop, copy mode is left no sooner than the idle time and the flow goes on
s_forced_copy_mode() {
  _copy_setup 6
  local i last k
  local -a acts=(cursor-up cursor-up begin-selection cursor-left cursor-up cursor-right clear-selection cursor-up)
  for k in "${acts[@]}"; do
    sleep 2; tmux send-keys -t "$PANE" -X "$k"; last=$EPOCHREALTIME
    _in_copy || break
  done
  snap active
  ok "while the user works in copy mode: still in copy mode" _in_copy
  ok "while the user works in copy mode: no /compact" test "$(compacts)" = 0
  ok "while the user works in copy mode: the flow still waits" _state_has '^box_wait_pid=[1-9]'
  e2e_wait 20 _out_of_copy || bad "$SCEN" "idle" "copy mode not left 20 s after the last change"
  i="$(awk -v a="$last" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.1f", b - a }')"
  note "copy mode left ${i} s after the last change (idle time 6 s)"
  ok "copy mode left no sooner than the idle time after the last change" awk -v d="$i" 'BEGIN { exit !(d >= 5.9) }'
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  _copy_check_after
}
# the user leaves copy mode themselves (idle time 60 s): the flow goes on at its next look
s_forced_copy_mode_user_left() {
  _copy_setup 60
  sleep 3
  ok "before the user leaves: no /compact" test "$(compacts)" = 0
  local t0=$EPOCHREALTIME t
  tmux send-keys -t "$PANE" -X cancel
  wait_event 20 PreCompact 1 || bad "$SCEN" "PreCompact" "none in 20 s after the user left copy mode"
  t="$(awk -v a="$t0" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.1f", b - a }')"
  note "the compact started ${t} s after the user left copy mode"
  ok "the compact started well before the idle time (within 10 s)" awk -v d="$t" 'BEGIN { exit !(d < 10) }'
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  _copy_check_after
}

# (#149) a nudge finds this idle session's pane in copy mode: another session's gate looks every lap (here every second,
# idle time 6 s) and skips it while the user moves the cursor and selects for 16 s; once they stop, the lap after the idle
# time leaves copy mode and types /compact
s_nudge_copy_mode() {
  local sid i last k
  local -a acts=(cursor-up cursor-up begin-selection cursor-left cursor-up cursor-right clear-selection cursor-up)
  e2e_setup; e2e_launch
  big_context
  sid="$(events SessionStart .session_id | tail -n1 | tr -d '"')"
  tmux copy-mode -t "$PANE"
  printf 'started %s\n' "$(date +%s)" > "$(_board)"
  ( while [ ! -e "$E/nudge.stop" ]; do SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=6 _nudge; sleep 1; done ) >/dev/null 2>&1 &
  for k in "${acts[@]}"; do
    sleep 2; tmux send-keys -t "$PANE" -X "$k"; last=$EPOCHREALTIME
    _in_copy || break
  done
  snap active
  ok "while the user works in copy mode: still in copy mode" _in_copy
  ok "while the user works in copy mode: no /compact" test "$(compacts)/$(nevents PreCompact)" = 0/0
  ok "while the user works in copy mode: nothing on the board for this session" bash -c '! grep -q "^session $1 " "$2"' _ "$sid" "$(_board)"
  e2e_wait 20 _out_of_copy || bad "$SCEN" "idle" "copy mode not left 20 s after the last change"
  i="$(awk -v a="$last" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.1f", b - a }')"
  note "copy mode left ${i} s after the last change (idle time 6 s, a lap every second)"
  ok "copy mode left no sooner than the idle time after the last change" awk -v d="$i" 'BEGIN { exit !(d >= 5.9) }'
  wait_event 40 PreCompact 1 || bad "$SCEN" "PreCompact" "none in 40 s"
  : > "$E/nudge.stop"
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  _round_clear
  e2e_wait 20 idle || bad "$SCEN" "idle" "box did not settle"
  snap after
  ok "the nudge's /compact went in: compacted once, no switch" test "$(compacts)/$(switched)" = 1/0
  ok "the compact was the nudge's (its instructions)" bash -c 'grep -qF "這次 compact 是因為這台機器要切換帳號" <<<"$1"' _ "$(events PreCompact .custom_instructions)"
}

# the user goes into copy mode while the compact runs (idle time 6 s): after the compact the draft's follower waits,
# no 繼續 while copy mode is on; once idle, copy mode is left, the draft is back and 繼續 goes out past it
s_forced_copy_mode_after_compact() {
  e2e_setup
  echo "export SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=6" >> "$E/env.sh"
  e2e_launch
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","tool_gate":"tool.go"'
  start_gated_turn
  lit "my draft text"; wait_ui box_is "my draft text"
  threshold; release_tool
  wait_event 40 PreCompact 1 || bad "$SCEN" "PreCompact" "none in 40 s"
  tmux copy-mode -t "$PANE"
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  sleep 2
  snap waiting
  ok "after the compact, in copy mode: still in copy mode" _in_copy
  ok "after the compact, in copy mode: no 繼續 yet" turns_lack '"繼續"'
  e2e_wait 30 _out_of_copy || bad "$SCEN" "idle" "copy mode not left 30 s after the compact"
  e2e_wait 40 _restore_done || bad "$SCEN" "restore" "the stashed draft's follower did not finish"
  e2e_wait 30 turns_have '"繼續"' || bad "$SCEN" "繼續" "never reached the model"
  e2e_wait 20 idle || true
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "繼續 reached the model after copy mode was left" turns_have '"繼續"'
  ok "the draft is back in the box as it was" box_is "my draft text"
  ok "the draft was never submitted" turns_lack "my draft text"
}

# ---- tmux's copy mode in the planned flow (#150): stopped waits for the user instead of taking over ----
# The planned flow is put in stopped as the agent stops; idle_prompt comes 5 s after the turn (stopped's timeout is
# 5 + 20 s), the pane in copy mode. The user moves the cursor every 2 s for 30 s, past that timeout: copy mode stays,
# nothing is compacted, `smart-compact status` says it waits for the user. Once they stop, copy mode is left no
# sooner than the idle time (6 s) and the flow types its /compact. (Scrolling changes nothing Claude Code's
# alternate screen shows, so the user's moves are cursor moves and a selection.)
_no_suppress() { ! _state_has '^suppress=1$'; }
s_planned_copy_mode() {
  e2e_setup
  jq '.messageIdleNotifThresholdMs = 5000' "$HOME/.claude.json" > "$E/c.json" && mv "$E/c.json" "$HOME/.claude.json"
  echo "export SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=6" >> "$E/env.sh"
  e2e_launch
  turn "warm up"
  e2e_wait 20 _at_least_idles 1 || bad "$SCEN" "warm up" "no idle_prompt after the warm-up turn"
  local f n i last k t0
  f="$(ls /tmp/claude-"$(id -u)"/*/*/smart-compact-state)"
  n="$(_idles)"
  turn "second"
  sleep 1   # (the Stop hook of that turn is over before the state is written)
  # (on top of the state as it is, so the session's mux stays known: a later line wins)
  { cat "$f"; printf '%s\n' phase=stopped kind=planned "phase_at=$(date +%s)"; } > "$f.tmp" && mv "$f.tmp" "$f"
  t0=$EPOCHREALTIME
  tmux copy-mode -t "$PANE"
  e2e_wait 20 _at_least_idles $((n + 1)) || bad "$SCEN" "idle_prompt" "none after the second turn"
  e2e_wait 10 _state_has '^box_wait_pid=[1-9]' || bad "$SCEN" "follower" "the flow did not wait for the user"
  local -a acts=(cursor-up cursor-up begin-selection cursor-left cursor-up cursor-right clear-selection cursor-up cursor-up cursor-down cursor-up cursor-up cursor-up cursor-down cursor-up)
  for k in "${acts[@]}"; do
    sleep 2; tmux send-keys -t "$PANE" -X "$k"; last=$EPOCHREALTIME
    _in_copy || break
  done
  snap active
  note "the user worked in copy mode for $(awk -v a="$t0" -v b="$last" 'BEGIN { printf "%.1f", b - a }') s after stopped began (its timeout 25 s)"
  ok "while the user works in copy mode: still in copy mode" _in_copy
  ok "while the user works in copy mode: no /compact" test "$(compacts)" = 0
  ok "while the user works in copy mode: still stopped" _state_has '^phase=stopped$'
  ok "while the user works in copy mode: no suppress" _no_suppress
  ok "while the user works in copy mode: the follower still waits" _state_has '^box_wait_pid=[1-9]'
  smart-compact status > "$E/status.txt" 2>&1
  ok "smart-compact status says it waits for the user in copy mode" grep -qE 'copy mode，等使用者離開或閒置 [0-9]+ 秒才接著做' "$E/status.txt"
  grep -qE 'copy mode，等使用者離開或閒置 [0-9]+ 秒才接著做' "$E/status.txt" || note "smart-compact status: $(tr '\n' '|' < "$E/status.txt")"
  e2e_wait 20 _out_of_copy || bad "$SCEN" "idle" "copy mode not left 20 s after the last change"
  i="$(awk -v a="$last" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.1f", b - a }')"
  note "copy mode left ${i} s after the last change (idle time 6 s)"
  ok "copy mode left no sooner than the idle time after the last change" awk -v d="$i" 'BEGIN { exit !(d >= 5.9) }'
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  snap after
  ok "the planned flow compacted once" test "$(compacts)" = 1
  ok "the copy mode follower ran and is done (restore log)" bash -c 'grep -q "copy mode follower done" <(cat /tmp/claude-$(id -u)/*/*/smart-compact-restore.log)'
}

# (#150 round 1) the planned flow's compact runs and the user goes into copy mode meanwhile: after the compact no 繼續
# while the user works in copy mode (PostCompact does not wait in the hook: a follower in continuing does); once
# they stop, copy mode is left no sooner than the idle time and 繼續 goes out
_cont_sent() { turns | grep -q '"繼續"'; }
s_planned_copy_mode_after_compact() {
  e2e_setup
  jq '.messageIdleNotifThresholdMs = 5000' "$HOME/.claude.json" > "$E/c.json" && mv "$E/c.json" "$HOME/.claude.json"
  echo "export SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=6" >> "$E/env.sh"
  e2e_launch
  turn "warm up"
  local f i last k
  f="$(ls /tmp/claude-"$(id -u)"/*/*/smart-compact-state)"
  turn "second"
  sleep 1   # (the Stop hook of that turn is over before the state is written)
  { cat "$f"; printf '%s\n' phase=stopped kind=planned "phase_at=$(date +%s)"; } > "$f.tmp" && mv "$f.tmp" "$f"
  wait_event 40 PreCompact 1 || bad "$SCEN" "PreCompact" "the planned flow did not compact at idle_prompt"
  tmux copy-mode -t "$PANE"
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  e2e_wait 20 _state_has '^box_wait_pid=[1-9]' || bad "$SCEN" "follower" "the flow did not wait for the user after the compact"
  local -a acts=(cursor-up cursor-up begin-selection cursor-left cursor-up clear-selection)
  for k in "${acts[@]}"; do
    sleep 2; tmux send-keys -t "$PANE" -X "$k"; last=$EPOCHREALTIME
    _in_copy || break
  done
  snap active
  ok "after the compact, while the user works in copy mode: still in copy mode" _in_copy
  ok "after the compact, while the user works in copy mode: no 繼續" turns_lack '"繼續"'
  ok "after the compact, while the user works in copy mode: continuing, no suppress" _state_has '^phase=continuing$'
  ok "...no suppress" _no_suppress
  e2e_wait 20 _out_of_copy || bad "$SCEN" "idle" "copy mode not left 20 s after the last change"
  i="$(awk -v a="$last" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.1f", b - a }')"
  note "copy mode left ${i} s after the last change (idle time 6 s)"
  ok "copy mode left no sooner than the idle time after the last change" awk -v d="$i" 'BEGIN { exit !(d >= 5.9) }'
  e2e_wait 20 _cont_sent || bad "$SCEN" "繼續" "not sent 20 s after copy mode was left"
  snap after
  ok "繼續 reached the model once" test "$(turns | grep -c '"繼續"')" = 1
  ok "compacted once" test "$(compacts)" = 1
}

# ---- an open dialog: no Ctrl+S, no /compact until it is gone (spec, dialog section) ----
s_dialog_draft() {
  e2e_setup
  jq '.permissions.allow = ["Bash(sleep:*)"]' "$CL/settings.json" > "$E/s.json" && mv "$E/s.json" "$CL/settings.json"
  e2e_launch
  big_context '"tool_when":"DIALOG","tool_cmd":"touch /tmp/e2e-dialog"'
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
  e2e_wait 20 _switched_once || bad "$SCEN" "switch" "PostCompact did not switch"
  e2e_wait 20 box_is $'a draft\nlate prompt' || bad "$SCEN" "draft restore" "box did not settle"
  e2e_wait 10 idle || bad "$SCEN" "idle" "box did not settle"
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
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","tool_gate":"tool.go"'
  start_gated_turn
  tmux clock-mode -t "$PANE"
  threshold; release_tool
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
  e2e_wait 30 _cont_over || bad "$SCEN" "Stop" "continued turn did not end"
  e2e_wait 20 idle || bad "$SCEN" "idle" "box did not settle"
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
  big_context '"tool_when":"RUNTOOL","tool_cmd":"touch ~/e2e/tool-start; sleep 8"'
  submit "RUNTOOL please"; e2e_wait 15 test -e "$E/tool-start" || bad "$SCEN" "tool start" "tool did not start"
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
  big_context '"tool_when":"RUNTOOL","tool_cmd":"touch ~/e2e/tool-start; sleep 10"'
  submit "RUNTOOL please"; e2e_wait 15 test -e "$E/tool-start" || bad "$SCEN" "tool start" "tool did not start"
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
_last_visible_line() { [ "$(boxv | tail -n1)" = "$1" ]; }
_type_lines() { local i; for i in $(seq 1 "$1"); do lit "line $i"; [ "$i" -lt "$1" ] && key M-Enter; done; wait_ui _last_visible_line "line $1"; }
s_probe_overflow() {
  e2e_setup; e2e_launch
  _type_lines 40
  snap bottom
  local top; top="$(cap | grep -E '^─+ ↑ [0-9]+ more ─' | head -n1)"
  ok "the top border reads '─── ↑ 30 more ───'" test "$(sed -E 's/^(─+) (↑ [0-9]+ more) ─+$/\1 \2/' <<<"$top")" = "─── ↑ 30 more"
  eq "the hooks read it as a draft" draft "$(_mux __mux_inputbox_state tmux "$(_sock)" "$(_pane)")"
  eq "__mux_box_read: no hint, overflow, no paste; the rows shown" "0 1 0|line 31" "$(_mux __mux_box_read "$(_sock)" "$(_pane)" | head -n2 | paste -sd'|')"
  local i; for i in $(seq 1 25); do key Up; done; wait_ui screen_has "↑ 9 more"; wait_ui screen_has "↓ 21 more"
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
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","tool_gate":"tool.go"'
  start_gated_turn
  _type_lines 40
  ok "the draft overflows the box" screen_has "↑ 30 more"
  threshold; release_tool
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
  tmux copy-mode -t "$PANE"; note "E in copy mode: mode=$(tmux display -p -t "$PANE" '#{pane_in_mode}')"
  tmux send-keys -t "$PANE" -X cancel; note "E cancel inside: rc=$? mode=$(tmux display -p -t "$PANE" '#{pane_in_mode}') box=$(box | paste -sd'|')"
  tmux copy-mode -t "$PANE"; tmux send-keys -t "$PANE" -X scroll-up; tmux send-keys -t "$PANE" -X scroll-up
  note "E scrolled copy mode: mode=$(tmux display -p -t "$PANE" '#{pane_in_mode}') scroll=$(tmux display -p -t "$PANE" '#{scroll_position}')"
  tmux send-keys -t "$PANE" -X cancel; note "E cancel scrolled: mode=$(tmux display -p -t "$PANE" '#{pane_in_mode}') box=$(box | paste -sd'|')"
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

# ---- images (#136): a PNG on disk, and what the last main-loop request carried ----
# _png <path> [red]: a valid 2x2 PNG (the red channel 255 unless given)
_png() {
  python3 - "$1" "${2:-255}" <<'PY'
import struct, sys, zlib
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
raw = b"".join(b"\x00" + bytes([int(sys.argv[2]), 0, 0]) * 2 for _ in range(2))
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 2, 0, 0, 0))
    + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
PY
}
# last_blocks: the content blocks of the last user message of the last main-loop request, as
# "text:<text>" / "image" items joined by " | "
last_blocks() {
  python3 - "$E/requests.log" <<'PY'
import json, sys
last = None
for l in open(sys.argv[1], encoding="utf-8").read().splitlines():
    b = json.loads(l).get("body")
    if isinstance(b, dict) and b.get("tools"):
        last = b
m = [x for x in (last or {}).get("messages", []) if x.get("role") == "user"]
c = m[-1]["content"] if m else []
c = [{"type": "text", "text": c}] if isinstance(c, str) else c
out = []
for x in c:
    if x.get("type") == "image": out.append("image")
    elif x.get("type") == "text" and not x["text"].lstrip().startswith("<system-reminder"): out.append("text:" + x["text"])
print(" | ".join(out))
PY
}
# probe (#136): where a bracketed paste of an image path lands in the box, with text around it, in a
# plain prompt and after a slash command; what the hook and the model get
s_probe_image_path() {
  e2e_setup
  mkdir -p "$CL/commands"; printf 'Echo this: $ARGUMENTS\n' > "$CL/commands/echo.md"
  e2e_launch
  turn "warm up" >/dev/null
  _png "$HOME/work/pic.png"
  local P="$HOME/work/pic.png" n att
  _probe_case() {  # <label> <keys...as eval>
    key C-u C-u C-u; sleep 0.3
    eval "$2"; sleep 0.8
    note "$1 box: $(box | paste -sd'|')"
    n="$(nevents Stop)"; key Enter; wait_event 30 Stop $((n + 1)) || note "$1 no Stop"
    sleep 0.3
    note "$1 hook prompt: $(events UserPromptSubmit .prompt | tail -n1) attachments: $(events UserPromptSubmit '.attachments // [] | map(.file_path) | join(",")' | tail -n1)"
    note "$1 model: $(last_blocks)"
  }
  _probe_case A 'lit "look at "; tpaste "$P"; sleep 0.6; lit " please"'
  att="$(events UserPromptSubmit '.attachments[0].file_path // empty' | tail -n1)"
  _probe_case B 'lit "/echo look at "; sleep 0.3; tpaste "$P"; sleep 0.6; lit " please"'
  _probe_case C 'tpaste "$P"; sleep 0.6; lit " after the image"'
  _probe_case D 'lit "/echo glued:"; sleep 0.3; tpaste "$P"; sleep 0.6; lit "tail"'
  [ -n "$att" ] && _probe_case E 'lit "/echo hook path "; sleep 0.3; tpaste "$att"; sleep 0.6; lit " end"'
  _probe_case F 'lit "/echo one"; key M-Enter; lit "two"; key M-Enter; lit "three"'
  _probe_case G 'lit "/echo "; tpaste "$P"; sleep 0.6; tpaste "$P"; sleep 0.6; lit " two"'
  _probe_case H 'lit "/echo long $(printf "y%.0s" $(seq 900)) end"'
  _probe_case I 'lit "/echo "; tpaste "$(printf "q1\nq2\nq3\nq4\nq5")"; sleep 0.6; lit " after paste"'
  pass "$SCEN" "measured"
}

# all_blocks: every user message of the last main-loop request after the first one, block types and
# the first 80 characters of each text
all_blocks() {
  python3 - "$E/requests.log" <<'PY'
import json, sys
last = None
for l in open(sys.argv[1], encoding="utf-8").read().splitlines():
    b = json.loads(l).get("body")
    if isinstance(b, dict) and b.get("tools"):
        last = b
out = []
for i, m in enumerate((last or {}).get("messages", [])[-4:]):
    c = m.get("content")
    c = [{"type": "text", "text": c}] if isinstance(c, str) else c
    for x in c:
        t = x.get("type")
        out.append(m["role"] + ":" + (("text:" + x["text"][:80].replace("\n", "\\n")) if t == "text" else t))
print(" | ".join(out))
PY
}
s_probe_image_path2() {
  e2e_setup
  mkdir -p "$CL/commands"; printf 'Echo this: $ARGUMENTS\n' > "$CL/commands/echo.md"
  e2e_launch
  turn "warm up" >/dev/null
  _png "$HOME/work/pic.png"
  local P="$HOME/work/pic.png" n
  _probe_case2() {
    key C-u C-u C-u; sleep 0.3
    eval "$2"; sleep 0.8
    note "$1 box: $(box | paste -sd'|')"
    n="$(nevents Stop)"; key Enter; wait_event 30 Stop $((n + 1)) || note "$1 no Stop"
    sleep 0.3
    note "$1 hook prompt: $(events UserPromptSubmit .prompt | tail -n1 | cut -c1-200)"
    note "$1 model: $(all_blocks)"
  }
  _probe_case2 B 'lit "/echo look at "; sleep 0.3; tpaste "$P"; sleep 0.6; lit " please"'
  note "images dir: $(ls -la /tmp/claude-$(id -u)/*/*/images/ 2>&1 | tr '\n' '|')"
  note "tmp tree: $(find /tmp/claude-$(id -u) -maxdepth 4 2>&1 | head -30 | tr '\n' '|')"
  local L900; L900="$(printf "y%.0s" $(seq 900))"
  _probe_case2 H1 'lit "/echo c100 "; for ((i = 0; i < 900; i += 100)); do lit "${L900:i:100}"; done; lit " end"'
  _probe_case2 H2 'lit "/echo c100s "; for ((i = 0; i < 900; i += 100)); do lit "${L900:i:100}"; sleep 0.05; done; lit " end"'
  _probe_case2 H3 'lit "/echo c400 "; for ((i = 0; i < 900; i += 400)); do lit "${L900:i:400}"; done; lit " end"'
  _probe_case2 H4 'lit "/echo c700 $(printf "z%.0s" $(seq 700))"'
  _probe_case2 H5 'lit "/echo c799 $(printf "z%.0s" $(seq 790))"'
  pass "$SCEN" "measured"
}

# probe (#136): two images, the second pasted in front of the first: the order of attachments, and which
# file images/<N> holds
s_probe_two_images() {
  e2e_setup; e2e_launch
  turn "warm up" >/dev/null
  _png "$HOME/work/a.png" 255; _png "$HOME/work/b.png" 10
  local n sd f
  lit "mid "; tpaste "$HOME/work/a.png"; sleep 0.6; key C-a; sleep 0.3; tpaste "$HOME/work/b.png"; sleep 0.6; lit " start"; sleep 0.5
  note "box: $(box | paste -sd'|')"
  n="$(nevents Stop)"; key Enter; wait_event 30 Stop $((n + 1)) || note "no Stop"
  note "prompt: $(events UserPromptSubmit .prompt | tail -n1)"
  note "a=$(sha256sum < "$HOME/work/a.png" | cut -c1-8) b=$(sha256sum < "$HOME/work/b.png" | cut -c1-8)"
  for f in $(events UserPromptSubmit '.attachments // [] | .[].file_path' | tail -n 2 | tr -d '"'); do note "attachment: $(sha256sum < "$f" | cut -c1-8) ${f##*/}"; done
  sd="$(dirname "$(ls -d /tmp/claude-$(id -u)/*/*/images)")"
  for f in "$sd"/images/*; do note "images/${f##*/}: $(sha256sum < "$f" | cut -c1-8)"; done
  pass "$SCEN" "measured"
}

# ---- the compact itself runs into the usage limit (#159): switch without it, and send the session on ----
LIMIT_ERR="This request would exceed your account's rate limit."
_resume_sent() { turns | grep -qF 'compact 失敗了'; }
s_compact_limit_forced() {
  e2e_setup; e2e_launch
  big_context "\"tool_when\":\"RUNTOOL\",\"tool_cmd\":\"sleep 2\",\"tool_gate\":\"tool.go\",\"compact_error\":\"$LIMIT_ERR\""
  start_gated_turn
  threshold; release_tool
  ok "the session is sent on after the failed compact" e2e_wait 60 _resume_sent
  e2e_wait 15 idle
  eq "the failed /compact was not sent again" 1 "$(compacts)"
  eq "the account was switched once" 1 "$(switched)"
}

# (cswap still shows the account far under the threshold: the planned flow compacts before it, and cswap's numbers lag)
s_compact_limit_planned() {
  local f
  e2e_setup
  # (an account without an email has no hint file name, so the helper would read none for it)
  jq '.accounts[0].email = "one@e2e.test" | .accounts[1].email = "two@e2e.test"' "$E/cswap.json" > "$E/c.json" && mv "$E/c.json" "$E/cswap.json"
  jq '.oauthAccount = {emailAddress: "one@e2e.test"}' "$HOME/.claude.json" > "$E/c.json" && mv "$E/c.json" "$HOME/.claude.json"
  e2e_launch
  big_context "\"compact_error\":\"You've hit your 5-hour limit\""
  # (a planned flow waiting for its compact: a /compact typed then counts as its own)
  f="$(ls /tmp/claude-"$(id -u)"/*/*/smart-compact-state)"
  { cat "$f"; printf '%s\n' phase=to-compact kind=planned "phase_at=$(date +%s)"; } > "$f.tmp" && mv "$f.tmp" "$f"
  submit "/compact"
  ok "the session is sent on after the failed compact" e2e_wait 60 _resume_sent
  e2e_wait 15 idle
  eq "the failed /compact was not sent again" 1 "$(compacts)"
  eq "the account was switched once" 1 "$(switched)"
}
_board_skipped() { grep -Eq "^session $1 skipped " "$(_board)"; }
s_compact_limit_nudged() {
  local sid
  e2e_setup; e2e_launch
  big_context "\"compact_error\":\"$LIMIT_ERR\""
  sid="$(events SessionStart .session_id | tail -n1 | tr -d '"')"
  printf 'started %s\n' "$(date +%s)" > "$(_board)"
  _nudge
  ok "the board skips the session whose nudged /compact failed" e2e_wait 60 _board_skipped "$sid"
  _nudge
  sleep 3
  eq "it was not sent /compact again" 1 "$(compacts)"
  ok "it was not sent on: nobody had told it to stop" bash -c '! grep -qF "compact 失敗了" "$1"' _ "$E/requests.log"
}
# (a StopFailure is not yet a failed compact: a context too long is compacted again with less, and succeeds)
s_compact_retry_succeeds() {
  e2e_setup; e2e_launch
  big_context
  turn "more one"; turn "more two"; e2e_wait 15 idle
  ctl '{"input_tokens":210000,"tool_when":"RUNTOOL","tool_cmd":"sleep 2","tool_gate":"tool.go","ptl_times":1}'
  start_gated_turn
  threshold; release_tool
  ok "繼續 goes out once the retry has compacted" e2e_wait 60 _cont_sent
  e2e_wait 15 idle
  ok "the first attempt did send a StopFailure" test "$(nevents StopFailure)" -ge 1
  ok "nothing was taken for a failed compact" bash -c '! grep -qF "compact 失敗了" "$1"' _ "$E/requests.log"
  eq "the account was switched once" 1 "$(switched)"
}

# ---- planned flow with subagents that do units ----
# _progress <unit>...: a progress file that lists these units, written with pstack's log.sh. Sets PRG.
_progress() {
  local u
  mkdir -p "$HOME/work/.problem-router/progress"
  PRG="$HOME/work/.problem-router/progress/e2e.tsv"
  for u in "$@"; do bash "$LOG_SH" "$PRG" "$u" listed why evidence todo; done
}
# one answer of the fake model each: _text <text> [<delay>], _cmd <command> [<delay>]; _done <unit> [<delay>]: the
# command that marks the unit done; _starts <name> <prompt>: a background subagent; _sends <name> <message>
_text() { jq -nc --arg t "$1" --argjson d "${2:-0}" '{delay: $d, text: $t}'; }
_cmd() { jq -nc --arg c "$1" --argjson d "${2:-0}" '{delay: $d, tool_cmd: $c}'; }
_done() { _cmd "bash $LOG_SH $PRG $1 did why evidence 'done: checked'" "${2:-0}"; }
_starts() { jq -nc --arg n "$1" --arg p "$2" '{delay: 0, tool_name: "Agent", tool_input: {prompt: $p, description: $n, name: $n, subagent_type: "general-purpose", run_in_background: true}}'; }
_sends() { jq -nc --arg n "$1" --arg m "$2" '{delay: 0, tool_name: "SendMessage", tool_input: {to: $n, summary: "go on", message: $m}}'; }
_list() { printf '%s\n' "$@" | jq -sc .; }
# _script <the main agent's answers> <{"<word of a subagent's prompt>": its answers}>, with a context large enough to arm
_script() { ctl "$(jq -nc --argjson a "$1" --argjson j "$2" '{input_tokens: 210000, answers: $a, job_answers: $j}')"; }
# _sub_session <unit>...: an idle session with these units listed. At the usage and unit cost set here a finished unit
# leaves no budget on this account, and the idle one, which the planned query can switch to, has a budget of 2
_sub_session() {
  e2e_setup
  [ -z "${SUB_STATUSLINE:-}" ] || _role_statusline
  jq '.messageIdleNotifThresholdMs = 5000' "$HOME/.claude.json" > "$E/c.json" && mv "$E/c.json" "$HOME/.claude.json"
  e2e_launch tmux "${SUB_WIDTH:-100}" "${SUB_HEIGHT:-30}" || return 1
  big_context
  f="$(ls /tmp/claude-"$(id -u)"/*/*/smart-compact-state)"
  e2e_usage 60; _unit_cost 40
  mkdir -p "$HOME/.local/share/claude-swap/configs"
  local n
  for n in 1 2; do
    printf '{"oauthAccount":{"userRateLimitTier":"default_claude_max_5x"}}\n' > "$HOME/.local/share/claude-swap/configs/.claude-config-$n-e2e.json"
  done
  _progress "$@"
}
# _heard <who> <text>...: how many requests of one agent hold every <text>; <who> is the JOB... of a subagent's prompt,
# or main
_heard() {
  python3 - "$E/requests.log" "$@" <<'PY'
import json, re, sys
n = 0
for line in open(sys.argv[1], encoding="utf-8"):
    b = json.loads(line).get("body")
    if not isinstance(b, dict) or not b.get("tools"):
        continue
    msgs = b.get("messages") or []
    job = re.search(r"JOB[A-Z]+", json.dumps(msgs[:1], ensure_ascii=False))
    if (job.group(0) if job else "main") == sys.argv[2] and all(t in json.dumps(msgs, ensure_ascii=False) for t in sys.argv[3:]):
        n += 1
print(n)
PY
}
_has_heard() { [ "$(_heard "$1" "$2")" -ge 1 ]; }
# _times <who> <text>: how often <text> is in that agent's longest conversation
_times() {
  python3 - "$E/requests.log" "$1" "$2" <<'PY'
import json, re, sys
most = 0
for line in open(sys.argv[1], encoding="utf-8"):
    b = json.loads(line).get("body")
    if not isinstance(b, dict) or not b.get("tools"):
        continue
    msgs = b.get("messages") or []
    job = re.search(r"JOB[A-Z]+", json.dumps(msgs[:1], ensure_ascii=False))
    if (job.group(0) if job else "main") == sys.argv[2]:
        most = max(most, json.dumps(msgs, ensure_ascii=False).count(sys.argv[3]))
print(most)
PY
}
# _said <text>: a turn of the main agent ended with it
_said() { events Stop .last_assistant_message | grep -qF "\"$1\""; }
_main_tools() { events PostToolUse 'select(.agent_id == null) | .tool_name' | tr -d '"' | paste -sd' '; }
_agent_of() { events PostToolUse "select((.tool_input.command // \"\") | contains(\"$1\")) | .agent_id" | tail -n1; }
# _role_statusline: the role's statusline, as tasks/statusline.yml installs it, but refreshed every 3 s. Its lines take
# room from the input box.
_role_statusline() {
  install -m 0755 "$SRC/statusline.sh" "$CL/statusline.sh"
  CLAUDE_CONFIG_DIR="$CL" CLAUDE_STATUSLINE_PATH="$CL/statusline.sh" bash "$SRC/install_statusline_settings.bash" >/dev/null
  # (a render that is still running at the next refresh is cancelled: on a slow machine the line would never be drawn)
  jq '.statusLine.refreshInterval = 3' "$CL/settings.json" > "$E/s.json" && mv "$E/s.json" "$CL/settings.json"
}
# The /compact text has to fit the input box of an 80x24 window that also shows the role's statusline, with its line
# for the units: Enter is pressed only once the box shows all of it.
s_planned_small_window() {
  local f PRG
  SUB_STATUSLINE=1 SUB_WIDTH=80 SUB_HEIGHT=24 _sub_session 7.1 7.2 || return
  _script "$(_list "$(_done 7.1 1)" "$(_text "$MARK")" "$(_text 'all done')")" '{}'
  submit "start the work"
  ok "the statusline shows the units left" e2e_wait 30 screen_has '📋'
  ok "compacted" wait_event 90 PostCompact 1
  ok "繼續 went out after the compact" e2e_wait 30 _cont_sent
  eq "compacted once, switched once" "1 1" "$(compacts) $(switched)"
}
s_forced_small_window() {
  local PRG
  e2e_setup
  _role_statusline
  e2e_launch tmux 80 24 || return
  _progress 7.1 7.2
  big_context
  _script "$(_list "$(_done 7.1)" "$(_text recorded)")" '{}'
  turn "record a unit" >/dev/null || bad "$SCEN" "record a unit" "no Stop"
  ok "the statusline shows the units left" e2e_wait 30 screen_has '📋'
  e2e_wait 15 idle
  ctl '{"input_tokens":210000,"tool_when":"RUNTOOL","tool_cmd":"sleep 2","tool_gate":"tool.go"}'
  start_gated_turn
  threshold; release_tool
  ok "compacted" wait_event 40 PostCompact 1
  ok "繼續 went out after the compact" e2e_wait 30 _cont_sent
  eq "compacted once, switched once" "1 1" "$(compacts) $(switched)"
}
# The subagent is told to stop between two units; the main agent that only waits for it is told by the report that wakes
# it, stops, is compacted, and sends the same subagent on.
s_planned_sub_pause() {
  local f PRG sub pause
  _sub_session 7.1 7.2 || return
  sub="$(H SMART_COMPACT_SUBAGENT_PAUSE_TEXT)" pause="$(H SMART_COMPACT_PAUSE_TEXT)"
  _script "$(_list "$(_starts worker-a 'JOBALPHA: do the units 7.1 and 7.2')" "$(_text waiting)" \
      "$(_text "$MARK")" "$(_sends worker-a 'RESUME do 7.2')" "$(_text sent)" "$(_text 'all done')")" \
    "{\"JOBALPHA\": $(_list "$(_done 7.1 5)" "$(_text 'REPORT 7.1 done, 7.2 left, paused as the system asked' 2)" \
      "$(_done 7.2)" "$(_text 'REPORT 7.2 done')")}"
  submit "start the work"
  ok "compacted" wait_event 90 PostCompact 1
  ok "繼續 went out after the compact" e2e_wait 30 _cont_sent
  ok "the main agent heard the second report" e2e_wait 40 _said 'all done'
  e2e_wait 20 idle
  snap after
  ok "the subagent got the text after its unit" _has_heard JOBALPHA "$sub"
  eq "the main agent never got the subagent's text" 0 "$(_heard main "$sub")"
  ok "the main agent got the pause request with the report" _has_heard main "$pause"
  eq "it made no tool call while it waited" "Agent SendMessage" "$(_main_tools)"
  ok "the same subagent did the next unit" test -n "$(_agent_of ' 7.1 ')" -a "$(_agent_of ' 7.1 ')" = "$(_agent_of ' 7.2 ')"
  ok "it did that in the transcript that was told to stop" test "$(_heard JOBALPHA "$sub" 'RESUME do 7.2')" -ge 1
  eq "it was told once, not again after the switch" 1 "$(_times JOBALPHA "$sub")"
  ok "the compact is told to keep the stopped subagent" grep -qF '待接續 subagent (名稱/id' <(grep 'TEXT ONLY' "$E/requests.log")
  eq "compacted once, switched once" "1 1" "$(compacts) $(switched)"
}
# The report comes while the main agent is still writing its answer.
s_planned_sub_pause_busy_main() {
  local f PRG sub pause
  _sub_session 7.1 7.2 || return
  sub="$(H SMART_COMPACT_SUBAGENT_PAUSE_TEXT)" pause="$(H SMART_COMPACT_PAUSE_TEXT)"
  _script "$(_list "$(_starts worker-a 'JOBALPHA: do the units 7.1 and 7.2')" "$(_text waiting 8)" \
      "$(_text "$MARK")" "$(_sends worker-a 'RESUME do 7.2')" "$(_text sent)" "$(_text 'all done')")" \
    "{\"JOBALPHA\": $(_list "$(_done 7.1 1)" "$(_text 'REPORT 7.1 done, 7.2 left, paused as the system asked' 1)" \
      "$(_done 7.2)" "$(_text 'REPORT 7.2 done')")}"
  submit "start the work"
  ok "compacted" wait_event 90 PostCompact 1
  ok "the main agent heard the second report" e2e_wait 60 _said 'all done'
  snap after
  ok "the subagent got the text after its unit" _has_heard JOBALPHA "$sub"
  ok "the main agent got the pause request" _has_heard main "$pause"
  eq "compacted once, switched once" "1 1" "$(compacts) $(switched)"
}
# Two subagents finish a unit at about the same time and each is told; one that only reads the progress file is not.
s_planned_sub_pause_two() {
  local f PRG sub
  _sub_session 7.1 7.2 8.1 8.2 || return
  sub="$(H SMART_COMPACT_SUBAGENT_PAUSE_TEXT)"
  _script "$(_list "$(_starts worker-a 'JOBALPHA: do the units 7.1 and 7.2')" \
      "$(_starts worker-b 'JOBBETA: do the units 8.1 and 8.2')" \
      "$(_starts reviewer 'JOBGAMMA: read the progress file')" "$(_text waiting)")" \
    "{\"JOBALPHA\": $(_list "$(_done 7.1 6)" "$(_text 'REPORT alpha paused' 1)"),
      \"JOBBETA\": $(_list "$(_done 8.1 6)" "$(_text 'REPORT beta paused' 1)"),
      \"JOBGAMMA\": $(_list "$(_cmd "tail -n 2 $PRG; cat $LOG_SH" 9)" "$(_cmd 'echo still reading' 1)" "$(_text 'REPORT gamma read it')")}"
  submit "start the work"
  ok "all three reported" e2e_wait 60 _has_heard main 'REPORT gamma read it'
  e2e_wait 20 _has_heard main 'REPORT alpha paused'
  e2e_wait 20 _has_heard main 'REPORT beta paused'
  sleep 2
  snap after
  ok "the first worker was told" _has_heard JOBALPHA "$sub"
  ok "the second worker was told" _has_heard JOBBETA "$sub"
  eq "the reader was told nothing" 0 "$(_heard JOBGAMMA "$sub")"
  ok "the reader did use its tools after the flow armed" test "$(_agent_of 'still reading')" != ''
  ok "the main agent got the pause request" _has_heard main "$(H SMART_COMPACT_PAUSE_TEXT)"
  eq "no marker, so no compact" "0 0" "$(compacts) $(switched)"
}
# The user skips after the subagent was told: the main agent gets the cancel with the report and sends the same one on.
s_planned_sub_skip() {
  local f PRG sub cancel
  _sub_session 7.1 7.2 || return
  sub="$(H SMART_COMPACT_SUBAGENT_PAUSE_TEXT)" cancel="$(H SMART_COMPACT_CANCEL_TEXT)"
  _script "$(_list "$(_starts worker-a 'JOBALPHA: do the units 7.1 and 7.2')" "$(_text waiting)" \
      "$(_sends worker-a 'RESUME do 7.2')" "$(_text sent)" "$(_text 'all done')")" \
    "{\"JOBALPHA\": $(_list "$(_done 7.1 5)" "$(_text 'REPORT 7.1 done, 7.2 left, paused as the system asked' 12)" \
      "$(_done 7.2)" "$(_text 'REPORT 7.2 done')")}"
  submit "start the work"
  ok "the subagent got the text after its unit" e2e_wait 40 _has_heard JOBALPHA "$sub"
  e2e_wait 10 idle
  submit "/smart-compact-skip"
  ok "the skip was taken while the subagent was still writing its report" e2e_wait 8 _state_has '^pending_inject=cancel$'
  ok "the main agent heard the second report" e2e_wait 60 _said 'all done'
  e2e_wait 20 idle
  snap after
  ok "the main agent got the cancel with the report" _has_heard main "$cancel"
  eq "it never got a pause request" 0 "$(_heard main "$(H SMART_COMPACT_PAUSE_TEXT)")"
  ok "the same subagent did the next unit" test -n "$(_agent_of ' 7.1 ')" -a "$(_agent_of ' 7.1 ')" = "$(_agent_of ' 7.2 ')"
  eq "not told to stop again, not compacted, not switched" "1 0 0" "$(_times JOBALPHA "$sub") $(compacts) $(switched)"
}
# The account runs out while the main agent only waits: one subagent has stopped as it was told, and the other one's
# next tool call starts the forced flow. The main agent hears no stop request, so 繼續 is what sends the stopped one on.
s_planned_sub_forced() {
  local f PRG
  _sub_session 7.1 7.2 || return
  # B's command goes on once the test has seen 7.2 done. Its own limit is over the 110 s the waits below add up to and
  # under the Bash tool's 120 s.
  _script "$(_list "$(_starts worker-a 'JOBALPHA: do the units 7.1 and 7.2')" "$(_starts worker-b 'JOBBETA: read the docs')" \
      "$(_text waiting)" "$(_text 'still waiting for beta')" "$(_sends worker-a 'RESUME do 7.2')" "$(_text sent)" "$(_text 'all done')")" \
    "{\"JOBALPHA\": $(_list "$(_done 7.1 5)" "$(_text 'REPORT 7.1 done, 7.2 left, paused as the system asked' 1)" \
      "$(_done 7.2)" "$(_text 'REPORT 7.2 done')"),
      \"JOBBETA\": $(_list "$(_cmd "end=\$((SECONDS + 115)); until [ -e $E/beta.release ] || [ \$SECONDS -ge \$end ]; do sleep 0.2; done; echo BETA-\$((40 + 2))" \
        | jq -c '. + {gate: "beta.go"}')" "$(_text 'REPORT beta done')")}"
  submit "start the work"
  ok "the first subagent stopped and reported" e2e_wait 40 _has_heard main 'paused as the system asked'
  ok "the main agent waits for the other one" e2e_wait 20 _said 'still waiting for beta'
  ok "the planned flow still asks it to stop" _state_has '^phase=armed$'
  threshold; touch "$E/beta.go"
  ok "compacted" wait_event 40 PostCompact 1
  ok "繼續 went out after the compact" e2e_wait 30 _cont_sent
  ok "the stopped subagent did the next unit" e2e_wait 40 _has_heard main 'REPORT 7.2 done'
  touch "$E/beta.release"
  ok "the other subagent went on to its report" e2e_wait 40 _has_heard main 'REPORT beta done'
  e2e_wait 20 idle
  snap after
  eq "it was sent on with SendMessage" "Agent Agent SendMessage" "$(_main_tools)"
  ok "the same subagent did it" test -n "$(_agent_of ' 7.1 ')" -a "$(_agent_of ' 7.1 ')" = "$(_agent_of ' 7.2 ')"
  eq "it did not wait for the other one: its unit was done first" "7.2 BETA" \
    "$(events PostToolUse '.tool_input.command // "" | if contains(" 7.2 ") then "7.2" elif contains("BETA") then "BETA" else empty end' | tr -d '"' | paste -sd' ')"
  eq "the other one's command ran through the compact" "PostCompact PostToolUse" \
    "$(jq -r 'select(.hook_event_name == "PostCompact" or (.hook_event_name == "PostToolUse" and ((.tool_input.command // "") | contains("BETA")))) | .hook_event_name' "$E/events.log" | paste -sd' ')"
  ok "and its output reached it" _has_heard JOBBETA 'BETA-42'
  eq "the main agent got no stop request of the forced flow" 0 "$(_heard main "$(H SMART_COMPACT_STOP_TEXT)")"
  eq "compacted once, switched once" "1 1" "$(compacts) $(switched)"
}

# ---- the planned switch from an empty session ----
# Nothing here writes the state or the history: the fake model's log.sh calls and the hook build both, and the test only
# plays the world outside (the model's answers, the usage cswap reports, the typing). A held answer keeps the flow still
# while the statusline of that step is read.

# _accounts: cswap's two max_5x accounts, account 1 active at 20 % of its 5-hour window. The reset times are written once:
# one that moves would make every history entry a new baseline, and no unit would get a cost.
_accounts() {
  local r n
  r="$(date -u -d '+3 hours' +%FT%TZ)"
  jq -n --arg r "$r" '{accounts: [1, 2 | {number: ., email: "account\(.)@example.com", active: (. == 1), usageStatus: "ok",
      disabled: false, usageAgeSeconds: 5,
      usage: {fiveHour: {pct: (if . == 1 then 20 else 0 end), resetsAt: $r}, sevenDay: {pct: 10, resetsAt: $r}}}]}' > "$E/cswap.json"
  mkdir -p "$HOME/.local/share/claude-swap/configs"
  for n in 1 2; do
    printf '{"oauthAccount":{"userRateLimitTier":"default_claude_max_5x"}}\n' > "$HOME/.local/share/claude-swap/configs/.claude-config-$n-e2e.json"
  done
}
# _spend: a unit's work, 15 % more of the active account's 5-hour window
_spend() { jq '(.accounts[] | select(.active)).usage.fiveHour.pct += 15' "$E/cswap.json" > "$E/spend.json" && mv "$E/spend.json" "$E/cswap.json"; }
_active() { jq '.accounts[] | select(.active).number' "$E/cswap.json"; }
# _gated <gate> <answer>: the answer is held until _go <gate>; _at <gate> <step>: waits until the fake API holds it
_gated() { jq -c --arg g "$1" '. + {gate: $g}' <<< "$2"; }
_at() { e2e_wait 60 test -e "$E/$1.waiting" && return 0; bad "$SCEN" "the flow got to: $2" "$(cap | tail -n 12 | tr '\n' '|')"; return 1; }
_go() { touch "$E/$1"; }
# _screen <name>: one look at the screen, kept with its colours (snap-<name>.ansi) and without (.txt)
_screen() {
  tmux capture-pane -e -p -t "$PANE" > "$E/snap-$1.ansi"
  sed 's/\x1b\[[0-9;:]*m//g' "$E/snap-$1.ansi" > "$E/snap-$1.txt"
}
# the statusline's line of the flow in a screen, from its mark on
_flow_line() { sed -n 's/^.*\(📋.*[^ ]\) *$/\1/p' | tail -n1; }
# _screen_shows <name> <line>: a new _screen, and whether it has that line
_screen_shows() { _screen "$1"; [ "$(_flow_line < "$E/snap-$1.txt")" = "$2" ]; }
# whether that line of a screen with colours is drawn in the warning colour: bold, in the statusline's orange as Claude
# Code draws it (its true colour, or colour 180 where it has 256)
_colour() { if grep '📋' "$1" | tail -n1 | grep -qE $'\e\\[1m\e\\[38;(5;180|2;224;175;104)m📋'; then echo orange; else echo plain; fi; }
# _step <name> <line> <orange|plain>: waits for a screen with the line, and checks the line and its colour in that very
# screen, which is kept (the last one looked at when none has the line)
_step() {
  e2e_wait 20 _screen_shows "$1" "$2"
  eq "$1: the statusline" "$2" "$(_flow_line < "$E/snap-$1.txt")"
  eq "$1: its colour" "$3" "$(_colour "$E/snap-$1.ansi")"
}
# _writers <unit>...: who marked each one done
_writers() {
  local u
  for u in "$@"; do
    events PostToolUse "select((.tool_input.command // \"\") | contains(\" $u did \")) | if .agent_id then \"sub\" else \"main\" end" | tr -d '"'
  done | paste -sd' '
}
# _order <subagent's stop text> <main agent's>: "ok" when every step of the planned switch happened, each after the one
# before, by the times in the spy's, the fake cswap's and the fake API's logs; else the steps with their times
_order() {
  python3 - "$E" "$MARK" "$1" "$2" <<'PY'
import json, re, sys
e, mark, sub_text, main_text = sys.argv[1:]
events = [json.loads(l) for l in open(e + "/events.log", encoding="utf-8")]
requests = []
for line in open(e + "/requests.log", encoding="utf-8"):
    r = json.loads(line)
    b = r.get("body")
    if not isinstance(b, dict) or not b.get("tools"):
        continue
    msgs = b.get("messages") or []
    job = re.search(r"JOB[A-Z]+", json.dumps(msgs[:1], ensure_ascii=False))
    requests.append((r["ts"], job.group(0) if job else "main", json.dumps(msgs, ensure_ascii=False)))


def event(name, want=lambda x: True):
    return next((x["_ts"] for x in events if x["hook_event_name"] == name and want(x)), None)


def call(words, sub):
    def want(x):
        command = x.get("tool_input", {}).get("command", "")
        return bool(x.get("agent_id")) == sub and all(w in command for w in words)
    return event("PostToolUse", want)


def request(who, text):
    return next((t for t, job, body in requests if job == who and text in body), None)


switch = next((float(l.split()[0]) for l in open(e + "/cswap.log", encoding="utf-8") if l.split()[1:] == ["cswap", "switch", "2"]), None)
steps = [
    ("units listed", call([" 7.6 listed "], False)),
    ("7.1 done", call([" 7.1 did "], False)),
    ("7.2 done", call([" 7.2 did "], False)),
    ("7.3 done by the subagent", call([" 7.3 did "], True)),
    ("7.4 done by the subagent", call([" 7.4 did "], True)),
    ("subagent told to stop", request("JOBALPHA", sub_text)),
    ("report", event("UserPromptSubmit", lambda x: "REPORT 7.4 done" in x["prompt"])),
    ("main agent told to stop", request("main", main_text)),
    ("marker", event("Stop", lambda x: x.get("last_assistant_message", "").strip() == mark)),
    ("PreCompact", event("PreCompact", lambda x: x.get("trigger") == "manual")),
    ("PostCompact", event("PostCompact")),
    ("switch", switch),
    ("go on", event("UserPromptSubmit", lambda x: x["prompt"] == "繼續")),
    ("progress file read", call(["cat ", "e2e.tsv"], False)),
    ("subagent sent on", event("PostToolUse", lambda x: x.get("tool_name") == "SendMessage" and not x.get("agent_id"))),
    ("7.5 done by the subagent", call([" 7.5 did "], True)),
]
times = [t for _, t in steps]
if None not in times and all(a < b for a, b in zip(times, times[1:])):
    print("ok")
else:
    start = min(t for t in times if t is not None) if any(times) else 0
    print("; ".join(f"{n} {'-' if t is None else format(t - start, '.2f')}" for n, t in steps))
PY
}
s_planned_from_empty() {
  local PRG sub pause list
  e2e_setup
  _role_statusline
  _accounts
  # (the screen of stopped has to be read before idle_prompt moves the flow on)
  jq '.messageIdleNotifThresholdMs = 10000' "$HOME/.claude.json" > "$E/c.json" && mv "$E/c.json" "$HOME/.claude.json"
  e2e_launch tmux 100 40 || return
  PRG="$HOME/work/.problem-router/progress/e2e.tsv"
  sub="$(H SMART_COMPACT_SUBAGENT_PAUSE_TEXT)" pause="$(H SMART_COMPACT_PAUSE_TEXT)"
  list="$(printf "bash $LOG_SH $PRG 7.%s listed why evidence todo; " 1 2 3 4 5 6)"
  eq "it starts with no progress file and no history" 0 "$(ls "$PRG" /tmp/claude-"$(id -u)"/*/smart-compact-unit-history 2>/dev/null | wc -l)"
  # (the marker's answer takes a second: the statusline counts a turn that starts and ends within the same second as still
  # running, and the screens kept for stopped and compacting would show 0 % on line 2, which no row checks)
  _script "$(_list "$(_cmd "$list")" \
      "$(_gated listed "$(_done 7.1)")" \
      "$(_gated one "$(_done 7.2)")" \
      "$(_gated two "$(_starts worker-a 'JOBALPHA: do the units from 7.3 on')")" \
      "$(_text waiting)" \
      "$(_gated told "$(_text "$MARK" 1)")" \
      "$(_gated switched "$(_cmd "cat $PRG")")" \
      "$(_sends worker-a 'RESUME do 7.5')" "$(_text sent)" "$(_text 'all done')")" \
    "{\"JOBALPHA\": $(_list "$(_done 7.3)" "$(_gated three "$(_done 7.4)")" \
      "$(_gated four "$(_text 'REPORT 7.4 done, 7.5 and 7.6 left, paused as the system asked')")" \
      "$(_gated resumed "$(_done 7.5)")" "$(_gated five "$(_text 'REPORT 7.5 done')")")}"
  jq -c '. + {compact_gate: "compacting"}' "$E/ctl.json" > "$E/ctl.new" && mv "$E/ctl.new" "$E/ctl.json"
  submit "start the work"

  _at listed 'six units listed' || return
  _step 01-listed '📋 6 left · budget ?' plain
  _spend; _go listed
  _at one '7.1 done' || return
  _step 02-done-7.1 '📋 5 left · budget ?' plain
  _spend; _go one
  _at two '7.2 done' || return
  _step 03-done-7.2 '📋 4 left · budget 3' plain
  _spend; _go two
  _at three '7.3 done' || return
  _step 04-done-7.3 '📋 3 left · budget 2' orange
  eq "with a budget of 2 or more nobody is told to stop" "0 0 0" "$(_heard main "$pause") $(_heard JOBALPHA "$sub") $(compacts)"
  _spend; _go three

  _at four '7.4 done' || return
  _step 05-armed '📋 2 left · budget 1 [armed]' orange
  ok "the subagent that finished the unit got the stop text" _has_heard JOBALPHA "$sub"
  eq "the main agent has neither text yet" "0 0" "$(_heard main "$sub") $(_heard main "$pause")"
  _go four
  _at told 'the report at the main agent' || return
  _screen 06-told
  ok "the main agent got the pause request with the report" _came_with 'REPORT 7.4 done' "$pause"
  _go told
  _step 07-stopped '📋 2 left · budget 1 [stopped]' orange

  # idle_prompt types the /compact, the test submits nothing here
  _at compacting 'the /compact' || return
  _step 08-compacting '📋 2 left · budget 1 [compacting]' orange
  eq "not switched before the compact is over" "0 1" "$(switched) $(_active)"
  ok "the compact is told to have the progress file read first" grep -qF 'compact 後先讀進度檔再接著做' <(grep 'TEXT ONLY' "$E/requests.log")
  _go compacting
  _at switched '繼續 after the compact' || return
  _step 09-continued '📋 2 left · budget 6' plain
  # (the state file is read: a line drawn before the hook wrote its phase has no label either)
  eq "繼續 ended the flow" 3 "$(state | grep -cx -e phase=standby -e pending_inject= -e suppress=0)"
  eq "compacted once, switched once, to account 2" "1 1 2" "$(compacts) $(switched) $(_active)"
  _go switched

  _at resumed 'the subagent sent on' || return
  _screen 10-sent-on
  ok "the main agent read 7.4 as done in the progress file" _has_heard main '7.4\tdid'
  _spend; _go resumed
  _at five '7.5 done' || return
  _step 11-done-7.5 '📋 1 left · budget 5' plain
  _go five
  ok "the main agent heard the second report" e2e_wait 40 _said 'all done'
  e2e_wait 20 idle
  _screen 12-end
  eq "the flow did not start again" 3 "$(state | grep -cx -e phase=standby -e pending_inject= -e suppress=0)"

  eq "every step, in this order" ok "$(_order "$sub" "$pause")"
  eq "who marked the units done" "main main sub sub sub" "$(_writers 7.1 7.2 7.3 7.4 7.5)"
  ok "the same subagent did the unit after the switch" test -n "$(_agent_of ' 7.4 did ')" -a "$(_agent_of ' 7.4 did ')" = "$(_agent_of ' 7.5 did ')"
  eq "it was told to stop once, not again after the switch" 1 "$(_times JOBALPHA "$sub")"
  # (the requests that hold 繼續 as a turn of its own are the ones after the switch)
  eq "after the switch the main agent is told neither to stop nor that the stop is off" "0 0" \
    "$(_heard main '"繼續"' "$pause") $(_heard main '"繼續"' "$(H SMART_COMPACT_CANCEL_TEXT)")"
  eq "in all, compacted once, switched once and went on once" "1 1 1" \
    "$(compacts) $(grep -c ' cswap switch ' "$E/cswap.log") $(turns | grep -c '"繼續"')"
  # (units done, account and 5-hour cost of each line. An account's first line has no cost: nothing to compare it with)
  local a1=account1@example.com-personal a2=account2@example.com-personal
  eq "one line of history for each finished unit, with what it cost" "1:$a1:- 2:$a1:15 3:$a1:15 4:$a1:15 5:$a2:-" \
    "$(awk -F'\t' '{print $3 ":" $4 ":" $10}' /tmp/claude-"$(id -u)"/*/smart-compact-unit-history | paste -sd' ')"
}

# ---- an account pinned: account 1 pinned, requests on account 2, real cswap ----
# (the refusal cswap records is enough to switch away, so only this shows that the hook knows the request account)
_same_key() {
  eq "the hook's account key is cswap's for the request account" \
    "$(bash "$CL/hwap-helper.sh" current | cut -d' ' -f2)" "$(bash -c '. "$1"; __obs_key' _ "$CL/common-helpers.sh")"
}
# the compact is refused because only account 2's <window> is used up
_pin_compact() {
  pin_setup || { bad "$SCEN" "setup" "pin_setup failed"; return; }
  e2e_launch; turn "hello"
  eq ".claude.json names the pinned account" one@example.com "$(jq -r .oauthAccount.emailAddress "$HOME/.claude.json")"
  eq "requests are on account 2" 2 "$(last_acct 200)"
  ok "the statusline names account 2" grep -q two@example.com <(statusline_text)
  ok "and not the pinned one" bash -c '! grep -q one@example.com <<< "$1"' _ "$(statusline_text)"
  _same_key
  pin_wall 2 "$1"
  pin_planned_compact
  ok "the session is sent on after the failed compact" e2e_wait 60 _resume_sent
  e2e_wait 15 idle
  eq "the refused compact was account 2's" 2 "$(last_acct 429)"
  eq "switched to account 1" 1 "$(request_account)"
  eq "which the session goes on with" 1 "$(last_acct 200)"
  eq "no hint marks the pinned account" "" "$(hint_of one)"
}
s_pin_compact_5h() {
  _pin_compact five_hour
  # after the pin is cleared .claude.json is read again, even if cswap's roster says otherwise
  cswap pin --clear >/dev/null
  jq '.oauthAccount.emailAddress = "own@example.com"' "$HOME/.claude.json" > "$E/c.json" && mv "$E/c.json" "$HOME/.claude.json"
  ok "cleared: the statusline names .claude.json's account" grep -q own@example.com <(statusline_text)
}
s_pin_compact_7d() { _pin_compact seven_day; }
# Both used up: account 1's weekly window resets first, so the proxy words account 2's refused 5-hour compact
# as a weekly one, with a made-up reset time.
s_pin_compact_both() {
  local r1
  pin_win 1 7200 3600; pin_win 2 10800 259200
  pin_setup || { bad "$SCEN" "setup" "pin_setup failed"; return; }
  cswap switch 1 >/dev/null
  e2e_launch; turn "hello"
  pin_wall 1 seven_day
  submit "/compact"
  ok "account 1's compact was refused" e2e_wait 30 _compact_failed
  cswap switch 2 >/dev/null
  turn "on two"
  _same_key
  pin_wall 2 five_hour
  pin_planned_compact
  r1="$(pin_reset 1 seven_day)"
  ok "nothing is usable: the gate holds" e2e_wait 60 test -s /tmp/claude-"$(id -u)"/hwap-hold-until
  eq "until account 1's real reset, the earliest" "$((r1 + 120))" "$(cat /tmp/claude-"$(id -u)"/hwap-hold-until)"
  ok "the error text names the other account's window" grep -q 'weekly limit' <<< "$(compact_error)"
  eq "and no hint marks a window of account 2 full" "" "$(hint_of two | grep -w 100)"
}

case "$SCEN" in
  list) declare -F | sed -n 's/^declare -f s_//p' | tr _ - ;;
  '') echo "usage: scenarios.sh <name>|list" >&2; exit 2 ;;
  *) f="s_${SCEN//-/_}"; declare -F "$f" >/dev/null || { echo "no scenario $SCEN" >&2; exit 2; }
     "$f"; e2e_teardown ;;
esac
