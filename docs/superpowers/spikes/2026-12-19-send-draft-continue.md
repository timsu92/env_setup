# Spike：用同一套手法在 compact 後送「繼續」，hook 用記號檔分辨輸入框草稿

- **Claude Code 版本**：2.1.351 (image `smart-compact-e2e:2.1.351`)，Docker、`--network none`，拋棄式 worktree `/home/tim/projects/env_setup-wt/spike-ups` 唯讀掛載 (結束後 `git status` 仍是乾淨的)。tmux 100x30，假的 Messages API，沒有用到任何真的帳號、憑證或 cswap
- **腳本**：放在 `/tmp/claude-1000/s/601234057246/scratchpad/cont/`，跟 `flow/` 分開，`flow/` 底下的檔案都沒有動
  - `cups-hook.sh`：測試用的 `UserPromptSubmit` hook。prompt 開頭是 `<task-notification>` 或 `<agent-message` 就當 handback 放行。否則如果 `$E/marker` 存在，就用 `mv` 拿走它 (只有一個呼叫拿得到)，當成輸入框草稿，照 `$E/draft-mode` 回應 (預設 `wait:60:block`，也就是等控制端寫 `$E/release` 再回 block)。其他的照 `$E/other-mode` 回應 (預設放行)
  - `cflow.sh`：`cflow <label> <草稿>` 照使用者的流程逐步按鍵，每一步先確認框的內容 (沿用上一份 `aflow` 的 `stable_box`、`cs_if_full`)。可以打開的變化：`BUSY=1` 忙著、`STASHFN=s_none` 沒有暫存草稿、`CONT=繼續` 換送出的字、`OTHERMODE=block` 誤擋「繼續」、`NOMARKER=1` 不寫記號 (草稿被誤放行)、`MARKCONT=1` 在「繼續」送出前才寫記號 (兩則對調)、`RELEASE=pass` hook 等完之後放行草稿、`HOLD=<秒>` hook 多等幾秒
  - `cextra.sh`：`chain` (先跑改良的 `/compact` 流程，再接著送「繼續」)、`bgstart`/`wait_handback` (背景 Bash 完成時產生 `<task-notification>`)、`race` (兩次 Enter 幾毫秒內送出)、`empty` (框裡沒有草稿)
  - `cbatch1.sh` 到 `cbatch8.out`：每一批的指令與輸出
- **證據**：`/tmp/claude-1000/s/601234057246/scratchpad/cont/evidence/` (`cases/<label>.report` 是每個情境的時間軸、hook 呼叫、事件與送給 API 的內容，`cases/<label>.<步驟>.txt` 是各步驟的畫面，`requests.log` 是假 API 收到的所有 request，`events.log` 是 spy 記下的所有 hook 事件，`ups/` 是每次 hook 呼叫的輸入、分類與回應，`debug.txt` 是 Claude Code 的 debug log)
- **名詞**：暫存草稿寫成 STASH，輸入框草稿寫成 DRAFT，「繼續」用 `continue please CONT-<label>` (另有一個情境用真的「繼續」)。時間一律是「按下送出 DRAFT 的 Enter 之後幾秒」。「送給 model」以 request log 裡有沒有 `DRAFT-<label>`、`STASH-<label>` 或「繼續」的字判斷

## 總表

