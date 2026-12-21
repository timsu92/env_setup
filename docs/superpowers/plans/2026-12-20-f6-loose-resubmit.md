# F6：被擋下的 prompt 送回改成寬鬆比對，slash command 帶圖貼路徑還原

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** compact 完送回被擋下的 prompt 時，讀一次框跟 hook 拿到的原文做寬鬆比對，程式自己放回時照原文的貼上與圖片放回，拿掉把原文排版成畫面樣子的逐行比對。

**Architecture:** 比對與放回是 `smart-compact-input-field.sh` 新的一節〈被擋下的 prompt〉裡的兩個函式：`__prompt_same` (awk，框的列對原文) 與 `__prompt_put` (照原文分段送鍵)。強制流程的 `__forced_after` 把 prompt 的分支抽成 `__forced_after_prompt`，草稿的分支 (F3 的範圍) 不動。圖片路徑跟 `smart-compact-prompt` 一起存在 `smart-compact-prompt-images`。

**Tech Stack:** bash、awk (`LC_ALL=C`)、jq、Docker (hook 全套、e2e)

**Spec:** docs/superpowers/specs/2026-12-19-smart-compact-send-draft-design.md (〈被擋下的 prompt 送回〉、〈拿掉的東西〉的逐行比對、Testing Decisions)
**Ticket:** #136
**Base:** b04ffab

## Acceptance criteria

- [ ] 測試列：多行、軟換行、`[Pasted text]`、圖片、Truncated text、框太高只看得到一部分、使用者改過 (不送)、placeholder 被硬切
- [ ] e2e 情境：被擋下的 slash command 帶圖，放回後送出時 request 帶 image block。實測路徑插在文字中間時圖片的位置，結果寫進 plan
- [ ] 舊的逐行比對程式與測試列拿掉，Docker hook 全套與 e2e 通過
- [ ] `docs/smart-compact.md`〈由使用者的 prompt 觸發時…〉與相關段落改寫

## Global Constraints

