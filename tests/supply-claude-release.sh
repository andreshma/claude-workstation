#!/usr/bin/env bash
#
# tests/supply-claude-release.sh — Claude Code's own updates (review 360, D-04), offline, with fixtures:
#   channel     the managed drop-in pins the stable release channel and a minimum version; ws-audit warns without them
#   manifest    ws-audit's claude_release() trusts a release manifest only when its detached GPG signature is good and
#               made by the pinned key, and passes only when the installed binary's sha256 is the manifest's checksum
#               for its version and platform: a good signature passes; a manifest changed after signing, one signed by
#               another key, a key file carrying a second key and a checksum mismatch fail; no network only warns
#   the pin     the kit's key file is the key whose fingerprint ws-audit pins (the one code.claude.com publishes)
# Fixtures: a throwaway signing key and manifests served as file:// (the real ones need the network).
#
# Usage: bash tests/supply-claude-release.sh      (exit 0 = all OK; needs gpg and python3)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }
command -v gpg >/dev/null || { echo "  skip: gpg missing"; exit 0; }
A="$ROOT/files/home/.local/bin/ws-audit" M="$ROOT/files/etc/claude-code/managed-settings.json"
export HOME="$T/home"; mkdir -p "$HOME"

echo "1) the release channel"
check "the managed drop-in pins the stable channel" jq -e '.autoUpdatesChannel == "stable"' "$M"
check "  and a minimum version (no downgrade when switching to stable)" jq -e '.minimumVersion | test("^[0-9]+\\.[0-9]+\\.[0-9]+$")' "$M"

# claude_release() / managed_settings() called directly, results printed one per line (status TAB check TAB detail).
audit() {
  python3 -I - "$A" "$@" <<'EOF'
import importlib.machinery, importlib.util, sys
from pathlib import Path
loader = importlib.machinery.SourceFileLoader("ws_audit", sys.argv[1])
spec = importlib.util.spec_from_loader("ws_audit", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
fn, *a = sys.argv[2:]
if fn == "managed":
    m.managed_settings(Path(a[0]))
else:
    binary, base, key, fpr = a
    m.claude_release(Path(binary), base=base, key=Path(key), fpr=fpr, platform="linux-x64")
for r in m.R:
    print("\t".join((r["status"], r["what"], r["detail"])))
EOF
}
mkdir -p "$T/etc/managed-settings.d"; cp "$M" "$T/etc/managed-settings.d/50-ws-kit.json"
check "ws-audit reports the stable channel of the drop-in" bash -c "$(declare -f audit); A='$A'; audit managed '$T/etc' | grep -q \$'^ok\tClaude Code updates: stable channel'"
jq 'del(.autoUpdatesChannel)' "$M" > "$T/etc/managed-settings.d/50-ws-kit.json"
check "  and warns when the drop-in lacks it" bash -c "$(declare -f audit); A='$A'; audit managed '$T/etc' | grep -q \$'^warn\tClaude Code updates'"

echo "2) the signed release manifest"
export GNUPGHOME="$T/gpg"; mkdir -p "$GNUPGHOME"; chmod 700 "$GNUPGHOME"
for who in release other; do
  gpg --batch --passphrase '' --quick-gen-key "$who <$who@example.invalid>" ed25519 sign never >/dev/null 2>&1
  gpg --batch --armor --export "$who@example.invalid" > "$T/$who.asc"
done
FPR="$(gpg --batch --with-colons --fingerprint release@example.invalid | awk -F: '$1 == "fpr" { print $10; exit }')"
V=2.1.999 R="$T/releases"; mkdir -p "$R/$V" "$T/bin"
printf 'the genuine claude binary\n' > "$T/bin/$V"
manifest() {   # manifest <sha256> <signer> — writes the manifest of $V and its detached signature
  jq -n --arg v "$V" --arg c "$1" '{version: $v, platforms: {"linux-x64": {binary: "claude", checksum: $c, size: 1},
    "darwin-arm64": {binary: "claude", checksum: ("0" * 64), size: 1}}}' > "$R/$V/manifest.json"
  rm -f "$R/$V/manifest.json.sig"
  gpg --batch --local-user "$2@example.invalid" --detach-sign -o "$R/$V/manifest.json.sig" "$R/$V/manifest.json"
}
run() { audit release "$T/bin/$V" "file://$R" "$1" "$FPR" > "$T/out" 2>&1; grep -q "^$2"$'\t''Claude Code binary matches' "$T/out"; }
GOOD="$(sha256sum "$T/bin/$V" | cut -d' ' -f1)"
manifest "$GOOD" release
check "a good signature by the pinned key and a matching checksum pass" run "$T/release.asc" ok
check "  the detail names the version and the platform" grep -q "$V linux-x64" "$T/out"
jq '.platforms["linux-x64"].checksum = ("f" * 64)' "$R/$V/manifest.json" > "$T/m" && cat "$T/m" > "$R/$V/manifest.json"
check "a manifest changed after it was signed (bad signature) fails" run "$T/release.asc" fail
check "  and says the signature does not verify" grep -q 'signature does not verify' "$T/out"
manifest "$GOOD" other
check "a manifest signed by another key fails, even with that key supplied" run "$T/other.asc" fail
check "  (and with the pinned key supplied)" run "$T/release.asc" fail
cat "$T/release.asc" "$T/other.asc" > "$T/both.asc"; manifest "$GOOD" release
check "a key file that carries a second key fails" run "$T/both.asc" fail
manifest "$(printf '%064d' 0 | tr 0 a)" release
check "a binary whose sha256 is not the manifest's checksum fails" run "$T/release.asc" fail
check "  and the detail shows both hashes" grep -q 'is not aaaaaaaa' "$T/out"
manifest "$GOOD" release; jq '.version = "2.1.998"' "$R/$V/manifest.json" > "$T/m" && cat "$T/m" > "$R/$V/manifest.json"
gpg --batch --yes --local-user release@example.invalid --detach-sign -o "$R/$V/manifest.json.sig" "$R/$V/manifest.json"
check "a signed manifest of another version fails" run "$T/release.asc" fail
check "no manifest to download (offline) only warns" bash -c "$(declare -f audit run); A='$A' T='$T' V='$V' R='$T/none' FPR='$FPR'; run '$T/release.asc' warn"
unset GNUPGHOME

echo "3) the pinned key"
PIN="$(grep -oE '^CLAUDE_RELEASE_KEY_FPR = "[0-9A-F]{40}"' "$A" | cut -d'"' -f2)"
check "ws-audit pins the fingerprint code.claude.com publishes" test "$PIN" = 31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
check "the kit's claude-code.asc is that key, alone" bash -c "
  [ \"\$(GNUPGHOME='$T' gpg --batch --show-keys --with-colons '$ROOT/files/home/.local/lib/ws-keys/claude-code.asc' 2>/dev/null | awk -F: '\$1 == \"pub\" { p = 1; next } p && \$1 == \"fpr\" { print \$10; p = 0 }')\" = '$PIN' ]"
check "install.sh installs it (manifest.txt)" grep -qx '.local/lib/ws-keys/' "$ROOT/manifest.txt"

printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
