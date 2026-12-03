# SkillSpector role

## Intent

安裝第三方 skill 或 plugin 之前，現在都是自己讀內容再決定，但 skill 太多、沒有人有空仔細看每一個會做什麼。NVIDIA SkillSpector 是專門掃描 agent skill 的工具(靜態規則加選用的 LLM 語意分析)，想在安裝前先跑一次，由它指出可疑的地方。

LLM 分析一次掃描會呼叫多個 LLM 節點，用 Claude 訂閱的額度(`claude_cli` provider)太耗，所以預設接 WinLab 的 OpenAI 相容 endpoint。`claude_cli` 保留成可以切換的備選。

## Goals

- 新增獨立的 `skillspector` role，安裝固定版本的 CLI
- LLM 連線設定(base URL、model id、token)從 inventory 帶入，流程和 `claude_code_sonarqube_token` 相同
- 這些設定只在執行 `skillspector` 的那一個程序樹裡存在，不進入任何 shell 的環境
- 用 `skillspector_llm_provider` 可以在 `openai_compatible`(預設)和 `claude_cli` 之間切換
- `skillspector` 不依賴 `claude_code`。`vm-pve.yml`、`vm-daily-wsl.yml`、`lxc-pve.yml`、`devcontainer.yml` 的 `roles:` 清單都在 `claude_code` 後面加一行 `- role: skillspector`
- inventory 沒有提供 LLM 變數時跳過 LLM 設定，CLI 與 wrapper 照常安裝，和 SonarQube 沒填 token 時的處理一致

## Non-goals

