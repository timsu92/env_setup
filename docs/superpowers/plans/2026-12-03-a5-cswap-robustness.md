# A5：呼叫 cswap 的穩健性 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** cswap 卡住或切換失敗時，hook 不會被拖住或無限重試，「切換沒生效」的判斷與訊息也變得正確。

**Architecture:** helper 的 `cswap list` 包上 timeout，並新增 `--exclude` 讓呼叫端排除這次等待裡切換失敗的帳號 (helper 維持唯讀，失敗名單由呼叫端記)。common-helpers 新增一個切換函式：跑 `cswap switch` (有 timeout)、看結束碼、再讀 helper 的 `accounts` 確認目前帳號真的換成目標。gate 與 ideal-compact 的 PostCompact 都改用它，失敗的帳號加進這次等待的排除名單。

**Tech Stack:** bash、jq、python3

**Spec:** `docs/superpowers/specs/2026-12-03-account-judgement-design.md#呼叫-cswap-的穩健性` (前四點，第五點的時區是 A6 #58)

**Ticket:** #57
**Base:** feat/50-account-judgement

## Acceptance criteria (逐字取自 #57)

- [ ] `cswap list` 加 30 秒 timeout，逾時視為 helper 錯誤 (放行並在 stderr 說明)
- [ ] `cswap switch` 檢查結束碼，並重新讀取目前帳號，確認真的換成目標帳號
- [ ] 同一次等待 (gate 的一次迴圈，或 ideal-compact PostCompact 的一次等待) 裡，切換失敗的帳號不再當成目標，改挑下一個候選。全部失敗就照「沒有可用帳號」處理 (稽核第 7 項)
- [ ] 「切換沒生效」只在 helper 這次的目標與上一次相同時成立。目標不同就直接切，不印訊息，也不睡 30 秒 (稽核第 14 項)
- [ ] 有測試：切換沒生效、目標改變、`cswap list` 逾時、`cswap switch` 結束碼非 0
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- helper 維持唯讀，只呼叫 `cswap list --json` (`hwap-helper.sh:2-4`)
- jq 路徑與 python 路徑對同一輸入必須輸出相同
- 沒給 `--exclude` 時，helper 每個模式的輸出都跟現在一樣
- 未納管的登入永遠不 `cswap switch` (A4 #56，`hwap-helper.sh` 的 `unmanaged`)
- timeout 的寫法沿用 A4 的 `__cswap_add` (`common-helpers.sh`)：先探測 `timeout -k` 可不可用，可用就加 kill-after，否則退回 plain `timeout`，沒有 `timeout` 就直接執行；放背景並把 pid 放進 `__SLEEP_PID`，讓 caller 的 SIGTERM trap 能立刻中斷
- 測試只在 Docker 裡跑：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`。測試只用 `tests/fakes/cswap`

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **`cswap list` 的 timeout 在 helper 裡**：`CSWAP_LIST_TIMEOUT_SEC=30`、kill-after 5 秒 (測試可用環境變數覆寫，名稱照 helper 其他 test seam 的 `HWAP_` 前綴)。逾時 (124，或有 `-k` 時的 137) 回 `error:cswap_timeout`，其他非 0 照舊 `error:cswap_list_failed`。gate 對所有 `error:*` 已經是放行並在 stderr 說明 (`common-helpers.sh` 的 `__gate`)，不用改。helper 不 source common-helpers，所以探測的那幾行在 helper 裡自己寫一份，註解指向 `__cswap_add`
- **`--exclude <n>[,<n>...]`**：判斷模式 (`hwap-helper.sh --exclude 2,3`，也可以跟 `--with-usage` 一起) 與 `planned` 模式 (`hwap-helper.sh planned --exclude 2`) 接受。列出的編號不是候選帳號 (`switch` 不會回它們)，但仍然在等待池裡 (它的 reset 仍然是「何時有帳號可用」的資訊)。格式不對的值 (非數字) 忽略那一個。`current`、`accounts` 不接受也不需要
- **切換函式 `__switch_to <num>`** (common-helpers.sh)：
  - 跑 `cswap switch <num>` (timeout 照 Global Constraints，`CSWAP_SWITCH_TIMEOUT_SEC=30`)，結束碼非 0 回 1
  - 結束碼 0 時讀 `"$__HWAP_HELPER" accounts`，找第三欄是 1 的那一列，它的第一欄等於 `<num>` 才回 0，否則回 1 (切換「沒生效」)。讀不到 (helper 錯誤、沒有 active 的列) 也回 1
  - 只負責一次切換與確認，不印訊息、不睡
- **gate**：`__gate` 這一次呼叫裡記一份失敗名單 (逗號分隔的編號) 與上一次的目標。每次問 helper 都帶 `--exclude <名單>` (名單空時不帶)。拿到 `switch n`：
  - `n` 跟上一次的目標相同 (上一次 `__switch_to` 回 0，helper 卻又要切到同一個)：印「switching to account n did not take effect」，把 `n` 加進名單，不切，重問 helper
  - 否則呼叫 `__switch_to n`。回 0：記下目標，重問 helper。回 1：把 `n` 加進名單，印一行說明 (結束碼非 0 或確認失敗)，重問 helper
  - 舊的「同一目標睡 30 秒再試」拿掉。全部候選都失敗時 helper 自然回 `wait` (或 A3 的 `wait <now+300> 0`)，照一般等待處理
  - `defer` 時 (hwap 的 compact-before-switch) 照舊不切，直接回 5
- **ideal-compact 的 PostCompact**：`__pick_switch` 問 `planned` 時帶 `--exclude <這次 PostCompact 的失敗名單>`，改用 `__switch_to`。失敗就把編號加進名單，下一輪會挑別的。`PC_LAST_SWITCH` 的角色由名單取代 (成功切過去的帳號已經是 active，`planned` 不會再回它)，但 PostCompact 也會呼叫 `__gate`，兩邊的名單各自獨立 (spec 的「同一次等待」各是一份)
- **常數**：common-helpers.sh 新增 `CSWAP_SWITCH_TIMEOUT_SEC=30`，與 `CSWAP_ADD_KILL_AFTER_SEC` 共用 kill-after (改名成通用的名字可以，但要保留舊名作為相容或一併改掉所有引用)

## Review Focus

1. **cswap 的鎖讓 `cswap switch` 暫時失敗**：那個帳號在這次等待裡被排除，gate 改挑下一個或等待，不會每 30 秒無限重試。Task 2 的「switch rc 1 → 改切下一個」測試釘住它
2. **切換成功但 cswap 的 `list` 還沒反映** (確認讀到舊的 active)：當成失敗、排除、挑下一個。代價是可能多切一次。Task 2 的「rc 0 但 active 沒變」測試釘住它
3. **所有候選都失敗**：helper 帶著完整的排除名單回 `wait`，gate 照常等，不放行也不空轉。Task 2 的測試釘住它
4. **statusline 每次重繪都跑 helper**：`cswap list` 卡住時最多等 30 秒加 kill-after，然後顯示 hwap error。Task 1 的逾時測試釘住 helper 這一端
5. **SIGTERM 在 `cswap switch` 執行中到達**：caller 的 trap 立刻生效 (pid 在 `__SLEEP_PID`)。Task 2 加一列

---

### Task 1: helper 的 `cswap list` timeout 與 `--exclude`

**Files:**
- Modify: `ansible/roles/claude_code/files/hwap-helper.sh` (常數、引數解析、`cswap list` 的呼叫、判斷模式與 `planned` 的候選過濾、檔頭說明)
- Modify: `tests/fakes/cswap` (`list` 可延遲、可忽略 TERM，例如 `STUB_LIST_SLEEP`，照 `add` 的做法)
- Create: `tests/hwap-helper-robustness.sh` (或併入既有的 helper 測試檔，兩條路徑)

**Interfaces:**
- Consumes: 判斷模式的 `$alts` / `alts` 與 `planned` 的候選 (`eligible`、`usable`)
- Produces: `hwap-helper.sh [--with-usage …] [--exclude <list>]`、`hwap-helper.sh planned [--exclude <list>]`；新錯誤 `error:cswap_timeout`

- [ ] **Step 1: Write the failing test**

**行為**：`cswap list` 卡住時 helper 在 timeout 後回 `error:cswap_timeout`；`--exclude` 列出的帳號不會被 `switch` 或 `planned` 選中，但仍算進等待時間
**測試位置**：hwap-helper 的命令列 seam (spec A〈Testing Decisions〉主要 seam)，每列兩條路徑
**期望值來源**：spec〈呼叫 cswap 的穩健性〉第一、三點與〈決策〉。
- 逾時：fake cswap 的 `list` 睡 5 秒、timeout 調成 1 → 大約 1 秒後 `error:cswap_timeout` (判斷、`current`、`accounts`、`planned` 各一列)。`list` 忽略 TERM → 在 timeout + kill-after 內結束
- 目前帳號用完，#2 最好、#3 次之：`--exclude 2` → `switch 3`。`--exclude 2,3` 而兩個都沒有用完 → 不回 `switch`，回 `wait`/`ok` 中照規則該回的那個 (目前帳號的 reset 決定)。被排除的帳號自己用完而 reset 最早時，`wait` 的時間仍是它的
- `planned --exclude 2` 在 #2 本來會被選中時 → 選 #3 或 `stay`
- 沒給 `--exclude` 時所有既有測試照舊通過
- `--exclude x,2` → 忽略 `x`，排除 2
**必須抓到的破綻**：
- 沒有 timeout (逾時那列會卡到 fake 結束)
- 被排除的帳號也從等待池拿掉 (reset 最早那列)
- `--exclude` 只在一條路徑生效
- `planned` 不認 `--exclude`

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A5 'bash tests/hwap-helper-robustness.sh'`
Expected: FAIL

- [ ] **Step 3: Implement**

照〈決策〉第一、二條。

- [ ] **Step 4: Run test to verify it passes**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A5`
Expected: 每個檔案都 `PASS`

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hwap-helper.sh tests/
git commit -m "feat(claude): hwap-helper 的 cswap list 加 timeout，並新增 --exclude (#57)"
```

### Task 2: 切換確認與 gate 的失敗名單

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`__switch_to`、常數、`__gate` 的 `switch` 處理與說明；可把 `__cswap_add` 裡跑 cswap 加 timeout 的那段抽成共用函式，兩邊都用)
- Modify: `tests/fakes/cswap` (`switch` 的結束碼可控，例如 `STUB_SWITCH_RC`)
- Modify: `tests/common-helpers.sh` (stub helper 也要回答 `accounts`，例如讀 `$STUB_ACCOUNTS`，並把收到的引數記進 `$FAKE_LOG` 以便檢查 `--exclude`)

**Interfaces:**
- Consumes: Task 1 的 `--exclude`；helper 的 `accounts` 格式 (`<num> <key> <active 0|1> …`)
- Produces: `__switch_to <num>` → 0 確認成功、1 失敗；`__gate` 的新切換規則

- [ ] **Step 1: Write the failing test**

**行為**：gate 切帳號時確認真的切過去，失敗的帳號在這次等待裡不再當成目標，目標改變時直接切而不印「沒生效」也不睡
**測試位置**：gate 的迴圈 (`tests/common-helpers.sh` 的 `__gate` 區段) (spec A〈Testing Decisions〉次要 seam：「切換失敗、切換沒生效、目標改變」)
**期望值來源**：spec〈呼叫 cswap 的穩健性〉第二到四點與〈決策〉。
- `switch 3`、switch rc 1，然後 helper 回 `switch 4`、rc 0 而 `accounts` 顯示 4 是 active，然後 `ok` → `cswap switch 3`、`cswap switch 4` 各一次，第二次問 helper 帶 `--exclude 3`，rc 0，耗時不到 1 秒
- `switch 3`、rc 0 但 `accounts` 顯示 1 仍是 active → 當成失敗，下一次問 helper 帶 `--exclude 3`
- `switch 3`、rc 0 而確認成功，helper 又回 `switch 3` → stderr 有「did not take effect」，第二次不再執行 `cswap switch 3`，接著帶 `--exclude 3` 問
- `switch 3` 失敗、helper 改回 `switch 4` → stderr 沒有「did not take effect」，沒有 30 秒的 sleep
- 全部失敗：`switch 3` 失敗、helper 帶 `--exclude 3` 回 `wait <now+1> <now>`、然後 `ok` → rc 0，沒有多餘的 switch
- SIGTERM 在 `cswap switch` 執行中 (fake 睡 5 秒) → 1 秒內結束
- defer=1 時 `switch 3` → rc 5，沒有 `cswap switch`
**必須抓到的破綻**：
- 不看 switch 的結束碼
- 不確認 active 就當成功
- 失敗的帳號下一輪又被切 (沒帶 `--exclude`)
- 目標不同時仍印「沒生效」或睡 30 秒
- switch 卡住時 SIGTERM 等到它結束

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A5 'bash tests/common-helpers.sh'`
Expected: FAIL

- [ ] **Step 3: Implement**

照〈決策〉第三、四、六條。

- [ ] **Step 4: Run test to verify it passes**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A5`
Expected: 每個檔案都 `PASS`

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/common-helpers.sh tests/fakes/cswap tests/common-helpers.sh
git commit -m "fix(claude): gate 確認切換生效，失敗的帳號在同一次等待裡不再重試 (#57)"
```

### Task 3: ideal-compact 的 PostCompact 改用切換確認

**Files:**
- Modify: `ansible/roles/claude_code/files/hooks/ideal-compact.sh` (`__pick_switch` 與它的說明、`PC_LAST_SWITCH`)
- Modify: `tests/ideal-compact-hook.sh` (stub helper 記下 `planned` 收到的引數；PostCompact 的切換列)

**Interfaces:**
- Consumes: Task 1 的 `planned --exclude`、Task 2 的 `__switch_to`
- Produces: PostCompact 一次執行內的失敗名單

- [ ] **Step 1: Write the failing test**

**行為**：compact 完的計畫切換若沒切過去，這個帳號在這次 PostCompact 裡不再被選，改挑下一個
**測試位置**：ideal-compact hook 的事件 seam (`tests/ideal-compact-hook.sh` 的 PostCompact 區段)
**期望值來源**：spec〈呼叫 cswap 的穩健性〉第三點。
- `planned` 回 `switch 2`、`cswap switch 2` rc 1 → 下一次問 `planned` 帶 `--exclude 2`；`planned` 改回 `switch 3`、成功 → `cswap switch 3`，送出繼續
- `planned` 回 `switch 2`、rc 0 但 `accounts` 的 active 仍是 1 → 同上，帶 `--exclude 2`
- 切換成功 (active 變成 2) → 不再切，送出繼續
- 既有的 `pc-planned-*`、`pc-alt-mid-wait` 照樣通過 (必要時讓 stub 的 `accounts` 反映切換)
**必須抓到的破綻**：
- 仍用 `PC_LAST_SWITCH` 而不帶 `--exclude`，或失敗後同一輪又切同一個
- 不看 switch 的結束碼或不確認 active

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A5 'bash tests/ideal-compact-hook.sh'`
Expected: FAIL

- [ ] **Step 3: Implement**

照〈決策〉第五條。

- [ ] **Step 4: Run test to verify it passes**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A5`
Expected: 每個檔案都 `PASS`

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hooks/ideal-compact.sh tests/ideal-compact-hook.sh
git commit -m "fix(claude): ideal-compact 的 PostCompact 確認切換生效並排除失敗的帳號 (#57)"
```

## 執行紀錄

- **BusyBox 的 `timeout` 逾時回 143** (`d7671ea`)：Task 1 的 Codex 與 reviewer 都指出 BusyBox 版逾時時的結束碼是 143，不是 124，會被當成 `error:cswap_list_failed`。helper 改成只要是在 `timeout` 底下執行，124、143 與帶 `-k` 時的 137 都算逾時。沒有 `timeout` 時 cswap 自己被 TERM 的 143 仍是 `cswap_list_failed`
- **helper 的呼叫改到背景** (`3ce23fb`、`9c1707c`)：Task 1 的 reviewer 指出呼叫端用前景的 `$(...)` 跑 helper，`cswap list` 卡住時 SIGTERM 的 trap 最多延後 35 秒。Ruling: 在呼叫端改，Task 2 的 `__gate` 與 Task 3 的 `__pick_switch`、`__helper_now` 都經過新的 `__helper_run` (背景執行、pid 放進 `__SLEEP_PID`、輸出經過立刻 unlink 的暫存檔) — 在 helper 內部背景化不選，因為 helper 沒有 trap，擋住 trap 的是呼叫端 — 若之後有新的呼叫端直接 `$(...)`，SIGTERM 會再被延後。`__ic_takeover` 裡的 `current`、`accounts` 仍是前景呼叫 (A5 之前就是這樣，只在沒有 mux backend 時走到)
- **共用的 `__run_cswap`** (`3ce23fb`)：`__cswap_add` 的 timeout 寫法抽成 `__run_cswap`，`cswap add` 與 `cswap switch` 共用，143 的判斷也一起套用。`CSWAP_ADD_KILL_AFTER_SEC` 改名為 `CSWAP_KILL_AFTER_SEC`，沒有保留舊名 (它只是 test seam)
- **暫存檔建不出來時不退回前景** (`e446a03`)：Codex 在 Task 2 指出 `mktemp` 失敗時退回前景執行 helper 會再延後 SIGTERM。改成回 `error:helper_tmp_failed`，gate 照一般的 helper 錯誤處理
- **gate 的防呆** (`3ce23fb`)：helper 回的 `switch n` 若 n 已經在失敗名單裡 (helper 沒有照 `--exclude` 排除)，gate 印一行說明並回 3，不無限空轉。這是 plan 沒寫的一支，正常的 helper 走不到
- **PostCompact 失敗後立刻改挑下一個** (`9c1707c`、`167b008`)：`__pick_switch` 切換失敗就把編號加進 `PC_FAILED`，在同一次呼叫裡馬上問 `planned` 的下一個候選，每次重問之前先 `__ic_wait_abort`，使用者接手或 Claude 結束時不再切換 (最終 review 的 Codex P2)。`PC_FAILED` 在整次 PostCompact 內不清空，`PC_LAST_SWITCH` 拿掉
- **失敗名單在整次等待內不清空的代價** (最終 review)：一次暫時的切換失敗、又沒有別的候選時，session 會等到目前帳號的 reset。Ruling: 照 spec〈呼叫 cswap 的穩健性〉第三點保留「同一次等待裡不再重試」 — 帶重試時間的名單 (例如 600 秒後再試) 會改變 spec 承諾的意思，開 #74 由使用者決定 — 使用者若選帶重試時間的版本，另開 ticket 改 `__gate` 與 `PC_FAILED`
- **測試的 stub 補上 `accounts` 與 `--exclude`** (`9c1707c`、`9f4d4d6`)：`__switch_to` 要靠 helper 的 `accounts` 確認，`tests/ideal-compact-hook.sh` 與 `tests/hwap-compact-flow.sh` 原本的 stub 不回答它，原本測「切換成功」的列因此走失敗的路徑卻照樣通過。stub 改成 `cswap switch` 之後 `accounts` 反映新的 active，各列加上「FAKE_LOG 沒有 `--exclude`」的檢查
- **`cswap switch` 結束碼非 0 的測試** (`167b008`)：最終 review 用「只把 timeout 當失敗」的突變版本 `__switch_to` 跑過，原本的測試全過。補上 `gate-switch-nonzero-exit` 與 `pc-switch-nonzero-exit-*` (rc 1 而 `accounts` 顯示目標是 active)，突變版本在兩個檔案都會失敗
