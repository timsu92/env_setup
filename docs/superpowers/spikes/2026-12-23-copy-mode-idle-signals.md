# Spike：tmux 的 copy mode 裡，哪些 format 會隨使用者的操作改變

- **目的**：#147。強制流程改成等使用者在 copy mode 裡閒置 120 秒才退出，要先知道 tmux 回報的哪些值會在使用者捲動、移動游標、框選時改變，又有哪些值會在使用者沒動時自己改變 (那些不能拿來判斷使用者還在)
- **環境**：image `smart-compact-e2e:2.1.353` (Ubuntu 24.04 的 tmux 3.4、Claude Code 2.1.353)，Docker、`--network none`，worktree 唯讀掛載，tmux 100x30，伺服器載入 tmux role 的 `tmux.conf` (`mouse on`)
- **probe**：`/tmp/claude-1000/s/601234057246/scratchpad/f12/spike.sh` (鍵盤、輸出、退不出的 mode)、`spike2.sh` (滑鼠)、`spike3.sh` (不設 `CLAUDE_CODE_NO_FLICKER` 的 Claude Code)，同目錄。滑鼠是用 `script` 開一個真的 tmux client，把 SGR 滑鼠序列 (`\e[<64;x;yM` 滾輪往上、`\e[<0;…M` 按下、`\e[<32;…M` 拖曳、`\e[<0;…m` 放開、`\e[<35;…M` 沒按鍵的移動) 寫進這個 client 的終端機輸入，tmux 會照 `WheelUpPane`、`MouseDrag1Pane` 這些預設綁定處理
- **每一步讀的值**：`#{pane_in_mode} #{pane_mode} #{alternate_on} #{mouse_any_flag} #{scroll_position} #{history_size} #{copy_cursor_x} #{copy_cursor_y} #{selection_present} #{selection_active} #{selection_start_x} #{selection_start_y} #{selection_end_x} #{selection_end_y} #{search_present}`

## 結論：捲動位置、copy mode 游標與框選範圍只在使用者操作時改變

| 操作 | 改變的值 |
|---|---|
| 移動游標 (`cursor-up`、`cursor-left`、`halfpage-up`、`history-top`) | `copy_cursor_x`、`copy_cursor_y` |
| 開始框選、框選中移動游標、取消框選 | `selection_present` 在 0 與 1 之間切換，框選中 `selection_end_x`/`selection_end_y` 跟著游標走，`selection_start_*` 固定在起點 |
| 捲動 (`scroll-up`、`scroll-down`，滾輪送的也是這兩個) | pane 有捲回去的歷史時 `scroll_position` 改變 (一般 shell 滾兩格從 0 變 5)。Claude Code 在 alternate screen 裡沒有歷史 (`history_size` 0)，`scroll_position` 一直是 0，捲動什麼都不改變 |
| 沒有任何操作，而 pane 裡的程式持續輸出 | 只有 `history_size` 變大 (一般 shell 每秒多 2 行)。`scroll_position`、游標、框選都不變，因為 copy mode 看的是進入時的畫面。Claude Code 跑著工具、畫面一直更新的 8 秒裡，上面列的值全部不變 |

所以閒置偵測用 `pane_mode`、`scroll_position`、`copy_cursor_x`、`copy_cursor_y`、`selection_present`、`selection_start_x`、`selection_start_y`、`selection_end_x`、`selection_end_y` 這組值，任何一個變了就算使用者還在。`history_size` 不能放進去，因為程式自己輸出時它也會變，使用者沒動也會一直被當成還在。

這組值抓不到的操作：在 alternate screen (Claude Code) 裡的捲動不改變任何值，但這時捲動本來就沒有畫面可以捲，使用者看不到任何變化；只在框選起點按一下又放開之類完全不改變游標與範圍的操作也抓不到。

## 滑鼠：Claude Code 2.1.353 自己接走滑鼠，tmux 不會因為滑鼠進入 copy mode

Claude Code 2.1.353 (設不設 `CLAUDE_CODE_NO_FLICKER=1` 都一樣) 在 alternate screen 裡開了滑鼠回報 (`mouse_any_flag=1`)。tmux 3.4 的預設綁定 `WheelUpPane`、`MouseDrag1Pane` 是「pane 在 mode 裡或程式開了滑鼠回報時把滑鼠事件交給程式，否則進入 copy mode」，所以滾輪與拖曳都送給 Claude Code，pane 一直不在 copy mode (`pane_in_mode` 0)，畫面最下方出現 Claude Code 自己的 `copied 34 chars to tmux buffer`。在 Claude Code 的 pane 裡，copy mode 只會由鍵盤進入 (`prefix [` 這類綁定)。

沒開滑鼠回報的 pane (一般 shell) 對照：

- **滾輪往上**：第一次進入 copy mode (游標落在滑鼠的位置)，第二次 `scroll_position` 從 0 變 5、游標跟著移
- **滾輪往下捲回最底下**：copy mode 自己結束 (滾輪進入的 copy mode 帶 `-e`)
- **按住左鍵拖曳**：進入 copy mode 並開始框選，`selection_present` 1，`selection_end_*` 與游標跟著滑鼠走
- **放開左鍵**：預設綁定複製並離開 copy mode
- **沒按鍵的移動**：什麼都不變 (tmux 收不到，spec 修訂也寫明不算)

所以滑鼠能進入 copy mode 時，它的捲動與框選一樣改變上面那組值，不需要另外偵測。

## 退不出的 mode：`-X cancel` 失敗或底下還有別的 mode

- **clock-mode**：`send-keys -X cancel` 回 1 (`not in a mode`)，pane 仍在 `clock-mode`，跟 #128 實測的一樣
- **copy mode 上面疊 `choose-tree`**：`pane_in_mode` 是 3、`pane_mode` 是 `tree-mode`。這時 copy mode 游標的值讀不到 (空字串)，使用者在選單裡移動也不改變這組值

閒置偵測不分是哪一種 mode，同一組值滿閒置時間沒變就送一次 cancel，送完還在 mode 裡就照舊是看不懂的框。

## 補充 (#147 修正第 3 輪)：使用者沒動時，這組值在輸出持續湧入時也不變

等待有盡頭的論證靠的是「使用者沒動，這組值就不變，所以閒置時間到了一定會退出」。上面的對照只測了捲動位置與游標，這裡補上框選，以及歷史滿了、最舊的行被丟掉的情況 (probe `/tmp/claude-1000/s/601234057246/scratchpad/f12/spike4.sh`、`spike5.sh`，同一個 image)：

- **有框選、程式每 0.2 秒輸出一行，持續 10 秒**：捲動位置、copy mode 游標、框選的有無與起點終點都不變，只有歷史行數從 278 增加到 322
- **`history-limit` 設成 50，歷史已滿、每秒都有最舊的行被丟掉，持續 9 秒**：這組值同樣不變，歷史行數停在 47、48

所以使用者沒動時，不論 pane 有沒有輸出、歷史滿了沒有，這組值都不會變，閒置時間從最後一次操作算起一定會到。
