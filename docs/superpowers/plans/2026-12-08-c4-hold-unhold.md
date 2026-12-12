# C4：一輪進行中擋住所有 compact，以及 unhold Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 登記板存在時，任何 compact 完的 session 都在 PostCompact 擋到這一輪結束，結束時只有 smart compact 自己送的 compact 送後續的鍵；使用者可以用 `smart-compact unhold <session>` 放開某個被擋住的 session。

**Architecture:**
- `common-helpers.sh` 新增 `__round_hold`：登記板存在時一直等，等待期間像其他參與者一樣讓這一輪往前走 (planned 模式與預設模式的 gate 各問一次，最多每 `ROUND_ASK_SEC` 一次)，登記板消失就回傳
- 強制流程的 PostCompact 擋住「不是任何流程自己的」compact (使用者手動、auto-compact、別的 session 送的)，兩個流程自己的 compact 在 gate 之後若登記板還在也擋住
- 擋住的 hook 把自己的 pid 記在狀態的 `pc_pid`。`smart-compact unhold <session>` 解析 session 名稱、確認那個 pid 真的是被擋住的 hook，送 SIGTERM

**Tech Stack:** bash、`flock`

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-multi-session-design.md#一輪進行中所有-compact-都在-postcompact-擋住` (以及同一份的〈使用者指令〉)

**Ticket:** #68
**Base:** feat/52-smart-compact-multi-session

## Acceptance criteria (逐字取自 #68)

