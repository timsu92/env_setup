# F2：拿掉 smart compact 的 screen 支援

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** hook、指令與 statusline 只認 tmux，screen 的路徑、`hardcopy` 讀框、screen 專用訊息、fake screen 與它的測試列全部拿掉。

**Architecture:** 後端仍是三個字 `tmux <socket> <pane>`，`__mux_backend` 只看 `TMUX`/`TMUX_PANE`。在 screen 裡直接執行的 Claude Code 沒有 tmux 後端，走現有「沒有 tmux」的規則。之前記下的 `mux=screen …` 由讀別的 session 的 `__session_mux` 當成沒有後端。

**Tech Stack:** bash (hook、library)、zsh (啟動器測試)、Docker (hook 全套、e2e)

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md (〈拿掉的東西〉的 screen 那一點、〈tmux 啟動器〉、Testing Decisions)
**Ticket:** #132
**Base:** 86db50b

## Acceptance criteria

- [ ] 程式裡沒有 screen 的分支，fake screen 與它的測試列拿掉或改成 tmux
- [ ] 在 screen 裡直接執行 (沒經過啟動器) 的 Claude Code 當成沒有 tmux，照現有規則顯示不會自動 compact
- [ ] `docs/smart-compact.md` 的 screen 段落刪除或改寫
- [ ] Docker hook 全套與 e2e 通過

## Global Constraints

