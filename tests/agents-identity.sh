#!/usr/bin/env bash
#
# tests/agents-identity.sh — least privilege of the kit's subagents (WS-AI-016) and the per-identity SSH key
# (WS-AI-026), in a temporary HOME:
#   1) every agent file declares tools or disallowedTools; explorer and architect have exactly their tool lists (no MCP,
#      no Agent) and the read-only hook that lets Bash read only and the architect write only ADR drafts; the debugger
#      has no web tools; sql-quick has an explicit tool list without MCP or web tools, and the database clients it
#      would run ask
#   2) an agent identity or a custom profile with ~/.config/ws-agent/NAME/ssh/id_ed25519 gets GIT_SSH_COMMAND with
#      only that key (no agent, no other identity); without the key nothing changes; the guard keeps it in place
#
# Usage: bash tests/agents-identity.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
A="$ROOT/files/home/.claude/agents"
fm() { sed -n '2,/^---$/p' "$1" | sed '$d'; }

echo "== 1. subagents"
for f in "$A"/*.md; do
  check "${f##*/} declares tools or disallowedTools" bash -c "sed -n '2,/^---\$/p' '$f' | grep -qE '^(tools|disallowedTools):'"
done
# effective <agent> — the tools the agent ends up with, per the sub-agents docs (code.claude.com/docs/en/sub-agents,
# «Restrict which tools a subagent can use»): disallowedTools is applied first, then tools is resolved against what
# is left; without tools, every tool of the parent minus the disallowed ones («*» stands for that). Sorted, one line.
effective() {
  python3 -I - "$A/$1.md" <<'PY'
import fnmatch, sys
fm = open(sys.argv[1], encoding="utf-8").read().split("---")[1]
kv = {}
for line in fm.splitlines():
    if ":" in line and not line.startswith(" "):
        k, v = line.split(":", 1)
        kv[k.strip()] = [x.strip() for x in v.split(",") if x.strip()]
deny = kv.get("disallowedTools", [])
tools = kv.get("tools", ["*"])
print(" ".join(sorted(t for t in tools if not any(fnmatch.fnmatchcase(t, d) for d in deny))))
PY
}
check "explorer: exactly Read, Grep, Glob and Bash (no Edit, Write, MCP, web or Agent)" test "$(effective explorer)" == "Bash Glob Grep Read"
check "architect: the same plus WebFetch, WebSearch and Write (drafts only)" test "$(effective architect)" == "Bash Glob Grep Read WebFetch WebSearch Write"
for f in architect explorer; do
  check "$f: every MCP tool withheld (disallowedTools mcp__*)" bash -c "sed -n '2,/^---\$/p' '$A/$f.md' | grep -E '^disallowedTools:' | grep -qF 'mcp__*'"
done
# The read-only hook, declared in each agent's frontmatter (it runs only while that agent works).
fmh() { sed -n '2,/^---$/p' "$A/$1.md"; }
check "explorer: a PreToolUse hook on its shell tools runs agent-readonly.sh" \
  bash -c 'fm="$(sed -n "2,/^---\$/p" "$1")"; grep -q "matcher: \"Bash|Monitor|PowerShell\"" <<<"$fm" && grep -q "command: \"~/.claude/hooks/agent-readonly.sh\"$" <<<"$fm"' _ "$A/explorer.md"
check "architect: the same hook, with --drafts, also on Write, Edit and NotebookEdit" \
  bash -c 'fm="$(sed -n "2,/^---\$/p" "$1")"; grep -q "matcher: \"Bash|Monitor|PowerShell|Write|Edit|NotebookEdit\"" <<<"$fm" && grep -q "agent-readonly.sh --drafts\"$" <<<"$fm"' _ "$A/architect.md"
RO="$ROOT/files/home/.claude/hooks/agent-readonly.sh"
P="$T/proj"; mkdir -p "$P/docs/adr/drafts" "$T/outside"; ln -s "$T/outside" "$P/docs/adr/drafts/link"
# ro <exit> <tool> <command> [--drafts] — the hook's exit code for that shell command.
ro() { local want="$1" t="$2" c="$3"; shift 3
  jq -nc --arg t "$t" --arg c "$c" --arg p "$P" '{tool_name:$t, tool_input:{command:$c}, cwd:$p}' | bash "$RO" "$@" >/dev/null 2>&1
  [[ $? == "$want" ]]; }
wr() { local want="$1" f="$2"; shift 2
  jq -nc --arg f "$f" --arg p "$P" '{tool_name:"Write", tool_input:{file_path:$f, content:"x"}, cwd:$p}' |
    CLAUDE_PROJECT_DIR="$P" bash "$RO" "$@" >/dev/null 2>&1; [[ $? == "$want" ]]; }
for c in 'ls -la' 'grep -rn foo src 2>/dev/null | head -20' 'git log --oneline -5' 'git -C /x status --short' \
  'find . -name "*.sh" -type f' "sed -n '1,20p' f" 'cat a | sort | uniq -c | sort -rn' 'rg -n x --type sh' \
  'git diff HEAD~1 -- src 2>&1 | head' 'git config --get remote.origin.url' 'cd src && ls' 'git branch -a'; do
  check "read-only hook lets a read through: $c" ro 0 Bash "$c"
