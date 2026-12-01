#!/usr/bin/env bash
#
# tests/otel-attributes.sh — OpenTelemetry per repository (R27, ADR 0042), in a temporary HOME with throwaway git
# repositories, a fake «claude» and the real collector on a free loopback port:
#   1) the repository key (ws-repo.sh): remote forms, credentials stripped, Azure DevOps, values encoded for
#      OTEL_RESOURCE_ATTRIBUTES;
#   2) the attributes claude-resume gives Claude for two same-named repositories of different owners, a linked worktree
#      and a subfolder, in the per-Claude --settings copy (which outranks a repository's own value) and the
#      environment; your own attributes kept, a ws.* key of yours replaced; a client profile keeps
#      CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC and no exporter is added or moved off 127.0.0.1;
#   3) the collector stores them on every signal, still redacts <private> spans, applies retention and a daily cap;
#   4) the readers group by repository: ws-telemetry's OTel table (two repos, a worktree, a Claude started by hand),
#      time to first token from the span, subagent tokens summed; transcripts and traces keyed by repository; the
#      spend gate holds a worktree of a repository over budget and not a same-named one.
# Nothing outside the temporary folder is read or written; no network beyond 127.0.0.1.
#
# Usage: bash tests/otel-attributes.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; T="$(realpath "$T")"; PID="" PID2=""
trap '[[ -n "$PID" ]] && kill "$PID" 2>/dev/null; [[ -n "$PID2" ]] && kill "$PID2" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }
command -v git >/dev/null && command -v jq >/dev/null && command -v curl >/dev/null || { echo "skip: git, jq or curl is missing"; exit 0; }

K="$ROOT/files/home"
export HOME="$T/home" WS_LEVELS_DIR="$T/levels" WS_STATE_DIR="$T/state" CLAUDE_AUDIT_DIR="$T/audit" \
       CLAUDE_AUDIT_ANCHORS="$T/anchors" GIT_CONFIG_NOSYSTEM=1 WS_LEVEL_STATE_DIR="$T/level-state"
unset WS_LEVEL WS_PROFILE WS_AGENT WS_SOLO_UNTIL CLAUDECODE TMUX TMUX_PANE CLAUDE_CONFIG_DIR OTEL_RESOURCE_ATTRIBUTES \
      XDG_CONFIG_HOME GIT_DIR GIT_WORK_TREE CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC WS_PROFILE_PANE WS_MEMORY
