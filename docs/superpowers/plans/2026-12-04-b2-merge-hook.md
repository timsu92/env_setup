# B2：兩支 hook 合成一支 smart compact hook (行為不變) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `settings.json` 裡只剩一支 smart compact hook，取代 ideal-compact hook 與 hwap hook。它註冊在兩者事件的聯集上，使用者看到的行為不變。

**Architecture:** 新的 `hooks/smart-compact.sh` 是唯一註冊的 hook，本身只做分派。兩支舊 script 用 `git mv` 改名成兩個流程檔，內容幾乎不動：
- `hooks/smart-compact-planned.sh`：計畫切換，原本的 ideal-compact
- `hooks/smart-compact-forced.sh`：強制切換與 gate，原本的 hwap

entry 讀一次 stdin，依事件決定要跑哪幾個流程。要跑兩個時，兩個流程以子程序同時執行，跟今天 Claude Code 平行跑兩支 hook 一樣。最後 entry 把兩邊的 stdout 合成一份、exit code 合成一個，並把收到的 TERM、HUP 轉給還在跑的流程。狀態檔、鎖與兩個流程之間的交會點都不動，留給 B3。

**Tech Stack:** bash、jq (沒有時用 python3)、Ansible

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-merge-design.md#一支-hook一個狀態檔一把鎖` (另見同一份 spec 的〈改名〉第一項、〈role〉與〈Testing Decisions〉)

**Ticket:** #60
**Base:** feat/51-smart-compact-merge

## Acceptance criteria (逐字取自 #60)

- [ ] 一支 smart compact hook 取代 ideal-compact hook 與 hwap hook，註冊在兩者事件的聯集上，`PreToolUse`、`UserPromptSubmit`、`PostCompact` 沿用約 8 天 (691200 秒) 的 timeout
- [ ] gate 與 statusline 用的回合計時 (`turn_start`/`turn_stop`) 由新 hook 處理，寫入時機不變 (gate 放行之後)
- [ ] 內部暫時可以保留兩個狀態檔，由 B3 統一
- [ ] role 部署新 hook，移除兩支舊 script 與它們在 `settings.json` 的註冊。在 Docker 裡先裝舊版再跑新版驗證
- [ ] 兩套測試改成跑新 script，預期不變
- [ ] Docker 裡：`bash tests/run` 全綠、`ansible-lint` 與 `--syntax-check` 通過、role 跑兩次第二次 `changed=0`

## Global Constraints

