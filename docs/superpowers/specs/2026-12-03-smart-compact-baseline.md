> 凍結的快照：2026-12-03 由 sub-agent 從程式碼重建，作為 smart compact 合併 spec「行為不變」的基準。行號對應 commit 377b8e8。

# hwap and ideal-compact: state machines as implemented (HEAD 377b8e8)

Abbreviations for citations:
- H = ansible/roles/claude_code/files/hooks/high-watermark-auto-pause.sh
- I = ansible/roles/claude_code/files/hooks/ideal-compact.sh
- C = ansible/roles/claude_code/files/common-helpers.sh
- S = ansible/roles/claude_code/files/statusline.sh
- HD = docs/superpowers/specs/2026-11-19-hwap-compact-before-switch-design.md (committed 2f491d7, same timestamp as feat c33e6b7)
- ID = docs/superpowers/specs/2026-11-09-checkpoint-compact-design.md (UNTRACKED, mtime 2026-11-19 10:22, so it already covers last_record_ledger from 8688657)

Code changes after the docs:
- H: unchanged since 2f491d7 (not in `git diff --stat 2f491d7 HEAD`).
- C: 377b8e8 (WARN 6->4, ARM 3->2), aac7dd1 (input-box top border may carry the session name), plus last_record_ledger (8688657, before ID's mtime).
- I: only 8688657/f7b56b2 (ledger-switch rebase), before ID's mtime.
- hwap-helper.sh: 29dafb2 (hint only counts if not older than cswap's fetch).
- S: 377b8e8 (fallback WARN 4), 631ffc9 (hint writing).

Common paths: SDIR = `${IC_TMP_BASE:-/tmp/claude-<uid>}/<basename(dirname(transcript_path))>/<session_id>` (C:168-174). Project dir = `<base>/<repo key of ledger dir>`, or `<base>/<translated path>` outside git (C:176-197).

Registration (install_hooks.bash, no matchers):
- hwap: `PreToolUse:691200 UserPromptSubmit:691200 Stop PostToolUse PreCompact PostCompact:691200 SessionStart` (tasks/high-watermark-auto-pause.yml:26-30)
- ideal-compact: `PostToolUse Stop Notification PreCompact PostCompact:691200 SessionStart UserPromptSubmit` (tasks/ideal-compact.yml:46-50)
- Skills `ideal-compact-skip` and `ideal-compact-standby` are deployed (tasks/ideal-compact.yml:21-41). Both are `disable-model-invocation: true` and carry the markers `<!-- ideal-compact:skip -->` and `<!-- ideal-compact:standby -->` (files/skills/*/SKILL.md).

---

## A1. hwap (compact-before-switch)

### Files
- `$SDIR/hwap-compact-state`: key=value lines, parsed (never sourced), written via temp file plus mv (H:61-94).
- `$SDIR/hwap-compact-state.lock`: flock around read, change, write (H:52).
- `$SDIR/hwap-compact-prompt`: raw text of the blocked user prompt (H:53, H:209-212).
- `$SDIR/turn_start` and `$SDIR/turn_stop`: turn timing stamps for the statusline (H:55-59).
- hwap also reads, and in one case writes, `$SDIR/ideal-compact-state` under `$SDIR/ideal-compact-state.lock` (H:188, 196, 222-237).

### Keys (H:64-83)
| key | values | meaning |
|---|---|---|
| phase | idle (default), queued, stopping, compacting, waiting (H:74) | |
| phase_at | epoch | set on every __hw_phase (H:100) |
| stop_pending | 0/1 | a stop request still has to reach the main agent (subagent-started flow) |
| interrupted | 0/1 | the stop text reached the main agent, so 繼續 goes out after the compact |
| pc_pid | pid | PID of the PostCompact process while in waiting |

Going back to idle clears stop_pending, interrupted and pc_pid, and deletes the prompt file (H:98-106).

### Timeouts and expiry (`__hw_step`, H:108-133)
Runs at the start of PreToolUse, UserPromptSubmit, Stop, PreCompact and PostCompact. It does not run on PostToolUse or SessionStart.
- stopping older than `HWAP_STOPPING_TTL_SEC=120` (C:24) -> idle
- compacting older than `IDEAL_COMPACT_COMPACT_TTL_SEC=900` (C:13) -> idle
- waiting with pc_pid empty or dead (`kill -0`) -> idle
- queued: no timeout (H:111-112)

### Gate call (`__hw_gate`, H:254-271)
- **Phase idle**: calls `__gate '' 1` (defer mode).
  - rc 0: pass.
  - rc 5: the helper said `switch`, so `__hw_start` runs.
    - `__hw_start` rc 0: the flow started.
    - `__hw_start` rc 2: another hook started it. Re-read, deliver a pending stop, pass.
    - `__hw_start` rc 1: cannot start. Falls through to a second `__gate` without defer, which runs `cswap switch` directly (H:270, C:109-128).
  - rc 3 (helper error): `exit 1` (H:267).
- **Phase not idle** (only waiting reaches here, because the other phases return early): the plain `__gate`, which may switch directly (H:270).
- In defer mode a helper answer of `wait` still blocks in the gate's sleep loop with no abort fn, until `ok`, an expired hold, or `switch` (C:104-148).

### "Can start" conditions (`__hw_start`, H:179-247), checked in order
1. SDIR is not empty (H:190).
2. `__hw_has_history`: the transcript has a `"role":"assistant"` line after the last `"subtype":"compact_boundary"`. An unreadable transcript counts as having history (H:164-169, 191).
3. `__mux_backend` finds a tmux or screen backend (H:192-193).
4. Unlocked read of ideal-compact's phase: standby, armed or stopped (H:196-197).
5. `__mux_inputbox_state` is empty or placeholder (H:198-200).
6. Under the hwap lock, the hwap phase is still idle, otherwise rc 2 (H:202-204). It then writes queued plus the per-kind fields (H:205-215).
7. Under the ideal-compact lock, IC_phase is re-read:
   - standby: nothing to change.
   - armed or stopped: remember the old skip, then set `IC_skip=1` and write.
   - anything else (or the lock fails): back to idle, rc 1 (H:222-229).
8. `__mux_send "/compact $HWAP_COMPACT_TEXT"` (text, then CR). If it fails: restore the old IC_skip (only if IC is still armed or stopped), go back to idle, rc 1 (H:231-240).
9. Output by kind (H:241-245):
   - main: PreToolUse additionalContext `HWAP_STOP_TEXT`
   - handback: UserPromptSubmit additionalContext `HWAP_STOP_TEXT`
   - prompt: `{"decision":"block","reason":HWAP_BLOCK_REASON}`
   - sub: nothing

### Transition table (hwap)
| # | from | event | condition | to | side effects | cite |
|---|---|---|---|---|---|---|
| h1 | stopping | any event that runs __hw_step | now - phase_at > 120 | idle | clear stop_pending, interrupted, pc_pid; rm prompt file | H:117,126-133,98-106 |
| h2 | compacting | same | now - phase_at > 900 | idle | same | H:118 |
| h3 | waiting | same | pc_pid empty or not alive | idle | same | H:119 |
| h4 | compacting | PreToolUse, main agent | (none) | idle, then handled as idle (gate below, may start a new flow) | (none) | H:277-284 |
| h5 | queued, stopping, compacting | PreToolUse (main or sub) | (none) | unchanged | no gate. If stop_pending=1 and main agent: stop_pending=0, interrupted=1, emit PreToolUse additionalContext HWAP_STOP_TEXT | H:285-288,148-157 |
| h6 | queued, stopping, compacting | UserPromptSubmit (user prompt or handback) | (none) | unchanged | no gate, no block. Deliver a pending stop as above (UPS additionalContext, so it also rides on a user prompt). Stamp turn_start | H:295-300 |
| h7 | idle | PreToolUse, main | gate rc 5 and can-start | queued | interrupted=1; IC_skip=1 if IC armed/stopped; type `/compact <HWAP_COMPACT_TEXT>`+CR; emit stop text; the tool call proceeds | H:289,206-207,231,242 |
| h8 | idle | PreToolUse, subagent (agent_id set) | gate rc 5 and can-start | queued | stop_pending=1; type /compact; no output | H:208,241-245 |
| h9 | idle | UserPromptSubmit, user prompt (not __is_handback) | gate rc 5 and can-start | queued | prompt saved to hwap-compact-prompt; type /compact; output decision:block; no turn_start | H:209-212,244,303-306 |
| h10 | idle | UserPromptSubmit, handback (`<agent-message ` or `<task-notification>` prefix, C:589-592) | gate rc 5 and can-start | queued | interrupted=1; type /compact; UPS additionalContext stop text; not blocked; turn_start | H:207,243,303 |
| h11 | idle | h7 to h10 events | gate rc 5, __hw_start rc 2 | (the phase another hook set) | re-read; deliver a pending stop; pass | H:265 |
| h12 | idle | h7 to h10 events | gate rc 5, __hw_start rc 1 | idle | second `__gate` (no defer) re-asks the helper: `switch` -> `cswap switch <n>` (retry after 30 s if not effective); `wait` -> sleeps; `ok` -> pass | H:270, C:109-128 |
| h13 | idle | h7 to h10 events | gate rc 0 | idle | pass | H:260 |
| h14 | idle | h7 to h10 events | helper error (rc 3) | idle | stderr message; exit 1 (non-blocking) | H:267, C:100-103 |
| h15 | waiting | PreToolUse or UPS | (none) | unchanged | plain gate (no defer); may switch directly | H:257,270 |
| h16 | queued | Stop | (none) | stopping | turn_stop stamped on every Stop | H:320-328 |
| h17 | queued, stopping | PostToolUse, main | stop_pending=1 | unchanged | deliver stop as PostToolUse additionalContext (no __hw_step on this path) | H:310-318 |
| h18 | queued, stopping | PreCompact (manual or auto, any origin) | (none) | compacting | stop_pending=0 (interrupted kept) | H:330-347 |
| h19 | compacting | PostCompact | (none) | waiting | pc_pid=$$; trap TERM HUP; `__gate __hw_wait_ok` (no defer: switches via cswap on `switch`, sleeps up to 120 s per round on `wait`, publishes the global hwap-hold-until) | H:425-442 |
| h20 | waiting | PostCompact after gate rc 0 or rc 3 | `__hw_wait_ok` (phase still waiting and claude alive); re-read under lock still waiting | idle | read the prompt file, then go idle (no backend: nothing sent). With a backend, __hw_resume: prompt file and box draft and tmux and box text == prompt (whitespace removed) -> CR only. Prompt file, box empty/placeholder, prompt single-line and non-empty -> type the prompt+CR. Other prompt cases -> stderr note only. No prompt file, interrupted=1, box empty/placeholder -> type 繼續; else nothing | H:442-465,398-423 |
| h21 | waiting | PostCompact, gate rc 4 or __hw_wait_ok false | (none) | unchanged (returns) | nothing. A leftover waiting expires later through h3 | H:444-445 |
| h22 | waiting | SIGTERM or SIGHUP to PostCompact | deferred if inside its lock section | idle | kill the sleep; clear the global hwap-hold-until; exit 1 | H:362-379 |
| h23 | any | SessionStart startup, resume or clear | (none) | idle | rm prompt file; if a state file exists, write idle. source=compact is ignored | H:349-359 |

Locks: hwap's lock and ideal-compact's lock are never nested. The hwap lock is released at H:215 before the IC lock is taken at H:222. PostCompact defers signals in its critical sections (`__HW_IN_CS`, H:365-379).

---

## A2. ideal-compact (checkpoint compact)

### Files
- `$SDIR/ideal-compact-state` plus `$SDIR/ideal-compact-state.lock` (C:199-250, I:57)
- `$SDIR/checkpoint-hold-until`: when PostCompact will resume, for display (I:712, 768-770)
- `<project dir>/ideal-compact-history` plus `ideal-compact-history.lock`: shared across sessions of a repo, lines keyed by account, newest 20 kept per account (C:373-440)
- Reads: the ledger `.superpowers/sdd/*/progress.md`; `~/.claude/.config.json` or `~/.claude.json` (`__obs_key`, I:265-297); the hint `/tmp/claude-<uid>/usage-<key>` (I:308)

### Keys (C:209-237)
- **phase**: standby (default), armed, stopped, to-compact, compacting, waiting, continuing
- **phase_at**: epoch of the last phase change
- **skip**: one-round block of the idle_prompt send. Cleared whenever the phase becomes standby (C:258)
- **suppress, suppress_key, suppress_win, suppress_resets**: no re-arming until that account or window changes
- **dirty**: counts prompts and compacts since the last history record
- **ledger, ledger_done**: the current ledger path and the done count already evaluated
- **last_record_ledger**: the ledger of the last history record
- **armed_key, armed_win, armed_resets**: the account and window the arm was decided on
- **cheap_obs**: "key r5 r7" from the config file plus the hint
- **inputbox_fail**: the last input-box check was unsure
- **pending_inject**: pause or cancel queued for the main agent. Cleared by every __phase_set (C:257)

### Constants (C:7-20)
- WARN=4, ARM=2
- MARKER `[[STOP_FOR_COMPACT]]`
- SENT_TTL 120, COMPACT_TTL 900, STOPPED_TTL 900
- Texts: PAUSE, COMPACT, CANCEL, CONTINUE=`繼續`

### Timeouts (`__ttl_step`, I:140-147, 823; C:282-300)
Runs on every event except PostToolUse's fast path (I:811-821, standby with no pending_inject and a tool_input that holds neither `progress.md` nor `task-done`):
- to-compact or continuing older than 120 s -> standby, suppress=1 with suppress_* taken from armed_*
- compacting older than 900 s -> same
- stopped older than 900 s -> same
- armed and waiting have no TTL

### User commands (I:183-226)
Each one bumps dirty.
- `/ideal-compact-skip`, or the marker `<!-- ideal-compact:skip -->`: skip=1, phase unchanged.
- `/ideal-compact-standby`, or the marker `<!-- ideal-compact:standby -->`: from armed or stopped -> standby. Clears skip and suppress* in every phase.
- Exact `繼續`: in continuing -> standby and clear suppress (the flow's own keyed text). In any other phase it is an ordinary prompt.
- Handback prompts are ignored entirely: no dirty bump, no takeover (I:188).
- Any other prompt while phase != standby: `__ic_takeover nonstandby`, which means standby + suppress=1 + suppress_* (from the helper's current budget window, else from armed_*) (I:223-224, 92-138).

### Transition table (ideal-compact)
| # | from | event | condition | to | side effects | cite |
|---|---|---|---|---|---|---|
| i1 | to-compact, continuing / compacting / stopped | any event except the PostToolUse fast path | age > 120 / 900 / 900 | standby | suppress=1, suppress_*=armed_* | C:287-300, I:142-147 |
| i2 | standby | PostToolUse (main or sub) | completion=1 (ledger found, done>=1, done > newest history done for that ledger or none, done > ledger_done); suppress=0 after `__suppress_holds` may clear it; budget n numeric and <= 2; backend present; re-read still standby | armed | armed_key/win/resets set; cheap_obs (main). Main: emit PostToolUse additionalContext PAUSE_TEXT. Sub: pending_inject=pause | I:437-451,483-516,533-539 |
| i3 | standby | PostToolUse with completion | suppress=1 and the stored key differs, or the stored window's reset moved > tol | standby (then i2 is evaluated in the same pass) | suppress cleared | I:501-507,375-387 |
| i4 | armed | PostToolUse | completion=1, or (main only) the cheap OBS (key r5 r7) differs from cheap_obs; then no backend or n > 4 | standby | no suppress. Main: emit CANCEL_TEXT. Sub: pending_inject=cancel | I:478-483,517-520,527-529 |
| i5 | armed | PostToolUse | same trigger; n <= 2 | armed | armed_* follow the current account and window; on completion re-inject PAUSE (main) or pending (sub) | I:521-526 |
| i6 | armed | PostToolUse | same trigger; n 3..4 or unknown | armed | cheap_obs updated (main); nothing injected | I:517-529 |
| i7 | armed / standby | main PostToolUse | pending_inject=pause and still armed / pending_inject=cancel and standby | unchanged | inject the queued text; pending cleared | I:409-420 |
| i8 | stopped | PostToolUse (any, including a subagent's) | re-read still stopped | armed | (none) | I:401-408 |
| i9 | armed or stopped | Stop | last non-empty line of last_assistant_message, trimmed, == MARKER, and background_tasks and session_crons both trim to `[]` | stopped | phase_at refreshed | I:557-569 |
| i10 | stopped | Stop | otherwise | armed | (none) | I:567 |
| i11 | stopped | Notification idle_prompt | skip=1 | stopped | nothing | I:584 |
| i12 | stopped | idle_prompt, skip=0 | no backend | standby | takeover: suppress | I:585-588 |
| i13 | stopped | idle_prompt | box draft / unsure | standby | suppress / suppress plus inputbox_fail=1 | I:601-606 |
| i14 | stopped | idle_prompt | box empty/placeholder; budget n > 4; re-read under lock still stopped and skip=0 | continuing | inputbox_fail=0; type 繼續+CR | I:607-608,612-627 |
| i15 | stopped | idle_prompt | same, but n <= 4 or unknown | to-compact | type `/compact <IDEAL_COMPACT_COMPACT_TEXT>`+CR | I:609-611,624-627 |
| i16 | to-compact | PreCompact | trigger=manual | compacting | dirty++ | I:228-240 |
| i17 | any except standby (and except i16) | PreCompact | (none) | standby | dirty++; takeover (suppress). This is how hwap's compact lands from armed or stopped | I:241-248 |
| i18 | standby | PreCompact | (none) | standby | dirty++ only | I:232 |
| i19 | compacting | PostCompact | re-read under lock | waiting | traps TERM HUP and EXIT (EXIT removes checkpoint-hold-until); `__pick_switch` once: `cswap switch n` only if `__budget_pick_account` names a usable non-active account with a larger known budget, and current's budget is known | I:706-725,674-688, C:513-531 |
| i20 | waiting | loop | `__gate __ic_wait_abort` (no defer: itself does `cswap switch` on helper `switch`). rc 4 -> return; rc 3 -> exit loop | (loop) | each round: budget n, window reset r. go=0 if n numeric <= 2, r numeric, non-zero and > now. go=1: if checkpoint-hold-until > now for the same key, sleep (cap 120 s), else exit loop. go=0: `__pick_switch` again (switched -> rm hold, loop); else hold = r + buf, written to checkpoint-hold-until, stderr "cancel with kill $$" once, sleep clamp(hold-now, 30..120), PC_LAST_SWITCH reset | I:727-779 |
| i21 | waiting | after loop | abort fn false | unchanged (returns) | (none) | I:781 |
| i22 | waiting | after loop | no backend / box draft / box unsure | standby | takeover suppress / suppress / suppress plus inputbox_fail | I:782-793 |
| i23 | waiting | after loop | box empty/placeholder; re-read still waiting | continuing | inputbox_fail=0; type 繼續 (signals deferred through the send) | I:794-808 |
| i24 | waiting | SIGTERM or SIGHUP | (deferred inside lock sections) | standby | suppress from armed_*; clear the global hwap-hold-until and the session checkpoint-hold-until; exit 1 | I:635-656 |
| i25 | continuing | UPS 繼續 | (none) | standby | clear suppress | I:210-215 |
| i26 | not standby | UPS, other non-handback prompt | (none) | standby | takeover with suppress (skip cleared by phase_set) | I:223-224 |
| i27 | armed or stopped | UPS /ideal-compact-standby | (none) | standby | clear skip and suppress (in other phases only those are cleared) | I:207-209 |
| i28 | any | UPS /ideal-compact-skip | (none) | unchanged | skip=1 | I:205-206 |
| i29 | any | SessionStart startup, resume or clear | (none) | standby | systemMessage "ideal-compact: tmux mode / screen mode / disabled (...)", none when headless. If anything is set, clear suppress*, ledger, ledger_done, skip and pending_inject. dirty and last_record_ledger are kept | I:149-181 |

---

## B. Code vs design docs

### HD (hwap doc)
H has not changed since HD. The differences below are small:
1. HD:68 lists "有後端" as a condition for waiting -> idle. The code goes idle whether or not there is a backend, and only sending depends on it (H:449-463).
2. HD:89 types the blocked prompt when the box is empty and the prompt is one line. The code also requires the prompt to be non-empty (H:410).
3. HD:62 says the pending stop rides on main-agent events "含 handback". The code delivers it on any UserPromptSubmit, including a user's own prompt (H:296-297). Not a contradiction, but the doc never mentions it.
4. HD:127 describes the PostToolUse fast path as "phase idle -> exit". The code exits on stop_pending!=1, on a subagent call, or on a phase other than queued/stopping, and never runs expiry on this path (H:313-317).
5. HD:69 signal handling: the code also clears the global `hwap-hold-until` (H:375). The doc does not say so.
6. HD 交會點1: the "armed -> takeover" path in practice happens at IC PreCompact (I:246-247), as the doc says. Thresholds are not stated in HD, so the 377b8e8 change does not affect it.

### ID (checkpoint-compact doc, untracked)
1. ID:20, 24, 108-110, 138-139, 152-155, 160-161, 215, 274, 321, 348, 383, 389 and 403 use ARM ≤3 and WARN ≤6/>6. The code has `IDEAL_COMPACT_WARN_TASKS=4` and `IDEAL_COMPACT_ARM_TASKS=2` (C:7-8, commit 377b8e8), and the statusline fallback is 4 (S:730).
2. ID:299 says the input box is the line between a `─` rule above and below. Since aac7dd1 the top border may also be `────────── <session name> ─` (C:687-694, 700).
3. ID:152 says arming injects the pause text directly. In the code a subagent's PostToolUse can arm and queues `pending_inject` for the main agent's next PostToolUse (I:409-420, 515, 528). The `pending_inject` and `cheap_obs` keys are not in ID.
4. ID:139 and 154 say armed re-evaluates when the account key or the armed window's resets_at changes. The code compares "key r5 r7" of both windows, taken from the config file plus the hint (`__cheap_obs`), and only on main-agent calls (I:299-318, 480-481).
5. ID:237 says UserPromptSubmit writes dirty in any phase. The code makes handback prompts return before the dirty bump (I:188).
6. ID:167-168 has no row for "backend gone" before 繼續. The code takes over with suppress in that case (I:783-785).
7. ID:166 and step 7 say "switch only if a better account" is found. Inside the wait loop `__gate` (non-defer) also runs `cswap switch` whenever the helper answers `switch` (I:729, C:109-128). That is the gate's normal behavior (ID:213 says the gate does 切換並確認), but it is a second switch path.
8. ID:178 lists what SessionStart clears. The code also clears ledger_done and pending_inject (I:174-178).
9. ID:59 says the helper merges the hint and cswap by taking the higher value. Since 29dafb2 the hint only counts when it is not older than cswap's last fetch (hwap-helper.sh). This is a peripheral change.
10. ID:173 says suppress ends when the key or reset changes. When nothing is stored (suppress_key empty, armed_key empty) or the helper's `current` is unknown, `__suppress_holds` returns "holds" (C/I:378-383). Suppress then persists until SessionStart or /ideal-compact-standby. The doc does not mention this edge case.

---

## C. Claims

1. **Partly verified, with additions.** queued is entered only from `__hw_gate` when `__gate '' 1` returns 5 (H:257-264). The callers are main/sub PreToolUse (H:289) and user or handback UPS (H:303-304). The listed conditions hold: history (H:191), backend (H:192-193), IC phase standby/armed/stopped (H:196-197), box empty/placeholder (H:199-200), hwap idle under lock (H:202-204). Two more apply after queued has already been written:
   - a locked re-read of IC phase (H:222-228)
   - a successful `/compact` send (H:231-240)

   Either failing reverts to idle and causes a direct switch. Also, the phase must already be idle when the event arrives: an expired one counts, and so does compacting turned idle by a main PreToolUse (H:280-284).
2. **Verified.** `/compact` is sent in the same hook run that writes queued (H:231), during PreToolUse while the turn is still running. It is not deferred to idle_prompt. Claude Code queues it until after Stop (HD:13).
3. **Verified.** Only `IC_phase` is consulted (H:197, 224-228). IC_skip and IC_suppress are not read for the decision. `IC_skip=1` is set when taking over armed/stopped (H:226), and the old value is restored only if the send fails (H:233-236).
4. **Verified.** HWAP_STOP_TEXT reads "背景的 subagent 與 shell 可以繼續跑，不用等它們結束" (C:28). HWAP_COMPACT_TEXT asks the summary to keep them (C:29). hwap has no background_tasks check.
5. **Partly verified.**
   - A user prompt is blocked when hwap is idle, the gate returns 5 and can-start holds (H:244). It is saved to a file (H:209-212).
   - It is not always resent. After the compact: CR only if the box (tmux only) still holds exactly that text; typed only if the box is empty/placeholder and the prompt is one non-empty line; otherwise only an stderr note (H:398-417).
   - If the flow cannot start, the prompt is not blocked and the gate switches directly (H:270).
   - Handbacks are never blocked (H:243).
   - In queued, stopping and compacting both PreToolUse and UPS pass with no gate (H:285-288, 295-300), and a pending stop text is attached.
   - In waiting the normal gate runs (H:270).
6. **Partly verified.**
   - Arming happens only in PostToolUse (I:500-514). It needs completion=1 (I:445-446), suppress=0 (I:501-508), n <= ARM=2, and a backend.
   - The standby -> armed path needs completion. `changed` is computed only when already armed (I:481).
   - Additions: a subagent's PostToolUse can also arm (via pending_inject). An unknown budget never arms.
   - Cancel to standby happens when no backend or n > WARN=4, evaluated on completion or a main-agent OBS change (I:517-520), with no suppress.
   - armed also leaves via user takeover (I:223-224), a foreign PreCompact (I:246-247) and /ideal-compact-standby (I:207-208).
7. **Verified, with additions.**
   - armed -> stopped needs the marker as the last non-empty trimmed line and both arrays to be exactly `[]` (I:559-566). Missing fields count as not quiet.
   - stopped -> to-compact happens on idle_prompt (I:582-627), only if skip=0, a backend exists, the box is empty/placeholder and n <= 4 or unknown. Then it types `/compact <COMPACT_TEXT>`. If n > 4 it goes to continuing and types 繼續 instead.
   - stopped returns to armed on any PostToolUse (I:402-407) or a Stop without the marker (I:567).
   - stopped times out after 900 s (C:292).
8. **Verified.** Any non-command, non-handback prompt while the phase is not standby -> standby + suppress (I:223-224). Other commands: `/ideal-compact-standby` (or its marker) and exact `繼續` in continuing (I:192-218). Handbacks are ignored (I:188).
9. **Partly refuted.** `__pick_switch` switches only when `__budget_pick_account` names a better account (I:725, 762; C:513-531). But the `__gate __ic_wait_abort` call in the loop (I:729) is non-defer, so it also runs `cswap switch` whenever the helper says the active account is exhausted (C:109-128). The wait continues until the gate passes and the budget is not ≤2 with a future reset. 繼續 also goes out when the budget is unknown, the reset is unknown or past (I:742-747), or the helper errors (rc 3, I:731). Before sending it waits out the checkpoint-hold-until buffer, then checks backend and box (I:749-760, 782-807).
10. **Verified.** `__gate [abort_fn] [defer]`: with defer=1 and helper `switch`, it clears hold-until and returns 5 (C:90, 109-117). The only production caller with defer=1 is `__hw_gate` (H:258), used from PreToolUse and UPS while hwap is idle. tests/common-helpers.sh:99 also calls it.
11. **Verified.** The statusline reads ideal-compact's state (S:709-744) and has no reference to hwap-compact-state.
    - It shows a third line only when IC_ledger is set and readable: `📋 <left> left · budget <n|?>`.
    - The phase is appended as ` [<phase>]` for every non-standby phase: ` [armed]`, ` [stopped]`, ` [to-compact]`, ` [compacting]`, ` [waiting]`, ` [continuing]`. standby, or an expired phase (`__phase_display` applies the TTL, C:305-311), shows nothing (S:732-733).
    - Then ` skip`, ` suppressed` (raw values, not TTL-adjusted), ` · no auto-compact: no tmux/screen` (when budget <= 4 and no backend) and ` · input box check failed` (S:734-739). The line is amber when budget <= 4.
    - hwap's waiting is visible only indirectly, as `⏸  Paused, resuming in X`, when the helper says `wait` or a hold file (global hwap-hold-until, or the session's checkpoint-hold-until) is in the future (S:646-684).
12. **Verified, with nuance.** When the start fails (rc 1), `__hw_gate` calls `__gate` again without defer (H:270). It re-queries the helper, so the answer may now differ, and runs `cswap switch <n>` on `switch` (C:124-126). Reasons for rc 1 include not only "no mux" but also no history, IC phase not standby/armed/stopped, a draft or unsure box, IC lock failure, and a failed /compact send. In hwap waiting the gate also switches directly. In queued, stopping and compacting no gate runs. ideal-compact's PostCompact gate and hwap's PostCompact gate also switch directly.
13. **Neither hook reads another session's state.** hwap reads only its own SDIR's hwap and IC files. Shared or machine-wide resources:
    - cswap's active account. A switch affects all sessions of the user (inference).
    - `cswap list --json` through hwap-helper.sh.
    - `/tmp/claude-<uid>/hwap-hold-until`: one file for the whole machine. Written by any waiting gate and deleted at every gate start and finish in any session (C:42-64, 91). Read by every statusline (S:666).
    - `/tmp/claude-<uid>/usage-<key>` hint files, per account: written by statusline (S:418-470), read by the helper and by `__cheap_obs` (I:308).
    - `<base>/<repo key>/ideal-compact-history` and its lock: per repo, shared by all sessions and worktrees, lines per account capped at 20 (C:151-197, 386-440). Budgets and the account pick read it.
    - The ledger files in the repo (`.superpowers/sdd/*/progress.md`).
    - `~/.claude/.config.json` or `~/.claude.json` (I:265-297).
    - Temporary `/tmp/claude-<uid>/ic-hardcopy.*` files (C:750-760).

    tmux and screen calls target only this claude's own pane or window (C:533-541).

Inference (meeting point, not tested here): when hwap blocks a user prompt with IC armed or stopped, IC's own UserPromptSubmit hook also sees that prompt as a user prompt and takes over (standby + suppress, I:223-224). It does not know about the block. Either hook order ends with IC in standby, so the later PreCompact only bumps dirty.
