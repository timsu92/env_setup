# F14：計畫流程在 copy mode 時等，不再接手

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 計畫流程在 `stopped` 收到 `idle_prompt` 而 pane 停在 tmux 的 copy mode 時，不再當成看不懂的框接手 (回到 `standby` 並設 suppress)，改成等使用者：期間 `stopped` 不逾時，用 F12 的閒置偵測，使用者停手滿 `SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC` 後退出 copy mode，照常看框打 `/compact` (或「繼續」)。使用者自己退出時下一次看框就繼續，之後在框裡打字或送出 prompt 照現有規則處理。

**Architecture:** `idle_prompt` 的 hook 有 Claude Code 的 timeout (Notification 沒有註冊長 timeout，預設 60 秒)，而閒置時間是 120 秒，所以不能在 hook 裡等。hook 看框時設 `BOX_LEAVE_COPY_MODE=idle` 與 `BOX_COPY_MODE_DIR="$SDIR"`，框是 `unsure` 時用 `__box_copy_waiting` 分辨是不是使用者在 copy mode 裡：是就開一個背景程序 (跟強制流程的 follower 一樣：自己的 process group、忽略 SIGHUP、輸出寫進 session 目錄的 `smart-compact-restore.log`)，把它的 pid 記進 `box_wait_pid`，hook 結束。背景程序每 0.05 秒問一次 pane 還在不在 copy mode (只問狀態)，每 `SMART_COMPACT_BOX_POLL_SEC` 秒做一次完整的閒置判斷 (`__box_copy_waiting`)，copy mode 退出 (使用者自己，或閒置滿了它送的 cancel) 就做一次跟 hook 一樣的「問預算、看框、決定」。`__phase_expired` 讓 `planned:stopped` 在 `box_wait_pid` 活著時不逾時 (跟 `to-compact`、`continuing` 等框時一樣)。phase 不再是這個流程的 `stopped`、`box_wait_pid` 不是自己、或 claude 結束時背景程序放手。

**Tech Stack:** bash、tests/fakes/tmux、tests/smart-compact-planned.sh、smart-compact e2e (真 tmux + 真 Claude Code)

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md，以及 #130 的 2026-12-23 修訂留言〈tmux 的 copy mode：一律先等，使用者閒置才退出〉
**Ticket:** #150
**Base:** 23ad489

## Acceptance criteria (ticket 原文)

- [ ] 測試列：copy mode 時不接手、不設 suppress；等的期間 `stopped` 不逾時；閒置滿後退出並送 `/compact`；使用者自己退出後在框裡打字照現有規則進 `paused`
- [ ] e2e：計畫流程在 `stopped` 遇到 copy mode，持續捲動時一直等，停下滿閒置時間後 compact
- [ ] 文件故事 4 與〈tmux 的 copy mode〉一節改寫，Docker hook 全套與 e2e 通過

## Global Constraints

- 測試只在 Docker 裡跑，全套 hook 測試與 e2e 包在 `flock /tmp/claude-1000/s/601234057246/scratchpad/heavy-docker.lock` 裡，平行度最多 `-j 4`
- 不減少既有測試覆蓋，文件與測試的 email 只用 example.com
- 只改計畫流程的 `stopped` 看框。`PostCompact` 送「繼續」前的看框 (`waiting`/`continuing`) 不在這張 ticket 的範圍 (ticket 與 spec 只寫 `stopped`)，照舊 `unsure` 接手

## 決策

- Ruling: 等待交給背景程序，hook 不在裡面等 — Notification hook 沒有註冊長 timeout (預設 60 秒)，閒置時間是 120 秒，在 hook 裡等會被 Claude Code 殺掉 — 錯了的代價：無 (背景程序的做法跟強制流程的 follower 相同，已在 e2e 驗過)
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

- [ ] 紅：`planned-copy-mode-*` 改成新行為：`idle empty "2 1 1"` 之後沒送鍵、phase 仍是 `stopped`、`suppress=0`、`inputbox_fail` 不變、`box_wait_pid` 是活著的程序
- [ ] 紅：等的期間 `stopped` 不逾時 (`phase_at` 改成很久以前，另一個事件的 `__ttl_step` 不讓它回到 `standby`)；背景程序死掉之後照常逾時
- [ ] 紅：閒置時間調短 (`SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC=1`、`SMART_COMPACT_BOX_POLL_SEC=0.2`)，fake tmux 的 `-X cancel` 讓 pane 離開 mode，背景程序送 `/compact`，phase 變成 `to-compact`，`box_wait_pid=0`
- [ ] 紅：使用者自己退出 (cursor 檔改成 `2 1 0`)、框裡是輸入框草稿：背景程序讓流程進 `paused`，不送鍵
- [ ] 紅：使用者送出 prompt (phase 變成 `paused`) 之後背景程序不送鍵、放手
- [ ] 紅：clock-mode 照舊接手
- [ ] 綠：實作
- [ ] commit `feat(claude): the planned flow waits for copy mode in stopped (#150)`

### Task 2：`smart-compact status` 在 `stopped` 等 copy mode 時的說明

**Files:** `ansible/roles/claude_code/files/smart-compact`、對應的測試 (`tests/smart-compact-sessions.sh` 或 status 的測試檔)

- [ ] 紅：`stopped`、`box_wait_pid` 活著、pane 在 copy mode → 黃色「…等使用者離開才接著做」
- [ ] 綠、commit

### Task 3：e2e

**Files:** `tests/roles/claude_code/smart-compact-e2e/scenarios.sh`

- [ ] 情境 `planned_copy_mode`：狀態設成計畫流程的 `stopped`，`messageIdleNotifThresholdMs=5000` (stopped 的逾時 25 秒)、閒置時間 6 秒；進 copy mode、等 `idle_prompt`，使用者每 2 秒動一次游標持續超過 25 秒：仍在 copy mode、沒有 compact、phase 仍是 `stopped`；停手後不早於 6 秒退出 copy mode 並 compact
- [ ] commit `test(claude): e2e of the planned flow waiting for copy mode (#150)`

### Task 4：文件

**Files:** `docs/smart-compact.md`

- [ ] 故事 4 的〈`stopped` 時框裡有輸入框草稿〉改寫，〈hook 靠打字…〉的 copy mode 段落改寫計畫流程那一句，常數表的 `SMART_COMPACT_BOX_POLL_SEC` 位置與意義
- [ ] commit `docs(claude): the planned flow waits for copy mode (#150)`

### Task 5：merge `feat/130-send-draft-tmux`、全套 hook 測試與 e2e