mkdir -p "$HOME/.claude/hooks" "$HOME/.config/claude-levels" "$HOME/.local/lib" "$HOME/.local/bin" "$T/bin" "$WS_STATE_DIR"
cp "$K/.claude/settings.json" "$HOME/.claude/"
cp "$K/.claude/hooks/audit.sh" "$K/.claude/hooks/ws-runtime-gate.sh" "$K/.claude/hooks/ws-traces.sh" "$HOME/.claude/hooks/"
cp "$K/.config/claude-levels/normal-adds.json" "$HOME/.config/claude-levels/"
cp "$K/.local/lib/ws-repo.sh" "$K/.local/lib/ws-profile.sh" "$K/.local/lib/ws-level-state.sh" "$K/.local/lib/ws-credential-paths.txt" "$HOME/.local/lib/"
cp "$K/.local/bin/ws-profile" "$HOME/.local/bin/"
cp "$K/.local/bin/claude-resume" "$K/.local/bin/tmux-level" "$T/bin/"
# The fake claude: claude-resume execs it; it saves its arguments, its OTEL_RESOURCE_ATTRIBUTES and the --settings file.
cat > "$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == --help ]] && { echo "  --setting-sources <s>"; exit 0; }
s=""; while (( $# )); do [[ "$1" == --settings ]] && s="${2:-}"; shift; done
{ echo "settings=$s"; echo "env=${OTEL_RESOURCE_ATTRIBUTES:-}"; } > "$OUT"
[[ -f "$s" ]] && cp "$s" "$OUT.json"
exit 0
EOF
chmod 755 "$T/bin/claude"
export PATH="$T/bin:$HOME/.local/bin:$PATH" OUT="$T/out"

# Throwaway repositories: two named «api» with different owners (one remote carries a token), a linked worktree of
# the first on its own branch and a subfolder. The token is assembled here so no committed line looks like one.
TOK="ghp""_$(printf '%24s' '' | tr ' ' Z)"
g() { git -c user.name=t -c user.email=t@example.test -c init.defaultBranch=main "$@" >/dev/null 2>&1; }
S="$T/src"; mkdir -p "$S/api-a/src" "$S/api-b"
g -C "$S/api-a" init && g -C "$S/api-a" commit --allow-empty -m init && g -C "$S/api-a" remote add origin "https://deploy:$TOK@GitHub.com/OrgA/API.git"
g -C "$S/api-b" init && g -C "$S/api-b" commit --allow-empty -m init && g -C "$S/api-b" remote add origin "git@gitlab.com:org-b/api.git"
g -C "$S/api-a" worktree add -b feat/x "$S/api-a.wt/feat-x"
mkdir -p "$S/local-only" && g -C "$S/local-only" init

echo "== 1. the repository key (ws-repo.sh)"
# shellcheck source=../files/home/.local/lib/ws-repo.sh
. "$K/.local/lib/ws-repo.sh"
u() { wsr_url "$1"; [[ "$REPLY" == "$2" ]]; }
check "https with user and token → github.com/orga/api, no credentials" u "https://deploy:$TOK@GitHub.com/OrgA/API.git" github.com/orga/api
check "scp-like ssh → the same key" u "git@github.com:orga/api.git" github.com/orga/api
check "ssh:// with a port and a trailing slash → the same key" u "ssh://git@github.com:22/OrgA/api/" github.com/orga/api
check "a query or fragment (a token in the URL) is dropped" u "https://github.com/orga/api.git?access_token=$TOK#x" github.com/orga/api
check "Azure DevOps https, ssh and visualstudio.com → one key" bash -c ". '$K/.local/lib/ws-repo.sh'
  for x in 'https://Org@dev.azure.com/Org/Proj/_git/Repo' 'git@ssh.dev.azure.com:v3/Org/Proj/Repo' 'https://org.visualstudio.com/DefaultCollection/Proj/_git/Repo'; do
    wsr_url \"\$x\"; [[ \"\$REPLY\" == dev.azure.com/org/proj/_git/repo ]] || exit 1; done"
check "a local path or a Windows drive is not a remote" bash -c ". '$K/.local/lib/ws-repo.sh'; wsr_url /srv/x.git; [[ -z \$REPLY ]] && wsr_url C:/x/y && [[ -z \$REPLY ]]"
wsr_of "$S/api-a/src"
check "a subfolder → its repository, main checkout («.»)" test "$WSR_KEY|$WSR_NAME|$WSR_WORKTREE" = "github.com/orga/api|api|."
wsr_of "$S/api-a.wt/feat-x"
check "a linked worktree → the same repository, worktree feat-x, branch feat/x" test "$WSR_KEY|$WSR_WORKTREE|$WSR_BRANCH" = "github.com/orga/api|feat-x|feat/x"
wsr_of "$S/api-b"
check "the same-named repository of another owner → its own key" test "$WSR_KEY|$WSR_NAME" = "gitlab.com/org-b/api|api"
wsr_of "$S/local-only"
check "no origin remote → local/<name>-<hash>, no path" bash -c '[[ "$1" =~ ^local/local-only-[0-9a-f]{8}$ ]]' _ "$WSR_KEY"
wsr_of "$S/api-a.wt/gone/sub"
check "a worktree folder that no longer exists → its main checkout's repository" test "$WSR_KEY|$WSR_WORKTREE" = "github.com/orga/api|gone"
_wsr_enc 'a b,c=d%;"\'
check "values are percent-encoded (space, comma, =, %, ;, quote, backslash)" test "$REPLY" = 'a%20b%2Cc%3Dd%25%3B%22%5C'

echo "== 2. what claude-resume gives Claude"
launch() { local d="$1"; shift; rm -f "$OUT" "$OUT.json"; ( cd "$d" && env "$@" claude-resume --new >/dev/null 2>&1 ); }
attr() { jq -r '.env.OTEL_RESOURCE_ATTRIBUTES // ""' "$OUT.json" 2>/dev/null; }
has() { [[ ",$(attr)," == *",$1,"* ]]; }
mkdir -p "$WS_LEVELS_DIR/session"; echo '{}' > "$WS_LEVELS_DIR/session/999999999.json"
launch "$S/api-a" WS_LEVEL=normal TMUX_PANE=%5
check "Claude got a per-Claude --settings copy in the levels folder" bash -c 'grep -q "^settings=$1/session/[0-9]*\.json$" "$2"' _ "$WS_LEVELS_DIR" "$OUT"
check "  0600, and a stale copy of a process that is gone was removed" bash -c '[[ "$(stat -c %a "$1")" == 600 && ! -e "$2" ]]' _ \
  "$(sed -n 's/^settings=//p' "$OUT")" "$WS_LEVELS_DIR/session/999999999.json"
check "  repo A: ws.repo, ws.repo.name, ws.worktree, ws.branch" bash -c "$(declare -f attr has); has ws.repo=github.com/orga/api && has ws.repo.name=api && has ws.worktree=. && has ws.branch=main"
check "  profile, level and pane" bash -c "$(declare -f attr has); has ws.profile=work && has ws.level=normal && has ws.tab=%255"
check "  the same value in Claude's environment" bash -c '[[ "$(sed -n "s/^env=//p" "$1")" == "$2" ]]' _ "$OUT" "$(attr)"
check "  the remote's token and user are nowhere in what Claude gets" bash -c '! grep -rqe "$1" -e deploy "$2" "$2.json"' _ "$TOK" "$OUT"
check "  the copy keeps the level's settings (sandbox, permissions)" jq -e '.sandbox and .permissions' "$OUT.json"
launch "$S/api-b" WS_LEVEL=normal
check "repo B: its own key, same name" bash -c "$(declare -f attr has); has ws.repo=gitlab.com/org-b/api && has ws.repo.name=api"
launch "$S/api-a.wt/feat-x" WS_LEVEL=full WS_AGENT=ops
check "worktree: repo A's key, worktree feat-x, branch feat/x, level full, agent ops" \
  bash -c "$(declare -f attr has); has ws.repo=github.com/orga/api && has ws.worktree=feat-x && has ws.branch=feat/x && has ws.level=full && has ws.agent=ops"
launch "$S/api-a/src" WS_LEVEL=normal
check "subfolder: repo A, main checkout" bash -c "$(declare -f attr has); has ws.repo=github.com/orga/api && has ws.worktree=."
launch "$S/api-a" WS_LEVEL=normal OTEL_RESOURCE_ATTRIBUTES="team.id=platform,ws.repo=spoofed"
check "your own attributes are kept; a ws.* key of yours is replaced" \
  bash -c "$(declare -f attr has); has team.id=platform && has ws.repo=github.com/orga/api && ! has ws.repo=spoofed"
# A client profile (D18): its fenced copy turns Anthropic's non-essential traffic off; the attributes keep it.
mkdir -p "$HOME/.config/ws-profiles/acme" "$HOME/.claude-profiles/acme"; printf 'label=Acme\n' > "$HOME/.config/ws-profiles/acme/profile.conf"
launch "$S/api-b" WS_LEVEL=normal WS_PROFILE=acme CLAUDE_CONFIG_DIR="$HOME/.claude-profiles/acme"
check "client profile: ws.profile=acme" bash -c "$(declare -f attr has); has ws.profile=acme"
check "  CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 in what Claude gets (no Anthropic non-essential traffic)" \
  jq -e '.env.CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC == "1"' "$OUT.json"
check "  the copy adds no exporter, endpoint, header or telemetry switch (your OTel export variables stay as they are)" \
  jq -e '[.env | keys[] | select(test("EXPORTER|ENDPOINT|HEADERS|PROTOCOL|ENABLE_TELEMETRY"))] == []' "$OUT.json"
check "  every OTLP endpoint in the user settings is 127.0.0.1 (D19: no other collector)" \
  jq -e '[.env | to_entries[] | select(.key | test("^OTEL_EXPORTER_OTLP.*ENDPOINT$")) | .value] | length > 0 and all(startswith("http://127.0.0.1:"))' "$HOME/.claude/settings.json"
check "  the settings ask for repository attributes and pin delta temporality (H15)" \
  jq -e '.env.OTEL_METRICS_INCLUDE_REPOSITORY == "true" and .env.OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE == "delta"' "$K/.claude/settings.json"
check "from inside Claude, tmux-level --session-settings writes nothing" \
  bash -c 'f="$(CLAUDECODE=1 OTEL_RESOURCE_ATTRIBUTES=x=1 tmux-level --session-settings "$1" 4242)"; [[ "$f" == "$1" && ! -e "$2/session/4242.json" ]]' _ \
  "$HOME/.claude/settings.json" "$WS_LEVELS_DIR"

echo "== 3. the collector"
PORT="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
OD="$T/otel"; mkdir -p "$OD" "$T/run"
old="$(date -d '-400 days' +%F).jsonl"; echo '{}' > "$OD/$old"
WS_OTEL_PORT="$PORT" WS_OTEL_DIR="$OD" XDG_RUNTIME_DIR="$T/run" python3 -I "$K/.local/bin/ws-otel" serve >"$T/log" 2>&1 & PID=$!
for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT/" && break; sleep 0.1; done
post() { curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' --data-binary "@$2" "http://127.0.0.1:$PORT/v1/$1"; }
now="$(date +%s)000000000"
# One export per session, with the resource attributes claude-resume sets (decoded, as the SDK sends them).
mk() {   # mk <session> <attributes> [vcs url]
  local r; r="$(jq -nc --arg a "$2" '$a | split(",") | map((split("=")) as $p | {key: $p[0], value: {stringValue: ($p[1:] | join("="))}})')"
  [[ -n "${3:-}" ]] && r="$(jq -c --arg u "$3" '. + [{key: "vcs.repository.url.full", value: {stringValue: $u}}]' <<<"$r")"
  r="$(jq -c --arg s "$1" '. + [{key: "session.id", value: {stringValue: $s}}]' <<<"$r")"
  jq -nc --argjson r "$r" --arg t "$now" '{resourceLogs: [{resource: {attributes: $r}, scopeLogs: [{logRecords: [
    {timeUnixNano: $t, attributes: [{key: "event.name", value: {stringValue: "api_request"}}, {key: "model", value: {stringValue: "claude-opus-5-5"}},
      {key: "cost_usd", value: {doubleValue: 0.5}}, {key: "duration_ms", value: {intValue: "900"}}, {key: "input_tokens", value: {intValue: "100"}},
      {key: "output_tokens", value: {intValue: "50"}}, {key: "cache_read_tokens", value: {intValue: "300"}}, {key: "cache_creation_tokens", value: {intValue: "50"}},
      {key: "agent.name", value: {stringValue: "explorer"}}]},
    {timeUnixNano: $t, attributes: [{key: "event.name", value: {stringValue: "user_prompt"}},
      {key: "prompt", value: {stringValue: "ship it <private>the client merger</private>"}}]},
    {timeUnixNano: $t, attributes: [{key: "event.name", value: {stringValue: "tool_decision"}}, {key: "decision", value: {stringValue: "reject"}},
      {key: "source", value: {stringValue: "user_reject"}}, {key: "tool_name", value: {stringValue: "Bash"}}]},
    {timeUnixNano: $t, attributes: [{key: "event.name", value: {stringValue: "subagent_completed"}}, {key: "agent_type", value: {stringValue: "explorer"}},
      {key: "total_tokens", value: {intValue: "10"}}, {key: "duration_ms", value: {intValue: "5"}}]}]}]}]}' > "$T/$1.json"
}
A1="ws.repo=github.com/orga/api,ws.repo.name=api,ws.worktree=.,ws.branch=main,ws.profile=work,ws.level=normal,ws.tab=%5"
A2="ws.repo=github.com/orga/api,ws.repo.name=api,ws.worktree=feat-x,ws.branch=feat/x,ws.profile=work,ws.level=full"
B1="ws.repo=gitlab.com/org-b/api,ws.repo.name=api,ws.worktree=.,ws.branch=main,ws.profile=acme,ws.level=normal"
mk s-a1 "$A1"; mk s-a2 "$A2"; mk s-b1 "$B1"; mk s-hand "" "https://github.com/orga/api"
r=""; for s in s-a1 s-a2 s-b1 s-hand; do r+="$(post logs "$T/$s.json") "; done
jq -nc --arg t "$now" '{resourceSpans: [{resource: {attributes: [{key: "ws.repo", value: {stringValue: "github.com/orga/api"}}]}, scopeSpans: [{spans: [
  {name: "claude_code.llm_request", traceId: "a", spanId: "b", startTimeUnixNano: $t, endTimeUnixNano: $t, attributes: [{key: "ttft_ms", value: {intValue: "420"}}]}]}]}]}' > "$T/span.json"
