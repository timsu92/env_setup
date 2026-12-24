# tmux 啟動器 spike：用 (B)，每個 session 開一個自己的 tmux server

環境：Docker image `tmux-launcher-spike:2.1.351` (以 `smart-compact-e2e:2.1.351` 為底，只多裝 zsh)，Claude Code 2.1.351、tmux 3.4、`--network none`、假的 Messages API (repo 的 `mock.py`)。外層 terminal 用另一個 tmux server (`-L outer`，pane 裡 `env -u TMUX -u TMUX_PANE` 再開 shell) 模擬，測 24-bit 顏色時改用 `script` 當 terminal，因為外層 tmux 會回答 terminal 查詢，結果不準。本機沒有執行 claude、hooks 或 tests。

啟動器草稿：`/tmp/claude-1000/s/601234057246/scratchpad/claude-tmux`
測試腳本與原始輸出：`/tmp/claude-1000/s/601234057246/scratchpad/tmuxspike/` (`fgtest.sh`、`sc.sh`、`out-fg-final.txt`、`out-suspended-final.txt` 等)

## 總表

| # | 問題 | 結論 |
|---|---|---|
| 1 | tmux → Claude Code 直接跑，按 Ctrl+Z | Claude Code 印出 `Claude Code is suspended. Run fg to bring it back`、離開 raw mode，但程序沒有停 (STAT `Ssl+`)，因為它是 orphaned process group，kernel 丟掉 SIGTSTP。畫面卡在 tty 回顯狀態，外層 terminal 仍 attach 在 tmux。只有從別處 `kill -CONT <pid>` 才恢復，草稿還在 |
| 2 | (A) tmux → 互動 shell → Claude Code | 可以停在 tmux 裡的 shell，`fg` 正常接回、草稿完好。外層 terminal 一直 attach 在 tmux，回不到外層 shell。用 `zsh -ic 'claude; …'` 包的話，Ctrl+Z 會讓 `-c` 腳本跑完退出，Claude Code 跟著被殺 |
| 3 | (B) Ctrl+Z 暫停 tmux client | 可行。每個 session 用自己的 server (`tmux -L claude-…`)，在裡面 `bind -n C-z if -F '#{==:#{pane_id},%0}' suspend-client 'send-keys C-z'`。外層 zsh/bash 看到的 job 是 `claude-tmux`，`fg` 接回，Claude Code 一直在跑。使用者自己的 tmux session 與同 server 其他 pane 裡 Ctrl+Z 照常。smart compact 的 forced flow 在 client 暫停期間完整跑完 (compact、切帳號、草稿放回)，5 列全 PASS |
| 3b | 使用者自訂 fg/bg 與各 shell | 三種外層 shell 都能用 Ctrl+Z 暫停再接回。`fg` 各寫法的成敗跟拿 `sleep` 當 job 的對照組完全一致，失敗的都是 shell 本身的 job 寫法規則，不是啟動器造成的 (見下方逐題 3b) |
| 4 | 沒有 tmux | `exec claude "$@"` 直接跑，已驗證 |
| 5 | 其他差異 | 要處理的新問題：環境變數 (共用 server 會拿到 server 的環境，所以改用獨立 server)、tmux 不清 socket 檔、Claude Code 在 tmux 裡自己降成 256 色、`escape-time` 500 ms。Claude Code 結束後 session 與 server 一起結束，外層 shell 回來並印 `[exited]` |
| 6 | 草稿 | `/tmp/claude-1000/s/601234057246/scratchpad/claude-tmux` |

**建議 (B)**：使用者偏好 (B)，而 (B) 的每項要求都測過可行。(A) 回不到外層 shell，所以不符合原本 screen 的使用習慣。(B) 的關鍵是「每個 session 一個 tmux server」，理由見逐題 3 的方案比較。

## 逐題證據

### 1. Claude Code 直接當 pane 程序時，Ctrl+Z 會卡住而不是暫停

`tmux new-session -s t1 claude`，輸入 `hello draft` 後按 Ctrl+Z：

```
Claude Code is suspended. Run `fg` to bring it back · ctrl+_ to undo typing
```

ps 樹 (claude 沒有變成 `T`)：

