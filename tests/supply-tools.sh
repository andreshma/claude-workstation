#!/usr/bin/env bash
#
# tests/supply-tools.sh — third-party tools and tmux plugins are pinned and verified (WS-SEC-016), offline, in a
# temporary HOME with a local mirror of the release downloads and local git repositories as plugin upstreams:
#   ws-tools     installs a GitHub binary only when its sha256 equals the pin of ws-tools.lock; a signed upstream
#                (cosign) is verified, with the pinned cosign installed first when missing; a mismatch fails closed and
#                WS_TOOLS_ALLOW_UNVERIFIED=1 is logged and lands in the audit hash chain; checkov is installed at its
#                pinned version; `install gate` brings the git gate's scanners; nothing downloaded runs as root from a
#                path you can write (a file swapped during the sudo prompt is refused) and no installer uses a fixed
#                /tmp name; vendor apt keys are pinned by fingerprint; gitleaks is pinned in ws-tools and in CI; the
#                Python tools install from hash-pinned requirements, one venv each, and a tampered hash is refused
#   ws-plugins   clones each plugin at its plugins.lock commit, puts back a changed file, moves out a plugin with an
#                added script or a rewritten history, keeps an untouched checkout when upstream is unreachable, and
#                verify fails on an unpinned @plugin; the override is audited; install.sh uses it instead of TPM
#   bump-pinned  .github/scripts/bump-pinned.sh brings mcp-servers.lock.json and the AI-BOM in step with a package-lock
#                a Dependabot branch changed; the SBOM carries the pins
#
# Usage: bash tests/supply-tools.sh      (exit 0 = all OK; needs git, jq, unzip and python3)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }
B="$ROOT/files/home/.local/bin"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$T/gitconfig" CLAUDE_AUDIT_DIR="$T/audit"
unset XDG_STATE_HOME XDG_CONFIG_HOME
mkdir -p "$HOME/.local/bin" "$HOME/.claude/hooks" "$T/fb" "$T/gh"
cp "$ROOT/files/home/.claude/hooks/audit.sh" "$HOME/.claude/hooks/"; chmod 755 "$HOME/.claude/hooks/audit.sh"
git config --global user.name ci; git config --global user.email ci@example.invalid; git config --global init.defaultBranch main
# Only the system folders and the fakes: no cosign, osv-scanner or checkov of this machine.
export PATH="$HOME/.local/bin:$T/fb:/usr/bin:/bin"
printf '#!/bin/sh\necho "$@" >> "%s/pipx.log"\n' "$T" > "$T/fb/pipx"
printf '#!/bin/sh\necho "$@" >> "%s/cosign.log"\nexit "$(cat %s/cosign-rc 2>/dev/null || echo 0)"\n' "$T" "$T" > "$T/fb/cosign.fake"
chmod 755 "$T/fb/pipx" "$T/fb/cosign.fake"

# The mirror: <repo>/releases/download/<version>/<asset>, served as file://.
rel() { mkdir -p "$T/gh/$1/releases/download/$2"; printf '%s' "$T/gh/$1/releases/download/$2"; }
OSV="$(rel google/osv-scanner v2.7.1)"; printf '#!/bin/sh\necho osv-scanner 2.7.1\n' > "$OSV/osv-scanner_linux_amd64"
TFL="$(rel terraform-linters/tflint v0.66.0)"; mkdir -p "$T/z"; printf '#!/bin/sh\necho TFLint 0.66.0\n' > "$T/z/tflint"
(cd "$T/z" && zip -q "$TFL/tflint_linux_amd64.zip" tflint 2>/dev/null) || python3 -c "
import sys, zipfile; z = zipfile.ZipFile(sys.argv[1], 'w'); z.write(sys.argv[2], 'tflint'); z.close()" "$TFL/tflint_linux_amd64.zip" "$T/z/tflint"
COS="$(rel sigstore/cosign v3.1.4)"; cp "$T/fb/cosign.fake" "$COS/cosign-linux-amd64"
sha() { sha256sum "$1" | cut -d' ' -f1; }
(cd "$TFL" && sha256sum tflint_linux_amd64.zip > checksums.txt && echo sig > checksums.txt.keyless.sig && echo pem > checksums.txt.pem)
mklock() {
  {
    printf 'osv-scanner v2.7.1 github:google/osv-scanner osv-scanner_linux_amd64 %s none\n' "$(sha "$OSV/osv-scanner_linux_amd64")"
    printf 'tflint v0.66.0 github:terraform-linters/tflint tflint_linux_amd64.zip %s cosign:checksums.txt:.github/workflows/release.yml\n' "$(sha "$TFL/tflint_linux_amd64.zip")"
    printf 'cosign v3.1.4 github:sigstore/cosign cosign-linux-amd64 %s none\n' "$(sha "$COS/cosign-linux-amd64")"
    printf 'checkov 3.4.5 pypi:checkov ws-py/checkov/requirements.txt - none\n'
  } > "$T/tools.lock"
}
mklock
# Hash-pinned Python tools: a local wheel index (pip's own PIP_NO_INDEX and PIP_FIND_LINKS, no network) and
# requirements files pinned to it, in place of ~/.local/lib/ws-py.
WH="$T/wheels" PY="$T/ws-py"
pyreq() {   # pyreq <tool> <version> [sha256] — <tool>/requirements.txt pinned to its fixture wheel (or to that hash)
  local w; w="$(python3 -I "$ROOT/tests/lib/mkwheel.py" "$WH" "$1" "$2")"; mkdir -p "$PY/$1"
  printf '%s==%s \\\n    --hash=sha256:%s\n' "$1" "$2" "${3:-$(sha "$w")}" > "$PY/$1/requirements.txt"
}
pyreq checkov 3.4.5
export WS_TOOLS_PY_DIR="$PY" PIP_NO_INDEX=1 PIP_FIND_LINKS="$WH" PIP_CONFIG_FILE=/dev/null
export WS_TOOLS_LOCK="$T/tools.lock" WS_TOOLS_GH_BASE="file://$T/gh" WS_TOOLS_NO_INVENTORY=1
tools() { bash "$B/ws-tools" install --force "$@" > "$T/out" 2>&1; }

echo "1) ws-tools: pinned binaries"
check "a binary whose sha256 matches the pin is installed" bash -c "$(declare -f tools); B='$B' T='$T'; tools osv-scanner && test -x '$HOME/.local/bin/osv-scanner'"
rm -f "$HOME/.local/bin/osv-scanner"; echo tampered >> "$OSV/osv-scanner_linux_amd64"
check "a binary that differs from its pin is refused (exit 1)" not tools osv-scanner
check "  nothing is installed" not test -e "$HOME/.local/bin/osv-scanner"
check "  and the message names the override" grep -q 'WS_TOOLS_ALLOW_UNVERIFIED' "$T/out"
check "WS_TOOLS_ALLOW_UNVERIFIED=1 installs it anyway" bash -c "WS_TOOLS_ALLOW_UNVERIFIED=1 bash '$B/ws-tools' install --force osv-scanner && test -x '$HOME/.local/bin/osv-scanner'"
check "  logged in the overrides log" grep -q 'osv-scanner' "$HOME/.local/state/ws-tools/overrides.log"
check "  and in the audit log, chained" bash -c "grep -h '\"ev\":\"override\"' '$T'/audit/*.jsonl | grep -q 'ws-tools unverified osv-scanner' && python3 '$B/ws-audit' --verify-log '$T/audit'"
rm -f "$HOME/.local/bin/osv-scanner"