- **行為不變**：兩套測試 (`tests/ideal-compact-hook.sh`、`tests/hwap-compact-flow.sh`) 與 `tests/common-helpers.sh` 的 hook 列改成透過 `hooks/smart-compact.sh` 執行，預期不變。只有〈決策〉列出的三處例外可以改預期，每一處都要在 report 寫明對應哪一條
- **註冊**：聯集是 `PreToolUse:691200 PostToolUse UserPromptSubmit:691200 Stop Notification PreCompact PostCompact:691200 SessionStart`。證據：`tasks/high-watermark-auto-pause.yml:26-36` 與 `tasks/ideal-compact.yml:60-69`，Notification 只有 ideal-compact 有，PreToolUse 只有 hwap 有
- **不動的東西**：狀態檔、鎖檔與 prompt 檔的檔名 (`ideal-compact-state`、`hwap-compact-state`、`*.lock`、`hwap-compact-prompt`)、`turn_start`/`turn_stop`、`checkpoint-hold-until`、`hwap-hold-until`、`ideal-compact-history`、`common-helpers.sh` 的函式、hwap-helper、statusline 的行為
- **流程檔的內容只改三類**：分派用不到的 header 註解、對另一支 hook 的檔名引用，以及〈決策〉要求的地方。函式本體不動
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改
- **測試只在 Docker 裡跑**：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`。不帶指令時跑 `bash tests/run`。測試只用 `tests/fakes/`。`pc-*gate*` 那幾列偶爾因時間失敗是既有問題 (#75)，失敗時重跑一次並在 report 寫明，不修那幾列
- **role 的檢查只在 Docker 裡跑**：`docker run --rm -v <worktree>:/app:ro [-v <舊版本的目錄>:/old:ro] -v /tmp/claude-1000/s/601234057246/scratchpad/role-run:/scratch ubuntu:24.04 bash /scratch/check.sh`
  - 它跑 `ansible-lint` (印出 rc，log 在 `lint.log`)、兩個 profile 的 `--syntax-check`
  - 有 `/old` 時先用舊版本跑一次 `claude_code` role，再用新版本跑兩次
  - 最後列出 `~/.claude/skills/`、`~/.claude/hooks/` 與 `settings.json` 註冊的 hook。log 是同一個目錄的 `run-old.log`、`run1.log`、`run2.log`
  - container 裡沒有 `.git`，所以 `ansible-lint` 一直有 17 條 main 就有的違規。判準是跟 base 的 `lint.log` 相同，改到的檔案沒有違規
  - 絕不在這台機器上跑 role、hook 或 cswap

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **兩個流程以子程序同時執行**：Ruling: entry 分派給兩個由舊 script 改名而來的流程檔，需要兩個時平行執行 — 另一個做法是把兩支 script 合進同一個程序依序執行，但那樣會碰到四個問題 (證據見〈參考〉的 hook map 第 2b、4、8 節)：
  - 舊 script 裡的 `exit` 會切掉另一個流程
  - `UserPromptSubmit` 的 gate 可能睡好幾個小時，ideal-compact 的處理要不要排在它前面，兩種順序都會改變 hwap 看到的 phase
  - `__lock` 只有一個 `__LOCK_FD`，同一程序裡巢狀拿鎖會漏 fd 或自己卡死
  - 兩支 script 有同名函式 (`__field`、六個 `__on_*`)
  
  平行執行等於今天 Claude Code 平行跑兩支 hook，時序與競態都不變。代價：B3 統一狀態機時還是要改寫成單一程序，所以這一步只是過渡。
- **檔名**：
  - entry 是 `files/hooks/smart-compact.sh`
  - `git mv files/hooks/ideal-compact.sh files/hooks/smart-compact-planned.sh`
  - `git mv files/hooks/high-watermark-auto-pause.sh files/hooks/smart-compact-forced.sh`
  
  三個都部署到 `{{ claude_code_hook_dir }}`。流程檔用原本的 `$(dirname "${BASH_SOURCE[0]}")/../common-helpers.sh` 找函式庫，所以不用改。
- **狀態檔與鎖檔的改名延到 B3**：Ruling: B1 交接 (#60 的 comment) 說 B2 要改狀態檔與鎖檔的檔名，這裡改成由 B3 改 — B3 會把兩個狀態檔與兩把鎖合成一個，現在改名的話 B3 要再改一次，而 statusline 與測試也讀這些檔名 — B3 的 plan 必須用 smart compact 的名稱建新的狀態檔與鎖 (closing 時在 #61 留 comment)。hook script 的改名在這張完成。
- **分派規則**：`PreToolUse` 只跑 forced，`Notification` 只跑 planned，其他事件兩個都跑。事件讀不到或不認得 (例如輸入是 `{}`) 也兩個都跑，跟今天兩支 hook 都會被呼叫一樣。
  - planned 不能跑在 `PreToolUse`：它在每個事件前都會跑 `__ttl_step`，會讓每次 tool call 多一次加鎖，也會改變 hwap 讀到的 phase (hook map 第 8 節第 4 項)
- **事件讀取**：entry 用 `jq -r '.hook_event_name // empty'` 讀事件，沒有 jq 時用 `python3`，跟流程檔的 `__field` 一樣。
  - entry 只能用 bash 內建指令加上 `cat`、`mktemp`、`rm`、`dirname`、`jq`/`python3`，因為 `tests/ideal-compact-hook.sh` 的 nojq 列只放了一小組指令 (第 337-345 行附近)
- **函式庫檢查**：entry 先檢查 `$(dirname "${BASH_SOURCE[0]}")/../common-helpers.sh` 可讀。不可讀時在 stderr 印一次 `smart-compact: common-helpers.sh not found`，然後 exit 1，兩個流程都不跑。今天 hwap 在這種情況 exit 1，ideal-compact exit 0，使用者已經看得到 hwap 的錯誤。流程檔自己的檢查保留。
- **stdin**：entry 把 stdin 讀進 `mktemp` 建的暫存檔，兩個流程都從這個檔讀，結束時刪掉 (`trap ... EXIT`)。
- **stdout 合併** (〈參考〉的 hook map 第 2 節：同一次呼叫兩邊都印的，只有 PostToolUse)：
  - 只有一個流程印東西：原封不動輸出它的 bytes
  - 兩個都印，而且兩份都是有 `.hookSpecificOutput.additionalContext` 的 JSON 物件：輸出一份 JSON，以 forced 那份為底，`additionalContext` = forced 的文字 + `"\n\n"` + planned 的文字。forced 在前，因為今天實際生效的是 hwap 的停下指示 (hook map 第 2 節)
  - 其他兩邊都印的情況：只輸出 forced 那份，planned 那份丟掉，並在 stderr 印 `smart-compact: dropped planned output`。只有 forced 會 block，block 不能被稀釋
- **exit code**：forced 的 rc 不是 0 時用它，否則用 planned 的 rc。只跑一個流程時就是那一個的 rc。
- **訊號**：entry 用 `trap` 接 TERM、HUP，把收到的同一個訊號轉給還活著的流程子程序，然後繼續等它們結束，照上面的規則合併輸出與 rc。
  - 流程各自的 signal handler 不變。PostCompact 等待時 stderr 印的 `kill $$` 是流程自己的 PID，直接 kill 它也照舊
- **三處可以改的測試預期**：
  1. `tests/ideal-compact-hook.sh` 的 `no-library-exit`：0 → 1，理由見〈函式庫檢查〉
  2. `tests/hwap-compact-flow.sh` 的 `pc-kill-waiting`：`pc_pid` 現在是 forced 流程子程序的 PID，不是背景的 entry 的 PID。預期改成「`pc_pid` 是一個活著的程序，它的父程序是 entry 的 PID」
  3. `tk()` 這類從 script 抽函式的 helper，路徑改成新的流程檔
  
  其他列的預期不變。測試透過 entry 執行時多出另一個流程的副作用 (例如多出 `ideal-compact-state`、`turn_start`)，只要原本的斷言沒有檢查它就不改。真的撞到斷言時回報 `NEEDS_CONTEXT`，不自己改預期。

## Review Focus

1. **同一次 PostToolUse 兩個流程都要注入文字**：例如 hwap 在 queued 且 `stop_pending=1`，ideal-compact 又有 `pending_inject=pause`。使用者預期 agent 兩段文字都收到。Task 1 用真實流程的一列釘住，兩段文字要合在同一份 JSON 裡
2. **PostCompact 等待中，hook 被 Claude Code 或使用者 kill**：使用者預期流程照今天的取消行為回到 idle 或 standby，不留下 `waiting`。Task 1 用兩列釘住：kill entry 時轉給流程，kill stderr 印出的 PID 時照舊
3. **函式庫不見了**：使用者預期看到一次錯誤訊息，hook 不 block。Task 1 釘住 rc 1 與訊息只出現一次
4. **機器上沒有 jq**：使用者預期 hook 照常運作。Task 1 加一列只有 python3 時的 PostToolUse 合併
5. **從同時裝了兩支舊 hook 的機器升級**：使用者預期舊的註冊與 script 都消失，新的只註冊一次，別人的 hook 不受影響，第二次跑 role 沒有變更。由 Task 2 的 install-hooks 測試列與 role 檢查 (先舊後新) 釘住

## 參考

- **hook map**：兩支 hook 每個事件的行為、交會點、鎖、測試的寫死路徑。controller 在寫 plan 時整理，位置是 `/tmp/claude-1000/s/601234057246/scratchpad/b2-hook-map.md`。不在 repo 裡，實作者讀得到。行號以 05997d8 為準
- **B1 交接**：#60 的 comment，以及 `docs/superpowers/plans/2026-12-04-b1-rename-smart-compact.md` 的〈執行紀錄〉

---

### Task 1: entry hook、兩個流程檔、測試改走新 hook

**Files:**
- Create: `ansible/roles/claude_code/files/hooks/smart-compact.sh` (mode 0755)
- Rename: `files/hooks/ideal-compact.sh` → `files/hooks/smart-compact-planned.sh`，`files/hooks/high-watermark-auto-pause.sh` → `files/hooks/smart-compact-forced.sh` (`git mv`)
- Create: `tests/smart-compact-hook.sh`
- Modify: `tests/ideal-compact-hook.sh` (第 20-23、60 行複製 hook，`send()`、`pc_bg()`、no-library 與 nojq 列、`tk()` 第 204-210 行)
- Modify: `tests/hwap-compact-flow.sh` (第 22-23 行複製 hook，`send()`，PostCompact kill 列第 328-336 行)
- Modify: `tests/common-helpers.sh` (第 11-15 行複製 hook，第 450-507 行的 hook 列)

**Interfaces:**
- Consumes: 無
- Produces:
  - `hooks/smart-compact.sh`：Claude Code hook，stdin 是事件 JSON，stdout 與 exit code 照〈決策〉。Task 2 的 role 部署並註冊它
  - 兩個流程檔與它放在同一個目錄

- [ ] **Step 1: 寫 entry 的失敗測試 (`tests/smart-compact-hook.sh`)**

這支測試在暫存目錄放 entry 與函式庫，再放兩支假的流程檔 (`smart-compact-planned.sh`、`smart-compact-forced.sh`)。假流程把自己的名字、收到的 stdin 寫進 log，印出環境變數指定的 stdout，exit 指定的 rc，需要時睡著並把收到的訊號寫進 log。假流程是 entry 的外部協作者，地位跟 `tests/fakes/` 的 tmux 一樣，因為 entry 對外的契約就是「依事件執行流程、合併結果」。照 `tests/lib/isolation.sh` 與 `tests/lib/rows.sh` 的寫法。

**行為**：entry 依事件挑流程，兩個流程收到相同的 stdin，stdout、exit code 與訊號照〈決策〉合併與轉送
**測試位置**：hook 本身 (spec〈Testing Decisions〉「主要 seam：hook 本身」)，搭配假的流程檔
**期望值來源**：〈決策〉的分派表、合併規則、rc 規則，手寫的 literal JSON 與文字
**必須抓到的破綻**：
- `PreToolUse` 也跑了 planned
- `Notification` 也跑了 forced
- 兩邊都有 `additionalContext` 時只輸出一邊，或順序是 planned 在前
- 只有一邊印東西時輸出被重新序列化 (bytes 跟原本不同，例如少了結尾換行或 key 順序變了)
- planned rc 1、forced rc 0 時回 0
- TERM 沒有轉給子程序，或 entry 收到 TERM 後沒等子程序就結束
- 函式庫不見時仍然跑了流程，或訊息印了兩次

- [ ] **Step 2: 跑 Step 1 的測試，確認失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B2 'bash tests/smart-compact-hook.sh'`
Expected: FAIL (`hooks/smart-compact.sh` 不存在)

