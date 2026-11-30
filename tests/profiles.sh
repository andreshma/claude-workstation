#!/usr/bin/env bash
#
# tests/profiles.sh — per-tab profiles (ws-profile, ADR-021) in a temporary HOME, with a simulated tmux and fake
# claude, az and gh that only log their arguments and environment: creating a profile (isolated by default, shared
# with --share-with), the logins with each profile's own folders, refusing to run inside Claude, the environment a
# shell or a restarted tab gets (project pin > tab > default), the fence against other profiles' conversations and
# logins, the MemPalace modes (off blocks, wing:W rewrites the wing), switching a tab (resume only with a shared
# store), claude-account as a wrapper, removing, the audit checks, the migration from claude-accounts and the AWS
# CLI's own files per profile (ADR-030, with a fake aws).
# No tmux server is started, nothing outside the temporary folder is read or written.
#
# Usage: bash tests/profiles.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }

K="$ROOT/files/home"
H="$T/home" F="$T/fake" L="$T/log"
mkdir -p "$H/.local/bin" "$H/.local/lib" "$H/.claude/hooks" "$H/.claude/projects/-repo" "$H/.config/tmux-claude" \
         "$H/.config/claude-levels" "$F" "$T/repos/acme-app/src" "$T/repos/acme-app.wt/feature" "$T/repos/other"
for b in ws-profile claude-account tmux-level claude-resume; do cp "$K/.local/bin/$b" "$H/.local/bin/"; done
cp "$K/.local/lib/ws-profile.sh" "$K/.local/lib/ws-credential-paths.txt" "$K/.local/lib/ws_secrets.py" "$K/.local/lib/ws-secret-patterns.txt" "$H/.local/lib/"
cp "$K/.claude/settings.json" "$H/.claude/settings.json"
cp "$K/.claude/hooks/"{memory-filter.sh,memory-gate.sh,guard.sh} "$H/.claude/hooks/"
cp "$K/.config/tmux-claude/accounts.sh" "$H/.config/tmux-claude/"
cp "$K/.config/claude-levels/normal-adds.json" "$H/.config/claude-levels/"
echo '{"type":"user","cwd":"/repo"}' > "$H/.claude/projects/-repo/c1.jsonl"
echo '{"hasCompletedOnboarding":true,"theme":"dark","oauthAccount":{"emailAddress":"owner@example.test"},"mcpServers":{"mempalace":{"type":"stdio"},"azure":{"type":"stdio"}}}' > "$H/.claude.json"
printf '#!/bin/bash\ncat >/dev/null; printf "%%s|%%s\\n" "$1" "$2" >> "%s/audit.log"\n' "$T" > "$H/.claude/hooks/audit.sh"
chmod +x "$H/.claude/hooks/"*.sh "$H/.local/bin/"*

# Fake CLIs: each logs «name args | the variables of a profile». claude answers auth status per config dir.
for c in claude az gh; do
  cat > "$F/$c" <<EOF
#!/bin/bash
echo "$c \$* | CLAUDE_CONFIG_DIR=\${CLAUDE_CONFIG_DIR:-} AZURE_CONFIG_DIR=\${AZURE_CONFIG_DIR:-} GH_CONFIG_DIR=\${GH_CONFIG_DIR:-} KUBECONFIG=\${KUBECONFIG:-} WS_PROFILE=\${WS_PROFILE:-} WS_MEMORY=\${WS_MEMORY:-}" >> "$L"
if [[ "$c \${1:-} \${2:-}" == "claude auth status" ]]; then
  case "\${CLAUDE_CONFIG_DIR:-}" in *personal) echo "Organization: \${ORG_PERSONAL:-Personal Org}" ;; "") echo "Organization: Company" ;; *) echo "Organization: Client" ;; esac
fi
exit 0
EOF
  chmod +x "$F/$c"
done
# Simulated tmux: logs every call; answers the queries the scripts make from FAKE_* variables (no server).
cat > "$F/tmux" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$FAKE_DIR/tmux.log"
case "$1" in
  display) case "${!#}" in
             *pane_current_command*) echo bash ;; *pane_pid*) echo 999999 ;; *pane_current_path*) echo "${FAKE_PATH:-/tmp}" ;;
             '#W') echo api ;; *window_id*) echo @1 ;; *pane_id*) echo %1 ;; *) echo x ;; esac ;;
  show|show-options) o="${!#}"; v="FAKE_${o#@}"; [[ -n "${!v:-}" ]] && echo "${!v}" ;;
  has-session) exit 1 ;;
esac
exit 0
EOF
chmod +x "$F/tmux"
export FAKE_DIR="$T"
unset TMUX TMUX_PANE CLAUDECODE CLAUDE_CONFIG_DIR WS_PROFILE WS_PROFILE_PANE WS_MEMORY WS_AGENT AZURE_CONFIG_DIR GH_CONFIG_DIR \
      KUBECONFIG AZURE_TOKEN_CREDENTIALS XDG_CONFIG_HOME XDG_CACHE_HOME AWS_CONFIG_FILE AWS_SHARED_CREDENTIALS_FILE AWS_PROFILE \
      AWS_LOGIN_CACHE_DIRECTORY AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_DEFAULT_PROFILE GIT_SSH_COMMAND \
      CLAUDE_CODE_ENABLE_TELEMETRY OTEL_EXPORTER_OTLP_ENDPOINT CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC GIT_CONFIG_COUNT
export WS_KIT="$ROOT"   # the kit's own MCP servers (files/mcp-servers.json): the only ones a profile gets (B-03)
unset WS_KIT_MCP
run() { env HOME="$H" PATH="$H/.local/bin:$F:/usr/bin:/bin" WS_LEVELS_DIR="$T/levels" "$@"; }
WP() { run ws-profile "$@"; }
TEN=00000000-0000-0000-0000-0000000000aa SUB=00000000-0000-0000-0000-0000000000bb   # placeholders, not real ids

echo "1) Creating profiles"
check "an invalid name is refused" not WP new "Bad Name" --no-login
check "a built-in name is refused" not WP new work --no-login
check "it refuses to run inside Claude (logins are yours)" bash -c "! CLAUDECODE=1 HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile new inside --no-login && [[ ! -e '$H/.config/ws-profiles/inside' ]]"
WP new acme --tenant "$TEN" --subscription "$SUB" --no-login > "$T/new.out" 2>&1
A="$H/.claude-profiles/acme" C="$H/.config/ws-agent/acme"
check "new writes profile.conf (0600) with the tenant, subscription and isolated defaults" bash -c "
  [[ \$(stat -c %a '$H/.config/ws-profiles/acme/profile.conf') == 600 ]] && grep -qx 'tenant=$TEN' '$H/.config/ws-profiles/acme/profile.conf' \
  && grep -qx 'share_conversations=no' '$H/.config/ws-profiles/acme/profile.conf' && grep -qx 'memory=off' '$H/.config/ws-profiles/acme/profile.conf'"
check "its credential dirs are under ~/.config/ws-agent/acme (0700): the agent identity of the same name" bash -c "
  [[ \$(stat -c %a '$C') == 700 && \$(stat -c %a '$C/azure') == 700 && -d '$C/gh' && -d '$C/kube' ]]"
check "the kit setup is linked (settings, hooks) and the conversations are NOT" bash -c "
  [[ -L '$A/settings.json' && -L '$A/hooks' && ! -e '$A/projects' && ! -e '$A/history.jsonl' && ! -e '$A/.credentials.json' ]]"
check "the start-up state and MCP servers are copied, without the account or MemPalace (memory off)" \
  jq -e '.hasCompletedOnboarding and .mcpServers.azure and (.mcpServers.mempalace | not) and (.oauthAccount | not)' "$A/.claude.json"
check "a profile that already exists is not overwritten" not WP new acme --no-login
WP new beta --share-with acme --memory wing:beta_wing --no-login >/dev/null 2>&1
check "--share-with links its conversations to that profile's store" bash -c "[[ \$(readlink '$H/.claude-profiles/beta/projects') == '$A/projects' && -d '$A/projects' ]]"
check "--memory wing:W is stored; an invalid memory value is refused" bash -c "grep -qx 'memory=wing:beta_wing' '$H/.config/ws-profiles/beta/profile.conf' && ! HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile new bad --memory 'wing:../x' --no-login"
check "list shows the built-in and the custom profiles" bash -c "WP() { env HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile \"\$@\"; }; o=\$(WP list); [[ \$o == *work* && \$o == *personal* && \$o == *acme*off*own* && \$o == *beta*wing:beta_wing*'with acme'* ]]"

echo "2) Logins, each with the profile's own folders"
: > "$L"
WP login acme azure >/dev/null 2>&1
check "az login --tenant and az account set --subscription run with the profile's AZURE_CONFIG_DIR" bash -c "
  grep -q '^az login --tenant $TEN | .*AZURE_CONFIG_DIR=$C/azure' '$L' && grep -q '^az account set --subscription $SUB | .*AZURE_CONFIG_DIR=$C/azure' '$L'"
