#!/usr/bin/env bash
set -u

# Relative to this script (~/.claude/), shared with the smart compact hook scripts (hooks/smart-compact*.sh).
__HELPER_PATH="$(dirname "${BASH_SOURCE[0]}")/hwap-helper.sh"
# Path helpers for the turn stamps. Optional: without the library the stamps
# are skipped and everything else still renders.
__HELPERS_LIB="$(dirname "${BASH_SOURCE[0]}")/common-helpers.sh"
# shellcheck source=common-helpers.sh
[ -r "$__HELPERS_LIB" ] && . "$__HELPERS_LIB"

INPUT="$(cat)"
export INPUT_JSON="$INPUT"

# Terminal width. Honors STATUSLINE_COLS env override (used by tests); otherwise
# the COLUMNS Claude Code sets, then tput, finally 80.
STATUSLINE_COLS=${STATUSLINE_COLS:-${COLUMNS:-$(tput cols 2>/dev/null || echo 80)}}

# Visible-character length: strip CSI SGR sequences then count chars.
# Wide glyphs (emoji, CJK) count as 1 column — same simplification as the
# interpret backend uses.
__visible_len() {
  printf '%s' "$1" | sed 's/\x1b\[[0-9;]*m//g' | awk '{ printf "%s", length($0) }'
}

__repeat_char() {
  local ch="$1" n="$2" out=""
  if [ "$n" -le 0 ]; then printf ''; return; fi
  local i=0
  while [ "$i" -lt "$n" ]; do out+="$ch"; i=$((i+1)); done
  printf '%s' "$out"
}

__sgr() { printf '\033[%sm' "$1"; }
__reset() { printf '\033[0m'; }

if command -v jq >/dev/null 2>&1; then
  __field() {
    printf '%s' "$INPUT_JSON" | jq -r --arg p "$1" '
      ($p | split(".")) as $parts
      | reduce $parts[] as $k (.; if type == "object" and has($k) then .[$k] else null end)
      | if . == null then "" else (if type == "string" then . else tostring end) end
    ' 2>/dev/null
  }
else
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import sys' >/dev/null 2>&1; then
    __PY=python3
  elif command -v python >/dev/null 2>&1; then
    __PY=python
  else
    __PY=""
  fi
  __field() {
    if [ -z "$__PY" ]; then printf ''; return; fi
    PATH_ARG="$1" "$__PY" - <<'PYEOF' 2>/dev/null
import json, os
d = json.loads(os.environ.get('INPUT_JSON','{}') or '{}')
p = os.environ.get('PATH_ARG','')
cur = d
for part in p.split('.'):
    if isinstance(cur, dict) and part in cur:
        cur = cur[part]
    else:
        cur = None
        break
if cur is None:
    print('', end='')
elif isinstance(cur, bool):
    print('true' if cur else 'false', end='')
else:
    print(cur, end='')
PYEOF
  }
fi

