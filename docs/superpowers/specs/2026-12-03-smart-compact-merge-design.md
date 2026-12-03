# 合併成 smart compact：一個狀態機涵蓋計畫切換與強制切換

Spec issue：#51。三份 spec 的 issue 依序是 #50、#51、#52。

三份依序進行的 spec 中的第二份：A [帳號判斷](2026-12-03-account-judgement-design.md) → B 合併成 smart compact → C [多 session 登記板](2026-12-03-smart-compact-multi-session-design.md)。用語見 repo 根目錄的 `GLOSSARY.md`。合併前兩支 hook 實際的狀態轉換 (從程式碼重建，附行號) 在附錄 [2026-12-03-smart-compact-baseline.md](2026-12-03-smart-compact-baseline.md)，它是「行為不變」的基準。兩份舊設計 (`2026-11-09-checkpoint-compact-design.md`、`2026-11-19-hwap-compact-before-switch-design.md`) 有些地方已經跟程式碼不一致，以附錄為準。

## Problem Statement

切帳號之前先 compact，現在由兩支 hook 各做一半：ideal-compact 依預算在 task 邊界預先 compact，hwap 在帳號到門檻時打斷 agent 立刻 compact。兩支各有自己的狀態機和狀態檔，後半段 (compact、等可用的帳號、切帳號、送「繼續」) 幾乎一樣，卻分別實作。它們之間有五個交會點：互讀對方的 phase、hwap 搶過來時要替 ideal-compact 設 `skip`、兩邊都收到同一個 `PreCompact`/`PostCompact`、hwap 送的「繼續」經過 ideal-compact 的 `UserPromptSubmit` 等等。每次修改都要同時推演兩個狀態機，下一步要加的多 session 協調 (spec C) 也得在兩邊各做一份。statusline 只看得到 ideal-compact 的狀態，強制切換進行到哪裡完全看不到。

另外有三個行為一直是錯的：
- ideal-compact 在 `armed` (agent 還在做這個 task) 時，只要使用者送 prompt 就退出並設 suppress。使用者這時通常只是補充一句話，不是要接手，真正該判斷使用者是否接手的時間是 agent 停下之後、等 `idle_prompt` 的那段時間
- 計畫切換 compact 完後，即使帳號可以用，只要預算仍 ≤ 2 就繼續等窗口 reset。這個等待建立在還不穩的 task 預算估算上
- 判斷值不值得 compact 的條件是「上次 compact 之後 assistant 有沒有回覆過」，但實測 compact 後的 context 大約還有 83k 到 133k (system prompt、tool 定義、skill 清單都在裡面)，context 不到 200k 時 compact 省下的重讀量很少

## Solution

兩支 hook 合併成一支 smart compact hook，用一個狀態檔、一把鎖。每次**流程** (一個 session 從進入準備階段到回到待命) 記住自己是**計畫切換**還是**強制切換**，前半段保留兩邊原本的停法，後半段共用。計畫切換的準備途中碰到門檻，就升級成強制切換。帳號用完又沒有帳號可切時的暫停 (gate) 仍然由同一支 hook 在 `PreToolUse`/`UserPromptSubmit` 執行。

所有名稱改成 smart compact，使用者指令變成 `/smart-compact-skip` 與 `/smart-compact-standby`。statusline 在流程進行中都顯示目前的 phase，不再只限於有 ledger 的時候。順便修正上面三個行為：只在等 `idle_prompt` 時判斷使用者接手、compact 完帳號可用就繼續、context 不到 200k 不參與。

## User Stories

1. 身為使用者，我希望切帳號前先 compact 的行為由一支 hook 負責，這樣計畫切換與強制切換不會互相干擾
2. 身為使用者，我希望計畫切換仍然等 agent 做完這個 task 才停下，這樣不會在 task 做到一半時被打斷
3. 身為使用者，我希望強制切換仍然在下一個 tool 事件就停下，這樣不會帶著用完的帳號繼續做事
4. 身為使用者，我希望計畫切換的準備途中帳號到了門檻，就直接轉成強制切換，這樣不會等 task 做完才發現已經超過上限
5. 身為使用者，我希望 agent 還在做 task 時我補充的一句話不會取消這次計畫切換，這樣我可以放心地跟 agent 說話
6. 身為使用者，我希望 agent 停下之後、自動 compact 之前，我送出的 prompt 仍然會讓這次流程退出並設 suppress，這樣我想接手時系統會讓開
7. 身為使用者，我希望強制切換時我送出的 prompt 被擋下，compact 並切完帳號後再送出，跟現在一樣
8. 身為使用者，我希望 compact 完只要帳號可以用就送「繼續」，不再因為預算估算偏低而等窗口 reset，這樣不會無故停很久
9. 身為使用者，我希望 context 不到 200k 的 session 不參與 compact，直接照原本的方式處理，這樣不會為了省一點點而停下
10. 身為使用者，我希望計畫切換挑帳號用 spec A 的計畫切換查詢，強制切換用 gate，這樣兩種切換挑帳號的規則一致
11. 身為使用者，我希望指令改名成 `/smart-compact-skip`、`/smart-compact-standby`，而且意思不變，這樣名稱跟產品一致
12. 身為使用者，我希望 statusline 在強制切換進行中也顯示 phase，這樣我看得出它停在哪一步
13. 身為使用者，我希望沒有在跑 plan (沒有 ledger) 的 session，在流程進行中也顯示 phase，這樣不跑 plan 的 session 一樣看得到狀態
14. 身為使用者，我希望帳號用完、在等可用帳號時，第三行不重複顯示等待的狀態，而由 `⏸ Paused` 那一行說明，這樣同一件事不會出現兩次
15. 身為使用者，我希望 statusline 的回合計時 (turn 開始與結束) 跟現在一樣準確，這樣合併不會影響計時
16. 身為使用者，我希望部署新版本時，舊的 hook script、舊的 skill 與 `settings.json` 裡舊的註冊都被移除，這樣不會有兩支 hook 同時動作
17. 身為使用者，我希望重開機就能清掉舊版本留在 `/tmp` 的狀態檔，不需要手動刪除
18. 身為維護者，我希望常數集中成 `SMART_COMPACT_*`，這樣看得出它們屬於同一個機制
19. 身為維護者，我希望現有兩支 hook 的測試情境都搬到新 hook 上，只有上面列出的行為改變會改預期結果，這樣合併沒有偷偷改到其他行為
20. 身為維護者，我希望 hwap-helper 與 gate 不改名，這樣帳號判斷 (spec A) 的介面保持穩定

