# B6：statusline 顯示流程 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** statusline 的第三行在流程進行中都顯示目前的 phase，包括沒有 ledger 的 session 與強制切換，而在等可用帳號時不加 `[waiting]`。

**Architecture:**
- `common-helpers.sh` 的 `__phase_display` 改成也回傳強制流程的 phase。強制流程的逾時規則從 `smart-compact-forced.sh` 的 `__hw_expired` 搬進 `common-helpers.sh`，兩邊共用
- `statusline.sh` 的第三行拆成兩種：有可讀的 ledger 時格式照舊，沒有時只印 phase 的部分，而且不呼叫 helper
- `statusline.sh` 不再讀每個 session 的 `checkpoint-hold-until`

**Tech Stack:** bash

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-merge-design.md#statusline`

**Ticket:** #64
**Base:** feat/51-smart-compact-merge

## Acceptance criteria (逐字取自 #64)

- [ ] 第三行在 phase 不是 `standby` 時一律顯示。有 ledger 時格式照舊，沒有 ledger 時只顯示 phase 的部分
- [ ] 強制流程的 phase 也顯示
- [ ] phase 是 `waiting` 而原因是在等可用帳號時，第三行不加 `[waiting]`，由 `⏸ Paused` 那一行說明
- [ ] 沿用 statusline 測試的做法
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- **行為不變**：除了 spec〈statusline〉一節，statusline 與 hook 對使用者看得到的行為都不變。基準是 feat/51 目前的程式 (B5 之後)
- **statusline 只讀**：不加鎖、不寫狀態檔，與現在一樣
- **沒有 ledger 的 session 不多花 cswap 呼叫**：helper 的 `current`/`accounts` 只在有可讀的 ledger 時才問，與現在一樣
- **可以改的測試預期**：`tests/statusline-ideal-compact.sh` 的 2、3 (沒有 ledger 原本不印第三行)、9b (強制流程的 phase 原本不顯示)、14 (`checkpoint-hold-until`)，以及原本顯示 `[waiting]` 的列。`tests/common-helpers.sh` 的 `display-forced*`。每一處都要在 report 寫明
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改
- **測試只在 Docker 裡跑**：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`，不帶指令時跑 `bash tests/run`
  - worktree 是 bind mount 進 container 的，跑測試時不能改檔。mutant 要一個一個做：改、跑、還原，並用 `git diff --quiet` 確認還原了
  - `tests/run` 失敗時只印前 40 行，常被 fake tmux 的雜訊佔滿。要看列名時，單獨跑那個檔並 `grep '^FAIL'`
  - `pc-*gate*` (#75)、`sig-race-rc-is-flows` (#78) 偶爾失敗是既有問題，失敗時重跑一次，並寫進 report
  - `tests/common-helpers.sh` 的 `ctx-producers-stopped-*` 與 `ctx-parser-exits-at-first-answer-python3` 用全域的 `pgrep`/`pkill`，只能在 container 裡跑
- 絕不在這台機器上跑 hook、cswap、statusline 或 role

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **「沒有 ledger」**：state 沒有 `ledger`，或 `ledger` 指的檔讀不到。兩者都只印 phase 的部分
- **phase 的部分**：`[<phase>]`，後面照現在的順序接 ` skip`、` suppressed`、` · input box check failed`。`📋 N left · budget n` 與 ` · no auto-compact: no tmux/screen` 都要靠 ledger 與預算，所以不印。顏色用一般色 (預算的警告色要靠預算)
  Ruling: 旗標跟著 phase 印 — 它們描述的是這次流程，不是 plan — 代價：使用者想看的只有 phase 時多幾個字
- **沒有 ledger 時哪些情況印第三行**：phase 部分的文字不是空的才印。也就是 phase 是 `standby`、或 phase 是 `waiting` 而沒有旗標時，不印第三行。有 ledger 時照舊，`standby` 也印 (預算一直顯示)
- **`waiting` 一律不加標籤**：B4 之後計畫流程的 `waiting` 只代表「等 gate 判斷帳號可以用」，強制流程的 `waiting` 是 compact 之後等可用的帳號，兩者都是在等可用帳號，所以 B6 對兩種 `waiting` 都不加 `[waiting]`。spec C 會加上「等其他 session compact」這種 `waiting`，它的標籤由 C7 處理
  Ruling: `waiting` 不看 `⏸ Paused` 那一行有沒有出現，一律不加 — 判斷「原因」的唯一資料就是 phase 本身，而 gate 的暫停檔可能剛好過期或還沒寫 — 代價：gate 已經放行、流程還沒離開 `waiting` 的幾秒內，第三行看不出它在等
- **強制流程的過期**：`__phase_display` 對強制流程的 phase 套用強制流程自己的逾時規則 (`stopping` 超過 `SMART_COMPACT_STOPPING_TTL_SEC`、`compacting` 超過 `SMART_COMPACT_COMPACT_TTL_SEC`、`waiting` 的 PostCompact process 不在了)，過期就顯示 `standby`，與計畫流程的處理方式一致。規則搬進 `common-helpers.sh` 成為 `__forced_expired <now> <phase> <phase_at> <pc_pid>`，`smart-compact-forced.sh` 的 `__hw_expired` 改成呼叫它，行為不變。`pc_pid` 是空字串或 `0` 都代表沒有
  Ruling: 共用一個函式而不是在 statusline 複製一份 — 兩份逾時規則會分岔 — 代價：強制流程的 hook 多一層函式呼叫
- **`checkpoint-hold-until`**：`statusline.sh` 只讀全機的 `hwap-hold-until`。舊版本留下的 `checkpoint-hold-until` 檔不讀也不刪，重開機時跟 `/tmp` 一起清掉

## Review Focus

1. **舊版本留下、時間還沒到的 `checkpoint-hold-until`**：statusline 不能顯示 `⏸ Paused`。Task 1 一列
2. **強制流程在 `compacting` 時 session 被殺掉** (PostCompact 沒來)：超過 900 秒後第三行不能一直顯示 `[compacting]`。Task 1 一列
3. **沒有 ledger 的 session 在流程進行中**：helper 的 `current`/`accounts` 不能被呼叫 (每次 statusline 刷新都會多一次 cswap)。Task 1 一列
4. **計畫流程的 `waiting` 有 ledger**：第三行要保留 `📋 N left · budget n`，只拿掉 `[waiting]`。Task 1 一列
5. **`kind=forced` 但 phase 是計畫流程才有的 (例如 `armed`)**：這是沒人擁有的狀態，照 `__planned_owns` 的規則算計畫流程的 phase 顯示。Task 1 一列

## 參考

- **B4 交接**：#64 的 comment (`checkpoint-hold-until` 沒有寫入者、計畫流程的 `waiting` 只代表等 gate、擁有者判斷)
- **擁有者判斷**：`common-helpers.sh` 的 `__planned_owns`、`__forced_owns`
- **現行顯示**：`statusline.sh` 的第三行 (檔案最後一段) 與 `⏸ Paused` 那一段，`common-helpers.sh` 的 `__phase_display`
- **現行測試**：`tests/statusline-ideal-compact.sh` (`state`、`hist`、`render`、`line3_is` 這幾個 helper)，`tests/common-helpers.sh` 的 `display-*` 列

---

### Task 1: 第三行顯示所有流程的 phase

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`__phase_display`，新增 `__forced_expired`)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh` (`__hw_expired` 改成呼叫 `__forced_expired`)
- Modify: `ansible/roles/claude_code/files/statusline.sh` (`⏸ Paused` 那一段、第三行)
- Test: `tests/common-helpers.sh`、`tests/statusline-ideal-compact.sh`

