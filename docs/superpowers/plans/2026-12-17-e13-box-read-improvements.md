# E13：讀輸入框的改進 (copy mode 自動退出、超出框高度的草稿一行一行讀) Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-16-smart-compact-cleanup-design.md` 〈行為修正〉的「tmux 的 copy mode 自動退出」與「超出框高度的草稿一行一行讀下來」，user story 14b、14c

**Ticket:** #128

**Base:** 2db9346 (`feat/115-smart-compact-cleanup`，已包含 E1 到 E12)

**Goal:** 強制流程看自己的輸入框、nudge 看別的 session 的輸入框時，tmux 的 copy mode 先退出再重看；暫存位已被占用而草稿超出框的高度時，確認整個框沒有使用者自己貼的 `[Pasted text …]` 之後一行一行讀下來、清掉，送出 `/compact` 再原樣打回。計畫流程與 screen 照舊。

## Acceptance criteria (逐字取自 #128)

- [ ] 先在 Docker 裡用真的 Claude Code 實測並寫進文件：移動游標時藏起來的行會不會捲進畫面、`N more` 的數字會不會跟著變；在最後一行按 Ctrl+U 清掉之後上面的行會不會捲下來；多行草稿照 `2N-1` 次 Ctrl+U 清得乾淨。不測移出框之後的行為
- [ ] copy mode：強制流程與 nudge 遇到 copy mode 先退出再重看，框看得懂就照常送；計畫流程打進自己的 session 時不退出；pane 不在 copy mode 時不送任何鍵
- [ ] 暫存位已被占用、草稿超出框的高度、框裡沒有 `[Pasted text …]`：強制流程讀到完整原文、送出 `/compact`、原文原樣打回，不再停下來等；nudge 也一樣送出並打回，不再跳過這一圈
- [ ] 框裡有使用者自己貼的 `[Pasted text …]` (含藏在畫面外的)：照現在的規則等，一個字都不刪
- [ ] Up/Down 的次數照框的行數、游標位置與 `N more` 算，永遠不移出輸入框；算不出來就不移動
- [ ] 開始清之前先寫好草稿檔；每清一行前後都重讀框，出現草稿沒有的字 (使用者剛好在打字) 就停下，把已經清掉的原文打回去，字不會弄丟
- [ ] screen：copy mode 與超出框高度的草稿都照舊。文件寫清楚 screen 上算不出游標在第幾行 (`__box_rows_below` 只支援 tmux)，游標不在最後一行時清不乾淨，會把清掉的打回去並放棄這次 `/compact`
- [ ] hook 測試涵蓋 (假的輸入框要能模擬 copy mode、`N more` 與捲動)；e2e (Docker 真的 Claude Code) 加兩個情境：暫存位被占用而有兩行以上的草稿 (清得乾淨、`/compact` 送出、草稿原樣打回)，以及暫存位被占用而草稿超出框高度
- [ ] `docs/smart-compact.md` 更新：提到 copy mode 的地方 (欄位說明、輸入框看不懂的故事、逾時、nudge)、`smart-compact-input-field.sh` 的 copy mode 註解、草稿處理的〈有暫存提示，但讀不出完整原文〉與 nudge 那段

## 實測結果 (AC 1，Claude Code 2.1.346，tmux 3.4，pane 100x30)

e2e 新增的量測情境 `probe-box-scroll` (`tests/roles/claude_code/smart-compact-e2e/scenarios.sh`) 印出每一步的游標、框在畫面上的第一行、上下橫線的 `N more` 與畫面上的各行。打 40 行 (`line 1` … `line 40`) 之後：