r+="$(post traces "$T/span.json")"
check "the collector accepts the exports of four sessions and a span" test "$r" = "200 200 200 200 200"
sleep 0.3
stored="$(cat "$OD"/*.jsonl 2>/dev/null)"
check "every stored row of a tab carries ws.repo, ws.worktree, ws.profile and session.id" \
  bash -c 'jq -se "[.[] | select(.[\"session.id\"] == \"s-a2\")] | length == 4 and all(.[\"ws.repo\"] == \"github.com/orga/api\" and .[\"ws.worktree\"] == \"feat-x\" and .[\"ws.profile\"] == \"work\")" <<<"$1"' _ "$stored"
check "<private> is still redacted with the attributes on" bash -c '[[ "$1" == *"[private]"* && "$1" != *"client merger"* ]]' _ "$stored"
check "retention ran: a 400-day-old file is gone (H12)" not test -e "$OD/$old"
PORT2="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
mkdir -p "$T/run2"
WS_OTEL_MAX_DAY_MB=0 WS_OTEL_PORT="$PORT2" WS_OTEL_DIR="$T/otel-cap" XDG_RUNTIME_DIR="$T/run2" python3 -I "$K/.local/bin/ws-otel" serve >"$T/log2" 2>&1 & PID2=$!
for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT2/" && break; sleep 0.1; done
c1="$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' --data-binary "@$T/s-a1.json" "http://127.0.0.1:$PORT2/v1/logs")"
c2="$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' --data-binary "@$T/s-a1.json" "http://127.0.0.1:$PORT2/v1/logs")"
check "past the daily cap an export is answered 507 and not stored (H13)" test "$c1 $c2 $(wc -l < "$T/otel-cap/$(date +%F).jsonl")" = "200 507 4"

