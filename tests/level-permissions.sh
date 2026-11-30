#!/usr/bin/env bash
#
# tests/level-permissions.sh — what asks and what runs at each protection level (ADR-038), on the profiles tmux-level
# generates in a temporary HOME. A command «asks» when a Bash ask rule of the settings Claude Code would load matches
# it; the rules are matched here as Claude Code documents them (a «*» stands for any text, the rest is literal).
#   1) auto-allow (owner decision D8, A18): normal and full have autoAllowBashIfSandboxed with the sandbox
#      admin-required; bare keeps the sandbox off; solo keeps its auto mode
#   2) what keeps asking where auto-allow is on: push, recursive rm, git reset --hard and git clean at normal and full;
#      at full also the credentialed and cloud tools normal excludes (they run inside the sandbox there); publishing a
#      package at every level but bare (A9)
#   3) over-restrictions removed: «git add .gitignore» and «ls notes.exe.md» ask nowhere (A17); in solo, the read-only
#      excluded commands and «gh pr view», «az account show» do not ask, while the subcommands that change something,
#      reveal a secret or call an API do (A19); unattended solo work can delete its build folders
# The same cases were run once against the real Claude Code (2.1.332) through a local fake API (see CHANGELOG).
#
# Usage: bash tests/level-permissions.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }
export HOME="$T/home" WS_LEVELS_DIR="$T/levels" WS_FULL_READ=0
unset WS_LEVEL WS_PROFILE WS_AGENT CLAUDECODE
H="$ROOT/files/home"
mkdir -p "$HOME/.claude" "$HOME/.config/claude-levels" "$HOME/.config/claude-solo"
cp "$H/.claude/settings.json" "$HOME/.claude/"
cp "$H/.config/claude-levels/normal-adds.json" "$H/.config/claude-levels/network.json" "$HOME/.config/claude-levels/"
cp "$H/.config/claude-solo/settings.json" "$HOME/.config/claude-solo/"
L="$H/.local/bin/tmux-level"
for l in normal full bare solo solo-net; do bash "$L" --profile "$l" > "$T/$l.json" 2>/dev/null; done
# The settings Claude Code loads per level: normal and solo merge the user settings with their profile; full is built
# from them (its own --settings, user settings not loaded); bare is its profile.
jq -s '{ask: ([.[].permissions.ask // []] | add | unique)}' "$H/.claude/settings.json" "$T/normal.json" > "$T/eff-normal.json"
jq -s '{ask: ([.[].permissions.ask // []] | add | unique)}' "$H/.claude/settings.json" "$T/solo.json" > "$T/eff-solo.json"
jq -s '{ask: ([.[].permissions.ask // []] | add | unique)}' "$H/.claude/settings.json" "$T/solo-net.json" > "$T/eff-solo-net.json"
jq '{ask: (.permissions.ask // [])}' "$T/full.json" > "$T/eff-full.json"
jq '{ask: (.permissions.ask // [])}' "$T/bare.json" > "$T/eff-bare.json"
jq '{ask: (.permissions.ask // [])}' "$H/.claude/settings.json" > "$T/eff-base.json"

# asks <level> <command> — 0 when an ask rule of that level matches the command.
asks() {
  python3 -I - "$T/eff-$1.json" "$2" <<'PY'
import json, re, sys
rules = json.load(open(sys.argv[1]))["ask"]
cmd = sys.argv[2]
for r in rules:
    if not (r.startswith("Bash(") and r.endswith(")")):
        continue
    pat = "".join(".*" if c == "*" else re.escape(c) for c in r[5:-1])
    if re.fullmatch(pat, cmd, re.S):
        sys.exit(0)
sys.exit(1)
PY
}

echo "== 1. auto-allow inside the sandbox (D8)"
for l in normal full; do
  check "$l: autoAllowBashIfSandboxed, sandbox on and admin-required" \
    jq -e '.sandbox | .enabled == true and .autoAllowBashIfSandboxed == true and .allowUnsandboxedCommands == false' "$T/$l.json"
done
check "normal: still excludes the credentialed tools (they run outside the sandbox and go through the permission flow)" \
  jq -e '.sandbox.excludedCommands | index("az *") and index("git push *")' "$T/normal.json"
check "full: excludes nothing" jq -e '.sandbox | has("excludedCommands") | not' "$T/full.json"
check "bare: the sandbox stays off and no ask rule is added" jq -e '.sandbox.enabled == false and (.permissions | has("ask") | not)' "$T/bare.json"
for c in 'ls -la' 'npm test' 'cargo build' 'git status' 'git add src/app.ts' 'echo hi > out.txt'; do
  check "normal and full: «$c» asks nothing" bash -c '! asks normal "$1" && ! asks full "$1"' _ "$c"