## Implementation Decisions

### 一支 hook、一個狀態檔、一把鎖

- 新的 smart compact hook 取代 ideal-compact hook 與 hwap hook。它註冊在兩支 hook 事件的聯集上 (`PreToolUse`、`PostToolUse`、`UserPromptSubmit`、`Stop`、`Notification`、`PreCompact`、`PostCompact`、`SessionStart`)，`PreToolUse`、`UserPromptSubmit`、`PostCompact` 沿用約 8 天的 timeout，因為它們可能要等帳號
- gate (帳號用完又沒有帳號可切時暫停) 仍然是共用函式庫裡的函式，由這支 hook 在 `PreToolUse`/`UserPromptSubmit` 呼叫。hwap 寫給 statusline 的回合計時 (`turn_start`/`turn_stop`) 也由這支 hook 接手，寫入的時機不變 (gate 放行之後)
- 每個 session 一個狀態檔、一把鎖，取代兩邊各自的狀態檔。被擋下的多行 prompt 仍然另外存一個檔
- 新版本不讀舊版本的狀態檔。部署時正在進行的舊流程會中斷，回到待命，舊檔留在 `/tmp` 直到重開機。每個 repo 的預算歷史也在 `/tmp`，重開機後會一起清掉，statusline 的預算會顯示 `?`，直到重新累積幾筆 task

### 狀態：phase 加上流程的種類

- phase 是兩邊的聯集：`standby`，計畫切換準備階段的 `armed`、`stopped`、`to-compact`，強制切換準備階段的 `queued`、`stopping`，以及共用的 `compacting`、`waiting`、`continuing`
- 進入準備階段時記下這次流程的種類 (計畫或強制)。共用的後半段依種類決定 compact 後要送什麼：強制切換照 hwap 現在的規則 (重送被擋下的 prompt、被打斷的才送「繼續」、其他不送)，計畫切換送「繼續」
- **升級**：在 `armed` 或 `stopped` 時 gate 判斷要切換，而且強制切換的啟動條件成立，就直接轉成 `queued`、種類改成強制。這取代現在 hwap 替 ideal-compact 設 `skip` 的做法
- 兩邊的逾時、`skip`、`suppress`、`dirty`、`pending_inject`、ledger 相關欄位、送鍵與輸入框檢查都照附錄的現行行為保留，除了下面列出的改變

### 行為的改變 (只有這幾項)

- **suppress 的時機**：計畫切換在 `armed` 時，使用者送出的一般 prompt 不再讓這次流程退出，維持 `armed`。使用者的 prompt 可能讓 agent 改做別的事而忘了要停下，這由現行的「每完成一個 task 就再注入一次暫停指示」補上，不另外處理。只有在 `stopped` (agent 已經依要求停下，正在等 `idle_prompt`) 時使用者送出 prompt，才退回 `standby` 並設 suppress。強制切換不受影響
- **拿掉 compact 後的預算等待**：計畫切換 compact 完後，用 spec A 的計畫切換查詢決定要不要切、切到哪個帳號，接著只要 gate 判斷帳號可以用就送「繼續」，不再看預算是否 > 2
- **參與條件改成 context ≥ 200k**：計畫切換進入 `armed`、強制切換進入 `queued` 都要求目前的 context ≥ 200k (常數，之後可以調)。context 是 transcript 裡主對話最後一筆 assistant 紀錄的 `input_tokens`、`cache_read_input_tokens`、`cache_creation_input_tokens` 之和。最後一個 compact 邊界之後還沒有 assistant 紀錄時，視為剛 compact 完，context 小於門檻。讀不到 transcript 時視為達到門檻。這取代 hwap 現在的「上次 compact 後有 assistant 回覆」條件。強制切換因為 context 不足而不啟動時，照現在的做法直接切帳號