| # | 問題 | 結論 | 證據強度 |
|---|---|---|---|
| 1 | 照改良流程把 `/compact` 換成「繼續」 | **可以運作**。閒著時「繼續」送出後顯示 `Queued`，它的 `UserPromptSubmit` 在 DRAFT 的 hook 回 block 之後約 20 ms 才觸發，放行後立刻送給 model。忙著時「繼續」的 hook 在按下 Enter 當下就觸發並放行 (跟 DRAFT 的 hook 同時在跑)，但它要等 DRAFT 被擋下之後才會送出 (插進正在跑的 turn 當成 `The user sent a new message while you were working`，或 turn 已結束時成為新 turn)。DRAFT 最後都回到框裡、沒有送給 model，STASH 都回到暫存位 | 強 |
| 2 | 用記號檔分辨兩則 | **閒著時順序一定一致**，因為兩則的 hook 依序執行，第二則要等第一則回應後才開始 (連兩次 Enter 只隔幾毫秒也一樣，5/5)。**忙著時兩則的 hook 會同時執行**，正常流程裡「繼續」的 Enter 比 DRAFT 晚 0.8 秒以上，所以一定是 DRAFT 先拿到記號，但兩次 Enter 只隔幾毫秒時，8 次裡有 3 次是「繼續」先拿走記號。控制端改成「等記號檔被拿走才打『繼續』」之後 8/8 正確 (記號在 Enter 後 15 到 25 ms 被拿走)。handback 不論出現在記號寫入之後、DRAFT 之前，或是 hook 等待期間，都照到達順序觸發 hook，而且被放行、不會拿走記號 | 強 |
| 3 | 組合 | 單行、`[Pasted text]`、圖片、貼上加圖片，暫存位有或沒有 STASH，閒著與忙著，接在真的 `/compact` 流程之後，全部達到目標。框裡的 placeholder 與圖片都保留，之後原樣送出時 model 收到完整的 `<pasted_content>` 與 image block | 強 (15 個情境) |
| 4 | 失敗模式 | 誤擋「繼續」：閒著時框變成 `DRAFT\|繼續`，agent 沒有接著做，草稿都還在。忙著時「繼續」立刻被擋回框裡，STASH 不會被叫回來，控制端看到框裡有東西就按 Ctrl+S，**把「繼續」存進暫存位、覆蓋掉 STASH**。誤放行 DRAFT：**DRAFT 當成使用者訊息送給 model** (閒著是一個新 turn，忙著是插進 turn 的訊息)，框是空的，「繼續」也照樣送出。兩則對調 (「繼續」拿走記號)：DRAFT 送給 model，「繼續」被擋回框裡，agent 收到的是草稿而不是「繼續」 | 強 |

## 組合結果

欄位說明：「框」與「暫存位」是整個流程跑完、回到閒置後的內容 (`|` 是換行)，「送給 model」是這個情境期間 request log 裡出現的草稿或「繼續」，「hook 順序」是 hook 呼叫的開始時間與分類。

### 正常流程 (hook 只擋 DRAFT)

| 情境 | DRAFT | STASH | 狀態 | 框 | 暫存位 | 送給 model | hook 順序 |
|---|---|---|---|---|---|---|---|
| `c0si` `c0sip` | 單行 | 有 | 閒著 | `DRAFT-c0sip single line` | STASH | 只有「繼續」 | draft +0.03 (block +2.80)、other +2.83 |
| `c0pap` | 貼上 | 有 | 閒著 | `DRAFT-c0pap before [Pasted text #1 +12 lines] after` | STASH | 只有「繼續」 | 同上 |
| `c0imp` | 圖片 | 有 | 閒著 | `DRAFT-c0imp look [Image #2] please` | STASH | 只有「繼續」 | draft +0.04 (block +2.74)、other +2.76 |
| `c0sin` | 單行 | 無 | 閒著 | `DRAFT-c0sin single line` | 空 | 只有「繼續」 | 同上 |
| `c0pan` | 貼上 | 無 | 閒著 | `DRAFT-c0pan before [Pasted text #3 +12 lines] after` | 空 | 只有「繼續」 | 同上 |
| `c0imn` | 圖片 | 無 | 閒著 | `DRAFT-c0imn look [Image #4] please` | 空 | 只有「繼續」 | 同上 |
| `c0zh` | 單行，送真的「繼續」 | 有 | 閒著 | `DRAFT-c0zh single line` | STASH | 只有「繼續」 | 同上 |
| `c0ri` | 貼上加圖片 | 貼上加圖片 | 閒著 | `DRAFT-c0ri rich [Pasted text #9 +12 lines] pic [Image #10] end` | 見下 | 只有「繼續」 | 同上 |
| `k0si` | 單行，先跑 `/compact` 流程 | 有 | 閒著 (compact 剛完成) | `DRAFT-k0si single line` | STASH | 只有「繼續」 | 同上 |
| `k0im` | 圖片，先跑 `/compact` 流程 | 有 | 閒著 (compact 剛完成) | `DRAFT-k0im look [Image #11] please` | STASH | 只有「繼續」 | 同上 |
| `c1sip` | 單行 | 有 | 忙著 | `DRAFT-c1sip single line` | STASH | 只有「繼續」(插進 turn) | draft +0.03 (block +2.53)、other +0.81 (立刻放行) |
| `c1pap` | 貼上 | 有 | 忙著 | `DRAFT-c1pap before [Pasted text #5 +12 lines] after` | STASH | 只有「繼續」(插進 turn) | 同上 |
| `c1imp` | 圖片 | 有 | 忙著 | `DRAFT-c1imp look [Image #6] please` | STASH | 只有「繼續」(插進 turn) | 同上 |
| `c1xs` | 單行，忙碌的 turn 在 hook 等待時結束 | 有 | 忙著 | `DRAFT-c1xs single line` | STASH | 只有「繼續」(新 turn，等 DRAFT 被擋下才送) | draft +0.03 (block +8.49)、other +0.81 |
| `h0a` | 單行，記號寫入後、Enter 前來了 handback | 有 | 閒著 | `DRAFT-h0a single line` | STASH | 只有「繼續」 | handback +3.32、draft +3.73、other +6.46 |
| `h0b` | 單行，「繼續」送出後才來 handback | 有 | 閒著 | `DRAFT-h0b single line` | STASH | 只有「繼續」 | draft +0.04、other +7.82、handback +7.87 |
| `h0c` | 單行，DRAFT 與「繼續」之間來了 handback | 有 | 閒著 | `DRAFT-h0c single line` | STASH | 只有「繼續」 | draft +0.03、handback +5.78、other +5.83 |
| `e0` | 框裡沒有 DRAFT，直接送「繼續」再看框按 Ctrl+S | 有 | 閒著 | 空 | STASH | 只有「繼續」 | other |