done

echo "== 2. what keeps asking"
export -f asks; export T
for c in 'git push origin feat' 'git -C ../x push' 'git -c a=b push' 'rm -rf build' 'rm -r dist' 'rm -fr tmp' \
  'git reset --hard HEAD~1' 'git clean -fdx' 'git checkout -- .' 'find . -name x -delete'; do
  check "normal and full ask: $c" bash -c 'asks normal "$1" && asks full "$1"' _ "$c"
done
for c in 'az group delete -n x' 'az account get-access-token' 'az rest --uri x' 'gh pr merge 1' 'gh api /user' \
  'gh secret set X' 'kubectl get pods' 'terraform plan' 'aws s3 ls' 'helm list' 'psql -c x' 'git pull origin main' 'git fetch origin' \
  'git clone https://github.com/a/b'; do
  check "full asks (runs inside the sandbox there): $c" asks full "$c"
done
for c in 'npm publish' 'npm --registry x publish' 'pnpm publish' 'yarn npm publish' 'cargo publish' 'dotnet nuget push x.nupkg' \
  'twine upload dist/*' 'python3 -m twine upload dist/*' 'poetry publish' 'uv publish' 'gem push x.gem'; do
  check "publishing asks at normal, full and solo (A9): $c" bash -c 'asks normal "$1" && asks full "$1" && asks solo "$1"' _ "$c"
done
check "bare asks for none of it (it is Claude as it ships, with the floor of deny rules)" bash -c '! asks bare "npm publish" && ! asks bare "git push origin x"'

echo "== 3. over-restrictions removed"
for c in 'git add .gitignore' 'git add .github/workflows/ci.yml' 'ls notes.exe.md' 'cat setup.exe.config' 'git add -p'; do
  check "asks nowhere (A17): $c" bash -c 'for l in base normal full solo; do asks $l "$1" && exit 1; done; exit 0' _ "$c"
done
for c in 'git add .' 'git add . --dry-run' 'git add -A' 'git add --all' 'cmd.exe /c dir' 'powershell.exe -c x' \
  'certutil.exe -urlcache' '"/mnt/c/Program Files/x.exe" a'; do
  check "still asks (A17 kept the intent): $c" asks base "$c"
done
for c in 'gh pr view 12' 'gh pr list' 'gh pr checks' 'gh run view 3' 'gh issue view 4' 'az account show' 'az group list' \
  'az resource show --ids x' 'docker ps -a' 'docker logs api' 'docker compose ps --all' 'git ls-remote origin' 'rm -rf build'; do
  check "solo and solo-net do not ask (A19): $c" bash -c '! asks solo "$1" && ! asks solo-net "$1"' _ "$c"
done
for c in 'gh pr merge 1' 'gh pr create -f' 'gh pr comment 1 -b x' 'gh workflow run x' 'gh api repos/a/b' 'gh auth token' \
  'gh secret set X' 'gh repo create x' 'az group delete -n x' 'az account set -s x' 'az keyvault secret show -n x' \
  'az account get-access-token' 'az aks get-credentials -n x' 'az rest --uri x' 'az login' 'git push origin feat' \
  'kubectl get secret x' 'terraform apply' 'aws sts get-caller-identity' 'docker scout cves x' 'npm publish'; do
  check "solo and solo-net ask (A19 kept these): $c" bash -c 'asks solo "$1" && asks solo-net "$1"' _ "$c"
done

echo "== 4. ws-audit accepts the new solo ask list and still catches a hole"
for l in solo solo-net; do bash "$L" --settings-file "$l" >/dev/null 2>&1; done
# solo_audit — the status ws-audit gives «solo profiles: no command leaves the sandbox without asking».
solo_audit() {
  timeout 60 python3 -I -c '
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("wsa", sys.argv[1]).load_module()
out = []
m.res = lambda st, name, *a, **k: out.append((st, name))
m.p_sandbox()
print([s for s, n in out if n.startswith("solo profiles")][0])' "$H/.local/bin/ws-audit" 2>/dev/null | tail -1
}
check "ws-audit: the generated solo profiles pass" test "$(solo_audit)" == ok
jq '.permissions.ask -= ["Bash(gh api*)"]' "$WS_LEVELS_DIR/solo-net.json" > "$T/sn" && mv "$T/sn" "$WS_LEVELS_DIR/solo-net.json"
check "ws-audit: a solo-net profile whose gh asks lost gh api fails" test "$(solo_audit)" == fail

echo
echo "Result: $PASS ok · $FAIL failed"
(( FAIL == 0 ))