- [ ] **Step 3: `git mv` 兩支舊 script，寫 `hooks/smart-compact.sh`**

兩個流程檔的 header 註解改成說明自己是 smart compact 的哪個流程、由 `smart-compact.sh` 執行。註解裡對另一支 hook 的檔名引用 (例如 `ideal-compact.sh's own flow`、`hooks/high-watermark-auto-pause.sh`) 改成新的流程檔名。函式本體不動。entry 照〈決策〉的分派、事件讀取、函式庫檢查、stdin、stdout 合併、exit code、訊號寫，header 註解寫明這些規則與「兩個流程平行執行是為了保留兩支舊 hook 的時序，B3 統一」。

- [ ] **Step 4: 跑 Step 1 的測試，確認通過**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B2 'bash tests/smart-compact-hook.sh'`
Expected: 每一列 PASS

- [ ] **Step 5: 三套既有測試改成透過 entry 執行**

`tests/ideal-compact-hook.sh`、`tests/hwap-compact-flow.sh`、`tests/common-helpers.sh` 複製 entry 與兩個流程檔到 `$T/hooks/`，所有呼叫 hook 的地方改呼叫 `$T/hooks/smart-compact.sh`。`tk()` 改從 `smart-compact-planned.sh` 抽函式。只有〈決策〉列出的三處可以改預期。

- [ ] **Step 6: 用真實的流程加三列 (`tests/smart-compact-hook.sh`)**

**行為**：真實流程透過 entry 執行時，Review Focus 1、2、4 的情境照〈決策〉運作
**測試位置**：hook 本身，搭配真實的兩個流程檔與 `tests/fakes/` (跟 `tests/hwap-compact-flow.sh` 一樣準備 hwap 狀態檔與 ideal-compact 狀態檔)
**期望值來源**：`common-helpers.sh` 裡 `SMART_COMPACT_STOP_TEXT` 與 `SMART_COMPACT_PAUSE_TEXT` 的字面值 (測試用 `L()` 這類讀常數的方式取，不重算)，以 `"\n\n"` 接起來；取消行為以 `tests/hwap-compact-flow.sh` 的 `pc-kill` 列 (rc 1、phase idle、沒有送鍵) 為準
**必須抓到的破綻**：
- PostToolUse 的 hwap queued + `stop_pending=1` 加上 ideal-compact 的 `pending_inject=pause`，主 agent 只收到其中一段
- 兩段文字不在同一份 JSON (印了兩行 JSON)
- 背景的 entry 在 PostCompact 等帳號時被 TERM，hwap 狀態停在 `waiting`
- PATH 上沒有 jq 時 (照 `tests/ideal-compact-hook.sh` nojq 列的做法)，合併輸出跟有 jq 時不同

- [ ] **Step 7: 跑完整的測試**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B2`
Expected: 每個檔案都 `PASS`。report 列出改了預期的每一列與它對應的〈決策〉條目