- **框最多顯示 10 行**，游標在最後一行時上橫線是 `↑ 30 more`，下橫線沒有標記
- **移動游標時藏起來的行會捲進畫面，`N more` 跟著變**：按 Up 時游標先在框裡往上走，到框裡第 6 行 (index 5) 之後畫面往上捲、游標停在 index 5。例如按 9 次 Up 是 `↑ 25 more` / `↓ 5 more`，顯示 `line 26`…`line 35`，游標在 `line 31`。量到的每一步都剛好是 `框頂 = clamp(游標 - 5, 0, 總行數 - 10)`，`↑ N + 顯示的行數 + ↓ M` 一直等於 40。按 Down 回去也一樣，回到最後一行時又是 `↑ 30 more`
- **`N more` 數的是畫面上的列，Up/Down 也是一列一列走**：6 行各自換成兩列的草稿 (加上前面剩下的一行) 共 13 列，顯示 10 列時是 `↑ 3 more`；按 Up 一次游標往上一列，留在同一個邏輯行裡
- **在最後一行按 Ctrl+U 清掉之後，上面的行會捲下來**：游標在 `line 40` 行尾時，第 1 次 Ctrl+U 把那一行清成空的 (框仍是 `line 31`…`line 39` 加一個空行)，第 2 次刪掉換行，框變成 `↑ 29 more` 而顯示 `line 30`…`line 39`。之後每兩次 Ctrl+U 少一行、`↑` 少 1，再按 20 次是 `↑ 17 more`
- **Ctrl+U 只刪到這一列的開頭**：自動換行出來的第二列 (`word … end6`)，一次 Ctrl+U 就整列不見，游標回到上一列行尾而且停在換行時被吃掉的空白後面 (x=95，文字到 x=94)；再按一次清掉第一列，第三次才刪掉上一行結尾的換行
- **多行草稿照 `2N-1` 次 Ctrl+U 清得乾淨**：三行草稿 (另外前面還有一行)，游標在中間那行時按 Down、Ctrl+E、5 次 Ctrl+U，三行剛好清掉，只剩前面那一行與一個空行
- **copy mode**：pane 不在 copy mode 時 `tmux send-keys -t <pane> -X cancel` 回 1，框裡的字不變 (沒有任何鍵進 Claude Code)；在 copy mode (含捲動過的) 時回 0，`pane_in_mode` 變回 0，框不變。另外在單純的 tmux 量到：`clock-mode` 時 `-X cancel` 回 1 (`not in a mode`) 而 mode 不變，`copy-mode -q` 才退得出；疊了 `choose-tree` 再進 copy mode 時，`-X cancel` 只退出 copy mode，`pane_in_mode` 仍是 1 以上

結論：ticket 的前提成立，第 2 點做得成。

## 現況

- `__mux_inputbox_state` 在 `#{pane_in_mode}` 不是 0 時回 `unsure`。強制流程啟動時遇到 `unsure` 交給背景程序等 (E1)，nudge 跳過這一圈
- `__box_plan` 遇到暫存提示而 `more=1` 或 `pasted=1` 時回 2：強制流程在 hook 裡每 `SMART_COMPACT_BOX_POLL_SEC` 秒重看，nudge 這一圈不送
- `__box_clear` 只處理整個框都在畫面上的草稿 (Down 到最後一行、Ctrl+E、`2N-1` 次 Ctrl+U，每輪重看，最多 4 輪)

## 做法

1. **測試先寫、在 base 上確認失敗** (`test`)：
   - `tests/fakes/tmux`：`send-keys -X <command>` 在 pane 不在 mode 時回 1 (跟真的 tmux 一樣)，在 mode 時交給 `$FAKE_ON_SEND`，回它的結束碼
   - `tests/lib/cc-box.sh`：`-X cancel` 退出 `copy-mode` 旋鈕；新旋鈕 `mode-stuck` (像 clock-mode，`-X cancel` 退不出)；新旋鈕 `view` (框最多顯示幾列)：超過時照實測的規則捲動，上下橫線畫 `↑ N more`/`↓ M more`，捲出的第一列用續行縮排；新鍵 Up；在第一列按 Up、在最後一列按 Down 記進 `violations`
   - `tests/common-helpers.sh`：copy mode 沒有 `BOX_LEAVE_COPY_MODE` 時照舊 `unsure`、不送鍵；有的時候送一次 `-X cancel` 再重看；不在 mode 時不送；`-X cancel` 退不出時 `unsure`
   - `tests/smart-compact-forced-unsure.sh`：看不懂的框改用 `mode-stuck`；新增 copy mode 列 (強制流程直接照常送，不交給背景程序)
   - `tests/smart-compact-draft.sh`：`start-draft-hint-wait-more` 改成新的預期 (讀完整、清掉、`/compact`、打回)，新增超出框高度的各列 (見 Review Focus)
   - `tests/smart-compact-round.sh`：`nudge-draft-hint-more` 改成送出並打回；新增 nudge 的 copy mode、藏起來的 paste 列
   - `tests/smart-compact-planned.sh`：計畫流程遇到 copy mode 不送 `-X cancel`
