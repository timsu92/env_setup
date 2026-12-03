# 多 session 登記板：等這台機器上需要 compact 的 session 都完成才切帳號

Spec issue：#52。三份 spec 的 issue 依序是 #50、#51、#52。

三份依序進行的 spec 中的第三份：A [帳號判斷](2026-12-03-account-judgement-design.md) → B [合併成 smart compact](2026-12-03-smart-compact-merge-design.md) → C 多 session 登記板。用語 (切帳號、smart compact、流程、計畫切換、強制切換、一輪、登記板、豁免) 見 repo 根目錄的 `GLOSSARY.md`。

## Problem Statement

帳號是整台機器共用的：cswap 一切換，同一台機器上的所有 session 都跟著換到新帳號。而 smart compact 目前只看自己的 session：某個 session 判斷要切帳號，就在自己 compact 完之後立刻切。這時其他 session 還帶著很大的 context，下一次請求就要在新帳號上全價重讀整段 context，它們完全沒有享受到「先在舊帳號 compact、再切帳號」的好處。

具體來說：
- 強制切換時，其他 session 的 gate 其實也看得到帳號到了門檻，但第一個 compact 完的 session 已經切了，其他 session 的 gate 一看新帳號可以用就直接放行，沒有 compact
- 計畫切換只看自己的預算，自己 compact 完就切，不管其他 session
- 閒置中、cache 還熱的 session 沒有任何 hook 事件，所以根本沒有機會 compact
- 沒有 tmux/screen 的 session 啟動不了 compact 流程時，會直接切帳號，搶在別人 compact 之前

## Solution

每一輪切帳號都有一份機器層級的**登記板**。只要還有需要 compact 的 session 沒完成，任何 session 都不能切帳號。「需要 compact 的 session」每次檢查時重新從 Claude Code 自己的 session 紀錄點名：活著、正在工作 (或卡在等使用者回應的對話框、或閒置但 cache 還熱)、有 tmux/screen、context ≥ 200k。登記板記下每個 session 在這一輪的進度 (已送出 compact、compact 中、完成、豁免)。

強制切換時，其他 session 會被它們自己的 gate 拉進來，因為帳號到門檻這件事所有 session 都看得到。計畫切換不打斷別人，只是先 compact 完的 session 等其他人以各自的方式完成。閒置但 cache 還熱的 session，由等待中的 session 透過 tmux/screen 替它送 `/compact`。這一輪的所有 compact 完成的 session 都被擋住，直到這一輪結束 (切完帳號，或不再需要切)。

使用者可以在讓人等很久的 session 裡用 `/smart-compact-exempt` 豁免自己，也可以在任何終端機用 `smart-compact status|exempt|unhold` 查看登記板、豁免某個 session，或讓某個被擋住的 session 不要再等。statusline 會寫出在等哪些 session。

## User Stories