WP login acme gh >/dev/null 2>&1; WP login acme claude >/dev/null 2>&1
check "gh auth login runs with its GH_CONFIG_DIR, claude auth login with its CLAUDE_CONFIG_DIR" bash -c "
  grep -q '^gh auth login --insecure-storage | .*GH_CONFIG_DIR=$C/gh' '$L' && grep -q '^claude auth login | CLAUDE_CONFIG_DIR=$A ' '$L'"
printf 'apiVersion: v1\n' > "$T/kc"; printf '%s\n' "$T/kc" | WP login acme kube >/dev/null 2>&1
check "the kubeconfig is copied into the profile (0600)" bash -c "[[ \$(stat -c %a '$C/kube/config') == 600 ]]"
check "a login from inside Claude is refused" not env CLAUDECODE=1 HOME="$H" PATH="$H/.local/bin:$F:/usr/bin:/bin" ws-profile login acme claude

echo "3) The environment of a profile"
envof() { run bash -c 'eval "$(ws-profile --export '"$1"')" && echo "${CLAUDE_CONFIG_DIR:-unset}|${AZURE_CONFIG_DIR:-unset}|${GH_CONFIG_DIR:-unset}|${KUBECONFIG:-unset}|${AZURE_TOKEN_CREDENTIALS:-unset}|$WS_PROFILE|${WS_MEMORY:-unset}"'; }
check "acme: its Claude dir, az, gh and kubectl folders, the Azure MCP pinned to the az login, memory off" \
  test "$(envof acme)" == "$A|$C/azure|$C/gh|$C/kube/config|AzureCliCredential|acme|off"
check "personal: ~/.claude-personal and your usual credentials; work: CLAUDE_CONFIG_DIR unset" \
  bash -c "[[ \"$(envof personal)\" == '$H/.claude-personal|unset|unset|unset|unset|personal|unset' && \"$(envof work)\" == 'unset|unset|unset|unset|unset|work|unset' ]]"
r="$(run env KUBECONFIG=/my/kube.conf bash -c 'eval "$(ws-profile --export acme)"; eval "$(ws-profile --export work)"; echo "${AZURE_CONFIG_DIR:-unset}|${KUBECONFIG:-unset}|${AZURE_TOKEN_CREDENTIALS:-unset}"')"
check "back to work drops what acme set, and only that" test "$r" == "unset|unset|unset"
r="$(run env KUBECONFIG=/my/kube.conf bash -c 'eval "$(ws-profile --export work)"; echo "$KUBECONFIG"')"
check "a built-in profile keeps a KUBECONFIG of your own" test "$r" == /my/kube.conf
check "an invalid name exports «false», so «eval … && claude» does not start Claude" bash -c "
  [[ \$(HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile --export 'x;rm' 2>/dev/null) == false ]]"

echo "4) Which profile a new shell gets (accounts.sh): project pin > tab > default"
WP project acme "$T/repos/acme-app" >/dev/null 2>&1
sh_in() { ( cd "$1" && env -u CLAUDE_CONFIG_DIR -u WS_PROFILE ${2:+"$2"} HOME="$H" PATH="$H/.local/bin:$F:/usr/bin:/bin" FAKE_DIR="$T" \
             bash -c ". '$H/.config/tmux-claude/accounts.sh'; echo \"\${WS_PROFILE:-none}|\${CLAUDE_CONFIG_DIR:-unset}|\${AZURE_CONFIG_DIR:-unset}\"" 2>/dev/null ); }
check "the pinned repo, a subfolder and its worktree open with acme" bash -c "
  [[ '$(sh_in "$T/repos/acme-app/src")' == 'acme|$A|$C/azure' && '$(sh_in "$T/repos/acme-app.wt/feature")' == 'acme|$A|$C/azure' ]]"
check "another folder opens with the default (work)" test "$(sh_in "$T/repos/other")" == "work|unset|unset"
WP use personal >/dev/null 2>&1
check "ws-profile use sets the default for new tabs" test "$(sh_in "$T/repos/other")" == "personal|$H/.claude-personal|unset"
check "the project pin wins over the default" test "$(sh_in "$T/repos/acme-app")" == "acme|$A|$C/azure"
check "a split of a tab with a profile takes the tab's profile (@cprofile)" \
  test "$(sh_in "$T/repos/other" "TMUX=/x,1,0" | head -1)" == "personal|$H/.claude-personal|unset"
r="$( cd "$T/repos/other" && env HOME="$H" PATH="$H/.local/bin:$F:/usr/bin:/bin" FAKE_DIR="$T" TMUX=/x,1,0 TMUX_PANE=%7 FAKE_cprofile=beta \
      bash -c ". '$H/.config/tmux-claude/accounts.sh'; echo \"\$WS_PROFILE|\$WS_MEMORY\"" 2>/dev/null )"
check "…with TMUX_PANE: the tab's beta, and its memory mode" test "$r" == "beta|wing:beta_wing"
r="$( cd "$T/repos/other" && env HOME="$H" PATH="$H/.local/bin:$F:/usr/bin:/bin" FAKE_DIR="$T" TMUX=/x,1,0 TMUX_PANE=%8 WS_PROFILE=acme WS_PROFILE_PANE=%3 \
      bash -c ". '$H/.config/tmux-claude/accounts.sh'; echo \"\$WS_PROFILE\"" 2>/dev/null )"
check "a new pane does not inherit another pane's profile from the server's environment" test "$r" == personal
r="$( cd "$T/repos/other" && env HOME="$H" PATH="$H/.local/bin:$F:/usr/bin:/bin" WS_PROFILE=acme \
      bash -c ". '$H/.config/tmux-claude/accounts.sh'; echo \"\$WS_PROFILE\"" 2>/dev/null )"
check "a nested shell of a profiled shell keeps its profile" test "$r" == acme
r="$( cd "$T/repos/other" && env HOME="$H" PATH="$H/.local/bin:$F:/usr/bin:/bin" CLAUDE_CONFIG_DIR=/my/own/claude \
      bash -c ". '$H/.config/tmux-claude/accounts.sh'; echo \"\$CLAUDE_CONFIG_DIR\"" 2>/dev/null )"
check "a CLAUDE_CONFIG_DIR of your own is left alone" test "$r" == /my/own/claude
check "--resolve gives the same answer" test "$(WP --resolve "$T/repos/acme-app.wt/feature")" == acme
WP use work >/dev/null 2>&1

echo "5) The fence: other profiles' conversations and logins (tmux-level --fenced, claude-resume)"
echo x > "$A/.credentials.json"; mkdir -p "$A/projects/-x"
fw="$(WP --fence work)"; fa="$(WP --fence acme)"; fb="$(WP --fence beta)"
check "work's tabs cannot read acme's conversations nor any profile's Claude login" \
  jq -e --arg a "$A" '(.dirs | index($a + "/projects")) and (.files | index($a + "/.credentials.json")) and (.dirs | index($ENV.HOME + "/.claude/projects") | not)' <<<"$fw"
check "acme's tabs cannot read work's conversations, the MemPalace copies or the audit log" \
  env HOME="$H" jq -e '(.dirs | index($ENV.HOME + "/.claude/projects")) and (.dirs | index($ENV.HOME + "/.cache/ws-memory")) and (.dirs | index($ENV.HOME + "/.claude/audit"))' <<<"$fa"
check "beta shares acme's store: acme's conversations stay readable to it, work's do not" \
  env HOME="$H" jq -e --arg a "$A" '(.dirs | index($a + "/projects") | not) and (.dirs | index($ENV.HOME + "/.claude/projects"))' <<<"$fb"