`c0ri` 之後把框裡的 DRAFT 原樣送出，request 裡是完整的 12 行 `<pasted_content>` 加一個 image block。這次送出把暫存位叫回框裡 (`STASH-c0ri stashed [Pasted text #7 +6 lines] pic [Image #8] end`)，再送出也是完整的 6 行貼上加一個 image block，所以兩份草稿的 placeholder 與圖片都完整保留。

### 失敗模式

| 情境 | 錯在哪裡 | 狀態 | 框 | 暫存位 | 送給 model |
|---|---|---|---|---|---|
| `f1i` | 誤擋「繼續」 | 閒著 | `DRAFT-f1i single line\|continue please CONT-f1i` | STASH | 無 (agent 沒有接著做) |
| `f1b` | 誤擋「繼續」 | 忙著 | `DRAFT-f1b single line` | **`continue please CONT-f1b` (STASH 遺失)** | 無 |
| `f2i` | DRAFT 沒有記號，立刻放行 | 閒著 | 空 | STASH | **DRAFT (新 turn)** 與「繼續」 |
| `f2b` | 同上 | 忙著 | 空 | STASH | **DRAFT (插進 turn)** 與「繼續」 |
| `f2w` | DRAFT 拿到記號，hook 等完後放行 | 閒著 | 空 | STASH | **DRAFT** 與「繼續」 |
| `f3i` | 對調：DRAFT 放行，「繼續」拿走記號被擋 | 閒著 | `continue please CONT-f3i` | STASH | **DRAFT** |
| `f3b` | 同上 | 忙著 | `continue please CONT-f3b` | STASH | **DRAFT (插進 turn)** |

### 兩次 Enter 只隔幾毫秒時，誰先拿到記號

`race`：框裡打 `DRAFT-<label> x`，寫記號，接著用三個 `tmux send-keys` 連續送 Enter、`CONT-<label>`、Enter，hook 1.5 秒後 release。

| 情境 | 狀態 | 控制端 | 結果 |
|---|---|---|---|
| `ri1` 到 `ri5` | 閒著 | 不等 | 5/5 正確，「繼續」的 hook 在 DRAFT 的 hook 回應後約 1.53 秒 (也就是 release 之後) 才開始 |
| `rd1` 到 `rd8` | 忙著 | 不等 | **3/8 錯誤** (`rd4` `rd5` `rd8`)：兩個 hook 開始時間只差 2 到 11 ms，「繼續」先拿走記號被擋回框裡，DRAFT 插進 turn 送給 model |
| `rw1` 到 `rw8` | 忙著 | 等記號檔消失才打「繼續」 | 8/8 正確，記號在 Enter 後 15 到 25 ms 被拿走 |

(第一次跑 `race` 時 `rc1` 到 `rc5` 的結果作廢，因為測試用 hook 自己的編號在兩個呼叫同時執行時撞號、互相覆蓋檔案。改成用 `mkdir` 搶編號之後重跑的是 `rd*`。這個撞號本身也證明了忙著時兩個 hook 真的同時執行)

## Q1：「繼續」在閒著時排隊，DRAFT 被擋下後才觸發 hook 並送出

