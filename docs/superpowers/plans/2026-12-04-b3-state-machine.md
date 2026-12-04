# B3：統一成一個狀態機 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** smart compact 每個 session 只剩一個狀態檔與一把鎖。phase 是兩個流程的聯集，並記下流程的種類 (計畫或強制)。計畫切換準備到一半碰到強制切換的條件時，直接升級成強制切換，兩個流程之間的交會點全部刪除。

**Architecture:** B2 的 entry 與兩個平行執行的流程檔都保留，兩者改為共用一個狀態檔 `smart-compact-state` 與它的鎖。哪個流程擁有目前的 phase 由新的 `kind` 欄位決定：
- **計畫流程**：只動自己擁有的 phase。強制流程擁有 phase 時，它當成 standby 讀，而且不改 phase
- **強制流程**：透過 `__hw_read`/`__hw_write` 這層轉換讀寫同一個檔。計畫流程擁有的 phase 在它看來是 idle，寫回時不蓋掉計畫流程的欄位

hwap 讀 ideal-compact phase、設 `IC_skip` 的交會點，換成在同一把鎖下把 phase 從 `armed`/`stopped` 直接改成 `queued`。

**Tech Stack:** bash、jq (沒有時用 python3)

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-merge-design.md#狀態phase-加上流程的種類` (另見同一份 spec 的〈一支 hook、一個狀態檔、一把鎖〉第 3、4 項、〈改名〉第一項，以及〈Testing Decisions〉)

**Ticket:** #61
**Base:** feat/51-smart-compact-merge

## Acceptance criteria (逐字取自 #61)

