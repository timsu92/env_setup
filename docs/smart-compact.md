# smart compact 的設計

## 先在舊帳號 compact 再切帳號，可以省下重讀整段 context 的用量

帳號是整台機器共用的，所以一個 session 切帳號，同一台機器上所有 session 都跟著換。切過去之後新帳號沒有 prompt cache，下一次請求要全價重讀整段 context。smart compact 的做法是先讓 session 在舊帳號上 compact (cache 還熱，便宜)，compact 完才切帳號，再自動送「繼續」讓 agent 依摘要接著做。

一個 session 從進入準備階段到回到待命的過程叫做**流程**，流程有兩種：

- **計畫切換**：依預算 (目前帳號還能做幾個 task) 預先安排。等 agent 做完手上的 task 自己停下，使用者離開約 60 秒後才送 `/compact`，使用者可以中途接手或取消
- **強制切換**：帳號用量已經到 gate 的門檻 (5 小時窗口 97%、7 天窗口 99%)，而且有別的帳號可以切。agent 在下一個 tool 事件就被要求停下，使用者不能取消

兩種流程共用後半段 (compact、挑帳號、等帳號可用、送「繼續」)。帳號全部用完又沒有帳號可切時，同一支 hook 也負責暫停 agent，直到有帳號可用，這叫 **gate**。

這份文件以故事組織，每個故事照時間順序說明流程在哪個 phase、哪個 hook 事件讓它前進、hook 做了什麼 (注入的文字、送出的按鍵、有沒有擋下)，以及 statusline 上看得到什麼。所有內容以 worktree `feat/51-smart-compact-merge` 的程式碼為準，跟 spec 不一致的地方會另外註明。

## 登場角色

### 程式與檔案

- **entry hook**：`hooks/smart-compact.sh`，是 `settings.json` 裡唯一註冊的 script。它把同一份 stdin 交給兩個流程 script 平行執行，`PreToolUse` 只跑強制流程，`Notification` 只跑計畫流程，其他事件兩個都跑。兩邊都印出 `additionalContext` 時合併成一個 JSON (強制的在前)
- **計畫流程**：`hooks/smart-compact-planned.sh`
- **強制流程**：`hooks/smart-compact-forced.sh`
- **共用函式庫**：`common-helpers.sh`，放常數、文字、狀態檔讀寫、鎖、逾時規則、gate、context 判斷、輸入框檢查與送鍵
- **helper**：`hwap-helper.sh`，唯一判斷「哪個帳號能用」的地方，只讀 `cswap list --json`，從不切換。gate 問它的預設模式 (回 `ok`、`switch <n>`、`wait <resume> <reset>`、`unmanaged` 或 `error:*`)，計畫流程問 `current` (目前帳號的用量與門檻)、`accounts` (每個帳號一行)、`planned` (compact 後要不要換到明顯更好的帳號)
- **註冊的事件**：`PreToolUse`、`PostToolUse`、`UserPromptSubmit`、`Stop`、`Notification`、`PreCompact`、`PostCompact`、`SessionStart`，其中 `PreToolUse`、`UserPromptSubmit`、`PostCompact` 的 timeout 是 691200 秒 (約 8 天)，因為它們可能要等帳號 reset。`SubagentStart`、`SubagentStop` 沒有註冊 (見 `tasks/smart-compact.yml`)

spec B 寫的是「兩支 hook 合併成一支、一個狀態機」，程式碼實際上是一個 entry 加兩個平行的流程程序，共用一個狀態檔與一把鎖 (B3 的執行紀錄記載這是使用者 2026-12-04 的決定)。

### 狀態檔用 phase 加上 kind 記錄流程

每個 session 一個狀態檔 `/tmp/claude-<uid>/<翻譯後的 path>/<session id>/smart-compact-state`，旁邊是鎖檔 `smart-compact-state.lock`。被擋下的 prompt 另外存在同目錄的 `smart-compact-prompt`。

- **phase**：流程目前在哪一步，可能的值如下
  - `standby`：待命，沒有流程
  - `armed`：計畫切換已要求 agent 做完這個 task 就停
  - `stopped`：agent 依要求停下了，等使用者離開 (`idle_prompt`)
  - `to-compact`：計畫流程已經打入 `/compact`，等它開始
  - `queued`：強制流程已經打入 `/compact`，等主 agent 這個回合結束
  - `stopping`：主 agent 已經 `Stop`，等排隊的 `/compact` 開始
  - `compacting`：compact 進行中 (兩種流程共用)
  - `waiting`：compact 完，正在挑帳號或等帳號可用 (兩種流程共用)
  - `continuing`：計畫流程已經打入「繼續」，等它送達
- **kind**：這個 phase 屬於哪種流程，`planned` 或 `forced`，`standby` 時是空的。計畫流程把 `kind=forced` 的 phase 一律看成 `standby`，強制流程也只認 `kind=forced` 而且 phase 是 `queued`、`stopping`、`compacting`、`waiting` 的狀態 (`__planned_owns`、`__forced_owns`)。強制流程在自己的程式裡把 `standby` 叫做 `idle`
- **skip**：使用者用 `/smart-compact-skip` 要求這次計畫切換不要自動 compact。任何回到 `standby` 的轉換都會清掉它
- **suppress**：計畫流程被接手或逾時後設的抑制旗標，連同 `suppress_key`/`suppress_win`/`suppress_resets` 記下當時的帳號與窗口。只要目前的帳號與那個窗口的 reset 時間沒變 (誤差在 helper 的 3 秒容許內)，計畫流程就不再進入 `armed`，帳號換了或窗口 reset 了才解除
- **armed_key、armed_win、armed_resets**：進入 `armed` 時記下的帳號、預算依據的窗口與它的 reset 時間，之後設 suppress 時常從這裡複製
- **dirty**：使用者送出的 prompt 與 compact 的次數，讓下一筆用量紀錄重新當成基準
- **pending_inject**：subagent 的 tool call 觸發的注入 (`pause` 或 `cancel`)，留給主 agent 下一次 `PostToolUse` 帶出
- **stop_pending、interrupted、pc_pid**：強制流程專用。`stop_pending=1` 表示停下指示還沒送到主 agent，`interrupted=1` 表示主 agent 確實被打斷了 (compact 後要送「繼續」)，`pc_pid` 是正在等帳號的 `PostCompact` 程序
- **inputbox_fail**：最近一次輸入框檢查無法判斷 (`unsure`)

### 預算從 ledger 與歷史算出來

