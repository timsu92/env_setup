# Spec F：送出輸入框草稿交給 hook 擋下，改用 tmux 啟動器

Issue：#130

## Problem Statement

smart compact 在切帳號前要往 Claude Code 的輸入框打 `/compact`。框裡有使用者還沒送出的字 (輸入框草稿)，而 Ctrl+S 的暫存位又已經放著使用者自己存的暫存草稿時，現在的做法是從畫面把輸入框草稿讀下來、清框、compact 完再打回去。這條路在 spec D 與 spec E 一路補到今天，還是有幾個使用者在意的問題：

- **很複雜，而且還是會等**：畫面上分不出軟換行與真換行，草稿超出框高度時要移動游標一列一列讀，清框時一次只按一個 Ctrl+U、每按一下就重讀畫面。即使做到這樣，框裡只要有使用者貼上的 `[Pasted text …]` 或圖片，原文就讀不回來，只能停下來等使用者自己處理
- **還是會丟東西**：被擋下的 slash command 由程式把原文打回去，打回去的只有字，圖片就沒了，而且會自動送出。placeholder 在字中間被硬切成兩列時 (一長段中文後面直接貼圖) 認不出來，清框再打回也會丟圖
- **screen 拖住整個設計**：screen 讀不回框裡的字，每一條規則都要另外替 screen 想一套比較弱的做法
- **被擋下的 prompt 送回時的比對很重**：要把 hook 拿到的原文排版成畫面的樣子逐行比對，光這一段就約 200 行，難處同樣是軟換行與 placeholder
- **smart compact 的測試每次都跑很久**：改一點東西就要等很久才知道結果，使用者想知道時間花在哪裡

2026-12-19 的實測找到了繞過這些問題的關鍵事實：`UserPromptSubmit` hook 拿得到完整的 prompt (貼上的原文包在 `<pasted_content>` 裡、`[...Truncated text …]` 也是全文、圖片在 `attachments[].file_path`)，而且 hook 擋下 prompt 時，Claude Code 會連 placeholder 與圖片一起原樣放回輸入框。

## Solution

- **暫存位被占用時，不再清框，改成送出輸入框草稿**：smart compact 替使用者按 Enter，`UserPromptSubmit` hook 把它擋下，Claude Code 原樣放回輸入框 (貼上的文字與圖片都在)。中間趁 hook 還在等的時候把暫存草稿存回暫存位、送出 `/compact`，`/compact` 排隊等 hook 結束就執行。輸入框草稿不會送給 model，整段約 0.6 秒
- **compact 完送「繼續」用同一套做法**
- **被擋下的 prompt 送回時用寬鬆比對**：分不出來的部分 (換行種類、placeholder 的內容) 都當成一樣，其他確定的文字相同就送
- **被擋下的 slash command 帶圖時能還原圖片**：用貼上圖檔路徑的方式把圖片放回去
- **拿掉 screen 支援**：`claude` 不在 tmux 裡時，啟動器自動把它開在 tmux 裡，按 Ctrl+Z 一樣回到外層 shell，`fg` 接回
- **找出 smart compact 的測試為什麼那麼久**並縮短

## User Stories

### 輸入框草稿

1. 身為 Claude Code 使用者，我要 smart compact 在我框裡有輸入框草稿、暫存位又有暫存草稿時照樣能 compact，所以我不必因為留了草稿就錯過切帳號前的 compact
2. 身為使用者，我要我的輸入框草稿在 compact 之後原樣回到框裡，所以我回來時可以接著打
3. 身為使用者，我要輸入框草稿裡貼上的文字 (`[Pasted text …]`、`[...Truncated text …]`) 與圖片 (`[Image #N]`) 都保留，所以我不必重新貼一次
4. 身為使用者，我要我的暫存草稿在流程結束後還在暫存位，所以我按 Ctrl+S 叫得回來
5. 身為使用者，我要 smart compact 絕對不會把我沒打算送出的輸入框草稿送給 model，所以寫到一半的想法不會被當成指令執行
6. 身為使用者，我要框裡有對話框這類流程看不懂的狀態時，流程停下來等，而不是亂按鍵，所以不會誤按到對話框的選項 (例如核准了我沒打算核准的 tool)
7. 身為使用者，我要流程等太久 (超過 120 秒) 時一律擋下我的輸入框草稿，所以就算 smart compact 的程序死掉，我的草稿也不會被送出
8. 身為使用者，我要流程停下來等的時候，`smart-compact status` 跟現在一樣顯示「強制流程正在等看不懂的輸入框」，所以我知道該去看一下輸入框
9. 身為使用者，我要框是空的時照舊直接 compact、暫存位空著時照舊用 Ctrl+S，所以常見情況的行為不變
10. 身為同時開好幾個 session 的使用者，我要 nudge 替別的 session 送 `/compact` 時也用同一套做法，所以每個 session 的草稿都受到同樣的保護
11. 身為使用者，我要 compact 完 smart compact 送「繼續」時，我的輸入框草稿一樣留在框裡、不被送出，所以 agent 繼續工作的同時我的草稿還在
12. 身為使用者，我要子 agent 的回報、背景 shell 的通知這些系統送進來的訊息在流程中照常送達，所以它們不會被擋掉而永遠消失
13. 身為使用者，我要在流程中自己送出的 prompt 照現有規則處理 (被擋下、compact 完再送)，所以它不會跟輸入框草稿搞混

