#!/usr/bin/env bash
# End-to-end scenarios of smart compact against the real Claude Code (#102): the role's hook,
# installed the way tasks/smart-compact.yml installs it (install_hooks.bash), in a container that
# runs Claude Code behind a fake Messages API (smart-compact-e2e/mock.py) and a fake cswap, with
# --network none. The pin-* scenarios run the real cswap and cswap-pin instead, against pin-api.py.
# Each scenario gets its own container and prints one verdict line; the rows that failed and the
# measurements (NOTE) follow it. Not part of tests/run: it needs Docker, builds an image on the
# first run (the build downloads Claude Code), and takes several minutes. Rerun it after a Claude
# Code upgrade, with the version the user runs.
# Usage: bash tests/roles/claude_code/smart-compact-e2e.sh [--cc-version V] [-j N] [--keep] [scenario...]
#   --cc-version  Claude Code to install (default 2.1.353; the captures in tests/fixtures/cc-2.1.346 are from 2.1.346)
#   -j            scenarios run at once (default the CPU count, at most 8)
#   --keep        keep the per-scenario logs and screens, and print where they are
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
CC_VERSION=2.1.353 JOBS="$(nproc 2>/dev/null || echo 4)" KEEP=0 WANT=()
[ "$JOBS" -le 8 ] 2>/dev/null || JOBS=8
while [ $# -gt 0 ]; do
  case "$1" in
    --cc-version) CC_VERSION="$2"; shift ;;
    -j) JOBS="$2"; shift ;;
    --keep) KEEP=1 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) WANT+=("$1") ;;
  esac
  shift
done
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid worker count" >&2; exit 2; }
command -v docker >/dev/null || { echo "smart-compact-e2e.sh needs docker" >&2; exit 2; }
# (with the Dockerfile's cswap version: another checkout without it must not retag this image)
CSWAP_VERSION="$(sed -n 's/^ARG CSWAP_VERSION=//p' "$HERE/smart-compact-e2e/Dockerfile")"
[[ "$CSWAP_VERSION" =~ ^[0-9]+(\.[0-9]+)*$ ]] \
  || { echo "no 'ARG CSWAP_VERSION=<version>' line in $HERE/smart-compact-e2e/Dockerfile (the image names need it)" >&2; exit 2; }
IMAGE="smart-compact-e2e:$CC_VERSION-cswap$CSWAP_VERSION"
WORK="$(mktemp -d)"
RUN="sce2e-$$"
cleanup() {
  local c
  for c in $(docker ps -aq --filter "name=^$RUN-" 2>/dev/null); do docker rm -f "$c" >/dev/null 2>&1; done
  if [ "$KEEP" = 1 ]; then echo "logs: $WORK"; else rm -rf "$WORK"; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

echo "building $IMAGE ..."
docker build -q --build-arg CC_VERSION="$CC_VERSION" -t "$IMAGE" "$HERE/smart-compact-e2e" > "$WORK/build.log" 2>&1 \
  || { cat "$WORK/build.log" >&2; exit 2; }

if [ "${#WANT[@]}" = 0 ]; then
  # (synchronous, so a failed listing is seen: an empty list would otherwise pass with no scenario run)
  if ! docker run --rm --network none -v "$REPO":/repo:ro "$IMAGE" \
      bash /repo/tests/roles/claude_code/smart-compact-e2e/scenarios.sh list > "$WORK/list" 2>&1; then
    echo "FAIL listing the scenarios:" >&2; cat "$WORK/list" >&2; exit 1
  fi
  mapfile -t WANT < "$WORK/list"
  [ "${#WANT[@]}" -gt 0 ] || { echo "FAIL no scenario listed" >&2; exit 1; }
  # Start the longer observations, real timeouts and probes before short scenarios.
  order=()
  for s in send-draft-pause-esc idle-after-block nudge-send-hold-prompt \
      probe-image-path probe-box-scroll send-draft-timeout send-draft-tall-clear \
      send-draft-mixed-idle send-draft-image-idle send-draft-paste-idle \
      send-draft-multi-idle send-draft-single-idle busy-queued-ahead busy-prompt \
      dialog-draft forced-unsure-box send-draft-pause; do
    [[ " ${WANT[*]} " == *" $s "* ]] && order+=("$s")
  done
  for s in "${WANT[@]}"; do
    [[ " ${order[*]} " == *" $s "* ]] || order+=("$s")
  done
  WANT=("${order[@]}")
fi

# one <scenario>: its own container, the log in $WORK/<scenario>.log, the container's screens
# (snap-*.txt) and logs copied next to it
one() {
  local s="$1" c="$RUN-$1" rc started=$EPOCHREALTIME h hosts=()
  # the pin scenarios' Claude Code and cswap talk to the real host names, which pin-api.py answers
  case "$s" in pin-*)
    for h in api.anthropic.com platform.claude.com console.anthropic.com claude.ai pypi.org; do
      hosts+=(--add-host "$h:127.0.0.1")
    done ;;
  esac
  docker run -d --name "$c" --network none ${hosts[@]+"${hosts[@]}"} -v "$REPO":/repo:ro "$IMAGE" >/dev/null || { echo "FAIL [$s] container did not start" > "$WORK/$s.log"; return; }
  timeout 300 docker exec "$c" bash /repo/tests/roles/claude_code/smart-compact-e2e/scenarios.sh "$s" > "$WORK/$s.log" 2>&1; rc=$?
  [ "$rc" = 0 ] || echo "FAIL [$s] scenarios.sh exited $rc" >> "$WORK/$s.log"
  if [ "$KEEP" = 1 ]; then docker cp "$c:/home/tim/e2e" "$WORK/$s.d" >/dev/null 2>&1; fi
  docker rm -f "$c" >/dev/null 2>&1
  printf '%s %s\n' "$started" "$EPOCHREALTIME" > "$WORK/$s.time"
}

running=0
for s in "${WANT[@]}"; do
  if [ "$running" -ge "$JOBS" ]; then wait -n; running=$((running - 1)); fi
  one "$s" & running=$((running + 1))
done
wait

failed=0
for s in "${WANT[@]}"; do
  log="$WORK/$s.log"
  if grep -aq '^PASS' "$log" && ! grep -aq '^FAIL' "$log"; then
    echo "PASS $s ($(grep -ac '^PASS' "$log") rows)"
  else
    echo "FAIL $s"; failed=1
    grep -a '^FAIL' "$log" | sed 's/^/    /'
    grep -av -e '^PASS' -e '^FAIL' -e '^NOTE' "$log" | head -20 | sed 's/^/    | /'
  fi
  grep -a '^NOTE' "$log" | sed 's/^/    /'
done
exit $failed
