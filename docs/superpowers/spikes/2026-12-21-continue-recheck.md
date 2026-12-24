# Spike：在 2.1.353 重新確認送「繼續」的前提

- **為什麼重測**：spec F〈送「繼續」〉的前提是「agent 忙著時兩個 `UserPromptSubmit` hook 同時跑，兩次 Enter 只隔幾毫秒時『繼續』8 次有 3 次搶到記號」(`2026-12-19-send-draft-continue.md`，2.1.351)。F3 (#133) 的 e2e 實測到「一個 `UserPromptSubmit` hook 還在跑時，Claude Code 不執行別則 prompt 的 hook」(2.1.346)，兩者看起來有出入，所以 F5 開工前在 2.1.353 重測
- **Claude Code 版本**：2.1.353 (image `smart-compact-e2e:2.1.353`)，Docker、`--network none`，F5 的 worktree 唯讀掛載，tmux 100x30 (沒有載入 tmux role 的 tmux.conf，跟 12-19 的 spike 一樣)，假的 Messages API，沒有用到任何真的帳號、憑證或 cswap
- **腳本**：`/tmp/claude-1000/s/601234057246/scratchpad/f5/probe/`，從 12-19 spike 的 `cont/` 複製過來 (原檔沒動)，只加了兩樣：
  - `pc-hold.sh`：註冊在 `PostCompact` 的測試 hook，`$E/pc-hold` 存在時一直等到 `$E/pc-go` 出現 (最多 30 秒)
  - `place.sh`：`holdU` (某一則 prompt 的 `UserPromptSubmit` hook 等 6 秒，期間送出 DRAFT)、`holdP` (`PostCompact` hook 等住，期間送出 DRAFT)
- **證據**：`/tmp/claude-1000/s/601234057246/scratchpad/f5/` 底下的 `race1.out` `race2.out` `race3.out` `flows.out`，以及 `evidence/` (容器的 `~/e2e`：`ups/` 每次 hook 呼叫的輸入、分類、時間與回應，`cases/*.report` 每個情境的時間軸，`requests.log`，`events.log`，`debug.txt`)
- **名詞**：同 12-19 的 spike。DRAFT 是輸入框草稿，STASH 是暫存草稿，CONT 是代替「繼續」的字。測試 hook 把記號之後第一則不是 handback 的 prompt 當成 DRAFT

## 總表

| # | 問題 | 結論 |
|---|---|---|
| 1 | 閒著時兩次 Enter 只隔幾毫秒，hook 怎麼跑 | **依序**。第二則的 hook 在第一則回應之後才開始，5/5 正確 (`ri1`..`ri5`) |
| 2 | 忙著時兩次 Enter 只隔幾毫秒，hook 怎麼跑 | **同時**。兩個 hook 開始時間只差 1 到 7 ms，**16 次有 4 次「繼續」先拿走記號** (`rd8` `rd10` `rd14` `rd15`)，DRAFT 被送給 model、「繼續」被擋回框裡。spec 的前提在 2.1.353 成立 |
| 3 | 忙著時控制端等記號被拿走才打「繼續」 | 8/8 正確 (`rw1`..`rw8`)，記號在 Enter 後約 15 到 20 ms 被拿走 |
| 4 | F3 的「一個 UPS hook 在跑時別則的 hook 不開始」 | **只在閒著時成立**，跟第 1 條是同一件事。閒著時 HOLDER 的 hook 在跑，DRAFT 的 hook 等它結束才開始 (`u1`)。忙著時 DRAFT 的 hook 在 Enter 時就開始 (`u2`)。所以兩個結果不衝突，F3 測到的是閒著的情況 |
| 5 | `PostCompact` hook 在跑時送出 DRAFT | **DRAFT 的 hook 等 `PostCompact` 結束才開始** (`p1`)。控制端不能在 `PostCompact` hook 裡送，要交給 hook 結束後的背景程序 |
| 6 | spec 的流程本身 | 閒著、忙著、接在真的 `/compact` 之後都照 12-19 的結果運作 (`c0si` `c1sip` `k0si`)。忙著時「繼續」被擋下，框一直是「繼續」，照舊會被 Ctrl+S 存進暫存位、蓋掉 STASH (`f1b`)，所以 spec 的「框還是『繼續』就不按 Ctrl+S」仍然必要 |

**結論**：spec〈送「繼續」〉的前提與做法在 2.1.353 都成立，照寫可行。唯一要注意的是控制端的位置 (第 5 條)：「繼續」目前由 `PostCompact` 送，送出輸入框草稿的流程要在 `PostCompact` 結束後的背景程序裡跑。這跟 F3 對 `UserPromptSubmit` 啟動的流程的做法一樣，不改 spec 的步驟。

## 1、2、3：兩次 Enter 只隔幾毫秒

`race`：框裡打 `DRAFT-<label> x`，寫記號，接著用三個 `tmux send-keys` 連續送 Enter、`CONT-<label>`、Enter，hook 1.5 秒後 release。忙著是 agent 正在跑 `sleep 5` 的 Bash。

| 情境 | 狀態 | 控制端 | 結果 |
|---|---|---|---|
| `ri1`..`ri5` | 閒著 | 不等 | 5/5 正確。CONT 的 hook 在 DRAFT 的 hook 開始後約 1.54 秒 (release 之後) 才開始 |
| `rd1`..`rd16` | 忙著 | 不等 | **4/16 錯誤**。兩個 hook 開始時間只差 1 到 7 ms |
| `rw1`..`rw8` | 忙著 | 等記號檔消失才打 CONT | 8/8 正確。CONT 的 hook 比 DRAFT 晚 20 到 27 ms 開始 |

錯誤的一次 (`race1.out`)：

```
  rd8 #046 ts 6447.235455 class draft answer block prompt="CONT-rd8"
  rd8 #047 ts 6447.237863 class other answer pass prompt="DRAFT-rd8 x"
  rd8 requests with DRAFT-rd8: 1  CONT: 0  box=[CONT-rd8]
```

## 4：一個 `UserPromptSubmit` hook 在跑時送出 DRAFT

`holdU`：送出 `HOLDER-<label>`，測試 hook 讓它的 `UserPromptSubmit` 等 6 秒再放行。期間打 DRAFT、寫記號、按 Enter，看 DRAFT 的 hook 什麼時候開始。時間是送出 HOLDER 之後幾秒。

```
== u1 idle: holder hook +0.32 .. +5.77; draft Enter +1.62; marker gone +5.86; draft hook start +5.83
== u2 busy: holder hook +0.32 .. +6.13; draft Enter +1.62; marker gone +1.68; draft hook start +1.64
```

- **閒著 (`u1`)**：HOLDER 是開啟新回合的 prompt，它的 hook 在跑時 DRAFT 排在佇列裡，hook 在 HOLDER 的 hook 結束後 60 ms 才開始。這就是 F3 測到的情況 (handback 的 hook 當控制端)
- **忙著 (`u2`)**：HOLDER 是回合中送出的訊息，它的 hook 在跑時 DRAFT 的 hook 在 Enter 後 20 ms 就開始，兩個同時在跑
- 兩次 DRAFT 都被擋下、回到框裡，沒有送給 model

## 5：`PostCompact` hook 在跑時送出 DRAFT

`holdP`：`/compact`，`PostCompact` 的測試 hook 等住。期間打 DRAFT、寫記號、按 Enter，3 秒後讓 `PostCompact` 結束。

```
== p1: PostCompact hook +1.35 .. +8.45; draft Enter +2.35; marker gone never-in-3s; draft hook start +8.47
```

- DRAFT 的 hook 在 `PostCompact` hook 結束後 20 ms 才開始，`PostCompact` 在跑的 6 秒裡記號都沒有被拿走
- 所以控制端如果在 `PostCompact` hook 裡等記號被拿走，會等到自己的逾時，DRAFT 在那之後才被 hook 認出來。最後仍然被擋下 (框是 `DRAFT-p1 x`，request 裡沒有它)，但「繼續」送不出去

## 6：spec 的流程本身 (`cflow`，同 12-19 的 spike)

| 情境 | 狀態 | 框 | 暫存位 | 送給 model |
|---|---|---|---|---|
| `c0si` | 閒著 | `DRAFT-c0si single line` | STASH | 只有 CONT |
| `c1sip` | 忙著 | `DRAFT-c1sip single line` | STASH | 只有 CONT |
| `k0si` | 接在真的 `/compact` 流程之後 | `DRAFT-k0si single line` | STASH | 只有 CONT |
| `f1b` | 忙著，測試 hook 誤擋 CONT | `DRAFT-f1b single line` | **`continue please CONT-f1b` (STASH 被蓋掉)** | 無 |

`f1b` 的時間軸：CONT 的 Enter 之後框一直是 `continue please CONT-f1b`，測試用的控制端看到框裡有東西就按 Ctrl+S，於是 CONT 被存進暫存位。spec 第 6 步改成「框還是『繼續』就不按」之後就不會發生，F3 的 `__send_draft` 已經這樣做 (第 6 步等「框不再是 `<text>`」，被擋時一直不成立，照暫停處理)。

## 7：暫存位空著時用 Ctrl+S，回合進行中送出「繼續」，草稿什麼時候回來 (#135 review I1 補測)

`bstash` (`probe/bstash.sh`)：框裡打 `DRAFT-<label> x`，Ctrl+S (暫存位本來是空的)，確認框空、暫存提示出現，打 `CONT-<label>` 按 Enter，之後每 0.05 秒看一次框。忙著是 agent 正在跑 `sleep 8` 的 Bash，測試 hook 對 CONT 立刻放行。

```
== b1 busy: after C-s box=[] hint=1
  +0.02 [CONT-b1] hint=1
  +0.09 [DRAFT-b1 x] hint=0
== b2 busy: after C-s box=[] hint=1
  +0.01 [CONT-b2] hint=1
  +0.09 [DRAFT-b2 x] hint=0
== i1 idle: after C-s box=[] hint=1
  +0.02 [CONT-i1] hint=0
  +0.10 [DRAFT-i1 x] hint=0
```

- **回合進行中**：CONT 的 hook 放行、排進佇列時，草稿在 Enter 後約 0.09 秒回到框裡，暫存提示消失。CONT 之後跟工具結果一起交給正在跑的回合 (`The user sent a new message while you were working: CONT-b1`)
- **閒著**：一樣在約 0.1 秒回來
- 所以「被接受的送出把暫存草稿叫回框裡」在回合進行中也成立，時間點是 prompt 的 hook 放行之後。測試用的框模型 (`tests/lib/cc-box.sh`) 原本寫「忙著時暫存不回來」，照這個結果改成 hook 放行時叫回 (被 hook 擋下的一樣不叫回，同 `f1b`)

## 8：「繼續」的 hook 慢的時候，框長什麼樣、hook 是不是 claude 的子程序、放行會不會清框 (#135 re-review N1 補測)

腳本 `probe/ptree.sh`、`probe/pclear.sh`、`probe/phook.sh`、`probe/pplug.sh`、`probe/pinst.sh`。暫存位空著時 Ctrl+S 暫存 `DRAFT-<label> x`，送出 `CONT-<label>`，測試 hook 讓 CONT 的 `UserPromptSubmit` 等 4 秒。

- **框**：回合進行中，Enter 之後框是 `Press up to edit queued messages` 加暫存提示 (也就是空框)，一直到 hook 放行，草稿才回來 (`t1`：+1.02 空框，+3.77 草稿)。閒著時草稿在送出當下就回來，不等 hook (`t2`：+1.03 已經是草稿)。所以 hook 慢時框不會停在「繼續」，而是停在「框空、提示還在」
- **程序樹**：hook 是 claude 的子程序 `/bin/sh -c /probe/cups-hook.sh`，Bash 工具是 `/bin/bash -c source …shell-snapshots…`，兩者用 `/bin/sh -c` 與 `/bin/bash -c` 分得開。`phook`：用 `__forced_hook_running` (claude 的 `/bin/sh -c` 子程序裡有沒有在 Enter 後 0.5 秒內開始、還沒結束的) 每 0.5 秒看一次，+0.0 到 +3.3 是 yes，+3.9 之後是 no，跟 hook 等 4 秒一致
- **放行會不會清框**：`pclear`：hook 等待中 (+2 秒) 手動按 Ctrl+S 把草稿叫回框裡。hook 放行 (`c1`) 時框沒有被清，草稿留著，暫存位是空的。hook 擋下 (`c2`) 時 CONT 接在草稿下面放回 (`DRAFT-c2 x|CONT-c2`)，草稿也沒有不見
- **hook 的指令列是設定原文**：`pplug` 用 `--plugin-dir` 載入一個 plugin (`hooks.json` 的指令是 `${CLAUDE_PLUGIN_ROOT}/slow.sh`)，再在專案的 `.claude/settings.local.json` 放 `"$HOME"/proj-hook.sh arg1`，送出 prompt 時 claude 的子程序是 `/bin/sh|-c|${CLAUDE_PLUGIN_ROOT}/slow.sh` 與 `/bin/sh|-c|"$HOME"/proj-hook.sh arg1`，都沒有展開。`pinst` 從本機 marketplace 安裝同一個 plugin (`claude plugin marketplace add`、`claude plugin install`，不需要網路)：`installed_plugins.json` 是 `{"version":2,"plugins":{"plg@localmkt":[{"installPath":"…/cache/localmkt/plg/0.0.1",…}]}}`，`settings.json` 的 `enabledPlugins` 是 `{"plg@localmkt":true}`，hook 的指令列一樣是 `/bin/sh|-c|${CLAUDE_PLUGIN_ROOT}/slow.sh`。用這份清單比對的 `__forced_hook_running` 在 hook 等待的 3 秒內是 running，之後是 none
- **`/bin/sh` 不會把單一指令 exec 掉** (#135 第 3、4 輪補測)：比對靠的是 `/bin/sh -c <指令>` 這個程序在 hook 跑完前一直留著。2.1.353 image (ubuntu:24.04) 的 `/bin/sh` 是 dash `0.5.12-6ubuntu5` (`/usr/bin/dash`)。在 container 裡背景跑下面四種形狀，0.5 秒後讀 `/proc/<pid>/cmdline` (`|` 是 NUL)：
  - `/bin/sh -c /tmp/x.sh`：`/bin/sh|-c|/tmp/x.sh`，子程序 `/bin/bash|/tmp/x.sh`
  - `/bin/sh -c "/tmp/x.sh arg1"`：`/bin/sh|-c|/tmp/x.sh arg1`，子程序 `/bin/bash|/tmp/x.sh|arg1`
  - `/bin/sh -c "sleep 2"`：`/bin/sh|-c|sleep 2`
  - `/bin/sh -c "sleep 2 # c"`：`/bin/sh|-c|sleep 2 # c`

  四種的 sh 程序都留著，cmdline 正好是 `/bin/sh`、`-c`、指令原文三個元素。真的 claude 底下 (`ptree`) 也一樣：`/bin/sh|-c|/probe/cups-hook.sh` 留著，它的子程序是 `/bin/bash|/probe/cups-hook.sh`。`/bin/sh` 是 bash 的系統會 exec 單一指令，那裡 hook 會被少算，結果是提早按 Ctrl+S，跟改成看 hook 之前的行為相同，不會掉草稿
- 所以 hook 慢過 2.5 秒時，原本的程式會在「框空、提示還在」時提早按 Ctrl+S。放行時不會因此掉草稿，但擋下時框會變成草稿加「繼續」。現在的程式等這些 hook 結束、框靜止 1 秒才判斷

## 對 F5 的影響

- spec〈送「繼續」〉不用改
- 「繼續」目前在 `PostCompact` 的步驟 8 送，送出輸入框草稿時要改成由 `PostCompact` 結束後的背景程序送 (第 5 條)。F3 已有同樣的背景程序 (Ctrl+S 暫存的草稿等它回來、由 `UserPromptSubmit` 啟動的流程)
- compact 剛結束時通常是閒著 (第 1、4 條，依序)，但背景 shell 的通知這類 handback 可能在這之前開了新回合，所以忙著的情況 (第 2 條) 仍然要靠「等記號被拿走才打『繼續』」。`__send_draft` 的第 5 步已經這樣做

## 沒做的

- 沒有載入 tmux role 的 tmux.conf (為了跟 12-19 的 spike 比較)。F3 已經在載入 tmux.conf 的 e2e 裡確認過同一套按鍵
- `SessionStart` (`source=compact`) 的 hook 在跑時的情況沒測，因為 smart compact 不從那裡送「繼續」
