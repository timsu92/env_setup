# F9：用 GitHub Actions 跑 claude_code 現有的所有測試

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** PR (任何 base branch) 與 push 到 `main` 動到 `claude_code` role 或 `tests/` 時，GitHub Actions 自動跑四類測試：hook 全套 `tests/run`、smart compact e2e、`codex-config.sh`、真 tmux 啟動器測試，每類一個 job。

**Architecture:** 一個 workflow 檔 `.github/workflows/claude-code-tests.yml`，四個互不相依的 job，都在 `ubuntu-24.04` (public repo 免費的 4 vCPU runner) 上跑。`tests/run` 照本機的跑法在 `ubuntu:24.04` 容器裡以非特權使用者加 `umask 022` 執行。另外三類的腳本本來就自己開容器 (e2e 與啟動器測試以 image 裡的非特權使用者 `tim`、`--network none` 跑，codex-config 在容器裡建 `tim`)，job 直接呼叫腳本。Claude Code 的版本在 job 開頭從官方 installer 讀 `latest` 的那個網址解出來，用 `--cc-version` 傳給腳本，腳本與 Dockerfile 不改。

**Tech Stack:** GitHub Actions、Docker、bash

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md
**Ticket:** #139
**Base:** 8ee0cd1

## Acceptance criteria (ticket 原文)

- [ ] 上面四類測試在 Actions 上都會跑，每類各自是一個看得出名字的 job 或 step
- [ ] 故意弄壞一個測試列時 workflow 失敗 (在 PR 上實測一次再還原)
- [ ] 只改了 `claude_code` role 與 `tests/` 以外的檔案時 workflow 不跑
- [ ] CLAUDE.md 的測試說明更新

## Global Constraints

- 只用對 public repo 免費的 GitHub-hosted runner，不用 larger runner
- 不用任何真的帳號或憑證：e2e 與啟動器測試照舊用假 Messages API、假 cswap、`--network none`
- 本機不跑測試，驗證全在 GitHub Actions 上做
- 測試腳本不改 (除非 CI 上紅了而原因在腳本)

## 決策

- Ruling: Claude Code 版本在 job 裡用 `curl https://downloads.claude.ai/claude-code-releases/latest` 取得，檢查是 `x.y.z` 格式後以 `--cc-version` 傳入 — 官方 installer 自己也是讀這個網址決定 `latest`，而 Dockerfile 會檢查 `claude --version` 含有指定的版本字串，直接傳 `latest` 會讓這個檢查失敗；腳本不改，本機預設的 2.1.353 照舊 — 錯了的代價：那個網址改掉時 job 在第一步就紅，訊息指出取不到版本
- Ruling: 使用者決定 CI 用最新版、不固定，所以程式沒改時 CI 也可能因為 Claude Code 改版變紅 — 用來及早發現框的樣子之類的上游變化 — 錯了的代價：偶爾要看 log 判斷是上游改了還是程式壞了，job 的第一行會印出版本
- Ruling: 每類測試一個 job、彼此平行，不共用 image — 各自在新的 runner 上跑，一類失敗不影響其他類的結果，名字直接看得出哪一類紅；e2e 與啟動器測試各自 build 一次 smart-compact-e2e image，多花幾分鐘下載 Claude Code — 錯了的代價：多用幾分鐘 runner 時間 (public repo 免費)
- Ruling: 平行度用 `-j "$(nproc)"` — hook 全套與 e2e 的預設是 min(8, CPU 數)，在 4 vCPU runner 上本來就是 4，但啟動器測試預設 3，明寫出來讓三者都照 runner 的 CPU 數 — 錯了的代價：runner 換成更多 CPU 時平行度跟著變大，超過 8 的話測試的時序可能比本機緊
- Ruling: 觸發的 paths 是 `ansible/roles/claude_code/**`、`tests/**` 和這個 workflow 檔本身 — ticket 指定的範圍；workflow 檔自己改了也要跑才驗得到改動 — 錯了的代價：只改了 `pyproject.toml`/`uv.lock` (codex-config 用到 ansible) 時不跑，要等下一次動到 role 才發現
- Ruling: `codex-config.sh` 需要 host 上的 `uv`，用官方安裝腳本裝進 runner — 腳本把 host 的 uv binary 掛進容器，用 action 裝也一樣，安裝腳本少一個第三方 action 的版本要追 — 錯了的代價：無
- Ruling: 每個 job 設 `timeout-minutes` — 卡住的測試 (例如 tmux 等不到畫面) 不會占著 runner 到預設的 6 小時 — 錯了的代價：設太短時正常的跑法被砍掉，要調大
- Ruling: 「只改別處時不跑」用 paths 設定說明，不在這個 PR 上推只動別處的 commit 來實測 — `pull_request` 的 paths 拿整個 PR 跟 base 的差異比，這個 PR 已經動到 workflow 檔，之後推什麼都會觸發，實測證明不了；`push` 到 `main` 才是只看那次 push 的 commit — 錯了的代價：無，paths 的語意是 GitHub 文件寫明的
- Ruling: 同一個 PR 新的 push 取消舊的 run (`concurrency` + `cancel-in-progress`) — 舊 commit 的結果沒人看 — 錯了的代價：無

## Tasks

- [x] Task 1：寫 `.github/workflows/claude-code-tests.yml`，本機只做 YAML 解析檢查。commit `ci: run the claude_code tests on GitHub Actions (#139)`
- [x] Task 2：CLAUDE.md〈Commands〉的「There is no CI」改成說明 workflow 跑哪些測試、什麼時候跑。commit `docs: describe the claude_code CI workflow (#139)`
- [x] Task 3：push，對 `feat/130-send-draft-tmux` 開 draft PR，四個 job 都綠；紅了看 log 修
- [x] Task 4：一個 commit 故意弄壞 `tests/` 裡的一列，push，確認 workflow 失敗；revert，push，確認回到綠
- [x] Task 5：「只改別處時不跑」以 workflow 的 paths 設定說明，不在 PR 上實測 (見下一條 Ruling)

## Review Focus

- **paths 設定**：PR 與 push 兩個觸發都要有同一組 paths，否則其中一邊會在無關的改動上跑
- **`tests/run` 的跑法與本機相同**：非特權使用者、`umask 022`、`su` 讀到 `LANG=C.UTF-8` (#105)，checkout 不是 worktree 所以不需要 `safe.directory`，但 `common-helpers.sh` 需要 git
- **Claude Code 版本的取得**：取不到或格式不對時 job 要失敗，不能以空字串 build image