### 被擋下的 prompt

14. 身為使用者，我要被擋下的 prompt 在 compact 完自動送出，即使它有貼上的文字或圖片、或是很長看不完，所以我不必自己再按一次 Enter
15. 身為使用者，我要我改過被放回的 prompt 時 smart compact 不送，所以它不會送出我不要的版本
16. 身為使用者，我要被擋下的 slash command 帶的圖片在放回時還原，所以送出時 model 看得到圖

### 啟動器

17. 身為使用者，我要照常打 `claude` 就自動開在 tmux 裡，所以 smart compact 能自動 compact，而我不必記得先開 tmux
18. 身為使用者，我要在 Claude Code 裡按 Ctrl+Z 回到外層 shell、`fg` 接回，跟現在一樣，不論我用的是有自訂 `fg`/`bg` 的 zsh、一般 zsh 還是 bash
19. 身為使用者，我要 detach 之後用 `tmux ls` 找得到 Claude Code 的 session，所以我知道怎麼接回去
20. 身為使用者，我要我自己開的 tmux session 裡 Ctrl+Z 的行為不受影響
21. 身為使用者，我要在 VS Code 的 terminal、非互動的子指令、已經在 tmux 裡、或機器上沒有 tmux 時，`claude` 照舊直接執行
22. 身為使用者，我要已經裝過舊版的機器重跑 playbook 後，舊的 `claude-screen` 與它的 zsh 片段被清掉，所以不會留下兩套啟動方式

### 維護者

23. 身為維護者，我要清框再打回、超出框高度的掃描、逐個 Ctrl+U、遇到 placeholder 就等、screen 這些程式與測試整段拿掉，所以之後要讀、要改的程式少很多
24. 身為維護者，我要知道 smart compact 的測試時間花在哪裡並縮短，所以改一點東西不必等很久
25. 身為維護者，我要文件與 spec E 裡被推翻的段落都改寫成現況，所以讀到的永遠是現在的行為
26. 身為第一次認識 smart compact 的人，我要一支從頭介紹這個產品的影片，所以我知道它在做什麼、怎麼運作

## Implementation Decisions

### 暫存位被占用時的新流程

