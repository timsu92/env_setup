#!/usr/bin/env bash
# hwap-helper.sh and cswap's usage.rejected, every case on the jq path and on the python path.
# Usage: hwap-helper-rejected.sh [path-to-helper]
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
HELPER="${1:-${TESTS_DIR}/../ansible/roles/claude_code/files/hwap-helper.sh}"
T="$(mktemp -d)"
trap 'rm -rf "$T" "$ISO"' EXIT

mkdir -p "$T/nojq"
for b in bash date python3 cat; do ln -s "$(command -v "$b")" "$T/nojq/$b"; done
for b in cswap tmux; do ln -s "$TESTS_DIR/fakes/$b" "$T/nojq/$b"; done
iso_guard "$PATH"; iso_guard "$T/nojq" "$T/nojq"
paths() { if [ "$1" = jq ]; then printf '%s' "$PATH"; else printf '%s' "$T/nojq"; fi; }
export FAKE_LOG="$T/fake.log" STUB_JSON="$T/in.json"
# (plan files: `planned` needs the active account's multiplier)
for n in 1 2 3; do
  printf '{"oauthAccount":{"organizationRateLimitTier":"default_claude_max_5x"}}' > "$HWAP_CSWAP_CONFIG_DIR/.claude-config-$n-x"
done

NOW=$(date +%s)
iso() { date -u -d "@$(( NOW + $1 ))" +%FT%T+00:00; }
E1=$((NOW + 3600)) E3=$((NOW + 10800)) R1="$(iso 3600)" R3="$(iso 10800)"
rj() { printf '{"retryAfterS":null,"resetsAt":%s}' "$1"; }
REJ1="$(rj "\"$R1\"")" REJ3="$(rj "\"$R3\"")" PAST="$(rj "\"$(iso -200)\"")" JUST="$(rj "\"$(iso -60)\"")"
# windows <pct5> <pct7> [<rejected>]: a usage object, 5-hour reset in 1 h and 7-day in 3 h
windows() {
  printf '{"fiveHour":{"pct":%s,"resetsAt":"%s"},"sevenDay":{"pct":%s,"resetsAt":"%s"}%s}' \
    "$1" "$R1" "$2" "$R3" "${3:+,\"rejected\":$3}"
}
# acct <num> <active> <pct5> <pct7> [<rejected>]
acct() {
  printf '{"number":%s,"email":"a%s@example.com","organizationUuid":"","active":%s,"usageStatus":"ok","usageAgeSeconds":0,"usage":%s}' \
    "$1" "$1" "$2" "$(windows "$3" "$4" "${5:-}")"
}
# expired <num> <lastGoodUsage> [<lastGoodAgeSeconds>]: the active account with no usage (token_expired)
expired() {
  printf '{"number":%s,"email":"a%s@example.com","organizationUuid":"","active":true,"usageStatus":"token_expired","lastGoodUsage":%s,"lastGoodAgeSeconds":%s}' \
    "$1" "$1" "$2" "${3:-600}"
}
K2=a2@example.com-personal
TAIL='95 98 120 3'

# row <label> <want> <what> <accounts-json> [args...]: the helper's whole output on both paths
row() {
  local label="$1" want="$2" what="$3" mode got; shift 3
  printf '{"accounts":[%s]}' "$1" > "$T/in.json"; shift
  for mode in jq python; do
    got="$(PATH="$(paths "$mode")" "$(command -v bash)" "$HELPER" "$@")"
    # shellcheck disable=SC2254  # (<want> is a pattern)
    case "$got" in
      $want) pass "$mode" "$label: $what" ;;
      *) bad "$mode" "$label: $what" "want '$want', got '$got'" ;;
    esac
  done
}

# ---- the decision ----
row refused 'switch 1' "a refused account is used up whatever its percentages say" "$(acct 2 true 88 30 "$REJ1"),$(acct 1 false 10 10)"
mkdir -p "$HWAP_HINT_DIR"; printf '100 %s 30 %s\n' "$E1" "$E3" > "$HWAP_HINT_DIR/usage-$K2"
row refused-hint 'switch 1' "also with a hint cswap's newer reading outdates" "$(acct 2 true 88 30 "$REJ1" | sed 's/"usageAgeSeconds":0/"usageAgeSeconds":-5/'),$(acct 1 false 10 10)"
rm -rf "$HWAP_HINT_DIR"
row refused-past ok "after resetsAt and the buffer it is usable again" "$(acct 2 true 88 30 "$PAST"),$(acct 1 false 10 10)"
row refused-buffer 'switch 1' "within the buffer after resetsAt it is not" "$(acct 2 true 88 30 "$JUST"),$(acct 1 false 10 10)"
row refused-null 'switch 1' "resetsAt null: used up" "$(acct 2 true 88 30 "$(rj null)"),$(acct 1 false 10 10)"
row refused-empty 'switch 1' 'resetsAt "": used up' "$(acct 2 true 88 30 "$(rj '""')"),$(acct 1 false 10 10)"
# (the helper counts this wait from its own clock, so the expected time is a range)
printf '{"accounts":[%s]}' "$(acct 2 true 88 30 "$(rj null)")" > "$T/in.json"
for mode in jq python; do
  from=$(date +%s); got="$(PATH="$(paths "$mode")" "$(command -v bash)" "$HELPER")"; to=$(date +%s)
  what="refused-null-wait: resetsAt null and nothing to switch to: ask again in 300 s"
  if [[ "$got" =~ ^wait\ ([0-9]+)\ 0$ ]] && (( BASH_REMATCH[1] >= from + 300 && BASH_REMATCH[1] <= to + 300 )); then
    pass "$mode" "$what"
  else
    bad "$mode" "$what" "want 'wait <$((from + 300))..$((to + 300))> 0', got '$got'"
  fi
