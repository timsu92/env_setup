#!/usr/bin/env bash
# Tests for the two robustness features of `hwap-helper.sh` (#57): a hung
# `cswap list --json` ends in error:cswap_timeout, and --exclude <list> keeps an
# account from being a switch target (decision and `planned`) while it stays in
# the wait pool. Every case runs on the jq path and on the python path.
# Usage: hwap-helper-robustness.sh [path-to-helper]
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
HELPER="${1:-$TESTS_DIR/../ansible/roles/claude_code/files/hwap-helper.sh}"
BASH_BIN="$(command -v bash)"
TIMEOUT_BIN="$(command -v timeout)"
T="$(mktemp -d)"
trap 'rm -rf "$T" "$ISO"' EXIT

# The python path has no jq. timeout and sleep are linked in because the helper
# probes for timeout (running `true` under it) and the fake cswap sleeps. TIMEOUT_BIN (the full path) also
# bounds every helper call below, so a helper that hangs shows as a FAIL row
# instead of a stuck suite.
mkdir -p "$T/nojq"
for b in bash date python3 cat timeout sleep true; do ln -s "$(type -P $b)" "$T/nojq/$b"; done
for b in cswap tmux screen; do ln -s "$TESTS_DIR/fakes/$b" "$T/nojq/$b"; done
iso_guard "$PATH"; iso_guard "$T/nojq" "$T/nojq"
paths() { if [ "$1" = jq ]; then printf '%s' "$PATH"; else printf '%s' "$T/nojq"; fi; }

iso() { date -u -d "$1" +%FT%T.500000+00:00; }
epoch() { date -u -d "$1" +%s; }
R1="$(iso '+1 hour')"; R2="$(iso '+2 hours')"; R5="$(iso '+3 hours')"; R7="$(iso '+3 days')"
CFG="$T/cfg"; HD="$T/hints"; mkdir -p "$CFG" "$HD"
BUF=120  # RATE_LIMIT_RESUME_BUFFER_SEC

# mkcfg <num>: a 1x plan, so every score is known
mkcfg() { printf '{"oauthAccount":{"seatTier":null,"userRateLimitTier":null,"organizationRateLimitTier":"default_claude_ai"}}\n' > "$CFG/.claude-config-$1-fix"; }
for n in 1 2 3; do mkcfg "$n"; done
# ac <num> <active true|false> <p5> <p7> [reset5]: an ok, enabled account
ac() {
  printf '{"number":%s,"email":"rb-%s@example.invalid","organizationUuid":"","active":%s,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":%s,"resetsAt":"%s"},"sevenDay":{"pct":%s,"resetsAt":"%s"}},"usageAgeSeconds":30}' \
    "$1" "$1" "$2" "$3" "${5:-$R5}" "$4" "$R7"
}
printf '{"accounts":[%s,%s,%s]}' "$(ac 1 true 98 0)" "$(ac 2 false 10 10)" "$(ac 3 false 40 40)" > "$T/three.json"
# every account over the 5-hour threshold, #2 resetting first (in 1h), then #3, then #1
printf '{"accounts":[%s,%s,%s]}' "$(ac 1 true 98 0)" "$(ac 2 false 98 0 "$R1")" "$(ac 3 false 98 0 "$R2")" > "$T/allexh.json"
# the active account is lightly used, #2 and #3 are free
printf '{"accounts":[%s,%s,%s]}' "$(ac 1 true 60 60)" "$(ac 2 false 0 0)" "$(ac 3 false 10 10)" > "$T/plan.json"

# run <mode> <json-file> [env VAR=value ...] -- <helper args...>: the helper's
# stdout, bounded by an outer timeout (rc 124 and nothing on stdout when it hangs)
run() {
  local mode="$1" f="$2"; shift 2
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  env HWAP_HINT_DIR="$HD" HWAP_CSWAP_CONFIG_DIR="$CFG" STUB_JSON="$f" PATH="$(paths "$mode")" ${envs[@]+"${envs[@]}"} \
    "$TIMEOUT_BIN" -k 2 15 "$BASH_BIN" "$HELPER" "$@"
}
# expect <label> <want> <json> -- <helper args...>: first line on both paths
expect() {
  local label="$1" want="$2" f="$3" mode out; shift 4
  for mode in jq python; do
    out="$(run "$mode" "$f" -- "$@")"
    if [ "$out" = "$want" ]; then pass "$mode" "$label"; else bad "$mode" "$label" "got '$out' want '$want'"; fi
  done
}

# --- --exclude, decision mode (#1 exhausted, #2 best, #3 next) ---
expect "no --exclude: the best alternate" "switch 2" "$T/three.json" --
expect "--exclude 2 leaves #3" "switch 3" "$T/three.json" -- --exclude 2
expect "--exclude 2,3 leaves nothing to switch to: the active account's reset decides" \
  "wait $(( $(epoch "$R5") + BUF )) $(epoch "$R5")" "$T/three.json" -- --exclude 2,3
expect "--exclude x,2 ignores x and still excludes 2" "switch 3" "$T/three.json" -- --exclude x,2
expect "--exclude x alone excludes nothing" "switch 2" "$T/three.json" -- --exclude x
expect "--exclude '' excludes nothing" "switch 2" "$T/three.json" -- --exclude ''
expect "--exclude without a value excludes nothing" "switch 2" "$T/three.json" -- --exclude
expect "--exclude 02 is account 2" "switch 3" "$T/three.json" -- --exclude 02
expect "an excluded number that is not listed changes nothing" "switch 2" "$T/three.json" -- --exclude 7
# the wait pool keeps the excluded account: #2 clears first (1h), though it is excluded
expect "no --exclude: the earliest reset wins" \
  "wait $(( $(epoch "$R1") + BUF )) $(epoch "$R1")" "$T/allexh.json" --
