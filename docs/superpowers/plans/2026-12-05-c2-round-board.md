# C2：登記板與一輪 (強制切換) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** gate 判斷要切帳號時開始一輪，建立機器層級的登記板。還有需要 compact 的 session 沒完成時，任何 session 都不切帳號。名單清空後只有一個 session 切換，而且一輪只切一次。

**Architecture:**
- `common-helpers.sh` 新增登記板模組：機器鎖、登記板的讀寫、`compacting`/`compacted` 的標記、算出還要等誰
- 強制流程的 `PreCompact`/`PostCompact` 在登記板存在時標記自己的進度
- `__gate` 在 helper 說 `switch` 時開始一輪，名單不空就像帳號用完一樣暫停，名單清空後搶到「切換權」的 session 才切。helper 說帳號可以用時，順便檢查登記板是不是已經不需要了
- 計畫流程的 `__pick_switch` 在登記板存在時不切，留給 gate

**Tech Stack:** bash、`flock`

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-multi-session-design.md#一輪與登記板` (以及同一份的〈登記板記錄的進度〉、〈切換：一輪只切一次〉、〈一輪進行中，所有 compact 都在 PostCompact 擋住〉)

**Ticket:** #66
**Base:** feat/52-smart-compact-multi-session

## Acceptance criteria (逐字取自 #66)