done
for bad_value in '"x"' 5 '[]' null true; do
  row "not-object-$bad_value" ok "rejected: $bad_value is as if absent" "$(acct 2 true 88 30 "$bad_value"),$(acct 1 false 10 10)"
done
row alt-refused 'switch 3' "a refused account is no switch target" "$(acct 2 true 100 30),$(acct 1 false 0 0 "$REJ1"),$(acct 3 false 50 50)"
row wait-refused "wait $((E1 + 120)) $E1" "the wait ends when the refusal does" "$(acct 2 true 88 30 "$REJ1")"
row wait-later-refusal "wait $((E3 + 120)) $E3" "with a full window too, the later of the two: the refusal" "$(acct 2 true 100 30 "$REJ3")"
row wait-later-window "wait $((E3 + 120)) $E3" "with a full window too, the later of the two: the window" "$(acct 2 true 30 100 "$REJ1")"
row wait-fraction "wait $((E3 + 120)) $E3" "a numeric resetsAt with a fraction counts as whole seconds" "$(acct 2 true 88 30 "$(rj "$E3.75")")"
row lastgood-wait-fraction "wait $((E1 + 120)) $E1" "also in a last good refusal" "$(expired 2 "{\"rejected\":$(rj "$E1.25")}")"
row wait-earliest "wait $((E1 + 120)) $E1" "the earliest account to clear counts" "$(acct 2 true 88 30 "$REJ3"),$(acct 1 false 0 0 "$REJ1")"

# ---- an active account that is not ok ----
row lastgood-refused 'switch 1' "token_expired: the last good refusal counts, next to the last good windows" \
  "$(expired 2 "$(windows 20 20 "$REJ1")"),$(acct 1 false 10 10)"
mkdir -p "$HWAP_HINT_DIR"; printf '10 %s 10 %s\n' "$E1" "$E3" > "$HWAP_HINT_DIR/usage-$K2"
row lastgood-refused-hint 'switch 1' "and when the hint is what the usage is rebuilt from" \
  "$(expired 2 "$(windows 20 20 "$REJ1")"),$(acct 1 false 10 10)"
rm -rf "$HWAP_HINT_DIR"
row lastgood-only-refusal "wait $((E1 + 120)) $E1" "a last good with nothing but the refusal" "$(expired 2 "{\"rejected\":$REJ1}")"
row lastgood-no-age 'switch 1' "without lastGoodAgeSeconds the refusal still counts" \
  "$(expired 2 "$(windows 20 20 "$REJ1")" null),$(acct 1 false 10 10)"
row lastgood-past ok "an ended last good refusal" "$(expired 2 "$(windows 20 20 "$PAST")"),$(acct 1 false 10 10)"
row lastgood-null ok "a last good refusal without resetsAt never ends, so it is not data" \
  "$(expired 2 "$(windows 20 20 "$(rj null)")"),$(acct 1 false 10 10)"

# ---- current ----
ACT="$(acct 2 true 88 30 "$REJ1")"
row current-refused "usage $K2 88* $E1 30* $E3 $TAIL rejected" "current: cswap's percentages, and a field more" "$ACT" current
row current-plain "usage $K2 88* $E1 30* $E3 $TAIL" "current: unchanged without rejected" "$(acct 2 true 88 30)" current
row current-past "usage $K2 88* $E1 30* $E3 $TAIL" "current: no field once the refusal has ended" "$(acct 2 true 88 30 "$PAST")" current
row current-lastgood "lastgood $K2 20* $E1 20* $E3 $TAIL rejected" "current: the field on a lastgood line too" "$(expired 2 "$(windows 20 20 "$REJ1")")" current
row current-lastgood-null "lastgood $K2 20* $E1 20* $E3 $TAIL" "current: not for a last good refusal without resetsAt" \
  "$(expired 2 "$(windows 20 20 "$(rj null)")")" current

# ---- accounts, planned, the usage line ----
row accounts-refused "1 a1@example.com-personal 0 1 10* $E1 10* $E3 5 5
2 $K2 1 0 88* $E1 30* $E3 5 5" "accounts: not usable, percentages unchanged" "$ACT,$(acct 1 false 10 10)" accounts
row planned-active 'switch 1' "planned: a refused active account scores 0" "$ACT,$(acct 1 false 90 90)" planned
row planned-unrefused stay "planned: the same accounts without rejected" "$(acct 2 true 88 30),$(acct 1 false 90 90)" planned
rm "$HWAP_CSWAP_CONFIG_DIR/.claude-config-2-x"
row planned-no-mults 'switch 1' "planned: 0 also with unknown plan multipliers" "$ACT,$(acct 1 false 90 90)" planned
row planned-candidate stay "planned: a refused account is no candidate" "$(acct 2 true 50 50),$(acct 1 false 0 0 "$REJ1")" planned
row usage-line "switch 1
usage 0 88* $E1 30* $E3 $K2 0 0 0 0" "the usage line shows cswap's percentages" "$ACT,$(acct 1 false 10 10)" --with-usage

# ---- a resetsAt that cannot be read ----
BAD="$(acct 2 true 88 30 "$(rj '"tomorrow"')"),$(acct 1 false 10 10)"
for mode_arg in '' current accounts planned; do
  # shellcheck disable=SC2086
  row "unparsable-${mode_arg:-decision}" error:cswap_output_unparsable "an unreadable rejected.resetsAt" "$BAD" $mode_arg
done

exit $fail
