# Spike：用「Enter → Ctrl+S → /compact → hook block」保住兩份草稿，實測結果

- **Claude Code 版本**：2.1.351 (image `smart-compact-e2e:2.1.351`)，Docker、`--network none`，拋棄式 worktree `/home/tim/projects/env_setup-wt/spike-ups` 唯讀掛載 (結束後 `git status` 仍是乾淨的)。tmux 100x30
- **probe**：以上一份實測的 `ups/` 為底，放在 `/tmp/claude-1000/s/601234057246/scratchpad/flow/`
  - `ups-hook.sh`：多了 `wait:<秒>:<預設>` 模式，hook 一直等到 `$E/release` 出現 (內容就是回應，`block` 或 `pass`) 或逾時，並記下開始與結束時間 (`ts-NNN`、`end-NNN`)
  - `flow.sh`：`flow <label> <草稿>` 照使用者的流程逐步按鍵 (`RESTASH=1` 是在 `/compact` 送出後再按一次 Ctrl+S 的變化)，背景的 watcher 每約 0.1 秒記下框的內容與 busy/compacting 狀態到 `timeline.log`，spinner 由背景程序每 0.5 秒用 BSpace 換字
  - `aflow.sh`：`aflow` 是第 6 題建議的改良流程，每一步先確認框的內容再按下一個鍵
  - `extra.sh`、`lat.sh`、`mini.sh`：單點實驗 (X1 到 X11、延遲量測、Ctrl+S 語意)
- **證據**：`/tmp/claude-1000/s/601234057246/scratchpad/flow/evidence/` (`cases/<label>.report` 是每個情境的時間軸、事件與 hook 呼叫，`cases/<label>.<步驟>.txt` 是各步驟的畫面，`requests.log` 是假 API 收到的所有 request，`events.log` 是 spy 記下的所有 hook 事件)。`evidence/run2/` 是最後補跑的「原流程 + hook 立刻 block」
- **名詞**：已存草稿寫成 STASH，未送草稿寫成 DRAFT。時間一律是「按下送出草稿的 Enter 之後幾秒」。「送給 model」以假 API 的 request log 裡有沒有 `DRAFT-<label>` 或 `STASH-<label>` 判斷

## 總表

