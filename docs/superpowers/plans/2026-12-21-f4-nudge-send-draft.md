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
- Ruling (第 1 輪改寫): send 也先在登記板鎖底下佔住 `sent`，寫的是佔住當下的時間 (不是這一圈的 `now`)，放開鎖之後由脫離的背景程序 (比照 `__forced_spawn_after`：自己的 process group、忽略 HUP、不持有 hook 的 fd) 呼叫 `__send_draft`，pid 寫在對方目錄的 `smart-compact-nudge-send` — 鎖底下不能 sleep；gate 在自己 session 的 Esc 被 TERM 時不能停在 `/compact` 已打進框、Enter 還沒按 (review I1)；佔住的 120 秒要從真正開始送算起 (review I2) — 錯了的代價：多一個背景程序與一個 pid 檔，送出結果不再回到 gate 的這一圈
- Ruling (第 1 輪改寫): 回傳碼對應：0、2、3、4 留著 `sent`；1 放回佔住前的那一行 — 0 與 4 的 `/compact` 已送出；3 的 Enter 可能送到了 (`/compact` 開頭已清掉)；2 是草稿送出了而 `/compact` 沒有 (多半是使用者在打字)，留著當退避，120 秒後才再試，不會每 15 秒對使用者正在打的框按一次 Enter (review m5)；1 沒按任何鍵 — 錯了的代價：rc 2 之後那個 session 最多晚 120 秒才再被送
- Ruling: rc 4 (暫存草稿叫回框裡、存不回去) 在那個 session 的 `smart-compact-restore.log` 留一行說明 — 強制流程寫 stderr，nudge 的 stderr 沒人看，而那個 session 不一定會有自己的 `PostCompact` 說明 — 錯了的代價：無
- Ruling (第 1 輪改寫): send 寫帶這一輪戳記的 `mode=send` 草稿檔 (沒有行)，強制流程自己的 send 也寫 (沒有戳記)。讀的一方不比對，只設 `FORCED_draft_maybe=1` — review I4 推測 hold 期間被擋下的 prompt 前面會接上使用者的暫存草稿。e2e `nudge-send-hold-prompt` 實測不成立：hold 期間送出的 prompt 是排隊，等 `PostCompact` 結束才跑 `UserPromptSubmit`，照打的送出，暫存草稿留在框裡。仍然保留，因為它只讓框超出畫面的被擋下 prompt 不自動送出 (方向安全)，而強制流程由 prompt 啟動時框裡是「草稿加換行加被擋下的 prompt」(F3 的 M3)，框超出畫面時藏起來的就是草稿 — 錯了的代價：框超出畫面的被擋下 prompt 在 send 之後不自動送出，要使用者自己按 Enter
- Ruling (第 1 輪推翻): 原本「send 後被擋下的 prompt 不設 `FORCED_draft_maybe`」漏看了 send 的前提就是暫存位放著使用者的暫存草稿，改成上一條
- Ruling (第 1 輪改寫，coordinator 裁決 I3): nudge 不設 `SEND_ON_PAUSE`，控制端的等待改成 `SMART_COMPACT_NUDGE_SEND_WAIT_SEC` (20 秒)，被送那邊的 hook 照自己的 120 秒 — 被送那邊的 hook 每次先看放行檔，控制端提早放棄時一樣立刻 block，不會送出草稿；正常的送出約 0.6 秒、CPU 爭用約 1.1 秒 (spec F 實測)，20 秒夠，而且比佔住的 120 秒短一截；背景程序不會長時間佔著對方的記號。影響 (review I3)：以前同步送時 gate 一圈最多卡 2 分鐘，N 個暫停的候選依序各卡一次，後面候選的佔住變舊、快冷掉的判斷過時、gate 不寫名單檔 (statusline 看不到 waiting)、`abort_fn` 與 120 秒確認延後，背景化之後都不再發生 — 錯了的代價：對方暫停超過 18 秒 (例如對話框開著) 時這次放棄，草稿放回，120 秒後再試
- Ruling (第 1 輪改寫): 草稿檔的 mode 是 `stash` 或 `send`，不再寫 `text=`/`saved=`。部署前留下的 `retype`、`retype-pending` 檔不打回也不比對，但說明寫出 `saved=` 的備份路徑，沒有備份而有 `text=` 時先 `__draft_save` 一份再寫出 (review m1，資料遺失類不延後) — 錯了的代價：無
- Ruling (第 1 輪追加): 送出途中被送 session 的 claude 結束時，控制端馬上放棄並刪掉自己的記號、拿走的記號與放行檔 (`SEND_TARGET`，nudge 傳入) — 不然控制端等滿、檔案留到同一個 session `--resume` 後第一則 prompt 被當成草稿擋下 (review m4) — 錯了的代價：無
- Ruling (第 1 輪追加): 挑候選時跳過目錄裡有活著的 `smart-compact-nudge-send` 或活著的控制端記號的 session，`__send_draft` 開頭遇到同樣情況也不按鍵，並且只刪控制端已經不在的放行檔與拿走的記號 (review I2) — 錯了的代價：無
- Ruling (第 1 輪追加): 「依賴被送的 Claude Code 會原樣放回」寫進故事 11 的限制，不在程式裡設版本下限 (review m6，coordinator 裁決) — 錯了的代價：舊版 binary 的 session 草稿只剩 hook 的備份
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

