# E5：強制流程自己的 waiting 收到 prompt 時保存並 block Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-16-smart-compact-cleanup-design.md` 〈行為修正〉的「強制流程自己的 `waiting` 收到 prompt」

**Ticket:** #120

**Base:** `feat/115-smart-compact-cleanup` (0a8762c，已包含 E1 到 E4)

**Goal:** 強制流程自己的 compact 結束後，`PostCompact` 在 `waiting` 等帳號或等這一輪結束時，使用者送出的 prompt 照 `held=1` 的做法存進 `smart-compact-prompt` 並 block，不再跑 gate。等待結束時 `PostCompact` 照被擋下的 prompt 的規則送回 (框裡跟原文相同才按 Enter)，而且這次不送「繼續」。`held=1` 的行為不變。

## Acceptance criteria (逐字取自 #120)

- [ ] 強制流程 `waiting` 時的 prompt 被 block、保存，等待結束後送回 (框是空的時才送，照現有的比對規則)
- [ ] 這種情況不送「繼續」
- [ ] `held=1` 的既有行為不變
- [ ] hook 測試涵蓋；`docs/smart-compact.md` 更新

## 做法

1. **`waiting` 的 prompt 一律保存並 block** (`fix`，先寫測試)：`__on_prompt` 在強制流程的 `waiting` 遇到使用者的 prompt (不是 handback) 時都呼叫 `__forced_hold_prompt`，不再只限 `held=1`。`__forced_hold_prompt` 在狀態鎖底下只確認 phase 還是 `waiting`，存 prompt 與 entry 的 pid，並把 `interrupted` 改成 0 (使用者的 prompt 取代「繼續」)，然後輸出 block
2. **`PostCompact` 在回到 `standby` 的同一個鎖裡讀 prompt** (`fix`，先寫測試)：`__on_post_compact` 原本在鎖外讀 `smart-compact-prompt`，之後才拿鎖回到 `standby` (這一步刪掉那個檔)，中間被 block 的 prompt 會不見。改成跟 `__forced_hold_foreign` 一樣在同一個鎖裡讀 prompt、`smart-compact-prompt-hook` 與草稿檔，放鎖之後先 `__forced_prompt_hook_wait` (等擋下 prompt 的 hook 結束，等不到就不送 prompt)，再 `__forced_resume`
3. **文件**：`docs/smart-compact.md` 故事 2 步驟 8、故事 4〈強制切換期間的 prompt 在 compact 前照常送出，在等待時被擋下保存，等待結束後送回〉(原本的標題是〈強制切換放行使用者的 prompt，但流程照樣進行〉) 的「自己的 `waiting` 時說話」、故事 14〈使用者對被擋住的 session 說話〉的「強制流程自己的 compact」與 `interrupted` 欄位說明。只寫現況

`common-helpers.sh` 不加函式，所以 `smart-compact-common.sh` 檢查舊版 lib 的那行不用改。

## 決策

