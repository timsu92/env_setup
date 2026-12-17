# E8：pause 只由使用者解除 Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-16-smart-compact-cleanup-design.md` 〈行為修正〉的「pause 只由使用者解除」(使用者 2026-12-16 決定)，以及 user story 13

**Ticket:** #123

**Base:** `feat/115-smart-compact-cleanup` (f8ee51d，已包含 E1 到 E7)

**Goal:** pause 旗標與 `paused` 不再因帳號或窗口改變而清掉或當成沒有。換了帳號或窗口之後，帶 pause 旗標的 `standby`/`armed` 照樣不被 nudge、照樣被等，`paused` 維持。解除的方式只剩 resume、skip、使用者自己 compact (`paused` 的離開方式)、`SessionStart` 的 startup/resume/clear，以及強制切換的升級，這些的行為不變。

## Acceptance criteria (逐字取自 #123)

- [ ] 換了帳號或窗口之後，pause 旗標仍有效 (`standby`/`armed` 照樣不被 nudge、照樣被等)，`paused` 維持
- [ ] 上面列的解除方式各有測試，行為不變
- [ ] 原本測「換帳號或窗口就失效」的測試列改成新的預期
- [ ] `docs/smart-compact.md` 更新；spec D 的〈`paused`〉離開方式與 pause 旗標規則改寫，#92 留 comment

## 現況 (base 上會讓 pause 失效的地方)

- **旗標**：`pause_obs` 記下旗標對應的帳號與兩個窗口。計畫流程 `PostToolUse` 在 `standby` 算預算時跟目前的不同就清掉旗標，`__session_pause_flag` (nudge、點名、E7 的 `__round_waits_user` 都用它) 不同就當成沒有。`__phase_set standby` 與強制流程結束時替沒有 `pause_obs` 的旗標補記當下的帳號與窗口
- **`paused`**：主 agent 的 `PostToolUse` 與使用者的 prompt 拿目前的帳號與窗口跟 `cheap_obs` 比，不同就回到 `standby` (旗標用掉)。`/smart-compact-resume` 從這種 `paused` 照 `standby` 重算

## 做法

1. **測試先改成新的預期並確認失敗** (`test`)：
   - `tests/smart-compact-planned.sh`：`paused-account-changed-*`、`paused-window-reset-*` 改成維持 `paused`、旗標還在；`pause-flag-standby-account-changed`、`-window-reset`、`-obs-recorded-then-dropped`、`-later-changed-before-completion`、`-forced-changed-before-completion`、`-armed-forced-switch-dropped`、`-armed-window-reset-dropped` 改成進入 `armed` 而旗標還在 (改名把 `dropped` 換成 `kept`)；記錄 `pause_obs` 值的 `-obs` 列改成斷言狀態檔沒有 `pause_obs`；`resume-cmd-paused-obs-changed` 改成照 `paused` 進入 `stopped`，`resume-cmd-text-paused-obs-changed-stays` 改成帶文字不生效 (維持 `paused`、旗標不清)
   - `tests/smart-compact-round.sh`：`nudge-pause-flag-other-account`、`-old-window`、`-armed-other-account` 改成不送；`nudge-pause-flag-stale-holds` 改成不擋別人 (改名 `nudge-pause-flag-old-account-does-not-hold`)
   - `tests/common-helpers.sh`：state 欄位清單、預設值與讀寫來回的列拿掉 `pause_obs`，另加一列確認舊檔的 `pause_obs` 行讀了不出錯、寫回時消失
   - resume 撞時間的兩列 (`resume-cmd-text-standby-raced`、`resume-cmd-standby-raced`) 原本靠 `paused` 的 `__obs_same` 裡的 awk 插入狀態變化，那個呼叫會跟著拿掉，所以改從讀完之後的 `flock` 插入。斷言不改
2. **拿掉讓 pause 失效的程式** (`fix`)：
   - `pause_obs` 欄位整個拿掉 (`__SC_STATE_KEYS`、`__state_read` 的預設值、`__phase_set`、強制流程的 `__forced_write`/`__forced_start`/`__forced_undo`、計畫流程的 pause/resume/`SessionStart`/`PostToolUse`)
   - `__session_pause_flag` 只看 `pause=1`
   - `paused` 不再因帳號或窗口改變回到 `standby`：拿掉 `__on_prompt`、`__on_post_tool_use` 的比對，`/smart-compact-resume` 從 `paused` 一律進入 `stopped`
3. **補 Review Focus 的測試** (先寫、確認會失敗的才算新行為，其餘是守住行為的列)
4. **文件**：`docs/smart-compact.md` 的欄位表、故事 4 的 resume、故事 11 的 nudge 條件、故事 15 的窗口 reset 特例、故事 20 (phase 變化、第 2、7、9 點、〈pause 旗標什麼時候不見〉、〈帶著旗標的 `standby` 與 `armed`〉、最後一段的便宜比對)。spec D (`docs/superpowers/specs/2026-12-12-smart-compact-user-control-design.md`) 被推翻的段落直接改寫成現況並註明 spec E 推翻

解除方式的既有測試 (除了 skip 之外行為不變，不改斷言)：resume `resume-cmd-paused`、`resume-cmd-armed-*`；skip `skip-cmd-paused`；使用者自己 compact `paused` 的 `PreCompact` 列 (`tests/smart-compact-planned.sh` 2248 行附近)；`SessionStart` `ss-pause-*`；強制切換的升級 `up-paused-*`、`up-<armed|stopped>-pause-flag-kept` (`tests/smart-compact-forced.sh`)。

