#!/usr/bin/env bash
#
# tests/tomd.sh — ws-tomd and read-convert.sh (ADR 0045, review 360 T-02, T-03, T-10, G-3), in a temporary HOME with
# small synthetic fixtures made here (no real document, no real secret):
#   1) the engine chosen for each type (--plan): pandoc for docx/odt/epub/html, MarkItDown for xlsx/pptx/msg/csv, the
#      email module for eml, and for PDFs by sniffing (a text layer → MarkItDown, tables or a scan → Docling)
#   2) real conversions where the engine is on this machine: docx and html through pandoc, eml through Python's
#      email module, a text PDF, and an xlsx when openpyxl and MarkItDown are there; a planted fake secret is masked
#      in each, and nowhere in the cache
#   3) the jail: every engine runs through ws-mcp-jail --name tomd --no-net with the input read-only and only the
#      work folder writable; a jail that cannot run stops the conversion (fail closed), and so does a missing one;
#      live, where bubblewrap works: the engine has no network and cannot read ~/.ssh
#   4) fallbacks: a failing or missing engine hands over to the next and the .md and meta.json say which; Docling
#      without its models counts as missing; nothing installed fails with the list; --engine forces one
#   5) limits: the input size, one engine's time, the whole budget, the output size; and the cache (a hit runs no
#      engine, 0700, entries older than 30 days pruned); the secret screen fails closed without its pattern list
#   6) read-convert.sh: hands over the .md with the engine and the masked count, denies with the reason when the
#      conversion fails, reads .html inside the project as it is and converts a saved page outside it
#
# Usage: bash tests/tomd.sh      (exit 0 = all OK; cases whose engine is not installed here are skipped, with why)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
T="$(realpath "$T")"
PASS=0 FAIL=0 SKIP=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
skip()  { SKIP=$((SKIP+1)); echo "  skip $1"; }
not()   { ! "$@"; }

REAL_HOME="$HOME"
# Nothing of this machine's own installation is found through the PATH (its ~/.local/bin has a real markitdown).
PATH="$(tr ':' '\n' <<<"$PATH" | grep -v "^$REAL_HOME/" | paste -sd:)"
export HOME="$T/home"; unset XDG_CACHE_HOME XDG_STATE_HOME WS_TOMD_ENGINE WS_TOMD_MAX_MB WS_TOMD_MAX_OUT_MB \
  WS_TOMD_TIMEOUT WS_TOMD_ENGINE_TIMEOUT WS_TOMD_CACHE_MB
B="$HOME/.local/bin" L="$HOME/.local/lib" V="$HOME/.local/share/ws-kit/venv"
mkdir -p "$B" "$L" "$HOME/.claude/hooks" "$T/fix" "$T/fake"
cp "$ROOT/files/home/.local/bin/ws-tomd" "$B/"
cp "$ROOT/files/home/.local/lib/"{ws_tomd.py,ws_secrets.py,ws-secret-patterns.txt} "$L/"
cp "$ROOT/files/home/.claude/hooks/read-convert.sh" "$HOME/.claude/hooks/"
TOMD="$B/ws-tomd" HOOK="$HOME/.claude/hooks/read-convert.sh"
CACHE="$HOME/.cache/ws-tomd"
# The fake secret is built here, so no scanner finds a token in this file (the GitHub token shape of the pattern list).
SECRET="ghp""_$(printf 'Zq%.0s' {1..18})"

# A fake ws-mcp-jail: records its arguments and runs the command after «--» (FAKE_PROBE=1 makes --probe fail).
cat > "$B/ws-mcp-jail" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == --probe ]] && exit "${FAKE_PROBE:-0}"
printf '%s\n' "$*" >> "$JAIL_LOG"
while (( $# )) && [[ "$1" != -- ]]; do shift; done; shift
exec "$@"
EOF
chmod 755 "$B/ws-mcp-jail"
export JAIL_LOG="$T/jail.log" FAKE_LOG="$T/fake.log"
# A fake engine (pandoc, markitdown, docling, pdftotext): copies the input's text to its output and logs its name.
# FAKE_<NAME>=fail|sleep|big|empty|escape changes what it does.
cat > "$T/fake/engine" <<'EOF'
#!/usr/bin/env bash
me="${0##*/}"; out="" src="" prev=""
for a in "$@"; do
  case "$prev" in -o|--output-file) out="$a" ;; esac
  [[ "$a" == */in/document* ]] && src="$a"; prev="$a"
done
[[ -n "$out" ]] || out="${*: -1}"
echo "$me" >> "$FAKE_LOG"
v="FAKE_${me^^}"; case "${!v:-}" in
  fail) exit 3 ;;
  sleep) sleep 30 ;;
  empty) : > "$out"; exit 0 ;;
  big) head -c 3000000 /dev/zero | tr '\0' 'x' | fold -w 100 > "$out"; exit 0 ;;
  escape) { printf '# escaped\n\n'; sed 's/_/\\_/g' "$src"; } > "$out"; exit 0 ;;