- [ ] 登記板存在時，使用者手動 `/compact`、Claude Code 的 auto-compact、別的 session 送的 compact，`PostCompact` 都擋住直到這一輪結束
- [ ] 這一輪結束時，這三種 compact 不送任何鍵
- [ ] 被擋住的 PostCompact hook 把自己的 pid 記在 session 狀態裡
- [ ] `smart-compact unhold <session>` 對那個 pid 送 SIGTERM，hook 退回 `standby`，不送「繼續」
- [ ] `<session>` 可以是專案名稱或使用者取的名稱，有歧義時列出候選
- [ ] 測試涵蓋三種外來 compact 被擋住與放開、unhold、有歧義的 session 名稱
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- **沒有登記板時行為不變**：hook 對使用者看得到的行為 (stdout、stderr、送出的按鍵、`cswap` 的呼叫、exit code) 與現在相同，既有的測試列不改預期
- **鎖的規則** (同 C2)：機器鎖只在讀寫登記板時拿，持有時不呼叫 helper、不點名、不跑 `cswap`、不 sleep，也不與 session 的狀態鎖同時持有
- **擋住期間的訊號**：每個 sleep、helper 呼叫都在背景跑並把 pid 放進 `__SLEEP_PID`，讓 SIGTERM 的 trap 立刻生效 (同 `__gate`)
- **常數**：沿用 `SMART_COMPACT_ROUND_POLL_SEC` (15)、`SMART_COMPACT_ROUND_ASK_SEC` (120)，不新增
- **讀別的 session 的狀態**一律在 subshell 裡 (`__session_mux` 的做法)，不讓呼叫端的 `IC_*` 被改寫
- `smart-compact` 的訊息用英文，與現有的 `status` 一致
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改 (這份 plan 的〈執行紀錄〉除外)
- **測試只在 Docker 裡跑**：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`，不帶指令時跑 `bash tests/run`
  - worktree 是 bind mount 進 container 的，跑測試時不能改檔。mutant 要一個一個做：改、跑、還原，並用 `git diff --quiet` 確認還原了
  - `tests/common-helpers.sh` 的輸出先導到檔案再 grep
  - `sig-race-rc-is-flows` (#78) 偶爾失敗是既有問題，失敗時重跑一次，並寫進 report
- 絕不在這台機器上跑 hook、cswap、`smart-compact` 或 role

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **`__round_hold <abort_fn> <failed_var>`** (`common-helpers.sh`)：回傳 0 = 登記板不在了 (這一輪結束)，4 = `abort_fn` 說停。登記板一開始就不存在時立刻回 0，不呼叫 helper。迴圈：
  1. 登記板不在就回 0
  2. 距離上次問 helper 已經 `SMART_COMPACT_ROUND_ASK_SEC` 秒 (第一次一定問)：先 `__gate <abort_fn> '' <failed_var> planned` (計畫切換的一輪由它加入並在名單清空時切換)，回 4 就回 4；登記板還在就再 `__gate <abort_fn> '' <failed_var>` (目前帳號用完時加入強制切換的一輪；帳號可用時它的 `ok` 分支會在節流允許時問 `planned` 並在 `stay` 時結束這一輪)，回 4 就回 4，回 3 (helper 錯誤) 當成沒事繼續等
  3. 登記板不在就回 0
  4. 呼叫 `abort_fn`，說停就回 4；否則在背景 sleep `SMART_COMPACT_ROUND_POLL_SEC` 並 `wait`
  Ruling: 被擋住的 hook 也替這一輪做決定，而不是只等 — 等待者可能全都離開了 (C3 的最終 review 指出計畫切換的一輪可能比所有等待者活得久)，被擋住的 hook 不參與的話，名單清空後可能沒有人切換 — 代價：每個被擋住的 session 每 120 秒多兩次 helper 呼叫
- **誰擋外來的 compact**：強制流程的 `__on_post_compact`。它在 `__hw_step` 之後，若這次不是強制流程自己的 compact (`HW_phase` 不是 `compacting`)，在狀態鎖底下讀原始的 `IC_*`：
  - 計畫流程擁有 `compacting` 或 `waiting` (`__planned_owns` 而且 phase 是這兩個之一) 是計畫流程自己的 compact，不管
  - 否則只在 phase 是 `standby` (沒有流程在跑) 而且登記板存在時擋住：寫入 kind=forced、phase `waiting`、`pc_pid=$$`，以及新的狀態鍵 `held=1` (加進 `__IC_STATE_KEYS`，`__hw_phase` 離開 `waiting` 時清成 0)，放開狀態鎖，`trap __hw_on_signal TERM HUP`，然後 `__round_hold __hw_wait_ok HW_HOLD_FAILED`
  - `__round_hold` 回來 (0 或 4) 之後，在狀態鎖底下 phase 仍是 `waiting` 才改成 idle (standby)，**不送任何鍵**
  - phase 是其他值 (計畫流程的 `armed` 之類) 時不擋：計畫流程的 PreCompact 已經用 `__ic_takeover` 處理外來的 compact
  Ruling: 外來的 compact 用強制流程的 `waiting` 加 `held=1` 表示 — 擋住期間要有 pid 給 unhold、要有 SIGTERM 的處理、statusline 要看得到 `waiting`，這些強制流程的 `waiting` 都已經有 — 代價：kind=forced 的 `waiting` 多了一種意思，C7 要用 `held` 分辨
- **兩個流程自己的 compact**：
  - 強制流程：`__gate __hw_wait_ok` 回 0 或 3 之後、送後續的鍵之前，`__round_hold __hw_wait_ok HW_HOLD_FAILED`，回 4 就照現在的 rc 4 結束
  - 計畫流程：`__on_post_compact` 在 `__gate __ic_wait_abort '' PC_FAILED` 之後、檢查輸入框之前，`__round_hold __ic_wait_abort PC_FAILED`，回 4 就結束。計畫流程把 phase 設成 `waiting` 時一併寫入 `pc_pid=$$`，離開 `waiting` 時清成 0 (照 `IC_pc_pid` 現有的清法；`__forced_expired` 只看 kind=forced，計畫流程的過期規則不受影響)
- **`unhold` 的對象**：解析出的 session 的狀態裡，phase 是 `waiting`、`pc_pid` 不是 0、那個 pid 活著，而且 `/proc/<pid>/cmdline` 含 `smart-compact` (擋掉 pid 被重用)。符合時送 SIGTERM 並印 `unheld <project> (<name>): sent SIGTERM to <pid>`，exit 0。不符合時印 `<project>: not held` 到 stderr，exit 1。hook 收到 SIGTERM 後照現有的 signal 處理退回 standby (強制流程 `__hw_on_signal`、計畫流程 `__on_signal`)，兩者都不送鍵
- **`<session>` 的解析** (C6 沿用)：新函式 `__session_resolve <query>` (`common-helpers.sh`)，從 `__sessions_scan` 找：使用者取的名稱 (`nameSource` 是 `user`) 完全相同，或專案名稱 (`cwd` 的 basename) 完全相同。印出每個符合的 `<pid>\t<sessionId>\t<project>\t<name>` (name 不是使用者取的時是 `-`)，一行一個。CLI 依行數決定：0 行印 `smart-compact: no session matches <query>` 到 stderr，exit 2；多行印 `smart-compact: <query> is ambiguous:` 加每個候選一行 (`  <project> (<name>) pid <pid>`) 到 stderr，exit 2
- **讀另一個 session 的狀態鍵**：新函式 `__session_field <sessionId> <key>`，用 `__session_mux` 找狀態檔的方式找到那個 session 的狀態，在 subshell 裡 `__state_read`，印出 `IC_<key>` 的值
- `smart-compact` 的 usage 加上 `unhold <session>`，`--help` 不變的部分照舊

## Review Focus

1. **一輪結束的瞬間有 compact 剛完成**：PostCompact 讀到登記板存在、隨即登記板被刪：`__round_hold` 在第 1 步或第 3 步看到登記板不在就回 0，不 sleep 一整個 15 秒、不送鍵。Task 1 一列
2. **被擋住的 hook 就是這一輪最後的參與者**：其他 session 都 compact 完、等待者都離開，被擋住的 hook 的 planned 模式 gate 拿到切換權並切換，`cswap switch` 一次、登記板被刪、hook 結束、不送鍵。Task 1 一列
3. **claude 在擋住期間結束**：`__hw_wait_ok` 說停，hook 結束、phase 回 standby、不送鍵。Task 1 一列
4. **`unhold` 的對象不是被擋住的**：phase 是 `waiting` 但 `pc_pid` 死了、或 pid 被別的程式重用：不送訊號、exit 1。Task 2 一列
5. **計畫流程正在 `armed` 時使用者手動 compact，而且登記板存在**：計畫流程的 PreCompact 照舊處理，強制流程不擋 (phase 不是 standby)，hook 照現在的行為結束。Task 1 一列

## 參考

- **C2、C3 的交接**：#68 的 comment (`__round_read` 的欄位、`RB_checked`、計畫切換的一輪可能比所有等待者活得久)
- **gate 與登記板**：`common-helpers.sh` 的 `__gate` (含 planned 模式)、`__round_*`、`__session_mux`、`__sessions_scan`
- **兩個流程的 PostCompact**：`smart-compact-forced.sh` 的 `__on_post_compact`、`__hw_on_signal`、`__hw_wait_ok`；`smart-compact-planned.sh` 的 `__on_post_compact`、`__on_signal`、`__ic_wait_abort`
- **CLI**：`ansible/roles/claude_code/files/smart-compact`，測試前例 `tests/smart-compact-sessions.sh` 的 status 列
- **測試前例**：`tests/smart-compact-round.sh` 的 `sim`、`send`、helper stub、`hook_rcs`

---

### Task 1: 一輪進行中擋住所有 compact

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`__round_hold`、`__IC_STATE_KEYS` 加 `held`)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh` (`__on_post_compact`、`__hw_read`/`__hw_write`/`__hw_phase` 帶 `held`)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh` (`__on_post_compact` 擋住與 `pc_pid`)
- Test: `tests/smart-compact-round.sh`

**Interfaces:**
- Consumes: C2/C3 的 `__gate` (含 planned 模式)、`__round_exists`、`__round_mark`
- Produces: `__round_hold <abort_fn> <failed_var>` (0 = 這一輪結束，4 = abort)；狀態鍵 `held` (0/1)；擋住時 `pc_pid` 是 hook 自己的 pid。Task 2 與 C7 依賴這兩個狀態鍵

- [ ] **Step 1: 寫測試列**

經過 hook 入口 (`send`)，登記板由測試直接寫入或由另一個 `sim` 的 session 開始：

```
hold-manual: 登記板存在 (sidB busy 300k 要等)，sidA 的 PostCompact trigger=manual 在背景 → 2 秒後 hook 還在跑，sidA 狀態 phase=waiting、kind=forced、held=1、pc_pid=hook 的 pid
hold-manual-released: 承上，sidB 標 compacted、helper ok、planned stay (或直接刪登記板) → hook 在 5 秒內結束，rc 0，stderr 空，phase 回 standby、held=0，FAKE_LOG 沒有任何 send-keys
hold-auto: 同 hold-manual，但 trigger=auto，擋住與放開的結果相同
hold-sent: 同 hold-manual，但這次 compact 是別的 session 替它送的 (登記板上 sidA 是 sent，PreCompact 已標 compacting)，擋住與放開的結果相同
hold-no-board: 沒有登記板時外來 compact 的 PostCompact 立刻結束，狀態不變，沒有 helper 呼叫
hold-round-ends-at-start: 登記板在 hook 讀到之後、hold 開始之前被刪 (用 PLANNED_HOOK 或 GATE_PRE 刪) → hook 在 1 秒內結束，不送鍵
hold-last-participant-switches: 登記板只有 sidA 自己 (等待者都離開了)，planned 說 switch 2 → hook 切換一次、登記板 absent、不送鍵
hold-claude-gone: 擋住期間 IC_CLAUDE_PID 的程式結束 → hook 結束，phase 回 standby，不送鍵
hold-armed-not-taken: sidA 的計畫流程在 armed (kind 不是 forced)，登記板存在，外來 compact 的 PostCompact → 強制流程不擋 (phase 不變成 waiting)
hold-own-forced: 強制流程自己的 compact，gate 回 0 時登記板仍在 (別人的計畫切換一輪) → 擋到登記板消失才送「繼續」
hold-own-planned: 計畫流程自己的 compact，planned 說 stay、gate ok，登記板仍在 → 擋到登記板消失才送「繼續」；擋住期間 pc_pid 是 hook 的 pid
```

- [ ] **Step 2: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/smart-compact-round.sh 2>&1 | grep -E "^FAIL"'`
Expected: 除了 `hold-no-board`、`hold-armed-not-taken` (現在的行為已經符合)，新的列都失敗

