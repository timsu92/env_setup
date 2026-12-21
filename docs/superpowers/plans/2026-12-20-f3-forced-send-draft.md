# F3：強制流程在暫存位被占用時改成送出輸入框草稿

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 強制流程遇到「框裡有輸入框草稿、暫存位又有暫存草稿」時，替使用者送出輸入框草稿，由 entry hook 認出並擋下，中間把暫存草稿存回暫存位、送出 `/compact`，不再清框再打回。

**Architecture:** 送出流程寫成函式庫裡一個可重用的函式 `__send_draft` (控制端，七步)，hook 端是 entry (`hooks/smart-compact.sh`) 在分派兩個流程之前呼叫的 `__send_draft_hook`，兩者靠 session 目錄裡的三個檔案 (記號、拿走的記號、放行) 溝通。強制流程只換掉「有暫存提示」那一支，框是空的與沒有暫存提示的做法不動。nudge 還在用的清框、掃描、鎖與草稿檔欄位留給 F4。

**Tech Stack:** bash、tmux、Docker (hook 全套、e2e)

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md (〈暫存位被占用時的新流程〉〈hook 怎麼認出輸入框草稿〉〈拿掉的東西〉〈Testing Decisions〉)
**Ticket:** #133
**Base:** b04ffab (`origin/feat/130-send-draft-tmux`)

## Acceptance criteria (ticket 原文)

- [ ] e2e 情境：單行、多行、`[Pasted text]`、圖片、兩者混合 × 閒著與忙著，加上暫存位本來就空、hook 等待中回合結束。每個情境確認輸入框草稿原樣回到框裡、暫存草稿在暫存位、沒有送給 model、`/compact` 有執行
- [ ] e2e 情境：框不符預期 (例如對話框開著) 時暫停，處理後繼續；逾時時 block、輸入框草稿沒有送出
- [ ] hook 測試列：記號之後第一則才擋、handback 放行且不拿走記號、使用者在流程中自己送的 prompt 照現有規則、逾時 block、備份寫入
- [ ] 暫存草稿跟輸入框草稿一字不差時照暫停與逾時處理，有測試列
- [ ] 拿掉的程式與測試列都清乾淨，Docker hook 全套與 e2e 通過
- [ ] `docs/smart-compact.md` 裡強制流程的草稿處理段落改寫

## Global Constraints