```
    PID    PPID    PGID   TPGID STAT TT       COMMAND
    136     111     136     136 S+   pts/0         \_ tmux: c      \_ tmux new-session -s t1 claude
    138       1     138      -1 Ss   ?        tmux: server    tmux new-session -s t1 claude
    139     138     139     139 Ssl+ pts/1     \_ claude       \_ claude
```

`ps -o wchan` 是 `ep_poll`。之後打字 `x` 和 Enter，由 tty 本身回顯在畫面上 (cooked mode)，Claude Code 沒反應。claude 是 pts/1 的 session leader，父程序 tmux server 不在同一個 session，所以它的 process group 是 orphaned，POSIX 規定這種 group 收到預設動作的 SIGTSTP 會被丟掉。Claude Code 已經先把 terminal 還原成 cooked mode 才送 SIGTSTP，結果就停在「自稱已暫停、實際沒停」的狀態。

恢復：從別的 shell `kill -CONT 139` 後畫面重繪，草稿變成 `hello draftx` 加一個換行 (暫停期間打的字被當成輸入)。外層 terminal 從頭到尾都 attach 在 tmux，不會回到外層 shell。

### 2. (A) 停在 tmux 裡的 shell，外層 terminal 回不去

**A1 (`tmux new-session zsh`，再在裡面打 `claude`)**：

```
inner-zsh% claude
Claude Code is suspended. Run `fg` to bring it back · ctrl+_ to undo typing
zsh: suspended  claude
inner-zsh%
[a1] 0:claude*
```

claude 的 STAT 是 `Tl`，在 tmux 裡打 `fg` 接回，草稿 `draft A1` 完好。但這是 tmux 裡的 shell，外層 terminal 仍顯示 tmux 畫面與狀態列，想回外層 shell 要另外 detach。另外 Claude Code 結束後 tmux 裡的 shell 還在，session 不會自己結束，除非啟動器送進 `claude …; exit` 這類指令。

**A2 (`zsh -ic claude`)**：zsh 對最後一個指令直接 exec，所以 pane 程序還是 claude，等於第 1 題。

**A2' (`zsh -ic 'claude; echo …'`)**：Ctrl+Z 後 zsh 繼續跑完 `-c` 腳本並退出，被停住的 claude 收到 SIGHUP 死掉，外層顯示 `[exited]`，對話被中斷。這種包法不能用。

### 3. (B) 可行：每個 session 一個 server，在裡面綁 Ctrl+Z

**三種做法的比較** (都實測過)：

| 做法 | Ctrl+Z 行為 | 問題 |
|---|---|---|
| 共用 default server，`set-option -t <session> key-table claude-launcher` 加 `bind -T claude-launcher C-z suspend-client` | 暫停與 `fg` 正常，prefix 鍵 (`C-b y`) 也還能用 | 這個 session 裡使用者的 root table 綁定 (`bind -n M-u …`) 全部失效，因為 tmux 找不到鍵時回退的是 session 的 key-table，不是 root。滑鼠綁定也在 root table。另外有下面的環境變數問題 |
| 共用 default server，`bind -n C-z if -F '#{@claude_launcher}' suspend-client 'send-keys C-z'` | claude session 暫停正常，使用者的 `mine` session 裡 `sleep 100` 照常被 Ctrl+Z 停住 | 會永久改掉使用者 server 的 root `C-z` 綁定。也有環境變數問題 |
| **每個 session 一個 server** (`tmux -L claude-<ppid>-<time>`)，在裡面 `bind -n C-z if -F '#{==:#{pane_id},%0}' suspend-client 'send-keys C-z'` | 暫停與 `fg` 正常，同 server 另開的 window 與使用者自己的 session 裡 Ctrl+Z 照常 | `tmux ls` 看不到這些 session，detach 後要 `tmux -L <name> attach`。tmux 結束時不刪 socket 檔 (草稿啟動時清掉) |

**環境變數問題** (共用 server 的兩種做法都有)：tmux 新 session 的環境是 server 的 global environment 加上 `update-environment` 列的少數變數，不是呼叫者 shell 的環境。測試中 default server 由別的 shell 先啟動，新 session 裡的 claude 就沒有 `ANTHROPIC_BASE_URL`，畫面顯示 `Not logged in · run /login`。實際使用時 PATH、venv、`CLAUDE_CONFIG_DIR`、cswap 相關變數都會這樣錯。獨立 server 由啟動器的 `new-session` 啟動，server 環境就是呼叫者的環境，實測 claude 的環境：

