# B5：context ≥ 200k 才參與 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** context 不到 200k 的 session，不進入計畫切換的 `armed`，也不進入強制切換的 `queued`。強制切換因為 context 不足而不啟動時，照現行做法直接切帳號。

**Architecture:**
- `common-helpers.sh` 新增一個常數，以及一個從 transcript 結尾往回讀、判斷 context 是否達到門檻的函式
- 計畫流程在 standby → `armed` 的條件加上這個判斷
- 強制流程的 `__hw_start` 用它取代 `__hw_has_history`，`armed`/`stopped` 的升級也會經過這裡

**Tech Stack:** bash、`tac`、jq (沒有時用 python3)

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-merge-design.md#行為的改變-只有這幾項` (第三項〈參與條件改成 context ≥ 200k〉)

**Ticket:** #63
**Base:** feat/51-smart-compact-merge

## Acceptance criteria (逐字取自 #63)

- [ ] 門檻 200000 是具名常數
- [ ] context = transcript 裡主對話 (排除 sidechain) 最後一筆 assistant 紀錄的 `input_tokens`、`cache_read_input_tokens`、`cache_creation_input_tokens` 之和
- [ ] 最後一個 compact 邊界之後還沒有 assistant 紀錄：視為小於門檻。讀不到 transcript：視為達到門檻
- [ ] 計畫流程進入 `armed`、強制流程進入 `queued` 都要求達到門檻。強制流程因為不足而不啟動時，照現行做法直接切帳號
- [ ] 取代 hwap 現行的「上次 compact 後有 assistant 回覆」條件
- [ ] 測試涵蓋 199999 與 200000、compact 後沒有 assistant、讀不到 transcript
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- **行為不變**：除了 spec〈行為的改變〉第三項，hook 對使用者看得到的行為都不變，包括 stdout、送出的按鍵、cswap 呼叫、exit code 與狀態檔。基準是 feat/51 目前的程式 (B4 之後)
- **可以改的測試預期**：只有「context 達不達門檻」會改變結果的列，例如原本的 `no-history`、`history-*`。每一處都要在 report 寫明
- **共用的狀態** (B3)：計畫流程改 phase 之前檢查 `__planned_owns`。寫入一律在鎖裡重讀、修改、寫回，持鎖期間不讀 transcript、不呼叫 helper 或 cswap
- **不動的東西**：
  - gate、hwap-helper、entry、statusline
  - 已經 `armed` 之後的處理 (取消、跟著帳號與窗口走)
  - `stopped` 收到 idle_prompt 之後的決定
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改
- **測試只在 Docker 裡跑**：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`，不帶指令時跑 `bash tests/run`
  - worktree 是 bind mount 進 container 的，跑測試時不能改檔。mutant 要一個一個做：改、跑、還原，並用 `git diff --quiet` 確認還原了
  - `tests/run` 失敗時只印前 40 行，常被 fake tmux 的雜訊佔滿。要看列名時，單獨跑那個檔並 `grep '^FAIL'`
  - `pc-*gate*` (#75) 與 `sig-race-rc-is-flows` (#78) 偶爾失敗是既有問題，失敗時重跑一次，並寫進 report
- 絕不在這台機器上跑 hook、cswap 或 role

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **略過 usage 全是 0 的 assistant 紀錄**：Ruling: Claude Code 會寫入 `message.model` 為 `<synthetic>`、三個欄位都是 0 的 assistant 紀錄 (例如「No response requested.」，或用量到上限、訂閱不能用時的錯誤訊息，在本機的 transcript 實際看過)。往回找時跳過三個欄位和為 0 的紀錄，取再往前一筆有用量的 — spec 要的是「目前的 context 大小」，合成的紀錄不代表 context；如果照字面取它，帳號剛碰到上限、最需要強制切換的那一刻，context 會被算成 0，強制切換就不會啟動 — 代價：compact 邊界之後如果只有合成紀錄，仍算「邊界之後還沒有 assistant」，也就是小於門檻
- **怎麼讀 transcript**：transcript 可能有好幾十 MB，而 PostToolUse 每個 tool call 都會跑，所以用 `tac` 從結尾往回讀，碰到第一個答案就停：
  - 一行含 `"subtype":"compact_boundary"`：還沒找到有用量的 assistant 紀錄就碰到它，結果是「邊界之後沒有」
  - 一行含 `"type":"assistant"`，但不含 `"isSidechain":true`：用 jq (沒有時 python3) 解析這一行，取 `.message.usage` 三個欄位的和。和大於 0 就是答案，等於 0 就繼續往前找
  - 其他行跳過

  字串比對只用來挑出候選行，數字一律用 JSON 解析，因為 `usage` 裡可能有巢狀的同名欄位
- **函式介面**：`__context_ready <transcript_path>` 放在 `common-helpers.sh`
  - 回 0：達到門檻 (≥ `SMART_COMPACT_MIN_CONTEXT`)、讀不到 transcript (不存在或不可讀)，或 jq 與 python 都沒有
  - 回 1：小於門檻，或邊界之後沒有 assistant 紀錄
  - 檔案存在、可讀，但整份檔案都沒有 assistant 紀錄也沒有邊界 (全新的 session) 時，回 1
- **常數**：`SMART_COMPACT_MIN_CONTEXT=200000` 放在 `common-helpers.sh` 開頭的常數區
- **呼叫時機**：
  - 計畫流程：在加鎖之前算一次 (持鎖期間不讀 transcript)，只用在 standby → `armed` 的條件上。已經 `armed` 的流程不會因為 context 降下來而取消
  - 強制流程：在 `__hw_start` 原本呼叫 `__hw_has_history` 的位置，換成 `__context_ready`，並刪掉 `__hw_has_history`。回 1 時 `__hw_start` 回 1，呼叫端照現行做法直接切帳號
- **讀不到 transcript 的循環**：AC 規定讀不到時視為達到門檻，所以 B4 交接提到的「每個 task compact 一次」在這種情況仍會發生。照 AC 不另外處理，寫進 resolution comment

## Review Focus

1. **帳號剛碰到上限，transcript 最後一筆是合成的錯誤訊息** (usage 全是 0)：前一筆真正的 assistant 紀錄有 300k，強制切換要照常啟動。Task 1 一列，Task 2 一列端到端
2. **B4 交接的循環** (#63 的 comment)：計畫流程 compact 完、`planned` 回 `stay`、送出「繼續」，預算 ≤ 2。接著完成一個 task，這時 context < 200k，結果必須停在 standby，不 arm。Task 2 一列
3. **subagent 的紀錄在主 transcript 的最後** (`isSidechain:true`，用量很大)：不能算進 context。Task 1 一列
4. **計畫流程已經 `armed`，之後 context 因為別的原因變小**：不取消，維持 `armed`。Task 2 一列
5. **`armed`/`stopped` 時強制切換的條件成立，但 context 不到門檻**：不升級，計畫流程的 phase 原封不動，gate 直接切帳號。Task 2 一列

## 參考

- **B4 交接**：#63 的 comment
- **B3 交接**：#62 的 comment，說明共用狀態與擁有者判斷
- **現行條件**：`smart-compact-forced.sh` 的 `__hw_has_history`，以及 `tests/hwap-compact-flow.sh` 的 `no-history`、`history-*` 列
- **transcript 的格式** (本機實際看過的樣子)：
  - assistant：`{"type":"assistant","isSidechain":false,"message":{"model":"…","role":"assistant","usage":{"input_tokens":2,"cache_read_input_tokens":335197,"cache_creation_input_tokens":626,"output_tokens":534},…}}`
  - 邊界：`{"type":"system","subtype":"compact_boundary",…}`
  - 合成紀錄：`"model":"<synthetic>"`，三個欄位都是 0

---

### Task 1: `__context_ready` 與門檻常數

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (常數區，以及新函式)
- Test: `tests/common-helpers.sh`

**Interfaces:**
- Produces: `SMART_COMPACT_MIN_CONTEXT=200000`；`__context_ready <transcript_path>`，回 0 表示達到門檻或讀不到，回 1 表示小於門檻或邊界之後沒有 assistant 紀錄，不印任何東西

- [ ] **Step 1: 寫失敗的測試**

在 `tests/common-helpers.sh` 用 helper 組 transcript：一個函式寫出一行 assistant 紀錄 (`isSidechain`、三個欄位都可以指定)，另一個寫出邊界行。

測試規格：

1. `ctx-200000-ready`
   - 行為：剛好達到門檻
   - 測試位置：`tests/common-helpers.sh`。最後一筆 assistant 的三個欄位是 `2 199372 626`，和為 200000
   - 期望值來源：AC「200000」。回 0
   - 必須抓到的破綻：用 `>` 而不是 `>=`
2. `ctx-199999-below`
   - 行為：差 1 就不到
   - 測試位置：同上，三個欄位是 `1 199372 626`
   - 期望值來源：AC。回 1
   - 必須抓到的破綻：只看其中一兩個欄位
3. `ctx-sum-of-three`
   - 行為：三個欄位都算進去
   - 測試位置：同上。三列，每列只有一個欄位是 200000，另外兩個是 0
   - 期望值來源：AC「三個欄位之和」。三列都回 0
   - 必須抓到的破綻：漏掉某一個欄位
4. `ctx-last-wins`
   - 行為：取最後一筆，不是最大的一筆
   - 測試位置：同上。前一筆 300000，最後一筆 1000
   - 期望值來源：AC「最後一筆」。回 1
   - 必須抓到的破綻：取第一筆或最大值
5. `ctx-after-boundary-none`
   - 行為：邊界之後還沒有 assistant 紀錄
   - 測試位置：同上。邊界之前有 300000 的紀錄，邊界之後只有 user 紀錄
   - 期望值來源：AC。回 1
   - 必須抓到的破綻：越過邊界往前找
6. `ctx-after-boundary-found`
   - 行為：邊界之後有一筆夠大的紀錄
   - 測試位置：同上，邊界之後一筆 250000
   - 期望值來源：AC。回 0
   - 必須抓到的破綻：一看到檔案裡有邊界就回 1
7. `ctx-sidechain-ignored`
   - 行為：sidechain 不算 (Review Focus 3)
   - 測試位置：同上。主對話最後一筆 1000，之後一筆 `isSidechain:true` 的 900000
   - 期望值來源：AC「排除 sidechain」。回 1
   - 必須抓到的破綻：把 sidechain 算進去
8. `ctx-synthetic-skipped`
   - 行為：跳過合成紀錄 (Review Focus 1)
   - 測試位置：同上。前一筆 300000，最後一筆 `"model":"<synthetic>"`，三個欄位都是 0
   - 期望值來源：〈決策〉的第一項。回 0
   - 必須抓到的破綻：把合成紀錄當成最後一筆
9. `ctx-only-synthetic-after-boundary`
   - 行為：邊界之後只有合成紀錄
   - 測試位置：同上
   - 期望值來源：〈決策〉第一項的代價。回 1
   - 必須抓到的破綻：跳過合成紀錄時越過了邊界
10. `ctx-unreadable-ready`
    - 行為：讀不到 transcript，分成路徑不存在、空字串、權限 000 三種情況
    - 測試位置：同上，三列。權限 000 的那列要在測試裡確認目前不是 root，是 root 就跳過並印出原因
    - 期望值來源：AC「讀不到：視為達到門檻」。三列都回 0
    - 必須抓到的破綻：讀不到時回 1
11. `ctx-empty-session-below`
    - 行為：檔案存在，但只有 user 紀錄
    - 測試位置：同上
    - 期望值來源：〈決策〉的「函式介面」。回 1
    - 必須抓到的破綻：把它當成讀不到
12. `ctx-nojq-python`
    - 行為：沒有 jq 時用 python 解析，結果一樣
    - 測試位置：同上。照 `tests/common-helpers.sh` 既有的 no-jq 寫法把 jq 移出 PATH，重跑第 1、2 列的 fixture
    - 期望值來源：AC，結果跟有 jq 時一樣
    - 必須抓到的破綻：沒有 jq 時一律回 0
13. `ctx-nested-usage`
    - 行為：`usage` 裡有巢狀的同名欄位 (例如 `"iterations":[{"input_tokens":999999}]`) 時，只算最上層的三個欄位
    - 測試位置：同上，最上層三個欄位的和是 1000
    - 期望值來源：AC 與〈決策〉的「怎麼讀 transcript」。回 1
    - 必須抓到的破綻：用 grep 抓數字

- [ ] **Step 2: 跑測試，確認失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B5 'bash tests/common-helpers.sh'`
Expected: 新的 `ctx-*` 列 FAIL (函式不存在)

