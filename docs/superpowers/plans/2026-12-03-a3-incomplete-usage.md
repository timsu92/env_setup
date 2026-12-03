# A3：用量資料不完整時的 gate 判斷 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** cswap 抓不到目前帳號的用量時，helper 的判斷模式改看 hint 檔與還沒 reset 的 last good 窗口，真的沒有資料才放行；所有帳號都用完又不知道何時 reset 時，改成等待並每 5 分鐘重問，不再放行。

**Architecture:** 判斷模式在「目前帳號 `usageStatus` 不是 ok」時，先替它組出一份用量 (第一個有資料的來源)，再走跟 ok 帳號一樣的 `usable` / `clears_at` 規則。沒有已知 reset 的全滿情況回 `wait <now+300> 0`，gate 看到 `<reset>` 是 0 時不套 2 分鐘的上限，睡滿 5 分鐘再問。

**Tech Stack:** bash、jq、python3 (helper 的兩條路徑必須一致)

**Spec:** `docs/superpowers/specs/2026-12-03-account-judgement-design.md#gate-在資料不完整時的判斷` (第一點與第三點，第二點的 `cswap add` 是 A4 #56)

**Ticket:** #55
**Base:** feat/50-account-judgement

## Acceptance criteria (逐字取自 #55)

- [ ] 目前帳號的 `usageStatus` 不是 `ok`：依序用 hint 檔 (沿用現有的「不比 cswap 最後一次抓取舊」規則)、還沒 reset 的 last good 窗口判斷，都沒有才放行 (稽核第 3 項)
- [ ] 所有帳號都用完而且沒有任何已知的 reset 時間：回報等待，gate 每 5 分鐘重問 helper，不放行 (稽核第 10 項)
- [ ] 已經用完的窗口 resetsAt 是 null 的情境有測試
- [ ] 帳號清單是空的 (`{"accounts":[]}`) 的情境有測試，行為維持放行
- [ ] jq 與 python 兩條路徑一致
- [ ] `bash tests/run` 在 Docker 裡全綠

AC 的「稽核第 3 項、第 10 項」指稽核附錄〈Not handled or handled badly〉的編號 (`docs/superpowers/specs/2026-12-03-account-judgement-audit.md:100`、`:114`)。

## Global Constraints

- helper 維持唯讀，只呼叫 `cswap list --json` (`hwap-helper.sh:2-4`)
- jq 路徑與 python 路徑對同一輸入必須輸出相同，共用定義改一邊就要改另一邊 (`hwap-helper.sh` 的「keep in sync」註解)
- 判斷模式之外的模式輸出不變：`current`、`accounts`、`planned`、`--with-usage` 的第二行
- hint 的「不比 cswap 最後一次抓取舊」規則：hint 檔的 mtime + 1 ≥ now − cswap 那次讀數的年齡 (現有 `pct()`，`hwap-helper.sh` 的 `JQ_PCT_DEFS` / `PY_COMMON`)
- 重問間隔 300 秒是 spec 定的 (〈gate 在資料不完整時的判斷〉第三點)，做成具名常數
- gate 其他情況的 2 分鐘上限不變 (`common-helpers.sh` 的 `__gate` 說明)
- 測試只在 Docker 裡跑：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']` (repo 唯讀掛載、uid 1000)

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **非 ok 的目前帳號的兩個來源怎麼算「有資料」**：
  - **hint**：`hints` 裡有這個帳號的 key，而且 cswap 有 `lastGoodAgeSeconds` 時 hint 不比它舊 (mtime + 1 ≥ now − lastGoodAgeSeconds，就是現有規則換成 last good 的年齡，因為非 ok 的帳號沒有 `usageAgeSeconds`)，沒有 `lastGoodAgeSeconds` 時不比。窗口用 hint 自己的數字 (5 小時：第 1、2 個，7 天：第 3、4 個)，reset 是 0 的窗口不算資料 (不知道它還算不算數)。至少一個窗口有 reset 才算這個來源有資料
  - **last good**：`lastGoodUsage` 是非空物件而且 `lastGoodAgeSeconds` 不是 null (跟 `current` 模式一樣的條件)。只取 `resetsAt` 不是 null、而且 resetsAt + buffer 還沒過的窗口 (「還沒 reset」用 gate 原本的 buffer 定義)。至少一個這樣的窗口才算有資料
  - 理由：沒有 reset 時間的舊資料永遠不會過期，會把 gate 永遠關住。兩個來源都只留下會自己過期的窗口
- **組出來的用量怎麼判斷**：只有上面留下的窗口，照 ok 帳號的 `exhausted` / `usable` / `clears_at` 規則判斷 (pct ≥ 門檻而且 reset + buffer 還沒過)。不存在的窗口不構成限制。不套 hint 抬高 (hint 本身就是來源)
- **非 ok 的目前帳號用完時**：跟 ok 的目前帳號用完一樣，挑 usable 的備用帳號 (`switch`)，沒有就等。它自己的 `clears_at` (方案沒過期時) 也進等待池
- **「所有帳號都用完而且不知道何時 reset」的輸出**：`wait <now + 300> 0`。`<reset>` 是 0 代表不知道，`<resume>` 是下一次重問的時間。只在目前帳號存在而且判定用完時才這樣回。沒有目前帳號 (不是 cswap 管的登入) 時照舊回 `ok`，因為這個登入自己的用量不知道 (稽核第 11 項的方向，A4 會再處理納管)
- **gate 怎麼做到「每 5 分鐘重問」**：`__gate` 拿到 `<reset>` 是 0 的 `wait` 時，這一輪睡到 `<resume>` (不套 120 秒上限)，再問 helper。其他 `wait` 照舊上限 120 秒。代價是這段期間新加入或重新啟用的帳號最晚 5 分鐘才會被發現，這是 spec 選的間隔。statusline 照現有規則顯示「resuming in ≤5m」
- **常數**：helper 新增 `RATE_LIMIT_UNKNOWN_RESET_RECHECK_SEC=300`

## Review Focus

1. **hint 檔留在 /tmp 好幾天**：mtime 很舊、而 cswap 沒有 last good。窗口的 reset 已經過了就不算用完，所以舊 hint 不會把 gate 永遠關住。Task 1 的「舊 hint 的窗口已經 reset」那條測試釘住它
2. **token 過期一下子就恢復** (最常見的非 ok 狀態)：last good 是幾分鐘前的、用量不高，判斷結果應該跟 ok 時一樣放行。Task 1 的「last good 未滿」那條測試釘住它
3. **非 ok 的目前帳號用完、另一個帳號可用**：要回 `switch`，不是 `ok`。Task 1 的測試釘住它
4. **gate 在 5 分鐘的等待中被 SIGTERM**：要跟其他等待一樣立刻結束。現有的 `gate-sigterm` 用的是有 reset 的 `wait`，Task 2 加一條 `<reset>` 是 0 的版本
5. **有 reset 與沒有 reset 的帳號混在一起都用完**：只要有一個已知的 reset，就照舊回那個時間的 `wait`，不是 5 分鐘重問。Task 2 的測試釘住它

---

### Task 1: 非 ok 的目前帳號改看 hint 與 last good

**Files:**
- Modify: `ansible/roles/claude_code/files/hwap-helper.sh` (檔頭對判斷模式的說明、`JQ_PCT_DEFS` / `PY_COMMON` 新增組出用量的共用定義、判斷模式的 jq 與 python)
- Create: `tests/hwap-helper-incomplete.sh` (`tests/run` 會自動收進來)
- Modify: `tests/hwap-helper.sh:96` (「active not ok: hint changes nothing」的期望照新規則改，hint 95% 而有 reset 時現在要擋)

**Interfaces:**
- Consumes: 現有 jq `exhausted`、`usable`、`key`、`$hints` (`{"<key>": [p5, r5, p7, r7, mtime]}`)，python 同名函式與 `hints`。判斷模式的 `eligible`、`plan_expired`、`clears_at`。測試寫法照 `tests/hwap-helper-ranking.sh` (fake cswap 讀 `$STUB_JSON`、`$T/nojq` 跑 python 路徑、`HWAP_HINT_DIR` 放假 hint 檔，hint 檔的 mtime 用 `touch -d` 設)
- Produces: 判斷模式對非 ok 的目前帳號的新行為 (輸出格式不變：`ok` | `switch <n>` | `wait <resume> <reset>`)

- [ ] **Step 1: Write the failing test**

**行為**：目前帳號的 `usageStatus` 不是 ok 時，helper 依序用 hint、還沒 reset 的 last good 判斷它用完了沒，兩個都沒有資料才回 `ok`，兩條路徑結果相同
**測試位置**：hwap-helper 的命令列 seam (spec A〈Testing Decisions〉主要 seam)，新檔 `tests/hwap-helper-incomplete.sh`，每個情境 jq 與 python 各跑一次
**期望值來源**：門檻 97/99、buffer 120 秒 (`hwap-helper.sh` 的常數)，下面的「用完」都是 5 小時 98%。目前帳號 `token_expired`，備用帳號 #2 ok 而且 5%/5%：
- 只有 hint，5 小時 98% reset 在 1 小時後 → `switch 2`。同樣的 hint 但沒有備用帳號 → `wait <reset+120> <reset>`
- hint 的 5 小時 reset 已過 200 秒 (超過 buffer) → `ok` (舊 hint 不算用完)
- hint 兩個窗口的 reset 都是 0、last good 5 小時 98% reset 在 1 小時後 → `switch 2` (hint 沒有資料，換 last good)
- hint 比 last good 舊 (mtime 是 1 小時前、`lastGoodAgeSeconds` 60) 而 hint 說 98%、last good 說 10% → `ok` (用 last good)。hint 是 30 秒前、last good 年齡 3600 → 照 hint，`switch 2`
- 沒有 hint、last good 5 小時 10% → `ok`。last good 98% 但 reset 已過 200 秒 → `ok`。last good 98% 但 `resetsAt` 是 null → `ok` (不算資料)。`lastGoodAgeSeconds` 是 null → `ok`
- 沒有 hint 也沒有 last good → `ok` (照舊)
- 目前帳號是 ok 的情境不變 (現有 `tests/hwap-helper*.sh` 全綠)
**必須抓到的破綻**：
- 非 ok 的目前帳號仍然一律回 `ok` (hint 98% 那條變 `ok`)
- 沒有 reset 的窗口被當成資料 (last good `resetsAt` null 那條變 `wait` 或 `switch`)
- 順序顛倒：先看 last good 再看 hint (hint 30 秒前那條變 `ok`)
- 不檢查 hint 與 last good 的新舊 (hint 1 小時前那條變 `switch 2`)
- 非 ok 的目前帳號用完時沒進等待池 (沒有備用帳號那條變 `ok`)

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A3 'bash tests/hwap-helper-incomplete.sh'`
Expected: FAIL，判斷模式對非 ok 的目前帳號一律回 `ok`

- [ ] **Step 3: Implement in `hwap-helper.sh`**

照〈決策〉前三條。組出用量的規則放進共用定義 (jq 一個 `def`、python 一個函式，兩邊註解互指 keep in sync)，判斷模式把「目前帳號不是 ok 就回 ok」換成：組不出用量才回 `ok`，組得出來就用它代替目前帳號做 `usable` 判斷與等待池。檔頭判斷模式的 `ok` 說明改寫「can't be judged」的意思。

- [ ] **Step 4: Run test to verify it passes**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A3`
Expected: 每個檔案都 `PASS`

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hwap-helper.sh tests/hwap-helper-incomplete.sh tests/hwap-helper.sh
git commit -m "feat(claude): hwap-helper 對非 ok 的使用中帳號改看 hint 與 last good (#55)"
```

### Task 2: 全部用完又不知道何時 reset 時每 5 分鐘重問

**Files:**
- Modify: `ansible/roles/claude_code/files/hwap-helper.sh` (常數、檔頭 `wait` 的說明、判斷模式沒有已知 reset 那一支)
- Modify: `ansible/roles/claude_code/files/common-helpers.sh` (`__gate` 的 120 秒上限與說明)
- Modify: `tests/hwap-helper-incomplete.sh` (helper 的列)、`tests/common-helpers.sh` (`__gate` 區段的列)

**Interfaces:**
- Consumes: Task 1 的判斷模式 (非 ok 的目前帳號用完時也走到等待那一支)
- Produces: 判斷模式新增的輸出 `wait <now+RATE_LIMIT_UNKNOWN_RESET_RECHECK_SEC> 0`；`__gate` 對 `<reset>` 是 0 的 `wait` 睡到 `<resume>`

- [ ] **Step 1: Write the failing test**

**行為**：目前帳號用完、沒有可用的備用帳號、而且沒有任何帳號知道何時 reset 時，helper 回 `wait <now+300> 0`，gate 不放行並在 5 分鐘後重問；帳號清單是空的時照舊放行
**測試位置**：helper 的命令列 seam (`tests/hwap-helper-incomplete.sh`，兩條路徑) 與 gate 的迴圈 (`tests/common-helpers.sh` 的 `__gate` 區段，stub helper 照 `$STUB_SEQ` 回答) (spec A〈Testing Decisions〉主要與次要 seam)
**期望值來源**：300 秒是 spec〈gate 在資料不完整時的判斷〉第三點。`<resume>` 用執行前後的 `date +%s` 夾住 (now+300 落在兩者 +300 之間)。
- helper：唯一的 ok 帳號是目前帳號、5 小時 98% 而 `resetsAt` 是 null → `wait <now+300> 0` (AC 的「已經用完的窗口 resetsAt 是 null」)。再加一個也用完、`resetsAt` null 的備用帳號 → 同樣。加一個用完但 reset 在 1 小時後的備用帳號 → `wait <那個 reset+120> <那個 reset>` (有已知的就照舊)。只剩過期方案的備用帳號 → `wait <now+300> 0`。`{"accounts":[]}` → `ok`。沒有目前帳號、受管帳號都用完而且 reset 都是 null → `ok`
- gate：stub 先回 `wait <now+300> 0` 再回 `ok`，gate 的 sleep 子程序參數是 300 左右 (≥ 290)，不是 120 (用 `pgrep -P` 找 sleep、讀它的 `/proc/<pid>/cmdline`，之後 kill 掉)。同樣情境下 SIGTERM 在 1 秒內結束 (照 `gate-sigterm`)。stub 先回 `wait <now+2> 0` 再回 `ok` → rc 0，大約 2 秒
**必須抓到的破綻**：
- 沒有已知 reset 時仍回 `ok` (resetsAt null 那條)
- 有已知 reset 時也改回 5 分鐘 (混合那條)
- gate 仍套 120 秒上限 (sleep 參數那條)
- 空帳號清單或沒有目前帳號時也開始等 (空清單、未納管那兩條)
- jq 與 python 在任一列不同

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A3 'bash tests/hwap-helper-incomplete.sh; bash tests/common-helpers.sh'`
Expected: FAIL，helper 在沒有已知 reset 時回 `ok`，gate 的 sleep 是 120

- [ ] **Step 3: Implement**

helper 照〈決策〉第四、六條，gate 照第五條。`__gate` 的說明補一句 `<reset>` 是 0 的意思。

- [ ] **Step 4: Run test to verify it passes**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A3`
Expected: 每個檔案都 `PASS`

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hwap-helper.sh ansible/roles/claude_code/files/common-helpers.sh tests/hwap-helper-incomplete.sh tests/common-helpers.sh
git commit -m "feat(claude): 全部帳號用完又不知道何時 reset 時每 5 分鐘重問，不再放行 (#55)"
```

## 執行紀錄

由 `problem-router:closing-a-plan` 在 2026-12-03 回填，commit 範圍 `fc552b1..c529c5c`。下面幾處是計畫沒寫到或與上文不同的地方，以實作為準。

- **`rst()` 也接受 epoch 數字** (`439929d`)：hint 的 reset 是 epoch，組出來的用量直接放 epoch，`rst()` 因此兩種格式都收。cswap 只給 ISO 字串，所以既有的輸入輸出不變
- **方案過期的目前帳號用完時也回 `wait <now+300> 0`** (`1fc06ee`、`c529c5c`)：過期帳號不進等待池 (A1 的裁決)，所以它即使有已知的 reset，也走到「沒有已知 reset」那一支。它的 reset 不會讓它變得可用，所以每 5 分鐘重問而不是等它的 reset。檔頭已寫明，並有兩列測試
- **非 ok 期間 hint 檔不會更新** (最終 review 的 Important)：statusline 只在 cswap 的讀數是 `usage` 時寫 hint，所以目前帳號變成非 ok 之後，hint 停在那一刻，這個來源幾乎帶不來比 last good 更新的資料。Ruling: 建議不修，另開 #72 — 現在修不選，因為沒有 cswap 的 reset 可比對時直接接受 Claude Code 的數字，會在切帳號後把前一個已用完帳號的凍結數字寫成新帳號的 hint，這需要使用者選取捨 — 使用者決定後照 #72 另做
- **statusline 在 5 分鐘重問期間一直顯示「resuming in 5m」**：helper 每次重繪都重算 `now+300`，倒數不會減少。〈決策〉第五條已接受這個顯示，spec B6 / C 會重寫等待的顯示
