#!/usr/bin/env bash
# install_plugin_options.py adds the plugin options settings.json lacks, keeps
# the values already there and lists every option that differs from the role's.
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
trap 'rm -rf "$ISO"' EXIT

INSTALL="$TESTS_DIR/../ansible/roles/claude_code/files/install_plugin_options.py"
SETTINGS="$CLAUDE_CONFIG_DIR/settings.json"
WANT='{"p@m": {"theme": "everforest", "clock": "24h"}}'

run() { PLUGIN_OPTIONS="$1" python3 "$INSTALL" >"$ISO/out" 2>"$ISO/err"; echo $?; }
opts() { jq -cS '.pluginConfigs["p@m"].options' "$SETTINGS"; }
check() { if [ "$2" = "$3" ]; then pass options "$1"; else bad options "$1" "got=$2 want=$3"; fi; }

rm -rf "${CLAUDE_CONFIG_DIR:?}"/*
check "no settings.json: nothing to do" "$(run "$WANT")" 10
check "no settings.json is not created" "$(ls "$CLAUDE_CONFIG_DIR")" ""

echo '{"env":{"A":"1"}}' >"$SETTINGS"
chmod 600 "$SETTINGS"
check "missing options are written" "$(run "$WANT")" 0
check "written values" "$(opts)" '{"clock":"24h","theme":"everforest"}'
check "other keys survive" "$(jq -r .env.A "$SETTINGS")" 1
check "file mode survives" "$(stat -c %a "$SETTINGS")" 600
check "old file is backed up" "$(jq -c . "$SETTINGS.bak")" '{"env":{"A":"1"}}'
check "no difference is reported" "$(cat "$ISO/out")" ""

before="$(cat "$SETTINGS")"
check "second run is a no-op" "$(run "$WANT")" 10
check "no-op leaves the file byte-identical" "$(cat "$SETTINGS")" "$before"

echo '{"pluginConfigs":{"p@m":{"options":{"theme":"nord","messageNav":true}}}}' >"$SETTINGS"
check "partial options are completed" "$(run "$WANT")" 0
check "local values win" "$(opts)" '{"clock":"24h","messageNav":true,"theme":"nord"}'
check "differences are reported" "$(cat "$ISO/out")" \
  'p@m messageNav: this machine true, role unset
p@m theme: this machine "nord", role "everforest"'
check "differences are reported without a change too" "$(run "$WANT"; cat "$ISO/out")" \
  '10
p@m messageNav: this machine true, role unset
p@m theme: this machine "nord", role "everforest"'

echo '{oops' >"$SETTINGS"
rc="$(run "$WANT")"
check "invalid JSON fails" "$([ "$rc" != 0 ] && [ "$rc" != 10 ] && echo failed)" failed
check "invalid JSON is left alone" "$(cat "$SETTINGS")" '{oops'

mkdir -p "$ISO/dot" && echo '{}' >"$ISO/dot/settings.json" && ln -sf "$ISO/dot/settings.json" "$SETTINGS"
run "$WANT" >/dev/null
check "symlinked settings.json stays a symlink" "$([ -L "$SETTINGS" ] && echo link)" link
check "its target gets the options" "$(jq -r '.pluginConfigs["p@m"].options.theme' "$ISO/dot/settings.json")" everforest

# A marketplace removal deletes the saved options: --save before it, restore after.
SAVED="$CLAUDE_CONFIG_DIR/plugin-options.saved.json"
save() { python3 "$INSTALL" --save >"$ISO/out" 2>"$ISO/err"; echo $?; }
rm -rf "${CLAUDE_CONFIG_DIR:?}"/*
check "save without settings.json is fine" "$(save)" 0
echo '{"env":{"A":"1"},"pluginConfigs":{"p@m":{"options":{"theme":"nord"}},"q@m":{"mcpServers":{"s":{"k":"v"}}}}}' >"$SETTINGS"
check "save succeeds" "$(save)" 0
check "saved copy is private" "$(stat -c %a "$SAVED")" 600
check "only plugin configs are saved" "$(jq -c 'keys' "$SAVED")" '["pluginConfigs"]'
echo '{}' >"$SETTINGS"
check "a second save after the removal keeps the first" "$(save; jq -r '.pluginConfigs["p@m"].options.theme' "$SAVED")" '0
nord'
check "restore changes settings.json" "$(run "$WANT")" 0
check "saved values win over the role's" "$(opts)" '{"clock":"24h","theme":"nord"}'
check "plugins outside the role are restored too" "$(jq -c '.pluginConfigs["q@m"]' "$SETTINGS")" '{"mcpServers":{"s":{"k":"v"}}}'
check "saved copy is removed once restored" "$([ -e "$SAVED" ] || echo gone)" gone

exit "$fail"
