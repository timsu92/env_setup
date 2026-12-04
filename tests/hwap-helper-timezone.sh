#!/usr/bin/env bash
# Tests for how `hwap-helper.sh` reads a resetsAt string. One grammar on both
# paths: YYYY-MM-DDTHH:MM:SS, optional fraction (dropped), optional Z or +-HH:MM
# (sign applies to hours and minutes, no offset means UTC); "" means no reset;
# anything else is unparsable. Every case runs on the jq path and on the python
# path, with TZ=XST-8 (a POSIX zone needing no tzdata) so a python path that
# reads a naive time as local time is off by 8 hours. Expected epochs come from
# `date -u -d`, never from the helper. Usage: hwap-helper-timezone.sh [path-to-helper]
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
NOW="$(date +%s)"
BUF=120

# fmt <epoch> <offset-seconds> <suffix>: the wall clock of <epoch> in a zone
# <offset-seconds> east of UTC, written with <suffix> (the zone's +-HH:MM)
fmt() { printf '%s%s' "$(date -u -d "@$(($1 + $2))" +%FT%T)" "$3"; }
DAY="$(date -u -d tomorrow +%F)"
R7="$(date -u -d "@$((NOW + 259200))" +%FT%TZ)"

# One reset time that makes -05:30 fall on the previous day (03:00 UTC), one that
# makes +08:00 fall on the next day (20:00 UTC)
ET3="$(date -u -d "$DAY 03:00:15 UTC" +%s)"
ET20="$(date -u -d "$DAY 20:00:15 UTC" +%s)"

# act <resetsAt-json> [<pct5>]: the ok active account 1, usage 30 s old
act() {
  printf '{"number":1,"email":"tz-1@example.invalid","organizationUuid":"","active":true,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":%s,"resetsAt":%s},"sevenDay":{"pct":5,"resetsAt":"%s"}},"usageAgeSeconds":30}' "${2:-10}" "$1" "$R7"
}
# ac <num> <active> <pct5> <resetsAt>: an ok account for `planned`
ac() {
  printf '{"number":%s,"email":"tz-%s@example.invalid","organizationUuid":"","active":%s,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":%s,"resetsAt":"%s"},"sevenDay":{"pct":10,"resetsAt":"%s"}},"usageAgeSeconds":30}' \
    "$1" "$1" "$2" "$3" "$4" "$R7"
}
mkcfg() {
  mkdir -p "$CFG"
  printf '{"oauthAccount":{"seatTier":null,"userRateLimitTier":null,"organizationRateLimitTier":"default_claude_ai"}}\n' > "$CFG/.claude-config-$1-fix"
}

# helper <mode> <accounts-json> [args...]: the helper's output on <mode> (jq|python)
helper() {
  local mode="$1" json="$2"; shift 2
  printf '{"accounts":[%s]}' "$json" > "$T/in.json"
  TZ=XST-8 HWAP_HINT_DIR="$HD" HWAP_CSWAP_CONFIG_DIR="$CFG" STUB_JSON="$T/in.json" PATH="$(paths "$mode")" "$BASH_BIN" "$HELPER" "$@"
}
# field <n> <line>: the n-th space separated field (0: the whole line)
field() { if [ "$1" = 0 ]; then printf '%s' "$2"; else printf '%s' "$2" | awk -v n="$1" '{print $n}'; fi; }

# chk <label> <want> <field> <accounts-json> [args...]: on both paths, the
# <field> of the last output line equals <want>, and the two whole outputs are equal
chk() {
  local label="$1" want="$2" f="$3" json="$4" mode got o_jq o_py; shift 4
  o_jq="$(helper jq "$json" "$@")"; o_py="$(helper python "$json" "$@")"
  for mode in jq python; do
    if [ "$mode" = jq ]; then got="$o_jq"; else got="$o_py"; fi
    got="$(field "$f" "$(printf '%s\n' "$got" | tail -n 1)")"
    if [ "$got" = "$want" ]; then pass "$mode" "$label"
    else bad "$mode" "$label" "got '$got' want '$want'"; fi
  done
  if [ "$o_jq" = "$o_py" ]; then pass both "$label: both paths print the same"
  else bad both "$label: both paths print the same" "jq '$o_jq' python '$o_py'"; fi
}

