#!/usr/bin/env bash
#
# tests/gate-secret-scan.sh — the git gate's secret scan is mandatory (WS-SEC-004), in a temporary HOME and repo:
# without gitleaks a commit is blocked with the install command, ws.gate.allowNoGitleaks lets it through and logs it,
# a gitleaks finding blocks, a clean scan passes, a push re-scans every pushed commit (one made with -n included) and
# is blocked without gitleaks unless the same opt-out, and `ws-gate bypasses` lists repositories where the gate does
# not run in full (local core.hooksPath, ws.gate.skip, ws.gate.allowNoGitleaks).
#
# Usage: bash tests/gate-secret-scan.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }

export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$T/gitconfig"; unset XDG_STATE_HOME XDG_CONFIG_HOME REPOS
mkdir -p "$HOME/.local/bin" "$HOME/.config/git"
cp "$ROOT/files/home/.local/bin/ws-gate" "$HOME/.local/bin/"; cp -r "$ROOT/files/home/.config/git/hooks" "$HOME/.config/git/"
git config --global user.name ci; git config --global user.email ci@example.invalid; git config --global init.defaultBranch main
git config --global core.hooksPath "$HOME/.config/git/hooks"

# A PATH with what the gate and git need, and no gitleaks, shellcheck, ruff or other optional tool.
NB="$T/nogl"; mkdir -p "$NB"
for c in bash sh env git cat grep sed awk stat date mkdir head tail find sort cut jq dirname basename rm mktemp tr wc ln \
         printf id uname xargs; do p="$(command -v "$c")" && [[ "$p" == /* ]] && ln -sf "$p" "$NB/$c"; done
WB="$T/withgl"; mkdir -p "$WB"; cp -a "$NB/." "$WB/"
printf '#!/bin/sh\n[ -f "$GL_RESULT" ] && exit "$(cat "$GL_RESULT")"; exit 0\n' > "$WB/gitleaks"; chmod 755 "$WB/gitleaks"
export GL_RESULT="$T/gl-result"

R="$T/repo"; git init -q "$R"
commit() { echo "$RANDOM" >> "$R/f.txt"; git -C "$R" add f.txt; PATH="$1" git -C "$R" commit -qm "chore: change" 2>"$T/err"; }

echo "1) gitleaks missing"
check "the commit is blocked" not commit "$NB"
check "  and the message gives ws-tools install base" grep -q 'ws-tools install base' "$T/err"
check "  and names the per-repo opt-out" grep -q 'ws.gate.allowNoGitleaks' "$T/err"
git -C "$R" reset -q
git -C "$R" config ws.gate.allowNoGitleaks true
check "ws.gate.allowNoGitleaks lets it through" commit "$NB"
check "  with a warning" grep -q 'secrets were NOT checked' "$T/err"
check "  and the opt-out is logged" grep -q "allowNoGitleaks" "$HOME/.local/state/ws-gate/opt-outs.log"
git -C "$R" config --unset ws.gate.allowNoGitleaks
git -C "$R" config ws.gate.skip lint,size
check "ws.gate.skip cannot switch the secret scan off" not commit "$NB"
git -C "$R" reset -q; git -C "$R" config --unset ws.gate.skip

echo "2) gitleaks present"
echo 1 > "$GL_RESULT"
check "a finding blocks the commit" not commit "$WB"
check "  with the details command" grep -q 'gitleaks protect --staged' "$T/err"
git -C "$R" reset -q; echo 0 > "$GL_RESULT"
check "a clean scan passes" commit "$WB"

echo "3) the secrets of every pushed commit (A7: a commit made with -n or --no-verify skipped the commit-time scan)"
# From here the fake logs its arguments; «leak» in $GL_RESULT is a finding (gitleaks exits with the code given by
# --exit-code), a number is that exit status (gitleaks 8.16 exits 1 on an error too, R45).
cat > "$WB/gitleaks" <<EOF
#!/bin/sh
printf '%s\\n' "\$*" >> "$T/gl-args"
r=\$(cat "\$GL_RESULT" 2>/dev/null || echo 0)
if [ "\$r" = leak ]; then ec=1; p=""; for a in "\$@"; do [ "\$p" = --exit-code ] && ec=\$a; p=\$a; done; exit "\$ec"; fi
[ "\$r" = 1 ] && echo "ERR [git] fatal: ambiguous argument" >&2
exit "\$r"
EOF
chmod 755 "$WB/gitleaks"
B0="$(git -C "$R" rev-parse HEAD)"
echo "$RANDOM" >> "$R/f.txt"; git -C "$R" add f.txt; git -C "$R" commit -qnm "chore: skipped the gate"
B1="$(git -C "$R" rev-parse HEAD)"
# prepush <PATH> — the pre-push hook for main..B1 as git would call it.
prepush() { (cd "$R" && printf 'refs/heads/feat %s refs/heads/feat %s\n' "$B1" "$B0" | PATH="$1" bash "$HOME/.local/bin/ws-gate" pre-push origin) 2>"$T/err"; }
: > "$T/gl-args"; echo leak > "$GL_RESULT"
check "a pushed commit with a finding blocks the push" not prepush "$WB"
check "  the scan covers exactly the pushed range" grep -qF -- "--log-opts=$B0..$B1" "$T/gl-args"
check "  and the message gives the details command" grep -q 'gitleaks detect --log-opts' "$T/err"
echo 0 > "$GL_RESULT"
check "a clean range passes" prepush "$WB"
check "without gitleaks the push is blocked" not prepush "$NB"
check "  and names the per-repo opt-out" grep -q 'ws.gate.allowNoGitleaks' "$T/err"
git -C "$R" config ws.gate.allowNoGitleaks true
check "ws.gate.allowNoGitleaks lets it through, logged" bash -c "$(declare -f prepush); R='$R' T='$T' B0='$B0' B1='$B1' HOME='$HOME' prepush '$NB' && grep -q 'NOT checked' '$T/err'"
git -C "$R" config --unset ws.gate.allowNoGitleaks

echo "3b) the pushed range is built only from real refs (R45)"
# prepush_lines <lines> — the pre-push hook with these stdin lines.
prepush_lines() { (cd "$R" && printf '%s' "$1" | PATH="$WB" bash "$HOME/.local/bin/ws-gate" pre-push origin) 2>"$T/err"; }
: > "$T/gl-args"; echo 0 > "$GL_RESULT"
check "an empty push (one empty line from the dispatcher) passes" prepush_lines $'\n'
check "  and runs no scan (no «..» range)" test ! -s "$T/gl-args"
check "a line without object names is skipped" prepush_lines $'refs/heads/feat x refs/heads/feat y\n'
check "  without a scan" test ! -s "$T/gl-args"
check "a ref that is already on the remote at that commit scans nothing" prepush_lines "refs/heads/feat $B1 refs/heads/feat $B1"$'\n'
check "  (no scan)" test ! -s "$T/gl-args"
echo 1 > "$GL_RESULT"
check "a gitleaks error blocks the push" not prepush "$WB"
check "  and says it is an error, not a finding" grep -q 'could not scan the pushed commits (exit 1, an error, not a finding)' "$T/err"
check "  with gitleaks' own reason" grep -q 'ambiguous argument' "$T/err"
check "  and does not claim a secret" not grep -q 'found possible secrets' "$T/err"
echo leak > "$GL_RESULT"
check "a finding still blocks as a finding" bash -c "$(declare -f prepush); R='$R' T='$T' B0='$B0' B1='$B1' HOME='$HOME'; ! prepush '$WB'; grep -q 'found possible secrets' '$T/err'"
echo 0 > "$GL_RESULT"
# A remote that has B0 (refs/remotes/origin/main), not B1.
git -C "$R" update-ref refs/remotes/origin/main "$B0"
git -C "$R" tag -a -m t0 t-old "$B0"; git -C "$R" tag -a -m t1 t-new "$B1"
zero=0000000000000000000000000000000000000000
: > "$T/gl-args"
check "a new tag on a commit the remote already has is an empty range" \
  prepush_lines "refs/tags/t-old $(git -C "$R" rev-parse t-old) refs/tags/t-old $zero"$'\n'
check "  (no scan)" test ! -s "$T/gl-args"
check "a new tag on a commit the remote lacks is scanned at its commit" \
  prepush_lines "refs/tags/t-new $(git -C "$R" rev-parse t-new) refs/tags/t-new $zero"$'\n'
check "  (the tag peeled to the commit)" grep -qF -- "--log-opts=$B1 --not --remotes" "$T/gl-args"
git -C "$R" update-ref -d refs/remotes/origin/main

echo "3c) a v* tag needs a valid SSH signature where signing is set up (R46)"
if command -v ssh-keygen >/dev/null; then
  ln -sf "$(command -v ssh-keygen)" "$WB/ssh-keygen"   # git verify-tag runs it
  ssh-keygen -q -t ed25519 -N '' -C ci -f "$T/sign" >/dev/null
  printf 'ci@example.invalid %s\n' "$(cut -d' ' -f1,2 "$T/sign.pub")" > "$T/signers"
  ssh-keygen -q -t ed25519 -N '' -C other -f "$T/other" >/dev/null
  git -C "$R" config gpg.format ssh; git -C "$R" config gpg.ssh.allowedSignersFile "$T/signers"
  ptag() { prepush_lines "refs/tags/$1 $(git -C "$R" rev-parse "$1") refs/tags/$1 $zero"$'\n'; }
  git -C "$R" tag v9.0.0-light "$B1"
  check "a lightweight v* tag is refused" not ptag v9.0.0-light
  check "  saying it is not signed" grep -q 'tag v9.0.0-light is not signed' "$T/err"
  git -C "$R" tag -a -m 'unsigned' v9.0.1 "$B1"
  check "an annotated but unsigned v* tag is refused (what a wrong passphrase leaves)" not ptag v9.0.1
  check "  with a clear message" grep -q 'has no valid SSH signature' "$T/err"
  git -C "$R" -c user.signingkey="$T/other" tag -s -m 'other key' v9.0.2 "$B1" 2>/dev/null
  check "a v* tag signed by a key not in allowedSignersFile is refused" not ptag v9.0.2
  git -C "$R" -c user.signingkey="$T/sign" tag -s -m 'signed' v9.0.3 "$B1" 2>/dev/null
  check "a v* tag with a valid signature passes" ptag v9.0.3
  git -C "$R" tag build-1 "$B1"
  check "a tag that is not v* is not checked" ptag build-1
  git -C "$R" config --unset gpg.ssh.allowedSignersFile
  check "without an allowedSignersFile (and outside the kit) the tag is not checked" ptag v9.0.1
  git -C "$R" config --unset gpg.format
else
  echo "  skip: no ssh-keygen"
fi

echo "4) ws-gate bypasses"
mkdir -p "$T/code"; for n in clean husky skipper nogl; do git init -q "$T/code/$n"; done
git -C "$T/code/husky" config core.hooksPath .husky
git -C "$T/code/skipper" config ws.gate.skip osv
git -C "$T/code/nogl" config ws.gate.allowNoGitleaks true
out="$(PATH="$NB" bash "$HOME/.local/bin/ws-gate" bypasses "$T/code")"; rc=$?
check "exit 1 when a repository bypasses the gate" test "$rc" -eq 1
check "lists the local core.hooksPath" grep -q 'husky.*local core.hooksPath=.husky' <<<"$out"
check "lists ws.gate.skip" grep -q 'skipper.*ws.gate.skip=osv' <<<"$out"
check "lists ws.gate.allowNoGitleaks" grep -q 'nogl.*allowNoGitleaks' <<<"$out"
check "does not list a clean repository" not grep -q '/clean' <<<"$out"
check "exit 0 when none does" bash -c "PATH='$NB' bash '$HOME/.local/bin/ws-gate' bypasses '$T/code/clean'"

printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