| # | 問題 | 結論 | 證據強度 |
|---|---|---|---|
| 1 | hook 還在跑時按鍵是否立刻生效 | 全部立刻生效：Ctrl+S 在 30 到 70 ms 內清空框，打字立刻出現，`/compact` 送出後立刻進入佇列 (`Queued · ctrl+x ctrl+s to send now`)，**不會被吃掉，也不會立刻執行**，一定等草稿的 hook 回應後才開始。`ctrl+x ctrl+s` 也插不了隊。但**送出 `/compact` 這個動作本身會把暫存位的內容又放回框裡**，這是原流程失敗的原因 | 強 |
| 2 | `/compact`、hook 與 prompt 誰先 | hook 一定先回應，閒著和忙著都一樣 (忙碌的 turn 已經結束、hook 還沒回應時，佇列裡的 `/compact` 也照樣等)，所以 8-1 不會發生，永遠走 8-2。hook 回 block 時，草稿接在框裡既有文字後面、隔一個換行 (框空著時就只有草稿)。PreCompact 在 hook 結束後約 20 ms (忙碌時在 turn 的 Stop 之後約 20 ms) 觸發，PostCompact 在 compact request 回來後觸發 (SubagentStop、SessionStart 緊接在前)。**草稿會被送給 model 的情況有兩種**：block 回來時框裡已經打了 `/compact` 但還沒送出 (草稿變成 compact 的 Additional Instructions)，以及 block 回來後才打 `/compact` (變成 `DRAFT.../compact` 一般 prompt 送出) | 強 |
| 3 | 時序空隙 | 閒著時，已存草稿在 Enter 後約 20 ms 回到框裡，跟草稿離開框是同一個畫面更新，hook 在 13 到 23 ms 開始。Ctrl+S 不會太早：跟 Enter 放在同一個 `send-keys` 裡送也正確。**忙著時已存草稿根本不回來** (留在暫存位，直到下一個被接受的送出)，這時按 Ctrl+S 會把暫存叫回框裡。太晚 (block 已經把草稿放回來之後才按)：閒著時兩份草稿一起進暫存位，忙著時草稿**覆蓋掉**暫存位，已存草稿永久遺失 | 強 |
| 4 | spinner | 框是空的時候 spinner 單獨在框裡，hook 回應前清掉就不會跟草稿黏在一起 (8 種改良流程全部乾淨)。但 hook 在 spinner 還在框裡時回應，框會變成 `⠸\nDRAFT…`，之後換字的 BSpace 開始吃掉草稿的最後一個字。使用者剛好按 Enter 時 spinner 字元會被送出 (排隊之後送給 model)，而且這次送出又把已存草稿叫回框裡，spinner 接著吃掉它的最後一個字 | 強 |
| 5 | 整個流程能否完整運作 | **照原流程不行**：閒著時已存草稿最後跟草稿擠在框裡、暫存位是空的，忙著時已存草稿被當成 prompt 送給 model、`/compact` 沒執行。**hook 立刻 block 的組合全部失敗** (兩份草稿擠進暫存位、已存草稿遺失或草稿被送出)。**改良流程 + hook 等到 `/compact` 送出後才 block**：單行、多行、`[Pasted text]`、`[Image]`、兩者混合，閒著與忙著，全部達到目標 | 強 |
| 6 | 最接近的可行變化 | 改兩處：(a) 每次送出 (草稿的 Enter 與 `/compact` 的 Enter) 之後都等框穩定，**框裡有東西才按 Ctrl+S**，空的就不按 (b) hook 一定要等控制端做完所有按鍵、確認框是空的才回 block。spinner 建議不要打在框裡，要打就必須在 hook 回應前清掉並確認框是空的 | 強 (16 種組合加富文字往返) |

## 每種組合的結果

欄位說明：「框」與「暫存位」是 `/compact` 跑完、回到閒置後的內容 (`|` 是換行)，「送給 model」是這個情境期間 request log 裡出現的草稿，「compact」是有沒有 compact request 與 PostCompact。

### 原流程 (Ctrl+S 只按一次，在 `/compact` 之前)

| 情境 | 草稿 | hook | 框 | 暫存位 | 送給 model | compact |
|---|---|---|---|---|---|---|
| `i1` | 單行 | 等，spinner 後 block | `STASH|DRAFT` | 空 | 無 | 有 |
| `o0wmu` | 多行 | 等 | `STASH|DRAFT line one|line two|line three` | 空 | 無 | 有 |
| `o0wpa` | 貼上 | 等 | `STASH|DRAFT before [Pasted text #13 +12 lines] after` | 空 | 無 | 有 |
| `o0wim` | 圖片 | 等 | `STASH|DRAFT look [Image #14] please` | 空 | 無 | 有 |
| `o1wsi` | 單行，忙碌 | 等 | `DRAFT` | 空 | **STASH (`STASH…/compact` 當成 prompt)** | **無** |
| `o1wim` | 圖片，忙碌 | 等 | `DRAFT…[Image #15]…` | 空 | **STASH** | **無** |
| `o0nsi` | 單行 | 立刻 | `STASH` | 空 | **DRAFT (`DRAFT…/compact`)** | **無** |
| `o0npa` | 貼上 | 立刻 | 空 | `STASH|DRAFT…[Pasted text #1 +12 lines]…` | 無 | 有 |
| `o0nim` | 圖片 | 立刻 | 空 | `STASH|DRAFT…[Image #2]…` | 無 | 有 |
| `o1nsi` | 單行，忙碌 | 立刻 | `DRAFT` | 空 (**STASH 遺失**) | 無 | 有 |
| `o1nim` | 圖片，忙碌 | 立刻 | `DRAFT…[Image #3]…` | 空 (**STASH 遺失**) | 無 | 有 |