rm -rf "$HD" "$CFG"; mkdir -p "$HD"

# ---- one instant written with different offsets: accounts, r5 is field 6 ----
for E in "$ET3" "$ET20"; do
  h="$(date -u -d "@$E" +%H:%M)"
  chk "accounts $h UTC: Z" "$E" 6 "$(act "\"$(fmt "$E" 0 Z)\"")" accounts
  chk "accounts $h UTC: +00:00" "$E" 6 "$(act "\"$(fmt "$E" 0 +00:00)\"")" accounts
  chk "accounts $h UTC: +08:00" "$E" 6 "$(act "\"$(fmt "$E" 28800 +08:00)\"")" accounts
  chk "accounts $h UTC: -05:30 (sign covers the minutes)" "$E" 6 "$(act "\"$(fmt "$E" -19800 -05:30)\"")" accounts
  chk "accounts $h UTC: no offset is UTC" "$E" 6 "$(act "\"$(fmt "$E" 0 '')\"")" accounts
  chk "accounts $h UTC: fraction and +08:00" "$E" 6 "$(act "\"$(fmt "$E" 28800 .123456+08:00)\"")" accounts
done
E="$ET3"

# ---- decision: an exhausted active account, no other account ----
chk "decision: 98% reset written +08:00 -> wait for it" "wait $((E + BUF)) $E" 0 \
  "$(act "\"$(fmt "$E" 28800 +08:00)\"" 98)"
chk "decision: 98% reset written -05:30 -> wait for it" "wait $((E + BUF)) $E" 0 \
  "$(act "\"$(fmt "$E" -19800 -05:30)\"" 98)"

# ---- planned: a candidate whose 5-hour window is exhausted until E ----
# Read as UTC (offset ignored) the candidate's reset looks long past, so it would be
# usable and switched to.
mkcfg 1; mkcfg 2
E1H=$((NOW + 3600))
chk "planned: candidate exhausted until a reset written -05:30 -> stay" "stay" 0 \
  "$(ac 1 true 50 "$(fmt "$E1H" 0 Z)"),$(ac 2 false 99 "$(fmt "$E1H" -19800 -05:30)")" planned
chk "planned: same candidate, reset written Z -> stay" "stay" 0 \
  "$(ac 1 true 50 "$(fmt "$E1H" 0 Z)"),$(ac 2 false 99 "$(fmt "$E1H" 0 Z)")" planned
chk "planned: candidate whose -05:30 reset is past -> switch" "switch 2" 0 \
  "$(ac 1 true 50 "$(fmt "$E1H" 0 Z)"),$(ac 2 false 99 "$(fmt "$((NOW - 3600))" -19800 -05:30)")" planned

# ---- --with-usage: the reset field of the usage line is field 4 ----
chk "with-usage: reset written +08:00" "$E" 4 "$(act "\"$(fmt "$E" 28800 +08:00)\"")" --with-usage
chk "with-usage: reset written -05:30" "$E" 4 "$(act "\"$(fmt "$E" -19800 -05:30)\"")" --with-usage
chk "with-usage: no offset is UTC" "$E" 4 "$(act "\"$(fmt "$E" 0 '')\"")" --with-usage

# ---- "" is no reset ----
chk "accounts: resetsAt \"\" reads 0" "0" 6 "$(act '""')" accounts
chk "with-usage: resetsAt \"\" reads 0" "0" 4 "$(act '""')" --with-usage

# ---- outside the grammar: unparsable on both paths ----
chk "accounts: +0800 is unparsable" "error:cswap_output_unparsable" 0 "$(act "\"$(fmt "$E" 28800 +0800)\"")" accounts
chk "decision: +0800 is unparsable" "error:cswap_output_unparsable" 0 "$(act "\"$(fmt "$E" 28800 +0800)\"" 98)"
chk "accounts: a space instead of T is unparsable" "error:cswap_output_unparsable" 0 "$(act "\"$(date -u -d "@$E" '+%F %T')Z\"")" accounts
chk "accounts: true is unparsable" "error:cswap_output_unparsable" 0 "$(act true)" accounts
# well-formed but not a real calendar time (a jq that normalizes it would disagree with python)
for bad in 2026-02-31T00:00:00Z 2026-02-29T00:00:00Z 2026-01-01T10:00:60Z 0000-01-01T00:00:00Z; do
  chk "accounts: $bad is unparsable" "error:cswap_output_unparsable" 0 "$(act "\"$bad\"")" accounts
