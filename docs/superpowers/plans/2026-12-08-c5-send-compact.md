# C5：替 cache 還熱的閒置 session 送 /compact Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 一輪進行中，每個在等名單的 session 替閒置、cache 還熱、context 夠大、輸入框是空的其他 session 送 `/compact`，並在登記板記 `sent`，讓它們在 cache 冷掉前 compact 好。

**Architecture:**
- `common-helpers.sh` 新增 `__round_nudge <now>`：在鎖外點名、檢查輸入框，挑出要送的 session，然後在機器鎖底下重讀登記板，確認沒有人剛送過，才送 `/compact` 並記 `sent`
- `__gate` 等名單的那一圈 (`crc=2`，預設模式與 planned 模式共用，被擋住的 PostCompact 也經過它) 在名單不空時呼叫 `__round_nudge`
- 被送的 session 照 C2 的 PreCompact 標 `compacting`，照 C4 在 PostCompact 擋到這一輪結束，不送後續的鍵

**Tech Stack:** bash、`flock`、tmux/screen

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-multi-session-design.md#兩種切換怎麼讓名單上的-session-compact` (以及同一份的〈cache 熱度〉〈登記板記錄的進度〉)

**Ticket:** #69
**Base:** feat/52-smart-compact-multi-session

## Acceptance criteria (逐字取自 #69)

