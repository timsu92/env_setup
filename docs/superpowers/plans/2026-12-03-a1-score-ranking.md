# A1：挑帳號改成剩餘量乘方案倍數 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 目前帳號用完時，hwap-helper 判斷模式回的 `switch <n>` 改成挑剩餘絕對量最多的帳號。

**Architecture:** 把方案倍數的讀取 (cswap 設定檔的 tier) 從 `accounts` 模式移到判斷模式也用得到的共用區段，在 jq 與 python 兩份共用定義裡各加一個 `score`，判斷模式的備用帳號改用它排序。`accounts`、`current`、`--with-usage` 的輸出不變。

**Tech Stack:** bash、jq、python3 (helper 的兩條路徑必須一致)

**Spec:** `docs/superpowers/specs/2026-12-03-account-judgement-design.md#挑帳號取比較緊的窗口的剩餘絕對量`

**Ticket:** #53
**Base:** feat/50-account-judgement

## Acceptance criteria (逐字取自 #53)

- [ ] 分數 = 每個窗口算 `(100 − reset 後的百分比) × 該窗口的方案倍數`，取兩個窗口中較小的那個。例：20x 用 50% 的帳號勝過 5x 用 30% 的帳號
- [ ] 窗口已經 reset (resetsAt 加上 buffer 已過) 時，排序用歸零後的百分比 (稽核第 8 項)
- [ ] 某個窗口的倍數未知時用同一個帳號另一個窗口的倍數，兩個都未知時用 1，`-` 絕不當成 0 (team seat 的 `1.25 -`，稽核第 1 項)
- [ ] 百分比是 null 的窗口算未知，有未知窗口的帳號排在資料完整的帳號之後 (稽核第 9 項)
- [ ] `plan.expired` 為 true、disabled、`usageStatus` 不是 `ok`、目前帳號都不是候選 (稽核第 5 項)
- [ ] 同分時挑編號小的
- [ ] jq 與 python 兩條路徑對每個情境的輸出相同
- [ ] 補上稽核〈Test gaps〉中的：disabled 帳號在判斷模式、null 百分比、過期方案的倍數
- [ ] `bash tests/run` 在 Docker 裡全綠

## Global Constraints

