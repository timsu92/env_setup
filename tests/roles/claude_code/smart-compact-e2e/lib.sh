# Sourced inside the e2e container (user tim, repo at /repo read-only) by scenarios.sh.
# e2e_setup installs the role's smart compact files the way tasks/smart-compact.yml does,
# a spy hook, a fake cswap behind the real hwap-helper.sh, and the fake Messages API;
# e2e_launch starts claude in tmux (or in GNU screen inside tmux). The helpers below drive
# and read it. Background processes are tracked by PID files in $E, never by pkill -f.
set -u
REPO=/repo
SRC="$REPO/ansible/roles/claude_code/files"
TASKS="$REPO/ansible/roles/claude_code/tasks"
E="$HOME/e2e"
CL="$HOME/.claude"
PANE=s
source "$REPO/tests/lib/rows.sh"
# The fake key Claude Code is pointed at: the mock never checks it, and nothing leaves the
# container (--network none).
E2E_KEY=sk-ant-api03-e2efakee2efakee2efakee2efakee2efakee2efakee2efake-E2EKEY0000AA

# ---- setup ----
e2e_setup() {
  local ev
  mkdir -p "$E/bin" "$CL/hooks" "$CL/skills" "$HOME/.local/bin" "$HOME/work"
  # tasks/hwap-helper.yml, common-helpers.yml and smart-compact.yml: same files, same places, same modes
  install -m 0755 "$SRC/hwap-helper.sh" "$CL/hwap-helper.sh"
  install -m 0644 "$SRC/common-helpers.sh" "$CL/common-helpers.sh"
  for f in $(sed -n '/^- name: Install smart compact library/,/^- name:/{s/^    - \(smart-compact[a-z-]*\.sh\)$/\1/p}' "$TASKS/smart-compact.yml"); do
    install -m 0644 "$SRC/$f" "$CL/$f"
  done
  for f in $(sed -n '/^- name: Deploy smart compact hook scripts/,/^- name:/{s/^    - \(smart-compact[a-z-]*\.sh\)$/\1/p}' "$TASKS/smart-compact.yml"); do
    install -m 0755 "$SRC/hooks/$f" "$CL/hooks/$f"
  done
  install -m 0755 "$SRC/smart-compact" "$HOME/.local/bin/smart-compact"
  for f in $(sed -n '/^- name: Deploy smart compact skills/,/^- name:/{s/^    - \(smart-compact-[a-z]*\)$/\1/p}' "$TASKS/smart-compact.yml"); do
    mkdir -p "$CL/skills/$f"; install -m 0644 "$SRC/skills/$f/SKILL.md" "$CL/skills/$f/SKILL.md"
  done
  # The event list of the registration task, as the role passes it to install_hooks.bash.
  ev="$(awk '/^- name: Register smart compact hook in settings.json/{t=1} t&&/install_hooks.bash/{c=1} c{print} c&&/SessionStart/{exit}' "$TASKS/smart-compact.yml" \
        | tr '\n' ' ' | sed 's/.*smart-compact\.sh//')"
  # shellcheck disable=SC2086
  bash "$SRC/install_hooks.bash" "$CL/hooks/smart-compact.sh" $ev >/dev/null || { echo "install_hooks.bash failed" >&2; return 1; }
  # The spy: logs every event's input with a timestamp (registered next to the hook, so it
  # runs in parallel with it and prints nothing).
  # With $E/on-draft, the first UserPromptSubmit whose prompt holds DRAFT runs that script once, at once.
  cat > "$E/spy.sh" <<'SPY'
#!/bin/bash
in="$(cat)"
printf '%s\n' "$in" | jq -c --arg ts "$(date +%s.%N)" '. + {_ts: ($ts | tonumber)}' >> "$HOME/e2e/events.log" 2>/dev/null
if [ -e "$HOME/e2e/on-draft" ] && printf '%s' "$in" | jq -e '.hook_event_name == "UserPromptSubmit" and (.prompt | contains("DRAFT"))' >/dev/null 2>&1 \
   && mv "$HOME/e2e/on-draft" "$HOME/e2e/on-draft.run" 2>/dev/null; then
  bash "$HOME/e2e/on-draft.run" >/dev/null 2>&1
fi
exit 0
SPY
  chmod +x "$E/spy.sh"
  bash "$SRC/install_hooks.bash" "$E/spy.sh" UserPromptSubmit PreToolUse PostToolUse Stop StopFailure Notification PreCompact PostCompact SessionStart >/dev/null
  jq '.permissions = {"defaultMode": "default", "allow": ["Bash"]}' "$CL/settings.json" > "$E/s.json" && mv "$E/s.json" "$CL/settings.json"
  # A fake cswap: `list --json` prints $E/cswap.json, `switch N` makes N the active account.
  cat > "$E/bin/cswap" <<'CSWAP'
#!/bin/bash
printf '%s cswap %s\n' "$(date +%s.%N)" "$*" >> "$HOME/e2e/cswap.log"
J="$HOME/e2e/cswap.json"
case "${1:-}" in
  list) cat "$J" ;;
  switch) jq --argjson n "$2" '.accounts |= map(.active = (.number == $n))' "$J" > "$J.tmp" && mv "$J.tmp" "$J" ;;