- [ ] 一輪進行中，每個檢查登記板的 session 在機器鎖底下，對 status 是 `idle`/`shell`、cache 還熱、context ≥ 200k、有送鍵目標、輸入框是空的 session 送 `/compact`，並在登記板記 `sent`
- [ ] 已經是 `sent` 而且還沒逾時 (120 秒) 的不再送，逾時沒進到 `compacting` 就可以重送
- [ ] status 是 `waiting` (對話框) 的 session 一律不送鍵，但仍然在名單上
- [ ] cache 冷掉的閒置 session 不送也不等
- [ ] 測試：熱的送、冷的不送、`waiting` 不送但要等、`sent` 逾時重送、輸入框有草稿不送
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- **沒有登記板時行為不變**：hook 對使用者看得到的行為 (stdout、stderr、送出的按鍵、`cswap` 的呼叫、exit code) 與現在相同，既有的測試列不改預期
- **鎖的規則** (同 C2)：機器鎖只在讀寫登記板時拿，持有時不呼叫 helper、不點名、不跑 `cswap`、不 sleep，也不與 session 的狀態鎖同時持有。送鍵 (`__mux_send`) 不 sleep，可以在鎖底下做。`__mux_inputbox_state` 會 sleep 0.1 秒重試，所以在鎖外做
- **常數**：沿用 `SMART_COMPACT_SENT_TTL_SEC` (120)、`SMART_COMPACT_ROUND_POLL_SEC` (15)、`SMART_COMPACT_MIN_CONTEXT` (200000)，不新增數值常數
- **送鍵目標**一律從那個 session 自己的狀態讀 (`__session_roll` 的 `mux`，也就是 `__session_mux`)，不直接 `__state_read`
- **讀別的 session 的狀態鍵**用 `__session_field` (subshell)，不改呼叫端的 `IC_*`
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改 (這份 plan 的〈執行紀錄〉除外)
- **測試只在 Docker 裡跑**：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`，不帶指令時跑 `bash tests/run`
  - worktree 是 bind mount 進 container 的，跑測試時不能改檔。mutant 一個一個做：改、跑、還原，並確認還原了
  - `sig-race-rc-is-flows` (#78) 偶爾失敗是既有問題，失敗時重跑一次，並寫進 report
- 絕不在這台機器上跑 hook、cswap、`smart-compact` 或 role

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **`__round_nudge <now>`** (`common-helpers.sh`)，一律回 0，自己 (`__round_self`) 永遠不送：
  1. 沒有登記板 (`__round_exists`) 就回 0，不點名、不拿鎖
  2. **鎖外挑人**：`__sessions_scan` 的每個 session，`status` 是 `idle` 或 `shell` 的才 `__session_roll`，`need` 是 `yes` 的才算。再排除：
     - 登記板 (不拿鎖讀) 上是 `compacting`、`compacted`、`exempt`、`skipped`，或是 `now - 標記時間 < SMART_COMPACT_SENT_TTL_SEC` 的 `sent`
     - `__session_field <sid> phase` 不是 `standby`、`armed`、`stopped` (其他 phase 代表那個 session 自己的 compact 已經排好或正在等)
     - `__mux_inputbox_state` 不是 `empty` 或 `placeholder` (草稿、看不出來都不送)
  3. **鎖底下送**：沒有候選就回 0。否則 `__round_lock`、`__round_read`，登記板不在就放鎖回 0。每個候選重新看登記板上它的狀態 (同第 2 步的排除條件，`sent` 的逾時用 `now` 算)，還能送才 `__mux_send <mux 的字> "/compact $SMART_COMPACT_NUDGE_COMPACT_TEXT"`。送成功才 `__round_put <sid> sent <now>`，最後 `__round_write` 一次、放鎖
  Ruling: 輸入框在鎖外檢查，鎖底下只重讀登記板就送 — `__mux_inputbox_state` 會 sleep，違反鎖的規則，而兩個等待者同時送同一個 session 的問題靠鎖底下重讀 `sent` 擋住 — 代價：檢查輸入框到送鍵之間使用者剛好開始打字時，`/compact` 會接在草稿後面 (planned 流程送鍵本來就有同樣的窗口)
  Ruling: 只送給 phase 是 `standby`、`armed`、`stopped` 的 session — 其他 phase 是那個 session 自己的 compact 已經排好 (`to-compact`、`queued`、`stopping`)、正在進行 (`compacting`) 或在等 (`waiting`、`continuing`)，再送一次會 compact 兩次 — 代價：phase 卡在逾時前的 session 要等它自己的逾時處理之後才會被送
  Ruling: 鎖外讀到的 status 在送之前不重讀 — 重讀要解析 session 紀錄，接近點名 — 代價：剛好在這幾毫秒內開始工作的 session 收到的 `/compact` 會排在它這一輪之後執行，結果與它自己觸發 compact 相同
- **送的文字**：新常數 `SMART_COMPACT_NUDGE_COMPACT_TEXT='這次 compact 是因為這台機器要切換帳號，趁這個 session 的 cache 還熱先壓縮，不是使用者要求的。摘要請保留目前做到哪裡、完成了什麼，以及每一個還在等使用者回答的問題。compact 之後不要開始新的工作，等使用者的下一個指令。'`，放在其他 `*_COMPACT_TEXT` 旁邊
  Ruling: 用新的 compact 指示，不用計畫流程的 — 計畫流程的文字說「使用者不在場」、「依摘要接著做下一個 task」，閒置 session 的使用者可能就在旁邊，而且 C4 讓這個 compact 結束時不送任何鍵 — 代價：多一段要維護的文字
- **呼叫的地方**：`__gate` 的等待分支 (`crc` 是 2 的那一段)，在 `__clear_hold_until` 之後、`abort_fn` 檢查之前，只在 `$waiting` 不是空的時候呼叫 `__round_nudge "$now"` (名單空、只是別人拿著切換權時不送)。預設模式、planned 模式、`__round_hold` 裡的 gate 都經過這裡，所以 spec 說的「在 `waiting` 等待的，或 gate 正在暫停的」都涵蓋
- **`__round_waiting` 不改**：`sent` 照現在一樣交給點名決定要不要等

## Review Focus

1. **兩個等待者同時替同一個 session 送**：兩個 gate 的鎖外挑人都挑到 sidB，鎖底下第二個重讀登記板看到剛記的 `sent`，只送一次。Task 1 一列 (`nudge-two-waiters-one-send`)
2. **送鍵失敗** (tmux 回非 0)：不記 `sent`，下一圈再試。Task 1 一列 (`nudge-send-fails`)
3. **被送的 session 自己的 compact 已經排好**：phase 是 `queued` 或 `to-compact` 時不送第二個 `/compact`。Task 1 一列 (`nudge-own-compact-queued`)
4. **鍵遺失**：`sent` 之後一直沒進到 `compacting`，120 秒內不重送，仍然在名單上，逾時後重送並更新時間。Task 1 兩列 (`nudge-sent-fresh`、`nudge-sent-expired`)
5. **登記板在挑人與送之間消失** (這一輪結束)：鎖底下讀到沒有登記板，不送任何鍵。Task 1 一列 (`nudge-board-gone`)

## 參考

- **C1、C2、C3、C4 的交接**：#69 的 comment (`__session_roll` 的 `need`/`mux`、`__round_mark ... sent`、送鍵放在 `crc=2`、被擋住的 session 已經是 `compacted`)
- **點名與登記板**：`common-helpers.sh` 的 `__sessions_scan`、`__session_roll`、`__session_need`、`__session_field`、`__round_read`/`__round_put`/`__round_write`、`__round_waiting`、`__gate` 的等待分支
- **送鍵**：`__mux_inputbox_state`、`__mux_send`，前例是 `smart-compact-forced.sh` 的 `__hw_start` 送 `/compact` 的那一段
- **測試前例**：`tests/smart-compact-round.sh` 的 `sim`、`gate_bg`、`wait_rc`、`board`、`bd`、`waiting`；`tests/fakes/tmux`

---

### Task 1: 替閒置熱 session 送 `/compact`

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`SMART_COMPACT_NUDGE_COMPACT_TEXT`、`__round_nudge`、`__gate` 的等待分支)
- Modify: `tests/fakes/tmux` (每個 pane 各自的畫面與游標)
- Test: `tests/smart-compact-round.sh`

**Interfaces:**
- Consumes: C1 的 `__sessions_scan`、`__session_roll`；C2 的 `__round_read`/`__round_put`/`__round_write`/`__round_lock`；C4 的 `__session_field`
- Produces: `__round_nudge <now>` (一律回 0)；登記板的 `session <sid> sent <epoch>`。C7 的 statusline 可能讀 `sent`

- [ ] **Step 1: 讓 fake tmux 分得出 pane**

`tests/fakes/tmux`：設了 `FAKE_SCREEN_DIR` 而且 `$FAKE_SCREEN_DIR/<target>` 存在時，`capture-pane -t <target>` 印那個檔，`display-message -t <target>` 印 `$FAKE_SCREEN_DIR/<target>.cursor`。沒有那個檔時照現在的 `FAKE_SCREEN`/`FAKE_CURSOR`。檔頭註解補上。`sim` 可以加第四個參數指定 pane (預設照舊 `%1`)

- [ ] **Step 2: 寫測試列**

除了最後三列，直接呼叫 `__round_nudge <now>` (自己是 sidA)，登記板由 `board` 寫入，sidB 由 `sim` 做成 (熱、context 300k、pane `%5`，輸入框空)：

```
nudge-hot-idle: sidB idle → FAKE_LOG 有一次送到 %5 的 `/compact <NUDGE 文字>`，登記板有 `session sidB sent <now>`
nudge-shell: sidB status shell → 同上
nudge-cold: sidB idle，transcript 的時間是 2 小時前 → 不送，登記板不變，`__round_waiting` 不含 sidB
nudge-waiting-status: sidB status waiting → 不送，`__round_waiting` 含 sidB
nudge-busy: sidB busy → 不送 (強制切換由它自己的 gate 處理)
nudge-small-context: sidB idle、context 100000 → 不送
nudge-draft: sidB 的輸入框有草稿 → 不送，`__round_waiting` 仍含 sidB
nudge-sent-fresh: 登記板有 `session sidB sent <now-30>` → 不送，`__round_waiting` 仍含 sidB
nudge-sent-expired: 登記板有 `session sidB sent <now-130>` → 送一次，標記時間改成 now
nudge-compacting: 登記板 sidB compacting → 不送
nudge-own-compact-queued: sidB 的狀態 phase=queued (kind forced) → 不送；phase=to-compact 也不送
nudge-armed: sidB 的狀態 phase=armed → 送 (計畫流程的 PreCompact 會接管)
nudge-self: sidA 自己 idle 熱 → 不送給 sidA
nudge-no-board: 沒有登記板 → 不送，也沒有建立登記板的鎖檔
nudge-board-gone: 挑人之後、拿鎖之前登記板被刪 (FAKE_ON_CAPTURE 刪登記板) → 不送
nudge-send-fails: FAKE_FAIL_SEND_KEYS=1 → 登記板沒有 sidB 的 sent
nudge-two-waiters-one-send: 兩個 `__round_nudge` 同時跑 (背景)，sidB 只收到一次 `/compact`
nudge-from-gate: 經過 `gate_bg` (sw2，名單上有 sidB idle 熱)：2 秒內 sidB 收到一次 `/compact`、登記板 `sent`，再過兩圈 POLL (1 秒) 沒有第二次
nudge-from-planned-gate: 同上，但 gate 是 planned 模式
nudge-not-when-list-empty: 名單空、別的 session 拿著切換權 (crc 2 但 `$waiting` 空) → `__round_nudge` 沒被呼叫 (FAKE_LOG 沒有 capture-pane)
```

- [ ] **Step 3: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/smart-compact-round.sh 2>&1 | grep -E "^FAIL"'`
Expected: 「不送」的列可能已經通過 (現在什麼都不送)，送的列都失敗

