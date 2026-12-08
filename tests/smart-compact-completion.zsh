#!/usr/bin/env zsh
# Tests 97-smart-compact-completion.zsh: `smart-compact` completes its subcommands and, for exempt and unhold,
# the sessions that `smart-compact __complete <subcommand>` offers. The mapping is made after compinit
# (95-zplug-load.zsh), so it must survive compinit loading a .zcompdump made before it existed. A stub
# smart-compact stands in for the command and a stub `_describe` records what the completion hands it, so
# nothing is cloned, no session is read and nothing touches the real home.
# ---- isolation header ----
TESTS_DIR="${0:A:h}"
ISO="$(mktemp -d)"
mkdir -p "$ISO/home" "$ISO/bin"
export HOME="$ISO/home" ZDOTDIR="$ISO/home"
# zplug exports fpath (`typeset -gx fpath`), so even `zsh -f` inherits the real ~/.zplug completions
unset FPATH
trap 'rm -rf "$ISO"' EXIT
# ---- end isolation header ----

SNIPPET="${TESTS_DIR:h}/ansible/roles/claude_code/files/interactive/97-smart-compact-completion.zsh"
# the stub prints $STUB_LINES (printf %b, so \t is a tab) for `__complete exempt`, one line for `__complete unhold`,
# nothing otherwise
cat > "$ISO/bin/smart-compact" <<'STUB'
#!/bin/sh
[ "$1" = __complete ] || exit 0
case "$2" in
  exempt) printf '%b\n' "$STUB_LINES" ;;
  unhold) printf 'held\theld (-)\n' ;;
esac
exit 0
STUB
chmod +x "$ISO/bin/smart-compact"

pass=0; fail=0
ok()  { echo "PASS $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1${2:+: $2}"; fail=$((fail + 1)); }
check() { [[ "$3" == "$2" ]] && ok "$1" || bad "$1" "expected '$2', got '$3'"; }

# A login-like sequence in a clean zsh: compinit (00), compinit again from a dump (zplug load), then 97.
#   $1 dump file read by the second compinit, $2 PATH prefix (or empty), $3 code run after 97
shell_run() {
  zsh -f -c "
    PATH=${2:+$2:}/usr/bin:/bin  # never a real smart-compact
    autoload -Uz compinit && compinit -d '$ISO/home/.zcompdump'
    compinit -d '$1'
    source '$SNIPPET' || print sourcing-failed
    $3
  " 2>&1
}
# $3 for the cases that call the completion: stub _describe, set the words, call it. $1 = CURRENT, $2 = words.
# _describe gets the name of the array as its last argument: print its elements one per line.
call_completion() {
  print -r -- "_describe() { local a=\${@[-1]}; print -rl -- \"\${(@P)a}\"; }; words=($2); CURRENT=$1; _smart-compact"
}

# A dump made before the mapping existed, the way the zplug role's install shell builds it.
stale="$ISO/stale.zcompdump"
shell_run "$stale" "" 'true' >/dev/null

out="$(shell_run "$stale" "$ISO/bin" 'print -r -- "${_comps[smart-compact]:-none}"')"
check "completion-mapped: smart-compact maps to _smart-compact after a stale dump" "_smart-compact" "$out"

out="$(shell_run "$ISO/fresh.zcompdump" "$ISO/bin" 'print -r -- "${_comps[smart-compact]:-none}"')"
check "completion-mapped: ... and with no dump yet" "_smart-compact" "$out"

out="$(shell_run "$stale" "" 'print -r -- "${_comps[smart-compact]:-none}|${+functions[_smart-compact]}"')"
check "completion-absent: no smart-compact, no mapping, nothing defined, sourcing succeeds" "none|0" "$out"

out="$(shell_run "$stale" "$ISO/bin" "$(call_completion 2 "smart-compact ''")")"
check "completion-subcommands: the first argument offers status, exempt and unhold" \
  "status exempt unhold" "$(print -r -- "$out" | sed 's/:.*//' | tr '\n' ' ' | sed 's/ $//')"

out="$(shell_run "$stale" "$ISO/bin" "$(call_completion 2 "smart-compact ''")")"
check "completion-subcommands-described: each has a description" "3" "$(print -r -- "$out" | grep -c '^[a-z]*:.\+')"

out="$(STUB_LINES='beta\tbeta (-)' shell_run "$stale" "$ISO/bin" "$(call_completion 3 "smart-compact exempt ''")")"
check "completion-sessions: the second argument of exempt offers what __complete prints" "beta:beta (-)" "$out"

out="$(STUB_LINES='beta\tbeta (-)' shell_run "$stale" "$ISO/bin" "$(call_completion 3 "smart-compact unhold ''")")"
check "completion-sessions-unhold: the second argument of unhold asks __complete unhold" "held:held (-)" "$out"

out="$(STUB_LINES='a:b\tproj (-)' shell_run "$stale" "$ISO/bin" "$(call_completion 3 "smart-compact exempt ''")")"
check "completion-colon-escaped: a colon in a token is escaped for _describe" 'a\:b:proj (-)' "$out"

out="$(STUB_LINES='a\\b:c\tproj (-)' shell_run "$stale" "$ISO/bin" "$(call_completion 3 "smart-compact exempt ''")")"
check "completion-backslash-escaped: a backslash in a token is doubled before the colon is escaped" 'a\\b\:c:proj (-)' "$out"

out="$(STUB_LINES='' shell_run "$stale" "$ISO/bin" "$(call_completion 3 "smart-compact exempt ''")")"
check "completion-sessions-none: no candidates, no error" "" "$out"

out="$(shell_run "$stale" "$ISO/bin" "$(call_completion 3 "smart-compact status ''")")"
check "completion-status-no-argument: status takes no session" "" "$out"

echo "$pass passed, $fail failed"
(( fail == 0 ))