## 執行紀錄

- **第 0 輪** (`7a162ea..189d9ee` 之前的實作)：Task 1–3 照 plan 完成，交接清單外多拿掉 `__mux_put`、`__pasted_find`、`__pasted_expect` (見〈決策〉實作中追加那一條)
- **第 1 輪** (task review：Important 4、Minor 6)：nudge 的送出改由脫離的背景程序做 (I1)，佔住寫佔住當下的時間、挑候選時跳過還在送的 session (I2)，控制端等待改成 `SMART_COMPACT_NUDGE_SEND_WAIT_SEC` (I3)，`mode=send` 草稿檔讓框超出畫面的被擋下 prompt 不自動送出 (I4)，舊版 `retype` 檔寫出備份路徑 (m1)，`SEND_TARGET` (m4)，rc 2 留著 `sent` 當退避 (m5)。〈決策〉裡標「第 1 輪」的各條就是這一輪的結果
- **第 2 輪** (`189d9ee..9b4080a`)：
  - Ruling: sender 收到 TERM 時，trap 讀 sender 專用的全域變數，照結束碼 3 收尾 (清掉框裡的 `/compact`、寫放行檔、刪自己的 pid 檔) — trap 在 `__send_draft` 裡執行時，原本讀的變數被 local 遮住 — 錯了的代價：無
  - Ruling: pid 檔沒有啟動時間時不算還在送，由讀的一方判斷 — 啟動時間只有在程序已結束時才讀不到，而且這樣連寫到一半的檔案也涵蓋 — 錯了的代價：無
  - Ruling: `__send_busy` 移到讀高草稿第一列之前 — 另一個送出還在進行時一個鍵都不按 — 錯了的代價：無
  - 測試 `nudge-send-gate-killed` 的 TERM 改送到還有成員的 group
- **第 3 輪** (`9b4080a..1021377`)：
  - Ruling: 寫控制端記號之前再檢查一次 `__send_busy` — 上一輪把檢查往前移之後，讀高草稿第一列的那幾百毫秒裡另一個控制端可能開始，後寫的記號蓋掉先寫的 — 錯了的代價：多讀兩個小檔案
  - 殘留：檢查和寫入之間仍不是原子操作，空檔是毫秒級。完全排除要用 `mkdir`/`ln` 搶記號，會動到 F3 的記號協定
- **merge feat/130** (`e8f4266`、`a47ba6a`、`f6b5026`)：帶進 F5。衝突都保留兩邊 (`__send_live` 同時檢查 `SEND_TARGET` 與 `SEND_ALIVE`、`tests/lib/cc-box.sh` 的 `submit_prompt` 同時有 F5 的 hook 延遲選項與 F4 的 session id)。第 3 輪測試列的變數 `OTHER` 撞到 F5 測試清理背景程序時讀的同名變數，改名 `OTOK`
- **測試** (Docker，Claude Code 2.1.353)：hook 全套 30 個檔案全過，約 16 分鐘。e2e 53 個情境全過，約 5.5 分鐘