- [ ] gate 判斷目前帳號用完、要切換時，在機器鎖底下建立這一輪的登記板 (若還沒有)。登記板放在 `/tmp/claude-<uid>/` 底下
- [ ] 登記板存在時，任何 compact 的 `PreCompact` 寫 `compacting`、`PostCompact` 寫 `compacted`
- [ ] 要等的 session = C1 點名中需要 compact、而且在登記板上不是 `compacted` 或 `exempt` 的，加上 `compacting` 而還沒逾時 (900 秒) 的
- [ ] 還有人要等時，所有切換點都不切：gate 原本要切換時改成暫停，原本就放行的照常放行
- [ ] smart compact 自己送的 compact 在 PostCompact 擋到這一輪結束，結束時照 spec B 的規則送後續的鍵
- [ ] 名單清空後，第一個在鎖底下確認登記板還在、名單仍空的 session，在鎖外重問 helper 確認仍需切換，用 spec A 的規則挑帳號並切換，再清掉登記板。其他 session 發現登記板不在就重問 helper，不直接切
- [ ] 不再需要切換 (目前帳號沒用完、計畫切換查詢也說不切) 時，發現的 session 清掉登記板，被擋住的都在原帳號繼續
- [ ] 切換失敗的帳號記在登記板上，這一輪不再試，登記板不清
- [ ] 結束一輪的 session 死掉時，下一個檢查的 session 能結束這一輪
- [ ] helper 不在機器鎖底下呼叫
- [ ] 測試：兩個模擬 session 的強制切換 (第二個在下一個事件被拉進來)、一輪只切一次、窗口 reset 時一輪結束、切換失敗不重試、結束一輪的 session 死掉、`compacting` 逾時
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- **沒有登記板時行為不變**：只有一個 session 時，hook 對使用者看得到的行為與現在相同 (stdout、送出的按鍵、cswap 呼叫的次數與參數、exit code)。唯一的差別是登記板檔會短暫出現再被清掉。基準是 feat/52 目前的程式 (C1 之後)，既有的測試列不改預期
- **鎖的規則**：機器鎖只在讀寫登記板時拿，寫完就放。持有機器鎖時不呼叫 helper、不點名 (點名會讀 transcript)、不跑 `cswap`、不 sleep。session 的狀態鎖與機器鎖不同時持有
- **C1 的介面**：`__sessions_scan`、`__session_roll` (need 是 `yes` 或 `no *`)。讀別的 session 的狀態一律在 subshell 裡 (`__session_mux` 的做法)，不直接呼叫會改寫 `IC_*` 的 `__state_read`
- **常數**：`SMART_COMPACT_COMPACT_TTL_SEC` (900) 是 `compacting` 的逾時。新增 `SMART_COMPACT_ROUND_POLL_SEC=15` (等名單時多久重新檢查一次) 與 `SMART_COMPACT_SWITCH_CLAIM_TTL_SEC=60` (切換權多久沒清掉就算拿著它的 session 死了，大於 `cswap switch` 的上限 30 秒加 5 秒)
- **測試 seam**：登記板與機器鎖在 `${IC_TMP_BASE:-/tmp/claude-$(id -u)}` 底下。點名用 C1 的 `SMART_COMPACT_SESSIONS_DIR`、`SMART_COMPACT_PROJECTS_DIR`
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改
- **測試只在 Docker 裡跑**：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`，不帶指令時跑 `bash tests/run`
  - worktree 是 bind mount 進 container 的，跑測試時不能改檔。mutant 要一個一個做：改、跑、還原，並用 `git diff --quiet` 確認還原了
  - `tests/common-helpers.sh` 的輸出先導到檔案再 grep
  - 失敗時保留 `tests/run` 的輸出，才看得出是哪一列。`sig-race-rc-is-flows` (#78) 偶爾失敗是既有問題，失敗時重跑一次，並寫進 report
- 絕不在這台機器上跑 hook、cswap 或 role

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **登記板的檔案**：`<base>/smart-compact-round`，機器鎖是 `<base>/smart-compact-round.lock`。內容一行一筆，欄位用空白分隔，寫入時先寫暫存檔再 `mv`：
  - `started <epoch>`：這一輪開始的時間
  - `failed <n,n,…>`：這一輪切換失敗的帳號，沒有時不寫這一行
  - `switching <sessionId> <epoch>`：拿到切換權的 session 與時間，沒有時不寫
  - `session <sessionId> <state> <epoch>`：每個 session 的進度，`state` 是 `compacting`、`compacted`、`exempt` (`exempt` 由 C6 寫入，這張只要讀得懂)，`sent` 留給 C5
  看不懂的行略過。整個檔案讀不懂時當成沒有登記板，但不刪它 (下一個寫入的 session 會整個重寫)
- **機器鎖**：`__round_lock`/`__round_unlock` 用自己的 fd 變數，不與 `__lock` 的 `__LOCK_FD` 共用，因為 gate 的呼叫端可能在別的地方用到 `__lock`
- **自己是誰**：兩個流程 script 開頭把輸入的 `session_id` 放進全域變數 `SMART_COMPACT_SELF`，登記板函式與 gate 用它
- **還要等誰**：`__round_waiting <now>` 印出還要等的 sessionId，一行一個。照 AC：點名中 `__session_roll` 的 need 是 `yes`、而且登記板上不是 `compacted` 或 `exempt` 的，加上登記板上 `compacting` 而且還沒超過 `SMART_COMPACT_COMPACT_TTL_SEC` 的 (不論點名結果)。**自己永遠不在自己的名單上**：自己要 compact 時是強制流程在處理 (gate 帶 `defer` 時回 5)，而 `PostCompact` 時自己的 `compacted` 可能還沒寫入 (兩個流程平行執行)，把自己算進去會讓 gate 等自己
- **進度的標記**：強制流程的 `__on_precompact`、`__on_post_compact` 一開頭，在登記板存在時把自己標成 `compacting`、`compacted` (不論這次 compact 是誰送的、強制流程有沒有在跑)。計畫流程不標，避免兩個流程重複寫
- **gate 怎麼開始與暫停一輪** (`__gate` 的 `switch <n>` 分支)：
  1. 登記板不存在就在機器鎖底下建立 (`started`)
  2. 帶 `defer` 時照舊回 5 (強制流程接手 compact)
  3. 在鎖外算 `__round_waiting`。不空就暫停：sleep `SMART_COMPACT_ROUND_POLL_SEC` 後回到迴圈開頭重問 helper (sleep 之前照舊呼叫 `abort_fn`)。暫停期間不寫 `hwap-hold-until` (statusline 的說明由 C7 做)
  4. 名單空了：在機器鎖底下重讀登記板，確認登記板還在、沒有別人拿著還沒逾時的切換權，然後寫入 `switching <自己> <now>` 並放開鎖。登記板不在了就回到迴圈開頭重問 helper，不切。別人拿著切換權就暫停 (同步驟 3)
  5. 拿到切換權之後，在鎖外重問 helper (帶上登記板的 `failed` 與這次呼叫自己的失敗名單)。仍然說 `switch <n>` 才照現在的規則 `__switch_to`。成功就在機器鎖底下刪掉登記板。失敗就在機器鎖底下把帳號加進 `failed`、清掉自己的 `switching`，登記板保留，回到迴圈開頭。重問時 helper 已經不說 `switch`，就清掉自己的 `switching` 並照新的答案處理 (`ok` 走下面的「不再需要」)
- **不再需要切換**：gate 問到 `ok` 而登記板存在時，在鎖外問 helper 的 `planned` 模式 (帶 `failed`)。回 `stay` 就在機器鎖底下刪掉登記板。回 `switch <n>` (計畫切換的一輪，C3 的範圍) 或錯誤時保留登記板。不論哪一種，gate 都照舊放行
- **自我修復**：拿到切換權的 session 死掉時，`switching` 超過 `SMART_COMPACT_SWITCH_CLAIM_TTL_SEC` 就算失效，下一個 gate 照步驟 4 接手。切完帳號沒清掉登記板就死掉時，下一個 gate 會問到 `ok` (新帳號可以用)，照「不再需要切換」清掉
- **計畫流程的切換點**：`__pick_switch` 在登記板存在時不切，什麼都不做，接著照舊呼叫 gate。由計畫切換開始一輪是 C3 的範圍
- **登記板的 `failed` 與 gate 的失敗名單**：gate 問 helper 時，`--exclude` 帶的是登記板的 `failed` 加上 failed_var 的名單。gate 自己切換失敗時兩邊都加

## Review Focus

1. **只有一個 session**：gate 說要切換時，登記板出現、名單是空的、自己搶到切換權、切換成功、登記板被刪掉，cswap 只被呼叫一次，與現在的行為相同。Task 2 一列
2. **兩個 session 同時發現名單空了**：只有一個切換，另一個在登記板消失後重問 helper，看到新帳號可以用就放行，cswap `switch` 總共一次。Task 2 一列
3. **拿到切換權的 session 在 `cswap switch` 途中死掉**：60 秒後別人接手，不會永遠暫停。Task 2 一列
4. **PostCompact 的平行流程**：強制流程的 `PostCompact` 呼叫 gate 時，自己的 `compacted` 可能還沒寫入，gate 不能等自己。Task 1 一列 (名單不含自己)，Task 2 一列 (端到端)
5. **登記板檔壞掉** (半寫、亂碼)：當成沒有登記板，hook 照常運作，不 crash。Task 1 一列

## 參考

- **C1 的介面與注意事項**：#66 的 comment
- **gate**：`common-helpers.sh` 的 `__gate`、`__switch_to`、`__helper_run`、`__failed_has`/`__failed_add`
- **兩個流程的 compact 處理**：`smart-compact-forced.sh` 的 `__on_precompact`、`__on_post_compact`，`smart-compact-planned.sh` 的 `__pick_switch`、`__on_post_compact`
- **點名**：`common-helpers.sh` 的 `__sessions_scan`、`__session_roll`
- **測試前例**：`tests/smart-compact-sessions.sh` (sleep 當 session、寫 session 紀錄與 transcript)，`tests/smart-compact-forced.sh` (fake cswap、gate 的列)，`tests/fakes/cswap`

---

### Task 1: 登記板模組與進度的標記

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh`
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh` (`__on_precompact`、`__on_post_compact` 開頭，以及 `SMART_COMPACT_SELF`)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh` (`SMART_COMPACT_SELF`)
- Test: 新的 `tests/smart-compact-round.sh`，`tests/smart-compact-forced.sh`

