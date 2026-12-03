# 在任務邊界先 compact，再切換帳號並繼續

涵蓋 GitHub issue #14 的後半(切換帳號前先 compact)。前面幾輪的脈絡：PR #17 讓 hook 成為唯一切換帳號的機制，並把門檻拆成 5 小時 97 與 7 天 99。PR #19 讓 statusline 閒置時顯示 cswap 的數字、執行中顯示 Claude Code 自己的數字。PR #21 加入 cswap 的 `lastGoodUsage` 當備援。PR #22 讓 hook 讀 statusline 寫下的 per-account 用量 hint。這一輪也順便修正 `turn_start` / `turn_stop` 放錯位置的問題(見「狀態的位置」)。

## 這份文件的讀法

先看「整體流程」，它按時間順序說明每個 hook 在什麼時候被呼叫、做什麼、為什麼要這樣做，並附上完整的狀態轉換表。接著「介入情境」說明使用者在各個階段做了什麼會發生什麼，「元件失效」說明某個元件壞掉的後果。其他章節是各個細節的規格。標註「(作者的決定)」的是我替你做的決定，標註「(使用者決定)」的是你已經定案的。

用詞：**待命**(`standby`)是預設的監看狀態，**準備停下**(`armed`)是已經請 agent 把當前 task 做完並停下。

## 問題

目前帳號用量到達門檻(5 小時 97、7 天 99)時，hook 會在 agent 手上正在做的事情中間直接切換帳號。對於由計畫驅動的長時間 session(superpowers 的 executing-plans 與 subagent-driven-development，也就是使用者的 problem-router 流程)，有兩個問題：

- 新帳號的 prompt cache 是冷的，下一輪要用全價重讀整段對話。如果切換之後才 compact，或切換剛好落在 compact 中間，compact 的用意就沒了
- 切換發生在門檻被撞到的那一刻，不是 agent 手上的工作可以安全接手的時間點

## 目的

用「每個已完成的 task 花掉多少用量」估算還能再做幾個 task 才會撞到門檻。剩下大約 3 個 task 時，讓 agent 把當前 task 做完並停下，在使用者沒有打字的情況下 compact，用一份適合「使用者不在場」的摘要指示，接著切換帳號並叫 agent 繼續。因為 compact 之後 cache 本來就是冷的，這時切換帳號不會多花任何 token。使用者在剩 6 個 task 時就會在 statusline 看到警告，可以接手或單次阻擋。

## 目標

- 在 task 邊界上，不花模型 token，機械地估算「還能再做幾個 task 才會撞到門檻」，並在預算剩下 3 個 task 以內時準備停下
- 只在 task 邊界請 agent 停下。只在確定 agent 是依要求自己停下、而且使用者在閒置視窗內沒有打字時，才送出 `/compact`
- compact 之後有意識地切換帳號(不是因為撞到門檻)，並在有可用帳號時才叫 agent 繼續，不浪費 token
- 使用者看得到目前的狀態，可以單次阻擋、把自動準備停下重新打開
- 使用者自己打的 `/compact` 永遠不受影響
- 不需要模型的事都交給 hook 與腳本。模型只用在暫停指示、摘要、繼續，以及使用者指令那一輪的簡短回覆

## 非目標

- 不改門檻(5 小時 97、7 天 99)、緩衝時間，也不改 `high-watermark-auto-pause.sh` 既有的閘門行為。閘門仍然是最後一道防線
- 不靠 Claude Code 內建的 auto compact 觸發這個流程，因為它只看 context 用量，不看 rate limit。內建的 auto compact 維持原樣，不會被關閉，也不改 `autoCompactWindow`，不動 `~/.claude.json`(閒置視窗維持 Claude Code 預設的 60 秒) *(使用者決定)*
- 不支援不在 tmux 或 GNU screen 裡的 session 送鍵。這種 session 只有 statusline 警告，而且連暫停都不會要求(見第 3 步)
- 不支援沒有計畫(ledger)的 session。這個機制只服務有 spec 或 plan、有清楚 task 段落的任務 *(使用者決定)*
- 不建立精確的用量模型。每個帳號用自己的紀錄算消耗，還沒有紀錄時才用方案倍率粗略換算(見「task 計數與預算」)，倍率只是起步用的估計
- 不使用 channels(Telegram、Discord)。用 fakechat 實測，從 channel 進來的訊息不會被當成 slash command 執行

## 反目標

- 在 agent 工作中、或使用者正在打字時送出 `/compact`。這比不 compact 更糟
- 請模型在每個 task 計算或記住用量
- 第二個「哪個帳號可用」的判斷來源，判斷只在 `hwap-helper.sh`

## 這份設計依賴的事實

在這個 repo 的 session 中實測，或讀自 Claude Code 官方文件(code.claude.com，2026-11-09)。標「未驗證」的列在最後的「待驗證」。

