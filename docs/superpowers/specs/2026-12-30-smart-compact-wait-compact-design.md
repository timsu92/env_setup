# smart compact：帳號全部用完時，cache 快過期的 session 先 compact

原始需求在 #162。本文件是這份 spec 的唯一事實來源，跟 #162 的內文或 comment 不一致的地方以本文件為準。

現有行為的說明在 [smart compact 的設計](../../smart-compact.md)，用詞照 [GLOSSARY](../../../GLOSSARY.md)。本文件裡的幾個詞：

- **等帳號**：所有帳號都到門檻，helper 回 `wait`，hook 停著睡到帳號恢復
- **停回合**：主 agent 的 `PreToolUse` hook 回傳拒絕這個工具呼叫，同時要求 Claude Code 停止這個回合
- **排隊訊息**：回合還在跑時使用者送出、顯示在輸入框上方的訊息
- **cache 快過期**：cache 剩下的時間不超過 1 小時的 18% (648 秒)

## Problem Statement

所有帳號都到門檻時，session 只是停在 hook 裡等帳號恢復。舊帳號這時還剩一點用量 (5 小時窗口 5%、週窗口 2%)，但沒有任何東西用它來 compact。帳號恢復的時間如果晚於 prompt cache 過期，整段 context 要全價重讀。

閒置的 session 也一樣，因為替別的 session 送 `/compact` 只在「有帳號可切」時啟動。一輪進行中帳號變成全部用完時，原本在送的也停了。

## Solution

等帳號的期間，smart compact 持續檢查哪些 session「再等下去 cache 就要冷掉」，替它們 compact，其他的繼續等，因為帳號可能提早可用。

需要打斷主 agent 時，拒絕還沒執行的那個工具呼叫並停止回合。帳號恢復後 agent 收到說明，知道那不是使用者拒絕的，需要的話重新執行。

使用者打的字不會丟、不會重複送出，還沒送出的也不會被送出。已經排隊的訊息在 compact 之後才送出，不再另外送「繼續」。

## User Stories

1. As a 讓 agent 自己跑的使用者, I want 帳號全部用完而 cache 快過期時 session 自動 compact, so that 帳號恢復後只要重讀摘要
2. As a 使用者, I want 帳號恢復時間早於 cache 過期時什麼都不做, so that 不必為了很快就能繼續的 session 多花用量
3. As a 使用者, I want reset 時間未知時當成晚於 cache 過期, so that 不會因為不知道時間而讓 cache 冷掉
4. As a 使用者, I want context 不到 200000 的 session 不被 compact, so that 小的 session 不必多一次摘要
5. As a 使用者, I want cache 還沒快過期時繼續等, so that 帳號提早可用時工作完全不被打斷
6. As a 使用者, I want 帳號提早可用時照原本的流程切帳號, so that 多出來的檢查不改變現有的切換
7. As a 使用者, I want 在某個窗口下過 `/smart-compact-skip` 的 session 不被打斷也不被送 `/compact`, so that 我說過的先不要仍然有效
8. As a 使用者, I want 暫停中或帶著 pause 旗標的 session 不被送 `/compact`, so that 我可以保住自己正在處理的對話
9. As a 使用者, I want 閒置的 session 由其他在等的 session 幫忙 compact, so that 沒有 hook 事件的 session 也不會冷掉
10. As a 使用者, I want 只剩背景 subagent 在跑的 session 也能 compact, so that 主對話不會因為「看起來在忙」而被跳過
11. As a 使用者, I want 主回合正在回覆或跑工具的 session 不被打字, so that 正在做的事不受干擾
12. As a 使用者, I want 正在執行的前景指令不被中斷也不被移到背景, so that 長指令照常跑完
13. As a 使用者, I want 多個 session 同時需要時 cache 最早過期的先送, so that 剩下的用量花在最急的地方
14. As a 使用者, I want 同一個 session 只被一方打字, so that 不會 compact 兩次或打出混在一起的字
15. As a 使用者, I want compact 失敗過的 session 在同一個窗口不再重試, so that 不會每一圈重送
16. As an agent, I want 被拒絕的工具呼叫附上「系統中斷、沒有執行」的理由, so that 我不會以為使用者不要我做這件事
17. As an agent, I want compact 之後再收到一次同樣的說明, so that 摘要漏掉時我仍然知道要接著做
18. As a 使用者, I want 同一回合多個工具呼叫都不被放行, so that 用完的帳號不會繼續被消耗
19. As a 使用者, I want subagent 的工具呼叫在等帳號期間一律不放行, so that 背景工作不會吃掉要拿來 compact 的用量
20. As a 使用者, I want 排隊訊息在 compact 之後才送出, so that 它不會在快用完的舊帳號上開工
21. As a 使用者, I want 多則排隊訊息照原本的順序合併成一則送出一次, so that 我說的話完整而且順序沒亂
22. As a 使用者, I want 等帳號期間才打的訊息跟之前排隊的一樣處理, so that 不管我什麼時候打字結果都相同
23. As a 使用者, I want 有排隊訊息時不另外送「繼續」, so that 不會多一則沒有意義的訊息
24. As a 使用者, I want 排隊訊息帶著「做完這則後接著做原本的工作」, so that agent 回完我的訊息不會就停了
25. As a 使用者, I want 輸入框裡還沒送出的草稿永遠不被送出, so that 打到一半的字不會變成指令
26. As a 使用者, I want 我用 Ctrl+S 暫存的內容不被蓋掉, so that 暫存位裡的字回得來
27. As a 使用者, I want 草稿、暫存草稿與排隊訊息三者都有時什麼鍵都不按, so that 沒有地方放的情況下不冒險
28. As a 使用者, I want 那種情況在我清空輸入框之後自動接著做, so that 我不必另外下指令
29. As a 使用者, I want 以 `/` 開頭的內容不會因為流程按 Enter 而被當成指令執行, so that 對話不會被意外清掉
30. As a 使用者, I want 對話框開著或輸入框讀不懂時晚一點再試, so that 一次沒送成不代表從此不送
31. As a 使用者, I want 等待中的 hook 被中止後功能仍然正常, so that 我按 Esc 之後下一次還是會自動 compact
32. As a 使用者, I want compact 因用量上限失敗時 session 在帳號恢復後接著做, so that 不會因為失敗而停在原地
33. As a 使用者, I want 一般的強制切換行為不變, so that 有帳號可切時跟以前一樣
34. As a 使用者, I want 設計文件寫出這個行為, so that 我能對照畫面上看到的東西

