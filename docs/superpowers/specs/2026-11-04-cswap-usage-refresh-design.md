# Retire `cswap auto` and make the hook the only account switcher

Covers the first half of GitHub issue #14, plus the threshold split the author asked for along the way. Two related pieces are separate design rounds, see "Out of scope": #6 together with #5 (what the statusline shows and how it keeps usage fresh), and the second half of #14 (compacting before an account switch).

## Problem

Two pieces of the `claude_code` role act on Claude Code usage, and they disagree about who is in charge.

- `files/interactive/62-cswap-auto.zsh` starts `cswap auto --threshold 96 --weekly-threshold 98` from every interactive zsh. With cswap 0.25.0 this command no longer parses (`unrecognized arguments: --weekly-threshold 98`), so it exits immediately. `~/.cache/cswap-auto.log` shows this failure and no cswap process runs. It has been dead for some time without anyone noticing, because the hook switches accounts anyway.
- `files/hooks/high-watermark-auto-pause.sh` already gates every `PreToolUse` and `UserPromptSubmit`, and already runs `cswap switch <n>` when the active account is exhausted and another is usable. The decision rule lives in `files/hwap-helper.sh`, which reads `cswap list --json`.

The author believes `cswap auto` is the primary switcher and the hook the fallback, but the reverse is true. Separately, the gate percentage exists in two places (`hwap-helper.sh:25`, `statusline.sh:7`) that must be kept in sync by hand, and it is a single number although the author wants different limits for the 5-hour and 7-day windows.

## Intent

One mechanism decides when to switch accounts, and it is the hook. The leftover `cswap auto` setup is removed, including from machines that already have it. The two usage windows get their own thresholds, defined once.

## Goals

- Remove the `cswap auto` snippet and its Ansible task file, including from machines that already have it deployed.
- Split the single gate percentage into two thresholds, 5-hour = 97 and 7-day = 99, defined only in `hwap-helper.sh`. The statusline stops knowing any threshold by always asking the helper.

## Non-goals

- No resident process of any kind (no replacement daemon, no cron, no systemd timer).
- No change to what the statusline displays or to how it obtains usage. That is the #6 and #5 round.
- No compacting or any other behaviour tied to a switch. That is the second half of #14.
- No change to `cswap run` or per-directory account mappings. The assumption "the account Claude Code uses is the machine's active cswap account" stays.

## Anti-goals

- A second, separately maintained copy of the thresholds.
- Anything that raises the request rate against Anthropic's usage endpoint. That endpoint allows roughly 28 to 30 requests per hour per identity, and cswap already paces all callers.

## How cswap behaves, as verified

Facts the design relies on, read from `claude_swap/poll_policy.py`, `snapshot_source.py`, `usage_store.py` and `autoswitch.py` (cswap 0.25.0) and checked by running the CLI.

- `cswap list --json` returns, for each account, `usage.fiveHour` / `usage.sevenDay` (`pct`, `resetsAt`), `usageFetchedAt` and `usageAgeSeconds`.
- It is an on-demand pass: the usage store decides per account whether a network fetch is allowed. An entry younger than 180 seconds is always served from the store. Beyond that, the next fetch follows a persisted poll plan: the active account at most every 300 seconds, an idle alternate every 600 seconds. All on-demand callers (`list`, `status`, `switch`) share these plans, so adding callers does not add requests.
- Concurrent callers are safe. Deciding who fetches happens atomically under a file lock and stamps a 90 second lease. A caller that loses the race returns the stored data immediately.
- On HTTP 429 the store backs off using `Retry-After` and keeps serving the previous entry, with `usageAgeSeconds` growing.
- `cswap list --json` does not fetch on a fixed schedule. With nothing running, a fetch happens only when some caller invokes `list`/`status` and the entry is due. In this design the hook's `hwap-helper.sh` call on every tool call is what keeps the store current while a session works.
- A warm `cswap list --json` takes about 0.06 seconds. The first call after an entry becomes due includes a real fetch; this design assumes that is quick.

## Design

### 1. Remove `cswap auto`

Delete `files/interactive/62-cswap-auto.zsh` and `tasks/cswap-daemon.yml`, and remove the `include_tasks` entry in `tasks/main.yml` and the stale comment on the `zsh_config_dirs` dependency in `meta/main.yml`. `zsh_config_dirs` itself stays because the claude-swap completion needs it.

Because the snippet is already deployed on existing machines, the role must also delete it there. Add an `ansible.builtin.file` task with `state: absent` for `~/.config/zsh/interactive/62-cswap-auto.zsh`, `~/.cache/cswap-auto.lock` and `~/.cache/cswap-auto.log`. Put it in a task file named for what it does (for example `cswap-auto-cleanup.yml`). The task that currently creates `~/.cache` lives in `cswap-daemon.yml`; whether anything else in the role depends on that directory existing must be checked when the file is deleted.

No process needs to be killed on machines in the field. With cswap 0.25.0 `cswap auto` already exits at once, and a machine on an older cswap that still runs one in an interactive shell ends it when that shell ends.

### 2. Two thresholds, defined once

`hwap-helper.sh` has `RATE_LIMIT_GATE_PCT=97` and applies it to both windows in both its `jq` and its Python code paths. `statusline.sh` repeats the number for a cheap pre-check (line 605), with a comment asking the reader to keep them in sync.

Replace the single number in `hwap-helper.sh` with two, `RATE_LIMIT_GATE_PCT_5H=97` and `RATE_LIMIT_GATE_PCT_7D=99`, and use the matching one per window when deciding whether a window is exhausted. These are the author's values; the retired `cswap auto` values (96 and 98) go away with it.