**Interfaces:**
- Consumes: C1 的 `__sessions_scan`、`__session_roll`
- Produces:
  - 常數 `SMART_COMPACT_ROUND_POLL_SEC=15`、`SMART_COMPACT_SWITCH_CLAIM_TTL_SEC=60`
  - `SMART_COMPACT_SELF` (兩個流程設定)
  - `__round_file`：印出登記板的路徑
  - `__round_lock`/`__round_unlock`
  - `__round_read`：讀登記板到全域變數 `RB_exists` (0/1)、`RB_started`、`RB_failed`、`RB_switching_sid`、`RB_switching_at`，以及 `RB_sessions` (一行一筆 `<sessionId> <state> <epoch>`)。呼叫端持鎖或不持鎖都可以 (不持鎖時只用來判斷)
  - `__round_write`：把上面的變數寫回 (暫存檔加 `mv`)，呼叫端持鎖
  - `__round_start <now>`：持鎖，登記板不存在才建立。回 0
  - `__round_mark <sessionId> <state> <now>`：持鎖，登記板存在才寫那個 session 的進度，不存在時什麼都不做
  - `__round_clear`：持鎖刪掉登記板
  - `__round_waiting <now>`：不持鎖 (點名在鎖外)，印出還要等的 sessionId，規則見〈決策〉

