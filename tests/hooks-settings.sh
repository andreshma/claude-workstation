#!/usr/bin/env bash
#
# tests/hooks-settings.sh — static and fixture checks of the phase-2 settings (files/home/.claude/settings.json), the
# managed policy template (files/etc/claude-code/managed-settings.json) and the hooks they register: valid JSON, the
# deny rules for MCP/plugin registration and for the agent's own configuration, the credential list shared by the
# sandbox and guard.sh, the hooks present and executable, the guard failing closed, the official security plugin
# enabled, the ConfigChange hook leaving an audit line, and disableAllHooks false in the managed template and in every
# profile tmux-level generates. Temporary HOME, no tmux, no network.
# Usage: bash tests/hooks-settings.sh
set -uo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
S="$root/files/home/.claude/settings.json"
M="$root/files/etc/claude-code/managed-settings.json"
HK="$root/files/home/.claude/hooks"
LIST="$root/files/home/.local/lib/ws-credential-paths.txt"
H="$(mktemp -d)"; trap 'rm -rf "$H"' EXIT
ok=0; bad=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok=$((ok + 1)); else bad=$((bad + 1)); printf '  FAIL  %s\n' "$d"; fi; }
has() { jq -e --arg r "$2" '.permissions.deny | index($r) != null' "$1"; }

check "settings.json is valid JSON" jq -e . "$S"
check "the managed template is valid JSON" jq -e . "$M"
for r in 'Bash(claude mcp add*)' 'Bash(claude mcp add-json*)' 'Bash(claude mcp remove*)' 'Bash(claude plugin install*)' \
         'Bash(gh auth token*)' 'Bash(ws-learn*)' 'Edit(~/.claude/settings.json)' 'Edit(~/.claude/hooks/**)' \
         'Edit(~/.claude.json)' 'Edit(~/.config/git/hooks/**)' 'Edit(~/.config/claude-levels/**)' 'Read(~/.config/ws-agent/**)'; do
  check "deny rule $r" has "$S" "$r"
done
check "bypassPermissions mode is disabled" jq -e '.permissions.disableBypassPermissionsMode == "disable"' "$S"
check "project .mcp.json servers are not approved wholesale" jq -e '.enableAllProjectMcpServers == false' "$S"
check "the official claude-security plugin is enabled" jq -e '.enabledPlugins["claude-security@claude-plugins-official"] == true' "$S"
check "the guard blocks when it fails (onFailure)" jq -e '[.hooks.PreToolUse[].hooks[] | select(.command == "~/.claude/hooks/guard.sh") | .onFailure] == ["block"]' "$S"
check "untrusted-content on WebFetch, WebSearch and MCP" jq -e '[.hooks.PostToolUse[] | select(.matcher == "^(WebFetch|WebSearch|mcp__.*)$") | .hooks[].command] == ["~/.claude/hooks/untrusted-content.sh"]' "$S"
check "untrusted-content on Bash: one entry, no if rule (the hook picks the network commands)" jq -e '[.hooks.PostToolUse[] | select(.matcher == "Bash") | .hooks[] | select(.command | startswith("~/.claude/hooks/untrusted-content.sh"))] | length == 1 and (.[0] | has("if") | not)' "$S"
check "prompt-screen on UserPromptSubmit" jq -e '[.hooks.UserPromptSubmit[].hooks[].command] | index("~/.claude/hooks/prompt-screen.sh") != null' "$S"
check "config-change on ConfigChange" jq -e '.hooks.ConfigChange[0].hooks[0].command == "~/.claude/hooks/config-change.sh"' "$S"
for f in guard.sh untrusted-content.sh prompt-screen.sh config-change.sh; do
  check "$f is executable" test -x "$HK/$f"
  check "$f is shellcheck-clean" shellcheck -S warning "$HK/$f"
