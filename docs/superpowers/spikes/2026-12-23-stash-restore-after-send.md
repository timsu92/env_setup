# Spike：暫存草稿在哪些送出之後會回到輸入框

- **Claude Code 版本**：2.1.353 (e2e 腳本的預設版，image `smart-compact-e2e:2.1.353`) 與 2.1.357 (這台機器目前的版本，把 binary 唯讀掛進同一個 image)
- **環境**：Docker、`--network none`、假的 Messages API (repo 的 `mock.py` 複製版)、tmux 100x30 加上 tmux role 的 `tmux.conf`。沒有安裝 smart compact 的 hook，只有記錄事件的測試 hook (`PostCompact` 那題讓它等 10 秒)。沒有用到任何真的帳號或 cswap，worktree 沒有被修改
- **名詞**：STASH 是按 Ctrl+S 暫存的草稿，「提示」是框右上方的 `draft stashed` / `draft restored`

## 問題與結論

| # | 問題 | 結論 |
|---|---|---|
| 1 | 暫存位有一般文字時送出各種 slash command，草稿回不回來 | **全部會回來**，兩個版本各 3/3。帶參數的 `/config` (改值、值沒變、不存在的 key)、`/context`、`/model sonnet`、`/clear`、自訂指令、不存在的指令、`/compact` 都在 Enter 後 0.02 到 0.1 秒回來 (`/context` 約 1.1 秒)；開對話框的 `/config`、`/cost`、`/status`、`/help`、`/model` 在對話框關掉後 0.02 到 0.08 秒回來。提示變成 `draft restored` (忙著時框上顯示的是指令結果)。**沒有重現使用者看到的 `/config autoCompact=true` 不回來** |
| 2 | 沒回來的情況：提示還在嗎、之後送文字或 Ctrl+S 叫得回來嗎 | 沒有任何 slash command 讓草稿留在暫存位。唯一留住的情況是第 4 題 (compact 中打了字)：提示仍是 `draft stashed`；把打的字送出，草稿在那次 Enter 後約 0.02 秒回來；清空框再按 Ctrl+S 也叫得回來 |
| 3 | 閒著時 `/compact`，`PostCompact` hook 等 10 秒 | **hook 結束後才回來**：Enter 後 10.06 到 10.08 秒 (hook 結束在 10.05)。沒有 hook 等待時是 compact 完就回來 (compact 被壓住 6 秒時在 6.05 到 6.08 秒) |
| 4 | compact 進行中在框裡打字 | **草稿留在暫存位**，框裡只有打的字，沒有疊在一起，提示仍是 `draft stashed`。在 compact request 進行中或 `PostCompact` hook 等待中打字都一樣。例外是 compact 中先在空框按 Ctrl+S：草稿立刻回到框裡，之後打的字接在草稿後面 |

附帶一點：忙著時送出的 `/compact` (排進佇列) 與閒著時不同，草稿在 Enter 當下就回來。

## 還沒排除的條件

使用者的現象沒有重現，下面這些跟使用者的實際環境不同，沒有測到：

- 真的訂閱帳號 (測試用假 API key，而且關掉了非必要流量，所以伺服器端開關可能不同)
- 使用者自己的 hook、statusline、plugin、skill
- tmux 以外的終端機按鍵行為、100x30 以外的視窗大小

本次唯一找到「送出後草稿留在暫存位」的機制是：要放回草稿的那一刻，框裡已經有字。

## 方法

- 每個情境一個容器，每次重複都重開一個新的 Claude Code。流程：打 `STASH saved draft`、Ctrl+S、打指令、等 0.7 秒、Enter，之後每約 10 ms 讀一次畫面，只記錄框或提示有變化的時刻
- 對話框類：Enter 後 3 秒按 Esc (`/config` 要按兩次，相隔 2 秒)，`/model` 另測按 Enter 確認
- 忙著的情境：先送一則讓假 API 延遲 8 秒回答的 prompt，再暫存與送指令
- 腳本在同名目錄 `2026-12-23-stash-restore-after-send/`：`drive.py` (打字、按鍵、每約 10 ms 讀畫面並記下變化)、`setup.sh` (容器裡的 Claude Code、假 API 與記錄事件的 hook)、`run.sh` (每個情境一個容器)、`cases.txt` (情境清單)、`summ.py` (把每次的時間軸整理成下面的表)。每次的完整時間軸當時只留在本機，沒有收進 repo
- 重跑：`bash docs/superpowers/spikes/2026-12-23-stash-restore-after-send/run.sh <版本> [情境名...]`，結果寫進那個目錄的 `out-<版本>/`，需要先建好 e2e 的 image `smart-compact-e2e:2.1.353`

