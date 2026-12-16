# E1：強制流程看不懂輸入框時等它，不直接切帳號 Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-16-smart-compact-cleanup-design.md` 〈行為修正〉第一條 (強制流程看不懂輸入框)

**Ticket:** #116

**Base:** `feat/115-smart-compact-cleanup` (666d4a7)

**Goal:** 強制流程啟動時輸入框是 `unsure`，不再直接切帳號，而是照常進入 `queued`、送停下指示，由背景程序等框看得懂之後才打 `/compact`。

## Acceptance criteria (逐字取自 #116)

- [ ] `unsure` 時不切帳號，phase 是 `queued`，停下指示照送，`/compact` 沒有打出
- [ ] 輸入框之後變得看得懂 (空框、草稿)，背景程序打出 `/compact` (有草稿先暫存)，之後照原本的流程 compact、切帳號、送「繼續」
- [ ] 背景程序不繼承 hook 的 stdout，hook 不等它；session 結束或流程被別人接手時背景程序結束
- [ ] 等待期間點名把這個 session 算成要等的，另一個 session compact 完不會切帳號
- [ ] 沒有 tmux/screen 的 session 行為不變
- [ ] hook 測試涵蓋上述各列，端到端測試加一個「輸入框看不懂後變得可讀」的情境 (Docker)
- [ ] `docs/smart-compact.md` 對應的段落更新

## 做法

1. 狀態檔加一個欄位 `box_wait_pid`：等輸入框的背景程序的 pid，0 是沒有。只在強制流程的 `queued`/`stopping` 有值
2. `__hw_start`：`__hw_draft_plan` 回 1 而 claude 還在 (也就是框看不懂) 時，照常持鎖寫入 `queued` (先把 `box_wait_pid` 寫成 hook 自己的 pid 佔位)，開背景程序之後再持鎖改成背景程序的 pid，然後照觸發的種類送停下指示 (prompt 照樣擋下並存起來)，不打 `/compact`
3. 背景程序 (`__hw_spawn_box_wait`，寫法同 `__hw_spawn_after`)：先等 hook 結束，之後每 `SMART_COMPACT_BOX_POLL_SEC` 秒看一次。狀態不再是自己的 (`box_wait_pid` 不是自己、phase 不是 `queued`/`stopping`) 或 claude 結束就離開。`__box_plan` 回 0 之後照 `__hw_start` 原本的步驟寫草稿檔、打 `/compact`，成功就把 `box_wait_pid` 清成 0，送不出去就照原本的規則還原 phase 並直接切帳號
4. 逾時規則 (`__forced_expired`，hook 與 statusline 共用)：`queued`/`stopping` 帶著 `box_wait_pid` 時，背景程序不在了才算逾時，`stopping` 的 120 秒在 `/compact` 打出去之前不算
5. 點名不用改：這個 session 沒有被標成 `skipped`，phase 是 `queued`，所以點名照樣列它，nudge 也不碰它

## 決策

- Ruling: 背景程序的 pid 記在新欄位 `box_wait_pid`，不借用 `pc_pid` 或 `inputbox_fail` — `pc_pid` 是 `smart-compact unhold` 要送 signal 的 `PostCompact` 程序，`inputbox_fail` 是計畫流程自己清的旗標，混用會讓兩邊的語意互相干擾，而 status 改版 (spec 的紅色「看不懂輸入框，無法送指令」) 也需要一個直接的依據 — 錯了的代價是狀態檔多一個欄位，改名或合併只是後續整理的工作
- Ruling: 背景程序在 hook 寫完狀態之後才開，pid 先用 hook 自己的 pid 佔位再改成背景程序的 — 背景程序要繼承 `__hw_start` 還原用的 `o_*`，必須在寫狀態之後 fork，而佔位讓這段空檔裡 phase 不會因為沒有 pid 而被當成沒在等，hook 被殺掉時佔位的 pid 不在，phase 自己逾時 — 錯了的代價是極短的空檔裡另一個事件看到佔位的 pid，只會晚一點逾時
- Ruling: 等框期間的 `Stop` 照常把 `queued` 改成 `stopping`，但逾時改看背景程序，`/compact` 打出去時 `stopping` 改回 `queued` (`phase_at` 重設) — `stopping` 的 120 秒量的是「已經排好的 `/compact` 一直沒開始」，等框時 `/compact` 還沒打，而 agent 已經停下時 `/compact` 會立刻執行 (`queued` 也認得 `PreCompact`)，回合還在跑時下一個 `Stop` 才進入 `stopping` — 錯了的代價是 `/compact` 打出去卻沒有執行時 phase 停在 `queued`，跟原本在閒著的 session 啟動時的情況相同
- Ruling: prompt 觸發而框看不懂時一律設 `stop_pending=1` — 看不懂框就分不出是不是有回合在跑，沒有回合時這個旗標在 `PreCompact` 被清掉不造成影響，有回合時不設的話 agent 會在快用完的帳號上一直跑 — 錯了的代價是沒有回合時這個旗標多留一陣子
- Ruling: 背景程序打 `/compact` 失敗 (框沒變空、Enter 沒送到) 時，照 `__hw_start` 的規則還原 phase，再呼叫不帶 `defer` 的 gate 直接切帳號 — 這跟 hook 裡原本的失敗處理一樣，只是改在背景程序裡做 — 錯了的代價是少見的失敗情況下多一次沒有 compact 的切換
- Ruling: 等框期間如果出現 `dialog` 或讀不完整的暫存草稿 (`__box_plan` 回 2)，背景程序繼續等 — 跟 hook 原本對這兩種情況的處理一樣，只是不再卡在 hook 裡 — 錯了的代價是等得比較久，但別人本來就在等它
- Ruling: hook 測試放在新檔 `tests/smart-compact-forced-unsure.sh`，用 `tests/lib/draft-hook.sh` 的輸入框模型，並在 `tests/lib/cc-box.sh` 加一個 `copy-mode` 開關 — 背景程序要靠會變的畫面來測，`smart-compact-forced.sh` 用的是固定畫面，而草稿測試的模型已經有這套 — 錯了的代價是測試多一個檔案

## Review Focus

- 背景程序有沒有持有 hook 的任何 fd (stdout、stderr、狀態檔的鎖)，hook 是否真的不等它
- `box_wait_pid` 在每個離開 `queued`/`stopping` 的路徑都被清掉 (`__hw_phase`、`__hw_write` 回到 `standby`、`__phase_set standby`、`__hw_start` 的還原)
- 逾時規則改動之後，statusline 的 `__phase_display` 與 hook 的 `__hw_expired` 是否一致
- 背景程序在「流程被接手」(使用者自己 `/compact`、`SessionStart`、逾時) 與「claude 結束」時都會離開，不會在別人的 phase 裡打字
- 送不出去時的還原條件 (phase 是 `queued` 或 `stopping`，而且 `box_wait_pid` 還是自己)