`o0nsi` 與 `o0npa` 是同一個流程，差別在 block 回來的時間落在 Ctrl+S 之前還是之後 (hook 處理圖片附件時多花幾毫秒就會換邊)，所以「hook 立刻 block」的結果不固定。

### 在 `/compact` 送出後再按一次 Ctrl+S (`RESTASH=1`，Ctrl+S 不看框的內容)

| 情境 | 草稿 | hook | 框 | 暫存位 | 送給 model | compact |
|---|---|---|---|---|---|---|
| `r0wsi` `r0wmu` `r0wpa` `r0wim` | 四種 | 等 | DRAFT (placeholder 都在) | STASH | 無 | 有 |
| `r0nsi` `r0nmu` `r0npa` | 單行、多行、貼上 | 立刻 | 空 | `STASH|DRAFT` | 無 | 有 |
| `r0nim` | 圖片 | 立刻 | 空 | STASH | **DRAFT** | **無** |
| `b1wsi` `b1wmu` `b1wpa` `b1wim` | 四種，忙碌 | 等 | DRAFT | 空 | **STASH** | **無** |
| `b1nsi` `b1nmu` `b1nim` | 忙碌 | 立刻 | 空 | DRAFT (**STASH 遺失**) | 無 | 有 |
| `b1npa` | 貼上，忙碌 | 立刻 | 空 | 空 | **STASH 與 DRAFT** | **無** |

閒著時這個變化已經可行，忙著時不行，因為忙著時草稿的 Enter 不會把已存草稿叫回框裡，第一次 Ctrl+S 反而把它從暫存位叫出來，`/compact` 就接在它後面送出了。

### 改良流程 (`aflow`：每次送出後框裡有東西才按 Ctrl+S)

| 情境 | 草稿 | 狀態 | hook | 框 | 暫存位 | 送給 model | compact |
|---|---|---|---|---|---|---|---|
| `a0wsi` | 單行 | 閒著 | 等 | `DRAFT-a0wsi single line` | STASH | 無 | 有 |
| `a0wmu` | 多行 | 閒著 | 等 | `DRAFT-a0wmu line one|line two|line three` | STASH | 無 | 有 |
| `a0wpa` | 貼上 | 閒著 | 等 | `DRAFT-a0wpa before [Pasted text #16 +12 lines] after` | STASH | 無 | 有 |
| `a0wim` | 圖片 | 閒著 | 等 | `DRAFT-a0wim look [Image #17] please` | STASH | 無 | 有 |
| `a1wsi` `a1wsi2` | 單行 | 忙著 | 等 | DRAFT | STASH | 無 | 有 |
| `a1wmu` | 多行 | 忙著 | 等 | DRAFT (三行) | STASH | 無 | 有 |
| `a1wpa` | 貼上 | 忙著 | 等 | `DRAFT-a1wpa before [Pasted text #20 +12 lines] after` | STASH | 無 | 有 |
| `a1wim` | 圖片 | 忙著 | 等 | `DRAFT-a1wim look [Image #21] please` | STASH | 無 | 有 |
| `x10b` | 貼上加圖片，暫存也有貼上加圖片 | 閒著 | 等 | DRAFT (兩個 placeholder) | STASH (兩個 placeholder) | 無 | 有 |
| `x10c` | 同上 | 忙著 | 等 | 同上 | 同上 | 無 | 有 |
| `x11` `x11b` | 貼上、圖片，暫存位本來就是空的 | 閒著、忙著 | 等 | DRAFT | 空 | 無 | 有 |
| `x1b` | 單行，忙碌的 turn 在 hook 等待時結束 | 忙著 | 等 9.6 秒 | DRAFT | STASH | 無 | 有 |
| `a0nsi` `a0nmu` `a0npa` `a0nim` | 四種 | 閒著 | 立刻 | 空 | `STASH|DRAFT` | 無 | 有 |
| `a1nsi` `a1nmu` `a1npa` `a1nim` | 四種 | 忙著 | 立刻 | 空 | DRAFT (**STASH 遺失**) | 無 | 有 |

