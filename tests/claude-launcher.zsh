#!/usr/bin/env zsh
# Tests the `claude` launcher: the alias from 65-claude-tmux.zsh and the claude-tmux script it
# points at, with a stub tmux and a stub claude on PATH, so nothing reaches a real session.
# ---- isolation header: a test must never reach the real session or account ----
unset TMUX TMUX_PANE STY WINDOW CLAUDECODE CLAUDE_LAUNCHER_ASSUME_TTY TERM_PROGRAM COLORTERM PIN_LOG
TESTS_DIR="${0:A:h}"
ISO="$(mktemp -d)"
mkdir -p "$ISO/home" "$ISO/stub/real"
export HOME="$ISO/home" CLAUDE_CONFIG_DIR="$ISO/claude" XDG_DATA_HOME="$ISO/xdg" \
  FAKE_LOG="$ISO/log" STUB_STATE="$ISO/stub/state"
: > "$FAKE_LOG"
# stub claude: a symlink to another name, so a launcher that resolves symlinks shows up
cat > "$ISO/stub/real/claude-real" <<'STUB'
#!/bin/sh
{ printf 'claude'; for a in "$@"; do printf ' <%s>' "$a"; done; printf '\n'; } >> "$FAKE_LOG"
STUB
# stub tmux: logs argv one <arg> each, so argument boundaries show. `new-session` fails with
# STUB_NEW_FAIL=1 and prints $STUB_PANE (default %7) when given -P; `attach-session` records the
# pid it runs as. Everything else succeeds silently. The TMUX each call sees goes to $STUB_STATE.env.
cat > "$ISO/stub/tmux" <<'STUB'
#!/bin/sh
{ printf 'tmux'; for a in "$@"; do printf ' <%s>' "$a"; done; printf '\n'; } >> "$FAKE_LOG"
printf 'TMUX=%s TMUX_PANE=%s\n' "${TMUX-unset}" "${TMUX_PANE-unset}" >> "$STUB_STATE.env"
for a in "$@"; do
  case "$a" in
    new-session)
      [ "${STUB_NEW_FAIL:-}" = 1 ] && exit 1
      for b in "$@"; do [ "$b" = -P ] && printf '%s\n' "${STUB_PANE:-%7}"; done
      exit 0 ;;
    attach-session) printf '%s' "$$" > "$STUB_STATE.apid"; exit 0 ;;
  esac
done
exit 0
STUB
# The background repair can finish after the launcher returns, so log it separately.
cat > "$ISO/stub/cswap" <<'STUB'
#!/bin/sh
if [ -n "${PIN_LOG:-}" ]; then
  printf '%s\n' "$*" >> "$PIN_LOG"
