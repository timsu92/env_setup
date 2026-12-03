# Statusline usage: cswap for an idle session, Claude Code's own numbers mid-turn, no shared cache

Covers GitHub issues #6 (the statusline never refreshes usage from the server when the machine is not the one doing the talking) and #5 (after an account switch the statusline can keep showing the old account's numbers). Both have one root cause: the statusline merges numbers it cannot attribute to an account and cannot date. The round before this one (PR #17) retired `cswap auto` and made the hook the only account switcher. The round after this one is the second half of #14 (compacting before an account switch), which stays out of scope here.

## Problem

The statusline's 5-hour and 7-day percentages come from two places that it merges in `statusline.sh` (`__ratelimit_sync`, with the cache at `/tmp/claude-<uid>/ratelimit-<email>`).

- Claude Code's `rate_limits` on stdin: `used_percentage` and `resets_at` per window, no timestamp. Per the documentation they appear only after the session's first API response, and Claude Code drops a window once its `resets_at` has passed. A session that is not mid-turn re-reports the same frozen pair on every render, so its numbers can be hours old and nothing says so.
- A per-account cache file that every Claude Code session on the machine reads and writes. It holds four numbers (pct and `resets_at` for each window) and no time. Only `statusline.sh` reads or writes it.

The merge rule compares `resets_at` first and takes the larger one. That was written for one account, where `resets_at` only moves forward. With several accounts it is wrong, and the cache is written from any session, including an idle one:

- After `cswap switch`, an idle session's stdin still carries the previous account's `rate_limits`, while the statusline already reads the new account's email. The old numbers get written under the new account's name and win by their larger `resets_at`. This matches what was seen on 2026-11-04 (both account files held the same values, matching only one of the two real accounts). That cause is the author's and the builder's best explanation and was not proven.
- One cache file on this machine currently holds `resets_at = 1893000000` (around 2030). Such a value wins every comparison forever.

On a machine that is not running the conversation, Claude Code's numbers never move at all. cswap does know them (`cswap list --json`: per account `usage.fiveHour` / `usage.sevenDay` with `pct` and `resetsAt`, plus `usageFetchedAt` and `usageAgeSeconds`), and since PR #17 the statusline already runs `cswap list --json` on every render, but only uses it to decide whether a pause is showing.

## Intent

The statusline shows, for the account in use, the freshest numbers available, and says so honestly when they cannot be fresh. Freshness is the point: a number labelled with its age does not by itself help the reader decide anything, so the age display is a warning about a limit, not a substitute for fresh data.

The author's reasoning for the shape below: the moment fresh numbers matter most, when a switch of accounts is about to be needed, is almost always while a session is mid-turn, and then Claude Code's numbers come straight from the API and are correct. An idle session is not making decisions that depend on the last minutes of usage, so a labelled, slightly old number from cswap is enough.

## Goals

- Show the account in use's own numbers. One account's numbers never appear as another's.
- While this session is mid-turn, show Claude Code's `rate_limits`.
- While this session is idle, show cswap's numbers for the account in use.
- Show the age of a number, and a "may be stale" look, whenever the number on screen is older than 3 minutes.
- Remove the shared cache file and every way the statusline can write numbers that other renders will trust, so the #5 mistake cannot happen again.

## Non-goals

- No change to the hook's decision rule (`hwap-helper.sh`) or to the thresholds. The hook still decides from cswap alone, so it still can see data 3 to 5 minutes old (see "Known trade-off").
- No attempt to make idle sessions' numbers fresher than cswap's own schedule allows.
- No fix for the stuck "running" spinner after a user interrupt. See "Facts".
- No compact-before-switch behaviour. No change to what the statusline shows apart from the numbers, their age and the stale look.
- No `timeout` around the cswap call, as decided in the previous round: the author assumes the fetch after expiry is quick and accepts that the statusline may briefly disappear. cswap is always installed on machines this repo provisions, so "cswap missing" needs no special handling.

## Anti-goals

- A number presented as fresh that is not. This is worse than a number labelled old.
- Anything that raises the request rate against Anthropic's usage endpoint (roughly 28 to 30 requests per hour per identity). Only cswap, which paces its callers, may cause fetches.
- Any state the statusline writes that another session, or the same session at another time, would mistake for current truth.

## Facts this design relies on

- Claude Code gives the statusline no timestamp for `rate_limits`. Source: the statusline documentation (`rate_limits.*` has `used_percentage` and `resets_at` only).
- A session is mid-turn when its `turn_start` stamp exists and no later `turn_stop` stamp does. The stamps live in `/tmp/claude-<uid>/<session_id>/` and are written by `hooks/high-watermark-auto-pause.sh` on `UserPromptSubmit` and `Stop`. The statusline already uses them to choose its spinner.
- The `Stop` hook does not run when the user interrupts, and an API error fires `StopFailure` instead (hooks documentation). After Esc, a session therefore has `turn_start` and no `turn_stop`, and the statusline keeps showing it as running. The author has seen this and accepts it, because Esc is usually followed at once by a new prompt. It is a separate problem (a possible new issue).
- cswap 0.25.0 has no refresh or force option on `list` or `status`. Whether a fetch happens is decided by its usage store: an entry younger than 180 seconds is served as is, and beyond that the next fetch follows a plan (the active account about every 300 seconds, an idle alternate about every 600). Every on-demand caller shares these plans, so more callers do not mean more requests.
- cswap's store is shared by every session on the machine, so one session's idle statusline sees usage caused by another session, only after cswap's own schedule catches up.
- With `cswap auto` gone, cswap's urgent mode (60-second polling near a threshold) is not available to on-demand callers.

## Design

### 1. What the statusline shows

For the account in use:

