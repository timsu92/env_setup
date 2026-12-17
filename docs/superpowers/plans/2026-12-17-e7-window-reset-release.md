# E7：窗口 reset 後只剩等使用者操作的 session 時放行 Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-16-smart-compact-cleanup-design.md` 〈行為修正〉的「窗口 reset 的特例」(使用者 2026-12-16 決定，選「只算等使用者操作的」)，以及 user story 11、12

**Ticket:** #122

**Base:** `feat/115-smart-compact-cleanup` (897aabb，已包含 E1 到 E6)

**Goal:** 帳號用完而開始的一輪 (強制切換) 在等待中窗口 reset、原帳號又能用了，helper 的 `planned` 仍回 `switch` 時，名單上還沒 compact 的 session 全都在等使用者操作 (對話框開著、`paused`、帶 pause 旗標的 `standby`/`armed`)，就結束這一輪：刪登記板、不切帳號，等待中的 session 照各自的規則放行。名單上還有自己會跑的 session 時照原本的規則等，名單空了照常切，`planned` 回 `stay` 的既有行為不變。

## Acceptance criteria (逐字取自 #122)

- [ ] reset 後 `planned` 回 `switch`、剩下的全是等使用者操作的 session：登記板刪除、不切帳號、等待中的 session 送「繼續」或被擋下的 prompt
- [ ] 剩下的有在自己跑的 session：照常等
- [ ] 名單空了：照常切
- [ ] reset 後 `planned` 回 `stay` 的既有行為不變
- [ ] round 測試涵蓋；`docs/smart-compact.md` 更新

## 做法

1. **登記板記下帳號用完過** (`feat`，先寫測試)：登記板多一行 `forced <epoch>`，由 gate 自己的問題 (不是 `planned` 查詢) 得到 `switch` 而建立或加入登記板的那一次寫入 (`__round_start` 的第四個參數)，已經有就不改。`__round_read` (`common-helpers.sh`) 讀進 `RB_forced`，`__round_write` 寫回。`__RB_VARS` 搬到 `common-helpers.sh` 的 `__round_read` 旁邊，因為欄位清單跟讀它的函式是同一份；`smart-compact-common.sh` 檢查舊版 `common-helpers.sh` 的那行多看 `__RB_VARS` 裡有沒有 `RB_forced`
2. **判斷與結束這一輪** (`feat`，先寫測試)：`smart-compact-round.sh` 新增
   - `__round_reset_dissolve <id> <now>`：登記板是 `<id>` 且有 `forced` 時，點名 (`__round_waiting_detail`)，名單不空、每一個都在等使用者 (`status` 是 `waiting`，或 `__round_waits_user`)、沒有一個是登記板上 900 秒內的 `compacting`、呼叫的 gate 自己的 session 也不算在工作 (跟 `__round_nudge_held` 同一條規則，抽成 `__round_self_working`)，就呼叫 `__round_dissolve`。回 0 表示結束了這一輪，1 表示照常等 (名單留在 `__ROUND_DETAIL` 給呼叫的人 nudge)，2 表示登記板已經換了
   - `__round_dissolve <id> <sessions> <token>`：在機器鎖底下，登記板仍是 `<id>`、`session` 那幾行跟點名前讀到的完全相同、沒有別人拿著還有效的切換權時，寫結束標記 `smart-compact-round.dissolved` (內容是這一輪的 id)，再 `__round_delete`
3. **兩個地方判斷** (`feat`，先寫測試)：
   - 一般模式的 gate 得到 `ok`、登記板存在、輪到它問 (`__round_check_due`)、`planned` 回 `switch` 時 (現在只 nudge 的那一支)，先 `__round_reset_dissolve`，回 1 才照舊 nudge
   - planned 模式的 gate 在等名單時，每次真的重問 `planned` (每 120 秒一次) 而登記板有 `forced`，就再問一次 gate 自己的問題，回 `ok` 就 `__round_reset_dissolve`。結束了這一輪就回 1 (跟 `planned` 說 `stay` 一樣)