## 2.1.357 另外測的變化 (都沒有讓草稿留住)

fullscreen 畫面模式 (使用者的設定)、用 Up 叫出歷史指令、Tab 補全、貼上指令、打完立刻 Enter、先有兩輪對話、中文草稿、長草稿、兩行草稿、同一個 session 做兩輪。全部 `/config autoCompact=true` 3/3 回來；fullscreen 下的對話框、`/clear`、自訂指令、忙著時 `/config` 與慢 hook 的 `/compact` 結果跟一般模式相同，compact 中打字一樣留住 (0/3 回來)。

## 每次的原始紀錄摘要

欄位：情境、指令、框裡自動出現 STASH 的次數、每次在 Enter 後第幾秒出現 (`-` 是沒有自己回來)。`compact_type_restash` 的回來是因為按了 Ctrl+S。


### 2.1.353

| 情境 | 指令 | 回來 | 秒數 |
|---|---|---|---|
| cfg_args_on | cmd:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.04 |
| cfg_args_same | cmd:/config autoCompact=false | 3/3 | 0.03, 0.03, 0.03 |
| cfg_args_other | cmd:/config verbose=true | 3/3 | 0.03, 0.03, 0.03 |
| cfg_args_bad | cmd:/config nosuchkey=1 | 3/3 | 0.04, 0.03, 0.03 |
| cfg_dialog_esc | dialog_esc:/config | 3/3 | 5.09(+0.07 after close key), 5.10(+0.07 after close key), 5.09(+0.07 after close key) |
| cfg_dialog_toggle | dialog_toggle:/config | 3/3 | 5.40(+0.07 after close key), 5.40(+0.08 after close key), 5.38(+0.07 after close key) |
| cost | dialog_esc:/cost | 3/3 | 3.07(+0.07 after close key), 3.08(+0.07 after close key), 3.09(+0.07 after close key) |
| status | dialog_esc:/status | 3/3 | 3.08(+0.07 after close key), 3.07(+0.06 after close key), 3.07(+0.06 after close key) |
| context | cmd:/context | 3/3 | 1.10, 1.14, 1.14 |
| help | dialog_esc:/help | 3/3 | 3.07(+0.06 after close key), 3.08(+0.07 after close key), 3.08(+0.07 after close key) |
| model_esc | dialog_esc:/model | 3/3 | 3.08(+0.07 after close key), 3.08(+0.06 after close key), 3.08(+0.06 after close key) |
| model_enter | dialog_enter:/model | 3/3 | 3.03(+0.02 after close key), 3.04(+0.03 after close key), 3.04(+0.03 after close key) |
| model_arg | cmd:/model sonnet | 3/3 | 0.04, 0.04, 0.04 |
| clear | clear:/clear | 3/3 | 0.02, 0.02, 0.02 |
| custom | cmd:/myping | 3/3 | 0.08, 0.08, 0.09 |
| unknown | cmd:/nosuchcommand | 3/3 | 0.03, 0.02, 0.02 |
| compact | compact:/compact | 3/3 | 0.06, 0.08, 0.06 |
| compact_slow | compact_slow:/compact | 3/3 | 10.07, 10.06, 10.07 |
| compact_type | compact_type:/compact | 0/3 | -, -, - |
| compact_type_early | compact_type_early:/compact | 0/3 | -, -, - |
| compact_type_restash | compact_type_restash:/compact | 3/3 | 2.02, 2.02, 2.03 |
| compact_slowtype | compact_slowtype:/compact | 0/3 | -, -, - |
| busy_cfg_args | busy:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |
| busy_cfg_dialog | busy_dialog:/config | 3/3 | 5.09(+0.07 after close key), 5.09(+0.06 after close key), 5.09(+0.06 after close key) |
| busy_cost | busy_dialog:/cost | 3/3 | 3.07(+0.06 after close key), 3.07(+0.06 after close key), 3.07(+0.06 after close key) |
| busy_model | busy_dialog:/model | 3/3 | 3.07(+0.06 after close key), 3.08(+0.07 after close key), 3.07(+0.07 after close key) |
| busy_custom | busy:/myping | 3/3 | 0.02, 0.02, 0.02 |
| busy_compact | busy:/compact | 3/3 | 0.02, 0.02, 0.02 |
| busy_text | busy:plain queued text | 3/3 | 0.03, 0.03, 0.03 |
| compact_held | compact_held:/compact | 3/3 | 6.05, 6.07, 6.07 |
| compact_type_send | compact_type_send:/compact | 3/3 | 8.03, 8.03, 8.04 |

