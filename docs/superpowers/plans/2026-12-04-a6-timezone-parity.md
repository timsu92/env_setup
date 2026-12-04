# A6：jq 與 python 的時區一致 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** helper 的 jq 路徑與 python 路徑對任何 `resetsAt` 字串得到同一個 epoch，帶時區位移的換算成 UTC，沒有位移的當成 UTC。

**Architecture:** helper 裡解析 ISO 時間的 `ts` 有四份 (判斷用的 `JQ_PCT_DEFS` 與 python 的共用段，以及 `--with-usage` 第二行自己的一份 jq、一份 python)。四份改成同一套文法：`YYYY-MM-DDTHH:MM:SS`，可選的小數秒，可選的 `Z` 或 `±HH:MM`。文法以外的字串兩條路徑都當成無法解析，`""` 兩條路徑都當成沒有 reset。jq 的 `rebuilt` 改成 hint 可用時不去讀 last good，跟 python 一樣。

**Tech Stack:** bash、jq、python3

**Spec:** `docs/superpowers/specs/2026-12-03-account-judgement-design.md#呼叫-cswap-的穩健性` (第五點：「jq 路徑支援帶時區位移的 `resetsAt` 並換算成 UTC，跟 python 路徑一致。沒有時區位移的時間兩條路徑都當成 UTC」)

**Ticket:** #58
**Base:** feat/50-account-judgement

## Acceptance criteria (逐字取自 #58)

- [ ] jq 路徑解析帶時區位移的 `resetsAt` (例如 `+08:00`、`-05:30`) 並換算成 UTC
- [ ] 沒有時區位移的時間兩條路徑都當成 UTC
- [ ] 測試涵蓋 `Z`、`+00:00`、`+08:00`、`-05:30`、沒有位移，兩條路徑輸出相同 (稽核第 13 項)
- [ ] `bash tests/run` 在 Docker 裡全綠

ticket 寫的「稽核第 13 項」是 `pct: null`，時區是稽核 (`docs/superpowers/specs/2026-12-03-account-judgement-audit.md`) 的第 24 項：「jq: `fromdateiso8601` fails and the **whole answer** becomes `error:cswap_output_unparsable` … Python handles any offset」。這份 plan 以第 24 項為準。

## 現況 (寫 plan 時讀到的)