1. 身為同時開好幾個 session 的使用者，我希望切帳號前每個需要 compact 的 session 都先在舊帳號 compact，這樣沒有 session 要在新帳號全價重讀大 context
2. 身為使用者，我希望只要還有人沒 compact 完，任何 session 都不會切帳號，這樣先 compact 完的 session 不會搶先切
3. 身為使用者，我希望強制切換時其他正在工作的 session 會在它下一個 tool 事件被拉進來 compact，這樣不需要另外通知它們
4. 身為使用者，我希望計畫切換時其他 session 不會被打斷，這樣它們手上的 task 可以照常做完
5. 身為使用者，我希望計畫切換時先 compact 完的 session 等其他 session 以自己的方式 compact (自己的計畫切換、我手動 compact、或用量碰到門檻變成強制切換)，這樣切一次就涵蓋所有 session
6. 身為使用者，我希望閒置但 cache 還熱的 session 由系統替它送 `/compact`，這樣它在 cache 冷掉前就 compact 好
7. 身為使用者，我希望 cache 已經冷掉 (超過 1 小時沒有請求) 的閒置 session 不會被 compact，這樣不會白花舊帳號的用量
8. 身為使用者，我希望卡在權限確認等對話框的 session 不會被送鍵，這樣不會意外核准 tool 或存成永久權限規則
9. 身為使用者，我希望卡在對話框的 session 仍然在等待名單上，這樣我看到 statusline 就知道要去那個 session 回應
10. 身為使用者，我希望 SDK、`claude -p` 這類沒有 tmux pane 的 session 不在等待名單上，但它們的 gate 在登記板清空前也不切帳號
11. 身為使用者，我希望沒有 tmux/screen 或 context 不到 200k 的 session 不參與，這樣不會等一個沒辦法或不值得 compact 的 session
12. 身為使用者，我希望計畫切換中被我打斷 (agent 停下後我送了 prompt) 的 session 仍然在名單上，因為我只是先處理一點小事，等一下就會 compact
13. 身為使用者，我希望任何 compact 都算數，包括我手動下的 `/compact`、Claude Code 的 auto-compact 和系統替閒置 session 送的 `/compact`，這樣名單上的 session 用哪種方式 compact 都可以
14. 身為使用者，我希望一輪進行中所有 compact 完的 session 都被擋住直到這一輪結束，這樣它們不會在舊帳號繼續做事，結果立刻又換帳號
15. 身為使用者，我希望等待期間帳號的窗口 reset、不再需要切換時，所有被擋住的 session 立刻在原帳號繼續，這樣不會為了一個不再需要的切換一直等
16. 身為使用者，我希望一輪只切一次帳號，而且所有 session 挑到同一個帳號，這樣不會 A 切到 2、B 又切到 3
17. 身為使用者，我希望 statusline 寫出還在等哪些 session (專案名稱，加上我用 `/rename` 取的名字)，以及卡在對話框的原因，這樣我知道該去哪裡處理
18. 身為沒有參與的 session 的使用者，我希望 `⏸ Paused` 那一行說明它在等其他 session compact，這樣我知道它為什麼停著
19. 身為使用者，我希望在讓別人等很久的 session 裡下 `/smart-compact-exempt`，這樣其他 session 不用再等它
20. 身為使用者，我希望在任何終端機下 `smart-compact status` 看到這一輪的登記板 (還在等的、compact 中、已完成、豁免、不參與與原因)，這樣不用切到每個 session 去看
21. 身為使用者，我希望在任何終端機下 `smart-compact exempt <session>` 豁免某個 session，這樣卡在很長 tool 裡、打不了指令的 session 也能被豁免
22. 身為使用者，我希望在任何終端機下 `smart-compact unhold <session>` 讓某個被擋住的 session 不要再等，退回待命，這樣我手動 compact 完的 session 不會一直凍著
23. 身為使用者，我希望 `smart-compact` 有 zsh completion，可以補全子指令與 session，這樣不用記 session 的名稱
24. 身為使用者，我希望等待不設逾時，因為一個 task 要做多久沒辦法預估，而我隨時可以用 exempt 或 unhold 介入
25. 身為使用者，我希望 Claude Code 的 session 紀錄格式改版、讀不懂時，系統退回只看自己的 session，這樣最壞只是失去多 session 的好處，不會卡住
26. 身為使用者，我希望死掉的 session (被 kill、當掉) 不會被一直等，這樣殘留的紀錄不會卡住一輪
27. 身為使用者，我希望某個 session 在結束一輪之前被 kill，下一個檢查的 session 能接手判斷並結束這一輪，這樣登記板不會殘留
28. 身為使用者，我希望切帳號失敗的帳號在這一輪不再重試，而且 statusline 看得到，這樣不會一直重試一個切不過去的帳號

## Implementation Decisions

### 一輪與登記板

- **一輪**從某個切換點真的想切帳號時開始，由那個 session 在機器層級的鎖底下建立這一輪的登記板。切換點有兩個：gate 判斷目前帳號用完、要切換 (不論這個 session 接著能不能進入強制切換)，以及計畫切換 compact 完後，spec A 的計畫切換查詢說有更好的帳號
- 計畫切換的 `armed`、`stopped` 不算一輪開始。它們只代表預算低，可能好幾個 task 之後才停下，預算回升還會取消。在那時就開始一輪的話，其他 session 的 compact 會被擋住很久，而這個 session 最後可能根本不切
- **需要切換**的定義：目前帳號用完了，或計畫切換查詢說有更好的帳號。兩者都不成立時就是不再需要切換
- **一輪結束**：切完帳號的 session，或第一個發現「不再需要切換」的 session，在機器鎖底下清掉整個登記板。切換失敗時不清，這一輪繼續。不再需要切換時，不論登記板上還有誰，所有被擋住的 session 都放行，在原帳號繼續。登記板只擋「切換」，從不擋「在原帳號繼續」
- **自我修復**：結束一輪的 session 沒清掉登記板就死了的話，下一個檢查的 session 會重新判斷是否需要切換，不需要就由它清掉
- **機器鎖**是每次讀寫登記板時才拿、寫完就放的短暫互斥鎖，用跟現有狀態檔相同的 `flock` 做法，process 死掉時 kernel 會自動釋放。誰都可以拿，不屬於發起這一輪的 session。helper (`cswap list`) 不在鎖底下呼叫：先在鎖外問 helper，拿到鎖後重讀登記板確認狀態沒變才寫入
- 登記板放在跟現有的機器層級 hold 檔相同的 `/tmp/claude-<uid>/` 底下

