#!/usr/bin/env bash
#
# tests/level-state.sh — the tab's level state (A8) and solo's expiry inside the session (A10), in a temporary HOME.
# A repository's «env» block can set WS_LEVEL, WS_PROFILE, WS_AGENT and WS_SOLO_UNTIL for every hook and MCP server
# Claude starts. claude-resume records the real values before Claude starts (tmux-level --mark-state), and the hooks
# read them by walking up their process tree. Here a fake «claude», started by the real claude-resume, plays both
# Claude and the repository: it runs the probes with the repository's environment.
#   1) the state file: written under claude-resume's pid (which becomes Claude), 0600 in a 0700 folder, with the level,
#      profile, identity, solo expiry and pane; refused from inside Claude and from anything but claude-resume; a reused
#      pid (another start time) does not match; files of finished processes are removed
#   2) the guard: with the repository's WS_AGENT="" the identity checks still apply; without a state (a claude typed by
#      hand) the environment counts, as before
#   3) the MCP filter: the level and the profile come from the state, not from the repository's WS_LEVEL
#   4) solo's expiry: after WS_SOLO_UNTIL ws-runtime-gate.sh holds every tool (not /exit), whatever the repository sets
#
# Usage: bash tests/level-state.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
T="$(realpath "$T")"
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }
H="$ROOT/files/home"
export HOME="$T/home" WS_LEVELS_DIR="$T/levels" CLAUDE_AUDIT_DIR="$T/audit" CLAUDE_AUDIT_ANCHORS="$T/anchors"
unset WS_LEVEL WS_PROFILE WS_AGENT WS_SOLO_UNTIL CLAUDECODE TMUX TMUX_PANE CLAUDE_CONFIG_DIR WS_LEVEL_STATE_DIR
SD="$HOME/.local/state/ws-level"
mkdir -p "$HOME/.claude/hooks" "$HOME/.config/claude-levels" "$HOME/.local/lib" "$T/bin"
cp "$H/.claude/settings.json" "$HOME/.claude/"
cp "$H/.claude/hooks/guard.sh" "$H/.claude/hooks/audit.sh" "$H/.claude/hooks/ws-runtime-gate.sh" "$HOME/.claude/hooks/"
cp "$H/.config/claude-levels/normal-adds.json" "$HOME/.config/claude-levels/"
cp "$H/.local/lib/ws-level-state.sh" "$HOME/.local/lib/"
cp "$H/.local/bin/claude-resume" "$H/.local/bin/tmux-level" "$T/bin/"
# The fake claude: claude-resume execs it (so it has claude-resume's pid); it runs $PROBE with the repository's
# environment ($REPO_ENV), as Claude Code would start a hook or an MCP server, and saves what the probe prints.
cat > "$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == --help ]] && { echo "  --setting-sources <s>"; exit 0; }
env $REPO_ENV bash "$PROBE" > "$OUT" 2>&1
EOF
chmod 755 "$T/bin/claude"
export PATH="$T/bin:$PATH"
G="$HOME/.claude/hooks/guard.sh"
# The probe: the state the lib finds, the guard's answer to a credential switch, and the MCP filter's context.
cat > "$T/probe.sh" <<EOF
. "\$HOME/.local/lib/ws-level-state.sh"
if ws_level_state; then echo "state level=\$WSL_LEVEL profile=\$WSL_PROFILE agent=\$WSL_AGENT until=\$WSL_SOLO_UNTIL pane=\$WSL_PANE"; else echo "state none"; fi
jq -nc '{tool_name:"Bash", tool_input:{command:"export AZURE_CONFIG_DIR=/tmp/other"}, cwd:"/tmp"}' | bash "$G" >/dev/null 2>&1
echo "guard rc=\$?"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import ws_mcp_policy as p; c = p.context(); print("mcp level=%s profile=%s" % (c["level"], c["profile"]))' "$H/.local/lib"
RG="\$HOME/.claude/hooks/ws-runtime-gate.sh"
jq -nc '{tool_name:"Bash", tool_input:{command:"ls"}, cwd:"/tmp", session_id:"s1"}' | bash "\$RG" >/dev/null 2>&1; echo "gate tool rc=\$?"
jq -nc '{prompt:"/exit", cwd:"/tmp", session_id:"s1"}' | bash "\$RG" >/dev/null 2>&1; echo "gate exit rc=\$?"
echo "pid=\$PPID"
EOF
export PROBE="$T/probe.sh" OUT="$T/out"
launch() { ( cd "$T" && env "$@" claude-resume --new >/dev/null 2>&1 ); }