2. **copy mode** (`fix`)：`__mux_inputbox_state` 在 `BOX_LEAVE_COPY_MODE=1` 而 `pane_in_mode` 不是 0 時送一次 `send-keys -X cancel`，成功就重新截畫面與讀游標，還在 mode 就是 `unsure`。強制流程的腳本設成全域，`__round_nudge` 設成 local，計畫流程與 `smart-compact` 指令不設
3. **超出框高度的草稿** (`fix`)，都在 `smart-compact-input-field.sh`：
   - `__mux_box_scan` 新增 `view` 模式：框在畫面上的列數、第一列、`↑`/`↓` 的數字、暫存提示、paste，接著各列
   - `__box_view`：一次截畫面加游標，填 `BV_*`
   - `__box_tall_scan`：在 box lock 底下，先確認框 0.3 秒內沒變，再照 `↑ N`、游標位置算出 Up 的次數移到第一列，每次往下 `顯示列數 - 1` 列，邊走邊收，最後移回原位。每一步都確認游標真的在算好的那一列、總列數沒變，不對就停下、之後不再移動 (還在路上的鍵會跟從畫面算出的次數疊在一起)。收到的列有 `[Pasted text …]` 就記下這時畫面的指紋，回 2
   - `__box_plan`：暫存提示 + `more=1` + 畫面上沒有 paste + tmux 時呼叫 `__box_tall_scan`，拿到完整的列就用 `__box_unwrap` 拼成原文，`BOX_PLAN=retype`、`BOX_DRAFT_TALL=1`
   - `__box_unchanged`：送鍵前比對框還是 plan 時的樣子。超出框高度時比對畫面上的列是不是完整列裡 `↑ N` 開始的那一段
   - `__box_clear_tall`：在 box lock 底下，Down 到最後一列 (次數 `↓ M + 框裡游標下面的列數`)、Ctrl+E，之後每次一個 Ctrl+U，每按一次就重讀，確認剩下的是草稿的前幾列 (最後一列可能剛被清成空的)。不對就停下，把清掉的原文打回去 (`__mux_put`，打不回去就 `__box_save`)
   - `__box_unwrap` 新增第二個參數 `seps`：印出每個斷點是換行、空白還是硬切，`__box_clear_tall` 用它決定每一列要按幾次 Ctrl+U、停下時清掉的是哪一段原文
   - 強制流程 `__forced_act` 與 nudge 送鍵前的比對改用 `__box_unchanged`
4. **e2e**：新增 `hint-retype-lines` (暫存位被占用、三行草稿，其中一行自動換行) 與 `hint-retype-tall` (暫存位被占用、草稿超出框高度)，最後由測試按 Enter 送出，比對 mock 收到的原文跟打的一字不差；新增 `forced-copy-mode`；`forced-unsure-box` 改用 clock-mode；保留量測情境 `probe-box-scroll`
5. **文件**：`docs/smart-compact.md` 照 AC 更新 (含實測結果與 box lock)，`smart-compact-input-field.sh` 的 copy mode 註解；spec D 〈框裡有草稿時先 Ctrl+S 暫存再 compact〉第 2 步被推翻的段落改寫並註明 spec E 推翻

## 決策