`c0si` 的時間軸 (閒著，暫存位有 STASH)：

```
  +0.01 MARK c0si marker written
  +0.02 MARK c0si draft Enter
  +0.05 BOX [STASH-c0si saved draft]          ← 跟 /compact 流程一樣，STASH 在 Enter 後被叫回框裡
  +0.23 MARK c0si hook #002 started class=draft
  +0.64 MARK c0si after draft Enter C-s -> box=[]
  +1.09 MARK c0si continue Enter
  +1.11 BOX [STASH-c0si saved draft]          ← 「繼續」的送出也把 STASH 叫回來
  +1.73 MARK c0si after continue Enter C-s -> box=[]
  +2.76 MARK c0si release block
  +2.89 BOX [DRAFT-c0si single line]
-- ups hook calls
  #002 start +0.03 end +2.80 class draft answer block prompt="DRAFT-c0si single line"
  #003 start +2.83 end +2.84 class other answer pass prompt="continue please CONT-c0si"
-- events
0.03 UserPromptSubmit DRAFT-c0si single line
2.82 UserPromptSubmit continue please CONT-c0si
2.86 Stop
```

hook 等待中的畫面 (`c0si.5-before-release.txt`)，「繼續」在排隊：

```
❯ DRAFT-c0si single line
❯ continue please CONT-c0si
  ⎿  Queued · ctrl+x ctrl+s to send now
✢ Brewing… (running UserPromptSubmit hooks… 1/2 · 2s)
                                                                    draft restored · draft stashed
────────────────────────────────────────────────────────────────────────────────────────────────────
❯ Press up to edit queued messages
```

release 之後 (`c0si.5a-after-release.txt`)：

```
∷ UserPromptSubmit operation blocked by hook:
  PROBE-BLOCK-REASON
  Original prompt: DRAFT-c0si single line
❯ continue please CONT-c0si
● ok
────────────────────────────────────────────────────────────────────────────────────────────────────
❯ DRAFT-c0si single line
```

- **「繼續」排隊**：送出後顯示 `Queued · ctrl+x ctrl+s to send now`，它的 `UserPromptSubmit` 在 DRAFT 的 hook 回 block 後約 20 ms 觸發 (所有 `c0*`、`k0*`、`h0*` 都是 +2.7 到 +2.8 秒左右，等於 release 的時間)
- **放行後立刻送給 model**：request log 裡是單純的 `TEXT "continue please CONT-c0si"`，接著 Stop。block 的 reason (`PROBE-BLOCK-REASON`) 與 `Original prompt` 只出現在畫面上，request log 裡完全沒有 (`grep -c` 都是 0)
- **DRAFT 回到框裡、沒有送出**：block 回來後 DRAFT 回到空框，之後「繼續」那個 turn 跑完，框仍然是 DRAFT。所有正常流程的情境 request 裡 `DRAFT-<label>` 都是 0 次
- **STASH 恢復**：兩次 Ctrl+S (DRAFT 的 Enter 之後、「繼續」的 Enter 之後) 都在框裡有東西時才按，最後 `stash_peek` 都叫得回 STASH。「繼續」從佇列裡出來真正送出時**沒有**再叫回暫存，跟 `/compact` 一樣，叫回暫存發生在按下 Enter 的當下
- **忙著時 (`c1sip`)**：「繼續」的 hook 在 Enter 當下 (+0.81) 就觸發並放行，DRAFT 的 hook 還在等。STASH 在「繼續」的 Enter 之後 (+0.87) 被叫回框裡，Ctrl+S 存回去。release 後 DRAFT 回到框裡 (+2.60)。「繼續」在忙碌 turn 的工具結束時跟 tool result 一起送出：

  ```
  [main] TOOL_RESULT / TEXT "The user sent a new message while you were working:\ncontinue please CONT-c1sip\n\nThis is how Claude Code surfaces messages the user sends mid-turn …"
  ```

- **忙著、turn 在 hook 等待時結束 (`c1xs`)**：忙碌 turn 在 +0.83 結束，「繼續」的 hook 早在 +0.81 放行，但它**沒有先送出**，一直等到 DRAFT 在 +8.49 被擋下，才在 +8.53 成為新 turn (`[main] TEXT "continue please CONT-c1xs"`)。所以佇列是嚴格依序的，前面的 DRAFT 還在 hook 裡，後面已經放行的「繼續」也不會插隊
- **真的「繼續」(`c0zh`)**：中文經過 tmux 輸入、送出與 hook 都正常，request 裡是 `繼續`

