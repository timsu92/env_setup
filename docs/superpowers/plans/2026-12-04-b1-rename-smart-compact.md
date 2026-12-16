# B1：改名成 smart compact (行為不變) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 使用者看到的名稱、常數、stderr 前綴與 skill 都改成 smart compact，行為不變。hook 註冊工具學會移除舊的註冊，給 B2 合併 script 時用。

**Architecture:** 兩支 hook script 的檔名、狀態檔與鎖檔的檔名留給 B2 (B2 把兩支合成一支，到時候一起改)，這張只改名稱與常數。`install_hooks.bash` 加一個 `--remove` 模式，jq 與 python 兩個 backend 都要有。role 部署 `smart-compact-*` 兩個 skill、刪掉 `ideal-compact-*` 兩個 skill 目錄。

**Tech Stack:** bash、jq、python3、Ansible

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-merge-design.md#改名` (另見同一份 spec 的〈role〉與〈Testing Decisions〉)

**Ticket:** #59
**Base:** feat/51-smart-compact-merge

## Acceptance criteria (逐字取自 #59)

- [ ] 屬於 smart compact 的常數 (原本的 `IDEAL_COMPACT_*` 與 hwap 流程的常數) 改成 `SMART_COMPACT_*`，gate 與 helper 的常數 (例如 `RATE_LIMIT_*`) 不改
- [ ] skill 改名成 `smart-compact-skip`、`smart-compact-standby`，HTML 標記改成 `<!-- smart-compact:skip -->`、`<!-- smart-compact:standby -->`，hook 辨認新名稱
- [ ] hook 與 gate 的 stderr 前綴改成 smart-compact
- [ ] hook 註冊工具能移除指定的註冊，第二次執行沒有變更，`tests/install-hooks.sh` 有測
- [ ] role 部署新的 skill、移除舊的 skill 目錄，README 同步更新
- [ ] 除了名稱之外，現有測試的預期不變
- [ ] Docker 裡：`bash tests/run` 全綠、`ansible-lint` 與 `--syntax-check` 通過、role 跑兩次第二次 `changed=0`

## Global Constraints