- [ ] **Step 1: 寫失敗的測試**

`tests/smart-compact-round.sh` 是新檔，沿用 `tests/smart-compact-sessions.sh` 的寫法 (sleep 當 session、寫 session 紀錄、transcript 與狀態檔的 `mux`)。

1. `round-start-creates-once`
   - 行為：建立登記板，已經有了就不動
   - 測試位置：`tests/smart-compact-round.sh`。呼叫 `__round_start 1000` 兩次，第二次用 `2000`
   - 期望值來源：AC 第 1 項。檔案在 `$IC_TMP_BASE/smart-compact-round`，`started 1000`
   - 必須抓到的破綻：每次都重寫，讓 `started` 與已記下的進度被蓋掉
2. `round-mark-only-when-exists`
   - 行為：沒有登記板時不標記
   - 測試位置：同上，沒有登記板時呼叫 `__round_mark s1 compacting 1000`
   - 期望值來源：AC 第 2 項。檔案仍不存在
   - 必須抓到的破綻：標記時順便建立登記板
3. `round-mark-roundtrip`
   - 行為：標記、改寫與讀回
   - 測試位置：同上。先 `compacting` 再 `compacted`，另一個 session `compacting`
   - 期望值來源：〈決策〉的檔案格式。`RB_sessions` 有兩行，s1 是 `compacted`
   - 必須抓到的破綻：同一個 session 留下兩行
4. `round-garbage-file`
   - 行為：登記板壞掉 (Review Focus 5)
   - 測試位置：同上，檔案內容是二進位亂碼加上半行 `session s1`
   - 期望值來源：〈決策〉。`__round_read` 回 0，看不懂的行略過，函式不印錯誤
   - 必須抓到的破綻：`read` 的錯誤讓呼叫端中斷
5. `waiting-need-yes`、`waiting-compacted-excluded`、`waiting-exempt-excluded`
   - 行為：名單的基本規則
   - 測試位置：同上。兩個活著的模擬 session，都需要 compact (busy、context 300000、有 `mux`)
     - 都沒有進度：兩個都在名單上
     - 其中一個 `compacted`：只剩另一個
     - 其中一個 `exempt`：只剩另一個
   - 期望值來源：AC 第 3 項
   - 必須抓到的破綻：把 `compacted` 也算進去，或忽略 `exempt`
6. `waiting-compacting-overrides`、`waiting-compacting-expired`
   - 行為：`compacting` 不論點名都要等，逾時就不算
   - 測試位置：同上。一個 session 的 context 只有 100000 (點名說不需要)，登記板上是 `compacting`
     - 時間是 now-100：在名單上
     - 時間是 now-901：不在名單上
   - 期望值來源：AC 第 3 項，900 秒
   - 必須抓到的破綻：`compacting` 也要點名說需要才等，或沒有逾時
7. `waiting-excludes-self`
   - 行為：自己不在自己的名單上 (Review Focus 4)
   - 測試位置：同上。`SMART_COMPACT_SELF` 是其中一個需要 compact 的 session
   - 期望值來源：〈決策〉還要等誰。只印另一個
   - 必須抓到的破綻：gate 在 PostCompact 等自己
8. `waiting-no-sessions`
   - 行為：點名讀不到時名單是空的
   - 測試位置：同上，`SMART_COMPACT_SESSIONS_DIR` 不存在
   - 期望值來源：spec〈點名〉的退回行為。什麼都不印
   - 必須抓到的破綻：讀不到時當成還有人要等
9. `precompact-marks`、`postcompact-marks`
   - 行為：強制流程的 `PreCompact`/`PostCompact` 標記自己的進度，不論 trigger
   - 測試位置：`tests/smart-compact-forced.sh`。登記板存在，送 `PreCompact` (`trigger` 分別是 `manual`、`auto`) 與 `PostCompact`，強制流程的 phase 是 `standby`
   - 期望值來源：AC 第 2 項。登記板上這個 session 依序是 `compacting`、`compacted`，hook 的 stdout 與按鍵照舊
   - 必須抓到的破綻：只在強制流程自己的 compact 時標記
10. `postcompact-marks-without-precompact`
    - 行為：`PreCompact` 時登記板還不存在，`PostCompact` 時已經存在
    - 測試位置：同上，只在 `PostCompact` 之前建立登記板
    - 期望值來源：spec〈登記板記錄的進度〉的 `compacted` 那一列。寫入 `compacted`
    - 必須抓到的破綻：只改寫已經有 `compacting` 的 session
