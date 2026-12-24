# F13：nudge 遇到 copy mode 跳過這一圈，閒置滿才退出再送

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 等待中的 gate 替閒置的 session 送 `/compact` (nudge) 時，對方的 pane 停在 tmux 的 copy mode 就跳過這一圈，不送鍵、不記 `sent`。閒置計時記在對方的 session 目錄，所以不論下一圈是哪個 gate 來看都接著算。從使用者最後一次操作起滿 `SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC` 之後的那一圈，才退出 copy mode 並照常送。

**Architecture:** `__round_nudge` 把 `local BOX_LEAVE_COPY_MODE=1` 改成 `idle`，每個候選看框前把 `BOX_COPY_MODE_DIR` 設成那個候選的 session 目錄。F12 的 `__mux_inputbox_state` 在使用者還沒閒置時回 `unsure`，nudge 對 `unsure` 本來就什麼都不做、下一圈再看。之後的步驟 (`__box_look`、Ctrl+S 之後等框變空、脫離的背景程序裡的 `__send_draft`) 繼承同一組設定，所以送到一半才進入的 copy mode 也照 F12 的規則等，不把使用者踢出去。

**Tech Stack:** bash、tests/fakes/tmux、tests/lib/cc-box.sh、smart-compact e2e (真 tmux + 真 Claude Code)

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md，以及 #130 的 2026-12-23 修訂留言〈tmux 的 copy mode：一律先等，使用者閒置才退出〉
**Ticket:** #149
**Base:** 23ad489

## Acceptance criteria (ticket 原文)

- [x] 測試列：在 copy mode 時不送也不記；計時由兩個不同的 gate 接手時接著算；閒置滿之後退出並送；對方使用者中途有操作時重新計時
- [x] e2e：被 nudge 的 session 在 copy mode，使用者持續捲動時這一輪一直等它，停下滿閒置時間後被送 `/compact`
- [x] 文件故事 10 nudge 的步驟 4 改寫，Docker hook 全套與 e2e 通過
  - 文件裡 nudge 是故事 11 (〈閒置而 cache 還熱的 session 由等待中的 session 送 `/compact`…〉)，ticket 的「故事 10」指的是它

## Global Constraints

