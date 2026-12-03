# 個人 skills marketplace：第一階段設計

日期：2026-11-16
狀態：第 1 項已完成(2026-11-17，`timsu92/agent-skills` PR #4 合併)，第 2 項的 Claude Code 這邊已完成(2026-11-20，env_setup PR #40 合併，agf 與 acal 的 `upgrade-problem-router` 驗證見 `timsu92/agent-skills` #39，這台機器已自動更新到 problem-router 0.4.1，本機副本已刪除)，Codex 那邊待開 issue，第 3 項待設計

## 目的與背景

`~/.claude/skills/` 底下有 8 個只存在這台機器的 skill，沒有版本控制，`claude_code` role 也不會安裝它們，所以換一台電腦 provision 後就消失了。把它們放進 `claude_code` role 的 `files/` 也不理想，因為這個 role 的 `files/` 已經很多。

所以把這些 skill 搬到一個獨立的 repo，做成 Claude Code 與 Codex 都能用的 plugin marketplace，由 env_setup 透過既有的 `claude_code_marketplaces`/`claude_code_plugins` 機制安裝。

對象分兩階段：先讓 WinLab 同學能安裝，最終讓陌生人也能用。所以內容要能脫離作者自己的環境運作。repo 先設為 private，穩定後再決定是否公開(見「Repo」)。

## 整體路線圖

整件事拆成幾個獨立的小專案，依序進行。本文件只設計第 1 項，其餘列出範圍與已做的決定，各自另寫設計。

1. **marketplace repo 與兩個 plugin**(本文件)
2. **env_setup 改為從 marketplace 安裝**：`claude_code` role 加入新 marketplace 與 plugin，刪除 `~/.claude/skills/` 裡的本機副本
3. **簡報 skill 合併**：在 `winlab-addons` plugin 裡新增 `winlab-slides` skill，合併本機 `winlab-pptx` 與 zyx 的上游更新，見下方「第 3 項已做的決定」
4. **之後的待辦**：見文末

## 目標

- 8 個本機 skill 中的 7 個，以 plugin 形式放進新 repo，換電腦後由 env_setup 重建
- 同學與陌生人只要加入 marketplace 再安裝 plugin 就能用，依賴的其他 plugin 會一起裝上
- 同一份 marketplace 與 manifest 同時給 Claude Code 與 Codex 讀
- 第三方 skill 用指向原 repo、固定 commit 的項目列入，不複製檔案，並有自動機制提醒上游更新

## 非目標

- 不搬 `ideal-compact`、`high-watermark-auto-pause`、`statusline`、`claude-swap` 這一組。它們共用 `common-helpers.sh`/`hwap-helper.sh`，statusline 寫出的用量提示又被 `ideal-compact.sh` 讀取，而 plugin 改不了 `statusLine` 設定、也裝不了 cswap，只搬一部分會變成 plugin 與 Ansible 各管一半，所以整組留在 env_setup
- 不在本階段修改 skill 內容，搬移時保持原樣(例外見「搬移時的調整」)
- 不處理 Codex 上的 hook 或 statusline
- `winlab-pptx` 不在本階段搬，它在第 3 項重寫

## 反目標

- 變成 plugin 與 Ansible 各管一半：任何元件要嘛完全由 plugin 提供，要嘛完全由 env_setup 提供
- 用 `npx skills add` 之類的方式直接裝在本機：換電腦就消失，也記不得當初怎麼裝的(現在的 `find-skills` 就是這樣)

## 做法比較

| 做法 | 內容 | 取捨 |
|---|---|---|
| **A. 一個 marketplace repo，多個 plugin**(採用) | 照 NYCU-WinLab/marketplace 的結構，`plugins/` 底下依使用者分組 | 同學只加一次 marketplace；跨 plugin 的修改一個 PR 完成；之後某個 plugin 長大要獨立，只改 marketplace.json 的 source，已安裝的人不受影響 |
| B. 每個 plugin 一個 repo，另一個 repo 當目錄 | marketplace.json 只指向外部 repo | 單一 plugin 好被找到，但要維護多個 repo，跨 plugin 修改要開多個 PR |
| C. 一個 plugin 包所有 skill | 像 zyx/plugin、superpowers | 安裝最簡單，但只想要其中一部分的人被迫全裝，description 多了也互相干擾觸發 |

使用者選 A。

## 工作原則

- **Codex 的行為不確定時，直接問 Codex 並觀察它的行為**，不靠推測或第三方文章。做法：在 Docker 裡裝 Codex CLI，只把 `~/.codex/auth.json` 唯讀掛進去，用 `codex exec` 提問。需要驗證「有沒有真的照某種方式運作」時，設計可觀察的測試，例如在被引用的 skill 裡藏一組密碼，請 Codex 回答密碼並說明怎麼取得的(用了哪個 skill、讀了哪些檔案)
- **在本機做的安裝實驗一律在 Docker 裡**，不碰真正的 `~/.claude`、`~/.codex`。GitHub Actions 的 runner 本身就是隔離環境，在那裡跑的測試不需要再包一層 Docker

## 設計

### Repo

- 名稱：`timsu92/agent-skills`
- **private**。內容含 WinLab 的東西，等穩定後再由使用者決定是否公開，避免意外公開不該公開的內容。repo 是 private，所以建立、push、測試、修改都不需要另外確認
- marketplace 名稱是 `timsu92`，plugin 的完整名稱因此是 `problem-router@timsu92` 這種形式。`agent-skills` 本身被 Claude Code 保留給 `anthropics` 組織的 GitHub 來源，而 `timsu92` 在 plugin 與 marketplace 清單裡比較好認
- MIT 授權(先放好，公開時不必再補)。第 3 項會合併 zyx/plugin(MIT)的程式碼，屆時在對應 plugin 保留其授權聲明
- 建立 repo 後跑 `setup-problem-router`，讓這個 repo 本身也用 problem-router 的流程開發
- private 的連帶影響留給第 2 項：私有 repo 走 HTTPS 也需要 GitHub 憑證，剛 provision、還沒 `gh auth login` 的機器加不了這個 marketplace，背景自動更新也需要 `GITHUB_TOKEN` 之類的環境變數(第 2 項時再查證)，會影響 role 的執行順序

### 目錄結構

```
agent-skills/
├── .claude-plugin/marketplace.json        # Claude Code 與 Codex 共用
├── .github/workflows/
│   ├── validate.yml
│   └── check-third-party.yml
├── tested-dependencies.json               # 測過的依賴版本與 commit
├── scripts/
│   ├── validate.py
│   └── check_third_party.py
├── LICENSE
├── README.md
└── plugins/
    ├── problem-router/
    │   ├── .claude-plugin/plugin.json     # Claude Code 與 Codex 共用
    │   └── skills/
    │       ├── problem-router/
    │       ├── setup-problem-router/
    │       ├── closing-a-plan/
    │       └── linting-a-manual/
    └── doc-formats/
        ├── .claude-plugin/plugin.json
        └── skills/
            ├── writing-obsidian-markdown/
            ├── checking-drawio-diagrams/
            └── generating-pdf-documents/
```

每項資訊只記在一個地方，見「Manifest」。第 3 項會再加 `plugins/winlab-addons/`。

### Plugin 分組

| Plugin | Skills | 分組理由 |
|---|---|---|
| `problem-router` | `problem-router`、`setup-problem-router`、`closing-a-plan`、`linting-a-manual` | 互相引用，構成同一套開發流程 |
| `doc-formats` | `writing-obsidian-markdown`、`checking-drawio-diagrams`、`generating-pdf-documents` | 各自獨立的文件格式技巧 |
| `winlab-addons`(第 3 項) | `winlab-slides`，之後其他 WinLab 相關、但不屬於 NYCU-WinLab/marketplace 的 skill 也放這裡 | WinLab 相關的個人擴充 |

plugin 與它底下的 skill 不取同一個名字，例如不做一個叫 `winlab-slides` 的 plugin 裡面又有 `winlab-slides` skill，避免 agent 分不清要用哪一個。`problem-router` 是例外，因為它已經是現有 skill 的名字，plugin 照它命名比較好找，而 skill 的完整名稱 `problem-router:problem-router` 仍然唯一。

`writing-obsidian-markdown` 與 `checking-drawio-diagrams` 不放進 `problem-router`：problem-router 本身沒有引用它們，`linting-a-manual` 只是隱含「manual 是 Obsidian vault」的前提，這個前提之後改為依 `.obsidian/` 判斷(見文末待辦)。

### 依賴

`problem-router` 的 skill 直接點名 `superpowers:*`(例如 `finishing-a-development-branch`、`subagent-driven-development`、`writing-plans`)與 `mattpocock-skills:*`(例如 `wayfinder`、`to-spec`、`to-tickets`、`code-review`)，`setup-problem-router` 也會要求先跑 `/mattpocock-skills:setup-matt-pocock-skills`。所以它的 `.claude-plugin/plugin.json` 宣告：

```json
"dependencies": [
  "superpowers@claude-plugins-official",
  "mattpocock-skills@claude-plugins-official"
]
```

並在 `.claude-plugin/marketplace.json` 頂層加入 `"allowCrossMarketplaceDependenciesOn": ["claude-plugins-official"]`，否則跨 marketplace 的依賴會被擋下。依賴不加版本範圍，因為範圍要比對 `<plugin>--v<version>` 格式的 git tag，而上游只打 `v7.0.2` 這種 tag。2026-11-16 在 Docker 實測(Claude Code 2.1.325)：寫 `^7.0.0` 時安裝直接失敗，訊息是 `has no git tag satisfying >=7.0.0 <8.0.0-0`。所以改由每週檢查提醒 major 版本變動，見「第三方項目的更新」。

Codex 那邊這兩個依賴都存在：2026-11-16 在 Docker 裡用 Codex CLI 0.165.0 查過，`superpowers` 與 `mattpocock-skills` 都在 Codex 官方的 `openai-curated-remote` marketplace，所以 `problem-router` 也列在 Codex。Codex 的官方文件沒提到 plugin 能不能宣告依賴，照「工作原則」實測的結果是 Codex 不理會依賴，所以 README 寫明 Codex 使用者要自己從 `openai-curated-remote` 安裝這兩個 plugin。

### 第三方項目

在 `.claude-plugin/marketplace.json` 列外部項目，不複製檔案，用 release 的 tag(`ref`)或完整 40 位 commit SHA(`sha`)固定版本，兩者擇一，見「第三方項目的更新」。來源一律用 `url` source 的 HTTPS 網址，不用 `github` source，避免沒有 SSH key 的機器 clone 失敗。

- **`anatomy`**(wheresryan22/anatomy，MIT)：repo 根目錄就是 skill。依 Claude Code 文件，沒有 `plugin.json`、根目錄有 `SKILL.md` 且沒有 `skills/` 的 repo，會被當成單一 skill 載入，項目本身就是 manifest：

  ```json
  {
    "name": "anatomy",
    "description": "Isometric illustrations of real-world machines and systems (third-party, wheresryan22/anatomy)",
    "source": { "source": "url", "url": "https://github.com/wheresryan22/anatomy.git", "ref": "v1.1.0" }
  }
  ```

  第 3 項的 `winlab-addons` 會以 `"dependencies": ["anatomy"]` 依賴它，所以它必須列在同一個 marketplace。第 1 項先把項目列好並驗證能載入。Codex 的 marketplace 能否列外部 repo，照「工作原則」實測。結果(2026-11-17)：Codex 裝得起來，但不載入根目錄的 `SKILL.md`，也不會自己在 plugin 快取裡搜尋到它，所以 marketplace 照樣列出 anatomy，Codex 另外建 symlink `~/.agents/skills/anatomy` → `~/.codex/plugins/cache/timsu92/anatomy/local`。這個快取路徑不含版本號，換版本後 symlink 仍有效。第 2 項由 env_setup role 在安裝後建立這個 symlink，並在換版本後重新 `codex plugin add`，因為 Codex 不會自動更新外部 plugin

- **`find-skills` 不列**：改由之後自己寫的 skill 取代(見文末待辦)

### 第三方項目的更新

固定版本代表上游更新後不會自動跟上，所以：

- **每週檢查(本階段)**：`.github/workflows/check-third-party.yml` 每週跑一次 `scripts/check_third_party.py`，比對每個第三方項目釘選的版本與它追蹤的上游。追蹤方式在新增項目時用 `check_third_party.py --track` 決定一次，直接寫在 marketplace 項目的 source：上游有發正式 release 就寫 `ref`(最新 release 的 tag)，之後只在更新的正式 release 出現時才更新，不退版；沒有 release 才寫 `sha`(預設分支最新 commit)，追預設分支。兩個 agent 在 `ref` 與 `sha` 並存時都只看 `sha`，所以兩者只能擇一(2026-11-17 實測)。anatomy 追 release，2026-11-17 從 `1482e84` 退回 v1.1.0。有更新時開一個 PR 改 `ref` 或 `sha`，PR 說明附上這段期間的 release notes、commit 清單與 compare 連結，由使用者 review 後合併。已經有同一個項目的更新 PR 開著時，更新那個 PR，不重複開
- **依賴的更新(本階段)**：同一個每週檢查也讀 `claude-plugins-official` 目前提供的 superpowers 與 mattpocock-skills 的 commit，與 `tested-dependencies.json` 記錄的已測版本和 commit 比較。有任何更新就開 PR 更新記錄，說明附上 compare 連結、這段期間的 release notes、commit 清單，以及我們用到的每個依賴 skill 這次是新版沒有、有修改還是沒有修改，並列出用到它的我們的 skill。GitHub Actions 不是 AI，判斷不了影響程度，所以有用到就列。major 變大時在標題與說明特別警告，因為很可能有 breaking change。這只能提醒、擋不住，因為沒有版本範圍時，新版會先透過官方 marketplace 的自動更新到本機
- **Dependabot**：只管 workflow 用到的 GitHub Actions。它看不懂 plugin marketplace，skill 也不在 GitHub Advisory Database 涵蓋的套件生態系裡，所以第三方與依賴的檢查仍由上面的 workflow 自己做
- **本機更新**：`ref` 或 `sha` 改在 `agent-skills` repo 裡，合併 PR 後由 Claude Code 自己的 plugin 自動更新拉到本機，不另外寫 `aptu` 腳本。Codex 不會自動更新外部 plugin，要重新 `codex plugin add`(見上方 anatomy 一項)。第 2 項要確認這個 marketplace 的自動更新確實是開的(第三方 marketplace 的預設值，以及私有 repo 背景更新需要的憑證，第 2 項時查證)

### Manifest

格式不是照抄 WinLab，兩邊都有官方文件：

- **Claude Code**(code.claude.com 的 plugins 文件)：marketplace 放 `.claude-plugin/marketplace.json`，欄位 `name`、`owner`、`metadata.description`、`plugins[]`，本地 plugin 用 `"source": "./plugins/<name>"`。每個 plugin 的 manifest 放 `.claude-plugin/plugin.json`
- **Codex**(developers.openai.com/codex/plugins/build)自己的格式如下，本 repo 最後沒有採用，原因見下一段：
  - marketplace 放 `.agents/plugins/marketplace.json`，每個 plugin 項目**必須**有 `policy.installation`、`policy.authentication` 與 `category`，`source.path` 要以 `./` 開頭且在 marketplace 根目錄內
  - plugin manifest 的主要格式是 plugin 根目錄的 `plugin.json`(可攜格式，`$schema` 為 `https://agent-plugins.org/schemas/1.0.0/plugin.schema.json`)，Codex 專屬的設定放在其中的 `extensions.com.openai`(例如 `interface`)。`.codex-plugin/plugin.json` 是相容用的備援，只在 `extensions.com.openai` 不存在時才讀
  - Codex 的桌面 app 也能讀 `.claude-plugin/marketplace.json` 這種舊格式

WinLab 三份都放(根目錄 `plugin.json`、`.codex-plugin/plugin.json`、`.claude-plugin/plugin.json`)。本 repo 第一版放了根目錄 `plugin.json` 與 `.claude-plugin/plugin.json` 兩份，加上兩份 marketplace。2026-11-17 實測 Codex CLI 0.165.0 能讀 `.claude-plugin/marketplace.json` 與 `.claude-plugin/plugin.json`，7 個 skill 都正常載入，所以改成只留 Claude Code 格式的這兩種檔案，讓每項資訊只記在一個地方。代價是 Codex 清單裡沒有 `category` 與顯示名稱。`validate.py` 在 Codex 專用檔案出現時失敗，避免重複又長回來。

其他規則：

- manifest 的 `name` 等於目錄名，`version`、`description` 必填。marketplace 項目的 `description` 與 manifest 一致
- 每個 plugin 寫 `version`，改了內容就升版，因為依 Claude Code 文件，有寫 `version` 時使用者只在版本號改變時收到更新

### 驗證

- `scripts/validate.py`：檢查 marketplace 列的本地 plugin 都存在、項目的 `description` 與 manifest 一致、manifest 的 `name` 等於目錄名且 `version`/`description` 必填、第三方項目的 `ref` 與 `sha` 擇一且 `sha` 是完整 40 位、Codex 專用的 marketplace 與 manifest 不存在、改了 plugin 有調版本、每個 skill 目錄都有含 `name` 與 `description` frontmatter 的 `SKILL.md`、`[[...]]`/相對連結沒有指向不存在的檔案
- `.github/workflows/validate.yml`(GitHub-hosted runner)：
  - 跑單元測試、`scripts/validate.py` 與 `claude plugin validate`，Claude Code 與 Codex 都裝最新版，不釘版本
  - 安裝測試：`claude plugin marketplace add` 指向這個 repo、`claude plugin install` 每個 plugin，確認依賴一起裝上、anatomy 載入為單一 skill。另一個 job 把全部 plugin 裝進 Codex，確認 Codex 讀得到 Claude Code 格式的 marketplace 與 manifest。依 env_setup `claude_code` role 的註解，這兩個指令不需要登入 Claude Code，所以能在 CI 跑。runner 本身是隔離環境，不需要 Docker。私有 repo 用 workflow 的 `GITHUB_TOKEN` 透過 HTTPS 存取
- 需要登入才能測的(例如請 Codex 回答問題的實測)，在本機 Docker 裡跑，見「工作原則」
- 本機 Docker 裡存取這個私有 repo 時走 HTTPS：用 `gh auth token` 取得 token，以環境變數傳進容器，讓容器內的 git 用它認證。不掛載 SSH key，token 也不寫進任何檔案

### 搬移時的調整

原則上照原樣搬，只做讓 skill 在新位置能運作的必要修改：

- 引用同組 skill 時若寫的是裸名稱(例如 `closing-a-plan`)，改成 `problem-router:closing-a-plan`，因為 plugin 裡的 skill 名稱會帶 plugin 前綴。Codex 用同一份 SKILL.md，不另外維護一份 Codex 版。已實測(2026-11-16，Docker、Codex CLI 0.165.0)：Codex 的 skill 清單也把 plugin 裡的 skill 列成 `plugin:skill`(例如 `alpha:vault-a`)，SKILL.md 裡寫帶前綴與不帶前綴的引用都能正確找到對應的 skill
- 刪除 `checking-drawio-diagrams/__pycache__/`
- 輔助腳本(`check-drawio-overlap.py`、`render-drawio.py`、`check-links.py`、`fmt-tables.py`、`pdf-rect.py`)本身不找自己的路徑，是 SKILL.md 用絕對路徑呼叫它們(`writing-obsidian-markdown/SKILL.md:59,226`、`linting-a-manual/SKILL.md:77`、`checking-drawio-diagrams/SKILL.md:15,39`)。搬進 plugin 後的路徑帶版本號，每次升版都會變，Codex 的位置也不同，所以 SKILL.md 改成「這個 skill 目錄下的 `<script>`」，不寫絕對路徑，也不用只有 Claude Code 才認得的變數。Claude Code 載入 skill 時會告訴模型它所在的目錄(`Base directory for this skill`)，Codex 的 skill 清單則附上每個 SKILL.md 的完整路徑(同一次實測確認)

## 第 3 項已做的決定(簡報 skill，供之後的設計文件沿用)

- 放在本 repo `winlab-addons` plugin 的 `winlab-slides` skill，不送 PR 進 NYCU-WinLab/marketplace，因為那邊只放實驗室共同的東西，討論流程與環境檢查屬於個人習慣
- 規則以 `academic:slides-lint` 的 `references/rules.md` 為唯一來源，skill 只引用不複製，刪掉舊的 §3
- deck 類型：報告、分鏡、主管(zyx 的 §3D)。教學 deck 拿掉
- 字級：報告 deck 內文 24 pt、架構圖 18 pt、zone 22 pt、引用 16 pt、標題 32 pt、封面與分段頁 36 pt。主管 deck 照 `tokens.json`，`tokens.json` 補上 16 與 22
- 從 zyx 合併：清洗過的 `template.pptx`、`rebase.py`、`tokens.json`+`lint_tokens.py`+`restyle.py`、標題不用破折號、規則來源改指 academic。沒改過的段落換成 zyx 精簡後的版本，改過的段落照同樣原則自己精簡
- 保留自己的 `builder.py`、§0 依賴檢查、§2 `plan.md` 規劃，並修好 `note` 與 `cite` 重疊
- 小圖示手寫 SVG 原生插入，結構照 python-pptx PR #1115(主 blip 與 `svgBlip` 都指向 SVG)，**不附 PNG 備援**。已在使用者的 PowerPoint 與 LibreOffice 26.2 確認可顯示。已知限制：PowerPoint 2016 不支援 SVG，Keynote 與 Google Slides 未驗證
- SVG 的寫法限制：顏色用 presentation attribute 設定(`fill="#0B5EA8"`、`stroke="#0B5EA8"`、`stroke-width="2"`)，這些是 SVG 元素的屬性，不是 CSS，所以照樣有顏色。凡是封閉的形狀都能填色：`rect`、`circle`、`ellipse`、`polygon`，以及用 `Z` 結尾的 `path`。不用的是 CSS(`<style>` 區塊、`style="..."` 屬性、`class`)與 `<text>`，因為 PowerPoint 與 LibreOffice 對它們的支援範圍不同，畫出來可能不一樣
- 場景插圖用 anatomy，`dependencies: ["anatomy"]`。Claude Code 上依賴不存在或被停用時，依賴它的 plugin 本身就不會載入，所以 skill 不必再檢查。是否保留檢查只取決於 Codex：Codex 能宣告依賴就拿掉檢查，不能就保留一個簡短的檢查。沒有 anatomy 時：真實存在的東西上網找照片(優先標明授權的來源，出處寫進引用帶)，否則畫示意圖
- 圖卡 renderer 先不寫進 `builder.py`
- 函式庫：繼續用 python-pptx 1.0.2(固定版本)，自己寫 SVG helper(主 blip 直接指向 SVG、同一份 SVG 去重、尺寸從 `viewBox` 算，還要補上插入 picture placeholder 的路徑)。不改用 power-pptx，因為它的 `add_svg_picture()` 一定附 PNG 備援，與上面的決定衝突。需要時從 power-pptx(MIT)移植個別片段並保留授權聲明，候選：SVG 判斷與去重、`_slide_remover.py`、`text/_linebreak.py`
- 行數估算：`builder.py` 現在用「總寬度 ÷ 可用寬度」無條件進位(`:364`、`:380`)，假設任何位置都能斷行，會低估英文(單字不可切)與中文(標點不可在行首)的行數。移植 power-pptx 的中日韓斷行規則改善這段，主管 deck 的固定大小卡片最需要
- 完成後 archive 舊的 winlab-pptx repo

## 第 2 項已做的決定

2026-11-19 定案，Claude Code 這邊是 env_setup #39，Codex 那邊另開一張：

- agf 與 acal 的 `docs/agents/manual.md` 寫死了 `check-links.py` 的路徑，這兩處不手動改，交給 `problem-router:upgrade-problem-router` 的遷移項目「skill 檔案的路徑」處理。agent-skills #23 的 phase 2 驗證測的正好是它找不找得到。原本的決定是刪副本之前先手動改，那時還沒有 `upgrade-problem-router`
- agf `docs/superpowers/plans/` 裡的同樣路徑是已完成計畫的歷史紀錄，不改
- `setup-problem-router` 補一句：寫進專案文件的 lint 指令不要包含 skill 的安裝路徑(已做)
- `claude_code_marketplaces` 裡 `claude-plugins-official` 要排在 `timsu92` 前面：沒先加入官方 marketplace 時，`problem-router` 能安裝但載入失敗，因為依賴裝不上(2026-11-16 Docker 實測)
- **私有 repo 的憑證**：Claude Code 執行 git 時關掉互動提示，只能用 credential helper 已經存好的憑證，光設 `GITHUB_TOKEN` 不夠，要透過 gh 的 helper。背景更新也是如此。所以標成 `private` 的 marketplace 先用 `git ls-remote` 探測，連不上 (還沒 `gh auth login`) 就跳過它與它的 plugin，並印出一行說明，role 不失敗。repo 之後改成 public，探測自然會通過
- **自動更新**：第三方 marketplace 預設關閉，CLI 也沒有對應的旗標，所以 role 在 `settings.json` 的 `extraKnownMarketplaces.<name>.autoUpdate` 寫 `true`。`timsu92` 與 `openai-codex` 都開
- **本機副本**：只存在作者的機器，不是 role 裝的，所以 role 不清理。plugin 裝好、確認載入之後，先把副本搬出 `~/.claude/skills`，避免驗證時叫到舊版。驗證迴圈跑完、確認自動更新真的拉到新版之後才刪。`winlab-pptx` 等第 3 項，`find-skills` 等取代它的 skill，這兩個先留著
- **Codex 那張要測的**：私有 marketplace 的加入與跳過、三個 plugin 與 `openai-curated` 的兩個依賴、anatomy 的 symlink、Codex 的 skill 清單真的列出這些 skill (用 `codex exec` 在 Docker 問)，以及版本變了 role 會重新 `codex plugin add`、沒變時 `changed=0`。Codex 不會自己更新外部 plugin，所以更新是 role 的行為，不必問 Codex

## 文末待辦(之後各自處理)

- `setup-problem-router` 問使用者 manual 要不要用 Obsidian，要的話建 `.obsidian/`
- `linting-a-manual` 依 manual 目錄有沒有 `.obsidian/` 決定是否執行 Obsidian 專屬檢查(錨點、`obsidian_attachment/`)
- 自己寫一個取代 find-skills 的 skill，見下一節
- env_setup 的 CLAUDE.md 加入安裝第三方 skill 的規則，依優先順序：
  1. 已在加入的 marketplace 裡：在 `claude_code_plugins` 加一行
  2. 它自己有 marketplace：在 `claude_code_marketplaces` 與 `claude_code_plugins` 各加一行
  3. 一般的 skill repo：列進 `agent-skills` 的 marketplace，用 HTTPS 的 `url` source，再用 `check_third_party.py --track` 決定寫 `ref` 還是 `sha`(見「第三方項目的更新」)
  4. 安裝後需要額外步驟(例如 hung-yi-lee 要跑 `uv sync`)：在 role 裡用 git clone 安裝
  
  不用 `npx skills add`

### 取代 find-skills 的 skill

**為什麼要寫**：使用者平常沒在用 find-skills，原因是常常沒想到要去找 skill。find-skills 做兩件事：一是觸發，它的 description 包含「how do I do X」「有沒有 skill 可以…」這類一般問句，所以會在使用者沒想到時主動出現；二是搜尋與安裝，叫 agent 跑 `npx skills find`/`npx skills add`。第二件事 agent 不用它也做得到，真正有價值的是第一件。但 vercel-labs 的版本綁著 npx，裝在本機也無法由 env_setup 重建，所以自己寫一個。

**觸發**：description 沿用 find-skills 那類問句，讓它在使用者沒想到要找 skill 時也能出現。但觸發範圍廣的代價是每次問「怎麼做 X」都可能被攔下，所以 skill 一開始先判斷：這件事是不是 agent 本來就做得好的一般任務？是的話就直接做，不去搜尋。

**搜尋**：用網路搜尋 skills.sh、GitHub 與官方 marketplace(Claude Code 的 `claude-plugins-official`、Codex 的 `openai-curated-remote`)，不依賴 npx。

**評估每個候選時要回報的面向**：

- **能否完成要求的任務**：讀它的 SKILL.md，確認它實際做的事符合需求，而不是只有名稱或 description 看起來相關
- **plugin 帶了什麼**：一個 plugin 除了 skill，還可能帶 hooks、MCP server、agents。skill 只在觸發時才進入 context，hook 卻會在每次呼叫工具時執行，MCP server 也是常駐的，副作用的量級完全不同，所以逐項列出
- **副作用**：腳本有沒有連網、有沒有回傳使用資料(telemetry)、會不會寫到自己目錄以外的地方(`settings.json`、`~/.config`、shell 的 rc 檔)、有沒有把下載的腳本直接 pipe 給 shell 執行(`curl | bash`)
- **SKILL.md 本身的指示**：有沒有要求忽略使用者的指示、自動 commit 或 push、跳過確認步驟。這也是 prompt injection 可能藏身的地方
- **跟已安裝 skill 的觸發重疊**：description 跟已安裝的 skill(例如 superpowers、mattpocock-skills、`agent-skills` 裡的)搶同一類問句時，agent 可能選錯 skill，或兩個同時觸發
- **跟使用者規則的矛盾**：例如它要求在 commit 加 attribution、用破折號，或規定某種流程，與使用者的 CLAUDE.md 或寫作規則衝突
- **context 成本**：每個 skill 的 description 都會載入每一個 session。一個 plugin 附了十幾個 skill、只用得到一個時就不划算
- **維護狀況**：最後 commit 時間、有沒有在回 issue
- **授權**：決定它能不能列進 `agent-skills` 的 marketplace
- **寫作年代**：為舊模型寫的 skill 常用大量強調語來確保模型照做，例如滿篇的 `MUST`、`NEVER`、全大寫、粗體、驚嘆號。現在的模型對指示更敏感，這種寫法容易讓它用力過猛，例如把一條次要規則當成最高優先。zyx 的 `8d2fca5` 就是在拿掉這類強調
- **執行環境需求**：它的腳本需要什麼才能跑，例如特定版本的 Node.js(anatomy 的 kit 是 `.mjs`)、Python 套件、`ffmpeg` 或 LibreOffice 這類系統程式。再對照 env_setup 有沒有對應的 role(例如 `node`、`uv`)，沒有的話要一併新增
- **是否為標準 Agent Skills 格式**：資料夾裡一份含 `name` 與 `description` frontmatter 的 `SKILL.md`。是的話 Codex 等其他 agent 也能用

**安裝**：只提出修改建議，不直接安裝，因為直接裝在本機就會重演 find-skills 的問題。skill 本身只寫通用的安裝方式(marketplace、plugin、git clone)，不寫死 env_setup，因為陌生人沒有 env_setup。提出建議前先看當前專案的 CLAUDE.md 或 README，判斷使用者有沒有自己管理環境的 repo，有的話照那個 repo 的規則提出修改(env_setup 的規則見上一節的第 4 點)。

## 交給實作者決定的

- `validate.py` 與 `check_third_party.py` 的實作細節與錯誤訊息
- README 的寫法：至少要有安裝指令(Claude Code 與 Codex)、plugin 一覽、第三方項目的來源與授權
