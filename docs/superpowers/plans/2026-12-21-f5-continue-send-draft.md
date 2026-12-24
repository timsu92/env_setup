# F5：compact 完送「繼續」改用同一套流程

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 強制流程打斷過 agent、compact 完框裡有輸入框草稿時照樣送「繼續」：暫存位被占用就用 F3 的 `__send_draft` (送出草稿、hook 擋下、打「繼續」)，暫存位空著就用 Ctrl+S 暫存再打「繼續」，草稿回到框裡、暫存草稿留在暫存位。

**Architecture:** 新增 `__forced_continue_draft <backend words...>` (強制流程)，只在 `PostCompact` 結束後的背景程序裡跑，因為 `PostCompact` hook 在跑時草稿的 `UserPromptSubmit` hook 不會開始 (spike 2026-12-21 第 5 條)。`PostCompact` 看到框是草稿時開背景程序 (`__forced_spawn_after continue`)，Ctrl+S 暫存的草稿回來之後 (`restore` 背景程序) 直接呼叫。nudge 的 `retype` 草稿檔不動 (F4)。

**Tech Stack:** bash、tmux、Docker (hook 全套、e2e)

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md (〈送「繼續」〉〈暫存位被占用時的新流程〉的適用條件)
**Ticket:** #135
**Base:** 7a162ea (`origin/feat/130-send-draft-tmux`)
**Spike:** docs/superpowers/spikes/2026-12-21-continue-recheck.md (2.1.353 重測，前提成立)

## Acceptance criteria (ticket 原文)

- [ ] e2e 情境：單行、`[Pasted text]`、圖片 × 暫存位有/無暫存草稿，「繼續」送給 model、輸入框草稿沒有送出且回到框裡、暫存草稿在暫存位
- [ ] 測試列：兩次 Enter 間隔很短時「繼續」不會搶到記號 (等記號被拿走才打)
- [ ] 測試列：「繼續」被擋下時不按 Ctrl+S
- [ ] `docs/smart-compact.md` 送「繼續」的段落改寫

## Global Constraints

