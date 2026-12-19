# E9：`smart-compact status` 改版 Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-16-smart-compact-cleanup-design.md` 的 user stories 15 到 22，與 Implementation Decisions〈status〉

**Ticket:** #124

**Base:** de4f95e (`feat/115-smart-compact-cleanup`，已包含 E1、E3、E8、E12、E13)

**Goal:** `smart-compact status` 每個 session 一列，欄位是 `pid`、`專案`、`Claude`、`context`、`cache`、`smart compact`、`說明`。說明欄依對照表取一條、依顏色上色，表格上方在有等待切換時加一行白話說明。

## Acceptance criteria (逐字取自 #124)

- [ ] 欄位與內容符合 spec (專案名括號接使用者取的名字、cache 寫成「熱 N 分」或「冷」、`smart compact` 欄寫成 phase、flag 與 ` · ` 名單狀態)
- [ ] 對照表每一列都有測試，含同時符合多條時的優先順序 (文字與顏色一致)
- [ ] 只在 terminal 且沒有 `NO_COLOR` 時上色，各有測試
- [ ] 說明欄寬度不超過 25 個中文字
- [ ] 包含 E1 的「看不懂輸入框」紅色列與 E8 之後的 pause 語意
- [ ] `docs/smart-compact.md` 的 status 段落更新

## 現況

`smart-compact status` 的欄位是 `pid project name status context cache mux compact`，有登記板時多一行英文摘要與 `round` 欄。沒有 phase、看不到 pause 與 skip 旗標，不參與的原因寫成 `no: <代號>`。資料來源：
- `__sessions_scan` (Claude Code 的 session 紀錄)、`__session_roll` (transcript、context、cache、mux、`__session_need`)
- 每個 session 的狀態檔 (`phase`、`kind`、`pause`、`skip`、`box_wait_pid`、`inputbox_fail`)，phase 經過 `__phase_display` 套逾時規則
- 登記板 (`__round_read`、`__round_mark_of`) 與點名 (`__round_waiting_detail`)

## 做法

1. **測試先寫成新的預期並確認失敗** (`tests/smart-compact-sessions.sh` 的 status 兩節整個改寫)：
   - 欄位與內容：表頭、專案名接使用者取的名字、`Claude` 欄、`熱 N 分`/`冷`、`smart compact` 欄 (phase、`+pause`、`+skip`、` · <名單狀態>`、`,held`)
   - 對照表每一列一個情境 (含下面〈決策〉補上的列)，斷言說明文字
   - 優先順序：每一對相鄰顏色至少一列衝突 (紅壓黃、黃壓藍、藍壓灰、灰壓綠)，加上同色依表格順序 (cache 冷壓 context 不足)
   - 上色：用 `script` 給 stdout 一個 pty，斷言說明前後的 SGR 碼與文字是同一條；`NO_COLOR` 時沒有任何 escape；pipe 時沒有 escape
   - 說明寬度：所有測試看到的說明，顯示寬度都不超過 50 欄 (25 個中文字)
   - 表格上方的白話說明：有登記板時才有、時間格式、還在等幾個、切換失敗的帳號
2. **改 `smart-compact`**：只改 CLI 本身 (`__sc_status_rows`、`__sc_status`、`__sc_round_value`、usage)，不新增 lib 函式或 state 欄位
3. **文件**：`docs/smart-compact.md` 故事 18〈`smart-compact status` …〉改寫成新表格與對照表；第 576 行與故事 18 最後一節提到 round 欄的地方跟著改。spec D 沒有描述 status 的輸出格式 (只有 `,held` 的用法在 `docs/smart-compact.md`)，所以不動

## 對照表 (實作用，顏色優先，同色依表格順序)