- 行為不變：除了名稱之外，現有測試的預期不變 (AC)。每一處改到測試預期的地方都要是名稱
- gate 與 helper 的常數不改 (`RATE_LIMIT_*`、`CSWAP_*`、`PLANNED_SWITCH_*`、helper 的 `HWAP_*` 環境變數 test seam)。hwap-helper 不改名 (spec〈改名〉)
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改
- 測試只在 Docker 裡跑：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`。測試只用 `tests/fakes/`
- role 的檢查只在 Docker 裡跑：`docker run --rm -v <worktree>:/app:ro [-v <舊版本的目錄>:/old:ro] -v /tmp/claude-1000/s/601234057246/scratchpad/role-run:/scratch ubuntu:24.04 bash /scratch/check.sh`。它把 repo 複製進 container，跑 `ansible-lint`、兩個 profile 的 `--syntax-check`，有 `/old` 時先用舊版本跑一次 `claude_code` role，再用新版本跑兩次，最後列出 `~/.claude/skills/`、`~/.claude/hooks/` 與 `settings.json` 註冊的 hook。log 在同一個目錄的 `run-old.log`、`run1.log`、`run2.log`。絕不在這台機器上跑 role

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **常數對照** (`common-helpers.sh` 是唯一定義的地方，所有引用一起改)：
  - `IDEAL_COMPACT_<X>` → `SMART_COMPACT_<X>`，X 是 `WARN_TASKS`、`ARM_TASKS`、`MARKER`、`RATE_SAMPLES`、`HISTORY_PER_ACCOUNT`、`SENT_TTL_SEC`、`COMPACT_TTL_SEC`、`STOPPED_TTL_SEC`、`PAUSE_TEXT`、`CANCEL_TEXT`、`CONTINUE_TEXT`
  - 兩支 hook 各有一份 compact 指示，名稱會撞，用 GLOSSARY 的計畫切換 (planned) 與強制切換 (forced) 分開：`IDEAL_COMPACT_COMPACT_TEXT` → `SMART_COMPACT_PLANNED_COMPACT_TEXT`，`HWAP_COMPACT_TEXT` → `SMART_COMPACT_FORCED_COMPACT_TEXT`
  - hwap 流程的其他常數：`HWAP_STOPPING_TTL_SEC` → `SMART_COMPACT_STOPPING_TTL_SEC`，`HWAP_STOP_TEXT` → `SMART_COMPACT_STOP_TEXT`，`HWAP_BLOCK_REASON` → `SMART_COMPACT_BLOCK_REASON`
  - 常數的值 (包括 `[[STOP_FOR_COMPACT]]` 與中文文字) 不變。註解裡提到舊名稱的一起改
  - 測試用的環境變數 (`IC_TMP_BASE`、`IC_MAX_WAIT_SEC` 等以 `IC_`、`HW_` 開頭的 test seam) 與 hook 內部的變數名稱 (`IC_phase`、`HW_STATE` 等) 不改，B2 合併時再整理
- **stderr 前綴**：`hooks/ideal-compact.sh`、`hooks/high-watermark-auto-pause.sh` 與 `common-helpers.sh` (`__gate`、`__cswap_add` 等) 印到 stderr 的 `ideal-compact:`、`high-watermark-auto-pause:` 一律改成 `smart-compact:`，後面的訊息內容不變。hwap-helper 不印 stderr，不動
- **skill**：`files/skills/ideal-compact-skip` → `files/skills/smart-compact-skip`，`ideal-compact-standby` → `smart-compact-standby` (用 `git mv` 保留歷史)。SKILL.md 的 `name:`、HTML 標記與內文裡的指令名稱跟著改，其他文字不變
- **hook 辨認**：`hooks/ideal-compact.sh` 的 `UserPromptSubmit` 改成辨認 `/smart-compact-skip`、`/smart-compact-standby` 與 `<!-- smart-compact:skip -->`、`<!-- smart-compact:standby -->`。舊名稱不再辨認 (舊的 skill 被 role 刪掉了)。其他地方的註解提到舊指令名稱的一起改
- **`install_hooks.bash --remove <hook-script>`**：從 `settings.json` 每一個事件刪掉執行 `<hook-script>` 的項目 (判斷方式跟新增時一樣：`.hooks[0].command == <hook-script>`)，其他項目的順序不變。刪完沒有項目的事件整個拿掉。有變更回 0 (照舊寫 `settings.json.bak`)，沒有可刪的 (包括 `settings.json` 不存在或沒有 `hooks`) 回 10 而且不寫檔、不建檔。`--remove` 不接受事件參數，多給了就照用法錯誤回 2。jq 與 python 兩個 backend 都要支援
- **role**：`tasks/ideal-compact.yml` 的兩個 skill loop 改成 `smart-compact-skip`、`smart-compact-standby`，另加一個 task 用 `ansible.builtin.file` `state: absent` 刪掉 `{{ claude_code_skills_dir }}/ideal-compact-skip` 與 `ideal-compact-standby`。task 的 `name:` 提到 skill 的地方改成 smart compact。hook script 的部署與註冊不變 (B2 才換 script)，所以這張還用不到 `--remove`
- **README**：`claude_code` 那一列加上 smart compact 的說明，例如「…hooks (including smart compact, which compacts before switching accounts; `/smart-compact-skip`, `/smart-compact-standby`)…」，其他列不動

## Review Focus

1. **漏改的引用**：常數改名後還有地方用舊名稱，在 `set -u` 的 statusline 或 hook 裡會變成 unbound variable 而整支失敗。Task 2 用 `grep -rn 'IDEAL_COMPACT_\|HWAP_STOP\|HWAP_COMPACT_TEXT\|HWAP_BLOCK_REASON' ansible tests` 在 `docs/` 以外沒有結果來釘住，加上完整的測試
2. **舊的 skill 目錄已經部署過**：從舊版本升級時，`~/.claude/skills/ideal-compact-*` 要被刪掉，否則使用者會看到兩組指令而舊的那組沒有作用。Task 2 的 role 檢查先跑舊版本再跑新版本釘住它
3. **`settings.json` 不存在時執行 `--remove`**：不建檔、回 10。Task 1 的測試列釘住它
4. **同一個事件上有別人的 hook**：`--remove` 只刪自己的，別人的項目與順序不變。Task 1 的測試列釘住它
5. **使用者打的是舊指令 `/ideal-compact-skip`**：新版本不再辨認，hook 當成一般 prompt，不影響流程。Task 2 加一列釘住 (預期跟送一般 prompt 一樣)

---

### Task 1: `install_hooks.bash --remove`

**Files:**
- Modify: `ansible/roles/claude_code/files/install_hooks.bash` (用法說明、參數解析、jq 與 python 的移除)
- Modify: `tests/install-hooks.sh`

**Interfaces:**
- Produces: `install_hooks.bash --remove <hook-script>` → exit 0 有變更、10 沒有變更、2 用法錯誤

- [ ] **Step 1: Write the failing test**

**行為**：移除指定 script 的所有註冊，只動自己的項目，第二次執行沒有變更
**測試位置**：`tests/install-hooks.sh`，jq 與 python 兩個 backend 各跑一次 (spec B〈Testing Decisions〉「role 的移除：沿用 `tests/install-hooks.sh` 測 hook 註冊的新增與移除」)
**期望值來源**：spec〈role〉「hook 註冊工具目前只會新增不會移除，所以要加上移除的功能，而且第二次執行時不再有變更」與本 plan〈決策〉
- 先註冊 `/h/hwap.sh` 與 `/h/ic.sh` (檔案裡現有的 `hwap`、`ic`)，`--remove /h/ic.sh` → rc 0，每個事件的 command 清單裡沒有 `/h/ic.sh`，`/h/hwap.sh` 的項目與順序不變，`settings.json.bak` 是移除前的內容
- 再一次 `--remove /h/ic.sh` → rc 10，`settings.json` 的內容與 mtime 都沒變
- 只有 `/h/ic.sh` 註冊的事件 (例如 `PostToolUse`、`PostCompact`) 移除後整個不在 `.hooks` 裡
- `settings.json` 不存在時 `--remove /h/ic.sh` → rc 10，檔案仍然不存在
- `--remove /h/ic.sh Stop` → rc 2
**必須抓到的破綻**：
- 刪到別人的項目或改了順序
- 第二次執行回 0 或改寫檔案
- 留下空的事件陣列
- 不存在時建出 `settings.json`

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B1 'bash tests/install-hooks.sh'`
Expected: FAIL (`--remove` 被當成 hook script 名稱)