```
ANTHROPIC_BASE_URL=http://127.0.0.1:8765
TERM=tmux-256color
TERM_PROGRAM=tmux
TMUX=/tmp/tmux-1000/claude-1263-1797699754,1276,0
TMUX_PANE=%0
CLAUDE_CODE_NO_FLICKER=1
```

**草稿啟動器的 Ctrl+Z 與 `fg`** (外層 zsh)：

```
zsh: suspended  claude-tmux
outer-zsh%
   1270    1263    1270    1263 T    pts/1  \_ tmux: c   \_ /usr/bin/tmux -L claude-1263-1797699754 attach -t claude-1263-1797699754
   1276       1    1276      -1 Ss   ?      tmux: server /usr/bin/tmux -L claude-1263-1797699754 new-session -d ... -- env CLAUDE_CODE_NO_FLICKER=1 /home/tim/.local/bin/claude
   1277    1276    1277    1277 Ssl+ pts/2  \_ claude    \_ /home/tim/.local/bin/claude
```

只有 tmux client 停 (`T`)，claude 照跑。暫停期間用 hook 的方式 (`tmux -S <TMUX 的 socket> send-keys -t %0`) 送字，`capture-pane` 看到 `❯ draft launcher +hook`，`fg` 之後外層畫面也是這行。`jobs` 只有一筆 `[1] + suspended claude-tmux`，沒有多出來的 job，所以「腳本最後 exec」的理由跟 screen 版一樣成立。

**只影響這個 session**：
- 同一個 claude server 另開 window (`C-b c`)，裡面 `sleep 100` 按 Ctrl+Z：`[1]+ Stopped sleep 100`，client 沒被暫停
- 使用者自己在 default server 的 `mine` session，`sleep 100` 按 Ctrl+Z：`zsh: suspended sleep 100`

**smart compact 實際流程** (`sc.sh`，照 e2e 的 `s_forced_draft`，只把啟動方式換成外層 zsh 打 `claude` → alias → `claude-tmux`)：
- 不暫停：5 列全 PASS (compact 一次、切帳號一次、草稿放回、草稿沒被送出、restore log 正確)
- 打完草稿後立刻 Ctrl+Z，整個 compact 與切帳號都在 client 暫停期間發生，restore 結束後外層還是 `zsh: suspended claude-tmux`，再 `fg`：5 列全 PASS，畫面 `❯ my draft text`。用最終版草稿重跑一次也全 PASS (`out-suspended-final.txt`)

SessionStart 顯示 `smart-compact: tmux mode`，因為 `__mux_backend` 用 `TMUX` 的 socket 路徑呼叫 `tmux -S`，pane pid 就是 claude，兩種結構都認得。

### 3b. 使用者自訂 fg/bg：三種外層 shell 都能接回，失敗的只有 shell 本身不支援的 job 寫法

外層 shell：**zsh-user** (source repo 的 `00-zsh-core.zsh`，`type fg` 顯示 `fg is a shell function from …/00-zsh-core.zsh`)、**zsh-plain** (沒有這個定義，`fg is a shell builtin`)、**bash**。每種都在同一個 session 連續做多次 Ctrl+Z 與各種 `fg`，判定標準是外層畫面回到 `❯ draft-<shell>`、client 不是 `T`。每次 Ctrl+Z 都 PASS (外層 shell 回來、client `T`、claude `Ssl+`)。

| fg 寫法 | zsh-user | zsh-plain | bash |
|---|---|---|---|
| `fg` | PASS | PASS | PASS |
| `fg 1` | PASS | 失敗：`fg: job not found: 1` | PASS |
| `fg %1` | PASS | PASS | PASS |
| `fg -` (claude 是前一個 job，`sleep 1000` 是目前 job) | PASS | 失敗：`fg: job not found: -` | PASS |
| `fg %-` (同上) | 接回的是 `sleep 1000` | PASS | PASS |
| `fg -` (只剩 claude 一個 job) | 失敗：`fg:fg:2: %-: no such job` | 失敗：`fg: job not found: -` | PASS |
| `fg %-` (只剩 claude) | PASS | PASS | PASS |

