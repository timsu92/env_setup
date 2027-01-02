#!/usr/bin/env bash
# Tests for statusline.sh's usage source selection and stale look.
# Usage: statusline-test.sh [path-to-statusline.sh]
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
STATUSLINE="${1:-${TESTS_DIR}/../ansible/roles/claude_code/files/statusline.sh}"
BASH_BIN="$(command -v bash)"
UID_N="$(id -u)"
T="$(mktemp -d)"
HD="$T/hints"
# (the pid in it: the cache below sits at a fixed path outside $T, and copies of this test run in parallel would
# otherwise write and delete each other's)
FAKE_EMAIL="statusline-test-$$@example.invalid"
CACHE="/tmp/claude-$UID_N/ratelimit-$FAKE_EMAIL"
# The old ratelimit cache lived in /tmp/claude-<uid>/, which a fresh test container lacks:
# make it so the cache rows below can write a cache, and remove it again if made here.
CACHE_DIR_MADE=""
[ -d "${CACHE%/*}" ] || { mkdir -p "${CACHE%/*}" && CACHE_DIR_MADE=1; }
cleanup() {
  rm -rf "$T" "$ISO" "$CACHE"
  [ -z "$CACHE_DIR_MADE" ] || rmdir "${CACHE%/*}" 2>/dev/null
}
trap cleanup EXIT

mkdir -p "$T/stub" "$T/nojqbin" "$T/cfg" "$T/xdg" "$T/cwd" "$T/deploy"
# The repo files lack the exec bit (Ansible sets the mode on deploy), so run a deployed-style copy.
cp "$STATUSLINE" "$T/deploy/statusline.sh"; cp "$(dirname "$STATUSLINE")/hwap-helper.sh" "$T/deploy/hwap-helper.sh"
cp "$(dirname "$STATUSLINE")/common-helpers.sh" "$T/deploy/common-helpers.sh"
chmod +x "$T/deploy/statusline.sh" "$T/deploy/hwap-helper.sh"
STATUSLINE="$T/deploy/statusline.sh"
echo "{\"oauthAccount\":{\"emailAddress\":\"$FAKE_EMAIL\"}}" > "$T/cfg/.claude.json"
cat > "$T/stub/cswap" <<'EOF'
#!/usr/bin/env bash
[ "$1" = list ] || exit 0
[ -n "${STUB_COUNT:-}" ] && echo x >> "$STUB_COUNT"
[ -n "${STUB_FAIL:-}" ] && exit 1
cat "$STUB_JSON"
EOF
chmod +x "$T/stub/cswap"
for f in /usr/bin/* /bin/*; do
  b="${f##*/}"; case "$b" in jq|tmux|cswap) continue ;; esac
  [ -e "$T/nojqbin/$b" ] || ln -s "$f" "$T/nojqbin/$b" 2>/dev/null
done
for b in tmux; do ln -s "$TESTS_DIR/fakes/$b" "$T/nojqbin/$b"; done
iso_guard "$T/stub:$PATH" "$T/stub"; iso_guard "$T/stub:$T/nojqbin" "$T/stub" "$T/nojqbin"

NOW="$(date +%s)"
iso() { date -u -d "$1" +%FT%T.000000+00:00; }
R5_FUT="$(iso '+2 hours')"; R7_FUT="$(iso '+3 days')"; R5_PAST="$(iso '-1 hour')"

# cswap_json <p5> <p7> <age> [r5iso] [status] -> account 1 active, account 2 inactive
cswap_json() {
  local r5="${4:-$R5_FUT}" st="${5:-ok}"
  cat <<EOF
{"accounts":[
 {"number":1,"active":true,"usageStatus":"$st","disabled":false,"usage":{"fiveHour":{"pct":$1,"resetsAt":"$r5"},"sevenDay":{"pct":$2,"resetsAt":"$R7_FUT"}},"usageAgeSeconds":$3},
 {"number":2,"active":false,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":40,"resetsAt":"$R5_FUT"},"sevenDay":{"pct":50,"resetsAt":"$R7_FUT"}},"usageAgeSeconds":$3}
]}
EOF
}

fail=0
n=0
# render <mode> <stdin5> <stdin7> <stamps none|running|idle> <cswap-json-file> [fail]
# sets RAW (with SGR), TXT (stripped), RATE (first NN%/NN%), CALLS (cswap list count)
render() {
  local mode="$1" s5="$2" s7="$3" stamps="$4" jf="$5" failflag="${6:-}"
  n=$((n+1)); local sid="sltest-$$-$n"
  local tp="$ISO/projects/-sl-proj/$sid.jsonl"
  local d="$SC_TMP_BASE/-sl-proj/$sid"
  [ -z "${STAMP_DIR_OVERRIDE:-}" ] || d="$STAMP_DIR_OVERRIDE/$sid"
  mkdir -p "$d"
  [ -n "${KEEP_CACHE:-}" ] || rm -f "$CACHE"
  case "$stamps" in
    running) echo $((NOW-100)) > "$d/turn_start" ;;
    idle) echo $((NOW-100)) > "$d/turn_start"; echo $((NOW-50)) > "$d/turn_stop" ;;
  esac
  local p; if [ "$mode" = jq ]; then p="$T/stub:$PATH"; else p="$T/stub:$T/nojqbin"; fi
  : > "$T/calls"
  local rl; rl="$(printf ',"rate_limits":{"five_hour":{"used_percentage":%s,"resets_at":%s},"seven_day":{"used_percentage":%s,"resets_at":%s}}' \
      "$s5" "${S_R5:-$((NOW+7200))}" "$s7" "${S_R7:-$((NOW+259200))}")"
  [ -n "${NO_RL:-}" ] && rl=""
  [ -z "${CTX:-}" ] || rl="$rl,\"context_window\":$CTX"
  RAW="$(printf '{"session_id":"%s","transcript_path":"%s","model":{"id":"%s","display_name":"M"},"workspace":{"current_dir":"%s"}%s}' \
      "$sid" "$tp" "${MODEL_ID:-claude-opus-5-5}" "$T/cwd" "$rl" |
    env SC_TMP_BASE="$SC_TMP_BASE" CLAUDE_CONFIG_DIR="$T/cfg" XDG_DATA_HOME="$T/xdg" STATUSLINE_COLS=200 PATH="$p" HWAP_HINT_DIR="${HINT_DIR_OVERRIDE:-$HD}" \
        STUB_JSON="$jf" STUB_COUNT="$T/calls" STUB_FAIL="$failflag" "$BASH_BIN" "$STATUSLINE" 2>/dev/null)"
  TXT="$(printf '%s' "$RAW" | sed 's/\x1b\[[0-9;]*m//g')"
  RATE="$(printf '%s' "$TXT" | sed -n 2p | grep -oE '[0-9]+%/[0-9]+%' | head -1)"
  CALLS="$(wc -l < "$T/calls")"
  CTXT="$(printf '%s' "$TXT" | sed -n 2p | grep -oE '[0-9.]+[kM]?/[0-9.]+[kM]? \([0-9]+%\)' | head -1)"
}
check() { # mode label ok-bool detail
  if [ "$3" = 1 ]; then echo "PASS [$1] $2"; else echo "FAIL [$1] $2 -> $4"; fail=1; fi
}
expect_rate() { # mode label expected
  [ "$RATE" = "$3" ] && check "$1" "$2" 1 || check "$1" "$2" 0 "rate '$RATE' want '$3'"
}

