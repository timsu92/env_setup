# Claude Code zsh completion

## Intent

`claude <TAB>` 補不出任何東西，因為 Claude Code(2.1.326)沒有 `completion` 子指令，`zsh-users/zsh-completions` 和 oh-my-zsh 也都沒有 `_claude`。想要有指令、option 和動態值(session ID、MCP server、plugin、agent)的補全。

## Goals

- `claude` 和 `claude-screen`(`claude` 這個 alias 實際指向的 launcher)按 TAB 都有補全
- 補全跟著 Claude Code 版本更新，不用自己維護

## Non-goals

- 自己寫或產生 `_claude`
- bash/fish 補全

## Anti-goals

- 補全在 TAB 時執行 `claude`、連網或寫入 `~/.claude`
- zplug role 和 claude_code role 互相依賴

## Approaches

1. **zplug 載入 wbingli/zsh-claudecode-completion(採用)**：每天用 GitHub Action 對新版 CLI 更新，2026-11-17 比對 2.1.326 的 `--help`，option 和子指令沒有缺漏。更新跟著 `zplug update` 走
2. **`ansible.builtin.git` 固定 1160054/claude-code-zsh-completion 的 tag**：有 `_claude.zh-TW`，但要自己寫 update script，而 CLI 每天自動更新，固定的版本很快就會落後
3. 自己解析 `claude --help`(像 `_claude-swap` 那樣)：`--help` 沒有 metavar 也沒有值的列舉，動態值補全也得自己寫，不划算

註冊位置另外比較過兩種：

- **寫在 `60-zplug-init.zsh`(採用)**：沒有 Claude Code 的機器也會多 clone 一個只有補全的 repo，但沒有其他影響，因為補全只在打 `claude` 時才會觸發。zplug role 既有的 `Install zplug plugins` task 和登入時的 `zplug check || zplug install` 會直接涵蓋它
- 由 claude_code role 的 6x snippet 註冊：`zplug check` 在 `60` 結尾就跑完，6x 才註冊的 plugin 不會被 clone，所以得把 check 移到 `95`，claude_code 還要多一個安裝 task

## Audit(2026-11-17, commit ee3e337)

- `_claude` 只讀 Claude 自己的檔案，外部指令只有 `jq`/`head`/`tail`/`sort`/`date`，不執行 `claude`、不連網、不寫檔
- `zsh-claudecode-completion.plugin.zsh` 會 `mkdir -p ~/.cache/zsh/completions`，並在來源較新時把 `_claude` 複製過去，這是唯一的寫入
- `.github/`、`.claude/` 只在作者的 CI 使用，不會在本機執行

## Design

- **`roles/zplug/files/interactive/60-zplug-init.zsh`**：在其他 plugin 旁加上 `zplug 'wbingli/zsh-claudecode-completion'`。不固定版本，因為 zplug 的其他 plugin 也沒有固定版本，而且補全要跟上每天自動更新的 CLI
- **`roles/claude_code/files/interactive/65-claude-screen.zsh`**：zsh 預設沒開 `complete_aliases`，會把 alias 展開成 `claude-screen` 再找補全，所以在 alias 旁加上 `compdef _claude claude-screen`。只在 alias 成立，而且 `zplug` 已載入時才執行。沒有 zplug 的機器上沒有 `_claude`，這時加上 `compdef` 反而會讓 TAB 報錯
- `compdef` 在 `95` 的 `compinit` 之前執行沒有問題，已用 `zsh -f` 確認 `compinit` 會保留既有的 `_comps`
- 不寫 `.update.zsh`，因為 `zplug update` 已經涵蓋更新
- README 的角色表不用改，因為 zplug(`zplug + plugin snippets`)和 claude_code 的描述仍然涵蓋這次改動
- `65-claude-screen.zsh` 的 guard 要寫成 `if`，不能用 `&&`，否則沒有 zplug 時檔案最後一個指令回傳 1，`source` 會被當成失敗(`tests/run` 的 `claude-launcher.zsh` 會抓到)

## Left to the builder

- 驗證方式：在 Docker 裡跑 zplug + claude_code，再用 `zpty` 或 `_complete_help` 確認 `claude-screen` 和 `claude` 都能拿到 `_claude`
