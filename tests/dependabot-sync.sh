#!/usr/bin/env bash
#
# tests/dependabot-sync.sh — .github/scripts/dependabot-sync.sh and .github/workflows/dependabot-sync.yml (ADR 0041),
# offline, on copies of the kit:
#   the real kit's companion files agree with its manifests; an npm bump brings mcp-servers.lock.json and the AI-BOM
#   along, a pip bump the ws-tools.lock row (columns kept), and --check sees the drift before and none after; a
#   prerelease without its reason is refused; --only-manifests refuses a branch that changed anything else; --commit
#   sends only companion files, as one createCommitOnBranch bound to the expected head (a fake gh records it); the
#   workflow runs on pull_request only, for Dependabot's own PRs, with the least permissions and no credentials kept;
#   CI's bandit version is declared once.
#
# Usage: bash tests/dependabot-sync.sh      (exit 0 = all OK; needs git, jq and python3 with PyYAML)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }
S=.github/scripts/dependabot-sync.sh
WF="$ROOT/.github/workflows/dependabot-sync.yml"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1   # no signing or hooks of this machine in the copies

kit() {   # kit <dir> — a git copy of the tracked kit, committed, so a test can diff and reset it
  mkdir -p "$1"; git -C "$ROOT" ls-files -co --exclude-standard -z | (cd "$ROOT" && tar --null -T - -cf -) | tar -C "$1" -xf -
  git -C "$1" init -q && git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@example.invalid commit -qm base
}
reset() { git -C "$K" checkout -q -- . && git -C "$K" clean -qfd; }

echo "1) the real kit"
check "every companion file agrees with its manifest (--check)" bash "$ROOT/$S" --check
check "CI's bandit version is declared once: no BANDIT_VERSION in the workflows" bash -c "! grep -rq 'BANDIT_VERSION' '$ROOT/.github/workflows'"
check "  and the SBOM carries it from requirements.in" bash -c "
  v=\$(sed -n 's/^bandit==//p' '$ROOT/.github/requirements/bandit/requirements.in')
  python3 -I '$ROOT/.github/scripts/sbom.py' -o '$T/sbom.json' >/dev/null 2>&1 &&
  jq -e --arg v \"\$v\" '[.components[] | select(.name == \"bandit\" and .version == \$v and .purl == \"pkg:pypi/bandit@\" + \$v)] | length == 1' '$T/sbom.json'"

