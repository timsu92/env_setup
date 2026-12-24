# E12：cache 冷了一律不等 Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-16-smart-compact-cleanup-design.md` 〈行為修正〉的「cache 冷了一律不等」與「強制流程看不懂輸入框」的 nudge 那一點 (使用者 2026-12-16 決定，撤回 E1 #116 的裁決)

**Ticket:** #127

**Base:** 97e5e6a (`feat/115-smart-compact-cleanup`，已包含 E1 到 E8)

**Goal:** 點名不論 session 的 `status` 是什麼，cache 冷了就不等它、不替它送 `/compact`。強制流程在等輸入框看得懂的 session 不再算成等使用者操作，照原本的規則擋閒置 session 的 nudge，窗口 reset 時也不因它結束這一輪。

## Acceptance criteria (逐字取自 #127)

- [ ] `waiting` (對話框) 而 cache 冷：不在名單上，另一個 session compact 完就切
- [ ] `busy` 而 cache 冷：不在名單上
- [ ] cache 熱的 `waiting`/`busy` 行為不變 (照樣等)
- [ ] `__round_waits_user` 拿掉強制流程等輸入框的那個判斷；測試列 `unsure-round-nudge-not-held` 改成新的預期 (照樣擋 nudge)；E7 的 `reset-dissolve-box-wait` 跟著改成新的預期 (等輸入框的 session 不算等使用者操作，所以窗口 reset 時不因它結束這一輪)
- [ ] `smart-compact status` 的說明顯示「cache 已冷，不參與 compact」(若 E9 已合併) 或 compact 欄的 `no: cache cold`
- [ ] round 測試涵蓋；`docs/smart-compact.md` 的點名條件更新，並拿掉 nudge 那段「強制流程在等輸入框看得懂的不擋」的說明

## 現況

