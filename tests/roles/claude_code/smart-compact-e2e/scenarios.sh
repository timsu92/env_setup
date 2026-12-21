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
# (#136, tmux role) the same blocked-prompt scenarios under the tmux role's tmux.conf (extended keys, passthrough):
# M-Enter, bracketed paste and Enter still do what they do without it
s_tmuxconf_blocked_multiline() { E2E_TMUX_CONF=1 s_blocked_multiline; ok "the server ran with extended-keys on" _extkeys_on; }
s_tmuxconf_blocked_paste() { E2E_TMUX_CONF=1 s_blocked_paste; ok "the server ran with extended-keys on" _extkeys_on; }
s_tmuxconf_blocked_slash_image() { E2E_TMUX_CONF=1 s_blocked_slash_image; ok "the server ran with extended-keys on" _extkeys_on; }
s_tmuxconf_blocked_slash_bullets() { E2E_TMUX_CONF=1 s_blocked_slash_bullets; ok "the server ran with extended-keys on" _extkeys_on; }
_extkeys_on() { [ "$(tmux show -sv extended-keys 2>/dev/null)" = on ]; }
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

# ---- the user's own stash: clear with Ctrl+U, /compact, type back at once ----
_hint_retype() {  # <how to type the draft> <want box, evaluated after the setup>
  e2e_setup; e2e_launch
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":4'
  submit "RUNTOOL please"; sleep 0.8
  lit "my own stash"; sleep 0.3; key C-s; sleep 0.4
  eval "$1"; sleep 0.5
  ok "the user's own stash shows the draft stashed hint" screen_has "draft stashed"
  snap before
  threshold
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  sleep 3; e2e_wait 10 idle
  ok "compacted once" test "$(compacts)" = 1
  ok "switched once" test "$(switched)" = 1
  eq "the draft typed back right after /compact is in the box, not submitted, not cleared" "$(eval "$2")" "$(box)"
  ok "the user's own stash is still stashed" screen_has "draft stashed"
  ok "the stash never reached the model" turns_lack "my own stash"
  ok "the draft never reached the model" turns_lack "retype"
}
s_hint_retype() { _hint_retype 'lit "the draft to retype"' 'echo "the draft to retype"'; }
s_hint_retype_wrapped() {
  # a wrapped first line and a second line, the cursor moved up into the first one (at 96 columns the first
  # line wraps after 13 words, twice): Down (by screen
  # row) and Ctrl+E (to the end of the line) take it to the end before Ctrl+U; the draft goes back
  # as a paste, which Claude Code's stash coming back would beat without the Ctrl+S that restashes it
  _hint_retype 'lit "$(printf "retype%.0s " $(seq 1 30))end"; key M-Enter; lit "second line"; key Up Up' \
    'R13="$(printf "retype%.0s " $(seq 1 13))"; printf "%s\n%s\n%s\n%s" "${R13% }" "${R13% }" "$(printf "retype%.0s " $(seq 1 4))end" "second line"'
}

# ---- the user's own stash and a draft of several lines, or one taller than the box (#128) ----
# The draft is cleared (a tall one row by row, the hidden rows scrolled in by moving the cursor first), /compact
# goes in, and the draft is typed back at once. At the end the test presses Enter itself, so the text the mock
# gets is compared with what was typed, character for character.
_retype_exact() {  # <draft text> <how to type it>
  e2e_setup; e2e_launch
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":6'
  submit "RUNTOOL please"; sleep 0.8
  lit "my own stash"; sleep 0.3; key C-s; sleep 0.4
  eval "$2"; sleep 0.6
  ok "the user's own stash shows the draft stashed hint" screen_has "draft stashed"
  snap before
  threshold
  wait_event 60 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 60 s"
  sleep 3; e2e_wait 20 idle
  snap after
  ok "compacted once and switched once" test "$(compacts)/$(switched)" = 1/1
  ok "the user's own stash is still stashed" screen_has "draft stashed"
  ok "the stash never reached the model" turns_lack "my own stash"
  ok "the draft never reached the model" turns_lack "draft line"
  [ -z "${3:-}" ] || eval "$3"
  key Enter
  e2e_wait 40 _prompt_is "$1"
  ok "the draft typed back is the draft as it was (the prompt the test submitted, pasted parts put in place)" _prompt_is "$1"
  note "the submitted prompt starts: $(events UserPromptSubmit .prompt | tail -n1 | cut -c1-100)"
}
# _prompt_is <text>: the last UserPromptSubmit's prompt, with Claude Code's <pasted_content> wrappers replaced by
# their text (`\n\n<open>\n<text>\n<close>\n`, and one more `\n` before text that follows unless that is the next
# wrapper, spike Q4), is exactly <text>
_prompt_is() {
  local p; p="$(events UserPromptSubmit .prompt | tail -n1 | jq -r .)"
  [ "$(python3 -c '
import re, sys
p = sys.argv[1]
r = re.compile(r"(?:\n\n)?<pasted_content id=\"([^\"]*)\">\n(.*?)\n?</pasted_content id=\"\1\">(?:\n(?:\n(?!\n<pasted_content))?)?", re.S)
sys.stdout.write(r.sub(lambda m: m.group(2), p))' "$p")" = "$1" ]
}
LINES3="draft line one
draft line two $(printf 'wrapped%.0s ' $(seq 1 15))end
draft line three"
s_hint_retype_lines() {
  # three lines, the middle one wrapped, the cursor moved up into it
  _retype_exact "$LINES3" 'lit "draft line one"; key M-Enter; lit "draft line two $(printf "wrapped%.0s " $(seq 1 15))end"; key M-Enter; lit "draft line three"; key Up Up'
}
TALL_DRAFT="$(for i in $(seq 1 13); do printf 'draft line %s\n' "$i"; done)
draft line 14 $(printf 'wrapped%.0s ' $(seq 1 15))end
draft line 15"
s_hint_retype_tall() {
  # 15 lines (one wrapped) in a box that shows 10 rows: `↑ N more` on its top border
  _retype_exact "$TALL_DRAFT" 'local i; for i in $(seq 1 13); do lit "draft line $i"; key M-Enter; done; lit "draft line 14 $(printf "wrapped%.0s " $(seq 1 15))end"; key M-Enter; lit "draft line 15"; key Up Up Up' \
    'ok "...and after it was typed back" screen_has "↑ [0-9]* more"'
  ok "the box showed only part of the draft before" grep -qE '↑ [0-9]+ more' "$E/snap-before.txt"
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

case "$SCEN" in
  list) declare -F | sed -n 's/^declare -f s_//p' | tr _ - ;;
  '') echo "usage: scenarios.sh <name>|list" >&2; exit 2 ;;
  *) f="s_${SCEN//-/_}"; declare -F "$f" >/dev/null || { echo "no scenario $SCEN" >&2; exit 2; }
     "$f"; e2e_teardown ;;
esac
