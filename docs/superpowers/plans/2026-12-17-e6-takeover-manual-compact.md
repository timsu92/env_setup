# E6：接手之後手動 compact 也問要不要換帳號 Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-16-smart-compact-cleanup-design.md` 〈行為修正〉的「接手之後自己 compact 也問要不要換帳號」，以及 user story 7 到 10

**Ticket:** #121 (以 comment「範圍縮小 (使用者 2026-12-16)」與 spec 為準，本文是舊範圍)

**Base:** `feat/115-smart-compact-cleanup` (8db2b8d，已包含 E1 到 E5)

**Goal:** 計畫流程被使用者接手 (在 `to-compact` 之後的階段說話，回到 `standby` 並設 suppress) 之後，同一個窗口內使用者手動 `/compact` 時，compact 完照計畫流程 compact 完的規則問 helper 的 `planned`，回 `switch` 就開始或加入等待切換、照常切帳號，回 `stay` 什麼都不做，兩種都不送「繼續」。平常 `standby` 時的手動 compact 與 auto-compact 維持現狀。

## Acceptance criteria (依 #121 的範圍縮小 comment 與 spec 改寫)

- [ ] 接手之後同一個窗口內的手動 `/compact`：PostCompact 問 helper 的 `planned`，`switch` 就照常切帳號 (開始或加入等待切換)，`stay` 什麼都不做，都不送「繼續」，被擋下的 prompt 或排隊的訊息照現有規則處理
- [ ] 平常 `standby` 時的手動 compact 不問 helper、不開始等待切換 (一列測試固定現狀)
- [ ] Claude Code 的 auto-compact 不問 helper、不開始等待切換 (一列測試固定現狀，接手之後也一樣)
- [ ] 這個窗口下過 skip 的 session 不問也不切
- [ ] 已經有等待切換在進行時，compact 照舊由強制流程的 PostCompact 留住，不重複處理
- [ ] 不看 task 預算與 context 門檻
- [ ] 接手造成的 suppress 與逾時造成的 suppress 分得開 (state 多一個欄位，舊 state 檔沒有它時當成不是接手)
- [ ] hook 測試涵蓋；端到端測試加「接手之後手動 compact 換帳號」情境；`docs/smart-compact.md` 更新

## 做法

1. **接手的記號** (`feat`，先寫測試)：state 多一個數字欄位 `suppress_takeover`，預設 0。使用者說話造成的接手設成 1：`__on_prompt` 接手 `continuing`、`__on_prompt` 呼叫的 `__planned_takeover nonstandby`、`__release_waiting` (`waiting` 時說話)。其他設 suppress 的地方設成 0：逾時與 signal (`__suppress_from_armed`)、`/smart-compact-skip`、`PreCompact` 看到別人的 compact、各種失敗 (沒有 tmux/screen、輸入框)。清掉 suppress 的地方一併清成 0
2. **`PreCompact` 把接手之後的手動 compact 當成流程的 compact** (`feat`，先寫測試)：phase 是 `standby`、`trigger` 是 `manual`、`suppress=1` 而且 `suppress_takeover=1`、`skip=0`、沒有登記板，而且 suppress 記的帳號與窗口還是現在的 (`__suppress_holds`，用拿鎖之前問的 helper `current`) 時，跟 `paused` 時使用者自己 compact 一樣進入 `compacting` 並設 `user_compact=1`。條件在鎖底下重新判斷
3. **`PostCompact` 收尾保留接手的 suppress** (`feat`，先寫測試)：`user_compact=1` 的收尾原本回到 `standby` 並清掉 suppress，接手來的 (`suppress_takeover=1`) 回到 `standby` 但 suppress 與記號都留著，所以 `stay` 時狀態跟 compact 之前一樣。切了帳號時 suppress 的帳號已經不是現在的，下一次計算時照舊失效
4. **舊版 lib 的檢查**：`smart-compact-common.sh` 檢查舊版 `common-helpers.sh` 的那行，除了 `__pid_alive` 也看 `__SC_STATE_KEYS` 有沒有 `suppress_takeover`
5. **端到端情境** `takeover-manual-compact`：真的 Claude Code，state 種成計畫流程的 `continuing`，使用者送一句話接手，再打 `/compact`，看到 compact 一次、切帳號一次、沒有「繼續」，最後回到 `standby` 而 suppress 還在
6. **文件**：`docs/smart-compact.md` 的狀態欄位 (`suppress_takeover`、`user_compact`)、故事 4 的〈使用者自己 `/compact`〉那條與 skip、故事 14 (一輪進行中) 與故事 20 的 `user_compact` 收尾

## 決策

