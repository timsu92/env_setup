# The parts of claude-tmux-launcher.sh, run inside the container: `bash parts.sh <part>`.
# The outer terminal is pane $OP of the tmux server `-L outer`; its shell runs with TMUX unset
# and types `claude`, which the launcher opens on the default tmux server. Rows are
# `PASS [part] what` / `FAIL [part] what -> got`.
source /repo/tests/roles/claude_code/smart-compact-e2e/lib.sh
SCEN="${1:?part}"
FILES="$REPO/ansible/roles/claude_code/files"
OP=o
O() { tmux -L outer "$@"; }
# lib.sh's helpers read and type into $PANE of the default server; here they work on the outer
# terminal, or on the launcher's pane itself with CAPSRC=inner (what the hook sees)
cap() { if [ "${CAPSRC:-outer}" = inner ]; then tmux capture-pane -p -t "$CPANE"; else O capture-pane -p -t "$OP"; fi; }
key() { O send-keys -t "$OP" "$@"; }
lit() { O send-keys -t "$OP" -l "$1"; }
last_line() { cap | grep -v '^[[:space:]]*$' | tail -1; }

install -m 0755 "$FILES/claude-tmux" "$HOME/.local/bin/claude-tmux"
cp "$REPO/ansible/roles/tmux/files/tmux.conf" "$HOME/.tmux.conf"
mkdir -p "$HOME/zu" "$HOME/zp"
cat > "$HOME/zu/.zshrc" <<RC
source $HOME/e2e/env.sh
source $REPO/ansible/roles/zsh/files/interactive/00-zsh-core.zsh
source $FILES/interactive/65-claude-tmux.zsh
PROMPT="zsh-user%# "
RC
cat > "$HOME/zp/.zshrc" <<RC
source $HOME/e2e/env.sh
source $FILES/interactive/65-claude-tmux.zsh
PROMPT="zsh-plain%# "
RC
cat > "$HOME/brc" <<RC
source $HOME/e2e/env.sh
alias claude=claude-tmux
PS1="bash\$ "
RC
shell_cmd() {
  case "$1" in
    zsh-user) echo "env -u TMUX -u TMUX_PANE ZDOTDIR=$HOME/zu zsh -i" ;;
    zsh-plain) echo "env -u TMUX -u TMUX_PANE ZDOTDIR=$HOME/zp zsh -i" ;;
    bash) echo "env -u TMUX -u TMUX_PANE bash --rcfile $HOME/brc -i" ;;
    # a screen opened in the outer tmux pane, which passes that pane's TMUX on
    screen-bash) printf 'startup_message off\n' > "$HOME/screenrc"; echo "screen -c $HOME/screenrc bash --rcfile $HOME/brc -i" ;;
  esac
}
prompt_of() { case "$1" in bash|screen-bash) echo 'bash$' ;; *) echo "$1%" ;; esac; }

# outer_start <shell> [pane]: a fresh outer terminal pane running that shell in ~/work
outer_start() {
  local p="${2:-$OP}"
  O -f /dev/null new-session -d -s "$p" -x 110 -y 32 -c "$HOME/work" "$(shell_cmd "$1")"
  OP="$p" e2e_wait 10 _at_prompt "$1"
}
_at_prompt() { last_line | grep -qF "$(prompt_of "$1")"; }

# the launcher's sessions on the default server
claude_sessions() { tmux ls -F '#{session_name}' 2>/dev/null | grep -xE 'claude-[0-9]+-[0-9]+'; }
# client_stat <session>: the state (ps STAT) of the client attached to that session
client_stat() { local p; p="$(tmux list-clients -t "=$1" -F '#{client_pid}' 2>/dev/null | head -1)"; [ -n "$p" ] && ps -o stat= -p "$p" | tr -d ' '; }
pane_stat() { ps -o stat= -p "$(tmux display -p -t "$1" '#{pane_pid}')" | tr -d ' '; }

