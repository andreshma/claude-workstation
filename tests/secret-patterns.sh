#!/usr/bin/env bash
#
# tests/secret-patterns.sh — one list of secret shapes for the whole kit (D-01, D-02, WS-AI-022): the same corpus of
# fake secrets (about 40 shapes: private keys, GitHub, GitLab, Slack tokens and webhooks, Stripe, OpenAI/Anthropic,
# AWS, Google API, npm, PyPI, Hugging Face, SendGrid, Telegram bots, JWTs, Azure AD secrets, Azure DevOps PATs, Azure
# storage keys, Bearer/Basic, SAS signatures, URL passwords, key=value, CLI flags and JSON) goes through every
# redactor — the ws-redact command, ws_secrets, ws_mcp_policy (ws-mcp-filter), ws-mcp-keepalive, the OTel collector
# and the audit log — and each must mask every one; the non-secrets (GitHub Actions permissions, references, ***,
# hashes, ids) must come out unchanged from all of them. Also: no redactor keeps a list of its own, and a missing
# pattern file withholds the text instead of passing it through.
# Fixture secrets are fake and assembled at run time, so no committed line has a secret's shape.
#
# Usage: bash tests/secret-patterns.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }
L="$ROOT/files/home/.local/lib"; B="$ROOT/files/home/.local/bin"
export HOME="$T/home" CLAUDE_AUDIT_DIR="$T/audit" CLAUDE_AUDIT_ANCHORS="$T/anchors.txt"; mkdir -p "$HOME"

a() { printf "%${2}s" "" | tr ' ' "$1"; }     # a <char> <n> — n copies of the character
m() { printf '%s' "$(a "$1" "$2")$(a "$3" "$4")"; }   # mixed run, so a value has letters and digits
E=""                                          # splits the shapes below
P="$T/pos.tsv"; N="$T/neg.txt"
# pos <text> <core> — a text with a secret, and the part of it that must not survive.
pos() { printf '%s\t%s\n' "${1//$'\n'/\\n}" "$2" >> "$P"; }
K="$(m Q 20 7 20)"
pos "-----BEGIN RSA PRIV${E}ATE KEY-----"$'\n'"$K"$'\n'"-----END RSA PRIV${E}ATE KEY-----" "$K"
c="$(m x 20 1 16)";      pos "gh${E}p_$c" "$c"
c="$(m y 40 2 42)";      pos "github${E}_pat_$c" "$c"
c="$(m z 18 3 18)";      pos "token gh${E}o_$c in the log" "$c"
c="$(m g 10 4 10)";      pos "gl${E}pat-$c" "$c"
c="$(m h 12 5 12)";      pos "deploy gl${E}dt-$c" "$c"
c="$(m s 8 6 8)";        pos "xo${E}xb-$c" "$c"
c="$(m p 8 7 8)";        pos "xo${E}xp-$c" "$c"
c="T0$(a A 7)/B0$(a B 7)/$(m w 12 8 12)"; pos "https://hooks.sla${E}ck.com/services/$c" "$c"
c="$(m S 12 9 12)";      pos "s${E}k_live_$c" "$c"
c="$(m R 12 1 12)";      pos "r${E}k_live_$c" "$c"
c="$(m P 12 2 12)";      pos "s${E}k-proj-$c" "$c"
c="$(m N 20 3 20)";      pos "s${E}k-ant-api03-$c" "$c"
c="$(a T 16)";           pos "AK${E}IA$c" "$c"
c="$(a U 16)";           pos "AS${E}IA$c" "$c"
c="$(m G 20 4 15)";      pos "key AI${E}za$c" "$c"
c="$(m n 18 5 18)";      pos "np${E}m_$c" "$c"
c="$(m p 30 6 30)";      pos "py${E}pi-AgEIcHlwaS5vcmc$c" "$c"
c="$(m f 17 7 17)";      pos "h${E}f_$c" "$c"
c="$(m q 11 8 11).$(m r 22 9 21)"; pos "S${E}G.$c" "$c"
c="AA$(m t 16 1 17)";    pos "bot 123456789:$c" "$c"
c="$(m b 10 2 10)";      pos "ey${E}J$(a a 10).$c.$(a c 6)" "$c"
c="$(m z 16 3 16)";      pos "ab${E}c8Q~$c" "$c"
c="$(m D 38 4 38)AZ${E}DO$(m e 2 5 2)"; pos "pat $c" "$c"
c="$(m k 26 3 26)";      pos "ado pat $c" "$c"
c="$(m K 43 5 43)==";    pos "key $c" "$c"
c="$(m y 10 6 10)";      pos "Authorization: Bea${E}rer $c" "$c"
c="$(m Z 10 7 10)";      pos "Authorization: Bas${E}ic $c" "$c"
c="$(m w 10 8 10)%3D";   pos "https://x.blob.core.windows.net/c?sv=2022&s${E}ig=$c" "$c"
c="Pa$(m v 6 9 4)";      pos "postgres://admin:$c@db.internal:5432/app" "$c"
c="$(m u 6 1 6)";        pos "pass${E}word=$c" "$c"
c="$(m U 6 2 6)";        pos "api_key: \"$c\"" "$c"
c="$(m C 6 3 6)";        pos "client_secret=$c" "$c"
c="$(m A 20 4 20)==";    pos "DefaultEndpointsProtocol=https;Account${E}Key=$c;EndpointSuffix=x" "$c"
c="$(m c 8 5 8)";        pos "connectionstring=$c" "$c"
c="$(m F 6 6 6)";        pos "az login --pass${E}word $c" "$c"
c="$(m H 6 7 6)";        pos "az ad sp create --client-secret=$c" "$c"
c="$(m J 4 8 4)";        pos "{\"db_pass${E}word\": \"two $c words\"}" "$c"
c="$(m L 6 9 6)";        pos "token: '$c'" "$c"
c="$(m M 20 1 20)=";     pos "SharedAccessKey=$c" "$c"
# Not secrets: every redactor must leave them exactly as they are.
cat > "$N" <<EOF
permissions:
  id-token: write
  contents: read
  pull-requests: write
