# F12：copy mode 的閒置偵測，強制流程改成等使用者閒置才退出

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 強制流程看自己的輸入框時，pane 在 tmux 的 copy mode 就等，使用者的捲動、copy mode 游標或框選有變化就重新計時，從最後一次變化起連續 `SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC` (120 秒) 沒有變化才送 `-X cancel` 退出並繼續。使用者自己退出時下一次看框就繼續。

**Architecture:** 函式庫多一個 `__box_copy_mode <socket> <pane> <dir>`：讀一次 pane 的 mode 與一組「使用者操作才會變」的 format (spike 決定)，跟 `<dir>/smart-compact-copy-mode` 記的上一次比，變了就重新計時，滿閒置時間才送一次 cancel。回 `off`/`wait`/`stuck` (rc 0/1/2)。`__mux_inputbox_state` 在呼叫者設 `BOX_LEAVE_COPY_MODE=idle` 與 `BOX_COPY_MODE_DIR=<被看的 session 的目錄>` 時用它決定要不要退出，還在等時照舊回 `unsure`。強制流程把 `BOX_LEAVE_COPY_MODE=1` 改成 `idle`，目錄是自己的 session 目錄，所以既有的「看不懂的框」等法 (背景程序每 `SMART_COMPACT_BOX_POLL_SEC` 秒重看、狀態檔記著在等框、送出輸入框草稿的步驟暫停) 原封不動接手。`BOX_LEAVE_COPY_MODE=1` (立刻退出) 留給 nudge，F13 再改。

**Tech Stack:** bash、tmux 3.4、tests/fakes/tmux、tests/lib/cc-box.sh、smart-compact e2e (真 tmux + 真 Claude Code)

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md，以及 #130 的 2026-12-23 修訂留言〈tmux 的 copy mode：一律先等，使用者閒置才退出〉
**Ticket:** #147
**Base:** 010383a

## Acceptance criteria (ticket 原文)

- [x] 真 tmux 的 e2e：進 copy mode 後持續捲動、移動游標、框選時不退出；停止操作滿閒置時間後退出並繼續送；使用者自己退出時馬上繼續
  - 捲動在 e2e 裡沒有操作，因為 Claude Code 在 alternate screen 裡沒有歷史可以捲 (spike)，捲動不改變任何值；捲動位置改變會重新計時由測試列 `copy-idle-change-restarts` 證明
- [x] 測試列：閒置計時遇到變化重來、滿時間才 cancel、自己退出、退不出的 mode
- [x] 測試裡閒置時間可以調短，不讓測試多等 120 秒
- [x] 文件〈hook 靠打字進輸入框來 compact 與送「繼續」〉的 copy mode 段落改寫，Docker hook 全套與 e2e 通過

## Spike 結果 (docs/superpowers/spikes/2026-12-23-copy-mode-idle-signals.md)

- 使用者操作時會變的：`copy_cursor_x`/`copy_cursor_y` (移動游標)、`selection_present` 與 `selection_start_*`/`selection_end_*` (框選)、`scroll_position` (捲動，只在 pane 有歷史時；Claude Code 在 alternate screen 裡沒有歷史，一直是 0)
- 使用者沒動也會變的：只有 `history_size` (程式輸出時變大)，所以不放進比較。copy mode 看的是進入時的畫面，輸出不改變捲動位置與游標
- Claude Code 2.1.353 開了滑鼠回報，滾輪與拖曳交給 Claude Code，tmux 不會因為滑鼠進入 copy mode。滑鼠能進入 copy mode 的 pane 裡，它的捲動與框選改變的也是同一組值
- clock-mode 的 `-X cancel` 失敗，`choose-tree` 疊在 copy mode 上時讀不到 copy mode 游標

比較的值：`#{pane_mode}|#{scroll_position}|#{copy_cursor_x}|#{copy_cursor_y}|#{selection_present}|#{selection_start_x}|#{selection_start_y}|#{selection_end_x}|#{selection_end_y}`，前面接 `#{pane_in_mode}|` 判斷在不在 mode 裡。