fi
STUB
chmod +x "$ISO/stub/real/claude-real" "$ISO/stub/tmux" "$ISO/stub/cswap"
ln -s "$ISO/stub/real/claude-real" "$ISO/stub/claude"
FILES_DIR="${TESTS_DIR:h}/ansible/roles/claude_code/files"
export PATH="$ISO/stub:$TESTS_DIR/fakes:$FILES_DIR:$PATH"
for c in tmux cswap claude; do
  p="$(command -v $c)"
  [[ "$p" == "$TESTS_DIR"/fakes/* || "$p" == "$ISO"/stub/* ]] || { echo "ISOLATION: '$c' resolves to '${p:-nothing}'" >&2; exit 2; }
done
[[ "$(command -v claude-tmux)" == "$FILES_DIR/claude-tmux" ]] || { echo "ISOLATION: claude-tmux is not the repo script" >&2; exit 2; }
# ---- end isolation header ----
trap 'rm -rf "$ISO"' EXIT

snippet="${TESTS_DIR:h}/ansible/roles/claude_code/files/interactive/65-claude-tmux.zsh"
source "$snippet" || { echo "FAIL cannot source $snippet"; exit 1; }

pass=0; fail=0
ok()  { echo "PASS $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1${2:+: $2}"; fail=$((fail + 1)); }

# the snippet only defines an alias (no function: a stopped job inside a function leaves a stray
# subshell behind and confuses `fg`), and only when the script it points at is on PATH
[[ "${aliases[claude]}" == claude-tmux ]] && ok "claude is an alias for claude-tmux" || bad "alias" "got '${aliases[claude]}'"
(( ! $+functions[claude] )) && ok "claude is not a function" || bad "claude function exists"
( unalias claude; PATH="$ISO/stub"; source "$snippet"; [[ -z "${aliases[claude]}" ]] ) \
  && ok "no claude-tmux on PATH: no alias, plain claude stays" || bad "alias without script"
reset() { : > "$FAKE_LOG"; rm -f "$STUB_STATE.apid" "$STUB_STATE.env"; }
log() { cat "$FAKE_LOG"; }
claude_path="$ISO/stub/claude"

# direct(): the call goes straight to claude, tmux is never touched
direct() {  # $1 label; rest: the args claude must get
  local label="$1"; shift
  local want="claude"; local a; for a in "$@"; do want+=" <$a>"; done
  if [[ "$(log)" == "$want" ]]; then ok "$label"; else bad "$label" "log was: $(log | tr '\n' '|')"; fi
}
wrapped() { [[ "$(log | grep -c '^tmux <new-session>')" == 1 ]]; }

for mode in direct wrapped; do
  reset
  pin_log="$ISO/pin-$mode"
  if [[ $mode == direct ]]; then
    PIN_LOG="$pin_log" claude -p hi </dev/null
  else
    PIN_LOG="$pin_log" CLAUDE_LAUNCHER_ASSUME_TTY=1 claude hi
  fi
  for attempt in {1..100}; do
    [[ -s "$pin_log" ]] && break
    sleep 0.02
  done
  [[ -r "$pin_log" && "$(<"$pin_log")" == 'pin --ensure' ]] \
    && ok "$mode: repairs the configured pin" || bad "$mode: pin repair"
done

reset; TMUX=/tmp/x,1,0 claude hi </dev/null >/dev/null; direct "inside tmux: direct" hi
reset; TMUX=/tmp/x,1,0 CLAUDE_LAUNCHER_ASSUME_TTY=1 claude hi; direct "inside tmux with a tty: direct" hi
reset; CLAUDE_LAUNCHER_ASSUME_TTY=1 claude -p hi; direct "-p: direct" -p hi
reset; CLAUDE_LAUNCHER_ASSUME_TTY=1 claude --print hi; direct "--print: direct" --print hi
reset; CLAUDE_LAUNCHER_ASSUME_TTY=1 claude --model opus -p q; direct "--model opus -p q: direct" --model opus -p q
reset; CLAUDE_LAUNCHER_ASSUME_TTY=1 claude --version; direct "--version: direct" --version
reset; CLAUDE_LAUNCHER_ASSUME_TTY=1 claude -h; direct "-h: direct" -h
reset; CLAUDE_LAUNCHER_ASSUME_TTY=1 claude mcp list; direct "mcp list: direct" mcp list
reset; CLAUDE_LAUNCHER_ASSUME_TTY=1 claude --model opus mcp list; direct "--model opus mcp list: direct" --model opus mcp list
reset; CLAUDE_LAUNCHER_ASSUME_TTY=1 claude update; direct "update: direct" update
reset; claude hi </dev/null; direct "non-tty stdin: direct" hi
reset; claude hi </dev/null >/dev/null; direct "non-tty stdout: direct" hi
# a VS Code terminal: the integration there needs claude to know it runs in VS Code, and tmux
# replaces TERM_PROGRAM, so claude runs plainly and the smart compact hook says it is disabled
reset; TERM_PROGRAM=vscode CLAUDE_LAUNCHER_ASSUME_TTY=1 claude hi; direct "VS Code terminal: direct" hi
reset; TERM_PROGRAM=iTerm.app CLAUDE_LAUNCHER_ASSUME_TTY=1 claude >/dev/null
wrapped && ok "another terminal program: still wrapped in tmux" || bad "other TERM_PROGRAM" "$(log | tr '\n' '|')"
reset; STY=1.x CLAUDE_LAUNCHER_ASSUME_TTY=1 claude hi >/dev/null
wrapped && ok "inside screen: still wrapped in tmux" || bad "inside screen" "$(log | tr '\n' '|')"
# a screen opened inside a tmux pane passes TMUX on: the launcher's parent is a process named screen
# (a wrapper script, so it is an ancestor and not exec'd), and tmux runs without TMUX/TMUX_PANE
mkdir -p "$ISO/procs"
for n in screen SCREEN screenkey tmux; do printf '#!/bin/sh\n"$@"\nst=$?\nexit $st\n' > "$ISO/procs/$n"; chmod +x "$ISO/procs/$n"; done
for n in screen SCREEN; do
  reset; TMUX=/tmp/x,1,0 TMUX_PANE=%1 STY=1.x CLAUDE_LAUNCHER_ASSUME_TTY=1 "$ISO/procs/$n" claude-tmux hi >/dev/null
  envs="$(sort -u "$STUB_STATE.env" 2>/dev/null | tr '\n' '|')"
  if wrapped && [[ "$envs" == "TMUX=unset TMUX_PANE=unset|" ]] && log | grep -q '^tmux <attach-session>'; then
    ok "inside $n inside tmux (TMUX and STY): wrapped, every tmux call without TMUX/TMUX_PANE"
  else bad "inside $n inside tmux" "log: $(log | tr '\n' '|') env: $envs"; fi
done
# tmux opened inside screen (the launcher's own session, or the user's): tmux is the nearer one
reset; TMUX=/tmp/x,1,0 TMUX_PANE=%1 STY=1.x CLAUDE_LAUNCHER_ASSUME_TTY=1 "$ISO/procs/tmux" claude-tmux hi >/dev/null
direct "tmux inside screen (TMUX and STY, tmux nearer): direct" hi
# only a process named exactly screen or SCREEN counts
reset; TMUX=/tmp/x,1,0 TMUX_PANE=%1 STY=1.x CLAUDE_LAUNCHER_ASSUME_TTY=1 "$ISO/procs/screenkey" claude-tmux hi >/dev/null
direct "a parent named screenkey is not screen: direct" hi

# interactive
reset
CLAUDE_LAUNCHER_ASSUME_TTY=1 claude --model opus "two words" 'it'\''s' >/dev/null
lines=("${(@f)$(log)}")
name="${${lines[1]#*<-s> <}%%>*}"
if [[ "$name" =~ '^claude-[0-9]+-[0-9]+$' ]]; then ok "session name is claude-<pid>-<epoch>"; else bad "session name" "got '$name'"; fi
[[ "${${name#claude-}%-*}" == "$$" ]] \
  && ok "the pid in the name is the calling shell's" || bad "pid in name" "got '$name', shell $$"
want_new="tmux <new-session> <-d> <-s> <$name> <-P> <-F> <#{pane_id}> <--> <env> <CLAUDE_CODE_NO_FLICKER=1> <$claude_path> <--model> <opus> <two words> <it's>"
[[ "$lines[1]" == "$want_new" ]] && ok "new-session -d -s name -P -- env NO_FLICKER=1 <claude path> args (symlink path kept, spaces survive)" || bad "new-session line" "got: $lines[1]"
want_mark="tmux <set-option> <-p> <-t> <%7> <@claude_launcher> <1> <;> <bind-key> <-n> <C-z> <if-shell> <-F> <#{@claude_launcher}> <suspend-client> <send-keys C-z>"
[[ "$lines[2]" == "$want_mark" ]] && ok "marks the new pane and binds C-z: suspend-client when marked, else send it on" || bad "marker and binding" "got: $lines[2]"
[[ $#lines == 3 && "$lines[3]" == "tmux <attach-session> <-t> <=$name>" ]] && ok "attach-session -t =<name> last" || bad "attach last" "$(log | tr '\n' '|')"
[[ "$(log | grep -c '^claude')" == 0 ]] && ok "stub claude not run directly by the launcher" || bad "claude run directly"

reset; STUB_PANE=%42 CLAUDE_LAUNCHER_ASSUME_TTY=1 claude >/dev/null
log | grep -qF 'tmux <set-option> <-p> <-t> <%42> <@claude_launcher> <1>' && ok "the marker goes on the pane new-session printed" || bad "marker target" "$(log | tr '\n' '|')"

# environment of the session: the fullscreen renderer always (tmux's copy mode would swallow the
# keys the hook sends), and 24-bit colour only when the outer terminal says it takes it
reset; CLAUDE_CODE_NO_FLICKER=0 CLAUDE_LAUNCHER_ASSUME_TTY=1 claude >/dev/null
log | grep -qF '<env> <CLAUDE_CODE_NO_FLICKER=1> <'"$claude_path"'>' && ok "NO_FLICKER=1 forced over the caller's 0" || bad "NO_FLICKER" "$(log | tr '\n' '|')"
for ct in truecolor 24bit; do
  reset; COLORTERM=$ct CLAUDE_LAUNCHER_ASSUME_TTY=1 claude >/dev/null
  lines=("${(@f)$(log)}")
  [[ "$lines[1]" == *"<env> <CLAUDE_CODE_NO_FLICKER=1> <CLAUDE_CODE_TMUX_TRUECOLOR=1> <$claude_path>" \
     && "$lines[-1]" == "tmux <-T> <RGB> <attach-session> <-t> <=claude-"*">" ]] \
    && ok "COLORTERM=$ct: TMUX_TRUECOLOR=1 for claude, RGB for this client" || bad "COLORTERM=$ct" "$(log | tr '\n' '|')"
done
for ct in '' 256color; do
  reset; COLORTERM=$ct CLAUDE_LAUNCHER_ASSUME_TTY=1 claude >/dev/null
  [[ "$(log)" != *TRUECOLOR* && "$(log)" != *'<RGB>'* ]] \
    && ok "COLORTERM='$ct': no TMUX_TRUECOLOR, no RGB" || bad "COLORTERM='$ct'" "$(log | tr '\n' '|')"
done

# tmux reads an argument ending in `;` as a command separator: each reaches tmux escaped
reset
CLAUDE_LAUNCHER_ASSUME_TTY=1 claude 'ends;' ';' 'x\;' 'mid;dle' '#{session_name}' '' '-c' >/dev/null
[[ "$(log | sed -n 1p)" == *"<$claude_path> <ends\\;> <\\;> <x\\\\;> <mid;dle> <#{session_name}> <> <-c>" ]] \
  && ok "arguments ending in ; are escaped for tmux, the rest as given" || bad "; escaping" "$(log | sed -n 1p)"

# the attach runs in the launcher's own process (exec), so the job the shell sees stopped by
# Ctrl+Z is the tmux client itself. A launcher that kept running next to it would be a second job.
reset
CLAUDE_LAUNCHER_ASSUME_TTY=1 claude >/dev/null &
launcher_pid=$!
wait $launcher_pid
[[ -r "$STUB_STATE.apid" && "$(<"$STUB_STATE.apid")" == "$launcher_pid" ]] \
  && ok "tmux attach runs in the launcher's own process (exec)" \
  || bad "exec" "launcher $launcher_pid, attach pid '$(cat "$STUB_STATE.apid" 2>/dev/null)'"

# odd shell options set by the user's ~/.zshenv do not break argv handling or the colour check
reset
print 'setopt ksh_arrays sh_word_split no_glob' > "$HOME/.zshenv"
COLORTERM=truecolor CLAUDE_LAUNCHER_ASSUME_TTY=1 claude "a b" '*' 'c;' >/dev/null
rm -f "$HOME/.zshenv"
[[ "$(log | sed -n 1p)" == *"<CLAUDE_CODE_TMUX_TRUECOLOR=1> <$claude_path> <a b> <*> <c\;>" ]] \
  && log | grep -qF 'tmux <set-option> <-p> <-t> <%7>' \
  && ok "ksh_arrays/sh_word_split/no_glob from ~/.zshenv" || bad "odd options" "$(log | tr '\n' '|')"

# no tmux on PATH: falls back to running claude directly
reset
mkdir -p "$ISO/nostub"; ln -s "$ISO/stub/claude" "$ISO/nostub/claude"
ln -s "$FILES_DIR/claude-tmux" "$ISO/nostub/claude-tmux"; ln -s "$(command -v zsh)" "$ISO/nostub/zsh"
( PATH="$ISO/nostub"; CLAUDE_LAUNCHER_ASSUME_TTY=1 claude hi )
direct "no tmux installed: direct" hi

# tmux cannot start the session: claude runs directly with the same argv
reset
STUB_NEW_FAIL=1 CLAUDE_LAUNCHER_ASSUME_TTY=1 claude --model opus "two words" 'x;'
lines=("${(@f)$(log)}")
[[ $#lines == 2 && "$lines[1]" == "tmux <new-session> "*"<$claude_path> <--model> <opus> <two words> <x\;>" \
  && "$lines[2]" == "claude <--model> <opus> <two words> <x;>" ]] \
  && ok "new-session fails: claude run directly, same argv" || bad "new-session failure fallback" "$(log | tr '\n' '|')"

echo "total: $pass pass, $fail fail"
(( fail == 0 ))