# start_claude: types `claude` in the outer shell and waits for the input box on the outer terminal;
# sets SESS and CPANE to the new session and its pane
start_claude() {
  local before; before="$(claude_sessions)"
  lit "claude${1:+ $1}"; key Enter
  e2e_wait 30 _started || { echo "claude did not start:"; cap; return 1; }
  if cap | grep -q 'Make auto mode your default'; then
    key Down; sleep 0.3; key Enter
    e2e_wait 10 idle || { echo "claude did not start:"; cap; return 1; }
  fi
  e2e_wait 5 _new_session "$before" || { echo "no new claude session"; tmux ls; return 1; }
  CPANE="$(tmux display -p -t "=$SESS:" '#{pane_id}')"
}
# _new_session <sessions before>: sets SESS to the one not among them (#{session_created} cannot tell
# which is newer: it has whole seconds, and two sessions can start within one)
_new_session() { SESS="$(claude_sessions | grep -vxF -e "$1")"; [ -n "$SESS" ]; }

# suspend_ok <label> <shell>: Ctrl+Z on the outer terminal suspends the client, the outer shell is
# back, and Claude Code itself keeps running
suspend_ok() {
  key C-z
  if e2e_wait 5 _suspended "$2"; then
    pass "$SCEN" "$1: Ctrl+Z suspends the client, outer shell back, claude runs ($(pane_stat "$CPANE"))"
  else
    bad "$SCEN" "$1: Ctrl+Z" "client $(client_stat "$SESS"), claude $(pane_stat "$CPANE"), outer: $(cap | grep -v '^$' | tail -4 | tr '\n' '|')"
  fi
}
_suspended() { [[ "$(client_stat "$SESS")" == T* && "$(pane_stat "$CPANE")" != T* ]] && _at_prompt "$1"; }
# back_ok <label> <draft>: the client runs again and the outer terminal shows the box with the draft
back_ok() {
  if e2e_wait 5 _back "$2"; then pass "$SCEN" "$1: reattached, the draft is in the box"
  else bad "$SCEN" "$1: reattach" "client $(client_stat "$SESS"), outer: $(cap | grep -v '^$' | tail -4 | tr '\n' '|')"; fi
}
_back() { [[ "$(client_stat "$SESS")" != T* ]] && box_is "$1"; }