`x10b`、`x10c` 之後把框裡的草稿原樣送出，request 裡有完整的 `<pasted_content>` 12 行與一個 image block。這次送出又把暫存位叫回框裡 (`STASH-x10b stashed [Pasted text #29 +6 lines] pic [Image #30] end`)，再送出也有完整的 6 行貼上與 image block。所以兩份草稿的 placeholder 與圖片在 `/compact` 前後都完整保留。

hook 立刻 block 時改良流程也救不了，因為控制端在按 Ctrl+S 之前分不出框裡是「已存草稿」還是「已存草稿加上剛放回的草稿」(閒著)，或是「剛放回的草稿」(忙著)。

## Q1：hook 還在跑時，按鍵立刻生效，`/compact` 進佇列

`i1` 的時間軸 (閒著，原流程)：

```
  +0.01 MARK i1 Enter
  +0.04 MARK i1 before C-s box=[STASH-i1 saved draft] ups=1
  +0.04 MARK i1 C-s
  +0.11 BOX [] busy                       ← Ctrl+S 70 ms 內生效
  +0.38 BOX [/compact]                    ← 打字立刻出現
  +0.66 MARK i1 /compact Enter
  +0.71 BOX [STASH-i1 saved draft]        ← 送出 /compact 把暫存又叫回框裡
  +0.97 SPIN type ⠋
  +1.02 BOX [STASH-i1 saved draft⠋]       ← spinner 接在暫存後面
  +3.03 MARK i1 release block
  +3.10 BOX [STASH-i1 saved draft|DRAFT-i1 single line] ,compacting
events: 0.02 UserPromptSubmit DRAFT-i1 single line / 3.05 PreCompact manual / 5.08 PostCompact manual
hook #002 start +0.03 end +3.04 answer block
```

hook 等待中的畫面 (`i1.5-spinner.txt`)：

```
❯ DRAFT-i1 single line

❯ /compact
  ⎿  Queued · ctrl+x ctrl+s to send now

✶ Thinking… (running UserPromptSubmit hooks… 1/2 · 2s)
                                                                                    draft restored
────────────────────────────────────────────────────────────────────────────────────────────────────
❯ STASH-i1 saved draft⠸
```

- **`/compact` 不被吃掉，也不立刻執行**：畫面顯示 `Queued`，PreCompact 在 hook 結束後 10 到 20 ms 才觸發 (`i1` 3.04 → 3.05，`i2b` 3.41 → 3.43)
- **`ctrl+x ctrl+s` 插不了隊** (X2)：hook 等待中按下後 1.5 秒畫面還是 `Queued`，release 之後才 compact (PreCompact +7.41，release 約在 +7.4)
- **送出 `/compact` 會叫回暫存**：閒著 (`i1`、`a0*`) 與忙著 (`a1*`) 都一樣，在 `/compact` 的 Enter 之後 40 到 80 ms。這是「每次被接受的送出都會把暫存位放回框裡」的同一個行為 (mini E2、E4：忙碌中排隊的一般 prompt 在 hook 放行後、閒著時的一般 prompt 在送出當下，都把暫存叫回來)

## Q2：hook 一定先回應，8-1 不會發生

- **閒著**：`/compact` 排在草稿後面，草稿的 hook 回應前不會開始 (所有 `*w*` 情境)
- **忙著，turn 在 hook 回應前結束** (`x1b`，忙碌 turn 只跑 5 秒，hook 等到 9.6 秒)：

```
0.02 UserPromptSubmit DRAFT-x1b single line
2.81 PostToolUse
2.83 Stop                ← turn 結束，佇列裡的 /compact 還是不動
9.65 PreCompact manual   ← hook 在 9.63 回 block 之後才開始
11.67 PostCompact manual
```