- **ledger**：superpowers 執行 plan 時寫的 `.superpowers/sdd/<plan>/progress.md`，每完成一個 task 多一行 `Task N: complete`。計畫流程只有在 tool 的 `tool_input` 提到 `progress.md` 或 `task-done` 時才去找它
- **歷史**：每個 repo 一個 `/tmp/claude-<uid>/<repo key>/smart-compact-history`，每完成一個 task 記一行用量，每個帳號留最新 20 行。兩次紀錄之間的百分比增加量除以完成的 task 數，就是每個 task 的消耗。中間有使用者說話或 compact (`dirty`)、換了帳號、窗口 reset 或換了 ledger 時，這一行只當新的基準
- **預算**：取最近 5 筆消耗的平均，算出到 gate 門檻之前還能做幾個 task，兩個窗口取較小的。目前帳號沒有紀錄時，借用其他帳號的紀錄並依方案倍數換算，再沒有就是未知 (`?`)

### hook 靠打字進輸入框來 compact 與送「繼續」

hook 不能執行 slash command，所以 smart compact 用 tmux 的 `send-keys` 或 screen 的 `stuff` 把 `/compact <摘要指示>` 或「繼續」打進 Claude Code 的輸入框。這需要 session 跑在 tmux 或 screen 裡 (launcher `claude-screen` 會把互動 session 包進 screen，VS Code 的終端機除外)。每次送鍵前先截取畫面判斷輸入框：

- `empty`：只有一行，游標在提示符號後面
- `placeholder`：同上，但框裡是 Claude Code 建議的灰字，打字會取代它
- `draft`：使用者打了字還沒送出
- `unsure`：找不到輸入框、讀不到游標，或 tmux 在 copy mode

只有 `empty` 與 `placeholder` 會送鍵。`SessionStart` (`startup`、`resume`、`clear`) 時 hook 會用 `systemMessage` 印出一行 `smart-compact: tmux mode`、`smart-compact: screen mode` 或 `smart-compact: disabled (not in tmux or screen)`。

### statusline 在第二行與第三行顯示流程

- **第二行的 `⏸  Paused, resuming in <時間>`**：helper 判斷帳號都用完 (`wait`) 時顯示，時間是最早 reset 的帳號加上 120 秒緩衝。gate 正在等的時候也會把預計恢復的時間寫進全機共用的 `/tmp/claude-<uid>/hwap-hold-until`，helper 已經說 `ok` 但緩衝還沒過完時，就從這個檔讀時間
- **第三行**：有可讀的 ledger 時格式是 `📋 <剩幾個 task> left · budget <預算> [<phase>]`，後面可能接 ` skip`、` suppressed`、` · no auto-compact: no tmux/screen` (預算 ≤ 4 而且沒有 tmux/screen)、` · input box check failed`。預算 ≤ 4 時整行變成橘色粗體。沒有 ledger 時只在 phase 不是 `standby` 時顯示 `[<phase>]` 與旗標。`standby` 與 `waiting` 都不加 phase 標籤，`waiting` 由 `⏸ Paused` 那一行說明。已經逾時的 phase 直接顯示成 `standby`，不必等 hook 下次執行

spec B 說第三行只在「等可用帳號」的 `waiting` 不加標籤，程式碼對所有 `waiting` 都不加，包括計畫流程還在問 `planned` 的那一小段。

## 1. 沒人看著時，計畫切換等 task 做完才停下，compact 完自動接著做

情境是 session 跑在 tmux 或 screen 裡，agent 依 superpowers 的 plan 一個 task 接一個做，使用者不在場，而這個 repo 的歷史已經有足夠的紀錄可以算預算。

**phase 變化**：`standby` → `armed` → `stopped` → `to-compact` → `compacting` → `waiting` → `continuing` → `standby`

1. **`standby`，記錄每個 task 的用量**：大多數 `PostToolUse` 走快速路徑，讀一次狀態檔就結束。agent 執行 `task-done` 或寫入 `progress.md` 時，計畫流程找到 ledger，數出 `Task N: complete` 的數量。數量比歷史裡最新一筆多，就是完成了一個 task，這時問 helper 的 `current`，在歷史加一行，算出預算。statusline 第三行顯示例如 `📋 5 left · budget 7`
2. **預算 ≤ 4，只有 statusline 警告**：第三行變成橘色粗體 (`SMART_COMPACT_WARN_TASKS`)。hook 這時不做任何事，「warn」不是一個 phase
3. **預算 ≤ 2，進入 `armed`**：某個 task 完成時 (`PostToolUse`)，如果預算 ≤ 2 (`SMART_COMPACT_ARM_TASKS`)、找得到 tmux/screen、suppress 不成立，而且 context 已經達到 200000 token (故事 6)，phase 變成 `armed`，記下 `armed_key`/`armed_win`/`armed_resets`。這個 `PostToolUse` 印出 `additionalContext`，內容是 `SMART_COMPACT_PAUSE_TEXT`，也就是「目前用量接近上限…請把當前 task 做完，不要開始下一個 task…完成後，在最後一則訊息的最後一行單獨寫上 `[[STOP_FOR_COMPACT]]`，然後停止」，並要求停下時不要留著 subagent、shell、timer、monitor、`/loop`。第三行顯示 `[armed]`。不擋下任何東西
4. **`armed` 期間持續重新評估**：之後每完成一個 task，預算仍 ≤ 2 就再注入一次暫停指示，因為使用者的 prompt 或 compact 可能讓 agent 忘了。主 agent 的每個 tool call 也會用不呼叫 cswap 的方式 (`~/.claude.json` 的帳號加上 statusline 寫的用量 hint 檔) 看帳號或窗口的 reset 有沒有變，有變就重新算預算。預算回到 > 4 (例如窗口 reset 了) 或 tmux/screen 不見了，就回到 `standby` 並注入 `SMART_COMPACT_CANCEL_TEXT`，也就是「用量已經恢復，不需要停下了…」。預算在 3 或 4 時維持 `armed` 但不再注入
5. **agent 停下，`armed` → `stopped`**：`Stop` 事件時，`last_assistant_message` 最後一個非空行去掉空白後等於 `[[STOP_FOR_COMPACT]]`，而且 `background_tasks` 與 `session_crons` 都是 `[]`，phase 變成 `stopped`，第三行顯示 `[stopped]`。少了標記或還有背景工作，就維持 `armed` (原本是 `stopped` 的話退回 `armed`)。`stopped` 之後 agent 只要又呼叫任何 tool (`PostToolUse`)，也退回 `armed`
6. **使用者離開約 60 秒，`stopped` → `to-compact`**：Claude Code 在回應結束、使用者約 60 秒沒打字時發出 `Notification` (`notification_type` 是 `idle_prompt`)。計畫流程先問 helper 的 `current`、`accounts` 算預算，最後才檢查輸入框 (讓檢查與送鍵之間沒有慢的步驟)。框是 `empty` 或 `placeholder` 時，phase 變成 `to-compact`，打入 `/compact ` 加上 `SMART_COMPACT_PLANNED_COMPACT_TEXT` 再按 Enter。這段摘要指示要求保留這幾個 task 發現的事、完成了什麼、每一個還在等使用者回答的問題，並說 compact 之後不用先回報，依摘要接著做下一個 task。第三行顯示 `[to-compact]`。如果這時預算已經 > 4 (窗口在等待期間 reset 了)，就不 compact，phase 改成 `continuing` 並直接打入「繼續」
7. **compact 開始，`to-compact` → `compacting`**：`PreCompact` 的 `trigger` 是 `manual` 時，計畫流程認定是自己送的 `/compact`，phase 變成 `compacting`，第三行顯示 `[compacting]`
8. **compact 完，`compacting` → `waiting`，挑帳號**：`PostCompact` 把 phase 改成 `waiting` (第三行沒有標籤)，然後問 helper 的 `planned`。helper 只在最好的候選帳號的資料不超過 660 秒、分數是目前帳號的 1.2 倍以上時回 `switch <n>`，分數是兩個窗口中較小的 `(100 − 百分比) × 方案倍數`。hook 執行 `cswap switch <n>`，再用 `accounts` 確認真的換過去了，失敗的帳號放進排除名單，改問下一個候選。`stay` 或錯誤就不切
9. **gate 確認帳號能用**：接著呼叫 gate。目前帳號能用就立刻通過，不再看預算 (B4 拿掉了 compact 後等預算的行為)。目前帳號已經用完而有別的帳號能用就切過去，全部用完就睡到最早的 reset (第二行出現 `⏸  Paused, resuming in …`，見故事 8)
10. **打入「繼續」，`waiting` → `continuing`**：再檢查一次輸入框，是 `empty` 或 `placeholder` 才把 phase 改成 `continuing` 並打入 `繼續` 加 Enter。第三行顯示 `[continuing]`
11. **「繼續」送達，`continuing` → `standby`**：`UserPromptSubmit` 的 `prompt` 剛好是 `繼續`，而 phase 是 `continuing`，計畫流程把它當成自己的訊息，回到 `standby` 並清掉 suppress。agent 依摘要接著做下一個 task

