# The hook also sees Claude Code's fresher numbers, through a per-account hint file

Covers GitHub issue #18 (the usage on screen can be newer than the usage the hook decides to switch accounts from). The rounds before this one: PR #17 made the hook the only account switcher and retired `cswap auto`; PR #19 made the statusline show cswap's numbers when idle and Claude Code's own mid-turn, and removed the shared cache `/tmp/claude-<uid>/ratelimit-<email>`; PR #21 added cswap's `lastGoodUsage` as a rescue number.

## Problem

`hooks/high-watermark-auto-pause.sh` decides through `hwap-helper.sh`, which reads only `cswap list --json`. Those numbers can be 3 to 5 minutes old, because cswap fetches the active account about every 300 seconds and, with `cswap auto` gone, has no urgent polling near a threshold. While a session is mid-turn, Claude Code's `rate_limits` on the statusline's stdin are newer, straight from the last API response. The hook never sees them: Claude Code does not pass `rate_limits` to hooks (hooks documentation).

So the screen can show 98% while the hook reads 95% from cswap, judges the account usable and does not switch. The closer the use gets to a threshold (5-hour 97, 7-day 99), the more this late switch matters. This was an accepted trade-off of PR #17, tracked here.

## Intent

Let the hook use Claude Code's fresher numbers without bringing back what went wrong with the old cache (#5): one account's numbers written under another account's name, and a larger `resets_at` winning forever. The author's reasoning for the shape below: when a switch is actually needed, a session is almost always mid-turn, so the statusline has fresh numbers at that moment; the hook only needs them handed over safely, and it is acceptable to ignore them whenever there is any doubt, because the hook then does what it does today.

## Goals

- While a session is mid-turn, the hook's decision can use Claude Code's numbers for the account in use.
- A hint can only make the hook more cautious (switch or pause earlier). It never lowers a number, so it can never make a switch later than today's work.
- A number is never trusted for an account it might not belong to.
- The hook and the statusline's `Paused` / `hwap error` segments keep one shared rule (`hwap-helper.sh`).

## Non-goals

- No change to the thresholds (5-hour 97, 7-day 99), the buffer, or what the statusline shows as numbers. The displayed numbers stay as PR #19 and #21 left them (mid-turn Claude Code's, idle cswap's).
- No hint written while a session is idle (after `Stop`): its stdin is frozen and may belong to the account before a switch.
- Nothing is written per session. The file is per account.
- No attempt to fetch fresher numbers from outside cswap (idea C in `2026-11-06-statusline-usage-freshness-design.md`, "Known trade-offs"). It stays recorded there.
- No fix for the hook being unable to switch inside a `cswap run` session (see "`cswap run`").

## Anti-goals

- A hint attributed to an account it did not come from, and trusted. Worse than no hint.
- Anything that raises the request rate against Anthropic's usage endpoint. The hint costs no request.
- A larger-`resets_at`-wins rule of any kind.

## Facts this design relies on

- `cswap list --json`'s `active` comes from Claude Code's own login (`oauthAccount` in `.claude.json`, `switcher.py` `_get_current_account`), not from cswap's usage cache. It answers "who is logged in now", not "whose are the numbers Claude Code is passing". After a switch, stdin keeps the previous account's `rate_limits` until the next API response, and the hook switches during a turn (`UserPromptSubmit`, `PreToolUse`). So the window "active is B, stdin is A's" happens during a session, and that is the #5 hazard.
- Claude Code's `resets_at` is epoch seconds (no time zone). cswap's `resetsAt` is an ISO string with a `+00:00` offset that `hwap-helper.sh` already converts to epoch. Both sides are therefore comparable as epoch. cswap's value has fractional seconds (for example `15:29:59.97`); whether Claude Code rounds or truncates is unknown, which is why the tolerance below is not 1 second.
- Within one window, usage only goes up. So for the same account and window, the larger of two readings is a valid lower bound of the true usage even if one reading is old.
- A window's `resets_at` differs between accounts in practice (each starts at the account's first request). A match within a few seconds is evidence of the same window, not proof of the same account.
- The statusline already calls `hwap-helper.sh --with-usage` once per render and so already holds cswap's `resetsAt` for the active account (second line `usage ...` or `lastgood ...`).
- The mid-turn state (`turn_start` exists and no later `turn_stop`) is already computed by `__load_turn_stamps` in `statusline.sh`.
- After Esc, a session counts as mid-turn until the next prompt (no `Stop` hook runs). Accepted earlier; here it only means the hint may keep being written from stale stdin, which the rules below make harmless.

