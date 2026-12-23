#!/bin/bash
# run.sh <version> [name...]: one container per case, 6 at once, --network none
S=$(cd "$(dirname "$0")" && pwd); V=$1; shift; O=$S/out-$V; mkdir -p $O
extra=()
[ "$V" = 2.1.353 ] || extra=(-v $HOME/.local/share/claude/versions/$V:/ccbin/claude:ro -e CLAUDE_BIN=/ccbin/claude -e CC_VERSION=$V)
one() {
  local name=${1%%|*} case=${1#*|}
  timeout 900 docker run --rm --name gstash-$V-$name --network none -v $S:/spike:ro "${extra[@]}" smart-compact-e2e:2.1.353 \
    bash -c 'bash /spike/setup.sh; ${CLAUDE_BIN:-claude} --version; python3 /spike/drive.py "$1" 3' _ "$case" > $O/$name.log 2>&1
  echo "$name exit=$?"
}
export -f one; 
while IFS= read -r l; do
  n=${l%%|*}; if [ $# -gt 0 ] && [[ " $* " != *" $n "* ]]; then continue; fi
  while [ $(jobs -rp | wc -l) -ge 6 ]; do wait -n; done
  one "$l" &
done < $S/cases.txt
wait