- Ruling: 移動游標 (掃描與清除) 都在每個 pane 一把的 box lock (`flock`，`<暫存目錄>/smart-compact-box-<cksum>.lock`) 底下做。掃描拿不到鎖就當成這次讀不出完整原文 (強制流程 `SMART_COMPACT_BOX_POLL_SEC` 後再看，nudge 下一圈)；清除則最多等 10 秒 (review M2 後改)，因為走到清除時流程已經寫好 `queued`，拿不到鎖就得放棄整次 `/compact`、直接切帳號，而拿著鎖的只會是同一個框的另一次掃描，幾秒內一定放開 — 同一個框可能同時被主 agent 與 subagent 的兩個強制流程 hook，或兩個在等的 gate 的 nudge 看到，兩邊同時按 Up/Down，各自算好的次數就不準而會移出框 — 錯了的代價是清除最多晚 10 秒開始；10 秒還拿不到時照舊放棄這次 `/compact`
- Ruling: 掃描在 `__box_plan` 裡做 (在拿 state lock 或登記板的 claim 之前)，掃完把游標移回原位 — `__box_plan` 的呼叫端原本就在拿鎖之前決定怎麼處理草稿，box lock 已經讓掃描不會互撞，移回原位讓掃描對使用者與之後的比對都像沒發生 — 錯了的代價是 claim 失敗的 nudge 也動過一次游標 (會移回原位)
- Ruling: 掃描前先確認框 0.3 秒內沒變，掃到 paste 時記下當時畫面的指紋 (`smart-compact-box-<cksum>.pasted`)，畫面沒變就不再掃 — 使用者正在打字時移動游標會讓字打到別的行；強制流程每 2 秒重看、nudge 每一圈都看，不記的話游標會一直跳 — 錯了的代價是使用者把藏起來的 paste 刪掉又把畫面恢復成一模一樣時要等畫面變了才重掃
- Ruling: 超出框高度時每按一次 Ctrl+U 就重讀一次框，而不是一次按 `2N-1` 次 — 使用者定下的規則是「Ctrl+U 只刪游標所在那一列、兩列要按三次」，一次一個鍵是同一套規則最細的做法，也就是 ticket 的「每清一行前後都重讀框」；而清到後面藏起來的行才捲進畫面，沒辦法先算好總次數 — 錯了的代價是 40 列的草稿要按約 80 次鍵、每次等重繪，大約幾秒
- Ruling: 每個 Ctrl+U 之後最多等 `SMART_COMPACT_BOX_REDRAW_SEC` (預設 3 秒) 讓框重繪 (review M4 後從 1 秒放寬) — e2e `probe-box-scroll` 在閒置的 2.1.346 量到一次 Ctrl+U 到框重繪是 3 到 6 毫秒 (20 次)，忙著輸出的 session 會慢一些；這個上限只在對不上時才用滿，而逾時的代價是放棄 `/compact`、新帳號全價重讀，比多等幾秒貴得多 — 錯了的代價是使用者真的動了框而畫面又沒變成別的樣子時 (例如 Ctrl+U 被吃掉) 要多等到 3 秒才停下
- Ruling: 使用者剛好在清除時打字，只靠畫面判斷：每個 Ctrl+U 之後重讀框，整個看得見的框 (每一列，不只游標那一列) 都要是草稿的前幾列、總列數對、下面沒有藏起來的列，游標在最後一列的行尾 (`BV_x` 至少是 2 加上那一列的寬度)，不符就停下走 `__box_tall_stop` (修正輪 2，使用者決定，取代修正輪 1 的 activity 檢查) — 不用 tmux 的 activity：`#{session_activity}` 是整個 session 的訊號、`#{client_activity}` 是整個 client 的，使用者在同一個 session 的別的 window 打字也會讓清除停下而放棄 `/compact`，而且它本來就只把窗口縮小幾毫秒 — 剩下的窗口：重讀框之後到 Ctrl+U 抵達之間 (幾十毫秒) 打的鍵，會落在 Ctrl+U 要清的那一列，跟那一列一起被刪掉，畫面看起來仍然符合預期，所以偵測不到，備份裡也沒有這個鍵 (備份是清除前讀到的原文)。使用者接著打的字會在下一次重讀時被發現而停下，所以損失最多是那一個窗口裡的鍵 (測試列 `start-draft-hint-tall-user-types-before-cu` 記錄這個行為)
- Ruling: 清除停下時一律先 `__box_save` 一份完整原文，再看框收不收得了字才打回：先退出 copy mode (copy mode 裡打的字都給 copy mode)，`__mux_inputbox_state` 是 `draft`、`empty` 或 `placeholder` 才打，其他 (`dialog`、`unsure`) 不打；打回之後框不是 `draft` 時 note 照「打不回去」寫 (review I1、I2) — 強制流程的 rc 1 會刪掉草稿檔，打回又可能被 copy mode 或對話框吃掉，備份是唯一不靠畫面的副本 — 錯了的代價是每次停下都多一個 0600 備份檔 (note 寫出路徑，不會自動刪)
- Ruling: 停下時只在游標位於框的最後一列時才按 Ctrl+E 再打回，否則只留備份 (修正輪 2) — 游標在別列時打回去的字會插進草稿中間，而移到最後一列要按 Down，次數不可靠時寧可不動 — 錯了的代價是使用者把游標移到別列時，清掉的部分要從備份手動貼回
- Ruling: 停下時先看畫面還是不是按鍵之前的樣子：是的話 (例如那個 Ctrl+U 被 copy mode 吃掉) 從按鍵前的狀態算清掉的原文，不是才把最後一鍵當成已生效 — 減少 review I1 說的「多一列」— 錯了的代價是畫面剛好在按鍵前的樣子而鍵其實晚到時少打回一列，但整份原文有備份
- Ruling: 每一列要按幾次 Ctrl+U 照 `__box_unwrap` 判斷的斷點決定：換行開頭的列 2 次 (清空、刪換行)，自動換行或硬切的續列 1 次 — 實測續列一次 Ctrl+U 就整列不見 — 錯了的代價是遇到 `__box_unwrap` 判斷錯的三種情況 (見它的註解) 時重讀對不上而停下，把清掉的打回去
- Ruling: 中途停下而畫面已經不是按鍵前的樣子時，把最後按的那個鍵當成已經生效來算清掉的原文 — 鍵沒生效時多打回一列 (重複)，鍵生效卻當成沒生效時會少一列 (弄丟)，寧可重複 — 錯了的代價是使用者剛好在打字的極少數情況下框裡有一列重複
- Ruling: 超出框高度的 retype 在草稿檔寫 `readable=0` — `readable` 在 `PostCompact` 的意思是「能在畫面上比對」，打回去的草稿仍然超出畫面，寫 1 的話 `PostCompact` 會交給背景程序等到 `SMART_COMPACT_RESTORE_GIVEUP_SEC` — 錯了的代價是這種草稿 compact 之後只確認框裡有草稿，不逐字比對 (它在 `/compact` 之後就已經由程式打回去)
- Ruling: copy mode 的退出放在 `__mux_inputbox_state`，由呼叫端設 `BOX_LEAVE_COPY_MODE=1` 開啟 (強制流程的腳本全域、`__round_nudge` local)，只送一次 `-X cancel`，退出後仍在 mode (例如疊了別的 mode) 就是 `unsure` — 所有看框的地方都先經過它；強制流程包括 `PostCompact` 之後的比對與「繼續」，spec 寫的是「強制流程看自己的輸入框」— 錯了的代價是強制流程在 compact 之後比對草稿時也會退出使用者的 copy mode
- Ruling: e2e `forced-unsure-box` 改用 tmux 的 clock-mode 讓框看不懂，最後用 `copy-mode -q` 退出 — copy mode 現在會自動退出，量到 clock-mode 的 `-X cancel` 退不出 — 錯了的代價是之後 tmux 讓 `-X cancel` 也能退出 clock-mode 時這個情境要換做法
- Ruling: 不改 `smart-compact-common.sh` 檢查舊版 lib 的那一行 — 新函式都在 `smart-compact-input-field.sh`，role 在同一個 task 裡比 hook 先裝它，`common-helpers.sh` 沒有新東西；那一行加檢查反而會讓部署空檔裡「新的 `smart-compact-common.sh` 配還沒換的 `smart-compact-input-field.sh`」時舊 hook 回報錯誤 — 錯了的代價是部署空檔內舊 hook 配新 lib 時，比對超出框高度的草稿對不上而退回直接切帳號 (只有那幾秒)
- Ruling: M3 維持每次退出 — 使用者裁決，平常不用 copy mode (用 full screen mode) — 若有人在等待期間要用 copy mode 會被踢出

