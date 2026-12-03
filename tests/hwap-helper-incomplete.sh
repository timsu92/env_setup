#!/usr/bin/env bash
# Tests for what `hwap-helper.sh` (decision mode) does when the active account's
# usageStatus is not ok (say token_expired): cswap gives it no usage, so the
# helper looks at the account's hint file, then at cswap's lastGoodUsage, and
# answers ok only when neither has a window that carries a reset time. Every case
# runs on the jq path and on the python path. Usage: hwap-helper-incomplete.sh [path-to-helper]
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

HD="$T/hints"; CFG="$T/cfg"
paths() { if [ "$1" = jq ]; then printf '%s' "$PATH"; else printf '%s' "$T/nojq"; fi; }
iso() { date -u -d "$1" +%FT%T.500000+00:00; }
NOW="$(date +%s)"
E1H=$((NOW + 3600))    # an epoch one hour ahead
EPAST=$((NOW - 200))   # a reset that is past by more than the 120 s buffer
R1H="$(date -u -d "@$E1H" +%FT%T.500000+00:00)"; R1D="$(iso '+1 day')"; RPAST="$(iso '-200 seconds')"
KEY="inc-1@example.invalid-personal"  # the key of the active account below

# act <lastGoodUsage-json> <lastGoodAgeSeconds-json>: the active account 1, not ok
act() {
  printf '{"number":1,"email":"inc-1@example.invalid","organizationUuid":"","active":true,"usageStatus":"token_expired","disabled":false,"usage":null,"lastGoodUsage":%s,"lastGoodAgeSeconds":%s}' "$1" "$2"
}
# alt: the ok spare account 2 at 5%/5%
alt() {
  printf ',{"number":2,"email":"inc-2@example.invalid","organizationUuid":"","active":false,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":5,"resetsAt":"%s"},"sevenDay":{"pct":5,"resetsAt":"%s"}},"usageAgeSeconds":30}' "$R1H" "$R1D"
}
# lg <pct5> <resets5|null> [<pct7> <resets7>]: a lastGoodUsage object
lg() {
  local r5='null' r7='null'
  [ "$2" = null ] || r5="\"$2\""
  printf '{"fiveHour":{"pct":%s,"resetsAt":%s}' "$1" "$r5"
  if [ -n "${3:-}" ]; then
    [ "${4:-null}" = null ] || r7="\"$4\""
    printf ',"sevenDay":{"pct":%s,"resetsAt":%s}' "$3" "$r7"
  fi
  printf '}'
}
# sethint <content|none> [<touch -d spec>]: the active account's hint file
sethint() {
  rm -rf "$HD"; mkdir -p "$HD"
  [ "$1" = none ] && return
  printf '%s\n' "$1" > "$HD/usage-$KEY"
  [ -z "${2:-}" ] || touch -d "$2" "$HD/usage-$KEY"
}

# run <label> <expected-line> <accounts-json>: the decision on both paths
run() {
  local label="$1" want="$2" mode out
  printf '{"accounts":[%s]}' "$3" > "$T/in.json"
  for mode in jq python; do
    out="$(HWAP_HINT_DIR="$HD" HWAP_CSWAP_CONFIG_DIR="$CFG" STUB_JSON="$T/in.json" PATH="$(paths $mode)" "$BASH_BIN" "$HELPER")"
    if [ "$out" = "$want" ]; then pass "$mode" "$label"
    else bad "$mode" "$label" "got '$out' want '$want'"; fi
  done
}

NOLG="$(act null null)"

