# F14：計畫流程在 copy mode 時等，不再接手

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 計畫流程在 `stopped` 收到 `idle_prompt` 而 pane 停在 tmux 的 copy mode 時，不再當成看不懂的框接手 (回到 `standby` 並設 suppress)，改成等使用者：期間 `stopped` 不逾時，用 F12 的閒置偵測，使用者停手滿 `SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC` 後退出 copy mode，照常看框打 `/compact` (或「繼續」)。使用者自己退出時下一次看框就繼續，之後在框裡打字或送出 prompt 照現有規則處理。

**Architecture:** `idle_prompt` 的 hook 有 Claude Code 的 timeout (Notification 沒有註冊長 timeout，預設 60 秒)，而閒置時間是 120 秒，所以不能在 hook 裡等。hook 看框時設 `BOX_LEAVE_COPY_MODE=idle` 與 `BOX_COPY_MODE_DIR="$SDIR"`，框是 `unsure` 時用 `__box_copy_waiting` 分辨是不是使用者在 copy mode 裡：是就開一個背景程序 (跟強制流程的 follower 一樣：自己的 process group、忽略 SIGHUP、輸出寫進 session 目錄的 `smart-compact-restore.log`)，把它的 pid 記進 `box_wait_pid`，hook 結束。背景程序每 0.05 秒問一次 pane 還在不在 copy mode (只問狀態)，每 `SMART_COMPACT_BOX_POLL_SEC` 秒做一次完整的閒置判斷 (`__box_copy_waiting`)，copy mode 退出 (使用者自己，或閒置滿了它送的 cancel) 就做一次跟 hook 一樣的「問預算、看框、決定」。`__phase_expired` 讓 `planned:stopped` 在 `box_wait_pid` 活著時不逾時 (跟 `to-compact`、`continuing` 等框時一樣)。phase 不再是這個流程的 `stopped`、`box_wait_pid` 不是自己、或 claude 結束時背景程序放手。

**Tech Stack:** bash、tests/fakes/tmux、tests/smart-compact-planned.sh、smart-compact e2e (真 tmux + 真 Claude Code)

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md，以及 #130 的 2026-12-23 修訂留言〈tmux 的 copy mode：一律先等，使用者閒置才退出〉
**Ticket:** #150
**Base:** 23ad489

## Acceptance criteria (ticket 原文)

- [x] 測試列：copy mode 時不接手、不設 suppress；等的期間 `stopped` 不逾時；閒置滿後退出並送 `/compact`；使用者自己退出後在框裡打字照現有規則進 `paused`
- [x] e2e：計畫流程在 `stopped` 遇到 copy mode，持續捲動時一直等，停下滿閒置時間後 compact
- [x] 文件故事 4 與〈tmux 的 copy mode〉一節改寫，Docker hook 全套與 e2e 通過

## Global Constraints

- 測試只在 Docker 裡跑，全套 hook 測試與 e2e 包在 `flock /tmp/claude-1000/s/601234057246/scratchpad/heavy-docker.lock` 裡，平行度最多 `-j 4`
- 不減少既有測試覆蓋，文件與測試的 email 只用 example.com
- 計畫流程每個看框的地方都等 copy mode (修正第 1 輪 controller 裁決：spec 修訂寫的是計畫流程所有看框的地方，ticket 只列 `stopped` 是漏寫)

## 決策