- [ ] **Step 3: 實作**

照〈決策〉的 `__round_hold`、強制流程擋住外來 compact、兩個流程自己的 compact 也擋住。`__on_post_compact` 的註解改寫，說明三種外來 compact 與自己的 compact 怎麼擋。

- [ ] **Step 4: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/common-helpers.sh ansible/roles/claude_code/files/hooks/smart-compact-forced.sh ansible/roles/claude_code/files/hooks/smart-compact-planned.sh tests/smart-compact-round.sh
git commit -m "feat(claude): 一輪進行中所有 compact 都在 PostCompact 擋到這一輪結束 (#68)"
```

### Task 2: `smart-compact unhold <session>`

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`__session_resolve`、`__session_field`)
- Modify: `ansible/roles/claude_code/files/smart-compact` (`unhold` 子指令、usage)
- Test: `tests/smart-compact-sessions.sh` (解析與 CLI)、`tests/smart-compact-round.sh` (unhold 放開真的被擋住的 hook)

**Interfaces:**
- Consumes: Task 1 的 `held`、`pc_pid`；C1 的 `__sessions_scan`、`__session_mux` 的狀態檔查找
- Produces: `__session_resolve <query>` (每個符合的一行 `<pid>\t<sessionId>\t<project>\t<name>`)、`__session_field <sessionId> <key>`。C6 的 `exempt <session>` 沿用 `__session_resolve` 與 CLI 的歧義處理

- [ ] **Step 1: 寫測試列**

```
resolve-by-project: 兩個 session，cwd 的 basename 分別是 alpha、beta → `__session_resolve beta` 一行，sessionId 是 beta 那個
resolve-by-user-name: nameSource=user、name=work 的 session → `__session_resolve work` 一行；nameSource 不是 user 的同名 session 不算
resolve-ambiguous-cli: 兩個 session 的專案都是 alpha → `smart-compact unhold alpha` exit 2，stderr 第一行 `smart-compact: alpha is ambiguous:`，接著兩行候選，沒有送任何訊號
resolve-none-cli: `smart-compact unhold nope` exit 2，stderr `smart-compact: no session matches nope`
unhold-releases: sidA 的外來 compact 被擋住 (同 Task 1 的 hold-manual)，`smart-compact unhold <sidA 的專案>` → exit 0，stdout `unheld …`，hook 在 3 秒內結束，phase 回 standby，FAKE_LOG 沒有 send-keys，登記板仍在
unhold-planned-own: 計畫流程自己的 compact 被擋住 (Task 1 的 hold-own-planned)，unhold → hook 結束，不送「繼續」
unhold-not-held: 解析到的 session phase 不是 waiting → exit 1，stderr `<project>: not held`
unhold-dead-pid: phase=waiting 但 pc_pid 是已結束的 pid → exit 1，不送訊號
unhold-reused-pid: phase=waiting、pc_pid 是一個活著但 cmdline 不含 smart-compact 的程式 (sleep) → exit 1，那個程式還活著
usage-lists-unhold: `smart-compact --help` 的輸出含 `unhold <session>`
```

- [ ] **Step 2: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/smart-compact-sessions.sh 2>&1 | grep -E "^FAIL"; bash tests/smart-compact-round.sh 2>&1 | grep -E "^FAIL"'`
Expected: 新的列失敗