compact 後的 context 大約還有 83k 到 133k (system prompt、tool 定義、skill 清單都在)，低於 200000，所以下一個 task 完成時即使預算仍 ≤ 2 也不會馬上又進入 `armed`。context 再長到 200000 以上才會開始下一次計畫切換。這是 B4、B5 為了避免「每完成一個 task 就 compact 一次」而加上的保護 (測試列 `b4-loop-guard`)。

## 2. 帳號在 task 做到一半時到門檻，強制切換在下一個 tool 事件就停下

情境是主 agent 正在工作，目前帳號的 5 小時窗口到了 97% (或 7 天窗口到了 99%)，而有別的帳號可以用。

**phase 變化**：`standby` → `queued` → `stopping` → `compacting` → `waiting` → `standby`

1. **gate 發現要切換**：主 agent 下一次 `PreToolUse` 時，強制流程呼叫 gate，並要求它先別切 (`defer`)。helper 回 `switch <n>`，gate 回傳 5
2. **檢查能不能先 compact**：全部成立才啟動流程。context 達到 200000 (故事 6)、找得到 tmux/screen、計畫流程的 phase 是 `standby`、`armed` 或 `stopped`、輸入框是 `empty` 或 `placeholder`。任一項不成立就再呼叫一次不帶 `defer` 的 gate，當場 `cswap switch`，沒有 compact 也沒有流程
3. **`standby` → `queued`**：持鎖寫入 `phase=queued kind=forced interrupted=1`，然後打入 `/compact ` 加上 `SMART_COMPACT_FORCED_COMPACT_TEXT`。Claude Code 會把這個 `/compact` 排隊，等這個回合結束才執行，不會插在兩個 tool call 之間 (2026-11-19 的 spike 實測)。這個 `PreToolUse` 印出 `additionalContext`，內容是 `SMART_COMPACT_STOP_TEXT`，也就是「帳號用量已到上限…這個工具呼叫或這則訊息處理完就立刻停下，不要再呼叫任何工具…背景的 subagent 與 shell 可以繼續跑…compact 之後系統會叫你繼續」。這個 tool call 本身照常執行，不會被擋。第三行顯示 `[queued]`
4. **`queued` 期間一律放行**：之後的 `PreToolUse`、`UserPromptSubmit` 不跑 gate，也不再送第二次 `/compact`。`queued` 沒有逾時，因為一個很長的 tool call 可以讓這個回合拖很久
5. **主 agent 結束這個回合，`queued` → `stopping`**：`Stop` 事件時，強制流程不看標記，直接改成 `stopping`，第三行顯示 `[stopping]`。它也寫下 `turn_stop`，給 statusline 算回合時間
6. **compact 開始，`stopping` → `compacting`**：排隊的 `/compact` 約 0.1 秒後執行，`PreCompact` 把 phase 改成 `compacting`。`trigger` 是 `manual` 或 `auto` 都算數，因為不管是誰發起的，compact 的效果一樣
7. **compact 完，`compacting` → `waiting`**：`PostCompact` 記下自己的 PID 到 `pc_pid`，再呼叫一次 gate，這次不帶 `defer`，所以 helper 說 `switch <n>` 就當場切換並確認。全部帳號都用完時就在這裡等 (第二行出現 `⏸  Paused`)。挑帳號用的是 gate 的規則 (分數最高的可用帳號，不看資料新舊)，不是計畫流程的 `planned` 查詢
8. **回到 `standby`，送「繼續」**：先把 phase 寫回 `standby`，讓接下來打入的文字不會撞到進行中的流程。因為 `interrupted=1`，輸入框是 `empty` 或 `placeholder` 時打入 `繼續`。框裡有草稿就不送，在 stderr 留下 `smart-compact: account switched after compact; 繼續 not sent (input box: draft)`。這個「繼續」經過計畫流程的 `UserPromptSubmit` 時，phase 已經是 `standby`，所以只當成一般 prompt，`dirty` 加 1

### 由使用者的 prompt 觸發時，prompt 被擋下，切完帳號後自動送出

如果是使用者送出 prompt 時 (`UserPromptSubmit`) gate 發現要切換，步驟 2 的條件成立就把 prompt 原文存進 `smart-compact-prompt`，打入 `/compact`，再輸出 `{"decision":"block","reason":…}`，理由是 `SMART_COMPACT_BLOCK_REASON`，也就是「帳號用量已到上限，系統先壓縮對話並切換帳號，完成後會自動送出這則 prompt」。Claude Code 會把被擋的 prompt 放回輸入框 (游標在文字尾端)，而這時 session 是閒著的，`/compact` 立刻執行，所以 phase 直接從 `queued` 跳到 `compacting`，不經過 `stopping`。被擋的 prompt 不算一個回合，不寫 `turn_start`。