11. `no-round-no-file`
    - 行為：沒有登記板時，兩個流程都不建立它
    - 測試位置：同上，送一輪 `PreCompact`/`PostCompact`
    - 期望值來源：Global Constraints 沒有登記板時行為不變。檔案不存在
    - 必須抓到的破綻：標記時建立登記板

- [ ] **Step 2: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/smart-compact-round.sh 2>&1 | grep -E "^FAIL"; bash tests/smart-compact-forced.sh 2>&1 | grep -E "^FAIL"'`
Expected: 新的列失敗

- [ ] **Step 3: 實作**

照〈Interfaces〉與〈決策〉。

- [ ] **Step 4: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/common-helpers.sh ansible/roles/claude_code/files/hooks tests/smart-compact-round.sh tests/smart-compact-forced.sh
git commit -m "feat(claude): smart compact 的登記板與每個 session 的 compact 進度 (#66)"
```

### Task 2: gate 依登記板開始、暫停與結束一輪

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`__gate`)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh` (`__pick_switch`)
- Test: `tests/smart-compact-round.sh`、`tests/common-helpers.sh` (既有的 gate 列不改預期)

**Interfaces:**
- Consumes: Task 1 的登記板模組與 `SMART_COMPACT_SELF`
- Produces: `__gate` 的行為照〈決策〉，參數與回傳值不變

- [ ] **Step 1: 寫失敗的測試**

這些列直接呼叫 `__gate`，或透過 entry 送 hook 事件。fake cswap 與 helper 的設定沿用 `tests/smart-compact-forced.sh` 的寫法。`SMART_COMPACT_ROUND_POLL_SEC` 在測試裡設成 1，`SMART_COMPACT_SWITCH_CLAIM_TTL_SEC` 設成 3。

1. `gate-single-session-switches`
   - 行為：只有一個 session 時照舊切換 (Review Focus 1)
   - 測試位置：`tests/smart-compact-round.sh`。helper 先說 `switch 2`、切換後說 `ok`，點名只有自己
   - 期望值來源：Global Constraints 沒有登記板時行為不變。gate 回 0，cswap `switch 2` 一次，最後沒有登記板
   - 必須抓到的破綻：開始一輪之後沒有清掉登記板
2. `gate-defer-starts-round`
   - 行為：帶 `defer` 時建立登記板再回 5
   - 測試位置：同上，helper 說 `switch 2`
   - 期望值來源：AC 第 1 項 (不論接著能不能進入強制切換)。回 5，登記板存在，cswap 沒被呼叫
   - 必須抓到的破綻：帶 `defer` 時不建立登記板
3. `gate-waits-for-other`
   - 行為：還有人要等時暫停，不切
   - 測試位置：同上。另一個模擬 session 需要 compact、登記板上沒有它的進度。gate 在背景執行，2 秒後檢查，接著把那個 session 標成 `compacted`
   - 期望值來源：AC 第 4 項。標記之前 cswap 沒有 `switch`、gate 還在跑。標記之後 gate 切換並回 0，登記板被刪掉
   - 必須抓到的破綻：開始一輪之後仍然直接切
4. `second-session-pulled-in`
   - 行為：兩個模擬 session 的強制切換，第二個在下一個事件被拉進來
   - 測試位置：同上，透過 entry。session A 的 `PreToolUse` 讓 helper 說 `switch 2`：A 進入強制流程 (送 `/compact`)、登記板建立。session B 的 `PreToolUse` 也看到 `switch 2`，因為登記板擋住了切換，B 也進入強制流程。A 的 `PostCompact` 標記 `compacted` 並進入 gate，等 B。B 的 `PostCompact` 之後兩邊都放行
   - 期望值來源：AC 第 11 項的第一個情境與 spec〈兩種切換怎麼讓名單上的 session compact〉的強制切換。兩個 session 都收到 `/compact`，cswap `switch` 總共一次，最後沒有登記板，兩邊照 spec B 的規則送「繼續」
   - 必須抓到的破綻：A 在 B compact 之前就切
5. `one-switch-per-round`
   - 行為：兩個 session 同時發現名單空了，只切一次 (Review Focus 2)
   - 測試位置：同上，兩個 gate 同時在背景執行，點名裡只有它們兩個，登記板上兩個都是 `compacted`
   - 期望值來源：AC 第 6 項。cswap `switch` 總共一次，兩個 gate 都回 0
   - 必須抓到的破綻：沒有切換權，兩個都切
