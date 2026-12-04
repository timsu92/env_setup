#!/usr/bin/env bash
# Tests for `hwap-helper.sh planned`: it answers `switch <num>` only when the best
# fresh candidate scores at least 1.2x the active account (whether or not the
# active one is still usable), else `stay`. Every case runs on the jq path and on the
# python path. Usage: hwap-helper-planned.sh [path-to-helper]
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
HELPER="${1:-$TESTS_DIR/../ansible/roles/claude_code/files/hwap-helper.sh}"
BASH_BIN="$(command -v bash)"
T="$(mktemp -d)"
trap 'rm -rf "$T" "$ISO"' EXIT

# The fake cswap (tests/fakes/cswap) serves $STUB_JSON and fails on $STUB_FAIL.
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
# ac <num> <active true|false> <p5> <p7>: an ok, enabled account, usage 30 s old
ac() {
  printf '{"number":%s,"email":"plan-%s@example.invalid","organizationUuid":"","active":%s,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":%s,"resetsAt":"%s"},"sevenDay":{"pct":%s,"resetsAt":"%s"}},"usageAgeSeconds":30}' \
    "$1" "$1" "$2" "$3" "$R5" "$4" "$R7"
}
# w <pct|null> <resetsAt>: one usage window
w() { printf '{"pct":%s,"resetsAt":"%s"}' "$1" "$2"; }
# usage <p5-window> <p7-window>: a usage object
usage() { printf '{"fiveHour":%s,"sevenDay":%s}' "$1" "$2"; }
# Filters turning an account JSON (stdin) into a variant of it.
age()      { sed "s/\"usageAgeSeconds\":30/\"usageAgeSeconds\":$1/"; }
noage()    { sed 's/,"usageAgeSeconds":30//'; }
disabled() { sed 's/"disabled":false/"disabled":true/'; }
notok()    { sed 's/"usageStatus":"ok"/"usageStatus":"token_expired"/'; }
expired()  { sed 's/"usageAgeSeconds":30/"usageAgeSeconds":30,"plan":{"expired":true}/'; }
nonum()    { sed 's/"number":[0-9]*,//'; }
withusage() { sed 's/"usage":{[^}]*}[^}]*}}/"usage":'"$1"'/'; }

# planned <label> <expected-line> <accounts-json>: the answer on both paths,
# which must also end in exactly one newline
planned() {
  local label="$1" want="$2" mode out
  printf '{"accounts":[%s]}' "$3" > "$T/in.json"
  for mode in jq python; do
    out="$(HWAP_HINT_DIR="$HD" HWAP_CSWAP_CONFIG_DIR="$CFG" STUB_JSON="$T/in.json" PATH="$(paths $mode)" "$BASH_BIN" "$HELPER" planned; printf x)"
    if [ "$out" = "$want"$'\n'x ]; then pass "$mode" "$label"
    else bad "$mode" "$label" "got '${out%x}' want '$want'"; fi
  done
}

rm -rf "$CFG" "$HD"; mkdir -p "$HD"
for n in 1 2 3; do mkcfg $n null null default_claude_ai; done
CUR="$(ac 1 true 50 20)"  # Pro, min(50, 80) = 50, so the bar is 60

# The bar is 1.2 x the active score, inclusive.
planned "a candidate 1.4x ahead (70 vs 50) is switched to" "switch 2" "$CUR,$(ac 2 false 30 10)"
planned "exactly 1.2x ahead (60 vs 50) is switched to" "switch 2" "$CUR,$(ac 2 false 40 0)"
planned "just under 1.2x ahead (59 vs 50) stays" "stay" "$CUR,$(ac 2 false 41 0)"
# 28 x 1.2 is 33.599999999999994 in floating point, below the decimal 33.6 the
# candidate scores: the comparison must tolerate that noise.
planned "exactly 1.2x ahead in decimals (33.6 vs 28) is switched to" "switch 2" "$(ac 1 true 72 0),$(ac 2 false 66.4 0)"

# The plan multiplier counts, not the pct: 5x at 60%/60% is 40 x 5 = 200 (bar
# 240), a 20x candidate at 80%/80% is 20 x 20 = 400 although its pct is higher.
mkcfg 1 null null default_claude_max_5x; mkcfg 2 null null default_claude_max_20x
planned "a 20x candidate beats a 5x active account despite its higher pct" "switch 2" "$(ac 1 true 60 60),$(ac 2 false 80 80)"
mkcfg 1 null null default_claude_ai; mkcfg 2 null null default_claude_ai

