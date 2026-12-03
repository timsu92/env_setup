# `aptu`: unified interactive update command

## Problem

Keeping a provisioned environment up to date today means remembering a different command per tool — `sudo apt update && sudo apt upgrade`, `zplug update`, `uv self update`, checking `snap refresh --list`, `git pull`-ing whichever third-party repos happen to be cloned on disk (`~/.fzf`, `~/vimrc`, the Claude Code skill repos) — or re-running the whole Ansible playbook, which is heavier than needed for routine updates and doesn't cover things Ansible deliberately pins to a fixed version.

There is no single place that answers "what needs updating on this machine, and will you let me update it?" interactively.

## Goals

- A single interactive `aptu` zsh command that walks every registered "thing that can be updated" on the machine and, for each one, either updates it directly or asks for confirmation first (depending on what that thing supports).
- Each updatable thing is defined by whichever Ansible role installs it, independently of the others — no central list to hand-maintain in the `zsh` role itself.
- The mechanism mirrors the existing `_load_zsh_modules` module-loader convention already used for `interactive/`/`non-interactive/` snippets (`ansible/roles/zsh/files/zshenv`), so it reads as "the same idea, a third directory" rather than a new pattern.
- Scope for this pass: only roles that are actually reachable by a profile that deploys the `zsh` role (`vm-pve`, `vm-daily-pve` (extends `vm-pve`), `vm-daily-wsl`, `lxc-pve`, `devcontainer`) and only roles that install something **not already covered by `common_base`'s apt upgrade**.

## 1. `aptu` entry point and directory

- `ansible/roles/zsh_config_dirs/tasks/main.yml`: add `{{ setup_user_home }}/.config/zsh/update` to the existing directory-creation loop. `zsh` role already depends on `zsh_config_dirs` (`ansible/roles/zsh/meta/main.yml`), so every profile that deploys `zsh` gets this directory for free — no other role list needs editing.
- New file `ansible/roles/zsh/files/interactive/99-aptu.zsh`, deployed the same way as the other numbered interactive snippets. Numbered `99` deliberately so it loads after every other interactive snippet — nothing in it depends on load order today, but it keeps "define shared machinery last" as the convention if that ever changes. Contains:
  1. The `aptu` function itself.
  2. The shared git-repo-update helper (see §3) — colocated here so every `<thing>.update.zsh` that needs it can just call it, rather than each git-based update script reimplementing the same commit-comparison-and-prompt logic.

```zsh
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
```

This mirrors `_load_zsh_modules`/`_report_zsh_module_errors` (`ansible/roles/zsh/files/zshenv`) on purpose: `(N)` nullglob so an empty/missing `update/` directory is a silent no-op, and a collected-and-reported list of scripts whose `source` itself failed (syntax error, an unhandled command failure inside the script) — distinct from a tool's own update command printing its own error to stderr, which already surfaces on its own without any extra handling.

## 2. `.update.zsh` file contract