- [ ] **Step 3: Implement**

照〈決策〉。`settings.json` 不存在時不能像新增模式那樣先寫 `{}`。

- [ ] **Step 4: Run test to verify it passes**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B1`
Expected: 每個檔案都 `PASS`

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/install_hooks.bash tests/install-hooks.sh
git commit -m "feat(claude): install_hooks.bash 能用 --remove 移除 hook 的註冊 (#59)"
```

### Task 2: 常數、stderr 前綴、skill 與 role 改名成 smart compact

**Files:**
- Modify: `ansible/roles/claude_code/files/common-helpers.sh`、`files/hooks/ideal-compact.sh`、`files/hooks/high-watermark-auto-pause.sh`、`files/statusline.sh` (用到常數的地方)
- Rename: `files/skills/ideal-compact-skip/` → `files/skills/smart-compact-skip/`，`files/skills/ideal-compact-standby/` → `files/skills/smart-compact-standby/`
- Modify: `ansible/roles/claude_code/tasks/ideal-compact.yml`、`README.md`
- Modify: `tests/*.sh` 裡用到舊名稱的地方 (只改名稱)

**Interfaces:**
- Consumes: 無
- Produces: 〈決策〉的常數名稱、skill 名稱、HTML 標記與 stderr 前綴，B2 之後都用這些

- [ ] **Step 1: Write the failing test**

**行為**：使用者看到的名稱都是 smart compact，行為跟改名前一樣
**測試位置**：既有的 `tests/ideal-compact-hook.sh`、`tests/hwap-compact-flow.sh`、`tests/common-helpers.sh`、statusline 的測試 (hook 的事件 seam，spec B〈Testing Decisions〉主要 seam)
**期望值來源**：spec〈改名〉、本 plan〈決策〉
- 測試裡送 `/ideal-compact-skip`、`/ideal-compact-standby` 與舊 HTML 標記的列，改成新名稱，預期結果不變
- 檢查 stderr 前綴的列 (`ideal-compact:`、`high-watermark-auto-pause:`) 改成 `smart-compact:`，其餘訊息不變
- 引用常數的地方改成新名稱
- 新增一列：送 `/ideal-compact-skip` (舊指令) → 結果跟同一個狀態下送一般 prompt 相同
**必須抓到的破綻**：
- 測試的預期除了名稱之外被改動
- hook 仍然辨認舊指令

