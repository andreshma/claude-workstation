#!/usr/bin/env bash
#
# tests/sandbox-probe.sh — ws-sandbox-probe (B-10, ADR-037): Unix sockets in Claude Code's sandbox are blocked only
# when the seccomp helper of @anthropic-ai/sandbox-runtime is where Claude Code looks and it refuses AF_UNIX. The probe
# must fail closed: no helper, a helper that lets AF_UNIX through, a setting that opens every socket, a Claude session
# whose own command gets a socket. The helpers here are fakes (a real one needs the npm package): one that refuses
# AF_UNIX the way apply-seccomp does (PermissionError), one that runs the command as is. --link puts the kit's pinned
# install where Claude Code looks and never replaces your own install. Also: the pin, the ws-tools entry, ws-verify
# and ws-audit call it. Temporary HOME only.
#
# Usage: bash tests/sandbox-probe.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0 SKIP=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not() { ! "$@"; }
P="$ROOT/files/home/.local/bin/ws-sandbox-probe"
export HOME="$T/home"; mkdir -p "$HOME/.claude"
unset CLAUDECODE
echo '{"sandbox":{"enabled":true}}' > "$HOME/.claude/settings.json"
case "$(uname -m)" in x86_64|amd64) A=x64 ;; aarch64|arm64) A=arm64 ;; *) A="" ;; esac
if [[ -z "$A" ]] || ! command -v python3 >/dev/null; then
  echo "  skip: no seccomp helper exists for $(uname -m), or no python3"; exit 0
fi
# pkg <dir> <blocking|leaky> — a fake package with vendor/seccomp/<arch>/apply-seccomp.
pkg() {
  mkdir -p "$1/vendor/seccomp/$A"
  if [[ "$2" == blocking ]]; then
    printf '#!/bin/bash\n[[ "${!#}" == unix ]] && { echo "PermissionError: [Errno 1] Operation not permitted" >&2; exit 3; }\nexec "$@"\n' > "$1/vendor/seccomp/$A/apply-seccomp"
  else printf '#!/bin/bash\nexec "$@"\n' > "$1/vendor/seccomp/$A/apply-seccomp"; fi
  chmod +x "$1/vendor/seccomp/$A/apply-seccomp"
}
pkg "$T/good" blocking; pkg "$T/leaky" leaky
probe() { env WS_SECCOMP_ROOTS="$1" "${@:2}" bash "$P"; }

echo "1) The probe fails closed"
out="$(probe "$T/none")"; rc=$?
check "no helper where Claude Code looks: fail, with how to install it" \
  bash -c "[[ $rc == 1 ]] && grep -q \$'^fail\tthe sandbox blocks Unix sockets\tno seccomp helper.*\tws-tools install sandbox-seccomp' <<<'$out'"
out="$(probe "$T/leaky")"; rc=$?
check "a helper that lets AF_UNIX through: fail" bash -c "[[ $rc == 1 ]] && grep -q \$'^fail\t.*lets an AF_UNIX socket through' <<<'$out'"
out="$(probe "$T/none:$T/good")"; rc=$?
check "a helper that refuses AF_UNIX (and lets AF_INET through), found in a later root: ok" \
  bash -c "[[ $rc == 0 ]] && grep -q \$'^ok\tthe sandbox blocks Unix sockets (seccomp helper)\t$T/good/' <<<'$out'"
check "  the first root wins, as in Claude Code (a leaky one before the good one fails)" not probe "$T/leaky:$T/good"
echo '{"sandbox":{"network":{"allowAllUnixSockets":true}}}' > "$HOME/.claude/settings.json"
out="$(probe "$T/good")"; rc=$?
check "allowAllUnixSockets in the settings: fail, naming the file" bash -c "[[ $rc == 1 ]] && grep -q \$'^fail\tsettings open every Unix socket.*\t~/.claude/settings.json' <<<'$out'"
echo '{"sandbox":{"enabled":true}}' > "$HOME/.claude/settings.json"
out="$(probe "$T/good" CLAUDECODE=1)"; rc=$?
check "from inside Claude, a command that still gets a Unix socket: fail (the helper is not in use there)" \
  bash -c "[[ $rc == 1 ]] && grep -q \$'^fail\tthis sandboxed command could open a Unix socket' <<<'$out'"