6. `window-reset-ends-round`
   - 行為：不再需要切換時一輪結束，被擋住的都在原帳號繼續
   - 測試位置：同上。gate 因為另一個 session 而暫停，接著 helper 改說 `ok`、`planned` 說 `stay`
   - 期望值來源：AC 第 7 項。gate 回 0，cswap 沒有 `switch`，登記板被刪掉
   - 必須抓到的破綻：helper 說 `ok` 之後仍然等名單
7. `planned-switch-keeps-round`
   - 行為：`ok` 但 `planned` 說要切時，登記板保留
   - 測試位置：同上，helper 預設模式說 `ok`，`planned` 說 `switch 3`
   - 期望值來源：〈決策〉不再需要切換。gate 回 0，登記板還在
   - 必須抓到的破綻：一看到 `ok` 就刪登記板
8. `failed-switch-not-retried`
   - 行為：切換失敗的帳號記在登記板上，這一輪不再試
   - 測試位置：同上。fake cswap 讓 `switch 2` 失敗，helper 在 `--exclude 2` 時說 `switch 3`。另一個 gate 之後再跑一次
   - 期望值來源：AC 第 8 項。登記板的 `failed` 有 `2`，切換失敗之後登記板還在 (直到切到 3 才刪)，第二個 gate 問 helper 時帶 `--exclude 2`
   - 必須抓到的破綻：失敗名單只留在那一次呼叫裡
9. `claim-holder-dies`
   - 行為：拿到切換權的 session 死掉 (Review Focus 3)
   - 測試位置：同上。登記板寫入 `switching other <now-4>` (已超過測試的 3 秒)，gate 執行
   - 期望值來源：AC 第 9 項。gate 拿到切換權、切換、刪掉登記板
   - 必須抓到的破綻：切換權沒有逾時
10. `stale-round-after-switch`
    - 行為：切完帳號沒清掉登記板就死掉
    - 測試位置：同上。登記板存在，helper 說 `ok`、`planned` 說 `stay`
    - 期望值來源：AC 第 9 項與〈決策〉自我修復。gate 回 0，登記板被刪掉
    - 必須抓到的破綻：殘留的登記板讓之後的 gate 一直等
11. `compacting-timeout-releases`
    - 行為：`compacting` 逾時之後不再等它
    - 測試位置：同上。另一個 session 的 context 只有 100000，登記板上是 `compacting`，時間是 now-901
    - 期望值來源：AC 第 3 項。gate 不等它，直接切換
    - 必須抓到的破綻：逾時的 `compacting` 讓一輪永遠不結束
12. `postcompact-does-not-wait-self`
    - 行為：強制流程的 `PostCompact` 在自己的標記寫入前進入 gate (Review Focus 4)
    - 測試位置：同上，透過 entry 送 `PostCompact`，點名只有自己而且需要 compact
    - 期望值來源：〈決策〉自己不在自己的名單上。切換並送後續的鍵，不會卡住
    - 必須抓到的破綻：gate 等自己
13. `pick-switch-skips-in-round`
    - 行為：登記板存在時計畫流程的 `__pick_switch` 不切
    - 測試位置：`tests/smart-compact-planned.sh` 的 PostCompact 區。登記板存在，`planned` 說 `switch 3`，預設模式說 `ok`
    - 期望值來源：AC 第 4 項 (所有切換點都不切)。cswap 沒有 `switch 3`，PostCompact 照舊送「繼續」
    - 必須抓到的破綻：計畫流程繞過登記板直接切
14. `helper-not-under-lock`
    - 行為：helper 不在機器鎖底下呼叫
    - 測試位置：`tests/smart-compact-round.sh`。假 helper 每次被呼叫時用 `flock -n` 試著拿登記板的鎖，拿不到就記下來
    - 期望值來源：AC 第 10 項。跑完 1、3、8 之後沒有任何紀錄
    - 必須抓到的破綻：持鎖時呼叫 helper

- [ ] **Step 2: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/smart-compact-round.sh 2>&1 | grep -E "^FAIL"; bash tests/smart-compact-planned.sh 2>&1 | grep -E "^FAIL"'`
Expected: Task 2 的列失敗

- [ ] **Step 3: 實作**