## Global Constraints

- 測試只在 Docker 裡跑，全套 hook 測試與 e2e 包在 `flock …/heavy-docker.lock` 裡，平行度最多 `-j 4`
- 不減少既有測試覆蓋。文件與測試的 email 只用 example.com
- 只改強制流程。nudge (`__round_nudge` 的 `BOX_LEAVE_COPY_MODE=1`)、計畫流程 (照舊 `unsure` 接手)、`smart-compact status` (只看不退出) 不動

## 決策

- Ruling: 比較的值用 spike 確認過的那組 format，不含 `history_size` — 程式輸出時只有它會變，放進去的話 Claude Code 在跑工具時使用者沒動也一直算還在 — 錯了的代價：tmux 改了某個 format 的行為時，閒置會被誤判 (多等或早退)，e2e 的 copy mode 情境會抓到
- Ruling: 計時記在被看的 session 目錄的 `smart-compact-copy-mode`，內容是 pane (socket 與 pane id)、開始計時的時間、上一次看的時間與那組值 — ticket 指定記在 session 目錄，讓 F13 換別的 gate 來看時接著同一個計時；記 pane 是因為同一個目錄換了 pane (session 換了 tmux) 時舊紀錄不算 — 錯了的代價：無
- Ruling: 紀錄上一次被看是在閒置時間以前時，當成新的開始重新計時 — 這段期間沒人看，使用者可能退出又重新進入 copy mode，而游標剛好停在同一個位置，沿用舊的開始時間會一看就退出，把正在讀畫面的使用者踢出去；重新計時最多讓這次多等一個閒置時間 — 錯了的代價：多等一次閒置時間
- Ruling: 不在 copy mode 時刪掉紀錄，退出 (不論成不成功) 後也刪掉 — 下一次進入 copy mode 從頭計時；退不出的 mode 每滿一次閒置時間再試一次 cancel，跟以前「每看一次都送一次」一樣不會打進 Claude Code (tmux 在 mode 裡才接受 `-X`) — 錯了的代價：無
- Ruling: 不分是哪一種 mode，同一組值滿閒置時間沒變就送 cancel — copy mode 以外的 mode (clock-mode、`choose-tree`) 以前也是送一次 cancel，退不出就是 `unsure`，現在只是延後到閒置之後；`choose-tree` 裡移動選項不改變這組值，使用者在選單裡停留超過閒置時間會被退出一層 — 錯了的代價：在 Claude Code 的 pane 上開 `choose-tree` 超過 120 秒的人會被退出選單，回到底下的 copy mode (再等一次閒置時間)
- Ruling: 還在等時 `__mux_inputbox_state` 照舊回 `unsure`，不新增一種狀態 — 強制流程每個看框的地方已經把 `unsure` 當成「等」(啟動時交給背景程序並在狀態檔記著在等框、送出輸入框草稿的步驟暫停、compact 後交給背景程序)，ticket 要求照現有的「等框」顯示；新狀態要改每個呼叫點，漏一個就可能把 copy mode 當成框裡沒字而按鍵 — 錯了的代價：F14 要區分「在 copy mode 裡等」與「看不懂」時不能只看回傳值，要先呼叫 `__box_copy_mode` (見〈給下游〉)
- Ruling: `BOX_LEAVE_COPY_MODE=idle` 而沒給 `BOX_COPY_MODE_DIR` 時不退出，當成 `unsure` — 沒地方記計時就無法判斷閒置，寧可等也不把使用者踢出去；呼叫者忘了給目錄時 e2e/測試列會看到流程一直等 — 錯了的代價：設定錯時流程卡在等框，直到使用者自己退出 copy mode
- Ruling (修正第 1 輪，controller 裁決，推翻原本「放棄送出」的那條): 送出輸入框草稿的途中進 copy mode 時，控制端每次看到框在等 copy mode 就把自己與 hook 的期限推到「現在加 `SMART_COMPACT_SEND_WAIT_SEC`」(hook 從 `smart-compact-send-extend` 讀)，copy mode 退出時再推一次；上限是送出開始後 `SMART_COMPACT_SEND_COPY_MODE_MAX_SEC` (600 秒)，到了仍在 copy mode 就放棄這次送出 (`SEND_COPY_GAVE_UP=1`)，但流程不直接切帳號，交給背景程序等框 (#116 的規則)，退出後重新判斷 — hook 不延長時，hook 的倒數比閒置計時早開始而兩者一樣長，送出一定逾時並直接切帳號 (新帳號全價重讀)；Claude Code 給 `UserPromptSubmit` 的 timeout 是 691200 秒，hook 多等只讓框停在送出中。上限取 600 秒是五個閒置時間：使用者在 copy mode 裡連續操作十分鐘時顯然還在看畫面，交給背景程序跟繼續擋著一樣安全，而背景程序不佔著 hook — 錯了的代價：600 秒內 hook 一直擋著輸入框草稿，框停在送出中的樣子
- Ruling (修正第 1 輪): 延長送出期限、compact 後的收尾與短等待「等使用者」只認 `pane_mode` 是 copy-mode 或 view-mode — clock-mode 這類 mode 不是有人在讀畫面，送一次 cancel 也退不出，延長只會讓 hook 白擋 600 秒；e2e `send-draft-timeout` 用 clock-mode 驗的「hook 逾時就直接切帳號」維持原樣 — 錯了的代價：無
- Ruling (修正第 1 輪): 判斷「太久沒人看」的門檻是 max(閒置時間, `SMART_COMPACT_TMUX_COPY_MODE_STALE_SEC` 30 秒) — 只用閒置時間時，閒置時間短於兩次看框的間隔就永遠不退出；30 秒大於背景程序 (2 秒) 與 nudge (15 秒) 的間隔 — 錯了的代價：使用者在 30 秒內退出又在同一個位置重新進入、而中間沒有任何一次看框時，會沿用舊的開始時間 (使用者自己退出時看框會刪紀錄，所以只有完全沒被看到的那段才會)
- Ruling (修正第 1 輪): session 目錄寫不進去時，計時改放在暫存目錄下這個 pane 專用的檔案並在 stderr 留一行；連那裡都寫不進去就留一行並立刻退出 (#128 的舊行為) — 沒有地方記時間就永遠等不到閒置，流程會一直卡住，而暫存目錄壞了時 smart compact 的其他部分 (鎖、登記板) 也不能動，不值得為它多做 — 錯了的代價：極少數環境下使用者在 copy mode 裡被立刻踢出
- Ruling (修正第 1 輪): compact 之後的收尾 (暫存草稿回來後的比對與送「繼續」、被擋下的 prompt 重送、讀不全的草稿) 遇到 copy mode 的 `unsure` 時，在背景程序裡每 `SMART_COMPACT_BOX_POLL_SEC` 秒重看，最多 `SMART_COMPACT_RESTORE_GIVEUP_SEC`；`PostCompact` hook 裡的 prompt 比對改交給背景程序，不在 hook 裡等。Ctrl+S 後等框變空的 1 秒、送「繼續」後的 2.5 秒檢查在 copy mode 的時間不算 — ticket 寫明 compact 後也要等；在 hook 裡等會讓 Claude Code 停住 — 錯了的代價：無
- Ruling: 時間用 `EPOCHREALTIME` 的微秒計，常數可以寫小數 (`0.5`) — 測試把閒置時間調到 1 秒左右，整數秒的誤差會讓測試列不穩 — 錯了的代價：無

- Ruling (修正第 2 輪): 一次判斷裡第二次看 copy mode 時發現它剛退出 (使用者自己退出，或這一次的 cancel)，`__box_copy_waiting` 回 2，呼叫端重讀一次框，不拿上一眼的 `unsure` 放棄 — 兩次查詢之間剛好跨過閒置門檻時，原本會把可讀的框當成看不懂而放棄收尾 — 錯了的代價：無 (多讀一次框)
- Ruling (修正第 2 輪，第 3 輪修訂): `/compact` 或「繼續」打進框之後、看到它離開框之前，copy mode 的延長不受 600 秒上限限制，一直延長到 copy mode 退出再照原步驟走；看到它離開框 (已經送出) 之後恢復上限，到了就結束這次送出 (回傳 4，`/compact` 已經進去，不重送)。確認送出時已經過了上限也不立即結束，後面的步驟照常做 (例如框可讀時第 6 步把暫存草稿按回暫存位，否則輸入框草稿會接在暫存草稿下面，使用者一按 Enter 兩段一起送出)，只是之後任何一步需要在 copy mode 裡等時不再延長，那一步直接結束 (回傳 4，不重送)，不再等打字期間延長出來的期限 (第 5 輪，取代第 4 輪「過了上限就直接回 4」)。除了延長紀錄寫不進去，打字之後不會在 copy mode 裡放棄 — copy mode 裡清不掉框裡的字，這時放棄會讓被擋回來的草稿接在 `/compact` 後面，使用者按 Enter 就把草稿當成 `/compact` 的指示送出；等候有界，因為使用者停手滿閒置時間 copy mode 就自動退出 — 錯了的代價：使用者在打字後到 Enter 生效之間的不到一秒內進入 copy mode、又連續操作很久時，hook 一直擋著草稿
- Ruling (修正第 2 輪): Ctrl+S 之後等框變空在 copy mode 裡的時間也套 600 秒上限，到了回 1 並設 `BOX_COPY_GAVE_UP=1`，強制流程照送出放棄的規則交給背景程序 (送「繼續」那次則回頭重看框) — 跟送出途中的規則一致，不讓 PreToolUse hook 無限擋著 — 錯了的代價：無
- Ruling (修正第 2 輪): 交給背景程序前寫入 `box_wait_pid` 失敗時，先還原啟動寫的狀態 (`__forced_undo`) 並刪掉被擋下的 prompt，再照原本「不能啟動」的規則直接切帳號，留一行說明；寫入時也接受欄位裡還是自己的 pid (暫停的送出拿鎖失敗時留下的) — 狀態檔寫不進去時背景程序也無法接手，留著 forced/queued 而直接切帳號會讓 phase 卡到逾時 — 錯了的代價：極少數 (狀態檔寫不進去) 時沒有 compact 就切帳號
- Ruling (修正第 2 輪): 延長紀錄寫不進去時控制端也不延長，留一行說明 — 「hook 擋下前 2 秒內不按鍵」靠兩邊期限一致 — 錯了的代價：這種情況下送出照未延長的期限放棄
- Ruling (修正第 2 輪): 計時檔路徑由 `__box_copy_file` 統一決定 (session 目錄或暫存目錄)，使用者退出時清的也是它；退回暫存目錄的說明只在紀錄檔第一次建立時印 — 送出步驟每 50 毫秒看一次框，每次重新計時都印會洗版 — 錯了的代價：無
- Ruling (修正第 2 輪): `smart-compact status` 在有程序等框、而 pane 現在停在 copy mode 時顯示黃色「輸入框在 tmux 的 copy mode，等使用者離開才送指令」(`queued`/`stopping`) 或「…才接著做」(`standby`)，只讀 pane 的 mode，不動計時 — 這時是在等使用者，不是框看不懂，而 `standby` 的收尾也可能是重送 prompt，不一定是「繼續」 — 錯了的代價：無。statusline 第三行的 ` · waiting for a readable input box` 沒有改 (statusline 每次重畫都要多問一次 tmux)

- Ruling (修正第 3 輪): 延長紀錄寫不進去時，打字之後仍可能在 copy mode 裡照 hook 自己的期限放棄；這時 `/compact` 清不掉，說明寫明框裡最前面可能留著流程打的 `/compact`、送出前先刪掉，以及草稿副本 (`smart-compact-draft-sent.*.json`) 的位置，流程照原本「打不出去」的規則直接切帳號 — 這只在送出途中 session 目錄突然寫不進去時發生，紀錄寫不進去就沒有別的辦法讓 hook 多等 — 錯了的代價：使用者沒讀到說明就按 Enter 時，草稿會成為 `/compact` 的指示
- Ruling (修正第 3 輪，第 4 輪補充): Ctrl+S 之後等滿上限交給背景程序，而背景程序看到的是空框時，保留 `mode=stash` 的草稿副本，背景程序之後打不出 `/compact` 時也不刪 — 這時草稿多半已經在暫存位，compact 之後的收尾要靠這份副本比對 (跟 F11「草稿在暫存位時保留副本」一致) — 錯了的代價：Ctrl+S 其實被 copy mode 吃掉、草稿也沒被暫存時，框裡會有草稿而不是空框，背景程序照常改寫成新的計畫，所以不會發生
- Ruling (修正第 3 輪): 交接失敗時用 `__forced_undo -` 還原 (`queued` 或 `stopping`，`box_wait_pid` 是 0 或自己)，還原成功才刪被擋下的 prompt 並直接切帳號；還原不了時不切帳號、留一行說明；觸發流程的是 prompt 時，那則 prompt 這時沒有被擋下 (已經照常送出)，所以刪掉它的紀錄，免得之後的 PostCompact 再送一次 (第 4 輪)。背景程序本身啟動不了或接不了 `box_wait_pid` 時 (`__forced_follow_box`) 也照同一條規則 (第 4 輪) — 還原不了代表狀態檔寫不進去或流程已經被別的 compact 接手，這時切帳號會讓新帳號全價重讀，或跟接手的 compact 衝突 — 錯了的代價：狀態檔一直寫不進去時，流程停在 `queued`，而 `box_wait_pid` 是 0 的 `queued` 沒有逾時，要等下一次 `Stop` 把它轉成 `stopping` 後才有 120 秒的逾時
- Ruling (修正第 3 輪): 延長紀錄寫不進去的說明每次送出只印一次 — 跟計時紀錄的說明同一個做法 — 錯了的代價：無

- Ruling (修正第 6 輪，merge F11 後): 送「繼續」第 6 步等暫存草稿回來時，框因為使用者在 copy mode 而讀不出來，不算「提示可能被遮住」(F11 的 `SEND_SAW_HIDDEN`)，對話框與其他讀不出來的情況照舊算 — copy mode 裡鍵盤被 tmux 接走，使用者打不進框 (tmux 的 `paste-buffer` 仍可能寫進框)，算進去的話第 4 步沒讀全暫存草稿時 (忙碌中或太高)，暫存草稿在 copy mode 中回來、離開後框裡是沒有提示的字，會被判成不確定而不按 Ctrl+S，暫存草稿就留在框裡、輸入框草稿接在下面 — 錯了的代價：使用者在 copy mode 期間用滑鼠貼上文字進框 (tmux 把滑鼠交給 Claude Code 時) 而提示又剛好被蓋住時，這段字會被當成暫存草稿按回暫存位。強制流程的收尾沒有對應的標記：copy mode 期間的讀不出來在還原迴圈裡會先等 copy mode 結束再重新分類，再看提示的檢查讀不出來時也不會把結果改成「有人在打字」
- Ruling (修正第 6 輪): 背景程序在 copy mode 裡等的時候，「新流程已經開始」改成「phase 跟開始等的時候不同」，不再是「不在 `standby`」 — nudge 暫存的草稿在計畫流程 `armed` 時也由背景程序還原，原本的判斷讓它一進 copy mode 就放棄比對 — 錯了的代價：等待期間 phase 繞一圈又回到同一個值時看不出來，跟原本 `standby` 的判斷一樣
- Ruling (修正第 6 輪): 計時紀錄先寫 session 目錄，實際寫入失敗 (目錄寫不進去、磁碟或配額滿) 才改寫暫存目錄下 pane 專用的檔案，之後讀的也是那個檔案，直到紀錄被清掉；清掉時兩個位置都清 — plan 原本的兩層退回只看目錄權限，寫入失敗會直接退出 copy mode — 錯了的代價：無
- Ruling (修正第 7 輪): 背景程序在 copy mode 裡等待時，「新流程已經開始」以背景程序啟動時的 phase 與 `phase_at` 為準 (`__forced_spawn_after` 在 hook 已寫回 standby 或 armed 時記下)，之後任一改變就放棄，不再以開始等 copy mode 時的 phase 為準 — 還原等待或讀不出來的迴圈 (最長 900 秒) 期間新流程可能已經開始，從那時記的話舊背景程序會跟新流程搶同一個框、可能按 Ctrl+S 蓋掉暫存草稿 — 錯了的代價：無
- Ruling (修正第 7 輪，協調者裁決): copy mode 期間的讀不出來仍然不記「提示可能被遮住」(不恢復第 6 輪之前的做法，否則第 6 輪修的常見情況又不按)；離開 copy mode 到下一次看框之間，使用者打字或貼上、又剛好提示被蓋住、第 4 步沒讀全時會按 Ctrl+S，這個縫跟 F11 例外在 copy mode 之外接受的情況相同。為了縮小這個縫，copy mode 期間與剛離開 copy mode 的那一次，步驟用 `SMART_COMPACT_SEND_POLL_SEC` (0.05 秒) 看，不用暫停時的 0.5 秒；copy mode 期間每次只問 tmux 一次 copy mode 的值 (一次 `display-message`，計時紀錄最多每秒寫一次)，不截畫面，問到已經離開才在同一輪做完整看框 (截畫面、讀游標)，所以離開後最晚 0.05 秒內就看到框 (第 8 輪) — 代價是最長 600 秒的 copy mode 期間每秒約 20 次 `display-message`，比原本每 0.5 秒一次完整看框 (一次截畫面加三次 `display-message`) 多出約 12 次 tmux 呼叫 — 錯了的代價：縫內真的有人貼上時，那段字會被按回暫存位
- Ruling (修正第 7 輪): armed 時還原 nudge 暫存草稿的背景程序在 copy mode 裡等待時，也登記 `box_wait_pid`，`smart-compact status` 在 armed 有存活的 `box_wait_pid` 且 pane 在 copy mode 時顯示黃色「…才接著做」；登記沿用 `__box_wait_mark`，不會蓋掉別的存活程序的紀錄 — 錯了的代價：等待期間計畫流程開始打 `/compact` 時，它自己的登記要等這個背景程序發現 phase 變了、清掉紀錄之後才寫得進去 (最多一次看框的間隔)
- Ruling (修正第 8 輪): 背景程序在 copy mode 等待前先確認 phase 還是自己的，再去看 copy mode — 看 copy mode 本身可能送出 cancel，或發現使用者剛離開而直接回頭看框，兩者都早於原本的所有權檢查，新流程開始後舊背景程序會退出別人的 copy mode 或按 Ctrl+S — 錯了的代價：無
- Ruling (修正第 9 輪): 送出步驟在 copy mode 裡等、問到使用者已經離開之後做的那次完整看框，若讀不出來，照一般讀不出來的規則處理 (第 6 步照樣記「提示可能被遮住」，也照暫停的 0.5 秒看)；只有截畫面時還在 copy mode、截完才離開的那一次不記、照 0.05 秒看 — 前者的截畫面已經在 copy mode 之外，讀不出來就跟平常一樣可能是提示被蓋住，不記的話第 4 步沒讀全時，下一次看到使用者打的字會被按 Ctrl+S 存進暫存位、蓋掉暫存草稿 — 錯了的代價：無

## 給下游 (F13 nudge、F14 計畫流程)

- **nudge**：`__round_nudge` 把 `local BOX_LEAVE_COPY_MODE=1` 改成 `idle`，再加 `local BOX_COPY_MODE_DIR=<對方的 session 目錄>`。還在等時框是 `unsure`，nudge 本來就跳過這一圈。計時在對方的目錄，所以換別的 gate 來看時接著算
- **計畫流程**：看框之前先呼叫 `__box_copy_mode <socket> <pane> "$SDIR"`：rc 1 (`wait`) 就是使用者還在 copy mode 裡，這時等 (不當成 `unsure` 接手、`stopped` 不逾時)；rc 0 (`off`，不在 mode 裡或剛退出) 照常看框；rc 2 (`stuck`) 照舊是看不懂。也可以直接設 `BOX_LEAVE_COPY_MODE=idle` 與 `BOX_COPY_MODE_DIR`，但這樣分不出 `unsure` 是哪一種

## Tasks

- [x] Task 1：fake tmux 回答 copy mode 的那組值 (`display-message` 的 format 含 `copy_cursor` 時印 `<pane_in_mode>|<那個 pane 的 .copy 檔，沒有就是固定的預設值>`)，cc-box 的 `copy-mode` knob 的內容就是那組值，`cc_draw` 寫進 `.copy`。檔頭說明更新
- [x] Task 2 (TDD)：函式庫的 `SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC` 與 `__box_copy_mode`，`__mux_inputbox_state` 的 `idle`。測試列放在 `tests/common-helpers.sh` 既有的 copy mode 列旁邊：第一次看到開始計時不 cancel、值變了重新計時、滿時間才 cancel 並回 `off`、使用者自己退出時刪掉紀錄、cancel 退不出 (clock-mode) 與底下還有 mode 時 `stuck`、紀錄是別的 pane 或太久沒人看時重新計時、沒給目錄時不 cancel、`=1` 的立刻退出照舊。commit `feat(claude): copy mode idle detection in the box library (#147)`
- [x] Task 3 (TDD)：強制流程改用 `idle`。`tests/smart-compact-forced-unsure.sh` 的 copy mode 段改寫：啟動時在 copy mode 就由背景程序等框 (`box_wait_pid`、不 cancel)、持續有變化時不 cancel、停止變化滿時間後 cancel 並打 `/compact`、使用者自己退出時下一次看框就打。commit `feat(claude): the forced flow waits for copy mode to go idle (#147)`
- [x] Task 4：e2e 的 `forced-copy-mode` 改寫成真 tmux 的三種情況 (閒置時間調短，例如 6 秒)：持續移動游標與框選時不退出、停止後滿時間退出並繼續送；使用者自己退出時馬上繼續。commit `test(claude): e2e of copy mode idle waits (#147)`
- [x] Task 5：`docs/smart-compact.md`〈hook 靠打字進輸入框來 compact 與送「繼續」〉的 copy mode 段落改寫，其他提到強制流程退出 copy mode 的地方 (`unsure` 的定義、〈輸入框看不懂時…〉、計畫流程與 nudge 的對照) 跟著改。commit `docs(claude): forced flow waits for copy mode to go idle (#147)`
- [x] Task 6：merge `feat/130-send-draft-tmux` 的最新頭，Docker 全套 hook 測試與 e2e

## Review Focus

- **不會在使用者操作時退出**：每一個會讓 `__mux_inputbox_state` 送 cancel 的路徑都經過 `__box_copy_mode` 的閒置判斷，`=1` 只剩 nudge 在用
- **計時重來的條件**：值變了、換了 pane、太久沒人看都重新計時，紀錄在不在 copy mode 時刪掉，避免沿用舊的開始時間而一看就退出
- **`unsure` 的等法**：強制流程每個看框的呼叫點遇到 copy mode 都走既有的等框路徑，沒有新的狀態值漏接
- **退不出的 mode**：clock-mode 與疊著的 mode 照舊是 `unsure`，cancel 只在 mode 裡送，不會變成打進 Claude Code 的鍵
- **測試時間**：測試列與 e2e 都把閒置時間調短，fake 與真 tmux 的值格式一致 (同一個 format 字串)