token: write-all
token: true
secret: false
password=\$DB_PASS
api_key: \${{ secrets.API_KEY }}
token: "\${{ github.token }}"
GITHUB_TOKEN: \${{ secrets.GITHUB_TOKEN }}
token: ***
token: \`write\`
{"permissions": {"id-token": "write"}}
| \`id-token\` | \`write\` | needed for OIDC |
"integrity": "sha512-$(m K 43 5 43)=="
commit $(m a 20 0 20) on main
request 0b4f2c1e-1111-4222-8333-944445555666
I have a basic question about bearer tokens
EOF

# run.py — every Python redactor (and the two commands) over the corpus: «impl<TAB>case<TAB>output» per line.
cat > "$T/run.py" <<'EOF'
import importlib.machinery, importlib.util, json, os, subprocess, sys
L, B, pos, neg, audit, out_dir = sys.argv[1:7]
sys.path.insert(0, L)
import ws_secrets, ws_mcp_policy
def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, path)
    spec = importlib.util.spec_from_loader(name, loader); m = importlib.util.module_from_spec(spec); loader.exec_module(m)
    return m
otel, keep = load("ws_otel", f"{B}/ws-otel"), load("ws_keep", f"{B}/ws-mcp-keepalive")
def via_audit(text):
    subprocess.run([audit, "tool"], input=json.dumps({"tool_name": "Bash", "tool_input": {"command": text}}), text=True)
    day = sorted(f for f in os.listdir(out_dir) if f.endswith(".jsonl"))[-1]
    return json.loads(open(os.path.join(out_dir, day)).read().splitlines()[-1]).get("cmd", "")
impls = {
    "ws-redact": lambda t: subprocess.run([f"{B}/ws-redact"], input=t, capture_output=True, text=True).stdout,
    "ws_secrets": lambda t: ws_secrets.redact(t)[0],
    "ws_mcp_policy": lambda t: ws_mcp_policy.redact(t)[0],
    "ws-mcp-keepalive": keep.redact,
    "ws-otel": otel.redact,
    "audit.sh": via_audit,
}
cases = [("pos", l.split("\t")[0].replace("\\n", "\n")) for l in open(pos).read().splitlines()]
cases += [("neg", open(neg).read().rstrip("\n"))] + [("neg", l) for l in open(neg).read().splitlines()]
for name, f in impls.items():
    for i, (kind, text) in enumerate(cases):
        print(json.dumps({"impl": name, "kind": kind, "i": i, "in": text, "out": f(text)}))
EOF
python3 -I "$T/run.py" "$L" "$B" "$P" "$N" "$ROOT/files/home/.claude/hooks/audit.sh" "$CLAUDE_AUDIT_DIR" > "$T/out.jsonl" 2>"$T/run.err"
check "the corpus ran through every redactor" test "$(jq -r .impl "$T/out.jsonl" | sort -u | wc -l)" = 6
npos="$(wc -l < "$P")"
echo "1) every redactor masks all $npos secret shapes"
mapfile -t cores < <(cut -f2 "$P")
for impl in ws-redact ws_secrets ws_mcp_policy ws-mcp-keepalive ws-otel audit.sh; do
  missed=()
  for i in "${!cores[@]}"; do
    o="$(jq -r --arg n "$impl" --argjson i "$i" 'select(.impl == $n and .i == $i) | .out' "$T/out.jsonl")"
    [[ -n "$o" && "$o" != *"${cores[i]}"* ]] || missed+=("$(cut -f1 "$P" | sed -n "$((i + 1))p" | cut -c1-40)")
  done
  check "$impl masks every shape${missed[*]:+ (missed: ${missed[*]})}" test "${#missed[@]}" = 0
done
echo "2) no redactor touches what is not a secret"
for impl in ws-redact ws_secrets ws_mcp_policy ws-mcp-keepalive ws-otel audit.sh; do
  changed="$(jq -r --arg n "$impl" 'select(.impl == $n and .kind == "neg" and .out != .in) | .in' "$T/out.jsonl" | head -3 | tr '\n' '|')"
  check "$impl keeps the non-secrets${changed:+ (changed: $changed)}" test -z "$changed"
done

echo "3) one source"
check "no redactor keeps a list of its own" bash -c "! grep -l -E 'SECRET_PATTERNS|^SECRETS = re.compile|_ai_redact' '$B/ws-otel' '$B/ws-mcp-keepalive' '$L/ws_mcp_policy.py' '$ROOT/files/home/.config/tmux-claude/ai-shell.sh' '$B/ws-telegram' '$B/tmux-summary' '$B/cr'"
check "ws-redact is a front for ws_secrets" grep -q 'import ws_secrets' "$B/ws-redact"
check "audit.sh reads the pattern file" grep -q 'ws-secret-patterns.txt' "$ROOT/files/home/.claude/hooks/audit.sh"
check "the copilot sends through ws-redact" grep -q '"$HOME/.local/bin/ws-redact" --private | _ai_api' "$ROOT/files/home/.config/tmux-claude/ai-shell.sh"
check "the pattern file and the module are installed" bash -c "grep -qx '.local/lib/ws_secrets.py' '$ROOT/manifest.txt' && grep -qx '.local/lib/ws-secret-patterns.txt' '$ROOT/manifest.txt'"
echo "4) without the pattern file the text is withheld"
mkdir -p "$T/kit/bin" "$T/kit/lib"; cp "$B/ws-redact" "$T/kit/bin/"; cp "$L/ws_secrets.py" "$T/kit/lib/"
out="$(printf 'pass%sword=%s\n' "$E" "$(m u 6 1 6)" | "$T/kit/bin/ws-redact" 2>"$T/err")"; rc=$?
check "ws-redact prints nothing and exits 2" bash -c "[[ -z '$out' && $rc == 2 ]]"
check "  and says why" grep -q 'withheld' "$T/err"
mkdir -p "$T/kit/.claude/hooks"; cp "$ROOT/files/home/.claude/hooks/audit.sh" "$T/kit/.claude/hooks/"
printf '{"tool_name":"Bash","tool_input":{"command":"x pass%sword=%s"}}' "$E" "$(m u 6 1 6)" \
  | CLAUDE_AUDIT_DIR="$T/a2" bash "$T/kit/.claude/hooks/audit.sh" tool
check "audit.sh records no command it cannot redact" bash -c "tail -1 '$T'/a2/*.jsonl | jq -e '.cmd | startswith(\"[not recorded\")'"
for f in "$B/ws-redact" "$L/ws_secrets.py"; do check "ruff ${f##*/}" bash -c "! command -v ruff || ruff check -q '$f'"; done

echo "5) <private> spans never leave (D-10): the handoff, the tab summary, the copilot and the OTel store"
SPAN="PRIVSPAN$(a p 6)"; PW="$(m u 6 1 6)"
F="$T/work"; mkdir -p "$F" "$HOME/.claude/projects/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$F")" "$HOME/.local/bin"
TR="$HOME/.claude/projects/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$F")/s1.jsonl"
jq -nc --arg s "$SPAN" --arg p "$PW" '{type: "user", message: {content: ("deploy it <private>the client \($s)\nmerger</private> today, pass" + "word=\($p)")}}' > "$TR"
jq -nc --arg s "$SPAN" '{type: "assistant", message: {content: [{type: "text", text: ("noted <PRIVATE>" + $s + " never closed")}]}}' >> "$TR"
printf '#!/bin/sh\ncat > "%s/clipboard"\n' "$T" > "$HOME/.local/bin/ws-copy"; chmod 755 "$HOME/.local/bin/ws-copy"
WS_TELEMETRY_CLAUDE="$HOME/.claude" WS_TELEMETRY_DIR="$T/tel" WS_HANDOFF_NO_WINDOWS=1 \
  python3 "$B/ws-handoff" "$F" --conversation --no-ai > "$T/handoff.out" 2>&1
check "ws-handoff: the package, the clipboard and the conversation copy have no private span" \
  bash -c "ls '$T'/tel/handoffs/*.md '$T'/tel/handoffs/*.jsonl >/dev/null && ! grep -rq '$SPAN' '$T/tel/handoffs' '$T/clipboard' '$T/handoff.out'"
check "  nor the secret" bash -c "! grep -rq '$PW' '$T/tel/handoffs' '$T/clipboard'"
check "  the conversation copy is still one JSON object per line, private (0600)" \
  bash -c "f=\$(ls '$T'/tel/handoffs/*.jsonl); jq -e . \"\$f\" >/dev/null && [[ \$(stat -c %a \"\$f\") == 600 ]] && grep -q '\[private\]' \"\$f\""
check "tmux-summary: what it shows and sends to the summary has no private span" python3 -I - "$B/tmux-summary" "$TR" "$SPAN" <<'EOF'
import importlib.machinery, importlib.util, sys
from pathlib import Path
loader = importlib.machinery.SourceFileLoader("ts", sys.argv[1]); spec = importlib.util.spec_from_loader("ts", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
d = m.read_log(Path(sys.argv[2]))
sys.exit(1 if (not d["prompts"] or sys.argv[3] in repr(d)) else 0)
EOF
check "  and its AI summary goes through ws-redact --private" grep -q "ws-redact --private | _ai_api" "$B/tmux-summary"
out="$(printf 'fix <private>%s</private> now\n' "$SPAN" | "$B/ws-redact" --private)"
check "the copilot's filter (ws-redact --private) drops the span" bash -c "[[ '$out' == 'fix [private] now' ]]"
check "  and every copilot request goes through it" \
  test "$(grep -cF '"$HOME/.local/bin/ws-redact" --private' "$ROOT/files/home/.config/tmux-claude/ai-shell.sh")" = 4
o="$(python3 -I - "$B/ws-otel" "fix <private>$SPAN" <<'EOF'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("o", sys.argv[1]); spec = importlib.util.spec_from_loader("o", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m); print(m.redact(sys.argv[2]))
EOF
)"
check "the OTel collector drops the span (an unclosed one runs to the end)" bash -c "[[ '$o' == 'fix [private]' ]]"
check "one rule: ws-otel and memory-filter.sh use ws_secrets' PRIVATE, not a copy" \
  bash -c "grep -q 'PRIVATE = ws_secrets.PRIVATE' '$B/ws-otel' && grep -q 'from ws_secrets import PRIVATE' '$ROOT/files/home/.claude/hooks/memory-filter.sh' && ! grep -q 're.compile(r\"<private>' '$B/ws-otel' '$ROOT/files/home/.claude/hooks/memory-filter.sh'"

printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
