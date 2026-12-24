# C3：計畫切換加入一輪 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 計畫流程 compact 完、`planned` 查詢說有更好的帳號時，開始 (或加入) 一輪，等名單上的 session 以自己的方式 compact 完才切，一輪仍然只切一次。

**Architecture:**
- `__gate` 多一個參數 `mode`。`planned` 模式問 helper 的 `planned` 查詢，`switch <n>` 時走跟強制切換相同的一輪 (建立登記板、等名單、拿切換權、重問、續期、切換、清除)，`stay` 或其他答案時不切就回傳
- 計畫流程的 `__pick_switch` 改成呼叫 planned 模式的 `__gate`，拿掉 C2 的 `__round_begin_switch` (「沒有登記板就直接切、有就不切」)
- gate 在帳號可以用 (`ok`) 而登記板存在時問 `planned` 的那一步，改成全機每 `SMART_COMPACT_ROUND_ASK_SEC` 秒最多問一次，因為計畫切換的一輪可能持續很久，期間每個 tool 事件都多一次 `cswap list`

**Tech Stack:** bash、`flock`

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-multi-session-design.md#兩種切換怎麼讓名單上的-session-compact` (以及同一份的〈一輪與登記板〉、〈切換：一輪只切一次〉)

**Ticket:** #67
**Base:** feat/52-smart-compact-multi-session

## Acceptance criteria (逐字取自 #67)