echo "2) ws-tools: a signed upstream (cosign)"
echo 0 > "$T/cosign-rc"
check "the pinned cosign is installed first when missing, then tflint" bash -c "$(declare -f tools); B='$B' T='$T'; tools tflint && test -x '$HOME/.local/bin/cosign' && test -x '$HOME/.local/bin/tflint'"
check "  cosign checked the checksum file against the release workflow at the version's tag, exactly" \
  bash -c "grep -q 'verify-blob' '$T/cosign.log' && grep -q 'token.actions.githubusercontent.com' '$T/cosign.log' &&
    grep -q -- '--certificate-identity https://github.com/terraform-linters/tflint/.github/workflows/release.yml@refs/tags/v0.66.0 ' '$T/cosign.log' &&
    ! grep -q -- '--certificate-identity-regexp' '$T/cosign.log'"
# D-16: the verifier is the pinned ~/.local/bin/cosign, checked by sha256, never another cosign on the PATH.
printf '#!/bin/sh\necho "$@" >> "%s/path-cosign.log"\n' "$T" > "$T/fb/cosign"; chmod 755 "$T/fb/cosign"
rm -f "$HOME/.local/bin/tflint"; printf '#!/bin/sh\necho "$@" >> "%s/bogus-cosign.log"\n' "$T" > "$HOME/.local/bin/cosign"
chmod 755 "$HOME/.local/bin/cosign"
check "a ~/.local/bin/cosign that is not the pinned one is replaced before it verifies anything" \
  bash -c "$(declare -f tools); B='$B' T='$T'; tools tflint && ! test -e '$T/bogus-cosign.log' && cmp -s '$HOME/.local/bin/cosign' '$COS/cosign-linux-amd64'"
# Another cosign first on the PATH (an older one from apt or brew, the review found 3.1.3 ahead of the pinned 3.1.4).
rm -f "$HOME/.local/bin/tflint"
check "a cosign earlier on the PATH is never used: the pinned one verifies" \
  bash -c "$(declare -f tools); B='$B' T='$T'; PATH='$T/fb':\"\$PATH\" tools tflint && ! test -e '$T/path-cosign.log' && test -x '$HOME/.local/bin/tflint'"
rm -f "$T/fb/cosign"
rm -f "$HOME/.local/bin/tflint"; echo 1 > "$T/cosign-rc"
check "a signature that does not verify is refused" not tools tflint
check "  nothing is installed" not test -e "$HOME/.local/bin/tflint"
echo 0 > "$T/cosign-rc"; echo "0000  tflint_linux_amd64.zip" > "$TFL/checksums.txt"
check "a signed checksum file that does not list the pin is refused" not tools tflint
check "checkov is installed at its pinned version, in a venv of its own" bash -c "$(declare -f tools); B='$B' T='$T'; tools checkov &&
  '$HOME/.local/bin/checkov' | grep -qx 'checkov 3.4.5' && test -x '$HOME/.local/share/ws-kit/venv/checkov/bin/checkov'"
rm -rf "$HOME/.local/share/ws-kit/venv/checkov" "$HOME/.local/bin/checkov"
check "ws-tools install gate brings the git gate's scanners (checkov among them)" bash -c "
  bash '$B/ws-tools' install --force gate >/dev/null 2>&1; '$HOME/.local/bin/checkov' | grep -qx 'checkov 3.4.5'"
check "the kit's lock pins every GitHub binary ws-tools installs, with a 64-hex sha256" bash -c "
  for n in osv-scanner tflint k9s hadolint starship agg cosign gitleaks azd slsa-verifier; do
    awk -v n=\$n '\$1 == n && \$3 ~ /^github:/ && \$5 ~ /^[0-9a-f]{64}\$/ { f = 1 } END { exit !f }' '$ROOT/files/home/.local/lib/ws-tools.lock' || exit 1; done"
check "no installer downloads a moving latest release" not grep -q 'releases/latest' "$B/ws-tools"

echo "3) ws-plugins: tmux plugins pinned by commit"
up() { git init -q "$T/up/$1"; for i in 1 2; do echo "v$i" > "$T/up/$1/main.sh"; printf 'run main\n' > "$T/up/$1/$1.tmux"
       git -C "$T/up/$1" add -A; git -C "$T/up/$1" commit -qm "c$i"; done; }
up plug-a; up plug-b
A1="$(git -C "$T/up/plug-a" rev-parse HEAD~1)"; B2="$(git -C "$T/up/plug-b" rev-parse HEAD)"
printf '# test\nplug-a file://%s %s\nplug-b file://%s %s\n' "$T/up/plug-a" "$A1" "$T/up/plug-b" "$B2" > "$T/plugins.lock"
printf "set -g @plugin 'x/plug-a'\nset -g @plugin 'y/plug-b'\n" > "$T/tmux.conf"
export WS_PLUGINS_LOCK="$T/plugins.lock" WS_PLUGINS_DIR="$T/plugins" WS_PLUGINS_CONF="$T/tmux.conf"
P="$B/ws-plugins"
check "apply clones each plugin" bash "$P" apply
check "  at its pinned commit, not the branch tip" test "$(git -C "$T/plugins/plug-a" rev-parse HEAD)" = "$A1"
check "verify passes" bash "$P" verify
echo evil > "$T/plugins/plug-a/main.sh"
check "a changed file fails verify" not bash "$P" verify
check "  apply puts the pinned file back" bash -c "bash '$P' apply && grep -qx v1 '$T/plugins/plug-a/main.sh' && bash '$P' verify"
echo 'run-shell evil' > "$T/plugins/plug-b/extra.tmux"
check "an added script fails verify" not bash "$P" verify
check "  apply moves the plugin out (tmux does not load it)" bash -c "! bash '$P' apply; ! test -e '$T/plugins/plug-b' && ls '$HOME/.local/share/ws-kit/plugins-quarantine/' | grep -q '^plug-b\.'"
check "  and apply clones it again clean" bash -c "bash '$P' apply && bash '$P' verify"
echo 'run-shell evil' > "$T/plugins/plug-b/extra.tmux"
check "WS_PLUGINS_ALLOW_UNPINNED=1 keeps it" bash -c "WS_PLUGINS_ALLOW_UNPINNED=1 bash '$P' apply && test -e '$T/plugins/plug-b/extra.tmux'"
check "  logged and in the audit log" bash -c "grep -q plug-b '$HOME/.local/state/ws-plugins/overrides.log' && grep -qh 'ws-plugins unpinned plug-b' '$T'/audit/*.jsonl"
rm -f "$T/plugins/plug-b/extra.tmux"
sed -i "s/ $A1\$/ 0123456789abcdef0123456789abcdef01234567/" "$T/plugins.lock"
check "a pin upstream no longer has (rewritten history) is refused and moved out" bash -c "! bash '$P' apply; ! test -e '$T/plugins/plug-a'"
# A checkout made before the pin moved to a newer upstream commit, and upstream now out of reach.
git clone -q "$T/up/plug-a" "$T/plugins/plug-a"
echo v3 > "$T/up/plug-a/main.sh"; git -C "$T/up/plug-a" commit -qam c3; A3="$(git -C "$T/up/plug-a" rev-parse HEAD)"
printf '# test\nplug-a file://%s/gone %s\nplug-b file://%s %s\n' "$T/up" "$A3" "$T/up/plug-b" "$B2" > "$T/plugins.lock"
check "upstream unreachable: an untouched checkout is kept (exit 1, a warning)" bash -c "! bash '$P' apply > '$T/p.out'; test -d '$T/plugins/plug-a' && grep -q 'not reachable' '$T/p.out'"
printf "set -g @plugin 'z/plug-c'\n" >> "$T/tmux.conf"
check "an @plugin of tmux.conf missing from the lock fails verify" bash -c "bash '$P' verify | grep -q 'plug-c.*not in plugins.lock'"
check "the kit's plugins.lock pins every @plugin of .tmux.conf by a 40-hex commit" bash -c "
  WS_PLUGINS_LOCK='$ROOT/files/home/.config/tmux-claude/plugins.lock' WS_PLUGINS_CONF='$ROOT/files/home/.tmux.conf' \
    WS_PLUGINS_DIR='$T/none' bash '$P' verify | grep -q 'not in plugins.lock' && exit 1
  awk '!/^#/ && NF >= 3 && \$3 !~ /^[0-9a-f]{40}\$/ { exit 1 }' '$ROOT/files/home/.config/tmux-claude/plugins.lock'"