esac
exit 0
CSWAP
  chmod +x "$E/bin/cswap"
  e2e_usage 10
  python3 - "$E2E_KEY" <<'PY'
import json, os, sys
key = sys.argv[1]
cfg = {"hasCompletedOnboarding": True, "lastOnboardingVersion": os.environ.get("CC_VERSION", "2.1.353"),
       "theme": "dark", "numStartups": 5, "autoUpdates": False, "hasSeenTasksHint": True,
       "autoCompactEnabled": False,
       "customApiKeyResponses": {"approved": [key[-20:]], "rejected": []},
       "projects": {os.path.expanduser("~/work"): {"hasTrustDialogAccepted": True,
                    "hasCompletedProjectOnboarding": True, "projectOnboardingSeenCount": 5, "allowedTools": []}}}
json.dump(cfg, open(os.path.expanduser("~/.claude.json"), "w"), indent=1)
PY
  cat > "$E/env.sh" <<EOF
export PATH="$E/bin:\$PATH"
export ANTHROPIC_BASE_URL=http://127.0.0.1:8765 ANTHROPIC_API_KEY=$E2E_KEY
export DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1
EOF
  ctl '{}'
  python3 "$REPO/tests/roles/claude_code/smart-compact-e2e/mock.py" 8765 "$E" > "$E/mock.out" 2>&1 &
  echo $! > "$E/mock.pid"
  e2e_wait 10 python3 -c 'import socket; socket.create_connection(("127.0.0.1", 8765), 1)' 2>/dev/null
}

# e2e_usage <pct5>: account 1 is active with this 5-hour usage, account 2 is idle at 0 %.
e2e_usage() {
  local r; r="$(date -u -d '+3 hours' +%FT%TZ)"
  jq -n --argjson p "$1" --arg r "$r" '{accounts: [
      {number: 1, active: true, usageStatus: "ok", disabled: false, usageAgeSeconds: 5,
       usage: {fiveHour: {pct: $p, resetsAt: $r}, sevenDay: {pct: 10, resetsAt: $r}}},
      {number: 2, active: false, usageStatus: "ok", disabled: false, usageAgeSeconds: 5,
       usage: {fiveHour: {pct: 0, resetsAt: $r}, sevenDay: {pct: 0, resetsAt: $r}}}]}' > "$E/cswap.json"
}

# e2e_launch [tmux|screen|screen-in-tmux] [width] [height]: claude in ~/work (under the tmux role's tmux.conf
# unless E2E_TMUX_CONF=0). screen runs inside the
# tmux pane, with TMUX unset (screen) or passed on as a screen opened in a tmux pane does
# (screen-in-tmux); claude runs in it directly, and the test reads the screen through tmux.
# A second claude: PANE=<name> e2e_launch, with E2E_ARGS for more of claude's options.
e2e_launch() {
  local mux="${1:-tmux}" w="${2:-100}" h="${3:-30}" unset_tmux="env -u TMUX -u TMUX_PANE "
  local claude="claude --debug-file $E/debug.txt ${E2E_ARGS:-}"
  [ "$PANE" = s ] || claude="claude --debug-file $E/debug-$PANE.txt ${E2E_ARGS:-}"
  # The tmux role's ~/.tmux.conf (extended keys, passthrough) is what the server starts with, as on the user's
  # machines; E2E_TMUX_CONF=0 leaves tmux at its defaults
  if [ "${E2E_TMUX_CONF:-1}" = 1 ]; then cp "$REPO/ansible/roles/tmux/files/tmux.conf" "$HOME/.tmux.conf"; else rm -f "$HOME/.tmux.conf"; fi
  if [ "$mux" = screen ] || [ "$mux" = screen-in-tmux ]; then
    [ "$mux" = screen ] || unset_tmux=''
    printf 'startup_message off\n' > "$E/screenrc"
    tmux new-session -d -s "$PANE" -x "$w" -y "$h" -c "$HOME/work" \
      "${unset_tmux}screen -c $E/screenrc -S e2e bash -c 'source $E/env.sh; exec $claude'"
  else
    # (E2E_NO_EXEC=1: claude runs under the pane's shell, so a test can stop it with SIGSTOP; tmux would
    # continue a stopped process it started itself)
    local run="exec $claude"
    [ "${E2E_NO_EXEC:-0}" = 0 ] || run="$claude; :"
    tmux new-session -d -s "$PANE" -x "$w" -y "$h" -c "$HOME/work" "source $E/env.sh; $run"
  fi
  # (2.1.346 sometimes asks at startup whether auto mode should become the default: "No, keep
  # manual mode", the second option; Esc only moves the selection there)
  e2e_wait 30 _started || { echo "claude did not start:"; cap; return 1; }
  if cap | grep -q 'Make auto mode your default'; then
    key Down; sleep 0.3; key Enter
    e2e_wait 10 idle || { echo "claude did not start:"; cap; return 1; }
  fi
}
_started() { idle || cap | grep -q 'Make auto mode your default'; }

