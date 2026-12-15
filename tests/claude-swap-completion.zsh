#!/usr/bin/env zsh
# Tests files/_claude-swap, the zsh completion for claude-swap/cswap. A stub
# claude-swap prints the shape of the real --help (global block, per-verb
# parsers that have their own options, verbs that fall back to the global help),
# and compadd/_describe/_files/_message are replaced by functions that print
# what they were given, so no compinit state or real account is involved.
# ---- isolation header ----
TESTS_DIR="${0:A:h}"
ISO="$(mktemp -d)"
mkdir -p "$ISO/home" "$ISO/bin"
export HOME="$ISO/home" ZDOTDIR="$ISO/home"
unset FPATH
trap 'rm -rf "$ISO"' EXIT
# ---- end isolation header ----

export COMP="${TESTS_DIR:h}/ansible/roles/claude_code/files/_claude-swap"

cat > "$ISO/bin/claude-swap" <<'STUB'
#!/usr/bin/env bash
global() {
cat <<'H'
usage: claude-swap <command> [args] [options]

Commands:
  claude-swap list                       list managed accounts
  claude-swap switch <num|email>         switch to a specific account
  claude-swap run <num|email> [-- ...]   run as an account, this terminal only
  claude-swap run                        run the current dir's mapped account
  claude-swap rc <num|email> [name]      Remote Control as an account
  claude-swap tokens [--hours N]         tokens sent/received per prompt
  claude-swap export <path>              export accounts
  claude-swap swap <a> <b>               exchange two accounts' slot numbers
  claude-swap remove <num|email>         remove an account
  claude-swap status                     show current account
  claude-swap purge                      remove all claude-swap data
  claude-swap config [set KEY VALUE]     show or change settings

Aliases: ls=list  rm=remove  r=rc

options:
  -h, --help            show this help message and exit
  --json                Emit machine-readable JSON to stdout (use with 'list')
  --strategy {best,next-available}
                        With bare 'switch': pick the target
  --account NUM|EMAIL   Limit export to one account (use with 'export')
H
}
# r=rc above is fixture-only: the real aliases all point at verbs without a
# parser of their own. remove/status/purge mimic help that is not usable.
case "$1 $2" in
  "list --json") cat "$STUB_JSON" ;;
  "remove --help") echo "error: argument --remove-account: expected one argument" >&2; exit 2 ;;
  "status --help") echo "usage: claude-swap status [whatever]" ;;
  "purge --help") ;;
  "run --help") [[ -n $BREAK_RUN_HELP ]] && exit 0; cat <<'H'
usage: claude-swap run [-h] [--no-share]
                       [--share-history | --no-share-history]
                       [--require-session] [--debug]
                       [NUM|EMAIL]

positional arguments:
  NUM|EMAIL             Account to run (number or email).

options:
  -h, --help            show this help message and exit
  --no-share            Don't share settings/keybindings/CLAUDE.md/skills/comm
                        ands/agents/rules from ~/.claude into the session
  --share-history, --no-share-history
                        Share conversation history
  --require-session     Refuse to launch when the launch would run plain
  --debug               Enable debug logging

Examples:
  -x-from-epilog        looks like an option but is not
H
    ;;
  "rc --help") cat <<'H'
usage: claude-swap rc [-h] [-n NAME] [-c] [--debug] [NUM|EMAIL] [NAME]

options:
  -h, --help            show this help message and exit
  -n, --name NAME       Same as NAME
  -c, --continue        Reattach to the session last recorded
  --debug               Enable debug logging
H
    ;;
  "config --help") cat <<'H'
usage: cswap config [-h] [--json] [--debug] {list,get,set,unset,path} ...

options:
  -h, --help            show this help message and exit
  --json                Emit machine-readable JSON to stdout
H
    ;;
  "config set") cat <<'H'
usage: cswap config set [-h] [--scope SCOPE] KEY VALUE

options:
  -h, --help     show this help message and exit
  --scope SCOPE  where to store it
H
    ;;
  "tokens --help") cat <<'H'
usage: claude-swap tokens [-h] [--hours HOURS] [--json] [--debug]

options:
  -h, --help     show this help message and exit
  --hours HOURS  look back this many hours
  --json         machine-readable output [default] {x,y}
H
    ;;
  *) global ;;
esac
STUB
chmod +x "$ISO/bin/claude-swap"
cat > "$ISO/accounts.json" <<'J'
{"accounts":[{"number":1,"email":"a@x.io","active":true},{"number":2,"email":"b@x.io","alias":"bee"}]}
J
export STUB_JSON="$ISO/accounts.json"

pass=0; fail=0
ok()  { echo "PASS $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1${2:+: $2}"; fail=$((fail + 1)); }

