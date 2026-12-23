# F11：暫存草稿沒回來時，看框與提示決定

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 送出之後暫存草稿該回到框裡卻沒回來時，不再不動或空等：先看是不是預期的樣子，不是就合看框與 `draft stashed` 提示，框是空的就按一次 Ctrl+S 叫回，框裡有字就不按鍵並在紀錄寫明草稿在暫存位、怎麼叫回。

**Architecture:** 三處依賴「暫存草稿會自己回來」的程式各自改判斷，共用同一組規則：
- 強制流程 Ctrl+S 暫存後送 `/compact` 的收尾 (`__forced_after restore`，背景程序)：hook 結束後每 `SMART_COMPACT_RESTORE_POLL_SEC` (0.5 秒) 看一次，最多 `SMART_COMPACT_RESTORE_WAIT_SEC` (由 10 秒改成 2 秒)。框是輸入框草稿而沒有提示就照舊比對；框是輸入框草稿而提示還在 (compact 中打了字) 就不按鍵、寫明草稿在暫存位；到期時框還是空的就按一次 Ctrl+S
- nudge Ctrl+S 暫存後送 `/compact` 的收尾：走同一個背景程序，所以規則相同；登記板已換輪或超過 900 秒的草稿檔也照樣交給背景程序看框，紀錄多寫一行說明它是較早一輪的
- 送出輸入框草稿第 6 步送一般文字 (「繼續」)：框是空的或框裡有字而提示還在時，等呼叫端給的 `SEND_STASH_SETTLED` 說可以下判斷 (強制流程用 `__forced_continue_stash` 同一套：Enter 後至少 `SMART_COMPACT_CONT_SETTLE_SEC`、框靜止 1 秒、`UserPromptSubmit` hook 都結束)，就算完成、不按 Ctrl+S，結果寫在 `SEND_STASH_RESULT` (`stayed`/`typed`)，強制流程照它寫紀錄

**Tech Stack:** bash、tmux、Docker (hook 全套、e2e)

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md，以及 #130 的 2026-12-23 修訂留言〈暫存草稿：先照預期找，不對再看框與提示一起判斷〉
**Ticket:** #146
**Base:** 010383a (`feat/130-send-draft-tmux`)
**Spike:** docs/superpowers/spikes/2026-12-23-stash-restore-after-send.md (這次搬進來的實測：各種送出之後暫存草稿都會回來，唯一留在暫存位的是 compact 中框裡打了字)

## Acceptance criteria (ticket 原文)

- [ ] 測試列：三處各自的「如預期回來」「文字沒從 draft 回來而框是空的 → 按一次 Ctrl+S」「文字沒從 draft 回來而框裡有使用者的字 → 不按鍵、紀錄寫明在暫存位」「提示暫時看不到」
- [ ] 第 6 步送「繼續」後草稿沒回來時，不再等滿約 2 分鐘，紀錄不再說「繼續」沒送出
- [ ] nudge 的收尾在登記板換輪或超過 900 秒時也留紀錄
- [ ] e2e：compact 進行中在框裡打字 (實測唯一會讓草稿留在暫存位的情況)，compact 完草稿仍在暫存位、沒有被蓋掉，紀錄寫明怎麼叫回
- [ ] 這次的實測報告搬進 `docs/superpowers/spikes/`
- [ ] 文件對應段落改寫，Docker hook 全套與 e2e 通過

## Global Constraints

