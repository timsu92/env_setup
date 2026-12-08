# C6：豁免、status 列出這一輪、zsh completion Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 使用者可以在 session 裡 (`/smart-compact-exempt`) 或任何終端機 (`smart-compact exempt <session>`) 讓這一輪不等某個 session，`smart-compact status` 看得到這一輪的登記板，所有子指令與 session 參數都有 zsh completion，而且 role 會部署它們。

**Architecture:**
- 豁免是在登記板記 `session <sid> exempt <now>`，`__round_waiting` 本來就不等 `exempt`。skill 由計畫流程的 UserPromptSubmit 認出來 (同 `/smart-compact-skip`)，CLI 沿用 C4 的 `__session_resolve` 與歧義處理
- `smart-compact status` 在登記板存在時多一行這一輪的摘要與一欄 `round`，沒有登記板時輸出不變
- completion 是一個 zsh snippet，子指令寫死，session 候選由 `smart-compact` 的隱藏子指令 `__complete` 印出

**Tech Stack:** bash、zsh completion、Ansible

**Spec:** `docs/superpowers/specs/2026-12-03-smart-compact-multi-session-design.md#使用者指令`

**Ticket:** #70
**Base:** feat/52-smart-compact-multi-session

## Acceptance criteria (逐字取自 #70)

- [ ] `/smart-compact-exempt` (skill) 在那個 session 裡豁免自己，`smart-compact exempt <session>` 在任何終端機豁免指定的 session，登記板記 `exempt`
- [ ] `<session>` 的解析與 C4 相同
- [ ] zsh completion 補全子指令 (`status`、`exempt`、`unhold`) 以及登記板上與被擋住的 session
- [ ] role 部署 skill 與 completion
- [ ] 測試：兩種豁免、completion (沿用 `tests/claude-screen-completion.zsh` 的做法)
- [ ] Docker 裡：`bash tests/run` 全綠、role 跑兩次第二次 `changed=0`

## Global Constraints