- [ ] 計畫流程的 PostCompact 由 A2 的查詢得到要切的帳號時，開始一輪 (登記板若還沒有就建立)
- [ ] 計畫流程的 `armed`、`stopped` 不開始一輪
- [ ] 計畫切換開始的一輪不打斷其他 session，也不送鍵給正在工作的 session
- [ ] 計畫流程中在 `stopped` 被使用者打斷 (退回 standby 並設 suppress) 的 session 仍在名單上
- [ ] `/smart-compact-skip` 與 suppress 都不會讓 session 離開名單
- [ ] 測試：計畫切換等其他 session、其他 session 自己觸發計畫切換或碰到門檻變成強制切換後一起完成、被打斷的 session 仍要等
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- **沒有登記板時行為不變**：只有一個 session、登記板建得起來時，hook 對使用者看得到的行為與現在相同 (stdout、stderr、送出的按鍵、`cswap switch` 的次數與參數、exit code)。helper 被問的次數可以多 (拿到切換權後的重問)，既有的列只改 helper 的 stub，不改其他預期。登記板建不起來時照 C2 之前的方式直接切
- **鎖的規則** (同 C2)：機器鎖只在讀寫登記板時拿，持有時不呼叫 helper、不點名、不跑 `cswap`、不 sleep，也不與 session 的狀態鎖同時持有
- **切換權**：持有者一律是 `__round_token` (`<sid>:<pid>`)。拿 `__round_claim <token> <now> <id>`、續期 `__round_refresh <token> <now>`、放開 `__round_release <token> [<失敗的帳號>]`、清除 `__round_clear_if <id> <token>`，`<id>` 是算名單之前 `__round_read` 讀到的 `RB_id`
- **常數**：沿用 `SMART_COMPACT_ROUND_POLL_SEC` (15)、`SMART_COMPACT_ROUND_ASK_SEC` (120)、`SMART_COMPACT_SWITCH_CLAIM_TTL_SEC` (120)、`SMART_COMPACT_COMPACT_TTL_SEC` (900)，不新增
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改 (這份 plan 的〈執行紀錄〉除外)
- **測試只在 Docker 裡跑**：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`，不帶指令時跑 `bash tests/run`
  - worktree 是 bind mount 進 container 的，跑測試時不能改檔。mutant 要一個一個做：改、跑、還原，並用 `git diff --quiet` 確認還原了
  - `tests/common-helpers.sh` 的輸出先導到檔案再 grep
  - `sig-race-rc-is-flows` (#78) 偶爾失敗是既有問題，失敗時重跑一次，並寫進 report
- 絕不在這台機器上跑 hook、cswap、`smart-compact` 或 role

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **計畫切換的一輪由 `__gate` 的 planned 模式實作**，不在 `__pick_switch` 另寫一份等待與切換。
  Ruling: `__gate <abort_fn> <defer> <failed_var> [<mode>]`，`mode` 是空的或 `planned` — 等名單、拿切換權、重問、續期、清除這一串 C2 修了三輪才正確，複製一份會讓兩邊各自漂移 — 代價：`__gate` 多一個分支，planned 模式的差異要靠註解與測試守住
- **planned 模式與預設模式的差異** (其他步驟完全相同，包括快取答案與 `ROUND_ASK_SEC`)：
  1. 每次問 helper 都是 `__helper_run planned ${failed:+--exclude "$failed"} 2>/dev/null`，拿到切換權之後的重問也是
  2. `switch <n>`：開始一輪之後，把自己標成 `compacted` (`__round_mark "$SMART_COMPACT_SELF" compacted <now>`)，取代預設模式沒帶 `defer` 時的 `__round_skip`。這個 session 剛 compact 完，但登記板可能是在強制流程的 PostCompact 檢查過之後才建立的
  3. 切換確認成功就回傳 0，不再回到迴圈重問 (計畫切換一次只切一個帳號，`planned` 的 stub 與真實查詢在切換後都可能仍然說 `switch`)。切換失敗照預設模式處理 (加進 failed、放回登記板、回到迴圈問下一個候選)
  4. 其他答案 (`stay`、空的、`error:*`、`wait …`、`unmanaged`、`ok`)：不切，回傳 1。helper 又說出被排除的帳號時也回傳 1
  5. `abort_fn` 說停：回傳 4 (同預設模式)
  6. gate 自己的 `echo … >&2` 訊息在 planned 模式都不印，因為 C2 之前的 `__pick_switch` 不印任何東西
  7. 開頭的 `__clear_hold_until` 與 `wait` 的 hold 檔處理不影響 planned 模式 (`planned` 不會回 `wait`)，不必另外處理
- **`__pick_switch`**：保留函式名稱與「切換成功回 0、否則回 1」，內容只剩檢查 helper 可執行，然後 `__gate __ic_wait_abort '' PC_FAILED planned`，回傳值 0 照傳，其他都回 1。`__round_begin_switch`、`ROUND_BEGUN_ID` 與它們的測試列刪掉
- **一輪的結束**：計畫切換的一輪與強制切換的一樣，由切完帳號的 session 清掉，或由發現「不再需要切換」(gate 問到 `ok`，`planned` 也說 `stay`) 的 session 清掉。planned 模式問到 `stay` 只代表自己不切，不清登記板，因為它不知道目前帳號有沒有用完，接下來同一個 PostCompact 呼叫的預設模式 gate 會判斷
- **`ok` 時問 `planned` 改成全機節流**：登記板多一行 `checked <epoch>`，`__round_read` 讀進 `RB_checked` (沒有這一行時是 0)，`__round_write` 照樣寫回。gate 問到 `ok` 而登記板存在時，先在機器鎖底下看 `checked`：距今不到 `SMART_COMPACT_ROUND_ASK_SEC` 就不問 `planned`、直接放行，否則寫入 `checked <now>`、放開鎖，再在鎖外問 `planned`，`stay` 才 `__round_clear_if`。新函式 `__round_check_due <now>`：回 0 表示輪到這次呼叫去問 (已經寫入 `checked`)，回 1 表示不用問 (登記板不在、最近有人問過、或鎖/寫入失敗)
  Ruling: 節流記在登記板上而不是每個行程自己記 — gate 是每個 hook 事件一個新行程，行程內的記錄留不住 — 代價：使用者帳號恢復可用之後，登記板最多晚 120 秒才被清掉
- **被打斷、skip、suppress 的 session 仍在名單上**：C1 的點名不看 phase、`skip`、`suppress`，所以不需要改程式，Task 2 用測試釘住

## Review Focus

1. **只有一個 session 的計畫切換**：`planned` 說 `switch 2`，登記板出現又被刪掉，`cswap switch 2` 只跑一次，接著送「繼續」，與 C2 的行為相同。Task 1 一列
2. **計畫切換等待中，使用者送了 prompt** (`__ic_wait_abort` 說停)：不切，hook 結束，登記板留著 (自己是 `compacted`)，下一個 PostCompact 或 gate 處理。Task 1 一列
3. **計畫切換等待中，另一個 session 因為強制切換先切了**：等待中的計畫流程發現登記板不見，重問 `planned` 得到 `stay`，不再切，`cswap switch` 總共一次。Task 2 一列
4. **兩個 session 都在計畫流程的 PostCompact 等**：名單清空後只有一個切換。Task 2 一列
5. **計畫切換的一輪進行中，沒參與的 session 一直在用工具**：每個 gate 都放行，`planned` 在 120 秒內最多被問一次。Task 2 一列

## 參考

- **C2 的交接**：#67 的 comment (切換權的函式、`RB_id`、`ok` 時問 `planned`)
- **gate**：`common-helpers.sh` 的 `__gate` (含開頭的長註解)、`__round_*`
- **計畫流程**：`smart-compact-planned.sh` 的 `__pick_switch`、`__on_post_compact`、`__ic_wait_abort`
- **測試前例**：`tests/smart-compact-round.sh` 的 `sim`、`gate`/`gate_bg`、`send` (經過 hook 入口的兩個 session) 與 helper stub (`HMODE_FILE`、`PLANNED_FILE`、`PLANNED_HOOK`)；`tests/smart-compact-planned.sh` 的 `pick-switch-*`、`pc-planned-*` 列

---

### Task 1: gate 的 planned 模式，計畫流程用它加入一輪

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`__gate` 與它開頭的註解；刪掉 `__round_begin_switch`)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh` (`__pick_switch` 與它的註解)
- Test: `tests/smart-compact-round.sh`、`tests/smart-compact-planned.sh`

