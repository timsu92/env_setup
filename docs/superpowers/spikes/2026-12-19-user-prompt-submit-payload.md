# Spike：用 UserPromptSubmit 擋下草稿，實測 Claude Code 的行為

- **Claude Code 版本**：2.1.351 (主機上最新的版本)，image `smart-compact-e2e:2.1.351` 用 harness 的 Dockerfile 加 `--build-arg CC_VERSION=2.1.351` 建出來
- **環境**：Docker、`--network none`、拋棄式 worktree `/home/tim/projects/env_setup-wt/spike-ups` 以唯讀掛載 (沒有改任何檔案，`git status` 是乾淨的)。tmux 100x30 (Q5 用過 100x150)。這次沒有裝 smart compact hook，只裝 probe hook
- **probe**：`UserPromptSubmit` hook (`ups-hook.sh`) 把 stdin 原封不動存成 `in-NNN.json`，同時複製當下的 `transcript_path`、列出 mark 之後新增的檔案、複製 `attachments[].file_path`，再依 `ups-mode` 回 pass、block、exit 2、`continue:false` 等。另一個 spy hook 記下所有事件。假 API (`mock.py`，以 harness 的版本為底，加上依序觸發的 tool rule 與 `delay_when`) 記下每個 request body
- **probe 檔案**：`/tmp/claude-1000/s/601234057246/scratchpad/ups/` (`probe.sh`、`ups-hook.sh`、`mock.py`、`unwrap.py`、`dx`)。原始證據 (每次 hook 的 stdin、request log、各情境畫面) 在 `/tmp/claude-1000/s/601234057246/scratchpad/ups/evidence/`：`ups/in-*.json`、`requests.log`、`events.log`、`cases/<label>.{before,after}.txt`、`cases/<label>.req.json`

## 總表