- 只在 Docker 跑測試：hook 全套 `WT=132 intw.sh`，e2e 用 fake API 與 fake cswap、`--network none`
- F3 (#133) 會改寫強制流程與清框，F6 (#136) 會改寫被擋下 prompt 的比對：這張只拿掉這些函式裡的 screen 分支，tmux 分支的邏輯不動
- `screen` role 本身不動 (spec 〈tmux 啟動器〉)
- 程式碼註解只寫現在的限制

## 決策

- Ruling: 後端格式維持 `tmux <socket> <pane>` 三個字，不改成兩個字 — 所有 `__mux_*` 的呼叫端、state 的 `mux=` 欄位、測試都用這個形狀，改了會碰到 F3/F6 要重寫的程式而沒有好處 — 錯了的代價：每個 `__mux_*` 多一個用不到的 `case` 字，之後要精簡時再改
- Ruling: `__session_mux` 只輸出以 `tmux ` 開頭的 `SC_mux`，其餘當成沒有 — 部署前已經開著的 screen session 在下一次 `SessionStart` 前，state 裡還是 `mux=screen …`，不擋掉的話點名會等它、nudge 卻送不出鍵，整輪卡到逾時。這屬於「在 screen 裡直接執行的當成沒有 tmux」的範圍 — 錯了的代價：無 (除了 tmux 以外沒有別的後端)
- Ruling: 沒有 tmux 時的使用者文字把 `tmux/screen`、`tmux or screen` 改成 `tmux`：`disabled (not in tmux)`、`no no tmux`、`不在 tmux 裡，無法自動 compact`、` · no auto-compact: no tmux`、`smart-compact: no tmux, so the text after the command …` — ticket 〈What to build〉「沒有 tmux 時的說明改成只提 tmux」 — 錯了的代價：只是字句，改字串與測試列
- Ruling: 刪掉 `tests/fakes/screen` 與 `tests/fakes-screen.sh`，`tests/run`、`tests/lib/isolation.sh` 與各測試建的 nojq 目錄不再列 `screen`。「screen 裡直接執行」的測試列在測試自己的暫存目錄放一個只記錄呼叫的 `screen` stub，斷言它一次都沒被呼叫 — 隔離檢查是為了不碰到真的 session，程式不再呼叫 screen 之後，stub 斷言比留一個沒人用的 fake 更能證明這件事 — 錯了的代價：日後有人又加了 screen 呼叫而那個測試沒涵蓋到時，隔離檢查不會擋，會呼叫到機器上真的 screen (Docker 映像裡沒有 screen，所以只會失敗)
- Ruling: `__mux_box_scan` 的「橫線至少 8 個字元、從第 0 格開始」保留，註解改成只講 tmux 的理由 (使用者草稿裡一小段 `─` 是文字) — 這是框的辨認規則，F3 才會動讀框 — 錯了的代價：無
- Ruling: `SMART_COMPACT_QUEUED_RE` 拿掉 `\xbf`，`__mux_box_scan` 拿掉 `SC_QH2` (hint 的 `·` 換成 `\xb7` 的版本) — 兩者只為 screen `hardcopy` 的單位元組存在 — 錯了的代價：無
- Ruling: e2e 的兩個 screen 情境換成一個 `s_screen_no_tmux`：在 tmux pane 裡跑 screen、`TMUX` unset，Claude Code 直接跑在 screen 裡。斷言 `SessionStart` 印 `smart-compact: disabled (not in tmux)`、用量到門檻時切帳號一次、沒有 compact、框裡的輸入框草稿原樣還在且沒送出。Dockerfile 保留 `screen` 套件 — 這是 AC 2 對真的 Claude Code 的驗證 — 錯了的代價：e2e 多一個情境的時間 (約 1 分鐘)
- Ruling: `docs/smart-compact.md` 只刪改 screen 的句子與段落，「(spec F 會改寫)」標記在該段還有別的待改內容時保留 — 那些段落的其他部分屬於 F3/F6 — 錯了的代價：標記多留，後面的 ticket 清
- Ruling: CLAUDE.md 測試說明裡的 fakes 清單改成 `tmux`/`cswap` — 照實寫 — 錯了的代價：無

## Review Focus

| 情況 | 測試列 |
|---|---|
| Claude Code 在 screen 裡 (只有 `STY`/`WINDOW`)：沒有後端、不呼叫 screen | `common-helpers.sh`：`backend-screen-is-none` (stub screen 記錄 0 次) |
| tmux 裡再開 screen、claude 在 screen 裡 (`TMUX`、`STY` 都在，tmux pane 不是 claude 的祖先)：沒有後端 | `common-helpers.sh`：`backend-tmux-outside-screen` |
| 部署前記下 `mux=screen …` 的 session：點名不等它、`smart-compact status` 顯示沒有 tmux | `smart-compact-sessions.sh`：`roll-stale-screen-mux`、`status-reason-stale-screen-mux` |
| screen 裡 `SessionStart` 的訊息 | `smart-compact-planned.sh`：`ss-notice-screen-is-off` |
| 真的 Claude Code 在 screen 裡：門檻到了直接切帳號，框裡的草稿不動 | e2e：`s_screen_no_tmux` |

---

### Task 1：後端只認 tmux，screen 裡的 Claude Code 當成沒有 tmux

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`__mux_backend` 與段落註解)
- Modify: `ansible/roles/claude_code/files/smart-compact-round.sh` (`__session_mux`、`__session_need` 的原因字)
- Modify: `ansible/roles/claude_code/files/smart-compact` (`不在 tmux 裡，無法自動 compact`)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh` (`__session_notice`、`__type_back` 的訊息)
- Modify: `ansible/roles/claude_code/files/statusline.sh` (`no auto-compact: no tmux`)
- Test: `tests/common-helpers.sh`、`tests/smart-compact-sessions.sh`、`tests/smart-compact-planned.sh`、`tests/statusline-smart-compact.sh`

**Interfaces:**
- Produces: `__mux_backend` 只印 `tmux <socket> <pane>` 或什麼都不印。`__session_mux` 只印 `tmux …`

- [ ] **Step 1：改寫測試列 (先失敗)**
  - `common-helpers.sh`：`backend-screen*`、`backend-both-*`、`backend-environ-screen`、`backend-no-binary` 改成：`STY=$$.x WINDOW=2` → 空，而且 stub screen 沒被呼叫 (`backend-screen-is-none`)；`TMUX`+`TMUX_PANE`+`STY` 都在、pane pid 不是 claude 祖先 → 空 (`backend-tmux-outside-screen`)；`TMUX`+`STY` 都在、pane 是祖先 → `tmux …` (`backend-tmux-with-sty`)；environ 只有 `STY`/`WINDOW` → 空 (`backend-environ-screen-is-none`)
  - `smart-compact-sessions.sh`：原因字改成 `no no tmux`、`不在 tmux 裡，無法自動 compact`；新增 `roll-stale-screen-mux` (state 是 `mux=screen 1.x 2` → mux `-`、need `no no tmux`) 與 `status-reason-stale-screen-mux`
  - `smart-compact-planned.sh`：`NOTICE_OFF` 改成 `disabled (not in tmux)`；`ss-notice-screen` 改成 `ss-notice-screen-is-off` (`STY` → `NOTICE_OFF`)；`session-start-records-mux-screen` 改成記下空的 mux；type-back 訊息 `no tmux, so …`
  - `statusline-smart-compact.sh`：` · no auto-compact: no tmux`
- [ ] **Step 2：Docker 跑 hook 全套，確認上面的列 FAIL**
- [ ] **Step 3：實作**：`__mux_backend` 拿掉 `STY`/`WINDOW` 的讀取、兩種都有時的祖先判斷與 screen 輸出；`__session_mux` 的子 shell 裡 `case "$SC_mux" in "tmux "*) printf …`；改上面的字句
- [ ] **Step 4：Docker 跑 hook 全套，PASS**

### Task 2：拿掉讀框、送鍵與強制流程裡的 screen 分支

**Files:**
- Modify: `ansible/roles/claude_code/files/smart-compact-input-field.sh` (`__mux_inputbox_state`、`__mux_send`、`__mux_cr`、`__mux_type`、`__mux_key`、`__mux_paste`、`__mux_put`、`__box_plan` 的 screen 分支；刪 `__mux_box_head_screen`、`__screen_msgwait0`、`__screen_paste_reg`)
- Modify: `ansible/roles/claude_code/files/smart-compact-common.sh` (`SMART_COMPACT_QUEUED_RE` 的 `\xbf`)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh` (`__forced_after` 的 screen 分支、刪 `__forced_after_screen_prompt`、檔頭註解)
- Delete: `tests/fakes/screen`、`tests/fakes-screen.sh`
- Modify (tests)：`tests/run`、`tests/lib/isolation.sh`、`tests/lib/cc-box.sh` (screen 模型、`cc_screen`/`cc_noscreen`)、`tests/common-helpers.sh` (`mux-type-screen-*`、`box-screen-*`、`send-screen`、line 484 的 screen 那半)、`tests/cc-box-paste.sh`、`tests/pasted-text.sh`、`tests/smart-compact-draft.sh` (#99 screen 段)、`tests/smart-compact-draft-restore.sh` (#99 screen 段)、`tests/smart-compact-round.sh` (`nudge-screen-*`)、各測試建 nojq/nopy 目錄時的 `screen`、`tests/claude-launcher.zsh` 的隔離清單

**Interfaces:**
- Consumes: Task 1 的 `__mux_backend`
- Produces: `__mux_*` 只接受 `tmux` 開頭的後端，其他一律 `unsure`/rc 1 (跟現在對未知後端的處理一樣)

- [ ] **Step 1：刪掉只測 screen 的列與 fake screen，新增 `inputbox-screen-backend-unsure`**：`__mux_inputbox_state screen 1.x 0` → `unsure`，且 stub screen 沒被呼叫；`mux-send-screen-backend-fails`：`__mux_send screen 1.x 0 hi` rc 1、沒有呼叫
- [ ] **Step 2：Docker 跑，新列 FAIL (現在會呼叫 screen)**
- [ ] **Step 3：實作**：拿掉各 `case` 的 `screen)` 分支與 screen 專用函式、`__box_plan` 的 screen 段、`__forced_after` 的 screen 段；註解裡講 screen 的句子刪掉或改成 tmux 的理由；`SC_QH2` 拿掉
- [ ] **Step 4：`rtk proxy grep -rnIw 'screen\|hardcopy\|STY' ansible/roles/claude_code tests` 只剩「畫面」意思的字、啟動器 (在 screen 裡一樣包 tmux) 與 `launcher.yml` 刪舊檔的 task**
- [ ] **Step 5：Docker 跑 hook 全套，PASS 全過、apt=0**
- [ ] **Step 6：commit `refactor(claude): drop smart compact's screen support (#132)`** (Task 1、2 一起，因為中間狀態的測試同時依賴兩邊)

### Task 3：e2e 改成「screen 裡沒有 tmux」

**Files:**
- Modify: `tests/roles/claude_code/smart-compact-e2e/scenarios.sh` (刪 `s_screen_paste`、`s_screen_forced_draft`，加 `s_screen_no_tmux`)
- Modify: `tests/roles/claude_code/smart-compact-e2e/lib.sh` (`e2e_launch screen` 的註解)

- [ ] **Step 1：寫 `s_screen_no_tmux`**：`e2e_launch screen`；`ok "SessionStart says not in tmux" screen_has "smart-compact: disabled (not in tmux)"`；`big_context`、打一段輸入框草稿 (不送出)、`threshold`；等 `switched` = 1；`compacts` = 0；`box_is "<草稿>"`；`turns_lack "<草稿>"`
- [ ] **Step 2：在 base 的程式上跑這個情境，確認 FAIL (base 印 `screen mode`、會 compact)**
- [ ] **Step 3：在本 branch 跑全部 e2e 情境，PASS**
- [ ] **Step 4：commit `test(claude): e2e runs claude in screen without tmux (#132)`**

### Task 4：文件

**Files:**
- Modify: `docs/smart-compact.md` (screen 的段落：讀框、貼上、copy mode、`SessionStart` 訊息、故事 2 的 screen 草稿、被擋下 prompt 的 screen 規則、nudge 的 screen、點名與 status 表格的 `tmux/screen`、`SMART_COMPACT_QUEUED_RE` 的 `\xbf`)
- Modify: `CLAUDE.md` (fakes 清單)

- [ ] **Step 1：改寫**，`rtk proxy grep -n 'screen' docs/smart-compact.md` 只剩啟動器那節 (在 screen 裡一樣包 tmux) 與「畫面」意思
- [ ] **Step 2：commit `docs(claude): smart compact runs only in tmux (#132)`**

### 收尾

- [ ] role 在 Docker 跑兩次 (`claude_code`)，第 2 次 `changed=0`
- [ ] fetch `origin/feat/130-send-draft-tmux`，有新 commit 就 merge 並重跑 hook 全套
- [ ] 報告寫到 scratchpad 的 `f2-report.md`
