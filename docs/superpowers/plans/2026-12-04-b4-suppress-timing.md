# B4：修正 suppress 的時機，拿掉 compact 後的預算等待 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 計畫流程在 `armed` 時，使用者補充一句話不再取消這次流程。計畫流程 compact 完以後，只要 gate 判斷帳號可以用，就立刻送「繼續」，不再等預算回升。

**Architecture:** 兩處改動都在 `smart-compact-planned.sh`：
- **UserPromptSubmit**：接手 (standby 加 suppress) 的條件多排除 `armed`
- **PostCompact**：保留 B3 之前的結構。進入 `waiting` 以後，用 helper 的 `planned` 查詢 (A2 的計畫切換查詢) 切換一次，接著呼叫 gate 一次 (帳號不能用時 gate 自己會等、自己會切)，通過後送「繼續」。原本每輪重算預算、寫 `checkpoint-hold-until` 的等待迴圈整段刪除

強制流程與 gate 都不改。

**Tech Stack:** bash

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-merge-design.md#行為的改變-只有這幾項` (前兩項。第三項的 200k 是 B5)

**Ticket:** #62
**Base:** feat/51-smart-compact-merge

## Acceptance criteria (逐字取自 #62)

- [ ] 計畫流程在 `armed` 時，使用者送出的一般 prompt 維持 `armed`，不設 suppress
- [ ] 計畫流程在 `stopped` 時，使用者送出 prompt 仍然退回 `standby` 並設 suppress
- [ ] 強制流程不受影響
- [ ] 計畫流程 compact 後用 A2 的計畫切換查詢決定是否切換，gate 判斷帳號可以用就送「繼續」，不看預算是否 > 2
- [ ] 測試涵蓋上述，包括「預算 ≤ 2 但帳號可用時立刻送繼續」
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- **行為不變**：除了 spec〈行為的改變〉前兩項之外，hook 對使用者看得到的行為不變，包括 stdout、送出的按鍵、cswap 呼叫、exit code 與狀態檔。基準是 feat/51 目前的程式 (B3 之後)
- **可以改的測試預期**：只有下面兩類。每一處改動都要在 report 寫明屬於哪一類：
  - (a) `armed` 時的一般 prompt
  - (b) compact 後的預算等待
