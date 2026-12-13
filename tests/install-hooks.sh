#!/usr/bin/env bash
# install_hooks.bash must be idempotent: re-registering the same hooks reports
# "no change" (exit 10) and leaves settings.json alone, even when another
# script registered hooks on the same events (#16). Run against both merge
# backends: jq, and python3 on a PATH without jq. `--remove` is covered too.
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
trap 'rm -rf "$ISO"' EXIT

INSTALL="$TESTS_DIR/../ansible/roles/claude_code/files/install_hooks.bash"
SETTINGS="$CLAUDE_CONFIG_DIR/settings.json"

# A PATH with python3 but no jq, so install_hooks.bash falls back to python.
NOJQ="$ISO/nojq-bin"
mkdir -p "$NOJQ"
for c in bash cat cp mv rm mkdir mktemp date python3 env dirname; do
  ln -s "$(command -v "$c")" "$NOJQ/$c"
done
iso_guard "$TESTS_DIR/fakes:$NOJQ" "$NOJQ"

# reg <backend> <script> <event-spec>...: register, print the exit code.
reg() {
  local backend="$1"; shift
  if [ "$backend" = python ]; then
    PATH="$TESTS_DIR/fakes:$NOJQ" bash "$INSTALL" "$@" >/dev/null 2>&1
  else
    bash "$INSTALL" "$@" >/dev/null 2>&1
  fi
  echo $?
}
# reg_err: like reg, but keeps stderr in $ISO/err.
reg_err() {
  local backend="$1"; shift
  if [ "$backend" = python ]; then
    PATH="$TESTS_DIR/fakes:$NOJQ" bash "$INSTALL" "$@" >/dev/null 2>"$ISO/err"
  else
    bash "$INSTALL" "$@" >/dev/null 2>"$ISO/err"
  fi
  echo $?
}
hwap() { reg "$1" /h/hwap.sh PreToolUse:691200 UserPromptSubmit:691200 Stop; }
ic()   { reg "$1" /h/ic.sh PostToolUse Stop PostCompact:691200 UserPromptSubmit; }
commands() { jq -c "[.hooks.$1[].hooks[0].command]" "$SETTINGS"; }