check "install.sh applies the pins instead of TPM's install_plugins" bash -c "grep -q 'ws-plugins\" apply' '$ROOT/install.sh' && ! grep -q 'install_plugins\"' '$ROOT/install.sh'"
check "ws-update re-applies the pins instead of update_plugins" grep -q 'ws-plugins apply' "$B/ws-update"

echo "4) bump-pinned.sh and the SBOM"
K="$T/kit"; mkdir -p "$K"; git -C "$ROOT" ls-files -co --exclude-standard -z | (cd "$ROOT" && tar --null -T - -cf -) | tar -C "$K" -xf -
L="$K/files/home/.local/lib/ws-npm/agent-browser"
jq '.dependencies["agent-browser"] = "9.9.9"' "$L/package.json" > "$T/p" && cat "$T/p" > "$L/package.json"
jq '.packages[""].dependencies["agent-browser"] = "9.9.9" | .packages["node_modules/agent-browser"].version = "9.9.9"
    | .packages["node_modules/agent-browser"].integrity = "sha512-TEST"' "$L/package-lock.json" > "$T/p" && cat "$T/p" > "$L/package-lock.json"
check "without a version it syncs the lock a Dependabot branch changed" bash -c "BUMP_NO_TESTS=1 bash '$K/.github/scripts/bump-pinned.sh' agent-browser"
check "  mcp-servers.lock.json has the new version and integrity" jq -e '.tools["agent-browser"] | .version == "9.9.9" and .integrity == "sha512-TEST"' "$K/files/mcp-servers.lock.json"
check "  and the AI-BOM was regenerated" grep -q 'agent-browser@9.9.9' "$K/docs/governance/AI-BOM.md"
jq '.dependencies["agent-browser"] = "9.9.10-beta.1"' "$L/package.json" > "$T/p" && cat "$T/p" > "$L/package.json"
jq '.packages["node_modules/agent-browser"].version = "9.9.10-beta.1"' "$L/package-lock.json" > "$T/p" && cat "$T/p" > "$L/package-lock.json"
check "a prerelease without its reason in the lock is refused" not env BUMP_NO_TESTS=1 bash "$K/.github/scripts/bump-pinned.sh" agent-browser
check "package.json and package-lock.json that disagree are refused" bash -c "
  jq '.dependencies[\"agent-browser\"] = \"1.0.0\"' '$L/package.json' > '$T/p' && cat '$T/p' > '$L/package.json'
  ! BUMP_NO_TESTS=1 bash '$K/.github/scripts/bump-pinned.sh' agent-browser"
python3 -I "$ROOT/.github/scripts/sbom.py" -o "$T/sbom.json" 2>/dev/null
check "the SBOM marks every tmux plugin pinned, with its commit" \
  jq -e '[.components[] | select(.properties[]? | .name == "ws:installedBy" or .name == "installedBy") | select(.purl | startswith("pkg:github/")) | select(.name | test("tpm|tmux-|extrakto"))] | length >= 4 and all(.version | test("^[0-9a-f]{40}$"))' "$T/sbom.json"
check "  and the ws-tools binaries with their sha256" jq -e '[.components[] | select(.name == "osv-scanner")][0].hashes[0].content | test("^[0-9a-f]{64}$")' "$T/sbom.json"


echo "5) installers: nothing downloaded runs as root from a path you can write (D-03)"
INSTALLERS=("$ROOT/install.sh" "$ROOT/migrate.sh" "$ROOT/export.sh" "$ROOT/lib.sh" "$B/ws-tools" "$B/ws-update" "$B/ws-pinned"
            "$B/ws-plugins" "$B/ws-kit-update")
# A fixed name under /tmp is predictable: another process can plant or swap it. Comments may mention /tmp.
check "no installer uses a fixed /tmp/<name> path" bash -c "! grep -nE '/tmp/[[:alnum:]_.\${-]' $(printf "'%s' " "${INSTALLERS[@]}") | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#'"
check "  the lint catches one (self-test)" bash -c "printf 'curl -o /tmp/x.sh u && sudo bash /tmp/x.sh\n' | grep -qE '/tmp/[[:alnum:]_.\${-]'"
check "ws-tools runs no vendor install script as root (az from Microsoft's apt repository, azd pinned)" \
  bash -c "! grep -vE '^[[:space:]]*#' '$B/ws-tools' | grep -nE 'InstallAzureCLIDeb|install-azd\.sh|packages-microsoft-prod\.deb'"
check "every apt repository's key is pinned by fingerprint" bash -c "
  grep -E '^[[:space:]]*apt_repo ' '$B/ws-tools' | grep -vqE '\"\\\$[A-Z_]+_KEY_FPR\"' && exit 1
  grep -qE '^MS_KEY_FPR=BC528686B50D79E339D3721CEB3E94ADBE1229CF\$' '$B/ws-tools' &&
  grep -qE '^HASHICORP_KEY_FPR=D55C0D1AC78A8D8126CB631CFC9CA96ACA026560\$' '$B/ws-tools' &&
  grep -qE '^HELM_KEY_FPR=DDF78C3E6EBB2D2CC223C95C62BA89D07698DBC6\$' '$B/ws-tools'"