| # | 情況 | 說明 | 顏色 |
|---|---|---|---|
| 1 | 狀態檔是 `compacting`，但已過 `SMART_COMPACT_COMPACT_TTL_SEC` | compact 超過 15 分鐘沒結束，可能失敗了 | 紅 |
| 2 | 強制流程在 `queued`/`stopping` 等框看得懂 (`box_wait_pid` 有值而背景程序還在) | 看不懂輸入框，無法送指令 | 紅 |
| 3 | 登記板上是 `skipped`，而框裡現在有草稿 | 輸入框的草稿清不掉，無法送 compact | 紅 |
| 4 | `paused`，或帶 pause 旗標的 `standby`/`armed`，而且會被等 | 已暫停計畫切換，別的 session 會等它進行下一步 | 黃 |
| 5 | Claude 的 status 是 `waiting` (對話框)，而且會被等 | 有對話框，其他 session 會等它處理完 | 黃 |
| 6 | `stopped` | agent 停下了，閒置一陣子後 compact | 藍 |
| 7 | `to-compact`、`compacting`、`queued`、`stopping`，或登記板上是 `/compact sent` 或還沒逾時的 `compacting` | 正在 compact | 藍 |
| 8 | `continuing` | 已 compact，正在送「繼續」 | 藍 |
| 9 | 這個窗口下過 skip | 已 skip，用量重置前不會被等 | 灰 |
| 10 | 找不到 transcript | 讀不到對話紀錄，不參與 compact | 灰 |
| 11 | cache 冷 | cache 已冷，不參與 compact | 灰 |
| 12 | context 不足 | context < 200k，不需要 compact | 灰 |
| 13 | 沒有 tmux 或 screen | 不在 tmux/screen 裡，無法自動 compact | 灰 |
| 14 | Claude 的 status 不是 `busy`、`waiting`、`idle`、`shell` | Claude Code 的狀態不明，不參與 compact | 灰 |
| 15 | 登記板上是 `exempt` | 已豁免，這次切帳號前不會等它 | 灰 |
| 16 | 登記板上是 `skipped` (框裡沒有草稿) | 這次切帳號前不會等它 | 灰 |
| 17 | `waiting`，有登記板 | 已 compact，等大家好了一起切帳號 | 綠 |
| 18 | `waiting`，沒有登記板 | 已 compact，等可以用的帳號 | 綠 |
| 19 | `armed` (沒有 pause 旗標) | 這個 task 做完會 compact 並切帳號 | 綠 |
| 20 | `standby` | 正常運作 | 綠 |

「會被等」：有登記板時是點名名單 (`__round_waiting_detail`) 上有它；沒有登記板時是 `__session_need` 回 `yes` 而且沒有有效的 skip。灰色列 (9 到 16) 在 phase 是 `waiting` 時不套用。

## 決策

- Ruling (使用者 2026-12-19 確認): 黃色兩列只在這個 session「會被等」時套用，不會被等時往下找 — 黃色的定義是「別人在等它而要我處理」(user story 17)，說明文字也寫「別的 session 會等它」；E12 之後 cache 冷的 session 不論對話框或 pause 都不被等，豁免、skip 的也不被等，照字面套用會寫出不是事實的說明，違反 story 16 — 錯了的代價是 cache 冷而 `paused` 的 session 說明是灰色的「cache 已冷」，要看 `smart compact` 欄的 `paused` 才知道它暫停了
- Ruling (使用者 2026-12-19 確認): 灰色列在 phase 是 `waiting` 時不套用 — compact 完 context 一定小於 200k，照順序灰壓綠的話「已 compact，等大家好了一起切帳號」永遠顯示不出來；`waiting` 的 session 已經 compact 了，「不參與 compact」不是事實 — 錯了的代價是強制流程不顧 skip 而 compact 完的 session 顯示綠色而不是「已 skip」
- Ruling: 灰色的 cache 冷、context 不足、沒有 tmux/screen 各自判斷，不沿用 `__session_need` 的單一原因 — `__session_need` 先看 context 再看 cache，對照表是 cache 冷在前；各自判斷才能照表格順序 — 錯了的代價是兩個地方各寫一次門檻判斷，改 `__session_need` 的條件時要記得這裡
- Ruling: 照現況補上對照表少的列 (8、10、14、15、16、18，以及 7 的登記板標記) — spec 寫成之後這些狀態仍然存在，沒有列就會掉到綠色的「正常運作」，不是事實；文字只描述現況 — 錯了的代價是多幾列文字要維護
- ~~Ruling: 紅色「看不懂輸入框」同時涵蓋強制流程等框 (E1) 與 `inputbox_fail=1`~~ 已由使用者 2026-12-19 推翻：紅色只在強制流程正在等看不懂的輸入框時出現，`inputbox_fail` 不進說明欄，只在 statusline 顯示。測試列 `status-inputbox-fail-not-red`、`status-inputbox-fail-dialog`
- Ruling: 紅色「草稿清不掉」的判斷是登記板上 `skipped` 加上框裡現在有草稿，跟舊版的 `skipped: input draft` 同一條 — 登記板只記 `skipped`，沒有記原因；nudge 清不掉草稿時記 `skipped` (`__round_nudge_unclaim` 的 rc 1)，gate 自己不能 compact 時也記 `skipped`，只有前者框裡會留著草稿 — 錯了的代價是 gate 記成 `skipped` 的 session 剛好框裡有草稿時也顯示紅色
- Ruling: 逾時的 `compacting` 在 `smart compact` 欄顯示 `compacting`，不像 statusline 顯示 `standby` — 說明寫「compact 超過 15 分鐘沒結束」，旁邊寫 `standby` 會互相矛盾 — 錯了的代價是 status 與 statusline 對同一個 session 顯示不同的 phase
- Ruling: `smart compact` 欄的名單狀態保留 `compacting`、`exempt` 與 `,held`，不在名單上的不接 ` · ` — spec 列的四個是例子；`exempt`/`unhold` 兩個指令要靠它們分辨該用哪個 (故事 18 最後一節) — 錯了的代價是欄位比 spec 的例子多兩種值
- Ruling: 表格上方那一行在有切換失敗的帳號時接「，帳號 <n,n> 切換失敗」 — 舊版有這個資訊，spec 的寫法沒提到要拿掉 — 錯了的代價是那一行比 spec 長
- Ruling: 說明的「15 分鐘」與「200k」從 `SMART_COMPACT_COMPACT_TTL_SEC`、`SMART_COMPACT_MIN_CONTEXT` 算出來 — 常數改了說明不會說錯 — 錯了的代價是常數不是整分鐘或整千時會被捨去
- Ruling: 上色用 SGR 碼 (紅 31、黃 33、藍 34、灰 90、綠 32)，只包住最後一欄的說明 — `column` 算寬度時會把 escape 當成字，放在最後一欄不影響其他欄對齊 — 錯了的代價是終端機不支援 90 時灰色顯示成預設色
- Ruling: `NO_COLOR` 有值 (非空字串) 才算設定 — no-color.org 的定義 — 錯了的代價是 `NO_COLOR=` 這種空值仍然上色
- Ruling: 沒有新增 lib 函式或 state 欄位，`smart-compact-common.sh` 檢查舊版 lib 的那一行不改 — 全部改在 `smart-compact` 這個 CLI — 錯了的代價是無