# complete <words...>: the last word is the one under the cursor ('' for none).
# Prints one line per candidate, plus FILES / MSG markers.
complete() {
  zsh -f -c '
    PATH="$1:/usr/bin:/bin"; shift
    source "$COMP"
    compadd() { local a; shift $(( ${@[(i)--]} )); print -r -- "C:$^@" }
    _describe() { print -rl -- "D:${^${(P)${@[-1]}}}" }
    _files() { print FILES }
    _message() { print "MSG:${@[-1]}" }
    words=(claude-swap "$@"); CURRENT=$#words
    _claude-swap
  ' _ "$ISO/bin" "$@" 2>&1
}

# expect <name> <words...> -- <substring>...
expect() {
  local name=$1; shift
  local -a w want
  w=( "${(@)argv[1,${argv[(i)--]}-1]}" ); want=( "${(@)argv[${argv[(i)--]}+1,-1]}" )
  local out; out="$(complete "${w[@]}")"
  local s missing=
  for s in "${want[@]}"; do [[ $out == *$s* ]] || missing+=" '$s'"; done
  [[ -z $missing ]] && ok "$name" || bad "$name" "missing$missing in: ${out//$'\n'/ | }"
}
# refuse <name> <words...> -- <substring>
refuse() {
  local name=$1; shift
  local -a w; local sub out
  w=( "${(@)argv[1,${argv[(i)--]}-1]}" ); sub=${argv[${argv[(i)--]}+1]}
  out="$(complete "${w[@]}")"
  [[ $out != *$sub* ]] && ok "$name" || bad "$name" "unexpected '$sub' in: ${out//$'\n'/ | }"
}

expect  "verbs complete at word 2"             "" -- 'run:run as an account' 'ls:= list'
expect  "run <acct>: accounts"                 run "" -- '1:a@x.io (active)' 'bee:account 2'
expect  "run <acct> -<TAB>: run's own flags"   run 1 - -- '--share-history' '--no-share-history' '--no-share' '--require-session'
expect  "run <acct> --sh<TAB>"                 run 1 --sh -- '--share-history'
expect  "run -<TAB> before account"            run - -- '--share-history'
expect  "rc -<TAB>: rc's flags, long and short" rc 1 - -- '--continue' '-c' '--name' '-n'
expect  "tokens -<TAB>"                        tokens - -- '--hours'
expect  "tokens --hours value: message"        tokens --hours "" -- 'MSG:HOURS'
expect  "export -<TAB>: falls back to global"  export - -- '--account' '--json'
expect  "list -<TAB>: global flags"            list - -- '--json' '--strategy'
refuse  "run -<TAB>: no other verb's flags"    run 1 - -- '--strategy'
expect  "config <TAB>: its sub-commands"       config "" -- 'list' 'unset' 'path'
refuse  "run -<TAB>: epilog line is not a flag"  run 1 - -- '-x-from-epilog'
refuse  "option text {x,y} is not a sub-verb"  tokens "" -- 'C:x'
expect  "config set -<TAB>: nested parser"      config set - -- '--scope'
refuse  "config set -<TAB>: not config's flags" config set - -- '--json'
expect  "rm -<TAB>: alias, failing help keeps global" rm - -- '--json' '--strategy'
expect  "r -<TAB>: alias asks its target's parser" r 1 - -- '--continue' '--name'
expect  "status -<TAB>: help w/o options keeps global" status - -- '--json'
expect  "purge -<TAB>: empty help keeps global"  purge - -- '--json'
refuse  "config get <TAB>: no sub-commands again" config get "" -- 'C:list'
expect  "export <path>: files"                 export "" -- 'FILES'
expect  "swap <a> <b>: second account"         swap 1 "" -- 'bee:account 2'
expect  "--strategy value (global flag)"       switch --strategy "" -- 'best' 'next-available'
out="$(complete run 1 -- "-")"; [[ -z $out ]] && ok "after --: no candidates" || bad "after --: no candidates" "$out"

# count_spawns <words...>: how many times claude-swap runs when TAB is pressed
# twice in one shell (the last word is under the cursor).
cat > "$ISO/bin/claude-swap-counted" <<'C'
#!/usr/bin/env bash
echo x >> "$COUNT_FILE"
exec "$REAL_STUB" "$@"
C
chmod +x "$ISO/bin/claude-swap-counted"
mkdir "$ISO/counted"; ln -s "$ISO/bin/claude-swap-counted" "$ISO/counted/claude-swap"
count_spawns() {
  : > "$ISO/count"
  COUNT_FILE="$ISO/count" REAL_STUB="$ISO/bin/claude-swap" zsh -f -c '
    PATH="$1:/usr/bin:/bin"; shift; source "$COMP"
    compadd() { :; }; _describe() { :; }; _files() { :; }; _message() { :; }
    words=(claude-swap "$@"); CURRENT=$#words
    _claude-swap; _claude-swap' _ "$ISO/counted" "$@" >/dev/null 2>&1
  wc -l < "$ISO/count" | tr -d ' '
}
n=$(count_spawns tokens -)
[[ $n == 2 ]] && ok "help is cached: global + verb once each" || bad "help is cached" "spawned $n times"
n=$(count_spawns remove -)
[[ $n == 2 ]] && ok "a failing verb help is cached too" || bad "a failing verb help is cached too" "spawned $n times"
n=$(count_spawns nosuchverb -)
[[ $n == 1 ]] && ok "unknown verb: no --help run for it" || bad "unknown verb: no --help run for it" "spawned $n times"

