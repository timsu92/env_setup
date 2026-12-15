# `uv tool upgrade` does not ask, so look first with `uv tool list --outdated`
# and confirm. The Ansible role installs claude-swap unpinned and never upgrades
# it, so a later playbook run leaves whatever version this lands on.
command -v uv >/dev/null 2>&1 || return 0

local claude_swap_outdated
claude_swap_outdated="$(uv tool list --outdated 2>/dev/null | grep '^claude-swap ')" || return 0

print -r -- "claude-swap 有可用的更新：${claude_swap_outdated#claude-swap }"
echo -n "是否執行 uv tool upgrade claude-swap？[y/N] "
if read -q; then
  echo
  uv tool upgrade claude-swap || return $?
else
  echo
  return 0
fi

# The completion parses `claude-swap --help`, `run --help` (the shape every
# verb's own parser shares) and `list --json` at TAB time, so
# an upgrade that reshuffles either would silently leave it with no candidates.
# Run the same parser once here, in a subshell so its functions don't leak into
# this session, and say so if it comes back empty.
local claude_swap_comp="${HOME}/.config/zsh/completions/_claude-swap"
[[ -r $claude_swap_comp ]] || return 0
# The completion keeps each --help for the life of the shell, and the subshell
# below inherits that cache: empty it, so both read the upgraded claude-swap.
(( ${+_claude_swap_help_cache} )) && _claude_swap_help_cache=( )
if ! (
  source "$claude_swap_comp"
  typeset -a verbs opt_names sub_verbs
  typeset -A verb_desc verb_arg1 verb_arg2 opt_meta
  _claude_swap_parse_help
  (( ${verbs[(Ie)list]} && ${verbs[(Ie)switch]} && ${opt_names[(Ie)--json]} )) &&
    _claude_swap_parse_verb_help run &&
    (( ${opt_names[(Ie)--debug]} && ! ${opt_names[(Ie)--strategy]} )) &&
    command claude-swap list --json 2>/dev/null | python3 -I -c '
import json, sys
for a in json.load(sys.stdin)["accounts"]:
    a["number"], a["email"]
'
); then
  print -u2 "警告：claude-swap 升級後，zsh 補全解析 --help、run --help 或 list --json 失敗，補全可能失效。請更新 ~/.config/zsh/completions/_claude-swap 的解析邏輯"
fi
