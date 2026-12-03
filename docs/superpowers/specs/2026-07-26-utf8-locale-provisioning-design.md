# UTF-8 locale provisioning (control-side + target-side)

## Problem

`starship.toml` renders multi-byte UTF-8 glyphs (`➜`, `…/`, `↔`, plus starship's built-in `git_status` symbols) directly into the zsh prompt. zsh's line editor (ZLE) has to recompute the on-screen width of that prompt on every redraw via libc `mbrtowc`/`wcwidth`, which are keyed off `LC_CTYPE` (driven by `LANG`). If `LANG` names a locale that was never `locale-gen`'d, glibc silently falls back to the `C` locale for that category, ZLE stops recognizing the multi-byte sequences as single wide characters, and prompt redraws corrupt (wrong cursor position, broken line-wrap, garbled redraws).

Two independent gaps currently allow this:

1. **Control side** (the machine actually running `ansible-playbook`): `container` and `devcontainer` bootstraps already ensure a valid UTF-8 locale via `utils/locale.sh` before invoking `ansible-playbook`. The WSL branch of `bin/setup-vm`, the pve/pve-daily branch of `bin/setup-vm`, and `bin/setup-lxc` do not — they invoke `ansible-playbook` with whatever locale the caller's shell happens to have. The push-model controller is always apt-based (Debian/Ubuntu), so the existing `utils/locale.sh` apt-based approach is valid for it too.
2. **Target side** (the machine that ends up running the interactive zsh/starship session): no role anywhere calls `locale-gen`. `locale_term_env`'s template does `export LANG="${LANG:-<ansible controller's LC_ALL fact>}"` — it only fires when `LANG` is unset, and even then never verifies the named locale actually exists on the target. Worse, an interactive session's `LANG` is very often stamped by something outside Ansible's control *after* provisioning finishes and *before* zsh's rc files run:
   - VS Code's integrated terminal forces `LANG=en_US.UTF-8` for any `docker exec` session into a devcontainer, bypassing PAM/`/etc/default/locale` entirely (`docker exec` never goes through PAM).
   - Debian/Ubuntu's default `sshd_config` ships `AcceptEnv LANG LC_*`, so an SSH client's own `LANG` (e.g. the user's laptop locale) gets injected into WSL/PVE-VM/LXC sessions the same way, ahead of any server-side default.

   `locale_term_env` is also currently only included in the `devcontainer` playbook — `lxc-pve.yml`, `vm-pve.yml`, and `vm-daily-wsl.yml` all deploy `starship` but never wire up any LANG-fixing role at all today.

## Goals

- Every `bin/setup-*` invocation runs `ansible-playbook` under a verified-valid UTF-8 locale.
- Every profile that deploys `starship` also guarantees, on the target, that a UTF-8 locale is actually generated and that the interactive zsh session ends up using a generated one — regardless of what an external client (VS Code, SSH) stamps into the session's `LANG` at connect time.
- No behavior change for `container.yml` (no zsh/starship there — out of scope, confirmed with the user).

## 1. Control side: shared locale resolution in `utils/locale.sh`

Extract the orchestration currently duplicated in `bootstrap/container/bootstrap.sh` and `bootstrap/devcontainer/bootstrap.sh` into one function:

```bash
# utils/locale.sh
ensure_ansible_utf8_locale() {
  ensure_locale_command
  if ! ansible_locale="$(get_valid_utf8_locale)"; then
    echo "Error: No valid UTF-8 locale found. Please ensure a UTF-8 locale is generated and available." >&2
    return 1
  fi
  echo "$ansible_locale"
}
```

- `bootstrap/container/bootstrap.sh` and `bootstrap/devcontainer/bootstrap.sh` call this instead of inlining the `get_valid_utf8_locale` + error-handling block. `devcontainer`'s bootstrap keeps its own extra VS Code-specific "make sure `en_US.UTF-8` exists" check layered on afterward — that's a real VS-Code-specific quirk (VS Code hardcodes `en_US.UTF-8` for its own terminal), not shared logic.
- `bin/setup-vm` (WSL branch **and** pve/pve-daily branch) and `bin/setup-lxc` gain a call to `ensure_ansible_utf8_locale`, sourcing `utils/locale.sh`, and wrap their `ansible-playbook` invocations in `LC_ALL="$ansible_locale"`. These have no locale handling today.

## 2. Target side: locale resolution + generation folded into `locale_term_env`

No new role. `locale_term_env` grows three concerns instead of one (LANG export, TERM export, locale resolution/generation):

**New tasks (run before the existing `templates/10-locale-term.zsh.j2` deploy task):**

1. **Discover** — `ansible.builtin.command: locale -a` (registered; `libc-bin` ships this on every Debian/Ubuntu system, no install needed), plus the target's own `ansible_facts['env']['LANG']`/`LC_ALL` gathered by Ansible's normal fact collection.
2. **Resolve** (set_fact `locale_term_env_resolved_locale`), in order:
   a. The target's current env locale, if it normalizes to a UTF-8 locale name **and** appears in `locale -a`'s output (case/dash-insensitive match — glibc's `locale -a` lists e.g. `en_US.utf8`, not `en_US.UTF-8`).
   b. Any existing UTF-8 locale already generated on the target (first `C.UTF-8`/`C.utf8`, then `en_US.UTF-8`/`en_us.utf8`, then any other UTF-8 locale in the list) — same preference order as `pick_utf8_locale_from_system()` in `utils/locale.sh`.
   c. Last resort: `apt: name=locales` (gated to only run when reaching this branch — mirrors `generate_en_us_utf8_locale()`'s own `apt_install_if_missing locales`), then `community.general.locale_gen: name=en_US.UTF-8` (already a required collection — `ansible/requirements.yml` pins `community.general>=7.0.0`).
3. **Apply system default** — `ansible.builtin.command: update-locale LANG={{ locale_term_env_resolved_locale }}` (writes `/etc/default/locale`). This does **not** by itself fix the interactive zsh/starship session in any profile (see Problem section — VS Code's `docker exec` and sshd's `AcceptEnv LANG LC_*` both bypass it), but it's still correct for non-interactive contexts (cron, systemd units, `sudo -i` without env forwarding) and it's the source-of-truth value the zsh check below falls back to.

**`templates/10-locale-term.zsh.j2` becomes:**

```zsh
if ! locale -a 2>/dev/null | <case/dash-insensitive match against current $LANG>; then
  export LANG="{{ locale_term_env_resolved_locale }}"
fi
export TERM="{{ locale_term_env_term }}"
```

At interactive shell startup, if `$LANG` is set to something that isn't actually generated on this machine (or is unset), override it with the Ansible-resolved, verified-generated value. If it's set to something that *is* actually generated (e.g. the user deliberately runs with `zh_TW.UTF-8` and it's present), leave it alone. This is the mechanism that actually closes the bug for every profile — not just devcontainer — because it runs at the moment the real session starts, after any client-side `LANG` injection has already happened.

The matching logic needs the same normalization as `utils/locale.sh`'s `normalize_locale_name`/`locale_exists` (strip `@modifier`, lowercase, tolerate `UTF-8` vs `utf8`). This can't be literally shared across bash/zsh/Ansible-YAML since each runs in a different language/context and at a different time (control-host provisioning time, target provisioning time, and every target interactive shell startup, respectively) — the three implementations must stay *algorithmically* consistent, which is called out here so it isn't mistaken for accidental duplication in review.

## 3. Dependency wiring

- `ansible/roles/starship/meta/main.yml` adds a dependency on `locale_term_env` (alongside the existing `zsh`).
- `ansible/roles/locale_term_env/meta/main.yml` keeps its existing dependency on `zsh_config_dirs`.

Because `starship` now depends on `locale_term_env`, every profile that deploys `starship` — `devcontainer.yml`, `lxc-pve.yml`, `vm-pve.yml`, `vm-daily-pve.yml` (via `vm-pve.yml`'s import), `vm-daily-wsl.yml` — automatically gets the locale-resolution-and-generation tasks pulled in via meta dependency, with no playbook role-list edits needed. `container.yml` has no `starship`, so it's unaffected.

## Out of scope

- `container.yml` / the plain Docker `container` profile (no zsh/starship — confirmed with user).
- Any change to which locale is *preferred* by the control-side `utils/locale.sh` logic (`get_valid_utf8_locale` picking order is unchanged; only newly reused, not modified).
- A generic cross-language locale-resolution library — the three implementations (bash, Ansible tasks, zsh) stay separate but must stay algorithmically consistent (see above).