## Implementation Decisions

### 只有等帳號這條路徑改變行為

gate 在 `wait` 的每一圈多做一次判斷。三種 gate 都要做：`PreToolUse` (主 agent 與 subagent)、`UserPromptSubmit`、`PostCompact`。一輪進行中 helper 從 `switch` 變成 `wait` 時也照做。有帳號可切時的強制流程與計畫流程不變。

對每個 session (含自己)，下面全部成立才 compact：

- context 不小於 200000、找得到 tmux、cache 還熱 (同現在的點名)
- cache 快過期
- 帳號恢復時間 (reset 加 120 秒) 晚於 cache 過期，reset 未知時當成晚於
- 不是 `paused`、沒有 pause 旗標、這個窗口沒下過 `/smart-compact-skip`、沒有卡在對話框
- 這個窗口沒有 compact 失敗過

多個 session 同時符合時，cache 最早過期的先送。不套用 nudge「等正在工作的 session 先開始 compact」的規則，因為那是為一輪設計的。不建立登記板，因為登記板一存在，所有 `PostCompact` 都會被擋到一輪結束。

compact 指示沿用強制流程的文字。閒置的 session 其實沒有被打斷，這段開頭對它不完全正確，摘要因此出錯時再分開寫。

### 誰送由 session 的狀態決定

| session 的狀態 | 誰送 `/compact` | 要停回合嗎 |
| --- | --- | --- |
| 自己主 agent 的 `PreToolUse` hook 在等 | 自己的主 agent hook | 要 |
| 自己的 `UserPromptSubmit` hook 在等，而且那則訊息就是這個回合的開頭 | 自己 | 改成擋下訊息並保存 (現有做法) |
| `UserPromptSubmit` hook 在等的是背景 shell 或 subagent 的完成通知 | 自己 | 停回合。通知不能擋，停回合後它會帶到 compact 之後的下一個請求 |
| 只有 subagent 的 hook 在等，主回合閒著 | 自己的 subagent hook | 不用 |
| 主回合閒著，沒有任何 hook 在等 (含只剩背景 subagent) | 別的 session | 不用 |
| 主回合正在跑工具或回覆，而且沒有自己的 hook 擋住它 | 先不送，之後自然進 hook 或變閒置 | 不打斷 |

主回合有沒有在跑不用 Claude Code 的 `status` 判斷，因為只剩背景 subagent 時它也是 `busy`。`PostCompact` 裡在等的 gate 剛 compact 完，只處理別的 session。

subagent 的 hook 一律繼續停著，不拒絕、不放行。主 agent 的 hook 在等時，subagent 的 hook 什麼都不送。

### 打斷主回合用停回合，任何情況都不按 send-now

主 agent 的 `PreToolUse` hook 打 `/compact` 按 Enter，讓它排隊，接著回傳拒絕加停止回合。拒絕理由寫明這個工具呼叫不是使用者拒絕的，是系統為了在 cache 過期前 compact 而中斷的，它沒有執行。

