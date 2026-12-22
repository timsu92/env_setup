# Shared fixture for both round test files.
source "$(dirname "${BASH_SOURCE[0]}")/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
# (#143) a key is followed by its CR only once the box shows what was typed: the fake tmux draws it
export FAKE_ECHO_TYPED="$T/echo-typed"
# KILLS: every sleep a row starts, killed on exit
KILLS=()
# (a gate a row leaves running is a bash -c with the library's path in its command line)
trap 'kill "${KILLS[@]}" 2>/dev/null; pkill -f -- "$T/smart-compact-common.sh" 2>/dev/null; rm -rf "$T" "$ISO"' EXIT
cp "$SRC/common-helpers.sh" "$SRC"/smart-compact-*.sh "$T/"
# icx '<shell code>': runs the code with the library loaded, under set -u, like the hooks' libraries are
icx() { bash -c 'set -u; SMART_COMPACT_HELPERS="$1" . "$3"; eval "$2"' _ "$T/smart-compact-common.sh" "$1" "$SRC/smart-compact"; }

export SMART_COMPACT_SESSIONS_DIR="$T/sessions" SMART_COMPACT_PROJECTS_DIR="$T/projects"
SD="$SMART_COMPACT_SESSIONS_DIR"
BOARD="$SC_TMP_BASE/smart-compact-round"
ck() { if [ "$2" = "$3" ]; then pass "$1" "$4"; else bad "$1" "$4" "want '$2', got '$3'"; fi; }

pstart() { local s; s="$(cat "/proc/$1/stat")"; s="${s##*) }"; set -- $s; echo "${20}"; }
# live: starts a sleep, sets LP (its pid) and LS (field 22 of its /proc stat)
live() {
  sleep 300 & LP=$!
  KILLS+=("$LP")
  LS="$(pstart "$LP")"
}
stamp() { date -u -d "$1 seconds ago" +%Y-%m-%dT%H:%M:%S.000Z; }
# sim <sessionId> <context> [status] [pane]: a live session with a transcript of that context and a
# mux in its state file (pane %1 unless one is given), so the roll call says it needs a compact when
# the context is big enough. SIM_AGE: how many seconds ago its last request was (default 60)
sim() {
  live
  printf '{"pid":%s,"sessionId":"%s","cwd":"/home/u/proj","procStart":"%s","entrypoint":"cli","name":"n","nameSource":"user","status":"%s"}\n' \
    "$LP" "$1" "$LS" "${3:-busy}" > "$SD/$LP.json"
  mkdir -p "$T/projects/-x" "$SC_TMP_BASE/-x/$1"
  printf '{"type":"api-request","timestamp":"%s","querySource":"repl_main_thread"}\n{"type":"assistant","isSidechain":false,"timestamp":"%s","message":{"usage":{"input_tokens":%s}}}\n' \
    "$(stamp "${SIM_AGE:-60}")" "$(stamp "${SIM_AGE:-60}")" "$2" > "$T/projects/-x/$1.jsonl"
  printf 'mux=tmux /s %s\n' "${4:-%1}" > "$SC_TMP_BASE/-x/$1/smart-compact-state"
}
fresh() { rm -rf "$SD" "$T/projects" "$SC_TMP_BASE"; mkdir -p "$SD" "$SC_TMP_BASE"; }
# board <line>...: writes the board file as given
board() { mkdir -p "$SC_TMP_BASE"; printf '%s\n' "$@" > "$BOARD"; }
# bd: the board's lines without its gen line (the generation is random, a row compares the rest)
bd() { grep -v '^gen ' "$BOARD" 2>/dev/null; }
# waiting <now>: the sorted list __round_waiting prints, space separated, in WAIT; stderr in $T/err
waiting() { WAIT="$(icx "__round_waiting $1" 2>"$T/err" | sort | tr '\n' ' ')"; WAIT="${WAIT% }"; }
