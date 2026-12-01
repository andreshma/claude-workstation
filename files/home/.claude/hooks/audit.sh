#!/usr/bin/env bash
#
# audit.sh <event> [reason] — local audit log for Claude Code (daily JSONL in
# ~/.claude/audit/). Stores metadata: who/where/which tool/which command. It does not store the
# prompt text or file contents (DLP); commands are stored with secrets redacted.
# Silent: writes nothing to stdout (on UserPromptSubmit that would be added to Claude's context).
#
# Tamper evidence (WS-SEC-011): every entry carries «prev», the sha256 of the line written before it (the previous
# line of the same day file, or the last line of the newest earlier day file for the first line of a day), so an
# edited, deleted or reordered line breaks the chain. The day's head hash is anchored outside the agent's sandbox, in
# %UserProfile%\ws-telemetry\audit-anchors.txt: on «start» and «end», on the first line of a day, and every
# ANCHOR_LINES lines or ANCHOR_SECS seconds (T7), so an unanchored tail stays short. Each anchor carries an HMAC
# (ADR 0036) keyed by «ws/audit-anchor», a key that lives only in Windows Credential Manager (DPAPI, through
# «ws-secret hmac»; it never reaches argv, a file or this process): «<day> <head> <lines> <time> mac=<hmac>», over
# the anchor and the sha256 of the anchor line before it, so an anchor cannot be rewritten, dropped from the middle
# or forged without the key. The MAC is computed in the background (powershell.exe takes a second). The anchor
# file's path comes from the kit's config, ~/.config/ws-audit/audit.conf («anchors=…», written on first use from
# %UserProfile%), never from a file inside the audit folder (T8). Optional and off by default: «offsite=telegram»
# there sends the previous day's head to your Telegram chat once a day, off the machine.
# Writers take a lock on the folder (flock). Check it with: ws-audit --verify-log
# Retention: 395 days (the same as telemetry). For MemPalace tools the sha256 of the tool input is kept (provenance of
# memory writes, WS-AI-013), never the input itself. For web and other MCP tools (WS-SEC-010): the URL without its
# query string, the first 200 characters of a search query and the first 500 of the redacted MCP input; all of them
# are part of the hashed record. «pane» is the tmux pane of the tab (for ws-anomaly, ws-stop-all).
# Usage: called by Claude Code hooks with the hook JSON on stdin · audit.sh --anchor <day> <head> <lines> <time>
#        (internal: writes one keyed anchor) · tests: CLAUDE_AUDIT_DIR moves the folder and, only together with it,
#        CLAUDE_AUDIT_ANCHORS the anchor file and CLAUDE_AUDIT_MAC the MAC command; CLAUDE_AUDIT_SYNC=1 anchors in the
#        foreground.
set -uo pipefail
dir="${CLAUDE_AUDIT_DIR:-$HOME/.claude/audit}"
ANCHOR_LINES=50 ANCHOR_SECS=900
CONF="${XDG_CONFIG_HOME:-$HOME/.config}/ws-audit/audit.conf"