# ---- one outer shell: Ctrl+Z, fg, the user's own session, another window, detach, /exit ----
p_shell() {
  local sh="$SCEN" draft="draft-$SCEN"
  # the user's own session, on the default server before the launcher runs, started from /
  ( cd / && tmux new-session -d -s mine -x 100 -y 20 "bash --norc --noprofile -i" )
  outer_start "$sh" || { bad "$SCEN" "outer shell" "$(cap | tr '\n' '|')"; return; }
  start_claude || { bad "$SCEN" "claude starts" "see above"; return; }
  eq "the session is on the default server next to the user's own" "$SESS mine" "$(tmux ls -F '#{session_name}' | sort | tr '\n' ' ' | sed 's/ $//')"
  eq "the pane runs claude itself" "claude" "$(tmux display -p -t "$CPANE" '#{pane_current_command}')"
  eq "claude runs in the caller's directory on an existing server" "$HOME/work" "$(tmux display -p -t "$CPANE" '#{pane_current_path}')"
  eq "the launcher's pane is marked" "1" "$(tmux display -p -t "$CPANE" '#{@claude_launcher}')"
  eq "claude has NO_FLICKER=1" "1" "$(tr '\0' '\n' < /proc/"$(tmux display -p -t "$CPANE" '#{pane_pid}')"/environ | sed -n 's/^CLAUDE_CODE_NO_FLICKER=//p')"
  lit "$draft"; e2e_wait 5 box_is "$draft"

  suspend_ok "first" "$sh"
  lit "clear; jobs"; key Enter; sleep 0.5
  eq "the outer shell has one job" 1 "$(cap | grep -cE '^\[[0-9]+\]')"
  lit "fg"; key Enter; back_ok "fg" "$draft"
  suspend_ok "second" "$sh"
  lit "fg %1"; key Enter; back_ok "fg %1" "$draft"

  # another window of the claude session (prefix c): Ctrl+Z stops the job there, client stays
  key C-b c; sleep 1
  lit "sleep 100"; key Enter; sleep 0.5; key C-z; sleep 1
  if [[ "$(client_stat "$SESS")" != T* ]] && cap | grep -q 'Stopped.*sleep 100'; then
    pass "$SCEN" "second window of the claude session: Ctrl+Z stops the job, client keeps running"
  else bad "$SCEN" "second window: Ctrl+Z" "client $(client_stat "$SESS"), screen: $(cap | grep -v '^$' | tail -3 | tr '\n' '|')"; fi
  tmux kill-window -t "=$SESS:1"; sleep 0.5
  e2e_wait 5 box_is "$draft" || bad "$SCEN" "back in claude's window" "$(cap | tail -5 | tr '\n' '|')"

  # a pane split off claude's pane has no marker either
  local sp; sp="$(tmux split-window -t "$CPANE" -P -F '#{pane_id}')"; sleep 1
  tmux send-keys -t "$sp" "sleep 100" Enter; sleep 0.5; key C-z; sleep 1
  if [[ "$(client_stat "$SESS")" != T* ]] && tmux capture-pane -p -t "$sp" | grep -q 'Stopped.*sleep 100'; then
    pass "$SCEN" "pane split off claude's: Ctrl+Z stops the job, client keeps running"
  else bad "$SCEN" "split pane: Ctrl+Z" "client $(client_stat "$SESS"), pane: $(tmux capture-pane -p -t "$sp" | grep -v '^$' | tail -3 | tr '\n' '|')"; fi
  tmux kill-pane -t "$sp"; sleep 0.5
  e2e_wait 5 box_is "$draft" || bad "$SCEN" "back in claude's pane" "$(cap | tail -5 | tr '\n' '|')"

  # the user's own session, attached from a second outer terminal
  O -f /dev/null new-session -d -s o2 -x 100 -y 20 "env -u TMUX -u TMUX_PANE tmux attach -t =mine"; sleep 1
  O send-keys -t o2 "sleep 100" Enter; sleep 0.5; O send-keys -t o2 C-z; sleep 1
  local mc; mc="$(tmux list-clients -t =mine -F '#{client_pid}' | head -1)"
  if [[ "$(ps -o stat= -p "$mc" | tr -d ' ')" != T* ]] && tmux capture-pane -p -t =mine: | grep -q 'Stopped.*sleep 100'; then
    pass "$SCEN" "own session: Ctrl+Z stops the job, client keeps running"
  else bad "$SCEN" "own session: Ctrl+Z" "client $(ps -o stat= -p "$mc"), pane: $(tmux capture-pane -p -t =mine: | grep -v '^$' | tail -3 | tr '\n' '|')"; fi
  O kill-session -t o2

  # detach (prefix d), find it with tmux ls, attach -t, suspend that client too
  key C-b d
  if e2e_wait 5 _at_prompt "$sh" && cap | grep -qF "[detached (from session $SESS)]" && tmux ls | grep -q "^$SESS:"; then
    pass "$SCEN" "detach: outer shell back, tmux ls lists $SESS"
  else bad "$SCEN" "detach" "$(cap | grep -v '^$' | tail -3 | tr '\n' '|'); ls: $(tmux ls | tr '\n' '|')"; fi
  lit "tmux attach -t $SESS"; key Enter; back_ok "tmux attach -t" "$draft"
  suspend_ok "after attach -t" "$sh"
  lit "fg"; key Enter; back_ok "fg after attach -t" "$draft"

  # /exit: the session ends with claude and the outer shell is back
  key C-u; sleep 0.3; lit "/exit"; sleep 0.3; key Enter; sleep 0.5; key Enter
  if e2e_wait 15 _gone "$sh"; then pass "$SCEN" "/exit: session gone, outer shell back"
  else bad "$SCEN" "/exit" "ls: $(tmux ls | tr '\n' '|'), outer: $(cap | grep -v '^$' | tail -3 | tr '\n' '|')"; fi
}
_gone() { ! tmux has-session -t "=$SESS" 2>/dev/null && _at_prompt "$1"; }

# ---- two launcher sessions at once: one binding, each suspends its own client ----
p_both() {
  outer_start zsh-plain || { bad "$SCEN" "outer shell" "$(cap | tr '\n' '|')"; return; }
  start_claude || { bad "$SCEN" "first claude starts" "see above"; return; }
  local s1="$SESS" p1="$CPANE"
  OP=o2 outer_start bash || { bad "$SCEN" "second outer shell" ""; return; }
  OP=o2 start_claude || { bad "$SCEN" "second claude starts" "see above"; return; }
  eq "one root C-z binding after two launches" 1 "$(tmux list-keys -T root | grep -c ' C-z ')"
  eq "both panes are marked" "1 1" "$(tmux display -p -t "$p1" '#{@claude_launcher}') $(tmux display -p -t "$CPANE" '#{@claude_launcher}')"
  OP=o2 suspend_ok "second session" bash
  SESS="$s1" CPANE="$p1" suspend_ok "first session" zsh-plain
}