不按 Ctrl+X Ctrl+S，因為它會把輸入框裡還沒送出的字一起送出。

停回合不會終止其他正在等的 hook，回合要等它們全部回傳才結束，排隊的 `/compact` 也才執行。所以流程開始後，主 agent 其他在等的、以及同一回合之後才觸發的 `PreToolUse`，一律照樣拒絕並停回合 (現有做法是 `queued` 期間一律放行)，而且要在 cache 過期前注意到流程已經開始。

gate 原本從不拒絕工具呼叫，這裡是唯一例外。

### 排隊訊息先放行，再合併，排到 `/compact` 後面

等帳號期間才打的訊息，它自己的 `UserPromptSubmit` hook 也停在 `wait`。回合已經在跑時，這些 hook 在流程開始後放行，訊息就成為一般的排隊訊息。放行之後、按任何鍵之前要確認它們都結束了。擋下的做法不採用，因為擋下的訊息放回框裡時順序會亂。

接著按 Up 取回，多則訊息照原順序合併成一則。框裡有草稿時 Up 會把草稿併進去，所以草稿要先挪開。暫存位已經有內容時不能按 Ctrl+S，沿用強制流程「替使用者按 Enter 讓 hook 擋下」的做法。

| 框裡的草稿 | 暫存位 | 做法 |
| --- | --- | --- |
| 沒有 | 空 | Up、Ctrl+S、打 `/compact` (訊息回到框裡)、Enter 排在後面、停回合 |
| 沒有 | 有 | Up、用「送出讓 hook 擋下」打入 `/compact`、訊息回到框裡後 Enter、停回合 |
| 有 | 空 | 先 Ctrl+S 收草稿，之後同上一列 |
| 有 | 有 | 什麼鍵都不按，hook 照常停著，每一圈重看，框空了再照上面做 |

按 Up 之前要先確定整條路走得通。取回的內容以 `/` 開頭而走「送出讓 hook 擋下」時，按 Enter 會把它當指令執行，所以比照草稿的現有規則，不按任何鍵、下一圈重看。

`/smart-compact-*` 這類 smart compact 自己處理的指令不算訊息，照現有規則。

### compact 之後送什麼

| 情況 | 送什麼 |
| --- | --- |
| 有工具呼叫被拒絕，沒有排隊訊息 | 中斷說明，取代「繼續」 |
| 有排隊訊息 | 訊息自己送出，不送「繼續」，中斷說明用 `additionalContext` 掛在訊息上 |
| 回合開頭的訊息被擋下保存 | 照現有做法送回，有工具呼叫被拒絕時掛上中斷說明 |
| 完成通知開頭的回合被停下 | 「繼續」 |
| 只有 subagent 觸發，或別的 session 代送 | 什麼都不送 |

中斷說明的內容：剛剛被拒絕的工具呼叫不是使用者拒絕的，是系統為了在 cache 過期前 compact 而中斷的，它沒有執行，需要的話重新執行，從剛才停下的地方接著做。掛在排隊訊息上時多一句：做完這則訊息後接著做原本的工作。

狀態檔要分得出「這次打斷是停回合」與一般強制切換的打斷，因為後者照舊送「繼續」。

compact 失敗時走現有的失敗流程 (切帳號或等帳號，之後送 compact 失敗的說明)，有排隊訊息時也送，因為那則訊息的回合可能撞到用量上限而沒做完。

### 「有沒有 hook 在等」用 `flock` 判斷，不記 PID

- 等待中的 hook 整段等待期間持有 session 目錄裡的共享鎖，主 agent 與 subagent 用不同的鎖檔
- 查的一方用非阻塞的獨占鎖試，拿不到代表有活著的 hook
- 子程序 (睡眠、cswap、背景送鍵) 不能繼承鎖的 fd，否則 hook 死掉後鎖還被握著
- 持有者一死核心就放鎖，不必查程序，也沒有 PID 重用的問題

### 認領避免重送

全機一把 `flock`，鎖下記誰認領了哪個 session。認領有期限 (120 秒)，因為送 `/compact` 的一方送完就離開，過期才可以重做。別的 session 代送之前要在對方的狀態鎖下確認 phase。有自己的 hook 在等的 session 由它自己處理，hook 死了才接手。

### 中途失敗要能自己恢復

- 寫了 `queued` 但 `/compact` 還沒按 Enter 就被中止時，phase 要能回到 `standby`，因為 `queued` 目前沒有逾時
- 第一次沒送成 (對話框、輸入框讀不懂、三份內容) 時，hook 每一圈重新判斷，不能退回只睡覺
- 任何失敗路徑都不能讓使用者打的字消失

## Testing Decisions

