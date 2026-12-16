# E3：smart compact 改名與去重複，lib 缺少時回報錯誤 Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-16-smart-compact-cleanup-design.md` 〈結構整理〉的改名與去重複兩條

**Ticket:** #118

**Base:** `feat/115-smart-compact-cleanup` (5414d2c，已包含 E2 拆好的八個檔)

**Goal:** 在 E2 的檔案結構上把舊前綴改成反映現在角色的名字、同一段邏輯只留一份，並讓 lib 缺少時兩個流程都 `exit 1`。除了這一條，行為完全不變。

## Acceptance criteria (逐字取自 #118)

- [ ] 識別字不再帶舊前綴 (`IC_`、`HW_`、`__hw_`、`__HWAP_` 等)，新名字在 plan 定案；從 session JSON 讀進來的欄位用 `waiting_for`、`name_source`、`proc_start`、`entrypoint`、`kind`、`transcript`；測試用的環境變數跟著改
- [ ] 磁碟格式 (state、登記板、旗標、暫存檔名)、`SMART_COMPACT_*` 設定、指令名、`hwap-helper.sh` 的檔名與介面都沒變
- [ ] 暫存目錄路徑只由一個函式算；讀 hook 輸入欄位的函式兩個流程與調度共用一份 (計畫流程的寫法)
- [ ] phase 的逾時表只有一份，兩個流程與 statusline 都查它
- [ ] block 輸出、設 suppress (沿用 armed 的帳號與窗口)、screen 的 msgwait 包裝、行程結束碼包裝與 rc 檔 trap 各只有一份
- [ ] lib 缺少時計畫流程與強制流程都 `exit 1`，有測試
- [ ] 刪除舊 skill 的兩個 task 合成一個；`hwap-helper.sh` 選 python 時確認是 3 版
- [ ] 全套測試通過 (只改名稱，不改斷言)，role 在 Docker 跑兩次第二次 `changed=0`

## 改名對照表

改名都是機械式的取代，一個前綴一個 commit，role、測試與 `docs/smart-compact.md` 一起改。

| 舊 | 新 | 範圍 |
|---|---|---|
| `IC_<state key>` (例如 `IC_phase`) | `SC_<state key>` | 狀態檔讀進來的變數，`__state_read`/`__state_write` 的 `printf -v "SC_$__k"` |
| `IC_TMP_BASE`、`IC_CLAUDE_PID`、`IC_CLAUDE_START`、`IC_TEST_CS_SLEEP` | `SC_TMP_BASE`、`SC_CLAUDE_PID`、`SC_CLAUDE_START`、`SC_TEST_CS_SLEEP` | 測試用的環境變數 (後兩個也是背景程序之間傳值用) |
| 傳給 awk/python 的 `IC_P`、`IC_HINT`、`IC_CFG`、`IC_INPUT` 等 | `SC_P`、`SC_HINT`、`SC_CFG`、`SC_INPUT` 等 | shell 與 awk/python 兩邊一起改 |
| `__IC_STATE_KEYS`、`__IC_STATE_NUMERIC` | `__SC_STATE_KEYS`、`__SC_STATE_NUMERIC` | |
| `__IC_IN_CS`、`__IC_SIGNALED` | `__PLANNED_IN_CS`、`__PLANNED_SIGNALED` | 計畫流程 |
| `__IC_DELIMS` | `__WORD_DELIMS` | 計畫流程 |
| `__IC_LIB` | `__HELPERS_LIB` | statusline |
| `__ic_takeover`、`__ic_pause`、`__ic_wait_abort` | `__planned_takeover`、`__planned_pause`、`__planned_wait_abort` | 計畫流程 |
| statusline 的 `__ic_*` (例如 `__ic_phase`) | `__sc_*` | statusline |
| `HW_<state key>` (例如 `HW_phase`) | `FORCED_<state key>` | 強制流程看到的狀態 |
| `HW_STATE`、`HW_LOCK`、`HW_PROMPT`、`HW_DRAFT`、`HW_PROMPT_HOOK` | `STATE_FILE`、`LOCK`、`PROMPT_FILE`、`DRAFT_FILE`、`PROMPT_HOOK_FILE` | 強制流程的路徑。`LOCK` 跟計畫流程同名，因為是同一把鎖 |
| `HW_PLAN`、`HW_DRAFT_ROWS`、`HW_DRAFT_READABLE`、`HW_DRAFT_TEXT`、`HW_DRAFT_N` | `BOX_PLAN`、`BOX_DRAFT_ROWS`、`BOX_DRAFT_READABLE`、`BOX_DRAFT_TEXT`、`BOX_DRAFT_N` | `__box_plan` 的結果，input-field 與 round 也用，跟 `BOX_SAVED_PATH` 同一組 |
| 其餘 `HW_*` (例如 `HW_CMP`、`HW_had_prompt`、`HW_BEFORE_SUBMIT`) | `FORCED_*` | 強制流程 |
| `__HW_IN_CS`、`__HW_SIGNALED` | `__FORCED_IN_CS`、`__FORCED_SIGNALED` | 強制流程 |
| `hw_failed` (local) | `compact_failed` | 強制流程 |
| input-field 的 `__hw_box_cleared`、`__hw_box_rows`、`__hw_send_keys`、`__hw_rows_below`、`__hw_clear` | `__box_cleared`、`__box_rows`、`__box_send_keys`、`__box_rows_below`、`__box_clear` | 共用的輸入框函式 |
| `__hw_expired` | `__forced_phase_expired` | 避開 common-helpers 的 `__forced_expired` |
| 其餘 `__hw_*` (例如 `__hw_start`) | `__forced_*` | 強制流程 |
| `__HWAP_HELPER` (gate)、`HWAP_HELPER` (statusline) | `__HELPER_PATH` | |
| statusline 的 `__hwap`、`__hwap_out`、`__hwap_usage`、`__hwap_error`、`__hwap_unmanaged` | `__helper`、`__helper_out`、`__helper_usage`、`__helper_error`、`__helper_unmanaged` | statusline |
| session 紀錄欄位的 `wf`、`ns`、`ps`、`ep`、`kd`、`rwf` | `waiting_for`、`name_source`、`proc_start`、`entrypoint`、`kind`、`rwaiting_for` | round、CLI、statusline |
| transcript 路徑的 `tp` | `transcript` | `__session_transcript` 與 `__session_roll` 的結果 (round、CLI) |

