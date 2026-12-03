# LXC identity model and `bootstrap/` consolidation

## Problem

Three entangled problems, all rooted in the same unstated assumption — that the
user who *connects* and the user being *configured* are the same person.

1. **A fresh Proxmox LXC has no way to become usable.** Proxmox only ever
   provisions `root` (the WebUI's SSH-pubkey and password fields both apply to
   `root`, and `root` is the only account that exists at first boot). The
   `proxmox_guest` role creates `setup_user`, but nothing ever gives that user a
   way in: no role calls `authorized_key` anywhere in the repo, the account is
   created passwd-locked, and the `sshd` role then deploys
   `PasswordAuthentication no`. `setup_user` is therefore unreachable over SSH
   and — despite being in the `sudo` group — cannot escalate, because `sudo`
   prompts for a password it does not have. Today the LXC only works because the
   key was installed by hand with `ssh-copy-id` at some point in the past.

2. **The two inventory files cannot be reconciled.** `pve_hosts.yml.example`
   says `ansible_user: root` for the `lxc` group while the real `pve_hosts.yml`
   says `ansible_user: tim`. Neither is wrong: the example describes day 0 of a
   fresh container, the real file describes the steady state after somebody
   manually bootstrapped it. They describe two different points in time, which
   is why keeping them in sync is impossible as written.

3. **Duplicate and dead user variables.** `proxmox_guest_new_username`
   (defaulted to `tim` in the role) and `setup_user` (set to `tim` in group
   vars) name the same account through two independent paths. Worse,
   `group_vars/{vm,lxc}.yml` set `proxmox_new_username` and
   `proxmox_new_user_shell` — both missing the `guest_` prefix, so neither is
   read by anything. The rename that introduced the prefix never updated the
   group vars, and the breakage was silent because the role simply kept using
   its own default.

A fourth problem was found while scoping the above: **`bootstrap/` is not a
prerequisite step, it is `bin/`'s implementation.** `bin/setup-container` and
`bin/setup-devcontainer` compute `setup_user`/`setup_user_home` from the caller
and then invoke `bootstrap/*/bootstrap.sh` with those as extra vars. The
dependency runs `bin/` → `bootstrap/`, not the "bootstrap first, then run
Ansible" order the READMEs describe. Both `bootstrap/*/README.md` files still
document invoking `bootstrap.sh` directly, which **skips the caller-resolution
step** and makes `setup_user` fall back to `root` — a documented path that
produces the wrong result.

## Goals

- A freshly created Proxmox LXC goes from "WebUI just finished" to "I can
  `ssh setup_user@host` and use it" with a single `bin/setup-lxc --host <h>`,
  with no manual step before or after.
- `pve_hosts.yml` and `pve_hosts.yml.example` differ only in secret values, not
  in structure.
- One variable names the account being configured.
- One entry point per target environment. `bootstrap/` ceases to exist.

## Non-goals

- Changing the VM flow. VM provisioning already connects as `setup_user` with a
  cloud-init-installed key; every change below is a no-op there.
- Reducing `setup_user`'s privileges. See "Security posture" — this design
  deliberately makes `setup_user` equivalent to `root` on the box.
- Splitting up `proxmox_guest` further. It also installs `vim` (duplicating the
  `vim` role) and `mosh`/`sudo` (arguably `common_base` material). Out of scope.
- Implementing the control-side locale work from the 2026-07-26 spec. See §8.

## 1. Identity model: two orthogonal axes

The fix is not a new variable — it is stating that the two existing variables
are independent, and writing that down where it can be seen.

| Axis | Variable | Defined in | LXC | VM | Meaning |
|---|---|---|---|---|---|
| Connection identity | `ansible_user` | `pve_hosts.yml` (per host) | `root` (fixed) | `tim` | who SSHes in *during* provisioning |
| Configured identity | `setup_user` | `group_vars/{lxc,vm}.yml` | `tim` | `tim` | who you use *after* provisioning |

These decouple because `ansible.cfg` already sets `become = True` /
`become_user = root` globally: the connection identity only needs to be able to
reach root, and every role behaves identically regardless of which account it
came in through.

**LXC pins `ansible_user: root` permanently.** It is the only identity that
holds both on day 0 (Proxmox provisions nothing else) and on the 100th re-run
(the `sshd` role's `PermitRootLogin prohibit-password` keeps key-based root
login working forever). This makes the inventory stateless and lets the example
and the real file finally agree.

### 1.1 Verified `become` behavior