- **忙著，hook 先回應**：`/compact` 等 turn 結束 (`a1wsi`：hook 3.68 回 block，Stop 9.84，PreCompact 9.86，PostCompact 11.89)
- **PreCompact/PostCompact 的時間點**：PreCompact 在 hook 回應後 (閒著) 或 turn 的 Stop 後 (忙著) 約 20 ms。PostCompact 在 compact request 回來後 (假 API 延遲 2 秒，所以約 2 秒後)，順序是 SubagentStop、SessionStart、PostCompact。放回的草稿在 hook 結束後 50 到 100 ms 出現在框裡，跟 compacting 狀態幾乎同一個畫面 (`i2b`：hook 結束 3.41，PreCompact 3.43，框出現草稿 3.45，compacting 3.52)
- **block 時框的組合**：框空著時就是草稿本身。框裡有東西時草稿接在後面、隔一個換行，例如 `STASH-i1 saved draft|DRAFT-i1 single line` (`i1`)、`⠸|DRAFT-x4 single lin` (`x4`)、`/compact|DRAFT-x9 text` (X9)
- **草稿被送給 model 的兩種情況**：
  - **X9：block 回來時框裡已打好 `/compact` 但還沒送出**。框變成 `/compact|DRAFT-x9 text`，送出後 transcript 是 `❯ /compact DRAFT-x9 text`，`UserPromptSubmit` 沒有再觸發，compact request 的結尾是：

    ```
    …anything you changed that you did not create.\n\nAdditional Instructions:\nDRAFT-x9 text\n\nREMINDER: Do NOT call any tools.…
    ```

    也就是草稿當成 compact 的指示送給 model，而且這次送出把暫存叫回框裡，暫存位變空
  - **`r0nim`、`o0nsi`：block 回來後才打 `/compact`**。`/compact` 接在草稿後面變成 `DRAFT-r0nim look [Image #4] please/compact`，這是一般 prompt，hook 收到第二次 (`#022 … answer pass`)，連圖片一起送給 model
- **改良流程沒有任何一個情境把草稿或已存草稿送給 model** (表中所有 `a*w*`、`x10*`、`x11*`、`x1b` 的 request 計數都是 0)

## Q3：已存草稿 20 ms 就回來，但忙著時根本不回來

`lat.sh` 每約 10 ms 讀一次框 (hook 等待中)：

```
li1 busy=0: draft left box row at 25ms, stash in box at 25ms, hook start 19ms after Enter
li2 busy=0: draft left box row at 21ms, stash in box at 21ms, hook start 21ms after Enter
li3 busy=0: draft left box row at 24ms, stash in box at 24ms, hook start 20ms after Enter
lid busy=0: draft left box row at 20ms, stash in box at 20ms, hook start 19ms after Enter
lba busy=1: draft left box row at 26ms, stash in box at neverms, hook start 17ms after Enter
lbb busy=1: draft left box row at 24ms, stash in box at neverms, hook start 15ms after Enter
lbc busy=1: draft left box row at 19ms, stash in box at neverms, hook start 13ms after Enter
```

(框那一列的 `❯` 後面是 NBSP，不是一般空白，用 `grep '^❯ '` 會配對到 transcript 而不是框)

- **閒著**：草稿離開與暫存回來在同一個畫面更新 (約 20 ms)，hook 幾乎同時開始。Ctrl+S 太早不是問題：`x5`、`x5i` 把 `Enter C-s` 放在同一個 `tmux send-keys` 送，結果跟等過的一樣正確 (框 DRAFT、暫存位 STASH)，因為 Claude Code 依序處理按鍵，Enter 的處理裡就已經把暫存放回框裡
- **忙著**：草稿排隊、hook 開始，暫存留在暫存位，框顯示灰字 `Press up to edit queued messages` (`lb*`、`a1wsi`)。草稿被 block 之後也不會回來 (X7：block 後框是 `DRAFT-x7 text`，turn 結束後暫存位仍是 `STASH-x7 s`)。這時照原流程按 Ctrl+S，因為框是空的，Ctrl+S 的作用是「把暫存叫回框裡」(mini E1：空框按 Ctrl+S 會還原暫存)，於是 `b1wsi`：

