> 凍結的快照：2026-12-03 由 sub-agent 稽核，作為帳號判斷 spec 的邊界情況清單。行號對應 commit 377b8e8，cswap 1.4.0。

# Account-decision edge cases: audit of hwap-helper.sh / common-helpers.sh / statusline.sh

Audit only. Nothing in the repo was changed. `cswap list --json` was run once, read-only (redacted copy: `/tmp/claude-1000/s/601234057246/scratchpad/cswap-redacted.json`).
Edge cases were probed with a stub cswap on both code paths (jq, and python with jq missing from PATH). The harness is `/tmp/claude-1000/s/601234057246/scratchpad/probe/run.sh`.

Abbreviations: **H** = `ansible/roles/claude_code/files/hwap-helper.sh`, **C** = `.../files/common-helpers.sh`, **S** = `.../files/statusline.sh`, **HW** = `.../files/hooks/high-watermark-auto-pause.sh`, **IC** = `.../files/hooks/ideal-compact.sh`.
cswap 1.4.0 source: `~/.local/share/uv/tools/claude-swap/lib/python3.12/site-packages/claude_swap/`. **J** = `json_output.py`, **SW** = `switcher.py`, **US** = `usage_store.py`.
Tests: **T1** = tests/hwap-helper.sh, **T2** = tests/hwap-helper-modes.sh, **T3** = tests/hwap-helper-usage.sh, **TS** = tests/statusline-usage.sh, **TC** = tests/common-helpers.sh.
"(inf)" marks an inference I did not verify.

## What cswap `list --json` can emit (schema v1)

- Top level: `schemaVersion`, `activeAccountNumber` (int|null), `accounts[]`. Optional: `duplicateAccountWarnings`, `lockstepUsageWarnings`, `unclaimedCredentials`. With no sequence file it prints `{"accounts":[],"activeAccountNumber":null}` and exits 0 (SW:7397). A handled error prints `{"error":{type,message}}` and exits 1 (cli.py:2132-2139).
- Row (J:386-440): `number, email, organizationName, organizationUuid ("" = personal), isOrganization, active (bool), usageStatus, usage`. Optional: `alias`, `disabled: true` (only present when true, J:422), `threshold` (per-account policy), `loginExpiresAt`, `plan {label, tier, organizationType, billingType, subscriptionStatus, planDisplayName?, expired, fetchedAt}`.
  - If `usage` is non-null: also `usageFetchedAt`, `usageAgeSeconds` (float, 1 decimal).
  - If `usage` is null: also `lastGoodUsage`, `lastGoodFetchedAt`, `lastGoodAgeSeconds`. For `unavailable` also `usageError` and `usageRetryAt`.
- `usageStatus` (J:268-306): `ok`, `token_expired`, `api_key`, `keychain_unavailable`, `relogin_required`, `foreign_credential`, `no_credentials`, `unavailable`.
  - "ok" is decision-grade. Data up to 300 s old counts (US:57). With `trust_extended` it is up to 3600 s (US:91, US:393-409). The real run shows an ok row with `usageAgeSeconds` 422.
- `usage` windows: `fiveHour`, `sevenDay` (each `{pct, resetsAt?, countdown?, clock?}`, plus pace fields on 7d), `scoped[]` (per-model weekly windows, `name` e.g. "Fable"), `spend`, `rejected {retryAfterS, resetsAt}`, `source: "headers"`.
  - `pct` may be **null** (J:163-180, nullable).
  - `resetsAt` is the raw API ISO string, e.g. `2026-12-03T20:20:00.350977+00:00`. It may be absent: the real run has `fiveHour {pct:0.0}` with no resetsAt.
  - A whole window may be absent: an Ultra account has no 5 h window (oauth.py:1352). The real run shows a lastGood without `fiveHour`.
