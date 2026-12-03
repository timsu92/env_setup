#!/usr/bin/env bash
# Tests for which alternate account `hwap-helper.sh` (decision mode) picks when
# the active one is exhausted: the one with the most room left, measured as
# (100 - pct) x plan multiplier of the tighter window. Every case runs on the jq
# path and on the python path. Usage: hwap-helper-ranking.sh [path-to-helper]
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
HELPER="${1:-$TESTS_DIR/../ansible/roles/claude_code/files/hwap-helper.sh}"
BASH_BIN="$(command -v bash)"
T="$(mktemp -d)"
trap 'rm -rf "$T" "$ISO"' EXIT

# The fake cswap (tests/fakes/cswap) serves $STUB_JSON.
mkdir -p "$T/nojq"
for b in bash date python3 cat; do ln -s "$(command -v $b)" "$T/nojq/$b"; done
for b in cswap tmux screen; do ln -s "$TESTS_DIR/fakes/$b" "$T/nojq/$b"; done
iso_guard "$PATH"; iso_guard "$T/nojq" "$T/nojq"

iso() { date -u -d "$1" +%FT%T.500000+00:00; }
R5="$(iso '+3 hours')"; R7="$(iso '+3 days')"
CFG="$T/cfg"; HD="$T/hints"
paths() { if [ "$1" = jq ]; then printf '%s' "$PATH"; else printf '%s' "$T/nojq"; fi; }

q() { if [ "$1" = null ]; then printf null; else printf '"%s"' "$1"; fi; }
# mkcfg <num> <seat|null> <user|null> <org|null>: a fake cswap config file
# carrying only the tier fields (never tokens)
mkcfg() {
  mkdir -p "$CFG"
  printf '{"oauthAccount":{"seatTier":%s,"userRateLimitTier":%s,"organizationRateLimitTier":%s}}\n' \
    "$(q "$2")" "$(q "$3")" "$(q "$4")" > "$CFG/.claude-config-$1-fix"
}
# ac <num> <active true|false> <p5> <p7>: an ok, enabled account
ac() {
  printf '{"number":%s,"email":"rank-%s@example.invalid","organizationUuid":"","active":%s,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":%s,"resetsAt":"%s"},"sevenDay":{"pct":%s,"resetsAt":"%s"}},"usageAgeSeconds":30}' \
    "$1" "$1" "$2" "$3" "$R5" "$4" "$R7"
}
EXH="$(ac 1 true 98 0)"  # the active account is over the 5-hour threshold

# pick <label> <expected-line> <accounts-json>: the decision on both paths
pick() {
  local label="$1" want="$2" mode out
  printf '{"accounts":[%s,%s]}' "$EXH" "$3" > "$T/in.json"
  for mode in jq python; do
    out="$(HWAP_HINT_DIR="$HD" HWAP_CSWAP_CONFIG_DIR="$CFG" STUB_JSON="$T/in.json" PATH="$(paths $mode)" "$BASH_BIN" "$HELPER")"
    if [ "$out" = "$want" ]; then pass "$mode" "$label"
    else bad "$mode" "$label" "got '$out' want '$want'"; fi
  done
}

rm -rf "$CFG" "$HD"; mkdir -p "$HD"

# 20x at 50% leaves 50 x 20 = 1000, 5x at 30% leaves 70 x 5 = 350. The 5x one
# has the lower pct and the lower number, so ranking by pct or number alone fails.
mkcfg 2 null null default_claude_max_5x; mkcfg 3 null null default_claude_max_20x
pick "20x at 50% beats 5x at 30%" "switch 3" "$(ac 2 false 30 30),$(ac 3 false 50 50)"

# team_tier_1 is "6.25 -": its 7-day multiplier is unknown and borrows the 5-hour
# one. 0%/0% leaves min(625, 625) = 625 against 5x 0%/40% = min(500, 300) = 300.
# Unknown as 0 gives 0, unknown as 1 gives min(625, 100) = 100: both lose.
mkcfg 2 null null default_claude_max_5x; mkcfg 3 team_tier_1 null null
pick "team_tier_1 (6.25 -) borrows its 5h multiplier for 7d" "switch 3" "$(ac 2 false 0 40),$(ac 3 false 0 0)"

# The tighter window decides, not the looser one: 5x 0%/40% is 300 by the tight
# window (500 by the loose one), 20x at 80%/80% is 400.
mkcfg 2 null null default_claude_max_20x; mkcfg 3 null null default_claude_max_5x
pick "the tighter window decides" "switch 2" "$(ac 2 false 80 80),$(ac 3 false 0 40)"

# Unknown plan counts as 1x (100), a Pro seat at 5% leaves 95: unknown is not 0.
rm -rf "$CFG"; mkcfg 2 null null default_claude_ai
pick "unknown plan counts as 1x, not 0" "switch 3" "$(ac 2 false 5 5),$(ac 3 false 0 0)"

# Same score: the lower number wins (3 before 10, so it is not a string sort).
rm -rf "$CFG"; mkcfg 3 null null default_claude_ai; mkcfg 10 null null default_claude_ai
pick "tie goes to the lower number" "switch 3" "$(ac 10 false 10 10),$(ac 3 false 10 10)"

# No config files at all: the old rule, the lowest higher pct wins.
rm -rf "$CFG"
pick "no config dir: lowest higher pct wins" "switch 3" "$(ac 2 false 50 10),$(ac 3 false 20 20)"
mkdir -p "$CFG"
pick "empty config dir: lowest higher pct wins" "switch 3" "$(ac 2 false 50 10),$(ac 3 false 20 20)"

exit $fail