# ---- arguments reach claude as typed, through the real tmux ----
p_args() {
  mkdir -p "$HOME/fake"
  printf '#!/bin/sh\nfor a in "$@"; do printf "<%%s>\\n" "$a"; done > %s/argv\nsleep 1\n' "$HOME" > "$HOME/fake/claude"
  chmod +x "$HOME/fake/claude"
  outer_start zsh-plain || { bad "$SCEN" "outer shell" "$(cap | tr '\n' '|')"; return; }
  lit "PATH=$HOME/fake:\$PATH claude 'a b' 'ends;' ';' 'x\\;' 'mid;dle' '#{session_name}' '\$HOME' '~' '{' '-c' ''"; key Enter
  e2e_wait 10 test -s "$HOME/argv"; sleep 0.3
  eq "arguments reach claude unchanged" '<a b>|<ends;>|<;>|<x\;>|<mid;dle>|<#{session_name}>|<$HOME>|<~>|<{>|<-c>|<>|' "$(tr '\n' '|' < "$HOME/argv")"
  e2e_wait 10 _at_prompt zsh-plain
  ok "the session ended with the fake claude, outer shell back" bash -c "! tmux ls 2>/dev/null | grep -q '^claude-'"
}

# ---- the forced flow runs while the client is suspended ----
p_forced() {
  outer_start zsh-user || { bad "$SCEN" "outer shell" "$(cap | tr '\n' '|')"; return; }
  start_claude "--debug-file $E/debug.txt" || { bad "$SCEN" "claude starts" "see above"; return; }
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":3'
  submit "RUNTOOL please"; sleep 1
  lit "my draft text"; sleep 0.5
  suspend_ok "during the turn" zsh-user
  threshold
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  # the switch comes at the end of PostCompact, after the draft is back
  e2e_wait 30 _switched || true
  CAPSRC=inner e2e_wait 20 box_is "my draft text"
  ok "the client is still suspended after the flow" test "$(client_stat "$SESS" | cut -c1)" = T
  ok "the forced flow compacted once" test "$(compacts)" = 1
  ok "the account was switched once" test "$(switched)" = 1
  CAPSRC=inner ok "the draft is back in claude's box" box_is "my draft text"
  ok "the draft was never submitted" turns_lack "my draft text"
  lit "fg"; key Enter; back_ok "fg after the flow" "my draft text"
}
_switched() { [ "$(switched)" -ge 1 ]; }