echo "== 4. the readers"
# ws_telemetry: the module loaded with this test's folders (the paths are read when it is loaded).
wst() {
  WS_OTEL_DIR="$OD" WS_TELEMETRY_DIR="$T/tel" WS_TELEMETRY_CLAUDE="$T/claude" python3 -I - "$K/.local/bin/ws-telemetry" "$@" <<'EOF'
import importlib.machinery, importlib.util, json, sys
loader = importlib.machinery.SourceFileLoader("wst", sys.argv[1]); spec = importlib.util.spec_from_loader("wst", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
exec(sys.argv[2])
EOF
}
o="$(wst 'print(json.dumps(m.otel_summary(30)))')"
rep() { jq -e --arg k "$2" "(.repos[] | select(.repo == \$k)) | $3" <<<"$1"; }
check "OTel by repository: repo A (main, worktree and a Claude started by hand) is one row" rep "$o" github.com/orga/api '.calls == 3 and .sessions == 3 and .worktrees == 2'
check "  repo B is its own row, and the two same-named rows are labelled owner/name" \
  bash -c 'jq -e "[.repos[].label] | sort == [\"org-b/api\", \"orga/api\"]" <<<"$1" && jq -e ".repos[] | select(.repo == \"gitlab.com/org-b/api\") | .calls == 1 and .profiles == [\"acme\"]" <<<"$1"' _ "$o"
check "  cost from Claude Code's cost_usd, cache hit, rejects per repository" rep "$o" github.com/orga/api '.cost == 1.5 and .cache_pct == 66.7 and .rejects == 3'
check "time to first token is read from the llm_request span (H7)" jq -e '.api.ttft_med_ms == 420' <<<"$o"
check "subagent tokens add up every request of the type (4 × 500), not its last request's 10 (H9)" \
  jq -e '.subagents[] | select(.type == "explorer") | .tokens == 2000 and .n == 4' <<<"$o"
# Transcripts: turns in repo A's main checkout, its worktree and a subfolder, and in repo B.
mkdir -p "$T/claude/projects/x"
ts="$(date -u +%FT%TZ)"; i=0
for d in "$S/api-a" "$S/api-a.wt/feat-x" "$S/api-a/src" "$S/api-b"; do
  i=$((i + 1))
  printf '{"type":"user","sessionId":"t%s","cwd":"%s","timestamp":"%s","message":{"content":"go"}}\n{"type":"assistant","sessionId":"t%s","cwd":"%s","timestamp":"%s","message":{"id":"m%s","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":1000,"output_tokens":100}}}\n' \
    "$i" "$d" "$ts" "$i" "$d" "$ts" "$i" > "$T/claude/projects/x/t$i.jsonl"
done
mkdir -p "$HOME/.config/ws-telemetry"; printf 'github.com/orga/api=0.0001\n' > "$HOME/.config/ws-telemetry/budgets.conf"
t="$(wst 'ts = m.all_turns(); print(json.dumps({"turns": [[t["session"], t.get("repo"), t["project"], t.get("worktree")] for t in sorted(ts, key=lambda x: x["session"])], "budgets": m.budgets(ts)}))')"
check "transcripts: main, worktree and subfolder of repo A share its key; repo B has its own" \
  jq -e '[.turns[] | .[1]] == ["github.com/orga/api", "github.com/orga/api", "github.com/orga/api", "gitlab.com/org-b/api"]' <<<"$t"
check "  project labels tell the same-named repositories apart (orga/api, org-b/api); worktree recorded" \
  jq -e '[.turns[] | .[2]] == ["orga/api", "orga/api", "orga/api", "org-b/api"] and .turns[1][3] == "feat-x"' <<<"$t"
check "  no folder path is kept in the turns cache" bash -c '! grep -rq "$1" "$2"' _ "$S" "$T/tel/cache"
check "  a budget line with the full key counts repo A's three folders, not repo B" \
  jq -e '.budgets[0].key == "github.com/orga/api" and .budgets[0].pct > 100' <<<"$t"
# The spend gate (H1): repo A over its budget holds its worktree, not repo B.
printf '{"ts":"now","over":[{"project":"github.com/orga/api","pct":120,"spent":1.2,"budget":1}]}' > "$WS_STATE_DIR/ws-budget-over"
gate() { jq -nc --arg c "$1" '{tool_name:"Bash", tool_input:{command:"ls"}, cwd:$c, session_id:"g1"}' | bash "$HOME/.claude/hooks/ws-runtime-gate.sh"; }
check "the spend gate holds repo A's worktree (exit 2)" bash -c "$(declare -f gate); gate '$S/api-a.wt/feat-x'; [[ \$? == 2 ]]"
check "  and lets the same-named repo B go on" bash -c "$(declare -f gate); gate '$S/api-b'"
# The traces hook: project is the repository's name, with its key and worktree.
jq -nc --arg c "$S/api-a.wt/feat-x" '{hook_event_name:"PostToolUse", session_id:"tr1", cwd:$c, tool_name:"Read", tool_input:{file_path:($c + "/x.py")}, tool_use_id:"u1"}' \
  | WS_TRACES_DIR="$T/traces" XDG_RUNTIME_DIR="$T/run" bash "$HOME/.claude/hooks/ws-traces.sh"
check "the traces hook records repo, worktree and the repository's name as project" \
  jq -se '.[0] | .repo == "github.com/orga/api" and .worktree == "feat-x" and .project == "api" and .action == "x.py"' "$T/traces/"*.jsonl

printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