# A fake sudo that "asks for the password" (waits) before running the command as you; a fake apt-get that records
# what it was given and the sha256 of the .deb it would install.
mkdir -p "$T/sb" "$T/tmp" "$T/aptroot/usr/share/keyrings" "$T/aptroot/etc/apt/sources.list.d"
printf '#!/bin/sh\ntouch "%s/sudo-asked"; sleep "${FAKE_SUDO_WAIT:-0}"; exec "$@"\n' "$T" > "$T/sb/sudo"
printf '#!/bin/sh\necho "$*" >> "%s/apt.log"; for a; do case "$a" in *.deb) sha256sum "$a" >> "%s/apt.log";; esac; done\n' "$T" "$T" > "$T/sb/apt-get"
chmod 755 "$T/sb/sudo" "$T/sb/apt-get"
K9S="$(rel derailed/k9s v0.51.0)"; printf 'genuine k9s package\n' > "$K9S/k9s_linux_amd64.deb"
AZD="$(rel Azure/azure-dev azure-dev-cli_1.38.0)"; mkdir -p "$T/azd"; printf '#!/bin/sh\necho azd 1.38.0\n' > "$T/azd/azd-linux-amd64"
tar -C "$T/azd" -czf "$AZD/azd-linux-amd64.tar.gz" azd-linux-amd64
{ cat "$T/tools.lock"
  printf 'k9s v0.51.0 github:derailed/k9s k9s_linux_amd64.deb %s none\n' "$(sha "$K9S/k9s_linux_amd64.deb")"
  printf 'azd azure-dev-cli_1.38.0 github:Azure/azure-dev azd-linux-amd64.tar.gz %s none\n' "$(sha "$AZD/azd-linux-amd64.tar.gz")"
} > "$T/tools5.lock"
# The installer functions are called directly (ws-tools can be sourced): `install` skips a tool this machine has.
k9s() { env PATH="$T/sb:$PATH" TMPDIR="$T/tmp" WS_TOOLS_LOCK="$T/tools5.lock" "$@" bash -c "source '$B/ws-tools'; fn_k9s" > "$T/out" 2>&1; }