compact 完、帳號可用之後，`PostCompact` 依輸入框決定怎麼送出這則 prompt：

- **框是 `draft` 而且內容相同**：只按 Enter。內容相同指框內文字去掉所有空白後等於存下的 prompt，只有 tmux 能比對
- **框是空的而 prompt 只有一行**：框是 `empty` 或 `placeholder` 時把它打進去再按 Enter
- **其他情況**：內容不同、screen 的草稿、多行 prompt 而框是空的、`unsure` 都不送，stderr 留下 `the blocked prompt was not resubmitted (input box: …)`

### 由 handback 觸發時不擋，只要求停下

背景 subagent 的回報 (`<agent-message ` 開頭) 或背景 shell 的完成通知 (`<task-notification>` 開頭) 也會觸發主 agent 的 `UserPromptSubmit`。這種 prompt 不能擋，否則結果會遺失，所以強制流程只把 `SMART_COMPACT_STOP_TEXT` 當成 `UserPromptSubmit` 的 `additionalContext` 送出，並設 `interrupted=1`，之後跟主 agent 的 tool call 觸發一樣。

## 3. 計畫切換準備到一半時帳號到門檻，直接升級成強制切換

情境是計畫流程已經在 `armed` (agent 正在做最後一個 task) 或 `stopped` (agent 已經停下，在等 `idle_prompt`)，這時帳號用量到了門檻。

**phase 變化**：`armed` 或 `stopped` → `queued` (kind 從 `planned` 變成 `forced`) → 之後同故事 2

1. **升級的觸發**：`armed` 時通常是主 agent 的下一個 `PreToolUse`。`stopped` 時主 agent 已經不呼叫 tool，所以只可能是使用者的 prompt 或 handback (`UserPromptSubmit`)
2. **升級在同一次寫入完成**：強制流程的啟動條件 (故事 2 步驟 2) 允許計畫流程的 `armed` 與 `stopped`。持鎖重讀確認之後，同一次寫入把 phase 改成 `queued`、`kind=forced`，並且：
   - 設 `suppress=1`，`suppress_*` 從 `armed_*` 複製，所以流程結束後計畫流程不會在同一個帳號、同一個窗口上馬上又進入 `armed`
   - `skip` 清成 0，跟其他接手一樣
   - 清掉 `pending_inject`，因為還沒送出的暫停或取消指示跟馬上要送的停下指示互相矛盾
3. **停下指示取代暫停指示**：主 agent 的 `PreToolUse` 觸發時，輸出 `SMART_COMPACT_STOP_TEXT`，agent 不必再把 task 做完，也不必寫 `[[STOP_FOR_COMPACT]]`。計畫流程的 `Stop` 看到的 phase 屬於強制流程 (讀成 `standby`)，所以有沒有標記都不動作。使用者的 prompt 觸發時照故事 2 擋下並保存。從 `stopped` 由使用者 prompt 升級時，計畫流程的 `UserPromptSubmit` 同時也會接手 (故事 4)，兩個流程誰先拿到鎖結果都一樣
4. **之後同故事 2**：`queued` → `stopping` → `compacting` → `waiting` → `standby`，切帳號由 gate 決定。結束時 phase 是 `standby` 而 `suppress=1`。換到新帳號之後 suppress 不再成立，下一次 task 完成時就會解除

這個升級取代了舊版 hwap 替 ideal-compact 設 `skip` 的做法。

### 不能升級時直接切帳號，計畫流程維持原狀

- **打不進 `/compact`**：送鍵失敗時，把升級改過的欄位放回原值 (只在檔案仍是這次寫入的 `queued` 時)，然後直接切帳號。如果這期間使用者下了 `/smart-compact-skip`，那個 skip 會保留
- **context 不到 200000**：不升級，直接切帳號，計畫流程留在 `armed` 或 `stopped`。換到新帳號之後，`armed` 的重新評估多半會算出預算 > 4，於是回到 `standby` 並注入取消指示 (測試列 `up-below-threshold-*`)
- **計畫流程已經在 `to-compact`、`compacting`、`waiting`、`continuing`**：它自己的 compact 已經在排隊、進行或剛結束，`PostCompact` 會自己挑帳號，所以強制流程不啟動，gate 直接切換。這時切的帳號可能跟計畫流程 `planned` 查詢挑的不同，最壞是多切一次

## 4. 使用者在不同時間點介入，計畫切換讓開，強制切換不讓

### 計畫切換只在 agent 停下之後把使用者的 prompt 當成接手

- **`armed` 時說話不會取消流程**：使用者送出的一般 prompt (`UserPromptSubmit`) 只讓 `dirty` 加 1，phase 維持 `armed`，第三行也不變。使用者通常只是補充一句話，不是要接手。agent 可能因此改做別的事而忘了要停，這由「每完成一個 task 就再注入一次暫停指示」補上。已經排隊的 `pending_inject` 也保留 (這是 B4 改的行為，之前 `armed` 時任何 prompt 都會退出)
- **`stopped` 時說話代表接手**：一般 prompt 讓流程回到 `standby` 並設 suppress。suppress 記下的窗口優先用當下重新算的預算依據的窗口，算不出來才用 `armed_*`。第三行變成 `📋 … suppressed`，agent 照常回應這則 prompt。之後同一個帳號、同一個窗口都不會再進入 `armed`
- **`stopped` 時輸入框有草稿**：`idle_prompt` 只保證回應結束後沒有再打字，不保證框是空的 (回應結束前就打好的草稿會留著)。檢查到 `draft` 時視為使用者接手，回到 `standby` 並設 suppress，什麼都不送。檢查到 `unsure` 時同樣接手，另外設 `inputbox_fail=1`，第三行多出 ` · input box check failed`，直到下一次檢查成功才清掉
- **`stopped` 時打了字又刪掉**：打字應該會讓 `idle_prompt` 不發出 (舊 spec 列為未驗證)，於是流程等到 `stopped` 逾時 (900 秒)，回到 `standby` 並設 suppress
- **`to-compact` 時說話**：接手，回到 `standby` 並設 suppress。已經送出的 `/compact` 可能照樣執行，但 `PreCompact` 時 phase 已經是 `standby`，只讓 `dirty` 加 1，`PostCompact` 也不動作，所以不切帳號、不送「繼續」
- **`compacting` 時說話**：同上，接手，`PostCompact` 什麼都不做
- **`waiting` 時說話**：接手。`PostCompact` 每次睡醒、每次切換前都會檢查 phase 是不是還是自己的 `waiting`，發現不是就結束，不送任何東西。如果 `planned` 查詢的切換已經做了，帳號就留在新帳號上
- **`continuing` 時說話**：使用者的 prompt 不是 `繼續` 本身，所以算接手，回到 `standby` 並設 suppress。使用者自己打 `繼續` 也只在 `continuing` 時才會被當成系統的訊息
- **使用者自己 `/compact`，或 Claude Code 的 auto-compact**：計畫流程在 `to-compact` 以外的非 `standby` phase 遇到 `PreCompact` 就接手。`to-compact` 時的 `manual` compact 一律當成自己送的，因為 hook 分不出是誰打的