| # | 問題 | 結論 | 證據強度 |
|---|---|---|---|
| 1 | payload 欄位 | 固定欄位：`session_id` `transcript_path` `cwd` `prompt_id` `permission_mode` `hook_event_name` `prompt`。有圖片時多一個 `attachments`。貼上的大段文字在 `prompt` 裡展開成 `<pasted_content id="XXXX">` 包起來的原文，slash command 後面的貼上則直接展開、沒有包。內建的 `/compact` 不會觸發 hook | 強 (每種輸入都實測) |
| 2 | 圖片拿得到嗎 | 拿得到：`attachments[].file_path` 指向 `~/.claude/projects/<proj>/<session>/tool-results/image-<sha256>.png`，hook 執行當下檔案已經存在而且 bytes 一樣。`/tmp/claude-<uid>/<proj>/<session>/images/<N>.png` 也有，其中 N 就是 `[Image #N]` 的編號。hook 當下的 transcript 還沒有這則 prompt | 強 |
| 3 | 訊息來源 | 背景 shell 完成、subagent 完成、Monitor 事件都會以 `<task-notification>` 觸發 hook，subagent 的 SendMessage 則以 `<agent-message from="…">` 觸發。payload 沒有任何標示來源的欄位，只能靠 prompt 開頭判斷，而使用者自己打出同樣開頭的文字時 payload 完全一樣。忙碌時送出的 queued 訊息在**按下 Enter 當下**就觸發 hook，系統通知則在**送達時** (turn 或 tool 的邊界) 才觸發。queued 訊息被 block 時立刻回到框裡，系統通知被 block 就直接丟掉，之後也不重送 | 強 |
| 4 | Pasted text 忠實度 | 不能完全還原使用者的框，但還原出的內容貼回去之後，同一個 session 裡 hook 拿到的 payload byte-for-byte 相同 (測了 11 種情況)。分不出來的有三種：`[P]after` 跟 `[P]\nafter`、貼上內容有沒有一個結尾換行、tab 被換成 4 個空白。`id` 每個 session 不同 (`/compact` 不會變，`/clear` 會變)，所以跨 session 比對時只有 id 不一樣 | 強 |
| 5 | Truncated text | 可以重現。觸發條件是字數超過約 10000 (9999 不會、10099 會)，跟行數無關 (120 行短句不會觸發)。標記出現在**中間**：保留開頭 500 字與結尾 500 字，常常切在一行的中間。送出前的框裡不會有這個標記，被 block 放回框裡時也會出現。再送出時 hook 拿到的是**完整原文**，跟第一次 byte-for-byte 相同 | 強 |
| 6 | 軟換行與真換行 | 軟換行不會產生換行字元 (中文、英文都測過)。真換行 (Shift+Enter、`\`+Enter) 原樣保留，空行與行首空白也保留。整段 prompt 結尾的空白會被去掉 | 強 |
| 7 | block 之後 | `decision:block` 與 exit 2 會把 prompt 放回框裡，`[Pasted text]` 和 `[Image]` placeholder 連同內容都在，再送出跟原本相同，游標在最後面。框裡原本另有文字時，prompt 接在那段文字後面，中間隔一個換行。`continue:false` 不放回框裡，但 prompt (含展開的貼上與圖片) **留在對話裡，下一個 turn 會一起送給模型**。slash command 被 block 也不會放回框裡。沒有一種擋法能「擋下、不放回框裡，又不留在對話裡」 | 強 |
| 8 | Ctrl+S 暫存 | 送出那一刻 Claude Code 就把暫存位的內容放回框裡 (hook 還在跑的時候就放了)，被 block 的草稿接著放在暫存內容後面 (`暫存\n草稿`)，暫存位變成空的。用 `continue:false` 或正常送出時，框裡只剩暫存內容 | 強 |

## Q1：UserPromptSubmit 的 payload

做法：每種輸入用 tmux 打進框、按 Enter，hook 把 stdin 存檔，假 API 記下 request 裡最後一則 user message。

直接打字 (`in-001.json`，完整內容)：

```json
{
  "session_id": "959a49f0-ad71-442d-8672-714b7963a710",
  "transcript_path": "/home/tim/.claude/projects/-home-tim-work/959a49f0-ad71-442d-8672-714b7963a710.jsonl",
  "cwd": "/home/tim/work",
  "prompt_id": "8a53370e-b807-4c6a-9390-55a269824f2c",
  "permission_mode": "default",
  "hook_event_name": "UserPromptSubmit",
  "prompt": "hello plain typed"
}
```

各種輸入的 `prompt` (以及 `attachments`)，其他欄位都一樣：

| 輸入 | 框裡 | `prompt` |
|---|---|---|
| 貼上 12 行 | `[Pasted text #1 +11 lines]` | `"\n\n<pasted_content id=\"3155\">\nbig line 1\n…\nbig line 12\n</pasted_content id=\"3155\">\n"` |
| 貼上單行 900 字 | `[Pasted text #2]` (沒有 +lines) | 同上的包法，內容是 900 個 `y` |
| 貼圖 (Ctrl+V，假 xclip) | `look at [Image #3] please` | `"look at [Image #3] please"`，另有 `"attachments":[{"type":"image","media_type":"image/png","file_path":"/home/tim/.claude/projects/-home-tim-work/<session>/tool-results/image-57cd…8921.png"}]` |
| 兩張圖 | `two [Image #2] and [Image #3]` | `attachments` 有兩筆，依出現順序排列。同一張圖兩次時 `file_path` 相同 (檔名是 sha256) |
| 貼上圖檔路徑 (模擬拖放) | `[Image #1]` | 跟 Ctrl+V 一樣有 `attachments` |
| `/echo ` 後面接貼上 6 行 | `/echo [Pasted text #4 +5 lines]` | `"/echo cmd line 1\ncmd line 2\n…\ncmd line 6"`，**直接展開，沒有 `<pasted_content>`** |
| `/echo pic ` + 貼圖 | `/echo pic [Image #7]` | `"/echo pic [Image #7]"` 加上 `attachments` |
| Shift+Enter (tmux `M-Enter`) 三行 | 三列 | `"first line\nsecond line\nthird"` |
| `\` + Enter | 兩列 | `"back one\nback two"` (反斜線被吃掉，變成換行) |
| 中文 60 字長行 (軟換行成兩列) | 兩列 | 單行，沒有 `\n` |
| 英文 30 個字 (軟換行成三列) | 三列 | 單行，字之間是空白 |
| `/compact keep it short` (內建) | | **不觸發 hook** (hook 呼叫次數 105 → 105) |

placeholder 的門檻 (這個 100x30 的 terminal)：貼上 3 行直接插入文字，4 行以上變成 placeholder。單行 800 字直接插入，801 字變成 placeholder。E14 在 2.1.346 上的 5 行貼上是直接插入文字的，所以這個門檻可能跟版本或 terminal 高度有關，這次沒有再追。

request body 跟 hook 拿到的一致：貼上的情況，request 裡就是同一段 `<pasted_content>` 文字。圖片則是 `[{"type":"text","text":"look at [Image #3] please"},{"type":"image",…base64…},{"type":"text","text":"[Image: source: /tmp/claude-1000/-home-tim-work/<session>/images/3.png]"}]`。

## Q2：圖片拿得到嗎

- **payload 有路徑**：`attachments[].file_path`。hook 執行當下就把它複製出來，`cmp` 跟原圖相同 (`exists …/tool-results/image-57cd…8921.png`、`SAME_BYTES`)。檔名是內容的 sha256 (`sha256sum img.png` = `57cda64c…8921`)，放在 `~/.claude/projects/` 底下，不在 /tmp
- **另一個管道**：`/tmp/claude-<uid>/<proj-slug>/<session_id>/images/<N>.png`，N 等於 `[Image #N]` 的編號。hook 當下的 `ls` 就看得到 `8.png` (對應 `hooktime [Image #8]`)。這個檔名跟 placeholder 的編號直接對應，`attachments` 則只能靠順序對應
- **transcript**：hook 執行當下複製的 transcript (`transcript-004.jsonl`) 沒有這則 prompt，它要到下一次才出現 (`transcript-005.jsonl` 第 41 行，`type:"user"`，content 裡有 base64 的 image block)。所以 hook 不能靠 transcript 拿到這則 prompt 的圖片
- **block 再送出**：被 block 後再送出時，`attachments` 一模一樣，request 裡也還有 image block (`b2_image` / `b2_image_resub`)

## Q3：訊息來源能不能分辨

做法：假 API 依 rule 回 tool_use，讓主 agent 啟動背景 Bash、背景 subagent、subagent 裡的 SendMessage (先 ToolSearch 載入)、Monitor。spy 記下每個事件的時間。

| 來源 | 觸發 hook 嗎 | `prompt` 開頭 | 什麼時候觸發 |
|---|---|---|---|
| 背景 Bash 完成 | 會 | `<task-notification>\n<task-id>…</task-id>\n<tool-use-id>…` … `<summary>Background command "bg sleep" completed (exit code 0)</summary>\n</task-notification>` | 送達時。主 agent 閒著就立刻觸發。忙著跑純文字 turn 時，在那個 turn 的 Stop 之後才觸發 (Stop 1951.969 → UPS 1951.983，背景工作約在 1946 就結束了)。忙著跑 tool 時，在 tool 結束的邊界觸發，跟 tool_result 屬於同一個 turn (UPS 2113.697，前面沒有 Stop) |
| 背景 subagent 完成 | 會 | `<task-notification>` … `<summary>Agent "probe agent" finished</summary>` … `<result>ok</result>` | SubagentStop 之後 |
| subagent 的 SendMessage (`to:"main"`) | 會 | `<agent-message from="a31da22c4595f12ac">\nAGENTMSG hello from sub\n</agent-message>` | 訊息送達時 |
| Monitor 事件 | 會，每個事件 (或每批事件) 一次 | `<task-notification>\n<task-id>bglhwkups</task-id>\n<summary>Monitor event: "probe mon"</summary>\n<event>monevent1</event>\n</task-notification>`，結束時再一次 (`stream ended`，最後一個事件併在裡面) | 事件送達時 |
| 使用者在 agent 忙碌時送出 (queued) | 會 | 使用者原文 | **按下 Enter 當下** (Enter 之後約 0.3 秒，agent 還在忙)，不是輪到它的時候。真正送給模型是在 turn 結束後 (純文字 turn)，或在下一個 tool_result 旁邊 (`"The user sent a new message while you were working:\nqueued during tool\n…"`) |

- **payload 能不能分辨**：不能。所有來源的 keys 都是 `["prompt","prompt_id"]` 加上共同欄位，沒有 source 之類的欄位。使用者自己打 `<task-notification>typed by user</task-notification>` 送出時，hook 拿到的 `{"prompt":"<task-notification>typed by user</task-notification>"}` 跟真的通知格式一樣。只能用 prompt 開頭是 `<task-notification>` 或 `<agent-message ` 來猜
- **模型看到的跟 hook 不同**：系統通知送給模型時外面多包一層 `<system-reminder>\n[SYSTEM NOTIFICATION - NOT USER INPUT]…`，hook 拿到的是沒包的版本
- **queued 訊息被 block**：hook 在送出當下回 block，訊息立刻回到框裡 (agent 還在跑)，狀態列暫時顯示 `Original prompt: queued to block`。turn 結束後框裡還是它，`requests.log` 裡找不到這段文字 (0 筆)
- **系統通知被 block**：畫面顯示 `UserPromptSubmit operation blocked by hook: PROBE-BLOCK-REASON`，框維持空的，通知內容沒有進入之後任何 request (task-id `b4q9ybwpk` 只出現在啟動它的 tool_result 裡)，也沒有重送。所以 block 系統通知等於把它丟掉

## Q4：Pasted text 的忠實度

各種框的內容與 hook 收到的 `prompt` (P = 貼上 `p1`…`p12`，沒有結尾換行。下面的 `<pc>` 代表 `<pasted_content id="3155">`)：

| 框 | `prompt` |
|---|---|
| `[P]` | `\n\n<pc>\nP\n</pc>\n` |
| `before [P] after` | `before \n\n<pc>\nP\n</pc>\n\n after` |
| `[P]after` | `\n\n<pc>\nP\n</pc>\n\nafter` |
| `[P]` + 換行 + `after` | `\n\n<pc>\nP\n</pc>\n\nafter` (**跟上一列相同**) |
| `[P]` + 兩個換行 + `after` | `\n\n<pc>\nP\n</pc>\n\n\nafter` |
| `before[P]` | `before\n\n<pc>\nP\n</pc>\n` |
| `before` + 換行 + `[P]` | `before\n\n\n<pc>\nP\n</pc>\n` |
| 貼上 `P\n` (以換行結尾) 再打 `after-nl-paste` | `\n\n<pc>\nP\n</pc>\n\nafter-nl-paste` (**跟沒有結尾換行時相同**，框裡是 +12 lines 而不是 +11) |
| 貼上 `P\n\n` | `…p12\n\n</pc>…` (只少掉一個換行) |
| 貼上 `\nP` | `<pc>\n\nP\n</pc>` (開頭換行保留) |
| 兩段貼上 `one [P] two [Q] three` | 兩段各自包起來，id 相同 |
| 貼上每行有 tab 的內容 | tab 變成 4 個空白 (直接插入的小段貼上也一樣) |
| 貼上 CRLF | 每個 `\r\n` 變成兩個換行。tmux `paste-buffer` 預設會把 LF 換成 CR，所以這有一部分是 tmux 造成的，真的 terminal 不一定這樣 |

歸納出來的規則：placeholder 展開成 `"\n\n" + <pc> + "\n" + 內容去掉一個結尾換行 + "\n</pc>\n"`，後面還有文字、而且那段文字不是以換行開頭時，再多加一個 `"\n"`。前面的 `\n\n` 每次都加。

**還原方法** (`unwrap.py`)：用 `\n\n<pasted_content id="(id)">\n(.*?)\n</pasted_content id="\1">\n` 切出每段貼上的內容，後面剛好只接一個 `\n` 時把它一起吃掉。其餘文字用打字還原 (換行用 `M-Enter`)，貼上段用 bracketed paste (`tmux paste-buffer -p`)，內容後面一律補一個 `\n` (原本內容以換行結尾時一定要補，沒結尾換行時補了也不影響結果)。

**往返結果** (同一個 session)：bigpaste、`before [P] after`、`before\n[P]\nafter`、`[P]\n` 後接文字、兩段貼上、`[P]\n\nafter`、`before\n[P]`、`[P]\nafter`、結尾兩個換行、開頭換行、CRLF、tab，**全部 `RT …: identical`**。貼回框裡時每段都重新變成 `[Pasted text #N +M lines]` placeholder，N 是新的編號，M 可能多 1 (因為補了換行)。

幾個陷阱：
- **`id` 跟著 session 走**：同一個 process 裡 `/compact` 前後都是 `6584`，`/clear` 之後變成 `f861`，重啟 Claude Code 後也會變 (3155 → 421f → dd2c → 6584)。所以「byte-for-byte 相同」只在同一個 session 成立。在另一個 session 往返時，只有 id 不同 (`h_leadnl` 在新 session 做的 diff 只差在 id)
- **連續貼上兩次相同內容**：第二次會把第一個 placeholder 展開成一般文字 (Claude Code 的「再貼一次展開」功能)，所以還原時如果有兩段相鄰的相同內容，要在中間插點別的東西，或分成兩次送
- **展開後的貼上仍然是貼上**：「再貼一次展開」之後，雖然框裡看起來是一般文字，送出時一樣包成 `<pasted_content>`
- **不可逆的是框，不是 payload**：`[P]after` 跟 `[P]\nafter`、貼上內容有沒有一個結尾換行，這兩種在框裡看起來不同，但 hook 拿到的一樣，還原只能選其中一種。模型收到的也一樣，所以不影響送出去的內容

## Q5：Truncated text

做法：假 API 回應延遲 6 秒，在框裡打好文字後按 Enter，0.1 到 1.2 秒後按 Esc。

- **120 行 × 約 13 字 (約 1500 字)**：Esc 後 120 行完整回到框裡 (`↑ 50 more` 加上畫面上 70 行)，沒有標記。100 行也一樣
- **100 行 × 113 字 (11392 字)**：Esc 後出現標記：

```
❯ 1 wwww…(一行 112 字，折成兩列)
  …
  5 wwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwww[...Truncated text #1 +91
  lines...]wwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwww
  97 wwww…
  …
  100 wwww…
```

- **位置**：在中間。前面保留 500 字 (第 1-4 行加上 `5 ` 與 46 個 w = 500)，後面保留 500 字 (第 96 行最後 43 字、換行，加上第 97-100 行 = 500)。標記常切在一行中間，`+M lines` 是被藏起來那段裡的換行數
- **門檻**：字數，不是行數。9899 字與 9999 字沒有標記，10099 字有 (`Truncated text #3 +90`)
- **送出前**：框裡從來不會出現這個標記 (打好 11392 字時畫面上 0 個)，只在把文字放回框裡時才會出現
- **被 block 時也會出現**：10397 字的 prompt 被 `decision:block` 放回框裡時，框裡變成 `[...Truncated text #4 +93 lines...]…`
- **再送出**：Esc 之後直接再送出，hook 拿到 100 行、11392 字，跟第一次的 `in-049.json` byte-for-byte 相同 (`IDENTICAL_TO_FIRST`)，request 裡也是完整的 11391 字。block 之後再送出也相同 (`LONG_RESUB_IDENTICAL`，10397 字)。所以 hook 一定拿得到完整原文，被截掉的只有畫面
- **編號**：`#N` 跟 Pasted/Image 共用同一個遞增編號 (同一個 session 裡依序是 Image #1-#3、Truncated #4、Pasted #5、Image #6)

`Truncated text` 這個字串在 binary 裡只出現在 placeholder 的 regex 和 `[...Truncated text # lines...]` 這段字串表裡，程式本身是 bytecode 讀不到，所以上面的門檻全部是實測得到的。

## Q6：軟換行與真換行

- 中文 `a` + 60 個「中」+ `文字結尾`，框裡折成兩列，`prompt` 是單行，沒有 `\n`
- 英文 `word01 … word30 end`，框裡折成三列，`prompt` 是單行，折行處就是原本的空白
- 真換行原樣保留：`"first line\nsecond line\nthird"`、`"line A\n\n  indented after blank\ntrailing space"` (空行與行首兩個空白都在)
- 整段 prompt 結尾的空白會被去掉：框裡打 `trailing space   `，hook 拿到 `trailing space`。行首空白保留 (`"   lead"`)
- 打字輸入的 tab 會被吃掉 (`typed\ttab` → `typedtab`，因為 tab 是補全鍵)

## Q7：block 之後框裡會怎樣

| 擋法 | 框 | 畫面 | prompt 進入對話嗎 |
|---|---|---|---|
| `{"decision":"block","reason":"…"}` | 放回 (`typed then blocked`)，游標在最後 | `∷ UserPromptSubmit operation blocked by hook:` / `PROBE-BLOCK-REASON` / `Original prompt: typed then blocked` | 不會 |
| 同上，加 `suppressOutput:true` | 放回 | 一樣顯示 | 不會 |
| exit 2 + stderr | 放回，游標在最後 | `[/probe/ups-hook.sh]: PROBE-EXIT2-STDERR` / `Original prompt: exit two` | 不會 |
| `{"continue":false,"stopReason":"…"}` | **不放回**，框是空的 | transcript 顯示 `❯ cont false`，加上 `∷ Operation stopped by hook: PROBE-STOP-REASON` | **會**：下一次送出時，request 裡有 `'cont false\n'`，後面跟著 `<system-reminder>…Operation stopped by hook: PROBE-STOP-REASON</system-reminder>` |
| `continue:false` 加 `decision:block` | 不放回 | 跟 `continue:false` 一樣 | 會 |
| exit 1 | prompt 照常送出 (非阻擋錯誤) | `PROBE-EXIT1` | 會，而且立刻送出 |

- **placeholder 跟著放回**：`before [Pasted text #1 +11 lines] after`、`look at [Image #2] please` 被 block 後原樣回到框裡，再送出時 hook 拿到的 `prompt` 和 `attachments` 跟第一次相同 (`PASTE_RESUB_IDENTICAL`，圖片的 request 裡仍有 image block)。超過約 10000 字的 prompt 放回時，會變成 Q5 的 Truncated 標記，再送出時仍是完整原文
- **游標**：一律在放回文字的最後面。送出前游標在多行文字中間 (`11 26`)，放回後在最後 (`8 27`)
- **框裡原本另有文字**：hook 執行時 (讓它睡 4 秒) 在框裡打 `NEW typed during hook`，block 之後框裡變成 `NEW typed during hook` / `original prompt` 兩列，被擋的 prompt 接在既有文字後面，中間是一個換行，游標在最後
- **`continue:false` 帶著貼上與圖片時**：下一個 request 裡有展開後的 `<pasted_content>`、image block 與 `[Image: source: …/images/6.png]`，也就是整則 prompt 都留在對話裡，只是沒有立刻送出
- **slash command**：`/echo …` 被 `decision:block` 擋下時，框是空的，不會放回 (有貼上和沒貼上都一樣)
- **「擋下但不放回框裡」**：只有 `continue:false` (以及對 slash command 用 block) 做得到，但 `continue:false` 會把 prompt 留在對話裡，下一個 turn 一起送給模型。沒有找到「不放回、也不留在對話」的擋法。另外，系統通知被 block 時本來就不會放回框裡 (見 Q3)

## Q8：Ctrl+S 暫存的互動

- 框裡打 `my own stash` 後按 Ctrl+S，框清空，畫面出現 stashed 提示
- 接著打 `draft to block`，送出後被 block，框變成 `my own stash` / `draft to block` 兩列，游標在最後。之後清空框再按 Ctrl+S，框還是空的，所以暫存位已經沒有內容
- **時機**：讓 hook 睡 4 秒，送出 1.5 秒後框裡已經是 `stash two`，也就是 Claude Code 在送出當下 (hook 還在跑) 就把暫存放回框裡。block 回來時，草稿接在後面 (`stash two|draft slow`)，跟 Q7「框裡原本另有文字」的規則相同
- **`continue:false`**：框裡只剩 `stash three`，草稿沒有放回
- **正常送出**：送出後框裡是 `stash four` (這是 Claude Code 原本的行為)
- 結論：Enter 送出草稿會讓暫存位清空，被擋的草稿和原本暫存的內容混在同一個框裡，兩者之間只隔一個換行，沒有其他標記可以分開

## 做不到或沒做的

- **Q5 的觸發條件**：使用者描述的是「超過 80 行」，實測的門檻其實是字數 (約 10000)。80 行的長行剛好會超過這個字數，所以兩種說法並不衝突
- **placeholder 門檻**：只在 100x30 的 terminal 上量過 (4 行或 801 字以上)，沒有比較不同高度與版本
- **CRLF**：只測了經過 tmux 的貼上，tmux 本身會改換行字元，所以沒有測到真的 terminal 貼上 CRLF 時的行為