- **Location**: `~/.config/zsh/update/<thing>.update.zsh`, deployed via `ansible.builtin.copy` from the owning role's `files/`, `mode: "0644"`. `0644` is sufficient (not `0755`) because `aptu` reaches these files with `source`, never direct execution.
- **Naming**: the filename names *what is being updated*, not the Ansible role that deploys it. A role may deploy more than one such file when it manages more than one independently-updatable thing (e.g. `common_base` deploys both `apt.update.zsh` and `snap.update.zsh`).
- **Execution model**: sourcing the file performs the update directly — top-level statements, not a named function the file defines and expects something else to call. This matches the existing `interactive/`/`non-interactive/` snippet convention (those files also just run at source time). Concretely, the `snap.update.zsh` example below drops the `_refresh_snap_packages () { ... }` wrapper from the original draft and inlines its body (and drops the now-meaningless `local` on `update_list`, since it's no longer inside a function).
- **Guard clause**: every file starts with an existence/availability check so it's a no-op on profiles that don't have that tool, since these files apply uniformly across every zsh-role profile regardless of which optional roles that profile actually includes:
  - CLI-based: `command -v zplug >/dev/null 2>&1 || return 0`
  - git-repo-based: `[[ -d "$HOME/.fzf/.git" ]] || return 0`

## 3. git-repo update semantics (shared helper in `99-aptu.zsh`)

Every git-cloned repo across the affected roles — regardless of how Ansible currently pins its version (`HEAD`, a tag, or an exact commit SHA) — behaves the same way in `aptu`, using one shared helper function defined in `99-aptu.zsh`:

1. Read the currently checked-out commit via `git log -1 --format='%h (%cd)' --date=short` (short hash — `git log`/`git rev-parse --short` resolution is sufficient, no need for the full 40-character SHA here).
2. Resolve the newest available upstream ref. The exact lookup differs by pin style and is an implementation detail of the helper (or a parameter to it) rather than a spec-level decision:
   - `HEAD`-pinned (e.g. `vimrc`): latest commit on the tracked default branch.
   - tag-pinned (e.g. `fzf`): latest tag.
   - SHA-pinned (e.g. `winlab-skills`, `hung-yi-lee-skill`): latest commit on whichever branch the pinned commit came from.
3. If the resolved upstream ref differs from the current commit, print `"<name> 在 <path>：<舊 commit>（<日期>） → <新 commit>（<日期>），是否更新？[y/N]"` and `read -q`; on yes, `git fetch` + `git checkout` to the new ref.
4. If they're equal, print nothing and return (no unnecessary noise on every `aptu` run).

**Important, deliberate trade-off (confirmed with user):** this only ever changes the local checkout. The corresponding Ansible role's `version`/`refspec` values stay exactly as they are in the repo. A future `bin/setup-vm`/`bin/setup-lxc`/etc. re-run can reset a tag- or SHA-pinned repo back to whatever the Ansible source still says, undoing a local `aptu` update. Each git-repo `.update.zsh` file that calls the shared helper carries a one-line comment noting this, so it's visible to anyone reading the deployed script or the role source later — not just recorded here.

## 4. Interaction style per update type

Carried over directly from the examples given during design:

| Type | Behavior |
|---|---|
| `apt` | No `-y` on `apt upgrade` → apt's own native interactive confirmation prompt. |
| `snap` | Custom: list pending refreshes, `read -q` before `sudo snap refresh`; disabled/superseded revisions removed afterward without a prompt. |
| `zplug`, `uv` | No "what would change" listing is available from the tool itself → just run the command directly, no extra prompt. |
| git-repo-based (`fzf`, `vimrc`, `winlab-skills`, `hung-yi-lee-skill`) | Shared helper prints old/new short commit + date, `read -q` confirms before updating. |
| `claude`, node/nvm, `starship` | Default to the `uv` treatment (run directly) unless the tool turns out to have its own meaningful "preview, then confirm" step — to be confirmed per-tool during implementation. |

## 5. Scope: role → deployed file(s)

Only roles reachable from a zsh-role profile, excluding anything `apt` already fully covers (e.g. `helm`, `github_cli`, both installed from an apt repository).

| Role | File(s) deployed | Update command / mechanism |
|---|---|---|
| `common_base` | `apt.update.zsh` | `sudo apt update && sudo apt upgrade && sudo apt autopurge -y` |
| `common_base` | `snap.update.zsh` | inlined `_refresh_snap_packages` body (list + confirm, then remove disabled revisions), guarded by `command -v snap` |
| `zplug` | `zplug.update.zsh` | `zplug update` |
| `uv` | `uv.update.zsh` | `uv self update` |
| `fzf` | `fzf.update.zsh` | shared git helper, tag-pin lookup |
| `vim` | `vimrc.update.zsh` | shared git helper, `HEAD`-pin lookup; guarded by repo directory existing — currently a no-op everywhere since every zsh-role profile sets `vim_profile: minimal`, which skips the vimrc clone, but kept so it activates automatically if a profile ever switches to `full` |
| `node` / `nvm` | TBD | nvm has no first-class self-update command upstream; exact mechanism (re-run install script vs. `git -C ~/.nvm pull`) and the node-version-bump command are implementation-time research, not a spec-level decision |
| `starship` | TBD | no documented self-update subcommand as of design time; likely re-running the official `curl \| sh` installer — confirm during implementation |
| `claude_code` | `claude.update.zsh`, `winlab-skills.update.zsh`, `hung-yi-lee-skill.update.zsh`; `claude-swap`/`rtk` TBD | `claude` binary: exact self-update command to confirm during implementation (candidate: `claude update`); the two skill repos use the shared git helper (SHA-pin lookup); `claude-swap` (installed via `uv tool install`) is likely `uv tool upgrade claude-swap`; whether `rtk` has its own update path is unresearched |

## Out of scope

- Any role not reachable from a zsh-role profile.
- Roles whose installed software is fully covered by `common_base`'s apt upgrade (`helm`, `github_cli`, and anything else installed from an apt/apt-like repository).
- Actually mutating the Ansible-pinned `version`/`refspec` for tag- or SHA-pinned git repos — `aptu` only ever touches the local checkout (see §3's trade-off).
- Any role not listed in §5 — if something new needs an update script later, it follows the same `<thing>.update.zsh` contract from §2.