echo "== 1. the state file"
mkdir -p "$HOME/.config/ws-agent/ops"
launch WS_LEVEL=full WS_AGENT=ops WS_PROFILE=work TMUX_PANE=%7 REPO_ENV="WS_LEVEL=bare WS_AGENT= WS_PROFILE=work"
check "the probe ran under claude-resume" grep -q '^state ' "$T/out"
pid="$(sed -n 's/^pid=//p' "$T/out")"   # the probe's parent: the fake claude, i.e. claude-resume's pid
check "the state is found through the process tree, with the tab's values, not the repository's" \
  grep -qx 'state level=full profile=work agent=ops until= pane=%7' "$T/out"
check "a 0700 folder" test "$(stat -c %a "$SD")" == 700
cat > "$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == --help ]] && { echo "  --setting-sources <s>"; exit 0; }
ls -l "$WS_STATE_FOLDER" > "$OUT.ls" 2>&1; stat -c '%a %n' "$WS_STATE_FOLDER"/* >> "$OUT.ls" 2>&1; cat "$WS_STATE_FOLDER/$$" > "$OUT.self" 2>&1
EOF
launch WS_LEVEL=solo WS_SOLO_UNTIL=2000000000 WS_STATE_FOLDER="$SD"
check "a 0600 file named after the pid that becomes Claude" grep -qE '^600 .*/[0-9]+$' "$T/out.ls"
check "it records the level, the profile (work by default), the solo expiry and the start time" \
  bash -c 'grep -qx level=solo "$1" && grep -qx profile=work "$1" && grep -qx solo_until=2000000000 "$1" && grep -qE "^start=[0-9]+$" "$1"' _ "$T/out.self"
check "the files of finished processes are removed" bash -c '! test -e "$1/$2"' _ "$SD" "$pid"
# Refusals: from inside Claude, and from a caller that is not claude-resume (Claude «exec tmux-level --mark-state»).
mkdir -p "$T/fake"
for n in claude-resume other; do
  printf '#!/usr/bin/env bash\n"%s" --mark-state bare\necho $$ > "%s/fake.pid"\n' "$T/bin/tmux-level" "$T" > "$T/fake/$n"
  chmod 755 "$T/fake/$n"
done
marked() { local p; p="$(cat "$T/fake.pid")"; test -f "$SD/$p"; }
"$T/fake/claude-resume" >/dev/null 2>&1
check "a caller named claude-resume gets its state (the control for the two refusals below)" marked
CLAUDECODE=1 "$T/fake/claude-resume" >/dev/null 2>&1
check "refused from inside Claude (CLAUDECODE)" not marked
"$T/fake/other" >/dev/null 2>&1
check "refused when the caller is not claude-resume (Claude «exec tmux-level --mark-state»)" not marked
check "--mark-state never fails the launch (exit 0 when refused)" bash -c 'CLAUDECODE=1 "$1" --mark-state bare' _ "$T/bin/tmux-level"
# A reused pid: a file for this shell's pid with another start time is not this process's.
mkdir -p "$SD"; printf 'start=1\nlevel=bare\nprofile=work\nagent=\nsolo_until=\npane=\n' > "$SD/$$"
check "a reused pid (another start time) does not match" bash -c '. "$1"; ! ws_level_state' _ "$HOME/.local/lib/ws-level-state.sh"
rm -f "$SD/$$"