## 決策

- Ruling: `pause_obs` 整個拿掉，不留一個沒人讀的欄位 — 它唯一的用途就是判斷旗標過時；舊狀態檔的 `pause_obs` 行 `__state_read` 讀到不認得的鍵本來就跳過，下一次寫入就消失；部署空檔裡舊版 hook 讀到沒有 `pause_obs` 的旗標時，`__obs_same` 遇到空值回 0，也是當成有效，跟新規則一致 — 錯了的代價是 `tests/common-helpers.sh` 列舉欄位的斷言要跟著改 (只拿掉這個欄位，其他不動)，以及要是之後又想要「旗標屬於哪個窗口」得重新加回來
- Ruling: 沒有新增 `common-helpers.sh` 的函式或欄位，`smart-compact-common.sh` 檢查舊版 lib 的那行不改 — 只拿掉欄位；新 hook 配舊 lib 時，舊的 `__phase_set` 照樣寫 `pause_obs`，新程式不讀它，沒有影響 — 錯了的代價是部署空檔內狀態檔多一行沒人讀的 `pause_obs`
- Ruling: 強制切換的升級維持現狀：從 `paused` 升級時旗標用掉，從 `standby`/`armed`/`stopped` 升級時旗標留著，而且現在切完帳號也不丟 — AC 第 2 條要求解除方式的行為不變；spec D 故事 20 第 6 點的「強制切換的升級」本來就只是 `paused` 的離開方式，user story 13 列的解除方式也只有使用者的動作 — 錯了的代價是 `armed` 時下了 pause、之後強制切換換了帳號，新帳號的下一次計畫切換仍然停在 compact 之前，使用者要 resume 一次
- Ruling (task review 後由 controller 裁決，取代原本的「skip 維持現狀」)：skip 在任何 phase 都清掉 pause 旗標，不只在 `paused` 時 — spec 的 user story 13 與〈行為修正〉都把 skip 列為解除方式，沒有限定 phase；在 `standby`/`armed` 下 skip 而旗標留著的話，會讓下一個窗口的計畫切換停下，違反 user story 10 的「這個窗口別管它」 — 錯了的代價是使用者想要「這個窗口不切，下一個窗口還是先停下」時，要在下一個窗口再下一次 pause。測試列 `skip-cmd-pause-flag-*`
- Ruling: `/smart-compact-resume` 從帳號或窗口換過的 `paused` 一律進入 `stopped`，不再照 `standby` 重算 — `paused` 不再因帳號或窗口而失效，就是一般的 `paused`；`stopped` 的 `idle_prompt` 本來就用當下的 helper 重算預算，有空間就送「繼續」，沒有才 `/compact` — 錯了的代價是 resume 之後多等一次 `idle_prompt`，而 `armed_*` 與 `cheap_obs` 還是舊帳號的 (只在這之後被接手時拿來寫 suppress，比對不到現在的帳號，不會誤擋)
- Ruling: resume 撞時間的測試改從 `flock` 插入 — 原本的插入點 (`paused` 的 `__obs_same`) 隨行為一起拿掉，而撞時間的窗口 (讀完到拿鎖之間) 還在；`flock` 只在 `__lock` 呼叫，從計畫流程的第二次 `flock` (第一次是 `__ttl_step`) 插入正好落在這個窗口；不帶文字那列斷言 helper 沒被呼叫，所以插入落錯地方 (讀之前) 會失敗 — 錯了的代價是 `__ttl_step` 之外的地方先拿鎖時插入點會偏，測試失敗而不是假過

## Review Focus

這五個輸入最可能出事，各補一列測試：

1. **帳號換了之後的 nudge**：旗標是新格式 (沒有 `pause_obs`)，之後 `~/.claude.json` 換成另一個帳號、hint 也是新帳號的，`standby` 帶旗標的閒置 session 不被送 `/compact`，一輪照樣等它。測試列 `nudge-pause-flag-account-switched` (`tests/smart-compact-round.sh`)
2. **窗口 reset 的特例 (E7) 遇到帶舊 `pause_obs` 的旗標**：reset 讓窗口換了，舊程式會把旗標當成沒有、把這個 `armed` 的忙碌 session 算成在工作而繼續等；現在它算等使用者，這一輪結束、不切帳號。測試列 `reset-dissolve-pause-flag-old-window`
3. **舊狀態檔**：`pause=1` 加上另一個帳號的 `pause_obs`，task 完成照常進入 `armed`、旗標還在、`pause_obs` 行在寫回後消失；`Stop` 帶標記之後進入 `paused`。測試列 `pause-flag-old-state-file` (`tests/smart-compact-planned.sh`) 與 `state-read-old-pause-obs` (`tests/common-helpers.sh`)
4. **強制切換升級時旗標的去向**：`armed` 帶旗標被強制流程接手、切了帳號回到 `standby` 之後，旗標還在，下一次進入 `armed` 再停下時進入 `paused` 而不是 `stopped`。測試列 `pause-flag-armed-forced-switch-pauses`
5. **suppress 與 pause 同時存在**：`standby` 帶旗標也帶接手留下的 suppress (帳號 A)，換到帳號 B 之後的 task 完成：suppress 因為帳號不同而清掉，旗標留著，照常進入 `armed`。測試列 `pause-flag-suppress-account-changed`