# conf_get <key> — a value of the kit's audit config (key=value lines).
conf_get() { sed -n "s/^$1=//p" "$CONF" 2>/dev/null | tail -1; }
# anchors_path — where the anchors go: the kit's config, else %UserProfile%\ws-telemetry (written to the config on
# first use). Never from the audit folder (T8). Prints nothing when there is no Windows side.
anchors_path() {
  local a w
  if [[ -n "${CLAUDE_AUDIT_DIR:-}" ]]; then   # a test folder anchors only where the test says, never to the real file
    [[ -n "${CLAUDE_AUDIT_ANCHORS:-}" ]] && printf '%s\n' "$CLAUDE_AUDIT_ANCHORS"; return
  fi
  a="$(conf_get anchors)"
  if [[ -z "$a" && ! -s "$CONF" ]]; then
    w="$(wslpath -u "$(cmd.exe /c 'echo %UserProfile%' 2>/dev/null | tr -d '\r')" 2>/dev/null)"
    [[ -n "$w" && -d "$w" ]] && a="$w/ws-telemetry/audit-anchors.txt"
    ( umask 077; mkdir -p "${CONF%/*}" && printf '# ws-audit (WS-SEC-011): where the audit anchors go; offsite=telegram sends the daily head off the machine\nanchors=%s\noffsite=off\n' "$a" > "$CONF" ) 2>/dev/null
  fi
  [[ -n "$a" ]] && printf '%s\n' "$a"
}
# mac — one HMAC-SHA256 (hex) per line of stdin, keyed in Windows Credential Manager (created on first use).
mac() {
  if [[ -n "${CLAUDE_AUDIT_DIR:-}" && -n "${CLAUDE_AUDIT_MAC:-}" ]]; then $CLAUDE_AUDIT_MAC; return; fi
  [[ -n "${CLAUDE_AUDIT_DIR:-}" ]] && return 1   # a test folder never touches the real key
  "$HOME/.local/bin/ws-secret" hmac audit-anchor --create 2>/dev/null
}
# write_anchor <day> <head> <lines> <time> — appends «… mac=<hmac>» (mac=unavailable when Windows cannot be reached)
# under its own lock; the MAC covers the anchor and the sha256 of the anchor line before it.
write_anchor() {
  local a prev m line last
  a="$(anchors_path)"; [[ -n "$a" ]] || return 0
  mkdir -p "${a%/*}" 2>/dev/null
  {
    flock -w 30 8 || true
    last="$(tail -n 1 "$a" 2>/dev/null)"
    if [[ -n "$last" ]]; then prev="$(printf '%s' "$last" | sha256sum | cut -c1-64)"; else prev=start; fi
    m="$(printf 'ws-audit-anchor/v1 %s %s %s %s %s\n' "$1" "$2" "$3" "$4" "$prev" | mac 2>/dev/null | head -1 | tr -d '\r')"
    [[ "$m" =~ ^[0-9a-f]{64}$ ]] || m=unavailable
    line="$1 $2 $3 $4 mac=$m"
    printf '%s\n' "$line" >> "$a" 2>/dev/null
    offsite "$a" "$1"
  } 8>>"$dir/.anchor.lock"
}
# offsite <anchors> <day> — with offsite=telegram, once a day, the previous day's last anchor goes to Telegram.
offsite() {
  [[ "$(conf_get offsite)" == telegram ]] || return 0
  [[ "$(cat "$dir/.offsite-day" 2>/dev/null)" == "$2" ]] && return 0
  local y; y="$(awk -v d="$2" '$1 < d' "$1" 2>/dev/null | tail -1)"
  printf '%s' "$2" > "$dir/.offsite-day"
  [[ -n "$y" ]] || return 0
  read -r yd yh yn _ ym <<<"$y"
  "$HOME/.local/bin/ws-telegram" send "Audit head $yd: ${yh:0:16} ($yn lines), ${ym:0:20} — keep it to check the log later" >/dev/null 2>&1
}
if [[ "${1:-}" == --anchor ]]; then shift; write_anchor "$@"; exit 0; fi