# The help cache is dropped when the claude-swap executable changes, whatever
# changed it: `cswap upgrade` or a manual uv run, not only aptu.
out=$(zsh -f -c 'PATH="$1:/usr/bin:/bin"; source "$COMP"
  _claude_swap_help run; before=$REPLY
  export BREAK_RUN_HELP=1; _claude_swap_help run; print "same exe: ${#REPLY}"
  f=$1/claude-swap; touch -d "@$(( $(stat -c %Y $f) + 60 ))" $f
  _claude_swap_help run; print "new exe: ${#REPLY}"' _ "$ISO/bin" 2>&1)
[[ $out == *"same exe: "[1-9]* && $out == *"new exe: 0"* ]] && ok "help cache: dropped when the executable changes" ||
  bad "help cache: dropped when the executable changes" "${out//$'\n'/ | }"

# claude-swap.update.zsh, with a fake uv that logs its calls. UV_UP_TO_DATE and
# UV_UPGRADE_RC pick what it reports, and its upgrade moves the stub's mtime
# forward, as rewriting the executable would. read -q needs a terminal, so the
# answer is typed through script(1)'s pty. PRIME_CACHE presses TAB in that shell
# before the upgrade, so the completion cache holds the pre-upgrade run --help.
cat > "$ISO/bin/uv" <<'U'
#!/usr/bin/env bash
echo "$*" >> "$UV_LOG"
f="${0%/*}/claude-swap"
case "$*" in
  "tool list --outdated") [[ -n $UV_UP_TO_DATE ]] || echo "claude-swap v1.4.0 [latest: 1.7.0]" ;;
  "tool upgrade claude-swap")
    touch -d "@$(( $(stat -c %Y "$f") + 60 ))" "$f"
    exit "${UV_UPGRADE_RC:-0}" ;;
esac
exit 0
U
chmod +x "$ISO/bin/uv"
mkdir -p "$HOME/.config/zsh/completions"; ln -s "$COMP" "$HOME/.config/zsh/completions/_claude-swap"
export ISO UPD="${COMP:h}/claude-swap.update.zsh" UV_LOG="$ISO/uv.log"
cat > "$ISO/run-update.zsh" <<'R'
PATH="$ISO/bin:/usr/bin:/bin"
if [[ -n $PRIME_CACHE ]]; then
  source "$COMP"; _claude_swap_help run; export BREAK_RUN_HELP=1
fi
source "$UPD"
print "rc=$?"
R
# update_check <answer>: run the update script, typing <answer> at its prompt.
update_check() { : > "$UV_LOG"; print -n -- "$1" | script -qec "zsh -f $ISO/run-update.zsh" /dev/null 2>&1; }
upgraded() { grep -qx 'tool upgrade claude-swap' "$UV_LOG"; }

out=$(update_check y)
[[ $out == *'v1.4.0 [latest: 1.7.0]'* && $out == *'[y/N]'* ]] && upgraded && [[ $out != *警告* ]] &&
  ok "update: shows the versions, y upgrades, check is quiet" || bad "update: shows the versions, y upgrades, check is quiet" "$out"
out=$(update_check n)
! upgraded && [[ $out == *rc=0* && $out != *警告* ]] && ok "update: n skips the upgrade" || bad "update: n skips the upgrade" "$out"
out=$(UV_UP_TO_DATE=1 update_check y)
! upgraded && [[ $out != *'[y/N]'* ]] && ok "update: up to date asks nothing" || bad "update: up to date asks nothing" "$out"
out=$(UV_UPGRADE_RC=3 update_check y)
[[ $out == *rc=3* && $out != *警告* ]] && ok "update: a failed upgrade returns its status, no check" || bad "update: a failed upgrade returns its status, no check" "$out"
out=$(BREAK_RUN_HELP=1 update_check y)
[[ $out == *警告* ]] && ok "update check: warns when run --help breaks" || bad "update check: warns when run --help breaks" "$out"
out=$(PRIME_CACHE=1 update_check y)
[[ $out == *警告* ]] && ok "update check: ignores help cached before the upgrade" ||
  bad "update check: ignores help cached before the upgrade" "$out"

echo "$pass passed, $fail failed"
(( fail == 0 ))
