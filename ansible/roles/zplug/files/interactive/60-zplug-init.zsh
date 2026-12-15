source ~/.zplug/init.zsh

# Run a command with group/other write masked off (umask |= 022), then restore the
# caller's umask. A stricter umask such as 077 is kept as is.
# Directories created while zplug installs or loads plugins (e.g. the
# `completions` cache dir that zsh-claudecode-completion and oh-my-zsh `mkdir -p`
# on first load) get their mode from the umask of the shell that runs them. Under
# a umask such as 0000 (VS Code Dev Containers runs its server and terminals that
# way) they come out world-writable, and `compinit`/`compaudit` then asks
# "insecure directories ... continue [y] or abort [n]?" on every new shell.
# The `always` block restores the umask even if the command fails.
_zplug_run_umask_022() {
  local prev_umask
  prev_umask=$(umask)
  {
    umask $(( [##8] 8#$prev_umask | 8#022 ))
    "$@"
  } always {
    umask "$prev_umask"
  }
}

zplug 'zplug/zplug',                                hook-build:'zplug --self-manage'
zplug 'zsh-users/zsh-completions'
zplug 'zsh-users/zsh-autosuggestions'
zplug 'plugins/command-not-found',                  from:oh-my-zsh
zplug 'zdharma-continuum/fast-syntax-highlighting', use:'fast-syntax-highlighting.plugin.zsh'
zplug 'plugins/gitfast',                            from:oh-my-zsh
zplug 'plugins/git-auto-fetch',                     from:oh-my-zsh
if [[ -n "${ZPLUG_SKIP_PROMPT:-}" ]]; then
  # During Ansible deployment, skip hook-build: the timeout watcher it spawns
  # gets SIGHUP'd when the script session closes, leaving job.lock permanently.
  # Vim plugin installation is handled by the dedicated Ansible task instead.
  zplug 'timsu92/vimrc', use:'dummy.file', at:'main'
else
  zplug 'timsu92/vimrc', use:'dummy.file', at:'main', hook-build:'zsh $ZPLUG_REPOS/timsu92/vimrc/install.sh >/dev/null'
fi
zplug 'timsu92/ee65b1285ae128ba91d88ce972c91a95',   from:gist, as:command, use:'mosh-ssh-bridge.bash'
zplug 'timsu92/ba3c31cd48d5a384cf5844a1329779c1',   from:gist, as:command, use:'rs'
zplug 'wbingli/zsh-claudecode-completion'

# If ZPLUG_SKIP_PROMPT is set (by Ansible), skip the prompt and install directly.
# Otherwise, prompt the user interactively (normal login behavior).
if [[ -n "${ZPLUG_SKIP_PROMPT:-}" ]]; then
	# (zplug check --verbose || zplug install) 2>&1 | grep -v 'pipe syntax is deprecated' || true
	zplug check --verbose || _zplug_run_umask_022 zplug install
else
	if ! zplug check --verbose; then
		printf "Install zplug ? [y/N]: "
		if read -q; then
			echo; _zplug_run_umask_022 zplug install
		fi
	fi
fi