- helper 維持唯讀，只呼叫 `cswap list --json` (helper 檔頭註解，`hwap-helper.sh:2-4`)
- jq 路徑與 python 路徑對同一輸入必須輸出相同 (helper 的既有慣例，例如 `JQ_KEY_DEFS` 與 python `key()` 的「keep in sync」註解，`hwap-helper.sh:223`)
- `accounts` 模式每一列的格式 (含 `<mult5> <mult7>` 的 `-`) 不變，spec B 與現有的 `__budget_pick_account` 讀它
- 測試只在 Docker 裡跑：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>` (repo 唯讀掛載、uid 1000 執行 `bash tests/run`)
- 「reset 後的百分比」就是現有 `fin()` 的規則：reset 時間已過就讀 0 (`hwap-helper.sh:202`、`:254-256`)。AC 裡的「resetsAt 加上 buffer 已過」指的是窗口不再 exhausted 的條件，排序用的是 `fin()` 的歸零值

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **整個窗口不存在 ≠ 百分比是 null**：cswap 對 Ultra 方案根本不給 5 小時窗口 (證據：稽核附錄第 24 行，cswap `oauth.py:1352`)，那個窗口不構成限制，分數只取存在的窗口。窗口物件存在但 `pct` 是 null (稽核附錄第 22 行) 才是 spec 說的「未知」。兩個窗口都不存在也算未知
- **倍數在判斷模式也要讀**：判斷模式現在不讀 cswap 設定檔。把讀取移到兩個模式共用，判斷模式也付出讀設定檔的成本 (statusline 每次重繪都會呼叫判斷模式)。用一次 jq 呼叫讀完所有設定檔是另一個做法，但要保留「讀不到或不是 JSON 的檔案只跳過那一個」的現有行為 (`tests/hwap-helper-modes.sh:228` 有測)，所以維持一檔一次 jq，成本是帳號數個 jq 行程

## Review Focus

1. **cswap 設定檔目錄不存在或是空的**：每個帳號的倍數都未知，排序退化成 `(100 − 較高的百分比)`，跟舊行為一樣挑百分比最低的。Task 1 的「沒有設定檔時與舊排序相同」那條測試釘住它
2. **hint 抬高了目前帳號以外的備用帳號的百分比**：`pct()` 只對 `usageStatus` 為 ok 的帳號套 hint，分數必須用套過 hint 的百分比 (`fin()` 內部就是 `pct()`)。現有測試 `tests/hwap-helper.sh:99` 「alternate made unusable by its hint is not chosen」要維持綠
3. **百分比超過 100 或是負數**：`(100 − p)` 會變負數或大於 100。不另外夾住，因為 usable 的帳號百分比必然低於門檻，排序只在 usable 的帳號之間進行。不加測試，寫進 Task 1 的實作註解
4. **只有一個候選帳號而它的分數未知**：仍然要被挑中 (未知只是排在後面，不是排除)。Task 2 的「唯一候選是未知時仍然被挑中」那條測試釘住它
5. **`plan` 欄位不存在** (舊版 cswap、API key 帳號)：視為沒有過期。Task 2 的「沒有 plan 欄位照常是候選」那條測試釘住它

---

### Task 1: 分數與倍數，判斷模式用分數排序

**Files:**
- Modify: `ansible/roles/claude_code/files/hwap-helper.sh` (檔頭註解的 `switch <num>` 說明、`accounts` 區段的設定檔讀取與 `mult` 移到共用區段、`JQ_PCT_DEFS`、`PY_COMMON`、判斷模式的 jq 與 python 排序)
- Create: `tests/hwap-helper-ranking.sh` (新測試檔，`tests/run` 會自動收進來)

**Interfaces:**
- Consumes: 現有的 `fin`、`pct`、`usable`、`key` (jq 與 python 各一份)，`tests/hwap-helper-modes.sh` 的 `mkcfg` 做法 (自己的測試檔裡寫一份同樣的 helper，不跨檔 source)
- Produces:
  - jq：`def mults($tiers)` 回傳 `[m5, m7]`，未知的那格是 `null`；`def score($tiers)` 回傳數字，資料未知時回 `null`。兩者都以帳號為輸入 (`.`)
  - python：`mults(a) -> (float|None, float|None)`、`score(a) -> float|None`
  - 判斷模式的排序鍵：`[score 是 null 時 1 否則 0, -score, number]`，由小到大
  - `accounts` 模式的 `<mult5> <mult7>` 輸出改由同一份倍數表產生，字串格式不變

- [ ] **Step 1: Write the failing test**

**行為**：目前帳號用完時，helper 依「較緊窗口的剩餘量 × 該窗口倍數」挑備用帳號，兩條路徑結果相同
**測試位置**：hwap-helper 的命令列 seam，fake cswap 加上 `HWAP_CSWAP_CONFIG_DIR` 的假設定檔 (spec A〈Testing Decisions〉的主要 seam)。新檔 `tests/hwap-helper-ranking.sh`，每個情境 jq 與 python 各跑一次 (做法同 `tests/hwap-helper.sh` 的 `check`)
**期望值來源**：手算。20x 用 50%：`min(50×20, 50×20)=1000`，5x 用 30%：`min(70×5, 70×5)=350`，所以挑 20x。team_tier_1 (`6.25 -`) 0%/0%：`min(100×6.25, 100×6.25)=625`，5x 0%/40%：`min(500, 300)=300`，所以挑 team_tier_1。tier 全未知 0%/0%：`100`，Pro 5%/5%：`95`，所以挑未知 tier 的那個。同分 (兩個 Pro 都 10%/10%) 挑編號小的。沒有任何設定檔時與舊規則相同 (挑較高百分比最低的)
**必須抓到的破綻**：
- 只比百分比、忽略倍數 (20x 對 5x 那條會挑錯)
- 未知倍數 `-` 當成 0 (team_tier_1 那條會挑錯，未知 tier 那條也會)
- 7 天倍數未知時用 1 而不是 5 小時的倍數 (team_tier_1 那條：625 變成 100，輸給 300)
- 取兩窗口的較大值而不是較小值
- 同分時挑編號大的，或 jq 與 python 同分時的順序不同

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A1`
Expected: `FAIL hwap-helper-ranking.sh`，其餘檔案 PASS

- [ ] **Step 3: Implement**

- 設定檔讀取 (`cfg_list` 與 jq 路徑的 `tiers` JSON) 移到 `current` 分支之前，判斷模式與 `accounts` 模式共用。`current` 模式不需要倍數，可以不讀
- 共用區段定義倍數表一次 (jq 一份、python 一份，內容同現在的 `mult`)，`accounts` 模式的字串輸出由它格式化
- `score`：對存在的每個窗口取 `fin` 的百分比 `p` 與倍數 `m`(該窗口未知時用另一窗口的，都未知時用 1)，算 `(100 − p) × m`，取最小值。窗口存在但 `pct` 是 null 時回 null，兩個窗口都不存在時回 null
- 判斷模式的備用帳號排序改用 Interfaces 的排序鍵，其餘 (誰是候選、`wait`、`ok`) 不變
- 檔頭註解的 `switch <num>` 說明改成「剩餘量乘方案倍數最大的」

- [ ] **Step 4: Run test to verify it passes**

