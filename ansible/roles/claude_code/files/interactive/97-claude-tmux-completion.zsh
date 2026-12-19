# Completion expands the `claude` alias (65-claude-tmux.zsh) first and then looks up
# `claude-tmux`, so let it complete like `claude` (_claude, from 60-zplug-init.zsh).
# After 95-zplug-load.zsh on purpose: its compinit may load a .zcompdump made before this
# mapping existed, and that replaces the whole _comps table.
# Skipped when nothing completes `claude`, which would leave TAB with nothing to call.
if (( $+commands[claude-tmux] && $+_comps[claude] )); then
  compdef claude-tmux=claude
fi
