# C7：statusline 顯示登記板 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** statusline 寫出這個 session 在等哪些 session compact、它們為什麼停著，以及這一輪切換失敗的帳號。

**Architecture:**
- 等待名單 (`__round_waiting`) 要讀每個 session 的 transcript，statusline 每次刷新都重算太慢。所以由正在等的那個 session 自己的 gate (等待分支每一圈) 把名單連同每個 session 的專案、名稱、status、waitingFor 寫成一個小檔，檔名帶自己的 sessionId
- statusline 只讀自己的那個檔：檔案新鮮、而且屬於目前的登記板時，就是「這個 session 的 gate 正在等其他 session」。phase 是 `waiting` 時寫在第三行，其他 phase (沒有參與的 session 的 gate 因為登記板暫停) 寫在 `⏸ Paused` 那一行
- 檔案過期或屬於舊的一輪時當作沒有，所以 gate 不用在每個離開的路徑清它

**Tech Stack:** bash

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-multi-session-design.md#statusline`

**Ticket:** #71
**Base:** feat/52-smart-compact-multi-session

## Acceptance criteria (逐字取自 #71)

- [ ] 自己 compact 完、在等其他 session 時，第三行顯示 `[waiting for N sessions to compact: <專案>, <專案> (<名稱>)]`，名稱只在 `nameSource` 是 `user` 時顯示，卡在對話框的接上原因 (例如 `: permission prompt`)
- [ ] 名單清空但帳號都用完時，第三行不加標籤
- [ ] 沒有參與的 session 的 gate 因為登記板暫停時，顯示 `⏸ Paused: waiting for N sessions to compact: …`
- [ ] 這一輪有帳號切換失敗時顯示失敗的帳號編號
- [ ] 測試涵蓋以上
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- **沒有登記板時行為不變**：statusline 的輸出與 hook 對使用者看得到的行為與現在相同，既有的測試列不改預期
- **statusline 不拿鎖、不寫任何東西、不點名**：只讀登記板 (`__round_read`，不拿鎖) 與自己的名單檔
- **鎖的規則** (同 C2)：gate 寫名單檔不拿機器鎖 (檔案只屬於自己的 session)，寫法是 temp 檔加 `mv`
- 用語照 spec 寫死：`[waiting for N sessions to compact: …]`、`⏸ Paused: waiting for N sessions to compact: …`。N 是 1 時寫 `1 session` (同 C6 的單複數)
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改 (這份 plan 的〈執行紀錄〉除外)
- **測試只在 Docker 裡跑**：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`，不帶指令時跑 `bash tests/run`
  - worktree 是 bind mount 進 container 的，跑測試時不能改檔。mutant 一個一個做：改、跑、還原，並確認還原了
  - `sig-race-rc-is-flows` (#78) 與 `planned-round-joins-existing-done` 偶爾失敗是既有問題，失敗時重跑一次，並寫進 report
- 絕不在這台機器上跑 hook、cswap、`smart-compact`、statusline 或 role

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **名單的明細**：新函式 `__round_waiting_detail <now>` (`common-helpers.sh`)，每個要等的 session 印一行 `<sid>\t<project>\t<name>\t<status>\t<waitingFor>`，條件與順序與現在的 `__round_waiting` 完全相同：
  - `name` 只在 `nameSource` 是 `user` 時才填，否則是 `-`
  - 登記板上 `compacting`、但點名找不到的 session (例如已經死掉) 印 `<sid>\t-\t-\tcompacting\t-`
  - `__round_waiting` 改成只印明細的第一欄，輸出不變，既有的列不改預期
  Ruling: 明細與名單由同一段程式算，不另外點名一次 — 名單與顯示的人數永遠一致 — 代價：`__round_waiting` 多一層
- **名單檔**：`<IC_TMP_BASE>/smart-compact-round-list.<sid>` (`<sid>` 是 `SMART_COMPACT_SELF`，含 `/` 或空白時不寫)
  - 第一行 `<epoch> <登記板的 id>`，之後是明細的每一行
  - `__gate` 的等待分支 (`crc` 是 2) 每一圈都寫，名單空時刪掉自己的檔。改成用 `__round_waiting_detail` 取得明細，`$waiting` 從明細的第一欄來
  - 刪掉登記板的地方 (`__round_clear`、`__round_clear_if`、`__round_leave` 刪整個登記板時) 一併刪掉所有 `smart-compact-round-list.*`
  Ruling: 每個 session 各自一個檔，寫的是它自己的 gate — `__round_waiting` 永遠不含自己，所以別人算的名單不能直接拿來用 — 代價：`/tmp/claude-<uid>/` 下一輪最多多出參與 session 數個小檔，這一輪結束時一起刪
- **statusline 怎麼判斷**：讀登記板 (`__round_read`)，存在而且自己的名單檔第一行的 id 等於 `RB_id`、時間在 `2 × SMART_COMPACT_ROUND_POLL_SEC + 5` 秒以內，就是「在等其他 session」，名單是檔案裡的明細
  - phase (`__phase_display`) 是 `waiting`：第三行的標籤是 `[waiting for N sessions to compact: <清單>]`。有 ledger 時放在原本放 phase 標籤的位置，沒有 ledger 時就是第三行的開頭，旗標照舊接在後面
  - 其他 phase：`⏸ Paused` 那一行改成 `⏸  Paused: waiting for N sessions to compact: <清單>`，取代 `Paused, resuming in …` (登記板暫停時 gate 本來就不寫 hold 檔)
  - 名單檔不新鮮或不存在：照現在的行為 (`waiting` 不加標籤)
  Ruling: 用檔案的新鮮度判斷 gate 是否還在等，不在每個離開等待的路徑清檔 — gate 有很多出口 (切換、abort、名單清空、helper 錯誤)，漏一個就會留下假的標籤，而過期判斷只靠時間 — 代價：gate 離開之後最多 35 秒內仍顯示舊的名單
- **清單的寫法**：每個 session 是 `<project>`，有名稱時是 `<project> (<name>)`，project 是 `-` 時用 sid 的前 8 個字。status 是 `waiting` 而且 waitingFor 不是 `-` 時接上 `: <waitingFor>`。以 `, ` 分隔，最多列 3 個，其餘寫 `, +<k> more`
  Ruling: 最多列 3 個 — statusline 是一行，太長會被終端機截斷 — 代價：第 4 個之後的名稱要用 `smart-compact status` 看
- **切換失敗的帳號**：登記板存在而且 `RB_failed` 不是空的時，在上面的標籤或 Paused 文字後面接 ` · switch failed: <n,n>`。這個 session 沒有在等其他 session、但 phase 是 `waiting` (等帳號) 時，第三行單獨顯示 `[switch failed: <n,n>]`
  Ruling: 失敗的帳號只在這個 session 跟這一輪有關時顯示 (在等其他 session、gate 暫停中、或自己在等帳號) — 正常工作中的 session 不需要知道 — 代價：照常工作的 session 看不到這一輪有帳號失敗

## Review Focus

1. **名單檔屬於上一輪**：登記板換了 (id 不同) 而舊的名單檔還在，不顯示舊名單。Task 2 一列
2. **gate 已經離開等待** (例如切換完、登記板也刪了)：名單檔被刪，或過了 35 秒，標籤消失。Task 1、Task 2 各一列
3. **名稱或 waitingFor 含有 tab 或很長**：名單檔一行一個 session 不錯欄 (`__sessions_scan` 已經把 tab 換掉)，statusline 不壞版。Task 2 一列
4. **沒有 ledger 的 session 在 `waiting`**：第三行以標籤開頭，旗標接在後面。Task 2 一列
5. **登記板存在但沒有名單檔** (例如這個 session 根本沒在等)：不顯示任何 round 的文字，與現在相同。Task 2 一列

## 參考

- **C2 到 C6 的交接**：#71 的 comment (資料來源、`waiting` 的三種意思、`held`、`skipped` 不在名單上、用語)
- **gate**：`common-helpers.sh` 的 `__gate` 等待分支 (`crc=2`)、`__round_waiting`、`__round_clear`、`__round_clear_if`、`__round_leave`
- **statusline**：`statusline.sh` 的 Paused 那一段與第三行那一段 (`__ic_label`、`__ic_flags`)
- **測試前例**：`tests/smart-compact-round.sh` 的 `sim`、`gate_bg`、`board`；`tests/statusline-smart-compact.sh`

---

### Task 1: gate 寫出等待名單的明細

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`__round_waiting_detail`、`__round_waiting`、`__gate` 等待分支、刪登記板的三處)
- Test: `tests/smart-compact-round.sh`

**Interfaces:**
- Consumes: C2 的 `__round_read`、`RB_id`、`__sessions_scan`、`__session_roll`
- Produces: `__round_waiting_detail <now>`；名單檔 `<IC_TMP_BASE>/smart-compact-round-list.<sid>` (第一行 `<epoch> <id>`，之後 `<sid>\t<project>\t<name>\t<status>\t<waitingFor>`)。Task 2 讀它

- [ ] **Step 1: 寫測試列**

```
detail-matches-waiting: sidB busy、sidC waiting (waitingFor "permission prompt")、sidD 的 nameSource 是 user 名稱 work → `__round_waiting_detail` 的第一欄排序後等於 `__round_waiting`，三行的 project/name/status/waitingFor 照紀錄，sidB 的 name 是 -
detail-dead-compacting: 登記板有已經不在的 sidX compacting (新鮮) → 明細有 `sidX\t-\t-\tcompacting\t-`
waiting-unchanged: 既有的 waiting 列不改預期
list-written-by-gate: gate_bg (sw2，sidB 要等) 2 秒內 `smart-compact-round-list.sidA` 存在，第一行的 id 等於登記板的 gen，第二行是 sidB 的明細
list-removed-when-empty: 承上，sidB 標 compacted → gate 切換、登記板刪掉之後，名單檔不在
list-removed-with-board: 有 sidA、sidB 兩個名單檔，`__round_clear` → 兩個都不在；`__round_leave` 刪整個登記板時也是
list-not-written-bad-sid: SMART_COMPACT_SELF 含 `/` → 沒有寫任何名單檔，gate 照常等
```

- [ ] **Step 2: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/smart-compact-round.sh 2>&1 | grep -E "^FAIL"'`
Expected: 新的列失敗 (waiting-unchanged 通過)

