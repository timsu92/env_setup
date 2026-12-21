# F4：nudge 改用送出輸入框草稿的流程

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** nudge 替別的 session 送 `/compact` 時，框裡有輸入框草稿而暫存位被占用，改呼叫強制流程的 `__send_draft`，拿掉 nudge 的清框再打回、超出框高度的掃描與清除、遇到 placeholder 就跳過，以及只為它們存在的草稿檔欄位、函式與測試列。

**Architecture:** nudge 看框改用 `__box_look` (none、stash、send)，跟強制流程同一段。send 時照舊先在登記板鎖底下佔住 `sent`，放開鎖後以 `SEND_DIR=<對方 session 目錄>` 呼叫 `__send_draft "/compact <nudge 文字>"`，對方 session 的 entry hook (`__send_draft_hook`) 擋下草稿。send 不寫 `smart-compact-draft`，所以草稿檔只剩 `stash` 一種 mode，`retype`、`retype-pending`、`text=`、`saved=` 與它們在強制流程 `PostCompact` 的收尾一起拿掉。

**Tech Stack:** bash (hook、library)、Docker (hook 全套、e2e)

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md (〈暫存位被占用時的新流程〉「強制流程與 nudge 用同一套」、〈拿掉的東西〉、user story 10、23)
**Ticket:** #134
**Base:** 7a162ea (`origin/feat/130-send-draft-tmux`)

## Acceptance criteria

- [ ] nudge 用的是強制流程同一段程式，沒有另一份複製
- [ ] 測試列：nudge 遇到輸入框草稿加暫存草稿時，對方 session 的輸入框草稿原樣回到框裡、暫存草稿在暫存位、`/compact` 有執行
- [ ] nudge 的舊路徑與測試列拿掉，Docker hook 全套與 e2e 通過
- [ ] `docs/smart-compact.md` 的 nudge 草稿處理段落 (故事 11) 改寫

## 交接 (#134 的 F3 comment)

- 只剩 nudge 在用、要拿掉的：`__box_plan`、`__box_draft_write`/`__box_draft_read` 的 `text=`/`saved=`、`__box_cleared` 以外的逐個 Ctrl+U 清框 (`__box_rows`、`__box_send_keys`、`__box_rows_below`、`__box_clear`)、高框掃描與清除 (`__box_tall_*`、`__box_unchanged`、`__box_clear_tall*`、`SMART_COMPACT_BOX_REDRAW_SEC`)、`__box_retype_send`、`__box_settle_stash`、`__box_stash_look`、`__box_type_back`、`__draft_saved_ok`、`__box_save`、`__box_pending_type_back`、`__box_unwrap` (連同 awk 的 `layout`)，強制流程的 `__forced_foreign_after` 的 retype 收尾、`__forced_saved_keep`、`__forced_after` 的 `now`/`wait` 草稿路徑
- 要保留的：`__box_view`、`__box_view_rows`、`__box_view_sum`、`__box_key`、`__box_lock`/`__box_unlock`、`__box_goto`、`__box_cells` (`__box_slash_first` 用)，`__draft_save` (F6 用)，`__box_cleared`、`__box_submit`、`__box_stash_send` (暫存位空著時的 Ctrl+S)
- F6 的 `FORCED_draft_maybe` 只看「有沒有 nudge 的草稿檔」，格式改了不影響它，但 send 不再寫檔，所以 nudge 送出草稿之後被擋下的 prompt 不會因為框太高就不送 (見 Ruling)

## Global Constraints

