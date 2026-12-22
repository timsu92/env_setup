# Run "$@" with root privileges: skip sudo entirely when already root (e.g.
# a Docker/devcontainer profile), otherwise require sudo to be available
# (WSL/PVE VM/LXC always have it, since setup_user needs it for
# provisioning in the first place).
_aptu_sudo() {
  emulate -L zsh
  if [[ "$EUID" -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    print -u2 "_aptu_sudo: need root privileges to run '$*' but sudo is unavailable"
    return 1
  fi
}

# aptu: update everything registered under ~/.config/zsh/update/*.update.zsh.
# Each *.update.zsh file performs its own update when sourced; see the
# per-role files under ~/.config/zsh/update/ for what's registered.
aptu() {
  emulate -L zsh
  local f
  typeset -a _aptu_errors
  for f in "${HOME}/.config/zsh/update/"*.update.zsh(N); do
    if ! source "$f"; then
      _aptu_errors+=("$f")
    fi
  done
  if (( ${#_aptu_errors[@]} )); then
    print -u2 "以下更新腳本執行失敗："
    printf '  %s\n' "${_aptu_errors[@]}" >&2
  fi
}

# Shared helper for *.update.zsh files that manage a git-cloned repo pinned
# by an Ansible role (via `version`/`refspec` on the `ansible.builtin.git`
# task). Only ever touches the local checkout — the Ansible role keeps
# whatever pin it has, so a future playbook re-run can reset a tag- or
# SHA-pinned repo back to that pin, undoing this update.
#
# Usage: _aptu_update_git_repo <repo_path> <display_name> <pin_style> [<branch>]
#   pin_style: tag  - track the latest tag (sorted by version)
#              head - track the latest commit on <branch> (or origin's
#                     default branch if <branch> is omitted)
#              sha  - same lookup as head; named separately because the
#                     role pins an exact commit rather than tracking HEAD,
#                     even though "newest commit on the branch it came from"
#                     is the same comparison
_aptu_update_git_repo() {
  emulate -L zsh
  local repo_path="$1" name="$2" pin_style="$3" branch="${4:-}"
  [[ -d "${repo_path}/.git" ]] || return 0

  local current_hash current
  current_hash="$(git -C "$repo_path" rev-parse --short HEAD 2>/dev/null)" || return 0
  current="$(git -C "$repo_path" log -1 --format='%h (%cd)' --date=short 2>/dev/null)"

  local target_hash
  case "$pin_style" in
    tag)
      target_hash="$(git -C "$repo_path" ls-remote --tags --sort=-v:refname origin 2>/dev/null | head -1 | awk '{print $1}')"
      ;;
    head | sha)
      [[ -n "$branch" ]] || branch="$(git -C "$repo_path" remote show origin 2>/dev/null | awk '/HEAD branch/ {print $NF}')"
      [[ -n "$branch" ]] || return 0
      target_hash="$(git -C "$repo_path" ls-remote origin "refs/heads/${branch}" 2>/dev/null | awk '{print $1}')"
      ;;
    *)
      print -u2 "_aptu_update_git_repo: unknown pin style '${pin_style}'"
      return 1
      ;;
  esac
  [[ -n "$target_hash" ]] || return 0
  [[ "$target_hash" == "${current_hash}"* ]] && return 0

  git -C "$repo_path" fetch --quiet --depth 1 origin "$target_hash" 2>/dev/null
  local target
  target="$(git -C "$repo_path" log -1 --format='%h (%cd)' --date=short "$target_hash" 2>/dev/null)"
  [[ -n "$target" ]] || return 0

  echo -n "${name} 在 ${repo_path}：${current} → ${target}，是否更新？[y/N] "
  if read -q; then
    echo
    git -C "$repo_path" checkout --quiet "$target_hash"
  else
    echo "\n略過 ${name}。"
  fi
}

# Shared helper for *.update.zsh files that install a tool from a GitHub
# release. Looks up the newest release tag, compares it with the one the
# caller has installed and asks before going on. It installs nothing itself:
# the caller does that when this returns 0. Like _aptu_update_git_repo it never
# changes the version an Ansible role pins.
#
# Usage: _aptu_update_github_release <owner/repo> <display_name> <current_tag>
#   Returns 0 and sets _aptu_release_tag to the newest tag when there is a
#   newer release and the user agrees. Returns 1 when already up to date, when
#   the lookup fails, or when the user declines.
_aptu_update_github_release() {
  emulate -L zsh
  local repo="$1" name="$2" current="$3" latest
  unset _aptu_release_tag
  # The /releases/latest redirect needs neither the API nor a login, so it has
  # no rate limit.
  latest="$(curl -fsSI -o /dev/null -w '%{redirect_url}' "https://github.com/${repo}/releases/latest" 2>/dev/null)"
  latest="${latest##*/tag/}"
  [[ -n "$latest" && "$latest" != */* ]] || return 1
  [[ "$latest" == "$current" ]] && return 1

  echo -n "${name}：${current} → ${latest}，是否更新？[y/N] "
  if read -q; then
    echo
    typeset -g _aptu_release_tag="$latest"
    return 0
  fi
  echo "\n略過 ${name}。"
  return 1
}

# Download one asset of a GitHub release and check it against the sha256
# GitHub records for the asset. Refuses the file when GitHub has no digest for
# it (releases from before GitHub started recording one, or assets hosted
# elsewhere), because then nothing proves it is the published file. The API
# allows 60 unauthenticated requests per hour per IP.
#
# Usage: _aptu_download_github_asset <owner/repo> <tag> <asset_name> <dest>
_aptu_download_github_asset() {
  emulate -L zsh
  local repo="$1" tag="$2" asset="$3" dest="$4" digest
  if ! command -v python3 >/dev/null 2>&1; then
    print -u2 "_aptu_download_github_asset: 需要 python3 解析 GitHub API"
    return 1
  fi
  digest="$(curl -fsS "https://api.github.com/repos/${repo}/releases/tags/${tag}" 2>/dev/null \
    | python3 -I -c '
import json, sys
for a in json.load(sys.stdin)["assets"]:
    if a["name"] == sys.argv[1]:
        print((a.get("digest") or "").removeprefix("sha256:"))' "$asset" 2>/dev/null)"
  if [[ -z "$digest" ]]; then
    print -u2 "${repo} ${tag} 的 ${asset} 查不到 sha256 (沒有 digest 或 API 查詢失敗)，不安裝"
    return 1
  fi
  curl -fsSL -o "$dest" "https://github.com/${repo}/releases/download/${tag}/${asset}" || return 1
  if ! print -r -- "${digest}  ${dest}" | sha256sum -c >/dev/null 2>&1; then
    print -u2 "${asset} 的 sha256 與 GitHub 記錄的不符，不安裝"
    return 1
  fi
}