- [ ] **Step 3: 實作**

照〈決策〉的明細、名單檔與清除。mutant：明細與名單用不同的條件 (例如明細漏掉 `compacting` 那一段)、名單空時不刪檔、`__round_clear` 不刪名單檔

- [ ] **Step 4: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/common-helpers.sh tests/smart-compact-round.sh
git commit -m "feat(claude): 等待中的 gate 寫出名單明細給 statusline (#71)"
```

### Task 2: statusline 顯示登記板

**Files:**
- Modify: `ansible/roles/claude_code/files/statusline.sh` (Paused 那一段、第三行那一段、檔頭的說明)
- Test: `tests/statusline-smart-compact.sh`

**Interfaces:**
- Consumes: Task 1 的名單檔格式；`__round_read` (`RB_exists`、`RB_id`、`RB_failed`)、`__phase_display`
- Produces: 無 (終點)

- [ ] **Step 1: 寫測試列**

測試直接寫登記板與名單檔 (不跑 gate)，session id 照該檔現有的寫法：

```
round-waiting-label: phase waiting (計畫流程，有 ledger)，名單檔新鮮、id 相同，兩行：alpha (-, busy)、beta (work, waiting, permission prompt) → 第三行含 `[waiting for 2 sessions to compact: alpha, beta (work): permission prompt]`，放在原本 phase 標籤的位置
round-waiting-one: 名單一行 → `[waiting for 1 session to compact: alpha]`
round-waiting-no-ledger: 沒有 ledger、phase waiting (強制流程，held=1) → 第三行以 `[waiting for …]` 開頭，旗標 (例如 suppressed) 接在後面
round-waiting-many: 名單 5 行 → 列 3 個，接 `, +2 more`
round-waiting-dead: 明細 project 是 - → 用 sid 的前 8 個字
round-list-stale: 名單檔的時間是 40 秒前 → 沒有 round 的標籤 (與現在相同)
round-list-other-round: 名單檔的 id 與登記板不同 → 沒有標籤
round-no-list: 登記板存在、沒有名單檔、phase waiting → 沒有標籤 (名單清空但帳號都用完)
round-paused: phase standby，名單檔新鮮 → 第二行有 `⏸  Paused: waiting for 2 sessions to compact: alpha, beta (work): permission prompt`，沒有 `resuming in`
round-failed-waiting: 承 round-waiting-label，登記板 `failed 2,3` → 標籤後接 ` · switch failed: 2,3`
round-failed-paused: 承 round-paused，登記板 `failed 2` → Paused 文字後接 ` · switch failed: 2`
round-failed-account-wait: phase waiting、沒有名單檔、登記板 `failed 2` → 第三行有 `[switch failed: 2]`
round-failed-working: phase standby、沒有名單檔、登記板 `failed 2` → 沒有任何 switch failed 文字
round-no-board: 沒有登記板，名單檔卻在 → 輸出與沒有名單檔時相同 (既有的列不改預期)
round-long-name: 名稱很長 (200 字) → 輸出仍是三行，標籤完整 (不截斷也不換行)
```

- [ ] **Step 2: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/statusline-smart-compact.sh 2>&1 | grep -E "^FAIL"'`
Expected: 顯示文字的列失敗，round-list-stale、round-list-other-round、round-no-list、round-failed-working、round-no-board 可能已經通過

