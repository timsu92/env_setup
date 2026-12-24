# F1：tmux 啟動器取代 screen 啟動器

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md (〈tmux 啟動器〉與 Testing Decisions)
**Ticket:** #131
**Base:** ff743e8
**實測報告:** docs/superpowers/spikes/2026-12-19-tmux-launcher.md

## Acceptance criteria

- [ ] 啟動器的分支邏輯有測試列 (fake tmux)：直接執行的每種情況、參數傳遞、session 名稱、標記與綁定的指令
- [ ] Docker 裡的真 tmux 測試：Ctrl+Z 回到外層 shell、`fg` 接回、只有啟動器開的 pane 會暫停 client，外層用載入 `00-zsh-core.zsh` 的 zsh、沒有它的 zsh、bash 三種驗證
- [ ] smart compact 的強制流程在 client 暫停期間照樣能送鍵 (e2e 或真 tmux 測試裡驗證)
- [ ] role 在 Docker 跑兩次，第二次 `changed=0`，舊的 `claude-screen` 與兩個舊片段被刪掉，新的在位
- [ ] `docs/smart-compact.md` 與 README 裡啟動方式的說明更新

## 做法

`files/claude-tmux` 沿用 `claude-screen` 的結構 (直接執行的條件、非互動子指令清單、PATH 上的路徑、最後 `exec` attach)，差別：

1. 直接執行的條件拿掉 `$STY`：在 screen 裡開時一樣包一層 tmux
2. 結尾是 `;` 的參數改成 `\;` 再交給 tmux，tmux 解析時還原成原本的參數
3. `tmux new-session -d -s <name> -P -F '#{pane_id}' -- env CLAUDE_CODE_NO_FLICKER=1 [CLAUDE_CODE_TMUX_TRUECOLOR=1] <claude 路徑> <參數>`，用預設 server，失敗就直接 `exec claude "$@"`
4. `tmux set -p -t <pane> @claude_launcher 1 \; bind -n C-z if -F '#{@claude_launcher}' suspend-client 'send-keys C-z'`
5. `exec tmux attach -t =<name>`

role：`meta/main.yml` 的 `screen` 換成 `tmux`。`tasks/launcher.yml` 部署 `claude-tmux`、`65-claude-tmux.zsh`、`97-claude-tmux-completion.zsh`，另一個 task 刪掉三個舊檔。

測試：
- `tests/claude-launcher.zsh` 改成 tmux 版，fake tmux 是測試檔裡的 stub (見決策)
- `tests/claude-screen-completion.zsh` 改名為 `tests/claude-tmux-completion.zsh`，內容換成 tmux 版
- 新增 `tests/roles/claude_code/claude-tmux-launcher.sh`：Docker 裡的真 tmux 測試，用 e2e 的 image 與 `lib.sh`，外層 terminal 用另一個 tmux server (`-L outer`) 模擬，不放進 `tests/run`

## 決策

