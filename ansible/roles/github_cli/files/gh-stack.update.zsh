# `gh extension upgrade` upgrades in place but does not ask, so look first with
# --dry-run and confirm before the real upgrade. Unlike installing the extension,
# both need gh to be logged in (or GH_TOKEN set), so say so instead of skipping
# silently. The extension is not pinned by the Ansible role, so a later playbook
# run leaves whatever version this lands on.
command -v gh >/dev/null 2>&1 || return 0
[[ -e "${HOME}/.local/share/gh/extensions/gh-stack/manifest.yml" ]] || return 0

local gh_stack_status
gh_stack_status="$(gh extension upgrade --dry-run stack 2>&1)"
if [[ "$gh_stack_status" == *"gh auth login"* ]]; then
  print -r -- "gh stack 略過更新檢查：gh 尚未登入，請先執行 gh auth login"
  return 0
fi
[[ "$gh_stack_status" == *"would have upgraded"* ]] || return 0

print -r -- "gh stack 有可用的更新："
print -r -- "$gh_stack_status"
echo -n "是否執行 gh extension upgrade？[y/N] "
if read -q; then
  echo
  gh extension upgrade stack || return $?
else
  echo
fi