- [ ] **Step 3: 實作**

照〈決策〉的 `__session_resolve`、`__session_field`、`unhold` 子指令與歧義處理。`smart-compact` 開頭的註解補上 `unhold`。

- [ ] **Step 4: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/common-helpers.sh ansible/roles/claude_code/files/smart-compact tests/smart-compact-sessions.sh tests/smart-compact-round.sh
git commit -m "feat(claude): smart-compact unhold 放開被擋住的 session (#68)"
```

## 執行紀錄

commit 範圍：84a2bb9..8c77697。做出來的東西與上面〈決策〉不同或多出來的地方，以做出來的為準：

- **計畫流程在 `armed`、`stopped`、`continuing` 時的外來 compact 也被擋住**：〈決策〉的「phase 是其他值 (計畫流程的 `armed` 之類) 時不擋」與〈Review Focus〉第 5 點不成立。PreCompact 一定比 PostCompact 先到，計畫流程的 PreCompact 用 `__ic_takeover` 把 phase 退回 `standby` 並設 suppress=1，所以到 PostCompact 時 phase 已經是 `standby`，強制流程照 `standby` 擋住。放開時保留 suppress=1 (測試列 hold-armed-takeover、hold-armed-takeover-released)
- **`<session>` 也收 claude 的 pid 與 sessionId** (〈決策〉沒有寫，最終 review 發現)：同一個目錄開了兩個沒取名的 session 時，`unhold <專案>` 一定有歧義，而被擋住的 session 介面凍結、沒辦法改名。歧義時列出的候選本來就帶 pid，現在照著打就能指定。`__session_resolve` 多比對 pid 與 sessionId (完全相同)，輸出格式不變，C6 的 `exempt` 一併沿用
- **擋住期間預設 gate 的 stderr 導到 /dev/null**：helper 出錯時預設 gate 會印「skipping rate-limit gate for this turn」，在擋住期間這句話是錯的 (hook 還在擋)
- **計畫流程清 `pc_pid` 由它自己在離開 `waiting` (進 `continuing`) 時做**：`__phase_set` 對非 standby 的 phase 保留 `pc_pid` 是既有測試釘住的行為
- **`unhold` 不另外用 `kill -0` 檢查 pid 活著**：讀 `/proc/<pid>/cmdline` 失敗就代表 pid 不在，一次讀同時擋掉死掉與被重用的 pid
- **既有的強制流程測試列改成背景跑 hook**：登記板存在時外來的 PostCompact 會擋住，postcompact-marks-* 三列改成在擋住期間檢查登記板、再刪掉登記板放行，預期字串不變。`reset()` 也清掉登記板

### 裁決

- Ruling: 被擋住的 hook 也替這一輪做決定 (每 120 秒問 planned 與預設 gate)，而不是只等 — 等待者可能全都離開，名單清空後要有人切換 — 代價：每個被擋住的 session 每 120 秒多兩次 helper 呼叫，擋住的第一輪緊接在自己的 `__pick_switch`/`__gate` 之後
- Ruling: 外來的 compact 用強制流程的 `waiting` 加 `held=1` 表示 — pid、SIGTERM 處理、statusline 的 `waiting` 都已經有 — 代價：kind=forced 的 `waiting` 多了一種意思，C7 要用 `held` 分辨
- Ruling: 計畫流程在 `armed`/`stopped`/`continuing` 時的外來 compact 擋住 — spec 說登記板存在時所有 compact 都擋住，PreCompact 的接管已經把 phase 退回 `standby` — 代價：plan 的〈決策〉與〈Review Focus〉第 5 點寫錯，靠這份紀錄更正
- Ruling: `<session>` 也收 claude 的 pid 或 sessionId — spec 說有歧義時「要求更明確」，而歧義清單上的 pid 就是那個更明確的形式 — 代價：多一種寫法，C6 的 `exempt` 一併繼承
- Ruling: headless (`claude -p`、SDK) 的 session 在一輪進行中 compact 也擋住，`unhold` 找不到它 — spec 說所有 compact 都擋住，第 10 個 user story 也讓它們的 gate 在一輪中暫停，不擋會改變 spec 的意思 — 代價：這種工作在一輪結束 (名單清空或窗口 reset) 前只能 kill
- Ruling: `__round_hold` 等的是「沒有登記板」，不是「自己開始時那一個登記板」 — 15 秒的空檔內緊接著開新的一輪的機會低 — 代價：被擋住的 session 可能一路被擋過緊接著的下一輪
- Ruling: `unhold` 可能打斷正在切換的 hook，兩個 signal handler 不歸還切換權 — 使用者 kill 強制流程 PostCompact 本來就有這個風險，窗口只有幾秒 — 代價：被打斷的切換要等切換權逾時 (120 秒) 後由別人重試

### 沒有修的 Minor

- 一個 helper 呼叫跨過這一輪結束時，過時的 `switch <n>` 可能讓被擋住的 hook 開新的一輪 (同一輪內 `stay` 會清掉)
- `__hw_hold_foreign` 在檢查 standby 之前就設 trap，那個窗口內的 SIGTERM 讓 hook 回 1 而不是 0
- hold 測試列的 `session sidA sent $NOW` 用到前一列的 NOW (PreCompact 會覆寫，不影響)
- hold 測試列用固定的 `sleep 2`/`sleep 3` 才檢查「還在跑」(沿用檔案既有做法)
- 被擋住的 hook 退回 standby 時清掉 skip；計畫流程擋住期間 claude 結束時留下 `waiting` 與死掉的 `pc_pid` (unhold 會判成 not held，SessionStart 會重設)
- `__sc_unhold` 用兩次 `__session_field` 讀 phase 與 `pc_pid`，不是同一次讀 (最差是誤判 not held)
- cmdline 比對 `*smart-compact*` 範圍較寬 (照〈決策〉)
- 使用者把 session 取名為 `-` 時無法用名稱解析 (`-` 是沒有名稱的記號，可以改用 pid)
- `smart-compact` 檔頭註解有一行約 120 欄；`let_go` 逾時時只 kill 外層 subshell (只在該列已經失敗時有影響)
- `unhold` 也會對沒有登記板、在 `__gate` 等帳號的強制流程 hook 送 SIGTERM (使用者明確下的指令，hook 不送鍵)

### 誤報

- Task 1 Codex「缺少 unhold 指令」：plan 把 unhold 排在 Task 2