**Interfaces:**
- Consumes: `__state_read`、`__planned_owns`、`__forced_owns`、`__phase_ttl_check`、`SMART_COMPACT_STOPPING_TTL_SEC`、`SMART_COMPACT_COMPACT_TTL_SEC`
- Produces:
  - `__forced_expired <now> <phase> <phase_at> <pc_pid>`：回 0 表示過期 (規則見〈決策〉)，其他 phase 回 1，不印東西
  - `__phase_display <session_dir> <now>`：計畫流程擁有時照舊 (過期的顯示 `standby`)，強制流程擁有時回傳它的 phase (過期的顯示 `standby`)，沒有狀態檔時 `standby`。仍然在 subshell 裡讀，不改呼叫端的 `IC_*`

- [ ] **Step 1: 寫失敗的測試**

`tests/common-helpers.sh`：`display-forced`、`display-forced-old` 改成新的期望，並新增下面幾列。

1. `display-forced-live`
   - 行為：強制流程的 phase 照實顯示
   - 測試位置：`tests/common-helpers.sh`。`kind=forced`，phase 分別是 `queued`、`stopping`、`compacting`、`waiting` (`pc_pid` 是測試自己的 PID)，`phase_at` 是現在
   - 期望值來源：AC「強制流程的 phase 也顯示」。印出各自的 phase
   - 必須抓到的破綻：強制流程擁有時仍回 `standby`
2. `display-forced-expired`
   - 行為：強制流程過期的 phase 顯示 `standby` (Review Focus 2)
   - 測試位置：同上。`stopping` 的 `phase_at` 是 121 秒前，`compacting` 是 901 秒前，`waiting` 的 `pc_pid` 是一個已經結束的 process
   - 期望值來源：〈決策〉強制流程的過期，常數 120 與 900。三列都印 `standby`
   - 必須抓到的破綻：套用計畫流程的逾時表 (`stopping` 不在裡面)，或完全不檢查