### 登記板記錄的進度

| 狀態 | 誰寫入 | 意思 |
|---|---|---|
| `sent` | 替閒置 session 送 `/compact` 的 session | 已經送了，別再送。120 秒內沒有進到 `compacting` 就視為鍵遺失，可以重送 |
| `compacting` | 那個 session 自己的 `PreCompact` (登記板存在時，任何 compact 都寫) | 正在 compact，不論 Claude Code 回報的 status 是什麼都要等它。超過 900 秒視為失敗 |
| `compacted` | 那個 session 自己的 `PostCompact` (登記板存在時，任何 compact 都寫，包括 `PreCompact` 時登記板還不存在的那一次) | 這一輪完成了 |
| `exempt` | `/smart-compact-exempt` 或 `smart-compact exempt` | 這一輪不用等它 |

另外記錄這一輪切換失敗的帳號 (spec A 的切換確認失敗時)，這一輪不再當成目標。

### 點名：還要等誰每次重新算

還要等的 session 不存在登記板上，而是每次檢查時從 Claude Code 的 session 紀錄 (`~/.claude/sessions/<pid>.json`) 算出來。一個 session 要等，條件是以下全部成立，而且它在登記板上不是 `compacted` 或 `exempt`：
- **活著**：pid 存在，而且紀錄的 `procStart` 等於 `/proc/<pid>/stat` 的第 22 欄，這樣可以擋掉 pid 被重用的情況。Claude Code 當掉時會留下殘留的紀錄，而且在 WSL 與 container 裡不會自動清
- **是互動的 CLI session**：`entrypoint` 是 `cli`。SDK (`sdk-*`) 與 `claude -p` (`sdk-cli`) 排除
- **狀態**：`status` 是 `busy` (包括只有 subagent 在跑)、`waiting` (卡在權限確認、`/btw` 面板之類的對話框)，或 `idle`/`shell` 而且 cache 還熱
- **有送鍵的後端**：那個 session 自己的 hook 記錄過它的 tmux pane 或 screen window。Claude Code 的紀錄只記 tmux，所以送鍵目標由每個 session 自己的 smart compact 狀態提供，用 `sessionId` 對應
- **context ≥ 200k**：從那個 session 的 transcript 算 (算法同 spec B)。transcript 用 `sessionId` 找 (`~/.claude/projects/*/<sessionId>.jsonl`)，因為 Claude Code 紀錄裡的 `cwd` 在 session 中途會變
- 另外，登記板上是 `compacting` 的 session 不論上面的條件都要等，直到它變成 `compacted` 或逾時

Claude Code 的 session 紀錄沒有公開文件，格式可能改版。讀取它的程式碼集中在一處，讀不到或看不懂時當作沒有其他 session，退回單一 session 的行為。

### cache 熱度

- 熱到 `max(主對話最後一筆 api-request 紀錄的時間, 最後一筆 away_summary 紀錄的時間) + 1 小時`。api-request 紀錄是 transcript 裡 `type` 為 `api-request`、`querySource` 為 `repl_main_thread` 的紀錄
- 讀不到這兩種紀錄時，退回用最後一筆 assistant 紀錄的時間，再讀不到就當作冷的
- `/btw` 會刷新主對話的 cache 卻不留紀錄，所以算出來的熱度可能偏冷。這只會讓系統少 compact 一個 session，不會對冷的 session 白花錢，所以接受

### 兩種切換怎麼讓名單上的 session compact