- 測試只在 Docker 裡跑，全套 hook 測試與 e2e 包在 `flock …/heavy-docker.lock` 裡，平行度最多 `-j 4`
- 不減少既有測試覆蓋。文件與測試的 email 只用 example.com
- 只改 nudge。強制流程 (F12 已改)、計畫流程 (F14 #150)、`smart-compact status` 不動

## 決策

- Ruling: 整個 `__round_nudge` 都用 `idle`，不只挑候選時的那一眼 — spec 的修訂是「看框時在 copy mode 就等，使用者閒置才退出」，不分哪一步；看完到送鍵之間才進入 copy mode 的使用者，用 `=1` 會被立刻踢出去，正是 spec 要拿掉的行為。之後的步驟都已經會處理 `unsure` (`__box_look` 回 1 就跳過這一圈) 或已經有 F12 的 copy mode 等法 (`__box_cleared`、`__send_draft`) — 錯了的代價：Ctrl+S 之後的 1 秒內使用者剛好進入 copy mode 並一直操作時，gate 停在 `__box_cleared` 最多 `SMART_COMPACT_SEND_COPY_MODE_MAX_SEC` (600 秒) 才回到下一圈，這段期間它不會注意到這一輪結束
- Ruling: `BOX_COPY_MODE_DIR` 是被 nudge 的 session 的目錄 (`pick_dir[i]`)，在每個候選看框前設 — 計時要跟著被看的 pane，換別的 gate 來看時才接得上；用 gate 自己的 `SDIR` 會讓每個 gate 各算各的，gate 一換就從頭算 — 錯了的代價：無
- Ruling: 被跳過的這一圈不記 `sent` 也不記 `skipped`，這一輪照常等它 — 跟對話框、排隊訊息的處理一樣 (步驟 4 的「什麼都不做也不記，下一圈再看」)；記 `skipped` 會讓這一輪不等一個只是在看畫面的 session，它的 cache 就白白在切帳號後全價重讀 — 錯了的代價：使用者一直在 copy mode 裡操作時，這一輪等它到 cache 冷掉 (cache 冷掉之後點名就不再等它)
- Ruling: cache 快冷掉的 session 也照樣等閒置，不提早退出 — spec 沒有為 cache 快冷掉開例外，「使用者在操作就不退出」優先；快冷掉的門檻 (TTL 的 18%，1 小時是 10.8 分鐘) 比閒置時間 (120 秒) 長很多 — 錯了的代價：5 分鐘 TTL 的 cache (門檻 54 秒) 在使用者停手後的 120 秒內可能冷掉，這時 compact 已經省不到用量
- Ruling: 被 filter 掉 (例如還在等正在工作的 session) 的那幾圈不看框，閒置計時也不前進 — 看框只在決定要送時做，多看一次就是多一次 tmux 呼叫；之後第一次看時，計時若已經 `SMART_COMPACT_TMUX_COPY_MODE_STALE_SEC` 以上沒人看就從頭算 (F12 的規則) — 錯了的代價：從「等別人」變成「可以送」之後，最多多等一個閒置時間
- Ruling (修正第 1 輪，controller 裁決，取代第一條的代價): Ctrl+S 暫存並送 `/compact` 也交給 `__round_nudge_spawn` 起的脫離背景程序，跟送出輸入框草稿同一條路 — gate 自己等 copy mode 時，佔住的 `sent` 120 秒就過期，而暫存這條路沒有背景程序的 pid 檔，別的 gate 會再挑中同一個 session，兩邊都可能打 `/compact`；gate 所屬的 session 也多卡最多 600 秒 — 錯了的代價：無 (gate 不再等框)
- Ruling (修正第 1 輪，第 2 輪修訂說明): 背景程序在 Ctrl+S 之後等 copy mode 到 `SMART_COMPACT_SEND_COPY_MODE_MAX_SEC` 上限時，不打 `/compact`，草稿檔留著，在對方的 `smart-compact-restore.log` 寫明草稿在暫存位與怎麼叫回；佔住 120 秒早已過期、pid 檔也隨背景程序結束刪掉，所以之後某一圈照步驟 4 重看框，使用者閒置或離開 copy mode 後在空框打 `/compact`，那次 compact 的收尾拿留著的草稿檔叫回草稿 (只在確定時按 Ctrl+S，使用者已自己叫回時只比對) — 改成 `skipped` 並刪草稿檔會讓草稿留在暫存位卻沒有紀錄 — 錯了的代價：使用者一直沒照紀錄叫回、這個 session 也一直沒 compact 時，草稿檔一直留著，直到下一次 compact 的收尾把它當成較早一輪的檔案用掉
- Ruling (修正第 2 輪): 背景程序在打 `/compact` 的前一刻確認登記板還是佔住時那一輪，不是就不打 — 這一輪結束代表不再需要切帳號，這時 compact 只白花用量；暫存那條路在框仍讀成空時再按一次 Ctrl+S 叫回草稿，這是 `__box_stash_send` 與強制流程在最後一眼不讓打字時 (`BOX_BEFORE_SUBMIT` 失敗) 既有的做法，使用者回到 nudge 之前的樣子；框讀不清楚時不按 (F11 只在確定時按)，草稿留在暫存位並寫紀錄。送出草稿那條路用 `SEND_ALIVE`，只在打 `/compact` 前判斷一次並記住答案，因為更早放棄會讓叫回的暫存草稿留在框裡，之後再改答案會讓 `__send_clear_text` 清不掉已打進去的 `/compact` — 錯了的代價：判斷與打字之間這一輪才結束時，`/compact` 照樣送出 (一次多餘的 compact)
- Ruling (修正第 3 輪，controller 第 3 輪裁決修訂): 這一輪結束時叫回草稿的 Ctrl+S 只在框讀成 `empty` 時按 (截下的行完整與否都按，空框裡沒有東西會被蓋掉)；截下的行完整時，按完 1 秒內框裡沒有暫存提示、沒有溢出或佔位符、每一列跟截下的行一字不差 (第 5 輪：原本去掉空白比，Ctrl+S 被吃掉而使用者剛好打了只差空白的字時會誤判) 才算叫回；其他情況 (含讀不完整而無法比對) 不算叫回，完整時存副本、restore log 寫出路徑與叫回方法 (按過就寫明已按過)、草稿檔留著 — `placeholder` 也可能是游標在行首的使用者文字，按了會蓋掉暫存位裡的草稿；沒確認就刪草稿檔，按鍵被吃掉時草稿只剩暫存位一份且沒有紀錄 — 錯了的代價：讀不完整的草稿已經回到框裡時，restore log 仍多一行提醒
- Ruling (修正第 3 輪): 送出草稿那條路在 `/compact` 的 Enter 前用 `SEND_BEFORE_CR` 再讀一次登記板 (不改 `SEND_ALIVE` 記住的答案，`__send_clear_text` 才清得掉 `/compact`)；Ctrl+S 那條路打完字到 Enter 只等最多 3 秒、不受 copy mode 延長，所以不加 — 錯了的代價：那 3 秒內這一輪才結束時多一次 compact
- Ruling (修正第 6 輪): 截下的行含佔位符 (`__rows_have_placeholder`：圖片、截斷文字、貼上等) 時，在這一輪結束的叫回裡當成讀不完整：空框照樣按一次 Ctrl+S，但不算叫回、草稿檔留著、不存副本，log 寫明已嘗試叫回而草稿含佔位符 — `BOX_DRAFT_READABLE` 只排除貼上佔位符，標籤列相同不代表底下的圖片或內容回來了，副本也只會存到標籤 — 錯了的代價：含佔位符的草稿已經回到框裡時，restore log 仍多一行提醒

## Tasks

- [x] Task 1 (TDD)：`tests/smart-compact-round-hooks.sh` 的 `nudge-copy-mode` 列改寫成 F13 的行為，並加上 AC 的四件事。閒置時間調成 1 秒左右，兩個 gate 用 `SMART_COMPACT_SELF=sidA` 與 `sidC` 區分
  - `nudge-copy-mode-skips`：第一圈不送鍵 (沒有 cancel、沒有 `/compact`)、登記板沒有 sidB、這一輪仍等 sidB、計時記在 sidB 的目錄
  - `nudge-copy-mode-other-gate`：sidA 看過之後過了閒置時間，由 sidC 來看就退出並送 (計時若跟著 gate，sidC 的第一眼只會開始計時)
  - `nudge-copy-mode-idle-sends`：退出時只有一次 cancel，接著 `/compact` 與 Enter，記 `sent`，計時紀錄刪掉
  - `nudge-copy-mode-restarts`：中途改變 copy mode 游標，從變化起不到閒置時間的那一圈不送，滿了才送
  - `nudge-copy-mode-user-left`：使用者自己退出後的那一圈立刻送，不送 cancel
  - 實作：`__round_nudge` 改 `idle` 與每個候選的 `BOX_COPY_MODE_DIR`。commit `feat(claude): a nudge skips a pane in copy mode until its user is idle (#149)`
- [x] Task 2：e2e `nudge-copy-mode` (閒置時間 6 秒)：被 nudge 的 session 進入 copy mode，外面每秒跑一圈 nudge，使用者每 2 秒移動游標或框選持續 16 秒，這段期間仍在 copy mode、沒有 compact、登記板沒有它；停手後不早於閒置時間才退出，接著 compact 一次、不切帳號。commit `test(claude): e2e of a nudge waiting for copy mode (#149)`
- [x] Task 3：`docs/smart-compact.md` 故事 11 步驟 4、〈hook 靠打字進輸入框來 compact 與送「繼續」〉copy mode 段落最後的 nudge 對照、〈輸入框判斷不了時寧可不送〉的 copy mode 條目改寫。commit `docs(claude): a nudge waits for copy mode to go idle (#149)`
- [x] Task 4：merge `feat/130-send-draft-tmux` 的最新頭，Docker 全套 hook 測試與 e2e

## Review Focus

- **不在使用者操作時退出**：`__round_nudge` 與它啟動的背景程序裡，每一個看框的地方都經過閒置判斷，沒有地方還留著 `=1`
- **計時記在對方的目錄**：`BOX_COPY_MODE_DIR` 在每個候選看框前設成那個候選的目錄，背景程序繼承的也是同一個
- **跳過的那一圈什麼都不留**：登記板沒有 `sent`/`skipped`，沒有送任何鍵，也沒有 `smart-compact-draft`
- **gate 卡住的時間**：Ctrl+S 之後才進 copy mode 時 gate 等在 `__box_cleared` 的上限，見〈決策〉第一條
- **測試列不靠運氣**：閒置時間與 sleep 的間隔有足夠餘裕，不會因為 Docker 慢而時好時壞