Run: 同 Step 2
Expected: 全部 PASS，`hwap-helper-ranking.sh` 的列數 ≥ 10 (5 個情境 × 2 條路徑)

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hwap-helper.sh tests/hwap-helper-ranking.sh
git commit -m "feat(claude): hwap-helper 依剩餘量乘方案倍數挑備用帳號 (#53)"
```

### Task 2: 不完整或不能用的帳號資料

**Files:**
- Modify: `ansible/roles/claude_code/files/hwap-helper.sh` (判斷模式的候選篩選，`score` 對 null 與不存在窗口的處理若 Task 1 還沒涵蓋)
- Modify: `tests/hwap-helper-ranking.sh`

**Interfaces:**
- Consumes: Task 1 的 `score` 與排序鍵
- Produces: 判斷模式的候選條件多一條 `plan.expired != true`

- [ ] **Step 1: Write the failing test**

**行為**：排序用 reset 後的百分比，資料未知的帳號排在最後但仍可被挑中，過期方案與 disabled 帳號永遠不被挑中，不存在的窗口不構成限制
**測試位置**：同 Task 1 (`tests/hwap-helper-ranking.sh`，兩條路徑各跑一次)
**期望值來源**：手算。A 的 5 小時 90% 但 resetsAt 在 1 小時前、7 天 0%，B 是 50%/50%，兩者都 Pro：A 的分數 `min(100,100)=100`、B 是 `50`，挑 A (舊規則會挑 B，稽核第 8 項)。A 的 5 小時 `pct: null`、B 是 80%/80%：A 未知排後面，挑 B。只有 A (null) 一個候選：挑 A。最好的帳號 `plan.expired: true`：挑次好的。最好的帳號 `disabled: true`：挑次好的。A 沒有 `fiveHour` 窗口、7 天 10%、20x：分數 `90×20=1800`，B 是 Pro 0%/0% 的 `100`，挑 A。沒有 `plan` 欄位的帳號照常是候選
**必須抓到的破綻**：
- 排序用 cswap 的原始百分比而不是 `fin` 歸零值 (reset 那條會挑 B)
- null 百分比當成 0 (null 那條會挑 A)
- 未知分數的帳號被排除而不是排在後面 (唯一候選那條會回 `wait` 或 `ok`)
- 沒檢查 `plan.expired`，或把沒有 `plan` 欄位當成過期
- 不存在的窗口當成未知 (Ultra 那條會挑 B)

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A1`
Expected: `FAIL hwap-helper-ranking.sh`，失敗的列對應到這個 task 的新情境

- [ ] **Step 3: Implement**

判斷模式的候選篩選 (jq 的 `$ok | map(select(...))`、python 的 `alts` 生成式) 加上 `plan.expired` 不是 true。`score` 若 Task 1 已照決策處理 null 與不存在的窗口，這一步只剩篩選

- [ ] **Step 4: Run test to verify it passes**

Run: 同 Step 2
Expected: 全部 PASS

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hwap-helper.sh tests/hwap-helper-ranking.sh
git commit -m "feat(claude): hwap-helper 排序用 reset 後的百分比，排除過期方案 (#53)"
```

## 執行紀錄

由 `problem-router:closing-a-plan` 在 2026-12-03 回填，commit 範圍 `7b26834..167dbc8`。下面幾處與上文的計畫不同，以實作為準。

- **reset 已過的 null 百分比讀成 0** (`97b2a2c`)：〈決策〉寫「窗口物件存在但 `pct` 是 null 才是未知」。實作把 resetsAt 已過的那種排除在外，讀成已知的 0。Ruling: reset 已過時照 `fin()` 讀 0 — 照字面當成未知 (Codex 在 Task 2 review 這樣主張) 不選，因為 spec〈挑帳號〉第二條要求排序用 reset 後歸零的數字，reset 已過時原本的百分比是數字還是 null 都不影響結果 — 若 cswap 對 reset 已過的窗口回 null 是因為新窗口的用量也抓不到，這個帳號會被排在資料完整的帳號前面
- **過期帳號不決定 `wait` 時間** (`2157080`、`167dbc8`)：Task 1 寫「誰是候選、`wait`、`ok` 不變」。實作在共用的帳號池 (`$ok`/`ok`) 就排除 `plan.expired` 為 true 的帳號，等待時間的計算也不再加回過期的目前帳號。Ruling: 過期帳號完全不進等待池 — 只從候選排除不選，因為過期方案到了 reset 也不會變成可用，等它只會醒來再等一輪 — 目前帳號過期時，`wait` 會報其他帳號的 reset 時間，即使目前帳號自己的窗口先 reset
- **jq 路徑跳過含有多份 JSON 的設定檔** (`167dbc8`)：倍數表在判斷模式也要讀之後，一個含有多份 JSON 的 cswap 設定檔會讓 jq 路徑的判斷模式、`--with-usage` 與 `accounts` 全部回 `error:cswap_output_unparsable`，python 路徑則把它當成倍數未知。jq 路徑改成跳過這種檔案，兩條路徑一致
- **`accounts` 模式不看 `plan.expired`**：判斷模式的候選與等待池排除過期帳號，`accounts` 模式的 `<usable>` 與倍數照舊，檔頭註解已寫明。ideal-compact 的 `__budget_pick_account` 仍讀 `accounts`，所以在 A2 (#54) 換成計畫切換查詢之前，它可能挑到過期帳號