- **強制切換**：不送鍵給正在工作的 session。帳號到門檻是所有 session 都看得到的事，它們下一個 tool 事件 (主 agent 或 subagent) 的 gate 會判斷要切換，於是進入強制切換。因為登記板擋住了切換，它們看到的一定還是舊帳號的狀態
- **計畫切換**：不打斷別人。名單上的 session 可能自己觸發計畫切換、被使用者手動 compact，或一直工作到用量碰到門檻，變成強制切換。等待的上限就是用量碰到門檻
- **閒置但 cache 還熱的 session**：一輪進行中，每個檢查登記板的 session (在 `waiting` 等待的，或 gate 正在暫停的) 都在機器鎖底下，對每個 `status` 是 `idle`/`shell`、cache 還熱、context ≥ 200k、輸入框是空的 session 送 `/compact`，並在登記板記 `sent`，已經是 `sent` 而且還沒逾時的不再送。一輪一開始就送，不等到最後，因為等到最後 cache 可能已經冷了，而 compact 完之後 cache 冷不冷已經無所謂
- **卡在對話框的 session** (`status` 是 `waiting`)：一律不送鍵，因為對話框會吃掉按鍵，Enter 會核准 tool，數字會直接選中選項 (例如存成永久權限規則)。但它仍然在等待名單上，使用者回應對話框之後，它下一個事件就會進入流程
- **計畫切換中被使用者打斷的 session** (在 `stopped` 時使用者送了 prompt，退回 `standby` 並設 suppress)：仍然在名單上，等它被手動 compact 或豁免。強制切換本來就不會因為使用者打字而退出
- **`/smart-compact-skip` 與 suppress 都不會讓 session 離開名單**：它們只代表「smart compact 不要主動 compact 這個 session」，而切帳號仍然會讓它付出全價重讀的代價。離開名單只能靠豁免

### 一輪進行中，所有 compact 都在 PostCompact 擋住

- 一輪進行中 (登記板存在)，任何 compact 的 `PostCompact` 都擋住，直到這一輪結束：smart compact 自己送的、使用者手動下的、Claude Code 的 auto-compact、別的 session 替它送的
- 擋住期間是 `waiting`。這一輪結束時，自己送的 compact 照 spec B 的規則送後續的鍵，其他三種不送任何東西 (auto-compact 結束後 Claude Code 會自己接著做)
- 擋住的 session 可以用 `smart-compact unhold` 或 kill 它的 PostCompact hook 解除，退回 `standby`，不送「繼續」

### 切換：一輪只切一次

- 所有切換點 (gate、計畫切換的挑帳號) 在還有人要等時都不切。gate 原本要切換時，改成跟帳號用完時一樣暫停。gate 原本就放行的 (帳號沒用完) 照常放行，所以由計畫切換開始的一輪進行中，沒參與的 session 仍然照常工作
- 名單清空後，第一個在機器鎖底下確認登記板還在、名單仍然是空的 session，在鎖外重新問 helper 確認仍然需要切換，再用 spec A 的規則挑帳號並切換，接著清掉登記板
- 其他 session 拿到鎖時發現登記板已經不在，就放下鎖重新問 helper，不會直接切換。因為 spec A 的挑法只用全機共用的資料，它們會同意剛切到的帳號就是最好的，所以不會再切一次。只有新帳號也用完時，才會照一般規則開始新的一輪
- 切換失敗的帳號記在登記板上，這一輪不再試，改挑下一個候選帳號

### statusline

- 自己 compact 完、在等其他 session：第三行顯示 `[waiting for N sessions to compact: <專案>, <專案> (<名稱>)]`。名稱只在使用者用 `/rename` 取過時顯示 (Claude Code 紀錄的 `nameSource` 是 `user`)。卡在對話框的 session 在名稱後面接上原因，例如 `: permission prompt`
- 名單清空但帳號都用完：第三行不加標籤，由 `⏸ Paused` 那一行說明 (同 spec B)
- 沒有參與的 session 的 gate 因為登記板而暫停：`⏸ Paused: waiting for N sessions to compact: …`
- 這一輪有帳號切換失敗：顯示失敗的帳號編號

### 使用者指令

- **豁免** (別等它)：在那個 session 裡下 `/smart-compact-exempt`，或在任何終端機下 `smart-compact exempt <session>`
- **unhold** (它別等了)：只有 shell 版，`smart-compact unhold <session>`，因為被擋住的 session 介面是凍住的。它對那個 session 的 PostCompact hook 送 SIGTERM，hook 照現有的 signal 處理退回 `standby`。PostCompact hook 的 pid 由它自己在擋住時記在 session 的狀態裡，跟現在 hwap 記錄 `pc_pid` 的做法一樣
- **status**：`smart-compact status` 列出這一輪的登記板：還在等的、compact 中、已完成、豁免、不參與 (與原因)、被擋住的 session
- `<session>` 可以是專案名稱或使用者取的名稱，有歧義時列出候選並要求更明確
- `smart-compact` 由 role 部署到 `~/.local/bin`，跟 `claude-screen` 一樣，並附 zsh completion，補全子指令以及登記板上與被擋住的 session