- Ruling: 等待交給背景程序，hook 不在裡面等 — Notification hook 沒有註冊 timeout，Claude Code 的預設是 600 秒 (修正第 1 輪更正：原本寫 60 秒是錯的，查 https://code.claude.com/docs/en/hooks#timeouts)，而使用者一直在操作時等待沒有上限，超過就被 Claude Code 取消 — 錯了的代價：無 (背景程序的做法跟強制流程的 follower 相同，已在 e2e 驗過)
- Ruling: `box_wait_pid` 記背景程序，`__phase_expired` 在它活著時不讓 `stopped` 逾時 — spec 寫明「計畫流程等的期間 `stopped` 不逾時」，沿用 `to-compact`/`continuing` 等框的同一個欄位，statusline 的 ` · waiting for a readable input box` 與 `smart-compact status` 不必另加欄位 — 錯了的代價：背景程序被 SIGKILL 時 `stopped` 照 `phase_at` 立刻逾時回到 `standby` 並設 suppress (跟以前接手一樣)
- Ruling: 只有 `pane_mode` 是 copy-mode 或 view-mode 才等 (`__box_copy_waiting` 回 0)，clock-mode 這類照舊當成看不懂而接手 — F12 已經規定只有這兩種算「有人在讀畫面」，其他 mode 退出也不一定成功 — 錯了的代價：無
- Ruling: 背景程序在 copy mode 退出後重新問一次 helper 算預算再看框 — 等待可能長達數分鐘，預算 (要 compact 還是直接送「繼續」) 可能已經變了；hook 裡原本的順序 (先問 helper、最後看框、看框與送鍵之間沒有慢的步驟) 不變 — 錯了的代價：多一次 helper 呼叫
- Ruling: 背景程序把 phase 寫成 `to-compact`/`continuing` 的同一次寫入把 `box_wait_pid` 清回 0 (如果還是自己)，結束時不論原因也清掉自己的 — 留著的話 `to-compact` 會被當成在等框而不逾時，statusline 也一直顯示在等框 — 錯了的代價：無
- Ruling: 背景程序開不起來或 `box_wait_pid` 寫不進去 (已經有別的活著的等框程序、狀態檔寫不進去) 時，殺掉它並照舊接手 (回到 `standby` 並設 suppress、`inputbox_fail=1`) — 沒有人等就沒有人會打 `/compact`，留在 `stopped` 只會等到逾時；已經有活著的等框程序時 (同一個 `stopped` 收到第二個 `idle_prompt`) 不接手，讓它繼續等 — 錯了的代價：極少數 (狀態檔寫不進去) 時 copy mode 照舊被當成接手
- Ruling: `smart-compact status` 在 `stopped` 等 copy mode 時顯示黃色「輸入框在 tmux 的 copy mode，等使用者離開才接著做」— F12 在 `standby`/`armed` 已經用這一句，`stopped` 加進同一條，不另寫一句 — 錯了的代價：無
- Ruling: `SMART_COMPACT_BOX_POLL_SEC` 從 `hooks/smart-compact-forced.sh` 搬到 `smart-compact-input-field.sh` — 兩個流程都用，文件〈調整行為的常數…〉規定共用的常數放在共用的檔案 — 錯了的代價：無

## Review Focus

- **使用者在 copy mode 時不接手**：`idle_prompt` 看到 copy mode 不寫 suppress、不改 phase，`box_wait_pid` 記著背景程序；只有 copy-mode/view-mode 走這條，其他 `unsure` 照舊接手
- **`stopped` 不逾時的範圍**：只在 `box_wait_pid` 活著時，背景程序結束 (任何原因) 後恢復照 `phase_at` 逾時；背景程序寫入 `to-compact` 時清掉自己的 `box_wait_pid`
- **背景程序放手的條件**：phase 不再是這個流程的 `stopped`、`box_wait_pid` 不是自己、claude 結束；使用者送出 prompt (進 `paused`)、agent 又開始工作 (`armed`)、`/smart-compact-skip` 都讓它不送鍵
- **退出 copy mode 之後的判斷**：跟 hook 走同一段程式 (框 empty/placeholder 送、draft/queued 進 `paused`、其他接手)，送鍵前的鎖與逾時再確認沒變
- **背景程序的生命週期**：自己的 process group、忽略 SIGHUP、不持有 hook 的 stdout，hook 立刻結束；測試會殺掉所有留下的程序

## Tasks

### Task 1：計畫流程在 `stopped` 看到 copy mode 時開背景程序等

**Files:** `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh`、`ansible/roles/claude_code/files/common-helpers.sh` (`__phase_expired`)、`ansible/roles/claude_code/files/smart-compact-input-field.sh` (`SMART_COMPACT_BOX_POLL_SEC`)、`ansible/roles/claude_code/files/hooks/smart-compact-forced.sh`、`tests/smart-compact-planned.sh`

- [x] 紅：`planned-copy-mode-*` 改成新行為：`idle empty "2 1 1"` 之後沒送鍵、phase 仍是 `stopped`、`suppress=0`、`inputbox_fail` 不變、`box_wait_pid` 是活著的程序
- [x] 紅：等的期間 `stopped` 不逾時 (`phase_at` 改成很久以前，另一個事件的 `__ttl_step` 不讓它回到 `standby`)；背景程序死掉之後照常逾時
- [x] 紅：閒置時間調短 (`SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=1`、`SMART_COMPACT_BOX_POLL_SEC=0.2`)，fake tmux 的 `-X cancel` 讓 pane 離開 mode，背景程序送 `/compact`，phase 變成 `to-compact`，`box_wait_pid=0`
- [x] 紅：使用者自己退出 (cursor 檔改成 `2 1 0`)、框裡是輸入框草稿：背景程序讓流程進 `paused`，不送鍵
- [x] 紅：使用者送出 prompt (phase 變成 `paused`) 之後背景程序不送鍵、放手
- [x] 紅：clock-mode 照舊接手
- [x] 綠：實作
- [x] commit `feat(claude): the planned flow waits for copy mode in stopped (#150)`

### Task 2：`smart-compact status` 在 `stopped` 等 copy mode 時的說明

**Files:** `ansible/roles/claude_code/files/smart-compact`、對應的測試 (`tests/smart-compact-sessions.sh` 或 status 的測試檔)

- [x] 紅：`stopped`、`box_wait_pid` 活著、pane 在 copy mode → 黃色「…等使用者離開才接著做」
- [x] 綠、commit

### Task 3：e2e

**Files:** `tests/roles/claude_code/smart-compact-e2e/scenarios.sh`

- [x] 情境 `planned_copy_mode`：狀態設成計畫流程的 `stopped`，`messageIdleNotifThresholdMs=5000` (stopped 的逾時 25 秒)、閒置時間 6 秒；進 copy mode、等 `idle_prompt`，使用者每 2 秒動一次游標持續超過 25 秒：仍在 copy mode、沒有 compact、phase 仍是 `stopped`；停手後不早於 6 秒退出 copy mode 並 compact
- [x] commit `test(claude): e2e of the planned flow waiting for copy mode (#150)`

### Task 4：文件

**Files:** `docs/smart-compact.md`

- [x] 故事 4 的〈`stopped` 時框裡有輸入框草稿〉改寫，〈hook 靠打字…〉的 copy mode 段落改寫計畫流程那一句，常數表的 `SMART_COMPACT_BOX_POLL_SEC` 位置與意義
- [x] commit `docs(claude): the planned flow waits for copy mode (#150)`

### Task 5：merge `feat/130-send-draft-tmux`、全套 hook 測試與 e2e

## 修正第 1 輪

controller 裁決 (計畫流程所有看框的地方) 與第一版審查 (`fix2.md`：Codex 1 條 P2、re-review 3 條 Minor)。

### 盤點：計畫流程看框的地方

- `stopped` 的 `idle_prompt` (第一版已改)
- `PostCompact` 送「繼續」前的兩次看框 (`waiting` 與 `continuing`)：本輪改成等
- `/compact` 與「繼續」打進框之後、按 Enter 之前 (`__mux_send` 的 `BOX_BEFORE_CR`)：這時才進 copy mode 時 Enter 會被 copy mode 吃掉 (`capture-pane` 截的是底下的畫面，所以程式以為框裡有字就按 Enter)，本輪改成等
- 指令後面多打的文字打回框裡 (`__type_back`)：看到 copy mode 不接手，只是把文字存進 `smart-compact-typeback` 不打回去，跟框裡有輸入框草稿時一樣。不改，理由見下面的 Ruling

### 決策

- Ruling: `PostCompact` 看到 copy mode 時先把 phase 改成 `continuing`，再交給背景程序等，hook 結束 — `PostCompact` 的 hook 在跑時 Claude Code 停在 hook 裡，使用者什麼都送不出去；用 `continuing` 是因為它已經有「等框時不逾時」與「使用者說話就接手」的規則，等的期間使用者送出 prompt 就照〈`continuing` 時說話〉接手，不必新增 phase — 錯了的代價：等的期間 statusline 第三行顯示 `[continuing]`，實際上「繼續」還沒打
- Ruling: 背景程序送「繼續」前把 `phase_at` 重設成那一刻 — 等的期間可能已經超過 `continuing` 的 120 秒，清掉 `box_wait_pid` 的同時不重設就會立刻逾時 — 錯了的代價：無
- Ruling: Enter 前看到 copy mode 時在原地等 (hook 或背景程序裡)，期間 `box_wait_pid` 記著自己 (修正第 2 輪由 controller 推翻：改交給背景程序，見下面)
- Ruling: `__type_back` 不改 — 它看到 copy mode 不會接手或改變流程，只是不把文字打回框裡、存進檔案並在 stderr 說明，而它只在指令送出後的幾秒內看框，使用者那時正在用輸入框 — 錯了的代價：送出指令後立刻進 copy mode 的人要自己從 `smart-compact-typeback` 拿回文字
- Ruling (fix2 #1): 背景程序每次重新判斷前清掉 `CUR`/`CUR_ASKED` — 計畫流程只有這一個查詢快取 (`acc` 每次都重問)，接手時算 suppress 窗口的 `__takeover_window` 也讀它 — 錯了的代價：無
- Ruling (fix2 #2): `__phase_set` 離開 `stopped` 或 `continuing` 時清掉 `box_wait_pid`，背景程序另外記下開始等時的 `phase_at`，送鍵、`paused`、接手之前在鎖底下比對 phase、`phase_at` 與 `box_wait_pid` — 只靠背景程序自己清會留下舊的 pid，讓別的等待記不進來，也讓舊背景程序替新的一次 `stopped` 打 `/compact`；放在 `__phase_set` 是因為離開這兩個 phase 的寫入散在很多地方 (說話、工具、逾時、強制流程)，強制流程啟動時本來就會自己設 — 錯了的代價：無
- Ruling (fix2 #4): 背景程序裡的 tmux 呼叫 10 秒、helper 呼叫 60 秒沒回應就結束 (SIGTERM 給自己，清掉自己的 `box_wait_pid`) — 使用者一直操作時繼續等是 F12 的既定行為，不加總上限，但卡住的 tmux 或 helper 會讓 phase 永遠不逾時；helper 平常要問 cswap，給它比較長的時間 — 錯了的代價：helper 偶爾慢過 60 秒時這次等待結束，phase 照常逾時 (跟以前接手的結果相同)

## 修正第 2 輪

第 1 輪審查 (`fix3.md`：Codex 2 條 P1、re-review 1 條 Important、2 條 Minor)。

- Ruling (fix3 #1): 背景程序的 SIGTERM 處理函式先 `__unlock` 再處理 — 它是在背景程序自己的程序裡跑的，持有的鎖就是 `__LOCK_FD`，先放掉再拿一次就不會等自己；另一個做法 (持鎖時不送 SIGTERM、讓呼叫端照常結束) 要讓每個持鎖的呼叫端都檢查逾時，漏一個就又卡死 — 錯了的代價：無 (`__unlock` 沒持鎖時什麼都不做)
- Ruling (fix3 #2): copy mode 結束後按 Enter 之前重新確認流程 (phase、`phase_at`、`box_wait_pid`)、框讀得懂、框裡正好是打的那段文字；流程已經不是這一次的而框裡只有那段文字時用 Ctrl+E Ctrl+U 清掉，框的字變了照輸入框草稿接手 (不設 `inputbox_fail`)，看不懂照看不懂的框接手 — 等待可能長達數分鐘，Enter 可能送出使用者的字或選中對話框選項；清掉留下的 `/compact` 是為了使用者之後一按 Enter 不會把它送出 — 錯了的代價：框只有一行時 Ctrl+E Ctrl+U 清掉的就是那段文字，框的字變了就不清，所以不會清掉使用者的字
- Ruling (fix3 #3，controller 裁決): Enter 前的等待交給背景程序 (已經在背景程序裡就自己等)，hook 不在裡面等 — 比照 F12 強制流程，`PostCompact` 與 `idle_prompt` 的 hook 都不占著，等待也沒有 600 秒的上限 — 錯了的代價：無
- Ruling (fix3 #4): hook 結束自己開的背景程序時改送 SIGUSR1 (背景程序安靜結束)，原因由 hook 寫進 `smart-compact-restore.log` — SIGTERM 會被背景程序當成呼叫卡住 — 錯了的代價：無

## 修正第 3 輪

第 2 輪審查 (`fix4.md`：Codex 2 條 P1、1 條 P2，re-review 1 條 Important、2 條 Minor)。

- Ruling (fix4 #1): 按 Enter 前最後一次看框 (copy mode、框的狀態、框裡的字) 移到狀態鎖內，看完馬上按 — 鎖外看完再等鎖時，使用者改的字或跳出的對話框看不到 — 錯了的代價：無 (鎖內多幾次 tmux 呼叫，卡住時處理函式會先放鎖)
- Ruling (fix4 #2): 比對與清框都用 `__mux_box_read` 的溢出與貼上欄位，框沒有整個看得到就不算相同 (不按 Enter、照看不懂接手，清框那邊不清) — 看得到的列跟打的字一樣，不代表看不到的列也是 — 錯了的代價：框太高時不按 Enter 而接手 (`/compact` 不會高到超出框)
- Ruling (fix4 #3): 清框照 `__send_clear_text` 的做法 (Ctrl+E Ctrl+U、重看、剩下的是原文開頭才繼續、最多 20 次)，每次按鍵在鎖內確認沒有別的流程在打字或等框、框整個看得到，第一次按之前框裡正好是原文；copy mode 最多等 600 秒，輪詢間隔 `SMART_COMPACT_SEND_POLL_SEC` — `__send_clear_text` 綁著送出草稿的狀態 (`SEND_*`、hook 的記號) 不能直接呼叫，所以照它的規則另寫一份；上限沿用 F12 的 `SMART_COMPACT_SEND_COPY_MODE_MAX_SEC` — 錯了的代價：超過 600 秒時 `/compact` 留在框裡，log 寫明
- Ruling (fix4 #3): 流程在背景程序登記前就換手時，CR 用的背景程序不結束，只清框；hook 的 log 寫明原因 — 結束它就沒有人清框 — 錯了的代價：無

## 修正第 4 輪

第 3 輪審查 (`fix5.md`：Codex 1 條 P2、re-review 4 條 Minor)。清框維持兩份 (controller 接受)。

- Ruling (fix5 #1): Enter 前的最後一次確認讀到看不懂的框時再問一次 mode，是 copy mode 就繼續等 — 先問 mode、再讀框的兩次查詢之間使用者又進 copy mode 時，框讀成看不懂，接手會讓打好的字留在框裡 — 錯了的代價：無
- Ruling (fix5 #2、#3): 清框讀框時照 `__send_look` 設 `BOX_QUEUED_OK=1`，placeholder 而列裡有字時照有字的框比對 — 排隊的訊息不影響框，而游標在單列文字開頭時 Claude Code 的框讀成 placeholder，跟 F13 學到的一樣，placeholder 不代表框是空的；不是原文開頭的 placeholder (Claude Code 的建議) 照空框結束 — 錯了的代價：無
- Ruling (fix5 #4、#5): 清到一半停手、copy mode 超過 600 秒時，restore log 寫出框裡可能留著的字與按 Enter 的後果 — 使用者要知道框裡那段字是什麼、要不要清 — 錯了的代價：無

## 修正第 5 輪

第 4 輪審查 (Codex P2、P3，re-review 1 條 Minor)。

- Ruling: 清框時先檢查框整個看得到，再判斷框是不是空的 — 看得到的那列是灰字建議，不代表看不到的列也是空的 — 錯了的代價：無
- Ruling: 按過鍵之後讀到的 placeholder 跟按鍵前的文字一樣，就當框已經空了 — 灰字建議剛好是「繼續」或原文開頭時，Ctrl+U 不會改變它，再按只會重複到 20 次，log 也會誤寫成清不掉 — 錯了的代價：Ctrl+U 沒有作用、而那段字剛好讀成 placeholder 時，它會被記成已清除而留在框裡
- Ruling: 清到一半停手的 log 也寫出按 Enter 會送出框裡目前的內容 — 跟 600 秒那條一致 — 錯了的代價：無

## merge F13 (#149) 之後

- Ruling: 進入 `stopped` 時也清掉 `box_wait_pid` (`__phase_set`)，而不是另記擁有者欄位 — F13 的 nudge 暫存背景程序在 `armed` 記下自己，它本來就只在自己的 phase (`phase` 與 `phase_at`) 還在時才重新記，phase 變了它也不會再當成自己的；用 phase 判斷不必在狀態檔加新欄位，statusline 與 `smart-compact status` 都不用改 — 錯了的代價：nudge 的暫存背景程序在 `stopped` 還在等 copy mode 時，`smart-compact status` 不再顯示它在等框；它與計畫流程的背景程序在 copy mode 結束後各自照自己的規則看框
- Ruling: 刪掉 `BOX_LEAVE_COPY_MODE=1` (立刻退出) 分支與只測它的四列 (`box-tmux-copy-mode-left`、`box-tmux-not-in-mode-no-cancel`、`box-tmux-stuck-mode`、`box-tmux-mode-still`) — F13 之後沒有呼叫者；退不出的 mode 與疊著的 mode 由閒置路徑的 `copy-idle-stuck`、`copy-idle-mode-under` 涵蓋 — 錯了的代價：無

## merge F13 後的審查修正

- Ruling: nudge 的寄件程序還活著時 (`__round_nudge_sending`)，計畫流程看框一律回 `copy`，交給背景程序等，背景程序在寄件程序結束前不看框、不打字 — 兩邊在 copy mode 退出後同時醒來會 compact 兩次，或把寄件程序打到一半的字當成草稿而進 `paused`；沿用 copy mode 的等待路徑，不另開一種背景程序 — 錯了的代價：寄件程序在等的期間，`smart-compact status` 照 copy mode 的說法顯示「等使用者離開」
- Ruling: 背景程序呼叫 tmux 與 helper 的 `timeout` 加上 `-k SMART_COMPACT_FOLLOWER_KILL_SEC` (預設 2 秒)，退出碼 137 跟 124 一樣當成沒回應 — 不理 SIGTERM 的程序會讓背景程序一直卡著，鎖放不開 — 錯了的代價：無
- Ruling: 強制流程的 restore 背景程序等完 copy mode 之後再確認 phase 還是自己的 (`__forced_own_phase`)，包括「剛退出」那條 — 退出的那一刻新的流程可能已經開始，空框上的 Ctrl+S 會打進新流程的框 — 錯了的代價：無