- 只在 Docker 跑測試：hook 全套 `WT=136 intw.sh`，e2e 用 fake API 與 fake cswap、`--network none`
- F3 (#133) 同時改寫暫存位被占用時的流程、清框再打回與超出框高度的掃描：`__box_plan`、`__box_unwrap`、`__mux_put`、`__forced_box_compare`、`__forced_after_draft` 與草稿的測試列不動
- 程式碼註解只寫現在的限制

## 實測：圖片路徑貼在文字中間 (2026-12-21 重測，Claude Code 2.1.353，e2e 的 `probe-image-path`、`probe-image-path2`、`probe-two-images`、`probe-long-line`；2026-12-20 先在 2.1.346 與 2.1.351 量過，結論相同，只有 2.1.346 沒有 `attachments`)

| 打法 | 框 | hook 的 `prompt` | model 收到 |
|---|---|---|---|
| `look at ` + 貼路徑 + ` please` | `look at [Image #1] please` | `look at [Image #1] please`，`attachments` 一筆 | text、image、`[Image: source: …]` |
| `/echo look at ` + 貼路徑 + ` please` | `/echo look at [Image #2] please` | 同框 | command 展開的 text、image、`Echo this: look at [Image #1] please` |
| 開頭貼路徑 + ` after the image` | `[Image #3] after the image` | 同框 | text 加 image |
| `/echo glued:` + 貼路徑 + `tail` | `/echo glued:[Image #4] tail` | 同框 | 有 image |
| 貼 `attachments[].file_path` (tool-results 底下的路徑) | `/echo hook path [Image #5] end` | 同框 | 有 image |
| 連貼兩次 | `/echo [Image #6] [Image #7] two` | `attachments` 兩筆 (同一個路徑) | 兩張 |

- **位置**：`[Image #N]` 出現在貼上的位置，前後不加也不吃空白。編號是新的
- **`attachments`**：2.1.353 有 (2.1.346 沒有)。`/tmp/claude-<uid>/<proj>/<session>/images/<N>.png` (smart compact 的 `$SDIR/images/`) 也還在，N 是 `[Image #N]` 的編號，只留作退路
- **兩張圖**：先貼圖 A、游標移到開頭再貼圖 B，框與 prompt 是 `[Image #2] startmid [Image #1]`。`attachments` 是 A、B (編號的順序，不是文字的順序)；`images/1.png` 是 A、`images/2.png` 是 B
- **打字也會變成貼上**：一次 `send-keys -l` 送 801 字就變成 `[Pasted text #N]`，slash command 因此整段被包進 `<pasted_content>`、不再是指令。分成每次 400 字以下的多次 `send-keys -l` 就照打字收
- **換行**：`M-Enter` 在 slash command 裡一樣是真換行 (`/echo one\ntwo\nthree`)
- **tmux 的解析** (tmux 3.4)：`send-keys -l "- item"` 失敗 (invalid flag)，加 `--` 才行；`send-keys -l "abc;"` 打出 `abc` (結尾的 `;` 是指令分隔)，`send-keys -H 3b` 打出 `;`
- **tmux role 的 tmux.conf** (`extended-keys on`、`extkeys`、`allow-passthrough on`)：`tmuxconf-*` 的四個 blocked 情境在它底下通過

## 決策

- Ruling: 框的列與列之間只有換行 (沒有空白) 時，對原文的「一段空白或沒有」，列裡看得到的空白要對原文的一段空白，原文的連續空白、tab、換行都當一個空白 — spec「換行與空白都當成空白」，而中文軟換行在原文裡沒有空白、英文軟換行吃掉一個空白，列中間的空白則是確定的文字 — 錯了的代價：使用者只增減列中間的連續空白，或在兩個字中間插入換行 (字中間按 M-Enter) 時看不出來 (會送)
- Ruling: placeholder 前後的空白不比 (框與原文兩邊都去掉) — `[P]after` 與 `[P] after` 在 hook 拿到的原文裡一樣 (spike Q4)，圖片前後的空白也沒有可靠的規則 — 錯了的代價：使用者只在 placeholder 旁邊加減空白時會送
- Ruling: placeholder 用「拿掉框裡所有空白與列界之後」的寫法認，等於同時試過加空白接與直接接 — 比逐一列舉每個列界的兩種接法簡單，而且涵蓋 spec 的兩種接法 — 錯了的代價：使用者打出像 `[Image#1]` 這種沒空白的字時也當成 placeholder
- Ruling: `[Pasted text …]` 對原文的一段 `<pasted_content>`，`[Image #N]` 對原文裡的 `[Image #M]` (編號不比)，`[...Truncated text …]` 與 `[✦ Team setup guide #N]` 對原文的任意一段 (可以是空的) — Truncated 藏掉的是任意一段原文 (spike Q5)，Team setup guide 的來源沒有實測過，當成任意一段才不會讓帶著它的 prompt 永遠送不出去 — 錯了的代價：Team setup guide 藏掉的內容被改過，或緊鄰它的文字被刪掉時會送
- Ruling (第 1 輪改寫)：框太高 (`↑`/`↓ N more`) 時看得到的那段要在原文裡依序找到；`↑` 是 0 時從原文開頭比起，`↓` 是 0 時比到原文結尾；`↑` 大於 0 而且這次流程移開過草稿 (`FORCED_draft_mode` 非空) 時不送 (`tall`)；看得到的列頭或列尾剛好是半個 placeholder 時比不中 — 兩端都不錨定時，接在 prompt 前面的草稿藏在 `↑` 裡會被一起送出，刪掉很高 prompt 的最後幾列也照送 (review I1)；spec 只說「依序找到」，錨定不違反它 — 錯了的代價：沒有移開草稿、而使用者在 compact 期間自己打在框裡的字藏在 `↑` 裡時仍會送
- Ruling: 比對用「每一段在上一段之後最左邊的位置」找 (glob 的貪婪找法)，不回頭試別的位置 — 每個「空白或沒有」後面一定接確定的字，吃不吃空白是確定的，而只有 `*` 的 glob 用最左邊的找法本來就完整 (review M6) — 錯了的代價：無
- Ruling: 比對前照舊讀到連續兩次一樣才比，不另外存放回當下的快照，也不再有 `unreadable` 與等框讀得完整的背景程序 — spec「讀一次當下的框」，寬鬆比對沒有讀不完整的情況 — 錯了的代價：無
- Ruling: 程式自己放回時，原文分成文字、貼上、圖片三種段落依序送：文字用 `send-keys -l` 每次最多 200 個字元 (以 UTF-8 字元切，不切半個字)、換行用 `M-Enter`；貼上用 bracketed paste，內文有換行時後面補一個 `\n` (spike Q4)；圖片用 bracketed paste 貼絕對路徑，貼完等框裡的 `[Image #` 變多 (最多 2 秒) 再送下一段 — 實測打字超過約 800 字會被當成貼上，而貼上的 placeholder 與圖片是非同步出現的 — 錯了的代價：每 200 字多一次 tmux 呼叫
- Ruling (第 2 輪改寫)：`[Image #N]` 先用 `attachments` (一張圖一筆時，照編號由小到大對應，因為實測 `attachments` 是編號的順序、不是文字的順序)，那個檔不在時退回 `$SDIR/images/<N>.*` (以編號對應)；兩種都找不到時那張圖打 `[圖片遺失 #N]`，不按 Enter，留 note 與一份原文 — 2.1.353 有 `attachments` (2026-12-21 重測)，`images/<N>` 不是公開介面，只當退路；照字打回 `[Image #N]` 會看起來像真的 placeholder (review M1、M2) — 錯了的代價：`attachments` 的順序規則改掉時，有 `images/<N>` 也不會用到它
- Ruling: 圖片路徑存在 `$SDIR/smart-compact-prompt-images` (一行一個 `file_path`)，跟 `smart-compact-prompt` 同時寫、同時刪 — 不改 `smart-compact-prompt` 的格式，既有讀它的程式與測試不用動 — 錯了的代價：多一個檔
- Ruling (第 1 輪改寫)：原文的 `<pasted_content>` 與 `[Image #N]` 由 `__prompt_plan` 解析，`__pasted_split` 拿掉 (`__type_back` 改用 `__prompt_put` 之後沒有人用)，它的表格列改成驗 `__prompt_plan`；`__pasted_find`、`__pasted_expect` 留著給 `__mux_put` (F3 的範圍) — 錯了的代價：無
- Ruling (第 1 輪改寫)：`/smart-compact-pause` 等指令後面多打的字 (`__type_back`) 也用 `__prompt_put` 放回，圖片照路徑還原，貼上照貼上 — 這是被擋下的 slash command，在 spec Problem Statement 與故事 16 的範圍內 (review I3)；原本只打回字，框裡出現一段看起來像 placeholder、其實沒有圖的 `[Image #N]` — 錯了的代價：指令後面的大段貼上放回成 placeholder，不再展開成字
- Ruling: e2e 的被擋下 prompt 情境改用 2.1.351 跑圖片那幾個 (`--cc-version 2.1.351`)，預設版本不動 — 預設版本是其他 ticket 共用的 — 錯了的代價：圖片情境在預設版本上走 `images/<N>` 的後備路徑

- Ruling (第 1 輪新增)：Claude Code 沒有放回 (slash command，或 restore 時暫存沒回來) 而這次沒有送出時，用 `__draft_save` 存一份原文 (有圖時接 `# images:` 與路徑)，note 寫出路徑；涵蓋 `differs`、`queued`、`dialog`/`unsure`/`tall`、放回前框被填、放回失敗、圖檔不見、hook 等不到結束 — `smart-compact-prompt` 回 idle 就刪，框裡又沒有它時原文會整則消失 (review I2)，照 `__forced_saved_keep` 的既有做法 — 錯了的代價：多留一個 0600 的檔
- Ruling (第 1 輪新增)：每打一段文字就等框裡出現它 (最多 1 秒) 再打下一段 — 很長的文字連續送幾十段時 pty 可能把幾段併成一次讀，超過約 800 字就變成貼上 (review M4)；第 1 輪的全套 e2e 在負載下就看到測試自己連打三段 400 字被當成貼上，固定停 0.02 秒不夠可靠 — 錯了的代價：每 200 字多一次截圖；只有空白的一段會等滿 1 秒
- Ruling (第 1 輪，不修)：打字放回時原文的 tab 會變成 Tab 鍵，框裡少那個字，比對結果是不同而不送 (review M5) — 方向安全，寫進文件的限制 — 錯了的代價：帶 tab 的 slash command 不自動送

- Ruling (第 2 輪新增)：`__mux_type` 對以 `-` 開頭的一段加 `--`、結尾的 `;` 用 `send-keys -H 3b` 送 (第 3 輪起每次最多 16 個) — tmux 3.4 實測兩者分別會失敗與少字 (re-review N1)；只在需要時加 `--`，其餘送法與 log 不變 — 錯了的代價：無
- Ruling (第 2 輪新增)：外部 compact 時 nudge 留下的草稿檔存在 (就算過期不比對) 就當成可能移開過草稿，上面藏著列時不送 — re-review N4 (a)，方向安全 — 錯了的代價：那種罕見情況的很高 prompt 不自動送 (有留原文)
- Ruling (第 2 輪，不修)：程式自己放回空框後的第二次比對仍套 `tall`，有移開過草稿又很高的 slash command 不會自動送 (re-review N4 (b)) — 方向安全，有留原文 — 錯了的代價：那種情況使用者要自己按 Enter
- Ruling (第 2 輪，不修)：備份檔 `smart-compact-draft-saved.*` 不自動刪 (re-review N6)，與草稿備份一致

- Ruling (第 3 輪新增)：Claude Code 應該已經放回 (不是 slash command、暫存也回來了) 而框是空的時，只留 note、不存原文，也不放回 — 框是空的表示使用者把放回的 prompt 清掉了，多半是想取消 (spec〈被擋下的 prompt 送回〉的「框是空的：不送」)；原文 Claude Code 放回過一次，使用者看過而選擇清掉，不屬於「放回失敗而遺失」— 錯了的代價：使用者其實是誤清時，要從自己的記憶重打 (re-review N5 第二點)
- Ruling (第 3 輪新增)：放回時的備份 (`__prompt_copy`) 在把原文讀回成文字失敗 (`__prompt_plan` 沒有輸出) 時改存 hook 拿到的原樣 — 備份是放回失敗時的最後一份，不能也經過同一個可能失敗的步驟 (re-review R3) — 錯了的代價：那種情況的備份帶著 `<pasted_content>` 標籤
- Ruling (第 3 輪新增)：等一段文字出現時只拿掉 ASCII 空格再比 (跟 `__mux_box_text` 一致)，結尾的 `;` 每次最多 16 個 — 全形空白不是 ASCII 空格，拿掉它會讓每段白等 1 秒 (re-review R1)；64 鍵以上的 send-keys 在 2.1.346 被忽略過，分批就不用量 (re-review R4) — 錯了的代價：無
- Ruling (第 3 輪，不修)：pane 很窄、看得到的字比一段短，或 slash command 在游標後面顯示 argument-hint 時，每段會等滿 1 秒 (re-review R2) — 只影響速度，下一段晚打而已，結果仍正確 — 錯了的代價：很長的 slash command 在窄 pane 放回時每 200 字多等 1 秒

## Review Focus

| 情況 | 測試列 |
|---|---|
| 框裡被擋下的 prompt 前面接著暫存草稿 (Claude Code 放回時接在既有文字後面) | `smart-compact-draft.sh`：`pc-prompt-after-stash-differs` |
| 使用者在列中間刪掉一個空白 (`fix thebug`) | `smart-compact-draft.sh`：`pc-prompt-space-removed-differs` |
| 原文有 `[Image #1]` 但框裡圖片不見了 (使用者刪掉 placeholder) | `smart-compact-draft.sh`：`pc-prompt-image-removed-differs` |
| 放回時圖片檔不存在 | `smart-compact-draft.sh`：`pc-slash-image-missing` (字放回、不按 Enter、note) |
| 兩段貼上比框裡的 placeholder 多一段 | `smart-compact-draft.sh`：`pc-prompt-pasted-count-differs` |

---

### Task 1：寬鬆比對取代逐行比對

**Files:**
- Modify: `ansible/roles/claude_code/files/smart-compact-input-field.sh` (新增〈被擋下的 prompt〉一節)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh` (`__forced_after` 的 prompt 分支、拿掉 `__box_render` 與 `__forced_expand`)
- Test: `tests/smart-compact-draft.sh`、`tests/smart-compact-draft-restore.sh`、`tests/box-render.sh` (拿掉 `__box_render` 的列)

**Interfaces:**
- Produces: `__prompt_same <prompt> <more 0|1> < rows`：rc 0 一樣、1 不一樣。rows 是 `__mux_box_read` 去掉第一行的列
- Produces: `__forced_prompt_compare <backend words...>`：照 `__forced_box_compare` 的讀法讀到穩定，`FORCED_CMP` 是 `same`、`differs`、`empty`、`dialog`、`queued` 或 `unsure`
- Produces: `__forced_after_prompt <how> <restored> <backend words...>`

- [ ] **Step 1: 在 `smart-compact-draft.sh` 寫失敗的 `pc-prompt-*` 列** — 經過 hook 全套 (PostCompact 加上框的 model，spec 要求不測內部函式)，列：`plain`、`multiline` (原文 `a\nb`，框兩列)、`soft-wrap-en` (列界吃掉空白)、`soft-wrap-cjk` (列界沒有空白)、`inner-space-required` (框 `fixthe bug` 對 `fix the bug` 不同)、`collapsed-spaces` (原文雙空白、框單空白一樣)、`pasted` (`before [Pasted text #3 +4 lines] after` 對包起來的原文)、`pasted-glued` (`[P]after`)、`pasted-count-differs`、`image` (`look at [Image #5] please` 對 `look at [Image #1] please`)、`image-removed-differs`、`truncated` (Truncated 對中間任意一段)、`team-guide`、`hard-cut-image` (`[I` / `mage #1]`)、`wrapped-pasted` (`[Pasted text #1` / `+11 lines]`)、`partial-view` (more=1，看得到中間幾列)、`partial-view-edited-differs`、`edited-differs`、`after-stash-differs` (框是 `stash` / `prompt` 兩列)
- [ ] **Step 2: Docker 跑，確認失敗** (舊的逐行比對下寬鬆的列不送)
- [ ] **Step 3: 實作 `__prompt_same`** (awk：框側建 token 序列、原文側正規化成字串，`\002` 代表一段貼上、`\003` 代表一張圖，再照 glob 的找法比)
- [ ] **Step 4: 改 `smart-compact-draft.sh` 的 `pc-prompt-*` 列成新規則的期待值** (例如 `pc-prompt-space-differs` 改成一樣而送，`pc-prompt-pasted-expands` 改成不再貼一次、直接送，`pc-prompt-pasted-mismatch-*` 改成不同而不送、沒有背景程序)，加上 Review Focus 的列
- [ ] **Step 5: 實作 `__forced_prompt_compare`、`__forced_after_prompt`，拿掉 `__box_render`、`__forced_expand` 與 `box-render.sh` 裡 `__box_render` 的列**；e2e 的 `s_blocked_cjk` 拿掉 `__box_render` 的比對
- [ ] **Step 6: Docker 跑 hook 全套，全過**
- [ ] **Step 7: Commit** `feat(claude): compare a blocked prompt with the box loosely (#136)`

### Task 2：程式放回時照原文的貼上與圖片放回

**Files:**
- Modify: `ansible/roles/claude_code/files/smart-compact-input-field.sh` (`__prompt_put`)
- Modify: `ansible/roles/claude_code/files/hooks/smart-compact-forced.sh` (存、讀、刪 `smart-compact-prompt-images`)
- Modify: `tests/lib/cc-box.sh` (`M-Enter` 開新列；bracketed paste 的內容是 `$CC/images` 列出的路徑時變成 `[Image #k]`)
- Test: `tests/smart-compact-draft.sh`、`tests/smart-compact-forced.sh`

**Interfaces:**
- Consumes: `__prompt_same`、`__forced_prompt_compare`
- Produces: `__prompt_put <backend words...> <prompt> <images file> <session dir>`：rc 0 放好、1 送鍵失敗、2 有圖片只能照字放回

- [ ] **Step 1: 失敗測試**：`pc-slash-multiline-typed` (換行是 `M-Enter`，沒有貼上)、`pc-slash-long-chunked` (900 字分成 5 次 `send-keys -l`)、`pc-slash-image-attachments` (`/echo look at [Image #2] please` 加 images 檔：送 `/echo look at `、貼路徑、送 ` please`、Enter)、`pc-slash-image-fallback-dir` (沒有 images 檔，用 `$SDIR/images/2.png`)、`pc-slash-image-missing`、`pc-restore-pasted-as-paste` (暫存被蓋掉、原文有貼上：貼上照貼上，出現 placeholder 後比對送出)、`prompt-block-images-kept` (UserPromptSubmit 帶 `attachments` 時存下路徑，回 idle 時刪掉)
- [ ] **Step 2: Docker 跑，確認失敗**
- [ ] **Step 3: 實作**
- [ ] **Step 4: Docker 跑 hook 全套，全過**
- [ ] **Step 5: Commit** `feat(claude): put a blocked prompt back with its pastes and images (#136)`

### Task 3：e2e 與文件

**Files:**
- Modify: `tests/roles/claude_code/smart-compact-e2e/scenarios.sh`
- Modify: `docs/smart-compact.md`

- [ ] **Step 1: e2e 情境**：`blocked-slash-image` (被擋下的 `/echo look at [Image #1] please`，compact 後 request 帶 image block、`Echo this: look at [Image #…] please`)、`blocked-image` (一般 prompt 帶圖，Claude Code 放回、寬鬆比對送出、帶 image)、`blocked-slash-long` (900 字的 slash command 放回後仍是指令)；`blocked-paste` 改成期待原文的 `<pasted_content>` (不再展開)；probe 情境留著
- [ ] **Step 2: e2e 跑 (預設版本與 2.1.351)，全過**
- [ ] **Step 3: 改寫 `docs/smart-compact.md`**〈由使用者的 prompt 觸發時…〉、輸入框一節的 placeholder 說明、常數表與檔案表裡相關的列
- [ ] **Step 4: Commit** `docs(claude): the loose comparison of a blocked prompt (#136)`
