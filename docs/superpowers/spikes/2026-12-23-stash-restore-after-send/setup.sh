#!/bin/bash
# inside the container (user tim): pure Claude Code (no smart compact hook) behind the fake API
set -u
E=$HOME/e2e CL=$HOME/.claude KEY=sk-ant-api03-e2efakee2efakee2efakee2efakee2efakee2efakee2efake-E2EKEY0000AA
mkdir -p $E $CL/commands $HOME/work/.claude/commands
cp /spike/tmux.conf $HOME/.tmux.conf
echo 'Reply with the single word pong.' > $HOME/work/.claude/commands/myping.md
cat > $E/spy.sh <<'SPY'
#!/bin/bash
in="$(cat)"
printf '%s\n' "$in" | jq -c --arg ts "$(date +%s.%N)" '. + {_ts: ($ts|tonumber)}' >> $HOME/e2e/events.log
if [ -e $HOME/e2e/pc-sleep ] && printf '%s' "$in" | jq -e '.hook_event_name=="PostCompact"' >/dev/null; then
  sleep "$(cat $HOME/e2e/pc-sleep)"; printf '{"hook_event_name":"PostCompactEnd","_ts":%s}\n' "$(date +%s.%N)" >> $HOME/e2e/events.log
fi
exit 0
SPY
chmod +x $E/spy.sh
jq -n --arg c "$E/spy.sh" '{permissions:{defaultMode:"default",allow:["Bash"]},
  hooks:([ "UserPromptSubmit","Stop","PreCompact","PostCompact","SessionStart" ] | map({key:., value:[{hooks:[{type:"command",command:$c,timeout:60}]}]}) | from_entries)}' > $CL/settings.json
python3 - "$KEY" <<'PY'
import json, os, sys
key = sys.argv[1]
cfg = {"hasCompletedOnboarding": True, "lastOnboardingVersion": os.environ["CC_VERSION"], "theme": "dark", "numStartups": 5,
       "autoUpdates": False, "hasSeenTasksHint": True, "autoCompactEnabled": False,
       "customApiKeyResponses": {"approved": [key[-20:]], "rejected": []},
       "projects": {os.path.expanduser("~/work"): {"hasTrustDialogAccepted": True, "hasCompletedProjectOnboarding": True,
                    "projectOnboardingSeenCount": 5, "allowedTools": []}}}
json.dump(cfg, open(os.path.expanduser("~/.claude.json"), "w"), indent=1)
PY
cat > $E/env.sh <<EOT
export ANTHROPIC_BASE_URL=http://127.0.0.1:8765 ANTHROPIC_API_KEY=$KEY
export DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1
EOT
echo '{}' > $E/ctl.json
nohup python3 /spike/mock.py 8765 $E > $E/mock.out 2>&1 &
sleep 1