### 改名

- hook script、狀態檔、鎖檔、stderr 的前綴都改成 smart compact
- 屬於這個機制的常數 (原本的 `IDEAL_COMPACT_*` 與 hwap 流程用的常數) 改成 `SMART_COMPACT_*`。gate 與 helper 的常數 (例如 `RATE_LIMIT_*`) 不改
- 使用者指令與它們的 HTML 標記改成 `/smart-compact-skip`、`/smart-compact-standby`、`<!-- smart-compact:skip -->`、`<!-- smart-compact:standby -->`，意思不變。這兩個指令只作用在計畫切換，強制切換跟現在一樣沒有使用者指令
- hwap-helper 不改名，它是 gate 與 statusline 共用的帳號判斷工具，不屬於 smart compact

### statusline

- 第三行在 phase 不是 `standby` 時一律顯示，不再要求有 ledger。有 ledger 時格式照舊 (`📋 N left · budget n [phase]`)，沒有 ledger 時只顯示 phase 的部分
- 強制切換的 phase 也顯示
- phase 是 `waiting` 而原因是在等可用的帳號時，第三行不加 `[waiting]`，由現有的 `⏸ Paused` 那一行說明

### role

- 部署新的 hook 與兩個新的 skill，註冊新的 hook 事件
- 移除舊的 ideal-compact hook script、hwap hook script、兩個舊的 skill 目錄，以及 `settings.json` 裡兩支舊 hook 的註冊。hook 註冊工具目前只會新增不會移除，所以要加上移除的功能，而且第二次執行時不再有變更
- README 的 role 說明同步更新

## Testing Decisions

- **好的測試**：從 stdin 餵 hook 的 JSON，只檢查外部看得到的結果：hook 的 stdout (注入的指示、block 的決定)、狀態檔、fake tmux/screen 收到的鍵、fake cswap 收到的呼叫。不檢查內部函式
- **主要 seam：hook 本身**，搭配既有的 fake tmux、screen、cswap。前例是 `tests/ideal-compact-hook.sh` 與 `tests/hwap-compact-flow.sh`，兩支的所有情境都搬到新 hook 上，作為「行為沒變」的驗收。可以改預期結果的只有：〈行為的改變〉的三項、〈改名〉、〈statusline〉一節，以及 spec A 已經改掉的挑帳號規則。每一處改動都要能對應到其中一項
- **新增的情境**：計畫切換升級成強制切換、`armed` 時使用者送 prompt 維持 `armed`、`stopped` 時使用者送 prompt 退出並設 suppress、compact 後預算 ≤ 2 但帳號可用時立刻送「繼續」、context 剛好在 200k 上下、transcript 讀不到
- **statusline**：沿用 `tests/statusline-ideal-compact.sh` 的做法，加上沒有 ledger、強制切換的 phase、等帳號時不加標籤
- **role 的移除**：沿用 `tests/install-hooks.sh` 測 hook 註冊的新增與移除
- **環境**：`bash tests/run`、`ansible-lint`、`--syntax-check` 與 role 的實際執行都先在 Docker 裡跑。role 在 container 裡先裝舊版本再跑新版本，確認舊的 hook、skill、註冊都被移除，再跑一次確認 `changed=0`。只在 Docker 裡測試，不部署到這台機器 (使用者 2026-12-03 的決定)。部署由使用者自己決定

## Out of Scope

- 多 session 的協調、登記板、替其他 session 送 `/compact` (spec C)
- 挑帳號的規則本身與資料不完整時的判斷 (spec A)
- 輸入框有草稿時用 Ctrl+S 暫存再 compact：需要先做 spike 驗證 Claude Code 的還原行為，通過後另外當成小變更
- 被擋下的 prompt 含有圖片：跟現在一樣不處理

## Further Notes

- 依使用者的決定，這份 spec 在 spec A 完成之後才開始，因為計畫切換要用到 spec A 的計畫切換查詢
- 附錄的轉換表是 commit 377b8e8 時的行為，spec A 會改動 gate 與 helper，所以搬測試時以 spec A 完成後的程式碼為準
- 舊設計文件裡的門檻寫的是 6 和 3，程式碼在 377b8e8 已經改成 4 和 2

## Tickets

由 `/mattpocock-skills:to-tickets` 在 2026-12-03 切出，依 blocking 順序排列。三份 spec 依序進行，spec 內互不依賴的 ticket 才並行。

| issue | ticket | blocked by |
|---|---|---|
| #59 | B1：改名成 smart compact (行為不變) | 無 |
| #60 | B2：合成一支 smart compact hook (行為不變) | #59 (B1) |
| #61 | B3：統一成一個狀態機 | #60 (B2) |
| #62 | B4：修正 suppress 的時機，拿掉 compact 後的預算等待 | #61 (B3) |
| #63 | B5：context ≥ 200k 才參與 | #61 (B3) |
| #64 | B6：statusline 顯示流程 | #61 (B3) |