照〈決策〉的 gate 步驟。`__gate` 的參數、回傳值與既有的註解所描述的行為都保留，註解補上登記板的部分。

- [ ] **Step 4: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS，既有的 gate 列不改預期

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/common-helpers.sh ansible/roles/claude_code/files/hooks/smart-compact-planned.sh tests/smart-compact-round.sh tests/smart-compact-planned.sh
git commit -m "feat(claude): 還有 session 要 compact 時 gate 不切帳號，一輪只切一次 (#66)"
```

## 執行紀錄

commit 範圍：9022aef..dcb9f80。做出來的東西與上面〈決策〉不同的地方，以做出來的為準：

- **登記板多了兩種內容**：
  - `gen <pid>-<亂數>-<EPOCHREALTIME>`：每一輪自己的世代值。刪除登記板一律用 `__round_clear_if <gen> <持有者>`，只刪自己看到的那一輪，避免舊的答案刪掉別人剛建立的一輪 (`started` 只有秒的精度，不夠分辨)
  - `session <sid> skipped <epoch>`：gate 沒帶 `defer` 時 (這個 session 現在無法進入強制 compact，例如輸入框有草稿)，把自己標成 `skipped`，已經是 `compacting`/`compacted` 時不改。`__round_waiting` 不等 `skipped`。強制流程發現自己的 compact 失敗時 (`compacting` 期間主 agent 又用了 tool) 也標成 `skipped`，不讓 `compacting` 擋住其他 session 900 秒
- **切換權的持有者是 gate 行程，不是 session**：`switching` 記的是 `<sid>:<pid>` (`__round_token`)，同一個 session 的兩個 gate (例如 subagent 的 PreToolUse 與 PostCompact) 不會都拿到切換權。比對「自己在不在名單上」、`skipped`、`compacting` 時仍然用 session 的部分
- **gate 的步驟 4、5 改成**：
  1. 算名單之前記下登記板的 `gen`，`__round_claim` 只在登記板還是同一個 `gen`、沒有別的行程拿著還沒逾時的切換權、也沒有別的 session 在 900 秒內標成 `compacting` 時才給切換權
  2. 拿到切換權之後**一律**重問 helper (〈決策〉原本只在登記板上有別人時才重問，兩位 reviewer 都重現出這樣會切兩次)
  3. 切換前 `__round_refresh` 在鎖底下續期，續期失敗 (切換權被接手，或有別的 session 新標了 `compacting`) 就放開切換權、回到迴圈，不切
  4. 切換成功後 `__round_clear_if` 刪掉登記板，不管這段時間有沒有別人新標 `compacting`
- **等待中的 gate 不每次都問 helper**：名單不空時 `__round_waiting` 每 `SMART_COMPACT_ROUND_POLL_SEC` (15) 秒算一次，但 helper 最多每 `SMART_COMPACT_ROUND_ASK_SEC` (120) 秒問一次，登記板消失或換了 `gen` 時立刻重問
- **租約**：`SMART_COMPACT_SWITCH_CLAIM_TTL_SEC` 是 120 秒 (〈決策〉寫的是沒有定值)，三個常數都讀 `${VAR:-預設值}`
- **`ok` 時一律問 `planned`**：登記板存在而 gate 問到 `ok` 時，不論登記板上有沒有別人都問 `planned`，`stay` 才刪
- **計畫流程的 `__pick_switch`**：登記板存在時不切 (同〈決策〉)。登記板不存在時用 `__round_begin_switch` 在鎖底下同時建立登記板並拿到切換權再切，切完 `__round_clear_if`，避免查完登記板到真的切換之間有別人開始一輪
- **單一 session 切換失敗的帳號留在登記板上**：gate 這次呼叫結束後 `failed` 仍在，下一次呼叫繼續排除它，直到登記板在 `ok` 加 `planned` 說 `stay` 時被清掉

### 裁決

- Ruling: 登記板上 `compacting` 的 session 不論點名結果都要等，直到 `compacted` 或 900 秒 — spec 第 87 行寫「不論上面的條件」，900 秒的上限讓死掉的 session 不會永遠擋住 — 代價：compact 到一半死掉的 session 讓這一輪最多慢 900 秒
- Ruling: `__round_start` 拿不到鎖或寫不進去時回 1，gate 當成沒有登記板，照 C2 之前的方式切換 — 建不起來的登記板不能讓 gate 空轉 — 代價：`/tmp` 壞掉時不做多 session 的等待
- Ruling: 三個常數讀 `${VAR:-預設值}`，讓測試可以縮短 — 與 `IC_TMP_BASE` 相同的接縫 — 代價：使用者環境裡 export 了同名變數會改變它們
- Ruling: `__round_claim` 在別的 session 剛標了 `compacting` 時也拒絕 — 關掉算完名單到拿切換權之間的窗口，只用登記板的資料 — 代價：沒有觀察到
- Ruling (取代「登記板上只有自己時不重問」的裁決): 拿到切換權之後一律重問 helper，`ok` 時一律問 `planned` — 兩位 reviewer 都發現跳過會切兩次 — 代價：每次切換多一次 helper 呼叫
- Ruling: gate 沒帶 `defer` 時把自己標成 `skipped`，`__round_waiting` 不等 `skipped` — 這種 session 現在無法 compact，對應 spec〈Out of Scope〉第 145 行的「輸入框有草稿就不參與」，等它會讓兩個這樣的 session 互等到 reset — 代價：那一刻輸入框有草稿的 session 這一輪不被等。`__hw_start` 暫時失敗 (鎖或寫入) 與計畫流程的 `to-compact` 也會標成 `skipped`，這時別的 session 可能在它的 PreCompact 之前切換，它的 compact 就跑在新帳號上，窗口很短
- Ruling: 單一 session 切換失敗的帳號留在登記板上 — AC 8：這一輪不再試，登記板不清 — 代價：之後的呼叫一直排除它，直到登記板在 `ok` 加 `planned` 說 `stay` 時清掉
- Ruling: 只剩一個候選帳號而且它切換失敗時，所有 session 暫停到目前帳號的窗口 reset，不替 `failed` 加逾時 — spec 第 117 行「這一輪不再試」、第 138 行「窗口 reset 時一輪結束」，加逾時會改變「這一輪不再試」的意思 — 代價：唯一的候選帳號確認失敗時，所有 session 停到 reset，手動解法是刪掉登記板檔案
- Ruling: 計畫流程在 `cswap switch` 期間被 SIGTERM 時，切換權留到 120 秒的租約結束 — 有上限，而從 trap 放開會跟被打斷的切換競爭 — 代價：這種情況下其他 session 的 gate 最多多停 120 秒
- Ruling: 切換成功後刪登記板時，不管這段時間有沒有別人新標 `compacting` — 帳號已經切了，沒有東西要等 — 代價：無
- Ruling: 最後一次鎖底下的檢查到 `cswap switch` 之間的窗口保留 — 要關掉得讓 PreCompact 在切換權有效時擋住，那是 C4 的範圍 — 代價：在那幾秒內開始的 compact 會跨過切換
- Ruling: 因為登記板換了 `gen` 而被拒絕的 claim 不 sleep 直接回到迴圈 — 下一圈在新登記板上重算名單，不是拿到切換權就是 sleep，只有登記板一直被換時才會空轉 — 代價：別的 session 連續換登記板時短暫佔 CPU
- Ruling: 等待中的 gate 最晚 120 秒才發現窗口 reset (`SMART_COMPACT_ROUND_ASK_SEC`)，與 C2 之前的間隔相同 — 代價：帳號恢復可用之後最多多停 2 分鐘
- Ruling: 不修「沒拿到切換權的退化路徑會用最多 120 秒前的答案切換」 — 那只發生在 `/tmp` 的 flock、mkdir 或寫入失敗時，行為本來就跟 C2 之前一樣不經過登記板 — 代價：`/tmp` 壞掉時可能用 2 分鐘前的 helper 答案切換
- Ruling: 部署後，還睡在舊版 gate 裡的行程不看登記板就切換，寫進 PR 的部署說明 (與「重開所有 session」並列) — 一次性的過渡

### 沒有修的 Minor

- `round-lock-blocks` 那一列在排程很慢時可能誤判通過 (不會誤判失敗)，鎖的行為另有其他列驗證 (`tests/smart-compact-round.sh`)
- `__round_start`/`__round_mark`/`__round_skip`/`__round_claim` 沒有把 `RB_*` 宣告成 local，gate 每一圈都重讀，沒有影響
- `__round_write` 在 `mktemp` 與 `mv` 之間被 SIGTERM 會留下暫存檔
- `signal-handler-unlocks-board-*` 這幾列檢查原始碼的行順序，沒有實際送訊號
- `__round_clear` 只有測試用到