### 2.1.357

| 情境 | 指令 | 回來 | 秒數 |
|---|---|---|---|
| cfg_args_on | cmd:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |
| cfg_args_same | cmd:/config autoCompact=false | 3/3 | 0.03, 0.03, 0.03 |
| cfg_args_other | cmd:/config verbose=true | 3/3 | 0.04, 0.04, 0.03 |
| cfg_args_bad | cmd:/config nosuchkey=1 | 3/3 | 0.03, 0.03, 0.03 |
| cfg_dialog_esc | dialog_esc:/config | 3/3 | 5.09(+0.07 after close key), 5.09(+0.07 after close key), 5.08(+0.06 after close key) |
| cfg_dialog_toggle | dialog_toggle:/config | 3/3 | 5.39(+0.07 after close key), 5.39(+0.07 after close key), 5.40(+0.07 after close key) |
| cost | dialog_esc:/cost | 3/3 | 3.07(+0.06 after close key), 3.08(+0.07 after close key), 3.08(+0.07 after close key) |
| status | dialog_esc:/status | 3/3 | 3.07(+0.06 after close key), 3.09(+0.08 after close key), 3.08(+0.07 after close key) |
| context | cmd:/context | 3/3 | 1.15, 1.13, 1.15 |
| help | dialog_esc:/help | 3/3 | 3.07(+0.06 after close key), 3.07(+0.07 after close key), 3.08(+0.07 after close key) |
| model_esc | dialog_esc:/model | 3/3 | 3.08(+0.07 after close key), 3.08(+0.08 after close key), 3.07(+0.06 after close key) |
| model_enter | dialog_enter:/model | 3/3 | 3.03(+0.02 after close key), 3.04(+0.03 after close key), 3.03(+0.03 after close key) |
| model_arg | cmd:/model sonnet | 3/3 | 0.05, 0.04, 0.03 |
| clear | clear:/clear | 3/3 | 0.02, 0.02, 0.03 |
| custom | cmd:/myping | 3/3 | 0.08, 0.07, 0.09 |
| unknown | cmd:/nosuchcommand | 3/3 | 0.03, 0.02, 0.03 |
| compact | compact:/compact | 3/3 | 0.07, 0.07, 0.07 |
| compact_slow | compact_slow:/compact | 3/3 | 10.08, 10.07, 10.06 |
| compact_type | compact_type:/compact | 0/3 | -, -, - |
| compact_type_early | compact_type_early:/compact | 0/3 | -, -, - |
| compact_type_restash | compact_type_restash:/compact | 3/3 | 2.02, 2.02, 2.02 |
| compact_slowtype | compact_slowtype:/compact | 0/3 | -, -, - |
| busy_cfg_args | busy:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |
| busy_cfg_dialog | busy_dialog:/config | 3/3 | 5.10(+0.08 after close key), 5.08(+0.06 after close key), 5.08(+0.06 after close key) |
| busy_cost | busy_dialog:/cost | 3/3 | 3.07(+0.06 after close key), 3.07(+0.06 after close key), 3.07(+0.06 after close key) |
| busy_model | busy_dialog:/model | 3/3 | 3.08(+0.07 after close key), 3.07(+0.06 after close key), 3.07(+0.06 after close key) |
| busy_custom | busy:/myping | 3/3 | 0.02, 0.02, 0.02 |
| busy_compact | busy:/compact | 3/3 | 0.02, 0.02, 0.02 |
| busy_text | busy:plain queued text | 3/3 | 0.03, 0.03, 0.03 |
| compact_held | compact_held:/compact | 3/3 | 6.07, 6.08, 6.08 |
| compact_type_send | compact_type_send:/compact | 3/3 | 8.03, 8.04, 8.03 |
| cfg_fullscreen | cmd@fullscreen:/config autoCompact=true | 3/3 | 0.03, 0.04, 0.03 |
| cfg_history | cmd@history:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |
| cfg_tab | cmd@tab:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |
| cfg_paste | cmd@paste:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |
| cfg_fast | cmd@fast:/config autoCompact=true | 3/3 | 0.04, 0.03, 0.03 |
| cfg_afterturn | cmd@afterturn:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |
| cfg_cjk | cmd@cjk:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.04 |
| cfg_long | cmd@long:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |
| cfg_multi | cmd@multi:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |
| cfg_twice | cmd@twice:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |
| fs_history | cmd@fullscreen+history:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |
| fs_cfg_dialog | dialog_esc@fullscreen:/config | 3/3 | 5.09(+0.06 after close key), 5.09(+0.07 after close key), 5.10(+0.08 after close key) |
| fs_cost | dialog_esc@fullscreen:/cost | 3/3 | 3.07(+0.06 after close key), 3.07(+0.06 after close key), 3.08(+0.06 after close key) |
| fs_model | dialog_esc@fullscreen:/model | 3/3 | 3.08(+0.07 after close key), 3.07(+0.06 after close key), 3.09(+0.08 after close key) |
| fs_clear | clear@fullscreen:/clear | 3/3 | 0.02, 0.02, 0.02 |
| fs_custom | cmd@fullscreen:/myping | 3/3 | 0.11, 0.08, 0.08 |
| fs_compact_slow | compact_slow@fullscreen:/compact | 3/3 | 10.07, 10.07, 10.06 |
| fs_compact_type | compact_type@fullscreen:/compact | 0/3 | -, -, - |
| fs_busy_cfg | busy@fullscreen:/config autoCompact=true | 3/3 | 0.03, 0.03, 0.03 |

