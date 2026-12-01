#!/usr/bin/env bash
#
# tests/pin-staleness.sh — .github/scripts/pin_staleness.py (D-07, WS-SEC-016) offline, on a fixture kit with fixture
# API answers instead of the network:
#   a GitHub release pin 120 days behind the newest final release is reported; one 30 days behind is not; a newer
#   prerelease (GitHub flag or a PEP 440 rc) is ignored; a plugin commit 200 days behind the branch head is reported;
#   a PyPI pin and a CI *_VERSION pin are read; a network error is a warning, not a failure; --issue writes a body
#   only when something is stale; and every pin of the real kit is collected.
#
# Usage: bash tests/pin-staleness.sh      (exit 0 = all OK; needs python3)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }
S="$ROOT/.github/scripts/pin_staleness.py"

# The fixture kit: two GitHub binaries, a PyPI pin, a hash-pinned Python tool, a plugin and a CI env pin.
K="$T/kit"; mkdir -p "$K/files/home/.local/lib/ws-py/ruff" "$K/files/home/.config/tmux-claude" "$K/.github/workflows"
cat > "$K/files/home/.local/lib/ws-tools.lock" <<'EOF'
# name version source asset sha256 sig
old-tool   v1.0.0  github:acme/old-tool   old  0000000000000000000000000000000000000000000000000000000000000000  none
fresh-tool v2.0.0  github:acme/fresh-tool fresh 0000000000000000000000000000000000000000000000000000000000000000 none
pre-tool   v3.0.0  github:acme/pre-tool   pre  0000000000000000000000000000000000000000000000000000000000000000  none
checkov    3.4.5   pypi:checkov           -    -                                                                 none
EOF
printf '# top-level pin\nruff==0.9.0\n' > "$K/files/home/.local/lib/ws-py/ruff/requirements.in"
printf 'plug https://github.com/acme/plug 1111111111111111111111111111111111111111\n' > "$K/files/home/.config/tmux-claude/plugins.lock"
printf 'jobs:\n  x:\n    env:\n      ZIZMOR_VERSION: 1.33.1\n' > "$K/.github/workflows/ci.yml"

python3 - "$T/fx.json" <<'EOF'
import json, sys
G, P = "https://api.github.com/repos", "https://pypi.org/pypi"
def rel(tag, date, pre=False):
    return {"tag_name": tag, "published_at": date + "T00:00:00Z", "prerelease": pre, "draft": False}
def files(date):
    return [{"upload_time_iso_8601": date + "T00:00:00Z", "yanked": False}]
fx = {
    # 120 days behind: 2026-01-01 → 2026-05-01
    f"{G}/acme/old-tool/releases?per_page=100": [rel("v1.1.0", "2026-05-01"), rel("v1.0.0", "2026-01-01")],
    # 30 days behind: not stale
    f"{G}/acme/fresh-tool/releases?per_page=100": [rel("v2.1.0", "2026-01-31"), rel("v2.0.0", "2026-01-01")],
    # only a prerelease is newer (and a draft): not stale
    f"{G}/acme/pre-tool/releases?per_page=100": [rel("v4.0.0-rc.1", "2026-09-01", pre=True),
                                                  dict(rel("v4.0.0", "2026-10-01"), draft=True),
                                                  rel("v3.0.0", "2026-01-01")],
    # checkov: newest final 3.5.0 is 100 days later; a 4.0.0rc1 later still is ignored
    f"{P}/checkov/json": {"releases": {"3.4.5": files("2026-01-01"), "3.5.0": files("2026-04-11"),
                                       "4.0.0rc1": files("2026-08-01")}},
    # ruff: network error
    f"{P}/ruff/json": {"__error__": "HTTP Error 503: Service Unavailable"},
    # plugin: head 200 days after the pinned commit
    f"{G}/acme/plug": {"default_branch": "main"},
    f"{G}/acme/plug/commits/main": {"sha": "2" * 40, "commit": {"committer": {"date": "2026-07-20T00:00:00Z"}}},
    f"{G}/acme/plug/commits/" + "1" * 40: {"sha": "1" * 40, "commit": {"committer": {"date": "2026-01-01T00:00:00Z"}}},
    # zizmor: pinned is the newest
    f"{G}/zizmorcore/zizmor/releases?per_page=100": [rel("v1.33.1", "2026-10-01"), rel("v1.33.0", "2026-09-01")],
}
json.dump(fx, open(sys.argv[1], "w"))
EOF
run() { python3 -I "$S" --kit "$K" --fixtures "$T/fx.json" "$@" > "$T/out" 2> "$T/err"; }