- **`__session_need`** (`smart-compact-round.sh`)：只有 `idle`/`shell` 才比 `hot_until` 與 `now`，`busy`/`waiting` 不看 cache。點名 (`__round_waiting_detail`)、nudge 的挑選 (`__round_nudge`)、gate 自己的 session (`__round_self_working`) 與 `smart-compact status` 的 compact 欄都經過 `__session_roll` 用它
- **`__round_waits_user`**：`queued:forced`/`stopping:forced` 而 `box_wait_pid` 的程序活著時回 0。`__round_nudge_held` 與 `__round_self_working` 因此不把這種 session 算成在工作，`__round_reset_dissolve` 把它算成等使用者
- E9 (#124) 還沒做，status 沒有說明欄，所以 AC 第 5 項走 compact 欄的 `no: cache cold`

## 做法

1. **測試先改成新的預期並確認失敗** (`test`)：
   - `tests/smart-compact-sessions.sh`：`need-busy-cold`、`need-waiting-cold`、`need-busy-hot-edge` 新增；原本拿 `hot_until=0` 測其他條件的 `busy`/`waiting` 列 (`need-busy-big`、`need-waiting`、`need-context-edge`、`need-context-unknown`) 改成 cache 熱，讓它們繼續測原本的條件；`status-busy-cold` 新增 (AC 5)；`status-unreadable-transcript-busy` 改成 `no: cache cold`
   - `tests/smart-compact-round.sh`：`waiting-busy-cold-excluded`、`waiting-dialog-cold-excluded`、`cold-dialog-switches`、`cold-busy-switches`、`nudge-busy-cold-does-not-hold`、`nudge-held-by-box-wait`、`nudge-box-wait-idle-does-not-hold`、`waiting-box-wait-cold-excluded` 新增；`reset-dissolve-box-wait` 從迴圈拿出來，拆成 `reset-dissolve-box-wait-busy` 與 `reset-dissolve-box-wait-idle` (review 後拆開)，預期改成跟 `reset-busy-keeps-waiting` 一樣 (gate 放行、這一輪繼續、沒有放行標記)
   - `tests/smart-compact-forced-unsure.sh`：`unsure-round-nudge-not-held` 改名 `unsure-round-nudge-held`，預期改成 `held`
2. **改程式** (`fix`)：
   - `__session_need`：cache 冷的判斷不再限 `idle`/`shell`，順序維持 status、mux、context、cache
   - `__round_waits_user`：拿掉 `queued:forced|stopping:forced` 那一行與註解裡的那一句
3. **文件**：`docs/smart-compact.md` 的點名條件、故事 2〈一輪照樣等它〉、故事 11 步驟 2 與挑選條件、故事 12 〈仍然在名單上〉、故事 13 的排除原因與〈點名不再需要它〉、故事 15 的等使用者操作定義、故事 20 的「cache 冷了點名自然不等它」。spec D 沒有被推翻的段落 (它只寫 `paused` 的 cache 冷了不等，跟新規則一致)，不改

## 決策

- Ruling: 原因文字維持 `cache cold`，只拿掉 status 的限制 — AC 5 在 E9 之前要的就是 compact 欄的 `no: cache cold`，callers 只比 `yes` — 錯了的代價是 E9 要另外把這個原因對應到說明文字 (它本來就要做)
- Ruling: 讀不出 cache 熱度 (transcript 讀不到、時間不是數字) 的 `busy`/`waiting` 跟 `idle` 一樣當成冷 — `__cache_hot_until` 讀不出就回 0，分不出「冷」與「不知道」；要分得改它的介面，而 spec 的規則只有「冷了就不等」 — 錯了的代價是 transcript 讀不到的工作中 session 不再被等，切帳號後全價重讀 (原本這種 session 被當成要等)
- Ruling: 等輸入框的 session 照 `__round_nudge_held` 原本的規則：只有 `status` 是 `busy` 的才擋 nudge，`idle` 的 (停下指示已經讓它停下) 不擋 — spec 寫「照原本的規則把它算成正在工作的 session」，原本的規則就是只看 `busy`；`idle` 的已經停下，`/compact` 要等使用者讓框變得看得懂之後才由背景程序打出，什麼時候會發生無法預期，擋下的話閒置 session 可能等到 cache 快冷 — 錯了的代價是停下來等輸入框的 session 不擋別人的 nudge，閒置 session 比它早 compact。測試列 `nudge-box-wait-idle-does-not-hold`
- Ruling: gate 自己的 session (`__round_self_working`) 跟著同一條規則：cache 冷的不算在工作，不擋 nudge，也不擋窗口 reset 的結束 — 它經過同一個 `__session_need`，spec 說強制流程的 gate 在它自己的事件照常處理它 — 錯了的代價是 gate 自己的 session 跑了一小時以上的工具時，閒置 session 比它早被 nudge
- Ruling: 沒有新增 lib 函式或 state 欄位，`smart-compact-common.sh` 檢查舊版 lib 的那行不改 — 只改兩個函式的判斷 — 錯了的代價是部署空檔內舊 lib 配新 hook 時仍照舊規則點名，下一次 `install_hooks` 就一致
- Ruling: `unsure-round-nudge-not-held` 改名為 `unsure-round-nudge-held` — 預期反過來後舊名字會誤導；AC 要的是改成新預期 — 錯了的代價是找舊列名時要看這份 plan

## Review Focus

這幾個情況 spec 暗示但原本的測試沒覆蓋，各補一列：

1. **對話框冷了，另一個 session compact 完就切** (AC 1 的後半)：登記板上 sidA `compacted`，sidB 開著對話框而 cache 冷，sidA 的 gate 拿到切換權並切換、刪登記板。測試列 `cold-dialog-switches`；`busy` 的同一情況 `cold-busy-switches`
2. **冷掉的 `busy` 不擋閒置 session 的 nudge**：它不在名單上，所以 cache 還很熱的閒置 session 不用等它開始 compact。測試列 `nudge-busy-cold-does-not-hold`
3. **等輸入框的 `busy` session 擋 nudge** (E1 撤回的裁決)：在 round 測試裡直接寫出這個狀態，閒置 session 不被送。測試列 `nudge-held-by-box-wait`；停下來 (`idle`) 的同一狀態不擋，`nudge-box-wait-idle-does-not-hold`
4. **等輸入框而 cache 冷**：強制流程還在 `queued`，但點名不再等它。測試列 `waiting-box-wait-cold-excluded`
5. **熱度剛好等於 now 的 `busy`**：算冷 (跟 `idle` 的邊界一樣)。測試列 `need-busy-hot-edge`
6. **讀不到 transcript 的 `busy`**：見決策第 2 條。測試列 `status-unreadable-transcript-busy`

AC 3 (cache 熱的 `waiting`/`busy` 照樣等) 由既有列守住：`waiting-need-yes`、`nudge-waiting-status`、`nudge-held-by-busy`、`reset-busy-keeps-waiting`、`reset-mixed-keeps-waiting`、`status-waiting-for`。