- 測試只在 Docker 跑：hook 全套 `WT=134 intw.sh`，e2e 用 fake API、fake cswap、`--network none`，Claude Code 2.1.353，預設載入 tmux role 的 tmux.conf
- F5 (#135) 平行改 compact 完送「繼續」：`__forced_after_draft` 送「繼續」的部分不動
- 會讓輸入框草稿、暫存草稿、圖片遺失或送給 model 的路徑一律不能留
- 程式碼註解只寫現在的限制

## 決策

- Ruling: nudge 看框改用 `__box_look`，送出用 `__send_draft`，不另寫一份 — AC 1 — 錯了的代價：無
- Ruling: `__send_draft` 的「不能在被送的那個 session 自己的 `UserPromptSubmit` hook 裡呼叫」不適用 nudge，不另外交給背景程序 — nudge 只送別的 session (`sid != self`)，呼叫它的 gate 就算在自己 session 的 `UserPromptSubmit` hook 裡，也是另一個 Claude Code 程序，序列化只發生在同一個 Claude Code 裡，而被送的 session 是 `idle`/`shell`，沒有 hook 在跑。真的 Claude Code 由外部程序送入閒著的 session，e2e `nudge-send-draft` 驗證 — 錯了的代價：那個 session 的草稿 hook 等不到開始，控制端等到逾時放棄並放行，草稿照樣被擋下放回，只是那一輪 nudge 卡約 2 分鐘
- Ruling: send 也先在登記板鎖底下佔住 `sent`，放開鎖之後才呼叫 `__send_draft` — `__send_draft` 會 sleep，鎖底下不能 sleep，兩個 gate 同時挑到時只有佔到的那個按鍵 (沿用 stash 的做法) — 錯了的代價：無
- Ruling: 回傳碼對應：0、3、4 留著 `sent`；1、2 放回佔住前的那一行，下一圈再看 — 0 與 4 的 `/compact` 已送出；3 的 `/compact` Enter 可能送到了，留著 `sent` 讓 120 秒後那圈重看 (沿用舊的 rc 3 規則)，框裡留著的 `/compact` 開頭已被清掉，清不掉時草稿接在它後面放回，以 `/` 開頭的框不會再被送出；1 沒按任何鍵、2 草稿送出了而 `/compact` 沒有，兩者都沒有 compact 要來 — 錯了的代價：rc 3 而 Enter 其實沒送到時，那個 session 晚 120 秒才再被送
- Ruling: rc 4 (暫存草稿叫回框裡、存不回去) 在那個 session 的 `smart-compact-restore.log` 留一行說明 — 強制流程寫 stderr，nudge 的 stderr 沒人看，而那個 session 不一定會有自己的 `PostCompact` 說明 — 錯了的代價：無
- Ruling: send 不寫 `smart-compact-draft`，佔住前留下的同名檔先刪掉 — 跟強制流程的 send 一樣，Claude Code 在 compact 之前就把草稿放回框裡，之後沒有東西要比對；不刪的話舊的 stash 檔會在那個 session 的 `PostCompact` 被拿來比對 — 錯了的代價：無
- Ruling: send 後被擋下的 prompt 不設 `FORCED_draft_maybe` — 草稿在 compact 前已在框裡，使用者之後送出的 prompt 就包含它，Claude Code 放回時框跟 prompt 一致；F6 的 `tall` 防的是 Claude Code 在 hook 結束後才放回暫存草稿、接在 prompt 前面，只發生在 stash — 錯了的代價：無 (stash 照舊寫檔、照舊設)
- Ruling: nudge 不設 `SEND_ON_PAUSE`，控制端的等待時間照 `SMART_COMPACT_SEND_WAIT_SEC` — 被送的 session 沒有在跑的流程，status 的「看不懂輸入框」是強制流程的列；spec 要同一套流程 — 錯了的代價：被送的 session 在暫停中 (例如使用者剛好在打字、對話框跳出) 時，那個 gate 這一圈最多卡約 2 分鐘才去做別的事
- Ruling: 草稿檔只剩 `mode=stash`，`__box_draft_write` 不再寫 `text=`/`saved=`，`__box_draft_read` 不再讀 `DF_text`/`DF_saved`；舊格式的檔不另外相容 — 部署新版本要重開所有 session，`SessionStart` 會刪掉草稿檔；`retype` 或不認得的 mode 一律不比對 — 錯了的代價：部署前留下的 `retype` 檔在那一次 compact 不比對、不打回 (舊的備份檔 `smart-compact-draft-saved.*` 還在磁碟上)
- Ruling (實作中追加): `__mux_put`、`__pasted_find`、`__pasted_expect` 一起拿掉，`pasted-text.sh` 的 find/expect 列刪掉、put 列改測 `__mux_paste` — 它們最後的呼叫者是 nudge 的打回與 `__forced_foreign_after` 的 `retype-pending` 打回，F6 之後被擋下的 prompt 改用 `__prompt_put`，拿掉 retype 之後沒有人用 (交接清單沒列，因為那時 `__forced_foreign_after` 還在用) — 錯了的代價：日後要把多行文字放回框裡時要重寫或從 git 拿回來
- Ruling: 強制流程 `__forced_after` 的 `now`/`wait` 草稿路徑拿掉，`now` 只剩被擋下的 prompt — 拿掉 retype 之後草稿只會是 stash，一律交給 `restore` 的背景程序 — 錯了的代價：無
- Ruling: `pc-prompt-partial-view-after-draft-differs` (用 `mode=retype` 造出「這次移開過草稿」) 改成 `fol-prompt-tall-after-stash` (stash 加被擋下的 prompt、框太高 → 不送、note `tall`)，搬到 `smart-compact-draft-restore.sh` — 那條規則還在，只是唯一的來源變成 stash — 錯了的代價：無
- Ruling: `tests/lib/cc-box.sh` 的 `cc_hook` 加第三個參數 (session id，預設 `sess1`) — round 測試的被送 session 是 `sidB`，hook 要算出它的 session 目錄才拿得到 nudge 寫的記號 — 錯了的代價：無
- Ruling: e2e 加 `s_nudge_send_draft`：真的 Claude Code 閒著、暫存草稿加輸入框草稿，寫一個登記板，由外部程序以別的 `SMART_COMPACT_SELF` 呼叫真的 `__round_nudge`，compact 完清掉登記板放開 `PostCompact` — AC 2 的行為依賴真的 Claude Code 對外部送入的反應 — 錯了的代價：e2e 多一個情境 (約 1 分鐘)

## Review Focus

| 情況 | 合理的期待 | 測試列 |
|---|---|---|
| 被送的 session 的使用者剛好在 Enter 之後打字 (暫存提示還在) | 不按 Ctrl+S，逾時後放行，草稿接在使用者的字後面放回，`sent` 放回 | `nudge-send-user-types` |
| 被送的框以 `/` 開頭 | 一個鍵都不按，不佔 `sent`，下一圈再看 | `nudge-send-slash-draft` |
| 框裡有 `[Pasted text …]` (以前跳過) | 照樣送出、擋下、放回，`/compact` 執行 | `nudge-send-pasted` |
| 草稿超出框高度 (以前逐列掃描) | 讀第一列確認不是 `/`，送出、擋下、放回 | `nudge-send-tall` |
| 兩個 gate 同時挑到 | 只有一次 Enter、一次 `/compact` | `nudge-send-two-waiters` |

---

### Task 1：nudge 改用 `__box_look` 與 `__send_draft`，拿掉舊路徑

**Files:**
- Modify: `ansible/roles/claude_code/files/smart-compact-round.sh` (`__round_nudge`)
- Modify: `ansible/roles/claude_code/files/smart-compact-input-field.sh` (刪交接清單的函式、`__box_draft_write`/`__box_draft_read` 簡化)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh` (`__forced_foreign_after`、`__forced_saved_keep`、`__forced_after`、`__forced_hold_foreign`)
- Modify: `tests/lib/cc-box.sh` (`cc_hook` 第三個參數)
- Test: `tests/smart-compact-round.sh`、`tests/smart-compact-draft-restore.sh`、`tests/smart-compact-draft.sh`、`tests/pasted-text.sh`，刪 `tests/box-render.sh` (只測 `__box_unwrap`)

**Interfaces:**
- Consumes: `__box_look <backend…>` (BOX_PLAN none/stash/send，rc 0/1/2)、`__send_draft <text> <backend…>` (rc 0–4，環境 `SEND_DIR`)
- Produces: 草稿檔格式 `mode=stash\nreadable=<0|1>\n[round=<id> at=<epoch>\n]<rows>`；`__box_draft_read` 設 `DF_mode DF_readable DF_rid DF_at DF_rows`

- [ ] **Step 1：寫失敗的測試** (`tests/smart-compact-round.sh`，取代 `nudge-draft-hint-*` 全部列與 `nudge-draft-hint-cr-*`、`nudge-draft-hint-unsent-noted`)。`msend <rows…>`：`mdraft` 加暫存提示、`echo mine > stash`、`cc_hook "$T/hooks/smart-compact.sh" "$T/projects/-x/sidB.jsonl" sidB`，`SMART_COMPACT_SEND_WAIT_SEC=10`
  - `nudge-send-draft`：`msend 'fix the bug'` 後 `mnudge`、`cc_settle`：k5 = `<CR> C-s /compact <CR> C-s`，`bsb` = `session sidB sent $NOW`，`cc_rows` = `fix the bug`，`cc_stash` = `mine`，`cc_sent` 空，`$CC/submitted` 有 `/compact $NTXT`，sidB 目錄沒有 `smart-compact-draft`、有一個 `smart-compact-draft-sent.*.json`、沒有記號/放行檔
  - `nudge-send-pasted`：`msend '[Pasted text #1 +5 lines]'` → 同樣 `<CR>` 與 `/compact`，框回到 placeholder
  - `nudge-send-tall`：`msend` 15 列、`echo 3 > view` → `/compact` 送出、框回到原本 15 列、沒有 violations
  - `nudge-send-slash-draft`：`msend '/clear later'` → k5 沒有 `<CR>`，`bd` = `started $NOW`
  - `nudge-send-user-types`：`SMART_COMPACT_SEND_WAIT_SEC=4`，第一次 capture 看到 `$CC/submitted` 有 `<CR>` 後在框打 `x` (提示還在) → k5 只有 `<CR>`，`bd` = `started $NOW` (佔住放回)，`cc_stash` = `mine`，框裡有 `x` 與 `fix the bug`
  - `nudge-send-two-waiters`：照現有 `nudge-two-waiters-one-stash` 的做法兩個 nudge 同時跑 → `<CR>` 送進 `/compact` 前只有一次、`/compact` 一次
  - `nudge-send-stash-left`：Ctrl+S 第二次不作用 (rc 4) → `sent` 留著，`smart-compact-restore.log` 有 `stashed draft came back`
- [ ] **Step 2：在 Docker 跑，確認新列失敗** (舊程式走清框再打回)：`WT=134 bash intw.sh > f4/red1.log`
- [ ] **Step 3：改 `__round_nudge`**：`__box_plan` 換成 `__box_look`，`act` 加 `send`；send 分支 `rm -f <dir>/smart-compact-draft`、`SEND_DIR=<dir> __send_draft "/compact $SMART_COMPACT_NUDGE_COMPACT_TEXT" <mw…>`，rc 照〈決策〉；拿掉 `retype`、`__box_pending_type_back`、`BOX_SAVED_PATH`/`BOX_TALL_BACK` 的訊息
- [ ] **Step 4：刪交接清單的函式**，`__box_draft_write`/`__box_draft_read` 只留 mode、readable、stamp、rows；`__forced_foreign_after` 只認 `stash`，刪 `__forced_saved_keep` 與 `__forced_after` 的 `now`/`wait` 草稿路徑。刪 `tests/box-render.sh`；刪 `__mux_put`、`__pasted_find`、`__pasted_expect` 與 `pasted-text.sh` 的 find/expect 列，put 列改測 `__mux_paste`；`smart-compact-draft-restore.sh` 刪 `nudged-retype-*`、`nudged-pending-*`、`nudged-saved-*`；`smart-compact-draft.sh` 刪 `pc-retype-*`、`pc-queued-retype`，`pc-prompt-partial-view-after-draft-differs` 改成 `fol-prompt-tall-after-stash`；`pasted-text.sh` 的 retype-pending 往返列改成 stash 檔往返 (`draft-file-roundtrip`：stamp 與多列 rows 讀回一樣)
- [ ] **Step 5：Docker hook 全套全過**
- [ ] **Step 6：commit** `feat(claude): nudge sends the draft when the stash is taken (#134)`

### Task 2：e2e `nudge-send-draft`

**Files:**
- Modify: `tests/roles/claude_code/smart-compact-e2e/scenarios.sh`

- [ ] **Step 1：寫情境** `s_nudge_send_draft`：`e2e_setup; e2e_launch; big_context; stash_it; d_single`，`WANT=$(box)`，寫登記板 `started <now>`，以 `SMART_COMPACT_SELF=nudger` 在外部程序呼叫 `__round_nudge <now>`；等 `PostCompact` 後 `__round_clear`。斷言：框 = WANT、compact 一次、沒有切帳號、草稿與暫存草稿沒進 request、暫存草稿還在、hook 留了備份、登記板曾有 `session <sid> sent`
- [ ] **Step 2：在 base 上跑確認失敗** (舊程式清框再打回：備份不存在)
- [ ] **Step 3：在新程式上跑通過**，再跑 `send-draft-single-idle` 與 `forced-draft` 確認沒有退步
- [ ] **Step 4：commit** `test(claude): e2e of a nudge sending the draft (#134)`

### Task 3：文件

**Files:**
- Modify: `docs/smart-compact.md` (故事 11 步驟 4 與〈框裡有草稿時…〉整節、草稿檔格式一節、故事 2 提到 nudge 的地方、常數表的 `SMART_COMPACT_BOX_REDRAW_SEC`)

- [ ] **Step 1：改寫**：故事 11 的草稿段改成「暫存位空著 Ctrl+S，被占用照故事 2 的七步送出」、佔住與回傳碼的處理、`/` 開頭不送；草稿檔只剩 `stash`；拿掉「spec F 會改寫」
- [ ] **Step 2：commit** `docs(claude): a nudge sends the draft when the stash is taken (#134)`