# Fresh data only: at most 660 s old, and an unknown age is not 0.
planned "a candidate whose usage is 660 s old is fresh enough" "switch 2" "$CUR,$(ac 2 false 30 10 | age 660)"
planned "a candidate whose usage is 661 s old is too old" "stay" "$CUR,$(ac 2 false 30 10 | age 661)"
planned "a candidate without usageAgeSeconds is too old" "stay" "$CUR,$(ac 2 false 30 10 | noage)"

# The active score must be known, else never switch.
UNKNOWN_USAGE="$(usage "$(w null "$R5")" "$(w 20 "$R7")")"
planned "an active 5-hour pct of null makes its score unknown" "stay" \
  "$(ac 1 true 50 20 | withusage "$UNKNOWN_USAGE"),$(ac 2 false 30 10)"
rm "$CFG/.claude-config-1-fix"
planned "an active account without a config file (both multipliers unknown) stays" "stay" "$CUR,$(ac 2 false 0 0)"
mkcfg 1 null null default_claude_ai
planned "an active account whose usageStatus is not ok stays" "stay" "$(ac 1 true 50 20 | notok),$(ac 2 false 0 0)"
planned "no active account stays" "stay" "$(ac 2 false 0 0),$(ac 3 false 0 0)"
# team_standard is "1.25 -": the missing 7-day multiplier borrows the 5-hour one,
# so it is known. min(50 x 1.25, 80 x 1.25) = 62.5, the bar is 75, Pro 0%/0% is 100.
mkcfg 1 team_standard null null
planned "a team_standard active account (1.25 -) is a known score" "switch 2" "$CUR,$(ac 2 false 0 0)"
mkcfg 1 null null default_claude_ai

# A candidate that is out of the running never gets picked. Each one alone would
# be a 70 against the active 50.
planned "a disabled candidate is not picked" "stay" "$CUR,$(ac 2 false 30 10 | disabled)"
planned "a candidate with an expired plan is not picked" "stay" "$CUR,$(ac 2 false 30 10 | expired)"
planned "a candidate whose usageStatus is not ok is not picked" "stay" "$CUR,$(ac 2 false 30 10 | notok)"
planned "an exhausted candidate (5-hour 98%) is not picked" "stay" "$CUR,$(ac 2 false 98 0)"
planned "a candidate with an unknown score is not picked" "stay" \
  "$CUR,$(ac 2 false 30 10 | withusage "$UNKNOWN_USAGE")"

# 98% is over the 5-hour threshold, but its resetsAt is 60 s past, within the
# 120 s resume buffer: still exhausted (not usable) although finp reads 0 and
# the score is 100. Only the usable filter keeps it out; the 98%/0% row above
# scores 2 and stays under the bar anyway.
PAST_RESET="$(usage "$(w 98 "$(iso '-60 seconds')")" "$(w 0 "$R7")")"
planned "a candidate exhausted within the resume buffer (score 100) is not picked" "stay" \
  "$CUR,$(ac 2 false 98 0 | withusage "$PAST_RESET")"
# A candidate without a number cannot be switched to, however well it scores.
planned "a best candidate without a number is not picked" "stay" "$CUR,$(ac 2 false 10 0 | nonum)"
planned "the next candidate with a number is picked instead" "switch 3" "$CUR,$(ac 2 false 10 0 | nonum),$(ac 3 false 30 10)"

# The best candidate is compared: highest score, lowest number on a tie.
planned "the highest score among candidates wins" "switch 2" "$CUR,$(ac 3 false 30 10),$(ac 2 false 10 0)"
planned "the highest score wins over the lower number" "switch 3" "$CUR,$(ac 2 false 30 10),$(ac 3 false 10 0)"
planned "a tie goes to the lower number" "switch 2" "$CUR,$(ac 3 false 30 10),$(ac 2 false 30 10)"

# cswap failing is an error line, not a switch.
printf '{"accounts":[%s]}' "$CUR" > "$T/in.json"
for mode in jq python; do
  out="$(HWAP_HINT_DIR="$HD" HWAP_CSWAP_CONFIG_DIR="$CFG" STUB_JSON="$T/in.json" STUB_FAIL=1 PATH="$(paths $mode)" "$BASH_BIN" "$HELPER" planned)"
  if [ "$out" = "error:cswap_list_failed" ]; then pass "$mode" "a failing cswap is error:cswap_list_failed"
  else bad "$mode" "a failing cswap is error:cswap_list_failed" "got '$out'"; fi
done

exit $fail
