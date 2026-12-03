# A2：計畫切換查詢，ideal-compact 改用它 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** hwap-helper 新增計畫切換查詢 `planned`，ideal-compact 的 PostCompact 改用它決定切不切、切到哪個帳號。

**Architecture:** `planned` 是 helper 的新模式，跟 `accounts` 一樣在讀完 cswap 設定檔 (倍數表) 之後執行，沿用 A1 的 `score`、`mults`、`usable` 與判斷模式的候選過濾，再加上資料新舊與 20% 兩道門檻。ideal-compact 的 `__pick_switch` 改成讀這個查詢的 `switch <n>`，`__budget_pick_account` 因此沒有呼叫者而刪掉。task 預算 (`__budget_tasks`) 在 statusline 與準備停下的判斷照舊。

**Tech Stack:** bash、jq、python3 (helper 的兩條路徑必須一致)

**Spec:** `docs/superpowers/specs/2026-12-03-account-judgement-design.md#計畫切換與強制切換共用這個排序差在門檻` (分數的定義見同檔〈挑帳號：取比較緊的窗口的剩餘絕對量〉)

**Ticket:** #54
**Base:** feat/50-account-judgement

## Acceptance criteria (逐字取自 #54)

- [ ] helper 新增計畫切換查詢，回傳應該切過去的帳號編號或「不切」，排序沿用 A1 的分數
- [ ] 只考慮 `usageAgeSeconds` ≤ 660 秒的候選帳號，660 是具名常數，註解寫明由來 (cswap 閒置備用帳號最長 600 秒的抓取間隔加 ±10% 誤差)
- [ ] 候選帳號分數 ≥ 目前帳號分數 × 1.2 才回傳，1.2 是具名常數
- [ ] 目前帳號的分數未知時回「不切」
- [ ] ideal-compact 的 PostCompact 用這個查詢取代 task 預算挑帳號，task 預算仍用於 statusline 的顯示與準備停下的判斷
- [ ] jq 與 python 兩條路徑一致
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- helper 維持唯讀，只呼叫 `cswap list --json` (`hwap-helper.sh:2-4`)
- jq 路徑與 python 路徑對同一輸入必須輸出相同，共用定義改一邊就要改另一邊 (`hwap-helper.sh` 的「keep in sync」註解)
- 分數、倍數、`usable`、`plan.expired` 的規則只有一份：用 A1 在 `JQ_PCT_DEFS` / `PY_COMMON` 的 `score`、`mults`、`usable`，以及判斷模式的候選過濾 (`usageStatus == "ok"`、不是 disabled、`plan.expired` 不是 true)。過濾條件要共用時抽成共用定義，不要複製一份
- `accounts` 模式的輸出不變 (`__budget_tasks` 與 statusline 讀它)，判斷模式、`current`、`--with-usage` 的輸出也不變
- 660 秒的由來：cswap 1.4.0 的 poll policy，閒置備用帳號抓取間隔最長 600 秒加 ±10% 隨機誤差 (spec〈計畫切換與強制切換共用這個排序，差在門檻〉第三點)。cswap 改了排程常數時這個門檻要跟著調，註解也要寫這句
- 不為了拿到更新的資料而叫 cswap 重抓 (同一節第四點)
- 測試只在 Docker 裡跑：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>` (repo 唯讀掛載、uid 1000 執行 `bash tests/run`)

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **查詢的介面**：`hwap-helper.sh planned`，輸出一行並以換行結尾 (同 `current`、`accounts`)：`switch <num>`、`stay`，或 cswap 失敗時的 `error:<reason>` (錯誤碼沿用其他模式的 `error:cswap_not_found`、`error:cswap_list_failed`、`error:cswap_output_unparsable`、`error:no_json_parser`)。呼叫端只把 `switch <num>` 當成要切，其他一律不切
- **目前帳號的分數什麼時候算未知**：沒有目前帳號 (不是 cswap 管的)、目前帳號的 `usageStatus` 不是 `ok`、`score` 是 null、或兩個窗口的倍數都未知 (`mults` 是 `[null, null]`)。最後一條的理由：spec 這一節說「有窗口的百分比或倍數無法取得」時不切，而 A1 對未知倍數退到 1 是排序用的近似，1 是最小的方案 (Pro)，套在目前帳號上會低估它、偏向切走。只有一個窗口未知 (team seat 的 `1.25 -`) 時照 A1 借另一個窗口的倍數，算已知 (user story 6)
- **候選帳號**：判斷模式的候選過濾，加上不是目前帳號、`usable`、`usageAgeSeconds` 是數字而且 ≤ 660、分數不是 null。分數未知的候選不能跟 1.2 倍比較，所以排除 (強制切換才把它排在最後照樣挑)。候選帳號兩個倍數都未知時照 A1 用 1，這是低估，只會讓切換更保守
- **挑誰**：候選照判斷模式的排序鍵取第一個 (分數最高，同分取編號小的)，它的分數 ≥ 目前帳號分數 × 1.2 才回 `switch <num>`，否則 `stay`。只比第一名：第一名不夠，後面的分數更低也不夠
- **目前帳號不必是 usable**：查詢只比分數。目前帳號已經用完時分數很低，候選很容易過門檻，這跟 PostCompact 的 gate 會做的強制切換方向一致
- **`__budget_pick_account` 刪掉**：PostCompact 是它唯一的呼叫者 (`ideal-compact.sh:682`)，`__budget_tasks` 留著

## Review Focus

1. **cswap 設定檔目錄不存在或讀不到**：每個帳號的兩個倍數都未知，目前帳號因此永遠未知，`planned` 一律回 `stay`，計畫切換等於關掉，交給強制切換。這是刻意的 (見〈決策〉第二條)。Task 1 的「目前帳號沒有設定檔時不切」那條測試釘住它
2. **剛好落在門檻上**：分數剛好等於目前帳號 × 1.2 要切，資料剛好 660 秒要算。jq 與 python 都用 IEEE double 算 `× 1.2`，邊界值要挑兩邊都精確的數字 (例如 50 × 1.2 = 60)。Task 1 的邊界測試釘住它
3. **`usageAgeSeconds` 不存在或是 null**：不知道資料多舊，不能當成新資料。Task 1 的「沒有 usageAgeSeconds 的候選不算」那條測試釘住它
4. **hint 抬高了目前帳號的百分比**：`score` 經由 `finp` → `pct` 用的是套過 hint 的百分比，所以 Claude Code 自己回報的較高用量會壓低目前帳號的分數、讓切換更容易。不另加測試，`pct()` 的 hint 規則已有 `tests/hwap-helper.sh` 覆蓋，`score` 共用它
5. **PostCompact 在等待迴圈裡每一輪都重問**：等待期間有帳號變得夠好時要切過去 (現有的 `pc-alt-mid-wait` 測試)。Task 2 改寫這條測試，讓 `planned` 的回答在等待中從 `stay` 變成 `switch 2`

---

### Task 1: helper 的 `planned` 查詢

**Files:**
- Modify: `ansible/roles/claude_code/files/hwap-helper.sh` (檔頭註解加 `planned` 的說明、新增兩個具名常數、引數解析、`accounts` 區段之後新增 `planned` 區段的 jq 與 python。判斷模式的候選過濾若要共用，抽進 `JQ_PCT_DEFS` / `PY_COMMON`)
- Create: `tests/hwap-helper-planned.sh` (`tests/run` 會自動收進來)

**Interfaces:**
- Consumes: A1 的 jq `score($tiers)`、`mults($tiers)`、`usable`，python `score(a)`、`mults(a)`、`usable(a)`、`plan_expired(a)` (`hwap-helper.sh` 的 `JQ_PCT_DEFS`、`PY_COMMON` 與判斷模式區段)。測試寫法照 `tests/hwap-helper-ranking.sh` (fake cswap 讀 `$STUB_JSON`、`HWAP_CSWAP_CONFIG_DIR` 指向假設定檔、`$T/nojq` 跑 python 路徑)，helper 函式在自己的測試檔裡寫一份，不跨檔 source
- Produces:
  - 命令列：`hwap-helper.sh planned` → 一行 `switch <num>` | `stay` | `error:<reason>`，結尾換行
  - 常數：`PLANNED_SWITCH_MAX_AGE_SEC=660`、`PLANNED_SWITCH_MIN_GAIN=1.2`

- [ ] **Step 1: Write the failing test**

**行為**：目前帳號還沒用完時，helper 只在有夠新、分數高 20% 以上的候選帳號時回 `switch <num>`，否則回 `stay`，兩條路徑結果相同
**測試位置**：hwap-helper 的命令列 seam，fake cswap 加上 `HWAP_CSWAP_CONFIG_DIR` 的假設定檔 (spec A〈Testing Decisions〉的主要 seam)。新檔 `tests/hwap-helper-planned.sh`，每個情境 jq 與 python 各跑一次
**期望值來源**：手算 (下面的 Pro 指 org tier `default_claude_ai`，倍數 1/1)。
- 目前 Pro 50%/20% → `min(50, 80) = 50`，門檻 60。候選 Pro 30%/10% (`min(70, 90) = 70`)、資料 30 秒 → `switch 2`。候選 Pro 40%/0% (剛好 60) → `switch 2`。候選 Pro 41%/0% (59) → `stay`
- 倍數：目前 5x 60%/60% → `40 × 5 = 200`，門檻 240。候選 20x 80%/80% → `20 × 20 = 400` → `switch`，雖然它的百分比比較高
- 資料新舊：上面 70 分的候選，`usageAgeSeconds` 660 → `switch`，661 → `stay`，沒有這個欄位 → `stay`
- 目前帳號未知 (候選都是 70 分、資料 30 秒)：目前帳號 5 小時 pct 是 null 而 reset 還沒到 → `stay`。目前帳號沒有設定檔 → `stay`。目前帳號 `usageStatus` 不是 ok → `stay`。沒有目前帳號 → `stay`。目前帳號是 team_standard (`1.25 -`) 50%/20% → `min(50 × 1.25, 80 × 1.25) = 62.5`，門檻 75，候選 Pro 0%/0% (100) → `switch`
- 候選排除 (目前 50 分、唯一的候選本來 70 分)：disabled、`plan.expired` 為 true、`usageStatus` 不是 ok、5 小時 98% (不 usable)、5 小時 pct 是 null 而 reset 還沒到 (分數未知) → 都是 `stay`
- 多個候選：70 分的 #3 與 90 分的 #2 → `switch 2`。兩個都 70 分的 #2 與 #3 → `switch 2`
- cswap 失敗：fake cswap 結束碼非 0 → `error:cswap_list_failed`

**必須抓到的破綻**：
- 門檻寫成 `>` 而不是 `≥` (剛好 60 那條變 `stay`)，或乘數不是 1.2
- 不看 `usageAgeSeconds`，或把缺這個欄位當成 0 秒
- 目前帳號兩個倍數都未知時照 A1 退到 1 (沒有設定檔那條會變 `switch`)
- 候選沿用 `accounts` 的 `usable` 而沒排除過期方案 (過期那條會變 `switch`)
- 只比百分比 (5x 對 20x 那條會變 `stay`)，或 jq 與 python 在任一列不同

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A2 'bash tests/hwap-helper-planned.sh'`
Expected: FAIL，helper 不認得 `planned`，走到判斷模式而輸出 `ok`