- [ ] **Step 3: 實作 `__context_ready` 與常數**

照〈決策〉的「怎麼讀 transcript」與「函式介面」實作。jq 與 python 的選擇方式照 `smart-compact-forced.sh` 的 `__field`。

- [ ] **Step 4: 跑測試**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B5 'bash tests/common-helpers.sh'`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/common-helpers.sh tests/common-helpers.sh
git commit -m "feat(claude): 加上判斷 context 是否達到 200k 的函式 (#63)"
```

---

### Task 2: 兩個流程進入準備階段時都要求達到門檻

**Files:**
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh` (PostToolUse 的 standby → armed 條件)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh` (`__hw_start` 與 `__hw_has_history`)
- Test: `tests/ideal-compact-hook.sh`、`tests/hwap-compact-flow.sh`

**Interfaces:**
- Consumes: `__context_ready <transcript_path>` 與 `SMART_COMPACT_MIN_CONTEXT` (Task 1)
- Produces: 無新介面

- [ ] **Step 1: 改測試**

既有的測試大多用不存在的 `$TP`，也就是讀不到，視為達到門檻，所以預期不變。`hwap-compact-flow.sh` 的 `no-history`、`history-before-boundary`、`history-after-boundary` 改寫成 context 的版本，每一列都要在 report 寫明怎麼改。