```
  +0.04 MARK b1wsi before C-s box=[Press up to edit queued messages]
  +0.08 BOX [STASH-b1wsi saved draft]            ← Ctrl+S 叫出暫存
  +0.39 BOX [STASH-b1wsi saved draft/compact]
0.66 UserPromptSubmit STASH-b1wsi saved draft/compact   ← 當成一般 prompt 排隊，之後送給 model
```

- **太晚 (block 已經把草稿放回框裡)**：
  - 閒著：框是 `STASH|DRAFT`，Ctrl+S 把兩份一起存進暫存位 (`a0n*`、`r0n*`、`o0npa`)
  - 忙著：框只有 DRAFT，暫存位還有 STASH。**Ctrl+S 對著非空的框按下時會覆蓋暫存位** (mini E1：存 `A1` 之後在框裡打 `B1` 再按 Ctrl+S，之後空框按 Ctrl+S 只叫得回 `B1 second`，`A1` 不見了)，所以 STASH 永久遺失 (`a1n*`、`b1n*`、`o1n*`)
- **框「不是空的」不等於「暫存回來了」**：`b1wsi` 的 `wait_nonempty` 在 Enter 後 20 ms 就成立，因為那一刻框裡還是草稿本身。所以判斷時機要用「hook 已經開始」(hook 是我們的，可以自己留記號) 再等框穩定，不能只看框非空

## Q4：spinner 在框空著時安全，否則會黏住或吃字

- **正常情況** (所有 `a*w*`)：spinner 打在空框裡，hook 回應前用 BSpace 清掉，框回到空的之後才 release，草稿放回後只有它自己
- **hook 在 spinner 還在框裡時回應** (`x4`，`LATE_RELEASE=1`)：

```
  +3.31 MARK x4 release block (spinner on)
  +3.39 BOX [⠸|DRAFT-x4 single lin⠼] ,compacting   ← spinner 留在第一行，換字的 BSpace 吃掉草稿的 e
  +4.87 BOX [⠸|DRAFT-x4 single lin]                ← 清 spinner 只清掉最後一個字元
```

  最後的框是 `⠸|DRAFT-x4 single lin`，草稿少一個字、多一行 spinner。spinner 程序以為自己的字元在最後面，但草稿已經接在後面了，所以 BSpace 刪的是草稿
- **使用者剛好按 Enter** (`x3` 閒著、`x3b` 忙著)：
  - spinner 字元被送出：閒著時排在 `/compact` 後面，compact 完成後成為一個新 turn (`UserPromptSubmit ⠸` 在 6.68，request 裡有 `⠸`)。忙著時立刻觸發 hook 並排隊，送給 model 時是 `The user sent a new message while you were working:\n⠸`
  - 這次送出把暫存叫回框裡 (`+3.83 BOX [STASH-x3 saved draf⠼]`)，spinner 接著在暫存後面換字，BSpace 吃掉暫存的最後一個字
  - 最後框是 `STASH-x3 saved draf|DRAFT-x3 single line`，暫存位是空的

## Q5：原流程不能運作，改良流程在 hook 等待時全部通過

見上面三張表。原流程失敗的根本原因只有一個：**每次被接受的送出都會把暫存位放回框裡**，而原流程只在草稿送出後按一次 Ctrl+S，`/compact` 送出又把它叫回來了。忙碌時還多一個原因：草稿排隊時暫存不會回來，第一次 Ctrl+S 反而把它叫出來。

## Q6：改良流程

照下面的步驟，16 種組合中「hook 等待」的 8 種，加上富文字 (`x10b`、`x10c`)、沒有暫存 (`x11`、`x11b`)、turn 在 hook 等待時結束 (`x1b`) 全部達到目標：