- [ ] **Step 8: Commit**

```bash
git add -A ansible/roles/claude_code/files/hooks tests
git commit -m "refactor(claude): ideal-compact 與 hwap 由一支 smart-compact hook 分派執行 (#60)"
```

### Task 2: role 換成新 hook，移除舊的註冊與 script

**Files:**
- Create: `ansible/roles/claude_code/tasks/smart-compact.yml`
- Delete: `ansible/roles/claude_code/tasks/ideal-compact.yml`、`tasks/high-watermark-auto-pause.yml` (`git rm`，內容搬進新檔)
- Modify: `ansible/roles/claude_code/tasks/main.yml:50-54` (兩個 include 換成一個 `Install smart compact hook and skills`)
- Modify: 註解，`common-helpers.sh`、`statusline.sh`、`hwap-helper.sh`、`tasks/common-helpers.yml`、`tasks/hwap-helper.yml` 裡提到舊 hook 檔名或「ideal-compact flow」的地方 (位置見〈參考〉的 hook map 第 7 節，以及 B1 plan〈執行紀錄〉第一項)
- Modify: `README.md` 的 `claude_code` 那一列 (如果寫到 hook 名稱)
- Test: `tests/install-hooks.sh`

**Interfaces:**
- Consumes: Task 1 的三個檔案 (`hooks/smart-compact.sh`、`hooks/smart-compact-planned.sh`、`hooks/smart-compact-forced.sh`)
- Produces: 無 (B3 接手)

