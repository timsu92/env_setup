#!/usr/bin/env bash
# The account requests use while cswap has one pinned. Every case runs with jq and with python3 only.
# Usage: request-account.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/isolation.sh"
source "$TESTS_DIR/lib/rows.sh"
SRC="$TESTS_DIR/../ansible/roles/claude_code/files"
T="$(mktemp -d)"
trap 'rm -rf "$T" "$ISO"' EXIT
# (with CLAUDE_CONFIG_DIR a session has its own login and no pin applies)
unset CLAUDE_CONFIG_DIR
BASH_BIN="$(command -v bash)"

cp "$SRC/common-helpers.sh" "$SRC"/smart-compact-*.sh "$T/"
mkdir -p "$T/nojq" "$T/nocswap"
for b in bash python3 cat date id basename dirname; do
  ln -s "$(command -v "$b")" "$T/nojq/$b"; ln -s "$(command -v "$b")" "$T/nocswap/$b"
done
ln -s "$(command -v jq)" "$T/nocswap/jq"
ln -s "$TESTS_DIR/fakes/cswap" "$T/nojq/cswap"; ln -s "$TESTS_DIR/fakes/tmux" "$T/nojq/tmux"
iso_guard "$T/nojq" "$T/nojq"
paths() { if [ "$1" = jq ]; then printf '%s' "$PATH"; else printf '%s' "$T/nojq"; fi; }

DATA="$XDG_DATA_HOME/claude-swap"
K1=one@example.com-org-1 K2=two@example.com-org_2
# login <email> <org> [<home>]: what ~/.claude.json names
login() {
  printf '{"oauthAccount":{"emailAddress":"%s","organizationUuid":"%s"}}' "$1" "$2" > "${3:-$HOME}/.claude.json"
}
# roster <active number> [<data dir>]: cswap's sequence.json
roster() {
  mkdir -p "${2:-$DATA}"
  cat > "${2:-$DATA}/sequence.json" <<EOF
{"activeAccountNumber": $1, "accounts": {
  "1": {"email": "one@example.com", "organizationUuid": "org-1", "alias": "uno"},
  "2": {"email": "two@example.com", "organizationUuid": "org/2", "alias": "dos"},
  "3": {"email": "two@example.com", "organizationUuid": "", "alias": ""},
  "4": {"organizationUuid": "org-4"}}}
EOF
}
record() { printf '{"remoteControl":{"pinnedEmail":"%s","pinnedOrganizationUuid":"org-1"}}' "${1-one@example.com}"; }
# world: account 1 pinned (identity file and record, as `cswap pin 1` leaves them), requests on account 2
world() {
  rm -rf "$DATA" "$HOME/.local" "$HOME/.claude.json"
  login one@example.com org-1
  mkdir -p "$DATA/pin-proxy"
  printf '{}' > "$DATA/pin-proxy/pin-identity.json"
  record > "$DATA/settings.json"
  roster 2
}
unpinned_record() { rm -f "$DATA/pin-proxy/pin-identity.json"; }

obs_key() { PATH="${2:-$(paths "$1")}" "$BASH_BIN" -c '. "$1"; __obs_key' _ "$T/common-helpers.sh"; }
# key_row <label> <want> <what> [<PATH>]
key_row() {
  local mode got
  for mode in jq python; do
    [ -z "${4:-}" ] || [ "$mode" = jq ] || continue
    got="$(obs_key "$mode" "${4:-}")"
    if [ "$got" = "$2" ]; then pass "$mode" "$1: $3"; else bad "$mode" "$1: $3" "want '$2', got '$got'"; fi
  done
}