## Testing Decisions

- **好的測試**：從 stdin 餵 hook 的 JSON、執行 `smart-compact` 指令，只檢查外部看得到的結果：hook 的 stdout、登記板與狀態檔、fake tmux/screen 收到的鍵、fake cswap 收到的呼叫、指令的輸出。不檢查內部函式
- **主要 seam：同一個 hook seam，同時模擬好幾個 session**。新增的 seam 只有一個：Claude Code 的 session 紀錄目錄與 transcript 目錄的路徑可以用環境變數換掉，就像現有的 `IC_TMP_BASE`、`HWAP_HINT_DIR`。測試啟動幾個 `sleep` process 當成活著的 session，依它們的 `/proc` 寫出對應的紀錄 (含正確的 `procStart`) 與假 transcript (含 `api-request`、`away_summary`、assistant 的 usage)，這樣存活檢查會真的被跑到
- **要涵蓋的情境**：強制切換時第二個 session 在下一個事件被拉進來、計畫切換時等其他 session、閒置熱 session 被送 `/compact` 而冷的不送、`waiting` 的 session 不送鍵但要等、SDK 與沒有 mux 的不等、死掉與 pid 被重用的紀錄被忽略、紀錄格式看不懂時退回單一 session、`sent` 逾時重送、`compacting` 逾時、所有種類的 compact 都被擋住、窗口 reset 時一輪結束、一輪只切一次、切換失敗不重試、結束一輪的 session 死掉後由別人清掉、exempt 與 unhold
- **`smart-compact` 指令**：用同樣的環境變數直接執行，檢查輸出與登記板的變化。zsh completion 沿用 `tests/claude-screen-completion.zsh` 的做法
- **環境**：只在 Docker 裡測試，不部署到這台機器 (使用者 2026-12-03 的決定)。部署由使用者自己決定。`bash tests/run` 與 role 的實際執行 (跑兩次，第二次 `changed=0`) 都在 Docker 裡跑
- **沒有真實 session 的端到端測試**：開兩個真的 Claude Code session 實測一輪，需要登入的帳號與部署到真實機器，所以不在這份 spec 的驗收裡。多 session 的行為由 hook seam 模擬好幾個 session 來驗證，真實環境的試用由使用者在部署後自行決定

## Out of Scope

- 輸入框有草稿時用 Ctrl+S 暫存再 compact：先做 spike 驗證 Claude Code 會在 `/compact` 後把草稿還原回輸入框，以及中文輸入法選字中的文字不受影響。送 Ctrl+S 之前不需要先確認輸入框的內容穩定，因為英文輸入時最壞只是多了幾個雜字接在 `/compact` 的摘要指示後面。通過後另外當成小變更，修改「輸入框有草稿就不參與」的條件
- 跨機器的協調：cswap 的帳號是每台機器各自的，這份 spec 只處理同一台機器上的 session
- 預算等待的狀態顯示 (`waiting: budget until …`)：spec B 已經拿掉這個等待
- 等待逾時：一個 task 要做多久無法預估，所以不設逾時，改由 exempt 與 unhold 讓使用者介入

## Further Notes

- 依使用者的決定，這份 spec 在 spec B 完成之後才開始
- Claude Code 的 session 紀錄、transcript 的 `api-request` 與 `away_summary` 紀錄、權限對話框的按鍵行為，都是 2026-12-03 從 Claude Code 2.1.335 的程式碼查到的，都是沒有公開文件的內部行為。實作時先確認當時的版本仍然如此
- 實測：新 session 的第一次回覆 context 就有 39k 到 114k，compact 後是 83k 到 133k，這是 200k 門檻的依據

## Tickets

由 `/mattpocock-skills:to-tickets` 在 2026-12-03 切出，依 blocking 順序排列。三份 spec 依序進行，spec 內互不依賴的 ticket 才並行。

| issue | ticket | blocked by |
|---|---|---|
| #65 | C1：點名與 smart-compact status (唯讀) | 無 |
| #66 | C2：登記板與一輪 (強制切換) | #65 (C1) |
| #67 | C3：計畫切換加入一輪 | #66 (C2) |
| #68 | C4：一輪進行中擋住所有 compact，以及 unhold | #66 (C2) |
| #69 | C5：替 cache 還熱的閒置 session 送 /compact | #66 (C2) |
| #70 | C6：豁免與 zsh completion | #66 (C2)、#68 (C4) |
| #71 | C7：statusline 顯示登記板 | #66 (C2) |