Remove the pre-check in `statusline.sh` altogether: the `RATE_LIMIT_GATE_PCT` constant on line 7 and the condition on line 605 that only consulted the helper once Claude Code's own percentage had reached it. The statusline calls `hwap-helper.sh` on every render instead. This was the author's decision, and it rests on a measurement: one helper run, including `cswap list --json` and `jq`, takes 0.06 to 0.07 seconds, so the pre-check saved almost nothing while forcing the number to live in two files. With it gone no threshold is shared, so no shared constants file is needed.

Two consequences to keep in mind:

- The statusline now runs `cswap list --json` on every render. This does not raise the request rate against Anthropic, because cswap's usage store paces the actual fetches no matter how often it is called. It also means a repaint can be what refreshes an expired entry while a session is idle, which is in the direction the #6 round wants, though nothing here relies on it.
- The statusline's behaviour changes slightly: the "Paused, resuming in" and "hwap error" segments (lines 596 to 626) are decided from the helper's answer on every render, not only after Claude Code's own percentage reached the threshold. Because the helper judges from cswap's data, a pause caused by usage that Claude Code's percentage has not caught up with yet will now show.

### 3. The hook is otherwise unchanged

`hooks/high-watermark-auto-pause.sh` keeps calling `hwap-helper.sh` on every `PreToolUse` and `UserPromptSubmit`, and the helper keeps calling `cswap list --json` itself. The only change on this path is that the helper applies the two thresholds from section 2.

## Known trade-off: the tighter polling near a threshold goes away

cswap polls the active account every 60 seconds instead of 300 while it is close to the switch threshold and its usage is moving. Per the source, this "urgent mode" belongs to the auto engine's code path; on-demand callers always respect the 180 second serve TTL and the 300 second plan. So with `cswap auto` gone, when the hook decides near 97% or 99%, its data can be about 3 to 5 minutes old, and usage may overshoot before the hook notices.

The author ranks fresh usage as the most important property, so this is recorded as a deliberate cost of this round, not an oversight. The author decided not to mitigate it now: no `cswap auto --once` from the hook, and the 97 and 99 thresholds stay as they are. If overshoot is actually observed in use, revisit.

What was learned about the possible mitigation, for whoever revisits it:

- The source says `--once` ticks share the persisted poll plans with the loop, so repeated invocations should take part in urgent mode. This was not verified. A single `--once --dry-run` run (73% against a threshold of 75) did not fetch.
- Urgent mode applies only to the active account, and only when its worst window (the one with the highest percentage) moved by at least 1 percentage point between two real fetches, there was no recent 429, and that percentage is at least `threshold - 15`. The shorter interval is scheduled after such a fetch and applies to the next poll. It therefore cannot be triggered on demand, and a slow-moving worst window (a 7-day window at 73% for example) will not trigger it within minutes.
- cswap has a single threshold, applied to the worst window, so it cannot express 5-hour 97 and 7-day 99. Those two numbers would remain the hook's alone, and the urgent band would be computed from whatever single `--threshold` the hook passed.
- Testing it for real needs a threshold close to the active account's usage, which risks an actual account switch in the middle of a working session.

## Behaviour to preserve

- A switch still goes through the helper's `switch <n>` answer and a `cswap switch <n>` call in the hook, and the hook still never denies, only waits.
- `error:*` results still surface loudly and do not silently count as "clear".

## Left to the builder

- Naming the cleanup task file.
- Checking that removing the pre-check leaves the statusline's other uses of `$HWAP_HELPER` and `__hwap_error` intact (the `hwap_helper_not_found` case in particular), and that a failing helper still renders the line instead of breaking it.
- Checking whether any other task in the role relies on `~/.cache` having been created by `cswap-daemon.yml`, and if so keeping a task that creates it.
- Updating `CLAUDE.md`, whose "Role internals: task-file splitting" section names `cswap-daemon.yml` as an example of an `include_tasks` file. Replace it with another existing file from the same list.
- Verification. The repo has no test suite, so use `ansible-lint`, `--syntax-check`, and the Docker twice-run recipe in `CLAUDE.md` for the role, where the second run must report `changed=0` and must also leave a machine that previously had the snippet without it. Also run `hwap-helper.sh` against a stub `cswap` whose `list --json` output puts one window just under and just over its own threshold, for both windows and in both the `jq` and the Python paths.

## Out of scope, for the next rounds

- **#6 and #5**: how the statusline obtains fresh usage from cswap (a direct call on render, or a background refresh into a snapshot file), how it shows the age of cswap-sourced numbers (the author's rule is to show it only when older than 3 minutes), and how cswap data combines with Claude Code's own `rate_limits`. Notes carried over from this round:
  - The author does not want a `timeout` around the cswap call and assumes the fetch after expiry is quick, accepting that the statusline may briefly disappear.
  - cswap is always installed on machines this repo provisions, so "cswap missing" needs no special handling.
  - The `/tmp/claude-<uid>/ratelimit-<email>` cache currently picks, per window, the entry with the larger `resets_at`, so one account's numbers can overwrite another's permanently. Observed on 2026-11-04: both account files held the same values, which matched only one of the two accounts cswap reported. The fix needs account identity as part of the data.
  - Open questions for that round: whether Claude Code cancels a statusline command that is still running when a newer update fires, how long the first fetch after expiry actually takes, and whether the `rate_limits` Claude Code passes in are free with respect to the usage endpoint's request budget.
- **#14, second half**: finding out whether anything can trigger a compact before an account switch without the agent or the user typing it. This is a feasibility spike and does not block the work above.