done
# Phase-2 integration: runtime gate, memory gate and filter, protected state, the strict base (ADR-013).
check "ws-runtime-gate on PreToolUse and UserPromptSubmit" jq -e '[.hooks.PreToolUse[], .hooks.UserPromptSubmit[] | .hooks[].command | select(. == "~/.claude/hooks/ws-runtime-gate.sh")] | length == 2' "$S"
check "memory-gate on MemPalace tools and on prompts" jq -e '([.hooks.PreToolUse[] | select(.matcher == "mcp__.*mempalace.*") | .hooks[].command] == ["~/.claude/hooks/memory-gate.sh"]) and ([.hooks.UserPromptSubmit[].hooks[].command] | index("~/.claude/hooks/memory-gate.sh") != null)' "$S"
check "every MemPalace and recall hook goes through memory-filter.sh" jq -e '([.hooks[][].hooks[] | select(.command | endswith("/win-hook.sh"))] | length == 0) and ([.hooks[][].hooks[] | select(.command | endswith("/memory-filter.sh")) | select(.args[0] == "@HOME@/.claude/hooks/win-hook.sh") | .args[1:] | join(" ") | select(test("mempalace.exe hook run --hook (stop|precompact|session-end)|recall_hook"))] | length == 4)' "$S"
for r in 'Bash(ws-memory*)' 'Bash(ws-stop-all --clear*)' 'Bash(ws-telemetry budgets --override*)' 'Edit(~/.claude/audit/**)' \
         'Edit(~/.local/state/ws-stop-all)' 'Edit(~/.config/ws-kit/**)' 'Edit(~/.local/share/ws-kit/**)' 'Edit(~/.local/lib/ws-npm/**)' \
         'Edit(~/.config/agent-browser/**)' 'Edit(~/.config/ws-telegram/**)'; do
  check "deny rule $r" has "$S" "$r"
done
for r in 'Bash(*.exe)' 'Bash(*.exe *)' 'mcp__mempalace__*add*' 'Bash(mempalace *)' 'Bash(ws-kit-update*--allow-unsigned*)' 'Bash(ws-telegram approve*)' \
         'Bash(ws-telegram notify off*)' 'Bash(ws-telegram quiet*)' 'Bash(ws-telegram off*)'; do
  check "ask rule $r" jq -e --arg r "$r" '.permissions.ask | index($r) != null' "$S"
done
for f in ws-runtime-gate.sh memory-gate.sh memory-filter.sh; do check "$f is executable" test -x "$HK/$f"; done
check "the user settings exclude no command from the sandbox (strict base, ADR-013)" jq -e '.sandbox | has("excludedCommands") | not' "$S"
check "the normal level adds the exclusions (normal-adds.json)" \
  jq -e '(keys == ["sandbox"]) and (.sandbox | keys == ["allowUnsandboxedCommands", "enabled", "excludedCommands", "failIfUnavailable"]) and (.sandbox.excludedCommands | index("git push *"))' "$root/files/home/.config/claude-levels/normal-adds.json"
# A2: at normal the sandbox is admin-required (allowUnsandboxedCommands false through --settings), so a repository's
# enabled false or excludedCommands are ignored; the generated profile keeps that even when normal-adds.json is broken.
check "normal-adds.json makes the sandbox on, admin-required and failing closed" \
  jq -e '.sandbox | .enabled == true and .allowUnsandboxedCommands == false and .failIfUnavailable == true' "$root/files/home/.config/claude-levels/normal-adds.json"
check "the normal level adds no interpreter, shell or network client" \
  jq -e '[.sandbox.excludedCommands[] | select(test("^(bash|sh|zsh|python3?|node|curl|wget|ssh|env|sudo|docker [*]|docker (run|exec))( |$)"))] | length == 0' "$root/files/home/.config/claude-levels/normal-adds.json"
# The credential list (guard.sh) and the sandbox's denyRead are one list.
check "ws-credential-paths.txt equals sandbox.filesystem.denyRead" \
  diff <(grep -Ev '^[[:space:]]*(#|$)' "$LIST" | sort) <(jq -r '.sandbox.filesystem.denyRead[]' "$S" | sort)
# The read exceptions (ADR-035) and the sandbox's allowRead are one list too: single files, each inside a credential
# store, none a store itself.
XL="$root/files/home/.local/lib/ws-credential-exceptions.txt"
check "ws-credential-exceptions.txt equals sandbox.filesystem.allowRead" \
  diff <(grep -Ev '^[[:space:]]*(#|$)' "$XL" | sort) <(jq -r '.sandbox.filesystem.allowRead[]' "$S" | sort)