- [ ] **Step 2: Run test to verify it fails**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B1`
Expected: FAIL (新名稱還沒有實作)

- [ ] **Step 3: Implement**

照〈決策〉改名，用 `git mv` 移動 skill 目錄。改完之後 `grep -rn 'IDEAL_COMPACT_\|HWAP_STOP\|HWAP_COMPACT_TEXT\|HWAP_BLOCK_REASON\|ideal-compact-skip\|ideal-compact-standby\|ideal-compact:skip\|ideal-compact:standby' ansible tests README.md` 只能剩下 role 刪除舊 skill 目錄的那個 task 與 Task 2 新增的舊指令測試列。

- [ ] **Step 4: Run test to verify it passes**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B1`
Expected: 每個檔案都 `PASS`

- [ ] **Step 5: role 的檢查**

先把 base 匯出成舊版本：`rm -rf /tmp/claude-1000/s/601234057246/scratchpad/role-run/old-base && mkdir -p $_ && git -C /home/tim/projects/env_setup-wt/B1 archive feat/51-smart-compact-merge | tar -x -C $_`，再跑 Global Constraints 的 role 檢查，帶 `-v /tmp/claude-1000/s/601234057246/scratchpad/role-run/old-base:/old:ro`。
Expected：`ansible-lint` 沒有違規，兩個 `--syntax-check` 通過，新版本第二次 `changed=0`，`skills` 只有 `smart-compact-skip`、`smart-compact-standby` (沒有 `ideal-compact-*`)

- [ ] **Step 6: Commit**

```bash
git add -A ansible/roles/claude_code tests README.md
git commit -m "refactor(claude): ideal-compact 與 hwap 流程的名稱、常數、skill 改成 smart compact (#59)"
```

## 執行紀錄

- **hook script、狀態檔、鎖檔的檔名留給 B2**：Ruling: B1 只改常數、skill、標記、stderr 前綴，`ideal-compact.sh`、`high-watermark-auto-pause.sh`、各自的狀態檔與鎖檔、role 裡註冊與部署 hook 的 task 名稱都不動 — 現在改名的話，B2 把兩支 script 合成一支、換成一個狀態檔時要再改一次 — spec〈改名〉要求的這幾個檔名要由 B2 完成，B2 的 plan 必須列進去。程式註解裡還寫著 ideal-compact 的地方 (`common-helpers.sh` 約第 31-38、266、772、784 行，`statusline.sh` 約第 711 行) 也一起留給 B2
- **SessionStart 的 `systemMessage`** (`4f0561a`)：`ideal-compact: <mode>` 也改成 `smart-compact: <mode>`。它不是 stderr，但使用者看得到，屬於 spec〈改名〉的「名稱」，所以測試預期跟著改
- **舊指令的測試不比 `phase_at`** (`bbd5da9`)：`old-command-*` 拿舊指令與一般 prompt 在同一個狀態下的結果比對。`armed`、`stopped` 時一般 prompt 會寫入 `phase_at=$(date +%s)`，兩次執行跨秒時整個狀態檔不同，task review 在 Docker 跑 5 次重現 1 次。改成兩邊都濾掉 `phase_at=` 再比，其他欄位照舊逐字比
- **`--remove` 的 jq 遇到格式不對的 `settings.json`** (`42c6470`)：最終 review 的 fix wave 讓 jq 只把「陣列裡、是物件、`.hooks` 是陣列、`.hooks[0]` 是物件而且 command 相符」的 entry 當成自己的，其他原樣保留，跟 python 一致。加註冊模式有同樣的差異，是 main 上就有的行為，開成 #77
- **fix wave 一併做的小項** (`42c6470`)：`tasks/main.yml` 的 include 名稱改成 "Install ideal-compact hook and smart compact skills"，舊指令測試補上 `<!-- ideal-compact:standby -->`，`--remove` 的測試改成整個 entry 比對 (外來 entry 帶 `matcher`、`timeout`)，並補「原本就空的 event 保留」兩列
- **Task 2 Step 5 的 lint 預期**：plan 寫「`ansible-lint` 沒有違規」，實際上 container 裡 (沒有 `.git`) 一直有 17 條 main 就有的違規 (例如 `roles/zplug/tasks/main.yml` 的 risky-shell-pipe)。判準改成「跟 base 的 lint 輸出相同、改到的檔案沒有違規」，三次 role 檢查都符合
- **既有的不穩定測試**：`pc-claude-gone-gate-rc`、`pc-claude-gone-gate-no-hold` 在 Docker 連跑 9 次失敗 1 次，跟改名無關，記在 #75