- [ ] **Step 3: Implement `planned` in `hwap-helper.sh`**

照〈決策〉的前四條。引數解析加 `planned=1`，`emit` 在這個模式也加換行。新區段放在 `accounts` 區段之後 (需要 `tiers_json` / `cfg_list`)，jq 用 `--argjson` 帶兩個常數，python 用環境變數帶。檔頭註解在 `accounts` 那段之後加一段 `planned`，寫明輸出、候選條件、目前帳號未知的情況，以及兩個常數。常數的註解寫 660 的由來 (見 Global Constraints)。

- [ ] **Step 4: Run test to verify it passes**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A2`
Expected: 每個檔案都 `PASS`，`hwap-helper-planned.sh` 在其中

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hwap-helper.sh tests/hwap-helper-planned.sh
git commit -m "feat(claude): hwap-helper 新增計畫切換查詢 planned (#54)"
```

### Task 2: PostCompact 改用 `planned` 挑帳號

**Files:**
- Modify: `ansible/roles/claude_code/files/hooks/ideal-compact.sh:674-688` (`__pick_switch` 與它的註解) 與兩個呼叫處 (`:725`、`:762`)，以及 `__on_post_compact` 上方說明裡提到挑帳號的句子
- Modify: `ansible/roles/claude_code/files/common-helpers.sh:508-532` (刪掉 `__budget_pick_account`)
- Modify: `tests/ideal-compact-hook.sh` (stub helper 加 `planned`，改寫 PostCompact 的切換測試)
- Modify: `tests/common-helpers.sh:548-590` (刪掉 `pk` 與 `pick-*` 各列，`bud-read-only` 改成只檢查 `bud`)