expect "an excluded account's reset still sets the wait" \
  "wait $(( $(epoch "$R1") + BUF )) $(epoch "$R1")" "$T/allexh.json" -- --exclude 2
expect "excluding every other account keeps both resets in the wait" \
  "wait $(( $(epoch "$R1") + BUF )) $(epoch "$R1")" "$T/allexh.json" -- --exclude 2,3

# --with-usage takes --exclude too, before or after --stdin-resets
for mode in jq python; do
  for args in "--with-usage --exclude 2" "--with-usage --stdin-resets 5 6 --exclude 2" "--exclude 2 --with-usage"; do
    # shellcheck disable=SC2086
    out="$(run "$mode" "$T/three.json" -- $args)"
    if [ "$(printf '%s' "$out" | head -1)" = "switch 3" ] && [ "$(printf '%s' "$out" | sed -n 2p | cut -d' ' -f1)" = usage ]; then
      pass "$mode" "$args: switch 3 and a usage line"
    else bad "$mode" "$args" "got '$out'"; fi
  done
done

# --- --exclude, planned ---
expect "planned: the best candidate" "switch 2" "$T/plan.json" -- planned
expect "planned --exclude 2 picks #3" "switch 3" "$T/plan.json" -- planned --exclude 2
expect "planned --exclude 2,3 stays" "stay" "$T/plan.json" -- planned --exclude 2,3
expect "planned --exclude x,2 picks #3" "switch 3" "$T/plan.json" -- planned --exclude x,2

# current and accounts do not need the option and ignore it
for mode in jq python; do
  for m in current accounts; do
    a="$(run "$mode" "$T/three.json" -- "$m")"; b="$(run "$mode" "$T/three.json" -- "$m" --exclude 2)"
    if [ -n "$a" ] && [ "$a" = "$b" ]; then pass "$mode" "$m ignores --exclude"; else bad "$mode" "$m ignores --exclude" "got '$b' want '$a'"; fi
  done
done

# --- cswap list timeout ---
# A list that sleeps 5s with a 1s timeout ends near 1s. $SECONDS bounds it at 4.
slow() {
  local label="$1" want="$2" ign="$3" sleep_s="$4" max="$5" mode out t0 el; shift 5
  for mode in jq python; do
    t0=$SECONDS
    out="$(run "$mode" "$T/three.json" STUB_LIST_SLEEP="$sleep_s" ${ign:+STUB_LIST_IGNORE_TERM=1} \
      HWAP_CSWAP_LIST_TIMEOUT_SEC=1 HWAP_CSWAP_LIST_KILL_AFTER_SEC=1 -- "$@")"
    el=$((SECONDS - t0))
    if [ "$out" = "$want" ] && [ "$el" -le "$max" ]; then pass "$mode" "$label (${el}s)"
    else bad "$mode" "$label" "got '$out' after ${el}s, want '$want' within ${max}s"; fi
  done
}
slow "decision: a hung list ends in error:cswap_timeout" error:cswap_timeout "" 5 4
slow "current: a hung list ends in error:cswap_timeout" error:cswap_timeout "" 5 4 current
slow "accounts: a hung list ends in error:cswap_timeout" error:cswap_timeout "" 5 4 accounts
slow "planned: a hung list ends in error:cswap_timeout" error:cswap_timeout "" 5 4 planned
slow "--with-usage: a hung list ends in error:cswap_timeout and usage none" $'error:cswap_timeout\nusage none' "" 5 4 --with-usage
# TERM is ignored: timeout 1s, then KILL after 1s more (a plain wait would last 8s)
slow "a list that ignores TERM is killed within timeout + kill-after" error:cswap_timeout 1 8 5
slow "planned: a list that ignores TERM is killed within timeout + kill-after" error:cswap_timeout 1 8 5 planned

# BusyBox timeout exits 143 (not 124) after a timeout. A fake timeout that
# always exits 143 stands in, first on PATH, so no real busybox is needed.
mkdir -p "$T/bb"
printf '#!/usr/bin/env bash\nexit 143\n' > "$T/bb/timeout"; chmod +x "$T/bb/timeout"
for mode in jq python; do
  out="$(run "$mode" "$T/three.json" PATH="$T/bb:$(paths "$mode")" -- )"
  if [ "$out" = error:cswap_timeout ]; then pass "$mode" "a timeout that exits 143 (BusyBox) is error:cswap_timeout"
  else bad "$mode" "timeout exiting 143" "got '$out'"; fi
done

# a failing list is still error:cswap_list_failed, not a timeout
for mode in jq python; do
  out="$(run "$mode" "$T/three.json" STUB_FAIL=1 -- )"
  if [ "$out" = error:cswap_list_failed ]; then pass "$mode" "a failing list stays error:cswap_list_failed"
  else bad "$mode" "failing list" "got '$out'"; fi
done
# a list that finishes inside the timeout is read as usual
for mode in jq python; do
  out="$(run "$mode" "$T/three.json" STUB_LIST_SLEEP=1 HWAP_CSWAP_LIST_TIMEOUT_SEC=5 -- )"
  if [ "$out" = "switch 2" ]; then pass "$mode" "a list that is slow but inside the timeout is read"
  else bad "$mode" "slow list inside the timeout" "got '$out'"; fi
done

exit "$fail"