# ---- screen inside a tmux pane, TMUX passed on: claude still gets its own pane ----
p_screen() {
  outer_start screen-bash || { bad "$SCEN" "screen in the outer pane" "$(cap | tr '\n' '|')"; return; }
  local sp; sp="$(pgrep -xf "bash --rcfile $HOME/brc -i" | head -1)"
  ok "the shell in screen has the outer pane's TMUX and STY" bash -c "tr '\\0' '\\n' < /proc/$sp/environ | grep -q '^TMUX=.*/outer,' && tr '\\0' '\\n' < /proc/$sp/environ | grep -q '^STY='"
  start_claude "--debug-file $E/debug.txt" || { bad "$SCEN" "claude starts" "see above"; return; }
  local cp; cp="$(tmux display -p -t "$CPANE" '#{pane_pid}')"
  eq "claude runs in a launcher session's pane" "claude" "$(tmux display -p -t "$CPANE" '#{pane_current_command}')"
  eq "claude's TMUX_PANE is that pane, not the outer one" "$CPANE" "$(tr '\0' '\n' < /proc/"$cp"/environ | sed -n 's/^TMUX_PANE=//p')"
  ok "claude's TMUX is the default server" bash -c "tr '\\0' '\\n' < /proc/$cp/environ | grep '^TMUX=' | grep -qv outer"
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":3'
  submit "RUNTOOL please"; sleep 1
  lit "my draft text"; sleep 0.5
  threshold
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  e2e_wait 30 _switched || true
  CAPSRC=inner e2e_wait 20 box_is "my draft text"
  ok "the forced flow compacted once (keys went to claude's own pane)" test "$(compacts)" = 1
  ok "the account was switched once" test "$(switched)" = 1
  CAPSRC=inner ok "the draft is back in claude's box" box_is "my draft text"
  ok "the draft was never submitted" turns_lack "my draft text"
}
# ---- the same with the outer pane on the default server, attached from a terminal (-L term) ----
# Keys go through the outer client: Ctrl+Z reaches the outer pane (no marker, so it goes on into
# screen), then the inner client, whose pane is marked, so only the inner client is suspended
p_screen_default() {
  O() { tmux "$@"; }
  # (the default server starts here, and a new session's processes take the server's environment)
  source "$E/env.sh"
  key() { tmux -L term send-keys -t t "$@"; }
  lit() { tmux -L term send-keys -t t -l "$1"; }
  outer_start screen-bash || { bad "$SCEN" "screen in a default-server pane" "$(cap | tr '\n' '|')"; return; }
  tmux -L term -f /dev/null new-session -d -s t -x 110 -y 32 "env -u TMUX -u TMUX_PANE tmux attach -t =$OP"
  e2e_wait 5 _outer_client || { bad "$SCEN" "outer client" "none"; return; }
  start_claude "--debug-file $E/debug.txt" || { bad "$SCEN" "claude starts" "see above"; return; }
  local cp; cp="$(tmux display -p -t "$CPANE" '#{pane_pid}')"
  eq "claude runs in a new session's pane, next to the outer one" "$(printf '%s\n' "$OP" "$SESS" | sort | tr '\n' ' ' | sed 's/ $//')" "$(tmux ls -F '#{session_name}' | sort | tr '\n' ' ' | sed 's/ $//')"
  eq "claude's TMUX_PANE is that pane, not the outer one" "$CPANE" "$(tr '\0' '\n' < /proc/"$cp"/environ | sed -n 's/^TMUX_PANE=//p')"
  lit "suspend draft"; e2e_wait 5 box_is "suspend draft"
  suspend_ok "Ctrl+Z through the outer client" screen-bash
  ok "the outer client is not suspended" test "$(client_stat "$OP" | cut -c1)" != T
  lit "fg"; key Enter; back_ok "fg" "suspend draft"
  key C-u; key C-u; e2e_wait 5 box_is ""
  big_context '"tool_when":"RUNTOOL","tool_cmd":"sleep 2","delay":3'
  submit "RUNTOOL please"; sleep 1
  lit "my draft text"; sleep 0.5
  threshold
  wait_event 40 PostCompact 1 || bad "$SCEN" "PostCompact" "none in 40 s"
  e2e_wait 30 _switched || true
  CAPSRC=inner e2e_wait 20 box_is "my draft text"
  ok "the forced flow compacted once (keys went to claude's own pane)" test "$(compacts)" = 1
  ok "the account was switched once" test "$(switched)" = 1
  CAPSRC=inner ok "the draft is back in claude's box" box_is "my draft text"
  ok "neither draft was ever submitted" _no_draft_sent
  tmux -L term kill-server 2>/dev/null
}
_no_draft_sent() { ! turns | grep -qF "my draft text" && ! turns | grep -qF "suspend draft"; }
_outer_client() { [ -n "$(tmux list-clients -t "=$OP" -F '#{client_pid}' 2>/dev/null)" ]; }
turns_lack() { ! turns | grep -qF "$1"; }
big_context() { ctl "{\"input_tokens\":210000${1:+,$1}}"; turn "warm up" >/dev/null; }
threshold() { e2e_usage 97; }

e2e_setup || { bad "$SCEN" "setup" "e2e_setup failed"; exit 1; }
case "$SCEN" in
  zsh-user|zsh-plain|bash) p_shell ;;
  both) p_both ;;
  args) p_args ;;
  forced) p_forced ;;
  screen) p_screen ;;
  screen-default) p_screen_default ;;
  *) echo "unknown part $SCEN" >&2; exit 2 ;;
esac
tmux kill-server 2>/dev/null; O kill-server 2>/dev/null
exit "$fail"