# ---- the hint is the first source ----
sethint "98 $E1H 5 $E1H"
run "hint 98% on the 5-hour window: switch to the spare" "switch 2" "$NOLG$(alt)"
run "same hint, no spare: wait for the reset plus the buffer" "wait $((E1H + 120)) $E1H" "$NOLG"
sethint "98 $EPAST 5 $E1H"
run "hint whose 5-hour reset is past the buffer is not exhausted" "ok" "$NOLG$(alt)"
sethint "10 $E1H 5 $E1H"
run "hint below the thresholds: ok" "ok" "$NOLG$(alt)"
sethint "5 $E1H 99 $E1H"
run "hint 99% on the 7-day window: switch" "switch 2" "$NOLG$(alt)"
sethint "98 0 5 $E1H"
run "a hint window without a reset is not data" "ok" "$NOLG$(alt)"
sethint "98 $E1H 0 0" "-1 hour"
run "hint without lastGoodAgeSeconds counts whatever its age" "switch 2" "$NOLG$(alt)"
rm -rf "$HD"; mkdir -p "$HD"; printf '98 %s 0 0\n' "$E1H" > "$HD/usage-other-personal"
run "a hint of another account is not this account's" "ok" "$NOLG$(alt)"

# ---- the last good usage is the second source ----
sethint "98 0 0 0"
run "hint without any reset: last good 98% with a reset ahead -> switch" "switch 2" "$(act "$(lg 98 "$R1H")" 60)$(alt)"
sethint none
run "no hint, last good 98% with a reset ahead -> switch" "switch 2" "$(act "$(lg 98 "$R1H")" 60)$(alt)"
run "no hint, last good 98%, no spare -> wait" "wait $((E1H + 120)) $E1H" "$(act "$(lg 98 "$R1H")" 60)"
run "last good 10% -> ok" "ok" "$(act "$(lg 10 "$R1H")" 60)$(alt)"
run "last good 98% whose reset is past the buffer -> ok" "ok" "$(act "$(lg 98 "$RPAST")" 60)$(alt)"
run "last good 98% with resetsAt null is not data -> ok" "ok" "$(act "$(lg 98 null)" 60)$(alt)"
run "last good without lastGoodAgeSeconds -> ok" "ok" "$(act "$(lg 98 "$R1H")" null)$(alt)"
run "last good 7-day 99% ahead, 5-hour window past -> switch" "switch 2" "$(act "$(lg 10 "$RPAST" 99 "$R1D")" 60)$(alt)"
run "last good 5-hour 98% past, 7-day 10% ahead -> ok" "ok" "$(act "$(lg 98 "$RPAST" 10 "$R1D")" 60)$(alt)"
run "last good 5-hour 98% with a null reset, 7-day 10% ahead -> ok" "ok" "$(act "$(lg 98 null 10 "$R1D")" 60)$(alt)"
run "empty lastGoodUsage -> ok" "ok" "$(act '{}' 60)$(alt)"

# ---- which of the two is newer ----
sethint "98 $E1H 0 0" "-1 hour"
run "hint older than last good: last good (10%) is used -> ok" "ok" "$(act "$(lg 10 "$R1H")" 60)$(alt)"
sethint "98 $E1H 0 0" "-30 seconds"
run "hint newer than last good: the hint (98%) is used -> switch" "switch 2" "$(act "$(lg 10 "$R1H")" 3600)$(alt)"
sethint "98 $E1H 0 0" "-1 hour"
run "hint older than last good, last good 98% -> switch" "switch 2" "$(act "$(lg 98 "$R1H")" 60)$(alt)"

# ---- nothing to go on ----
# A cswap that manages accounts but has none active (a login it does not know)
# answers unmanaged and never switch/wait; an empty account list stays ok.
sethint none
run "no hint and no last good -> ok" "ok" "$NOLG$(alt)"
run "no hint, no last good, no spare -> ok" "ok" "$NOLG"
SPARE="$(alt)"
run "no active account, another account ok and usable -> unmanaged" "unmanaged" "${SPARE#,}"

# ---- an ok active account is unchanged ----
sethint none
run "ok active account at 10%: stays ok" "ok" "$(printf '{"number":1,"email":"inc-1@example.invalid","organizationUuid":"","active":true,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":10,"resetsAt":"%s"},"sevenDay":{"pct":5,"resetsAt":"%s"}},"usageAgeSeconds":30}' "$R1H" "$R1D")$(alt)"