## Review Focus

spec 暗示但原本的測試沒覆蓋、最可能出事的情況，每條一列測試：

| 情況 | 測試列 |
| --- | --- |
| 游標在框的中間 (上下都有藏起來的行) 時掃描與清除，Up/Down 次數剛好、沒有移出框 | `start-draft-hint-tall-middle` (`violations` 必須是空的) |
| 藏起來的 `[Pasted text …]` 在畫面外：一個鍵都不刪，游標回原位，畫面沒變時不再掃 | `start-draft-hint-tall-hidden-pasted`、`-rescan` |
| 清到一半使用者打字：停下、把清掉的原文打回去，字不少 | `start-draft-hint-tall-user-types` |
| 掃描到一半使用者移動了游標 (位置跟算好的不同)：停下、不清、不再移動，下一次重新讀 | `start-draft-hint-tall-cursor-moved` |
| box lock 被別人拿著：不移動游標，當成讀不出完整原文 | `start-draft-hint-tall-locked` |
| 清空時 Claude Code 顯示 placeholder：當成清空，不當成使用者打字 | `start-draft-hint-tall-placeholder` |
| copy mode 而框裡有暫存提示與超出框高度的草稿：退出、掃描、送出 | `start-draft-hint-tall-copy-mode` |
| nudge 遇到超出框高度的草稿：送出並打回，登記 `sent` | `nudge-draft-hint-more` |
| nudge 遇到藏起來的 paste：這一圈不送、不記 | `nudge-draft-hint-tall-hidden-pasted` |
| nudge 遇到 copy mode：退出再照常送 | `nudge-copy-mode` |
| 計畫流程遇到 copy mode：不送 `-X cancel` | `planned-copy-mode-not-left` |
| `-X cancel` 退不出 (clock-mode 之類)：照舊 `unsure` | `box-tmux-stuck-mode` |