不改的：

- 磁碟格式：狀態檔的 key (含 `box_wait_pid`、`box_wait_start`)、登記板、旗標、暫存檔名 (`ic-hardcopy.*`、`ic-paste.*` 等)
- `SMART_COMPACT_*`、`CSWAP_*` 設定、指令名
- `hwap-helper.sh` 的檔名、命令列介面與它的 `HWAP_*` 環境變數 (`HWAP_HINT_DIR`、`HWAP_CSWAP_CONFIG_DIR`、`HWAP_CSWAP_LIST_*` 是它的測試接口，`HWAP_JSON` 等是它傳給自己的 python 的值)
- 使用者看得到的輸出 (例如 statusline 的 `⚠ hwap error:hwap_helper_not_found`)
- `__session_dir` 的 `tp` (那是 translated path，不是 transcript)

## 去重複

每一項一個 commit：

1. **暫存目錄**：`common-helpers.sh` 的 `__tmp_dir` 印出 `${SC_TMP_BASE:-/tmp/claude-<uid>}`，15 處原本各自展開的地方都呼叫它
2. **讀 hook 輸入的欄位**：`smart-compact-common.sh` 的 `__hook_field`，用計畫流程的寫法 (非字串轉成 JSON)，沒有 jq 時用 `__json_parser` 選 python (確認是 3 版)。兩個流程的 `__field` 與調度的 `__event` 都換成它，調度改成 source `smart-compact-common.sh`，它的 `__py` 也換成 `__json_parser`
3. **phase 的逾時表**：`common-helpers.sh` 的 `__phase_ttl <planned|forced> <phase>`，`__phase_ttl_check` 與 `__forced_expired` 都查它
4. **block 與 additionalContext 輸出**：`smart-compact-common.sh` 的 `__emit_block <reason>`、`__emit_context <event> <text>`，取代計畫流程的 `__json_block`、`__inject` 與強制流程的兩個同名函式
5. **設 suppress**：`common-helpers.sh` 的 `__suppress_from_armed`，取代五處展開
6. **screen 的 msgwait 包裝**：`smart-compact-input-field.sh` 的 `__screen_msgwait0 <sty> <window> <command...>`，`__mux_inputbox_state` 與 `__mux_paste` 都用它
7. **結束碼包裝與 rc 檔 trap**：`smart-compact-common.sh` 的 `__rc_file_setup`，被呼叫時才覆寫 `exit` 與設 trap，兩個流程在載入函式庫之後呼叫
8. **刪除舊 skill 的 task**：合成一個 loop
9. **`hwap-helper.sh` 選 python**：`python` 只在是 3 版時才用，加一列測試
10. **單一流程的常數與文案** (E2 留下的)：只被計畫流程或強制流程用的 `SMART_COMPACT_*` 搬進那支 script 的開頭，測試讀它們的 helper 改 source 那支 script，文件的常數表改位置欄

lib 缺少時 `exit 1` (`fix(claude)`) 先寫測試：直接執行兩個流程 script，`smart-compact-common.sh` 不在或 `common-helpers.sh` 不在時 rc 都是 1，並印出訊息。

## 決策