# ---- every account exhausted and no reset known: ask again in 5 minutes ----
# okact <pct5> <resets5|null>: the active account 1, ok, 5-hour window as given, 7-day 5%
okact() {
  local r5='null'
  [ "$2" = null ] || r5="\"$2\""
  printf '{"number":1,"email":"inc-1@example.invalid","organizationUuid":"","active":true,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":%s,"resetsAt":%s},"sevenDay":{"pct":5,"resetsAt":"%s"}},"usageAgeSeconds":30}' "$1" "$r5" "$R1D"
}
# spare <num> <pct5> <resets5|null> [<plan-expired 1>]: a spare account, ok, 7-day 5%
spare() {
  local r5='null' exp=''
  [ "$3" = null ] || r5="\"$3\""
  [ "${4:-}" != 1 ] || exp=',"plan":{"expired":true}'
  printf ',{"number":%s,"email":"inc-%s@example.invalid","organizationUuid":"","active":false,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":%s,"resetsAt":%s},"sevenDay":{"pct":5,"resetsAt":"%s"}},"usageAgeSeconds":30%s}' "$1" "$1" "$2" "$r5" "$R1D" "$exp"
}
# runwait <label> <accounts-json>: the answer is wait <now+300> 0, <now> taken around the run
runwait() {
  local label="$1" mode out lo hi r
  printf '{"accounts":[%s]}' "$2" > "$T/in.json"
  for mode in jq python; do
    lo="$(date +%s)"
    out="$(HWAP_HINT_DIR="$HD" HWAP_CSWAP_CONFIG_DIR="$CFG" STUB_JSON="$T/in.json" PATH="$(paths $mode)" "$BASH_BIN" "$HELPER")"
    hi="$(date +%s)"
    r="${out#wait }"; r="${r% 0}"
    if [[ "$out" =~ ^wait\ [0-9]+\ 0$ ]] && [ "$r" -ge $((lo + 300)) ] && [ "$r" -le $((hi + 300)) ]; then pass "$mode" "$label"
    else bad "$mode" "$label" "got '$out' want 'wait <$((lo + 300))..$((hi + 300))> 0'"; fi
  done
}
sethint none
runwait "only account is the active one at 98%, resetsAt null -> wait now+300 0" "$(okact 98 null)"
runwait "spare also exhausted with resetsAt null -> wait now+300 0" "$(okact 98 null)$(spare 2 98 null)"
run "spare exhausted but resets in 1 hour: known reset still wins" "wait $((E1H + 120)) $E1H" "$(okact 98 null)$(spare 2 98 "$R1H")"
run "active exhausted with a known reset, spare unknown: the known one wins" "wait $((E1H + 120)) $E1H" "$(okact 98 "$R1H")$(spare 2 98 null)"
runwait "only spare has an expired plan -> wait now+300 0" "$(okact 98 null)$(spare 2 5 "$R1H" 1)"
# xpl <account-json>: the same account with an expired plan
xpl() { printf '%s,"plan":{"expired":true}}' "${1%\}}"; }
sethint "98 $E1H 5 $E1H"
runwait "active not ok, plan expired, hint exhausted with a known reset, no spare -> wait now+300 0" "$(xpl "$NOLG")"
sethint none
runwait "active not ok, plan expired, last good exhausted with a known reset, no spare -> wait now+300 0" "$(xpl "$(act "$(lg 98 "$R1H")" 60)")"
sethint none
run "empty account list -> ok" "ok" ""
SPARE="$(spare 2 98 null)"
run "no active account, every managed account exhausted with null reset -> unmanaged" "unmanaged" "${SPARE#,}"
SPARE="$(spare 2 98 "$R1H")"
run "no active account, every managed account exhausted with a known reset -> unmanaged, not wait" "unmanaged" "${SPARE#,}"
SPARE="$(spare 2 98 "$R1H" 1)"
run "no active account, only account has an expired plan -> unmanaged" "unmanaged" "${SPARE#,}"

exit $fail