`BECOME_ALLOW_SAME_USER` defaults to `False`, meaning Ansible **skips** become
when the target equals the connecting user. Confirmed experimentally by pointing
`ansible_become_exe` at a nonexistent path:

- `become_user` == connecting user → task succeeds; `sudo` is never executed.
- `become_user` != connecting user → task fails with
  `Premature end of stream waiting for become success`.

Two consequences:

- A fresh LXC without `sudo` installed can still run everything that becomes
  root, because connecting as root means become is skipped entirely.
- Tasks using `become_user: "{{ setup_user }}"` (root → tim) **do** require the
  `sudo` binary. `proxmox_guest` installs it, and must therefore stay ordered
  before every role that uses `become_user`. This is currently true by accident
  and will be recorded in a comment (§4).

Note this `sudo` requirement is Ansible's, for root → tim, and is unrelated to
the NOPASSWD sudoers file in §3.3 — root never needs a password to run `sudo`.
The sudoers file exists for the human logging in later.

## 2. Variable changes

| Variable | Action | Rationale |
|---|---|---|
| `proxmox_guest_new_username` | **remove**; role uses `setup_user` | When it differs from `setup_user`, `proxmox_guest` creates account A with sudo/groups while the other 31 roles configure account B — and the `zsh` role's `user` task creates B as a bare account with no groups. Two half-configured users; no useful behavior, only bugs. |
| `proxmox_new_username` (×2 group vars) | **remove** | Dead — missing the `guest_` prefix. Nothing left to feed once the above is gone. |
| `proxmox_new_user_shell` (×2 group vars) | **remove** | Dead and redundant — the login shell is set by `roles/zsh/tasks/main.yml`. |
| `proxmox_guest_new_user_groups` | **rename** to `proxmox_guest_user_groups` | The `new_` prefix referred to `proxmox_guest_new_username`; with that gone it points at nothing. |

No new variables, and specifically no `..._copy_keys` / `..._sudo_nopasswd`
toggles — every target of this repo wants both behaviors.

### 2.1 Consequence: `setup_user` becomes single-sourced

`group_vars/all.yml` defaults `setup_user: "{{ ansible_user_id }}"`. Under the
push model that fact is gathered *after* become, so it always resolves to
`root` — the `setup_user: tim` line in `group_vars/{lxc,vm}.yml` is not
"overriding a default", it is the only thing preventing a fallback to root.
Removing the indirection in §2 leaves exactly one line standing between correct
behavior and silently provisioning `/root`. §3.4 adds a guard.

## 3. `proxmox_guest` role changes

Following the repo's existing task-file splitting convention.

```
roles/proxmox_guest/tasks/
├─ main.yml           # setup_user guard + existing tasks + user creation
│                     # + include below
└─ login-access.yml   # new: key inheritance, NOPASSWD sudo
```

Task order in `main.yml`: the §3.4 guard runs first, unconditionally evaluated,
before anything is created.

### 3.1 Remove the error suppression

`main.yml` creates the user with `ignore_errors: true`, commented as handling
groups that "may not exist in LXC". That premise does not hold on Debian or
Ubuntu, and the suppression hides *every* error — including the account not
being created at all, which now matters because §3.2 depends on it existing.

Evidence that the groups always exist:

- `/usr/share/base-passwd/group.master` reserves all seven —
  `adm`=4, `dialout`=20, `sudo`=27, `audio`=29, `dip`=30, `video`=44,
  `plugdev`=46 (as well as the `cdrom`=24 and `floppy`=25 named in the current
  comment).
- `base-passwd` is `Essential=yes, Priority=required`, so it is present on every
  Debian/Ubuntu system including the most minimal LXC template.
- Its `postinst` runs `update-passwd`, which per its man page "updates all
  entries in the global system range (that is, 0–99)" — every GID above falls in
  that range, so installing the package *creates* the groups rather than merely
  shipping a reference list.
- Verified empirically in `debian:trixie`, `ubuntu:24.04` and `ubuntu:22.04`
  base images: all seven present, all with the conventional GIDs.

So drop the suppression and add nothing:

```yaml
- name: Create user {{ setup_user }}
  ansible.builtin.user:
    name: "{{ setup_user }}"
    create_home: true
    groups: "{{ proxmox_guest_user_groups }}"
    append: true
    state: present
```