**對照組** (`fgbase.sh`，不用啟動器，拿 `sleep 1001`/`sleep 1002` 當 job)：每一格的結果都跟上表相同，所以這些失敗是 shell 的 job 寫法規則：
- zsh 內建 `fg` 不接受 `1` 和 `-`，要寫 `%1`、`%-`，這正是使用者包一層 fg 的原因
- 使用者的 `fg` 把參數改成 `builtin fg %"$@"`，所以 `fg %-` 變成 `%%-`，也就是目前 job，不是前一個
- zsh 只有一個 job 時沒有「前一個 job」，`%-` 找不到，bash 則讓 `%-` 也指向唯一的 job

失敗之後再用正確的寫法 (例如 `fg %1`) 都能接回，啟動器狀態沒有受影響。最終版草稿重跑結果相同 (`out-fg-final.txt`：bash 15 PASS，兩種 zsh 各 13 PASS，失敗的 5 格就是上表標失敗的格子)。

### 4. 沒有 tmux 時直接跑 claude

PATH 只放假 claude 與一個不含 tmux 的 `/usr/bin` 副本：

```
FAKE comm=claude TMUX= TERM=... NOFLICKER=unset
ARG1=<hello>
```

`whence -p tmux` 是空的，草稿直接 `exec claude "$@"`。

### 5. 其他差異：環境、socket 檔、顏色、Esc 延遲要處理，其餘照搬

| 項目 | screen 版做法 | tmux 版 (草稿) | 證據 |
|---|---|---|---|
| 已在 multiplexer 裡 | `$TMUX` 或 `$STY` 就直接跑 | 只看 `$TMUX`。`$STY` (在 screen 裡) 時會在 screen 裡再開 tmux，hook 會選 tmux (`__mux_backend` 兩者都有時取最近的祖先)。如果要讓 screen 裡直接跑 claude，加回 `-n $STY` 即可，**這點要使用者決定** | 程式碼閱讀 |
| VS Code terminal | `TERM_PROGRAM=vscode` 直接跑 | 照搬，tmux 會把 `TERM_PROGRAM` 換成 `tmux`。screen 4 的 24-bit 色問題不適用 | `TERM_PROGRAM=vscode claude hi` → 假 claude 印 `TMUX=` (沒包) |
| 不是 tty | 直接跑 | 照搬 | `echo \| claude hi`、`claude hi \| cat` 都沒包 |
| 非互動子指令 | 清單直接跑 | 照搬 | `claude -p hi` 沒包 |
| process 名稱 | 用 PATH 上的路徑 | 照搬。tmux 只有一個參數時會經過 `sh -c`，所以命令前面放 `env CLAUDE_CODE_NO_FLICKER=1`，讓參數至少兩個，tmux 直接 execvp | `/proc/<pid>/comm` = `claude`，window 名稱 `claude` |
| 參數傳遞 | screen 直接帶 | tmux 會把**結尾是 `;` 的參數**當成命令分隔，草稿把結尾的 `;` 改成 `\;` | `'a b' 'ends;' ';' 'x\;' '#{session_name}' '$HOME' '~' '{' '-c' ''` 十個參數原樣到達 |
| session 命名 | `claude-$PPID-<time>` | 同一個名字同時當 socket 名 (`-L`) 與 session 名 | |
| `CLAUDE_CODE_NO_FLICKER=1` | 一律設 | 照搬，理由相同 (tmux 也接管了 terminal 的 scrollback，copy mode 會吞掉 hook 送的鍵) | claude 環境有這個變數 |
| 24-bit 顏色 | screen < 5 時拿掉 `COLORTERM` | Claude Code 在 tmux 裡就算有 `COLORTERM=truecolor` 也只用 256 色 (`38;5` 14 處、`38;2` 0 處)，要設 `CLAUDE_CODE_TMUX_TRUECOLOR=1` 才用 24-bit。tmux 3.4 也不會因為 `COLORTERM` 就認定外層 terminal 支援 RGB (`script` 當 terminal 時 features 沒有 `RGB`)。草稿在 `COLORTERM` 是 `truecolor`/`24bit` 時兩個都設：claude 的環境加 `CLAUDE_CODE_TMUX_TRUECOLOR=1`，server 加 `terminal-features ",$TERM:RGB"` | 有 `COLORTERM`：features 含 `RGB`，pane 與 terminal 收到的都是 `38;2` (14/18 處)。沒有：全是 `38;5`。對照：不經 tmux 的 claude 有 `COLORTERM` 時就是 `38;2` |
| `default-terminal`/`TERM` | screen-256color | tmux 3.4 預設 `tmux-256color`，容器內 terminfo 有，claude 正常。沒動 | claude 環境 `TERM=tmux-256color` |
| `escape-time` | 無 | tmux 3.4 預設 500 ms，Esc 關掉 slash 選單要 559-568 ms。草稿只在目前值大於 10 時改成 10，使用者自己設的更小值不動 | 10 ms 時 66-69 ms (剩下的是 Claude Code 自己的時間) |
| focus events | 無 | tmux 預設關，Claude Code 會在畫面上提示 `tmux focus-events off · add 'set -g focus-events on'`。草稿在自己的 server 打開，提示消失 | `focus hint on screen: 0` |
| 滑鼠 | 無 | Claude Code 2.1.351 (含 `NO_FLICKER`) 沒有開滑鼠回報 (`mouse_any_flag=0`)，tmux `mouse` 保持預設 off，行為跟 screen 版相同。沒動 | `display -p '#{mouse_any_flag}'` |
| 結束時 | screen session 跟著結束 | pane 結束 → session 結束 → server 結束，client 印 `[exited]`，外層 shell 回來 | `/exit` 後外層 `[exited]` 加 prompt |
| 殘留 | 無 | tmux server 結束時**不刪 socket 檔**，每次使用留下一個 `/tmp/tmux-$UID/claude-*`。草稿啟動時對每個 `claude-*` socket 跑 `list-sessions`，連不上就刪 | 放一個假的死 socket，下次啟動後只剩活的那個 |
| detach/關掉 terminal | `<esc> d`、`screen -r` | `C-b d` (或使用者的 prefix) 顯示 `[detached (from session claude-…)]`，`tmux -L <name> attach` 接回。外層 terminal 整個關掉時 server 與 claude 都還活著 | 實測 |
| 使用者的 `~/.tmux.conf` | 不適用 | 獨立 server 一樣會讀，所以 prefix、狀態列照使用者設定。草稿設的四項 (C-z、escape-time、focus-events、RGB) 在讀完設定後才設，只影響這個 server | |