done
# the date-time part (before the offset), read as UTC, must not be earlier than 1970-01-01T00:00:00
# (jq's todate does not zero-pad years before 1000 and fromdateiso8601 rejects some negative epochs)
for bad in 0999-01-01T00:00:00Z 1969-12-31T23:59:58Z 1969-12-31T23:59:59Z 1969-12-31T23:59:59-05:30; do
  chk "accounts: $bad (date-time part before 1970) is unparsable" "error:cswap_output_unparsable" 0 "$(act "\"$bad\"")" accounts
done
chk "accounts: 1970-01-01T00:00:00Z (the floor) reads 0" "0" 6 "$(act '"1970-01-01T00:00:00Z"')" accounts
chk "accounts: 1970-01-01T00:00:00+08:00 (date-time part at the floor, instant before it) reads -28800" "-28800" 6 "$(act '"1970-01-01T00:00:00+08:00"')" accounts
# Python 3.14+ fromisoformat accepts T24:00:00 (next-day midnight) where jq rejects it. The row passes on
# python 3.12 (the Docker image) either way: the round trip in ts() is what protects a 3.14 host.
chk "accounts: 2026-01-01T24:00:00Z is unparsable" "error:cswap_output_unparsable" 0 "$(act '"2026-01-01T24:00:00Z"')" accounts
chk "with-usage: 2026-02-31T00:00:00Z gives usage none" "usage none" 0 "$(act '"2026-02-31T00:00:00Z"')" --with-usage
chk "accounts: a real leap day 2028-02-29 is parsed" "$(date -u -d '2028-02-29 00:00:00 UTC' +%s)" 6 "$(act '"2028-02-29T00:00:00Z"')" accounts
chk "accounts: a real leap day with -05:30 is parsed" "$(date -u -d '2028-02-29 05:30:00 UTC' +%s)" 6 "$(act '"2028-02-29T00:00:00-05:30"')" accounts
chk "with-usage: +0800 gives usage none" "usage none" 0 "$(act "\"$(fmt "$E" 28800 +0800)\"")" --with-usage

# ---- rebuilt: the usage of a not ok active account ----
# nl <lastGoodUsage-json>: the active account 1 with token_expired
nl() {
  printf '{"number":1,"email":"tz-1@example.invalid","organizationUuid":"","active":true,"usageStatus":"token_expired","disabled":false,"usage":null,"lastGoodUsage":%s,"lastGoodAgeSeconds":60}' "$1"
}
spare="$(ac 2 false 5 "$(fmt "$E1H" 0 Z)")"
KEY="tz-1@example.invalid-personal"
BADLG="$(nl '{"fiveHour":{"pct":98,"resetsAt":"not-a-time"}}')"
rm -rf "$HD"; mkdir -p "$HD"; printf '98 %s 5 %s\n' "$E1H" "$E1H" > "$HD/usage-$KEY"
chk "rebuilt: a usable hint wins, last good's unparsable resetsAt is never read" "wait $((E1H + BUF)) $E1H" 0 "$BADLG"
chk "rebuilt: same, with a spare account" "switch 2" 0 "$BADLG,$spare"
rm -rf "$HD"; mkdir -p "$HD"
chk "rebuilt: no hint, last good resetsAt written +08:00 is used" "wait $((E1H + BUF)) $E1H" 0 \
  "$(nl "{\"fiveHour\":{\"pct\":98,\"resetsAt\":\"$(fmt "$E1H" 28800 +08:00)\"}}")"
chk "rebuilt: no hint, last good resetsAt written -05:30 is used" "wait $((E1H + BUF)) $E1H" 0 \
  "$(nl "{\"fiveHour\":{\"pct\":98,\"resetsAt\":\"$(fmt "$E1H" -19800 -05:30)\"}}")"
chk "rebuilt: no hint, last good resetsAt unparsable -> error on both paths" "error:cswap_output_unparsable" 0 "$BADLG"

exit "$fail"