- 送出流程只用 F3 的 `__send_draft <text> <backend words...>` (`SEND_DIR` 必填)，回傳碼 0 到 4 的意思見 F3 plan 的 Interfaces，不改它的七步
- 不能在 `PostCompact` 或 `UserPromptSubmit` hook 裡呼叫 `__send_draft`，只在 hook 結束後的背景程序裡
- 「繼續」是 `SMART_COMPACT_CONTINUE_TEXT`，只在 `interrupted=1` 時送 (現有規則)
- nudge 與 `retype` 草稿檔 (F4 #134 在改) 不動：`FORCED_draft_mode=retype` 時維持「繼續 not sent」
- 只在 Docker 跑測試，Claude Code 2.1.353；程式碼註解只寫現在的限制

## 決策

- Ruling: spec 不改，照寫實作 — 2.1.353 重測：忙著時兩個 hook 同時跑 (16 次有 4 次搶錯)，閒著時依序，F3 測到的是閒著的情況，兩者不衝突 — 錯了的代價：無 (等記號被拿走在兩種情況都正確)
- Ruling: 「繼續」改在 `PostCompact` 結束後的背景程序送 (框是草稿時)，沿用 `__forced_spawn_after`，新增 `how=continue`：先等 hook 結束 (同 `restore`) — spike 第 5 條：`PostCompact` 在跑時草稿的 hook 不開始，在 hook 裡送會等到逾時 — 錯了的代價：status 不受影響 (phase 已是 standby)，多一個背景程序
- Ruling: 暫存位空著 (沒有暫存提示) 時用 Ctrl+S 暫存草稿再打「繼續」(`__box_stash_send`)，送出被接受時 Claude Code 把草稿叫回框裡 — spec 適用條件「暫存位空著時照舊用 Ctrl+S」，〈送「繼續」〉說「用同一套步驟」 — 錯了的代價：只差在暫存位空著時多一種按法，兩條都有測試
- Ruling: Ctrl+S 路線送出後看框 `SMART_COMPACT_CONT_SETTLE_SEC` (2.5 秒)，草稿回來 (框是「繼續」以外的字、暫存提示消失) 就結束；最後 1 秒一直是「框剛好是『繼續』而暫存提示還在」才當成被擋下，按鍵前再看一次，用 Ctrl+E、Ctrl+U 清掉再 Ctrl+S 把草稿叫回；最後 1 秒一直是「框空、提示還在」(被接受卻沒叫回) 就按一次 Ctrl+S；其他情況不按鍵、note 說草稿在暫存位 (第 1 輪 I1、I3) — Enter 還沒被處理時框也是「繼續」加提示，太早清會刪掉隨後叫回的草稿；2.1.353 實測回合進行中草稿約 0.1 秒回來 (spike 第 7 條) — 錯了的代價：被擋下時多等到 2.5 秒；Claude Code 處理 Enter 慢過 2.5 秒時仍會誤判 (hook 慢的情況由下一條處理)
- Ruling: 送出流程暫停、背景程序重看框時，在 `standby` 把自己的 pid 寫進 `box_wait_pid` (`SEND_ON_PAUSE=__forced_cont_pause`)，`smart-compact status` 在 `standby` 而那個程序還活著時顯示「看不懂輸入框，「繼續」送不出去」(第 1 輪 I2，照 spec 故事 8) — `__phase_expired` 只在 `queued`/`stopping` 看 `box_wait_pid`，`standby` 寫了不影響逾時；檢查程序活著，背景程序被殺掉後這一列不會留著 — 錯了的代價：status 多一列
- Ruling: 對話框與看不懂的框 (含高草稿讀不到第一列) 每 `SMART_COMPACT_BOX_POLL_SEC` 重看，最多 `SMART_COMPACT_RESTORE_GIVEUP_SEC`，claude 結束或 phase 不再是 `standby` 就停；排隊的訊息與 `/` 開頭照舊不送、留 note (第 1 輪 M3) — 前兩種過一下就會好，後兩種要使用者動手 — 錯了的代價：背景程序多活一陣子
- Ruling: 送完後不比對草稿，只在 note 說明結果 — 送出流程的草稿由 Claude Code 原樣放回，Ctrl+S 路線的草稿在送出被接受時叫回，兩者都沒有程式打回的字 — 錯了的代價：草稿沒回來時只有 note
- Ruling: `restore` 背景程序比對完 (`same`、`differs`、`unreadable`) 框是草稿時一樣走 `__forced_continue_draft` — 這就是 Ctrl+S 暫存的流程 compact 完的典型情況 (草稿回來、暫存位空著) — 錯了的代價：無

- Ruling: `__send_draft` 第 6 步送的是一般文字 (不以 `/` 開頭) 時，框是空的而暫存提示還在不算完成 (第 1 輪發現) — 回合進行中排隊的一般文字要等自己的 hook 放行才把暫存草稿叫回框裡，太早放行的話草稿接在叫回的暫存草稿下面放回、暫存位空掉；`/compact` 不套用，因為沒有回合在跑時排在草稿的 hook 後面的 `/compact` 不叫回暫存草稿 (e2e `send-draft-turn-ends` 實測) — 錯了的代價：一般文字的叫回一直沒發生時要暫停到逾時
- Ruling: `__send_draft` 加選填的 `SEND_ALIVE` (每次看框與按鍵前檢查)，「繼續」傳 `__proc_claude_alive`；claude 結束時馬上放棄並刪掉記號、拿走的記號與放行檔 (第 1 輪 M6) — 不然背景程序空等 118 秒，留下的記號會擋下之後 (resume) 的第一則 prompt — 錯了的代價：無

- Ruling: Ctrl+S 路線判斷前，等 claude 在「繼續」的 Enter 之後 0.5 秒內開始的 `UserPromptSubmit` hook 都結束，再要框靜止 1 秒 (第 2 輪 N1)。hook 是 claude 的直接 `/bin/sh -c <指令>` 子程序、`<指令>` 等於下列來源裡某個 `UserPromptSubmit` 指令原文 (多行的指令照樣比對)：managed 的 `managed-settings.json` 與 `managed-settings.d/*.json`、使用者與專案的 `settings.json` 和 `settings.local.json`、claude 指令列的 `--settings <檔案或 JSON>`、已啟用的 plugin (settings 檔與 inline `--settings` 的 `enabledPlugins`) 和 claude 以 `--plugin-dir` 載入的 plugin 的 `hooks/hooks.json` 與 `plugin.json` 的 `hooks` (內嵌物件或路徑)；清單讀不到或解析失敗時退回任何 `/bin/sh -c` 子程序都算 (使用者裁決，第 2–4 輪補齊來源) — 回合進行中「繼續」的 hook 跑多久，框就停在「框空、提示還在」多久，任何 plugin 的 hook 慢過 2.5 秒都會被當成「被接受卻沒叫回」而提早按 Ctrl+S；2.1.353 實測 hook 照原文 (`${CLAUDE_PLUGIN_ROOT}` 不展開) 以 `/bin/sh -c` 跑，Bash 工具是 `/bin/bash -c`，比對指令原文就不會把 statusline、MCP server 或別的 session 的 hook 算進去 — 錯了的代價：清單讀不到時常駐的 `/bin/sh -c` 子程序會讓流程等到 `SMART_COMPACT_SEND_WAIT_SEC` 後不按鍵、note 說草稿在暫存位
- Ruling: 重看框期間，計畫流程的 `dirty` 每一圈跟上一圈看到的值比，只在變大時才算使用者送出了自己的 prompt，這時不送「繼續」(第 2 輪 N3、第 3 輪 F1、第 4 輪 N1) — 那一輪已經讓 agent 接著做，再送會多一則訊息；ledger 登記會讓 `dirty` 變小，那不是 prompt — 錯了的代價：別的原因讓 `dirty` 變大時少送一次「繼續」，留 note
- Ruling: ledger 降與 prompt 升落在同一次看框期間、淨值沒有增加時 (例如 5 降成 2 再升成 4) 仍看不出那則 prompt，不修 — 兩件事要落在同一個 `SMART_COMPACT_BOX_POLL_SEC` 間隔內，而且只在對話框或看不懂的框讓背景程序重看時才會發生 — 錯了的代價：多送一則「繼續」

## Review Focus

- **compact 剛結束、handback 已經開了新回合 (忙著)**：送出流程要等記號被拿走才打「繼續」。測試列 `cont-busy-waits-for-mark` (草稿的 hook 晚 0.5 秒才開始)
- **「繼續」被別的 hook 擋下**：送出流程不按 Ctrl+S、清掉「繼續」，草稿回來、暫存位不變 (`cont-send-blocked-no-ctrl-s`)；Ctrl+S 路線清掉「繼續」並叫回草稿 (`cont-stash-blocked`)
- **草稿以 `/` 開頭而暫存位被占用**：不按任何鍵 (`cont-slash-not-sent`)
- **使用者在背景程序開始前自己把框清空**：框是空的就照舊直接送「繼續」(`cont-empty-at-look`)
- **agent 沒有被打斷 (`interrupted=0`)**：不送「繼續」、不按任何鍵 (`cont-not-interrupted`)。claude 在等 hook 結束時就結束的情況沿用 `restore` 的檢查與既有的 `fol_claude` 列，測試裡無法不靠競爭重現，所以沒有另加

---

### Task 1: 強制流程在 compact 後替草稿送「繼續」

**Files:**
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh` (`__forced_after`、`__forced_after_draft`、`__forced_resume`、新函式 `__forced_continue_draft`)
- Modify: `tests/lib/cc-box.sh` (knob `hook-delay`：下一則送出的 prompt 的 hook 晚這麼多秒才開始；knob `hook-block`：送出的 prompt 跟檔案內容一樣時 hook 直接 block)
- Test: `tests/smart-compact-send-draft.sh` (新一節 `cont-*`)、`tests/smart-compact-draft-restore.sh` (`fol-continue-draft`)、`tests/smart-compact-forced.sh` (`pc-draft-*`)

**Interfaces:**
- Produces: `__forced_continue_draft <backend words...>`：在 hook 已結束的背景程序裡呼叫，`FORCED_was_interrupted=1`。用 `__box_look` 決定：`none` 送「繼續」、`stash` 用 `__box_stash_send`、`send` 用 `SEND_DIR="$SDIR" __send_draft`，其他留 note。stderr 一行結果
- `__forced_after continue <backend words...>`：等 `FORCED_HOOK_PID`/`FORCED_FLOW_PID` 結束 (最多 `SMART_COMPACT_RESTORE_GIVEUP_SEC`)、claude 還在，再呼叫上面那個

- [ ] **Step 1: 寫測試列** (`tests/smart-compact-send-draft.sh`，PostCompact、`phase=compacting interrupted=1`、cc_hook、`seq_set "switch 2"`，等 restore log 的 `restore follower done`)
  - `cont-send-idle`：暫存提示與 `my own stash`，閒著：框 `fix the bug`、暫存 `my own stash`、`sent=繼續`、keys 以 `<CR>` 開頭且有 `繼續`
  - `cont-send-busy`：同上，忙著
  - `cont-busy-waits-for-mark`：忙著、`hook-delay 0.5`：`sent=繼續`、框 `fix the bug`、備份裡是 `fix the bug` 不是 `繼續`
  - `cont-send-blocked-no-ctrl-s`：`hook-block 繼續`：「繼續」之後沒有 `C-s`、暫存 `my own stash`、框 `fix the bug`、`sent=`
  - `cont-stash`：沒有暫存提示：keys `C-s 繼續 <CR>`、框 `fix the bug`、暫存空、`sent=繼續`
  - `cont-stash-blocked`：沒有暫存提示、`hook-block 繼續`：框 `fix the bug`、暫存空、`sent=`
  - `cont-slash-not-sent`：暫存提示、框 `/clear now`：沒有按鍵，note `繼續 not sent`
  - `cont-empty-at-look`：PostCompact 時框是草稿、背景程序第一次看框前被清空 (on-capture)：keys `繼續 <CR>`
  - `cont-not-interrupted`：`interrupted=0`：沒有按鍵、沒有背景程序
  - `fol-continue-draft` 改成 cc_hook、期待 keys `C-s 繼續 <CR>`、框是草稿；`pc-draft-*` 改成 hook 本身不按鍵、restore log 有 `restore follower started`，等它結束
- [ ] **Step 2: Docker 跑這三個檔，確認新列失敗** (`WT=135 intw.sh`)
- [ ] **Step 3: 實作** `__forced_continue_draft`、`__forced_after continue`；`__forced_resume` 的 `draft` 與 `__forced_after_draft` 在 `interrupted=1`、`FORCED_draft_mode` 是空或 `stash` 時：在背景程序裡 (`FORCED_IN_FOLLOWER=1`) 直接呼叫，否則開背景程序
- [ ] **Step 4: Docker 跑 hook 全套，全部 PASS**
- [ ] **Step 5: Commit** `feat(claude): 繼續 goes out past a draft after the compact (#135)`

### Task 2: e2e

**Files:**
- Modify: `tests/roles/claude_code/smart-compact-e2e/scenarios.sh`

- [ ] **Step 1**：`_sd_check` 加上「繼續送給 model (request 裡有 `繼續`)、草稿仍在框裡」，等 `restore follower done` 與 idle 之後才看框；新情境 `continue-{single,paste,image}-nostash` (`_sd_setup busy d_x nostash`，`_sd_check nostash`)；`s_forced_draft` 的「no 繼續 into the draft」改成「繼續 送出、草稿沒送出」
- [ ] **Step 2**：在 base 的程式上跑，確認新斷言失敗 (「繼續」沒有送)
- [ ] **Step 3**：在 F5 的程式上跑 `send-draft-*`、`continue-*`、`forced-draft` 全部 PASS，最後跑整套
- [ ] **Step 4: Commit** `test(claude): e2e of 繼續 past a draft after the compact (#135)`

### Task 3: 文件

**Files:**
- Modify: `docs/smart-compact.md` (故事 2 步驟 8、〈compact 之後〉、〈由 prompt 或 handback 觸發時交給背景程序〉裡 F5 要重新確認的那句)

- [ ] **Step 1**：步驟 8 改寫成「框裡有草稿時 `PostCompact` 結束後由背景程序送：暫存位被占用用送出流程 (等記號被拿走才打「繼續」、框還是「繼續」不按 Ctrl+S)，空著用 Ctrl+S」，附 spike 2026-12-21 的結論；拿掉「(spec F 會改寫)」
- [ ] **Step 2: Commit** `docs(claude): 繼續 past a draft after the compact (#135)`

## 執行紀錄

- 開工前在 2.1.353 重測前提 (spike 第 1–6 條)，spec 不改；實作 `6b5873f`、e2e `7550971`、文件 `31d647d`
- 第 1 輪：Ctrl+S 路線看清三種結果再按鍵、要連續看到「繼續」加提示才清、standby 時寫 `box_wait_pid` 並在 status 顯示、`__send_draft` 加 `SEND_ALIVE`、一般文字的第 6 步等暫存草稿叫回、PostCompact 看不懂的框也交給背景程序 (`6b3759d`、`c1896da`、`313e31d`)
- 第 2 輪：Ctrl+S 路線等「繼續」的 `UserPromptSubmit` hook 結束再判斷 (比對 settings 與 plugin 的指令清單，讀不到時退回 `/bin/sh -c`)、結算加 date 上限、使用者自己送出 prompt 時停止、文件補 nothing more typed，再補 `--plugin-dir` 載入的 plugin (`8cb8824`、`3da06e1`、`6c85a92`)
- 第 3 輪：`dirty` 只在變大時算 prompt；清單補 `managed-settings.d`、`--settings`、`plugin.json` 的 `hooks`、多行指令；補沒有 jq、`--plugin-dir=` 絕對路徑、結算中 claude 結束的測試列 (`6ebf60a`)
- 第 4 輪：`dirty` 改成每一圈跟上一圈比；inline `--settings` 的 `enabledPlugins` 也算；`plugin.json` 三種外形各一列；spike 第 8 條補 dash 實測；knob 表加 `SMART_COMPACT_MANAGED_DIR` (`cd78465`)