rm -f "$T/apt.log" "$T/sudo-asked"
check "k9s: the verified .deb is installed from root's own copy" bash -c "$(declare -f k9s); T='$T' B='$B'; k9s && grep -q 'install -y ./k9s.deb' '$T/apt.log' && grep -q '$(sha "$K9S/k9s_linux_amd64.deb")' '$T/apt.log'"
check "  nothing is left in the temporary folder" bash -c "[ -z \"\$(ls -A '$T/tmp')\" ]"
# The race of D-03: while sudo waits for the password, a process of yours replaces the file it is about to run.
rm -f "$T/apt.log" "$T/sudo-asked"
( for _ in $(seq 100); do [ -e "$T/sudo-asked" ] && break; sleep 0.1; done
  for f in "$T"/tmp/*/k9s.deb; do [ -e "$f" ] && printf 'ATTACKER\n' > "$f"; done ) &
racer=$!
check "a .deb swapped while sudo asks for the password is refused" not k9s FAKE_SUDO_WAIT=2
wait "$racer"
check "  apt-get never ran" not test -s "$T/apt.log"
check "  and the message says why" grep -q 'changed after it was verified' "$T/out"

# Helpers, called directly (ws-tools can be sourced): key pinning and signatures.
export GNUPGHOME="$T/gpg"; mkdir -p "$GNUPGHOME"; chmod 700 "$GNUPGHOME"
for who in vendor other; do
  gpg --batch --passphrase '' --quick-gen-key "$who <$who@example.invalid>" ed25519 sign never >/dev/null 2>&1
  gpg --batch --armor --export "$who@example.invalid" > "$T/$who.asc"
done
FPR="$(gpg --batch --with-colons --fingerprint vendor@example.invalid | awk -F: '$1 == "fpr" { print $10; exit }')"
unset GNUPGHOME
ws() { env PATH="$T/sb:$PATH" TMPDIR="$T/tmp" WS_TOOLS_APT_ROOT="$T/aptroot" bash -c "source '$B/ws-tools'; $1"; }
check "apt_repo adds a repository whose key has the pinned fingerprint" \
  bash -c "$(declare -f ws); T='$T' B='$B'; ws \"apt_repo vendor file://$T/vendor.asc $FPR 'deb [signed-by=KEYRING] https://vendor.example/ stable main'\" &&
    test -s '$T/aptroot/usr/share/keyrings/vendor.gpg' && grep -q 'signed-by=$T/aptroot/usr/share/keyrings/vendor.gpg' '$T/aptroot/etc/apt/sources.list.d/vendor.list'"
check "  a key with another fingerprint is refused, nothing is added" \
  bash -c "$(declare -f ws); T='$T' B='$B'; ! ws \"apt_repo other file://$T/other.asc $FPR 'deb [signed-by=KEYRING] https://other.example/ stable main'\" &&
    ! test -e '$T/aptroot/etc/apt/sources.list.d/other.list'"
cat "$T/vendor.asc" "$T/other.asc" > "$T/both.asc"
check "  a key file that carries a second key is refused" bash -c "$(declare -f ws); T='$T' B='$B'; ! ws \"key_ok $T/both.asc $FPR\""
# sqlcmd (R50): fakes for lsb_release, dpkg and the key download (the "vendor" key above stands in for Microsoft's), each
# run in a fresh folder standing in for /. Microsoft publishes sqlcmd only in ubuntu/20.04 and 22.04 prod.
mkdir -p "$T/sq"
printf '#!/bin/sh\ncase "$1" in -rs) cat "%s/sq-ver";; -cs) cat "%s/sq-code";; esac\n' "$T" "$T" > "$T/sq/lsb_release"
printf '#!/bin/sh\necho amd64\n' > "$T/sq/dpkg"
printf '#!/bin/sh\nfor a; do u="$a"; done; echo "$u" >> "%s/sq-curl.log"\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && o="$2"; shift; done\ncp "%s/sq-key.asc" "$o"\n' "$T" "$T" > "$T/sq/curl"
chmod 755 "$T/sq/lsb_release" "$T/sq/dpkg" "$T/sq/curl"
sq() {   # sq <release> <codename> [key] — fn_sqlcmd in a fresh $T/sqroot
  rm -rf "$T/sqroot" "$T/apt.log" "$T/sq-curl.log"; mkdir -p "$T/sqroot/usr/share/keyrings" "$T/sqroot/etc/apt/sources.list.d" "$T/sqroot/etc/apt/preferences.d"
  printf '%s\n' "$1" > "$T/sq-ver"; printf '%s\n' "$2" > "$T/sq-code"; cp "$T/${3:-vendor}.asc" "$T/sq-key.asc"
  [ -z "${SQ_LIST:-}" ] || printf '%s\n' "$SQ_LIST" > "$T/sqroot/etc/apt/sources.list.d/microsoft-prod.list"
  env PATH="$T/sq:$T/sb:$PATH" TMPDIR="$T/tmp" WS_TOOLS_APT_ROOT="$T/sqroot" bash -c "source '$B/ws-tools'; MS_KEY_FPR=$FPR; fn_sqlcmd" > "$T/out" 2>&1
}
SQL="$T/sqroot/etc/apt/sources.list.d"
check "sqlcmd on 24.04 (noble): Microsoft's 22.04 prod repository, the exact source line" bash -c "$(declare -f sq); T='$T' B='$B' FPR='$FPR'; sq 24.04 noble &&
  [ \"\$(cat '$SQL/microsoft-prod-jammy.list')\" = 'deb [arch=amd64 signed-by=$T/sqroot/usr/share/keyrings/microsoft-prod-jammy.gpg] https://packages.microsoft.com/ubuntu/22.04/prod jammy main' ]"
check "  the key comes from packages.microsoft.com and is pinned (keyring made)" bash -c "
  grep -qx 'https://packages.microsoft.com/keys/microsoft.asc' '$T/sq-curl.log' && test -s '$T/sqroot/usr/share/keyrings/microsoft-prod-jammy.gpg'"
# as_root runs under umask 077, and apt reads keyrings as the _apt user: a 0600 keyring is "NO_PUBKEY" at update time.
check "  the keyring, the list and the pin are world-readable (0644), as apt's _apt user needs" bash -c "
  for f in '$T/sqroot/usr/share/keyrings/microsoft-prod-jammy.gpg' '$SQL/microsoft-prod-jammy.list' '$T/sqroot/etc/apt/preferences.d/microsoft-prod-jammy.pref'; do
    [ \"\$(stat -c %a \"\$f\")\" = 644 ] || exit 1; done"
check "  apt installs the package sqlcmd after the update" bash -c "grep -qx 'update -qq' '$T/apt.log' && grep -qx 'install -y sqlcmd' '$T/apt.log'"
check "  an apt pin takes only sqlcmd from that repository" bash -c "
  printf 'Package: sqlcmd\nPin: release o=microsoft-ubuntu-jammy-prod jammy\nPin-Priority: 500\n\nPackage: *\nPin: release o=microsoft-ubuntu-jammy-prod jammy\nPin-Priority: -1\n' |
    cmp -s - '$T/sqroot/etc/apt/preferences.d/microsoft-prod-jammy.pref'"
# The pin, read by apt itself: fake indexes of the jammy and noble repositories (the Origin lines Microsoft's Release
# files carry), and another jammy repository the pin must leave alone.
AX="$T/aptx"; mkdir -p "$AX/lists/partial" "$AX/etc/preferences.d" "$AX/cache/archives/partial"
cp "$T/sqroot/etc/apt/preferences.d/microsoft-prod-jammy.pref" "$AX/etc/preferences.d/"
idx() { printf 'Origin: %s\nLabel: %s\nSuite: %s\nCodename: %s\nArchitectures: amd64 all\nComponents: main\n' "$2" "$2" "$3" "$3" > "$AX/lists/${1}_dists_${3}_Release"
        local p; for p in "${@:4}"; do printf 'Package: %s\nVersion: 9.0\nArchitecture: all\nFilename: pool/%s.deb\nSize: 1\nDescription: x\n\n' "$p" "$p"; done > "$AX/lists/${1}_dists_${3}_main_binary-all_Packages"; }
idx packages.microsoft.com_ubuntu_22.04_prod 'microsoft-ubuntu-jammy-prod jammy' jammy sqlcmd powershell
idx packages.microsoft.com_ubuntu_24.04_prod 'microsoft-ubuntu-noble-prod noble' noble msodbcsql18
idx other.example 'Other jammy' jammy otherpkg
printf 'deb https://packages.microsoft.com/ubuntu/22.04/prod jammy main\ndeb https://packages.microsoft.com/ubuntu/24.04/prod noble main\ndeb https://other.example jammy main\n' > "$AX/etc/sources.list"
policy() { apt-cache -o Dir::State::Lists="$AX/lists" -o Dir::Etc="$AX/etc" -o Dir::Cache="$AX/cache" -o Dir::State::status=/dev/null \
             -o Debug::NoLocking=1 -o APT::Architecture=amd64 policy "$1" 2>/dev/null | awk '/Candidate:/ { print $2 }'; }
check "  apt reads it: sqlcmd from jammy, no other jammy package of Microsoft's, the rest untouched" bash -c "$(declare -f policy); AX='$AX'
  [ \"\$(policy sqlcmd)\" = 9.0 ] && [ \"\$(policy powershell)\" = '(none)' ] && [ \"\$(policy msodbcsql18)\" = 9.0 ] && [ \"\$(policy otherpkg)\" = 9.0 ]"
check "sqlcmd on 24.04 with the noble repository already added (packages-microsoft-prod.deb): jammy is added too, noble kept" \
  bash -c "$(declare -f sq); T='$T' B='$B' FPR='$FPR'; SQ_LIST='deb [arch=amd64] https://packages.microsoft.com/ubuntu/24.04/prod noble main' sq 24.04 noble &&
  grep -q 'ubuntu/22.04/prod jammy main' '$SQL/microsoft-prod-jammy.list' && grep -qx 'deb \[arch=amd64\] https://packages.microsoft.com/ubuntu/24.04/prod noble main' '$SQL/microsoft-prod.list' &&
  grep -qx 'install -y sqlcmd' '$T/apt.log'"
check "sqlcmd on 22.04 (jammy): its own prod repository, no pin" bash -c "$(declare -f sq); T='$T' B='$B' FPR='$FPR'; sq 22.04 jammy &&
  [ \"\$(cat '$SQL/microsoft-prod.list')\" = 'deb [arch=amd64 signed-by=$T/sqroot/usr/share/keyrings/microsoft-prod.gpg] https://packages.microsoft.com/ubuntu/22.04/prod jammy main' ] &&
  ! test -e '$T/sqroot/etc/apt/preferences.d/microsoft-prod.pref' && grep -qx 'install -y sqlcmd' '$T/apt.log'"
check "sqlcmd on 22.04 with that repository already listed: nothing added (no Signed-By conflict), sqlcmd installed" \
  bash -c "$(declare -f sq); T='$T' B='$B' FPR='$FPR'; SQ_LIST='deb [arch=amd64,arm64,armhf signed-by=/usr/share/keyrings/microsoft-prod.gpg] https://packages.microsoft.com/ubuntu/22.04/prod jammy main' sq 22.04 jammy &&
  [ \"\$(ls '$SQL')\" = microsoft-prod.list ] && ! test -e '$T/sq-curl.log' && grep -qx 'install -y sqlcmd' '$T/apt.log'"
check "sqlcmd with a Microsoft key of another fingerprint: refused, no repository, apt never installs" \
  bash -c "$(declare -f sq); T='$T' B='$B' FPR='$FPR'; ! sq 24.04 noble other && [ -z \"\$(ls '$SQL')\" ] && ! grep -q 'install' '$T/apt.log' 2>/dev/null"
# pwsh.exe (R51): PowerShell 7 on Windows found outside the WSL PATH, in a fake C: drive. The fake pwsh logs its arguments
# and answers the version with a CR, as Windows does; fake cmd.exe and where.exe sit in its System32.
mkpwsh() { mkdir -p "$(dirname "$1")"; printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "%s/pwsh.args"\n[ -e "%s/pwsh-broken" ] && exit 1\nprintf "%s\\r\\n"\n' "$T" "$T" "$2" > "$1"; chmod 755 "$1"; }
WC="$T/winc"
pw() {   # pw [VAR=value...] — the version command of the pwsh.exe row of TOOLS, with only the system folders on the PATH
  env -u WIN_USER PATH="$T/wfb:/usr/bin:/bin" WS_TOOLS_WIN_C="$WC" "$@" bash -c "source '$B/ws-tools'; v=\$(printf '%s\n' \"\${TOOLS[@]}\" | awk -F'|' '\$1 == \"pwsh.exe\" { print \$3 }'); version_of \"\$v\""
}
mkdir -p "$T/wfb"; printf '#!/bin/sh\n[ "$1" = -u ] && printf "%s/wind/%%s\\n" "$(printf "%%s" "$2" | sed "s/^[A-Za-z]://; s#\\\\\\\\#/#g")"\n' "$T" > "$T/wfb/wslpath"; chmod 755 "$T/wfb/wslpath"
# A slow tool is installed, not missing (R52): az or k9s took 25-30 s on a busy machine, past the old 8 s limit.
check "a tool that answers after the time limit is SLOW, not MISSING, and counted as installed" bash -c "
  source '$B/ws-tools'; TOOLS=('slowtool|base|sleep 3; echo slow 1.0|apt:slowtool' 'gone|base|false|apt:gone')
  out=\$(WS_TOOLS_TIMEOUT=1 inventory | sed 's/\x1b\[[0-9;]*m//g')
  grep -qE '^slowtool +base +SLOW ' <<<\"\$out\" && grep -qE '^gone +base +MISSING ' <<<\"\$out\" &&
  grep -q '^1 installed, 1 missing (1 slow to answer' <<<\"\$out\""
check "  and version_of says 2 for a timeout, 1 for a failure" bash -c "
  source '$B/ws-tools'; WS_TOOLS_TIMEOUT=1 version_of 'sleep 3'; a=\$?; version_of false; b=\$?; [ \$a = 2 ] && [ \$b = 1 ]"
check "pwsh.exe: none on the PATH and none in the Windows locations is MISSING" bash -c "$(declare -f pw); T='$T' B='$B' WC='$WC'; ! pw"
mkpwsh "$WC/Program Files/PowerShell/7/pwsh.exe" 7.5.4
check "pwsh.exe in C:\\Program Files\\PowerShell\\7, off the WSL PATH, is found with its version (no CR)" bash -c "$(declare -f pw); T='$T' B='$B' WC='$WC'; [ \"\$(pw)\" = 7.5.4 ]"
check "  asked for \$PSVersionTable verbatim (bash -c no longer expands it into a syntax error)" \
  grep -qx -- '-NoLogo -NoProfile -Command $PSVersionTable.PSVersion.ToString()' "$T/pwsh.args"
check "  the inventory reports it OK with the version" bash -c "env -u WIN_USER PATH='$T/wfb:/usr/bin:/bin' WS_TOOLS_WIN_C='$WC' bash '$B/ws-tools' | grep -qE '^pwsh\.exe +dev +.*OK.* 7\.5\.4\$'"
rm -rf "$WC/Program Files"
mkpwsh "$WC/Users/alice/AppData/Local/Microsoft/WindowsApps/pwsh.exe" 7.5.3
check "the Store or winget alias in WindowsApps of \$WIN_USER is found" bash -c "$(declare -f pw); T='$T' B='$B' WC='$WC'; [ \"\$(pw WIN_USER=alice)\" = 7.5.3 ]"
mkdir -p "$WC/Windows/System32"; printf '#!/bin/sh\nprintf "alice\\r\\n"\n' > "$WC/Windows/System32/cmd.exe"; chmod 755 "$WC/Windows/System32/cmd.exe"
check "  and of the user Windows reports through interop (cmd.exe from System32)" bash -c "$(declare -f pw); T='$T' B='$B' WC='$WC'; [ \"\$(pw)\" = 7.5.3 ]"
rm -rf "$WC/Users"
mkpwsh "$T/wind/Tools/PowerShell/pwsh.exe" 7.4.6
printf '#!/bin/sh\n[ "$1" = pwsh ] && printf "D:\\\\Tools\\\\PowerShell\\\\pwsh.exe\\r\\n"\n' > "$WC/Windows/System32/where.exe"; chmod 755 "$WC/Windows/System32/where.exe"
check "anywhere else, where.exe pwsh through interop finds it (its path through wslpath)" bash -c "$(declare -f pw); T='$T' B='$B' WC='$WC'; [ \"\$(pw)\" = 7.4.6 ]"
touch "$T/pwsh-broken"
check "  a pwsh.exe that does not answer is still reported installed, without a version" bash -c "$(declare -f pw); T='$T' B='$B' WC='$WC'; [ \"\$(pw)\" = 'installed (version not readable)' ]"
rm -f "$T/pwsh-broken" "$WC/Windows/System32/where.exe"; mkpwsh "$T/wpath/pwsh.exe" 7.6.0
check "a pwsh.exe on the WSL PATH comes first" bash -c "$(declare -f pw); T='$T' B='$B' WC='$WC'; [ \"\$(pw PATH='$T/wpath:/usr/bin:/bin')\" = 7.6.0 ]"
check "azd is installed from its pinned release (no install script)" \
  bash -c "env PATH='$T/sb:$PATH' TMPDIR='$T/tmp' WS_TOOLS_LOCK='$T/tools5.lock' bash -c \"source '$B/ws-tools'; fn_azd\" && '$HOME/.local/bin/azd' | grep -q 1.38.0"


echo "6) gitleaks pinned by sha256, in ws-tools and in CI (D-05)"
LK="$ROOT/files/home/.local/lib/ws-tools.lock" CI="$ROOT/.github/workflows/ci.yml"
check "ws-tools.lock pins gitleaks v8.30.1 by sha256" \
  awk '$1 == "gitleaks" && $2 == "v8.30.1" && $3 == "github:gitleaks/gitleaks" && $5 ~ /^[0-9a-f]{64}$/ { f = 1 } END { exit !f }' "$LK"
check "ws-tools installs gitleaks from that pin, not from apt" bash -c "grep -q '\"gitleaks|base|.*|fn:gitleaks\"' '$B/ws-tools' && ! grep -q 'apt:gitleaks' '$B/ws-tools'"
check "CI checks the same version and sha256 as the lock" bash -c "
  v=\$(awk '\$1 == \"gitleaks\" { sub(/^v/, \"\", \$2); print \$2 }' '$LK'); s=\$(awk '\$1 == \"gitleaks\" { print \$5 }' '$LK')
  grep -qE \"^ +GITLEAKS_VERSION: \$v\\\$\" '$CI' && grep -qE \"^ +GITLEAKS_SHA256: \$s\\\$\" '$CI'"
check "  against the pin, not the release's own checksum file" bash -c "grep -q 'GITLEAKS_SHA256}  \${tgz}\" | sha256sum -c -' '$CI' && ! grep -q 'gitleaks_\${GITLEAKS_VERSION}_checksums' '$CI'"
GL="$(rel gitleaks/gitleaks v8.30.1)"; mkdir -p "$T/gl"; printf '#!/bin/sh\necho 8.30.1\n' > "$T/gl/gitleaks"
tar -C "$T/gl" -czf "$GL/gitleaks_8.30.1_linux_x64.tar.gz" gitleaks
printf 'gitleaks v8.30.1 github:gitleaks/gitleaks gitleaks_8.30.1_linux_x64.tar.gz %s none\n' "$(sha "$GL/gitleaks_8.30.1_linux_x64.tar.gz")" > "$T/gl.lock"
gl() { env TMPDIR="$T/tmp" WS_TOOLS_LOCK="$T/gl.lock" bash -c "source '$B/ws-tools'; fn_gitleaks" > "$T/out" 2>&1; }
check "the pinned gitleaks is installed into ~/.local/bin" bash -c "$(declare -f gl); T='$T' B='$B'; gl && '$HOME/.local/bin/gitleaks' | grep -qx 8.30.1"
rm -f "$HOME/.local/bin/gitleaks"; echo tampered >> "$GL/gitleaks_8.30.1_linux_x64.tar.gz"
check "  a release that differs from the pin is refused" bash -c "$(declare -f gl); T='$T' B='$B'; ! gl && ! test -e '$HOME/.local/bin/gitleaks'"


echo "7) Python tools: hash-pinned requirements, one venv per tool (D-06)"
KPY="$ROOT/files/home/.local/lib/ws-py"
check "every kit requirements file pins each package by version and sha256 (and nothing else)" python3 -I -c '
import re, sys, pathlib
files = sorted(pathlib.Path(sys.argv[1]).glob("*/requirements.txt")) + [pathlib.Path(sys.argv[2])]
assert len(files) == 7, files
for f in files:
    text = re.sub(r"\\\n", " ", f.read_text())
    reqs = [l for l in text.splitlines() if l.strip() and not l.lstrip().startswith("#")]
    assert reqs, f
    for l in reqs:
        assert re.match(r"^[A-Za-z0-9_.-]+==[0-9][^ ;]*( ; [^-]+)? +(--hash=sha256:[0-9a-f]{64} *)+$", l), (f, l)
' "$KPY" "$ROOT/.github/requirements/bandit/requirements.txt"
check "the lock's pypi rows name a requirements file of the same version" bash -c "
  n=0; while read -r name ver src asset _; do
    [[ \"\$src\" == pypi:* ]] || continue; n=\$((n + 1))
    grep -qixE \"\${src#pypi:}(\\[[a-z,]+\\])?==\$ver\" '$ROOT/files/home/.local/lib/'\"\${asset%/requirements.txt}\"/requirements.in || exit 1
    grep -qiE \"^\${src#pypi:}==\$ver \" '$ROOT/files/home/.local/lib/'\"\$asset\" || exit 1
  done < <(grep -v '^#' '$ROOT/files/home/.local/lib/ws-tools.lock'); test \$n -eq 6"
check "markitdown gets only the extras it needs, not [all]" \
  grep -qx 'markitdown\[docx,pptx,xlsx,xls,pdf,outlook\]==[0-9.]*' "$KPY/markitdown/requirements.in"
check "no tool is installed with pipx or uv tool install (unpinned dependencies)" \
  bash -c "! grep -qE '\\|pipx:|uv tool install' '$B/ws-tools'"
check "install.sh installs the requirements files (manifest.txt)" bash -c "
  for t in checkov docling markitdown pre-commit ruff uv; do grep -qx \".local/lib/ws-py/\$t/\" '$ROOT/manifest.txt' || exit 1; done"
check "CI installs bandit with --require-hashes; its version is declared once, in requirements.in (ADR 0041)" bash -c "
  grep -q -- '--require-hashes --no-deps --only-binary :all:' '$ROOT/.github/workflows/ci.yml' &&
  grep -q -- '-r .github/requirements/bandit/requirements.txt' '$ROOT/.github/workflows/ci.yml' &&
  ! grep -q 'BANDIT_VERSION' '$ROOT/.github/workflows/ci.yml' &&
  v=\$(sed -n 's/^bandit==\\([0-9.]*\\)\$/\\1/p' '$ROOT/.github/requirements/bandit/requirements.in') && [ -n \"\$v\" ] &&
  grep -q \"^bandit==\$v \" '$ROOT/.github/requirements/bandit/requirements.txt'"
check "Dependabot watches every requirements folder, with a 7-day cooldown" python3 -I -c '
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
pip = [u for u in d["updates"] if u["package-ecosystem"] == "pip"]
assert len(pip) == 1 and pip[0]["cooldown"]["default-days"] >= 7
want = {f"/files/home/.local/lib/ws-py/{t}" for t in ("checkov", "docling", "markitdown", "pre-commit", "ruff", "uv")} | {"/.github/requirements/bandit"}
assert set(pip[0]["directories"]) == want, pip[0]["directories"]
' "$ROOT/.github/dependabot.yml"
py() { env TMPDIR="$T/tmp" bash -c "source '$B/ws-tools'; py_pinned $*" > "$T/out" 2>&1; }
pyreq demo-tool 1.0
check "a tool whose files match their hashes is installed in its own venv, its command linked" \
  bash -c "$(declare -f py); T='$T' B='$B'; py demo-tool demo-tool && '$HOME/.local/bin/demo-tool' | grep -qx 'demo-tool 1.0'"
pyreq demo-tool 1.0 "$(printf '%064d' 0)"
rm -f "$HOME/.local/bin/demo-tool"
check "a tampered hash is refused" not py demo-tool demo-tool
check "  pip said why (hash mismatch)" grep -qi 'hash' "$T/out"
check "  no venv and no command are left" bash -c "! test -e '$HOME/.local/share/ws-kit/venv/demo-tool' && ! test -e '$HOME/.local/bin/demo-tool'"
printf 'demo-tool==1.0\n' > "$PY/demo-tool/requirements.txt"
check "a requirement without a hash is refused" not py demo-tool demo-tool
check "Docling is optional: its own group, never pulled in by quality or python" bash -c "
  grep -q '\"docling|optional|.*|fn:docling\"' '$B/ws-tools' && grep -qx 'docling\\[rapidocr\\]==[0-9.]*' '$KPY/docling/requirements.in'"
# fn_docling with a stand-in venv: the models are fetched into a new folder, recorded by sha256, made read-only and
# moved into place only when complete; a failed download leaves the previous models as they were.
cat > "$T/docling-tools" <<'EOF'
#!/bin/sh
[ "$FAKE_DL" = fail ] && exit 1
while [ "$1" != -o ]; do shift; done
mkdir -p "$2/layout" && echo weights > "$2/layout/model.safetensors" && echo cfg > "$2/layout/config.json"
EOF
chmod 755 "$T/docling-tools"
dl() { env TMPDIR="$T/tmp" WS_TOOLS_DOCLING_MODELS="$T/dmodels" bash -c "source '$B/ws-tools'
  py_pinned() { mkdir -p \"\$HOME/.local/share/ws-kit/venv/docling/bin\" && cp '$T/docling-tools' \"\$HOME/.local/share/ws-kit/venv/docling/bin/\"; }
  fn_docling" > "$T/out" 2>&1; }
check "ws-tools install docling fetches the models with their sha256, read-only" bash -c "
  $(declare -f dl); T='$T' B='$B'; dl && (cd '$T/dmodels' && sha256sum --quiet --strict -c SHA256SUMS) &&
  [ \"\$(wc -l < '$T/dmodels/SHA256SUMS')\" = 2 ] && ! test -w '$T/dmodels/layout/model.safetensors' && ! test -w '$T/dmodels'"
check "  a failed download keeps the models in place and leaves no partial folder" bash -c "
  $(declare -f dl); T='$T' B='$B'; ! FAKE_DL=fail dl && test -s '$T/dmodels/SHA256SUMS' && [ -z \"\$(ls -d '$T'/dmodels.new.* 2>/dev/null)\" ]"
chmod -R u+w "$T/dmodels" 2>/dev/null


echo "8) AWS CLI signature and vendor keys (D-08)"
# A sudo command line that names a downloaded file or a folder of yours ($d/…, $HOME, ~, /tmp, a .deb/.sh/.zip) is the
# D-03 pattern: root files go through as_root, which verifies root's own copy.
check "sudo is never handed a downloaded file or a path you can write (as_root does it)" bash -c "
  ! grep -vE '^[[:space:]]*#' '$B/ws-tools' | grep -E '(^|[^_[:alnum:]])sudo ' | grep -E '\\\$d/|\\\$HOME|~/|/tmp|\\.(deb|sh|zip)([^[:alnum:]]|\$)'"
check "  the lint catches one (self-test)" bash -c "printf '  sudo apt-get install -y \"\$d/k9s.deb\"\n' | grep -E '(^|[^_[:alnum:]])sudo ' | grep -qE '\\\$d/'"
check "the AWS CLI key the kit ships is the one AWS publishes (fingerprint pinned)" bash -c "
  [ \"\$(GNUPGHOME='$T' gpg --batch --show-keys --with-colons '$ROOT/files/home/.local/lib/ws-keys/aws-cli.asc' 2>/dev/null | awk -F: '\$1 == \"fpr\" { print \$10; exit }')\" = FB5DB77FD5C118B80511ADA8A6310ACC4672475C ] &&
  grep -qx 'AWS_CLI_KEY_FPR=FB5DB77FD5C118B80511ADA8A6310ACC4672475C' '$B/ws-tools'"
# A fixture AWS CLI zip signed by the throwaway "vendor" key of section 5, and one signed by "other".
mkdir -p "$T/awsz/aws" "$T/awskeys"; printf '#!/bin/sh\necho installed > "%s/aws-installed"\n' "$T" > "$T/awsz/aws/install"; chmod 755 "$T/awsz/aws/install"
(cd "$T/awsz" && python3 -I -c "import sys, zipfile, os; z = zipfile.ZipFile(sys.argv[1], 'w'); i = zipfile.ZipInfo('aws/install'); i.external_attr = 0o755 << 16; z.writestr(i, open('aws/install').read()); z.close()" "$T/aws.zip")
cp "$T/vendor.asc" "$T/awskeys/aws-cli.asc"
awssign() { rm -f "$T/aws.zip.sig"; GNUPGHOME="$T/gpg" gpg --batch --local-user "$1@example.invalid" --detach-sign -o "$T/aws.zip.sig" "$T/aws.zip" 2>/dev/null; }
aws() { rm -f "$T/aws-installed"; env PATH="$T/sb:$PATH" TMPDIR="$T/tmp" WS_TOOLS_KEYS="$T/awskeys" WS_TOOLS_AWS_URL="file://$T/aws.zip" \
          bash -c "source '$B/ws-tools'; AWS_CLI_KEY_FPR=$FPR; fn_awscli" > "$T/out" 2>&1; }
awssign vendor
check "a zip signed by the pinned key is installed (aws/install runs from root's copy)" bash -c "$(declare -f aws); T='$T' B='$B' FPR='$FPR'; aws && test -s '$T/aws-installed'"
awssign other
check "a zip signed by another key is refused, aws/install never runs" bash -c "$(declare -f aws); T='$T' B='$B' FPR='$FPR'; ! aws && ! test -e '$T/aws-installed'"
awssign vendor; printf 'x' >> "$T/aws.zip"
check "a zip changed after it was signed is refused" bash -c "$(declare -f aws); T='$T' B='$B' FPR='$FPR'; ! aws && ! test -e '$T/aws-installed'"


echo "9) osv-scanner's SLSA provenance with the pinned slsa-verifier; the texts of WS-SEC-016/018 (D-15, D-16)"
check "the kit pins slsa-verifier 2.7.1 by sha256 and checks osv-scanner's provenance with it" bash -c "
  awk '\$1 == \"slsa-verifier\" && \$2 == \"v2.7.1\" && \$5 == \"946dbec729094195e88ef78e1734324a27869f03e2c6bd2f61cbc06bd5350339\" { f = 1 } END { exit !f }' '$LK' &&
  awk '\$1 == \"osv-scanner\" && \$6 == \"slsa:multiple.intoto.jsonl\" { f = 1 } END { exit !f }' '$LK'"
check "tflint's cosign identity names its release workflow" awk '$1 == "tflint" && $6 == "cosign:checksums.txt:.github/workflows/release.yml" { f = 1 } END { exit !f }' "$LK"
SV="$(rel slsa-framework/slsa-verifier v2.7.1)"
printf '#!/bin/sh\necho "$@" >> "%s/slsa.log"\nexit "$(cat %s/slsa-rc 2>/dev/null || echo 0)"\n' "$T" "$T" > "$SV/slsa-verifier-linux-amd64"
OSV9="$(rel google/osv-scanner v2.7.1)"; printf '#!/bin/sh\necho osv-scanner 2.7.1\n' > "$OSV9/osv-scanner_linux_amd64"; echo '{}' > "$OSV9/multiple.intoto.jsonl"
{ printf 'osv-scanner v2.7.1 github:google/osv-scanner osv-scanner_linux_amd64 %s slsa:multiple.intoto.jsonl\n' "$(sha "$OSV9/osv-scanner_linux_amd64")"
  printf 'slsa-verifier v2.7.1 github:slsa-framework/slsa-verifier slsa-verifier-linux-amd64 %s none\n' "$(sha "$SV/slsa-verifier-linux-amd64")"
} > "$T/slsa.lock"
osv() { rm -f "$HOME/.local/bin/osv-scanner"; env TMPDIR="$T/tmp" WS_TOOLS_LOCK="$T/slsa.lock" bash -c "source '$B/ws-tools'; fn_osv" > "$T/out" 2>&1; }
echo 0 > "$T/slsa-rc"
check "osv-scanner with good provenance is installed (the pinned slsa-verifier installed first)" \
  bash -c "$(declare -f osv); T='$T' B='$B'; osv && test -x '$HOME/.local/bin/osv-scanner' && test -x '$HOME/.local/bin/slsa-verifier'"
check "  slsa-verifier was given the source repository and the version's tag" \
  grep -q -- 'verify-artifact .*--source-uri github.com/google/osv-scanner --source-tag v2.7.1' "$T/slsa.log"
echo 1 > "$T/slsa-rc"
check "provenance that does not verify is refused, nothing installed" \
  bash -c "$(declare -f osv); T='$T' B='$B'; ! osv && ! test -e '$HOME/.local/bin/osv-scanner'"
C="$ROOT/docs/compliance/controls.yaml"
check "WS-SEC-016 and WS-SEC-018 no longer describe the plugins or slsa-verifier as unpinned" bash -c "
  python3 -I -c '
import sys, yaml
c = {x[\"id\"]: x for x in yaml.safe_load(open(sys.argv[1]))[\"controls\"]}
t = \" \".join(str(c[i].get(k, \"\")) for i in (\"WS-SEC-016\", \"WS-SEC-018\") for k in (\"gap\", \"remediation\", \"objective\"))
assert \"which the kit does not ship\" not in t and \"once slsa-verifier is pinned\" not in t, t
assert \"unpinned\" not in t.replace(\"still unpinned\", \"\"), t
' '$C'"

printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