**Interfaces:**
- Consumes: C2 的 `__round_start`、`__round_mark`、`__round_waiting`、`__round_claim`、`__round_refresh`、`__round_release`、`__round_clear_if`、`__round_token`、`SMART_COMPACT_SELF`
- Produces: `__gate <abort_fn> <defer> <failed_var> [planned]`，planned 模式回傳 0 (切換確認成功)、1 (不切)、4 (abort_fn 說停)。`__pick_switch` 回傳 0/1 不變

- [ ] **Step 1: 寫測試列**

`tests/smart-compact-round.sh` 的 `gate` harness 加第 5 個參數傳給 `__gate` 的 `mode`。新增的列 (名稱、情境、預期)：

```
gate-planned-single-switches: 只有 sidA，PLANNED_FILE=switch 2，gate planned 模式 → rc 0、switched 1、登記板 absent、stderr 空
gate-planned-marks-compacted: 登記板已有 sidB busy 300k 要等，sidA 以 planned 模式加入 → 1 秒後登記板有 `session sidA compacted`、switched 0、gate 還在跑
gate-planned-waits-then-switches: 承上，標 sidB compacted → gate 在 8 秒內 rc 0、switched 1、登記板 absent
gate-planned-stay-no-board: PLANNED_FILE=stay → rc 1、switched 0、登記板 absent (沒開始一輪)
gate-planned-board-gone-reasks: sidA planned 模式在等 sidB；另一行程照強制切換切到 2 並刪掉登記板，PLANNED_FILE 改成 stay → sidA rc 1、switched 1
gate-planned-abort: 等待中 abort_fn 開始回 1 → rc 4、switched 0、登記板 present 而且 sidA 是 compacted
```

`tests/smart-compact-planned.sh`：`pick-switch-skips-in-round*` 兩組列改成「登記板存在時 `__pick_switch` 加入這一輪」：登記板上沒有別人要等時，`cswap switch 3` 一次、登記板被刪掉；有別人要等時 (用 `sim` 的做法造一個 busy 300k 的 session，或直接在登記板寫 `session other compacting <now>`) 在 abort 之前不切。其他既有的 `pc-*` 列只在 helper 被多問 (重問) 而 stub 答案不夠時調整 stub。

- [ ] **Step 2: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/smart-compact-round.sh 2>&1 | grep -E "^FAIL"; bash tests/smart-compact-planned.sh 2>&1 | grep -E "^FAIL"'`
Expected: 上面新增與改寫的列失敗

- [ ] **Step 3: 實作**

照〈決策〉：`__gate` 的 planned 模式、`__pick_switch` 改成呼叫它、刪掉 `__round_begin_switch` 與只測它的列。`__gate` 開頭的註解補上 planned 模式的段落，`__pick_switch` 的註解改寫成「加入一輪」。

