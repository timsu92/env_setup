# Personal Environment Setup

A modular, idempotent provisioning project for my personal environments using Ansible.

## Supported targets

| Target | Execution model | Profile |
|--------|-----------------|---------|
| WSL daily driver | Ansible local | `vm-daily-wsl` |
| Proxmox VM (base) | Ansible push (SSH) | `vm-pve` |
| Proxmox VM (full) | Ansible push (SSH) | `vm-daily-pve` |
| Proxmox LXC | Ansible push (SSH) | `lxc-pve` |
| Docker container | Ansible local | `container` |
| Devcontainer | Ansible local | `devcontainer` |

---

## Architecture

```
ansible/
├─ ansible.cfg               # Ansible configuration
├─ .ansible-lint             # Ansible-lint configuration
├─ playbook_vars/
│  └─ local.yml              # shared vars for local execution profiles
├─ inventory/
│  ├─ local.yml.example      # template for localhost (WSL / container / devcontainer); copied to git-ignored local.yml
│  ├─ pve_hosts.yml.example  # template for remote PVE hosts
│  └─ group_vars/            # inventory-scoped group variables
├─ playbooks/                # profiles (one per target environment)
└─ roles/                    # reusable capability roles

utils/
├─ common.sh                 # shared bash helpers for bin/setup-*
└─ locale.sh                 # UTF-8 locale detection/generation

bin/
├─ setup-vm                  # WSL or Proxmox VM entrypoint
├─ setup-lxc                 # Proxmox LXC entrypoint
├─ setup-container           # Docker container entrypoint
└─ setup-devcontainer        # Devcontainer entrypoint
```

### Profiles

Profiles are top-level Ansible playbooks that represent a complete target environment. They compose roles in a clear, intentional order.

### Roles

Roles implement individual capabilities. Each role encapsulates everything needed for one tool or service: installation, configuration, and post-install actions.

#### Infrastructure and environment setup

| Role | Description |
|------|-------------|
| `common_base` | apt update + upgrade |
| `apt_cacher_ng` | apt-cacher-ng proxy auto-detection |
| `apt_nycu_mirror` | NYCU apt mirror (Ubuntu + Debian) |
| `curl_or_wget` | curl/wget bootstrap dependency |
| `locale_term_env` | locale + terminal environment variables |
| `pve_cloud_init_dns` | Proxmox cloud-init DNS override |
| `zsh_config_dirs` | zsh config directory scaffolding |

#### Tools and services

| Role | Description |
|------|-------------|
| `git` | git + global config |
| `tmux` | terminal multiplexer |
| `screen` | GNU screen + managed `~/.screenrc` block |
| `zsh` | zsh core + modular loader |
| `nvm` | nvm install + zsh nvm snippets |
| `node` | Node.js install via nvm |
| `uv` | uv installer + shell completions |
| `go` | Go toolchain from the official tarball (pinned version + sha256) + PATH snippet |
| `bun` | bun installer + PATH/completion snippets |
| `zplug` | zplug + plugin snippets |
| `starship` | starship + prompt snippet |
| `docker_rootful` | Docker Engine (rootful) |
| `docker_rootless` | Docker Engine (rootless mode) |
| `wireguard_client` | WireGuard client config deployment + key output for server peer |
| `nfs_client` | NFS client |
| `dns_over_tls` | systemd-resolved DNS-over-TLS |
| `wsl_my_documents` | ~/documents → Windows Documents symlink |
| `proxmox_guest` | qemu-guest-agent + user creation |
| `sshd` | SSH server hardening + config |

#### Applications