- 修正輪 2 (使用者 2026-12-19)：`exempt` 與沒有草稿的 `skipped` 的說明改成「已豁免，這次切帳號前不會等它」「這次切帳號前不會等它」，說明欄不用「一輪」；被等的 busy/idle 維持「正常運作」，不加新列
- Ruling: 找不到 transcript 排在 cache 冷之前，跟 spec E 更新後的表格順序 (cache 冷在前) 不同 — 找不到 transcript 時 `hot` 一定是 0，照 spec 的順序這一列永遠顯示不出來，spec 列了它就表示要能顯示 — 錯了的代價是找不到 transcript 的 session 顯示「讀不到對話紀錄」而不是「cache 已冷」
- Ruling (修正輪 1)：`column` 只在 locale 的 charmap 是 UTF-8 時直接跑，否則有 C.UTF-8 就用 `LC_ALL=C.UTF-8` 跑，沒有就印 tab 分隔 — `column` 在 C/POSIX locale 會把中文印成 `\xe5…` — 錯了的代價是系統沒有 C.UTF-8 時不對齊

## Review Focus

spec 暗示但現有測試沒覆蓋、最可能出事的情況，各補一列測試：

1. **compact 完而 context 變小的 `waiting`**：phase `waiting`、context 50000、有登記板，說明是綠色「已 compact，等大家好了一起切帳號」，不是灰色的 context 不足。測試列 `status-waiting-small-context`
2. **cache 冷的 `paused`**：不會被等，說明是灰色「cache 已冷」，`smart compact` 欄仍是 `paused`。測試列 `status-paused-cold-not-yellow`
3. **E8 之後換了帳號的 pause 旗標**：`standby` 帶 `pause=1`、`~/.claude.json` 是另一個帳號，說明照樣是黃色。測試列 `status-pause-flag-other-account`
4. **E1 的等框背景程序已經不在**：`queued` 帶 `box_wait_pid` 但那個 PID 已結束，phase 逾時成 `standby`，說明不是紅色。測試列 `status-box-wait-gone`
5. **escape 只在說明欄**：有色輸出裡，除了說明欄之外沒有 escape，而且每個 escape 都有對應的 reset。測試列 `status-color-only-last-column`
6. **登記板上 `exempt` 而對話框開著**：說明是灰色「已豁免」，不是黃色。測試列 `status-exempt-dialog`