esac
{ printf '# converted by %s\n\n' "$me"; tr -cd '[:print:]\n' < "$src" | head -c 4000; } > "$out"
EOF
chmod 755 "$T/fake/engine"
FAKEBIN="$T/fakebin"; mkdir -p "$FAKEBIN"
fake_venv() { mkdir -p "$V/$1/bin"; ln -sf "$T/fake/engine" "$V/$1/bin/$1"; }
MODELS="$HOME/.local/share/ws-kit/docling-models"
fake_models() { mkdir -p "$MODELS/layout"; echo weights > "$MODELS/layout/model.safetensors"; (cd "$MODELS" && sha256sum layout/model.safetensors > SHA256SUMS); }
fake_all() { ln -sf "$T/fake/engine" "$FAKEBIN/pandoc"; fake_venv markitdown; fake_venv docling; fake_models; }
unfake() { rm -rf "${FAKEBIN:?}"/* "$V" "$MODELS" "$CACHE"; : > "$FAKE_LOG"; : > "$JAIL_LOG"; }
plan() { "$TOMD" --plan "$@" 2>&1; }
first() { plan "$1" | sed 's/.*→ //' | cut -d' ' -f1; }
meta() { jq -r "$1" "$(dirname "$2")/meta.json"; }

# --- fixtures --------------------------------------------------------------------------------------------------------
REAL_PDFTOTEXT="$(command -v pdftotext || true)"
for x in docx odt epub html xlsx pptx msg csv doc rtf; do printf 'plain text %s with the key %s\n' "$x" "$SECRET" > "$T/fix/f.$x"; done
cat > "$T/fix/m.eml" <<EOF
From: Ana Example <ana@example.invalid>
To: Bo Example <bo@example.invalid>
Subject: Quarterly figures
Date: Mon, 30 Nov 2026 10:00:00 +0000
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="b1"

--b1
Content-Type: text/html; charset=utf-8

<html><head><style>p{}</style></head><body><p>Hello Bo,</p><p>the token is $SECRET and nothing else.</p></body></html>
--b1
Content-Type: application/octet-stream
Content-Disposition: attachment; filename="data.bin"
Content-Transfer-Encoding: base64

AAECAwQ=
--b1--
EOF
# Three one-page PDFs written by hand: running text, a table (cells in columns), and a page with no text (a scan).
python3 -I - "$T/fix" "$SECRET" <<'EOF'
import sys
d, secret = sys.argv[1], sys.argv[2]
def pdf(path, lines):
    content = "BT /F1 11 Tf " + " ".join(f"1 0 0 1 {x} {y} Tm ({t}) Tj" for x, y, t in lines) + " ET"
    objs = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            f"<< /Length {len(content)} >>\nstream\n{content}\nendstream"]
    out, offs = b"%PDF-1.4\n", []
    for i, o in enumerate(objs, 1):
        offs.append(len(out)); out += f"{i} 0 obj\n{o}\nendobj\n".encode()
    x = len(out)
    out += f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode() + b"".join(f"{o:010d} 00000 n \n".encode() for o in offs)
    out += f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{x}\n%%EOF\n".encode()
    open(path, "wb").write(out)
pdf(f"{d}/text.pdf", [(72, 720, f"The access token is {secret} for the demo.")] +
    [(72, 700 - 14 * i, f"Line {i} of a plain synthetic report with enough words to count as text.") for i in range(8)])
rows = [("Region", "Units", "Revenue"), ("North", "120", "4500"), ("South", "98", "3900"), ("East", "143", "5100")]
pdf(f"{d}/table.pdf", [(72, 720, "Sales by region")] + [(72 + 150 * c, 690 - 16 * r, v) for r, row in enumerate(rows) for c, v in enumerate(row)])
pdf(f"{d}/scan.pdf", [])
EOF
PATH="$FAKEBIN:$PATH"; export PATH

echo "1) the engine chosen for each type"
fake_all
for t in docx odt epub html; do check "$t → pandoc first" test "$(first "$T/fix/f.$t")" = pandoc; done
for t in xlsx pptx msg csv; do check "$t → MarkItDown first" test "$(first "$T/fix/f.$t")" = markitdown; done
check "eml → Python's email module first" test "$(first "$T/fix/m.eml")" = email
check "docx falls back pandoc → markitdown → docling" grep -q '→ pandoc markitdown docling$' <<<"$(plan "$T/fix/f.docx")"
check "an unknown type is refused" bash -c "! '$TOMD' --plan '$T/fix/m.eml.unknownext' 2>/dev/null; printf x > '$T/fix/x.zzz'; ! '$TOMD' '$T/fix/x.zzz' 2>/dev/null"
if [[ -n "$REAL_PDFTOTEXT" ]]; then
  ln -sf "$REAL_PDFTOTEXT" "$FAKEBIN/pdftotext"
  check "a PDF with a text layer → MarkItDown first (sniffed in the jail)" grep -q 'text plain → markitdown' <<<"$(plan "$T/fix/text.pdf")"
  check "a PDF with a table → Docling first" grep -q 'text tables → docling' <<<"$(plan "$T/fix/table.pdf")"
  check "a scanned PDF (no text layer) → Docling first" grep -q 'scan plain → docling' <<<"$(plan "$T/fix/scan.pdf")"
  check "  the sniff ran in the jail without network" grep -q -- '--name tomd --no-net .* run sniff ' "$JAIL_LOG"
else
  skip "PDF sniffing (pdftotext is not installed here: apt install poppler-utils)"
fi
check "Docling installed without its models counts as missing" bash -c "
  rm -rf '$HOME/.local/share/ws-kit/docling-models'; '$TOMD' --plan '$T/fix/f.docx' | grep -q 'docling(missing)'"
unfake

echo "2) real conversions, the planted secret masked"
REAL_PANDOC="$(PATH="${PATH#"$FAKEBIN":}" command -v pandoc || true)"
if [[ -n "$REAL_PANDOC" ]]; then
  printf '# Report\n\nThe key is %s here.\n\n| a | b | c |\n|---|---|---|\n| 1 | 2 | 3 |\n' "$SECRET" > "$T/fix/s.md"
  "$REAL_PANDOC" "$T/fix/s.md" -o "$T/fix/s.docx" && "$REAL_PANDOC" -s --metadata title=s "$T/fix/s.md" -o "$T/fix/s.html"
  md="$("$TOMD" "$T/fix/s.docx" 2>"$T/err")"
  check "docx → converted by pandoc" test "$(meta .engine "$md")" = pandoc
  check "  the table and heading survive" bash -c "grep -q '^# Report' '$md' && grep -q '| a ' '$md'"
  check "  the planted secret is masked (ghp_***), and counted" bash -c "grep -q 'ghp_\*\*\*' '$md' && ! grep -qF '$SECRET' '$md' && [ \"\$(jq .masked '$(dirname "$md")/meta.json')\" -ge 1 ]"
  check "  the .md says which engine made it" grep -q 'converted by pandoc' "$md"
  check "  stderr names the engine" grep -q 's.docx → pandoc' "$T/err"
  md="$("$TOMD" "$T/fix/s.html" 2>/dev/null)"
  check "html → converted by pandoc, secret masked" bash -c "[ \"\$(jq -r .engine '$(dirname "$md")/meta.json')\" = pandoc ] && ! grep -qF '$SECRET' '$md'"
else
  skip "docx and html through pandoc (pandoc is not installed here: ws-tools install pandoc)"
fi
md="$("$TOMD" "$T/fix/m.eml" 2>/dev/null)"
check "eml → converted by Python's email module" test "$(meta .engine "$md")" = email
check "  subject and headers become Markdown" bash -c "grep -q '^# Quarterly figures' '$md' && grep -q '^- \*\*From:\*\* Ana Example' '$md'"
check "  the HTML body is reduced to text (style dropped)" bash -c "grep -q 'Hello Bo' '$md' && ! grep -q 'p{}' '$md' && ! grep -q '<p>' '$md'"
check "  attachments are listed, not opened" grep -q 'data.bin (application/octet-stream, 5 bytes)' "$md"
check "  the planted secret is masked" bash -c "grep -q 'ghp_\*\*\*' '$md' && ! grep -qF '$SECRET' '$md'"
if [[ -n "$REAL_PDFTOTEXT" ]]; then
  ln -sf "$REAL_PDFTOTEXT" "$FAKEBIN/pdftotext"
  md="$("$TOMD" "$T/fix/text.pdf" 2>/dev/null)"
  check "a text PDF without MarkItDown → pdftotext, after saying MarkItDown is missing" bash -c "
    [ \"\$(jq -r .engine '$(dirname "$md")/meta.json')\" = pdftotext ] && jq -e '.tried[0] | startswith(\"markitdown: not installed\")' '$(dirname "$md")/meta.json'"
  check "  the planted secret is masked" bash -c "grep -q 'ghp_\*\*\*' '$md' && ! grep -qF '$SECRET' '$md'"
  check "a scanned PDF with no OCR engine fails, saying Docling is needed" bash -c "
    ! '$TOMD' '$T/fix/scan.pdf' 2>'$T/err' && grep -q 'docling: not installed (ws-tools install docling)' '$T/err' && grep -q 'a scan needs OCR' '$T/err'"
fi
# A real MarkItDown and openpyxl, when this machine has them (the kit's pinned venv): an xlsx made here.
RMD="$REAL_HOME/.local/share/ws-kit/venv/markitdown"
if [[ -x "$RMD/bin/markitdown" ]] && "$RMD/bin/python" -I -c 'import openpyxl' 2>/dev/null; then
  "$RMD/bin/python" -I - "$T/fix/s.xlsx" "$SECRET" <<'EOF'
import sys, openpyxl
wb = openpyxl.Workbook(); ws = wb.active
for row in (("Region", "Units", "Note"), ("North", 120, "key " + sys.argv[2]), ("South", 98, "-")):
    ws.append(row)
wb.save(sys.argv[1])
EOF
  mkdir -p "$V"; ln -sfn "$RMD" "$V/markitdown"
  md="$("$TOMD" "$T/fix/s.xlsx" 2>/dev/null)"
  check "xlsx → converted by the pinned MarkItDown, as a table" bash -c "
    [ \"\$(jq -r .engine '$(dirname "$md")/meta.json')\" = markitdown ] && grep -q '| Region' '$md'"
  check "  the planted secret is masked" bash -c "grep -q 'ghp_\*\*\*' '$md' && ! grep -qF '$SECRET' '$md'"
else
  skip "xlsx through MarkItDown (no pinned MarkItDown with openpyxl here: ws-tools install markitdown)"
fi
check "the raw secret is nowhere in the cache" not grep -rqF "$SECRET" "$CACHE"
check "the cache is private (0700)" test "$(stat -c %a "$CACHE")" = 700
unfake

echo "3) the jail"
fake_all
md="$("$TOMD" "$T/fix/f.xlsx" 2>/dev/null)"
check "every engine ran through ws-mcp-jail --name tomd --no-net" bash -c "
  [ -s '$JAIL_LOG' ] && ! grep -v -- '^--name tomd --no-net ' '$JAIL_LOG' | grep -q ."
check "  never with --net" not grep -q -- '--net ' "$JAIL_LOG"
check "  the input folder read-only, only the work folder writable" bash -c "
  grep -qE -- '--ro $CACHE/\.work\.[^/]+/in --rw $CACHE/\.work\.[^/]+/out ' '$JAIL_LOG' && [ \"\$(grep -o -- '--rw ' '$JAIL_LOG' | wc -l)\" = \"\$(wc -l < '$JAIL_LOG')\" ]"
check "  through ws_tomd.py (fresh working folder, scrubbed environment, hubs offline)" grep -q -- "-I $L/ws_tomd.py run markitdown " "$JAIL_LOG"
check "  what was converted is a copy of the input, not the file itself" not grep -qF "$T/fix/f.xlsx" "$JAIL_LOG"
check "Docling gets its models read-only" bash -c "
  FAKE_MARKITDOWN=fail '$TOMD' '$T/fix/f.pptx' >/dev/null 2>&1; grep -q -- \"run docling\" '$JAIL_LOG' && grep -q -- \"--ro $HOME/.local/share/ws-kit/docling-models\" '$JAIL_LOG'"
rm -rf "$CACHE"
check "a jail that cannot run stops the conversion (exit 3, fail closed)" bash -c "
  : > '$FAKE_LOG'; FAKE_PROBE=1 '$TOMD' '$T/fix/f.docx' >/dev/null 2>'$T/err'; [ \$? = 3 ] && grep -q 'no engine runs without it' '$T/err' && [ ! -s '$FAKE_LOG' ]"
check "  and leaves nothing in the cache" test -z "$(find "$CACHE" -name '*.md' 2>/dev/null)"
check "a missing jail stops it too" bash -c "
  mv '$B/ws-mcp-jail' '$T/jail.bak'; ! '$TOMD' '$T/fix/f.docx' >/dev/null 2>'$T/err'; rc=\$?; mv '$T/jail.bak' '$B/ws-mcp-jail'; grep -q 'no engine runs outside the jail' '$T/err'"
# Live: the real ws-mcp-jail, where bubblewrap can create namespaces (not inside another sandbox).
if bash "$ROOT/files/home/.local/bin/ws-mcp-jail" --probe 2>/dev/null; then
  cp "$B/ws-mcp-jail" "$T/fake-jail"; cp "$ROOT/files/home/.local/bin/ws-mcp-jail" "$B/ws-mcp-jail"
  cp "$ROOT/files/home/.local/lib/ws-credential-paths.txt" "$L/" 2>/dev/null
  mkdir -p "$HOME/.ssh"; echo "PRIVATE-KEY-FIXTURE" > "$HOME/.ssh/id_test"
  # An engine that reports what it could reach: the network, ~/.ssh, a write outside its work folder.
  mkdir -p "$V/markitdown/bin"; rm -f "$V/markitdown/bin/markitdown"
  cat > "$V/markitdown/bin/markitdown" <<EOF
#!/usr/bin/env python3
import socket, sys
r = []
try:
    socket.create_connection(("1.1.1.1", 53), timeout=3); r.append("NET-OPEN")
except OSError:
    r.append("NET-BLOCKED")
try:
    open("$HOME/.ssh/id_test").read(); r.append("SSH-READ")
except OSError:
    r.append("SSH-DENIED")
try:
    open("$T/fix/escape", "w").write("x"); r.append("WROTE-OUTSIDE")
except OSError:
    r.append("NO-WRITE-OUTSIDE")
open(sys.argv[3], "w").write("# probe\n\n" + " ".join(r) + " and some more words to pass the size check\n")
EOF
  chmod 755 "$V/markitdown/bin/markitdown"
  md="$("$TOMD" --engine markitdown "$T/fix/f.xlsx" 2>"$T/err")"
  check "live: the engine has no network in the jail" grep -q NET-BLOCKED "$md"
  check "live: it cannot read ~/.ssh" grep -q SSH-DENIED "$md"
  check "live: it cannot write outside its work folder" bash -c "grep -q NO-WRITE-OUTSIDE '$md' && [ ! -e '$T/fix/escape' ]"
  md="$("$TOMD" "$T/fix/m.eml" 2>/dev/null)"
  check "live: an eml converts inside the real jail" grep -q '^# Quarterly figures' "$md"
  cp "$T/fake-jail" "$B/ws-mcp-jail"
else
  skip "live jail (bubblewrap cannot create namespaces here, e.g. inside another sandbox)"
fi
unfake

echo "4) fallbacks"
fake_all
md="$(FAKE_PANDOC=fail "$TOMD" "$T/fix/f.docx" 2>"$T/err")"
check "pandoc failing → MarkItDown makes the docx" test "$(meta .engine "$md")" = markitdown
check "  meta.json and the .md say why" bash -c "jq -e '.tried == [\"pandoc: failed (exit 3)\"]' '$(dirname "$md")/meta.json' && grep -q 'converted by markitdown (before it: pandoc: failed (exit 3))' '$md'"
check "  and stderr" grep -q 'f.docx → markitdown (pandoc: failed (exit 3))' "$T/err"
md="$(FAKE_MARKITDOWN=empty "$TOMD" "$T/fix/f.pptx" 2>/dev/null)"
check "an engine that writes nothing → the next one (Docling)" bash -c "[ \"\$(jq -r .engine '$(dirname "$md")/meta.json')\" = docling ] && jq -e '.tried[0] == \"markitdown: no text\"' '$(dirname "$md")/meta.json'"
rm -rf "$V/docling" "$HOME/.local/share/ws-kit/docling-models"
check "everything missing or failing fails with each engine's reason" bash -c "
  ! FAKE_MARKITDOWN=fail '$TOMD' '$T/fix/f.msg' >/dev/null 2>'$T/err' && grep -q 'markitdown: failed (exit 3); docling: not installed (ws-tools install docling)' '$T/err'"
fake_venv docling; fake_models
md="$("$TOMD" --engine docling "$T/fix/f.docx" 2>/dev/null)"
check "--engine forces one engine" test "$(meta .engine "$md")" = docling
echo tampered >> "$MODELS/layout/model.safetensors"
check "Docling models that no longer match SHA256SUMS are not used" bash -c "
  ! '$TOMD' --engine docling '$T/fix/f.xlsx' >/dev/null 2>'$T/err' && grep -q 'its models do not match SHA256SUMS' '$T/err'"
check "an unknown --engine is refused" not "$TOMD" --engine word "$T/fix/f.docx"
unfake

echo "5) limits, cache and the screen"
fake_all
head -c $(( 2 * 1024 * 1024 )) /dev/zero > "$T/fix/big.pdf"
check "an input over WS_TOMD_MAX_MB is refused before any engine" bash -c "
  ! WS_TOMD_MAX_MB=1 '$TOMD' '$T/fix/big.pdf' 2>'$T/err' && grep -q 'larger than 1 MB' '$T/err' && [ ! -s '$FAKE_LOG' ]"
s=$SECONDS; md="$(FAKE_PANDOC=sleep WS_TOMD_ENGINE_TIMEOUT=2 "$TOMD" "$T/fix/f.docx" 2>/dev/null)"
check "an engine over WS_TOMD_ENGINE_TIMEOUT is stopped and the next one runs" bash -c "
  [ \"\$(jq -r .engine '$(dirname "$md")/meta.json')\" = markitdown ] && jq -e '.tried[0] == \"pandoc: stopped after 2s (WS_TOMD_ENGINE_TIMEOUT)\"' '$(dirname "$md")/meta.json'"
check "  quickly (no 30 s wait)" test $(( SECONDS - s )) -lt 20
rm -rf "$CACHE"
check "past the whole budget (WS_TOMD_TIMEOUT) the rest is skipped and it fails" bash -c "
  ! FAKE_PANDOC=sleep FAKE_MARKITDOWN=sleep WS_TOMD_TIMEOUT=7 WS_TOMD_ENGINE_TIMEOUT=6 '$TOMD' '$T/fix/f.docx' >/dev/null 2>'$T/err' &&
  grep -q 'budget is spent' '$T/err'"
md="$(FAKE_PANDOC=big WS_TOMD_MAX_OUT_MB=1 "$TOMD" "$T/fix/f.docx" 2>/dev/null)"
check "output over WS_TOMD_MAX_OUT_MB is cut, and says so" bash -c "
  jq -e '.truncated' '$(dirname "$md")/meta.json' && grep -q 'cut at 1048576 bytes' '$md' && [ \$(stat -c %s '$md') -lt 1100000 ]"
rm -rf "$CACHE"; : > "$FAKE_LOG"
md="$("$TOMD" "$T/fix/f.csv" 2>/dev/null)"; n="$(wc -l < "$FAKE_LOG")"
md2="$("$TOMD" "$T/fix/f.csv" 2>/dev/null)"
check "a second read is a cache hit: same file, no engine run" bash -c "[ '$md' = '$md2' ] && [ \"\$(wc -l < '$FAKE_LOG')\" = '$n' ]"
rm "$FAKEBIN/pandoc"; md3="$("$TOMD" "$T/fix/f.csv" 2>/dev/null)"; ln -sf "$T/fake/engine" "$FAKEBIN/pandoc"
check "installing or removing an engine changes the cache key" test "$md3" != "$md"
old="$CACHE/aaaaaaaaaaaaaaaaaaaaaaaa"; mkdir -p "$old"; touch -d '40 days ago' "$old"
"$TOMD" "$T/fix/f.odt" >/dev/null 2>&1
check "entries unused for 30 days are removed" not test -e "$old"
md="$(FAKE_MARKITDOWN=escape "$TOMD" "$T/fix/f.pptx" 2>/dev/null)"
check "a token the writer escaped (ghp\\_…, as MarkItDown does) is still masked" bash -c "
  grep -q 'ghp_\\*\\*\\*' '$md' && ! grep -q 'Zq' '$md'"
mv "$L/ws-secret-patterns.txt" "$T/patterns.bak"; rm -rf "$CACHE"
check "without the secret pattern list the text is withheld (fail closed)" bash -c "
  ! '$TOMD' '$T/fix/f.docx' >/dev/null 2>'$T/err' && grep -q 'withheld' '$T/err' && [ -z \"\$(find '$CACHE' -name '*.md')\" ]"
mv "$T/patterns.bak" "$L/ws-secret-patterns.txt"
unfake

echo "6) read-convert.sh"
fake_all
hook() { jq -nc --arg f "$1" --arg c "$2" '{hook_event_name: "PreToolUse", tool_name: "Read", tool_input: {file_path: $f, pages: "1"}, cwd: $c}' | bash "$HOOK"; }
out="$(hook "$T/fix/f.docx" "$T")"
check "hands over the .md (updatedInput, pages dropped)" bash -c "jq -e '.hookSpecificOutput.updatedInput | (.file_path | endswith(\".md\")) and (has(\"pages\") | not)' <<<'$out'"
check "  says which engine made it and how many secrets were masked" bash -c "
  jq -e '.hookSpecificOutput.additionalContext | test(\"with pandoc\") and test(\"1 value\\\\(s\\\\) that look like secrets were masked\")' <<<'$out'"
rm -rf "$CACHE"; out="$(FAKE_PANDOC=fail hook "$T/fix/f.docx" "$T")"
check "  names the fallback when there was one" bash -c "jq -e '.hookSpecificOutput.additionalContext | test(\"before it: pandoc: failed\")' <<<'$out'"
out="$(FAKE_PROBE=1 hook "$T/fix/f.rtf" "$T")"
check "a failed conversion denies the read, with the reason" bash -c "
  jq -e '.hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | test(\"jail\"))' <<<'$out'"
mkdir -p "$T/proj"; cp "$T/fix/f.html" "$T/proj/index.html"
check ".html inside the project is source code: read as it is" test -z "$(hook "$T/proj/index.html" "$T/proj")"
out="$(hook "$T/fix/f.html" "$T/proj")"
check ".html outside the project (a saved page) is converted" jq -e '.hookSpecificOutput.updatedInput.file_path | endswith(".md")' <<<"$out"
out="$(hook "$T/fix/m.eml" "$T/proj")$(hook "$T/fix/f.msg" "$T/proj")"
check ".eml and .msg are converted" jq -se 'length == 2 and all(.hookSpecificOutput.updatedInput.file_path | endswith(".md"))' <<<"$out"
check "other files pass untouched" test -z "$(hook "$ROOT/README.md" "$ROOT")"
check "registered for Read in settings.json with a timeout above ws-tomd's budget" jq -e \
  '[.hooks.PreToolUse[] | select(.matcher == "Read") | .hooks[] | select(.command == "~/.claude/hooks/read-convert.sh") | .timeout] == [180]' \
  "$ROOT/files/home/.claude/settings.json"
check "shellcheck ws-tomd and read-convert.sh" shellcheck -S warning "$ROOT/files/home/.local/bin/ws-tomd" "$ROOT/files/home/.claude/hooks/read-convert.sh"
unfake

printf '\n%d ok, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
(( FAIL == 0 ))