e2e_teardown() {
  tmux kill-server 2>/dev/null
  [ -s "$E/mock.pid" ] && kill "$(cat "$E/mock.pid")" 2>/dev/null
  rm -f "$E/mock.pid"
}

# ---- driving ----
ctl() { printf '%s\n' "$1" > "$E/ctl.json"; }
key() { tmux send-keys -t "$PANE" "$@"; }
lit() { tmux send-keys -t "$PANE" -l "$1"; }
# tpaste <text>: one bracketed paste, the way a terminal pastes (not named paste: that is coreutils')
tpaste() { printf '%s' "$1" > "$E/paste.tmp"; tmux load-buffer -b e2e "$E/paste.tmp" && tmux paste-buffer -p -d -b e2e -t "$PANE"; }
# submit <text>: typed and Enter
submit() { lit "$1"; sleep 0.3; key Enter; }

# ---- reading ----
cap() { tmux capture-pane -p -t "$PANE"; }
# box: the input box's rows, one per line, without the "❯ " / "  " margin and trailing spaces;
# fails when no box is on screen (two rules with a ❯ row between them, counted from the bottom)
box() {
  cap | python3 -c '
import sys
L = sys.stdin.read().split("\n")
rules = [i for i, l in enumerate(L) if l.startswith("──")]
for b in reversed(range(1, len(rules))):
    top, bot = rules[b - 1], rules[b]
    rows = L[top + 1:bot]
    if rows and rows[0].startswith("❯"):
        for r in rows:
            print(r[2:].rstrip())
        sys.exit(0)
sys.exit(1)'
}
box_is() { [ "$(box)" = "$1" ]; }
box_empty() { local b; b="$(box)" || return 1; [ -z "$b" ]; }
# idle: the box is drawn and Claude Code is not working on a turn
idle() { local s; s="$(cap)"; box >/dev/null && ! grep -q 'esc to interrupt' <<<"$s"; }
busy() { cap | grep -q 'esc to interrupt'; }
# e2e_wait <seconds> <command...>: polls the command every 0.2 s until it succeeds
e2e_wait() {
  local t="$1" end; shift
  end=$(( $(date +%s%N) / 1000000 + t * 1000 ))
  while [ $(( $(date +%s%N) / 1000000 )) -lt "$end" ]; do "$@" && return 0; sleep 0.2; done
  return 1
}
# events <event> [jq filter]: the spy's inputs for one event, one per line
events() { jq -c --arg e "$1" "select(.hook_event_name == \$e)${2:+ | $2}" "$E/events.log" 2>/dev/null; }
nevents() { events "$@" | wc -l; }
# turns: the last user text of every main-loop request the mock got, one JSON string per line
# (system reminders and tool results left out)
turns() {
  python3 - "$E/requests.log" <<'PY'
import json, sys
try:
    lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
except OSError:
    lines = []
for l in lines:
    b = json.loads(l).get("body")
    if not isinstance(b, dict) or not b.get("tools"):
        continue
    m = [x for x in b.get("messages", []) if x.get("role") == "user"]
    if not m:
        continue
    c = m[-1]["content"]
    blocks = [{"type": "text", "text": c}] if isinstance(c, str) else c
    t = [x["text"] for x in blocks if x.get("type") == "text" and not x["text"].lstrip().startswith("<")]
    if t and not ("<summary>" in t[-1] and "TEXT ONLY" in t[-1]):
        print(json.dumps(t[-1], ensure_ascii=False))
PY
}
# (a background task's notice also holds a <summary> tag; only Claude Code's summary prompt says TEXT ONLY)
compacts() { grep -F '<summary>' "$E/requests.log" 2>/dev/null | grep -c 'TEXT ONLY' || true; }
switched() { grep -c ' cswap switch 2' "$E/cswap.log" 2>/dev/null || true; }
# state: the smart compact state file of the one session
state() { cat /tmp/claude-"$(id -u)"/*/*/smart-compact-state 2>/dev/null; }
restore_log() { cat /tmp/claude-"$(id -u)"/*/*/smart-compact-restore.log 2>/dev/null; }
# wait_event <seconds> <event> <count>: until the spy has logged <count> of <event>
wait_event() { local t="$1"; shift; e2e_wait "$t" _at_least "$@"; }
_at_least() { [ "$(nevents "$1")" -ge "$2" ]; }
# turn <text>: submits it and waits for its Stop
turn() { local n; n="$(nevents Stop)"; submit "$1"; wait_event 30 Stop $((n + 1)); }
# snap <name>: keeps the screen for the report (in $E/snap-<name>.txt)
snap() { cap > "$E/snap-$1.txt"; }

# ---- rows ----
ok() { if "${@:2}"; then pass "$SCEN" "$1"; else bad "$SCEN" "$1" "$(cap | tail -n 12 | tr '\n' '|')"; fi; }
eq() { if [ "$2" = "$3" ]; then pass "$SCEN" "$1"; else bad "$SCEN" "$1" "want $(printf %q "$2") got $(printf %q "$3")"; fi; }
note() { echo "NOTE [$SCEN] $*"; }