## Q2：閒著時 hook 依序執行，忙著時同時執行，控制端要等記號被拿走

- **閒著**：第二則的 hook 一定等第一則回應後才開始。正常流程 (`c0*`) 是 DRAFT +0.03 到 +2.80，「繼續」+2.83。連續兩次 Enter 只隔幾毫秒 (`ri1` 到 `ri5`) 也一樣，「繼續」的 hook 都在 release 之後才開始，5/5 正確
- **忙著**：兩則的 hook 同時在跑 (`c1sip`：DRAFT +0.03 開始、+2.53 結束，「繼續」+0.81 開始並結束)。正常流程中控制端要先等 DRAFT 的 hook 開始、看框、按 Ctrl+S，「繼續」的 Enter 比 DRAFT 晚 0.8 秒，所以 DRAFT 一定先拿到記號 (`c1*`、`f1b` 全部正確)。但兩次 Enter 只隔幾毫秒時 (`rd1` 到 `rd8`)，兩個 hook 開始時間只差 2 到 11 ms，順序就不保證：

  ```
  rd4 #134 ts 0333.939625 class draft answer block prompt="CONT-rd4"
  rd4 #135 ts 0333.941602 class other answer pass prompt="DRAFT-rd4 x"
  ```

  debug log 也記下「繼續」被丟掉：`prompt.submit: dropped (UserPromptSubmit operation blocked by hook: … Original prompt: CONT-rd4)`，DRAFT 則插進 turn 送給 model
- **修法**：控制端按下 DRAFT 的 Enter 之後，**等記號檔消失** (被 hook 拿走) 才開始打「繼續」。`rw1` 到 `rw8` 8/8 正確，等待時間 15 到 25 ms。這比「等 hook 開始」更直接，因為記號被拿走就代表分類已經決定了。改良流程本來就要等 hook 開始並看框，多這個條件幾乎不增加時間
- **handback 不會拿走記號，也照到達順序觸發**：
  - `h0a`：記號寫入後先來了 `<task-notification>` (+3.32)，hook 分類成 handback 並放行，記號還在 (`handback UPS #58 seen, marker still there`)。之後 DRAFT 的 Enter 才拿走記號 (+3.73)
  - `h0c`：背景工作在 DRAFT 的 Enter 與「繼續」的 Enter 之間完成 (輸出檔最後寫入在兩者之間)，hook 觸發順序是 DRAFT、handback、「繼續」
  - `h0b`：背景工作在「繼續」的 Enter 之後完成，順序是 DRAFT、「繼續」、handback
  - 三個情境最後都是框 DRAFT、暫存位 STASH，handback 的 turn 與「繼續」的 turn 都照常跑完。handback 的 turn 沒有叫回暫存
- **`<agent-message` 沒有實測**：hook 用同一條字首規則處理，但這次沒有產生真的 agent message

## Q3：所有組合都達到目標

見上面的〈正常流程〉表。補充：

- **placeholder 與圖片**：`[Pasted text #N +12 lines]`、`[Image #N]` 在 block 之後原樣回到框裡。圖片情境的 hook 輸入有 `attachments` (`image-<hash>.png`)，但 request 裡沒有任何 image block 或 DRAFT 文字
- **沒有 STASH**：兩次 `cs_if_full` 看到的框都是空的 (閒著時 Enter 後沒有東西被叫回來)，所以都沒按 Ctrl+S，最後暫存位是空的，沒有多存任何東西
- **接在真的 `/compact` 流程之後 (`k0si`、`k0im`)**：`/compact` 流程結束時框是 `DRAFT-k0si single line`、畫面右上是 `draft stashed`，接著送「繼續」，結果跟單獨跑一樣。這就是典型情況 (compact 完、agent 停著)
- **框裡沒有 DRAFT (`e0`)**：不用記號，直接打「繼續」送出。STASH 在 Enter 後 40 ms 被叫回框裡，控制端照樣看框按 Ctrl+S，最後框空、暫存位 STASH，只有「繼續」送給 model
- **一個旁支 request**：`c0si` 期間假 API 還收到一個沒有 tools 的 request (`<tools-used-before-summary>…<session>\nwarmup-c0si\n\ncontinue please CONT-c0si\n</session>`)，內容是 session 裡已送出的文字，沒有 DRAFT 或 STASH

## Q4：誤判任一邊都會出事，其中兩種會讓草稿離開使用者手上