- [ ] **Step 4: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/common-helpers.sh ansible/roles/claude_code/files/hooks/smart-compact-planned.sh tests/smart-compact-round.sh tests/smart-compact-planned.sh
git commit -m "feat(claude): 計畫切換 compact 完後加入一輪，等其他 session compact 完才切 (#67)"
```

### Task 2: 多個 session 的計畫切換，以及 `ok` 時問 `planned` 的節流

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`__round_read`、`__round_write`、新增 `__round_check_due`、`__gate` 的 `ok` 分支與註解)
- Test: `tests/smart-compact-round.sh`

**Interfaces:**
- Consumes: Task 1 的 planned 模式與 `__pick_switch`
- Produces: 登記板的 `checked <epoch>` 行與 `RB_checked`；`__round_check_due <now>` (0 = 這次呼叫去問，已寫入 `checked`；1 = 不用問)。C7 不需要它

- [ ] **Step 1: 寫測試列**

端到端的列經過 hook 入口 (`send`)，兩個以上 `sim` 的 session。PostCompact 的計畫流程要先讓 sidA 的狀態在計畫流程的 `compacting` (照 `tests/smart-compact-planned.sh` 寫狀態檔的做法)，再送 `PostCompact`。

```
planned-round-waits-for-busy: sidA 計畫流程 PostCompact、PLANNED_FILE=switch 2，sidB busy 300k → 2 秒後沒有 cswap switch、登記板 present、sidB 沒收到任何鍵 (FAKE_LOG 沒有送給 sidB 的 send-keys)
planned-round-other-planned-joins: 承上，sidB 也照計畫流程 compact (PreCompact 標 compacting、PostCompact) → 兩個 PostCompact 都在 15 秒內結束，cswap switch 總共 1 次，登記板 absent，兩個都送了「繼續」
planned-round-other-forced-joins: 同第一列，但 sidB 改成 HMODE=sw2 時送 PreToolUse (強制流程進入、compact、PostCompact) → cswap switch 總共 1 次，登記板 absent
planned-round-interrupted-still-waited: sidB 的狀態 phase=standby、suppress=1 (在 stopped 被使用者打斷) → sidA 仍然等 (2 秒後沒有切換)；接著標 sidB compacted → 切換一次
planned-round-skip-still-waited: 同上，sidB 的狀態 skip=1
planned-armed-no-round: sidA 計畫流程從 standby 走到 armed、再到 stopped (照 planned 測試的做法觸發) → 這段期間登記板一直 absent
gate-ok-planned-throttled: 登記板存在 (planned 的一輪)、HMODE=ok、PLANNED_FILE=switch 2，同一秒內 sidC 的 gate 跑 5 次 → 全部 rc 0，`helper planned` 只被問 1 次，登記板 present
gate-ok-planned-due-again: 承上，登記板的 checked 改成 121 秒前、PLANNED_FILE=stay → 下一次 gate 問 planned 並清掉登記板
```

- [ ] **Step 2: 在 Docker 裡跑，確認節流的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/smart-compact-round.sh 2>&1 | grep -E "^FAIL"'`
Expected: `gate-ok-planned-*` 失敗。端到端的列在 Task 1 之後可能已經通過，在 report 裡註明哪些一開始就通過，並用 mutant 證明它們會抓到錯 (例如 planned 模式把自己標成 `skipped`、`__pick_switch` 在登記板存在時直接回 1)

- [ ] **Step 3: 實作**

照〈決策〉的節流：`RB_checked`、`__round_check_due`、`ok` 分支先問它。