- [ ] **Step 4: 實作**

照〈決策〉的 `__round_nudge`、文字常數與 `__gate` 的呼叫。`__round_nudge` 上方的註解寫出挑人的條件、鎖外與鎖底下各做什麼、以及為什麼輸入框在鎖外檢查。`__gate` 等待分支的註解補一句送 `/compact` 的事。

每個新的判斷各做一個 mutant (拿掉鎖底下重讀 `sent`、拿掉 phase 過濾、拿掉輸入框檢查、拿掉 `$waiting` 不空的條件、送失敗也記 `sent`)，每個都要有一列抓到

- [ ] **Step 5: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS

- [ ] **Step 6: Commit**

```bash
git add ansible/roles/claude_code/files/common-helpers.sh tests/fakes/tmux tests/smart-compact-round.sh
git commit -m "feat(claude): 一輪進行中替 cache 還熱的閒置 session 送 /compact (#69)"
```

## 執行紀錄

commit 範圍：364d784..0e01d0e。做出來的東西與上面〈決策〉不同或多出來的地方，以做出來的為準：

- **輸入框有草稿的 session 記成 `skipped`，這一輪不等它**：〈決策〉與測試列 `nudge-draft` 寫的「不送，仍在名單上」不成立。spec 的 Out of Scope 寫明現行規則是「輸入框有草稿就不參與」，而一直等它會讓這一輪卡到它的 cache 冷掉 (最多 1 小時)。`skipped` 在鎖底下照送鍵的規則重新確認後才寫，`compacting`、`compacted`、`exempt` 不會被蓋掉，之後它自己 compact 時 PreCompact 仍會改成 `compacting`。看不出輸入框的 (`unsure`，例如 copy mode) 不記，每一圈再試
- **看的是 session 實際的 phase**：〈決策〉的「phase 是 `standby`、`armed`、`stopped` 才送」改成用 `__phase_display` 讀 (逾時的 phase 算 `standby`，同 statusline)，只送 `standby` 與 `armed`。還沒逾時的 `stopped` 不送，因為它大約 60 秒內會自己送 `/compact`，compact 完還會送「繼續」，被別人搶先的話會用錯的摘要指示，也少了「繼續」。卡在逾時 phase 的閒置 session 原本永遠不會被送，現在逾時之後會送
- **半送出的 nudge 補送 CR**：`/compact` 的文字送到了、CR 沒送到時，tmux 上比對輸入框的文字與 nudge 文字相同 (去掉空白，同 `__hw_resume`)，只補送 CR。screen 看不到輸入框的文字，照草稿處理 (不參與)
- **一個一個處理**：每個候選各自「鎖外檢查輸入框 → 拿鎖、重讀登記板、送鍵或記 `skipped`、寫入、放鎖」，不是先檢查完所有輸入框再一起送，讓檢查到送鍵之間只隔一次輸入框檢查
- **sessionId 含空白的不送**：這種 sessionId 寫不進登記板，送了也記不下 `sent`，會每一圈重送
- **測試列名稱與〈Review Focus〉不同**：`nudge-own-compact-queued` 拆成 `nudge-phase-queued`、`nudge-phase-to-compact`，`nudge-compacting` 是 `nudge-board-compacting`，`nudge-armed` 是 `nudge-phase-armed`，`nudge-phase-stopped` 改成 `nudge-phase-stopped-young` (不送) 與 `nudge-phase-stopped-old` (送)
- **`nudge-not-when-list-empty` 用 `GATE_PRE` 換掉 `__round_nudge`**：名單空的時候真正的 nudge 本來就挑不到人 (候選都在名單上)，外部看不出差別，只能觀察它有沒有被呼叫。旁邊有一列對照組確認名單不空時會呼叫
- **fake tmux 分得出 pane**：`FAKE_SCREEN_DIR/<pane>` 與 `<pane>.cursor`，沒有時照舊用 `FAKE_SCREEN`/`FAKE_CURSOR`