- Active: at most one per payload, because a single `active_num` is matched by number (SW:5545-5561). It is null when the live login is not a managed slot.
- Real data observed:
  - 5 accounts. #1 active and ok. #5 ok. #2, #3 and #4 are `relogin_required`, with lastGood numbers up to 18 days old.
  - Every account is an org account.
  - 7 d resets fall on the hour (`16:00:00.35`, `23:00:00.34`, `04:59:59.79`).
  - Plan tiers in the config files:
    - #1 and #5: seat `team_standard`, multiplier `1.25 -`
    - #3: seat `team_tier_1`, `6.25 -`
    - #2: org `default_claude_ai`, `1 1`. Its cswap `plan` says Free/expired.
    - #4: org `default_claude_max_20x`, `20 20`. Its plan says Ultra.

## Edge-case table

Answers below are the default (decision) mode unless a mode is named. "Both" means the jq and python paths agree (checked with the probe).

| # | Input | Current handling (file:line) | Test? | Sensible? |
|---|---|---|---|---|
| 1 | cswap not on PATH and not in ~/.local/bin | `error:cswap_not_found` (H:134-138). The gate prints it and returns 3 (C:100-102). The hook exits 1 and the turn proceeds (HW:270) | not directly | Yes. It fails open loudly |
| 2 | cswap exits non-zero (including error envelope + exit 1) | `error:cswap_list_failed` (H:139), then fail-open as in #1 | T3 "cswap exits 1", T2 | Yes |
| 3 | cswap exits 0 with non-JSON or empty stdout | `error:cswap_output_unparsable` (H:490-493, H:317, H:371/416). Both paths | T3, T2 | Yes |
| 4 | Error envelope printed with exit 0 | Parsed as no accounts, answer `ok` (silent). Both paths | no | Acceptable. cswap exits 1 in this case, so it can't happen today |
| 5 | cswap hangs (lock, network) | **No timeout** around `cswap list` (H:139). The hook timeout is 691200 s = 8 days (tasks/high-watermark-auto-pause.yml:29-31). The statusline also blocks on every render | no | **No**. A hung cswap stalls PreToolUse/UserPromptSubmit for as long as it hangs (inf: cswap has internal HTTP timeouts, so a lock wait is the likelier cause) |
| 6 | `accounts: []`, or no `accounts` key, or `accounts` is an object | `ok`. Both paths (H:432-447) | no | Acceptable: no managed accounts means nothing to judge |
| 7 | No active account (live login unmanaged), some alternate usable | `ok`, no switch (H:441/474) | T3 (with-usage only) | Yes |
| 8 | No active account, every managed account exhausted | **`wait`** until the earliest managed reset (H:443-446). It blocks a login whose own usage is unknown | no | **Questionable**. It should be `ok`, since the active account can't be judged |
| 9 | Two `active:true` rows | The first one wins in every mode. `accounts` mode marks both as active=1 | no | cswap can't emit this. Harmless |
| 10 | Active `usageStatus` ≠ ok (token_expired, unavailable, foreign_credential, relogin_required, ...) | **`ok` unconditionally** (H:435/464). lastGoodUsage and the hint are ignored (the hint only applies to ok rows, H:194/244). The statusline shows lastgood numbers marked stale (S:585-605) | T1 "active not ok: hint changes nothing", T3 | **Fail-open**. Fine for a brief token_expired. Wrong when an `unavailable`/`foreign_credential` active is actually exhausted: lastGood or the hint could show 99% and the gate still passes |
| 11 | lastGoodUsage present but `lastGoodAgeSeconds` absent, or lastGood `{}` | `current`/`--with-usage`: `none` (H:290, H:512). The decision never reads lastGood | T3 lg-noage, lg-empty | Yes |
| 12 | lastGood very old (days) | `accounts`/`current` show it, with windows past their reset reading 0 (H:202). usable=0 because the row is not ok. Display only | T2 token_expired alt | Yes, as long as a picker honours usable=0 |
| 13 | `pct: null` (API gave no figure) | Read as 0, so usable. Both paths (H:193 `// 0`, H:243 `or 0`). `accounts` prints 0 | no | OK for the gate (cswap also skips such a window). **For a picker** a null window looks like 100% remaining |
| 14 | pct is a string ("99") | jq: a string sorts above every number, so exhausted, so `switch`. Python: TypeError, so `error:cswap_output_unparsable` | no | **The paths disagree**. cswap never emits a string pct, so harmless |
| 15 | pct negative | Below the threshold, so usable. Both paths. In `__budget_tasks`, `isnum` fails and the window is left out (C:464) | no | Fine (impossible from cswap, J:172) |
| 16 | pct > 100 | Exhausted. Both paths | no | Yes |
| 17 | One window present, the other missing (Ultra has no 5 h; idle 5 h has no resetsAt) | A missing window reads as pct 0 and reset 0. Both paths. A hint never matches a window without a reset (H:198) | T1 "cswap has no 5h resetsAt", T2 "5h without resetsAt" | Yes |
| 18 | `resetsAt: null` with pct ≥ threshold | `exhausted` holds forever (H:204 `rst == null`). `clears_at` is null (H:431) | no | Partly. See #19 |
| 19 | Every account exhausted and no reset known | `ok` (H:446/484), so the turn runs into the rate limit | no | **Fail-open, silent**. A fixed back-off (for example 10 min) would be better than letting the turn through |
| 20 | Exhausted, `resetsAt` 1 min in the past (inside the 120 s buffer) | Still exhausted, so `wait` (H:204). `current`/`accounts` show pct 0 (H:202). The gate keeps its hold until reset+buf (C:135-147) | T2 R5P, TC gate-wait | Yes |
| 21 | Exhausted, `resetsAt` older than the buffer, cswap pct still stale | Counted as cleared, so `ok` | T2 "reset+buffer is past" | Yes |
| 22 | Alternates ranked when one alternate's pct is stale and its window already reset | Ranking uses the **raw** hinted pct, not the zeroed one (H:439/471). The probe picked a 50% account over one that was really 0% | no | Minor wrong pick. The new formula must use `fin`-zeroed values |
| 23 | `resetsAt` far in the future (7 d) | `wait` for days. The gate sleeps in 120 s chunks under the 8-day hook timeout | partially | Yes |
| 24 | `resetsAt` with a non-UTC offset (`+08:00`) | jq: `fromdateiso8601` fails and the **whole answer** becomes `error:cswap_output_unparsable` (H:187), but only when that window gets evaluated: pct ≥ threshold or a matching hint in decision mode, always in `current`/`accounts`. Python handles any offset (H:229-230) | no | **The paths disagree**. cswap passes the API string through, which has been `+00:00` in practice. A single odd row breaks the gate for everyone |
| 25 | `resetsAt` naive (no offset) | jq: error. Python: parsed as **local time** (wrong by the TZ offset) | no | **Disagree**, and the python result is wrong. Unlikely from cswap |
| 26 | `resetsAt` as an epoch number | Both paths error (jq `sub` on a number, python `re.sub` on an int) | no | Consistent, fails loudly |
| 27 | Disabled alternate | Excluded from alternates and from the wait pool (H:434/462) | T2 (accounts mode only). **Decision mode not tested** | Yes |
| 28 | Active disabled and exhausted, alternate fine | `switch` away (disabled only filters alternates). If everything is exhausted, the active's own reset still enters the wait pool (H:443) | no | Yes |
| 29 | Alternate with status ≠ ok (token_expired, relogin_required, ...) and disabled=false | Never a switch target and never in the wait pool. A bad resetsAt in its lastGood does not affect the decision, but does break `accounts` mode on jq (#24) | T2 token_expired alt (accounts) | Conservative and OK |
| 30 | Plan tier unknown or missing | `mult` prints `- -` (H:360-367 / H:392-398). Missing or unreadable config file: `- -`. An unknown seat stops the lookup even when user/org tier is known (H:361) | T2 mrow table (14 rows) | Partly. **Every team seat has m7 `-`**, and so do accounts #1 and #5, the only ok ones today |
| 31 | Lapsed or Free plan | Org `default_claude_ai` maps to `1 1`, the same as Pro (H:364). The config file is a snapshot; cswap's own `plan.expired`/`plan.label` (refreshed every 6 h) is not read. Account #2 is exactly this case (plan Free, expired) | no | **Overstates capacity** of a lapsed account |
| 32 | Ultra (`default_claude_max_20x` plus planDisplayName Ultra) | `20 20` | T2 (max_20x) | Probably fine. Ultra's real ratio is unknown (inf) |
| 33 | Several config files for one number | The first in glob order wins (H:329-336), sorted by email, so a stale file from a reassigned slot could win (inf: whether cswap deletes old files was not checked) | T2 "first .claude-config-1-* wins" | Mostly fine |
| 34 | Accounts on different plans in `__budget_tasks` | Another key's samples are scaled by src/cur multiplier, and only when both are known (C:489-490). With m7 `-` (team seats) every cross-key 7 d sample is dropped, so 7 d is **left out of the budget** unless the key has its own history | TC bud-* | Partly. The budget can ignore a near-full 7 d window |
| 35 | Stale cswap right after a reset (RATE_LIMIT_RESUME_BUFFER_SEC=120) | See #20/#21. The gate remembers `reset_at`, and an `ok` before the reset means a different account cleared (C:135) | TC gate-wait | Yes |
| 36 | Hint file older than cswap's fetch | Ignored (H:199/249, 1 s slack). The statusline does not carry it forward (S:436-447) | T1, TS | Yes |
| 37 | Hint file newer than cswap's fetch | Raises pct only, never lowers. It must match the reset within 3 s | T1, T2 | Yes |
| 38 | Hint for a different key | Ignored. Keys are `email-orgUuid` or `email-personal` | T1, T2 | Yes |
| 39 | Hint written with the **previous** account's stdin after a switch | Written only when the stdin reset equals the new active account's cswap reset within 3 s (S:426-431). 7 d resets fall on the hour (real data), so two accounts whose weeks start in the same hour match. The old account's 7 d pct would then be written into the new account's hint (inf) | TS "stdin of the previous account" (100 s apart only) | Small risk. It raises the new account's pct and can cause a spurious switch or wait |
| 40 | `usageAgeSeconds` missing on an ok row | A hint is applied only if its mtime ≥ now-1 (`// 0`), so in practice it is ignored | no | Fine |
| 41 | ok data up to 3600 s old (trust_extended) | Trusted like fresh data. No age check in the decision | no | OK for the gate. **Risky for a pre-emptive picker**: alternates' numbers can be an hour old while the active's are fresh |
| 42 | 7 d exhausted, 5 h fine (and the reverse) | Separate thresholds: 97 for 5 h, 99 for 7 d (H:122-123). `clears_at` is the max reset over the exhausted windows (H:430) | T1 grid, T2 | Yes |
| 43 | Per-model `scoped` weekly window (e.g. "Fable") at 100%, 5 h and 7 d fine | **Ignored** in every mode. cswap's own `relevant_windows` includes scoped windows when a model is named (oauth.py:1347-1390) | no | **No**, if the session's model has a scoped cap (inf: whether Claude Code then refuses is not verified). The account counts as usable and gets picked |
| 44 | `rejected` (header-probe refusal) or `source: headers` with an incomplete reading | Ignored. cswap treats `rejected` as a 100% window and an incomplete headers reading as unknown | no | Low relevance: only setup-token accounts |
| 45 | `spend` (extra usage) or per-account `threshold` | Ignored | no | Fine |
| 46 | `cswap switch` silently does nothing (exit 0, active unchanged) | Non-defer gate: the next iteration still says `switch X`, prints "did not take effect", retries every 30 s (C:118-127). It loops until the 8-day hook timeout on HW:270 (no abort_fn). The exit code of `cswap switch` is ignored (C:125). IC `__pick_switch` never verifies, and PC_LAST_SWITCH blocks a retry (IC:679-688) | No test for "did not take effect" | Partly. There is no upper bound and no escalation |
| 47 | `cswap switch` succeeds, but the target is exhausted on its fresh fetch, so the helper names another | Reported as "switching to X did not take effect", then 30 s sleep before switching to Y | no | Wrong message plus a 30 s delay. Minor |
| 48 | Same email in a personal account and an org account | Different keys, so separate hints and history | T3 (org key cleaning) | Yes |
| 49 | Same key in two slots (duplicate) | Both rows share the hint. In `__budget_tasks` the last row's multiplier wins (C:480-481). cswap emits `duplicateAccountWarnings`, which the helper ignores | no | Acceptable |
| 50 | No email | Key is `-`: no hint and budget `unknown` | T2 "no email" | Yes |
| 51 | Number formatting between paths | Python prints `1e-05`, jq prints `0.00001`. `isnum` in `__budget_tasks` rejects `1e-05` | no | Negligible |

## Not handled or handled badly, ranked by how likely each is to cause a wrong "usable" or "switch to X"

1. **The plan multiplier for 7 d is `-` on every team seat, and #1 and #5 (all ok accounts today) are team seats** (H:361). The planned `(100 - max(p5,p7)) * mult` has no value whenever 7 d is the max window, or else silently coerces it.
   Fix: define an explicit fallback. Use m5 for both windows when m7 is `-`, or rank unknown-multiplier accounts by raw remaining after the known ones. Never treat `-` as 0.
2. **A pre-emptive picker on stale numbers can thrash between accounts.** Alternates' ok data can be up to 3600 s old (US:91). The active account is fresh, and hint-raised (H:192-200), while an alternate is not.
   Fix: require the target's `usageAgeSeconds ≤ 300` and a margin (for example score ≥ current × 1.2 or +10 points). Add a cooldown per switched account, as PC_LAST_SWITCH does.
3. **An active account with status ≠ ok always gets `ok`** (H:435/464), even when lastGood or Claude Code's hint shows it exhausted.
   Fix: for a non-ok active account, decide from the hint file (fresh stdin) or from lastGood windows that haven't reset. Return `ok` only when neither is known.
4. **Per-model `scoped` weekly windows are ignored** (#43). An account at its Fable/Opus weekly cap counts as usable and can be picked.
   Fix: fold `scoped` windows matching the session's model into `pct`/`exhausted`, the same way cswap's `relevant_windows` does.
5. **A lapsed or Free account scores like Pro** (#31). The multiplier comes from a config snapshot, not from cswap's refreshed `plan`.
   Fix: read `plan.expired`/`plan.label` from the list JSON. When expired is true, use multiplier `-` or a Free value.
6. **No timeout on `cswap list`** (H:139), and the hook timeout is 8 days.
   Fix: wrap it in `timeout 20` and map exit 124 to `error:cswap_timeout`.
7. **A silently failing `cswap switch` loops every 30 s with no bound** (C:118-127). The exit code is ignored, and IC's pick is never verified.
   Fix: check the exit code. After N failed tries, exclude that account (pass an exclude list to the helper) or return rc 3.
8. **The ranking uses the raw pct, not the zeroed pct, for windows already past their reset** (#22).
   Fix: rank with `fin` values (pct 0 once the reset has passed), the same numbers `accounts` prints.
9. **A null pct reads as 0, so 100% remaining** (#13). For the gate this is fine. For the picker it overrates the account.
   Fix: treat a null window as unknown when scoring (skip the account or rank it last), as cswap does.
10. **Every account exhausted with no reset known gives `ok`** (#19). The turn runs straight into the limit.
    Fix: return `wait <now+600> 0` (a fixed back-off) instead of `ok`.
11. **No active account and every managed account exhausted gives `wait`** (#8). This blocks an unmanaged login whose usage is unknown.
    Fix: when `$active == null`, answer `ok` in the no-alternate branch too.
12. **Previous-account stdin can be written as the new account's hint when the 7 d resets fall in the same hour** (#39, inf).
    Fix: also require that the hint's key equals the key the statusline saw at turn start, or skip hint writes for N s after a switch (the hold file).
13. **jq and python disagree on non-UTC or naive `resetsAt`, and one bad row breaks the whole answer on jq** (#24/#25).
    Fix: normalise any `±HH:MM` offset in jq, treat a naive time as UTC in python, and skip an unparsable row instead of failing everything.
14. **The "did not take effect" message is misleading when the helper simply picked a different target** (#47).
    Fix: compare the new target with the previous one before printing or sleeping.

## Test gaps (cases with no test today)

- Decision mode: disabled alternate
- Decision mode: no active account with everything exhausted
- Decision mode: exhausted window with `resetsAt` null
- `pct: null`
- Non-UTC or naive `resetsAt`
- `scoped` windows
- Empty accounts list
- A switch that does not take effect (C:118-123)
- cswap timeout
- Multiplier of a lapsed plan
