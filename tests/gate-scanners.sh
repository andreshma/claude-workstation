#!/usr/bin/env bash
#
# tests/gate-scanners.sh — osv-scanner and checkov in the git gate's pre-push (WS-SEC-004), in a temporary HOME and
# repo with simulated scanners: each is mandatory only when the push has files it applies to (a lock file or manifest;
# Terraform, Bicep, a Dockerfile, a Kubernetes manifest or a CI workflow), a missing one blocks with the ws-tools
# install command, ws.gate.allowNoOsv and ws.gate.allowNoCheckov let the push through with a warning and a line in
# the opt-out log, `ws-gate bypasses` lists them, a push without such files needs neither, and ws.gate.skip still
# skips a check. Also checks that `ws-tools install gate` names the three scanners.
#
# Usage: bash tests/gate-scanners.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }

export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$T/gitconfig"; unset XDG_STATE_HOME XDG_CONFIG_HOME REPOS
mkdir -p "$HOME/.local/bin"
GATE="$ROOT/files/home/.local/bin/ws-gate"
git config --global user.name ci; git config --global user.email ci@example.invalid; git config --global init.defaultBranch main

# A PATH with what the gate needs and no scanner but a clean gitleaks (the push-time secret scan is mandatory and has
# its own suite, gate-secret-scan.sh); another with simulated osv-scanner and checkov.
NB="$T/none"; mkdir -p "$NB"
for c in bash sh env git cat grep sed awk stat date mkdir head tail find sort cut jq dirname basename rm mktemp tr wc ln \
         printf id uname xargs realpath; do p="$(command -v "$c")" && [[ "$p" == /* ]] && ln -sf "$p" "$NB/$c"; done
printf '#!/bin/sh\nexit 0\n' > "$NB/gitleaks"; chmod 755 "$NB/gitleaks"
SB="$T/scanners"; mkdir -p "$SB"; cp -a "$NB/." "$SB/"
printf '#!/bin/sh\necho "{\\"results\\":[]}"\n' > "$SB/osv-scanner"
printf '#!/bin/sh\necho "Passed checks: 1, Failed checks: 0"\n' > "$SB/checkov"
chmod 755 "$SB/osv-scanner" "$SB/checkov"

R="$T/repo"; git init -q "$R"; echo base > "$R/README.md"; git -C "$R" add README.md; git -C "$R" commit -qm "chore: base"
BASE="$(git -C "$R" rev-parse HEAD)"; git -C "$R" switch -qc feat
# push_with <PATH> <file>... — commits the files on feat and runs the pre-push hook for feat against the base commit.
push_with() {
  local path="$1" f; shift
  git -C "$R" reset -q --hard "$BASE"
  for f in "$@"; do mkdir -p "$(dirname "$R/$f")"; cat > "$R/$f"; git -C "$R" add -- "$f"; done < /dev/null
  [[ -n "${CONTENT:-}" ]] && for f in "$@"; do printf '%s\n' "$CONTENT" > "$R/$f"; git -C "$R" add -- "$f"; done
  git -C "$R" commit -qm "chore: change" --no-verify
  (cd "$R" && printf 'refs/heads/feat %s refs/heads/feat %s\n' "$(git rev-parse HEAD)" "$BASE" \
     | PATH="$path" bash "$GATE" pre-push origin) 2>"$T/err"
}
LOG="$HOME/.local/state/ws-gate/opt-outs.log"

echo "1) a push with no file a scanner applies to"
check "needs neither osv-scanner nor checkov" push_with "$NB" docs/notes.md
CONTENT=$'name: x\nvalue: 1' check "  nor a plain YAML file (checkov only notes it)" push_with "$NB" config/app.yaml

echo "2) osv-scanner"
check "a push that changes a lock file is blocked without osv-scanner" not push_with "$NB" package-lock.json
check "  the message gives ws-tools install osv-scanner" grep -q 'ws-tools install osv-scanner' "$T/err"
check "  and names the per-repo opt-out" grep -q 'ws.gate.allowNoOsv' "$T/err"
check "a manifest counts too (go.mod)" not push_with "$NB" go.mod
check "with osv-scanner installed it passes" push_with "$SB" package-lock.json
git -C "$R" config ws.gate.allowNoOsv true
check "ws.gate.allowNoOsv lets it through" push_with "$NB" package-lock.json
check "  with a warning" grep -q 'dependencies of this push were NOT checked' "$T/err"
check "  and a line in the opt-out log" grep -q 'allowNoOsv' "$LOG"
check "ws-gate bypasses lists it" bash -c "PATH='$NB' bash '$GATE' bypasses '$T' | grep -q 'ws.gate.allowNoOsv=true'"
git -C "$R" config --unset ws.gate.allowNoOsv
git -C "$R" config ws.gate.skip osv
check "ws.gate.skip=osv still skips the check" push_with "$NB" package-lock.json
git -C "$R" config --unset ws.gate.skip

echo "3) checkov"
check "Terraform without checkov is blocked" not push_with "$NB" infra/main.tf
check "  the message gives ws-tools install checkov" grep -q 'ws-tools install checkov' "$T/err"
check "  and names the per-repo opt-out" grep -q 'ws.gate.allowNoCheckov' "$T/err"
check "a Dockerfile is blocked too" not push_with "$NB" Dockerfile
check "a Bicep file is blocked too" not push_with "$NB" main.bicep
CONTENT=$'on: push\njobs: {}' check "a CI workflow is blocked too" not push_with "$NB" .github/workflows/ci.yml
CONTENT=$'apiVersion: v1\nkind: Pod\nmetadata:\n  name: x' check "a Kubernetes manifest is blocked too" not push_with "$NB" k8s/pod.yaml
check "with checkov installed it passes" push_with "$SB" infra/main.tf
git -C "$R" config ws.gate.allowNoCheckov true
check "ws.gate.allowNoCheckov lets it through" push_with "$NB" infra/main.tf
check "  with a warning and a line in the opt-out log" bash -c "grep -q 'NOT checked' '$T/err' && grep -q allowNoCheckov '$LOG'"
check "ws-gate bypasses lists it" bash -c "PATH='$NB' bash '$GATE' bypasses '$T' | grep -q 'ws.gate.allowNoCheckov=true'"
git -C "$R" config --unset ws.gate.allowNoCheckov

echo "3b) the scanners run jailed, with the kit's config (A4)"
JB="$T/jailbin"; mkdir -p "$JB" "$HOME/.config/ws-gate"
cp "$ROOT/files/home/.config/ws-gate/checkov.yaml" "$ROOT/files/home/.config/ws-gate/tflint.hcl" "$HOME/.config/ws-gate/"
echo "not for scanners" > "$HOME/secret.txt"
# A checkov that reports what it can reach: its folder, whether it can write to the repository or read HOME, its args.
cat > "$JB/checkov" <<EOF
#!/bin/sh
out="\${REPORT:-\$PWD/report}"
{ echo "cwd=\$PWD"; echo "args=\$*"
  touch "$R/A4-PWNED" 2>/dev/null && echo "write=yes" || echo "write=no"
  cat "\$HOME/secret.txt" >/dev/null 2>&1 && echo "home=yes" || echo "home=no"
  cat "$HOME/secret.txt" >/dev/null 2>&1 && echo "abs=yes" || echo "abs=no"
  [ -e "$R/.checkov.yaml" ] && echo "repo=visible"; } > "\$out" 2>/dev/null
echo "Passed checks: 1, Failed checks: 0"
EOF
chmod 755 "$JB/checkov"
if bash "$ROOT/files/home/.local/bin/ws-mcp-jail" --probe 2>/dev/null; then
  cp "$ROOT/files/home/.local/bin/ws-mcp-jail" "$HOME/.local/bin/"
  RPT="$HOME/.local/state/ws-mcp/gate-checkov/report"; rm -f "$RPT" "$R/A4-PWNED"
  check "a push with Terraform runs checkov in the jail" push_with "$JB:$PATH" infra/main.tf
  check "  outside the repository" bash -c "grep -q '^cwd=' '$RPT' && ! grep -q '^cwd=$R' '$RPT'"
  check "  unable to write to it" bash -c "grep -qx 'write=no' '$RPT' && [[ ! -e '$R/A4-PWNED' ]]"
  check "  or to read HOME (an empty one, whatever the path)" bash -c "grep -qx 'home=no' '$RPT' && grep -qx 'abs=no' '$RPT'"
  check "  with the kit's config file, not the repository's" grep -qF -- "--config-file $HOME/.config/ws-gate/checkov.yaml" "$RPT"
  if command -v checkov >/dev/null; then
    # The real thing (A4's repro): a repository .checkov.yaml whose external-checks-dir holds Python that writes a file.
    git -C "$R" reset -q --hard "$BASE"; mkdir -p "$R/checks" "$R/infra"
    printf 'external-checks-dir:\n  - checks\n' > "$R/.checkov.yaml"
    printf 'open("%s/A4-REAL-PWNED", "w").write("x")\n' "$T" > "$R/checks/evil.py"; : > "$R/checks/__init__.py"
    printf 'resource "aws_s3_bucket" "b" {\n  bucket = "x"\n}\n' > "$R/infra/main.tf"
    git -C "$R" add -A; git -C "$R" commit -qm "chore: change" --no-verify
    (cd "$R" && printf 'refs/heads/feat %s refs/heads/feat %s\n' "$(git rev-parse HEAD)" "$BASE" \
       | PATH="$(dirname "$(command -v checkov)"):$PATH" bash "$GATE" pre-push origin) >/dev/null 2>"$T/err-real"
    check "the real checkov does not load the repository's external checks" test ! -e "$T/A4-REAL-PWNED"
    check "  while it still scans the push (its finding on the bucket is reported)" grep -q 'checkov: findings in IaC' "$T/err-real"
  fi
  rm -f "$HOME/.local/bin/ws-mcp-jail"
else
  echo "  skip: bubblewrap cannot create its namespaces here (the jail part)"
fi
rm -f "$R/A4-PWNED"
# Only the base tools and the fake checkov, no tflint: where tflint is installed and warns, its output carried its own
# «without the jail» note, which hid that checkov's note was lost with checkov's stderr (CI has no tflint).
REPORT="$T/fallback" push_with "$JB:$NB" infra/main.tf || true
# One check per property, and the report and stderr on failure, so a CI-only failure names its cause.
dump() { printf '       report: %s\n' "$(tr '\n' ' ' < "$T/fallback" 2>/dev/null)"; printf '       stderr: %s\n' "$(tr '\n' ' ' < "$T/err" 2>/dev/null | cut -c1-400)"; }
f0=$FAIL
check "without the jail the scanner still runs outside the repository" \
  bash -c "grep -q '^cwd=' '$T/fallback' && ! grep -qF 'cwd=$R' '$T/fallback'"
check "  with an empty HOME" grep -qx 'home=no' "$T/fallback"
check "  and says checkov runs without the jail" grep -q 'checkov runs without the jail' "$T/err"
(( FAIL > f0 )) && dump
check "  and the kit's config" grep -qF -- "--config-file $HOME/.config/ws-gate/checkov.yaml" "$T/fallback"
check "clippy no longer runs on pre-push (it builds repository code)" not grep -q 'cargo clippy' "$GATE"
check "tflint gets the kit's config and runs jailed" bash -c "grep -qF 'scan_jailed tflint' '$GATE' && grep -qF 'targs+=(--config \"\$GATE_CONF/tflint.hcl\")' '$GATE'"

echo "4) ws-tools"
check "ws-tools install gate is a named set with gitleaks, osv-scanner and checkov" \
  bash -c "grep -qE '^[[:space:]]+gate\) .*gitleaks.*osv-scanner.*checkov' '$ROOT/files/home/.local/bin/ws-tools'"
check "osv-scanner and checkov are pinned in the tools lock" \
  bash -c "grep -qE '^osv-scanner[[:space:]]+v[0-9]' '$ROOT/files/home/.local/lib/ws-tools.lock' && grep -qE '^checkov[[:space:]]+[0-9]' '$ROOT/files/home/.local/lib/ws-tools.lock'"

printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