**Interfaces:**
- Consumes: Task 1 的 `hwap-helper.sh planned` (一行 `switch <num>` | `stay` | `error:<reason>`)
- Produces: `__pick_switch` 不再需要引數：讀 `planned`，回答是 `switch <n>` 而且 `<n>` 不是 `PC_LAST_SWITCH` 時執行 `cswap switch <n>`、記下 `PC_LAST_SWITCH`、回 0，其他回 1。`PC_LAST_SWITCH` 的規則不變

- [ ] **Step 1: Write the failing test**

**行為**：compact 完之後，ideal-compact 依 helper 的計畫切換查詢切帳號，不再看 task 預算挑帳號，等待中查詢改口時也照切
**測試位置**：ideal-compact hook 的事件 seam (`tests/ideal-compact-hook.sh` 的 PostCompact 區段，stub helper 加一個 `planned)` 分支讀 `$STUB_PLANNED`)
**期望值來源**：stub 的回答直接決定期望：`switch 2` → 記錄裡有 `cswap switch 2` 並送出繼續；`stay`、`error:boom`、空白 → 沒有 `cswap switch`、照常送出繼續。預算的歷史刻意設成會讓舊的 `__budget_pick_account` 挑另一個帳號 (例如 `pchist 20 10` 加上 `accounts` 裡 usable 的 #2)，而 `planned` 回 `stay`
**必須抓到的破綻**：
- `__pick_switch` 仍然呼叫 `__budget_pick_account` (「預算想切、`planned` 說 stay」那條會出現 `cswap switch 2`)
- 把 `error:*` 或空白當成要切
- 等待迴圈裡不再重問 (改寫後的 `pc-alt-mid-wait`：等待中 `planned` 從 `stay` 變成 `switch 2`，必須切並送出繼續)
- 同一次等待裡對同一個帳號重複切 (`PC_LAST_SWITCH`：`planned` 一直回 `switch 2` 而 `current` 不變時，記錄裡的 `cswap switch 2` 在下一次 sleep 之前只有一行)

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A2 'bash tests/ideal-compact-hook.sh'`
Expected: FAIL，新的列看到的是預算挑出來的切換

- [ ] **Step 3: Implement**

`__pick_switch` 改成讀 `"$__HWAP_HELPER" planned` (helper 不可執行時回 1)，兩個呼叫處拿掉引數。刪掉 `common-helpers.sh` 的 `__budget_pick_account` 與它的測試，`grep -rn __budget_pick_account ansible tests` 應該沒有結果。`__on_post_compact` 上方的說明改寫挑帳號那一句。

- [ ] **Step 4: Run test to verify it passes**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A2`
Expected: 每個檔案都 `PASS`

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hooks/ideal-compact.sh ansible/roles/claude_code/files/common-helpers.sh tests/ideal-compact-hook.sh tests/common-helpers.sh
git commit -m "feat(claude): ideal-compact 的 PostCompact 改用計畫切換查詢挑帳號 (#54)"
```

## 執行紀錄

由 `problem-router:closing-a-plan` 在 2026-12-03 回填，commit 範圍 `893f322..b7d42d5`。下面幾處與上文的計畫不同，或是計畫沒寫到，以實作為準。

- **門檻比較帶 1e-9 的容差** (`807664a`)：Codex 在最終 review 指出，一般帶小數的百分比會讓「剛好 1.2 倍」在 IEEE double 下差一點點 (目前 72.0%、候選 66.4% 時，候選算出 33.599999999999994，門檻算出 33.6)。新增 `PLANNED_SWITCH_EPSILON=1e-9`，比較改成 `候選 ≥ 目前 × 1.2 − ε`，兩條路徑相同。分數的最小差距遠大於 1e-9，所以不會讓真的不到門檻的候選被切過去
- **沒有整數 `number` 的帳號不是候選** (`807664a`)：jq 原本會印 `switch null`、python 印 `switch 0`，後者會讓 PostCompact 執行 `cswap switch 0`。cswap 實際上一定給 number，這只是畸形輸入下的防護
- **`plan_expired` 與 `eligible` 移進共用定義** (`7fe9e55`、`5465e96`)：判斷模式與 `planned` 共用同一份候選過濾。判斷模式的等待池對目前帳號仍用原本的條件 (不看 disabled)，第一次重構時 jq 路徑誤把 disabled 的目前帳號排除，task review 抓到後改回並補了回歸測試
- **PostCompact 迴圈前的 `__helper_now` 刪掉** (`b7d42d5`)：`__pick_switch` 不再讀 `current`/`accounts`，迴圈第一輪會重新取，所以那次呼叫只是多跑兩次 `cswap list`
- **compact 後的預算等待保留**：Task 2 的 reviewer 問 PostCompact 的等待迴圈仍用 task 預算是否違反 spec。Ruling: 保留 — spec A 只把「挑帳號」換成計畫切換查詢，等待迴圈不是挑帳號，而且 B4 (#62) 的標題就是「拿掉 compact 後的預算等待」— 若 B4 的範圍改掉，這段等待要另開 ticket