- **適用條件**：框裡有輸入框草稿，而且暫存位已經有暫存草稿。框是空的時照舊直接打 `/compact`，暫存位空著時照舊用 Ctrl+S。強制流程與 nudge 用同一套
- **步驟** (2026-12-19 實測的改良流程，每一步都看框的內容再決定，不照固定時間按鍵)：
  1. 讀一次框，確認框裡有字、沒有對話框 (沿用現有的框狀態判斷)，不需要讀完整的草稿。框上方有排隊的訊息時照樣進行，`/compact` 會排在那些訊息後面 (沿用 #106)
  2. 寫下記號，按 Enter 送出輸入框草稿。hook 開始執行並等待，不立刻回應
  3. 等框已經不是送出前的輸入框草稿，而且連續兩次讀到一樣 (穩定)。以「框變了」當起點，不以「hook 已經開始」當起點，因為 CPU 忙的時候畫面可能比 hook 晚更新
  4. 框裡有東西 (閒著時 Claude Code 會在送出的當下把暫存草稿叫回框裡) 才按 Ctrl+S，確認框變空。框是空的 (agent 忙著時暫存草稿不會回來) 就不按，因為這時按 Ctrl+S 會把暫存草稿叫出來
  5. 等 hook 拿走記號，確認框是空的，打 `/compact`，確認框剛好是 `/compact` 才按 Enter。`/compact` 會顯示 `Queued`，等 hook 回應之後才執行
  6. 等框不再是 `/compact` 並穩定。框裡有東西 (送出 `/compact` 也會把暫存草稿叫回來) 就再按一次 Ctrl+S，確認框變空
  7. 通知 hook 可以回應。hook 回 `decision:block`，Claude Code 把輸入框草稿放回空的框裡，排隊的 `/compact` 接著執行
- **時間**：每次輪詢與穩定判斷的間隔 0.05 秒 (實測 Claude Code 每次反應最慢 32 ms，CPU 爭用下也全部成功)。整段中位數約 0.6 秒，CPU 爭用時約 1.1 秒。不在框裡顯示 spinner
- **不符合預期時暫停輪詢**：任何一步看到的框不是預期的內容時，不按下一個鍵，暫停並每隔一段時間重看，等框回到這一步預期的狀態再繼續。`smart-compact status` 沿用「強制流程正在等看不懂的輸入框」那一列，因為現象與使用者要做的事 (去看一下輸入框) 都一樣。不另外偵測使用者是不是在打字，因為整段只有約 0.6 秒
- **hook 的逾時**：hook 等控制端通知最多 120 秒，逾時一律 block，輸入框草稿回到框裡 (可能跟還在框裡的暫存草稿接在一起，中間隔一個換行)，絕不送出。`UserPromptSubmit` 在 Claude Code 設定裡的 timeout 是 691200 秒，所以逾時完全由 hook 自己決定
- **邊界**：暫存草稿跟輸入框草稿一字不差時，第 3 步的「框變了」永遠不會成立，照暫停與逾時的規則處理
- **保險**：hook 擋下輸入框草稿時，把完整的 prompt (含圖檔路徑) 存進 session 目錄當備份，不自動打回，只在放回失敗時讓使用者找得到

### hook 怎麼認出輸入框草稿

- **記號之後的第一則**：控制端按 Enter 前寫下記號，hook 把記號之後第一則不是 handback 的 `UserPromptSubmit` 當成輸入框草稿，拿走記號、擋下，不存成要重送的 prompt，compact 完也不送。不拿畫面讀到的文字跟 prompt 比對：控制端按下的 Enter 送出的一定是框裡的內容，就算使用者在讀畫面與按 Enter 之間改了幾個字，那仍然是使用者沒打算送出的草稿
- **handback 一律放行**：`<task-notification>` (背景 shell、subagent、Monitor) 與 `<agent-message` 開頭的 prompt 照到達順序觸發 hook，擋下會被 Claude Code 直接丟掉、不再重送，所以一律放行，也不拿走記號。payload 沒有來源欄位，使用者自己打出同樣開頭的文字時一樣會被當成 handback
- **其他 prompt**：使用者在流程中自己送出的 prompt 排在輸入框草稿之後才觸發 hook，照現有的「被擋下的 prompt」規則處理。smart compact 自己送的「繼續」與被擋下的 prompt 重送照常放行
- **不需要新的 phase**：流程有沒有在進行由現有的 phase 判斷，記號只是一個檔案

### 送「繼續」

- 強制流程打斷過 agent、compact 完要送「繼續」，而框裡有輸入框草稿、暫存位又被占用時，用同一套步驟，把 `/compact` 換成「繼續」
- 「繼續」會觸發 `UserPromptSubmit`，hook 放行它。一定要等 hook 拿走記號才打「繼續」，否則 agent 忙著時兩個 hook 同時跑，「繼續」可能先搶到記號 (實測兩次 Enter 只隔幾毫秒時 8 次有 3 次)
- 送出「繼續」之後框裡還是「繼續」，就是被擋了，不按 Ctrl+S (否則會把「繼續」存進暫存位、蓋掉暫存草稿)，照暫停的規則處理

### 被擋下的 prompt 送回

- **寬鬆比對**：compact 完讀一次當下的框，跟 hook 拿到的原文比，不另外留放回當下的快照。比對規則：
  - 框裡的換行與空白都當成空白，不分軟換行或真換行
  - `[Pasted text …]`、`[...Truncated text …]`、`[Image #N]` 各對應原文裡的一段貼上或一張圖，內容不比
  - 框太高、只看得到一部分時，看得到的那段要能在原文裡依序找到
  - 其他確定的文字都一樣才按 Enter，不一樣就表示使用者改過，不送
- **placeholder 的辨認**：placeholder 被換行切開時，同時用「列與列之間加空白」與「列與列直接接起來」兩種接法比對，任一種比中就算 (E14 實測：47 個中文字接圖片會被切成 `[I` / `mage #1]`)。認得的寫法包括 Claude Code 自己的四種：`[Pasted text #N (+M lines)]`、`[Image #N]`、`[...Truncated text #N +M lines...]`、`[✦ Team setup guide #N]`
- **Claude Code 沒有放回時由程式放回**：被擋下的是 slash command，或暫存草稿被別的動作蓋掉而沒有回來時，程式把原文放回框裡。原文裡的貼上照貼上放回，`[Image #N]` 的位置改用 bracketed paste 貼上 `attachments[].file_path` 的絕對路徑 (效果跟把圖拖進 terminal 一樣，Claude Code 會變成 `[Image #N]`、送出時帶著圖)，不用 `@路徑` (那是提及檔案，prompt 裡會留著路徑文字)。路徑插在文字中間時的位置在實作時實測

### tmux 的 copy mode

- tmux 的 copy mode 不再自動退出：強制流程、計畫流程與 nudge 看到 copy mode 都先等，使用者還在捲動、移動游標或框選就一直等，停手滿 120 秒才退出 copy mode 接著做

### 拿掉的東西

- 暫存位被占用時的清框再打回、超出框高度時一列一列讀的掃描、逐個 Ctrl+U 清框、遇到 `[Pasted text …]` 或圖片就等、把原文排版成畫面樣子的逐行比對，以及只為這些存在的 state 欄位、草稿檔欄位、鎖與畫面指紋，連同它們的測試列
- screen 的全部支援：hook 裡的 screen 路徑、`hardcopy` 讀框、screen 專用的訊息與文件段落、點名條件裡的 screen

### tmux 啟動器

- **`claude-screen` 換成 `claude-tmux`**，結構照舊：已經在 tmux 裡、在 VS Code 的 terminal、不是 tty、非互動的子指令 (`-p`、`--version`、`mcp` 等) 時直接執行 claude，機器上沒有 tmux 時也直接執行。在 screen 裡開時一樣包一層 tmux。process 名稱維持 `claude`，照舊設 `CLAUDE_CODE_NO_FLICKER=1`
- **用 tmux 的預設 server**，session 名稱照舊 `claude-<shell 的 pid>-<時間>`，`tmux ls` 看得到，`tmux attach -t <名稱>` 接回
- **Ctrl+Z**：Claude Code 直接當 pane 的程序時，按 Ctrl+Z 會因為 orphaned process group 收不到 SIGTSTP 而卡住 (實測)。所以啟動器在自己開的 pane 設標記 `@claude_launcher`，並在每次開 session 時對 server 下條件式綁定：標記成立時 `suspend-client` (回到外層 shell，Claude Code 照跑)，否則把 Ctrl+Z 原樣送進 pane。重複下同一個綁定不會累積。使用者自己在 tmux.conf 綁過 C-z 時會被蓋掉
- **不動的 server 設定**：環境變數 (新 session 拿 server 的環境，使用者決定不處理)、`escape-time`、`focus-events`
- **24-bit 顏色**：外層 terminal 的 `COLORTERM` 是 `truecolor`/`24bit` 時，啟動器設 `CLAUDE_CODE_TMUX_TRUECOLOR=1`，否則 Claude Code 在 tmux 裡會自己降成 256 色。tmux 把 24-bit 傳到外層要這個 client 有 RGB，所以啟動器同時以 `tmux -T RGB attach` 接上 session，只有這個 client 拿到 RGB。tmux role 的 tmux.conf 不加 RGB，因為它在 server 啟動時只讀一次，沒辦法依各個 client 的外層判斷，而 tmux 3.6 以前也不看 client 的 `COLORTERM` (實測 3.4、3.5a，見 #131)。3.6 以上會自己依 `COLORTERM` 處理
- **參數**：tmux 會把結尾是 `;` 的參數當成命令分隔，啟動器要讓每個參數原樣傳到 claude
- **role**：`claude_code` 的依賴從 `screen` 換成 `tmux`。alias 片段改名成 `65-claude-tmux.zsh`，補完片段改名成 `97-claude-tmux-completion.zsh`，舊的 `claude-screen` 與兩個舊片段用 task 刪掉。`screen` role 本身不動

### 測試耗時

- 量測 smart compact 的每支測試 (hook 全套的各檔、e2e 的各情境) 花多少時間，找出時間花在哪裡：固定的 sleep、每次在容器裡重新安裝套件、建 image、逾時類的測試真的在等時間等等
- 改善時不改斷言、不拿掉測試列，只改等待方式與環境準備。量測結果與改善前後的時間寫進 ticket 的 resolution comment

### 文件與影片

- `docs/smart-compact.md`：改寫 E10 (#125) 標了「spec F 會改寫」的段落，刪掉 screen 的段落，草稿相關的用詞照 GLOSSARY 的「輸入框草稿」與「暫存草稿」
- spec E 裡被推翻的決定 (超出框高度的草稿一行一行讀下來、草稿裡的圖片跟 `[Pasted text …]` 一樣處理、清除超出框高度的草稿只看畫面) 直接改寫成現況並註明是 spec F 推翻的，在 #115 留 comment
- 介紹影片 (#126，從 spec E 搬過來) 是最後一張 ticket，照它的本文做整體重新介紹

## Testing Decisions

- **好的測試**：只看外部行為，也就是送進輸入框的按鍵、框最後的內容、暫存位的內容、送給 model 的 request、hook 的輸出、state 與 CLI 的輸出，不測內部函式
- **seam** (使用者 2026-12-19 確認)：
  - **Docker e2e** (`tests/roles/claude_code/smart-compact-e2e.sh`，真的 Claude Code 加假的 Messages API 與假的 cswap)：主要的 seam，因為新流程依賴真的 Claude Code 的行為。情境涵蓋新流程 (單行、多行、`[Pasted text]`、圖片、兩者混合 × 閒著與忙著、暫存位本來就空、hook 等待中回合結束)、送「繼續」、被擋下的 prompt 寬鬆比對重送、slash command 帶圖還原、不符預期時暫停與逾時 block。2026-12-19 實測的 probe 改寫成正式情境
  - **hook 全套** (`tests/run`，fake tmux)：記號、handback 放行、記號之後第一則才擋、120 秒逾時、寬鬆比對的各種組合。fake tmux 要能模擬送出時叫回暫存草稿、Ctrl+S 的語意 (框空時叫出暫存、框有字時存入並覆蓋)、block 放回。拿掉的功能的測試列一起刪或改
  - **啟動器** (`tests/claude-launcher.zsh`，在 `tests/run` 裡，fake tmux)：分支邏輯 (直接執行的各種情況、參數傳遞、session 名稱、綁定與標記的指令)
  - **Docker 裡的真 tmux 啟動器測試** (新增，跟 e2e 一樣需要 Docker、不放進 `tests/run`)：Ctrl+Z 回到外層 shell、`fg` 接回、只有啟動器開的 pane 會暫停 client。外層 shell 用三種驗證：載入 `00-zsh-core.zsh` 的 zsh (自訂 `fg`/`bg`)、沒有它的 zsh、bash
- **role**：照 CLAUDE.md 在 Docker 跑兩次，第二次 `changed=0`，並確認舊的 `claude-screen` 與兩個舊片段被刪掉、新的啟動器與片段在位
- **只在 Docker 裡跑**，本機不執行測試、hook、cswap 或 claude
- **參考**：`docs/superpowers/spikes/` 底下 2026-12-19 的五份實測報告

## Out of Scope

- 新 tmux session 的環境變數 (使用者決定不處理)
- tmux 的 `escape-time` 與 `focus-events` (使用者的 tmux.conf 已經設好，啟動器不動)
- 偵測使用者在流程那 0.6 秒內打字並另外處理
- detach 後的列出與接回工具 (預設 server 用 `tmux ls` 就看得到)
- tmux 3.2/3.3 的相容性實測
- 測試本身的整理 (共用函式、重複的 helper)，只處理耗時

## Further Notes

- 這份 spec 疊在 spec E (#115) 之上，integration branch 從 spec E 的分支分出來，PR 加進 stack #80
- 決策來自 2026-12-19 的 grilling (使用者對 Q1 到 Q15 的回答) 與五份實測，實測報告收在 `docs/superpowers/spikes/`：`UserPromptSubmit` 拿到什麼、新流程能不能運作、0.05 秒夠不夠、送「繼續」、tmux 啟動器
- E14 (#129) 因為這份 spec 而不做，它的實測結果 (placeholder 的寫法、硬切) 已經寫進上面的決定
- 「輸入框草稿」「暫存草稿」兩個詞已經寫進 GLOSSARY.md
