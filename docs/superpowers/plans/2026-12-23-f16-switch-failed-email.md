# F16：切換失敗的帳號改寫 email，statusline 獨立一行紅字 Implementation Plan

**Goal:** 切換失敗的帳號在 statusline 與 `smart-compact status` 用 email 指出來，statusline 把它放在獨立的紅字行。

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md (#130 2026-12-23 修訂的〈statusline〉)

**Ticket:** #151

**Base:** 0e5e94d

**Architecture:** `hwap-helper.sh` 多一個 `emails` 模式，每個帳號印一行 `<編號> <email>`。`common-helpers.sh` 的 `__account_names` 把失敗清單換成顯示用的名稱，statusline 與 `smart-compact status` 共用。statusline 把 phase 與名單的讀取移到第二行之前，有失敗帳號可顯示時先印紅字行。

## Acceptance criteria

- [ ] 測試列：一個與多個失敗帳號、對不到 email、不在這一輪時不出現、超出寬度截斷
- [ ] 文件與測試只用 example.com 的 email
- [ ] 文件 statusline 與 `smart-compact status` 的說明改寫，Docker hook 全套通過

## 決策

- Ruling: email 由 `hwap-helper.sh emails` 從 `cswap list --json` 取，不讀 claude-swap 的 `sequence.json` — ticket 寫從 cswap 的帳號清單對應，而 helper 是唯一讀它、有逾時保護的地方 — 有失敗帳號時每次重繪多一次 `cswap list`
- Ruling: 只有部分帳號對得到時，逐一寫：`a@example.com, account 3` (status：`a@example.com, 帳號 3`) — 對得到的資訊不丟 — 要改只改一個函式
- Ruling: 紅字行由 statusline 自己截在 `COLUMNS - 4` 欄並接 `…` — Claude Code 對過長的行就是這樣截 (官方文件)，自己截才測得到 — 沒有 `COLUMNS` 的舊版 Claude Code 會截在 76 欄
- Ruling: 出現條件是失敗清單非空，且這個 session 在等名單 (含被名單暫停) 或 phase 是 `waiting` — ticket 寫跟現在一樣 — 無
- Ruling: `smart-compact status` 的 helper 呼叫失敗時照「帳號 <編號>」寫 — 對不到 email 就是這個寫法 — cswap 卡住時 status 最多多等 30 秒

## Tasks

### Task 1：`hwap-helper.sh emails`
`tests/hwap-helper-modes.sh` 加列 (jq 與 python 兩條路)：每個有 email 的帳號一行，沒有 email 的略過，cswap 失敗時一行 `error:`。

### Task 2：statusline 紅字行
`tests/statusline-smart-compact.sh`：stub helper 加 `emails` 模式，改寫 `round-failed-*`，加多帳號、對不到、部分對到、不在這一輪、截斷、SGR 是紅色。`common-helpers.sh` 加 `__account_names <清單> <emails 輸出> <前綴>`。

### Task 3：`smart-compact status`
`tests/smart-compact-sessions.sh`：部署真的 `hwap-helper.sh`，用 `tests/fakes/cswap` 的 `STUB_JSON`，改寫 `status-round-failed`，加對不到的列。

### Task 4：文件
`docs/smart-compact.md` 的〈statusline〉各段、故事 16、`status` 那段與 helper 的模式清單。

## Review Focus

- 紅字行在第一、二行之間，其他行的內容與順序不變
- 沒有失敗帳號時不多呼叫 `cswap list`
- email 裡的控制字元不進 terminal
- 沒有 jq 的機器上 `emails` 也能用
- 原本的 ` · switch failed:` 與 `[switch failed:` 沒有殘留在程式、測試與文件
