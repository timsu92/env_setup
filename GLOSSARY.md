# env_setup

替作者自己的各種環境 (WSL、Proxmox VM/LXC、container、devcontainer) 佈建工具與設定的 Ansible 專案。這裡的用語目前集中在 `claude_code` role 的帳號切換。

## Language

### Claude Code 帳號切換

**切帳號**:
用 cswap 換掉這台機器上目前使用的 Claude 帳號。帳號是整台機器共用的，所以一個 session 切了，同一台機器上的所有 session 都跟著換。
_Avoid_: switch、換號

**smart compact**:
在切帳號之前，先讓 session 在舊帳號上 compact，切完再讓它接著做的機制。由原本的 ideal-compact 與 hwap 的 compact-before-switch 合併而成。
_Avoid_: ideal-compact、hwap 流程

**流程**:
一個 session 自己的 smart compact，從進入準備階段到回到待命的過程。計畫切換與強制切換是流程的兩種。
_Avoid_: 一輪 (留給整台機器的切換)

**計畫切換**:
依預算 (目前帳號還能做幾個單位) 預先安排的流程，在單位之間停下，使用者可以中途接手或取消。
_Avoid_: 預算切換、ideal-compact 切換

**單位**:
做完並驗證過的一小步，一張 ticket 開工時列出好幾個。預算說的「還能做幾個」與 statusline 的「剩幾個」都是單位，不是 ticket。
_Avoid_: task、步驟

**進度檔**:
一組 ticket 的工作紀錄，放在主 checkout 的 `.problem-router/progress/` 底下，一列一件事，只往後加，不改舊的列。計畫切換從它算出做完了幾個單位、還剩幾個。同一組的 agent 與 subagent 寫同一份，另一組有自己的一份。
_Avoid_: plan、日誌

**強制切換**:
因為帳號用量到門檻而發動的流程，agent 在下一個 tool 事件就停下，使用者不能取消。
_Avoid_: 門檻切換、hwap 切換

**一輪**:
整台機器的一次切帳號，從某個 session 真的要切帳號開始 (目前帳號用完，或計畫切換 compact 完發現有更好的帳號)，到切完帳號或不再需要切為止。登記板以一輪為單位。
_Avoid_: round、切換週期。使用者看到的文字 (`smart-compact status`、statusline、note) 不用這個詞，寫「這次切帳號」

**登記板**:
一輪期間的機器層級紀錄，記下每個 session 在這一輪 compact 的進度。還有需要 compact 的 session 沒完成時，任何 session 都不能切帳號。
_Avoid_: 屏障名單、等待名單

**豁免**:
使用者指定某個 session 在這一輪不必等它 compact。
_Avoid_: leave、drop、跳過

**擋住**:
一輪進行中 compact 完的 session，smart compact 不替它送後續的「繼續」或被擋下的 prompt，一直等到這一輪結束 (切完帳號，或不再需要切)。不論那次 compact 是誰發起的都一樣，因為在舊帳號繼續做事的 session 很快又要因為切帳號而全價重讀。擋住的只是這些後續動作，不是使用者自己送的 prompt。使用者可以用 unhold 提早放開它，放開後它回到待命，這一輪也不再等它。
_Avoid_: held、hold、凍住

**輸入框草稿**:
使用者打在 Claude Code 輸入框裡、還沒送出的內容。Claude Code 畫面上叫它 draft。
_Avoid_: 單獨說「草稿」(分不出是哪一種)、未送草稿

**暫存草稿**:
使用者用 Ctrl+S 存進 Claude Code 暫存位的內容，畫面上顯示 `draft stashed`。暫存位一次只放一份。
_Avoid_: 已存草稿、stash (只在指 Ctrl+S 這個動作或暫存位本身時用)