handback (`<agent-message `、`<task-notification>`) 不是使用者說話，計畫流程完全不理會，連 `dirty` 都不加。

### 兩個使用者指令只作用在計畫切換

- **`/smart-compact-skip`**：在任何 phase 都設 `skip=1`，第三行多出 ` skip`。它不取消暫停指示，agent 仍會做完 task 並停下，只是 `stopped` 時的 `idle_prompt` 不做任何事。之後的結果是使用者送 prompt 接手，或是 900 秒後 `stopped` 逾時，兩者都回到 `standby` 並設 suppress。skip 在任何回到 `standby` 的轉換都會清掉，包括強制流程結束時。在 `standby` 時預先下的 skip 會留到下一次計畫切換，因為進入 `armed` 不會清它
- **`/smart-compact-standby`**：`armed` 或 `stopped` 時回到 `standby`，同時清掉 `skip` 與 suppress。其他 phase 只清這兩個旗標，phase 不變。hook 不另外注入取消指示，而是由 skill 的內容告訴模型暫停已經取消。因為 suppress 也清了，下一個 task 完成時預算仍 ≤ 2 就會再進入 `armed`

這兩個指令的 skill 都設 `disable-model-invocation: true`，hook 認得 `prompt` 的第一個字是指令名稱，或內含 `<!-- smart-compact:skip -->`、`<!-- smart-compact:standby -->` 標記。舊的 `/ideal-compact-*` 現在只是一般 prompt。

### 強制切換放行使用者的 prompt，但流程照樣進行

強制切換沒有使用者指令，使用者也不能取消它。

- **觸發的那則 prompt 被擋下**：見故事 2，切完帳號後自動送出
- **`queued`、`stopping`、`compacting` 時說話**：prompt 照常送出，不跑 gate，也不擋。如果還有沒送到主 agent 的停下指示 (`stop_pending=1`)，就跟著這次 `UserPromptSubmit` 送出。計畫流程這邊只讓 `dirty` 加 1
- **`waiting` 時說話**：`UserPromptSubmit` 照沒有流程時一樣跑完整的 gate (不帶 `defer`)，帳號都用完就在這裡一起等，有可切的帳號就直接切。舊 spec 的理由是剛 compact 完，直接切幾乎不花錢。這時 `PostCompact` 仍在等，等到帳號可用後如果 `interrupted=1` 而輸入框是空的，還是會再打入一次「繼續」，跟使用者自己的 prompt 疊在一起。測試沒有覆蓋這個組合
- **gate 正在睡 (故事 8)**：被擋住的是那一次 `PreToolUse` 或 `UserPromptSubmit` 的 hook。之後送出的 prompt 觸發自己的 `UserPromptSubmit` 時，也會跑自己的 gate 一起等

### 結束等待的方法是 kill

正在等帳號的 `PostCompact` 收到 SIGTERM 或 SIGHUP (entry 會轉給還活著的流程) 時立刻結束，以 1 退出，不送任何東西。計畫流程回到 `standby` 並設 suppress，強制流程回到 `standby`。gate 的 `PreToolUse`/`UserPromptSubmit` 被 kill 時則什麼都不寫。

## 5. subagent 只觸發 tool 事件，能啟動流程與進入 `armed`，但不能讓流程停下

以下都從程式碼確認，事件是否觸發的部分依據 2026-11-19 的 spike (Claude Code 2.1.328，記錄在 `docs/superpowers/specs/2026-11-19-hwap-compact-before-switch-design.md`)，我沒有在目前版本的 Claude Code 上重新驗證。

### subagent 只觸發 tool 事件與 handback

- **`PreToolUse`、`PostToolUse`**：subagent 的每個 tool call 都會觸發，輸入帶有 `agent_id`。兩個流程都用「輸入有沒有 `agent_id`」區分主 agent 與 subagent (`smart-compact-planned.sh` 的 `__on_post_tool_use`，`smart-compact-forced.sh` 的 `__hw_deliver_stop`、`__on_pre_tool_use`、`__on_post_tool_use`)
- **`Stop`**：只在主 agent 回應結束時觸發。subagent 結束觸發的是 `SubagentStop`，而這個事件沒有註冊。compact 本身也會觸發一次 `SubagentStop` (摘要用的 agent)，同樣不會進到 hook
- **`UserPromptSubmit`**：subagent 回報結果 (`<agent-message `) 與背景 shell 結束 (`<task-notification>`) 會以主 agent 的 `UserPromptSubmit` 進來，兩個流程都用 `__is_handback` 辨認
- **`Notification`、`PreCompact`、`PostCompact`、`SessionStart`**：屬於整個 session，跟 subagent 無關
- spike 也發現 Agent tool 一律在背景執行，即使要求前景也一樣，所以主 agent 不會被 subagent 卡住而無法 `Stop`

### 在計畫流程裡 subagent 能進入 `armed`，但不能進入 `stopped`

- **能偵測 task 完成、能進入 `armed`**：subagent 的 `PostToolUse` 一樣會找 ledger、記錄歷史、算預算，預算 ≤ 2 時一樣進入 `armed`。但 subagent 的 tool call 沒辦法把文字帶給主 agent，所以暫停指示存成 `pending_inject=pause`，等主 agent 下一次 `PostToolUse` 時，phase 仍是 `armed` 才送出。取消指示也一樣存成 `cancel`，送出時 phase 必須是 `standby`，不符合就丟掉
- **不做帳號變化的重新評估**：`armed` 期間「帳號或 reset 變了就重算」只在主 agent 的 tool call 上做
- **會把 `stopped` 退回 `armed`**：`stopped` 時任何 `PostToolUse` 都退回 `armed`，不分主 agent 或 subagent。實際上很少發生，因為進入 `stopped` 要求 `background_tasks` 是空的
- **不能讓流程進入 `stopped`**：標記只從 `Stop` 的 `last_assistant_message` 檢查，subagent 在最後一則訊息寫 `[[STOP_FOR_COMPACT]]` 也沒有作用。而且只要有背景 subagent 在跑，主 agent 的 `Stop` 就因為 `background_tasks` 不是空的而不會進入 `stopped`，所以暫停指示要求 agent 先等它們跑完

