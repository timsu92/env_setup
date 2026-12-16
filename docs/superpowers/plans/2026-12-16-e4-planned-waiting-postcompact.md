# E4：計畫流程的 waiting 檢查 PostCompact 程序 Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-16-smart-compact-cleanup-design.md` 〈行為修正〉的「計畫流程的 `waiting` 檢查 PostCompact 程序」

**Ticket:** #119

**Base:** `feat/115-smart-compact-cleanup` (8937a9d，已包含 E1 到 E3)

**Goal:** 計畫流程 `waiting` 記下的 PostCompact 程序已經不在 (被 SIGKILL，trap 來不及跑) 時，下一個事件把它當成逾時：回到 `standby` 並設 suppress，把這個 session 那一行從登記板拿掉。statusline 用同一條規則顯示成 `standby`。兩個流程的 `waiting` 走同一條規則。

## Acceptance criteria (逐字取自 #119)

- [ ] 計畫流程 `waiting` 的 PostCompact 程序不在時，下一個事件 (或 statusline) 把它當成逾時：`standby` + suppress，登記板上的那一行被拿掉 (沒有別人時連登記板一起刪)
- [ ] 程序還在時行為不變
- [ ] 強制流程既有的同一條規則不變，兩者走同一份逾時表
- [ ] hook 與 statusline 測試涵蓋；`docs/smart-compact.md` 更新

## 做法

1. **一條逾時規則** (`refactor`)：`common-helpers.sh` 的 `__forced_expired` 改成 `__phase_expired <planned|forced> <now> <phase> <phase_at> <pc_pid> <pc_start> [<box_wait_pid> [<box_wait_start>]]`，兩個流程與 statusline 都呼叫它，秒數仍查 `__phase_ttl`。`__phase_ttl_check` (計畫流程與 statusline) 改用它。這一步行為不變：`waiting` 的列仍只屬於強制流程
2. **計畫流程的 `waiting` 看 PostCompact 程序** (`fix`，先寫測試)：`waiting` 的列不分流程，`pc_pid` 是 0 或那個程序不在就算逾時。「不在」用 E1 的 `__box_wait_alive` 的判斷 (殭屍算不在，有記開始時間時比對開始時間)，這個函式改名成 `__pid_alive`，因為它不再只看等框的程序。計畫流程傳 `pc_start`，強制流程沒有記開始時間，傳 0
3. **逾時的 `waiting` 離開登記板** (`fix`，先寫測試)：計畫流程的 `__ttl_step` 把 `waiting` 改成 `standby` 之後，登記板上有這個 session 那一行時呼叫 `__round_leave` (帶當時登記板的 id，沒有別人、也沒有有效的切換權時連登記板一起刪)，再刪掉自己的名單檔。statusline 只顯示，不寫狀態也不碰登記板
4. **文件**：`docs/smart-compact.md` 的狀態欄位 `pc_pid`、故事 7 的逾時表與〈PostCompact 程序被殺掉〉一節、故事 9 與故事 13、14 的離開名單方式、檔案表的逾時規則

## 決策