done
for c in 'rm -rf build' 'echo x > f' 'cat a >> b' 'git push origin main' 'git commit -m x' 'find . -delete' \
  'find . -exec rm {} ;' "sed -i s/a/b/ f" "sed -n 'w out' f" 'curl https://example.com' 'python3 -c 1' 'ls $(pwd)' \
  'ls `pwd`' 'git -c core.pager=x log' 'GIT_PAGER=x git log' 'tee f' 'npm install' 'env bash -c id' 'git branch -D x' \
  'git grep -Ox y' 'rg --pre ./x y' 'uniq a b' 'git log --output=/tmp/x' 'cat <(curl x)' 'ls; rm x' 'ls && touch x' \
  'git stash' 'git checkout main' 'bash x.sh' 'mempalace mine .'; do
  check "read-only hook blocks: $c" ro 2 Bash "$c"
done
check "read-only hook: Monitor is checked like Bash" ro 2 Monitor 'git push'
check "read-only hook: a Write is refused without --drafts (explorer)" wr 2 "$P/docs/adr/drafts/0001-x.md"
check "--drafts: a Markdown draft under docs/adr/drafts is written" wr 0 "$P/docs/adr/drafts/0001-x.md" --drafts
for f in "$P/docs/adr/0001-x.md" "$P/docs/adr/drafts/../../../x.md" "$P/docs/adr/drafts/x.sh" \
  "$P/docs/adr/drafts/link/x.md" "$P/docs/adr/drafts/sub/x.md" "/etc/x.md"; do
  check "--drafts: refused ${f#"$T"/}" wr 2 "$f" --drafts
done
check "read-only hook: unreadable input is blocked" bash -c 'echo "{bad" | bash "$1"; [[ $? == 2 ]]' _ "$RO"
check "debugger has no web tools" bash -c "fm() { sed -n '2,/^---\$/p' \"\$1\"; }; fm '$A/debugger.md' | grep -E '^disallowedTools:' | grep -q WebFetch && fm '$A/debugger.md' | grep -E '^disallowedTools:' | grep -q WebSearch"
check "sql-quick: an explicit tool list, no MCP, no web" bash -c "l=\$(sed -n '2,/^---\$/p' '$A/sql-quick.md' | sed -n 's/^tools: //p'); [[ -n \$l && \$l != *mcp__* && \$l != *Web* ]]"
check "the database clients sql-quick would run always ask" jq -e '.permissions.ask | index("Bash(psql *)") and index("Bash(sqlcmd *)") and index("Bash(mysql *)")' "$ROOT/files/home/.claude/settings.json"

echo "== 2. SSH key per identity"
export HOME="$T/home"; mkdir -p "$HOME/.config/ws-agent/ops/ssh" "$HOME/.config/ws-agent/plain"
: > "$HOME/.config/ws-agent/ops/ssh/id_ed25519"
printf '#!/bin/sh\n[ "$1" = --help ] && echo "  --setting-sources <s>"\nexit 0\n' > "$T/claude"; chmod 755 "$T/claude"
L="$ROOT/files/home/.local/bin/tmux-level"
out="$(PATH="$T:/usr/bin:/bin" WS_LEVELS_DIR="$T/levels" bash "$L" --command normal --agent ops 2>/dev/null)"
printf '%s\n' "$out" > "$T/cmd.out"
check "an identity with a key: git over SSH uses only that key" grep -qF "GIT_SSH_COMMAND='ssh -i $HOME/.config/ws-agent/ops/ssh/id_ed25519 -o IdentitiesOnly=yes -o IdentityAgent=none'" "$T/cmd.out"
out="$(PATH="$T:/usr/bin:/bin" WS_LEVELS_DIR="$T/levels" bash "$L" --command normal --agent plain 2>/dev/null)"
check "an identity without a key: unchanged" bash -c "[[ '$out' != *GIT_SSH_COMMAND* && '$out' == *WS_AGENT=plain* ]]"
check "a custom profile exports its key too (ws-profile.sh)" grep -q 'GIT_SSH_COMMAND=%q' "$ROOT/files/home/.local/lib/ws-profile.sh"
G="$ROOT/files/home/.claude/hooks/guard.sh"
check "in an identity tab, Claude cannot switch GIT_SSH_COMMAND" bash -c "jq -nc '{tool_name:\"Bash\",tool_input:{command:\"GIT_SSH_COMMAND=ssh git push origin x\"},cwd:\"/tmp\"}' | WS_AGENT=ops bash '$G'; [[ \$? == 2 ]]"
check "…nor SSH_AUTH_SOCK" bash -c "jq -nc '{tool_name:\"Bash\",tool_input:{command:\"export SSH_AUTH_SOCK=/tmp/a\"},cwd:\"/tmp\"}' | WS_AGENT=ops bash '$G'; [[ \$? == 2 ]]"

echo
echo "Result: $PASS ok · $FAIL failed"
(( FAIL == 0 ))
