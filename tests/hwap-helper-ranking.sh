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
# acx <num> <usage-json> [extra-json-fields]: an ok account, not active, with
# the given usage object and extra top-level fields such as ,"plan":{...}
acx() {
  printf '{"number":%s,"email":"rank-%s@example.invalid","organizationUuid":"","active":false,"usageStatus":"ok","disabled":false,"usage":%s,"usageAgeSeconds":30%s}' \
    "$1" "$1" "$2" "${3:-}"
}
# w <pct|null> <resetsAt>: one usage window
w() { printf '{"pct":%s,"resetsAt":"%s"}' "$1" "$2"; }
PAST="$(iso '-1 hour')"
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

# pickall <label> <expected-line> <accounts-json>: like pick, but the accounts
# list is the whole input (the active account included)
pickall() {
  local label="$1" want="$2" mode out
  printf '{"accounts":[%s]}' "$3" > "$T/in.json"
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

# Ranking uses the pct after a reset (fin), not cswap's raw pct. 3 shows 90% on
# the 5-hour window but that reset an hour ago, so it leaves min(100, 100) = 100;
# 2 at 50%/50% leaves 50. The raw pct would pick 2.
rm -rf "$CFG"
pick "a window already reset counts as 0%, not its raw pct" "switch 3" \
  "$(ac 2 false 50 50),$(acx 3 "{\"fiveHour\":$(w 90 "$PAST"),\"sevenDay\":$(w 0 "$R7")}")"

# A window present with pct null is unknown: it ranks after every known score
# but stays a candidate. 2 (null 5-hour pct) would win on the lower number if
# null counted as 0 (score 100 against 3's 20), so only "unknown goes last" picks 3.
pick "unknown pct ranks after a known score" "switch 3" \
  "$(acx 2 "{\"fiveHour\":$(w null "$R5"),\"sevenDay\":$(w 0 "$R7")}"),$(ac 3 false 80 80)"
pick "the sole candidate is picked even when its score is unknown" "switch 2" \
  "$(acx 2 "{\"fiveHour\":$(w null "$R5"),\"sevenDay\":$(w 0 "$R7")}")"
pick "unknown scores tie by number" "switch 3" \
  "$(acx 10 "{\"fiveHour\":$(w null "$R5"),\"sevenDay\":$(w 0 "$R7")}"),$(acx 3 "{\"fiveHour\":$(w 0 "$R5"),\"sevenDay\":$(w null "$R7")}")"
# A present window with pct null and no resetsAt stays unknown (there is no reset
# to say it is past): 2 would win on the lower number if it counted as 0.
pick "pct null without resetsAt is unknown, ranks after a known score" "switch 3" \
  "$(acx 2 "{\"fiveHour\":{\"pct\":null},\"sevenDay\":$(w 0 "$R7")}"),$(ac 3 false 80 80)"
# No window at all is unknown too (2 would win on number if it were known).
pick "an account without any window is unknown, ranks last" "switch 3" \
  "$(acx 2 '{}'),$(ac 3 false 80 80)"

# pct null but its reset already passed: after a reset the pct does not matter,
# so the window reads a known 0 and scores 100, ahead of a Pro 50%/50% (50).
pick "null pct on an already reset window counts as 0%, not unknown" "switch 3" \
  "$(ac 2 false 50 50),$(acx 3 "{\"fiveHour\":$(w null "$PAST"),\"sevenDay\":$(w 0 "$R7")}")"

# A plan that has expired is never picked, the next best is. 2 would win (100 vs 50).
pick "plan.expired accounts are never picked" "switch 3" \
  "$(acx 2 "{\"fiveHour\":$(w 0 "$R5"),\"sevenDay\":$(w 0 "$R7")}" ',"plan":{"expired":true}'),$(ac 3 false 50 50)"
# An expired account does not feed the wait time either: nothing is usable, the
# expired 2 clears in an hour, the active 1 in three. wait is 1's, not 2's.
pick "an expired account does not set the wait time" "wait $(( $(date -u -d "$R5" +%s) + 120 )) $(date -u -d "$R5" +%s)" \
  "$(acx 2 "{\"fiveHour\":$(w 98 "$(iso '+1 hour')"),\"sevenDay\":$(w 0 "$R7")}" ',"plan":{"expired":true}')"
# The same for an expired ACTIVE account: it will not become usable at its reset,
# so it must not set the wait time. The active 1 (expired, exhausted) resets in an
# hour, the unexpired 2 (exhausted) in three: wait is 2's.
pickall "an expired active account does not set the wait time" "wait $(( $(date -u -d "$R5" +%s) + 120 )) $(date -u -d "$R5" +%s)" \
  "$(acx 1 "{\"fiveHour\":$(w 98 "$(iso '+1 hour')"),\"sevenDay\":$(w 0 "$R7")}" ',"plan":{"expired":true}' | sed 's/"active":false/"active":true/'),$(acx 2 "{\"fiveHour\":$(w 98 "$R5"),\"sevenDay\":$(w 0 "$R7")}")"
# A disabled ACTIVE account still sets the wait time (only the other accounts are
# filtered on disabled): it is exhausted, has no alternatives, and resets in an hour.
pickall "a disabled active account still sets the wait time" "wait $(( $(date -u -d "$R5" +%s) + 120 )) $(date -u -d "$R5" +%s)" \
  "$(acx 1 "{\"fiveHour\":$(w 98 "$R5"),\"sevenDay\":$(w 0 "$R7")}" ',"disabled":true' | sed 's/"active":false/"active":true/;s/"disabled":false,//')"
# plan missing, or present without expired = true, is an ordinary candidate.
pick "no plan field is an ordinary candidate" "switch 3" \
  "$(ac 2 false 50 50),$(ac 3 false 0 0)"
pick "plan.expired false is an ordinary candidate" "switch 3" \
  "$(ac 2 false 50 50),$(acx 3 "{\"fiveHour\":$(w 0 "$R5"),\"sevenDay\":$(w 0 "$R7")}" ',"plan":{"expired":false}')"
pick "a plan that is not an object is not expired" "switch 2" \
  "$(acx 2 "{\"fiveHour\":$(w 0 "$R5"),\"sevenDay\":$(w 0 "$R7")}" ',"plan":"pro"'),$(ac 3 false 50 50)"
# A disabled account is never picked, the next best is.
pick "disabled accounts are never picked" "switch 3" \
  "$(acx 2 "{\"fiveHour\":$(w 0 "$R5"),\"sevenDay\":$(w 0 "$R7")}" ',"disabled":true'),$(ac 3 false 50 50)"

# A config file holding several JSON documents is unreadable as one: its account
# has unknown tiers (1x) on both paths. 2 would be 20x (1000) if the first
# document counted, against 3's 5x at 30% (350). The jq path must not error out.
rm -rf "$CFG"; mkcfg 3 null null default_claude_max_5x
printf '{"oauthAccount":{"organizationRateLimitTier":"default_claude_max_20x"}}\n{"x":1}\n' > "$CFG/.claude-config-2-fix"
pick "a config file with two JSON documents counts as unknown tiers" "switch 3" "$(ac 2 false 50 50),$(ac 3 false 30 30)"

# Ultra has no 5-hour window: it does not constrain, so 7 days 10% at 20x leaves
# 90 x 20 = 1800, ahead of a Pro at 0%/0% (100). Counting it unknown would pick 2.
rm -rf "$CFG"; mkcfg 3 null null default_claude_max_20x
pick "an absent window does not constrain" "switch 3" \
  "$(ac 2 false 0 0),$(acx 3 "{\"sevenDay\":$(w 10 "$R7")}")"

# A per-model weekly window (`scoped`, e.g. "Fable") at 100% is ignored on both paths: the
# decision is the one without it (spec: out of scope for now, but the helper must not trip
# over the extra window). usc <p5> <p7>: a usage object carrying one.
usc() { printf '{"fiveHour":%s,"sevenDay":%s,"scoped":[{"name":"Fable","pct":100,"resetsAt":"%s"}]}' "$(w "$1" "$R5")" "$(w "$2" "$R7")" "$R7"; }
rm -rf "$CFG"   # no plan tiers: every account is 1x
# an active account with room left: still ok
pickall "a scoped window at 100% on a usable active account is ignored: ok" "ok" \
  "$(acx 1 "$(usc 10 10)" | sed 's/"active":false/"active":true/')"
# an exhausted active account, the candidate carries the scoped window: still picked
pick "a scoped window at 100% on a candidate does not keep it from being picked" "switch 3" \
  "$(ac 2 false 50 50),$(acx 3 "$(usc 0 0)")"
# ranking ignores it too: 2 and 3 tie at 0%/0%, so the lower number wins (counting the
# scoped window would make 3 the pick)
pick "a scoped window at 100% does not change the ranking" "switch 2" \
  "$(acx 2 "$(usc 0 0)"),$(ac 3 false 0 0)"

exit $fail