- [ ] **Step 4: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/common-helpers.sh tests/smart-compact-round.sh
git commit -m "feat(claude): 計畫切換的一輪涵蓋多個 session，帳號可用時全機每 2 分鐘最多問一次 planned (#67)"
```

## 執行紀錄

commit 範圍：a168108..4bbce79。做出來的東西與上面〈決策〉不同或多出來的地方，以做出來的為準：

- **planned 模式問 helper 走 `__gate_ask`**：預設模式與 planned 模式共用，預設模式 `ok` 分支問 `planned` 也改用它
- **`__pick_switch` 不再在第一次問 `planned` 前呼叫 `__ic_wait_abort`**：gate 在每次 sleep 前與切換前都會問 abort_fn，`__on_post_compact` 在 `__pick_switch` 之後也會再問
- **等待中的計畫流程被打斷時離開這一輪** (〈決策〉沒有寫，最終 review 發現被打斷的等待者會留下沒人能結束的一輪)：新的 `__round_leave <sid> <id>` 在機器鎖底下刪掉自己那一行，登記板上沒有其他 session、也沒有有效的切換權時，連登記板一起刪 (只刪自己看到的那一輪)。因此〈Review Focus〉第 2 點「登記板留著 (自己是 `compacted`)，下一個 PostCompact 或 gate 處理」不成立，現在是自己離開，只剩自己時一輪結束
- **planned 模式已經在等時，helper 回 `error:*` 不放棄**：保留上一次的 `switch` 答案繼續等，下一次仍在 `ROUND_ASK_SEC` 後重問。第一次的答案與其他非 `switch` 的答案照〈決策〉第 4 點回 1
- **快取的 `switch <n>` 若 `<n>` 已被別人記進登記板的 `failed`，丟掉快取並立刻帶 `--exclude` 重問**，不直接放棄 (兩種模式都是)
- **`checked` 在未來 (時鐘倒退) 時算成該問了**，改寫成現在再問

### 裁決

- Ruling: 計畫切換的一輪由 `__gate` 的 planned 模式實作 — 等名單、拿切換權、重問、續期、清除這一串 C2 修了三輪才正確，複製一份會各自漂移 — 代價：`__gate` 多一個分支，差異靠註解與測試守住
- Ruling: `ok` 時問 `planned` 的節流記在登記板上 — gate 每個 hook 事件都是新行程，行程內的記錄留不住 — 代價：帳號恢復可用之後，登記板最多晚 120 秒才清，機器上沒有 hook 事件時一直留到下一個事件
- Ruling: `planned-armed-no-round` 從 `stopped` 開始，不從真的 standby → armed 走 — `armed`/`stopped` 的程式路徑沒有任何登記板呼叫，Stop 的路徑有 mutant 守住，真的 armed 需要計畫流程測試的 ledger 與預算設定，登記板的測試沒有 — 代價：armed 路徑若加了登記板呼叫，只有 review 抓得到
- Ruling: 拿到切換權後的確認重問遇到 `error:*` 仍然回 1 (放開切換權) — 那是切換前最後一次確認，F3 只處理等待中的錯誤 — 代價：如果發生在唯一的計畫等待者身上，這一輪留到節流的 `planned` 檢查聽到 `stay`，或別的 session 切換時才結束
- Ruling: `__round_leave` 在登記板沒人時連 `failed` 一起刪 — 沒有人會再用那份名單 — 代價：下一輪可能再試一次那個失敗過的帳號
- Ruling: 等待後聽到 `stay`、或確認重問不是 `switch` 而回 1 時，不呼叫 `__round_leave` — `stay` 代表這個 session 做完了，它的 `compacted` 是真的 — 代價：之後的一輪在這個標記比該輪舊之前，可能不等這個 session
- Ruling: `__round_leave` 刪自己那一行時不比對登記板的 id — 要出事得在等待者的 abort 檢查與 leave 之間 (中間沒有 helper 呼叫或 sleep)，舊的一輪結束、新的一輪開始、而且同一個 session 開始新的 compact — 代價：在那個窗口內一輪可能在這個 session compact 時切換，與 C2 接受的「最後一次檢查到 `cswap switch` 之間」相同

### 沒有修的 Minor

- 重複的測試設定 (`joins-existing` 與 `pc_start`)
- 預設模式的 helper 若不理會 `--exclude`，等待時每 15 秒 (而不是 120 秒) 被問一次，不會空轉
- `smart-compact-planned.sh:717` 有一行註解約 112 欄
- 強制流程的 `__round_start` 到它第一次標記之間有微秒級的 race，該 session 自己的 PostCompact gate 會開新的一輪，所以會自己恢復
- 預設模式的 `gate-failed-by-other-reasks` 有沒有 F1 的修正都會通過 (拿切換權後的確認重問已經會換掉目標)，只用來防回歸

### 誤報

- Task 1 Codex「缺少全機節流」：plan 把節流排在 Task 2