check "every read exception is one file inside a credential store" bash -c '
  entries() { grep -Ev "^[[:space:]]*(#|\$)" "$1"; }
  while IFS= read -r x; do
    [[ "$x" == */ || "$x" == *"/../"* || "$x" == *"**"* ]] && exit 1
    entries "$2" | grep -qxF -- "$x" && exit 1
    in=0; while IFS= read -r d; do [[ "$x" == "$d"/* ]] && in=1; done < <(entries "$2")
    (( in )) || exit 1
  done < <(entries "$1")' _ "$XL" "$LIST"
# A denyRead path with a read exception inside (ADR-035) cannot have a «/**» Read deny rule: it would also stop Bash
# reads of the exception, and a deny always wins. It needs per-item rules instead, checked below.
check "every denyRead path also has a Read deny rule" bash -c '
  for p in $(jq -r ".sandbox.filesystem.denyRead[] | gsub(\" \"; \"%20\")" "$1"); do
    p="${p//%20/ }"
    if jq -e --arg p "$p/" "[.sandbox.filesystem.allowRead[]? | startswith(\$p)] | any" "$1" >/dev/null; then
      jq -e --arg p "Read($p/" "[.permissions.deny[] | startswith(\$p)] | any" "$1" >/dev/null || { echo "$p"; exit 1; }
      jq -e --arg b "Read($p/**)" ".permissions.deny | index(\$b) == null" "$1" >/dev/null || { echo "$p"; exit 1; }
    else
      jq -e --arg a "Read($p)" --arg b "Read($p/**)" ".permissions.deny | index(\$a) != null or index(\$b) != null" "$1" >/dev/null || { echo "$p"; exit 1; }
    fi
  done' _ "$S"
# The Windows palace's per-item rules: every file MemPalace keeps there today is denied, the three logs are not.
# gitignore semantics, as Claude Code matches Read rules: «*» and «?» stay inside one path segment, «**» crosses
# them, and a rule that matches a folder also denies everything in it.
read -r -d '' PALACE_RULES_PY <<'PY'
import json, re, sys
settings = json.load(open(sys.argv[1]))
pre = "Read(/@WINHOME@/.mempalace/"
rules = [r[5:-1] for r in settings["permissions"]["deny"] if r.startswith(pre)]
def rx(pat):
    out, i = "", 0
    while i < len(pat):
        if pat.startswith("**", i):
            out += ".*"; i += 2
        elif pat[i] == "*":
            out += "[^/]*"; i += 1
        elif pat[i] == "?":
            out += "[^/]"; i += 1
        elif pat[i] == "[":
            j = pat.index("]", i + 1); body = pat[i + 1:j]
            out += "[" + ("^" + body[1:] if body.startswith("!") else body) + "]"; i = j + 1
        else:
            out += re.escape(pat[i]); i += 1
    return re.compile(out + r"\Z")
compiled = [rx(r) for r in rules]
def denied(path):
    parts = path.split("/")
    return any(c.match("/".join(parts[:n])) for c in compiled for n in range(2, len(parts) + 1))
m = "/@WINHOME@/.mempalace/"
keep = '''palace/chroma.sqlite3 palace/x/data_level0.bin daemon/h/token daemon/h/queue.sqlite3 daemon/h/daemon.log
  inbox/w/plan.md locks/x.lock locks/.last_reap wal/write_log.jsonl config.json config.json.bak hallways.sqlite3
  hallways.json.imported-1 knowledge_graph.sqlite3 knowledge_graph.sqlite3-wal known_entities.json
  known_entities.json.bak-1 tunnels.json .palace.mempalace.lock backups/palace-full-20261130-1230/chroma.sqlite3
  backups/chroma-model-backup/onnx_models/m.onnx backups/config-pre-cuda.json hook_state/mine_pids/m.pid
  hook_state/x_last_save hook_state/last_checkpoint hook_state/diary_checkpoint_x.json server/h/token
  server/h/serverinfo.json server/h/mesh_state.json server/h/hub.timed.log'''.split()
miss = [f for f in keep if not denied(m + f)]
spared = [f for f in ("backups/backup.log", "hook_state/hook.log", "server/h/hub.log") if denied(m + f)]
print("not denied:", miss, "denied:", spared)
sys.exit(1 if miss or spared else 0)
PY
check "the palace's Read deny rules cover its files and spare only the logs" python3 -c "$PALACE_RULES_PY" "$S"
# The managed floor: the same deny rules as the user file, the guard from a root-owned copy, failing closed.
check "the managed template carries the whole deny floor" \
  diff <(jq -r '.permissions.deny[]' "$M" | sort) <(jq -r '.permissions.deny[]' "$S" | sort)
check "the managed template runs the root-owned guard and fails closed" \
  jq -e '.hooks.PreToolUse[0].hooks[0] == {type: "command", command: "/etc/claude-code/hooks/guard.sh", onFailure: "block"}' "$M"
check "the managed template disables bypass mode" jq -e '.permissions.disableBypassPermissionsMode == "disable"' "$M"
# Hooks cannot be switched off from a repository (A1): managed disableAllHooks false outranks every source, and the
# emergency-stop gate runs from a root-owned copy too, failing closed on both events.
check "the managed template sets disableAllHooks false" jq -e '.disableAllHooks == false' "$M"
check "the managed template runs the root-owned runtime gate on tools and prompts, failing closed" \
  jq -e '[.hooks.PreToolUse[], .hooks.UserPromptSubmit[] | .hooks[] | select(.command == "/etc/claude-code/hooks/ws-runtime-gate.sh" and .onFailure == "block")] | length == 2' "$M"
check "the user runtime gate fails closed on tools and prompts (A13)" \
  jq -e '[.hooks.PreToolUse[], .hooks.UserPromptSubmit[] | .hooks[] | select(.command == "~/.claude/hooks/ws-runtime-gate.sh") | .onFailure] == ["block", "block"]' "$S"
check "the MCP pin gate fails closed on tool calls (A13)" \
  jq -e '[.hooks.PreToolUse[] | select(.matcher == "mcp__.*") | .hooks[] | select(.command == "~/.claude/hooks/mcp-pin-gate.sh") | .onFailure] == ["block"]' "$S"
check "the guard and the audit log run on every tool (no matcher: Monitor and PowerShell included)" \
  jq -e '[.hooks.PreToolUse[] | select(.hooks[].command == "~/.claude/hooks/guard.sh") | has("matcher")] == [false] and
         [.hooks.PreToolUse[] | select(.hooks[].command == "~/.claude/hooks/audit.sh tool") | has("matcher")] == [false]' "$S"
check "the sandbox notice covers every shell tool (Bash, Monitor, PowerShell)" \
  jq -e '[.hooks.PostToolUse[], .hooks.PostToolUseFailure[] | select(.hooks[].command == "~/.claude/hooks/ws-sandbox-notice.sh") | .matcher] == ["Bash|Monitor|PowerShell", "Bash|Monitor|PowerShell"]' "$S"
# Every profile tmux-level generates (each level, solo variants, agent identities and swarms use the same ones)
# carries disableAllHooks false; so does ws-memory's headless profile.
mkdir -p "$H/lv/.config/claude-levels" "$H/lv/.config/claude-solo" "$H/lv/.claude" "$H/lv/bin"
cp "$S" "$H/lv/.claude/settings.json"; cp "$root/files/home/.config/claude-levels/"*.json "$H/lv/.config/claude-levels/"
cp "$root/files/home/.config/claude-solo/settings.json" "$H/lv/.config/claude-solo/"
for l in full normal bare solo solo-net solo-unsandboxed; do
  check "the $l profile sets disableAllHooks false" bash -c \
    "HOME='$H/lv' bash '$root/files/home/.local/bin/tmux-level' --profile $l | jq -e '.disableAllHooks == false'"
done
check "a profile from a broken normal-adds.json still carries the floor" bash -c \
  "HOME='$H/lv' WS_NORMAL_ADDS=/nonexistent bash '$root/files/home/.local/bin/tmux-level' --profile normal | jq -e '.disableAllHooks == false'"
for v in "" "WS_NORMAL_ADDS=/nonexistent"; do
  check "the normal profile${v:+ (broken normal-adds.json)} keeps the sandbox admin-required" bash -c \
    "env HOME='$H/lv' $v bash '$root/files/home/.local/bin/tmux-level' --profile normal | jq -e '.sandbox | .enabled == true and .allowUnsandboxedCommands == false and .failIfUnavailable == true'"
done
for l in solo solo-net; do
  check "the $l profile keeps the sandbox admin-required" bash -c \
    "HOME='$H/lv' bash '$root/files/home/.local/bin/tmux-level' --profile $l | jq -e '.sandbox | .enabled == true and .allowUnsandboxedCommands == false'"
done
check "ws-memory's headless profile sets disableAllHooks false" python3 -I - "$root/files/home/.local/bin/ws-memory" "$H/lv" <<'EOF'
import importlib.machinery, importlib.util, json, os, sys
os.environ["HOME"] = sys.argv[2]; os.environ["WS_LEVELS_DIR"] = sys.argv[2] + "/levels"; os.environ.pop("CLAUDE_CONFIG_DIR", None)
loader = importlib.machinery.SourceFileLoader("ws_memory", sys.argv[1])
spec = importlib.util.spec_from_loader("ws_memory", loader); m = importlib.util.module_from_spec(spec); loader.exec_module(m)
short = next(iter(m.TOOLS))
sys.exit(0 if json.loads(m.profile(short).read_text()).get("disableAllHooks") is False else 1)
EOF
check "the managed template sets no allow rules or excluded commands" jq -e '(.permissions.allow // []) == [] and (.sandbox.excludedCommands // []) == []' "$M"
# ConfigChange: one audit line with the source and the file.
mkdir -p "$H/.claude/hooks"
printf '#!/bin/bash\ncat >/dev/null; printf "%%s|%%s\\n" "$1" "$2" >> "%s/audit.log"\n' "$H" > "$H/.claude/hooks/audit.sh"
chmod +x "$H/.claude/hooks/audit.sh"
printf '{"hook_event_name":"ConfigChange","session_id":"s","source":"user_settings","file_path":"/h/.claude/settings.json"}' |
  HOME="$H" bash "$HK/config-change.sh"; r=$?
check "config-change exits 0" test "$r" -eq 0
check "config-change logs the source and the file" grep -qx 'config-change|user_settings /h/.claude/settings.json' "$H/audit.log"
r="$(printf 'nope' | HOME="$H" bash "$HK/config-change.sh" >/dev/null 2>&1; echo $?)"
check "config-change never fails" test "$r" -eq 0

# install.sh --managed: prints every sudo command, writes nothing in a dry run, never runs without a terminal.
mkdir -p "$H/mh/bin"; printf '#!/bin/sh\nexit 0\n' > "$H/mh/bin/reg.exe"; chmod +x "$H/mh/bin/reg.exe"
printf '#!/bin/sh\necho "sudo was called" >> "%s/sudo.log"\n' "$H" > "$H/mh/bin/sudo"; chmod +x "$H/mh/bin/sudo"
out="$(HOME="$H/mh" PATH="$H/mh/bin:$PATH" bash "$root/install.sh" --managed --dry-run --win-user tester 2>&1)"
check "--managed --dry-run lists the drop-in, the root guard and runtime gate and the credential list" bash -c '
  grep -q "sudo install -o root -g root -m 644 .*managed-settings.json /etc/claude-code/managed-settings.d/50-ws-kit.json" <<<"$1" &&
  grep -q "sudo install -o root -g root -m 755 .*/guard.sh /etc/claude-code/hooks/guard.sh" <<<"$1" &&
  grep -q "sudo install -o root -g root -m 755 .*/ws-runtime-gate.sh /etc/claude-code/hooks/ws-runtime-gate.sh" <<<"$1" &&
  grep -q "/etc/claude-code/ws-credential-paths.txt" <<<"$1" && grep -q "Dry run: nothing was run" <<<"$1"' _ "$out"
check "--managed --dry-run runs no sudo and installs nothing else" bash -c "[[ ! -e '$H/sudo.log' && ! -e '$H/mh/.claude' ]]"
HOME="$H/mh" PATH="$H/mh/bin:$PATH" bash "$root/install.sh" --managed --win-user tester </dev/null >/dev/null 2>&1; r=$?
check "--managed without a terminal refuses and runs no sudo" bash -c "[[ $r != 0 && ! -e '$H/sudo.log' ]]"

# A16: the deny rules block the write forms of core.hooksPath and leave the reads alone. denied <file> <command> —
# 0 when a Bash(…) deny rule of the file matches the command (Claude Code's wildcard: * is any text).
denied() {
  jq -r '.permissions.deny[] | select(startswith("Bash(")) | .[5:-1]' "$1" | python3 -c '
import re, sys
cmd = sys.argv[1]
sys.exit(0 if any(re.fullmatch(".*".join(map(re.escape, r.rstrip("\n").split("*"))), cmd) for r in sys.stdin) else 1)' "$2"
}
not_denied() { ! denied "$@"; }
for f in "$S" "$M"; do
  for c in 'git config core.hooksPath /dev/null' 'git config --global core.hooksPath /tmp/x' 'git config --unset core.hooksPath' \
           'git config --global --unset-all core.hooksPath' 'git config unset core.hooksPath' 'git config set core.hooksPath x' \
           'git config --replace-all core.hooksPath x' 'git -c core.hooksPath=/dev/null commit -m x'; do
    check "${f##*/} denies: $c" denied "$f" "$c"
  done
  for c in 'git config --get core.hooksPath' 'git config --global --get core.hooksPath' 'git config core.hooksPath' \
           'git config get core.hooksPath'; do
    check "${f##*/} lets the read through: $c" not_denied "$f" "$c"
  done
done

printf 'hooks-settings: %d ok, %d failed\n' "$ok" "$bad"
(( bad == 0 ))