echo "2) a pip bump: the ws-tools.lock row follows requirements.in"
K="$T/kit"; kit "$K"
LK="$K/files/home/.local/lib/ws-tools.lock"
col() { awk '$1 == "checkov" { print index($0, $4) }' "$LK"; }   # where the asset column starts
before="$(col)"
sed -i 's/^checkov==.*/checkov==10.11.12/' "$K/files/home/.local/lib/ws-py/checkov/requirements.in"
check "--check sees the drift" not bash "$K/$S" --check
check "the sync succeeds" bash "$K/$S"
check "  the checkov row has the new version" awk '$1 == "checkov" && $2 == "10.11.12" && $3 == "pypi:checkov" { f = 1 } END { exit !f }' "$LK"
check "  the columns after it did not move" test "$(col)" = "$before"
check "  no other row changed" test "$(git -C "$K" diff --numstat -- "${LK#"$K"/}" | cut -f1)" = 1
check "  --check is clean afterwards" bash "$K/$S" --check
git -C "$K" diff > "$T/once.diff"
check "a second sync changes nothing more (idempotent)" bash -c "bash '$K/$S' >/dev/null && git -C '$K' diff | cmp -s - '$T/once.diff'"
reset
printf 'checkov==1.0\ncheckov==2.0\n' > "$K/files/home/.local/lib/ws-py/checkov/requirements.in"
check "a requirements.in with two pins of the tool is refused" not bash "$K/$S"
reset

echo "3) an npm bump: the MCP lock and the AI-BOM follow package-lock.json"
L="$K/files/home/.local/lib/ws-npm/agent-browser"
jq '.dependencies["agent-browser"] = "9.9.9"' "$L/package.json" > "$T/p" && cat "$T/p" > "$L/package.json"
jq '.packages[""].dependencies["agent-browser"] = "9.9.9" | .packages["node_modules/agent-browser"].version = "9.9.9"
    | .packages["node_modules/agent-browser"].integrity = "sha512-TEST"' "$L/package-lock.json" > "$T/p" && cat "$T/p" > "$L/package-lock.json"
check "--check sees the drift" not bash "$K/$S" --check
check "the sync succeeds" bash "$K/$S"
check "  mcp-servers.lock.json has the new version and integrity" jq -e '.tools["agent-browser"] | .version == "9.9.9" and .integrity == "sha512-TEST"' "$K/files/mcp-servers.lock.json"
check "  the AI-BOM was regenerated" grep -q 'agent-browser@9.9.9' "$K/docs/governance/AI-BOM.md"
check "  only the lock and the AI-BOM changed besides the manifest" bash -c "
  [ \"\$(git -C '$K' diff --name-only | sort | tr '\n' ' ')\" = 'docs/governance/AI-BOM.md files/home/.local/lib/ws-npm/agent-browser/package-lock.json files/home/.local/lib/ws-npm/agent-browser/package.json files/mcp-servers.lock.json ' ]"
jq '.dependencies["agent-browser"] = "9.9.10-beta.1"' "$L/package.json" > "$T/p" && cat "$T/p" > "$L/package.json"
jq '.packages["node_modules/agent-browser"].version = "9.9.10-beta.1"' "$L/package-lock.json" > "$T/p" && cat "$T/p" > "$L/package-lock.json"
check "a prerelease without its reason in the lock is refused" not bash "$K/$S"
reset

echo "4) --only-manifests: nothing but Dependabot's manifests on the branch"
base="$(git -C "$K" rev-parse HEAD)"
c() { git -C "$K" -c user.name=t -c user.email=t@example.invalid commit -qam "$1"; }
sed -i 's/^checkov==.*/checkov==10.11.12/' "$K/files/home/.local/lib/ws-py/checkov/requirements.in"; c bump
check "a branch that changed only a requirements.in passes" bash "$K/$S" --only-manifests "$base"
echo '# hi' >> "$K/.github/scripts/bump-pinned.sh"; c script
check "a branch that also changed a script is refused" not bash "$K/$S" --only-manifests "$base"
check "  and the refusal names the file" bash -c "bash '$K/$S' --only-manifests '$base' 2>&1 | grep -q 'bump-pinned.sh'"
check "a base that is not a commit sha is refused" not bash "$K/$S" --only-manifests main
git -C "$K" reset -q --hard "$base"

echo "5) --commit: one API commit of companion files only, bound to the expected head"
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$T/gh.args"
while (( \$# )); do [[ "\$1" == --input ]] && cp "\$2" "$T/payload.json"; shift; done
echo '✔ committed 1111111111111111111111111111111111111111 https://example.invalid/c'
EOF
chmod 755 "$T/bin/gh"
head="$(git -C "$K" rev-parse HEAD)"
commit() { env PATH="$T/bin:$PATH" GH_TOKEN=x GITHUB_REPOSITORY=acme/kit bash "$K/$S" --commit "$@"; }
check "nothing changed: nothing is sent" bash -c "$(declare -f commit); T='$T' K='$K' S='$S'; commit dependabot/pip/x '$head' | grep -q 'nothing to commit' && ! test -e '$T/gh.args'"
sed -i 's/^checkov==.*/checkov==10.11.12/' "$K/files/home/.local/lib/ws-py/checkov/requirements.in"
git -C "$K" -c user.name=t -c user.email=t@example.invalid commit -qam bump; head="$(git -C "$K" rev-parse HEAD)"
bash "$K/$S" >/dev/null
check "the synced lock is sent" bash -c "$(declare -f commit); T='$T' K='$K' S='$S'; commit dependabot/pip/x '$head'"
check "  as createCommitOnBranch on that branch, bound to the expected head" jq -e --arg h "$head" '
  (.query | test("createCommitOnBranch")) and .variables.input.expectedHeadOid == $h
  and .variables.input.branch == {repositoryNameWithOwner: "acme/kit", branchName: "dependabot/pip/x"}' "$T/payload.json"
check "  with exactly the changed companion file, its content intact" bash -c "
  jq -e '[.variables.input.fileChanges.additions[].path] == [\"files/home/.local/lib/ws-tools.lock\"]' '$T/payload.json' &&
  jq -r '.variables.input.fileChanges.additions[0].contents' '$T/payload.json' | base64 -d | cmp -s - '$K/files/home/.local/lib/ws-tools.lock'"
check "  a Conventional Commits headline" jq -e '.variables.input.message.headline | test("^build\\(deps\\): ")' "$T/payload.json"
check "a branch that is not Dependabot's is refused" not commit main "$head"
check "a head that is not the checkout's is refused" not commit dependabot/pip/x "$(printf '%040d' 0)"
echo '# x' >> "$K/.github/scripts/bump-pinned.sh"
rm -f "$T/payload.json"
check "a changed file that is not a companion is never sent" bash -c "$(declare -f commit); T='$T' K='$K' S='$S'; ! commit dependabot/pip/x '$head' && ! test -e '$T/payload.json'"
check "without GH_TOKEN nothing is sent" not env PATH="$T/bin:$PATH" GITHUB_REPOSITORY=acme/kit bash "$K/$S" --commit dependabot/pip/x "$head"

echo "6) the workflow"
check "it exists and runs the script" grep -q 'dependabot-sync.sh' "$WF"
check "on pull_request only (never pull_request_target or workflow_run), for the manifest folders, into main" python3 -I -c '
import sys, yaml
w = yaml.safe_load(open(sys.argv[1])); on = w[True]
assert list(on) == ["pull_request"], on
assert on["pull_request"]["branches"] == ["main"]
assert set(on["pull_request"]["paths"]) == {"files/home/.local/lib/ws-npm/**", "files/home/.local/lib/ws-py/**", ".github/requirements/**"}
' "$WF"
check "top-level permissions are empty; the job has contents: write and actions: write, nothing else" python3 -I -c '
import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
assert w["permissions"] == {}, w["permissions"]
(job,) = w["jobs"].values()
assert job["permissions"] == {"contents": "write", "actions": "write"}, job["permissions"]
' "$WF"
check "only for Dependabot's own PRs from a branch of this repository" python3 -I -c '
import sys, yaml
(job,) = yaml.safe_load(open(sys.argv[1]))["jobs"].values()
cond = " ".join(job["if"].split())
assert "github.event.pull_request.user.login == '"'"'dependabot[bot]'"'"'" in cond, cond
assert "github.event.pull_request.head.repo.full_name == github.repository" in cond, cond
assert "||" not in cond and "github.actor" not in cond, cond
' "$WF"
check "every checkout keeps no credentials and every action is pinned by commit SHA" python3 -I -c '
import re, sys, yaml
(job,) = yaml.safe_load(open(sys.argv[1]))["jobs"].values()
uses = [s for s in job["steps"] if "uses" in s]
assert uses and all(re.fullmatch(r"[\w.-]+/[\w.-]+@[0-9a-f]{40}", s["uses"]) for s in uses), uses
assert all(s["with"]["persist-credentials"] is False for s in uses if s["uses"].startswith("actions/checkout@"))
' "$WF"
check "no \${{ }} expression inside a run: block (values reach the shell through env)" python3 -I -c '
import sys, yaml
(job,) = yaml.safe_load(open(sys.argv[1]))["jobs"].values()
assert all("${{" not in s.get("run", "") for s in job["steps"])
' "$WF"
check "it checks the branch, syncs, commits, then starts CI, in that order" python3 -I -c '
import sys, yaml
(job,) = yaml.safe_load(open(sys.argv[1]))["jobs"].values()
runs = [s.get("run", "").strip() for s in job["steps"]]
def step(match):
    return next(i for i, r in enumerate(runs) if match(r))
order = [step(lambda r: "--only-manifests" in r), step(lambda r: r == "bash .github/scripts/dependabot-sync.sh"),
         step(lambda r: "--commit" in r), step(lambda r: "gh workflow run ci.yml" in r)]
assert order == sorted(order) and order[2] == order[3], order
' "$WF"
check "ci.yml can be started on the synced commit (workflow_dispatch)" python3 -I -c '
import sys, yaml
assert "workflow_dispatch" in yaml.safe_load(open(sys.argv[1]))[True]
' "$ROOT/.github/workflows/ci.yml"

printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