world; key_row pinned "$K2" "pinned: the active account of sequence.json, not the one .claude.json names"
world; roster 3; key_row same-email "two@example.com-personal" "two accounts with one email: told apart by the number"
world; unpinned_record; key_row record-only "$K2" "no identity file: the record in settings.json is enough"
world; rm "$DATA/settings.json"; key_row identity-only "$K2" "no record: the identity file is enough"
world; : > "$DATA/pin-cleared"; key_row identity-cleared "$K2" "pin-cleared next to an identity file: still pinned"
world; unpinned_record; : > "$DATA/pin-cleared"; key_row cleared "$K1" "pin-cleared and no identity file: not pinned"
world; unpinned_record; rm "$DATA/settings.json"; key_row folder-left "$K1" "pin-proxy/ alone, as after cswap pin --clear: not pinned"
world; unpinned_record; record "" > "$DATA/settings.json"; key_row record-empty "$K1" "an empty pinnedEmail: not pinned"
world; unpinned_record; printf '{"remoteControl":{}}' > "$DATA/settings.local.json"
key_row local-merge "$K2" "settings.local.json merges into the section key by key"
world; unpinned_record; record "" > "$DATA/settings.local.json"; key_row local-wins "$K1" "settings.local.json wins: an empty pinnedEmail there unpins"
world; unpinned_record; rm "$DATA/settings.json"; record > "$DATA/settings.local.json"; key_row local-only "$K2" "the record only in settings.local.json"
world; unpinned_record; printf '{nope' > "$DATA/settings.local.json"; key_row local-broken "$K2" "a broken settings.local.json changes nothing"
world; unpinned_record; printf '[1]' > "$DATA/settings.json"; key_row record-not-object "$K1" "settings.json not an object: not pinned"
world; rm -r "$DATA/pin-proxy"; key_row never-pinned "$K1" "no pin-proxy/: .claude.json"
world; rm "$DATA/sequence.json"; key_row no-roster "$K1" "no sequence.json: .claude.json"
world; printf '{nope' > "$DATA/sequence.json"; key_row broken-roster "$K1" "a broken sequence.json: .claude.json"
world; printf '[]' > "$DATA/sequence.json"; key_row list-roster "$K1" "a sequence.json that is a list: .claude.json"
world; roster 9; key_row no-number "$K1" "the active number names no account: .claude.json"
world; roster null; key_row null-number "$K1" "no active number: .claude.json"
world; roster 4; key_row no-email "$K1" "the account has no email: .claude.json"
world; key_row no-cswap "$K1" "cswap not installed: what it left behind is not read" "$T/nocswap"

world; mkdir -p "$T/own"; login three@example.com org-3 "$T/own"
CLAUDE_CONFIG_DIR="$T/own" key_row own-config "three@example.com-org-3" "CLAUDE_CONFIG_DIR: the session's own config, whatever is pinned"

world; mv "$DATA" "$T/moved"; mkdir -p "$HOME/.local/share"; mv "$T/moved" "$HOME/.local/share/claude-swap"
XDG_DATA_HOME=relative/dir key_row xdg-relative "$K2" "a relative XDG_DATA_HOME is ignored: ~/.local/share"
( unset XDG_DATA_HOME; fail=0; key_row xdg-unset "$K2" "no XDG_DATA_HOME: ~/.local/share"; exit "$fail" ) || fail=1

# (cswap expands a leading ~ itself: a systemd unit or a Dockerfile sets it unexpanded)
world; mv "$DATA" "$T/moved"; mkdir -p "$HOME/data"; mv "$T/moved" "$HOME/data/claude-swap"
XDG_DATA_HOME='~/data' key_row xdg-tilde "$K2" "a literal ~/ in XDG_DATA_HOME is \$HOME"
rm -rf "$HOME/data"
world; mv "$DATA" "$HOME/claude-swap"
XDG_DATA_HOME='~' key_row xdg-tilde-alone "$K2" "and ~ alone"
rm -rf "$HOME/claude-swap"

world; cp "$DATA/sequence.json" "$T/one-roster"; cat "$T/one-roster" >> "$DATA/sequence.json"
key_row two-rosters "$K1" "a sequence.json holding two documents is broken: .claude.json"

# control characters in an alias: the same ones go on both paths
world; printf '{"activeAccountNumber":2,"accounts":{"2":{"email":"two@example.com","alias":"d\\u0009\\u007f\\u0085o\\u009bs"}}}' > "$DATA/sequence.json"
for mode in jq python; do
  got="$(PATH="$(paths "$mode")" "$BASH_BIN" -c '. "$1"; __request_account' _ "$T/common-helpers.sh" | sed -n 3p)"
  if [ "$got" = dos ]; then pass "$mode" "control-chars: C0, DEL and C1 are taken out of the alias"
  else bad "$mode" "control-chars: C0, DEL and C1 are taken out of the alias" "want 'dos', got $(printf %q "$got")"; fi
done

# without a pin the only JSON read is .claude.json
mkdir -p "$T/count"
printf '#!%s\necho >> "%s"\nexec "%s" "$@"\n' "$BASH_BIN" "$T/jq.calls" "$(command -v jq)" > "$T/count/jq"; chmod +x "$T/count/jq"
for setup in never-pinned:'rm -r "$DATA/pin-proxy"' folder-left:'unpinned_record; rm "$DATA/settings.json"'; do
  world; eval "${setup#*:}"; : > "$T/jq.calls"
  PATH="$T/count:$PATH" "$BASH_BIN" -c '. "$1"; __obs_key >/dev/null' _ "$T/common-helpers.sh"
  got="$(wc -l < "$T/jq.calls")"
  if [ "$got" = 1 ]; then pass jq "cost-${setup%%:*}: one jq run"; else bad jq "cost-${setup%%:*}: one jq run" "$got runs"; fi
done