測試規格：

1. `arm-below-threshold`
   - 行為：預算 ≤ 2 而且完成一個 task，但 context 199999，不 arm
   - 測試位置：`tests/ideal-compact-hook.sh` 的 PostToolUse arm 段。用既有會 arm 的 fixture，`$TP` 寫入一筆 199999 的紀錄
   - 期望值來源：AC 第 4 項。phase=standby，沒有暫停指示
   - 必須抓到的破綻：計畫流程沒接上門檻
2. `arm-at-threshold`
   - 行為：同上，但 context 200000，照常 arm
   - 測試位置：同上
   - 期望值來源：AC。phase=armed，有暫停指示
   - 必須抓到的破綻：門檻方向反了
3. `armed-stays-below`
   - 行為：已經 `armed`，之後 context 變小，維持 `armed` (Review Focus 4)
   - 測試位置：同上。`armed` 的 fixture，`$TP` 寫入 1000，送出一次完成的事件
   - 期望值來源：〈決策〉的「呼叫時機」。phase=armed
   - 必須抓到的破綻：把門檻也套用到 armed 之後
4. `b4-loop-guard`
   - 行為：B4 交接要求的端到端情境 (Review Focus 2)
   - 測試位置：`tests/ideal-compact-hook.sh`。PostCompact 段用 `planned` 回 `stay`、gate 可用、`pchist` 讓預算 ≤ 2，`pc_bg` 之後 `pc_wait`，確認送出「繼續」。接著送 keyed「繼續」的 UserPromptSubmit，再送一次完成 task 的 PostToolUse，這時 `$TP` 的最後一筆在邊界之後、context 120000
   - 期望值來源：#63 的 comment。最後 phase=standby，沒有暫停指示
   - 必須抓到的破綻：compact 完的下一個 task 又 arm