- 唯一禁止的動作是框裡有字時按 Ctrl+S (會蓋掉暫存草稿)。每次 Ctrl+S 前再看一次框還是空的 (`__forced_still empty`)
- 暫存位空著時在空框按 Ctrl+S 沒有任何作用 (使用者確認過)，所以空框按一次不需要先確定暫存位有東西
- 送 `/compact` 的第 6 步 (`__send_left_text`) 不改：`/compact` 之後暫存草稿本來就該留在暫存位
- 只在 Docker 跑測試；F12 (#147) 同時在改強制流程的 copy mode，merge 時自己解衝突

## 決策

- Ruling: 收尾的等待改成「預期的樣子 (輸入框草稿、沒有提示) 一出現就往下走，否則每 0.5 秒重看、最多 2 秒」，`SMART_COMPACT_RESTORE_WAIT_SEC` 從 10 改 2，新增 `SMART_COMPACT_RESTORE_POLL_SEC` 0.5 — spec 修訂「不固定等幾秒」「每 0.5 秒重看，至多 2 秒」；實測暫存草稿在所有 `PostCompact` hook 結束後 0.02 到 0.08 秒回來 — 錯了的代價：別的 plugin 的 `PostCompact` hook 比我們的慢超過 2 秒時，我們在它還在跑時按 Ctrl+S 叫回草稿 (實測 `compact_type_restash`：compact 中空框按 Ctrl+S 草稿立刻回來)，結果一樣是草稿在框裡，只是早一點
- Ruling: 到期時框是空的就按一次 Ctrl+S，不論提示在不在 — 提示在：草稿在暫存位，按了就叫回；提示不在：暫存位空的就沒有作用，被通知列蓋住就叫回，兩種都不會蓋掉東西 — 錯了的代價：使用者在這 2 秒內自己按 Ctrl+S 暫存了別的東西時，它被叫回框裡 (不遺失)
- Ruling: 按了之後還是空的 (暫存位真的空了)，輸入框草稿讀得完整就存一份副本並在紀錄寫出路徑 — 這時草稿已經不在 Claude Code 裡，副本是唯一找得回的地方，`__draft_save` 現成 — 錯了的代價：session 目錄多一個 0600 的小檔
- Ruling: 框是輸入框草稿而提示還在 (compact 中打了字) 就不按鍵，紀錄寫「草稿在暫存位：清空框再按 Ctrl+S」；被擋下的 prompt 也一樣，並照舊存副本 — 提示表示暫存位有東西，框裡的字是使用者打的，按 Ctrl+S 會蓋掉暫存草稿 — 錯了的代價：無 (不按鍵)
- Ruling: 框是輸入框草稿、沒有提示、但跟存下的行不同時，在同一個 2 秒內重看提示，出現就改判成上一條；一直沒出現就照舊寫 `differs`，並補一句「若這不是你的草稿，它可能還在暫存位」 — 這是「提示暫時看不到」唯一會改變結論的情況：被通知列蓋住的提示會讓框裡打的字看起來像草稿回來了 — 錯了的代價：差異框多等最多 2 秒才寫紀錄
- Ruling: 框一直讀不懂或是對話框，到期就不按鍵，紀錄照舊寫框的狀態並補「草稿可能還在暫存位」 — spec「仍判斷不出來就不按鍵並寫明草稿可能在暫存位」 — 錯了的代價：對話框之後才回來的草稿只有紀錄、不比對
- Ruling: nudge 的草稿檔過期 (換輪或 900 秒) 時照樣交給背景程序，紀錄第一行說明它來自較早一輪 — ticket 要求換輪與逾時也要處理、留紀錄；新規則下唯一會按的鍵是空框的 Ctrl+S，對不相干的框也不會蓋掉東西 — 錯了的代價：過期檔對應的暫存草稿早就回來過時，多一行無關的紀錄
- Ruling: 第 6 步送「繼續」時，框是空的而提示還在，在 `SMART_COMPACT_CONT_SETTLE_SEC` 之後、框靜止 1 秒、Enter 後 0.5 秒內開始的 `UserPromptSubmit` hook 都結束時算完成，不按 Ctrl+S — 第 6 步要的結果就是暫存草稿在暫存位 (成功時也是叫回來再存回去)，按 Ctrl+S 叫回再存回是兩個多餘的鍵；等 hook 是因為忙著時「繼續」被放行後暫存草稿才回來，太早放行的話輸入框草稿會接在它後面 — 錯了的代價：送出流程多 2.5 到 4 秒 (取代原本的約 118 秒)
- Ruling: 第 6 步框裡有字而提示還在 (使用者在「繼續」被接受後打了字)，同樣等上一條的條件，然後不按鍵、放行，輸入框草稿接在使用者的字後面放回，紀錄寫明暫存草稿在暫存位 — 原本也是這個結果，只是等到逾時並誤報「繼續」沒送出 — 錯了的代價：被擋下的「繼續」又被使用者改過 (框不再剛好是「繼續」) 時誤判成送出，機率很低
- Ruling: 等待條件以呼叫端給的函式 (`SEND_STASH_SETTLED`) 判斷，沒給時維持原本的「不算完成」 — 判斷 hook 還在不在跑的程式在強制流程裡，nudge 只送 `/compact`，不會走到這裡 — 錯了的代價：無
- Ruling: 第 6 步框是輸入框草稿而沒有提示時照舊按 Ctrl+S，不另外重看提示 — 這就是第 6 步預期的樣子 (暫存草稿回來了)，重看會讓每次成功的送出多等 2 秒；被蓋住的提示加上使用者剛好打字的組合沿用文件既有的「提示被通知列蓋住時照樣按」 — 錯了的代價：提示被蓋住而使用者剛好在打字時蓋掉暫存草稿 (既有風險，沒有變大)

## 決策 (review 第 1 輪)

- Ruling: 框空時不論提示都按一次 Ctrl+S，保留 (controller 裁決) — spec 的分支照框的內容分，框空那支的理由 (空的暫存位在空框按 Ctrl+S 沒有作用) 與提示無關，「判斷不出來」指框裡有字而看不到提示、或框讀不懂 — 錯了的代價：同 Ruling「到期時框是空的就按一次 Ctrl+S」
- Ruling: 第 6 步暫存草稿沒回來時不叫回，保留 (controller 裁決，ticket 的「並叫回」是 ticket 寫錯) — 「框空、暫存位是暫存草稿」已經是第 6 步要的結果，叫回會讓輸入框草稿接在暫存草稿後面，或多一段要再存回去的空隙 — 錯了的代價：無
- Ruling: 框裡有字、提示還在而有被擋下的 prompt 時先比對，相同就重送 — 等待期間被擋下的 prompt 放回框裡時，nudge 暫存的草稿也留在暫存位、提示還在，跟打字無法從框分辨 — 錯了的代價：無 (相同才按 Enter，跟舊行為一樣)
- Ruling: Ctrl+S 之後那次看框照第一次看框的分派處理，只有仍是空框才算暫存位也空 — 這段期間排進來的訊息、claude 結束都要照原規則 — 錯了的代價：無
- Ruling: 提示重看也套在 `readable=0` 的草稿與比對不同的被擋下的 prompt — 跟讀得完整的草稿同樣會被蓋住的提示誤導 — 錯了的代價：背景程序多等最多 2 秒
- Ruling: 第 6 步框空時不論提示都問判斷函式 — 提示被蓋住時暫存草稿可能還在路上，馬上放行會讓輸入框草稿接在它後面 — 錯了的代價：只在提示被蓋住時多等 2.5 到 4 秒
- Ruling: 第 6 步 `typed` 的說明寫出輸入框草稿的備份 (`smart-compact-draft-sent.*.json`)，改成「先把框裡的字送出或移走再按 Ctrl+S」 — 框裡同時有使用者的字和輸入框草稿，清空框會一起刪掉 — 錯了的代價：無
- Ruling: 第 6 步等判斷函式時不算暫停 (`SEND_SETTLING`：框已離開「繼續」而暫存草稿可能還會回來時，不因超過 `SMART_COMPACT_SEND_GRACE_SEC` 暫停)，對話框、讀不懂與「繼續」還在框裡照舊暫停 — 「繼續」已經送出，暫停會讓 `smart-compact status` 短暫顯示「繼續」送不出去；改動只在暫停條件多一個判斷 — 錯了的代價：這幾秒每 0.05 秒讀一次畫面 (原本暫停後 0.5 秒)，最多約 80 次讀取

## 決策 (review 第 2 輪)

- Ruling: 提示下跟被擋下的 prompt 比對時，框裡有貼上或圖片佔位符就不算相同 — 比對函式不看佔位符的內容，任何佔位符都比得上 prompt 的任一段貼上或任一張圖，compact 期間使用者貼的一段會被當成 prompt 送出 — 錯了的代價：整段是貼上內容的 prompt 在提示下要使用者自己重送 (有副本)
- Ruling: 第 6 步看過「框空、沒有提示」之後框裡出現字時，按 Ctrl+S 前每 0.5 秒重看提示、最多 2 秒，看到就照 `typed`；仍看不到時只有字跟第 4 步讀過的暫存草稿一致才按，沒有可比對的就不按 (controller 裁決) — spec「仍判斷不出來就不按鍵」；不按的代價只是輸入框草稿接在暫存草稿下面 (沒有字遺失)，按錯會蓋掉暫存草稿 — 錯了的代價：提示被蓋住而暫存草稿真的回來 (忙著、第 4 步沒讀到它) 時，輸入框草稿接在它下面
- Ruling: 等判斷函式時解除先前的暫停 — 第 6 步先暫停 (「繼續」的 Enter 晚被讀到、對話框) 再進入等待時，狀態檔會一直說「繼續」送不出去 — 錯了的代價：無
- Ruling: 第 6 步說明裡的備份路徑由 hook 跟記號一起寫進 `smart-compact-send-backup`，控制端只採用記號相同的那份，沒有就寫明這次沒有備份 — 取最新的檔案在這次備份寫入失敗時會指到舊草稿 — 錯了的代價：session 目錄多一個小檔 (控制端讀完就刪)
- Ruling: 提示下比對不是 `differs` 時說明寫出實際的比對結果；`unsure` 時 `interrupted=1` 補一行「繼續」沒送出 — 說明要跟實際狀態一致 — 錯了的代價：無

## 決策 (review 第 3 輪，覆蓋前幾輪對第 6 步按 Ctrl+S 條件的寫法)

- Ruling: 第 6 步只有在能確定框裡的字就是暫存草稿時才按 Ctrl+S，其他任何不確定都不按；被擋下的 prompt 也只有能確定框裡就是它時才按 Enter (controller 裁決) — 不按的代價是輸入框草稿接在暫存草稿下面、或 prompt 要自己重送 (都有副本，沒有字遺失)，按錯的代價是暫存草稿被蓋掉或使用者的字被送出 — 錯了的代價：提示被蓋住時常常要使用者自己整理框
- Ruling: 看過「框裡有字、提示還在」也算看不準 (跟「框空、沒有提示」同一個旗標)，「框空、提示還在」不算 — 前者剛剛才證明框裡的字是使用者打的；後者是忙著時暫存草稿正常回來前的樣子，算進去會讓它們全部不按 — 錯了的代價：無
- Ruling: 跟第 4 步比對只用完整讀到的暫存草稿 (沒有超出框高、沒有佔位符)，逐列比原文 — 只讀到可見部分時，新打的字剛好等於可見部分就會誤按 — 錯了的代價：第 4 步讀不全的暫存草稿在提示被蓋住後回來時不按
- Ruling: 重看提示時框空了或提示出現，交回原本的等待 (判斷函式) — 重看本身不保證「繼續」的 hook 已結束、框已靜止 — 錯了的代價：多等一輪判斷
- Ruling: 佔位符辨認抽成一個函式與一個常數，跟寬鬆比對用同一套 (拿掉空白與換行後辨認貼上、圖片、Truncated text、Team setup guide)，暫存過草稿之後只要框裡有佔位符就不按 Enter，不論提示，讀框失敗也當成有 — 比對函式把任何佔位符當成符合，硬切的佔位符原本認不出 — 錯了的代價：prompt 有貼上內容時，暫存過草稿的收尾不再自動重送 (`fol-prompt-pasted-restored` 改了期待)

## 決策 (review 第 4 輪)

- Ruling: 第 4 步完整讀到暫存草稿時，第 6 步不論旗標都逐列比對，比不上不按；等待中看到對話框或讀不懂的框也設旗標 — 提示被蓋住與打字落在同一個看框間隔，或框讀不懂的期間提示被蓋住，旗標原本都是 0 而直接按 — 錯了的代價：無 (閒著時暫存草稿原樣回來，比得上)
- Ruling: 第 4 步沒有完整讀到暫存草稿 (忙著，第 6 輪起也包括超出框高、有佔位符、讀不到)、旗標是 0 時，第 6 步照舊在「框空、提示在」一步變成「有字、沒提示」時按 Ctrl+S (controller 裁決，第 3 輪原則的例外，docs 寫明) — 叫回會同時填框並清掉提示，這就是暫存草稿回來的訊號；改成一律不按的話每次忙著送出都要使用者自己分開兩段 — 錯了的代價：提示被蓋住與使用者打字或貼上落在同一個 0.05 秒的看框間隔內時蓋掉暫存草稿
- Ruling: `how=now` (沒有暫存過草稿) 照舊用寬鬆比對佔位符，第 3 輪「佔位符一律不按 Enter」只套在暫存過草稿之後的收尾 (controller 裁決) — 沒有暫存時框裡不會有別的來源的佔位符 — 錯了的代價：使用者在 compact 期間把 prompt 裡的一段貼上換成另一段時，Enter 送出新的那段
- Ruling: 暫存過草稿之後，被擋下的 prompt 下面有藏起來的列 (`↓ N more`) 也判成 `tall` — 寬鬆比對不看藏在下面的列，那裡可能是 compact 期間接在後面打的字 — 錯了的代價：游標停在上面而 prompt 很長時要使用者自己按 Enter 重送 (prompt 就在框裡，沒有另存副本)
- Ruling: 第 4 步的完整性與佔位符用同一次讀框判斷，重看後最後一次讀框也看提示 — 兩次讀框之間畫面可能不同；最後一次看到提示表示暫存位有東西，要回去等 — 錯了的代價：無

## 決策 (review 第 5 輪，第 6 輪修正)

- Ruling (第 6 輪，取代第 5 輪的第 1 條)：第 4 步沒有完整讀到暫存草稿時 (忙著沒看到它回來，或看到了但超出框高、有佔位符、讀不到)，旗標為 0 時照舊按 Ctrl+S，這是裁決 7 的同一個例外；旗標為 1 (看過不準的樣子) 時，沒有完整的暫存草稿可比對就不按。第 4 步完整讀到時一律比對 (controller 裁決) — 第 5 輪改成「看到了但讀不全就不按」會讓閒著時太高或有貼上的暫存草稿每次成功的送出都把輸入框草稿接在下面，這是每次都看得到的害處；要擋的風險跟裁決 7 為忙著保留的完全相同，「框空、提示在」一步變成「有字、沒提示」是暫存草稿回來的訊號這個理由對閒著而讀不全的一樣成立 — 錯了的代價：提示被蓋住與打字落在同一個 0.05 秒間隔的風險，多涵蓋「閒著而暫存草稿讀不全」的送出

## Review Focus

- **compact 中在框裡打字** (實測唯一留在暫存位的情況)：背景程序不按 Ctrl+S，紀錄寫明怎麼叫回。測試列 `fol-typed-during-compact`、nudge 的 `nudged-stash-typed`，e2e `nudge-stash-typed-during-compact`
- **空框按 Ctrl+S 的時機**：只在 2 秒到期、按之前再看一次還是空的才按 (`fol-not-back-popped`、`nudged-stash-not-back-popped`)。框在等待中變成輸入框草稿 (晚回來) 時不按 (`fol-draft-restored` 系列沿用)
- **第 6 步不再空等**：`cont-send-stash-stays` 在約 4 秒內結束，回傳 0，紀錄說「繼續」送出了、暫存草稿在暫存位
- **提示暫時看不到**：差異框重看提示 (`fol-hint-late`、`nudged-stash-hint-late`)；第 6 步空框沒有提示時照舊算完成、不按鍵 (`cont-send-hint-hidden`)
- **過期的 nudge 草稿檔**：`nudged-other-round`、`nudged-old-stamp` 改成會留紀錄

---

### Task 1: 強制流程與 nudge 的收尾

**Files:** `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh`、`tests/smart-compact-draft-restore.sh`

- [ ] 紅：新增 `fol-not-back-popped`、`fol-not-back-nothing`、`fol-typed-during-compact`、`fol-hint-late`、`fol-prompt-typed`；nudge 的 `nudged-stash-not-back-popped`、`nudged-stash-typed`、`nudged-stash-hint-late`；改 `nudged-other-round`、`nudged-old-stamp` 的期待
- [ ] 綠：`__forced_restore_class`、改寫 `__forced_after restore` 的等待、空框 Ctrl+S、`typed` 的紀錄、差異框重看提示、過期草稿檔交給背景程序
- [ ] 舊列裡依賴「沒回來就不按鍵」的 (`fol-continue-empty`、`fol-prompt-not-restored*`) 改成暫存位真的空了 (拿掉模型的暫存)，期待多一個 C-s

### Task 2: 第 6 步送「繼續」

**Files:** `ansible/roles/claude_code/files/smart-compact-input-field.sh`、`hooks/smart-compact-forced.sh`、`tests/smart-compact-send-draft.sh`

- [ ] 紅：`cont-send-stash-stays` (框空、提示在：回傳 0、不按第二個 C-s、幾秒內結束、紀錄不說沒送出)、`cont-send-typed` (框裡有字、提示在：不按 C-s、紀錄寫在暫存位)、`cont-send-hint-hidden`
- [ ] 綠：`__send_look` 記下這個樣子從何時開始 (`SEND_SAME_SINCE`)、第 5 步記 Enter 的時間、`__send_left_text_back` 加 `SEND_STASH_SETTLED`、`SEND_STASH_RESULT`；強制流程 `__forced_cont_settled` 與 rc 0 的紀錄

### Task 3: e2e、spike、文件

- [x] e2e `nudge-stash-typed-during-compact`：compact 期間 (`compact_delay`) 在框裡打字，compact 完框裡是打的字、紀錄寫明草稿在暫存位，清空框再按 Ctrl+S 叫回原本的輸入框草稿
- [ ] spike 搬到 `docs/superpowers/spikes/2026-12-23-stash-restore-after-send.md` (腳本一起放在同名目錄)
- [ ] `docs/smart-compact.md`：收尾段、第 6 步、「繼續」的「等記號被拿走」改寫、nudge 的過期草稿檔、常數表

## 執行紀錄

- e2e 原本打算從強制流程測 (`forced-draft-typed-during-compact`)，實跑發現兩條強制流程的路都碰不到「閒著時 Ctrl+S 暫存再 compact」：由工具事件觸發時 `/compact` 排在回合後面，排隊的當下暫存草稿就回來了 (spike 附帶的一點)；由 prompt 觸發時框是空的，根本沒有暫存。nudge 送的是閒著的 session，所以改用 nudge 測，背景程序與強制流程是同一段
- 模型 (`tests/lib/cc-box.sh`) 的 Ctrl+S 在空框叫回暫存時，暫存提示原本留著，跟 Claude Code 不同 (spike 的時間軸：叫回後提示就換掉)，新規則會把它讀成「框裡有字、提示還在」，所以一起改成提示跟著消失
- 第 6 步的判斷函式要排除輸入框草稿自己的 hook：它在「繼續」的 Enter 之前就開始、一直等放行，只用「Enter 後 0.5 秒內開始」當上限的話永遠算成還有 hook 在跑。`__forced_hook_running` 加了選填的下限 (Enter 前 20 ms)
- `nudged-other-round`、`nudged-old-stamp`、`fol-typed-during-compact`、`fol-prompt-typed` 寫好時實作已經先寫了，沒有先看到紅
