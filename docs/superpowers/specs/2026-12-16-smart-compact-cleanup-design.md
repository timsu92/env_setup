# Spec E：smart compact 的行為修正、status 改版與結構整理

Issue：#115

## Problem Statement

smart compact 的四份 spec (A 帳號判斷、B 兩種流程合併、C 多 session 的一輪、D 使用者控制) 都做完了。使用者用 spec D 的介紹影片理解整套系統之後，跟整個 stack 的 review 一起對照，發現幾類問題：

- **有幾個行為不是使用者要的**：
  - 強制流程看不懂輸入框時，直接切帳號、不 compact，這個 session 在新帳號全價重讀整段 context。同樣是「不能碰輸入框」，開著對話框時卻是等它
  - 計畫流程的 `waiting` 在 PostCompact 程序被殺掉之後一直停著，強制流程則會回到 `standby`。影片講的是後者，計畫流程沒做到
  - 強制流程自己在 `waiting` 時收到的 prompt 沒有記下來，PostCompact 之後還可能多送一次「繼續」
  - 使用者接手之後自己 compact，不會切帳號，但 compact 剛做完正是切帳號最便宜的時候
  - 窗口 reset 之後原帳號又能用，helper 仍說要切，而擋住大家的只剩在等使用者操作的 session 時，大家照樣一直等
  - pause (旗標與 `paused`) 會因為換了帳號或窗口而自動解除，但它是使用者要求的
  - lib 缺少時計畫流程靜靜地 `exit 0`，使用者看不出 hook 壞了