echo "1) staleness rule"
check "the run succeeds with a network error among the pins (exit 0)" run --issue "$T/issue.md" --summary "$T/sum.md"
check "a GitHub pin 120 days behind the newest final release is reported" grep -q '^| old-tool | ws-tools.lock | acme/old-tool | v1.0.0 | v1.1.0 | 120 days |' "$T/out"
check "a GitHub pin 30 days behind is not" not grep -q '^| fresh-tool' "$T/out"
check "a newer prerelease or draft is ignored" not grep -q '^| pre-tool' "$T/out"
check "a PyPI pin 100 days behind a final release is reported (the newer rc ignored)" grep -q '^| checkov | ws-tools.lock | checkov | 3.4.5 | 3.5.0 | 100 days |' "$T/out"
check "a plugin commit 200 days behind the branch head is reported" grep -q '^| plug | plugins.lock | acme/plug | 111111111111 | 222222222222 | 200 days |' "$T/out"
check "a CI *_VERSION pin at the newest release is not" not grep -q '^| zizmor' "$T/out"
check "  the other three are counted as current (fresh, pre, zizmor; not ruff, which errored)" grep -q '^3 pins within 90 days' "$T/out"
check "a network error is a warning naming the pin" bash -c "grep -q 'ruff (ruff): OSError: HTTP Error 503' '$T/out' && grep -q '::warning::pin staleness: ruff' '$T/err'"
check "the issue body is written when something is stale" grep -q 'old-tool' "$T/issue.md"
check "  and the summary is appended" grep -q 'Pins more than 90 days behind upstream' "$T/sum.md"
check "--days 150 leaves only the 200-day plugin" bash -c "python3 -I '$S' --kit '$K' --fixtures '$T/fx.json' --days 150 > '$T/d150'; grep -c '^| [a-z]' '$T/d150' | grep -qx 1 && grep -q '^| plug ' '$T/d150'"
rm -f "$T/issue.md"
check "nothing stale: no issue body is written" bash -c "python3 -I '$S' --kit '$K' --fixtures '$T/fx.json' --days 400 --issue '$T/issue.md' | grep -q 'No pin is stale' && ! test -e '$T/issue.md'"
check "every pin missing from the fixtures is a warning, never a failure" bash -c "echo '{}' > '$T/empty.json'; python3 -I '$S' --kit '$K' --fixtures '$T/empty.json' | grep -q 'No pin is stale'"

echo "2) the real kit"
python3 -I - "$S" "$ROOT" > "$T/pins" <<'EOF'
import importlib.machinery, importlib.util, sys
from pathlib import Path
loader = importlib.machinery.SourceFileLoader("pin_staleness", sys.argv[1])
spec = importlib.util.spec_from_loader("pin_staleness", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
for p in m.collect(Path(sys.argv[2])):
    print(p["kind"], p["name"], p["up"], p["pin"])
EOF
check "every github: row of ws-tools.lock is collected" bash -c "
  awk '!/^#/ && \$3 ~ /^github:/ { print \$1 }' '$ROOT/files/home/.local/lib/ws-tools.lock' | while read -r n; do
    grep -q \"^github \$n \" '$T/pins' || exit 1; done"
check "every tmux plugin is collected as a commit pin" bash -c "
  awk '!/^#/ && NF >= 3 { print \$1 }' '$ROOT/files/home/.config/tmux-claude/plugins.lock' | while read -r n; do
    grep -q \"^commit \$n \" '$T/pins' || exit 1; done"
check "the CI's zizmor and gitleaks versions are collected" bash -c "grep -q '^github zizmor zizmorcore/zizmor v' '$T/pins' && grep -q '^github gitleaks gitleaks/gitleaks v' '$T/pins'"
check "each hash-pinned Python tool (and CI's bandit) is collected once" bash -c "
  for p in checkov docling markitdown pre-commit ruff uv bandit; do [ \"\$(grep -c \"^pypi \$p \" '$T/pins')\" = 1 ] || exit 1; done"
check "the workflow runs it monthly and opens or updates one issue" bash -c "
  f='$ROOT/.github/workflows/pin-staleness.yml'; grep -q 'cron:' \"\$f\" && grep -q 'pin_staleness.py' \"\$f\" &&
  grep -q 'gh issue create' \"\$f\" && grep -q 'gh issue edit' \"\$f\" && grep -q 'issues: write' \"\$f\""
check "Dependabot holds GitHub actions 7 days (cooldown)" python3 -c "
import re, sys; s = open('$ROOT/.github/dependabot.yml').read()
blk = s.split('package-ecosystem: github-actions', 1)[1].split('package-ecosystem:', 1)[0]
sys.exit(0 if re.search(r'cooldown:\s*\n\s+default-days: 7', blk) else 1)"

printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