- Session mid-turn: Claude Code's `rate_limits`. No age shown.
- Session idle: cswap's entry for that account (`usage.fiveHour`, `usage.sevenDay`, with `usageFetchedAt`).
- A window with no number from the source in use behaves as it does today when Claude Code has dropped a window. This includes a cswap number whose `resetsAt` is already in the past: cswap can lag after a reset, and a rolled-over window must not be shown as a live percentage. The builder confirms what the statusline shows today for a dropped window and keeps the same result, with the age and stale look of section 3 applied.

The account in use is identified one way only, for example by cswap's `active` flag, so that the entry read for display is the entry the statusline is talking about. How the statusline maps its signed-in identity to that entry is the builder's call.

### 2. No shared cache

The statusline stops reading and writing `/tmp/claude-<uid>/ratelimit-<email>`. `__ratelimit_sync` and its helpers are removed. The existing cache files, including the one holding `resets_at = 1893000000`, are never read again and are either deleted or left for the system to clear from `/tmp`, the builder's call.

Nothing else in the repository reads the file, so nothing else needs to change.

### 3. Age and the stale look (the author chose both)

When the number on screen comes from cswap and its age (`usageAgeSeconds`, or now minus `usageFetchedAt`) is above 3 minutes:

- Show the age next to the numbers, in the same compact style the statusline already uses for durations.
- Dim the percentage numbers themselves (the author's choice). Keep the colour tier the number already has (green, yellow, red) so a dimmed 90% is still recognisably high; dimming is the only change. How to dim while a red number is also bold (the 85% and above tier) is the builder's call, because faint and bold do not combine the same way in every terminal.

Where the age goes is left to the builder.

A number from Claude Code while mid-turn never gets an age. 3 minutes is cswap's own serve TTL, so a cswap number older than this is one it did not just refetch.

### 4. One cswap call per render

The statusline already runs `cswap list --json` on every render (through `hwap-helper.sh`). This design must not add a second call per render. Whether the helper exposes the data it already read or the statusline reads it once and hands it to the helper is the builder's call, as long as the helper's output contract for the hook (`ok`, `switch <n>`, `wait ...`, `error:<reason>`) does not change.

## Known trade-offs, and the ideas kept for later

Consequences of this shape, all accepted by the author:

1. **An idle session's number is at best as fresh as cswap's schedule**: up to 3 to 5 minutes old, and in the worst case longer, because urgent polling is gone. It is labelled, not removed.
2. **Another session on the same machine working does not update an idle session's statusline until cswap's next fetch.** The shared cache existed to close that gap and is removed (section 2).
3. **After Esc, the session counts as running until the next prompt**, so its frozen numbers are shown with no age. The author accepts this, because Esc is usually followed at once by a new prompt.

The numbers can also move by a point or so at the moment a turn ends, when the display changes from Claude Code's last numbers to cswap's. The author judged this too small to be worth any extra code (no grace period after `turn_stop`), because the last API response was only moments earlier.

**Revisit trigger**: the author finds, in real use, that an old idle number led to a wrong decision (for example the statusline showed room that was no longer there), or that a stuck-after-Esc number misled.

**Options to re-examine then**, so nobody redoes the research:

- **C, a fresh number for an idle session from outside cswap's schedule**, for example querying Anthropic's usage endpoint directly from the statusline or a hook, or using `cswap auto --once`.
  - cswap 0.25.0 offers no refresh option, so a fresh number has to come from outside it or from a caller that bypasses its pacing.
  - Any direct call raises the request rate against an endpoint that allows roughly 28 to 30 per hour per identity, and cswap's pacing is what keeps all callers inside that. Choosing C means deliberately relaxing this round's anti-goal and designing a budget for it.
  - `cswap auto --once` was already rejected once for the hook (unverified benefit, single threshold, risk of an unintended switch while testing). See `docs/superpowers/specs/2026-11-04-cswap-usage-refresh-design.md`, "Known trade-off".
- **Bring a shared cache back**, to close the gap in trade-off 2. If so, the mistakes of the old one are the specification of what to avoid: it must hold a time and the account it belongs to, only a session whose own numbers just changed while mid-turn may write it, and the reader must compare times before it compares `resets_at`, because a larger `resets_at` from a wrong account would otherwise win for the length of the window.
The implementation plan must carry the same note, so the ideas are visible where the work is.

## Behaviour to preserve

- The pause and `hwap error` segments, and the hook's behaviour, are unchanged.
- A failing or missing `hwap-helper.sh` still renders the line, with the error segment.
- The statusline never prints a number as if it were for a different account than the one in use.

## Left to the builder

- Which cswap fields identify the active account's entry, and how the statusline's signed-in identity maps to it.
- Whether the old `/tmp` cache files are deleted.
- Keeping "is this session mid-turn" in one function used by the spinner and the number choice.
- How the one cswap call per render is shared (section 4).
- The exact stale style and age placement (section 3).
- Verification. There is no test suite. Run `statusline.sh` with synthetic stdin and a stub `cswap` whose `list --json` returns chosen pcts, times and accounts, for both the `jq` and the Python paths where both exist. Cases worth covering: mid-turn shows Claude Code's numbers whatever cswap says; idle shows cswap's; a switched account (the entry shown is the active one, not the previous one); cswap output with no entry for the active account; a `resetsAt` already in the past; age exactly at and just over 3 minutes. Then `ansible-lint`, `--syntax-check`, and the Docker twice-run `changed=0` recipe in `CLAUDE.md`, since `statusline.sh` is deployed by the role.

## Questions this design could not answer without running it

- Whether Claude Code cancels a statusline command that is still running when a newer update fires, and how long the first cswap fetch after expiry actually takes, still unmeasured (carried over from the previous round).
- Whether the `rate_limits` Claude Code passes in are free with respect to the usage endpoint's request budget (carried over).