- Ruling: 狀態變數、測試用的環境變數與傳給 awk/python 的值都用 `SC_` — 三者都是 smart compact 自己的東西，一條機械式的 `\bIC_` → `SC_` 取代不會漏，也不會撞名 (狀態 key 都是小寫，環境變數都是大寫) — 錯了的代價是之後再改一次名
- Ruling: 強制流程的 `HW_*` 依角色拆成三組 (`FORCED_*`、`BOX_*`、`*_FILE`) — `__box_plan` 的結果被 input-field 與 round 用，不是強制流程專用，而路徑變數跟計畫流程的 `LOCK` 是同一個檔 — 錯了的代價是名字比單純換前綴多一層判斷，review 要對照表
- Ruling: `hwap-helper.sh` 裡的 `HWAP_*` 不改 — 檔名與介面不改，`HWAP_HINT_DIR` 等是它的測試接口，前綴跟檔名一致 — 錯了的代價是 helper 裡還留著舊名字
- Ruling: 共用的欄位函式叫 `__hook_field`，不叫 `__field` — statusline 有自己的 `__field` (讀 statusline 的輸入)，而 `tests/common-helpers.sh` 的 `source` 列斷言 `smart-compact-common.sh` 沒有定義 `__field` — 錯了的代價是兩個流程約 40 處呼叫多幾個字
- Ruling: 調度改成 source `smart-compact-common.sh` — AC 要求調度共用同一份欄位函式，函式庫已經在調度一開始檢查過讀得到 — 錯了的代價是每個事件多 source 一次函式庫 (兩個流程本來就各 source 一次)
- Ruling: `__obs_now` 與 statusline 讀用量 hint 檔的 `${HWAP_HINT_DIR:-/tmp/claude-<uid>}` 不改用 `__tmp_dir` — hint 檔是 helper 的檔 (helper 在自己的程序裡算這個路徑)，測試接口也不同 (`HWAP_HINT_DIR` vs `SC_TMP_BASE`) — 錯了的代價是 `/tmp/claude-<uid>` 這個字面還出現在 hint 檔的兩處
- Ruling: statusline 讀 gate 的 hold 檔改用 `__tmp_dir`，函式庫不在時不讀 — statusline 的其他函式庫用法都先用 `declare -F` 確認，而 `tasks/statusline.yml` 一定部署 `common-helpers.sh` — 錯了的代價是手動弄壞的安裝看不到 gate 的等待時間
- Ruling: 逾時表的 key 是「流程 + phase」，不是只有 phase — 只看 phase 的話，`kind=planned` 卻停在 `stopping` 這種壞掉的 state 會開始逾時，行為就變了 — 錯了的代價沒有，表裡兩個流程的列各自列出
- Ruling: `__rc_file_setup` 在載入函式庫之後才呼叫 — 函式庫不能在 source 時設 trap (spec)，而載入失敗時直接 `exit 1` 不寫 rc 檔，調度用 `wait` 的值，一樣是 1 — 錯了的代價沒有，兩者結果相同
- Ruling: 只有「設 suppress 沿用 armed」抽成函式，清除 suppress 與用 helper 窗口設 suppress 的寫法不動 — AC 只列這一條，其他寫法各處的參數不同 — 錯了的代價是 `SC_suppress=0 ...` 這行還有幾處重複
- Ruling: 測試檔自己的函式名 (`hw_state`、`ic_state`、`hw_all` 等) 不改 — 那是測試本身的整理，spec 列為 Out of Scope，AC 只要求測試用的環境變數跟著改 — 錯了的代價是測試裡還看得到舊前綴
- Ruling: 單一流程的常數搬進 flow script，文件的常數表保留一張、改位置欄 — 使用者要找常數時還是看一張表，只是位置欄多了兩支 script — 錯了的代價是調整一個文案時要開那支 script
- Ruling: `smart-compact-common.sh` 載入的 `common-helpers.sh` 沒有 `__tmp_dir` 時印出訊息並 `return 1`，流程因此以 1 結束 (執行時加的) — role 最後才換 `common-helpers.sh`，從 base 升級的那幾秒裡新的 hook 會讀到舊檔，舊檔把狀態讀進 `IC_*`，新的 `__state_write` 寫 `SC_*`，會把整份狀態寫成空值；這跟「lib 缺少時 exit 1」是同一類情況 — 錯了的代價是之後每次改 `common-helpers.sh` 的介面都要記得換檢查的函式名
- Ruling: `__mux_type` 的 readreg 加 paste 也改用 `__screen_paste_reg` (執行時加的) — 跟 `__mux_paste` 是同一段指令，只差外面沒有 msgwait — 錯了的代價沒有
- Ruling: 舊的 statusline 在部署空檔讀到新的 `common-helpers.sh` 時只印第一行，不另外處理，只寫進文件 (執行時發現的) — 舊的 statusline 是 base 的程式，改不到，而空檔只有同一次 role 執行裡的幾秒，影響只有顯示 — 錯了的代價是升級那幾秒 statusline 少兩行

## Review Focus

- 機械式取代有沒有誤傷：`IC_`/`HW_` 出現在別的字裡、awk 或 python 字串裡的同名欄位要兩邊一起改，磁碟上的 key 與檔名不能改到
- 每個去重複的 commit 前後行為是否相同：`__hook_field` 的 jq/python 輸出在強制流程讀的欄位 (都是字串) 上與舊寫法相同；逾時表的列與舊的兩張表一一對應；rc 檔 trap 的時機
- 測試的改動只有名字、source 的檔案與 lib 那條的新測試
- 從 base 升級時正在跑的 session：磁碟格式不變，所以新舊版本讀寫同一份 state 與登記板
