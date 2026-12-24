# F15 statusline 兩種 Paused 合成一種 Implementation Plan

> **For agentic workers:** 用 `mattpocock-skills:tdd`，先紅後綠，一次一個測試。

**Goal:** gate 在等這一輪的名單時，不論 session 的 phase，statusline 都在第二行顯示 `⏸  Paused: waiting for N sessions to compact: …`，第三行不再列名單。

**Architecture:** 只改 `statusline.sh` 的兩個條件，gate 與名單檔不動。

**Spec:** `docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md` 與 #130 的 2026-12-23 修訂留言〈statusline〉
**Ticket:** #148
**Base:** 010383a

## Acceptance criteria

- [ ] 測試列：compact 完在等名單 (原本第三行) 改到第二行；同時有 hold 檔時顯示名單；名單清空後換成 `resuming in`
- [ ] 文件〈statusline 的第二行說 gate 在等什麼…〉與〈phase `waiting` 有兩種〉改寫 (標題的主張也跟著改)，Docker hook 全套通過

## 決策

- Ruling: 第二行只看名單有沒有 session，不再看 phase — ticket 要求兩種合成一種，而名單檔只有正在等名單的 gate 會寫 — 錯了要把 phase 條件加回去，一行
- Ruling: 逾時的 `waiting` 照舊不讀名單 — 它的 `PostCompact` 已經不在，名單是死掉的 gate 留下的 — 錯了會多顯示最多 35 秒的舊名單
- Ruling: ` · switch failed: n,n` 跟著名單到第二行，第三行的 `[switch failed: n,n]` 只在名單空時出現 — F15 不移除失敗訊息 (F16 #151 才改)，也不重複顯示 — 錯了只影響到 F16 合併前的畫面
- Ruling: Paused 在第二行的位置不變 (用量之後、帳號與 context 之前) — ticket 只要求放第二行，沿用現有位置 — 窄終端機上長名單會把帳號與 context 擠出畫面，要改得調整第二行的順序
- Ruling: 不改 gate 的名單檔清除時機 — 名單空時 gate 已經刪檔，其他出口靠 35 秒過期，原本不在 `waiting` 的 session 就是這樣 — 改去等帳號的 session 最多晚 35 秒才看到 `resuming in`

## Tasks

### Task 1: statusline 與測試

**Files:** Modify `ansible/roles/claude_code/files/statusline.sh`；Test `tests/statusline-smart-compact.sh`
**Seam:** 既有的 `render` (假的 helper、手寫登記板與名單檔)，看第二、三行的文字

- [ ] 紅：在等名單的 `waiting` session，名單在第二行、第三行沒有名單
- [ ] 綠：第二行條件只留 `__rd_n > 0`，第三行拿掉名單標籤
- [ ] 紅→綠：有 hold 檔時顯示名單 (原 `round-waiting-keeps-resuming` 反過來)；名單清空後換成 `resuming in`
- [ ] 其他讀第三行名單的測試列改讀第二行，涵蓋不減
- [ ] commit

### Task 2: 文件

**Files:** Modify `docs/smart-compact.md` (statusline 小節與各故事的 **statusline** 段)

- [ ] 改寫兩節與故事裡提到第三行名單的地方
- [ ] Docker hook 全套通過，commit

## Review Focus

1. `waiting` 而名單非空、沒有 ledger 也沒有旗標時，不能多出一條空的第三行
2. 失敗帳號在名單非空時只出現一次，名單空時仍然看得到
3. 名單過期、換輪、沒有登記板時，`waiting` 的 session 照舊顯示 `resuming in`
4. 名稱與 `waitingFor` 裡的控制字元在第二行一樣被濾掉
5. 文件裡每一處「第三行是 `[waiting for …]`」都改掉