- [ ] **Step 3: 實作**

照〈決策〉的判斷、清單寫法與失敗帳號。第三行那一段上面的註解改寫 (現在寫的是「waiting 一律不加標籤」)。mutant：不比對 id、不看新鮮度、清單不限 3 個、phase 不是 waiting 時也放第三行

- [ ] **Step 4: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/statusline.sh tests/statusline-smart-compact.sh
git commit -m "feat(claude): statusline 顯示在等哪些 session 與切換失敗的帳號 (#71)"
```

## 執行紀錄

commit 範圍：2026f7d..f0bd882。做出來的東西與上面〈決策〉不同或多出來的地方，以做出來的為準：

- **離開等待時刪掉自己的名單檔**：〈決策〉的「不在每個離開等待的路徑清檔」只對一部分出口成立。`__round_list_drop` 在 `__gate` 三個 abort 的 `return 4` (等待中 abort、問完第二次之後 abort、hold-until 時 abort) 與兩個 signal handler (`__on_signal`、`__hw_on_signal`，`smart-compact unhold` 走這條) 刪掉自己的名單檔。原因是這幾條出口之後 phase 會變成 standby 或 idle，而「phase 不是 `waiting`、名單檔新鮮」正是 statusline 顯示 `⏸  Paused: waiting for N sessions to compact` 的條件，使用者剛拿回來的 session 會顯示假的暫停最多 35 秒。切換、名單清空與 helper 錯誤這幾個出口照舊，前兩個會刪檔 (刪登記板時一起刪、名單空時刪)，helper 錯誤仍靠 35 秒的過期
- **sid 的檢查集中在 `__round_list_file`**：sid 是空的、含 `/` 或空白時它不印東西並回傳 1，寫檔、刪檔與 statusline 都靠它判斷，不再各寫一份
- **名稱與 waitingFor 裡的控制字元在 statusline 拿掉**：〈決策〉沒寫，Task 1 的 review 指出這兩欄來自 `/rename` 與 Claude Code，可能帶 `\r` 或 ANSI escape，所以 Task 2 印出前先拿掉
- **`claim-refuses-replaced-board` 的 GATE_PRE 覆寫改成蓋 `__round_waiting_detail`**：`__gate` 改呼叫明細之後，原本蓋 `__round_waiting` 的覆寫打不到

### 裁決

- Ruling: 名單檔在 abort 與 signal 的出口刪掉，其他出口仍靠 35 秒過期 — 這幾條出口之後 phase 不是 `waiting`，舊名單會被當成「被登記板暫停」而顯示假的 Paused，而 unhold 正是使用者拿回 session 的方式 — 代價：之後新增的 abort 出口要記得呼叫 `__round_list_drop`，漏了也只是回到最多 35 秒的舊行為
- Ruling: 名單清空、帳號用完而且這一輪有帳號切換失敗時，第三行單獨顯示 `[switch failed: n,n]` — spec〈statusline〉「不加標籤」那一條指的是「在等哪些 session」的標籤，「顯示失敗的帳號編號」那一條在這個情況仍然適用 — 代價：照字面讀的人會覺得第三行多了一個短標籤，拿掉只要改 statusline 一個分支
- Ruling: 最終 reviewer 放著不判斷的其餘六條都不處理 (gate 拿到 `wait` 之後 Paused 蓋住 resuming 最多 35 秒屬上面的過期窗；`__round_hold` 自己的迴圈不寫名單屬 C4 的設計；名單檔權限與登記板相同；hook 擋住時 statusline 是否重繪是 Claude Code 的行為；bidi 字元只影響外觀；長名字不截斷是〈決策〉的選擇) — 都是已有的設計或這張 ticket 以外的行為 — 代價：其中一條實際困擾使用者時要另開 ticket

### 沒有修的 Minor

- 新鮮度的窗 `2 × POLL + 5` 對要問 helper 的那一圈 (`cswap list` 最多 35 秒) 只剩 20 秒餘裕，標籤可能短暫消失
- `docs/smart-compact.md` 仍寫 `waiting` 不會有標籤，spec C 收尾補多 session 的故事時一起改
- `__round_list_write` 沒有目錄防護，暫存檔名固定是 `.tmp.$$`
- `__round_project` 對每個要等的 session 叫一次 `basename`
- 名單檔的時間在未來 (時鐘倒退) 時永遠不會過期
- 只有空白的明細行會被算成一個 session (gate 不會寫出這種行)
- 每次 refresh 多幾個 fork (`__round_file`、`__round_list_file`、`date`)
- 測試沒有涵蓋：未來的時間、有登記板時第一行格式錯誤、只有第一行、沒有 helper library 時的新分支、armed 加 hold 檔、不合法的 POLL
- 非 UTF-8 locale 下 C1 控制字元不會被拿掉
- 非 `waiting` 的 session 同時有名單檔與 hwap 的帳號等待時，Paused 的名單蓋掉 `resuming in`
- 計畫流程的 gate 因為強制流程接手而 abort 時，會刪掉同一個 session 強制流程的 gate 剛寫的名單檔，強制流程下一圈 (最多一個 poll) 再寫回來

### 誤報

無