5. `start-below-threshold`
   - 行為：強制切換的條件成立，但 context 199999，不啟動，直接切帳號
   - 測試位置：`tests/hwap-compact-flow.sh`，取代 `no-history`，用同一個 `fallback` helper
   - 期望值來源：AC 第 4 項。結果跟原本 `no-history` 的預期一樣：直接切帳號，prompt 不被擋
   - 必須抓到的破綻：強制流程沒接上門檻
6. `start-at-threshold`
   - 行為：同上，但 context 200000，正常進入 `queued`
   - 測試位置：同上，取代 `history-after-boundary`
   - 期望值來源：AC。phase=queued
   - 必須抓到的破綻：門檻方向反了
7. `start-after-boundary-none`
   - 行為：邊界之後沒有 assistant 紀錄，直接切帳號
   - 測試位置：同上，取代 `history-before-boundary`。邊界之前是 300000
   - 期望值來源：AC 第 3 項
   - 必須抓到的破綻：越過邊界
8. `start-synthetic-last`
   - 行為：最後一筆是合成的錯誤訊息，前一筆是 300000，進入 `queued` (Review Focus 1)
   - 測試位置：同上
   - 期望值來源：〈決策〉第一項
   - 必須抓到的破綻：把合成紀錄當成最後一筆
9. `up-below-threshold-{armed,stopped}`
   - 行為：`armed`/`stopped` 時強制切換的條件成立，但 context 不到門檻 (Review Focus 5)
   - 測試位置：`tests/hwap-compact-flow.sh` 的 `up-*` 段，用 `UP_FIX` 的 fixture，`$TP` 寫入 1000
   - 期望值來源：AC 第 4 項。計畫流程的欄位全部不變 (照 `up-sendfail-*` 的整份快照比對)，cswap 直接切換
   - 必須抓到的破綻：門檻判斷放在升級之後

- [ ] **Step 2: 跑測試，確認新列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B5 'bash tests/hwap-compact-flow.sh'`，再跑 `'bash tests/ideal-compact-hook.sh'`
Expected: `arm-below-threshold`、`b4-loop-guard`、`start-below-threshold`、`start-synthetic-last`、`up-below-threshold-*` FAIL

- [ ] **Step 3: 接上門檻**

照〈決策〉的「呼叫時機」改兩個流程。計畫流程的判斷在加鎖之前算好，只放進 standby → `armed` 的條件。`__hw_has_history` 刪掉，它上方的註解改成描述新的條件 (context 不到門檻時，compact 省下的重讀量太少，所以直接切帳號)。`__hw_start` 上方列條件的註解也要跟著改。

- [ ] **Step 4: 跑完整的測試**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B5`
Expected: 每個檔案都 `PASS`

Run: `git grep -n '__hw_has_history' -- ansible tests`
Expected: 沒有結果

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hooks tests/ideal-compact-hook.sh tests/hwap-compact-flow.sh
git commit -m "feat(claude): smart compact 只在 context 達到 200k 時進入準備階段 (#63)"
```