- Ruling: 啟動器測試的 fake tmux 用測試檔裡自己的 stub，不擴充 `tests/fakes/tmux` — `tests/fakes/tmux` 是 hook 用的模型，它把 argv 用 `$*` 接成一行記錄，看不出參數的邊界，而參數原樣傳遞正是要測的。stub 放在 `$ISO/stub`，排在 `tests/fakes` 前面，隔離檢查照舊 — 錯了的代價：兩份 fake 要各自維護，hook 端的 fake 改了不會影響啟動器測試
- Ruling: 標記用 pane option (`set -p -t <pane_id>`)，pane id 由 `new-session -P -F '#{pane_id}'` 取得 — spec 說「在自己開的 pane 設標記」。用 pane option 而不是 session option，使用者在同一個 session 另開的 window 或 split 出來的 pane 沒有標記，Ctrl+Z 照常送進去 (實測 `#{@claude_launcher}` 在別的 session 是空的) — 錯了的代價：如果使用者希望同一個 session 的其他 pane 也能暫停 client，要改成 session option
- Ruling: 標記與綁定在 `new-session -d` 之後、attach 之前用同一次 tmux 呼叫設定 — attach 之前使用者按不到任何鍵，所以沒有「已經看得到 Claude Code 但 Ctrl+Z 還沒綁好」的空窗。保留 `new-session` 失敗時直接執行 claude 的退路 — 錯了的代價：多一次 tmux 呼叫 (幾毫秒)
- Ruling: attach 用 `-t =<name>` (完全相符) — `-t <name>` 在找不到時會當成前綴比對，名字是 `claude-<pid>-<秒>` 時不太可能撞到，但完全相符沒有代價 — 錯了的代價：無
- Ruling: 不加 `-c "$PWD"` — 實測 (Docker，tmux 3.4) 預設 server 已經由別的目錄啟動時，`new-session -d` 開的 pane 仍在呼叫者的目錄 — 錯了的代價：Claude Code 開在錯的專案目錄，真 tmux 測試有一列檢查
- Ruling: 參數裡結尾的 `;` 照實測報告的做法改成 `\;`，原本就以 `\;` 結尾的參數也一樣處理 (tmux 只把結尾 `\;` 的反斜線拿掉一個，所以 `x\;` 變成 `x\\;` 再還原成 `x\;`) — 錯了的代價：某種參數到 claude 時跟使用者打的不一樣，fake 測試只能看 argv，所以真 tmux 測試另外檢查 claude 實際收到的參數
- Ruling: `00-zsh-core.zsh` 的 zsh 外層測試不另外測 `fg 1`、`fg -` 這類寫法的成敗，只測 `fg`、`fg %1` — 實測報告已經用對照組證明各寫法的成敗是 shell 本身的規則、跟啟動器無關，這張票要驗證的是 Ctrl+Z 與接回 — 錯了的代價：自訂 `fg` 與啟動器某種互動沒被測到
- **待決 (NEEDS_CONTEXT)**：24-bit 顏色的 RGB 設定放在 tmux.conf 做不到「只在外層支援時生效」。實測 (Docker，同一個 server 接兩個 client，一個有 `COLORTERM=truecolor`、一個沒有)：tmux 3.4 (Ubuntu 24.04) 與 3.5a (Debian 13) 兩個 client 的 `client_termfeatures` 都沒有 `RGB`，tmux 不看 client 的 `COLORTERM`，而 `terminal-features` 只能依外層的 `TERM` 比對 (支援與不支援的 terminal 常常都是 `xterm-256color`)，tmux.conf 只在 server 啟動時讀一次，讀不到之後每個 client 的環境。tmux 3.6 (Ubuntu 26.04) 自己會依 client 的 `COLORTERM` 加上 `RGB`。唯一能逐個 client 決定的是 client 端的 `tmux -T RGB` (3.2 起有)，實測只有帶 `-T RGB` 的那個 client 有 `RGB`。暫時做法：啟動器在 `COLORTERM` 是 `truecolor`/`24bit` 時 `exec tmux -T RGB attach`，tmux.conf 不動，放在獨立的 commit，等 controller 決定

## Review Focus

spec 暗示、但容易漏測的情況，每條都有對應的測試列：

| 情況 | 測試列 |
|---|---|
| 使用者自己的 tmux session (預設 server 上、啟動器開之前就在) 裡 Ctrl+Z 照常停住前景程式，不暫停 client | 真 tmux：`own session: Ctrl+Z stops the job, client keeps running` |
| 啟動器開的 session 裡另開的 window，Ctrl+Z 照常 | 真 tmux：`second window of the claude session: Ctrl+Z stops the job` |
| 同時開兩個啟動器 session，綁定不累積，兩個都能暫停 | 真 tmux：`two launcher sessions: one root C-z binding, both suspend` |
| 預設 server 已經由別的目錄啟動時，Claude Code 開在呼叫者的目錄 | 真 tmux：`claude runs in the caller's directory on an existing server` |
| detach 之後 `tmux ls` 看得到、`tmux attach -t` 接回，接回後 Ctrl+Z 一樣暫停那個 client | 真 tmux：`detach, tmux ls, attach -t` |
| Claude Code 結束後 session 消失、外層 shell 回來 | 真 tmux：`/exit: session gone, outer shell back` |
| 參數原樣到達 claude (真的 tmux 解析，不是 fake) | 真 tmux：`arguments reach claude unchanged` (用假 claude 印 argv) |
| client 暫停期間強制流程照樣送鍵、compact、切帳號、輸入框草稿放回 | 真 tmux：`forced flow while suspended` 五列 |
| 在 screen 裡 (`STY`) 一樣包 tmux | fake：`inside screen: still wrapped in tmux` |
| `~/.zshenv` 的怪選項不影響參數與 `;` 的處理 | fake：`ksh_arrays/sh_word_split/no_glob from ~/.zshenv` |
| attach 在啟動器自己的 process 裡 (`exec`)，外層 shell 只看到一個 job | fake：`tmux attach runs in the launcher's own process (exec)` |
| 舊版機器重跑 playbook 後舊檔被刪 | role 測試：先放三個舊檔再跑兩次 |
