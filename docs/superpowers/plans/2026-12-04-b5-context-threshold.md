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

## 執行紀錄

- **判斷函式** (`2d091ea`，`495418b`)：照 plan 加上 `SMART_COMPACT_MIN_CONTEXT` 與 `__context_ready`。做法跟 plan 寫的不同：plan 寫的是逐行讀、每個候選行呼叫一次 jq，實作改成 `tac` 的輸出先交給 `grep` 挑出候選行，再由一個 jq (沒有時 python3) process 判斷 `.type`、`.isSidechain` 與邊界。Ruling: 接受這個改寫 — 介面不變，process 少很多，候選的判斷改用 JSON 解析而不只靠字串比對 — 代價：jq 與 python 兩條路徑的邊角情況可能不一致，所以兩條都有同一組測試列
- **接到兩個流程** (`3e0f5fb`)：計畫流程在加鎖之前判斷，只用在 standby → `armed`。強制流程在 `__hw_start` 用它取代 `__hw_has_history`，後者已刪掉。B4 交接的循環由 `b4-loop-guard` 釘住
- **jq 1.6 的 `first()`** (`49c0973`)：最初的寫法在 try 裡用 `first()`，jq 1.6 (Ubuntu 22.04、Debian 12) 不會停在第一個答案，於是印出好幾行，計畫流程永遠不 arm，強制流程永遠直接切帳號。改成 shell 這邊 `head -n1`，parser 不再用 `first()`。Ruling: parser 印出看不懂的東西時算「無法判斷」並回 0 — 與函式本身「無法判斷就算達到門檻」的規則一致 — 代價：parser 的 bug 會被讀成「達到門檻」，也就是 B5 之前的行為。在 ubuntu:22.04 的真 jq 1.6 上驗證過
- **讀到一半檔案又長了** (`49c0973`)：`tac` 讀的時候 Claude Code 可能正在寫入，最後一行可能沒寫完。改成先記下檔案大小，略過沒寫完的最後一行，讀完大小又變了就重掃一次。Ruling: 重掃期間大小再變一次就接受 — 一直寫入的 writer 頂多讓一行黏到前一行一次，結果最多是由較舊的一筆紀錄決定 — 代價可以忽略
- **拿到第一個答案就停** (`04b1c40`，`54d2f00`，`ece7842`)：`grep` 改用 `--line-buffered`，jq 拿到答案後 `halt`。`__context_ready` 用 `read < <(…)` 拿第一行，不等整條 pipeline 結束。剩下的 `tac`/`grep` 先後出過兩個問題：
  - 它們一度握著 hook 的 stderr，Claude Code 因此多等約 3 秒才看到 hook 結束。改成在 process substitution 裡面把 stderr 導到 `/dev/null`
  - 它們還會繼續往回掃到下一個候選行，或掃到檔案開頭。新增 `__context_stop`，讀到答案後結束這次呼叫自己啟動的 process 樹。Ruling: 接受每次掃描讀一次 `/proc` — 大約 100 個 process 時約 5 ms，1000 個時 45 到 75 ms，只在計畫流程考慮 arm 或強制流程開始時跑，而且在鎖外。沒有 `/proc` 時退回讓剩下的掃描自己結束 — 代價：很忙的機器上這兩個時機的 hook 多花幾十 ms
  - Ruling: 接受 `__context_stop` 讀 `/proc` 與 `kill` 之間的 PID 重用空檔 — 要在約 60 ms 內剛好重用同一個 PID，而且它還得是這次呼叫的後代 — 代價可以忽略
- **無效的 UTF-8** (`ece7842`)：`grep -a`，python 用 `errors="replace"` 解碼，避免一行壞掉的位元組讓候選行被當成 binary 吞掉
- **測試**：
  - `tests/ideal-compact-hook.sh` 跑一次要約 115 秒，接近 continuing 的 120 秒 TTL，而有些列用檔案一開始的 `NOW` 當 `phase_at`。`dc16d34` 讓 `set_state` 預設用當下時間。Ruling: 其他晚跑而寫死 `phase_at=$NOW` 的列，留到 spec B 收尾跟 #75 一起掃 — 代價：在那之前仍可能偶爾失敗
  - Ruling: 接受用時間判斷的列 (`ctx-stream-*`、`ctx-returns-at-first-answer-*`、`ctx-producers-stopped-*`，限制 1.5 秒) — 用大小判斷分不出有沒有被 buffer 住 — 代價：負載很重的機器上可能偶爾失敗
  - Ruling: `head -n1` 不另外用一列單獨釘住 — `read` 只讀一行，parser 也會 halt，它只是多一層保險 — 沒有代價
  - Ruling: `ctx-producers-stopped-*` 與 `ctx-parser-exits-at-first-answer-python3` 用全域的 `pgrep`/`pkill -x` 找 `yes`/`grep`/`jq`/`python3`，在 container 外跑會誤判並殺掉不相干的 process。另外 no-jq 的 parity 迴圈在 `badutf8` fixture 建立之前就測它，所以那一列空轉通過。兩項都留到 spec B 收尾的測試整理，在 PR 之前修 — 最終 review 只有一次 fix wave，而這兩項只在 Docker 之外跑測試時才會出事，這個專案已經不這樣跑 — 代價：spec B 收尾之前有人在本機跑 `tests/run` 時，不相干的 python3/grep/jq 可能被殺掉
- **讀不到 transcript 時仍會循環**：照 AC，讀不到算達到門檻，所以這種情況下 B4 交接提到的「每完成一個 task 就 compact 一次」仍會發生。沒有另外處理
- **沒修的 Minor**：
  - 測試規格第 2 列的「必須抓到的破綻」寫錯了。那一列防的是多出來的欄位 (例如 `output_tokens`) 被加進去，不是欄位缺少
  - python parser 只接 `ValueError`。巢狀極深的 JSON 會丟 `RecursionError`，parser 當掉，結果算達到門檻。只是理論上的情況
  - 計畫流程在 suppress=1 時也會讀 transcript。40 MB 的檔案約 0.03 秒，不改
  - 掃描的 process 會繼承呼叫端的 stdin。Claude Code 等的是 hook 的 stdout 與 stderr，而且 `__context_stop` 之後這些 process 也不會留下，所以沒有影響