- hook 不能執行 slash command，也不能 compact。文件原文：「Command hooks communicate through stdout, stderr, and exit codes only. They can't trigger / commands or tool calls.」模型的 Skill tool 也不提供 `/compact`
- 從終端機外部送 `/compact <文字>` 可行：`tmux send-keys`(使用者自己試過的 `send-keys "/compact\r"` 一次送出)與 `screen -S <名稱> -X stuff`(文字與 `$'\r'` 分兩次送)，兩者都對執行中的 `claude` 測過，screen 在 detach 狀態下也可行
- 從 channel 進來的訊息會變成模型 context 裡的 `<channel>` 事件。用 fakechat 實測，`/compact` 不會被執行
- `Stop` 在主 agent 回應結束時觸發，使用者中斷時不觸發。實測：agent 用 `AskUserQuestion` 等使用者回答時，`Stop` **不會**觸發(那時觸發的是約 6 秒後的 `Notification` `permission_prompt`)。它的輸入含 `last_assistant_message`、`background_tasks`、`session_crons`、`stop_hook_active`。`background_tasks` 列出每一個進行中的工作，`type` 有 `shell`、`subagent`、`monitor`、`workflow`、`teammate`、`cloud session`、`MCP task`。`session_crons` 列出 session 層級排定的喚醒，來源是 `CronCreate`、`ScheduleWakeup` 與 `/loop`。文件說這兩個陣列用來分辨「session 結束了」與「session 暫停中、等背景工作叫醒」，只在 task registry 讀得到時存在，沒有工作時是空陣列
- `Notification` 的 `notification_type: idle_prompt` 代表「Claude 回應結束約 60 秒，而且你沒有再打字」，沒有其他內容。這個 60 秒是 `~/.claude.json` 裡的 `messageIdleNotifThresholdMs`(預設 60000，從 2.1.319 二進位檔找到，官方文件沒寫)。Claude Code 在等待用量額度 reset 時不會發。打字應該會讓它不發出(未驗證)。它只保證「回應結束之後沒有再打字」，**不保證輸入框是空的**：回應結束之前就打好、沒有送出的草稿會留在輸入框裡
- `UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PostToolBatch` 的 `additionalContext` 會變成系統提醒，插入 hook 觸發的位置，在下一次模型請求讀到
- `PreCompact` 有 `trigger`(`manual` 或 `auto`)與 `custom_instructions`(手動 compact 時是 `/compact` 後面的文字)，它的 stdout 會成為摘要指示(最多 10000 字元，這個設計不使用)。用打字送出的 `/compact` 對 Claude Code 來說是 `manual`，所以 `trigger` 只能分出 Claude Code 自己的 auto-compact，分不出是我們送的還是使用者自己打的。`PostCompact` 沒有決策控制。多數事件的 `systemMessage` 會被丟棄
- skill 設 `disable-model-invocation: true`，名稱與描述不會放進模型的 context，只有使用者能執行。這個 session 的 skill 清單可以佐證(`to-spec`、`implement`、`wayfinder` 都不在清單上)
- hook 的輸入一定有 `session_id`、`transcript_path`、`cwd`，實測還有 `scratchpad_dir`，形如 `/tmp/claude-<uid>/<翻譯後的 path>/<sid>/scratchpad`。`transcript_path` 是 `~/.claude/projects/<翻譯後的 path>/<sid>.jsonl`，翻譯後的 path 相同。statusline 的 stdin 也有 `session_id` 與 `transcript_path`
- 用量數字：`hwap-helper.sh` 讀 cswap 與 hint 檔，兩者合併(取較高)後才用來判斷。statusline 在執行中把 hint 檔寫在 `/tmp/claude-<uid>/usage-<key>`(PR #22)
- `/tmp/claude-<uid>/hwap-hold-until` 是整台機器共用的一個檔案，只供 statusline 顯示閘門還要等多久，閘門不讀回，維持不變
- superpowers 的計畫腳本：`task-start` / `task-done` 只存在於 `executing-plans/scripts`。`task-done PLAN N BASE -- TESTS` 會跑測試，並在 `.superpowers/sdd/<plan 檔名>/progress.md` 加一行 `Task <N>: complete (...)`。`subagent-driven-development` 是由 controller 自己「append completion to ledger」，沒有 `task-done` 腳本。ledger 在 plan 結束時會被刪除
- plan 檔裡每個 task 有一個 `### Task N:` 標題
- `screen` role 已安裝 GNU screen 4.09.01，`~/.screenrc` 加上 `altscreen on` 後 fullscreen 畫面、OSC 52 複製、滑鼠選取、送入輸入都正常
- 既有的 `__gate` 在 helper 回報 `error:*` 時直接 `exit 1`(閘門 hook 的行為：錯誤時略過這一輪的檢查)
- `install_hooks.bash` 只能指定事件與逾時，不支援 matcher

## 整體流程

### 元件

| 元件 | 角色 | 讀 | 寫 |
|------|------|----|----|
| `claude` zsh 函式 | 讓 session 一開始就在 tmux 或 screen 裡，這樣才有地方送鍵 | `$TMUX`、`$STY` | 無 |
| `PostToolUse` hook | 偵測 task 完成，記錄用量，計算預算，決定要不要準備停下 | ledger、plan 檔、用量(helper)、歷史 | 歷史、狀態檔 |
| statusline | 顯示預算、警告、目前狀態 | 狀態檔、歷史、helper、ledger、plan 檔 | 無(絕不改狀態) |
| `Stop` hook | 確認 agent 是依要求自己停下，而且停下之後沒有又開始工作 | `last_assistant_message`、背景工作、狀態檔 | 狀態檔 |
| `Notification` hook(`idle_prompt`) | 使用者 60 秒沒打字後才送 `/compact` | 狀態檔 | 狀態檔 |
| `PreCompact` hook | 確認我們送的 compact 開始了，其他 compact 視為接手，並寫 `dirty` | `trigger`、狀態檔 | 狀態檔 |
| `PostCompact` hook | 切換帳號、等到有可用帳號而且預算足夠、送「繼續」 | 狀態檔、helper | 狀態檔 |
| `UserPromptSubmit` hook(新檔) | 偵測使用者接手，辨認使用者指令與系統自己送的「繼續」 | `prompt`、狀態檔 | 狀態檔 |
| `SessionStart` hook | 新 session 與 resume 時重置狀態 | `source`、狀態檔 | 狀態檔 |
| 既有的閘門 hook | 帳號用量到門檻時擋住並切換(不變，只是改 source 共用函式庫) | helper | hold 檔 |

### 狀態

狀態檔的 `phase` 有七種：

- `standby`：待命，沒有進行中的事，預設
- `armed`：準備停下，已經請 agent 把當前 task 做完並停下
- `stopped`：agent 依要求停下了，等閒置視窗
- `to-compact`：已經用鍵送出 `/compact`，還沒被 `PreCompact` 確認
- `compacting`：`PreCompact` 確認 compact 開始了，等 `PostCompact`
- `waiting`：compact 完了，正在等有可用的帳號，或等預算回升
- `continuing`：已送出「繼續」，等它進入 `UserPromptSubmit`

另外有 `skip`、`suppress`、`dirty`、目前的 ledger 路徑、輸入框檢查失敗的標記、`phase` 最後一次改變的時間，以及抑制結束所需要的資訊(帳號 key、讓預算較小的窗口與它的 `resets_at`)。

### 全自動流程，依時間順序

```
 使用者           claude 行程                           hook / statusline
   |                  |                                       |
   |   (1) 啟動：zsh 函式把 claude 放進 tmux/screen，之後才送得進鍵
   |                  |                                       |
   |                  |--- 做完一個 task，寫入 ledger --------->  (2) PostToolUse
   |                  |                                          偵測 ledger 的完成行增加
   |                  |                                          寫歷史、算預算
   |                  |                                          statusline 預算<=6 就警告
   |                  |                                       |
   |                  |<-- additionalContext：暫停指示 --------  (3) 預算<=3、未抑制、有後端：
   |                  |                                          phase=armed
   |                  |--- 把當前 task 做完，最後一行 [[STOP_FOR_COMPACT]]，停下
   |                  |------------------------------------->  (4) Stop
   |                  |                                          標記存在且沒有背景工作：phase=stopped
   |   (使用者 60 秒沒打字)                                    |
   |                  |------------------------------------->  (5) Notification idle_prompt
   |                  |                                          phase=to-compact，用 tmux/screen 送
   |                  |<-- "/compact <摘要指示>" + Enter ------   "/compact <摘要指示>"
   |                  |------------------------------------->  (6) PreCompact
   |                  |                                          phase 是 to-compact 且 manual：
   |                  |                                          是我們送的，phase=compacting
   |                  |  (compact 完成)                       |
   |                  |------------------------------------->  (7) PostCompact
   |                  |                                          phase=waiting
   |                  |                                          helper 挑更好的備用帳號並切換
   |                  |                                          等到有帳號可用(沿用閘門)且預算>3
   |                  |<-- 送「繼續」 ------------------------   phase=continuing
   |                  |------------------------------------->  (8) UserPromptSubmit
   |                  |                                          prompt 等於「繼續」：不算接手
   |                  |                                          既有閘門照常檢查；phase=standby
   |                  |  依摘要接著做下一個 task，不先回報
```

每一步的意義與原因：

1. **啟動**：要能從外面送鍵，`claude` 必須一開始就在 tmux 或 screen 裡。已經在裡面就直接跑，否則包進一個 screen session
2. **task 完成**：只有「ledger 多了一行完成」才是 task 完成的可靠訊號。這是機械的檔案比對，不花模型 token。每次完成都記一筆歷史(時間、plan、已完成數、帳號、兩個窗口的百分比與 `resets_at`)，再算出每個 task 的消耗與預算
3. **準備停下**：進入的判斷只在這個時間點做，不在別處做，因為此刻剛完成的 task 就是邊界，agent 在開始下一個之前被請求停下最自然。預算 ≤3(`IDEAL_COMPACT_ARM_TASKS`)、未被抑制、而且找得到送鍵後端，三個條件都成立才進入。找不到後端時，agent 停下了也沒有人能替它 compact，所以連暫停都不要求。預算 ≤6(`IDEAL_COMPACT_WARN_TASKS`)只在 statusline 警告。不需要比較「計畫還剩幾個 task」，因為最後一個 task 之後還有 final review 與 final fix，也需要預算 *(使用者決定)*。已經在 `armed` 時又有 task 完成，再注入一次暫停指示(agent 可能漏看) *(作者的決定)*。
   **取消暫停**：進入與取消用不同的門檻，避免在 3 附近來回切換。預算 ≤3 才進入 `armed`，要回升到 >6(`IDEAL_COMPACT_WARN_TASKS`，也就是 statusline 不再警告)才取消 *(使用者決定)*。在 `armed` 時，task 完成照常重新評估，另外任何一次 `PostToolUse` 只要帳號 key 或準備停下時記下的窗口 `resets_at` 改變，也重新評估，因為預算只會因為換帳號或窗口 reset 而回升，不必每個工具呼叫都問 cswap。典型情境是 hwap 在 `PreToolUse` 等到窗口 reset，放行後那個工具的 `PostToolUse` 就會看到 `resets_at` 變了。預算 >6 或後端不見了，就注入取消指示，回到 `standby`，不設 `suppress`。預算未知(cswap 出錯)時維持 `armed` *(作者的決定)*。agent 已經停下(`stopped`)才回升的情況，見第 5 步
4. **停下**：`Stop` 的輸入有 `last_assistant_message`，能檢查標記：最後一個非空行去掉前後空白後等於 `[[STOP_FOR_COMPACT]]`。hook 不理解訊息內容，只分得出「這次停下是在回應暫停指示」與「其他原因的停下」(agent 忽略指示、自己停下來問問題)，`idle_prompt` 沒有內容所以連這件事也做不到。同時要求 `background_tasks`、`session_crons` 都存在而且是空的，確定真的沒有事在進行。背景 shell、subagent、Monitor、排定的喚醒都在這兩個陣列裡，不需要另外檢查。欄位不存在代表 task registry 讀不到，視為不確定，不進入 `stopped` *(作者的決定)*。進入 `stopped` 之後，每一次 `Stop` 都重新檢查一次標記與背景工作，不符合就退回 `armed`。在 `stopped` 期間只要又出現工具呼叫(agent 被背景工作喚醒了)，也退回 `armed`。這樣 `/compact` 不會在 agent 工作中送出
5. **確認你不在**：`idle_prompt` 的意思是「回應結束約 60 秒，而且你沒有再打字」，所以這是「不會跟你正在打的字混在一起」的保證，但輸入框裡可能還留著回應結束前打好的草稿，所以送鍵之前還要檢查輸入框，見「送鍵」。先把 `phase` 設成 `to-compact` 再送鍵，避免重複送出。送之前用同一個 >6 的門檻重新評估：預算已經回升時不 compact，直接送「繼續」，`phase` 進入 `continuing`，因為 agent 是依要求停下的，沒有人送字就會一直停著 *(使用者決定)*
6. **辨認是不是我們送的**：摘要指示直接打在 `/compact` 後面(`IDEAL_COMPACT_COMPACT_TEXT`)，`PreCompact` 不輸出任何東西，也不比對 `custom_instructions` *(使用者決定)*。送鍵前的輸入框檢查已經確定框內沒有草稿，而送文字到送 Enter 之間快到不會被打斷，所以送進去的就是我們的文字。誰觸發的由 `phase` 與 `trigger` 判斷：`phase` 是 `to-compact` 而且 `trigger` 是 `manual`，就是我們送的。送鍵到 compact 開始之間單獨用一個 `phase`，讓這段時間的事件不會跟 compact 進行中混在一起。剩下的縫是鍵遺失之後的 120 秒內使用者自己打 `/compact`，這次會被當成我們送的，compact 後照常換帳號、送「繼續」。`/compact` 不會觸發 `UserPromptSubmit`(使用者實測：執行 `/compact` 後，hwap 在 `UserPromptSubmit` 寫的 `turn_start` 沒有更新，statusline 的計時沒有重新開始)，所以沒辦法在 `to-compact` 期間先發現使用者打了 `/compact`。機率極低，接受 *(作者的決定)*
7. **compact 之後**：compact 完 cache 已經冷了，這時切換帳號不花額外 token。只有備用帳號的預算比目前帳號大時才切換(見第 3 節「挑帳號」)，否則不切換 *(作者的決定)*。接著進入 `waiting`，沿用閘門的邏輯等到有可用帳號才送「繼續」，這樣不會把「繼續」送給一個卡在閘門裡的 prompt，也不浪費 token *(使用者決定)*。閘門放行之後，如果當下要用的帳號預算仍 ≤3，就繼續留在 `waiting`，直到造成預算偏低的窗口 reset 再加上閘門的緩衝時間，或出現更充裕的帳號(切換過去後重新判斷)，因為 compact 後 cache 本來就冷，這時等最便宜，送「繼續」做沒幾個 task 就撞閘門，反而要帶著更長的 context 再全價重讀一次。5 小時與 7 天窗口都適用 *(使用者決定)*。預算未知時照常送「繼續」。這段等待是同步的，不用背景程序，因為只有所有帳號都滿時才真的要等，那時使用者送 prompt 也會被閘門擋住 *(使用者決定)*。要中途取消，就 kill 這個 hook。hook 發現要等時把 `kill <pid>` 寫到 stderr，文件只說明 hook 結束後會顯示 stderr，所以執行中可能看不到，這時使用者自己找 pid *(使用者決定)*。送「繼續」之前要重讀狀態，不再是 `waiting` 就不送
8. **繼續**：「繼續」也是一個 prompt，會經過 `UserPromptSubmit`。用固定文字比對可以辨認它是系統送的，不算使用者接手。接著既有的閘門照常檢查

### 狀態轉換表

這張表列出所有轉換。凡是表裡沒有列出的組合，就是「不改變狀態」。由上而下比對，逾時最先處理。任何轉換只要回到 `standby` 就清除 `skip`，而 `standby` 期間設的 `skip` 不算轉換，會留到下一輪流程。

| 從 | 事件 | 條件 | 到 | 副作用 |
|----|------|------|----|--------|
| `standby` | `PostToolUse`(task 完成) | 預算 ≤3、未抑制、找得到後端 | `armed` | 注入暫停指示 |
| `armed` | `PostToolUse`(task 完成) | 仍符合準備停下的條件 | `armed` | 再注入一次暫停指示 |
| `armed` | `PostToolUse`(task 完成，或帳號 key、記下的窗口 `resets_at` 改變) | 預算 >6，或後端不見了 | `standby` | 注入取消指示，不設 `suppress` |
| `armed` | `PostToolUse`(task 完成，或帳號 key、記下的窗口 `resets_at` 改變) | 預算 4 到 6，或未知 | `armed` | 不注入 |
| `armed` | `Stop` | 結尾有標記，`background_tasks` 與 `session_crons` 都存在且皆空 | `stopped` | 記錄時間 |
| `stopped` | `Stop` | 標記存在且沒有背景工作 | `stopped` | 更新時間 |
| `stopped` | `Stop` | 其他(沒有標記，或有背景工作) | `armed` | 無 |
| `stopped` | `PostToolUse`(有工具呼叫) | 無 | `armed` | agent 又開始工作了 |
| `stopped` | `Notification` `idle_prompt` | `skip` 關閉，後端仍在，輸入框通過檢查，預算 >6 | `continuing` | 不 compact，先寫 `continuing` 再送「繼續」 |
| `stopped` | `Notification` `idle_prompt` | `skip` 關閉，後端仍在，輸入框通過檢查，預算 ≤6 或未知 | `to-compact` | 送 `/compact <IDEAL_COMPACT_COMPACT_TEXT>` |
| `stopped` | `Notification` `idle_prompt` | `skip` 開啟 | `stopped` | 不送 prompt，`skip` 保留，就像 no-op |
| `stopped` | `Notification` `idle_prompt` | 後端不見了 | `standby` | 設 `suppress` |
| `stopped` | `Notification` `idle_prompt` | 輸入框有草稿，或不確定 | `standby` | 設 `suppress`，不送 |
| `to-compact` | `PreCompact` | `trigger` 是 `manual` | `compacting` | 不輸出任何東西 |
| `compacting` | `PostCompact` | 無 | `waiting` | 挑帳號挑到更充裕的帳號才切換，然後呼叫共用的等待函式 |
| `waiting` | 可以繼續(見第 7 步)，或等待函式回傳錯誤 | 重讀狀態仍是 `waiting`，輸入框通過檢查 | `continuing` | 先寫 `continuing` 再送「繼續」，不然 `UserPromptSubmit` 會把它當成接手 |
| `waiting` | 可以繼續(見第 7 步)，或等待函式回傳錯誤 | 重讀狀態仍是 `waiting`，輸入框有草稿或不確定 | `standby` | 設 `suppress`，不送「繼續」 |
| `continuing` | `UserPromptSubmit` | prompt 等於「繼續」 | `standby` | 不設 `suppress` |
| 任何 | `UserPromptSubmit` | 使用者指令 skip | 不變 | 設 `skip`。在 `standby` 時設的 `skip` 留到下一輪流程，擋下那一輪的 `idle_prompt` |
| `armed`、`stopped` | `UserPromptSubmit` | 使用者指令回到待命 | `standby` | 清除 `skip`、`suppress` |
| 其他 | `UserPromptSubmit` | 使用者指令回到待命 | 不變 | 清除 `skip`、`suppress` |
| `standby` | `PostToolUse`(task 完成) | `suppress` 開啟，帳號 key 或儲存窗口的 `resets_at` 改變 | 依第一列重新評估 | 清除 `suppress` |
| 不是 `standby` | `UserPromptSubmit` | 其他 prompt，不是使用者指令，也不是上面系統自己送的「繼續」 | `standby` | 清除 `skip`，設 `suppress`(接手) |
| 不是 `standby` | `PreCompact` | `phase` 不是 `to-compact`，或 `trigger` 是 `auto`(Claude Code 自己的 auto-compact) | `standby` | 設 `suppress`，不輸出任何東西，不切換，不送鍵 |
| `waiting` | hook 收到 SIGTERM 或 SIGHUP | 持鎖重讀仍是 `waiting` | `standby` | 設 `suppress`，清掉 hold 檔與 session 層的 `checkpoint-hold-until`，不送「繼續」，以非 0 也非 2 的狀態碼結束，也就是 non-blocking error |
| 任何 | 逾時 | 見「逾時」 | `standby` | 見「逾時」 |
| 任何 | `SessionStart`(`startup`、`resume`、`clear`) | 無 | `standby` | 清除 `suppress`、`skip` 與 ledger 路徑，不清 `dirty`。`source` 是 `compact` 時忽略。另外輸出一行 `systemMessage` 告訴使用者目前是 tmux、screen 或 disabled 模式(無頭的 `claude -p` 不輸出) |

## 設計細節

### 1. 啟動：`claude` 是一個互動式 zsh 函式

在 `claude_code` role 部署的互動式 snippet 中，定義一個名為 `claude` 的 zsh 函式，蓋過同名的執行檔(函式內用 `command claude` 呼叫真正的程式)。在這個 repo provision 的機器上：

- 已經在 tmux(`$TMUX`)或 screen(`$STY`)裡：直接跑 `claude`
- 在 VS Code 的終端機(`TERM_PROGRAM=vscode`)：直接跑 `claude`，不放進 screen。`claude` 的 VS Code 整合靠 `TERM_PROGRAM=vscode` 判斷，而 tmux 與 screen 都會改掉這個變數，所以這裡寧可沒有送鍵後端，自動 compact 停用 *(使用者決定)*
- 否則，當 stdin 與 stdout 都是終端機、而且參數代表互動式 session 時：放進一個 screen session，session 名稱不重複，`claude` 是唯一的視窗，所以離開 `claude` 就結束 screen session。`-p` / `--print`、`--help`、`--version`，以及不需要互動的子命令(`mcp`、`plugin`、`auth`、`update` 等)直接執行。完整清單交給實作者
- screen 預設的 escape 鍵是 `Ctrl-a`，會攔走 Claude Code 輸入框裡「游標移到行首」的按鍵。這個啟動器用 `-e` 換成不跟 Claude Code 預設按鍵衝突的 escape 鍵，只影響這個啟動器開出來的 session，不動使用者的 `~/.screenrc`。選哪個鍵交給實作者，要先確認不跟 Claude Code 的預設按鍵衝突，而且 `d`(detach)仍然可用 *(作者的決定)*
- **`Ctrl-z` 回到外層 shell**：screen 預設把 `Ctrl-z` 原樣轉給 `claude`，`claude` 自己停下，但它是視窗裡唯一的行程，沒有 shell 能 `fg` 它，畫面就卡住(使用者實測)。這個啟動器在它開出來的 session 用 `bindkey ^Z suspend` 把 `Ctrl-z` 綁到 screen 的 `suspend`(預設是 escape 鍵加 `z`)，按下時停下的是 screen client，回到外層 shell，用 `fg` 回來 *(使用者決定)*。已實測(screen 4.09.01，視窗裡跑每秒印時間的迴圈)：按 `Ctrl-z` 後外層 shell 顯示 `[1]+  Stopped  screen -r <名稱>`，`screen -ls` 顯示 session 是 Detached，視窗裡的程式繼續執行，`fg` 後自動重新 attach，不需要 `screen -r`。跟不在 screen 裡按 `Ctrl-z` 的差別是 `claude` 不會停下，會繼續在 session 裡跑，hook 與送鍵照常運作。`claude` 從此收不到 `Ctrl-z`。綁定只加在這個 session，不動 `~/.screenrc`，怎麼在 attach 之前套上(例如先 `-dmS` 建立、`-X bindkey`、再 attach)交給實作者
- **一律用 fullscreen 畫面**：這個啟動器開出來的 session 一律帶 `CLAUDE_CODE_NO_FLICKER=1`。因為在 screen 裡，外層終端機自己的捲動紀錄不再保存對話，而改用 screen 的 copy mode 捲動又會吃掉 hook 送的鍵 *(使用者決定)*
- **顏色**：screen 5.0 之前會丟掉 24-bit 色碼，所以版本低於 5 時，啟動器用 `env -u COLORTERM` 讓 `claude` 不以為終端機支援 truecolor，它就會依 `TERM=screen-256color` 改用 256 色。`screen` role 在 `~/.screenrc` 的受管區塊加上 `term screen-256color`，版本 ≥5.0 時再加 `truecolor on`。版本在 provision 時與啟動時各判斷一次，因為一個在部署當下決定設定檔內容，另一個在每次啟動時決定環境變數 *(使用者決定)*
- **screen 起不來時**：`screen -dmS` 失敗就直接執行 `claude`，這時沒有送鍵後端，自動 compact 不會發生，只剩閘門。建立 session 後要等它能接受 `-X` 指令(最多約 2 秒)，這段時間在同一行印出 `Starting claude...`，讓使用者知道不是卡住 *(使用者決定)*

`claude_code` role 宣告依賴 `screen` role。`claude` screen wrapper 只放互動式 snippet，不放非互動式 *(使用者決定)*。讓使用者啟動 claude 的時候可以自動被 wrapper 檢查是否需要放入 screen 中，並對於 one-off claude 指令(例如 `claude -p`)不用 screen 也不用檢查是否在 tmux 環境中。

### 2. 狀態的位置

- session 層：`/tmp/claude-<uid>/<翻譯後的 path>/<sid>/` 放 `turn_start`、`turn_stop`、checkpoint 狀態檔，以及預算等待用的 `checkpoint-hold-until`
- 專案層：`/tmp/claude-<uid>/<repo key>/` 放歷史(見 4)。同一個 repo 的不同 session、不同 plan 與不同 worktree 共用，因為一張 ticket 開一個 worktree，不合併的話每張 ticket 的歷史都從零開始 *(使用者決定)*
  - `<repo key>` 是 `git -C "<ledger 所在目錄>" rev-parse --path-format=absolute --git-common-dir` 去掉結尾的 `/.git`，再把非英數字元換成 `-`。用 ledger 所在目錄而不是 `cwd`，因為 agent 可能 `cd` 到別的 repo。hook 與 statusline 共用同一個函式算 repo key，不用 statusline 現有的 `__git_common_root`，因為它會解析符號連結，結果可能不同。主 repo 與 worktree(含子目錄)實測都得到 `-home-tim-projects-env-setup`
  - 不在 git repo 裡時退回 `<翻譯後的 path>`
- `<翻譯後的 path>` 取自 `basename(dirname(transcript_path))`，與 `scratchpad_dir` 用的字串相同，hook 與 statusline 都拿得到 `transcript_path`
- `turn_start` 與 `turn_stop` 從 `/tmp/claude-<uid>/<sid>/` 搬到這裡(`high-watermark-auto-pause.sh` 的 `__stamp_turn` 與 `statusline.sh` 的 `__load_turn_stamps`)。舊位置不再讀取，也不做遷移。這是使用者要求這一輪順便修的錯誤 *(使用者決定)*
- 不變：`/tmp/claude-<uid>/hwap-hold-until`(整台機器共用是刻意的)與帳號層的 `/tmp/claude-<uid>/usage-<key>` hint 檔
- 所有寫入都是原子的(同目錄的暫存檔再 `mv`)，跟既有的寫法相同。`mv` 只保證檔案完整，所以歷史與狀態檔的讀改寫都要持有 `flock`，因為歷史被多個 worktree 共用，狀態檔也可能有 hook 同時寫入。鎖只包「重讀 `phase` 加寫入」，不可跨越 `__gate`、helper、`cswap`、畫面擷取與送鍵，不然 `UserPromptSubmit` 與 `SessionStart` 會卡到等待結束。statusline 讀檔不拿鎖，靠 `mv` 的原子性。釋放鎖用 `flock -u`，因為背景 `sleep` 會繼承 fd

### 3. 共用函式庫與常數

新增一個被 source 的檔案 `~/.claude/common-helpers.sh`，跟 `~/.claude/hwap-helper.sh` 放在同一層，因為兩者都由閘門 hook 與 statusline 共用 *(使用者決定)*。名字不用 `hwap-` 開頭，因為那個前綴代表「high watermark auto swap」。部署方式比照 `hwap-helper.sh`：一個獨立的 task 檔，由需要它的 task 檔各自 include。不跟 `hwap-helper.sh` 合併，因為兩者的契約不同：helper 是被執行的子行程，只讀、只輸出文字、絕不切換帳號，statusline 每次重繪都呼叫它，這個保證靠「檔案裡沒有切換的程式碼」維持。函式庫是被 source 進呼叫者 shell 的函式，裡面的 `__gate` 會切換帳號。合併後 helper 的頂層邏輯在被 source 時會執行，也會讓「helper 不切換」變成要靠紀律維持 *(作者的決定)*。放下列內容，供既有的閘門 hook、新的 hook 與 statusline 共用。函式庫不定義 `__field`，因為兩邊現有的 `__field` 行為不同，直接 source 會互相蓋掉。函式庫自己從 `BASH_SOURCE` 算 helper 路徑，頂層不做 `trap`、`set`、讀 stdin 或 `exit`，函式名稱避開 statusline 已有的 `__compact`、`__tick` 等，因為 statusline 開了 `set -u`，變數對不上會中止整個 statusline：

- `__cswap_bin`
- **整個 `__gate` 函式**：等待直到有可用帳號，含 hold 檔、緩衝、切換並確認、重試。既有的閘門 hook 改成 source 它，行為不變。`PostCompact` 也用同一個函式等待可用帳號 *(使用者決定)*。為了能被兩個 hook 共用，`__gate` 遇到 helper 回報錯誤時不再直接 `exit`，而是回傳一個錯誤狀態碼。閘門 hook 收到後照舊 `exit 1`(錯誤時略過這一輪的檢查)。`PostCompact` 收到後略過等待，直接送「繼續」，語意與閘門一致 *(作者的決定)*。`__gate` 接受一個可選的中止函式，閘門 hook 不傳，行為不變。`PostCompact` 傳入的函式每一輪重讀狀態、確認 `claude` 行程還在，不再是 `waiting` 或行程不在就結束，這樣關掉 Claude Code 或 resume 之後，舊的 hook 不會在幾小時後把字送進別的程式 *(作者的決定)*。`__gate` 裡的 `sleep`(包含 `sleep 30` 那條路徑)改成背景執行再 `wait`，導向 `/dev/null` 並記下 pid，不然 SIGTERM 要等最多 120 秒才會被處理。SIGTERM 與 SIGHUP 的 trap 只裝在 `PostCompact` hook，不放進 `__gate` 或函式庫頂層，閘門行為才不變。trap 先 kill 背景的 `sleep`，再持鎖重讀 `phase`。持鎖的臨界區內要暫時擋住這兩個訊號，不然 trap 重新拿同一把鎖會死結
- 狀態、歷史的路徑，repo key 的計算，狀態檔的讀寫函式，以及預算的計算。statusline 自己呼叫同一個預算函式，不寫第二份 *(使用者決定)*
- 常數，只定義一次：`IDEAL_COMPACT_WARN_TASKS=6`、`IDEAL_COMPACT_ARM_TASKS=3`、標記文字、`IDEAL_COMPACT_COMPACT_TEXT`、取消指示、「繼續」的文字、`IDEAL_COMPACT_RATE_SAMPLES=5`、`IDEAL_COMPACT_HISTORY_PER_ACCOUNT=20`，以及「逾時」一節的三個逾時

`hwap-helper.sh` 維持唯讀、只輸出文字，不切換帳號(statusline 每次重繪都會呼叫 helper，絕不能因此切換)。它多兩個模式，都沿用現有的「可用」規則與 hint 處理：

- `current`：輸出目前帳號合併 hint 之後的用量，一行。名稱不用 `usage`，因為它跟第一欄的狀態標記同名 *(作者的決定)*。第一欄是狀態標記(`usage`、`lastgood` 或無資料)，接著是目前帳號的 key(`lastgood` 時沒有 key 就留空)、「hint 與 cswap 合併之後」的百分比、`resets_at`(5 小時與 7 天)、門檻、緩衝時間與 3 秒容忍值(`RATE_LIMIT_HINT_TOLERANCE_SEC`)。`resets_at` 一律取 cswap 的值，已經過期的窗口當成 0%，與 statusline 的規則相同。歷史與預算用的就是這組數字，跟閘門用的相同，不在 hook 裡再寫第二份合併邏輯
- `accounts`：每個帳號一行，有編號、key、是否為目前帳號、依既有規則是否可用、兩個窗口的百分比與 `resets_at`(目前帳號用合併 hint 之後的值)，以及兩個窗口的方案倍率(見「task 計數與預算」)。方案倍率表放在 helper，jq 與 Python 兩條路徑都要有

**挑帳號**(`PostCompact` 要不要切換，以及 `waiting` 裡「出現更充裕的帳號」)比的是預算，也就是依過往紀錄推算各帳號還能做幾個 task，不是比用量百分比，因為不同方案的帳號 1% 代表的用量差很多。預算要讀歷史，helper 讀不到，所以挑帳號是函式庫的函式：用 `accounts` 的輸出，對每個可用的備用帳號套用第 4 節同一個預算函式，挑預算最大的，而且必須比目前帳號的預算大才切換。備用帳號的預算未知(自己沒有紀錄，方案倍率也換算不出來)時不選它，目前帳號預算未知時不切換 *(作者的決定)*

切換這個動作留在函式庫，絕不放進 helper。

### 4. 計算 task 數與估算預算

「task 完成」的定義是它的完成行被加進 plan 的 ledger。

- **兩種流程怎麼寫完成行**(讀 superpowers 7.0.0 的原始碼)：executing-plans 由 `task-done` 腳本在測試通過後 `printf ... >> progress.md`。subagent-driven-development 沒有腳本，由 controller(也就是主 agent 自己)在 review 通過後把 `Task <N>: complete (...)` 附加進 ledger，用 Edit、Write 還是 shell 沒有規定，每次都可能不同。subagent 只負責實作與 review，不寫完成行
- **偵測**：不辨認寫入的方法，只用便宜的字串檢查決定要不要重數。`PostToolUse` 的 `tool_input` 序列化成文字後含有 `progress.md` 或 `task-done`，就重數 ledger。哪一種工具、哪一種寫法都會留下其中一個字串：Edit、Write 的 `file_path`，shell 附加的指令，或 `task-done` 的呼叫 *(作者的決定)*。重數時數 ledger 裡 `Task <N>: complete` 不重複的 N(`task-done` 不去重，同一個 N 重跑會多一行)，與這份 ledger 最新一筆歷史的已完成數比較。增加代表有 task 完成，減少代表 ledger 刪除後重跑，寫一筆新基準、不評估準備停下。找 ledger：`task-done` 的情況從 plan 參數找，plan 參數以工具呼叫的 `cwd` 轉成絕對路徑，先用 `git -C <cwd> rev-parse --show-toplevel`、找不到再用 plan 目錄求 repo root，掃它的 `.superpowers/sdd/*/progress.md`(`sdd-workspace` 把工作區放在 cwd 的 repo，plan 是 untracked 時 worktree 裡沒有 plan，只用 plan 目錄會找不到 *(作者的決定)*)，比對第一行的 plan 路徑，不要從 plan 檔名直接推，因為撞名時目錄會改用 `<slug>-<parent>`。比對前都轉成絕對路徑(以該 repo root 為基準)，因為 ledger 第一行記的可能是相對路徑。其他情況從 `tool_input` 裡的路徑找，找不到明確路徑時(例如 shell 指令用變數)，沿用狀態檔裡這個 session 目前的 ledger 路徑。因為數的是 ledger 的內容而不是事件次數，同一次完成被偵測到兩次也不會多算，所以不需要區分主 agent 與 subagent 的呼叫
- **plan 的 task 總數**：數 plan 檔裡 `### Task N:` 標題的數量。plan 檔取自 ledger 第一行(`# SDD ledger — plan: <路徑>`)，或 `task-done` 的參數。剩餘 task 數 = 標題數 − 不重複的完成 N 數
- **歷史**：每次完成就附加一筆，內容有時間、plan 的 ledger 實體絕對路徑、已完成數、帳號 key、5 小時與 7 天的百分比與 `resets_at`(用 helper 輸出的合併後數字)、`dirty` 標記(自上一筆之後使用者在這個 session 說過話，或發生過 compact)，算出來的每個 task 的消耗，以及兩個窗口各自的基準快照(完成數、百分比、`resets_at`)，都是 5 小時與 7 天分開。查基準時只讀該 ledger 最新一筆。原始百分比一定要存，因為下一筆要用它算差值。每個帳號只留最近 20 筆，不然常用帳號的紀錄會把少用帳號的擠掉。基準、差值 0 與被丟棄的那幾對沒有消耗數字但也占名額，所以留得比平均用的 5 筆多 *(作者的決定)*
- **每個 task 的消耗**：寫入紀錄時就算好，5 小時與 7 天各自獨立。每個窗口有自己的**基準**，也就是記在同一份 ledger 最新一筆紀錄裡的基準快照(用 ledger 路徑去查，不是檔案的最後一筆，所以多個 session 交錯寫入也不會配錯對)。兩筆的帳號 key 要相同，這個窗口的 `resets_at` 也要相同(沿用 hint 程式的 3 秒容忍)。消耗 = 百分比差 ÷ 自基準以來完成的 task 數
  - 判斷順序：先看完成數差 ≤ 0、換帳號、`dirty`，任一成立就重設兩個窗口的基準。接著逐窗口看 `resets_at` 不同、差值 < 0、差值 = 0、差值 > 0
  - 一份 ledger 的第一次完成只當基準，不產生數字。這樣兩張 ticket 之間的 final review 與 final fix 不會被誤算進任何一個 task *(使用者決定)*。該 ledger 已經沒有紀錄時，視為第一次完成
  - 使用者在兩筆之間說過話時，這一對丟棄(那段用量包含了對話)，這一筆成為新基準。`UserPromptSubmit` hook 在任何 `phase` 都把 `dirty` 寫進 session 的狀態檔，下一筆紀錄把它帶進去並清掉，`SessionStart` 不清它。系統自己送的「繼續」寫不寫皆可，因為那一對已經被 compact 丟棄 *(作者的決定)*。`/compact` 本來就不觸發 `UserPromptSubmit`，由 `PreCompact` 寫 `dirty`
  - 兩筆之間發生過 compact 的一對丟棄，不論是誰觸發的，因為那段用量包含摘要本身，而且 compact 後 cache 是冷的。`PreCompact` hook 同樣把 `dirty` 寫進 session 的狀態檔，這一筆成為新基準 *(使用者決定)*
  - 這個 session 上一筆寫進歷史的是另一份 ledger 時，這一對丟棄，這一筆成為新基準。problem-router 的暫停是停一張 ticket，session 改做別張，所以同一份 ledger 的兩筆之間可能夾著另一張 ticket 的 task、最終 review 與 closing，用 ledger 自己的上一筆當基準會把它們全算給這一個 task。session 的狀態檔用 `last_record_ledger` 記上一筆寫的 ledger，跟 `ledger` 分開，因為 `ledger` 在讀寫任何 ledger (例如寫暫停那一行) 時都會改。不看歷史檔的最後一筆，因為歷史檔是整個 repo 的 session 共用的。`last_record_ledger` 是空的 (新 session、`/tmp` 被清掉) 時照原本的算法，`SessionStart` 不清它
  - 差值 = 0 時不產生數字，**基準不動**，完成的 task 數繼續累積，到下一個正差值再一起除。因為 cswap 的百分比是整數，一個 task 只用 0.2% 時前四筆差值都是 0，如果每筆都推進基準，第五筆會被記成 1%，高估 5 倍 *(作者的決定)*
  - 完成數差 ≤ 0(ledger 刪除後重跑同一份 plan)時，這一筆成為新基準
  - 沒有時間上限，因為經過的時間不代表用量
  - 歷史存的是算好的「每個 task 的消耗」，所以 reset 不會讓舊數字作廢，上一張 ticket 的統計在下一張 ticket 仍可用 *(使用者決定)*
- **預算** = 對每個窗口 (門檻 − 目前百分比) ÷ 該窗口的平均消耗，取有數字的窗口中較小的。兩個窗口都沒有數字，或當前用量的狀態標記不是 `usage`，才算「未知」，不會準備停下，statusline 會這樣顯示。門檻由 helper 輸出，不在 hook 裡複製第二份
- **平均消耗**：當前帳號在這個窗口最近 5 筆正消耗的平均。百分比只跟同一個帳號比，所以不同方案的帳號不會互相污染 *(使用者決定)*
- **沒有自己的紀錄時用方案倍率換算** *(使用者決定)*：當前帳號在某個窗口沒有任何正消耗時，才換算這個窗口。先濾出這個窗口可以換算的紀錄(其他帳號、有正消耗、來源帳號對應得到方案、來源與當前帳號在這個窗口的倍率都已知)，再跨帳號依時間取最近 5 筆，每筆換算成 消耗 × 該筆來源倍率 ÷ 當前倍率，然後平均。有自己的第一筆消耗後就不再換算。方案只在需要換算的窗口才讀，這個窗口換算不了就不列入「取較小的」
  - 帳號對應：歷史用 helper 的帳號 key，cswap 的設定檔用編號。helper 新增的 `accounts` 模式由 `cswap list --json` 的 `number`、`email`、`organizationUuid` 套用既有的 key 函式建表，再讀 `~/.local/share/claude-swap/configs/.claude-config-<編號>-*` 的 `oauthAccount`，輸出每個帳號的 key 與兩個窗口的倍率。對應不到的來源帳號略過，不用 email 比對，因為同一個 email 可能有 personal 與 org 兩個帳號
  - 判斷順序：先看 `seatTier`(`team_standard`、`team_tier_1`)，再看 `userRateLimitTier`(`default_claude_max_5x`、`default_claude_max_20x`)，最後看 `organizationRateLimitTier`(`default_claude_ai` 是 Pro，也可能是 `default_claude_max_5x`、`default_claude_max_20x`)。順序不能換，因為進階席位的 `userRateLimitTier` 也是 `default_claude_max_5x`，而 Pro 帳號的前兩個欄位都是 null。`default_raven` 單獨出現時不在表內。`seatTier` 不是 null 又不在表內時，視為倍率未知，不往下看另外兩個欄位。`default_claude_max_20x` 本機沒有樣本(見「待驗證」)
  - 5 小時倍率：Pro 為 1、Team 一般席位(`team_standard`)為 1.25、Team 進階席位(`team_tier_1`，使用者確認)為 6.25、Max 5x 為 5、Max 20x 為 20
  - 7 天倍率：Pro 為 1、Max 5x 為 5、Max 20x 為 20。官方沒有公布 Team 席位的 7 天倍率，來源或當前帳號是 Team 席位時，7 天窗口換算不了 *(作者的決定)*
  - 重開機清空 `/tmp` 後所有帳號都沒有紀錄，換算也沒有來源，要從這次執行重新累積
  - cswap 的這些檔案不是公開介面，格式改變時就是換算不了，有自己紀錄的窗口不受影響
- 當前帳號的用量來自 `lastGoodUsage`，或沒有用量時，不寫歷史紀錄，預算未知
- 同一帳號上其他 session 與其他電腦的用量也會被計入，所以消耗會被高估，結果是提早暫停。這個方向是可以接受的
- 紀錄的單位是 task，不另外記 ticket。ticket 完成就是它最後一個 task 完成

### 5. 逾時

這是一個防止狀態卡死的機制。狀態檔只記錄「現在進行到哪一步」，如果中途某個環節失敗(送出的鍵遺失、compact 失敗、`PostCompact` 沒有觸發、使用者關閉 session)，狀態檔會永遠停在 `to-compact` 或 `compacting`。之後任何一個 hook 讀到它，都會以為還有一個進行中的流程，做出錯誤的動作。

做法是狀態檔記下 `phase` 最後一次改變的時間，每個 hook 讀狀態時先檢查：停在某個階段太久就視為失敗，退回 `standby`，不送鍵、不切換帳號。

- `to-compact`(已送出但沒被 `PreCompact` 確認)超過 `IDEAL_COMPACT_SENT_TTL_SEC`(120 秒)：鍵遺失，退回 `standby` 並設 `suppress`
- `compacting` 超過 `IDEAL_COMPACT_COMPACT_TTL_SEC`(900 秒)仍沒有 `PostCompact`：退回 `standby` 並設 `suppress`
- `stopped` 超過 `IDEAL_COMPACT_STOPPED_TTL_SEC`(900 秒)：退回 `standby` 並設 `suppress`，不然下一個 task 完成又會立刻準備停下 *(作者的決定)*
- `continuing` 超過 `IDEAL_COMPACT_SENT_TTL_SEC`(120 秒)仍沒被辨認：「繼續」可能沒送到，跟其他送鍵失敗一樣退回 `standby` 並設 `suppress`
- `armed` 沒有逾時，因為一個 task 可以合理地做好幾個小時，而 `armed` 在出現帶標記的 `Stop` 之前沒有副作用
- `waiting` 沒有逾時，因為等多久由閘門決定(沒有可用帳號時可能到好幾天)。使用者 kill 等待中的 hook、或 session 重新開始，都會結束它
- `SessionStart`：只處理 `startup`、`resume`、`clear`，`source` 是 `compact` 時忽略(compact 完也會觸發 `SessionStart`，不能把進行中的流程重置)。`/clear` 多半也是新的 session id，狀態目錄本來就不同，這條對 resume 才真正需要(同一個 id，目錄裡可能留著上次的狀態)

### 6. 抑制、接手與單次阻擋

- **接手**：`phase` 不是 `standby` 時，使用者送出任何一個既不是使用者指令、也不是系統自己送的文字的 prompt，就表示使用者在場並接手了：回到 `standby`，清除 `skip`，設 `suppress`。在 `to-compact`、`compacting` 期間送出的 prompt 同樣算接手。`waiting` 期間 hook 正在同步等待，prompt 可能只是排隊(見「待驗證」)，不保證能取消「繼續」，要確定取消就 kill 這個 hook。已經送出的暫停指示無法收回，agent 仍可能停下。系統自己送的文字會經過 `UserPromptSubmit` 的只有 `phase` 是 `continuing` 時的「繼續」，`/compact` 不觸發 `UserPromptSubmit`。同樣地，使用者自己打的 `/compact` 也看不到，不算接手，改由 `PreCompact` 處理。使用者在其他階段自己打「繼續」仍然算接手。以 `<agent-message ` 或 `<task-notification>` 開頭的 prompt 也不算接手，因為那是背景 agent 的回報或背景 shell 的完成通知，不是使用者在說話 *(使用者決定)*
- **流程正常結束時不設 `suppress`**(`continuing` 被辨認，回到 `standby`)：第 7 步在預算仍 ≤3 時不送「繼續」，會等到窗口 reset 或出現更充裕的帳號，所以送出「繼續」時預算已經 >3(或未知，未知時不會準備停下)，下一個 task 完成不會立刻又準備停下。沒有 compact、預算回升就送「繼續」的那一輪也一樣。`suppress` 只留給接手與失敗的情況 *(使用者決定)*
- **`suppress` 的用途**：只用在接手與失敗之後，意思是「這一輪自動流程被使用者打斷或失敗了，在帳號或窗口改變之前不要再試」。少了它，預算仍 ≤3 時下一個 task 完成就會再準備停下，使用者剛接手又被要求停下，或剛自己 compact 過又被 compact 一次，失敗的情況則會每個 task 重試一次
- **`suppress` 記下什麼**：設 `suppress` 的當下記下帳號 key，以及讓預算較小的窗口與它的 `resets_at`。當下取不到(cswap 出錯)就用準備停下時記下的值
- **`suppress` 何時結束**：在下一次 task 完成的評估時，如果帳號 key 與儲存的不同，或儲存的窗口的 `resets_at` 變了(沿用 3 秒容忍，因為 cswap 的 `resetsAt` 帶小數，跨秒時就差 1 秒)，就自動結束。因為預算只有那個窗口 reset 才真的回升。5 小時窗口最久 5 小時，7 天窗口可能好幾天 *(作者的決定)*
- **`skip`**：使用者執行 skip 指令時設定，只擋這一輪的 `idle_prompt` compact。指令本身不動 `phase`。使用者接手，或流程回到 `standby` 時清除
- **回到待命**(使用者指令)：清除 `suppress` 與 `skip`。如果 `phase` 是 `armed` 或 `stopped`，同時回到 `standby`，取消進行中的流程，不然 `skip` 一清掉、`idle_prompt` 就會馬上送 `/compact`，跟指令的名稱相反。`phase` 已經是 `to-compact`、`compacting`、`waiting`、`continuing` 時只清 `suppress` 與 `skip`，不能中途取消。流程正常結束時不設 `suppress`，所以之後的自動準備停下照常運作。這個指令自己不會讓流程立刻進入準備停下，要不要進入仍由之後 task 完成時的偵測決定，跟其他自動情況完全一樣 *(使用者決定，取消進行中流程的部分是作者的決定)*

### 7. 送鍵

兩個後端，依 `claude` 行程的環境選擇(`$TMUX_PANE` 與 `$STY`/`$WINDOW`，hook 自己的環境有繼承就用它，否則讀 `/proc/<claude pid>/environ`。從哪裡往上找到 claude 的 pid 交給實作者)：

- tmux：`tmux -S <socket> send-keys -l -t "$TMUX_PANE" "<文字>"` 送文字，再用一次 `send-keys -l -t "$TMUX_PANE" $'\r'` 送 Enter。不能把 `$'\r'` 接在文字後面一次送出，因為 Claude Code 把一次湧入的大量字元當成貼上，貼上內容裡的 CR 會變成輸入框裡的換行而不是送出。短文字一次送出時沒有被當成貼上，所以會照常送出，但 `/compact` 加上摘要指示夠長，實測就會觸發(Task 1 探測第 5 項)。分兩次呼叫在 tmux 與 screen 都一定送出 *(使用者決定)*
- screen：`screen -S "$STY" -p "$WINDOW" -X stuff` 送文字，再用一次呼叫送 `$'\r'`。`-p "$WINDOW"` 一定要指定，不然文字會送進 screen session 目前聚焦的視窗，如果使用者在同一個 screen 裡還開了別的視窗，`/compact` 就會被打進另一個 shell
- **後端必須真的承載這個 `claude`**：環境變數可能是從別處繼承來的，所以只有在 tmux 的 `#{pane_pid}`，或 screen 的 `$STY` 開頭的 pid，是 `claude` 本身或它的祖先行程時，才算找到後端，否則視為沒有後端。tmux 與 screen 的變數同時存在時，取 `claude` 最近的一個名為 `tmux*` 或 `screen*` 的祖先 *(使用者決定)*
- **`-p` / `--print` 沒有後端**：這種 `claude` 沒有輸入框，即使跑在 tmux 或 screen 裡也不算有後端，所以不會準備停下 *(使用者決定)*
- **tmux 的 copy mode 視為不確定**：pane 在 copy mode 時(`#{pane_in_mode}` 不是 0)送進去的鍵會被 copy mode 吃掉，所以輸入框檢查回報不確定，這一輪放棄。screen 的 copy mode 偵測不到，鍵遺失後由逾時退回 `standby` 並設 `suppress` *(使用者決定)*

**後端檢查在準備停下之前就做**(第 3 步)，找不到就不進入準備停下，agent 不會被要求停下，statusline 說明原因。到第 5 步送鍵時如果後端不見了，`phase` 回到 `standby` 並設 `suppress`。找不到後端時，使用者自己打 `/compact` 與「繼續」。

送 `/compact` 時打在後面的文字是 `IDEAL_COMPACT_COMPACT_TEXT`，也就是第 8 節的摘要指示本身。它必須是單行，因為貼上的文字沒有換行時，不論多長都會照常進入輸入框 *(使用者實測)*。使用者回來看 transcript 時也看得到這次 compact 用了什麼指示。

**送鍵前先檢查輸入框** *(使用者決定)*：`idle_prompt` 不保證輸入框是空的，回應結束前打好、沒送出的草稿還在框裡，這時送鍵會把草稿與 `/compact` 或「繼續」一起送出。所以每一次送鍵之前(送 `/compact`，以及 `PostCompact` 之後送「繼續」)都先檢查輸入框，**不是確定為空就放棄這一輪**：`phase` 回到 `standby`，設 `suppress`，使用者自己處理，草稿不受影響。「繼續」前面沒有 `idle_prompt` 的保護，而且 `waiting` 可能等很久，所以更需要這個檢查。檢查也同時回答「輸入框是否準備好」。

判斷規則：

- 取得畫面：tmux 用 `capture-pane -p`，screen 用 `hardcopy`。輸入框是上下各一排 `─` 之間、以 `❯`(後面接一個不換行空白)開頭的那一行，加上可能的續行
- 框內沒有文字：確定為空，可以送
- 框內有文字，但**游標在輸入框第一行、`❯ ` 之後的行首**：這是 Claude Code 建議下一個 prompt 的 placeholder，不是草稿(畫面是 `❯ |placeholder`，`|` 是游標)，可以送 *(使用者決定)*
- 框內有文字，而且游標不在那個位置(通常在文字後面)：是草稿，放棄。已實測兩行草稿 `123` 換行 `456`：第一行是 `❯`、不換行空白再加 `123`，續行縮排兩格，輸入框佔兩列，上下各有一排 `─`，游標在最後一行文字之後(第二列的第 5 欄)。草稿文字沒有特殊的顏色屬性(`capture-pane -e` 只多一個重置前景色的碼)
- 找不到輸入框，或取不到游標位置：視為不確定，放棄
- 游標位置的來源：tmux 用 `display-message -p -t "$TMUX_PANE" '#{cursor_x} #{cursor_y}'`(從 0 起算)，screen 用 `screen -S "$STY" -Q info`，輸出開頭的 `(x,y)` 是游標(從 1 起算)。已實測：在這個 session 的 pane 裡，輸入框為空時游標在第 2 欄、輸入框那一列，也就是 `❯` 與不換行空白之後。screen 4.09.01 在 detached 的 session 也會回報游標
- 已知限制：使用者把草稿的游標移到行首時，會被誤認成 placeholder。tmux 可以另外用 `capture-pane -e` 檢查 placeholder 是否是暗色屬性來提高把握，screen 的 `hardcopy` 沒有屬性資訊。誤判的機率很低，而且送出的是短文字，因此不實作 *(使用者的決定)*

整個檢查的失敗方向都是「放棄」，不會誤送。代價是 Claude Code 改版(`❯` 標記、輸入框的畫法)之後檢查可能一直判斷為不確定，自動 compact 就不會發生，退回今天只有閘門的行為，statusline 要顯示「輸入框檢查失敗」。

### 8. 文字

- **暫停指示**(第 3 步的 `additionalContext`)：

  > 目前用量接近上限，系統會在這個 task 結束後壓縮對話並切換帳號。請把當前 task 做完，不要開始下一個 task，如果當前 task 已經完成，就直接停下。如果有需要使用者決定或確認的事項，請先記著並等使用者詢問時提問，不要等待回答。完成後，在最後一則訊息的最後一行單獨寫上 `[[STOP_FOR_COMPACT]]`，然後停止，不要再呼叫工具。系統預期停止時沒有任何的 subagent、shell、timer、monitor、`/loop`執行中，因此如果有需要在 compact 後使用的請先讓他跑完，或是先讓系統 compact 後再重新執行。

- **摘要指示**(`IDEAL_COMPACT_COMPACT_TEXT`，打在 `/compact` 後面，單行)：內容大意是使用者目前不在場，不知道上次查看之後發生了什麼事。請保留在這幾個 task 過程中發現的事、完成了什麼與結果如何，以及每一個還在等使用者回答的問題，讓使用者回來問的時候答得出來。只要求記得，不要求 compact 後先回報，因為自動 compact 發生時使用者不在螢幕前，agent 接著繼續做就好 *(使用者決定)*。compact 後不另外注入內容(不使用 `SessionStart` 的 `compact` matcher)
- **取消指示**(`armed` 時預算回升到 >6 的 `additionalContext`)：大意是用量已經恢復，不需要停下了，請忽略先前的暫停要求，繼續正常工作，不用寫 `[[STOP_FOR_COMPACT]]`
- **繼續**：一個短文字 `繼續`，是常數

### 9. statusline

當找得到這個 session 的 plan ledger 時，多顯示一行：這個 plan 還剩幾個 task、預估還能做幾個 task 才會到門檻，預算 ≤6 時變色警告。也顯示目前的 `phase`、`skip`、`suppress`，沒有送鍵後端時，預算 ≤6 就在警告後面多顯示一段「無法自動 compact：沒有 tmux/screen」，因為 tmux、screen 沒辦法在 session 中途補上，使用者得及早知道要自己動手 *(使用者決定)*。預算未知(沒有歷史)時直接說未知。hook 把目前的 ledger 路徑寫進狀態檔，statusline 從那裡找 ledger，ledger 已不存在就當沒有 ledger，再自己呼叫共用的預算函式，所以顯示與 hook 的判斷用同一套計算 *(使用者決定)*。「沒有送鍵後端」用與 hook 相同的環境變數判斷。閘門要等時 Paused 片段照舊。`PostCompact` 因為預算 ≤3 而等待時，把恢復時間寫進 session 層的 `checkpoint-hold-until`，statusline 多讀這個檔案，用同一個片段顯示倒數。不用整台機器共用的 hold 檔，因為其他沒在等的 session 也會跟著顯示 Paused，而且別的閘門啟動時會把它清掉。顯示 `phase` 時比對「逾時」的時間，過期就當成 `standby` 顯示，但不寫入。statusline 絕不改任何狀態。

### 10. 使用者指令

兩個 `disable-model-invocation: true` 的 skill，內容很短，由 `claude_code` role 部署。名稱交給實作者。

- **單次阻擋(skip)**：設 `skip`，指令本身不改 `phase`
- **回到待命**：見第 6 節

skip 與回到待命這兩個指令只改狀態檔。修改是由 `UserPromptSubmit` hook 從 prompt 文字辨認出指令後直接做，所以立刻生效。skill 的內容仍會送給模型，由模型回一句確認，所以會花一點 token *(使用者決定)*。使用者在 agent 工作中打的 prompt 會排隊，`UserPromptSubmit` 是在送出當下還是在輪到它時觸發，文件沒寫，會影響狀態改變的時間(見「待驗證」)。

### 11. 註冊

新的 hook 檔透過既有的 `install_hooks.bash` 註冊(每個 hook 腳本一次呼叫，指向其他腳本的項目不受影響)。既有的 `high-watermark-auto-pause.sh` 對 `PreToolUse`、`UserPromptSubmit`、`Stop` 的註冊不變，只改成 source 函式庫，以及 turn stamp 的新位置。

新 hook 的事件：`PostToolUse`。不註冊 `PreToolUse`，`stopped` 期間又有工具呼叫由 `PostToolUse` 偵測就夠，因為 agent 工作時回應還沒結束，`idle_prompt` 不會發出，而且這樣不會被同一事件上 hwap 閘門的等待卡住 *(使用者決定)*。其他事件：`Stop`、`Notification`、`PreCompact`、`PostCompact`、`SessionStart`、`UserPromptSubmit`。

- `install_hooks.bash` 不支援 matcher，所以工具名稱(`PostToolUse`)、通知類型(`Notification`)與 `source`(`SessionStart`)都在腳本裡過濾，不符合就立刻結束。這代表 `PostToolUse` 的腳本會在每個工具呼叫都執行一次，要盡量輕。不擴充 `install_hooks.bash` 支援 matcher *(使用者決定)*，因為唯一頻繁的事件 `PostToolUse` 本來就要看所有工具：`stopped` 期間任何工具呼叫都要退回 `armed`，`armed` 時任何工具的 `PostToolUse` 都可能是帳號或窗口改變後的第一個，ledger 的寫入也可能來自 Bash、Edit、Write，matcher 只能是 `.*`。`Notification`、`SessionStart`、`PreCompact` 一個 session 只觸發幾次到幾十次，在腳本裡過濾的成本可以忽略。
- `PostToolUse` 的快速路徑：讀 stdin 之後，先讀狀態檔的 `phase`，`phase` 是 `standby`，而且 `tool_input` 不含 `progress.md` 或 `task-done`，就立刻結束，不呼叫 helper、cswap 或 git。大部分工具呼叫都走這條路。`phase` 是 `stopped` 時直接退回 `armed`，也不需要 helper。只有 `armed` 時才比較帳號 key 與 `resets_at`，而這一步要讀用量，可以讀 statusline 寫的 hint 檔，不必每次呼叫 cswap(哪個來源夠新交給實作者)
- `PostCompact` 要像閘門一樣設長的逾時(閘門用 691200 秒)，因為它會等到有可用帳號
- 同一個事件有兩個 hook(既有閘門與新 hook)時，它們的執行順序不能被依賴
- hook 在沒有控制終端機的獨立 session 中執行，不可以依賴終端機

## 介入情境

| 使用者在什麼階段 | 做了什麼 | 結果 |
|------------------|----------|------|
| `standby`，預算 ≤6 | 什麼都不做 | 只有 statusline 警告，不改變任何行為 |
| `standby` | 自己打 `/compact` | 完全不受影響：不加指示、不切換、不送鍵，`phase` 不變(這一對用量會被標成 `dirty`) |
| `armed`(agent 還在做) | 送出其他 prompt | 視為接手：`standby` + `suppress`。已經收到的暫停指示無法收回，agent 仍可能停下 |
| `armed` | 只是打字，沒送出 | hook 看不到，沒有任何影響 |
| `armed` | 執行 skip | `skip` 設起來，`phase` 不動，之後的 `idle_prompt` 不會 compact |
| `armed` | 按 Esc 中斷 | `Stop` 不觸發，`phase` 仍是 `armed`，直到下一次帶標記的 `Stop`，或使用者送出 prompt 而接手 |
| 不是 `standby` | 自己打 `/compact`，或 context 滿了觸發 Claude Code 自己的 auto-compact | `PreCompact` 發現不是我們送的(`phase` 不是 `to-compact`，或 `trigger` 是 `auto`)：`standby` + `suppress`，不切換帳號，不送鍵。這一輪放棄，因為暫停指示可能已經被摘要吃掉 |
| `stopped`(等 60 秒) | 在輸入框打字 | `idle_prompt` 不會發出(推論)，不送 `/compact`，直到逾時退回 `standby` |
| `stopped` | agent 被背景工作喚醒又開始工作 | 出現工具呼叫或不符合的 `Stop`：退回 `armed`，不會在工作中送 `/compact` |
| `stopped` | 送出其他 prompt | 接手：`standby` + `suppress` |
| `stopped` | 回應結束前留下沒送出的草稿 | `idle_prompt` 到時檢查發現草稿：`standby` + `suppress`，不送 `/compact` |
| `stopped` | 輸入框裡只有 Claude Code 建議的下一個 prompt(placeholder) | 游標在行首，視為空，照常送 |
| `stopped` | 執行 skip | `skip` 設起來。模型回覆確認後的 `Stop` 沒有標記，`phase` 退回 `armed`，沒有逾時，等使用者手動處理(送 prompt 接手，或回到待命)。這等於緊急叫住 agent，是預期的行為 *(使用者決定)* |
| `stopped` 或 `armed` | 執行回到待命 | 回到 `standby`，清除 `skip` 與 `suppress`，取消進行中的流程 |
| `to-compact` | 送出其他 prompt | 接手：`standby` + `suppress`。自己打 `/compact` 不算，因為它不觸發 `UserPromptSubmit`，見步驟 6 的已知縫 |
| `compacting` | 送出其他 prompt | 接手：`standby` + `suppress`。compact 已經在進行，之後的步驟不會做 |
| `waiting`(等帳號，可能很久) | 使用者回來並送出 prompt | prompt 可能排隊到 hook 結束，也可能與「繼續」都送出，agent 多收到一句「繼續」，影響很小 |
| `waiting` | kill 等待中的 hook | compact 的摘要已經完成，不受影響，只是不送「繼續」。`standby` + `suppress`，Claude Code 視為 non-blocking error。Esc 不適合，因為看起來會像 compact 失敗 *(使用者決定)* |
| `waiting` | 關閉 Claude Code | hook 收到 SIGHUP，或下一輪發現 `claude` 行程不在就結束，不送「繼續」 |
| `waiting` | 使用者回來，輸入框有草稿 | 送「繼續」之前的檢查發現草稿：`standby` + `suppress`，不送，草稿不受影響 |
| `continuing` | 送出自己的 prompt | 不是「繼續」的固定文字，視為接手：`standby` + `suppress` |
| 任何階段 | 關閉 session 後 resume | `SessionStart` 重置回 `standby`，`suppress`、`skip` 關閉 |
| 在 tmux 與 screen 之外 | 一切自動流程 | 準備停下之前就檢查後端，找不到就不進入，agent 不會被要求停下，statusline 說明原因。使用者自己打 `/compact` 與「繼續」 |

## 元件失效

| 失效的元件 | 後果 |
|------------|------|
| statusline | 看不到預算與狀態。流程仍會運作，因為 statusline 從不改狀態，只是 hint 檔是它寫的，用量會退回只有 cswap(見 hint 檔那一列) |
| cswap 無法使用 | helper 回報錯誤：預算未知，不會準備停下。既有閘門的行為不變(錯誤時略過這一輪的檢查)。已經在 `waiting` 時，等待函式回傳錯誤，略過等待直接送「繼續」 |
| hint 檔不存在 | 用量只有 cswap 的數字，可能偏舊，預算偏高估。仍然運作 |
| `PostToolUse` 沒有在 controller 的呼叫上觸發，或完成行是 subagent 寫的 | 偵測不到 task 完成：沒有預算，不會準備停下。退回今天的行為，只有 97/99 的閘門 |
| ledger 格式改變 | 同上，偵測不到完成 |
| agent 忽略暫停指示，或沒有寫標記 | `Stop` 沒有標記：維持 `armed`，不 compact。下次 task 完成時再注入一次。statusline 顯示準備停下，閘門最後仍會切換帳號 |
| agent 寫了標記但同時在提問 | 照常 compact，指示要求保留未回覆的問題 |
| 暫停指示在 agent 讀到之前，下一個 task 已經開始(controller 同一批呼叫又派出下一個 implementer) | 會多做一個 task，預算有 3 個 task 的餘裕，影響有限 |
| `idle_prompt` 一直沒來(使用者在打字，或 Claude Code 在等額度 reset) | 停在 `stopped`，逾時後退回 `standby` |
| 送鍵後端失敗(tmux server 不在了，screen session 不見了) | 鍵沒送出，沒被 `PreCompact` 確認，120 秒後 `standby` + `suppress` |
| 鍵送了但 Enter 遺失 | 同上 |
| compact 失敗(沒有東西可 compact，或出錯) | 可能沒有 `PostCompact`：900 秒後 `standby` + `suppress` |
| compact 成功但 `PostCompact` 沒觸發 | 同上。agent 停在摘要後，沒有切換帳號也沒有「繼續」，使用者回來自己繼續。閘門仍保護 |
| 切換帳號失敗，或挑帳號沒有挑到 | 跳過切換，等閘門回報有可用帳號後才送「繼續」(沿用閘門邏輯)。預算仍 ≤3 時，等到窗口 reset 或出現更充裕的帳號 |
| `/tmp` 被清掉 | 所有狀態與歷史消失：`standby`，沒有歷史所以預算未知，直到累積新的數字 |
| 新 hook 檔本身壞掉 | 既有閘門與 turn stamp 不受影響(它們在不同的檔案，只共用函式庫)。函式庫壞掉則閘門、新 hook 與 statusline 都受影響，所以函式庫要有測試 |

## 已知取捨

1. 預算是粗略估計。一個 task 比平均貴很多時，仍然可能撞到門檻。這時閘門像今天一樣切換帳號，只是沒有 compact
2. 同一帳號上有其他 session 時，消耗被高估，所以暫停會偏早
3. 標記依賴 agent 遵守。不遵守時狀態維持 `armed`，什麼都不送，使用者從 statusline 看得到
4. 不在 tmux 與 screen 裡的 session 只有警告，連暫停都不會要求
5. `idle_prompt` 只保證「60 秒沒打字」，使用者接受 60 秒就夠，因為 statusline 早就警告過了 *(使用者決定)*
6. `suppress` 開著的期間，自動準備停下關閉，直到帳號或窗口改變。使用者隨時可以重新打開
7. 暫停指示可能晚一步送到，agent 會多做一個 task
8. 有 `/loop` 或週期性 cron 的 session，`session_crons` 永遠不是空的，所以永遠不會自動 compact，停在 `armed`，只剩既有閘門的保護。這是刻意的，因為這種 session 本來就會被定時叫醒，送 `/compact` 會跟它搶 *(作者的決定)*
9. compact 後預算仍 ≤3 時會等到窗口 reset，7 天窗口可能等好幾天，那段時間剩下的額度也用不到。使用者接受，因為 7 天門檻已經設到 99，到這裡也沒有帳號可用 *(使用者決定)*

**重新檢視的條件**：compact 在使用者正在讀或正在打字時觸發，或閘門在預估「還夠」的 task 中途被撞到，或 Claude Code 新增支援從 hook compact 的方式。

## 保留的行為

- `hwap-helper.sh` 的預設輸出(一個 token，沒有結尾換行)與 `--with-usage` 的第二行，以及每次閘門迭代一次 `cswap list --json`。statusline 為了算預算，每次繪製可以多呼叫 helper 的新模式，多打 cswap 可以接受 *(使用者決定)*
- 閘門 hook 的等待、緩衝、hold 檔與重試行為
- 使用者自己打的 `/compact`：在待命時完全不受影響，不加指示、不切換帳號、不送鍵
- statusline 現在顯示的一切
- 沒有 ledger 時，自動流程完全不啟動，statusline 也不會多出任何東西。`claude` 啟動器與 turn stamp 位置的改動與 ledger 無關，這兩件事對所有互動式 session 都生效

## 待驗證

- `Stop` 在 agent 以純文字問題結束一輪，或等權限核准時是否觸發(`AskUserQuestion` 已實測：不觸發)
- 打字會讓 `idle_prompt` 不發出。打字後清掉就不會有 `idle_prompt`(此時流程等到逾時，可接受)
- `UserPromptSubmit` 在 agent 工作中打的 prompt 是送出當下還是輪到時才觸發，以及它對用鍵送出的「繼續」是否觸發(`/compact` 已確認不觸發)
- 使用者指令(skill)的 prompt 文字在 `UserPromptSubmit` 的 `prompt` 欄位長什麼樣子(是否已展開)
- 用鍵送出的 `/compact` 在 `PreCompact` 的 `trigger` 是 `manual`
- `Stop` 的 `last_assistant_message` 是否含有標記那一行
- hook 與 statusline 行程看得到 `$TMUX_PANE`、`$STY`、`$WINDOW`，或 claude 行程的 `/proc/<pid>/environ` 看得到
- Max 20x 帳號的 tier 字串是不是 `default_claude_max_20x`，以及 Max 帳號的 7 天倍率
- subagent-driven-development 的 controller 寫完成行時，`tool_input` 確實含有 `progress.md`(例如 shell 附加時是否用變數藏住路徑)
- `PostCompact` 之後馬上送的鍵是否落在準備好的輸入框
- Claude Code 建議下一個 prompt 時，輸入框的畫面與游標位置是不是 `❯ |placeholder`，此時送出文字是否取代 placeholder，Enter 送出的是我們的文字而不是建議
- screen `-Q info` 在 attached 的 session、以及有 UTF-8 寬字元時回報的游標座標是否正確
- `❯` 後面是不換行空白(U+00A0)，這個標記在 Claude Code 版本更新後是否改變
- 在 `PostCompact` 內等待閘門(阻塞)是否可行，等待期間 statusline 是否仍會重繪、stderr 是否在 hook 執行中就顯示，以及 hook 被 kill 時 Claude Code 是否視為 non-blocking error
- 同一個事件的兩個 hook 是否平行執行
- `claude` 函式與 screen：`/exit` 結束 screen session，換掉 escape 鍵之後 detach 仍可用
- context 滿了的 auto-compact 時，暫停指示是否真的不在摘要裡

## 留給實作者

- 兩個使用者指令的名稱、`claude` 函式要直接放行的參數清單、screen 的 escape 鍵要換成哪一個
- 怎麼找到 `claude` 行程給 `/proc` 使用，以及 screen session 不重複的名稱
- 輸入框檢查的實作細節：怎麼從畫面找出輸入框的範圍、是否加暗色屬性檢查、找不到時 statusline 怎麼顯示
- 狀態檔與歷史檔的格式(需要原子寫入、讀改寫時持有 `flock`、能被 shell 讀取)
- 是擴充 `install_hooks.bash` 支援 matcher，還是在腳本裡過濾
- helper 裡 jq 與 Python 兩條路徑保持一致
- 驗證：每個事件用模擬輸入測新 hook(每一條狀態轉換、`skip` 時不送、不是我們送的 compact 設 `suppress`、帳號或窗口改變時抑制結束)，用假的 tmux 與 screen 後端，既有的 helper 與 statusline scratchpad 測試維持通過，`ansible-lint`、`--syntax-check`，以及 `CLAUDE.md` 的 Docker 兩次執行流程