- 每次輪詢與穩定判斷的間隔 0.05 秒 (`SMART_COMPACT_SEND_POLL_SEC=0.05`)，不在框裡顯示 spinner
- hook 等控制端最多 120 秒 (`SMART_COMPACT_SEND_WAIT_SEC=120`，測試可用環境變數縮短)，逾時一律 block
- handback (`<task-notification>`、`<agent-message` 開頭，`__is_handback`) 一律放行，不拿走記號
- 被擋下的 prompt 送回的比對與圖片還原是 F6 (#136) 的範圍：`__forced_after`、`__forced_box_compare`、`__forced_expand`、`__pasted_*`、`__box_render` 不動
- nudge (`__round_nudge`) 還在用的 `__box_plan`、`__box_clear*`、`__box_tall_*`、`__box_lock`、`__box_retype_send`、`__box_settle_stash`、`__box_draft_*`、`__draft_save` 不動，留給 F4
- 只在 Docker 跑測試；程式碼註解只寫現在的限制

## Interfaces (給 F4、F5)

```
__send_draft <text> <backend words...>
```
- 前提：框是 `draft`。呼叫端已決定要走送出流程 (框裡有字、暫存位被占用)
- 環境：`SEND_DIR` (記號檔放的目錄，也就是被送的那個 session 的目錄，必填)；`SEND_ON_PAUSE` (選填，函式名，暫停時以 `1`、恢復時以 `0` 呼叫一次)
- 第 1 步也會確認草稿不以 `/` 開頭，超出框高度時移游標讀第一列 (`__box_slash_first`，F4 的 nudge 呼叫 `__send_draft` 前也該用 `__box_look` 或它判斷)
- 回傳：`0` 七步都完成，`<text>` 已送出、hook 已放行；`1` 還沒按任何鍵 (框不是 `draft`、草稿以 `/` 開頭、記號寫不進去)，呼叫端可以重新判斷；`2` 已送出輸入框草稿但 `<text>` 沒有送出；`3` `<text>` 打進框裡但沒有送出 (剩下的部分能清就先清掉)；`4` `<text>` 送出了，但它叫回的暫存草稿存不回暫存位，留在框裡 (草稿接在下面放回、暫存位空的)。2 到 4 都已寫放行檔，草稿一定被擋下
- hook 拿走記號之後，回傳前會等它結束 (最多 1 秒)，所以呼叫端回傳後看到的框就是之後的樣子。2 到 4 之後呼叫端要重新看框，不能直接重試
- 不能在**被送的那個 session** 的 `UserPromptSubmit` hook 裡呼叫 (草稿的 hook 要等它結束才會跑，2.1.346 實測 handback 的 hook 當控制端的情況，2.1.353 的 e2e 照這個限制通過)。從別的 session 的 hook 送 (F4 的 nudge) 不受限
- 離 hook 等待結束 (`SMART_COMPACT_SEND_WAIT_SEC`) 不到 2 秒時不再按鍵
- `<text>` 是 `/compact …` 或「繼續」都可以：第 6 步「框不再是 `<text>`」不成立就暫停，所以「繼續」被擋時不會按 Ctrl+S
- hook 端：`__send_draft_hook <session dir>`，entry 在 `UserPromptSubmit` 一開始呼叫，`0` 表示這則就是輸入框草稿、已輸出 block，entry 直接結束不跑兩個流程
- 檔案 (都在 `SEND_DIR`)：`smart-compact-send-mark` (控制端寫，內容 `<pid> <start> <epoch>`)、`smart-compact-send-taken` (hook 把 mark 改名過來)、`smart-compact-send-release` (控制端寫，內容同 mark)、`smart-compact-draft-sent.<時間>.XXXXXX.json` (hook 存的完整 payload，0600)

## 決策

- Ruling: 認出輸入框草稿放在 entry，在分派兩個流程之前 — 計畫流程也會處理 `UserPromptSubmit` (使用者的話接手、指令、`turn_start`)，兩個流程平行跑時各自去拿記號會互相搶，輸入框草稿本來就不是任何一個流程的 prompt — 錯了的代價：entry 多約 30 行，日後要搬回流程裡要改 entry 與測試
- Ruling: hook 除了放行與逾時，控制端程序不在 (pid 與啟動時間對不上) 時也立刻 block — 沒有人會再通知它，等滿 120 秒只會讓 session 卡住，結果一樣是 block — 錯了的代價：無 (三種結果都是 block)
- Ruling: 記號超過 `SMART_COMPACT_SEND_WAIT_SEC` 就當成過期刪掉，不拿 — Enter 沒有變成一則 prompt 時 (例如被選單吃掉) 留下的記號不能在很久以後擋掉使用者真的要送的 prompt — 錯了的代價：控制端卡超過 120 秒才按 Enter 時草稿會被送出，但控制端在按 Enter 前才寫記號，不會發生
- Ruling: 控制端放棄時，已經按過 Enter 就寫放行檔 (hook 之後一拿到記號就 block)，沒按過就刪記號 — 草稿的 hook 可能比控制端晚開始，記號不能讓它變成普通 prompt 送出 — 錯了的代價：無
- Ruling: 草稿第一列以 `/` 開頭時不送，當成看不懂的框 (等框的背景程序接手) — Enter 會執行 slash command (`/clear` 會清掉對話)，被 hook 擋下的 slash command 也不會放回框裡，草稿會不見 — 錯了的代價：那種草稿要等使用者改掉才 compact，`smart-compact status` 會顯示看不懂輸入框
- Ruling: 每一步先以 0.05 秒輪詢等 Claude Code 反應，超過 `SMART_COMPACT_SEND_GRACE_SEC=1` 秒還沒到預期的框就算不符預期：呼叫 `SEND_ON_PAUSE 1`，之後每 `SMART_COMPACT_SEND_PAUSE_POLL_SEC=0.5` 秒重看，回到預期再 `SEND_ON_PAUSE 0`。對話框、`unsure` 一看到就暫停 — 實測 Claude Code 每次反應最慢 32 ms (CPU 爭用下約 0.09 秒)，1 秒不會誤判 — 錯了的代價：暫停後最多慢 0.5 秒才繼續
- Ruling: 強制流程暫停時把自己的 pid 寫進 `box_wait_pid` (恢復時清回 0)，`smart-compact status` 的「看不懂輸入框，無法送指令」與 `__phase_expired` 都不用改；在等框的背景程序裡已經是它的 pid，所以不再動 — 沿用現有的那一列 — 錯了的代價：無
- Ruling: 框的比較用去掉空白的文字 (`__mux_box_text`)，狀態用 `BOX_QUEUED_OK=1` 的 `__mux_inputbox_state`，`Press up to edit queued messages` 當成空的 — 換行種類與軟換行在這裡不重要，只要知道框變了沒有 — 錯了的代價：暫存草稿跟輸入框草稿只差空白時走「一字不差」的暫停與逾時
- Ruling: 備份存 hook 拿到的整份 stdin JSON (prompt 與 attachments 都在)，一個草稿一個檔，不自動刪 — spec 要求「完整的 prompt (含圖檔路徑)」，原樣存最不會漏 — 錯了的代價：session 目錄多幾個小檔
- Ruling: 使用者在流程中自己送的 prompt 照現有規則 (`queued` 時放行並記 `ahead=1`，`waiting` 時擋下) — ticket 寫「照現有規則」 — 錯了的代價：無
- Ruling: 送出流程走完之後強制流程不寫 `smart-compact-draft` — 輸入框草稿由 Claude Code 放回，compact 之後沒有東西要比對；「繼續」照舊只打進空的框 (F5 再改) — 錯了的代價：無
- Ruling: 「暫存位本來就空」的 e2e 走現有的 Ctrl+S 路線並確認同樣的四件事 — spec 規定暫存位空著時照舊用 Ctrl+S — 錯了的代價：無
- Ruling: 「hook 等待中回合結束」只在控制端不擋著回合時會發生 (等框的背景程序)，e2e 用 clock-mode 讓啟動時看不懂框，背景程序送出草稿後 spy 再進 clock-mode 讓它暫停到回合的 `Stop` 之後 — `PreToolUse`/handback 的 hook 本身就是控制端，它沒結束回合不會往下走 — 錯了的代價：情境比較長
- Ruling (實作中追加): 由 `UserPromptSubmit` (prompt 或 handback) 啟動時不在 hook 裡送，交給等框的背景程序，它等 hook 結束後馬上送 — e2e 實測 Claude Code 在一個 `UserPromptSubmit` hook 還在跑時不執行別的 prompt 的 hook，草稿一直排在佇列裡，控制端等到逾時 — 錯了的代價：這段期間 `smart-compact status` 短暫顯示看不懂輸入框
- Ruling (第 1 輪): hook 先看放行檔，跟記號一樣就不論年齡一律 block。過期只限「沒有放行檔、控制端不在、超過等待時間」 — 草稿的 hook 可能被別的 UPS hook 推到控制端放棄之後，走過期路徑會把草稿送給 model — 錯了的代價：Enter 沒變成 prompt 時下一則 prompt 被擋一次 (放回框裡、有備份)
- Ruling (第 1 輪): 第 3、6 步框裡有字而暫存提示還在時不按 Ctrl+S，照暫停處理 — 提示還在代表暫存位沒被叫空，框裡是使用者的字，按下去會蓋掉暫存草稿。拿掉的 `start-draft-hint-retype-user-typed` 是同一條規則 — 錯了的代價：那次流程等到逾時、直接切帳號
- Ruling (第 1 輪): 放棄前清掉框裡的 `<text>` (剩下的是它的開頭才清)，離 hook 等待結束不到 2 秒不再按鍵 — 草稿接在 `/compact …` 後面放回時，使用者一按 Enter 就變成 compact 的指示 — 錯了的代價：控制端最多少等 2 秒
- Ruling (第 1 輪): hook 收到 TERM/HUP 時把記號放回去 — e2e 實測 Esc 會取消草稿的 hook 並再送一次同一則 prompt，那一次落到強制流程會被存成要重送的 prompt — 錯了的代價：別的原因的 TERM 之後下一則 prompt 被擋一次
- Ruling (第 1 輪): 第 1 步照樣允許排隊的訊息 (spec 寫「沒有排隊的訊息」) — 沿用 #106「`/compact` 排在使用者的訊息後面」，排隊訊息的 hook 在它按 Enter 時就跑完，不會搶記號 — 錯了的代價：無，closing-a-plan 時把 spec 第 1 步改寫
- Ruling (第 2 輪，coordinator 裁決 I3): 草稿超出框高度時照 `↑ N` 算出 Up 次數，只讀第一列再移回 (`__box_slash_first`，用 nudge 也在用的 `__box_view`/`__box_goto`)，以 `/` 開頭就當成看不懂的框。三個選項：(1) 維持現狀，`/clear` 這類內建指令會被執行，不經 hook (有具體害處)；(2) 這個做法；(3) 上橫線有 `↑` 就不送，推翻 spec「超出框高度照樣送」。選 2 兩者都避開 — 錯了的代價：移游標期間使用者剛好打字時，那一次當成看不懂的框；F4 要保留 `__box_view`/`__box_goto`
- Ruling (第 2 輪): e2e 一律載入 tmux role 的 tmux.conf (`extended-keys on`) — 使用者的機器就是這樣，extended keys 會改變 send-keys 送進 Claude Code 的方式 — 錯了的代價：e2e 的環境多一個變數，`E2E_TMUX_CONF=0` 可以關掉 (merge F6 後兩邊的開關合成這一個，F6 的 tmux.conf 情境改成不載入的對照組 `notmuxconf-*`)
- Ruling (第 3 輪): 移游標前要求相隔 0.3 秒兩次畫面一樣，否則一個鍵都不按 (照舊逐列掃描的保護)；移回後只比草稿內容與總列數，不比欄與捲動 — 使用者打字時字會落在游標移到的那一列；欄與捲動比不上就永遠不送，而 2.1.353 實測欄與捲動都會回到原樣 — 錯了的代價：使用者一直打字時那份高草稿不 compact (背景程序等它停)
- Ruling (第 3 輪): 放行了而沒被拿走的記號，放行 10 分鐘後清掉 (`SMART_COMPACT_SEND_RELEASE_TTL_SEC`) — 草稿的 hook 不會晚那麼久，使用者幾小時後的 prompt 不能被擋 — 錯了的代價：草稿的 hook 晚超過 10 分鐘才到時會被當成普通 prompt
- Ruling: 閒著的情境由背景 shell 的 `<task-notification>` 觸發 (handback 的 `UserPromptSubmit`) — 閒著時沒有 tool 事件，只有 prompt 或 handback 能啟動強制流程，而使用者的 prompt 送出後框是空的 — 錯了的代價：無

## Review Focus

| 情況 | 測試列 |
|---|---|
| 草稿的 hook 在控制端放棄之後才到 (記號留著、放行檔已寫)：立刻 block，不送出 | `smart-compact-send-draft.sh`：`hook-release-before-take` |
| 控制端死掉：hook 不等 120 秒就 block | `hook-control-gone-blocks` |
| 過期的記號：使用者之後的 prompt 照常處理 | `hook-stale-mark-ignored` |
| 草稿以 `/` 開頭：不按 Enter | `send-slash-draft-not-sent` |
| 送出後 hook 逾時：控制端不再按任何鍵 | `send-hook-timeout-no-keys` |

---

### Task 1：hook 端認出輸入框草稿 (`__send_draft_hook`)

**Files:**
- Modify: `ansible/roles/claude_code/files/smart-compact-input-field.sh` (新段落 `---- sending the draft ----` 的 hook 端與檔名)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact.sh` (UserPromptSubmit 先呼叫)
- Create: `tests/smart-compact-send-draft.sh` (加進 `tests/run`)

**Interfaces:**
- Produces: `__send_draft_hook <session dir>`；`__send_draft_files <dir>` 設 `SEND_MARK`、`SEND_TAKEN`、`SEND_RELEASE`

- [ ] **Step 1：測試列 (先失敗)**：透過 entry 送 `UserPromptSubmit`
  - `hook-first-after-mark-blocks`：有新鮮記號，`prompt=draft text` → 輸出 `{"decision":"block",…}`、記號改名成 taken、寫 release 後 0.2 秒內結束；state 沒有被兩個流程動到
  - `hook-handback-passes-keeps-mark`：`<task-notification>…` → 沒有 block、記號還在
  - `hook-second-prompt-normal`：taken 之後的下一則 prompt 照流程處理 (`queued` 時放行並記 `ahead=1`)
  - `hook-timeout-blocks`：`SMART_COMPACT_SEND_WAIT_SEC=1`、控制端活著不放行 → 約 1 秒後 block
  - `hook-control-gone-blocks`、`hook-release-before-take`、`hook-stale-mark-ignored` (見 Review Focus)
  - `hook-backup-written`：`smart-compact-draft-sent.*.json` 是 0600、內容是整份 payload (含 `attachments`)
- [ ] **Step 2：Docker 跑，確認 FAIL**
- [ ] **Step 3：實作**
- [ ] **Step 4：Docker 跑 PASS，commit** `feat(claude): the entry hook blocks the draft sent after the mark (#133)`

### Task 2：控制端七步 (`__send_draft`) 與強制流程接上

**Files:**
- Modify: `smart-compact-input-field.sh` (`__send_draft`、`__box_look`)
- Modify: `hooks/smart-compact-forced.sh` (`__forced_draft_plan` 改用 `__box_look`；`__forced_act` 的 `retype` 換成 `send`；`__forced_sent` 拿掉清框再打回的訊息；`__forced_send_pause`)
- Modify: `tests/lib/cc-box.sh` (模型：`$CC/hook` 設定時，送出一般 prompt 會在背景跑 hook，閒著時叫回暫存、忙著時排隊，block 時放回框裡)
- Test: `tests/smart-compact-send-draft.sh`、`tests/smart-compact-draft.sh` (刪掉暫存提示下清框再打回、超出框高度、逐個 Ctrl+U、遇到 placeholder 就等的列，改寫成送出流程)

**Interfaces:**
- Consumes: Task 1 的 hook 與檔名
- Produces: `__send_draft` (見上面 Interfaces)；`__box_look <backend words...>`：`BOX_PLAN` 是 `none`、`stash` 或 `send`，`stash` 時照舊填 `BOX_DRAFT_ROWS`/`BOX_DRAFT_READABLE`；回傳 0 決定了、2 現在不行 (對話框)、1 看不懂 (含 `/` 開頭的送出)

- [ ] **Step 1：測試列 (先失敗)**：強制流程 `PreToolUse`，框是草稿加暫存提示，模型裡有暫存
  - `send-busy-single`：按鍵順序 `<CR>`、`/compact`、`<CR>`、`C-s`；最後框是草稿、暫存是原本的暫存草稿、草稿沒有被放行 (`sent` 檔沒有它)、phase `queued`、沒有 `smart-compact-draft`
  - `send-idle-single`：閒著 (送出叫回暫存)：`<CR>`、`C-s`、`/compact`、`<CR>`、`C-s`
  - `send-busy-multiline`、`send-busy-placeholder` (框裡有 `[Pasted text #1 +5 lines]`，不再等)
  - `send-stash-equals-draft`：`SMART_COMPACT_SEND_WAIT_SEC=2`，閒著且暫存跟草稿一樣 → 只按了第一個 `<CR>`，hook 逾時 block，直接切帳號，草稿沒有送出
  - `send-pause-status`：第 3 步時開對話框 → `box_wait_pid` 是 hook 的 pid，`smart-compact status` 有「看不懂輸入框」，關掉之後完成、`box_wait_pid=0`
  - `send-slash-draft-not-sent`、`send-hook-timeout-no-keys`
- [ ] **Step 2：Docker 跑，確認 FAIL**
- [ ] **Step 3：實作，刪掉只給強制流程清框再打回的程式與 `smart-compact-draft.sh` 對應的列**
- [ ] **Step 4：Docker hook 全套 PASS，commit** `feat(claude): the forced flow sends the draft when the stash is taken (#133)`

### Task 3：e2e 情境

**Files:**
- Modify: `tests/roles/claude_code/smart-compact-e2e/scenarios.sh`、`lib.sh` (假 xclip、背景 shell 的 handback)

- [ ] 情境 `send-draft-{single,multi,paste,image,mixed}-{busy,idle}`、`send-draft-no-stash`、`send-draft-turn-ends`、`send-draft-pause`、`send-draft-timeout`。每個確認：框是原本的輸入框草稿 (placeholder 編號也一樣)、暫存位是原本的暫存草稿 (Ctrl+S 叫出來比)、request log 沒有草稿與暫存草稿、compact 一次。取代 `hint-retype*`、`forced-overflow-draft` 裡有暫存提示的情境
- [ ] 先在 base 上跑新情境確認 FAIL，再在 branch 上 PASS；全部 e2e 跑一次
- [ ] commit `test(claude): e2e of sending the draft when the stash is taken (#133)`

### Task 4：文件

- [ ] `docs/smart-compact.md`：〈框裡有草稿時先暫存再 compact〉改寫成「沒有暫存提示：Ctrl+S」與「有暫存提示：送出輸入框草稿」，刪掉清框再打回、超出框高度、讀不出完整原文就等的段落；〈函式庫〉表、〈hook 靠打字進輸入框〉、故事 2 步驟 2 的「spec F 會改寫」只在這張處理完的地方拿掉
- [ ] commit `docs(claude): the forced flow sends the draft when the stash is taken (#133)`