- **`smart-compact status` 看不出 session 為什麼被等或不被等**：沒有 phase、看不到 skip 與 pause，說明也只是一個代號
- **程式結構難以維護**：
  - 共用的 `common-helpers.sh` 有 4177 行，計畫流程、強制流程、statusline 的東西混在一起，statusline 每次重繪都要讀完
  - role 裡的 comment 大量記錄變更的來歷 (日期、issue 編號、舊 hook 名稱)，違反 CLAUDE.md
  - 識別字還留著舊 hook 的前綴 (`IC_`、`HW_`、`__hw_`)，有些欄位名縮寫到看不出意思 (`wf`、`ns`、`tp`、`kd`、`ep`)
  - 同一段邏輯寫了好幾份 (暫存目錄路徑、讀 hook 輸入的欄位、phase 逾時表、block 輸出、設 suppress、screen 的 msgwait 包裝。screen 的支援後來由 spec F #130 的〈拿掉的東西〉整個拿掉)
- **文件與影片跟程式有出入**：`docs/smart-compact.md` 有幾處跟程式不一致，影片 8:43 說 paused 的 session 會被「一直等」也不對

## Solution

一份 spec 處理三件事：

1. **行為修正**：上面七個行為照使用者的決定改掉
2. **status 改版**：每個 session 一行，用一欄合併 phase 與它在等待切換中的狀態，再用一欄有顏色的中文說明寫出它現在怎麼了
3. **結構整理，不改行為**：依「誰會呼叫」把程式拆成八個檔，role 裡只留看了程式會覺得奇怪的 comment，其餘搬進 `docs/smart-compact.md`；改名、去重複

最後更新 `docs/smart-compact.md`、spec D 裡跟新決定衝突的段落，以及介紹影片。

## User Stories

### 行為修正

1. 身為使用者，我希望強制流程看不懂某個 session 的輸入框時不要直接切帳號，而是跟開著對話框一樣等它，這樣那個 session 不會在新帳號全價重讀
2. 身為使用者，我希望強制流程看不懂輸入框時仍然照常要求 agent 停下，這樣 agent 不會在快用完的帳號上一直跑下去
3. 身為使用者，我希望輸入框之後變得看得懂時，強制流程自己送出 `/compact` 接著做完，不用我介入
4. 身為使用者，我希望看不懂輸入框的那段期間，別的 session compact 完會等它，這樣切帳號時它不會被丟下全價重讀
5. 身為使用者，我希望計畫流程在 `waiting` 時 PostCompact 程序如果不見了，流程回到 `standby`，就像強制流程一樣，這樣 session 不會永遠卡在 `waiting`
6. 身為使用者，我希望強制流程在自己的 `waiting` 期間收到我送的 prompt 時，記下這則 prompt，等切完帳號再送出，而且不會再多送一次「繼續」
7. 身為使用者，我希望接手計畫切換之後，我自己手動 `/compact` 時，compact 完照計畫切換的規則問一次要不要換帳號，該換就換，不因為這個窗口已經不再計畫切換就不換，因為 compact 剛做完時換帳號最便宜
8. 身為使用者，我希望只有上一條的情況會因為 compact 開始等待切換；平常 `standby` 時的手動 compact 與 Claude Code 的 auto-compact 不會，免得其他 session 被拉著一起等的次數變多
9. 身為使用者，我希望 7 的 compact 換帳號時不送「繼續」，因為是我自己決定 compact 的
10. 身為使用者，我希望下過 `/smart-compact-skip` 的 session，7 的 compact 也不開始計畫切換，因為我說了這個窗口別管它；已經有其他 session 在等待切換時，任何 compact 都照舊加入，等它 compact 完再一起切
11. 身為使用者，我希望等待切換期間窗口 reset、原本的帳號又能用了，而擋住大家的只剩在等我操作的 session (開著對話框、`paused`、帶 pause 旗標) 時，就不切帳號，大家留在原帳號繼續工作
12. 身為使用者，我希望 11 只在擋住的全都是等我操作的 session 時才放行；還有 session 在自己跑、等一下就會 compact 時，照原本的設計等它
13. 身為使用者，我希望我下的 pause (旗標或 `paused`) 只有我能解除 (resume、skip、自己 compact、重開 session)，不會因為換了帳號或窗口就自動消失
14a. 身為使用者，我希望 cache 已經冷掉的 session 一律不被等，不論它在工作、卡在對話框還是閒置，因為切帳號時它反正要全價重讀
14b. 身為使用者，我希望在 tmux 裡捲動畫面留下的 copy mode 不會讓強制流程或 nudge 打不進字，因為 copy mode 只是我滑鼠滾了一下，退出不會弄丟任何東西
14c. 身為使用者，我希望 Ctrl+S 的暫存位已經被占用、草稿又長到超出輸入框高度時，smart compact 一樣能 compact，compact 完草稿原樣留在框裡，不用停下來等我送出或清掉草稿 (spec F #130 的〈暫存位被占用時的新流程〉推翻了原本的「把草稿讀下來、compact 完再原樣打回去」，現在整份草稿由 hook 擋下、Claude Code 原樣放回，不必讀出藏起來的行)
14. 身為使用者，我希望 smart compact 的 lib 缺少時，計畫流程與強制流程都回報錯誤，這樣我看得到 hook 壞了，而不是它默默不做事

### status

15. 身為使用者，我希望 `smart-compact status` 每個 session 有一欄同時顯示 phase 與它在等待切換中的狀態 (例如 `paused · to compact`、`armed +skip`)，這樣一眼看出流程停在哪
16. 身為使用者，我希望每個 session 有一欄中文說明，只寫它現在怎麼了，而且忘記這些設計的我也看得懂
17. 身為使用者，我希望說明依它對別人的影響上色：綠是正常運作或已完成，黃是別人在等它而要我處理，藍是自己會繼續跑完的步驟，灰是不參與，紅是異常
18. 身為使用者，我希望一個 session 同時符合好幾種情況時，只顯示最需要我注意的那一條，而且文字與顏色一致
19. 身為使用者，我希望 Claude Code 自己的狀態原樣顯示，phase 名稱維持英文，其他欄名與說明都是中文
20. 身為使用者，我希望 session 有我取的名字時，用括號接在專案名後面
21. 身為使用者，我希望表格上方的那一行不用「一輪」這種我會忘記的詞，直接說明在等什麼、等了多久、還在等幾個
22. 身為使用者，我希望輸出到 pipe 或設了 `NO_COLOR` 時不上顏色

### 結構整理

23. 身為維護者，我希望計畫流程、強制流程、兩者共用、statusline 也要用的程式分在不同檔案，分類依「誰會呼叫」，這樣找得到東西放在哪
24. 身為維護者，我希望共用的部分再依職責拆成常數與 state、輸入框、等待切換的登記板與點名、gate 幾個檔，每個檔都不會大到讀不完
25. 身為使用者，我希望 statusline 每次重繪只讀它需要的程式，不要每次都讀四千多行
26. 身為維護者，我希望 role 裡的 comment 只留看了程式會覺得奇怪、或有常見做法卻選了另一種的說明，其餘都在 `docs/smart-compact.md`
27. 身為維護者，我希望 role 裡沒有變更的來歷 (日期、issue 編號、舊 hook 名稱、討論過程)
28. 身為維護者，我希望識別字不再帶舊 hook 的前綴，從 Claude Code 的 session JSON 讀進來的欄位用可讀的變數名
29. 身為維護者，我希望同一段邏輯只有一份：暫存目錄路徑、讀 hook 輸入的欄位、phase 的逾時表、block 的輸出、設 suppress、行程的結束碼包裝 (spec F #130 的〈拿掉的東西〉拿掉了 screen，原本列的「screen 的 msgwait 包裝」已經不存在)
30. 身為使用者，我希望整理之後所有 session 的行為完全不變，正在跑的 session 在部署新版時也不會讀錯 state 或登記板
31. 身為使用者，我希望只安裝 statusline 時它照樣能用，不需要 smart compact 的檔案

### 文件與影片

32. 身為維護者，我希望 `docs/smart-compact.md` 描述的行為與程式一致，並說明新的檔案結構
33. 身為使用者，我希望 spec D 裡被這份 spec 推翻的段落改寫，讀檔案就看得到最後的行為
34. 身為使用者，我希望介紹影片更新成新的行為，並修正 8:43「一直等」的錯誤
35. 身為維護者，我希望 CLAUDE.md 的 commit type 列出 `test`

## Implementation Decisions

### 行為修正

- **強制流程看不懂輸入框** (使用者 2026-12-16 決定)：
  - 輸入框判斷為 `unsure` 時不再直接切帳號。啟動照常寫入 `queued` 並送出停下指示 (停下指示走 `additionalContext`，不碰輸入框)，但 `/compact` 先不打
  - 由背景程序每隔幾秒重看輸入框，看得懂之後才照原本的規則打 `/compact` (有草稿就先暫存)。背景程序用強制流程現有的那一套 (不繼承 hook 的 stdout，不讓 hook 等它)
  - 這段期間這個 session 留在等待切換的名單上，別的 session 照樣等它，跟對話框開著時一樣
  - nudge 也照原本的規則把它算成正在工作的 session：閒置的 session 要等它開始 compact (或 cache 剩不到 18% 時照常立刻送) 才被 nudge (使用者 2026-12-16 決定。E1 實作時曾裁決不擋 nudge，已撤回，由 E12 改回)
  - 沒有 tmux 的 session 不屬於這條，維持現狀 (spec F #130 的〈拿掉的東西〉拿掉了 screen，原本的「沒有 tmux 或 screen」只剩沒有 tmux)
  - status 顯示紅色「看不懂輸入框，無法送指令」
- **計畫流程的 `waiting` 檢查 PostCompact 程序**：跟強制流程同一條規則，`waiting` 記下的 PostCompact 程序已經不在 (被 SIGKILL，trap 來不及跑) 就算逾時，處理同計畫流程其他 phase 的逾時：回到 `standby` 並設 suppress，離開登記板。statusline 的 phase 顯示用同一條規則。只剩沒人回收的殭屍程序也算不在，強制流程與計畫流程都一樣 (使用者 2026-12-16 決定)
- **強制流程自己的 `waiting` 收到 prompt**：照 #106 對 `held=1` 的做法，記下 prompt 並 block，等這次等待結束後送回，這時不再送「繼續」
- **接手之後自己 compact 也問要不要換帳號** (使用者 2026-12-16 決定，同日縮小範圍)：
  - 範圍只有「計畫流程被使用者接手 (to-compact 之後的階段說話，回到 `standby` 並設 suppress) 之後，同一個窗口內使用者手動 `/compact`」。要能分辨接手造成的 suppress 與逾時造成的 suppress，接手時另外記一個標記
  - 平常 `standby` 時的手動 compact 與 Claude Code 的 auto-compact 維持現狀：不問 helper、不開始等待切換
  - PostCompact 照計畫流程 compact 完的規則問 helper 的 `planned`，回 `switch` 就開始或加入等待切換，照常切帳號；回 `stay` 什麼都不做
  - 不送「繼續」，跟 `paused` 時使用者自己 compact 一樣 (`user_compact`)
  - 這個窗口下過 skip 的 session 不這樣做
  - 已經有等待切換在進行時，任何 compact 照舊由強制流程的 PostCompact 留住 (`__hw_hold_foreign` 那條)，等這一次一起切，不重複處理
  - 不看 task 預算與 context 門檻，因為 compact 已經做完了
  - 流程在 `to-compact` 已經打了 `/compact`、使用者在它開始前剛好送出訊息而接手時 (流程檢查完框、按 Enter 前撞時間，流程只在閒置時打 `/compact`，平常不會排隊)，之後才執行的這個 `/compact` 也照這條處理 (使用者 2026-12-17 決定)。PreCompact 分得出這個 compact 是流程打的 (說明文字是 `SMART_COMPACT_PLANNED_COMPACT_TEXT`)，但不論是誰打的，compact 都已經發生了，所以趁這次問要不要換帳號
  - 同一個理由延伸到流程自己的 compact 正在進行 (`compacting`) 時使用者剛好送出訊息：compact 照常完成，當成接手之後的 compact 問 `planned`，不送「繼續」。手動 compact 進行中打的字要等 hook 結束才送出，所以平常走不到，只有撞時間時才會
  - 接手之後的 compact 被取消而停在 `compacting` 時，下一次手動 compact 照樣問 `planned`，因為 Claude Code 同時只跑一個 compact，新的手動 compact 開始就代表上一次已經結束
- **窗口 reset 的特例** (使用者 2026-12-16 決定，選「只算等使用者操作的」)：等待切換中 gate 發現原帳號又能用、helper 的 `planned` 仍回 `switch` 時，名單上還沒 compact 的 session 全都是在等使用者操作的 (對話框開著、`paused`、帶 pause 旗標的 `standby`/`armed`)，就結束這次等待、不切帳號、所有 session 放行。名單上還有在自己跑的 session 時照原本的規則繼續等。名單空了照常切。這個特例只用在帳號用完過的一輪 (強制切換開始或加入過的一輪)：純計畫切換的一輪原帳號一直能用，沒有「又能用」可言，照原本的規則繼續等對話框 (E7 實作時的裁決，task review 與 Codex 都判定符合本條的意思)
- **pause 只由使用者解除** (使用者 2026-12-16 決定)：pause 旗標與 `paused` 不再因帳號或窗口改變而清掉或當成沒有。解除的方式只剩 resume、skip、使用者自己 compact (`paused` 的離開方式)、`SessionStart` 的 startup/resume/clear，以及強制切換的升級。12-15 的裁決「帳號或窗口已經換了的旗標當成沒有」作廢
- **cache 冷了一律不等** (使用者 2026-12-16 決定)：點名判斷要不要等一個 session 時，cache 冷 (最後一次請求超過 cache 的有效時間) 就不等，不再只限 `idle`/`shell`。`busy` (例如一個工具跑了超過一小時) 與 `waiting` (卡在對話框) 的 session cache 冷了也不等，不替它送 `/compact`。強制流程的 gate 在它自己的事件照常處理它
- **tmux 的 copy mode 自動退出** (使用者 2026-12-16 決定)：強制流程看自己的輸入框、nudge 看別的 session 的輸入框時，tmux pane 在 copy mode 就先退出 copy mode 再重看，不再當成看不懂的輸入框 (`unsure`) 等下去。nudge 不分是計畫切換還是強制切換的一輪 (登記板沒有記)，為了系統簡單一律退出。計畫流程打進自己的 session 時不退出，照舊等使用者。退出用 tmux 的 copy mode 指令，pane 不在 copy mode 時這個指令會失敗，不會有任何按鍵送進 Claude Code (spec F #130 的〈拿掉的東西〉拿掉了 screen，原本的「screen 不做，因為 screen 查不出 window 在不在 copy mode」不再適用)
- **超出框高度的草稿一行一行讀下來** (使用者 2026-12-17 決定不再停下，E13 #128。做法由 spec F #130 改成現在這樣，第一列的讀法是使用者 2026-12-20 的裁決，F3 #133)：暫存位已被占用、框的邊上有 `↑ N more` 或 `↓ N more` 時，不當成讀不出完整原文而停下。強制流程與 nudge 都跟其他暫存位被占用的情況一樣，不讀草稿原文、不清框，替使用者按 Enter 送出輸入框草稿，由 `UserPromptSubmit` hook 擋下，Claude Code 原樣放回框裡，`/compact` 排在後面執行。唯一要讀的是草稿第一列是不是以 `/` 開頭，因為 Enter 會把它當成指令執行 (內建指令不經過 hook)。第一列被捲出框外時，等畫面 0.3 秒不變，照 `↑ N more`、框的列數與游標所在的列算出要按幾次 Up，剛好移到第一列讀，再移回原來那一列，確認草稿跟移動前一樣。Up/Down 的次數只能從框的行數、游標位置與 `N more` 算出來，永遠不移出輸入框，算不出來就不移動。在第一行按 Up、在最後一行按 Down 的結果不固定 (可能叫出歷史紀錄、沒反應或變成空白行)，不依賴也不測 (使用者 2026-12-17)。以 `/` 開頭或判斷不了時不送，強制流程等框，nudge 等下一圈。程式不清使用者的草稿，只在放棄前清掉自己打進框的 `/compact`。送出的七步不另外偵測使用者是不是在打字 (整段約 0.6 秒)，每一步只看框的內容，不符預期就暫停，只有移游標讀第一列之前要畫面 0.3 秒不變。Ctrl+S 暫存位還空著時照舊用 Ctrl+S，超出框高度的草稿 compact 之後只確認框裡有草稿。copy mode 自動退出在 E13 做 (spec F #130 的〈暫存位被占用時的新流程〉推翻了原本的「讀一行、Ctrl+U 清一行，拼回完整原文後送出 `/compact` 並打回原文」，以及 #128 的「清除時使用者剛好在打字，只靠每清一行前後重讀畫面判斷」(使用者 2026-12-19 決定)。spec F #130 的〈拿掉的東西〉也拿掉了 screen，原本的「screen 照舊」不再適用)
- **草稿裡的圖片跟 `[Pasted text …]` 一樣處理** (使用者 2026-12-19 原本決定遇到就等，E14 #129。同日改由 spec F #130 取代，E14 沒有實作)：暫存位已被占用時不再清框再打回，改成送出輸入框草稿由 hook 擋下，Claude Code 連 `[Pasted text …]`、`[...Truncated text …]` 與 `[Image #N]` (含圖片附件) 一起原樣放回框裡。所以框裡有使用者的圖片或貼上的文字時照常 compact，強制流程不等，nudge 也不跳過。強制流程與 nudge 都適用，不論草稿有沒有超出框高度。hook 擋下時另外把完整的 prompt (含圖檔路徑) 存進 session 目錄當備份。Ctrl+S 暫存位還空著時照舊走暫存，不清框 (spec F #130 的〈暫存位被占用時的新流程〉推翻了原本的「框裡有 `[Image #N]` 時當成讀不出完整原文：強制流程等，nudge 跳過這一圈」，以及只把 `[Pasted text …]` 當成讀不出原文而等的規則。spec F #130 的〈拿掉的東西〉也拿掉了 screen，原本的「計畫流程與 screen 照舊」只剩計畫流程照舊)
- **lib 缺少**：計畫流程與強制流程都 `exit 1` (Claude Code 當成不擋的錯誤顯示出來)

### status

- 欄位依序是：`pid`、`專案`、`Claude`、`context`、`cache`、`smart compact`、`說明`
  - `專案`：專案名，session 有使用者取的名字時接在括號裡
  - `Claude`：Claude Code 的 status 與 waitingFor，原樣顯示 (例如 `idle:permission`)
  - `cache`：`熱 <分鐘> 分` 或 `冷`
  - `smart compact`：phase，帶 flag 時接 `+pause`、`+skip`，有等待切換時再接 ` · ` 與它在登記板或名單上的狀態 (`to compact`、`/compact sent`、`compacted`、`skipped`)
- 表格上方的那一行在有等待切換時才出現，寫法是「等其他 session compact 完再一起切帳號：<開始時間> 開始，還在等 <n> 個」
- 說明欄寬度不超過 25 個中文字，只寫現在的狀態。對照表：

| 情況 | 說明 | 顏色 |
|---|---|---|
| compacting 逾時 | compact 超過 15 分鐘沒結束，可能失敗了 | 紅 |
| 強制流程正在等看不懂的輸入框 | 看不懂輸入框，無法送指令 | 紅 |
| 草稿用 Ctrl+S 暫存後輸入框仍不是空的 | 輸入框的草稿清不掉，無法送 compact | 紅 |
| `paused`，或帶 pause 旗標的 `standby`/`armed` | 已暫停計畫切換，別的 session 會等他進行下一步 | 黃 |
| 對話框開著 | 有對話框，其他 session 會等它處理完 | 黃 |
| `stopped` | agent 停下了，閒置一陣子後 compact | 藍 |
| `to-compact`、`compacting` (強制流程的 `queued`、`stopping` 同)，或登記板上是 `/compact sent`、`compacting` | 正在 compact | 藍 |
| `continuing` | 已 compact，正在送「繼續」 | 藍 |
| 這個窗口下過 skip | 已 skip，用量重置前不會被等 | 灰 |
| 找不到 transcript | 讀不到對話紀錄，不參與 compact | 灰 |
| cache 冷 | cache 已冷，不參與 compact | 灰 |
| context 不足 | context < 200k，不需要 compact | 灰 |
| 沒有 tmux | 不在 tmux 裡，無法自動 compact | 灰 |
| `Claude` 欄不是 `busy`、`waiting`、`idle`、`shell` | Claude Code 的狀態不明，不參與 compact | 灰 |
| 登記板上是 `exempt` | 已豁免，這次切帳號前不會等它 | 灰 |
| 登記板上是 `skipped` (框裡沒有草稿) | 這次切帳號前不會等它 | 灰 |
| `waiting`，有一輪在進行 | 已 compact，等大家好了一起切帳號 | 綠 |
| `waiting`，沒有一輪 | 已 compact，等可以用的帳號 | 綠 |
| `armed` (沒有 pause 旗標) | 這個 task 做完會 compact 並切帳號 | 綠 |
| `standby` | 正常運作 | 綠 |

- spec F #130 拿掉了清框再打回，「草稿用 Ctrl+S 暫存後輸入框仍不是空的」這一列只剩 Ctrl+S 暫存不成功的情況 (原本是「草稿暫存與清除後」)。spec F #130 的〈拿掉的東西〉拿掉了 screen，「沒有 tmux」這一列原本是「沒有 tmux 或 screen」，說明是「不在 tmux/screen 裡」
- 同時符合好幾條時取顏色最優先的一條，順序是紅 > 黃 > 藍 > 灰 > 綠，同色依表格順序。文字與顏色來自同一條。每條都看現在的狀態符不符合，狀態沒有更新就維持上次的結果
- 黃色的兩列只用在別的 session 真的會等它的時候，cache 冷或已豁免的不算，不符合就往下取 (使用者 2026-12-19 確認，E9)
- phase 是 `waiting` 時不套用灰色的列，所以 compact 完、context 變小之後顯示綠色的「已 compact，等大家好了一起切帳號」(使用者 2026-12-19 確認，E9)
- 計畫流程讀不到框而放手留下的失敗紀錄 (`inputbox_fail`) 不進說明欄，只在 statusline 顯示 `input box check failed` (使用者 2026-12-19 決定，E9)
- 說明欄不用「一輪」這個詞，使用者不記得它是什麼，改寫成「這次切帳號」(使用者 2026-12-19 決定，E9)
- 只在 stdout 是 terminal 而且沒有 `NO_COLOR` 時上色
- 現有的 `mux`、`compact` 兩欄的資訊併進說明欄 (沒有 tmux、不參與的原因。spec F #130 的〈拿掉的東西〉拿掉 screen 之前是「沒有 tmux/screen」)

### 結構整理

- **檔案與分類規則**：分類看「誰會呼叫」，不看主題 (例如 gate 寫在強制流程那一節，但計畫流程也呼叫，所以算共用)。間接呼叫也算：statusline 呼叫 B、B 呼叫 A，A 就要在 statusline 讀得到的地方

| 檔案 | 放什麼 |
|---|---|
| `smart-compact.sh` | 唯一註冊的 hook：每個事件只做一次的調度 (分流 stdin、同時跑兩個流程、合併輸出與結束碼) |
| `smart-compact-planned.sh` | 只有計畫流程用的 |
| `smart-compact-forced.sh` | 只有強制流程用的 |
| `smart-compact-common.sh` | 兩個流程與 CLI 共用的常數、transcript 掃描 (context、cache 熱度、`/btw`)、鎖與 state；它負責依序 source 下面三個檔與 `common-helpers.sh` |
| `smart-compact-input-field.sh` | 輸入框的判斷、送鍵、草稿暫存與還原、貼上、排版 |
| `smart-compact-round.sh` | 等待切換的登記板與點名、nudge |
| `smart-compact-gate.sh` | gate、cswap、呼叫 helper、加入失敗的清單 |
| `common-helpers.sh` | statusline 也要用的：路徑、cache 熱度的讀取、phase 顯示與逾時規則 (唯一一份)、帳號用量、state 與登記板寫入的基本函式 |

- 只被 CLI 用的函式搬進 CLI。round、gate、input-field 之間的相依只往一個方向 (gate → round → input-field → common)，必要時把函式移到讓相依成立的檔案
- `hwap-helper.sh` 維持獨立行程 (statusline 每次重繪呼叫它、gate 要能在它卡住時殺掉它)，只補上 python 3 的版本檢查，跟 `common-helpers.sh` 的 jq/python 選擇一致
- 定義 helper 路徑的檔案要跟 `hwap-helper.sh` 部署在同一層
- statusline 可以單獨安裝，所以它讀得到的只有 `common-helpers.sh`。新檔都由 smart compact 的 task 部署，CLI 找函式庫、hook 的可讀性檢查都要涵蓋新檔
- flow 腳本與 CLI 被 source 時不執行頂層程式 (測試要 source 它們的函式)
- **comment 規則** (使用者 2026-12-16 決定)：shell 檔裡只留「看了程式會覺得為什麼放在這、為什麼這樣寫、看起來很奇怪，或通常有另一種做法卻選了這個」的說明。整體運作與維護者要注意的事寫在 `docs/smart-compact.md`。role 裡不留日期、issue 編號、舊 hook 名稱與討論過程
- **改名**：
  - 舊前綴 `IC_`、`HW_`、`__hw_`、`__HWAP_` 等改成反映現在角色的名字 (例如 state 變數用 `SC_`，強制流程專用的用 `forced` 字樣)，名稱在 plan 裡定案
  - 從 Claude Code 的 session JSON 讀進來的欄位存成可讀的變數名：`waiting_for`、`name_source`、`proc_start`、`entrypoint`、`kind`，transcript 路徑用 `transcript`
  - 測試用的環境變數 (例如暫存目錄的覆寫) 跟著改名
  - 不改的：磁碟上的格式 (state 檔、登記板、旗標檔、暫存檔的名字與欄位)、使用者看得到的 `SMART_COMPACT_*` 設定與指令名稱、`hwap-helper.sh` 的檔名與它的命令列介面
- **去重複**：
  - 暫存目錄的路徑由一個函式算 (測試可能在 source 之後才覆寫，所以不用變數)
  - 讀 hook 輸入欄位的函式兩個流程與調度共用一份，用計畫流程現在的寫法 (非字串轉成 JSON、確認 python 3)；statusline 讀的是自己的輸入，保留自己的
  - 行程的結束碼包裝與 rc 檔的 EXIT trap 共用一份，不在 source 時就設 trap
  - phase 的逾時表只有一份，計畫流程與強制流程的 phase 都查它
  - block 輸出、設 suppress (沿用 armed 的帳號與窗口) 各抽成一個函式 (原本還有 screen 的 msgwait 包裝，spec F #130 的〈拿掉的東西〉拿掉了 screen)
  - 刪除舊 skill 的兩個 task 合成一個

### 文件與影片

- `docs/smart-compact.md` 照新行為與新檔案結構改寫，修好只寫分類名的小節標題，以及 review 指出的不一致 (被打斷時進 `paused`、skill 的數量與刪除、等待切換的帳號選擇、常數清單)。下 skip 時已在等待中的 session，照程式寫成「停止等待，登記板上那一行維持 `compacted`」
- spec D 裡跟 pause 解除、接手之後自己 compact 不換帳號有關的段落直接改寫，並在 spec D 的 issue 留 comment
- 介紹影片 (repo 外) 依新行為更新，架構、觀眾與製作流程照 E11 (#126) 的本文：強制流程看不懂輸入框、接手之後自己 compact 也會換帳號、窗口 reset 的特例 (只用在帳號用完過的一輪)、pause 只由使用者解除、計畫流程 `waiting` 的程序不見時回到 `standby`、cache 冷了一律不等、copy mode 自動退出，並改正 8:43 的「一直等」(cache 冷了的 session 不論閒置、在工作還是對話框開著都不再等它，對話框開著的也只等到它的 cache 冷掉)。影片已搬到 spec F 的 #126 重新介紹，原本列的「草稿的清除與一行一行讀下來」被 spec F #130 推翻，不再介紹
- CLAUDE.md 的 commit type 加上 `test`

## Testing Decisions

- **好的測試**：只看外部行為，也就是餵給 hook 的事件與它的輸出、送出的按鍵、state 與登記板的內容、CLI 與 statusline 的輸出，不測內部函式
- **seam**：
  - 行為修正：沿用現有的 hook 測試 (`tests/` 底下的 smart-compact 各檔)。用 fake tmux/cswap 對 hook 送事件 (spec F #130 的〈拿掉的東西〉拿掉了 screen，原本還有 fake screen)，最高的 seam 是註冊的那支 `smart-compact.sh`
  - 跟真的 Claude Code 互動才看得出來的 (輸入框看不懂時的等待與之後送出 `/compact`、接手之後手動 compact 換帳號、暫存位被占用時多行草稿與超出框高度的草稿的處理)，加進 Docker 裡的端到端測試 (`tests/roles/claude_code/smart-compact-e2e.sh`)。spec F #130 把後兩項改成送出輸入框草稿，對應的情境換成 `send-draft-*` (例如 `send-draft-multi-idle`、`send-draft-tall`)，原本是「多行草稿的清除與打回、超出框高度的草稿一行一行讀下來」
  - status：對 `smart-compact status` 的輸出做測試，有顏色與無顏色各一份，涵蓋說明對照表的每一列與優先順序
  - 結構整理：不新增 seam。整理前後全套測試都要通過，只允許改 source 路徑與改名，不改斷言。另外在 Docker 跑一次 role，第二次 `changed=0`，並確認只裝 statusline 時它照樣能用
- **只在 Docker 裡跑**，本機不執行測試、hook、cswap 或 claude
- **參考**：`tests/smart-compact-round.sh` 的表格式測試列、`tests/smart-compact-sessions.sh` 的 CLI 輸出測試、spec D 的端到端情境

## Out of Scope

- 測試本身的整理 (共用的 `ck`/`pass`/`bad`、各檔重複的 `paths`/`iso`/`mkcfg`)
- session 欄位在好幾個函式各自拆讀的 Data Clumps
- 把 `hwap-helper.sh` 併進 shell 函式庫
- 拆分 `statusline.sh` 本身
- 等待切換期間 helper 回 `switch` 時改用強制切換的帳號挑選規則 (使用者認為現在的做法比較好)

## Further Notes

- 這份 spec 疊在 spec D (#92，PR #114) 之上，integration branch 從 spec D 的分支分出來，PR 加進 stack #80
- 結構整理的 ticket 排在最前面 (先把要改的地方整理好，再改)，但強制流程看不懂輸入框這一條使用者要求先做
- 2026-12-16 的討論與決定記錄在 #92 的 review 對話，這份 spec 是它的整理
- spec F (#130) 的〈暫存位被占用時的新流程〉(使用者 2026-12-19 決定，F3 #133、F4 #134) 推翻了這份 spec 裡清框再打回的三個決定：〈超出框高度的草稿一行一行讀下來〉(E13 #128)、#128 的「清除時只靠畫面判斷使用者有沒有在打字」，以及〈草稿裡的圖片跟 `[Pasted text …]` 一樣處理〉(E14 #129，沒有實作)。現在暫存位被占用時一律送出輸入框草稿由 hook 擋下，Claude Code 原樣放回，只讀草稿第一列是不是 `/`。User Story 14c、〈行為修正〉的這兩條、status 對照表的草稿清除那一列、〈文件與影片〉與 Testing Decisions 已直接改寫成現況
- spec F (#130) 的〈拿掉的東西〉拿掉了 screen 的全部支援，這份 spec 裡提到 screen 的地方 (User Story 29、強制流程看不懂輸入框的範圍、copy mode 自動退出、status 對照表與欄位、結構整理的函式、測試的 fake) 已直接改寫成現況並註明