## 代表性時間軸 (2.1.353)

閒著時 `/compact`，`PostCompact` hook 等 10 秒：

```
    +0.00 MARK Enter /compact
    +0.02 box=[] note=[draft stashed] busy
   +10.07 box=[STASH saved draft] note=[draft restored]
   +12.57 MARK settled: box=[STASH saved draft] note=[draft restored]
  event   +0.01 PreCompact manual
  event   +0.04 SessionStart compact
  event   +0.04 PostCompact manual
  event  +10.05 PostCompactEnd 
  model prompts: ["hello there", "<compact request>"]
```

compact 進行中打字，之後清空框再按 Ctrl+S：

```
    +0.00 MARK Enter /compact
    +0.02 box=[] note=[draft stashed] busy
    +0.03 box=[] note=[draft stashed] compacting,busy
    +2.00 MARK type TYPED
    +2.02 box=[TYPED] note=[draft stashed] compacting
    +6.04 box=[TYPED] note=[draft stashed]
    +8.55 MARK settled: box=[TYPED] note=[draft stashed]
    +8.55 MARK clear box, C-s on empty box
    +9.16 box=[] note=[ctrl+y to paste deleted text · draft stashed]
    +9.68 box=[STASH saved draft] note=[ctrl+y to paste deleted text]
  event   +0.02 PreCompact manual
  event   +6.04 SessionStart compact
  event   +6.05 PostCompact manual
  model prompts: ["hello there", "<compact request>"]
```

compact 中打字，compact 完把打的字送出：

```
    +0.00 MARK Enter /compact
    +0.03 box=[] note=[draft stashed] busy
    +0.04 box=[] note=[draft stashed] compacting,busy
    +2.00 MARK type TYPED
    +2.02 box=[TYPED] note=[draft stashed] compacting
    +6.03 box=[TYPED] note=[draft stashed]
    +8.01 MARK Enter TYPED
    +8.03 box=[STASH saved draft] note=[draft restored]
   +10.53 MARK settled: box=[STASH saved draft] note=[draft restored]
  event   +0.01 PreCompact manual
  event   +6.03 SessionStart compact
  event   +6.04 PostCompact manual
  event   +8.02 UserPromptSubmit TYPED
  event   +8.06 Stop 
  model prompts: ["hello there", "<compact request>", "TYPED"]
```