- [ ] **Step 1: 寫 install-hooks 的升級順序測試 (`tests/install-hooks.sh`)**

**行為**：照 role 的真實順序 (先註冊兩支舊 script，再 `--remove` 兩支，再註冊新的聯集)，結果只剩新的一份註冊，別人的 hook 原封不動，再跑一次整個順序三步都回 10
**測試位置**：`tests/install-hooks.sh` (spec〈Testing Decisions〉「role 的移除：沿用 `tests/install-hooks.sh`」)，jq 與 python 兩個 backend 都跑
**期望值來源**：〈Global Constraints〉的聯集註冊字串，手寫的期望 `settings.json` (每個事件裡別人的 hook 在前、新的在後，三個 691200)
**必須抓到的破綻**：
- 舊 script 的註冊沒有刪乾淨 (某個事件還留著)
- 新的註冊在某個事件出現兩次
- `Notification` 或 `PreToolUse` 漏掉
- timeout 掉在錯的事件上
- 第二輪有一步回 0

- [ ] **Step 2: 跑 Step 1 的測試**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B2 'bash tests/install-hooks.sh'`
Expected: 新列 PASS。`install_hooks.bash` 已經支援這個順序，所以第一次就會過；跑一次故意的變異 (例如期望少一個事件) 確認新列會紅，再改回來，寫進 report

- [ ] **Step 3: 寫 `tasks/smart-compact.yml`，換掉兩個舊的 task 檔**

順序：
1. hooks、skills 目錄與函式庫的 include (照舊)
2. 部署三個 script (0755)
3. 兩個 smart compact skill 與刪舊 skill 目錄的 task (照搬 `ideal-compact.yml`)
4. 用 `install_hooks.bash --remove` 移除兩支舊 script 的註冊 (`{{ claude_code_hook_dir }}/ideal-compact.sh`、`{{ claude_code_hook_dir }}/high-watermark-auto-pause.sh`)
5. 用 `ansible.builtin.file` `state: absent` 刪掉兩支舊 script
6. 用聯集註冊新 hook

每個 `install_hooks.bash` task 都照現行寫法：`changed_when: rc == 0`、`failed_when: rc not in [0, 10]`，`become_user: "{{ setup_user }}"`。timeout 的註解從兩個舊檔合併過來。`main.yml` 的兩個 include 換成一個。

- [ ] **Step 4: 掃註解與 README**

把〈Files〉列出的註解改成新的檔名 (`hooks/smart-compact.sh` 或對應的流程檔)，把「ideal-compact flow」改成「planned switch flow」，把「hwap's flow」改成「forced switch flow」(GLOSSARY 的用語)。

Run: `git grep -n 'high-watermark-auto-pause\|hooks/ideal-compact\|ideal-compact\.sh' -- ':!docs/superpowers'`
Expected: 只剩 `tasks/smart-compact.yml` 的移除 task 與 `tests/install-hooks.sh` 的升級列

- [ ] **Step 5: 跑完整的測試**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh /home/tim/projects/env_setup-wt/B2`
Expected: 每個檔案都 `PASS`