- Ruling: 兩個流程的 `waiting` 共用一列：`pc_pid` 是 0 或程序不在就逾時 — spec 說「跟強制流程同一條規則」，AC 說兩者走同一份逾時表，而計畫流程每條進入 `waiting` 的路徑都在同一次寫入記下 `pc_pid`，0 只會是壞掉的狀態 — 錯了的代價是某條沒記 `pc_pid` 的路徑 (目前沒有) 進入 `waiting` 後在下一個事件就被當成逾時
- Ruling: 逾時表維持「`__phase_ttl` 管秒數，`__phase_expired` 管整張表」，不把程序的列塞進 `__phase_ttl` — `__phase_ttl` 的輸出是秒數，程序在不在不是秒數；兩個流程與 statusline 都只呼叫 `__phase_expired`，所以規則只有一份 — 錯了的代價是讀表的人要看兩個相鄰的函式
- Ruling: `__forced_expired` 直接改名成 `__phase_expired` 並多一個流程參數，不留舊名字的包裝 — 留包裝就又是兩個入口；`tests/common-helpers.sh` 直接呼叫它的那兩列只改呼叫的名字與參數，不改斷言 — 錯了的代價是部署空檔 (新 hook、舊 `common-helpers.sh`) 的幾秒裡強制流程的逾時檢查找不到函式而當成沒逾時，下一個事件就恢復
- Ruling: 殭屍算不在，兩個流程都是 — `__pid_alive` 已經這樣判斷 (E1)，共用一列就一起套用；強制流程的 `waiting` 原本用 `kill -0`，殭屍會被當成還在，PostCompact 已經結束卻永遠不逾時 — 錯了的代價沒有：殭屍已經結束，不會再做任何事。這是強制流程唯一的行為變化，加一列測試
- Ruling: 強制流程不開始記 `pc_start` — AC 要強制流程的規則不變，強制流程的 `waiting` 一直只看 pid；計畫流程已經記 `pc_start`，比對開始時間就照 `box_wait_start` 的做法 (0 表示不知道，只看 pid) — 錯了的代價是強制流程的 PostCompact 被殺、pid 剛好被別的程序重用時，`waiting` 晚一點才逾時 (跟現在一樣)
- Ruling: statusline 只顯示 `standby`，不寫狀態、不碰登記板，寫回與離開登記板在下一個 hook 事件 — spec 寫的是「statusline 的 phase 顯示用同一條規則」，statusline 從來不寫狀態檔 (`__phase_display` 在 subshell 裡)，而 statusline 每次重繪都拿機器鎖寫登記板會拖慢重繪 — 錯了的代價是 session 一直沒有事件時，登記板上那一行留到下一個事件
- Ruling: 只有 `waiting` 的逾時離開登記板，其他 phase 的逾時照舊不碰登記板 — `waiting` 是唯一有 gate 在登記板上等的 phase，那個 gate 被殺掉就沒人替它離開；其他 phase 沒有自己的 gate 在等，`compacting` 的標記本來就 900 秒後只看點名 — 錯了的代價沒有，其他 phase 的行為不變
- Ruling: 登記板上沒有這個 session 那一行時不呼叫 `__round_leave` — 強制切換開始的一輪在 `defer` 之後、`PreCompact` 之前登記板上可能一行都沒有，`__round_leave` 這時會把別人剛建立的登記板當成空的刪掉 — 錯了的代價是 PostCompact 被殺之前還沒登記自己 (`__round_mark` 拿不到鎖) 時，空的登記板留到別的 gate 清掉
- Ruling: 「有沒有那一行」在 `__round_leave` 之前不拿鎖讀 — 能拿掉這一行的只有這個 session 自己的 gate，而它已經被殺了；別的 session 只拿掉自己那一行，登記板換掉時 `__round_leave` 比對 id 不會刪新的 — 錯了的代價是極短的空檔裡多寫一次登記板
- Ruling: 逾時的 `waiting` 刪自己的名單檔，但不清全機共用的 `hwap-hold-until` — 名單檔是這個 session 自己的，被殺的 gate 沒刪；`hwap-hold-until` 是全機共用的，別的 session 的 gate 可能剛寫過，從另一個程序清掉會清到別人的 — 錯了的代價是被殺的 gate 剛寫的等待時間留到下一個 gate 清掉或時間過去
- Ruling: 強制流程的 `waiting` 逾時照舊不離開登記板 — AC 要強制流程的規則不變，它在登記板上是 `compacted`，這一輪本來就不等它 — 錯了的代價沒有，跟現在一樣
- Ruling: 計畫流程測試的 `set_state` 給沒寫 `pc_pid` 的 `waiting` 一個活著的程序 (`CLEAN_PID`)，`tests/common-helpers.sh` 的 `ttl-waiting-never` 也帶 `pc_pid=$$` (執行時加的) — 約十列舊測試用沒有 `pc_pid` 的 `waiting` 代表「正在等的 PostCompact」，現在這種狀態會逾時；真正的 `waiting` 一定記了 `pc_pid`，強制流程的同類測試也早就帶 `pc_pid=$$`。斷言都沒改 — 錯了的代價是某列其實想測沒有 `pc_pid` 的 `waiting` 時被預設值蓋過，所以明寫 `pc_pid` 的列不加
- Ruling: `waiting` 中 PostCompact 已經不在時使用者送出 prompt，suppress 的帳號與窗口改從 `armed_*` 複製，不再是接手時問 helper 得到的窗口 (執行時發現的) — 事件開頭的逾時檢查先把它變成 `standby`，跟其他 phase 的逾時一樣，prompt 照 `standby` 處理；`/smart-compact-skip` 在這時的回覆也變成 `standby` 的那一句 — 錯了的代價是 suppress 記的窗口可能是 `armed` 當時的 7d 而不是現在的 5h，直到帳號或那個窗口換了
- Ruling: 殭屍程序算成已經死了，強制流程的 `waiting` 遇到殭屍也算 PostCompact 不在 (使用者 2026-12-16 決定) — 殭屍已經結束，不會再做任何事 — 錯了的代價沒有
- Ruling: 逾時的離開只拿掉狀態仍是 `compacted` 的那一行，在機器鎖底下判斷 (`__round_leave` 的第三個參數，review 後加的) — 下一個事件是 `PreCompact` 時，entry 同時跑的強制流程可能先把這一行記成 `compacting`，拿掉它 (只剩它時連登記板) 會讓別人在它 compact 到一半時切帳號 — 錯了的代價是那一行剛好被記成別的狀態時留著，照那個狀態原本的規則過期
- Ruling: 逾時發生在 `PreCompact` 時，計畫流程把仍是 `compacted` 的那一行在機器鎖底下改成 `compacting` (`__round_turn`)，不拿掉、也不刪登記板 (第二輪 review 後加的) — 只拿 `compacted` 還不夠：計畫流程先跑而這一行是唯一一行時，它拿掉之後到強制流程記 `compacting` 之間，拿著切換權的 gate 能通過 `__round_refresh` 切帳號；改成 `compacting` 跟強制流程接著記的值一樣，兩種順序結果相同。沒有改成讓 entry 在兩個流程之前記號，因為流程各自執行 (測試固定順序的方式) 時就少了這個保證 — 錯了的代價是 compact 其實沒開始時這個 `compacting` 擋別人 900 秒，跟強制流程本來的記號一樣
- Ruling: `__round_leave` 在登記板不是 `<id>` 那一輪時什麼都不改，gate 的呼叫也一樣 (review 後加的) — 鎖外讀到的 id 可能已經被新一輪取代，舊的寫法先拿掉這一行才比對 id，會把新一輪裡這個 session 的標記拿掉；gate 帶的都是它自己那一輪的 id，新一輪的那一行不是它留下的 — 錯了的代價是 gate 離開時登記板剛好被換掉，它在新一輪的那一行 (如果有) 留著
- Ruling: statusline 讀到的原始 phase 是 `waiting` 而顯示成逾時時不讀名單檔，兩個流程都是 (review 後加的) — 名單檔是被殺的 gate 寫的，它等的東西已經結束，這也讓「只顯示 `standby`」那條裁決成立 — 錯了的代價沒有，那個 session 的 gate 已經不在
- Ruling: `smart-compact-common.sh` 檢查舊版 `common-helpers.sh` 改看這個版本需要的最新函式 `__pid_alive` (review 後加的) — 只看 `__tmp_dir` 擋不住 E3 的 `common-helpers.sh` 配 E4 的 hook — 錯了的代價是之後每次加函式都要記得換檢查的名字
- Ruling: `__box_wait_alive` 改名成 `__pid_alive` — 它現在也判斷 PostCompact 程序，舊名字讀起來像只跟等框有關；部署空檔裡新的 round 讀到舊的 `common-helpers.sh` 時，等框的 session 在幾秒內被當成不是在等使用者，跟上一條同類 — 錯了的代價是名字再改一次

## Review Focus

這五個輸入最可能出事，而做法裡的基本列 (程序不在、程序還在) 沒有涵蓋，各補一列測試：

1. **登記板上沒有自己那一行** (強制切換的一輪剛建立、還沒人登記)：逾時不能把它刪掉。測試列 `ttl-waiting-board-without-self`
2. **登記板上只剩自己，但別人拿著還有效的切換權**：拿掉自己那一行，登記板留著。測試列 `ttl-waiting-board-claim-kept`
3. **PID 被別的程序重用** (程序還活著，開始時間不同)：算不在。hook 與 statusline 各一列 `ttl-waiting-pid-reused`
4. **PostCompact 成了殭屍** (結束了但沒人回收)：算不在。計畫流程的 hook 與 statusline 各一列 `ttl-waiting-zombie`，強制流程一列 `ttl-forced-waiting-zombie`
5. **強制流程的 `waiting` 程序不在，而登記板上有它那一行**：照舊回到 `standby`，那一行維持 `compacted`。測試列 `ttl-forced-waiting-board-kept`