4. **等過這一輪的 planned gate 不重開一輪** (`fix`，先寫測試)：planned 模式的 gate 記下它等過的登記板 id，之後看到登記板不在或換了，而 `smart-compact-round.dissolved` 寫的正是那個 id，就回 1，不重問 `planned` (重問會得到 `switch`，建出一個新的登記板再等同一批 session)
5. **文件**：`docs/smart-compact.md` 的〈登記板〉加 `forced` 與 `smart-compact-round.dissolved`，故事 15 加一節〈窗口 reset 後只剩等使用者操作的 session 時，不切帳號直接放行〉，故事 12、20 與〈點名〉提到「一直等」的地方指過去，函式庫的檔案表與〈改程式時要守住的慣例〉的 `__RB_VARS` 位置

## 決策

- Ruling: 只有登記板上有 `forced` (這一輪有 gate 發現目前帳號用完過) 的一輪才適用，純計畫切換的一輪照故事 12 繼續等對話框 — spec 說的是「窗口 reset」「原帳號又能用」，計畫切換的一輪帳號從頭到尾都能用，沒有 reset 可言；不記這一行的話，任何一個不在名單上的 session 的 `PreToolUse` 都會讓計畫切換的一輪因為對話框而結束，結果取決於無關的 session 有沒有在動 — 錯了的代價是使用者其實也想讓計畫切換的一輪在只剩對話框時放行，要再加一條規則
- Ruling: 「等使用者操作的」沿用現有判斷：Claude Code 紀錄的 `status` 是 `waiting` (對話框，`__round_nudge_held` 不看它的同一個理由)，或 `__round_waits_user` (`paused`、帶有效 pause 旗標的 `standby`/`armed`、強制流程在等看不懂的輸入框) — 任務要求沿用，一條規則比較少 — 錯了的代價見下一條
- Ruling: 強制流程在等看不懂的輸入框 (`box_wait_pid` 還活著) 也算等使用者，因為 `__round_waits_user` 現在這樣判斷 — spec 的 E1 說這種 session「跟對話框開著時一樣」，而 E7 共用同一個函式，所以 E12 (#127) 從 `__round_waits_user` 拿掉這個判斷時，E7 跟著改成把它當成在工作，不必另外改 — 錯了的代價是 E12 之前，名單上只剩對話框與等框的 session 時這一輪結束，等框的 session 之後框看得懂時照樣打 `/compact`，在原帳號 compact 一次而沒有切帳號
- Ruling: 登記板上 900 秒內的 `compacting` 不算等使用者，不論它的 `status` — 它正在 compact，compact 完這一輪就能切，跟點名「一律要等」的理由一樣 — 錯了的代價是 compact 卡住的 session 讓這一輪最多晚 900 秒才放行
- Ruling: 做判斷的 gate 自己的 session 如果還需要 compact 而在工作 (登記板上沒有它或只有 `sent`、`busy`、點名說需要、不是等使用者)，也不放行 — 點名從不列出自己，`PreToolUse` 的 gate 在一個正在工作、別人名單上有它的 session 裡跑時，只看名單會把自己漏掉；規則跟 `__round_nudge_held` 的「送鍵的 gate 自己的 session 也算」相同，抽成一個函式 — 錯了的代價沒有新的，跟 nudge 一樣
- Ruling: 一般模式的判斷放在現有的「得到 `ok`、輪到它問 `planned`」那一支，全機每 120 秒最多一次 — 那一支就是 spec 說的「gate 發現原帳號又能用、`planned` 仍回 `switch`」，節流沿用 `checked` — 錯了的代價是 reset 之後最多晚 2 分鐘放行，跟 `stay` 一樣
- Ruling: planned 模式等名單的 gate 也判斷，每次真的重問 `planned` 時多問一次 gate 自己的問題 — 強制的一輪 reset 之後，`PostCompact` 被擋住的 session 都在 `__round_hold` 的 planned gate 裡等，那時名單上要是還有在工作的 session，等它停在對話框之後就沒有一般模式的 gate 會再判斷，大家又一直等，正是 user story 11 要改的情況 — 錯了的代價是強制的一輪裡每個等名單的 planned gate 每 120 秒多一次 helper 呼叫
- Ruling: 結束時在機器鎖底下比對登記板的 `session` 行跟點名前讀到的相同，不同就不結束 (回 2，下一次再判斷) — 點名要讀 transcript，不能在鎖裡做；判斷之後有 session 開始 compact、compact 完、被送了 `/compact` 或被豁免都會改到這幾行 — 錯了的代價是判斷之後到拿鎖之間 session 只是開始工作 (登記板上看不出來) 時照樣結束，它之後在原帳號工作，下一次計畫流程 compact 完再問要不要切
- Ruling: 有別人拿著還有效的切換權時不結束 — 名單剛好在這時空了而別人正要切，照「名單空了照常切」讓它切；這跟 `__round_clear_if` 的條件相同 — 錯了的代價沒有，拿切換權的 gate 會重問 helper 再決定
- Ruling: 結束這一輪寫一個獨立的標記 `smart-compact-round.dissolved` (被結束的那一輪的 id)，等過那一輪的 planned gate 看到就回 1 — 這時 `planned` 仍回 `switch`，planned gate 照現在的寫法看到登記板不見會重問、建一個新的登記板，再等同一批在等使用者的 session，於是又卡住；`smart-compact-round.ended` 每刪一次都換值，分不出是怎麼結束的 — 錯了的代價是一個 planned gate 睡過兩次結束 (中間有另一輪被結束) 時認不出來，照舊重開一輪
- Ruling: 一般模式的 gate 不看 `dissolved` — 它重問的是 gate 自己的問題，reset 之後回 `ok` 就放行；回 `switch` 代表帳號又用完了，開新的一輪是對的 — 錯了的代價沒有
- Ruling: 等待中的 session 放行不另寫程式，靠登記板不見之後的既有路徑：強制流程送「繼續」或送回被擋下的 prompt，計畫流程的 `waiting` 回到 gate 之後送「繼續」，不屬於流程的 compact 只送回被擋下的 prompt — spec 說「照各自的規則放行」，這些路徑在 `stay` 結束一輪時已經這樣走 — 錯了的代價沒有新的
- Ruling: 結束之後不寫 suppress、不改任何 session 的狀態，計畫流程之後 compact 完照常問 `planned`，可能開新的一輪 — spec 只說結束這一次等待；之後的新一輪是計畫切換，故事 12 照常等對話框 — 錯了的代價是使用者處理完對話框、那個 session 之後自己 compact 時，又開始一輪計畫切換
- Ruling: `__RB_VARS` 搬到 `common-helpers.sh`，`smart-compact-common.sh` 的舊版檢查多看 `RB_forced` — `__round_read` 在 `common-helpers.sh`，欄位清單跟它放一起才是「新欄位只改兩處」；舊的 `__round_read` 不會設 `RB_forced`，`set -u` 底下新的 round 一讀就出錯 — 錯了的代價是 statusline 多一個用不到的變數

## Review Focus

這五個輸入最可能出事，而做法裡的基本列 (對話框、`paused`、pause 旗標、在工作、名單空、`stay`) 沒有涵蓋，各補一列測試：

1. **判斷之後到刪登記板之間有 session 開始 compact**：點名之後、拿鎖之前登記板多了一行 `compacting`，不結束、不切。測試列 `reset-dissolve-board-changed`
2. **兩個 gate 同時判斷**：兩個 planned gate 同一圈都判斷可以結束，只有一個結束，另一個回 1，登記板不被重建，沒有切帳號。測試列 `reset-dissolve-two-gates`
3. **對話框剛好關掉**：問 `planned` 的時候 session 的 `status` 從 `waiting` 變成 `busy`，照常等。測試列 `reset-dialog-closed-keeps-waiting`
4. **名單上有 cache 冷的 session**：一個閒置而 cache 冷的 session (點名不列) 加一個對話框，結束這一輪。測試列 `reset-dissolve-cold-idle-ignored`
5. **等待中的 session 有被擋下的 prompt**：強制流程自己的 `PostCompact` 擋著一則 prompt，另一個 session 停在對話框，窗口 reset 後 prompt 被送回、不送「繼續」、不切帳號。測試列 `own-wait-prompt-reset-dissolve` (在 `tests/smart-compact-draft.sh`，它有輸入框的模型)