- **沒有登記板時行為不變**：hook 與 `smart-compact status` 對使用者看得到的輸出 (stdout、stderr、送出的按鍵、exit code) 與現在相同，既有的測試列不改預期
- **鎖的規則** (同 C2)：機器鎖只在讀寫登記板時拿，持有時不呼叫 helper、不點名、不 sleep，也不與 session 的狀態鎖同時持有。計畫流程的 hook 在放開狀態鎖之後才記 `exempt`
- `smart-compact` 的訊息用英文，與 `status`、`unhold` 一致
- **讀別的 session 的狀態**一律經過 `__session_field`/`__phase_display` (subshell)
- `docs/superpowers/` 底下的 spec 與 plan 是凍結的文件，不改 (這份 plan 的〈執行紀錄〉除外)
- **測試只在 Docker 裡跑**：`/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> ['bash tests/<file>.sh']`，不帶指令時跑 `bash tests/run`
  - worktree 是 bind mount 進 container 的，跑測試時不能改檔。mutant 一個一個做：改、跑、還原，並確認還原了
  - `sig-race-rc-is-flows` (#78) 偶爾失敗是既有問題，失敗時重跑一次，並寫進 report
- **role 只在 Docker 裡跑**：用 `/tmp/claude-1000/s/601234057246/scratchpad/role-run/` 的 `check.sh` 與 `test-role.yml` (見那裡的註解：`/app` 唯讀掛 worktree、`/scratch` 掛那個目錄)，跑兩次，第二次 `changed=0`
- 絕不在這台機器上跑 hook、cswap、`smart-compact`、測試或 role

## 決策 (spec 沒寫到、由 controller 在寫 plan 時裁決)

- **`/smart-compact-exempt` skill**：`files/skills/smart-compact-exempt/SKILL.md`，格式照 `smart-compact-skip` (frontmatter 有 `disable-model-invocation: true`，內文第一行 `<!-- smart-compact:exempt -->`)。回覆一句話：這個 session 在這一輪帳號切換不會被等，沒有進行中的一輪時沒有影響
- **計畫流程的 `__on_prompt`**：第一個字是 `/smart-compact-exempt` 或 prompt 含 `<!-- smart-compact:exempt -->` 時 `kind=exempt`。它像 skip 一樣只加 dirty，不觸發 `__ic_takeover` (不是使用者在說話)，也不改 phase、skip、suppress。放開狀態鎖之後 `__round_mark "$SMART_COMPACT_SELF" exempt "$(date +%s)"` (`__round_mark` 在沒有登記板時什麼都不做)
  Ruling: 豁免不讓計畫流程退回 standby — 它只代表「這一輪別等我」，與 skip、suppress 一樣不是在跟 agent 說話 — 代價：在 `stopped` 下了豁免的 session 仍會照計畫流程自己 compact
- **`smart-compact exempt <session>`**：解析與歧義處理與 `unhold` 共用一個函式 (從 `__sc_unhold` 抽出 `__sc_resolve_one <query>`，設定 pid、sid、project、name，0 行或多行時印同樣的訊息並回 2)。沒有登記板 (`__round_exists`) 時印 `smart-compact: no round is on` 到 stderr，exit 1。否則 `__round_mark <sid> exempt <now>`，印 `exempted <project> (<name>) from this round`，exit 0。不論它在登記板上原本是什麼都改成 `exempt` (使用者明確說不等它)
- **`smart-compact status` 列出這一輪** (spec〈使用者指令〉的 status 一項沒有分到任何 ticket，使用者指令都在 C6，所以由 C6 做)：
  - 沒有登記板時輸出不變
  - 有登記板時，表頭前多一行 `round since <HH:MM> (<n> waiting)`，這一輪有切換失敗的帳號時接上 `, switch failed: <n,n>`。`column -t` 只套在表格上
  - 表格最後多一欄 `round`：登記板上有記錄的印那個記錄 (`compacting`、`compacted`、`exempt`、`sent`、`skipped`)，沒有記錄但在 `__round_waiting` 名單上的印 `waiting`，其他印 `-` (不參與的原因已經在 `compact` 欄)。被擋住的 session (phase 是 `waiting`、`pc_pid` 活著而且 cmdline 含 `smart-compact`，與 `unhold` 同一個判斷，抽成 `__sc_is_held <sid>`) 再接上 `,held`
  Ruling: 登記板放進現有的表格多一欄，不另外印一張表 — 同一個 session 的資料在同一行，不參與的原因已經在 `compact` 欄 — 代價：有登記板時表格多一欄，比較寬
- **`smart-compact __complete <exempt|unhold>`** (隱藏，不列在 usage)：每個候選一行 `<token>\t<描述>`，描述是 `<project> (<name>)`。token 依序取第一個能讓 `__session_resolve` 剛好解析到這一個 session 的：使用者取的名稱、專案名稱、pid
  - `exempt`：沒有登記板時不印。有登記板時，round 欄是 `waiting`、`sent` 或 `compacting` 的 session (還會讓這一輪等的)
  - `unhold`：`__sc_is_held` 的 session
  - 其他參數：不印，exit 0
- **zsh completion**：`files/interactive/97-smart-compact-completion.zsh` 定義 `_smart-compact`，第一個參數補 `status`、`exempt`、`unhold` (附一句說明，用 `_describe`)，`exempt`/`unhold` 的第二個參數用 `smart-compact __complete <子指令>` 的輸出給 `_describe` (token 裡的 `:` 要跳脫)。`compdef _smart-compact smart-compact`，只在 `smart-compact` 存在而且 `compdef` 可用時。檔頭註解照 `97-claude-screen-completion.zsh` 說明為什麼是 97
- **role**：`tasks/smart-compact.yml` 的 skill 迴圈加上 `smart-compact-exempt`，另外一個 task 部署 completion snippet 到 `~/.config/zsh/interactive/97-smart-compact-completion.zsh` (照 `launcher.yml` 部署 claude-screen completion 的寫法)

## Review Focus

1. **豁免時被豁免的 session 正在 compact** (`compacting`)：記成 `exempt`，名單上不再有它，等待的 gate 在下一圈前進。Task 1 一列
2. **在 `stopped` 下 `/smart-compact-exempt`**：phase 不變 (不被當成使用者打斷)。Task 1 一列
3. **status 的 `round` 欄在 session 名稱有空白、或登記板上的 session 已經不在了**：已經死掉的 session 不出現在表格 (表格只列活著的)，名稱有空白不錯欄。Task 2 一列
4. **completion 候選在兩個 session 同一個專案時**：token 退到 pid，而且那個 token 解析得回去。Task 3 一列
5. **completion 在沒有 `smart-compact` 或沒有登記板時**：補子指令仍然可用，session 參數沒有候選，不印錯誤。Task 3 一列

## 參考

- **C4、C5 的交接**：#70 的 comment (`__session_resolve`、`__session_field`、`__sc_unhold` 的歧義處理、held 的判斷、`skipped` 的新來源)
- **skill 前例**：`files/skills/smart-compact-skip/SKILL.md` 與計畫流程 `__on_prompt` 認 skip 的那一段
- **CLI**：`files/smart-compact` 的 `__sc_status`、`__sc_unhold`
- **completion 前例**：`files/interactive/97-claude-screen-completion.zsh`、`tests/claude-screen-completion.zsh`、`tasks/launcher.yml`
- **測試前例**：`tests/smart-compact-round.sh` 的 `sim`、`send`、`board`、`bd`、`gate_bg`；`tests/smart-compact-sessions.sh` 的 status 與 unhold 列

---

### Task 1: 兩種豁免

**Files:**
- Create: `ansible/roles/claude_code/files/skills/smart-compact-exempt/SKILL.md`
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-planned.sh` (`__on_prompt`)
- Modify: `ansible/roles/claude_code/files/smart-compact` (`__sc_resolve_one`、`exempt` 子指令、usage、檔頭註解)
- Test: `tests/smart-compact-round.sh` (skill 經過 hook)、`tests/smart-compact-sessions.sh` (CLI)

**Interfaces:**
- Consumes: C4 的 `__session_resolve`；C2 的 `__round_mark`、`__round_exists`、`__round_waiting`
- Produces: `__sc_resolve_one <query>` (設定 `pid sid project name`，回 0 或 2)；登記板的 `exempt` 記錄。Task 2、3 用 `__sc_resolve_one`

- [ ] **Step 1: 寫測試列**

```
exempt-skill-marks: 登記板存在 (sidB busy 要等)，sidA 送 UserPromptSubmit prompt="/smart-compact-exempt" → 登記板有 `session sidA exempt <epoch>`，`SMART_COMPACT_SELF=sidB` 的 `__round_waiting` 不含 sidA
exempt-skill-marker: prompt 是 skill 展開後的內文 (含 `<!-- smart-compact:exempt -->`) → 同上
exempt-skill-no-board: 沒有登記板 → 沒有建立登記板，sidA 的狀態除了 dirty 不變
exempt-skill-stopped: sidA 的計畫流程在 stopped，送 /smart-compact-exempt → phase 仍是 stopped、suppress 不變
exempt-skill-ends-wait: gate (sw2) 在等 sidC (idle 以外、要等的)，sidC 送 /smart-compact-exempt → gate 在 POLL 兩圈內切換
exempt-cli-marks: `smart-compact exempt beta` → exit 0，stdout `exempted beta (-) from this round`，登記板 beta 那個 session 是 exempt
exempt-cli-over-compacting: 登記板上 sidB 是 compacting → exempt 之後是 exempt
exempt-cli-no-round: 沒有登記板 → exit 1，stderr `smart-compact: no round is on`，沒有建立登記板
exempt-cli-ambiguous: 兩個 alpha → exit 2，stderr 與 unhold 的歧義訊息相同格式 (`smart-compact: alpha is ambiguous:` 加候選)，登記板不變
exempt-cli-none: exit 2，`smart-compact: no session matches nope`
usage-lists-exempt: `smart-compact --help` 含 `smart-compact exempt <session>`
```

- [ ] **Step 2: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/smart-compact-round.sh 2>&1 | grep -E "^FAIL"; bash tests/smart-compact-sessions.sh 2>&1 | grep -E "^FAIL"'`
Expected: 新的列失敗 (exempt-skill-no-board 可能已經通過)

- [ ] **Step 3: 實作**

照〈決策〉的 skill、`__on_prompt`、`__sc_resolve_one` 與 `exempt`。`unhold` 改用 `__sc_resolve_one`，它既有的列不改預期。mutant：`kind=exempt` 也觸發 takeover (要被 exempt-skill-stopped 抓到)、拿掉 CLI 的 `__round_exists` 檢查

- [ ] **Step 4: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/skills/smart-compact-exempt ansible/roles/claude_code/files/hooks/smart-compact-planned.sh ansible/roles/claude_code/files/smart-compact tests/smart-compact-round.sh tests/smart-compact-sessions.sh
git commit -m "feat(claude): 兩種豁免：/smart-compact-exempt 與 smart-compact exempt (#70)"
```

### Task 2: `smart-compact status` 列出這一輪

**Files:**
- Modify: `ansible/roles/claude_code/files/smart-compact` (`__sc_status`、`__sc_is_held`、檔頭註解)
- Test: `tests/smart-compact-sessions.sh`

**Interfaces:**
- Consumes: Task 1 的 `__sc_resolve_one` (unhold 改用 `__sc_is_held`)；C2 的 `__round_read`、`__round_waiting`
- Produces: `__sc_is_held <sid>` (回 0 = 被擋住，並設定 `held_pid`)；status 的 `round` 欄。Task 3 的 `__complete` 用同一套判斷

- [ ] **Step 1: 寫測試列**

```
status-no-board-unchanged: 既有的 status 列不改，沒有登記板時沒有摘要行也沒有 round 欄
status-round-summary: 登記板 started 在某個時間、sidB 要等 → 第一行 `round since <HH:MM> (1 waiting)`，表頭最後一欄是 round
status-round-failed: 登記板 `failed 2,3` → 摘要行接上 `, switch failed: 2,3`
status-round-column: sidB compacting、sidC exempt、sidD 在名單上沒有記錄、sidE context 不夠 → round 欄依序 compacting、exempt、waiting、-
status-round-held: sidB phase waiting、pc_pid 是活著的 smart-compact 程式、登記板 compacted → round 欄 `compacted,held`
status-round-dead-session: 登記板上有一個已經不在的 sessionId → 表格沒有它，不出錯
status-round-name-with-space: 使用者取的名稱有空白 → 欄位數不變 (以 tab 切)
```

- [ ] **Step 2: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/smart-compact-sessions.sh 2>&1 | grep -E "^FAIL"'`
Expected: status-no-board-unchanged 通過，其他新的列失敗

- [ ] **Step 3: 實作**

照〈決策〉的 status。`__sc_unhold` 的 held 判斷改用 `__sc_is_held`，既有的 unhold 列不改預期

- [ ] **Step 4: 在 Docker 裡跑完整 suite**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
Expected: 全部 PASS

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/smart-compact tests/smart-compact-sessions.sh
git commit -m "feat(claude): smart-compact status 列出這一輪的登記板 (#70)"
```

### Task 3: zsh completion 與 role 部署

**Files:**
- Create: `ansible/roles/claude_code/files/interactive/97-smart-compact-completion.zsh`
- Modify: `ansible/roles/claude_code/files/smart-compact` (`__complete`)
- Modify: `ansible/roles/claude_code/tasks/smart-compact.yml` (skill 迴圈、completion snippet)
- Test: `tests/smart-compact-sessions.sh` (`__complete` 的輸出)、Create: `tests/smart-compact-completion.zsh`

**Interfaces:**
- Consumes: Task 1 的 `__sc_resolve_one`、Task 2 的 `__sc_is_held` 與 round 欄的判斷
- Produces: `smart-compact __complete <exempt|unhold>` (每行 `<token>\t<描述>`)；`_smart-compact`

- [ ] **Step 1: 寫測試列**

`tests/smart-compact-sessions.sh`：

```
complete-exempt: 登記板存在，sidB (專案 beta) 在名單上、sidC compacted → 只印 `beta\tbeta (-)`
complete-exempt-no-board: 沒有登記板 → 沒有輸出，exit 0
complete-unhold: sidB 被擋住 (同 status-round-held) → 印它，其他不印
complete-user-name-first: 被擋住的 session 有使用者取的名稱 work → token 是 work
complete-same-project-pid: 兩個 alpha 都在名單上 → 兩個 token 都是 pid，各自用 `smart-compact exempt <token>` 解析得到 (exit 0)
complete-unknown: `__complete foo` → 沒有輸出，exit 0
```

`tests/smart-compact-completion.zsh` (照 `tests/claude-screen-completion.zsh` 的隔離與 `shell_run` 做法)：

```
completion-mapped: 有 smart-compact 時 `_comps[smart-compact]` 是 _smart-compact，在 compinit 讀舊的 .zcompdump 之後仍然是
completion-absent: PATH 上沒有 smart-compact 時沒有對應，載入 snippet 不出錯
completion-subcommands: stub `_describe` 記下收到的候選，words=(smart-compact '') CURRENT=2 呼叫 _smart-compact → 候選是 status、exempt、unhold
completion-sessions: stub 的 smart-compact 對 `__complete exempt` 印 `beta\tbeta (-)`，words=(smart-compact exempt '') CURRENT=3 → 候選是 beta
completion-colon-escaped: stub 印 `a:b\t…` → 候選是 `a\:b`
```

- [ ] **Step 2: 在 Docker 裡跑，確認新的列失敗**

Run: `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree> 'bash tests/smart-compact-sessions.sh 2>&1 | grep -E "^FAIL"; zsh tests/smart-compact-completion.zsh 2>&1 | grep -E "^FAIL"'`
Expected: 新的列失敗 (completion-absent 可能已經通過)

- [ ] **Step 3: 實作**

照〈決策〉的 `__complete`、completion snippet 與 role 的兩處修改

- [ ] **Step 4: 在 Docker 裡跑完整 suite、lint 與 role**

Run:
- `/tmp/claude-1000/s/601234057246/scratchpad/docker/run-tests.sh <worktree>`
- `docker run --rm -v <worktree>:/app:ro -v /tmp/claude-1000/s/601234057246/scratchpad/role-run:/scratch ubuntu:24.04 bash /scratch/check.sh`

Expected: 測試全部 PASS；`ansible-lint` 的結果與 base 相同；role 第一次與第二次都成功，第二次 `changed=0`；`/home/tim/.claude/skills/` 有 `smart-compact-exempt`，`/home/tim/.config/zsh/interactive/` 有 `97-smart-compact-completion.zsh` (在 check.sh 的輸出或另外 `ls` 確認)

- [ ] **Step 5: Commit**

```bash
git add ansible/roles/claude_code/files/interactive/97-smart-compact-completion.zsh ansible/roles/claude_code/files/smart-compact ansible/roles/claude_code/tasks/smart-compact.yml tests/smart-compact-sessions.sh tests/smart-compact-completion.zsh
git commit -m "feat(claude): smart-compact 的 zsh completion，role 部署 exempt skill 與 completion (#70)"
```

## 執行紀錄

commit 範圍：f36cee2..bd1d590。做出來的東西與上面〈決策〉不同或多出來的地方，以做出來的為準：

- **`smart-compact exempt` 先看有沒有進行中的一輪，再解析 session**：沒有一輪時不論參數是什麼都印 `smart-compact: no round is on`，exit 1
- **`exempt` 不改已經 compact 完的 session**：〈決策〉的「不論它在登記板上原本是什麼都改成 `exempt`」不成立。被擋住的 session 印 `smart-compact: <project> (<name>) has already compacted and is held until the round ends; smart-compact unhold <query> lets it go` 到 stderr，exit 1。沒被擋住、記錄是 `compacted` 的印 `<project> (<name>) has already compacted; the round does not wait for it`，exit 0。兩者都不改登記板
- **status 的用語**：〈決策〉的格式改成下面這樣，`--help` 與檔頭註解也加上說明：
  - 摘要行是 `round of account switches since <時間>: waiting for <n> session(s)`，有切換失敗的帳號時接 `; switch failed for account(s) <n,n>`。單複數照數量，時間不是今天時是 `MM-DD HH:MM`
  - `round` 欄：`waiting` 改成 `to compact` (避免與 status 欄卡在對話框的 `waiting` 撞名)，`sent` 改成 `/compact sent`。超過逾時的 `compacting` 當成沒有記錄，點名仍要等它就是 `to compact`，否則 `-`
  - `skipped` 的原因在印的時候推算：那個 session 的輸入框現在是草稿就印 `skipped: input draft`。登記板的格式不變
- **completion 的 token**：依序試使用者取的名稱、專案名稱、pid、sessionId，每一個都要解析回剛好這一個 session 才用，四個都不行就不列 (〈決策〉原本沒有驗證 pid，也沒有 sessionId)。候選只掃一次 session 紀錄，在記憶體裡比對
- **`exempt` 的補全候選是 `__round_waiting` 的名單**，不是看登記板上的記錄 (〈決策〉寫的是 round 欄為 `waiting`、`sent`、`compacting` 的)，過期的 `compacting` 不再出現
- **completion 跳脫 `\` 與 `:`**
- **README 的 `claude_code` 一列**補上 `/smart-compact-exempt`、`smart-compact exempt`/`unhold`、status 的這一輪資訊與 zsh completion

### 裁決

- Ruling: C6 也實作 spec〈使用者指令〉的 status 列出登記板 — 沒有任何 ticket 的 AC 涵蓋它，而使用者指令都在 C6 — 代價：C6 多一個 task，若使用者想放在別處，它是獨立的一個 commit
- Ruling: 豁免不讓計畫流程退回 standby — 它只代表「這一輪別等我」，與 skip、suppress 一樣不是在跟 agent 說話 — 代價：在 `stopped` 下了豁免的 session 仍會照計畫流程自己 compact
- Ruling: 登記板放進現有的表格多一欄，不另外印一張表 — 同一個 session 的資料在同一行 — 代價：有登記板時表格比較寬
- Ruling: `exempt` 先確認有一輪再解析 — 沒有一輪就沒有東西可豁免 — 代價：沒有一輪時打錯的名稱不會被指出
- Ruling: completion 的 token 依序驗證名稱、專案、pid、sessionId — 補出來的字都要解析得回去 — 代價：少數候選顯示成很長的 UUID
- Ruling: `exempt` 不改被擋住或已經 compact 完的 session — 豁免只對這一輪還在等的 session 有用，被擋住的要用 `unhold` — 代價：多一段要維護的訊息
- Ruling: status 用白話 (`to compact`、`/compact sent`、摘要寫出「帳號切換」) — 讓使用者從終端機決定要 exempt 還是 unhold (story 20) — 代價：C7 與測試要用同一套用語
- Ruling: `skipped` 的原因在印的時候從 pane 推算，登記板格式不變 — 原因不在登記板上，加進去會改到 C2 到 C5 共用的格式 — 代價：使用者已經清掉的草稿只顯示 `skipped`
- Ruling: 超過逾時的 `compacting` 當成沒有記錄 — 點名仍要等它時 `to compact` 比 `-` 準確 — 代價：無
- Ruling: `exempt` 判斷已經 compact 完時讀登記板不拿鎖 — 讀到印出之間只有幾毫秒，而且這一輪 compact 完的 session 在下一輪開始時仍被擋住 — 代價：剛好在那幾毫秒內換了一輪時，要再下一次 exempt
- Ruling: completion 掃兩次 session 紀錄 (`__round_waiting` 的點名與 token 的一次) — 共用點名的那一次要改 C2 的 `__round_waiting` 介面 — 代價：每次按 TAB 多掃一次
- Ruling: skill 的回覆不知道有沒有進行中的一輪 — hook 要多一個 `additionalContext` 的輸出管道才能告訴它 — 代價：回覆要加一句「沒有進行中的一輪時沒有影響」

### 沒有修的 Minor

- CLI 的 `exempt` 在檢查與記錄之間登記板消失時仍印成功 (這一輪已經結束，「不會被等」仍然成立)
- 狀態鎖失敗時 skill 的豁免記錄會遺失
- 沒有測試列涵蓋強制流程與 skill 同時發生 (強制流程的 gate 可能擋住豁免的 prompt，登記板最後是 `compacted` 或 `exempt`，都不會被等)
- `exempt-skill-ends-wait` 依賴時序 (沿用 `gate_bg` 的做法)
- status 點名兩次 (`__round_waiting` 與表格)，兩者之間可能短暫不一致
- 沒有測試列涵蓋「名單人數比表格列數多」(已經不在的 session 的 `compacting`) 與只有切換失敗帳號的登記板
- tty 下套 `column` 的路徑沒有測試
- `__sc_round_load`/`__sc_round_value` 依賴呼叫端宣告的 `RB_*` 與 `sc_waiting`
- zsh 的測試 stub 了 `_describe`，沒有跑真正的 compsys
- 沒有測試列涵蓋沒有 `compdef` 的分支，以及 `__complete` 遇到有空白的使用者名稱
- 沒有測試列涵蓋四種 token 都有歧義而不列的情況
- status 對每個 `skipped` 的 screen session 檢查輸入框，最多各等 1 秒

### 誤報

無