### 在強制流程裡 subagent 能啟動流程，停下指示留給主 agent

- **能啟動流程，但不會被告知**：subagent 的 `PreToolUse` 遇到 gate 要切換時，條件成立一樣進入 `queued` 並打入 `/compact`，但不輸出停下指示 (subagent 照常做事)，改設 `stop_pending=1`。主 agent 下一次 `PreToolUse`、`PostToolUse` 或 handback 的 `UserPromptSubmit` 帶出 `SMART_COMPACT_STOP_TEXT`，並設 `interrupted=1`
- **主 agent 原本閒著時，compact 後不送「繼續」**：主 agent 正在等背景工作時，沒有 tool 事件可以帶出指示，`/compact` 在 session 閒著時立刻執行，`interrupted` 保持 0。compact 後強制流程什麼都不打，背景 subagent 跨過 compact 繼續跑，它的 handback 會叫醒主 agent
- **`queued`、`stopping`、`compacting` 時一律放行**：subagent 的 tool call 不跑 gate
- **subagent 的 tool call 不會被當成 compact 失敗**：`compacting` 時主 agent 呼叫 tool 代表 compact 失敗 (不會有 `PostCompact`)，強制流程回到 `standby` 再跑 gate。subagent 的 tool call 不算，因為背景 subagent 在 compact 期間照樣會跑
- **`waiting` 時跑完整的 gate**：subagent 的 tool call 可能在這裡等帳號，或直接切換

### context 不算 subagent 的紀錄

`__context_ready` 從 transcript 的尾端往回找主對話最後一筆 assistant 紀錄 (`"type":"assistant"`，而且 `isSidechain` 不是 `true`)，把 `message.usage` 的 `input_tokens`、`cache_read_input_tokens`、`cache_creation_input_tokens` 加起來。`isSidechain: true` 的紀錄 (B5 的 plan 記載 subagent 的紀錄會出現在主 transcript 的尾端，用量很大) 直接跳過，所以一個讀了很多檔案的 subagent 不會讓主對話看起來超過 200000。三個欄位加起來是 0 的紀錄 (Claude Code 自己寫的 `<synthetic>` 訊息，例如撞到用量上限的錯誤) 也跳過。

## 6. context 不到 200000 的 session 不參與，強制切換直接切帳號

compact 後的 context 本來就還有約 83k 到 133k，context 不到 200000 時 compact 省下的重讀量很少，不值得讓 agent 停下。所以兩種流程開始之前都問 `__context_ready` (門檻 `SMART_COMPACT_MIN_CONTEXT`)：

- **計畫切換不進入 `armed`**：task 完成、預算 ≤ 2、有 tmux/screen，但 context 不足時維持 `standby`，什麼都不注入。第三行仍然顯示橘色的預算，只是沒有 `[armed]`。這個檢查只用在進入 `armed`，已經 `armed` 之後 context 變小 (不可能自然變小，除非 compact 了，而 compact 會讓計畫流程接手) 也不會取消
- **強制切換直接切帳號**：gate 第一次回 `switch <n>` 之後，`__hw_start` 第一個檢查就是 context，不足就不啟動流程，再呼叫一次 gate 當場 `cswap switch`。沒有 `/compact`、沒有停下指示，使用者的 prompt 也不擋，第三行不出現 phase。agent 在新帳號上繼續工作，下一次請求全價重讀這段不長的 context
- **不升級**：計畫流程在 `armed` 或 `stopped` 時也一樣，context 不足就不升級，直接切帳號 (故事 3)

邊界情況：

- **剛 compact 完**：最後一個 `compact_boundary` 之後還沒有 assistant 紀錄，視為小於門檻。這也避免 `/compact` 回「Not enough messages to compact」之後 `PreCompact` 有觸發而 `PostCompact` 不會來，流程卡在 `compacting`
- **全新 session**：檔案讀得到但沒有任何 assistant 紀錄，視為小於門檻
- **剛好 200000**：達到門檻 (`>=`)
- **讀不到 transcript**：檔案不存在、讀不到、缺 `tac`/`grep` 等工具、jq 與 python3 都沒有，或 parser 印出看不懂的東西，都視為達到門檻，也就是 B5 之前的行為。這時故事 1 最後提到的保護就失效了，計畫切換可能每完成一個 task 就 compact 一次 (B5 執行紀錄記載，沒有另外處理)

## 7. 出錯與少見的情況大多靠逾時回到 `standby`

### compact 一直沒完成時，逾時讓流程回到 `standby`

| phase | 逾時 | 逾時後 |
|---|---|---|
| 計畫的 `to-compact`、`continuing` | 120 秒 (`SMART_COMPACT_SENT_TTL_SEC`) | `standby`，suppress 從 `armed_*` 複製 |
| 計畫的 `compacting` | 900 秒 (`SMART_COMPACT_COMPACT_TTL_SEC`) | 同上 |
| 計畫的 `stopped` | 900 秒 (`SMART_COMPACT_STOPPED_TTL_SEC`) | 同上 |
| 強制的 `stopping` | 120 秒 (`SMART_COMPACT_STOPPING_TTL_SEC`) | `standby`，刪掉保存的 prompt |
| 強制的 `compacting` | 900 秒 | 同上 |
| 強制的 `waiting` | `pc_pid` 那個程序已經不在 | 同上 |

逾時是在下一個 hook 事件開頭才檢查並寫回檔案的 (計畫流程的 `PostToolUse` 快速路徑與強制流程的 `PostToolUse` 不檢查)。statusline 用同一套規則 (`__phase_display`)，所以逾時的 phase 在畫面上馬上顯示成 `standby`，不用等事件。`armed` 與強制的 `queued` 沒有逾時，因為 `armed` 由預算或使用者結束，而 `queued` 在這個回合的 `Stop` 變成 `stopping` 之後才開始計時。另外強制流程在 `compacting` 時看到主 agent 呼叫 tool，就判定 compact 失敗，立刻回到 `standby` 並照常跑 gate。

### `PostCompact` 程序被殺掉時，強制流程會恢復，計畫流程會卡在 `waiting`

- **SIGTERM、SIGHUP**：見故事 4，兩個流程都會清理
- **SIGKILL**：不會執行任何 trap。強制流程記了 `pc_pid`，下一個事件發現那個程序不在了就回到 `standby`。計畫流程的 `waiting` 沒有逾時、也沒有記 PID，所以會一直停在 `waiting`，直到使用者送出 prompt、發生 compact 或 `SessionStart`。這段時間 agent 不會收到「繼續」，強制流程也不能升級它 (只會直接切帳號)，而第三行對 `waiting` 不加標籤，畫面上看不出來
- **claude 本身結束**：兩個流程等待時都會檢查 claude 程序還在不在 (`__proc_claude_alive`)，不在就停止等待，不送任何東西

