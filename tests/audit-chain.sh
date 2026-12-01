#!/usr/bin/env bash
#
# tests/audit-chain.sh — tamper-evident audit log (WS-SEC-011, T7, T8, ADR 0036): audit.sh chains every line to the
# previous one with sha256 and anchors the day's head, with an HMAC keyed in Windows Credential Manager, on start, on
# end, on a new day and every 50 lines or 15 minutes; ws-audit --verify-log detects an edited, deleted or reordered
# line, a deleted day file, a truncated tail, and each way of rewriting the chain from outside the sandbox: a rewritten
# chain with its anchor rewritten too, stripped «prev» fields, every day file deleted, the anchor file deleted or
# redirected, an anchor dropped from the middle, forged or added by hand. The anchor path comes from the kit's config,
# never from the audit folder (T8). The daily head can go to Telegram (opt-in, off by default).
# Temporary folders and HOME only; the MAC key is a test key behind a fake ws-secret (never the real one).
#
# Usage: bash tests/audit-chain.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }

AUDIT="$ROOT/files/home/.claude/hooks/audit.sh"
VERIFY="$ROOT/files/home/.local/bin/ws-audit"
# A test MAC: HMAC-SHA256 with a test key, one line in, one hex line out (what «ws-secret hmac» does in Windows).
cat > "$T/mac" <<'EOF'
#!/usr/bin/env python3
import hashlib, hmac, os, sys
key = open(os.environ.get("TEST_MAC_KEY", os.path.join(os.path.dirname(__file__), "key"))).read().strip().encode()
for l in sys.stdin.read().splitlines():
    if l:
        print(hmac.new(key, l.encode(), hashlib.sha256).hexdigest())
EOF
chmod 755 "$T/mac"; echo "test-key-1" > "$T/key"
export CLAUDE_AUDIT_DIR="$T/audit" CLAUDE_AUDIT_ANCHORS="$T/anchors.txt" CLAUDE_AUDIT_MAC="$T/mac" CLAUDE_AUDIT_SYNC=1
export HOME="$T/home"; mkdir -p "$HOME"; unset XDG_CONFIG_HOME
ev() { printf '{"session_id":"s1","cwd":"%s","tool_name":"Bash","tool_input":{"command":"echo %s"}}' "$T" "$2" | "$AUDIT" "$1"; }
day="$CLAUDE_AUDIT_DIR/$(date +%F).jsonl"
verify() { python3 "$VERIFY" --verify-log "$CLAUDE_AUDIT_DIR"; }
says() { python3 "$VERIFY" --verify-log "$CLAUDE_AUDIT_DIR" > "$T/vout"; grep -q -- "$1" "$T/vout"; }   # the verifier exits 1 on a problem
sha() { tr -d '\n' | sha256sum | cut -c1-64; }

echo "1) the chain and its keyed anchors"
ev start a; ev tool b; ev tool c; ev end d
check "four entries are written" test "$(wc -l < "$day")" = 4
check "each entry carries prev" test "$(jq -r 'select(.prev | test("^([0-9a-f]{64}|genesis)$")) | 1' "$day" | wc -l)" = 4
check "the second prev is the sha256 of the first line" test "$(sed -n 2p "$day" | jq -r .prev)" = "$(sed -n 1p "$day" | sha)"
check "the file is private (0600)" test "$(stat -c %a "$day")" = 600
check "start and end each append an anchor" test "$(wc -l < "$CLAUDE_AUDIT_ANCHORS")" = 2
check "the end anchor has the head hash and the line count" \
  bash -c "read -r d h n _ < <(tail -1 '$CLAUDE_AUDIT_ANCHORS'); [[ \$d == $(date +%F) && \$n == 4 && \$h == \$(tail -1 '$day' | tr -d '\n' | sha256sum | cut -c1-64) ]]"