### 裁決

- Ruling: 輸入框在鎖外檢查，鎖底下只重讀登記板就送 — `__mux_inputbox_state` 會 sleep，違反鎖的規則，兩個等待者重複送靠鎖底下重讀 `sent` 擋住 — 代價：檢查到送鍵之間使用者剛好開始打字時，`/compact` 會接在草稿後面
- Ruling: 鎖外讀到的 status 在送之前不重讀 — 重讀要解析 session 紀錄，接近點名 — 代價：剛好開始工作的 session 收到的 `/compact` 排在它這一輪之後執行
- Ruling: 用新的 compact 指示 (`SMART_COMPACT_NUDGE_COMPACT_TEXT`)，不用計畫流程的 — 閒置 session 的使用者可能在旁邊，而且這個 compact 結束時不送任何鍵 — 代價：多一段要維護的文字
- Ruling: tmux 上認出自己半送出的 nudge，只補送 CR — 強制流程的 `__hw_resume` 已經用同樣的比對 — 代價：screen 上半送出的 nudge 照草稿處理，這一輪不等那個 session
- Ruling: 依 `__phase_display` 決定，只送 `standby` 與 `armed` — 還沒逾時的 `stopped` 即將自己 compact 並送「繼續」 — 代價：`idle_prompt` 一直沒來的 `stopped` session 要等 900 秒逾時才會被送
- Ruling: 輸入框有草稿就記 `skipped`，`unsure` 每一圈再試 — spec 的 Out of Scope 寫明「輸入框有草稿就不參與」，plan 的測試列寫反了 — 代價：使用者之後清掉草稿，這一輪也不會等它
- Ruling: 強制切換開始的一輪，第一次送鍵等到第一個 `crc=2` 的等待 (通常是發起者自己的 PostCompact) — 在 defer 的分支送鍵會讓每個帳號用完的 session 在 PreToolUse 都多一次點名，直到它進入 queued — 代價：發起者這一輪的工作加上它的 compact 那幾分鐘內 cache 冷掉的 session 錯過便宜的 compact
- Ruling: 送文字與送 CR 之間收到 SIGTERM 不另外處理 — tmux 下一圈會補送 CR，screen 照草稿處理 — 代價：screen 上那個 session 這一輪不被等
- Ruling: 在機器鎖底下送鍵不加逾時 — 同一個 pane 的鎖外 capture 會先卡住 — 代價：持有鎖時 tmux/screen client 卡住，全機都讀寫不了登記板

### 沒有修的 Minor

- 每一圈點名做兩次 (`__round_waiting` 與 `__round_nudge`)，候選的 pane 也各 capture 一次
- 送鍵成功後 `__round_write` 失敗會失去 `sent`，15 秒後重送
- 沒有測試列涵蓋換行成好幾行的 nudge (依 `__mux_box_scan` 只加空白地接起來，同 `__hw_resume`)
- 第二輪才逐個送，phase 在第一輪讀，期間變成 `stopped` 的 session 仍可能被送 (與「看過之後才打的草稿」同類)
- `__round_nudge` 裡新的 `if`/`__mux_send` 有三行程式碼約 106 到 114 欄
- `planned-round-joins-existing-done` 在一次 round 檔的執行中失敗過一次，重跑通過 (它的 session 都是 busy，與 nudge 無關)

### 誤報

無