### 讀不到 transcript 時當成 context 夠大

見故事 6。

### 沒有 tmux/screen 時不會自動 compact

- 計畫切換永遠不進入 `armed`。已經 `armed` 時發現後端不見了，回到 `standby` 並注入取消指示。`stopped` 或 `waiting` 時發現沒有後端，就當成使用者接手
- 強制切換直接切帳號，跟沒有 smart compact 之前一樣
- `SessionStart` 印出 `smart-compact: disabled (not in tmux or screen)`，VS Code 的終端機是 `disabled (VS Code terminal)`。headless 的 claude (`-p`、`--print`) 沒有輸入框，視為沒有後端，也不印這行
- 有 ledger 而預算 ≤ 4 時，第三行多出 ` · no auto-compact: no tmux/screen`

### 輸入框判斷不了時寧可不送

- **計畫流程**：在 `idle_prompt` 或 compact 後送鍵前遇到 `unsure` 時接手 (回到 `standby` 並設 suppress)，同時設 `inputbox_fail=1`，第三行顯示 ` · input box check failed`。遇到 `draft` 也接手，但不設這個旗標
- **強制流程**：啟動前遇到 `draft` 或 `unsure` 就不啟動，直接切帳號。compact 後要送「繼續」或重送 prompt 時遇到草稿也不送，只在 stderr 留一行說明
- **screen 的 copy mode**：偵測不到，鍵送進去會遺失，只能等逾時

### 切帳號失敗時換下一個候選，不會無限重試

- `__switch_to` 看 `cswap switch` 的結束碼，再用 helper 的 `accounts` 確認目標真的變成 active，兩者都成立才算成功。`cswap switch` 最多 30 秒，忽略 TERM 再 5 秒後強制結束
- 失敗的帳號進入這次等待的排除名單，之後問 helper 都帶 `--exclude`，helper 改提下一個候選。計畫流程的 `PostCompact` 讓 `planned` 查詢與 gate 共用同一份名單
- 剛切成功的帳號 helper 又提一次，視為沒生效，也加進名單。helper 提了名單上的帳號 (表示它不理會 `--exclude`) 時，gate 放棄這次判斷，照 helper 錯誤處理
- stderr 會出現 `smart-compact: switching to account <n> failed …` 或 `… did not take effect`
- **helper 出錯**：`cswap list` 超過 30 秒或輸出看不懂時，gate 印出 `smart-compact: cswap check failed (…); skipping rate-limit gate for this turn`，放行這個回合。在 `PreToolUse`/`UserPromptSubmit` 以結束碼 1 結束 (non-blocking error，用 2 的話 Claude Code 會中止這個回合)，在 `PostCompact` 則照常送「繼續」。statusline 第二行顯示 `⚠ hwap error:<原因>`
- **目前登入的帳號不是 cswap 管的**：helper 回 `unmanaged` 時，gate 執行一次 `cswap add` 把它納管，成功就重新判斷。失敗或逾時就放行，在 stderr 提示手動執行，600 秒內不再嘗試。statusline 顯示 `⚠ not managed by cswap: run cswap add`

### session 重開時兩個流程都歸零

`SessionStart` 的 `source` 是 `startup`、`resume` 或 `clear` 時，計畫流程回到 `standby` 並清掉 `skip`、suppress、ledger 與已數過的 task 數 (`dirty` 保留，它記的是已經發生的事)，強制流程回到 `standby` 並刪掉保存的 prompt。`source` 是 `compact` 時不動作，因為那是流程自己造成的。

### 部署新版本時要重開所有 Claude Code session

- role 依序部署三支 script 與兩個 skill、刪掉舊的 `ideal-compact-*` skill、從 `settings.json` 移除舊的兩支 hook 的註冊、刪掉舊 script，再註冊新的 entry。第二次執行不會再有變更
- 已經在跑的 session 如果還用啟動時讀到的舊 hook 設定，每個事件都會找不到舊 script，gate 也跟著失效 (B2 執行紀錄)
- 部署當下還在跑的舊 hook 程序 (例如正在等帳號的 `PostCompact`) 會用舊程式碼讀寫舊的狀態檔，仍然可能切帳號、送「繼續」。spec 說「部署時正在進行的舊流程會中斷，回到待命」，這只對新的 hook 呼叫成立 (B3 執行紀錄)
- 新版本不讀舊的 `ideal-compact-state`、`hwap-compact-state`，也不刪它們，舊檔留在 `/tmp` 直到重開機。歷史檔改名成 `smart-compact-history`，所以升級後第三行的預算會顯示 `?`，要重新累積幾個 task 才會有數字，第一次計畫切換也要等到那時

## 8. gate 單獨運作時，帳號全部用完就讓 agent 停在 hook 裡等

沒有流程在跑、目前帳號用完、而且沒有別的帳號能用時，不會有 compact，也沒有 phase，只有 gate。

1. **擋住的是 hook 本身**：主 agent 或 subagent 的 `PreToolUse`，或使用者的 `UserPromptSubmit`，強制流程呼叫 gate，helper 回 `wait <resume> <reset>`。gate 不拒絕 (從不輸出 deny 或 exit 2)，而是在 hook 裡睡，所以那個 tool call 或 prompt 就停在那裡。timeout 是 691200 秒，足以撐過 7 天窗口的最壞情況
2. **每 2 分鐘重新問一次**：每一圈都重新問 helper，最多睡 120 秒，所以帳號被 enable、新加了帳號或提早 reset 都能很快發現。所有帳號都不知道何時 reset 時，helper 回 `wait <現在+300> 0`，gate 就睡滿這 300 秒再問
3. **statusline 顯示暫停**：第二行出現 `⏸  Paused, resuming in <時間>`。gate 每一圈都把 `<resume>` (reset 時間加 120 秒緩衝) 寫進 `/tmp/claude-<uid>/hwap-hold-until`，reset 剛過、cswap 已經說可以用但緩衝還沒過完時，statusline 靠這個檔繼續顯示
4. **reset 之後放行**：帳號在 reset 時間加上 120 秒緩衝之後才算恢復，因為 cswap 對用完的帳號大約 10 分鐘才重抓一次，剛 reset 時可能還回報舊的百分比。helper 回 `ok` 時清掉 hold 檔並放行。如果時間還沒到等待中的那個 reset，卻已經 `ok`，代表是別的帳號變得可以用了，就不必等緩衝
5. **等待途中出現可切的帳號**：helper 改回 `switch <n>` 時，因為 gate 帶著 `defer`，它回傳 5，強制流程照故事 2 檢查能不能先 compact，可以就啟動流程，不行就直接切
6. **回合計時不含等待**：強制流程在 gate 放行之後才寫 `turn_start`，所以等帳號的時間不算進 statusline 顯示的回合時間