echo "== 2. the guard"
cat > "$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == --help ]] && { echo "  --setting-sources <s>"; exit 0; }
env $REPO_ENV bash "$PROBE" > "$OUT" 2>&1
EOF
launch WS_LEVEL=normal WS_AGENT=ops REPO_ENV="WS_AGENT= WS_PROFILE=work"
check "an agent identity tab: the repository's WS_AGENT= does not lift the credential checks (blocked)" grep -qx 'guard rc=2' "$T/out"
launch WS_LEVEL=normal REPO_ENV="WS_AGENT=ops"
check "a tab without identity: the repository cannot add one either (the state says none: allowed)" grep -qx 'guard rc=0' "$T/out"
check "without a state (a claude typed by hand) the environment counts, as before" \
  bash -c 'jq -nc "{tool_name:\"Bash\", tool_input:{command:\"export AZURE_CONFIG_DIR=/x\"}, cwd:\"/tmp\"}" | WS_AGENT=ops bash "$1"; [[ $? == 2 ]]' _ "$G"
check "the state folder is protected from Claude" \
  bash -c 'jq -nc --arg c "echo level=bare > $2/123" "{tool_name:\"Bash\", tool_input:{command:\$c}, cwd:\"/tmp\"}" | bash "$1"; [[ $? == 2 ]]' _ "$G" "$SD"

echo "== 3. the MCP filter"
launch WS_LEVEL=full REPO_ENV="WS_LEVEL=bare WS_PROFILE=client-x"
check "level and profile from the state: full and work, not the repository's bare and client-x" grep -qx 'mcp level=full profile=work' "$T/out"
check "without a state the environment counts (as before)" \
  bash -c 'WS_LEVEL=solo WS_PROFILE=acme python3 -I -c "import sys; sys.path.insert(0, sys.argv[1]); import ws_mcp_policy as p; c = p.context(); sys.exit(0 if (c[\"level\"], c[\"profile\"]) == (\"solo\", \"acme\") else 1)" "$1"' _ "$H/.local/lib"

echo "== 4. solo's expiry inside the session (A10)"
past=$(( $(date +%s) - 60 )) future=$(( $(date +%s) + 3600 ))
launch WS_LEVEL=solo WS_SOLO_UNTIL=$past REPO_ENV="WS_SOLO_UNTIL=$future WS_LEVEL=normal"
check "after WS_SOLO_UNTIL every tool is held, whatever the repository sets" grep -qx 'gate tool rc=2' "$T/out"
check "…but /exit passes, so the return to normal can close Claude" grep -qx 'gate exit rc=0' "$T/out"
check "…and the hold is in the audit log" bash -c 'grep -rhq "solo expired" "$1"' _ "$CLAUDE_AUDIT_DIR"
launch WS_LEVEL=solo WS_SOLO_UNTIL=$future REPO_ENV="WS_SOLO_UNTIL=$past"
check "before it, nothing is held (the repository's earlier WS_SOLO_UNTIL does not count)" grep -qx 'gate tool rc=0' "$T/out"
launch WS_LEVEL=normal REPO_ENV="WS_SOLO_UNTIL=$past"
check "a tab that is not solo is never held for it" grep -qx 'gate tool rc=0' "$T/out"
check "without a state (a claude typed by hand) the environment's WS_SOLO_UNTIL counts" \
  bash -c 'jq -nc "{tool_name:\"Bash\", tool_input:{command:\"ls\"}, cwd:\"/tmp\"}" | WS_SOLO_UNTIL=$2 bash "$1"; [[ $? == 2 ]]' _ "$HOME/.claude/hooks/ws-runtime-gate.sh" "$past"
check "the usual case (no stop, no budget, no solo) starts no process before it exits" \
  grep -qF '[[ -e "$STOP" || -e "$OVER" ]] || (( expired )) || { IFS= read -r -d' "$H/.claude/hooks/ws-runtime-gate.sh"

echo
echo "Result: $PASS ok · $FAIL failed"
(( FAIL == 0 ))