mkdir -p "$T/nopy"; for b in bash env timeout jq sed paste tr uname cat; do ln -sf "$(command -v "$b")" "$T/nopy/$b"; done
out="$(probe "$T/good" PATH="$T/nopy")"; rc=$?
check "without python3 the helper cannot be probed: fail" bash -c "[[ $rc == 1 ]] && grep -q 'python3 is missing' <<<'$out'"
check "--brief prints one line only when the helper blocks" bash -c "
  [[ \$(WS_SECCOMP_ROOTS='$T/good' bash '$P' --brief) == 'apply-seccomp blocks AF_UNIX'* ]] && ! WS_SECCOMP_ROOTS='$T/leaky' bash '$P' --brief"

echo "2) --link: the kit's pinned install where Claude Code looks"
PR="$T/pinned"; pkg "$PR/sandbox-runtime/node_modules/@anthropic-ai/sandbox-runtime" blocking
L="$HOME/.npm-global/lib/node_modules/@anthropic-ai/sandbox-runtime"
check "without the pinned install it refuses" not env WS_PINNED_ROOT="$T/nothing" bash "$P" --link
env WS_PINNED_ROOT="$PR" bash "$P" --link >/dev/null
check "it links ~/.npm-global/lib/node_modules/@anthropic-ai/sandbox-runtime to the pinned tree" \
  test "$(readlink "$L")" == "$PR/sandbox-runtime/node_modules/@anthropic-ai/sandbox-runtime"
check "  which the probe then finds there (Claude Code's own list, no npm global root)" \
  bash -c "PATH='$T/nopy:$(dirname "$(command -v python3)")' bash '$P' --brief"
rm "$L"; mkdir -p "$L"
env WS_PINNED_ROOT="$PR" bash "$P" --link >/dev/null
check "your own install there is left alone" bash -c "[[ -d '$L' && ! -L '$L' ]]"

echo "3) Wiring"
check "the pin: @anthropic-ai/sandbox-runtime at an exact version, with its lock" bash -c "
  jq -e '.dependencies[\"@anthropic-ai/sandbox-runtime\"] | test(\"^[0-9]+\\\\.[0-9]+\\\\.[0-9]+$\")' '$ROOT/files/home/.local/lib/ws-npm/sandbox-runtime/package.json' \
  && jq -e '.packages[\"node_modules/@anthropic-ai/sandbox-runtime\"].integrity | startswith(\"sha512-\")' '$ROOT/files/home/.local/lib/ws-npm/sandbox-runtime/package-lock.json'"
check "ws-tools installs it in the base group (ws-pinned, --link, then the probe)" bash -c "
  grep -q '\"sandbox-seccomp|base|' '$ROOT/files/home/.local/bin/ws-tools' && grep -q 'ws-pinned\" install sandbox-runtime' '$ROOT/files/home/.local/bin/ws-tools'"
check "ws-verify and ws-audit run the probe; ws-audit --ai also asks Claude to open a Unix socket" bash -c "
  grep -q ws-sandbox-probe '$ROOT/files/home/.local/bin/ws-verify' && grep -q ws-sandbox-probe '$ROOT/files/home/.local/bin/ws-audit' \
  && grep -q 'open a Unix socket (tmux, WSL interop)' '$ROOT/files/home/.local/bin/ws-audit'"
check "the manifest installs the probe and the pin" bash -c "grep -qx '.local/bin/ws-sandbox-probe' '$ROOT/manifest.txt' && grep -qx '.local/lib/ws-npm/sandbox-runtime/' '$ROOT/manifest.txt'"

printf '\nResult: %d ok · %d failed · %d skipped\n' "$PASS" "$FAIL" "$SKIP"
(( FAIL == 0 ))