check "every anchor carries an HMAC (mac=<64 hex>)" bash -c "! grep -vE ' mac=[0-9a-f]{64}$' '$CLAUDE_AUDIT_ANCHORS'"
check "the HMAC covers the anchor and the line before it" bash -c "
  l2=\$(sed -n 2p '$CLAUDE_AUDIT_ANCHORS'); l1=\$(sed -n 1p '$CLAUDE_AUDIT_ANCHORS'); set -- \$l2
  [[ \"\${5#mac=}\" == \$(printf 'ws-audit-anchor/v1 %s %s %s %s %s\n' \$1 \$2 \$3 \$4 \$(printf '%s' \"\$l1\" | sha256sum | cut -c1-64) | '$T/mac') ]]"
check "an intact log verifies" verify
check "secrets in commands are still redacted" bash -c "printf '%s' '{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"x --token abc123\"}}' | '$AUDIT' tool; tail -1 '$day' | grep -q -- '--token \*\*\*'"
check "MemPalace tools keep only the hash of their input" bash -c "printf '%s' '{\"tool_name\":\"mcp__mempalace__mempalace_kg_add\",\"tool_input\":{\"subject\":\"x\"}}' | '$AUDIT' tool; tail -1 '$day' | jq -e '(.input_sha | test(\"^[0-9a-f]{64}$\")) and (tostring | contains(\"subject\") | not)'"
check "the tmux pane is recorded" bash -c "printf '{}' | TMUX_PANE=%42 '$AUDIT' tool; tail -1 '$day' | jq -e '.pane == \"%42\"'"
# WS-SEC-010: what web and MCP tools reached, inside the hashed record.
check "WebFetch keeps the URL without its query string" bash -c "printf '%s' '{\"tool_name\":\"WebFetch\",\"tool_input\":{\"url\":\"https://x.test/p?sig=abc#f\"}}' | '$AUDIT' tool; tail -1 '$day' | jq -e '.url == \"https://x.test/p\"'"
check "WebSearch keeps the query (200 characters at most)" bash -c "jq -nc '{tool_name: \"WebSearch\", tool_input: {query: (\"q\" * 300)}}' | '$AUDIT' tool; tail -1 '$day' | jq -e '(.query | length) == 200'"
check "other MCP tools keep their input, redacted" bash -c "printf '%s' '{\"tool_name\":\"mcp__azure__storage\",\"tool_input\":{\"command\":\"list\",\"password\":\"hunter2\"}}' | '$AUDIT' tool; tail -1 '$day' | jq -e '(.mcp_input | contains(\"storage\") or contains(\"list\")) and (.mcp_input | contains(\"hunter2\") | not)'"
ev end e
check "the new fields are covered by the chain" verify

echo "2) editing, deleting or reordering lines"
cp "$day" "$T/good"; cp "$CLAUDE_AUDIT_ANCHORS" "$T/good-anchors"
restore() { cp "$T/good" "$day"; cp "$T/good-anchors" "$CLAUDE_AUDIT_ANCHORS"; }
sed -i '2s/"ev":"tool"/"ev":"toolx"/' "$day"
check "an edited line fails" not verify
check "and the report names the line after it" says ':3 prev does not match line 2'
restore; sed -i '2d' "$day"
check "a deleted line fails" not verify
restore; { sed -n 1p "$T/good"; sed -n 3p "$T/good"; sed -n 2p "$T/good"; sed -n '4,$p' "$T/good"; } > "$day"
check "reordered lines fail" not verify
restore; head -n 3 "$T/good" > "$day"
check "a truncated tail fails against the anchor" says 'when it was anchored, now 3 (lines deleted)'
restore
check "restoring the original verifies again" verify

echo "3) rewriting the chain from outside the sandbox (T7)"
# rechain <file> — recomputes every prev of a day file (what an attacker with write access does after an edit).
rechain() { python3 - "$1" <<'EOF'
import hashlib, json, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
rows[0]["ev"] = "forged"; prev = "genesis"; out = []
for r in rows:
    r["prev"] = prev; line = json.dumps(r, separators=(",", ":")); out.append(line); prev = hashlib.sha256(line.encode()).hexdigest()
open(sys.argv[1], "w").write("\n".join(out) + "\n")
EOF
}
rechain "$day"
check "a rewritten chain is caught by the anchor" says 'changed after it was anchored'
# …and the anchors rewritten to the new hashes, keeping their old MACs: the MACs no longer match.
python3 - "$day" "$CLAUDE_AUDIT_ANCHORS" <<'EOF'
import hashlib, sys
rows = open(sys.argv[1]).read().splitlines(); hs = [hashlib.sha256(r.encode()).hexdigest() for r in rows]
out = []
for l in open(sys.argv[2]).read().splitlines():
    p = l.split(); p[1] = hs[int(p[2]) - 1]; out.append(" ".join(p))
open(sys.argv[2], "w").write("\n".join(out) + "\n")
EOF
check "a rewritten chain with its anchors rewritten fails on the MAC" says 'its MAC does not match'
# …and the anchors re-signed with a key the attacker made up.
python3 - "$CLAUDE_AUDIT_ANCHORS" <<'EOF'
import hashlib, hmac, sys
out, before = [], "start"
for l in open(sys.argv[1]).read().splitlines():
    p = l.split()[:4]
    m = hmac.new(b"attacker-key", f"ws-audit-anchor/v1 {' '.join(p)} {before}".encode(), hashlib.sha256).hexdigest()
    line = " ".join(p) + f" mac={m}"; out.append(line); before = hashlib.sha256(line.encode()).hexdigest()
open(sys.argv[1], "w").write("\n".join(out) + "\n")
EOF
check "anchors re-signed without the real key fail" says 'its MAC does not match'
restore
python3 - "$day" <<'EOF'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
open(sys.argv[1], "w").write("".join(json.dumps({k: v for k, v in r.items() if k != "prev"}, separators=(",", ":")) + "\n" for r in rows))
EOF
check "stripping prev from every line fails" says 'has no prev on a day after the anchors started'
restore; mkdir -p "$T/moved"; mv "$CLAUDE_AUDIT_DIR"/*.jsonl "$T/moved/"
check "deleting every day file fails (anchors without logs)" says 'every audit file is gone'
mv "$T/moved"/*.jsonl "$CLAUDE_AUDIT_DIR/"; restore
rm -f "$CLAUDE_AUDIT_ANCHORS"
check "deleting the anchor file fails" says 'is missing (deleted or moved)'
restore; ln -sf "$CLAUDE_AUDIT_DIR/fake-anchors" "$T/link"; cp "$T/good-anchors" "$CLAUDE_AUDIT_DIR/fake-anchors"
check "an anchor file that is a link fails (redirected)" bash -c "CLAUDE_AUDIT_ANCHORS='$T/link' python3 '$VERIFY' --verify-log '$CLAUDE_AUDIT_DIR' | grep -q 'is redirected'"
check "an anchor file inside the audit folder fails (redirected)" bash -c "CLAUDE_AUDIT_ANCHORS='$CLAUDE_AUDIT_DIR/fake-anchors' python3 '$VERIFY' --verify-log '$CLAUDE_AUDIT_DIR' | grep -q 'is redirected'"
rm -f "$CLAUDE_AUDIT_DIR/fake-anchors"
ev tool f; ev tool g; cp "$day" "$T/good"; cp "$CLAUDE_AUDIT_ANCHORS" "$T/good-anchors"
ev end h
sed -i '2d' "$CLAUDE_AUDIT_ANCHORS"
check "dropping an anchor from the middle fails (the next MAC covers it)" says 'its MAC does not match'
cp "$day" "$T/good"; restore; ev end i; cp "$day" "$T/good"; cp "$CLAUDE_AUDIT_ANCHORS" "$T/good-anchors"
echo "$(date +%F) $(tail -1 "$day" | sha) $(wc -l < "$day") $(date -Is)" >> "$CLAUDE_AUDIT_ANCHORS"
check "an anchor added by hand without a MAC fails" says 'has no MAC after keyed anchors'
restore
check "the MACs cannot be checked without the key: fails, never passes" \
  bash -c "CLAUDE_AUDIT_MAC=false python3 '$VERIFY' --verify-log '$CLAUDE_AUDIT_DIR' | grep -q 'could not be checked'"
CLAUDE_AUDIT_MAC=false ev end j
check "Windows unreachable when anchoring: the anchor says mac=unavailable" bash -c "tail -1 '$CLAUDE_AUDIT_ANCHORS' | grep -q ' mac=unavailable$'"
check "  and the verifier notes it without failing" bash -c "python3 '$VERIFY' --verify-log '$CLAUDE_AUDIT_DIR' | grep -q 'without a MAC (Windows was not reachable'"

echo "4) periodic anchors: the unanchored tail stays short"
n0="$(wc -l < "$CLAUDE_AUDIT_ANCHORS")"
for i in $(seq 1 50); do ev tool "p$i"; done
check "50 lines without a session end write an anchor" test "$(wc -l < "$CLAUDE_AUDIT_ANCHORS")" -gt "$n0"
check "  covering those lines" bash -c "read -r _ _ n _ < <(tail -1 '$CLAUDE_AUDIT_ANCHORS'); (( n >= \$(wc -l < '$day') - 1 ))"
cp "$day" "$T/good"; cp "$CLAUDE_AUDIT_ANCHORS" "$T/good-anchors"
head -n -5 "$T/good" > "$day"
check "deleting the tail up to a periodic anchor fails" says 'lines deleted'
restore
n0="$(wc -l < "$CLAUDE_AUDIT_ANCHORS")"; read -r sd sn _ < "$CLAUDE_AUDIT_DIR/.anchor-state"
echo "$sd $sn 1" > "$CLAUDE_AUDIT_DIR/.anchor-state"; ev tool late
check "15 minutes after the last anchor the next line anchors" test "$(wc -l < "$CLAUDE_AUDIT_ANCHORS")" -gt "$n0"
check "everything still verifies" verify
n0="$(wc -l < "$CLAUDE_AUDIT_ANCHORS")"; echo "$sd 0 1" > "$CLAUDE_AUDIT_DIR/.anchor-state"
CLAUDE_AUDIT_SYNC='' ev tool bg
for _ in $(seq 50); do (( $(wc -l < "$CLAUDE_AUDIT_ANCHORS") > n0 )) && break; sleep 0.1; done
check "without CLAUDE_AUDIT_SYNC the anchor is written in the background" test "$(wc -l < "$CLAUDE_AUDIT_ANCHORS")" -gt "$n0"

echo "5) across days and legacy lines"
D2="$T/audit2"; mkdir -p "$D2"; : > "$T/a2"
printf '{"ts":"old","ev":"tool"}\n' > "$D2/2026-01-01.jsonl"     # from before the chain (no prev)
check "legacy lines before the chain are accepted" bash -c "CLAUDE_AUDIT_ANCHORS='$T/a2' python3 '$VERIFY' --verify-log '$D2'"
printf '{}' | CLAUDE_AUDIT_DIR="$D2" CLAUDE_AUDIT_ANCHORS="$T/a2" "$AUDIT" tool
check "the first line of a new day links to the last line of the previous day file" \
  test "$(jq -r .prev "$D2/$(date +%F).jsonl")" = "$(sha < "$D2/2026-01-01.jsonl")"
check "and verifies" bash -c "CLAUDE_AUDIT_ANCHORS='$T/a2' python3 '$VERIFY' --verify-log '$D2'"
printf '{"ts":"x","ev":"tool","prev":"genesis"}\n' > "$D2/2026-01-02.jsonl"
check "a day file whose link does not match fails" not bash -c "CLAUDE_AUDIT_ANCHORS='$T/a2' python3 '$VERIFY' --verify-log '$D2'"
rm -f "$D2/2026-01-02.jsonl"
printf '{"ts":"x","ev":"tool"}\n' >> "$D2/$(date +%F).jsonl"
check "a legacy line after chained ones fails" bash -c "CLAUDE_AUDIT_ANCHORS='$T/a2' python3 '$VERIFY' --verify-log '$D2' | grep -q 'no prev after the chain started'"
sed -i '$d' "$D2/$(date +%F).jsonl"
y="$(date -d '-3 days' +%F)"
echo "$y deadbeef 1 x" > "$T/a3"; cat "$T/a2" >> "$T/a3"
check "an anchored day file within the retention that is missing fails" bash -c "CLAUDE_AUDIT_ANCHORS='$T/a3' python3 '$VERIFY' --verify-log '$D2' | grep -q 'the audit file of $y is missing (deleted)'"
echo "2020-01-01 deadbeef 1 x" > "$T/a4"; cat "$T/a2" >> "$T/a4"
check "one older than the retention is not a deletion" bash -c "! CLAUDE_AUDIT_ANCHORS='$T/a4' python3 '$VERIFY' --verify-log '$D2' | grep -q 'missing (deleted)'"

echo "6) the anchor path comes from the kit's config, never from the audit folder (T8), and the real key path"
unset CLAUDE_AUDIT_DIR CLAUDE_AUDIT_ANCHORS CLAUDE_AUDIT_MAC
H2="$T/h2"; mkdir -p "$H2/.local/bin" "$H2/fakebin" "$T/win/ws-telemetry"
# A fake ws-secret with «hmac NAME [--create]» over a test key file (the real one keeps the key in Windows).
cat > "$H2/.local/bin/ws-secret" <<EOF
#!/bin/sh
[ "\$1" = hmac ] || exit 2
[ -f "$T/key2" ] || { [ "\$3" = --create ] && echo created-key > "$T/key2" || exit 3; }
TEST_MAC_KEY="$T/key2" exec "$T/mac"
EOF
printf '#!/bin/sh\necho "C:\\\\Users\\\\tester"\n' > "$H2/fakebin/cmd.exe"
printf '#!/bin/sh\necho "%s/win"\n' "$T" > "$H2/fakebin/wslpath"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/telegram"\n' "$T" > "$H2/.local/bin/ws-telegram"
chmod 755 "$H2/.local/bin/"* "$H2/fakebin/"*
h2() { HOME="$H2" PATH="$H2/fakebin:$PATH" "$@"; }
printf '{}' | h2 "$AUDIT" start
check "the first anchor writes the kit's config from %UserProfile%" grep -qx "anchors=$T/win/ws-telemetry/audit-anchors.txt" "$H2/.config/ws-audit/audit.conf"
check "  with the daily head off the machine off by default" grep -qx 'offsite=off' "$H2/.config/ws-audit/audit.conf"
check "  and anchors there, with a MAC from ws-secret (the key made on first use)" \
  bash -c "for _ in \$(seq 50); do grep -qE ' mac=[0-9a-f]{64}$' '$T/win/ws-telemetry/audit-anchors.txt' 2>/dev/null && break; sleep 0.1; done; grep -qE ' mac=[0-9a-f]{64}$' '$T/win/ws-telemetry/audit-anchors.txt' && test -f '$T/key2'"
check "no .winhome is written into the audit folder" test ! -e "$H2/.claude/audit/.winhome"
check "the verifier finds the anchors through the config and checks the MACs with ws-secret" h2 python3 "$VERIFY" --verify-log
mkdir -p "$T/evil/ws-telemetry"; echo "$T/evil" > "$H2/.claude/audit/.winhome"; : > "$T/evil/ws-telemetry/audit-anchors.txt"
check "a planted .winhome in the audit folder changes nothing" h2 python3 "$VERIFY" --verify-log
printf 'anchors=%s\noffsite=off\n' "$H2/.claude/audit/anchors.txt" > "$H2/.config/ws-audit/audit.conf"
check "a config that points into the audit folder fails (redirected)" bash -c "HOME='$H2' python3 '$VERIFY' --verify-log | grep -q 'is redirected'"
printf 'anchors=\noffsite=off\n' > "$H2/.config/ws-audit/audit.conf"
check "a chained log with no anchor file configured fails" bash -c "HOME='$H2' python3 '$VERIFY' --verify-log | grep -q 'no anchor file is configured'"
printf 'anchors=%s\noffsite=telegram\n' "$T/win/ws-telemetry/audit-anchors.txt" > "$H2/.config/ws-audit/audit.conf"
echo "2026-01-01 $(printf %064d 0) 7 2026-01-01T23:00:00+00:00 mac=$(printf %064d 1)" > "$T/win/ws-telemetry/audit-anchors.txt"
rm -f "$T/telegram"; printf '{}' | HOME="$H2" CLAUDE_AUDIT_SYNC=1 "$AUDIT" end
check "offsite=telegram sends the previous day's head once" grep -q '^send Audit head 2026-01-01: 0000000000000000 (7 lines)' "$T/telegram"
printf '{}' | HOME="$H2" CLAUDE_AUDIT_SYNC=1 "$AUDIT" end
check "  and only once a day" test "$(wc -l < "$T/telegram")" = 1
check "the anchors and the audit config are protected from Claude (guard and deny rules)" \
  bash -c "grep -qF '\"\$H/.config/ws-audit\"' '$ROOT/files/home/.claude/hooks/guard.sh' && jq -e '.permissions.deny | index(\"Edit(~/.config/ws-audit/**)\")' '$ROOT/files/home/.claude/settings.json'"

echo "7) retention and hygiene"
check "retention is 395 days" grep -q -- '-mtime +395 -delete' "$AUDIT"
check "audit.sh writes nothing to stdout" test -z "$(printf '{"prompt":"hi"}' | CLAUDE_AUDIT_DIR="$T/audit" "$AUDIT" prompt)"
check "the key never goes on a command line: ws-secret reads the lines on stdin" grep -q 'hmac)   run | tr' "$ROOT/files/home/.local/bin/ws-secret"
command -v shellcheck >/dev/null && check "shellcheck audit.sh and ws-secret" shellcheck -S warning "$AUDIT" "$ROOT/files/home/.local/bin/ws-secret"

printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