- Ruling: 強制流程的 `waiting` 不分 `held` 都保存並 block 使用者的 prompt，handback 照舊跑 gate — spec 說「照 #106 對 `held=1` 的做法」，兩種 `waiting` 都是 `PostCompact` 在等、之後由它送鍵，handback 不是使用者說話，`held=1` 時也不擋 — 錯了的代價是使用者在自己的 `waiting` 期間想讓 agent 在舊帳號立刻回應時要等這次等待結束 (帳號用完時本來就要等)
- Ruling: 保存 prompt 時把 `interrupted` 改成 0，所以之後不論 prompt 有沒有送回都不送「繼續」 — AC 說「這種情況不送『繼續』」，而 prompt 沒有送回的情況 (使用者清空了框、改了內容、框上有排隊的訊息、擋下它的 hook 一直沒結束) 若改送「繼續」，就違反使用者剛做的決定，也就是 spec 要修的「多送一次『繼續』」。寫在狀態檔裡，`PostCompact` 回到 `standby` 時讀到的就是它，不用多一個欄位 — 錯了的代價是使用者清空框想讓 agent 自己接著做時，agent 停著等下一句話
- Ruling: 只留最後一則 prompt，連觸發流程時存下的那一則也蓋掉 — `held=1` 已經是「擋住期間又送了一次 prompt 時，只留最後一次」；Claude Code 把被擋下的 prompt 放回框裡，使用者再送出的就是框裡 (可能改過) 的內容 — 錯了的代價是觸發流程的 slash command (Claude Code 不放回) 被等待期間的新 prompt 蓋掉而不送
- Ruling: 等待被 `smart-compact unhold`、kill 或逾時結束時，保存的 prompt 照 `held=1` 丟掉，不送任何鍵 — 結束等待的方式本來就不送任何東西 (故事 4〈結束等待的方法是 kill〉)，prompt 還在 Claude Code 放回的框裡；SIGKILL 時下一個事件的逾時把 phase 寫回 `standby`，同時刪掉 prompt 檔 — 錯了的代價是 slash command (不放回框裡) 在這種結束方式下要使用者重打
- Ruling: 送回時照現有的比對規則，不另立規則 — AC 說「照現有的比對規則」，`__forced_resume` 在有 prompt 時已經走 `__forced_after now` (`held=1` 與觸發流程的 prompt 共用)，而這條路從不送「繼續」 — 錯了的代價沒有新的，規則與 `held=1` 相同
- Ruling: `PostCompact` 讀 prompt 移到回到 `standby` 的同一個鎖裡 — `__forced_hold_prompt` 在鎖裡確認 `waiting` 才保存，鎖外讀、鎖裡刪的舊順序會讓夾在中間被 block 的 prompt 既不在框裡被送出、也沒存下來 (Claude Code 仍會放回框裡) — 錯了的代價沒有，`__forced_hold_foreign` 已經這樣做
- Ruling: 自己的 `waiting` 也等擋下 prompt 的 hook 結束 (`__forced_prompt_hook_wait`) — Claude Code 要等那個 `UserPromptSubmit` hook 整個結束才把 prompt 放回框裡，等待可能剛好在這之前結束，跟 `held=1` 同一個時間差。觸發流程的 prompt 沒有 `smart-compact-prompt-hook`，等待立刻通過 — 錯了的代價是最多多等 `SMART_COMPACT_PROMPT_HOOK_WAIT_SEC` 秒
- Ruling: 草稿與等待期間的 prompt 同時存在時照現有的規則 (暫存的草稿交給背景程序比對 prompt) — 觸發流程的 prompt 與草稿同時存在本來就走這條路；Claude Code 把 prompt 放回框裡之後再還原暫存時框的樣子沒有實測，比對不同就不送 — 錯了的代價是這個組合下 prompt 留在框裡不送出 (有說明)
- Ruling: 等不到擋下 prompt 的 hook 而放棄送回時，沒有草稿、`interrupted` 也是 0 就不再看框 (執行時發現的) — 原本接著 `__forced_resume` 會在框仍顯示 `queued` 時多留一行跟 prompt 無關的 `the draft was not checked` 說明；`__forced_foreign_after` 也是這樣略過 (測試列 `own-wait-prompt-hook-timeout-queued`)。這個條件也涵蓋從來沒有 prompt 的流程 (subagent 啟動、主 agent 在等背景工作，三者皆無)，框是 `queued` 時也不再留那行誤導的說明 — 錯了的代價沒有，這時本來就什麼都不送
- Ruling: 等擋下 prompt 的 hook 結束的那段 (最多 `SMART_COMPACT_PROMPT_HOOK_WAIT_SEC` 秒) 在延後處理 signal 的區段裡 (執行時確認的) — 跟 `held=1` 的 `__forced_foreign_after` 相同，送鍵的區段本來就延後 signal，讓文字與 Enter 一起送出 — 錯了的代價是這幾秒內的 `smart-compact unhold` 要等這段結束才生效
- Ruling: 「`PostCompact` 讀檔與回到 `standby` 之間被 block 的 prompt」沒有測試列 (執行時決定的) — 那個空檔沒有可以插入的假程式 (`__mux_backend` 不截畫面)，改成跟 `__forced_hold_foreign` 相同的寫法，由閱讀確認 — 錯了的代價是那個空檔被 block 的 prompt 留在框裡不送出
- Ruling: 測試放在 `tests/smart-compact-draft.sh`，接在 `held=1` 那一段後面 — 那裡有輸入框模型與在背景擋住 `PostCompact` 的寫法 (`hold_on`/`hold_off`)，新的列只換成強制流程自己的 `compacting` — 錯了的代價是讀測試的人要知道兩段寫法相近

## Review Focus

這五個輸入最可能出事，而做法裡的基本列 (保存並 block、送回、框被清空時不送「繼續」) 沒有涵蓋，各補一列測試：

1. **等待被結束而不是等到** (SIGTERM，或 SIGKILL 之後下一個事件才逾時)：不送任何鍵，prompt 檔刪掉，下一則 prompt 照沒有流程時跑 gate。測試列 `own-wait-prompt-term`、`own-wait-prompt-killed`
2. **等待結束時框上有排隊的訊息** (框不是空的，也不是被擋下的 prompt)：不送 prompt 也不送「繼續」。測試列 `own-wait-prompt-queued`
3. **連續收到兩則 prompt**：只送回第二則。測試列 `own-wait-prompt-twice`
4. **prompt 是 slash command** (Claude Code 不放回框裡)：放回去、比對、按 Enter。測試列 `own-wait-prompt-slash`
5. **等待結束前使用者改了放回的 prompt** (又打了字)：不送 prompt 也不送「繼續」，留下 `differs` 的說明。測試列 `own-wait-prompt-edited`