## Design

### 1. The hint file

- One file per account: `/tmp/claude-<uid>/usage-<email>-<org>`, where `<org>` is the account's `organizationUuid`, or the fixed word `personal` when it is empty *(author's decision)*. Email plus organisation is the pair cswap itself identifies an account by, since two slots may share an email across organisations. The slot number is not used because slots can be moved or swapped. A new name, so the old poisoned `ratelimit-<email>` files (one holds `resets_at = 1893000000`) are never read.
- Content, four numbers: the 5-hour `pct` and `resets_at`, the 7-day `pct` and `resets_at`, as Claude Code gave them (`resets_at` epoch seconds). No account name inside (it is in the file name) and no time inside (the file's modification time says when).
- Written atomically (temp file in the same directory, then `mv`).
- Correctness does not depend on the modification time. A window that has rolled over stops matching (section 3), and a stale value within the same window is still a valid lower bound. The time is for debugging and for cleaning up old files.

### 2. Who writes: the statusline, mid-turn only, with its own check

- Only `statusline.sh`, only while the session is mid-turn, whenever stdin carries `rate_limits`. No "did the number change" test.
- Which account's file: the active account, from the same `cswap list --json` call the statusline already makes. The writer needs the active account's email and `organizationUuid`; how it gets them (an extra field on the helper's second line, or `oauthAccount` in the config file) is the builder's call, as long as the file name uses the same pair the reader uses.
- Write-side check, per window (5-hour and 7-day separately): write a window's pair only if its stdin `resets_at` is within **3 seconds** of the `resetsAt` cswap gives for that account's same window. A window that fails the check is not written, and the file's previous pair for that window stays (read, merge, write: a mismatch on one window, for example a just-rolled-over 5-hour window, must not wipe the other window's valid hint). If neither window passes, the file is left untouched. The check is made only against cswap's live numbers (the helper's `usage` line). When the line is `lastgood` or `usage none`, or cswap gives no `resetsAt` for a window, nothing is written for that window. *(Builder-check call: see section 3 for why `lastgood` is excluded.)*
- The check is a courtesy, not the only guard: it keeps a wrong account's numbers from overwriting a correct hint. The reader repeats it (section 3), because cswap's `resetsAt` for the account can change after the write.

### 3. Who reads: `hwap-helper.sh`, per account and per window