| Role | Description |
|------|-------------|
| `vim` | vim editor |
| `helm` | Helm (k8s package manager) |
| `xpra` | Xpra remote desktop, plus handlers that make links and files opened inside an xpra session (web, images, PDF, audio/video from VLC's supported list) open on the xpra client. They only apply when `XDG_CURRENT_DESKTOP=Xpra`, so a local desktop session is unaffected. Also runs a gnome-keyring of its own in each xpra session (own control and data directory, so it does not clash with the keyring on the systemd session bus) |
| `fonts` | Noto CJK and Noto Color Emoji from the distribution, plus JetBrainsMono Nerd Font (Regular, Bold, Italic, BoldItalic, Thin, ThinItalic) from the nerd-fonts GitHub release (pinned version + sha256) in `/usr/local/share/fonts`. Writes a per-user fontconfig that makes JetBrainsMono the default monospace font and puts Traditional Chinese (Noto CJK TC) first for CJK fallback. `aptu` can update the Nerd Font, checking the sha256 GitHub records for the release asset. Supports Ubuntu, Debian and Alpine. Used by `vm-daily-pve` only |
| `chewing_0c` | 0c (靈犀注音) input method on fcitx5, installed through its own `0c-update`, settings deployed as `settings.json`. Skipped unless Ubuntu >=24.04 / Debian >=13 on amd64 with a non-root `setup_user` (the installer refuses root) |
| `pigz` | pigz (parallel gzip) |
| `fzf` | fzf fuzzy finder |
| `github_cli` | GitHub CLI (gh) + the `gh stack` extension (GitHub Stacked PRs) |
| `htop` | htop process viewer |
| `claude_desktop` | Claude Desktop (beta) from Anthropic's apt repository, plus `kvm` group membership for `setup_user` so Cowork can open `/dev/vhost-vsock`. Skipped unless Ubuntu >= 22.04 / Debian >= 12 on amd64 or arm64. Used by `vm-daily-pve` only |
| `claude_code` | Claude Code + plugins (with the `prismantis` renderer's settings filled in where a machine has none; a value changed on a machine is kept and reported), skills, hooks (including smart compact, which compacts before switching accounts; `/smart-compact-pause` to hold off the compact, `/smart-compact-resume` to clear pause, skip and suppress and recompute, `/smart-compact-skip` to call off planned switches for the rest of the window and keep every account switch from waiting for or nudging the session, `smart-compact exempt` to keep the waiting account switch from waiting for a session, `smart-compact unhold` to let go of a held one, `smart-compact status` to list the sessions on the machine and, while an account switch is waiting, what it waits for, and a zsh completion for these commands), a `claude` launcher that opens interactive sessions in a tmux session on the default server (Ctrl+Z suspends back to the shell and `fg` resumes; after a detach, `tmux ls` lists it and `tmux attach -t <name>` reattaches), MCP servers and the Codex CLI (for the `codex` plugin), plus the AppArmor profile Codex's sandbox needs on Ubuntu >= 24.04 and the config that lets Codex read `CLAUDE.md` |

---

## How to run

The local profiles (WSL, Docker container, devcontainer) read
`ansible/inventory/local.yml`, which is git-ignored. `bin/setup-*` create it
from `local.yml.example` when it is missing, so it only needs to be copied by
hand to set optional variables such as `claude_code_sonarqube_token`.

### WSL daily driver (local)

```bash
# 1. (Optional) Copy and configure inventory
#    Only needed to let Ansible manage the SonarQube token; if the file is
#    missing, bin/setup-vm creates it from the example automatically.
cp ansible/inventory/local.yml.example ansible/inventory/local.yml
# Edit and set claude_code_sonarqube_token under 'localhost', then:
chmod 600 ansible/inventory/local.yml

# 2. Provision
bin/setup-vm
# or explicitly:
bin/setup-vm --profile wsl
```

### Proxmox VM

**Prerequisites**: the target VM needs `openssh-server` running, an SSH
public key installed for the login user (`ansible_user` in `pve_hosts.yml`)
, and `python3` available (installed by default on Ubuntu
24.04; otherwise `apt install python3`). Cloud-init or manual setup can
inject the key — no bootstrap script is needed beyond ensuring
connectivity from the controller.

```bash
# 1. Copy and configure inventory
cp ansible/inventory/pve_hosts.yml.example ansible/inventory/pve_hosts.yml
# Edit and add your VM under the 'vm' group

# 2. Resend hostname to DNS server if needed (optional, only if ansible_host is a resolvable hostname that needs to be updated in DNS)
# Mostly, VMs use systemd-networkd with DHCP, so the command below is usable
# Run the command on the VM itself:
sudo networkctl reconfigure eth0

# 3. Base setup
bin/setup-vm --host pve-vm-01

# 4. Full daily-driver setup
bin/setup-vm --host pve-vm-01 --profile pve-daily

# Several VMs in one run: comma-separated, every name must be in the 'vm' group
bin/setup-vm --host pve-vm-01,pve-vm-02 --profile pve-daily
```

### Proxmox LXC

**Prerequisite**: in the Proxmox WebUI, give the container's `root` account
an SSH public key when creating it (the password field alone is not
enough — provisioning connects over SSH as `root`). Proxmox only ever
provisions `root`; see "Key variables" below for how `setup_user` gets
configured from there.

```bash
# 1. Copy and configure inventory
cp ansible/inventory/pve_hosts.yml.example ansible/inventory/pve_hosts.yml
# Edit and add your LXC under the 'lxc' group

# 2. Provision
bin/setup-lxc --host pve-lxc-01

# Several LXCs in one run: comma-separated, every name must be in the 'lxc' group
bin/setup-lxc --host pve-lxc-01,pve-lxc-02
```

**Security note** — On LXC, provisioning runs as `root`. Afterwards, any SSH
key that can log in as `root` can also log in as `setup_user`, and
`setup_user` has passwordless `sudo`.

### Docker container

```bash
# Inside the container (from repo root):
bin/setup-container
```

### Devcontainer

```bash
# 1. (Optional) Copy and configure inventory
#    Only needed to let Ansible manage the SonarQube token; if the file is
#    missing, bin/setup-devcontainer creates it from the example automatically.
cp ansible/inventory/local.yml.example ansible/inventory/local.yml
# Edit and set claude_code_sonarqube_token under 'localhost', then:
chmod 600 ansible/inventory/local.yml

# 2. Inside the devcontainer:
bin/setup-devcontainer
```

Can also be invoked from a VS Code dotfiles repository's `install.sh`, or
called directly from a devcontainer lifecycle hook.

---

## Zsh Module Loading Model

The zsh setup is modular and split into two phases:

- `~/.zshenv` loads `~/.config/zsh/non-interactive/*.zsh(Non)`
- `~/.zshrc` (interactive shells only) loads `~/.config/zsh/interactive/*.zsh(Non)`

Loader behavior:

- Uses `Non` glob qualifier to keep numeric ascending order and safely skip when no files exist.
- Records failed module files and prints them to stderr after each phase.

Recommended ordering convention:

- `0x`: zsh core setup (must run first)
- `1x`: env vars and PATH
- `6x`: normal app/plugin setup
- `9x`: late hooks / final overrides

Examples in this repo:

- `00-zsh-core.zsh` in `interactive` for base shell settings
- `60-zplug-init.zsh` then `69-zplug-settings.zsh` for plugin manager init and plugin settings
- `95-zplug-load.zsh` for late zplug initialization to load all plugins

---

## Extending the project

### Adding a new role

1. Create `ansible/roles/<role_name>/tasks/main.yml`
2. Optionally add `defaults/main.yml`, `templates/`, `files/`, `handlers/main.yml`. `defaults/` can also be a `defaults/main/` directory when a long list belongs in its own file (every `.yml` in it is loaded, but it cannot coexist with `defaults/main.yml`, see `roles/xpra/defaults/main/`)
3. Add the role to relevant playbooks in `ansible/playbooks/`

### Adding a new profile

1. Create `ansible/playbooks/<profile-name>.yml`
2. Choose a named inventory group for the target environment
3. List roles in execution order
4. Add a corresponding entry to `bin/` if needed

---

## Key variables

Defined in `ansible/inventory/group_vars/all.yml`, overridable per group or host:

| Variable | Default | Description |
|----------|---------|-------------|
| `setup_user` | current user | User whose dotfiles are configured |
| `setup_user_home` | `/home/<setup_user>` | Home directory |
| `git_user_name` | `timsu92` | git global user.name |
| `git_user_email` | `33785401+...` | git global user.email |

For PVE VM/LXC, `setup_user` is overridden to `tim` in `inventory/group_vars/vm.yml` and `inventory/group_vars/lxc.yml`.

For Proxmox push-model targets, `ansible_user` (set per host in
`pve_hosts.yml`) is a separate axis from `setup_user`: it is who Ansible
connects over SSH as, not who gets configured. LXC pins `ansible_user: root`
permanently (Proxmox provisions no other account); VM uses `setup_user`
directly since cloud-init already installs its key. See
`ansible/roles/proxmox_guest/tasks/login-access.yml` for how LXC grants
`setup_user` login access from `root`'s inherited key.

---

## Notes

- **WireGuard keys**: checkout `ansible/inventory/pve_hosts.yml.example` for example inventory vars needed to set up a WireGuard client.
- **SonarQube token** (optional): set `claude_code_sonarqube_token` in `ansible/inventory/pve_hosts.yml` (VM, LXC) or `ansible/inventory/local.yml` (WSL, devcontainer); see the matching `.example` file. When set, Ansible writes it to `~/.config/zsh/non-interactive/15-sonarqube-cli.zsh` (mode 0600); when unset, an empty stub is deployed there for you to fill in by hand, and is never overwritten. It must be a SonarQube *user* token (project and global tokens do not work). Run `chmod 600` on the inventory file once it holds a token.