__basename() { local s="$1"; printf '%s' "${s##*/}"; }
__compact() {
  local s="$1"
  if [ -z "$s" ]; then printf ''; return; fi
  # Use awk so we don't depend on bash arrays. Split on '/', take the first
  # char of every segment except the last; preserve a leading slash by
  # emitting an empty initial element when the path starts with '/'.
  printf '%s' "$s" | awk 'BEGIN{FS="/"} {
    out=""
    for (i=1; i<=NF; i++) {
      if (i==NF) { piece = $i }
      else if ($i == "") { piece = "" }
      else { piece = substr($i, 1, 1) }
      if (i==1) { out = piece } else { out = out "/" piece }
    }
    printf "%s", out
  }'
}
__tildify() {
  local s="$1"
  local home="${HOME%/}"
  if [ -n "$home" ] && [[ "$s" == "$home"* ]]; then
    printf '~%s' "${s#"$home"}"
    return
  fi
  if [[ "$s" =~ ^/(Users|home)/[^/]+(.*)$ ]]; then
    printf '~%s' "${BASH_REMATCH[2]}"
    return
  fi
  printf '%s' "$s"
}
__truncate() {
  local s="$1" n="$2"
  if [ "$n" -le 0 ] || [ "${#s}" -le "$n" ]; then printf '%s' "$s"; return; fi
  if [ "$n" -le 1 ]; then printf '%s' "${s:0:$n}"; return; fi
  printf '%s…' "${s:0:$((n-1))}"
}
__cost_fmt() { printf '$%.*f' "$2" "$1"; }
__dur_hms() {
  local ms="$1" total h m s
  total=$((ms/1000)); h=$((total/3600)); m=$(((total%3600)/60)); s=$((total%60))
  if [ "$h" -gt 0 ]; then printf '%d:%02d:%02d' "$h" "$m" "$s"
  else printf '%d:%02d' "$m" "$s"; fi
}
__dur_human() {
  local ms="$1" total m s h mm
  total=$((ms/1000))
  if [ "$total" -lt 60 ]; then printf '%ds' "$total"; return; fi
  m=$((total/60)); s=$((total%60))
  if [ "$m" -lt 60 ]; then
    if [ "$s" -gt 0 ]; then printf '%dm %ds' "$m" "$s"; else printf '%dm' "$m"; fi
    return
  fi
  h=$((m/60)); mm=$((m%60))
  if [ "$mm" -gt 0 ]; then printf '%dh %dm' "$h" "$mm"; else printf '%dh' "$h"; fi
}
__bar() {
  local pct="$1" width="$2" filled="$3" empty="$4"
  local p i n=0 e=0
  p=${pct%.*}
  [ -z "$p" ] && p=0
  if [ "$p" -lt 0 ]; then p=0; fi
  if [ "$p" -gt 100 ]; then p=100; fi
  n=$(( (p * width + 50) / 100 ))
  e=$((width - n))
  local out=""
  for ((i=0; i<n; i++)); do out+="$filled"; done
  for ((i=0; i<e; i++)); do out+="$empty"; done
  printf '%s' "$out"
}
__git_branch() {
  local cwd
  cwd="$(__field workspace.current_dir)"
  if [ -z "$cwd" ]; then cwd="$(__field cwd)"; fi
  if [ -n "$cwd" ] && command -v git >/dev/null 2>&1; then
    git -C "$cwd" rev-parse --abbrev-ref HEAD 2>/dev/null
  else
    __field workspace.git_worktree
  fi
}
__git_dirty() {
  local cwd
  cwd="$(__field workspace.current_dir)"
  if [ -z "$cwd" ]; then cwd="$(__field cwd)"; fi
  if [ -n "$cwd" ] && command -v git >/dev/null 2>&1; then
    if [ -n "$(git -C "$cwd" status --porcelain 2>/dev/null)" ]; then printf '1'; else printf '0'; fi
  else
    printf '0'
  fi
}
__git_toplevel() {
  local cwd="$1"
  command -v git >/dev/null 2>&1 || return 1
  git -C "$cwd" rev-parse --show-toplevel 2>/dev/null
}
__git_common_root() {
  # Main repository's root (the directory containing the real .git folder),
  # no matter $1 sits in the main worktree or a linked worktree.
  local cwd="$1" gcd
  command -v git >/dev/null 2>&1 || return 1
  gcd="$(git -C "$cwd" rev-parse --git-common-dir 2>/dev/null)" || return 1
  case "$gcd" in
    /*) : ;;
    *) gcd="$cwd/$gcd" ;;
  esac
  gcd="$(cd "$gcd" 2>/dev/null && pwd -P)" || return 1
  printf '%s' "${gcd%/*}"
}
__repo_path_segment() {
  # "…/<repo>/<subpath>" where <subpath> is cwd relative to whichever
  # worktree (main or linked) cwd actually sits in — this always reflects
  # your real position in the working tree, regardless of which worktree
  # that is. Which worktree it is gets its own tag from __worktree_segment.
  local cwd="$1" toplevel common_root
  toplevel="$(__git_toplevel "$cwd")" || return 1
  common_root="$(__git_common_root "$cwd")" || return 1
  printf '…/%s%s' "$(__basename "$common_root")" "${cwd#"$toplevel"}"
}
__worktree_segment() {
  # Just a name tag for which linked worktree cwd is in (empty when cwd is
  # in the main worktree) — no subpath here, __repo_path_segment already
  # carries that. Whether to show this tag at all is decided by our own
  # common_root/toplevel check (ground truth from git) — Claude Code's
  # "workspace.git_worktree" field isn't reliable for that decision (it can
  # be non-empty even when cwd is in the main worktree, not a linked one).
  # Once we've confirmed we ARE in a linked worktree, prefer that field for
  # the display NAME, falling back to our own basename computation.
  local cwd="$1" native toplevel common_root
  toplevel="$(__git_toplevel "$cwd")" || { printf ''; return; }
  common_root="$(__git_common_root "$cwd")" || { printf ''; return; }
  if [ "$common_root" = "$toplevel" ]; then
    printf ''
    return
  fi
  native="$(__field 'workspace.git_worktree')"
  if [ -n "$native" ]; then
    printf '%s' "$native"
    return
  fi
  printf '%s' "$(__basename "$toplevel")"
}
__emit() {
  local style="$1" text="$2"
  if [ -n "$style" ]; then __sgr "$style"; fi
  printf '%s' "$text"
  if [ -n "$style" ]; then __reset; fi
}
# Like __emit, for a usage percentage: when __usage_stale is 1 the number is
# drawn dimmed. Bold and underline are dropped in that case (faint and bold
# don't combine the same way in every terminal) and the colour keeps the tier.
__pct_emit() {
  local style="$1" text="$2"
  if [ "${__usage_stale:-0}" = 1 ]; then
    style="2;${style#[14];}"
  fi
  __emit "$style" "$text"
}
__norm_int() {
  # Coerce a possibly-decimal/empty/garbage field value to a non-negative
  # integer string.
  local v="$1"
  v="${v%%.*}"
  case "$v" in
    ''|*[!0-9]*) printf '0' ;;
    *) printf '%s' "$v" ;;
  esac
}
__norm_num() {
  # Like __norm_int but keeps the decimals: a non-negative plain decimal
  # passes through unchanged, empty/garbage (null, negative, exponent, ...)
  # becomes 0.
  case "$1" in
    ''|*[!0-9.]*|*.*.*|.*|*.) printf '0' ;;
    *) printf '%s' "$1" ;;
  esac
}
__fmt_token_compact() {
  local n
  n="$(__norm_int "$1")"
  if [ "$n" -lt 1000 ]; then printf '%s' "$n"; return; fi
  if [ "$n" -lt 1000000 ]; then
    local whole=$((n / 1000))
    local rem=$((n - whole * 1000))
    local dec=$((rem / 100))
    if [ "$dec" -eq 0 ]; then printf '%dk' "$whole"; else printf '%d.%dk' "$whole" "$dec"; fi
    return
  fi
  local whole=$((n / 1000000))
  local rem=$((n - whole * 1000000))
  local dec=$((rem / 100000))
  if [ "$dec" -eq 0 ]; then printf '%dM' "$whole"; else printf '%d.%dM' "$whole" "$dec"; fi
}
__fmt_token_full() {
  local n
  n="$(__norm_int "$1")"
  printf '%s' "$n" | awk '{
    s=$0; out=""; n=length(s)
    while (n > 3) { out=","substr(s,n-2,3) out; n -= 3 }
    out=substr(s,1,n) out
    printf "%s", out
  }'
}
__tokens_used() { __field 'context_window.total_input_tokens'; }
__tokens_total() { __field 'context_window.context_window_size'; }
__tokens_remaining() {
  local u t
  u="$(__norm_int "$(__tokens_used)")"
  t="$(__norm_int "$(__tokens_total)")"
  local r=$((t - u))
  if [ "$r" -lt 0 ]; then r=0; fi
  printf '%d' "$r"
}
# The context percentage: context_window.used_percentage, which since Claude Code
# 2.1.336 is of the auto-compact window (of context_window_size when auto-compact
# is off). Input without it (older versions, or early in a session) gets
# used * 100 / context_window_size, 0 when the size is unknown.
__tokens_pct_int() {
  local p u t
  p="$(__field 'context_window.used_percentage')"
  if [ -n "$p" ]; then __norm_int "$p"; return; fi
  u="$(__norm_int "$(__tokens_used)")"
  t="$(__norm_int "$(__tokens_total)")"
  if [ "$t" -gt 0 ]; then printf '%d' $((u * 100 / t)); else printf '0'; fi
}
# __token_count <value>: a token count from a setting or env value, as an integer:
# 600000, "600000", "600k" or "1M" ("1.5M" too). Empty for anything else ("auto").
__token_count() {
  printf '%s' "$1" | awk '{
    v = tolower($0)
    if (v ~ /^[0-9]+(\.[0-9]+)?[km]?$/) {
      m = 1; if (v ~ /k$/) m = 1000; if (v ~ /m$/) m = 1000000
      sub(/[km]$/, "", v); printf "%d", v * m
    }
  }'
}
# The user settings file, ${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json, as text
# (empty when it cannot be read). Managed and project settings are not read.
__user_settings() {
  local f="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
  [ -r "$f" ] && cat "$f" 2>/dev/null
  return 0
}
# The auto-compact window configured in the user settings:
# modelSettings.<model key>.autoCompactWindow (where /autocompact saves it), else
# the top-level autoCompactWindow. Empty when neither is set. The model key is
# stdin's model.id as is, then without a trailing [...] (claude-opus-5-5[1m]),
# then also without a trailing -YYYYMMDD date, because the user's keys are bare
# ids such as claude-opus-5-5. The --autocompact flag is not seen.
__configured_window() {
  local cfg id key v=""
  cfg="$(__user_settings)"
  [ -n "$cfg" ] || return 0
  id="$(__field 'model.id')"
  if [ -n "$id" ]; then
    for key in "$id" "${id%\[*\]}" "$(printf '%s' "${id%\[*\]}" | sed -E 's/-[0-9]{8}$//')"; do
      v="$(INPUT_JSON="$cfg" __field "modelSettings.$key.autoCompactWindow")"
      [ -z "$v" ] || break
    done
  fi
  [ -n "$v" ] || v="$(INPUT_JSON="$cfg" __field 'autoCompactWindow')"
  __token_count "$v"
}
# Whether auto-compact is off, as Claude Code decides it: DISABLE_COMPACT or
# DISABLE_AUTO_COMPACT non-empty, else autoCompactEnabled false in the user settings.
__auto_compact_off() {
  [ -n "${DISABLE_COMPACT:-}" ] || [ -n "${DISABLE_AUTO_COMPACT:-}" ] && return 0
  [ "$(INPUT_JSON="$(__user_settings)" __field 'autoCompactEnabled')" = false ]
}
# __rounds_to <used> <window> <pct>: true when used * 100 / window, rounded half
# up as Claude Code's Math.round does, is pct.
__rounds_to() {
  [ "$2" -gt 0 ] && [ $(( ($1 * 200 + $2) / (2 * $2) )) -eq "$3" ]
}
# __ctx_window <used> <size> <pct>: the window the context percentage is of, so
# the used/window figures match it. Claude Code sends no field for it, so:
#   1. the size when auto-compact is off (__auto_compact_off; the pct is of the
#      size then, even with CLAUDE_CODE_AUTO_COMPACT_WINDOW set) or when the
#      input has no used_percentage (pct empty: it is of the size then)
#   2. CLAUDE_CODE_AUTO_COMPACT_WINDOW when set (it beats settings in Claude Code)
#   3. with a pct of 1..99: used * 100 / pct, which only approximates the window
#      (the pct is rounded), so the configured window, or else the size, is taken
#      instead when it rounds to the same pct
#   4. otherwise (pct 0, or 100 where Claude Code clamps it: no estimate) the
#      configured window, else the size
# Never more than the size.
__ctx_window() {
  local u="$1" t="$2" p="$3" w="" c
  if [ -z "$p" ] || __auto_compact_off; then
    w="$t"
  elif [ -n "${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-}" ]; then
    w="$(__token_count "$CLAUDE_CODE_AUTO_COMPACT_WINDOW")"
  else
    p="$(__norm_int "$p")"
    c="$(__configured_window)"
    if [ "$p" -ge 1 ] && [ "$p" -le 99 ]; then
      if [ -n "$c" ] && __rounds_to "$u" "$c" "$p"; then w="$c"
      elif __rounds_to "$u" "$t" "$p"; then w="$t"
      else w=$(( (u * 100 + p / 2) / p )); fi
    else
      w="${c:-$t}"
    fi
  fi
  [ -n "$w" ] || w="$t"
  if [ "$t" -gt 0 ] && [ "$w" -gt "$t" ]; then w="$t"; fi
  printf '%d' "$w"
}
__tick() {
  if [ -n "${STATUSLINE_CLOCK_OVERRIDE:-}" ]; then
    printf '%s' "$STATUSLINE_CLOCK_OVERRIDE"
  else
    date +%s
  fi
}
__rel_time() {
  local target="$1"
  if [ -z "$target" ]; then printf ''; return; fi
  case "$target" in
    ''|*[!0-9.-]*) printf ''; return ;;
  esac
  local t_int="${target%.*}"
  if [ -z "$t_int" ] || [ "$t_int" = "-" ]; then printf ''; return; fi
  local now diff h m s rem
  now=$(__tick)
  diff=$((t_int - now))
  if [ "$diff" -le 0 ]; then printf ''; return; fi
  if [ "$diff" -lt 60 ]; then printf 'T-%ds' "$diff"; return; fi
  if [ "$diff" -lt 3600 ]; then
    m=$((diff/60)); s=$((diff%60))
    printf 'T-%dm%02ds' "$m" "$s"; return
  fi
  h=$((diff/3600)); rem=$(((diff%3600)/60))
  printf 'T-%dh%02dm' "$h" "$rem"
}
# Prints the logged-in OAuth account's raw email address (not the cswap
# alias) and, on a second line, its organizationUuid (empty when the file
# names none), or nothing if no account is logged in. Reads Claude Code's local
# config file directly instead of shelling out to `cswap status --json`
# because that command also fetches live rate-limit usage over the network
# even though we only need identity here, so it would pay for a round-trip
# unnecessarily.
__oauth_login() {
  local claude_home claude_cfg
  claude_home="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  if [ -f "$claude_home/.config.json" ]; then
    claude_cfg="$claude_home/.config.json"
  else
    claude_cfg="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
  fi
  [ -f "$claude_cfg" ] || { printf ''; return; }
  if command -v jq >/dev/null 2>&1; then
    jq -r '.oauthAccount | select((.emailAddress // "") != "") | .emailAddress, .organizationUuid // ""' "$claude_cfg" 2>/dev/null
  else
    local py=""
    if command -v python3 >/dev/null 2>&1; then py=python3
    elif command -v python >/dev/null 2>&1; then py=python
    fi
    [ -z "$py" ] && { printf ''; return; }
    CLAUDE_CFG="$claude_cfg" "$py" - <<'PYEOF' 2>/dev/null
import json, os
try:
    with open(os.environ['CLAUDE_CFG'], encoding='utf-8') as f:
        a = json.load(f).get('oauthAccount') or {}
    if a.get('emailAddress'):
        print(a['emailAddress'], a.get('organizationUuid') or '', sep='\n')
except Exception:
    print('', end='')
PYEOF
  fi
}
__account_segment() {
  # Prints the alias of the account requests use if set, else its email, or empty
  # if no account is logged in.
  local email org req acct_alias=""
  if declare -F __request_account >/dev/null && req="$(__request_account)"; then
    { IFS= read -r _; IFS= read -r email; IFS= read -r acct_alias; } <<< "$req"
    printf '%s' "${acct_alias:-$email}"
    return
  fi
  { IFS= read -r email; IFS= read -r org; } <<< "$(__oauth_login)"
  [ -n "$email" ] || { printf ''; return; }
  local xdg_data seq_json
  if [ -n "${XDG_DATA_HOME:-}" ] && [[ "$XDG_DATA_HOME" = /* ]]; then
    xdg_data="$XDG_DATA_HOME"
  else
    xdg_data="$HOME/.local/share"
  fi
  seq_json="$xdg_data/claude-swap/sequence.json"
  # One email can have accounts in several organizations, so both must match; an
  # account fits on the email alone only when it or the login names no organization.
  if command -v jq >/dev/null 2>&1; then
    if [ -f "$seq_json" ]; then
      acct_alias="$(jq -r --arg e "$email" --arg o "$org" '[(.accounts // {})[] | select(.email == $e)]
        | (map(select((.organizationUuid // "") == $o)) + map(select($o == "" or (.organizationUuid // "") == "")))[0].alias // empty' "$seq_json" 2>/dev/null)"
    fi
    if [ -n "$acct_alias" ]; then printf '%s' "$acct_alias"; else printf '%s' "$email"; fi
  else
    local py=""
    if command -v python3 >/dev/null 2>&1; then py=python3
    elif command -v python >/dev/null 2>&1; then py=python
    fi
    if [ -n "$py" ]; then
      CSWAP_EMAIL="$email" CSWAP_ORG="$org" CSWAP_SEQ_JSON="$seq_json" "$py" - <<'PYEOF' 2>/dev/null
import json, os
email = os.environ.get('CSWAP_EMAIL', '')
org = os.environ.get('CSWAP_ORG', '')
alias = ''
try:
    with open(os.environ['CSWAP_SEQ_JSON'], encoding='utf-8') as f:
        seq = json.load(f)
    same = [a for a in (seq.get('accounts') or {}).values() if a.get('email') == email]
    fits = [a for a in same if (a.get('organizationUuid') or '') == org]
    fits += [a for a in same if not org or not a.get('organizationUuid')]
    if fits:
        alias = fits[0].get('alias') or ''
except Exception:
    pass
print(alias or email, end='')
PYEOF
    else
      printf '%s' "$email"
    fi
  fi
}
# Reads this session's turn stamps once. Sets __ts_start and __ts_stop (digits
# or empty) and __turn_running: 1 while a turn is in progress, meaning there is
# a turn_start and no later turn_stop. The spinner and the choice of where the
# usage numbers come from (rate-limit block below) both use it.
__load_turn_stamps() {
  local tdir
  __ts_start=""; __ts_stop=""; __turn_running=0
  declare -F __session_dir >/dev/null || return 0
  tdir="$(__session_dir "$(__field 'transcript_path')" "$(__field 'session_id')")"
  [ -n "$tdir" ] || return 0
  [ -f "$tdir/turn_start" ] && __ts_start="$(cat "$tdir/turn_start" 2>/dev/null)"
  [ -f "$tdir/turn_stop" ] && __ts_stop="$(cat "$tdir/turn_stop" 2>/dev/null)"
  case "$__ts_start" in ''|*[!0-9]*) __ts_start="" ;; esac
  case "$__ts_stop" in ''|*[!0-9]*) __ts_stop="" ;; esac
  if [ -n "$__ts_start" ] && ! { [ -n "$__ts_stop" ] && [ "$__ts_stop" -gt "$__ts_start" ]; }; then
    __turn_running=1
  fi
}

# Writes the hint file that hwap-helper.sh reads for the hook and for an idle
# screen (see there for the format and the matching rule): Claude Code's own
# numbers for the account in use, one file per account (<key> from the helper's
# usage or lastgood line).
# Only a window whose flag (<m5>/<m7>) is 1 is written. The helper sets it when
# the stdin reset equals cswap's for the active account; on a lastgood line it
# compares with the lastGoodUsage reset instead, and only while that reset is
# still in the future. The other window keeps what the file already holds (a
# missing or malformed file counts as 0 0 0 0), and with neither flag set the
# file is left alone. The numbers are the __stdin_* copies
# taken before the display source selection. Atomic, and never a failure.
__write_usage_hint() {
  local key="$1" m5="$2" m7="$3"
  { [ "$m5" = 1 ] || [ "$m7" = 1 ]; } || return 0
  [ "$key" != - ] && [[ "$key" =~ ^[A-Za-z0-9._@+-]+$ ]] || return 0
  local dir f cur p5=0 r5=0 p7=0 r7=0 tmp
  dir="${HWAP_HINT_DIR:-/tmp/claude-$(id -u)}"
  f="$dir/usage-$key"
  mkdir -p "$dir" 2>/dev/null || return 0
  cur="$(cat "$f" 2>/dev/null)"
  if [[ "$cur" =~ ^(0|[1-9][0-9]*)(\.[0-9]+)?\ [0-9]{1,15}\ (0|[1-9][0-9]*)(\.[0-9]+)?\ [0-9]{1,15}$ ]]; then
    # A file older than cswap's last fetch (the helper ignores it) is superseded:
    # what it holds must not be carried along below, or one window changing
    # (5h rolling over, say) would re-date the other window's stale pct as fresh.
    # A reset coupon zeroes usage inside the same window, so "usage only goes up"
    # does not hold across it. The identical-content check further down still
    # compares with the raw $cur, so frozen numbers never refresh the mtime.
    local mt
    mt="$(date -r "$f" +%s 2>/dev/null)"
    if [[ "$mt" =~ ^[0-9]+$ ]] && [[ "${__u_age:-}" =~ ^[0-9]+$ ]] && [ $((mt + 1)) -lt $(( $(date +%s) - __u_age )) ]; then
      :
    else
      read -r p5 r5 p7 r7 <<< "$cur"
    fi
  fi
  # Usage only goes up inside one window, and other sessions of this account
  # (or one after Esc, whose stdin is frozen) write older readings: when the
  # file already holds this very window (same reset), keep the higher pct.
  local np
  if [ "$m5" = 1 ]; then
    np="$(__norm_num "$__stdin_p5")"
    if [ "$r5" = "$__stdin_r5" ] && awk -v a="$p5" -v b="$np" 'BEGIN{exit !(a+0 > b+0)}'; then np="$p5"; fi
    p5="$np"; r5="$__stdin_r5"
  fi
  if [ "$m7" = 1 ]; then
    np="$(__norm_num "$__stdin_p7")"
    if [ "$r7" = "$__stdin_r7" ] && awk -v a="$p7" -v b="$np" 'BEGIN{exit !(a+0 > b+0)}'; then np="$p7"; fi
    p7="$np"; r7="$__stdin_r7"
  fi
  # Same numbers as the file holds: leave it alone. Its mtime is when the reading
  # last changed, which the helper compares with cswap's last fetch. Rewriting the
  # same frozen numbers on every render (Claude Code's stdin stays put while the
  # gate holds the turn) would keep dating them as fresh.
  [ "$cur" = "$p5 $r5 $p7 $r7" ] && return 0
  tmp="$(mktemp "$dir/.usage-tmp.XXXXXX" 2>/dev/null)" || return 0
  if printf '%s %s %s %s\n' "$p5" "$r5" "$p7" "$r7" > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$f" 2>/dev/null || rm -f "$tmp"
  else
    rm -f "$tmp"
  fi
  return 0
}

# Edit fields below
if [ "$(__field 'fast_mode')" = 'true' ]; then
  __emit '' '⚡'
else
  __items=('😺' '😽' '😸' '😻' '🙀' '😼' '🐈' '😹' '😾' '🐱')
  __idx=$(( RANDOM % 10 ))
  __emit '' "${__items[$__idx]}"
fi
__repeat_char ' ' 1
__v="$(__field 'model.display_name')"
__emit '38;2;187;154;247' "$__v"
__repeat_char ' ' 1
if [ "$(__field 'thinking.enabled')" = 'true' ]; then
  __v="$(__field 'effort.level')"
  __emit '38;2;187;154;247' "$__v"
fi
if [ -n "$(__field 'agent.name')" ]; then
  __repeat_char ' ' 1
  __emit '38;2;187;154;247' "[$(__field 'agent.name')]"
fi
__repeat_char ' ' 1
__cwd="$(__field 'workspace.current_dir')"
__repo_seg="$(__repo_path_segment "$__cwd")"
if [ -n "$__repo_seg" ]; then
  __emit '38;2;97;214;214' '󰊢 '
  __emit '38;2;97;214;214' "$__repo_seg"
  __wt_seg="$(__worktree_segment "$__cwd")"
  if [ -n "$__wt_seg" ]; then
    __repeat_char ' ' 1
    __emit '38;2;97;214;214' ' '
    __emit '38;2;97;214;214' "$__wt_seg"
  fi
else
  __emit '38;2;97;214;214' '  '
  __v="$(__tildify "$__cwd")"
  __emit '38;2;97;214;214' "$__v"
fi
__repeat_char ' ' 1
__emit '38;2;172;43;153' ' '
__out="$(__git_branch)"
__emit '38;2;172;43;153' "$__out"
__repeat_char ' ' 1
__sid="$(__field 'session_id')"
__load_turn_stamps
if [ -n "$__sid" ]; then
  if [ -n "$__ts_start" ] && [ -n "$__ts_stop" ] && [ "$__ts_stop" -gt "$__ts_start" ]; then
    __elapsed_ms=$(( (__ts_stop - __ts_start) * 1000 ))
    if [ "$__elapsed_ms" -gt 5000 ]; then
      __emit '' '  '
      __out="$(__dur_human "$__elapsed_ms")"
      __emit '' "$__out"
      # How long ago the turn stopped, so an idle session shows its age.
      __idle_s=$(( $(date +%s) - __ts_stop ))
      if [ "$__idle_s" -lt 0 ]; then __idle_s=0; fi
      if [ "$__idle_s" -gt 3600 ]; then
        __out='>1h'
      else
        __out="$(__dur_human $(( __idle_s * 1000 )))"
      fi
      __emit '' " 🧊 $__out"
    fi
  elif [ -n "$__ts_start" ]; then
    __now=$(date +%s)
    __elapsed_ms=$(( (__now - __ts_start) * 1000 ))
    if [ "$__elapsed_ms" -gt 5000 ]; then
      # An array, not substr on a string: mawk (Ubuntu's awk) and a non-UTF-8
      # locale count bytes, which cut a 3-byte frame down to one broken byte.
      __spin=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
      __frame="${__spin[__now % 10]}"
      __emit '' "$__frame "
      __out="$(__dur_human "$__elapsed_ms")"
      __emit '' "$__out"
    fi
  fi
fi
__reset
printf '\n'
__reset
# This session's directory, used by the lines below.
__sc_sdir=""
if declare -F __session_dir >/dev/null; then
  __sc_sdir="$(__session_dir "$(__field 'transcript_path')" "$(__field 'session_id')")"
fi
# This session's flow phase, read here because the failed-switch line, the Paused text and the
# last line all go by it. A phase that reads standby needs no __phase_display (standby never expires).
# Reads the state without a lock and never writes it.
__sc_phase=standby __sc_raw_phase=standby
if [ -n "$__sc_sdir" ] && declare -F __state_read >/dev/null && declare -F __phase_display >/dev/null; then
  __state_read "$__sc_sdir"
  __sc_raw_phase="${SC_phase:-standby}"
  if [ "$__sc_raw_phase" != standby ]; then __sc_phase="$(__phase_display "$__sc_sdir" "$(date +%s)")"; fi
fi
# What the round board says about this session, in __rd_n (how many sessions its gate waits
# for, 0 for none), __rd_text (the list of them) and __rd_failed (the accounts the round
# failed to switch to). Reads the board without a lock and this session's own list file, both
# only. The file (written by this session's waiting gate) is read and judged by __round_list_read in
# common-helpers.sh: it counts only for the board's round and while it is fresh. Without that library
# there is no round text.
__rd_n=0; __rd_text=""; __rd_failed=""
__round_info() {
  declare -F __round_read >/dev/null && declare -F __round_list_read >/dev/null || return 0
  __round_read
  [ "${RB_exists:-0}" = 1 ] || return 0
  __rd_failed="$RB_failed"
  local details line n=0 list="" lsid proj name st waiting_for
  details="$(__round_list_read "$__sid" "${RB_id:-}" "$(date +%s)")" || return 0
  while IFS= read -r line; do
    IFS=$'\t' read -r lsid proj name st waiting_for <<< "$line"
    # No control character reaches the terminal: a name or a reason may carry a CR or an ESC.
    lsid="${lsid//[[:cntrl:]]/}"; proj="${proj//[[:cntrl:]]/}"; name="${name//[[:cntrl:]]/}"; waiting_for="${waiting_for//[[:cntrl:]]/}"
    n=$((n + 1))
    [ "$n" -le 3 ] || continue
    if [ -z "$proj" ] || [ "$proj" = - ]; then proj="${lsid:0:8}"; fi
    [ -z "$list" ] || list+=", "
    list+="$proj"
    if [ -n "$name" ] && [ "$name" != - ]; then list+=" ($name)"; fi
    if [ "$st" = waiting ] && [ -n "$waiting_for" ] && [ "$waiting_for" != - ]; then list+=": $waiting_for"; fi
  done <<< "$details"
  [ "$n" -gt 0 ] || return 0
  [ "$n" -le 3 ] || list+=", +$((n - 3)) more"
  __rd_n="$n"
  if [ "$n" = 1 ]; then __rd_text="waiting for 1 session to compact: $list"
  else __rd_text="waiting for $n sessions to compact: $list"; fi
}
# A waiting that expired lost its PostCompact, whose gate wrote the list file: what it waited for is over.
[ "$__sc_raw_phase" = waiting ] && [ "$__sc_phase" != waiting ] || __round_info
five_hour_pct="$(__field 'rate_limits.five_hour.used_percentage')"
seven_day_pct="$(__field 'rate_limits.seven_day.used_percentage')"
__five_resets="$(__field 'rate_limits.five_hour.resets_at')"
__seven_resets="$(__field 'rate_limits.seven_day.resets_at')"
# Claude Code's own numbers, kept before the source selection below may replace
# them with the helper's: they are what the hint file gets.
__stdin_p5="$five_hour_pct"; __stdin_p7="$seven_day_pct"
__stdin_r5="$(__norm_int "$__five_resets")"; __stdin_r7="$(__norm_int "$__seven_resets")"
# One hwap-helper.sh call per render: its first line is the pause/switch answer
# used further down, its second line is the active cswap account's usage.
# The accounts this round failed to switch to are shown while this session waits for the round or for
# an account. Their emails come with the same call, asked for only then. Without common-helpers.sh
# __rd_failed is empty.
__failed_shown=0
if [ -n "$__rd_failed" ] && { [ "$__rd_n" -gt 0 ] || [ "$__sc_phase" = waiting ]; }; then __failed_shown=1; fi
__helper=""
__helper_usage=""
if [ -x "$__HELPER_PATH" ]; then
  __helper_args=(--with-usage --stdin-resets "$__stdin_r5" "$__stdin_r7")
  [ "$__failed_shown" = 0 ] || __helper_args+=(--emails)
  __helper_out="$("$__HELPER_PATH" "${__helper_args[@]}")"
  __helper="${__helper_out%%$'\n'*}"
  case "$__helper_out" in *$'\n'*) __helper_usage="${__helper_out#*$'\n'}" ;; esac
fi
# A line of their own between the first and the second. Cut to 4 columns short of the terminal, where
# Claude Code would cut it with … as well.
if [ "$__failed_shown" = 1 ]; then
  # the usage line, then one "<num> <email>" line each
  __emails=""
  case "$__helper_usage" in *$'\n'*) __emails="${__helper_usage#*$'\n'}" ;; esac
  __emit '1;38;2;224;104;104' "$(__truncate "Couldn't switch to $(__account_names "$__rd_failed" "$__emails" "account ")" $((STATUSLINE_COLS - 4)))"
  __reset
  printf '\n'
  __reset
fi
# The forced flow left the blocked prompt in the box, the user's earlier draft above it (not_resent): until the user's
# next prompt or this session's next compact.
if [ "${SC_not_resent:-0}" = 1 ]; then
  __emit '1;38;2;224;175;104' "$(__truncate "$SMART_COMPACT_NOT_RESENT_TEXT" $((STATUSLINE_COLS - 4)))"
  __reset
  printf '\n'
  __reset
fi
# Where the numbers come from. Mid-turn, Claude Code's own are fresh. Idle, they
# are frozen (and may even belong to the account before a switch), so use
# cswap's for the active account (its last good ones when it can't fetch right
# now), or a newer hint file number where hwap-helper.sh picks one (see its usage
# line); if cswap has nothing, keep Claude Code's but flag them as possibly old
# rather than showing a made-up 0%.
# Per window: how old its number is (empty: no time to name) and whether to dim it.
__age5="" __age7=""
__stale5=0 __stale7=0
# __u_age is how long ago cswap fetched (the hint write goes by it), __u_shown5 and
# __u_shown7 how old each number the helper hands over for the screen is.
read -r __u_tag __u_age __u_p5 __u_r5 __u_p7 __u_r7 __u_key __u_m5 __u_m7 __u_shown5 __u_shown7 <<< "$__helper_usage"
if [ "$__turn_running" = 1 ]; then
  # Mid-turn Claude Code's numbers are on screen, and are also handed to the hook.
  # "lastgood" too: the helper flags its windows only against a
  # lastGoodUsage reset that has not passed, so a switch's frozen stdin of the
  # previous account (other resets) is never written for this one.
  if [ "${__u_tag:-}" = usage ] || [ "${__u_tag:-}" = lastgood ]; then __write_usage_hint "${__u_key:-}" "${__u_m5:-0}" "${__u_m7:-0}"; fi
else
  if { [ "${__u_tag:-}" = usage ] || [ "${__u_tag:-}" = lastgood ]; } && [[ "${__u_age:-}" =~ ^[0-9]+$ ]]; then
    [[ "${__u_shown5:-}" =~ ^[0-9]+$ ]] && __age5="$__u_shown5"
    [[ "${__u_shown7:-}" =~ ^[0-9]+$ ]] && __age7="$__u_shown7"
    [ -n "$__age5" ] && [ "$__age5" -gt 180 ] && __stale5=1
    [ -n "$__age7" ] && [ "$__age7" -gt 180 ] && __stale7=1
    # With neither window given, the 0% pair goes by cswap's fetch, said once after
    # it: a bare 0% would look just read.
    if [ -z "$__age5$__age7" ]; then
      __age7="$__u_age"
      [ "$__age7" -gt 180 ] && __stale5=1 __stale7=1
    fi
    # "lastgood": cswap can't fetch this account right now (say its token
    # expired) and hands over its own last numbers instead. They are a rescue
    # value, so they always look old, however recent they are.
    if [ "$__u_tag" = lastgood ]; then __stale5=1; __stale7=1; fi
    five_hour_pct="$(__norm_num "${__u_p5:-}")"
    seven_day_pct="$(__norm_num "${__u_p7:-}")"
    __five_resets="$(__norm_int "${__u_r5:-}")"
    __seven_resets="$(__norm_int "${__u_r7:-}")"
    [ "$__five_resets" -gt 0 ] || __five_resets=""
    [ "$__seven_resets" -gt 0 ] || __seven_resets=""
    # A window already past its reset has rolled over: cswap can lag after a
    # reset, so show 0% like a window Claude Code itself has dropped.
    __usage_now="$(__tick)"
    if [ -n "$__five_resets" ] && [ "$__five_resets" -le "$__usage_now" ]; then five_hour_pct=0; __five_resets=""; fi
    if [ -n "$__seven_resets" ] && [ "$__seven_resets" -le "$__usage_now" ]; then seven_day_pct=0; __seven_resets=""; fi
  else
    __stale5=1 __stale7=1
  fi
fi
# "(… ago)": once either number with a time is old, each one that has a time names
# its own, and two that read the same are said once, after the second.
__ago5="" __ago7=""
if { [ -n "$__age5" ] && [ "$__stale5" = 1 ]; } || { [ -n "$__age7" ] && [ "$__stale7" = 1 ]; }; then
  [ -z "$__age5" ] || __ago5=" ($(__dur_human $((__age5 * 1000))) ago)"
  [ -z "$__age7" ] || __ago7=" ($(__dur_human $((__age7 * 1000))) ago)"
  [ "$__ago5" != "$__ago7" ] || __ago5=""
fi
five_hour_pct_display="$(__norm_int "$five_hour_pct")"
seven_day_pct_display="$(__norm_int "$seven_day_pct")"
if awk -v a="$five_hour_pct" -v b="$seven_day_pct" 'BEGIN{exit !(a+0 > 90 || b+0 > 90)}'; then
    __emit '38;2;224;104;104' ''
elif awk -v a="$five_hour_pct" -v b="$seven_day_pct" 'BEGIN{exit !(a+0 > 30 || b+0 > 30)}'; then
    __emit '38;2;224;175;104' ''
else
    __emit '38;2;158;206;106' ''
fi
__repeat_char ' ' 1
__usage_stale="$__stale5"
if awk -v v="$five_hour_pct" 'BEGIN{exit !(v+0 < 75)}'; then
  __pct_emit '38;2;158;206;106' "$five_hour_pct_display"
  __pct_emit '38;2;158;206;106' '%'
elif awk -v v="$five_hour_pct" 'BEGIN{exit !(v+0 < 85)}'; then
  __pct_emit '4;38;2;224;175;104' "$five_hour_pct_display"
  __pct_emit '4;38;2;224;175;104' '%'
else
  __pct_emit '1;38;2;224;104;104' "$five_hour_pct_display"
  __pct_emit '1;38;2;224;104;104' '%'
  __v="$__five_resets"
  __out="$(__rel_time "$__v")"
  __emit '1;38;2;224;104;104' "$__out"
fi
[ -z "$__ago5" ] || __emit '2' "$__ago5"
__emit '' '/'
__usage_stale="$__stale7"
if awk -v v="$seven_day_pct" 'BEGIN{exit !(v+0 < 75)}'; then
  __pct_emit '38;2;158;206;106' "$seven_day_pct_display"
  __pct_emit '38;2;158;206;106' '%'
elif awk -v v="$seven_day_pct" 'BEGIN{exit !(v+0 < 85)}'; then
  __pct_emit '4;38;2;224;175;104' "$seven_day_pct_display"
  __pct_emit '4;38;2;224;175;104' '%'
else
  __pct_emit '1;38;2;224;104;104' "$seven_day_pct_display"
  __pct_emit '1;38;2;224;104;104' '%'
  __v="$__seven_resets"
  __out="$(__rel_time "$__v")"
  __emit '1;38;2;224;104;104' "$__out"
fi
[ -z "$__ago7" ] || __emit '2' "$__ago7"
# While nothing is usable, hwap-helper.sh knows exactly when the earliest
# account clears. The hook's hold file only adds the buffer after a reset,
# when cswap already reports the account as usable again, so it is used only
# when the helper doesn't say "wait" (or wasn't asked).
__resume_epoch=""
__helper_error=""
__helper_unmanaged=0
if [ ! -x "$__HELPER_PATH" ]; then
  __helper_error="hwap_helper_not_found"
else
  case "$__helper" in
    error:*) __helper_error="${__helper#error:}" ;;
    unmanaged) __helper_unmanaged=1 ;;
    wait\ *) read -r _ __resume_epoch _ <<< "$__helper" ;;
  esac
fi
# The global hold file the gate writes. A session's checkpoint-hold-until, left
# behind by an older version, is neither read nor deleted.
__hold_file=''
! declare -F __tmp_dir >/dev/null || __hold_file="$(__tmp_dir)/hwap-hold-until"
if [ -z "$__resume_epoch" ] && [ -r "$__hold_file" ]; then
  __hold_until=""
  read -r __hold_until < "$__hold_file" 2>/dev/null
  case "${__hold_until:-}" in
    ''|*[!0-9]*) ;;
    *) [ "$__hold_until" -gt "$(date +%s)" ] && __resume_epoch="$__hold_until" ;;
  esac
fi
if [ "$__rd_n" -gt 0 ]; then
  # Its gate holds while the round waits for other sessions. This goes before "resuming in":
  # nothing resumes by the clock then, and a hold file is another gate's.
  __repeat_char ' ' 1
  __emit '1;3;38;2;125;207;255' "⏸  Paused: $__rd_text"
elif [ -n "$__resume_epoch" ]; then
  __repeat_char ' ' 1
  __now=$(date +%s)
  __wait_ms=$(( (__resume_epoch - __now) * 1000 ))
  if [ "$__wait_ms" -lt 0 ]; then __wait_ms=0; fi
  __out="$(__dur_human "$__wait_ms")"
  __emit '1;3;38;2;125;207;255' "⏸  Paused, resuming in $__out"
fi
if [ -n "$__helper_error" ]; then
  __repeat_char ' ' 1
  __emit '1;38;2;224;104;104' "⚠ hwap error:$__helper_error"
fi
if [ "$__helper_unmanaged" = 1 ]; then
  __repeat_char ' ' 1
  __emit '1;38;2;224;104;104' "⚠ not managed by cswap: run cswap add"
fi
__account_label="$(__account_segment)"
if [ -n "$__account_label" ]; then
  __repeat_char ' ' 1
  __emit '38;2;190;136;116' " $__account_label"
fi
__repeat_char ' ' 1
__repeat_char ' ' 1
__emit '2;38;2;211;134;155' ' '
__u="$(__norm_int "$(__tokens_used)")"
__t="$(__ctx_window "$__u" "$(__norm_int "$(__tokens_total)")" "$(__field 'context_window.used_percentage')")"
__p="$(__tokens_pct_int)"
__uf="$(__fmt_token_compact "$__u")"
__tf="$(__fmt_token_compact "$__t")"
__emit '2;38;2;211;134;155' "$__uf/$__tf ($__p%)"

# Last line, while the session's flow is running or its state names a readable
# progress file. With one: units left (? while none is listed), how many more units
# the account is expected to last, and the flow's phase (planned or forced). Without
# one (none, or an unreadable one): only the phase part (the phase and the flags
# after it), and nothing at all while the phase is standby. waiting has no label:
# what it waits for is the Paused text's to say.
# Reads the state and the board without a lock and never writes them.
# The helper's current/accounts modes are asked for only with a progress file, so a
# session without one costs no extra cswap call.
if [ -n "$__sc_sdir" ] && declare -F __state_read >/dev/null && declare -F __budget_units >/dev/null; then
  # The state and __sc_phase were read above, with the Paused text.
  __sc_label=""
  case "$__sc_phase" in ''|standby|waiting) ;; *) __sc_label="[$__sc_phase]" ;; esac
  # The flags after the phase, the same with or without a progress file: pause (a
  # /smart-compact-pause not used yet: paused itself is the label), skip (this
  # window's /smart-compact-skip, only while it holds for the account and the
  # usage hint of now, __skip_holds) and suppressed go right after the label,
  # then a process waiting for an input box it can read (box_wait_pid still running), the failed
  # input box check at the end.
  __sc_flags=""
  [ "$SC_pause" != 1 ] || [ "$__sc_phase" = paused ] || __sc_flags+=" pause"
  __sc_skip=0
  if [ "$SC_skip" = 1 ] && declare -F __skip_holds >/dev/null; then
    read -r __sc_sk __sc_s5 __sc_s7 _ <<< "$(__obs_now)"
    ! __skip_holds "${__sc_sk:-}" "${__sc_s5:-}" "${__sc_s7:-}" || __sc_skip=1
  fi
  [ "$__sc_skip" != 1 ] || __sc_flags+=" skip"
  [ "$SC_suppress" != 1 ] || __sc_flags+=" suppressed"
  __sc_boxwait=""
  if [ "${SC_box_wait_pid:-0}" != 0 ] && declare -F __pid_alive >/dev/null \
      && __pid_alive "$SC_box_wait_pid" "${SC_box_wait_start:-0}"; then
    __sc_boxwait=" · waiting for a readable input box"
  fi
  __sc_boxfail=""
  [ "$SC_inputbox_fail" != 1 ] || __sc_boxfail=" · input box check failed"
  if [ -n "$SC_progress" ] && [ -r "$SC_progress" ]; then
    read -r _ __sc_left __sc_units <<< "$(__progress_counts "$SC_progress")"
    [ "$__sc_units" != 0 ] || __sc_left="?"
    __sc_hist="$(__project_dir "$(dirname "$SC_progress")" "$(__field 'transcript_path')")/smart-compact-unit-history"
    __sc_cur=""; __sc_acc=""
    if [ -x "$__HELPER_PATH" ]; then
      __sc_cur="$("$__HELPER_PATH" current)"
      __sc_acc="$("$__HELPER_PATH" accounts)"
    fi
    read -r __sc_n _ <<< "$(__budget_units "$__sc_hist" "${__sc_cur%%$'\n'*}" "$__sc_acc")"
    __sc_text="📋 $__sc_left left · budget "
    __sc_warn=0
    case "$__sc_n" in
      ''|*[!0-9]*) __sc_text+="?" ;;
      *) __sc_text+="$__sc_n"; [ "$__sc_n" -le "$SMART_COMPACT_WARN_UNITS" ] && __sc_warn=1 ;;
    esac
    [ -z "$__sc_label" ] || __sc_text+=" $__sc_label"
    __sc_text+="$__sc_flags"
    if [ "$__sc_warn" = 1 ] && declare -F __mux_backend >/dev/null && [ -z "$(__mux_backend)" ]; then
      __sc_text+=" · no auto-compact: no tmux"
    fi
    __sc_text+="$__sc_boxwait$__sc_boxfail"
  else
    __sc_warn=0
    __sc_text=""
    # (standby shows nothing, except a pause flag waiting for the next planned switch, the
    # window's skip, and the follower that sends 繼續 waiting for the box)
    if [ "$__sc_phase" != standby ] || [ "$SC_pause" = 1 ] || [ "$__sc_skip" = 1 ] || [ -n "$__sc_boxwait" ]; then
      __sc_text="$__sc_label$__sc_flags$__sc_boxwait$__sc_boxfail"
      __sc_text="${__sc_text# }"; __sc_text="${__sc_text#· }"
    fi
  fi
  if [ -n "$__sc_text" ]; then
    __reset
    printf '\n'
    __reset
    if [ "$__sc_warn" = 1 ]; then __emit '1;38;2;224;175;104' "$__sc_text"; else __emit '' "$__sc_text"; fi
  fi
fi

exit 0