好的測試只看外面看得到的結果：Claude Code 收到什麼請求、畫面與輸入框裡有什麼、哪些工具執行了、送了哪些鍵。不比對函式呼叫或狀態檔的中間值，除非那就是另一個元件讀的介面。

兩層都是現有的測試位置。

### 主要：e2e (真的 Claude Code、假 API、假 cswap)

- 自己的 session 與閒置的 session 各 compact 一次，帳號恢復後被打斷的收到中斷說明
- 被拒絕的工具沒有執行，任何情境都沒有按 Ctrl+X Ctrl+S
- 同一回合多個工具呼叫 (平行與依序) 全部沒有執行，之後才 compact
- reset 早於 cache 過期時不送
- 排隊訊息四種框與暫存位的組合，草稿與暫存草稿沒有被送出或蓋掉
- 多則排隊訊息 (含等帳號期間才打的) 照順序合併送出一次，沒有「繼續」，第一個請求帶著說明
- 只剩背景 subagent 的 session 能 compact，subagent 的工具呼叫不放行
- 主回合正在回覆或跑前景指令的 session 不打字

現有的 e2e 要擴充兩處：假 API 能一次回多個工具呼叫與開背景 subagent，測試安裝時把 cache 的期限調短。

### 補充：`tests/run` (假 tmux、假 cswap)

時間點與同時發生的事放在這裡，因為在 e2e 裡要靠碰時機：

- cache 剩餘時間與 reset 時間的邊界，含 reset 未知
- 兩個等待中的 session 看到同一個目標只送一次
- 送到一半 `SIGTERM` 等待中的 hook，之後仍能自動 compact
- `SIGTERM` 或 `SIGKILL` 之後鎖立刻放掉
- compact 失敗的窗口不重試

先例是現有的強制流程測試、nudge 的兩個等待者測試，以及 e2e 裡排隊訊息與送出草稿的情境。e2e 顯示 Claude Code 的行為跟 `tests/` 的假程式不同時，修假程式並補一個先紅後綠的案例。

## Out of Scope

- 所有 session 都已經 stop、沒有任何 session 停在 `wait` 時，閒置的 session 冷掉
- 有帳號可切的一般強制切換：排隊訊息照舊先做，工具呼叫照舊放行
- 計畫流程自己的 compact，它不需要別的帳號
- 為閒置 session 另寫一份 compact 指示

## Further Notes

### 已經在 Claude Code 2.1.358 接假 API 確認的行為

- `PreToolUse` 回傳拒絕加停止回合時，工具不執行，排隊的 `/compact` 不用按鍵就執行
- 只回傳停止回合時，工具仍然執行
- 停回合不終止其他在等的 hook，也不影響背景 subagent 的 hook
- send-now 會把輸入框裡的字一起送出
- 打 slash command 的當下，暫存草稿會回到框裡
- 按 Up 把多則排隊訊息照順序合併，30 行的貼上內容完整送出
- 停著的訊息 hook 放行後就是一般排隊訊息
- `UserPromptSubmit` 的 `additionalContext` 出現在 compact 之後的第一個請求
- 背景 shell 完成通知的 hook 停回合時，通知沒有遺失，出現在 compact 之後的下一個請求 (subagent 回報沒有另外測)

這些是用假的 hook 單獨測 Claude Code 的行為，還沒有接上 smart compact 的 gate。

### 實作時要先確認

- 停回合時 `Stop` 事件有沒有觸發，它影響流程的 phase
- 停回合時同一回合有另一個工具已經在執行中，它不能被中斷
- 帶圖片的排隊訊息、排隊的 slash command
- 流程把訊息 hook 放行後，怎麼確認它們都結束了
- 前景 subagent 停在 hook 裡時怎麼 compact (2.1.358 的測試環境裡 subagent 都在背景，重現不出)
- `PostCompact` 停著等帳號時，排在後面的訊息要等它結束才送出
- 舊版 Claude Code、真帳號、真模型

### 收尾

PR 要同時寫 `Closes` 這份 spec 的 issue 與 `Closes #162`。#153 改的是計畫流程，跟這份 spec 會改到同一批文件與測試，後 merge 的一邊解衝突。

## Tickets

一次做一張，照下表順序。五張都會改到同一批強制流程、gate、設計文件與 e2e，所以排成一條線，不並行。

| ticket | 做什麼 | blocked by |
| --- | --- | --- |
| #164 | 停在回合開頭的 session compact，建立「該不該 compact」的判斷 | 無 |
| #165 | 停在工具呼叫的主 agent 停回合並 compact | #164 |
| #166 | 排隊訊息在 compact 之後才送出 | #165 |
| #167 | 只剩 subagent 在等時由它的 hook 送 `/compact` | #166 |
| #168 | 替快冷掉的其他 session 送 `/compact` | #167 |
