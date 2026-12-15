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

Aliases: ls=list

options:
  -h, --help            show this help message and exit
  --json                Emit machine-readable JSON to stdout (use with 'list')
  --strategy {best,next-available}
                        With bare 'switch': pick the target
  --account NUM|EMAIL   Limit export to one account (use with 'export')
H
}
case "$1 $2" in
  "list --json") cat "$STUB_JSON" ;;
  "run --help") cat <<'H'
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
expect  "export <path>: files"                 export "" -- 'FILES'
expect  "swap <a> <b>: second account"         swap 1 "" -- 'bee:account 2'
expect  "--strategy value (global flag)"       switch --strategy "" -- 'best' 'next-available'
out="$(complete run 1 -- "-")"; [[ -z $out ]] && ok "after --: no candidates" || bad "after --: no candidates" "$out"

# One `--help` per verb: TAB twice in one shell must not spawn it again.
cat > "$ISO/bin/claude-swap-counted" <<'C'
#!/usr/bin/env bash
echo x >> "$COUNT_FILE"
exec "$REAL_STUB" "$@"
C
chmod +x "$ISO/bin/claude-swap-counted"
mkdir "$ISO/counted"; ln -s "$ISO/bin/claude-swap-counted" "$ISO/counted/claude-swap"
n=$(COUNT_FILE="$ISO/count" REAL_STUB="$ISO/bin/claude-swap" zsh -f -c '
  PATH="$1:/usr/bin:/bin"; source "$COMP"
  compadd() { :; }; _describe() { :; }; _files() { :; }; _message() { :; }
  words=(claude-swap tokens -); CURRENT=3
  _claude-swap; _claude-swap
  wc -l < "$COUNT_FILE"' _ "$ISO/counted" 2>&1)
[[ ${n// /} == 2 ]] && ok "help is cached: global + verb once each" || bad "help is cached" "spawned $n times"

echo "$pass passed, $fail failed"
(( fail == 0 ))