3. `display-forced-queued-no-ttl`
   - 行為：`queued` 不會過期
   - 測試位置：同上，`queued` 的 `phase_at` 是一天前
   - 期望值來源：`__hw_expired` 現行規則 (`queued` 沒有逾時)。印 `queued`
   - 必須抓到的破綻：把 `queued` 也套上逾時
4. `forced-expired-shared`
   - 行為：`__forced_expired` 的邊界
   - 測試位置：同上。`stopping` 剛好 120 秒前 (不過期) 與 121 秒前 (過期)，`pc_pid` 是空字串與 `0` 時的 `waiting` (過期)
   - 期望值來源：現行 `__hw_expired` 用 `-gt`。分別回 1、0、0、0
   - 必須抓到的破綻：用 `-ge`，或把 `0` 當成一個活著的 PID

`tests/statusline-ideal-compact.sh`：9b、14 照新的期望改寫，並新增下面幾列。每列都用既有的 `state`/`hist`/`render`/`line3_is`。

5. `forced phase shown` (9b 改寫)
   - 行為：有 ledger 時強制流程的 phase 接在預算後面
   - 測試位置：`tests/statusline-ideal-compact.sh` 9b。`kind=forced`，phase 是 `queued`、`stopping`、`compacting`
   - 期望值來源：AC。`📋 2 left · budget 9 [queued]`，其他兩個同樣格式
   - 必須抓到的破綻：只顯示計畫流程的 phase
6. `waiting has no label`
   - 行為：`waiting` 不加標籤，預算照舊 (Review Focus 4)
   - 測試位置：同上。`waiting` 分別配 `kind=planned` 與 `kind=forced` (`pc_pid` 活著)，都有 ledger
   - 期望值來源：AC 第三項與〈決策〉`waiting` 一律不加標籤。`📋 2 left · budget 9`
   - 必須抓到的破綻：只對其中一種 `waiting` 拿掉標籤，或連預算一起拿掉
7. `forced compacting expired`
   - 行為：超過 900 秒的強制 `compacting` 不顯示 (Review Focus 2)
   - 測試位置：同上，`phase_at` 是 1000 秒前
   - 期望值來源：〈決策〉強制流程的過期。`📋 2 left · budget 9`
   - 必須抓到的破綻：statusline 直接用 state 的 phase，不經過 `__phase_display`
8. `no ledger: phase only` (改寫 2)
   - 行為：沒有 ledger 時只印 phase 的部分
   - 測試位置：同上，第 2 組。沒有 `ledger` 欄位，phase 分別是 `armed` (計畫) 與 `compacting` (強制)，再加一列 `armed` 配 `skip=1 suppress=1`
   - 期望值來源：AC 第一項與〈決策〉phase 的部分。`[armed]`、`[compacting]`、`[armed] skip suppressed`
   - 必須抓到的破綻：沒有 ledger 時整行不印 (現行行為)，或印出 `📋`/`budget`
9. `no ledger: no helper calls`
   - 行為：沒有 ledger 時不問 helper 的 `current`/`accounts` (Review Focus 3)
   - 測試位置：同上，第 2 組既有的 `no ledger: no current/accounts call` 保留，phase 是 `armed`，現在第三行會印出來
   - 期望值來源：Global Constraints「沒有 ledger 的 session 不多花 cswap 呼叫」。`CALLS` 裡沒有 `current`、`accounts`
   - 必須抓到的破綻：先問 helper 再判斷有沒有 ledger
10. `no ledger: standby and waiting print nothing`
    - 行為：沒有 ledger 而沒有東西可印時不多一行
    - 測試位置：同上。沒有 `ledger`，phase 分別是 `standby` 與 `waiting` (強制，`pc_pid` 活著)
    - 期望值來源：〈決策〉沒有 ledger 時哪些情況印第三行。輸出只有兩行
    - 必須抓到的破綻：印出空的第三行
11. `unreadable ledger: phase only` (改寫 3)
    - 行為：ledger 指的檔讀不到時當作沒有 ledger
    - 測試位置：同上，第 3 組。phase 是 `armed`
    - 期望值來源：〈決策〉「沒有 ledger」。`[armed]`
    - 必須抓到的破綻：讀不到的 ledger 讓整行消失
12. `forced-kind with a planned phase`
    - 行為：`kind=forced` 配 `armed` 照計畫流程顯示 (Review Focus 5)
    - 測試位置：同上，有 ledger
    - 期望值來源：`__planned_owns` (phase 不是強制流程的就歸計畫流程)。`📋 2 left · budget 9 [armed]`
    - 必須抓到的破綻：看到 `kind=forced` 就當成強制流程，結果不顯示或顯示 `standby`