input="$(cat)"
mkdir -p "$dir" && chmod 700 "$dir"
[ "${1:-}" = start ] && find "$dir" -name "*.jsonl" -mtime +395 -delete
cwd="$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)"
repo="$(git -C "${cwd:-.}" rev-parse --show-toplevel 2>/dev/null)"; repo="${repo##*/}"
branch="$(git -C "${cwd:-.}" branch --show-current 2>/dev/null)"
tool="$(jq -r '.tool_name // empty' <<<"$input" 2>/dev/null)"
isha=""
[[ "$tool" == mcp__mempalace__* ]] && isha="$(jq -cS '.tool_input // {}' <<<"$input" 2>/dev/null | sha256sum | cut -c1-64)"
# The patterns sit beside the hooks in the kit's layout: ~/.claude/hooks/../../.local/lib (and files/home/… in the repo).
pats="$(cat "$(dirname -- "$0")/../../.local/lib/ws-secret-patterns.txt" 2>/dev/null)"
line="$(jq -c --arg pats "$pats" --arg ev "${1:-event}" --arg reason "${2:-}" --arg ts "$(date -Is)" --arg pane "${TMUX_PANE:-}" \
      --arg repo "$repo" --arg branch "$branch" --arg user "${USER:-}" --arg isha "$isha" '
  # The one list of secret shapes of the kit (ws-secret-patterns.txt, D-02): without it a command is not recorded.
  ($pats | split("\n") | map(select(length > 0 and (startswith("#") | not)) | split("\t") | select(length == 4))) as $rows
  | ($rows | map(select(.[1] | contains("N"))) | .[0][3] // "") as $ns
  # All rows as one alternation, compiled once per event: row N keeps its group kN (ignore case per row with (?i:…)).
  | ($rows | map(select(.[1] | contains("N") | not)) | to_entries | map(.key as $i | .value as $v
      | "(?<k\($i)>" + $v[2] + ")" + (if ($v[1] | contains("k")) and $ns != "" then "(?!" + $ns + ")" else "" end)
        + "(?:" + $v[3] + ")" | if ($v[1] | contains("i")) then "(?i:" + . + ")" else . end) | join("|")) as $re
  | def redact:
      if ($rows | length) == 0 then "[not recorded: the secret pattern list is missing]"
      else gsub($re; ([.[] | strings] | add // "") + "***") end;
  {ts: $ts, ev: $ev, user: $user, session: .session_id, pane: $pane, repo: $repo, branch: $branch, cwd: .cwd,
   tool: .tool_name,
   cmd: (.tool_input.command // null | if . then redact else . end),
   file: (.tool_input.file_path // .tool_input.notebook_path // null),
   url: (.tool_input.url // null | if . then tostring | sub("[?#].*$"; "") else . end),
   query: (.tool_input.query // null | if . then tostring | .[0:200] else . end),
   mcp_input: (if ((.tool_name // "") | startswith("mcp__")) and (((.tool_name // "") | startswith("mcp__mempalace__")) | not)
               then (.tool_input // {} | tojson | redact | .[0:500]) else null end),
   input_sha: $isha,
   prompt_chars: (.prompt // null | if . then length else . end),
   reason: (if $reason == "" then null else $reason end)}
  | with_entries(select(.value != null and .value != ""))' <<<"$input" 2>/dev/null)" || exit 0
[[ -n "$line" ]] || exit 0

day="$dir/$(date +%F).jsonl"
# hash_of_last <file> — sha256 of its last line (without the newline); empty when the file is empty or missing.
hash_of_last() { [[ -s "$1" ]] && tail -n 1 "$1" | tr -d '\n' | sha256sum | cut -c1-64; }
{
  flock -w 3 9 || true   # never block Claude: after 3 s it writes anyway (the verifier reports a fork, if any)
  prev="$(hash_of_last "$day")"
  if [[ -z "$prev" ]]; then   # first line of the day: links to the newest earlier day file
    last="$(find "$dir" -maxdepth 1 -name '????-??-??.jsonl' 2>/dev/null | sort | awk -v d="$day" '$0 < d' | tail -1)"
    [[ -n "$last" ]] && prev="$(hash_of_last "$last")"
  fi
  printf '%s\n' "${line%\}},\"prev\":\"${prev:-genesis}\"}" >> "$day"
  chmod 600 "$day" 2>/dev/null
  # Anchor (T7): on start and end, on a new day, and every ANCHOR_LINES lines or ANCHOR_SECS seconds. The state file
  # only schedules: the verifier never trusts it.
  n="$(wc -l < "$day")"; now="$(date +%s)"
  read -r sday sn st 2>/dev/null < "$dir/.anchor-state" || true
  if [[ "${1:-}" == start || "${1:-}" == end || "${sday:-}" != "$(date +%F)" ]] \
     || (( n - ${sn:-0} >= ANCHOR_LINES || now - ${st:-0} >= ANCHOR_SECS )); then
    printf '%s %s %s\n' "$(date +%F)" "$n" "$now" > "$dir/.anchor-state"
    a=("$(date +%F)" "$(hash_of_last "$day")" "$n" "$(date -Is)")
    if [[ "${CLAUDE_AUDIT_SYNC:-}" == 1 ]]; then write_anchor "${a[@]}" 9>&-
    else setsid -f "$0" --anchor "${a[@]}" </dev/null >/dev/null 2>&1 9>&-; fi
  fi
} 9>>"$dir/.lock"
exit 0
