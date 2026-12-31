#!/usr/bin/env bash
# The `claude` launcher (claude-tmux) under a real tmux and the real Claude Code (#131): Ctrl+Z
# suspends the tmux client back to the outer shell, `fg` reattaches, only the launcher's own pane
# does that, and the smart compact forced flow still types into the session while the client is
# suspended. The outer terminal is another tmux server (-L outer) whose pane runs the outer shell
# with TMUX unset; the launcher uses the default server, as it does for the user. Runs in the
# smart-compact-e2e image plus zsh, behind the same fake Messages API, with --network none; each
# part gets its own container and prints PASS/FAIL rows. Not part of tests/run: it needs Docker,
# builds the images on the first run (the build downloads Claude Code) and takes a few minutes.
# Usage: bash tests/roles/claude_code/claude-tmux-launcher.sh [--cc-version V] [-j N] [-v] [part...]
#   -v  print every row, not only the failed ones
#   parts: zsh-user (outer zsh with 00-zsh-core.zsh's fg/bg), zsh-plain, bash, both (two launcher
#   sessions at once), args (arguments reach claude as typed), forced (forced flow while suspended),
#   screen (claude typed in a screen opened inside a tmux pane), screen-default (the same with that
#   pane on the default server, attached from a terminal)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
CC_VERSION=2.1.353 JOBS=3 VERBOSE=0 WANT=()
while [ $# -gt 0 ]; do
  case "$1" in
    --cc-version) CC_VERSION="$2"; shift ;;
    -j) JOBS="$2"; shift ;;
    -v) VERBOSE=1 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) WANT+=("$1") ;;
  esac
  shift
done
[ "${#WANT[@]}" -gt 0 ] || WANT=(zsh-user zsh-plain bash both args forced screen screen-default)
command -v docker >/dev/null || { echo "claude-tmux-launcher.sh needs docker" >&2; exit 2; }
CSWAP_VERSION="$(sed -n 's/^ARG CSWAP_VERSION=//p' "$HERE/smart-compact-e2e/Dockerfile")"
[[ "$CSWAP_VERSION" =~ ^[0-9]+(\.[0-9]+)*$ ]] \
  || { echo "no 'ARG CSWAP_VERSION=<version>' line in $HERE/smart-compact-e2e/Dockerfile (the image names need it)" >&2; exit 2; }
# (BASE is the image smart-compact-e2e.sh builds: keep the two names the same)
BASE="smart-compact-e2e:$CC_VERSION-cswap$CSWAP_VERSION" IMAGE="claude-tmux-launcher:$CC_VERSION-cswap$CSWAP_VERSION"
WORK="$(mktemp -d)"
RUN="ctl-$$"
cleanup() {
  local c
  for c in $(docker ps -aq --filter "name=^$RUN-" 2>/dev/null); do docker rm -f "$c" >/dev/null 2>&1; done
  rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

echo "building $IMAGE ..."
docker build -q --build-arg CC_VERSION="$CC_VERSION" -t "$BASE" "$HERE/smart-compact-e2e" > "$WORK/build.log" 2>&1 \
  && printf 'FROM %s\nUSER root\nRUN apt-get update -qq && apt-get install -y -qq zsh >/dev/null\nUSER tim\n' "$BASE" \
     | docker build -q -t "$IMAGE" - >> "$WORK/build.log" 2>&1 \
  || { cat "$WORK/build.log" >&2; exit 2; }

one() {
  local p="$1" c="$RUN-$1" rc
  docker run -d --name "$c" --network none -v "$REPO":/repo:ro "$IMAGE" >/dev/null || { echo "FAIL [$p] container did not start" > "$WORK/$p.log"; return; }
  timeout 300 docker exec "$c" bash /repo/tests/roles/claude_code/claude-tmux-launcher/parts.sh "$p" > "$WORK/$p.log" 2>&1; rc=$?
  [ "$rc" = 0 ] || echo "FAIL [$p] parts.sh exited $rc" >> "$WORK/$p.log"
  docker rm -f "$c" >/dev/null 2>&1
}

running=0
for p in "${WANT[@]}"; do
  if [ "$running" -ge "$JOBS" ]; then wait -n; running=$((running - 1)); fi
  one "$p" & running=$((running + 1))
done
wait

failed=0
for p in "${WANT[@]}"; do
  log="$WORK/$p.log"
  if grep -aq '^PASS' "$log" && ! grep -aq '^FAIL' "$log"; then
    echo "PASS $p ($(grep -ac '^PASS' "$log") rows)"
    [ "$VERBOSE" = 1 ] && grep -a '^PASS' "$log" | sed 's/^/    /'
  else
    echo "FAIL $p"; failed=1
    grep -a '^FAIL' "$log" | sed 's/^/    /'
    grep -av -e '^PASS' -e '^FAIL' "$log" | head -30 | sed 's/^/    | /'
  fi
done
exit $failed