- jq 的 `ts` (`hwap-helper.sh:341`，`--with-usage` 那份在 `:870`)：拿掉小數秒，把結尾的 `+00:00` 換成 `Z`，再 `fromdateiso8601`。所以 `+08:00`、`-05:30` 與沒有位移的字串都會失敗，整個答案變成 `error:cswap_output_unparsable` (`--with-usage` 第二行變成 `usage none`)
- python 的 `ts` (`:454`，`--with-usage` 那份在 `:891`)：`datetime.fromisoformat(...).timestamp()`。帶位移的正確，但沒有位移的字串會被當成**機器的本地時間**
- `""`：python 的 `rst` 用 `ts(r) if r else None`，當成沒有 reset。jq 的 `rst` 只檢查 `null`，`""` 會進 `ts` 而失敗
- jq 的 `rebuilt` (`:370-386`) 先把 `$fh` (hint) 與 `$lg` (last good) 都算出來再取 `$fh // $lg`，所以 hint 可用時仍會解析 last good 的 `resetsAt`。python 的 `rebuilt` (`:511-523`) 只在 hint 不可用時才讀 last good。A3 (#55) 的結案 comment 把這條留給這張 ticket

## Global Constraints

- helper 維持唯讀，只呼叫 `cswap list --json` (`hwap-helper.sh:2-4`)
- jq 路徑與 python 路徑對同一輸入必須輸出相同
- 合法的、以 `Z` 或 `+00:00` 結尾的 `resetsAt`，每個模式的輸出都跟現在一樣
- 測試只在 Docker 裡跑：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`。測試只用 `tests/fakes/cswap`

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **一套文法**：`^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})?$`。小數秒丟掉 (跟現在一樣取整秒)。`±HH:MM` 的正負號同時套用在時與分 (`-05:30` 是 UTC 減 5 小時 30 分，epoch 要加 19800)。沒有位移的當成 UTC
- **文法以外的字串**：兩條路徑都當成無法解析，結果跟現在 jq 遇到 `+08:00` 一樣 (判斷、`current`、`accounts`、`planned` 回 `error:cswap_output_unparsable`，`--with-usage` 的第二行回 `usage none`)。python 不能因為 `fromisoformat` 接受得比較多 (例如 `+0800`、空白分隔) 就算出值，要先用同一個 regex 擋下。`resetsAt` 不是字串也不是數字 (例如 `true`) 也是無法解析
- **`""`**：兩條路徑都當成沒有 reset，等同 `null` (`rst` 回 null，`--with-usage` 那份回 0)
- **四份 `ts` 共用定義**：jq 的兩份改成同一個定義。`--with-usage` 那段已經接上 `$JQ_KEY_DEFS`，可以把 `ts` 移進一段兩邊都接的共用字串。python 的兩份照同樣方式共用一份，做不到時兩份逐字相同並互相註明
- **`rebuilt` 改成惰性**：jq 的 `rebuilt` 只在 `$fh == null` 時才算 `$lg`，跟 python 一樣。這樣 hint 可用時，last good 裡無法解析的 `resetsAt` 不會讓 jq 失敗而 python 成功

## Review Focus

1. **機器的本地時區不是 UTC，而 `resetsAt` 沒有位移**：兩條路徑都當成 UTC。Task 1 用 `TZ=XST-8` (POSIX 寫法，不需要 tzdata) 跑 helper 的列釘住它
2. **小數秒加上位移** (`2026-12-04T10:00:00.123456+08:00`)：拿掉小數秒之後照位移換算。Task 1 的列釘住它
3. **負的、不是整點的位移跨過日期** (`2026-12-04T01:00:00-05:30` 是 UTC 的 06:30)：時與分都要套用負號。Task 1 的列釘住它
4. **非 active 帳號的 `resetsAt` 帶位移**：`planned` 與判斷模式比較候選帳號時用到它，兩條路徑的答案相同。Task 1 的 `planned` 列釘住它
5. **一列格式怪的 `resetsAt` (`+0800`)**：兩條路徑同樣回 `error:cswap_output_unparsable`，不會一邊放行一邊錯誤。Task 1 的列釘住它

---

### Task 1: 四份 `ts` 用同一套文法、`""` 當成沒有 reset、`rebuilt` 惰性讀 last good

**Files:**
- Modify: `ansible/roles/claude_code/files/hwap-helper.sh` (jq `ts`/`rst` 在 `JQ_PCT_DEFS` 與 `--with-usage` 段，python `ts`/`rst` 在共用段與 `--with-usage` 段，jq `rebuilt`，檔頭說明 `resetsAt` 接受的格式)
- Create: `tests/hwap-helper-timezone.sh` (照 `tests/hwap-helper-incomplete.sh` 的寫法：`lib/isolation.sh`、`lib/rows.sh`、fake cswap 讀 `$STUB_JSON`、`$T/nojq` 放 python 路徑用的 PATH)

**Interfaces:**
- Consumes: 現有的模式 `accounts` (每列 `<num> <key> <active> <usable> <p5> <r5> <p7> <r7> <m5> <m7>`)、判斷模式、`planned`、`--with-usage`
- Produces: 無 (helper 的輸出格式不變)

- [ ] **Step 1: Write the failing test**

**行為**：同一個時刻用不同的位移寫，兩條路徑都換算成同一個 UTC epoch，輸出相同
**測試位置**：helper 的指令列 seam，新檔 `tests/hwap-helper-timezone.sh`，每列在 jq 路徑與 python 路徑各跑一次 (spec A〈Testing Decisions〉主要 seam)，helper 一律以 `TZ=XST-8` 執行
**期望值來源**：spec〈呼叫 cswap 的穩健性〉第五點、本 plan〈決策〉。期望的 epoch 由測試用 `date -u -d` 從 UTC 時刻算出，不從 helper 算
- `accounts`，帳號 1 的 5 小時 `resetsAt` 依序是 `<T>Z`、`<T>+00:00`、`<T'>+08:00` (T' = T + 8 小時)、`<T''>-05:30` (T'' = T − 5 小時 30 分)、`<T>` (沒有位移)、`<T'>.123456+08:00` → 每一種在兩條路徑的 `r5` 欄都等於 T 的 epoch，兩條路徑的整行相同
- `T` 取一個跨日期的時刻 (例如 UTC 當天 06:30 往後一天，讓 `-05:30` 的寫法落在前一天的 01:00)
- 判斷模式：active 帳號 5 小時 98% (超過門檻)、`resetsAt` 用 `+08:00` 寫，沒有別的帳號 → 兩條路徑都回 `wait <T 的 epoch + buf> …` 且相同
- `planned`：候選帳號的 `resetsAt` 用 `-05:30` 寫 → 兩條路徑的答案相同
- `--with-usage`：active 帳號的 `resetsAt` 用 `+08:00` 寫 → 第二行的 reset 欄等於 T 的 epoch，兩條路徑相同
- `""`：`resetsAt` 是 `""` → `accounts` 的 `r5` 是 0，`--with-usage` 第二行的 reset 欄是 0，兩條路徑相同 (現在 jq 回 `error:cswap_output_unparsable`)
- 文法以外：`resetsAt` 是 `<T>+0800` → `accounts` 與判斷模式在兩條路徑都回 `error:cswap_output_unparsable` (現在 python 會算出值)
- `rebuilt`：active 帳號 `usageStatus` 是 `token_expired`，hint 檔可用且夠新，last good 的 `resetsAt` 是 `not-a-time` → 兩條路徑回同一個答案 (用 hint)，不是 `error:*` (現在 jq 失敗)
- `rebuilt`：同上但沒有 hint，last good 的 `resetsAt` 用 `+08:00` 寫 → 兩條路徑都用它，答案相同
**必須抓到的破綻**：
- jq 只把 `+00:00` 換成 `Z` (`+08:00` 失敗或被當成 UTC)
- 負號只套在小時 (`-05:30` 差 1 小時)
- python 把沒有位移的時間當成本地時間 (`TZ=XST-8` 下差 8 小時)
- python 接受 jq 不接受的格式 (`+0800`)
- jq 的 `rebuilt` 在 hint 可用時仍解析 last good

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A6 'bash tests/hwap-helper-timezone.sh'`
Expected: FAIL (jq 的 `+08:00`、`-05:30`、沒有位移、`""`、`rebuilt` 列，python 的沒有位移與 `+0800` 列)

- [ ] **Step 3: Implement**

照〈決策〉。jq 沒有內建的位移解析：用 `capture` 取出日期時間與位移，日期時間加上 `Z` 交給 `fromdateiso8601`，再減去位移秒數。python 先用同一個 regex 比對，不符合就丟例外 (讓既有的 `|| { emit 'error:cswap_output_unparsable'; ... }` 接手)，沒有位移時補上 UTC 的 `tzinfo`。

- [ ] **Step 4: Run test to verify it passes**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/A6`
Expected: 每個檔案都 `PASS`，包括新的 `hwap-helper-timezone.sh`

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/hwap-helper.sh tests/hwap-helper-timezone.sh
git commit -m "fix(claude): hwap-helper 的 jq 與 python 用同一套 resetsAt 文法，帶位移的換算成 UTC (#58)"
```

## 執行紀錄

- **四份 `ts` 合成兩份** (`702e4d6`)：jq 的放在 `JQ_TS_DEFS`，`JQ_PCT_DEFS` 與 `--with-usage` 的 jq 都接上它。python 的放在 `PY_TS`，接在 `PY_COMMON` 與 `--with-usage` 的 python 前面。regex 用 `\A`/`\z` 與 `fullmatch`，兩邊都不接受結尾的換行
- **日曆上不存在的時間** (`4a4f33b`)：task review 的 reviewer 與 Codex 都指出符合文法的 `2026-02-31T00:00:00Z`、`T10:00:60Z` 會被 jq 的 `fromdateiso8601` 正規化成別的時間，python 則丟例外。jq 改成把算出來的 epoch 用 `todate` 轉回字串，跟原本的日期時間不同就當成無法解析
- **1970 的下限與 python 的 round trip** (`9029ee3`)：最終 review 的 fuzz (jq 1.6 與 1.7 共約 3300 次比較) 只剩年份 0001–0999 不一致 (jq 1.7 的 `todate` 不補零)，另外 jq 1.7 的 `fromdateiso8601` 對 epoch -1、-2 本身就失敗，而 Python 3.14 的 `fromisoformat` 接受 `T24:00:00`。Ruling: 兩條路徑都要求日期時間部分 (位移之前) 當成 UTC 讀不早於 `1970-01-01T00:00:00`，python 也做 round trip — 只補 jq 的年份補零不選，因為那樣仍留著 epoch -1、-2 的差異 — 早於 1970 的 `resetsAt` 變成無法解析 (cswap 不會給這種值)。`T24:00:00` 的列在 Docker 的 Python 3.12 上本來就會過，re-review 另外在 `python:3.14-slim` (3.14.10) 確認 helper 的 python 路徑回 `error:cswap_output_unparsable`
- **`--with-usage` 的數字 `resetsAt`**：判斷、`current`、`accounts`、`planned` 把數字當成 epoch，`--with-usage` 的第二行只讀字串，數字會讓它回 `usage none`。兩條路徑一致，是 A6 之前就有的行為 (稽核第 26 項)，檔頭已寫明