declare -A malformed_result register_malformed skip_result
for b in jq python; do
  rm -rf "${CLAUDE_CONFIG_DIR:?}"/*

  rc="$(hwap $b)"; [ "$rc" = 0 ] && pass "$b" "first registration changes settings.json" || bad "$b" "first registration" "rc=$rc"
  [ "$(cat "$SETTINGS.bak" 2>/dev/null)" = '{}' ] && pass "$b" "rewrite backs up the old file to settings.json.bak" || bad "$b" "first backup" "$(cat "$SETTINGS.bak" 2>&1)"
  rc="$(hwap $b)"; [ "$rc" = 10 ] && pass "$b" "same registration again is a no-op" || bad "$b" "same registration again" "rc=$rc"

  # Two scripts sharing Stop and UserPromptSubmit must both settle.
  ic "$b" >/dev/null
  before="$(cat "$SETTINGS")"; bak="$(cat "$SETTINGS.bak")"
  rc1="$(hwap $b)"; rc2="$(ic $b)"
  [ "$rc1/$rc2" = "10/10" ] && pass "$b" "scripts sharing events both settle" || bad "$b" "scripts sharing events" "hwap rc=$rc1 ic rc=$rc2"
  [ "$(cat "$SETTINGS")" = "$before" ] && pass "$b" "settled run leaves the file byte-identical" || bad "$b" "settled run" "file rewritten"
  [ "$(cat "$SETTINGS.bak")" = "$bak" ] && pass "$b" "settled run leaves the backup alone" || bad "$b" "settled run backup" "rewritten"

  # An entry someone else appended after ours (RTK does this on PreToolUse).
  jq '.hooks.PreToolUse += [{"matcher":"Bash","hooks":[{"type":"command","command":"rtk hook claude"}]}]' \
    "$SETTINGS" > "$ISO/s" && mv "$ISO/s" "$SETTINGS"
  rc="$(hwap $b)"
  [ "$rc" = 10 ] && pass "$b" "foreign entry after ours is not a change" || bad "$b" "foreign entry after ours" "rc=$rc"
  [ "$(commands PreToolUse)" = '["/h/hwap.sh","rtk hook claude"]' ] \
    && pass "$b" "foreign entry keeps its place" || bad "$b" "foreign entry order" "$(commands PreToolUse)"

  # Same content, different formatting (another writer re-serialized it).
  jq -c . "$SETTINGS" > "$ISO/s" && mv "$ISO/s" "$SETTINGS"
  compact="$(cat "$SETTINGS")"
  rc="$(hwap $b)"
  [ "$rc" = 10 ] && pass "$b" "formatting-only difference is not a change" || bad "$b" "formatting-only difference" "rc=$rc"
  [ "$(cat "$SETTINGS")" = "$compact" ] && pass "$b" "formatting-only difference leaves the file alone" || bad "$b" "formatting-only file" "rewritten"

  # A real change updates our entry where it stands.
  rc="$(reg $b /h/hwap.sh PreToolUse:60 UserPromptSubmit:691200 Stop)"
  [ "$rc" = 0 ] && pass "$b" "changed timeout is a change" || bad "$b" "changed timeout" "rc=$rc"
  [ "$(jq -c '[.hooks.PreToolUse[].hooks[0] | [.command, .timeout]]' "$SETTINGS")" = '[["/h/hwap.sh",60],["rtk hook claude",null]]' ] \
    && pass "$b" "changed entry is updated in place" || bad "$b" "changed entry" "$(jq -c '.hooks.PreToolUse' "$SETTINGS")"
  [ "$(commands Stop)" = '["/h/hwap.sh","/h/ic.sh"]' ] \
    && pass "$b" "other events keep their order" || bad "$b" "other events order" "$(commands Stop)"

  # Duplicated entries of our own collapse into one, at the first one's place.
  jq '.hooks.Stop += [{"hooks":[{"type":"command","command":"/h/hwap.sh"}]}]' \
    "$SETTINGS" > "$ISO/s" && mv "$ISO/s" "$SETTINGS"
  before="$(cat "$SETTINGS")"
  rc="$(reg $b /h/hwap.sh PreToolUse:60 UserPromptSubmit:691200 Stop)"
  [ "$rc" = 0 ] && [ "$(commands Stop)" = '["/h/hwap.sh","/h/ic.sh"]' ] \
    && pass "$b" "duplicate own entries collapse in place" || bad "$b" "duplicate own entries" "rc=$rc $(commands Stop)"
  [ "$(cat "$SETTINGS.bak")" = "$before" ] && pass "$b" "backup holds the file as it was before the latest rewrite" || bad "$b" "latest backup" "stale"

  # Every rewrite reuses the one backup file.
  n="$(find "$CLAUDE_CONFIG_DIR" -name 'settings.json.bak*' | wc -l)"
  [ "$n" = 1 ] && pass "$b" "only settings.json.bak is kept" || bad "$b" "backup files" "$n"

  # --remove deletes every registration of one script and nothing else.
  rm -rf "${CLAUDE_CONFIG_DIR:?}"/*
  hwap "$b" >/dev/null; ic "$b" >/dev/null
  # Foreign entries on both sides of ours, and a duplicate of the removed script.
  jq '.hooks.Stop = [{"matcher":"M","hooks":[{"type":"command","command":"foreign-1","timeout":7}]}] + .hooks.Stop
      + [{"hooks":[{"type":"command","command":"/h/ic.sh"}]}, {"hooks":[{"type":"command","command":"foreign-2"}]}]' \
    "$SETTINGS" > "$ISO/s" && mv "$ISO/s" "$SETTINGS"
  before="$(cat "$SETTINGS")"
  rc="$(reg $b --remove /h/ic.sh)"
  [ "$rc" = 0 ] && pass "$b" "--remove of a registered script changes settings.json" || bad "$b" "--remove" "rc=$rc"
  [ "$(jq -c '[.hooks[][].hooks[0].command] | index("/h/ic.sh")' "$SETTINGS")" = null ] \
    && pass "$b" "--remove leaves no registration of the script" || bad "$b" "--remove leftovers" "$(jq -c .hooks "$SETTINGS")"
  [ "$(commands Stop)" = '["foreign-1","/h/hwap.sh","foreign-2"]' ] \
    && pass "$b" "--remove keeps other entries and their order" || bad "$b" "--remove order" "$(commands Stop)"
  [ "$(commands PreToolUse)" = '["/h/hwap.sh"]' ] && [ "$(commands UserPromptSubmit)" = '["/h/hwap.sh"]' ] \
    && pass "$b" "--remove leaves the other script's other events alone" || bad "$b" "--remove other events" "$(jq -c .hooks "$SETTINGS")"
  # Whole entries, not just command names: a foreign entry's other fields (matcher,
  # timeout) must survive, and the result is exactly the file before minus our entries.
  want="$(printf '%s' "$before" | jq -c '.hooks |= (map_values(map(select(.hooks[0].command != "/h/ic.sh"))) | with_entries(select(.value | length > 0)))')"
  [ "$(jq -c . "$SETTINGS")" = "$want" ] \
    && pass "$b" "--remove keeps every other entry whole" || bad "$b" "--remove whole entries" "$(jq -c .hooks "$SETTINGS")"
  [ "$(cat "$SETTINGS.bak")" = "$before" ] && pass "$b" "--remove backs up the file as it was" || bad "$b" "--remove backup" "stale"
  [ "$(jq -c '.hooks | has("PostToolUse") or has("PostCompact")' "$SETTINGS")" = false ] \
    && pass "$b" "--remove drops an event left with no entry" || bad "$b" "--remove empty events" "$(jq -c '.hooks | keys' "$SETTINGS")"
  [ "$(jq -c '[.hooks[] | length == 0] | any' "$SETTINGS")" = false ] \
    && pass "$b" "--remove leaves no empty event array" || bad "$b" "--remove empty array" "$(jq -c .hooks "$SETTINGS")"
  after="$(cat "$SETTINGS")"; mtime="$(stat -c %y "$SETTINGS")"
  rc="$(reg $b --remove /h/ic.sh)"
  [ "$rc" = 10 ] && pass "$b" "--remove again is a no-op" || bad "$b" "--remove again" "rc=$rc"
  [ "$(cat "$SETTINGS")" = "$after" ] && [ "$(stat -c %y "$SETTINGS")" = "$mtime" ] \
    && pass "$b" "--remove again leaves the file untouched" || bad "$b" "--remove again file" "rewritten"

  # An event that was already empty is kept (it is not ours to drop), whether or
  # not anything else gets removed.
  echo '{"hooks":{"Empty":[],"Stop":[{"hooks":[{"type":"command","command":"/h/ic.sh"}]}]}}' > "$SETTINGS"
  rc="$(reg $b --remove /h/ic.sh)"
  [ "$rc" = 0 ] && [ "$(jq -c . "$SETTINGS")" = '{"hooks":{"Empty":[]}}' ] \
    && pass "$b" "--remove keeps an event that was already empty" || bad "$b" "--remove pre-empty event" "rc=$rc $(cat "$SETTINGS")"
  echo '{"hooks":{"Empty":[]}}' > "$SETTINGS"
  rc="$(reg $b --remove /h/ic.sh)"
  [ "$rc" = 10 ] && [ "$(jq -c . "$SETTINGS")" = '{"hooks":{"Empty":[]}}' ] \
    && pass "$b" "--remove with only an empty event is a no-op" || bad "$b" "--remove only empty event" "rc=$rc $(cat "$SETTINGS")"

  # Malformed events are left alone, and the well-formed ones beside them are still
  # cleaned. Both backends must agree on the result (compared after this loop).
  cat > "$SETTINGS" <<'JSON'
{"hooks":{
  "AsObject":{"hooks":[{"type":"command","command":"/h/ic.sh"}]},
  "AsNull":null,
  "AsString":"/h/ic.sh",
  "Mixed":["str",5,null,{"hooks":"/h/ic.sh"},{"hooks":["/h/ic.sh"]},{"hooks":[null]},{"hooks":[]},{"hooks":{"x":1}},{"matcher":"M"}],
  "Stop":[{"hooks":[{"type":"command","command":"foreign-1","timeout":7}]},{"hooks":[{"type":"command","command":"/h/ic.sh"}]}],
  "PostToolUse":[{"hooks":[{"type":"command","command":"/h/ic.sh"}]}]
}}
JSON
  before="$(jq -c .hooks "$SETTINGS")"
  rc="$(reg $b --remove /h/ic.sh)"
  [ "$rc" = 0 ] && pass "$b" "--remove with malformed events still changes settings.json" || bad "$b" "--remove malformed rc" "rc=$rc"
  [ "$(jq -c '.hooks | [.AsObject, .AsNull, .AsString, .Mixed]' "$SETTINGS")" = "$(printf '%s' "$before" | jq -c '[.AsObject, .AsNull, .AsString, .Mixed]')" ] \
    && pass "$b" "--remove leaves malformed events unchanged" || bad "$b" "--remove malformed events" "$(jq -c .hooks "$SETTINGS")"
  [ "$(jq -c '.hooks | [.Stop, has("PostToolUse")]' "$SETTINGS")" = '[[{"hooks":[{"type":"command","command":"foreign-1","timeout":7}]}],false]' ] \
    && pass "$b" "--remove still cleans the well-formed events beside them" || bad "$b" "--remove beside malformed" "$(jq -c .hooks "$SETTINGS")"
  malformed_result[$b]="$(jq -S -c . "$SETTINGS")"

  # Registering beside malformed entries (#77): they are kept as they are, in
  # their place, and our entry is still added or replaced. Both backends agree.
  cat > "$SETTINGS" <<'JSON'
{"hooks":{
  "Mixed":["str",5,null,{"hooks":"/h/ic.sh"},{"hooks":["/h/ic.sh"]},{"hooks":[null]},{"hooks":[]},{"hooks":{"x":1}},{"matcher":"M"}],
  "Stop":["str",{"hooks":[{"type":"command","command":"/h/ic.sh"}]},7]
}}
JSON
  rc="$(reg $b /h/ic.sh Mixed Stop:60)"
  [ "$rc" = 0 ] && pass "$b" "registering beside malformed entries changes settings.json" || bad "$b" "register malformed rc" "rc=$rc"
  [ "$(jq -c '.hooks.Mixed' "$SETTINGS")" = '["str",5,null,{"hooks":"/h/ic.sh"},{"hooks":["/h/ic.sh"]},{"hooks":[null]},{"hooks":[]},{"hooks":{"x":1}},{"matcher":"M"},{"hooks":[{"type":"command","command":"/h/ic.sh"}]}]' ] \
    && pass "$b" "registering keeps malformed entries and appends ours" || bad "$b" "register malformed append" "$(jq -c .hooks.Mixed "$SETTINGS" 2>&1)"
  [ "$(jq -c '.hooks.Stop' "$SETTINGS")" = '["str",{"hooks":[{"type":"command","command":"/h/ic.sh","timeout":60}]},7]' ] \
    && pass "$b" "registering replaces ours in place between malformed entries" || bad "$b" "register malformed in place" "$(jq -c .hooks.Stop "$SETTINGS" 2>&1)"
  register_malformed[$b]="$(jq -S -c . "$SETTINGS" 2>&1)"
  rc="$(reg $b /h/ic.sh Mixed Stop:60)"
  [ "$rc" = 10 ] && pass "$b" "registering beside malformed entries again is a no-op" || bad "$b" "register malformed again" "rc=$rc"

  # An event whose value is not an array (nor null) is not ours to rewrite: it is
  # skipped and left as it is, with one stderr line naming it, while the other
  # events are still registered (jq used to error out on it, python turned an
  # object into its key list and a string into its characters, and jq's `//`
  # would turn false into []).
  for v in '{"hooks":[]}' '"str"' '5' 'false' 'true'; do
    printf '{"hooks":{"Bad":%s,"Good":[]}}\n' "$v" > "$SETTINGS"
    rc="$(reg_err $b /h/ic.sh Bad Good)"
    { [ "$rc" = 0 ] && [ "$(jq -c .hooks.Bad "$SETTINGS")" = "$(printf '%s' "$v" | jq -c .)" ] \
      && [ "$(jq -c .hooks.Good "$SETTINGS")" = '[{"hooks":[{"type":"command","command":"/h/ic.sh"}]}]' ]; } \
      && pass "$b" "non-array event $v is skipped untouched, the next event is still registered" || bad "$b" "skip non-array event $v" "rc=$rc $(cat "$SETTINGS")"
    { [ "$(grep -c . "$ISO/err")" = 1 ] && grep -q 'hooks\.Bad .*not an array' "$ISO/err"; } \
      && pass "$b" "skipping $v names the event on stderr in one line" || bad "$b" "skip $v stderr" "$(cat "$ISO/err")"
    skip_result[$b:$v]="$(jq -S -c . "$SETTINGS")"
  done
  rm -f "$SETTINGS.bak"; echo '{"hooks":{"Bad":{}}}' > "$SETTINGS"; before="$(cat "$SETTINGS")"
  rc="$(reg_err $b /h/ic.sh Bad)"
  [ "$rc" = 10 ] && [ "$(cat "$SETTINGS")" = "$before" ] && [ ! -e "$SETTINGS.bak" ] \
    && pass "$b" "every event skipped is no change and leaves the file" || bad "$b" "all events skipped" "rc=$rc $(cat "$SETTINGS")"
  echo '{"hooks":{"Stop":null}}' > "$SETTINGS"
  rc="$(reg $b /h/ic.sh Stop)"
  [ "$rc" = 0 ] && [ "$(jq -c .hooks.Stop "$SETTINGS")" = '[{"hooks":[{"type":"command","command":"/h/ic.sh"}]}]' ] \
    && pass "$b" "registering on a null event treats it as missing" || bad "$b" "register null event" "rc=$rc $(cat "$SETTINGS")"

  # A "hooks" key that is null counts as missing; anything else that is not an
  # object fails the run in both backends and leaves the file.
  echo '{"hooks":null,"theme":"dark"}' > "$SETTINGS"
  rc="$(reg $b /h/ic.sh Stop)"
  [ "$rc" = 0 ] && [ "$(jq -c . "$SETTINGS")" = '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/h/ic.sh"}]}]},"theme":"dark"}' ] \
    && pass "$b" "null hooks counts as missing" || bad "$b" "null hooks" "rc=$rc $(cat "$SETTINGS")"
  for v in '[]' '"str"' '5' 'false'; do
    rm -f "$SETTINGS.bak"
    printf '{"hooks":%s}\n' "$v" > "$SETTINGS"; before="$(cat "$SETTINGS")"
    rc="$(reg $b /h/ic.sh Stop)"
    { [ "$rc" != 0 ] && [ "$rc" != 10 ] && [ "$(cat "$SETTINGS")" = "$before" ] && [ ! -e "$SETTINGS.bak" ]; } \
      && pass "$b" "hooks $v (not an object) fails and leaves the file" || bad "$b" "hooks $v" "rc=$rc $(cat "$SETTINGS")"
  done
  # A settings.json that does not parse, or whose top level is not an object,
  # fails the run in both backends and is left byte for byte (python used to
  # treat it as {} and overwrite it, wiping every other setting).
  for content in '{"theme":"dark",' '{"theme":"dark"} trailing' '[1,2]' '"str"'; do
    for mode in add remove; do
      rm -f "$SETTINGS.bak"
      printf '%s\n' "$content" > "$SETTINGS"; sum="$(cksum < "$SETTINGS")"
      if [ "$mode" = add ]; then rc="$(reg_err $b /h/ic.sh Stop)"; else rc="$(reg_err $b --remove /h/ic.sh)"; fi
      { [ "$rc" != 0 ] && [ "$rc" != 10 ] && [ "$(cksum < "$SETTINGS")" = "$sum" ] && [ ! -e "$SETTINGS.bak" ]; } \
        && pass "$b" "$mode on unparsable or non-object settings.json '$content' fails and leaves it byte for byte" \
        || bad "$b" "$mode unparsable '$content'" "rc=$rc $(cat "$SETTINGS")"
      [ -s "$ISO/err" ] && pass "$b" "$mode on '$content' says what went wrong on stderr" || bad "$b" "$mode unparsable '$content' stderr" "empty"
    done
  done

  # Failed runs leave no temporary file behind (each run gets an empty TMPDIR).
  rm -rf "$ISO/tmpd"; mkdir "$ISO/tmpd"
  echo '{"hooks":[]}' > "$SETTINGS"
  TMPDIR="$ISO/tmpd" reg $b /h/ic.sh Stop >/dev/null
  TMPDIR="$ISO/tmpd" reg $b --remove /h/ic.sh >/dev/null
  n="$(find "$ISO/tmpd" -mindepth 1 | wc -l)"
  [ "$n" = 0 ] && pass "$b" "failed and no-change runs leave no temporary file" || bad "$b" "temp files left" "$(ls "$ISO/tmpd")"

  # Nothing to remove from: no hooks key, or no file. Never create settings.json.
  echo '{"theme":"dark"}' > "$SETTINGS"
  rc="$(reg $b --remove /h/ic.sh)"
  [ "$rc" = 10 ] && [ "$(cat "$SETTINGS")" = '{"theme":"dark"}' ] \
    && pass "$b" "--remove without a hooks key is a no-op" || bad "$b" "--remove no hooks key" "rc=$rc $(cat "$SETTINGS")"
  rm -f "$SETTINGS" "$SETTINGS.bak"
  rc="$(reg $b --remove /h/ic.sh)"
  [ "$rc" = 10 ] && [ ! -e "$SETTINGS" ] \
    && pass "$b" "--remove without settings.json does not create it" || bad "$b" "--remove no file" "rc=$rc exists=$([ -e "$SETTINGS" ] && echo yes || echo no)"

  # --remove takes exactly one script and no events.
  rc="$(reg $b --remove /h/ic.sh Stop)"
  [ "$rc" = 2 ] && pass "$b" "--remove with an event is a usage error" || bad "$b" "--remove with event" "rc=$rc"
  rc="$(reg $b --remove)"
  [ "$rc" = 2 ] && pass "$b" "--remove without a script is a usage error" || bad "$b" "--remove no script" "rc=$rc"

  # Upgrade from a machine that has both old hooks: the role's own sequence
  # (register the two old scripts, --remove both, register smart-compact.sh on
  # the union of their events) leaves one registration per event, and a second
  # pass changes nothing. Someone else's hook sits first on every event.
  rm -rf "${CLAUDE_CONFIG_DIR:?}"/*
  events="PreToolUse PostToolUse UserPromptSubmit Stop Notification PreCompact PostCompact SessionStart"
  seed='{"hooks":{}}'
  for e in $events; do
    seed="$(printf '%s' "$seed" | jq -c --arg e "$e" '.hooks[$e] = [{"hooks":[{"type":"command","command":("foreign-" + $e)}]}]')"
  done
  printf '%s\n' "$seed" > "$SETTINGS"
  OLD_IC=/h/ideal-compact.sh
  OLD_HW=/h/high-watermark-auto-pause.sh
  NEW=/h/smart-compact.sh
  # What the role runs, in its order. Prints the three exit codes.
  role_steps() {
    local r3 r4 r5
    r3="$(reg $b --remove $OLD_IC)"
    r4="$(reg $b --remove $OLD_HW)"
    r5="$(reg $b $NEW PreToolUse:691200 PostToolUse UserPromptSubmit:691200 Stop Notification PreCompact PostCompact:691200 SessionStart)"
    echo "$r3/$r4/$r5"
  }
  # The old role versions, which put both scripts on the machine.
  r1="$(reg $b $OLD_HW PreToolUse:691200 UserPromptSubmit:691200 Stop PostToolUse PreCompact PostCompact:691200 SessionStart)"
  r2="$(reg $b $OLD_IC PostToolUse Stop Notification PreCompact PostCompact:691200 SessionStart UserPromptSubmit)"
  [ "$r1/$r2" = "0/0" ] && pass "$b" "both old scripts register on the seeded file" || bad "$b" "old registrations" "$r1/$r2"
  rcs="$(role_steps)"
  [ "$rcs" = "0/0/0" ] && pass "$b" "upgrade steps each change settings.json" || bad "$b" "upgrade rcs" "$rcs"
  want='[["Notification",[["foreign-Notification",null],["/h/smart-compact.sh",null]]],["PostCompact",[["foreign-PostCompact",null],["/h/smart-compact.sh",691200]]],["PostToolUse",[["foreign-PostToolUse",null],["/h/smart-compact.sh",null]]],["PreCompact",[["foreign-PreCompact",null],["/h/smart-compact.sh",null]]],["PreToolUse",[["foreign-PreToolUse",null],["/h/smart-compact.sh",691200]]],["SessionStart",[["foreign-SessionStart",null],["/h/smart-compact.sh",null]]],["Stop",[["foreign-Stop",null],["/h/smart-compact.sh",null]]],["UserPromptSubmit",[["foreign-UserPromptSubmit",null],["/h/smart-compact.sh",691200]]]]'
  got="$(jq -c '[.hooks | to_entries | sort_by(.key)[] | [.key, [.value[].hooks[] | [.command, .timeout]]]]' "$SETTINGS")"
  [ "$got" = "$want" ] && pass "$b" "upgrade leaves foreign hooks first and smart-compact.sh once per event with its timeout" || bad "$b" "upgrade result" "$got"
  grep -q 'ideal-compact\|high-watermark' "$SETTINGS" \
    && bad "$b" "upgrade leaves old scripts behind" "$(grep -c 'ideal-compact\|high-watermark' "$SETTINGS") lines" \
    || pass "$b" "upgrade leaves no registration of either old script"
  before="$(cat "$SETTINGS")"
  rcs="$(role_steps)"
  [ "$rcs" = "10/10/10" ] && pass "$b" "second upgrade pass: every step is a no-op" || bad "$b" "second upgrade pass" "$rcs"
  [ "$(cat "$SETTINGS")" = "$before" ] && pass "$b" "second upgrade pass leaves the file byte-identical" || bad "$b" "second pass file" "rewritten"
done

[ "${malformed_result[jq]}" = "${malformed_result[python]}" ] \
  && pass both "--remove on malformed settings.json gives the same result in both backends" \
  || bad both "--remove malformed backends differ" "jq=${malformed_result[jq]} python=${malformed_result[python]}"

[ "${register_malformed[jq]}" = "${register_malformed[python]}" ] \
  && pass both "registering beside malformed entries gives the same result in both backends" \
  || bad both "register malformed backends differ" "jq=${register_malformed[jq]} python=${register_malformed[python]}"
for v in '{"hooks":[]}' '"str"' '5' 'false' 'true'; do
  [ "${skip_result[jq:$v]}" = "${skip_result[python:$v]}" ] \
    && pass both "skipping non-array event $v gives the same result in both backends" \
    || bad both "skip $v backends differ" "jq=${skip_result[jq:$v]} python=${skip_result[python:$v]}"
done

exit $fail
