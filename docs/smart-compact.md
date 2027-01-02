# smart compact 的設計

## 先在舊帳號 compact 再切帳號，可以省下重讀整段 context 的用量

帳號是整台機器共用的，所以一個 session 切帳號，同一台機器上所有 session 都跟著換。切過去之後新帳號沒有 prompt cache，下一次請求要全價重讀整段 context。smart compact 的做法是先讓 session 在舊帳號上 compact (cache 還熱，便宜)，compact 完才切帳號，再自動送「繼續」讓 agent 依摘要接著做。

一個 session 從進入準備階段到回到待命的過程叫做**流程**，流程有兩種：

- **計畫切換**：依預算 (目前帳號還能做幾個單位，單位是做完並驗證過的一小步) 預先安排。等 agent 做完手上的單位自己停下，使用者離開約 60 秒後才送 `/compact`，使用者可以中途暫停 (`/smart-compact-pause`，或在 agent 停下之後說話)、接手或取消
- **強制切換**：帳號用量已經到 gate 的門檻 (5 小時窗口 95%、7 天窗口 98%)，而且有別的帳號可以切。agent 在下一個 tool 事件就被要求停下，使用者不能取消

兩種流程共用後半段 (compact、挑帳號、等帳號可用、送「繼續」)。帳號全部用完又沒有帳號可切時，同一支 hook 也負責暫停 agent，直到有帳號可用，這叫 **gate**。

一個 session 的流程只顧得到自己。因為帳號是整台機器共用的，以前某個 session 為了自己的流程 compact 完就切帳號，同一台機器上其他還帶著大 context 的 session 來不及先在舊帳號 compact，下一次請求就要在新帳號全價重讀，等於白白浪費了先 compact 的機會。spec C 把整台機器的一次切帳號叫做**一輪**，從某個 session 真的要切帳號開始，到切完或不再需要切為止。一輪期間有一份機器層級的**登記板**，只要還有需要 compact 的 session 沒完成，誰都不能切，也就是讓這台機器上的 session 都先 compact，最後只切一次。

smart compact 靠打字進 Claude Code 的輸入框來 compact，所以常常要處理使用者打在框裡、還沒送出的內容，這份文件叫它**輸入框草稿**。使用者用 Ctrl+S 存進 Claude Code 暫存位 (一次只放一份，畫面上顯示 `draft stashed`) 的內容叫**暫存草稿**。

這份文件以故事組織，每個故事照時間順序說明流程在哪個 phase、哪個 hook 事件讓它前進、hook 做了什麼 (注入的文字、送出的按鍵、有沒有擋下)，以及 statusline 上看得到什麼。故事 1 到 8 是一個 session 自己的流程 (spec B)，故事 9 到 19 是好幾個 session 一起走完一輪 (spec C)，故事 20 起是使用者控制 (spec #92)。所有內容以跟這份文件同一個 commit 的 `ansible/roles/claude_code/files/` 程式碼為準 (最近一次對照是 spec F #130 的收尾 #138，故事 2、11 處理輸入框草稿的做法是 spec F 的)，跟 spec 或 plan 不一致的地方會另外註明。

## 登場角色

### 只有一支 entry hook 註冊，它平行跑兩個流程，帳號能不能用只問 helper

- **entry hook**：`hooks/smart-compact.sh`，是 `settings.json` 裡唯一註冊的 script。它把同一份 stdin 交給兩個流程 script 平行執行，`PreToolUse` 只跑強制流程，`Notification` 只跑計畫流程，其他事件兩個都跑。兩邊都印出 `additionalContext` 時合併成一個 JSON (強制的在前)，只有 `UserPromptSubmit` 只印強制流程的。`UserPromptSubmit` 時先看這則 prompt 是不是流程替使用者送出的輸入框草稿 (見故事 2 的〈送出輸入框草稿分七步，每一步先看框再按下一個鍵〉)，是的話由 entry hook 自己擋下，兩個流程都不跑
- **計畫流程**：`hooks/smart-compact-planned.sh`
- **強制流程**：`hooks/smart-compact-forced.sh`
- **函式庫**：`common-helpers.sh` 與四個 `smart-compact-*.sh`，見下一節
- **helper**：`hwap-helper.sh`，唯一判斷「哪個帳號能用」的地方，只讀 `cswap list --json`，從不切換。gate 問它的預設模式 (回 `ok`、`switch <n>`、`wait <resume> <reset>`、`unmanaged` 或 `error:*`)，計畫流程問 `current` (目前帳號的用量與門檻)、`accounts` (每個帳號一行，方案到期的帳號跟預設模式一樣算不可用)、`planned` (compact 後要不要換到明顯更好的帳號)，有切換失敗的帳號要寫出來時，statusline 在原本那次呼叫加上 `--emails`，`smart-compact status` 問 `emails` (都是每個帳號的編號與 email)
- **用量 hint 檔**：`/tmp/claude-<uid>/usage-<帳號>`，statusline 在 turn 進行中把 Claude Code 自己的用量寫進去，補 cswap 輪詢的落差。只寫 reset 時間跟 cswap 對得上的窗口，目前帳號的 `usageStatus` 不是 ok (例如 token 過期) 時改跟 cswap 的 last good 比對，而且只認還沒 reset 的窗口 (#72)，所以剛切帳號時前一個帳號的凍結數字因為 reset 不同而不會寫成新帳號的 hint。`/compact` 因用量上限失敗時，切換中的流程也會寫它 (故事 7)。代價是 last good 之後才開始的新窗口在非 ok 時寫不進去，gate 這時照 last good 放行
- **閒置的 statusline 也讀用量 hint 檔**：cswap 一直抓不到新用量時 (例如用量請求遇到 429)，它仍把帳號標成 ok、沿用上次的數字，只看 cswap 的畫面會停在舊百分比，所以閒置時也讀這個檔，怎麼選數字與標時間見〈statusline 的第二行說 gate 在等什麼與在等誰…〉
- **註冊的事件**：`PreToolUse`、`PostToolUse`、`UserPromptSubmit`、`Stop`、`Notification`、`PreCompact`、`PostCompact`、`StopFailure`、`SessionStart`，其中 `PreToolUse`、`UserPromptSubmit`、`PostCompact`、`StopFailure` 的 timeout 是 691200 秒 (約 8 天)，因為它們可能要等帳號 reset。`SubagentStart`、`SubagentStop` 沒有註冊 (見 `tasks/smart-compact.yml`)

spec B 寫的是「兩支 hook 合併成一支、一個狀態機」，程式碼實際上是一個 entry 加兩個平行的流程程序，共用一個狀態檔與一把鎖。

### 釘帳號時，請求用的帳號以 cswap 為準，不看 `~/.claude.json`

`cswap pin <n>` 之後，一台機器同時有兩個帳號：**請求帳號**是 `cswap switch` 換的那個，也就是這份文件其他地方說的「目前帳號」，對話用它的額度，**釘住的帳號**只管 Remote Control 與 Artifacts。釘住時 `~/.claude.json` 的 `oauthAccount` 寫的是釘住的帳號，所以拿它當請求帳號會認錯人。

有幾處為了不讓每一步都呼叫 `cswap list`，要自己認出請求帳號：compact 開始時記下帳號 (故事 7)、`/smart-compact-skip` 判斷有沒有過期、預算與用量 hint 的對照，以及 statusline 顯示的帳號名稱。它們用 `common-helpers.sh` 裡同一段規則：

- **有沒有釘**：照 cswap 自己的判斷。cswap 的資料目錄 (`$XDG_DATA_HOME/claude-swap`，開頭的 `~` 跟 cswap 一樣展開成家目錄，沒設或展開後不是絕對路徑時是 `~/.local/share/claude-swap`) 要有 `pin-proxy/`，而且其中有 `pin-identity.json`，或 `settings.json` 蓋上 `settings.local.json` 之後 `remoteControl.pinnedEmail` 有值而且沒有 `pin-cleared`。只看 `pin-proxy/` 不夠，因為 `cswap pin --clear` 之後它還在
- **是哪個帳號**：`sequence.json` 的 `activeAccountNumber` 指到的那一筆。用編號找，所以兩個帳號 email 相同、組織不同時也認得對
- **照舊讀 `~/.claude.json` 的情況**：沒有釘、沒裝 cswap、`sequence.json` 讀不到或對不出帳號，以及設了 `CLAUDE_CONFIG_DIR` 的 session，因為它有自己的登入，cswap 不讓它走 pin
- **成本**：沒有釘時只多檢查檔案在不在，不多跑 `jq` 或 Python。例外是清掉釘選後留下 `pin-proxy/` 的機器，每次要讀一次 cswap 的設定檔才知道沒有釘

**釘帳號時換帳號用 `cswap switch`，不要在 Claude Code 裡用 `/login`。** `/login` 之後 `cswap list` 馬上認得新的登入，`sequence.json` 卻要到下一次 cswap 切換才更新。在那之前上面幾處仍把舊帳號當成請求帳號，所以 statusline 顯示舊帳號的名稱、`/smart-compact-skip` 拿舊帳號判斷，compact 因用量上限失敗時也可能不寫用量 hint。這個缺口是接受下來的，因為要補就得每一步問 `cswap list`，而它有時要連網查用量。

### cswap 記下的「被拒絕」在恢復時間之前算成 100% 的窗口

釘帳號之後，請求經過 pin 在本機的代理。請求因用量上限被拒絕時，代理在 cswap 記一筆 `usage.rejected`，`resetsAt` 是恢復的時間。這時百分比仍是舊的，讀取時間卻是剛剛，只看百分比會以為這個帳號剛查過、還很空，而且用量 hint 也因為比它舊而不算數。代理不是唯一的來源，打開 cswap 的 `usage.headerProbe` (預設關) 時，cswap 查 setup-token 帳號的用量被拒絕也會記一筆，所以沒有釘帳號的機器也套用同一套規則。

helper 因此照 cswap 自己的做法，把它當成 5 小時與 7 天以外的第三個窗口，用量是 100%：

- 到 `resetsAt` 加 120 秒緩衝之前，這個帳號算用完，不當切換目標，等待時間跟其他用完的窗口取最晚的。`resetsAt` 沒有值時算用完，但不知道何時恢復
- 目前帳號已經被拒絕時，`planned` 查詢把它的分數當 0
- 目前帳號的 `usageStatus` 不是 ok 時，`lastGoodUsage` 裡的 `rejected` 也算，只是沒有 `resetsAt` 的不算，因為它永遠不會過期
- 印出來的百分比照 cswap 原樣，不改成 100
- `current` 那一行只在被拒絕還有效時，最後多一個欄位 `rejected`

代理遇到任何額度用完都記 `rejected`，cswap 又不說是哪個額度，所以某個模型自己的週額度用完，整個帳號也算用完。釘帳號時，例如 Fable 的週額度用完而 5 小時與 7 天都還沒滿，這台機器上的 session 都會照帳號用完處理，compact 完切到別的帳號。沒有帳號能切時全部停下，statusline 可能顯示要等好幾天，實際上約 15 分鐘後 cswap 重新查用量就恢復，之後那個模型再被拒絕又會重來一次。組織拒絕存取的 403 也會讓代理記一筆，恢復時間固定是 15 分鐘後，帳號同樣算用完。

### 函式庫依「誰會呼叫」分成五個檔，statusline 只讀其中一個

函式庫依「誰會呼叫」分成五個檔，間接呼叫也算，也就是 statusline 呼叫 B、B 呼叫 A 時，A 要放在 statusline 讀得到的檔裡。只有一支 script 用的函式放在那支 script 裡 (例如只有 CLI 用的、把使用者給的名稱對到 session 的函式在 `smart-compact` 裡)

| 檔案 | 部署到 | 放什麼 | 誰 source 它 |
|---|---|---|---|
| `common-helpers.sh` | `~/.claude/` | statusline 也要用的：路徑 (暫存目錄只在這裡算)、狀態檔的讀取與 phase 的寫入、phase 顯示與逾時規則 (兩個流程的逾時表只有這一份)、登記板的讀取與欄位清單、名單檔、進度檔的數量與預算、程序與 tmux 的判斷、認出請求帳號的規則，以及 statusline 也讀的常數 | `statusline.sh`、`smart-compact-common.sh` |
| `smart-compact-common.sh` | `~/.claude/` | 兩個流程與 CLI 共用的常數與文字、context 與 cache 熱度的 transcript 掃描、狀態檔寫入與鎖、程序與 prompt 的判斷、讀 hook 輸入的欄位、hook 輸出的 JSON、流程的結束碼包裝。它依序 source `common-helpers.sh` 與下面三個檔 | entry hook、兩個流程、CLI |
| `smart-compact-input-field.sh` | `~/.claude/` | 輸入框的判斷、送鍵、輸入框草稿的暫存 (Ctrl+S)、送出輸入框草稿與 hook 端的擋下、貼上、被擋下的 prompt 的比對與放回 | `smart-compact-common.sh` |
| `smart-compact-round.sh` | `~/.claude/` | 失敗清單、點名、登記板的寫入與切換權、nudge、窗口 reset 後結束一輪 | `smart-compact-common.sh` |
| `smart-compact-gate.sh` | `~/.claude/` | gate、`cswap`、呼叫 helper (從自己所在的目錄找 `hwap-helper.sh`)、擋到一輪結束的等待 | `smart-compact-common.sh` |

- **相依只往一個方向**：gate 可以呼叫 round、input-field 與 common，round 可以呼叫 input-field 與 common，input-field 只呼叫 common。所以擋到一輪結束的等待要呼叫 gate 而放在 gate，失敗清單要被交回切換權的程式呼叫而放在 round
- **statusline 可以單獨安裝**：它只 source `common-helpers.sh`，`tasks/statusline.yml` 只部署這個檔與 `hwap-helper.sh`，其他四個檔由 `tasks/smart-compact.yml` 部署。entry hook 與 CLI 執行之前都檢查五個函式庫檔讀得到，讀不到時印出缺的檔名並以 1 結束。兩個流程單獨執行時也一樣，載入不了函式庫就印出訊息並以 1 結束，讓使用者看得出 hook 壞了
- **部署順序**：`tasks/smart-compact.yml` 先部署四個新檔、hook 與 CLI，最後才換掉 `common-helpers.sh`，`tasks/main.yml` 也把它排在 `statusline.yml` 前面。從拆檔之前的版本升級時，舊的 hook 與 CLI 只 source `common-helpers.sh`，先換掉它的話，舊程式會找不到搬走的函式 (例如 gate)
- **部署空檔裡的新 hook**：換掉 `common-helpers.sh` 之前，新的 hook 與 CLI 會讀到舊的 `common-helpers.sh`。舊版的 `common-helpers.sh` 把狀態檔讀進 `IC_*`，新程式讀寫的是 `SC_*`，照樣寫回的話會把整份狀態寫成預設值。所以 `smart-compact-common.sh` 載入後檢查它需要的函式 (算進度檔數量的與認請求帳號的)、最新的狀態欄位 (`marker_up`) 與最新的登記板欄位 (`forced`) 在不在，比它早的版本單獨部署過的 `common-helpers.sh` 也擋得住，不在就印出 `smart-compact: common-helpers.sh is older than smart-compact-common.sh` 並以 1 結束，什麼都不寫
- **部署前就在等的舊程序**：部署之前就在等名單的 gate 跑的是舊程式，它寫回登記板時會丟掉 `forced`，也不認得放行標記，所以那一輪可能不適用故事 15 的放行，或在放行之後重開一輪。這只會退回舊的行為 (一直等到名單清空或使用者介入)，重開 session 之後就恢復
- **部署空檔裡的舊 statusline**：`statusline.yml` 換上新的 statusline 之前，舊的 statusline 讀到新的 `common-helpers.sh`。它讀的 `IC_*` 不存在，在 `set -u` 底下中斷而只印出第一行。這只影響顯示，而且只持續到同一次 role 執行換上新的 statusline 為止
- **函式庫沒有頂層程式**：五個檔只定義常數與函式，不設 `set`、trap，不讀 stdin，也不 `exit`，因為 statusline 在 `set -u` 底下 source `common-helpers.sh`，測試也直接 source 它們來呼叫函式。兩個流程與 CLI 被 source 時，在讀 stdin 或分派指令之前就 `return 0`

### 狀態檔用 phase 加上 kind 記錄流程

每個 session 一個狀態檔 `/tmp/claude-<uid>/<翻譯後的 path>/<session id>/smart-compact-state`，旁邊是鎖檔 `smart-compact-state.lock`。被擋下的 prompt 另外存在同目錄的 `smart-compact-prompt` (圖片的路徑在 `smart-compact-prompt-images`)。替使用者送出輸入框草稿時，hook 把收到的完整 prompt (含圖檔路徑) 存成同目錄的 `smart-compact-draft-sent.<時間>.<亂數>.json`，輸入框草稿沒有回到框裡時從這裡找回。pane 停在 tmux 的 copy mode 時，等使用者閒置的計時記在同目錄的 `smart-compact-copy-mode`，送出輸入框草稿途中因此延長的 hook 期限記在 `smart-compact-send-extend` (〈hook 靠打字進輸入框來 compact 與送「繼續」〉)。

- **phase**：流程目前在哪一步，可能的值如下
  - `standby`：待命，沒有流程
  - `armed`：計畫切換已要求 agent 做完手上的單位就停
  - `stopped`：agent 依要求停下了，等使用者離開 (`idle_prompt`)
  - `paused`：計畫流程停在 compact 之前，等使用者決定 (故事 20)
  - `to-compact`：計畫流程已經打入 `/compact`，等它開始
  - `queued`：強制流程已經打入 `/compact`，等主 agent 這個回合結束。有兩種情況還沒打，由背景程序之後再打 (見故事 2)：輸入框看不懂，以及要送出輸入框草稿而流程是由使用者的 prompt 或 handback 啟動的。handback 是 Claude Code 自己送進來的 prompt，例如背景 subagent 的回報，有哪幾種見故事 2 的〈由 handback 觸發時不擋，只要求停下〉
  - `stopping`：主 agent 已經 `Stop`，等排隊的 `/compact` 開始
  - `compacting`：compact 進行中 (兩種流程共用)
  - `waiting`：compact 完，正在挑帳號或等帳號可用 (兩種流程共用)
  - `continuing`：計畫流程已經打入「繼續」，等它送達
- **kind**：這個 phase 屬於哪種流程，`planned` 或 `forced`，`standby` 時是空的。計畫流程把 `kind=forced` 的 phase 一律看成 `standby`，強制流程也只認 `kind=forced` 而且 phase 是 `queued`、`stopping`、`compacting`、`waiting` 的狀態。強制流程在自己的程式裡把 `standby` 叫做 `idle`
- **skip、skip_key、skip_win、skip_resets**：使用者用 `/smart-compact-skip` 取消這個窗口的計畫切換 (故事 4)，連同當時的帳號、窗口與它的 reset 時間記下來，鍵跟 suppress 一樣。帳號與那個窗口的 reset 時間沒變時，計畫流程不進入 `armed`，一輪的點名也不列它、不 nudge 它。窗口或帳號換了就失效，`SessionStart` (重開、`--resume`、`/clear`，compact 之後的那一次不算) 與 `/smart-compact-resume` 也清掉它，回到 `standby` 不會清它
- **pause**：使用者用 `/smart-compact-pause` 設的旗標，計畫流程到 compact 之前改成進入 `paused`。流程離開 `paused` 時用掉，`SessionStart` (重開、`--resume`、`/clear`，compact 之後的那一次不算)、`/smart-compact-resume` 與任何 phase 下的 `/smart-compact-skip` 也清掉，回到 `standby`、帳號或窗口換了都不會清它 (故事 20)。舊版留下的 `pause_obs` 行讀的時候跳過，下一次寫入就消失
- **user_compact**：使用者在 `paused` 時自己 compact (或 auto-compact)，或接手之後自己手動 compact 的那一次流程，切完帳號不送「繼續」
- **suppress**：計畫流程被接手或逾時後設的抑制旗標，連同 `suppress_key`/`suppress_win`/`suppress_resets` 記下當時的帳號與窗口。只要目前的帳號與那個窗口的 reset 時間沒變 (誤差在 helper 的 3 秒容許內)，計畫流程就不再進入 `armed`，帳號換了或窗口 reset 了才解除
- **suppress_takeover**：這份 suppress 是使用者說話接手時設的 (1)，不是逾時、signal、skip 或流程自己放棄時設的 (0)。只有它是 1 時，同一個窗口內的手動 `/compact` 才會換帳號 (故事 4 的〈接手之後在同一個窗口自己 `/compact`…〉)。清掉 suppress 時一起清成 0，舊的狀態檔沒有這個欄位時讀成 0
- **armed_key、armed_win、armed_resets**：進入 `armed` 時記下的帳號、預算依據的窗口與它的 reset 時間，之後設 suppress 時常從這裡複製
- **progress、progress_done、last_record_progress**：這個 session 在看哪一份進度檔、已經數過幾個做完的單位，以及上一筆用量紀錄屬於哪一份進度檔。剛開的 session 或剛換過去、還沒數過的進度檔，`progress_done` 是空的而不是 0。數到 0 個只在歷史沒有這份檔時記成 0，所以第一筆寫入就把唯一做完的單位退回時，數到的 0 個仍然會記成新的基準
- **dirty**：使用者送出的 prompt 與 compact 的次數，讓下一筆用量紀錄重新當成基準
- **pending_inject**：subagent 的 tool call 觸發、要給主 agent 的文字 (`pause` 或 `cancel`)。主 agent 下一次 `PostToolUse` 帶出，而主 agent 只是在等 subagent、沒有 tool call 時，由叫醒它的 handback 那次 `UserPromptSubmit` 帶出，只送一次。送出時 `pause` 要 phase 還是 `armed`、`cancel` 要是 `standby`，不符合就丟掉。`cancel` 還沒帶出時主 agent 就照原本的指示停下的話，由那次 `Stop` 送出，agent 在同一個回合接著做 (故事 1 步驟 6)
- **woken**：`stopped` 之後收到別的 session 的訊息或 subagent 的回報時，記下它叫醒的是哪一個回合，值是那次 `UserPromptSubmit` 輸入裡的 `prompt_id`，同一個回合的每個 hook 事件都帶著同一個值 (2.1.358 實測，subagent 的 tool call 帶的是派出它的那個回合的值)。之後的 `PostToolUse` 與 `Stop` 帶著同一個值時，才是被叫醒的回合，才不用寫標記也維持 `stopped`，也才不檢查逾時 (故事 1 步驟 6、故事 7)。輸入裡沒有 `prompt_id`，或它不像一個 id 時留空，當成沒有被叫醒。每次改 phase 都清空，回合結束時重新進入 `stopped` 也算
- **marker_up**：主 agent 最近一次照暫停指示寫標記停下的時刻，用來認出 agent 還在做事時下的 `/smart-compact-skip` (故事 4〈agent 還在做事時下的 skip 讓它接著做，停下之後才下的不會〉)。值是開機後的秒數，到小數第二位，因為系統時間可能被調整，而整秒相減會差到將近 1 秒。不是這個格式的值當成不是剛停下。`Stop` 時 phase 是計畫流程的 `armed`、`stopped` 或 `paused` 而有標記才記，其他讓回合結束的 `Stop` 都清空
- **stop_pending、interrupted**：強制流程專用。`stop_pending=1` 表示停下指示還沒送到主 agent，`interrupted=1` 表示 compact 後要送「繼續」給主 agent，因為停下指示打斷了它，或 subagent 啟動強制流程時計畫流程已經要 agent 停下而使用者沒下 pause (故事 3)。`waiting` 時使用者送出的 prompt 被擋下保存時改回 0，因為那則 prompt 取代「繼續」(故事 4)
- **ahead**：強制流程專用。`ahead=1` 表示流程啟動時框上方已經有使用者排隊的訊息 (或 `queued` 時使用者又送出了訊息)，`/compact` 排在它後面，所以下一個 `Stop` 只是那則訊息之前的回合結束，phase 留在 `queued` (故事 2 的〈有排隊的訊息時照常排 `/compact`〉)
- **正在等輸入框的程序**：有程序正在等這個 session 的輸入框時，記下它的 PID 與啟動時間 (PID 被別的程序重複使用時認得出來，啟動時間是 0 表示不知道)，沒有就是 0。會等框的有：強制流程啟動時框看不懂、或輸入框草稿要等 hook 結束才送時開的背景程序，強制流程送出輸入框草稿或打 `/compact` 時暫停等框的那一步，compact 完替輸入框草稿送「繼續」的背景程序，計畫流程打了 `/compact` 或「繼續」、還在等框顯示出那段文字的時候 (見〈打完字，等框顯示出那段文字才按 Enter〉)，以及計畫流程在 `stopped` 或 `continuing` 等使用者離開 tmux 的 copy mode 的背景程序 (見〈hook 靠打字進輸入框來 compact 與送「繼續」〉)。計畫流程離開 `to-compact`、`stopped` 或 `continuing`、以及進入 `stopped` 時清成 0，所以這種背景程序只等它開始等的那一次 phase，而別的 phase 留下的程序 (例如 nudge 在 `armed` 時記下、替別的 session 叫回暫存草稿的背景程序) 不會被 `stopped` 當成已經有人在等，計畫流程照常開自己的背景程序。強制流程的 `queued`、`stopping` 帶著它時，程序不在了才算逾時，程序已經結束、只剩沒人回收的殭屍程序也算不在。計畫流程的 `stopped`、`to-compact`、`continuing` 帶著它時，程序還活著就不逾時，程序不在了 (例如被 SIGKILL) 則照平常從 phase 設定那一刻算 120 秒，不是立刻逾時，所以被殺的程序留下的 PID 不會讓剛開始的 phase 馬上結束 (故事 7)。記著的程序已經不在時，下一個要等框的程序直接接手寫上自己，免得舊的 PID 擋住新的等待。流程回到 `standby` 時清成 0，compact 完送「繼續」的背景程序之後在 `standby` 底下再記，這時只給 `smart-compact status` 與 statusline 顯示在等框，不影響逾時
- **pc_pid、pc_start**：正在 `waiting` 的 `PostCompact` 程序與它的啟動時間。兩個流程的 `waiting` 都記 `pc_pid`，給 `smart-compact unhold` 用，這個程序不在了 `waiting` 就逾時 (故事 7)。只有計畫流程記 `pc_start`，PID 被別的程序重複使用時認得出來 (0 表示不知道，強制流程一律是 0)
- **inputbox_fail**：計畫流程最近一次看框看不懂 (對話框或 `unsure`) 而放手時留下的紀錄，下一次看到空框就清掉。強制流程與 nudge 不寫它
- **not_resent**：強制 compact 之後，被擋下的 prompt 因為框上方可能藏著暫存位放回來的內容 (暫存過的輸入框草稿或使用者自己的暫存草稿)而沒有自動送出時記成 1，讓 statusline 的黃字行與 `smart-compact status` 表格下的那一行說明原因。這個 session 下一次 `UserPromptSubmit` (交回來的訊息不算) 或 `PreCompact` 時，entry hook 在分派給兩個流程之前清回 0。其他 session 的 nudge 判斷不看它

### 預算從進度檔與歷史算出來

單位是做完並驗證過的一小步，一張 ticket 開工時列出好幾個。預算以單位計算，因為一張 ticket 的用量太大，等它做完才更新預算就太晚了。

- **進度檔**：一組 ticket 一份 TSV，放在主 checkout 的 `.problem-router/progress/<這一組的名稱>.tsv`，由 agent 執行 pstack 的 `log.sh` 一次加一列，smart compact 只讀。格式是 agent-skills 的 problem-router 與這裡共同的約定，改的時候兩邊一起改
  - **單位的列**：六欄裡的 phase 是編號 `<ticket>.<第幾個>` (例如 `#73.2`)，result 的第一個詞是 `todo` (還沒做)、`done` (做完並驗證過) 或 `dropped` (決定不做)，後面可以接說明。同一個編號有好幾列時以最後一列為準，所以退回重做的單位再寫一列 `todo` 就重新算成還沒做
  - **不算的列**：標頭 (兩個程序同時建立檔案時會有兩行)、`start` 列、決策紀錄，以及編號或狀態不照上面寫法的列。編號以 `=`、`+`、`-`、`@` 開頭時 `log.sh` 會在前面加上單引號，也就不算。最後一列還沒寫到換行時也不算
  - **數量**：做完的是最後狀態為 `done` 的編號有幾個，剩餘的是最後狀態為 `todo` 的有幾個。單位在 ticket 開工時才列出來，所以剩餘的數量說的是手上的工作還要幾步，不是整組還要幾步
- **session 看哪一份進度檔**：它用 `log.sh` 寫了哪一份就看那一份，subagent 寫的也算。只是讀到別組的進度檔 (`tail`、Read，或在指示檔與給 subagent 的 prompt 裡提到) 不會換過去，因為總機要看每一組的進度，不能因此被叫停。Bash 指令裡提到 `log.sh` 時，會重新數已經在看的那一份，認不出那是不是一次寫入也一樣，因為數錯的代價很小 (那是自己這一組真的完成的單位)，而不數的話，一直用認不出的寫法的 session 永遠不會計畫切換。完全沒提到 `log.sh` 的讀取不算完成，在哪個 phase 都一樣。漏記的完成 (例如 `log.sh` 在背景執行，hook 觸發時還沒寫完) 由下一個提到 `log.sh` 的 Bash 指令補上
  - **怎麼從指令認出來**：只比對 Bash 指令的文字，不模擬 shell。先拿掉註解行與 here-document 的內容 (後面真的有一行只含結尾字的才算 here-document)，再找 `log.sh` 的呼叫 (前面可以有 `if`、`timeout 10`、`env`、`rtk proxy` 這類開頭)。呼叫後面直接寫出路徑時就用它，路徑開頭是變數時換成指令裡指定的內容，`$PWD` 與相對路徑從呼叫之前的 `cd` 算，沒有 `cd` 時從 session 目前的目錄算
  - **位置參數與 `for` 的變數**：`$1`、`$@`、`$*` 與寫成 `for X in …` 的變數，內容不一定寫在指令裡，所以 session 還沒有進度檔時才用指令裡出現的那一份，而且要剛好只出現一份。已經在看一份時不換檔，只重新數那一份
  - **看不出寫到哪一份時不猜**：變數指定的內容看不出是哪一份 (例如 `LOG=$(…)`)、指令裡根本沒有指定它 (例如只在環境變數裡)，或可能的進度檔有兩份以上時，也不換檔，只重新數已經在看的那一份。因為同一個指令常常也會讀別組的進度檔，猜錯會把別組的完成算成自己的
  - **寫的一方要配合的事**：`log.sh` 的檔名與進度檔的完整路徑要出現在同一個指令裡，路徑寫成變數時也要在同一個指令裡指定，不能只靠環境變數。換到另一組時，要在 `log.sh` 後面直接寫出路徑，或用同一個指令裡指定好的變數，不能靠函式的參數或 `for` 的變數。先 `cd` 到寫死的絕對路徑，再用相對路徑或 `$PWD` 也認得出來。路徑或 `cd` 的目的地裡有 `$(…)` 算出來的部分時認不出來
  - **不是寫入卻會被當成寫入的例外**：引號裡的文字，有一行剛好是 `log.sh` 的寫法 (例如 `gh issue comment --body "…"` 的內文)，或 `(`、`;`、`&`、`|` 後面剛好是 `log.sh` 的寫法 (例如 `git commit -m 'docs; bash …/log.sh …'`，單行也算) 時，會被當成寫入，所以這種內容要放在 here-document 或檔案裡，再用 `--body-file` 之類的選項帶進去
  - **只認這個位置**：連結解開之後剛好是 `…/.problem-router/progress/<名稱>.tsv` 才算，別的資料夾裡的 TSV 不算
- **歷史**：每個 repo 一個 `/tmp/claude-<uid>/<repo key>/smart-compact-unit-history`，每完成一個單位記一行用量，每個帳號留最新 20 行。兩次紀錄之間的百分比增加量除以完成的單位數，就是每個單位的消耗。中間有使用者說話或 compact (`dirty`)、換了帳號、窗口 reset、換了進度檔，或做完的數量變少 (單位退回重做、進度檔重建) 時，這一行只當新的基準。寫入前在歷史的鎖裡再數一次，數量已經變了或已經有人記過就不寫，由讓它改變的那次寫入自己的 hook 記，所以兩個 subagent 幾乎同時完成時，較小的數不會最後才寫進去
- **歷史裡沒有這份檔時**：session 數到 0 個就記下來 (只寫狀態檔，不問用量)，所以新 ticket 列完單位之後，第一個做完的單位照數量就看得出來，指令怎麼寫都一樣。只有 session 第一次數這份檔 (剛重開或剛換過去) 就已經數到做完的單位，歷史又沒有它 (還沒有完成被記過，或 20 行是同一個帳號的各份進度檔共用的而被別組擠掉) 時，從數量看不出這次寫入有沒有完成單位，因此只有指令自己把一個沒做完的單位寫成 `done`，或檔裡最新的單位列剛把它的單位標成 `done` 時才算完成，後者用在函式包裝、`xargs` 這類讀不出結果的寫法。其他情況只把現在的數量記成基準，所以列出、退回與取消單位不叫停。session 數過而歷史沒有時，退回的單位也照樣重記基準，之後再做完才數得到。這次呼叫認定完成之後、記用量之前，另一個呼叫可能先數了同一份檔，而它同樣沒有舊計數可比，只會記成基準，所以只要檔裡做完的數量沒有變少，這次呼叫照樣叫停
- **預算**：取最近 5 筆消耗的平均，算出到 gate 門檻之前還能做幾個單位，兩個窗口取較小的。目前帳號沒有紀錄時，借用其他帳號的紀錄並依方案倍數換算，再沒有就是未知 (`?`)
- **門檻是固定的數字**：叫 agent 停下是預算 ≤ 1，statusline 變成橘色是 ≤ 2，取消停下的指示 (以及停下之後不 compact、直接接著做) 是 > 4，都不看剩餘幾個單位。因為主 agent 與 subagent 都能在兩個單位之間停下 (故事 1 步驟 3 與 4)，預算只要還夠手上這一個單位就好。門檻跟剩餘的數量比的話，ticket 一大就太早停：剛列出 8 個單位、還夠做 7 個時，subagent 還沒派出去就停了，換帳號之後那 7 個單位的用量可能就浪費掉。代價是最後那個單位比平均大，或好幾個 subagent 同時各做一個單位時，預算可能在停下之前就用完，這時變成強制切換 (故事 3)。叫停與取消之間差了幾個單位，所以叫停之後某個單位比平均小、預算回升一兩個時不會馬上取消
- **方案倍數**：helper 從 cswap 每個帳號的設定檔讀 `oauthAccount` 的 tier，換算成相對 Pro 的 5 小時與 7 天倍數。先看 `seatTier`：`team_standard` 兩個窗口都是 1.25，`team_tier_1` (Team Premium) 兩個窗口都是 6.25。其他 `seatTier` 不認得就往下讀 `userRateLimitTier` (`default_claude_max_5x` 是 5、`default_claude_max_20x` 是 20)，再讀 `organizationRateLimitTier` (`default_claude_ai` 是 1，max 的兩種同上)，都不認得就是未知 (例如只有 `default_raven`)。Team 的 7 天倍數是估計值，因為帳號 5 的歷史紀錄 5 小時對 7 天約 1 : 6.1，使用者觀察約 1 : 4.9，而且缺 Pro 的對照

### hook 靠打字進輸入框來 compact 與送「繼續」

hook 不能執行 slash command，所以 smart compact 用 tmux 的 `send-keys` 把 `/compact <摘要指示>` 或「繼續」打進 Claude Code 的輸入框。這需要 session 跑在 tmux 裡，平常打 `claude` 就會由啟動器開在 tmux 裡 (見下一節)。每次送鍵前先截取畫面判斷輸入框：

- `empty`：只有一行，游標在提示符號後面
- `placeholder`：同上，但框裡是 Claude Code 建議的灰字，打字會取代它
- `draft`：使用者打了字還沒送出
- `dialog`：對話框 (權限確認、AskUserQuestion) 開著，見下面
- `queued`：使用者送出的訊息還排在 Claude Code 的佇列裡，見下面
- `unsure`：找不到輸入框、讀不到游標，或 pane 在 tmux 的某個 mode 裡 (copy mode 也是，直到下面說的情況退出為止)

只有 `empty` 與 `placeholder` 會送鍵。強制流程遇到 `draft` 時，暫存位空著就用 Ctrl+S 暫存輸入框草稿，被占用就替使用者送出輸入框草稿讓 hook 擋下 (故事 2 的〈框裡有輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿讓 hook 擋下〉)，compact 完送「繼續」(同一個故事的〈compact 之後，框裡有輸入框草稿時照樣送「繼續」〉) 與替別人送 `/compact` 的 nudge (故事 11) 用同一套做法。暫存位被占用而輸入框草稿以 `/` 開頭，或開頭跟 handback 一樣時都不送，因為送出時按的 Enter 會把前者當成指令執行，而後者會被 hook 放行、送給 model。計畫流程遇到 `draft` 一律不送鍵，改成暫停或讓使用者接手 (故事 4)。

`SessionStart` (`startup`、`resume`、`clear`) 時 hook 會用 `systemMessage` 印出一行 `smart-compact: tmux mode`、`smart-compact: disabled (not in tmux)`，或在 VS Code 的終端機 (啟動器刻意不包 tmux) 印 `smart-compact: disabled (VS Code terminal)`。`claude -p` 這類沒有輸入框的 session 不印。

#### 停在 tmux 的 copy mode 時，等使用者閒置滿 120 秒才退出

pane 停在 copy mode 時打的字都被 copy mode 吃掉，所以要先退出才能送鍵，但使用者可能正在捲動、框選，退出會把畫面跳回最底下、框選消失。所以強制流程看自己的輸入框時 (包括送出輸入框草稿的每一步、compact 之後比對輸入框草稿與送「繼續」)，pane 在任何 mode 裡就先等：每看一次框，讀一次 pane 的捲動位置、copy mode 的游標與框選範圍 (`pane_mode`、`scroll_position`、`copy_cursor_x`/`copy_cursor_y`、`selection_present` 與框選的起點、終點)，跟上一次看到的不同就算使用者還在操作，從這一刻重新計時。從最後一次變化起連續 `SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC` (120 秒) 都一樣，才送一次 `tmux send-keys -t <pane> -X cancel` 退出，再重新截畫面、讀游標，往下一步走。使用者自己退出時，下一次看框就照常繼續。滑鼠沒按鍵的移動 tmux 收不到，不算操作。

等的期間框算 `unsure`，所以走的是框看不懂時的等法：啟動時由背景程序每 `SMART_COMPACT_BOX_POLL_SEC` 秒重看、狀態檔記著在等框 (`smart-compact status` 與 statusline 照〈輸入框看不懂時照常要求停下，等框看得懂才打 `/compact`〉的「等框」顯示)，送出輸入框草稿的步驟暫停。compact 之後的每一條收尾也都等：等暫存的輸入框草稿回來再比對、被擋下的 prompt 比對後按 Enter、送「繼續」，背景程序看到框因為 copy mode 讀不懂時，每 `SMART_COMPACT_BOX_POLL_SEC` 秒重看，copy mode 退出後再照原本的規則判斷 (退出時 phase 已經換成新的流程的，就什麼都不按，因為框已經是新流程的)，等的期間狀態檔一樣記著在等框，最多 `SMART_COMPACT_RESTORE_GIVEUP_SEC` 秒。被擋下的 prompt 原本在 `PostCompact` 的 hook 裡就比對，這時 hook 不在裡面等 (那會讓 Claude Code 一直停在 hook)，改開背景程序做。

幾個只等一小段時間的步驟也不把 copy mode 當成結果：Ctrl+S 之後最多等 1 秒看框變空、以及 compact 之後送「繼續」時看暫存草稿有沒有回來的 2.5 秒，在 copy mode 裡的時間不算，退出後才判斷，所以不會因為使用者剛好按了 copy mode 而當成暫存失敗直接切帳號，也不會寫錯紀錄。

計時記在被看的那個 session 目錄的 `smart-compact-copy-mode`，內容是 pane、開始計時的時間、上一次看的時間與那組值，所以換一個程序來看同一個 pane 時接著同一個計時。紀錄是別的 pane 的、或上一次看已經是閒置時間以前 (而且至少 `SMART_COMPACT_TMUX_COPY_MODE_STALE_SEC`，30 秒) 時重新計時，因為這段期間沒人看，使用者可能退出又重新進入 copy mode 而游標剛好停在同一個位置，沿用舊的開始時間會一看就把使用者踢出去。至少 30 秒是為了閒置時間設得比兩次看框的間隔還短時 (例如閒置 1 秒、背景程序每 2 秒看一次) 仍然會退出，否則每一次看都被當成沒人看而重新計時。看框時發現 pane 不在任何 mode 裡 (使用者自己退出)、讀不到 pane，或送過 cancel 之後就刪掉紀錄，所以下一次進入 copy mode 從頭計時。寫進 session 目錄失敗時 (目錄寫不進去，或磁碟、配額滿)，紀錄改放在暫存目錄下這個 pane 專用的檔案，並在 stderr 留一行說明，之後讀的也是那個檔案，清掉時兩個位置都清。連那裡都寫不進去時，留一行說明後照舊立刻退出，因為沒有地方記時間就永遠等不到閒置，流程會一直卡住。

這組值是實測挑出來的 (tmux 3.4、Claude Code 2.1.353，`docs/superpowers/spikes/2026-12-23-copy-mode-idle-signals.md`)：移動游標改變 copy mode 游標，框選改變框選範圍，pane 有捲回去的歷史時捲動改變捲動位置。pane 裡的程式持續輸出時只有歷史的行數 (`history_size`) 會變，因為 copy mode 看的是進入時的畫面，所以不拿歷史行數比，否則 Claude Code 跑工具時使用者沒動也一直算還在。Claude Code 在 alternate screen 裡沒有歷史，在 copy mode 裡捲動什麼都不改變，但這時本來就沒有東西可以捲。Claude Code 2.1.353 自己開了滑鼠回報，tmux 把滾輪與拖曳交給它，不會因為滑鼠進入 copy mode，所以在 Claude Code 的 pane 裡 copy mode 只會由鍵盤進入。

pane 不在任何 mode 時 `-X cancel` 回 1 (`not in a mode`)，沒有任何鍵進到 Claude Code，所以只在 mode 裡才送。clock-mode 這種 `-X cancel` 退不出的 mode，或 copy mode 底下還疊著別的 mode (例如 `choose-tree`，這時讀不到 copy mode 的游標) 時，閒置判斷一樣適用，滿閒置時間送一次 cancel，之後仍在 mode 裡就照舊是 `unsure`，從頭計時，滿了再試一次。這些 mode 不算「有人在看畫面」：只有 copy mode (以及它唯讀的 view-mode) 會讓送出途中延長期限、讓 compact 之後的收尾與短等待繼續等，其他 mode 照舊當成看不懂的框 (送出途中就照暫停逾時的規則放棄)。

nudge 看別的 session 的輸入框時也等閒置，計時記在被看的那個 session 的目錄 (見故事 11 的步驟 4)。`smart-compact status` 只看 pane 在不在 copy mode，不退出，也不動計時。

#### 計畫流程看框時也等 copy mode，由背景程序在 hook 外面等

計畫流程看框時也一樣等使用者，不把 copy mode 當成看不懂的框而接手。計畫流程看框的地方有三個：

- `stopped` 收到 `idle_prompt` 時
- compact 之後送「繼續」前的兩次看框
- `/compact` 或「繼續」打進框之後、按 Enter 之前 (見下一節)

前兩個地方是在 hook 裡看框，看到使用者在 copy mode 裡時 hook 不在裡面等，因為 `idle_prompt` 的 hook 有 Claude Code 的 timeout (預設 600 秒，role 沒有替 `Notification` 另外註冊)，而使用者一直在操作時等待沒有上限，`PostCompact` 的 hook 在跑時 Claude Code 停在 hook 裡，使用者送不出任何東西。所以 hook 開一個背景程序，把它記成狀態檔裡正在等輸入框的程序，然後結束。compact 之後的那一次先把 phase 改成 `continuing` 再交給背景程序，所以這段期間使用者送出 prompt 就照〈`continuing` 時說話〉接手 (故事 4)。

背景程序每 0.05 秒問一次 pane 還在不在 copy mode (只問 mode，不截畫面)，每 `SMART_COMPACT_BOX_POLL_SEC` 秒做一次上一節的閒置判斷。copy mode 一退出 (使用者自己退出，或停手滿閒置時間由它退出)，它就照 hook 原本的規則處理：

- `stopped`：重新問 helper 的用量算預算再看框，框是空的就打 `/compact` (預算夠時打「繼續」)，框裡有字就進入 `paused`
- `continuing`：框是空的就送「繼續」，並把 phase 的時間重設成這一刻，框裡有字就接手
- 框看不懂時兩種都接手 (故事 4)

用量重新問，因為使用者可能讀了好幾分鐘，這段時間別的 session 可能用掉額度或切了帳號。

等的期間 phase 不逾時，否則使用者讀畫面超過逾時 (`stopped` 預設 80 秒、`continuing` 120 秒)，流程就回到 `standby` 並設 suppress，使用者退出後也沒有人打 `/compact` 或「繼續」。

背景程序在下面幾種情況什麼都不送就結束：

- phase 變了 (使用者送出 prompt、agent 又開始工作、強制流程接手、`/smart-compact-skip`)
- phase 的時間變了 (同一個 phase 又重新開始一次)
- claude 結束
- 它呼叫的 tmux 超過 `SMART_COMPACT_FOLLOWER_TMUX_SEC` (10 秒)、helper 超過 `SMART_COMPACT_FOLLOWER_HELPER_SEC` (60 秒) 沒回應。被呼叫的程序不理會結束訊號時，再過 `SMART_COMPACT_FOLLOWER_KILL_SEC` 秒強制結束它。這時背景程序也清掉狀態檔記著的自己，讓 phase 照常逾時，因為卡住的 tmux 或 helper 會讓它永遠等不到結果，phase 也就永遠不逾時

只有 copy mode 與 view-mode 會等，clock-mode 這類 mode 照舊接手。

別的 session 的 nudge 寄件程序正在往這個 session 送草稿時 (例如它按 Ctrl+S 暫存草稿後還在等使用者離開 copy mode)，計畫流程在這三個地方也一樣交給背景程序等，等寄件程序結束才重新看框照常判斷。兩邊同時醒來時各打一次 `/compact` 會 compact 兩次，計畫流程也會把寄件程序打到一半的字當成使用者的草稿而進入 `paused`。

#### 打字之後才進入 copy mode 時，背景程序等 copy mode 結束、重新確認框才按 Enter

打字之後、按 Enter 之前才進入 copy mode 時，Enter 會被 copy mode 吃掉，`/compact` 或「繼續」就留在框裡。程式從畫面看不出這件事，因為 tmux 的 `capture-pane` 截的是 copy mode 底下的畫面，打進框的字照樣看得到。所以計畫流程按 Enter 之前再問一次 pane 在不在 copy mode，在的話這次不按，跟前兩個地方一樣交給背景程序等 (本來就在背景程序裡的就自己等)，hook 不在裡面等。

等待可能長達數分鐘，這段時間使用者可能改了框裡的字，或跳出了對話框，這時按 Enter 會送出使用者沒要送的內容，或選中對話框的選項。所以 copy mode 結束後，背景程序先重新確認三件事才按 Enter：

- 流程還是打字的那一次：phase、phase 的時間與等框的程序都沒變
- 框讀得懂而且整個看得到：沒有 `↑`/`↓ N more`、沒有貼上的 placeholder
- 框裡正好是打進去的那段文字：去掉空白與換行，跟打完字等框顯示時的比法一樣

任何一項不符就不按：框裡的字變了就照框裡有輸入框草稿接手，框看不懂 (包括對話框) 或沒有整個看得到就照看不懂的框接手。

最後這一次確認在狀態檔的鎖底下做，確認完馬上按 Enter，所以等鎖的期間使用者改了字、又進了 copy mode 或跳出對話框，都會在這一次被看到。這一次確認先問 pane 的 mode 再讀框，使用者剛好在兩次之間又進了 copy mode 時框會讀成看不懂，所以框讀成看不懂時再問一次 mode，是 copy mode 就回去繼續等，不當成看不懂而接手。

#### 流程換手之後，留在框裡的 `/compact` 或「繼續」只在確定是打進去的那段字時才清掉

流程已經不是這一次的 (例如使用者說話接手了、背景程序還沒記進狀態檔流程就換手了) 時，留在框裡的 `/compact` 或「繼續」要清掉，免得使用者之後一按 Enter 把它送出。做法跟送出輸入框草稿放棄時清掉打進去的字一樣：Ctrl+E、Ctrl+U 一次只清掉畫面上的一列 (帶指示的 `/compact` 在框裡會換成好幾列)，所以清一次就重看一次框，剩下的還是打進去那段文字的開頭才再清，最多 20 次。

框上方有排隊中的訊息時照樣讀框 (跟送出輸入框草稿時一樣)，游標停在單列文字開頭而讀成 placeholder 的框也照有字的框比對，因為 placeholder 不代表框是空的。框沒有整個看得到時，不論看得到的那列是什麼都停手，因為看不到的列可能還留著字。不是原文開頭的 placeholder (Claude Code 的灰字建議)，或按過鍵之後仍然是同一段文字的 placeholder (灰字建議剛好跟原文一樣)，才當成框已經空了。

每一次按鍵都在狀態檔的鎖底下，而且只在這些條件都成立時才按，所以新的流程又打了同樣的 `/compact`，或使用者打了同樣的字時，都不會被清掉：

- 沒有別的流程正在打字或等框：phase 不是 `to-compact`、`continuing`、`queued`、`stopping`，也沒有別的程序記在等框的欄位
- 框整個看得到
- 第一次按之前框裡正好是打進去的那段文字

copy mode 要先結束才能清。背景程序每 `SMART_COMPACT_SEND_POLL_SEC` 秒看一次 (跟送出輸入框草稿的步驟一樣快，不會比新的流程慢而讓它先把留下的字當成草稿)，最多等 `SMART_COMPACT_SEND_COPY_MODE_MAX_SEC` (600 秒)，超過就不清，在 `smart-compact-restore.log` 寫出框裡可能留著的那段字，並說明按 Enter 會送出它 (`/compact` 會壓縮對話、「繼續」會讓 agent 接著做)，不要的話要自己清掉。清到一半剩下的字不再是原文開頭時 (使用者改了字) 也停手，log 寫出框裡剩下的字，並說明按 Enter 會送出框裡目前的內容。背景程序在鎖底下按鍵時 tmux 卡住，會先放開自己持有的鎖再結束，不會讓之後每個 hook 都等那把鎖。

#### 送出輸入框草稿途中才進入 copy mode 時，延長 hook 的期限

送出輸入框草稿的途中，hook 擋著輸入框草稿，平常最多等 `SMART_COMPACT_SEND_WAIT_SEC` (120 秒)。使用者這時才進入 copy mode 的話，hook 的等待一開始就在倒數，而閒置計時要從進入 copy mode 之後才開始，所以不延長的話這次送出一定先逾時，流程就會不 compact 直接切帳號，讓新帳號全價重讀整段 context。所以控制端每次看到框在等 copy mode，就把自己與 hook 的期限往後推到「現在加 `SMART_COMPACT_SEND_WAIT_SEC`」，寫進 session 目錄的 `smart-compact-send-extend` 讓 hook 讀到，copy mode 退出時再推一次，讓接下來的步驟有完整的時間。Claude Code 給 `UserPromptSubmit` 的 timeout 是 role 註冊的 691200 秒，hook 多等只是讓框維持在送出中的樣子。

延長最多到送出開始後 `SMART_COMPACT_SEND_COPY_MODE_MAX_SEC` (600 秒，五個閒置時間)，因為這時使用者顯然還在看畫面，hook 不必一直擋著。這個上限有兩個例外：

- `/compact` 或「繼續」打進框、還沒看到它離開框的這段不設上限：這時才進 copy mode 時，copy mode 裡清不掉框裡的字，這時放棄會讓被擋回來的輸入框草稿接在 `/compact` 後面，使用者一按 Enter 草稿就成了 `/compact` 的指示。所以一直延長到 copy mode 退出 (使用者停手滿閒置時間就會自動退出)，再照原本的步驟按 Enter
- 看到它離開框 (已經送出) 之後恢復上限：後面的步驟照常做，只是之後任何一步要在 copy mode 裡等、而上限已過時，那一步就結束這次送出 (也不再等打字期間延長出來的期限)。`/compact` 已經進去，不再重送

延長的紀錄寫不進 session 目錄時，控制端也不延長自己的期限並留一行說明，因為兩邊的期限一致才能保證 hook 擋下草稿前 2 秒內不再按鍵。這時在打字之後放棄的話，說明寫明框裡最前面可能留著 `/compact`、送出前要先刪掉，以及草稿副本的位置。

開頭按 Ctrl+S 之後等框變空的那段也用同一個上限，到了一樣交給背景程序。到了仍在 copy mode 時這次送出放棄，輸入框草稿回到框裡，但流程不直接切帳號，照〈輸入框看不懂時照常要求停下，等框看得懂才打 `/compact`〉交給背景程序，等 copy mode 退出後重新判斷要暫存還是送出 (compact 之後送「繼續」的那一次也一樣，回去重看框)。

#### 對話框開著時不碰輸入框

Claude Code 2.1.346 實測，框裡有字時對話框顯示在框的上方，框仍然看得到，對話框底下多一行 `Send or clear your message to answer · ctrl+s to stash`。這時 Enter 把框裡的字排進佇列而對話框不關，Ctrl+S 把輸入框草稿暫存起來並讓對話框拿回焦點，之後打的字會被丟掉。框是空的時對話框直接佔走整個輸入區，`❯` 那一行不見，單一個數字會直接選中選項。所以下面兩種情況判斷成 `dialog`：

- **框還在**：從框上方的橫線往上找，跳過空白行與靠右的提示行 (`draft stashed`、`ctrl+y to paste deleted text` 這類前面有 10 個以上空白的行)，碰到的第一行整行是 `Send or clear your message to answer` (後面可以接 ` · ctrl+s to stash`) 或 `You can answer in a moment`。2.1.346 在這一行與橫線之間留一行通知列，平常是空白，使用者自己有暫存時是 `draft stashed`，tmux 沒開 `focus-events` 時會有一段時間是靠左的 `tmux focus-events off · …`，所以橫線正上方那一行不論寫什麼都跳過 (#102 實測)
- **框不見了**：找不到輸入框，而畫面最後 3 行 (不算空行) 裡有 `Do you want to proceed?`、`tab to amend`、`esc to cancel`、`enter to select`、`enter to submit` 或 `Type something else` (不分大小寫，因為 2.1.336 寫成 `Esc to cancel`)

只看這兩個位置，因為同樣的字出現在輸出或輸入框草稿裡時不是對話框，而輸入框草稿很長時那一行離畫面底部很遠，也要認得出來。每個呼叫的地方都把它當成 `unsure`，也就是不送鍵，而強制流程啟動時遇到它會停在 hook 裡等對話框關掉 (故事 2)。

#### 有排隊的訊息時不碰輸入框

hook (例如 `PostCompact`) 或回合還在跑的時候，使用者送出的訊息會排進佇列，Claude Code 2.1.346 在框上方顯示那則訊息，下面接一行 `⎿  Queued · ctrl+x ctrl+s to send now`，框是空的時框裡顯示 `Press up to edit queued messages`，游標在第 2 格 (spike E6、E11)。等 hook 結束它才送出，所以這時程式打的「繼續」、重送的 prompt 或按的 Enter 都會跟它疊在一起。下面兩種情況判斷成 `queued` (對話框同時開著時算 `dialog`)：

- **框上方有 `Queued` 行**：框的上橫線之上有一行整行是 Claude Code 畫的 `⎿  Queued · ctrl+x ctrl+s to send now` (前面可以有空白)。pane 太窄時後面的提示可能被截掉或換到下一行，所以只到 `Queued` 或提示的前一段為止也算 (沒有實測)。工具輸出的第一行剛好是 `Queued · …` 時也畫在 `⎿` 後面，例如 `⎿  Queued · send later`，這種不算，因為整行要對得上。中間可能隔著 spinner、提示、todo 清單或對話框，所以框上方看得到的每一行都看。
- **框裡是佇列的提示**：框只有一行 `Press up to edit queued messages`，游標在提示符號後面。使用者自己打了同樣的字時游標在字的後面，所以算 `draft`

送「繼續」、重送被擋下的 prompt、還原比對後按 Enter 之前都先看有沒有排隊的訊息，有就什麼都不送，因為兩則一般文字排在一起時，清佇列會把它們併成同一則送出 (#102 實測)。決定要送之後到真的送鍵之間，訊息也可能剛好排進去，所以送鍵前再截一次畫面，這時才出現 `queued` (或框不再是要送的樣子) 也不送。只有強制流程啟動時例外，它照常打 `/compact` 排在那則訊息後面，因為排在後面的 `/compact` 會被當成 slash command 單獨執行，不會跟訊息合併 (故事 2，#106)。計畫流程在 `idle_prompt` 遇到它跟遇到輸入框草稿一樣進入 `paused` (故事 4)，nudge 這一圈不送。

#### 框裡的文字讀得出來，但分不出使用者的換行與自動換行

第一行的第 0 格是 `❯`、第 1 格是 U+00A0，文字從第 2 格開始，續行以 2 個空白開頭。Claude Code 把比框寬的文字自動換到下一行，而 `capture-pane` 截掉行尾空白，所以畫面上分不出使用者按的換行與自動換行。被擋下的 prompt 因此用寬鬆比對 (故事 2 的〈由使用者的 prompt 觸發時…〉)，不把原文排版成畫面的樣子。中文字佔兩格，判斷游標是不是停在一列的最後時要算進去。

#### 打完字，等框顯示出那段文字才按 Enter

`/compact`、「繼續」都是先打字、再另外送一個 CR。Claude Code 讀鍵盤輸入時，要是文字和後面的 CR 在同一次讀進去，CR 會變成框裡的換行，不會送出，指令就停在框裡，下面多一行空白，compact 與切帳號都不會發生。兩個 tmux 呼叫之間沒有等待時，機器一忙就會這樣：CPU 被限制到 0.25 顆時 270 次裡出現 2 次，先讓 Claude Code 暫停到兩次按鍵都排進去再恢復則每次都會 (#143 對 2.1.353 實測，不裝 smart compact 也一樣)。所以打完字以後，每 `SMART_COMPACT_SEND_POLL_SEC` (0.05 秒) 讀一次框，框裡的文字 (去掉空白與換行) 正好是打的那段才送 CR，CR 就一定是另一次讀進去。

框一直沒顯示那段文字時 (例如中途開了對話框) 不送 CR，因為對話框裡的 Enter 可能選到某個選項 (故事 6)：超過 `SMART_COMPACT_SEND_GRACE_SEC` 就當成看不懂的框，改成每 `SMART_COMPACT_SEND_PAUSE_POLL_SEC` 看一次，並在狀態檔記下自己正在等框 (狀態檔的〈正在等輸入框的程序〉)，`smart-compact status` 與 statusline 都看得到。等到 `SMART_COMPACT_TYPED_WAIT_SEC` (120 秒，和送出輸入框草稿時 hook 的等待一樣長) 就放棄，跟 CR 沒送出去時一樣處理 (強制流程印出一行說 `/compact` 可能還在框裡，退回啟動前的狀態，照不能啟動強制流程的情況直接切帳號)。

輸入框能顯示的列數隨終端機的高度變。整段文字裝不下時，前面的列會捲出框外 (框上緣顯示 `↑ 1 more`)，讀到的框裡文字永遠不等於打的那段，CR 就永遠不送，所以打進框裡的指示文字要短。計畫流程、強制流程與 nudge 的三段 `/compact` 文字在 80x24、狀態列顯示三行的視窗裝得下 (2.1.358 實測)，改寫之前要重新量。因為框只在空白處換行，而中文字之間沒有空白，一整串中文放不下時會整串移到下一列，所以字數沒有變多也可能多出一列。計畫流程與強制流程的兩份指示因此連中英文之間都不留空格 (nudge 的那一份目前在這個大小之內裝得下，照一般寫法)。

計畫流程等框的期間，等框的程序還活著，`to-compact`、`continuing` 就不會逾時回到 `standby`，所以等框等得久的時候，Enter 不會在流程已經放手之後才送出。框在 1 秒內就顯示出文字時，逾時照打字時設定 phase 的時間算 (差不到 1 秒)。等超過 1 秒、框才顯示出文字時，按下 Enter 的那一刻起重新算 120 秒。等到上限而放棄時不重設，phase 照原本的時間逾時 (故事 7)。

計畫流程 compact 後的「繼續」在鎖裡打、在鎖裡送 CR，中間等框的時候不拿鎖，送 CR 前再確認 `continuing` 還是自己的，所以使用者這時送出的 prompt 不會被卡住。

nudge 的 `/compact` 只等 `SMART_COMPACT_NUDGE_TYPED_WAIT_SEC` (3 秒)，因為空框時它是在登記板的鎖裡打的，沒等到就留給下一圈：那時框裡正好是那段 `/compact`，下一圈只補送 CR。被擋下的 prompt 放回框裡之後，原本就先比對框裡的文字才按 Enter，不用另外等。

#### 中文輸入法選字中剛好被送鍵時，選定的字接在指令後面，程式不按 Enter

選字中的文字還留在輸入法裡，框是空的，所以程式判斷成 `empty` 而打入 `/compact …`，使用者選定的字會接在後面 (例如 `/compact …你`)，而使用者按 Enter 選字不會送出 (2026-12-12 在 xterm 加 fcitx5 實測，當時程式打完字不等框顯示出文字就按 Enter)。現在程式要等框顯示出跟打的一模一樣的文字才按 Enter，選定的字先接上時框的文字就不同，程式不按 Enter，`/compact …你` 留在框裡由使用者處理 (照程式推論，沒有重新實測)。程式不另外處理這個情況。Ctrl+S 也一樣，選字中的文字留在輸入法裡，不會被暫存。

#### 貼上的內容用 bracketed paste 放回框裡

程式把被擋下的 prompt 放回框裡時 (故事 2 的〈由使用者的 prompt 觸發時…〉)，原文裡的貼上與圖檔路徑用 bracketed paste 送進 pane，Claude Code 把它當成一次貼上而不送出 (spike E4、E5)：

- **tmux**：文字寫進只有自己讀得到的暫存檔，`load-buffer -b <名稱>` 載入這個程序專用的具名 buffer，再 `paste-buffer -p -d -b <名稱>` 貼上，`-p` 加上 bracketed paste 的標記，`-d` 貼完就刪掉那個 buffer。貼不成時也把它刪掉，所以使用者自己的 buffer 不受影響
- **`[Pasted text …]`**：貼上的內容至少有 3 個換行 (4 行以上，或 3 行加結尾換行) 時框裡顯示成 `[Pasted text #N +M lines]`，M 是換行的數目，單行超過 800 字時顯示成 `[Pasted text #N]` (2.1.346 實測)

### 打 `claude` 就開在 tmux 裡，Ctrl+Z 暫停的是 tmux client

role 部署 `~/.local/bin/claude-tmux`、zsh 片段 `65-claude-tmux.zsh` (`alias claude=claude-tmux`) 與讓 `claude-tmux` 照 `claude` 補完的 `97-claude-tmux-completion.zsh`，並刪掉舊版的 `claude-screen` 與它的兩個片段，所以使用者照常打 `claude`，不在 tmux 裡時啟動器就在 tmux 的預設 server 開一個 session 跑 Claude Code，再 attach 過去：

- **session 名稱**：`claude-<shell 的 pid>-<時間>`。detach (prefix `d`) 或關掉 terminal 之後 Claude Code 照跑，`tmux ls` 看得到，`tmux attach -t <名稱>` 接回。Claude Code 結束時 session 跟著結束，外層 shell 回來
- **直接執行、不包 tmux**：已經在 tmux 裡、在 VS Code 的終端機 (Claude Code 靠 `TERM_PROGRAM=vscode` 認出 VS Code，tmux 會把它換掉)、stdin 或 stdout 不是 tty、非互動的子指令 (`-p`、`--version`、`mcp` 等)、機器上沒有 tmux，或者 tmux 開不了 session。在 screen 裡打 `claude` 一樣包一層 tmux。在 tmux pane 裡開的 screen 會把那個 pane 的 `TMUX` 傳下去，這時最近的上層程序是 screen 而不是 tmux，啟動器就把 `TMUX`/`TMUX_PANE` 拿掉再開 session，讓 claude 有自己的 pane
- **Ctrl+Z**：Claude Code 直接當 pane 的程序時，它的 process group 沒有 shell 管，kernel 會丟掉它送給自己的 SIGTSTP，畫面停在「已暫停」卻沒有停 (實測)。所以啟動器在自己開的 pane 設 pane option `@claude_launcher`，並對 server 下 `bind -n C-z if -F '#{@claude_launcher}' suspend-client 'send-keys C-z'`：在這個 pane 按 Ctrl+Z 暫停的是 tmux client，外層 shell 回來、Claude Code 照跑，`fg` 接回。使用者自己的 session、同一個 session 另開的 window 或 pane 沒有標記，Ctrl+Z 原樣送進去。從自己的 tmux 用 choose-tree (prefix `s`) 或 `switch-client` 切進 claude session 時，Ctrl+Z 一樣暫停的是正在看的那個 client，也就是使用者自己的 tmux client (由 terminal 直接啟動、沒有 shell 管的 client 收不到暫停，按了沒有反應)，要回自己的 session 就用 `switch-client` 切回去，不要按 Ctrl+Z。綁定每次啟動都重下一次，不會累積，使用者在 tmux.conf 自己綁的 C-z 會被蓋掉
- **client 暫停期間 hook 照樣送鍵**：hook 用 pane 的 `TMUX`/`TMUX_PANE` 直接對 server 下指令，不經過 client，所以強制流程在 client 暫停時一樣能 compact、切帳號、放回輸入框草稿 (`tests/roles/claude_code/claude-tmux-launcher.sh` 的 `forced`)
- **設給 Claude Code 的環境**：一律 `CLAUDE_CODE_NO_FLICKER=1`，因為 tmux 接管了 terminal 的 scrollback，用 tmux 的 copy mode 捲動會吃掉 hook 打的字。外層 `COLORTERM` 是 `truecolor`/`24bit` 時再加 `CLAUDE_CODE_TMUX_TRUECOLOR=1` (否則 Claude Code 在 tmux 裡自己降成 256 色)，並用 `tmux -T RGB attach` 告訴 tmux 這個 client 收得了 24-bit 顏色，因為 tmux 3.6 以前不看 client 的 `COLORTERM`。其他環境變數不處理：session 拿的是 server 的環境，server 由別的 shell 先開起來時，啟動器所在 shell 的變數不會帶進去
- **參數**：原樣傳給 claude。tmux 會把結尾是 `;` 的參數當成命令分隔，所以啟動器把結尾的 `;` 改成 `\;`，tmux 解析時還原
- **是 script 不是 function**：zsh function 裡的前景 job 被 Ctrl+Z 停住時，zsh 會分出一個停住的自己來跑完 function，job 表多一筆，`fg` 會接回錯的 job。script 最後 `exec tmux attach`，外層 shell 看到的 job 就是 tmux client 本身

### 點名從 Claude Code 的 session 紀錄算出這一輪還要等誰

- **session 紀錄**：Claude Code 替每個執行中的 session 寫一個 `~/.claude/sessions/<pid>.json`，smart compact 從中讀 `pid`、`sessionId`、`status`、`waitingFor`、`name`、`nameSource`、`cwd`、`procStart`、`entrypoint`、`kind`。這是沒有公開文件的格式，程式只在一個地方讀它，讀不懂的檔案隔 0.1 秒再讀一次，還是不懂就跳過。這一節與後面故事裡關於 Claude Code 本身的說法 (各欄位的意思、`/btw`、對話框的按鍵、當掉時留下的紀錄)，都是 spec C 在 2026-12-03 從 Claude Code 2.1.335 的程式碼查到的 (`kind` 是後來從 2.1.336 查到的)，這個 repo 只能依此假設，沒有辦法驗證
- **點名**：每次要知道「還要等誰」時重新算，結果不存在登記板上。一個 session 要被等，條件是以下全部成立，而且它在登記板上不是 `compacted`、`exempt`、`skipped`，沒有在這個窗口下 `/smart-compact-skip`，也不是自己：
  - 活著：pid 存在，而且 `/proc/<pid>/stat` 的第 22 欄等於紀錄的 `procStart`。紀錄沒有 `procStart` 的一律算死掉
  - 是互動的 CLI：`entrypoint` 是 `cli`。依 spec C 的記載，SDK 是 `sdk-*`、`claude -p` 是 `sdk-cli`，兩者都不算。紀錄有 `kind` 時 (2.1.336 起) 還要是 `interactive`，`bg`、`daemon`、`daemon-worker` 都不算，沒有 `kind` 的舊紀錄照舊
  - `status` 是 `busy` (只有 subagent 在跑也算)、`waiting` (卡在對話框)、`idle` 或 `shell`
  - cache 還熱 (熱度的算法見下面的〈cache 熱度〉)。不論 `status` 都看，`busy` (例如一個工具跑了超過一小時) 與 `waiting` 的 session cache 冷了也不等，不替它送 `/compact`，它切帳號後本來就要全價重讀。讀不出熱度 (transcript 讀不到) 的算冷。強制流程的 gate 在它自己的事件照常處理它 (spec E #115 的〈cache 冷了一律不等〉，#127)
  - 有送鍵目標：那個 session 的狀態檔記了 tmux 的 `mux` (部署前留下的 screen 紀錄不算)
  - context ≥ 200000：從 `~/.claude/projects/*/<sessionId>.jsonl` 算，算法同故事 6
- **一律要等的 `compacting`**：登記板上標成 `compacting` 不到 900 秒的 session，不論點名結果都要等，連已經死掉的也一樣。自己例外，所以一個 session 從不等自己的 `compacting` (測試列 `waiting-excludes-self-compacting`)。gate 的人數與 statusline 的清單都來自同一次點名，不會各算各的
- **cache 熱度**：熱到「transcript 的最新請求、`away_summary` 與 history 裡這個 session 最後一筆 `/btw` 三者最晚的時間」加 3600 秒
  - **transcript 的部分**：主對話最後一筆 api-request 與最後一筆 away_summary 取較晚的。api-request 指 `type` 為 `api-request`、`querySource` 為 `repl_main_thread`，或以 `repl_main_thread:` 開頭的紀錄 (設了 `outputStyle` 時值是 `repl_main_thread:outputStyle:<名稱>`)，而 `repl_main_thread_x` 這類只是前綴相同的不算。兩種都沒有時改用主對話最後一筆 assistant 紀錄的時間
  - **`/btw` 的部分**：`/btw` 的請求用的是主對話的 cache，卻不寫 transcript，只在送出請求之前 (請求失敗也一樣) 寫一行到 `~/.claude/history.jsonl` (設了 `CLAUDE_CONFIG_DIR` 時是那個目錄下的 `history.jsonl`)，欄位是 `display`、`pastedContents`、`timestamp` (毫秒)、`project`、`sessionId` (spec #92 在 2026-12-12 對 Claude Code 2.1.336 實測)。smart compact 從檔尾往前找 `sessionId` 是這個 session、`display` 以 `/btw` 開頭 (後面是空白或什麼都沒有)、`timestamp` 是大於 0 的數字的那一行。別的 session 的、欄位缺的、型別不對的、不是 JSON 的行都跳過，繼續往前找
  - **讀不到時**：history 檔不在、讀不到、沒有能用的 `/btw` 那一行時只看 transcript。三者都沒有就算冷的
  - **剩下多少**：cache 剩下的時間不超過 TTL 的 18% (1 小時是 648 秒，也就是 10.8 分鐘) 時叫做快冷掉，閒置的 session 這時不用等別人就被 nudge (見故事 11)
- **送鍵目標 `mux`**：計畫流程在每次 `SessionStart` (包括 compact 之後的那一次) 把自己的送鍵目標 (tmux 的 socket 與 pane) 寫進狀態檔，例如 `tmux /tmp/tmux-1000/default %3`。不在 tmux 裡、`claude -p`，或在 tmux pane 裡開的 screen 裡執行 claude (鍵會送進 screen 當下顯示的視窗) 時是空的，也就是沒有送鍵目標。別的 session 用 `sessionId` 找到這個狀態檔，就知道能不能替它送鍵、送到哪裡

### 登記板記下一輪的進度，只有拿到切換權的 gate 能切帳號

- **登記板**：`/tmp/claude-<uid>/smart-compact-round`，只在一輪進行中存在，一行一件事：
  - `started <epoch>`：這一輪開始的時間，沒有這一行就當成沒有登記板
  - `gen <值>`：這一輪自己的世代值 (pid、亂數與微秒時間)。刪登記板時只刪自己看到的那個 `gen`，所以舊的判斷不會刪掉別人剛建立的一輪
  - `checked <epoch>`：帳號可用時，上一次有 gate 問 helper 的 `planned` 查詢「這一輪還需要嗎」的時間。全機每 120 秒最多問一次
  - `forced <epoch>`：這一輪第一次有 gate 自己的問題 (不是 `planned` 查詢) 得到 `switch`、也就是發現目前帳號到了門檻的時間，在那個 gate 建立或加入登記板時寫入。只有帶著這一行的一輪適用故事 15 的〈窗口 reset 後只剩等使用者操作的 session 時，不切帳號直接放行〉
  - `failed <n,n>`：這一輪切換失敗的帳號
  - `switching <sessionId>:<pid> <epoch>`：拿著切換權的 gate 行程與它最後續期的時間
  - `session <sessionId> <state> <epoch>`：一個 session 這一輪的進度，`state` 是下面其中之一
    - `sent`：別的 session 替它送了 `/compact` (故事 11)
    - `compacting`：它的 `PreCompact` 寫的，誰發起的 compact 都算
    - `compacted`：它的 `PostCompact` 寫的，這一輪不再等它
    - `exempt`：使用者豁免了它
    - `skipped`：它這一輪不參與，不等它。gate 沒辦法替自己的 session 開始強制 compact 時把自己標成這個 (故事 10)，替別人送 `/compact` 時用 Ctrl+S 移不開對方的輸入框草稿 (按了之後框沒有變空) 也標成這個 (故事 11)。compact 失敗的 session 兩個流程都標成這個 (故事 7)。強制流程發現自己的 compact 失敗 (`compacting` 時主 agent 又跑了 tool) 時也把自己標成這個，免得這一輪等它的 `compacting` 900 秒。已經是 `compacting`、`compacted` 的不會被 gate 或 nudge 改成 `skipped`，compact 失敗是例外，因為那次 compact 已經結束
- **機器鎖**：`smart-compact-round.lock` 上的 `flock`，只在讀寫登記板的那一下拿著，process 死掉時 kernel 自動釋放。helper、點名、`cswap`、sleep 都在鎖外，也從不跟 session 的狀態鎖同時拿
- **切換權**：名單空了的 gate 在鎖底下寫 `switching`。只有在登記板還是它點名時那個 `gen`、沒有別人拿著不到 120 秒的切換權、也沒有別的 session 在 900 秒內標成 `compacting` 時才拿得到。同一個 session 的兩個 gate 行程 (例如 subagent 的 `PreToolUse` 與 `PostCompact`) 是兩個持有者
- **結束標記**：`/tmp/claude-<uid>/smart-compact-round.ended`，每刪一份登記板就換一個新值 (寫法跟 `gen` 一樣)，讓 gate 認出它等答案的期間有一輪結束了 (見故事的〈舊答案不會開新的一輪〉)
- **放行標記**：`/tmp/claude-<uid>/smart-compact-round.dissolved`，記最後一個因為只剩等使用者操作的 session 而不切帳號就結束的一輪的 `gen` (故事 15)。在刪登記板之前、同一把機器鎖底下寫入，寫不出來就不結束
- **名單檔**：`/tmp/claude-<uid>/smart-compact-round-list.<sessionId>`，在等名單的 gate 每一圈 (15 秒) 寫一次自己 session 的檔。第一行是 `<epoch> <登記板的 gen>`，之後每一行是一個還要等的 session (`sessionId`、專案、名稱、`status`、`waitingFor`)。只給 statusline 讀，`gen` 對不上或超過 35 秒 (兩圈加 5 秒) 沒更新就不算。名單檔跟登記板一樣用 `mktemp` 建立，權限是 0600，因為裡面有 sessionId、名稱與對話框的原因
- **`held`**：狀態檔的新欄位。一輪進行中，一個不屬於任何流程的 compact (使用者的 `/compact`、auto-compact、別的 session 送的) 結束時，強制流程把 phase 設成 `waiting`、`kind=forced`、`held=1`，`pc_pid` 是擋住它的 `PostCompact` hook (故事 14)。計畫流程自己的 `waiting` 現在也記 `pc_pid`，讓 `smart-compact unhold` 找得到要送訊號的程序

### 使用者在任何終端機用 `smart-compact` 指令介入一輪，在 session 裡用 `/smart-compact-skip` 讓每一輪都不等自己

- **`smart-compact`**：role 部署到 `~/.local/bin/smart-compact`，在任何終端機都能用，它不送鍵給任何 session
  - `status`：列出這台機器上的 session 與這一輪的登記板 (故事 18)
  - `exempt <session>`：豁免，也就是「這一輪別等它」
  - `unhold <session>`：讓被擋住的 session「別再等了」，對擋住它的 hook 送 SIGTERM
  - `<session>` 可以是使用者用 `/rename` 取的名稱、專案名稱 (目錄的最後一段)、claude 的 pid 或 sessionId。對不到任何 session 時印 `smart-compact: no session matches <session>`，對到好幾個時列出候選，兩種都以 2 結束
- **`/smart-compact-skip`**：在 session 裡下，這個窗口內每一輪都不等這個 session、不 nudge 它，計畫切換也取消 (故事 4、18)。以前在 session 裡豁免自己的 `/smart-compact-exempt` 只作用在當下一輪，已經由它取代而拿掉
- **zsh completion**：`~/.config/zsh/interactive/97-smart-compact-completion.zsh`，補全三個子指令，`exempt` 後面補這一輪還在等的 session，`unhold` 後面補被擋住的 session

### statusline 的第二行說 gate 在等什麼與在等誰，第三行說流程的 phase，切換失敗的帳號另起一行紅字

這一節與下面各故事說的「第二行」「第三行」是沒有紅字行與黃字行時的位置。紅字行與黃字行出現時插在第一行之後 (兩行都有時紅字在上)，原本的第二、三行往下移。

- **紅字行 `Couldn't switch to <email>, <email>`**：這一輪有切換失敗的帳號 (故事 16)，而且這個 session 在等名單 (包括 gate 因為名單而暫停) 或 phase 是 `waiting` 時顯示，列出全部失敗的帳號。email 從 cswap 的帳號清單對應，對不到的那個帳號寫 `account <編號>`，例如 `Couldn't switch to a@example.com, account 3`，清單讀不到時全部寫編號。清單裡有兩個帳號是同一個 email (不同組織) 時，email 後面接 ` (account <編號>)`。超過終端機寬度 (Claude Code 給的 `COLUMNS`) 減 4 欄 (Claude Code 在兩側留的空間) 時截掉並接 `…`，跟其他行被 Claude Code 截掉的樣子相同
- **黃字行 `Your message wasn't resent: your earlier unsent text is above it in the box`**：強制 compact 之後，被擋下的 prompt 因為框上方可能藏著暫存位放回來的內容 (暫存過的輸入框草稿或使用者自己的暫存草稿)而沒有自動送出時顯示 (〈由使用者的 prompt 觸發時 prompt 被擋下…〉的〈框太高〉)。使用者那時只看到框裡有自己的 prompt 卻沒被送出，這一行告訴他原因：上面還有之前沒送出的文字，要自己整理後再送。使用者下一次送出訊息 (背景程序完成這類交回來的訊息不算) 或這個 session 下一次 compact 開始時消失。截斷規則跟紅字行相同

- **第二行的用量 `<5 小時>/<7 天>`**：turn 進行中直接顯示 Claude Code 給的數字。閒置時那組數字停在最後一次回應，甚至可能是切帳號之前的，所以改用目前帳號在 cswap 與用量 hint 檔裡的數字。cswap 沒有這個帳號的任何讀數時，沿用 Claude Code 的數字並調暗
  - **取哪個數字**：某個窗口在檔案裡的 reset 時間跟 cswap 相同 (容許誤差 3 秒) 而且還沒到、檔案不比 cswap 那次抓取舊、百分比也不低於 cswap 的時候，顯示檔案的數字 (#184)，否則顯示 cswap 的。取較大而不取時間較新的，因為手上還是舊讀數的 session 重畫時，舊數字會拿到新的檔案時間。reset 時間已經過了的窗口顯示 0%，時間從 cswap 那次抓取起算
  - **`(… ago)` 與調暗**：每個數字有自己的時間，取自檔案的從檔案最後一次變動起算，取自 cswap 的從那次抓取起算，兩邊百分比一樣大時用較新的那個。任一個超過 3 分鐘，兩個就各標自己的 `(… ago)`，兩個時間寫出來一樣時只在後面標一次，而調暗的只有超過 3 分鐘的數字
  - **帳號狀態不是 ok 時** (例如 token 過期)：畫面用同一套規則跟 cswap 最後一次成功抓到的那筆讀數比，兩個數字一律調暗並標時間。gate 判斷帳號能不能用時則是只要檔案不比那次抓取舊就用檔案的數字，而計畫流程算預算用的讀數不套用檔案，所以兩者跟畫面的數字可能不同
  - **新窗口的數字可能出不來**：cswap 抓不到新用量的期間窗口 reset 了，新窗口的數字寫不進檔案，因為它的 reset 時間跟 cswap 記的舊窗口對不上，所以閒置畫面照舊是 0% 加 `(… ago)`，直到 cswap 抓到新讀數
  - **cswap 沒給的窗口沒有時間可標**：例如沒有 5 小時窗口的方案，那個窗口顯示 0%，調暗跟著另一個數字。兩個窗口都沒給時，超過 3 分鐘或帳號狀態不是 ok 就兩個一起調暗，後面標一次 cswap 抓取的時間
- **第二行的帳號名稱**：請求帳號的 cswap 別名，沒有別名就是 email，怎麼認見〈釘帳號時，請求用的帳號以 cswap 為準…〉
- **第二行的 context `<已用>/<窗口> (<百分比>%)`**：百分比直接用 Claude Code 給的 `context_window.used_percentage`，2.1.336 起是對 auto-compact 窗口的比例 (關掉 auto-compact 時是對完整窗口)，所以看得出離 auto-compact 還有多遠。Claude Code 不給窗口本身，所以 `<窗口>` 由 statusline 推算，讓它跟百分比用同一個分母，依序是：
  - auto-compact 關掉時 (`DISABLE_COMPACT` 或 `DISABLE_AUTO_COMPACT` 有值，或 `~/.claude/settings.json` 的 `autoCompactEnabled` 是 `false`) 用 `context_window_size`，因為這時百分比一律是對完整窗口，就算設了 `CLAUDE_CODE_AUTO_COMPACT_WINDOW` 也一樣。輸入沒有 `used_percentage` (舊版) 時也用 `context_window_size`
  - 設了 `CLAUDE_CODE_AUTO_COMPACT_WINDOW` 就用它
  - 百分比在 1 到 99 之間時用「已用 × 100 / 百分比」估計，而設定的 `autoCompactWindow` 或完整窗口四捨五入後得到同一個百分比時，就改用那個整數。設定的值先看 `modelSettings.<model key>`，再看最上層，model key 依序試 `model.id` 原樣、去掉結尾的 `[...]` (例如 `[1m]`)、再去掉結尾的 `-YYYYMMDD` 日期
  - 百分比是 0 或 100 (Claude Code 會把超過的壓在 100) 時估不出來，用設定的值，沒有就用完整窗口
  - 窗口不超過 `context_window_size`。managed、專案層的設定與 `--autocompact` 不讀
- **第二行的 `⏸  Paused, resuming in <時間>`**：helper 判斷帳號都用完 (`wait`) 時顯示，時間是最早 reset 的帳號加上 120 秒緩衝。gate 正在等的時候也會把預計恢復的時間寫進全機共用的 `/tmp/claude-<uid>/hwap-hold-until`，helper 已經說 `ok` 但緩衝還沒過完時，就從這個檔讀時間
- **第二行的 `⏸  Paused: waiting for N sessions to compact: <清單>`**：這個 session 的 gate 因為這一輪的名單上還有別的 session 而暫停時顯示，不論它自己 compact 過沒有 (phase 是不是 `waiting`)。它優先於 `resuming in`，因為這時沒有任何事會照時間恢復。清單最多列 3 個 session，每個是專案名稱，使用者取過名稱時接 ` (<名稱>)`，那個 session 卡在對話框時再接 `: <waitingFor>`，超過 3 個時最後接 `, +N more`。只有 1 個時是 `waiting for 1 session to compact`。資料來自自己的名單檔，gate 問到 `switch` 以外的回答 (例如改成等帳號 reset) 時就刪掉它，所以畫面馬上換成那個回答該有的文字
- **第三行**：有可讀的進度檔時格式是 `📋 <剩幾個單位> left · budget <預算> [<phase>]`，一個單位都還沒列時是 `? left`，列出的都做完或取消時是 `0 left`，後面可能接 ` pause` (還沒用到的 pause 旗標，`paused` 時不顯示)、` skip` (這個窗口的 skip，只在它對 statusline 讀的帳號與 hint 還有效時顯示)、` suppressed`、` · no auto-compact: no tmux` (變成橘色而且沒有 tmux)、` · waiting for a readable input box` (有程序正在等這個 session 的輸入框，見狀態檔的〈正在等輸入框的程序〉，`standby` 時也顯示)、` · input box check failed`。預算不超過 2 時，整行變成橘色粗體，例如 `📋 6 left · budget 2`。沒有進度檔時只在 phase 不是 `standby`，或有 pause 旗標、有效的 skip、正在等框的程序時顯示 `[<phase>]` 與旗標。`standby` 與 `waiting` 不加 phase 標籤
- **逾時的 phase**：直接顯示成 `standby`，不必等 hook 下次執行

phase `waiting` 有兩種，第二行的 Paused 文字就是分辨的方法：

- **等帳號**：compact 完之後，gate 在挑帳號或等目前帳號 reset。第二行是 `⏸  Paused, resuming in <時間>` (還在問 `planned` 的那一小段兩行都沒有字)
- **等其他 session**：compact 完之後，gate 在等這一輪名單上的 session compact。第二行是 `⏸  Paused: waiting for N sessions to compact: …`，全機共用的 hold 檔還有效時 (別的 gate 正在等帳號) 也一樣顯示名單，名單空了才換回 `resuming in` (測試列 `round-waiting-list-over-resuming`、`round-waiting-empty-list-resuming`)。被擋住 (`held=1`) 的 session 只有在擋住它的 hook 裡的 gate 正在等名單時才有這段文字 (見故事 14 的 statusline)。statusline 不另外標出 `held`，要用 `smart-compact status` 看 `smart compact` 欄的 `,held`

沒有進入 phase 的 gate (`PreToolUse`、`UserPromptSubmit`) 也可能在等這兩種東西，第二行的文字跟上面相同。另外 Claude Code 的 session 紀錄也有一個 `status` 叫 `waiting`，意思是卡在權限確認之類的對話框，跟上面的 phase 無關。它只出現在清單的 `: <waitingFor>` 與 `smart-compact status` 的 `Claude` 欄 (`waiting:<waitingFor>`)。

## 1. 沒人看著時，計畫切換等手上的單位做完才停下，compact 完自動接著做

情境是 session 跑在 tmux 裡，agent 照 problem-router 的流程做一組 ticket，每張開工時在進度檔列出要做的單位，再一個接一個做，使用者不在場，而這個 repo 的歷史已經有足夠的紀錄可以算預算。

**phase 變化**：`standby` → `armed` → `stopped` → `to-compact` → `compacting` → `waiting` → `continuing` → `standby`

1. **`standby`，記錄每個單位的用量**：大多數 `PostToolUse` 走快速路徑，讀一次狀態檔就結束。agent 用 `log.sh` 在進度檔加一列時，計畫流程從指令的文字找到這份檔，數出做完的單位。數量比歷史裡最新一筆多，就是完成了一個單位，這時問 helper 的 `current`，在歷史加一行，算出預算。statusline 第三行顯示例如 `📋 5 left · budget 7`
2. **預算 ≤ 2，statusline 警告**：第三行變成橘色粗體 (2 是 `SMART_COMPACT_WARN_UNITS`)。這只是顯示，「warn」不是一個 phase
3. **完成一個單位而預算 ≤ 1，進入 `armed`**：叫不叫停只在某個單位完成時判斷，列出、退回或取消單位不叫停。這時預算不超過 1 (`SMART_COMPACT_ARM_UNITS`)、找得到 tmux、suppress 不成立、這個窗口沒有下過 `/smart-compact-skip`，而且 context 已經達到 200000 token (故事 6)，phase 就變成 `armed`，記下 `armed_key`/`armed_win`/`armed_resets`。主 agent 的 `PostToolUse` 印出 `additionalContext`，內容是 `SMART_COMPACT_PAUSE_TEXT`，也就是「目前用量接近上限…請等正在跑的 subagent 與背景指令做完，自己做到一半的單位先做完…不要再派新的 subagent，也不要開始下一個單位」，並說正在做單位的 subagent 會在兩個單位之間收到停下的指示，它回報時就算還有單位沒做也先不要叫它接著做，等壓縮完、系統通知不用停下了，或系統叫你繼續，再用 `SendMessage` 叫同一個 subagent。指示的結尾要求完成後在最後一則訊息的最後一行單獨寫上 `[[STOP_FOR_COMPACT]]`，然後停止，停下之後又被叫醒時處理完一樣寫上標記再停下，以及停下時不要留著 subagent、shell、timer、monitor、`/loop`。指示最後寫明收到系統送的「繼續」之後怎麼判斷：有停在一半的 subagent，或進度檔裡有不用等使用者回答的單位或 ticket，就接著做，都沒有或剩下的都在等回答就繼續停著，並列出還沒回答的問題。這段放在停下指示而不是 `/compact` 的摘要指示裡，是因為預算恢復而沒有 compact 時系統也會直接送「繼續」。第三行顯示 `[armed]`。不擋下任何東西
4. **subagent 完成單位時，hook 直接請它停下**：subagent 用 `log.sh` 把一個單位標成做完，而流程因此進入 `armed`，或本來就在 `armed` 而沒有要取消 (包括預算落在兩個門檻之間，或算不出來)，這次 `PostToolUse` 直接對這個 subagent 印出 `SMART_COMPACT_SUBAGENT_PAUSE_TEXT`：不要開始下一個單位、不要再派 subagent，停下並回報做到哪裡、還剩哪些單位、有沒有沒 commit 的改動 (不需要為了停下而 commit)，回報裡寫明這是系統要求的暫停，壓縮完之後主 agent 會用 `SendMessage` 叫同一個 subagent 接著做。不能只靠主 agent 轉達，因為它在等 subagent 時沒有 tool call，收不到指示也傳不過去。主 agent 那一份暫停指示照舊排進 `pending_inject`，所以兩邊都會收到
   - **只有剛把單位標成做完的那次呼叫**：讀進度檔、寫 `todo` 或 `start` 列、把本來就是 `done` 的單位再寫一次都不算。做完的是哪一個單位從指令裡 `log.sh` 的參數認，不只比做完的數量，因為兩個 subagent 幾乎同時完成時，其中一個的數量可能已經被另一個的 hook 記走。參數看得出編號而看不出結果時 (例如結果放在變數裡)，看進度檔裡那個單位是不是剛變成 `done`，編號和結果都看不出時才退回比數量
   - **文字只進那個 subagent 的對話**：2.1.358 實測 (e2e 情境 `planned-sub-pause`、`planned-sub-pause-two`)，主 agent 收不到，所以這段文字不要求寫標記 (subagent 寫了也沒有作用)
   - **沒有單位的 subagent 不受影響**：例如只做 review 的 subagent 不會把單位標成做完，照常做到它自己結束
5. **`armed` 期間持續重新評估**：之後每完成一個單位，預算仍不超過 1 就再注入一次暫停指示，因為使用者的 prompt 或 compact 可能讓 agent 忘了。主 agent 的每個 tool call 也會用不呼叫 cswap 的方式 (請求帳號加上 statusline 寫的用量 hint 檔，讀不到 hint 時才問 helper 的 `current`) 看帳號或窗口的 reset 有沒有變，有變就重新算預算。預算超過 4 (`SMART_COMPACT_CANCEL_UNITS`，例如窗口 reset 了)，或 tmux 不見了，就回到 `standby` 並注入 `SMART_COMPACT_CANCEL_TEXT`，也就是「這次的 compact 已經取消，不需要停下了…」，並說因為這次暫停而停下、單位還沒做完的 subagent 要用 `SendMessage` 叫同一個接著做，之後才回報停下的也一樣。這段文字在主 agent 沒收到過暫停指示時也看得懂，因為 subagent 的 tool call 可能在主 agent 還沒收到暫停指示時就讓流程進入又離開 `armed`。預算是 2 到 4 時維持 `armed` 但不再注入
   - **`armed` 時取消叫停不送「繼續」**：取消只把 `SMART_COMPACT_CANCEL_TEXT` 交給主 agent，由下一次 tool call、叫醒它的回報或有標記的停止帶出。主 agent 正在等其他背景 subagent 時這些都沒有，所以已經依指示停下的 subagent，要等另一個 subagent 回報把主 agent 叫醒、收到取消指示之後才接著做
   - **nudge 代打的 compact 之後也不送**：別的 session 的 nudge (故事 11) 只打進 `status` 是 `idle` 或 `shell` 的 session，而有背景 subagent 在跑時是 `busy`，所以 `armed` 的 session 收到它時沒有 subagent 在跑。`PreCompact` 讓計畫流程接手回到 `standby`，取消指示不會排進去，這一輪結束後也不送「繼續」。先停下而單位還沒做完的 subagent，要等主 agent 被別的事叫醒 (背景指令結束、使用者打字、別的 session 傳來訊息) 才有機會被叫回來。nudge 的摘要指示要求保留待接續的是哪一個 subagent、停在哪裡、剩哪些單位，讓主 agent 之後叫得回它，但不叫 session 接著做
6. **agent 停下，`armed` → `stopped`**：`Stop` 事件時，`last_assistant_message` 最後一個非空行去掉空白後等於 `[[STOP_FOR_COMPACT]]`，而且 `background_tasks` 與 `session_crons` 都是 `[]`，phase 變成 `stopped`，第三行顯示 `[stopped]`，有 pause 旗標時改成進入 `paused` (故事 20)。少了標記或還有背景工作，就維持 `armed`

   取消的指示還沒送到，agent 就照原本的指示停下時，`Stop` hook 不讓它停，把取消的指示當場交給它，同一個回合接著做。需要這一條，是因為 subagent 的 tool call 算出要取消時，流程馬上回到 `standby`，而取消的指示要等主 agent 下一次呼叫 tool，或下一個回報叫醒它，才帶得出去。流程在主 agent 寫回答的途中才算出要取消的話，它可能寫上標記就停，兩者都還沒發生，這時它在等系統叫它繼續，而 `standby` 什麼都不會送，工作就停在那裡。所以 `standby` 還存著 `cancel` 時，計畫流程對有標記的 `Stop` 輸出 `additionalContext`，內容是 `SMART_COMPACT_CANCEL_TEXT`，Claude Code 收到就不結束回合，把它交給模型，畫面上顯示「Stop hook says: …」(2.1.358 實測，e2e 情境 `planned-cancel-queued-stop`)。取消是使用者在 `armed` 時下 `/smart-compact-skip` 造成的也一樣。回報在取消排進去之後才到達時，取消跟著回報送出，不必等到 `Stop` (e2e 情境 `planned-cancel-queued`、`planned-skip-queued`)。`Stop` 送出時：
   - **沒有標記時不送**：這種停止不是照指示停下，例如 agent 在問使用者問題，所以讓它停，取消留到下一次 tool call、下一次有標記的停止，或回報叫醒主 agent 的時候
   - **背景還有東西在跑也送**：進入 `stopped` 要求背景是空的，是因為 compact 會打斷它，而取消之後不會 compact。背景是不會結束的 server 或 timer 時，不送的話 agent 會一直停著
   - **只送一次**：先從狀態檔清掉 `cancel`，寫檔成功才送，所以 agent 馬上又停下時照常結束。不看 `Stop` 輸入的 `stop_hook_active`，因為別的 plugin 的 `Stop` hook 擋過一次之後它也是真
   - **別的 plugin 的 `Stop` hook**：它也擋時，兩邊的理由都會送到模型 (e2e 情境 `planned-cancel-queued-plugin`)。它回傳 `continue:false` 時回合照樣結束，取消的指示留在對話裡，跟下一則 prompt 一起送出 (2.1.358 實測)
   - **pause 旗標留給下一次計畫切換**：取消由 tool call 帶出時也是這樣，所以這裡不進入 `paused`
   - **回合沒有 `Stop` 就結束時取消留著**：使用者按 Esc 或 API 出錯時，流程停在 `standby`，取消一樣等下一次 tool call、有標記的停止，或回報叫醒主 agent 的時候 (2.1.358 實測)

   `stopped` 之後 agent 可能又開始一個回合。被別的 session 的訊息或 subagent 的回報叫醒時，看它做了什麼：
   - **呼叫了 tool** (`PostToolUse`)：它又在做事了，所以不論指令裡有沒有 `log.sh` 都當場重算一次預算，因為停下之後預算可能已經恢復。預算超過取消的門檻，或 tmux 不見了，就回到 `standby` 並注入取消的指示。否則 (包括預算落在兩個門檻之間，或算不出來) 退回 `armed`，這一回合結束時要再寫一次標記才會再進入 `stopped`，所以同一個 `PostToolUse` 再注入一次暫停指示，免得它忘了寫。一次只注入一則，這次 tool call 也完成了單位時也一樣。離開 `stopped` 是 subagent 的 tool call 造成的話，算出來的那一則存進 `pending_inject`，等主 agent 下一次 tool call 或被回報叫醒時帶出。代價是每次被叫醒之後的第一個 tool call 多問一次用量
   - **只回了文字**：回合結束時沒有背景工作就維持 `stopped` (有 pause 旗標時進入 `paused`)，有沒有標記都一樣，因為 agent 已經停下過一次，手上沒有做到一半的工作。少寫一次標記就退回 `armed` 的話，手上沒有單位的 owner 不會再收到暫停指示，工作就停在那裡，直到帳號到門檻 (e2e 情境 `planned-peer-message`)。還有背景工作，或 `Stop` 的輸入裡沒有這兩個欄位時，照舊退回 `armed`
   - **等待從這個回合結束重新算**：`/compact` 延到這之後使用者約 60 秒沒打字才送，所以訊息每隔不到 60 秒就來一則的話會一直往後延，延到帳號到門檻就由強制切換接手。回合本身跑超過 `stopped` 的逾時也不會讓流程放手 (故事 7)
   - **tool call 全部失敗的回合算成只回了文字**：Claude Code 不替失敗的 tool call 觸發 `PostToolUse` (2.1.358 實測)
   - **使用者在權限對話框拒絕 tool 並寫下理由，也算成只回了文字**：被拒絕的 tool 一樣沒有 `PostToolUse`，理由也不觸發 `UserPromptSubmit` (2.1.358 實測)，所以流程不知道使用者在場，之後約 60 秒沒打字就會 compact。還不想 compact 時，送出一則 prompt 或用 `/smart-compact-pause` 讓流程暫停

   使用者在輸入框用 `!` 跑指令時，Claude Code 也會讓 agent 回應指令的輸出，但是不觸發 `UserPromptSubmit` (2.1.358 實測)。這個回合不是訊息叫醒的，表示使用者在場，所以沒有標記就退回 `armed`，不會 compact (e2e 情境 `planned-bang`)。agent 在這個回合呼叫了 tool 時，一樣重算預算、退回 `armed` 或取消，但是不因為退回而再注入暫停指示，因為 agent 收到就會再寫標記，使用者還在看的對話之後就會被 compact。這次 tool call 完成了單位而預算不超過叫停的門檻時，照步驟 5 注入。使用者先用 Esc 中斷被叫醒的回合再用 `!` 也一樣：Esc 不觸發任何 hook，所以流程不知道那個回合已經結束，但是 `!` 的回合帶著另一個 `prompt_id`，跟 `woken` 對不上 (e2e 情境 `planned-esc-bang`)。`stopped` 已經逾時的話照樣回到 `standby` 並設 suppress (故事 4、7)
7. **使用者離開約 60 秒，`stopped` → `to-compact`**：Claude Code 在回應結束、使用者約 60 秒沒打字時發出 `Notification` (`notification_type` 是 `idle_prompt`)。計畫流程先問 helper 的 `current`、`accounts` 算預算，最後才檢查輸入框 (讓檢查與送鍵之間沒有慢的步驟)。框是 `empty` 或 `placeholder` 時，phase 變成 `to-compact`，打入 `/compact ` 加上 `SMART_COMPACT_PLANNED_COMPACT_TEXT`，等框顯示出那段文字才按 Enter (見〈打完字，等框顯示出那段文字才按 Enter〉)。框是 `draft` 或 `queued` 時進入 `paused`，看不懂時讓使用者接手，pane 停在 tmux 的 copy mode 時先等使用者離開 (故事 4)。這段摘要指示要求保留這幾個單位發現的事、完成了什麼、還在背景執行的 subagent 與 shell、每一個還在等使用者回答的問題，以及因為這次暫停而停下、等著接續的 subagent 是哪一個 (能給 `SendMessage` 用的名稱或 id)、停在哪個單位、還剩哪些單位 (compact 之後叫同一個接著做)，並說 compact 之後先讀進度檔再接著做，不用先回報。第三行顯示 `[to-compact]`。如果這時預算已經超過取消的門檻 (窗口在等待期間 reset 了)，就不 compact，phase 改成 `continuing` 並直接打入「繼續」
8. **compact 開始，`to-compact` → `compacting`**：`PreCompact` 的 `trigger` 是 `manual` 時，計畫流程認定是自己送的 `/compact`，phase 變成 `compacting`，第三行顯示 `[compacting]`
9. **compact 完，`compacting` → `waiting`，挑帳號**：`PostCompact` 把 phase 改成 `waiting` (第三行沒有標籤)，然後問 helper 的 `planned`。helper 只在最好的候選帳號的資料不超過 660 秒、分數是目前帳號的 1.2 倍以上時回 `switch <n>`，分數是兩個窗口中較小的 `(100 − 百分比) × 方案倍數`。hook 執行 `cswap switch <n>`，再用 `accounts` 確認真的換過去了，失敗的帳號放進排除名單，改問下一個候選。`stay` 或錯誤就不切。這台機器上還有別的 session 要 compact 時，`switch <n>` 不會當場切，而是開始一輪 (或加入已經在進行的一輪)，等它們都 compact 完才切，見故事 9
10. **gate 確認帳號能用**：接著呼叫 gate。目前帳號能用就立刻通過，不再看預算 (B4 拿掉了 compact 後等預算的行為)。目前帳號已經用完而有別的帳號能用就切過去，全部用完就睡到最早的 reset (第二行出現 `⏸  Paused, resuming in …`，見故事 8)
11. **打入「繼續」，`waiting` → `continuing`**：再檢查一次輸入框，是 `empty` 或 `placeholder` 才把 phase 改成 `continuing` 並打入 `繼續`，一樣等框顯示出它才按 Enter。框不是空的時讓使用者接手，使用者自己 compact 的那一次不送 (故事 4、20)。第三行顯示 `[continuing]`
12. **「繼續」送達，`continuing` → `standby`**：`UserPromptSubmit` 的 `prompt` 剛好是 `繼續`，而 phase 是 `continuing`，計畫流程把它當成自己的訊息，回到 `standby` 並清掉 suppress。agent 依摘要接著做下一個單位

compact 後的 context 大約還有 83k 到 133k (system prompt、tool 定義、skill 清單都在)，低於 200000，所以下一個單位完成時，即使預算仍不超過叫停的門檻，也不會馬上又進入 `armed`。context 再長到 200000 以上才會開始下一次計畫切換。這是 B4、B5 為了避免「每完成一個單位就 compact 一次」而加上的保護 (測試列 `b4-loop-guard`)。

### 整條路由 e2e 情境 `planned-from-empty` 從空的狀態走一次

其他計畫切換的 e2e 情境從寫好的歷史或狀態起步，所以看不出進度檔、歷史與 phase 接不接得起來。`planned-from-empty` 用真的 Claude Code 接假的 Messages API，狀態檔與歷史一列都不寫，只控制外面的世界：假 API 回什麼、假 cswap 報多少用量、打哪一句話。主 agent 先用 `log.sh` 列出 6 個單位，自己做 2 個，再派一個 subagent 做下去。每個單位讓目前帳號的 5 小時用量多 15%，從 20% 開始，情境在每一步停住讀 statusline 第三行：

| 走到哪裡 | 第三行 | 顏色 |
| --- | --- | --- |
| 列出單位 | `📋 6 left · budget ?` | 一般 |
| 做完第 1 個 | `📋 5 left · budget ?` | 一般 |
| 做完第 2 個 | `📋 4 left · budget 3` | 一般 |
| subagent 做完第 3 個 | `📋 3 left · budget 2` | 橘色 |
| subagent 做完第 4 個 | `📋 2 left · budget 1 [armed]` | 橘色 |
| 主 agent 寫標記停下 | `📋 2 left · budget 1 [stopped]` | 橘色 |
| compact 中 | `📋 2 left · budget 1 [compacting]` | 橘色 |
| 換到帳號 2 並送出「繼續」 | `📋 2 left · budget 6` | 一般 |
| 同一個 subagent 做完第 5 個 | `📋 1 left · budget 5` | 一般 |

它另外檢查這些事情的先後與次數：停下的指示先到做完單位的 subagent，主 agent 那一份跟著它的回報送到，主 agent 停下後只 compact 一次，compact 完才換帳號並送「繼續」，之後同一個 subagent 接著做。換帳號後主 agent 不能再收到停下的指示或取消的通知。用量歷史也逐列比對：同一個帳號的第一列只是基準，之後每一列的 5 小時消耗都是 15%，subagent 寫的第 3、4 個單位也一樣。compact 之後假 API 仍然回報 context 有 210000 token，所以沒有馬上又停下，靠的是換帳號後預算回到門檻以上。

表裡最後兩行沒有 phase 標籤，而 hook 還沒寫好 phase 時重畫的畫面也沒有，所以光看第三行分不出流程結束了沒有。因此情境在「繼續」送出後與結束時各讀一次狀態檔，確認流程回到 `standby`，沒有排著要給 agent 的文字，也沒有 suppress。另外，裝了 role 的 statusline 的情境 (這一個、`planned-small-window` 與 `forced-small-window`) 都把它改成每 3 秒重跑一次 (role 裝的是 1 秒)，因為到下一次重跑時還沒畫完的那一次會被 Claude Code 中止，在 CPU 很慢的機器上第三行就一直不出現。

它證明不到的事：

- **model 會不會照做**：回答全部照腳本走，所以「先讀進度檔，再叫同一個 subagent」是腳本寫的。情境只證明 `/compact` 的指示帶著要先讀進度檔的話，以及照著做的時候整條路走得通
- **門檻在真的帳號上夠不夠**：用量是假 cswap 報的，一個單位用掉多少由情境決定，切換帳號也只是假 cswap 改一個欄位
- **其他走法**：它只走一個 session、一個 subagent、tmux 的這一條路。兩個 subagent 同時做單位、pause、skip、copy mode 由別的 e2e 情境與 `tests/` 裡的列負責

## 2. 帳號在工作做到一半時到門檻，強制切換在下一個 tool 事件就停下

情境是主 agent 正在工作，目前帳號的 5 小時窗口到了 95% (或 7 天窗口到了 98%)，而有別的帳號可以用。

**phase 變化**：`standby` → `queued` → `stopping` → `compacting` → `waiting` → `standby`

1. **gate 發現要切換**：主 agent 下一次 `PreToolUse` 時，強制流程呼叫 gate，並要求它先別切 (`defer`)。helper 回 `switch <n>`，gate 回傳 5
2. **檢查能不能先 compact**：全部成立才啟動流程。context 達到 200000 (故事 6)、找得到 tmux、計畫流程的 phase 是 `standby`、`armed`、`stopped` 或 `paused`、輸入框是 `empty` 或 `placeholder`，或者框裡是輸入框草稿 (見下面〈框裡有輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿讓 hook 擋下〉)。框上方有使用者排隊的訊息時也一樣啟動 (見下面〈有排隊的訊息時照常排 `/compact`〉)，輸入框看不懂時也啟動，只是 `/compact` 晚一點才打 (見下面〈輸入框看不懂時照常要求停下，等框看得懂才打 `/compact`〉)。任一項不成立就再呼叫一次不帶 `defer` 的 gate，當場 `cswap switch`，沒有 compact 也沒有流程。有別的 session 要 compact 時這裡不當場切，而是把自己記成 `skipped` 並暫停到它們 compact 完 (故事 10 的 C)
3. **`standby` → `queued`**：持鎖寫入 `phase=queued kind=forced interrupted=1`，然後打入 `/compact ` 加上 `SMART_COMPACT_FORCED_COMPACT_TEXT`，打完等框顯示出它才按 Enter (見〈打完字，等框顯示出那段文字才按 Enter〉)。Claude Code 會把這個 `/compact` 排隊，等這個回合結束才執行，不會插在兩個 tool call 之間 (2026-11-19 的 spike 實測)。這個 `PreToolUse` 印出 `additionalContext`，內容是 `SMART_COMPACT_STOP_TEXT`，也就是「帳號用量已到上限…這個工具呼叫或這則訊息處理完就立刻停下，不要再呼叫任何工具…背景的 subagent 與 shell 可以繼續跑…compact 之後系統會叫你繼續」。這個 tool call 本身照常執行，不會被擋。第三行顯示 `[queued]`
4. **`queued` 期間一律放行**：之後的 `PreToolUse`、`UserPromptSubmit` 不跑 gate，也不再送第二次 `/compact`。`UserPromptSubmit` 另外記下 `ahead=1` (見下面〈有排隊的訊息時照常排 `/compact`〉)。`queued` 沒有逾時，因為一個很長的 tool call 可以讓這個回合拖很久
5. **主 agent 結束這個回合，`queued` → `stopping`**：`Stop` 事件時，強制流程不看標記，直接改成 `stopping`，第三行顯示 `[stopping]`。它也寫下 `turn_stop`，給 statusline 算回合時間。啟動時有排隊的訊息 (`ahead=1`) 時例外，見下面〈有排隊的訊息時照常排 `/compact`〉
6. **compact 開始，`stopping` → `compacting`**：排隊的 `/compact` 約 0.1 秒後執行，`PreCompact` 把 phase 改成 `compacting`。`trigger` 是 `manual` 或 `auto` 都算數，因為不管是誰發起的，compact 的效果一樣
7. **compact 完，`compacting` → `waiting`**：`PostCompact` 記下自己的 PID 到 `pc_pid`，再呼叫一次 gate，這次不帶 `defer`，所以 helper 說 `switch <n>` 就當場切換並確認。全部帳號都用完時就在這裡等 (第二行出現 `⏸  Paused`)。挑帳號用的是 gate 的規則 (分數最高的可用帳號，不看資料新舊)，不是計畫流程的 `planned` 查詢。有別的 session 還要 compact 時，這裡先等它們 (故事 10)，gate 放行之後如果還有一輪在進行，也先擋到那一輪結束才做步驟 8 (故事 14)
8. **回到 `standby`，送「繼續」**：先把 phase 寫回 `standby`，讓接下來打入的文字不會撞到進行中的流程。因為 `interrupted=1`，輸入框是 `empty` 或 `placeholder` 時打入 `繼續`。框裡有輸入框草稿時也送，做法見下面〈compact 之後，框裡有輸入框草稿時照樣送「繼續」〉，而輸入框草稿是用 Ctrl+S 暫存的話，要等它回來才知道框是不是空的，所以這一步改由背景程序做 (見〈compact 之後，被暫存的輸入框草稿由背景程序等它回來再比對…〉)。這個「繼續」經過計畫流程的 `UserPromptSubmit` 時，phase 已經是 `standby`，所以只當成一般 prompt，`dirty` 加 1。步驟 7 等待的期間使用者送出了 prompt 時，這一步改送回那則 prompt，不送「繼續」(故事 4 的〈強制切換期間的 prompt 在 compact 前照常送出，在等待時被擋下保存，等待結束後送回〉)

### 框裡有輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿讓 hook 擋下

步驟 2 遇到框是 `draft` (使用者還沒送出的輸入框草稿) 時，強制流程看框上方有沒有暫存提示 (`draft stashed`) 決定做法。Claude Code 的 Ctrl+S 是只有一格的暫存位：框裡有字時按下去，字移進暫存位 (原本的暫存草稿被蓋掉)、框變空，框是空的時按下去把暫存草稿叫回框裡，而每一次被接受的送出都會把暫存草稿放回框裡 (閒著時在送出當下，忙著時排隊的一般文字等它的 hook 放行之後、排隊的 `/compact` 在排隊當下。被擋下的 prompt 不會，排在輸入框草稿的 hook 後面、沒有回合在跑的 `/compact` 也不會)。

- **沒有暫存提示 (暫存位空著)**：截下框裡每一行存進 `smart-compact-draft` (`mode=stash`)，送一次 Ctrl+S，確認框在 1 秒內變成 `empty` 或 `placeholder` 才打 `/compact`，打完等框顯示出它才按 Enter。框的內容超出畫面 (邊框上有 `↑ N more` 或 `↓ N more`) 或有 `[Pasted text …]` 時照樣按，只是存下的行不是完整原文 (`readable=0`)，之後不比對
- **有暫存提示 (暫存位被占用)**：再按 Ctrl+S 會蓋掉使用者的暫存草稿，所以改成替使用者送出輸入框草稿，由 hook 擋下 (見下面〈送出輸入框草稿分七步，每一步先看框再按下一個鍵〉)。輸入框草稿裡有 `[Pasted text …]`、`[...Truncated text …]`、圖片 (`[Image #N]`)，或超出框的高度都照樣送，因為 Claude Code 擋下時會原樣放回 (spec F 的實測)。`smart-compact-draft` 只寫 `mode=send`，compact 之後沒有東西要比對，但被擋下的 prompt 遇到框上面有藏起來的列時不送 (見〈由使用者的 prompt 觸發時…〉的框太高)，因為使用者的暫存草稿可能接在它前面
- **暫存位被占用而輸入框草稿以 `/` 開頭** (去掉空白與換行之後的第一個字)：按 Enter 會把它當成指令執行 (`/clear` 會清掉對話，內建指令不經過 `UserPromptSubmit`)，被擋下的 slash command 也不會放回框裡，所以不送，當成看不懂的框，交給下面〈輸入框看不懂時照常要求停下，等框看得懂才打 `/compact`〉的背景程序等使用者改掉
- **暫存位被占用而輸入框草稿的開頭跟 handback 一樣** (例如使用者貼上別的 session 傳來的訊息原文來問)：hook 只看得到 prompt 的內容，分不出它是使用者的輸入框草稿，還是剛好同時送達的真 handback，而擋下真的 handback 會遺失內容，所以 hook 會放行，輸入框草稿就送給 model 了。控制端因此在按 Enter 之前用 hook 的同一個判斷 (`__is_handback`) 先看，一樣就不送，做法跟以 `/` 開頭時相同，輸入框草稿原樣留在框裡。開頭有空白或換行時 hook 也收得到那些空白，不會認成 handback，所以照常送出、由 hook 擋下。折疊成 `[Pasted text …]` 的貼上也照常送，因為 hook 收到的原文包在 `<pasted_content>` 裡 (都在 2.1.353 與 2.1.358 實測)。窄視窗把開頭折成幾列時，折行處有沒有空白看不出來，所以用兩種讀法各比一次 (折行處全都有空白，或全都沒有)，其中一種像 handback 就不送。開頭有的地方在空白處折行、有的在字中間折行時，兩種讀法都對不上，輸入框草稿就照送，hook 也會放行給 model。2.1.358 用 `<cross-session-message` 開頭的輸入框草稿試過，只有視窗寬 21 與 22 欄時會這樣 (18、20、23 到 28、40、100 欄都認得出來)
- **暫存位被占用而輸入框草稿超出框高度、第一列捲出畫面** (上橫線是 `↑ N more`)：Claude Code 沒有跳到輸入框草稿開頭的鍵 (`docs/superpowers/spikes/2026-12-20-input-jump-to-start.md`)，所以照 `↑ N`、框的列數與游標所在的列算出要按幾次 Up，剛好移到第一列 (在第一列多按 Up 可能叫出歷史紀錄，所以不多按，超過 40 列時每 40 個鍵重看一次畫面再算剩下的)，讀這時看得到的列，再按 Down 移回原來那一列，原本在行尾而沒回到行尾就再按 Ctrl+E (2.1.353 實測，Up/Down 會記住原本的欄，移回時欄與捲動位置都回到原樣)。移之前畫面要相隔 0.3 秒讀兩次都一樣，使用者正在打字時一個鍵都不按，因為字會落在游標移到的那一列。移完要框上方不再有 `↑`、總列數沒變，移回後輸入框草稿要跟原本一樣 (總列數相同、兩次都看得到的列一字不差，不比游標的欄與捲動位置)，才採信讀到的結果，否則跟 pane 的鎖被別人拿著時一樣當成看不懂的框。第一列是 `[Pasted text …]` 而貼上的原文以 `/` 開頭時，Claude Code 把它當成一般 prompt (原文包在 `<pasted_content>` 裡) 送出，不當成指令 (2.1.353 實測)，所以照樣送。讀到不能送 (以 `/` 開頭，或開頭跟 handback 一樣)、超出框高度的輸入框草稿時記下畫面的樣子，60 秒內畫面一樣就不再移游標重讀 (`SMART_COMPACT_SLASH_MARK_SEC`)，免得背景程序每隔幾秒就移一次游標。送出前 (七步的第 1 步) 會再確認一次
- **對話框開著** (`dialog`)：Ctrl+S 會讓對話框拿到焦點，打的字也會被丟掉，所以什麼都不送，hook 每 `SMART_COMPACT_BOX_POLL_SEC` 秒重看一次，等對話框關掉再照上面的規則做，claude 結束了就放棄
- **有排隊的訊息** (`queued`)：見下面〈有排隊的訊息時照常排 `/compact`〉。框上方的 `Queued` 行不影響這裡的判斷，框裡是 `Press up to edit queued messages` 時當成空的，框裡有輸入框草稿時照上面的規則做。送出輸入框草稿時也照送 (沿用 #106)，因為排隊訊息的 `UserPromptSubmit` 在它按 Enter 時就跑完了，不會被當成輸入框草稿擋下，而 `/compact` 排在兩者後面，`ahead=1` (測試列 `send-queued-ahead`)

Ctrl+S 之後框沒有變空 (例如 2.1.336 在權限對話框開著時 Ctrl+S 不作用，或者對話框正好在這時跳出來)，就照不能啟動的規則直接切帳號，不打 `/compact`。`/compact` 打進框裡卻一直沒顯示完整 (等滿 120 秒) 或 Enter 沒送到時也一樣直接切帳號，stderr 說明輸入框草稿在暫存位、存下的行在 `smart-compact-draft` (空框時說 `/compact` 可能還在框裡)。存下輸入框草稿之後、送 Ctrl+S 之前使用者又打了字的話，Ctrl+S 暫存的是新的內容，之後比對的結果就是「不同」。

#### 送出輸入框草稿分七步，每一步先看框再按下一個鍵

控制端 (按鍵的那一方，強制流程、nudge 與 compact 後送「繼續」照同一套步驟送) 每一步都先看框再決定，每次輪詢與穩定判斷的間隔是 `SMART_COMPACT_SEND_POLL_SEC` (0.05 秒)，「穩定」是連續兩次讀到一樣。框的比較用去掉空白的文字，`Press up to edit queued messages` 當成空的。不在框裡顯示 spinner。

1. **讀一次框**：確認是 `draft`，不需要讀完整的輸入框草稿。同一個 session 有另一個送出正在進行，或輸入框草稿以 `/` 開頭、開頭跟 handback 一樣時不按任何鍵。強制流程遇到這種情況會重看框、重新決定做法，最多 4 次
2. **寫下記號，按 Enter**：記號是 session 目錄的 `smart-compact-send-mark`，內容是 `<控制端 pid> <它的啟動時間> <寫下的時間>`。輸入框草稿的 `UserPromptSubmit` 開始並等待
3. **等框已經不是送出前的輸入框草稿，而且穩定**：以「框變了」當起點，不以「hook 已經開始」當起點，因為 CPU 忙的時候畫面可能比 hook 晚更新。框裡有字而暫存提示還在時不算成立，見下面〈不符預期時暫停〉
4. **框裡有東西才按 Ctrl+S，確認框變空**：閒著時 Claude Code 在送出的當下把暫存草稿叫回框裡，這一下把它存回去。框是空的 (忙著時暫存草稿不會回來) 就不按，因為這時按會把暫存草稿叫出來
5. **等 hook 拿走記號、框是空的，打 `/compact …`，確認框剛好是它才按 Enter**：`/compact` 顯示 `Queued`，等輸入框草稿的 hook 回應之後才執行
6. **等框不再是 `/compact` 並穩定，框裡有東西就再按一次 Ctrl+S，確認框變空**：送出 `/compact` 也會叫回暫存草稿，這一步把它存回去。框裡有字而暫存提示還在時同第 3 步。這一步什麼時候算成立、什麼時候才按 Ctrl+S，見下面〈第 6 步只在確定框裡是暫存草稿時才按 Ctrl+S〉
7. **確認框是空的，寫下放行檔** (`smart-compact-send-release`)：hook 回 block，Claude Code 把輸入框草稿放回空的框裡，排隊的 `/compact` 接著執行 (忙著時等回合結束)

整段中位數約 0.6 秒，CPU 爭用時約 1.1 秒 (spec F 的實測)。

##### 第 6 步只在確定框裡是暫存草稿時才按 Ctrl+S

第 6 步的 Ctrl+S 只在能確定框裡就是暫存草稿時才按，因為按錯會蓋掉暫存草稿，不按最多讓輸入框草稿接在它下面。

框還沒變成暫存草稿的樣子時，這一步不算成立：

- **送的是「繼續」而被擋下**：框一直是「繼續」，這一步不會成立，所以不會把「繼續」存進暫存位
- **送的是一般文字 (「繼續」)，框是空的而暫存提示還在**：回合進行中排隊的一般文字要等自己的 hook 放行才把暫存草稿叫回框裡 (2.1.353 約 0.1 秒)，太早放行的話輸入框草稿會接在隨後叫回的暫存草稿下面。`/compact` 不等，因為沒有回合在跑時，排在輸入框草稿的 hook 後面的 `/compact` 不會叫回暫存草稿

一般文字送出後暫存草稿可能一直不回來 (框是空的，不論暫存提示在不在，因為提示可能暫時被蓋住；或框裡有使用者剛打的字而暫存提示還在)。compact 後送「繼續」時，控制端用下面〈暫存位空著〉同一套條件決定不再等：Enter 之後至少 `SMART_COMPACT_CONT_SETTLE_SEC`、「繼續」的 `UserPromptSubmit` hook 都結束、框靜止 1 秒。條件成立後這一步就算完成、不按 Ctrl+S，因為暫存草稿已經在暫存位，正是這一步要的結果。等這個條件的這幾秒不算暫停，因為「繼續」已經送出，只是在確認暫存草稿不會回來，所以 `smart-compact status` 不會短暫顯示「繼續」送不出去。nudge 只送 `/compact`，走不到這種等待。

框裡最後出現沒有提示的字時，那段字可能是回來的暫存草稿，也可能是使用者在提示被蓋住時打的字。這一步看過「框空、沒有提示」或「框裡有字、提示還在」，或看框時看到對話框或讀不懂的框，這份文件叫做**看過不準的樣子**，因為這些樣子表示提示可能被蓋住過。tmux 的 copy mode 造成的讀不懂不算，因為 copy mode 裡鍵盤被 tmux 接走，使用者打不進框 (用 tmux 的貼上 `paste-buffer` 仍然可能寫進框，跟在兩次看框之間打字同樣少見)。

看過不準的樣子的話，按 Ctrl+S 前先每 0.5 秒重看提示，最多 2 秒 (跟收尾同樣的秒數)。重看時框空了或提示出現，就回去重新等上面那個不再等的條件。一直是沒有提示的字時，照下面的規則決定按不按：

- **第 4 步完整讀到暫存草稿** (閒著，送出輸入框草稿的當下暫存草稿回到框裡；完整是指沒有超出框高、沒有佔位符)：不論有沒有看過不準的樣子，都跟它逐列比對，一字不差才按
- **第 4 步沒有完整讀到暫存草稿、也沒看過不準的樣子** (忙著，暫存草稿在「繼續」的 hook 放行後才回來；或草稿超出框高、有佔位符、讀不到)：「框空、提示還在」一步變成「有字、沒有提示」就當成它回來了、照常按，因為叫回會同時填框並清掉提示，而要求確定的話每次這樣的送出都會讓輸入框草稿接在暫存草稿下面
- **第 4 步沒有完整讀到暫存草稿，又看過不準的樣子**：沒有完整的暫存草稿可比對，不按

不按的時候，說明請使用者先把框裡全部複製到安全的地方再判斷，因為那段字可能就是唯一一份暫存草稿。剩下的風險只在提示被蓋住與使用者打字或貼上落在同一個 0.05 秒的看框間隔內。

在 copy mode 裡等的步驟每 0.05 秒問一次 tmux 的 copy mode 狀態 (不截畫面)，不放慢成暫停時的 0.5 秒，問到已經離開就在同一輪看框，所以使用者離開 copy mode 之後 0.05 秒內就會看到框。

沒有按 Ctrl+S 而框裡有使用者的字時，輸入框草稿接在它後面放回。說明寫出這次輸入框草稿的備份位置 (hook 把備份路徑跟這次送出的記號一起寫進 session 目錄的 `smart-compact-send-backup`，這次沒寫成備份時說明照實寫沒有，不拿舊的備份充數)，並提醒先把框裡的全部內容剪下到別處 (讓框變空) 再在空框按 Ctrl+S，因為送出會連輸入框草稿一起送、只複製不清空的話 Ctrl+S 會把框裡的字存進暫存位、蓋掉暫存草稿。

##### 由 prompt 或 handback 觸發時交給背景程序

2.1.353 實測 (`docs/superpowers/spikes/2026-12-21-continue-recheck.md` 第 4 條)，閒著時一則 prompt 的 `UserPromptSubmit` hook 在跑，下一則的 hook 等它結束才開始，而回合進行中送出的 prompt，hook 在 Enter 時就開始，兩個同時跑。`PostCompact` 的 hook 在跑時，輸入框草稿的 hook 也等它結束才開始。#133 的 e2e 在 2.1.346 也看到同樣的事：handback 的 `UserPromptSubmit` hook 當控制端時，輸入框草稿的 hook 在那個 hook 結束之前都沒有開始，輸入框草稿一直排在佇列裡。由 `UserPromptSubmit` 啟動的流程因此不在 hook 裡送，照〈輸入框看不懂時照常要求停下，等框看得懂才打 `/compact`〉開等框的背景程序，它等 hook 結束後馬上看框 (不先等 `SMART_COMPACT_BOX_POLL_SEC`)，再照這七步送。這段期間狀態檔記著背景程序在等框，所以 `smart-compact status` 會短暫顯示「看不懂輸入框，無法送指令」，statusline 也顯示 ` · waiting for a readable input box`。由 `PreToolUse` 啟動時 hook 本身就是控制端，輸入框草稿的 hook 照常在按 Enter 時開始。

##### 不符預期時暫停

任何一步看到對話框或看不懂的框 (`unsure`)，或者超過 `SMART_COMPACT_SEND_GRACE_SEC` (1 秒) 還沒等到這一步預期的框，就不按下一個鍵，改成每 `SMART_COMPACT_SEND_PAUSE_POLL_SEC` (0.5 秒) 重看一次，等框回到這一步預期的狀態再繼續。暫停期間強制流程在狀態檔記下自己正在等框，所以 `smart-compact status` 跟等框的背景程序一樣顯示「看不懂輸入框，無法送指令」，statusline 也顯示 ` · waiting for a readable input box`，繼續時清掉 (在背景程序裡記的本來就是背景程序自己，不動)。不另外偵測使用者是不是在打字，因為整段只有約 0.6 秒，但按 Ctrl+S 之前一定確認暫存提示已經不見：框裡有字而提示還在，代表暫存位沒有被叫空，框裡是使用者剛打的字，這時按 Ctrl+S 會把它存進暫存位、蓋掉暫存草稿，所以照暫停處理 (等框變空，或逾時後輸入框草稿接在使用者的字後面放回)。提示被通知列蓋住而看不到時照樣按。暫存草稿跟輸入框草稿一字不差 (只差空白也算) 時第 3 步永遠不成立，就照暫停與下面的逾時處理。

##### hook 端：記號之後第一則不是 handback 的 prompt 就擋下，等控制端放行

entry hook 在 `UserPromptSubmit` 分派給兩個流程之前，先看這則 prompt 是不是控制端送出的輸入框草稿：

- **記號之後第一則不是 handback 的 prompt 就是輸入框草稿**：把記號改名成 `smart-compact-send-taken` (兩個 hook 同時到時只有一個改名成功)，整份 payload (prompt 與 `attachments` 的圖檔路徑) 存成 session 目錄的 `smart-compact-draft-sent.<時間>.XXXXXX.json` (0600) 當備份，不自動打回，只在放回失敗時讓使用者找得到。兩個流程都不會看到這則 prompt，所以它不算使用者說話、不開回合，也不會被存成要重送的 prompt。不拿畫面讀到的文字跟 prompt 比對，因為控制端按下的 Enter 送出的一定是框裡的內容
- **handback 一律放行，不拿走記號**：handback (四種開頭見〈由 handback 觸發時不擋，只要求停下〉) 被擋下會被 Claude Code 直接丟掉
- **等放行檔**：放行檔的內容跟記號一樣才算。控制端程序不在了、entry 收到 TERM 或 HUP，或者等滿 `SMART_COMPACT_SEND_WAIT_SEC` (120 秒，Claude Code 給 `UserPromptSubmit` 的 timeout 長得多，所以逾時由這裡決定) 時也一樣 block，輸入框草稿絕不送出。block 時給使用者看的理由是「smart compact 正在自動送出 /compact 或「繼續」，這段輸入框草稿沒有送給 model，已經原樣放回輸入框。」 (送 `/compact` 與送「繼續」共用這一句)。逾時時輸入框草稿可能跟還在框裡的暫存草稿接在一起，中間隔一個換行
- **過期的記號**：沒有放行檔、控制端程序也不在，而且寫下超過 `SMART_COMPACT_SEND_WAIT_SEC` 的記號才算過期，直接刪掉，那則 prompt 照兩個流程的規則處理，所以 Enter 沒有變成 prompt 時留下的記號不會擋到很久以後真正要送的 prompt。例外是控制端在按下輸入框草稿的 Enter 之前，會先另外記下「這次要按 Enter 了」：控制端按完 Enter 之後、寫放行檔之前就被強制結束，而輸入框草稿的 hook 又晚到記號過期才啟動時，這則 prompt 可能就是輸入框草稿，所以照有放行檔的情況擋下，留下備份，並在 `smart-compact-restore.log` 記一行。這筆「已按 Enter」的記錄跟放行檔一樣，只在寫下後 `SMART_COMPACT_SEND_RELEASE_TTL_SEC` (10 分鐘) 內有效，超過就跟記號一起清掉。記錄還有效、記號也還沒被 hook 拿走時，同一個 pane 不開始新的送出 (照送不出去處理)，因為晚到的 hook 會拿走新的記號，新的輸入框草稿就沒有記號保護。有放行檔就表示控制端已經按過 Enter (放棄時也會寫)，所以在放行之後 `SMART_COMPACT_SEND_RELEASE_TTL_SEC` (10 分鐘) 內都擋下，因為輸入框草稿的 hook 可能被別的 `UserPromptSubmit` hook 往後推到控制端放棄之後。代價是 Enter 沒有變成 prompt 時 (或 Esc 之後 Claude Code 沒有再送)，這段時間內的下一則 prompt 會被擋一次 (放回框裡、有備份)，超過之後記號與放行檔一起清掉
- **Esc**：hook 等待中使用者按 Esc，Claude Code 取消這個 hook (送 TERM，控制端的 hook 也一起被取消)，之後把同一則 prompt 再送一次 (e2e `send-draft-pause-esc`，2.1.346 實測，2.1.353 通過同一個情境)。所以收到 TERM 或 HUP 時 hook 把拿走的記號放回去再 block，再送的那一次一樣被當成輸入框草稿擋下，不會落到強制流程變成要重送的 prompt。Claude Code 會先取消控制端的 hook，幾毫秒後才取消草稿的 hook (2.1.353 的 debug log 相差 7 毫秒)，所以 hook 發現控制端不在之後，還會再等 `SMART_COMPACT_SEND_TERM_GRACE_SEC` (1 秒) 看自己會不會收到 TERM：收到就是 Esc，照上面把記號放回去；沒收到才當成控制端單獨死掉，直接 block、不留記號。沒有這段等待時，hook 一看到控制端不在就把記號丟掉，之後才到的 TERM 已經沒有記號可放回去，再送的那一次就會被強制流程存成要重送的 prompt，compact 之後送給 model。這時 phase 停在 `queued`。控制端已經暫停過的話，下一個事件看到它不在就回到 `standby`，沒暫停過的要等下一個 `Stop` 進入 `stopping`、再過 120 秒才回到 `standby`
- **使用者在流程中自己送出的 prompt**：排在輸入框草稿之後，記號已經被拿走，照兩個流程現有的規則處理 (`queued` 時放行並記 `ahead=1`)

##### 控制端放棄時不再按鍵，清掉框裡留下的 `/compact`

hook 已經不在等，或某個鍵送不出去，就不再按任何鍵。離 hook 的等待結束不到 2 秒時也不再按鍵，免得鍵落在 hook 放回輸入框草稿之後。框裡還留著打到一半或沒送出的 `/compact …` 時，只要剩下的是它的開頭就用 Ctrl+E、Ctrl+U 清掉，因為輸入框草稿接在它後面放回的話，使用者一按 Enter 它就變成 compact 的指示。之後寫下放行檔，輸入框草稿的 hook 不論什麼時候開始都會立刻 block。`/compact` 沒送出時照不能啟動的規則把流程放回去並直接切帳號，輸入框草稿由 Claude Code 放回框裡。`/compact` 打進框裡卻沒送出時，stderr 說明框裡的 `/compact` 能清的已經清掉、備份在哪裡，連 `/compact` 都沒打進去時不留說明，備份一樣在 session 目錄。`/compact` 送出了而它叫回的暫存草稿存不回暫存位時，流程照常進行，stderr 說明暫存草稿在框裡、輸入框草稿接在它下面。

#### compact 之後，被暫存的輸入框草稿由背景程序等它回來再比對，沒回來而框是空的就按一次 Ctrl+S，送出的輸入框草稿已經在框裡

compact 完、帳號可用之後，`PostCompact` 依做法收尾：

- **Ctrl+S 暫存的**：被暫存的輸入框草稿要等 `PostCompact` 結束才回到框裡，所以比對不能在 `PostCompact` 裡做。`PostCompact` 結束前開一個背景程序，它不持有 hook 的任何輸出 (Claude Code 等 hook 的輸出結束才算 hook 結束)，訊息寫到 session 目錄的 `smart-compact-restore.log`。它先等 hook 結束，再每 `SMART_COMPACT_RESTORE_POLL_SEC` (0.5 秒) 看一次框與暫存提示，最多 `SMART_COMPACT_RESTORE_WAIT_SEC` (2 秒)。實測暫存草稿在所有 `PostCompact` hook 結束後 0.02 到 0.08 秒回來，唯一留在暫存位的情況是 compact 進行中框裡打了字 (`docs/superpowers/spikes/2026-12-23-stash-restore-after-send.md`)，所以看到的樣子分成四種：
  - **輸入框草稿、沒有暫存提示** (預期的樣子)：不等滿，馬上等它連續兩次讀到的一樣，跟存下的行比對，只留下一行說明，不按任何鍵。跟存下的行不同時，在 `SMART_COMPACT_RESTORE_HINT_SEC` (2 秒) 內再看暫存提示有沒有出現，因為提示被通知列暫時蓋住時，框裡打的字會看起來像輸入框草稿回來了，出現了就照下一種處理，沒出現的話說明補一句「不在框裡的話可能還在暫存位」。存下的行不完整 (`readable=0`，不比對) 與被擋下的 prompt 比對不同時，也一樣先重看提示
  - **框裡有字、暫存提示還在**：框裡的字是使用者打的，輸入框草稿還在暫存位，按 Ctrl+S 會把打的字存進暫存位、蓋掉它，所以不按鍵，說明寫「輸入框草稿留在暫存位：清空框再按 Ctrl+S」。有被擋下的 prompt 時先跟它比對，因為等待期間被擋下的 prompt 放回框裡時，nudge 暫存的輸入框草稿一樣留在暫存位、提示還在，看起來跟打了字一樣。相同就照常按 Enter 重送 (送出會把暫存草稿叫回)，不同就不按鍵、存一份 prompt 的副本，說明寫「先把框裡的字剪下或送出，再在空框按 Ctrl+S」。暫存過草稿之後 (背景程序的收尾；沒有暫存時框裡不會有別的來源的佔位符，照舊用寬鬆比對)，框裡下面有藏起來的列 (`↓ N more`) 時判成框太高、不按 Enter，因為藏起來的列不比對，可能是 compact 期間打的字。框裡有任何佔位符 (貼上、圖片、`[...Truncated text …]`、Team setup guide，拿掉空白與換行後辨認，跟比對用同一套) 時，不論有沒有看到提示都不算相同、不按 Enter，因為佔位符跟 prompt 裡任何一段貼上或任何一張圖都比得上，可能是使用者在 compact 期間貼的。讀不到框時也當成有佔位符。代價是 prompt 裡有貼上內容時要使用者自己重送 (有副本)。比對結果是框太高、空了、對話框或讀不懂時，說明寫出實際的結果
  - **2 秒到了框還是空的**：按鍵前再看一次還是空的，就按一次 Ctrl+S。提示在的話把輸入框草稿叫回框裡，提示被蓋住的話一樣叫回，暫存位真的空了的話什麼都不會發生 (空的暫存位在空框按 Ctrl+S 沒有作用)，所以不必先確定暫存位有沒有東西。按完之後的那次看框也照這四種處理 (例如這時有訊息排進來就照排隊的規則不送「繼續」)，叫回來就照第一種比對，說明多一句是 Ctrl+S 叫回的。什麼都沒回來時，存下的行是完整原文就存一份副本並寫出路徑
  - **2 秒到了還是對話框或看不懂的框**：不按鍵，說明寫出框的狀態與「可能還在暫存位」，`interrupted=1` 時多寫一行「繼續」沒送出

  存下的行是完整原文、回來的框卻暫時讀不全 (超出畫面或有 `[Pasted text …]`) 時，每 `SMART_COMPACT_BOX_POLL_SEC` 秒重看，最多 `SMART_COMPACT_RESTORE_GIVEUP_SEC` 秒，讀得全才比對。存下的行不是完整原文 (`readable=0`) 時不比對，輸入框草稿回來就結束。claude 是在 hook 還在跑的時候先找好的 (連同啟動時間，pid 被重複使用也認得出來)，claude 結束了就什麼都不打。背景程序有自己的 process group 並忽略 SIGHUP，所以 Claude Code 結束 hook 的 process group 或終端機關掉時不會一起被殺。2.1.346 實測 (#102)，Claude Code 不會對 hook 留下的背景程序送 signal，也不會等它們，只要它們不持有 hook 的 stdout。`interrupted=1` 時，按過 Ctrl+S 框還是空的就直接送「繼續」，回來了就照下面〈compact 之後，框裡有輸入框草稿時照樣送「繼續」〉送
- **送出輸入框草稿的**：輸入框草稿在 compact 開始前就已經放回框裡，所以框是 `draft`，`interrupted=1` 時照下面〈compact 之後，框裡有輸入框草稿時照樣送「繼續」〉送
- **有排隊的訊息**：`PostCompact` 收尾時框上方有 `Queued` 行，就什麼都不送，也不開背景程序，因為那則訊息在 hook 結束時送出，被暫存的輸入框草稿跟著回到框裡，背景程序再按 Enter 就會疊在它後面。背景程序等它回來時看到排隊的訊息也一樣停下，什麼都不打

#### compact 之後，框裡有輸入框草稿時照樣送「繼續」

強制流程 compact 後要送「繼續」(`interrupted=1`) 而框裡是輸入框草稿時，照〈框裡有輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿讓 hook 擋下〉的規則把 `/compact` 換成「繼續」(#135)：

- **在 `PostCompact` 結束後的背景程序裡送**：`PostCompact` 的 hook 在跑時，輸入框草稿的 `UserPromptSubmit` hook 不會開始 (2.1.353 實測，`docs/superpowers/spikes/2026-12-21-continue-recheck.md`)，在 hook 裡送的話控制端會等到逾時。所以 `PostCompact` 看到框裡是輸入框草稿時開一個背景程序 (寫法同上面 Ctrl+S 暫存的收尾，訊息寫進 `smart-compact-restore.log`)，它等 hook 結束、claude 還在，再看一次框。被暫存的輸入框草稿回來之後，原本就在背景程序裡，直接照這裡做
- **暫存位被占用 (有暫存提示)**：用送出輸入框草稿的七步，第 5 步等 hook 拿走記號才打「繼續」，因為不等會被搶：compact 剛結束時通常閒著，兩則的 hook 依序執行，但 handback 可能已經開了新回合，忙著時兩則的 hook 同時執行，不等記號就打「繼續」的話兩次 Enter 只隔幾毫秒，「繼續」有機會先拿走記號，輸入框草稿就會被送給 model。2.1.353 實測這種不等記號的做法 16 次有 4 次被搶 (`docs/superpowers/spikes/2026-12-21-continue-recheck.md`)，這 16 次是不等的對照組，等記號之後不會發生。第 6 步框還是「繼續」就是被擋下了，不按 Ctrl+S (會把「繼續」存進暫存位、蓋掉暫存草稿)，照暫停處理，放棄前清掉框裡的「繼續」。暫停時狀態檔記下背景程序正在等框 (phase 是 `standby`)，`smart-compact status` 顯示「看不懂輸入框，「繼續」送不出去」，statusline 也顯示 ` · waiting for a readable input box`，繼續時清掉。claude 在這段期間結束時馬上放棄，並刪掉記號與放行檔，免得之後 (例如 resume 這個 session) 的第一則 prompt 被當成輸入框草稿擋下
- **暫存位空著 (沒有暫存提示)**：按 Ctrl+S 把輸入框草稿存進暫存位，確認框變空，打「繼續」，等框顯示出它才按 Enter。送出被接受時 Claude Code 把它叫回框裡：閒著時在 Enter 的當下，回合進行中時在「繼續」的 hook 放行之後 (2.1.353 實測約 0.1 秒)。之後看框至少 `SMART_COMPACT_CONT_SETTLE_SEC` (2.5 秒)，輸入框草稿回來就結束。「繼續」的 hook (自己的與別的 plugin 的) 還在跑時框會一直停在送出前的樣子，所以 claude 在 Enter 之後 0.5 秒內開始的 `UserPromptSubmit` hook 都結束、框又靜止 1 秒才判斷。認 hook 的方式：claude 自己的直接子程序 (別的 session 的不算)，指令列是 `/bin/sh -c <指令>`，而 `<指令>` 一字不差等於設定裡某個 `UserPromptSubmit` hook 的指令 (managed settings 與 `managed-settings.d` 的 drop-in、使用者與專案的 settings、claude 指令列的 `--settings <檔案或 JSON>`，以及已啟用 plugin 與 claude 以 `--plugin-dir` 載入的 plugin 的 `hooks/hooks.json` 和 `plugin.json` 裡的 `hooks`。相對路徑從 claude 的工作目錄算，多行的指令照樣比對)，因為 Claude Code 照設定原文、不展開 `${CLAUDE_PLUGIN_ROOT}` 就交給 `/bin/sh -c` (2.1.353 實測)。statusline、MCP server 與 Bash 工具 (`/bin/bash -c`) 因此不算。清單讀不到或解析失敗時退回「任何 `/bin/sh -c` 子程序都算」，多算只會讓流程不按鍵，看最後那 1 秒一直是什麼 (最多等 `SMART_COMPACT_SEND_WAIT_SEC`，到了或 claude 結束就不按鍵，note 說輸入框草稿在暫存位)：
  - **框剛好是「繼續」而暫存提示還在**：被擋下了。按鍵前再看一次，還是這樣才用 Ctrl+E、Ctrl+U 清掉「繼續」，再按一次 Ctrl+S 把輸入框草稿叫回框裡，因為留著的話使用者一按 Ctrl+S 就會把「繼續」存進暫存位、蓋掉輸入框草稿。要等這麼久，是因為 Enter 還沒被處理時框也是這個樣子，太早清會刪到隨後叫回的輸入框草稿
  - **框是空的而暫存提示還在**：送出被接受了，輸入框草稿卻沒有回來，按一次 Ctrl+S 把它叫回來
  - **其他** (例如使用者在提示還在時打了字)：不按鍵，note 說輸入框草稿在暫存位，先清空框再按 Ctrl+S
  - **Ctrl+S 那一步就不成**：Ctrl+S 之後框沒有變空時，note 說輸入框草稿可能在暫存位。「繼續」沒打進去時，第二次 Ctrl+S 已經把輸入框草稿叫回框裡，note 說它回到框裡了。「繼續」打進去但 Enter 沒送到時，框剛好是「繼續」就清掉並叫回輸入框草稿
- **暫時看不清楚就重看**：`PostCompact` 看到對話框或看不懂的框 (例如 pane 停在退不出的 tmux mode) 時一樣交給背景程序。背景程序看到對話框，或看不懂框 (包括超出框高度的輸入框草稿讀不到第一列)，每 `SMART_COMPACT_BOX_POLL_SEC` 秒重看，最多 `SMART_COMPACT_RESTORE_GIVEUP_SEC` 秒，claude 結束或有新的流程開始 (phase 不再是 `standby`) 就停。等的期間狀態檔一樣記著它在等框，statusline 也顯示 ` · waiting for a readable input box`。這段期間使用者自己送出了 prompt (計畫流程的 `dirty` 變大，記錄一個完成的單位讓它變小不算) 就不送「繼續」，留 `繼續 not sent (a prompt went in meanwhile)`
- **不送的情況**：框是排隊的訊息，暫存位被占用而輸入框草稿以 `/` 開頭或開頭跟 handback 一樣，或重看到期限都看不清楚，在 `smart-compact-restore.log` 留一行 `繼續 not sent (…)`。claude 已經結束時留 `claude is gone, nothing typed`，送出流程進行到一半才結束時留 `claude is gone, nothing more typed`。都不重試
- **舊版 nudge 留下的 `retype` 草稿檔**：部署前留下的，不送「繼續」，只在說明裡寫出輸入框草稿的備份路徑

### 有排隊的訊息時照常排 `/compact`

回合或 hook 還在跑時使用者送出的訊息會排進佇列，框上方顯示那則訊息與 `⎿  Queued · …` (見〈有排隊的訊息時不碰輸入框〉)。強制流程啟動時遇到這個畫面不直接切帳號，而是照常打 `/compact` 加 Enter，讓它排在那則訊息後面。直接切帳號會讓這個 session 在新帳號全價重讀整段 context，而排隊的訊息通常只有一點點，跑完也不會把用量用到 100%，所以直接切帳號只當最後手段。

- **佇列的實測** (2.1.346，#102)：回合結束後，排在前面的訊息單獨送成一個回合，下一個回合才執行排在後面的 `/compact`，它被當成 slash command，`PreCompact` 與 `PostCompact` 都照常觸發，不會跟訊息併成同一個 prompt。`PostCompact` 正在跑時排進去的也一樣。`/compact` 本身不觸發 `UserPromptSubmit`。但兩則一般文字排在一起時會併成一則，所以「繼續」與重送的 prompt 在有排隊的訊息時仍然不送。另外，tool 還在跑時排進去的訊息，2.1.346 會跟那個 tool 的結果一起交給正在跑的回合 (`The user sent a new message while you were working: …`)，不另外成為一個回合 (#106 的 e2e `busy-queued-ahead` 實測)，`/compact` 一樣在回合結束後才執行
- **判斷框的方式**：強制流程啟動時 (包括它等框的背景程序) 決定要不要開始、走哪條路時，把框上方的 `Queued` 行當成不存在，框裡是 `Press up to edit queued messages` 而游標在提示符號後面時當成 `empty`，框裡有輸入框草稿時照〈框裡有輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿讓 hook 擋下〉暫存或送出。送出輸入框草稿的七步裡每一步也這樣看，因為按下 Enter 之後被 hook 留住的輸入框草稿自己就顯示成排隊的訊息。其他地方決定要不要送 (送「繼續」、重送 prompt、nudge) 時照舊當成排隊的訊息而不送
- **`ahead=1`**：排在前面的訊息會先跑一個回合，所以啟動時寫入 `ahead=1`。下一個 `Stop` 是那則訊息之前的回合結束，phase 留在 `queued` 並把 `ahead` 清成 0，那則訊息的回合結束時的 `Stop` 才進入 `stopping`。`stopping` 有 120 秒的逾時，如果第一個 `Stop` 就進入 `stopping`，那則訊息的回合跑得久一點就會逾時，流程回到 `standby` 而再打一次 `/compact`。啟動時看過框之後、打 `/compact` 之前才排進去的訊息，由打字前最後一次看框認出來，`/compact` 送出後補寫 `ahead=1`。兩者之間剛好有 `Stop` 把 phase 改成 `stopping` 時，改回 `queued` 並把 `ahead` 當成已經用掉 (測試列 `start-late-queued-*`)。最後一次看框截完畫面之後、`/compact` 打進去之前才送出的訊息，畫面上看不到，但回合中送出的訊息在按 Enter 時就觸發 `UserPromptSubmit` (#102)，所以 `UserPromptSubmit` 看到 phase 是 `queued` 時就在鎖底下寫入 `ahead=1` (測試列 `start-late-prompt-*`)。`/compact` 打進去之後才送出的訊息排在它後面，這時寫的 `ahead=1` 只讓 phase 多留在 `queued` 一個 `Stop`，而 `/compact` 在 `queued` 時開始一樣認得，所以不用分辨是哪一種。`queued` 沒有逾時，而排在前面的訊息被併進正在跑的回合，或者是不會產生回合的指令時，沒有第二個 `Stop`，`/compact` 在 `queued` 時就開始，`PreCompact` 照樣認得
- **排隊的是觸發流程的 prompt 自己**：回合進行中送出的 prompt 在按 Enter 時就觸發 `UserPromptSubmit`，hook 執行時框上方畫的就是這則 prompt。處理方式一樣，`/compact` 排在後面，這則 prompt 照下一節存下並擋下，Claude Code 把它從佇列拿掉、放回框裡 (2.1.346，#106 的 e2e `busy-prompt` 實測)。差別是這時還有一個回合在跑，所以也設 `stop_pending=1`，主 agent 下一次 tool 事件時帶出停下指示 (跟 subagent 觸發的流程一樣，送到時 `interrupted=1`)。切完帳號後照下一節送回被擋下的 prompt，不另外送「繼續」
- **流程還是不能啟動時**：例如 Ctrl+S 之後框沒有變空，或送出輸入框草稿之後 `/compact` 沒送出，照不能啟動的規則直接切帳號

### 輸入框看不懂時照常要求停下，等框看得懂才打 `/compact`

啟動時輸入框看不懂 (畫面上找不到框、讀不到游標、pane 在退不出的 tmux mode 裡，或停在 copy mode 而使用者還沒閒置)，或者暫存位被占用而輸入框草稿以 `/` 開頭、開頭跟 handback 一樣、超出框高度而讀不到第一列時，強制流程跟對話框開著時一樣等它，而不是直接切帳號，因為直接切帳號會讓這個 session 在新帳號全價重讀整段 context。由 prompt 或 handback 觸發而要送出輸入框草稿時也走這裡 (見〈送出輸入框草稿分七步，每一步先看框再按下一個鍵〉的〈由 prompt 或 handback 觸發時交給背景程序〉)：

1. **照常啟動**：持鎖寫入 `queued`，跟框看得懂時一樣升級計畫流程的 phase、記下 `interrupted` 或 `stop_pending`，也照觸發的種類送出停下指示 (`additionalContext` 或擋下 prompt)，因為停下指示不經過輸入框。差別是不打 `/compact`。由 prompt 觸發時看不出有沒有回合在跑，所以一律設 `stop_pending=1`，沒有回合時它在 `PreCompact` 被清掉
2. **背景程序接手**：hook 開一個背景程序，寫法跟〈框裡有輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿讓 hook 擋下〉收尾用的那個一樣 (不持有 hook 的任何輸出、有自己的 process group、忽略 SIGHUP)，訊息也寫進 `smart-compact-restore.log`，最後一行是 `box follower done`。狀態檔記下它正在等框，在它開起來之前先記 hook 自己佔位，所以 hook 在這之間被殺掉時，phase 一樣會逾時。hook 不等它，照常結束
3. **每隔幾秒重看輸入框**：背景程序先等 hook 結束 (由 prompt 觸發時，Claude Code 要等 hook 結束才把被擋下的 prompt 放回框裡)，之後每 `SMART_COMPACT_BOX_POLL_SEC` 秒看一次框 (替由 prompt 或 handback 觸發的流程送出輸入框草稿時，第一次不等)。看到對話框時，跟 hook 本來的做法一樣繼續等
4. **看得懂之後照原本的規則打 `/compact`**：框是空的就直接打，有輸入框草稿就照〈框裡有輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿讓 hook 擋下〉暫存或送出 (被擋下而放回框裡的 prompt 也當成輸入框草稿)，打之前最後再看一次框有沒有排隊的訊息。打出去之後清掉狀態檔裡等框的紀錄，之後跟一般的強制流程一樣 compact、切帳號、送「繼續」或送回被擋下的 prompt
5. **背景程序結束的時機**：每次看框之前先讀狀態檔，phase 不再是 `queued`/`stopping`，或狀態檔記的等框程序不是自己 (使用者自己打了 `/compact` 或發生 auto-compact，流程照常往 `compacting` 走，或者 `SessionStart`、逾時讓流程回到 `standby`) 就什麼都不打，直接結束。claude 結束了也一樣。`/compact` 送出之前 (打 `/compact`、按 Ctrl+S 或送出輸入框草稿之前) 也再讀一次，流程這時已經被接手的話就不送出，已經用 Ctrl+S 暫存的輸入框草稿再按一次 Ctrl+S 放回框裡

沒有 tmux 的 session 根本看不到框，不屬於這一節，照舊直接切帳號 (故事 7 的〈沒有 tmux 時不會自動 compact〉)。

#### 等框時，`queued` 與 `stopping` 只在等框的程序不在了才逾時

主 agent 停下時照常從 `queued` 變成 `stopping`，但 `stopping` 的 120 秒量的是「已經排好的 `/compact` 一直沒開始」，等框時 `/compact` 還沒打，所以有程序在等框時，`queued` 與 `stopping` 只在那個程序不在時才逾時 (statusline 用同一條規則)。背景程序打出 `/compact` 時，`stopping` 改回 `queued` 並重新計時，因為 agent 已經停下，`/compact` 會立刻執行，而使用者這段期間送出 prompt 開始了新的回合時，那個回合的 `Stop` 才進入 `stopping`。最後一次看框看到排隊的訊息時寫入 `ahead=1`，理由同〈有排隊的訊息時照常排 `/compact`〉。

#### 等框期間一輪照樣等它，nudge 不替它打 `/compact`

這段期間 phase 是 `queued`，登記板上也沒有把它記成 `skipped`，所以點名照常列它，別的 session compact 完也等它，不會先切帳號，跟對話框開著時一樣。nudge 不挑 `queued` 的 session，所以也不會替它打 `/compact`。nudge 照原本的規則把它算成正在工作的 session：`status` 是 `busy` 時，閒置的 session 要等它開始 compact (或 cache 快冷掉時照常立刻送) 才被 nudge (故事 11 步驟 2)，窗口 reset 時也不因它結束這一輪 (故事 15)。理由是時間到了照樣會 nudge，不擋並不會讓閒置 session 更常在 cache 熱的時候 compact，反而多一條規則。cache 冷了點名就不再等它，跟其他 session 一樣 (#127)。

#### `/compact` 打不出去時，把流程放回啟動前的樣子再直接切帳號

背景程序暫存輸入框草稿之後框沒有變空、送出輸入框草稿之後 `/compact` 沒送出，或者 `/compact` 的 Enter 沒送到，就跟 hook 裡不能啟動時一樣，把 phase 與升級改掉的東西放回去 (只在狀態檔還是這次啟動寫的 `queued`/`stopping`、狀態檔記的等框程序還是自己時)，再由背景程序呼叫不帶 `defer` 的 gate 直接切帳號。

gate 等帳號的期間，每次睡之前與切換之前都確認狀態檔的 phase、kind 與 phase 的時間還是放回去時寫的樣子，同一個 session 這時又開始了新的流程 (強制流程再次啟動，或計畫流程進入 `armed`) 就停下，不替它切帳號。這個檢查也在 helper 回 `switch` 之後、gate 動登記板之前做一次，所以新流程開始的一輪裡，這個 session 不會被舊的 gate 記成 `skipped`，別的 session 照樣等新流程 compact。

流程已經被接手而沒有放回去時，不切帳號，被擋下的 prompt 也留給接手的那次 compact 的 `PostCompact` 送回。

使用者在等框期間下了 `/smart-compact-pause` 或 `/smart-compact-resume` 的話，pause 與 suppress 保留使用者改過的值，不放回啟動前的樣子，而原本是 `paused`、pause 旗標被使用者清掉的，放回成 `stopped`，跟 resume 一個 `paused` 的結果一樣。

### 由使用者的 prompt 觸發時 prompt 被擋下，compact 完框裡跟原文寬鬆比對相同才自動送出

如果是使用者送出 prompt 時 (`UserPromptSubmit`) gate 發現要切換，步驟 2 的條件成立就把 prompt 原文存進 `smart-compact-prompt`，打入 `/compact`，再輸出 `{"decision":"block","reason":…}`，理由是 `SMART_COMPACT_BLOCK_REASON`，也就是「帳號用量已到上限，系統先壓縮對話並切換帳號，完成後會自動送出這則 prompt」。Claude Code 擋下 prompt 時會立刻把整段 prompt 放回輸入框 (游標在文字尾端，多行的照原本的換行)，框裡原本有字時接在後面另起一行，但被擋下的 slash command 不放回 (2026-12-12 對 Claude Code 2.1.336 實測)。閒著時 `/compact` 立刻執行，所以 phase 直接從 `queued` 跳到 `compacting`，不經過 `stopping` (回合進行中送出的見〈有排隊的訊息時照常排 `/compact`〉的〈排隊的是觸發流程的 prompt 自己〉)。被擋的 prompt 不算一個回合，不寫 `turn_start`。框裡本來有輸入框草稿時，它照〈框裡有輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿讓 hook 擋下〉先移開，被擋下的 prompt 就跟它一起回到框裡。

compact 完、帳號可用之後，讀一次框 (框正在變的話，讀到連續兩次一樣才算)，跟存下的原文做寬鬆比對。分不出來的部分都當成一樣，其他確定的文字相同才按 Enter：

- **換行與空白**：原文的連續空白、tab 與換行都當成一個空白。框裡列與列之間只有換行時 (自動換行或使用者的換行，畫面上分不出來)，可以對原文的一個空白，也可以什麼都不對，因為英文在空白處換行時吃掉那個空白，中文換行時原文沒有空白。列中間看得到的空白一定要對原文的空白，所以使用者刪掉兩個字之間的空白時算不同。反過來，使用者只增減連續的空白，或在兩個字中間插入換行時看不出來，會送
- **placeholder**：`[Pasted text #N +M lines]` 與 `[Pasted text #N]` 對原文裡的一段 `<pasted_content id="…">…</pasted_content id="…">` (hook 拿到的貼上包在這裡面，spike E1b)，`[Image #N]` 對原文裡的一個 `[Image #M]`，`[...Truncated text #N +M lines...]` (超過約 10000 字的 prompt 被放回時藏起中間那段) 與 `[✦ Team setup guide #N]` 對原文裡任意一段 (可以是空的)。內容、行數與編號都不比，placeholder 前後的空白也不比，因為 `[P]after` 與 `[P]` 換行再接 `after` 在原文裡一樣。暫存過輸入框草稿之後也照這樣比，比對相同就當成被擋下的那則 prompt 按 Enter，不去分框裡的貼上或圖片是不是 compact 期間另外貼的，因為使用者不會只貼上而一個字都不說
- **被切開的 placeholder**：placeholder 可能在空白處被換到下一列，也可能在字中間被硬切 (47 個中文字後面直接貼圖時切成 `[I` / `mage #1]`，E14 實測)。程式把框裡所有空白與列界拿掉再找 placeholder，等於同時試過「加空白接」與「直接接」
- **框太高**：框的上下橫線有 `↑ N more` 或 `↓ N more` 時，看得到的那幾列要能在原文裡依序找到。上面沒有藏起來的列時要從原文開頭比起，下面沒有藏起來的列時 (游標在尾端，通常是這樣) 要比到原文結尾，所以使用者刪掉很高的 prompt 的最後幾列時算不同。上面藏著列時，要看暫存位這一輪有沒有東西，以及暫存提示還在不在。暫存位有東西是指這次用 Ctrl+S 暫存過輸入框草稿 (包括 nudge 留下的過期草稿檔)，或是送出輸入框草稿讓 hook 擋下時暫存位本來就被使用者的暫存草稿占用 (送出時暫存草稿又被放回暫存位)。被擋下的 prompt 回到框裡時，Claude Code 先把暫存位的內容放回框裡、暫存提示跟著消失，prompt 接在後面、游標停在最後面 (這份 [spike](superpowers/spikes/2026-12-19-user-prompt-submit-payload.md) 的第 7、8 列)。所以暫存位有東西而提示已經不見時，prompt 比框高就會把暫存的內容整段捲到上面看不到，只比對看得到的部分會連它一起送給 model，這時不送 (`tall`)。提示還在表示暫存的內容還在暫存位、不在框裡，暫存位這一輪也沒有東西時框裡只有 prompt，這兩種情況藏在上面的都是 prompt 自己的列，只照看得到的部分比對，相同就按 Enter。下面藏著列、而這次暫存過輸入框草稿時也不送，因為游標原本停在 prompt 的最後面 (同一份 spike 第 7 列)，下面還有列表示框裡多了東西，可能是 compact 期間打進去的字。上面藏著列而不送時，statusline 與 `smart-compact status` 會說明原因 (見〈statusline 的第二行說 gate 在等什麼…〉的黃字行與〈`smart-compact status` 每個 session 一列…〉)。看得到的第一列或最後一列剛好是半個 placeholder 時比不中，就不送
- **找法**：每一段在上一段之後最左邊的位置找。列與列之間的「空白或沒有」後面一定接著確定的字，吃不吃空白只有一種可能，所以這樣找不會漏掉其實一樣的框

比對的結果：

- **一樣**：只按 Enter
- **不同**：不碰，使用者改過它，或暫存草稿跟它接在一起 (Claude Code 放回時接在框裡既有的文字後面，另起一列)
- **框是空的**：不送，使用者清空多半是想取消。只有 Claude Code 沒有放回時例外，也就是被擋下的是 slash command，或者 Ctrl+S 暫存之後一直沒有回來 (暫存被別的動作蓋掉)，這時程式照下面的方式把原文放回去，再比對一次才按 Enter
- **有排隊的訊息** (`queued`)：不送，也不放回。使用者在 `PostCompact` 期間送出的訊息會在 hook 結束時送出，這時按 Enter 或放回都會疊在它後面。比對完、按鍵或放回之前再看一次框，這時才排進去的也不送
- **其他情況**：對話框開著 (`dialog`)、`tall` 或 `unsure` 不送
- **沒送出、Claude Code 又沒有放回時留一份**：被擋下的是 slash command，或暫存一直沒回來時，上面任何一種沒送出的情況 (包括放回失敗、圖檔不見、hook 等不到結束) 都把原文 (貼上的內容換回文字，讀不回來時存 hook 拿到的原樣；有圖片時後面接 `# images:` 與圖檔路徑) 存成 session 目錄的 `smart-compact-draft-saved.*` (0600)，note 寫出路徑，因為框裡不一定有它，而 `smart-compact-prompt` 回到 `standby` 時就刪掉了

程式放回原文時照原文的段落依序送：

- **文字**用打字 (`send-keys -l`)，換行用 `M-Enter`。一次打約 800 字以上會被 Claude Code 當成貼上 (slash command 因此整段被包進 `<pasted_content>`，不再是指令)，所以每次最多打 200 個字 (以 UTF-8 字元切)，每打一段就等框的文字以它結尾 (最多 1 秒，只有空白的一段不等) 再打下一段，免得幾段被一起讀進去 (pane 很窄、看得到的字比一段短，或 slash command 在游標後面顯示提示字時，每段會等滿 1 秒)。分成 400 字以下的多次就照打字收 (2026-12-21 對 2.1.353 實測)。tmux 把以 `-` 開頭的參數當成選項、把結尾的 `;` 當成指令分隔，所以以 `-` 開頭的一段前面加 `--`，結尾的 `;` 改用 `send-keys -H 3b` 送 (每次最多 16 個，這是 tmux 3.4 實測的，而寫成 `\;` 會把前面的反斜線吃掉)。原文裡的 tab 打出去是 Tab 鍵 (補全)，框裡會少那個字，比對結果是不同而不送
- **貼上** (`<pasted_content>` 裡的文字) 用 bracketed paste 照貼上放回，內文有換行時後面補一個換行 (Claude Code 包起來時吃掉了結尾的換行)。框裡會出現新的 `[Pasted text …]`，比對時一樣對那一段
- **圖片** (`[Image #N]`) 用 bracketed paste 貼上圖檔的絕對路徑，效果跟把圖拖進 terminal 一樣，Claude Code 在貼上的位置變成新的 `[Image #K]`，前後不加也不吃空白，送出時帶著圖 (2026-12-21 對 2.1.353 實測，slash command 也一樣)。不用 `@路徑`，那是提及檔案，prompt 裡會留著路徑文字。`[Image #N]` 用 hook 拿到的 `attachments`：它的順序是編號的順序，不是文字裡的順序 (2.1.353 實測：先貼的圖在後面時，文字是 `[Image #2] … [Image #1]`，`attachments` 仍是 #1、#2)，所以只在一張圖一筆時照編號排序對應。那個檔不在時退回 Claude Code 也放在 session 目錄的 `images/<N>.*` (以編號對應，2.1.353 也有；較舊的版本 payload 沒有 `attachments`，只有這個)。強制流程擋下 prompt 時把這些路徑存在 `smart-compact-prompt-images`。兩個都找不到檔案時那張圖換成 `[圖片遺失 #N]`，看得出來不是 placeholder，程式不按 Enter
- 貼上與圖片的 placeholder 稍後才出現，所以每貼一次就等框變了 (圖片是等 `[Image #` 變多) 再送下一段，最多 2 秒
- **在 tmux role 的 tmux.conf 底下也一樣**：`extended-keys on`、`terminal-features xterm*:extkeys` 與 `allow-passthrough on` 開著時，`M-Enter`、bracketed paste 與 Enter 照樣作用 (e2e 的情境預設都載入這份 tmux.conf，`notmuxconf-*` 是不載入的對照組)

沒有送出時在 stderr (背景程序是 `smart-compact-restore.log`) 留下 `the blocked prompt was not resubmitted (input box: …)`，括號裡是 `input box: ` 接 `differs`、`tall`、`empty`、`dialog`、`queued` 或 `unsure` (按鍵前再看一次框時也可能是 `draft` 或 `placeholder`)，或者 `put back, but an image file is gone`、`the keys or the paste that put it back failed`、`its UserPromptSubmit hook did not end`，背景程序等被暫存的輸入框草稿回來時 claude 已經結束則是 `claude is gone, nothing typed`。有留一份時後面接 `; it is kept in <路徑>`。

### 由 handback 觸發時不擋，只要求停下

handback 是 Claude Code 自己送給主 agent 的 prompt，一樣會觸發 `UserPromptSubmit`。兩個流程與 entry 都只看 prompt 的開頭來辨認 (`__is_handback`)，所以使用者在自己的 prompt 中間引用這些字，仍然算使用者說話：

- **背景 subagent 的回報**：`<agent-message ` 開頭
- **背景 shell 的完成通知**：`<task-notification>` 開頭
- **別的 session 用 SendMessage 傳來的訊息**：`<cross-session-message ` 開頭。2.1.358 實測，session 閒著時立刻觸發，忙著時等手上的 tool 做完才觸發，兩種情況 hook 收到的 prompt 都直接從這個標籤開始，session 紀錄檔裡標籤前面的那一行說明不會出現
- **自己傳出去的訊息後來怎麼了**：`[Cross-session delivery notice] ` 開頭，例如對方的 session 把訊息扣著等使用者同意

這種 prompt 不能擋，否則內容會遺失：擋下別的 session 傳來的訊息時，Claude Code 不會把它放回輸入框，之後的回合 model 也看不到，而傳的那一邊只知道已經送出 (2.1.358 實測，以 exit 2 或 `decision: block` 擋都一樣)。所以強制流程只把 `SMART_COMPACT_STOP_TEXT` 當成 `UserPromptSubmit` 的 `additionalContext` 送出，並設 `interrupted=1`，之後跟主 agent 的 tool call 觸發一樣。

## 3. 計畫切換準備到一半時帳號到門檻，直接升級成強制切換

情境是計畫流程已經在 `armed` (agent 正在做手上的單位) 或 `stopped` (agent 已經停下，在等 `idle_prompt`)，這時帳號用量到了門檻。

**phase 變化**：`armed` 或 `stopped` → `queued` (kind 從 `planned` 變成 `forced`) → 之後同故事 2

1. **升級的觸發**：`armed` 時通常是主 agent 的下一個 `PreToolUse`，主 agent 正在等背景 subagent 時則是 subagent 的 `PreToolUse`。`stopped` 時主 agent 已經不呼叫 tool，所以只可能是使用者的 prompt 或 handback (`UserPromptSubmit`)
2. **升級在同一次寫入完成**：強制流程的啟動條件 (故事 2 步驟 2) 允許計畫流程的 `armed`、`stopped` 與 `paused` (故事 20)。持鎖重讀確認之後，同一次寫入把 phase 改成 `queued`、`kind=forced`，並且：
   - 設 `suppress=1`，`suppress_*` 從 `armed_*` 複製，這份 suppress 不算接手 (`suppress_takeover` 是 0)，所以流程結束後計畫流程不會在同一個帳號、同一個窗口上馬上又進入 `armed`
   - `skip` 不動，因為它是這個窗口的，不屬於哪一次流程 (#98 之前這裡會清成 0)
   - 清掉 `pending_inject`，因為還沒送出的暫停或取消指示跟馬上要送的停下指示互相矛盾。回報觸發升級時，計畫流程可能在清掉之前就把它取走，這時 entry 只印停下指示，那一則一樣不送出
   - 從 `paused` 升級時用掉 pause 旗標，`armed`、`stopped` 時帶著的旗標留給下一次計畫切換
   - 觸發的是 subagent 的 tool call，而原本是沒帶 pause 旗標的 `armed` 或 `stopped` 時，`interrupted` 直接設為 1。這兩個 phase 已經要 agent 停下，照做的 subagent 停著等主 agent 叫它接著做，而主 agent 如果正在等另一個 subagent，就沒有 tool 事件可以帶出停下指示，compact 後不送「繼續」的話，它要等另一個 subagent 回報才會醒 (e2e 情境 `planned-sub-forced`)。`paused` 與帶著 pause 旗標 (`/smart-compact-pause`，故事 20) 的 `armed`、`stopped` 不設，因為使用者說了要先等他。`standby` 也不設，因為沒有生效中的叫停。叫停剛被取消時流程也在 `standby`，這時先停下的 subagent 一樣要等另一個 subagent 回報把主 agent 叫醒之後才接著做 (故事 1 步驟 5)
3. **停下指示取代暫停指示**：主 agent 的 `PreToolUse` 觸發時，輸出 `SMART_COMPACT_STOP_TEXT`，agent 不必再把手上的單位做完，也不必寫 `[[STOP_FOR_COMPACT]]`。計畫流程的 `Stop` 看到的 phase 屬於強制流程 (讀成 `standby`)，所以有沒有標記都不動作。subagent 可能在升級之前就依暫停指示停下了，而升級後用的是強制流程的摘要指示，所以它也要求保留停下的是哪一個 subagent、停在哪裡，compact 之後叫同一個接著做。使用者的 prompt 觸發時照故事 2 擋下並保存。從 `stopped` 由使用者 prompt 升級時，計畫流程的 `UserPromptSubmit` 同時會把 `stopped` 改成 `paused` (故事 4)，強制流程再從 `paused` 升級，兩個流程誰先拿到鎖結果都一樣
4. **之後同故事 2**：`queued` → `stopping` → `compacting` → `waiting` → `standby`，切帳號由 gate 決定。結束時 phase 是 `standby` 而 `suppress=1`。換到新帳號之後 suppress 不再成立，下一次單位完成時就會解除。有別的 session 時，切換同樣要等這一輪的名單清空 (故事 10)

這個升級取代了舊版 hwap 替 ideal-compact 設 `skip` 的做法。

### 不能升級時直接切帳號，計畫流程維持原狀

- **打不進 `/compact`**：送鍵失敗時，把升級改過的欄位放回原值 (只在檔案仍是這次寫入的 `queued` 時)，然後直接切帳號。啟動時看不懂輸入框、改由背景程序打 `/compact` 時也一樣，只是由背景程序放回與切帳號 (故事 2)。強制流程從不改 `skip`，這期間使用者下的 `/smart-compact-skip` 也就保留下來。這時不把 phase 放回 `armed`、`stopped` 或 `paused`，因為放回去之後照樣會 compact，而是跟指令自己的效果一樣回到 `standby`，原本是 `armed` 的再存著取消的指示 (測試列 `up-sendfail-*-skip`)
- **context 不到 200000**：不升級，直接切帳號，計畫流程留在 `armed`、`stopped` 或 `paused`。換到新帳號之後，`armed` 的重新評估多半會算出預算超過取消的門檻 (故事 1 步驟 5)，於是回到 `standby` 並注入取消指示 (測試列 `up-below-threshold-*`)
- **計畫流程已經在 `to-compact` 或 `compacting`**：它自己的 compact 已經在排隊或進行中，所以強制流程不啟動，也不切帳號，這個事件直接放行 (不擋 prompt、不注入停下指示、不打字)。這時切帳號會搶在這次 compact 完成之前，compact 就跑在新帳號上，而帳號用完時計畫流程的 `PostCompact` 在 `planned` 查詢之後的 gate 本來就會切。計畫流程是在 `idle_prompt` 打入 `/compact` 的，所以不需要停下指示，正在跑的 turn 結束後 compact 就會執行。phase 逾時之後 (`to-compact` 超過 120 秒、`compacting` 超過 900 秒，跟 statusline 用同一條規則) 不再放行，gate 照常直接切帳號。主 agent 在 `compacting` 時呼叫 tool 也不放行，因為 compact 進行中主 agent 不會呼叫 tool，這代表 compact 失敗了，`PostCompact` 不會來 (測試列 `ic-to-compact-*`、`ic-compacting-*`)
- **計畫流程已經在 `waiting`、`continuing`**：它自己的 compact 剛結束，`PostCompact` 會自己挑帳號，所以強制流程不啟動，gate 直接切換。這時切的帳號可能跟計畫流程 `planned` 查詢挑的不同，最壞是多切一次

上面幾種「直接切帳號」都是這台機器上只有這個 session 時的結果。有登記板時，不帶 `defer` 的 gate 不會當場切，而是把這個 session 記成 `skipped`，名單上還有別的 session 就暫停到它們 compact 完，切換由名單清空後拿到切換權的 gate 做 (故事 10、15)。因為一輪只切一次，`waiting`、`continuing` 的「最壞是多切一次」在有登記板時不會發生。不過點名不算自己，名單上沒有別的 session 時這個 gate 馬上就切，所以 `to-compact`、`compacting` 不能走這條路，改成放行。放行時帶 `defer` 的 gate 已經建好登記板，`to-compact` 的 session 接著由自己的 `PreCompact` 記成 `compacting`，這一輪會等它，切換交給它的 `PostCompact`

## 4. 使用者在不同時間點介入，計畫切換在 agent 停下後暫停或讓開，強制切換不讓

### 計畫切換在 agent 停下之後把使用者的介入當成「先等一下」

- **`armed` 時說話不會取消流程**：使用者送出的一般 prompt (`UserPromptSubmit`) 只讓 `dirty` 加 1，phase 維持 `armed`，第三行也不變。使用者通常只是補充一句話，不是要接手。agent 可能因此改做別的事而忘了要停，這由「每完成一個單位就再注入一次暫停指示」補上。已經排隊的 `pending_inject` 也保留
- **`stopped` 時說話代表暫停**：一般 prompt 讓流程進入 `paused` (故事 20)，不設 suppress，agent 照常回應這則 prompt，第三行變成 `[paused]`。使用者常常只是想先處理一件事，處理完還希望 compact，所以流程停在 compact 之前等他，而不是回到 `standby` 並設 suppress、放棄這個窗口
- **`stopped` 時框裡有輸入框草稿**：`idle_prompt` 只保證回應結束後沒有再打字，不保證框是空的 (回應結束前就打好的輸入框草稿會留著)。檢查到 `draft` 或 `queued` 時視為使用者在忙，同樣進入 `paused`，什麼都不送，輸入框草稿原封不動。檢查到 `unsure` 或對話框 (`dialog`) 時照舊接手 (回到 `standby` 並設 suppress)，另外設 `inputbox_fail=1`，第三行多出 ` · input box check failed`，直到下一次檢查成功才清掉
- **`stopped` 時 pane 停在 tmux 的 copy mode**：使用者在捲動或框選，只是在讀畫面，不是要接手，所以流程不設 suppress、phase 維持 `stopped`，由背景程序等使用者 (登場角色〈hook 靠打字進輸入框來 compact 與送「繼續」〉)。這段期間 `stopped` 不逾時，`smart-compact status` 顯示黃色的「在 copy mode，等使用者離開或閒置 120 秒才接著做」。使用者停手滿 `SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC` (120 秒) 才替使用者退出 copy mode 並照常 compact，自己退出時下一次看框 (0.05 秒內) 就照常處理。退出之後的事照這一節的其他規則：在框裡打了字就跟框裡有輸入框草稿一樣進入 `paused`，送出 prompt 就跟 `stopped` 時說話一樣進入 `paused`，背景程序看到 phase 變了就不送鍵
- **compact 之後送「繼續」前 pane 停在 tmux 的 copy mode**：一樣不接手，phase 改成 `continuing` 交給背景程序等使用者 (`PostCompact` 結束，Claude Code 不必停在 hook 裡)，期間 `continuing` 不逾時。使用者退出後框是空的就送「繼續」，框裡有字就照〈`waiting` 而框上方有排隊的訊息〉同樣的理由接手，等的期間送出 prompt 照〈`continuing` 時說話〉接手
- **`stopped` 時打了字又刪掉**：打字應該會讓 `idle_prompt` 不發出 (舊 spec 列為未驗證)，於是流程等到 `stopped` 逾時，回到 `standby` 並設 suppress。逾時是 Claude Code 的 `messageIdleNotifThresholdMs` (預設 60000) 加 20 秒，預設就是 80 秒，因為 `idle_prompt` 每個回合結束後只在使用者這段時間沒打字時發出一次，再多等 20 秒還沒來就不會來了。這個設定在 Claude Code 的全域設定檔 `~/.claude.json` (有 `CLAUDE_CONFIG_DIR` 時是那個目錄底下的 `.claude.json`) 裡，hook 每次判斷 `stopped` 有沒有逾時都讀它，而且只讀這個檔，旁邊有帳號用的舊檔 `~/.claude/.config.json` (statusline 認帳號時優先讀它) 也一樣，讀不到或不是非負的數字就照 80 秒 (2.1.346 實測，e2e 情境 `idle-after-block` 把它設成 5000 時 `idle_prompt` 在回合結束約 5.1 秒後發出)。不多等，是因為 `stopped` 還沒逾時的期間，這個 session 既不自己 compact，也不能被別人 nudge。逾時之後 phase 讀成 `standby`，一輪裡等待中的 session 可以替它送 `/compact` (故事 11)
- **`stopped` 逾時剛好落在 `idle_prompt` 處理到一半**：`idle_prompt` 先問 helper、再看輸入框，最後才拿鎖寫入 `to-compact`、放鎖後送鍵，這段時間裡逾時可能剛好到了。它在鎖底下寫入 `to-compact` 之前再套用一次逾時，已經過了就回到 `standby` 並設 suppress，不送 `/compact`。因為逾時之後 statusline 與別的 session 都把它讀成 `standby`，別的 session 可能已經替它送了 `/compact`，這時再送自己的就會 compact 兩次 (測試列 `race-ttl-vs-idle-81-*`、`race-ttl-vs-idle-70-*`)
- **`paused` 時說話**：維持 `paused`，只讓 `dirty` 加 1。流程本來就在等使用者，agent 照常回應。帳號或窗口換了也一樣 (故事 20)
- **`to-compact` 時說話**：接手，回到 `standby` 並設 suppress。已經送出的 `/compact` 接著才執行時，照下面〈接手之後在同一個窗口自己 `/compact`…〉當成接手之後的 compact，換不換帳號由 `planned` 決定，不送「繼續」。不論那個 `/compact` 是誰打的 (`PreCompact` 的 `custom_instructions` 其實看得出是流程的 `SMART_COMPACT_PLANNED_COMPACT_TEXT`)，compact 已經發生了，所以趁這次換帳號。這只會在撞時間時發生：流程只在 agent 停下、框是空的時候打 `/compact`，平常不會排隊，只有流程看完框、按 Enter 之前使用者剛好送出訊息才會這樣
- **`compacting` 時說話**：接手，但已經在跑的 compact 不放掉：phase 維持 `compacting`，設 `user_compact=1` 與接手的 suppress (`suppress_takeover=1`)，所以它的 `PostCompact` 照接手之後的 compact 問 `planned`，不送「繼續」。理由跟上一條一樣。手動 compact 期間打的字要等 hook 結束才觸發 `UserPromptSubmit` (spike E6)，所以實際上也只有上一條的撞時間會走到這裡：使用者的 prompt 在流程的 `/compact` 開始時剛好送出，`PreCompact` 先把 phase 改成 `compacting`。這件事在 prompt 第一次拿鎖時就記下 (`user_compact=1`、suppress 先用 `armed_*`，放鎖之後才換成 budget 的窗口)，所以 helper 問到一半時 `PostCompact` 已經進入 `waiting` 也不受影響。第一次拿鎖時還是 `to-compact`、到接手寫入時已經是 `compacting` 或 `waiting` 的也一樣保留。使用者在 `paused` 時自己 compact 的那次，以及接手之後已經在跑的那次 (`user_compact` 已經是 1)，照舊回到 `standby`
- **`waiting` 時說話**：接手，而且立刻結束 `PostCompact`。這只會發生在 auto-compact 的回合裡，因為 Claude Code 這時在按 Enter 時就觸發 `UserPromptSubmit`，而手動 `/compact` 之後打的字會排進佇列，等 hook 結束才送出 (spike E6)。計畫流程的 `UserPromptSubmit` 在狀態檔的鎖底下對記在 `pc_pid` 的 `PostCompact` 送 SIGTERM (跟 `smart-compact unhold` 一樣，畫面上也會多一行 PostCompact hook error)，同一次寫入把 phase 改回 `standby` 並設 suppress，hook 立刻結束，不送任何東西。送 signal 前先比對 `pc_start` 記下的啟動時間，pid 被別的程序重複使用時不送。`PostCompact` 拿不到鎖，所以不會再讀到 `waiting`，正要寫入 `continuing` 的也只會讀到 `standby` 而不送「繼續」，而「繼續」的打字與 Enter 也各在鎖底下確認 phase 還是自己的 `continuing` 才做 (中間等框顯示出「繼續」時不拿鎖，見〈打完字，等框顯示出那段文字才按 Enter〉)。`cswap switch` 正在跑時，signal 等切換與登記板的收尾做完才處理，所以帳號不會切到一半。如果 `planned` 查詢的切換已經做了，帳號就留在新帳號上。正在一輪裡等其他 session 時說話，這個 session 在登記板上維持原樣 (通常是 `compacted`)，不離開那一輪，因為它已經 compact 完，這一輪本來就不用再等它 (故事 9)。`PostCompact` 已經不在 (被 SIGKILL) 時，這個事件開頭的逾時檢查先把 phase 改回 `standby` (故事 7)，prompt 照 `standby` 處理。`pc_pid` 是活著、卻不是 `smart-compact-planned` 的程序時照舊接手，不送 signal
- **`waiting` 而框上方有排隊的訊息**：手動 `/compact` 之後使用者打的字排在佇列裡，`PostCompact` 要送「繼續」時看到 `queued` 就當成使用者接手 (回到 `standby` 並設 suppress，不設 `inputbox_fail`)，不送「繼續」，那則訊息在 hook 結束時送出。送「繼續」之前再看一次框，這時才排進去的也一樣不送 (測試列 `pc-queued-*`)
- **`continuing` 時說話**：使用者的 prompt 不是 `繼續` 本身，所以算接手，回到 `standby` 並設 suppress。接手分兩段：`UserPromptSubmit` 一進來、還沒問 helper 就先拿狀態檔的鎖，寫入 `standby`，suppress 暫時用 `armed_*` 的窗口，放鎖之後才問 helper 算出 budget 的窗口，再拿一次鎖換上去 (只在 phase 還是這次寫下的 `standby` 時換，helper 失敗或沒有 budget 就留著 `armed_*`)。而 `PostCompact` 打「繼續」之前與按 Enter 之前都在鎖底下確認 phase 還是自己的 `continuing`，所以使用者的 prompt 接手之後，「繼續」不會送出疊在它上面 (測試列 `pc-continuing-prompt-*`)。接手剛好落在「繼續」已經打進框、等框顯示它的那一段時，Enter 不按，「繼續」留在框裡。使用者自己打 `繼續` 也只在 `continuing` 時才會被當成系統的訊息
- **使用者自己 `/compact`，或 Claude Code 的 auto-compact**：計畫流程在 `paused` 以外的非 `standby` phase 遇到 `PreCompact` 就接手 (`to-compact` 時的 `manual` compact 例外，見下面。這種接手不算使用者說話，`suppress_takeover=0`)，只有接手之後停在 `compacting` 時的手動 compact 例外，見下面〈接手之後在同一個窗口自己 `/compact`〉的 `PreCompact` 條件。`to-compact` 時的 `manual` compact 一律當成流程自己的 compact (不論是誰打的，compact 已經發生了，跟〈`to-compact` 時說話〉的理由一樣)，`auto` 的照樣接手。`paused` 時不論 `manual` 或 `auto` 都當成流程自己的 compact，照常切帳號但不送「繼續」(故事 20)。`standby` 時只有接手之後的手動 compact 例外 (見下一節)，其他的 (平常的手動 compact、auto-compact) 計畫流程只讓 `dirty` 加 1

handback (四種開頭見故事 2〈由 handback 觸發時不擋，只要求停下〉) 不是使用者說話，計畫流程收到時不改 phase，連 `dirty` 都不加，只做兩件事：`stopped` 時記下它叫醒的回合 (`woken`)，以及把 `pending_inject` 排著的暫停或取消指示當成這次 `UserPromptSubmit` 的 `additionalContext` 帶給主 agent。第二件事是因為主 agent 在等 subagent 時沒有 tool call，回報是它唯一收得到指示的時機。2.1.358 實測，回報在主 agent 還在寫回答時到達的話，回合結束後才觸發這次 `UserPromptSubmit`，一樣帶得到 (e2e 情境 `planned-sub-pause-busy-main`)。同一個 `UserPromptSubmit` 強制流程也有輸出時，這段指示不送出 (〈entry hook 先攔下…〉)。已經停下的 agent 被它叫醒之後，流程看那個回合做了什麼，見故事 1 步驟 6。

### 接手之後在同一個窗口自己 `/compact`，compact 完照計畫切換問要不要換帳號

使用者接手之後，這個窗口不再計畫切換 (suppress)，但他自己 compact 完的那一刻正是換帳號最便宜的時候。所以接手留下的 suppress 帶著 `suppress_takeover=1`，同一個窗口內的手動 `/compact` 照 `paused` 時使用者自己 compact 的規則處理 (故事 20 第 5 點)：

- **哪些接手算**：使用者在 `to-compact`、`compacting`、`waiting`、`continuing` 時送出一般 prompt (上一節，`compacting` 時直接把那次 compact 變成接手之後的 compact)。逾時、`PostCompact` 被 signal 或 `smart-compact unhold` 放開、`PreCompact` 看到別人的 compact、沒有 tmux、輸入框判斷失敗，以及 `/smart-compact-skip` 設的 suppress 都是 0
- **`PreCompact` 的條件**：phase 是 `standby` (或下面說的取消後還停在接手的 `compacting`)、`trigger` 是 `manual`、`suppress=1` 而且 `suppress_takeover=1`、沒有 skip、沒有登記板，而且 suppress 記的帳號與窗口還是現在的。最後一項跟 suppress 失效用同一個比對 (比 helper 的 `current`)，helper 只在其他條件都成立時、拿鎖之前問一次，失敗或沒有用量資料時當成還是同一個窗口。條件在鎖底下再判斷一次，成立就進入 `compacting` 並設 `user_compact=1`。拿鎖之前看到的還是 `to-compact` (所以沒問 helper)、鎖底下卻已經是接手的 `standby` 時，表示使用者的 prompt 剛好在這中間接手，這時放掉鎖去問 helper，再拿一次鎖重新判斷 (只重來一次)。預算與 context 門檻都不看，因為 compact 已經在做了。compact 被取消 (按 Esc，或 Claude Code 回 `Not enough messages to compact`) 而沒有 `PostCompact` 時，phase 停在 `compacting` (`user_compact=1`、`suppress_takeover=1`)。hook 分不出 compact 是在跑還是取消了，所以照一般規則處理：說一句話照〈`compacting` 時說話〉回到 `standby`，記號留著。這段時間再手動 `/compact` 照樣問 `planned`，因為新的 compact 表示上一次已經沒有在跑，phase 重新從 `compacting` 開始。什麼都沒發生的話，900 秒後照 `compacting` 的逾時回到 `standby`，suppress 換成 `armed_*` 的而 `suppress_takeover` 變成 0，之後同一個窗口的手動 compact 就不換帳號。流程自己的 compact 被取消 (`user_compact=0`) 時，第一句話把它變成接手的 compact (phase 仍是 `compacting`)，第二句話才回到 `standby`，這段期間的手動 `/compact` 一樣問 `planned`
- **`PostCompact`**：跟故事 20 第 5 點一樣進入 `waiting`、問 `planned`，`switch` 就開始或加入一輪 (故事 9) 並切帳號，`stay` 或 helper 出錯就不切，一輪還在的話擋到它結束。最後回到 `standby`，不送「繼續」，被擋下的 prompt 與排隊的訊息照它們原本的規則處理。跟故事 20 不同的是 suppress 與 `suppress_takeover` 原樣留著，所以 `stay` 時狀態跟 compact 之前一樣，同一個窗口再手動 compact 一次也會再問。切了帳號時 suppress 的帳號已經不是現在的，下一次計算預算時照常失效。真的 Claude Code 上的整段 (說話接手、`/compact`、切帳號、沒有「繼續」) 由 e2e 情境 `takeover-manual-compact` 驗證
- **不算的 compact**：Claude Code 的 auto-compact、平常 `standby` 時的手動 compact、逾時留下的 suppress、窗口 reset 或帳號換了之後的 compact，以及接手之後又下了 `/smart-compact-skip` 的 session，計畫流程都只讓 `dirty` 加 1，不問 helper，也不開始一輪
- **已經有一輪在進行**：`PreCompact` 時登記板已經存在就不接，這個 compact 照故事 14 由強制流程的 `PostCompact` 擋到這一輪結束。`PreCompact` 之後才出現的登記板由計畫流程的 gate 加入，跟 `paused` 時的 compact 一樣

### 三個使用者指令只作用在計畫切換

- **`/smart-compact-pause`**：先不要 compact。在任何 phase 都設 pause 旗標，`stopped` 時立刻進入 `paused`，`armed` 時等 agent 停下才進入，`standby` 時留到下一次計畫切換，`to-compact` 之後的 phase 只設旗標，這次的 compact 照常進行。細節見故事 20
- **`/smart-compact-skip`**：取消這個窗口的計畫切換，強制切換照舊。跟 pause 一樣由 hook 處理並 block，模型看不到也不跑回合，`dirty` 不加，指令後面多打的文字照故事 20 步驟 3 打回框裡，強制流程看到它什麼都不做。agent 還在做事時下的是例外，它不擋，見下面〈agent 還在做事時下的 skip 讓它接著做，停下之後才下的不會〉。hook 記下 `skip=1` 與這個窗口，也就是 suppress 用的帳號與窗口鍵：helper 的 `current` 加上預算依據的窗口。算不出窗口時，流程進行中用 `armed_*`，否則用請求帳號與它的 hint 的 5 小時窗口，讓 skip 一樣會結束。依當下的 phase：
  - `standby`：只記下 skip，理由是 `SMART_COMPACT_SKIP_REPLY`
  - `armed`：回到 `standby`，主 agent 下一次的 `PostToolUse`，或叫醒它的 handback 那次 `UserPromptSubmit`，注入取消指示 (`SMART_COMPACT_CANCEL_TEXT`)，agent 不會停下 (`_ARMED`)。agent 在那之前就照原本的指示停下時，由那次 `Stop` 送出，agent 接著做 (故事 1 步驟 6)
  - `stopped`、`paused`：回到 `standby`，不設 suppress (`_STOPPED`)，也不送「繼續」，agent 停在那裡等使用者開口
  - `to-compact`、`compacting`、`waiting`、`continuing`：接手，一律回到 `standby` 並設 suppress (`suppress_takeover=0`，`compacting` 也不像說話時那樣把 compact 留下來)，`waiting` 時也停止等待那一輪 (登記板上那一行拿不拿掉見故事 9)，因為使用者要的就是這個窗口別再管它。這時 compact 可能已經在跑或已經完成，所以理由 (`_TAKEOVER`) 只說這個窗口不再計畫切換，這次不換帳號也不送「繼續」，強制切換照舊，不說 compact 取消了
  - 強制流程的 phase：只記下 skip，這次強制切換照常進行 (`SMART_COMPACT_SKIP_REPLY`)
- **skip 也清掉 pause 旗標**：不論在哪個 phase 下 skip 都清掉，因為使用者要的是這個窗口別管它，留著的旗標會讓下一個窗口的計畫切換停下 (測試列 `skip-cmd-pause-flag-*`)
- **skip 的窗口內**：單位完成時計畫流程不進入 `armed`，接手之後的手動 compact 也不換帳號，點名不列它，nudge 也不送它，不論一輪是誰發起的 (故事 18)。強制切換照舊，它自己的 gate 照樣把它拉進強制切換，它的 `PreCompact` 照樣在登記板上記 `compacting`，這一輪也等它 compact 完
- **skip 結束**：計畫流程自己的 `PostToolUse` 算預算時，目前的帳號或那個窗口的 reset 跟記下的不同 (helper 的容許誤差內算相同，跟 suppress 一樣)，就清掉 skip 照常判斷。別的 session 與 statusline 用 statusline 讀的帳號與 hint 判斷，所以失效的 skip 在那裡不算數，不必等它被清掉。`SessionStart` (`startup`、`resume`、`clear`) 與 `/smart-compact-resume` 也清掉它，回到 `standby` 不清。帳號或窗口不知道時當成還有效，helper 的 `current` 暫時沒有用量資料 (`none - 0 0 0 0`) 時也一樣，所以一次 helper 失敗不會清掉使用者的 skip
- **`/smart-compact-resume`**：清掉 pause 旗標、`skip` 與 suppress，然後依當下的 phase 馬上重算，讓暫停或讓開過的流程接著做：
  - `paused` → `stopped`，之後照常等 `idle_prompt` 送 `/compact`。帳號或窗口在 `paused` 期間換了也一樣，`idle_prompt` 會用當下的 helper 重算預算，有空間就送「繼續」
  - `armed` 維持 `armed`，帶著的 pause 旗標取消，agent 停下後照常 compact
  - `standby` 而這時完成一個單位就會進入 `armed` (預算不超過叫停的門檻、在 tmux 裡、context 達到 `SMART_COMPACT_MIN_CONTEXT`) 時直接進入 `stopped`，跟進入 `armed` 一樣記下 `armed_key`、`armed_win`、`armed_resets` 與 `cheap_obs`，不用等下一個單位完成。條件不成立就維持 `standby`，helper 失敗而不知道預算時也一樣。預算是拿鎖之前讀的，鎖底下再看一次帳號與兩個窗口的 reset (跟 `cheap_obs` 一樣的比對)，這段時間別的 session 切了帳號或窗口 reset 了，那份預算就不算數，維持 `standby`。鎖底下讀不到帳號或用量 hint 而拿鎖之前讀得到時 (例如切到一個還沒有 hint 的帳號) 也當成換了
  - `stopped` 維持 `stopped`，但逾時從 resume 重新算，因為 Claude Code 的 `idle_prompt` 計時也從被 block 的指令重新算 (見下面)，不重算的話進入 `stopped` 超過 20 秒後下的 resume 會在 `idle_prompt` 來之前就逾時
  - 其他 phase (`to-compact` 之後的 phase、強制流程的 phase) 只清旗標，phase 不變
- **`/smart-compact-resume 文字`**：指令後面帶了文字，而這次 resume 會帶到要等 `idle_prompt` 的狀態時，這次 resume 不生效。要等 `idle_prompt` 的狀態是結果會是 `stopped` 的情況 (從 `paused`、從 `stopped`，以及會進入 `stopped` 的 `standby`)，以及 `armed`，因為 agent 停下後同樣要等 `idle_prompt`。文字打回框裡之後使用者打的字會讓 `idle_prompt` 不發出，就算發了，框裡是 `draft` 也會進入 `paused`，所以照做只會白做一次，然後逾時回到 `standby`。不生效時 phase (連同 `stopped` 的逾時起點) 與 pause、skip、suppress 都不變，文字照樣打回框裡，理由是 `SMART_COMPACT_RESUME_REPLY_TEXT`，說明後面帶了文字，所以這次 resume 沒有生效。其他情況 (維持 `standby`、`to-compact` 之後的 phase、強制流程的 phase) 照常 resume，文字照樣打回。`standby` 會不會進入 `stopped` 是拿鎖之後才決定的 (見上面)，所以生不生效也照鎖底下的結果判斷，拿鎖前看起來會進入 `stopped`、鎖底下發現帳號或窗口換了而維持 `standby` 時，照常 resume。預算只在拿鎖前看到 `standby` 時讀，所以別的 hook 在這中間把 phase 改成 `standby` 時，鎖底下沒有可用的預算，帶文字的 resume 這時放鎖重讀一次再拿鎖，還是對不上時保守地當成會進入 `stopped` 而不生效。不帶文字的 resume 不重讀，維持 `standby`

`/smart-compact-pause`、`/smart-compact-resume` 與 `/smart-compact-skip` 由 hook 處理並 block (故事 20 第 2、3 點，agent 還在做事時下的 skip 除外)，模型看不到也不跑回合，`dirty` 也不加，它們的 skill 只剩名稱、中文說明與 `disable-model-invocation: true`，因為沒有 skill 的 slash command Claude Code 不認得，`UserPromptSubmit` 根本不會觸發。resume 的理由依結果是 `SMART_COMPACT_RESUME_REPLY_STOPPED`、`_ARMED`、`_STANDBY`、`_LATER` 其中一個，帶了文字而不生效時是 `_TEXT`，指令後面多打的文字不論生不生效都照 pause 的規則打回框裡。helper、預算與 transcript 只在可能進入 `stopped` 時讀，而且都在拿鎖之前，鎖底下重讀 phase 才決定。`/smart-compact-standby` 已經由 resume 取代並拿掉，`/smart-compact-exempt` 由 skip 取代並拿掉，以前的 `<!-- smart-compact:… -->` 標記也不再辨識，它們現在都只是一般 prompt，舊的 `/ideal-compact-*` 也是。

spec #92 只說 skip 記下這個窗口，沒說算不出窗口時怎麼辦，也沒說 `SessionStart` 清不清它。實作時算不出窗口就依序退回 `armed_*` 與 statusline 讀的 5 小時窗口，因為只記帳號的 skip 會撐到帳號換了才結束，而 `SessionStart` 照 suppress 的規則清掉它。點名、nudge 與 statusline 在別的 session 判斷 skip 時不問 helper，只看 statusline 讀的帳號與 hint，所以 hint 沒有更新時可能晚一點才發現窗口換了。

**resume 進入 `stopped` 之後由 `idle_prompt` compact**：指令被 block 時沒有模型回合，但 Claude Code 2.1.346 在被 block 的指令之後，一樣會在使用者 `messageIdleNotifThresholdMs` (預設 60000) 沒打字時發出 `idle_prompt` (#97 在 Docker 實測，計時從 block 重新算)。收尾時加了 e2e 情境 `idle-after-block` 每次升級後重驗：門檻設成 5 秒時，回合結束 2 秒後下被 block 的指令，`idle_prompt` 在指令之後約 5.1 秒才發出 (從回合結束算約 7.5 秒)，這一個 `idle_prompt` 已經發出之後再下一次被 block 的指令，也會再發出一個，一樣從指令重新算。所以照 `stopped` 原本的規則等它，hook 不另外送鍵，逾時也照舊。指令後面多打的文字被打回框裡時這個 `idle_prompt` 等不到，所以那時 resume 不生效 (見上面的 `/smart-compact-resume 文字`)。

**resume 與別的 session 的 nudge 同時發生**：nudge 只送給 phase 讀成 `standby` 或 `armed`、而且沒有帶著 pause 旗標的 session，`paused`、還沒逾時的 `stopped`，以及帶著旗標的 `standby` 與 `armed` 都不送 (故事 11)。resume 清掉 `standby` 或 `armed` 的旗標之後，下一圈的 nudge 就會照常送。所以 resume 把 `paused` 改成 `stopped` 不論落在 nudge 判斷之前或之中，nudge 都不送，`/compact` 只由這個 session 自己的 `idle_prompt` 送一次 (測試列 `race-resume-paused-before-nudge`、`race-resume-paused-during-nudge`)。`standby` 進入 `stopped` 剛好落在 nudge 選中它之後、送鍵之前時，nudge 的 `/compact` 照樣送出，而這個 session 的 `PreCompact` 看到不是自己送的 compact 就接手回到 `standby`，之後的 `idle_prompt` 什麼都不送，所以也只有一次 (`race-resume-standby-during-nudge`)。這要靠 nudge 的 `/compact` 比 `idle_prompt` 早到，而 nudge 打進閒置 session 的 `/compact` 會馬上執行，`idle_prompt` 則要等使用者 `messageIdleNotifThresholdMs` (預設一分鐘) 沒打字才發。

### agent 還在做事時下的 skip 讓它接著做，停下之後才下的不會

agent 收到停下的指示之後，使用者下 `/smart-compact-skip` 都不會 compact，但是 agent 接下來做什麼，看下指令的當下它在不在做事：

- **還在做事**：agent 照原本的指示停下之後，馬上收到「compact 已經取消」，開始下一個回合接著做。被別的 session 的訊息或 subagent 的回報叫醒、正在處理的回合也算
- **已經停下、閒著**：agent 停在那裡等使用者開口，流程不送「繼續」，因為停下之後才下 skip 的使用者，通常正在想下一步要做什麼，agent 不該自己動起來

回合進行中送出的 slash command，Claude Code 先排隊，等回合結束才觸發它的 `UserPromptSubmit`，所以兩種 skip 都在 `Stop` 之後才到，差別在隔多久。做事時下的在 `Stop` 的 hook 都結束之後約 0.1 秒就到，停下之後才下的要等使用者看到 agent 停下再打完指令。所以計畫流程在 agent 寫標記停下時記下時刻 (`marker_up`)，skip 到的時候 phase 還是 `armed`、`stopped` 或 `paused`，而且離那個時刻不超過 `SMART_COMPACT_SKIP_AT_WORK_SEC` (1 秒)，就當成做事時下的。

這時 skip 照上面的規則記下，但是不 block。這則 prompt 放行，帶著 `SMART_COMPACT_CANCEL_TEXT`，agent 就從這裡開始新的回合。模型看到的只有指令本身與這段文字，因為 skill 沒有內文，而指令後面多打的文字跟著指令一起送到，不打回框裡。使用者看到的是 `UserPromptSubmit says:` 加上原本的一行說明。取消跟著這則 prompt 送出，所以不留給下一次 tool call，而這則 prompt 跑一個回合，所以 `dirty` 加 1 (e2e 情境 `planned-skip-midturn`、`planned-skip-midturn-tool`、`planned-skip-midturn-woken`)：

- **1 秒怎麼來的**：從 `Stop` 到 skip 的間隔，等於最慢的那個 `Stop` hook 跑多久，再加約 0.1 秒 (2.1.358 實測，CPU 只剩 0.2 顆時約 0.5 秒)，而看到 agent 停下才開始打指令的人，1 秒內打不完。指令早就打在框裡，停下後 1 秒內才按 Enter 的話，仍會讓 agent 接著做
- **別的 plugin 的 `Stop` hook 拖超過 1 秒時，做事時下的 skip 會被當成停下之後才下的**：一樣不 compact，但是 agent 停在那裡，使用者說「繼續」它才接著做。界線不為了這種 hook 放寬，因為放寬之後，停下才下的 skip 就會讓 agent 自己動起來 (hook 跑 0.3 秒與 3 秒的 e2e 情境是 `planned-skip-midturn-plugin`、`planned-skip-midturn-slow-plugin`)
- **最近一次停下沒有標記時照舊 block**：agent 不是照指示停下，例如在問使用者問題，所以讓它停。流程還在 `armed` 時，取消的指示留到下一次 tool call 或有標記的停止才送
- **排在前面的先跑**：skip 前面還排著背景通知或使用者的 prompt 時，Claude Code 先跑那些回合，skip 看的是最後那個回合有沒有寫標記停下 (e2e 情境 `planned-skip-midturn-notices`)
- **按 Up 收回的 skip 沒有執行過**：所以 agent 照常停下。之後再送出就算停下之後才下的 (e2e 情境 `planned-skip-midturn-up`)
- **skip 後面還排著 `/smart-compact-resume` 時，agent 先接著做**：那個回合結束後 resume 才執行，照當下的預算決定，預算不夠就進入 `stopped`，等 `idle_prompt` 送 `/compact` (e2e 情境 `planned-skip-midturn-resume`)
- **一則 skip 只作用一次**：它執行時才記下窗口，之後 agent 在新的回合做到窗口 reset，流程也照常在新的窗口計畫切換 (e2e 情境 `planned-skip-midturn-window`、`planned-skip-done-then-resume`)
- **claude 被關掉或當掉時還排著的 skip 就沒了**：`--resume` 不會恢復它，流程也不受影響 (e2e 情境 `planned-skip-resumed`)
- **強制流程已經啟動時照舊 block**：帳號已經到門檻，照常 compact 並切帳號 (e2e 情境 `planned-skip-midturn-forced`)
- **放行的 skip 一樣要過 gate**：強制流程平常不理這個指令，而放行的會跑一個回合，所以照 handback 的規則處理。帳號剛好在這時到門檻而要先 compact 時，agent 收到的是停下指示而不是取消，compact 並切完帳號後由「繼續」接著做。它不像使用者的 prompt 那樣被擋下、之後再送回，因為那時 agent 已經閒著，送回的 skip 只會被 block。gate 直接切帳號或在等帳號時，切完、等到之後 agent 才收到取消並接著做 (e2e 情境 `planned-skip-midturn-limit`，測試列 `skip-at-work-*`)
- **由 entry 決定一次**：兩個流程平行跑，計畫流程一記下 skip 就改掉 phase，強制流程自己去讀可能讀到改過的。所以分派之前由 entry 判斷，用 `SMART_COMPACT_SKIP_AT_WORK` 告訴兩邊

### 強制切換期間的 prompt 在 compact 前照常送出，在等待時被擋下保存，等待結束後送回

強制切換沒有使用者指令，使用者也不能取消它。

- **觸發的那則 prompt 被擋下**：見故事 2，切完帳號後自動送出
- **`queued`、`stopping`、`compacting` 時說話**：prompt 照常送出，不跑 gate，也不擋。如果還有沒送到主 agent 的停下指示 (`stop_pending=1`)，就跟著這次 `UserPromptSubmit` 送出。計畫流程這邊只讓 `dirty` 加 1
- **一輪進行中被擋住 (`held=1`) 時說話**：記下 prompt 並擋下，跟觸發流程的那則 prompt 一樣，等這一輪結束後照故事 2 的規則送回 (故事 14 的〈使用者對被擋住的 session 說話〉)
- **自己的 `waiting` 時說話**：跟 `held=1` 時一樣記下 prompt 並擋下，不跑 gate，等 `PostCompact` 這次等待結束後照故事 2〈由使用者的 prompt 觸發時…〉的規則送回 (Claude Code 放回框裡後寬鬆比對，確定的文字一樣才按 Enter。被擋下的是 slash command 時由程式放回，圖片照圖檔路徑還原。做法見故事 14 的〈使用者對被擋住的 session 說話〉)。強制流程自己打的 `/compact` 是手動 compact，之後打的字會排隊到 `PostCompact` hook 結束才送出 (那時框是 `queued`，所以也不送「繼續」)。只有這次 compact 其實是 auto-compact 時 (步驟 6 兩種 `trigger` 都算)，按 Enter 時就觸發 `UserPromptSubmit`，等帳號或等這一輪的期間才會收到 prompt。擋下時同一個鎖裡把 `interrupted` 改成 0，因為使用者的 prompt 取代了「繼續」，所以之後不論 prompt 有沒有送回 (使用者清空或改了框、框上方有排隊的訊息、擋下它的 hook 一直沒結束) 都不送「繼續」。觸發流程時存下的 prompt 也被新的這則蓋掉，只留最後一則。handback 不擋，照常跑 gate，但 phase 已經是 `waiting`，gate 不帶 `defer`，helper 說要切時直接切或等名單，不會再啟動流程。這次等待中沒有擋下使用者的 prompt 時，之後照常送「繼續」
- **gate 正在睡 (故事 8)**：被擋住的是那一次 `PreToolUse` 或 `UserPromptSubmit` 的 hook。gate 睡在回合中的 `PreToolUse` 時，之後送出的 prompt 在按 Enter 時就觸發自己的 `UserPromptSubmit`，跑自己的 gate 一起等。睡在 `UserPromptSubmit` 時，下一則 prompt 的 hook 要等這個 hook 結束才開始 (見故事 2〈送出輸入框草稿分七步，每一步先看框再按下一個鍵〉的〈由 prompt 或 handback 觸發時交給背景程序〉)

### 結束等待的方法是 kill

正在等帳號的 `PostCompact` 收到 SIGTERM 或 SIGHUP (entry 會轉給還活著的流程) 時立刻結束，以 1 退出 (Claude Code 會多顯示一行 PostCompact hook error)，不送任何東西。`cswap switch` 正在跑時例外，兩個流程都等切換與登記板的收尾做完才處理 signal。計畫流程回到 `standby` 並設 suppress，強制流程回到 `standby`。gate 的 `PreToolUse`/`UserPromptSubmit` 被 kill 時則什麼都不寫。`smart-compact unhold` 送的就是這個 SIGTERM，不必自己找 pid (故事 18)。

## 5. subagent 能啟動流程，也會在兩個單位之間被請停下，但不能讓流程進入 `stopped`

以下都從程式碼確認，事件是否觸發的部分依據 2026-11-19 的 spike (Claude Code 2.1.328，記錄在 `docs/superpowers/specs/2026-11-19-hwap-compact-before-switch-design.md`)，我沒有在目前版本的 Claude Code 上重新驗證。

### subagent 只觸發 tool 事件與 handback

- **`PreToolUse`、`PostToolUse`**：subagent 的每個 tool call 都會觸發，輸入帶有 `agent_id`。兩個流程都用「輸入有沒有 `agent_id`」區分主 agent 與 subagent
- **`Stop`**：只在主 agent 回應結束時觸發。subagent 結束觸發的是 `SubagentStop`，而這個事件沒有註冊。compact 本身也會觸發一次 `SubagentStop` (摘要用的 agent)，同樣不會進到 hook
- **`UserPromptSubmit`**：subagent 回報結果 (`<agent-message `、`<task-notification>`) 與背景 shell 結束 (`<task-notification>`) 會以主 agent 的 `UserPromptSubmit` 進來，兩個流程都靠開頭認出它們，計畫流程在這裡帶出 subagent 呼叫排隊的文字
- **`Notification`、`PreCompact`、`PostCompact`、`SessionStart`**：屬於整個 session，跟 subagent 無關
- spike 也發現 Agent tool 一律在背景執行，即使要求前景也一樣，所以主 agent 不會被 subagent 卡住而無法 `Stop`

### 在計畫流程裡 subagent 能進入 `armed`，但不能讓流程進入 `stopped`

- **能偵測單位完成、能進入 `armed`**：subagent 用 `log.sh` 寫進度檔時，它的 `PostToolUse` 一樣會找出進度檔、記錄歷史、算預算，不超過叫停的門檻時一樣進入 `armed`，停下的指示直接印給這個 subagent (故事 1 步驟 4)。同一次 `PostToolUse` 的文字到不了主 agent，所以主 agent 那一份存成 `pending_inject=pause`，等主 agent 下一次 `PostToolUse`，或叫醒它的 handback 那次 `UserPromptSubmit` 帶出，phase 仍是 `armed` 才送。取消指示也一樣存成 `cancel`，送出時 phase 必須是 `standby`，不符合就丟掉
- **停下的 subagent 由主 agent 用 `SendMessage` 接著做**：hook 不能替主 agent 叫它，所以主 agent 收到的暫停指示、compact 的摘要指示與取消指示都提到要叫同一個 subagent。2.1.358 實測，`SendMessage` 用 agent 的名稱或 id 叫得回已經回報完的背景 subagent，它帶著原本的對話接著做，`agent_id` 也不變 (e2e 情境 `planned-sub-pause`、`planned-sub-skip`)
- **不做帳號變化的重新評估**：`armed` 期間「帳號或 reset 變了就重算」只在主 agent 的 tool call 上做
- **會讓流程離開 `stopped`**：`stopped` 時任何 `PostToolUse` 都當場重算預算，退回 `armed` 或取消 (故事 1 步驟 6)，不分主 agent 或 subagent。那次的指令提到 `log.sh` 時，同一次就接著數完成的單位。實際上很少發生，因為進入 `stopped` 要求 `background_tasks` 是空的
- **不能讓流程進入 `stopped`**：標記只從 `Stop` 的 `last_assistant_message` 檢查，subagent 在最後一則訊息寫 `[[STOP_FOR_COMPACT]]` 也沒有作用。而且只要有背景 subagent 在跑，主 agent 的 `Stop` 就因為 `background_tasks` 不是空的而不會進入 `stopped`，所以暫停指示要求 agent 先等它們跑完

### 在強制流程裡 subagent 能啟動流程，停下指示留給主 agent

- **能啟動流程，但不會被告知**：subagent 的 `PreToolUse` 遇到 gate 要切換時，條件成立一樣進入 `queued` 並打入 `/compact`，但不輸出停下指示 (subagent 照常做事)，改設 `stop_pending=1`。主 agent 下一次 `PreToolUse`、`PostToolUse` 或 `UserPromptSubmit` (handback 或使用者的 prompt) 帶出 `SMART_COMPACT_STOP_TEXT`，並設 `interrupted=1`
- **主 agent 原本閒著時，計畫流程叫停過、使用者沒有下 pause、流程也不在 `paused`，才送「繼續」**：主 agent 正在等背景工作時，沒有 tool 事件可以帶出指示，`/compact` 在 session 閒著時立刻執行。啟動時計畫流程在 `standby`、`paused`，或帶著 pause 旗標的 `armed`、`stopped` 的話，`interrupted` 保持 0，compact 後強制流程什麼都不打，背景 subagent 跨過 compact 繼續跑，它的 handback 會叫醒主 agent。在沒帶旗標的 `armed` 或 `stopped` 的話，啟動時就設 `interrupted=1`，compact 後照樣送「繼續」(故事 3)。`armed` 時使用者打字不算要它先等，因為程式分不出打的是「先等我」還是補充一句話，要確定先等就用 `/smart-compact-pause`
- **`queued`、`stopping`、`compacting` 時一律放行**：subagent 的 tool call 不跑 gate
- **subagent 的 tool call 不會被當成 compact 失敗**：`compacting` 時主 agent 呼叫 tool 代表 compact 失敗 (不會有 `PostCompact`)，強制流程回到 `standby` 再跑 gate。subagent 的 tool call 不算，因為背景 subagent 在 compact 期間照樣會跑
- **`waiting` 時跑完整的 gate**：subagent 的 tool call 可能在這裡等帳號，或直接切換 (有一輪在進行時是等名單，見故事 19)

### context 不算 subagent 的紀錄

smart compact 算 context 時從 transcript 的尾端往回找主對話最後一筆 assistant 紀錄 (`"type":"assistant"`，而且 `isSidechain` 不是 `true`)，把 `message.usage` 的 `input_tokens`、`cache_read_input_tokens`、`cache_creation_input_tokens` 加起來。`isSidechain: true` 的紀錄 (B5 的 plan 記載 subagent 的紀錄會出現在主 transcript 的尾端，用量很大) 直接跳過，所以一個讀了很多檔案的 subagent 不會讓主對話看起來超過 200000。三個欄位加起來是 0 的紀錄 (Claude Code 自己寫的 `<synthetic>` 訊息，例如撞到用量上限的錯誤) 也跳過。

## 6. context 不到 200000 的 session 不參與，強制切換直接切帳號

compact 後的 context 本來就還有約 83k 到 133k，context 不到 200000 時 compact 省下的重讀量很少，不值得讓 agent 停下。所以兩種流程開始之前都先看 context 有沒有達到門檻 (`SMART_COMPACT_MIN_CONTEXT`)：

- **計畫切換不進入 `armed`**：單位完成、預算不超過叫停的門檻、有 tmux，但 context 不足時維持 `standby`，什麼都不注入。第三行仍然顯示橘色的預算，只是沒有 `[armed]`。這個檢查只用在進入 `armed`，已經 `armed` 之後 context 變小 (不可能自然變小，除非 compact 了，而 compact 會讓計畫流程接手) 也不會取消
- **強制切換直接切帳號**：gate 第一次回 `switch <n>` 之後，強制流程啟動時第一個檢查就是 context，不足就不啟動流程，再呼叫一次 gate 當場 `cswap switch`。沒有 `/compact`、沒有停下指示，使用者的 prompt 也不擋，第三行不出現 phase。agent 在新帳號上繼續工作，下一次請求全價重讀這段不長的 context。機器上還有別的 session 要 compact 時，這個 session 不當場切，而是暫停到它們 compact 完再跟著換 (故事 10 的 C)
- **不升級**：計畫流程在 `armed`、`stopped` 或 `paused` 時也一樣，context 不足就不升級，直接切帳號 (故事 3)，有別的 session 要 compact 時改成暫停 (故事 10 的 C)

邊界情況：

- **剛 compact 完**：最後一個 `compact_boundary` 之後還沒有 assistant 紀錄，視為小於門檻。這也避免 `/compact` 回「Not enough messages to compact」之後 `PreCompact` 有觸發而 `PostCompact` 不會來，流程卡在 `compacting`
- **全新 session**：檔案讀得到但沒有任何 assistant 紀錄，視為小於門檻
- **剛好 200000**：達到門檻 (`>=`)
- **讀不到 transcript**：檔案不存在、讀不到、缺 `tac`/`grep` 等工具、jq 與 python3 都沒有，或 parser 印出看不懂的東西，都視為達到門檻，也就是 B5 之前的行為。這時故事 1 最後提到的保護就失效了，計畫切換可能每完成一個單位就 compact 一次 (B5 執行紀錄記載，沒有另外處理)

## 7. 出錯與少見的情況大多靠逾時回到 `standby`

### compact 一直沒完成時，逾時讓流程回到 `standby`

| phase | 逾時 | 逾時後 |
|---|---|---|
| 計畫的 `to-compact`、`continuing` | 120 秒 (`SMART_COMPACT_SENT_TTL_SEC`) | `standby`，suppress 從 `armed_*` 複製 |
| 計畫的 `to-compact`、`continuing`，打了字還在等框顯示出那段文字 | 等框的程序還活著時不逾時。程序不在了 (例如被 SIGKILL) 就照上一列，從 phase 設定那一刻算 120 秒。等超過 1 秒、框才顯示出文字時，從按下 Enter 那一刻重新算 120 秒 (1 秒內就顯示的照打字時設定的時間算)，等到上限放棄時不重設 | 同上 |
| 計畫的 `compacting` | 900 秒 (`SMART_COMPACT_COMPACT_TTL_SEC`) | 同上 |
| 計畫的 `stopped` | `messageIdleNotifThresholdMs` 加 20 秒，預設 80 秒 | 同上 |
| 計畫的 `waiting` | `pc_pid` 那個程序已經不在 (不看時間) | 同上，並離開登記板 (見下一節) |
| 強制的 `stopping` | 120 秒 (`SMART_COMPACT_STOPPING_TTL_SEC`) | `standby`，刪掉保存的 prompt |
| 強制的 `queued`、`stopping`，有程序在等輸入框 (等框看得懂才打 `/compact` 的背景程序，或送出輸入框草稿、打 `/compact` 時暫停等框的強制流程) | 那個程序已經不在 (不看時間) | 同上 |
| 強制的 `compacting` | 900 秒 | 同上 |
| 強制的 `waiting` | `pc_pid` 那個程序已經不在 (不看時間) | 同上 |

兩個流程都查同一份表。程序「不在」的意思是 pid 不存在、只剩沒人回收的殭屍程序，或記了啟動時間而對不上 (PID 被別的程序重複使用)，`pc_pid` 是 0 也算不在。逾時是在下一個 hook 事件開頭才檢查並寫回檔案的 (計畫流程的 `PostToolUse` 快速路徑與強制流程的 `PostToolUse` 不檢查)。計畫流程在 `stopped` 時，handback 叫醒的那個回合 (輸入的 `prompt_id` 等於 `woken`) 的 `PostToolUse` 與 `Stop` 也不檢查，因為 `stopped` 的秒數算的是回合結束之後等 `idle_prompt` 的時間，而那個回合 (故事 1 步驟 6) 可能比 80 秒長。別的回合是使用者用 `!` 跑指令開始的，照樣檢查，否則已經放手的窗口會因為一個指令又回來 compact。statusline 用同一套規則，所以逾時的 phase 在畫面上馬上顯示成 `standby`，不用等事件。`armed`、`paused` 與強制的 `queued` 沒有逾時，因為 `armed` 由預算或使用者結束，`paused` 等的就是使用者 (故事 20)，而 `queued` 在這個回合的 `Stop` 變成 `stopping` 之後才開始計時。強制流程還有程序在等輸入框時，`queued` 與 `stopping` 都只看那個程序還在不在，因為 `/compact` 還沒打或還沒按 Enter，等多久要看框什麼時候回到看得懂、預期的樣子 (例如對話框關掉、以 `/` 開頭的輸入框草稿被改掉，故事 2)，不是 `/compact` 排好之後一直沒開始。計畫流程打了 `/compact` 或「繼續」、還在等框顯示出那段文字時，等框的程序還活著就不逾時，因為等框的上限跟 120 秒的逾時一樣長，照時間算的話，Enter 可能在流程已經逾時回到 `standby` 之後才送出，`/compact` 的話這次 compact 計畫流程就不認得 (不換帳號也不送「繼續」)，「繼續」的話送 Enter 前重新拿鎖時看到 `standby`，「繼續」就留在框裡。等框的程序不在了則退回從 phase 設定那一刻算的 120 秒，不是立刻逾時。另外強制流程在 `compacting` 時看到主 agent 呼叫 tool，就判定 compact 失敗，立刻回到 `standby` 並照常跑 gate。

### compact 失敗時不再等它，照樣切帳號，並告訴 session 停下指示已經作廢

帳號撞到用量上限時送出 `/compact`，摘要請求本身就被拒絕，畫面出現 `Error during compaction: You've hit your 5-hour limit`。這時沒有 `PostCompact`，而兩個流程都靠 `PostCompact` 往下走，所以被叫停的 session 沒有人叫它接著做，其他 session 也會等它的 `compacting` 900 秒。

compact 失敗之後，這一輪就不再管這個 session 的 compact，跟 context 不到 200000 的 session (故事 6) 一樣：

- 登記板記 `skipped`，其他 session 不等它，也不再送 `/compact` 給它
- 照原本的規則切帳號 (沒有帳號能用就等)，切完不補 compact
- `/compact` 的錯誤寫著撞到用量上限 (`You've hit your … limit`) 時，目前的帳號就是用完了，不管 cswap 上次讀到多少。切換中的流程在問 helper 之前，把那個窗口以 100% 寫進用量 hint 檔 (週上限寫 7 天窗口，其他寫 5 小時窗口)，helper 就回 `switch` 或 `wait`。寫的是送出摘要請求的那個帳號，也就是 `PreCompact` 時記下的請求帳號 (見〈釘帳號時，請求用的帳號以 cswap 為準…〉)。處理失敗時請求帳號已經換成別的就什麼都不寫，因為別人已經切過了，而把新帳號標成用完會讓它再被切走。計畫切換是在到門檻之前 compact 的，摘要請求本身就可能把用量推到滿而 cswap 還沒讀到，少了這一步會沒切帳號就叫 session 接著做
- 目前帳號的 `rejected` 還有效時 (`current` 最後多一個欄位) 不寫 hint 檔，因為 helper 已經照真正的恢復時間把它算成用完。這時錯誤文字的窗口與時間不能信。釘帳號時，Claude Code 看到的拒絕是本機的代理轉回來的，代理填的是所有被拒絕的帳號裡最早恢復的那一個的窗口與另外算的時間，不一定是送出請求的這個帳號的。所以這個帳號用完的是 5 小時窗口時，訊息可能寫成每週上限，反過來也會，而照文字寫可能把還沒滿的 7 天窗口標滿
- 其他錯誤 (例如伺服器 500) 不寫 hint 檔，切不切照原本的規則
- 本來 compact 完要送「繼續」的 session，改送 `SMART_COMPACT_FAILED_TEXT`：「compact 失敗了，系統已經直接切換帳號。先前要你停下、等 compact 的指示已經失效，請從剛才停下的地方接著做。」停下指示與「compact 之後系統會叫你繼續」還留在對話裡，只送「繼續」收不回它
- 被別的 session 代送 `/compact` 的閒置 session 什麼都不送。使用者自己的 `/compact` 失敗而沒有在切帳號時什麼都不做
- 計畫流程在 `paused` 時 (故事 20) 只切帳號，由使用者自己接著做

怎麼判斷這次 compact 真的失敗了，根據的是下面這些行為，都在 Claude Code 2.1.358 接假 API 實測過：

- `PreCompact` 時把這次的 `prompt_id`、transcript 大小、`trigger` 與請求帳號記在 session 目錄的 `smart-compact-compacting`，`PostCompact` 刪掉它
- 做摘要的 agent 失敗時會發出 `StopFailure`，帶 `agent_id` 而沒有 `agent_type` (一般 subagent 兩個都帶，主回合兩個都不帶)，`prompt_id` 跟 `PreCompact` 的相同
- 只看這個事件不夠，因為 context 太長時第一次摘要失敗也會發出它，Claude Code 丟掉最舊的訊息重試之後又成功。所以 `/compact` 要等到 transcript 在那之後出現 `Error during compaction:` 的紀錄才算失敗。hook 執行時這筆紀錄不一定寫好了，entry hook 就在裡面等，`PostCompact` 先到就結束，最多等 900 秒
- 自動 compact 不寫這筆紀錄，改看主回合：摘要 agent 的 `StopFailure` 之後，同一個 `prompt_id` 的主回合也發出 `StopFailure` 才算失敗。只有摘要失敗而主請求成功時，回合照常做完，不處理
- 「Not enough messages to compact」與按 Esc 取消不發出 `StopFailure`，照原本的逾時處理

### `PostCompact` 程序被殺掉時，兩個流程都在下一個事件回到 `standby`

- **SIGTERM、SIGHUP**：見故事 4，兩個流程都會清理
- **SIGKILL**：不會執行任何 trap。兩個流程都記了 `pc_pid`，下一個事件發現那個程序不在了就當成逾時 (上表)。statusline 用同一條規則，所以畫面上馬上顯示成 `standby`，但它不寫狀態檔也不碰登記板，這些等下一個事件。被殺的 gate 最後寫的名單檔在下一個事件之前還在，也可能還算新鮮 (35 秒內)，所以 statusline 讀到的原始 phase 是 `waiting` 而顯示成逾時時不讀名單檔，第二行不顯示 `⏸  Paused: waiting for …`
- **計畫流程也離開登記板**：被殺的 `PostCompact` 裡的 gate 沒辦法自己離開那一輪，所以逾時的那個事件替它做：登記板上這個 session 那一行還是被殺的 gate 留下的 `compacted` 時拿掉它 (在機器鎖底下確認，而且登記板要還是當時看到的那一輪，換成新的一輪就什麼都不改)，登記板上沒有別的 session、也沒有還有效的切換權時連登記板一起刪 (只刪當時看到的 `gen`)，再刪掉自己的名單檔，跟 gate 發現 phase 不再是自己的 `waiting` 時一樣 (故事 9)。登記板上沒有這一行時不碰登記板，因為強制切換剛開始的一輪在第一個 session `PreCompact` 之前一行都沒有，看起來像空的。那一行已經是別的狀態時也不碰，因為下一個事件是 `PreCompact` 時，entry 同時跑的強制流程可能已經把它記成 `compacting`，這一輪要等它 compact 完。逾時發生在 `PreCompact` 時，計畫流程也不拿掉那一行，而是在機器鎖底下把仍是 `compacted` 的那一行改成 `compacting` (跟強制流程記的一樣，時間是現在)，登記板也不刪。兩個流程誰先跑結果都一樣，而拿掉的話，計畫流程先跑時這一行會有一瞬間不在登記板上，拿著切換權的 gate 可能剛好在這時切帳號，這個 session 卻正要 compact。全機共用的 `hwap-hold-until` 不清，因為別的 session 的 gate 可能剛寫過。強制流程的 `waiting` 逾時不碰登記板，它那一行維持 `compacted`，這一輪本來就不等它
- **claude 本身結束**：兩個流程等待時都會檢查 claude 程序還在不在，不在就停止等待，不送任何東西

### 讀不到 transcript 時當成 context 夠大

見故事 6。

### 沒有 tmux 時不會自動 compact

平常打 `claude` 會由啟動器開在 tmux 裡 (〈打 `claude` 就開在 tmux 裡，Ctrl+Z 暫停的是 tmux client〉)，所以會落到這裡的是啟動器照原樣執行 claude 的情況 (VS Code 的終端機、不是 tty、非互動的子指令、機器上沒有 tmux)，以及繞過啟動器在 tmux 外執行的 claude：

- 計畫切換永遠不進入 `armed`。已經 `armed` 時發現後端不見了，回到 `standby` 並注入取消指示。`stopped` 或 `waiting` 時發現沒有後端，就放手：回到 `standby` 並設 suppress (不算使用者說話，`suppress_takeover=0`)
- 強制切換直接切帳號，跟沒有 smart compact 之前一樣
- 繞過啟動器、直接在 screen 裡執行的 claude 也算沒有 tmux。在 tmux pane 裡開 screen、再在 screen 裡直接執行 claude 時，claude 帶著那個 pane 的 `TMUX`，screen 第一個 attacher 還在時 pane 也還是 claude 的上層程序，但送進 pane 的鍵會落到 screen 當下顯示的視窗，所以 claude 與 pane 之間有名為 `screen`/`SCREEN` 的程序時也不算 tmux (經過啟動器時兩種情況都會另開自己的 tmux session)
- `SessionStart` 印出 `smart-compact: disabled (not in tmux)`，VS Code 的終端機是 `disabled (VS Code terminal)`。headless 的 claude (`-p`、`--print`) 沒有輸入框，視為沒有後端，也不印這行
- 有進度檔而第三行因為預算變成橘色時，多出 ` · no auto-compact: no tmux`
- `/smart-compact-pause` 這類指令後面多打的文字打不回框裡，存在 session 目錄的 `smart-compact-typeback`

### 輸入框判斷不了時寧可不送

- **計畫流程**：在 `idle_prompt` 或 compact 後送鍵前看到 `unsure` 或對話框時接手 (pane 停在 tmux 的 copy mode 例外，先等使用者，見故事 4) (回到 `standby` 並設 suppress)，同時設 `inputbox_fail=1`，第三行顯示 ` · input box check failed`，下一次讀框成功時清掉。compact 後遇到輸入框草稿或排隊的訊息 (`draft`、`queued`) 也接手，但不設這個旗標，`idle_prompt` 遇到這兩種則進入 `paused`。打進框的 `/compact` 或「繼續」一直沒顯示時不按 Enter (〈打完字，等框顯示出那段文字才按 Enter〉)
- **強制流程**：啟動時框看不懂 (`unsure`，包括暫存位被占用而輸入框草稿以 `/` 開頭、開頭跟 handback 一樣，或讀不到它的第一列) 時照常啟動並要求 agent 停下，由背景程序等框看得懂才打 `/compact` (故事 2 的〈輸入框看不懂時照常要求停下，等框看得懂才打 `/compact`〉)，遇到對話框則停在 hook 裡等它關掉。遇到輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿讓 hook 擋下 (故事 2)，任何一步看到的框不是預期的樣子就暫停重看，不按下一個鍵。Ctrl+S 之後框沒有變空、送出輸入框草稿之後 `/compact` 沒送出，或 `/compact` 一直沒顯示在框裡而沒按 Enter 時，把流程放回去直接切帳號。compact 後框裡有輸入框草稿時照〈compact 之後，框裡有輸入框草稿時照樣送「繼續」〉送，被擋下的 prompt 照寬鬆比對，確定的文字一樣才按 Enter。有排隊的訊息時什麼都不送，送鍵前也再看一次框，沒送的都留一行說明
- **背景程序**：compact 後等被暫存的輸入框草稿回來、替輸入框草稿送「繼續」的背景程序把說明寫到 session 目錄的 `smart-compact-restore.log`，最後一行是 `restore follower done`，claude 結束或等超過 `SMART_COMPACT_RESTORE_GIVEUP_SEC` 秒就放棄。啟動時等框看得懂的背景程序也寫在這裡，最後一行是 `box follower done`，它重看框沒有時間上限，claude 結束或流程不再等它時才結束。計畫流程在 `stopped` 或 `continuing` 等使用者離開 copy mode 的背景程序也寫在這裡，最後一行是 `copy mode follower done`
- **tmux 的 copy mode**：強制流程、計畫流程與 nudge 都等使用者在 copy mode 裡閒置 `SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC` 秒才退出 (〈hook 靠打字進輸入框來 compact 與送「繼續」〉、故事 11 的步驟 4)

### 切帳號失敗時換下一個候選，不會無限重試

- 切帳號時看 `cswap switch` 的結束碼，再用 helper 的 `accounts` 確認目標真的變成 active，兩者都成立才算成功。`cswap switch` 最多 30 秒，忽略 TERM 再 5 秒後強制結束
- 失敗的帳號進入這次等待的排除名單，之後問 helper 都帶 `--exclude`，helper 改提下一個候選。計畫流程的 `PostCompact` 讓 `planned` 查詢與 gate 共用同一份名單。有登記板時失敗的帳號也記在登記板上，整台機器在這一輪都不再試它 (故事 16)
- 剛切成功的帳號 helper 又提一次，視為沒生效，也加進名單。helper 提了名單上的帳號 (表示它不理會 `--exclude`) 時，gate 放棄這次判斷，照 helper 錯誤處理
- stderr 會出現 `smart-compact: switching to account <n> failed …` 或 `… did not take effect`
- **helper 出錯**：`cswap list` 超過 30 秒或輸出看不懂時，gate 印出 `smart-compact: cswap check failed (…); skipping rate-limit gate for this turn`，放行這個回合。在 `PreToolUse`/`UserPromptSubmit` 以結束碼 1 結束 (non-blocking error，用 2 的話 Claude Code 會中止這個回合)，在 `PostCompact` 則照常送「繼續」。statusline 第二行顯示 `⚠ hwap error:<原因>`
- **目前登入的帳號不是 cswap 管的**：helper 回 `unmanaged` 時，gate 執行一次 `cswap add` 把它納管，成功就重新判斷。失敗或逾時就放行，在 stderr 提示手動執行，600 秒內不再嘗試。statusline 顯示 `⚠ not managed by cswap: run cswap add`

### session 重開時兩個流程都歸零

`SessionStart` 的 `source` 是 `startup`、`resume` 或 `clear` 時，計畫流程回到 `standby` 並清掉 `skip`、pause 旗標、suppress、在看的進度檔與已數過的單位數 (`dirty` 保留，它記的是已經發生的事)，強制流程回到 `standby` 並刪掉保存的 prompt。`source` 是 `compact` 時只更新 `mux` (給點名用)，流程不動，因為那是流程自己造成的。

### 部署新版本時要重開所有 Claude Code session

- `tasks/smart-compact.yml` 先裝 `hwap-helper.sh` (statusline 也裝它)，再依序部署四個 `smart-compact-*.sh` 函式庫、三支 hook script、`smart-compact` 指令、`common-helpers.sh` (最後才換，理由見〈函式庫依「誰會呼叫」分成五個檔…〉)、zsh completion 與三個 skill (`smart-compact-pause`、`smart-compact-resume`、`smart-compact-skip`)，接著用一個 task 刪掉以前部署過的四個 skill (`ideal-compact-skip`、`ideal-compact-standby`、`smart-compact-exempt`、`smart-compact-standby`)，從 `settings.json` 移除舊的兩支 hook (`ideal-compact.sh`、`high-watermark-auto-pause.sh`) 的註冊、刪掉這兩支舊 script，最後註冊新的 entry。第二次執行不會再有變更
- Claude Code 在 session 啟動時讀進 `settings.json` 的 hook 設定，所以部署前就開著的 session 每個事件仍呼叫已經刪掉的 `ideal-compact.sh` 與 `high-watermark-auto-pause.sh`，找不到 script，新註冊的 `smart-compact.sh` 也不會被呼叫，gate 跟著失效 (B2 執行紀錄)。所以部署之後要把開著的 Claude Code session 都結束再重開 (用 `--resume` 接回原本的對話也可以)，新的 hook 才會生效
- 部署當下還在跑的舊 hook 程序 (例如正在等帳號的 `PostCompact`) 會用舊程式碼讀寫舊的狀態檔，仍然可能切帳號、送「繼續」。spec 說「部署時正在進行的舊流程會中斷，回到待命」，這只對新的 hook 呼叫成立 (B3 執行紀錄)
- spec C 部署之後，已經開著的 session 要到下一次 `SessionStart` (包括 compact 之後的那一次) 才有 `mux`，在那之前點名把它當成沒有 tmux，不等它，也不替它送鍵
- spec F 部署之前在 screen 裡開著的 session (狀態檔記著 `mux=screen`) 一律當成沒有 tmux：不會自動 compact，點名不等它，nudge 也不替它送鍵。重開之後由啟動器開在 tmux 裡
- 部署當下還睡在舊版 gate 裡的行程不看登記板，醒來就直接切換
- 新版本不讀舊的 `ideal-compact-state`、`hwap-compact-state`，也不刪它們，舊檔留在 `/tmp` 直到重開機。用量的歷史也不讀舊的 `smart-compact-history`，因為那是照整個 task 記的，數字比一個單位大很多，混進平均會讓預算算得太少。所以升級後第三行的預算會顯示 `?`，要重新累積幾個單位才會有數字，第一次計畫切換也要等到那時

## 8. gate 單獨運作時，帳號全部用完就讓 agent 停在 hook 裡等

沒有流程在跑、目前帳號用完、而且沒有別的帳號能用時，不會有 compact，也沒有 phase，只有 gate。

1. **擋住的是 hook 本身**：主 agent 或 subagent 的 `PreToolUse`，或使用者的 `UserPromptSubmit`，強制流程呼叫 gate，helper 回 `wait <resume> <reset>`。gate 不拒絕 (從不輸出 deny 或 exit 2)，而是在 hook 裡睡，所以那個 tool call 或 prompt 就停在那裡。timeout 是 691200 秒，足以撐過 7 天窗口的最壞情況
2. **每 2 分鐘重新問一次**：每一圈都重新問 helper，最多睡 120 秒，所以帳號被 enable、新加了帳號或提早 reset 都能很快發現。所有帳號都不知道何時 reset 時，helper 回 `wait <現在+300> 0`，gate 就睡滿這 300 秒再問
3. **statusline 顯示暫停**：第二行出現 `⏸  Paused, resuming in <時間>`。gate 每一圈都把 `<resume>` (reset 時間加 120 秒緩衝) 寫進 `/tmp/claude-<uid>/hwap-hold-until`，reset 剛過、cswap 已經說可以用但緩衝還沒過完時，statusline 靠這個檔繼續顯示
4. **reset 之後放行**：帳號在 reset 時間加上 120 秒緩衝之後才算恢復，因為 cswap 對用完的帳號大約 10 分鐘才重抓一次，剛 reset 時可能還回報舊的百分比。helper 回 `ok` 時清掉 hold 檔並放行。如果時間還沒到等待中的那個 reset，卻已經 `ok`，代表是別的帳號變得可以用了，就不必等緩衝
5. **等待途中出現可切的帳號**：helper 改回 `switch <n>` 時，因為 gate 帶著 `defer`，它回傳 5，強制流程照故事 2 檢查能不能先 compact，可以就啟動流程，不行就直接切
6. **回合計時不含等待**：強制流程在 gate 放行之後才寫 `turn_start`，所以等帳號的時間不算進 statusline 顯示的回合時間

計畫流程的 `PostCompact` 與強制流程的 `PostCompact` 也用同一個 gate 等帳號 (故事 1 步驟 10、故事 2 步驟 7)，差別只在它們不帶 `defer`，所以 helper 說 `switch <n>` 就當場切 (機器上還有別的 session 要 compact 時改成等它們，見故事 10)。

## 9. 計畫切換 compact 完發現更好的帳號時開始一輪，先 compact 完的 session 等其他 session 各自 compact

情境是 A、B 兩個 session 都跑在 tmux 裡。A 做一組 ticket，一個單位接一個做，B 在做別的事，context 也超過 200000。帳號還沒用完，所以兩邊的 gate 都放行。

**A 的 phase 變化**：同故事 1 一路到 `waiting`，在 `waiting` 等 B，切完帳號後 `continuing` → `standby`

**B 的 phase 變化**：照它自己 compact 的方式，見步驟 4

**登記板**：沒有 → `started`、`gen`、`session A compacted` → `session B compacting` → `session B compacted` → `switching` → 刪掉

1. **`armed`、`stopped` 不開始一輪**：A 在 `armed`、`stopped` 時預算可能回升而取消，也可能還要好幾個單位才停下，這時就開始一輪的話，其他 session 的 compact 會被擋很久，而 A 最後可能根本不切。所以這段期間不碰登記板 (測試列 `planned-armed-no-round`)
2. **A compact 完，`planned` 說要換帳號時開始一輪**：A 的 `PostCompact` 進入 `waiting` 並記下 `pc_pid`，然後以 planned 模式呼叫 gate 挑帳號。helper 的 `planned` 回 `switch 2` 時，gate 在機器鎖底下建立登記板 (已經有就沿用)，把 A 記成 `compacted`，再點名。B 正在工作 (`busy`)、有 `mux`、context 夠大、cache 還熱，所以在名單上。名單不空就不切，每 15 秒 (`SMART_COMPACT_ROUND_POLL_SEC`) 重新點名一次並寫名單檔，helper 的答案沿用，最多每 120 秒 (`SMART_COMPACT_ROUND_ASK_SEC`) 重問一次。等待沒有逾時，因為一個單位要做多久無法預估，使用者隨時可以用豁免或 unhold 介入 (故事 18)
3. **`planned` 回 `stay` 或錯誤時沒有一輪**：這時 A 跟故事 1 一樣交給 gate，帳號能用就送「繼續」。但如果已經有別人的一輪在進行，A 在 gate 之後會被擋到那一輪結束 (故事 14)。A 等待期間 `planned` 改口說 `stay`，A 也不再等。planned 模式的 gate 這時只回 1，自己不刪登記板，A 的 `compacted` 留在上面，接著呼叫的一般 gate 得到 `ok`，才照故事 15 問 `planned` 並刪掉登記板。這個問題全機每 120 秒最多問一次，剛被別人問過的話登記板會留著，A 就留在擋到一輪結束的等待裡，直到某個 gate 清掉它 (故事 14)，所以 A 的「繼續」與其他 session 的放行最多晚 2 分鐘
4. **B 不被打斷**：B 的 gate 問 helper 得到 `ok`，照常放行。因為登記板存在，gate 會順便問 `planned` 這一輪還需不需要，全機每 120 秒最多問一次 (登記板的 `checked`)，回 `switch` 就讓登記板維持原樣，回 `stay` 才結束這一輪。B 在工作，所以也沒有人替它送鍵 (故事 11 只送閒置的)
5. **B 用任何方式 compact 都算數**：
   - B 自己的計畫流程走到 `to-compact` 時，它的 `PreCompact` 把 B 記成 `compacting`，`PostCompact` 記成 `compacted`，接著它也以 planned 模式的 gate 問 `planned`，得到 `switch` 就加入同一輪
   - 使用者在 B 手動 `/compact`，或 Claude Code 對 B auto-compact 時，B compact 完被擋住 (故事 14)，擋住它的 hook 也會替這一輪做決定
   - B 的帳號用量碰到門檻時，B 的 gate 得到 `switch`，照故事 10 的 B 進入強制切換，也就是說 A 等待的上限就是用量碰到門檻
   - 使用者豁免 B，或在 B 下 `/smart-compact-skip` (故事 18)
6. **名單空了，誰先拿到切換權誰切**：可能是 A 的 gate 下一圈先發現名單空了，也可能是 B 的 hook 先發現。拿到切換權的那一個重問 helper、續期、`cswap switch`、刪掉登記板 (故事 15)。另一個發現登記板不見了就重問 helper，這時目前帳號已經是新帳號，`planned` 回 `stay`、gate 回 `ok`，不會再切。手上舊的 `switch 2` 不算數，見下面的〈舊答案不會開新的一輪〉
7. **兩邊各自送後續的鍵**：A 回到故事 1 的步驟 11，打入「繼續」。B 如果是自己的計畫流程或強制流程 compact 的，也照各自的規則送「繼續」或重送被擋下的 prompt，手動 compact 或 auto-compact 則什麼都不送 (測試列 `planned-round-other-planned-joins`、`planned-round-other-forced-joins`、`planned-round-joins-existing-done`)

**舊答案不會開新的一輪**：gate 的 `switch 2` 屬於它問之前看到的那一輪。那一輪在它拿到答案以後才結束時，答案就過時了，gate 重問 helper，而不是拿它建新的登記板，因為新的一輪會等所有需要 compact 的 session，要切去的帳號卻可能已經是目前帳號 (#82)。gate 用兩樣東西認出那一輪結束了：

- **登記板換了**：它看到的那份登記板不在了，或換成別的 `gen`。等待中留著的答案、刪登記板時剛好在問的答案都是這樣 (測試列 `gate-planned-kept-answer-round-gone`、`gate-answer-round-gone`)
- **結束標記變了**：每刪一份登記板就寫一次 `smart-compact-round.ended`。gate 問的時候沒有登記板，而另一個 session 在它等答案的期間開了一輪、切完又刪掉，前後都看不到登記板，只有這個標記會變 (測試列 `gate-planned-whole-round-meanwhile`)

**還沒登記自己登記板就不見了也重問**：gate 剛加入登記板、還沒登記自己就發現登記板不見了，也是重問，而不是把答案留給「沒有登記板」，否則下一圈沒有登記板時會把它當成還在等的那一輪 (測試列 `gate-planned-round-gone-before-mark`、`gate-default-round-gone-before-mark`)

**計畫切換中被打斷的 session 仍在名單上，skip 的不在**：B 如果是在 `stopped` 時被使用者打斷 (進入 `paused`，故事 20)，或在 `to-compact` 之後的 phase 被接手 (回到 `standby`、設 suppress)，點名照樣等它，因為 `paused` 與 suppress 只代表 smart compact 不要主動 compact 它，切帳號仍然會讓它全價重讀 (測試列 `planned-round-suppress-still-waited`)。B 下過 `/smart-compact-skip` 的話，這個窗口內點名不等它，A 下一圈就切 (測試列 `planned-round-skip-not-waited`)，因為使用者要的就是這個窗口別管它，切帳號之後它全價重讀是使用者接受的代價。

**使用者在 A 等待時說話**：A 的 `UserPromptSubmit` 照故事 4 對 A 的 `PostCompact` 送 SIGTERM，A 回到 `standby` 並設 suppress，hook 立刻結束，不送任何鍵。正在 `cswap switch` 時，切換做完 (也清掉登記板) 才結束 (測試列 `waiting-prompt-during-switch`)。A 那一行在登記板上維持原樣 (通常是 `compacted`)，不把它從登記板拿掉，因為 A 已經 compact 完，這一輪不用再等它，而這一輪切帳號時 A 跟著換 (測試列 `waiting-prompt-*`)。A 的 `PostCompact` 被 SIGKILL 時，A 的下一個事件把 `waiting` 當成逾時，同樣回到 `standby` 並設 suppress，但把 A 那一行 (`compacted`) 從登記板拿掉，下一個事件是 `PreCompact` 時改成 `compacting` (故事 7)。A 的 phase 被其他方式改掉時 (例如 `SessionStart` 或 `/smart-compact-skip`)，或 claude 本身結束時，A 的 gate 下一次檢查時發現 phase 不再是自己的 `waiting` 就停止等待，A 不切帳號也不送「繼續」。登記板上那一行拿不拿掉看 A 停在哪裡：

- **在 planned 模式的 gate 裡等名單** (compact 完挑帳號的那一次，或擋到一輪結束的等待 (故事 14) 每 120 秒第一次呼叫的 gate，兩者都只在 `planned` 回 `switch` 時才等名單，也就是計畫切換開始或加入的一輪)：在機器鎖底下把 A 那一行從登記板拿掉，登記板上沒有別的 session、也沒有還有效的切換權時連登記板一起刪 (只刪自己看到的 `gen`) (測試列 `planned-round-skip-while-waiting`)。A 剛 compact 完，context 很小，所以點名不會再等它
- **在一般模式的 gate 裡等名單** (`planned` 沒有回 `switch`，帳號用完而由 `PostCompact` 接著呼叫的 gate 加入的強制的一輪，或擋到一輪結束的等待裡第二次呼叫的 gate)，**或在擋到一輪結束的等待兩次 gate 之間的睡眠裡**：只停止等待，不動登記板，那一行照舊留著 (通常是 `compacted`，一般模式的 gate 加入時 A 還沒有記錄的話是 `skipped`)，因為只有 planned 模式的 gate 會把自己那一行拿掉。A 已經 compact 完，這一輪不等它也沒有關係

**statusline**：

- A 在等 B 時，第二行是 `⏸  Paused: waiting for 1 session to compact: <B 的專案>`，B 有使用者取的名稱時接 ` (<名稱>)`。第三行有進度檔時仍然顯示 `📋 … budget …`，沒有 `[waiting …]` 標籤
- B 照常工作時畫面上沒有任何跟這一輪有關的字，因為只有在等名單的 gate 會寫名單檔。要知道有人在等 B，得看 A 的 statusline，或用 `smart-compact status` (B 那一列的 `smart compact` 欄是 `… · to compact`)
- 不在名單上的 session (例如 context 不到 200000) 也沒有變化，照常在舊帳號工作，切帳號時跟著換

## 10. 帳號到門檻時開始的一輪，其他正在工作的 session 在下一個 tool 事件被拉進來

情境是 A、B 都在 tmux 裡工作，context 都超過 200000。C 也在工作，但 context 只有 100000。帳號 1 的 5 小時窗口到了 95%，helper 對每個 session 都回 `switch 2`。

**A、B 的 phase 變化**：各自 `standby` → `queued` → `stopping` → `compacting` → `waiting` (先等對方，再等帳號) → `standby`

**C**：沒有 phase，C 的 tool call 停在 `PreToolUse` 的 gate 裡

**登記板**：A 的 gate 建立 → `session C skipped` → `session A compacting` → `session A compacted` → `session B compacting` → `session B compacted` → `switching` → 刪掉

1. **A 的 gate 開始一輪**：A 的下一個 `PreToolUse` 時 gate 得到 `switch 2`，先建立登記板，再因為帶著 `defer` 回 5。之後同故事 2，A 進入 `queued`，打入 `/compact`，注入停下指示。不論 A 接著能不能進入強制切換，登記板都已經建好
2. **B 在下一個事件被拉進來**：登記板擋住了切換，所以帳號還是帳號 1，B 的下一個 `PreToolUse` (主 agent 或 subagent 的都算) 也得到 `switch 2`。登記板已經存在就沿用，gate 回 5，B 一樣進入 `queued`。沒有人需要通知 B，因為帳號到門檻是每個 session 都看得到的事 (測試列 `second-pulled-in-b-follows`)。如果觸發的是使用者送出的 prompt，那則 prompt 照故事 2 被擋下保存
3. **A 先 compact 完，在 `PostCompact` 等 B**：A 的 `PreCompact` 把 A 記成 `compacting`，`PostCompact` 先記 `compacted` 再呼叫 gate。gate 得到 `switch 2`，點名發現 B 還在名單上 (`busy` 或 `compacting`)，就不切，每 15 秒點名一次，同時照故事 11 的時機替閒置而 cache 還熱的 session 送 `/compact`。A 的 phase 是 `waiting`，不送「繼續」(測試列 `second-pulled-in-a-waits`)
4. **B compact 完，名單空了，只切一次**：B 的 `PostCompact` 記 `compacted`，它的 gate 點名時名單是空的 (A 是 `compacted`，自己不算)，於是拿到切換權、重問 helper、`cswap switch 2`、刪掉登記板。A 的 gate 下一圈發現登記板不見了，重問 helper 得到 `ok`，放行。也可能是 A 先拿到切換權，結果一樣只切一次 (測試列 `second-pulled-in-done`)
5. **兩邊都照故事 2 的步驟 8 送後續的鍵**：gate 放行之後還有一道檢查，登記板還在 (例如新帳號也用完，已經開始下一輪) 就繼續擋住 (故事 14)，不在就回到 `standby`，`interrupted=1` 的送「繼續」，被擋下的 prompt 重新送出

**C 不參與，但它的 gate 也不切**：

- C 的 `PreToolUse` 一樣得到 `switch 2`，回 5 之後強制流程發現 context 不到 200000，不能啟動 (故事 6)。這時當場切帳號會搶在 A、B compact 之前，所以不帶 `defer` 的 gate 先把 C 記成 `skipped` (這一輪不等它)，再點名，名單上還有 A、B 就暫停，C 那個 tool call 停在 hook 裡
- 名單空了之後，C 的 gate 也可能是拿到切換權的那一個。別人切完之後 C 重問 helper 得到 `ok`，tool call 照常執行
- 走這條路的還有沒有 tmux 的 session，以及計畫流程正在 `waiting`、`continuing` 的 session。框裡有輸入框草稿或暫時看不懂的 session 不走這條路：強制流程照常啟動，照故事 2 用 Ctrl+S 暫存或送出輸入框草稿，看不懂的框等它看得懂再打 `/compact`，這一輪照常等它
- 計畫流程正在 `to-compact`、`compacting` 的 session 不走這條路：它的 gate 放行事件，不記 `skipped`，也不切 (故事 3)。`compacting` 時主 agent 的 tool 事件除外：compact 進行中主 agent 不會跑 tool，出現就代表那次 compact 失敗了，照上面的規則記 `skipped`。`to-compact` 的 session 接著由自己的 `PreCompact` 記成 `compacting`，這一輪會等它，切換交給它的 `PostCompact`。它走這條路的話，點名不算自己，名單在它的 `PreCompact` 之前可能已經空了，就會搶在它的 compact 之前切帳號

**只有一個 session 時**：一樣會建立登記板，但點名是空的，A 的 `PostCompact` 馬上拿到切換權並切換，結果跟故事 2 相同，登記板只存在一下子。

**statusline**：

- A 的第三行依序是 `[queued]`、`[stopping]`、`[compacting]`，等 B 時沒有標籤，第二行是 `⏸  Paused: waiting for 1 session to compact: <B 的專案>`。B 比 A 晚，所以通常只有 A 看得到這段文字。切完帳號或等帳號時也沒有標籤
- C 暫停時第二行是 `⏸  Paused: waiting for 2 sessions to compact: <A 的專案>, <B 的專案>`，第三行不變。A、B 變成 `compacted` 之後就從清單上消失
- 同一時間如果帳號都用完 (helper 回 `wait` 而不是 `switch`)，就不會開始一輪，那是故事 8 的情況

## 11. 閒置而 cache 還熱的 session 由等待中的 session 送 `/compact`，等正在工作的 session 開始 compact 才送，快冷掉的立刻送，冷了就不送

情境是一輪正在進行 (故事 9 或 10)。D 在 tmux 裡閒置 (Claude Code 的 `status` 是 `idle` 或 `shell`)，20 分鐘前才用過，context 250000。閒置的 session 沒有任何 hook 事件，所以它不可能自己被拉進來。

**D 的 phase 變化**：`standby` (或 `armed`) → `waiting` (`held=1`) → `standby`

**登記板**：`session D sent` → `session D compacting` → `session D compacted`

1. **誰送**：每個在等名單的 gate 每一圈 (15 秒) 都送一次 nudge，包括 `PostCompact` 裡等其他 session 的 gate、因為登記板而暫停的 `PreToolUse` gate (故事 10 的 C)，以及被擋住的 hook 裡的 gate。名單空的時候不送。強制切換開始的一輪，帶 `defer` 的那一步不送，所以要等到第一個不帶 `defer` 的 gate 開始等名單才有人送。另外，帳號可用的 gate 每 120 秒確認一次這一輪還要不要切 (故事 15，全機只有一個 gate 問)，`planned` 說 `switch` 時這個 gate 也照同樣的規則送一次 nudge。發起一輪的 session 被 unhold 之後 (故事 18)，可能沒有任何 gate 在等名單，閒置的 session 就靠這個 120 秒的確認才有人送
2. **什麼時候送**：D compact 完會被擋到這一輪結束 (故事 14)，期間使用者打的字與別的 session 傳來的訊息都排著，到 `PostCompact` 結束才送進 D (2.1.358 實測)，所以不急的 D 要等名單上正在工作的 session 也開始 compact 了才送，以免 D 早早被擋住而別人還要做很久。cache 快冷掉的 D 等不了，馬上送：
   - **cache 快冷掉的立刻送**：D 的 cache 剩下的時間不超過 TTL 的 18% (1 小時是 10.8 分鐘，`SMART_COMPACT_NUDGE_SOON_PCT`)，等待中的 gate 下一圈就送，不管別人在不在工作。依據是 Claude Code 的 idleCompaction 在 cache 剩 10% 時自己 compact (用量接近上限時跳過)，gate 120 秒一次的確認約佔 3.3%，再留約 5% 餘裕
   - **其餘的等正在工作的 session**：名單上每個 `status` 是 `busy` 的 session 在登記板上都已經是 `compacting` (不到 900 秒) 才送，`compacted`、`exempt`、`skipped` 的與在這個窗口下了 `/smart-compact-skip` 的本來就不在名單上 (點名就把它們排除了)。登記板上是 `sent` 或超過 900 秒的 `compacting` 都還算在工作。卡在對話框的 (`status` 是 `waiting`，故事 12)、phase 是 `paused` 的、`standby` 或 `armed` 而帶著 pause 旗標的 (故事 20) 不算在內，因為它們不會自己 compact，算進來的話閒置 session 只能等到 cache 快冷掉。送鍵的 gate 自己的 session 也照這個規則
   - **送鍵的 gate 自己的 session 也算**：名單從不列出自己，但自己是 `busy`、還需要 compact、登記板上沒有標記 (或只有 `sent`) 時一樣算在工作。等名單的 gate 都先把自己記成 `compacted` 或 `skipped`，所以只有帳號可用、正在工作的 session 做 120 秒確認時會碰到這種情況
   - 快冷掉的 session 不等任何人，而 gate 在等名單或做 120 秒的確認時才會送。所以所有 session 都能參與的強制一輪裡，發起者 A 停下並 compact 完、在 `PostCompact` 開始等之前仍然沒有人送
3. **挑出要送的 session**，全部成立才送：
   - 不是自己，`sessionId` 沒有空白 (登記板寫不下)
   - `status` 是 `idle` 或 `shell`。`busy` 的由它自己的 gate 處理，`waiting` 的卡在對話框 (故事 12)
   - 點名說它需要 compact，也就是 cache 還熱、context 夠大、有 `mux`。cache 已經冷掉 (超過 1 小時沒有請求) 的不在名單上，也不送，因為它切帳號後本來就要全價重讀，這時 compact 只會多花舊帳號的用量
   - 登記板上沒有它，或它是 `sent` 而已經超過 120 秒 (`SMART_COMPACT_SENT_TTL_SEC`)，或它是 `compacting` 而已經超過 900 秒 (`SMART_COMPACT_COMPACT_TTL_SEC`，它的 compact 沒有完成)
   - 它的 phase 照 statusline 的讀法 (逾時的算 `standby`) 是 `standby` 或 `armed`。其他 phase 代表它自己的 compact 已經排好、進行中或剛結束，再送一次會 compact 兩次，或搶走它的摘要指示與「繼續」。還沒逾時的 `stopped` 也不送，因為它在 `idle_prompt` (預設約 60 秒) 會自己送 `/compact`，而 `idle_prompt` 一直沒來的話，逾時 (`messageIdleNotifThresholdMs` 加 20 秒，預設 80 秒) 之後就會被送。`paused` 也不送，因為使用者明確說了先不要，而 `paused` 沒有逾時 (故事 20)
   - 它沒有帶著 pause 旗標 (`/smart-compact-pause`，故事 20)。`standby` 或 `armed` 而帶著旗標的跟 `paused` 一樣不送也不記，這一輪照樣等它，直到使用者自己 compact、resume、在那裡下 `/smart-compact-skip`，或用 `smart-compact exempt`。帳號或窗口換了之後也一樣，旗標只由使用者解除 (測試列 `nudge-pause-flag-account-switched`)。挑完到送鍵之間才設旗標的，送鍵前在機器鎖底下再看一次，就不送也不記 (測試列 `nudge-pause-flag-*`)
   - 它沒有在這個窗口下 `/smart-compact-skip` (故事 4)。挑完到送鍵之間它才下 skip 的話，送鍵前在機器鎖底下再看一次，就不送也不記 (測試列 `nudge-skip-after-pick`)
   - cache 快冷掉，或沒有正在工作的 session 擋著 (見步驟 2)
4. **一個一個看輸入框再送**：每個候選先在鎖外檢查輸入框，再拿機器鎖重讀登記板，確認還沒人送，然後：
   - 框是 `empty` 或 `placeholder` 時，打入 `/compact ` 加 `SMART_COMPACT_NUDGE_COMPACT_TEXT`，等框顯示出整段文字才按 Enter (見〈打完字，等框顯示出那段文字才按 Enter〉，nudge 在登記板的鎖裡打字，所以只等 3 秒)，Enter 送出了才記 `session D sent`。3 秒內框沒顯示出來就不按 Enter 也不記，下一圈看到框裡正好是這段文字時只補 Enter。這段摘要指示說明這次 compact 是因為機器要切帳號、不是使用者要求的，並要求摘要保留做到哪裡、完成了什麼與每一個還在等使用者回答的問題，有待接續的 subagent 時也保留它的名稱或 id、停在哪、剩哪些單位。它不叫 D 接著做，也不叫 D 停下來等使用者，因為 D 可能在等別的 session 回報，照著等的話，compact 之後收到回報也不會處理
   - 框是 `draft` 時照下面〈框裡有輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿，這一輪照常等它〉先在鎖底下記 `sent` 佔住，再把輸入框草稿移開或送出、送 `/compact`，這一輪照常等它。例外是框裡的文字剛好是這段 nudge (去掉空白後相同)，代表上次文字送到了而 Enter 沒送到，這時只補送 Enter 並記 `sent`
   - 框是 `dialog` (對話框開著)、`queued` (上方有排隊的訊息) 或 `unsure` (例如找不到框) 時什麼都不做也不記，下一圈再看
   - D 的 pane 停在 tmux 的 copy mode 時，D 的使用者可能正在捲動或框選，退出會把畫面跳回最底下，所以照強制流程的規則等使用者閒置 (〈hook 靠打字進輸入框來 compact 與送「繼續」〉)。還沒閒置的那一圈框算 `unsure`，不送任何鍵、不記 `sent` 也不記 `skipped`，這一輪照常等 D。閒置計時記在 D 自己的 session 目錄 (`smart-compact-copy-mode`)，所以下一圈不論是哪一個 gate 來看，都接著同一個計時。從使用者最後一次移動游標、捲動或框選起滿 `SMART_COMPACT_TMUX_COPY_MODE_IDLE_SEC` (120 秒) 之後的第一次看框，才送 `-X cancel` 退出，接著照上面的規則送。D 的使用者自己退出的話，下一圈就照常送。cache 快冷掉的 D 也一樣等，因為快冷掉的門檻 (1 小時的 TTL 是 10.8 分鐘) 遠比閒置時間長。看完框到送完鍵之間才進入 copy mode 時也不退出：Ctrl+S 之後等框變空的那一步，以及送出輸入框草稿的每一步，都照故事 2 的規則等 copy mode，最多 `SMART_COMPACT_SEND_COPY_MODE_MAX_SEC` (600 秒)。這些步驟都在下面說的脫離背景程序裡做，所以 gate 不會跟著等，佔住的 `sent` 過期後別的 gate 也因為背景程序還在而不會再送一次 (測試列 `nudge-copy-mode-*`、`nudge-stash-copy-mode-*`，e2e `nudge-copy-mode`)
   - 兩個等待中的 gate 同時挑到 D 時，第二個在鎖底下看到第一個的 `sent`，所以只送一次 (測試列 `nudge-two-waiters-one-send`)，框裡有輸入框草稿時 Ctrl+S 也只有一次 (測試列 `nudge-two-waiters-one-stash`)
5. **D compact**：D 閒著，`/compact` 立刻執行。`PreCompact` 把 D 記成 `compacting`，D 的計畫流程如果在 `armed`，這時接手 (回到 `standby` 並設 suppress)。`PostCompact` 記 `compacted`，因為這不是 D 自己流程的 compact，D 被擋住直到這一輪結束 (故事 14)
6. **這一輪結束，D 回到 `standby`，什麼都不送**：D 的主回合在 compact 之前就結束了，沒有做到一半的回合要接，所以跟之前一樣停在輸入框。D 原本在 `armed` 的話，可能有 subagent 依暫停指示停下而單位還沒做完，這時也一樣不送 (故事 1 步驟 5)。之後使用者打的字，或別的 session 用 SendMessage 傳來的訊息 (故事 2〈由 handback 觸發時不擋，只要求停下〉)，都照常讓它開始一個回合 (e2e `nudge-peer-report`)

**送了之後一直沒開始 compact**：`sent` 期間 D 仍在名單上。120 秒內沒變成 `compacting` 就視為鍵遺失，下一圈的 gate 重新看輸入框再送一次 (看到自己的文字只補 Enter)。

**開始了卻一直沒 compact 完**：D 停在 `compacting` 超過 900 秒時，點名不再一律等它，只看它還需不需要 compact。D 還閒著、cache 還熱、context 還大的話，它仍在名單上，而 nudge 也把超過 900 秒的 `compacting` 當成跟逾時的 `sent` 一樣，下一圈重新看輸入框再送一次 (測試列 `nudge-compacting-expired`)。

**statusline**：送鍵的 A、C 看到的清單裡有 D，D 變成 `compacted` 之後就消失。D 被擋住時 phase 是 `waiting`，擋住它的 hook 裡的 gate 在等名單時，D 的第二行是 `⏸  Paused: waiting for N sessions to compact: …`。

### 框裡有輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿，這一輪照常等它

D 的框裡有使用者打到一半的字時，送鍵的 gate 看框的方式跟強制流程一樣 (故事 2 的〈框裡有輸入框草稿時，暫存位空著就用 Ctrl+S，被占用就送出輸入框草稿讓 hook 擋下〉)：

- **沒有暫存提示 (暫存位空著)**：截下框裡每一行，送一次 Ctrl+S，確認框在 1 秒內變成 `empty` 或 `placeholder` 才打 `/compact`，打完等框顯示出整段文字 (最多 3 秒) 才按 Enter。框的內容超出畫面或有 `[Pasted text …]` 時照樣按，因為 Ctrl+S 收走的是整段文字，只是存下的行不完整 (`readable=0`)，之後不比對
- **有暫存提示 (暫存位被占用)**：再按 Ctrl+S 會蓋掉使用者自己的暫存草稿，所以照故事 2 的〈送出輸入框草稿分七步，每一步先看框再按下一個鍵〉替 D 送出輸入框草稿，再送 `/compact`。步驟跟強制流程的完全相同，記號寫在 D 的 session 目錄，由 D 的 entry hook 擋下輸入框草稿，Claude Code 把它原樣放回 D 的框裡 (貼上的文字、圖片、超出框高度的都一樣)，暫存草稿留在暫存位。輸入框草稿在 compact 開始前就回到框裡，之後沒有東西要比對，所以 `smart-compact-draft` 只寫帶這一輪戳記的 `mode=send`：D 的 `PostCompact` 看到它就不比對，但之後被擋下的 prompt 遇到框上面有藏起來的列時不送，因為使用者的暫存草稿可能接在它前面 (見〈由使用者的 prompt 觸發時…〉的框太高)。2.1.353 實測 (e2e `nudge-send-hold-prompt`)，D 被擋在 `PostCompact` 的期間使用者送出的 prompt 是排隊，`UserPromptSubmit` 等 `PostCompact` 結束才跑，所以不會被 hold 擋下，送出時叫回框裡的暫存草稿留在框裡，prompt 照打的送出，這條規則在 nudge 這裡只是保險
- **暫存位被占用而輸入框草稿以 `/` 開頭，或開頭跟 handback 一樣**：不送，跟強制流程一樣 (超出框高度時照 `↑ N` 移到第一列讀)，這一圈什麼都不送也不記，下一圈再看 (e2e `nudge-send-handback-draft`)
- **送出交給脫離的背景程序**：佔住之後，送輸入框草稿、送 `/compact` 與之後處理佔住，由一個跟強制流程的背景程序一樣脫離的程序做 (自己的 process group、忽略 SIGHUP、不持有 hook 的輸出)，它的 pid 寫在 D 的目錄的 `smart-compact-nudge-send`，做完刪掉。所以 gate 不會被卡住，gate 的 session 按 Esc 或關掉時 (Claude Code 對 hook 送 TERM) 也不會停在 `/compact` 已打進框、Enter 還沒按的地方 (測試列 `nudge-send-gate-killed`)
- **背景程序本身收到 TERM**：跟 Enter 送不出去 (結束碼 3) 一樣放棄，先把框裡的 `/compact` 清掉、寫放行檔，D 的 hook 就擋下輸入框草稿放回空的框，佔住的 `sent` 留著，pid 檔也刪掉 (測試列 `nudge-send-sender-killed`)。pid 檔裡沒有啟動時間時不算還在送，因為這表示背景程序在寫檔前就結束了，只看 pid 的話，pid 被別的程序重用時 D 會一直被跳過 (測試列 `nudge-send-pid-no-start`)
- **送出輸入框草稿的限制不適用**：七步不能在被送的那個 session 自己的 `UserPromptSubmit` hook 裡跑，因為 Claude Code 在一個 `UserPromptSubmit` hook 跑的時候不執行同一個 session 別的 prompt 的 hook。nudge 只送別的 session，而 D 是閒著的，沒有 hook 在跑 (e2e `nudge-send-draft` 由外部程序送 nudge)
- **控制端等得比較短**：nudge 的控制端最多等 `SMART_COMPACT_NUDGE_SEND_WAIT_SEC` (20 秒) 就放棄，比佔住的 120 秒短，所以佔住不會在送出途中過期。D 的 hook 照自己的 `SMART_COMPACT_SEND_WAIT_SEC` 等，但每次都先看放行檔，控制端放棄時寫下的放行檔讓它立刻擋下，輸入框草稿照樣放回
- **D 的使用者剛好在打字**：送出流程照故事 2 暫停，不另外偵測，控制端等滿上面的時間就放棄，輸入框草稿接在使用者的字後面放回，不會送出 (測試列 `nudge-send-user-types`)。這時佔住的 `sent` 留著 (見下面)，120 秒後才再試，不會每一圈 (15 秒) 都對使用者正在打的框按一次 Enter。nudge 暫停時不在 D 的狀態檔記下正在等輸入框，所以 D 的 `smart-compact status` 說明欄與 statusline 不會出現「看不懂輸入框」或 ` · waiting for a readable input box`，因為 D 自己沒有在跑的流程
- **送出途中 D 的 claude 結束**：控制端記著 D 的 claude 的 pid 與啟動時間，它不在了就馬上放棄，並把記號、拿走的記號與放行檔刪掉，免得之後 `--resume` 同一個 session 時第一則 prompt 被當成輸入框草稿擋下 (測試列 `nudge-send-target-gone`)
- **還在送的 session 不挑**：挑候選時，D 的目錄裡有還活著的 `smart-compact-nudge-send`，或有活著的控制端拿著的記號 (前一個 nudge 的佔住已經過期、或 D 自己的流程正在送)，或有控制端按完 Enter 就被結束、「已按 Enter」的記錄還不到 10 分鐘而記號還沒被 hook 拿走的送出，就跳過。送出輸入框草稿的第 1 步也一樣不按任何鍵 (連讀超出框高度的輸入框草稿第一列的上下鍵都不按)，而且不刪別的控制端還在用的放行檔與拿走的記號 (測試列 `nudge-send-under-way-skipped`、`send-other-control-busy`、`send-other-control-busy-tall`)
- **依賴被送的 Claude Code 會原樣放回**：擋下的 prompt 連 placeholder 與圖片一起放回框裡，是 2026-12-19 在 2.1.35x 實測的。閒置很久的 session 可能還跑著更舊的版本 (自動更新不影響已在跑的程序)，那樣的版本若不放回，輸入框草稿會從框裡消失，只剩 hook 留在 D 的目錄的 `smart-compact-draft-sent.*.json`

移開輸入框草稿要 sleep，而登記板的鎖底下不能 sleep，所以 gate 先在鎖底下記 `session D sent <當下的時間>` 佔住 (不是這一圈開始時的時間，佔住的 120 秒從這裡算)，放開鎖之後才送 Ctrl+S 或送出輸入框草稿，同時等待的另一個 gate 在鎖底下看到這個 `sent` 就不送，所以 D 只會收到一次 Ctrl+S (或一次輸入框草稿的 Enter) 與一次 `/compact` (測試列 `nudge-two-waiters-one-stash`、`nudge-send-two-waiters`)。Ctrl+S 與之後的 `/compact` 也跟送出輸入框草稿一樣交給上面說的脫離背景程序，因為 Ctrl+S 之後 D 的使用者可能進入 copy mode，等框變空最多要等 `SMART_COMPACT_SEND_COPY_MODE_MAX_SEC` (600 秒)，比佔住的 120 秒長。gate 自己等的話，佔住過期後另一個 gate 會再挑中 D、再送一次 `/compact`，而背景程序的 `smart-compact-nudge-send` 讓別的 gate 在它還在跑時跳過 D (測試列 `nudge-stash-copy-mode-second-gate`)。之後依結果處理佔住的 `sent`，這些改動只在登記板還是佔住時那一輪、上面還是自己佔住的那一行時才做，D 自己的 `PreCompact` 已經寫了 `compacting`，或登記板已經換成另一輪的話就留著：

- **`/compact` 送出了**：`sent` 留著。送出輸入框草稿時 `/compact` 叫回的暫存草稿存不回暫存位的話，暫存草稿在框裡、輸入框草稿接在它下面，D 的 `smart-compact-restore.log` 留一行說明
- **`/compact` 打進框裡而 Enter 可能沒送到**：`sent` 留著，120 秒後那一圈重看。暫存位空著時不再按 Ctrl+S，因為框裡現在是 `/compact`，再按會把它存進暫存、蓋掉使用者的輸入框草稿，程式重讀一次框，框裡剛好是這段文字就再補一次 Enter，還是送不到就什麼都不再送，120 秒後的那一圈看到半送出的 nudge 只補 Enter。送出輸入框草稿時，框裡剩下的 `/compact` 開頭會先清掉再放行，清不掉時輸入框草稿接在它後面放回，這種框以 `/` 開頭，之後也不會被送出
- **Ctrl+S 之後框沒有變空** (例如對話框正好在這時跳出來)：把佔住的 `sent` 改成 `skipped`，這一輪不等它，也不打 `/compact`
- **Ctrl+S 之後 D 一直停在 copy mode，到了 600 秒的上限**：不打 `/compact`，`smart-compact-draft` 留著，D 的 `smart-compact-restore.log` 寫明輸入框草稿在暫存位、清空框再按 Ctrl+S 叫回。佔住的 `sent` 不改，但它 120 秒就過期了，背景程序結束時 pid 檔也刪掉，所以之後的某一圈會重新看 D 的框：還在 copy mode 就照步驟 4 等閒置，退出之後框是空的 (草稿還在暫存位)，就打 `/compact`。這次 compact 的 `PostCompact` 拿留著的草稿檔照〈用 Ctrl+S 移開的輸入框草稿回來後只比對〉處理，草稿檔來自較早的時間時一樣用掉，說明多一行它來自較早一輪。使用者已經照紀錄自己把草稿叫回框裡時，框裡就是那份草稿 (或使用者接著打的字)，所以收尾只比對、不按 Ctrl+S (測試列 `nudge-stash-copy-mode-gave-up`、`nudged-gave-up-popped-by-user`、`nudged-gave-up-popped-edited`)。改成 `skipped` 並刪掉草稿檔的話，草稿留在暫存位卻沒有任何紀錄
- **這一輪在打 `/compact` 之前結束** (例如背景程序在 copy mode 裡等的期間，帳號的窗口 reset，gate 結束了這一輪)：不打 `/compact`，因為已經不需要切帳號，這次 compact 只會白花用量。背景程序在打 `/compact` 的前一刻重讀登記板，已經不是佔住時那一輪就不打。走 Ctrl+S 的這條路，框在那一刻讀成 `empty` (不含 `placeholder`，因為游標停在行首的使用者文字也讀成 `placeholder`，這時按 Ctrl+S 會把那段字存進暫存位、蓋掉輸入框草稿) 時，就再按一次 Ctrl+S，把輸入框草稿叫回框裡 (跟 `/compact` 打不進框時再按一次 Ctrl+S 叫回的做法一樣)，因為空框裡沒有東西會被蓋掉。截下的行是完整內容時，按完之後 1 秒內框裡沒有暫存提示、沒有藏起來的列或貼上佔位符，而且每一列都跟截下的行一字不差 (空白也算，只差空白的字可能是使用者剛打的)，才算叫回，草稿檔刪掉。其他情況 (框不是 `empty`、按了之後沒看到草稿回來，例如鍵被吃掉，或截下的行不完整、含有圖片或貼上的佔位符而無法比對) 都不算叫回，輸入框草稿可能還在暫存位，而且可能是唯一一份：截下的行完整而且沒有佔位符時存成副本 (有佔位符時副本只會存到標籤，所以不存)，restore log 寫明清空框再按 Ctrl+S 叫回 (按過 Ctrl+S 時寫成「已按過一次，框裡不是你的草稿時再清空框按 Ctrl+S」)，以及副本的路徑，草稿檔留著，讓之後的 compact 的收尾照只在確定時按鍵的規則處理。送出輸入框草稿的這條路，照送出放棄的規則清掉框裡的字、寫放行檔，輸入框草稿被擋下放回框裡，暫存草稿留在暫存位。`/compact` 已經打進框、還沒按 Enter 時 (使用者這時進入 copy mode，這一步可能等很久) 也一樣：按 Enter 前再讀一次登記板，這一輪已結束就清掉 `/compact` 不按 Enter。走 Ctrl+S 的路打完 `/compact` 到 Enter 之間只等框顯示出那段字，最多 3 秒 (`SMART_COMPACT_NUDGE_TYPED_WAIT_SEC`)，不會因為 copy mode 延長，所以不另外檢查 (測試列 `nudge-stash-round-over*`、`nudge-send-round-over*`)
- **輸入框草稿送出了而 `/compact` 沒有** (例如使用者在打字而控制端放棄)：送出的輸入框草稿一樣被擋下放回，`sent` 留著當作退避，120 秒後才再試
- **鍵送不出去，或送出輸入框草稿的流程一個鍵都沒按**：把原本那一行放回去，下一圈再試

**用 Ctrl+S 移開的輸入框草稿回來後只比對**：截下的行存進 D 自己 session 目錄的 `smart-compact-draft`，多記一行這一輪的代號與時間。D 的 `PostCompact` 只認得有這一行的檔案，登記板已經是另一輪，或時間已經超過 900 秒 (送了之後 D 一直沒有 compact) 時當成過期的，一樣用掉、交給背景程序照上面的規則看框，說明多一行它來自較早一輪，因為新規則下唯一會按的鍵是空框的 Ctrl+S，對不相干的框也不會蓋掉東西，沒有這一行的是強制流程自己的檔案，不去動它。D compact 完，`PostCompact` 被擋到這一輪結束 (步驟 5)，結束之後 Claude Code 才把它放回框裡，所以 D 的 `PostCompact` 結束前照故事 2 開一個背景程序，等它回來再比對，說明寫進 `smart-compact-restore.log`。不按 Enter，也不送「繼續」，因為 D 在 compact 之前就閒著，沒有做到一半的回合要接。這一輪在 D compact 之前就結束時沒有擋，一樣在回來後比對。檔案裡的 mode 不是 `stash` 時不比對。部署前的版本留下的 `retype`、`retype-pending` 檔 (輸入框草稿被清出框外) 也不打回，但說明裡寫出它記下的備份 (`saved=`)，沒有備份而有原文 (`text=`) 時先存一份再寫出路徑

**有輸入框草稿的 session 之後自己 compact**：用 Ctrl+S 移不開輸入框草稿而記成 `skipped` 的 session，`skipped` 只代表這一輪不等它。它之後自己 compact 時，`PreCompact` 會把 `skipped` 改成 `compacting`，這一輪又會等它 compact 完。

## 12. 卡在對話框的 session 不送鍵，cache 還熱就照樣等它

情境是 E 在 tmux 裡停在權限確認的對話框，Claude Code 紀錄的 `status` 是 `waiting`，`waitingFor` 寫著在等什麼。

- **不送鍵**：依 spec C 從 Claude Code 程式碼查到的行為，對話框會吃掉按鍵，Enter 會核准 tool，數字會直接選中選項 (例如存成永久的權限規則)。所以 nudge 只挑 `idle`/`shell`，從不對 `waiting` 的 session 打字，cache 熱不熱都一樣
- **cache 熱時仍然在名單上**：點名對 `waiting` 跟其他 `status` 一樣，cache 還熱、有 `mux`、context 夠大就要等，cache 冷了就不等 (#127)。不過它不擋其他閒置 session 的 nudge，因為它不會自己 compact (故事 11 步驟 2)。帳號到門檻而開始的一輪在窗口 reset 之後，名單上只剩這種 session 時不再等它，見故事 15 的〈窗口 reset 後只剩等使用者操作的 session 時，不切帳號直接放行〉
- **使用者回應對話框之後**：tool 照常執行。強制切換開始的一輪，E 的下一個 `PreToolUse` 會得到 `switch`，照故事 10 的 B 被拉進來。計畫切換開始的一輪，E 繼續工作，直到它以故事 9 步驟 5 的任一方式 compact
- **使用者不想處理時**：在另一個終端機下 `smart-compact exempt <E>` (故事 18)，因為 E 停在對話框，打不了 `/smart-compact-skip`

**statusline**：等待者看到的清單會在 E 後面接上原因，例如 `waiting for 1 session to compact: <E 的專案>: permission prompt`，使用者看到就知道要去 E 回應。`smart-compact status` 的 `Claude` 欄是 `waiting:<waitingFor>`，說明欄是黃色的「有對話框，其他 session 會等它處理完」。E 自己的 phase 與畫面都沒有變。

## 13. 點名只等活著、有 tmux、context 夠大、cache 還熱的互動 session，看不懂紀錄時退回單一 session

點名排除的 session 不在名單上，點名記下的原因如下。`smart-compact status` 的說明欄不讀這些原因，而是另外判斷，寫成灰色的中文 (故事 18 的對照表)：

- **沒有 tmux**：原因是 `no tmux`。claude 跟 tmux 的 pane 之間隔著一層 screen 時也算沒有 tmux，因為送進 pane 的鍵會進到 screen 當下顯示的視窗。不等它，也不替它送鍵。它的 gate 跟故事 10 的 C 一樣記成 `skipped` 並暫停到名單清空，不當場切帳號搶在別人 compact 之前
- **部署後還沒重開的 session**：`mux` 在 `SessionStart` 才寫，所以 spec C 部署當下已經開著的 session，到下一次 `SessionStart` (startup、resume、clear 或 compact) 之前都算成沒有 tmux。`mux` 只認 tmux：舊版記下的其他值 (拿掉 screen 支援之前的 `mux=screen …`) 一律算成沒有 tmux
- **context 不到 200000**：原因是 `context <n> < 200000`，理由同故事 6。讀不到 transcript 的 context 算成夠大，context 欄顯示 `?`
- **cache 冷掉的 session**：不論 `status` (`busy`、`waiting` 也一樣)，原因是 `cache cold`，見故事 11 與〈點名從 Claude Code 的 session 紀錄算出這一輪還要等誰〉
- **找不到 transcript**：原因是 `no transcript`。transcript 用 `sessionId` 找，不用紀錄裡的 `cwd`，因為 `cwd` 會在 session 中途改變
- **`status` 不是那四種** (例如還在啟動)：原因是 `status <status>`

連 `smart-compact status` 都不列出的：

- **SDK 與 `claude -p`**：`entrypoint` 不是 `cli`，或 `kind` 不是 `interactive` (沒有這個欄位的照收)。spec 說 `status` 列出不參與的 session 與原因，程式碼照 ticket 的驗收條件只收 `cli`，所以這兩種不列出。它們不在名單上，但只要跑的是同一份 hook，gate 照樣遵守登記板。它們沒有輸入框，不能啟動強制切換，於是記成 `skipped` 並在名單清空前暫停，不會搶先切帳號。它們在一輪進行中 compact 也一樣被擋住，而 `smart-compact unhold` 找不到它們，只能等這一輪結束或 kill
- **死掉的 session**：pid 不在，或 `/proc/<pid>/stat` 的第 22 欄跟紀錄的 `procStart` 不同 (pid 被別的程式重用了)，紀錄直接略過。spec C 記載 Claude Code 當掉時會留下紀錄，WSL 與 container 裡不會自動清，所以只看 pid 存不存在不夠 (測試列 `scan-dead-pid`、`scan-pid-reused`)
- **沒有 `procStart` 的紀錄**：也當成死掉。Claude Code 哪一版不再寫這個欄位的話，每個 session 都會被略過，結果就是下面的退回單一 session

退回單一 session 的情況：

- **紀錄看不懂**：紀錄目錄不在或讀不到、jq 與 python3 都沒有、某個檔案讀兩次都不是 JSON 物件，這些紀錄都當成沒有。全部看不懂時點名是空的，名單只剩登記板上 `compacting` 的 session，所以每個 session compact 完就切，跟 spec C 之前一樣，最壞只是失去多 session 的好處 (測試列 `scan-unreadable-dir`、`scan-no-parser`、`scan-bad-json-skipped`)
- **登記板建不起來**：`/tmp` 拿不到鎖或寫不進去時，gate 當成沒有登記板，照 spec C 之前的方式直接切換

**離開名單的方式**：

- **登記板上的標記**：compact 完 (`compacted`)、被豁免 (`exempt`)、它的 gate 不能啟動強制 compact、nudge 按 Ctrl+S 之後框沒有變空，或它的 compact 失敗了 (`skipped`)
- **skip**：它在這個窗口下了 `/smart-compact-skip`。登記板上沒有標記，點名每次讀它的狀態檔判斷，但它自己的 `compacting` 照樣要等
- **點名不再需要它**：死掉、pid 被重用、`status` 不再是那四種、cache 冷掉、context 降到 200000 以下、失去 `mux`、找不到 transcript
- **`compacting` 過期**：超過 900 秒之後只看點名，點名不需要它就離開
- **自己離開**：計畫切換的等待者在 planned 模式的 gate 裡等名單時，phase 被 `/smart-compact-skip` 或 `SessionStart` 改掉，或 claude 結束，就把自己那一行從登記板拿掉 (故事 9)。在一般模式的 gate 裡，或在擋到一輪結束的等待兩次 gate 之間的睡眠裡時只停止等待，那一行留著。使用者說話接手時那一行也維持原樣 (通常是 `compacted`)，因為它已經 compact 完。計畫流程的等待者 `PostCompact` 被 SIGKILL 時，由它下一個事件的逾時檢查拿掉 (故事 7)，強制流程的只回到 `standby`，那一行留著

suppress 不會讓 session 離開名單，`/smart-compact-skip` 會 (故事 9)。

## 14. 一輪進行中所有 compact 都在 `PostCompact` 擋到這一輪結束

情境是登記板存在時某個 session compact 了，不論是誰發起的。compact 完的 session 如果馬上在舊帳號繼續做事，很快又因為切帳號要全價重讀，所以這一輪結束前 smart compact 不替它送任何後續的鍵 (「繼續」或被擋下的 prompt)，它的 `PostCompact` hook 一直等到這一輪結束。擋住的只是這些鍵，使用者自己送的 prompt 照樣處理 (見下面〈使用者對被擋住的 session 說話〉)。

- **每個 compact 都記在登記板上**：強制流程的 `PreCompact` 一律把自己的 session 記成 `compacting`，`PostCompact` 一律先記 `compacted`，連 `PreCompact` 時登記板還不存在的那一次也記 (測試列 `postcompact-marks-without-precompact`)。所以手動的 `/compact`、auto-compact、別的 session 送的 `/compact` 都算這一輪的進度
- **自己流程的 compact**：計畫流程的 `PostCompact` 在挑帳號的 gate 之後、強制流程的 `PostCompact` 在 gate 之後，都再進入擋到一輪結束的等待，登記板還在就繼續擋，這一輪結束才送「繼續」或重送 prompt。這段期間 phase 一直是 `waiting`
- **不屬於任何流程的 compact**：使用者的 `/compact`、Claude Code 的 auto-compact、別的 session 送的 `/compact`，到 `PostCompact` 時 phase 是 `standby`。強制流程把 phase 改成 `waiting`、`kind=forced`、`held=1`，`pc_pid` 寫自己，然後擋住
- **計畫流程在 `armed`、`stopped`、`continuing` 時的外來 compact 也被擋住**：`PreCompact` 一定比 `PostCompact` 先到，計畫流程在 `PreCompact` 就接手 (回到 `standby` 並設 suppress)，所以到 `PostCompact` 時 phase 已經是 `standby`，照上一條擋住，放開時保留 suppress
- **被擋住的 hook 也替這一輪做決定**：在等名單的 gate 可能都不在了 (例如故事 9 的 A 被使用者打斷而結束 `PostCompact`)，名單清空後總要有人切換。所以擋到一輪結束的等待第一次與之後每 120 秒先以 planned 模式呼叫 gate (`planned` 說 `switch` 就加入這一輪、等名單、切換)，登記板還在就再呼叫一般的 gate (帳號用完就加入強制的一輪，帳號可用就照全機的節流問 `planned`，`stay` 就結束這一輪)。helper 出錯不算結束，繼續擋 (測試列 `hold-last-participant-switches`)
- **這一輪結束時**：自己流程的 compact 照故事 1、2 送後續的鍵。不屬於流程的 compact 回到 `standby`，不送「繼續」，只送回擋住期間被擋下的 prompt (見下面〈使用者對被擋住的 session 說話〉)。spec C 假設 auto-compact 那個回合在 hook 結束後由 Claude Code 自己接著做 (沒有實測)，另外兩種停在輸入框，等下一則 prompt
- **其他結束擋住的方式**：`smart-compact unhold` (故事 18)、kill 那個 `PostCompact` hook、claude 本身結束、`SessionStart`。這幾種都不送任何鍵
- **沒有登記板時**：不擋也不改 phase，跟 spec C 之前一樣，只處理 nudge 用 Ctrl+S 移開的輸入框草稿 (回來後比對，故事 11)
- **接手之後的手動 compact**：`PreCompact` 時登記板已經存在，計畫流程就不把它當成自己的 compact，phase 維持 `standby`，照上面「不屬於任何流程的 compact」擋住 (故事 4 的〈接手之後在同一個窗口自己 `/compact`…〉)

**使用者對被擋住的 session 說話**：`PostCompact` hook 還在跑時使用者送出的 prompt，在使用者自己 `/compact` 之後要等 hook 結束才觸發 `UserPromptSubmit`，但 auto-compact 的回合中在按 Enter 時就觸發 (#101、#102 實測)，所以 hook 擋住期間可能收到 prompt。程式碼這樣處理：

- **不屬於流程的 compact (`held=1`)**：跟強制流程啟動時擋下 prompt 一樣。強制流程的 `UserPromptSubmit` 在狀態鎖底下確認還是 `waiting`，就把 prompt 原文存進 `smart-compact-prompt` 並輸出 block，不跑 gate，也不寫 `turn_start`。擋住的 hook 照樣等，這一輪結束、claude 還在時，它在回到 `standby` 的同一個鎖裡讀出這份 prompt (連同 nudge 用 Ctrl+S 移開的輸入框草稿)，放鎖之後照故事 2 的〈由使用者的 prompt 觸發時…〉送回。Claude Code 要等擋下 prompt 的那個 `UserPromptSubmit` hook 整個結束 (entry 也在等計畫流程) 才收到 block、把 prompt 放回框裡，而這一輪可能剛好在這之前結束，所以擋下時也把 entry 的 pid 與啟動時間存進 `smart-compact-prompt-hook`，送回前先等它結束 (最多 `SMART_COMPACT_PROMPT_HOOK_WAIT_SEC`，預設 10 秒，等不到就不送並在 stderr 留下說明)，再給還顯示 `queued` 的框最多 1 秒重畫。送回時照故事 2 的規則：寬鬆比對一樣才按 Enter，Claude Code 沒有放回的 (slash command) 由程式照原文放回再比 (貼上照貼上、圖片貼圖檔路徑)，送出前再看一次框，遇到 `queued` 或 `dialog` 時不送，沒送出又不在框裡的 prompt 留一份。擋下時圖片的路徑也一起存進 `smart-compact-prompt-images`。擋住期間又送了一次 prompt 時，只留最後一次。handback 不擋，照沒有流程時跑 gate。被 `smart-compact unhold` 或 kill 結束時什麼都不送，prompt 留在 Claude Code 放回的框裡。送回的 prompt 再經過 gate 時就算帳號還沒切 (例如這一輪是因為 `planned` 說 `stay` 而結束)，剛 compact 完的 context 不到 200000，強制流程不能再啟動，只會直接切帳號，不會再 compact 一次，所以不會繞圈 (測試列 `hold-resubmit-gate-switch`)
- **強制流程自己的 compact**：跟上一條一樣記下 prompt 並擋下，`PostCompact` 等到帳號可用、這一輪也結束時，在回到 `standby` 的同一個鎖裡讀出它，先等擋下它的 hook 結束，再照故事 2 的規則送回。擋下時 `interrupted` 改成 0，所以不再送「繼續」(故事 4 的強制 `waiting`)。被 `smart-compact unhold` 或 kill 結束時同樣什麼都不送，SIGKILL 時下一個事件的逾時把保存的 prompt 刪掉 (故事 7) (測試列 `own-wait-prompt-*`)
- **計畫流程自己的 compact**：同故事 4，使用者的 prompt 接手，回到 `standby` 並設 suppress，`PostCompact` 下一次檢查時結束，不送任何鍵

**statusline**：被擋住的 session phase 是 `waiting`，statusline 不另外標出 `held`。擋住它的 hook 裡的 gate 正在等名單時，第二行是 `⏸  Paused: waiting for N sessions to compact: …`。那個 gate 沒在等名單時 (例如這一次 `planned` 回 `stay`，而登記板還在等全機每 120 秒一次的檢查來清)，第二行沒有這段文字，畫面上看不出來。這時要用 `smart-compact status` 看 `smart compact` 欄有沒有 `,held`。

## 15. 名單清空後一輪只切一次，不再需要切換時所有 session 一起放行

### 名單空了，拿到切換權的 gate 切，其他 session 重問 helper

1. **拿切換權**：點名時名單是空的 gate 在機器鎖底下寫 `switching <sessionId>:<pid> <now>`，條件見〈登場角色〉。被拒絕是因為別人拿著切換權或有 session 剛開始 `compacting` 時，照常 sleep 一圈。被拒絕是因為登記板不見了或換了 `gen` 時，馬上重問 helper
2. **一律重問**：拿到之後在鎖外再用自己的問題問 helper 一次 (一般模式的 gate 問 gate 的問題，planned 模式的 gate 問 `planned`，見下面)，因為手上的答案可能早於別人的切換，不重問的話同一輪可能切兩次 (實作的設計原本只在登記板上有別人時才重問，review 時重現了這個問題)。答案不再是 `switch` 就交回切換權
3. **續期再切**：切換前在鎖底下續期一次。這時發現切換權被接手，或有別的 session 剛開始 `compacting`，就交回切換權，不切
4. **切完就結束這一輪**：`cswap switch` 並確認成功後，刪掉登記板與所有名單檔 (只刪自己看到的 `gen`)
5. **其他 session**：在等的 gate 下一圈 (最多 15 秒) 發現登記板不見了就重問 helper，不會直接切換。spec A 的挑帳號只用全機共用的資料，所以它們會同意剛切到的帳號就是最好的，helper 回 `ok` (planned 模式的 gate 是 `planned` 回 `stay`)，放行。新帳號也用完時 helper 回 `switch <n>`，照一般規則開始新的一輪 (新的 `gen`)

挑帳號的規則看拿到切換權的是哪一種 gate，不看這一輪是怎麼開始的：一般模式的 gate (`PreToolUse`、`UserPromptSubmit`、強制流程的 `PostCompact`、計畫流程 `PostCompact` 挑完帳號之後的那一次、擋到一輪結束的等待每次第二個呼叫的) 用 gate 的規則 (分數最高的可用帳號)，planned 模式的 gate (計畫流程 `PostCompact` 挑帳號的那一次、擋到一輪結束的等待每次先呼叫的那一個) 用 `planned` 查詢。計畫切換開始的一輪帳號一直能用，一般模式的 gate 得到 `ok` 就放行而不拿切換權，所以實際上一定用 `planned`。強制的一輪兩種 gate 都可能拿到，結果取決於誰先拿到，但不論誰拿到都只切一次 (測試列 `one-switch-per-round`、`same-session-gates-one-switch`)。在等待切換期間改成一律用強制切換的挑法不在範圍內，使用者認為現在的做法比較好 (spec E 的 Out of Scope)。

### 不再需要切換時，第一個發現的 gate 結束這一輪

- **需要切換的定義**：目前帳號用完了，或 `planned` 查詢說有更好的帳號，兩者都不成立就是不再需要
- **由 `ok` 觸發檢查**：gate 得到 `ok` 而登記板存在時，問 `planned`，回 `stay` 就刪掉登記板，回 `switch` 或錯誤就留著，自己都照常放行。這個問題全機每 120 秒最多問一次 (登記板的 `checked`)，因為一輪等的 session 每個 tool 事件都會跑 gate
- **典型情況是等待期間窗口 reset**：在等名單的 gate 最多每 120 秒重問 helper 一次，聽到 `ok` 就接著問 `planned`，`stay` 就結束這一輪並放行 (測試列 `window-reset-ends-round`)。所以帳號恢復之後最多多停 2 分鐘。`planned` 回 `switch` 時見下一節
- **所有 session 一起放行**：登記板刪掉之後，其他在等的 gate 下一圈 (最多 15 秒) 發現登記板不見了，重問 helper 得到 `ok` 就放行，被擋住的 hook 也跟著結束。不論登記板上還有誰都一樣，因為已經沒有要切的帳號，也就沒有理由再等。自己流程的 compact 照常接著做：強制流程送「繼續」或送回被擋下的 prompt，計畫流程送「繼續」(使用者自己 compact 的不送，故事 20)。不屬於流程的 compact 只送回擋住期間被擋下的 prompt，沒有就什麼都不送。另外，帳號可用時登記板從來不擋 `PreToolUse`、`UserPromptSubmit` 的 gate，它擋的只有切換本身，以及 compact 完的 session 的後續鍵 (故事 14)
- **殘留的登記板**：沒有任何 session 在等的登記板 (例如結束一輪的 session 死了，故事 17)，也由下一個得到 `ok` 的 gate 清掉 (測試列 `stale-round-after-switch`)

### 窗口 reset 後只剩等使用者操作的 session 時，不切帳號直接放行

帳號到門檻而開始的一輪 (登記板有 `forced`)，等待期間窗口 reset、原帳號又能用了，`planned` 卻仍說有更好的帳號 (`switch`)。這時一輪本來會等名單上每個 session compact 完再切，但卡在對話框、`paused` 或帶著 pause 旗標的 session 要等使用者回來才會動，大家就一直等。所以：

- **名單上全都在等使用者操作時結束這一輪**：等使用者操作指的是 Claude Code 紀錄的 `status` 是 `waiting` (對話框開著)，或流程在等使用者 (`paused`、`standby`/`armed` 帶著 pause 旗標)，跟故事 11 步驟 2 不擋 nudge 的是同一批。登記板上 900 秒內的 `compacting` 不算，因為它 compact 完就能切。做判斷的 gate 自己的 session 如果還需要 compact 而在工作，也不結束，因為點名從不列出自己 (規則跟 nudge 的「送鍵的 gate 自己的 session 也算」相同)
- **結束的方式**：在機器鎖底下確認登記板還是同一輪、`session` 那幾行跟點名前讀到的完全相同 (點名之後有人開始 compact、compact 完或被豁免都會改到它們)、沒有別人拿著還有效的切換權，先寫放行標記再刪登記板。不切帳號，不寫 suppress，也不改任何 session 的狀態
- **名單上還有自己會動的 session 時照原本的規則等**：在工作的、強制流程在等輸入框看得懂的 (不論 `status` 是 `busy` 還是已經停下的 `idle`，因為背景程序看得懂框之後會自己打 `/compact`，測試列 `reset-dissolve-box-wait-busy`、`reset-dissolve-box-wait-idle`)、閒置而 cache 還熱的 (會被 nudge)、剛被送了 `/compact` 的，都會自己 compact，等它們 compact 完再切 (測試列 `reset-busy-keeps-waiting`、`reset-mixed-keeps-waiting`)
- **名單空了照常切**：沒有人要等，就照上一節由拿到切換權的 gate 切 (測試列 `reset-empty-list-switches`)
- **`planned` 回 `stay`**：照上一節結束這一輪，跟這條無關
- **誰判斷**：一般模式的 gate 在上一節「得到 `ok`、輪到它問 `planned`」而答案是 `switch` 時先判斷，不結束才照舊 nudge，全機每 120 秒最多一次。強制的一輪 reset 之後，被擋住的 `PostCompact` 都在擋到一輪結束的等待所呼叫的 planned gate 裡等，名單上的 session 之後才停到對話框的話，沒有一般模式的 gate 會再判斷，所以 planned 模式等名單的 gate 每次真的重問 `planned` (每 120 秒一次) 而登記板有 `forced` 時，也問一次 gate 自己的問題，回 `ok` 就同樣判斷 (測試列 `reset-dissolve-planned-waiter`)
- **只有帳號用完過的一輪**：計畫切換開始的一輪帳號一直能用，沒有 reset 可言，照故事 12 等對話框 (測試列 `reset-not-forced-keeps-waiting`)
- **等過這一輪的 planned gate 不重開一輪**：結束之後 `planned` 仍回 `switch`，在等名單的 planned gate 照平常的寫法看到登記板不見會重問、建一個新的登記板，又等同一批 session。所以 planned gate 記下它等過的登記板，看到登記板不見而放行標記正是那一輪時，直接回 1，跟 `planned` 說 `stay` 一樣 (測試列 `reset-dissolve-waiter-no-new-round`)。一般模式的 gate 不看這個標記，它重問的是自己的問題，回 `ok` 就放行，回 `switch` 代表帳號又到門檻，開新的一輪是對的
- **等待中的 session 各自放行**：登記板不見之後走的路跟 `stay` 結束一輪時相同。強制流程自己的 compact 送「繼續」或送回被擋下的 prompt，計畫流程的 `waiting` 回到 gate 之後送「繼續」，不屬於流程的 compact 只送回被擋下的 prompt (測試列 `own-wait-prompt-reset-dissolve`、`own-wait-reset-dissolve-continue`)
- **之後**：已經啟動強制流程 (送出 `/compact` 或停下指示) 之後才跳出權限對話框的 session，放行之後它的 `/compact` 照樣執行，在原帳號 compact 一次而不切帳號。在等使用者的 session 被處理之後照常工作，它或別的 session 的計畫流程之後 compact 完，照故事 9 問 `planned`，可能開始一輪新的計畫切換
- **判斷之後到拿鎖之間開始工作的 session**：只是開始工作、登記板上看不出來時照樣結束，它在原帳號繼續做，等下一次計畫流程 compact 完再問要不要切

**statusline**：刪登記板時名單檔一起刪，所以 `⏸  Paused: waiting for …` 在下一次重繪就消失。gate 沒有每次都刪名單檔的出口 (例如 helper 出錯) 靠 35 秒的過期，所以舊清單最多多留 35 秒。

## 16. 切換失敗的帳號這一輪不再試，只剩它一個時所有 session 等到窗口 reset

1. **失敗記在登記板上**：切帳號失敗時 (同故事 7)，gate 交回切換權，把那個帳號加進登記板的 `failed`，登記板留著，這一輪繼續
2. **改挑下一個候選**：之後每個 gate 問 helper 都帶 `--exclude <這次呼叫的失敗名單加上登記板的>`，helper 改提下一個候選，下一個拿到切換權的 gate 切過去 (測試列 `failed-switch-not-retried`、`failed-switch-next-gate`)。在等的 gate 手上沿用的 `switch <n>` 如果正是別人剛記進 `failed` 的帳號，就丟掉它，立刻帶 `--exclude` 重問
3. **只剩一個候選而它也失敗時**：helper 回 `wait`，所有 session 暫停到最早有帳號 reset 的時候 (通常是目前帳號的窗口)。`failed` 沒有逾時，因為加了逾時就不再是「這一輪不再試」，手動的解法是刪掉登記板檔案
4. **`failed` 留到登記板被刪為止**：只有一個 session 的一輪也一樣，所以同一個 session 下一次呼叫 gate 仍然排除它，直到 `planned` 說 `stay` 讓登記板被清掉。計畫切換的等待者離開而登記板上沒人時，`failed` 跟著登記板一起刪，下一輪可能再試一次那個帳號

**statusline**：在等名單或 phase 是 `waiting` 的 session，第一行下面多一行紅字 `Couldn't switch to a@example.com` (見〈statusline 的第二行…〉)。步驟 3 的情況下它下面的用量那一行有 `⏸  Paused, resuming in <時間>`。`smart-compact status` 表格上方那一行接 `，切換到 a@example.com 失敗`。

## 17. 有 session 死掉或一直沒完成時，逾時與租約讓這一輪自己恢復

這一輪的等待本身沒有逾時 (故事 9)，但每一個「讓別人等」的紀錄都有上限：

- **`sent` 120 秒**：見故事 11，鍵遺失時重送
- **`compacting` 900 秒** (`SMART_COMPACT_COMPACT_TTL_SEC`)：`compacting` 的 session 不論點名結果都要等，因為它可能正在 compact，而 Claude Code 這時回報的 `status` 不可靠。900 秒內別人也拿不到切換權。超過 900 秒就只看點名，死掉的不再等 (測試列 `compacting-timeout-releases`)，活著而仍然需要 compact 的照樣在名單上。閒置的會再被送一次 `/compact` (故事 11)，正在工作的就等它自己 compact，或由使用者豁免。compact 到一半死掉的 session 讓這一輪最多慢 900 秒，它已經沒有 session 紀錄，所以等待者的清單上它顯示成 sessionId 的前 8 個字
- **強制流程發現 compact 失敗**：`compacting` 時主 agent 又呼叫 tool，代表不會有 `PostCompact` (故事 7)。強制流程回到 `standby`，同時把自己記成 `skipped`，不讓 `compacting` 擋住其他 session 900 秒
- **切換權 120 秒** (`SMART_COMPACT_SWITCH_CLAIM_TTL_SEC`)：拿著切換權的 gate 死掉 (例如 session 被 kill)，它的 `switching` 過了 120 秒沒續期，下一個名單為空的 gate 就接手切換 (測試列 `claim-holder-dies`)。兩個流程在 `cswap switch` 期間收到 SIGTERM (例如 unhold) 時都先切完、整理好登記板再結束 (見〈改程式時要守住的慣例…〉的〈切帳號時延後訊號〉)，所以切換權不會留著，切換也不會切到一半
- **結束一輪的 session 沒清掉登記板就死了**：切完帳號、刪登記板之前死掉，登記板留著，下一個得到 `ok` 的 gate 問 `planned`，`stay` 就由它刪掉。還沒切就死掉，切換權過期後由別人接手，或不再需要切換時同樣被清掉
- **計畫切換的等待者下了 skip、被 `SessionStart` 重設或 claude 結束**：在 planned 模式的 gate 裡等名單時把自己那一行拿掉 (在一般模式的 gate 裡、在擋到一輪結束的等待兩次 gate 之間的睡眠裡，以及使用者說話接手時不拿掉，故事 9)，登記板上沒人也沒有有效的切換權時連登記板一起刪 (故事 9)。它的 `PostCompact` 被 SIGKILL 時，這件事等到它下一個事件才做 (故事 7)
- **名單檔**：在等名單的 gate 因為 abort 或 SIGTERM 結束時刪掉自己的名單檔，其他出口靠 35 秒的過期

## 18. 使用者介入時，有人在等它就 skip 或豁免，它在等別人就 unhold

### `smart-compact status` 每個 session 一列，說明欄寫出它現在怎麼了

每個活著的互動 session 一列，欄位是：

- **`pid`**：claude 的 pid
- **`專案`**：專案名稱 (目錄的最後一段)，使用者用 `/rename` 取過名稱時接在括號裡，例如 `web (ui)`
- **`Claude`**：Claude Code 自己記的 status，卡在對話框時接 `:<waitingFor>`，原樣顯示 (例如 `waiting:permission prompt`)。這個 `waiting` 是對話框，跟 phase 的 `waiting` 無關
- **`context`**：看不出來時 `?`
- **`cache`**：`熱 <剩幾分鐘> 分` 或 `冷`
- **`smart compact`**：phase (套用 statusline 的逾時規則，逾時的顯示成 `standby`，只有逾時的 `compacting` 照樣寫 `compacting`，配上紅色的說明)，帶 pause 旗標時接 ` +pause` (`paused` 時不接)，這個窗口的 skip 還有效時接 ` +skip`。有一輪在進行而它在登記板或名單上時，再接 ` · ` 與它在這一輪的狀態：
  - `to compact`：這一輪在等它 compact，登記板上還沒有它的記錄
  - `/compact sent`、`compacting`：這一輪在等它。超過 900 秒的 `compacting` 當成沒有記錄
  - `compacted`：已經 compact 完，不再等它
  - `exempt`：豁免了，不等它
  - `skipped`：它這一輪不參與，不等它
  - 後面接 `,held`：它的 `PostCompact` 正在等 (phase 是 `waiting`，`pc_pid` 活著而且是 smart compact 的 hook)。不只 `held=1` 的外來 compact，在等名單的 `PostCompact` 也算，這就是 unhold 能放開的對象
- **`說明`**：照下面的對照表取一條，寫這個 session 現在怎麼了

有一輪在進行時，表格上方多一行 `等其他 session compact 完再一起切帳號：<時間> 開始，還在等 <n> 個`，有切換失敗的帳號時接 `，切換到 <email>, <email> 失敗`，對不到 email 的帳號寫 `帳號 <編號>`，只有一個而對不到時就是 `，切換到帳號 <編號> 失敗`。兩個帳號同一個 email 時一樣接 ` (account <編號>)`。時間不是今天時寫成 `MM-DD HH:MM`。例如：

```
等其他 session compact 完再一起切帳號：10:15 開始，還在等 3 個
pid   專案      Claude                     context  cache     smart compact                說明
2596  api       idle                       48000    熱 58 分  waiting · compacted          已 compact，等大家好了一起切帳號
2602  web (ui)  waiting:permission prompt  254000   熱 40 分  standby · to compact         有對話框，其他 session 會等它處理完
2608  notes     busy                       230000   熱 55 分  standby +pause · to compact  已暫停計畫切換，別的 session 會等它進行下一步
2614  tools     busy                       90000    熱 59 分  standby                      context < 200k，不需要 compact
2620  infra     idle                       260000   冷        standby                      cache 已冷，不參與 compact
2626  docs      busy                       280000   熱 60 分  queued · to compact          看不懂輸入框，無法送指令
```

有 session 的被擋下的 prompt 因為框上方可能藏著暫存位放回來的內容 (暫存過的輸入框草稿或使用者自己的暫存草稿)而沒有自動送出時 (跟 statusline 的黃字行同一個時機)，表格下面每個這樣的 session 多一行 `<專案> (pid <pid>): Your message wasn't resent: your earlier unsent text is above it in the box`，在終端機上是黃色。這句比說明欄的 50 欄長，所以放在表格外，那個 session 的說明欄照對照表取。

**說明的顏色看它對別人的影響**：綠是正常運作或已完成，黃是別人在等它而要使用者處理，藍是自己會繼續跑完的步驟，灰是不參與，紅是異常。只在 stdout 是終端機而且 `NO_COLOR` 沒有值時上色，顏色只包住說明欄，所以 `column` 照樣對齊其他欄。同時符合好幾條時取顏色最優先的一條，順序是紅 > 黃 > 藍 > 灰 > 綠，同色依表格順序，文字與顏色來自同一條。例外是兩條黃色的 copy mode 列排在紅色的「看不懂輸入框」之前，因為它們就是要取代那兩條紅色：框讀不懂的原因是使用者正在 copy mode 裡看畫面，不是異常：

| 情況 | 說明 | 顏色 |
|---|---|---|
| 狀態檔是 `compacting`，但已超過 900 秒 | compact 超過 15 分鐘沒結束，可能失敗了 | 紅 |
| 有程序在等框，而 pane 現在停在 tmux 的 copy mode (只讀 pane 的 mode，不動閒置計時)：強制流程在 `queued`/`stopping` | 在 copy mode，等使用者離開或閒置 120 秒才送指令 | 黃 |
| 同上，`standby` 而 compact 之後的收尾 (比對暫存草稿、重送被擋下的 prompt、送「繼續」) 在等，`armed` 而別的 session 的 nudge 暫存的草稿在等著放回，或計畫流程在 `stopped`、`continuing` 等使用者離開 copy mode 才打 `/compact` 或「繼續」、在 `to-compact`、`continuing` 等使用者離開 copy mode 才按 Enter (使用者閒置滿 120 秒時由程式替使用者退出) | 在 copy mode，等使用者離開或閒置 120 秒才接著做 | 黃 |
| 強制流程在 `queued`/`stopping`，`/compact` 還沒送進去而有程序在等框：啟動時框看不懂 (故事 2 的〈輸入框看不懂時…〉)，要送出輸入框草稿而等觸發的 hook 結束 (到背景程序送出輸入框草稿、打出 `/compact` 為止，通常不到 1 秒)，送出輸入框草稿的某一步看到意料外的框而暫停 (故事 2 的〈送出輸入框草稿分七步…〉)，或打了 `/compact` 而框一直沒顯示 (登場角色〈hook 靠打字進輸入框…〉的〈打完字，等框顯示出那段文字才按 Enter〉) | 看不懂輸入框，無法送指令 | 紅 |
| `standby`，而強制流程 compact 完送「繼續」的程式還在等框：框裡的輸入框草稿要先處理而框看不懂或開著對話框，或打了「繼續」而框一直沒顯示 (故事 2 的〈compact 之後，框裡有輸入框草稿時照樣送「繼續」〉) | 看不懂輸入框，「繼續」送不出去 | 紅 |
| 計畫流程在 `to-compact`/`continuing`，打了 `/compact` 或「繼續」而框過了 1 秒還沒顯示那段文字，程式還在等 (見登場角色〈hook 靠打字進輸入框…〉的〈打完字，等框顯示出那段文字才按 Enter〉) | `to-compact` 是「看不懂輸入框，無法送指令」，`continuing` 是「看不懂輸入框，「繼續」送不出去」 | 紅 |
| 登記板上是 `skipped`，而框裡現在有輸入框草稿 (nudge 的 Ctrl+S 沒讓框變空，見故事 11) | 輸入框的草稿清不掉，無法送 compact | 紅 |
| `paused`，或帶 pause 旗標的 `standby`/`armed`，而且會被等 | 已暫停計畫切換，別的 session 會等它進行下一步 | 黃 |
| 對話框開著，而且會被等 | 有對話框，其他 session 會等它處理完 | 黃 |
| `stopped` | agent 停下了，閒置一陣子後 compact | 藍 |
| `to-compact`、`compacting`、`queued`、`stopping` | 正在 compact | 藍 |
| `continuing` | 已 compact，正在送「繼續」 | 藍 |
| 登記板上是 `/compact sent`、`compacting` | 正在 compact | 藍 |
| 這個窗口下過 skip | 已 skip，用量重置前不會被等 | 灰 |
| 找不到 transcript | 讀不到對話紀錄，不參與 compact | 灰 |
| cache 冷 | cache 已冷，不參與 compact | 灰 |
| context 不到 200000 | context < 200k，不需要 compact | 灰 |
| 沒有 tmux | 不在 tmux 裡，無法自動 compact | 灰 |
| `Claude` 欄不是 `busy`、`waiting`、`idle`、`shell` | Claude Code 的狀態不明，不參與 compact | 灰 |
| 登記板上是 `exempt` | 已豁免，這次切帳號前不會等它 | 灰 |
| 登記板上是 `skipped` (框裡沒有輸入框草稿) | 這次切帳號前不會等它 | 灰 |
| `waiting`，有一輪在進行 | 已 compact，等大家好了一起切帳號 | 綠 |
| `waiting`，沒有一輪 | 已 compact，等可以用的帳號 | 綠 |
| `armed` (沒有 pause 旗標) | 手上的工作做完後會 compact 並切帳號 | 綠 |
| 其他 (`standby`) | 正常運作 | 綠 |

- **黃色只給會被等的 session**：「會被等」是有一輪時點名名單上有它，沒有一輪時點名條件會列它 (找得到對話紀錄、Claude 狀態是 busy/waiting/idle/shell、有 tmux、context 夠大、cache 熱、這個窗口沒有 skip)。cache 冷的 `paused` 或對話框不會被等 (故事 11)，所以往下取到灰色的「cache 已冷」，phase 仍寫在 `smart compact` 欄。豁免的也一樣
- **灰色不給 `waiting`**：compact 完的 context 一定不到 200000，`waiting` 的 session 已經 compact 了，不算「不參與」
- **灰色的 cache、context、tmux 各自判斷**：點名依 Claude 狀態、tmux、context、cache 的順序只回第一個原因，說明欄照表格順序 (cache、context、tmux、Claude 狀態) 自己判斷，所以同時有好幾個原因時兩邊的原因可能不同，例如 context 小而 cache 冷的 session，點名的原因是 context，說明欄寫 cache 已冷
- **對齊用 `column`，locale 不是 UTF-8 時改在 C.UTF-8 跑**：輸出是終端機而且有 `column` 時才對齊。`column` 依 locale 解讀位元組，在 `C`/POSIX 這種不是 UTF-8 的 locale 會把中文印成 `\xe5…`，所以這時改用 `LC_ALL=C.UTF-8` 跑它，系統沒有 C.UTF-8 時就不對齊，直接印 tab 分隔 (測試列 `status-column-c-locale`)
- **計畫流程放手留下的 `inputbox_fail` 不進說明欄**：計畫流程看不懂框而放手時記下 `inputbox_fail=1`，要等它下一次看框成功才清掉，而放手之後的 suppress 期間它不會再看框，所以這個紀錄常常留一整個窗口。說明欄只寫現在的狀態，所以它只在 statusline 第三行顯示 `input box check failed`
- **說明欄不用「一輪」**：跟表格上方那一行一樣寫成「這次切帳號」，因為使用者不記得「一輪」是什麼
- **讀框只看不動**：判斷框裡有沒有輸入框草稿時讀一次 pane 的畫面，不退出 copy mode，也不送任何鍵
- **說明不超過 25 個中文字寬**：測試列 `status-desc-width` 量所有測試看到的說明
- **找不到 transcript 排在 cache 冷之前**：找不到 transcript 時 cache 一定算冷，排在後面的話這一列永遠顯示不出來，所以排在前面，說明寫的是原因而不是結果

### 有人在等它，就在那個 session 下 skip，或從任何終端機豁免它

- **`/smart-compact-skip`**：在被等的 session 裡打 (故事 4)。這個窗口內點名不列它，在等名單的 gate 下一圈 (最多 15 秒) 就不再等它 (測試列 `planned-round-skip-not-waited`)，它也不會被 nudge，不論一輪是誰發起的，之後的每一輪也一樣，直到窗口或帳號換了。它不在登記板上留標記，所以 `smart compact` 欄不接 ` · `，只接 ` +skip`，說明是灰色的「已 skip，用量重置前不會被等」。跟以前的 `/smart-compact-exempt` 不同，它也取消這個窗口的計畫切換，作用到窗口結束而不只當下一輪。強制切換照舊，它的帳號用完時一樣被拉進強制切換，它自己 compact 時登記板記 `compacting`，這一輪也等它 compact 完 (測試列 `skip-forced-still-runs`、`waiting-skip-own-compact-counted`)
- **沒有記下帳號的 skip**：下 skip 時 helper 與 statusline 讀的帳號都不知道 (或狀態檔是升級前留下的、只有 `skip=1`)，skip 就沒有帳號與窗口可比，一直有效到 `SessionStart` 或 resume 為止。這段期間每一輪都不等這個 session、不 nudge 它，計畫切換也一直不會進入 `armed`，statusline 第三行的 ` skip` 會一直在
- **`smart-compact exempt <session>`**：在任何終端機打，適合卡在很長的 tool 裡、卡在對話框 (故事 12)，或人不在那個 session 前面的情況：
  - 沒有進行中的一輪時印 `smart-compact: no account switch is waiting`，以 1 結束。這個檢查在解析 `<session>` 之前，所以打錯名稱也不會被指出
  - `<session>` 對不到任何 session 時印 `smart-compact: no session matches <session>`，對到好幾個時列出候選 (`<專案> (<名稱>) pid <pid>`)，照著打 pid 就能指定。兩種都以 2 結束
  - 對到被擋住的 session 時豁免幫不上忙，所以 stderr 印出 `… has already compacted and is held until the account switch is over; smart-compact unhold <session> lets it go`，以 1 結束
  - 登記板上已經是 `compacted` 而沒被擋住時印 `… has already compacted; this account switch does not wait for it`，以 0 結束，登記板不變，因為這一輪本來就不等已經 compact 完的 session
  - 其他情況 (`to compact`、`compacting`、`/compact sent`、`skipped` 或沒有記錄) 記成 `exempt`，印 `exempted <專案> (<名稱>) from this account switch`
- **豁免之後**：在等名單的 gate 下一圈 (最多 15 秒) 點名時就不再等它。豁免只算這一輪，下一輪重新點名。被豁免的 session 之後如果還是 compact 了，`PreCompact` 會把 `exempt` 改成 `compacting`，這一輪又要等它 compact 完，它的 `PostCompact` 也會被擋住

### 它在等別人，就用 `smart-compact unhold` 放開它

- 只有 shell 版，因為 spec C 假設被擋住的 session 收不到指令 (`PostCompact` hook 還在跑)
- 對到的 session 必須是 phase `waiting`，而狀態檔記的 `pc_pid` 還在、指令列裡有 `smart-compact`，才算被擋住，pid 死了或被別的程式重用都不算。不是的話印 `<專案>: not held`，以 1 結束
- 它對那個 `PostCompact` hook 送 SIGTERM，hook 照故事 4〈結束等待的方法是 kill〉的 signal 處理結束，刪掉自己的名單檔，不送任何鍵，結果依那次 compact 是誰的而定：
  - 不屬於流程的 compact (`held=1`) 回到 `standby`
  - 強制流程自己的 compact 回到 `standby`，被擋下的 prompt 也不重送
  - 計畫流程自己的 compact 回到 `standby` 並設 suppress
- 登記板上它仍是 `compacted`，所以這一輪不會再等它。它在舊帳號照常工作，這一輪切帳號時跟著換
- 被 unhold 的如果正是計畫切換開始一輪、在等別人的那個 session，signal 處理不會把它從登記板上拿掉 (只有它的 gate 在 planned 模式等名單時下了 `/smart-compact-skip`、被 `SessionStart` 重設或 claude 結束才會，故事 17)。這時可能沒有 gate 在等名單，登記板留到有 gate 問到 `planned` 說 `stay`、帳號用完變成強制的一輪，或下一個被擋住的 compact 的 hook 替這一輪切換 (故事 14) 為止，這段期間所有 compact 都會被擋住。登記板留著不是錯，因為 `planned` 還說要切，這一輪就還需要。閒置的 session 也不會沒人送，因為帳號可用的 gate 每 120 秒確認一輪還要不要切時，`planned` 說 `switch` 就照故事 11 的時機 nudge (測試列 `nudge-ok-check-switch`)，而被 unhold 的 session 自己繼續工作，它的 tool 事件就會觸發這個確認
- 沒有登記板時，`unhold` 也會結束兩個流程在 `PostCompact` 等帳號的 hook，效果同故事 4 的 kill

### `smart compact` 欄還在等 compact 的用 exempt，有 `,held` 的用 unhold

- **statusline 寫著 `waiting for … to compact: X`，而你不想讓 X compact，或 X 一時回不來**：豁免 X，或在 X 裡下 `/smart-compact-skip` (這個窗口之後的每一輪也不等它)
- **某個 session 已經 compact 完、被擋住了，而你想讓它先在舊帳號接著做**：unhold 它。unhold 只結束它的等待，不送任何鍵，要你自己叫它接著做。這只在舊帳號還沒到門檻時有用 (計畫切換開始的一輪)，帳號已經到門檻時，它下一次呼叫 tool 或送出 prompt 會在 gate 停下，照樣等名單清空
- **不確定時**：先 `smart-compact status`，`smart compact` 欄的 ` · ` 後面是 `to compact`、`compacting`、`/compact sent` 的用 exempt，有 `,held` 的用 unhold
- **zsh completion 也照這個分**：`smart-compact exempt <TAB>` 只補這一輪還在等的 session，`smart-compact unhold <TAB>` 只補被擋住的。補出來的字是使用者取的名稱、專案、pid、sessionId 中第一個只對到這個 session 的，四個都有歧義的不列

## 19. subagent 在多 session 下跟故事 5 一樣，只多了「只有 subagent 在跑也算工作中」

登記板、點名與送鍵的程式都不看 `agent_id`，所以主 agent 與 subagent 的差異跟故事 5 相同：

- **subagent 的 tool call 也能把 session 拉進強制的一輪**：subagent 的 `PreToolUse` 得到 `switch` 時，強制流程照故事 5 進入 `queued` 並設 `stop_pending=1`，停下指示留給主 agent。主 agent 閒著等背景工作時，`/compact` 立刻執行
- **subagent 的 tool call 也會被登記板暫停**：強制流程不能啟動時 (例如 context 不到 200000)，不帶 `defer` 的 gate 一樣把 session 記成 `skipped` 並暫停，被擋住的是那個 subagent 的 tool call，statusline 一樣顯示 `⏸  Paused: waiting for …`
- **只有 subagent 在跑的 session，Claude Code 的 `status` 也是 `busy`** (2.1.358 實測)：點名把它當成工作中的 session，cache 還熱就要等它，但不替它送 `/compact`。強制的一輪裡它的 subagent 下一個 tool 事件會把它拉進來，計畫的一輪就等它以故事 9 步驟 5 的方式 compact
- **context 與 cache 熱度都不算 subagent 的紀錄**：點名的 context 跟故事 6 用同一個算法，跳過 `isSidechain` 的紀錄。cache 熱度只看主對話的紀錄 (算法見登場角色〈點名從 Claude Code 的 session 紀錄算出這一輪還要等誰〉的 cache 熱度)，subagent 的請求不算
- **compact 失敗的判斷只看主 agent**：`compacting` 時只有主 agent 的 tool call 會讓強制流程記 `skipped` (故事 17)，subagent 的不算

## 20. 使用者說先等一下時，計畫切換停在 compact 之前，等他自己 compact

情境是 session 跑在 tmux 裡，計畫流程已經要求 agent 做完手上的單位就停 (`armed`)。使用者剛好回來，想跟 agent 多聊幾句再讓它 compact，或是框裡打著一段還沒送出的話。

**phase 變化**：`armed` → `stopped` → `paused` → (使用者 `/compact`) `compacting` → `waiting` → `standby`。`SessionStart` 與 `/smart-compact-skip` 時 `paused` → `standby`，帳號到門檻時 `paused` → `queued` (照故事 3)，`/smart-compact-resume` 時 `paused` → `stopped`

1. **進入 `paused` 的三種方式**：
   - `stopped` 時使用者送出一般 prompt (故事 4)
   - `stopped` 時 `idle_prompt` 看到框裡是 `draft`，或有排隊的訊息 (`queued`) (故事 4)
   - 帶著 pause 旗標的流程在 agent 停下時：`Stop` 的條件跟故事 1 步驟 6 一樣 (標記、沒有背景工作)，成立時直接進入 `paused` 而不是 `stopped`
2. **`/smart-compact-pause` 由 hook 處理並 block**：計畫流程的 `UserPromptSubmit` 看到 `prompt` 的第一個字是 `/smart-compact-pause`，設 `pause=1`，依當下的 phase 決定結果，然後輸出 `{"decision":"block","reason":…}`。理由只給使用者看 (一行說明結果)，模型看不到，不展開 skill，也不跑回合，所以 `dirty` 不加。強制流程看到這個指令什麼都不做，不跑 gate、不帶停下指示、不印任何東西，因為它的輸出會蓋掉計畫流程的 block (見 entry 的合併規則)。依 phase 的結果：
   - `standby`：只設旗標，留到下一次計畫切換。理由是 `SMART_COMPACT_PAUSE_REPLY_STANDBY`
   - `armed`：只設旗標，agent 照樣做完手上的單位停下，停下後進入 `paused` (`_ARMED`)
   - `stopped`：立刻進入 `paused` (`_PAUSED`)，`paused` 時再下一次也是這個理由
   - `to-compact`、`compacting`、`waiting`、`continuing`，以及強制流程的 phase：只設旗標，這次的 compact 照常進行，旗標留到下一次計畫切換 (`_LATER`)。強制流程只在啟動的那一刻看旗標，決定由 subagent 觸發時 compact 後送不送「繼續」(故事 3)，啟動之後才下的不影響這一次
3. **指令後面多打的文字放回框裡**：被 block 的 slash command Claude Code 不放回框裡 (spec #92 實測)，所以 `/smart-compact-pause 先看一下 lint` 的 `先看一下 lint` 由程式打回去，不按 Enter。打字的是 hook 留在背景的程序，它先等這個流程程序與 entry (`smart-compact.sh`，Claude Code 等的是它，而它可能還在跑強制流程) 都結束 (最多 `SMART_COMPACT_TYPE_BACK_WAIT_SEC` 秒)，再每 0.2 秒看一次框，框是 `empty` 或 `placeholder` 時才打，看到 `draft` (使用者已經在打別的) 就放棄，看到對話框、排隊的訊息或看不懂的框時繼續看，最多看 `SMART_COMPACT_TYPE_BACK_TRIES` 次 (預設 50 次)，次數用完才留檔。hook 超過 `SMART_COMPACT_TYPE_BACK_WAIT_SEC` (預設 30 秒) 還沒結束時放棄，不在 hook 還可能佔著框時打字。沒有打回去的文字 (放棄、框裡有輸入框草稿、送鍵失敗、沒有 tmux) 留在 session 目錄的 `smart-compact-typeback`，權限是 0600，可以自己拿回來。這個檔只放指令後面的文字，被擋下的 prompt 沒送出而 Claude Code 也沒放回時留的份在另外的 `smart-compact-draft-saved.*` (故事 2)，兩者互不覆蓋。下一個帶文字的指令會先清掉舊的檔，而前一個還在等的背景程序看到自己被取代就不打字也不寫檔。開頭的空白與換行、結尾的換行去掉，其餘照被擋下的 prompt 的放回方式 (故事 2 的〈由使用者的 prompt 觸發時…〉，#136)：文字打字、換行用 `M-Enter`，使用者貼上的大段文字照貼上放回，圖片貼圖檔的路徑。圖檔找不到時那張圖換成 `[圖片遺失 #N]`，原文也留在 `smart-compact-typeback`。沒有 tmux 時不打，文字直接留在那個檔。只有指令時什麼都不做
4. **`paused` 期間**：
   - `idle_prompt` 什麼都不做，`paused` 也沒有逾時，使用者離開很久回來，流程還在等他
   - 使用者說話、agent 呼叫 tool 或停下 (有沒有標記都一樣)，phase 都維持 `paused`，因為 agent 現在是在替使用者做事。單位完成照樣記進歷史
   - 點名照樣等它，因為它活著、cache 熱、context 夠大，切帳號會讓它全價重讀。cache 冷了點名自然不等它。帳號到門檻而開始的一輪在窗口 reset 之後只剩這種 session 時例外，見故事 15 的〈窗口 reset 後只剩等使用者操作的 session 時，不切帳號直接放行〉
   - 不被 nudge (故事 11)，因為使用者明確說了先不要。`standby` 或 `armed` 時帶著旗標也一樣 (見下面〈帶著旗標的 `standby` 與 `armed` 跟 `paused` 一樣不被 nudge〉)
5. **使用者自己 `/compact`，或 Claude Code 的 auto-compact**：`PreCompact` 時計畫流程把它當成自己的 compact，phase 變成 `compacting`，設 `user_compact=1`，pause 旗標用掉 (`trigger` 是 `manual` 或 `auto` 都一樣)。之後的 `PostCompact` 跟故事 1 步驟 9、10 一樣，進入 `waiting`、問 `planned`、加入或開始一輪 (故事 9)、照常切帳號、過 gate，一輪還在的話擋到它結束 (故事 14)。差別是最後不送「繼續」，直接回到 `standby` 並清掉 suppress，因為是使用者自己要 compact 的，接下來他自己說
6. **帳號到門檻**：強制流程的啟動條件 (故事 2 步驟 2) 也允許 `paused`，升級跟 `stopped` 一樣 (故事 3)，設 suppress，pause 旗標用掉。被擋下的 prompt 照故事 2 保存
7. **帳號或窗口換了**：`paused` 維持。暫停是使用者說的，只有使用者能解除，別的 session 切了帳號或窗口 reset 都不算。使用者之後自己 compact 時，`PostCompact` 照常用當下的帳號問 `planned`，不必換就不換 (測試列 `paused-account-changed-*`、`paused-window-reset-*`)
8. **`SessionStart`**：`startup`、`resume`、`clear` 時回到 `standby`，清掉 pause 旗標，跟其他 phase 一樣
9. **`/smart-compact-resume`**：回到 `stopped`，pause 旗標用掉，之後跟故事 1 一樣等 `idle_prompt` 送 `/compact` (故事 4)。帳號或窗口換過也一樣，`idle_prompt` 用當下的 helper 重算預算，有空間就送「繼續」而不 compact。指令後面帶了文字而結果會是 `stopped` 時不生效，維持 `paused`，pause 旗標也不清 (故事 4 的 `/smart-compact-resume 文字`)

**pause 旗標只由使用者解除**：從 `paused` 離開時 (上面的 5、6、8、9) 用掉，`/smart-compact-resume` 與 `/smart-compact-skip` 在任何 phase 都清掉它，resume 只有帶了文字而不生效的那次不清。除此之外旗標一直留著：回到 `standby` 不清，帳號或窗口換了也不清，旗標本身不記帳號與窗口。所以 `armed` 時下了 pause，之後強制流程接手並切了帳號 (從 `armed` 升級時旗標留著，只有從 `paused` 升級才用掉)，或窗口 reset 讓 `armed` 取消回到 `standby`，新窗口的下一次計畫切換一樣停在 compact 之前 (測試列 `pause-flag-armed-forced-switch-pauses`、`pause-flag-armed-window-reset-kept`)。在 `to-compact` 之後的 phase 與強制流程的 phase 下的旗標同樣留給下一次計畫切換，這次流程自己切了帳號也不丟。

**帶著旗標的 `standby` 與 `armed` 跟 `paused` 一樣不被 nudge**：帶著旗標時別的 session 的 nudge 不送 `/compact` 也不記，這一輪照樣等它，`busy` 時也不算在「正在工作」裡擋住別的閒置 session (故事 11)。等待在使用者處理它 (自己 compact、`/smart-compact-resume`)、在那裡下 `/smart-compact-skip`，或用 `smart-compact exempt` 時結束。帳號或窗口換了之後也一樣。旗標不阻止強制切換，session 自己開始的強制流程照常進行，但是由 subagent 觸發時，旗標會讓 compact 後不送「繼續」(故事 3)。

**`stopped` 時 pause 與 `idle_prompt` 同時到**：`idle_prompt` 看完輸入框之後、拿鎖之前，pause 先把 phase 改成 `paused`，`idle_prompt` 在鎖底下重讀發現不是 `stopped` 就什麼都不送 (測試列 `race-pause-vs-idle`)。反過來 `idle_prompt` 先送出 `/compact`，phase 已經是 `to-compact`，pause 只設旗標，這次照常 compact。

**statusline**：第三行是 `[paused]`，有進度檔時是 `📋 … budget … [paused]`。還沒用到的 pause 旗標在標籤後面顯示成 ` pause`，例如 `[armed] pause`，`standby` 而有進度檔時是 `📋 … budget … pause`，沒有進度檔時只有 `pause`。`paused` 時不另外顯示 ` pause`。

## 改程式時要守住的慣例，多半是為了讓平行跑的程序不互相覆蓋

這一節是從程式的 comment 搬過來的，記的是改程式之前要知道、但從單一函式看不出來的規則。

### 狀態檔整份在鎖裡讀改寫，讀的人不拿鎖

- **寫入**：兩個流程在同一個事件上平行跑，所以每次寫入都是在 `smart-compact-state.lock` 底下重讀整份檔案、改自己的欄位、再整份寫回，對方的欄位照讀到的樣子留著。強制流程的 `__forced_write` 因此在鎖裡重讀檔案，再把 `FORCED_*` 蓋上去，計畫流程在這段期間寫的 `dirty`、`skip`、`armed_*` 都會保留
- **讀取**：statusline 與別的 session 讀狀態檔不拿鎖，因為每次寫入都是先寫同目錄的暫存檔再 `mv`，讀到的一定是完整的一份
- **`standby` 帶著 `kind`**：意外寫出這種檔案時，讀的時候丟掉 `kind`，兩個流程都不會以為自己擁有這個 phase
- **鎖不巢狀**：持有狀態鎖時收到的訊號只記下來，放開鎖之後才處理 (`__cs_lock`/`__cs_unlock`、`__forced_cs_lock`/`__forced_cs_leave`)，因為訊號處理程式自己也要拿這把鎖。登記板的鎖也從不跟狀態鎖同時拿
- **切帳號時延後訊號**：gate 執行 `cswap switch`、確認並整理登記板的期間 `__HOLD_SIGNALS` 是 1，兩個流程的 trap 這時都只記下訊號，切完 (成功時刪掉登記板，失敗時交回切換權並把帳號記進 `failed`) 才由 `__release_signals` 呼叫流程的 `__ON_SIGNALS_RELEASED` 處理，所以使用者打字或 unhold 不會把切換切成一半，也不會把切換權留到租約結束。兩個流程的 `PostCompact` 與被登記板擋住的別人的 compact (`__forced_hold_foreign`) 都設了 `__ON_SIGNALS_RELEASED`，新加會呼叫 `__gate` 的路徑也要設，否則記下的訊號要等這一輪結束才處理。切換期間收到第二個訊號時一樣只記下，hook 只結束一次

### 登記板的欄位一律經過 `__RB_VARS`，刪登記板一律經過 `__round_delete`

- 要保留呼叫者 `RB_*` 變數的函式宣告 `local $__RB_VARS` (故意不加引號，讓它拆成多個字)，所以新增欄位要改三處：`common-helpers.sh` 的 `__RB_VARS` 與 `__round_read`，以及 `smart-compact-round.sh` 的 `__round_write`。新欄位是 `smart-compact-common.sh` 需要的最新登記板欄位時，也要把它的舊版檢查改看這個欄位
- `__round_delete` 先寫新的結束標記再刪登記板與名單檔，結束標記寫不出來也照樣刪。`__round_dissolve` 在呼叫它之前先寫放行標記，放行標記寫不出來就不刪
- 沒有合法 `started` 行的登記板當成沒有，但不刪掉，下一個寫入的人會整份重寫

### 草稿檔 `smart-compact-draft` 記下這次怎麼移開輸入框草稿，只有 Ctrl+S 暫存時才留下框裡的每一行

強制流程與 nudge 處理輸入框草稿時 (框是空的不寫)，把做法寫進那個 session 的目錄，一行一個欄位，整份寫好或完全不寫，權限 0600：

- **`mode=`**：`stash` (輸入框草稿用 Ctrl+S 存進暫存位，Claude Code 會自己放回來，後面是框裡原本的每一行) 或 `send` (送出輸入框草稿讓 hook 擋下，Claude Code 已經放回框裡，所以沒有行也不比對)。舊版 nudge 留下的 `retype`、`retype-pending` 檔不打任何字，只在 note 寫出輸入框草稿的備份在哪
- **`readable=`**：只對 `stash` 有意義。1 表示後面的行是完整的文字，compact 後逐行比對。0 表示框邊上有 `↑ N more`/`↓ N more` 或有 `[Pasted text …]`，行不完整，compact 後只確認框裡有輸入框草稿。`send` 一律是 0
- **`round=<id> at=<epoch>`**：只有 nudge 寫的檔有，讓那個 session 的 `PostCompact` 分辨是不是這一輪移開的輸入框草稿

### entry hook 先攔下 smart compact 送出的輸入框草稿，其他事件分派給兩個流程，再合併輸出與結束碼

- **送出的輸入框草稿**：`UserPromptSubmit` 時 entry 先看是不是 smart compact 按 Enter 送出的輸入框草稿 (記號之後第一則不是 handback 的 prompt，見故事 2〈送出輸入框草稿分七步，每一步先看框再按下一個鍵〉的 hook 端)。是的話 entry 自己擋著等控制端放行，然後 block，兩個流程都不啟動，因為這則 prompt 不屬於任何一個流程
- **分派**：`PreToolUse` 只跑強制流程 (計畫流程跑的話每個 tool call 都要拿它的鎖)，`Notification` 只跑計畫流程，其他事件兩個都跑，包括讀不出事件名稱的輸入 (例如 `{}`)。分派之前 entry 在 `PreCompact` 與 `PostCompact` 記下或清掉進行中的 compact，而 `StopFailure` 只有在那次 compact 確定失敗時才分派，其他的直接以 0 結束 (故事 7〈compact 失敗時不再等它…〉)
- **stdout**：只有一個流程印東西時原樣印出。兩個都印出帶 `hookSpecificOutput.additionalContext` 的 JSON 時合併成一個物件，強制流程的在前、中間隔一個空行，因為兩者衝突時生效的是強制流程的停下指示。`UserPromptSubmit` 時不合併，兩個流程都有輸出時只印強制流程的，因為這時強制流程是要 agent 立刻停下或擋下這則 prompt，而計畫流程印的暫停指示要它做完手上的事才停，取消指示叫它接著做 (agent 還在做事時下的 skip 就是取消指示)。其他組合也只印強制流程的，因為 block 不能被稀釋，實際上兩個流程不會一起 block，計畫流程只擋自己的三個指令，而這時強制流程什麼都不印。丟掉計畫流程的輸出時，在 stderr 印 `smart-compact: dropped planned output`
- **`Stop` 時計畫流程有輸出就刪掉 `turn_stop`**：計畫流程只有在要 agent 接著做時才對 `Stop` 印東西 (故事 1 步驟 6)，而平行跑的強制流程已經把這個時間當成回合結束寫進 `turn_stop`，留著的話 agent 還在做事，statusline 卻顯示回合已經結束
- **結束碼**：強制流程不是 0 就用它的，否則用計畫流程的。每個流程的結束碼來自它寫的 rc 檔 (`SMART_COMPACT_RC_FILE`)，沒有 rc 檔或內容不是數字時才用 `wait` 的值，因為訊號剛好在流程以非 0 結束的那一刻到達時，`wait` 可能回報 0。被 SIGKILL 或沒有 trap 的訊號殺掉的流程不寫 rc 檔。兩個流程的 `exit` 因此是覆寫過的函式，新加的 `exit` 也會自動寫 rc 檔
- **timeout**：兩個流程共用這個事件註冊時的 timeout，所以計畫流程的 `PostToolUse` 超過 60 秒時，會連強制流程的輸出一起被丟掉
- **訊號**：TERM 與 HUP 轉給還在跑的流程，等它們各自收尾，再照上面的規則合併。流程啟動之前到的訊號先記下來，讀完輸入發現有訊號就以 143 結束，不啟動任何流程，因為還沒設好 trap 的流程收到訊號只會直接死掉。entry 擋著輸入框草稿等放行時收到 TERM 或 HUP，把拿走的記號放回去並立刻 block (以 0 結束)，因為使用者按 Esc 時 Claude Code 會再送一次同一則 prompt，記號要留給那一次
- **背景程序等 entry 結束**：計畫流程從 `SMART_COMPACT_ENTRY_PID` 拿到 entry 的 pid，指令後面多打的文字要等 entry 結束才打回框裡，強制流程替被擋下的 prompt 記下的 `smart-compact-prompt-hook` 也是 entry 的 pid

## 調整行為的常數在用到它的檔案裡，只有一個流程用的就在那個流程的 script 裡

共用的常數在 `common-helpers.sh` (statusline 也讀的)、`smart-compact-common.sh`、`smart-compact-input-field.sh` (打字後等框顯示、送出輸入框草稿、讀超出框高度的輸入框草稿第一列用的) 與 `smart-compact-round.sh` (nudge 用的)，只有計畫流程或強制流程用的在 `hooks/smart-compact-planned.sh`、`hooks/smart-compact-forced.sh`，只有 entry 用的在 `hooks/smart-compact.sh`，helper 的在 `hwap-helper.sh`。大多放在檔案開頭，`smart-compact-input-field.sh`、`smart-compact-round.sh` 的常數，以及 `SMART_COMPACT_SKIP_AT_WORK_SEC`、`SMART_COMPACT_TYPE_BACK_*`、`SMART_COMPACT_FOLLOWER_*`、`SMART_COMPACT_RESTORE_POLL_SEC`、`SMART_COMPACT_RESTORE_HINT_SEC`、`SMART_COMPACT_CONT_SETTLE_SEC`、`SMART_COMPACT_MANAGED_DIR` 放在檔案中段、用到它們的函式前面。

| 常數 | 值 | 意義 | 位置 |
|---|---|---|---|
| `SMART_COMPACT_WARN_UNITS` | 2 | 預算不超過它時 statusline 警告 | `common-helpers.sh` |
| `SMART_COMPACT_ARM_UNITS` | 1 | 完成單位而預算不超過它時進入 `armed`，`armed` 期間完成單位時再注入暫停指示 | `hooks/smart-compact-planned.sh` |
| `SMART_COMPACT_CANCEL_UNITS` | 4 | 預算超過它時取消 `armed` 或 `stopped`，`idle_prompt` 時超過它就不 compact 直接送「繼續」 | `hooks/smart-compact-planned.sh` |
| `SMART_COMPACT_MIN_CONTEXT` | 200000 | 兩種流程開始的 context 門檻 | `smart-compact-common.sh` |
| `SMART_COMPACT_MARKER` | `[[STOP_FOR_COMPACT]]` | agent 停下時寫在最後一行的標記 | `hooks/smart-compact-planned.sh` |
| `SMART_COMPACT_RATE_SAMPLES` | 5 | 預算取最近幾筆每個單位的消耗平均 | `common-helpers.sh` |
| `SMART_COMPACT_HISTORY_PER_ACCOUNT` | 20 | 歷史檔每個帳號保留幾行 | `hooks/smart-compact-planned.sh` |
| `SMART_COMPACT_SENT_TTL_SEC` | 120 | `to-compact`、`continuing` 的逾時，也是登記板上的 `sent` 多久沒變成 `compacting` 就重送 | `common-helpers.sh` |
| `SMART_COMPACT_COMPACT_TTL_SEC` | 900 | 兩種流程 `compacting` 的逾時，也是登記板上的 `compacting` 一律要等、擋住切換權的上限，超過之後閒置的 session 可以再被送 `/compact` | `common-helpers.sh` |
| `SMART_COMPACT_IDLE_GRACE_SEC` | 20 | `stopped` 的逾時是 `messageIdleNotifThresholdMs` 加上這麼多秒 | `common-helpers.sh` |
| `SMART_COMPACT_STOPPED_TTL_SEC` | 80 | 讀不到 `messageIdleNotifThresholdMs` 時 `stopped` 的逾時，也就是預設的 60 秒加 20 秒 | `common-helpers.sh` |
| `SMART_COMPACT_SKIP_AT_WORK_SEC` | 1 | agent 寫標記停下之後這麼多秒內執行的 `/smart-compact-skip`，算成它還在做事時下的 (故事 4) | `hooks/smart-compact.sh` |
| `SMART_COMPACT_STOPPING_TTL_SEC` | 120 | `stopping` 的逾時 | `common-helpers.sh` |
| `SMART_COMPACT_ROUND_POLL_SEC` | 15 | 在等名單的 gate 與被擋住的 hook 多久看一次登記板與點名。statusline 的名單檔超過它的 2 倍加 5 秒沒更新就不算 | `common-helpers.sh` |
| `SMART_COMPACT_ROUND_ASK_SEC` | 120 | 名單不空時在等的 gate 多久重問 helper，也是全機問 `planned` 確認一輪還需不需要、被擋住的 hook 替一輪做決定的間隔 | `smart-compact-common.sh` |
| `SMART_COMPACT_SWITCH_CLAIM_TTL_SEC` | 120 | 切換權的租約，過期就由別人接手 | `smart-compact-common.sh` |
| `SMART_COMPACT_CACHE_TTL_SEC` | 3600 | 最後一次請求之後 cache 還熱多久 | `smart-compact-common.sh` |
| `SMART_COMPACT_NUDGE_SOON_PCT` | 18 | cache 剩下的時間不超過 TTL 的這個百分比時，閒置 session 不等正在工作的 session 就被 nudge (故事 11) | `smart-compact-common.sh` |
| `SMART_COMPACT_BOX_POLL_SEC` | 2 | 對話框開著時強制流程多久再看一次框，也是背景程序等框看得懂再打 `/compact`、等 Ctrl+S 暫存回來的輸入框草稿讀得完整、替輸入框草稿送「繼續」前重看框，以及計畫流程等 copy mode 時做閒置判斷的間隔 | `smart-compact-input-field.sh` |
| `SMART_COMPACT_FOLLOWER_TMUX_SEC` | 10 | 計畫流程等 copy mode 的背景程序呼叫 tmux 多久沒回應就放棄並結束 | `hooks/smart-compact-planned.sh` |
| `SMART_COMPACT_FOLLOWER_HELPER_SEC` | 60 | 同一個背景程序呼叫 helper 多久沒回應就放棄並結束 | `hooks/smart-compact-planned.sh` |
| `SMART_COMPACT_FOLLOWER_KILL_SEC` | 2 | 上面兩個時間到了、送出結束訊號之後，被呼叫的程序還沒結束時再等多久就強制結束它 | `hooks/smart-compact-planned.sh` |
| `SMART_COMPACT_RESTORE_WAIT_SEC` | 2 | `PostCompact` 結束後 Ctrl+S 暫存的輸入框草稿還沒回來時重看多久，到了框是空的就按一次 Ctrl+S | `hooks/smart-compact-forced.sh` |
| `SMART_COMPACT_RESTORE_POLL_SEC` | 0.5 | 上一列重看的間隔，也是下一列的間隔 | `hooks/smart-compact-forced.sh` |
| `SMART_COMPACT_RESTORE_HINT_SEC` | 2 | 回來的輸入框草稿跟存下的行不同時，再看暫存提示有沒有出現多久 | `hooks/smart-compact-forced.sh` |
| `SMART_COMPACT_RESTORE_GIVEUP_SEC` | 900 | 背景程序等這次 hook 結束的上限，也是 Ctrl+S 暫存的輸入框草稿回來後等它讀得完整，以及 compact 完替輸入框草稿送「繼續」時框開著對話框或看不懂而重看的上限 | `hooks/smart-compact-forced.sh` |
| `SMART_COMPACT_SEND_POLL_SEC` | 0.05 | 送出輸入框草稿時每次輪詢與穩定判斷的間隔 | `smart-compact-input-field.sh` |
| `SMART_COMPACT_SEND_TERM_GRACE_SEC` | 1 | 送出輸入框草稿時，草稿的 hook 發現控制端不在之後，再等自己的 TERM (Esc) 多久 | `smart-compact-input-field.sh` |
| `SMART_COMPACT_SEND_GRACE_SEC` | 1 | 送出輸入框草稿的一步超過這麼久還沒等到預期的框就暫停 | `smart-compact-input-field.sh` |
| `SMART_COMPACT_SEND_PAUSE_POLL_SEC` | 0.5 | 暫停時多久重看一次框 | `smart-compact-input-field.sh` |
| `SMART_COMPACT_TYPED_WAIT_SEC` | 120 | 打完字 (`/compact …`、「繼續」) 之後等框顯示出那段文字才按 Enter 的上限，等不到就不按 Enter。超過 `SMART_COMPACT_SEND_GRACE_SEC` 還沒顯示時算成在等看不懂的框 | `smart-compact-input-field.sh` |
| `SMART_COMPACT_NUDGE_TYPED_WAIT_SEC` | 3 | nudge 打 `/compact` 時等框顯示它的上限 (空框時在登記板的鎖裡等，所以很短)，等不到就由下一圈看到框裡剛好是那段 `/compact` 時只補 Enter | `smart-compact-round.sh` |
| `SMART_COMPACT_NUDGE_SEND_WAIT_SEC` | 20 | nudge 送出輸入框草稿時，控制端最多等多久就放棄 (故事 11)，要比 `SMART_COMPACT_SENT_TTL_SEC` 短 | `smart-compact-round.sh` |
| `SMART_COMPACT_SLASH_MARK_SEC` | 60 | 超出框高度的輸入框草稿移游標讀到第一列、知道不能送 (以 `/` 開頭，或開頭跟 handback 一樣) 之後，畫面不變時多久內不再移游標重讀 | `smart-compact-input-field.sh` |
| `SMART_COMPACT_SEND_RELEASE_TTL_SEC` | 600 | 放行了而一直沒被拿走的記號，放行之後多久就不再擋下 prompt。控制端按下 Enter 後就被強制結束時留下的「已按 Enter」記錄也用它：寫下之後多久就不再擋下 prompt，也不再擋住同一個 pane 的新送出 | `smart-compact-input-field.sh` |
| `SMART_COMPACT_SEND_WAIT_SEC` | 120 | hook 擋著輸入框草稿等控制端放行的上限，也是控制端已經不在的記號多久算過期，以及 compact 完用 Ctrl+S 送「繼續」後等輸入框草稿回來的上限 | `smart-compact-input-field.sh` |
| `SMART_COMPACT_CONT_SETTLE_SEC` | 2.5 | compact 完用 Ctrl+S 暫存輸入框草稿、送出「繼續」之後至少看框這麼久，之後框要連續 1 秒不變、而且 Enter 之後 0.5 秒內啟動的 `UserPromptSubmit` hook 都結束了才下判斷，一直剛好是「繼續」就當成被擋下 | `hooks/smart-compact-forced.sh` |
| `SMART_COMPACT_MANAGED_DIR` | `/etc/claude-code` | (測試用) 讀 managed settings (`managed-settings.json` 與 `managed-settings.d/*.json`) 的目錄，用來找「繼續」的 `UserPromptSubmit` hook | `hooks/smart-compact-forced.sh` |
| `SMART_COMPACT_PROMPT_HOOK_WAIT_SEC` | 10 | 送回被擋下的 prompt 之前，等擋下它的 hook 結束的上限 (故事 14) | `hooks/smart-compact-forced.sh` |
| `SMART_COMPACT_TYPE_BACK_WAIT_SEC` | 30 | 指令後面多打的文字打回框裡之前，等這次 hook 結束的上限 (故事 20) | `hooks/smart-compact-planned.sh` |
| `SMART_COMPACT_TYPE_BACK_TRIES` | 50 | 打回上面那段文字之前最多看幾次框 (每次隔 0.2 秒) | `hooks/smart-compact-planned.sh` |
| `CSWAP_ADD_TIMEOUT_SEC`、`CSWAP_SWITCH_TIMEOUT_SEC` | 30 | `cswap add`、`cswap switch` 的時間上限 | `smart-compact-common.sh` |
| `CSWAP_KILL_AFTER_SEC` | 5 | 上面兩者忽略 TERM 時再等多久強制結束 | `smart-compact-common.sh` |
| `CSWAP_ADD_RETRY_SEC` | 600 | `cswap add` 失敗後多久內不再嘗試 | `smart-compact-common.sh` |
| `RATE_LIMIT_GATE_PCT_5H`、`RATE_LIMIT_GATE_PCT_7D` | 95、98 | 窗口算用完的百分比，也是預算計算的終點 | `hwap-helper.sh` |
| `RATE_LIMIT_RESUME_BUFFER_SEC` | 120 | reset 之後再多等多久才算恢復 | `hwap-helper.sh` |
| `RATE_LIMIT_UNKNOWN_RESET_RECHECK_SEC` | 300 | 不知道何時 reset 時多久重問一次 | `hwap-helper.sh` |
| `RATE_LIMIT_HINT_TOLERANCE_SEC` | 3 | 兩個 reset 時間差多少以內算同一個窗口 (suppress 是否成立也用它) | `hwap-helper.sh` |
| `PLANNED_SWITCH_MAX_AGE_SEC` | 660 | `planned` 查詢只信任多新的候選資料，跟著 cswap 的抓取排程 | `hwap-helper.sh` |
| `PLANNED_SWITCH_MIN_GAIN` | 1.2 | `planned` 查詢要求候選帳號的分數至少是目前帳號的幾倍 | `hwap-helper.sh` |
| `CSWAP_LIST_TIMEOUT_SEC` | 30 | `cswap list --json` 的時間上限 | `hwap-helper.sh` |
| `CSWAP_LIST_KILL_AFTER_SEC` | 5 | `cswap list` 忽略 TERM 時再等多久強制結束 | `hwap-helper.sh` |

文字都以單引號包住，大多放在用到它的檔案開頭：

- `SMART_COMPACT_PAUSE_TEXT`：計畫切換給主 agent 的暫停指示 (`PostToolUse` 注入，回報或別的 session 的訊息叫醒主 agent 時由 `UserPromptSubmit` 帶出)，包括收到「繼續」之後哪些工作要接著做，在計畫流程
- `SMART_COMPACT_SUBAGENT_PAUSE_TEXT`：直接給剛做完單位的 subagent 的停下指示 (`PostToolUse` 注入)，在計畫流程
- `SMART_COMPACT_CANCEL_TEXT`：計畫切換的取消指示 (`PostToolUse`、回報或訊息叫醒主 agent 的 `UserPromptSubmit`、agent 做事時下的 skip 放行的那次 `UserPromptSubmit`，或 `Stop` 注入)，在計畫流程
- `SMART_COMPACT_PLANNED_COMPACT_TEXT`：計畫切換接在 `/compact` 後面的摘要指示，在計畫流程
- `SMART_COMPACT_STOP_TEXT`：強制切換的停下指示 (`PreToolUse`、`PostToolUse` 或 `UserPromptSubmit` 注入)，在強制流程
- `SMART_COMPACT_FORCED_COMPACT_TEXT`：強制切換接在 `/compact` 後面的摘要指示，在強制流程
- `SMART_COMPACT_BLOCK_REASON`：擋下使用者 prompt 時顯示的理由，在強制流程
- `SMART_COMPACT_DRAFT_BLOCK_REASON`：擋下 smart compact 送出的輸入框草稿時顯示的理由，在 `smart-compact-common.sh`
- `SMART_COMPACT_IMAGE_MISSING`：程式放回被擋下的 prompt 時，圖檔已經不見的那張圖改打進框裡的字 (`[圖片遺失 #N]`)，在 `smart-compact-input-field.sh` 的中段
- `SMART_COMPACT_NUDGE_COMPACT_TEXT`：替閒置 session 送的 `/compact` 後面的摘要指示 (故事 11)，在 `smart-compact-common.sh`
- `SMART_COMPACT_CONTINUE_TEXT`：compact 後送出的「繼續」，在 `smart-compact-common.sh`。計畫流程靠這個字串完全相符來辨認自己送的訊息，所以改它時兩邊會一起改
- `SMART_COMPACT_PAUSE_REPLY_STANDBY`、`_ARMED`、`_PAUSED`、`_LATER`：`/smart-compact-pause` 被 block 時給使用者看的一行說明，依當下的 phase 選一個 (故事 20)，在計畫流程
- `SMART_COMPACT_SKIP_REPLY`、`_ARMED`、`_STOPPED`、`_TAKEOVER`：`/smart-compact-skip` 被 block，或放行而 agent 接著做時，給使用者看的一行說明，依當下的 phase 選一個 (故事 4)，在計畫流程
- `SMART_COMPACT_RESUME_REPLY_STOPPED`、`_ARMED`、`_STANDBY`、`_LATER`、`_TEXT`：`/smart-compact-resume` 被 block 時給使用者看的一行說明，依結果選一個，帶了文字而不生效時是 `_TEXT` (故事 4)，在計畫流程

辨認畫面用的樣式也在 `smart-compact-common.sh` 開頭，都是 awk 的 ERE，`tests/roles/claude_code/smart-compact-e2e.sh` 用真的 Claude Code 確認：

- `SMART_COMPACT_STASH_HINT_RE`：框上方橫線之上那一行的「已暫存」提示 `draft stashed`，靠右，跟其他提示用 ` · ` 連在一起 (2.1.346 量到)
- `SMART_COMPACT_BOX_MORE_RE`：框的上下橫線裡的 `↑ N more`、`↓ N more` (例如 `─── ↑ 31 more ───`，2.1.346 量到)，表示框裡的字比框高，`❯` 那一行可能已經捲出框外。看到它時 Ctrl+S 暫存的輸入框草稿不逐行比對、送出輸入框草稿前要移游標讀第一列，看是不是以 `/` 開頭或開頭跟 handback 一樣、被擋下的 prompt 只比看得到的那段
- `SMART_COMPACT_PASTED_RE`：`[Pasted text #N]` 或 `[Pasted text #N +M lines]`，只用來判斷 Ctrl+S 暫存的輸入框草稿行不完整。被擋下的 prompt 比對時認的四種 placeholder 寫在比對函式裡，不是這個常數
- `SMART_COMPACT_DIALOG_SEND_RE`、`SMART_COMPACT_DIALOG_HINT_RE`、`SMART_COMPACT_DIALOG_FOOTER_LINES`：判斷對話框開著的兩組字，以及沒有輸入框時往上找幾行 (3)
- `SMART_COMPACT_QUEUED_RE`、`SMART_COMPACT_QUEUED_HINT`、`SMART_COMPACT_QUEUED_BOX_RE`：判斷有排隊的訊息的三樣東西，也就是框上方的 `⎿  Queued` 行、它後面的提示 ` · ctrl+x ctrl+s to send now`，以及框裡的 `Press up to edit queued messages`

其他相關的設定：

- hook 的 timeout 在 `tasks/smart-compact.yml` 的註冊參數裡 (`PreToolUse:691200` 等)
- `idle_prompt` 的 60 秒是 Claude Code 的 `~/.claude.json` 裡的 `messageIdleNotifThresholdMs` (預設 60000，官方文件沒寫)，不在這個 role 裡。hook 讀這個設定算 `stopped` 的逾時，所以改了它不用改 role
- 測試可以用環境變數 `SC_TMP_BASE` 把所有 `/tmp/claude-<uid>` 底下的檔案 (包括登記板與名單檔) 搬到別處，用 `SMART_COMPACT_SESSIONS_DIR`、`SMART_COMPACT_PROJECTS_DIR` 換掉 Claude Code 的 session 紀錄與 transcript 目錄，用 `SMART_COMPACT_HISTORY_FILE` 換掉 `history.jsonl`
- 下面這些讀的是 `${變數:-預設值}`，讓測試可以縮短，所以使用者環境裡 export 了同名變數也會改變它們：`SMART_COMPACT_SKIP_AT_WORK_SEC`、`SMART_COMPACT_ROUND_POLL_SEC`、`SMART_COMPACT_NUDGE_SEND_WAIT_SEC`、`SMART_COMPACT_ROUND_ASK_SEC`、`SMART_COMPACT_SWITCH_CLAIM_TTL_SEC`、`SMART_COMPACT_BOX_POLL_SEC`、`SMART_COMPACT_FOLLOWER_TMUX_SEC`、`SMART_COMPACT_FOLLOWER_HELPER_SEC`、`SMART_COMPACT_FOLLOWER_KILL_SEC`、`SMART_COMPACT_RESTORE_WAIT_SEC`、`SMART_COMPACT_RESTORE_POLL_SEC`、`SMART_COMPACT_RESTORE_HINT_SEC`、`SMART_COMPACT_RESTORE_GIVEUP_SEC`、`SMART_COMPACT_PROMPT_HOOK_WAIT_SEC`、`SMART_COMPACT_TYPE_BACK_WAIT_SEC`、`SMART_COMPACT_TYPE_BACK_TRIES`、`SMART_COMPACT_TYPED_WAIT_SEC`、`SMART_COMPACT_NUDGE_TYPED_WAIT_SEC`、`SMART_COMPACT_SEND_POLL_SEC`、`SMART_COMPACT_SEND_WAIT_SEC`、`SMART_COMPACT_SEND_GRACE_SEC`、`SMART_COMPACT_SEND_PAUSE_POLL_SEC`、`SMART_COMPACT_SEND_RELEASE_TTL_SEC`、`SMART_COMPACT_SLASH_MARK_SEC`、`SMART_COMPACT_CONT_SETTLE_SEC`、`SMART_COMPACT_MANAGED_DIR` 與四個 `CSWAP_*`。helper 的 `CSWAP_LIST_TIMEOUT_SEC`、`CSWAP_LIST_KILL_AFTER_SEC` 則讀 `HWAP_CSWAP_LIST_TIMEOUT_SEC`、`HWAP_CSWAP_LIST_KILL_AFTER_SEC`
- CLI 找函式庫的位置是 `SMART_COMPACT_HELPERS`，沒設時是 `${CLAUDE_CONFIG_DIR:-~/.claude}/smart-compact-common.sh`，其他四個檔在它的同一個目錄

## 跨機器、真實的多 session 與 Claude Code 內部格式的變動，這份文件沒有保證

- **貼上的內容以換行結尾時**：`<pasted_content>` 裡結尾的換行跟包裝的換行合在一起 (#102 實測)，程式放回時分不出原本有沒有那個換行，所以多行的貼上一律補一個 (單行的不補)。送出的內容跟原本一樣 ([UserPromptSubmit 拿到什麼的實測](superpowers/spikes/2026-12-19-user-prompt-submit-payload.md) 的 Q4)，只有框裡 placeholder 的行數可能多 1
- **`[✦ Team setup guide #N]`**：沒有實測過它在原文裡對應什麼，比對時當成任意一段，所以它藏起來的內容被改過，或緊鄰它的文字被刪掉時一樣會送
- **跨機器的協調**：cswap 的帳號是每台機器各自的，登記板只在同一台機器的 `/tmp` 裡
- **沒有用真的 session 跑完一整輪切帳號**：點名、等待、輪流 compact 與換帳號這些多 session 的行為，是在 Docker 裡用 hook 的 seam 模擬的，也就是用幾個 `sleep` 程序當成活著的 session，換掉 session 紀錄與 transcript 的目錄寫出假的紀錄。開兩個真的 Claude Code 的 e2e 情境只驗證一個 session 收到另一個傳來的訊息之後怎麼走 (例如 `nudge-peer-report`、`planned-peer-message`)，整輪的真實環境試用由使用者在部署後決定
- **model 是否照停下的指示做**：e2e 的 Messages API 是假的，subagent 的回答照腳本走。`planned-sub-*` 情境證明的是指示出現在那個 subagent 的下一個請求、主 agent 收到它該收到的文字、`SendMessage` 叫得回同一個 subagent，沒有證明真的 model 收到後會停下並回報
- **Claude Code 的內部行為**：session 紀錄、transcript 的 `api-request` 與 `away_summary` 紀錄、對話框的按鍵行為都沒有公開文件，是 2026-12-03 從 Claude Code 2.1.335 查到的。`history.jsonl` 的格式與 `/btw` 寫它的時機是 2026-12-12 對 2.1.336 實測的。新版本改了格式時點名會退回單一 session (故事 13)，`history.jsonl` 看不懂時 cache 熱度只看 transcript，但如果欄位還在而意思變了，可能等錯或送錯 session。回合進行中送出的 slash command 在回合結束後馬上執行，是 2026-12-31 對 2.1.358 實測的，新版本隔得更久時，做事時下的 skip 就跟停下之後才下的一樣 (故事 4)。`UserPromptSubmit` 拿到的 prompt 格式 (`<pasted_content>`、`attachments[].file_path`)、hook block 時 Claude Code 把 prompt 連 placeholder 與圖片原樣放回框裡，以及閒著時一個 `UserPromptSubmit` hook 還在跑時不跑別則 prompt 的 hook，都沒有公開文件。前兩項是 2026-12-19 對 2.1.351 實測的，最後一項是 2026-12-21 對 2.1.353 重測的 (故事 2)，e2e 在 2.1.353 都通過。新版本改了這些時，送出輸入框草稿可能放不回框裡 (hook 擋下時另存的完整 prompt 備份仍在 session 目錄)
- **cswap 沒有公開文件的格式**：認請求帳號與判斷被拒絕時，程式讀 cswap 的 `sequence.json`、`pin-proxy/`、`pin-cleared`、設定檔，以及 `cswap list --json` 的 `usage.rejected`。role 裝的是 1.9.0 以上的版本，e2e 測的是 1.9.0。新版本改了前幾個檔案而讓程式認不出來時，會退回讀 `~/.claude.json` 的帳號，釘帳號時那是釘住的帳號。不再給 `usage.rejected` 時，就看不出帳號剛被拒絕
- **hook 擋住時 statusline 會不會重繪**：這由 Claude Code 決定，這份文件描述的是重繪時會看到什麼