**Do not add a "create the group if missing" loop.** It was considered and
rejected for two reasons. First, the path would never execute given the above.
Second, the safe-looking version is the dangerous one: `ansible.builtin.group`
with `system: true` passes `-r` to `groupadd`, which allocates from
`SYS_GID_MIN..SYS_GID_MAX` (101–999, since both are commented out in
`login.defs` and shadow's built-in defaults apply) counting *down* from 999 — so
a missing `plugdev` would be created as ~986, not 46. Pinning `gid:` to fix that
is worse still: `group_mod()` issues `groupmod -g` whenever an existing group's
GID differs from the one specified, which would silently renumber a system group
and orphan the ownership of every file already assigned to it.

If a group genuinely is missing on some future target, failing loudly is the
correct outcome.

### 3.2 Key inheritance

Included from `main.yml` under a single condition:

```yaml
- name: Grant login access to setup_user
  ansible.builtin.include_tasks: login-access.yml
  when: ansible_user != setup_user
```

The condition states a fact about knowledge, not about machine type: when we
connected as somebody else, we know nothing about whether `setup_user` can log
in or escalate. When they are the same user, both tasks are provably
unnecessary — the key we authenticated with is already in `setup_user`'s
`authorized_keys`, and become succeeded, so `setup_user` can already reach root.
This is preferred over `when: virtualization_type == 'lxc'` because it stays
correct for any future host that is provisioned through root.

The condition requires `ansible_user` to be defined. Both push-model groups set
it per host in `pve_hosts.yml`, and `proxmox_guest` is used by no other profile,
so this holds — but it is a real requirement on the inventory, not an incidental
one, and belongs in the example file's comments.

In `login-access.yml`:

```yaml
- name: Look up the connecting user's home directory
  ansible.builtin.getent:
    database: passwd
    key: "{{ ansible_user }}"

- name: Ensure the connecting user has authorized_keys to inherit
  ansible.builtin.stat:
    path: "{{ ansible_facts.getent_passwd[ansible_user][4] }}/.ssh/authorized_keys"
  register: proxmox_guest_connecting_keys

- name: Fail with an actionable message when there is no key to copy
  ansible.builtin.assert:
    that: proxmox_guest_connecting_keys.stat.exists
    fail_msg: >-
      User "{{ ansible_user }}" has no ~/.ssh/authorized_keys, so there is no
      key to grant user "{{ setup_user }}". However {{ setup_user }} would be
      set as public key login only. If there's no key here to copy, the
      provisioned user would have no way to log in. Add an SSH public key to
      the container for user "{{ ansible_user }}" and re-run.

- name: Read the connecting user's authorized_keys
  ansible.builtin.slurp:
    src: "{{ ansible_facts.getent_passwd[ansible_user][4] }}/.ssh/authorized_keys"
  register: proxmox_guest_inherited_keys

- name: Authorize those keys for {{ setup_user }}
  ansible.posix.authorized_key:
    user: "{{ setup_user }}"
    key: "{{ proxmox_guest_inherited_keys.content | b64decode }}"
    state: present
```

`ansible.posix.authorized_key` accepts a newline-separated block and manages
each key individually, so this is idempotent and additive — it never removes
keys the user added by other means. `ansible.posix` 2.1.0 is already installed.

The explicit `stat` + `assert` exists because creating an LXC with a password
but no SSH key is an easy mistake, and a bare `slurp` failure ("file not found")
would not point at the cause.

### 3.3 Passwordless sudo

The account is passwd-locked, so membership in the `sudo` group alone grants
nothing — `sudo` would prompt for a password that does not exist.

```yaml
- name: Grant passwordless sudo to {{ setup_user }}
  ansible.builtin.copy:
    dest: "/etc/sudoers.d/90-{{ setup_user }}"
    content: "{{ setup_user }} ALL=(ALL) NOPASSWD:ALL\n"
    owner: root
    group: root
    mode: "0440"
    validate: /usr/sbin/visudo -cf %s
```

`validate` prevents ever writing a sudoers file that would lock the account out
of escalation. This mirrors what cloud-init already does on the VM side
(`/etc/sudoers.d/90-cloud-init-users`), so the two targets end up equivalent.

### 3.4 `setup_user` guard

Guards against the §2.1 failure mode. Interactive operators get a prompt;
non-interactive runs abort.

**This lives at the top of `main.yml`, not in `login-access.yml`.** The latter
is included only when `ansible_user != setup_user`, so a `setup_user` that fell
back to `root` while connecting as `root` would skip the guard entirely — the
exact case it exists to catch. A guard cannot live inside the thing it guards.

Placing it in `proxmox_guest` also scopes it correctly: only the VM and LXC
profiles use that role. The local-model profiles legitimately run as `root`
inside a container, and are unaffected.

```yaml
- name: Confirm before configuring root's home directory
  ansible.builtin.pause:
    prompt: |
      setup_user resolved to 'root' — dotfiles and tooling would be installed
      into /root instead of a normal user account. Type 'yes' to continue
  register: proxmox_guest_root_confirm
  when: setup_user == 'root'

- name: Abort unless configuring root was explicitly confirmed
  ansible.builtin.assert:
    that: (proxmox_guest_root_confirm.user_input | default('')) | lower == 'yes'
    fail_msg: >-
      Aborted: setup_user is 'root'. Set setup_user in
      ansible/inventory/group_vars/<group>.yml.
  when: setup_user == 'root'
```

Verified behavior of `ansible.builtin.pause`:

| Context | `pause` | Combined with `assert` |
|---|---|---|
| Interactive TTY | waits for input | proceeds only on `yes` |
| Non-TTY (pipe, CI) | warns, does not wait, `user_input` is `""` | aborts |
| `--check --diff` | does not wait | aborts |

Non-interactive runs therefore fail safe rather than silently provisioning
`/root`.

## 4. `lxc-pve.yml`: two plays

A fresh LXC template has no `python3`, and `gather_facts` itself requires
`python3` — so the fix cannot live in `pre_tasks` of the existing play, since
fact gathering runs first. A separate leading play is required.

```yaml
- name: Ensure Python3 is in target LXC
  hosts: lxc
  gather_facts: false
  become: true
  tasks:
    - name: Ensure python3 is present
      ansible.builtin.raw: command -v python3 || (apt-get update -q && apt-get install -y python3)
      register: lxc_python_bootstrap
      changed_when: "'Setting up python3' in lxc_python_bootstrap.stdout"

- name: Provision Proxmox LXC
  hosts: lxc
  gather_facts: true
  become: true
  roles:
    # proxmox_guest installs sudo and creates setup_user; every role below uses
    # become_user: setup_user, which needs both. Do not reorder above it.
    ...
```

This fully replaces `bootstrap/proxmox-lxc/bootstrap.sh`. That script's other
job — checking SSH connectivity — is dropped: Ansible's own `UNREACHABLE` error
is clearer than a hand-rolled `ssh` probe.

Keeping this inside Ansible (rather than moving it into `bin/setup-lxc`) avoids
having to resolve the inventory alias back to connection details in shell, and
avoids a second source of truth for connection settings — the exact class of
drift this spec exists to remove.

## 5. Removing `bootstrap/`

### 5.1 Disposition

| Current | Destination |
|---|---|
| `proxmox-lxc/bootstrap.sh` — python3 check | §4 raw play |
| `proxmox-lxc/bootstrap.sh` — SSH check | dropped (Ansible's UNREACHABLE) |
| `proxmox-vm/README.md` | prerequisites merged into README's VM section |
| `container/bootstrap.sh` | merged into `bin/setup-container` |
| `devcontainer/bootstrap.sh` | merged into `bin/setup-devcontainer` |
| `container/README.md` | deleted — content is either duplicated in the main README or describes scripts that no longer exist |
| `devcontainer/README.md` | deleted, except one line: it can be invoked from a VS Code dotfiles repo's `install.sh` or a devcontainer lifecycle hook (rewritten to point at `bin/setup-devcontainer`) |

### 5.2 `utils/common.sh`

`resolve_home()` exists in three copies across `bin/`, as does the sudo
re-exec block. Extract, following the existing `utils/locale.sh` pattern:

| Function | Replaces |
|---|---|
| `resolve_home()` | three copies (which have already drifted in indentation) |
| `caller_ansible_vars()` | three copies of the `setup_user`/`setup_user_home` extra-var construction |
| `reexec_with_sudo()` | three copies of the privilege re-exec block |
| `ensure_ansible()` | the apt + pip install section of both container bootstraps |

`ensure_ansible()` is for `container`/`devcontainer` only, and this is dictated
by the execution model rather than being a choice: those run Ansible *on the
target itself* (local model), whereas LXC and VM are push model — the controller
runs Ansible and the target needs nothing but `python3`. The existing
`pip3 install --break-system-packages ansible` therefore stays scoped to
disposable containers, where it is appropriate.

`ensure_ansible()` gains an early return when `ansible-playbook` is already on
`PATH`, making re-runs inside a long-lived devcontainer fast. Accepted
trade-off: an already-installed but outdated Ansible will no longer be upgraded.

`bin/setup-container` and `bin/setup-devcontainer` become thin: source utils →
`ensure_ansible` → locale → `ansible-playbook`. The devcontainer keeps its extra
`en_US.UTF-8` generation step. Four separate entry points are retained — the
README's target table is organized by environment, and one command per
environment is worth more than saving a file.

### 5.3 Bug fixed in passing

`bin/setup-container` uses `CALLER_USER="$(id -un)"` where
`bin/setup-devcontainer` and `bin/setup-vm` use `"${SUDO_USER:-$(id -un)}"`.
Running `sudo bin/setup-container` — the natural thing to do, since the script
needs root anyway — resolves the caller to `root` and provisions `/root`
instead of the user's home. Unifying on the `SUDO_USER` form in
`caller_ansible_vars()` fixes it.

## 6. Documentation

| File | Change |
|---|---|
| `README.md` architecture tree | drop `bootstrap/`, add `utils/` |
| `README.md` LXC section | drop the bootstrap step; add the prerequisite that the Proxmox WebUI must be given an SSH pubkey for root; add the security note below |
| `README.md` VM section | absorb prerequisites from `bootstrap/proxmox-vm/README.md` |
| `README.md` devcontainer section | one line on invoking from a dotfiles `install.sh` / lifecycle hook |
| `README.md` key variables | add the `ansible_user` vs `setup_user` distinction from §1 |
| `README.md` notes | remove the `proxmox_guest` ignored-errors note (no longer true) |
| `pve_hosts.yml.example` + `pve_hosts.yml` | `lxc` group back to `ansible_user: root`, with a comment on why it is fixed |
| `playbooks/lxc-pve.yml` | comments from §4 |
| `roles/proxmox_guest/tasks/login-access.yml` | header comment explaining the include condition |
| `CLAUDE.md` | new "Identity model" section: the two axes, and the `proxmox_guest`-before-`become_user` ordering dependency |

Security note for the README's LXC section:

> **Security note** — On LXC, provisioning runs as `root`. Afterwards, any SSH
> key that can log in as `root` can also log in as `setup_user`, and
> `setup_user` has passwordless `sudo`.

Header comment for `login-access.yml`:

```yaml
# Grant login access to setup_user.
#
# Both tasks read from `ansible_user` — the account we actually connected as —
# never from a hardcoded name. On a fresh Proxmox LXC that happens to be root,
# because Proxmox provisions nothing else, but nothing here depends on that.
#
# Included only when `ansible_user != setup_user`, i.e. when we connected as
# somebody other than the user being configured. When they are the same user,
# both tasks are provably unnecessary:
#   - the key we authenticated with is already in setup_user's authorized_keys
#   - become succeeded, so setup_user can already escalate to root
```

## 7. Verification

No test suite exists; validation is lint, syntax check, and a real run.

1. `uv run ansible-lint` — clean. Watch for `no-changed-when` on the new `raw`
   task and `var-naming[no-role-prefix]` on the renamed group variable.
2. `ansible-playbook --syntax-check -i inventory/pve_hosts.yml playbooks/lxc-pve.yml`
3. `shellcheck bin/* utils/*.sh`
4. **Fresh LXC, the case this spec exists for.** The target container has never
   been provisioned and has `/root/.ssh/authorized_keys` in place.
   - `bin/setup-lxc --host <h>` completes.
   - `ssh <setup_user>@<h>` succeeds from the controller.
   - `sudo -n true` as `setup_user` succeeds.
   - Re-run `bin/setup-lxc --host <h>`; second run reports no changes for the
     user/key/sudoers tasks.
5. **VM regression** — `bin/setup-vm --host <h> --check --diff` shows
   `login-access.yml` skipped and no other behavioral change.
6. **Guard** — `bin/setup-lxc --host <h> -e setup_user=root` aborts rather than
   provisioning `/root`.
7. `bin/setup-devcontainer` still provisions the correct home directory, and
   `sudo bin/setup-container` now resolves the caller correctly (§5.3).

## 8. Relationship to the 2026-07-26 locale spec

`docs/superpowers/specs/2026-07-26-utf8-locale-provisioning-design.md` §1
("Control side") is **not yet implemented**: `utils/locale.sh` has no
`ensure_ansible_utf8_locale()`, both container bootstraps still call
`get_valid_utf8_locale()` inline, and `bin/setup-vm` / `bin/setup-lxc` still do
no locale handling at all.

That spec's §1 is written in terms of `bootstrap/container/bootstrap.sh` and
`bootstrap/devcontainer/bootstrap.sh`, which this spec deletes. This work moves
the locale calls verbatim into the corresponding `bin/setup-*` scripts without
changing behavior; the earlier spec's §1 remains valid in substance and needs
only its file paths updated to the new locations before being implemented.
Deliberately not merged here — it is an independent concern and would widen an
already broad change.