## 草稿重點

`/tmp/claude-1000/s/601234057246/scratchpad/claude-tmux`，結構跟 `claude-screen` 一樣，差別：
- 跳過條件拿掉 `$STY` (見上表，要使用者決定)
- 啟動前清掉死掉的 `claude-*` socket
- 結尾 `;` 的參數改成 `\;`
- `tmux -L "$name" new-session -d -s "$name" -- env CLAUDE_CODE_NO_FLICKER=1 [CLAUDE_CODE_TMUX_TRUECOLOR=1] "$claude_bin" …`，失敗就 `exec claude "$@"`
- 在這個 server 設 `bind -n C-z if -F '#{==:#{pane_id},%0}' suspend-client 'send-keys C-z'`、escape-time 上限 10、`focus-events on`，有 truecolor 時加 `terminal-features ",$TERM:RGB"`
- `exec tmux -L "$name" attach -t "$name"`

三種外層 shell (zsh-user、zsh-plain、bash) 都用這份草稿測過 Ctrl+Z/`fg`，smart compact 的 forced flow (含暫停期間) 也用這份跑過。

## 還沒驗證、要留意的地方

- 真的 terminal (Windows Terminal、VS Code 以外的 xterm 類) 上的 24-bit 顏色只用 `script` 模擬過，`terminal-features ",$TERM:RGB"` 是照 `COLORTERM` 推定外層支援
- tmux 3.2 (Ubuntu 22.04) 與 3.3 (Debian 12) 沒測。用到的 `suspend-client`、`if -F`、`#{e|>:…}`、`terminal-features` 都是 3.2 以前就有的功能，但沒有實跑
- detach 後重新 attach 的使用方式 (要 `-L <name>`) 跟 screen 版的 `screen -r` 不同，如果使用者常 detach，可能要另外提供列出/接回的指令