# ---- /smart-compact-skip ----
# The skip belongs to the request account: the pinned one's stale or missing usage hint must not expire it.
R5=2000000000 R7=2000500000
mkdir -p "$T/sdir"
printf 'phase=standby\nskip=1\nskip_key=%s\nskip_win=5h\nskip_resets=%s\n' "$K2" "$R5" > "$T/sdir/smart-compact-state"
for stale in with without; do
  world; rm -rf "$HWAP_HINT_DIR"; mkdir -p "$HWAP_HINT_DIR"
  printf '10 %s 10 %s\n' "$R5" "$R7" > "$HWAP_HINT_DIR/usage-$K2"
  [ "$stale" = without ] || printf '10 %s 10 %s\n' "$((R5 - 9000))" "$R7" > "$HWAP_HINT_DIR/usage-$K1"
  for mode in jq python; do
    if PATH="$(paths "$mode")" "$BASH_BIN" -c '. "$1"; __session_skips "$2"' _ "$T/smart-compact-common.sh" "$T/sdir"
    then pass "$mode" "skip-$stale-stale-hint: the skip holds"
    else bad "$mode" "skip-$stale-stale-hint: the skip holds" "taken as expired"
    fi
  done
done

# ---- the statusline's account name ----
mkdir -p "$T/sl" "$T/sl-alone"
cp "$SRC/statusline.sh" "$SRC/common-helpers.sh" "$T/sl/"
cp "$SRC/statusline.sh" "$T/sl-alone/"
# sl <mode> [<dir>]: the statusline's output without colours
sl() {
  printf '{"model":{"display_name":"test"},"workspace":{"current_dir":"/tmp"},"context_window":{"total_input_tokens":1000,"context_window_size":10000}}' \
    | STATUSLINE_COLS=200 PATH="$(paths "$1")" "$BASH_BIN" "$T/${2:-sl}/statusline.sh" 2>"$T/sl.err" | sed 's/\x1b\[[0-9;]*m//g'
}
# sl_row <label> <name shown> <name not shown> <what> [<dir>]
sl_row() {
  local mode got
  for mode in jq python; do
    got="$(sl "$mode" "${5:-sl}")"
    if grep -qF -- "$2" <<< "$got" && ! grep -qF -- "$3" <<< "$got" && grep -qF '1k/10k' <<< "$got" && [ ! -s "$T/sl.err" ]; then
      pass "$mode" "$1: $4"
    else bad "$mode" "$1: $4" "got '$got' $(cat "$T/sl.err")"; fi
  done
}
for b in sed awk tr cut head git tput; do ln -s "$(command -v "$b")" "$T/nojq/$b"; done

world; sl_row sl-pinned dos uno "pinned: the request account's alias"
world; roster 3; sl_row sl-no-alias two@example.com -personal "pinned: its email when it has no alias, not the other account's of that email"
world; rm -r "$DATA/pin-proxy"; sl_row sl-unpinned uno dos "nothing pinned: the alias found by .claude.json's email, as before"
# twins <org of 1> <alias of 1> <org of 2> <alias of 2>: nothing pinned, two accounts of one email (no alias: no key,
# as cswap leaves it)
twins() {
  local a1='' a2=''
  [ -z "$2" ] || a1=",\"alias\":\"$2\""
  [ -z "$4" ] || a2=",\"alias\":\"$4\""
  world; rm -r "$DATA/pin-proxy"
  printf '{"activeAccountNumber":1,"accounts":{"1":{"email":"one@example.com","organizationUuid":"%s"%s},"2":{"email":"one@example.com","organizationUuid":"%s"%s}}}' \
    "$1" "$a1" "$3" "$a2" > "$DATA/sequence.json"
}
twins org-1 uno org-2 dos; login one@example.com org-2; sl_row sl-twin-second dos uno "two accounts of one email: the alias of the organization logged in to"
twins org-1 uno org-2 dos; sl_row sl-twin-first uno dos "and the other way round"
twins org-1 uno org-2 ''; login one@example.com org-2; sl_row sl-twin-no-alias one@example.com uno "the account has no alias: its email, not the other account's alias"
twins org-1 '' org-2 dos; sl_row sl-twin-no-alias-first one@example.com dos "the same when it comes first"
twins org-1 uno org-2 dos; login one@example.com org-3; sl_row sl-twin-unknown one@example.com uno "an organization cswap doesn't have: the email"
twins org-1 uno '' dos; login one@example.com org-3; sl_row sl-twin-no-org dos uno "the account cswap has no organization for can be any"
twins org-1 uno org-2 dos; login one@example.com ''; sl_row sl-login-no-org uno dos "the login names no organization: the first account of that email"
twins org-1 uno '' dos; login one@example.com ''; sl_row sl-both-no-org dos uno "but one without an organization too goes first"
world; unpinned_record; rm "$DATA/settings.json"; sl_row sl-cleared uno dos "after cswap pin --clear: .claude.json again"
world; printf '{nope' > "$DATA/sequence.json"; sl_row sl-broken one@example.com dos "a broken sequence.json: .claude.json's email"
world; sl_row sl-alone uno dos "no common-helpers.sh: .claude.json's account, the rest still drawn" sl-alone

exit $fail
