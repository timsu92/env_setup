# Sourced after lib.sh by scenarios.sh: the pin scenarios (#172), with the real cswap and cswap-pin of the
# image instead of the fake cswap, two fake OAuth accounts, and pin-api.py as api.anthropic.com. The driver
# gives these containers the --add-host entries that lead there.
PKI=/srv/pki
SWAP="$HOME/.local/share/claude-swap"

# pin_win <account> <seconds to its 5-hour reset> <seconds to its 7-day reset>: before pin_setup
pin_win() {
  mkdir -p "$E"
  [ -s "$E/win.json" ] || echo '{}' > "$E/win.json"
  jq --arg n "$1" --argjson a $(( $(date +%s) + $2 )) --argjson b $(( $(date +%s) + $3 )) \
    '.[$n] = {five_hour: $a, seven_day: $b}' "$E/win.json" > "$E/win.new" && mv "$E/win.new" "$E/win.json"
}
pin_reset() { jq -r --arg n "$1" --arg w "$2" '.[$n][$w]' "$E/win.json"; }
# pin_wall <account> <five_hour|seven_day>: from now on its messages are refused
pin_wall() {
  [ -s "$E/wall.json" ] || echo '{}' > "$E/wall.json"
  jq --arg n "$1" --arg w "$2" '.[$n] = $w' "$E/wall.json" > "$E/wall.new" && mv "$E/wall.new" "$E/wall.json"
}

# _pin_login <account>: writes it as Claude Code's current login, as /login would
_pin_login() {
  python3 - "$1" "$E/accounts.json" <<'PY'
import json, os, sys
n, accounts = sys.argv[1:]
a = json.load(open(accounts))[n]
cred = os.path.expanduser("~/.claude/.credentials.json")
json.dump({"claudeAiOauth": {"accessToken": a["accessToken"], "refreshToken": a["refreshToken"],
           "expiresAt": 2000000000000, "scopes": a["scopes"], "subscriptionType": "max",
           "rateLimitTier": "default_claude_max_5x"}}, open(cred, "w"))
os.chmod(cred, 0o600)
path = os.path.expanduser("~/.claude.json")
cfg = json.load(open(path))
cfg["oauthAccount"] = {"accountUuid": a["accountUuid"], "emailAddress": a["email"],
                       "organizationUuid": a["organizationUuid"], "organizationName": "Org " + n,
                       "organizationType": "claude_max", "organizationRateLimitTier": "default_claude_max_5x"}
json.dump(cfg, open(path, "w"), indent=1)
PY
}

# pin_setup: e2e_setup, then both accounts in the real cswap, account 1 pinned and account 2 in use
pin_setup() {
  [ -s "$E/win.json" ] || { pin_win 1 7200 345600; pin_win 2 10800 259200; }
  e2e_setup || return 1
  install -m 0755 "$SRC/statusline.sh" "$CL/statusline.sh"
  ln -sf /opt/cswap/bin/cswap "$E/bin/cswap"
  export PATH="$E/bin:$PATH"
  python3 - "$E/accounts.json" <<'PY'
import json, sys
scopes = ["user:inference", "user:profile", "user:sessions:claude_code", "user:mcp_servers"]
json.dump({str(i): {"email": e, "accountUuid": f"{i}" * 8 + "-aaaa-4aaa-8aaa-" + f"{i}" * 12,
                    "organizationUuid": f"{i}" * 8 + "-bbbb-4bbb-8bbb-" + f"{i}" * 12,
                    "accessToken": f"sk-ant-oat01-FAKE{i}" + "x" * 60,
                    "refreshToken": f"sk-ant-ort01-FAKE{i}" + "y" * 60, "scopes": scopes}
           for i, e in ((1, "one@example.com"), (2, "two@example.com"))}, open(sys.argv[1], "w"))
PY
  cat > "$E/env.sh" <<EOF2
export PATH="$E/bin:\$PATH" NODE_EXTRA_CA_CERTS=$PKI/ca.pem
export DISABLE_AUTOUPDATER=1 DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1
EOF2
  : > "$E/requests.log"
  python3 "$REPO/tests/roles/claude_code/smart-compact-e2e/pin-api.py" "$PKI/leaf.pem" "$PKI/leaf.key" "$E" > "$E/pin-api.out" 2>&1 &
  echo $! > "$E/pin-api.pid"
  e2e_wait 10 python3 -c 'import socket; socket.create_connection(("127.0.0.1", 443), 1)' 2>/dev/null || return 1
  _pin_login 1; cswap add >/dev/null && _pin_login 2 && cswap add >/dev/null \
    && cswap switch 1 >/dev/null && cswap pin 1 >/dev/null && cswap switch 2 >/dev/null
}

# the files of the planned flow waiting for its compact (as s_compact_limit_planned): then /compact
pin_planned_compact() {
  local f
  f="$(ls /tmp/claude-"$(id -u)"/*/*/smart-compact-state)"
  { cat "$f"; printf '%s\n' phase=to-compact kind=planned "phase_at=$(date +%s)"; } > "$f.tmp" && mv "$f.tmp" "$f"
  submit "/compact"
}
# compact_error: what the last failed compact's record in the transcript says
compact_error() { cat "$HOME"/.claude/projects/*/*.jsonl | grep 'Error during compaction' | tail -n 1; }
_compact_failed() { [ "$(compact_error | wc -l)" = 1 ]; }
request_account() { jq -r .activeAccountNumber "$SWAP/sequence.json"; }
# the account whose token the last request of that status used
last_acct() { jq -r --argjson c "$1" 'select(.code == $c) | .acct' "$E/requests.log" | tail -n 1; }
hint_of() { cat /tmp/claude-"$(id -u)"/usage-"$1"@example.com-* 2>/dev/null; }
statusline_text() {
  printf '{"model":{"display_name":"e2e"},"workspace":{"current_dir":"/tmp"},"context_window":{"total_input_tokens":1000,"context_window_size":200000}}' \
    | STATUSLINE_COLS=200 bash "$CL/statusline.sh" | sed 's/\x1b\[[0-9;]*m//g'
}