- [ ] **Step 6: role 的檢查 (先舊後新)**

先把 base 匯出成舊版本：`rm -rf /tmp/claude-1000/s/601234057246/scratchpad/role-run/old-base && mkdir -p $_ && git -C /home/tim/projects/env_setup-wt/B2 archive feat/51-smart-compact-merge | tar -x -C $_`。再跑 Global Constraints 的 role 檢查，帶上 `-v /tmp/claude-1000/s/601234057246/scratchpad/role-run/old-base:/old:ro`。

Expected：
- `run-old.log` 之後 `settings.json` 有兩支舊 hook 的註冊
- 新版本第一次之後，`~/.claude/hooks/` 有三個新 script，沒有 `ideal-compact.sh`、`high-watermark-auto-pause.sh`
- `settings.json` 每個事件只有 `smart-compact.sh` 一份註冊，三個事件帶 691200，沒有舊的註冊
- 第二次 `changed=0`
- lint 跟 base 相同，兩個 `--syntax-check` 通過

- [ ] **Step 7: Commit**

```bash
git add -A ansible/roles/claude_code tests README.md
git commit -m "feat(claude): role 部署 smart-compact hook，移除 ideal-compact 與 hwap 的舊註冊與 script (#60)"
```

## 執行紀錄

- **兩個流程以子程序平行執行** (`fe468a7`)：Ruling: entry 分派給兩個由舊 script `git mv` 而來的流程檔，需要兩個時平行執行 — 合進同一個程序依序執行的話，舊 script 的 `exit` 會切掉另一個流程，UserPromptSubmit 的順序會改變 hwap 看到的 phase，`__LOCK_FD` 只有一格，兩支 script 也有同名函式 — B3 統一狀態機時要改寫成單一程序，不沿用這個 entry
- **狀態檔與鎖檔的改名延到 B3**：Ruling: 只改了 hook script 的檔名，`ideal-compact-state`、`hwap-compact-state` 與兩把鎖照舊 — B3 會把它們合成一個，現在改名的話 B3 要再改一次 — B3 要用 smart compact 的名稱建新的狀態檔與鎖。B1 交接要 B2 做的這一項因此改由 B3 接手
- **測試的 helper 改看流程子程序** (`fe468a7`)：`tests/ideal-compact-hook.sh` 有四列 (`pc-hold-message-once`、`pc-term-in-lock-*`) 的 helper 原本找 hook 的 PID 底下的 `sleep`，現在多了一層。Ruling: `pc_bg` 用 `pgrep -P` 找 planned 流程的 PID (`FPID`)，`in_sleep()` 與 `pc-hold-message-once` 改看它 — 跟〈決策〉的第 2 個例外同一類，斷言的期望值不變 — 這幾列因此不再測「kill entry」，改由 `tests/smart-compact-hook.sh` 的真實流程 TERM 列負責
- **訊號只轉給還活著的流程** (`79e4086`)：task review 發現已經結束、被 bash 回收的流程 PID 仍會收到轉送的 TERM，PID 被重用時會打到無關的程序。改成只轉給 `/proc/<pid>/status` 顯示仍是 entry 子程序、不是 zombie 的流程。沒有 `/proc` 時改用 `kill -0` (`7d26336`)
- **在流程啟動前到的訊號** (`79e4086`、`7d26336`)：trap 在讀 stdin 之前就設好。流程啟動前收到 TERM 或 HUP 時，entry 不啟動流程，直接以 143 結束，暫存目錄照樣刪掉
- **等待流程結束改用 `wait -n -p`** (`7d26336`)：最終 review 實測到原本的輪詢讓每次 hook 呼叫多等最多 0.5 秒，而 PreToolUse 每次都會呼叫 cswap，所以每個 tool call 都會變慢。改成用 `wait -n -p` 同時等兩個流程，流程一結束就回應，並加了兩列計時測試 (一邊花 0.4 秒時 entry 要在 550 ms 內結束)。bash 5.0 以下沒有 `-p`，退回逐一 `wait`
- **Claude Code 怎麼取消 hook**：查了官方 hooks 文件 (code.claude.com/docs/en/hooks.md)。文件寫 hook 跑在自己的 session、沒有 controlling terminal，timeout 時會取消，但沒寫送哪個訊號；社群回報是對 hook 的 PID 送 SIGTERM。文件也寫明同一事件多支 hook 的 `additionalContext` 都會送到模型 (每段各自限 10000 字元)，這跟 entry 的合併方式一致。Ruling: INT 與 SIGKILL 不處理 — hook 沒有 controlling terminal，Ctrl-C 送不到它，而 SIGTERM 會被 entry 轉給流程；孤兒化的 PostCompact 等待在 claude 結束時也會自己停下 — 如果 Claude Code 其實會送 SIGKILL，被取消的 forced 流程之後可能還會切帳號、送按鍵
- **最終 fix wave 之後留下的四項**：
  - Ruling: `wait -n -p` 在訊號與流程結束只差約 1 ms、另一個流程還在跑時，有 1-3% 的機率把那個流程的非零 rc 記成 0，不修 — 流程只在自己沒印 JSON 的路徑 (gate 的 helper 錯誤、PostCompact 被取消) 才 exit 非零，所以 rc 掉了只會少顯示一則 stderr；B3 會改寫成單一程序 — 如果判斷錯了，某一次被取消的執行會回報成功
  - Ruling: 被轉送的 TERM 用預設動作殺掉流程時，可能印出一行 `wait: N: no such job`，rc 記成 127，不修 — 這跟真正的 143 一樣是非零值，差別只在多一行 stderr
  - Ruling: bash 5.0 以下的退路每次都會印出 `wait -p` 的用法錯誤，不修 — 支援的目標 (Ubuntu 22.04 起的 bash 5.1、Debian 12 起的 5.2、Alpine 的 5.2) 都不會走到
  - 計時測試的 550 ms 上限只有約 150 ms 的餘裕，留到 spec B 收尾的 review 一起放寬
- **部署**：role 刪掉兩支舊 script 之後，已經在跑的 Claude Code session 如果還用啟動時讀到的舊 hook 設定，每個事件都會找不到 script，gate 也會失效，直到 session 重啟。部署後要重開所有 Claude Code session
