#!/usr/bin/env bash
# Shared by hooks/smart-compact-forced.sh, hooks/smart-compact-planned.sh,
# statusline.sh and common-helpers.sh (__switch_to, __gate), so the rule
# "which cswap-managed account can Claude Code use right now" lives in exactly
# one place. Pure function: reads `cswap list --json`, never switches anything.
#
# Prints exactly one line:
#   ok                          the active account is usable, or its usage can't be
#                               judged: cswap lists no account at all, or the active
#                               one has a usageStatus that isn't ok and no usable hint
#                               and no not yet reset last good window to go on (a hint
#                               or window without a reset time doesn't count; see
#                               below)
#   unmanaged                   cswap lists accounts but none is active: the login
#                               Claude Code is using isn't one cswap knows. Nothing
#                               else is judged (no switch, since cswap couldn't switch
#                               back, and no wait on the managed accounts' resets,
#                               since they say nothing about this login). The gate
#                               hook handles it by running `cswap add`, statusline.sh
#                               shows a hint. An empty account list is ok instead:
#                               cswap isn't in use, so nothing starts managing it
#   switch <num>                the active account is exhausted, <num> is the usable
#                               enabled account, its plan not expired, with the most
#                               room left: the largest (100 - pct) x plan
#                               multiplier of its tighter window, the lowest number
#                               on a tie. An account whose score is unknown
#                               ranks after every known one but can still be picked
#   wait <resume> <reset>       nothing is usable. <resume> is the epoch the
#                               earliest account clears (<reset> plus the
#                               buffer), <reset> is that account's raw resetsAt.
#                               When the active account is exhausted and neither it
#                               nor any other eligible account has a known reset
#                               (an exhausted window whose resetsAt is null), the
#                               answer is "wait <now+RATE_LIMIT_UNKNOWN_RESET_RECHECK_SEC> 0":
#                               <reset> 0 means unknown, <resume> is when to ask again.
#                               An exhausted active account whose plan has expired
#                               gets it too, even with a known reset, because an
#                               expired account never joins the wait pool
#   error:<reason>              couldn't decide; callers must surface this
#                               loudly instead of treating it as "clear"
#
# With --with-usage (used by statusline.sh) a second line follows, from the same
# single `cswap list --json` call, about the active account:
#   usage <age_s> <pct5> <resets5> <pct7> <resets7> <key> <m5> <m7> <shown5> <shown7>
#                               age_s is usageAgeSeconds truncated: how long ago
#                               cswap fetched. The pcts are the ones an idle
#                               screen shows: cswap's, or the hint file's (see
#                               "Hint files" below) for a window whose reset the
#                               two agree on and has not passed, when the file is
#                               not older than cswap's reading and its pct is not
#                               lower. <shown5>/<shown7> are how old each number
#                               shown is, in seconds: a hint's is as old as the
#                               file's last change, cswap's as age_s, equal
#                               numbers take the newer of the two, and a window
#                               cswap does not give has - (no age). The resets
#                               are epochs (0 when cswap gives no resetsAt).
#                               <key> names the active account in a hint file name:
#                               <email>-<organizationUuid or "personal">, each
#                               part with [^A-Za-z0-9._@+-] turned into _, or -
#                               when the account has no email. <m5>/<m7> are 1
#                               when the --stdin-resets value for that window
#                               and cswap's reset are both non-zero and within
#                               RATE_LIMIT_HINT_TOLERANCE_SEC, else 0.
#   lastgood <age_s> <pct5> <resets5> <pct7> <resets7> <key> <m5> <m7> <shown5> <shown7>
#                               same fields, but from cswap's lastGoodUsage: the
#                               active account's usageStatus isn't ok (say
#                               token_expired) so cswap has no usage for it, yet
#                               it still holds that account's own last numbers.
#                               <m5>/<m7> also need that lastGoodUsage reset to
#                               lie in the future: a window that has reset since
#                               is not the one Claude Code reports.
#   usage none                  no active account, or nothing to show: usageStatus
#                               ok without usage/usageAgeSeconds, not ok without
#                               a usable lastGoodUsage + lastGoodAgeSeconds, or
#                               cswap failed (any error:*)
# Without the flag only the first line is printed, exactly as before.
#
# usage.rejected is cswap's record that the account's last request was refused,
# until rejected.resetsAt. As in cswap's relevant_windows it is a third window,
# at 100 %: exhausted until resetsAt + the buffer (no known reset when resetsAt
# is null or ""). Such an account is not usable, waits as with a full window,
# and in `planned` scores 0 if active and ok. A rejected that is not an object
# is as if absent; a number as its resetsAt is cut to whole seconds (the gate
# does integer arithmetic on the wait). Every mode still prints cswap's
# percentages. For an active
# account that isn't ok, lastGoodUsage.rejected counts too, whatever the usage
# is rebuilt from, but only with a resetsAt not yet past (plus the buffer).
#
# A resetsAt is read the same way on the jq and the python path:
# YYYY-MM-DDTHH:MM:SS, an optional fraction (dropped), then nothing, Z or +-HH:MM.
# The offset is converted to UTC (the sign covers hours and minutes, so -05:30 is
# UTC minus 5 hours 30 minutes) and no offset means UTC, never the machine's local
# time. "" means no reset, like null. Any other string (+0800, a space instead of
# the T), a date-time that does not exist on the calendar (Feb 31, second 60, hour
# 24), a date-time part (before the offset, read as UTC) earlier than
# 1970-01-01T00:00:00, or a value that is neither a string nor a number, is
# unparsable: the answer is error:cswap_output_unparsable. A number is accepted as
# an epoch by the decision, `current`, `accounts` and `planned`, but the
# --with-usage line reads only strings: a number there is unparsable, so the line is
# "usage none".
#
# `cswap list --json` is cut off after CSWAP_LIST_TIMEOUT_SEC (plus a kill-after
# grace for a cswap that ignores TERM): the answer is then error:cswap_timeout,
# any other failure is error:cswap_list_failed.
#
# The decision (also with --with-usage) and `planned` accept --exclude
# <num>[,<num>...] (comma separated, no spaces: in `2, 3` the part ` 3` isn't all
# digits and is dropped; a value that isn't all digits is ignored, the others
# still count): the listed accounts are never a switch target (the `switch <num>` of
# the decision, a `planned` candidate), for a caller that tried one and found
# the switch did not take. They stay in the wait pool: an excluded account's
# reset still says when some account becomes usable again. `current` and
# `accounts` ignore the option.
#
# With the single argument `current` (used by the rate-limit gate hook) nothing
# above is printed. Instead exactly one line, ending in a newline, describes the
# active account's usage as the decision above sees an ok account; for one that
# is not ok it shows cswap's last good numbers, without the hint the decision may
# use:
#   <tag> <key> <p5> <r5> <p7> <r7> <thr5> <thr7> <buf> <tol> [rejected]
#                               <tag> is usage (usageStatus ok), lastgood (cswap's
#                               lastGoodUsage, no hint applied) or none (no active
#                               account, or nothing to show as in `usage none`
#                               above; then <key> is - and the four numbers 0).
#                               <key> is as in the usage line, - when unknown.
#                               The pcts are raised by a matching hint exactly as
#                               in the decision. A window whose reset is already
#                               past reads 0 (its reset epoch stays). The resets
#                               are epochs, 0 without resetsAt. The last four are
#                               this file's own thresholds, buffer and hint
#                               tolerance, so callers never keep a copy. The
#                               word `rejected` follows only while usage.rejected
#                               (above) still holds; on a lastgood line only with
#                               a resetsAt.
#   error:<reason>              cswap failed or its output is unusable
#
# With the single argument `accounts` (used by __switch_to to confirm that a
# switch took effect, and by the compact flow's budget) nothing of the above is
# printed. Instead one line per cswap account, sorted by number, each ending in a newline (nothing at all when cswap lists
# none):
#   <num> <key> <active 0|1> <usable 0|1> <p5> <r5> <p7> <r7> <mult5> <mult7>
#                               <key> as above. <usable> is 1 only for an ok,
#                               not disabled account whose plan has not expired
#                               and that the decision's own "usable" rule passes
#                               (the same filter the decision applies to
#                               alternates).
#                               The pcts and resets are as in
#                               `current`, from usage when usageStatus is ok,
#                               else from lastGoodUsage, else 0. <mult5>/<mult7>
#                               are the plan's capacity relative to a Pro
#                               seat, or - when unknown. They come from the
#                               oauthAccount tiers in cswap's first config file
#                               for that number (<config dir>/.claude-config-
#                               <num>-*), first seatTier, then userRateLimitTier,
#                               then organizationRateLimitTier:
#                                 seat team_standard   1.25 1.25   team_tier_1  6.25 6.25
#                                      (the 7-day figures are estimates)
#                                 (any other seat tier is read past, on to the user tier)
#                                 user default_claude_max_5x 5 5   ..._max_20x 20 20
#                                 org  default_claude_ai 1 1   ..._max_5x 5 5   ..._max_20x 20 20
#                                 anything else - -, also a missing/unreadable file
#   error:<reason>              cswap failed or its output is unusable (one line)
#
# --emails (with --with-usage, used by statusline.sh to name the accounts whose
# switch failed) adds the lines of `emails` below after the usage line, from the
# same `cswap list`, newline separated and without a trailing one.
#
# With the single argument `emails` (used by smart-compact) nothing of the above
# is printed. Instead
# one line per cswap account that has an email, sorted by number, each ending in
# a newline:
#   <num> <email>
#   error:<reason>              cswap failed or its output is unusable (one line)
#
# With the single argument `planned` (used by the compact flow, after /compact and
# while it waits, to decide whether to move to a clearly better account)
# nothing of the above is printed. Instead exactly one line, ending in a newline:
#   switch <num>                <num> is the best candidate and its score is at
#                               least PLANNED_SWITCH_MIN_GAIN x the active account's
#   stay                        anything else, including every case where the
#                               active account's score is unknown: no active
#                               account, its usageStatus not ok, its score null, or
#                               neither of its plan multipliers known (the fallback
#                               of 1 for an unknown multiplier would underrate it
#                               and tip the answer toward switching)
#   error:<reason>              cswap failed or its output is unusable
# The score is the one the decision ranks by. A candidate is an account the
# decision would consider (ok, not disabled, plan not expired) that is not the
# active one and is usable, whose number is an integer (a numberless account is
# never a switch target), whose usageAgeSeconds is a number of at most
# PLANNED_SWITCH_MAX_AGE_SEC, and whose score is known. The first by (highest score,
# lowest number) is the only one compared: if it does not pass, none behind it
# does. The active account need not be usable: only the scores are compared.
# The comparison against the bar allows PLANNED_SWITCH_EPSILON of float noise, so
# a candidate that is exactly 1.2x ahead in decimal (28 -> 33.6) is not missed.
#
# --with-usage may be followed by --stdin-resets <r5> <r7>: Claude Code's own
# resets_at (epoch seconds) for the 5-hour and 7-day windows. Anything that is
# not all digits counts as 0. Without it <m5> and <m7> are 0.
#
# An active account whose usageStatus isn't ok has no usage from cswap, so the
# decision rebuilds one from what is left, the first source that has a window
# with a reset time winning: its hint file (a window whose reset is 0 is not
# data; the hint must not be older than cswap's lastGoodUsage reading, and counts
# whatever its age without lastGoodAgeSeconds), then cswap's lastGoodUsage
# (needs lastGoodAgeSeconds; only windows with a resetsAt that, plus the buffer,
# has not passed). A window without a reset never expires, so it is not data.
# The windows that remain are judged like an ok account's, no hint applied.
#
# A window is "exhausted" while pct >= its own threshold (the 5-hour and 7-day
# windows have separate ones below) and the clock is
# before resetsAt + RATE_LIMIT_RESUME_BUFFER_SEC. cswap polls exhausted
# accounts only about every ten minutes, so right after a reset it can still
# report the old pct with a resetsAt already in the past ("reset in 0m"). The
# buffer keeps that stale data from being trusted for a bit longer, and once
# it has run out the window counts as cleared whatever the stale pct says.
set -u