13. `session hold file ignored` (改寫 14)
    - 行為：`checkpoint-hold-until` 不再被讀 (Review Focus 1)
    - 測試位置：同上，第 14 組。session 目錄裡有時間還沒到的 `checkpoint-hold-until`，helper 不說 `wait`
    - 期望值來源：B4 交接 (#64 的 comment)。輸出沒有 `Paused`
    - 必須抓到的破綻：仍讀 session 的暫停檔。全機的 `hwap-hold-until` 那一列保留，確認拿掉的只有 session 的檔

- [ ] **Step 2: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/common-helpers.sh 2>&1 | grep -E "^FAIL"; bash tests/statusline-ideal-compact.sh 2>&1 | grep -E "^(FAIL|not ok)"'`
Expected: 上面 1 到 13 的列失敗 (3、4 這類現行程式剛好符合的列除外)，其他列通過

- [ ] **Step 3: 實作**

- `common-helpers.sh`：新增 `__forced_expired`，改 `__phase_display`，更新它的註解
- `smart-compact-forced.sh`：`__hw_expired` 改成 `__forced_expired "$(date +%s)" "$HW_phase" "$HW_phase_at" "$HW_pc_pid"`，註解說明規則在哪裡
- `statusline.sh`：
  - `⏸ Paused` 那一段只讀 `hwap-hold-until`，更新註解
  - 第三行：先判斷 ledger 可不可讀。可讀時照舊，但 `waiting` 不加 `[...]`。不可讀時組 phase 的部分，不呼叫 helper，文字不是空的才印
  - 更新第三行開頭的註解 (現在寫的是「只在有 ledger 時」)

- [ ] **Step 4: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS (#75、#78 偶爾失敗時重跑一次並寫進 report)

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/common-helpers.sh ansible/roles/claude_code/files/hooks/smart-compact-forced.sh ansible/roles/claude_code/files/statusline.sh tests/common-helpers.sh tests/statusline-ideal-compact.sh
git commit -m "feat(claude): statusline 在流程進行中都顯示 phase，包括強制切換與沒有 ledger 的 session (#64)"
```

## 執行紀錄

- **第三行顯示所有流程的 phase** (`e484bac`)：照 plan 做。`__hw_expired` 的規則搬進 `common-helpers.sh` 成為 `__forced_expired`，強制流程的 hook 改成呼叫它。`__hw_read` 本來就把 `pc_pid=0` 讀成空字串，所以 hook 的行為沒變。`⏸ Paused` 那一段只剩全機的 `hwap-hold-until`，原本迴圈兩個檔的 `for` 改成一個 `if`
- **兩個流程都不擁有的 phase** (`74b6ecd`)：`kind=forced` 配計畫流程才有的 phase (例如 `to-compact`) 照 Review Focus 5 顯示，但 `__phase_ttl_check` 遇到它會直接返回，所以過期了也一直顯示。Task review 的 Codex 抓到之後，`__phase_display` 在自己的 subshell 裡把它當成計畫流程，套用計畫流程的逾時，仍然不寫檔
- **沒有 ledger 的 standby** (`74b6ecd`)：第一版在沒有 ledger、phase 是 `standby` 時，殘留的 `skip`/`suppressed`/`· input box check failed` 會單獨印成第三行。Ruling: 沒有可讀的 ledger 而 phase 是 `standby` 時一律不印第三行，旗標也不印 — AC 寫的是「phase 不是 `standby` 時」才一律顯示，而 B6 之前沒有 ledger 的 standby 不印，行為不變優先 — 代價：沒有 ledger 的 session 看不到殘留的 `suppressed`/`skip`
- **少讀一次狀態檔** (`74b6ecd`)：statusline 自己讀到的 phase 已經是 `standby` 時，不再呼叫 `__phase_display`，結果相同
- **沒修的 Minor**：
  - 沒有 ledger、phase 是 `waiting` 而有旗標時，第三行只有旗標。只有 `input box check failed` 時這一行以 `·` 開頭
  - 測試檔仍叫 `tests/statusline-ideal-compact.sh`，開頭的說明也還是舊名
  - 兩個流程都不擁有的 `armed` 沒有逾時，會一直顯示到有東西改寫狀態檔。計畫流程自己的 `armed` 也沒有逾時，而正常的寫入不會產生這種組合
  - `__planned_owns` 的註解寫「強制流程不擁有的 phase 都算」，但程式對兩邊都不擁有的 phase 回 false。這段註解不是這次改的
  - 強制流程的 `queued` 不會過期，session 在 `queued` 時被殺掉，之後 statusline 會一直顯示 `[queued]`，直到強制流程的 hook 改寫它。這跟 hook 自己的規則一致
