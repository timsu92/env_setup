# Completes `smart-compact`: status, exempt and unhold, and for the last two the sessions that
# `smart-compact __complete <subcommand>` offers (those the round on still waits for, and the held ones).
# After 95-zplug-load.zsh on purpose: its compinit may load a .zcompdump made before this
# mapping existed, and that replaces the whole _comps table.
# Skipped when smart-compact is not installed or compdef is not available, which would leave TAB with nothing to call.
if (( $+commands[smart-compact] && $+functions[compdef] )); then
  _smart-compact() {
    local -a candidates
    local line
    if (( CURRENT == 2 )); then
      candidates=(
        'status:list the Claude Code sessions'
        'exempt:stop the round of account switches from waiting for a session'
        'unhold:let go of a session whose compact is held back'
      )
      _describe -t commands 'smart-compact command' candidates
    elif (( CURRENT == 3 )) && [[ "$words[2]" == (exempt|unhold) ]]; then
      # a line is <token> TAB <description>; _describe splits on the first unescaped colon
      for line in ${(f)"$(command smart-compact __complete "$words[2]" 2>/dev/null)"}; do
        candidates+=("${${line%%$'\t'*}//:/\\:}:${line#*$'\t'}")
      done
      _describe -t sessions 'session' candidates
    fi
  }
  compdef _smart-compact smart-compact
fi
