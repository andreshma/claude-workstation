#!/usr/bin/env bash
#
# tests/otel-collector.sh — the local OpenTelemetry collector's input limits (WS-SEC-012): a gzip body that would
# expand past the 16 MB limit is refused with 413 before it is held in memory, a normal gzip export is stored, and a
# plain body over the limit is refused. The collector runs on a free loopback port with a temporary data folder.
#
# Usage: bash tests/otel-collector.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; PID=""
trap '[[ -n "$PID" ]] && kill "$PID" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }

command -v curl >/dev/null || { echo "skip: curl is missing"; exit 0; }
PORT="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
export HOME="$T/home" WS_OTEL_PORT="$PORT" WS_OTEL_DIR="$T/otel" XDG_RUNTIME_DIR="$T/run"; mkdir -p "$HOME" "$T/run"
python3 -I "$ROOT/files/home/.local/bin/ws-otel" serve >"$T/log" 2>&1 & PID=$!
for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT/" && break; sleep 0.1; done
post() { curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' "$@" "http://127.0.0.1:$PORT/v1/logs"; }

echo '{"resourceLogs":[]}' | gzip -c > "$T/ok.gz"
python3 -c 'import gzip, sys; sys.stdout.buffer.write(gzip.compress(b" " * (40 * 1024 * 1024)))' > "$T/bomb.gz"
head -c $((17 * 1024 * 1024)) /dev/zero | tr '\0' ' ' > "$T/big.json"
check "the gzip bomb is small on the wire" test "$(stat -c %s "$T/bomb.gz")" -lt 200000
check "a gzip body expanding past 16 MB is refused with 413" test "$(post -H 'Content-Encoding: gzip' --data-binary "@$T/bomb.gz")" = 413
check "a normal gzip export is accepted" test "$(post -H 'Content-Encoding: gzip' --data-binary "@$T/ok.gz")" = 200
check "a plain body over 16 MB is refused with 413" test "$(post --data-binary "@$T/big.json")" = 413
check "the collector is still up" kill -0 "$PID"

# --- What it stores: private spans and secrets (H4, H5, H6) ----------------------------------------------------------
# Synthetic placeholders with the shape of each secret, assembled here so that no committed line looks like one.
a() { printf "%${2}s" "" | tr ' ' "$1"; }
SAMPLES=(
  "-----BEGIN TEST PRIV""ATE KEY-----"$'\n'"$(a Q 20)"$'\n'"-----END TEST PRIV""ATE KEY-----"
  "gh""p_$(a x 24)"
  "xo""xb-$(a x 12)"
  "sk""-proj-$(a X 24)"
  "AK""IA$(a T 16)"
  "ey""J$(a a 10).$(a b 10).$(a c 6)"
  "abc""8Q~$(a z 32)"
  "Bea""rer $(a y 20)"
  "https://x.test/f?s""ig=$(a w 20)"
  "https://user:pa""ss$(a v 6)@host.test/x"
  "pass""word=$(a u 12)"
)
check "pattern sync: one sample per ws-redact rule" test "$(grep -c "^  -e '" "$ROOT/files/home/.local/bin/ws-redact")" -eq "${#SAMPLES[@]}"
for s in "${SAMPLES[@]}"; do
  check "ws-redact masks «${s:0:12}…»" bash -c '[[ "$(printf "%s\n" "$1" | bash "$2")" != "$1" ]]' _ "$s" "$ROOT/files/home/.local/bin/ws-redact"
done
# otel_redact <text> — the collector's own redact() on one text.
otel_redact() {
  python3 -I - "$ROOT/files/home/.local/bin/ws-otel" "$1" <<'EOF'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("ws_otel", sys.argv[1]); spec = importlib.util.spec_from_loader("ws_otel", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m); print(m.redact(sys.argv[2]))
EOF
}
for s in "${SAMPLES[@]}"; do
  check "the collector masks «${s:0:12}…» too" bash -c "$(declare -f otel_redact); ROOT='$ROOT'"'; o="$(otel_redact "$1")"; [[ "$o" == *"[SECRET]"* && "$o" != *"$1"* ]]' _ "$s"
done
# Not secrets, in both (the prompt screen's false positives): references, masked values, permission and boolean words.
for s in 'id-token: write' 'contents: read' 'token: write-all' 'token: true' 'secret: false' 'password=$DB_PASS' \
         'api_key: ${{ secrets.API_KEY }}' 'token: "${{ github.token }}"' 'token: ***' 'token: `write`'; do
  check "ws-redact keeps «$s»" bash -c '[[ "$(printf "%s\n" "$1" | bash "$2")" == "$1" ]]' _ "$s" "$ROOT/files/home/.local/bin/ws-redact"
  check "the collector keeps «$s» too" bash -c "$(declare -f otel_redact); ROOT='$ROOT'"'; [[ "$(otel_redact "$1")" == "$1" ]]' _ "$s"
done
check "pattern sync: the collector keeps one pattern per ws-redact rule, plus its three extras" python3 -I - "$ROOT/files/home/.local/bin/ws-otel" "${#SAMPLES[@]}" <<'EOF'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("ws_otel", sys.argv[1]); spec = importlib.util.spec_from_loader("ws_otel", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m); sys.exit(len(m.SECRET_PATTERNS) != int(sys.argv[2]) + 3)
EOF
# One export with each case, as Claude Code sends it (logs, http/json), to a collector in each mode.
JWT="ey""J$(a a 10).$(a b 10).$(a c 6)" AAD="abc""8Q~$(a z 32)" PROJ="sk""-proj-$(a X 24)" PW="$(a u 12)" QC="$(a q 14)"
jq -nc --arg jwt "$JWT" --arg aad "$AAD" --arg proj "$PROJ" --arg pw "$PW" --arg qc "$QC" '
  def s($k; $v): {key: $k, value: {stringValue: $v}};
  {resourceLogs: [{resource: {attributes: [s("service.name"; "claude-code")]}, scopeLogs: [{logRecords: [{timeUnixNano: "1700000000000000000",
    attributes: [s("event.name"; "user_prompt"),
      s("prompt"; "plan the release <private>the client merger</private> and <PRIVATE>a span\nnever closed"),
      s("tool_parameters"; ({bash_command: ("export API_TOKEN=\"" + $qc + "\" && deploy"), full_command: "deploy"} | tojson)),
      s("tool_input"; ({user: "ana", password: $pw} | tojson)),
      s("response"; ("auth " + $jwt + " app " + $aad + " key " + $proj)),
      s("custom.label"; ("token=" + $qc + " <private>label secret</private>"))]}]}]}]}' > "$T/export.json"
check "an export with every case is accepted" test "$(post --data-binary "@$T/export.json")" = 200
sleep 0.3
stored="$(cat "$T/otel/"*.jsonl 2>/dev/null)"
check "a private span is stored as [private], closed or not, any case (H5)" \
  bash -c '[[ "$1" == *"[private]"* && "$1" != *"client merger"* && "$1" != *"never closed"* ]]' _ "$stored"
check "a password inside JSON tool input is masked" bash -c '[[ "$1" != *"$2"* ]]' _ "$stored" "$PW"
check "a quoted credential in tool parameters is masked (decoded before matching)" bash -c '[[ "$1" != *"$2"* ]]' _ "$stored" "$QC"
check "a JWT, an Azure AD secret and a project key are masked" \
  bash -c '[[ "$1" != *"${2#ey}"* && "$1" != *"${3#abc}"* && "$1" != *"${4#sk-}"* ]]' _ "$stored" "$JWT" "$AAD" "$PROJ"
check "the program name is still extracted from the tool parameters" bash -c '[[ "$1" == *"\"program\": \"export\""* || "$1" == *"\"program\":\"export\""* ]]' _ "$stored"
# No-content mode (WS_OTEL_CONTENT=0): content is dropped and what is kept is masked too (H6).
PORT2="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
WS_OTEL_CONTENT=0 WS_OTEL_PORT="$PORT2" WS_OTEL_DIR="$T/otel0" XDG_RUNTIME_DIR="$T/run0" \
  python3 -I "$ROOT/files/home/.local/bin/ws-otel" serve >"$T/log0" 2>&1 & PID2=$!
mkdir -p "$T/run0"; trap '[[ -n "$PID" ]] && kill "$PID" 2>/dev/null; kill "$PID2" 2>/dev/null; rm -rf "$T"' EXIT
for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT2/" && break; sleep 0.1; done
curl -s -o /dev/null -H 'Content-Type: application/json' --data-binary "@$T/export.json" "http://127.0.0.1:$PORT2/v1/logs"; sleep 0.3
stored0="$(cat "$T/otel0/"*.jsonl 2>/dev/null)"
check "no-content mode: the prompt, response and tool input are not stored" \
  bash -c '[[ -n "$1" && "$1" != *"release"* && "$1" != *"$2"* && "$1" != *"ana"* ]]' _ "$stored0" "$PW"
check "no-content mode: a label outside the content list is kept, masked" \
  bash -c '[[ "$1" == *"custom.label"* && "$1" == *"[SECRET]"* && "$1" == *"[private]"* && "$1" != *"$2"* && "$1" != *"label secret"* ]]' _ "$stored0" "$QC"
check "the settings no longer ask Claude Code for tool content (the collector drops it, H8)" \
  jq -e '.env | has("OTEL_LOG_TOOL_CONTENT") | not' "$ROOT/files/home/.claude/settings.json"

printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