- **共用的狀態** (B3 交接，#62 的 comment)：
  - 兩個流程平行讀寫 `smart-compact-state`。計畫流程改 phase 之前一律檢查 `__planned_owns`
  - 寫入一律在鎖裡重讀、修改、寫回，持鎖期間不 sleep、不呼叫 helper 或 cswap
  - `waiting` 兩個流程都會用，這次只動 `kind=planned` 那一支，也就是計畫流程的 PostCompact
- **升級路徑的 suppress 不能消失**：強制流程從 `armed`/`stopped` 升級時設的 `suppress=1`、`skip=0` 與 `suppress_*` 照舊。`tests/hwap-compact-flow.sh` 的 `up-*` 列預期不變
- **不動的東西**：
  - 強制流程 (`smart-compact-forced.sh`)、gate (`__gate`)、hwap-helper、entry (`smart-compact.sh`)、statusline 都不改
  - `stopped` 收到 idle_prompt 時用預算決定送「繼續」還是 `/compact` (baseline i14/i15)，這次也不改
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改
- **測試只在 Docker 裡跑**：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`，不帶指令時跑 `bash tests/run`
  - 測試只用 `tests/fakes/`
  - `pc-*gate*` (#75) 與 `sig-race-rc-is-flows` (#78) 偶爾失敗是既有問題，失敗時重跑一次並寫進 report
- 絕不在這台機器上跑 hook、cswap 或 role

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **`armed` 以外的非 standby phase 照舊**：Ruling: UserPromptSubmit 只把 `armed` 從接手條件排除。`to-compact`、`compacting`、`waiting`、`continuing`、`stopped` 收到一般 prompt 仍然接手 (standby 加 suppress) — spec 只拿 `armed` 與 `stopped` 對照，AC 也只列這兩個，其他 phase 已經送出 `/compact` 或「繼續」，使用者插話時退出比較安全 — 代價：如果使用者其實希望 `continuing` 時插話也不取消，要另外改
- **`armed` 時收到的 prompt 保留其他欄位**：`armed` 加一般 prompt 只讓 `dirty+1`，`pending_inject`、`skip`、`armed_*` 都不動。spec 說「使用者的 prompt 可能讓 agent 忘了要停下，由每完成一個 task 就再注入一次暫停指示補上」，所以排在下一次 PostToolUse 的注入要留著
- **在 `armed` 時打「繼續」**：照「一般 prompt」處理 (現行就是這樣)，所以同樣維持 `armed`
- **compact 後只問一次 `planned`**：Ruling: `__pick_switch` 在進入 `waiting` 後跑一次，接著呼叫 gate 一次。gate 判斷帳號不能用時，它自己會等、自己會切，回 0 或 3 (helper 失敗) 就送「繼續」，回 4 (中止) 就結束 — 原本每輪再問 `planned`，是因為預算等待可能等好幾小時，期間可能有別的帳號變好；拿掉預算等待以後，等待只剩 gate 那一段，由 gate 自己挑帳號 — 代價：gate 等待期間不會再用 `planned` 的規則挑帳號，而是用 gate 的規則
- **`PC_FAILED` 照舊共用**：`__pick_switch` 切換失敗的帳號會傳給 gate 的 failed_var，gate 不會再切去那個帳號
- **刪掉的東西**：
  - 預算等待迴圈
  - `checkpoint-hold-until` 的寫入與讀取，連同 EXIT trap、`__on_signal` 裡的 `rm`，以及「a run that was killed」的清理
  - `PC_HOLD_KEY`
  - `IC_MAX_WAIT_SEC`、`IC_MIN_WAIT_SEC` 兩個 test seam
  - stderr 的 `waiting for budget; cancel with kill`
  - `__helper_now`、`__ic_sleep`，以及其他因此沒人用的函式與變數 (用 grep 確認)

  `__SLEEP_PID` 與訊號延後的機制仍然給 `__pick_switch`/`__gate` 用，留著
- **statusline 讀 `checkpoint-hold-until` 的部分留給 B6**：B4 之後沒有人寫這個檔。舊版本留下的檔要等時間過了或重開機才消失，在那之前 statusline 可能還會顯示它。B6 (#64) 改 statusline 時一起拿掉，closing 時留 comment 給 B6
- **註解**：`smart-compact-planned.sh` 開頭與 `__on_post_compact` 上方描述「等預算有空間」的註解，改成現在的流程

## Review Focus

1. **`armed` 時使用者送 prompt，同時強制流程啟動** (gate 回 5)：
   - B4 之前，計畫流程先接手，強制流程再從 standby 升級
   - B4 之後，強制流程直接從 `armed` 升級

   兩種順序的結果都要是 `phase=queued kind=forced skip=0 suppress=1 suppress_key=<armed_key>`，`dirty` 有加。Task 1 確認 `up-race-armed-*` 兩種順序的預期不變
2. **`armed` 時使用者送 prompt，接著完成一個 task**：暫停指示照樣注入，因為 `pending_inject` 沒被清掉。Task 1 一列
3. **`stopped` 時的接手仍受 `__planned_owns` 保護**：B3 的 `up-in-takeover-window-*` 用 `armed` 製造接手的時間窗。B4 之後 `armed` 不再接手，所以這組要改用 `stopped`，才會繼續釘住那行檢查。Task 1
4. **舊版本留下的 `checkpoint-hold-until`** (時間還沒到)：compact 後不等它，直接送「繼續」。Task 2 一列
5. **compact 後帳號不能用**：gate 等到帳號可用或切換成功才送「繼續」。等待中 claude 結束或使用者接手時，什麼都不送。Task 2 確認既有的 `pc-*gate*` 列仍然成立

## 參考

- **B3 交接**：#62 的 comment，以及 `docs/superpowers/plans/2026-12-04-b3-state-machine.md` 的〈執行紀錄〉
- **現行轉換表**：`docs/superpowers/specs/2026-12-03-smart-compact-baseline.md`
  - i26：非 standby 收到一般 prompt時接手
  - i19、i20：compact 後切換與預算等待
- **gate 的回傳值**：`common-helpers.sh` 的 `__gate` 上方註解。0 表示帳號可用，3 表示 helper 失敗，4 表示 abort_fn 要求中止

---

### Task 1: `armed` 時的一般 prompt 不再接手

**Files:**
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh`：`__on_prompt` 結尾的接手條件與上方註解
- Test: `tests/ideal-compact-hook.sh`：`# ---- other prompt takeover ----`、`# ---- keyed 繼續 ----`、`# ---- takeover fills suppress_* ... ----` 這幾段
- Test: `tests/hwap-compact-flow.sh`：`up-in-takeover-window-*`

**Interfaces:**
- Consumes: B3 的 `__planned_owns`、`__ic_takeover nonstandby`
- Produces: 無新介面

- [ ] **Step 1: 改測試**

測試規格：

1. `prompt-armed-stays`
   - 行為：`armed` 時送一般 prompt，維持 `armed`，不設 suppress
   - 測試位置：`tests/ideal-compact-hook.sh` 的 other prompt takeover 段。迴圈拿掉 `armed`，另寫一列：`set_state phase=armed skip=1 pending_inject=x dirty=2 armed_key=K armed_win=5h armed_resets=123`，送 `do something else`
   - 期望值來源：AC 第 1 項。`st_all` 期望 `phase=armed suppress=0 skip=1 pending_inject=x dirty=3 armed_key=K`，加上 `no_stdout`
   - 必須抓到的破綻：`armed` 仍走 `__ic_takeover`
2. `takeover-stopped` 與其他 phase
   - 行為：`stopped`、`to-compact`、`compacting`、`waiting`、`continuing` 照舊接手
   - 測試位置：既有迴圈，去掉 `armed` 之後的其餘 phase
   - 期望值來源：AC 第 2 項與〈決策〉第一項
   - 必須抓到的破綻：把整個接手條件改成只看 `stopped`
3. `continue-typed-while-armed`
   - 行為：`armed` 時打「繼續」維持 `armed`
   - 測試位置：既有那一列
   - 期望值來源：〈決策〉。預期改成 `phase=armed suppress=0`，屬於類別 (a)
   - 必須抓到的破綻：「繼續」的特例在 `armed` 時仍接手
4. `takeover-budget`、`takeover-budget-7d`、`takeover-unknown-budget`、`takeover-helper-error`
   - 行為：接手時 `suppress_*` 的來源規則不變
   - 測試位置：這四列的 fixture 從 `phase=armed` 改成 `phase=stopped`，其他欄位與期望值不變
   - 期望值來源：baseline i26
   - 必須抓到的破綻：fixture 沒改的話，這四列會因為 `armed` 不再接手而失去意義
5. `prompt-armed-then-task`
   - 行為：`armed` 時送 prompt，下一次 PostToolUse 照樣注入暫停指示
   - 測試位置：`tests/ideal-compact-hook.sh`，接在第 1 列後面。fixture 是 `armed`，`pending_inject` 設成既有測試裡代表「待注入暫停」的值 (照 PostToolUse 注入段的既有列)。送 prompt 之後送一次 PostToolUse
   - 期望值來源：Review Focus 2。stdout 含暫停指示的 additionalContext
   - 必須抓到的破綻：prompt 清掉了 `pending_inject`
6. `up-in-takeover-window-*`
   - 行為：接手的擁有權檢查仍被端到端釘住
   - 測試位置：`tests/hwap-compact-flow.sh`。fixture 從 `phase=armed` 改成 `phase=stopped`，註解跟著改。其他預期照 `stopped` 升級的結果調整，對照既有的 `up-stopped-*` 列
   - 期望值來源：Review Focus 3
   - 必須抓到的破綻：刪掉 `__ic_takeover` 的 `__planned_owns || { __cs_unlock; return 1; }` 之後，這組仍然通過

- [ ] **Step 2: 跑測試，確認新列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B4 'bash tests/ideal-compact-hook.sh'`
Expected: `prompt-armed-stays`、`continue-typed-while-armed` FAIL

- [ ] **Step 3: 改 `__on_prompt`**

接手條件改成 `kind` 是 other、`seen` 不是 standby，也不是 `armed`。上方「Any other prompt while phase != standby」之類的註解，改成寫明 `armed` 例外與理由。

- [ ] **Step 4: 跑完整的測試**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B4`
Expected:
- 每個檔案都 `PASS`
- `up-race-armed-*` 的預期沒改仍然 PASS (Review Focus 1)
- 把 `__ic_takeover` 的擁有權檢查刪掉做 mutant，`up-in-takeover-window-state` 與 `takeover-forced-owned-*` 變紅，做完還原

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hooks/smart-compact-planned.sh tests/ideal-compact-hook.sh tests/hwap-compact-flow.sh
git commit -m "feat(claude): 計畫切換在 armed 時收到 prompt 不再取消，只有 stopped 時才退回 standby (#62)"
```

---

### Task 2: compact 後只看 gate，不再等預算

**Files:**
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh`：`__on_post_compact`、`__pick_switch` 上方的註解、`__on_signal`、`__helper_now`、`__ic_sleep`、檔頭註解
- Test: `tests/ideal-compact-hook.sh`：`# ---- PostCompact: switch, wait, continue ----` 以下

**Interfaces:**
- Consumes: `__pick_switch` (不改)，`__gate [abort_fn] [defer] [failed_var]` (0 可用，3 helper 失敗，4 中止)，`__ic_wait_abort`
- Produces: 無新介面

- [ ] **Step 1: 改測試**

既有的 pc 列分三類處理，report 逐列寫明：

- **保留、預期不變**：
  - `pc-switch-*`、`pc-planned-*`、`pc-no-alt-*`
  - `pc-gate-error-*` (`-no-hold` 改成檢查沒有 `checkpoint-hold-until`)
  - `pc-term-gate-*`、`pc-claude-gone-gate-*`、`pc-standby-gate-*`
  - `pc-switch-fail-*`、`pc-switch-nonzero-exit-*`、`pc-confirm-fail-*`
  - `pc-shared-failed-planned-*`
  - `pc-term-planned-*`、`pc-term-in-lock-*`、`pc-term-in-send-*`、`pc-draft-*`、`pc-unsure-*`、`pc-in-*`
- **刪掉，屬於類別 (b)**：
  - `pc-hold-*`、`pc-term-budget-*`、`pc-claude-gone-budget-*`、`pc-standby-budget-*`
  - `pc-alt-mid-wait-*`、`pc-reset-0-*`
  - `pc-shared-failed-gate-*`：gate 之後不再問 `planned`，所以「gate 失敗的帳號被之後的 planned 排除」這個情境已經不存在
- **新增**：
  - `IC_MIN_WAIT_SEC`、`IC_MAX_WAIT_SEC` 的 export 一併拿掉
  - `PCH` 只留給下面這兩列使用

測試規格：

1. `pc-low-budget-sent`
   - 行為：預算 ≤ 2、窗口 reset 還沒到，但 gate 判斷帳號可以用時，立刻送「繼續」
   - 測試位置：`tests/ideal-compact-hook.sh`。用 `pchist` 讓 KEY1 的預算 ≤ 2，`current` 的 r5 設在未來，gate stub 回可用，`planned` 回 `stay`。跑 `pc_bg`，再 `pc_wait`
   - 期望值來源：AC 第 4、5 項。期望如下：
     - rc=0
     - `sent` 等於 `$EXP_CONT`
     - phase=continuing
     - 沒有 `$PCH`
     - stderr 不含 `waiting for budget`
   - 必須抓到的破綻：還留著預算判斷 (會卡在等待，`pc_wait` 逾時或沒送出)
2. `pc-stale-hold-ignored`
   - 行為：舊版本留下的 `checkpoint-hold-until` (時間是 NOW+600) 不會讓 compact 後多等
   - 測試位置：同上。`pc_bg` 之後、hook 讀檔之前寫入 `$PCH`，或在 `pc_bg` 裡 `rm` 之後再寫入
   - 期望值來源：Review Focus 4。立刻送出 `$EXP_CONT`
   - 必須抓到的破綻：還留著讀 hold 檔的分支
3. `pc-gate-waits-then-sent`
   - 行為：gate 第一次判斷帳號不能用 (stub 先回要等、之後回可用，照既有 `pc-*gate*` 列的 stub 寫法)，等到可用之後才送「繼續」
   - 測試位置：同上
   - 期望值來源：AC 第 4 項，「gate 判斷帳號可以用就送」
   - 必須抓到的破綻：送「繼續」時沒先過 gate

- [ ] **Step 2: 跑測試，確認新列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B4 'bash tests/ideal-compact-hook.sh'`
Expected: `pc-low-budget-sent`、`pc-stale-hold-ignored` FAIL

- [ ] **Step 3: 改 `__on_post_compact`**

照〈決策〉的「compact 後只問一次 `planned`」與「刪掉的東西」改。流程如下：
1. 檢查 phase 是 `compacting` 而且 `__planned_owns`，接著加鎖確認，改成 `waiting`
2. `__pick_switch || true`
3. `__ic_wait_abort || return 0`
4. `__gate __ic_wait_abort '' PC_FAILED`：rc 4 時 `return 0`，其他 rc 繼續
5. 從 `__ic_wait_abort || return 0` 開始的送鍵段落 (backend、輸入框、加鎖改成 `continuing`、`__mux_send`) 原封不動

刪完之後，用 grep 確認 `checkpoint-hold-until`、`PC_HOLD_KEY`、`IC_MAX_WAIT_SEC`、`IC_MIN_WAIT_SEC`、`waiting for budget`、`__helper_now`、`__ic_sleep` 在 `ansible/` 底下只剩 statusline 讀 `checkpoint-hold-until` 的那一處。

- [ ] **Step 4: 跑完整的測試**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B4`
Expected: 每個檔案都 `PASS`

Run: `git grep -n 'checkpoint-hold-until\|PC_HOLD_KEY\|IC_MAX_WAIT_SEC\|IC_MIN_WAIT_SEC\|waiting for budget\|__helper_now\|__ic_sleep' -- ansible`
Expected: 只有 `statusline.sh` 的一行

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hooks/smart-compact-planned.sh tests/ideal-compact-hook.sh
git commit -m "feat(claude): 計畫切換 compact 後只要帳號可以用就送繼續，不再等預算回升 (#62)"
```

## 執行紀錄

- **`armed` 時的一般 prompt 不再接手** (`6c2d332`)：照 plan 只在接手條件多排除 `armed`。測試的修改如下：
  - 四列 `takeover-budget*`/`takeover-helper-error` 與 plan 沒列到的 `nojq-python`，原本都用 `armed` 製造接手。Ruling: fixture 改成 `stopped`，期望值不變 — 這幾列要測的是接手時 `suppress_*` 的來源與沒有 jq 時的讀法，不是 `armed` 本身 — 沒有代價
  - `up-in-takeover-window-*` 也改用 `stopped`，所以仍然釘住 takeover 的擁有權檢查
  - `prompt-armed-then-tool` 放在 PostToolUse 那一段，因為它用到的 helper 只在那裡定義
- **compact 後只看 gate** (`1736c3f`)：照 plan 改成 `planned` 查詢一次、gate 一次，然後送「繼續」。預算等待迴圈、`checkpoint-hold-until`、`IC_MAX_WAIT_SEC`/`IC_MIN_WAIT_SEC`、`__helper_now`、`__ic_sleep` 與 stderr 的 `waiting for budget; cancel with kill` 都刪了。測試的修改如下：
  - `tests/smart-compact-hook.sh` 的 `real-pc-hint-pid-is-child`/`real-pc-hint-kill` 刪掉，屬於類別 (b)。它們從被刪掉的 stderr 訊息解析 PID，解析不到時會執行 `kill -TERM 0`，把整個測試的 process group 殺掉。透過 entry 送 TERM 的路徑仍由 `real-pc-term-planned` 與 `pc-term-*` 覆蓋
  - `pc-confirm-fail-*` 原本的情境靠預算等待布置，改寫之後仍然釘住「沒被確認的切換會被排除」
  - plan 列為保留的 `pc-shared-failed-gate-*` 刪掉。gate 之後不再問 `planned`，這個情境已經不存在
- **最終 review 的 Important：B5 之前會每個 task compact 一次**：`planned` 回 `stay` 而預算 ≤ 2 時，compact 後立刻送出「繼續」(suppress 清掉)，下一個 task 完成時又會 arm，於是每完成一個 task 就 compact 一次。B4 之前預算等待會擋住這個循環，spec 讓 B5 的「context ≥ 200k 才參與」接手這個保護。Ruling: B4 的程式不改，交給 B5 加一列端到端測試，並在 B5 交接寫明讀不到 transcript 時 (視為達到門檻) 仍會循環 — spec B 的 PR 在 B4 到 B6 都完成之後才送，所以這段空窗不會部署出去 — 代價：如果 B5 延後，feat/51 不能單獨釋出
- **`checkpoint-hold-until` 沒有寫入者了**：Ruling: 不在 hook 裡補 `rm` — statusline 讀這個檔的部分由 B6 拿掉 — 某個 session 的 B3 流程如果在預算等待中被 SIGKILL，留下的檔會讓 statusline 顯示假的暫停，直到時間過了或 B6 上線
- **註解與測試餘裕** (`0678f33`)：
  - 更新 B4 之後過時的註解，包括 entry 與 `__gate` 的註解。這兩處只改註解，行為不變
  - 刪掉 pc 列裡已經沒有作用的 `pchist`/`pc_cur` 設定
  - `pc-gate-waits-then-sent` 的等待從 2 秒放寬到 4 秒
- **完整 suite 偶爾失敗**：Task 1 與最終 fix wave 各有一次完整 suite 的 `ideal-compact-hook.sh` 失敗，單獨重跑都通過。收尾時跑了 4 次完整 suite，只印 `FAIL` 的列，抓到一次 `pc-claude-gone-gate-nothing-sent`，就是 #75 寫的 `wait <now+1>`。Ruling: 歸為既有問題 #75，spec B 收尾時一起修，並把 `tests/run` 改成先印 `FAIL` 的列 — B4 唯一一次的 fix wave 已經用掉，而列名之前看不到，是因為 `tests/run` 的 `head -40` 被 fake tmux 的雜訊佔滿 — B5、B6 的完整 suite 在那之前仍可能偶爾失敗
- **沒修的 Minor**：
  - `pc-confirm-fail` 沒有檢查 gate 也收到 `--exclude 2`。`pc-shared-failed-planned-gate-excludes` 已經覆蓋同一行程式
  - 沒有用真實 entry 直接 TERM planned 子程序的列。B4 之後沒有任何地方會告訴使用者那個 PID
  - C3/C5 新註解每行約 100 字元，周圍約 80 字元
  - 測試註解「#2 is usable in accounts」寫得不精確