- The hint applies only to accounts whose `usageStatus` is `ok`. The helper's existing rule stays as it is: when the active account's status is not `ok` (token expired, foreign credential, relogin required, unavailable), it cannot be judged and the answer is `ok`, hint or no hint; accounts that are not `ok` stay out of the alternates and the wait pool. *(Builder-check call, kept conservative: letting a hint make a not-`ok` account judgeable would be a new behaviour and a bigger change to the helper's logic than this round is about. Revisit it separately if a mid-turn `token_expired` ever leaves the hook blind at a bad moment.)*
- For each account the helper evaluates (the active one and the alternates, status `ok`), if its hint file exists and is readable: per window, if the hint's `resets_at` is within **3 seconds** of cswap's `resetsAt` for that account's same window, the number used for that window is the larger of the hint's `pct` and cswap's `pct`. Otherwise the hint is ignored for that window.
- "Ignored" means ignoring the hint, never cswap's own value. The hook then behaves as it does today, including the existing buffer logic for a window cswap still reports with a past `resetsAt`.
- The comparison never lowers a number. A hint below cswap's number is simply not the larger one.
- A missing, unreadable, malformed or empty file counts as no hint, never as an error.
- One tolerance constant (3 seconds) shared by the writer and the reader, defined once.
- The helper's first line (`ok` / `switch <n>` / `wait ...` / `error:...`) is where the hint takes effect. The second line `usage ...` / `lastgood ...` stays cswap's raw numbers, so the display rules of earlier rounds do not change. Both the hook and the statusline's `Paused` segment get the same answer.

### 4. What `Stop` means here

After `Stop`, the statusline shows cswap's numbers only and writes no hint (PR #19 behaviour). The hook, which never sees stdin, keeps using any existing hint under the rules above. An old hint is safe because of the monotone argument in "Facts".

## Known trade-offs

1. **A window that has just rolled over**: Claude Code's new `resets_at` and cswap's old one differ, so the hint is ignored until cswap catches up. The hook then relies on cswap and the existing buffer. Nothing gets worse than today.
2. **Ambiguity**: a match on `resets_at` does not prove the account. If a switch has just happened, stdin is still the previous account's, and the two accounts' windows end within 3 seconds of each other, the previous account's numbers are accepted for the new one. The hook may then switch or pause once too early, until the next API response rewrites the file with the right numbers (within seconds to a minute). The author judged this close to impossible and asked not to design for it.
3. **Idle sessions** write nothing, so a hint is as fresh as the last mid-turn render of any session that used that account.

**Revisit trigger**: the hook switches or pauses at a moment that, by the numbers on screen, was too early, or too late again.

## `cswap run`

A session started by `cswap run N` has `CLAUDE_CONFIG_DIR` pointing into its own profile. `cswap list --json`'s `active` then reports that session's account, so the file name (per account) and both checks work unchanged. Separately, the hook cannot switch there: `cswap switch` to another account is refused inside such a shell (`switcher.py` `_refuse_session_shell`), so the gate's switch step repeats every 30 seconds and the session waits until its own account is usable again (checked against the source and a manual test by the author; not exercised end to end). That is not changed by this design and is worth its own issue if it matters.

## Behaviour to preserve

- The default output of `hwap-helper.sh` (exactly one token, no trailing newline) and the second line of `--with-usage` as defined in PR #19 and #21.
- One `cswap list --json` per render and per hook gate iteration.
- With no hint file, or only unmatched ones, the hook and the statusline behave exactly as today.
- The existing pause / `hwap error` segments and the hold file.

## Left to the builder

- How the writer learns the active account's identity and `resetsAt` (an extra field on the helper's second line, or reading what the statusline already has).
- File-name sanitising of the email and organisation, and where cleanup of old hint files happens, if anywhere.
- How both jq and Python paths of the helper read and apply the hint, keeping them identical.
- Verification. There is no test suite for roles. Test with synthetic stdin and a stub `cswap` for both the `jq` and the Python paths (the scratchpad scripts of earlier rounds are a model, kept outside the repo): hint matching and higher raises the answer (a `switch` where cswap alone says `ok`); hint matching but lower changes nothing; `resets_at` off by 3 seconds is accepted and by 4 is ignored; hint of another account's window is ignored; a window that rolled over is ignored; each window judged separately; missing, empty and garbage files; the writer writes only mid-turn, only when its check passes, and a failing window is left out; idle writes nothing; one cswap call per render. Then `ansible-lint`, `--syntax-check` and the Docker twice-run recipe in `CLAUDE.md`, since the helper and the statusline are deployed by the role.

## Questions this design could not answer without running it

- Whether Claude Code rounds or truncates `resets_at` relative to cswap's `resetsAt`. The 3-second tolerance is chosen to be safe either way and is not verified.
- Whether Claude Code cancels a statusline command that is still running when a newer update fires, and how long the first cswap fetch after expiry takes (carried over).
- Whether the `rate_limits` Claude Code passes in are free with respect to the usage endpoint's request budget (carried over).