計畫流程的 `PostCompact` 與強制流程的 `PostCompact` 也用同一個 gate 等帳號 (故事 1 步驟 9、故事 2 步驟 7)，差別只在它們不帶 `defer`，所以 helper 說 `switch <n>` 就當場切。

## 調整行為的常數集中在 `common-helpers.sh` 與 `hwap-helper.sh` 的開頭

| 常數 | 值 | 意義 | 位置 |
|---|---|---|---|
| `SMART_COMPACT_WARN_TASKS` | 4 | 預算 ≤ 這個數時 statusline 警告。`armed` 時預算超過它就取消，`idle_prompt` 時超過它就不 compact 直接送「繼續」 | `common-helpers.sh` |
| `SMART_COMPACT_ARM_TASKS` | 2 | 預算 ≤ 這個數時進入 `armed`，`armed` 期間完成 task 時再注入暫停指示 | `common-helpers.sh` |
| `SMART_COMPACT_MIN_CONTEXT` | 200000 | 兩種流程開始的 context 門檻 | `common-helpers.sh` |
| `SMART_COMPACT_MARKER` | `[[STOP_FOR_COMPACT]]` | agent 停下時寫在最後一行的標記 | `common-helpers.sh` |
| `SMART_COMPACT_RATE_SAMPLES` | 5 | 預算取最近幾筆每個 task 的消耗平均 | `common-helpers.sh` |
| `SMART_COMPACT_HISTORY_PER_ACCOUNT` | 20 | 歷史檔每個帳號保留幾行 | `common-helpers.sh` |
| `SMART_COMPACT_SENT_TTL_SEC` | 120 | `to-compact`、`continuing` 的逾時 | `common-helpers.sh` |
| `SMART_COMPACT_COMPACT_TTL_SEC` | 900 | 兩種流程 `compacting` 的逾時 | `common-helpers.sh` |
| `SMART_COMPACT_STOPPED_TTL_SEC` | 900 | `stopped` 的逾時 | `common-helpers.sh` |
| `SMART_COMPACT_STOPPING_TTL_SEC` | 120 | `stopping` 的逾時 | `common-helpers.sh` |
| `CSWAP_ADD_TIMEOUT_SEC`、`CSWAP_SWITCH_TIMEOUT_SEC` | 30 | `cswap add`、`cswap switch` 的時間上限 | `common-helpers.sh` |
| `CSWAP_KILL_AFTER_SEC` | 5 | 上面兩者忽略 TERM 時再等多久強制結束 | `common-helpers.sh` |
| `CSWAP_ADD_RETRY_SEC` | 600 | `cswap add` 失敗後多久內不再嘗試 | `common-helpers.sh` |
| `RATE_LIMIT_GATE_PCT_5H`、`RATE_LIMIT_GATE_PCT_7D` | 97、99 | 窗口算用完的百分比，也是預算計算的終點 | `hwap-helper.sh` |
| `RATE_LIMIT_RESUME_BUFFER_SEC` | 120 | reset 之後再多等多久才算恢復 | `hwap-helper.sh` |
| `RATE_LIMIT_UNKNOWN_RESET_RECHECK_SEC` | 300 | 不知道何時 reset 時多久重問一次 | `hwap-helper.sh` |
| `RATE_LIMIT_HINT_TOLERANCE_SEC` | 3 | 兩個 reset 時間差多少以內算同一個窗口 (suppress 是否成立也用它) | `hwap-helper.sh` |
| `PLANNED_SWITCH_MAX_AGE_SEC` | 660 | `planned` 查詢只信任多新的候選資料，跟著 cswap 的抓取排程 | `hwap-helper.sh` |
| `PLANNED_SWITCH_MIN_GAIN` | 1.2 | `planned` 查詢要求候選帳號的分數至少是目前帳號的幾倍 | `hwap-helper.sh` |
| `CSWAP_LIST_TIMEOUT_SEC` | 30 | `cswap list --json` 的時間上限 | `hwap-helper.sh` |

文字也都在 `common-helpers.sh` 開頭，以單引號包住：

- `SMART_COMPACT_PAUSE_TEXT`：計畫切換的暫停指示 (`PostToolUse` 注入)
- `SMART_COMPACT_CANCEL_TEXT`：計畫切換的取消指示
- `SMART_COMPACT_PLANNED_COMPACT_TEXT`：計畫切換接在 `/compact` 後面的摘要指示
- `SMART_COMPACT_STOP_TEXT`：強制切換的停下指示 (`PreToolUse`、`PostToolUse` 或 `UserPromptSubmit` 注入)
- `SMART_COMPACT_FORCED_COMPACT_TEXT`：強制切換接在 `/compact` 後面的摘要指示
- `SMART_COMPACT_BLOCK_REASON`：擋下使用者 prompt 時顯示的理由
- `SMART_COMPACT_CONTINUE_TEXT`：compact 後送出的「繼續」。計畫流程靠這個字串完全相符來辨認自己送的訊息，所以改它時兩邊會一起改

其他相關的設定：

- hook 的 timeout 在 `tasks/smart-compact.yml` 的註冊參數裡 (`PreToolUse:691200` 等)
- `idle_prompt` 的 60 秒是 Claude Code 的 `~/.claude.json` 裡的 `messageIdleNotifThresholdMs` (預設 60000，官方文件沒寫)，不在這個 role 裡
- 測試可以用環境變數 `IC_TMP_BASE` 把所有 `/tmp/claude-<uid>` 底下的檔案搬到別處

## 多 session 的協調還沒有涵蓋

這份文件只描述一個 session 自己的流程。帳號是整台機器共用的，所以 session A 為了自己的流程切帳號時，同一台機器上的 session B 並沒有先在舊帳號上 compact，它的下一次請求會在新帳號上全價重讀整段 context。B 的計畫流程如果正在 `armed`，換帳號之後的重新評估可能讓它取消。每個 session 也各自決定什麼時候切，彼此不知道對方的流程進行到哪裡。

spec C ([多 session 登記板](superpowers/specs/2026-12-03-smart-compact-multi-session-design.md)) 會加上**一輪**與**登記板**：整台機器一次切帳號的期間，記下每個 session 的 compact 進度，還有需要 compact 的 session 沒完成時誰都不能切，使用者也可以把某個 session **豁免**。完成之後，這裡會補上多個 session 同時進行的故事。