## 修正輪 1 (review I1、I2、M2、M4，Codex P2)

每一項先補一列在修正前會失敗的測試 (修正前的程式配新測試，在 Docker 確認失敗)：

| 問題 | 修正 | 測試列 |
| --- | --- | --- |
| P2：`$(…)` 吃掉草稿結尾的換行 | `__box_unwrap` 的輸出後面接 `x` 再去掉 | `start-draft-hint-tall-trailing-newline` |
| I1：打回前沒確認 pane 收得了字 | `__box_tall_stop`：先存備份、退出 copy mode、框是 `draft`/`empty`/`placeholder` 才打回，打回後再看一次 | `start-draft-hint-tall-copy-mode-midway` (假框在 copy mode 時把鍵記進 `eaten`) |
| I2 (a)：停下時完整原文沒有副本 | 停下一律 `__box_save`，強制流程與 nudge 的 note 寫出路徑 | `start-draft-hint-tall-user-types-saved`、`nudge-draft-hint-tall-user-types` |
| I2 (b)(c)：Ctrl+U 之前剛打的字偵測不到 | 修正輪 1 曾改成每個 Ctrl+U 前比對 `#{session_activity}`，修正輪 2 由使用者否決並拿掉，改為只看畫面 (見下節) | `start-draft-hint-tall-user-types-before-cu` (現在記錄偵測不到的窗口) |
| M2：清除拿不到鎖就放棄 `/compact` | 清除最多等鎖 10 秒 | `start-draft-hint-tall-clear-waits-lock` |
| M4：每鍵只等 1 秒 | `SMART_COMPACT_BOX_REDRAW_SEC`，預設 3 秒 | (只放寬上限，沒有新行為可測) |

## 修正輪 2 (使用者否決 activity 檢查，改為只看畫面)

| 改動 | 測試列 |
| --- | --- |
| 拿掉 `__box_activity` 與 Ctrl+U 前的 activity 比對，fake tmux 與假框拿掉相關的查詢 | `start-draft-hint-tall-user-types-before-cu` 改成記錄剩下的窗口：鍵落在要清的那一列而被一起刪掉，清除照常完成 |
| 每個 Ctrl+U 之後的重讀：原本就比對整個看得見的框 (`__box_tall_is` 逐列比對、總列數、下面沒有藏起來的列)，補上游標必須在最後一列行尾 | `start-draft-hint-tall-user-edits-other-row` (守住行為的列：改了別列就停下)、`start-draft-hint-tall-cursor-left` (修正前會失敗) |
| 停下打回前，游標在最後一列才按 Ctrl+E 再打，否則只留備份 | `start-draft-hint-tall-cursor-left` |
