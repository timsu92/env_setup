# E2：smart compact 依呼叫者拆檔，comment 搬進文件 Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-16-smart-compact-cleanup-design.md` 〈結構整理〉的檔案表、分類規則與 comment 規則

**Ticket:** #117

**Base:** `feat/115-smart-compact-cleanup` (20ad420)

**Goal:** 把 `common-helpers.sh` 依「誰會呼叫」拆成八個檔，行為完全不變，同時照新的 comment 規則清理 role 裡的 comment，敘述搬進 `docs/smart-compact.md`。

## Acceptance criteria (逐字取自 #117)

- [ ] 八個檔的內容符合 spec 的分類 (含間接呼叫)，只被 CLI 用的函式搬進 CLI；round → gate → input-field → common 的相依只有一個方向
- [ ] statusline 只 source `common-helpers.sh`，只安裝 statusline 時照樣能用 (Docker 驗證)
- [ ] 定義 helper 路徑的檔案跟 `hwap-helper.sh` 同一層；新檔由 smart compact 的 task 部署，CLI 與 hook 的可讀性檢查涵蓋新檔
- [ ] flow 腳本與 CLI 被 source 時不執行頂層程式
- [ ] role 裡沒有 `#<數字>` 的 issue 參照、日期、舊 hook 名稱 (`ideal-compact`、`hwap` 作為流程名) 的來歷說明；搬出去的說明在 `docs/smart-compact.md` 找得到
- [ ] 全套測試通過，只改 source 路徑，不改斷言；role 在 Docker 跑兩次第二次 `changed=0`；ansible-lint 沒有新的 failure
- [ ] `docs/smart-compact.md` 加上新的檔案結構說明

## 做法

1. **分類**：用呼叫圖 (scratchpad 的 `cg.py`) 算出 `common-helpers.sh` 每個函式與常數的呼叫者 (含間接呼叫)。statusline 讀得到的留在 `common-helpers.sh`，只有計畫流程、強制流程或 CLI 用的搬進那支 script，兩個以上用的依職責分進 `smart-compact-common.sh`、`-input-field`、`-round`、`-gate`
2. **搬檔 (commit 1)**：用 script 照分類切出各檔，內容只搬不改。`smart-compact-common.sh` 依序 source 其他三個檔與 `common-helpers.sh`。flow 腳本把讀 stdin 的那幾行移到所有函式定義之後，前面加上「被 source 時 `return 0`」，CLI 在分派指令之前加同樣的保護。entry hook 與 CLI 的可讀性檢查涵蓋五個函式庫檔。測試只改 source 的檔案與複製的檔案
3. **清 comment (commit 2)**：逐檔刪掉日期、issue 編號、舊 hook 名稱與來歷，整體運作與維護者注意事項先查 `docs/smart-compact.md` 有沒有寫，沒有才補進去，再從 role 刪掉。也套用到 `tasks/smart-compact.yml`、`tasks/statusline.yml`
4. **部署與文件 (commit 3)**：`tasks/smart-compact.yml` 部署四個新檔到 `~/.claude/`，e2e 的安裝步驟跟著改，`docs/smart-compact.md` 的〈程式與檔案〉改成八個檔的結構

## 決策

- Ruling: 新的函式庫檔全部部署在 `~/.claude/`，跟 `common-helpers.sh`、`hwap-helper.sh` 同一層 — `__HWAP_HELPER` 定義在 `smart-compact-gate.sh`，用自己的目錄找 helper，而 `smart-compact-common.sh` 也用自己的目錄找其他檔，放同一層兩者都不用改寫法 — 錯了的代價是之後想分目錄時要改兩處路徑
- Ruling: 可調的常數與文案 (`SMART_COMPACT_*`、`CSWAP_*`) 不照單一呼叫者拆散，statusline 用得到的放 `common-helpers.sh`，其餘集中在 `smart-compact-common.sh` 開頭 — 文件把常數當成一張表列在一起，使用者要調整時只需要找一個地方，而測試靠 source 函式庫讀這些常數 (例如 `source` 那一列同時斷言沒有 `__field` 與常數的值)，搬進 flow 腳本會讓斷言跟著改 — 錯了的代價是之後再搬約 40 行常數
- Ruling: `__round_hold` 移進 gate，失敗清單 (`__failed_has`、`__failed_add`、`__failed_merge`) 移進 round — 前者呼叫 `__gate`，後者被 `__round_release` 呼叫，這樣 gate → round → input-field → common 才只有一個方向 — 錯了的代價是函式所在的檔跟它的主題不完全一致
- Ruling: `__proc_claude_alive`、`__is_handback`、`__sc_command` 放 `smart-compact-common.sh`，不放 input-field — 它們判斷的是程序與 prompt，不碰輸入框，兩個流程都直接呼叫 — 錯了的代價是之後搬一次
- Ruling: 只被單一流程或 CLI 用的函式 (`__skip_clear`、`__history_latest`、`__history_record`、`__typeback_save` 進計畫流程，`__box_render` 進強制流程，`__session_field`、`__session_matches`、`__session_resolve`、`__round_waiting` 進 CLI) 照分類搬走，直接呼叫它們的測試改成 source 那支 script — 這是 AC 的要求，而 source 保護讓測試 source 它們時不會讀 stdin — 錯了的代價是測試的 source 指令比較長 (CLI 要帶 `SMART_COMPACT_HELPERS`)
- Ruling: flow 腳本的 source 保護放在所有函式定義之後，讀 stdin 與算出 `EVENT`、`SDIR` 的那幾行一起搬到保護之後 — 這幾行原本夾在函式定義中間，而中間的頂層程式只有不依賴它們的變數初始值，搬到後面不改變執行的結果 — 錯了的代價是 `SDIR` 為空而提早 `exit 0` 之前多做幾個變數初始化
- Ruling: 函式庫的載入用 `${BASH_SOURCE[0]%/*}` 算目錄，不用 `dirname` — 測試會在只有少數指令的 PATH 下 source 函式庫，`dirname` 不在時 source 其他檔會失敗 — 錯了的代價沒有，兩種寫法結果相同
- Ruling: 這張不改名、不去重複 (`__field` 兩份、舊前綴 `IC_`/`HW_`/`__hw_` 都留著)，那是 E3 (#118) 的工作 — 拆檔與改名混在一起時 review 分不出哪些是搬移 — 錯了的代價沒有

## Review Focus

- 分類是否正確：statusline 用得到的 (含間接呼叫) 都在 `common-helpers.sh`，四個共用檔之間只有 gate → round → input-field → common 的呼叫
- 搬移有沒有掉東西：commit 1 前後所有行的集合除了檔頭、載入與保護之外一樣
- comment 清理有沒有刪掉「看了程式會覺得奇怪」的說明，搬進文件的內容有沒有跟文件原本的段落重複
- 測試的改動只有 source 的檔案與複製的檔案
