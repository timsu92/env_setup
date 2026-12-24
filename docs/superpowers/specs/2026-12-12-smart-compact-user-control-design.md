# smart compact 的使用者控制與草稿：暫停、真正的 skip、恢復，有草稿時也先 compact

Spec issue：#92。

接在 [多 session 登記板](2026-12-03-smart-compact-multi-session-design.md) (spec C，#52) 之後的第四份 spec。來源是 PR #81 review 的兩則留言 (計畫流程 `to-compact` 時強制流程直接切帳號，已經在 PR #81 修好，以及輸入框的草稿與被擋下的 prompt)，以及之後對話中的決定。用語 (切帳號、smart compact、流程、計畫切換、強制切換、一輪、登記板、豁免、擋住) 見 repo 根目錄的 `GLOSSARY.md`，各種情境現在怎麼運作見 `docs/smart-compact.md` 的故事。

## Problem Statement

使用者在 smart compact 準備 compact 時常常正在做別的事，而現在的規則在這些時候不是太粗就是會白花用量：

- **介入只有一種結果**：計畫流程停下 (`stopped`) 之後，使用者說一句話、或框裡留著草稿，流程就回到 `standby` 並設 suppress，整個窗口都不再計畫切換。使用者常常只是想先處理一件事，處理完還希望 compact，卻沒有辦法說「先等一下」
- **`/smart-compact-skip` 名不副實**：它只讓 `stopped` 時的 `idle_prompt` 不做事，agent 照樣被要求停下，一輪照樣等這個 session。使用者真正想要的「這個窗口別管我」做不到，而在 session 裡讓這一輪別等自己的方法是另一個指令 `/smart-compact-exempt`，只對當下一輪有效
- **`/smart-compact-standby` 的名字看不出它在做什麼**，而且它清掉旗標後不馬上重算，要等下一個 task 完成才會再進入 `armed`
- **指令會讓模型多跑一回合**：三個指令都是 skill，hook 處理完之後模型還要讀 skill 回一句話，佔用 context 與用量
- **框裡有草稿就不 compact**：強制流程遇到草稿不啟動，直接切帳號，替別的 session 送 `/compact` (nudge) 遇到草稿就記成 `skipped`。使用者只是打了字還沒送出，這個 session 就在新帳號全價重讀整段 context
- **被擋下的 prompt 重送不可靠**：比對時刪掉所有空白，內容不同也可能當成相同，多行的 prompt 不重送，`[Pasted text …]` 也比對不了
- **`stopped` 要等 900 秒才放手**：`idle_prompt` 沒來 (例如使用者打了字又刪掉) 時，這個 session 15 分鐘內既不自己 compact，也不能被別人 nudge
- **nudge 的時機太晚**：所有 session 都能參與時，第一次 nudge 要等發起者自己 compact 完，這幾分鐘裡 cache 快冷掉的閒置 session 就錯過便宜的 compact
- **`/btw` 讓 cache 變熱卻看不到**：`/btw` 的請求不寫 transcript，cache 熱度只看 transcript，於是剛用過 `/btw` 的 session 被當成冷的

## Solution

計畫切換多一個 phase **`paused`**：流程停在 compact 之前，不自己 compact、不逾時，但一輪照樣等它。使用者在 `stopped` 時說話、框裡留著草稿，或下 `/smart-compact-pause`，流程都進入 `paused` 而不是放棄。之後使用者自己 `/compact` (照樣加入一輪、切帳號) 或下 `/smart-compact-resume` 讓流程接著做。

三個指令重新分工，都由 `UserPromptSubmit` hook 直接處理並 block，模型看不到也不跑回合：

- **`/smart-compact-pause`**：先別 compact，取代現在的 skip
- **`/smart-compact-skip`**：真正的 skip，這個窗口的計畫切換取消，每一輪都不等這個 session、不 nudge 它，取代 `/smart-compact-exempt` skill。強制切換照舊
- **`/smart-compact-resume`**：清掉 pause、skip、suppress 並馬上重算，取代 `/smart-compact-standby`

框裡有草稿時也 compact：先用 Ctrl+S 把草稿暫存起來，確認框變空才打 `/compact`。compact 完 Claude Code 自己把草稿放回框裡，程式只比對，草稿不替使用者送出。被擋下的 prompt 照同樣的方式放回框裡，內容跟原本完全相同才按 Enter。比對時把存下的原文照 Claude Code 的換行規則排版，再跟畫面逐行比，只去掉邊框的空白。多行的內容用專用的 tmux buffer 以 bracketed paste 貼回，`[Pasted text …]` 再貼一次展開後比對。

另外：`stopped` 的逾時縮短成 80 秒、送「繼續」或重送 prompt 前先確認沒有排隊的訊息、cache 剩不到 18% 的閒置 session 立刻 nudge、cache 熱度也算 `/btw`。

## User Stories

1. 身為使用者，我希望計畫流程停下後我說一句話，流程只是暫停而不是放棄，這樣我處理完這件事還能 compact
2. 身為使用者，我希望框裡留著草稿時，計畫流程把它當成我在忙而暫停，草稿原封不動
3. 身為使用者，我希望能下 `/smart-compact-pause` 讓計畫流程先不要 compact，這樣我可以在 agent 停下後繼續跟它對話
4. 身為使用者，我希望在 `armed` 時下 `/smart-compact-pause`，agent 照樣做完 task 停下，但停下後不 compact
5. 身為使用者，我希望在沒有計畫切換時預先下 `/smart-compact-pause`，下一次計畫切換就停在 compact 之前
6. 身為使用者，我希望 `paused` 時沒有逾時，這樣我離開很久回來，流程還在等我決定
7. 身為使用者，我希望 `paused` 時自己打 `/compact`，smart compact 把它當成流程的 compact：加入一輪、照常切帳號，但不替我送「繼續」，因為是我自己要 compact 的
8. 身為使用者，我希望 `paused` 時帳號到了門檻，強制切換照樣接手，因為用完的帳號不能再用
9. 身為使用者，我希望 `paused` 的 session 一輪照樣等它，因為切帳號會讓它全價重讀 context，而它的 cache 冷了點名自然不等它
10. 身為使用者，我希望 `paused` 的 session 不被別的 session nudge，因為我明確說了先不要 compact
11. 身為使用者，我希望 session 重開時 `paused` 自動回到 `standby`。帳號或窗口換了時 `paused` 維持，只有我能解除 (spec E #115 的〈pause 只由使用者解除〉推翻了原本的「帳號或窗口換了也回到 `standby`」)
12. 身為使用者，我希望下 `/smart-compact-resume` 從 `paused` 回到 `stopped`，流程照常 compact
13. 身為使用者，我希望在 `armed` 時下了 pause 又反悔，`/smart-compact-resume` 取消那個 pause，agent 停下後照常 compact
14. 身為使用者，我希望在 `standby` 時下 `/smart-compact-resume`，預算已經 ≤ 2 而 context 夠大的話馬上進入 `stopped`，不用等下一個 task 完成
15. 身為使用者，我希望 `/smart-compact-resume` 也清掉 suppress 與 skip，這樣先前的介入不再影響這個窗口
16. 身為使用者，我希望下 `/smart-compact-skip` 取消這個窗口的計畫切換，`armed` 時 agent 收到取消的指示，不會停下
17. 身為使用者，我希望下了 `/smart-compact-skip` 之後，這個窗口內每一輪都不等我的 session、不 nudge 它，這樣我可以專心做事
18. 身為使用者，我希望 skip 不影響強制切換，因為帳號用完時不能讓我的 session 繼續在舊帳號跑
19. 身為使用者，我希望 skip 只到窗口結束，下一個窗口重新照常計畫切換
20. 身為使用者，我希望三個指令不讓模型多跑一回合，這樣不佔 context 也不花用量
21. 身為使用者，我希望指令的結果以一行訊息顯示給我看，模型看不到
22. 身為使用者，我希望在指令後面多打的文字被放回輸入框，這樣我不會因為順手多打一句而丟掉它
23. 身為使用者，我希望三個指令在 `/` 選單裡的說明是中文
24. 身為使用者，我希望 `stopped` 時 `idle_prompt` 一直沒來，80 秒後流程就放手，讓其他 session 可以 nudge 它
25. 身為使用者，我希望強制切換遇到框裡有草稿時，先暫存草稿再 compact，而不是直接切帳號讓這個 session 全價重讀
26. 身為使用者，我希望 Ctrl+S 之後框沒有變空 (例如跳出對話框) 時，程式不送 `/compact`，照現在沒有草稿時不能啟動的規則處理
27. 身為使用者，我希望 compact 完草稿回到框裡，程式不替我送出，因為那是我還沒決定要送的東西
28. 身為使用者，我希望等待中的 session 替我閒置的 session 送 `/compact` 時，我的草稿也先暫存起來，這一輪照常等我 compact
29. 身為使用者，我希望被擋下的 prompt 在切完帳號後，框裡的內容跟原本完全相同才自動送出
30. 身為使用者，我希望我改過被擋下的 prompt 時程式不碰它，框是空的就不送，因為清空多半是想取消
31. 身為使用者，我希望多行的 prompt 也能還原並自動送出，而不是因為換行被當成 Enter 而只能放棄
32. 身為使用者，我希望框裡顯示成 `[Pasted text …]` 時程式能展開比對，而不是因為比對不了就不送
33. 身為使用者，我希望比對只去掉輸入框邊框的空白，內容裡的空白不同就算不同
34. 身為使用者，我希望程式貼回內容時用專用的 tmux buffer，不蓋掉我自己複製的東西
35. 身為使用者，我希望送「繼續」或重送 prompt 之前，程式先看框上方有沒有我排隊的訊息，有就不送，免得疊在一起
36. 身為使用者，我希望在計畫流程等其他 session 時 (auto-compact 的回合中) 我送了 prompt，這個 session 仍算這一輪已經 compact 完，hook 結束、不送鍵
37. 身為同時開好幾個 session 的使用者，我希望 cache 快冷掉的閒置 session 立刻被 nudge，而不是等發起者 compact 完才送
38. 身為使用者，我希望其餘閒置 session 等名單上正在工作的 session 都開始 compact 了才被 nudge，這樣它們不會太早停下
39. 身為使用者，我希望發起一輪的 session 被 unhold 之後，等帳號可用的 gate 每 120 秒確認還要不要切時也會 nudge，這樣閒置 session 不會沒人送
40. 身為使用者，我希望剛用過 `/btw` 的 session 被當成 cache 還熱
41. 身為使用 screen 的使用者，我希望能 compact 的情境跟 tmux 一樣，看不到框裡文字的部分寧可不送也不要送錯
42. 身為使用中文輸入法的使用者，我希望文件寫明選字中剛好被送鍵時會發生什麼，這樣我知道那幾個字為什麼跑到後面
43. 身為使用者，我希望強制流程啟動時就算框上方已經有我排隊的訊息，它也照常把 `/compact` 排在後面 compact，而不是直接切帳號讓 context 全價重讀
44. 身為使用者，我希望強制流程在等別人 compact 時我送出的 prompt 被記下來，等 compact 與切帳號完成後再送出，就跟撞到上限時被擋下的 prompt 一樣
45. 身為使用者，我希望 `/smart-compact-resume` 後面帶了文字、而這次 resume 會帶到需要 `idle_prompt` 的狀態時，它乾脆不生效並告訴我原因，而不是白做一次然後逾時
46. 身為使用者，我希望暫存提示下的多行草稿就算第一行最長也讀得回來，程式不要因為較窄 pane 可能留下的排版就一直等我

## Implementation Decisions

### `paused`：停在 compact 之前，等使用者決定

- **新的 phase**，只屬於計畫流程。進入的三種方式：
  - `stopped` 時使用者送出一般 prompt (取代現在的「回到 `standby` 並設 suppress」)
  - `stopped` 時 `idle_prompt` 看到框裡是 `draft` (取代現在的接手)。`unsure` 維持現在的接手並設 `inputbox_fail`
  - 帶著 pause 旗標的流程在 agent 停下時 (`armed` → 原本的 `stopped`)，直接進入 `paused`
- **`paused` 期間**：`idle_prompt` 不 compact，沒有逾時。點名照樣等它 (它活著、cache 熱、context 夠大)，cache 冷了點名自然不等。不被 nudge，因為使用者明確說了先不要
- **離開的方式**：
  - 使用者手動 `/compact` 或 Claude Code 的 auto-compact：當成流程自己的 compact，`PreCompact` 記 `compacting`，`PostCompact` 照計畫流程問 `planned`、加入或開始一輪、照常切帳號，但不送「繼續」，最後回到 `standby`
  - 同樣的規則也用在使用者說話接手之後 (`to-compact`、`compacting`、`waiting`、`continuing` 時送出一般 prompt，回到 `standby` 並設 suppress)，同一個窗口內的手動 `/compact`：問 `planned`、該換就換，不送「繼續」，不看 task 預算與 context 門檻。平常 `standby` 時的手動 compact、auto-compact、逾時留下的 suppress 與下過 skip 的 session 都不問，只讓 `dirty` 加 1。已經有一輪在進行時照舊由強制流程的 `PostCompact` 擋到這一輪結束 (spec E #115 的〈接手之後自己 compact 也問要不要換帳號〉推翻了原本接手之後這個窗口的 compact 都不換帳號的行為，以前 suppress 期間任何 compact 都只讓 `dirty` 加 1)
  - 帳號到門檻：升級成強制切換，照故事 3
  - `/smart-compact-resume`：回到 `stopped`
  - `/smart-compact-skip`：回到 `standby`
  - `SessionStart`：回到 `standby`，跟其他 phase 一樣
  - 帳號或窗口換了不是離開的方式，`paused` 維持 (spec E #115 的〈pause 只由使用者解除〉推翻了原本的「帳號或窗口換了：回到 `standby`」)
- **statusline 第三行**顯示 `paused`，讓使用者知道流程在等他。還沒用到的 pause 旗標顯示成 ` pause`，這個窗口的 skip 顯示成 ` skip`

### `stopped` 逾時改成 80 秒，逾時後讓別人 nudge

- 逾時 = Claude Code 的 `messageIdleNotifThresholdMs` (預設 60000) 加 20 秒。`idle_prompt` 每個回合結束後只在使用者這段時間沒打字時發出一次，所以 80 秒還沒來就不會來了
- 逾時回到 `standby` 並維持 suppress。這時 nudge 的條件 (phase 是 `standby` 或 `armed`) 成立，等待中的 session 可以替它送 `/compact`

### 三個指令的分工

| 指令 | 作用 | 取代 |
|---|---|---|
| `/smart-compact-pause` | 計畫流程先不要 compact | 現在的 `/smart-compact-skip` |
| `/smart-compact-skip` | 這個窗口的計畫切換取消，每一輪都不等、不 nudge | `/smart-compact-exempt` skill |
| `/smart-compact-resume` | 清掉 pause、skip、suppress 並馬上重算 | `/smart-compact-standby` |

- **pause**：任何 phase 都設 pause 旗標。`stopped` 時立刻進入 `paused`，`armed` 時 agent 停下才進入，`standby` 時留到下一次計畫切換。強制流程不看這個旗標。旗標在流程從 `paused` 離開時用掉 (清掉)，`SessionStart`、resume、skip 也清掉 (skip 在任何 phase 都清，spec E #115 決定)。帳號或窗口換了不清，旗標也不記帳號與窗口 (spec E #115 的〈pause 只由使用者解除〉推翻了原本的「帳號或窗口換了也清掉」)。`to-compact`、`compacting`、`waiting`、`continuing` 時下的 pause 只設旗標，這次的 compact 照常進行，旗標留到下一次計畫切換
- **skip**：記下這個窗口 (跟 suppress 用同樣的帳號與窗口鍵)。`armed` 時注入取消暫停的指示，`stopped`、`paused` 時回到 `standby`。`to-compact`、`compacting`、`waiting`、`continuing` 時回到 `standby` 並設 suppress (`waiting` 時也停止等待那一輪，計畫切換時拿掉登記板上那一行，強制切換時那一行留著，spec E #115 的 E10 對照程式補上)，因為使用者要的就是這個窗口別再管它。這份 suppress 不算說話接手，所以之後同一個窗口的手動 compact 不換帳號，`compacting` 時也不像說話那樣把進行中的 compact 當成接手之後的 compact (spec E #115 的〈接手之後自己 compact 也問要不要換帳號〉改了說話接手的規則，skip 不跟著改，原本這裡寫「照故事 4 使用者在那個 phase 說話的規則接手」)。窗口內：
  - 不進入 `armed`
  - 點名不把它列進名單，也不 nudge 它，不論一輪是誰發起的
  - 強制切換照舊：它自己的 gate 照樣把它拉進強制切換，它自己 compact 時登記板照樣記錄
- **resume**：清掉 pause、skip、suppress，然後依當下的 phase 重算：
  - `paused` → `stopped`
  - `armed` 而帶著 pause → 取消 pause，維持 `armed`
  - `standby` 而預算 ≤ 2、context 夠大 → `stopped`
  - 其他 phase 只清旗標
  - **後面帶了文字時** (使用者 2026-12-13 決定)：文字打回框裡之後 `idle_prompt` 就不會發出，所以這次 resume 會帶到需要 `idle_prompt` 的狀態時不生效，phase 與 pause、skip、suppress 都不變，文字照樣打回框裡，回覆說明「後面帶了文字，所以這次 resume 沒有生效」。需要 `idle_prompt` 的狀態是：結果會是 `stopped` (從 `paused`、`stopped`，或會進入 `stopped` 的 `standby`)，以及 `armed` (agent 停下後同樣要等 `idle_prompt`)。其他情況 (維持 `standby`、`to-compact` 之後的 phase、強制流程的 phase) 照常 resume，文字照樣打回
- **resume 之後誰來 compact**：指令被 block 時沒有模型回合，`idle_prompt` 可能不會再發出。所以進入 `stopped` 的 resume 在 hook 結束後，由背景程序在框是 `empty` 或 `placeholder` 時打 `/compact`，跟 `idle_prompt` 的動作一樣。第二個 seam 確認 block 之後會不會發出 `idle_prompt`，會的話改回等它
- **CLI 的 `smart-compact exempt` 維持原樣**，只作用在當下一輪。CLI 不加 skip 與 resume

### 指令由 `UserPromptSubmit` hook 處理並 block

- hook 看到 `prompt` 是這三個指令之一 (第一個字是指令名稱) 時處理它，然後一律 block。block 的理由只顯示給使用者 (一行說明結果)，模型看不到，也不展開 skill、不跑回合 (Claude Code 2.1.336 實測)
- **skill 檔要留著**：沒有 skill 的 slash command Claude Code 不認得，`UserPromptSubmit` 根本不會觸發。skill 只剩名稱與中文說明，`disable-model-invocation: true`
- **指令後面多打的文字**：被 block 的 slash command Claude Code 不放回框裡 (實測)。只有指令時什麼都不做，後面還有文字時由程式把那段文字打回框裡 (單行用打字，多行用下面的貼回)
- `/smart-compact-exempt` skill 拿掉，現有的 `<!-- smart-compact:… -->` 標記辨識一併拿掉

### 框裡有草稿時先 Ctrl+S 暫存再 compact

適用於強制流程啟動時，以及 nudge 別的 session 時。計畫流程的 `idle_prompt` 看到草稿是進入 `paused` (見上面)，不暫存。

1. 截取框裡的文字存起來 (tmux 才讀得到。spec F #130 拿掉了 screen，原本是「screen 見下面」)
2. 送 Ctrl+S。Claude Code 的 Ctrl+S 是只有一格的暫存：再按一次會蓋掉前一次，框是空的時按會把暫存放回來，下一次送出 prompt 後自動放回。所以每個 session 一次 compact 只能送一次 Ctrl+S，兩個等待中的 gate 同時 nudge 時也只能有一個送。**框上方已經有「已暫存」的提示時不送 Ctrl+S**，因為那會蓋掉使用者自己暫存的內容 (使用者 2026-12-12 決定)，改成下面的做法：
   - **沒有暫存提示**：照這一步送 Ctrl+S
   - **有暫存提示**：不讀草稿原文、不清框，替使用者按 Enter 送出草稿，由 `UserPromptSubmit` hook 擋下，Claude Code 連 `[Pasted text …]`、`[Image #N]` 一起原樣放回框裡，`/compact` 排在後面執行。框裡有貼上的文字、圖片，或內容超出畫面都照樣送。唯一要讀的是草稿第一列是不是以 `/` 開頭 (Enter 會把它當成指令執行)，以 `/` 開頭或判斷不了時不送，強制流程等框，nudge 等下一圈。草稿在 compact 開始前就回到框裡，所以第 5 步沒有東西要比對 (spec F #130 的〈暫存位被占用時的新流程〉推翻了原本的「框裡的文字完整讀得出來時用 Ctrl+U 清空、送出 `/compact` 再立刻打回，讀不出完整原文 (screen，或框裡有 `[Pasted text …]`) 時等到離開這個狀態」，以及 spec E 改過的「框的內容超出畫面時一行一行讀、一行清，送出 `/compact` 再原樣打回」。spec F 的〈拿掉的東西〉也拿掉了 screen)
3. 重新檢查框變成 `empty` 才打 `/compact`。沒有變空 (例如對話框開著時 Ctrl+S 不作用) 就照現在不能啟動的規則：強制流程直接切帳號，nudge 記成 `skipped`
4. nudge 送出後記 `sent`，這一輪照常等它 (取代現在的「有草稿就 `skipped`」)
5. Claude Code 在 compact **與 `PostCompact` 都結束後**把草稿放回框裡 (實測，閒著時)，所以還原後的比對不能在 `PostCompact` 裡做。`PostCompact` 結束前開一個背景程序，等草稿回到框裡再比對：
   - **暫存的草稿**：不按 Enter，比對只用來確認草稿回來了，記在 stderr
   - **被擋下的 prompt**：見下一節
6. 「繼續」的規則不受影響：框是空的才送「繼續」，框裡是還原的草稿時不送

### 對話框開著時不碰輸入框

Claude Code 2.1.346 實測 (使用者 2026-12-12 遇到後在 Docker 重現)：權限對話框或 AskUserQuestion 開著而框裡有字時，對話框顯示在框的上方，框仍然看得到，對話框底下多一行 `Send or clear your message to answer · ctrl+s to stash`。這時：

- Enter 把框裡的字排進佇列，對話框不關
- Ctrl+S 把草稿暫存起來，對話框拿回焦點，之後打的字會被丟掉 (AskUserQuestion 則變成「Type something else」的答案)
- 框是空的時對話框直接佔走輸入區，`❯` 那一行不見，打的字也會被丟掉，單一個數字會直接選中選項

所以輸入框的判斷多一種狀態：畫面底部有 `Send or clear your message to answer`，或有對話框的提示 (`Do you want to proceed?`、`tab to amend`、`esc to cancel`、`enter to select`) 而沒有 `❯` 那一行時，視為**對話框開著**。每一個要碰輸入框的地方 (送 Ctrl+S、清空、打 `/compact`、打「繼續」、打回文字、貼回、按 Enter) 都照 `unsure` 處理，也就是不送，強制流程等它結束，nudge 這一圈不送。這也跟故事 12 (卡在對話框的 session 不送鍵) 一致

另外兩個畫面在 2.1.346 量到了：

- **已暫存的提示**：框上方的橫線之上、靠右的一行，字是 `draft stashed`，跟其他提示用 ` · ` 連在一起 (例如 `ctrl+r to search history · draft stashed`)
- **內容超出畫面**：框的上下橫線裡出現 `↑ N more` 或 `↓ N more` (例如 `─── ↑ 31 more ───`)

### 2.1.346 重驗的結果 (2026-12-12)

spike 在 2.1.346 重驗了這份 spec 依據的 2.1.336 實測，被擋下的 prompt 放回框裡、被擋下的 slash command 不放回、Ctrl+S 暫存的時機、框的幾何、再貼一次展開、PostCompact 期間排隊的訊息、screen 的貼上都沒變。不一樣的地方：

- **一次送太多鍵會被忽略**：一次 `send-keys` 送 64 個以上的鍵 (例如 79 個 Ctrl+U) 整批被忽略，61 到 63 個還有效。所以連按 Ctrl+U 要分批，每批最多 40 個 (spec F #130 的〈暫存位被占用時的新流程〉推翻了清框再打回，連按 Ctrl+U 清使用者草稿的做法不再使用，這一條已經不適用)
- **`[Pasted text …]` 的門檻**：貼上的內容有 3 個換行 (4 行，或 3 行加結尾換行) 就變成 placeholder，單行超過 800 字顯示成 `[Pasted text #N]` (沒有 `+M lines`)
- **中文換行**：96 格的寬度放得下 48 個中文字，寬字元不會被拆到兩行，所以排版時一個中文字放不下就整個移到下一行
- **對話框的字串**：AskUserQuestion 的標題是 `Ask · <標題>`，「其他答案」的選項是 `Type something else`，底部是 `tab to amend · esc to cancel`

**對話框開著時送 `/compact`** (使用者 2026-12-12 問的)：框是空的時打 `/compact` 再按 Enter，它會排在對話框上方，等對話框被回答或按 Esc 之後才執行 (Esc 後馬上 compact，選 1 則等工具跑完、回合結束)。但空框時的 Enter 在 Bash 的權限對話框是排進佇列，打的字在 AskUserQuestion 卻會進到「Type something else」變成答案，而框裡有草稿時要先清掉才打得進 `/compact`。現在的規則維持「對話框開著就不碰輸入框」，要不要改成排進佇列由使用者決定

### 被擋下的 prompt：放回、比對、相同才送

- 強制流程擋下 prompt 時，Claude Code 立刻把整段 prompt 放回框裡，框裡原本有字時接在後面另起一行 (實測)。所以被擋下的 prompt 在框裡就是一份草稿，照上一節暫存、compact，原文已經存在 `smart-compact-prompt`
- 切完帳號、Claude Code 放回之後比對：完全相同就按 Enter，不同就不碰，框是空的就不送 (使用者清空多半是想取消)
- Claude Code 沒有放回時 (被擋下的是 slash command，或暫存被別的動作蓋掉)，由程式貼回再比對、按 Enter
- 原本「只在單行時重打」的限制拿掉，`docs/smart-compact.md` 故事 2 說 Claude Code 會放回被擋的 prompt 的那段照實測改寫

### 比對：把原文照 Claude Code 的規則排版再逐行比

- **框的幾何** (實測，100 欄的 pane)：第 0 格是 `❯`，第 1 格是 U+00A0，文字從第 2 格開始，續行以 2 個空白開頭，右邊 2 格空著，所以文字寬度是 pane 寬減 4
- **Claude Code 自己換行**：有空白時在最後一個空白處斷行，那個空白不帶到下一行，而沒有空白時排滿寬度硬切。畫面上分不出真的換行與自動換行，`capture-pane` 也截掉行尾空白
- 所以不把畫面還原成原文，而是**把存下的原文用同樣的規則排版**，再跟畫面逐行比，每行只去掉左邊 2 格與行尾空白。使用者打在行尾的空白比對不出來，接受
- 中文字佔兩格，排版規則以第二個 seam 量到的為準
- **讀回框裡的文字** (備份草稿、打回時用。spec F #130 的〈暫存位被占用時的新流程〉推翻了清框再打回，不再需要為打回而讀回框裡的文字，這一條已經不適用)：在目前寬度下不是硬切也不是自動換行的斷行，當成使用者按的換行。較窄的 pane 留下的排版可能讓一個自動換行看起來像使用者的換行，這種歧義不因此不讀，一律當成換行 (使用者 2026-12-13 決定)。在目前寬度下本來就分不出的斷行照上面的規則當成空格
- 只有 tmux 能比對 (screen 的 `hardcopy` 只輸出 ASCII)

### 多行貼回與 `[Pasted text …]`

- **多行不能逐字打**，換行會被當成 Enter。tmux 用專用的具名 buffer：`load-buffer -b <名稱>` 加 `paste-buffer -p -d -b <名稱>`，送出 bracketed paste，Claude Code 當成一次貼上、不送出 (實測)，用完刪掉那個 buffer，使用者自己的 buffer 不受影響
- **`[Pasted text #N +M lines]`**：4 行以上或超過 800 字的貼上，框裡會顯示成這個 placeholder (實測)。偵測到時再貼一次同樣的內容，Claude Code 會展開成原文 (只有一份，實測)，展開後照上面完整比對
- **screen**：`readbuf` 加 `paste .` 沒有 bracketed paste 標記，每個換行都會送出。在 buffer 檔內自帶 `ESC[200~ … ESC[201~` 標記，並設 `msgwait 0` (否則延遲 5 秒) 才能貼多行 (實測)

### screen 上看不到框裡的文字

- 判斷框是 `empty` 或 `draft` 照現在的做法，暫存、compact 照 tmux 的流程
- 暫存的草稿本來就不按 Enter，所以 screen 不受影響
- 被擋下的 prompt 無法比對，所以 screen 上不自動送出：Claude Code 放回的 prompt 留在框裡，stderr 留一行說明。Claude Code 沒有放回時照樣貼回，但不按 Enter

### 送「繼續」或重送 prompt 前先看有沒有排隊的訊息

- `PostCompact` 期間使用者送出的 prompt 會排在框上方 (`⎿ Queued · …`，框裡顯示 `Press up to edit queued messages`)，等 hook 結束才送出 (實測)
- 送「繼續」、重送 prompt、草稿還原比對之前，截取框上方幾行，看到排隊的訊息就不送，以免疊在一起
- **強制流程啟動時框上方已經有排隊的訊息** (使用者 2026-12-13 決定)：照常送 `/compact`，讓它排在使用者的訊息後面，回合結束清佇列時再 compact。排隊的訊息只有一點點，跑完不會把 token 用到 100%。直接切帳號是最後手段，不拿來處理一般情況。做法以 #102 量到的佇列行為為準：排在後面的 `/compact` 會被當成 slash command 執行時才這樣做，會被跟使用者的訊息併成同一個 prompt 的話再決定
- **強制流程等別人 compact 時收到 prompt** (使用者 2026-12-13 決定)：跟強制流程啟動時擋下 prompt 一樣，記下使用者輸入的內容並 block，等待照舊，compact 與切帳號完成後照〈被擋下的 prompt〉的規則送回 (送出前再看一次框，排隊的訊息或對話框出現時不送)
- **計畫流程等其他 session 時收到 prompt** (auto-compact 的回合中，`UserPromptSubmit` 在按 Enter 時就觸發)：這個 session 在登記板上維持 `compacted`，不 `__round_leave`，hook 結束、不送鍵、回到 `standby`。它已經 compact 完，這一輪本來就不用再等它

### nudge 的時機

- **cache 剩 ≤ 18% 的 TTL 時立刻送**：1 小時的 TTL 是剩 10.8 分鐘。依據是 Claude Code 的 idleCompaction 在 cache 剩 10% 時自己 compact (用量接近上限時跳過)，gate 120 秒一次的檢查約佔 3.3%，再留約 5% 餘裕
- **其餘閒置 session 等名單上正在工作 (`busy`) 的 session 都已 `compacting` 或 `compacted` 才送**，取代現在「一開始等就送」。卡在對話框的 (故事 12) 與 `paused` 的不算在內，因為它們不會自己 compact，算進來的話閒置 session 只能等到 cache 剩 18%
- **帳號可用的 gate 每 120 秒確認一輪還要不要切時** (`planned` 說 `switch`)，也照同樣規則 nudge。發起一輪的 session 被 unhold 之後就是靠這個，閒置 session 才不會沒人送
- `paused` 與 skip 的 session 不 nudge
- **帶著 pause 旗標的 `standby` 與 `armed` 也跟 `paused` 一樣**：不 nudge、照樣等它，`busy` 時也不算在正在工作的 session 裡。這是使用者 2026-12-15 的決定。帳號或窗口換了之後也一樣 (spec E #115 的〈pause 只由使用者解除〉推翻了 12-15 的「帳號或窗口已經換了的旗標當成沒有」)

### cache 熱度也算 `/btw`

- `/btw` 在送出 API 請求之前寫一筆到 `~/.claude/history.jsonl` (`display`、`sessionId`、`project`、`timestamp`)，請求失敗也寫，transcript 裡什麼都沒有 (實測)
- cache 熱度取 transcript 的最新請求、`away_summary` 與 history 裡該 session 最後一筆 `/btw` 三者最晚的時間。history 檔讀不到或格式不對時只看 transcript

### 其他

- **中文輸入法選字中剛好送鍵**：選字中的文字留在輸入法裡，框是空的，程式打的 `/compact …` 先進框，使用者選定的字接在後面 (實測)。不處理，只寫進 `docs/smart-compact.md`
- **故事 18**：「可能需要修」的說法拿掉，發起者被 unhold 後登記板留著不是錯，閒置 session 由上面的 120 秒 nudge 處理
- **`docs/smart-compact.md`**：故事 2、4、7、11、18 照這份 spec 改寫，新增 `paused` 的故事。「輸入框有草稿就不參與」與「Ctrl+S 暫存」不再列為沒有涵蓋的範圍

## Testing Decisions

- **好的測試**：從 stdin 餵 hook 的 JSON，只看外部結果：hook 的 stdout (block 與理由)、狀態檔與登記板、fake tmux/screen 收到的鍵與 buffer 指令、fake cswap 收到的呼叫。不檢查內部函式，下面列的例外除外
- **主要 seam：沿用現有的 hook seam**，同時模擬好幾個 session (spec C 的做法)。fake tmux 多一個每次收到 `send-keys`、`paste-buffer` 時執行的腳本 (比照現有的 `FAKE_ON_CAPTURE`)，測試用它照實測的行為改畫面：Ctrl+S 後框變空、compact 後草稿放回、被擋下的 prompt 接在原有文字後面另起一行、`[Pasted text …]` 再貼一次展開
- **競態用注入點打中，不靠運氣**：沿用 #78、#82 的做法，在檢查與動作之間插一段腳本改掉狀態。要涵蓋的窗口：
  - 存下草稿之後、送 Ctrl+S 之前使用者又打了字 (結果要是「不同，不碰」)
  - Ctrl+S 之後框沒有變空
  - 還原比對時框正在變
  - `stopped` 時 pause 指令與 `idle_prompt` 同時到
  - `stopped` 逾時與 `idle_prompt` 在 80 秒交界
  - 兩個等待中的 gate 同時 nudge 同一個有草稿的 session (只能送一次 Ctrl+S，沿用 `nudge-two-waiters-one-send`)
  - 截取框上方之後、送鍵之前出現排隊的訊息
  - resume 把 `paused` 改成 `stopped` 時 nudge 正在判斷
- **純函式用表格式單元測試**：把原文照 Claude Code 的規則排版 (空白斷行、硬切、寬度 pane 減 4、多行、行首行尾空白、中文)、認出 `[Pasted text …]`、從 history 讀出最後一次 `/btw` (欄位缺、壞掉的行、別的 session)、18% 門檻的計算
- **負載下重複跑**：注入點打不到的時序 (背景程序等草稿放回) 寫成一般測試列，收尾時在 Docker 裡平行跑幾十次，0 次失敗才算過
- **第二個 seam：真的 Claude Code 加假 API 的 Docker 端到端測試**，沿用 spike 的 image 做法 (Claude Code 2.1.336、假的 Messages API、`--network none`)，裝上這次的 hook，跑幾個最依賴 Claude Code 真實行為的情境：
  - 強制流程遇到草稿：暫存、compact、草稿放回、不送出
  - 被擋下的多行 prompt 與含中文的 prompt：放回、比對、送出
  - `/smart-compact-pause` 被 block、後面多打的文字放回框裡
  - screen 上的多行貼回
  - block 之後 Claude Code 會不會發出 `idle_prompt` (決定 resume 之後由誰 compact)

  不放進 `bash tests/run`，跟 `tests/roles/claude_code/codex-config.sh` 一樣另外跑，Claude Code 升級後要更新
- **環境**：只在 Docker 裡測試，不部署到這台機器。`bash tests/run`、第二個 seam 與 role 的實際執行 (跑兩次，第二次 `changed=0`) 都在 Docker 裡跑
- **prior art**：`tests/smart-compact-planned.sh`、`tests/smart-compact-forced.sh`、`tests/smart-compact-round.sh` 的列、`tests/smart-compact-hook.sh` 的注入列、spike 的 Dockerfile 與假 API

## Out of Scope

- 切換權與挑帳號的方式：不改 (D1)，壞掉的帳號由 `usageStatus` 判斷
- CLI 的 skip 與 resume：`smart-compact exempt` 維持只作用在當下一輪
- 中文輸入法選字中送鍵的處理：只寫進文件
- 使用者打在行尾的空白：比對不出來，接受
- #90 (gate 登記自己後到 claim 前登記板被刪掉，可能多 nudge 一次)：另外處理
- 跨機器的協調

## Further Notes

- Claude Code 的輸入框、Ctrl+S、被擋下的 prompt、bracketed paste、排隊的訊息、`/btw` 與 idleCompaction 的行為，都是 2026-12-12 在 Docker 裡對 Claude Code 2.1.336 實測或讀程式碼得到的，都是沒有公開文件的內部行為。實作時先確認當時的版本仍然如此
- 實測時發現 `pkill -f` 會配對到自己的 shell，測試要用 PID 檔
- **對話框開著時不碰輸入框** (2.1.346 重現，使用者 2026-12-12 同意加入)：見〈對話框開著時不碰輸入框〉
- **暫存提示與內容超出畫面的規則** (使用者 2026-12-12 決定)：見〈框裡有草稿時先 Ctrl+S 暫存再 compact〉第 2 步
- **ticket 前的檢查補上的規則** (2026-12-12)：pause 旗標什麼時候清掉、`to-compact` 之後下 pause 或 skip 怎麼辦、`paused` 時 auto-compact 跟手動 `/compact` 一樣、statusline 的 ` pause` 與 ` skip`、nudge 等的只有 `busy` 的 session、使用者自己的暫存會被 Ctrl+S 蓋掉
- **請使用者確認**：
  - screen 上被擋下的 prompt 不自動送出 (只留在框裡並說明)
  - resume 進入 `stopped` 後，由背景程序代替 `idle_prompt` 打 `/compact`

## Tickets

由 `/mattpocock-skills:to-tickets` 在 2026-12-12 切出，依 blocking 順序排列。互不依賴的 ticket 並行。

| issue | ticket | blocked by |
|---|---|---|
| #93 | D0：fake tmux 的送鍵腳本 (prefactor) | 無 |
| #94 | D8：nudge 的時機與 cache 熱度算 /btw | 無 |
| #95 | D1：/smart-compact-pause 與 paused，指令由 hook block | #93 (D0) |
| #96 | D4：強制流程遇到草稿先 Ctrl+S 暫存，還原後比對 (tmux、單行) | #93 (D0) |
| #97 | D2：/smart-compact-resume 取代 standby | #95 (D1) |
| #98 | D3：真正的 /smart-compact-skip，取代 exempt skill | #95 (D1) |
| #99 | D5：多行貼回、[Pasted text …] 展開與 screen | #96 (D4) |
| #100 | D6：nudge 遇到草稿也先暫存，這一輪照常等它 | #96 (D4) |
| #101 | D7：送鍵前先看排隊的訊息 | #96 (D4) |
| #102 | D9：真 Claude Code 的端到端 Docker 測試 | #97、#98、#99、#100、#101 |
| #106 | D11：強制流程遇到排隊的訊息照常 compact，等別人 compact 時收到的 prompt 記下來之後送回 | #102 (D9，佇列行為的實測) |
| #107 | D12：resume 帶文字時在需要 `idle_prompt` 的狀態不生效，讀回草稿遇到較窄 pane 的歧義時直接讀 | 無 |
| #103 | D10：smart compact 的介紹影片 | #94 到 #102、#106、#107 (前置檢查可以先做) |

spec E (#115) 的〈pause 只由使用者解除〉(使用者 2026-12-16 決定，E8 #123) 推翻了這份 spec 裡 pause 旗標與 `paused` 因帳號或窗口改變而失效的規則，User Story 11、〈`paused`：停在 compact 之前，等使用者決定〉的離開方式、〈三個指令的分工〉的 pause 與 resume、〈nudge 的時機〉已直接改寫成現況。

spec E (#115) 的〈接手之後自己 compact 也問要不要換帳號〉(使用者 2026-12-16 決定，同日縮小範圍，E6 #121) 推翻了接手留下的 suppress 期間手動 compact 一律不換帳號的行為，〈`paused`：停在 compact 之前，等使用者決定〉的離開方式新增一點說明，〈三個指令的分工〉的 skip 改寫成不照說話接手的規則。平常 `standby` 時的手動 compact 與 auto-compact 沒有改變。

spec E (#115) 的〈超出框高度的草稿一行一行讀下來〉(使用者 2026-12-17 決定，E13 #128) 推翻了〈框裡有草稿時先 Ctrl+S 暫存再 compact〉第 2 步「框的內容超出畫面」一律等待的規則，已直接改寫成現況。

spec F (#130) 的〈暫存位被占用時的新流程〉(使用者 2026-12-19 決定，F3 #133、F4 #134) 又推翻了〈框裡有草稿時先 Ctrl+S 暫存再 compact〉第 2 步暫存位被占用時清框再打回、讀不出完整原文就等的規則，連同上一段 spec E 改過的「框的內容超出畫面」，現在一律送出草稿由 hook 擋下，已直接改寫成現況。spec F 的〈拿掉的東西〉也拿掉了 screen，第 1 步的「screen 見下面」跟著改掉。這份 spec 裡其他提到 screen 的段落 (User Story 41、〈screen 上看不到框裡的文字〉等) 留著原本的決定，已經不適用。〈實測〉裡連按 Ctrl+U 的分批與讀回框裡的文字是為清框再打回寫的，也一樣不再用到，兩處都已註明。

#106、#107 是使用者在 2026-12-13 看完實作中留下的待決事項後做的決定，spec 這次直接改寫對應的段落 (〈三個指令的分工〉的 resume、〈比對〉的讀回、〈送「繼續」或重送 prompt 前先看有沒有排隊的訊息〉、User Stories 43-46)，讓 review 時讀檔案就看得到最後的行為。