with_usage=0
current=0
accounts=0
planned=0
emails=0
with_emails=0
stdin_r5=0
stdin_r7=0
# --exclude <list> may sit anywhere after the mode: take it out of the argument
# list first, then parse what is left as before. excl_list is the validated
# numbers, comma separated ("2,3", empty for none); a part that isn't all digits
# (at most 15, so jq numbers stay exact) is dropped, and 10# drops leading zeros.
excl_list=""
args=()
while [ "$#" -gt 0 ]; do
  if [ "$1" = "--exclude" ]; then
    if [ "$#" -ge 2 ]; then
      IFS=, read -r -a excl_parts <<< "$2"
      for excl_part in ${excl_parts[@]+"${excl_parts[@]}"}; do
        [[ "$excl_part" =~ ^[0-9]{1,15}$ ]] && excl_list="${excl_list:+$excl_list,}$((10#$excl_part))"
      done
      shift
    fi
  elif [ "$1" = "--emails" ]; then
    with_emails=1
  else
    args+=("$1")
  fi
  shift
done
set -- ${args[@]+"${args[@]}"}
if [ "${1:-}" = "current" ]; then
  current=1
elif [ "${1:-}" = "accounts" ]; then
  accounts=1
elif [ "${1:-}" = "planned" ]; then
  planned=1
elif [ "${1:-}" = "emails" ]; then
  emails=1