- MCP server：只有一個 tool，token 成本很小，但 stdio 版有已知的 initialize hang(upstream issue #199)，而且每個 session 都多一個載入 langchain 的 Python 程序。CLI 就能滿足「安裝前掃一次」，之後要加只需改安裝指令成 `skillspector[mcp]`
- 預設使用 `claude_cli`：它會消耗訂閱額度，只作為可切換的備選
- `openai_compatible` 與 `claude_cli` 以外的 provider。要加的話在 wrapper 模板新增一個分支，並讓 role 的 `assert` 接受它
- 在 Claude Code 內自動於安裝前觸發掃描(hook 或 skill)
- Claude Code 內 Ctrl+Z 後在 tmux 裡 `fg` 的問題，另案處理
- 手動編輯 wrapper 裡的設定：inventory 是唯一來源
- 讓 wrapper 在 LLM 階段不完整時自動重跑

## Anti-goals

- token 出現在 zsh 的全域環境、`~/.claude.json`，或 Ansible 的輸出與 `--diff`
- 安裝浮動的 HEAD，因為安全掃描器本身不該信任 upstream 的每一次 push
- wrapper 被 `uv tool install` 覆蓋，或為了避免覆蓋而讓 wrapper 改叫別的名字
- 把「分析不完整」的報告當成乾淨的結果

## Constraints

- SkillSpector 沒有設定檔機制，原始碼裡找不到 `load_dotenv`，provider 只從 `os.environ` 讀值，所以設定一定要以環境變數交給程序
- `openai_compatible` provider 把 base URL 原樣傳給 `ChatOpenAI(base_url=...)`，client 會自己接上 `/chat/completions`，所以 base URL 填到 `/v1` 為止。URL 檢查只會警告，不拒絕 `http://` 或內網位址
- `uv tool install` 一定會在 bin 目錄建立可執行檔連結，沒有跳過的選項。目標位置已有不是 uv 建的 `skillspector` 時會失敗(`error: Executable already exists`，exit code 2)
- 需要 `git` binary(`git+https://` 來源)和 Python 3.12 到 3.15。uv 在沒有 3.13 時會自己下載
- upstream 有 tag，最新是 `v2.13.7`
- 對不在 registry 裡的 model，SkillSpector 假設 context 是 `128000`，輸入額度是它的 75%，輸出額度是 25%，也就是 `32000` tokens。實際取 `min(context 的 25%, registry 的 max_output_tokens)`
- `SKILLSPECTOR_MODEL_REGISTRY` 只吃檔案路徑，檔案格式是 `models: {"<model>": {context_length, max_output_tokens}}`，而且是整個取代內建 registry。只填 `max_output_tokens` 也有效，`context_length` 沒填時退回 `128000` 並印警告
- WinLab 的服務是 LiteLLM proxy 接 vLLM(`NYCU-WinLab/llm.winlab.tw`)，`qwen3.8-27b-fp8` 的規則如下，來自該 repo 的 `config/hooks/service_validation.py` 與 `docs/MODELS.md`：
  - context 是 `65536` tokens，含 prompt、思考和回答。SkillSpector 預設的 `128000` 是它的兩倍，大的輸入會超過
  - 單次輸出上限 `16384` tokens，含思考。超過這個值的請求會被擋下，所以不宣告上限時每次 LLM 呼叫都會失敗
  - 每人同時進行的文字請求上限是 `8`，超過回 429。SkillSpector 預設的 LLM 並行數是 `10`，而它的原始碼註解寫明「429 的批次會從結果中被丟掉」，也就是靜默漏掉分析，所以 `SKILLSPECTOR_MAX_LLM_CONCURRENCY` 不能超過 `8`。剛好設 `8` 時，同一個人如果同時還有其他 Qwen 請求，一樣會 429
  - 沒帶 `reasoning_effort` 時，思考預設是 `xhigh`。可用的值是 `none`、`low`、`medium`、`xhigh`，`high` 和 `max` 會回 400(已實測)。SkillSpector 把 `SKILLSPECTOR_REASONING_EFFORT` 原樣轉傳。思考 tokens 計入 `16384` 的輸出上限，思考用完時答案會被截斷(`finish_reason=length`)
  - SkillSpector 的 client timeout 寫死為 `120` 秒，沒有環境變數可以調
  - 通用規則是 SkillSpector 的假設和各 endpoint 的實際限制常常不同，所以這些值一律由 inventory 提供，role 不內建任何 WinLab 的數字
- SkillSpector 對截斷的 LLM 回應沒有續寫機制：每次呼叫要求一份完整且符合 schema 的 JSON，被切斷就記成 `llm_response_truncated` 並跳過，報告的 `analysis_completeness` 變成 partial

## Spike 結論(2026-11-26)

用 SkillSpector 內建的 `malicious_skill`(2 個檔案)，在 Docker 容器內對 WinLab 的 `qwen3.8-27b-fp8` 各跑數次，registry 為 `context_length: 65536`、`max_output_tokens: 16384`：

| `reasoning_effort` | 並行 | 完整 | 覆蓋率 | 耗時 | finding 數 |
|---|---|---|---|---|---|
| `xhigh` | 8 | 否 | 50% | 507 秒 | 15 |
| `medium` | 4 | 否 | 50% | 490 秒 | 15 |
| `low` | 4 | 是 | 100% | 153 秒 | 17 |
| `low`(重跑) | 4 | 否 | 50% | 483 秒 | 15 |
| `none` | 4 | 是 | 100% | 70 秒 | 16 |

- 連線、registry、結構化輸出、429 與 timeout 都沒有問題，沒有 429，也沒有 client timeout。所有設定都能用，分數都是 100、`DO_NOT_INSTALL`
- 唯一的問題是回應被截斷。耗時是它的徵兆：被截斷的四次都花了 480 到 510 秒，完整的只要 70 到 153 秒，推測是思考一路生成到 16384 才被切斷
- **決定採用 `low`**。`xhigh` 和 `medium` 都不完整，`none` 雖然完整，但它多出來的規則無法逐一確認是否正確，使用者決定捨棄
- **`low` 並不穩定**：兩次只有一次完整。所以每次掃描都必須檢查 `analysis_completeness`，不完整就重跑，這是已知限制，不是 role 能解決的
- 並行數在 spike 中只測了 `4`(`xhigh` 那次是 `8`)。使用者選擇 `8`，端到端測試會用 `8`

## Approaches

秘密怎麼交給程序：

1. **wrapper(採用)**：Ansible 把設定直接寫在 wrapper 裡，wrapper 執行時才 `export`，再 `exec` 真正的 binary。變數只存在於那一次掃描的程序樹，也不需要另一個設定檔
2. 沿用 SonarQube 的 `non-interactive/NN-*.zsh` 全域 export：一致且簡單，但每個 zsh 和它的所有子程序(包含 Claude Code 與 agent 執行的指令)都繼承 token。Linux 上同一個 uid 的程序都讀得到 `/proc/<pid>/environ`

wrapper 與 uv 的連結名稱衝突：

1. **`UV_TOOL_BIN_DIR` 指到專用目錄(採用)**：已在 ubuntu:24.04 容器實測，連結改放在 `~/.local/share/skillspector/bin/`，`~/.local/bin/skillspector` 的 wrapper 完全不受影響，重跑安裝也維持 exit code 0。wrapper 不使用這個連結，所以安裝後把它刪掉，免得有人誤執行。已在容器實測，刪掉後 `uv tool list`、`uv tool upgrade`、`uv tool uninstall` 和用新 tag 重裝都正常(`uv tool list --show-paths` 仍會印出已不存在的路徑，只是外觀)。uv 每次 `uv tool install` 都會重建這個連結，所以 role 和 update script 都要在安裝後再刪一次
2. wrapper 改名(例如 `skillspector-local`)：真正的 `skillspector` 仍在 PATH 上，沒帶設定就跑會用預設 provider 失敗，容易誤用
3. `uv tool install --force`：每次都覆蓋 wrapper，所以要在每次安裝後重新部署，而且中間有一段時間 wrapper 不存在

LLM 從哪來：

1. **WinLab 的 OpenAI 相容 endpoint(採用為預設)**：`openai_compatible` provider，內容不離開實驗室網路，也不吃訂閱額度。README 說 LLM 階段只能增強靜態發現、不能刪除它們，所以較弱的模型只會少抓語意類問題，不會把有問題的放行
2. **`claude_cli`(採用為可切換的備選)**：不需要 secret，用本機 `claude` 的登入，但一次掃描耗用多個 LLM 節點的額度。只靠 `skillspector_llm_provider: claude_cli` 切換，在 inventory 範例中以註解呈現
3. 只用 `--no-llm`：零設定，但沒有語意分析，而且 SC4 仍會把依賴名稱送去 OSV.dev

## Design

- **`roles/skillspector/meta/main.yml`**：依賴 `uv`(安裝工具)和 `git`(`git+https://` 來源)。跟 `claude_code` 依賴 `git` 的做法相同
- **`defaults/main.yml`**：`skillspector_version: v2.13.7`、`skillspector_python: "3.13"`、`skillspector_bin_dir: ~/.local/share/skillspector/bin`、wrapper 的路徑，`skillspector_llm_provider: openai_compatible`，以及三個 `openai_compatible` 必填的 inventory 變數 `skillspector_llm_base_url`、`skillspector_llm_model`、`skillspector_llm_api_key`(預設空字串)，加上三個可選的變數：`skillspector_llm_max_concurrency`、`skillspector_llm_reasoning_effort`(預設空字串)，和 dict `skillspector_llm_model_registry`(預設 `{}`)。分類原則看設定最後去哪裡：會變成環境變數的攤平成單獨的變數，在 `defaults/main.yml` 一眼看得到、容易填。會進 registry 檔的放在 dict，因為 registry 的 entry 本來就是 `context_length`、`max_output_tokens`、`tool_choice` 這類欄位的 mapping，之後要加欄位不用改 role。版本是 role 的 pin，註解寫明 bump 的方式，像 `claude_code_gopls_version`
- **provider 檢查**：role 開頭 `assert` `skillspector_llm_provider` 是 `openai_compatible` 或 `claude_cli`
- **安裝**：`UV_TOOL_BIN_DIR={{ skillspector_bin_dir }} uv tool install --python {{ skillspector_python }} "skillspector @ git+https://github.com/NVIDIA/skillspector.git@{{ skillspector_version }}"`，以 `become_user: "{{ setup_user }}"` 執行。要不要安裝由 `uv tool list` 顯示的版本決定，不看 binary 是否存在，因為版本有 pin，bump 之後必須能升級。作法同 `roles/go`。安裝之後接一個 `ansible.builtin.file`(`state: absent`)刪除 `{{ skillspector_bin_dir }}/skillspector`，不加 `when`：連結不存在時回報 ok，只有剛裝完、uv 重建了連結才是 changed，上一次安裝在建連結之後才失敗的殘留也會一併清掉
- **wrapper(`~/.local/bin/skillspector`，由 `templates/skillspector.j2` 產生，POSIX sh)**：依 provider 決定 export 什麼，值用 `| quote` 包起來，最後 `exec` tool venv 裡的真正 binary(`<uv tool dir>/skillspector/bin/skillspector`)。這個路徑由 role 用 `uv tool dir` 查出後直接寫進 wrapper，不經過 uv 建的連結，和 `claude-swap.yml` 查 tool 目錄的做法相同。檔案可能含 token，所以權限是 0700，owner 是 `setup_user`，task 加 `no_log: true`。Ansible 永遠擁有這個檔案，每次重跑都依 inventory 重寫
  - `openai_compatible`：三個必填變數都有值時，export `SKILLSPECTOR_PROVIDER=openai_compatible`、`SKILLSPECTOR_COMPAT_BASE_URL`、`SKILLSPECTOR_COMPAT_API_KEY`、`SKILLSPECTOR_MODEL`。沒填齊時不 export，只 `exec`
  - `claude_cli`：export `SKILLSPECTOR_PROVIDER=claude_cli`，`skillspector_llm_model` 有值時再 export `SKILLSPECTOR_MODEL`。不使用 base URL 和 API key。這個分支沒有在容器內實測，因為它需要已登入的 `claude`
- **環境變數形式的旋鈕**：`skillspector_llm_max_concurrency` 和 `skillspector_llm_reasoning_effort` 有值時，wrapper 各多 export 一行 `SKILLSPECTOR_MAX_LLM_CONCURRENCY`、`SKILLSPECTOR_REASONING_EFFORT`，沒值就不 export。WinLab 預期是 `8` 和 `low`。值的合法範圍取決於 endpoint，role 不驗證，WinLab 的 Qwen 只接受 `none`、`low`、`medium`、`xhigh`
- **model registry(`~/.local/share/skillspector/model_registry.yaml`，0644)**：`skillspector_llm_model_registry` 不是空 dict，而且 `skillspector_llm_model` 有值時，role 用 `template` 部署 `models: {"<skillspector_llm_model>": <dict 原樣輸出成 YAML>}`，wrapper 多 export 一行 `SKILLSPECTOR_MODEL_REGISTRY` 指向它。檔案不含 secret，所以不需要 0600，也不放進 wrapper，因為環境變數只能傳路徑。dict 是空的就不部署檔案、wrapper 也不 export。WinLab 的 `qwen3.8-27b-fp8` 預期是 `context_length: 65536` 和 `max_output_tokens: 16384`。輸入額度(75%)加輸出額度(25%)剛好等於 context，沒有餘裕
- **`exec` 與 job control**：用 `exec` 讓 wrapper 不多留一個程序，exit code 與訊號直接來自 skillspector。在 tmux 中實測，wrapper 有沒有 `exec` 都只會在 job table 多一筆 suspended 項目，因為腳本和它的子程序在同一個 process group
- **`files/skillspector.update.zsh`**：和 `codex.update.zsh`、`gopls.update.zsh` 同一模式。用 `git ls-remote --tags` 找 upstream 最新的 `v*` tag，和 `uv tool list` 的版本比較，不同時印出差異並詢問 `[y/N]`，同意才用同一個 `uv tool install` 指令裝新 tag，裝完同樣刪除連結。指令一定要帶同一個 `UV_TOOL_BIN_DIR`，不然 uv 會在 `~/.local/bin` 撞到 wrapper 而失敗。只更新本機安裝，下一次 playbook 會依 `skillspector_version` 放回 pin 的版本。部署到 `~/.config/zsh/update/`
- **inventory**：在 `ansible/inventory/pve_hosts.yml.example` 與 `local.yml.example` 各加註解掉的 `skillspector_llm_*` 變數與範例，`skillspector_llm_model_registry` 以 dict 寫出，並以註解示範切換成 `skillspector_llm_provider: claude_cli`。註解寫明 base URL 填到 `/v1` 為止、不含 `/chat/completions`，`skillspector_llm_reasoning_effort` 的合法值依 endpoint 而定，並說明和 SonarQube token 一樣要對檔案 `chmod 600`
- **profile**：`devcontainer.yml`、`lxc-pve.yml`、`vm-daily-wsl.yml`、`vm-pve.yml` 四個都加，位置緊接在 `claude_code` 之後、`fzf` 之前。`vm-daily-pve.yml` 是 `import_playbook: vm-pve.yml`，所以不用另外改。role 本身不依賴 `claude_code`，位置只是慣例，唯一的限制是要在最後一個的 `apt_reboot_if_required` 之前
- **README**：角色表加一列，Secrets 段落加一條 SkillSpector LLM 設定，說明它只在執行 `skillspector` 時才存在於環境，並寫明 `low` 時分析可能被截斷、需檢查 `analysis_completeness`

## Verification

依 CLAUDE.md 的驗證方式，加上這個 role 自己的檢查：

- `uv run ansible-lint`，以及對每個有加 role 的 playbook 跑 `--syntax-check`
- 在 Docker 容器內跑單 role playbook 兩次，第二次要 `changed=0`，再把 `skillspector_version` 改成另一個 tag 確認會升級
- 用一個印出環境變數的假 binary 確認 wrapper 真的把變數交給程序，並確認三個必填變數沒填時 wrapper 不 export 任何東西、`skillspector_llm_provider: claude_cli` 時只 export provider、`skillspector_llm_model_registry` 有填時 registry 檔案內容和 `SKILLSPECTOR_MODEL_REGISTRY` 正確
- `skillspector_bin_dir` 裡沒有 `skillspector` 連結(第一次安裝和 bump 版本之後都要檢查)

## 最後的端到端測試(實作完成後)

role 寫完之後，在 Docker 容器內完整跑一次，用真實的 WinLab 設定，而且 Claude 全程不看到任何 secret：

- **值怎麼進 role**：Claude 不讀 `~/skillspector-test.env`。由一個 shell script 在容器外 `source` 它，用 `jq -n --arg` 把值寫成一個 0600 的 extra-vars JSON(放在 scratchpad，不進 repo)，唯讀掛進容器，以 `ansible-playbook -e @<檔案>` 交給 role，測完就刪除。值從檔案到 inventory 變數再到 wrapper，全程不經過 Claude 能看到的輸出。用 `jq --arg` 而不是字串拼接，是為了值裡有引號或特殊字元時不會壞掉
- **role 本身的檢查**：跑兩次，第二次要 `changed=0`。wrapper 只檢查權限是否為 0700、owner 是否為 `setup_user`，以及它 export 了哪些變數名稱，不看值。registry 檔案沒有 secret，可以直接看內容。`skillspector --version` 要能經由 wrapper 執行。所有離開容器的輸出，先過濾網址、主機名稱和 token。容器內跑出的檔案是容器使用者的 0600，主機上讀不到，要先用 root 容器放寬權限
- **實際掃描 `https://github.com/cathrynlavery/diagram-design`**：用 role 部署出來的 wrapper 掃，不是另外直接安裝，並行用 `8`、思考強度用 `low`。這同時達成兩件事：確認 LLM 設定在真實流程下正常，以及產出一份報告讓使用者判斷這個 skill 要不要安裝
- **不完整時重跑**：spike 顯示 `low` 約有一半的機率被截斷。如果 `analysis_completeness` 不是 complete，最多再重跑 2 次(共 3 次)。仍不完整就交付最完整的那一份，並明講它不完整，列出哪些部分沒被分析
- **報告的交付**：JSON 與 Markdown 各一份，存到 `~/skillspector-reports/diagram-design-<日期>.json` 與 `.md`(這是我的決定，因為 scratchpad 可能被清掉)，並在對話中摘要：分數、嚴重度、recommendation、分析完整性，以及每個 finding 的規則、位置與說明
- **報告是依據，不是判決**：SkillSpector 只標記風險，LLM 階段只能加強、不能取消靜態發現。Claude 會如實呈現。如果 `analysis_completeness` 不是 complete，或 LLM 階段失敗，會明講這次掃描不完整，不當作乾淨。要不要安裝由使用者決定
- 被掃描的是公開的 GitHub repo，內容送到 WinLab 的 LLM 不涉及機密

## Review 與 PR

驗證都通過之後，做三軸 review：

- **Standards 軸與 Spec 軸**：用 `mattpocock-skills:code-review`，Standards 檢查是否符合這個 repo 的 `CLAUDE.md` 與既有慣例，Spec 檢查是否符合這份設計文件
- **Codex review**：用 Codex 對同一份變更再 review 一次

review 提出的項目，無論大小，只要值得修就修，不值得修的記下理由。之後用 `mattpocock-skills:pr` 寫 PR 內容並開 PR，語言用繁體中文。不 merge。測試沒有全部通過時不開 PR，只留下狀況報告。

PR 只含 role、四個 playbook 的清單、兩個 inventory 範例和 README。這份 spec 與實作計畫不放進 PR，和 `docs/superpowers/specs/` 裡其他 untracked 的文件一致。commit 與 PR 都在新的 git worktree 上做，不碰主工作目錄裡原本未 commit 的 xpra 修改。

## 留給實作者決定

- 三個必填變數沒填時，wrapper 要不要自動補 `--no-llm`。先確認 skillspector 在預設 provider `nv_build` 沒有 key 時的實際行為再決定
- `uv tool list` 輸出版本字串的解析方式
- update script 裡的 `skillspector_bin_dir` 要用 `template` 帶入，還是寫成固定的預設路徑