- Ruling: 記號是新的數字欄位 `suppress_takeover`，不改 `suppress` 的值域 — `suppress` 是 0/1，讀的地方 (statusline 的 `suppressed`、`__on_post_tool_use` 的失效判斷) 都只看它是不是 1，改成 2 要改每個讀的人；新欄位在舊 state 檔裡沒有，讀成 0，就是「不是接手」，行為跟現在一樣 — 錯了的代價是部署空檔裡舊版 hook 重寫 state 時丟掉記號，那次接手之後的手動 compact 不換帳號 (跟現在一樣)
- Ruling: 只有「使用者說話」造成的接手設記號 (`continuing`、`__planned_takeover nonstandby` 由 prompt 觸發、`waiting` 的 `__release_waiting`)，`PreCompact` 看到別人的 compact、沒有 tmux/screen、輸入框失敗、逾時、signal (含 `smart-compact unhold`) 與 skip 都不設 — spec 定義的接手是「to-compact 之後的階段說話」，其他路徑是流程自己放棄或使用者說了別管它 — 錯了的代價是某條不設記號的路徑之後使用者手動 compact 不換帳號 (跟現在一樣)
- Ruling: 在 `PreCompact` 決定，進入 `compacting` 並設 `user_compact=1`，`PostCompact` 走 `paused` 時使用者自己 compact 的同一條路 — spec 說「跟 `paused` 時使用者自己 compact 一樣 (`user_compact`)」；在 `PreCompact` 進入 `compacting` 也讓 statusline、`smart-compact status` 與點名看到正在 compact，`compacting` 的逾時也照舊保護它 — 錯了的代價是 `PreCompact` 之後 compact 被取消或失敗而沒有 `PostCompact` 時，900 秒後才逾時回到 `standby` (suppress 改成 `armed_*` 的，記號清掉，`docs/smart-compact.md` 有寫)
- Ruling: 「同一個窗口」用 `__suppress_holds` 比對 helper 的 `current`，helper 在拿鎖之前問，只在其他條件都成立時問 — 這跟 suppress 本身失效的判斷是同一條，不另寫一份；只有接手之後的手動 compact 才多一次 helper 呼叫 — 錯了的代價是 helper 卡住時 `PreCompact` 晚一點開始 compact。helper 失敗或沒有用量資料時當成還在同一個窗口 (跟 suppress 一樣)，之後由 `planned` 決定
- Ruling: `PreCompact` 時已經有登記板就不接，留給強制流程的 `PostCompact` 留住 — spec 說已經有等待切換時照舊由強制流程留住、不重複處理；`PreCompact` 與 `PostCompact` 之間才出現的登記板由計畫流程的 gate 加入 (跟 `paused` 一樣) — 錯了的代價是兩者之間剛好開始一輪時，被擋下的 prompt 走計畫流程 `waiting` 的規則 (接手並放開 `PostCompact`) 而不是強制流程留住時的規則 (擋下、等完再送)
- Ruling: `skip=1` 就不接，不看 skip 的窗口還算不算 — 接手要先進入 `armed`，進入 `armed` 前失效的 skip 已經被清掉，所以帶著記號又有 `skip=1` 只會是接手之後才下的 skip — 錯了的代價沒有
- Ruling: `trigger` 不是 `manual` (auto-compact) 就不接，接手之後也一樣 — spec 只有手動 `/compact` 這一條，auto-compact 維持現狀 — 錯了的代價是接手之後 auto-compact 完沒換帳號 (跟現在一樣)
- Ruling: 收尾時接手來的 suppress 與記號都留著，不論有沒有切帳號 — spec 說 `stay` 什麼都不做；`PostCompact` 結束時不知道這次有沒有切 (`planned` 可能由別的 session 的 gate 切)，而切了之後 suppress 的帳號已經不同，下一次計算時失效、記號也比對不過 — 錯了的代價是切帳號之後 state 裡留著一份舊帳號的 suppress，直到下一次 task 完成時清掉
- Ruling: `to-compact` 時說話接手，而流程自己打的 `/compact` 接著才執行時，照樣當成接手之後的 compact，問 `planned`，該換就換、不送「繼續」(使用者 2026-12-17 決定，review I-1 的選項 B) — 不論是誰打的，compact 已經發生了，所以趁這次換帳號。hook 其實分得出來 (`PreCompact` 的 `custom_instructions` 帶著 `SMART_COMPACT_PLANNED_COMPACT_TEXT`)，原本寫的「分不出是誰打的」是錯的。這只會在撞時間時發生：流程只在 idle 時打 `/compact`，平常不會排隊，只有流程看完框、按 Enter 之前使用者剛好送出訊息才會 — 錯了的代價是這種情況會換帳號，但不送「繼續」，使用者接手的意思照樣成立
- Ruling: `compacting` (`user_compact=0`，流程自己的 compact) 時說話，phase 維持 `compacting` 並設 `user_compact=1` 與接手的 suppress，不再回到 `standby` (Codex review 的 P2，順序二) — 撞時間時 `PreCompact` 可能先把 `to-compact` 改成 `compacting`，接手再寫 `standby` 就蓋掉它，`PostCompact` 看到 `standby` 不問 helper，跟上一條的決定不一致；手動 compact 期間的 prompt 要等 hook 結束才觸發 (spike E6)，所以實際上只有這種撞時間會走到 — 錯了的代價是 compact 期間說話不再取消這次換帳號 (照樣不送「繼續」)。`paused` 時使用者自己 compact 的那次 (`user_compact=1`) 照舊回到 `standby`
- Ruling: `PreCompact` 拿鎖之前看到 `to-compact` 而沒問 helper，鎖底下卻已經是接手的 `standby` 時，放掉鎖去問 helper，再拿鎖重新判斷一次 (Codex review 的 P2，順序一) — helper 不能在鎖底下問；只重來一次，因為第二次之間再變的只會是更新的接手或逾時，照鎖底下的狀態處理即可 — 錯了的代價是極少數連續撞時間時這次不換帳號 (跟 E6 之前一樣)
- Ruling: 舊版 lib 的檢查看 `__SC_STATE_KEYS` 有沒有 `suppress_takeover`，`__pid_alive` 的檢查也留著 — 這個版本在 `common-helpers.sh` 加的是 state 欄位而不是函式，舊的 `common-helpers.sh` 不認得這個欄位時，新的 hook 讀不到它 (`set -u` 下直接出錯) 而且會寫回一份沒有記號的 state — 錯了的代價是之後加欄位或函式都要記得改這一行
- Ruling: prompt 第一次拿鎖時看到流程自己的 `compacting` (`user_compact=0`)，就在同一個鎖裡改成接手的 compact (`user_compact=1`、suppress 先用 `armed_*`、`suppress_takeover=1`)，放鎖之後才換上 budget 的窗口；第一次看到 `to-compact` 而接手寫入時已經是 `compacting` 或 `waiting` 的也保留 (Codex 複審的 P2) — 只在第二次拿鎖時判斷的話，helper 問到一半時 `PostCompact` 已經進入 `waiting`，接手改寫成 `standby` 就讓 `planned` 的切換中止。`waiting` 只在第一次看到 `to-compact` 時保留，第一次就看到 `waiting` 的照舊放開 `PostCompact` — 錯了的代價是撞時間時說的話不再取消這次換帳號 (照樣不送「繼續」)
- Ruling: 取消的 compact 卡在接手的 `compacting` (`user_compact=1`、`suppress_takeover=1`) 時，新的手動 compact 照樣當成接手之後的 compact，phase 重新從 `compacting` 開始 (re-review N-1) — Claude Code 同時只跑一個 compact，新的 `PreCompact` 就是上一次已經結束的可靠證據；說話時 hook 分不出 compact 是在跑還是取消了，所以說話照一般規則處理，不另外猜 — 錯了的代價沒有，那個 compact 不會再有 `PostCompact`
- Ruling: `PreCompact` 放鎖重來只有一次，第二次拿鎖時又對不上 (例如逾時寫了不是接手的 `standby`) 就照鎖內的狀態處理，這次不換帳號 (測試列 `takeover-before-precompact-lock-again`) — 連續撞時間極少見，多重來幾次也不保證 — 錯了的代價是那次不換帳號，跟 E6 之前一樣

## Review Focus

這五個輸入最可能出事，做法裡的基本列 (接手之後手動 compact 切與不切、平常 `standby` 的手動 compact、逾時的 suppress) 沒有涵蓋，各補一列測試：

1. **接手之後窗口已經 reset (或帳號換了) 才 compact**：不接，phase 維持 `standby`。測試列 `takeover-compact-window-reset`、`takeover-compact-account-changed`
2. **接手之後 auto-compact**：不接。測試列 `takeover-compact-auto`
3. **接手之後先下 `/smart-compact-skip` 再 compact**：不接。測試列 `takeover-skip-then-compact`
4. **接手之後 compact 時已經有別人的等待切換**：計畫流程不接，phase 維持 `standby`，留給強制流程。測試列 `takeover-compact-round-on`
5. **helper 失敗或回 error**：`PreCompact` 時 `current` 失敗照樣接 (`takeover-compact-helper-error`)，`PostCompact` 時 `planned` 回 error 就不切、不送「繼續」，回到 `standby` 而 suppress 留著 (`takeover-pc-planned-error`)