elif [ "${1:-}" = "--with-usage" ]; then
  with_usage=1
  if [ "${2:-}" = "--stdin-resets" ]; then
    # digits only (at most 15, so jq numbers stay exact), else 0; 10# drops leading zeros
    [[ "${3:-}" =~ ^[0-9]{1,15}$ ]] && stdin_r5=$((10#$3))
    [[ "${4:-}" =~ ^[0-9]{1,15}$ ]] && stdin_r7=$((10#$4))
  fi
fi

# Prints the answer ($1), plus the usage line ($2, default "usage none") in
# --with-usage mode. Every exit goes through here so no path forgets line 2.
# In `current`, `accounts`, `emails` and `planned` mode the line gets a trailing newline.
emit() {
  if [ "$current" = 1 ] || [ "$accounts" = 1 ] || [ "$emails" = 1 ] || [ "$planned" = 1 ]; then printf '%s\n' "$1"; return; fi
  printf '%s' "$1"
  if [ "$with_usage" = 1 ]; then printf '\n%s' "${2:-usage none}"; fi
}

# A rate-limit window at or above its percentage counts as "exhausted".
RATE_LIMIT_GATE_PCT_5H=95
RATE_LIMIT_GATE_PCT_7D=98

# Extra seconds to treat a window as exhausted after its resetsAt, so we don't
# resume the instant the reset lands (usage data may lag behind the reset).
RATE_LIMIT_RESUME_BUFFER_SEC=120

# When every account is exhausted and none has a known reset, the decision is
# "wait <now + this> 0": the gate asks again after this many seconds instead of
# letting the turn through or sleeping for an unknown time.
RATE_LIMIT_UNKNOWN_RESET_RECHECK_SEC=300

# Claude Code's resets_at and cswap's resetsAt count as the same window when
# they differ by at most this many seconds (cswap's carries fractions, and it
# is unknown whether Claude Code rounds or truncates).
RATE_LIMIT_HINT_TOLERANCE_SEC=3

# `planned` only trusts a candidate whose usage cswap fetched at most this long
# ago. 660 is cswap 1.4.0's poll policy for an idle spare account (at most 600 s
# between fetches, plus its +-10% random jitter). If cswap changes that schedule,
# change this too.
PLANNED_SWITCH_MAX_AGE_SEC=660

# `planned` switches only when the best candidate's score is at least this many
# times the active account's.
PLANNED_SWITCH_MIN_GAIN=1.2
# Absolute slack on the comparison against that bar: 28 x 1.2 is
# 33.599999999999994 in floating point, which would miss a candidate at exactly
# 33.6. Scores are percentages with at most a few decimals, so 1e-9 never lets a
# real shortfall through. Keep the jq and python paths on the same value.
PLANNED_SWITCH_EPSILON=1e-9

# `cswap list --json` is cut off after this long, then killed this much later if
# it ignored the TERM. HWAP_CSWAP_LIST_* are only test seams.
CSWAP_LIST_TIMEOUT_SEC="${HWAP_CSWAP_LIST_TIMEOUT_SEC:-30}"
CSWAP_LIST_KILL_AFTER_SEC="${HWAP_CSWAP_LIST_KILL_AFTER_SEC:-5}"

cswap=""
if command -v cswap >/dev/null 2>&1; then cswap=cswap
elif [ -x "$HOME/.local/bin/cswap" ]; then cswap="$HOME/.local/bin/cswap"
fi
[ -n "$cswap" ] || { emit 'error:cswap_not_found'; exit 0; }
# The probe follows __run_cswap in common-helpers.sh (this script doesn't source
# it): -k makes timeout send KILL when cswap ignores TERM, or timeout would wait
# on it forever; an old timeout without -k (some busybox) gets the plain form,
# and without timeout cswap just runs.
list_rc=0
list_has_timeout=0
if command -v timeout >/dev/null 2>&1; then
  list_has_timeout=1
  if timeout -k 1 1 true >/dev/null 2>&1; then
    list_has_kill=1
    json="$(timeout -k "$CSWAP_LIST_KILL_AFTER_SEC" "$CSWAP_LIST_TIMEOUT_SEC" "$cswap" list --json </dev/null 2>/dev/null)" || list_rc=$?
  else
    list_has_kill=0
    json="$(timeout "$CSWAP_LIST_TIMEOUT_SEC" "$cswap" list --json </dev/null 2>/dev/null)" || list_rc=$?
  fi
else
  list_has_kill=0
  json="$("$cswap" list --json </dev/null 2>/dev/null)" || list_rc=$?
fi
if [ "$list_rc" -ne 0 ]; then
  # 124: timeout's own code after TERM; 137: GNU timeout -k after it had to KILL;
  # 143: BusyBox timeout, which kills the command in place and exits with the
  # signal's status (only under timeout: a bare cswap killed by TERM is a failure).
  if [ "$list_rc" -eq 124 ] || { [ "$list_has_kill" -eq 1 ] && [ "$list_rc" -eq 137 ]; } \
     || { [ "$list_has_timeout" -eq 1 ] && [ "$list_rc" -eq 143 ]; }; then
    emit 'error:cswap_timeout'
  else
    emit 'error:cswap_list_failed'
  fi
  exit 0
fi
now="$(date +%s)"

# Hint files: statusline.sh writes Claude Code's own numbers for the account in
# use to <hint dir>/usage-<key> (see "usage" above for <key>) while a session is
# mid-turn, as "<pct5> <resets5> <pct7> <resets7>". They are collected into
# {"<key>": [pct5, resets5, pct7, resets7, mtime], ...}; a file that is missing,
# unreadable, vanishes meanwhile or isn't exactly that shape is skipped, which
# means "no hint". The file's mtime goes along as a fifth number: statusline.sh
# rewrites the file only when the numbers change, so it is when Claude Code's
# reading last changed. A hint exists to cover cswap's lag, so it counts only
# while that is not before cswap's last fetch (now - usageAgeSeconds, 1 s of
# slack for the truncated mtime). Else cswap knows better: a reset coupon, say,
# zeroes the usage inside the same window, so the reset still matches and the
# old high pct, which never lowers, would keep the gate shut until the window
# rolls over. The --with-usage line hands the same numbers to an idle screen.
# HWAP_HINT_DIR is only a test seam.
hint_dir="${HWAP_HINT_DIR:-/tmp/claude-$UID}"
hints_json='{}'
if [ -d "$hint_dir" ]; then
  hint_sep=""
  hints_body=""
  for hint_file in "$hint_dir"/usage-*; do
    [ -f "$hint_file" ] || continue
    hint_key="${hint_file##*/usage-}"
    [[ "$hint_key" =~ ^[A-Za-z0-9._@+-]+$ ]] || continue
    hint_content="$(cat "$hint_file" 2>/dev/null)" || continue
    [[ "$hint_content" =~ ^(0|[1-9][0-9]*)(\.[0-9]+)?\ [0-9]{1,15}\ (0|[1-9][0-9]*)(\.[0-9]+)?\ [0-9]{1,15}$ ]] || continue
    read -r hint_p5 hint_r5 hint_p7 hint_r7 <<< "$hint_content"
    hint_mtime="$(date -r "$hint_file" +%s 2>/dev/null)" || continue
    [[ "$hint_mtime" =~ ^[0-9]{1,15}$ ]] || continue
    hints_body="$hints_body$hint_sep\"$hint_key\":[$hint_p5,$((10#$hint_r5)),$hint_p7,$((10#$hint_r7)),$hint_mtime]"
    hint_sep=","
  done
  hints_json="{$hints_body}"
fi

# jq: the hint file key of an account (same rule as the Python key() below).
JQ_KEY_DEFS='
  def clean: gsub("[^A-Za-z0-9._@+-]"; "_");
  def key($a):
    if ($a.email // "") == "" then "-"
    else "\($a.email | clean)-\(if ($a.organizationUuid // "") == "" then "personal" else ($a.organizationUuid | clean) end)" end;
'

# jq: the epoch of a resetsAt string, the same grammar as the Python ts() (keep in
# sync): YYYY-MM-DDTHH:MM:SS, an optional fraction (dropped), then nothing or Z (UTC)
# or +-HH:MM (the sign covers hours and minutes). Anything else is an error, so the
# caller's answer becomes error:cswap_output_unparsable: a string outside the grammar,
# a date-time that does not exist on the calendar (Feb 31, second 60, hour 24), or a
# date-time part (before the offset, read as UTC) earlier than 1970-01-01T00:00:00.
# Used by every jq script that reads a resetsAt, including the --with-usage line.
JQ_TS_DEFS='
  def ts:
    (capture("\\A(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\\.[0-9]+)?(?:Z|(?<sg>[+-])(?<oh>[0-9]{2}):(?<om>[0-9]{2}))?\\z") // error("resetsAt is not in the accepted format")) as $m
    | ($m.d + "Z") as $z
    # The floor: zero-padded text, so the string comparison is the time comparison.
    # It also keeps the round trip below on 4-digit years and non-negative epochs
    # (todate does not zero-pad years before 1000, fromdateiso8601 rejects some
    # negative epochs).
    | (if $m.d < "1970-01-01T00:00:00" then error("resetsAt is before 1970") else . end)
    # fromdateiso8601 normalizes a date that does not exist (Feb 31, second 60), where
    # the Python side raises: read the epoch back, a date that moved is unparsable.
    | ($z | fromdateiso8601) as $e
    | (if ($e | todate) == $z then $e else error("resetsAt is not a real time") end)
      - (if $m.sg == null then 0 else (if $m.sg == "-" then -1 else 1 end) * (($m.oh | tonumber) * 3600 + ($m.om | tonumber) * 60) end);
'

# jq: key(), the reset epoch of a window, the cswap pct raised by a hint, the
# "exhausted"/"usable" rule, plan_expired/eligible, rebuilt (the usage of a not ok
# account) and the plan multipliers and score. Shared by the decision, `current`,
# `accounts` and `planned`, so each rule exists once. Needs $hints $tol $now $thr5
# $thr7 $buf; mults and score take the tiers object ($tiers below).
JQ_PCT_DEFS="$JQ_KEY_DEFS$JQ_TS_DEFS"'
  # A resetsAt is an ISO string from cswap ("" means no reset, like null), or an
  # epoch number from rebuilt below.
  def rst($k): (.usage // {})[$k].resetsAt | if . == null or . == "" then null elif type == "number" then . else ts end;
  # The hint file pct for a window, null unless the account is ok, the hint reset
  # time is the same window (within the tolerance) and the hint is not older than
  # the cswap reading itself.
  def hinted($k):
    if .usageStatus == "ok" and ($hints[key(.)] != null) then
      $hints[key(.)] as $h
      | (if $k == "fiveHour" then [$h[0], $h[1]] else [$h[2], $h[3]] end) as [$hp, $hr]
      | rst($k) as $cr
      | if $hr != 0 and $cr != null and $cr != 0 and (($hr - $cr) | fabs) <= $tol
           and ($h[4] + 1 >= $now - (.usageAgeSeconds // 0)) then $hp else null end
    else null end;
  # The cswap pct, raised by that hint. Never lowers.
  def pct($k):
    ((.usage // {})[$k].pct // 0) as $c
    | hinted($k) as $hp
    | if $hp == null then $c else ([$c, $hp] | max) end;
  # A window whose reset is already past reads 0, whatever the pct says.
  def finp($k): rst($k) as $r | if $r != null and $r < $now then 0 else pct($k) end;
  def fin($k): "\(finp($k)) \(rst($k) // 0)";
  def thr($k): if $k == "fiveHour" then $thr5 else $thr7 end;
  def exhausted($k): pct($k) >= thr($k) and (rst($k) == null or rst($k) + $buf > $now);
  # usage.rejected (see the header). Keep in sync with the Python rej()/refused().
  def rej: (.usage // {}).rejected | if type == "object" then . else null end;
  def rej_rst: rej | .resetsAt | if . == null or . == "" then null elif type == "number" then floor else ts end;
  def refused: rej != null and (rej_rst == null or rej_rst + $buf > $now);
  def refused_until: refused and rej_rst != null;
  def usable: (exhausted("fiveHour") | not) and (exhausted("sevenDay") | not) and (refused | not);
  # A missing plan, or one that does not say expired: true, is not expired.
  def plan_expired: (try .plan.expired catch null) == true;
  # An account the decision and `planned` may move to or wait for, and that
  # `accounts` may call usable.
  def eligible: .usageStatus == "ok" and .disabled != true and (plan_expired | not);
  # The usage of an account whose usageStatus is not ok, rebuilt from what is left
  # of it (see the header): the account with .usage set to the windows that carry a
  # reset time and .usageStatus "rebuilt" (so pct() applies no hint), or null when
  # no source has one. The last good windows are read only when the hint gave
  # nothing, so an unparsable window resetsAt there is never looked at while a
  # hint is usable (lastGoodUsage.rejected is always read). Keep in sync with the
  # Python rebuilt().
  def rebuilt:
    . as $a
    | $hints[key($a)] as $h
    | (if $h != null and ($a.lastGoodAgeSeconds == null or $h[4] + 1 >= $now - $a.lastGoodAgeSeconds)
       then [ (["fiveHour", $h[0], $h[1]], ["sevenDay", $h[2], $h[3]]) as [$k, $p, $r]
              | select($r != 0) | {($k): {pct: $p, resetsAt: $r}} ] | add
       else null end) as $fh
    | (if $fh != null then null
       elif ($a.lastGoodUsage | type) == "object" and $a.lastGoodUsage != {} and $a.lastGoodAgeSeconds != null
       then $a.lastGoodUsage as $u
            | ($a | .usage = $u) as $t
            | [ ("fiveHour", "sevenDay") as $k
                | select(($u[$k] | type) == "object")
                | select($t | rst($k) | . != null and . + $buf > $now)
                | {($k): $u[$k]} ] | add
       else null end) as $lg
    | (if ($a.lastGoodUsage | type) == "object" then $a.lastGoodUsage.rejected else null end) as $lr
    | (if ($a | .usage = {rejected: $lr} | refused_until) then {rejected: $lr} else null end) as $rj
    | (($fh // $lg) + $rj) as $u
    | if $u == null then null else $a | .usage = $u | .usageStatus = "rebuilt" end;
  # The plan capacity of the 5-hour and 7-day windows relative to a Pro seat, null
  # where unknown. $tiers is {"<num>": {"s": seatTier, "u": userRateLimitTier,
  # "o": organizationRateLimitTier}}; keep in sync with the Python mults().
  def mults($tiers):
    $tiers[.number | tostring] as $t
    | if $t.s == "team_standard" then [1.25, 1.25]
      elif $t.s == "team_tier_1" then [6.25, 6.25]
      elif $t.u == "default_claude_max_5x" then [5, 5]
      elif $t.u == "default_claude_max_20x" then [20, 20]
      elif $t.o == "default_claude_ai" then [1, 1]
      elif $t.o == "default_claude_max_5x" then [5, 5]
      elif $t.o == "default_claude_max_20x" then [20, 20]
      else [null, null] end;
  # The room left: the smaller (100 - pct after reset) x multiplier of the windows
  # the account has. A window with an unknown multiplier borrows the one of the
  # other window, then 1. A window that is absent (Ultra has no 5-hour one) does not
  # constrain; a window present without a pct, or no window at all, is null
  # (unknown), unless the reset of that window has passed: then the pct does not
  # matter and it reads 0 like any reset window. A pct over 100 or negative is not
  # clamped: only usable accounts (pct below the gate threshold) are ranked.
  # Keep in sync with the Python score().
  def score($tiers):
    mults($tiers) as $m
    | ($m[0] // $m[1] // 1) as $m5 | ($m[1] // $m[0] // 1) as $m7
    | [ (["fiveHour", $m5], ["sevenDay", $m7]) as [$k, $mm]
        | select(((.usage // {})[$k] | type) == "object")
        | if .usage[$k].pct == null and (rst($k) == null or rst($k) >= $now) then null else (100 - finp($k)) * $mm end ]
    | if length == 0 or any(. == null) then null else min end;
'

# Python: the epoch of a resetsAt string, the same grammar as the jq ts() above
# (keep in sync). An error here (a string outside the grammar, a date-time that
# does not exist on the calendar, a date-time part earlier than 1970-01-01T00:00:00,
# or a value that isn't a string) makes the script exit non-zero, so the caller's
# answer becomes error:cswap_output_unparsable. Prepended to the scripts that read a resetsAt,
# including the --with-usage line.
read -r -d '' PY_TS <<'PYEOF' || true
import re
from datetime import datetime, timezone

_TS_RE = re.compile(r'([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\.[0-9]+)?(?:Z|([+-])([0-9]{2}):([0-9]{2}))?')

def ts(s):
    m = _TS_RE.fullmatch(s)
    if m is None:
        raise ValueError('resetsAt is not in the accepted format')
    # The floor, on the date-time part before the offset (zero-padded text, so the
    # string comparison is the time comparison); same rule as the jq ts().
    if m.group(1) < '1970-01-01T00:00:00':
        raise ValueError('resetsAt is before 1970')
    d = datetime.fromisoformat(m.group(1))
    # Python 3.14+ reads T24:00:00 as the next midnight: the date-time must read
    # back as written, like the jq round trip.
    if d.isoformat() != m.group(1):
        raise ValueError('resetsAt is not a real time')
    off = 0 if m.group(2) is None else (-1 if m.group(2) == '-' else 1) * (int(m.group(3)) * 3600 + int(m.group(4)) * 60)
    return int(d.replace(tzinfo=timezone.utc).timestamp()) - off
PYEOF

# Python: the same shared definitions (key, reset epoch, hinted pct, exhausted,
# usable, plan_expired/eligible, rebuilt, cfgs/tiers/mults/score), prepended to the
# decision, `current`, `accounts` and `planned` scripts.
read -r -d '' PY_COMMON <<'PYEOF' || true
import json, os, re

tol = int(os.environ['HWAP_TOL'])
hints = json.loads(os.environ['HWAP_HINTS'])
now = int(os.environ['HWAP_NOW'])
thr = {'fiveHour': float(os.environ['HWAP_THR_5H']), 'sevenDay': float(os.environ['HWAP_THR_7D'])}
buf = int(os.environ['HWAP_BUF'])

# "<num> <config file>" lines, empty outside the decision, `accounts` and `planned` modes.
cfgs = {}
for ln in os.environ.get('HWAP_CFGS', '').split('\n'):
    if ln:
        n, f = ln.split(' ', 1)
        cfgs[n] = f

# The accounts a caller asked not to be switched to (--exclude), as numbers.
# Compared with ==, not hashed, so an odd "number" (a list, a bool) never raises
# and never matches: same as the jq side.
excl = [int(x) for x in os.environ.get('HWAP_EXCLUDE', '').split(',') if x]

def excluded(a):
    n = a.get('number')
    return isinstance(n, (int, float)) and not isinstance(n, bool) and n in excl

def clean(x):
    return re.sub(r'[^A-Za-z0-9._@+-]', '_', x)

# Same rule as the jq key(): keep in sync.
def key(a):
    if not a.get('email'):
        return '-'
    return '%s-%s' % (clean(a['email']), clean(a['organizationUuid']) if a.get('organizationUuid') else 'personal')

def win(a, k):
    return (a.get('usage') or {}).get(k) or {}

# A resetsAt is an ISO string from cswap ("" means no reset, like None), or an
# epoch number from rebuilt() below.
def rst(a, k):
    r = win(a, k).get('resetsAt')
    if type(r) in (int, float):
        return r
    return None if r is None or r == '' else ts(r)

# The hint file's pct for a window, None unless the account is ok, the hint's
# reset time is the same window's (within the tolerance) and the hint is not
# older than cswap's own reading. Same rule as the jq hinted(): keep in sync.
def hinted(a, k):
    h = hints.get(key(a)) if a.get('usageStatus') == 'ok' else None
    if h is None:
        return None
    hp, hr = (h[0], h[1]) if k == 'fiveHour' else (h[2], h[3])
    cr = rst(a, k)
    if hr != 0 and cr and abs(hr - cr) <= tol and h[4] + 1 >= now - (a.get('usageAgeSeconds') or 0):
        return hp
    return None

# cswap's pct, raised by that hint. Never lowers.
def pct(a, k):
    c = win(a, k).get('pct') or 0
    hp = hinted(a, k)
    return c if hp is None else max(c, hp)

# A window whose reset is already past reads 0, whatever the pct says.
def finp(a, k):
    r = rst(a, k)
    return 0 if r is not None and r < now else pct(a, k)

def fin(a, k):
    return '%s %d' % (finp(a, k), rst(a, k) or 0)

def exhausted(a, k):
    if pct(a, k) < thr[k]:
        return False
    r = rst(a, k)
    return r is None or r + buf > now

# usage.rejected (see the header). Same rule as the jq rej()/refused(): keep in sync.
def rej(a):
    r = (a.get('usage') or {}).get('rejected')
    return r if isinstance(r, dict) else None

def rej_rst(a):
    r = rej(a).get('resetsAt')
    if type(r) in (int, float):
        return int(r)
    return None if r is None or r == '' else ts(r)

def refused(a):
    if rej(a) is None:
        return False
    r = rej_rst(a)
    return r is None or r + buf > now

def refused_until(a):
    return refused(a) and rej_rst(a) is not None

def usable(a):
    return not exhausted(a, 'fiveHour') and not exhausted(a, 'sevenDay') and not refused(a)

# A missing plan, or one that does not say expired: true, is not expired.
def plan_expired(a):
    p = a.get('plan')
    return isinstance(p, dict) and p.get('expired') is True

# An account the decision and `planned` may move to or wait for, and that
# `accounts` may call usable.
def eligible(a):
    return a.get('usageStatus') == 'ok' and a.get('disabled') is not True and not plan_expired(a)

# The usage of an account whose usageStatus is not ok, rebuilt from what is left
# of it (see the header): the account with usage set to the windows that carry a
# reset time and usageStatus 'rebuilt' (so pct() applies no hint), or None when no
# source has one. Same rule as the jq rebuilt(): keep in sync.
def rebuilt(a):
    h = hints.get(key(a))
    age = a.get('lastGoodAgeSeconds')
    u = None
    if h is not None and (age is None or h[4] + 1 >= now - age):
        u = {k: {'pct': p, 'resetsAt': r} for k, p, r in (('fiveHour', h[0], h[1]), ('sevenDay', h[2], h[3])) if r != 0} or None
    if u is None:
        lg = a.get('lastGoodUsage')
        if isinstance(lg, dict) and lg and age is not None:
            t = dict(a, usage=lg)
            u = {k: lg[k] for k in ('fiveHour', 'sevenDay')
                 if isinstance(lg.get(k), dict) and rst(t, k) is not None and rst(t, k) + buf > now} or None
    lg = a.get('lastGoodUsage')
    if isinstance(lg, dict) and refused_until(dict(a, usage=lg)):
        u = dict(u or {}, rejected=lg['rejected'])
    return None if u is None else dict(a, usage=u, usageStatus='rebuilt')

def tiers(num):
    f = cfgs.get(str(num))
    if f is None:
        return {}
    try:
        with open(f) as fh:
            o = json.load(fh).get('oauthAccount') or {}
        return {'s': o.get('seatTier'), 'u': o.get('userRateLimitTier'), 'o': o.get('organizationRateLimitTier')}
    except (OSError, ValueError, AttributeError):
        return {}

# The plan capacity of the 5-hour and 7-day windows relative to a Pro seat, None
# where unknown. Same table as the jq mults(): keep in sync.
def mults(a):
    t = tiers(a.get('number'))
    s, u, o = t.get('s'), t.get('u'), t.get('o')
    if s in ('team_standard', 'team_tier_1'):
        return {'team_standard': (1.25, 1.25), 'team_tier_1': (6.25, 6.25)}[s]
    if u in ('default_claude_max_5x', 'default_claude_max_20x'):
        return {'default_claude_max_5x': (5, 5), 'default_claude_max_20x': (20, 20)}[u]
    return {'default_claude_ai': (1, 1), 'default_claude_max_5x': (5, 5), 'default_claude_max_20x': (20, 20)}.get(o, (None, None))

# The room left: the smaller (100 - pct after reset) x multiplier of the windows
# the account has. A window with an unknown multiplier borrows the one of the
# other window, then 1. A window that is absent (Ultra has no 5-hour one) does not
# constrain; a window present without a pct, or no window at all, is None
# (unknown), unless the reset of that window has passed: then the pct does not
# matter and it reads 0 like any reset window. A pct over 100 or negative is not
# clamped: only usable accounts (pct below the gate threshold) are ranked.
# Same rule as the jq score(): keep in sync.
def score(a):
    m5, m7 = mults(a)
    mm = {'fiveHour': m5 if m5 is not None else m7 if m7 is not None else 1,
          'sevenDay': m7 if m7 is not None else m5 if m5 is not None else 1}
    vals = []
    for k in ('fiveHour', 'sevenDay'):
        w = (a.get('usage') or {}).get(k)
        if not isinstance(w, dict):
            continue
        r = rst(a, k)
        if w.get('pct') is None and (r is None or r >= now):
            return None
        vals.append((100 - finp(a, k)) * mm[k])
    return min(vals) if vals else None
PYEOF
PY_COMMON="$PY_TS"$'\n'"$PY_COMMON"

# Without jq a Python 3 interpreter is needed, for every mode.
py=""
if ! command -v jq >/dev/null 2>&1; then
  if command -v python3 >/dev/null 2>&1; then py=python3
  elif command -v python >/dev/null 2>&1 && python -c 'import sys; sys.exit(sys.version_info[0] < 3)' 2>/dev/null; then py=python
  fi
  [ -n "$py" ] || { emit 'error:no_json_parser'; exit 0; }
fi

# The "<num> <email>" lines of $json, nothing when no account has an email.
email_lines() {
  if [ -z "$py" ]; then
    printf '%s' "$json" | jq -r '
      (.accounts // []) | sort_by(.number)[] | select((.email // "") != "") | "\(.number) \(.email)"
    ' 2>/dev/null
  else
    printf '%s' "$json" | "$py" -c '
import json, sys
for a in sorted(json.load(sys.stdin).get("accounts") or [], key=lambda x: x.get("number", 0)):
    if a.get("email"):
        print("%s %s" % (a.get("number"), a["email"]))
' 2>/dev/null
  fi
}

if [ "$emails" = 1 ]; then
  [ -n "$json" ] || { emit 'error:cswap_output_unparsable'; exit 0; }
  em="$(email_lines)" || { emit 'error:cswap_output_unparsable'; exit 0; }
  [ -z "$em" ] || emit "$em"
  exit 0
fi

if [ "$current" = 1 ]; then
  cur=""
  if [ -z "$py" ]; then
    cur="$(printf '%s' "$json" | jq -r \
      --argjson hints "$hints_json" --argjson tol "$RATE_LIMIT_HINT_TOLERANCE_SEC" --argjson now "$now" \
      --argjson thr5 "$RATE_LIMIT_GATE_PCT_5H" --argjson thr7 "$RATE_LIMIT_GATE_PCT_7D" --argjson buf "$RATE_LIMIT_RESUME_BUFFER_SEC" '
      '"$JQ_PCT_DEFS"'
      # (a second line, `rejected`, marks a standing refusal; the shell moves it behind the thresholds)
      def line($tag; $a): "\($tag) \(key($a)) \($a | fin("fiveHour")) \($a | fin("sevenDay"))";
      ((.accounts // []) | map(select(.active == true)) | .[0]) as $a
      | if $a == null then "none - 0 0 0 0"
        elif $a.usageStatus == "ok" then
          if $a.usage == null or $a.usage == {} or $a.usageAgeSeconds == null then "none - 0 0 0 0"
          else line("usage"; $a), ($a | if refused then "rejected" else empty end) end
        elif ($a.lastGoodUsage | type) == "object" and $a.lastGoodUsage != {} and $a.lastGoodAgeSeconds != null
        then ($a | .usage = .lastGoodUsage | .usageStatus = "lastgood")
             | line("lastgood"; .), (if refused_until then "rejected" else empty end)
        else "none - 0 0 0 0" end
    ' 2>/dev/null)" || cur=""
  else
    cur="$({ printf '%s\n' "$PY_COMMON"; cat <<'PYEOF'
d = json.loads(os.environ['HWAP_JSON'])

def line(tag, a):
    return '%s %s %s %s' % (tag, key(a), fin(a, 'fiveHour'), fin(a, 'sevenDay'))

a = next((x for x in (d.get('accounts') or []) if x.get('active') is True), None)
if a is None:
    print('none - 0 0 0 0')
elif a.get('usageStatus') == 'ok':
    if not a.get('usage') or a.get('usageAgeSeconds') is None:
        print('none - 0 0 0 0')
    else:
        print(line('usage', a))
        if refused(a):
            print('rejected')
elif isinstance(a.get('lastGoodUsage'), dict) and a['lastGoodUsage'] and a.get('lastGoodAgeSeconds') is not None:
    a = dict(a, usage=a['lastGoodUsage'], usageStatus='lastgood')
    print(line('lastgood', a))
    if refused_until(a):
        print('rejected')
else:
    print('none - 0 0 0 0')
PYEOF
    } | HWAP_JSON="$json" HWAP_HINTS="$hints_json" HWAP_TOL="$RATE_LIMIT_HINT_TOLERANCE_SEC" HWAP_NOW="$now" \
      HWAP_THR_5H="$RATE_LIMIT_GATE_PCT_5H" HWAP_THR_7D="$RATE_LIMIT_GATE_PCT_7D" HWAP_BUF="$RATE_LIMIT_RESUME_BUFFER_SEC" "$py" - 2>/dev/null)" || cur=""
  fi
  [ -n "$cur" ] || { emit 'error:cswap_output_unparsable'; exit 0; }
  mark=""
  case "$cur" in *$'\n'rejected) mark=" rejected"; cur="${cur%$'\n'rejected}" ;; esac
  emit "$cur $RATE_LIMIT_GATE_PCT_5H $RATE_LIMIT_GATE_PCT_7D $RATE_LIMIT_RESUME_BUFFER_SEC $RATE_LIMIT_HINT_TOLERANCE_SEC$mark"
  exit 0
fi

# cswap's config file of each account number (the first one in glob order), as
# "<num> <path>" lines, and with jq their plan tiers as JSON. They give the plan
# multipliers the decision, `accounts` and `planned` modes need (`current` does not).
# HWAP_CSWAP_CONFIG_DIR is only a test seam.
cfg_dir="${HWAP_CSWAP_CONFIG_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/claude-swap/configs}"
cfg_list=""
cfg_seen=" "
for cfg_file in "$cfg_dir"/.claude-config-*; do
  [ -f "$cfg_file" ] || continue
  [[ "${cfg_file##*/}" =~ ^\.claude-config-([0-9]+)- ]] || continue
  cfg_num=$((10#${BASH_REMATCH[1]}))
  case "$cfg_seen" in *" $cfg_num "*) continue ;; esac
  cfg_seen="$cfg_seen$cfg_num "
  cfg_list="$cfg_list$cfg_num $cfg_file"$'\n'
done
# {"<num>": {"s": seatTier, "u": userRateLimitTier, "o": organizationRateLimitTier}, ...}
tiers_json='{}'
if [ -z "$py" ]; then
  tiers_body=""
  tiers_sep=""
  while read -r cfg_num cfg_file; do
    [ -n "$cfg_num" ] || continue
    cfg_tiers="$(jq -c '(.oauthAccount // {}) | {s: .seatTier, u: .userRateLimitTier, o: .organizationRateLimitTier}' "$cfg_file" 2>/dev/null)" || cfg_tiers=""
    # empty (unreadable) or several lines (several JSON documents): tiers unknown, as in Python
    [ -n "$cfg_tiers" ] || continue
    [[ "$cfg_tiers" == *$'\n'* ]] && continue
    tiers_body="$tiers_body$tiers_sep\"$cfg_num\":$cfg_tiers"
    tiers_sep=","
  done <<< "$cfg_list"
  tiers_json="{$tiers_body}"
fi

if [ "$accounts" = 1 ]; then
  [ -n "$json" ] || { emit 'error:cswap_output_unparsable'; exit 0; }
  acc=""
  if [ -z "$py" ]; then
    acc="$(printf '%s' "$json" | jq -r \
      --argjson hints "$hints_json" --argjson tol "$RATE_LIMIT_HINT_TOLERANCE_SEC" --argjson now "$now" \
      --argjson thr5 "$RATE_LIMIT_GATE_PCT_5H" --argjson thr7 "$RATE_LIMIT_GATE_PCT_7D" --argjson buf "$RATE_LIMIT_RESUME_BUFFER_SEC" \
      --argjson tiers "$tiers_json" '
      '"$JQ_PCT_DEFS"'
      # The account as `current` reads its numbers: usage when ok, else lastGoodUsage, else none.
      def shown:
        if .usageStatus == "ok" then .
        elif (.lastGoodUsage | type) == "object" and .lastGoodUsage != {} and .lastGoodAgeSeconds != null
        then .usage = .lastGoodUsage | .usageStatus = "lastgood"
        else .usage = null end;
      (.accounts // []) | sort_by(.number)[]
      | (eligible and usable) as $u
      | "\(.number) \(key(.)) \(if .active == true then 1 else 0 end) \(if $u then 1 else 0 end) \(shown | "\(fin("fiveHour")) \(fin("sevenDay"))") \(mults($tiers) | map(if . == null then "-" else tostring end) | join(" "))"
    ' 2>/dev/null)" || { emit 'error:cswap_output_unparsable'; exit 0; }
  else
    acc="$({ printf '%s\n' "$PY_COMMON"; cat <<'PYEOF'
d = json.loads(os.environ['HWAP_JSON'])
# The account as `current` reads its numbers: usage when ok, else lastGoodUsage, else none.
def shown(a):
    if a.get('usageStatus') == 'ok':
        return a
    lg = a.get('lastGoodUsage')
    if isinstance(lg, dict) and lg and a.get('lastGoodAgeSeconds') is not None:
        return dict(a, usage=lg, usageStatus='lastgood')
    return dict(a, usage=None)

for a in sorted(d.get('accounts') or [], key=lambda x: x.get('number', 0)):
    u = eligible(a) and usable(a)
    s = shown(a)
    print('%s %s %d %d %s %s %s' % (a.get('number'), key(a), 1 if a.get('active') is True else 0, 1 if u else 0,
                                    fin(s, 'fiveHour'), fin(s, 'sevenDay'), ' '.join('-' if m is None else '%g' % m for m in mults(a))))
PYEOF
    } | HWAP_JSON="$json" HWAP_HINTS="$hints_json" HWAP_TOL="$RATE_LIMIT_HINT_TOLERANCE_SEC" HWAP_NOW="$now" HWAP_CFGS="$cfg_list" \
      HWAP_THR_5H="$RATE_LIMIT_GATE_PCT_5H" HWAP_THR_7D="$RATE_LIMIT_GATE_PCT_7D" HWAP_BUF="$RATE_LIMIT_RESUME_BUFFER_SEC" "$py" - 2>/dev/null)" || { emit 'error:cswap_output_unparsable'; exit 0; }
  fi
  [ -z "$acc" ] || emit "$acc"
  exit 0
fi

if [ "$planned" = 1 ]; then
  [ -n "$json" ] || { emit 'error:cswap_output_unparsable'; exit 0; }
  pl=""
  if [ -z "$py" ]; then
    pl="$(printf '%s' "$json" | jq -r \
      --argjson hints "$hints_json" --argjson tol "$RATE_LIMIT_HINT_TOLERANCE_SEC" --argjson now "$now" \
      --argjson thr5 "$RATE_LIMIT_GATE_PCT_5H" --argjson thr7 "$RATE_LIMIT_GATE_PCT_7D" --argjson buf "$RATE_LIMIT_RESUME_BUFFER_SEC" \
      --argjson maxage "$PLANNED_SWITCH_MAX_AGE_SEC" --argjson gain "$PLANNED_SWITCH_MIN_GAIN" --argjson eps "$PLANNED_SWITCH_EPSILON" \
      --argjson tiers "$tiers_json" --argjson excl "[$excl_list]" '
      '"$JQ_PCT_DEFS"'
      # The score of the active account, null (unknown) when it cannot be judged.
      def cur_score:
        if . == null or .usageStatus != "ok" then null
        elif refused then 0
        else mults($tiers) as $m | if $m[0] == null and $m[1] == null then null else score($tiers) end end;
      (.accounts // []) as $accts
      | ($accts | map(select(.active == true)) | .[0]) as $cur
      | ($cur | cur_score) as $cs
      | if $cs == null then "stay"
        else
          ($accts | map(select(eligible and .active != true and usable
                               and (.number as $n | any($excl[]; . == $n) | not)
                               and (.number | type) == "number" and .number == (.number | floor)
                               and (.usageAgeSeconds | type) == "number" and .usageAgeSeconds <= $maxage)
                        | {n: .number, s: score($tiers)})
                  | map(select(.s != null))
                  | sort_by([-.s, .n])) as $c
          | if ($c | length) > 0 and $c[0].s >= $cs * $gain - $eps then "switch \($c[0].n)" else "stay" end
        end
    ' 2>/dev/null)" || { emit 'error:cswap_output_unparsable'; exit 0; }
  else
    pl="$({ printf '%s\n' "$PY_COMMON"; cat <<'PYEOF'
d = json.loads(os.environ['HWAP_JSON'])
maxage = float(os.environ['HWAP_MAX_AGE'])
gain = float(os.environ['HWAP_MIN_GAIN'])
eps = float(os.environ['HWAP_EPS'])

# The active account's score, None (unknown) when it cannot be judged.
def cur_score(a):
    if a is None or a.get('usageStatus') != 'ok':
        return None
    if refused(a):
        return 0
    m5, m7 = mults(a)
    if m5 is None and m7 is None:
        return None
    return score(a)

accts = d.get('accounts') or []
cur = next((a for a in accts if a.get('active') is True), None)
cs = cur_score(cur)
if cs is None:
    print('stay')
else:
    cands = []
    for a in accts:
        age = a.get('usageAgeSeconds')
        num = a.get('number')
        if not (eligible(a) and a.get('active') is not True and usable(a) and not excluded(a)
                and isinstance(num, (int, float)) and not isinstance(num, bool) and num == int(num)
                and isinstance(age, (int, float)) and not isinstance(age, bool) and age <= maxage):
            continue
        s = score(a)
        if s is not None:
            cands.append((-s, int(num), s))
    cands.sort()
    if cands and cands[0][2] >= cs * gain - eps:
        print('switch %d' % cands[0][1])
    else:
        print('stay')
PYEOF
    } | HWAP_JSON="$json" HWAP_HINTS="$hints_json" HWAP_TOL="$RATE_LIMIT_HINT_TOLERANCE_SEC" HWAP_NOW="$now" HWAP_CFGS="$cfg_list" \
      HWAP_THR_5H="$RATE_LIMIT_GATE_PCT_5H" HWAP_THR_7D="$RATE_LIMIT_GATE_PCT_7D" HWAP_BUF="$RATE_LIMIT_RESUME_BUFFER_SEC" \
      HWAP_MAX_AGE="$PLANNED_SWITCH_MAX_AGE_SEC" HWAP_MIN_GAIN="$PLANNED_SWITCH_MIN_GAIN" HWAP_EPS="$PLANNED_SWITCH_EPSILON" HWAP_EXCLUDE="$excl_list" "$py" - 2>/dev/null)" || { emit 'error:cswap_output_unparsable'; exit 0; }
  fi
  [ -n "$pl" ] || { emit 'error:cswap_output_unparsable'; exit 0; }
  emit "$pl"
  exit 0
fi

out=""
if [ -z "$py" ]; then
  out="$(printf '%s' "$json" | jq -r \
    --argjson hints "$hints_json" --argjson tol "$RATE_LIMIT_HINT_TOLERANCE_SEC" \
    --argjson thr5 "$RATE_LIMIT_GATE_PCT_5H" --argjson thr7 "$RATE_LIMIT_GATE_PCT_7D" --argjson buf "$RATE_LIMIT_RESUME_BUFFER_SEC" --argjson now "$now" \
    --argjson recheck "$RATE_LIMIT_UNKNOWN_RESET_RECHECK_SEC" \
    --argjson tiers "$tiers_json" --argjson excl "[$excl_list]" '
    '"$JQ_PCT_DEFS"'
    # Epoch this account clears, or null when a window gives no resetsAt.
    def clears_at:
      ([ ("fiveHour", "sevenDay") as $k | select(exhausted($k)) | rst($k) ] + (if refused then [rej_rst] else [] end))
      | if length > 0 and all(. != null) then max + $buf else null end;
    (.accounts // []) as $accts
    | ($accts | map(select(.active == true)) | .[0]) as $found
    | (if $found != null and $found.usageStatus != "ok" then ($found | rebuilt) else $found end) as $active
    | ($accts | map(select(eligible))) as $ok
    | if $found == null and ($accts | length) > 0 then "unmanaged"
      # No accounts at all: nothing to gate on (the only way $found and $active are both null past this point).
      elif ($accts | length) == 0 then "ok"
      elif $found != null and $active == null then "ok"
      elif $active != null and ($active | usable) then "ok"
      else
        # An excluded account is no switch target but stays in $times below.
        ($ok | map(select(.active != true and usable and (.number as $n | any($excl[]; . == $n) | not)))
             | sort_by(score($tiers) as $s | [($s == null | if . then 1 else 0 end), (if $s == null then 0 else -$s end), .number])) as $alts
        | if ($alts | length) > 0 then "switch \($alts[0].number)"
          else
            ([ ($ok + ([$active] | map(select(. != null and (plan_expired | not)))))
               | unique_by(.number)[] | clears_at | select(. != null) ] ) as $times
            | if ($times | length) > 0 then ($times | min) as $r | "wait \($r) \($r - $buf)"
              else "wait \($now + $recheck) 0" end
          end
      end
  ' 2>/dev/null)" || out=""
else
  out="$({ printf '%s\n' "$PY_COMMON"; cat <<'PYEOF'
d = json.loads(os.environ['HWAP_JSON'])

def clears_at(a):
    times = [rst(a, k) for k in ('fiveHour', 'sevenDay') if exhausted(a, k)]
    if refused(a):
        times.append(rej_rst(a))
    if not times or any(t is None for t in times):
        return None
    return max(times) + buf

accts = d.get('accounts') or []
found = next((a for a in accts if a.get('active') is True), None)
active = rebuilt(found) if found is not None and found.get('usageStatus') != 'ok' else found
ok = [a for a in accts if eligible(a)]
recheck = int(os.environ['HWAP_RECHECK'])

if found is None and accts:
    print('unmanaged', end='')
elif not accts:
    # No accounts at all: nothing to gate on (the only way found and active are both None past this point).
    print('ok', end='')
elif found is not None and active is None:
    print('ok', end='')
elif active is not None and usable(active):
    print('ok', end='')
else:
    alts = sorted(
        # An excluded account is no switch target but stays in the pool below.
        (a for a in ok if a.get('active') is not True and usable(a) and not excluded(a)),
        key=lambda a: ((1, 0) if score(a) is None else (0, -score(a))) + (a.get('number', 0),),
    )
    if alts:
        print('switch %s' % alts[0].get('number'), end='')
    else:
        pool = list(ok)
        if active is not None and not plan_expired(active) and active not in pool:
            pool.append(active)
        times = [t for t in (clears_at(a) for a in pool) if t is not None]
        if times:
            r = min(times)
            print('wait %d %d' % (r, r - buf), end='')
        else:
            print('wait %d 0' % (now + recheck), end='')
PYEOF
  } | HWAP_JSON="$json" HWAP_HINTS="$hints_json" HWAP_TOL="$RATE_LIMIT_HINT_TOLERANCE_SEC" HWAP_THR_5H="$RATE_LIMIT_GATE_PCT_5H" HWAP_THR_7D="$RATE_LIMIT_GATE_PCT_7D" HWAP_BUF="$RATE_LIMIT_RESUME_BUFFER_SEC" HWAP_NOW="$now" HWAP_CFGS="$cfg_list" \
    HWAP_RECHECK="$RATE_LIMIT_UNKNOWN_RESET_RECHECK_SEC" HWAP_EXCLUDE="$excl_list" "$py" - 2>/dev/null)" || out=""
fi

if [ -z "$out" ]; then
  emit 'error:cswap_output_unparsable'
  exit 0
fi

usage_line="usage none"
if [ "$with_usage" = 1 ]; then
  if command -v jq >/dev/null 2>&1; then
    usage_line="$(printf '%s' "$json" | jq -r \
      --argjson hints "$hints_json" --argjson tol "$RATE_LIMIT_HINT_TOLERANCE_SEC" --argjson sr5 "$stdin_r5" --argjson sr7 "$stdin_r7" --argjson now "$now" \
      --argjson thr5 "$RATE_LIMIT_GATE_PCT_5H" --argjson thr7 "$RATE_LIMIT_GATE_PCT_7D" --argjson buf "$RATE_LIMIT_RESUME_BUFFER_SEC" '
      '"$JQ_PCT_DEFS"'
      def rst($u; $k): ($u[$k] // {}).resetsAt | if . == null or . == "" then 0 else ts end;
      # The pcts and <shown5>/<shown7> of the usage line (see the header), for an
      # account whose usage and usageAgeSeconds are the reading on screen.
      def screen:
        . as $v
        | [ ("fiveHour", "sevenDay") as $k
            | ($v.usage[$k].pct // 0) as $c
            | ($v | hinted($k)) as $hp
            | if $hp != null and $hp >= $c and ($v | rst($k)) > $now
              then ([$now - $hints[key($v)][4], 0] | max) as $ha
                   | {pct: $hp, age: (if $hp > $c then $ha else ([$ha, $v.usageAgeSeconds] | min) end | floor)}
              elif ($v.usage[$k] | type) == "object" then {pct: $c, age: ($v.usageAgeSeconds | floor)}
              else {pct: $c, age: "-"} end ] as $w
        | {p5: $w[0].pct, p7: $w[1].pct, age5: $w[0].age, age7: $w[1].age};
      def line($tag; $u; $age; $s):
        "\($tag) \($age | floor) \($s.p5) \(rst($u; "fiveHour")) \($s.p7) \(rst($u; "sevenDay"))";
      def flag($s; $c): if $s != 0 and $c != 0 and (($s - $c) | fabs) <= $tol then 1 else 0 end;
      def lgflag($s; $c): if $c > $now then flag($s; $c) else 0 end;
      ((.accounts // []) | map(select(.active == true)) | .[0]) as $a
      | if $a == null then "usage none"
        elif $a.usageStatus == "ok" then
          if $a.usage == null or $a.usage == {} or $a.usageAgeSeconds == null then "usage none"
          else ($a | screen) as $s
               | line("usage"; $a.usage; $a.usageAgeSeconds; $s)
                 + " \(key($a)) \(flag($sr5; rst($a.usage; "fiveHour"))) \(flag($sr7; rst($a.usage; "sevenDay"))) \($s.age5) \($s.age7)" end
        elif ($a.lastGoodUsage | type) == "object" and $a.lastGoodUsage != {} and $a.lastGoodAgeSeconds != null
        then ($a | .usage = .lastGoodUsage | .usageAgeSeconds = .lastGoodAgeSeconds | .usageStatus = "ok" | screen) as $s
             | line("lastgood"; $a.lastGoodUsage; $a.lastGoodAgeSeconds; $s)
               + " \(key($a)) \(lgflag($sr5; rst($a.lastGoodUsage; "fiveHour"))) \(lgflag($sr7; rst($a.lastGoodUsage; "sevenDay"))) \($s.age5) \($s.age7)"
        else "usage none" end
    ' 2>/dev/null)" || usage_line="usage none"
  else
    usage_line="$({ printf '%s\n' "$PY_COMMON"; cat <<'PYEOF'
sr5 = int(os.environ['HWAP_SR5'])
sr7 = int(os.environ['HWAP_SR7'])

def flag(s, c):
    return 1 if s != 0 and c != 0 and abs(s - c) <= tol else 0

def lgflag(s, c):
    return flag(s, c) if c > now else 0

# The pcts and <shown5>/<shown7> of the usage line (see the header), for an
# account whose usage and usageAgeSeconds are the reading on screen.
def screen(v):
    age = int(v['usageAgeSeconds'])
    pcts, ages = [], []
    for k in ('fiveHour', 'sevenDay'):
        c = win(v, k).get('pct') or 0
        hp = hinted(v, k)
        if hp is not None and hp >= c and rst(v, k) > now:
            ha = max(now - hints[key(v)][4], 0)
            pcts.append(hp)
            ages.append(ha if hp > c else min(ha, age))
        else:
            pcts.append(c)
            ages.append(age if isinstance(v['usage'].get(k), dict) else '-')
    return pcts, ages

def line(tag, v, match):
    def reset(k):
        x = win(v, k).get('resetsAt')
        return 0 if x is None or x == '' else ts(x)
    r5, r7 = reset('fiveHour'), reset('sevenDay')
    (p5, p7), (a5, a7) = screen(v)
    return '%s %d %s %d %s %d %s %d %d %s %s' % (
        tag, int(v['usageAgeSeconds']), p5, r5, p7, r7, key(v), match(sr5, r5), match(sr7, r7), a5, a7)

d = json.loads(os.environ['HWAP_JSON'])
a = next((x for x in (d.get('accounts') or []) if x.get('active') is True), None)
if a is None:
    print('usage none', end='')
elif a.get('usageStatus') == 'ok':
    if not a.get('usage') or a.get('usageAgeSeconds') is None:
        print('usage none', end='')
    else:
        print(line('usage', a, flag), end='')
elif isinstance(a.get('lastGoodUsage'), dict) and a['lastGoodUsage'] and a.get('lastGoodAgeSeconds') is not None:
    v = dict(a, usage=a['lastGoodUsage'], usageAgeSeconds=a['lastGoodAgeSeconds'], usageStatus='ok')
    print(line('lastgood', v, lgflag), end='')
else:
    print('usage none', end='')
PYEOF
    } | HWAP_JSON="$json" HWAP_HINTS="$hints_json" HWAP_TOL="$RATE_LIMIT_HINT_TOLERANCE_SEC" HWAP_SR5="$stdin_r5" HWAP_SR7="$stdin_r7" HWAP_NOW="$now" \
      HWAP_THR_5H="$RATE_LIMIT_GATE_PCT_5H" HWAP_THR_7D="$RATE_LIMIT_GATE_PCT_7D" HWAP_BUF="$RATE_LIMIT_RESUME_BUFFER_SEC" "$py" - 2>/dev/null)" || usage_line="usage none"
  fi
fi
emit "$out" "$usage_line"
if [ "$with_usage" = 1 ] && [ "$with_emails" = 1 ]; then
  em="$(email_lines)" && [ -n "$em" ] && printf '\n%s' "$em"
fi
exit 0