1. 讀下框裡看得到的草稿 (跟原流程一樣)
2. 按 Enter，hook 開始並**持續等待**，不能立刻回應
3. 等 hook 已經開始 (hook 自己留記號)，再等框的內容連續兩次 0.1 秒讀到一樣 (`stable_box`，把灰字 `Press up to edit queued messages` 當成空的)
4. 框裡有東西 (閒著：已存草稿回來了) 才按 Ctrl+S，確認框變空。框是空的 (忙著，或本來就沒有暫存) 就不按
5. 確認框是空的，打 `/compact`，確認框剛好是 `/compact` 才按 Enter
6. 等框不再是 `/compact` 並穩定，框裡有東西 (`/compact` 的送出把暫存叫回來了，閒著和忙著都會) 就再按一次 Ctrl+S，確認框變空
7. (選擇性) spinner：只在空框裡打，停下來之後確認框是空的
8. hook 回 `decision:block`：草稿回到空框，排隊的 `/compact` 在約 20 ms 後 (忙著時等 turn 結束) 執行

閒著時改良流程的時間軸 (`a0wsi` 之類) 跟 `RESTASH=1` 一樣，忙著時 (`a1wsi`)：

```
  +0.23 MARK a1wsi hook started
  +0.35 MARK a1wsi after draft Enter box=[]                  ← 暫存沒回來，不按 Ctrl+S
  +0.79 MARK a1wsi /compact Enter
  +0.87 BOX [STASH-a1wsi saved draft]                         ← /compact 的送出叫回暫存
  +1.42 MARK a1wsi after /compact Enter C-s -> box=[]
  +3.66 MARK a1wsi release block
  +3.74 BOX [DRAFT-a1wsi single line]
  +9.95 BOX [DRAFT-a1wsi single line] ,compacting
final box: [DRAFT-a1wsi single line]  stash: [STASH-a1wsi saved draft]
requests containing DRAFT-a1wsi: 0  containing STASH-a1wsi: 0  compact reqs: 1
```

這個流程成立的前提，以及剩下的風險：

- **hook 必須等控制端**：hook 只能在第 6 步 (加上 spinner 清掉) 之後才回應。hook 早回應的每一種時機都已經實測會出事：第 4 步之前 (兩份擠進暫存位或 STASH 被覆蓋)、第 5 步打字途中 (X9，草稿變成 compact 指示)、第 5 步之前 (草稿接上 `/compact` 送出)、spinner 還在框裡 (`x4`，吃字)
- **使用者在這段期間打字或按 Enter 一樣會出事**：使用者的字會跟 spinner 一樣留在框裡，按 Enter 會把框裡的東西送出並把暫存叫回來 (`x3`)。整段 (第 2 步到第 8 步) 在這次實測裡約 3 到 4 秒，忙碌時 hook 等待的時間不變，只是 compact 要等 turn 結束
- **spinner 建議不要打在框裡**：它本身就是使用者按 Enter 時會被送出的內容，提醒可以改用框以外的地方 (例如 tmux 的狀態列或 `display-message`)。要打在框裡的話，清掉之後一定要確認框是空的才讓 hook 回應
- **立刻執行的 `/compact` (沒有任何東西在佇列裡時) 叫回暫存的時間不同**：`r0nsi` 裡它在 compact 完成時才把暫存放回框裡 (+2.78)，`o0npa` 裡框中有 spinner 時就沒有放回。改良流程裡 `/compact` 一定是排在 hook 後面，不會走到這條路，所以這次沒有再追

## 做不到或沒做的

- **8-1 的行為**：因為 `/compact` 永遠等草稿的 hook 回應後才開始，8-1 無法觸發，所以沒有它的結果。hook 回 `pass` 的話草稿當然會送出，沒有另外跑
- **使用者在流程中途自己打字**：只測了 spinner 與在 spinner 期間按 Enter，沒有模擬使用者打一般文字
- **真的 terminal**：全部經過 tmux `send-keys`，按鍵是一個一個依序送進去的。真的鍵盤輸入同樣是依序處理，但沒有驗證