- **誤擋「繼續」，閒著 (`f1i`)**：「繼續」從佇列出來時被擋，接在剛放回的 DRAFT 後面，框變成 `DRAFT-f1i single line|continue please CONT-f1i`，跟上一份實測 `/compact` 遇到 block 時「接在框裡既有文字後面、隔一個換行」相同。沒有任何 request，agent 停著不動。草稿沒有遺失，但框被汙染
- **誤擋「繼續」，忙著 (`f1b`)**：「繼續」的 hook 在 Enter 當下就回 block，框裡的字沒有離開 (`after continue Enter box=[continue please CONT-f1b]`)，STASH 也沒有被叫回來 (叫回暫存只發生在送出被接受時)。控制端的 `cs_if_full` 看到框裡有東西就按 Ctrl+S，於是「繼續」被存進暫存位，**覆蓋掉 STASH**：

  ```
  final box: [DRAFT-f1b single line]
  stash:     [continue please CONT-f1b]
  ```

  控制端只要在「繼續」的 Enter 之後多檢查一個條件就能避開：框還是「繼續」的原字 (送出沒有被接受) 就不要按 Ctrl+S，改為當作失敗處理
- **誤放行 DRAFT (`f2i` 閒著、`f2b` 忙著、`f2w` hook 等完才放行)**：DRAFT 被當成使用者訊息送給 model。閒著時是獨立的 turn (`[main] TEXT "DRAFT-f2i single line"`，接著 `[main] TEXT "continue please CONT-f2i"`)，忙著時跟「繼續」一起插進 turn (`TOOL_RESULT / TEXT "The user sent a new message while you were working:\nDRAFT-f2b single line…" / TEXT "…continue please CONT-f2b…"`)。框最後是空的，草稿只留在 transcript 裡，STASH 沒事。忙著時 DRAFT 一被放行，STASH 就在 Enter 後約 0.1 秒被叫回框裡 (`f2b` +0.12)，控制端的 Ctrl+S 把它存回去了
- **兩則對調 (`f3i` 閒著、`f3b` 忙著)**：DRAFT 沒有拿到記號被放行，「繼續」拿走記號、等 release 後被擋。DRAFT 送給 model，框最後是「繼續」，agent 收到的是使用者沒打算送出的草稿而不是「繼續」，STASH 沒事。這就是忙著時兩次 Enter 太近會發生的情況 (`rd4` `rd5` `rd8`)
- **結論**：誤擋「繼續」只會讓 agent 不動 (閒著) 或讓控制端的 Ctrl+S 覆蓋 STASH (忙著，可以用上面的檢查避開)。誤放行 DRAFT 會把使用者的未送出草稿送給 model 並從框裡消失，而且送出後無法收回，所以分類必須在控制端這邊保證 (等記號被拿走才打「繼續」)，不能只靠時間差

## 建議的流程 (把 Q2、Q4 的修正加進改良流程)

1. 框裡沒有東西：直接打「繼續」、確認框剛好是「繼續」、按 Enter，之後框裡有東西就按 Ctrl+S
2. 框裡有 DRAFT：寫記號檔，按 Enter
3. **等記號檔消失** (hook 已經把這一則分類成 DRAFT)，再等框穩定，框裡有東西才按 Ctrl+S，確認框變空
4. 打「繼續」，確認框剛好是「繼續」才按 Enter
5. 等框不再是「繼續」並穩定。**框還是「繼續」的原字就停下來當作失敗** (被擋了)，不要按 Ctrl+S。框裡是別的東西 (STASH 被叫回來) 才按 Ctrl+S，確認框變空
6. 讓 hook 對 DRAFT 回 block，DRAFT 回到框裡，排隊的「繼續」接著觸發 hook、被放行、送給 model

hook 端：handback 字首 (`<task-notification>`、`<agent-message`) 先放行，再用 `mv` 原子地拿記號，拿到的那一則等控制端做完再 block，其他的放行。

## 做不到或沒做的

- **`<agent-message` 的 handback**：沒有產生真的 agent message，只測了 `<task-notification>`
- **控制端第 5 步的「被擋就停下」**：是從 `f1b` 推出來的修正，沒有另外實作一次驗證
- **hook 等待逾時**：沒有測 hook 等到 Claude Code 的 hook 逾時會怎樣
- **使用者在流程中途打字**：沒有模擬
- **真的 terminal**：全部經過 tmux `send-keys`