mkdir -p "$T/levels"; echo '{"sandbox":{"excludedCommands":["az *"]}}' > "$T/levels/normal.json"
g="$(run env WS_PROFILE=acme tmux-level --fenced "$T/levels/normal.json")"
check "tmux-level --fenced writes normal@acme.json (0600): only adds denyRead and Read deny rules" bash -c "
  [[ '$g' == '$T/levels/normal@acme.json' && \$(stat -c %a '$g') == 600 ]] && jq -e --arg w '/$H/.claude/projects' --arg c '/$A/.credentials.json' \
  '(.sandbox.excludedCommands == [\"az *\"]) and (.sandbox.filesystem.denyRead | index(\$w)) and (.sandbox.filesystem.denyRead | index(\$c))
   and (.permissions.deny | index(\"Read(\" + \$w + \"/**)\")) and (.permissions.deny | index(\"Read(\" + \$c + \")\"))' '$g'"
# Cross-session messaging (ADR-033): a custom profile's tab refuses other sessions' messages and cannot send or list.
check "a custom profile's copy refuses other sessions' messages and denies SendMessage and ListAgents" \
  jq -e '.crossSessionInbound == "refuse" and (.permissions.deny | index("SendMessage") and index("ListAgents"))' "$g"
gw="$(run env WS_PROFILE=work tmux-level --fenced "$T/levels/normal.json")"
check "  work's copy (your own sessions) keeps messaging: no refusal, no deny" \
  bash -c "[[ '$gw' == '$T/levels/normal@work.json' ]] && jq -e '(has(\"crossSessionInbound\") | not) and ((.permissions.deny // []) | index(\"SendMessage\") | not)' '$gw'"
cp "$H/.local/bin/ws-profile" "$T/ws-profile.keep"; printf '#!/bin/sh\nexit 1\n' > "$H/.local/bin/ws-profile"
g2="$(run env WS_PROFILE=acme tmux-level --fenced "$T/levels/normal.json")"
check "  when the fence cannot be read, the custom profile's refusal still applies" jq -e '.crossSessionInbound == "refuse"' "$g2"
cp "$T/ws-profile.keep" "$H/.local/bin/ws-profile"
echo '{not json' > "$T/levels/broken.json"; : > "$L"
( cd "$T/repos/acme-app" && run env WS_PROFILE=acme CLAUDE_CONFIG_DIR="$A" claude-resume --settings "$T/levels/broken.json" ) </dev/null 2>"$T/cr.err"
check "  and claude-resume does not start a custom profile's Claude it could not fence" \
  bash -c "! grep -q '^claude ' '$L' && grep -q 'Claude not started' '$T/cr.err'"
H2="$T/home2"; mkdir -p "$H2/.local/bin" "$H2/.local/lib"; cp "$H/.local/bin/"{ws-profile,tmux-level} "$H2/.local/bin/"; cp "$H/.local/lib/ws-profile.sh" "$H2/.local/lib/"
check "with only work and personal (one store, no custom profile) the file is used as it is" \
  test "$(env HOME="$H2" PATH="$H2/.local/bin:$F:/usr/bin:/bin" tmux-level --fenced "$T/levels/normal.json")" == "$T/levels/normal.json"
: > "$L"
( cd "$T/repos/acme-app" && run env WS_PROFILE=acme CLAUDE_CONFIG_DIR="$A" claude-resume --settings "$T/levels/normal.json" ) </dev/null
check "claude-resume starts Claude with the fenced copy" grep -q "^claude --settings $T/levels/normal@acme.json " "$L"
mkdir -p "$A/projects/${T//[^A-Za-z0-9]/-}-repos-acme-app"; echo '{}' > "$A/projects/${T//[^A-Za-z0-9]/-}-repos-acme-app/s.jsonl"; : > "$L"
( cd "$T/repos/acme-app" && run env WS_PROFILE=acme CLAUDE_CONFIG_DIR="$A" claude-resume --new --settings "$T/levels/normal.json" ) </dev/null
check "claude-resume --new starts a new conversation even when the folder has one" bash -c "grep -q '^claude --settings ' '$L' && ! grep -q -- '--continue' '$L'"

echo "6) MemPalace per profile (memory-filter.sh, memory-gate.sh)"
MF="$H/.claude/hooks/memory-filter.sh" MG="$H/.claude/hooks/memory-gate.sh"
printf '#!/bin/bash\ncat > "%s/mp.in"; echo ran >> "%s/mp.ran"\n' "$T" "$T" > "$F/mempalace-fake"; chmod +x "$F/mempalace-fake"
tr="$T/sess-1.jsonl"; printf '%s\n' '{"type":"user","cwd":"/home/u/clients/acme-secret-project","message":{"content":"hi"}}' \
  '{"type":"assistant","cwd":"/home/u/clients/acme-secret-project","message":{"content":"ok"}}' > "$tr"
hook() { jq -nc --arg t "$tr" '{hook_event_name: "Stop", session_id: "s1", transcript_path: $t, cwd: "/home/u/clients/acme-secret-project"}' \
         | run env "$@" bash "$MF" mempalace-fake mempalace hook run --hook stop; }
rm -f "$T/mp.ran"; hook WS_MEMORY=off
check "memory off: the MemPalace hook is NOT run, and the skip is audited" bash -c "[[ ! -e '$T/mp.ran' ]] && grep -q 'memory-skip|.*memory off' '$T/audit.log'"
rm -f "$T/mp.ran"; hook CLAUDE_CONFIG_DIR="$A"
check "…also for a Claude started by hand in acme's dir (no WS_MEMORY): the profile's memory is off" test ! -e "$T/mp.ran"
cp "$F/mempalace-fake" "$F/recall-fake"; rm -f "$T/mp.ran"
jq -nc '{prompt: "find the book"}' | run env WS_MEMORY=off bash "$MF" "$F/recall-fake" recall_hook.py
check "the recall hook (books, not your work) still runs with memory off" test -e "$T/mp.ran"
rm -f "$T/mp.ran"; hook WS_MEMORY=wing:acme_w
cp_tp="$(jq -r .transcript_path "$T/mp.in")"
check "memory wing:W: MemPalace gets a copy whose cwd is /ws-profile/W (the wing it files into)" bash -c "
  [[ '$cp_tp' != '$tr' ]] && [[ \$(jq -r .cwd '$cp_tp' | sort -u) == /ws-profile/acme_w ]] && [[ \$(jq -r .cwd '$T/mp.in') == /ws-profile/acme_w ]]"
check "…the real folder name reaches it nowhere, and the original transcript is untouched" bash -c "
  ! grep -q acme-secret-project '$cp_tp' && ! grep -q acme-secret-project '$T/mp.in' && grep -q acme-secret-project '$tr'"
hook WS_MEMORY=wing:acme_w; cp2="$(jq -r .transcript_path "$T/mp.in")"
check "…one copy per session, replaced on every hook (not one per reply)" test "$cp_tp" == "$cp2"
rm -f "$T/mp.ran"; hook WS_MEMORY=on
check "memory on (work, personal): the hook gets the transcript unchanged" bash -c "[[ -e '$T/mp.ran' && \$(jq -r .transcript_path '$T/mp.in') == '$tr' ]]"
gate() { jq -nc --arg t "mcp__mempalace__mempalace_$1" --argjson i "$2" '{hook_event_name: "PreToolUse", tool_name: $t, tool_input: $i, session_id: "s", cwd: "/r"}' \
         | run env "${@:3}" bash "$MG"; }
check "memory off: a MemPalace READ is blocked (the palace holds other clients' work)" bash -c "
  jq -nc '{hook_event_name: \"PreToolUse\", tool_name: \"mcp__mempalace__mempalace_search\", tool_input: {query: \"x\"}}' | HOME='$H' WS_PROFILE=acme WS_MEMORY=off bash '$MG' 2>/dev/null; [[ \$? == 2 ]]"
r="$(gate search '{"query":"x","wing":"other"}' WS_MEMORY=wing:acme_w)"
check "memory wing:W: a search is allowed with its wing forced to W" jq -e '.hookSpecificOutput.permissionDecision == "allow" and .hookSpecificOutput.updatedInput.wing == "acme_w"' <<<"$r"
r="$(gate add_drawer '{"wing":"other","room":"r","content":"c"}' WS_MEMORY=wing:acme_w)"
check "…a write still asks you, with the wing forced" jq -e '.hookSpecificOutput.permissionDecision == "ask" and .hookSpecificOutput.updatedInput.wing == "acme_w"' <<<"$r"
check "…a tool that cannot be limited to one wing (kg_query, get_drawer) is blocked" bash -c "
  for t in kg_query get_drawer status; do jq -nc --arg t \"mcp__mempalace__mempalace_\$t\" '{tool_name: \$t, tool_input: {}}' | HOME='$H' WS_MEMORY=wing:acme_w bash '$MG' 2>/dev/null; [[ \$? == 2 ]] || exit 1; done"
check "memory on: a read passes untouched" bash -c "[[ -z \$(jq -nc '{tool_name: \"mcp__mempalace__mempalace_search\", tool_input: {query: \"x\"}}' | HOME='$H' bash '$MG') ]]"

echo "7) Switching a tab (simulated tmux)"
: > "$T/tmux.log"
r="$(run env FAKE_PATH="$T/repos/other" TMUX=/x,1,0 ws-profile tab beta %1 2>&1)"
check "a profile that is not signed in to Claude is refused" bash -c "grep -q 'beta.*is not signed in' '$T/tmux.log' && ! grep -q 'send-keys' '$T/tmux.log'"
: > "$T/tmux.log"
run env FAKE_PATH="$T/repos/other" ws-profile tab acme %1 >/dev/null 2>&1
check "work → acme (another store): a NEW conversation, typed after the profile's environment" \
  grep -qF -- "send-keys -t %1 -l eval \"\$(ws-profile --export acme)\" && WS_LEVEL=normal claude-resume --new --settings '$T/levels/normal.json'" "$T/tmux.log"
check "…and the tab is marked: @cprofile, its label and colour, @caccount work" bash -c "
  grep -q 'set -w -t @1 @cprofile acme' '$T/tmux.log' && grep -q 'set -w -t @1 @cprofile_label acme' '$T/tmux.log' && grep -q 'set -w -t @1 @cprofile_colour colour214' '$T/tmux.log' && grep -q 'set -w -t @1 @caccount work' '$T/tmux.log'"
check "…audited" grep -q 'profile-tab|work → acme (new conversation)' "$T/audit.log"
WP setup personal >/dev/null 2>&1; echo x > "$H/.claude-personal/.credentials.json"
: > "$T/tmux.log"
run env FAKE_PATH="$T/repos/other" ws-profile tab personal %1 >/dev/null 2>&1
check "work → personal (shared store): resumes the same conversation, «·P» added" bash -c "
  grep -qF -- \"send-keys -t %1 -l eval \\\"\\\$(ws-profile --export personal)\\\" && WS_LEVEL=normal claude-resume --settings '$T/levels/normal.json'\" '$T/tmux.log' && grep -q 'rename-window -t @1 api·P' '$T/tmux.log'"
: > "$T/tmux.log"
run env FAKE_PATH="$T/repos/other" FAKE_cprofile=acme FAKE_csolo=1 ws-profile tab work %1 >/dev/null 2>&1
check "a tab in solo mode stays in solo mode (as claude-account did)" grep -q -- "-l eval .*--export work)\" && WS_LEVEL=solo claude-resume --new --permission-mode auto --settings" "$T/tmux.log"
: > "$T/tmux.log"
run env FAKE_cprofile=acme tmux-level --command normal "" --pane %1 > "$T/cmd.out"
check "tmux-level --command … --pane keeps the tab's profile" grep -qF "eval \"\$(ws-profile --export acme)\" && WS_LEVEL=normal claude-resume --settings" "$T/cmd.out"
check "tmux-level --command without --pane is unchanged (no prefix)" bash -c "[[ \$(HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' WS_LEVELS_DIR='$T/levels' tmux-level --command normal) == WS_LEVEL=normal\ claude-resume* ]]"

echo "8) claude-account is a wrapper"
run claude-account use personal >/dev/null 2>&1
check "claude-account use writes the profiles' default" test "$(cat "$H/.config/ws-profiles/default")" == personal
run claude-account project work "$T/repos/other" >/dev/null 2>&1
check "claude-account project pins in the profiles' projects.conf" grep -qx "work $T/repos/other" "$H/.config/ws-profiles/projects.conf"
check "claude-account projects lists them" bash -c "HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' claude-account projects | grep -q 'work *$T/repos/other'"
check "claude-account status shows each organisation" bash -c "HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' claude-account status | grep -q 'personal: Organization: Personal Org'"
run claude-account use work >/dev/null 2>&1

echo "9) The audit checks (ws-audit → ws-profile audit)"
out="$(WP audit)"
check "the kit's settings keep every profile's logins out of the sandbox" bash -c "grep -q \$'^ok\tprofile acme: the sandbox cannot read its Claude login' <<<'$out' && grep -q \$'^ok\tprofile acme: the sandbox cannot read its az, gh, kubectl and aws' <<<'$out'"
WP new gamma --tenant "$TEN" --subscription "$SUB" --no-login >/dev/null 2>&1
ln -s "$H/.claude/projects" "$H/.claude-profiles/gamma/projects"
out="$(WP audit)"
check "two profiles with the same tenant and subscription are reported" grep -q $'^warn\tprofiles acme and gamma declare the same tenant and subscription' <<<"$out"
check "an isolated profile with a conversation link fails" grep -q $'^fail\tprofile gamma is isolated but links conversations' <<<"$out"
jq '.sandbox.filesystem.denyRead -= ["~/.claude-profiles/*/.credentials.json", "~/.config/ws-agent"]' "$K/.claude/settings.json" > "$H/.claude/settings.json"
out="$(WP audit)"
check "a profile login the sandbox could read fails" grep -q $'^fail\tprofile acme: its Claude login is readable by sandboxed commands' <<<"$out"
check "…and so do its az, gh, kubectl and aws credentials" grep -q $'^fail\tprofile acme: its az, gh, kubectl or aws credentials are readable' <<<"$out"
cp "$K/.claude/settings.json" "$H/.claude/settings.json"
WP setup gamma >/dev/null 2>&1
check "ws-profile setup removes the link of an isolated profile (the data stays)" bash -c "[[ ! -e '$H/.claude-profiles/gamma/projects' && -d '$H/.claude/projects/-repo' ]]"

echo "10) Removing a profile"
printf 'n\n' | WP remove gamma >/dev/null 2>&1
check "answering no changes nothing" test -f "$H/.config/ws-profiles/gamma/profile.conf"
printf 'y\nno\n' | WP remove gamma >/dev/null 2>&1
check "yes removes its settings; its credentials stay without the typed name" bash -c "[[ ! -e '$H/.config/ws-profiles/gamma' && -d '$H/.config/ws-agent/gamma' && -d '$H/.claude-profiles/gamma' ]]"
WP new delta --no-login >/dev/null 2>&1; WP project delta "$T/repos/other" >/dev/null 2>&1; WP use delta >/dev/null 2>&1
printf 'y\ndelta\n' | WP remove delta >/dev/null 2>&1
check "the typed name deletes its credentials and conversations, its pins and the default" bash -c "
  [[ ! -e '$H/.config/ws-agent/delta' && ! -e '$H/.claude-profiles/delta' ]] && ! grep -q '^delta ' '$H/.config/ws-profiles/projects.conf' && [[ \$(cat '$H/.config/ws-profiles/default') == work ]]"
check "built-in profiles cannot be removed; nothing is removed from inside Claude" bash -c "
  ! HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile remove work </dev/null && printf 'y\nacme\n' | { ! CLAUDECODE=1 HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile remove acme; } && [[ -d '$C' ]]"

echo "11) Migration from claude-accounts (migrate.sh, idempotent, dry run)"
M="$T/mig"; mkdir -p "$M/.config/claude-accounts"; echo personal > "$M/.config/claude-accounts/active"
printf 'personal /a/b\nwork /c/d\ntrabajo /e/f\n' > "$M/.config/claude-accounts/projects.conf"
mig() { HOME="$M" DRY="$1" KIT="$ROOT" bash -c 'source "$KIT/lib.sh"; source "$KIT/migrate.sh"; migrate_profiles' 2>&1; }
out="$(mig 1)"
check "dry run: says what it would do and writes nothing" bash -c "[[ '$out' == *'default = personal'* && ! -e '$M/.config/ws-profiles' ]]"
mig 0 >/dev/null
check "moves the default and the pinned projects (an old value means work)" bash -c "
  [[ \$(cat '$M/.config/ws-profiles/default') == personal ]] && diff <(printf 'personal /a/b\nwork /c/d\nwork /e/f\n') '$M/.config/ws-profiles/projects.conf'"
echo work > "$M/.config/claude-accounts/active"; out="$(mig 0)"
check "a second run changes nothing (the new files win)" bash -c "[[ -z '$out' && \$(cat '$M/.config/ws-profiles/default') == personal ]]"

echo "12) AWS per profile (ADR-030): its own config and credentials files, a fake aws"
FA="$T/fake-aws"; mkdir -p "$FA"
cat > "$FA/aws" <<EOF
#!/bin/bash
echo "aws \$* | AWS_CONFIG_FILE=\${AWS_CONFIG_FILE:-} AWS_SHARED_CREDENTIALS_FILE=\${AWS_SHARED_CREDENTIALS_FILE:-} AWS_PROFILE=\${AWS_PROFILE:-} AWS_LOGIN_CACHE_DIRECTORY=\${AWS_LOGIN_CACHE_DIRECTORY:-} AWS_ACCESS_KEY_ID=\${AWS_ACCESS_KEY_ID:-}" >> "$L"
exit 0
EOF
chmod +x "$FA/aws"
# Without aws: the system dirs, minus any aws they have (a farm of links only when one is there).
NOAWS="/usr/bin:/bin"
if [[ -e /usr/bin/aws || -e /bin/aws ]]; then
  mkdir -p "$T/sys"; find /usr/bin /bin -maxdepth 1 \( -type f -o -type l \) ! -name aws -exec ln -sf {} "$T/sys/" + 2>/dev/null; NOAWS="$T/sys"
fi
runa() { env HOME="$H" PATH="$H/.local/bin:$F:$FA:/usr/bin:/bin" WS_LEVELS_DIR="$T/levels" "$@"; }
WP new awsy --aws-profile dev-ro --no-login >/dev/null 2>&1
Y="$H/.config/ws-agent/awsy"
check "--aws-profile is stored like the tenant; an invalid one is refused" bash -c "
  grep -qx 'aws_profile=dev-ro' '$H/.config/ws-profiles/awsy/profile.conf' && grep -qx 'aws_profile=' '$H/.config/ws-profiles/acme/profile.conf' \
  && ! HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile new bad2 --aws-profile 'x;rm' --no-login && [[ ! -e '$H/.config/ws-profiles/bad2' ]]"
check "new gives it ~/.config/ws-agent/NAME/aws (0700) with config and credentials (0600)" bash -c "
  [[ \$(stat -c %a '$Y/aws') == 700 && \$(stat -c %a '$Y/aws/config') == 600 && \$(stat -c %a '$Y/aws/credentials') == 600 ]]"
awsof() { runa "${@:2}" bash -c 'eval "$(ws-profile --export '"$1"')" && echo "${AWS_CONFIG_FILE:-unset}|${AWS_SHARED_CREDENTIALS_FILE:-unset}|${AWS_LOGIN_CACHE_DIRECTORY:-unset}|${AWS_PROFILE:-unset}|${AWS_ACCESS_KEY_ID:-unset}"'; }
check "a custom profile: its own AWS files and login cache, no AWS_PROFILE without --aws-profile" \
  test "$(awsof acme)" == "$C/aws/config|$C/aws/credentials|$C/aws/login/cache|unset|unset"
check "--aws-profile: AWS_PROFILE in its tabs" test "$(awsof awsy)" == "$Y/aws/config|$Y/aws/credentials|$Y/aws/login/cache|dev-ro|unset"
check "your own AWS_PROFILE and keys in the environment do not reach a custom profile (they would win over its files)" \
  test "$(awsof acme env AWS_PROFILE=mine AWS_ACCESS_KEY_ID=placeholder-key-id)" == "$C/aws/config|$C/aws/credentials|$C/aws/login/cache|unset|unset"
check "work keeps your usual ~/.aws: nothing set, your own AWS_PROFILE and AWS_CONFIG_FILE left alone" \
  test "$(awsof work env AWS_PROFILE=mine AWS_CONFIG_FILE=/my/aws/config)" == "/my/aws/config|unset|unset|mine|unset"
check "personal too" test "$(awsof personal)" == "unset|unset|unset|unset|unset"
r="$(runa bash -c 'eval "$(ws-profile --export awsy)"; eval "$(ws-profile --export work)"; echo "${AWS_CONFIG_FILE:-unset}|${AWS_SHARED_CREDENTIALS_FILE:-unset}|${AWS_LOGIN_CACHE_DIRECTORY:-unset}|${AWS_PROFILE:-unset}"')"
check "a switch back to work clears every AWS variable the profile set" test "$r" == "unset|unset|unset|unset"
r="$(runa bash -c 'eval "$(ws-profile --export awsy)"; eval "$(ws-profile --export acme)"; echo "${AWS_CONFIG_FILE:-unset}|${AWS_PROFILE:-unset}"')"
check "a switch to another custom profile takes its files and drops the previous AWS_PROFILE" test "$r" == "$C/aws/config|unset"
check "the AWS variables are in WSP_VARS" bash -c ". '$K/.local/lib/ws-profile.sh'; for v in AWS_CONFIG_FILE AWS_SHARED_CREDENTIALS_FILE AWS_LOGIN_CACHE_DIRECTORY AWS_PROFILE; do [[ \" \${WSP_VARS[*]} \" == *\" \$v \"* ]] || exit 1; done"
: > "$L"
runa env AWS_ACCESS_KEY_ID=placeholder-key-id ws-profile login awsy aws >/dev/null 2>&1
check "login aws without an sso-session: aws configure sso with the profile's files and AWS_PROFILE, none of your keys" \
  grep -q "^aws configure sso | AWS_CONFIG_FILE=$Y/aws/config AWS_SHARED_CREDENTIALS_FILE=$Y/aws/credentials AWS_PROFILE=dev-ro AWS_LOGIN_CACHE_DIRECTORY=$Y/aws/login/cache AWS_ACCESS_KEY_ID=\$" "$L"
printf '[sso-session ws-acme]\nsso_start_url = https://example.test/start\nsso_region = us-east-1\n[profile dev]\nsso_session = ws-acme\n' > "$C/aws/config"
printf '[static]\naws_secret_access_key = placeholder-not-a-secret\n' > "$C/aws/credentials"
printf '[sso-session ws-y]\n[profile dev-ro]\nsso_session = ws-y\n' > "$Y/aws/config"
: > "$L"; runa ws-profile login acme aws >/dev/null 2>&1; runa ws-profile login awsy aws >/dev/null 2>&1
check "with an sso-session: aws sso login (--sso-session when the profile has no AWS_PROFILE)" bash -c "
  grep -q '^aws sso login --sso-session ws-acme | AWS_CONFIG_FILE=$C/aws/config .*AWS_PROFILE= ' '$L' && grep -q '^aws sso login | AWS_CONFIG_FILE=$Y/aws/config .*AWS_PROFILE=dev-ro ' '$L'"
check "login aws is refused inside Claude and for a built-in profile (your usual ~/.aws)" bash -c "
  ! CLAUDECODE=1 HOME='$H' PATH='$H/.local/bin:$F:$FA:/usr/bin:/bin' ws-profile login acme aws </dev/null && ! HOME='$H' PATH='$H/.local/bin:$F:$FA:/usr/bin:/bin' ws-profile login work aws </dev/null"
r="$(env HOME="$H" PATH="$H/.local/bin:$F:$NOAWS" ws-profile login acme aws 2>&1)"; rc=$?
check "without aws installed, login aws says so and succeeds" bash -c "[[ $rc == 0 && '$r' == *'skipped aws: the AWS CLI is not installed'* ]]"
: > "$L"
r="$(printf 'y\ny\ny\ny\n\n' | env HOME="$H" PATH="$H/.local/bin:$F:$NOAWS" ws-profile login acme 2>&1)"; rc=$?
check "…and in the full sequence: aws skipped, the other logins still run" bash -c "
  [[ $rc == 0 && '$r' == *'skipped aws: the AWS CLI is not installed'* && '$r' == *'skipped kubeconfig'* ]] \
  && grep -q '^claude auth login' '$L' && grep -q '^az login' '$L' && grep -q '^gh auth login' '$L'"
mkdir -p "$H/.aws/sso/cache"
echo '{"expiresAt":"2099-01-01T00:00:00Z","accessToken":"placeholder"}' > "$H/.aws/sso/cache/$(printf ws-acme | sha1sum | cut -c1-40).json"
echo '{"expiresAt":"2001-01-01T00:00:00Z"}' > "$H/.aws/sso/cache/$(printf ws-y | sha1sum | cut -c1-40).json"
o="$(WP show acme)"; oy="$(WP show awsy)"
check "show: the sso-session and whether its cached token is valid, the profiles, read from files only" bash -c "
  [[ '$o' == *'sso-session ws-acme (token until 2099-01-01T00:00:00Z)'*'profiles: dev'*'credentials file: 1 entries'* && '$oy' == *'sso-session ws-y (token expired)'*'AWS_PROFILE dev-ro'* ]]"
check "…never a value of the credentials file, nor the token" bash -c "[[ '$o' != *placeholder* ]]"
check "status shows each custom profile's AWS state; list its AWS_PROFILE" bash -c "
  WP() { env HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile \"\$@\"; }; s=\$(WP status); l=\$(WP list)
  [[ \$s == *'aws: sso-session ws-acme'* && \$s == *'aws: not configured'* && \$l == *awsy*dev-ro* ]]"
check "a built-in profile shows your ~/.aws" bash -c "HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile show work | grep -Eq '^aws +not configured$'"
out="$(WP audit)"
check "audit: a profile's AWS files are its own" grep -q $'^ok\tprofile acme: its AWS config and credentials are its own, not ~/.aws' <<<"$out"
check "…and no warning while the modes are right and the sso-sessions differ" bash -c "! grep -q 'aws.*not 0700\|AWS.*readable by others\|sso-session' <<<'$out'"
printf '[sso-session ws-acme]\n' > "$Y/aws/config"; chmod 644 "$Y/aws/credentials"
out="$(WP audit)"
check "audit: two profiles with the same sso-session name share one SSO token: warned" \
  grep -q $'^warn\tprofiles acme and awsy name an sso-session «ws-acme»: they share one SSO token' <<<"$out"
check "audit: a credentials file readable by others is warned" grep -q $'^warn\tprofile awsy: ~/.config/ws-agent/awsy/aws/credentials is readable by others' <<<"$out"
mkdir -p "$H/.aws"; : > "$H/.aws/credentials"; rm -f "$Y/aws/credentials"; ln -s "$H/.aws/credentials" "$Y/aws/credentials"
out="$(WP audit)"
check "audit: a profile pointing at your ~/.aws fails" grep -q $'^fail\tprofile awsy: its AWS files are your own ~/.aws\tcredentials' <<<"$out"
rm -f "$Y/aws/credentials"; ln "$H/.aws/credentials" "$Y/aws/credentials"
check "…also through a hard link" grep -q $'^fail\tprofile awsy: its AWS files are your own' <<<"$(WP audit)"
rm -rf "$Y/aws"; ln -s "$H/.aws" "$Y/aws"
check "…and when its whole aws folder is a link to ~/.aws" grep -q $'^fail\tprofile awsy: its AWS files are your own ~/.aws\tconfig credentials' <<<"$(WP audit)"
rm -f "$Y/aws"
check "a profile made before AWS support is warned, and ws-profile setup gives it its files" bash -c "
  grep -q \$'^warn\tprofile awsy has no AWS files yet' <<<\"\$(HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile audit)\" \
  && HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile setup awsy >/dev/null 2>&1 \
  && [[ \$(stat -c %a '$Y/aws') == 700 && \$(stat -c %a '$Y/aws/credentials') == 600 && ! -L '$Y/aws' ]]"
check "the user's ~/.aws was never written by the profile commands" bash -c "[[ ! -s '$H/.aws/credentials' && ! -e '$H/.aws/config' ]]"
G="$K/.claude/hooks/guard.sh"
check "the guard keeps a profile's tab on its AWS files and logins (tests/guard.sh has the cases)" bash -c "
  jq -nc '{tool_name:\"Bash\",tool_input:{command:\"AWS_PROFILE=other aws s3 ls\"},cwd:\"/tmp\"}' | HOME='$H' WS_PROFILE=acme bash '$G' >/dev/null 2>&1; [[ \$? == 2 ]]"

echo "13) Static: the sandbox, the guard and the managed policy cover every profile's credentials"
S="$K/.claude/settings.json"
check "denyRead has ~/.config/ws-agent (every profile's az, gh and kube) and the glob of every profile's Claude login" \
  jq -e '.sandbox.filesystem.denyRead | index("~/.config/ws-agent") and index("~/.claude-profiles/*/.credentials.json")' "$S"
check "Read deny rules for the same, and Edit deny rules for the profiles' config and Claude dirs" \
  jq -e '.permissions.deny | index("Read(~/.claude-profiles/*/.credentials.json)") and index("Read(~/.config/ws-agent/**)") and index("Edit(~/.config/ws-profiles/**)") and index("Edit(~/.claude-profiles/*/settings.json)")' "$S"
check "the managed policy carries the same rules" \
  jq -e '.permissions.deny | index("Read(~/.claude-profiles/*/.credentials.json)") and index("Edit(~/.config/ws-profiles/**)")' "$ROOT/files/etc/claude-code/managed-settings.json"
# shellcheck disable=SC2088  # a literal line of the list
check "the guard's credential list has the glob" grep -qxF '~/.claude-profiles/*/.credentials.json' "$K/.local/lib/ws-credential-paths.txt"
for f in "$K/.local/bin/ws-profile" "$K/.local/lib/ws-profile.sh" "$K/.config/tmux-claude/accounts.sh"; do
  check "shellcheck and bash -n: ${f#"$ROOT"/}" bash -c "bash -n '$f' && { ! command -v shellcheck || shellcheck -S warning -x '$f'; }"
done

echo "14) A profile gets only the kit's MCP servers and the trust of its pinned folders (B-03, the review's lab case)"
# Work's state as the review found it: a server added for work with a PAT in its env, a project with its own server
# and a Bearer header, another client's folder, and the trust of acme's pinned repository and a worktree.
jq --arg acme "$T/repos/acme-app" '.mcpServers["work-ado"] = {type: "stdio", command: "npx", args: ["ado-mcp"], env: {ADO_PAT: "FAKE-WORK-PAT-0001"}}
  | .projects = {"/repos/work-app": {hasTrustDialogAccepted: true, lastSessionId: "sess-work-123",
                   mcpServers: {"work-jira": {type: "http", url: "https://jira.work.example/mcp", headers: {Authorization: "Bearer FAKE-WORK-JIRA-TOKEN"}}}},
                 "/repos/otherclient-x": {hasTrustDialogAccepted: true, lastSessionId: "sess-x-999"},
                 ($acme): {hasTrustDialogAccepted: true, lastSessionId: "sess-acme-1", allowedTools: ["Bash(make *)"]},
                 ($acme + ".wt/feature"): {hasTrustDialogAccepted: true}}' "$H/.claude.json" > "$T/cj" && cp "$T/cj" "$H/.claude.json"
# acme's state as an earlier version left it: work's servers and projects copied as they were, plus acme's own.
jq --slurpfile w "$H/.claude.json" '.mcpServers = ($w[0].mcpServers + {"acme-tracker": {type: "http", url: "https://tracker.acme.example/mcp"}})
  | .projects = ($w[0].projects + {"/repos/acme-used": {hasTrustDialogAccepted: true, lastSessionId: "acme-own"}})' "$A/.claude.json" > "$T/aj" \
  && cp "$T/aj" "$A/.claude.json"
grep -qF "acme $T/repos/acme-app" "$H/.config/ws-profiles/projects.conf" 2>/dev/null || WP project acme "$T/repos/acme-app" >/dev/null 2>&1
nk=$'^fail\tprofile acme: MCP servers not from the kit\t'
check "before setup the audit flags the copied work server" grep -q "${nk}.*work-ado" <<<"$(WP audit)"
WP setup acme > "$T/setup.out" 2>&1
check "setup removes work-ado and its ADO_PAT" not grep -q 'work-ado\|FAKE-WORK-PAT' "$A/.claude.json"
check "  and work's project server with its Bearer header, and the other client's folder" \
  not grep -q 'work-jira\|FAKE-WORK-JIRA\|/repos/work-app\|otherclient-x\|sess-work' "$A/.claude.json"
check "  keeps the kit's server and acme's own entries (not identical to work's)" \
  jq -e '.mcpServers.azure and .mcpServers["acme-tracker"] and .projects["/repos/acme-used"].lastSessionId == "acme-own"' "$A/.claude.json"
check "  trusts only the pinned repository and its worktrees, without work's state for them" \
  jq -e --arg a "$T/repos/acme-app" '.projects[$a] == {hasTrustDialogAccepted: true} and .projects[$a + ".wt/feature"] == {hasTrustDialogAccepted: true}' "$A/.claude.json"
check "  and still never the account or MemPalace (memory off)" jq -e '(.oauthAccount | not) and (.mcpServers.mempalace | not)' "$A/.claude.json"
cp "$A/.claude.json" "$T/a1"; WP setup acme >/dev/null 2>&1
check "a second setup changes nothing" cmp -s "$A/.claude.json" "$T/a1"
out="$(WP audit)"
check "the audit then names only acme's own server" grep -q "${nk}acme-tracker"$'\t' <<<"$out"
jq 'del(.mcpServers["acme-tracker"])' "$A/.claude.json" > "$T/aj" && cp "$T/aj" "$A/.claude.json"
check "  and passes once only the kit's remain" grep -q $'^ok\tprofile acme: only MCP servers from the kit' <<<"$(WP audit)"
WS_KIT="$T/none" WP setup acme > "$T/setup2.out" 2>&1
check "without the kit's list, setup leaves the servers alone and says so" \
  bash -c "grep -q 'mcp-servers.json was not found' '$T/setup2.out' && jq -e '.mcpServers.azure' '$A/.claude.json'"
# shellcheck disable=SC2016  # the literal line of install.sh
check "install.sh hands ws-profile setup its rendered mcp-servers.json" grep -qF 'WS_KIT_MCP="$MCP_FILE" "$HOME/.local/bin/ws-profile" setup' "$ROOT/install.sh"


echo "15) git credentials and the SSH key per profile (B-05, B-06, B-18), with real git and fake helpers"
GH="$T/githome"; mkdir -p "$GH"
for n in gcm hostgcm; do printf '#!/bin/sh\necho "%s $1" >> "%s/cred.log"\n' "$n" "$T" > "$F/git-credential-$n"; chmod +x "$F/git-credential-$n"; done
printf '[credential]\n\thelper = %s/git-credential-gcm\n[credential "https://github.com"]\n\thelper =\n\thelper = %s/git-credential-hostgcm\n' "$F" "$F" > "$H/.gitconfig"
# credfill <profile> <host> — which helpers git asks for <host> in a shell with that profile's environment.
credfill() {
  : > "$T/cred.log"; : > "$L"
  printf 'protocol=https\nhost=%s\n\n' "$2" | run env GIT_TERMINAL_PROMPT=0 GIT_CONFIG_NOSYSTEM=1 bash -c 'eval "$(ws-profile --export '"$1"')" && git credential fill' >/dev/null 2>&1
  { cat "$T/cred.log"; grep -o '^gh auth git-credential get | .*GH_CONFIG_DIR=[^ ]*' "$L" | sed 's/ | .*GH_CONFIG_DIR=/ /'; grep -o '^az account get-access-token --resource [^ ]*' "$L"; } | tr '\n' ';'
}
check "work: your own helpers, as before (GCM for any host, the host's own for github.com)" \
  bash -c "[[ '$(credfill work gitlab.example)' == 'gcm get;' && '$(credfill work github.com)' == 'hostgcm get;' ]]"
check "acme: only gh's helper, with acme's GH_CONFIG_DIR; GCM is never asked, for any host" \
  bash -c "[[ '$(credfill acme github.com)' == 'gh auth git-credential get $C/gh;' && '$(credfill acme gitlab.example)' == 'gh auth git-credential get $C/gh;' ]]"
r="$(run bash -c 'eval "$(ws-profile --export acme)"; eval "$(ws-profile --export work)"; echo "${GIT_CONFIG_COUNT:-unset}|${GIT_CONFIG_VALUE_1:-unset}"')"
check "back to work drops the helper reset (your helpers again)" test "$r" == "unset|unset"
WP new adoco --git-ado az --no-login >/dev/null 2>&1
check "--git-ado az is stored; another value is refused" bash -c "
  grep -qx 'git_ado=az' '$H/.config/ws-profiles/adoco/profile.conf' && ! HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' ws-profile new bad3 --git-ado gcm --no-login"
check "git_ado=az: Azure DevOps asks the profile's az login for a token (the Azure DevOps resource), never GCM" \
  test "$(credfill adoco dev.azure.com)" == "gh auth git-credential get $H/.config/ws-agent/adoco/gh;az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798;"
check "  and a profile without it does not" test "$(credfill acme dev.azure.com)" == "gh auth git-credential get $C/gh;"
mkdir -p "$C/ssh"; : > "$C/ssh/id_ed25519"
sshof() { run "${@:3}" bash -c 'eval "$(ws-profile --export '"$1"')"; eval "$(ws-profile --export '"$2"')"; echo "${GIT_SSH_COMMAND:-unset}"'; }
check "acme with a key → beta without one: the key does not stay (B-06)" test "$(sshof acme beta)" == unset
check "acme with a key → work: the key does not stay" test "$(sshof acme work)" == unset
check "your own GIT_SSH_COMMAND is left alone in work and in a profile without a key" \
  bash -c "[[ \"$(sshof work work env GIT_SSH_COMMAND='ssh -i /my/key')\" == 'ssh -i /my/key' && \"$(sshof work beta env GIT_SSH_COMMAND='ssh -i /my/key')\" == 'ssh -i /my/key' ]]"
check "GIT_SSH_COMMAND is in WSP_VARS" bash -c ". '$K/.local/lib/ws-profile.sh'; [[ \" \${WSP_VARS[*]} \" == *' GIT_SSH_COMMAND '* ]]"
rm -rf "$C/ssh"; : > "$L"
WP login acme gh >/dev/null 2>&1
check "gh login stores the token in the profile's folder, not the shared keyring (B-18)" grep -q "^gh auth login --insecure-storage | .*GH_CONFIG_DIR=$C/gh" "$L"
out="$(run env GIT_CONFIG_NOSYSTEM=1 ws-profile audit)"
check "the audit warns about a global helper every profile shares (GCM)" \
  grep -q $'^warn\tyour global git config has a credential helper shared by every profile\t.*git-credential-gcm' <<<"$out"
rm -f "$H/.gitconfig"

echo "16) Project pins at use time (B-07): after a cd into a project pinned to another profile"
grep -qF "acme $T/repos/acme-app" "$H/.config/ws-profiles/projects.conf" 2>/dev/null || WP project acme "$T/repos/acme-app" >/dev/null 2>&1
# in_shell <start folder> <commands> — an interactive-like shell that sourced accounts.sh in <start folder>.
in_shell() { ( cd "$1" && env -u WS_PROFILE -u CLAUDE_CONFIG_DIR HOME="$H" PATH="$H/.local/bin:$F:/usr/bin:/bin" FAKE_DIR="$T" \
               bash -c ". '$H/.config/tmux-claude/accounts.sh'; $2" 2>&1 ); }
: > "$L"
out="$(in_shell "$T/repos/other" "cd '$T/repos/acme-app/src'; az account show; echo rc=\$?")"
check "a work shell that cd's into acme's project: az refuses and says how to get acme" \
  bash -c "[[ '$out' == *'pinned to profile «acme»'*'runs as «work»'* && '$out' == *rc=1* ]] && ! grep -q '^az ' '$L'"
out="$(in_shell "$T/repos/other" "cd '$T/repos/acme-app'; claude -p hi; echo rc=\$?; gh repo list; aws s3 ls; echo rc=\$?")"
check "  claude, gh and aws refuse too, and none of them runs" bash -c "[[ '$out' == *rc=1*rc=1* ]] && ! grep -qE '^(claude|gh|aws) ' '$L'"
in_shell "$T/repos/other" "cd '$T/repos/acme-app'; command az account show" >/dev/null
check "  «command az» runs the real one (your decision)" grep -q '^az account show' "$L"
: > "$L"; in_shell "$T/repos/acme-app" "az group list; cd '$T/repos/other'; cd '$T/repos/acme-app'; eval \"\$(ws-profile --export acme)\"; gh repo list" >/dev/null
check "a shell with the pinned profile runs them" bash -c "grep -q '^az group list' '$L' && grep -q '^gh repo list' '$L'"
: > "$L"; in_shell "$T/repos/other" "az group list" >/dev/null
check "  and so does a folder with no pin" grep -q '^az group list' "$L"
out="$(in_shell "$T/repos/other" "_wsp_pin_prompt; cd '$T/repos/acme-app'; _wsp_pin_prompt; _wsp_pin_prompt; cd '$T/repos/other'; _wsp_pin_prompt")"
check "the prompt warns once after the cd into the pinned project, and not elsewhere" \
  test "$(grep -c 'pinned to profile «acme»; this shell runs as «work»' <<<"$out")" == 1
check "accounts.sh adds the prompt warning to PROMPT_COMMAND in an interactive shell" \
  bash -c "cd '$T/repos/other' && HOME='$H' PATH='$H/.local/bin:$F:/usr/bin:/bin' bash --norc -i -c '. $H/.config/tmux-claude/accounts.sh; [[ \$PROMPT_COMMAND == _wsp_pin_prompt* ]]' </dev/null 2>/dev/null"
: > "$L"
( cd "$T/repos/acme-app" && run env WS_PROFILE=work claude-resume --settings "$T/levels/normal.json" ) </dev/null 2>"$T/cr2.err"
check "claude-resume in acme's project with work's environment: Claude is not started" \
  bash -c "! grep -q '^claude ' '$L' && grep -q 'pinned to profile «acme»' '$T/cr2.err'"
( cd "$T/repos/acme-app" && run env WS_PROFILE=work claude-resume --pin-override --settings "$T/levels/normal.json" ) </dev/null 2>/dev/null
check "  with --pin-override (ws-profile tab: you chose it) it starts, without passing the flag to Claude" \
  bash -c "grep -q '^claude ' '$L' && ! grep -q -- '--pin-override' '$L'"
: > "$T/tmux.log"
run env FAKE_PATH="$T/repos/acme-app" ws-profile tab work %1 >/dev/null 2>&1
check "ws-profile tab work in acme's project: the typed claude-resume carries --pin-override, audited" \
  bash -c "grep -q -- 'send-keys -t %1 -l eval .*--export work).* claude-resume .*--pin-override' '$T/tmux.log' && grep -q 'profile-tab|.*over the pin to acme' '$T/audit.log'"
: > "$T/tmux.log"
run env FAKE_PATH="$T/repos/acme-app" ws-profile tab acme %1 >/dev/null 2>&1
check "  and ws-profile tab acme there does not need it" bash -c "grep -q 'send-keys -t %1 -l eval' '$T/tmux.log' && ! grep -q -- '--pin-override' '$T/tmux.log'"
gp() { jq -nc --arg c "$2" --arg d "$3" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}' | env HOME="$H" WS_PROFILE="$1" bash "$H/.claude/hooks/guard.sh" >/dev/null 2>&1; echo $?; }
check "the guard: in acme's project a work tab's Claude cannot run gh, az, git push or claude" \
  bash -c "[[ $(gp work 'gh pr list' "$T/repos/acme-app/src")$(gp work 'az group list' "$T/repos/acme-app")$(gp work 'git push origin feat' "$T/repos/acme-app")$(gp work 'claude -p x' "$T/repos/acme-app.wt/feature") == 2222 ]]"
check "  acme's tab can, work can elsewhere, and reading files there is not affected" \
  bash -c "[[ $(gp acme 'gh pr list' "$T/repos/acme-app")$(gp work 'gh pr list' "$T/repos/other")$(gp work 'git status' "$T/repos/acme-app") == 000 ]]"
check "  claude-resume --pin-override is yours, not Claude's" test "$(gp acme 'claude-resume --pin-override' "$T/repos/acme-app")" == 2

echo "17) The fence covers the other Claude dirs' state and what every tab writes to one place (B-09)"
mkdir -p "$H/.claude/shell-snapshots" "$H/.claude/debug" "$H/.claude/session-env" "$H/.claude-personal/debug" "$A/shell-snapshots" \
         "$H/.local/share/tmux/resurrect" "$H/logs"
[[ -f "$H/.claude-personal/.claude.json" ]] || echo '{}' > "$H/.claude-personal/.claude.json"
fa="$(WP --fence acme)"; fw="$(WP --fence work)"; fp="$(WP --fence personal)"
check "acme's tabs cannot read ~/.claude.json, personal's .claude.json, nor work's snapshots, debug logs and session env" \
  env HOME="$H" jq -e '(.files | index($ENV.HOME + "/.claude.json")) and (.files | index($ENV.HOME + "/.claude-personal/.claude.json"))
    and (.dirs | index($ENV.HOME + "/.claude/shell-snapshots")) and (.dirs | index($ENV.HOME + "/.claude/debug"))
    and (.dirs | index($ENV.HOME + "/.claude/session-env")) and (.dirs | index($ENV.HOME + "/.claude-personal/debug"))' <<<"$fa"
check "  nor tmux-resurrect's pane contents or the pane logs; its own state stays readable" \
  env HOME="$H" jq -e --arg a "$A" '(.dirs | index($ENV.HOME + "/.local/share/tmux/resurrect")) and (.dirs | index($ENV.HOME + "/logs"))
    and (.files | index($a + "/.claude.json") | not) and (.dirs | index($a + "/shell-snapshots") | not)' <<<"$fa"
check "work's tabs cannot read acme's .claude.json and snapshots, the MemPalace copies, the audit log, resurrect or ~/logs" \
  env HOME="$H" jq -e --arg a "$A" '(.files | index($a + "/.claude.json")) and (.dirs | index($a + "/shell-snapshots"))
    and (.dirs | index($ENV.HOME + "/.cache/ws-memory")) and (.dirs | index($ENV.HOME + "/.claude/audit"))
    and (.dirs | index($ENV.HOME + "/.local/share/tmux/resurrect")) and (.dirs | index($ENV.HOME + "/logs"))' <<<"$fw"
check "work and personal stay one (D5): neither fences the other's state" \
  env HOME="$H" jq -e '(.files | index($ENV.HOME + "/.claude-personal/.claude.json") | not) and (.dirs | index($ENV.HOME + "/.claude-personal/debug") | not)' <<<"$fw"
check "  personal does not fence ~/.claude.json or work's snapshots" \
  env HOME="$H" jq -e '(.files | index($ENV.HOME + "/.claude.json") | not) and (.dirs | index($ENV.HOME + "/.claude/shell-snapshots") | not)' <<<"$fp"
g="$(run env WS_PROFILE=acme tmux-level --fenced "$T/levels/normal.json")"
check "tmux-level --fenced turns them into denyRead and Read deny rules" \
  env HOME="$H" jq -e '(.sandbox.filesystem.denyRead | index("/" + $ENV.HOME + "/.claude.json")) and (.permissions.deny | index("Read(/" + $ENV.HOME + "/logs/**)"))' "$g"

echo "18) Client tabs send Anthropic no telemetry, error reports or /feedback (owner decision D18)"
nt() { run env "${@:2}" bash -c 'eval "$(ws-profile --export '"$1"')" && echo "${CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC:-unset}|${CLAUDE_CODE_ENABLE_TELEMETRY:-unset}|${OTEL_EXPORTER_OTLP_ENDPOINT:-unset}"'; }
OT=(CLAUDE_CODE_ENABLE_TELEMETRY=1 OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4317)
check "acme's shells get CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1, and your OTel export variables stay" \
  test "$(nt acme "${OT[@]}")" == "1|1|http://127.0.0.1:4317"
check "work and personal are unchanged" bash -c "[[ '$(nt work "${OT[@]}")' == 'unset|1|http://127.0.0.1:4317' && '$(nt personal)' == 'unset|unset|unset' ]]"
r="$(run bash -c 'eval "$(ws-profile --export acme)"; eval "$(ws-profile --export work)"; echo "${CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC:-unset}"')"
check "back to work drops it" test "$r" == unset
echo '{"env":{"CLAUDE_CODE_ENABLE_TELEMETRY":"1","OTEL_EXPORTER_OTLP_ENDPOINT":"http://127.0.0.1:4317"}}' > "$T/levels/otel.json"
g="$(run env WS_PROFILE=acme tmux-level --fenced "$T/levels/otel.json")"
check "acme's fenced settings carry it in env, next to the OTel variables, which are kept" \
  jq -e '.env == {"CLAUDE_CODE_ENABLE_TELEMETRY": "1", "OTEL_EXPORTER_OTLP_ENDPOINT": "http://127.0.0.1:4317", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"}' "$g"
gw="$(run env WS_PROFILE=work tmux-level --fenced "$T/levels/otel.json")"
check "  work's copy does not" jq -e '.env.CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC | not' "$gw"
gq() { jq -nc --arg c "$2" --arg d "$T/repos/other" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}' | env HOME="$H" WS_PROFILE="$1" bash "$H/.claude/hooks/guard.sh" >/dev/null 2>&1; echo $?; }
check "the guard keeps Claude in acme's tab from undoing it; work's tab is not concerned" \
  bash -c "[[ $(gq acme 'unset CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC; claude -p x')$(gq acme 'env -u DISABLE_TELEMETRY claude')$(gq work 'unset CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC') == 220 ]]"

echo "19) The Claude organisation of a profile is recorded and checked (B-14)"
setorg() { jq --arg u "$2" --arg n "$3" '.oauthAccount = {emailAddress: "x@example.test", organizationUuid: $u, organizationName: $n}' "$1/.claude.json" > "$T/oj" && cp "$T/oj" "$1/.claude.json"; }
sed -i '/^claude_org=/d' "$H/.config/ws-profiles/acme/profile.conf"
setorg "$A" org-a "Acme Corp"
out="$(WP login acme claude 2>&1)"
check "the first login saves claude_org=<uuid>|<name>" \
  bash -c "grep -qx 'claude_org=org-a|Acme Corp' '$H/.config/ws-profiles/acme/profile.conf' && [[ '$out' == *'saved   organisation «Acme Corp»'* ]]"
setorg "$A" org-b "Other Client"
out="$(WP login acme claude 2>&1)"; rc=$?
check "a later login to another organisation is refused, said and audited; claude_org stays" \
  bash -c "[[ $rc != 0 && '$out' == *'signed in to «Other Client», but it was set up for «Acme Corp»'* ]] && grep -qx 'claude_org=org-a|Acme Corp' '$H/.config/ws-profiles/acme/profile.conf' && grep -q 'profile-org-mismatch|acme' '$T/audit.log'"
: > "$T/tmux.log"
out="$(run env FAKE_PATH="$T/repos/other" ws-profile tab acme %1 2>&1)"
check "ws-profile tab refuses a profile signed in to another organisation (nothing typed)" \
  bash -c "[[ '$out' == *'signed in to «Other Client», not to its organisation «Acme Corp»'* ]] && ! grep -q send-keys '$T/tmux.log'"
check "the audit fails it" grep -q $'^fail\tprofile acme is signed in to another organisation\t«Other Client», set up for «Acme Corp»' <<<"$(WP audit)"
setorg "$A" org-a "Acme Corp (renamed)"
check "the same uuid under a new name is the same organisation" grep -q $'^ok\tprofile acme is signed in to its organisation' <<<"$(WP audit)"
setorg "$H/.claude-profiles/beta" org-z Zed 2>/dev/null || { mkdir -p "$H/.claude-profiles/beta"; echo '{}' > "$H/.claude-profiles/beta/.claude.json"; setorg "$H/.claude-profiles/beta" org-z Zed; }
check "a signed-in profile without claude_org is a warning, with how to record it" \
  grep -q $'^warn\tprofile beta: its organisation is not recorded\tsigned in to «Zed»' <<<"$(WP audit)"

echo "20) A profile's CLAUDE.md: shared, an overlay or none (B-16)"
echo '# shared, names other clients' > "$H/.claude/CLAUDE.md"
WP new ovl --claude-md overlay --no-login >/dev/null 2>&1; O="$H/.claude-profiles/ovl"
check "--claude-md overlay links CLAUDE.md to ~/.config/ws-profiles/NAME/CLAUDE.md (0600, your standards only)" bash -c "
  [[ \$(readlink '$O/CLAUDE.md') == '$H/.config/ws-profiles/ovl/CLAUDE.md' && \$(stat -c %a '$H/.config/ws-profiles/ovl/CLAUDE.md') == 600 ]] \
  && grep -qx '@~/.claude/standards.md' '$H/.config/ws-profiles/ovl/CLAUDE.md' && ! grep -q 'other clients' '$H/.config/ws-profiles/ovl/CLAUDE.md'"
echo '# my overlay' >> "$H/.config/ws-profiles/ovl/CLAUDE.md"; WP setup ovl >/dev/null 2>&1
check "  a second setup keeps your edits" grep -qx '# my overlay' "$H/.config/ws-profiles/ovl/CLAUDE.md"
sed -i 's/^claude_md=.*/claude_md=none/' "$H/.config/ws-profiles/ovl/profile.conf"; WP setup ovl >/dev/null 2>&1
check "claude_md=none removes the link, and only the link" bash -c "[[ ! -e '$O/CLAUDE.md' && -f '$H/.config/ws-profiles/ovl/CLAUDE.md' ]]"
sed -i 's/^claude_md=.*/claude_md=shared/' "$H/.config/ws-profiles/ovl/profile.conf"; WP setup ovl >/dev/null 2>&1
check "back to shared: the link to ~/.claude/CLAUDE.md again" test "$(readlink "$O/CLAUDE.md")" == "$H/.claude/CLAUDE.md"
rm "$O/CLAUDE.md"; echo '# own file' > "$O/CLAUDE.md"; sed -i 's/^claude_md=.*/claude_md=overlay/' "$H/.config/ws-profiles/ovl/profile.conf"
WP setup ovl >/dev/null 2>&1
check "a CLAUDE.md that is a file of its own is never replaced" grep -qx '# own file' "$O/CLAUDE.md"
check "an invalid --claude-md is refused" not WP new bad4 --claude-md other --no-login

echo "21) A random sso-session name per profile (B-04)"
WP new ssoa --no-login >/dev/null 2>&1; WP new ssob --no-login >/dev/null 2>&1
sa="$(sed -n 's/^aws_sso_session=//p' "$H/.config/ws-profiles/ssoa/profile.conf")"; sb="$(sed -n 's/^aws_sso_session=//p' "$H/.config/ws-profiles/ssob/profile.conf")"
check "new gives each profile aws_sso_session=ws-NAME-<8 hex>, different every time" \
  bash -c "[[ '$sa' =~ ^ws-ssoa-[0-9a-f]{8}\$ && '$sb' =~ ^ws-ssob-[0-9a-f]{8}\$ ]]"
: > "$L"; out="$(runa ws-profile login ssoa aws 2>&1)"
check "  and the AWS login asks you to use that name" grep -q "name the SSO session «$sa»" <<<"$out"
printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