for mode in jq python; do
  cswap_json 10 20 30 > "$T/c-fresh.json"

  # context: since Claude Code 2.1.336 used_percentage is of the auto-compact window (of
  # context_window_size when auto-compact is off). The shown pct is used_percentage, and the
  # window beside it is the same denominator.
  # ctx_row <label> <want> <context_window json> [settings.json content]; env set by the caller
  ctx_row() {
    rm -f "$T/cfg/settings.json"; [ -z "${4:-}" ] || printf '%s\n' "$4" > "$T/cfg/settings.json"
    CTX="$3" render $mode 40 50 idle "$T/c-fresh.json"
    rm -f "$T/cfg/settings.json"
    [ "$CTXT" = "$2" ] && check $mode "context: $1" 1 || check $mode "context: $1" 0 "got '$CTXT' want '$2'"
  }
  ctx_row "auto-compact on, 600k configured for the model" "300k/600k (50%)" \
    '{"total_input_tokens":300000,"context_window_size":1000000,"used_percentage":50}' \
    '{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  ctx_row "top-level autoCompactWindow when the model has none" "100k/600k (17%)" \
    '{"total_input_tokens":100000,"context_window_size":1000000,"used_percentage":17}' \
    '{"autoCompactWindow":"600k","modelSettings":{"other-model":{"autoCompactWindow":800000}}}'
  ctx_row "nothing configured: estimated from used_percentage" "200k/400k (50%)" \
    '{"total_input_tokens":200000,"context_window_size":1000000,"used_percentage":50}'
  ctx_row "configured window that does not fit used_percentage: the estimate" "200k/400k (50%)" \
    '{"total_input_tokens":200000,"context_window_size":1000000,"used_percentage":50}' \
    '{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  ctx_row "estimate off by rounding snaps to the configured window" "100k/600k (17%)" \
    '{"total_input_tokens":100000,"context_window_size":1000000,"used_percentage":17}' \
    '{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  ctx_row "estimate that rounds to the size snaps to the full window" "325k/1M (33%)" \
    '{"total_input_tokens":325000,"context_window_size":1000000,"used_percentage":33}'
  CLAUDE_CODE_AUTO_COMPACT_WINDOW=500000 ctx_row "CLAUDE_CODE_AUTO_COMPACT_WINDOW wins over settings and the estimate" "100k/500k (25%)" \
    '{"total_input_tokens":100000,"context_window_size":1000000,"used_percentage":25}' \
    '{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  # off: the pct is of the size; at 3% there is no estimate, so the configured window must not be taken
  DISABLE_AUTO_COMPACT=1 ctx_row "auto-compact off (DISABLE_AUTO_COMPACT): the full window" "30k/1M (3%)" \
    '{"total_input_tokens":30000,"context_window_size":1000000,"used_percentage":3}' \
    '{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  DISABLE_COMPACT=1 ctx_row "auto-compact off (DISABLE_COMPACT): the full window" "30k/1M (3%)" \
    '{"total_input_tokens":30000,"context_window_size":1000000,"used_percentage":3}' \
    '{"autoCompactWindow":600000}'
  ctx_row "no used_percentage (older input): pct and window of the size" "120k/1M (12%)" \
    '{"total_input_tokens":120000,"context_window_size":1000000}' \
    '{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  ctx_row "used_percentage null (early in a session): of the size" "0/1M (0%)" \
    '{"total_input_tokens":0,"context_window_size":1000000,"used_percentage":null}'
  ctx_row "pct 0: no estimate, the configured window" "1k/600k (0%)" \
    '{"total_input_tokens":1000,"context_window_size":1000000,"used_percentage":0}' \
    '{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  ctx_row "pct 0 and nothing configured: the full window" "1k/1M (0%)" \
    '{"total_input_tokens":1000,"context_window_size":1000000,"used_percentage":0}'
  ctx_row "pct 100 (clamped): no estimate, the configured window" "700k/600k (100%)" \
    '{"total_input_tokens":700000,"context_window_size":1000000,"used_percentage":100}' \
    '{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  ctx_row "configured window over the size is capped" "500/200k (0%)" \
    '{"total_input_tokens":500,"context_window_size":200000,"used_percentage":0}' \
    '{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  # off wins over the env window: Claude Code checks DISABLE_* first, and then the pct is of the size
  DISABLE_AUTO_COMPACT=1 CLAUDE_CODE_AUTO_COMPACT_WINDOW=500000 ctx_row "auto-compact off wins over CLAUDE_CODE_AUTO_COMPACT_WINDOW" "30k/1M (3%)" \
    '{"total_input_tokens":30000,"context_window_size":1000000,"used_percentage":3}'
  ctx_row "low pct (3) is estimated too, not the full window" "12k/400k (3%)" \
    '{"total_input_tokens":12000,"context_window_size":1000000,"used_percentage":3}'
  ctx_row "autoCompactEnabled false in settings: the full window" "700k/1M (100%)" \
    '{"total_input_tokens":700000,"context_window_size":1000000,"used_percentage":100}' \
    '{"autoCompactEnabled":false,"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  MODEL_ID='claude-opus-5-5[1m]' ctx_row "model id with [1m] finds the bare id's setting" "100k/600k (17%)" \
    '{"total_input_tokens":100000,"context_window_size":1000000,"used_percentage":17}' \
    '{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  MODEL_ID='claude-opus-5-5-20261001' ctx_row "model id with a date finds the bare id's setting" "100k/600k (17%)" \
    '{"total_input_tokens":100000,"context_window_size":1000000,"used_percentage":17}' \
    '{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":600000}}}'
  # input from before 2.1.336, where used_percentage was of the size: the same figure
  ctx_row "input from before 2.1.336 reads the same" "50k/200k (25%)" \
    '{"total_input_tokens":50000,"context_window_size":200000,"used_percentage":25}'

  rm -f "$CACHE"
  render $mode 41 51 running "$T/c-fresh.json"
  expect_rate $mode "mid-turn ignores cswap" "41%/51%"
  [ ! -e "$CACHE" ] && check $mode "mid-turn writes no ratelimit cache" 1 || check $mode "mid-turn writes no ratelimit cache" 0 "$CACHE exists"
  [ "$CALLS" = 1 ] && check $mode "one cswap call per render" 1 || check $mode "one cswap call per render" 0 "calls=$CALLS"

  render $mode 40 50 idle "$T/c-fresh.json"
  expect_rate $mode "idle uses cswap" "10%/20%"

  # stdin carries the other account's numbers (40/50 are account 2's), cswap's active is account 1
  render $mode 40 50 idle "$T/c-fresh.json"
  expect_rate $mode "switched account: active entry, not stdin's" "10%/20%"

  cswap_json 80 20 30 "$R5_PAST" > "$T/c-past.json"
  render $mode 40 50 idle "$T/c-past.json"
  expect_rate $mode "rolled-over window shows 0%" "0%/20%"

  render $mode 40 50 idle "$T/c-fresh.json" 1
  expect_rate $mode "cswap fails: stdin numbers" "40%/50%"
  case "$TXT" in *"hwap error:cswap_list_failed"*) check $mode "cswap fails: hwap error segment kept" 1 ;; *) check $mode "cswap fails: hwap error segment kept" 0 "segment missing" ;; esac

  echo '{"accounts":[{"number":1,"active":false,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":1},"sevenDay":{"pct":1}},"usageAgeSeconds":5}]}' > "$T/c-noactive.json"
  render $mode 40 50 idle "$T/c-noactive.json"
  expect_rate $mode "no active account: stdin numbers" "40%/50%"
  UNMANAGED_HINT='not managed by cswap: run cswap add'
  case "$TXT" in *"$UNMANAGED_HINT"*) check $mode "no active account: unmanaged hint shown" 1 ;; *) check $mode "no active account: unmanaged hint shown" 0 "hint missing" ;; esac
  case "$RAW" in *$'\e[1;38;2;224;104;104m⚠ '"$UNMANAGED_HINT"*) check $mode "unmanaged hint is red like the hwap error" 1 ;; *) check $mode "unmanaged hint is red like the hwap error" 0 "colour missing" ;; esac
  render $mode 40 50 idle "$T/c-fresh.json"
  case "$TXT" in *"$UNMANAGED_HINT"*) check $mode "active account ok: no unmanaged hint" 0 "hint shown" ;; *) check $mode "active account ok: no unmanaged hint" 1 ;; esac
  echo '{"accounts":[]}' > "$T/c-empty.json"
  render $mode 40 50 idle "$T/c-empty.json"
  case "$TXT" in *"$UNMANAGED_HINT"*) check $mode "empty account list: no unmanaged hint" 0 "hint shown" ;; *) check $mode "empty account list: no unmanaged hint" 1 ;; esac

  cswap_json 10 20 30 "$R5_FUT" relogin_required > "$T/c-relogin.json"
  render $mode 40 50 idle "$T/c-relogin.json"
  expect_rate $mode "active needs relogin: stdin numbers" "40%/50%"

  render $mode 40 50 none "$T/c-fresh.json"
  expect_rate $mode "no stamps counts as idle" "10%/20%"

  # stamps in the old location (<base>/<sid>/) are neither read nor migrated: the turn counts as idle
  STAMP_DIR_OVERRIDE="$SC_TMP_BASE" render $mode 41 51 running "$T/c-fresh.json"
  expect_rate $mode "old-location stamps are ignored" "10%/20%"

  # without the library the stamps are skipped (so even running stamps read as idle) but the line renders
  mv "$T/deploy/common-helpers.sh" "$T/deploy/common-helpers.sh.off"
  render $mode 41 51 running "$T/c-fresh.json"
  mv "$T/deploy/common-helpers.sh.off" "$T/deploy/common-helpers.sh"
  expect_rate $mode "missing library: renders, stamps skipped" "10%/20%"

  # ---- #20: active account can't be fetched, cswap's lastGoodUsage is its own last numbers ----
  lg_raw() { printf '%s' "$RAW" | sed -n 2p | sed 's/\x1b\[38;2;190;136;116m.*//'; }
  cat > "$T/c-lg.json" <<EOF
{"accounts":[
 {"number":1,"active":true,"usageStatus":"token_expired","disabled":false,"usage":null,"lastGoodUsage":{"fiveHour":{"pct":12,"resetsAt":"$R5_FUT"},"sevenDay":{"pct":34,"resetsAt":"$R7_FUT"}},"lastGoodAgeSeconds":400},
 {"number":2,"active":false,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":40,"resetsAt":"$R5_FUT"},"sevenDay":{"pct":50,"resetsAt":"$R7_FUT"}},"usageAgeSeconds":30}
]}
EOF
  render $mode 40 50 idle "$T/c-lg.json"
  expect_rate $mode "lastGoodUsage: its numbers, not stdin's" "12%/34%"
  printf '%s' "$TXT" | sed -n 2p | grep -q '(6m 40s ago)' && check $mode "lastGoodUsage: age shown" 1 || check $mode "lastGoodUsage: age shown" 0 "$(printf '%s' "$TXT" | sed -n 2p)"
  [ "$(lg_raw | grep -oP '\x1b\[2;[0-9;]*m' | wc -l)" -ge 2 ] && check $mode "lastGoodUsage: numbers dim" 1 || check $mode "lastGoodUsage: numbers dim" 0 "$(lg_raw | cat -v)"

  sed 's/"usageAgeSeconds":30/"usageAgeSeconds":30/; s/"lastGoodAgeSeconds":400/"lastGoodAgeSeconds":20/' "$T/c-lg.json" > "$T/c-lg-young.json"
  render $mode 40 50 idle "$T/c-lg-young.json"
  printf '%s' "$TXT" | sed -n 2p | grep -q '(20s ago)' && check $mode "lastGoodUsage: even a young one is dim with its age" 1 || check $mode "lastGoodUsage: even a young one is dim with its age" 0 "$(printf '%s' "$TXT" | sed -n 2p)"

  render $mode 41 51 running "$T/c-lg.json"
  expect_rate $mode "lastGoodUsage: mid-turn still uses stdin" "41%/51%"
  { ! printf '%s' "$TXT" | grep -q ' ago)'; } && check $mode "lastGoodUsage: mid-turn no age" 1 || check $mode "lastGoodUsage: mid-turn no age" 0 "ago present"

  sed "s/\"fiveHour\":{\"pct\":12,\"resetsAt\":\"$R5_FUT\"}/\"fiveHour\":{\"pct\":80,\"resetsAt\":\"$R5_PAST\"}/" "$T/c-lg.json" > "$T/c-lg-past.json"
  render $mode 40 50 idle "$T/c-lg-past.json"
  expect_rate $mode "lastGoodUsage: rolled-over window shows 0%" "0%/34%"

  # no lastGoodUsage at all: the old fallback (dim stdin, no age) stays
  echo '{"accounts":[{"number":1,"active":true,"usageStatus":"token_expired","disabled":false,"usage":null}]}' > "$T/c-lg-none.json"
  render $mode 40 50 idle "$T/c-lg-none.json"
  expect_rate $mode "no lastGoodUsage: stdin numbers" "40%/50%"
  { ! printf '%s' "$TXT" | grep -q ' ago)'; } && check $mode "no lastGoodUsage: no age" 1 || check $mode "no lastGoodUsage: no age" 0 "ago present"

  # a stale cache must not change anything and must stay untouched
  printf '99\n1893000000\n99\n1893000000\n' > "$CACHE"; before="$(cat "$CACHE")"; mt="$(stat -c %y "$CACHE")"
  KEEP_CACHE=1 render $mode 40 50 idle "$T/c-fresh.json"
  expect_rate $mode "poisoned cache is ignored" "10%/20%"
  KEEP_CACHE=1 render $mode 41 51 running "$T/c-fresh.json"
  [ -n "$before" ] && [ -n "$mt" ] && [ "$(cat "$CACHE")" = "$before" ] && [ "$(stat -c %y "$CACHE")" = "$mt" ] && check $mode "poisoned cache left untouched" 1 || check $mode "poisoned cache left untouched" 0 "cache changed"
  rm -f "$CACHE"

  # everything exhausted -> pause segment still shown
  cat > "$T/c-exh.json" <<EOF
{"accounts":[
 {"number":1,"active":true,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":97,"resetsAt":"$R5_FUT"},"sevenDay":{"pct":10,"resetsAt":"$R7_FUT"}},"usageAgeSeconds":30},
 {"number":2,"active":false,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":98,"resetsAt":"$R5_FUT"},"sevenDay":{"pct":10,"resetsAt":"$R7_FUT"}},"usageAgeSeconds":30}
]}
EOF
  render $mode 40 50 idle "$T/c-exh.json"
  case "$TXT" in *"Paused, resuming in"*) check $mode "pause segment still shown" 1 ;; *) check $mode "pause segment still shown" 0 "missing" ;; esac

  # spinner behaviour is unchanged by the shared stamp loader
  # A whole frame followed by its space, compared as a string: a grep bracket
  # expression of the frames matches any of their bytes outside a UTF-8 locale,
  # so a broken one-byte frame passed when run as root in a bare container.
  has_spinner_frame() {
    local f
    for f in ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏; do case "$1" in *"$f "*) return 0 ;; esac; done
    return 1
  }
  render $mode 40 50 idle "$T/c-fresh.json"
  case "$TXT" in *"🧊"*) check $mode "idle turn still shows the elapsed/idle segment" 1 ;; *) check $mode "idle turn still shows the elapsed/idle segment" 0 "no idle glyph" ;; esac
  render $mode 40 50 running "$T/c-fresh.json"
  case "$TXT" in *"🧊"*) check $mode "running turn shows spinner, not idle segment" 0 "idle glyph present" ;; *) has_spinner_frame "$(printf '%s' "$TXT" | sed -n 1p)" && check $mode "running turn shows spinner, not idle segment" 1 || check $mode "running turn shows spinner, not idle segment" 0 "no spinner glyph" ;; esac

  # ---- Task 3 rows (age and stale look) ----
  if [ -n "${STAGE3:-}" ]; then
    DIM='\x1b\[[0-9;]*\b2;'
    # the rate segment only: line 2 up to the account label's colour (the token counter after it is always dim)
    rate_raw() { printf '%s' "$RAW" | sed -n 2p | sed 's/\x1b\[38;2;190;136;116m.*//'; }
    stale_cj() { cswap_json "${2:-10}" 20 "$1" > "$T/c-age.json"; }

    stale_cj 180; render $mode 40 50 idle "$T/c-age.json"
    expect_rate $mode "age 180: numbers" "10%/20%"
    { ! printf '%s' "$TXT" | grep -q ' ago)' && ! rate_raw | grep -qP '\x1b\[2;'; } && check $mode "age 180: not stale" 1 || check $mode "age 180: not stale" 0 "ago or dim present"

    stale_cj 181; render $mode 40 50 idle "$T/c-age.json"
    expect_rate $mode "age 181: numbers" "10%/20%"
    printf '%s' "$TXT" | sed -n 2p | grep -q '(3m 1s ago)' && check $mode "age 181: suffix" 1 || check $mode "age 181: suffix" 0 "$(printf '%s' "$TXT" | sed -n 2p)"
    [ "$(rate_raw | grep -oP '\x1b\[2;[0-9;]*m' | wc -l)" -ge 2 ] && check $mode "age 181: both numbers dim" 1 || check $mode "age 181: both numbers dim" 0 "$(rate_raw | cat -v)"

    stale_cj 600; render $mode 40 50 idle "$T/c-age.json"
    printf '%s' "$TXT" | sed -n 2p | grep -q '(10m ago)' && check $mode "age 600: 10m" 1 || check $mode "age 600: 10m" 0 "$(printf '%s' "$TXT" | sed -n 2p)"
    stale_cj 7500; render $mode 40 50 idle "$T/c-age.json"
    printf '%s' "$TXT" | sed -n 2p | grep -q '(2h 5m ago)' && check $mode "age 7500: 2h 5m" 1 || check $mode "age 7500: 2h 5m" 0 "$(printf '%s' "$TXT" | sed -n 2p)"

    stale_cj 181 90; render $mode 40 50 idle "$T/c-age.json"
    rate_raw | grep -qP '\x1b\[2;38;2;224;104;104m90' && check $mode "stale red: dim red, no bold" 1 || check $mode "stale red: dim red, no bold" 0 "$(rate_raw | cat -v)"
    rate_raw | grep -qP '\x1b\[1;38;2;224;104;104mT-' && check $mode "stale red: T- suffix keeps bold" 1 || check $mode "stale red: T- suffix keeps bold" 0 "$(rate_raw | cat -v)"

    render $mode 41 51 running "$T/c-age.json"
    { ! printf '%s' "$TXT" | grep -q ' ago)' && ! rate_raw | grep -qP '\x1b\[2;'; } && check $mode "mid-turn: never dim, no age" 1 || check $mode "mid-turn: never dim, no age" 0 "$(rate_raw | cat -v)"

    render $mode 40 50 idle "$T/c-fresh.json" 1
    { ! printf '%s' "$TXT" | grep -q ' ago)' && [ "$(rate_raw | grep -oP '\x1b\[2;[0-9;]*m' | wc -l)" -ge 2 ]; } && check $mode "fallback: dim, no age" 1 || check $mode "fallback: dim, no age" 0 "$(rate_raw | cat -v)"
  fi

  # ---- #18: the statusline writes a per-account usage hint mid-turn ----
  E5=$((NOW+7200)); E7=$((NOW+259200)); HE="hwaptest-sl@example.invalid"; HF="$HD/usage-$HE-personal"
  hts() { date -u -d "@$1" +%FT%T.500000+00:00; }
  # hjson <p5> <r5> <p7> <r7> [status] [email]: account 1 active, account 2 (usable) other
  hjson() {
    cat <<EOF2
{"accounts":[
 {"number":1,"email":"${6:-$HE}","organizationUuid":"","active":true,"usageStatus":"${5:-ok}","disabled":false,"usage":{"fiveHour":{"pct":$1,"resetsAt":"$(hts $2)"},"sevenDay":{"pct":$3,"resetsAt":"$(hts $4)"}},"usageAgeSeconds":30,"lastGoodUsage":{"fiveHour":{"pct":$1,"resetsAt":"$(hts $2)"},"sevenDay":{"pct":$3,"resetsAt":"$(hts $4)"}},"lastGoodAgeSeconds":30},
 {"number":2,"email":"hwaptest-other@example.invalid","organizationUuid":"","active":false,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":0,"resetsAt":"$(hts $2)"},"sevenDay":{"pct":0,"resetsAt":"$(hts $4)"}},"usageAgeSeconds":30}
]}
EOF2
  }
  hhelper() { # json-file -> default helper answer, as the hook asks it
    local p; if [ "$mode" = jq ]; then p="$T/stub:$PATH"; else p="$T/stub:$T/nojqbin"; fi
    HWAP_HINT_DIR="$HD" STUB_JSON="$1" PATH="$p" "$BASH_BIN" "$T/deploy/hwap-helper.sh"
  }
  hcheck() { [ "$2" = 1 ] && check $mode "$1" 1 || check $mode "$1" 0 "$3"; }
  hjson 93 $E5 10 $E7 > "$T/h-ok.json"

  rm -rf "$HD"
  render $mode 41 51 running "$T/h-ok.json"
  hcheck "hint: dir missing is created, both windows written" "$([ "$(cat "$HF" 2>/dev/null)" = "41 $E5 51 $E7" ] && echo 1)" "'$(cat "$HF" 2>&1)'"
  hcheck "hint: one cswap call per render" "$([ "$CALLS" = 1 ] && echo 1)" "calls=$CALLS"
  hcheck "hint: line still renders" "$([ "$RATE" = "41%/51%" ] && echo 1)" "rate '$RATE'"

  mkdir -p "$HD"; printf '9 5 8 %s\n' "$E7" > "$HF"
  S_R7=$((E7+100)) render $mode 41 51 running "$T/h-ok.json"
  hcheck "hint: only 5h matches, 7d pair kept" "$([ "$(cat "$HF")" = "41 $E5 8 $E7" ] && echo 1)" "'$(cat "$HF")'"

  mkdir -p "$HD"; printf '9 5 8 %s\n' "$E7" > "$HF"; touch -d '2020-01-01' "$HF"; b="$(cat "$HF")"
  S_R5=$((E5+100)) S_R7=$((E7+100)) render $mode 41 51 running "$T/h-ok.json"
  hcheck "hint: neither matches, file untouched" "$([ "$(cat "$HF")" = "$b" ] && [ "$(stat -c %Y "$HF")" = "$(date -d 2020-01-01 +%s)" ] && echo 1)" "'$(cat "$HF")' $(stat -c %y "$HF")"

  # The file's mtime is when the reading last changed (the helper compares it with
  # cswap's last fetch), so a render that would write the same numbers leaves it alone.
  mkdir -p "$HD"; printf '41 %s 51 %s\n' "$E5" "$E7" > "$HF"; touch -d '2020-01-01' "$HF"
  render $mode 41 51 running "$T/h-ok.json"
  hcheck "hint: same numbers again, file untouched (mtime = last change)" "$([ "$(cat "$HF")" = "41 $E5 51 $E7" ] && [ "$(stat -c %Y "$HF")" = "$(date -d 2020-01-01 +%s)" ] && echo 1)" "'$(cat "$HF")' $(stat -c %y "$HF")"
  render $mode 42 51 running "$T/h-ok.json"
  hcheck "hint: changed numbers rewrite the file with a fresh mtime" "$([ "$(cat "$HF")" = "42 $E5 51 $E7" ] && [ "$(stat -c %Y "$HF")" -gt "$(date -d 2020-01-01 +%s)" ] && echo 1)" "'$(cat "$HF")' $(stat -c %y "$HF")"

  # A file older than cswap's last fetch (30 s ago) is superseded: its numbers must not
  # be carried along by the keep-the-higher rule, or one window changing (here 5h
  # rolls over) would re-date a stale 7d 99 as fresh, which is what a reset coupon hit.
  mkdir -p "$HD"; printf '89 %s 99 %s\n' "$((E5-9000))" "$E7" > "$HF"; touch -d '-10 minutes' "$HF"
  render $mode 8 2 running "$T/h-ok.json"
  hcheck "hint: superseded file does not keep its higher 7d pct" "$([ "$(cat "$HF")" = "8 $E5 2 $E7" ] && echo 1)" "'$(cat "$HF")'"
  hcheck "e2e: stale 7d 99 re-dated by a 5h rollover does not gate" "$([ "$(hhelper "$T/h-ok.json")" = ok ] && echo 1)" "$(hhelper "$T/h-ok.json")"
  mkdir -p "$HD"; printf '89 %s 99 %s\n' "$((E5-9000))" "$E7" > "$HF"
  render $mode 8 2 running "$T/h-ok.json"
  hcheck "hint: file fresher than cswap still keeps its higher 7d pct" "$([ "$(cat "$HF")" = "8 $E5 99 $E7" ] && echo 1)" "'$(cat "$HF")'"
  # only 5h matches and the file is superseded: the 7d pair it held is dropped, not kept
  mkdir -p "$HD"; printf '9 5 99 %s\n' "$E7" > "$HF"; touch -d '-10 minutes' "$HF"
  S_R7=$((E7+100)) render $mode 41 51 running "$T/h-ok.json"
  hcheck "hint: superseded file, only 5h matches: held 7d pair dropped" "$([ "$(cat "$HF")" = "41 $E5 0 0" ] && echo 1)" "'$(cat "$HF")'"

  # another session of the same account, older reading: same window keeps the higher pct
  mkdir -p "$HD"; printf '98 %s 99 %s\n' "$E5" "$E7" > "$HF"
  render $mode 96 50 running "$T/h-ok.json"
  hcheck "hint: same window, lower stdin does not lower the hint" "$([ "$(cat "$HF")" = "98 $E5 99 $E7" ] && echo 1)" "'$(cat "$HF")'"
  render $mode 99.5 100 running "$T/h-ok.json"
  hcheck "hint: same window, higher stdin raises the hint" "$([ "$(cat "$HF")" = "99.5 $E5 100 $E7" ] && echo 1)" "'$(cat "$HF")'"
  printf '98 %s 99 %s\n' "$((E5-9000))" "$((E7-9000))" > "$HF"
  render $mode 3 4 running "$T/h-ok.json"
  hcheck "hint: new window (different reset) replaces a higher old pct" "$([ "$(cat "$HF")" = "3 $E5 4 $E7" ] && echo 1)" "'$(cat "$HF")'"

  mkdir -p "$HD"; echo garbage > "$HF"
  S_R7=$((E7+100)) render $mode 41 51 running "$T/h-ok.json"
  hcheck "hint: corrupt file counts as 0 0 0 0 when half-matched" "$([ "$(cat "$HF")" = "41 $E5 0 0" ] && echo 1)" "'$(cat "$HF")'"

  rm -rf "$HD"
  render $mode 41 51 idle "$T/h-ok.json"
  hcheck "hint: idle writes nothing" "$([ ! -e "$HF" ] && echo 1)" "written"
  render $mode 41 51 none "$T/h-ok.json"
  hcheck "hint: no stamps writes nothing" "$([ ! -e "$HF" ] && echo 1)" "written"
  # #72: a non-ok account (cswap hands over lastGoodUsage) still gets the hint for
  # a window whose not yet passed lastGoodUsage reset equals Claude Code's.
  hjson 95 $E5 10 $E7 relogin_required > "$T/h-lg.json"
  render $mode 41 51 running "$T/h-lg.json"
  hcheck "hint: lastgood line writes the matching windows" "$([ "$(cat "$HF" 2>/dev/null)" = "41 $E5 51 $E7" ] && echo 1)" "'$(cat "$HF" 2>&1)'"
  rm -rf "$HD"
  render $mode 41 51 idle "$T/h-lg.json"
  hcheck "hint: lastgood line idle writes nothing" "$([ ! -e "$HF" ] && echo 1)" "written"
  rm -rf "$HD"
  hjson 50 $E5 10 $E7 token_expired > "$T/h72.json"
  render $mode 99 10 running "$T/h72.json"
  hcheck "e2e: non-ok account at 50% gets stdin's 99% as its hint" "$([ "$(cat "$HF" 2>/dev/null)" = "99 $E5 10 $E7" ] && echo 1)" "'$(cat "$HF" 2>&1)'"
  hcheck "e2e: that hint makes the helper switch away" "$([ "$(hhelper "$T/h72.json")" = "switch 2" ] && echo 1)" "$(hhelper "$T/h72.json")"
  # Just switched to a non-ok account: Claude Code's stdin is still the previous
  # account's (frozen at 98%, other resets), so nothing is written for this one.
  rm -rf "$HD"
  hjson 50 $((E5+100)) 10 $((E7+100)) token_expired > "$T/h72-sw.json"
  render $mode 98 10 running "$T/h72-sw.json"
  hcheck "hint: lastgood, previous account's frozen stdin (other resets) is not written" "$([ ! -e "$HF" ] && [ "$(hhelper "$T/h72-sw.json")" = ok ] && echo 1)" "'$(cat "$HF" 2>&1)' $(hhelper "$T/h72-sw.json")"
  # A lastGoodUsage window whose reset has passed is not data: nothing written.
  rm -rf "$HD"
  hjson 50 $((NOW-60)) 10 $((NOW-60)) token_expired > "$T/h72-past.json"
  S_R5=$((NOW-60)) S_R7=$((NOW-60)) render $mode 99 99 running "$T/h72-past.json"
  hcheck "hint: lastgood window already reset is not written" "$([ ! -e "$HF" ] && echo 1)" "'$(cat "$HF" 2>&1)'"
  echo '{"accounts":[{"number":1,"active":true,"usageStatus":"ok","disabled":false,"usage":{"fiveHour":{"pct":5,"resetsAt":"'"$(hts $E5)"'"},"sevenDay":{"pct":5,"resetsAt":"'"$(hts $E7)"'"}},"usageAgeSeconds":3}]}' > "$T/h-noemail.json"
  render $mode 41 51 running "$T/h-noemail.json"
  hcheck "hint: account without email writes nothing" "$([ -z "$(ls "$HD" 2>/dev/null)" ] && echo 1)" "$(ls "$HD" 2>&1)"
  NO_RL=1 render $mode 41 51 running "$T/h-ok.json"
  hcheck "hint: no rate_limits on stdin writes nothing, still renders" "$([ ! -e "$HF" ] && [ -n "$TXT" ] && echo 1)" "txt='$TXT'"

  : > "$T/afile"
  HINT_DIR_OVERRIDE="$T/afile/sub" render $mode 41 51 running "$T/h-ok.json"
  hcheck "hint: unwritable directory, statusline still renders" "$([ "$RATE" = "41%/51%" ] && echo 1)" "rate '$RATE' txt='$TXT'"

  # end to end: what the statusline wrote lifts the hook's answer
  rm -rf "$HD"
  hcheck "e2e: without hint cswap's 93 is ok" "$([ "$(hhelper "$T/h-ok.json")" = ok ] && echo 1)" "$(hhelper "$T/h-ok.json")"
  render $mode 98 10 running "$T/h-ok.json"
  hcheck "e2e: with the written hint the helper says switch 2" "$([ "$(hhelper "$T/h-ok.json")" = "switch 2" ] && echo 1)" "$(hhelper "$T/h-ok.json")"
  # A's stdin (reset E5) while cswap's active is B (reset differs by 100 s): nothing written, B's answer unchanged
  rm -rf "$HD"
  hjson 93 $((E5+100)) 10 $((E7+100)) ok hwaptest-b@example.invalid > "$T/h-b.json"
  render $mode 98 10 running "$T/h-b.json"
  hcheck "e2e: stdin of the previous account is not written for B" "$([ -z "$(ls "$HD" 2>/dev/null | grep '^usage-')" ] && [ "$(hhelper "$T/h-b.json")" = ok ] && echo 1)" "files='$(ls "$HD" 2>&1)'"

  # ---- #184: idle, the hint file's number is on screen when it is the newer one ----
  # Ages are hours apart so the seconds a render takes do not show in "(… ago)";
  # a young one is matched as a glob.
  # iw <pct> <reset-epoch|->: one cswap window
  iw() { if [ "$2" = - ]; then printf '{"pct":%s,"resetsAt":null}' "$1"; else printf '{"pct":%s,"resetsAt":"%s"}' "$1" "$(hts "$2")"; fi; }
  # ijson <usage-object> <age> [status]: with a status other than ok, the object and
  # the age are the account's lastGoodUsage ones
  ijson() {
    case "${3:-ok}" in
      ok) printf '{"accounts":[{"number":1,"email":"%s","active":true,"usageStatus":"ok","usage":%s,"usageAgeSeconds":%s}]}\n' "$HE" "$1" "$2" ;;
      *) printf '{"accounts":[{"number":1,"email":"%s","active":true,"usageStatus":"%s","usage":null,"lastGoodUsage":%s,"lastGoodAgeSeconds":%s}]}\n' "$HE" "$3" "$1" "$2" ;;
    esac > "$T/i.json"
  }
  # hint <age> <p5> <r5> <p7> <r7>: the hint file, last changed <age> seconds ago
  hint() { rm -rf "$HD"; mkdir -p "$HD"; printf '%s %s %s %s\n' "$2" "$3" "$4" "$5" > "$HF"; touch -d "@$(($(date +%s) - $1))" "$HF"; }
  # irow <label> <glob>: renders an idle session; the glob covers both numbers of
  # line 2 with their countdowns and "(… ago)"
  irow() {
    local seg
    render $mode 40 50 idle "$T/i.json"
    seg="$(printf '%s' "$TXT" | sed -n 2p | grep -oE '[0-9]+%(T-[0-9hms]+)?( \([^()]* ago\))?/[0-9]+%(T-[0-9hms]+)?( \([^()]* ago\))?')"
    hcheck "$1" "$([[ "$seg" == $2 ]] && echo 1)" "shows '$seg', want '$2'"
  }
  # irow_dim <label> <"yes|no yes|no">: whether each number of the last render is dimmed
  irow_dim() {
    local got
    got="$(lg_raw | grep -oP '\x1b\[[0-9;]*m(?=[0-9]+\x1b)' | head -2 | while IFS= read -r sgr; do case "$sgr" in $'\e[2;'*) echo yes ;; *) echo no ;; esac; done | paste -sd ' ')"
    hcheck "$1" "$([ "$got" = "$2" ] && echo 1)" "dim '$got', want '$2': $(lg_raw | cat -v)"
  }

  ijson "{\"sevenDay\":$(iw 63 $E7)}" 14400; hint 7200 0 0 68 $E7
  irow "idle hint: 7-day only account, newer and higher" "0%/68% (2h ago)"
  irow_dim "idle hint: 7-day only account, the 0% not given dims with the old number" "yes yes"
  ijson "{\"fiveHour\":$(iw 10 $E5)}" 14400; hint 7200 12 $E5 0 0
  irow "idle hint: 5-hour only, the age follows its own number" "12% (2h ago)/0%"
  irow_dim "idle hint: 5-hour only, the 0% not given dims with the old number" "yes yes"
  ijson "{\"sevenDay\":$(iw 63 $E7)}" 30; rm -rf "$HD"
  irow "idle hint: 7-day only, young: no age" "0%/63%"
  irow_dim "idle hint: 7-day only, young: neither is dim" "no no"

  both="{\"fiveHour\":$(iw 10 $E5),\"sevenDay\":$(iw 63 $E7)}"
  ijson "$both" 14400; hint 7200 12 $E5 68 $E7
  irow "idle hint: both windows from the file, one age" "12%/68% (2h ago)"
  irow_dim "idle hint: numbers 2 h old are dim" "yes yes"
  hcheck "idle hint: one cswap call per render" "$([ "$CALLS" = 1 ] && echo 1)" "calls=$CALLS"
  hcheck "idle hint: an idle render leaves the file alone" "$([ "$(cat "$HF")" = "12 $E5 68 $E7" ] && echo 1)" "'$(cat "$HF")'"
  hint 10 12 $E5 68 $E7
  irow "idle hint: file changed just now, no age" "12%/68%"
  irow_dim "idle hint: numbers seconds old are not dim" "no no"
  render $mode 41 51 running "$T/i.json"
  hcheck "idle hint: mid-turn screen still shows stdin" "$([ "$RATE" = "41%/51%" ] && ! printf '%s' "$TXT" | grep -q ' ago)' && echo 1)" "rate '$RATE'"

  hint 7200 12 $((E5+100)) 68 $((E7+100))
  irow "idle hint: other reset times" "10%/63% (4h ago)"
  hint 18000 12 $E5 68 $E7
  irow "idle hint: file older than cswap's fetch" "10%/63% (4h ago)"
  hint 7200 9 $E5 62 $E7
  irow "idle hint: lower than cswap" "10%/63% (4h ago)"
  hint 7200 10 $E5 63 $E7
  irow "idle hint: equal numbers take the newer time" "10%/63% (2h ago)"
  hint 7200 12 $((E5+3)) 68 $((E7-3))
  irow "idle hint: resets 3 s apart are the same window" "12%/68% (2h ago)"
  rm -rf "$HD"
  irow "idle hint: no file" "10%/63% (4h ago)"

  hint 7200 12 $((E5+100)) 68 $E7
  irow "idle hint: 5h from cswap, 7d from the file" "10% (4h ago)/68% (2h ago)"
  hint 7200 12 $E5 68 $((E7+100))
  irow "idle hint: 5h from the file, 7d from cswap" "12% (2h ago)/63% (4h ago)"
  hint 10 12 $E5 68 $((E7+100))
  irow "idle hint: one old number labels both" "12% ([0-9]*s ago)/63% (4h ago)"
  irow_dim "idle hint: only the old number is dim" "no yes"
  hint 7200 96 $E5 68 $((E7+100))
  irow "idle hint: the age follows the reset countdown" "96%T-[0-9]h[0-9][0-9]m (2h ago)/63% (4h ago)"
  ijson "$both" 30; hint 10 12 $E5 68 $((E7+100))
  irow "idle hint: two sources, both young, no age" "12%/63%"
  ijson "{\"fiveHour\":$(iw 0 -),\"sevenDay\":$(iw 63 $E7)}" 14400; hint 7200 12 $E5 68 $E7
  irow "idle hint: 5h without a reset keeps cswap's age" "0% (4h ago)/68% (2h ago)"
  ijson "{\"fiveHour\":$(iw 80 $((NOW-60))),\"sevenDay\":$(iw 63 $E7)}" 14400; hint 7200 90 $((NOW-60)) 68 $E7
  irow "idle hint: rolled-over window stays 0% with cswap's age" "0% (4h ago)/68% (2h ago)"
  # the reset passes after the helper picked the file's number, before the screen is
  # drawn: the override moves the statusline's clock only
  ijson "$both" 14400; hint 30 12 $E5 68 $E7
  STATUSLINE_CLOCK_OVERRIDE=$((E5+10)) irow "idle hint: 5h resets mid-render: 0% with cswap's age" "0% (4h ago)/68% ([0-9]*s ago)"
  irow_dim "idle hint: 5h resets mid-render: only the 0% is dim" "yes no"
  STATUSLINE_CLOCK_OVERRIDE=$((E7+10)) irow "idle hint: both reset mid-render: 0% pair with cswap's age" "0%/0% (4h ago)"
  irow_dim "idle hint: both reset mid-render: both dim" "yes yes"

  ijson "$both" 14400 token_expired; hint 7200 12 $E5 68 $E7
  irow "idle hint: lastGoodUsage, newer and higher" "12%/68% (2h ago)"
  hint 18000 12 $E5 68 $E7
  irow "idle hint: lastGoodUsage, file older than it" "10%/63% (4h ago)"
  hint 30 12 $E5 68 $E7
  irow "idle hint: lastGoodUsage, a fresh file number still has its age" "12%/68% ([0-9]*s ago)"
  irow_dim "idle hint: lastGoodUsage, fresh numbers are still dim" "yes yes"
  ijson "{\"sevenDay\":$(iw 63 $E7)}" 30 token_expired; rm -rf "$HD"
  irow "idle hint: lastGoodUsage, 7-day only" "0%/63% (30s ago)"
  irow_dim "idle hint: lastGoodUsage dims the window it does not give too" "yes yes"

  # neither window given needs a refusal on record: an empty usage is "usage none"
  rej="{\"rejected\":{\"resetsAt\":\"$(hts $E5)\"}}"
  ijson "$rej" 14400
  irow "no window given, old: said once after the pair" "0%/0% (4h ago)"
  irow_dim "no window given, old: both dim" "yes yes"
  ijson "$rej" 30
  irow "no window given, young: no age" "0%/0%"
  irow_dim "no window given, young: not dim" "no no"
  ijson "$rej" 30 token_expired
  irow "no window given, lastGoodUsage: age even when young" "0%/0% (30s ago)"
  irow_dim "no window given, lastGoodUsage: both dim" "yes yes"
  rm -rf "$HD"
done
exit $fail