- [ ] 每個 session 一個狀態檔、一把鎖，被擋下的多行 prompt 仍然另存一個檔
- [ ] phase 是兩邊的聯集，進入準備階段時記下流程的種類 (計畫或強制)
- [ ] `armed` 或 `stopped` 時 gate 判斷要切換而且強制切換的啟動條件成立，直接轉成 `queued`、種類改成強制，不再設 `IC_skip`
- [ ] compact 後：強制流程照 hwap 現行規則送鍵，計畫流程送「繼續」(同現行)
- [ ] 新版本不讀舊版本的狀態檔
- [ ] 兩個狀態機的交會點程式碼刪除
- [ ] 新增升級情境的測試，其餘測試的預期除了狀態檔的名稱與欄位之外不變
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- **行為不變**：除了〈決策〉列出的改變之外，hook 對使用者看得到的行為 (stdout、送出的按鍵、cswap 呼叫、exit code) 不變
  - 現行行為以 `docs/superpowers/specs/2026-12-03-smart-compact-baseline.md` 為準，但 spec A 之後的程式已經是新的基準 (#60 的第一則 comment)
- **可以改的測試預期**：
  - 狀態檔、鎖、prompt 檔、歷史檔的名稱
  - 新的欄位：`kind`，以及強制流程的欄位搬進同一個檔
  - 強制流程的 `idle` 寫成 `standby`
  - 測交會點的那幾列改成升級情境
  
  每一處都要在 report 寫明屬於哪一類
- **檔名** (spec〈改名〉第一項)：
  - 狀態檔 `$SDIR/smart-compact-state`，鎖 `$SDIR/smart-compact-state.lock`
  - 被擋下的 prompt `$SDIR/smart-compact-prompt`
  - 每個 repo 的歷史檔 `<project dir>/smart-compact-history`，鎖 `smart-compact-history.lock`
  - `turn_start`、`turn_stop`、`checkpoint-hold-until`、全機共用的 `hwap-hold-until` 不改名 (不是 smart compact 的狀態，statusline 與 gate 共用)
- **新版本不讀舊檔**：`ideal-compact-state`、`hwap-compact-state`、`hwap-compact-prompt`、`ideal-compact-history` 一律不讀、不刪、不搬
- **不動的東西**：B2 的 entry `hooks/smart-compact.sh` 的分派、合併與訊號處理不改。gate (`__gate`) 與 hwap-helper 不改
  - 變數前綴 `IC_*`、`HW_*` 與測試的環境變數 (`IC_TMP_BASE` 等) 不改名，改名留給之後
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改
- **測試只在 Docker 裡跑**：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`，不帶指令時跑 `bash tests/run`。測試只用 `tests/fakes/`。`pc-*gate*` 那幾列偶爾因時間失敗是既有問題 (#75)，失敗時重跑一次並寫進 report
- 絕不在這台機器上跑 hook、cswap 或 role

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **保留 B2 的兩個平行流程，只統一狀態**：Ruling: entry 與兩個流程檔都留著，兩者共用一個狀態檔與一把鎖 — 改寫成單一程序的話，要處理 exit 外漏、`__LOCK_FD` 只有一格、同名函式、UserPromptSubmit 的 gate 會睡好幾小時 (見 B2 的 hook map)，風險與 diff 都大很多，而 ticket 的驗收不需要單一程序 — 代價：同一個事件兩個流程仍然平行地讀寫同一個檔，每次寫入都要在鎖裡「讀、改、寫」整個檔。這也推翻了 B2 交接說的「B3 要改寫成單一程序」，B2 停放的 rc 競態 (B2 plan〈執行紀錄〉) 維持停放，理由只剩「機率低、影響小」
- **歷史檔一起改名**：Ruling: `ideal-compact-history` 改成 `smart-compact-history` — spec〈一支 hook…〉第 4 項說升級後預算顯示 `?`，直到重新累積幾筆 task，可見新版本從空的歷史開始 — 代價：升級後第一次計畫切換要等累積到足夠的 task 才會 arm
- **欄位** (`common-helpers.sh` 的 `__IC_STATE_KEYS`)：
  - 原本的計畫流程欄位全部保留
  - 加上 `kind` (`planned`、`forced` 或空)、`stop_pending`、`interrupted`、`pc_pid` (後三個是原本 hwap 的欄位，數字欄位)
  - phase 接受 `standby armed stopped to-compact queued stopping compacting waiting continuing`
- **擁有者**：phase 是 standby 時 `kind` 是空的。計畫流程把 phase 從 standby 改成別的時寫 `kind=planned`，強制流程寫 `kind=forced`。回到 standby 時 `kind` 清空
  - `__phase_set` 照這條規則設 `IC_kind`：新 phase 是 standby 時清空，否則在空的時候設成 `planned`
  - 共用的 phase (`compacting`、`waiting`) 只屬於 `kind` 記的那一方
- **計畫流程看到強制流程擁有的 phase** (`IC_kind=forced`)：
  - 讀取時當成 standby。不 arm，不 takeover，不改 phase，也不跑自己的 TTL
  - 它在那些事件照舊做的、不改 phase 的事照做，寫入時保留 phase、`kind` 與強制流程的欄位。例如 UserPromptSubmit 的 `dirty++` 與指令處理、PostToolUse 的完成偵測與歷史紀錄
  - 它的 PostCompact 只處理 `kind=planned` 的 `compacting`
  - 共用一個函式 `__planned_owns` (phase 是 standby 或 `IC_kind=planned`) 判斷，每一個會改 phase 的地方都先檢查它
- **強制流程的轉換層**：
  - `__hw_read` 改成讀 `smart-compact-state`。`IC_kind=forced` 時 `HW_phase` = phase，否則 `HW_phase=idle`。`HW_stop_pending`/`HW_interrupted`/`HW_pc_pid` 來自同名欄位
  - `__hw_write` 先在鎖裡讀整個檔 (呼叫端本來就持鎖)，再把 `HW_*` 疊上去：
    - `HW_phase` 不是 idle：寫入 phase、`kind=forced` 與三個欄位
    - `HW_phase` 是 idle：只有原本是 `kind=forced` 時才改成 standby、清空 `kind`，計畫流程擁有的 phase 原封不動
  - `HW_LOCK` 是 `smart-compact-state.lock`，`HW_PROMPT` 是 `smart-compact-prompt`。forced 流程的其他程式碼照舊使用 `HW_*`
- **升級** (spec〈狀態〉第 3 項)：`__hw_start` 的 can-start 條件第 4 項 (原本不加鎖地讀 ideal-compact phase) 改成讀同一個檔，條件是 phase ∈ {standby, armed, stopped}，而且不是強制流程擁有。第 6、7 項合成一次加鎖：
  - 重讀後是強制流程擁有：回 2 (別的 hook 已經開始)
  - phase 不是 standby/armed/stopped：回 1 (照舊直接切換)
  - 否則記下目前整份狀態，寫 queued、`kind=forced` 與各 kind 的欄位。原本是 armed 或 stopped 時再設 `suppress=1`，`suppress_key/win/resets` 取 `armed_key/win/resets`，跟 TTL 逾時時的取法一樣 (現行這個 suppress 是 ideal-compact 在 PreCompact takeover 時設的，baseline i17)。`__phase_set` 會清掉 `pending_inject`
  - 送 `/compact` 失敗時，在鎖裡確認仍是自己寫的 queued，就整份寫回記下的狀態 (取代原本還原 `IC_skip`)
- **刪掉的交會點**：
  - `smart-compact-forced.sh` 不加鎖地讀與加鎖讀 ideal-compact phase、設與還原 `IC_skip` (約第 190-240 行)
  - 兩個流程檔與 `common-helpers.sh` 裡「Meeting point」「交會點」的註解，改寫成描述現在的單一狀態
  - `__is_handback` 是兩個流程共用的判斷，留著，只改註解
  - `IC_skip` 本身留著，它是使用者 `/smart-compact-skip` 的旗標
- **statusline**：讀 `smart-compact-state`。第三行只顯示計畫流程擁有的 phase (`kind` 不是 `forced`)，跟現在一樣，強制流程的 phase 由 B6 處理
  - `__phase_display` 也只對計畫流程擁有的 phase 套 TTL
  - 歷史檔路徑改成 `smart-compact-history`

## Review Focus

1. **同一個 UserPromptSubmit，兩個流程平行處理 armed 狀態**：計畫流程要 takeover，強制流程要升級。不論誰先拿到鎖，結果都要一樣：`phase=queued kind=forced suppress=1`，計畫流程的 `dirty` 有加。Task 2 分別直接跑兩個流程檔，固定順序，兩種順序各一列
2. **強制流程進行中，使用者送 prompt 或完成一個 task**：計畫流程寫入時不能蓋掉 `queued`/`stopping` 與 `stop_pending`/`interrupted`/`pc_pid`。Task 2 釘住 UserPromptSubmit 的 `dirty++` 與 PostToolUse 的完成紀錄各一列
3. **強制流程進行中 SessionStart**：兩個流程都把狀態重設成 standby，結果不能留下 `kind=forced` 或強制流程的欄位。Task 2 一列
4. **舊版本的狀態檔還在** (升級後 `/tmp` 裡留著 `ideal-compact-state`、`hwap-compact-state`、`hwap-compact-prompt`)：新版本不受影響。Task 1 釘住計畫流程，Task 2 釘住強制流程
5. **升級時送 `/compact` 失敗**：phase、`suppress*` 與計畫流程其他欄位回到升級前的樣子 (armed 或 stopped)，並照舊直接切換。Task 2 一列

## 參考

- **B2 的 hook map**：兩個流程的行為、交會點、鎖、測試裡寫死的路徑。位置是 `/tmp/claude-1000/s/601234057246/scratchpad/b2-hook-map.md`，行號以 05997d8 為準，檔名已經從 `ideal-compact.sh`/`high-watermark-auto-pause.sh` 改成 `smart-compact-planned.sh`/`smart-compact-forced.sh`
- **B2 交接**：#61 的 comment，以及 `docs/superpowers/plans/2026-12-04-b2-merge-hook.md` 的〈執行紀錄〉
- **兩個狀態機的轉換表**：`docs/superpowers/specs/2026-12-03-smart-compact-baseline.md` 的 A1 (h1-h23) 與 A2 (i1-i29)

---

### Task 1: 計畫流程改用 `smart-compact-state`，加上 `kind` 與聯集的欄位

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`__IC_STATE_KEYS`、`__IC_STATE_NUMERIC`、`__state_read`、`__state_write`、`__phase_set`、`__phase_display`、`__history_record` 的鎖檔名，以及這一節的註解)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh` (`LOCK`、歷史檔路徑約第 73、444、494 行)
- Modify: `ansible/roles/claude_code/files/statusline.sh` (歷史檔路徑約第 725 行，第三行的顯示條件)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh` (交會點讀寫的檔名改成 `smart-compact-state`/`.lock`，讓它在 Task 2 之前仍然可用。邏輯不動)
- Test: `tests/common-helpers.sh`、`tests/ideal-compact-hook.sh`、`tests/statusline-ideal-compact.sh`、`tests/hwap-compact-flow.sh` (只改檔名)

**Interfaces:**
- Consumes: 無
- Produces:
  - `__state_read <sdir>` 讀 `<sdir>/smart-compact-state`，設好每個 `IC_<key>`，包括 `IC_kind`、`IC_stop_pending`、`IC_interrupted`、`IC_pc_pid`
  - `__state_write <sdir>` 原子寫入所有欄位
  - `__phase_set <phase>` 照〈決策〉的擁有者規則設 `IC_kind`
  - Task 2 用這三個函式做強制流程的轉換層

- [ ] **Step 1: 寫新欄位與新檔名的失敗測試 (`tests/common-helpers.sh`)**

**行為**：狀態函式讀寫 `smart-compact-state`，認得聯集的 phase 與新欄位，`__phase_set` 照擁有者規則設 `kind`，不讀舊的 `ideal-compact-state`
**測試位置**：`tests/common-helpers.sh` 既有的狀態函式列 (spec〈Testing Decisions〉的前例做法，library 層的列沿用)
**期望值來源**：〈決策〉的欄位清單、phase 清單、擁有者規則，手寫的 key=value 內容
**必須抓到的破綻**：
- 仍然讀 `ideal-compact-state`
- `queued` 或 `stopping` 被當成不合法的 phase 丟掉
- `stop_pending` 寫入非數字也被接受
- `__phase_set armed` 沒有設 `kind=planned`
- `__phase_set standby` 沒有清空 `kind`
- 寫入時漏掉 `kind`

- [ ] **Step 2: 跑 Step 1 的測試，確認失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B3 'bash tests/common-helpers.sh'`
Expected: 新列 FAIL

- [ ] **Step 3: 改 `common-helpers.sh`、planned 流程、statusline 與 forced 流程的檔名**

照〈決策〉的欄位、擁有者規則、檔名與 statusline 改。計畫流程寫 phase 的地方本來就都經過 `__phase_set`，所以 `kind=planned` 由它負責。

- [ ] **Step 4: 舊檔不影響計畫流程的一列 (`tests/ideal-compact-hook.sh`)**

**行為**：session 目錄裡留著舊版本的 `ideal-compact-state` (例如 `phase=stopped`) 與舊的 `ideal-compact-history` 時，計畫流程照新檔的狀態運作
**測試位置**：hook 本身 (spec〈Testing Decisions〉主要 seam)
**期望值來源**：同一個事件在沒有舊檔時的結果 (手寫的 phase 與輸出)
**必須抓到的破綻**：
- `__state_read` 回頭讀舊檔
- 歷史仍然寫進 `ideal-compact-history`
- statusline 仍然讀舊檔

- [ ] **Step 5: 跑完整的測試**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B3`
Expected: 每個檔案都 `PASS`。report 列出每一處改了預期的列與它屬於 Global Constraints 的哪一類

- [ ] **Step 6: Commit**

```bash
git add -A ansible/roles/claude_code/files tests
git commit -m "refactor(claude): smart compact 的狀態改存 smart-compact-state，記下流程的種類 (#61)"
```

### Task 2: 強制流程併入同一個狀態檔，升級取代交會點

**Files:**
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh` (`HW_STATE`/`HW_LOCK`/`HW_PROMPT`、`__hw_read`、`__hw_write`、`__hw_start`、Meeting point 註解)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh` (`__planned_owns` 的檢查：UserPromptSubmit 的 takeover、PreCompact 的 takeover、`__ttl_step`、PostToolUse 的 arm 與 cancel、Notification、PostCompact，以及 `__ic_takeover` 鎖內的重新檢查)
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (交會點註解，`__planned_owns` 可以放這裡)
- Test: `tests/hwap-compact-flow.sh`、`tests/ideal-compact-hook.sh`、`tests/smart-compact-hook.sh`

**Interfaces:**
- Consumes: Task 1 的 `__state_read`/`__state_write`/`__phase_set` 與 `IC_kind`
- Produces: 無 (B4、B5、B6 接手)

- [ ] **Step 1: 寫升級與共用狀態的失敗測試**

**行為**：
- armed 或 stopped 時強制流程的啟動條件成立，就在同一個檔裡轉成 `queued kind=forced suppress=1`，不設 `skip`
- 兩個流程平行寫同一個檔時，互不蓋掉對方的 phase 與欄位
- 升級時送鍵失敗會還原

**測試位置**：
- hook 本身 (`tests/hwap-compact-flow.sh` 的做法，透過 entry)
- Review Focus 1 需要固定兩個流程的先後，所以用 `"$BASH" $T/hooks/smart-compact-planned.sh` 與 `smart-compact-forced.sh` 依序直接跑。兩個流程檔都是 entry 執行的對象，直接跑等於固定 Claude Code 平行時的其中一種排程

**期望值來源**：〈決策〉的升級規則、`armed_*` 欄位的手寫值，以及 baseline 表 h7-h10 (升級時的輸出與送鍵跟從 standby 啟動時一樣)

**必須抓到的破綻**：
- 升級後還設 `skip=1`
- 升級沒有設 `suppress`，或 `suppress_key` 不是 `armed_key`
- 計畫流程在 forced 擁有 phase 時 takeover 成 standby，把 `queued` 蓋掉
- 計畫流程的 `dirty++` 寫入時清掉 `stop_pending`
- SessionStart 後留下 `kind=forced`
- 送 `/compact` 失敗後 phase 沒回到 armed，或 `suppress` 沒還原
- 舊的 `hwap-compact-state` 寫著 `phase=queued` 時，強制流程被它影響

每一條都至少對應一列。Review Focus 1-5 各至少一列。

- [ ] **Step 2: 跑 Step 1 的測試，確認失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B3 'bash tests/hwap-compact-flow.sh'`
Expected: 新列 FAIL

- [ ] **Step 3: 實作轉換層、升級與 `__planned_owns`，刪掉交會點**

照〈決策〉的「計畫流程看到強制流程擁有的 phase」「強制流程的轉換層」「升級」「刪掉的交會點」改。既有測試的 `hw_state`/`ic_state` 這類 helper 改成寫同一個檔。同時設兩邊 phase 的列 (例如 hwap queued 加上 IC armed) 已經不可能出現，這些列改成對應的升級或擁有者情境，在 report 逐列寫明。

- [ ] **Step 4: 跑完整的測試**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B3`
Expected: 每個檔案都 `PASS`。

Run: `git grep -n 'ideal-compact-state\|hwap-compact-state\|hwap-compact-prompt\|ideal-compact-history\|Meeting point\|交會點' -- ansible`
Expected: 沒有結果

- [ ] **Step 5: Commit**

```bash
git add -A ansible/roles/claude_code/files tests
git commit -m "feat(claude): smart compact 的兩個流程共用一個狀態機，計畫切換可直接升級成強制切換 (#61)"
```

## 執行紀錄

- **保留 B2 的 entry 與兩個平行流程** (`bd8d043`、`438359e`)：Ruling: B3 只統一狀態檔與鎖，不改寫成單一程序 — 使用者 2026-12-04 決定保留，單一程序的改寫風險與 diff 都大，AC 也不要求；如果之後需要，另外當成小變更 — 兩個流程平行讀寫同一個檔，所以每次寫入都在鎖裡重讀、修改、寫回；B2 停放的 rc 競態 (#78) 維持停放。#61 上 B2 交接寫的「B3 要改寫成單一程序」因此不成立
- **歷史檔一起改名** (`bd8d043`)：Ruling: `ideal-compact-history` 改成 `smart-compact-history` — spec〈一支 hook、一個狀態檔、一把鎖〉已經寫明升級後預算顯示 `?` 直到重新累積 — 升級後第一次計畫切換要等累積足夠的 task
- **`__planned_owns` 的判斷** (`438359e`)：plan 寫「`kind = planned`」，實作是「phase 為 standby，或 `kind` 不是 forced」。Ruling: 接受 — 可達的狀態下兩者相同，而 `kind` 空白的非 standby phase 仍歸計畫流程，會照常逾時或被接手，不會卡住 — 沒有觀察到代價
- **送 `/compact` 失敗時只還原升級寫入的欄位** (`438359e`、`f18295f`)：Ruling: 不整檔還原，只把升級改過的欄位放回去，而且只在檔案仍是這次寫入的 `queued` 時才還原 — 整檔還原會蓋掉計畫流程同時寫入的 `dirty++` — 送鍵那幾毫秒內使用者下的 `/smart-compact-standby` 仍可能被還原蓋掉 (可忽略)
- **`__phase_set standby` 一併清掉強制流程的欄位** (`438359e`)：清掉 `stop_pending`、`interrupted`、`pc_pid`。計畫流程的 SessionStart 先跑時需要這樣，`ss-forced-*` 兩列釘住兩種順序
- **`skip` 在升級與回到 standby 時清掉** (`ad72cbc`、`f18295f`)：task review (opus 與 Codex) 發現升級時沒有清 `skip`，所以結果取決於哪個流程先拿到鎖。舊版的接手經過 `__phase_set standby`，強制切換結束後 `skip` 一定是 0。Ruling: 從 armed/stopped 升級時設 `skip=0`，送鍵失敗時還原原值，但只在 `skip` 仍是 0 時還原，以免蓋掉同時送出的 `/smart-compact-skip`；強制流程回到 standby 時也清掉 `skip` — 附錄的規則是「phase 變成 standby 時就清掉」，合併之後強制流程回到 standby 也是 phase 變成 standby — 在 standby 時預先下的 `/smart-compact-skip`，如果中間插了一次從 standby 啟動的強制切換，會在強制切換結束時被清掉 (舊版會留到下一輪 idle_prompt)
- **升級的 `suppress_*` 來源**：Ruling: 照 plan 從 `armed_*` 取 — spec 只要求「像接手一樣 suppress」 — 預算窗口已知、而且 arm 之後帳號或窗口換過時，計畫流程先跑與強制流程先跑會得到不同的 `suppress_key`/`suppress_resets`，下一次 arm 可能早或晚一個窗口解除
- **從 standby 升級會丟掉 `pending_inject=cancel`**：Ruling: 保留 — CANCEL 的文字跟馬上要送的 STOP 互相矛盾，丟掉才對 — 沒有代價
- **`standby` 不留 `kind`，強制流程的擁有判斷集中成 `__forced_owns`** (`f18295f`)：最終 review 發現手動改壞的 `standby kind=forced` 會讓 `__hw_start` 每次都當成「另一支 hook 已經啟動」而放行，gate 不等也不切。`__state_read` 在 standby 時清掉 `kind`，`__hw_read` 與 `__hw_start` 共用 `__forced_owns` (`kind=forced` 而且 phase 是 queued/stopping/compacting/waiting)
- **測試的補強** (`f18295f`)：
  - 計畫流程 takeover 的擁有權檢查 (`smart-compact-planned.sh` 的 `__planned_owns || { __cs_unlock; return 1; }`) 原本刪掉也不會有任何一列失敗。補了 `takeover-forced-owned-*`，以及用 helper stub 的 `current` hook 讓強制流程插進計畫流程兩次加鎖之間的 `up-in-takeover-window-*`
  - `tests/fakes/tmux` 加了 `FAKE_ON_SEND`，用來在升級與還原之間插入計畫流程的寫入
  - B2 留下的 `wait-prompt-*-slow` 改成取 3 次的最小值，上限放寬到 650 ms，0.5 秒輪詢的退化仍會讓它失敗
  - `real-merge-*` 改名成 `real-forced-stale-inject-*`，因為已經沒有兩段文字合併
- **不改名的檔案**：`turn_start`、`turn_stop`、`checkpoint-hold-until` 與全機共用的 `hwap-hold-until` 照 plan 不改，因為它們不是 smart compact 的狀態，statusline 與 gate 共用，而 spec〈改名〉規定 gate 不改名
- **沒有修的 Minor**：
  - 手動改出來的 `armed kind=forced` 兩個流程都不擁有，只有 `__hw_start` 要切換時才會升級而恢復。沒有寫入者會產生這個狀態
  - `up-stopped-prompt-state` 在拿掉 takeover 檢查時會失敗，但只透過 entry 的平行流程，結果不固定。固定釘住的是上面兩組專用的列
- **部署**：新版本不讀舊的狀態檔，但部署當下還在跑的舊 hook 程序 (例如在等帳號的 PostCompact) 會繼續用舊程式碼讀寫舊檔，仍可能切帳號、送「繼續」。spec 說「部署時正在進行的舊流程會中斷，回到待命」，這只對新的 hook 呼叫成立。部署後要重開所有 Claude Code session
